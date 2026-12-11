//! Real-GPU Stress & Edge-Case Verification Suite for AVeryPersonalPainter v1.
//!
//! Exercises on the live Apple Silicon Metal GPU:
//! 1. Full-wet 4K (`4096x4096`) adaptive 30 Hz throttle (ADR-0005), local-halo stroke undo
//!    memory compactness (preventing 4096-tile synchronous readback stalls), and `dry_instantly`.
//! 2. All 3 non-square studio sheet presets (`CanvasA4Portrait`, `CanvasA4Landscape`,
//!    `Canvas3x2Landscape`) with 4-corner watercolor + graphite boundary clamping,
//!    multi-layer `merge_layer_down`, Display P3 rendering, and `.avpp` save/load fidelity.
//! 3. Strict locked-layer immutability across strokes, `clear_canvas`, `wet_entire_support`,
//!    and `dry_instantly`, plus ADR-0003 single-active-simulation `WetPaused` layer isolation.
//! 4. Multi-frame streaming interactive stroke (`Down` -> 6× `Move` -> `Up`, each with
//!    `tick_and_render`) CoW LZ4 undo/redo pixel roundtrip.

use std::time::Instant;

use engine_core::{CanvasSizePreset, LayerWetState, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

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
            0.82
        } else if i == steps {
            0.72
        } else {
            1.0
        };
        *time_base += 0.008;
        samples.push(StrokeSample {
            x: p0[0] + dx * t,
            y: p0[1] + dy * t,
            pressure: (pressure * taper).clamp(0.10, 1.0),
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
fn sample_roi_mean_luma(
    rgba: &[u8],
    img_w: u32,
    img_h: u32,
    canvas_w: u32,
    canvas_h: u32,
    cx0: u32,
    cy0: u32,
    cx1: u32,
    cy1: u32,
) -> f32 {
    let sx = img_w as f32 / canvas_w.max(1) as f32;
    let sy = img_h as f32 / canvas_h.max(1) as f32;
    let x0 = ((cx0 as f32 * sx) as u32).min(img_w - 1);
    let y0 = ((cy0 as f32 * sy) as u32).min(img_h - 1);
    let x1 = ((cx1 as f32 * sx) as u32).min(img_w - 1);
    let y1 = ((cy1 as f32 * sy) as u32).min(img_h - 1);

    let mut sum = 0.0f64;
    let mut count = 0usize;
    for y in y0..=y1 {
        for x in x0..=x1 {
            let idx = ((y * img_w + x) * 4) as usize;
            let r = rgba[idx] as f64;
            let g = rgba[idx + 1] as f64;
            let b = rgba[idx + 2] as f64;
            sum += 0.2290 * r + 0.6917 * g + 0.0793 * b;
            count += 1;
        }
    }
    (sum / count.max(1) as f64) as f32
}

fn image_mae(a: &[u8], b: &[u8]) -> f64 {
    assert_eq!(a.len(), b.len());
    let sum: f64 = a
        .iter()
        .zip(b.iter())
        .map(|(&pa, &pb)| (pa as f64 - pb as f64).abs())
        .sum();
    sum / a.len().max(1) as f64
}

fn assert_no_corrupted_pixels(rgba: &[u8], label: &str) {
    assert!(!rgba.is_empty() && rgba.len().is_multiple_of(4));
    let mut black_px = 0usize;
    let mut transparent_px = 0usize;
    for px in rgba.as_chunks::<4>().0 {
        if px[3] != 255 {
            transparent_px += 1;
        }
        if px[0] == 0 && px[1] == 0 && px[2] == 0 {
            black_px += 1;
        }
    }
    assert_eq!(
        transparent_px, 0,
        "{label}: found {transparent_px} non-opaque pixels"
    );
    assert_eq!(
        black_px, 0,
        "{label}: found {black_px} pitch-black / NaN-clamped corrupted pixels"
    );
}

#[test]
fn stress_4k_full_wet_adaptive_30hz_stroke_undo_and_dry() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas4K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x51A7_E90D,
    })
    .expect("initialize headless 4K WatercolorEngine");

    let init_tel = engine.telemetry();
    assert_eq!(init_tel.canvas_width, 4096);
    assert_eq!(init_tel.canvas_height, 4096);
    assert_eq!(init_tel.total_tiles, 4096);
    assert_eq!(init_tel.active_tiles, 0);

    // Pre-wet entire 4K sheet (4096 active wet tiles -> ADR-0005 adaptive 30 Hz mode).
    engine.wet_entire_support(0.72);
    let wet_tel = engine.telemetry();
    assert_eq!(wet_tel.active_tiles, 4096);
    assert_eq!(wet_tel.total_tiles, 4096);
    assert_eq!(wet_tel.wet_state, LayerWetState::WetActive);
    assert!(
        (wet_tel.sim_hz - 30.0).abs() < 1e-3,
        "4K full-wet must throttle to 30 Hz, got {}",
        wet_tel.sim_hz
    );

    let undo_bytes_before_stroke = wet_tel.undo_ram_bytes;
    let undo_steps_before_stroke = wet_tel.undo_steps;

    // Paint a localized wet stroke across center (1800..2200, 2000) across multiple live frames.
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(110.0);
    engine.set_brush_water(0.78);
    engine.set_brush_load(0.88);

    let stroke_start = Instant::now();
    let frame_count = 8usize;
    let mut time_sec = 0.0f64;
    for i in 0..frame_count {
        let t = i as f32 / (frame_count - 1) as f32;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == frame_count - 1 {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        time_sec += 1.0 / 60.0;
        let sample = StrokeSample {
            x: 1800.0 + 400.0 * t,
            y: 2000.0,
            pressure: 0.86,
            altitude: 1.22,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        };
        engine.push_stroke_samples(&[sample]);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("4K full-wet tick_and_render");
        let frame_tel = engine.telemetry();
        assert_eq!(
            frame_tel.sim_hz, 30.0,
            "frame {i}: expected exact 30.0 Hz ADR-0005 throttle on 4K > 65% wet, got {}",
            frame_tel.sim_hz
        );
    }
    let stroke_elapsed_ms = stroke_start.elapsed().as_secs_f64() * 1000.0;

    let after_stroke_tel = engine.telemetry();
    assert_eq!(
        after_stroke_tel.undo_steps,
        undo_steps_before_stroke + 1,
        "completed multi-frame stroke must commit exactly 1 undo delta"
    );
    let stroke_undo_delta_bytes = after_stroke_tel
        .undo_ram_bytes
        .saturating_sub(undo_bytes_before_stroke);
    println!(
        "4K full-wet telemetry: sim_hz={:.1}, active_tiles={}/{}, vram={:.1} MiB, undo_before={:.2} MiB, undo_after={:.2} MiB, stroke_undo_delta={:.2} MiB, 8-frame_ms={:.1}",
        after_stroke_tel.sim_hz,
        after_stroke_tel.active_tiles,
        after_stroke_tel.total_tiles,
        after_stroke_tel.vram_bytes as f64 / (1024.0 * 1024.0),
        undo_bytes_before_stroke as f64 / (1024.0 * 1024.0),
        after_stroke_tel.undo_ram_bytes as f64 / (1024.0 * 1024.0),
        stroke_undo_delta_bytes as f64 / (1024.0 * 1024.0),
        stroke_elapsed_ms,
    );
    assert!(
        stroke_undo_delta_bytes > 0,
        "stroke undo delta must record local tile changes"
    );
    assert!(
        stroke_undo_delta_bytes < 40 * 1024 * 1024,
        "4K pre-wetted stroke undo delta must capture ONLY local halo tiles (< 40 MiB), got {:.2} MiB",
        stroke_undo_delta_bytes as f64 / (1024.0 * 1024.0)
    );

    // Dry the full 4K canvas instantly, tick, and verify Dry state + clean render.
    engine.dry_instantly();
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("tick after 4K dry_instantly");
    let dry_tel = engine.telemetry();
    println!(
        "4K post-dry telemetry: sim_hz={:.1}, active_tiles={}/{}, wet_state={:?}, vram={:.1} MiB, undo_ram={:.2} MiB",
        dry_tel.sim_hz,
        dry_tel.active_tiles,
        dry_tel.total_tiles,
        dry_tel.wet_state,
        dry_tel.vram_bytes as f64 / (1024.0 * 1024.0),
        dry_tel.undo_ram_bytes as f64 / (1024.0 * 1024.0),
    );
    assert_eq!(dry_tel.active_tiles, 0);
    assert_eq!(dry_tel.wet_state, LayerWetState::Dry);
    assert!((dry_tel.sim_hz - 60.0).abs() < 1e-3);

    let rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render 4K dried canvas to 512x512");
    assert_eq!(rgba.len(), 512 * 512 * 4);
    assert_no_corrupted_pixels(&rgba, "4K full-wet dried render");

    let paper_luma = sample_roi_mean_luma(&rgba, 512, 512, 4096, 4096, 128, 128, 384, 384);
    let stroke_luma = sample_roi_mean_luma(&rgba, 512, 512, 4096, 4096, 1850, 1970, 2150, 2030);
    println!("4K dried render luma: paper={paper_luma:.1}, center_stroke={stroke_luma:.1}");
    assert!(
        stroke_luma < paper_luma - 15.0,
        "4K dried center stroke ({stroke_luma:.1}) must remain visibly darker than bare paper ({paper_luma:.1})"
    );
}

