//! Integration tests for `.avpp` ZIP `STORE` + LZ4 document round-trip, Display P3 / sRGB
//! PNG (8/16-bit + ICC) & JPEG (`jpeg-rusturbo` + ICC) image export, and ≥ 60-step CoW LZ4
//! undo/redo history (ADR-0006 & Issue #12).

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{Cursor, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use engine_core::{
    display_p3_icc_profile, linear_p3_to_oklch, upsample_p3_to_pigment_ks, CanvasSizePreset,
    ColorP3, CustomOpacityLevel, CustomPigmentEntry, ExportFormat, LayerInfo, LayerWetState,
    PigmentId, PigmentRecipe, PigmentSetKind, SupportKind,
};
use engine_gpu::document::{
    encode_png_rgba8_display_p3, export_linear_p3_image, gamut_map_linear_p3_to_linear_srgb_oklch,
    load_avpp, load_avpp_with_budgets, migrate_manifest, save_avpp_atomic, ArchiveBudgets,
    AVPP_SCHEMA_VERSION, AVPP_TILE_MAGIC, AVPP_TRAY_MAGIC, MAX_ARCHIVE_ENTRIES, MAX_LAYERS,
};
use engine_gpu::history::{
    build_tile_undo_delta, compress_tile_delta, decompress_tile_delta,
    decompress_tile_delta_checked, expected_raw_tile_bytes, UndoHistory, DEFAULT_UNDO_BUDGET_BYTES,
};
use engine_gpu::snapshot::{
    AvppArchiveData, DocumentManifest, LayerTileArchive, MixingTraySnapshot, SnapshotChannel,
    TileChannelKey,
};
use jpeg_rusturbo::decode::Decoder as JpegDecoder;
use jpeg_rusturbo::PixelFormat;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

static TEST_DIR_COUNTER: AtomicU64 = AtomicU64::new(0);

/// RAII temporary test directory cleaned up automatically on drop.
struct TempTestDir {
    path: PathBuf,
}

impl TempTestDir {
    fn new(prefix: &str) -> Self {
        let seq = TEST_DIR_COUNTER.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!(
            "avpp_doc_history_test_{prefix}_{}_{seq}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).expect("create temp test dir");
        Self { path: dir }
    }

    fn join(&self, name: &str) -> PathBuf {
        self.path.join(name)
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempTestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

fn synth_tile(channel: SnapshotChannel, seed: u32) -> Vec<u8> {
    let len = expected_raw_tile_bytes(channel);
    let mut raw = vec![0u8; len];
    let start = ((seed as usize * 131) % (len / 2)) & !7;
    let span = (len / 10).min(len - start);
    for (i, b) in raw[start..start + span].iter_mut().enumerate() {
        let h = seed
            .wrapping_mul(2_654_435_761)
            .wrapping_add((i as u32).wrapping_mul(374_761_393));
        *b = ((h >> 16) & 0xFF) as u8;
    }
    raw
}

fn build_rich_sample_archive() -> AvppArchiveData {
    let custom_color_a = ColorP3 {
        r: 0.92,
        g: 0.14,
        b: 0.48,
    };
    let (ka, sa) = upsample_p3_to_pigment_ks(custom_color_a, CustomOpacityLevel::Transparent);
    let custom_a = CustomPigmentEntry {
        slot: 14,
        name: "Rosa Quinacridona".to_string(),
        k: ka,
        s: sa,
        opacity: CustomOpacityLevel::Transparent,
        preview_p3: custom_color_a,
    };

    let custom_color_b = ColorP3 {
        r: 0.12,
        g: 0.68,
        b: 0.62,
    };
    let (kb, sb) = upsample_p3_to_pigment_ks(custom_color_b, CustomOpacityLevel::Opaque);
    let custom_b = CustomPigmentEntry {
        slot: 15,
        name: "Turquesa Cobalto".to_string(),
        k: kb,
        s: sb,
        opacity: CustomOpacityLevel::Opaque,
        preview_p3: custom_color_b,
    };

    let layers = vec![
        LayerInfo {
            id: 1,
            name: "Boceto Grafito".to_string(),
            visible: true,
            opacity: 0.85,
            locked: true,
            wet_state: LayerWetState::Dry,
            has_graphite: true,
            has_paint: false,
            has_mask: false,
            blend_mode: engine_core::LayerBlendMode::Normal,
        },
        LayerInfo {
            id: 2,
            name: "Aguada Cielo (Pausa)".to_string(),
            visible: true,
            opacity: 1.0,
            locked: false,
            wet_state: LayerWetState::WetPaused,
            has_graphite: false,
            has_paint: true,
            has_mask: false,
            blend_mode: engine_core::LayerBlendMode::MultiplyGlaze,
        },
        LayerInfo {
            id: 7,
            name: "Veladura Seca".to_string(),
            visible: false,
            opacity: 0.62,
            locked: false,
            wet_state: LayerWetState::Dry,
            has_graphite: false,
            has_paint: true,
            has_mask: false,
            blend_mode: engine_core::LayerBlendMode::ScreenLight,
        },
        LayerInfo {
            id: 12,
            name: "Capa Vacía".to_string(),
            visible: true,
            opacity: 1.0,
            locked: false,
            wet_state: LayerWetState::Dry,
            has_graphite: false,
            has_paint: false,
            has_mask: false,
            blend_mode: engine_core::LayerBlendMode::Normal,
        },
    ];

    let manifest = DocumentManifest {
        schema_version: AVPP_SCHEMA_VERSION,
        app_version: "0.2.0-beta.1".to_string(),
        canvas_preset: CanvasSizePreset::CanvasA4Landscape,
        width: 2880,
        height: 2048,
        px_per_mm: CanvasSizePreset::CanvasA4Landscape.px_per_mm(),
        support_kind: SupportKind::RoughCotton,
        support_warmth: 0.58,
        support_seed: 0xC077_095E_ED12_3456,
        pigment_set: PigmentSetKind::Classic14,
        custom_pigments: vec![custom_a, custom_b],
        active_layer_index: 1,
        layers: layers.clone(),
    };

    let preview_width = 32u32;
    let preview_height = 24u32;
    let mut preview_rgba8_p3 = Vec::with_capacity((preview_width * preview_height * 4) as usize);
    for y in 0..preview_height {
        for x in 0..preview_width {
            preview_rgba8_p3.extend_from_slice(&[
                (x * 8) as u8,
                (y * 10) as u8,
                ((x + y) * 4) as u8,
                255,
            ]);
        }
    }

    let mut recipe = PigmentRecipe::single(PigmentId::UltramarineBlue, 0.74, 0.66);
    recipe.slots[PigmentId::UltramarineBlue.as_index()] = 0.55;
    recipe.slots[PigmentId::IndianYellow.as_index()] = 0.30;
    recipe.slots[14] = 0.15;
    let tray_raw = vec![0x3Cu8; 512 * 16]; // representative ceramic mixing tray slice
    let mixing_tray = MixingTraySnapshot {
        width: 512,
        height: 512,
        pigment_set: PigmentSetKind::Classic14,
        active_recipe: recipe,
        tray_lz4: lz4_flex::compress_prepend_size(&tray_raw),
    };

    // Layer 1: dry graphite only
    let mut l1_tiles = BTreeMap::new();
    l1_tiles.insert(
        (5, SnapshotChannel::Graphite),
        lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::Graphite, 11)),
    );
    l1_tiles.insert(
        (42, SnapshotChannel::Graphite),
        lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::Graphite, 12)),
    );

    // Layer 2: wet paused watercolor with wet banks, fluid full/half, settled banks, and dry RT
    let mut l2_tiles = BTreeMap::new();
    for (tile_idx, seed) in [(0u32, 21u32), (17, 22), (255, 23)] {
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::DryRt),
            lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::DryRt, seed)),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::SettledBank(0)),
            lz4_flex::compress_prepend_size(&synth_tile(
                SnapshotChannel::SettledBank(0),
                seed + 10,
            )),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::SettledBank(3)),
            lz4_flex::compress_prepend_size(&synth_tile(
                SnapshotChannel::SettledBank(3),
                seed + 20,
            )),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::FluidHalf),
            lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::FluidHalf, seed + 30)),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::FluidFull),
            lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::FluidFull, seed + 40)),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::FluidWaterF32),
            lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::FluidWaterF32, seed + 45)),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::WetBank(0)),
            lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::WetBank(0), seed + 50)),
        );
        l2_tiles.insert(
            (tile_idx, SnapshotChannel::WetBank(3)),
            lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::WetBank(3), seed + 60)),
        );
    }

    // Layer 7: dried watercolor glaze only (no wet/fluid channels)
    let mut l7_tiles = BTreeMap::new();
    l7_tiles.insert(
        (9, SnapshotChannel::DryRt),
        lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::DryRt, 71)),
    );
    l7_tiles.insert(
        (9, SnapshotChannel::SettledBank(1)),
        lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::SettledBank(1), 72)),
    );

    let layer_archives = vec![
        LayerTileArchive {
            info: layers[0].clone(),
            tiles: l1_tiles,
        },
        LayerTileArchive {
            info: layers[1].clone(),
            tiles: l2_tiles,
        },
        LayerTileArchive {
            info: layers[2].clone(),
            tiles: l7_tiles,
        },
        LayerTileArchive {
            info: layers[3].clone(),
            tiles: BTreeMap::new(),
        },
    ];

    AvppArchiveData {
        manifest,
        preview_width,
        preview_height,
        preview_rgba8_p3,
        mixing_tray,
        layer_archives,
    }
}

fn count_sibling_temp_files(dir: &Path) -> usize {
    fs::read_dir(dir)
        .expect("read temp dir")
        .filter_map(|e| e.ok())
        .filter(|e| e.file_name().to_string_lossy().contains(".tmp."))
        .count()
}

