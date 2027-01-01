//! Selection editing, image import and cropping, computed on the layer's real pigment data.
//!
//! Every edit works on CPU copies of the sparse tiles: optical film `(R, T)`, liftable pigment,
//! graphite and masking fluid are resampled as physical quantities, never as screen colours. A
//! whole-pixel move is therefore lossless, and moved watercolor can still be rewetted.

use std::collections::{BTreeMap, HashMap};
use std::sync::{Arc, OnceLock};

use engine_core::{
    kubelka_compose_layers, saunderson_inverse, saunderson_k2_for_water,
    upsample_p3_to_smooth_reflectance, validate_custom_canvas_dimensions, CanvasSizePreset,
    ColorP3, Spectral8, SpectralPair, CANONICAL_BAND_COUNT,
};
use engine_media::{MediumModule, TileChannelKind};
use glam::{Affine2, Vec2};
use half::f16;

use crate::engine::stroke_undo::diff_layer_tile_maps;
use crate::snapshot::{CompressedTilePayload, SnapshotChannel, TileChannelKey, UndoDelta};
use crate::{EngineError, WatercolorEngine};

const TILE: usize = 64;
const TILE_PIXELS: usize = TILE * TILE;
const MAX_POLYGON_POINTS: usize = 16_384;
/// Sub-pixel samples per axis used to antialias the selection edge.
const EDGE_SAMPLES: usize = 4;
/// Side of the colour lookup cube used to turn image colours into reflectance spectra.
const SPECTRAL_LUT_SIDE: usize = 25;

type TileMap = BTreeMap<TileChannelKey, Arc<CompressedTilePayload>>;

/// What happens to the selected paint.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum RegionEdit {
    /// Remove it from its place and lay it down transformed.
    Move,
    /// Keep the original and lay down a transformed copy.
    Copy,
    /// Remove it.
    Erase,
}

impl RegionEdit {
    pub fn from_u32(value: u32) -> Option<Self> {
        match value {
            0 => Some(Self::Move),
            1 => Some(Self::Copy),
            2 => Some(Self::Erase),
            _ => None,
        }
    }
}

/// Channels that hold dry material, with their value where nothing was painted.
#[derive(Copy, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
enum Dry {
    Film,
    Settled(u8),
    Graphite,
    Mask,
}

const DRY_CHANNELS: [Dry; 7] = [
    Dry::Film,
    Dry::Settled(0),
    Dry::Settled(1),
    Dry::Settled(2),
    Dry::Settled(3),
    Dry::Graphite,
    Dry::Mask,
];

const CAPTURED: [TileChannelKind; 14] = [
    TileChannelKind::DryRt,
    TileChannelKind::SettledBank(0),
    TileChannelKind::SettledBank(1),
    TileChannelKind::SettledBank(2),
    TileChannelKind::SettledBank(3),
    TileChannelKind::Graphite,
    TileChannelKind::Mask,
    TileChannelKind::FluidHalf,
    TileChannelKind::FluidFull,
    TileChannelKind::FluidWaterF32,
    TileChannelKind::WetBank(0),
    TileChannelKind::WetBank(1),
    TileChannelKind::WetBank(2),
    TileChannelKind::WetBank(3),
];

impl Dry {
    fn snapshot(self) -> SnapshotChannel {
        match self {
            Self::Film => SnapshotChannel::DryRt,
            Self::Settled(bank) => SnapshotChannel::SettledBank(bank),
            Self::Graphite => SnapshotChannel::Graphite,
            Self::Mask => SnapshotChannel::Mask,
        }
    }

    fn lanes(self) -> usize {
        match self {
            Self::Film => 2 * CANONICAL_BAND_COUNT,
            Self::Settled(_) => 4,
            Self::Graphite => 2,
            Self::Mask => 1,
        }
    }

    /// Unpainted value of a lane: clear film reflects nothing and transmits everything.
    fn empty(self, lane: usize) -> f32 {
        if self == Self::Film && lane >= CANONICAL_BAND_COUNT {
            1.0
        } else {
            0.0
        }
    }

    fn decode(self, raw: &[u8]) -> Vec<f32> {
        if self == Self::Mask {
            raw.iter().map(|&b| b as f32 / 255.0).collect()
        } else {
            raw.as_chunks::<2>()
                .0
                .iter()
                .map(|&b| f16::from_le_bytes(b).to_f32())
                .collect()
        }
    }