#[test]
fn non_square_canvas_formats_corners_graphite_merge_and_avpp() {
    let tmp_dir = std::env::temp_dir().join(format!("avpp_non_square_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp_dir);
    std::fs::create_dir_all(&tmp_dir).expect("create temp test dir");

    let presets = [
        (
            CanvasSizePreset::CanvasA4Portrait,
            2048u32,
            2880u32,
            "a4_portrait",
        ),
        (
            CanvasSizePreset::CanvasA4Landscape,
            2880u32,
            2048u32,
            "a4_landscape",
        ),
        (
            CanvasSizePreset::Canvas3x2Landscape,
            3072u32,
            2048u32,
            "3x2_landscape",
        ),
        (
            CanvasSizePreset::CanvasA4Portrait300,
            2496u32,
            3520u32,
            "a4_portrait_300ppi",
        ),
        (
            CanvasSizePreset::CanvasA4Landscape300,
            3520u32,
            2496u32,
            "a4_landscape_300ppi",
        ),
    ];

    for (preset, expected_w, expected_h, tag) in presets {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: preset,
            surface_width: 1024,
            surface_height: 1024,
            scale_factor: 1.0,
            paper_seed: 0x00A4_3201,
        })
        .unwrap_or_else(|e| panic!("init {tag} failed: {e}"));

        let tel = engine.telemetry();
        assert_eq!(tel.canvas_width, expected_w, "{tag}: width mismatch");
        assert_eq!(tel.canvas_height, expected_h, "{tag}: height mismatch");
        assert_eq!(
            tel.total_tiles,
            (expected_w / 64) * (expected_h / 64),
            "{tag}: total_tiles mismatch"
        );

        let wf = expected_w as f32;
        let hf = expected_h as f32;
        let out_w = expected_w / 4;
        let out_h = expected_h / 4;

        let bare_rgba = engine
            .render_to_rgba8_display_p3(out_w, out_h)
            .expect("render bare non-square sheet");
        assert_no_corrupted_pixels(&bare_rgba, &format!("{tag}_bare"));
        let bare_luma = sample_roi_mean_luma(
            &bare_rgba,
            out_w,
            out_h,
            expected_w,
            expected_h,
            expected_w / 2 - 80,
            expected_h / 2 - 80,
            expected_w / 2 + 80,
            expected_h / 2 + 80,
        );

        let mut t = 0.0f64;

        // Layer 0: Graphite 6B + Watercolor strokes right into all 4 corners (boundary clamping!).
        engine.set_tool(ToolKind::Graphite6B);
        engine.set_brush_size(28.0);
        let corner_graphite = [
            ([6.0, 12.0], [160.0, 96.0]),
            ([wf - 160.0, 12.0], [wf - 6.0, 96.0]),
            ([6.0, hf - 96.0], [160.0, hf - 6.0]),
            ([wf - 160.0, hf - 96.0], [wf - 6.0, hf - 6.0]),
        ];
        for (p0, p1) in corner_graphite {
            stroke_line(&mut engine, p0, p1, 18, 0.90, 0.85, &mut t);
        }
        assert!(
            engine.active_layer_graphite_tiles() >= 4,
            "{tag}: expected graphite tiles across all 4 corners, got {}",
            engine.active_layer_graphite_tiles()
        );

        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_brush_size(110.0);
        engine.set_brush_water(0.76);
        engine.set_brush_load(0.88);
        let corner_wc = [
            (PigmentId::UltramarineBlue, [18.0, 48.0], [200.0, 130.0]),
            (
                PigmentId::IndianYellow,
                [wf - 200.0, 48.0],
                [wf - 18.0, 130.0],
            ),
            (
                PigmentId::BurntSienna,
                [18.0, hf - 130.0],
                [200.0, hf - 32.0],
            ),
            (
                PigmentId::AlizarinCrimson,
                [wf - 200.0, hf - 130.0],
                [wf - 18.0, hf - 32.0],
            ),
        ];
        for (pigment, p0, p1) in corner_wc {
            engine.set_pigment(pigment);
            stroke_line(&mut engine, p0, p1, 16, 0.88, 1.20, &mut t);
        }
        engine.step_simulation_headless(12, 1.0 / 60.0);

        // Layer 1: Paint additional corner + cross strokes, then merge_layer_down!
        let l1 = engine.add_layer("Capa Esquinas");
        assert_eq!(l1, 1);
        engine.set_tool(ToolKind::WatercolorRound);
        engine.set_pigment(PigmentId::PhthaloBlue);
        engine.set_brush_size(96.0);
        engine.set_brush_water(0.72);
        engine.set_brush_load(0.86);
        stroke_line(
            &mut engine,
            [40.0, 40.0],
            [240.0, 220.0],
            18,
            0.86,
            1.25,
            &mut t,
        );
        stroke_line(
            &mut engine,
            [wf - 240.0, hf - 220.0],
            [wf - 40.0, hf - 40.0],
            18,
            0.86,
            1.25,
            &mut t,
        );
        engine.set_tool(ToolKind::Graphite2B);
        engine.set_brush_size(22.0);
        stroke_line(
            &mut engine,
            [wf - 180.0, 30.0],
            [wf - 20.0, 170.0],
            16,
            0.88,
            1.15,
            &mut t,
        );
        engine.step_simulation_headless(10, 1.0 / 60.0);

        assert!(
            engine.merge_layer_down(1),
            "{tag}: merge_layer_down(1) must succeed"
        );
        assert_eq!(engine.layer_count(), 1);
        assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);

        let before_save_rgba = engine
            .render_to_rgba8_display_p3(out_w, out_h)
            .expect("render merged non-square sheet");
        assert_eq!(before_save_rgba.len(), (out_w * out_h * 4) as usize);
        assert_no_corrupted_pixels(&before_save_rgba, &format!("{tag}_merged"));

        // Verify every corner visibly received paint/graphite (exercises grid_w != grid_h indexing!).
        let corner_rois = [
            ("top_left", 16, 16, 180, 140),
            ("top_right", expected_w - 180, 16, expected_w - 16, 140),
            ("bottom_left", 16, expected_h - 140, 180, expected_h - 16),
            (
                "bottom_right",
                expected_w - 180,
                expected_h - 140,
                expected_w - 16,
                expected_h - 16,
            ),
        ];
        for (cname, x0, y0, x1, y1) in corner_rois {
            let luma = sample_roi_mean_luma(
                &before_save_rgba,
                out_w,
                out_h,
                expected_w,
                expected_h,
                x0,
                y0,
                x1,
                y1,
            );
            assert!(
                luma < bare_luma - 12.0,
                "{tag} corner {cname} ({luma:.1}) must be visibly painted vs bare paper ({bare_luma:.1})"
            );
        }

        // Save .avpp -> load into fresh engine and verify exact dimensions + MAE < 1.0!
        let avpp_path = tmp_dir.join(format!("{tag}.avpp"));
        engine
            .save_avpp(&avpp_path)
            .unwrap_or_else(|e| panic!("{tag}: save_avpp failed: {e}"));

        let mut reloaded =
            WatercolorEngine::new_headless(EngineConfig::default()).expect("fresh GPU engine");
        reloaded
            .load_avpp(&avpp_path)
            .unwrap_or_else(|e| panic!("{tag}: load_avpp failed: {e}"));

        let r_tel = reloaded.telemetry();
        assert_eq!(r_tel.canvas_width, expected_w, "{tag}: reloaded width");
        assert_eq!(r_tel.canvas_height, expected_h, "{tag}: reloaded height");
        assert_eq!(
            r_tel.total_tiles,
            (expected_w / 64) * (expected_h / 64),
            "{tag}: reloaded total_tiles"
        );
        assert_eq!(reloaded.layer_count(), 1);

        let after_load_rgba = reloaded
            .render_to_rgba8_display_p3(out_w, out_h)
            .expect("render reloaded non-square sheet");
        assert_no_corrupted_pixels(&after_load_rgba, &format!("{tag}_reloaded"));

        let mae = image_mae(&before_save_rgba, &after_load_rgba);
        println!(
            "Format {tag} ({expected_w}x{expected_h}, grid={}x{}, tiles={}): merged + .avpp round-trip MAE={mae:.4}",
            expected_w / 64,
            expected_h / 64,
            r_tel.total_tiles,
        );
        assert!(
            mae < 1.0,
            "{tag}: .avpp reload diverged beyond threshold (MAE={mae:.4})"
        );
    }

    let _ = std::fs::remove_dir_all(&tmp_dir);
}