#[test]
fn avpp_full_roundtrip_and_zip_store_structure_inspection() {
    let dir = TempTestDir::new("full_roundtrip");
    let doc_path = dir.join("studio_masterpiece.avpp");
    let original = build_rich_sample_archive();

    save_avpp_atomic(&doc_path, &original).expect("save .avpp");
    assert_eq!(
        count_sibling_temp_files(dir.path()),
        0,
        "no temporary sibling files should remain after atomic save"
    );

    // 1. Inspect raw ZIP archive structure per ADR-0006.
    {
        let file = File::open(&doc_path).expect("open saved .avpp");
        let mut zip = ZipArchive::new(file).expect("parse ZIP container");
        let mut names = Vec::new();
        for i in 0..zip.len() {
            let entry = zip.by_index(i).expect("zip entry");
            let entry_name = entry.name().expect("valid entry name").into_owned();
            assert_eq!(
                entry.compression(),
                CompressionMethod::Stored,
                "entry '{entry_name}' must use ZIP STORE (ADR-0006)",
            );
            names.push(entry_name);
        }

        assert!(names.contains(&"manifest.json".to_string()));
        assert!(names.contains(&"preview.png".to_string()));
        assert!(names.contains(&"palette/mixing_tray.lz4".to_string()));
        assert!(names.contains(&"layers/1/tiles_graphite.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_dry_rt.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_settled_bank_0.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_settled_bank_3.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_fluid_half.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_fluid_full.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_fluid_water_f32.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_wet_bank_0.lz4".to_string()));
        assert!(names.contains(&"layers/2/tiles_wet_bank_3.lz4".to_string()));
        assert!(names.contains(&"layers/7/tiles_dry_rt.lz4".to_string()));
        assert!(names.contains(&"layers/7/tiles_settled_bank_1.lz4".to_string()));
        // Dry layer 7 & empty layer 12 must NOT emit wet/fluid channel files.
        assert!(!names.iter().any(|n| n.starts_with("layers/7/tiles_fluid")));
        assert!(!names.iter().any(|n| n.starts_with("layers/7/tiles_wet")));
        assert!(!names.iter().any(|n| n.starts_with("layers/12/")));

        // Verify manifest.json is pretty JSON with the current schema_version.
        let mut manifest_text = String::new();
        zip.by_name("manifest.json")
            .unwrap()
            .read_to_string(&mut manifest_text)
            .unwrap();
        assert!(manifest_text.contains('\n'), "manifest.json must be pretty");
        let json_val: serde_json::Value = serde_json::from_str(&manifest_text).unwrap();
        assert_eq!(json_val["schema_version"], AVPP_SCHEMA_VERSION);

        // Verify preview.png signature + embedded Display P3 iCCP chunk.
        let mut preview_bytes = Vec::new();
        zip.by_name("preview.png")
            .unwrap()
            .read_to_end(&mut preview_bytes)
            .unwrap();
        assert_eq!(&preview_bytes[..8], &[137, 80, 78, 71, 13, 10, 26, 10]);
        let png_dec = png::Decoder::new(Cursor::new(&preview_bytes));
        let png_reader = png_dec.read_info().expect("valid preview.png");
        assert_eq!(
            png_reader.info().icc_profile.as_deref(),
            Some(display_p3_icc_profile().as_slice())
        );

        // Verify palette/mixing_tray.lz4 and layers/2/tiles_dry_rt.lz4 binary framing magic.
        let mut tray_bytes = Vec::new();
        zip.by_name("palette/mixing_tray.lz4")
            .unwrap()
            .read_to_end(&mut tray_bytes)
            .unwrap();
        assert_eq!(&tray_bytes[..4], &AVPP_TRAY_MAGIC);

        let mut tile_blob = Vec::new();
        zip.by_name("layers/2/tiles_dry_rt.lz4")
            .unwrap()
            .read_to_end(&mut tile_blob)
            .unwrap();
        assert_eq!(&tile_blob[..4], &AVPP_TILE_MAGIC);
    }

    // 2. Load back via `load_avpp` and verify complete bit-for-bit equality (including LayerBlendMode)!
    let loaded = load_avpp(&doc_path).expect("load .avpp");
    assert_eq!(loaded.manifest, original.manifest);
    assert_eq!(
        loaded.manifest.layers[0].blend_mode,
        engine_core::LayerBlendMode::Normal
    );
    assert_eq!(
        loaded.manifest.layers[1].blend_mode,
        engine_core::LayerBlendMode::MultiplyGlaze
    );
    assert_eq!(
        loaded.manifest.layers[2].blend_mode,
        engine_core::LayerBlendMode::ScreenLight
    );
    assert_eq!(
        loaded.manifest.layers[3].blend_mode,
        engine_core::LayerBlendMode::Normal
    );
    assert_eq!(loaded.preview_width, original.preview_width);
    assert_eq!(loaded.preview_height, original.preview_height);
    assert_eq!(loaded.preview_rgba8_p3, original.preview_rgba8_p3);
    assert_eq!(loaded.mixing_tray, original.mixing_tray);
    assert_eq!(loaded.layer_archives, original.layer_archives);

    // Also decompress every single restored tile and verify exact expected byte sizes.
    for layer in &loaded.layer_archives {
        for (&(_, channel), lz4_bytes) in &layer.tiles {
            let raw = lz4_flex::decompress_size_prepended(lz4_bytes)
                .expect("restored tile LZ4 must decompress cleanly");
            assert_eq!(raw.len(), expected_raw_tile_bytes(channel));
        }
    }
}

#[test]
fn avpp_atomic_overwrite_safety_and_corrupted_file_errors() {
    let dir = TempTestDir::new("atomic_and_corrupt");
    let doc_path = dir.join("work.avpp");

    let doc_v1 = build_rich_sample_archive();
    save_avpp_atomic(&doc_path, &doc_v1).expect("save v1");

    // Failed save attempt (invalid preview dimensions) must NEVER corrupt existing file or leak temp files.
    let mut bad_doc = doc_v1.clone();
    bad_doc.preview_rgba8_p3.truncate(10);
    assert!(save_avpp_atomic(&doc_path, &bad_doc).is_err());
    assert_eq!(count_sibling_temp_files(dir.path()), 0);
    let still_v1 = load_avpp(&doc_path).expect("existing v1 must remain intact");
    assert_eq!(still_v1.manifest, doc_v1.manifest);
    assert_eq!(still_v1.layer_archives, doc_v1.layer_archives);

    // Failed save with unsupported schema_version must also preserve existing file.
    let mut bad_schema = doc_v1.clone();
    bad_schema.manifest.schema_version = 99;
    assert!(save_avpp_atomic(&doc_path, &bad_schema).is_err());
    assert_eq!(count_sibling_temp_files(dir.path()), 0);
    assert_eq!(
        load_avpp(&doc_path)
            .expect("still v1")
            .manifest
            .support_seed,
        doc_v1.manifest.support_seed
    );

    // Successful atomic overwrite replaces content cleanly with zero temp remnants.
    let mut doc_v2 = doc_v1.clone();
    doc_v2.manifest.support_seed = 0xDEAD_BEEF_CAFE_BABE;
    doc_v2.manifest.support_warmth = 0.25;
    save_avpp_atomic(&doc_path, &doc_v2).expect("atomic overwrite v2");
    assert_eq!(count_sibling_temp_files(dir.path()), 0);
    let loaded_v2 = load_avpp(&doc_path).expect("load v2");
    assert_eq!(loaded_v2.manifest.support_seed, 0xDEAD_BEEF_CAFE_BABE);
    assert_eq!(loaded_v2.manifest.support_warmth, 0.25);

    // Truncated .avpp file returns clean Err without panicking.
    let full_bytes = fs::read(&doc_path).expect("read v2 bytes");
    let trunc_path = dir.join("truncated.avpp");
    fs::write(&trunc_path, &full_bytes[..full_bytes.len() / 2]).expect("write truncated");
    assert!(load_avpp(&trunc_path).is_err());

    // Random garbage bytes return clean Err.
    let garbage_path = dir.join("garbage.avpp");
    fs::write(&garbage_path, b"not a zip archive at all!").expect("write garbage");
    assert!(load_avpp(&garbage_path).is_err());

    // Missing file returns clean Err.
    assert!(load_avpp(&dir.join("does_not_exist.avpp")).is_err());

    // Valid ZIP container with unsupported schema_version = 2 returns clean Err.
    let wrong_schema_path = dir.join("schema_v2.avpp");
    {
        let f = File::create(&wrong_schema_path).unwrap();
        let mut z = ZipWriter::new(f);
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        let mut m = doc_v1.manifest.clone();
        m.schema_version = 2;
        z.start_file("manifest.json", stored).unwrap();
        z.write_all(&serde_json::to_vec(&m).unwrap()).unwrap();
        z.start_file("preview.png", stored).unwrap();
        z.write_all(&encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap())
            .unwrap();
        z.finish().unwrap();
    }
    assert!(load_avpp(&wrong_schema_path).is_err());

    // Valid ZIP container with truncated layer tile blob returns clean Err.
    let bad_tile_path = dir.join("corrupt_tile.avpp");
    {
        let f = File::create(&bad_tile_path).unwrap();
        let mut z = ZipWriter::new(f);
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        z.start_file("manifest.json", stored).unwrap();
        z.write_all(&serde_json::to_vec(&doc_v1.manifest).unwrap())
            .unwrap();
        z.start_file("preview.png", stored).unwrap();
        z.write_all(&encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap())
            .unwrap();
        // Copy valid tray from doc_path
        let mut src_zip = ZipArchive::new(File::open(&doc_path).unwrap()).unwrap();
        let mut tray = Vec::new();
        src_zip
            .by_name("palette/mixing_tray.lz4")
            .unwrap()
            .read_to_end(&mut tray)
            .unwrap();
        z.start_file("palette/mixing_tray.lz4", stored).unwrap();
        z.write_all(&tray).unwrap();
        // Write corrupted tile blob claiming 1000 tiles in 12 bytes
        z.start_file("layers/1/tiles_graphite.lz4", stored).unwrap();
        let mut corrupt_blob = Vec::new();
        corrupt_blob.extend_from_slice(&AVPP_TILE_MAGIC);
        corrupt_blob.extend_from_slice(&1000u32.to_le_bytes());
        corrupt_blob.extend_from_slice(&[0u8; 4]);
        z.write_all(&corrupt_blob).unwrap();
        z.finish().unwrap();
    }
    assert!(load_avpp(&bad_tile_path).is_err());
}

