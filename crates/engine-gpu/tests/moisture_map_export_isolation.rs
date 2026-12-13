//! Regression tests for `BL-011`: `RenderMode::MoistureMap` is a studio-only diagnostic overlay
//! and must NEVER leak into exported images (`export_image` PNG/JPEG), layered OpenRaster archives
//! (`export_openraster`), `.avpp` embedded `preview.png` (`save_avpp`), or time-lapse frames
//! (`export_timelapse_frames`). After every export — whether it succeeds or returns `Err` — the
//! live engine must remain in `RenderMode::MoistureMap` with its live composite restored.

use std::collections::BTreeMap;
use std::io::Read;
use std::path::{Path, PathBuf};

use engine_core::{CanvasSizePreset, ExportFormat, PigmentId, ToolKind};
use engine_gpu::{timelapse_frame_name, EngineConfig, RenderMode, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

struct TempDir(PathBuf);

impl TempDir {
    fn new(tag: &str) -> Self {
        let dir = std::env::temp_dir().join(format!("avpp_moisture_{tag}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("create temp dir");
        Self(dir)
    }

    fn join(&self, name: &str) -> PathBuf {
        self.0.join(name)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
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

fn max_channel_diff(a: &[u8], b: &[u8]) -> u8 {
    assert_eq!(a.len(), b.len());
    a.iter()
        .zip(b)
        .map(|(x, y)| x.abs_diff(*y))
        .max()
        .unwrap_or(0)
}

fn assert_bytes_bit_exact(actual: &[u8], expected: &[u8], context: &str) {
    if actual != expected {
        let len_note = if actual.len() != expected.len() {
            format!("len {} vs {}", actual.len(), expected.len())
        } else {
            let diff_count = actual.iter().zip(expected).filter(|(a, b)| a != b).count();
            let max_diff = max_channel_diff(actual, expected);
            format!("{diff_count} differing bytes, max diff {max_diff}")
        };
        panic!("{context}: output differs ({len_note})");
    }
}

fn read_zip_entries(path: &Path) -> BTreeMap<String, Vec<u8>> {
    let file = std::fs::File::open(path).expect("open zip archive");
    let mut archive = zip::ZipArchive::new(file).expect("parse zip archive");
    let mut map = BTreeMap::new();
    for i in 0..archive.len() {
        let mut entry = archive.by_index(i).expect("zip entry");
        let mut bytes = Vec::new();
        entry.read_to_end(&mut bytes).expect("read zip entry");
        let name = entry.name().expect("zip entry name").into_owned();
        map.insert(name, bytes);
    }
    map
}

/// Build a two-layer headless engine with a dried bottom wash and a live wet active wash (active
/// free + capillary water) so `RenderMode::MoistureMap` visibly alters the live composite.
fn wet_two_layer_engine(seed: u64) -> (WatercolorEngine, Vec<u8>, Vec<u8>) {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 512,
        surface_height: 512,
        scale_factor: 1.0,
        paper_seed: seed,
    })
    .expect("headless GPU init");
    let mut t = 0.0f64;

    // Layer 0 (bottom): dried wash.
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(140.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [360.0, 520.0],
        [1680.0, 520.0],
        20,
        0.85,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();

    // Layer 1 (top, active): live wet wash with abundant free & capillary water.
    let wet_layer = engine.add_layer("Veladura húmeda");
    assert_eq!(wet_layer, 1);
    engine.set_pigment(PigmentId::IndianYellow);
    engine.set_brush_size(180.0);
    engine.set_brush_water(0.92);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [360.0, 1180.0],
        [1680.0, 1180.0],
        24,
        0.90,
        &mut t,
    );
    engine.step_simulation_headless(4, 1.0 / 60.0);
    engine.flush_pending_undo();

    let probe = engine.probe_active_layer_pixel(1024, 1180);
    assert!(
        probe.free_water > 0.10 && probe.cap_water > 0.05,
        "precondition: wet wash must have active free ({}) and capillary ({}) water",
        probe.free_water,
        probe.cap_water
    );

    engine.set_render_mode(RenderMode::StudioPaper);
    let live_studio_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render studio paper");

    engine.set_render_mode(RenderMode::MoistureMap);
    let live_moisture_rgba = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render moisture map");

    let live_diff = max_channel_diff(&live_studio_rgba, &live_moisture_rgba);
    assert!(
        live_diff > 40,
        "precondition: MoistureMap must visibly differ from StudioPaper on live wet wash (max diff {live_diff})"
    );

    // Return engine in StudioPaper so each test captures its clean StudioPaper reference first.
    engine.set_render_mode(RenderMode::StudioPaper);
    (engine, live_studio_rgba, live_moisture_rgba)
}

#[test]
fn export_image_png_and_jpeg_isolate_moisture_map_and_restore_on_success_and_error() {
    let dir = TempDir::new("export_image");
    let (mut engine, _live_studio, live_moisture) = wet_two_layer_engine(0xB101_1001);

    let ref_png_path = dir.join("ref_p3.png");
    let ref_jpg_path = dir.join("ref_srgb.jpg");
    engine
        .export_image(&ref_png_path, ExportFormat::Png8DisplayP3)
        .expect("reference Png8DisplayP3 export");
    engine
        .export_image(&ref_jpg_path, ExportFormat::JpegSrgb)
        .expect("reference JpegSrgb export");
    let ref_png = std::fs::read(&ref_png_path).expect("read ref png");
    let ref_jpg = std::fs::read(&ref_jpg_path).expect("read ref jpg");

    // Switch live view to MoistureMap and run both exports.
    engine.set_render_mode(RenderMode::MoistureMap);
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live moisture before export"),
        &live_moisture,
        "live view must show MoistureMap before export",
    );

    let moist_png_path = dir.join("moist_p3.png");
    engine
        .export_image(&moist_png_path, ExportFormat::Png8DisplayP3)
        .expect("MoistureMap Png8DisplayP3 export");
    let moist_png = std::fs::read(&moist_png_path).expect("read moist png");
    assert_bytes_bit_exact(
        &moist_png,
        &ref_png,
        "Png8DisplayP3 exported under MoistureMap vs StudioPaper",
    );
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after png export"),
        &live_moisture,
        "live view must stay in MoistureMap after Png8DisplayP3 export",
    );

    let moist_jpg_path = dir.join("moist_srgb.jpg");
    engine
        .export_image(&moist_jpg_path, ExportFormat::JpegSrgb)
        .expect("MoistureMap JpegSrgb export");
    let moist_jpg = std::fs::read(&moist_jpg_path).expect("read moist jpg");
    assert_bytes_bit_exact(
        &moist_jpg,
        &ref_jpg,
        "JpegSrgb exported under MoistureMap vs StudioPaper",
    );
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after jpg export"),
        &live_moisture,
        "live view must stay in MoistureMap after JpegSrgb export",
    );

    // Error path: writing into a non-existent directory must return Err AND still restore
    // MoistureMap + live composite.
    let bad_path = dir.join("nonexistent_subdir").join("fail.png");
    assert!(
        engine
            .export_image(&bad_path, ExportFormat::Png8DisplayP3)
            .is_err(),
        "export to non-existent directory must fail"
    );
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after failed export"),
        &live_moisture,
        "live view must be restored to MoistureMap even after failed export_image",
    );
}

