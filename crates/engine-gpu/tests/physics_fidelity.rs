//! Headless GPU physics correctness & pictorial fidelity regression suite (Wave 2).
//!
//! Verifies all P0, P1, and P2 physical simulation invariants directly on Apple Silicon / wgpu:
//! 1. **P0 True `f32` water precision**: deep puddles (`free_w = 2.2`) measurably evaporate over
//!    600 steps even under slow drying (`0.25x`), eliminating `f16` half-ULP evaporation stall.
//! 2. **P0 Rate-independent physics (`dt` scaling + CFL substepping)**: 30 Hz (15 steps at `1/30s`),
//!    60 Hz (30 steps at `1/60s`), and 120 Hz (60 steps at `1/120s`) agree tightly in total water,
//!    settled pigment mass, and wet spread radius.
//! 3. **P1 Zero-flux reflective walls on unallocated tile boundaries**: a tilted puddle pressed
//!    against an unallocated neighbor tile conserves water mass cleanly without leaking, while
//!    keeping edge frontier flags active so neighbor tiles allocate and receive flow once synced.
//! 4. **P1 Curtis et al. (1997) §4.3 capillary diffusion into dry paper**: a flat-table (`g = 0`)
//!    wet wash organically creeps into dry cotton paper fibers, expanding the wet mask area and
//!    feathering along paper height and fiber anisotropy while conserving water mass.
//! 5. **P2 Multi-cycle wet/dry baking**: separating newly-settled vs previously-settled pigment
//!    with a ~0.10 floor prevents geometric lifting collapse on Ultramarine across 3 wet/dry cycles
//!    while high-staining Phthalo Blue still locks strongly into `dry_RT`.
//! 6. **P2 Stylus azimuth orientation**: `WatercolorFlat` and `WatercolorFilbert` orient their GPU
//!    footprints along stylus azimuth (`0` vs `pi/2`).
//! 7. **P2 Red-Black Gauss-Seidel SOR pressure solver**: produces finite, smooth, low-divergence
//!    interior shallow-water velocity fields with zero instability.

use std::collections::BTreeMap;
use std::f32::consts::FRAC_PI_2;

use engine_core::{
    PigmentCatalog, PigmentId, ProceduralColdPressSupport, SupportDescriptor, ToolKind, TILE_SIZE,
};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_media::{
    pack_f16x2, unpack_f16x2, DryingMode, MediumModule, RestoreTileEntry, TileChannelKind,
    WatercolorMedium, WatercolorSimParams, FLUID_FULL_TILE_BYTES, FLUID_HALF_TILE_BYTES,
    UNALLOCATED_SLOT,
};
use engine_stroke::{FootprintDab, PointerKind, StrokePhase, StrokeSample, DAB_FLAG_STROKE_START};

fn create_headless_device() -> (wgpu::Device, wgpu::Queue) {
    let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
    let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
        power_preference: wgpu::PowerPreference::HighPerformance,
        compatible_surface: None,
        force_fallback_adapter: false,
        apply_limit_buckets: false,
    }))
    .expect("headless GPU adapter required for physics fidelity tests");
    pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
        label: Some("physics_fidelity_device"),
        required_features: wgpu::Features::empty(),
        required_limits: adapter.limits(),
        experimental_features: wgpu::ExperimentalFeatures::disabled(),
        memory_hints: wgpu::MemoryHints::Performance,
        trace: wgpu::Trace::Off,
        ..Default::default()
    }))
    .expect("headless GPU device")
}

fn new_test_medium(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    size: u32,
    params: WatercolorSimParams,
) -> WatercolorMedium {
    let support = ProceduralColdPressSupport::generate(
        256,
        SupportDescriptor::cold_press_cotton(params.paper_px_per_mm, params.paper_seed as u64),
    );
    let catalog = PigmentCatalog::v1_full();
    WatercolorMedium::new(device, queue, size, size, &support, &catalog, params)
}

fn total_water_mass_f32(
    medium: &WatercolorMedium,
    device: &wgpu::Device,
    queue: &wgpu::Queue,
) -> (f64, f64) {
    let all_tiles: Vec<u32> = (0..medium.total_tile_count()).collect();
    let captured = medium
        .tiles()
        .capture_fluid_water_f32_tiles(device, queue, &all_tiles);
    let mut sum_free = 0.0f64;
    let mut sum_cap = 0.0f64;
    for (_, pixels) in captured {
        for [fw, cw] in pixels {
            assert!(
                fw.is_finite() && cw.is_finite(),
                "non-finite f32 water ({fw}, {cw})"
            );
            sum_free += fw.max(0.0) as f64;
            sum_cap += cw.max(0.0) as f64;
        }
    }
    (sum_free, sum_cap)
}

struct FieldSummary {
    free_water: f64,
    cap_water: f64,
    wet_pigment: f64,
    settled_pigment: f64,
    wet_mask_pixels: usize,
    cap_pixels: usize,
    rms_spread_radius: f64,
    max_wet_radius: f64,
    perimeter_radius_std: f64,
}

