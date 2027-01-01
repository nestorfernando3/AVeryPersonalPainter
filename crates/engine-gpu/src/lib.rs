//! wgpu v31 engine runtime, multi-layer independent wet layers (ADR-0003),
//! polymorphic `MediumModule` / `LayerMedium` architecture (ADR-0005),
//! 16-slot watercolor & insoluble graphite/eraser, 672x672 GPU ceramic mixing tray,
//! true 3-level sparse spectral Display P3 compositor, CoW LZ4 undo/redo, physical sampling,
//! `.avpp` persistence, Display P3 / sRGB export, and 60–120 fps viewport presenter.

#![cfg_attr(not(test), deny(clippy::unwrap_used))]

mod compositor;
pub mod document;
mod engine;
pub mod export;
mod fast_deflate;
mod gpu_context;
pub mod history;
pub mod layer_stack;
mod psd;
pub mod snapshot;
mod stroke_undo;
mod viewport;

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use engine_core::{
    BrushConfig, CanvasSizePreset, ColorP3, CustomPigmentEntry, EngineTelemetry, PigmentCatalog,
    PigmentSetKind, StudioTheme, SupportKind, ViewportSafeInsets,
};
use engine_media::{CeramicMixingTray, SupportGpuResources, WatercolorPipelines};
use engine_stroke::{FootprintDab, StrokePipeline, StrokeSymmetry};
use glam::Vec2;
use thiserror::Error;

pub use engine::{timelapse_frame_name, RegionEdit, TimelapseReport};
pub use engine_core::OpticalDescriptor;
pub use engine_media::{LayerMedium, MediumKind, MediumModule};
pub use export::OraExportReport;
pub(crate) use gpu_context::read_buffer_blocking;
pub use gpu_context::GpuPassTimings;

use crate::compositor::SpectralCompositor;
use crate::engine::{
    BrushPreviewScratch, LayerState, OffscreenRgba8Scratch, RecipePreviewCacheKey,
};
use crate::gpu_context::GpuContext;
use crate::history::UndoHistory;
use crate::layer_stack::LayerStack;
use crate::snapshot::StructuralStateSnapshot;
use crate::stroke_undo::StrokeUndoRecorder;
use crate::viewport::ViewportRenderer;

/// Display visualization mode for the canvas viewport.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum RenderMode {
    /// Natural studio paper + oblique lighting + wet specular sheen.
    #[default]
    StudioPaper = 0,
    /// On-demand auxiliary moisture heat/overlay map.
    MoistureMap = 1,
}

impl RenderMode {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::MoistureMap,
            _ => Self::StudioPaper,
        }
    }
}

/// Target display color space for viewport presentation.
#[repr(u32)]
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum DisplayColorSpace {
    /// Wide-gamut Apple Display P3 output (matches Display P3 `CAMetalLayer` surfaces).
    #[default]
    DisplayP3 = 0,
    /// Standard sRGB / Rec.709 display output (converts Linear Display P3 -> Linear sRGB and
    /// clamps to prevent oversaturation on non-P3 displays).
    Srgb = 1,
}

impl DisplayColorSpace {
    pub fn from_u32(v: u32) -> Self {
        match v {
            1 => Self::Srgb,
            _ => Self::DisplayP3,
        }
    }
}

/// Default soft VRAM residency budget for inactive GPU layers (512 MiB — safe on 8 GB unified-memory Macs).
pub const DEFAULT_INACTIVE_LAYER_VRAM_BUDGET_BYTES: u64 = 512 * 1024 * 1024;
/// Default memory-aware total VRAM budget ceiling for layer creation (3 GiB).
pub const DEFAULT_MAX_TOTAL_VRAM_BUDGET_BYTES: u64 = 3 * 1024 * 1024 * 1024;

/// Camera transform for smooth 60–120 fps pan, zoom, free rotation, horizontal flip,
/// and optional safe margins for floating studio chrome.
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct ViewportTransform {
    pub pan_x: f32,
    pub pan_y: f32,
    pub zoom: f32,
    pub rotation_rad: f32,
    pub flip_x: bool,
    pub safe_insets: ViewportSafeInsets,
}

impl Default for ViewportTransform {
    fn default() -> Self {
        Self {
            pan_x: 0.0,
            pan_y: 0.0,
            zoom: 1.0,
            rotation_rad: 0.0,
            flip_x: false,
            safe_insets: ViewportSafeInsets::default(),
        }
    }
}

