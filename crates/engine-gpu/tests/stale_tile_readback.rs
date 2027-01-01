//! Regression tests for tiles erased by late GPU statistics.
//!
//! The engine learns which tiles have dried from an asynchronous GPU readback. When the GPU falls
//! behind, that readback can describe a tile as it was *before* fresh paint reached it. Retiring
//! the tile on that evidence erased 64 px blocks of paint. `poll_async_readback` only consumes
//! results when called, so these tests hold two "tile is dry" readbacks in flight for as long as
//! they need and reproduce the race without depending on GPU speed.

use engine_core::{
    PigmentCatalog, PigmentId, ProceduralColdPressSupport, SupportDescriptor, ToolKind, TILE_SIZE,
};
use engine_media::{MediumModule, TileChannelKind, WatercolorMedium, WatercolorSimParams};
use engine_stroke::{FootprintDab, DAB_FLAG_STROKE_START};

const CANVAS: u32 = 512;
const GRID: u32 = CANVAS / TILE_SIZE;
/// Interior tile whose fate every test tracks.
const TILE: u32 = 3 * GRID + 3;
const DT: f32 = 1.0 / 60.0;

struct Rig {
    device: wgpu::Device,
    queue: wgpu::Queue,
    medium: WatercolorMedium,
}

impl Rig {
    fn new() -> Self {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
            apply_limit_buckets: false,
        }))
        .expect("headless GPU adapter");
        let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("stale_tile_readback_device"),
            required_features: wgpu::Features::empty(),
            required_limits: adapter.limits(),
            experimental_features: wgpu::ExperimentalFeatures::disabled(),
            memory_hints: wgpu::MemoryHints::Performance,
            trace: wgpu::Trace::Off,
            ..Default::default()
        }))
        .expect("headless GPU device");
        let params = WatercolorSimParams {
            gravity: [0.0, 0.0],
            ..WatercolorSimParams::default()
        };
        let support = ProceduralColdPressSupport::generate(
            256,
            SupportDescriptor::cold_press_cotton(params.paper_px_per_mm, params.paper_seed as u64),
        );
        let medium = WatercolorMedium::new(
            &device,
            &queue,
            CANVAS,
            CANVAS,
            &support,
            &PigmentCatalog::v1_full(),
            params,
        );
        Self {
            device,
            queue,
            medium,
        }
    }

    fn encode(
        &mut self,
        f: impl FnOnce(&mut WatercolorMedium, &wgpu::Device, &wgpu::Queue, &mut wgpu::CommandEncoder),
    ) {
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor { label: None });
        f(&mut self.medium, &self.device, &self.queue, &mut enc);
        self.queue.submit(Some(enc.finish()));
    }

    fn step(&mut self, steps: u32) {
        self.encode(|m, d, q, e| m.step_simulation_batch(d, q, e, steps, DT));
    }

    /// Activate `TILE` with neither water nor pigment, like the halo around a brush footprint.
    fn activate_blank_tile(&mut self) {
        self.encode(|m, d, q, e| {
            m.tiles_mut().ensure_wet_tile_with_banks(TILE, 0b0001, d, e);
            m.tiles_mut().sync_gpu_metadata(q);
        });
    }

    /// Fill both staging slots with statistics that report `TILE` as dry and leave them in flight.
    fn hold_two_dry_readbacks(&mut self) {
        for _ in 0..2 {
            self.step(4);
            let mut enc = self
                .device
                .create_command_encoder(&wgpu::CommandEncoderDescriptor { label: None });
            let slot = self
                .medium
                .encode_stats_readback_if_due(&mut enc, false)
                .expect("free staging slot");
            self.queue.submit(Some(enc.finish()));
            self.medium.arm_stats_readback(slot);
        }
    }

    fn paint_tile(&mut self) {
        let center = [
            (TILE % GRID) as f32 * TILE_SIZE as f32 + TILE_SIZE as f32 * 0.5,
            (TILE / GRID) as f32 * TILE_SIZE as f32 + TILE_SIZE as f32 * 0.5,
        ];
        let dab = FootprintDab {
            pos: center,
            vel: [0.0, 0.0],
            radius_major: 18.0,
            radius_minor: 18.0,
            angle_rad: 0.0,
            pressure: 0.85,
            water_amount: 0.88,
            pigment_load: 0.82,
            pigment_slot: PigmentId::UltramarineBlue as u32,
            tool_kind: ToolKind::WatercolorRound as u32,
            flags: DAB_FLAG_STROKE_START,
            tilt_factor: 0.0,
            bristle_seed: 0.35,
            tool_param: 1.0,
        };
        self.encode(|m, d, q, e| m.apply_dabs(d, q, e, &[dab]));
    }

    /// Let the GPU finish and consume both held readbacks, as a late frame would.
    fn deliver_readbacks(&mut self) {
        self.device
            .poll(wgpu::PollType::wait_indefinitely())
            .expect("GPU idle");
        for _ in 0..2 {
            self.medium.poll_async_readback(&self.device, &self.queue);
        }
    }

    fn wet_channels(&self) -> Vec<(u32, TileChannelKind, Vec<u8>)> {
        let keys = [
            (TILE, TileChannelKind::FluidHalf),
            (TILE, TileChannelKind::FluidFull),
            (TILE, TileChannelKind::WetBank(0)),
            (TILE, TileChannelKind::SettledBank(0)),
        ];
        self.medium
            .tiles()
            .capture_tiles_bytes(&self.device, &self.queue, &keys)
            .into_iter()
            .filter_map(|((t, ch), bytes)| bytes.map(|b| (t, ch, b)))
            .collect()
    }

    /// Deliver the held readbacks and require the wet paint on `TILE` to survive untouched.
    fn assert_paint_survives_delivery(&mut self, context: &str) {
        let before = self.wet_channels();
        assert!(
            before
                .iter()
                .any(|(_, ch, b)| matches!(ch, TileChannelKind::WetBank(0))
                    && b.iter().any(|&x| x != 0)),
            "{context}: test setup must leave wet pigment on the tile"
        );
        self.deliver_readbacks();
        assert!(
            self.medium.tiles().is_active_tile(TILE),
            "{context}: stale statistics retired a freshly painted tile"
        );
        assert!(
            self.wet_channels() == before,
            "{context}: stale statistics changed the paint on the tile"
        );
    }
}

