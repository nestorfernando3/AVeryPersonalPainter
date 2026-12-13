//! Masking fluid («fluido de enmascarar») headless GPU suite (ADR-0009).
//!
//! 1. A wet wash dragged across a masked band deposits no pigment and lets no water through.
//! 2. The rubber pickup («goma de enmascarar») lifts the mask and reveals the dry paint beneath,
//!    after which a new wash deposits normally.
//! 3. The mask channel survives `.avpp` save/load (schema v2) and stays a working wall.
//! 4. Mask strokes are undoable and redoable through the per-tile CoW stroke undo.
//! 5. Exports never carry the latex film; only the live viewport shows it.
//! 6. Full consolidation (`DRYING_CONSOLIDATE_ALL`, e.g. `merge_layer_down`) preserves settled
//!    low-staining pigment beneath the mask instead of discarding it when settled slots clear.
//! 7. Masking applied over a still-wet wash conserves pigment mass across `dry_instantly`.

use engine_core::{PigmentId, ToolKind};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

const MASK_Y: f32 = 600.0;
const MASK_X0: f32 = 420.0;
const MASK_X1: f32 = 1020.0;
/// Pixel deep inside the masked band.
const INSIDE: (u32, u32) = (720, 600);
/// Pixel on the wash path but well outside the masked band.
const OUTSIDE: (u32, u32) = (720, 360);

fn engine() -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init")
}

