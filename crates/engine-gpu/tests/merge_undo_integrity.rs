//! Regression tests for `BL-007`: lossless, symmetric undo/redo and time-lapse replay across
//! `WatercolorEngine::merge_layer_down`.
//!
//! `merge_layer_down` mutates the surviving bottom layer in place (consolidating wet/settled banks
//! into `DryRt` and merging the top layer's dry paint and graphite onto tiles that the bottom
//! layer may not have previously allocated). Both `undo()` and `redo()` must restore every channel
//! bit-for-bit and explicitly free channels that did not exist in the target state, without leaving
//! ghost paint/graphite or stale wet/settled pigment banks.

use std::path::Path;

use engine_core::{CanvasSizePreset, PigmentId, ToolKind};
use engine_gpu::{timelapse_frame_name, EngineConfig, WatercolorEngine};
use engine_media::PixelPhysicalReadback;
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

const MAX_TIMELAPSE_SIDE: u32 = 320;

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

fn assert_probe_bit_exact(
    actual: &PixelPhysicalReadback,
    expected: &PixelPhysicalReadback,
    context: &str,
) {
    assert_eq!(
        actual.has_dry_rt, expected.has_dry_rt,
        "{context}: has_dry_rt mismatch"
    );
    // `FluidFull` snapshots water in `f16` and rebuilds `fluid_water_f32` via
    // `unpack_fluid_full_tile_to_water_f32`, so compare `free_water`/`cap_water` bit-exact at
    // `f16` snapshot precision while keeping every other channel bit-exact at full `f32` bits.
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
            "{context}: dry_r[{ch}] mismatch ({} vs {})",
            actual.dry_r[ch],
            expected.dry_r[ch]
        );
        assert_eq!(
            actual.dry_t[ch].to_bits(),
            expected.dry_t[ch].to_bits(),
            "{context}: dry_t[{ch}] mismatch ({} vs {})",
            actual.dry_t[ch],
            expected.dry_t[ch]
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
        "{context}: graphite_burnish mismatch ({} vs {})",
        actual.graphite_burnish,
        expected.graphite_burnish
    );
    assert_eq!(
        actual.mask_coverage.to_bits(),
        expected.mask_coverage.to_bits(),
        "{context}: mask_coverage mismatch ({} vs {})",
        actual.mask_coverage,
        expected.mask_coverage
    );
}

fn probe_points(engine: &mut WatercolorEngine, pts: &[(u32, u32)]) -> Vec<PixelPhysicalReadback> {
    pts.iter()
        .map(|&(x, y)| engine.probe_active_layer_pixel(x, y))
        .collect()
}

fn decode_png(path: &Path) -> (u32, u32, Vec<u8>) {
    let decoder = png::Decoder::new(std::io::BufReader::new(
        std::fs::File::open(path).expect("open time-lapse frame"),
    ));
    let mut reader = decoder.read_info().expect("read png info");
    let mut buf = vec![0u8; reader.output_buffer_size().expect("png output size")];
    let info = reader.next_frame(&mut buf).expect("decode png frame");
    buf.truncate(info.buffer_size());
    (info.width, info.height, buf)
}

fn max_channel_diff(a: &[u8], b: &[u8]) -> u8 {
    assert_eq!(a.len(), b.len());
    a.iter()
        .zip(b)
        .map(|(x, y)| x.abs_diff(*y))
        .max()
        .unwrap_or(0)
}

fn assert_rgba_bit_exact(actual: &[u8], expected: &[u8], context: &str) {
    assert_eq!(
        actual.len(),
        expected.len(),
        "{context}: byte length mismatch"
    );
    if actual != expected {
        let diff_bytes = actual.iter().zip(expected).filter(|(a, b)| a != b).count();
        let max_diff = max_channel_diff(actual, expected);
        panic!(
            "{context}: RGBA buffer mismatch ({diff_bytes} differing bytes, max channel diff {max_diff})"
        );
    }
}

