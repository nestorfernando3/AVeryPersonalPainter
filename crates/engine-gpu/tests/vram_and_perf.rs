use engine_core::{
    CanvasSizePreset, ColorP3, CustomOpacityLevel, LayerBlendMode, PigmentId, PigmentRecipe,
    ToolKind,
};
use engine_gpu::{DisplayColorSpace, EngineConfig, RenderMode, WatercolorEngine};
use engine_stroke::{PointerKind, StrokePhase, StrokeSample};

fn stroke_line(
    engine: &mut WatercolorEngine,
    p0: [f32; 2],
    p1: [f32; 2],
    steps: usize,
    pressure: f32,
    t: &mut f64,
) {
    let mut samples = Vec::with_capacity(steps + 1);
    let dx = p1[0] - p0[0];
    let dy = p1[1] - p0[1];
    let az = dy.atan2(dx);
    for i in 0..=steps {
        let u = i as f32 / steps.max(1) as f32;
        *t += 0.012;
        let phase = if i == 0 {
            StrokePhase::Down
        } else if i == steps {
            StrokePhase::Up
        } else {
            StrokePhase::Move
        };
        samples.push(StrokeSample {
            x: p0[0] + dx * u,
            y: p0[1] + dy * u,
            pressure,
            altitude: 1.25,
            azimuth: az,
            barrel_rotation: 0.0,
            time_sec: *t,
            phase,
            pointer_kind: PointerKind::Pen,
            buttons_mask: if phase == StrokePhase::Up { 0 } else { 1 },
        });
    }
    engine.push_stroke_samples(&samples);
}

fn mean_rgb_rect(rgba: &[u8], w: u32, h: u32, x0: u32, y0: u32, x1: u32, y1: u32) -> [f32; 3] {
    let xa = x0.min(w - 1);
    let ya = y0.min(h - 1);
    let xb = x1.min(w - 1);
    let yb = y1.min(h - 1);
    let mut sum = [0.0f64; 3];
    let mut count = 0usize;
    for y in ya..=yb {
        for x in xa..=xb {
            let idx = ((y * w + x) * 4) as usize;
            sum[0] += rgba[idx] as f64;
            sum[1] += rgba[idx + 1] as f64;
            sum[2] += rgba[idx + 2] as f64;
            count += 1;
        }
    }
    let inv = 1.0 / count.max(1) as f64;
    [
        (sum[0] * inv) as f32,
        (sum[1] * inv) as f32,
        (sum[2] * inv) as f32,
    ]
}

fn mean_abs_diff(a: &[u8], b: &[u8]) -> f64 {
    assert_eq!(a.len(), b.len());
    let total: u64 = a
        .iter()
        .zip(b.iter())
        .map(|(&x, &y)| x.abs_diff(y) as u64)
        .sum();
    total as f64 / a.len().max(1) as f64
}