#[test]
fn late_readback_does_not_erase_paint_laid_after_it_was_recorded() {
    let mut rig = Rig::new();
    rig.activate_blank_tile();
    rig.hold_two_dry_readbacks();
    rig.paint_tile();
    rig.step(12);
    rig.assert_paint_survives_delivery("late readback");
}

#[test]
fn readback_from_before_clear_does_not_erase_new_paint() {
    let mut rig = Rig::new();
    rig.activate_blank_tile();
    // Push the pre-clear step counter well past anything the new strokes will reach.
    rig.step(60);
    rig.hold_two_dry_readbacks();
    rig.medium.clear_with_device(&rig.device, &rig.queue);
    rig.paint_tile();
    rig.step(12);
    rig.assert_paint_survives_delivery("readback from before clear");
}

#[test]
fn readback_from_before_undo_does_not_erase_restored_paint() {
    let mut rig = Rig::new();
    rig.paint_tile();
    rig.step(4);
    let painted = rig.wet_channels();
    rig.medium.clear_with_device(&rig.device, &rig.queue);

    rig.activate_blank_tile();
    rig.step(12);
    rig.hold_two_dry_readbacks();
    // Undo, redo and document loading write tile bytes directly, without any brush dab.
    let restore: Vec<_> = painted
        .iter()
        .map(|(t, ch, b)| ((*t, *ch), Some(b.as_slice())))
        .collect();
    rig.medium
        .tiles_mut()
        .restore_tiles_bytes(&rig.device, &rig.queue, &restore);
    rig.medium.refresh_wet_state();
    rig.assert_paint_survives_delivery("readback from before undo");
}

/// The guard must not keep dry tiles alive: statistics recorded after the paint still retire them.
#[test]
fn fresh_readbacks_still_retire_dry_tiles() {
    let mut rig = Rig::new();
    rig.activate_blank_tile();
    rig.step(12);
    rig.hold_two_dry_readbacks();
    rig.deliver_readbacks();
    assert!(
        !rig.medium.tiles().is_active_tile(TILE),
        "a blank tile must retire once current statistics confirm it is dry"
    );
}
