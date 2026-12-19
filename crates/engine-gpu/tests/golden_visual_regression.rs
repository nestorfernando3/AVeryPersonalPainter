//! Headless GPU Golden Image Visual Regression Suite (`docs/DIAGNOSTICO-MEJORAS.md` §3.8).
//!
//! Renders 3 deterministic Apple Silicon Metal scenes via `WatercolorEngine::new_headless`,
//! compares every rendered Display P3 RGBA8 pixel against committed baseline PNGs in
//! `crates/engine-gpu/tests/golden/` using exact **CIELAB ΔE (CIE76)** (`mean`, `p99`, `max`),
//! and writes a visual `[Golden | Actual | 8× Amplified ΔE]` diff PNG to
//! `target/golden_diffs/<scene>_diff.png` on any failure.
//!
//! To intentionally refresh committed baselines after deliberate physics or optics changes:
//! ```bash
//! AVPP_UPDATE_GOLDEN=1 RUSTUP_TOOLCHAIN=stable cargo test -p engine-gpu --test golden_visual_regression --release --locked
//! ```

use std::fs::{self, File};
use std::io::Cursor;
use std::path::{Path, PathBuf};

use engine_core::{CanvasSizePreset, LayerBlendMode, PigmentId, SupportKind, ToolKind};
use engine_gpu::document::encode_png_rgba8_display_p3;
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

const GOLDEN_WIDTH: u32 = 512;
const GOLDEN_HEIGHT: u32 = 512;
const GOLDEN_PAPER_SEED: u64 = 0x51A7_E90D;

/// CIELAB ΔE (CIE76) regression thresholds across Display P3 RGBA8 frames.
/// Deterministic Metal runs on the same GPU produce ΔE ≈ 0.0. Across Apple Silicon GPU
/// generations (e.g., M4 Pro vs virtualized `macos-15` Metal runner), wet-perimeter 1-ULP
/// threshold flips can perturb a handful of isolated boundary pixels (observed <= 13 pixels
/// out of 262,144 = 0.005%). Bounding `MAX_PIXELS_OVER_1DE` (`<= 64` = `0.024%`) together
/// with `MAX_OUTLIER_PIXEL_DELTA_E` (`<= 25.0`), `MAX_MEAN_DELTA_E`, and `MAX_P99_DELTA_E`
/// tolerates isolated cross-GPU rounding while catching any visible or localized patch regression.
const MAX_MEAN_DELTA_E: f64 = 0.25;
const MAX_P99_DELTA_E: f64 = 1.00;
const MAX_PIXELS_OVER_1DE: usize = 64;
const MAX_OUTLIER_PIXEL_DELTA_E: f64 = 25.0;
const MAX_ALPHA_DELTA: u8 = 2;

#[derive(Copy, Clone, Debug)]
struct DeltaEStats {
    mean_de: f64,
    p99_de: f64,
    max_de: f64,
    max_x: u32,
    max_y: u32,
    max_alpha_diff: u8,
    pixels_over_1de: usize,
    golden_at_max: [u8; 4],
    actual_at_max: [u8; 4],
}

fn golden_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("golden")
}

fn diff_output_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join("target")
        .join("golden_diffs")
}

fn should_update_goldens() -> bool {
    std::env::var("AVPP_UPDATE_GOLDEN")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(false)
}

// =============================================================================
// Exact Display P3 RGBA8 -> Linear Display P3 -> CIE XYZ (D65) -> CIELAB (CIE76)
// =============================================================================