fn measure_field_summary(
    medium: &WatercolorMedium,
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    center: [f32; 2],
    pigment_bank: u8,
) -> FieldSummary {
    let (cw, ch) = medium.tiles().canvas_dims();
    let (gw, _) = medium.tiles().grid_dims();
    let all_tiles: Vec<u32> = (0..medium.total_tile_count()).collect();

    let water_f32_map: BTreeMap<u32, Vec<[f32; 2]>> = medium
        .tiles()
        .capture_fluid_water_f32_tiles(device, queue, &all_tiles)
        .into_iter()
        .collect();
    let mut keys = Vec::with_capacity(all_tiles.len() * 3);
    for &t in &all_tiles {
        keys.push((t, TileChannelKind::FluidFull));
        keys.push((t, TileChannelKind::WetBank(pigment_bank)));
        keys.push((t, TileChannelKind::SettledBank(pigment_bank)));
    }
    let raw_tiles = medium.tiles().capture_tiles_bytes(device, queue, &keys);

    let mut wet_mask_grid = vec![false; (cw * ch) as usize];
    let mut free_water = 0.0f64;
    let mut cap_water = 0.0f64;
    let mut wet_pigment = 0.0f64;
    let mut settled_pigment = 0.0f64;
    let mut wet_mask_pixels = 0usize;
    let mut cap_pixels = 0usize;
    let mut r2_weighted_sum = 0.0f64;
    let mut weight_sum = 0.0f64;
    let mut max_wet_radius = 0.0f64;

    for (&tile_idx, px_f32) in &water_f32_map {
        let tx = tile_idx % gw;
        let ty = tile_idx / gw;
        for ly in 0..TILE_SIZE {
            for lx in 0..TILE_SIZE {
                let px = tx * TILE_SIZE + lx;
                let py = ty * TILE_SIZE + ly;
                if px >= cw || py >= ch {
                    continue;
                }
                let [fw, cw_px] = px_f32[(ly * TILE_SIZE + lx) as usize];
                let fw = fw.max(0.0) as f64;
                let cw_px = cw_px.max(0.0) as f64;
                free_water += fw;
                cap_water += cw_px;
                if cw_px > 0.02 {
                    cap_pixels += 1;
                }
                let tot = fw + cw_px;
                if tot > 0.02 {
                    let dx = (px as f64 + 0.5) - center[0] as f64;
                    let dy = (py as f64 + 0.5) - center[1] as f64;
                    let r2 = dx * dx + dy * dy;
                    r2_weighted_sum += r2 * tot;
                    weight_sum += tot;
                }
            }
        }
    }

    for ((tile_idx, channel), bytes_opt) in raw_tiles {
        let Some(bytes) = bytes_opt else {
            continue;
        };
        match channel {
            TileChannelKind::FluidFull => {
                assert_eq!(bytes.len(), FLUID_FULL_TILE_BYTES as usize);
                let tx = tile_idx % gw;
                let ty = tile_idx / gw;
                for ly in 0..TILE_SIZE {
                    for lx in 0..TILE_SIZE {
                        let px = tx * TILE_SIZE + lx;
                        let py = ty * TILE_SIZE + ly;
                        if px >= cw || py >= ch {
                            continue;
                        }
                        let off = ((ly * TILE_SIZE + lx) as usize) * 4;
                        let w1 = u32::from_le_bytes([
                            bytes[off],
                            bytes[off + 1],
                            bytes[off + 2],
                            bytes[off + 3],
                        ]);
                        let [wet_m, _] = unpack_f16x2(w1);
                        if wet_m > 0.10 {
                            wet_mask_pixels += 1;
                            wet_mask_grid[(py * cw + px) as usize] = true;
                            let dx = (px as f64 + 0.5) - center[0] as f64;
                            let dy = (py as f64 + 0.5) - center[1] as f64;
                            max_wet_radius = max_wet_radius.max((dx * dx + dy * dy).sqrt());
                        }
                    }
                }
            }
            TileChannelKind::WetBank(b) if b == pigment_bank => {
                for chunk in bytes.as_chunks::<8>().0 {
                    let w0 = u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
                    let w1 = u32::from_le_bytes([chunk[4], chunk[5], chunk[6], chunk[7]]);
                    let [c0, c1] = unpack_f16x2(w0);
                    let [c2, c3] = unpack_f16x2(w1);
                    wet_pigment += (c0.max(0.0) + c1.max(0.0) + c2.max(0.0) + c3.max(0.0)) as f64;
                }
            }
            TileChannelKind::SettledBank(b) if b == pigment_bank => {
                for chunk in bytes.as_chunks::<8>().0 {
                    let w0 = u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
                    let w1 = u32::from_le_bytes([chunk[4], chunk[5], chunk[6], chunk[7]]);
                    let [c0, c1] = unpack_f16x2(w0);
                    let [c2, c3] = unpack_f16x2(w1);
                    settled_pigment +=
                        (c0.max(0.0) + c1.max(0.0) + c2.max(0.0) + c3.max(0.0)) as f64;
                }
            }
            _ => {}
        }
    }

    // Compute perimeter radial variance (non-zero for organic grain/anisotropy-modulated wet edges).
    let mut perim_radii: Vec<f64> = Vec::new();
    for py in 1..ch.saturating_sub(1) {
        for px in 1..cw.saturating_sub(1) {
            let idx = (py * cw + px) as usize;
            if wet_mask_grid[idx]
                && (!wet_mask_grid[idx - 1]
                    || !wet_mask_grid[idx + 1]
                    || !wet_mask_grid[idx - cw as usize]
                    || !wet_mask_grid[idx + cw as usize])
            {
                let dx = (px as f64 + 0.5) - center[0] as f64;
                let dy = (py as f64 + 0.5) - center[1] as f64;
                perim_radii.push((dx * dx + dy * dy).sqrt());
            }
        }
    }
    let perimeter_radius_std = if perim_radii.len() > 4 {
        let mean = perim_radii.iter().sum::<f64>() / perim_radii.len() as f64;
        let var = perim_radii
            .iter()
            .map(|r| (r - mean) * (r - mean))
            .sum::<f64>()
            / perim_radii.len() as f64;
        var.sqrt()
    } else {
        0.0
    };

    FieldSummary {
        free_water,
        cap_water,
        wet_pigment,
        settled_pigment,
        wet_mask_pixels,
        cap_pixels,
        rms_spread_radius: if weight_sum > 1e-6 {
            (r2_weighted_sum / weight_sum).sqrt()
        } else {
            0.0
        },
        max_wet_radius,
        perimeter_radius_std,
    }
}

fn step_medium_batch(
    medium: &mut WatercolorMedium,
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    steps: u32,
    dt_sec: f32,
) {
    let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("physics_fidelity_step_batch"),
    });
    medium.step_simulation_batch(device, queue, &mut enc, steps, dt_sec);
    queue.submit(Some(enc.finish()));
}

fn make_round_dab(
    pos: [f32; 2],
    vel: [f32; 2],
    radius: f32,
    pigment: PigmentId,
    start: bool,
) -> FootprintDab {
    FootprintDab {
        pos,
        vel,
        radius_major: radius,
        radius_minor: radius,
        angle_rad: vel[1].atan2(vel[0]),
        pressure: 0.85,
        water_amount: 0.88,
        pigment_load: 0.82,
        pigment_slot: pigment as u32,
        tool_kind: ToolKind::WatercolorRound as u32,
        flags: if start { DAB_FLAG_STROKE_START } else { 0 },
        tilt_factor: 0.0,
        bristle_seed: 0.35,
        tool_param: 1.0,
    }
}

/// **P0 Mandatory Test:** A deep puddle initialized at `free_w = 2.2` run for 600 simulation steps
/// (including slow drying `0.25x` where per-step evaporation `~0.00014` is 7x smaller than the
/// `f16` half-ULP `0.0009765` at `w = 2.2`) MUST measurably decrease in total water mass.
#[test]
fn p0_deep_puddle_f32_evaporation_does_not_underflow_at_2_2() {
    let (device, queue) = create_headless_device();

    let run_puddle = |drying_rate: f32| -> (f64, f64, f32, f32) {
        let params = WatercolorSimParams {
            drying_rate,
            gravity: [0.0, 0.0],
            ..WatercolorSimParams::default()
        };
        let mut medium = new_test_medium(&device, &queue, 256, params);

        // Allocate the center 2x2 tiles (tiles 5, 6, 9, 10 on a 4x4 grid) and initialize a
        // deep uniform puddle at `free_w = 2.2` across tile 5 (x=64..128, y=64..128).
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("alloc_deep_puddle"),
        });
        for ty in 0..4u32 {
            for tx in 0..4u32 {
                medium.tiles_mut().ensure_wet_tile_with_banks(
                    ty * 4 + tx,
                    0b0001,
                    &device,
                    &mut enc,
                );
            }
        }
        queue.submit(Some(enc.finish()));
        medium.tiles_mut().sync_gpu_metadata(&queue);

        let mut puddle = vec![[0.0f32; 4]; 4096];
        for ly in 12..52usize {
            for lx in 12..52usize {
                puddle[ly * 64 + lx] = [2.2, 0.32, 1.0, 0.0];
            }
        }
        // Tile index 5 = (tx=1, ty=1), pixel range [64..128, 64..128], center pixel (96, 96).
        medium.tiles_mut().write_fluid_tile_f32(&queue, 5, &puddle);

        let (free_0, cap_0) = total_water_mass_f32(&medium, &device, &queue);
        let total_0 = free_0 + cap_0;
        let center_0 = medium
            .tiles()
            .read_pixel_physical(&device, &queue, 96, 96)
            .free_water;

        // Run 600 simulation steps at 60 Hz in chunks of 100 steps.
        for _ in 0..6 {
            step_medium_batch(&mut medium, &device, &queue, 100, 1.0 / 60.0);
        }

        let (free_600, cap_600) = total_water_mass_f32(&medium, &device, &queue);
        let total_600 = free_600 + cap_600;
        let center_600 = medium
            .tiles()
            .read_pixel_physical(&device, &queue, 96, 96)
            .free_water;
        (total_0, total_600, center_0, center_600)
    };

    let (slow_init, slow_after, slow_c0, slow_c600) = run_puddle(0.25);
    let slow_loss_frac = (slow_init - slow_after) / slow_init;
    println!(
        "P0 f32 slow drying (0.25x, 600 steps): total {slow_init:.2} -> {slow_after:.2} (loss {:.2}%), center free_w {slow_c0:.4} -> {slow_c600:.4}",
        slow_loss_frac * 100.0
    );
    assert!(
        slow_c0 > 2.19 && slow_c0 < 2.21,
        "puddle center should initialize at 2.2 (got {slow_c0})"
    );
    assert!(
        slow_after < slow_init * 0.96,
        "slow-drying deep puddle (w=2.2) MUST measurably lose water over 600 steps (init={slow_init:.2}, after={slow_after:.2}, loss={:.3}%)",
        slow_loss_frac * 100.0
    );
    assert!(
        slow_c600 < slow_c0 - 0.05,
        "center deep-puddle free_w must drop measurably below 2.2 instead of stalling on f16 ULP ({slow_c0:.4} -> {slow_c600:.4})"
    );

    let (norm_init, norm_after, norm_c0, norm_c600) = run_puddle(1.0);
    let norm_loss_frac = (norm_init - norm_after) / norm_init;
    println!(
        "P0 f32 normal drying (1.0x, 600 steps): total {norm_init:.2} -> {norm_after:.2} (loss {:.2}%), center free_w {norm_c0:.4} -> {norm_c600:.4}",
        norm_loss_frac * 100.0
    );
    assert!(
        norm_after < norm_init * 0.85 && norm_loss_frac > slow_loss_frac * 2.5,
        "normal drying must evaporate strongly and faster than slow drying (norm_loss={:.2}%, slow_loss={:.2}%)",
        norm_loss_frac * 100.0,
        slow_loss_frac * 100.0
    );
}

