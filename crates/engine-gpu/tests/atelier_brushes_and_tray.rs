//! Visual & quantitative Apple Silicon GPU verification suite for:
//! 1. All 18 physical studio brushes (`target/atelier_verify_18_brushes.png`, 1536x1024 3x6 gallery)
//! 2. Sculpted Glazed-Porcelain Mixing Table + all 4 tool modes (`target/atelier_verify_mixing_table.png`, 512x512)
//! 3. Live GPU `render_brush_preview_rgba8` contact sheet (`target/atelier_verify_previews_grid.png`, all 18 strips)

use std::fs::File;
use std::io::BufWriter;
use std::path::{Path, PathBuf};
use std::time::Instant;

use engine_core::{
    BrushDynamics, CanvasSizePreset, MixingTrayToolMode, PigmentId, StudioTheme, SupportKind,
    ToolKind, ViewportSafeInsets,
};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

fn workspace_target_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join("target")
}

fn save_rgba8_png(path: &Path, width: u32, height: u32, rgba: &[u8]) {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).expect("create target dir");
    }
    let file = File::create(path).expect("create png file");
    let writer = BufWriter::new(file);
    let mut encoder = png::Encoder::new(writer, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut png_writer = encoder.write_header().expect("write png header");
    png_writer
        .write_image_data(rgba)
        .expect("write png image data");
}

