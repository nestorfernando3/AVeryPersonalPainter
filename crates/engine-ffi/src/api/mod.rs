//! Modular `extern "C"` FFI entry points grouped by subsystem.

pub mod brush;
pub mod document;
pub mod layers;
pub mod lifecycle;
pub mod query;
pub mod region;
pub mod stroke;
pub mod tray;
pub mod viewport;

pub use brush::*;
pub use document::*;
pub use layers::*;
pub use lifecycle::*;
pub use query::*;
pub use region::*;
pub use stroke::*;
pub use tray::*;
pub use viewport::*;
