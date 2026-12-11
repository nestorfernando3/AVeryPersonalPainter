//! Time-lapse replay of the CoW undo history in an isolated headless engine: chronological frames
//! that match the states the artist actually saw, and an untouched open document.

use std::path::PathBuf;

use engine_core::{CanvasSizePreset, PigmentId, ToolKind};
use engine_gpu::{timelapse_frame_name, EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

const MAX_SIDE: u32 = 320;

fn engine() -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 512,
        surface_height: 512,
        scale_factor: 1.0,
        paper_seed: 0x7135_1A95,
    })
    .expect("headless GPU init")
}

fn stroke(engine: &mut WatercolorEngine, pigment: PigmentId, y: f32, t: &mut f64) {
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(pigment);
    engine.set_brush_size(140.0);
    engine.set_brush_water(0.7);
    engine.set_brush_load(0.85);
    let steps = 24;
    let samples: Vec<StrokeSample> = (0..=steps)
        .map(|i| {
            *t += 0.008;
            StrokeSample {
                x: 300.0 + 1400.0 * i as f32 / steps as f32,
                y,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.0,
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
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();
}

fn decode(path: &PathBuf) -> (u32, u32, Vec<u8>) {
    let decoder = png::Decoder::new(std::io::BufReader::new(
        std::fs::File::open(path).expect("open frame"),
    ));
    let mut reader = decoder.read_info().expect("png info");
    let mut buf = vec![0u8; reader.output_buffer_size().expect("size")];
    let info = reader.next_frame(&mut buf).expect("frame");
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

#[test]
fn timelapse_frames_replay_history_without_touching_the_document() {
    let out = std::env::temp_dir().join(format!("avpp_timelapse_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&out);

    let mut e = engine();
    let (cw, ch) = CanvasSizePreset::Canvas2K.dimensions();
    let scale = MAX_SIDE as f32 / cw.max(ch) as f32;
    let (fw, fh) = (
        ((cw as f32 * scale).round() as u32) & !1,
        ((ch as f32 * scale).round() as u32) & !1,
    );
    let mut t = 0.0;

    // Record what the artist saw after each committed history step.
    let mut seen: Vec<(usize, Vec<u8>)> = Vec::new();
    let mut record = |e: &mut WatercolorEngine| {
        let rgba = e.render_to_rgba8_srgb(fw, fh).expect("render");
        seen.push((e.undo_step_count(), rgba));
    };
    record(&mut e);
    stroke(&mut e, PigmentId::UltramarineBlue, 500.0, &mut t);
    record(&mut e);
    let glaze = e.add_layer("Veladura");
    stroke(&mut e, PigmentId::IndianYellow, 650.0, &mut t);
    record(&mut e);
    e.set_layer_opacity(glaze, 0.5);
    stroke(&mut e, PigmentId::AlizarinCrimson, 800.0, &mut t);
    record(&mut e);

    let steps = e.undo_step_count();
    assert!(steps >= 5, "expected a real history, got {steps} steps");
    let before_render = e.render_to_rgba8_srgb(fw, fh).expect("render before");
    let before_layers: Vec<_> = (0..e.layer_count()).map(|i| e.layer_info(i)).collect();

    let mut progress_calls = 0u32;
    let report = e
        .export_timelapse_frames(&out, MAX_SIDE, |done, total| {
            progress_calls += 1;
            assert!(done <= total);
            true
        })
        .expect("time-lapse export");

    // One frame per retained state, chronological, even-sized for H.264.
    assert_eq!(report.frame_count as usize, steps + 1);
    assert_eq!(progress_calls, report.frame_count);
    assert!(!report.starts_mid_history);
    assert_eq!(report.width % 2, 0);
    assert_eq!(report.height % 2, 0);
    assert_eq!((report.width, report.height), (fw, fh), "frame size");

    for (undo_len, expected) in &seen {
        let (w, h, frame) = decode(&out.join(timelapse_frame_name(*undo_len as u32)));
        assert_eq!((w, h), (fw, fh));
        let diff = max_channel_diff(&frame, expected);
        assert!(
            diff <= 2,
            "frame {undo_len} differs from what was on screen (max channel diff {diff})"
        );
    }

    // The open document is untouched.
    assert_eq!(e.undo_step_count(), steps);
    assert_eq!(e.redo_step_count(), 0);
    let after_layers: Vec<_> = (0..e.layer_count()).map(|i| e.layer_info(i)).collect();
    assert_eq!(before_layers, after_layers);
    let after_render = e.render_to_rgba8_srgb(fw, fh).expect("render after");
    assert!(before_render == after_render, "live composite changed");
    assert!(e.undo(), "live history still undoable");

    // Cancellation stops early with an error.
    let cancel_dir = out.join("cancelled");
    let err = e.export_timelapse_frames(&cancel_dir, MAX_SIDE, |done, _| done < 2);
    assert!(err.is_err());

    let _ = std::fs::remove_dir_all(&out);
}
