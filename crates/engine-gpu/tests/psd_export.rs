//! Layered PSD export, read back with a minimal independent parser and recomposited the way a
//! Photoshop-compatible editor does it.

use engine_core::{CanvasSizePreset, ExportFormat, LayerBlendMode, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

struct Reader<'a>(&'a [u8]);

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> &'a [u8] {
        let (head, rest) = self.0.split_at(n);
        self.0 = rest;
        head
    }
    fn u8(&mut self) -> u8 {
        self.take(1)[0]
    }
    fn u16(&mut self) -> usize {
        u16::from_be_bytes(self.take(2).try_into().unwrap()) as usize
    }
    fn u32(&mut self) -> usize {
        u32::from_be_bytes(self.take(4).try_into().unwrap()) as usize
    }
    fn block(&mut self) -> Reader<'a> {
        let n = self.u32();
        Reader(self.take(n))
    }
}

fn unpack(mut data: &[u8], width: usize) -> Vec<u8> {
    let mut out = Vec::with_capacity(width);
    while let Some((&head, rest)) = data.split_first() {
        if head < 128 {
            let n = head as usize + 1;
            out.extend_from_slice(&rest[..n]);
            data = &rest[n..];
        } else {
            out.extend(std::iter::repeat_n(rest[0], 257 - head as usize));
            data = &rest[1..];
        }
    }
    assert_eq!(out.len(), width, "a packed row must decode to its width");
    out
}

fn read_planes(r: &mut Reader, width: usize, height: usize, planes: usize) -> Vec<Vec<u8>> {
    assert_eq!(r.u16(), 1, "PackBits compression");
    let counts: Vec<usize> = (0..height * planes).map(|_| r.u16()).collect();
    counts
        .chunks(height.max(1))
        .map(|rows| {
            rows.iter()
                .flat_map(|&n| unpack(r.take(n), width))
                .collect()
        })
        .collect()
}

struct Layer {
    rect: [usize; 4],
    key: [u8; 4],
    visible: bool,
    name: String,
    /// alpha, r, g, b
    planes: Vec<Vec<u8>>,
}

struct Psd {
    width: usize,
    height: usize,
    layers: Vec<Layer>,
    merged: Vec<Vec<u8>>,
}

fn parse(bytes: &[u8]) -> Psd {
    let mut r = Reader(bytes);
    assert_eq!(r.take(4), b"8BPS");
    assert_eq!(r.u16(), 1);
    r.take(6);
    assert_eq!(r.u16(), 3);
    let (height, width) = (r.u32(), r.u32());
    assert_eq!((r.u16(), r.u16()), (8, 3));
    assert!(r.block().0.is_empty());
    let mut resources = r.block();
    assert_eq!(resources.take(4), b"8BIM");
    assert_eq!(resources.u16(), 1039, "embedded ICC profile");

    let mut section = r.block();
    let mut info = section.block();
    let count = info.u16();
    let mut records = Vec::new();
    for _ in 0..count {
        let rect = [info.u32(), info.u32(), info.u32(), info.u32()];
        let channels: Vec<(usize, usize)> =
            (0..info.u16()).map(|_| (info.u16(), info.u32())).collect();
        assert_eq!(
            channels.iter().map(|c| c.0).collect::<Vec<_>>(),
            [0xFFFF, 0, 1, 2]
        );
        assert_eq!(info.take(4), b"8BIM");
        let key: [u8; 4] = info.take(4).try_into().unwrap();
        assert_eq!(info.u8(), 255);
        info.u8();
        let visible = info.u8() & 2 == 0;
        info.u8();
        let mut extra = info.block();
        assert!(extra.block().0.is_empty() && extra.block().0.is_empty());
        let n = extra.u8() as usize;
        extra.take(n + (4 - (n + 1) % 4) % 4);
        assert_eq!(extra.take(8), b"8BIMluni");
        let mut unicode = extra.block();
        let units: Vec<u16> = (0..unicode.u32()).map(|_| unicode.u16() as u16).collect();
        records.push((
            rect,
            channels,
            key,
            visible,
            String::from_utf16(&units).unwrap(),
        ));
    }
    let layers = records
        .into_iter()
        .map(|(rect, channels, key, visible, name)| {
            let [top, left, bottom, right] = rect;
            let planes = channels
                .iter()
                .map(|&(_, len)| {
                    let mut data = Reader(info.take(len));
                    if bottom == top {
                        return Vec::new();
                    }
                    let plane = read_planes(&mut data, right - left, bottom - top, 1);
                    assert!(data.0.is_empty());
                    plane.into_iter().next().unwrap()
                })
                .collect();
            Layer {
                rect,
                key,
                visible,
                name,
                planes,
            }
        })
        .collect();
    assert!(
        info.0.len() <= 1,
        "only padding may follow the channel data"
    );
    assert_eq!(section.u32(), 0);
    let merged = read_planes(&mut r, width, height, 3);
    assert!(r.0.is_empty(), "no trailing bytes");
    Psd {
        width,
        height,
        layers,
        merged,
    }
}

