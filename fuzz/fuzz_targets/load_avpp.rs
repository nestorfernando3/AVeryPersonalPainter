#![no_main]

use std::path::PathBuf;
use std::sync::OnceLock;

use engine_gpu::document::{
    load_avpp_for_engine, load_avpp_with_budgets, ArchiveBudgets, MAX_LAYERS,
};
use engine_gpu::history::decompress_tile_delta_checked;
use engine_gpu::snapshot::CompressedTilePayload;
use engine_media::mixing_tray::CeramicMixingTray;
use libfuzzer_sys::fuzz_target;

fn fuzz_temp_path() -> &'static PathBuf {
    static PATH: OnceLock<PathBuf> = OnceLock::new();
    PATH.get_or_init(|| {
        std::env::temp_dir().join(format!("avpp_libfuzzer_load_{}.avpp", std::process::id()))
    })
}

fuzz_target!(|data: &[u8]| {
    let path = fuzz_temp_path();
    if std::fs::write(path, data).is_err() {
        return;
    }

    let budgets = ArchiveBudgets {
        max_layers: MAX_LAYERS,
        max_entries: 128,
        max_json_entry_bytes: 2 * 1024 * 1024,
        max_entry_bytes: 8 * 1024 * 1024,
        max_total_bytes: 16 * 1024 * 1024,
    };

    if let Ok(archive) = load_avpp_with_budgets(path, budgets) {
        let _ = CeramicMixingTray::decode_lz4_snapshot(&archive.mixing_tray.tray_lz4);
        for layer in &archive.layer_archives {
            for (&(_tile_idx, channel), lz4_bytes) in &layer.tiles {
                let payload = CompressedTilePayload {
                    lz4_bytes: Some(lz4_bytes.clone()),
                };
                let _ = decompress_tile_delta_checked(channel, &payload);
            }
        }
    }

    let _ = load_avpp_for_engine(path);
});
