//! Headless Apple Silicon GPU watercolor validation sheet.
//! Exercises all 6 physical watercolor phenomena, verifies quantitative optical & fluid
//! invariants, and exports `target/watercolor_verify_studio.png` + `target/watercolor_verify_moisture.png`
//! for visual inspection.

use std::fs::File;
use std::io::BufWriter;
use std::path::{Path, PathBuf};

use engine_core::{CanvasSizePreset, LayerWetState, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, RenderMode, WatercolorEngine};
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
        // Natural pressure taper at start and tail of brush stroke
        let taper = if i == 0 {
            0.75
        } else if i == steps {
            0.65
        } else {
            1.0
        };
        *time_base += 0.008;
        samples.push(StrokeSample {
            x: p0[0] + dx * t,
            y: p0[1] + dy * t,
            pressure: (pressure * taper).clamp(0.05, 1.0),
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
    wiggle_radius: f32,
    steps: usize,
    pressure: f32,
    time_base: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    for i in 0..=steps {
        let t = i as f32 / steps.max(1) as f32;
        let angle = t * core::f32::consts::TAU;
        let r = wiggle_radius * (1.0 - 0.5 * t);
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

fn sample_roi_stats(
    rgba: &[u8],
    img_w: u32,
    canvas_w: u32,
    cx0: u32,
    cy0: u32,
    cx1: u32,
    cy1: u32,
) -> ([f32; 3], f32, f32, f32, f32) {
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
            let luma = 0.2290 * r + 0.6917 * g + 0.0793 * b;
            lumas.push(luma as f32);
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
    let min_l = lumas.iter().copied().fold(f32::INFINITY, f32::min);
    let max_l = lumas.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    (mean_rgb, mean_luma, var.sqrt(), min_l, max_l)
}

#[test]
fn watercolor_headless_gpu_validation_sheet() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x51A7_E90D,
    })
    .expect("create headless WatercolorEngine on Apple Silicon GPU");

    let mut t = 0.0f64;

    // =========================================================================
    // TEST 4 (Stage 1 — Dry Base): Veladura base of Amarillo Indio -> dry_instantly()
    // Middle-Right panel: vertical golden yellow band at x=1520, y=810..1230
    // =========================================================================
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(145.0);
    engine.set_brush_water(0.74);
    engine.set_brush_load(0.88);
    stroke_line(
        &mut engine,
        [1520.0, 810.0],
        [1520.0, 1230.0],
        28,
        0.85,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(24, 1.0 / 60.0);
    engine.dry_instantly();
    assert_eq!(
        engine.telemetry().wet_state,
        LayerWetState::Dry,
        "base glaze must be Dry after dry_instantly()"
    );
    assert_eq!(
        engine.telemetry().active_tiles,
        0,
        "active_tiles must be 0 after dry_instantly()"
    );

    // =========================================================================
    // TEST 6: Gravity Tilt Run (`set_gravity(0.0, 0.85)`) Downward Pigment Drips
    // Run before flat-board Tests 1-5 so board tilt pulls ONLY Test 6 downward!
    // Bottom-Right panel: luminous wet pools at y=1445 dripping organically past y=1650+
    // =========================================================================
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(118.0);
    engine.set_brush_water(0.96);
    engine.set_brush_load(0.76);
    stroke_dwell_drop(&mut engine, [1390.0, 1445.0], 7.0, 8, 0.90, &mut t);

    engine.set_pigment(PigmentId::BurntUmber);
    engine.set_brush_size(114.0);
    engine.set_brush_water(0.96);
    engine.set_brush_load(0.78);
    stroke_dwell_drop(&mut engine, [1645.0, 1445.0], 7.0, 8, 0.90, &mut t);

    engine.set_gravity(0.0, 0.85);
    engine.step_simulation_headless(360, 1.0 / 60.0);
    engine.set_gravity(0.0, 0.0);
    engine.dry_instantly();

    // =========================================================================
    // FLAT BOARD (`0°`) TESTS 1, 2, 3, 4 (Glaze), AND 5:
    // =========================================================================

    // TEST 3 (Stage 1 — Semi-Wet Wash): Ultramarine wash to be bloomed by WaterBrush
    // Middle-Left panel: horizontal wash centered at (512, 1020)
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(215.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.84);
    stroke_line(
        &mut engine,
        [285.0, 1020.0],
        [740.0, 1020.0],
        26,
        0.88,
        1.2,
        &mut t,
    );

    // TEST 2: High-Water Azul Ultramar Wash (Granulation + Crisp Edge Darkening)
    // Top-Right panel: lush high-water oval wash centered at (1520, 380)
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(220.0);
    engine.set_brush_water(0.92);
    engine.set_brush_load(0.78);
    stroke_line(
        &mut engine,
        [1335.0, 380.0],
        [1705.0, 380.0],
        24,
        0.88,
        1.25,
        &mut t,
    );

    // Advance 95 steps so Test 2 develops rich granulation + crisp edge darkening,
    // and Test 3 matures into semi-wet state right before the clean water bloom drop!
    engine.step_simulation_headless(95, 1.0 / 60.0);

    // TEST 3 (Stage 2 — Backrun / Bloom): Clean WaterBrush drop into semi-wet wash
    engine.set_tool(ToolKind::WaterBrush);
    engine.set_brush_size(135.0);
    engine.set_brush_water(0.98);
    stroke_dwell_drop(&mut engine, [512.0, 1020.0], 20.0, 18, 0.94, &mut t);
    engine.step_simulation_headless(65, 1.0 / 60.0);

    // TEST 1: Wet-on-Wet Azul Ultramar + Amarillo Indio Crossing -> Natural Vibrant Green
    // Top-Left panel: crossing strokes centered at (512, 380)
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(135.0);
    engine.set_brush_water(0.84);
    engine.set_brush_load(0.84);
    stroke_line(
        &mut engine,
        [215.0, 235.0],
        [810.0, 525.0],
        34,
        0.86,
        1.15,
        &mut t,
    );
    engine.step_simulation_headless(10, 1.0 / 60.0);

    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(135.0);
    engine.set_brush_water(0.86);
    engine.set_brush_load(0.90);
    stroke_line(
        &mut engine,
        [215.0, 525.0],
        [810.0, 235.0],
        34,
        0.86,
        1.15,
        &mut t,
    );

    // TEST 4 (Stage 2 — Glaze): Translucent Azul Ultramar glaze over dried Amarillo Indio
    // Middle-Right panel: horizontal glaze crossing at (1520, 1020)
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(125.0);
    engine.set_brush_water(0.68);
    engine.set_brush_load(0.60);
    stroke_line(
        &mut engine,
        [1255.0, 1020.0],
        [1785.0, 1020.0],
        30,
        0.80,
        1.15,
        &mut t,
    );

    // TEST 5: Tierra Sombra Tostada Semi-Opaque -> Dry-Brush (Pincel Seco, water = 0.12)
    // Bottom-Left panel: upper semi-opaque sweep + lower dry-brush crest sweep
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::BurntUmber);
    engine.set_brush_size(110.0);
    engine.set_brush_water(0.56);
    engine.set_brush_load(0.92);
    stroke_line(
        &mut engine,
        [185.0, 1525.0],
        [845.0, 1505.0],
        38,
        0.88,
        1.05,
        &mut t,
    );

    engine.set_brush_size(128.0);
    engine.set_brush_water(0.12);
    engine.set_brush_load(0.92);
    stroke_line(
        &mut engine,
        [185.0, 1735.0],
        [855.0, 1715.0],
        42,
        0.72,
        0.55,
        &mut t,
    );

    // Let flat-board wet washes, diffusion, granulation, and edge darkening evolve organically!
    engine.step_simulation_headless(75, 1.0 / 60.0);

    let wet_telemetry = engine.telemetry();
    println!("Wet telemetry before moisture export: {wet_telemetry:?}");
    assert_eq!(wet_telemetry.wet_state, LayerWetState::WetActive);
    assert!(wet_telemetry.active_tiles > 0);

    // Export auxiliary Moisture Map while washes & gravity drips are actively wet!
    let target_dir = workspace_target_dir();
    let moisture_path = target_dir.join("watercolor_verify_moisture.png");
    let studio_path = target_dir.join("watercolor_verify_studio.png");

    engine.set_render_mode(RenderMode::MoistureMap);
    let moisture_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render moisture map");
    save_rgba8_png(&moisture_path, 1024, 1024, &moisture_rgba);

    // Switch back to StudioPaper, capture wet preview briefly, then dry_instantly() + tick!
    engine.set_render_mode(RenderMode::StudioPaper);
    let studio_wet_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render wet studio paper");

    engine.dry_instantly();
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("post-dry tick_and_render");

    let dry_telemetry = engine.telemetry();
    println!("Dry telemetry after dry_instantly + tick: {dry_telemetry:?}");
    assert_eq!(dry_telemetry.wet_state, LayerWetState::Dry);
    assert_eq!(dry_telemetry.active_tiles, 0);

    let studio_rgba = engine
        .render_to_rgba8_display_p3(1024, 1024)
        .expect("render dry studio paper");
    save_rgba8_png(&studio_path, 1024, 1024, &studio_rgba);

    println!("Exported Studio PNG:   {}", studio_path.display());
    println!("Exported Moisture PNG: {}", moisture_path.display());

    // =========================================================================
    // QUANTITATIVE PHYSICAL & OPTICAL ASSERTIONS
    // =========================================================================

    // 0. Zero pitch-black corruption or transparent alpha holes.
    let mut black_pixels = 0usize;
    for px in studio_rgba.as_chunks::<4>().0 {
        assert_eq!(px[3], 255, "alpha must be opaque 255 everywhere");
        if px[0] == 0 && px[1] == 0 && px[2] == 0 {
            black_pixels += 1;
        }
    }
    assert_eq!(black_pixels, 0, "found pitch-black corrupted pixels");

    // 1. Bare cotton paper corner check (warm natural cotton white > 220).
    let (paper_rgb, paper_luma, paper_std, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 20, 20, 120, 120);
    println!("Bare cotton paper: rgb={paper_rgb:?} luma={paper_luma:.1} std={paper_std:.2}");
    assert!(paper_luma > 218.0 && paper_luma < 252.0);

    // 2. Test 1 — Wet-on-wet Ultramarine + Indian Yellow crossing MUST be clearly GREEN!
    let (mix_rgb, mix_luma, _, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 480, 355, 545, 405);
    println!("Test 1 wet-on-wet crossing: rgb={mix_rgb:?} luma={mix_luma:.1}");
    assert!(
        mix_rgb[1] > mix_rgb[0] + 6.0 && mix_rgb[1] > mix_rgb[2] + 6.0,
        "expected natural green overlap (G > R and G > B), got {mix_rgb:?}"
    );

    // 3. Test 2 — Ultramarine wash granulation (texture variance) + crisp edge darkening!
    let (wash_inner_rgb, wash_inner_luma, wash_inner_std, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 1440, 345, 1600, 415);
    // Find darkest perimeter band along top/bottom rim of the horizontal wash (y = 250..325 and 435..510).
    let mut best_rim_luma = 255.0f32;
    for y_band in (250..=325).step_by(2) {
        let (_, l, _, _, _) =
            sample_roi_stats(&studio_rgba, 1024, 2048, 1430, y_band, 1610, y_band + 4);
        best_rim_luma = best_rim_luma.min(l);
    }
    for y_band in (435..=510).step_by(2) {
        let (_, l, _, _, _) =
            sample_roi_stats(&studio_rgba, 1024, 2048, 1430, y_band, 1610, y_band + 4);
        best_rim_luma = best_rim_luma.min(l);
    }
    println!(
        "Test 2 Ultramarine wash: inner_rgb={wash_inner_rgb:?} inner_luma={wash_inner_luma:.1} rim_luma={best_rim_luma:.1} inner_std={wash_inner_std:.2}"
    );
    assert!(
        wash_inner_rgb[2] > wash_inner_rgb[0] + 20.0,
        "Ultramarine wash should be distinctly blue, got {wash_inner_rgb:?}"
    );
    assert!(
        best_rim_luma < wash_inner_luma - 3.0,
        "expected crisp edge darkening (rim_luma {best_rim_luma:.1} < inner_luma {wash_inner_luma:.1})"
    );
    assert!(
        wash_inner_std > 3.5,
        "expected non-trivial granulation variance inside Ultramarine wash, got std={wash_inner_std:.2}"
    );

    // 4. Test 3 — Backrun / bloom: clean water drop center lighter than bloom rim!
    let (_, bloom_center_luma, _, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 492, 1000, 532, 1040);
    let mut bloom_ring_min_luma = 255.0f32;
    for offset in (48..=104).step_by(8) {
        let (_, l_right, _, _, _) = sample_roi_stats(
            &studio_rgba,
            1024,
            2048,
            512 + offset,
            1002,
            512 + offset + 12,
            1038,
        );
        let (_, l_left, _, _, _) = sample_roi_stats(
            &studio_rgba,
            1024,
            2048,
            512 - offset - 12,
            1002,
            512 - offset,
            1038,
        );
        bloom_ring_min_luma = bloom_ring_min_luma.min(l_right).min(l_left);
    }
    println!(
        "Test 3 bloom: center_luma={bloom_center_luma:.1} ring_min_luma={bloom_ring_min_luma:.1}"
    );
    assert!(
        bloom_center_luma > bloom_ring_min_luma + 8.0,
        "expected bloom center ({bloom_center_luma:.1}) lighter than darker bloom ring ({bloom_ring_min_luma:.1})"
    );

    // 5. Test 4 — Veladura (glaze): dry yellow band + blue glaze crossing = crisp green!
    let (glaze_rgb, _, _, _, _) = sample_roi_stats(&studio_rgba, 1024, 2048, 1495, 995, 1545, 1045);
    let (yellow_only_rgb, _, _, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 1495, 835, 1545, 885);
    println!("Test 4 glaze overlap={glaze_rgb:?}, dry yellow only={yellow_only_rgb:?}");
    assert!(
        glaze_rgb[1] > glaze_rgb[0] + 4.0 && glaze_rgb[1] > glaze_rgb[2] + 4.0,
        "expected translucent green glaze overlap, got {glaze_rgb:?}"
    );
    assert!(
        yellow_only_rgb[0] > yellow_only_rgb[2] + 50.0
            && yellow_only_rgb[1] > yellow_only_rgb[2] + 35.0,
        "dry yellow outside glaze should stay luminous warm yellow, got {yellow_only_rgb:?}"
    );

    // 6. Test 5 — Dry-brush (pincel seco): high crest/valley contrast with white cotton peeking through!
    let (_, dry_mean, dry_std, dry_min, dry_max) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 250, 1700, 780, 1755);
    println!(
        "Test 5 dry-brush: mean={dry_mean:.1} std={dry_std:.2} min={dry_min:.1} max={dry_max:.1}"
    );
    assert!(
        dry_max > 210.0 && dry_min < 175.0 && dry_std > 12.0,
        "expected strong crest/valley dry-brush skip contrast, got min={dry_min:.1} max={dry_max:.1} std={dry_std:.2}"
    );

    // 7. Test 6 — Gravity tilt run: drained translucent upper wash running into dark pooled teardrop tip!
    let (above_rgb, above_luma, _, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 1370, 1310, 1410, 1350);
    let (upper_bead_rgb, upper_bead_luma, _, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 1370, 1400, 1410, 1445);
    let (drip_rgb, drip_luma, _, _, _) =
        sample_roi_stats(&studio_rgba, 1024, 2048, 1372, 1520, 1408, 1595);
    println!(
        "Test 6 gravity run: above={above_rgb:?} ({above_luma:.1}), drained_top={upper_bead_rgb:?} ({upper_bead_luma:.1}), pooled_drip_tip={drip_rgb:?} ({drip_luma:.1})"
    );
    assert!(
        drip_luma < above_luma - 35.0 && drip_rgb[2] > drip_rgb[0] + 20.0,
        "expected visible downward blue gravity drip below dab (above={above_luma:.1}, drip={drip_luma:.1}, rgb={drip_rgb:?})"
    );
    assert!(
        drip_luma < upper_bead_luma - 25.0,
        "expected gravity to drain upper wash ({upper_bead_luma:.1}) into darker lower teardrop pool ({drip_luma:.1})"
    );

    // 8. Wet -> Dry continuity check (Saunderson continuous shift: mild lightening, zero wild color jump).
    let (wet_mix_rgb, wet_mix_luma, _, _, _) =
        sample_roi_stats(&studio_wet_rgba, 1024, 2048, 480, 355, 545, 405);
    println!(
        "Wet->Dry continuity on Test 1: wet={wet_mix_rgb:?} ({wet_mix_luma:.1}) -> dry={mix_rgb:?} ({mix_luma:.1})"
    );
    assert!(
        (mix_luma - wet_mix_luma).abs() < 30.0,
        "wet-to-dry drying shift should be subtle and continuous"
    );
}