#[test]
fn merge_layer_down_undo_redo_preserves_disjoint_tiles_settled_banks_graphite_and_mask() {
    let mut engine = headless_engine(0xB100_7001);
    let mut t = 0.0f64;

    // Six widely separated probe regions (each several 64px tiles apart):
    //   0: Bottom wet/settled watercolor (no DryRt before merge)
    //   1: Bottom graphite
    //   2: Bottom masking fluid (preserved on merge per ADR-0009)
    //   3: Top disjoint watercolor
    //   4: Top disjoint graphite
    //   5: Top disjoint masking fluid (discarded on merge per ADR-0009, restored on undo)
    let probes = [
        (420, 320),
        (420, 900),
        (420, 1450),
        (1475, 320),
        (1475, 900),
        (1475, 1450),
    ];

    // --- Layer 0 (bottom): wet+settled wash WITHOUT DryRt, plus graphite and masking fluid ---
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(120.0);
    engine.set_brush_water(0.75);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [320.0, 320.0],
        [520.0, 320.0],
        16,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(8, 1.0 / 60.0);

    // Paint graphite and masking fluid on disjoint tiles of Layer 0 without drying the wash.
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(56.0);
    stroke_line(
        &mut engine,
        [320.0, 900.0],
        [520.0, 900.0],
        16,
        0.90,
        &mut t,
    );

    engine.set_tool(ToolKind::MaskingFluid);
    engine.set_brush_size(72.0);
    stroke_line(
        &mut engine,
        [320.0, 1450.0],
        [520.0, 1450.0],
        16,
        0.95,
        &mut t,
    );
    engine.flush_pending_undo();

    // Verify Layer 0 preconditions before adding Layer 1.
    let pre_l0_wash = engine.probe_active_layer_pixel(probes[0].0, probes[0].1);
    let pre_l0_settled_sum: f32 = pre_l0_wash.settled_conc.iter().sum();
    let pre_l0_wet_sum: f32 = pre_l0_wash.wet_conc.iter().sum();
    assert!(
        !pre_l0_wash.has_dry_rt,
        "precondition: bottom wash must have SettledBank/WetBank without DryRt before merge"
    );
    assert!(
        pre_l0_settled_sum > 1e-4 && pre_l0_wet_sum > 1e-4,
        "precondition: bottom wash must contain settled ({pre_l0_settled_sum}) and wet ({pre_l0_wet_sum}) pigment"
    );
    assert!(
        engine
            .probe_active_layer_pixel(probes[1].0, probes[1].1)
            .graphite_density
            > 0.05,
        "precondition: bottom layer must have graphite"
    );
    assert!(
        engine
            .probe_active_layer_pixel(probes[2].0, probes[2].1)
            .mask_coverage
            > 0.5,
        "precondition: bottom layer must have masking fluid"
    );

    // --- Layer 1 (top): disjoint watercolor, disjoint graphite, disjoint masking fluid ---
    let top_idx = engine.add_layer("Veladura");
    assert_eq!(top_idx, 1);
    engine.set_layer_opacity(top_idx, 0.65);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::AlizarinCrimson);
    engine.set_brush_size(120.0);
    engine.set_brush_water(0.70);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [1350.0, 320.0],
        [1600.0, 320.0],
        16,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();

    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(56.0);
    stroke_line(
        &mut engine,
        [1350.0, 900.0],
        [1600.0, 900.0],
        16,
        0.90,
        &mut t,
    );

    engine.set_tool(ToolKind::MaskingFluid);
    engine.set_brush_size(72.0);
    stroke_line(
        &mut engine,
        [1350.0, 1450.0],
        [1600.0, 1450.0],
        16,
        0.95,
        &mut t,
    );
    engine.flush_pending_undo();

    // Capture full pre-merge ground truth on both layers.
    let pre_merge_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render pre-merge");

    assert!(engine.select_layer(0));
    let pre_l0_probes = probe_points(&mut engine, &probes);
    let pre_l0_graphite_tiles = engine.active_layer_graphite_tiles();
    let pre_l0_mask_tiles = engine.active_layer_mask_tiles();
    let pre_l0_wet_mask = engine.active_layer_wet_banks_mask();
    let pre_l0_active_tiles = engine.telemetry().active_tiles;
    let pre_l0_info = engine.layer_info(0).expect("layer 0 info");
    assert!(!pre_l0_probes[3].has_dry_rt);
    assert_eq!(pre_l0_probes[4].graphite_density, 0.0);
    assert_eq!(pre_l0_probes[5].mask_coverage, 0.0);
    assert!(pre_l0_graphite_tiles > 0);
    assert!(pre_l0_mask_tiles > 0);
    assert!(pre_l0_active_tiles > 0);
    assert_ne!(pre_l0_wet_mask, 0);

    assert!(engine.select_layer(1));
    let pre_l1_probes = probe_points(&mut engine, &probes);
    let pre_l1_graphite_tiles = engine.active_layer_graphite_tiles();
    let pre_l1_mask_tiles = engine.active_layer_mask_tiles();
    let pre_l1_info = engine.layer_info(1).expect("layer 1 info");
    assert!(pre_l1_graphite_tiles > 0);
    assert!(pre_l1_mask_tiles > 0);
    assert!(pre_l1_probes[5].mask_coverage > 0.5);

    // --- Merge Layer 1 down into Layer 0 ---
    assert!(engine.merge_layer_down(1), "merge_layer_down must succeed");
    assert_eq!(engine.layer_count(), 1);
    assert_eq!(engine.active_layer_index(), 0);

    let post_merge_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-merge");
    let post_merge_probes = probe_points(&mut engine, &probes);
    let post_merge_graphite_tiles = engine.active_layer_graphite_tiles();
    let post_merge_mask_tiles = engine.active_layer_mask_tiles();
    let post_merge_wet_mask = engine.active_layer_wet_banks_mask();
    let post_merge_active_tiles = engine.telemetry().active_tiles;
    let post_merge_info = engine.layer_info(0).expect("merged layer info");

    // Sanity checks on merged state: consolidated wash, merged disjoint paint & graphite, preserved
    // bottom mask, discarded top mask (ADR-0009), and zero active wet banks/tiles.
    assert!(
        post_merge_probes[0].has_dry_rt,
        "bottom wash must be consolidated into DryRt on merge"
    );
    assert_eq!(post_merge_probes[0].settled_conc.iter().sum::<f32>(), 0.0);
    assert_eq!(post_merge_probes[0].wet_conc.iter().sum::<f32>(), 0.0);
    assert!(
        post_merge_probes[3].has_dry_rt,
        "top disjoint watercolor must be merged onto bottom layer"
    );
    assert!(
        post_merge_probes[4].graphite_density > 0.05,
        "top disjoint graphite must be merged onto bottom layer"
    );
    assert!(post_merge_graphite_tiles > pre_l0_graphite_tiles);
    assert!(post_merge_probes[2].mask_coverage > 0.5);
    assert_eq!(post_merge_probes[5].mask_coverage, 0.0);
    assert_eq!(post_merge_mask_tiles, pre_l0_mask_tiles);
    assert_eq!(post_merge_active_tiles, 0);
    assert_eq!(post_merge_wet_mask, 0);

    // --- Undo merge_layer_down: must match pre-merge state BIT-EXACT ---
    assert!(engine.undo(), "undo after merge_layer_down must succeed");
    assert_eq!(engine.layer_count(), 2);
    assert_eq!(engine.active_layer_index(), 1);

    let post_undo_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-undo");
    assert_rgba_bit_exact(
        &post_undo_rgba,
        &pre_merge_rgba,
        "post-undo composite vs pre-merge composite",
    );

    // Verify restored Layer 1 (active after undo).
    let post_undo_l1_probes = probe_points(&mut engine, &probes);
    for (i, (actual, expected)) in post_undo_l1_probes
        .iter()
        .zip(pre_l1_probes.iter())
        .enumerate()
    {
        assert_probe_bit_exact(actual, expected, &format!("post-undo layer 1 probe[{i}]"));
    }
    assert_eq!(engine.active_layer_graphite_tiles(), pre_l1_graphite_tiles);
    assert_eq!(engine.active_layer_mask_tiles(), pre_l1_mask_tiles);
    assert_eq!(engine.layer_info(1), Some(pre_l1_info));

    // Verify restored Layer 0 (surviving bottom layer): zero ghost paint/graphite, newly baked
    // DryRt freed, wet+settled banks and mask restored bit-exact.
    assert!(engine.select_layer(0));
    let post_undo_l0_probes = probe_points(&mut engine, &probes);
    for (i, (actual, expected)) in post_undo_l0_probes
        .iter()
        .zip(pre_l0_probes.iter())
        .enumerate()
    {
        assert_probe_bit_exact(actual, expected, &format!("post-undo layer 0 probe[{i}]"));
    }
    assert_eq!(
        engine.active_layer_graphite_tiles(),
        pre_l0_graphite_tiles,
        "undo must free ghost graphite tiles merged from layer 1"
    );
    assert_eq!(engine.active_layer_mask_tiles(), pre_l0_mask_tiles);
    assert_eq!(engine.active_layer_wet_banks_mask(), pre_l0_wet_mask);
    assert_eq!(engine.telemetry().active_tiles, pre_l0_active_tiles);
    assert_eq!(engine.layer_info(0), Some(pre_l0_info));

    // --- Redo merge_layer_down: must match post-merge state BIT-EXACT ---
    assert!(engine.redo(), "redo after undo must succeed");
    assert_eq!(engine.layer_count(), 1);
    assert_eq!(engine.active_layer_index(), 0);

    let post_redo_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-redo");
    assert_rgba_bit_exact(
        &post_redo_rgba,
        &post_merge_rgba,
        "post-redo composite vs post-merge composite",
    );

    let post_redo_probes = probe_points(&mut engine, &probes);
    for (i, (actual, expected)) in post_redo_probes
        .iter()
        .zip(post_merge_probes.iter())
        .enumerate()
    {
        assert_probe_bit_exact(actual, expected, &format!("post-redo merged probe[{i}]"));
    }
    assert_eq!(
        engine.active_layer_graphite_tiles(),
        post_merge_graphite_tiles
    );
    assert_eq!(engine.active_layer_mask_tiles(), post_merge_mask_tiles);
    assert_eq!(engine.active_layer_wet_banks_mask(), post_merge_wet_mask);
    assert_eq!(engine.telemetry().active_tiles, post_merge_active_tiles);
    assert_eq!(engine.layer_info(0), Some(post_merge_info));
}