#[test]
fn locked_layer_immutability_and_paused_wet_layer_isolation() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x10C4_ED01,
    })
    .expect("initialize headless 2K WatercolorEngine");

    let mut t = 0.0f64;

    // -------------------------------------------------------------------------
    // PART 1: STRICT LOCKED-LAYER IMMUTABILITY
    // -------------------------------------------------------------------------
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(130.0);
    engine.set_brush_water(0.84);
    engine.set_brush_load(0.86);
    stroke_line(
        &mut engine,
        [420.0, 620.0],
        [1220.0, 620.0],
        24,
        0.88,
        1.25,
        &mut t,
    );
    engine.step_simulation_headless(8, 1.0 / 60.0);
    assert_eq!(engine.telemetry().wet_state, LayerWetState::WetActive);
    assert!(engine.telemetry().active_tiles > 0);

    // Lock Layer 0 while wet -> strokes, clear_canvas, wet_entire_support, AND dry_instantly must ALL be no-ops!
    engine.set_layer_locked(0, true);
    let locked_before_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render before locked attempts");
    let locked_before_tel = engine.telemetry();

    // Attempt watercolor stroke
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::PyrrolRed);
    engine.set_brush_size(180.0);
    stroke_line(
        &mut engine,
        [300.0, 1200.0],
        [1700.0, 1200.0],
        22,
        0.95,
        1.20,
        &mut t,
    );

    // Attempt graphite stroke
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(40.0);
    stroke_line(
        &mut engine,
        [300.0, 1450.0],
        [1700.0, 1450.0],
        22,
        0.95,
        0.80,
        &mut t,
    );

    // Attempt clear_canvas, wet_entire_support, and dry_instantly
    engine.clear_canvas();
    engine.wet_entire_support(0.85);
    engine.dry_instantly();

    let locked_after_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after locked attempts");
    let locked_after_tel = engine.telemetry();

    assert_eq!(
        locked_before_rgba, locked_after_rgba,
        "locked Layer 0 pixel buffer MUST remain 100% byte-identical"
    );
    assert_eq!(
        locked_after_tel.undo_steps, locked_before_tel.undo_steps,
        "blocked operations on locked layer MUST NOT push undo steps"
    );
    assert_eq!(
        locked_after_tel.active_tiles, locked_before_tel.active_tiles,
        "dry_instantly / wet_entire_support / clear_canvas MUST NOT alter active wet tiles on locked layer"
    );
    assert_eq!(
        locked_after_tel.wet_state, locked_before_tel.wet_state,
        "locked layer wet_state MUST remain unchanged"
    );

    // Unlock Layer 0 and verify normal mutations resume cleanly.
    engine.set_layer_locked(0, false);

    // -------------------------------------------------------------------------
    // PART 2: ADR-0003 PAUSED WET LAYER ISOLATION (SINGLE ACTIVE SIMULATION)
    // -------------------------------------------------------------------------
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(190.0);
    engine.set_brush_water(0.90);
    engine.set_brush_load(0.86);
    stroke_line(
        &mut engine,
        [480.0, 1024.0],
        [1540.0, 1024.0],
        26,
        0.90,
        1.20,
        &mut t,
    );
    engine.step_simulation_headless(10, 1.0 / 60.0);

    let layer0_wet_tiles_before = engine.telemetry().active_tiles;
    assert_eq!(
        engine.layer_info(0).unwrap().wet_state,
        LayerWetState::WetActive
    );
    assert!(
        layer0_wet_tiles_before > 0,
        "Layer 0 must have active wet Ultramarine tiles"
    );

    // Add Layer 1 ("Capa 2") -> Layer 0 MUST immediately transition to WetPaused!
    let l1_idx = engine.add_layer("Capa 2");
    assert_eq!(l1_idx, 1);
    assert_eq!(
        engine.layer_info(0).unwrap().wet_state,
        LayerWetState::WetPaused,
        "ADR-0003: Layer 0 must transition to WetPaused when Layer 1 becomes active"
    );

    // Paint on Layer 1, step 60 times, and dry_instantly() on Layer 1.
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(140.0);
    engine.set_brush_water(0.80);
    engine.set_brush_load(0.82);
    stroke_line(
        &mut engine,
        [960.0, 360.0],
        [960.0, 1680.0],
        26,
        0.86,
        1.20,
        &mut t,
    );
    engine.step_simulation_headless(60, 1.0 / 60.0);
    engine.dry_instantly();

    assert_eq!(
        engine.layer_info(1).unwrap().wet_state,
        LayerWetState::Dry,
        "Layer 1 must be Dry after dry_instantly()"
    );
    assert_eq!(engine.telemetry().active_tiles, 0);
    assert_eq!(
        engine.layer_info(0).unwrap().wet_state,
        LayerWetState::WetPaused,
        "ADR-0003: Layer 0 must remain WetPaused while Layer 1 steps and dries"
    );

    // Switch back to Layer 0 -> MUST STILL be WetActive with active_tiles > 0!
    assert!(engine.select_layer(0));
    let restored_tel = engine.telemetry();
    println!(
        "ADR-0003 wet isolation: layer0_tiles_before={layer0_wet_tiles_before}, restored_active_tiles={}, restored_wet_state={:?}",
        restored_tel.active_tiles, restored_tel.wet_state
    );
    assert_eq!(
        engine.layer_info(0).unwrap().wet_state,
        LayerWetState::WetActive,
        "Layer 0 must resume WetActive upon re-selection"
    );
    assert_eq!(restored_tel.wet_state, LayerWetState::WetActive);
    assert!(
        restored_tel.active_tiles > 0,
        "Layer 0 active wet tiles must be fully preserved across Layer 1 simulation + dry_instantly"
    );
    assert_eq!(
        restored_tel.active_tiles, layer0_wet_tiles_before,
        "paused Layer 0 must not advance or retire any wet tiles while inactive"
    );
}

