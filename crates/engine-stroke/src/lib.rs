//! CPU stroke processing pipeline:
//! - 1€ Filter adaptive smoothing (position, pressure, altitude, azimuth)
//! - Smooth mode with circular angular mean for azimuth / barrel_rotation
//! - `kurbo` Centripetal Catmull-Rom resampled by arc length
//! - `BrushTipEmitter` producing GPU-ready deformable footprint dabs

use bytemuck::{Pod, Zeroable};
use engine_core::{BrushConfig, ToolKind};

/// Phase of an incoming stylus/mouse sample.
#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum StrokePhase {
    #[default]
    Down = 0,
    Move = 1,
    Up = 2,
    Hover = 3,
    Cancel = 4,
}

impl StrokePhase {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Down,
            1 => Self::Move,
            2 => Self::Up,
            3 => Self::Hover,
            _ => Self::Cancel,
        }
    }
}

/// Physical pointer device class reported by AppKit.
#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum PointerKind {
    #[default]
    Pen = 0,
    Eraser = 1,
    Mouse = 2,
    Trackpad = 3,
}

impl PointerKind {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Pen,
            1 => Self::Eraser,
            2 => Self::Mouse,
            _ => Self::Trackpad,
        }
    }
}

/// Normalized input sample in canvas coordinates (mirrors `StrokeSampleC`).
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct StrokeSample {
    pub x: f32,
    pub y: f32,
    pub pressure: f32,
    pub altitude: f32,
    pub azimuth: f32,
    pub barrel_rotation: f32,
    pub time_sec: f64,
    pub phase: StrokePhase,
    pub pointer_kind: PointerKind,
    pub buttons_mask: u16,
}

/// Two discrete v1 stabilization modes (Issue #13).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum StabilizationMode {
    /// Direct mode: low-latency adaptive 1€ Filter.
    #[default]
    DirectOneEuro = 0,
    /// Smooth mode: sliding window with circular angular mean + Centripetal Catmull-Rom.
    SmoothCircular = 1,
}

impl StabilizationMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::SmoothCircular,
            _ => Self::DirectOneEuro,
        }
    }
}

/// Three global pressure curve presets (Issue #13).
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum PressureCurvePreset {
    Soft = 0,
    #[default]
    Balanced = 1,
    Firm = 2,
}

impl PressureCurvePreset {
    pub fn from_u32(v: u32) -> Self {
        match v {
            0 => Self::Soft,
            2 => Self::Firm,
            _ => Self::Balanced,
        }
    }
}

/// Monotone pressure transfer curve with anti-ghosting deadzone.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct PressureCurve {
    pub preset: PressureCurvePreset,
    pub deadzone: f32,
}

impl Default for PressureCurve {
    fn default() -> Self {
        Self {
            preset: PressureCurvePreset::Balanced,
            deadzone: 0.02,
        }
    }
}

impl PressureCurve {
    pub fn new(preset: PressureCurvePreset) -> Self {
        Self {
            preset,
            deadzone: 0.02,
        }
    }

    pub fn eval(&self, raw: f32) -> f32 {
        let p = raw.clamp(0.0, 1.0);
        if p <= self.deadzone {
            return 0.0;
        }
        let norm = ((p - self.deadzone) / (1.0 - self.deadzone)).clamp(0.0, 1.0);
        match self.preset {
            PressureCurvePreset::Soft => norm.powf(0.72),
            PressureCurvePreset::Balanced => norm,
            PressureCurvePreset::Firm => norm.powf(1.42),
        }
    }
}

/// GPU-ready deformable brush footprint dab (64 bytes, 16-byte aligned).
#[repr(C)]
#[derive(Copy, Clone, Debug, PartialEq, Pod, Zeroable)]
pub struct FootprintDab {
    pub pos: [f32; 2],
    pub vel: [f32; 2],
    pub radius_major: f32,
    pub radius_minor: f32,
    pub angle_rad: f32,
    pub pressure: f32,
    pub water_amount: f32,
    pub pigment_load: f32,
    pub pigment_slot: u32,
    pub tool_kind: u32,
    /// Bit 0 = stroke start (reload reservoir), Bit 1 = stroke end, Bit 2 = lifting/eraser.
    pub flags: u32,
    pub tilt_factor: f32,
    pub bristle_seed: f32,
    pub _pad: f32,
}

pub const DAB_FLAG_STROKE_START: u32 = 1 << 0;
pub const DAB_FLAG_STROKE_END: u32 = 1 << 1;
pub const DAB_FLAG_LIFTING: u32 = 1 << 2;

/// Configuration for the CPU stroke pipeline.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct StrokePipelineConfig {
    pub stabilization: StabilizationMode,
    pub pressure_preset: PressureCurvePreset,
    /// Arc-length spacing as fraction of nominal brush radius (e.g. `0.18`).
    pub dab_spacing_ratio: f32,
}

impl Default for StrokePipelineConfig {
    fn default() -> Self {
        Self {
            stabilization: StabilizationMode::DirectOneEuro,
            pressure_preset: PressureCurvePreset::Balanced,
            dab_spacing_ratio: 0.18,
        }
    }
}