#[test]
fn export_all_five_formats_decode_cleanly_with_icc_and_oklch_srgb_mapping() {
    let dir = TempTestDir::new("export_all_5");
    // Use non-multiple-of-8 dimensions to test edge MCU handling in JPEG and exact row strides in PNG.
    let width = 19u32;
    let height = 13u32;
    let mut linear_p3 = Vec::with_capacity((width * height * 4) as usize);

    for y in 0..height {
        for x in 0..width {
            let px: [f32; 4] = match (x, y) {
                // Pixel (0, 0): pure Display P3 red (vivid out-of-sRGB pigment!)
                (0, 0) => [1.0, 0.0, 0.0, 1.0],
                // Pixel (1, 0): pure Display P3 green (vivid out-of-sRGB pigment!)
                (1, 0) => [0.0, 1.0, 0.0, 1.0],
                // Pixel (2, 0): D65 neutral cotton white
                (2, 0) => [1.0, 1.0, 1.0, 1.0],
                // Pixel (3, 0): subtle linear tone to verify 16-bit precision vs 8-bit
                (3, 0) => [0.214041, 0.214041, 0.214041, 0.5],
                // Smooth Display P3 gradient across the rest of the canvas
                _ => {
                    let u = x as f32 / (width - 1) as f32;
                    let v = y as f32 / (height - 1) as f32;
                    [
                        0.08 + 0.88 * u,
                        0.12 + 0.78 * v,
                        0.20 + 0.65 * (1.0 - u),
                        1.0,
                    ]
                }
            };
            linear_p3.extend_from_slice(&px);
        }
    }

    let expected_icc = display_p3_icc_profile();

    // 1. Png8DisplayP3
    let png8_p3_path = dir.join("out_p3_8.png");
    export_linear_p3_image(
        &png8_p3_path,
        width,
        height,
        &linear_p3,
        ExportFormat::Png8DisplayP3,
    )
    .expect("export Png8DisplayP3");
    let png8_p3_pixels = {
        let bytes = fs::read(&png8_p3_path).unwrap();
        let decoder = png::Decoder::new(Cursor::new(bytes));
        let mut reader = decoder.read_info().expect("decode Png8DisplayP3");
        assert_eq!(reader.info().size(), (width, height));
        assert_eq!(reader.info().color_type, png::ColorType::Rgba);
        assert_eq!(reader.info().bit_depth, png::BitDepth::Eight);
        assert_eq!(
            reader.info().icc_profile.as_deref(),
            Some(expected_icc.as_slice())
        );
        assert_eq!(reader.info().srgb, None);
        let mut buf = vec![0u8; reader.output_buffer_size().unwrap()];
        let out = reader.next_frame(&mut buf).unwrap();
        buf.truncate(out.buffer_size());
        // Pure P3 red stays [255, 0, 0, 255]; pure P3 green stays [0, 255, 0, 255]; white [255, 255, 255, 255].
        assert_eq!(&buf[0..4], &[255, 0, 0, 255]);
        assert_eq!(&buf[4..8], &[0, 255, 0, 255]);
        assert_eq!(&buf[8..12], &[255, 255, 255, 255]);
        assert_eq!(buf[15], 128); // alpha = 0.5
        buf
    };

    // 2. Png16DisplayP3
    let png16_p3_path = dir.join("out_p3_16.png");
    export_linear_p3_image(
        &png16_p3_path,
        width,
        height,
        &linear_p3,
        ExportFormat::Png16DisplayP3,
    )
    .expect("export Png16DisplayP3");
    {
        let bytes = fs::read(&png16_p3_path).unwrap();
        let decoder = png::Decoder::new(Cursor::new(bytes));
        let mut reader = decoder.read_info().expect("decode Png16DisplayP3");
        assert_eq!(reader.info().size(), (width, height));
        assert_eq!(reader.info().color_type, png::ColorType::Rgba);
        assert_eq!(reader.info().bit_depth, png::BitDepth::Sixteen);
        assert_eq!(
            reader.info().icc_profile.as_deref(),
            Some(expected_icc.as_slice())
        );
        let mut buf = vec![0u8; reader.output_buffer_size().unwrap()];
        let out = reader.next_frame(&mut buf).unwrap();
        buf.truncate(out.buffer_size());
        // Verify big-endian 16-bit encoding for pixel (0, 0) = P3 red [65535, 0, 0, 65535].
        let r0 = u16::from_be_bytes([buf[0], buf[1]]);
        let g0 = u16::from_be_bytes([buf[2], buf[3]]);
        let b0 = u16::from_be_bytes([buf[4], buf[5]]);
        let a0 = u16::from_be_bytes([buf[6], buf[7]]);
        assert_eq!((r0, g0, b0, a0), (65535, 0, 0, 65535));
        // Pixel (3, 0): linear 0.214041 -> OETF ~0.5 -> ~32768 (16-bit midtone).
        let base = 3 * 8;
        let mid_r = u16::from_be_bytes([buf[base], buf[base + 1]]);
        assert!(
            (mid_r as i32 - 32768).abs() <= 4,
            "16-bit OETF mid-gray should be ~32768, got {mid_r}"
        );
    }

    // 3. Png8Srgb
    let png8_srgb_path = dir.join("out_srgb_8.png");
    export_linear_p3_image(
        &png8_srgb_path,
        width,
        height,
        &linear_p3,
        ExportFormat::Png8Srgb,
    )
    .expect("export Png8Srgb");
    let png8_srgb_pixels = {
        let bytes = fs::read(&png8_srgb_path).unwrap();
        let decoder = png::Decoder::new(Cursor::new(bytes));
        let mut reader = decoder.read_info().expect("decode Png8Srgb");
        assert_eq!(reader.info().size(), (width, height));
        assert_eq!(reader.info().color_type, png::ColorType::Rgba);
        assert_eq!(reader.info().bit_depth, png::BitDepth::Eight);
        assert_eq!(
            reader.info().srgb,
            Some(png::SrgbRenderingIntent::Perceptual)
        );
        assert_eq!(reader.info().icc_profile, None);
        let mut buf = vec![0u8; reader.output_buffer_size().unwrap()];
        let out = reader.next_frame(&mut buf).unwrap();
        buf.truncate(out.buffer_size());

        // Neutral D65 white maps to exact [255, 255, 255, 255].
        assert_eq!(&buf[8..12], &[255, 255, 255, 255]);

        // Out-of-sRGB Display P3 red (1, 0, 0) must gamut-map via OKLCh smoothly (not hard-clipped to [255,0,0]
        // when lightness/hue require gentle chroma compression along the sRGB red boundary).
        let mapped_red_lin = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
            r: 1.0,
            g: 0.0,
            b: 0.0,
        });
        assert!(mapped_red_lin[0] > 0.90 && mapped_red_lin[1] > 0.01);
        assert!(
            buf[0] >= 245 && buf[1] > 20 && buf[2] < buf[1],
            "OKLCh gamut-mapped P3 red in sRGB should stay vivid red with smooth chroma roll-off, got {:?}",
            &buf[0..4]
        );
        // Out-of-sRGB Display P3 green (0, 1, 0) lies toward cyan relative to sRGB green,
        // so constant-hue OKLCh compression hits the sRGB Green-Blue edge (R ≈ 0, G high, B > 50)
        // instead of naive-clipping to sRGB [0, 255, 0] which would shift hue toward yellow-green.
        assert!(
            buf[4] <= 2 && buf[5] >= 240 && buf[6] >= 50,
            "OKLCh gamut-mapped P3 green in sRGB should hit the G-B edge without hue shift, got {:?}",
            &buf[4..8]
        );
        // Verify smooth OKLCh hue preservation across an entire ramp from P3 neutral -> P3 primary red.
        let orig_hue = linear_p3_to_oklch(ColorP3 {
            r: 1.0,
            g: 0.0,
            b: 0.0,
        })
        .h;
        let mut prev_r = 0.0f32;
        for step in 1..=10 {
            let t = step as f32 / 10.0;
            let srgb = gamut_map_linear_p3_to_linear_srgb_oklch(ColorP3 {
                r: 0.25 + 0.75 * t,
                g: 0.25 * (1.0 - t),
                b: 0.25 * (1.0 - t),
            });
            assert!(srgb[0] >= prev_r - 1e-4, "ramp red must increase smoothly");
            prev_r = srgb[0];
        }
        assert!(orig_hue.is_finite());
        buf
    };

    // 4. JpegDisplayP3
    let jpg_p3_path = dir.join("out_p3.jpg");
    export_linear_p3_image(
        &jpg_p3_path,
        width,
        height,
        &linear_p3,
        ExportFormat::JpegDisplayP3,
    )
    .expect("export JpegDisplayP3");
    {
        let bytes = fs::read(&jpg_p3_path).unwrap();
        assert_eq!(&bytes[..2], &[0xFF, 0xD8]);
        let dec = JpegDecoder::new(&bytes).expect("parse JpegDisplayP3");
        let info = dec.info();
        assert_eq!(
            (info.width, info.height, info.components),
            (width, height, 3)
        );
        assert_eq!(dec.icc_profile(), Some(expected_icc.as_slice()));
        let rgb = dec.decode(PixelFormat::Rgb).expect("decode JpegDisplayP3");
        assert_eq!(rgb.len(), (width * height * 3) as usize);

        // Compare interior gradient pixel against Png8DisplayP3 (quality 95 + YUV444 -> very tight tolerance).
        let px_idx = (6 * width + 9) as usize;
        for ch in 0..3 {
            let diff = (rgb[px_idx * 3 + ch] as i32 - png8_p3_pixels[px_idx * 4 + ch] as i32).abs();
            assert!(
                diff <= 4,
                "JpegDisplayP3 interior pixel mismatch ch={ch}: jpg={} vs png={}",
                rgb[px_idx * 3 + ch],
                png8_p3_pixels[px_idx * 4 + ch]
            );
        }
    }

    // 5. JpegSrgb
    let jpg_srgb_path = dir.join("out_srgb.jpg");
    export_linear_p3_image(
        &jpg_srgb_path,
        width,
        height,
        &linear_p3,
        ExportFormat::JpegSrgb,
    )
    .expect("export JpegSrgb");
    {
        let bytes = fs::read(&jpg_srgb_path).unwrap();
        assert_eq!(&bytes[..2], &[0xFF, 0xD8]);
        let dec = JpegDecoder::new(&bytes).expect("parse JpegSrgb");
        let info = dec.info();
        assert_eq!(
            (info.width, info.height, info.components),
            (width, height, 3)
        );
        assert_eq!(dec.icc_profile(), None);
        let rgb = dec.decode(PixelFormat::Rgb).expect("decode JpegSrgb");
        assert_eq!(rgb.len(), (width * height * 3) as usize);

        let px_idx = (6 * width + 9) as usize;
        for ch in 0..3 {
            let diff =
                (rgb[px_idx * 3 + ch] as i32 - png8_srgb_pixels[px_idx * 4 + ch] as i32).abs();
            assert!(
                diff <= 4,
                "JpegSrgb interior pixel mismatch ch={ch}: jpg={} vs png={}",
                rgb[px_idx * 3 + ch],
                png8_srgb_pixels[px_idx * 4 + ch]
            );
        }
    }

    assert_eq!(
        count_sibling_temp_files(dir.path()),
        0,
        "no temp files should remain after exporting all 5 formats"
    );
}