impl ViewportTransform {
    /// Exact screen-to-canvas inverse transform matching `viewport.wgsl` and macOS `CanvasNSView`.
    pub fn screen_to_canvas(self, screen_px: Vec2, view_size: Vec2, canvas_size: Vec2) -> Vec2 {
        let insets = self.safe_insets.sanitized();
        let safe_w = (view_size.x - insets.left - insets.right).max(64.0);
        let safe_h = (view_size.y - insets.top - insets.bottom).max(64.0);
        let safe_center = Vec2::new(insets.left + safe_w * 0.5, insets.top + safe_h * 0.5);
        let fit_scale =
            0.90 * (safe_w / canvas_size.x.max(1.0)).min(safe_h / canvas_size.y.max(1.0));
        let eff_scale = (fit_scale * self.zoom.max(0.05)).max(1e-4);
        let mut d = (screen_px - safe_center) / eff_scale;
        if self.flip_x {
            d.x = -d.x;
        }
        let (s, c) = self.rotation_rad.sin_cos();
        let r = Vec2::new(d.x * c + d.y * s, -d.x * s + d.y * c);
        canvas_size * 0.5 + r - Vec2::new(self.pan_x, self.pan_y)
    }

    /// Exact physical canvas-to-screen scale factor matching `viewport.wgsl` (`eff_scale`).
    pub fn effective_scale_physical(
        self,
        view_size_px: Vec2,
        canvas_size: Vec2,
        scale_factor: f32,
    ) -> f32 {
        let sf = scale_factor.max(1.0);
        let insets = self.safe_insets.sanitized();
        let safe_w = (view_size_px.x - (insets.left + insets.right) * sf).max(64.0);
        let safe_h = (view_size_px.y - (insets.top + insets.bottom) * sf).max(64.0);
        let fit_scale =
            0.90 * (safe_w / canvas_size.x.max(1.0)).min(safe_h / canvas_size.y.max(1.0));
        (fit_scale * self.zoom.max(0.05)).max(1e-4)
    }
}

/// Initialization configuration for [`WatercolorEngine`].
#[derive(Copy, Clone, Debug, PartialEq)]
pub struct EngineConfig {
    pub canvas_preset: CanvasSizePreset,
    pub surface_width: u32,
    pub surface_height: u32,
    pub scale_factor: f32,
    pub paper_seed: u64,
}

impl Default for EngineConfig {
    fn default() -> Self {
        Self {
            canvas_preset: CanvasSizePreset::Canvas2K,
            surface_width: 1440,
            surface_height: 900,
            scale_factor: 2.0,
            paper_seed: 0x51A7_E90D,
        }
    }
}