/// **P0 Mandatory Test:** Compare 30 Hz (15 steps at `1/30s`) vs 60 Hz (30 steps at `1/60s`) and
/// 120 Hz (60 steps at `1/120s`) on identical wet strokes; total water, settled mass, and spread
/// radius must agree within tight tolerance.
#[test]
fn p0_rate_independent_30hz_vs_60hz_and_120hz_wash_agreement() {
    let (device, queue) = create_headless_device();

    let run_at_rate = |steps: u32, dt_sec: f32| -> FieldSummary {
        let params = WatercolorSimParams {
            drying_rate: 1.0,
            gravity: [0.35, 0.20],
            ..WatercolorSimParams::default()
        };
        let mut medium = new_test_medium(&device, &queue, 256, params);

        let dabs = [
            make_round_dab(
                [96.0, 96.0],
                [18.0, 6.0],
                18.0,
                PigmentId::UltramarineBlue,
                true,
            ),
            make_round_dab(
                [110.0, 100.0],
                [18.0, 6.0],
                18.0,
                PigmentId::UltramarineBlue,
                false,
            ),
            make_round_dab(
                [124.0, 104.0],
                [18.0, 6.0],
                18.0,
                PigmentId::UltramarineBlue,
                false,
            ),
        ];
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("rate_indep_stroke"),
        });
        medium.apply_dabs(&device, &queue, &mut enc, &dabs);
        queue.submit(Some(enc.finish()));

        // Drive frame-by-frame via `MediumModule::step_simulation` to exercise real per-frame CFL substepping!
        for _ in 0..steps {
            let mut step_enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("rate_indep_frame"),
            });
            medium.step_simulation(&device, &queue, &mut step_enc, dt_sec);
            queue.submit(Some(step_enc.finish()));
        }

        measure_field_summary(&medium, &device, &queue, [110.0, 100.0], 0)
    };

    let s30 = run_at_rate(15, 1.0 / 30.0);
    let s40 = run_at_rate(20, 1.0 / 40.0);
    let s60 = run_at_rate(30, 1.0 / 60.0);
    let s120 = run_at_rate(60, 1.0 / 120.0);

    let w30 = s30.free_water + s30.cap_water;
    let w40 = s40.free_water + s40.cap_water;
    let w60 = s60.free_water + s60.cap_water;
    let w120 = s120.free_water + s120.cap_water;

    let p30 = s30.wet_pigment + s30.settled_pigment;
    let p40 = s40.wet_pigment + s40.settled_pigment;
    let p60 = s60.wet_pigment + s60.settled_pigment;
    let p120 = s120.wet_pigment + s120.settled_pigment;

    let rel_diff = |a: f64, b: f64| -> f64 { (a - b).abs() / b.abs().max(1e-6) };

    let water_err_30_60 = rel_diff(w30, w60);
    let settled_err_30_60 = rel_diff(s30.settled_pigment, s60.settled_pigment);
    let radius_err_30_60 = rel_diff(s30.rms_spread_radius, s60.rms_spread_radius);

    let water_err_40_60 = rel_diff(w40, w60);
    let settled_err_40_60 = rel_diff(s40.settled_pigment, s60.settled_pigment);
    let radius_err_40_60 = rel_diff(s40.rms_spread_radius, s60.rms_spread_radius);

    let water_err_120_60 = rel_diff(w120, w60);
    let settled_err_120_60 = rel_diff(s120.settled_pigment, s60.settled_pigment);
    let radius_err_120_60 = rel_diff(s120.rms_spread_radius, s60.rms_spread_radius);

    println!(
        "P0 rate independence (0.5 s simulated):\n  30Hz: water={w30:.3}, tot_p={p30:.3}, settled={:.3}, rms_r={:.3}\n  40Hz: water={w40:.3}, tot_p={p40:.3}, settled={:.3}, rms_r={:.3}\n  60Hz: water={w60:.3}, tot_p={p60:.3}, settled={:.3}, rms_r={:.3}\n 120Hz: water={w120:.3}, tot_p={p120:.3}, settled={:.3}, rms_r={:.3}",
        s30.settled_pigment, s30.rms_spread_radius,
        s40.settled_pigment, s40.rms_spread_radius,
        s60.settled_pigment, s60.rms_spread_radius,
        s120.settled_pigment, s120.rms_spread_radius,
    );

    assert!(w60 > 50.0 && s60.settled_pigment > 1.0 && s60.rms_spread_radius > 5.0);

    // 30 Hz CFL-substeps cleanly to 2x 1/60 s -> near-exact match with 60 Hz!
    assert!(
        water_err_30_60 < 0.005,
        "30Hz vs 60Hz total water diverged: rel_err={water_err_30_60:.5}"
    );
    assert!(
        settled_err_30_60 < 0.005,
        "30Hz vs 60Hz settled pigment mass diverged: rel_err={settled_err_30_60:.5}"
    );
    assert!(
        radius_err_30_60 < 0.005,
        "30Hz vs 60Hz spread radius diverged: rel_err={radius_err_30_60:.5}"
    );
    assert!(
        rel_diff(p30, p60) < 0.001,
        "30Hz vs 60Hz total pigment mass must match"
    );

    // 40 Hz (substepped to 1/80 s) & 120 Hz (1/120 s) exercise true continuous dt scaling!
    assert!(
        water_err_40_60 < 0.005 && water_err_120_60 < 0.005,
        "40Hz/120Hz vs 60Hz total water diverged: err40={water_err_40_60:.5}, err120={water_err_120_60:.5}"
    );
    assert!(
        radius_err_40_60 < 0.005 && radius_err_120_60 < 0.005,
        "40Hz/120Hz vs 60Hz spread radius diverged: err40={radius_err_40_60:.5}, err120={radius_err_120_60:.5}"
    );
    assert!(
        rel_diff(p40, p60) < 0.002 && rel_diff(p120, p60) < 0.002,
        "total pigment mass must remain strictly conserved across 40Hz/60Hz/120Hz"
    );
    assert!(
        settled_err_40_60 < 0.04 && settled_err_120_60 < 0.06,
        "40Hz/120Hz vs 60Hz settled pigment diverged: err40={settled_err_40_60:.5}, err120={settled_err_120_60:.5}"
    );
}