#[test]
fn undo_history_60_plus_steps_fifo_cap_and_cow_wet_dry_tile_restore() {
    // Simulate a live sparse tile store across wet, dry, and graphite channels.
    let mut tile_store: BTreeMap<TileChannelKey, Vec<u8>> = BTreeMap::new();
    let mut history = UndoHistory::default();

    let total_steps = 64u32;
    let mut snapshots_at_step: Vec<BTreeMap<TileChannelKey, Vec<u8>>> =
        Vec::with_capacity(total_steps as usize + 1);
    snapshots_at_step.push(tile_store.clone());

    for step in 1..=total_steps {
        let tile_idx = step % 16; // Revisit tiles so CoW overwrites existing tiles as well as allocates new ones.
        let k_wet = TileChannelKey {
            layer_id: 2,
            tile_idx,
            channel: SnapshotChannel::FluidFull,
        };
        let k_bank = TileChannelKey {
            layer_id: 2,
            tile_idx,
            channel: SnapshotChannel::WetBank(0),
        };
        let k_dry = TileChannelKey {
            layer_id: 2,
            tile_idx,
            channel: SnapshotChannel::DryRt,
        };
        let k_graphite = TileChannelKey {
            layer_id: 1,
            tile_idx,
            channel: SnapshotChannel::Graphite,
        };

        let before_wet = tile_store.get(&k_wet).cloned();
        let before_bank = tile_store.get(&k_bank).cloned();
        let before_dry = tile_store.get(&k_dry).cloned();
        let before_graphite = tile_store.get(&k_graphite).cloned();

        let after_wet = synth_tile(SnapshotChannel::FluidFull, step * 10 + 1);
        let after_bank = synth_tile(SnapshotChannel::WetBank(0), step * 10 + 2);
        let after_dry = synth_tile(SnapshotChannel::DryRt, step * 10 + 3);
        let after_graphite = synth_tile(SnapshotChannel::Graphite, step * 10 + 4);

        let delta = build_tile_undo_delta(
            format!("Action {step}"),
            &[
                (k_wet, before_wet.as_deref()),
                (k_bank, before_bank.as_deref()),
                (k_dry, before_dry.as_deref()),
                (k_graphite, before_graphite.as_deref()),
            ],
            &[
                (k_wet, Some(&after_wet)),
                (k_bank, Some(&after_bank)),
                (k_dry, Some(&after_dry)),
                (k_graphite, Some(&after_graphite)),
            ],
        );

        tile_store.insert(k_wet, after_wet);
        tile_store.insert(k_bank, after_bank);
        tile_store.insert(k_dry, after_dry);
        tile_store.insert(k_graphite, after_graphite);

        history.push(delta);
        snapshots_at_step.push(tile_store.clone());
    }

    assert_eq!(history.undo_len(), total_steps as usize);
    assert!(history.undo_len() >= 60);
    assert!(history.total_bytes() < DEFAULT_UNDO_BUDGET_BYTES as u64);
    assert_eq!(history.peek_undo_label(), Some("Action 64"));

    // Undo all 64 steps and verify EVERY intermediate state matches bit-for-bit (including tile deallocation!).
    for step in (1..=total_steps).rev() {
        let delta = history.pop_undo().expect("undo step");
        assert_eq!(delta.label, format!("Action {step}"));
        for (&key, payload) in &delta.before_tiles {
            match decompress_tile_delta_checked(key.channel, payload).expect("decompress before") {
                Some(raw) => {
                    tile_store.insert(key, raw);
                }
                None => {
                    tile_store.remove(&key);
                }
            }
        }
        assert_eq!(
            tile_store,
            snapshots_at_step[(step - 1) as usize],
            "tile store mismatch after undoing step {step}"
        );
        history.push_redo(delta);
    }
    assert!(tile_store.is_empty());
    assert!(!history.can_undo());
    assert_eq!(history.redo_len(), total_steps as usize);

    // Redo 20 steps forward and verify exact bit-for-bit restoration.
    for step in 1..=20u32 {
        let delta = history.pop_redo().expect("redo step");
        assert_eq!(delta.label, format!("Action {step}"));
        for (&key, payload) in &delta.after_tiles {
            match decompress_tile_delta(payload).expect("decompress after") {
                Some(raw) => {
                    tile_store.insert(key, raw);
                }
                None => {
                    tile_store.remove(&key);
                }
            }
        }
        assert_eq!(
            tile_store, snapshots_at_step[step as usize],
            "tile store mismatch after redoing step {step}"
        );
        history.push_undo_without_clearing_redo(delta);
    }
    assert_eq!(history.undo_len(), 20);
    assert_eq!(history.redo_len(), (total_steps - 20) as usize);

    // Enforce tight FIFO RAM budget and verify newest steps remain intact while oldest are evicted.
    // Note: steps 17..=20 carry both `before_tiles` and `after_tiles` (~2x the size of initial steps 1..=16),
    // so 6x the average step size fits ~3-4 of the heavier newest steps cleanly under the cap.
    let avg_step_bytes = (history.memory_stats().undo_bytes / 20) as usize;
    let tight_budget = avg_step_bytes * 6;
    history.clear_redo();
    history.set_budget_bytes(tight_budget);
    assert!(history.total_bytes() <= tight_budget as u64 || history.undo_len() == 1);
    assert!(
        history.undo_len() >= 3 && history.undo_len() <= 7,
        "expected 3..=7 newest steps retained under tight budget, got {}",
        history.undo_len()
    );
    assert!(history.evicted_steps() >= 13);
    assert_eq!(history.peek_undo_label(), Some("Action 20"));

    // Sanity check standalone compress/decompress helper roundtrip.
    let dry_raw = synth_tile(SnapshotChannel::DryRt, 999);
    let comp = compress_tile_delta(Some(&dry_raw));
    assert_eq!(
        decompress_tile_delta(&comp).unwrap().as_deref(),
        Some(dry_raw.as_slice())
    );
}

#[test]
fn avpp_layer_blend_mode_survives_engine_save_load_and_legacy_defaults_to_normal() {
    let dir = TempTestDir::new("blend_mode_roundtrip");
    let doc_path = dir.join("blend_modes.avpp");

    // 1. Live WatercolorEngine save_avpp -> load_avpp roundtrip across all 3 blend modes!
    {
        let mut engine =
            engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
                .expect("init engine for blend mode save");
        assert_eq!(
            engine.layer_info(0).unwrap().blend_mode,
            engine_core::LayerBlendMode::Normal
        );
        let idx1 = engine.add_layer("Veladura Multiplicar");
        assert!(engine.set_layer_blend_mode(idx1, engine_core::LayerBlendMode::MultiplyGlaze));
        let idx2 = engine.add_layer("Luz Pantalla");
        assert!(engine.set_layer_blend_mode(idx2, engine_core::LayerBlendMode::ScreenLight));
        engine.save_avpp(&doc_path).expect("save blend modes .avpp");
    }

    {
        let mut loaded_engine =
            engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
                .expect("init engine for blend mode load");
        loaded_engine
            .load_avpp(&doc_path)
            .expect("load blend modes .avpp");
        assert_eq!(loaded_engine.layer_count(), 3);
        assert_eq!(
            loaded_engine.layer_info(0).unwrap().blend_mode,
            engine_core::LayerBlendMode::Normal
        );
        assert_eq!(
            loaded_engine.layer_info(1).unwrap().blend_mode,
            engine_core::LayerBlendMode::MultiplyGlaze
        );
        assert_eq!(
            loaded_engine.layer_info(2).unwrap().blend_mode,
            engine_core::LayerBlendMode::ScreenLight
        );
    }

    // 2. Legacy v1 manifest JSON without `blend_mode` field must default cleanly to `Normal`.
    let legacy_json = r#"{
        "id": 42,
        "name": "Capa Antigua",
        "visible": true,
        "opacity": 0.9,
        "locked": false,
        "wet_state": "Dry",
        "has_graphite": false,
        "has_paint": true
    }"#;
    let parsed: LayerInfo =
        serde_json::from_str(legacy_json).expect("legacy LayerInfo without blend_mode must parse");
    assert_eq!(parsed.blend_mode, engine_core::LayerBlendMode::Normal);
    assert!(!parsed.has_mask);
}

fn write_raw_zip_entries(path: &Path, entries: &[(&str, &[u8])]) {
    let f = File::create(path).expect("create test zip");
    let mut z = ZipWriter::new(f);
    let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    for &(name, data) in entries {
        z.start_file(name, stored).expect("start zip entry");
        z.write_all(data).expect("write zip entry");
    }
    z.finish().expect("finish zip");
}

fn build_valid_tray_entry_bytes(lz4_payload: &[u8]) -> Vec<u8> {
    let header_json = serde_json::to_vec(&serde_json::json!({
        "width": 672u32,
        "height": 672u32,
        "pigment_set": PigmentSetKind::Classic14,
        "active_recipe": PigmentRecipe::default(),
    }))
    .unwrap();
    let mut out = Vec::new();
    out.extend_from_slice(&AVPP_TRAY_MAGIC);
    out.extend_from_slice(&1u32.to_le_bytes());
    out.extend_from_slice(&(header_json.len() as u32).to_le_bytes());
    out.extend_from_slice(&(lz4_payload.len() as u32).to_le_bytes());
    out.extend_from_slice(&header_json);
    out.extend_from_slice(lz4_payload);
    out
}

fn build_single_tile_blob(tile_idx: u32, lz4_payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&AVPP_TILE_MAGIC);
    out.extend_from_slice(&1u32.to_le_bytes());
    out.extend_from_slice(&tile_idx.to_le_bytes());
    out.extend_from_slice(&(lz4_payload.len() as u32).to_le_bytes());
    out.extend_from_slice(lz4_payload);
    out
}