#[test]
fn merge_layer_down_undo_redo_on_blank_bottom_layer_frees_all_merged_channels() {
    let mut engine = headless_engine(0xB100_7002);
    let mut t = 0.0f64;

    // Layer 0 stays completely blank (0 allocated tiles).
    let top_idx = engine.add_layer("Capa superior");
    assert_eq!(top_idx, 1);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::BurntSienna);
    engine.set_brush_size(110.0);
    engine.set_brush_water(0.70);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [700.0, 700.0],
        [1000.0, 700.0],
        14,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();

    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(48.0);
    stroke_line(
        &mut engine,
        [700.0, 1200.0],
        [1000.0, 1200.0],
        14,
        0.90,
        &mut t,
    );
    engine.flush_pending_undo();

    let pre_merge_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render pre-merge");

    assert!(engine.merge_layer_down(1));
    let post_merge_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-merge");
    assert!(engine.layer_info(0).expect("merged info").has_paint);
    assert!(engine.active_layer_graphite_tiles() > 0);

    // Undo: blank bottom layer must return to completely unallocated (zero ghost tiles).
    assert!(engine.undo());
    assert_eq!(engine.layer_count(), 2);
    let post_undo_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-undo");
    assert_rgba_bit_exact(
        &post_undo_rgba,
        &pre_merge_rgba,
        "blank bottom layer: post-undo composite vs pre-merge composite",
    );

    assert!(engine.select_layer(0));
    let l0_info = engine.layer_info(0).expect("layer 0 after undo");
    assert!(
        !l0_info.has_paint,
        "blank layer 0 must not retain ghost paint"
    );
    assert!(
        !l0_info.has_graphite,
        "blank layer 0 must not retain ghost graphite"
    );
    assert_eq!(engine.active_layer_graphite_tiles(), 0);
    let l0_wash = engine.probe_active_layer_pixel(850, 700);
    let l0_graphite = engine.probe_active_layer_pixel(850, 1200);
    assert!(!l0_wash.has_dry_rt);
    assert_eq!(l0_graphite.graphite_density, 0.0);

    // Redo: must match post-merge bit-exact.
    assert!(engine.redo());
    assert_eq!(engine.layer_count(), 1);
    let post_redo_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render post-redo");
    assert_rgba_bit_exact(
        &post_redo_rgba,
        &post_merge_rgba,
        "blank bottom layer: post-redo composite vs post-merge composite",
    );
}

