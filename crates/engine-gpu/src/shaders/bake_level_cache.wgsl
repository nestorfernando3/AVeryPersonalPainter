// Builds sparse tile-backed `below_cache` or `above_cache`:
//   - `out_rt_atlas`: 4-slice `Rgba16Float` tiled 2D array texture sized strictly to painted tiles:
//       slice 0 = R_lo (bands 0..3)
//       slice 1 = R_hi (bands 4..7)
//       slice 2 = T_lo (bands 0..3)
//       slice 3 = T_hi (bands 4..7)
//   - `out_aux_buf`: compact 2-channel (`Rg16Float` packed `u32`, 4 bytes/px = 16 KiB/tile)
//       storage buffer holding `(wet_optical, burnish)` strictly for allocated painted tiles.
// Dispatches `(TILE_SIZE/8, TILE_SIZE/8, tile_count)` over ONLY the non-empty stack tiles!
//
// Blend modes:
//   - `LAYER_BLEND_NORMAL (0)`: Exact physical Kubelka (1948) stratified glazing.
//   - `LAYER_BLEND_MULTIPLY_GLAZE (1)`: Artistic (non-physical) subtractive glaze blend mode.
//   - `LAYER_BLEND_SCREEN_LIGHT (2)`: Artistic (non-physical) luminous highlight lift blend mode.

struct LevelCacheUniforms {
    canvas_w: u32,
    canvas_h: u32,
    grid_w: u32,
    grid_h: u32,

    tile_count: u32,
    atlas_cols: u32,
    has_prev: u32,
    blend_mode: u32,

    layer_opacity: f32,
    _pad1: f32,
    _pad2: f32,
    _pad3: f32,
};

@group(0) @binding(0) var<uniform> cache_u: LevelCacheUniforms;
@group(0) @binding(1) var<uniform> pigments: PigmentTable;

@group(0) @binding(2) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> fluid_full: array<u32>;

@group(0) @binding(4) var<storage, read> wet_conc0: array<u32>;
@group(0) @binding(5) var<storage, read> wet_conc1: array<u32>;
@group(0) @binding(6) var<storage, read> wet_conc2: array<u32>;
@group(0) @binding(7) var<storage, read> wet_conc3: array<u32>;

@group(0) @binding(8) var<storage, read> settled_conc0: array<u32>;
@group(0) @binding(9) var<storage, read> settled_conc1: array<u32>;
@group(0) @binding(10) var<storage, read> settled_conc2: array<u32>;
@group(0) @binding(11) var<storage, read> settled_conc3: array<u32>;

@group(0) @binding(12) var<storage, read> dry_rt_slab0: array<u32>;
@group(0) @binding(13) var<storage, read> dry_rt_slab1: array<u32>;
@group(0) @binding(14) var<storage, read> dry_rt_slab2: array<u32>;
@group(0) @binding(15) var<storage, read> dry_rt_slab3: array<u32>;

@group(0) @binding(16) var<storage, read> graphite: array<u32>;
@group(0) @binding(17) var<storage, read> bake_tiles: array<u32>;

@group(0) @binding(18) var prev_rt_atlas: texture_2d_array<f32>;
@group(0) @binding(19) var<storage, read> prev_aux_buf: array<u32>;
@group(0) @binding(20) var out_rt_atlas: texture_storage_2d_array<rgba16float, write>;
@group(0) @binding(21) var<storage, read_write> out_aux_buf: array<u32>;