#[test]
fn transactional_load_avpp_preserves_active_document_layers_tray_and_undo_on_any_failure() {
    use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

    let dir = TempTestDir::new("transactional_load");

    // 1. Create an active painted 2-layer document with a mixing tray dollop and real undo stack.
    let mut engine =
        engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
            .expect("headless GPU init");
    engine.set_tool(engine_core::ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(140.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.88);

    let paint_line = |eng: &mut engine_gpu::WatercolorEngine, y: f32, t0: f64| {
        let mut samples = Vec::new();
        for i in 0..=14 {
            let u = i as f32 / 14.0;
            samples.push(StrokeSample {
                x: 640.0 + 760.0 * u,
                y,
                pressure: 0.88,
                altitude: 1.25,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: t0 + i as f64 * 0.012,
                phase: if i == 0 {
                    StrokePhase::Down
                } else if i == 14 {
                    StrokePhase::Up
                } else {
                    StrokePhase::Move
                },
                pointer_kind: PointerKind::Pen,
                buttons_mask: 1,
            });
        }
        eng.push_stroke_samples(&samples);
    };

    paint_line(&mut engine, 820.0, 0.0);
    engine.dry_instantly();

    let l1_idx = engine.add_layer("Capa Superior");
    assert_eq!(l1_idx, 1);
    engine.set_pigment(PigmentId::PyrrolRed);
    paint_line(&mut engine, 1220.0, 1.0);
    engine.dry_instantly();

    engine.deposit_pigment_on_mixing_tray(PigmentId::IndianYellow as u32, 120.0, 120.0, 0.72, 0.90);

    // Save a clean valid document first so we can derive truncated/corrupted variants from it.
    let good_path = dir.join("good_source.avpp");
    engine.save_avpp(&good_path).expect("save baseline .avpp");

    // Capture full baseline state that MUST remain completely intact across all failed loads.
    let baseline_canvas = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("baseline canvas render");
    let baseline_tray = engine
        .render_mixing_tray_rgba8()
        .expect("baseline tray render");
    let baseline_layer_count = engine.layer_count();
    let baseline_active_idx = engine.active_layer_index();
    let baseline_l0 = engine.layer_info(0).unwrap();
    let baseline_l1 = engine.layer_info(1).unwrap();
    let baseline_support = engine.support_kind();
    let baseline_warmth = engine.support_warmth();
    let baseline_telemetry = engine.telemetry();
    assert!(engine.can_undo() && baseline_telemetry.undo_steps >= 3);

    // Failure Case A: Truncated .avpp file.
    let full_bytes = fs::read(&good_path).unwrap();
    let trunc_path = dir.join("truncated.avpp");
    fs::write(&trunc_path, &full_bytes[..full_bytes.len() / 2]).unwrap();

    // Failure Case B: Valid manifest with DIFFERENT preset (CanvasA4Landscape) & support (RoughCotton),
    // valid preview, but CORRUPT mixing tray LZ4 (2 GiB forged prefix).
    let bad_tray_path = dir.join("bad_tray_2gib.avpp");
    {
        let preview_png = encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap();
        let manifest = DocumentManifest {
            schema_version: AVPP_SCHEMA_VERSION,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: CanvasSizePreset::CanvasA4Landscape,
            width: 2880,
            height: 2048,
            px_per_mm: CanvasSizePreset::CanvasA4Landscape.px_per_mm(),
            support_kind: SupportKind::RoughCotton,
            support_warmth: 0.15,
            support_seed: 0xABCD_1234,
            pigment_set: PigmentSetKind::EarthBotanical,
            custom_pigments: Vec::new(),
            active_layer_index: 0,
            layers: vec![LayerInfo {
                id: 1,
                name: "Should Not Load".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: false,
                has_mask: false,
                blend_mode: engine_core::LayerBlendMode::Normal,
            }],
        };
        let manifest_bytes = serde_json::to_vec(&manifest).unwrap();
        let mut forged_2gib = Vec::new();
        forged_2gib.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged_2gib.extend_from_slice(&[0u8; 16]);
        let bad_tray_blob = build_valid_tray_entry_bytes(&forged_2gib);
        write_raw_zip_entries(
            &bad_tray_path,
            &[
                ("manifest.json", &manifest_bytes),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &bad_tray_blob),
            ],
        );
    }

    // Failure Case C: Late GPU failure — valid 2-layer manifest, valid preview, valid empty tray,
    // valid Layer 1 tile, but CORRUPT Layer 2 tile LZ4 body (exact case that used to leave self.layers empty!).
    let bad_layer2_tile_path = dir.join("bad_layer2_tile.avpp");
    {
        let preview_png = encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap();
        let manifest = DocumentManifest {
            schema_version: AVPP_SCHEMA_VERSION,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: CanvasSizePreset::CanvasA4Portrait,
            width: 2048,
            height: 2880,
            px_per_mm: CanvasSizePreset::CanvasA4Portrait.px_per_mm(),
            support_kind: SupportKind::HotPressCotton,
            support_warmth: 0.90,
            support_seed: 0xDEAD_BEEF,
            pigment_set: PigmentSetKind::Classic14,
            custom_pigments: Vec::new(),
            active_layer_index: 1,
            layers: vec![
                LayerInfo {
                    id: 10,
                    name: "Valid Layer 1".to_string(),
                    visible: true,
                    opacity: 1.0,
                    locked: false,
                    wet_state: LayerWetState::Dry,
                    has_graphite: true,
                    has_paint: false,
                    has_mask: false,
                    blend_mode: engine_core::LayerBlendMode::Normal,
                },
                LayerInfo {
                    id: 20,
                    name: "Corrupt Layer 2".to_string(),
                    visible: true,
                    opacity: 1.0,
                    locked: false,
                    wet_state: LayerWetState::Dry,
                    has_graphite: false,
                    has_paint: true,
                    has_mask: false,
                    blend_mode: engine_core::LayerBlendMode::Normal,
                },
            ],
        };
        let manifest_bytes = serde_json::to_vec(&manifest).unwrap();
        let empty_tray_blob = build_valid_tray_entry_bytes(&[]);
        let good_l1_tile = build_single_tile_blob(
            0,
            &lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::Graphite, 7)),
        );
        // Valid 4-byte DryRt size prefix (131,072) followed by garbage compressed stream!
        let mut corrupt_l2_lz4 = Vec::new();
        corrupt_l2_lz4.extend_from_slice(
            &(expected_raw_tile_bytes(SnapshotChannel::DryRt) as u32).to_le_bytes(),
        );
        corrupt_l2_lz4.extend_from_slice(&[0xFF, 0xFF, 0xFF, 0xFF, 0xFF]);
        let bad_l2_tile = build_single_tile_blob(0, &corrupt_l2_lz4);

        write_raw_zip_entries(
            &bad_layer2_tile_path,
            &[
                ("manifest.json", &manifest_bytes),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
                ("layers/10/tiles_graphite.lz4", &good_l1_tile),
                ("layers/20/tiles_dry_rt.lz4", &bad_l2_tile),
            ],
        );
    }

    // Failure Case D: Forged 2 GiB LZ4 prefix inside a layer tile payload.
    let bad_tile_2gib_path = dir.join("bad_tile_2gib.avpp");
    {
        let preview_png = encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap();
        let manifest = DocumentManifest {
            schema_version: AVPP_SCHEMA_VERSION,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: CanvasSizePreset::Canvas2K,
            width: 2048,
            height: 2048,
            px_per_mm: CanvasSizePreset::Canvas2K.px_per_mm(),
            support_kind: SupportKind::ColdPressCotton,
            support_warmth: 0.5,
            support_seed: 1,
            pigment_set: PigmentSetKind::Classic14,
            custom_pigments: Vec::new(),
            active_layer_index: 0,
            layers: vec![LayerInfo {
                id: 1,
                name: "Bomb Layer".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: true,
                has_mask: false,
                blend_mode: engine_core::LayerBlendMode::Normal,
            }],
        };
        let manifest_bytes = serde_json::to_vec(&manifest).unwrap();
        let empty_tray_blob = build_valid_tray_entry_bytes(&[]);
        let mut forged_tile_lz4 = Vec::new();
        forged_tile_lz4.extend_from_slice(&(2u32 * 1024 * 1024 * 1024).to_le_bytes());
        forged_tile_lz4.extend_from_slice(&[0u8; 8]);
        let bad_tile = build_single_tile_blob(0, &forged_tile_lz4);

        write_raw_zip_entries(
            &bad_tile_2gib_path,
            &[
                ("manifest.json", &manifest_bytes),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
                ("layers/1/tiles_dry_rt.lz4", &bad_tile),
            ],
        );
    }

    for (tag, bad_path) in [
        ("truncated", &trunc_path),
        ("2gib_tray_lz4", &bad_tray_path),
        ("corrupt_layer2_tile", &bad_layer2_tile_path),
        ("2gib_tile_lz4", &bad_tile_2gib_path),
    ] {
        let res = engine.load_avpp(bad_path);
        assert!(res.is_err(), "{tag}: corrupt .avpp load must return Err");

        // Engine MUST still render without panicking, with all original state preserved bit-for-bit!
        engine.tick_and_render(1.0 / 60.0).unwrap_or_else(|e| {
            panic!("{tag}: tick_and_render after failed load panicked/errored: {e}")
        });
        assert_eq!(
            engine.layer_count(),
            baseline_layer_count,
            "{tag}: layer count altered"
        );
        assert_eq!(
            engine.active_layer_index(),
            baseline_active_idx,
            "{tag}: active layer altered"
        );
        assert_eq!(
            engine.layer_info(0).unwrap().name,
            baseline_l0.name,
            "{tag}: layer 0 altered"
        );
        assert_eq!(
            engine.layer_info(1).unwrap().name,
            baseline_l1.name,
            "{tag}: layer 1 altered"
        );
        assert_eq!(
            engine.support_kind(),
            baseline_support,
            "{tag}: support kind altered"
        );
        assert!(
            (engine.support_warmth() - baseline_warmth).abs() < 1e-5,
            "{tag}: support warmth altered"
        );
        assert_eq!(
            engine.telemetry().canvas_width,
            baseline_telemetry.canvas_width,
            "{tag}: canvas width altered"
        );
        assert_eq!(
            engine.telemetry().canvas_height,
            baseline_telemetry.canvas_height,
            "{tag}: canvas height altered"
        );
        assert_eq!(
            engine.telemetry().undo_steps,
            baseline_telemetry.undo_steps,
            "{tag}: undo history lost on failed load"
        );
        let canvas_now = engine
            .render_to_rgba8_display_p3(256, 256)
            .expect("canvas render after failed load");
        assert_eq!(
            canvas_now, baseline_canvas,
            "{tag}: canvas pixels mutated on failed load"
        );
        let tray_now = engine
            .render_mixing_tray_rgba8()
            .expect("tray render after failed load");
        assert_eq!(
            tray_now, baseline_tray,
            "{tag}: mixing tray mutated on failed load"
        );
    }

    // Undo history MUST still be completely functional after all failed load attempts.
    assert!(
        engine.undo(),
        "preserved undo history must still execute cleanly"
    );
}