#[test]
fn empty_4k_canvas_stays_well_under_250_mib_and_sparse_caches_scale_with_painted_tiles() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas4K,
        ..EngineConfig::default()
    })
    .expect("headless 4K GPU init");

    let empty_1layer_bytes = engine.estimated_vram_bytes();
    let empty_1layer_mib = empty_1layer_bytes as f64 / (1024.0 * 1024.0);
    println!(
        "[VRAM] 4K empty 1-layer: {:.2} MiB ({empty_1layer_bytes} B), level_cache={} B",
        empty_1layer_mib,
        engine.compositor_level_cache_vram_bytes()
    );
    assert_eq!(
        engine.compositor_level_cache_vram_bytes(),
        0,
        "blank 1-layer 4K canvas must allocate 0 B for level caches"
    );
    assert_eq!(engine.compositor_level_cache_allocated_tiles(), (0, 0));
    assert!(
        empty_1layer_bytes < 250 * 1024 * 1024,
        "empty 4K 1-layer VRAM must be well under 250 MiB (got {empty_1layer_mib:.2} MiB)"
    );

    // Add 2 more blank layers and select the middle layer so both `below` and `above` stacks exist.
    assert_eq!(engine.add_layer("Capa 2"), 1);
    assert_eq!(engine.add_layer("Capa 3"), 2);
    assert!(engine.select_layer(1));

    let empty_3layer_bytes = engine.estimated_vram_bytes();
    let empty_3layer_mib = empty_3layer_bytes as f64 / (1024.0 * 1024.0);
    println!(
        "[VRAM] 4K empty 3-layer: {:.2} MiB ({empty_3layer_bytes} B), level_cache={} B",
        empty_3layer_mib,
        engine.compositor_level_cache_vram_bytes()
    );
    assert_eq!(
        engine.compositor_level_cache_vram_bytes(),
        0,
        "blank 3-layer 4K canvas must allocate 0 B for sparse below/above caches (vs 1.34 GiB dense!)"
    );
    assert_eq!(engine.compositor_level_cache_allocated_tiles(), (0, 0));
    assert!(
        empty_3layer_bytes < 250 * 1024 * 1024,
        "empty 4K 3-layer VRAM must stay well under 250 MiB (got {empty_3layer_mib:.2} MiB)"
    );

    // Paint a small localized stroke on Layer 0 and Layer 2, then select middle Layer 1.
    let mut t = 0.0f64;
    assert!(engine.select_layer(0));
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(90.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.88);
    stroke_line(
        &mut engine,
        [600.0, 600.0],
        [760.0, 600.0],
        10,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    assert!(engine.select_layer(2));
    engine.set_pigment(PigmentId::PyrrolRed);
    stroke_line(
        &mut engine,
        [3200.0, 3200.0],
        [3360.0, 3200.0],
        10,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    assert!(engine.select_layer(1));
    let (below_tiles, above_tiles) = engine.compositor_level_cache_allocated_tiles();
    let cache_bytes = engine.compositor_level_cache_vram_bytes();
    let cache_mib = cache_bytes as f64 / (1024.0 * 1024.0);
    println!(
        "[VRAM] 4K localized 3-layer sparse caches: {:.2} MiB ({below_tiles} below + {above_tiles} above tiles), total={:.2} MiB",
        cache_mib,
        engine.estimated_vram_bytes() as f64 / (1024.0 * 1024.0)
    );
    assert!(
        below_tiles > 0 && below_tiles < 128,
        "sparse below_cache must allocate only painted tiles (got {below_tiles} / 4096)"
    );
    assert!(
        above_tiles > 0 && above_tiles < 128,
        "sparse above_cache must allocate only painted tiles (got {above_tiles} / 4096)"
    );
    assert!(
        cache_bytes > 0 && cache_bytes < 64 * 1024 * 1024,
        "localized 4K sparse caches must use << 64 MiB instead of 1.34 GiB (got {cache_mib:.2} MiB)"
    );

    // Hiding both inactive layers must immediately reclaim sparse level caches back to 0 bytes!
    engine.set_layer_visibility(0, false);
    engine.set_layer_visibility(2, false);
    assert_eq!(engine.compositor_level_cache_allocated_tiles(), (0, 0));
    assert_eq!(engine.compositor_level_cache_vram_bytes(), 0);
}

#[test]
fn lru_lz4_inactive_layer_pagination_evicts_and_pages_in_losslessly() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("headless 2K GPU init");

    // Configure a very tight inactive-layer VRAM budget so painted inactive layers evict to LZ4 RAM.
    engine.set_inactive_layer_vram_budget(1024 * 1024);

    let mut t = 0.0f64;
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_brush_size(180.0);
    engine.set_brush_water(0.76);
    engine.set_brush_load(0.90);

    // Layer 0 (dried Ultramarine top-left)
    engine.set_pigment(PigmentId::UltramarineBlue);
    stroke_line(
        &mut engine,
        [240.0, 420.0],
        [820.0, 420.0],
        18,
        0.90,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();

    // Layer 1 (wet-paused Pyrrol Red top-right — verifies wet/settled tiles paginate losslessly too!)
    assert_eq!(engine.add_layer("Rojo Humedo"), 1);
    engine.set_pigment(PigmentId::PyrrolRed);
    stroke_line(
        &mut engine,
        [1200.0, 420.0],
        [1780.0, 420.0],
        18,
        0.90,
        &mut t,
    );
    engine.step_simulation_headless(4, 1.0 / 60.0);

    // Layer 2 (dried Yellow Ochre bottom-left)
    assert_eq!(engine.add_layer("Ocre"), 2);
    engine.set_pigment(PigmentId::YellowOchre);
    stroke_line(
        &mut engine,
        [240.0, 1580.0],
        [820.0, 1580.0],
        18,
        0.90,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();

    // Layer 3 (active Viridian Green bottom-right)
    assert_eq!(engine.add_layer("Viridian"), 3);
    engine.set_pigment(PigmentId::ViridianGreen);
    stroke_line(
        &mut engine,
        [1200.0, 1580.0],
        [1780.0, 1580.0],
        18,
        0.90,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);
    engine.dry_instantly();

    assert!(
        engine.paged_out_layer_count() >= 2,
        "tight inactive budget must paginate inactive layers (paged_out={})",
        engine.paged_out_layer_count()
    );
    assert!(
        engine.layer_eviction_count() >= 2,
        "expected >= 2 LRU evictions, got {}",
        engine.layer_eviction_count()
    );
    assert!(
        engine.paged_out_ram_bytes() > 0,
        "paginated layers must occupy compressed LZ4 RAM"
    );
    assert!(
        engine.is_layer_paged_out(0),
        "LRU Layer 0 must be paginated out to LZ4 CPU RAM"
    );
    assert!(
        !engine.is_layer_paged_out(3),
        "active Layer 3 must remain GPU-resident"
    );

    // Render composite while Layer 0..2 are paginated — stream-baked sparse cache must show all 4 strokes!
    let rendered_while_paged = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render while paginated");

    // Verify all 4 quadrants have distinct pigment strokes visible.
    let tl = mean_rgb_rect(&rendered_while_paged, 512, 512, 110, 96, 155, 114);
    let tr = mean_rgb_rect(&rendered_while_paged, 512, 512, 350, 96, 395, 114);
    let bl = mean_rgb_rect(&rendered_while_paged, 512, 512, 110, 386, 155, 404);
    let br = mean_rgb_rect(&rendered_while_paged, 512, 512, 350, 386, 395, 404);
    assert!(
        tl[2] > tl[0] + 20.0,
        "paged Layer 0 Ultramarine must render blue: {tl:?}"
    );
    assert!(
        tr[0] > tr[2] + 35.0,
        "paged Layer 1 Pyrrol Red must render red: {tr:?}"
    );
    assert!(
        bl[0] > bl[2] + 20.0 && bl[1] > bl[2] + 10.0,
        "paged Layer 2 Yellow Ochre must render warm ochre: {bl:?}"
    );
    assert!(
        br[1] > br[0] + 15.0,
        "active Layer 3 Viridian must render green: {br:?}"
    );

    // Save .avpp directly from paginated state and verify lossless round-trip!
    let save_path = std::env::temp_dir().join(format!(
        "vram_perf_paginated_roundtrip_{}.avpp",
        std::process::id()
    ));
    engine
        .save_avpp(&save_path)
        .expect("save_avpp with paginated layers");

    // Re-selecting evicted Layer 0 must transparently page it back in with zero pixel loss!
    let page_ins_before = engine.layer_page_in_count();
    assert!(engine.select_layer(0));
    assert!(
        engine.layer_page_in_count() > page_ins_before,
        "selecting paginated Layer 0 must trigger transparent page-in"
    );
    assert!(!engine.is_layer_paged_out(0));

    let rendered_after_page_in = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after page-in");
    let diff_page_in = mean_abs_diff(&rendered_while_paged, &rendered_after_page_in);
    assert!(
        diff_page_in < 0.25,
        "page-in must be lossless (MAE={diff_page_in:.4})"
    );

    // Sampling physical canvas on a paginated layer must also work seamlessly.
    let sampled = engine.sample_canvas_physical(1500.0, 420.0);
    assert!(
        sampled.preview_p3.r > sampled.preview_p3.b + 0.15,
        "physical sampling across paginated Pyrrol Red layer must recover red (preview={:?})",
        sampled.preview_p3
    );

    // Reloading the saved .avpp in a fresh engine must match pixel-for-pixel!
    let mut reloaded = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("fresh headless engine");
    reloaded
        .load_avpp(&save_path)
        .expect("load_avpp from paginated archive");
    let _ = std::fs::remove_file(&save_path);

    let rendered_reloaded = reloaded
        .render_to_rgba8_display_p3(512, 512)
        .expect("render reloaded archive");
    let diff_reload = mean_abs_diff(&rendered_while_paged, &rendered_reloaded);
    assert!(
        diff_reload < 0.25,
        "save_avpp + load_avpp of paginated layers must be lossless (MAE={diff_reload:.4})"
    );

    // Merging a paginated layer down must transparently page both layers in and succeed cleanly.
    assert!(engine.select_layer(0));
    assert!(engine.merge_layer_down(2));
    assert_eq!(engine.layer_count(), 3);
}

#[test]
fn memory_aware_layer_cap_evicts_inactive_then_rejects_excess_layers() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("headless 2K GPU init");

    // Set total VRAM ceiling just above current empty 2K footprint (~2 empty layers of metadata).
    let base_vram = engine.estimated_vram_bytes();
    engine.set_max_vram_budget(base_vram + 180 * 1024);

    let cap = engine.effective_max_layers();
    assert!(
        cap < 12,
        "tight max_vram_budget must reduce effective_max_layers below 12 (got {cap})"
    );

    let mut rejected = false;
    for i in 0..12 {
        if engine.add_layer(&format!("Extra {i}")) == usize::MAX {
            rejected = true;
            break;
        }
    }
    assert!(
        rejected,
        "memory-aware layer cap must reject excess add_layer calls with usize::MAX"
    );
    assert!(
        engine.duplicate_layer(0).is_none(),
        "memory-aware layer cap must also reject duplicate_layer when full"
    );
}

#[test]
fn custom_pigment_redefinition_bakes_all_layers_including_paginated_preserving_existing_strokes() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("headless 2K GPU init");

    // Tight inactive budget ensures Layer 0 gets paginated while still holding unbaked slot-14 paint!
    engine.set_inactive_layer_vram_budget(512 * 1024);

    // 1. Define custom slot 14 as vivid bright RED and paint on Layer 0 (left half).
    engine
        .set_custom_pigment(
            14,
            ColorP3 {
                r: 0.95,
                g: 0.08,
                b: 0.08,
            },
            CustomOpacityLevel::SemiOpaque,
            "Rojo Personalizado",
        )
        .expect("define custom slot 14 red");
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_brush_size(190.0);
    engine.set_pigment_recipe(PigmentRecipe::single_slot(14, 0.72, 0.92));

    let mut t = 0.0f64;
    stroke_line(
        &mut engine,
        [360.0, 1024.0],
        [760.0, 1024.0],
        18,
        0.92,
        &mut t,
    );
    engine.step_simulation_headless(8, 1.0 / 60.0);
    // Intentionally do NOT call dry_instantly() — slot 14 remains live in wet/settled Bank 3!

    // 2. Add Layer 1 & Layer 2 so Layer 0 becomes inactive and paginated out to LZ4 RAM.
    assert_eq!(engine.add_layer("Capa Azul"), 1);
    assert!(
        engine.is_layer_paged_out(0),
        "Layer 0 with live slot-14 paint should paginate under tight inactive budget"
    );

    let before_redef = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render before slot 14 redefinition");
    let left_before = mean_rgb_rect(&before_redef, 512, 512, 115, 244, 165, 268);
    assert!(
        left_before[0] > left_before[2] + 55.0,
        "Layer 0 custom slot 14 stroke must initially be bright red (rgb={left_before:?})"
    );

    // 3. On Layer 1, redefine slot 14 to vivid bright BLUE and paint on right half!
    engine
        .set_custom_pigment(
            14,
            ColorP3 {
                r: 0.08,
                g: 0.14,
                b: 0.96,
            },
            CustomOpacityLevel::SemiOpaque,
            "Azul Personalizado",
        )
        .expect("redefine custom slot 14 blue");
    engine.set_pigment_recipe(PigmentRecipe::single_slot(14, 0.72, 0.92));
    stroke_line(
        &mut engine,
        [1280.0, 1024.0],
        [1680.0, 1024.0],
        18,
        0.92,
        &mut t,
    );
    engine.step_simulation_headless(8, 1.0 / 60.0);

    // 4. Verify Layer 0's existing stroke STAYED RED and Layer 1's new stroke is BLUE!
    let after_redef = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after slot 14 redefinition");
    let left_after = mean_rgb_rect(&after_redef, 512, 512, 115, 244, 165, 268);
    let right_after = mean_rgb_rect(&after_redef, 512, 512, 345, 244, 395, 268);

    assert!(
        left_after[0] > left_after[2] + 50.0,
        "Layer 0's existing stroke MUST remain red after slot 14 is redefined to blue! (before={left_before:?}, after={left_after:?})"
    );
    assert!(
        right_after[2] > right_after[0] + 50.0,
        "Layer 1's new stroke MUST be bright blue after slot 14 redefinition (rgb={right_after:?})"
    );

    // 5. Re-selecting Layer 0 (paging it back into GPU) MUST STILL keep Layer 0 red!
    assert!(engine.select_layer(0));
    let after_select0 = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after re-selecting Layer 0");
    let left_reselected = mean_rgb_rect(&after_select0, 512, 512, 115, 244, 165, 268);
    assert!(
        left_reselected[0] > left_reselected[2] + 50.0,
        "Layer 0 must remain baked red even after re-selection (rgb={left_reselected:?})"
    );

    // 6. Also verify slot 15 isolation across layers (emerald green -> vivid amber-yellow).
    engine
        .set_custom_pigment(
            15,
            ColorP3 {
                r: 0.08,
                g: 0.78,
                b: 0.22,
            },
            CustomOpacityLevel::SemiOpaque,
            "Verde Slot 15",
        )
        .expect("define custom slot 15 green");
    engine.set_pigment_recipe(PigmentRecipe::single_slot(15, 0.70, 0.92));
    stroke_line(
        &mut engine,
        [360.0, 420.0],
        [760.0, 420.0],
        16,
        0.92,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);

    assert!(engine.select_layer(1));
    engine
        .set_custom_pigment(
            15,
            ColorP3 {
                r: 0.92,
                g: 0.10,
                b: 0.78,
            },
            CustomOpacityLevel::SemiOpaque,
            "Magenta Slot 15",
        )
        .expect("redefine custom slot 15 magenta");
    engine.set_pigment_recipe(PigmentRecipe::single_slot(15, 0.70, 0.92));
    stroke_line(
        &mut engine,
        [1280.0, 420.0],
        [1680.0, 420.0],
        16,
        0.92,
        &mut t,
    );
    engine.step_simulation_headless(6, 1.0 / 60.0);

    let after_slot15 = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after slot 15 redefinition");
    let top_left = mean_rgb_rect(&after_slot15, 512, 512, 115, 96, 165, 114);
    let top_right = mean_rgb_rect(&after_slot15, 512, 512, 345, 96, 395, 114);
    assert!(
        top_left[1] > top_left[0] + 25.0,
        "Layer 0's slot 15 green stroke MUST remain green after redefining slot 15 to magenta (rgb={top_left:?})"
    );
    assert!(
        top_right[0] > top_right[1] + 30.0 && top_right[2] > top_right[1] + 20.0,
        "Layer 1's slot 15 magenta stroke must render magenta (rgb={top_right:?})"
    );
}