    /// `None` when the tile holds no paint and its slot can be released.
    fn encode(self, values: &[f32]) -> Option<Vec<u8>> {
        let lanes = self.lanes();
        let painted = values
            .iter()
            .enumerate()
            .any(|(i, &v)| (v - self.empty(i % lanes)).abs() > 1e-5);
        if !painted {
            return None;
        }
        Some(if self == Self::Mask {
            values
                .iter()
                .map(|v| (v.clamp(0.0, 1.0) * 255.0).round() as u8)
                .collect()
        } else {
            values
                .iter()
                .flat_map(|&v| f16::from_f32(v).to_le_bytes())
                .collect()
        })
    }

    /// Lay `top` over `base`, both one pixel wide.
    fn lay_over(self, base: &mut [f32], top: &[f32]) {
        match self {
            Self::Film => {
                let composed = kubelka_compose_layers(&film(base), &film(top));
                base[..CANONICAL_BAND_COUNT].copy_from_slice(&composed.r.bands);
                base[CANONICAL_BAND_COUNT..].copy_from_slice(&composed.t.bands);
            }
            Self::Settled(_) => {
                for (b, t) in base.iter_mut().zip(top) {
                    *b += t;
                }
            }
            Self::Graphite | Self::Mask => {
                for (b, t) in base.iter_mut().zip(top) {
                    *b = b.max(*t);
                }
            }
        }
    }
}

fn film(lanes: &[f32]) -> SpectralPair {
    let mut pair = SpectralPair::CLEAR;
    pair.r.bands.copy_from_slice(&lanes[..CANONICAL_BAND_COUNT]);
    pair.t
        .bands
        .copy_from_slice(&lanes[CANONICAL_BAND_COUNT..2 * CANONICAL_BAND_COUNT]);
    pair
}

/// Closed selection outline in canvas pixels.
struct Outline {
    points: Vec<Vec2>,
    min: Vec2,
    max: Vec2,
}

impl Outline {
    fn new(points: Vec<Vec2>) -> Self {
        let min = points.iter().copied().fold(Vec2::INFINITY, Vec2::min);
        let max = points.iter().copied().fold(Vec2::NEG_INFINITY, Vec2::max);
        Self { points, min, max }
    }

    /// Tiles touched by the outline's bounding box, grown by `margin` pixels.
    fn tiles(&self, grid: (u32, u32), margin: f32) -> Vec<u32> {
        let span = |lo: f32, hi: f32, count: u32| -> Option<(u32, u32)> {
            let last = (count as f32 * TILE as f32) - 1.0;
            if hi + margin < 0.0 || lo - margin > last {
                return None;
            }
            let tile = |v: f32| (v.clamp(0.0, last) as u32) / TILE as u32;
            Some((tile(lo - margin), tile(hi + margin)))
        };
        let (Some((x0, x1)), Some((y0, y1))) = (
            span(self.min.x, self.max.x, grid.0),
            span(self.min.y, self.max.y, grid.1),
        ) else {
            return Vec::new();
        };
        (y0..=y1)
            .flat_map(|ty| (x0..=x1).map(move |tx| ty * grid.0 + tx))
            .collect()
    }

    /// Even-odd coverage of every pixel of a tile, or `None` when the outline misses it.
    fn coverage(&self, origin: Vec2) -> Option<Vec<f32>> {
        let side = TILE as f32;
        if self.max.x <= origin.x
            || self.max.y <= origin.y
            || self.min.x >= origin.x + side
            || self.min.y >= origin.y + side
        {
            return None;
        }
        let mut coverage = vec![0.0f32; TILE_PIXELS];
        let weight = 1.0 / (EDGE_SAMPLES * EDGE_SAMPLES) as f32;
        let mut crossings: Vec<f32> = Vec::new();
        for row in 0..TILE * EDGE_SAMPLES {
            let y = origin.y + (row as f32 + 0.5) / EDGE_SAMPLES as f32;
            crossings.clear();
            for (i, a) in self.points.iter().enumerate() {
                let b = self.points[(i + 1) % self.points.len()];
                if (a.y <= y) != (b.y <= y) {
                    crossings.push(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x));
                }
            }
            crossings.sort_unstable_by(f32::total_cmp);
            let line = &mut coverage[row / EDGE_SAMPLES * TILE..][..TILE];
            for pair in crossings.as_chunks::<2>().0 {
                let sample = |x: f32| {
                    ((x - origin.x) * EDGE_SAMPLES as f32 + 0.5)
                        .floor()
                        .max(0.0) as usize
                };
                let end = sample(pair[1]).min(TILE * EDGE_SAMPLES);
                for s in sample(pair[0])..end {
                    line[s / EDGE_SAMPLES] += weight;
                }
            }
        }
        coverage.iter().any(|&c| c > 0.0).then_some(coverage)
    }
}

