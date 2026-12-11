//! Metadata-only undo for layer properties (opacity, visibility, lock, blend mode, name),
//! including coalescing of a continuous opacity slider drag into a single step.

use engine_core::LayerBlendMode;
use engine_gpu::{EngineConfig, WatercolorEngine};

fn engine() -> WatercolorEngine {
    WatercolorEngine::new_headless(EngineConfig::default()).expect("headless GPU init")
}

#[test]
fn opacity_slider_drag_coalesces_into_one_undo_step() {
    let mut e = engine();
    let idx = e.add_layer("Veladura");
    let baseline = e.layer_info(idx).expect("layer").opacity;

    for step in 1..=20 {
        e.set_layer_opacity(idx, 1.0 - step as f32 * 0.03);
    }
    let dragged = e.layer_info(idx).expect("layer").opacity;
    assert!((dragged - 0.4).abs() < 1e-3);

    assert!(e.undo(), "one undo step for the whole drag");
    let restored = e.layer_info(idx).expect("layer").opacity;
    assert!(
        (restored - baseline).abs() < 1e-4,
        "restored={restored} baseline={baseline}"
    );

    assert!(e.redo());
    assert!((e.layer_info(idx).expect("layer").opacity - dragged).abs() < 1e-4);
}

#[test]
fn visibility_lock_blend_and_rename_are_undoable() {
    let mut e = engine();
    let idx = e.add_layer("Cielo");

    e.set_layer_visibility(idx, false);
    e.set_layer_locked(idx, true);
    assert!(e.set_layer_blend_mode(idx, LayerBlendMode::MultiplyGlaze));
    e.rename_layer(idx, "Cielo tormenta");

    let info = e.layer_info(idx).expect("layer");
    assert!(!info.visible && info.locked);
    assert_eq!(info.blend_mode, LayerBlendMode::MultiplyGlaze);
    assert_eq!(info.name, "Cielo tormenta");

    assert!(e.undo());
    assert_eq!(e.layer_info(idx).expect("layer").name, "Cielo");
    assert!(e.undo());
    assert_ne!(
        e.layer_info(idx).expect("layer").blend_mode,
        LayerBlendMode::MultiplyGlaze
    );
    assert!(e.undo());
    assert!(!e.layer_info(idx).expect("layer").locked);
    assert!(e.undo());
    assert!(e.layer_info(idx).expect("layer").visible);

    // Undoing past the property steps reaches the add-layer step.
    assert!(e.undo());
    assert_eq!(e.layer_count(), 1);
}

#[test]
fn no_op_property_changes_do_not_create_undo_steps() {
    let mut e = engine();
    let idx = e.add_layer("Fondo");
    e.set_layer_visibility(idx, true);
    e.set_layer_locked(idx, false);
    e.rename_layer(idx, "  ");
    e.rename_layer(idx, "Fondo");
    // Only the add-layer step exists.
    assert!(e.undo());
    assert_eq!(e.layer_count(), 1);
    assert!(!e.can_undo());
}