/// **P1 Mandatory Test:** A wet puddle placed right against a tile boundary (`x = 50..64` in tile
/// `(0, 0)` while tile `(1, 0)` is unallocated) under strong tilted gravity (`+0.85` right) and
/// paused drying MUST conserve total water mass without leaking across the unallocated face,
/// while still setting `TILE_STAT_EDGE_RIGHT` so syncing allocates tile `(1, 0)` and unlocks flow.
#[test]
fn p1_zero_flux_walls_conserve_water_mass_at_unallocated_tile_boundary() {
    let (device, queue) = create_headless_device();
    let params = WatercolorSimParams {
        drying_rate: 1.0,
        gravity: [0.85, 0.0],
        ..WatercolorSimParams::default()
    };
    let mut medium = new_test_medium(&device, &queue, 256, params);
    medium.set_drying_mode(DryingMode::Paused);

    // Allocate ONLY tile (0, 0) (index 0 on a 4x4 grid); neighbor tile (1, 0) (index 1) stays UNALLOCATED!
    let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("alloc_boundary_tile_only"),
    });
    medium
        .tiles_mut()
        .ensure_wet_tile_with_banks(0, 0b0001, &device, &mut enc);
    queue.submit(Some(enc.finish()));
    medium.tiles_mut().sync_gpu_metadata(&queue);

    assert_eq!(
        medium.tiles().entries()[1].fluid_full_slot,
        UNALLOCATED_SLOT,
        "neighbor tile (1, 0) must start unallocated"
    );

    // Place puddle right against the right boundary x = 50..64, y = 16..48 of tile (0, 0).
    let mut tile0 = vec![[0.0f32; 4]; 4096];
    for ly in 16..48usize {
        for lx in 50..64usize {
            tile0[ly * 64 + lx] = [1.15, 0.26, 1.0, 0.0];
        }
    }
    medium.tiles_mut().write_fluid_tile_f32(&queue, 0, &tile0);

    let (f0, c0) = total_water_mass_f32(&medium, &device, &queue);
    let init_total = f0 + c0;

    // Step 60 frames with strong rightward gravity while tile (1, 0) remains UNALLOCATED!
    step_medium_batch(&mut medium, &device, &queue, 60, 1.0 / 60.0);
    assert_eq!(
        medium.tiles().entries()[1].fluid_full_slot,
        UNALLOCATED_SLOT,
        "tile (1, 0) stays unallocated before stats sync"
    );

    let (f60, c60) = total_water_mass_f32(&medium, &device, &queue);
    let after_wall_total = f60 + c60;
    let wall_rel_err = (after_wall_total - init_total).abs() / init_total;
    println!(
        "P1 zero-flux unallocated wall (60 steps, g=+0.85x): init={init_total:.3} -> walled={after_wall_total:.3} (rel_err={wall_rel_err:.6})"
    );
    assert!(
        wall_rel_err < 1e-3,
        "unallocated tile boundary must act as a strict zero-flux wall (init={init_total:.3}, after={after_wall_total:.3}, rel_err={wall_rel_err:.6})"
    );

    // Now sync tile stats: `TILE_STAT_EDGE_RIGHT` MUST still fire and allocate neighbor tile (1, 0)!
    medium.sync_tile_stats_blocking(&device, &queue);
    assert_ne!(
        medium.tiles().entries()[1].fluid_full_slot,
        UNALLOCATED_SLOT,
        "TILE_STAT_EDGE_RIGHT must still trigger sparse allocation of neighbor tile (1, 0)"
    );

    // Step 40 more frames: water must now flow across x=63->64 into tile (1, 0) while conserving mass!
    step_medium_batch(&mut medium, &device, &queue, 40, 1.0 / 60.0);
    let tile1_data = medium
        .tiles()
        .capture_fluid_water_f32_tiles(&device, &queue, &[1]);
    let tile1_water: f64 = tile1_data
        .iter()
        .flat_map(|(_, px)| px.iter())
        .map(|[fw, cw]| (*fw as f64) + (*cw as f64))
        .sum();
    let (f100, c100) = total_water_mass_f32(&medium, &device, &queue);
    let after_flow_total = f100 + c100;
    let flow_rel_err = (after_flow_total - init_total).abs() / init_total;
    println!(
        "P1 post-expansion flow into tile (1, 0): tile1_water={tile1_water:.3}, total={after_flow_total:.3} (rel_err={flow_rel_err:.6})"
    );
    assert!(
        tile1_water > 10.0,
        "once neighbor tile (1, 0) is allocated, tilted water must flow smoothly across the boundary (got {tile1_water:.3})"
    );
    assert!(
        flow_rel_err < 1e-3,
        "water mass must remain conserved across newly expanded tile boundary (rel_err={flow_rel_err:.6})"
    );
}

/// **P1 Mandatory Test:** Flat-table (`gravity = (0, 0)`) wet wash exhibits genuine Curtis et al.
/// (1997) §4.3 capillary water creeping into dry cotton paper fibers, measurably and organically
/// expanding the wet mask over simulation steps while conserving water mass.
#[test]
fn p1_capillary_diffusion_in_dry_paper_expands_flat_wash_organically() {
    let (device, queue) = create_headless_device();
    let params = WatercolorSimParams {
        drying_rate: 1.0,
        gravity: [0.0, 0.0],
        ..WatercolorSimParams::default()
    };
    let mut medium = new_test_medium(&device, &queue, 256, params);
    medium.set_drying_mode(DryingMode::Paused);

    // Allocate central 4 tiles (5, 6, 9, 10) covering [64..192, 64..192] around center (128, 128).
    let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("alloc_capillary_tiles"),
    });
    for &t in &[5u32, 6, 9, 10] {
        medium
            .tiles_mut()
            .ensure_wet_tile_with_banks(t, 0b0001, &device, &mut enc);
    }
    queue.submit(Some(enc.finish()));
    medium.tiles_mut().sync_gpu_metadata(&queue);

    // Paint a sharp r=16 disk centered at (128, 128): strictly 0.0 outside r=16!
    let center = [128.0f32, 128.0f32];
    let init_radius = 16.0f32;
    for &tile_idx in &[5u32, 6, 9, 10] {
        let tx = tile_idx % 4;
        let ty = tile_idx / 4;
        let mut px_buf = vec![[0.0f32; 4]; 4096];
        for ly in 0..64u32 {
            for lx in 0..64u32 {
                let gx = (tx * 64 + lx) as f32 + 0.5;
                let gy = (ty * 64 + ly) as f32 + 0.5;
                let dist = ((gx - center[0]).powi(2) + (gy - center[1]).powi(2)).sqrt();
                if dist <= init_radius {
                    px_buf[(ly * 64 + lx) as usize] = [0.78, 0.28, 1.0, 0.0];
                }
            }
        }
        medium
            .tiles_mut()
            .write_fluid_tile_f32(&queue, tile_idx, &px_buf);
    }

    let before = measure_field_summary(&medium, &device, &queue, center, 0);
    let init_water = before.free_water + before.cap_water;

    // Step 180 frames (3.0 s simulated) on a strictly flat table (`gravity = (0, 0)`).
    step_medium_batch(&mut medium, &device, &queue, 180, 1.0 / 60.0);

    let after = measure_field_summary(&medium, &device, &queue, center, 0);
    let after_water = after.free_water + after.cap_water;
    let mass_err = (after_water - init_water).abs() / init_water;

    println!(
        "P1 Curtis §4.3 flat capillary creep (g=0, 180 steps): wet_px {} -> {} (+{:.1}%), cap_px {} -> {}, max_r {:.2} -> {:.2}, perim_std={:.3}, mass_err={mass_err:.6}",
        before.wet_mask_pixels,
        after.wet_mask_pixels,
        (after.wet_mask_pixels as f64 / before.wet_mask_pixels.max(1) as f64 - 1.0) * 100.0,
        before.cap_pixels,
        after.cap_pixels,
        before.max_wet_radius,
        after.max_wet_radius,
        after.perimeter_radius_std,
    );

    assert!(
        after.wet_mask_pixels > (before.wet_mask_pixels as f64 * 1.25) as usize,
        "flat-table wash must organically expand its wet mask via capillary diffusion ({} -> {})",
        before.wet_mask_pixels,
        after.wet_mask_pixels
    );
    assert!(
        after.max_wet_radius >= before.max_wet_radius + 2.0,
        "wet-mask perimeter radius must grow by >= 2 px into dry fibers ({:.2} -> {:.2})",
        before.max_wet_radius,
        after.max_wet_radius
    );
    assert!(
        after.perimeter_radius_std > 0.25,
        "capillary creep must feather organically along paper grain/anisotropy (perim_std={:.3})",
        after.perimeter_radius_std
    );
    assert!(
        mass_err < 1e-3,
        "capillary wicking into dry paper must strictly conserve water mass (rel_err={mass_err:.6})"
    );
}