#[test]
fn avpp_budgets_cross_validation_and_schema_rejection() {
    let dir = TempTestDir::new("budgets_and_validation");
    let preview_png = encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap();
    let empty_tray_blob = build_valid_tray_entry_bytes(&[]);

    let base_layer = |id: u64| LayerInfo {
        id,
        name: format!("Capa {id}"),
        visible: true,
        opacity: 1.0,
        locked: false,
        wet_state: LayerWetState::Dry,
        has_graphite: false,
        has_paint: false,
        has_mask: false,
        blend_mode: engine_core::LayerBlendMode::Normal,
    };

    let base_manifest = || DocumentManifest {
        schema_version: AVPP_SCHEMA_VERSION,
        app_version: "0.2.0-beta.1".to_string(),
        canvas_preset: CanvasSizePreset::Canvas2K,
        width: 2048,
        height: 2048,
        px_per_mm: CanvasSizePreset::Canvas2K.px_per_mm(),
        support_kind: SupportKind::ColdPressCotton,
        support_warmth: 0.5,
        support_seed: 0x51A7_E90D,
        pigment_set: PigmentSetKind::Classic14,
        custom_pigments: Vec::new(),
        active_layer_index: 0,
        layers: vec![base_layer(1)],
    };

    // 1. Empty manifest.layers must be rejected.
    {
        let p = dir.join("empty_layers.avpp");
        let mut m = base_manifest();
        m.layers.clear();
        let mb = serde_json::to_vec(&m).unwrap();
        write_raw_zip_entries(
            &p,
            &[
                ("manifest.json", &mb),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
            ],
        );
        assert!(
            load_avpp(&p).is_err(),
            "empty layers manifest must be rejected"
        );
    }

    // 2. Exceeding MAX_LAYERS (MAX_LAYERS + 1) must be rejected.
    {
        let p = dir.join("too_many_layers.avpp");
        let mut m = base_manifest();
        m.layers = (1..=(MAX_LAYERS as u64 + 1)).map(base_layer).collect();
        let mb = serde_json::to_vec(&m).unwrap();
        write_raw_zip_entries(
            &p,
            &[
                ("manifest.json", &mb),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
            ],
        );
        let err = load_avpp(&p).expect_err("MAX_LAYERS + 1 must be rejected");
        assert!(
            err.to_string().contains("exceeds maximum"),
            "unexpected error: {err}"
        );
    }

    // 3. Preset/dimension mismatch must be rejected.
    {
        let p = dir.join("preset_dim_mismatch.avpp");
        let mut m = base_manifest();
        m.canvas_preset = CanvasSizePreset::Canvas2K;
        m.width = 4096;
        m.height = 4096;
        let mb = serde_json::to_vec(&m).unwrap();
        write_raw_zip_entries(
            &p,
            &[
                ("manifest.json", &mb),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
            ],
        );
        let err = load_avpp(&p).expect_err("preset/dimension mismatch must be rejected");
        assert!(
            err.to_string().contains("do not match preset"),
            "unexpected error: {err}"
        );
    }

    // 4. Out-of-range tile_idx (Canvas2K has 32x32 = 1024 tiles -> tile_idx 1024 is out of bounds).
    {
        let p = dir.join("oob_tile_idx.avpp");
        let m = base_manifest();
        let mb = serde_json::to_vec(&m).unwrap();
        let oob_blob = build_single_tile_blob(
            1024,
            &lz4_flex::compress_prepend_size(&synth_tile(SnapshotChannel::Graphite, 3)),
        );
        write_raw_zip_entries(
            &p,
            &[
                ("manifest.json", &mb),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
                ("layers/1/tiles_graphite.lz4", &oob_blob),
            ],
        );
        let err = load_avpp(&p).expect_err("out-of-range tile_idx must be rejected");
        assert!(
            err.to_string().contains("out of bounds"),
            "unexpected error: {err}"
        );
    }

    // 5. Invalid custom pigment slots (outside 14/15) AND duplicate slot 14 must be rejected.
    for bad_slots in [vec![0u32], vec![13u32], vec![16u32], vec![14u32, 14u32]] {
        let fname = format!(
            "bad_custom_slot_{}.avpp",
            bad_slots.len() * 100 + bad_slots[0] as usize
        );
        let p = dir.join(&fname);
        let mut m = base_manifest();
        let col = ColorP3 {
            r: 0.8,
            g: 0.2,
            b: 0.3,
        };
        let (k, s) = upsample_p3_to_pigment_ks(col, CustomOpacityLevel::Transparent);
        m.custom_pigments = bad_slots
            .iter()
            .map(|&slot| CustomPigmentEntry {
                slot,
                name: format!("Bad {slot}"),
                k,
                s,
                opacity: CustomOpacityLevel::Transparent,
                preview_p3: col,
            })
            .collect();
        let mb = serde_json::to_vec(&m).unwrap();
        write_raw_zip_entries(
            &p,
            &[
                ("manifest.json", &mb),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
            ],
        );
        assert!(
            load_avpp(&p).is_err(),
            "custom pigment slots {bad_slots:?} must be rejected"
        );
    }

    // 6. Global ZIP entry count limit (> MAX_ARCHIVE_ENTRIES) must be rejected.
    {
        let p = dir.join("too_many_entries.avpp");
        let f = File::create(&p).unwrap();
        let mut z = ZipWriter::new(f);
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        for i in 0..=MAX_ARCHIVE_ENTRIES {
            z.start_file(format!("extra/{i}.bin"), stored).unwrap();
            z.write_all(&[]).unwrap();
        }
        z.finish().unwrap();
        let err = load_avpp(&p).expect_err("exceeding MAX_ARCHIVE_ENTRIES must be rejected");
        assert!(
            err.to_string().contains("exceeding limit"),
            "unexpected error: {err}"
        );
    }

    // 7. Global total byte budget enforced even when every single entry fits per-entry limits.
    {
        let p = dir.join("total_budget.avpp");
        let sample = build_rich_sample_archive();
        save_avpp_atomic(&p, &sample).expect("save sample archive");
        // Verify default budgets succeed cleanly.
        load_avpp(&p).expect("default budgets must load valid archive");
        // Set tight global total byte budget smaller than sum of all entries (but large per-entry limit).
        let tight = ArchiveBudgets {
            max_total_bytes: 2048,
            ..ArchiveBudgets::default()
        };
        let err = load_avpp_with_budgets(&p, tight)
            .expect_err("archive exceeding global total byte budget must be rejected");
        assert!(
            err.to_string().contains("global budget") || err.to_string().contains("byte budget"),
            "unexpected error: {err}"
        );
    }

    // 8. Schema migration boundary checks via public `migrate_manifest`.
    {
        let mut m0 = base_manifest();
        m0.schema_version = 0;
        assert!(migrate_manifest(m0).is_err());

        let mut m_future = base_manifest();
        m_future.schema_version = AVPP_SCHEMA_VERSION + 1;
        assert!(migrate_manifest(m_future).is_err());

        let m_ok = base_manifest();
        assert_eq!(migrate_manifest(m_ok.clone()).unwrap(), m_ok);
    }
}

