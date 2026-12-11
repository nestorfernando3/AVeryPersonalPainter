// Builds `below_cache_RT` or `above_cache_RT` (5-layer `Rgba16Float` 2D array texture):
//   slice 0 = R_lo (bands 0..3)
//   slice 1 = R_hi (bands 4..7)
//   slice 2 = T_lo (bands 0..3)
//   slice 3 = T_hi (bands 4..7)
//   slice 4 = aux(wet_optical, burnish, 0.0, 0.0)
// Composes one visible layer (graphite -> dry_RT -> settled[0..16] -> wet[0..16], scaled by opacity)
// on top of an optional previous accumulated cache texture via exact Kubelka (1948) equations!

struct LevelCacheUniforms {
    canvas_w: u32,
    canvas_h: u32,
    grid_w: u32,
    grid_h: u32,

    has_prev: u32,
    blend_mode: u32,
    _pad1: u32,
    _pad2: u32,

    layer_opacity: f32,
    _pad3: f32,
    _pad4: f32,
    _pad5: f32,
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

@group(0) @binding(17) var prev_cache_tex: texture_2d_array<f32>;
@group(0) @binding(18) var out_cache_tex: texture_storage_2d_array<rgba16float, write>;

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
    let px = gid.x;
    let py = gid.y;
    if (px >= cache_u.canvas_w || py >= cache_u.canvas_h) {
        return;
    }
    let pix_i = vec2<i32>(i32(px), i32(py));

    var bottom_rt = identity_spectral_pair();
    var bottom_aux = vec4<f32>(0.0);
    if (cache_u.has_prev != 0u) {
        bottom_rt = SpectralPair8(
            textureLoad(prev_cache_tex, pix_i, 0, 0),
            textureLoad(prev_cache_tex, pix_i, 1, 0),
            textureLoad(prev_cache_tex, pix_i, 2, 0),
            textureLoad(prev_cache_tex, pix_i, 3, 0),
        );
        bottom_aux = textureLoad(prev_cache_tex, pix_i, 4, 0);
    }

    let tx = px / TILE_SIZE;
    let ty = py / TILE_SIZE;
    let lx = px % TILE_SIZE;
    let ly = py % TILE_SIZE;
    let entry = tile_table[ty * cache_u.grid_w + tx];

    let tile_has_media = entry.graphite_slot != UNALLOCATED_SLOT
        || (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u)
        || any(entry.wet_conc_slots != vec4<u32>(UNALLOCATED_SLOT))
        || any(entry.settled_slots != vec4<u32>(UNALLOCATED_SLOT))
        || entry.fluid_full_slot != UNALLOCATED_SLOT;

    let op = clamp(cache_u.layer_opacity, 0.0, 1.0);
    if (!tile_has_media || op <= 0.001) {
        textureStore(out_cache_tex, pix_i, 0, bottom_rt.r_lo);
        textureStore(out_cache_tex, pix_i, 1, bottom_rt.r_hi);
        textureStore(out_cache_tex, pix_i, 2, bottom_rt.t_lo);
        textureStore(out_cache_tex, pix_i, 3, bottom_rt.t_hi);
        textureStore(out_cache_tex, pix_i, 4, bottom_aux);
        return;
    }

    var layer_rt = identity_spectral_pair();
    var layer_burnish = 0.0;
    var layer_wet_opt = 0.0;

    if (op > 0.001) {
        var base_rt = identity_spectral_pair();
        var has_base = false;
        if (entry.graphite_slot != UNALLOCATED_SLOT) {
            let g_idx = graphite_tile_u32_idx(entry.graphite_slot, lx, ly);
            let gw = graphite[g_idx];
            if (gw != 0u) {
                let g = max(unpack_rg16f(gw), vec2<f32>(0.0));
                if (g.x > 1e-5) {
                    base_rt = km_graphite_layer(g.x, g.y);
                    layer_burnish = clamp(g.y, 0.0, 1.0) * op;
                    has_base = true;
                }
            }
        }
        if (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
            let slab_idx = (entry.dry_rt_slot >> 24u) & 0xFFu;
            let local_slot = entry.dry_rt_slot & 0x00FFFFFFu;
            let dry_base = dry_rt_u32_idx(local_slot, lx, ly);
            let dry_rt = lc_read_dry_rt(slab_idx, dry_base);
            if (has_base) {
                base_rt = kubelka_compose_8(base_rt, dry_rt);
            } else {
                base_rt = dry_rt;
            }
            has_base = true;
        }

        let c0 = lc_read_wet(0u, entry.wet_conc_slots.x, lx, ly) + lc_read_settled(0u, entry.settled_slots.x, lx, ly);
        let c1 = lc_read_wet(1u, entry.wet_conc_slots.y, lx, ly) + lc_read_settled(1u, entry.settled_slots.y, lx, ly);
        let c2 = lc_read_wet(2u, entry.wet_conc_slots.z, lx, ly) + lc_read_settled(2u, entry.settled_slots.z, lx, ly);
        let c3 = lc_read_wet(3u, entry.wet_conc_slots.w, lx, ly) + lc_read_settled(3u, entry.settled_slots.w, lx, ly);

        let has_ws = (c0.x + c0.y + c0.z + c0.w + c1.x + c1.y + c1.z + c1.w
            + c2.x + c2.y + c2.z + c2.w + c3.x + c3.y + c3.z + c3.w) > 1e-6;
        if (has_ws) {
            let ws_rt = km_layer_from_conc16(c0, c1, c2, c3, pigments);
            var composed = ws_rt;
            if (has_base) {
                composed = kubelka_compose_8(base_rt, ws_rt);
            }
            layer_rt = scale_spectral_pair_opacity(composed, op);
        } else if (has_base) {
            layer_rt = scale_spectral_pair_opacity(base_rt, op);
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
    }

    let out_rt = compose_spectral_blend(bottom_rt, layer_rt, cache_u.blend_mode);
    let out_aux = vec4<f32>(
        max(bottom_aux.x, layer_wet_opt),
        max(bottom_aux.y, layer_burnish),
        0.0,
        0.0,
    );

    textureStore(out_cache_tex, pix_i, 0, out_rt.r_lo);
    textureStore(out_cache_tex, pix_i, 1, out_rt.r_hi);
    textureStore(out_cache_tex, pix_i, 2, out_rt.t_lo);
    textureStore(out_cache_tex, pix_i, 3, out_rt.t_hi);
    textureStore(out_cache_tex, pix_i, 4, out_aux);
}