/// **P2 Test:** Separating newly-settled vs previously-settled pigment in `bake_dry.wgsl` with a
/// ~0.10 floor prevents geometric lifting collapse across 3 wet/dry cycles for low-staining
/// Ultramarine Blue while high-staining Phthalo Blue still locks strongly on Cycle 1.
#[test]
fn p2_bake_dry_multi_cycle_lifting_avoids_geometric_collapse() {
    let (device, queue) = create_headless_device();

    let run_cycles = |pigment: PigmentId| -> (f64, f64, f64, f64) {
        let mut medium = new_test_medium(&device, &queue, 256, WatercolorSimParams::default());
        let dab = make_round_dab([128.0, 128.0], [0.0, 0.0], 22.0, pigment, true);
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("bake_cycle_initial_dab"),
        });
        medium.apply_dabs(&device, &queue, &mut enc, &[dab]);
        queue.submit(Some(enc.finish()));

        let bank = (pigment as u8) / 4;
        let initial = measure_field_summary(&medium, &device, &queue, [128.0, 128.0], bank);
        let total_initial = initial.wet_pigment + initial.settled_pigment;

        // Cycle 1 dry
        medium.dry_instantly(&device, &queue);
        let c1 =
            measure_field_summary(&medium, &device, &queue, [128.0, 128.0], bank).settled_pigment;

        // Cycle 2: rewet cleanly with water brush (zero new pigment) -> step briefly -> dry
        let water_dab = FootprintDab {
            pos: [128.0, 128.0],
            vel: [0.0, 0.0],
            radius_major: 24.0,
            radius_minor: 24.0,
            angle_rad: 0.0,
            pressure: 0.75,
            water_amount: 0.75,
            pigment_load: 0.0,
            pigment_slot: pigment as u32,
            tool_kind: ToolKind::WaterBrush as u32,
            flags: DAB_FLAG_STROKE_START,
            tilt_factor: 0.0,
            bristle_seed: 0.1,
            tool_param: 1.0,
        };
        for _ in 0..1 {
            let mut e = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("bake_cycle2_rewet"),
            });
            medium.apply_dabs(&device, &queue, &mut e, &[water_dab]);
            queue.submit(Some(e.finish()));
            step_medium_batch(&mut medium, &device, &queue, 8, 1.0 / 60.0);
            medium.dry_instantly(&device, &queue);
        }
        let c2 =
            measure_field_summary(&medium, &device, &queue, [128.0, 128.0], bank).settled_pigment;

        // Cycle 3: rewet again -> dry
        {
            let mut e = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("bake_cycle3_rewet"),
            });
            medium.apply_dabs(&device, &queue, &mut e, &[water_dab]);
            queue.submit(Some(e.finish()));
            step_medium_batch(&mut medium, &device, &queue, 8, 1.0 / 60.0);
            medium.dry_instantly(&device, &queue);
        }
        let c3 =
            measure_field_summary(&medium, &device, &queue, [128.0, 128.0], bank).settled_pigment;

        (total_initial, c1, c2, c3)
    };

    let (u0, u1, u2, u3) = run_cycles(PigmentId::UltramarineBlue);
    let (p0, p1, _, _) = run_cycles(PigmentId::PhthaloBlue);

    println!(
        "P2 multi-cycle bake_dry:\n  Ultramarine (stain=0.22): init={u0:.2} -> c1={u1:.2} ({:.1}%) -> c2={u2:.2} -> c3={u3:.2} (c3/c1={:.1}%)\n  PhthaloBlue (stain=0.94): init={p0:.2} -> c1={p1:.2} ({:.1}%)",
        u1 / u0.max(1e-6) * 100.0,
        u3 / u1.max(1e-6) * 100.0,
        p1 / p0.max(1e-6) * 100.0,
    );

    assert!(
        u1 / u0 >= 0.55,
        "Ultramarine Cycle 1 must keep >= 55% liftable settled mass (got {:.1}%)",
        u1 / u0 * 100.0
    );
    assert!(
        u3 / u1 >= 0.72,
        "Ultramarine must retain >= 72% of Cycle 1 liftable mass across Cycles 2-3 (no geometric collapse; got {:.1}%)",
        u3 / u1 * 100.0
    );
    assert!(
        p1 / p0 <= 0.25,
        "high-staining Phthalo Blue must still lock >= 75% permanently into dry_RT on Cycle 1 (settled left {:.1}%)",
        p1 / p0 * 100.0
    );
}

/// **P2 Test:** Propagated stylus azimuth orients `WatercolorFlat` and `WatercolorFilbert` GPU
/// footprints horizontally at `azimuth = 0` and vertically at `azimuth = pi/2`.
#[test]
fn p2_flat_and_filbert_stylus_azimuth_orients_gpu_dab_footprint() {
    let measure_footprint_aspect = |tool: ToolKind, azimuth: f32| -> (f32, f32) {
        let mut engine = WatercolorEngine::new_headless(EngineConfig::default())
            .expect("headless WatercolorEngine");
        engine.set_tool(tool);
        engine.set_pigment(PigmentId::PhthaloBlue);
        engine.set_brush_size(96.0);
        engine.set_brush_water(0.55);
        engine.set_brush_load(0.92);

        // Single tilted tap (Down + stationary Up) so orientation comes strictly from stylus azimuth!
        let samples = [
            StrokeSample {
                x: 1024.0,
                y: 1024.0,
                pressure: 0.85,
                altitude: 0.60,
                azimuth,
                barrel_rotation: 0.0,
                time_sec: 0.01,
                phase: StrokePhase::Down,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            },
            StrokeSample {
                x: 1024.0,
                y: 1024.0,
                pressure: 0.85,
                altitude: 0.60,
                azimuth,
                barrel_rotation: 0.0,
                time_sec: 0.03,
                phase: StrokePhase::Up,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 0,
            },
        ];
        engine.push_stroke_samples(&samples);
        engine.tick_and_render(1.0 / 60.0).expect("render tap");

        let rgba = engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("readback P3 RGBA8");

        // Measure painted pixel bounding extents (pixels noticeably darker than bare paper luma ~241).
        let (mut min_x, mut max_x) = (512i32, 0i32);
        let (mut min_y, mut max_y) = (512i32, 0i32);
        let mut count = 0usize;
        for y in 200..312usize {
            for x in 200..312usize {
                let i = (y * 512 + x) * 4;
                let luma = 0.2126 * rgba[i] as f32
                    + 0.7152 * rgba[i + 1] as f32
                    + 0.0722 * rgba[i + 2] as f32;
                if luma < 220.0 {
                    min_x = min_x.min(x as i32);
                    max_x = max_x.max(x as i32);
                    min_y = min_y.min(y as i32);
                    max_y = max_y.max(y as i32);
                    count += 1;
                }
            }
        }
        assert!(
            count > 30,
            "expected visible painted dab for {tool:?} at az={azimuth:.2} (count={count})"
        );
        ((max_x - min_x + 1) as f32, (max_y - min_y + 1) as f32)
    };

    for tool in [ToolKind::WatercolorFlat, ToolKind::WatercolorFilbert] {
        let (w0, h0) = measure_footprint_aspect(tool, 0.0);
        let (w90, h90) = measure_footprint_aspect(tool, FRAC_PI_2);
        println!(
            "P2 azimuth orientation {tool:?}: az=0 -> {w0:.0}x{h0:.0}, az=pi/2 -> {w90:.0}x{h90:.0}"
        );
        assert!(
            w0 > h0 * 1.20,
            "{tool:?} at azimuth=0 must produce a wider horizontal footprint ({w0}x{h0})"
        );
        assert!(
            h90 > w90 * 1.20,
            "{tool:?} at azimuth=pi/2 must produce a taller vertical footprint ({w90}x{h90})"
        );
    }
}

