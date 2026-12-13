//! Regression tests for `BL-010`:
//! - Case A: multi-frame `StrokePhase::Cancel` (wet watercolor, dry graphite, masking fluid, plus
//!   same-batch `Down -> Move -> Cancel`) must discard `pending_dabs`, revert any GPU tiles already
//!   mutated during intermediate `tick_and_render` frames (including freeing newly allocated
//!   channels), and leave `undo_history` (both undo and redo stacks) untouched.
//! - Case B: wet stroke with multi-frame `tick_and_render` simulation while `active_tiles > 64`
//!   must capture and revert ALL active wet tiles on `undo()`, not silently skip capture above the
//!   former 64-tile cutoff.

use engine_core::{CanvasSizePreset, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_media::PixelPhysicalReadback;
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

fn headless_engine(seed: u64) -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 512,
        surface_height: 512,
        scale_factor: 1.0,
        paper_seed: seed,
    })
    .expect("headless GPU init")
}

fn sample(x: f32, y: f32, pressure: f32, t: &mut f64, phase: StrokePhase) -> StrokeSample {
    *t += 0.008;
    StrokeSample {
        x,
        y,
        pressure,
        altitude: 1.2,
        azimuth: 0.0,
        barrel_rotation: 0.0,
        time_sec: *t,
        phase,
        pointer_kind: PointerKind::Pen,
        buttons_mask: 1,
    }
}