#[test]
fn multi_frame_streaming_stroke_undo_redo_roundtrip() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 1.0,
        paper_seed: 0x57EE_A008,
    })
    .expect("initialize headless 2K WatercolorEngine");

    let before_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render bare paper before streaming stroke");
    assert_no_corrupted_pixels(&before_rgba, "streaming_before");
    assert!(!engine.can_undo());
    assert!(!engine.can_redo());

    let before_roi_luma =
        sample_roi_mean_luma(&before_rgba, 512, 512, 2048, 2048, 560, 960, 1480, 1088);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::PyrrolRed);
    engine.set_brush_size(120.0);
    engine.set_brush_water(0.70);
    engine.set_brush_load(0.92);

    // Stream a real interactive stroke across 8 separate frames:
    // Down -> tick_and_render, 6x Move -> tick_and_render, Up -> tick_and_render.
    let total_frames = 8usize;
    let mut time_sec = 0.0f64;
    for i in 0..total_frames {
        let t = i as f32 / (total_frames - 1) as f32;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == total_frames - 1 {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        time_sec += 1.0 / 60.0;
        let sample = StrokeSample {
            x: 520.0 + 1000.0 * t,
            y: 1024.0 + 48.0 * (t * core::f32::consts::PI).sin(),
            pressure: 0.90,
            altitude: 1.25,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        };
        engine.push_stroke_samples(&[sample]);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("streaming stroke tick_and_render");
    }

    assert_eq!(
        engine.telemetry().undo_steps,
        1,
        "8-frame streaming stroke must produce exactly 1 coalesced undo step"
    );
    assert!(engine.can_undo());

    let after_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after streaming stroke");
    assert_no_corrupted_pixels(&after_rgba, "streaming_after");
    let after_roi_luma =
        sample_roi_mean_luma(&after_rgba, 512, 512, 2048, 2048, 560, 960, 1480, 1088);
    assert!(
        after_roi_luma < before_roi_luma - 35.0,
        "streaming Pyrrol Red stroke must visibly darken canvas ({before_roi_luma:.1} -> {after_roi_luma:.1})"
    );

    // Undo -> canvas must revert cleanly to pre-stroke paper!
    assert!(engine.undo(), "undo must succeed");
    assert_eq!(engine.telemetry().active_tiles, 0);
    assert_eq!(engine.telemetry().wet_state, LayerWetState::Dry);
    assert!(engine.can_redo());

    let undone_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after undo");
    assert_no_corrupted_pixels(&undone_rgba, "streaming_undone");
    let undo_mae = image_mae(&before_rgba, &undone_rgba);
    let undone_roi_luma =
        sample_roi_mean_luma(&undone_rgba, 512, 512, 2048, 2048, 560, 960, 1480, 1088);

    // Redo -> stroke must return cleanly!
    assert!(engine.redo(), "redo must succeed");
    assert!(engine.telemetry().active_tiles > 0);
    let redone_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after redo");
    assert_no_corrupted_pixels(&redone_rgba, "streaming_redone");
    let redo_mae = image_mae(&after_rgba, &redone_rgba);
    let redone_roi_luma =
        sample_roi_mean_luma(&redone_rgba, 512, 512, 2048, 2048, 560, 960, 1480, 1088);

    println!(
        "8-frame streaming undo/redo: luma before={before_roi_luma:.1}, after={after_roi_luma:.1}, undone={undone_roi_luma:.1}, redone={redone_roi_luma:.1}; undo_mae={undo_mae:.4}, redo_mae={redo_mae:.4}"
    );
    assert!(
        undo_mae < 0.25,
        "undo must cleanly restore pre-stroke bare paper (MAE={undo_mae:.4})"
    );
    assert!(
        redo_mae < 1.5 && (redone_roi_luma - after_roi_luma).abs() < 3.0,
        "redo must cleanly restore streaming stroke (MAE={redo_mae:.4}, luma={redone_roi_luma:.1} vs {after_roi_luma:.1})"
    );
}