#[test]
fn export_openraster_isolates_moisture_map_and_restores_on_success_and_error() {
    let dir = TempDir::new("export_ora");
    let (mut engine, _live_studio, live_moisture) = wet_two_layer_engine(0xB101_1002);

    let ref_ora_path = dir.join("ref.ora");
    engine
        .export_openraster(&ref_ora_path)
        .expect("reference ORA export");
    let ref_entries = read_zip_entries(&ref_ora_path);
    assert!(ref_entries.contains_key("mergedimage.png"));
    assert!(ref_entries.contains_key("Thumbnails/thumbnail.png"));

    engine.set_render_mode(RenderMode::MoistureMap);
    let moist_ora_path = dir.join("moist.ora");
    engine
        .export_openraster(&moist_ora_path)
        .expect("MoistureMap ORA export");
    let moist_entries = read_zip_entries(&moist_ora_path);

    let ref_keys: Vec<_> = ref_entries.keys().cloned().collect();
    let moist_keys: Vec<_> = moist_entries.keys().cloned().collect();
    assert_eq!(moist_keys, ref_keys, "ORA entry names must match");
    for (name, ref_bytes) in &ref_entries {
        let moist_bytes = moist_entries.get(name).expect("matching ORA entry");
        assert_bytes_bit_exact(
            moist_bytes,
            ref_bytes,
            &format!("ORA entry '{name}' exported under MoistureMap vs StudioPaper"),
        );
    }

    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after ORA export"),
        &live_moisture,
        "live view must stay in MoistureMap after export_openraster",
    );

    // Error path: unwritable ORA path must return Err AND still restore MoistureMap + composite.
    let bad_ora = dir.join("nonexistent_subdir").join("fail.ora");
    assert!(
        engine.export_openraster(&bad_ora).is_err(),
        "export_openraster to non-existent directory must fail"
    );
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after failed ORA export"),
        &live_moisture,
        "live view must be restored to MoistureMap even after failed export_openraster",
    );
}