/// Decoded source tiles of one worker thread.
struct Source<'a> {
    layer_id: u64,
    grid: (u32, u32),
    tiles: &'a TileMap,
    cache: HashMap<(Dry, u32), Option<Vec<f32>>>,
}

impl<'a> Source<'a> {
    const CACHED_TILES: usize = 96;

    fn load(&mut self, channel: Dry, tile: u32) -> Result<Option<&[f32]>, EngineError> {
        if !self.cache.contains_key(&(channel, tile)) {
            if self.cache.len() >= Self::CACHED_TILES {
                self.cache.clear();
            }
            let key = TileChannelKey {
                layer_id: self.layer_id,
                tile_idx: tile,
                channel: channel.snapshot(),
            };
            let decoded = match self.tiles.get(&key) {
                Some(payload) => {
                    let bytes = if channel == Dry::Mask { 1 } else { 2 };
                    let mut raw = vec![0u8; TILE_PIXELS * channel.lanes() * bytes];
                    let len = raw.len();
                    payload
                        .validate_exact_into_scratch(len, &mut raw)
                        .map_err(EngineError::Io)?
                        .then(|| channel.decode(&raw))
                }
                None => None,
            };
            self.cache.insert((channel, tile), decoded);
        }
        Ok(self
            .cache
            .get(&(channel, tile))
            .and_then(|tile| tile.as_deref()))
    }

    /// Bilinear sample at a canvas position. `out` receives the empty value outside the paint.
    fn sample(&mut self, channel: Dry, at: Vec2, out: &mut [f32]) -> Result<(), EngineError> {
        let lanes = channel.lanes();
        out[..lanes].fill(0.0);
        let corner = at - Vec2::splat(0.5);
        let base = corner.floor();
        let frac = corner - base;
        for (dx, dy, weight) in [
            (0, 0, (1.0 - frac.x) * (1.0 - frac.y)),
            (1, 0, frac.x * (1.0 - frac.y)),
            (0, 1, (1.0 - frac.x) * frac.y),
            (1, 1, frac.x * frac.y),
        ] {
            if weight <= 0.0 {
                continue;
            }
            let (x, y) = (base.x as i64 + dx, base.y as i64 + dy);
            let inside = x >= 0
                && y >= 0
                && x < self.grid.0 as i64 * TILE as i64
                && y < self.grid.1 as i64 * TILE as i64;
            let tile = if inside {
                let index = (y as u32 / TILE as u32) * self.grid.0 + x as u32 / TILE as u32;
                self.load(channel, index)?
            } else {
                None
            };
            match tile {
                Some(values) => {
                    let px = (y as usize % TILE * TILE + x as usize % TILE) * lanes;
                    for (o, v) in out.iter_mut().zip(&values[px..px + lanes]) {
                        *o += v * weight;
                    }
                }
                None => {
                    for (lane, o) in out[..lanes].iter_mut().enumerate() {
                        *o += channel.empty(lane) * weight;
                    }
                }
            }
        }
        Ok(())
    }
}

/// Run `work` over `tiles` on the performance cores and merge the resulting payloads.
fn build_tiles<F>(tiles: &[u32], work: F) -> Result<TileMap, EngineError>
where
    F: Fn(&[u32]) -> Result<TileMap, EngineError> + Sync,
{
    if tiles.is_empty() {
        return Ok(TileMap::new());
    }
    let threads = std::thread::available_parallelism()
        .map_or(4, |n| n.get())
        .min(8);
    let chunk = tiles.len().div_ceil(threads);
    std::thread::scope(|scope| {
        let handles: Vec<_> = tiles
            .chunks(chunk)
            .map(|part| scope.spawn(|| work(part)))
            .collect();
        let mut merged = TileMap::new();
        for handle in handles {
            merged.extend(
                handle
                    .join()
                    .map_err(|_| EngineError::Io("region worker panicked".to_string()))??,
            );
        }
        Ok(merged)
    })
}