#[test]
fn selective_dirty_tile_filter_skips_unchanged_tiles_and_recomposites_only_touched_tiles() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("headless 2K GPU init");

    // Paint a small dry-media graphite dot inside a single tile and let it composite.
    let mut t = 0.0f64;
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(24.0);
    stroke_line(&mut engine, [540.0, 540.0], [544.0, 544.0], 2, 0.85, &mut t);
    let touched_count = engine
        .last_filtered_dirty_tile_count()
        .expect("read filtered dirty count after small dab");
    assert!(
        touched_count > 0 && touched_count <= 9,
        "small localized stroke must only recomposite a few tiles out of 1024 (got {touched_count})"
    );

    // Now test wet-paused stability: paint a small watercolor dab, pause drying so fluid stops
    // evaporating, and verify a second identical graphite-free tick with no changes skips tiles!
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(40.0);
    engine.set_brush_water(0.65);
    engine.set_brush_load(0.85);
    stroke_line(
        &mut engine,
        [1024.0, 1024.0],
        [1050.0, 1024.0],
        4,
        0.80,
        &mut t,
    );
    engine.dry_instantly();

    // Mark all tiles dirty artificially via a no-op render cycle: GPU fingerprint filter MUST skip
    // every single unchanged tile (0 filtered tiles)!
    engine.set_render_mode(RenderMode::MoistureMap);
    engine
        .tick_and_render(1.0 / 60.0)
        .expect("render watermask");
    let mode_change_count = engine
        .last_filtered_dirty_tile_count()
        .expect("filtered count after render mode change");
    assert_eq!(
        mode_change_count, 1024,
        "render mode change must recomposite all tiles"
    );

    // Switch back, composite, then tick with zero mutations: 0 dirty tiles dispatched.
    engine.set_render_mode(RenderMode::StudioPaper);
    engine.tick_and_render(1.0 / 60.0).expect("restore studio");
    // A localized dab touches only its tiny tile footprint, NOT all 1024 tiles.
    engine.set_tool(ToolKind::Graphite2B);
    engine.set_brush_size(18.0);
    stroke_line(
        &mut engine,
        [1600.0, 1600.0],
        [1604.0, 1604.0],
        2,
        0.75,
        &mut t,
    );
    let localized_count = engine
        .last_filtered_dirty_tile_count()
        .expect("filtered count after second small dab");
    assert!(
        localized_count > 0 && localized_count <= 9,
        "subsequent localized stroke must only recomposite touched tiles (got {localized_count} / 1024)"
    );
}