#[test]
fn save_avpp_preview_and_timelapse_isolate_moisture_map_and_restore_live_view() {
    let dir = TempDir::new("avpp_timelapse");
    let (mut engine, _live_studio, live_moisture) = wet_two_layer_engine(0xB101_1003);

    // Capture StudioPaper baselines for `.avpp` preview.png and time-lapse frames.
    let ref_avpp_path = dir.join("ref.avpp");
    engine
        .save_avpp(&ref_avpp_path)
        .expect("reference save_avpp");
    let ref_avpp = read_zip_entries(&ref_avpp_path);
    let ref_preview = ref_avpp.get("preview.png").expect("ref preview.png");

    let ref_tl_dir = dir.join("tl_studio");
    let ref_tl = engine
        .export_timelapse_frames(&ref_tl_dir, 320, |_, _| true)
        .expect("reference timelapse export");
    assert!(ref_tl.frame_count >= 3);

    // Switch live view to MoistureMap and run save_avpp + failed save_avpp + timelapse export.
    engine.set_render_mode(RenderMode::MoistureMap);

    let moist_avpp_path = dir.join("moist.avpp");
    engine
        .save_avpp(&moist_avpp_path)
        .expect("MoistureMap save_avpp");
    let moist_avpp = read_zip_entries(&moist_avpp_path);
    let moist_preview = moist_avpp.get("preview.png").expect("moist preview.png");
    assert_bytes_bit_exact(
        moist_preview,
        ref_preview,
        ".avpp preview.png saved under MoistureMap vs StudioPaper",
    );
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after save_avpp"),
        &live_moisture,
        "live view must stay in MoistureMap after save_avpp",
    );

    // Failed save_avpp must still keep live view in MoistureMap.
    let bad_avpp = dir.join("nonexistent_subdir").join("fail.avpp");
    assert!(engine.save_avpp(&bad_avpp).is_err());
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after failed save_avpp"),
        &live_moisture,
        "live view must stay in MoistureMap after failed save_avpp",
    );

    // Time-lapse export while MoistureMap is active must match StudioPaper frames bit-for-bit
    // and leave the live document in MoistureMap.
    let moist_tl_dir = dir.join("tl_moisture");
    let moist_tl = engine
        .export_timelapse_frames(&moist_tl_dir, 320, |_, _| true)
        .expect("MoistureMap timelapse export");
    assert_eq!(moist_tl.frame_count, ref_tl.frame_count);
    assert_eq!(
        (moist_tl.width, moist_tl.height),
        (ref_tl.width, ref_tl.height)
    );
    for i in 0..ref_tl.frame_count {
        let name = timelapse_frame_name(i);
        let ref_frame = std::fs::read(ref_tl_dir.join(&name)).expect("read ref frame");
        let moist_frame = std::fs::read(moist_tl_dir.join(&name)).expect("read moist frame");
        assert_bytes_bit_exact(
            &moist_frame,
            &ref_frame,
            &format!("timelapse {name} under MoistureMap vs StudioPaper"),
        );
    }
    assert_bytes_bit_exact(
        &engine
            .render_to_rgba8_display_p3(512, 512)
            .expect("live view after timelapse export"),
        &live_moisture,
        "live view must stay in MoistureMap after export_timelapse_frames",
    );
}