fn tile_origin(tile: u32, grid_w: u32) -> Vec2 {
    Vec2::new((tile % grid_w) as f32, (tile / grid_w) as f32) * TILE as f32
}

impl WatercolorEngine {
    /// Move, copy or erase the paint of the active layer inside `outline` (canvas pixels).
    ///
    /// Wet paint is dried first, because only dry paper can be cut and moved. The whole edit is a
    /// single undo step. Returns `false` when there was nothing to change.
    pub fn edit_region(
        &mut self,
        outline: &[Vec2],
        transform: Affine2,
        edit: RegionEdit,
    ) -> Result<bool, EngineError> {
        let usable = (3..=MAX_POLYGON_POINTS).contains(&outline.len())
            && outline
                .iter()
                .all(|p| p.is_finite() && p.abs().max_element() < 1e6)
            && transform.is_finite()
            && transform.matrix2.determinant().abs() > 1e-4;
        if !usable {
            return Err(EngineError::Io(
                "invalid selection outline or transform".to_string(),
            ));
        }
        if self.active_layer().locked {
            return Ok(false);
        }
        self.flush_pending_dabs_on_active();
        self.finalize_active_stroke_undo();

        let source_outline = Outline::new(outline.to_vec());
        let target_outline = Outline::new(
            outline
                .iter()
                .map(|&p| transform.transform_point2(p))
                .collect(),
        );
        let active = self.layers.active_index();
        let layer_id = self.active_layer().id;
        let grid = self.active_layer().medium.tile_pool().grid_dims();

        let mut targets = Vec::new();
        if edit != RegionEdit::Copy {
            targets.extend(source_outline.tiles(grid, 1.0));
        }
        if edit != RegionEdit::Erase {
            targets.extend(target_outline.tiles(grid, 1.0));
        }
        if targets.is_empty() {
            return Ok(false);
        }
        targets.sort_unstable();
        targets.dedup();

        let mut captured = source_outline.tiles(grid, 2.0);
        captured.extend_from_slice(&targets);
        captured.extend_from_slice(self.active_layer().medium.tile_pool().active_tiles());
        captured.sort_unstable();
        captured.dedup();

        let before = self.capture_layer_channels_compressed(active, Some(&captured), &CAPTURED);
        self.layers
            .active_mut()
            .medium
            .dry_instantly(&self.gpu.device, &self.gpu.queue);
        self.compositor.bump_dry_rt_gen();
        self.wet_pigment_tiles.remove(&layer_id);
        self.sim_accumulator = 0.0;
        let dry = self.capture_layer_channels_compressed(active, Some(&captured), &CAPTURED);

        let present: Vec<Dry> = DRY_CHANNELS
            .into_iter()
            .filter(|c| dry.keys().any(|k| k.channel == c.snapshot()))
            .collect();
        let inverse = transform.inverse();
        // Shrinking needs several samples per pixel, or thin strokes would break up.
        let shrink = inverse
            .matrix2
            .x_axis
            .length()
            .max(inverse.matrix2.y_axis.length());
        let taps = if edit == RegionEdit::Erase {
            1
        } else {
            (shrink - 0.01).ceil().clamp(1.0, 4.0) as usize
        };

        let edited = build_tiles(&targets, |part| {
            let mut source = Source {
                layer_id,
                grid,
                tiles: &dry,
                cache: HashMap::new(),
            };
            let mut out = TileMap::new();
            let mut sum = [0.0f32; 2 * CANONICAL_BAND_COUNT];
            let mut one = [0.0f32; 2 * CANONICAL_BAND_COUNT];
            for &tile in part {
                let origin = tile_origin(tile, grid.0);
                let cut = (edit != RegionEdit::Copy)
                    .then(|| source_outline.coverage(origin))
                    .flatten();
                let paste = (edit != RegionEdit::Erase)
                    .then(|| target_outline.coverage(origin))
                    .flatten();
                if cut.is_none() && paste.is_none() {
                    continue;
                }
                for &channel in &present {
                    let lanes = channel.lanes();
                    let mut values = match source.load(channel, tile)? {
                        Some(values) => values.to_vec(),
                        None => (0..TILE_PIXELS * lanes)
                            .map(|i| channel.empty(i % lanes))
                            .collect(),
                    };
                    for (i, px) in values.chunks_exact_mut(lanes).enumerate() {
                        if let Some(cut) = cut.as_ref().map(|c| c[i]).filter(|&c| c > 0.0) {
                            for (lane, v) in px.iter_mut().enumerate() {
                                *v += (channel.empty(lane) - *v) * cut;
                            }
                        }
                        let Some(cover) = paste.as_ref().map(|c| c[i]).filter(|&c| c > 0.0) else {
                            continue;
                        };
                        let corner = origin + Vec2::new((i % TILE) as f32, (i / TILE) as f32);
                        sum[..lanes].fill(0.0);
                        for tap in 0..taps * taps {
                            let offset = (Vec2::new((tap % taps) as f32, (tap / taps) as f32)
                                + 0.5)
                                / taps as f32;
                            source.sample(
                                channel,
                                inverse.transform_point2(corner + offset),
                                &mut one,
                            )?;
                            for (s, v) in sum[..lanes].iter_mut().zip(&one) {
                                *s += v / (taps * taps) as f32;
                            }
                        }
                        for (lane, s) in sum[..lanes].iter_mut().enumerate() {
                            *s = channel.empty(lane) + (*s - channel.empty(lane)) * cover;
                        }
                        channel.lay_over(px, &sum[..lanes]);
                    }
                    out.insert(
                        TileChannelKey {
                            layer_id,
                            tile_idx: tile,
                            channel: channel.snapshot(),
                        },
                        match channel.encode(&values) {
                            Some(raw) => CompressedTilePayload::from_raw_arc(&raw),
                            None => CompressedTilePayload::empty_arc(),
                        },
                    );
                }
            }
            Ok(out)
        });
        let edited = match edited {
            Ok(edited) => edited,
            Err(err) => {
                let (restore, _) = diff_layer_tile_maps(before, dry);
                self.apply_undo_state(None, &restore)?;
                return Err(err);
            }
        };

        let mut after = dry.clone();
        for (key, payload) in edited {
            if payload.lz4_bytes.is_some() {
                after.insert(key, payload);
            } else {
                after.remove(&key);
            }
        }
        let (_, to_apply) = diff_layer_tile_maps(dry, after.clone());
        self.apply_undo_state(None, &to_apply)?;
        let (before_tiles, after_tiles) = diff_layer_tile_maps(before, after);
        if before_tiles.is_empty() {
            return Ok(false);
        }
        self.undo_history.push(UndoDelta {
            label: match edit {
                RegionEdit::Move => "Transformar selección",
                RegionEdit::Copy => "Copiar selección",
                RegionEdit::Erase => "Borrar selección",
            }
            .to_string(),
            before_tiles,
            after_tiles,
            before_meta: None,
            after_meta: None,
        });
        self.refresh_telemetry(self.target_sim_hz());
        Ok(true)
    }