#[allow(clippy::too_many_arguments)]
fn stroke_s_curve(
    engine: &mut WatercolorEngine,
    x0: f32,
    x1: f32,
    y_mid: f32,
    amp: f32,
    steps: usize,
    p_start: f32,
    p_peak: f32,
    p_end: f32,
    alt_start: f32,
    alt_end: f32,
    az_override: Option<f32>,
    dt_start: f64,
    dt_end: f64,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let n = steps.max(2) as f32;
    for i in 0..=steps {
        let u = i as f32 / n;
        let x = x0 + (x1 - x0) * u;
        let y = y_mid - amp * (u * core::f32::consts::TAU).sin();
        let dx = x1 - x0;
        let dy = -amp * core::f32::consts::TAU * (u * core::f32::consts::TAU).cos();
        let azimuth = az_override.unwrap_or_else(|| dy.atan2(dx));
        let bell = (u * core::f32::consts::PI).sin().max(0.0).powf(0.85);
        let edge_p = p_start + (p_end - p_start) * u;
        let pressure = (edge_p + (p_peak - edge_p) * bell).clamp(0.10, 1.0);
        let altitude = alt_start + (alt_end - alt_start) * u;
        let dt = dt_start + (dt_end - dt_start) * (u as f64) * (u as f64);
        *time_base += dt;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        samples.push(StrokeSample {
            x,
            y,
            pressure,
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

#[allow(clippy::too_many_arguments)]
fn stroke_line(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    steps: usize,
    pressure: f32,
    altitude: f32,
    az_override: Option<f32>,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let azimuth = az_override.unwrap_or_else(|| dy.atan2(dx));
    for i in 0..=steps {
        let u = i as f32 / steps.max(1) as f32;
        *time_base += 0.010;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        samples.push(StrokeSample {
            x: p0[0] + dx * u,
            y: p0[1] + dy * u,
            pressure,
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

fn roi_stats_rect(
    rgba: &[u8],
    img_w: u32,
    img_h: u32,
    x0: u32,
    y0: u32,
    x1: u32,
    y1: u32,
) -> ([f32; 3], f32, f32, f32, f32) {
    let xa = x0.min(img_w - 1);
    let ya = y0.min(img_h - 1);
    let xb = x1.min(img_w - 1);
    let yb = y1.min(img_h - 1);
    let mut sum = [0.0f64; 3];
    let mut lumas = Vec::new();
    for y in ya..=yb {
        for x in xa..=xb {
            let idx = ((y * img_w + x) * 4) as usize;
            let r = rgba[idx] as f64;
            let g = rgba[idx + 1] as f64;
            let b = rgba[idx + 2] as f64;
            sum[0] += r;
            sum[1] += g;
            sum[2] += b;
            lumas.push((0.2290 * r + 0.6917 * g + 0.0793 * b) as f32);
        }
    }
    let n = lumas.len().max(1) as f64;
    let rgb = [
        (sum[0] / n) as f32,
        (sum[1] / n) as f32,
        (sum[2] / n) as f32,
    ];
    let mean = lumas.iter().copied().sum::<f32>() / n as f32;
    let var = lumas.iter().map(|&l| (l - mean) * (l - mean)).sum::<f32>() / n as f32;
    let min_l = lumas.iter().copied().fold(f32::INFINITY, f32::min);
    let max_l = lumas.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    (rgb, mean, var.sqrt(), min_l, max_l)
}

#[test]
fn atelier_verify_18_brushes_gallery() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas3x2Landscape, // 3072 x 2048 -> 1536 x 1024 exact 2:1
        surface_width: 1536,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x51A7_E90D,
    })
    .expect("create headless WatercolorEngine for 18-brush gallery");

    // 3 columns x 6 rows across 3072 x 2048
    let col_w = 3072.0f32 / 3.0;
    let row_h = 2048.0f32 / 6.0;
    let cell_box = |idx: usize| -> (f32, f32, f32) {
        let col = (idx % 3) as f32;
        let row = (idx / 3) as f32;
        let x0 = col * col_w + 110.0;
        let x1 = (col + 1.0) * col_w - 110.0;
        let yc = (row + 0.5) * row_h;
        (x0, x1, yc)
    };

    let mut t = 0.0f64;

    // Step 1: Lay down the dark dry Ultramarine underwash band in the GouacheOpaque cell (idx 10) first!
    {
        let (x0, x1, yc) = cell_box(10);
        engine.set_tool(ToolKind::WatercolorMop);
        engine.set_pigment(PigmentId::UltramarineBlue);
        engine.set_brush_size(150.0);
        engine.set_brush_water(0.76);
        engine.set_brush_load(0.90);
        stroke_line(
            &mut engine,
            [x0 + 40.0, yc],
            [x0 + (x1 - x0) * 0.58, yc],
            28,
            0.90,
            1.28,
            None,
            &mut t,
        );
        engine.step_simulation_headless(18, 1.0 / 60.0);
        engine.dry_instantly();
    }

    // Step 2: Paint all 18 studio instruments cleanly in their dedicated cells!
    for (idx, tool) in ToolKind::ALL.into_iter().enumerate() {
        if tool.is_masking() {
            continue;
        }
        let (x0, x1, yc) = cell_box(idx);
        match tool {
            ToolKind::WatercolorRound => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::UltramarineBlue);
                engine.set_brush_size(110.0);
                engine.set_brush_water(0.76);
                engine.set_brush_load(0.84);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    62.0,
                    44,
                    0.22,
                    0.95,
                    0.18,
                    1.32,
                    1.15,
                    None,
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::WatercolorMop => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::CobaltBlue);
                engine.set_brush_size(185.0);
                engine.set_brush_water(0.88);
                engine.set_brush_load(0.72);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    48.0,
                    38,
                    0.34,
                    0.95,
                    0.28,
                    1.28,
                    1.18,
                    None,
                    0.012,
                    0.012,
                    &mut t,
                );
            }
            ToolKind::WatercolorFlat => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::ViridianGreen);
                engine.set_brush_size(132.0);
                engine.set_brush_water(0.62);
                engine.set_brush_load(0.88);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    60.0,
                    44,
                    0.46,
                    0.94,
                    0.36,
                    0.75,
                    0.75,
                    Some(0.68),
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::WatercolorLiner => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::BurntSienna);
                engine.set_brush_size(42.0);
                engine.set_brush_water(0.56);
                engine.set_brush_load(0.92);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    72.0,
                    56,
                    0.16,
                    0.96,
                    0.12,
                    1.44,
                    1.38,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
            }
            ToolKind::WatercolorFilbert => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::AlizarinCrimson);
                engine.set_brush_size(136.0);
                engine.set_brush_water(0.70);
                engine.set_brush_load(0.82);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    62.0,
                    44,
                    0.26,
                    0.95,
                    0.20,
                    1.24,
                    1.05,
                    None,
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::WatercolorFan => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::ViridianGreen);
                engine.set_brush_size(200.0);
                engine.set_brush_water(0.44);
                engine.set_brush_load(0.88);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    52.0,
                    48,
                    0.50,
                    0.96,
                    0.44,
                    1.30,
                    1.24,
                    None,
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::WatercolorDryBristle => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::BurntUmber);
                engine.set_brush_size(156.0);
                engine.set_brush_water(0.12);
                engine.set_brush_load(0.92);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    50.0,
                    48,
                    0.44,
                    0.92,
                    0.36,
                    0.92,
                    0.78,
                    None,
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::WatercolorSplatter => {
                engine.set_tool(tool);
                engine.set_pigment(PigmentId::PyrrolRed);
                engine.set_brush_size(185.0);
                engine.set_brush_water(0.84);
                engine.set_brush_load(0.88);
                stroke_s_curve(
                    &mut engine,
                    x0 + 30.0,
                    x1 - 30.0,
                    yc,
                    48.0,
                    30,
                    0.46,
                    0.96,
                    0.40,
                    1.32,
                    1.24,
                    None,
                    0.012,
                    0.012,
                    &mut t,
                );
            }
            ToolKind::WaterBrush => {
                engine.set_tool(ToolKind::WatercolorMop);
                engine.set_pigment(PigmentId::UltramarineBlue);
                engine.set_brush_size(175.0);
                engine.set_brush_water(0.74);
                engine.set_brush_load(0.84);
                stroke_line(
                    &mut engine,
                    [x0, yc],
                    [x1, yc],
                    30,
                    0.86,
                    1.28,
                    None,
                    &mut t,
                );
                engine.step_simulation_headless(36, 1.0 / 60.0);

                engine.set_tool(ToolKind::WaterBrush);
                engine.set_brush_size(140.0);
                engine.set_brush_water(1.0);
                stroke_s_curve(
                    &mut engine,
                    x0 + 80.0,
                    x1 - 80.0,
                    yc,
                    42.0,
                    32,
                    0.76,
                    0.98,
                    0.66,
                    1.28,
                    1.20,
                    None,
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::AbsorbentSponge => {
                engine.set_tool(ToolKind::WatercolorMop);
                engine.set_pigment(PigmentId::UltramarineBlue);
                engine.set_brush_size(190.0);
                engine.set_brush_water(0.76);
                engine.set_brush_load(0.86);
                stroke_line(
                    &mut engine,
                    [x0, yc],
                    [x1, yc],
                    30,
                    0.88,
                    1.28,
                    None,
                    &mut t,
                );
                engine.step_simulation_headless(14, 1.0 / 60.0);

                engine.set_tool(ToolKind::AbsorbentSponge);
                engine.set_brush_size(150.0);
                stroke_s_curve(
                    &mut engine,
                    x0 + 110.0,
                    x1 - 110.0,
                    yc,
                    36.0,
                    24,
                    0.72,
                    0.95,
                    0.66,
                    1.26,
                    1.26,
                    None,
                    0.014,
                    0.014,
                    &mut t,
                );
            }
            ToolKind::GouacheOpaque => {
                // Paint creamy Yellow Ochre gouache directly across the dried dark Ultramarine underwash!
                engine.set_tool(ToolKind::GouacheOpaque);
                engine.set_pigment(PigmentId::YellowOchre);
                engine.set_brush_size(116.0);
                engine.set_brush_water(0.30);
                engine.set_brush_load(0.96);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    50.0,
                    44,
                    0.54,
                    0.96,
                    0.44,
                    1.24,
                    1.14,
                    None,
                    0.010,
                    0.010,
                    &mut t,
                );
            }
            ToolKind::SumiCalligraphy => {
                engine.set_tool(ToolKind::SumiCalligraphy);
                engine.set_pigment(PigmentId::PaynesGrey);
                engine.set_brush_size(128.0);
                engine.set_brush_water(0.58);
                engine.set_brush_load(0.98);
                // Slow lush ink start -> rapid flying-white ("feibai") split tail!
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    58.0,
                    40,
                    0.32,
                    0.98,
                    0.42,
                    1.36,
                    1.02,
                    None,
                    0.048,
                    0.005,
                    &mut t,
                );
            }
            ToolKind::DipPenInk => {
                engine.set_tool(ToolKind::DipPenInk);
                engine.set_pigment(PigmentId::PaynesGrey);
                engine.set_brush_size(24.0);
                engine.set_brush_water(0.34);
                engine.set_brush_load(0.98);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    68.0,
                    56,
                    0.22,
                    0.94,
                    0.18,
                    1.46,
                    1.42,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
            }
            ToolKind::Graphite2H => {
                engine.set_tool(tool);
                engine.set_brush_size(28.0);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    62.0,
                    50,
                    0.30,
                    0.90,
                    0.24,
                    1.42,
                    1.32,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
            }
            ToolKind::Graphite2B => {
                engine.set_tool(tool);
                engine.set_brush_size(46.0);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    60.0,
                    50,
                    0.28,
                    0.92,
                    0.24,
                    1.30,
                    0.68,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
            }
            ToolKind::Graphite6B => {
                engine.set_tool(tool);
                engine.set_brush_size(74.0);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    54.0,
                    50,
                    0.34,
                    0.98,
                    0.28,
                    1.18,
                    0.36,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
                stroke_s_curve(
                    &mut engine,
                    x0 + 80.0,
                    x1 - 120.0,
                    yc,
                    46.0,
                    38,
                    0.52,
                    0.98,
                    0.44,
                    1.14,
                    0.52,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
            }
            ToolKind::WillowCharcoal => {
                engine.set_tool(tool);
                engine.set_brush_size(94.0);
                stroke_s_curve(
                    &mut engine,
                    x0,
                    x1,
                    yc,
                    52.0,
                    50,
                    0.42,
                    0.96,
                    0.34,
                    0.68,
                    0.42,
                    None,
                    0.008,
                    0.008,
                    &mut t,
                );
            }
            ToolKind::KneadedEraser => {
                engine.set_tool(ToolKind::Graphite6B);
                engine.set_brush_size(110.0);
                for dy in [-32.0f32, 0.0, 32.0] {
                    stroke_line(
                        &mut engine,
                        [x0 + 60.0, yc + dy],
                        [x1 - 50.0, yc + dy],
                        36,
                        0.82,
                        0.34,
                        Some(0.28),
                        &mut t,
                    );
                }
                engine.set_tool(ToolKind::KneadedEraser);
                engine.set_brush_size(105.0);
                for _ in 0..2 {
                    stroke_line(
                        &mut engine,
                        [x0 + 130.0, yc + 74.0],
                        [x1 - 130.0, yc - 74.0],
                        30,
                        0.95,
                        1.30,
                        None,
                        &mut t,
                    );
                }
            }
            // The masking tools reserve paper instead of painting it; they
            // have no cell in the 3x6 studio sheet.
            ToolKind::MaskingFluid | ToolKind::MaskRemover => {}
        }
    }

    engine.step_simulation_headless(28, 1.0 / 60.0);
    engine.dry_instantly();

    let rgba = engine
        .render_to_rgba8_display_p3(1536, 1024)
        .expect("render 18-brush gallery");
    assert_eq!(rgba.len(), 1536 * 1024 * 4);

    let out_path = workspace_target_dir().join("atelier_verify_18_brushes.png");
    save_rgba8_png(&out_path, 1536, 1024, &rgba);
    println!("Exported 18-Brush Gallery PNG: {}", out_path.display());

    // Quantitative checks:
    // 1. Zero corrupted pitch-black pixels & full opaque alpha.
    let mut black_px = 0usize;
    for px in rgba.as_chunks::<4>().0 {
        assert_eq!(px[3], 255);
        if px[0] == 0 && px[1] == 0 && px[2] == 0 {
            black_px += 1;
        }
    }
    assert_eq!(black_px, 0, "no pitch-black corrupted pixels allowed");

    // 2. GouacheOpaque (idx 10 -> col 1, row 3): sample directly where Yellow Ochre gouache crosses
    //    right over the dried dark Ultramarine underwash, AND verify exposed blue below it!
    let (gouache_rgb, gouache_luma, _, _, _) =
        roi_stats_rect(&rgba, 1536, 1024, 615, 560, 710, 580);
    let (underwash_rgb, _, _, _, _) = roi_stats_rect(&rgba, 1536, 1024, 620, 606, 710, 624);
    println!(
        "GouacheOpaque over dried Ultramarine: ochre_overlap={gouache_rgb:?} (luma={gouache_luma:.1}), exposed_blue_below={underwash_rgb:?}"
    );
    assert!(
        gouache_rgb[0] > gouache_rgb[2] + 45.0 && underwash_rgb[2] > underwash_rgb[0] + 50.0,
        "Yellow Ochre gouache over dried Ultramarine must visibly cover warm yellow (R > B+45), got ochre={gouache_rgb:?} blue={underwash_rgb:?}"
    );

    // 3. WillowCharcoal (idx 16 -> col 1, row 5) must achieve deep velvety matte carbon darks!
    let (_, char_mean, char_std, char_min, _) =
        roi_stats_rect(&rgba, 1536, 1024, 640, 885, 890, 985);
    println!("WillowCharcoal cell: mean={char_mean:.1} std={char_std:.2} min={char_min:.1}");
    assert!(
        char_min < 80.0 && char_std > 22.0,
        "WillowCharcoal must produce deep velvety carbon darks & rich paper grain (min={char_min:.1}, std={char_std:.2})"
    );

    // 4. WatercolorFan (idx 5 -> col 2, row 1) must produce organic striated bristle texture with zero start gap!
    let (_, _, fan_std, fan_min, fan_max) = roi_stats_rect(&rgba, 1536, 1024, 1120, 200, 1440, 315);
    println!("WatercolorFan cell: std={fan_std:.2} min={fan_min:.1} max={fan_max:.1}");
    assert!(
        fan_std > 10.0 && fan_max > 220.0 && fan_min < 195.0,
        "WatercolorFan must show distinct separated organic bristle tufts over cotton paper"
    );
}