#[inline]
fn decode_p3_oetf(channel: u8) -> f64 {
    let c = (channel as f64) / 255.0;
    if c <= 0.04045 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

/// Convert an 8-bit Display P3 RGB triplet to CIELAB `(L*, a*, b*)` under D65.
#[inline]
#[allow(clippy::excessive_precision)]
fn display_p3_u8_to_cielab(rgb: [u8; 3]) -> [f64; 3] {
    const XN: f64 = 0.9504559270516716;
    const YN: f64 = 1.0000000000000000;
    const ZN: f64 = 1.0890577507598784;
    const EPSILON: f64 = 216.0 / 24389.0; // (6/29)^3
    const KAPPA: f64 = 24389.0 / 27.0; // (29/3)^3

    let r = decode_p3_oetf(rgb[0]);
    let g = decode_p3_oetf(rgb[1]);
    let b = decode_p3_oetf(rgb[2]);

    // SMPTE EG 432-1 / Apple Display P3 Linear -> CIE XYZ (D65)
    let x = 0.4865709486482162 * r + 0.26566769316909306 * g + 0.1982172852343625 * b;
    let y = 0.2289745640697488 * r + 0.6917385218365064 * g + 0.079286914093745 * b;
    let z = 0.04511338185890264 * g + 1.043944368900976 * b;

    #[inline]
    fn f_lab(t: f64) -> f64 {
        if t > EPSILON {
            t.cbrt()
        } else {
            (KAPPA * t + 16.0) / 116.0
        }
    }

    let fx = f_lab((x / XN).max(0.0));
    let fy = f_lab((y / YN).max(0.0));
    let fz = f_lab((z / ZN).max(0.0));

    let l = 116.0 * fy - 16.0;
    let a = 500.0 * (fx - fy);
    let b_lab = 200.0 * (fy - fz);
    [l, a, b_lab]
}

#[inline]
fn cie76_delta_e(a_rgb: [u8; 3], b_rgb: [u8; 3]) -> f64 {
    if a_rgb == b_rgb {
        return 0.0;
    }
    let la = display_p3_u8_to_cielab(a_rgb);
    let lb = display_p3_u8_to_cielab(b_rgb);
    let dl = la[0] - lb[0];
    let da = la[1] - lb[1];
    let db = la[2] - lb[2];
    (dl * dl + da * da + db * db).sqrt()
}

fn compare_rgba8_images(
    width: u32,
    height: u32,
    golden: &[u8],
    actual: &[u8],
) -> (DeltaEStats, Vec<f64>) {
    let pixel_count = (width as usize) * (height as usize);
    assert_eq!(golden.len(), pixel_count * 4);
    assert_eq!(actual.len(), pixel_count * 4);

    let mut deltas = Vec::with_capacity(pixel_count);
    let mut sum_de = 0.0f64;
    let mut max_de = -1.0f64;
    let mut max_x = 0u32;
    let mut max_y = 0u32;
    let mut max_alpha_diff = 0u8;
    let mut pixels_over_1de = 0usize;
    let mut golden_at_max = [0u8; 4];
    let mut actual_at_max = [0u8; 4];

    for y in 0..height {
        for x in 0..width {
            let idx = ((y * width + x) * 4) as usize;
            let g_px = [
                golden[idx],
                golden[idx + 1],
                golden[idx + 2],
                golden[idx + 3],
            ];
            let a_px = [
                actual[idx],
                actual[idx + 1],
                actual[idx + 2],
                actual[idx + 3],
            ];
            let de = cie76_delta_e([g_px[0], g_px[1], g_px[2]], [a_px[0], a_px[1], a_px[2]]);
            let alpha_diff = g_px[3].abs_diff(a_px[3]);
            if alpha_diff > max_alpha_diff {
                max_alpha_diff = alpha_diff;
            }
            if de > 1.0 {
                pixels_over_1de += 1;
            }
            if de > max_de {
                max_de = de;
                max_x = x;
                max_y = y;
                golden_at_max = g_px;
                actual_at_max = a_px;
            }
            sum_de += de;
            deltas.push(de);
        }
    }

    let mut sorted = deltas.clone();
    sorted.sort_by(f64::total_cmp);
    let p99_idx = ((pixel_count as f64) * 0.99).floor() as usize;
    let p99_de = sorted[p99_idx.min(pixel_count.saturating_sub(1))];
    let mean_de = sum_de / (pixel_count.max(1) as f64);

    (
        DeltaEStats {
            mean_de,
            p99_de,
            max_de: max_de.max(0.0),
            max_x,
            max_y,
            max_alpha_diff,
            pixels_over_1de,
            golden_at_max,
            actual_at_max,
        },
        deltas,
    )
}

fn load_png_rgba8(path: &Path) -> Result<(u32, u32, Vec<u8>), String> {
    let bytes = fs::read(path).map_err(|e| format!("failed to read '{}': {e}", path.display()))?;
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_transformations(
        png::Transformations::EXPAND | png::Transformations::STRIP_16 | png::Transformations::ALPHA,
    );
    let mut reader = decoder
        .read_info()
        .map_err(|e| format!("failed to decode PNG header '{}': {e}", path.display()))?;
    let buf_size = reader
        .output_buffer_size()
        .ok_or_else(|| format!("invalid PNG buffer size for '{}'", path.display()))?;
    let mut buf = vec![0u8; buf_size];
    let info = reader
        .next_frame(&mut buf)
        .map_err(|e| format!("failed to decode PNG pixels '{}': {e}", path.display()))?;
    buf.truncate(info.buffer_size());
    if info.color_type != png::ColorType::Rgba || info.bit_depth != png::BitDepth::Eight {
        return Err(format!(
            "unsupported PNG pixel format {:?}/{:?} in '{}'",
            info.color_type,
            info.bit_depth,
            path.display()
        ));
    }
    Ok((info.width, info.height, buf))
}

fn save_png_rgba8_p3(path: &Path, width: u32, height: u32, rgba: &[u8]) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("create PNG output directory");
    }
    let encoded =
        encode_png_rgba8_display_p3(width, height, rgba).expect("encode Display P3 RGBA8 PNG");
    let mut file = File::create(path).expect("create PNG file");
    std::io::Write::write_all(&mut file, &encoded).expect("write PNG bytes");
}