fn lc_scale_rt_vec4_ks(r_in: vec4<f32>, t_in: vec4<f32>, alpha: f32) -> array<vec4<f32>, 2> {
    if (all(r_in < vec4<f32>(1e-5)) && all(t_in > vec4<f32>(0.99999))) {
        return array<vec4<f32>, 2>(vec4<f32>(0.0), vec4<f32>(1.0));
    }
    let r = clamp(r_in, vec4<f32>(0.0), vec4<f32>(0.9999));
    let t = clamp(t_in, vec4<f32>(0.0), vec4<f32>(1.0) - r);
    let t_safe = max(t, vec4<f32>(1e-5));
    let r_safe = max(r, vec4<f32>(1e-5));

    // Exact Kubelka (1948) inverse `(R, T) -> (K, S)` scaled by optical thickness `alpha`.
    let a = max((vec4<f32>(1.0) + r * r - t * t) / (2.0 * r_safe), vec4<f32>(1.0));
    let b = sqrt(max(a * a - vec4<f32>(1.0), vec4<f32>(0.0)));
    let br_over_t = (b * r) / t_safe;
    let bs = log(br_over_t + sqrt(br_over_t * br_over_t + vec4<f32>(1.0)));

    let low_b = b < vec4<f32>(1e-4);
    let s_general = bs / max(b, vec4<f32>(1e-4));
    let s_pure_scatter = r / t_safe;
    var s = select(s_general, s_pure_scatter, low_b);
    var k = max(a - vec4<f32>(1.0), vec4<f32>(0.0)) * s;

    let low_r = r < vec4<f32>(1e-5);
    s = select(s, vec4<f32>(0.0), low_r);
    k = select(k, -log(t_safe), low_r);

    let is_clear = low_r & (t > vec4<f32>(0.99999));
    k = select(k, vec4<f32>(0.0), is_clear);
    s = select(s, vec4<f32>(0.0), is_clear);

    return km_vec4_rt(k * alpha, s * alpha);
}

fn lc_scale_spectral_pair_ks(pair: SpectralPair8, opacity: f32) -> SpectralPair8 {
    let a = clamp(opacity, 0.0, 1.0);
    if (a >= 0.999) {
        return pair;
    }
    if (a <= 0.001) {
        return identity_spectral_pair();
    }
    let lo = lc_scale_rt_vec4_ks(pair.r_lo, pair.t_lo, a);
    let hi = lc_scale_rt_vec4_ks(pair.r_hi, pair.t_hi, a);
    return SpectralPair8(lo[0], hi[0], lo[1], hi[1]);
}

fn lc_read_dry_rt(slab_idx: u32, base: u32) -> SpectralPair8 {
    var w0 = 0u; var w1 = 0u; var w2 = 0u; var w3 = 0u;
    var w4 = 0u; var w5 = 0u; var w6 = 0u; var w7 = 0u;
    if (slab_idx == 0u) {
        w0 = dry_rt_slab0[base + 0u]; w1 = dry_rt_slab0[base + 1u];
        w2 = dry_rt_slab0[base + 2u]; w3 = dry_rt_slab0[base + 3u];
        w4 = dry_rt_slab0[base + 4u]; w5 = dry_rt_slab0[base + 5u];
        w6 = dry_rt_slab0[base + 6u]; w7 = dry_rt_slab0[base + 7u];
    } else if (slab_idx == 1u) {
        w0 = dry_rt_slab1[base + 0u]; w1 = dry_rt_slab1[base + 1u];
        w2 = dry_rt_slab1[base + 2u]; w3 = dry_rt_slab1[base + 3u];
        w4 = dry_rt_slab1[base + 4u]; w5 = dry_rt_slab1[base + 5u];
        w6 = dry_rt_slab1[base + 6u]; w7 = dry_rt_slab1[base + 7u];
    } else if (slab_idx == 2u) {
        w0 = dry_rt_slab2[base + 0u]; w1 = dry_rt_slab2[base + 1u];
        w2 = dry_rt_slab2[base + 2u]; w3 = dry_rt_slab2[base + 3u];
        w4 = dry_rt_slab2[base + 4u]; w5 = dry_rt_slab2[base + 5u];
        w6 = dry_rt_slab2[base + 6u]; w7 = dry_rt_slab2[base + 7u];
    } else {
        w0 = dry_rt_slab3[base + 0u]; w1 = dry_rt_slab3[base + 1u];
        w2 = dry_rt_slab3[base + 2u]; w3 = dry_rt_slab3[base + 3u];
        w4 = dry_rt_slab3[base + 4u]; w5 = dry_rt_slab3[base + 5u];
        w6 = dry_rt_slab3[base + 6u]; w7 = dry_rt_slab3[base + 7u];
    }
    return SpectralPair8(
        unpack_rgba16f(vec2<u32>(w0, w1)),
        unpack_rgba16f(vec2<u32>(w2, w3)),
        unpack_rgba16f(vec2<u32>(w4, w5)),
        unpack_rgba16f(vec2<u32>(w6, w7)),
    );
}