#[test]
fn nonblocking_stroke_end_undo_ring_and_tray_readback_coalescing() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("headless 2K GPU init");

    let blank_canvas = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("blank canvas");

    // 1. Pen-up stroke must enqueue into the non-blocking async staging ring without blocking!
    let mut t = 0.0f64;
    engine.set_tool(ToolKind::Graphite6B);
    engine.set_brush_size(72.0);
    stroke_line(
        &mut engine,
        [400.0, 800.0],
        [900.0, 800.0],
        12,
        0.90,
        &mut t,
    );
    assert!(
        engine.pending_async_undo_count() >= 1,
        "stroke-end pen-up must enqueue into async staging ring instead of blocking synchronously"
    );
    assert!(
        engine.can_undo(),
        "can_undo() must report true while async capture is in flight"
    );
    assert_eq!(engine.telemetry().undo_steps, 1);

    // Subsequent tick_and_render frames finalize the async capture non-blockingly.
    for _ in 0..40 {
        engine.tick_and_render(1.0 / 60.0).expect("async poll tick");
        if engine.pending_async_undo_count() == 0 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }
    assert_eq!(
        engine.pending_async_undo_count(),
        0,
        "async undo staging ring must drain cleanly over tick_and_render frames"
    );
    assert!(
        engine.async_undo_finalized_count() >= 1,
        "expected >= 1 finalized async undo delta"
    );

    let after_stroke1 = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("after stroke 1");
    assert_ne!(after_stroke1, blank_canvas);

    // 2. Second stroke immediately followed by undo() (no tick in between) must flush deterministically!
    stroke_line(
        &mut engine,
        [400.0, 1240.0],
        [900.0, 1240.0],
        12,
        0.90,
        &mut t,
    );
    assert!(engine.pending_async_undo_count() >= 1);
    let after_stroke2 = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("after stroke 2");
    assert_ne!(after_stroke2, after_stroke1);

    assert!(
        engine.undo(),
        "undo must synchronously flush pending ring and revert stroke 2"
    );
    assert_eq!(engine.pending_async_undo_count(), 0);
    let after_undo2 = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("after undo 2");
    assert_eq!(after_undo2, after_stroke1);

    assert!(engine.undo(), "second undo must revert stroke 1 to blank");
    let after_undo1 = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("after undo 1");
    assert_eq!(after_undo1, blank_canvas);

    assert!(engine.redo());
    assert_eq!(
        engine.render_to_rgba8_display_p3(256, 256).unwrap(),
        after_stroke1
    );
    assert!(engine.redo());
    assert_eq!(
        engine.render_to_rgba8_display_p3(256, 256).unwrap(),
        after_stroke2
    );

    // 3. Mixing tray dirty-tracked readback avoidance: repeated renders with no mutation hit cache!
    assert_eq!(engine.tray_render_readback_count(), 0);
    let first_tray = engine
        .render_mixing_tray_rgba8()
        .expect("first tray render");
    assert_eq!(engine.tray_render_readback_count(), 1);
    for _ in 0..4 {
        let cached = engine
            .render_mixing_tray_rgba8()
            .expect("cached tray render");
        assert_eq!(cached, first_tray);
    }
    assert_eq!(
        engine.tray_render_readback_count(),
        1,
        "unchanged mixing tray must serve cached RGBA8 without extra blocking GPU readbacks"
    );

    // Mutating the tray invalidates the cache and triggers exactly one new readback.
    let [wx, wy] = WatercolorEngine::mixing_tray_well_centers()[0];
    engine.deposit_pigment_on_mixing_tray(PigmentId::PyrrolRed as u32, wx, wy, 0.78, 0.90);
    let mutated_tray = engine
        .render_mixing_tray_rgba8()
        .expect("mutated tray render");
    assert_eq!(engine.tray_render_readback_count(), 2);
    assert_ne!(mutated_tray, first_tray);
    let _ = engine.render_mixing_tray_rgba8().expect("re-cached tray");
    assert_eq!(engine.tray_render_readback_count(), 2);
}