/// Write a 3-panel visual diff (`[Golden | Actual | 8× Amplified ΔE Heatmap]`) to `diff_path`.
fn write_visual_diff_png(
    diff_path: &Path,
    width: u32,
    height: u32,
    golden: &[u8],
    actual: &[u8],
    per_pixel_de: &[f64],
) {
    let out_w = width * 3;
    let mut strip = vec![0u8; (out_w as usize) * (height as usize) * 4];
    for y in 0..height {
        for x in 0..width {
            let src = ((y * width + x) * 4) as usize;
            let px_i = (y * width + x) as usize;
            let de = per_pixel_de[px_i];

            // Panel 0: Golden reference
            let dst0 = ((y * out_w + x) * 4) as usize;
            strip[dst0..dst0 + 4].copy_from_slice(&golden[src..src + 4]);

            // Panel 1: Actual render
            let dst1 = ((y * out_w + width + x) * 4) as usize;
            strip[dst1..dst1 + 4].copy_from_slice(&actual[src..src + 4]);

            // Panel 2: 8x amplified CIELAB ΔE heatmap (dark indigo -> amber -> crimson)
            let norm = (de / 8.0).clamp(0.0, 1.0);
            let (hr, hg, hb) = if de < 1e-6 {
                (18u8, 22u8, 28u8)
            } else if norm < 0.5 {
                let t = norm * 2.0;
                (
                    (40.0 + 215.0 * t) as u8,
                    (120.0 + 115.0 * t) as u8,
                    (220.0 * (1.0 - t)) as u8,
                )
            } else {
                let t = (norm - 0.5) * 2.0;
                (255u8, (235.0 * (1.0 - t)) as u8, (30.0 * (1.0 - t)) as u8)
            };
            let dst2 = ((y * out_w + width * 2 + x) * 4) as usize;
            strip[dst2] = hr;
            strip[dst2 + 1] = hg;
            strip[dst2 + 2] = hb;
            strip[dst2 + 3] = 255;
        }
    }
    save_png_rgba8_p3(diff_path, out_w, height, &strip);
}