/// Stateful CPU stroke pipeline (Phase 1 baseline contract; Worker A implements
/// full 1€ Filter, circular angular mean, `kurbo` Centripetal Catmull-Rom,
/// and deformable `BrushTipEmitter`).
#[derive(Clone, Debug)]
pub struct StrokePipeline {
    config: StrokePipelineConfig,
    pressure_curve: PressureCurve,
    last_pos: Option<[f32; 2]>,
    last_time: f64,
    dab_index: u32,
}

impl StrokePipeline {
    pub fn new(config: StrokePipelineConfig) -> Self {
        Self {
            pressure_curve: PressureCurve::new(config.pressure_preset),
            config,
            last_pos: None,
            last_time: 0.0,
            dab_index: 0,
        }
    }

    pub fn config(&self) -> StrokePipelineConfig {
        self.config
    }

    pub fn set_stabilization(&mut self, mode: StabilizationMode) {
        self.config.stabilization = mode;
    }

    pub fn set_pressure_preset(&mut self, preset: PressureCurvePreset) {
        self.config.pressure_preset = preset;
        self.pressure_curve = PressureCurve::new(preset);
    }

    pub fn reset(&mut self) {
        self.last_pos = None;
        self.last_time = 0.0;
        self.dab_index = 0;
    }

    /// Process a batch of input samples into arc-length resampled brush dabs.
    pub fn process_samples(
        &mut self,
        samples: &[StrokeSample],
        brush: &BrushConfig,
        out_dabs: &mut Vec<FootprintDab>,
    ) {
        for sample in samples {
            if matches!(sample.phase, StrokePhase::Hover | StrokePhase::Cancel) {
                if sample.phase == StrokePhase::Cancel {
                    self.reset();
                }
                continue;
            }

            let is_start = sample.phase == StrokePhase::Down;
            let is_end = sample.phase == StrokePhase::Up;
            let is_eraser = sample.pointer_kind == PointerKind::Eraser;
            let effective_tool = if is_eraser {
                ToolKind::AbsorbentSponge
            } else {
                brush.tool
            };

            let p = if matches!(
                sample.pointer_kind,
                PointerKind::Mouse | PointerKind::Trackpad
            ) {
                0.75
            } else {
                self.pressure_curve.eval(sample.pressure).max(0.05)
            };

            let base_radius = (brush.size_px * 0.5).max(2.0) * (0.35 + 0.65 * p);
            let tilt_factor =
                (1.0 - (sample.altitude / core::f32::consts::FRAC_PI_2)).clamp(0.0, 1.0);
            let radius_major = base_radius * (1.0 + 0.45 * tilt_factor);
            let radius_minor = base_radius * (1.0 - 0.18 * tilt_factor).max(0.4);
            let spacing = (base_radius * self.config.dab_spacing_ratio).max(1.5);

            let curr = [sample.x, sample.y];
            let prev = if is_start {
                self.last_pos = Some(curr);
                self.last_time = sample.time_sec;
                curr
            } else {
                self.last_pos.unwrap_or(curr)
            };

            let dx = curr[0] - prev[0];
            let dy = curr[1] - prev[1];
            let dist = (dx * dx + dy * dy).sqrt();
            let dt = (sample.time_sec - self.last_time).max(1e-4) as f32;
            let vel = [dx / dt, dy / dt];
            let steps = ((dist / spacing).ceil() as u32).max(1);

            for step in 0..steps {
                let t = if steps == 1 {
                    1.0
                } else {
                    (step + 1) as f32 / steps as f32
                };
                let mut flags = 0u32;
                if is_start && step == 0 {
                    flags |= DAB_FLAG_STROKE_START;
                }
                if is_end && step + 1 == steps {
                    flags |= DAB_FLAG_STROKE_END;
                }
                if effective_tool == ToolKind::AbsorbentSponge {
                    flags |= DAB_FLAG_LIFTING;
                }
                let water_amount = match effective_tool {
                    ToolKind::WatercolorRound => brush.water,
                    ToolKind::WaterBrush => brush.water.max(0.45),
                    ToolKind::AbsorbentSponge => 0.0,
                };
                let pigment_load = match effective_tool {
                    ToolKind::WatercolorRound => brush.load,
                    ToolKind::WaterBrush | ToolKind::AbsorbentSponge => 0.0,
                };

                self.dab_index = self.dab_index.wrapping_add(1);
                out_dabs.push(FootprintDab {
                    pos: [prev[0] + dx * t, prev[1] + dy * t],
                    vel,
                    radius_major,
                    radius_minor,
                    angle_rad: sample.azimuth,
                    pressure: p,
                    water_amount,
                    pigment_load,
                    pigment_slot: brush.pigment.as_index() as u32,
                    tool_kind: effective_tool as u32,
                    flags,
                    tilt_factor,
                    bristle_seed: (self.dab_index as f32) * 0.618_034,
                    _pad: 0.0,
                });
            }

            if is_end {
                self.reset();
            } else {
                self.last_pos = Some(curr);
                self.last_time = sample.time_sec;
            }
        }
    }
}