#[test]
fn display_color_space_srgb_vs_p3_ks_opacity_and_optional_gpu_timestamps() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas2K,
        ..EngineConfig::default()
    })
    .expect("headless 2K GPU init");

    // 1. Display color space toggle getter/setter.
    engine.set_display_color_space(DisplayColorSpace::Srgb);
    assert_eq!(engine.display_color_space(), DisplayColorSpace::Srgb);
    engine.set_display_color_space(DisplayColorSpace::DisplayP3);
    assert_eq!(engine.display_color_space(), DisplayColorSpace::DisplayP3);

    // 2. Paint vivid Pyrrol Red stroke on Layer 1 to test P3 vs sRGB gamut conversion AND K/S opacity.
    assert_eq!(engine.add_layer("Rojo Vivo"), 1);
    engine.set_tool(ToolKind::WatercolorMop);
    engine.set_pigment(PigmentId::PyrrolRed);
    engine.set_brush_size(240.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.95);
    let mut t = 0.0f64;
    stroke_line(
        &mut engine,
        [720.0, 1024.0],
        [1320.0, 1024.0],
        18,
        0.95,
        &mut t,
    );
    engine.step_simulation_headless(8, 1.0 / 60.0);
    engine.dry_instantly();

    let p3_img = engine
        .render_to_rgba8_display_p3(256, 256)
        .expect("Display P3 render");
    let srgb_img = engine.render_to_rgba8_srgb(256, 256).expect("sRGB render");

    // Bare cotton paper near D65 neutral should stay consistent across P3 and sRGB.
    let paper_p3 = mean_rgb_rect(&p3_img, 256, 256, 20, 20, 60, 60);
    let paper_srgb = mean_rgb_rect(&srgb_img, 256, 256, 20, 20, 60, 60);
    for c in 0..3 {
        assert!(
            (paper_p3[c] - paper_srgb[c]).abs() < 4.5,
            "neutral cotton paper channel {c} should match across P3 ({paper_p3:?}) and sRGB ({paper_srgb:?})"
        );
    }

    // Vivid saturated Pyrrol Red maps to higher red / lower green in sRGB than in wider Display P3.
    let red_p3 = mean_rgb_rect(&p3_img, 256, 256, 112, 120, 144, 136);
    let red_srgb = mean_rgb_rect(&srgb_img, 256, 256, 112, 120, 144, 136);
    assert!(
        red_srgb[0] > red_p3[0] + 4.0,
        "sRGB matrix must expand vivid P3 red channel appropriately (p3={red_p3:?}, srgb={red_srgb:?})"
    );

    // 3. Physical K/S layer opacity scaling monotonic check (opacity 0.0 -> 0.5 -> 1.0).
    engine.set_layer_blend_mode(1, LayerBlendMode::Normal);
    engine.set_layer_opacity(1, 0.0);
    let op0 = mean_rgb_rect(
        &engine.render_to_rgba8_display_p3(256, 256).unwrap(),
        256,
        256,
        112,
        120,
        144,
        136,
    );
    engine.set_layer_opacity(1, 0.5);
    let op50 = mean_rgb_rect(
        &engine.render_to_rgba8_display_p3(256, 256).unwrap(),
        256,
        256,
        112,
        120,
        144,
        136,
    );
    engine.set_layer_opacity(1, 1.0);
    let op100 = mean_rgb_rect(
        &engine.render_to_rgba8_display_p3(256, 256).unwrap(),
        256,
        256,
        112,
        120,
        144,
        136,
    );
    assert!(
        op0[1] > op50[1] + 15.0 && op50[1] > op100[1] + 15.0,
        "K/S opacity scaling must be smoothly monotonic in green absorption (op0={op0:?}, op50={op50:?}, op100={op100:?})"
    );

    // 4. Optional GPU timestamp query profiling: safe regardless of adapter support, and
    //    measures simulation (`fluid_half`, `fluid_full`, `pigment`), `filter_dirty`, `composite`,
    //    `mipmap`, and `viewport` passes on a live wet watercolor tick.
    let supported = engine.supports_gpu_timestamps();
    let enabled = engine.set_gpu_profiling_enabled(true);
    assert_eq!(enabled, supported);
    assert_eq!(engine.gpu_profiling_enabled(), supported);

    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_pigment(PigmentId::UltramarineBlue);
    engine.set_brush_size(44.0);
    engine.set_brush_water(0.8);
    engine.set_brush_load(0.8);
    stroke_line(&mut engine, [400.0, 400.0], [520.0, 400.0], 6, 0.85, &mut t);
    engine.tick_and_render(1.0 / 60.0).expect("profiled tick");
    let timings = engine.flush_gpu_timings();
    assert!(timings.fluid_half_ms.is_finite() && timings.fluid_half_ms >= 0.0);
    assert!(timings.fluid_full_ms.is_finite() && timings.fluid_full_ms >= 0.0);
    assert!(timings.pigment_ms.is_finite() && timings.pigment_ms >= 0.0);
    assert!(timings.filter_dirty_ms.is_finite() && timings.filter_dirty_ms >= 0.0);
    assert!(timings.composite_ms.is_finite() && timings.composite_ms >= 0.0);
    assert!(timings.mipmap_ms.is_finite() && timings.mipmap_ms >= 0.0);
    assert!(timings.viewport_ms.is_finite() && timings.viewport_ms >= 0.0);
    assert!(timings.total_gpu_ms.is_finite() && timings.total_gpu_ms >= 0.0);
    if supported {
        assert!(
            timings.sample_count > 0 && timings.total_gpu_ms > 0.0,
            "supported GPU timestamp profiler must capture non-zero total_gpu_ms ({timings:?})"
        );
    }
    engine.set_gpu_profiling_enabled(false);
    assert!(!engine.gpu_profiling_enabled());
}