    /// Add a layer holding a Display P3 image (straight alpha), centred and scaled to fit.
    ///
    /// Each colour becomes an opaque film with a smooth reflectance spectrum, so the image reacts
    /// to glazes painted over it like any other dry paint.
    pub fn import_image_layer(
        &mut self,
        name: &str,
        rgba: &[u8],
        width: u32,
        height: u32,
    ) -> Result<usize, EngineError> {
        let pixels = (width as usize).checked_mul(height as usize);
        if width == 0 || height == 0 || pixels.and_then(|n| n.checked_mul(4)) != Some(rgba.len()) {
            return Err(EngineError::Io(
                "image size does not match its pixel data".to_string(),
            ));
        }
        let index = self.add_layer(name);
        if index == usize::MAX {
            return Err(EngineError::Io(
                "no room for another layer: delete or merge one first".to_string(),
            ));
        }
        let layer_id = self.layers[index].id;
        let grid = self.layers[index].medium.tile_pool().grid_dims();
        let (cw, ch) = self.config.canvas_preset.dimensions();
        let canvas = Vec2::new(cw as f32, ch as f32);
        let image = Vec2::new(width as f32, height as f32);
        let scale = (canvas / image).min_element();
        let corner = ((canvas - image * scale) * 0.5).round();
        let frame = Outline::new(vec![corner, corner + image * scale]);
        let taps = (1.0 / scale - 0.01).ceil().clamp(1.0, 8.0) as usize;
        let lut = spectral_lut();

        let texel = |x: i64, y: i64| -> [f32; 4] {
            let x = x.clamp(0, width as i64 - 1) as usize;
            let y = y.clamp(0, height as i64 - 1) as usize;
            let px = &rgba[(y * width as usize + x) * 4..][..4];
            let a = px[3] as f32 / 255.0;
            [
                px[0] as f32 / 255.0 * a,
                px[1] as f32 / 255.0 * a,
                px[2] as f32 / 255.0 * a,
                a,
            ]
        };
        let tiles = build_tiles(&frame.tiles(grid, 0.0), |part| {
            let mut out = TileMap::new();
            for &tile in part {
                let origin = tile_origin(tile, grid.0);
                let mut values = Vec::with_capacity(TILE_PIXELS * 2 * CANONICAL_BAND_COUNT);
                for i in 0..TILE_PIXELS {
                    let px = origin + Vec2::new((i % TILE) as f32, (i / TILE) as f32);
                    let mut sum = [0.0f32; 4];
                    for tap in 0..taps * taps {
                        let offset = (Vec2::new((tap % taps) as f32, (tap / taps) as f32) + 0.5)
                            / taps as f32;
                        let at = (px + offset - corner) / scale;
                        if at.cmplt(Vec2::ZERO).any() || at.cmpge(image).any() {
                            continue;
                        }
                        let at = at - 0.5;
                        let base = at.floor();
                        let f = at - base;
                        let (x, y) = (base.x as i64, base.y as i64);
                        for (dx, dy, w) in [
                            (0, 0, (1.0 - f.x) * (1.0 - f.y)),
                            (1, 0, f.x * (1.0 - f.y)),
                            (0, 1, (1.0 - f.x) * f.y),
                            (1, 1, f.x * f.y),
                        ] {
                            for (s, v) in sum.iter_mut().zip(texel(x + dx, y + dy)) {
                                *s += v * w / (taps * taps) as f32;
                            }
                        }
                    }
                    let alpha = sum[3].clamp(0.0, 1.0);
                    let r = if alpha > 1e-4 {
                        lut_sample(lut, [sum[0] / alpha, sum[1] / alpha, sum[2] / alpha])
                    } else {
                        [0.0; CANONICAL_BAND_COUNT]
                    };
                    values.extend(r.iter().map(|band| band * alpha));
                    values.extend([1.0 - alpha; CANONICAL_BAND_COUNT]);
                }
                if let Some(raw) = Dry::Film.encode(&values) {
                    out.insert(
                        TileChannelKey {
                            layer_id,
                            tile_idx: tile,
                            channel: SnapshotChannel::DryRt,
                        },
                        CompressedTilePayload::from_raw_arc(&raw),
                    );
                }
            }
            Ok(out)
        })?;
        self.apply_undo_state(None, &tiles)?;
        // One undo step removes the layer together with its picture.
        if let Some(mut delta) = self.undo_history.pop_undo() {
            delta.label = "Importar imagen".to_string();
            delta.after_tiles = tiles;
            self.undo_history.push_undo_without_clearing_redo(delta);
        }
        self.refresh_telemetry(self.target_sim_hz());
        Ok(index)
    }

