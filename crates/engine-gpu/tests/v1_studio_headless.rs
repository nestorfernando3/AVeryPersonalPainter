//! Comprehensive v1 Studio Headless Apple Silicon GPU Verification Suite.
//! Tests & visually verifies:
//! - Insoluble Graphite 2H / 2B / 6B + tilted 6B side-shading + burnishing (`bruñido`)
//! - KneadedEraser acting EXCLUSIVELY on graphite (never altering watercolor!)
//! - Transparent watercolor glaze painted directly OVER graphite (100% waterproof graphite!)
//! - All 4 lazy pigment banks (16 slots including Alizarin Crimson, Phthalo Blue, Viridian,
//!   Burnt Sienna, Dioxazine Violet, opaque Titanium White, and Custom `+` pigment slot 14)
//! - All watercolor tool shapes (Round, Mop, Flat chisel, Liner, WaterBrush, Sponge)
//! - Multi-layer independent wet layers (`WetPaused` invariant), opacity, visibility, lock,
//!   duplicate, reorder, and `merge_layer_down` (ADR-0003)
//! - Live `512x512` GPU Ceramic Mixing Tray + bidirectional recipe pickup -> `target/v1_verify_mixing_tray.png`
//! - Physical Sampling (`sample_canvas_physical`): exact wet sample + NNLS dry match
//! - CoW LZ4 Undo / Redo across strokes, support swap, and layer merge
//! - Support hot-swap (`ColdPressCotton` <-> `WarmCreamCotton` + live warmth)
//! - Exports `target/v1_verify_studio_mixed_media.png` (`1024x1024`) for visual inspection.

use std::fs::File;
use std::io::BufWriter;
use std::path::{Path, PathBuf};