fn stroke_line(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    steps: usize,
    t: &mut f64,
) {
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let azimuth = dy.atan2(dx);
    let samples: Vec<StrokeSample> = (0..=steps)
        .map(|i| {
            *t += 0.008;
            let f = i as f32 / steps.max(1) as f32;
            StrokeSample {
                x: p0[0] + dx * f,
                y: p0[1] + dy * f,
                pressure: 0.92,
                altitude: 1.2,
                azimuth,
                barrel_rotation: 0.0,
                time_sec: *t,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == steps {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            }
        })
        .collect();
    engine.push_stroke_samples(&samples);
}

fn paint_mask_band(e: &mut WatercolorEngine, t: &mut f64) {
    e.set_tool(ToolKind::MaskingFluid);
    e.set_brush_size(150.0);
    for dy in [-24.0f32, 0.0, 24.0] {
        stroke_line(e, [MASK_X0, MASK_Y + dy], [MASK_X1, MASK_Y + dy], 48, t);
    }
}

fn vertical_wash(e: &mut WatercolorEngine, pigment: PigmentId, t: &mut f64) {
    e.set_tool(ToolKind::WatercolorMop);
    e.set_pigment(pigment);
    e.set_brush_size(220.0);
    e.set_brush_water(0.92);
    e.set_brush_load(0.92);
    for dx in [-40.0f32, 0.0, 40.0] {
        stroke_line(e, [720.0 + dx, 260.0], [720.0 + dx, 940.0], 56, t);
    }
}

fn pigment_sum(r: &engine_media::PixelPhysicalReadback) -> f32 {
    r.wet_conc.iter().sum::<f32>() + r.settled_conc.iter().sum::<f32>()
}

fn mask_at(e: &mut WatercolorEngine, p: (u32, u32)) -> f32 {
    e.probe_active_layer_pixel(p.0, p.1).mask_coverage
}

#[test]
fn wash_over_masked_band_deposits_no_pigment_and_no_water() {
    let mut e = engine();
    let mut t = 0.0;
    paint_mask_band(&mut e, &mut t);
    assert!(e.active_layer_mask_tiles() > 0, "mask tiles allocated");
    assert!(mask_at(&mut e, INSIDE) > 0.95, "band fully sealed");

    vertical_wash(&mut e, PigmentId::UltramarineBlue, &mut t);
    for _ in 0..6 {
        e.step_simulation_headless(10, 1.0 / 60.0);
        let inside = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
        assert_eq!(inside.free_water, 0.0, "free water crossed the mask");
        assert_eq!(inside.cap_water, 0.0, "capillary water crossed the mask");
        assert_eq!(
            pigment_sum(&inside),
            0.0,
            "pigment deposited under the mask"
        );
    }

    let outside = e.probe_active_layer_pixel(OUTSIDE.0, OUTSIDE.1);
    assert!(
        outside.free_water + outside.cap_water > 0.01,
        "control pixel must be wet: {outside:?}"
    );
    assert!(
        pigment_sum(&outside) > 0.01,
        "control pixel must carry pigment"
    );
}

#[test]
fn mask_remover_lifts_reserve_and_reveals_paint_beneath() {
    let mut e = engine();
    let mut t = 0.0;

    // Underlayer: a dry yellow wash that the mask will protect.
    vertical_wash(&mut e, PigmentId::IndianYellow, &mut t);
    e.step_simulation_headless(24, 1.0 / 60.0);
    e.dry_instantly();
    let under = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert!(under.has_dry_rt, "yellow underlayer baked");

    paint_mask_band(&mut e, &mut t);
    vertical_wash(&mut e, PigmentId::UltramarineBlue, &mut t);
    e.step_simulation_headless(30, 1.0 / 60.0);
    e.dry_instantly();

    let protected = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    for b in 0..8 {
        assert!(
            (protected.dry_r[b] - under.dry_r[b]).abs() < 2e-3,
            "band {b}: masked yellow altered {} vs {}",
            protected.dry_r[b],
            under.dry_r[b]
        );
    }

    e.set_tool(ToolKind::MaskRemover);
    e.set_brush_size(220.0);
    for _ in 0..3 {
        for dy in [-30.0f32, 0.0, 30.0] {
            stroke_line(
                &mut e,
                [MASK_X0 - 40.0, MASK_Y + dy],
                [MASK_X1 + 40.0, MASK_Y + dy],
                48,
                &mut t,
            );
        }
    }
    let revealed = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert!(
        revealed.mask_coverage < 0.03,
        "mask lifted: {}",
        revealed.mask_coverage
    );
    for b in 0..8 {
        assert!(
            (revealed.dry_r[b] - under.dry_r[b]).abs() < 2e-3,
            "band {b}: removing the mask must reveal the untouched yellow"
        );
    }

    // With the reserve gone, a new wash reaches the paper again.
    vertical_wash(&mut e, PigmentId::UltramarineBlue, &mut t);
    e.step_simulation_headless(6, 1.0 / 60.0);
    let wet = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert!(
        wet.free_water + wet.cap_water > 0.01,
        "water reaches the former reserve"
    );
    assert!(
        pigment_sum(&wet) > 0.01,
        "pigment reaches the former reserve"
    );
}

#[test]
fn mask_stroke_undo_and_redo() {
    let mut e = engine();
    let mut t = 0.0;
    paint_mask_band(&mut e, &mut t);
    e.flush_pending_undo();
    let painted = mask_at(&mut e, INSIDE);
    assert!(painted > 0.95);

    // Three mask strokes, three undo steps.
    for _ in 0..3 {
        assert!(e.undo(), "mask stroke undo");
    }
    assert!(mask_at(&mut e, INSIDE) < 1e-3, "undo removes the mask");

    for _ in 0..3 {
        assert!(e.redo(), "mask stroke redo");
    }
    assert!(
        (mask_at(&mut e, INSIDE) - painted).abs() < 1e-3,
        "redo restores the mask"
    );

    // Undo also restores a lifted mask.
    e.set_tool(ToolKind::MaskRemover);
    e.set_brush_size(220.0);
    stroke_line(
        &mut e,
        [MASK_X0 - 40.0, MASK_Y],
        [MASK_X1 + 40.0, MASK_Y],
        48,
        &mut t,
    );
    e.flush_pending_undo();
    assert!(
        mask_at(&mut e, INSIDE) < painted - 0.2,
        "remover lifts mask"
    );
    assert!(e.undo());
    assert!(
        (mask_at(&mut e, INSIDE) - painted).abs() < 1e-3,
        "undo restores lifted mask"
    );
}

#[test]
fn mask_survives_avpp_save_and_load() {
    let dir = std::env::temp_dir().join(format!("avpp_mask_{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("temp dir");
    let path = dir.join("reserva.avpp");

    let painted;
    {
        let mut e = engine();
        let mut t = 0.0;
        paint_mask_band(&mut e, &mut t);
        painted = mask_at(&mut e, INSIDE);
        assert!(painted > 0.95);
        e.save_avpp(&path).expect("save .avpp");
    }

    let mut e = engine();
    e.load_avpp(&path).expect("load .avpp");
    assert!(e.active_layer_mask_tiles() > 0, "mask tiles restored");
    assert!(
        (mask_at(&mut e, INSIDE) - painted).abs() < 1e-3,
        "mask restored bit-exact"
    );

    // The restored mask is still a working wall.
    let mut t = 10.0;
    vertical_wash(&mut e, PigmentId::UltramarineBlue, &mut t);
    e.step_simulation_headless(20, 1.0 / 60.0);
    let inside = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert_eq!(inside.free_water + inside.cap_water, 0.0);
    assert_eq!(pigment_sum(&inside), 0.0);

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn exports_never_show_the_mask_film() {
    let mut e = engine();
    let mut t = 0.0;
    let (w, h) = (512u32, 512u32);
    let export_before = e.render_to_rgba8_display_p3(w, h).expect("export before");
    let viewport_before = e
        .render_viewport_rgba8_display_p3(w, h)
        .expect("viewport before");

    paint_mask_band(&mut e, &mut t);
    let export_after = e.render_to_rgba8_display_p3(w, h).expect("export after");
    let viewport_after = e
        .render_viewport_rgba8_display_p3(w, h)
        .expect("viewport after");

    assert!(
        export_after.as_chunks::<4>().0.iter().all(|p| p[3] == 255),
        "export alpha stays opaque"
    );
    assert_eq!(
        export_before, export_after,
        "export must be identical with or without mask"
    );

    let changed = viewport_before
        .as_chunks::<4>()
        .0
        .iter()
        .zip(viewport_after.as_chunks::<4>().0.iter())
        .filter(|(a, b)| a[..3] != b[..3])
        .count();
    assert!(
        changed > 100,
        "live viewport shows the latex film ({changed} px changed)"
    );
}

fn lift_mask_band(e: &mut WatercolorEngine, t: &mut f64) {
    e.set_tool(ToolKind::MaskRemover);
    e.set_brush_size(220.0);
    for _ in 0..3 {
        for dy in [-30.0f32, 0.0, 30.0] {
            stroke_line(
                e,
                [MASK_X0 - 40.0, MASK_Y + dy],
                [MASK_X1 + 40.0, MASK_Y + dy],
                48,
                t,
            );
        }
    }
}

#[test]
fn consolidation_preserves_settled_pigment_under_mask() {
    /// Pixel inside the masked band but well outside the vertical wash (reserved clean paper).
    const CLEAN_MASKED: (u32, u32) = (460, 600);

    // Control: identical low-staining PB29 wash consolidated via `merge_layer_down` with NO mask.
    let mut ctrl = engine();
    let mut t_ctrl = 0.0;
    vertical_wash(&mut ctrl, PigmentId::UltramarineBlue, &mut t_ctrl);
    ctrl.step_simulation_headless(12, 1.0 / 60.0);
    ctrl.dry_instantly();
    let ctrl_pre = ctrl.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert!(
        pigment_sum(&ctrl_pre) > 0.15,
        "PB29 must retain substantial liftable settled_conc after first dry: {}",
        pigment_sum(&ctrl_pre)
    );
    let ctrl_top = ctrl.add_layer("Superior");
    assert_eq!(ctrl_top, 1);
    assert!(ctrl.merge_layer_down(ctrl_top));
    let ctrl_post = ctrl.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert!(ctrl_post.has_dry_rt);
    assert!(
        pigment_sum(&ctrl_post) < 1e-4,
        "control settled_conc cleared after consolidation"
    );

    // Masked: identical wash + reserve band applied after drying + merge_layer_down + lift reserve.
    let mut e = engine();
    let mut t = 0.0;
    vertical_wash(&mut e, PigmentId::UltramarineBlue, &mut t);
    e.step_simulation_headless(12, 1.0 / 60.0);
    e.dry_instantly();
    paint_mask_band(&mut e, &mut t);
    assert!(mask_at(&mut e, INSIDE) > 0.95, "wash pixel sealed");
    assert!(
        mask_at(&mut e, CLEAN_MASKED) > 0.95,
        "clean paper pixel sealed"
    );

    let top = e.add_layer("Superior");
    assert_eq!(top, 1);
    assert!(e.merge_layer_down(top));

    lift_mask_band(&mut e, &mut t);
    let revealed = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert!(
        revealed.mask_coverage < 0.03,
        "mask lifted: {}",
        revealed.mask_coverage
    );
    assert!(revealed.has_dry_rt, "consolidated dry_RT present");
    assert!(
        pigment_sum(&revealed) < 1e-4,
        "settled_conc cleared after consolidation"
    );
    for b in 0..8 {
        assert!(
            (revealed.dry_r[b] - ctrl_post.dry_r[b]).abs() < 2e-3,
            "band {b}: consolidated dry_r under mask diverged ({} vs control {})",
            revealed.dry_r[b],
            ctrl_post.dry_r[b]
        );
        assert!(
            (revealed.dry_t[b] - ctrl_post.dry_t[b]).abs() < 2e-3,
            "band {b}: consolidated dry_t under mask diverged ({} vs control {})",
            revealed.dry_t[b],
            ctrl_post.dry_t[b]
        );
    }

    // Reserved clean paper outside the wash must stay untouched clean paper.
    let clean = e.probe_active_layer_pixel(CLEAN_MASKED.0, CLEAN_MASKED.1);
    if clean.has_dry_rt {
        for b in 0..8 {
            assert!(
                clean.dry_r[b].abs() < 1e-3 && (clean.dry_t[b] - 1.0).abs() < 1e-3,
                "band {b}: clean reserved pixel altered (r={}, t={})",
                clean.dry_r[b],
                clean.dry_t[b]
            );
        }
    }
}

#[test]
fn mask_over_wet_wash_conserves_pigment_on_dry_instantly() {
    let mut e = engine();
    let mut t = 0.0;

    // Paint a heavily saturated wet wash of high-staining PB15:3 so wet pigment remains
    // suspended through the instant-dry burst into `bake_dry_tiles`.
    vertical_wash(&mut e, PigmentId::PhthaloBlue, &mut t);
    vertical_wash(&mut e, PigmentId::PhthaloBlue, &mut t);
    paint_mask_band(&mut e, &mut t);

    let before = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    let before_wet: f32 = before.wet_conc.iter().sum();
    let before_mass = pigment_sum(&before);
    assert!(before.mask_coverage > 0.95, "wet pixel sealed");
    assert!(
        before.free_water > 0.5,
        "wash must be heavily wet before instant dry: free_water={}",
        before.free_water
    );
    assert!(
        before_wet > 0.25 && before_mass > 0.25,
        "wash must carry substantial wet pigment: wet={before_wet}, total={before_mass}"
    );
    assert!(!before.has_dry_rt, "dry_RT not baked yet");

    e.dry_instantly();

    let after = e.probe_active_layer_pixel(INSIDE.0, INSIDE.1);
    assert_eq!(after.free_water, 0.0, "water retired on dry_instantly");
    assert_eq!(
        after.cap_water, 0.0,
        "capillary water retired on dry_instantly"
    );
    assert_eq!(
        after.wet_conc.iter().sum::<f32>(),
        0.0,
        "wet_conc retired on dry_instantly"
    );
    // ADR-0009: normal drying leaves `dry_RT` on sealed pixels as untouched clean paper.
    for b in 0..8 {
        assert!(
            after.dry_r[b].abs() < 1e-3 && (after.dry_t[b] - 1.0).abs() < 1e-3,
            "band {b}: dry_RT on sealed pixel must stay identity (r={}, t={})",
            after.dry_r[b],
            after.dry_t[b]
        );
    }

    // Because `INSIDE` sits deep inside a sealed latex wall (zero flux on all 4 faces),
    // 100% of the pre-dry pigment mass must survive in `settled_conc`.
    let after_mass = pigment_sum(&after);
    let rel_err = (after_mass - before_mass).abs() / before_mass;
    assert!(
        rel_err < 0.03,
        "pigment mass lost under mask during dry_instantly: before={before_mass}, after={after_mass} (rel_err={rel_err:.4})"
    );
}
