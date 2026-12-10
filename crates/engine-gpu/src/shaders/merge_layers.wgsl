// GPU Merge Layer Down pass (ADR-0003/0004):
// Composites `top` layer's consolidated `dry_RT` (scaled by `top_opacity`) over `bottom`
// layer's `dry_RT` via Kubelka (1948), and merges `top` graphite into `bottom` graphite!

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

    // 1. Compose `top` dry_RT (scaled by `top_opacity`) over `bottom` dry_RT via Kubelka (1948).
    let top_has_dry = top_e.dry_rt_slot != UNALLOCATED_SLOT && (top_e.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u;
    if (top_has_dry && bot_e.dry_rt_slot != UNALLOCATED_SLOT) {
        let top_slab = (top_e.dry_rt_slot >> 24u) & 0xFFu;
        let top_local = top_e.dry_rt_slot & 0x00FFFFFFu;
        let top_pair = scale_spectral_pair_opacity(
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
