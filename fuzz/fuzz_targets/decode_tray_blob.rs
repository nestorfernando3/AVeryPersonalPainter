#![no_main]

use std::io::{Cursor, Write};
use std::path::PathBuf;
use std::sync::OnceLock;

use engine_core::{
    CanvasSizePreset, LayerBlendMode, LayerInfo, LayerWetState, PigmentSetKind, SupportKind,
};
use engine_gpu::document::{
    encode_png_rgba8_display_p3, load_avpp_for_engine, AVPP_SCHEMA_VERSION,
};
use engine_gpu::snapshot::DocumentManifest;
use engine_media::mixing_tray::CeramicMixingTray;
use libfuzzer_sys::fuzz_target;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

struct TrayFuzzShell {
    manifest_json: Vec<u8>,
    preview_png: Vec<u8>,
    temp_path: PathBuf,
}

fn tray_shell() -> &'static TrayFuzzShell {
    static SHELL: OnceLock<TrayFuzzShell> = OnceLock::new();
    SHELL.get_or_init(|| {
        let manifest = DocumentManifest {
            schema_version: AVPP_SCHEMA_VERSION,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: CanvasSizePreset::Canvas2K,
            width: 2048,
            height: 2048,
            px_per_mm: CanvasSizePreset::Canvas2K.px_per_mm(),
            support_kind: SupportKind::ColdPressCotton,
            support_warmth: 0.35,
            support_seed: 0x51A7_E90D,
            pigment_set: PigmentSetKind::Classic14,
            custom_pigments: Vec::new(),
            active_layer_index: 0,
            layers: vec![LayerInfo {
                id: 1,
                name: "Fuzz".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: false,
                has_mask: false,
                blend_mode: LayerBlendMode::Normal,
            }],
        };
        let manifest_json = serde_json::to_vec(&manifest).expect("manifest json");
        let preview_png =
            encode_png_rgba8_display_p3(1, 1, &[240, 235, 228, 255]).expect("1x1 png");
        let temp_path =
            std::env::temp_dir().join(format!("avpp_libfuzzer_tray_{}.avpp", std::process::id()));
        TrayFuzzShell {
            manifest_json,
            preview_png,
            temp_path,
        }
    })
}

fuzz_target!(|data: &[u8]| {
    // 1. Direct ceramic mixing tray LZ4 snapshot decoder (native 672x672 + legacy 512x512).
    let _ = CeramicMixingTray::decode_lz4_snapshot(data);

    // 2. Binary `AVPM` tray container parser inside `.avpp` (`decode_mixing_tray_blob`).
    let shell = tray_shell();
    let mut cursor = Cursor::new(Vec::with_capacity(
        shell.manifest_json.len() + shell.preview_png.len() + data.len() + 512,
    ));
    {
        let mut zip = ZipWriter::new(&mut cursor);
        let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        if zip.start_file("manifest.json", opts).is_err()
            || zip.write_all(&shell.manifest_json).is_err()
            || zip.start_file("preview.png", opts).is_err()
            || zip.write_all(&shell.preview_png).is_err()
            || zip.start_file("palette/mixing_tray.lz4", opts).is_err()
            || zip.write_all(data).is_err()
            || zip.finish().is_err()
        {
            return;
        }
    }
    if std::fs::write(&shell.temp_path, cursor.into_inner()).is_ok() {
        let _ = load_avpp_for_engine(&shell.temp_path);
    }
});