fn flatten(psd: &Psd) -> Vec<[f32; 3]> {
    let mut sheet = vec![[1.0f32; 3]; psd.width * psd.height];
    for layer in psd.layers.iter().filter(|l| l.visible) {
        let [top, left, bottom, right] = layer.rect;
        for y in top..bottom {
            for x in left..right {
                let i = (y - top) * (right - left) + x - left;
                let a = layer.planes[0][i] as f32 / 255.0;
                let px = &mut sheet[y * psd.width + x];
                for (c, below) in px.iter_mut().enumerate() {
                    let s = layer.planes[c + 1][i] as f32 / 255.0;
                    let blended = match &layer.key {
                        b"norm" => s,
                        b"mul " => *below * s,
                        b"scrn" => *below + s - *below * s,
                        other => panic!("unexpected blend key {other:?}"),
                    };
                    *below += (blended - *below) * a;
                }
            }
        }
    }
    sheet
}

fn wash(engine: &mut WatercolorEngine, pigment: PigmentId, y: f32, time: f64) {
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(pigment);
    engine.set_brush_size(150.0);
    engine.set_brush_water(0.6);
    engine.set_brush_load(0.8);
    let samples: Vec<_> = (0..=30)
        .map(|i| StrokeSample {
            x: 500.0 + i as f32 * 35.0,
            y,
            pressure: 0.8,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: time + i as f64 / 120.0,
            phase: match i {
                0 => StrokePhase::Down,
                30 => StrokePhase::Up,
                _ => StrokePhase::Move,
            },
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        })
        .collect();
    engine.push_stroke_samples(&samples);
    engine.dry_instantly();
}

#[test]
fn psd_keeps_layers_and_recomposes_to_the_painted_sheet() {
    let mut e = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 512,
        surface_height: 512,
        scale_factor: 1.0,
        paper_seed: 7,
    })
    .expect("headless engine");
    wash(&mut e, PigmentId::UltramarineBlue, 700.0, 0.0);
    e.add_layer("Árbol");
    wash(&mut e, PigmentId::YellowOchre, 780.0, 1.0);
    e.add_layer("Oculta");
    let hidden = e.active_layer_index();
    e.set_layer_blend_mode(hidden, LayerBlendMode::MultiplyGlaze);
    wash(&mut e, PigmentId::UltramarineBlue, 1200.0, 2.0);
    e.set_layer_visibility(hidden, false);
    let before = e.render_to_rgba8_display_p3(512, 512).expect("before");

    let path = std::env::var_os("AVPP_PSD_OUT")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::env::temp_dir().join(format!("avpp_psd_{}.psd", std::process::id()))
        });
    e.export_image(&path, ExportFormat::PhotoshopLayers)
        .expect("psd export");
    let psd = parse(&std::fs::read(&path).expect("read psd"));
    if std::env::var_os("AVPP_PSD_OUT").is_none() {
        let _ = std::fs::remove_file(&path);
    }

    assert_eq!((psd.width, psd.height), (2048, 2048));
    assert_eq!(psd.layers.len(), 4);
    assert_eq!(psd.layers[0].key, *b"norm");
    assert_eq!(psd.layers[2].name, "Árbol");
    let visible: Vec<_> = psd.layers.iter().map(|l| l.visible).collect();
    assert_eq!(visible, [true, true, true, false]);

    let sheet = flatten(&psd);
    let mut worst = 0.0f32;
    let mut sum = 0.0f64;
    for (i, px) in sheet.iter().enumerate() {
        for (c, value) in px.iter().enumerate() {
            let diff = (value * 255.0 - psd.merged[c][i] as f32).abs();
            worst = worst.max(diff);
            sum += diff as f64;
        }
    }
    let mean = sum / (sheet.len() * 3) as f64;
    eprintln!("psd recomposition: mean {mean:.3}/255, worst {worst:.1}/255");
    assert!(
        mean < 0.5 && worst < 6.0,
        "mean {mean:.3}, worst {worst:.1}"
    );
    assert_eq!(
        e.render_to_rgba8_display_p3(512, 512).expect("after"),
        before,
        "exporting must not change the open sheet"
    );
}
