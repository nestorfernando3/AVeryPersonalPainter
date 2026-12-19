//! Reproducible headless Apple Silicon / Metal GPU benchmark suite (`perf_bench`).
//!
//! Measures core studio pipeline performance across 2K (`2048x2048`) and 4K (`4096x4096`)
//! canvases: procedural cotton support synthesis, parallel engine startup, interactive stroke
//! ingestion, headless fluid simulation + compositing, 4K zoomed-out incremental mipmap painting,
//! 4K full-wet `dry_instantly()`, `.avpp` save/load, 4K Display P3 / sRGB / OpenRaster exports,
//! and time-lapse frame replay.
//!
//! Usage:
//!   cargo run --release -p engine-gpu --example perf_bench
//!   cargo run --release -p engine-gpu --example perf_bench -- --json-out target/perf_bench.json
//!   cargo run --release -p engine-gpu --example perf_bench -- --json-only

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use engine_core::{
    CanvasSizePreset, ExportFormat, PigmentId, ProceduralColdPressSupport, SupportDescriptor,
    SupportKind, ToolKind, SUPPORT_TEXTURE_SIZE,
};
use engine_gpu::{EngineConfig, GpuPassTimings, ViewportTransform, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};
use serde::Serialize;

#[derive(Serialize)]
struct BenchReport {
    benchmark: &'static str,
    package_version: &'static str,
    os: &'static str,
    arch: &'static str,
    logical_cpus: usize,
    metrics: Vec<BenchMetric>,
}

#[derive(Serialize)]
struct BenchMetric {
    name: &'static str,
    canvas: &'static str,
    iterations: usize,
    total_ms: f64,
    per_iter_ms: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    output_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    active_tiles: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    vram_mib: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    gpu_pass_ms: Option<GpuPassTimings>,
    #[serde(skip_serializing_if = "Option::is_none")]
    notes: Option<String>,
}

struct TempDirGuard(PathBuf);

impl TempDirGuard {
    fn new(prefix: &str) -> Result<Self, Box<dyn std::error::Error>> {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let dir =
            std::env::temp_dir().join(format!("avpp-{prefix}-{}-{nanos}", std::process::id()));
        fs::create_dir_all(&dir)?;
        Ok(Self(dir))
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct CliOptions {
    json_out: Option<PathBuf>,
    json_only: bool,
}

fn parse_cli() -> Result<CliOptions, String> {
    let mut args = std::env::args().skip(1);
    let mut json_out = None;
    let mut json_only = false;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--json-out" => {
                let value = args
                    .next()
                    .ok_or_else(|| "--json-out requires a file path".to_string())?;
                json_out = Some(PathBuf::from(value));
            }
            "--json-only" => {
                json_only = true;
            }
            "--profile" => {
                // GPU pass timestamp profiling is collected automatically whenever supported.
            }
            "-h" | "--help" => {
                println!(
                    "Usage: perf_bench [--json-out <PATH>] [--json-only] [--profile]\n\
                     Runs reproducible headless GPU benchmarks for AVeryPersonalPainter."
                );
                std::process::exit(0);
            }
            other => {
                return Err(format!("unknown argument: {other}"));
            }
        }
    }
    Ok(CliOptions {
        json_out,
        json_only,
    })
}

fn push_wave_stroke(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    amp: f32,
    steps: usize,
    pressure: f32,
    time_sec: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let len = dx.hypot(dy).max(1.0);
    let nx = -dy / len;
    let ny = dx / len;
    let azimuth = dy.atan2(dx);
    for i in 0..=steps {
        let u = i as f32 / steps.max(1) as f32;
        let wave = (u * 2.0 * std::f32::consts::TAU).sin() * amp;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        let taper = if i == 0 {
            0.78
        } else if i == steps {
            0.68
        } else {
            1.0
        };
        *time_sec += 1.0 / 120.0;
        samples.push(StrokeSample {
            x: p0[0] + dx * u + nx * wave,
            y: p0[1] + dy * u + ny * wave,
            pressure: (pressure * taper).clamp(0.10, 1.0),
            altitude: 1.18,
            azimuth,
            barrel_rotation: 0.0,
            time_sec: *time_sec,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: 1,
        });
    }
    engine.push_stroke_samples(&samples);
}