fn lc_read_wet(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    if (bank == 0u) { return max(unpack_rgba16f(vec2<u32>(wet_conc0[idx], wet_conc0[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 1u) { return max(unpack_rgba16f(vec2<u32>(wet_conc1[idx], wet_conc1[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 2u) { return max(unpack_rgba16f(vec2<u32>(wet_conc2[idx], wet_conc2[idx + 1u])), vec4<f32>(0.0)); }
    return max(unpack_rgba16f(vec2<u32>(wet_conc3[idx], wet_conc3[idx + 1u])), vec4<f32>(0.0));
}

fn lc_read_settled(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    if (bank == 0u) { return max(unpack_rgba16f(vec2<u32>(settled_conc0[idx], settled_conc0[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 1u) { return max(unpack_rgba16f(vec2<u32>(settled_conc1[idx], settled_conc1[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 2u) { return max(unpack_rgba16f(vec2<u32>(settled_conc2[idx], settled_conc2[idx + 1u])), vec4<f32>(0.0)); }
    return max(unpack_rgba16f(vec2<u32>(settled_conc3[idx], settled_conc3[idx + 1u])), vec4<f32>(0.0));
}

@compute @workgroup_size(8, 8, 1)
fn bake_level_cache(@builtin(global_invocation_id) gid: vec3<u32>) {
    let slot = gid.z;
    if (slot >= cache_u.tile_count) {
        return;
    }
    let lx = gid.x;
    let ly = gid.y;
    let tile_idx = bake_tiles[slot];

    let cols = max(cache_u.atlas_cols, 1u);
    let atlas_x = (slot % cols) * TILE_SIZE + lx;
    let atlas_y = (slot / cols) * TILE_SIZE + ly;
    let atlas_i = vec2<i32>(i32(atlas_x), i32(atlas_y));
    let aux_idx = slot * 4096u + ly * TILE_SIZE + lx;

    var bottom_rt = identity_spectral_pair();
    var bottom_aux = vec2<f32>(0.0);
    if (cache_u.has_prev != 0u) {
        bottom_rt = SpectralPair8(
            textureLoad(prev_rt_atlas, atlas_i, 0, 0),
            textureLoad(prev_rt_atlas, atlas_i, 1, 0),
            textureLoad(prev_rt_atlas, atlas_i, 2, 0),
            textureLoad(prev_rt_atlas, atlas_i, 3, 0),
        );
        bottom_aux = max(unpack_rg16f(prev_aux_buf[aux_idx]), vec2<f32>(0.0));
    }

    let entry = tile_table[tile_idx];
    let tile_has_media = entry.graphite_slot != UNALLOCATED_SLOT
        || (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u)
        || any(entry.wet_conc_slots != vec4<u32>(UNALLOCATED_SLOT))
        || any(entry.settled_slots != vec4<u32>(UNALLOCATED_SLOT))
        || entry.fluid_full_slot != UNALLOCATED_SLOT;

    let op = clamp(cache_u.layer_opacity, 0.0, 1.0);
    if (!tile_has_media || op <= 0.001) {
        textureStore(out_rt_atlas, atlas_i, 0, bottom_rt.r_lo);
        textureStore(out_rt_atlas, atlas_i, 1, bottom_rt.r_hi);
        textureStore(out_rt_atlas, atlas_i, 2, bottom_rt.t_lo);
        textureStore(out_rt_atlas, atlas_i, 3, bottom_rt.t_hi);
        out_aux_buf[aux_idx] = pack_rg16f(bottom_aux);
        return;
    }

    var layer_rt = identity_spectral_pair();
    var layer_burnish = 0.0;
    var layer_wet_opt = 0.0;
    var has_layer = false;

    // Physically scale optical thickness `(K, S) -> (op * K, op * S)` for graphite, dry_RT,
    // and wet+settled pigment layers rather than naively lerping `(R, T)` linearly.
    if (entry.graphite_slot != UNALLOCATED_SLOT) {
        let g_idx = graphite_tile_u32_idx(entry.graphite_slot, lx, ly);
        let gw = graphite[g_idx];
        if (gw != 0u) {
            let g = max(unpack_rg16f(gw), vec2<f32>(0.0));
            if (g.x > 1e-5) {
                layer_rt = km_graphite_layer(g.x * op, g.y);
                layer_burnish = clamp(g.y, 0.0, 1.0) * op;
                has_layer = true;
            }
        }
    }
    if (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
        let slab_idx = (entry.dry_rt_slot >> 24u) & 0xFFu;
        let local_slot = entry.dry_rt_slot & 0x00FFFFFFu;
        let dry_base = dry_rt_u32_idx(local_slot, lx, ly);
        let dry_rt = lc_scale_spectral_pair_ks(lc_read_dry_rt(slab_idx, dry_base), op);
        if (has_layer) {
            layer_rt = kubelka_compose_8(layer_rt, dry_rt);
        } else {
            layer_rt = dry_rt;
        }
        has_layer = true;
    }

    let c0 = (lc_read_wet(0u, entry.wet_conc_slots.x, lx, ly) + lc_read_settled(0u, entry.settled_slots.x, lx, ly)) * op;
    let c1 = (lc_read_wet(1u, entry.wet_conc_slots.y, lx, ly) + lc_read_settled(1u, entry.settled_slots.y, lx, ly)) * op;
    let c2 = (lc_read_wet(2u, entry.wet_conc_slots.z, lx, ly) + lc_read_settled(2u, entry.settled_slots.z, lx, ly)) * op;
    let c3 = (lc_read_wet(3u, entry.wet_conc_slots.w, lx, ly) + lc_read_settled(3u, entry.settled_slots.w, lx, ly)) * op;

    let has_ws = (c0.x + c0.y + c0.z + c0.w + c1.x + c1.y + c1.z + c1.w
        + c2.x + c2.y + c2.z + c2.w + c3.x + c3.y + c3.z + c3.w) > 1e-6;
    if (has_ws) {
        let ws_rt = km_layer_from_conc16(c0, c1, c2, c3, pigments);
        if (has_layer) {
            layer_rt = kubelka_compose_8(layer_rt, ws_rt);
        } else {
            layer_rt = ws_rt;
        }
        has_layer = true;
    }

    if (entry.fluid_full_slot != UNALLOCATED_SLOT) {
        let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
        let fw0 = fluid_full[ff_idx];
        let fw1 = fluid_full[ff_idx + 1u];
        if ((fw0 | fw1) != 0u) {
            let ff = max(unpack_rgba16f(vec2<u32>(fw0, fw1)), vec4<f32>(0.0));
            layer_wet_opt = clamp((ff.x * 1.45 + ff.y * 0.45) * op, 0.0, 1.0);
        }
    }

    // `LAYER_BLEND_NORMAL`: exact Kubelka (1948) stratified glazing.
    // `LAYER_BLEND_MULTIPLY_GLAZE` / `LAYER_BLEND_SCREEN_LIGHT`: artistic (non-physical) blend modes.
    var out_rt = bottom_rt;
    if (has_layer) {
        if (cache_u.has_prev == 0u && cache_u.blend_mode == 0u) {
            out_rt = layer_rt;
        } else {
            out_rt = compose_spectral_blend(bottom_rt, layer_rt, cache_u.blend_mode);
        }
    }
    let out_aux = vec2<f32>(
        max(bottom_aux.x, layer_wet_opt),
        max(bottom_aux.y, layer_burnish),
    );

    textureStore(out_rt_atlas, atlas_i, 0, out_rt.r_lo);
    textureStore(out_rt_atlas, atlas_i, 1, out_rt.r_hi);
    textureStore(out_rt_atlas, atlas_i, 2, out_rt.t_lo);
    textureStore(out_rt_atlas, atlas_i, 3, out_rt.t_hi);
    out_aux_buf[aux_idx] = pack_rg16f(out_aux);
}