    /// Change the sheet to the given window of the current one, in whole 64 px tiles.
    ///
    /// Negative origins or larger sizes add blank paper. Paint is moved tile by tile, so nothing is
    /// resampled. The undo history belongs to the old sheet and is discarded.
    pub fn crop_canvas(
        &mut self,
        x: i32,
        y: i32,
        width: u32,
        height: u32,
    ) -> Result<(), EngineError> {
        let (width, height) = validate_custom_canvas_dimensions(width, height)
            .map_err(|e| EngineError::Io(format!("invalid crop size: {e}")))?;
        let side = TILE as i32;
        if x % side != 0 || y % side != 0 || x.abs() > 8192 || y.abs() > 8192 {
            return Err(EngineError::Io(
                "crop origin must be aligned to 64 px".to_string(),
            ));
        }
        let (old_w, _) = self.config.canvas_preset.dimensions();
        let old_grid_w = old_w.div_ceil(TILE as u32) as i32;
        let (grid_w, grid_h) = (width as i32 / side, height as i32 / side);
        let mut archive = self.capture_archive_data_internal(false)?;
        // A size that matches a studio format keeps that format's paper scale.
        archive.manifest.canvas_preset = (0..=6)
            .filter_map(CanvasSizePreset::from_preset_code)
            .find(|preset| preset.dimensions() == (width, height))
            .unwrap_or(CanvasSizePreset::Custom { width, height });
        for layer in &mut archive.layer_archives {
            layer.tiles = std::mem::take(&mut layer.tiles)
                .into_iter()
                .filter_map(|((tile, channel), bytes)| {
                    let tx = tile as i32 % old_grid_w - x / side;
                    let ty = tile as i32 / old_grid_w - y / side;
                    ((0..grid_w).contains(&tx) && (0..grid_h).contains(&ty))
                        .then(|| (((ty * grid_w + tx) as u32, channel), bytes))
                })
                .collect();
        }
        self.apply_archive_data(archive)
    }
}