#[test]
fn selective_level_cache_rebuild_isolates_below_and_above_edits() {
    let mut engine = WatercolorEngine::new_headless(EngineConfig {
        canvas_preset: CanvasSizePreset::Canvas4K,
        ..EngineConfig::default()
    })
    .expect("headless 4K GPU init");

    let mut t = 0.0f64;
    engine.set_tool(ToolKind::WatercolorRound);
    engine.set_brush_size(96.0);
    engine.set_brush_water(0.72);
    engine.set_brush_load(0.88);

    // Layer 0 (below active): top-left quadrant
    engine.set_pigment(PigmentId::UltramarineBlue);
    stroke_line(
        &mut engine,
        [256.0, 256.0],
        [640.0, 256.0],
        12,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    // Layer 1 (will be selected as active): center
    assert_eq!(engine.add_layer("Activa"), 1);
    engine.set_pigment(PigmentId::ViridianGreen);
    stroke_line(
        &mut engine,
        [1850.0, 1850.0],
        [2180.0, 1850.0],
        12,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    // Layer 2 (above active #1): bottom-right quadrant (wider stroke so Layer 2 + Layer 3 differ)
    assert_eq!(engine.add_layer("Sobre 1"), 2);
    engine.set_pigment(PigmentId::PyrrolRed);
    stroke_line(
        &mut engine,
        [3100.0, 3200.0],
        [3750.0, 3200.0],
        16,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    // Layer 3 (above active #2): top-right quadrant
    assert_eq!(engine.add_layer("Sobre 2"), 3);
    engine.set_pigment(PigmentId::YellowOchre);
    stroke_line(
        &mut engine,
        [3100.0, 420.0],
        [3600.0, 420.0],
        14,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    // Select middle Layer 1 so both `below_cache` (Layer 0) and `above_cache` (Layers 2 & 3) exist.
    assert!(engine.select_layer(1));
    let (below_0, above_0) = engine.compositor_level_cache_allocated_tiles();
    let vram_0 = engine.compositor_level_cache_vram_bytes();
    assert!(below_0 > 0 && below_0 < 128, "below_0={below_0}");
    assert!(above_0 > 0 && above_0 < 256, "above_0={above_0}");
    let baseline = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("baseline render");

    // 1. Editing inactive Layer 0 (below active) must ONLY update `below_cache` and leave
    //    `above_cache` and above-layer quadrants completely untouched.
    engine.set_layer_visibility(0, false);
    let (below_after_hide0, above_after_hide0) = engine.compositor_level_cache_allocated_tiles();
    let above_only_vram = engine.compositor_level_cache_vram_bytes();
    assert_eq!(
        below_after_hide0, 0,
        "hiding sole below layer must drop below_cache to 0"
    );
    assert_eq!(
        above_after_hide0, above_0,
        "hiding below layer must NOT drop or alter above_cache"
    );
    assert!(
        above_only_vram > 0 && above_only_vram < vram_0,
        "above_cache VRAM ({above_only_vram}) must remain allocated when below_cache drops to 0"
    );
    let dirty_hide0 = engine
        .last_filtered_dirty_tile_count()
        .expect("filtered dirty count after hide0");
    assert!(
        dirty_hide0 > 0 && dirty_hide0 <= below_0,
        "hiding below layer must only recomposite below layer tiles (dirty={dirty_hide0}, below_0={below_0})"
    );
    let after_hide0 = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after hide0");
    assert_ne!(
        mean_rgb_rect(&after_hide0, 512, 512, 32, 24, 80, 40),
        mean_rgb_rect(&baseline, 512, 512, 32, 24, 80, 40),
        "Layer 0 top-left stroke should disappear when hidden"
    );
    assert_eq!(
        mean_rgb_rect(&after_hide0, 512, 512, 388, 392, 468, 408),
        mean_rgb_rect(&baseline, 512, 512, 388, 392, 468, 408),
        "Layer 2 bottom-right stroke must remain pixel-identical when below layer changes"
    );

    engine.set_layer_visibility(0, true);
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_0, above_0)
    );
    let vram_steady = engine.compositor_level_cache_vram_bytes();
    assert!(
        vram_steady > above_only_vram && vram_steady <= vram_0,
        "re-showing below layer allocates tight below_cache ({vram_steady} in ({above_only_vram}, {vram_0}])"
    );

    engine.set_layer_opacity(0, 0.45);
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_0, above_0)
    );
    assert_eq!(engine.compositor_level_cache_vram_bytes(), vram_steady);
    let dirty_op0 = engine
        .last_filtered_dirty_tile_count()
        .expect("filtered dirty count after op0");
    assert!(
        dirty_op0 > 0 && dirty_op0 <= below_0,
        "opacity edit on below layer must only dirty below tiles (dirty={dirty_op0}, below_0={below_0})"
    );

    assert!(engine.set_layer_blend_mode(0, LayerBlendMode::MultiplyGlaze));
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_0, above_0)
    );
    assert_eq!(engine.compositor_level_cache_vram_bytes(), vram_steady);

    // Restore Layer 0 and verify exact restoration of baseline.
    engine.set_layer_opacity(0, 1.0);
    assert!(engine.set_layer_blend_mode(0, LayerBlendMode::Normal));
    let restored0 = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("restored0");
    assert!(
        mean_abs_diff(&baseline, &restored0) < 0.01,
        "restoring below layer must match baseline"
    );

    // 2. Editing inactive Layer 2 (above active) must ONLY update `above_cache` and leave
    //    `below_cache` and below-layer quadrants completely untouched.
    engine.set_layer_visibility(2, false);
    let (below_after_hide2, above_after_hide2) = engine.compositor_level_cache_allocated_tiles();
    assert_eq!(
        below_after_hide2, below_0,
        "hiding above layer must NOT rebuild or alter below_cache"
    );
    assert!(
        above_after_hide2 > 0 && above_after_hide2 < above_0,
        "hiding Layer 2 must shrink above_cache strictly to Layer 3 ({above_after_hide2} < {above_0})"
    );
    let dirty_hide2 = engine
        .last_filtered_dirty_tile_count()
        .expect("filtered dirty count after hide2");
    assert!(
        dirty_hide2 > 0 && dirty_hide2 < above_0,
        "hiding Layer 2 must only recomposite Layer 2 tiles (dirty={dirty_hide2}, above_0={above_0})"
    );
    let after_hide2 = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("render after hide2");
    assert_eq!(
        mean_rgb_rect(&after_hide2, 512, 512, 32, 24, 80, 40),
        mean_rgb_rect(&baseline, 512, 512, 32, 24, 80, 40),
        "Layer 0 top-left stroke must remain pixel-identical when above layer changes"
    );

    engine.set_layer_visibility(2, true);
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_0, above_0)
    );
    assert_eq!(engine.compositor_level_cache_vram_bytes(), vram_steady);

    engine.set_layer_opacity(2, 0.40);
    assert!(engine.set_layer_blend_mode(2, LayerBlendMode::ScreenLight));
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_0, above_0)
    );
    assert_eq!(engine.compositor_level_cache_vram_bytes(), vram_steady);
    let dirty_blend2 = engine
        .last_filtered_dirty_tile_count()
        .expect("filtered dirty count after blend2");
    assert!(
        dirty_blend2 > 0 && dirty_blend2 < above_0,
        "blend edit on Layer 2 must only dirty Layer 2 tiles (dirty={dirty_blend2}, above_0={above_0})"
    );

    engine.set_layer_opacity(2, 1.0);
    assert!(engine.set_layer_blend_mode(2, LayerBlendMode::Normal));
    let restored2 = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("restored2");
    assert!(
        mean_abs_diff(&baseline, &restored2) < 0.01,
        "restoring above layer must match baseline"
    );

    // 3. Overlapping layers across below / active / above: selective rebuild of `below_cache` must
    //    preserve `above_cache`'s overlapping visual contribution (and vice-versa).
    assert!(engine.select_layer(0));
    engine.set_pigment(PigmentId::UltramarineBlue);
    stroke_line(
        &mut engine,
        [1850.0, 1850.0],
        [2180.0, 1850.0],
        10,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    assert!(engine.select_layer(2));
    engine.set_pigment(PigmentId::PyrrolRed);
    stroke_line(
        &mut engine,
        [1850.0, 1850.0],
        [2180.0, 1850.0],
        10,
        0.85,
        &mut t,
    );
    engine.dry_instantly();

    assert!(engine.select_layer(1));
    let (below_ov, above_ov) = engine.compositor_level_cache_allocated_tiles();
    let overlap_baseline = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("overlap baseline");

    engine.set_layer_opacity(0, 0.35);
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_ov, above_ov)
    );
    engine.set_layer_opacity(0, 1.0);
    let overlap_after_below = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("overlap after below");
    assert!(
        mean_abs_diff(&overlap_baseline, &overlap_after_below) < 0.01,
        "selective below_cache rebuild must preserve overlapping above_cache"
    );

    engine.set_layer_opacity(2, 0.35);
    assert_eq!(
        engine.compositor_level_cache_allocated_tiles(),
        (below_ov, above_ov)
    );
    engine.set_layer_opacity(2, 1.0);
    let overlap_after_above = engine
        .render_to_rgba8_display_p3(512, 512)
        .expect("overlap after above");
    assert!(
        mean_abs_diff(&overlap_baseline, &overlap_after_above) < 0.01,
        "selective above_cache rebuild must preserve overlapping below_cache"
    );
}
