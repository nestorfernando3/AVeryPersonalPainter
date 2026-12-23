//! Mirrored strokes must match the original in place and in strength.

use engine_core::{CanvasSizePreset, PigmentId, ToolKind};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample, StrokeSymmetry};

const N: usize = 2048;

fn paint(symmetry: StrokeSymmetry, tool: ToolKind) -> (Vec<f32>, WatercolorEngine) {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1440,
        surface_height: 900,
        scale_factor: 1.0,
        paper_seed: 7,
    })
    .expect("headless engine");
    let blank = engine
        .render_to_rgba8_display_p3(N as u32, N as u32)
        .expect("blank");
    engine.set_symmetry(symmetry);
    engine.set_tool(tool);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(70.0);
    engine.set_brush_water(0.5);
    engine.set_brush_load(0.6);
    for i in 0..=40 {
        engine.push_stroke_samples(&[StrokeSample {
            x: 420.0 + i as f32 * 10.0,
            y: 500.0,
            pressure: 0.7,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: i as f64 / 120.0,
            phase: match i {
                0 => StrokePhase::Down,
                40 => StrokePhase::Up,
                _ => StrokePhase::Move,
            },
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        }]);
    }
    engine.dry_instantly();
    let rgba = engine
        .render_to_rgba8_display_p3(N as u32, N as u32)
        .expect("render");
    let ink = rgba
        .as_chunks::<4>()
        .0
        .iter()
        .zip(blank.as_chunks::<4>().0)
        .map(|(a, b)| (b[0] as f32 - a[0] as f32).max(0.0) / 255.0)
        .collect();
    (ink, engine)
}

/// Mean ink in a box around the stroke, optionally mirrored.
fn ink(sheet: &[f32], flip_x: bool, flip_y: bool) -> f32 {
    let mut sum = 0.0;
    let mut count = 0.0;
    for y in 440..560 {
        for x in 380..860 {
            let px = if flip_x { N - 1 - x } else { x };
            let py = if flip_y { N - 1 - y } else { y };
            sum += sheet[py * N + px];
            count += 1.0;
        }
    }
    sum / count
}

#[test]
fn quad_symmetry_paints_four_equal_strokes_and_undoes_them_together() {
    for tool in [ToolKind::WatercolorRound, ToolKind::Graphite2B] {
        let (plain, _) = paint(StrokeSymmetry::Off, tool);
        let (quad, mut engine) = paint(StrokeSymmetry::Quad, tool);
        let original = ink(&plain, false, false);
        assert!(original > 0.02, "{tool:?}: the stroke must be visible");
        assert!(
            ink(&plain, true, false) < 0.002,
            "{tool:?}: symmetry is off"
        );
        for (fx, fy) in [(false, false), (true, false), (false, true), (true, true)] {
            let branch = ink(&quad, fx, fy);
            assert!(
                (branch - original).abs() < 0.12 * original,
                "{tool:?} branch {fx}/{fy}: {branch:.4} vs {original:.4}"
            );
        }
        // Undo the instant drying (when it was recorded) and then the stroke itself.
        while engine.undo() {}
        let after = engine
            .render_to_rgba8_display_p3(N as u32, N as u32)
            .expect("after undo");
        let px = |x: usize, y: usize| after[(y * N + x) * 4] as i32;
        assert!(
            (px(1448, 1548) - px(1448, 1300)).abs() < 24,
            "{tool:?}: undo must remove the mirrored branch too"
        );
    }
}
