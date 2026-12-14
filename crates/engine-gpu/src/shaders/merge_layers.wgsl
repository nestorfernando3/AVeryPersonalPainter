// GPU Merge Layer Down pass (ADR-0003/0004):
// Composites `top` layer's consolidated `dry_RT` (with optical thickness K & S physically scaled
// by `top_opacity`, NOT naive linear R/T lerp) over `bottom` layer's `dry_RT`, and merges `top`
// graphite into `bottom` graphite.
//
// Blend modes:
//   - `LAYER_BLEND_NORMAL (0)`: Exact physical Kubelka (1948) stratified glazing.
//   - `LAYER_BLEND_MULTIPLY_GLAZE (1)`: Artistic (non-physical) subtractive glaze blend mode.
//   - `LAYER_BLEND_SCREEN_LIGHT (2)`: Artistic (non-physical) luminous highlight lift blend mode.

struct MergeUniforms {
    tile_count: u32,
    top_blend_mode: u32,
    _pad1: u32,
    _pad2: u32,
    top_opacity: f32,
    _pad3: f32,
    _pad4: f32,
    _pad5: f32,
};

@group(0) @binding(0) var<uniform> merge_u: MergeUniforms;
@group(0) @binding(1) var<storage, read> merge_tiles: array<u32>;
@group(0) @binding(2) var<storage, read> bot_tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> top_tile_table: array<TileEntry>;

@group(0) @binding(4) var<storage, read_write> bot_dry_0: array<u32>;
@group(0) @binding(5) var<storage, read_write> bot_dry_1: array<u32>;
@group(0) @binding(6) var<storage, read_write> bot_dry_2: array<u32>;
@group(0) @binding(7) var<storage, read_write> bot_dry_3: array<u32>;

@group(0) @binding(8) var<storage, read> top_dry_0: array<u32>;
@group(0) @binding(9) var<storage, read> top_dry_1: array<u32>;
@group(0) @binding(10) var<storage, read> top_dry_2: array<u32>;
@group(0) @binding(11) var<storage, read> top_dry_3: array<u32>;

@group(0) @binding(12) var<storage, read_write> bot_graphite: array<u32>;
@group(0) @binding(13) var<storage, read> top_graphite: array<u32>;

