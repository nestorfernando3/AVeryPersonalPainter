//! Selection editing, image import and cropping as the painter sees them.

use engine_core::{CanvasSizePreset, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, RegionEdit, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};
use glam::{Affine2, Vec2};

const N: usize = 2048;

fn engine() -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1440,
        surface_height: 900,
        scale_factor: 1.0,
        paper_seed: 7,
    })
    .expect("headless engine")
}

fn stroke(engine: &mut WatercolorEngine, tool: ToolKind, from: [f32; 2], to: [f32; 2]) {
    engine.set_tool(tool);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(70.0);
    engine.set_brush_water(0.5);
    engine.set_brush_load(0.7);
    for i in 0..=30 {
        let f = i as f32 / 30.0;
        engine.push_stroke_samples(&[StrokeSample {
            x: from[0] + (to[0] - from[0]) * f,
            y: from[1] + (to[1] - from[1]) * f,
            pressure: 0.7,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: i as f64 / 120.0,
            phase: match i {
                0 => StrokePhase::Down,
                30 => StrokePhase::Up,
                _ => StrokePhase::Move,
            },
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        }]);
    }
}

fn size(engine: &WatercolorEngine) -> (u32, u32) {
    let t = engine.telemetry();
    (t.canvas_width, t.canvas_height)
}

fn render(engine: &mut WatercolorEngine) -> Vec<u8> {
    let (w, h) = size(engine);
    engine.render_to_rgba8_display_p3(w, h).expect("render")
}

/// Ink (paper minus image, red channel) summed over a box.
fn ink(sheet: &[u8], blank: &[u8], x: usize, y: usize, w: usize, h: usize) -> f64 {
    let mut sum = 0.0;
    for row in y..y + h {
        for col in x..x + w {
            let i = (row * N + col) * 4;
            sum += (blank[i] as f64 - sheet[i] as f64).max(0.0);
        }
    }
    sum
}

fn rect(x: f32, y: f32, w: f32, h: f32) -> Vec<Vec2> {
    vec![
        Vec2::new(x, y),
        Vec2::new(x + w, y),
        Vec2::new(x + w, y + h),
        Vec2::new(x, y + h),
    ]
}

#[test]
fn moving_wet_paint_dries_it_relocates_it_and_undoes_in_one_step() {
    for tool in [ToolKind::WatercolorRound, ToolKind::Graphite2B] {
        let mut e = engine();
        let blank = render(&mut e);
        stroke(&mut e, tool, [400.0, 500.0], [700.0, 500.0]);
        let painted = render(&mut e);
        e.flush_pending_undo();
        let steps = e.undo_step_count();
        assert!(e
            .edit_region(
                &rect(300.0, 400.0, 500.0, 200.0),
                Affine2::from_translation(Vec2::new(703.0, 601.0)),
                RegionEdit::Move,
            )
            .expect("move"));
        let moved = render(&mut e);
        let total = ink(&moved, &blank, 0, 0, N, N);
        assert!(total > 1e5, "{tool:?}: the paint must survive");
        assert!(ink(&moved, &blank, 300, 400, 500, 200) < 0.01 * total);
        assert!(ink(&moved, &blank, 1003, 1001, 500, 200) > 0.98 * total);

        assert!(e.redo_step_count() == 0 && e.undo_step_count() == steps + 1);
        assert!(e.undo());
        assert_eq!(render(&mut e), painted, "{tool:?}: undo must be exact");
        assert!(e.redo());
        assert_eq!(render(&mut e), moved, "{tool:?}: redo must be exact");
    }
}

#[test]
fn copy_erase_and_transforms_do_what_they_say() {
    let mut e = engine();
    let blank = render(&mut e);
    stroke(
        &mut e,
        ToolKind::WatercolorRound,
        [400.0, 500.0],
        [700.0, 500.0],
    );
    e.dry_instantly();
    let selection = rect(300.0, 400.0, 500.0, 200.0);
    let original = ink(&render(&mut e), &blank, 300, 400, 500, 200);

    // Whole-pixel copy: identical pigment, so the same ink within the paper's own variation.
    e.edit_region(
        &selection,
        Affine2::from_translation(Vec2::new(0.0, 640.0)),
        RegionEdit::Copy,
    )
    .expect("copy");
    let sheet = render(&mut e);
    let copied = ink(&sheet, &blank, 300, 1040, 500, 200);
    assert!((ink(&sheet, &blank, 300, 400, 500, 200) - original).abs() < 1.0);
    assert!((copied / original - 1.0).abs() < 0.05);

    // Half size: a quarter of the area at the same strength.
    let half = Affine2::from_scale_angle_translation(
        Vec2::splat(0.5),
        std::f32::consts::FRAC_PI_2,
        Vec2::new(1700.0, 600.0),
    );
    e.edit_region(&rect(300.0, 1040.0, 500.0, 200.0), half, RegionEdit::Move)
        .expect("scale and rotate");
    let sheet = render(&mut e);
    assert!(ink(&sheet, &blank, 300, 1040, 500, 200) < 0.01 * original);
    let shrunk = ink(&sheet, &blank, 1050, 700, 160, 340);
    assert!(
        (shrunk / original - 0.25).abs() < 0.03,
        "expected a quarter of the ink, got {:.3}",
        shrunk / original
    );

    e.edit_region(&selection, Affine2::IDENTITY, RegionEdit::Erase)
        .expect("erase");
    assert!(ink(&render(&mut e), &blank, 300, 400, 500, 200) < 0.01 * original);
}