/// **P2 Test:** Red-Black Gauss-Seidel SOR pressure solver keeps interior shallow-water velocities
/// finite, bounded, and low-divergence under active flow without checkerboard oscillation.
#[test]
fn p2_rbgs_pressure_solver_produces_low_divergence_stable_velocity_field() {
    let (device, queue) = create_headless_device();
    let params = WatercolorSimParams {
        drying_rate: 1.0,
        gravity: [0.6, 0.2],
        ..WatercolorSimParams::default()
    };
    let mut medium = new_test_medium(&device, &queue, 256, params);

    let dabs = [
        make_round_dab(
            [112.0, 128.0],
            [36.0, 0.0],
            26.0,
            PigmentId::UltramarineBlue,
            true,
        ),
        make_round_dab(
            [128.0, 128.0],
            [36.0, 0.0],
            26.0,
            PigmentId::UltramarineBlue,
            false,
        ),
        make_round_dab(
            [144.0, 128.0],
            [36.0, 0.0],
            26.0,
            PigmentId::UltramarineBlue,
            false,
        ),
    ];
    let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("rbgs_stroke"),
    });
    medium.apply_dabs(&device, &queue, &mut enc, &dabs);
    queue.submit(Some(enc.finish()));

    step_medium_batch(&mut medium, &device, &queue, 20, 1.0 / 60.0);

    // Inspect half-res velocity grid across all active tiles.
    let keys: Vec<(u32, TileChannelKind)> = (0..medium.total_tile_count())
        .map(|t| (t, TileChannelKind::FluidHalf))
        .collect();
    let captured = medium.tiles().capture_tiles_bytes(&device, &queue, &keys);
    let mut vx = vec![0.0f32; 128 * 128];
    let mut vy = vec![0.0f32; 128 * 128];
    let mut active_cells = 0usize;
    let mut max_speed = 0.0f32;
    let mut sum_speed = 0.0f64;

    for ((tile_idx, _), bytes_opt) in captured {
        let Some(bytes) = bytes_opt else {
            continue;
        };
        assert_eq!(bytes.len(), FLUID_HALF_TILE_BYTES as usize);
        let tx = tile_idx % 4;
        let ty = tile_idx / 4;
        for hy in 0..32u32 {
            for hx in 0..32u32 {
                let off = ((hy * 32 + hx) as usize) * 8;
                let w0 = u32::from_le_bytes([
                    bytes[off],
                    bytes[off + 1],
                    bytes[off + 2],
                    bytes[off + 3],
                ]);
                let w1 = u32::from_le_bytes([
                    bytes[off + 4],
                    bytes[off + 5],
                    bytes[off + 6],
                    bytes[off + 7],
                ]);
                let [u, v] = unpack_f16x2(w0);
                let [p, div] = unpack_f16x2(w1);
                assert!(
                    u.is_finite() && v.is_finite() && p.is_finite() && div.is_finite(),
                    "RB-GS fluid_half cell must stay strictly finite"
                );
                let gx = (tx * 32 + hx) as usize;
                let gy = (ty * 32 + hy) as usize;
                vx[gy * 128 + gx] = u;
                vy[gy * 128 + gx] = v;
                let spd = (u * u + v * v).sqrt();
                if spd > 0.05 {
                    active_cells += 1;
                    max_speed = max_speed.max(spd);
                    sum_speed += spd as f64;
                }
            }
        }
    }

    // Compute RMS discrete divergence inside the wet core around (128, 128) -> half-cell (64, 64).
    let mut div_sq_sum = 0.0f64;
    let mut core_count = 0usize;
    for gy in 58..70usize {
        for gx in 56..72usize {
            let d = 0.5 * (vx[gy * 128 + gx + 1] - vx[gy * 128 + gx - 1])
                + 0.5 * (vy[(gy + 1) * 128 + gx] - vy[(gy - 1) * 128 + gx]);
            div_sq_sum += (d * d) as f64;
            core_count += 1;
        }
    }
    let rms_div = (div_sq_sum / core_count.max(1) as f64).sqrt();
    let mean_speed = sum_speed / active_cells.max(1) as f64;
    let rel_div = rms_div / mean_speed.max(1e-3);
    println!(
        "P2 RB-GS pressure solver: active_cells={active_cells}, mean_speed={mean_speed:.2} px/s, max_speed={max_speed:.2} px/s, core_rms_div={rms_div:.3}, rel_div={rel_div:.3}"
    );
    assert!(active_cells > 50, "expected active flow cells in puddle");
    assert!(
        max_speed <= 52.0,
        "physical velocity must obey CFL speed clamp (<= 51 px/s, got {max_speed:.2})"
    );
    assert!(
        rel_div < 0.25,
        "RB-GS pressure projection must keep interior relative divergence low (rel_div={rel_div:.3})"
    );
}

fn encode_constant_conc_tile(c0: f32, c1: f32, c2: f32, c3: f32) -> Vec<u8> {
    let w0 = pack_f16x2(c0, c1).to_le_bytes();
    let w1 = pack_f16x2(c2, c3).to_le_bytes();
    let mut out = Vec::with_capacity(4096 * 8);
    for _ in 0..4096 {
        out.extend_from_slice(&w0);
        out.extend_from_slice(&w1);
    }
    out
}

/// **BL-019 Test 1:** Coalesced simulation substeps (`step_simulation_batch`) must advance
/// `sim.step_index` sequentially across every substep (`orig, orig + 1, ..., orig + step_count - 1`)
/// for both single-bank (`pigment_transport.wgsl`) and multi-bank (`pigment_transport_multi.wgsl`),
/// matching `N` separate 1-step dispatches bit-for-bit and avoiding frozen stochastic rounding stalls.
#[test]
fn coalesced_step_index_advances_across_substeps() {
    let (device, queue) = create_headless_device();

    for &banks_mask in &[0b0001u8, 0b0011u8] {
        let params = WatercolorSimParams {
            drying_rate: 1.0,
            gravity: [0.0, 0.0],
            granulation_strength: 0.0,
            edge_darkening_strength: 0.0,
            backrun_strength: 0.0,
            rewet_rate: 0.0,
            ..WatercolorSimParams::default()
        };

        let setup_medium = || -> WatercolorMedium {
            let mut m = new_test_medium(&device, &queue, 256, params);
            m.set_drying_mode(DryingMode::Paused);
            let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("alloc_coalesced_step_index"),
            });
            m.tiles_mut()
                .ensure_wet_tile_with_banks(5, banks_mask, &device, &mut enc);
            queue.submit(Some(enc.finish()));
            m.tiles_mut().sync_gpu_metadata(&queue);

            // Uniform saturated tile behind reflective walls so water stays steady while pigment
            // settles by sub-ULP increments (`~0.00012` < 0.5 * f16_ULP at `settled = 1.0`).
            let fluid = vec![[0.50f32, 0.65, 1.0, 0.0]; 4096];
            m.tiles_mut().write_fluid_tile_f32(&queue, 5, &fluid);

            let wet_tile = encode_constant_conc_tile(0.25, 0.0, 0.0, 0.0);
            let settled_tile = encode_constant_conc_tile(1.0, 0.0, 0.0, 0.0);
            let mut restore: Vec<RestoreTileEntry<'_>> = vec![
                ((5, TileChannelKind::WetBank(0)), Some(wet_tile.as_slice())),
                (
                    (5, TileChannelKind::SettledBank(0)),
                    Some(settled_tile.as_slice()),
                ),
            ];
            if banks_mask & 0b0010 != 0 {
                restore.push(((5, TileChannelKind::WetBank(1)), Some(wet_tile.as_slice())));
                restore.push((
                    (5, TileChannelKind::SettledBank(1)),
                    Some(settled_tile.as_slice()),
                ));
            }
            m.tiles_mut().restore_tiles_bytes(&device, &queue, &restore);
            m
        };

        let mut m_single = setup_medium();
        let mut m_coalesced = setup_medium();

        const STEPS: u32 = 24;
        for _ in 0..STEPS {
            step_medium_batch(&mut m_single, &device, &queue, 1, 1.0 / 60.0);
        }
        step_medium_batch(&mut m_coalesced, &device, &queue, STEPS, 1.0 / 60.0);

        let mut keys = vec![
            (5, TileChannelKind::WetBank(0)),
            (5, TileChannelKind::SettledBank(0)),
        ];
        if banks_mask & 0b0010 != 0 {
            keys.push((5, TileChannelKind::WetBank(1)));
            keys.push((5, TileChannelKind::SettledBank(1)));
        }
        let cap_single = m_single.tiles().capture_tiles_bytes(&device, &queue, &keys);
        let cap_coalesced = m_coalesced
            .tiles()
            .capture_tiles_bytes(&device, &queue, &keys);
        assert_eq!(cap_single.len(), cap_coalesced.len());

        for ((k_s, b_s), (k_c, b_c)) in cap_single.iter().zip(cap_coalesced.iter()) {
            assert_eq!(k_s, k_c);
            let bs = b_s.as_ref().expect("single-step tile present");
            let bc = b_c.as_ref().expect("coalesced tile present");
            assert_eq!(
                bs, bc,
                "coalesced {STEPS}-step batch must match {STEPS}x 1-step dispatches bit-for-bit on {k_s:?} (banks_mask={banks_mask:#b})"
            );
        }

        // With advancing `step_index`, most pixels cross the 1.0 f16 ULP over 24 substeps
        // (whereas frozen `step_index` stalls >85% of pixels at 1.0 forever).
        let settled_bytes = cap_coalesced
            .iter()
            .find(|(k, _)| *k == (5, TileChannelKind::SettledBank(0)))
            .and_then(|(_, b)| b.as_ref())
            .expect("settled bank 0 bytes");
        let advanced_count = settled_bytes
            .as_chunks::<8>()
            .0
            .iter()
            .filter(|chunk| {
                let w0 = u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
                let [c0, _] = unpack_f16x2(w0);
                c0 > 1.0
            })
            .count();
        assert!(
            advanced_count > (4096 * 70) / 100,
            "advancing step_index must advance >70% of pixels past 1.0 ULP in 24 substeps (got {advanced_count}/4096, banks_mask={banks_mask:#b})"
        );
    }
}