#[test]
fn atelier_verify_sculpted_porcelain_mixing_table() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig::default())
        .expect("create headless WatercolorEngine for mixing table");

    let tray_dim = WatercolorEngine::mixing_tray_dimension();
    assert_eq!(tray_dim, 672, "Retina mixing tray must be 672x672");
    let to_px = |v: f32| -> u32 { ((v / 512.0) * tray_dim as f32).round() as u32 };

    let stroke_tray_arc = |eng: &mut WatercolorEngine,
                           x0: f32,
                           y0: f32,
                           x1: f32,
                           y1: f32,
                           arch: f32,
                           steps: usize,
                           pressure: f32,
                           mode: MixingTrayToolMode| {
        let mut prev_x = x0;
        let mut prev_y = y0;
        for i in 0..=steps {
            let u = i as f32 / steps.max(1) as f32;
            let x = x0 + (x1 - x0) * u;
            let y = y0 + (y1 - y0) * u + (u * core::f32::consts::PI).sin() * arch;
            eng.stroke_mixing_tray_with_mode(x, y, prev_x, prev_y, pressure, i == 0, mode);
            prev_x = x;
            prev_y = y;
        }
    };

    // First verify STRICT per-well containment: paint aggressively right up against the divider
    // between Well 1 (cup 0) and Well 2 (cup 1), while Well 2 is untouched!
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.86);
    stroke_tray_arc(
        &mut engine,
        92.0,
        90.0,
        118.0,
        160.0,
        6.0,
        14,
        0.92,
        MixingTrayToolMode::MixBrush,
    );
    let containment_rgba = engine
        .render_mixing_tray_rgba8()
        .expect("containment check tray");
    assert_eq!(containment_rgba.len(), (tray_dim * tray_dim * 4) as usize);
    // Untouched Well 2 interior near the shared divider (logical x in [145..175], y in [90..160]) MUST stay pristine porcelain!
    let (w2_clean_rgb, w2_clean_luma, _, _, _) = roi_stats_rect(
        &containment_rgba,
        tray_dim,
        tray_dim,
        to_px(145.0),
        to_px(90.0),
        to_px(175.0),
        to_px(160.0),
    );
    println!(
        "Strict well_id containment: untouched Well 2 near divider rgb={w2_clean_rgb:?} luma={w2_clean_luma:.1}"
    );
    assert!(
        w2_clean_luma > 225.0 && (w2_clean_rgb[2] - w2_clean_rgb[0]).abs() < 12.0,
        "Zero paint may bleed across porcelain divider into neighboring Well 2! got rgb={w2_clean_rgb:?} luma={w2_clean_luma:.1}"
    );

    // Glossy divider crest between Well 1 and Well 2 (logical x in [127..136], y in [70..190]) MUST stay bright white!
    let (div_rgb, div_luma, _, _, _) = roi_stats_rect(
        &containment_rgba,
        tray_dim,
        tray_dim,
        to_px(127.0),
        to_px(70.0),
        to_px(136.0),
        to_px(190.0),
    );
    println!("Porcelain divider crest between Well 1 & 2: rgb={div_rgb:?} luma={div_luma:.1}");
    assert!(
        div_luma > 228.0 && (div_rgb[2] - div_rgb[0]).abs() < 12.0,
        "Glossy porcelain divider crest must stay luminous gleaming ceramic white! got rgb={div_rgb:?} luma={div_luma:.1}"
    );

    // WELL 1 (x in [20..125], y in [25..230]): Ultramarine Blue + Indian Yellow -> Luminous Emerald Green!
    stroke_tray_arc(
        &mut engine,
        52.0,
        78.0,
        96.0,
        142.0,
        14.0,
        14,
        0.82,
        MixingTrayToolMode::MixBrush,
    );
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_water(0.78);
    engine.set_brush_load(0.86);
    stroke_tray_arc(
        &mut engine,
        96.0,
        166.0,
        54.0,
        108.0,
        -16.0,
        16,
        0.84,
        MixingTrayToolMode::MixBrush,
    );
    stroke_tray_arc(
        &mut engine,
        58.0,
        125.0,
        94.0,
        132.0,
        10.0,
        10,
        0.78,
        MixingTrayToolMode::MixBrush,
    );

    // WELL 2 (x in [138..243], y in [25..230]): Test `deposit_pigment_dollop` + Alizarin + Ultramarine -> Luminous Violet!
    engine.deposit_pigment_on_mixing_tray(
        PigmentId::UltramarineBlue as u32,
        204.0,
        144.0,
        0.76,
        0.82,
    );
    engine.deposit_pigment_on_mixing_tray(
        PigmentId::AlizarinCrimson as u32,
        180.0,
        112.0,
        0.74,
        0.86,
    );
    stroke_tray_arc(
        &mut engine,
        176.0,
        110.0,
        210.0,
        154.0,
        12.0,
        14,
        0.82,
        MixingTrayToolMode::MixBrush,
    );

    // WELL 3 (x in [269..374], y in [25..230]): Burnt Sienna + Ultramarine Blue -> Warm Atelier Grey!
    engine.set_pigment(PigmentId::BurntSienna);
    engine.set_brush_water(0.74);
    engine.set_brush_load(0.80);
    stroke_tray_arc(
        &mut engine,
        296.0,
        88.0,
        348.0,
        144.0,
        10.0,
        14,
        0.80,
        MixingTrayToolMode::MixBrush,
    );
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.78);
    stroke_tray_arc(
        &mut engine,
        344.0,
        164.0,
        298.0,
        110.0,
        -12.0,
        14,
        0.80,
        MixingTrayToolMode::MixBrush,
    );

    // WELL 4 (x in [386..491], y in [25..230]): Phthalo Blue puddle + WaterDropper bloom!
    engine.set_pigment(PigmentId::PhthaloBlue);
    engine.set_brush_water(0.70);
    engine.set_brush_load(0.84);
    stroke_tray_arc(
        &mut engine,
        412.0,
        96.0,
        466.0,
        154.0,
        12.0,
        14,
        0.84,
        MixingTrayToolMode::MixBrush,
    );
    let before_drop_rgba = engine.render_mixing_tray_rgba8().expect("pre-drop tray");
    let (_, w4_before_luma, _, _, _) = roi_stats_rect(
        &before_drop_rgba,
        tray_dim,
        tray_dim,
        to_px(428.0),
        to_px(118.0),
        to_px(448.0),
        to_px(138.0),
    );

    // Drop crystal-clear water right into the center of Well 4!
    for i in 0..5 {
        let off = (i as f32 - 2.0) * 2.5;
        engine.stroke_mixing_tray_with_mode(
            438.0 + off,
            128.0 + off * 0.5,
            438.0,
            128.0,
            0.90,
            i == 0,
            MixingTrayToolMode::WaterDropper,
        );
    }

    // OPEN LOWER PORCELAIN WASH TERRACE (x in [20..491], y in [261..486]):
    // Sweeping luminous multi-pigment rainbow wash + single fresh dollop!
    let terrace_pigments = [
        (PigmentId::PyrrolRed, 62.0f32, 165.0f32),
        (PigmentId::IndianYellow, 135.0, 245.0),
        (PigmentId::ViridianGreen, 215.0, 325.0),
        (PigmentId::UltramarineBlue, 295.0, 405.0),
        (PigmentId::DioxazineViolet, 375.0, 456.0),
    ];
    for (pig, x_a, x_b) in terrace_pigments {
        engine.set_pigment(pig);
        engine.set_brush_water(0.80);
        engine.set_brush_load(0.82);
        stroke_tray_arc(
            &mut engine,
            x_a,
            345.0,
            x_b,
            405.0,
            24.0,
            14,
            0.84,
            MixingTrayToolMode::MixBrush,
        );
    }
    // Deposit a crisp single dollop on lower-left terrace to showcase surface-tension bead meniscus!
    engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, 86.0, 438.0, 0.78, 0.90);

    // Apply CleanWipe sponge spot inside the lower terrace at (360, 385) -> crisp white porcelain restoration!
    for pass in 0..3 {
        stroke_tray_arc(
            &mut engine,
            346.0,
            378.0 + pass as f32 * 4.0,
            374.0,
            392.0 + pass as f32 * 4.0,
            0.0,
            10,
            0.94,
            MixingTrayToolMode::CleanWipe,
        );
    }

    let before_sample_only = engine
        .render_mixing_tray_rgba8()
        .expect("render mixing table");

    // Verify SampleOnly reads Well 1 recipe cleanly WITHOUT altering a single pixel!
    engine.stroke_mixing_tray_with_mode(
        74.0,
        128.0,
        74.0,
        128.0,
        0.7,
        true,
        MixingTrayToolMode::SampleOnly,
    );
    let tray_rgba = engine
        .render_mixing_tray_rgba8()
        .expect("render mixing table post SampleOnly");
    assert_eq!(
        before_sample_only, tray_rgba,
        "SampleOnly mode must NEVER modify mixing table pixels"
    );

    let out_path = workspace_target_dir().join("atelier_verify_mixing_table.png");
    save_rgba8_png(&out_path, tray_dim, tray_dim, &tray_rgba);
    println!(
        "Exported 672x672 Sculpted Porcelain Mixing Table PNG: {}",
        out_path.display()
    );

    // Quantitative verification of ALL 4 modes, strict dividers, & luminous watercolor mixing:
    // 1. Well 1 (Ultramarine + Indian Yellow): vibrant luminous emerald green (NEVER dark mud!)
    let (w1_rgb, w1_luma, _, _, _) = roi_stats_rect(
        &tray_rgba,
        tray_dim,
        tray_dim,
        to_px(62.0),
        to_px(114.0),
        to_px(90.0),
        to_px(144.0),
    );
    println!("Well 1 Emerald Green mix: rgb={w1_rgb:?} luma={w1_luma:.1}");
    assert!(
        w1_rgb[1] > w1_rgb[0] + 15.0 && w1_rgb[1] > w1_rgb[2] + 15.0 && w1_luma > 95.0,
        "Well 1 must be a glowing vibrant emerald green wash, not muddy dark! got rgb={w1_rgb:?} luma={w1_luma:.1}"
    );

    // 2. Well 4 WaterDropper: center visibly diluted/brightened compared to pre-drop!
    let (_, w4_after_luma, _, _, _) = roi_stats_rect(
        &tray_rgba,
        tray_dim,
        tray_dim,
        to_px(428.0),
        to_px(118.0),
        to_px(448.0),
        to_px(138.0),
    );
    println!(
        "Well 4 WaterDropper dilution: before={w4_before_luma:.1} -> after={w4_after_luma:.1}"
    );
    assert!(
        w4_after_luma > w4_before_luma + 16.0,
        "WaterDropper must visibly dilute center puddle ({w4_before_luma:.1} -> {w4_after_luma:.1})"
    );

    // 3. CleanWipe spot at (360, 385): restored to crisp bright white porcelain!
    let (wipe_rgb, wipe_luma, _, _, _) = roi_stats_rect(
        &tray_rgba,
        tray_dim,
        tray_dim,
        to_px(352.0),
        to_px(378.0),
        to_px(368.0),
        to_px(394.0),
    );
    println!("CleanWipe restored porcelain spot: rgb={wipe_rgb:?} luma={wipe_luma:.1}");
    assert!(
        wipe_luma > 220.0 && (wipe_rgb[0] - wipe_rgb[2]).abs() < 16.0,
        "CleanWipe must restore pristine bright white porcelain, got rgb={wipe_rgb:?} luma={wipe_luma:.1}"
    );

    // 4. Sculpted horizontal porcelain divider rib (y = 232..266): spotless white ceramic shading relief!
    let (h_ridge_rgb, ridge_luma, ridge_std, _, _) = roi_stats_rect(
        &tray_rgba,
        tray_dim,
        tray_dim,
        to_px(100.0),
        to_px(232.0),
        to_px(220.0),
        to_px(266.0),
    );
    println!(
        "Porcelain horizontal divider rib: rgb={h_ridge_rgb:?} mean={ridge_luma:.1} std={ridge_std:.2}"
    );
    assert!(
        ridge_luma > 215.0 && ridge_std > 4.0 && (h_ridge_rgb[0] - h_ridge_rgb[2]).abs() < 12.0,
        "Sculpted porcelain divider ridge must stay spotless white with glazed shading relief (rgb={h_ridge_rgb:?}, mean={ridge_luma:.1}, std={ridge_std:.2})"
    );

    // 5. Lower-left Pyrrol Red dollop at (86, 438): visibly saturated warm red bead!
    let (dollop_rgb, _, _, _, _) = roi_stats_rect(
        &tray_rgba,
        tray_dim,
        tray_dim,
        to_px(76.0),
        to_px(428.0),
        to_px(96.0),
        to_px(448.0),
    );
    println!("Lower-left deposit_pigment_dollop Pyrrol Red: rgb={dollop_rgb:?}");
    assert!(
        dollop_rgb[0] > dollop_rgb[2] + 55.0,
        "deposit_pigment_dollop must deposit a rich Pyrrol Red bead, got {dollop_rgb:?}"
    );
}

