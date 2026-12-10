// Pass D: Clean dry-cutoff baking (`bake_dry_tiles`).
// Partitions drying pigment according to each species' `staining` into:
//   - Fixed stratified 8-band optical pair `(R(λ), T(λ))` in multi-slab `dry_RT` (Kubelka 1948)
//   - Liftable surface fraction retained in `settled_conc` for future selective rewetting/lifting
// Zeroes `wet_conc` cleanly so wet fluid/conc tiles can be released with ZERO wet->dry color jump!

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> pigments: PigmentTable;

@group(0) @binding(2) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> bake_tiles: array<u32>;
@group(0) @binding(4) var<storage, read_write> wet_conc: array<u32>;
@group(0) @binding(5) var<storage, read_write> settled_conc: array<u32>;

@group(0) @binding(6) var<storage, read_write> dry_rt_slab0: array<u32>;
@group(0) @binding(7) var<storage, read_write> dry_rt_slab1: array<u32>;
@group(0) @binding(8) var<storage, read_write> dry_rt_slab2: array<u32>;
@group(0) @binding(9) var<storage, read_write> dry_rt_slab3: array<u32>;

fn read_dry_rt_pair(slab_idx: u32, base: u32) -> SpectralPair8 {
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

fn write_dry_rt_pair(slab_idx: u32, base: u32, pair: SpectralPair8) {
    let p0 = pack_rgba16f(pair.r_lo);
    let p1 = pack_rgba16f(pair.r_hi);
    let p2 = pack_rgba16f(pair.t_lo);
    let p3 = pack_rgba16f(pair.t_hi);
    if (slab_idx == 0u) {
        dry_rt_slab0[base + 0u] = p0.x; dry_rt_slab0[base + 1u] = p0.y;
        dry_rt_slab0[base + 2u] = p1.x; dry_rt_slab0[base + 3u] = p1.y;
        dry_rt_slab0[base + 4u] = p2.x; dry_rt_slab0[base + 5u] = p2.y;
        dry_rt_slab0[base + 6u] = p3.x; dry_rt_slab0[base + 7u] = p3.y;
    } else if (slab_idx == 1u) {
        dry_rt_slab1[base + 0u] = p0.x; dry_rt_slab1[base + 1u] = p0.y;
        dry_rt_slab1[base + 2u] = p1.x; dry_rt_slab1[base + 3u] = p1.y;
        dry_rt_slab1[base + 4u] = p2.x; dry_rt_slab1[base + 5u] = p2.y;
        dry_rt_slab1[base + 6u] = p3.x; dry_rt_slab1[base + 7u] = p3.y;
    } else if (slab_idx == 2u) {
        dry_rt_slab2[base + 0u] = p0.x; dry_rt_slab2[base + 1u] = p0.y;
        dry_rt_slab2[base + 2u] = p1.x; dry_rt_slab2[base + 3u] = p1.y;
        dry_rt_slab2[base + 4u] = p2.x; dry_rt_slab2[base + 5u] = p2.y;
        dry_rt_slab2[base + 6u] = p3.x; dry_rt_slab2[base + 7u] = p3.y;
    } else {
        dry_rt_slab3[base + 0u] = p0.x; dry_rt_slab3[base + 1u] = p0.y;
        dry_rt_slab3[base + 2u] = p1.x; dry_rt_slab3[base + 3u] = p1.y;
        dry_rt_slab3[base + 4u] = p2.x; dry_rt_slab3[base + 5u] = p2.y;
        dry_rt_slab3[base + 6u] = p3.x; dry_rt_slab3[base + 7u] = p3.y;
    }
}

@compute @workgroup_size(8, 8, 1)
fn bake_dry_tiles(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= sim.active_count) {
        return;
    }
    let tile_idx = bake_tiles[gid.z];
    let entry = tile_table[tile_idx];
    if (entry.dry_rt_slot == UNALLOCATED_SLOT) {
        return;
    }

    let lx = gid.x;
    let ly = gid.y;
    let slab_idx = (entry.dry_rt_slot >> 24u) & 0xFFu;
    let local_slot = entry.dry_rt_slot & 0x00FFFFFFu;
    let dry_base = dry_rt_u32_idx(local_slot, lx, ly);

    var dry_bottom = SpectralPair8(
        vec4<f32>(0.0),
        vec4<f32>(0.0),
        vec4<f32>(1.0),
        vec4<f32>(1.0),
    );
    if ((entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
        dry_bottom = read_dry_rt_pair(slab_idx, dry_base);
    }

    var wc = vec4<f32>(0.0);
    if (entry.wet_conc_slot != UNALLOCATED_SLOT) {
        let wc_idx = full_tile_u32_idx(entry.wet_conc_slot, lx, ly);
        wc = max(unpack_rgba16f(vec2<u32>(wet_conc[wc_idx], wet_conc[wc_idx + 1u])), vec4<f32>(0.0));
        wet_conc[wc_idx] = 0u;
        wet_conc[wc_idx + 1u] = 0u;
    }

    var sc = vec4<f32>(0.0);
    var sc_idx = 0u;
    let has_settled = entry.settled_slot != UNALLOCATED_SLOT;
    if (has_settled) {
        sc_idx = full_tile_u32_idx(entry.settled_slot, lx, ly);
        sc = max(unpack_rgba16f(vec2<u32>(settled_conc[sc_idx], settled_conc[sc_idx + 1u])), vec4<f32>(0.0));
    }

    let total_c = wc + sc;
    // Partition according to staining: higher-staining species bond permanently into `dry_RT`,
    // while lower-staining species (like PB29 Ultramarine) keep a liftable share in `settled_conc`.
    let stain_vec = vec4<f32>(
        pigments.slots[0].phys_a.y,
        pigments.slots[1].phys_a.y,
        pigments.slots[2].phys_a.y,
        pigments.slots[3].phys_a.y,
    );
    let fixed_frac = clamp(vec4<f32>(0.42) + stain_vec * 0.56, vec4<f32>(0.42), vec4<f32>(0.98));
    let c_fix = total_c * fixed_frac;
    let c_lift = max(total_c - c_fix, vec4<f32>(0.0));

    let fixed_layer = km_layer_from_conc4(c_fix, pigments);
    let dry_composed = kubelka_compose_8(dry_bottom, fixed_layer);
    write_dry_rt_pair(slab_idx, dry_base, dry_composed);

    if (has_settled) {
        let sc_packed = pack_rgba16f(c_lift);
        settled_conc[sc_idx] = sc_packed.x;
        settled_conc[sc_idx + 1u] = sc_packed.y;
    }
}