/// **BL-019 Test 2:** `evap_edge` reaction-diffusion PDE must be `dt`-invariant (60 Hz vs 120 Hz
/// radial profile agrees within 10% over equal physical time T = 0.5 s across a `64 px` tile seam)
/// and reflect cleanly at unallocated tile boundaries (`wall_*`) with zero artificial seam halos.
#[test]
fn evap_edge_dt_invariant_and_tile_seam_free() {
    let (device, queue) = create_headless_device();

    // Part A: Circle crossing x=128 and y=128 (64 px tile boundaries) at 60 Hz vs 120 Hz.
    let run_circle = |steps: u32, dt: f32| -> Vec<f32> {
        let params = WatercolorSimParams {
            drying_rate: 1.0,
            gravity: [0.0, 0.0],
            ..WatercolorSimParams::default()
        };
        let mut m = new_test_medium(&device, &queue, 256, params);
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("alloc_evap_circle"),
        });
        for &t in &[5u32, 6, 9, 10] {
            m.tiles_mut()
                .ensure_wet_tile_with_banks(t, 0b0001, &device, &mut enc);
        }
        queue.submit(Some(enc.finish()));
        m.tiles_mut().sync_gpu_metadata(&queue);

        let center = [128.0f32, 128.0f32];
        let radius = 24.0f32;
        for &tile_idx in &[5u32, 6, 9, 10] {
            let tx = tile_idx % 4;
            let ty = tile_idx / 4;
            let mut px_buf = vec![[0.0f32; 4]; 4096];
            for ly in 0..64u32 {
                for lx in 0..64u32 {
                    let gx = (tx * 64 + lx) as f32 + 0.5;
                    let gy = (ty * 64 + ly) as f32 + 0.5;
                    let d = ((gx - center[0]).powi(2) + (gy - center[1]).powi(2)).sqrt();
                    if d <= radius {
                        px_buf[(ly * 64 + lx) as usize] = [0.80, 0.25, 1.0, 0.0];
                    }
                }
            }
            m.tiles_mut()
                .write_fluid_tile_f32(&queue, tile_idx, &px_buf);
        }

        step_medium_batch(&mut m, &device, &queue, steps, dt);

        let keys: Vec<(u32, TileChannelKind)> = [5u32, 6, 9, 10]
            .into_iter()
            .map(|t| (t, TileChannelKind::FluidFull))
            .collect();
        let captured = m.tiles().capture_tiles_bytes(&device, &queue, &keys);
        let mut evap_grid = vec![0.0f32; 256 * 256];
        for ((tile_idx, _), bytes_opt) in captured {
            let bytes = bytes_opt.expect("FluidFull tile present");
            let tx = tile_idx % 4;
            let ty = tile_idx / 4;
            for ly in 0..64u32 {
                for lx in 0..64u32 {
                    let off = ((ly * 64 + lx) as usize) * 4;
                    let w = u32::from_le_bytes([
                        bytes[off],
                        bytes[off + 1],
                        bytes[off + 2],
                        bytes[off + 3],
                    ]);
                    let [_wet_m, evap_e] = unpack_f16x2(w);
                    let px = tx * 64 + lx;
                    let py = ty * 64 + ly;
                    evap_grid[(py * 256 + px) as usize] = evap_e;
                }
            }
        }
        evap_grid
    };

    let evap_60 = run_circle(30, 1.0 / 60.0);
    let evap_120 = run_circle(60, 1.0 / 120.0);

    let radial_profile = |grid: &[f32]| -> [f64; 24] {
        let mut sum = [0.0f64; 24];
        let mut cnt = [0usize; 24];
        for py in 96..160usize {
            for px in 96..160usize {
                let dx = (px as f64 + 0.5) - 128.0;
                let dy = (py as f64 + 0.5) - 128.0;
                let r = (dx * dx + dy * dy).sqrt().floor() as usize;
                if r < 24 {
                    sum[r] += grid[py * 256 + px] as f64;
                    cnt[r] += 1;
                }
            }
        }
        let mut avg = [0.0f64; 24];
        for r in 0..24 {
            avg[r] = if cnt[r] > 0 {
                sum[r] / cnt[r] as f64
            } else {
                0.0
            };
        }
        avg
    };

    let prof_60 = radial_profile(&evap_60);
    let prof_120 = radial_profile(&evap_120);
    let peak_60 = prof_60.iter().copied().fold(0.0f64, f64::max);
    assert!(
        peak_60 > 0.40 && prof_60[0] < 0.25,
        "expected strong perimeter evap_edge and low interior (peak={peak_60:.3}, center={:.3})",
        prof_60[0]
    );
    let max_rel_diff = prof_60
        .iter()
        .zip(prof_120.iter())
        .map(|(a, b)| (a - b).abs() / peak_60.max(1e-6))
        .fold(0.0f64, f64::max);
    println!(
        "BL-019 evap_edge 60Hz vs 120Hz: peak60={peak_60:.3}, peak120={:.3}, max_rel_diff={:.2}%",
        prof_120.iter().copied().fold(0.0f64, f64::max),
        max_rel_diff * 100.0
    );
    assert!(
        max_rel_diff < 0.10,
        "60 Hz vs 120 Hz evap_edge radial profile must agree within 10% (got {:.2}%)",
        max_rel_diff * 100.0
    );

    // Check internal tile seam x=127/128 inside the wet core has zero artificial darkening spike.
    for py in 122..134usize {
        let seam_val = evap_60[py * 256 + 128];
        let interior_val = evap_60[py * 256 + 124];
        assert!(
            (seam_val - interior_val).abs() < 0.05 && seam_val < 0.20,
            "allocated tile seam at ({}, {py}) must not show artificial evap_edge spike (seam={seam_val:.4}, interior={interior_val:.4})",
            128
        );
    }

    // Part B: Unallocated neighbor tile wall reflection (`wall_r` at lx=63 of tile 5 while tile 6 is unallocated).
    let params = WatercolorSimParams {
        drying_rate: 1.0,
        gravity: [0.0, 0.0],
        ..WatercolorSimParams::default()
    };
    let mut m_wall = new_test_medium(&device, &queue, 256, params);
    m_wall.set_drying_mode(DryingMode::Paused);
    let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("alloc_evap_wall_tile"),
    });
    m_wall
        .tiles_mut()
        .ensure_wet_tile_with_banks(5, 0b0001, &device, &mut enc);
    queue.submit(Some(enc.finish()));
    m_wall.tiles_mut().sync_gpu_metadata(&queue);

    // Wet strip `lx in 32..64, ly in 16..64` touching unallocated right tile `6` (`lx=63`) and
    // dry air along `lx=32` and `ly=16`.
    let mut tile5 = vec![[0.0f32; 4]; 4096];
    for ly in 16..64usize {
        for lx in 32..64usize {
            tile5[ly * 64 + lx] = [0.80, 0.25, 1.0, 0.0];
        }
    }
    m_wall.tiles_mut().write_fluid_tile_f32(&queue, 5, &tile5);
    step_medium_batch(&mut m_wall, &device, &queue, 30, 1.0 / 60.0);

    let cap =
        m_wall
            .tiles()
            .capture_tiles_bytes(&device, &queue, &[(5, TileChannelKind::FluidFull)]);
    let bytes = cap[0].1.as_ref().expect("tile 5 FluidFull");
    let read_evap = |lx: usize, ly: usize| -> f32 {
        let off = (ly * 64 + lx) * 4;
        let w = u32::from_le_bytes([bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]]);
        unpack_f16x2(w)[1]
    };
    let evap_dry_edge = read_evap(32, 40);
    let evap_wall_interior = read_evap(63, 40);
    let evap_wall_corner = read_evap(63, 18);
    let evap_near_wall_corner = read_evap(62, 18);
    println!(
        "BL-019 unallocated tile wall reflection: dry_edge={evap_dry_edge:.4}, wall_mid={evap_wall_interior:.4}, wall_near_top={evap_wall_corner:.4}, adj_near_top={evap_near_wall_corner:.4}"
    );
    assert!(
        evap_dry_edge > 0.50,
        "true dry-air boundary must have high evap_edge (got {evap_dry_edge:.4})"
    );
    assert!(
        evap_wall_interior < 0.02,
        "unallocated tile seam must reflect wet_m & evap_edge cleanly with zero fake perimeter halo (got {evap_wall_interior:.4})"
    );
    assert!(
        evap_wall_corner >= evap_near_wall_corner * 0.90,
        "unallocated tile seam must reflect evap_edge (Neumann) instead of acting as a 0-sink (wall={evap_wall_corner:.4}, adj={evap_near_wall_corner:.4})"
    );
}