#[test]
fn atelier_verify_18_brush_previews_contact_sheet() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig::default())
        .expect("create headless WatercolorEngine for live brush previews");

    // Verify active-pigment tinting + active-support paper response at Retina 420x96!
    engine.set_pigment(PigmentId::PyrrolRed);
    let red_round = engine
        .render_brush_preview_rgba8(ToolKind::WatercolorRound, 420, 96)
        .expect("render active red Retina preview");
    assert_eq!(red_round.len(), 420 * 96 * 4);
    let (red_rgb, _, _, _, _) = roi_stats_rect(&red_round, 420, 96, 120, 20, 300, 76);

    engine.set_pigment(PigmentId::UltramarineBlue);
    let blue_round = engine
        .render_brush_preview_rgba8(ToolKind::WatercolorRound, 420, 96)
        .expect("render active blue Retina preview");
    let (blue_rgb, _, _, _, _) = roi_stats_rect(&blue_round, 420, 96, 120, 20, 300, 76);
    println!("Active-pigment Retina preview tint: red={red_rgb:?} vs blue={blue_rgb:?}");
    assert!(
        red_rgb[0] > red_rgb[2] + 15.0 && blue_rgb[2] > blue_rgb[0] + 15.0,
        "WatercolorRound preview must tint live with active pigment recipe! red={red_rgb:?}, blue={blue_rgb:?}"
    );

    // Verify changing cotton support updates preview paper tone naturally!
    let (cold_bg, _, _, _, _) = roi_stats_rect(&blue_round, 420, 96, 4, 4, 20, 20);
    engine.set_support(SupportKind::WarmCreamCotton, 1.0);
    let warm_round = engine
        .render_brush_preview_rgba8(ToolKind::WatercolorRound, 420, 96)
        .expect("render warm cream Retina preview");
    let (warm_bg, _, _, _, _) = roi_stats_rect(&warm_round, 420, 96, 4, 4, 20, 20);
    println!("Active-support preview paper tone: cold={cold_bg:?} vs warm={warm_bg:?}");
    assert!(
        (warm_bg[0] - warm_bg[2]) > (cold_bg[0] - cold_bg[2]) + 2.0,
        "WarmCreamCotton support must warm the brush preview paper tone! cold={cold_bg:?}, warm={warm_bg:?}"
    );

    // Reset to clean ColdPressCotton + rinsed state so the 18-brush contact sheet showcases
    // all 18 instruments in their signature curated defaults at crisp Retina 420x96!
    engine.set_support(
        SupportKind::ColdPressCotton,
        SupportKind::ColdPressCotton.default_warmth(),
    );
    engine.rinse_brush();

    const STRIP_W: u32 = 420;
    const STRIP_H: u32 = 96;
    const COLS: u32 = 3;
    const ROWS: u32 = (ToolKind::ALL.len() as u32).div_ceil(COLS);
    const PAD: u32 = 16;

    let sheet_w = COLS * STRIP_W + (COLS + 1) * PAD;
    let sheet_h = ROWS * STRIP_H + (ROWS + 1) * PAD;
    let mut sheet = vec![0u8; (sheet_w as usize) * (sheet_h as usize) * 4];
    for px in sheet.as_chunks_mut::<4>().0 {
        px[0] = 232;
        px[1] = 229;
        px[2] = 223;
        px[3] = 255;
    }

    let t0 = Instant::now();
    for (idx, tool) in ToolKind::ALL.into_iter().enumerate() {
        let strip_start = Instant::now();
        let strip = engine
            .render_brush_preview_rgba8(tool, STRIP_W, STRIP_H)
            .expect("render live GPU brush preview");
        let ms = strip_start.elapsed().as_secs_f32() * 1000.0;
        assert_eq!(strip.len(), (STRIP_W * STRIP_H * 4) as usize);

        let (_, mean_l, std_l, min_l, max_l) =
            roi_stats_rect(&strip, STRIP_W, STRIP_H, 12, 6, STRIP_W - 12, STRIP_H - 6);
        println!(
            "Preview {:2} {:22?}: {:5.2} ms | luma mean={mean_l:5.1} std={std_l:5.2} range=[{min_l:5.1}..{max_l:5.1}]",
            idx, tool, ms
        );
        assert!(
            std_l > 4.5 && (max_l - min_l) > 25.0,
            "live GPU preview for {tool:?} must render a visible physical stroke (std={std_l:.2}, range={min_l:.1}..{max_l:.1})"
        );

        let col = (idx as u32) % COLS;
        let row = (idx as u32) / COLS;
        let ox = PAD + col * (STRIP_W + PAD);
        let oy = PAD + row * (STRIP_H + PAD);

        for by in (oy - 1)..=(oy + STRIP_H) {
            for bx in (ox - 1)..=(ox + STRIP_W) {
                if bx < sheet_w && by < sheet_h {
                    let dst = ((by * sheet_w + bx) * 4) as usize;
                    sheet[dst] = 204;
                    sheet[dst + 1] = 199;
                    sheet[dst + 2] = 191;
                    sheet[dst + 3] = 255;
                }
            }
        }
        for sy in 0..STRIP_H {
            for sx in 0..STRIP_W {
                let src = ((sy * STRIP_W + sx) * 4) as usize;
                let dst = (((oy + sy) * sheet_w + (ox + sx)) * 4) as usize;
                sheet[dst..dst + 4].copy_from_slice(&strip[src..src + 4]);
            }
        }
    }
    let total_ms = t0.elapsed().as_secs_f32() * 1000.0;
    println!(
        "All {} Retina 420x96 GPU brush previews rendered in {total_ms:.1} ms ({:.2} ms avg/brush)",
        ToolKind::ALL.len(),
        total_ms / ToolKind::ALL.len() as f32
    );

    // Verify custom dimension bilinear resampling still works cleanly!
    let custom_dim = engine
        .render_brush_preview_rgba8(ToolKind::WatercolorRound, 180, 48)
        .expect("custom dimension preview");
    assert_eq!(custom_dim.len(), 180 * 48 * 4);

    let out_path = workspace_target_dir().join("atelier_verify_previews_grid.png");
    save_rgba8_png(&out_path, sheet_w, sheet_h, &sheet);
    println!(
        "Exported 18-Brush Retina Previews Contact Sheet PNG: {}",
        out_path.display()
    );
}

