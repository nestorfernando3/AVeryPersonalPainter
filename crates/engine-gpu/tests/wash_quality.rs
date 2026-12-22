//! Pictorial regression tests: does a wash look like a wash?
//!
//! Mass conservation and stability tests all passed while every generous wash dried hollow, because
//! suspended pigment was swept out of the wettest areas. These tests measure what a painter sees:
//! even tone inside a flat wash, paint that stays inside the stroke, and a darker dried edge.

use engine_core::{CanvasSizePreset, PigmentId, SupportKind, ToolKind};
use engine_gpu::{EngineConfig, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

const N: usize = 2048;
/// Pixels averaged together so paper grain and granulation do not count as unevenness.
const BLOCK: usize = 16;

struct Sheet {
    engine: WatercolorEngine,
    blank: Vec<u8>,
    time_sec: f64,
}

impl Sheet {
    fn new() -> Self {
        let mut engine = WatercolorEngine::new_headless(EngineConfig {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 1.0,
            paper_seed: 7,
        })
        .expect("headless engine");
        engine.set_support(SupportKind::ColdPressCotton, 0.35);
        let blank = engine
            .render_to_rgba8_display_p3(N as u32, N as u32)
            .expect("blank paper");
        Self {
            engine,
            blank,
            time_sec: 0.0,
        }
    }

    fn frame(&mut self) {
        self.engine.tick_and_render(1.0 / 60.0).expect("frame");
        self.engine.wait_for_gpu_idle();
    }

    fn brush(&mut self, tool: ToolKind, size: f32, water: f32) {
        self.engine.set_tool(tool);
        self.engine.set_pigment(PigmentId::UltramarineBlue);
        self.engine.set_brush_size(size);
        self.engine.set_brush_water(water);
        self.engine.set_brush_load(0.5);
    }

    fn stroke(&mut self, points: &[[f32; 2]], samples: usize) {
        let segments = points.len() - 1;
        for i in 0..=samples {
            let u = i as f32 / samples as f32 * segments as f32;
            let k = (u as usize).min(segments - 1);
            let f = u - k as f32;
            self.time_sec += 1.0 / 240.0;
            self.engine.push_stroke_samples(&[StrokeSample {
                x: points[k][0] + (points[k + 1][0] - points[k][0]) * f,
                y: points[k][1] + (points[k + 1][1] - points[k][1]) * f,
                pressure: 0.8,
                altitude: 1.2,
                azimuth: 0.6,
                barrel_rotation: 0.0,
                time_sec: self.time_sec,
                phase: match i {
                    0 => StrokePhase::Down,
                    _ if i == samples => StrokePhase::Up,
                    _ => StrokePhase::Move,
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            }]);
            if i % 4 == 3 {
                self.frame();
            }
        }
    }

    /// Boustrophedon wash with overlapping passes, the way a flat wash is laid.
    fn wash(&mut self, x: f32, y: f32) {
        let mut points = Vec::new();
        for pass in 0..5 {
            let py = y + pass as f32 * 65.0;
            let (a, b) = if pass % 2 == 0 {
                (x, x + 330.0)
            } else {
                (x + 330.0, x)
            };
            points.extend([[a, py], [b, py]]);
        }
        self.stroke(&points, 600);
    }

    /// Let the paint move for `seconds`, dry it and return darkness in `0..=1` (red channel).
    fn dry(&mut self, seconds: usize) -> Vec<f32> {
        for _ in 0..seconds * 60 {
            self.frame();
        }
        self.engine.dry_instantly();
        let image = self
            .engine
            .render_to_rgba8_display_p3(N as u32, N as u32)
            .expect("dried painting");
        (0..N * N)
            .map(|i| 1.0 - image[i * 4] as f32 / self.blank[i * 4].max(1) as f32)
            .collect()
    }
}

fn mean(tone: &[f32], x: usize, y: usize, w: usize, h: usize) -> f32 {
    let sum: f32 = (y..y + h)
        .map(|row| tone[row * N + x..row * N + x + w].iter().sum::<f32>())
        .sum();
    sum / (w * h) as f32
}

#[test]
fn flat_wash_dries_even_and_without_holes() {
    let waters = [0.35, 0.65, 0.90];
    let mut sheet = Sheet::new();
    for (i, water) in waters.into_iter().enumerate() {
        sheet.brush(ToolKind::WatercolorMop, 130.0, water);
        sheet.wash(120.0 + i as f32 * 600.0, 200.0);
    }
    let tone = sheet.dry(12);
    for (i, water) in waters.into_iter().enumerate() {
        let (x0, y0) = (140 + i * 600, 220);
        let blocks: Vec<f32> = (0..13 * 18)
            .map(|b| {
                mean(
                    &tone,
                    x0 + (b % 18) * BLOCK,
                    y0 + (b / 18) * BLOCK,
                    BLOCK,
                    BLOCK,
                )
            })
            .collect();
        let avg = blocks.iter().sum::<f32>() / blocks.len() as f32;
        let sd =
            (blocks.iter().map(|b| (b - avg).powi(2)).sum::<f32>() / blocks.len() as f32).sqrt();
        let lightest = blocks.iter().copied().fold(f32::INFINITY, f32::min);
        println!(
            "water {water}: mean {avg:.2}, unevenness {:.3}, lightest/mean {:.2}",
            sd / avg,
            lightest / avg
        );
        assert!(
            avg > 0.3,
            "water {water}: the wash is almost invisible ({avg:.2})"
        );
        assert!(
            sd / avg < 0.16,
            "water {water}: blotchy wash, {:.0}% unevenness",
            100.0 * sd / avg
        );
        assert!(
            lightest / avg > 0.45,
            "water {water}: the wash has a hole ({:.0}% of the mean tone)",
            100.0 * lightest / avg
        );
    }
}

#[test]
fn wet_stroke_stays_in_place_and_dries_with_a_darker_edge() {
    let mut sheet = Sheet::new();
    let (y, radius) = (1000usize, 45usize);
    sheet.brush(ToolKind::WatercolorRound, 2.0 * radius as f32, 0.90);
    sheet.stroke(&[[400.0, y as f32], [1600.0, y as f32]], 480);
    let tone = sheet.dry(12);

    // Level board: nothing may run further than half a radius past the footprint.
    let reach = radius + radius / 2;
    let stray = (0..N)
        .filter(|row| row.abs_diff(y) > reach)
        .flat_map(|row| tone[row * N + 450..row * N + 1550].iter())
        .filter(|&&t| t > 0.15)
        .count();
    println!("stray pixels {stray}");
    assert!(stray < 40, "{stray} painted pixels ran out of the stroke");

    let rows: Vec<f32> = (y - reach..=y + reach)
        .map(|row| mean(&tone, 450, row, 1100, 1))
        .collect();
    let centre = mean(&tone, 450, y - 12, 1100, 24);
    let edge = rows.iter().copied().fold(0.0, f32::max);
    println!("edge {edge:.2} centre {centre:.2}");
    assert!(centre > 0.2, "the stroke dried hollow ({centre:.2})");
    assert!(
        edge > centre * 1.05,
        "no edge darkening: edge {edge:.2}, centre {centre:.2}"
    );
}