/// Errors returned by GPU initialization or rendering.
#[derive(Debug, Error)]
pub enum EngineError {
    #[error("no compatible wgpu adapter found")]
    NoAdapter,
    #[error("failed to request wgpu device: {0}")]
    RequestDevice(#[from] wgpu::RequestDeviceError),
    #[error("failed to create wgpu surface: {0}")]
    CreateSurface(#[from] wgpu::CreateSurfaceError),
    #[error("invalid null CAMetalLayer pointer")]
    NullLayerPointer,
    #[error("failed to read back rendered frame: {0}")]
    Readback(String),
    #[error("document or image I/O error: {0}")]
    Io(String),
}

/// Main GPU watercolor & mixed-media studio engine (wgpu v31 sparse storage pools,
/// polymorphic `MediumModule` / `LayerMedium` layers, 16-slot WGSL hybrid solver,
/// insoluble graphite/eraser, independent wet layers with 3-level sparse spectral Display P3
/// cache, 672x672 ceramic mixing tray, CoW LZ4 undo/redo, physical sampling, `.avpp` I/O,
/// and 60–120 fps viewport).
pub struct WatercolorEngine {
    pub(crate) config: EngineConfig,
    pub(crate) brush: BrushConfig,
    pub(crate) viewport: ViewportTransform,
    pub(crate) render_mode: RenderMode,
    pub(crate) studio_theme: StudioTheme,
    pub(crate) display_color_space: DisplayColorSpace,
    pub(crate) stroke_pipeline: StrokePipeline,
    pub(crate) pending_dabs: Vec<FootprintDab>,
    pub(crate) gravity: Vec2,
    pub(crate) symmetry: StrokeSymmetry,
    pub(crate) drying_paused: bool,
    pub(crate) drying_speed: f32,
    pub(crate) support_kind: SupportKind,
    pub(crate) support_warmth: f32,
    pub(crate) pigment_set: PigmentSetKind,
    pub(crate) catalog: PigmentCatalog,
    pub(crate) custom_pigments: [Option<CustomPigmentEntry>; 2],
    pub(crate) telemetry: EngineTelemetry,

    // wgpu v31 runtime & shared resources
    pub(crate) gpu: GpuContext,
    pub(crate) support_gpu: Arc<SupportGpuResources>,
    pub(crate) support_cache: HashMap<(SupportKind, u64), Arc<SupportGpuResources>>,
    pub(crate) pigment_uniform_buffer: Arc<wgpu::Buffer>,
    pub(crate) pipelines: Arc<WatercolorPipelines>,
    pub(crate) preview_scratch: std::cell::RefCell<Option<BrushPreviewScratch>>,
    pub(crate) support_state_gen: u64,
    pub(crate) custom_pigment_gen: u64,
    pub(crate) cached_recipe_preview_key: RecipePreviewCacheKey,
    pub(crate) cached_recipe_preview_p3: ColorP3,

    // Multi-layer stack (bottom = 0 .. top = len-1), guaranteed non-empty (ADR-0003)
    pub(crate) layers: LayerStack<LayerState>,
    pub(crate) next_layer_id: u64,
    pub(crate) layer_lru_epoch: u64,
    pub(crate) inactive_layer_vram_budget_bytes: u64,
    pub(crate) max_vram_budget_bytes: u64,
    pub(crate) layer_eviction_count: u64,
    pub(crate) layer_page_in_count: u64,

    // Live ceramic mixing tray (lazily allocated on first tray use; dirty-tracked readback cache)
    // & non-blocking CoW LZ4 Undo/Redo
    pub(crate) mixing_tray: Option<CeramicMixingTray>,
    pub(crate) tray_render_dirty: bool,
    pub(crate) cached_tray_rgba8: Option<Vec<u8>>,
    pub(crate) tray_snapshot_dirty: bool,
    pub(crate) cached_tray_lz4: Option<Arc<[u8]>>,
    pub(crate) cached_tray_snapshot: Option<Arc<crate::snapshot::MixingTraySnapshot>>,
    pub(crate) tray_render_readback_count: u64,
    pub(crate) tray_snapshot_readback_count: u64,
    pub(crate) pending_tray_undo: Option<StructuralStateSnapshot>,
    pub(crate) undo_history: UndoHistory,
    pub(crate) stroke_undo: StrokeUndoRecorder,
    /// Per-layer tiles holding real wet/settled pigment (excluding pure clear water from
    /// `wet_entire_support`). Used to capture pigmented washes of any size (`> 64` active tiles)
    /// without bloating 4K pre-wetted brushstroke undo deltas with unpainted clear-water tiles.
    pub(crate) wet_pigment_tiles: HashMap<u64, HashSet<u32>>,

    pub(crate) compositor: SpectralCompositor,
    pub(crate) viewport_renderer: ViewportRenderer,
    pub(crate) offscreen_rgba8_scratch: Option<OffscreenRgba8Scratch>,
    /// True whenever the swapchain presentation needs to redraw (`tick_and_render` idle gate).
    pub(crate) surface_dirty: bool,
    pub(crate) sim_accumulator: f32,
    /// Coalescing key `(label, layer id, time)` of the last layer-property undo step.
    pub(crate) last_layer_props_undo: Option<(&'static str, u64, std::time::Instant)>,
    /// Coalescing key `(support_kind, time)` of the last paper-warmth slider undo step.
    pub(crate) last_support_undo: Option<(SupportKind, std::time::Instant)>,
    pub(crate) ema_fps: f32,
    pub(crate) ema_frame_ms: f32,
}

impl WatercolorEngine {
    /// Read-only access to an active custom pigment slot (`14` or `15`), if defined on the current document.
    pub fn custom_pigment_entry(&self, slot: usize) -> Option<&CustomPigmentEntry> {
        let idx = slot.checked_sub(14)?;
        self.custom_pigments.get(idx).and_then(Option::as_ref)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn viewport_transform_roundtrip_alignment() {
        let view = Vec2::new(1440.0, 900.0);
        let canvas = Vec2::new(2048.0, 2048.0);
        let vt = ViewportTransform::default();
        let center = vt.screen_to_canvas(view * 0.5, view, canvas);
        assert!((center.x - 1024.0).abs() < 1e-3);
        assert!((center.y - 1024.0).abs() < 1e-3);

        let vt_flip = ViewportTransform {
            pan_x: 100.0,
            pan_y: -50.0,
            zoom: 2.0,
            rotation_rad: core::f32::consts::FRAC_PI_2,
            flip_x: true,
            safe_insets: ViewportSafeInsets::default(),
        };
        let c2 = vt_flip.screen_to_canvas(view * 0.5, view, canvas);
        assert!((c2.x - (1024.0 - 100.0)).abs() < 1e-3);
        assert!((c2.y - (1024.0 + 50.0)).abs() < 1e-3);
    }
}