#[test]
fn avpp_v1_archive_on_disk_migrates_to_v2_in_engine_and_resaves_as_v2() {
    use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

    let dir = TempTestDir::new("v1_to_v2_migration");

    // 1. Paint a representative 2-layer artwork with no masking fluid (matching a v1 studio session).
    let mut source_engine =
        engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
            .expect("headless GPU init");
    source_engine.set_support(SupportKind::RoughCotton, 0.62);

    let paint_line = |eng: &mut engine_gpu::WatercolorEngine, y: f32, t0: f64| {
        let mut samples = Vec::new();
        for i in 0..=16 {
            let u = i as f32 / 16.0;
            samples.push(StrokeSample {
                x: 560.0 + 920.0 * u,
                y,
                pressure: 0.88,
                altitude: 1.2,
                azimuth: 0.0,
                barrel_rotation: 0.0,
                time_sec: t0 + i as f64 * 0.01,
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
        eng.push_stroke_samples(&samples);
    };

    source_engine.set_tool(engine_core::ToolKind::WatercolorRound);
    source_engine.set_pigment(PigmentId::UltramarineBlue);
    source_engine.set_brush_size(140.0);
    source_engine.set_brush_water(0.76);
    source_engine.set_brush_load(0.88);
    paint_line(&mut source_engine, 760.0, 0.0);
    source_engine.dry_instantly();

    source_engine.set_tool(engine_core::ToolKind::Graphite6B);
    source_engine.set_brush_size(32.0);
    paint_line(&mut source_engine, 980.0, 1.0);

    let l1_idx = source_engine.add_layer("Veladura Cielo");
    assert_eq!(l1_idx, 1);
    source_engine.set_layer_opacity(l1_idx, 0.72);
    assert!(source_engine.set_layer_blend_mode(l1_idx, engine_core::LayerBlendMode::MultiplyGlaze));
    source_engine.set_tool(engine_core::ToolKind::WatercolorRound);
    source_engine.set_pigment(PigmentId::IndianYellow);
    source_engine.set_brush_size(140.0);
    paint_line(&mut source_engine, 820.0, 2.0);
    source_engine.dry_instantly();

    source_engine.deposit_pigment_on_mixing_tray(
        PigmentId::PyrrolRed as u32,
        140.0,
        140.0,
        0.74,
        0.86,
    );
    source_engine
        .tick_and_render(1.0 / 60.0)
        .expect("render baseline");

    let baseline_canvas = source_engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("baseline canvas render");
    let baseline_tray = source_engine
        .render_mixing_tray_rgba8()
        .expect("baseline tray render");
    let baseline_l0 = source_engine.layer_info(0).expect("layer 0");
    let baseline_l1 = source_engine.layer_info(1).expect("layer 1");

    // 2. Save and rewrite on disk as a genuine schema v1 `.avpp` ZIP STORE archive (no tiles_mask.lz4).
    let src_v2_path = dir.join("source_v2.avpp");
    source_engine
        .save_avpp(&src_v2_path)
        .expect("save source .avpp");

    let v1_path = dir.join("legacy_schema_v1.avpp");
    {
        let mut src_zip = ZipArchive::new(File::open(&src_v2_path).expect("open source zip"))
            .expect("read source zip");
        let mut entries: Vec<(String, Vec<u8>)> = Vec::with_capacity(src_zip.len());
        for i in 0..src_zip.len() {
            let mut entry = src_zip.by_index(i).expect("zip entry");
            let name = entry.name().expect("entry name").to_string();
            assert!(
                !name.ends_with("tiles_mask.lz4"),
                "unmasked source archive should not contain '{name}'"
            );
            let mut bytes = Vec::new();
            entry.read_to_end(&mut bytes).expect("read entry bytes");
            if name == "manifest.json" {
                let mut val: serde_json::Value =
                    serde_json::from_slice(&bytes).expect("parse manifest json");
                val["schema_version"] = serde_json::json!(1);
                bytes = serde_json::to_vec_pretty(&val).expect("serialize v1 manifest");
            }
            entries.push((name, bytes));
        }

        let out_file = File::create(&v1_path).expect("create v1 .avpp");
        let mut writer = ZipWriter::new(out_file);
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        for (name, bytes) in &entries {
            writer.start_file(name, stored).expect("start v1 entry");
            writer.write_all(bytes).expect("write v1 entry");
        }
        writer.finish().expect("finish v1 zip");
    }

    // Confirm raw file on disk genuinely carries schema_version == 1 and zero tiles_mask.lz4 entries.
    {
        let mut raw_zip =
            ZipArchive::new(File::open(&v1_path).expect("open v1 zip")).expect("parse v1 zip");
        let mut manifest_bytes = Vec::new();
        raw_zip
            .by_name("manifest.json")
            .expect("v1 manifest.json")
            .read_to_end(&mut manifest_bytes)
            .expect("read v1 manifest.json");
        let raw_json: serde_json::Value =
            serde_json::from_slice(&manifest_bytes).expect("parse v1 json");
        assert_eq!(raw_json["schema_version"], serde_json::json!(1));
        for i in 0..raw_zip.len() {
            let entry = raw_zip.by_index(i).expect("v1 entry");
            assert!(!entry.name().unwrap_or_default().ends_with("tiles_mask.lz4"));
        }
    }

    // 3. `load_avpp` migrates the on-disk v1 archive to AVPP_SCHEMA_VERSION (2).
    let loaded_archive = load_avpp(&v1_path).expect("load_avpp must migrate v1 archive");
    assert_eq!(loaded_archive.manifest.schema_version, AVPP_SCHEMA_VERSION);
    assert_eq!(loaded_archive.layer_archives.len(), 2);
    for layer in &loaded_archive.layer_archives {
        assert!(
            !layer
                .tiles
                .keys()
                .any(|&(_, ch)| ch == SnapshotChannel::Mask),
            "migrated v1 archive must not fabricate Mask tiles"
        );
    }

    // 4. Load the on-disk v1 archive into a fresh WatercolorEngine initialized with a DIFFERENT preset/support.
    let mut restored = engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig {
        canvas_preset: CanvasSizePreset::CanvasA4Portrait,
        ..engine_gpu::EngineConfig::default()
    })
    .expect("fresh headless engine");
    restored.set_support(SupportKind::HotPressCotton, 0.15);

    restored
        .load_avpp(&v1_path)
        .expect("WatercolorEngine must load and migrate v1 .avpp from disk");
    restored
        .tick_and_render(1.0 / 60.0)
        .expect("render migrated document");

    let tel = restored.telemetry();
    assert_eq!((tel.canvas_width, tel.canvas_height), (2048, 2048));
    assert_eq!(restored.support_kind(), SupportKind::RoughCotton);
    assert!((restored.support_warmth() - 0.62).abs() < 1e-4);
    assert_eq!(restored.layer_count(), 2);
    assert_eq!(restored.active_layer_index(), 1);
    assert_eq!(restored.active_layer_mask_tiles(), 0);

    let restored_l0 = restored.layer_info(0).expect("restored layer 0");
    let restored_l1 = restored.layer_info(1).expect("restored layer 1");
    assert_eq!(restored_l0.name, baseline_l0.name);
    assert_eq!(restored_l1.name, baseline_l1.name);
    assert!((restored_l1.opacity - baseline_l1.opacity).abs() < 1e-4);
    assert_eq!(restored_l1.blend_mode, baseline_l1.blend_mode);

    let restored_canvas = restored
        .render_to_rgba8_display_p3(256, 256)
        .expect("migrated canvas render");
    assert_eq!(
        restored_canvas, baseline_canvas,
        "migrated v1 painting pixels must match original bit-for-bit"
    );
    let restored_tray = restored
        .render_mixing_tray_rgba8()
        .expect("migrated tray render");
    assert_eq!(
        restored_tray, baseline_tray,
        "migrated v1 mixing tray pixels must match original bit-for-bit"
    );

    // 5. Re-saving writes schema v2, and adding v2 masking fluid roundtrips cleanly.
    let resaved_v2_path = dir.join("resaved_v2.avpp");
    restored
        .save_avpp(&resaved_v2_path)
        .expect("re-save migrated document as v2");
    {
        let mut raw_zip =
            ZipArchive::new(File::open(&resaved_v2_path).expect("open resaved v2 zip"))
                .expect("parse resaved v2 zip");
        let mut manifest_bytes = Vec::new();
        raw_zip
            .by_name("manifest.json")
            .expect("v2 manifest.json")
            .read_to_end(&mut manifest_bytes)
            .expect("read v2 manifest.json");
        let raw_json: serde_json::Value =
            serde_json::from_slice(&manifest_bytes).expect("parse v2 json");
        assert_eq!(
            raw_json["schema_version"],
            serde_json::json!(AVPP_SCHEMA_VERSION)
        );
    }

    restored.set_tool(engine_core::ToolKind::MaskingFluid);
    restored.set_brush_size(140.0);
    paint_line(&mut restored, 1280.0, 5.0);
    let mask_cov = restored.probe_active_layer_pixel(1020, 1280).mask_coverage;
    assert!(restored.active_layer_mask_tiles() > 0 && mask_cov > 0.90);

    let resaved_mask_path = dir.join("resaved_with_mask_v2.avpp");
    restored
        .save_avpp(&resaved_mask_path)
        .expect("save migrated document with new v2 mask");
    {
        let mut raw_zip =
            ZipArchive::new(File::open(&resaved_mask_path).expect("open masked v2 zip"))
                .expect("parse masked v2 zip");
        let mut has_mask_entry = false;
        for i in 0..raw_zip.len() {
            let entry = raw_zip.by_index(i).expect("zip entry");
            if entry.name().unwrap_or_default().ends_with("tiles_mask.lz4") {
                has_mask_entry = true;
            }
        }
        assert!(
            has_mask_entry,
            "re-saved v2 document with masking fluid must store tiles_mask.lz4"
        );
    }

    let mut reloaded_v2 =
        engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
            .expect("third headless engine");
    reloaded_v2
        .load_avpp(&resaved_mask_path)
        .expect("reload re-saved v2 document with mask");
    assert!(reloaded_v2.active_layer_mask_tiles() > 0);
    assert!(
        (reloaded_v2
            .probe_active_layer_pixel(1020, 1280)
            .mask_coverage
            - mask_cov)
            .abs()
            < 1e-3
    );
    let reloaded_canvas = reloaded_v2
        .render_to_rgba8_display_p3(256, 256)
        .expect("reloaded v2 canvas render");
    assert_eq!(
        reloaded_canvas, baseline_canvas,
        "export-clean render must remain identical after adding v2 mask to migrated v1 painting"
    );
}

#[test]
fn legacy_32k_rgba16f_fluid_full_avpp_loads_and_migrates_seamlessly() {
    let dir = TempTestDir::new("legacy_32k_fluid_full");

    // 1. Build a live wet painting and save it as a modern `.avpp` (16 KiB FluidFull + 32 KiB FluidWaterF32).
    let mut engine =
        engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
            .expect("headless engine");
    engine.set_tool(engine_core::ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(110.0);
    engine.set_brush_water(0.86);
    engine.set_brush_load(0.82);

    let mut samples = Vec::new();
    for i in 0..=14 {
        let u = i as f32 / 14.0;
        samples.push(engine_stroke::StrokeSample {
            x: 520.0 + u * 840.0,
            y: 960.0,
            pressure: 0.85,
            altitude: 1.2,
            azimuth: 0.0,
            barrel_rotation: 0.0,
            time_sec: 0.01 * i as f64,
            phase: if i == 0 {
                engine_stroke::StrokePhase::Down
            } else if i == 14 {
                engine_stroke::StrokePhase::Up
            } else {
                engine_stroke::StrokePhase::Move
            },
            pointer_kind: engine_stroke::PointerKind::Pen,
            buttons_mask: 1,
        });
    }
    engine.push_stroke_samples(&samples);
    engine.step_simulation_headless(3, 1.0 / 60.0);

    let probe_before = engine.probe_active_layer_pixel(940, 960);
    assert!(
        probe_before.free_water > 0.05,
        "precondition: wet wash must have live free water (got {})",
        probe_before.free_water
    );
    let baseline_render = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("baseline wet render");

    let modern_path = dir.join("modern_wet.avpp");
    engine.save_avpp(&modern_path).expect("save modern .avpp");

    // 2. Construct a legacy pre-Wave-2 `.avpp` archive:
    //    - Repack `FluidWaterF32` (word 0 as f16x2) + `FluidFull` (word 1 as f16x2) into a single
    //      32 KiB RGBA16F `FluidFull` tile payload per tile.
    //    - Strip `tiles_fluid_water_f32.lz4` completely (absent in legacy files).
    let modern_archive = load_avpp(&modern_path).expect("load modern archive");
    let mut legacy_archive = modern_archive.clone();
    let mut repacked_count = 0usize;
    for layer in &mut legacy_archive.layer_archives {
        let fluid_tile_ids: Vec<u32> = layer
            .tiles
            .keys()
            .filter_map(|&(ti, ch)| (ch == SnapshotChannel::FluidFull).then_some(ti))
            .collect();
        for ti in fluid_tile_ids {
            let ff_lz4 = layer
                .tiles
                .remove(&(ti, SnapshotChannel::FluidFull))
                .expect("FluidFull");
            let fw_lz4 = layer
                .tiles
                .remove(&(ti, SnapshotChannel::FluidWaterF32))
                .expect("FluidWaterF32");
            let ff_raw = lz4_flex::decompress_size_prepended(&ff_lz4).expect("decompress 16 KiB");
            let fw_raw = lz4_flex::decompress_size_prepended(&fw_lz4).expect("decompress 32 KiB");
            assert_eq!(ff_raw.len(), engine_media::FLUID_FULL_TILE_BYTES as usize);
            assert_eq!(
                fw_raw.len(),
                engine_media::FLUID_WATER_F32_TILE_BYTES as usize
            );

            let mut legacy_32k = vec![0u8; engine_media::LEGACY_FLUID_FULL_TILE_BYTES as usize];
            for px in 0..(64 * 64) {
                let fw = f32::from_le_bytes([
                    fw_raw[px * 8],
                    fw_raw[px * 8 + 1],
                    fw_raw[px * 8 + 2],
                    fw_raw[px * 8 + 3],
                ]);
                let cw = f32::from_le_bytes([
                    fw_raw[px * 8 + 4],
                    fw_raw[px * 8 + 5],
                    fw_raw[px * 8 + 6],
                    fw_raw[px * 8 + 7],
                ]);
                let w0 = engine_media::pack_f16x2(fw, cw).to_le_bytes();
                legacy_32k[px * 8..px * 8 + 4].copy_from_slice(&w0);
                legacy_32k[px * 8 + 4..px * 8 + 8].copy_from_slice(&ff_raw[px * 4..px * 4 + 4]);
            }
            layer.tiles.insert(
                (ti, SnapshotChannel::FluidFull),
                lz4_flex::compress_prepend_size(&legacy_32k),
            );
            repacked_count += 1;
        }
    }
    assert!(
        repacked_count > 0,
        "expected at least one wet FluidFull tile"
    );

    let legacy_path = dir.join("legacy_32k_wet.avpp");
    save_avpp_atomic(&legacy_path, &legacy_archive).expect("write legacy 32 KiB .avpp");

    // Verify on-disk legacy ZIP has NO `tiles_fluid_water_f32.lz4` and 32 KiB declared FluidFull.
    {
        let mut zip =
            ZipArchive::new(File::open(&legacy_path).expect("open legacy zip")).expect("zip");
        let mut saw_ff = false;
        for i in 0..zip.len() {
            let e = zip.by_index(i).expect("entry");
            let name = e.name().expect("name");
            assert!(
                !name.ends_with("tiles_fluid_water_f32.lz4"),
                "legacy archive must not contain tiles_fluid_water_f32.lz4"
            );
            if name.ends_with("tiles_fluid_full.lz4") {
                saw_ff = true;
            }
        }
        assert!(saw_ff);
    }

    // 3. `load_avpp` must transparently split legacy 32 KiB FluidFull into 16 KiB FluidFull + 32 KiB FluidWaterF32.
    let migrated = load_avpp(&legacy_path).expect("load_avpp must migrate legacy 32 KiB FluidFull");
    let mig_layer = &migrated.layer_archives[0];
    let mut checked_tiles = 0usize;
    for (&(ti, ch), lz4) in &mig_layer.tiles {
        if ch == SnapshotChannel::FluidFull {
            let raw = lz4_flex::decompress_size_prepended(lz4).expect("decompress migrated 16 KiB");
            assert_eq!(raw.len(), engine_media::FLUID_FULL_TILE_BYTES as usize);
            let fw_lz4 = mig_layer
                .tiles
                .get(&(ti, SnapshotChannel::FluidWaterF32))
                .expect("migrated archive must synthesize FluidWaterF32");
            let fw_raw =
                lz4_flex::decompress_size_prepended(fw_lz4).expect("decompress migrated 32 KiB");
            assert_eq!(
                fw_raw.len(),
                engine_media::FLUID_WATER_F32_TILE_BYTES as usize
            );
            checked_tiles += 1;
        }
    }
    assert_eq!(checked_tiles, repacked_count);

    // 4. Live `WatercolorEngine::load_avpp` must restore water, wet state, and visuals seamlessly!
    let mut restored =
        engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
            .expect("second headless engine");
    restored
        .load_avpp(&legacy_path)
        .expect("WatercolorEngine::load_avpp must load legacy 32 KiB FluidFull archive");
    let probe_after = restored.probe_active_layer_pixel(940, 960);
    assert!(
        (probe_after.free_water - probe_before.free_water).abs() < 2e-3,
        "migrated free_water must match legacy f16 value ({} vs {})",
        probe_after.free_water,
        probe_before.free_water
    );
    assert!(
        (probe_after.cap_water - probe_before.cap_water).abs() < 2e-3,
        "migrated cap_water must match legacy f16 value ({} vs {})",
        probe_after.cap_water,
        probe_before.cap_water
    );
    let restored_render = restored
        .render_to_rgba8_display_p3(256, 256)
        .expect("restored render");
    let max_diff = baseline_render
        .iter()
        .zip(restored_render.iter())
        .map(|(a, b)| a.abs_diff(*b))
        .max()
        .unwrap_or(0);
    assert!(
        max_diff <= 1,
        "migrated legacy 32 KiB FluidFull render must match baseline within 1 LSB (max_diff={max_diff})"
    );
}

#[test]
fn custom_canvas_v2_roundtrip_invalid_bounds_and_has_mask_pagination_parity() {
    use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

    let dir = TempTestDir::new("custom_canvas_and_has_mask");
    let custom_preset = CanvasSizePreset::Custom {
        width: 2560,
        height: 1920,
    };

    // Serde backwards compatibility for CanvasSizePreset unit variants vs Custom.
    let unit_json = serde_json::to_string(&CanvasSizePreset::CanvasA4Portrait300).unwrap();
    assert_eq!(unit_json, "\"CanvasA4Portrait300\"");
    let custom_json = serde_json::to_string(&custom_preset).unwrap();
    let custom_rt: CanvasSizePreset = serde_json::from_str(&custom_json).unwrap();
    assert_eq!(custom_rt, custom_preset);

    let mut engine = engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig {
        canvas_preset: custom_preset,
        ..engine_gpu::EngineConfig::default()
    })
    .expect("custom 2560x1920 headless init");

    assert_eq!(engine.telemetry().canvas_width, 2560);
    assert_eq!(engine.telemetry().canvas_height, 1920);
    assert!(!engine.layer_info(0).unwrap().has_mask);

    // Layer 0 (hidden after adding Layer 1) receives masking fluid.
    let stroke_line = |eng: &mut engine_gpu::WatercolorEngine, y: f32, t0: f64| {
        let samples: Vec<StrokeSample> = (0..=10)
            .map(|i| {
                let u = i as f32 / 10.0;
                StrokeSample {
                    x: 400.0 + 600.0 * u,
                    y,
                    pressure: 0.9,
                    altitude: 1.2,
                    azimuth: 0.0,
                    barrel_rotation: 0.0,
                    time_sec: t0 + i as f64 * 0.01,
                    phase: if i == 0 {
                        StrokePhase::Down
                    } else if i == 10 {
                        StrokePhase::Up
                    } else {
                        StrokePhase::Move
                    },
                    pointer_kind: PointerKind::Pen,
                    buttons_mask: 1,
                }
            })
            .collect();
        eng.push_stroke_samples(&samples);
    };

    engine.set_tool(engine_core::ToolKind::MaskingFluid);
    engine.set_brush_size(96.0);
    stroke_line(&mut engine, 640.0, 0.0);
    engine.flush_pending_undo();
    assert!(
        engine.layer_info(0).unwrap().has_mask,
        "live layer with masking fluid must report has_mask = true"
    );

    // Add Layer 1 (watercolor only, no mask), hide Layer 0, and force LRU pagination.
    let l1 = engine.add_layer("Acuarela");
    assert_eq!(l1, 1);
    engine.set_tool(engine_core::ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(96.0);
    stroke_line(&mut engine, 960.0, 1.0);
    engine.dry_instantly();
    engine.set_layer_visibility(0, false);
    engine.set_inactive_layer_vram_budget(0);
    assert!(
        engine.is_layer_paged_out(0),
        "hidden layer 0 should page out under 0 budget"
    );
    assert!(
        engine.layer_info(0).unwrap().has_mask,
        "paged-out layer 0 must preserve has_mask = true"
    );
    assert!(
        !engine.layer_info(1).unwrap().has_mask,
        "layer 1 without mask must report has_mask = false"
    );

    // Save `.avpp` and reload into a fresh engine with different preset; hidden Layer 0 loads
    // directly into `PagedLayerArchive` via SnapshotChannel::Mask scan!
    let doc_path = dir.join("custom_2560x1920_masked.avpp");
    engine.save_avpp(&doc_path).expect("save custom .avpp");

    let mut reloaded =
        engine_gpu::WatercolorEngine::new_headless(engine_gpu::EngineConfig::default())
            .expect("fresh headless engine");
    reloaded.load_avpp(&doc_path).expect("load custom .avpp");
    assert_eq!(reloaded.telemetry().canvas_width, 2560);
    assert_eq!(reloaded.telemetry().canvas_height, 1920);
    assert_eq!(reloaded.layer_count(), 2);
    assert!(
        reloaded.layer_info(0).unwrap().has_mask,
        "reloaded hidden/paged layer 0 must report has_mask = true"
    );
    assert!(!reloaded.layer_info(1).unwrap().has_mask);

    // Corrupt custom dimensions in manifest (both unaligned and >4096 tiles) must fail load_avpp.
    let preview_png = encode_png_rgba8_display_p3(1, 1, &[255, 255, 255, 255]).unwrap();
    let empty_tray_blob = build_valid_tray_entry_bytes(&[]);
    for (tag, bad_w, bad_h) in [
        ("unaligned", 2500u32, 1920u32),
        ("over_tile_budget", 8192u32, 4096u32),
        ("below_min_side", 448u32, 512u32),
    ] {
        let bad_path = dir.join(&format!("bad_custom_{tag}.avpp"));
        let manifest = DocumentManifest {
            schema_version: AVPP_SCHEMA_VERSION,
            app_version: "0.2.0-beta.1".to_string(),
            canvas_preset: CanvasSizePreset::Custom {
                width: bad_w,
                height: bad_h,
            },
            width: bad_w,
            height: bad_h,
            px_per_mm: 12.0,
            support_kind: SupportKind::ColdPressCotton,
            support_warmth: 0.35,
            support_seed: 0x51A7_E90D,
            pigment_set: PigmentSetKind::Classic14,
            custom_pigments: Vec::new(),
            active_layer_index: 0,
            layers: vec![LayerInfo {
                id: 1,
                name: "Capa 1".to_string(),
                visible: true,
                opacity: 1.0,
                locked: false,
                wet_state: LayerWetState::Dry,
                has_graphite: false,
                has_paint: false,
                has_mask: false,
                blend_mode: engine_core::LayerBlendMode::Normal,
            }],
        };
        let manifest_bytes = serde_json::to_vec(&manifest).unwrap();
        write_raw_zip_entries(
            &bad_path,
            &[
                ("manifest.json", &manifest_bytes),
                ("preview.png", &preview_png),
                ("palette/mixing_tray.lz4", &empty_tray_blob),
            ],
        );
        assert!(
            load_avpp(&bad_path).is_err(),
            "bad custom manifest ({tag}: {bad_w}x{bad_h}) must be rejected"
        );
    }
}