fn round3(val: f64) -> f64 {
    (val * 1000.0).round() / 1000.0
}

fn sample_avg_gpu_pass_timings(
    engine: &mut WatercolorEngine,
    frames: usize,
    dt_sec: f32,
) -> Option<GpuPassTimings> {
    if !engine.supports_gpu_timestamps() || frames == 0 {
        return None;
    }
    if !engine.set_gpu_profiling_enabled(true) {
        return None;
    }
    let mut sum = GpuPassTimings::default();
    let mut count = 0u64;
    for _ in 0..frames {
        if engine.tick_and_render(dt_sec).is_err() {
            break;
        }
        let t = engine.flush_gpu_timings();
        if t.total_gpu_ms > 0.0 {
            sum.fluid_half_ms += t.fluid_half_ms;
            sum.fluid_full_ms += t.fluid_full_ms;
            sum.pigment_ms += t.pigment_ms;
            sum.filter_dirty_ms += t.filter_dirty_ms;
            sum.composite_ms += t.composite_ms;
            sum.mipmap_ms += t.mipmap_ms;
            sum.viewport_ms += t.viewport_ms;
            sum.total_gpu_ms += t.total_gpu_ms;
            count += 1;
        }
    }
    engine.set_gpu_profiling_enabled(false);
    if count == 0 {
        return None;
    }
    let inv = 1.0 / count as f64;
    Some(GpuPassTimings {
        fluid_half_ms: round3(sum.fluid_half_ms * inv),
        fluid_full_ms: round3(sum.fluid_full_ms * inv),
        pigment_ms: round3(sum.pigment_ms * inv),
        filter_dirty_ms: round3(sum.filter_dirty_ms * inv),
        composite_ms: round3(sum.composite_ms * inv),
        mipmap_ms: round3(sum.mipmap_ms * inv),
        viewport_ms: round3(sum.viewport_ms * inv),
        total_gpu_ms: round3(sum.total_gpu_ms * inv),
        sample_count: count,
    })
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let cli = parse_cli().map_err(|msg| {
        eprintln!("error: {msg}");
        std::io::Error::new(std::io::ErrorKind::InvalidInput, msg)
    })?;

    let tmp = TempDirGuard::new("perf-bench")?;
    let mut metrics = Vec::new();

    // 1. Procedural 1024x1024 cold-press cotton support synthesis (CPU)
    {
        let desc = SupportDescriptor::for_kind(
            SupportKind::ColdPressCotton,
            12.0,
            SupportKind::ColdPressCotton.default_warmth(),
            0x51A7_E90D,
        );
        // Warmup
        let _ = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, desc);
        let iters = 3usize;
        let start = Instant::now();
        for i in 0..iters {
            let iter_desc = SupportDescriptor::for_kind(
                SupportKind::ColdPressCotton,
                12.0,
                SupportKind::ColdPressCotton.default_warmth(),
                0x51A7_E90D + i as u64,
            );
            let sup = ProceduralColdPressSupport::generate(SUPPORT_TEXTURE_SIZE, iter_desc);
            std::hint::black_box(&sup);
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "cpu_paper_synthesis_1024",
            canvas: "1024x1024",
            iterations: iters,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / iters as f64),
            output_bytes: None,
            active_tiles: None,
            vram_mib: None,
            gpu_pass_ms: None,
            notes: Some("ProceduralColdPressSupport::generate (parallel CPU)".to_string()),
        });
    }

    // 2. Headless 2K engine startup (cold Metal pipeline compile vs warm cache)
    let _cold_engine = {
        let start = Instant::now();
        let engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1024,
            surface_height: 1024,
            scale_factor: 2.0,
            paper_seed: 0x51A7_E90D,
        })?;
        let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine.telemetry();
        metrics.push(BenchMetric {
            name: "startup_2k_headless_cold",
            canvas: "2048x2048",
            iterations: 1,
            total_ms: round3(elapsed_ms),
            per_iter_ms: round3(elapsed_ms),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms: None,
            notes: Some("First-in-process WatercolorEngine::new_headless (Canvas2K)".to_string()),
        });
        engine
    };
    drop(_cold_engine);

    let mut engine_2k = {
        let start = Instant::now();
        let engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1024,
            surface_height: 1024,
            scale_factor: 2.0,
            paper_seed: 0x51A7_E90D,
        })?;
        let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine.telemetry();
        metrics.push(BenchMetric {
            name: "startup_2k_headless_warm",
            canvas: "2048x2048",
            iterations: 1,
            total_ms: round3(elapsed_ms),
            per_iter_ms: round3(elapsed_ms),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms: None,
            notes: Some(
                "Warm Metal shader-cache WatercolorEngine::new_headless (Canvas2K)".to_string(),
            ),
        });
        engine
    };

    // 3. Interactive 2K multi-pigment wet stroke ingest + simulation + compositing (60 frames)
    {
        engine_2k.set_tool(ToolKind::WatercolorMop);
        engine_2k.set_brush_size(96.0);
        engine_2k.set_brush_water(0.80);
        engine_2k.set_brush_load(0.86);

        let pigments = [
            PigmentId::UltramarineBlue,
            PigmentId::AlizarinCrimson,
            PigmentId::PhthaloBlue,
            PigmentId::BurntUmber,
        ];
        let frames = 60usize;
        let mut time_sec = 0.0f64;

        let start = Instant::now();
        for f in 0..frames {
            let stroke_idx = f / 15;
            let local_step = f % 15;
            if local_step == 0 {
                engine_2k.set_pigment(pigments[stroke_idx % pigments.len()]);
            }
            let u = local_step as f32 / 14.0;
            let phase = if local_step == 0 {
                StrokePhase::Down
            } else if local_step == 14 {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            let y = 380.0 + stroke_idx as f32 * 360.0 + (u * std::f32::consts::TAU).sin() * 48.0;
            let x = 280.0 + u * 1480.0;
            time_sec += 1.0 / 60.0;
            let sample = StrokeSample {
                x,
                y,
                pressure: 0.78,
                altitude: 1.15,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec,
                phase,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            };
            engine_2k.push_stroke_samples(&[sample]);
            engine_2k.tick_and_render(1.0 / 60.0)?;
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine_2k.telemetry();
        metrics.push(BenchMetric {
            name: "stroke_ingest_and_sim_2k_60f",
            canvas: "2048x2048",
            iterations: frames,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / frames as f64),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms: None,
            notes: Some("4-bank multi-pigment wet strokes + tick_and_render(1/60s)".to_string()),
        });
    }

    // 4. Headless fluid simulation + spectral compositing + GPU sync (30 steps on wet 2K wash)
    {
        let steps = 30u32;
        let start = Instant::now();
        engine_2k.step_simulation_headless(steps, 1.0 / 60.0);
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine_2k.telemetry();
        let gpu_pass_ms = sample_avg_gpu_pass_timings(&mut engine_2k, 6, 1.0 / 60.0);
        metrics.push(BenchMetric {
            name: "sim_and_composite_2k_30steps",
            canvas: "2048x2048",
            iterations: steps as usize,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / steps as f64),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms,
            notes: Some("step_simulation_headless(30, 1/60) with full GPU sync".to_string()),
        });
    }

    drop(engine_2k);

    // 5. 4K zoomed-out painting (dirty-rect incremental mipmaps + spectral compositing)
    let mut engine_4k = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas4K,
        surface_width: 1440,
        surface_height: 900,
        scale_factor: 2.0,
        paper_seed: 0x51A7_E90D,
    })?;
    engine_4k.set_viewport(ViewportTransform {
        zoom: 0.35,
        ..ViewportTransform::default()
    });
    engine_4k.set_tool(ToolKind::WatercolorMop);
    engine_4k.set_pigment(PigmentId::UltramarineBlue);
    engine_4k.set_brush_size(140.0);
    engine_4k.set_brush_water(0.76);
    engine_4k.set_brush_load(0.88);

    {
        let frames = 30usize;
        let mut time_sec = 0.0f64;
        let start = Instant::now();
        for f in 0..frames {
            let u = f as f32 / (frames - 1) as f32;
            let phase = if f == 0 {
                StrokePhase::Down
            } else if f == frames - 1 {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            time_sec += 1.0 / 60.0;
            let sample = StrokeSample {
                x: 640.0 + u * 2800.0,
                y: 2048.0 + (u * std::f32::consts::TAU).sin() * 260.0,
                pressure: 0.82,
                altitude: 1.15,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec,
                phase,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            };
            engine_4k.push_stroke_samples(&[sample]);
            engine_4k.tick_and_render(1.0 / 60.0)?;
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine_4k.telemetry();
        metrics.push(BenchMetric {
            name: "paint_4k_zoomed_out_30f",
            canvas: "4096x4096",
            iterations: frames,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / frames as f64),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms: None,
            notes: Some("Zoom 0.35x 4K stroke + incremental dirty-rect mipmap rebuild".to_string()),
        });
    }

    // Add a second layer with graphite + contrasting pigment so 4K save/load/export exercises multi-layer data
    {
        let mut t = 10.0f64;
        engine_4k.add_layer("Veladura cálida");
        engine_4k.set_tool(ToolKind::WatercolorRound);
        engine_4k.set_pigment(PigmentId::BurntSienna);
        engine_4k.set_brush_size(110.0);
        push_wave_stroke(
            &mut engine_4k,
            [700.0, 1200.0],
            [3400.0, 2900.0],
            140.0,
            24,
            0.84,
            &mut t,
        );
        engine_4k.set_tool(ToolKind::Graphite6B);
        engine_4k.set_brush_size(28.0);
        push_wave_stroke(
            &mut engine_4k,
            [900.0, 2900.0],
            [3200.0, 1100.0],
            90.0,
            20,
            0.78,
            &mut t,
        );
        engine_4k.tick_and_render(1.0 / 60.0)?;
    }

    // 5b. Interactive cost of a fully wet 4K sheet: 120 real frames at a 60 Hz display cadence,
    //     each synced to GPU completion so the wall time is the true per-frame cost (CPU + GPU).
    //     The engine degrades to a 30 Hz cadence here (one CFL substep per simulation step).
    {
        engine_4k.wet_entire_support(0.75);
        engine_4k.tick_and_render(1.0 / 60.0)?;
        engine_4k.wait_for_gpu_idle();
        let frames = 120usize;
        let mut frame_ms = Vec::with_capacity(frames);
        let start = Instant::now();
        for _ in 0..frames {
            let f0 = Instant::now();
            engine_4k.tick_and_render(1.0 / 60.0)?;
            engine_4k.wait_for_gpu_idle();
            frame_ms.push(f0.elapsed().as_secs_f64() * 1000.0);
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        frame_ms.sort_by(|a, b| a.total_cmp(b));
        let p50 = frame_ms[frames / 2];
        let p95 = frame_ms[(frames * 95) / 100];
        let tel = engine_4k.telemetry();
        // Profile 6 live 30 Hz simulation frames (`dt = 1/30s` -> 1 sim step + filter + composite + mip).
        let gpu_pass_ms = sample_avg_gpu_pass_timings(&mut engine_4k, 6, 1.0 / 30.0);
        metrics.push(BenchMetric {
            name: "sim_4k_full_wet_120f",
            canvas: "4096x4096",
            iterations: frames,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / frames as f64),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms,
            notes: Some(format!(
                "Full-wet 4K, 120 frames @ 60 Hz display, sim cadence {:.0} Hz, p50 {:.2} ms, p95 {:.2} ms (synced)",
                tel.sim_hz, p50, p95
            )),
        });
    }

    // 6. 4K full-wet `dry_instantly()` coalesced single-ComputePass burst
    {
        engine_4k.wet_entire_support(0.75);
        engine_4k.tick_and_render(1.0 / 60.0)?;
        let start = Instant::now();
        engine_4k.dry_instantly();
        engine_4k.tick_and_render(1.0 / 60.0)?;
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine_4k.telemetry();
        metrics.push(BenchMetric {
            name: "dry_instantly_4k_full_wet",
            canvas: "4096x4096",
            iterations: 1,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms),
            output_bytes: None,
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms: None,
            notes: Some(
                "Full-wet 4096 tiles dry_instantly() + post-dry composite sync".to_string(),
            ),
        });
    }

    // 7. 4K `.avpp` save & load roundtrip (2 layers, watercolor + graphite)
    let avpp_path = tmp.path().join("bench_4k.avpp");
    {
        let start = Instant::now();
        engine_4k.save_avpp(&avpp_path)?;
        let save_ms = start.elapsed().as_secs_f64() * 1000.0;
        let avpp_bytes = fs::metadata(&avpp_path)?.len();
        metrics.push(BenchMetric {
            name: "avpp_save_4k",
            canvas: "4096x4096",
            iterations: 1,
            total_ms: round3(save_ms),
            per_iter_ms: round3(save_ms),
            output_bytes: Some(avpp_bytes),
            active_tiles: None,
            vram_mib: None,
            gpu_pass_ms: None,
            notes: Some("2-layer painted 4K document atomic ZIP-STORE + parallel LZ4".to_string()),
        });

        let start = Instant::now();
        engine_4k.load_avpp(&avpp_path)?;
        let load_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tel = engine_4k.telemetry();
        metrics.push(BenchMetric {
            name: "avpp_load_4k",
            canvas: "4096x4096",
            iterations: 1,
            total_ms: round3(load_ms),
            per_iter_ms: round3(load_ms),
            output_bytes: Some(avpp_bytes),
            active_tiles: Some(tel.active_tiles),
            vram_mib: Some(round3(tel.vram_bytes as f64 / (1024.0 * 1024.0))),
            gpu_pass_ms: None,
            notes: Some("Parallel LZ4 decode + mapped_at_creation upload".to_string()),
        });
    }

    // 8. 4K Image exports: PNG 8-bit Display P3 + ICC, PNG 16-bit Display P3 + ICC, JPEG sRGB
    let export_cases = [
        (
            "export_4k_png8_display_p3",
            "bench_4k_p3_8.png",
            ExportFormat::Png8DisplayP3,
            "Streaming f16->RGBA8 parallel PNG + Display P3 ICC",
        ),
        (
            "export_4k_png16_display_p3",
            "bench_4k_p3_16.png",
            ExportFormat::Png16DisplayP3,
            "Streaming f16->RGBA16 parallel PNG + Display P3 ICC",
        ),
        (
            "export_4k_jpeg_srgb",
            "bench_4k_srgb.jpg",
            ExportFormat::JpegSrgb,
            "OKLCh perceptual gamut-mapped JPEG (quality 95)",
        ),
    ];

    for (name, filename, format, notes) in export_cases {
        let out_path = tmp.path().join(filename);
        let start = Instant::now();
        engine_4k.export_image(&out_path, format)?;
        let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
        let out_bytes = fs::metadata(&out_path)?.len();
        metrics.push(BenchMetric {
            name,
            canvas: "4096x4096",
            iterations: 1,
            total_ms: round3(elapsed_ms),
            per_iter_ms: round3(elapsed_ms),
            output_bytes: Some(out_bytes),
            active_tiles: None,
            vram_mib: None,
            gpu_pass_ms: None,
            notes: Some(notes.to_string()),
        });
    }

    // 9. 4K 3-layer OpenRaster (`.ora`) O(N) incremental export
    {
        let mut t = 20.0f64;
        engine_4k.add_layer("Luz cálida");
        engine_4k.set_tool(ToolKind::WatercolorRound);
        engine_4k.set_pigment(PigmentId::IndianYellow);
        engine_4k.set_brush_size(96.0);
        engine_4k.set_brush_water(0.72);
        engine_4k.set_brush_load(0.84);
        push_wave_stroke(
            &mut engine_4k,
            [1100.0, 1500.0],
            [3000.0, 2500.0],
            110.0,
            18,
            0.80,
            &mut t,
        );
        engine_4k.step_simulation_headless(6, 1.0 / 60.0);
        engine_4k.dry_instantly();
        engine_4k.tick_and_render(1.0 / 60.0)?;

        let ora_path = tmp.path().join("bench_4k_3layers.ora");
        let start = Instant::now();
        let ora_report = engine_4k.export_openraster(&ora_path)?;
        let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
        let out_bytes = fs::metadata(&ora_path)?.len();
        metrics.push(BenchMetric {
            name: "export_4k_openraster_3layers",
            canvas: "4096x4096",
            iterations: 1,
            total_ms: round3(elapsed_ms),
            per_iter_ms: round3(elapsed_ms),
            output_bytes: Some(out_bytes),
            active_tiles: None,
            vram_mib: None,
            gpu_pass_ms: None,
            notes: Some(format!(
                "3-layer 4K OpenRaster O(N) export ({} layers, {} clipped px)",
                ora_report.layer_count, ora_report.clipped_pixels
            )),
        });
    }

    // 10. 4K Time-lapse replay frame export (12 chronological 1920x1920 PNG frames, no per-frame fsync)
    {
        let mut tl_t = 40.0f64;
        engine_4k.set_tool(ToolKind::Graphite6B);
        engine_4k.set_brush_size(24.0);
        let mut step_idx = 0usize;
        while engine_4k.undo_step_count() + engine_4k.pending_async_undo_count() < 11 {
            let y = 700.0 + (step_idx as f32) * 260.0;
            push_wave_stroke(
                &mut engine_4k,
                [800.0, y],
                [3200.0, y + 60.0],
                36.0,
                12,
                0.78,
                &mut tl_t,
            );
            engine_4k.tick_and_render(1.0 / 60.0)?;
            step_idx += 1;
            if step_idx > 20 {
                break;
            }
        }
        for _ in 0..40 {
            if engine_4k.pending_async_undo_count() == 0 {
                break;
            }
            engine_4k.tick_and_render(1.0 / 60.0)?;
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        engine_4k.wait_for_gpu_idle();

        let tl_dir = tmp.path().join("timelapse_12f");
        let start = Instant::now();
        let tl_report = engine_4k.export_timelapse_frames(&tl_dir, 1920, |_, _| true)?;
        let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
        let mut total_bytes = 0u64;
        for i in 0..tl_report.frame_count {
            let frame_path = tl_dir.join(engine_gpu::timelapse_frame_name(i));
            total_bytes += fs::metadata(&frame_path)?.len();
        }
        let iters = (tl_report.frame_count as usize).max(1);
        metrics.push(BenchMetric {
            name: "export_timelapse_frames_12f",
            canvas: "4096x4096",
            iterations: iters,
            total_ms: round3(elapsed_ms),
            per_iter_ms: round3(elapsed_ms / iters as f64),
            output_bytes: Some(total_bytes),
            active_tiles: None,
            vram_mib: None,
            gpu_pass_ms: None,
            notes: Some(format!(
                "{}x{} PNG replay ({} frames, no per-frame fsync)",
                tl_report.width, tl_report.height, tl_report.frame_count
            )),
        });
    }

    let report = BenchReport {
        benchmark: "perf_bench",
        package_version: env!("CARGO_PKG_VERSION"),
        os: std::env::consts::OS,
        arch: std::env::consts::ARCH,
        logical_cpus: std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(1),
        metrics,
    };

    let json = serde_json::to_string_pretty(&report)?;
    if let Some(json_path) = &cli.json_out {
        if let Some(parent) = json_path.parent() {
            if !parent.as_os_str().is_empty() {
                fs::create_dir_all(parent)?;
            }
        }
        fs::write(json_path, format!("{json}\n"))?;
    }

    if cli.json_only {
        println!("{json}");
    } else {
        println!(
            "=== AVeryPersonalPainter · perf_bench ({}) ===",
            report.package_version
        );
        println!(
            "Platform: {}-{} · {} logical CPUs",
            report.os, report.arch, report.logical_cpus
        );
        println!();
        println!(
            "{:<32} {:<11} {:>6} {:>11} {:>11} {:>10}",
            "Benchmark", "Canvas", "Iters", "Total (ms)", "Avg (ms)", "Bytes"
        );
        println!("{}", "-".repeat(86));
        for m in &report.metrics {
            let bytes_str = m
                .output_bytes
                .map(|b| format!("{:.2} MiB", b as f64 / (1024.0 * 1024.0)))
                .unwrap_or_else(|| "-".to_string());
            println!(
                "{:<32} {:<11} {:>6} {:>11.2} {:>11.2} {:>10}",
                m.name, m.canvas, m.iterations, m.total_ms, m.per_iter_ms, bytes_str
            );
        }
        println!();
        println!("--- JSON ---");
        println!("{json}");
    }

    Ok(())
}