fn verify_or_update_golden(scene_name: &str, width: u32, height: u32, actual_rgba: &[u8]) {
    // Guard against accidentally committing or accepting a blank/flat image.
    let mut min_luma = 255.0f64;
    let mut max_luma = 0.0f64;
    for px in actual_rgba.as_chunks::<4>().0 {
        let luma = 0.2290 * px[0] as f64 + 0.6917 * px[1] as f64 + 0.0793 * px[2] as f64;
        min_luma = min_luma.min(luma);
        max_luma = max_luma.max(luma);
    }
    assert!(
        max_luma - min_luma > 30.0,
        "scene '{scene_name}' rendered nearly flat/blank (luma range {min_luma:.1}..{max_luma:.1})"
    );

    let golden_path = golden_dir().join(format!("{scene_name}.png"));
    if should_update_goldens() {
        save_png_rgba8_p3(&golden_path, width, height, actual_rgba);
        eprintln!(
            "[AVPP_UPDATE_GOLDEN] updated golden image '{}' ({width}x{height})",
            golden_path.display()
        );
        return;
    }

    let (gw, gh, golden_rgba) = load_png_rgba8(&golden_path).unwrap_or_else(|err| {
        panic!(
            "failed to load golden reference '{}': {err}\n\
             Run with AVPP_UPDATE_GOLDEN=1 to generate baseline goldens.",
            golden_path.display()
        )
    });

    let diff_path = diff_output_dir().join(format!("{scene_name}_diff.png"));
    if gw != width || gh != height {
        save_png_rgba8_p3(&diff_path, width, height, actual_rgba);
        panic!(
            "golden '{scene_name}' dimension mismatch: expected {gw}x{gh}, rendered {width}x{height}.\n\
             Saved rendered image to '{}'.",
            diff_path.display()
        );
    }

    let (stats, per_pixel_de) = compare_rgba8_images(width, height, &golden_rgba, actual_rgba);
    let passed = stats.mean_de <= MAX_MEAN_DELTA_E
        && stats.p99_de <= MAX_P99_DELTA_E
        && stats.pixels_over_1de <= MAX_PIXELS_OVER_1DE
        && stats.max_de <= MAX_OUTLIER_PIXEL_DELTA_E
        && stats.max_alpha_diff <= MAX_ALPHA_DELTA;

    if !passed {
        write_visual_diff_png(
            &diff_path,
            width,
            height,
            &golden_rgba,
            actual_rgba,
            &per_pixel_de,
        );
        panic!(
            "golden visual regression FAILED for scene '{scene_name}':\n\
             - mean ΔE (CIE76): {:.4} (limit <= {MAX_MEAN_DELTA_E:.2})\n\
             - p99  ΔE (CIE76): {:.4} (limit <= {MAX_P99_DELTA_E:.2})\n\
             - max  ΔE (CIE76): {:.4} (limit <= {MAX_OUTLIER_PIXEL_DELTA_E:.2}) at pixel ({}, {})\n\
             - golden RGBA at max: {:?}, actual RGBA at max: {:?}\n\
             - pixels > 1.0 ΔE: {} (limit <= {MAX_PIXELS_OVER_1DE}), max alpha diff: {} (limit <= {MAX_ALPHA_DELTA})\n\
             - visual diff written to: '{}'\n\
             If this visual change is intentional, run with AVPP_UPDATE_GOLDEN=1 to refresh.",
            stats.mean_de,
            stats.p99_de,
            stats.max_de,
            stats.max_x,
            stats.max_y,
            stats.golden_at_max,
            stats.actual_at_max,
            stats.pixels_over_1de,
            stats.max_alpha_diff,
            diff_path.display()
        );
    }

    eprintln!(
        "[golden OK] {scene_name}: mean ΔE={:.4}, p99 ΔE={:.4}, max ΔE={:.4} at ({}, {}), pixels>1ΔE={}",
        stats.mean_de, stats.p99_de, stats.max_de, stats.max_x, stats.max_y, stats.pixels_over_1de
    );
}

// =============================================================================
// Deterministic headless stroke helpers
// =============================================================================

fn make_headless_engine() -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: GOLDEN_WIDTH,
        surface_height: GOLDEN_HEIGHT,
        scale_factor: 1.0,
        paper_seed: GOLDEN_PAPER_SEED,
    })
    .expect("create headless WatercolorEngine for golden regression")
}