fn merge_scale_rt_vec4_ks(r_in: vec4<f32>, t_in: vec4<f32>, alpha: f32) -> array<vec4<f32>, 2> {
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

fn merge_scale_spectral_pair_ks(pair: SpectralPair8, opacity: f32) -> SpectralPair8 {
    let a = clamp(opacity, 0.0, 1.0);
    if (a >= 0.999) {
        return pair;
    }
    if (a <= 0.001) {
        return identity_spectral_pair();
    }
    let lo = merge_scale_rt_vec4_ks(pair.r_lo, pair.t_lo, a);
    let hi = merge_scale_rt_vec4_ks(pair.r_hi, pair.t_hi, a);
    return SpectralPair8(lo[0], hi[0], lo[1], hi[1]);
}

fn read_bot_dry(slab_idx: u32, base: u32) -> SpectralPair8 {
    var w0 = 0u; var w1 = 0u; var w2 = 0u; var w3 = 0u;
    var w4 = 0u; var w5 = 0u; var w6 = 0u; var w7 = 0u;
    if (slab_idx == 0u) {
        w0 = bot_dry_0[base + 0u]; w1 = bot_dry_0[base + 1u]; w2 = bot_dry_0[base + 2u]; w3 = bot_dry_0[base + 3u];
        w4 = bot_dry_0[base + 4u]; w5 = bot_dry_0[base + 5u]; w6 = bot_dry_0[base + 6u]; w7 = bot_dry_0[base + 7u];
    } else if (slab_idx == 1u) {
        w0 = bot_dry_1[base + 0u]; w1 = bot_dry_1[base + 1u]; w2 = bot_dry_1[base + 2u]; w3 = bot_dry_1[base + 3u];
        w4 = bot_dry_1[base + 4u]; w5 = bot_dry_1[base + 5u]; w6 = bot_dry_1[base + 6u]; w7 = bot_dry_1[base + 7u];
    } else if (slab_idx == 2u) {
        w0 = bot_dry_2[base + 0u]; w1 = bot_dry_2[base + 1u]; w2 = bot_dry_2[base + 2u]; w3 = bot_dry_2[base + 3u];
        w4 = bot_dry_2[base + 4u]; w5 = bot_dry_2[base + 5u]; w6 = bot_dry_2[base + 6u]; w7 = bot_dry_2[base + 7u];
    } else {
        w0 = bot_dry_3[base + 0u]; w1 = bot_dry_3[base + 1u]; w2 = bot_dry_3[base + 2u]; w3 = bot_dry_3[base + 3u];
        w4 = bot_dry_3[base + 4u]; w5 = bot_dry_3[base + 5u]; w6 = bot_dry_3[base + 6u]; w7 = bot_dry_3[base + 7u];
    }
    return SpectralPair8(
        unpack_rgba16f(vec2<u32>(w0, w1)),
        unpack_rgba16f(vec2<u32>(w2, w3)),
        unpack_rgba16f(vec2<u32>(w4, w5)),
        unpack_rgba16f(vec2<u32>(w6, w7)),
    );
}

fn write_bot_dry(slab_idx: u32, base: u32, pair: SpectralPair8) {
    let p0 = pack_rgba16f(pair.r_lo);
    let p1 = pack_rgba16f(pair.r_hi);
    let p2 = pack_rgba16f(pair.t_lo);
    let p3 = pack_rgba16f(pair.t_hi);
    if (slab_idx == 0u) {
        bot_dry_0[base + 0u] = p0.x; bot_dry_0[base + 1u] = p0.y; bot_dry_0[base + 2u] = p1.x; bot_dry_0[base + 3u] = p1.y;
        bot_dry_0[base + 4u] = p2.x; bot_dry_0[base + 5u] = p2.y; bot_dry_0[base + 6u] = p3.x; bot_dry_0[base + 7u] = p3.y;
    } else if (slab_idx == 1u) {
        bot_dry_1[base + 0u] = p0.x; bot_dry_1[base + 1u] = p0.y; bot_dry_1[base + 2u] = p1.x; bot_dry_1[base + 3u] = p1.y;
        bot_dry_1[base + 4u] = p2.x; bot_dry_1[base + 5u] = p2.y; bot_dry_1[base + 6u] = p3.x; bot_dry_1[base + 7u] = p3.y;
    } else if (slab_idx == 2u) {
        bot_dry_2[base + 0u] = p0.x; bot_dry_2[base + 1u] = p0.y; bot_dry_2[base + 2u] = p1.x; bot_dry_2[base + 3u] = p1.y;
        bot_dry_2[base + 4u] = p2.x; bot_dry_2[base + 5u] = p2.y; bot_dry_2[base + 6u] = p3.x; bot_dry_2[base + 7u] = p3.y;
    } else {
        bot_dry_3[base + 0u] = p0.x; bot_dry_3[base + 1u] = p0.y; bot_dry_3[base + 2u] = p1.x; bot_dry_3[base + 3u] = p1.y;
        bot_dry_3[base + 4u] = p2.x; bot_dry_3[base + 5u] = p2.y; bot_dry_3[base + 6u] = p3.x; bot_dry_3[base + 7u] = p3.y;
    }
}

fn read_top_dry(slab_idx: u32, base: u32) -> SpectralPair8 {
    var w0 = 0u; var w1 = 0u; var w2 = 0u; var w3 = 0u;
    var w4 = 0u; var w5 = 0u; var w6 = 0u; var w7 = 0u;
    if (slab_idx == 0u) {
        w0 = top_dry_0[base + 0u]; w1 = top_dry_0[base + 1u]; w2 = top_dry_0[base + 2u]; w3 = top_dry_0[base + 3u];
        w4 = top_dry_0[base + 4u]; w5 = top_dry_0[base + 5u]; w6 = top_dry_0[base + 6u]; w7 = top_dry_0[base + 7u];
    } else if (slab_idx == 1u) {
        w0 = top_dry_1[base + 0u]; w1 = top_dry_1[base + 1u]; w2 = top_dry_1[base + 2u]; w3 = top_dry_1[base + 3u];
        w4 = top_dry_1[base + 4u]; w5 = top_dry_1[base + 5u]; w6 = top_dry_1[base + 6u]; w7 = top_dry_1[base + 7u];
    } else if (slab_idx == 2u) {
        w0 = top_dry_2[base + 0u]; w1 = top_dry_2[base + 1u]; w2 = top_dry_2[base + 2u]; w3 = top_dry_2[base + 3u];
        w4 = top_dry_2[base + 4u]; w5 = top_dry_2[base + 5u]; w6 = top_dry_2[base + 6u]; w7 = top_dry_2[base + 7u];
    } else {
        w0 = top_dry_3[base + 0u]; w1 = top_dry_3[base + 1u]; w2 = top_dry_3[base + 2u]; w3 = top_dry_3[base + 3u];
        w4 = top_dry_3[base + 4u]; w5 = top_dry_3[base + 5u]; w6 = top_dry_3[base + 6u]; w7 = top_dry_3[base + 7u];
    }
    return SpectralPair8(
        unpack_rgba16f(vec2<u32>(w0, w1)),
        unpack_rgba16f(vec2<u32>(w2, w3)),
        unpack_rgba16f(vec2<u32>(w4, w5)),
        unpack_rgba16f(vec2<u32>(w6, w7)),
    );
}

@compute @workgroup_size(8, 8, 1)
fn merge_layer_tiles(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= merge_u.tile_count) {
        return;
    }
    let tile_idx = merge_tiles[gid.z];
    let bot_e = bot_tile_table[tile_idx];
    let top_e = top_tile_table[tile_idx];
    let lx = gid.x;
    let ly = gid.y;
    let top_op = clamp(merge_u.top_opacity, 0.0, 1.0);

    // 1. Compose `top` dry_RT (physically scaling K & S by `top_opacity`) over `bottom` dry_RT.
    //    `Normal` uses exact Kubelka (1948); `MultiplyGlaze` / `ScreenLight` are artistic blend modes.
    let top_has_dry = top_e.dry_rt_slot != UNALLOCATED_SLOT && (top_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u;
    if (top_has_dry && bot_e.dry_rt_slot != UNALLOCATED_SLOT) {
        let top_slab = (top_e.dry_rt_slot >> 24u) & 0xFFu;
        let top_local = top_e.dry_rt_slot & 0x00FFFFFFu;
        let top_pair = merge_scale_spectral_pair_ks(
            read_top_dry(top_slab, dry_rt_u32_idx(top_local, lx, ly)),
            top_op,
        );

        let bot_slab = (bot_e.dry_rt_slot >> 24u) & 0xFFu;
        let bot_local = bot_e.dry_rt_slot & 0x00FFFFFFu;
        let bot_base = dry_rt_u32_idx(bot_local, lx, ly);
        var bot_pair = identity_spectral_pair();
        if ((bot_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
            bot_pair = read_bot_dry(bot_slab, bot_base);
        }

        let merged = compose_spectral_blend(bot_pair, top_pair, merge_u.top_blend_mode);
        write_bot_dry(bot_slab, bot_base, merged);
    }

    // 2. Merge insoluble dry graphite channels (`RG16F`: density + burnish).
    if (top_e.graphite_slot != UNALLOCATED_SLOT && bot_e.graphite_slot != UNALLOCATED_SLOT) {
        let tg = max(unpack_rg16f(top_graphite[graphite_tile_u32_idx(top_e.graphite_slot, lx, ly)]), vec2<f32>(0.0));
        let bg_idx = graphite_tile_u32_idx(bot_e.graphite_slot, lx, ly);
        let bg = max(unpack_rg16f(bot_graphite[bg_idx]), vec2<f32>(0.0));
        let d_out = clamp(bg.x + tg.x * top_op, 0.0, 4.5);
        let b_top = tg.y * top_op;
        let b_out = clamp(max(bg.y, b_top) + 0.15 * min(bg.y, b_top), 0.0, 1.0);
        bot_graphite[bg_idx] = pack_rg16f(vec2<f32>(d_out, b_out));
    }
}