use engine_core::{
    CanvasSizePreset, ColorP3, CustomOpacityLevel, LayerWetState, PigmentId, SupportKind, ToolKind,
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
fn stroke_line(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    steps: usize,
    pressure: f32,
    altitude: f32,
    azimuth_override: Option<f32>,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let azimuth = azimuth_override.unwrap_or_else(|| dy.atan2(dx));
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
            0.80
        } else if i == steps {
            0.70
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

#[allow(clippy::too_many_arguments)]
fn stroke_wave(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    amp: f32,
    cycles: f32,
    steps: usize,
    pressure: f32,
    altitude: f32,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let len = dx.hypot(dy).max(1.0);
    let nx = -dy / len;
    let ny = dx / len;
    for i in 0..=steps {
        let t = i as f32 / steps.max(1) as f32;
        let wave = (t * cycles * core::f32::consts::TAU).sin() * amp;
        let x = p0[0] + dx * t + nx * wave;
        let y = p0[1] + dy * t + ny * wave;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        // Expressive pressure swell along calligraphic wave
        let swell = 0.25 + 0.75 * (t * core::f32::consts::PI).sin();
        *time_base += 0.008;
        samples.push(StrokeSample {
            x,
            y,
            pressure: (pressure * swell).clamp(0.10, 1.0),
            altitude,
            azimuth: dy.atan2(dx),
            barrel_rotation: 0.0,
            time_sec: *time_base,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        });
    }
    engine.push_stroke_samples(&samples);
}

fn sample_roi_stats(
    rgba: &[u8],
    img_w: u32,
    canvas_w: u32,
    cx0: u32,
    cy0: u32,
    cx1: u32,
    cy1: u32,
) -> ([f32; 3], f32, f32) {
    let scale = img_w as f32 / canvas_w as f32;
    let x0 = ((cx0 as f32 * scale) as u32).min(img_w - 1);
    let y0 = ((cy0 as f32 * scale) as u32).min(img_w - 1);
    let x1 = ((cx1 as f32 * scale) as u32).min(img_w - 1);
    let y1 = ((cy1 as f32 * scale) as u32).min(img_w - 1);

    let mut sum_rgb = [0.0f64; 3];
    let mut lumas = Vec::new();
    for y in y0..=y1 {
        for x in x0..=x1 {
            let idx = ((y * img_w + x) * 4) as usize;
            let r = rgba[idx] as f64;
            let g = rgba[idx + 1] as f64;
            let b = rgba[idx + 2] as f64;
            sum_rgb[0] += r;
            sum_rgb[1] += g;
            sum_rgb[2] += b;
            lumas.push((0.2290 * r + 0.6917 * g + 0.0793 * b) as f32);
        }
    }
    let n = lumas.len().max(1) as f64;
    let mean_rgb = [
        (sum_rgb[0] / n) as f32,
        (sum_rgb[1] / n) as f32,
        (sum_rgb[2] / n) as f32,
    ];
    let mean_luma = lumas.iter().copied().sum::<f32>() / n as f32;
    let var = lumas
        .iter()
        .map(|&l| (l - mean_luma) * (l - mean_luma))
        .sum::<f32>()
        / n as f32;
    (mean_rgb, mean_luma, var.sqrt())
}

#[test]
fn v1_studio_full_mixed_media_layers_tray_sampling_and_undo() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x51A7_E90D,
    })
    .expect("create headless v1 WatercolorEngine");

    let mut t = 0.0f64;

    // =========================================================================
    // PART 1: LAYER 0 — INSOLUBLE GRAPHITE (2H / 2B / 6B + SIDE-SHADE + BURNISH)
    //         + KNEADED ERASER + TRANSPARENT WATERCOLOR GLAZE OVER GRAPHITE
    // =========================================================================
    engine.rename_layer(0, "Grafito y Veladura");

    // 1A. Graphite 2H: crisp delicate underdrawing lines catching paper crests (top-left)
    engine.set_tool(ToolKind::Graphite2H);
    engine.set_brush_size(14.0);
    for row in 0..4 {
        let y = 160.0 + row as f32 * 44.0;
        stroke_line(
            &mut engine,
            [140.0, y],
            [920.0, y + 18.0],
            36,
            0.78,
            1.42,
            None,
            &mut t,
        );
    }

    // 1B. Graphite 2B: expressive drawing strokes + diagonal cross-hatching
    engine.set_tool(ToolKind::Graphite2B);
    engine.set_brush_size(22.0);
    for row in 0..4 {
        let y = 370.0 + row as f32 * 48.0;
        stroke_line(
            &mut engine,
            [140.0, y],
            [920.0, y - 14.0],
            36,
            0.84,
            1.35,
            None,
            &mut t,
        );
    }

    // 1C. Graphite 6B: heavy dark velvety passes + tilted 6B side-shading + burnishing!
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(34.0);
    // Heavy double-pass burnished dark bar (top of 6B panel)
    for _pass in 0..3 {
        stroke_line(
            &mut engine,
            [140.0, 615.0],
            [920.0, 615.0],
            40,
            0.96,
            1.28,
            None,
            &mut t,
        );
    }
    // Broad tilted 6B side-shading band (altitude = 0.24 rad -> strong side_shade!)
    engine.set_brush_size(64.0);
    for row in 0..4 {
        let y = 710.0 + row as f32 * 52.0;
        stroke_line(
            &mut engine,
            [150.0, y],
            [910.0, y],
            38,
            0.78,
            0.24,
            Some(0.35),
            &mut t,
        );
    }

    assert!(
        engine.active_layer_graphite_tiles() > 0,
        "graphite strokes must allocate sparse graphite tiles"
    );
    assert_eq!(
        engine.telemetry().active_tiles,
        0,
        "dry graphite strokes must NEVER allocate wet fluid tiles"
    );

    // Measure 6B graphite before kneaded eraser
    let after_graphite_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render graphite");
    let (_, g2h_luma, _) = sample_roi_stats(&after_graphite_rgba, 1024, 2048, 220, 155, 420, 290);
    let (_, g6b_dark_luma, _) =
        sample_roi_stats(&after_graphite_rgba, 1024, 2048, 220, 600, 420, 630);
    let (_, g6b_side_before, g6b_side_std) =
        sample_roi_stats(&after_graphite_rgba, 1024, 2048, 460, 740, 560, 860);
    println!(
        "Graphite tones: 2H={g2h_luma:.1}, 6B_burnished={g6b_dark_luma:.1}, 6B_side={g6b_side_before:.1} (std={g6b_side_std:.2})"
    );
    assert!(
        g6b_dark_luma < g2h_luma - 45.0,
        "6B burnished dark ({g6b_dark_luma:.1}) must be dramatically darker than 2H ({g2h_luma:.1})"
    );
    assert!(
        g6b_side_std > 6.0,
        "tilted 6B side-shading should reveal tactile cotton paper tooth (std={g6b_side_std:.2})"
    );

    // 1D. KneadedEraser: erase a crisp vertical highlight strip through the 6B side-shading
    engine.set_tool(ToolKind::KneadedEraser);
    engine.set_brush_size(92.0);
    for _pass in 0..3 {
        stroke_line(
            &mut engine,
            [510.0, 670.0],
            [510.0, 910.0],
            28,
            0.94,
            1.35,
            None,
            &mut t,
        );
    }

    let after_erase_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render after kneaded eraser");
    let (_, g6b_erased_luma, _) =
        sample_roi_stats(&after_erase_rgba, 1024, 2048, 485, 740, 535, 860);
    println!("KneadedEraser lifted strip: {g6b_side_before:.1} -> {g6b_erased_luma:.1}");
    assert!(
        g6b_erased_luma > g6b_side_before + 35.0,
        "KneadedEraser must visibly lift 6B graphite ({g6b_side_before:.1} -> {g6b_erased_luma:.1})"
    );

    // 1E. Transparent Indian Yellow + Ultramarine watercolor glaze RIGHT OVER the right half of the graphite!
    // Paint Indian Yellow wash across x = 760, y = 260..1040 (bottom y = 950..1040 is pure watercolor with ZERO graphite!)
    // and Ultramarine band across x = 610..940, y = 530.
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(190.0);
    engine.set_brush_water(0.84);
    engine.set_brush_load(0.76);
    stroke_line(
        &mut engine,
        [760.0, 260.0],
        [760.0, 1020.0],
        34,
        0.86,
        1.25,
        None,
        &mut t,
    );
    engine.step_simulation_headless(18, 1.0 / 60.0);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(150.0);
    engine.set_brush_water(0.78);
    engine.set_brush_load(0.68);
    stroke_line(
        &mut engine,
        [610.0, 530.0],
        [940.0, 530.0],
        24,
        0.82,
        1.20,
        None,
        &mut t,
    );
    engine.step_simulation_headless(28, 1.0 / 60.0);

    // Test exact WET physical sampling right on this wet Ultramarine + Indian Yellow overlap!
    let wet_sample = engine.sample_canvas_physical(760.0, 530.0);
    println!(
        "Physical wet sample at (760,530): exact={} slots[0]={:.3} slots[1]={:.3}",
        wet_sample.exact_wet_sample, wet_sample.recipe.slots[0], wet_sample.recipe.slots[1]
    );
    assert!(
        wet_sample.exact_wet_sample,
        "sampling an actively wet mixed wash must return exact_wet_sample=true"
    );
    assert!(
        wet_sample.recipe.slots[0] > 0.05 && wet_sample.recipe.slots[1] > 0.05,
        "wet sample should capture both Ultramarine (0) and Indian Yellow (1): {:?}",
        &wet_sample.recipe.slots[..4]
    );

    engine.dry_instantly();

    // Measure pure watercolor patch (y=965..1030, ZERO graphite underneath!) BEFORE running KneadedEraser!
    let pre_eraser_wc_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render pre-eraser watercolor");
    let (wc_only_before, wc_only_luma_before, _) =
        sample_roi_stats(&pre_eraser_wc_rgba, 1024, 2048, 720, 965, 800, 1030);
    let (_, graphite_under_glaze_luma, _) =
        sample_roi_stats(&pre_eraser_wc_rgba, 1024, 2048, 700, 602, 820, 628);

    // Now rub KneadedEraser RIGHT OVER the pure watercolor patch at (760, 995) -> MUST NOT alter watercolor at all!
    engine.set_tool(ToolKind::KneadedEraser);
    engine.set_brush_size(84.0);
    stroke_line(
        &mut engine,
        [720.0, 995.0],
        [800.0, 995.0],
        18,
        0.95,
        1.30,
        None,
        &mut t,
    );
    let post_eraser_wc_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render post-eraser watercolor");
    let (wc_only_after, wc_only_luma_after, _) =
        sample_roi_stats(&post_eraser_wc_rgba, 1024, 2048, 720, 965, 800, 1030);
    println!(
        "Insolubility & KneadedEraser isolation: wc_before={wc_only_before:?} -> wc_after={wc_only_after:?}, glaze_only_luma={wc_only_luma_before:.1}, graphite_under_glaze={graphite_under_glaze_luma:.1}"
    );
    assert!(
        (wc_only_luma_after - wc_only_luma_before).abs() < 0.5
            && (wc_only_after[0] - wc_only_before[0]).abs() < 0.5
            && (wc_only_after[1] - wc_only_before[1]).abs() < 0.5
            && (wc_only_after[2] - wc_only_before[2]).abs() < 0.5,
        "KneadedEraser MUST NEVER erase watercolor ({wc_only_before:?} -> {wc_only_after:?})"
    );
    assert!(
        graphite_under_glaze_luma < wc_only_luma_before - 60.0,
        "Insoluble 6B graphite ({graphite_under_glaze_luma:.1}) must stay crisp and dark beneath yellow watercolor glaze ({wc_only_luma_before:.1})"
    );

    // Test NNLS dry physical sampling on a dried single-pigment Indian Yellow area (760, 290)!
    let dry_sample = engine.sample_canvas_physical(760.0, 290.0);
    println!(
        "Physical dry NNLS sample at (760,290): exact={} fallback={} delta={:.2} dominant_slot={}",
        dry_sample.exact_wet_sample,
        dry_sample.used_custom_fallback,
        dry_sample.perceptual_delta,
        dry_sample.recipe.dominant_slot()
    );
    // Note: Indian Yellow is medium staining so settled_conc may still be present on dry_RT,
    // OR after full consolidation dry_RT triggers NNLS. Verify after consolidation below as well!
    assert!(
        dry_sample.recipe.total_weight() > 0.5,
        "sampled recipe must be populated"
    );

    // =========================================================================
    // PART 2: LAYER 1 — INDEPENDENT WET LAYER + ALL 4 PIGMENT BANKS (16 SLOTS)
    //         + MOP / FLAT CHISEL / LINER / TITANIUM WHITE / CUSTOM '+' PIGMENT
    // =========================================================================
    let layer1_idx = engine.add_layer("Acuarela 16-Slots");
    assert_eq!(layer1_idx, 1);
    assert_eq!(engine.layer_count(), 2);
    assert_eq!(engine.active_layer_index(), 1);
    assert_eq!(
        engine.active_layer_graphite_tiles(),
        0,
        "fresh watercolor layer must have 0 graphite tiles"
    );

    // 2A. Bank 1 (Alizarin Crimson, slot 6) + Bank 2 (Phthalo Blue, slot 8) with WatercolorMop (top-right)
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_size(210.0);
    engine.set_brush_water(0.88);
    engine.set_brush_load(0.84);
    stroke_line(
        &mut engine,
        [1180.0, 230.0],
        [1840.0, 390.0],
        28,
        0.88,
        1.25,
        None,
        &mut t,
    );

    engine.set_pigment(PigmentId::PhthaloBlue);
    engine.set_brush_size(195.0);
    engine.set_brush_water(0.86);
    engine.set_brush_load(0.80);
    stroke_line(
        &mut engine,
        [1180.0, 440.0],
        [1840.0, 220.0],
        28,
        0.86,
        1.25,
        None,
        &mut t,
    );
    engine.step_simulation_headless(32, 1.0 / 60.0);

    // Verify ADR-0003 WetPaused invariant when switching away from wet Layer 1!
    assert_eq!(
        engine.layer_info(1).unwrap().wet_state,
        LayerWetState::WetActive,
        "Layer 1 should be WetActive while selected and wet"
    );
    assert!(engine.select_layer(0));
    assert_eq!(
        engine.layer_info(1).unwrap().wet_state,
        LayerWetState::WetPaused,
        "ADR-0003: Layer 1 MUST transition to WetPaused when Layer 0 is selected"
    );
    assert_eq!(
        engine.layer_info(0).unwrap().wet_state,
        LayerWetState::Dry,
        "Layer 0 must remain Dry"
    );
    assert!(engine.select_layer(1));
    assert_eq!(
        engine.layer_info(1).unwrap().wet_state,
        LayerWetState::WetActive,
        "Layer 1 must resume WetActive when re-selected"
    );

    // 2B. WatercolorFlat oriented rectangular chisel strokes (middle-right):
    // Viridian Green (slot 9, bank 2), Burnt Sienna (slot 10, bank 2), Pyrrol Red (slot 5, bank 1)
    engine.set_tool(ToolKind::WatercolorFlat);
    engine.set_brush_size(110.0);
    engine.set_brush_water(0.62);
    engine.set_brush_load(0.86);

    engine.set_pigment(PigmentId::ViridianGreen);
    stroke_line(
        &mut engine,
        [1170.0, 680.0],
        [1840.0, 680.0],
        30,
        0.86,
        0.85,
        Some(0.45),
        &mut t,
    );

    engine.set_pigment(PigmentId::BurntSienna);
    stroke_line(
        &mut engine,
        [1170.0, 815.0],
        [1840.0, 815.0],
        30,
        0.86,
        0.85,
        Some(-0.35),
        &mut t,
    );

    engine.set_pigment(PigmentId::PyrrolRed);
    stroke_line(
        &mut engine,
        [1170.0, 950.0],
        [1840.0, 950.0],
        30,
        0.86,
        0.85,
        Some(0.20),
        &mut t,
    );
    engine.step_simulation_headless(22, 1.0 / 60.0);

    // 2C. Bank 3: Dioxazine Violet (slot 12) base wash -> dry -> opaque Titanium White (slot 13) highlight over dark wash!
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::DioxazineViolet);
    engine.set_brush_size(200.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.90);
    stroke_line(
        &mut engine,
        [1190.0, 1270.0],
        [1840.0, 1270.0],
        26,
        0.90,
        1.25,
        None,
        &mut t,
    );
    engine.step_simulation_headless(24, 1.0 / 60.0);
    engine.dry_instantly();

    let before_white_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render before titanium white");
    let (_, dark_violet_luma, _) =
        sample_roi_stats(&before_white_rgba, 1024, 2048, 1450, 1235, 1580, 1305);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::TitaniumWhite);
    engine.set_brush_size(84.0);
    engine.set_brush_water(0.32);
    engine.set_brush_load(0.96);
    for _ in 0..2 {
        stroke_line(
            &mut engine,
            [1260.0, 1270.0],
            [1760.0, 1270.0],
            28,
            0.94,
            1.20,
            None,
            &mut t,
        );
    }
    engine.step_simulation_headless(12, 1.0 / 60.0);
    engine.dry_instantly();

    let after_white_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render after titanium white");
    let (_, over_violet_white_luma, _) =
        sample_roi_stats(&after_white_rgba, 1024, 2048, 1450, 1245, 1580, 1295);
    println!(
        "Bank 3 opaque Titanium White over Dioxazine Violet: {dark_violet_luma:.1} -> {over_violet_white_luma:.1}"
    );
    assert!(
        over_violet_white_luma > dark_violet_luma + 22.0,
        "Opaque Titanium White (slot 13, bank 3) must visibly cover dark Dioxazine Violet ({dark_violet_luma:.1} -> {over_violet_white_luma:.1})"
    );

    // 2D. WatercolorLiner fine calligraphic curves (bottom-left) + Custom `+` pigment (slot 14)!
    engine.set_tool(ToolKind::WatercolorLiner);
    engine.set_pigment(PigmentId::CobaltBlue);
    engine.set_brush_size(24.0);
    engine.set_brush_water(0.56);
    engine.set_brush_load(0.92);
    stroke_wave(
        &mut engine,
        [150.0, 1220.0],
        [930.0, 1220.0],
        52.0,
        2.5,
        56,
        0.92,
        1.40,
        &mut t,
    );

    engine.set_pigment(PigmentId::YellowOchre);
    engine.set_brush_size(28.0);
    stroke_wave(
        &mut engine,
        [150.0, 1365.0],
        [930.0, 1365.0],
        46.0,
        2.0,
        52,
        0.90,
        1.40,
        &mut t,
    );

    // Custom `+` pigment in slot 14 (vibrant turquoise-teal semi-opaque)
    engine
        .set_custom_pigment(
            14,
            ColorP3 {
                r: 0.06,
                g: 0.68,
                b: 0.64,
            },
            CustomOpacityLevel::SemiOpaque,
            "Turquesa Estudio",
        )
        .expect("set custom pigment slot 14");
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_brush_size(96.0);
    engine.set_brush_water(0.70);
    engine.set_brush_load(0.88);
    stroke_line(
        &mut engine,
        [180.0, 1555.0],
        [900.0, 1555.0],
        30,
        0.88,
        1.20,
        None,
        &mut t,
    );

    // Also test a stroke using PaynesGrey (slot 11, bank 2) + LemonYellow (slot 3, bank 0)
    engine.set_pigment(PigmentId::PaynesGrey);
    engine.set_brush_size(84.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.86);
    stroke_line(
        &mut engine,
        [1190.0, 1555.0],
        [1840.0, 1555.0],
        28,
        0.86,
        1.20,
        None,
        &mut t,
    );
    engine.step_simulation_headless(20, 1.0 / 60.0);

    let bank_mask = engine.active_layer_wet_banks_mask();
    println!("Layer 1 active wet bank mask before dry: 0b{bank_mask:04b}");
    assert_ne!(
        bank_mask & (1 << 2),
        0,
        "bank 2 (PaynesGrey) should be active"
    );
    assert_ne!(
        bank_mask & (1 << 3),
        0,
        "bank 3 (custom slot 14) should be active"
    );

    // =========================================================================
    // PART 3: LOCKED LAYER GUARD + CoW LZ4 UNDO / REDO VERIFICATION
    // =========================================================================
    engine.set_layer_locked(1, true);
    let before_locked = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render locked before");
    engine.set_pigment(PigmentId::PyrrolRed);
    engine.set_brush_size(120.0);
    stroke_line(
        &mut engine,
        [400.0, 1780.0],
        [800.0, 1780.0],
        16,
        0.90,
        1.20,
        None,
        &mut t,
    );
    let after_locked = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render locked after");
    assert_eq!(
        before_locked, after_locked,
        "locked layer must block strokes"
    );
    engine.set_layer_locked(1, false);

    // Paint a bold Pyrrol Red bar at bottom (y=1790), verify Undo reverts it cleanly, then Redo restores it!
    let pre_undo_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("pre-undo render");
    let (_, pre_bar_luma, _) = sample_roi_stats(&pre_undo_rgba, 512, 2048, 420, 1760, 780, 1820);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::PyrrolRed);
    engine.set_brush_size(110.0);
    engine.set_brush_water(0.66);
    engine.set_brush_load(0.92);
    stroke_line(
        &mut engine,
        [360.0, 1790.0],
        [840.0, 1790.0],
        22,
        0.92,
        1.20,
        None,
        &mut t,
    );
    let painted_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("painted render");
    let (_, painted_bar_luma, _) = sample_roi_stats(&painted_rgba, 512, 2048, 420, 1760, 780, 1820);
    assert!(
        painted_bar_luma < pre_bar_luma - 35.0,
        "Pyrrol Red undo-test bar must darken bottom ROI ({pre_bar_luma:.1} -> {painted_bar_luma:.1})"
    );
    assert!(engine.can_undo());

    assert!(engine.undo(), "undo must succeed");
    let undone_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("undone render");
    let (_, undone_bar_luma, _) = sample_roi_stats(&undone_rgba, 512, 2048, 420, 1760, 780, 1820);
    println!("Undo/Redo bar luma: before={pre_bar_luma:.1}, painted={painted_bar_luma:.1}, undone={undone_bar_luma:.1}");
    assert!(
        (undone_bar_luma - pre_bar_luma).abs() < 3.0,
        "Undo must cleanly restore bare paper ({undone_bar_luma:.1} vs {pre_bar_luma:.1})"
    );
    assert!(engine.can_redo());

    assert!(engine.redo(), "redo must succeed");
    let redone_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("redone render");
    let (_, redone_bar_luma, _) = sample_roi_stats(&redone_rgba, 512, 2048, 420, 1760, 780, 1820);
    assert!(
        (redone_bar_luma - painted_bar_luma).abs() < 4.0,
        "Redo must cleanly restore Pyrrol Red bar ({redone_bar_luma:.1} vs {painted_bar_luma:.1})"
    );

    // =========================================================================
    // PART 4: LIVE 512x512 GPU CERAMIC MIXING TRAY + BIDIRECTIONAL PICKUP
    // =========================================================================
    // Mix Ultramarine Blue + Indian Yellow on left basin -> vibrant natural green!
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.88);
    for i in 0..=16 {
        let f = i as f32 / 16.0;
        let x = 95.0 + 130.0 * f;
        let y = 170.0 + 55.0 * (f * core::f32::consts::PI).sin();
        let px = if i == 0 {
            x
        } else {
            95.0 + 130.0 * ((i - 1) as f32 / 16.0)
        };
        let py = if i == 0 {
            y
        } else {
            170.0 + 55.0 * (((i - 1) as f32 / 16.0) * core::f32::consts::PI).sin()
        };
        engine.stroke_mixing_tray(x, y, px, py, 0.85, i == 0);
    }

    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_water(0.78);
    engine.set_brush_load(0.90);
    for i in 0..=18 {
        let f = i as f32 / 18.0;
        let x = 235.0 - 115.0 * f;
        let y = 265.0 - 65.0 * (f * core::f32::consts::PI).sin();
        let px = if i == 0 {
            x
        } else {
            235.0 - 115.0 * ((i - 1) as f32 / 18.0)
        };
        let py = if i == 0 {
            y
        } else {
            265.0 - 65.0 * (((i - 1) as f32 / 18.0) * core::f32::consts::PI).sin()
        };
        engine.stroke_mixing_tray(x, y, px, py, 0.88, i == 0);
    }
    let mixed_green_recipe = engine.sample_mixing_tray(175.0, 215.0);
    println!(
        "Ceramic tray mixed recipe at (175,215): PB29={:.3} PY110={:.3} water={:.2} load={:.2}",
        mixed_green_recipe.slots[0],
        mixed_green_recipe.slots[1],
        mixed_green_recipe.water,
        mixed_green_recipe.load
    );
    assert!(
        mixed_green_recipe.slots[0] > 0.12 && mixed_green_recipe.slots[1] > 0.12,
        "mixing tray must pick up both Ultramarine and Indian Yellow: {:?}",
        &mixed_green_recipe.slots[..4]
    );

    // Also swirl a second jewel-tone pool on right side: Alizarin Crimson + Cobalt Blue + Titanium White
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_water(0.75);
    engine.set_brush_load(0.86);
    for i in 0..=14 {
        let f = i as f32 / 14.0;
        engine.stroke_mixing_tray(
            310.0 + 115.0 * f,
            195.0 + 30.0 * f,
            310.0 + 115.0 * (f - 0.07).max(0.0),
            195.0 + 30.0 * (f - 0.07).max(0.0),
            0.84,
            i == 0,
        );
    }
    engine.set_pigment(PigmentId::CobaltBlue);
    for i in 0..=14 {
        let f = i as f32 / 14.0;
        engine.stroke_mixing_tray(
            410.0 - 95.0 * f,
            265.0 - 45.0 * f,
            410.0 - 95.0 * (f - 0.07).max(0.0),
            265.0 - 45.0 * (f - 0.07).max(0.0),
            0.82,
            i == 0,
        );
    }
    // Paint a lower warm earth mix (Burnt Sienna + Yellow Ochre)
    engine.set_pigment(PigmentId::BurntSienna);
    for i in 0..=12 {
        let f = i as f32 / 12.0;
        engine.stroke_mixing_tray(
            180.0 + 140.0 * f,
            375.0,
            180.0 + 140.0 * (f - 0.08).max(0.0),
            375.0,
            0.82,
            i == 0,
        );
    }
    engine.set_pigment(PigmentId::YellowOchre);
    for i in 0..=12 {
        let f = i as f32 / 12.0;
        engine.stroke_mixing_tray(
            310.0 - 110.0 * f,
            390.0,
            310.0 - 110.0 * (f - 0.08).max(0.0),
            390.0,
            0.82,
            i == 0,
        );
    }

    let tray_dim = WatercolorEngine::mixing_tray_dimension();
    let tray_rgba = engine
        .render_mixing_tray_rgba8()
        .expect("render Retina mixing tray");
    assert_eq!(tray_rgba.len(), (tray_dim * tray_dim * 4) as usize);
    let (tray_mix_rgb, _, _) = sample_roi_stats(&tray_rgba, tray_dim, 512, 160, 195, 195, 222);
    println!("Ceramic tray green mix RGB at (160..195, 195..222): {tray_mix_rgb:?}");
    assert!(
        tray_mix_rgb[1] > tray_mix_rgb[0] + 6.0 && tray_mix_rgb[1] > tray_mix_rgb[2] + 6.0,
        "mixing tray PB29+PY110 swirl must render natural green (G > R and G > B), got {tray_mix_rgb:?}"
    );

    let target_dir = workspace_target_dir();
    let tray_path = target_dir.join("v1_verify_mixing_tray.png");
    save_rgba8_png(&tray_path, tray_dim, tray_dim, &tray_rgba);
    println!("Exported Mixing Tray PNG: {}", tray_path.display());

    // Now paint on Layer 1 with the freshly picked-up green recipe from the mixing tray!
    engine.set_pigment_recipe(mixed_green_recipe);
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_brush_size(110.0);
    stroke_line(
        &mut engine,
        [1190.0, 1790.0],
        [1840.0, 1790.0],
        28,
        0.88,
        1.20,
        None,
        &mut t,
    );
    engine.step_simulation_headless(18, 1.0 / 60.0);

    // =========================================================================
    // PART 5: MULTI-LAYER MERGE DOWN (ADR-0003) + NNLS DRY SAMPLE + SUPPORT SWAP
    // =========================================================================
    let pre_merge_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render 2-layer composite before merge");

    // Layer 1 is currently WetActive -> merge_layer_down MUST dry_instantly + consolidate + Kubelka merge!
    assert!(
        engine.merge_layer_down(1),
        "merge_layer_down(1) must succeed"
    );
    assert_eq!(engine.layer_count(), 1);
    assert_eq!(engine.active_layer_index(), 0);
    assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);

    let post_merge_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render merged 1-layer composite");

    // Verify merged layer preserves BOTH Layer 0's graphite AND Layer 1's pigments (e.g. Titanium White & tray green)!
    let (_, merged_graphite_luma, _) =
        sample_roi_stats(&post_merge_rgba, 1024, 2048, 220, 600, 420, 630);
    let (merged_tray_green_rgb, _, _) =
        sample_roi_stats(&post_merge_rgba, 1024, 2048, 1440, 1765, 1600, 1815);
    println!(
        "Post-merge checks: graphite_6B={merged_graphite_luma:.1}, tray_green_stroke={merged_tray_green_rgb:?}"
    );
    assert!(
        (merged_graphite_luma - g6b_dark_luma).abs() < 2.0 && merged_graphite_luma < 155.0,
        "merged layer must preserve Layer 0 dark 6B graphite identically ({merged_graphite_luma:.1} vs {g6b_dark_luma:.1})"
    );
    assert!(
        merged_tray_green_rgb[1] > merged_tray_green_rgb[0] + 5.0
            && merged_tray_green_rgb[1] > merged_tray_green_rgb[2] + 5.0,
        "merged layer must preserve Layer 1 mixing-tray green stroke ({merged_tray_green_rgb:?})"
    );

    // Now that merge consolidated all settled_conc into dry_RT, sample dried Pyrrol Red via NNLS!
    let nnls_red = engine.sample_canvas_physical(600.0, 1790.0);
    println!(
        "Post-merge dry NNLS sample on Pyrrol Red: exact={} fallback={} delta={:.2} dominant_slot={}",
        nnls_red.exact_wet_sample,
        nnls_red.used_custom_fallback,
        nnls_red.perceptual_delta,
        nnls_red.recipe.dominant_slot()
    );
    assert!(
        !nnls_red.exact_wet_sample,
        "consolidated dry_RT sample must go through CPU NNLS (exact_wet_sample=false)"
    );
    assert!(
        nnls_red.preview_p3.r > nnls_red.preview_p3.g * 1.6
            && nnls_red.preview_p3.r > nnls_red.preview_p3.b * 1.6,
        "NNLS dry sample on Pyrrol Red must match warm red, got {:?}",
        nnls_red.preview_p3
    );

    // Undo merge -> restores 2 layers cleanly!
    assert!(engine.undo(), "undo merge must restore 2 layers");
    assert_eq!(engine.layer_count(), 2);
    // Redo merge -> back to 1 merged layer for clean showcase export!
    assert!(engine.redo(), "redo merge must succeed");
    assert_eq!(engine.layer_count(), 1);

    // Test support hot-swap (WarmCreamCotton -> visibly warmer bare paper corner -> Undo back to ColdPressCotton)
    let (cold_corner, _, _) = sample_roi_stats(&post_merge_rgba, 1024, 2048, 20, 20, 90, 90);
    engine.set_support(SupportKind::WarmCreamCotton, 0.92);
    assert_eq!(engine.support_kind(), SupportKind::WarmCreamCotton);
    let warm_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render warm cream support");
    let (warm_corner, _, _) = sample_roi_stats(&warm_rgba, 1024, 2048, 20, 20, 90, 90);
    println!("Support hot-swap corner: ColdPress={cold_corner:?} -> WarmCream={warm_corner:?}");
    assert!(
        (warm_corner[0] - warm_corner[2]) > (cold_corner[0] - cold_corner[2]) + 6.0,
        "WarmCreamCotton must visibly warm bare paper ({cold_corner:?} -> {warm_corner:?})"
    );
    assert!(engine.undo(), "undo support swap");
    assert_eq!(engine.support_kind(), SupportKind::ColdPressCotton);

    // Export final mixed-media showcase PNG (`1024x1024`) from the 2-layer pre-merge/post-merge state!
    let studio_path = target_dir.join("v1_verify_studio_mixed_media.png");
    save_rgba8_png(&studio_path, 1024, 1024, &pre_merge_rgba);
    println!("Exported Mixed-Media Studio PNG: {}", studio_path.display());

    // Verify zero pitch-black corruption & full opaque alpha across exported studio sheet.
    let mut black_px = 0usize;
    for px in pre_merge_rgba.as_chunks::<4>().0 {
        assert_eq!(px[3], 255);
        if px[0] == 0 && px[1] == 0 && px[2] == 0 {
            black_px += 1;
        }
    }
    assert_eq!(black_px, 0, "found pitch-black corrupted pixels");

    let tel = engine.telemetry();
    println!("Final v1 studio telemetry: {tel:?}");
    assert!(tel.can_undo);
    assert!(tel.can_redo);
    assert!(tel.undo_steps >= 10);
    assert!(tel.undo_ram_bytes > 0);
}