#[allow(clippy::too_many_arguments)]
fn stroke_line(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    steps: usize,
    pressure: f32,
    altitude: f32,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let azimuth = dy.atan2(dx);
    for i in 0..=steps {
        let t = i as f32 / steps.max(1) as f32;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        let taper = if i == 0 {
            0.78
        } else if i == steps {
            0.68
        } else {
            1.0
        };
        *time_base += 0.008;
        samples.push(StrokeSample {
            x: p0[0] + dx * t,
            y: p0[1] + dy * t,
            pressure: (pressure * taper).clamp(0.08, 1.0),
            altitude,
            azimuth,
            barrel_rotation: 0.0,
            time_sec: *time_base,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        });
    }
    engine.push_stroke_samples(&samples);
}

fn stroke_dwell_drop(
    engine: &mut WatercolorEngine,
    center: [f32; 2],
    radius: f32,
    steps: usize,
    pressure: f32,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    for i in 0..=steps {
        let t = i as f32 / steps.max(1) as f32;
        let angle = t * core::f32::consts::TAU;
        let r = radius * (1.0 - 0.5 * t);
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        *time_base += 0.010;
        samples.push(StrokeSample {
            x: center[0] + r * angle.cos(),
            y: center[1] + r * angle.sin(),
            pressure,
            altitude: 1.25,
            azimuth: angle,
            barrel_rotation: 0.0,
            time_sec: *time_base,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        });
    }
    engine.push_stroke_samples(&samples);
}

// =============================================================================
// Golden Visual Regression Scenes
// =============================================================================