#[test]
fn atelier_verify_mipmapped_viewport_safe_insets_and_dynamics() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1440,
        surface_height: 900,
        scale_factor: 2.0,
        paper_seed: 0x51A7_E90D,
    })
    .expect("create headless WatercolorEngine for viewport & dynamics");

    assert_eq!(
        engine.composite_mip_count(),
        6,
        "2K composite texture must allocate 6 mipmap levels"
    );

    // Verify live BrushDynamics (opacity & granulation_boost) + soft KneadedEraser single dab lift!
    let mut t = 0.0f64;
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(120.0);
    engine.set_brush_water(0.70);
    engine.set_brush_load(0.88);
    engine.set_brush_dynamics(BrushDynamics {
        opacity: 1.0,
        flow: 1.0,
        granulation_boost: 0.0,
        spacing_scale: 1.0,
        jitter: 0.0,
    });
    stroke_line(
        &mut engine,
        [450.0, 520.0],
        [1550.0, 520.0],
        30,
        0.88,
        1.25,
        None,
        &mut t,
    );

    engine.set_brush_dynamics(BrushDynamics {
        opacity: 0.25,
        flow: 0.50,
        granulation_boost: 0.85,
        spacing_scale: 1.0,
        jitter: 0.0,
    });
    stroke_line(
        &mut engine,
        [450.0, 920.0],
        [1550.0, 920.0],
        30,
        0.88,
        1.25,
        None,
        &mut t,
    );

    // Soft KneadedEraser single stationary tap ("dab lift") on 2B graphite shading patch:
    engine.set_brush_dynamics(BrushDynamics::default());
    engine.set_tool(ToolKind::Graphite2B);
    engine.set_brush_size(140.0);
    stroke_line(
        &mut engine,
        [600.0, 1450.0],
        [1400.0, 1450.0],
        36,
        0.78,
        0.55,
        None,
        &mut t,
    );
    let pre_tap = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("pre tap render");
    let (_, g_before_luma, _, _, _) = roi_stats_rect(&pre_tap, 512, 512, 248, 358, 264, 368);

    // Single stationary tap ("dab lift") with KneadedEraser: gentle partial highlight lift, NOT harsh 90% cutout!
    engine.set_tool(ToolKind::KneadedEraser);
    engine.set_brush_size(160.0);
    t += 0.1;
    engine.push_stroke_samples(&[
        StrokeSample {
            x: 1024.0,
            y: 1450.0,
            pressure: 0.72,
            altitude: 1.25,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: t,
            phase: StrokePhase::Down,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        },
        StrokeSample {
            x: 1024.0,
            y: 1450.0,
            pressure: 0.72,
            altitude: 1.25,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: t + 0.016,
            phase: StrokePhase::Up,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 0,
        },
    ]);
    let post_tap = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("post tap render");
    let (_, g_after_luma, _, _, _) = roi_stats_rect(&post_tap, 512, 512, 248, 358, 264, 368);
    let tap_delta = g_after_luma - g_before_luma;
    println!(
        "KneadedEraser single dab lift: before={g_before_luma:.1} -> after={g_after_luma:.1} (delta=+{tap_delta:.1})"
    );
    assert!(
        tap_delta > 4.0 && tap_delta < 75.0,
        "KneadedEraser single tap must gently lift highlights without tearing a harsh cutout (delta={tap_delta:.1})"
    );

    engine.step_simulation_headless(14, 1.0 / 60.0);
    engine.dry_instantly();

    let dyn_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("dynamics check");
    let (_, full_op_luma, _, _, _) = roi_stats_rect(&dyn_rgba, 512, 512, 180, 122, 330, 138);
    let (_, low_op_luma, _, _, _) = roi_stats_rect(&dyn_rgba, 512, 512, 180, 222, 330, 238);
    println!("BrushDynamics opacity check: 100%={full_op_luma:.1} vs 25%={low_op_luma:.1}");
    assert!(
        low_op_luma > full_op_luma + 18.0,
        "Lower BrushDynamics opacity/flow must produce visibly lighter glaze (full={full_op_luma:.1}, low={low_op_luma:.1})"
    );

    // Now test Safe-Inset Viewport Framing (simulating top bar 64pt + right studio rail 360pt at 2x Retina)!
    // Surface physical size = 1440x900 with scale_factor = 2.0 => logical 720x450; use 2880x1800 or scale 1.0 on 1440x900!
    engine.resize_surface(1440, 900, 1.0);
    engine.set_viewport_safe_insets(ViewportSafeInsets {
        top: 64.0,
        left: 0.0,
        bottom: 0.0,
        right: 360.0,
    });
    engine.set_studio_theme(StudioTheme::LightStone);
    let vp_light = engine
        .render_viewport_rgba8_display_p3(1440, 900)
        .expect("render LightStone safe-inset viewport");

    // Safe center is x = (1440 - 360)/2 = 540, y = 64 + (900 - 64)/2 = 482.
    // Right rail region (x = 1200, y = 482) MUST be calm warm LightStone desk, NOT cotton paper!
    let (safe_center_rgb, safe_center_luma, _, _, _) =
        roi_stats_rect(&vp_light, 1440, 900, 510, 460, 570, 504);
    let (rail_desk_rgb, rail_desk_luma, _, _, _) =
        roi_stats_rect(&vp_light, 1440, 900, 1180, 440, 1380, 520);
    println!(
        "Safe-inset LightStone viewport: safe_center={safe_center_rgb:?} ({safe_center_luma:.1}), right_rail_desk={rail_desk_rgb:?} ({rail_desk_luma:.1})"
    );
    assert!(
        safe_center_luma > rail_desk_luma + 14.0 && rail_desk_luma > 195.0 && rail_desk_luma < 232.0,
        "Cotton sheet must center cleanly inside safe area leaving warm travertine desk under right rail! center={safe_center_luma:.1} desk={rail_desk_luma:.1}"
    );

    let vp_path = workspace_target_dir().join("atelier_verify_viewport_framing.png");
    save_rgba8_png(&vp_path, 1440, 900, &vp_light);
    println!("Exported Safe-Inset Viewport PNG: {}", vp_path.display());
}