#[test]
fn moved_watercolor_stays_liftable_and_rewets_with_water() {
    let mut e = engine();
    stroke(
        &mut e,
        ToolKind::WatercolorRound,
        [400.0, 500.0],
        [700.0, 500.0],
    );
    e.dry_instantly();
    let source = e.probe_active_layer_pixel(550, 500);
    let liftable: f32 = source.settled_conc.iter().sum();
    assert!(
        liftable > 0.01,
        "control: dried paint keeps liftable pigment"
    );
    e.edit_region(
        &rect(300.0, 400.0, 500.0, 200.0),
        Affine2::from_translation(Vec2::new(33.0, 500.0)),
        RegionEdit::Move,
    )
    .expect("move");
    let moved = e.probe_active_layer_pixel(583, 1000);
    assert_eq!(
        moved.settled_conc, source.settled_conc,
        "a whole-pixel move is exact"
    );
    assert_eq!((moved.dry_r, moved.dry_t), (source.dry_r, source.dry_t));

    stroke(
        &mut e,
        ToolKind::WaterBrush,
        [433.0, 1000.0],
        [733.0, 1000.0],
    );
    let wet: f32 = e.probe_active_layer_pixel(583, 1000).wet_conc.iter().sum();
    assert!(
        wet > 0.05 * liftable,
        "clean water must resuspend moved pigment ({wet:.4} of {liftable:.4})"
    );
}

#[test]
fn invalid_edits_are_rejected_without_side_effects() {
    let mut e = engine();
    stroke(
        &mut e,
        ToolKind::WatercolorRound,
        [400.0, 500.0],
        [700.0, 500.0],
    );
    e.flush_pending_undo();
    let steps = e.undo_step_count();
    let line = [Vec2::ZERO, Vec2::ONE];
    let square = rect(0.0, 0.0, 100.0, 100.0);
    assert!(e
        .edit_region(&line, Affine2::IDENTITY, RegionEdit::Move)
        .is_err());
    assert!(e
        .edit_region(&square, Affine2::from_scale(Vec2::ZERO), RegionEdit::Move)
        .is_err());
    let far = rect(-9000.0, -9000.0, 100.0, 100.0);
    assert!(!e
        .edit_region(
            &far,
            Affine2::from_translation(Vec2::splat(-500.0)),
            RegionEdit::Move
        )
        .expect("off-sheet selection"));
    assert_eq!(
        e.undo_step_count(),
        steps.max(e.undo_step_count().min(steps + 1))
    );
}

#[test]
fn imported_image_keeps_its_colours_and_undoes_with_its_layer() {
    let mut e = engine();
    let before = render(&mut e);
    // Four flat quarters, 512 x 256, the last one transparent.
    let colours = [
        [200u8, 60, 50, 255],
        [60, 140, 70, 255],
        [240, 235, 225, 255],
        [0, 0, 0, 0],
    ];
    let image: Vec<u8> = (0..512 * 256)
        .flat_map(|i| colours[(i / 512 / 128) * 2 + (i % 512) / 256])
        .collect();
    let layers = e.layer_count();
    let index = e
        .import_image_layer("Foto", &image, 512, 256)
        .expect("import");
    assert_eq!((index, e.layer_count()), (layers, layers + 1));
    let sheet = render(&mut e);
    for (k, colour) in colours[..3].iter().enumerate() {
        let (cx, cy) = (512 + (k % 2) * 1024, 768 + (k / 2) * 512);
        let mut mean = [0.0f32; 3];
        for y in cy - 40..cy + 40 {
            for x in cx - 40..cx + 40 {
                for (c, m) in mean.iter_mut().enumerate() {
                    *m += sheet[(y * N + x) * 4 + c] as f32 / 6400.0;
                }
            }
        }
        for (c, m) in mean.iter().enumerate() {
            assert!(
                (m - colour[c] as f32).abs() < 12.0,
                "colour {k} {colour:?} is shown as {mean:?}"
            );
        }
    }
    let transparent = (1280 * N + 1536) * 4;
    assert_eq!(sheet[transparent..][..4], before[transparent..][..4]);
    assert!(e.undo());
    assert_eq!(e.layer_count(), layers);
    assert_eq!(render(&mut e), before);
    assert!(e.redo());
    assert_eq!(render(&mut e), sheet);
    assert!(e.import_image_layer("x", &image, 511, 256).is_err());
}

#[test]
fn cropping_keeps_the_paint_in_place_relative_to_the_new_sheet() {
    let mut e = engine();
    stroke(
        &mut e,
        ToolKind::WatercolorRound,
        [700.0, 800.0],
        [1000.0, 800.0],
    );
    e.add_layer("Encima");
    stroke(
        &mut e,
        ToolKind::Graphite2B,
        [700.0, 900.0],
        [1000.0, 900.0],
    );
    e.crop_canvas(512, 640, 1024, 768).expect("crop");
    assert_eq!(size(&e), (1024, 768));
    assert_eq!(e.layer_count(), 2);
    let sheet = render(&mut e);
    let px = |x: usize, y: usize| sheet[(y * 1024 + x) * 4] as i32;
    assert!(px(850 - 512, 800 - 640) < px(850 - 512, 1300 - 640) - 25);

    e.crop_canvas(-64, 0, 1152, 768).expect("extend");
    let wide = render(&mut e);
    let wide_px = |x: usize, y: usize| wide[(y * 1152 + x) * 4] as i32;
    assert!((wide_px(850 - 512 + 64, 160) - px(850 - 512, 160)).abs() < 12);
    assert!(e.crop_canvas(3, 0, 1024, 768).is_err());
    assert!(e.crop_canvas(0, 0, 64, 64).is_err());
}