/// Scene 1: Wet-on-wet watercolor wash + 2-pigment spectral blend (PB29 + PY110) + water bloom.
#[test]
fn golden_scene_1_wet_watercolor_wash_blend() {
    let mut engine = make_headless_engine();
    engine.set_support(SupportKind::ColdPressCotton, 0.35);
    let mut t = 0.0f64;

    // Ultramarine Blue (PB29) lush wet wash
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(240.0);
    engine.set_brush_water(0.88);
    engine.set_brush_load(0.82);
    stroke_line(
        &mut engine,
        [340.0, 460.0],
        [1680.0, 1460.0],
        42,
        0.86,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(12, 1.0 / 60.0);

    // Indian Yellow (PY110) wet crossing wash -> natural spectral green overlap
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(210.0);
    engine.set_brush_water(0.84);
    engine.set_brush_load(0.86);
    stroke_line(
        &mut engine,
        [1660.0, 480.0],
        [380.0, 1520.0],
        42,
        0.88,
        1.20,
        &mut t,
    );
    engine.step_simulation_headless(70, 1.0 / 60.0);

    // Clean WaterBrush bloom drop inside the blended intersection
    engine.set_tool(ToolKind::WaterBrush);
    engine.set_brush_size(150.0);
    engine.set_brush_water(0.96);
    stroke_dwell_drop(&mut engine, [1024.0, 990.0], 24.0, 16, 0.92, &mut t);
    engine.step_simulation_headless(50, 1.0 / 60.0);

    let rgba = engine
        .render_to_rgba8_display_p3(GOLDEN_WIDTH, GOLDEN_HEIGHT)
        .expect("render golden scene 1");
    verify_or_update_golden(
        "wet_watercolor_wash_blend",
        GOLDEN_WIDTH,
        GOLDEN_HEIGHT,
        &rgba,
    );
}

/// Scene 2: Dry graphite (2H / 2B / 6B + kneaded eraser) + transparent wet watercolor glaze
/// over cold-press cotton paper.
#[test]
fn golden_scene_2_graphite_underdrawing_watercolor_glaze() {
    let mut engine = make_headless_engine();
    engine.set_support(SupportKind::ColdPressCotton, 0.42);
    let mut t = 0.0f64;

    // Delicate 2H graphite architectural study lines
    engine.set_tool(ToolKind::Graphite2H);
    engine.set_brush_size(16.0);
    for row in 0..4 {
        let y = 320.0 + row as f32 * 95.0;
        stroke_line(
            &mut engine,
            [260.0, y],
            [1760.0, y + 40.0],
            36,
            0.80,
            1.40,
            &mut t,
        );
    }

    // Expressive 2B cross-hatching
    engine.set_tool(ToolKind::Graphite2B);
    engine.set_brush_size(24.0);
    for col in 0..5 {
        let x = 420.0 + col as f32 * 290.0;
        stroke_line(
            &mut engine,
            [x, 300.0],
            [x - 120.0, 1560.0],
            38,
            0.84,
            1.30,
            &mut t,
        );
    }

    // Soft tilted 6B graphite side-shading band + kneaded eraser lift
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(64.0);
    stroke_line(
        &mut engine,
        [300.0, 1280.0],
        [1720.0, 1280.0],
        40,
        0.90,
        0.52,
        &mut t,
    );
    engine.set_tool(ToolKind::KneadedEraser);
    engine.set_brush_size(72.0);
    stroke_line(
        &mut engine,
        [820.0, 1180.0],
        [1200.0, 1380.0],
        20,
        0.85,
        1.10,
        &mut t,
    );

    // Transparent warm Yellow Ochre + Alizarin Crimson washes painted over waterproof graphite
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::YellowOchre);
    engine.set_brush_size(240.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.74);
    stroke_line(
        &mut engine,
        [340.0, 740.0],
        [1700.0, 740.0],
        40,
        0.84,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(36, 1.0 / 60.0);
    engine.dry_instantly();

    // Crisp transparent Alizarin Crimson glaze overlapping dried ochre & graphite
    engine.set_tool(ToolKind::WatercolorFlat);
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_size(190.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.78);
    stroke_line(
        &mut engine,
        [680.0, 420.0],
        [1360.0, 1620.0],
        38,
        0.86,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(48, 1.0 / 60.0);

    let rgba = engine
        .render_to_rgba8_display_p3(GOLDEN_WIDTH, GOLDEN_HEIGHT)
        .expect("render golden scene 2");
    verify_or_update_golden(
        "graphite_underdrawing_watercolor_glaze",
        GOLDEN_WIDTH,
        GOLDEN_HEIGHT,
        &rgba,
    );
}

/// Scene 3: Multi-layer spectral composite exercising `Normal`, `MultiplyGlaze`, and
/// `ScreenLight` blend modes with fractional layer opacities over warm cream cotton paper.
#[test]
fn golden_scene_3_multilayer_multiply_screen_opacity() {
    let mut engine = make_headless_engine();
    engine.set_support(SupportKind::WarmCreamCotton, 0.72);
    let mut t = 0.0f64;

    // Layer 0 (Normal, opacity 1.0): Warm Burnt Sienna + Yellow Ochre base wash
    engine.rename_layer(0, "Base Terracota");
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::BurntSienna);
    engine.set_brush_size(280.0);
    engine.set_brush_water(0.80);
    engine.set_brush_load(0.84);
    stroke_line(
        &mut engine,
        [320.0, 560.0],
        [1720.0, 560.0],
        36,
        0.88,
        1.18,
        &mut t,
    );
    stroke_line(
        &mut engine,
        [320.0, 1024.0],
        [1720.0, 1024.0],
        36,
        0.88,
        1.18,
        &mut t,
    );
    engine.step_simulation_headless(36, 1.0 / 60.0);
    engine.dry_instantly();

    // Layer 1 (MultiplyGlaze, opacity 0.78): Deep Phthalo Blue + Viridian translucent glaze
    let layer1 = engine.add_layer("Veladura Multiplicar");
    assert!(engine.select_layer(layer1));
    assert!(engine.set_layer_blend_mode(layer1, LayerBlendMode::MultiplyGlaze));
    engine.set_layer_opacity(layer1, 0.78);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::PhthaloBlue);
    engine.set_brush_size(230.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.80);
    stroke_line(
        &mut engine,
        [680.0, 280.0],
        [680.0, 1740.0],
        40,
        0.86,
        1.15,
        &mut t,
    );
    engine.set_pigment(PigmentId::ViridianGreen);
    stroke_line(
        &mut engine,
        [1360.0, 280.0],
        [1360.0, 1740.0],
        40,
        0.86,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(36, 1.0 / 60.0);
    engine.dry_instantly();

    // Layer 2 (ScreenLight, opacity 0.62): Luminous Titanium White + Lemon Yellow highlight veil
    let layer2 = engine.add_layer("Luz Pantalla");
    assert!(engine.select_layer(layer2));
    assert!(engine.set_layer_blend_mode(layer2, LayerBlendMode::ScreenLight));
    engine.set_layer_opacity(layer2, 0.62);

    engine.set_tool(ToolKind::GouacheOpaque);
    engine.set_pigment(PigmentId::LemonYellow);
    engine.set_brush_size(190.0);
    engine.set_brush_water(0.42);
    engine.set_brush_load(0.92);
    stroke_line(
        &mut engine,
        [360.0, 1480.0],
        [1680.0, 420.0],
        42,
        0.90,
        1.15,
        &mut t,
    );
    engine.set_pigment(PigmentId::TitaniumWhite);
    engine.set_brush_size(150.0);
    stroke_line(
        &mut engine,
        [440.0, 820.0],
        [1600.0, 1320.0],
        38,
        0.88,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(24, 1.0 / 60.0);

    let rgba = engine
        .render_to_rgba8_display_p3(GOLDEN_WIDTH, GOLDEN_HEIGHT)
        .expect("render golden scene 3");
    verify_or_update_golden(
        "multilayer_multiply_screen_opacity",
        GOLDEN_WIDTH,
        GOLDEN_HEIGHT,
        &rgba,
    );
}

/// Self-check for the CIELAB ΔE (CIE76) colorimetry metric and visual diff PNG generator.
#[test]
fn golden_cielab_delta_e_metric_and_diff_writer_self_check() {
    // D65 white maps to L*=100, a*=0, b*=0; black maps to L*=0, a*=0, b*=0.
    let white = display_p3_u8_to_cielab([255, 255, 255]);
    assert!((white[0] - 100.0).abs() < 1e-4 && white[1].abs() < 1e-4 && white[2].abs() < 1e-4);
    let black = display_p3_u8_to_cielab([0, 0, 0]);
    assert!(black[0].abs() < 1e-4 && black[1].abs() < 1e-4 && black[2].abs() < 1e-4);
    assert!((cie76_delta_e([255, 255, 255], [0, 0, 0]) - 100.0).abs() < 1e-4);

    // Identical images yield exact zero ΔE.
    let img_a = [200u8, 120, 60, 255].repeat(16);
    let (stats_eq, _) = compare_rgba8_images(4, 4, &img_a, &img_a);
    assert_eq!(stats_eq.mean_de, 0.0);
    assert_eq!(stats_eq.p99_de, 0.0);
    assert_eq!(stats_eq.max_de, 0.0);

    // Perturbing one pixel at (2, 1) reports exact coordinates and writes a readable diff PNG.
    let mut img_b = img_a.clone();
    let (px_x, px_y, w) = (2usize, 1usize, 4usize);
    let idx = (px_y * w + px_x) * 4;
    img_b[idx] = 40;
    img_b[idx + 1] = 220;
    img_b[idx + 2] = 240;
    let (stats_diff, per_px) = compare_rgba8_images(4, 4, &img_a, &img_b);
    assert_eq!((stats_diff.max_x, stats_diff.max_y), (2, 1));
    assert!(stats_diff.max_de > 40.0);
    assert_eq!(stats_diff.pixels_over_1de, 1);

    let tmp_diff = std::env::temp_dir().join(format!(
        "avpp_golden_self_check_diff_{}.png",
        std::process::id()
    ));
    write_visual_diff_png(&tmp_diff, 4, 4, &img_a, &img_b, &per_px);
    let (dw, dh, _) = load_png_rgba8(&tmp_diff).expect("read back self-check diff PNG");
    assert_eq!((dw, dh), (12, 4));
    let _ = fs::remove_file(&tmp_diff);
}
