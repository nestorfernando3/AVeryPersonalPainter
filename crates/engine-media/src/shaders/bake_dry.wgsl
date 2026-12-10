// Pass D: Clean 16-slot dry-cutoff baking (`bake_dry_tiles`).
// Partitions drying pigment across all 4 banks (`16` slots) according to each species' `staining`
// (or 100% fixed when `sim.drying_mode == DRYING_CONSOLIDATE_ALL` for `merge_layer_down`) into:
//   - Fixed stratified 8-band optical pair `(R(λ), T(λ))` in multi-slab `dry_RT` (Kubelka 1948)
//   - Liftable surface fraction retained in `settled_conc[0..3]` for future rewetting/lifting
// Zeroes `wet_conc[0..3]` cleanly so wet fluid/conc tiles can be released with ZERO wet->dry jump!

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> pigments: PigmentTable;

@group(0) @binding(2) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> bake_tiles: array<u32>;

@group(0) @binding(4) var<storage, read_write> wet_conc0: array<u32>;
@group(0) @binding(5) var<storage, read_write> wet_conc1: array<u32>;
@group(0) @binding(6) var<storage, read_write> wet_conc2: array<u32>;
@group(0) @binding(7) var<storage, read_write> wet_conc3: array<u32>;

@group(0) @binding(8) var<storage, read_write> settled_conc0: array<u32>;
@group(0) @binding(9) var<storage, read_write> settled_conc1: array<u32>;
@group(0) @binding(10) var<storage, read_write> settled_conc2: array<u32>;
@group(0) @binding(11) var<storage, read_write> settled_conc3: array<u32>;

@group(0) @binding(12) var<storage, read_write> dry_rt_slab0: array<u32>;
@group(0) @binding(13) var<storage, read_write> dry_rt_slab1: array<u32>;
@group(0) @binding(14) var<storage, read_write> dry_rt_slab2: array<u32>;
@group(0) @binding(15) var<storage, read_write> dry_rt_slab3: array<u32>;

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

fn take_wet_bank(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    var v = vec4<f32>(0.0);
    if (bank == 0u) {
        v = max(unpack_rgba16f(vec2<u32>(wet_conc0[idx], wet_conc0[idx + 1u])), vec4<f32>(0.0));
        wet_conc0[idx] = 0u; wet_conc0[idx + 1u] = 0u;
    } else if (bank == 1u) {
        v = max(unpack_rgba16f(vec2<u32>(wet_conc1[idx], wet_conc1[idx + 1u])), vec4<f32>(0.0));
        wet_conc1[idx] = 0u; wet_conc1[idx + 1u] = 0u;
    } else if (bank == 2u) {
        v = max(unpack_rgba16f(vec2<u32>(wet_conc2[idx], wet_conc2[idx + 1u])), vec4<f32>(0.0));
        wet_conc2[idx] = 0u; wet_conc2[idx + 1u] = 0u;
    } else {
        v = max(unpack_rgba16f(vec2<u32>(wet_conc3[idx], wet_conc3[idx + 1u])), vec4<f32>(0.0));
        wet_conc3[idx] = 0u; wet_conc3[idx + 1u] = 0u;
    }
    return v;
}

fn read_settled_bank(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    if (bank == 0u) { return max(unpack_rgba16f(vec2<u32>(settled_conc0[idx], settled_conc0[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 1u) { return max(unpack_rgba16f(vec2<u32>(settled_conc1[idx], settled_conc1[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 2u) { return max(unpack_rgba16f(vec2<u32>(settled_conc2[idx], settled_conc2[idx + 1u])), vec4<f32>(0.0)); }
    return max(unpack_rgba16f(vec2<u32>(settled_conc3[idx], settled_conc3[idx + 1u])), vec4<f32>(0.0));
}

fn write_settled_bank(bank: u32, slot: u32, lx: u32, ly: u32, v: vec4<f32>) {
    if (slot == UNALLOCATED_SLOT) {
        return;
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    let p = pack_rgba16f(v);
    if (bank == 0u) { settled_conc0[idx] = p.x; settled_conc0[idx + 1u] = p.y; }
    else if (bank == 1u) { settled_conc1[idx] = p.x; settled_conc1[idx + 1u] = p.y; }
    else if (bank == 2u) { settled_conc2[idx] = p.x; settled_conc2[idx + 1u] = p.y; }
    else { settled_conc3[idx] = p.x; settled_conc3[idx + 1u] = p.y; }
}

fn bank_fixed_frac(bank: u32, consolidate_all: bool) -> vec4<f32> {
    if (consolidate_all) {
        return vec4<f32>(1.0);
    }
    let base = bank * 4u;
    let stain = vec4<f32>(
        pigments.slots[base + 0u].phys_a.y,
        pigments.slots[base + 1u].phys_a.y,
        pigments.slots[base + 2u].phys_a.y,
        pigments.slots[base + 3u].phys_a.y,
    );
    return clamp(vec4<f32>(0.42) + stain * 0.56, vec4<f32>(0.42), vec4<f32>(0.98));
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

    var dry_bottom = identity_spectral_pair();
    if ((entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
        dry_bottom = read_dry_rt_pair(slab_idx, dry_base);
    }

    let consolidate_all = sim.drying_mode == DRYING_CONSOLIDATE_ALL;

    let t0 = take_wet_bank(0u, entry.wet_conc_slots.x, lx, ly) + read_settled_bank(0u, entry.settled_slots.x, lx, ly);
    let t1 = take_wet_bank(1u, entry.wet_conc_slots.y, lx, ly) + read_settled_bank(1u, entry.settled_slots.y, lx, ly);
    let t2 = take_wet_bank(2u, entry.wet_conc_slots.z, lx, ly) + read_settled_bank(2u, entry.settled_slots.z, lx, ly);
    let t3 = take_wet_bank(3u, entry.wet_conc_slots.w, lx, ly) + read_settled_bank(3u, entry.settled_slots.w, lx, ly);

    let f0 = bank_fixed_frac(0u, consolidate_all);
    let f1 = bank_fixed_frac(1u, consolidate_all);
    let f2 = bank_fixed_frac(2u, consolidate_all);
    let f3 = bank_fixed_frac(3u, consolidate_all);

    let fix0 = t0 * f0;
    let fix1 = t1 * f1;
    let fix2 = t2 * f2;
    let fix3 = t3 * f3;

    let fixed_layer = km_layer_from_conc16(fix0, fix1, fix2, fix3, pigments);
    let dry_composed = kubelka_compose_8(dry_bottom, fixed_layer);
    write_dry_rt_pair(slab_idx, dry_base, dry_composed);

    write_settled_bank(0u, entry.settled_slots.x, lx, ly, max(t0 - fix0, vec4<f32>(0.0)));
    write_settled_bank(1u, entry.settled_slots.y, lx, ly, max(t1 - fix1, vec4<f32>(0.0)));
    write_settled_bank(2u, entry.settled_slots.z, lx, ly, max(t2 - fix2, vec4<f32>(0.0)));
    write_settled_bank(3u, entry.settled_slots.w, lx, ly, max(t3 - fix3, vec4<f32>(0.0)));
}
