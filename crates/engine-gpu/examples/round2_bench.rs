//! Reproducible Round 2 interactive & ergonomics GPU benchmark suite (`round2_bench`).
//!
//! Measures targeted interactive optimizations from Round 2: in-place paper warmth updates,
//! cached `(SupportKind, seed)` GPU texture hot-swaps, 4K viewport surface resize, dry-media
//! single-channel CoW LZ4 undo fast path, wet watercolor undo/redo, fused single-encoder Retina
//! brush gallery previews (all 18 instruments), 672x672 porcelain mixing table strokes/render,
//! and 2K `.avpp` / PNG baselines.
//!
//! Usage:
//!   cargo run --release -p engine-gpu --example round2_bench
//!   cargo run --release -p engine-gpu --example round2_bench -- --json-out target/round2_bench.json
//!   cargo run --release -p engine-gpu --example round2_bench -- --json-only

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use engine_core::{
    CanvasSizePreset, ExportFormat, MixingTrayToolMode, PigmentId, SupportKind, ToolKind,
};
use engine_gpu::{EngineConfig, WatercolorEngine};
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
    undo_ram_mib: Option<f64>,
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
            "-h" | "--help" => {
                println!(
                    "Usage: round2_bench [--json-out <PATH>] [--json-only]\n\
                     Runs reproducible Round 2 interactive GPU benchmarks for AVeryPersonalPainter."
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

fn round3(val: f64) -> f64 {
    (val * 1000.0).round() / 1000.0
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let cli = parse_cli().map_err(|msg| {
        eprintln!("error: {msg}");
        std::io::Error::new(std::io::ErrorKind::InvalidInput, msg)
    })?;

    let tmp = TempDirGuard::new("round2-bench")?;
    let mut metrics = Vec::new();

    // 1. 4K engine startup
    let mut engine_4k = {
        let start = Instant::now();
        let engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas4K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 2.0,
            paper_seed: 0x51A7_E90D,
        })?;
        let elapsed_ms = start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "startup_4k_headless",
            canvas: "4096x4096",
            iterations: 1,
            total_ms: round3(elapsed_ms),
            per_iter_ms: round3(elapsed_ms),
            output_bytes: None,
            undo_ram_mib: None,
            notes: Some("WatercolorEngine::new_headless (Canvas4K)".to_string()),
        });
        engine
    };

    // Paint a representative wash on 4K so warmth/support/resize exercise real pixels
    {
        engine_4k.set_tool(ToolKind::WatercolorMop);
        engine_4k.set_pigment(PigmentId::UltramarineBlue);
        engine_4k.set_brush_size(140.0);
        engine_4k.set_brush_water(0.75);
        engine_4k.set_brush_load(0.85);
        let mut samples = Vec::new();
        for i in 0..=16 {
            let u = i as f32 / 16.0;
            let phase = if i == 0 {
                StrokePhase::Down
            } else if i == 16 {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            samples.push(StrokeSample {
                x: 800.0 + u * 2400.0,
                y: 2048.0,
                pressure: 0.80,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: (i as f64 + 1.0) * 0.01,
                phase,
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        engine_4k.push_stroke_samples(&samples);
        engine_4k.tick_and_render(1.0 / 60.0)?;
        engine_4k.dry_instantly();
        engine_4k.tick_and_render(1.0 / 60.0)?;
    }

    // 2. Paper warmth slider 20x in-place uniform updates (4K)
    {
        let iters = 20usize;
        let start = Instant::now();
        for i in 0..iters {
            let warmth = i as f32 / (iters - 1) as f32;
            engine_4k.set_support(SupportKind::ColdPressCotton, warmth);
            engine_4k.tick_and_render(1.0 / 60.0)?;
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "paper_warmth_slider_20x_4k",
            canvas: "4096x4096",
            iterations: iters,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / iters as f64),
            output_bytes: None,
            undo_ram_mib: None,
            notes: Some("In-place SupportDescriptor warmth uniform + tick_and_render".to_string()),
        });
    }

    // 3. Support hot-swap: cold populate (3 new papers) vs cached swap (4 papers)
    {
        let kinds = [
            SupportKind::RoughCotton,
            SupportKind::HotPressCotton,
            SupportKind::WarmCreamCotton,
            SupportKind::ColdPressCotton,
        ];
        let cold_start = Instant::now();
        for &kind in &kinds[..3] {
            engine_4k.set_support(kind, kind.default_warmth());
            engine_4k.tick_and_render(1.0 / 60.0)?;
        }
        let cold_ms = cold_start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "support_swap_cold_3x_4k",
            canvas: "4096x4096",
            iterations: 3,
            total_ms: round3(cold_ms),
            per_iter_ms: round3(cold_ms / 3.0),
            output_bytes: None,
            undo_ram_mib: None,
            notes: Some(
                "First-time synthesis + GPU upload for Rough/HotPress/WarmCream".to_string(),
            ),
        });

        let cached_start = Instant::now();
        for &kind in &kinds {
            engine_4k.set_support(kind, kind.default_warmth());
            engine_4k.tick_and_render(1.0 / 60.0)?;
        }
        let cached_ms = cached_start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "support_swap_cached_4x_4k",
            canvas: "4096x4096",
            iterations: kinds.len(),
            total_ms: round3(cached_ms),
            per_iter_ms: round3(cached_ms / kinds.len() as f64),
            output_bytes: None,
            undo_ram_mib: None,
            notes: Some("Cached (SupportKind, seed) GPU swap + tick_and_render".to_string()),
        });
    }

    // 4. 4K surface resize 4x
    {
        let sizes = [
            (1440u32, 900u32, 2.0f32),
            (2560, 1600, 2.0),
            (1920, 1200, 2.0),
            (2880, 1800, 2.0),
        ];
        let start = Instant::now();
        for (w, h, scale) in sizes {
            engine_4k.resize_surface(w, h, scale);
            engine_4k.tick_and_render(1.0 / 60.0)?;
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "resize_surface_4x_4k",
            canvas: "4096x4096",
            iterations: sizes.len(),
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / sizes.len() as f64),
            output_bytes: None,
            undo_ram_mib: None,
            notes: Some("Headless resize_surface + tick_and_render (no swapchain)".to_string()),
        });
    }

    drop(engine_4k);

    // Create 2K engine for dry-media CoW fast-path, undo/redo, 18 Retina brush previews, and tray
    let mut engine_2k = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        surface_width: 1024,
        surface_height: 1024,
        scale_factor: 2.0,
        paper_seed: 0x51A7_E90D,
    })?;

    // 5. Dry-media single-channel CoW LZ4 undo fast path (60 frames of graphite/charcoal/eraser)
    {
        let frames = 60usize;
        let mut time_sec = 0.0f64;
        let tools = [
            ToolKind::Graphite6B,
            ToolKind::WillowCharcoal,
            ToolKind::Graphite2B,
            ToolKind::KneadedEraser,
        ];
        engine_2k.set_brush_size(26.0);

        let start = Instant::now();
        for f in 0..frames {
            let stroke_idx = f / 15;
            let step = f % 15;
            if step == 0 {
                engine_2k.set_tool(tools[stroke_idx % tools.len()]);
            }
            let u = step as f32 / 14.0;
            let phase = if step == 0 {
                StrokePhase::Down
            } else if step == 14 {
                StrokePhase::Up
            } else {
                StrokePhase::Move
            };
            time_sec += 1.0 / 60.0;
            let y = if stroke_idx == 3 {
                // KneadedEraser crosses the 3 graphite strokes so all 4 strokes record undo deltas.
                420.0 + u * 600.0
            } else {
                420.0 + stroke_idx as f32 * 300.0 + (u * std::f32::consts::PI).sin() * 40.0
            };
            let sample = StrokeSample {
                x: 320.0 + u * 1400.0,
                y,
                pressure: 0.76,
                altitude: 0.85,
                azimuth: 0.25,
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
            name: "dry_media_graphite_60f_2k",
            canvas: "2048x2048",
            iterations: frames,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / frames as f64),
            output_bytes: None,
            undo_ram_mib: Some(round3(tel.undo_ram_bytes as f64 / (1024.0 * 1024.0))),
            notes: Some("Graphite/charcoal/eraser single-channel CoW undo fast path".to_string()),
        });

        let undo_start = Instant::now();
        let mut undone = 0usize;
        for _ in 0..4 {
            if engine_2k.undo() {
                undone += 1;
            }
        }
        for _ in 0..undone {
            let _ = engine_2k.redo();
        }
        engine_2k.tick_and_render(1.0 / 60.0)?;
        let undo_ms = undo_start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "dry_media_undo_redo_2k",
            canvas: "2048x2048",
            iterations: undone * 2,
            total_ms: round3(undo_ms),
            per_iter_ms: round3(undo_ms / (undone * 2).max(1) as f64),
            output_bytes: None,
            undo_ram_mib: Some(round3(
                engine_2k.telemetry().undo_ram_bytes as f64 / (1024.0 * 1024.0),
            )),
            notes: Some(format!(
                "{undone}x undo + {undone}x redo on dry-media strokes + composite"
            )),
        });
    }

    // 6. All 20 Retina brush preview cards (`420x96`) via fused single-encoder scratch
    {
        engine_2k.set_pigment(PigmentId::UltramarineBlue);
        let start = Instant::now();
        let mut total_bytes = 0u64;
        for tool in ToolKind::ALL {
            let rgba = engine_2k.render_brush_preview_rgba8(tool, 420, 96)?;
            total_bytes += rgba.len() as u64;
            std::hint::black_box(rgba[0]);
        }
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "brush_previews_20_retina",
            canvas: "420x96",
            iterations: ToolKind::ALL.len(),
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / ToolKind::ALL.len() as f64),
            output_bytes: Some(total_bytes),
            undo_ram_mib: None,
            notes: Some(format!(
                "All {} ToolKind::ALL Retina cards (pool-preserving single encoder)",
                ToolKind::ALL.len()
            )),
        });
    }

    // 7. Porcelain Mixing Table (`672x672`): pigment deposit + 20 interactive mix strokes + render
    {
        let wells = WatercolorEngine::mixing_tray_well_centers();
        engine_2k.deposit_pigment_on_mixing_tray(
            PigmentId::UltramarineBlue as u32,
            wells[0][0],
            wells[0][1],
            0.78,
            0.88,
        );
        engine_2k.deposit_pigment_on_mixing_tray(
            PigmentId::BurntSienna as u32,
            wells[0][0] + 0.04,
            wells[0][1] + 0.02,
            0.78,
            0.88,
        );

        let iters = 20usize;
        let mut last_bytes = 0u64;
        let mut prev_x = wells[0][0];
        let mut prev_y = wells[0][1];
        let start = Instant::now();
        for i in 0..iters {
            let a = (i as f32 / iters as f32) * std::f32::consts::TAU;
            let x = (wells[0][0] + a.cos() * 0.045).clamp(0.05, 0.95);
            let y = (wells[0][1] + a.sin() * 0.045).clamp(0.05, 0.95);
            engine_2k.stroke_mixing_tray_with_mode(
                x,
                y,
                prev_x,
                prev_y,
                0.78,
                i == 0,
                MixingTrayToolMode::MixBrush,
            );
            prev_x = x;
            prev_y = y;
            let rgba = engine_2k.render_mixing_tray_rgba8()?;
            last_bytes = rgba.len() as u64;
            std::hint::black_box(rgba[0]);
        }
        engine_2k.commit_mixing_tray_stroke();
        let total_ms = start.elapsed().as_secs_f64() * 1000.0;
        let tray_dim = WatercolorEngine::mixing_tray_dimension();
        metrics.push(BenchMetric {
            name: "mixing_tray_mix_and_render_20f",
            canvas: "672x672",
            iterations: iters,
            total_ms: round3(total_ms),
            per_iter_ms: round3(total_ms / iters as f64),
            output_bytes: Some(last_bytes),
            undo_ram_mib: None,
            notes: Some(format!(
                "Precomputed {tray_dim}x{tray_dim} porcelain stroke + render_mixing_tray_rgba8"
            )),
        });
    }

    // 8. 2K `.avpp` save/load + PNG 8-bit Display P3 baseline
    {
        engine_2k.set_tool(ToolKind::WatercolorMop);
        engine_2k.set_pigment(PigmentId::PhthaloBlue);
        engine_2k.set_brush_size(120.0);
        engine_2k.set_brush_water(0.75);
        engine_2k.set_brush_load(0.85);
        let mut samples = Vec::new();
        for i in 0..=16 {
            let u = i as f32 / 16.0;
            samples.push(StrokeSample {
                x: 360.0 + u * 1320.0,
                y: 1024.0,
                pressure: 0.82,
                altitude: 1.15,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: 12.0 + i as f64 * 0.01,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == 16 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        engine_2k.push_stroke_samples(&samples);
        engine_2k.tick_and_render(1.0 / 60.0)?;
        engine_2k.dry_instantly();
        engine_2k.tick_and_render(1.0 / 60.0)?;

        let avpp_path = tmp.path().join("bench_2k.avpp");
        let start = Instant::now();
        engine_2k.save_avpp(&avpp_path)?;
        let save_ms = start.elapsed().as_secs_f64() * 1000.0;
        let avpp_bytes = fs::metadata(&avpp_path)?.len();
        metrics.push(BenchMetric {
            name: "avpp_save_2k",
            canvas: "2048x2048",
            iterations: 1,
            total_ms: round3(save_ms),
            per_iter_ms: round3(save_ms),
            output_bytes: Some(avpp_bytes),
            undo_ram_mib: None,
            notes: Some("Painted 2K document atomic ZIP-STORE + parallel LZ4".to_string()),
        });

        let start = Instant::now();
        engine_2k.load_avpp(&avpp_path)?;
        let load_ms = start.elapsed().as_secs_f64() * 1000.0;
        metrics.push(BenchMetric {
            name: "avpp_load_2k",
            canvas: "2048x2048",
            iterations: 1,
            total_ms: round3(load_ms),
            per_iter_ms: round3(load_ms),
            output_bytes: Some(avpp_bytes),
            undo_ram_mib: None,
            notes: Some("Painted 2K document parallel LZ4 reload".to_string()),
        });

        let png_path = tmp.path().join("bench_2k_p3.png");
        let start = Instant::now();
        engine_2k.export_image(&png_path, ExportFormat::Png8DisplayP3)?;
        let png_ms = start.elapsed().as_secs_f64() * 1000.0;
        let png_bytes = fs::metadata(&png_path)?.len();
        metrics.push(BenchMetric {
            name: "export_2k_png8_display_p3",
            canvas: "2048x2048",
            iterations: 1,
            total_ms: round3(png_ms),
            per_iter_ms: round3(png_ms),
            output_bytes: Some(png_bytes),
            undo_ram_mib: None,
            notes: Some("2K PNG 8-bit Display P3 + ICC baseline".to_string()),
        });
    }

    let report = BenchReport {
        benchmark: "round2_bench",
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
            "=== AVeryPersonalPainter · round2_bench ({}) ===",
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