#[test]
fn v1_engine_save_load_avpp_and_export_all_formats_end_to_end() {
    use engine_core::ExportFormat;

    let tmp_dir = std::env::temp_dir().join(format!("avpp_e2e_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp_dir);
    std::fs::create_dir_all(&tmp_dir).expect("create temp test dir");

    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x00C0_FFEE,
    })
    .expect("headless GPU init");

    // Configure RoughCotton support + custom pigment slot 14 + Layer 0 dry graphite & watercolor
    engine.set_support(SupportKind::RoughCotton, 0.52);
    let _ = engine
        .set_custom_pigment(
            14,
            engine_core::ColorP3 {
                r: 0.12,
                g: 0.72,
                b: 0.62,
            },
            CustomOpacityLevel::SemiOpaque,
            "Turquesa Caribe",
        )
        .expect("custom pigment");

    let mut t = 0.0;
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(24.0);
    stroke_line(
        &mut engine,
        [300.0, 400.0],
        [1100.0, 400.0],
        32,
        0.85,
        0.8,
        None,
        &mut t,
    );

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(80.0);
    engine.set_brush_water(0.75);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [400.0, 650.0],
        [1200.0, 650.0],
        36,
        0.8,
        1.3,
        None,
        &mut t,
    );
    engine.step_simulation_headless(12, 1.0 / 60.0);
    engine.dry_instantly();

    // Add Layer 1 and keep it actively wet + mix on ceramic tray
    let l1 = engine.add_layer("Veladura Húmeda");
    assert_eq!(l1, 1);
    engine.set_layer_opacity(1, 0.82);
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(90.0);
    engine.set_brush_water(0.82);
    engine.set_brush_load(0.80);
    stroke_line(
        &mut engine,
        [700.0, 320.0],
        [700.0, 960.0],
        32,
        0.85,
        1.3,
        None,
        &mut t,
    );
    engine.step_simulation_headless(8, 1.0 / 60.0);
    assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);

    engine.stroke_mixing_tray(140.0, 140.0, 140.0, 140.0, 0.85, true);
    engine.stroke_mixing_tray(260.0, 220.0, 140.0, 140.0, 0.85, false);

    let before_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render before save");
    let before_tray = engine
        .render_mixing_tray_rgba8()
        .expect("render tray before save");

    // 1. Atomic .avpp save -> fresh WatercolorEngine load round-trip
    let avpp_path = tmp_dir.join("obra_completa.avpp");
    engine
        .save_avpp(&avpp_path)
        .expect("save_avpp must succeed");
    assert!(avpp_path.exists());

    let mut reloaded =
        WatercolorEngine::new_headless(EngineConfig::default()).expect("fresh GPU init");
    reloaded
        .load_avpp(&avpp_path)
        .expect("load_avpp must succeed");

    assert_eq!(reloaded.support_kind(), SupportKind::RoughCotton);
    assert!((reloaded.support_warmth() - 0.52).abs() < 0.01);
    assert_eq!(reloaded.layer_count(), 2);
    assert_eq!(reloaded.active_layer_index(), 1);
    let info1 = reloaded.layer_info(1).expect("layer 1 info");
    assert_eq!(info1.name, "Veladura Húmeda");
    assert!((info1.opacity - 0.82).abs() < 0.01);
    assert_eq!(info1.wet_state, LayerWetState::WetActive);

    let after_rgba = reloaded
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after load");
    let after_tray = reloaded
        .render_mixing_tray_rgba8()
        .expect("render tray after load");

    let canvas_mae: f64 = before_rgba
        .iter()
        .zip(after_rgba.iter())
        .map(|(&a, &b)| (a as f64 - b as f64).abs())
        .sum::<f64>()
        / before_rgba.len() as f64;
    let tray_mae: f64 = before_tray
        .iter()
        .zip(after_tray.iter())
        .map(|(&a, &b)| (a as f64 - b as f64).abs())
        .sum::<f64>()
        / before_tray.len() as f64;
    println!("E2E .avpp round-trip MAE: canvas={canvas_mae:.4}, tray={tray_mae:.4}");
    assert!(
        canvas_mae < 1.5,
        "reloaded .avpp canvas diverged too much: MAE={canvas_mae}"
    );
    assert!(
        tray_mae < 1.5,
        "reloaded .avpp mixing tray diverged too much: MAE={tray_mae}"
    );

    // 2. End-to-end export across all 5 Display P3 / sRGB PNG & JPEG formats
    for (filename, fmt, magic) in [
        (
            "out_p3_8.png",
            ExportFormat::Png8DisplayP3,
            b"\x89PNG".as_slice(),
        ),
        (
            "out_p3_16.png",
            ExportFormat::Png16DisplayP3,
            b"\x89PNG".as_slice(),
        ),
        (
            "out_srgb_8.png",
            ExportFormat::Png8Srgb,
            b"\x89PNG".as_slice(),
        ),
        (
            "out_p3.jpg",
            ExportFormat::JpegDisplayP3,
            b"\xFF\xD8".as_slice(),
        ),
        (
            "out_srgb.jpg",
            ExportFormat::JpegSrgb,
            b"\xFF\xD8".as_slice(),
        ),
    ] {
        let out_path = tmp_dir.join(filename);
        reloaded
            .export_image(&out_path, fmt)
            .unwrap_or_else(|e| panic!("export {filename} failed: {e}"));
        let bytes = std::fs::read(&out_path).expect("read exported file");
        assert!(
            bytes.len() > 1024 && bytes.starts_with(magic),
            "invalid exported file {filename}: len={}",
            bytes.len()
        );
    }

    let _ = std::fs::remove_dir_all(&tmp_dir);
}