/// Internal reflectance for a cube of encoded Display P3 colours.
fn spectral_lut() -> &'static [[f32; CANONICAL_BAND_COUNT]] {
    static LUT: OnceLock<Vec<[f32; CANONICAL_BAND_COUNT]>> = OnceLock::new();
    LUT.get_or_init(|| {
        let n = SPECTRAL_LUT_SIDE;
        let linear = |i: usize| {
            let v = i as f32 / (n - 1) as f32;
            if v <= 0.04045 {
                v / 12.92
            } else {
                ((v + 0.055) / 1.055).powf(2.4)
            }
        };
        let k2 = saunderson_k2_for_water(0.0);
        (0..n * n * n)
            .map(|i| {
                let color = ColorP3 {
                    r: linear(i % n),
                    g: linear(i / n % n),
                    b: linear(i / (n * n)),
                };
                let external: Spectral8 = upsample_p3_to_smooth_reflectance(color);
                saunderson_inverse(&external, 0.03, k2).bands
            })
            .collect()
    })
}

fn lut_sample(lut: &[[f32; CANONICAL_BAND_COUNT]], rgb: [f32; 3]) -> [f32; CANONICAL_BAND_COUNT] {
    let n = SPECTRAL_LUT_SIDE;
    let cell = rgb.map(|v| {
        let p = v.clamp(0.0, 1.0) * (n - 1) as f32;
        let i = (p as usize).min(n - 2);
        (i, p - i as f32)
    });
    let mut out = [0.0; CANONICAL_BAND_COUNT];
    for corner in 0..8usize {
        let mut index = 0;
        let mut weight = 1.0;
        for (axis, &(i, f)) in cell.iter().enumerate() {
            let up = corner >> axis & 1;
            index += (i + up) * n.pow(axis as u32);
            weight *= if up == 1 { f } else { 1.0 - f };
        }
        for (o, v) in out.iter_mut().zip(&lut[index]) {
            *o += v * weight;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coverage_is_exact_inside_and_antialiased_on_the_edge() {
        let square = Outline::new(vec![
            Vec2::new(10.0, 10.0),
            Vec2::new(20.5, 10.0),
            Vec2::new(20.5, 30.0),
            Vec2::new(10.0, 30.0),
        ]);
        let c = square.coverage(Vec2::ZERO).expect("covered tile");
        assert_eq!(c[15 * TILE + 12], 1.0);
        assert_eq!(c[15 * TILE + 9], 0.0);
        assert!((c[15 * TILE + 20] - 0.5).abs() < 1e-6);
        let area: f32 = c.iter().sum();
        assert!((area - 210.0).abs() < 1e-3);
        assert!(square.coverage(Vec2::new(64.0, 0.0)).is_none());
    }

    #[test]
    fn lookup_cube_reproduces_colours_between_its_nodes() {
        let lut = spectral_lut();
        let k2 = saunderson_k2_for_water(0.0);
        // Nothing painted can be darker than the 3 % its surface reflects, about 0.19 encoded.
        for encoded in [[0.3, 0.5, 0.8], [0.93, 0.9, 0.86], [0.7, 0.45, 0.4]] {
            let bands = lut_sample(lut, encoded);
            let shown = engine_core::saunderson_apply(&Spectral8::new(bands), 0.03, k2);
            let back =
                engine_core::linear_p3_encode_transfer(engine_core::spectral_to_linear_p3(&shown));
            for (a, b) in encoded.iter().zip(back) {
                assert!((a - b).abs() < 0.02, "{encoded:?} came back as {back:?}");
            }
        }
    }
}