/// **BL-019 Test 3:** When `has_settled == true` and `delta_settle == delta_rewet` (equilibrium,
/// `net_to_settled == 0.0`), both `pigment_transport.wgsl` and `pigment_transport_multi.wgsl` must
/// strictly conserve total pigment mass (`wet + settled`) instead of dropping `delta_settle`.
#[test]
fn pigment_mass_conserved_under_settlement_rewet_equilibrium() {
    let (device, queue) = create_headless_device();
    let catalog = PigmentCatalog::v1_full();
    let slots = catalog.to_gpu_slot_table();
    let dt = 1.0 / 60.0;

    // UltramarineBlue (slot 0, bank 0): solve `rewet_rate` so `settle_frac_0 == rewet_frac_0`
    // exactly in f32 when `free_w >= 0.55`, `granulation = 0`, `edge_darkening = 0`, `Paused`.
    let density0 = slots[0].phys_a[3];
    let stain0 = slots[0].phys_a[1];
    let eq_rewet_rate = (density0 * 0.045 * 0.65) / ((1.0 - stain0) * 0.34);

    // Bank 1 slot 4: compute matching equilibrium ratio `settled_1 / conc_1 = settle_frac_1 / rewet_frac_1`
    // so both banks in `pigment_transport_multi` start right at equilibrium.
    let density1 = slots[4].phys_a[3];
    let stain1 = slots[4].phys_a[1];
    let settle_frac_1 = (density1 * 0.045 * dt * 0.65).clamp(0.0, 0.85);
    let rewet_frac_1 = ((1.0 - stain1) * eq_rewet_rate * 0.34 * dt).clamp(0.0, 0.28);
    let settled1_eq = (0.50f32 * settle_frac_1 / rewet_frac_1.max(1e-6)).clamp(0.01, 4.0);

    for &banks_mask in &[0b0001u8, 0b0011u8] {
        let params = WatercolorSimParams {
            drying_rate: 1.0,
            gravity: [0.0, 0.0],
            granulation_strength: 0.0,
            edge_darkening_strength: 0.0,
            backrun_strength: 0.0,
            rewet_rate: eq_rewet_rate,
            ..WatercolorSimParams::default()
        };
        let mut medium = new_test_medium(&device, &queue, 256, params);
        medium.set_drying_mode(DryingMode::Paused);

        // Allocate ONLY tile 5: all 4 tile borders are reflective walls, keeping `free_w = 0.60`
        // and `cap_w = 0.65` constant across all 4096 pixels of tile 5.
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("alloc_eq_tile"),
        });
        medium
            .tiles_mut()
            .ensure_wet_tile_with_banks(5, banks_mask, &device, &mut enc);
        queue.submit(Some(enc.finish()));
        medium.tiles_mut().sync_gpu_metadata(&queue);

        let fluid = vec![[0.60f32, 0.65, 1.0, 0.0]; 4096];
        medium.tiles_mut().write_fluid_tile_f32(&queue, 5, &fluid);

        let wet0 = encode_constant_conc_tile(0.50, 0.0, 0.0, 0.0);
        let settled0 = encode_constant_conc_tile(0.50, 0.0, 0.0, 0.0);
        let wet1 = encode_constant_conc_tile(0.50, 0.0, 0.0, 0.0);
        let settled1 = encode_constant_conc_tile(settled1_eq, 0.0, 0.0, 0.0);
        let mut restore: Vec<RestoreTileEntry<'_>> = vec![
            ((5, TileChannelKind::WetBank(0)), Some(wet0.as_slice())),
            (
                (5, TileChannelKind::SettledBank(0)),
                Some(settled0.as_slice()),
            ),
        ];
        if banks_mask & 0b0010 != 0 {
            restore.push(((5, TileChannelKind::WetBank(1)), Some(wet1.as_slice())));
            restore.push((
                (5, TileChannelKind::SettledBank(1)),
                Some(settled1.as_slice()),
            ));
        }
        medium
            .tiles_mut()
            .restore_tiles_bytes(&device, &queue, &restore);

        let before_b0 = measure_field_summary(&medium, &device, &queue, [96.0, 96.0], 0);
        let before_b1 = if banks_mask & 0b0010 != 0 {
            Some(measure_field_summary(
                &medium,
                &device,
                &queue,
                [96.0, 96.0],
                1,
            ))
        } else {
            None
        };

        step_medium_batch(&mut medium, &device, &queue, 120, dt);

        let after_b0 = measure_field_summary(&medium, &device, &queue, [96.0, 96.0], 0);
        let tot0_before = before_b0.wet_pigment + before_b0.settled_pigment;
        let tot0_after = after_b0.wet_pigment + after_b0.settled_pigment;
        let rel_err_b0 = (tot0_after - tot0_before).abs() / tot0_before.max(1e-6);
        println!(
            "BL-019 pigment equilibrium (banks_mask={banks_mask:#b}) bank0: {tot0_before:.2} -> {tot0_after:.2} (rel_err={rel_err_b0:.6})"
        );
        assert!(
            rel_err_b0 < 1e-3,
            "bank 0 pigment mass must be conserved at delta_settle == delta_rewet equilibrium (before={tot0_before:.2}, after={tot0_after:.2}, rel_err={rel_err_b0:.6})"
        );

        if let Some(b1_before) = before_b1 {
            let b1_after = measure_field_summary(&medium, &device, &queue, [96.0, 96.0], 1);
            let tot1_before = b1_before.wet_pigment + b1_before.settled_pigment;
            let tot1_after = b1_after.wet_pigment + b1_after.settled_pigment;
            let rel_err_b1 = (tot1_after - tot1_before).abs() / tot1_before.max(1e-6);
            println!(
                "BL-019 pigment equilibrium (banks_mask={banks_mask:#b}) bank1: {tot1_before:.2} -> {tot1_after:.2} (rel_err={rel_err_b1:.6})"
            );
            assert!(
                rel_err_b1 < 1e-3,
                "bank 1 pigment mass must be conserved under pigment_transport_multi equilibrium (before={tot1_before:.2}, after={tot1_after:.2}, rel_err={rel_err_b1:.6})"
            );
        }
    }
}