#[test]
fn timelapse_replay_across_merge_layer_down_has_no_ghost_paint() {
    let out = std::env::temp_dir().join(format!("avpp_timelapse_merge_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&out);

    let mut engine = headless_engine(0xB100_7003);
    let (cw, ch) = CanvasSizePreset::Canvas2K.dimensions();
    let scale = MAX_TIMELAPSE_SIDE as f32 / cw.max(ch) as f32;
    let (fw, fh) = (
        ((cw as f32 * scale).round() as u32) & !1,
        ((ch as f32 * scale).round() as u32) & !1,
    );
    let mut t = 0.0f64;

    let mut seen: Vec<(usize, Vec<u8>, &'static str)> = Vec::new();
    let mut record = |e: &mut WatercolorEngine, tag: &'static str| {
        e.flush_pending_undo();
        let rgba = e.render_to_rgba8_srgb(fw, fh).expect("render timelapse");
        seen.push((e.undo_step_count(), rgba, tag));
    };

    // Frame 0: blank cotton paper.
    record(&mut engine, "blank");

    // Layer 0 wash (top band).
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(140.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [300.0, 450.0],
        [1700.0, 450.0],
        20,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();
    record(&mut engine, "layer0_wash");

    // Add Layer 1 with semi-transparent opacity (still empty).
    let glaze = engine.add_layer("Veladura");
    engine.set_layer_opacity(glaze, 0.55);
    record(&mut engine, "layer1_empty");

    // Paint disjoint watercolor band on Layer 1 (bottom band).
    engine.set_pigment(PigmentId::AlizarinCrimson);
    stroke_line(
        &mut engine,
        [300.0, 1500.0],
        [1700.0, 1500.0],
        20,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();
    record(&mut engine, "layer1_wash");

    // Paint disjoint graphite band on Layer 1 (middle band).
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(64.0);
    stroke_line(
        &mut engine,
        [300.0, 1024.0],
        [1700.0, 1024.0],
        20,
        0.90,
        &mut t,
    );
    record(&mut engine, "layer1_graphite");

    // Merge Layer 1 down into Layer 0.
    assert!(engine.merge_layer_down(glaze));
    record(&mut engine, "after_merge");

    let steps = engine.undo_step_count();
    let report = engine
        .export_timelapse_frames(&out, MAX_TIMELAPSE_SIDE, |_, _| true)
        .expect("export timelapse across merge_layer_down");
    assert_eq!(report.frame_count as usize, steps + 1);
    assert_eq!((report.width, report.height), (fw, fh));

    for (undo_len, expected, tag) in &seen {
        let (w, h, frame) = decode_png(&out.join(timelapse_frame_name(*undo_len as u32)));
        assert_eq!((w, h), (fw, fh));
        let diff = max_channel_diff(&frame, expected);
        assert!(
            diff <= 2,
            "timelapse frame {undo_len} ({tag}) diverges from artist view (max channel diff {diff})"
        );
    }

    let _ = std::fs::remove_dir_all(&out);
}