fn stroke_line(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    steps: usize,
    pressure: f32,
    t: &mut f64,
) {
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let az = dy.atan2(dx);
    let samples: Vec<StrokeSample> = (0..=steps)
        .map(|i| {
            *t += 0.008;
            let u = i as f32 / steps.max(1) as f32;
            StrokeSample {
                x: p0[0] + dx * u,
                y: p0[1] + dy * u,
                pressure,
                altitude: 1.2,
                azimuth: az,
                barrel_rotation: 0.0,
                time_sec: *t,
                phase: match i {
                    0 => StrokePhase::Down,
                    i if i == steps => StrokePhase::Up,
                    _ => StrokePhase::Move,
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            }
        })
        .collect();
    engine.push_stroke_samples(&samples);
}

fn assert_rgba_bit_exact(actual: &[u8], expected: &[u8], context: &str) {
    assert_eq!(actual.len(), expected.len(), "{context}: length mismatch");
    if actual != expected {
        let diff_bytes = actual.iter().zip(expected).filter(|(a, b)| a != b).count();
        let max_diff = actual
            .iter()
            .zip(expected)
            .map(|(a, b)| a.abs_diff(*b))
            .max()
            .unwrap_or(0);
        panic!(
            "{context}: RGBA mismatch ({diff_bytes} differing bytes, max channel diff {max_diff})"
        );
    }
}

fn assert_probe_exact(
    actual: &PixelPhysicalReadback,
    expected: &PixelPhysicalReadback,
    context: &str,
) {
    assert_eq!(
        actual.has_dry_rt, expected.has_dry_rt,
        "{context}: has_dry_rt mismatch"
    );
    assert_eq!(
        half::f16::from_f32(actual.free_water).to_bits(),
        half::f16::from_f32(expected.free_water).to_bits(),
        "{context}: free_water f16 mismatch ({} vs {})",
        actual.free_water,
        expected.free_water
    );
    assert_eq!(
        half::f16::from_f32(actual.cap_water).to_bits(),
        half::f16::from_f32(expected.cap_water).to_bits(),
        "{context}: cap_water f16 mismatch ({} vs {})",
        actual.cap_water,
        expected.cap_water
    );
    for slot in 0..actual.wet_conc.len() {
        assert_eq!(
            actual.wet_conc[slot].to_bits(),
            expected.wet_conc[slot].to_bits(),
            "{context}: wet_conc[{slot}] mismatch ({} vs {})",
            actual.wet_conc[slot],
            expected.wet_conc[slot]
        );
        assert_eq!(
            actual.settled_conc[slot].to_bits(),
            expected.settled_conc[slot].to_bits(),
            "{context}: settled_conc[{slot}] mismatch ({} vs {})",
            actual.settled_conc[slot],
            expected.settled_conc[slot]
        );
    }
    for ch in 0..actual.dry_r.len() {
        assert_eq!(
            actual.dry_r[ch].to_bits(),
            expected.dry_r[ch].to_bits(),
            "{context}: dry_r[{ch}] mismatch"
        );
        assert_eq!(
            actual.dry_t[ch].to_bits(),
            expected.dry_t[ch].to_bits(),
            "{context}: dry_t[{ch}] mismatch"
        );
    }
    assert_eq!(
        actual.graphite_density.to_bits(),
        expected.graphite_density.to_bits(),
        "{context}: graphite_density mismatch ({} vs {})",
        actual.graphite_density,
        expected.graphite_density
    );
    assert_eq!(
        actual.graphite_burnish.to_bits(),
        expected.graphite_burnish.to_bits(),
        "{context}: graphite_burnish mismatch"
    );
    assert_eq!(
        actual.mask_coverage.to_bits(),
        expected.mask_coverage.to_bits(),
        "{context}: mask_coverage mismatch ({} vs {})",
        actual.mask_coverage,
        expected.mask_coverage
    );
}

#[test]
fn multi_frame_stroke_cancel_reverts_gpu_tiles_discards_pending_dabs_and_preserves_history() {
    let mut engine = headless_engine(0xB101_0001);
    let mut t = 0.0f64;

    // Step 1: Commit a baseline dry graphite stroke at (350, 350) so undo history is non-empty,
    // plus a second undone stroke so the redo stack is also non-empty before Cancel.
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(56.0);
    stroke_line(
        &mut engine,
        [300.0, 350.0],
        [500.0, 350.0],
        12,
        0.90,
        &mut t,
    );
    engine.flush_pending_undo();
    let baseline_after_s1_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after stroke 1");

    stroke_line(
        &mut engine,
        [300.0, 520.0],
        [500.0, 520.0],
        12,
        0.90,
        &mut t,
    );
    engine.flush_pending_undo();
    assert!(engine.undo(), "undo stroke 1b to populate redo stack");
    assert_eq!(engine.undo_step_count(), 1);
    assert_eq!(engine.redo_step_count(), 1);

    let pre_cancel_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render pre-cancel");
    assert_rgba_bit_exact(
        &pre_cancel_rgba,
        &baseline_after_s1_rgba,
        "pre-cancel baseline",
    );
    let probe_pts = [
        (400, 350),
        (1100, 900),
        (1350, 900),
        (1100, 1400),
        (1100, 1650),
    ];
    let pre_probes: Vec<_> = probe_pts
        .iter()
        .map(|&(x, y)| engine.probe_active_layer_pixel(x, y))
        .collect();
    let pre_graphite_tiles = engine.active_layer_graphite_tiles();
    let pre_mask_tiles = engine.active_layer_mask_tiles();
    assert_eq!(engine.telemetry().active_tiles, 0);
    assert_eq!(engine.active_layer_wet_banks_mask(), 0);

    // --- Subcase A1: Multi-frame wet watercolor stroke cancelled with BOTH GPU-flushed dabs and
    // queued `pending_dabs` ---
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_size(120.0);
    engine.set_brush_water(0.80);
    engine.set_brush_load(0.90);

    let seg1 = [
        sample(960.0, 900.0, 0.85, &mut t, StrokePhase::Down),
        sample(1030.0, 900.0, 0.85, &mut t, StrokePhase::Move),
        sample(1100.0, 900.0, 0.85, &mut t, StrokePhase::Move),
        sample(1170.0, 900.0, 0.85, &mut t, StrokePhase::Move),
    ];
    engine.push_stroke_samples(&seg1);
    engine.tick_and_render(1.0 / 60.0).expect("frame 1");
    engine.tick_and_render(1.0 / 60.0).expect("frame 2");
    assert!(
        engine.telemetry().active_tiles > 0,
        "precondition: cancelled wet stroke must have written live wet tiles to GPU"
    );

    // Queue additional Move samples into `pending_dabs` without ticking, then cancel!
    let seg2 = [
        sample(1260.0, 900.0, 0.85, &mut t, StrokePhase::Move),
        sample(1350.0, 900.0, 0.85, &mut t, StrokePhase::Move),
        sample(1420.0, 900.0, 0.85, &mut t, StrokePhase::Move),
    ];
    engine.push_stroke_samples(&seg2);
    let cancel_sample = sample(1420.0, 900.0, 0.0, &mut t, StrokePhase::Cancel);
    engine.push_stroke_samples(&[cancel_sample]);

    // Tick after Cancel to prove zero leftover `pending_dabs` leak onto the canvas.
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("post-cancel tick");
    engine.flush_pending_undo();

    let post_cancel_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-cancel");
    assert_rgba_bit_exact(
        &post_cancel_rgba,
        &pre_cancel_rgba,
        "post wet-cancel composite vs pre-cancel composite",
    );
    assert_eq!(
        engine.telemetry().active_tiles,
        0,
        "cancelled wet stroke must free all newly allocated wet tiles"
    );
    assert_eq!(engine.active_layer_wet_banks_mask(), 0);
    assert_eq!(engine.active_layer_graphite_tiles(), pre_graphite_tiles);
    assert_eq!(engine.active_layer_mask_tiles(), pre_mask_tiles);
    for (i, (&(x, y), expected)) in probe_pts.iter().zip(pre_probes.iter()).enumerate() {
        let actual = engine.probe_active_layer_pixel(x, y);
        assert_probe_exact(&actual, expected, &format!("post wet-cancel probe[{i}]"));
    }
    assert_eq!(
        engine.undo_step_count(),
        1,
        "cancelled stroke must not push a phantom undo step"
    );
    assert_eq!(
        engine.redo_step_count(),
        1,
        "cancelled stroke must preserve existing redo stack"
    );

    // --- Subcase A2: Multi-frame dry graphite + masking fluid strokes cancelled mid-flight ---
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(56.0);
    engine.push_stroke_samples(&[
        sample(1000.0, 1400.0, 0.90, &mut t, StrokePhase::Down),
        sample(1100.0, 1400.0, 0.90, &mut t, StrokePhase::Move),
        sample(1200.0, 1400.0, 0.90, &mut t, StrokePhase::Move),
    ]);
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("graphite frame 1");
    assert!(engine.active_layer_graphite_tiles() > pre_graphite_tiles);
    engine.push_stroke_samples(&[
        sample(1300.0, 1400.0, 0.90, &mut t, StrokePhase::Move),
        sample(1300.0, 1400.0, 0.0, &mut t, StrokePhase::Cancel),
    ]);
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("post graphite-cancel tick");
    assert_eq!(
        engine.active_layer_graphite_tiles(),
        pre_graphite_tiles,
        "cancelled graphite stroke must free newly allocated graphite tiles"
    );

    engine.set_tool(ToolKind::MaskingFluid);
    engine.set_brush_size(64.0);
    engine.push_stroke_samples(&[
        sample(1000.0, 1650.0, 0.95, &mut t, StrokePhase::Down),
        sample(1100.0, 1650.0, 0.95, &mut t, StrokePhase::Move),
        sample(1200.0, 1650.0, 0.95, &mut t, StrokePhase::Move),
    ]);
    engine.tick_and_render(1.0 / 60.0).expect("mask frame 1");
    assert!(engine.active_layer_mask_tiles() > pre_mask_tiles);
    engine.push_stroke_samples(&[
        sample(1300.0, 1650.0, 0.95, &mut t, StrokePhase::Move),
        sample(1300.0, 1650.0, 0.0, &mut t, StrokePhase::Cancel),
    ]);
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("post mask-cancel tick");
    assert_eq!(
        engine.active_layer_mask_tiles(),
        pre_mask_tiles,
        "cancelled masking-fluid stroke must free newly allocated mask tiles"
    );

    let post_all_cancels_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post all cancels");
    assert_rgba_bit_exact(
        &post_all_cancels_rgba,
        &pre_cancel_rgba,
        "post graphite+mask cancel composite vs pre-cancel composite",
    );
    assert_eq!(engine.undo_step_count(), 1);
    assert_eq!(engine.redo_step_count(), 1);

    // Undo must revert Stroke 1 (the graphite stroke at (400, 350)), NOT any cancelled stroke.
    assert!(engine.undo(), "undo must revert Stroke 1");
    assert_eq!(engine.undo_step_count(), 0);
    assert_eq!(
        engine.probe_active_layer_pixel(400, 350).graphite_density,
        0.0,
        "undo after Cancel must revert the prior committed stroke"
    );
    assert_eq!(engine.active_layer_graphite_tiles(), 0);
}

#[test]
fn wet_stroke_undo_reverts_all_active_tiles_when_more_than_64_tiles_are_wet() {
    let mut engine = headless_engine(0xB101_0002);
    let mut t = 0.0f64;

    // --- Subcase B1: Extensive pigmented wet wash covering > 64 active tiles (no pre-wetting) ---
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(220.0);
    engine.set_brush_water(0.88);
    engine.set_brush_load(0.90);
    for &y in &[1150.0f32, 1400.0, 1650.0] {
        stroke_line(&mut engine, [260.0, y], [1780.0, y], 24, 0.90, &mut t);
    }
    engine.step_simulation_headless(4, 1.0 / 60.0);
    engine.flush_pending_undo();

    let pre_active_tiles = engine.telemetry().active_tiles;
    assert!(
        pre_active_tiles > 64,
        "precondition: pigmented active_tiles ({pre_active_tiles}) must exceed the old 64-tile cutoff"
    );

    let pre_s2_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render pre-stroke-2");
    let pre_distant_wash_a = engine.probe_active_layer_pixel(1550, 1650);
    let pre_distant_wash_b = engine.probe_active_layer_pixel(1024, 1400);
    let pre_corner = engine.probe_active_layer_pixel(350, 350);
    assert!(
        pre_distant_wash_a.wet_conc.iter().sum::<f32>() > 1e-3,
        "precondition: distant wet wash A must contain live wet pigment"
    );
    assert!(
        pre_distant_wash_b.wet_conc.iter().sum::<f32>() > 1e-3,
        "precondition: distant wet wash B must contain live wet pigment"
    );

    // Paint a multi-frame stroke in the top-left corner while all > 64 active wet tiles simulate.
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_size(110.0);
    engine.push_stroke_samples(&[sample(260.0, 350.0, 0.85, &mut t, StrokePhase::Down)]);
    for i in 1..=18 {
        let x = 260.0 + (200.0 * i as f32 / 18.0);
        engine.push_stroke_samples(&[sample(x, 350.0, 0.85, &mut t, StrokePhase::Move)]);
        engine.tick_and_render(1.0 / 60.0).expect("stroke 2 frame");
    }
    engine.push_stroke_samples(&[sample(460.0, 350.0, 0.0, &mut t, StrokePhase::Up)]);
    engine.flush_pending_undo();

    let post_s2_distant = engine.probe_active_layer_pixel(1550, 1650);
    let pre_settled_sum: f32 = pre_distant_wash_a.settled_conc.iter().sum();
    let post_settled_sum: f32 = post_s2_distant.settled_conc.iter().sum();
    assert!(
        (post_settled_sum - pre_settled_sum).abs() > 1e-4
            || half::f16::from_f32(post_s2_distant.free_water).to_bits()
                != half::f16::from_f32(pre_distant_wash_a.free_water).to_bits(),
        "precondition: distant wet wash must evolve during multi-frame Stroke 2"
    );

    // Undo Stroke 2: BOTH the stroke corner AND ALL > 64 distant pigmented wet tiles + full
    // composite render must revert bit-exact!
    assert!(engine.undo(), "undo Stroke 2 must succeed");

    assert_probe_exact(
        &engine.probe_active_layer_pixel(1550, 1650),
        &pre_distant_wash_a,
        "post-undo distant wet wash A (>64 pigmented active tiles)",
    );
    assert_probe_exact(
        &engine.probe_active_layer_pixel(1024, 1400),
        &pre_distant_wash_b,
        "post-undo distant wet wash B (>64 pigmented active tiles)",
    );
    assert_probe_exact(
        &engine.probe_active_layer_pixel(350, 350),
        &pre_corner,
        "post-undo Stroke 2 corner",
    );
    let post_undo_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-undo");
    assert_rgba_bit_exact(
        &post_undo_rgba,
        &pre_s2_rgba,
        "post-undo composite vs pre-Stroke-2 composite (>64 pigmented active tiles)",
    );

    // --- Subcase B2: Full pre-wetted sheet (1024 active tiles >> 64) + distant pigmented wash ---
    engine.wet_entire_support(0.65);
    assert_eq!(engine.telemetry().active_tiles, 1024);
    let pre_b2_distant = engine.probe_active_layer_pixel(1550, 1650);
    let pre_b2_corner = engine.probe_active_layer_pixel(350, 350);

    engine.set_pigment(PigmentId::BurntSienna);
    engine.push_stroke_samples(&[sample(260.0, 350.0, 0.85, &mut t, StrokePhase::Down)]);
    for i in 1..=12 {
        let x = 260.0 + (200.0 * i as f32 / 12.0);
        engine.push_stroke_samples(&[sample(x, 350.0, 0.85, &mut t, StrokePhase::Move)]);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("pre-wetted stroke frame");
    }
    engine.push_stroke_samples(&[sample(460.0, 350.0, 0.0, &mut t, StrokePhase::Up)]);
    engine.flush_pending_undo();

    assert!(engine.undo(), "undo pre-wetted stroke must succeed");
    assert_probe_exact(
        &engine.probe_active_layer_pixel(1550, 1650),
        &pre_b2_distant,
        "post-undo distant pigmented wash on 1024-tile pre-wetted sheet",
    );
    assert_probe_exact(
        &engine.probe_active_layer_pixel(350, 350),
        &pre_b2_corner,
        "post-undo stroke corner on 1024-tile pre-wetted sheet",
    );

    // --- Subcase B3: Dry wash (SettledBank) rewetted via `wet_entire_support` -> Stroke -> undo ---
    engine.dry_instantly();
    assert_eq!(engine.telemetry().active_tiles, 0);
    engine.wet_entire_support(0.65);
    assert_eq!(engine.telemetry().active_tiles, 1024);
    let pre_b3_distant = engine.probe_active_layer_pixel(1550, 1650);
    assert!(
        pre_b3_distant.settled_conc.iter().sum::<f32>() > 1e-4,
        "precondition: dried wash must retain liftable settled pigment before rewetting stroke"
    );

    engine.set_pigment(PigmentId::IndianYellow);
    engine.push_stroke_samples(&[sample(260.0, 350.0, 0.85, &mut t, StrokePhase::Down)]);
    for i in 1..=12 {
        let x = 260.0 + (200.0 * i as f32 / 12.0);
        engine.push_stroke_samples(&[sample(x, 350.0, 0.85, &mut t, StrokePhase::Move)]);
        engine
            .tick_and_render(1.0 / 60.0)
            .expect("rewetted settled stroke frame");
    }
    engine.push_stroke_samples(&[sample(460.0, 350.0, 0.0, &mut t, StrokePhase::Up)]);
    engine.flush_pending_undo();

    assert!(
        engine.undo(),
        "undo after rewetted settled wash must succeed"
    );
    assert_probe_exact(
        &engine.probe_active_layer_pixel(1550, 1650),
        &pre_b3_distant,
        "post-undo rewetted settled wash on 1024-tile pre-wetted sheet",
    );
}

#[test]
fn same_batch_cancel_and_cancel_over_existing_wet_wash_restore_cleanly() {
    let mut engine = headless_engine(0xB101_0003);
    let mut t = 0.0f64;

    // 1. Same-batch Down -> Move -> Cancel before any tick_and_render: zero GPU leakage, zero undo.
    let blank_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render blank");
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_size(120.0);
    engine.set_brush_water(0.80);
    engine.set_brush_load(0.90);
    engine.push_stroke_samples(&[
        sample(600.0, 600.0, 0.85, &mut t, StrokePhase::Down),
        sample(720.0, 600.0, 0.85, &mut t, StrokePhase::Move),
        sample(840.0, 600.0, 0.85, &mut t, StrokePhase::Move),
        sample(840.0, 600.0, 0.0, &mut t, StrokePhase::Cancel),
    ]);
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("tick after same-batch cancel");
    assert_eq!(engine.telemetry().active_tiles, 0);
    assert_eq!(engine.undo_step_count(), 0);
    let after_same_batch_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after same-batch cancel");
    assert_rgba_bit_exact(
        &after_same_batch_rgba,
        &blank_rgba,
        "same-batch cancel vs blank sheet",
    );

    // 2. Establish an existing wet wash, then cancel a multi-frame overlapping stroke on top of it:
    // the pre-existing wet wash must be restored intact, while the cancelled pigment is reverted.
    engine.set_pigment(PigmentId::UltramarineBlue);
    stroke_line(
        &mut engine,
        [800.0, 1024.0],
        [1100.0, 1024.0],
        12,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(4, 1.0 / 60.0);
    engine.flush_pending_undo();
    assert_eq!(engine.undo_step_count(), 1);
    let pre_overlap_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render pre-overlap");
    let pre_overlap_probe = engine.probe_active_layer_pixel(950, 1024);
    let pre_disjoint_probe = engine.probe_active_layer_pixel(1350, 1024);
    assert!(pre_overlap_probe.wet_conc.iter().sum::<f32>() > 1e-3);
    assert_eq!(pre_disjoint_probe.wet_conc.iter().sum::<f32>(), 0.0);

    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.push_stroke_samples(&[
        sample(900.0, 1024.0, 0.90, &mut t, StrokePhase::Down),
        sample(1050.0, 1024.0, 0.90, &mut t, StrokePhase::Move),
        sample(1200.0, 1024.0, 0.90, &mut t, StrokePhase::Move),
        sample(1350.0, 1024.0, 0.90, &mut t, StrokePhase::Move),
    ]);
    engine.tick_and_render(1.0 / 60.0).expect("overlap frame 1");
    engine.tick_and_render(1.0 / 60.0).expect("overlap frame 2");
    engine.push_stroke_samples(&[
        sample(1420.0, 1024.0, 0.90, &mut t, StrokePhase::Move),
        sample(1420.0, 1024.0, 0.0, &mut t, StrokePhase::Cancel),
    ]);
    // Tick with dt = 0.0 so any leaked `pending_dabs` would be flushed to GPU without advancing
    // evaporation of the restored pre-existing wet wash.
    engine
        .tick_and_render(0.0)
        .expect("post overlap-cancel zero-dt tick");
    engine.flush_pending_undo();

    assert_eq!(engine.undo_step_count(), 1);
    let post_overlap_probe = engine.probe_active_layer_pixel(950, 1024);
    let post_disjoint_probe = engine.probe_active_layer_pixel(1350, 1024);
    assert_probe_exact(
        &post_overlap_probe,
        &pre_overlap_probe,
        "overlapping cancel must restore pre-existing wet wash",
    );
    assert_probe_exact(
        &post_disjoint_probe,
        &pre_disjoint_probe,
        "overlapping cancel must free newly wetted tiles",
    );
    let post_overlap_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-overlap");
    assert_rgba_bit_exact(
        &post_overlap_rgba,
        &pre_overlap_rgba,
        "post overlap-cancel composite vs pre-overlap composite",
    );
}
