#![no_main]

use std::io::{Cursor, Write};
use std::path::PathBuf;
use std::sync::OnceLock;

use engine_core::{
    CanvasSizePreset, LayerBlendMode, LayerInfo, LayerWetState, PigmentRecipe, PigmentSetKind,
    SupportKind,
};
use engine_gpu::document::{
    encode_png_rgba8_display_p3, load_avpp_for_engine, AVPP_SCHEMA_VERSION, AVPP_TRAY_MAGIC,
};
use engine_gpu::history::decompress_tile_delta_checked;
use engine_gpu::snapshot::{
    CompressedTilePayload, DocumentManifest, SnapshotChannel, MAX_SNAPSHOT_TILE_BYTES,
};
use engine_media::mixing_tray::MIXING_TRAY_SIZE;
use libfuzzer_sys::fuzz_target;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

struct StaticShell {
    manifest_json: Vec<u8>,
    preview_png: Vec<u8>,
    tray_blob: Vec<u8>,
    temp_path: PathBuf,
}

fn static_shell() -> &'static StaticShell {
    static SHELL: OnceLock<StaticShell> = OnceLock::new();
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
                has_paint: true,
                has_mask: false,
                blend_mode: LayerBlendMode::Normal,
            }],
        };
        let manifest_json = serde_json::to_vec(&manifest).expect("manifest json");
        let preview_png =
            encode_png_rgba8_display_p3(1, 1, &[240, 235, 228, 255]).expect("1x1 png");
        let tray_hdr = serde_json::to_vec(&serde_json::json!({
            "width": MIXING_TRAY_SIZE,
            "height": MIXING_TRAY_SIZE,
            "pigment_set": PigmentSetKind::Classic14,
            "active_recipe": PigmentRecipe::default()
        }))
        .expect("tray hdr");
        let mut tray_blob = Vec::with_capacity(16 + tray_hdr.len());
        tray_blob.extend_from_slice(&AVPP_TRAY_MAGIC);
        tray_blob.extend_from_slice(&1u32.to_le_bytes());
        tray_blob.extend_from_slice(&(tray_hdr.len() as u32).to_le_bytes());
        tray_blob.extend_from_slice(&0u32.to_le_bytes());
        tray_blob.extend_from_slice(&tray_hdr);

        let temp_path =
            std::env::temp_dir().join(format!("avpp_libfuzzer_tile_{}.avpp", std::process::id()));
        StaticShell {
            manifest_json,
            preview_png,
            tray_blob,
            temp_path,
        }
    })
}

const CHANNEL_SLUGS: [(&str, SnapshotChannel); 13] = [
    ("layers/1/tiles_dry_rt.lz4", SnapshotChannel::DryRt),
    ("layers/1/tiles_graphite.lz4", SnapshotChannel::Graphite),
    ("layers/1/tiles_fluid_half.lz4", SnapshotChannel::FluidHalf),
    ("layers/1/tiles_fluid_full.lz4", SnapshotChannel::FluidFull),
    ("layers/1/tiles_wet_bank_0.lz4", SnapshotChannel::WetBank(0)),
    ("layers/1/tiles_wet_bank_1.lz4", SnapshotChannel::WetBank(1)),
    ("layers/1/tiles_wet_bank_2.lz4", SnapshotChannel::WetBank(2)),
    ("layers/1/tiles_wet_bank_3.lz4", SnapshotChannel::WetBank(3)),
    (
        "layers/1/tiles_settled_bank_0.lz4",
        SnapshotChannel::SettledBank(0),
    ),
    (
        "layers/1/tiles_settled_bank_1.lz4",
        SnapshotChannel::SettledBank(1),
    ),
    (
        "layers/1/tiles_settled_bank_2.lz4",
        SnapshotChannel::SettledBank(2),
    ),
    (
        "layers/1/tiles_settled_bank_3.lz4",
        SnapshotChannel::SettledBank(3),
    ),
    ("layers/1/tiles_mask.lz4", SnapshotChannel::Mask),
];

fuzz_target!(|data: &[u8]| {
    // 1. Direct LZ4 tile payload decoder (`CompressedTilePayload` + checked channel validation).
    let (entry_name, channel) =
        CHANNEL_SLUGS[data.first().copied().unwrap_or(0) as usize % CHANNEL_SLUGS.len()];
    let payload = CompressedTilePayload {
        lz4_bytes: Some(data.to_vec()),
    };
    let _ = payload.decompress();
    let _ = payload.decompress_with_max_len(MAX_SNAPSHOT_TILE_BYTES);
    let _ = decompress_tile_delta_checked(channel, &payload);

    // 2. Binary `AVPT` tile-channel blob framing inside `.avpp` (`decode_tile_channel_blob`).
    let shell = static_shell();
    let mut cursor = Cursor::new(Vec::with_capacity(
        shell.manifest_json.len()
            + shell.preview_png.len()
            + shell.tray_blob.len()
            + data.len()
            + 512,
    ));
    {
        let mut zip = ZipWriter::new(&mut cursor);
        let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        if zip.start_file("manifest.json", opts).is_err()
            || zip.write_all(&shell.manifest_json).is_err()
            || zip.start_file("preview.png", opts).is_err()
            || zip.write_all(&shell.preview_png).is_err()
            || zip.start_file("palette/mixing_tray.lz4", opts).is_err()
            || zip.write_all(&shell.tray_blob).is_err()
            || zip.start_file(entry_name, opts).is_err()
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
