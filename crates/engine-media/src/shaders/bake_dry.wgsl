// Pass D: Clean 16-slot dry-cutoff baking (`bake_dry_tiles`).
// Separates newly-arriving wet pigment from previously-settled liftable pigment across all
// 4 banks (`16` slots) with a ~0.10 minimum lock floor so multi-cycle wet/dry lifting never
// collapses geometrically (or 100% fixed when `sim.drying_mode == DRYING_CONSOLIDATE_ALL`).
// Also zeroes `wet_conc[0..3]` and `fluid_water_f32` and reports non-empty settled bank flags
// in `tile_stats_flags` so empty settled pigment bank slots can be reclaimed cleanly.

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
@group(0) @binding(16) var<storage, read_write> fluid_water_f32: array<vec2<f32>>;
@group(0) @binding(17) var<storage, read_write> tile_stats_flags: array<atomic<u32>>;
// Masking fluid (ADR-0009): under normal drying, latex-sealed pixels never re-enter a
// wet/dry cycle so `dry_RT` stays bit-exact and any pre-existing wet/settled pigment stays
// intact in `settled_conc`; under `DRYING_CONSOLIDATE_ALL`, all pigment folds into `dry_RT`
// before `settled_slots` are cleared.
@group(0) @binding(18) var<storage, read> mask_buf: array<u32>;

var<workgroup> wg_settled_nonempty: atomic<u32>;
var<workgroup> wg_settled_checked: atomic<u32>;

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
    var words = vec2<u32>(0u, 0u);
    if (bank == 0u) {
        words = vec2<u32>(wet_conc0[idx], wet_conc0[idx + 1u]);
        if ((words.x | words.y) != 0u) { wet_conc0[idx] = 0u; wet_conc0[idx + 1u] = 0u; }
    } else if (bank == 1u) {
        words = vec2<u32>(wet_conc1[idx], wet_conc1[idx + 1u]);
        if ((words.x | words.y) != 0u) { wet_conc1[idx] = 0u; wet_conc1[idx + 1u] = 0u; }
    } else if (bank == 2u) {
        words = vec2<u32>(wet_conc2[idx], wet_conc2[idx + 1u]);
        if ((words.x | words.y) != 0u) { wet_conc2[idx] = 0u; wet_conc2[idx + 1u] = 0u; }
    } else {
        words = vec2<u32>(wet_conc3[idx], wet_conc3[idx + 1u]);
        if ((words.x | words.y) != 0u) { wet_conc3[idx] = 0u; wet_conc3[idx + 1u] = 0u; }
    }
    if ((words.x | words.y) == 0u) {
        return vec4<f32>(0.0);
    }
    return max(unpack_rgba16f(words), vec4<f32>(0.0));
}

fn read_settled_bank(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    var words = vec2<u32>(0u, 0u);
    if (bank == 0u) { words = vec2<u32>(settled_conc0[idx], settled_conc0[idx + 1u]); }
    else if (bank == 1u) { words = vec2<u32>(settled_conc1[idx], settled_conc1[idx + 1u]); }
    else if (bank == 2u) { words = vec2<u32>(settled_conc2[idx], settled_conc2[idx + 1u]); }
    else { words = vec2<u32>(settled_conc3[idx], settled_conc3[idx + 1u]); }
    if ((words.x | words.y) == 0u) {
        return vec4<f32>(0.0);
    }
    return max(unpack_rgba16f(words), vec4<f32>(0.0));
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

fn bank_stain_vec(bank: u32) -> vec4<f32> {
    let base = bank * 4u;
    return vec4<f32>(
        pigments.slots[base + 0u].phys_a.y,
        pigments.slots[base + 1u].phys_a.y,
        pigments.slots[base + 2u].phys_a.y,
        pigments.slots[base + 3u].phys_a.y,
    );
}

// Fraction of newly-arriving (first-bake / freshly-wetted) pigment that binds permanently to
// cellulose fibers (`dry_RT`): lower ~0.10 floor preserves authentic watercolor lifting for
// low-staining pigments while high-staining phthalos/quinacridones still lock ~80-91%.
fn bank_new_fixed_frac(stain: vec4<f32>, consolidate_all: bool) -> vec4<f32> {
    if (consolidate_all) {
        return vec4<f32>(1.0);
    }
    return clamp(vec4<f32>(0.10) + stain * 0.86, vec4<f32>(0.10), vec4<f32>(0.96));
}

// Fraction of previously-settled pigment that locks further on repeat wet/dry cycles:
// quadratic in staining so low-staining liftable washes resist geometric collapse across
// multi-cycle rewetting while staining glazes still bite cleanly into the paper fibers.
fn bank_settled_fixed_frac(stain: vec4<f32>, prior_baked: f32, consolidate_all: bool) -> vec4<f32> {
    if (consolidate_all) {
        return vec4<f32>(1.0);
    }
    let f_new = clamp(vec4<f32>(0.10) + stain * 0.86, vec4<f32>(0.10), vec4<f32>(0.96));
    let f_repeat = clamp(vec4<f32>(0.05) + stain * stain * 0.65, vec4<f32>(0.05), vec4<f32>(0.70));
    return mix(f_new, f_repeat, prior_baked);
}

@compute @workgroup_size(8, 8, 1)
fn bake_dry_tiles(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
) {
    let tid = lid.y * 8u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_settled_nonempty, 0u);
        atomicStore(&wg_settled_checked, 0u);
    }
    workgroupBarrier();

    var valid = false;
    var tile_idx = 0u;
    var entry = TileEntry(
        UNALLOCATED_SLOT,
        UNALLOCATED_SLOT,
        UNALLOCATED_SLOT,
        UNALLOCATED_SLOT,
        vec4<u32>(UNALLOCATED_SLOT),
        vec4<u32>(UNALLOCATED_SLOT),
        0u,
        0u,
        0u,
        0u,
    );
    if (gid.z < sim.active_count) {
        tile_idx = bake_tiles[gid.z];
        entry = tile_table[tile_idx];
        valid = entry.dry_rt_slot != UNALLOCATED_SLOT;
    }

    if (valid) {
        let lx = gid.x;
        let ly = gid.y;
        let has_mask = (sim.drying_mode & SIM_FLAG_HAS_MASK) != 0u;
        let consolidate_all = (sim.drying_mode & DRYING_MODE_MASK) == DRYING_CONSOLIDATE_ALL;
        let needs_init = (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) != 0u;

        // Zero true-f32 fluid water slab for the retiring/baked tile so no stale water survives.
        if (entry.fluid_full_slot != UNALLOCATED_SLOT) {
            fluid_water_f32[full_tile_px_idx(entry.fluid_full_slot, lx, ly)] = vec2<f32>(0.0);
        }

        let slab_idx = (entry.dry_rt_slot >> 24u) & 0xFFu;
        let local_slot = entry.dry_rt_slot & 0x00FFFFFFu;
        let dry_base = dry_rt_u32_idx(local_slot, lx, ly);

        // Separate freshly-arriving suspended pigment (`w0..3`) from previously-settled (`s0..3`).
        let w0 = take_wet_bank(0u, entry.wet_conc_slots.x, lx, ly);
        let w1 = take_wet_bank(1u, entry.wet_conc_slots.y, lx, ly);
        let w2 = take_wet_bank(2u, entry.wet_conc_slots.z, lx, ly);
        let w3 = take_wet_bank(3u, entry.wet_conc_slots.w, lx, ly);

        let s0 = read_settled_bank(0u, entry.settled_slots.x, lx, ly);
        let s1 = read_settled_bank(1u, entry.settled_slots.y, lx, ly);
        let s2 = read_settled_bank(2u, entry.settled_slots.z, lx, ly);
        let s3 = read_settled_bank(3u, entry.settled_slots.w, lx, ly);

        let has_any_pigment = any((w0 + w1 + w2 + w3 + s0 + s1 + s2 + s3) > vec4<f32>(0.0));
        if (!has_any_pigment) {
            // Blank pixel: initialize fresh DryRt slots to identity directly; leave existing DryRt untouched!
            if (needs_init) {
                write_dry_rt_pair(slab_idx, dry_base, identity_spectral_pair());
            }
        } else {
            var dry_bottom = identity_spectral_pair();
            var prior_baked = 0.0;
            if (!needs_init) {
                dry_bottom = read_dry_rt_pair(slab_idx, dry_base);
                let min_t_lo = min(min(dry_bottom.t_lo.x, dry_bottom.t_lo.y), min(dry_bottom.t_lo.z, dry_bottom.t_lo.w));
                let min_t_hi = min(min(dry_bottom.t_hi.x, dry_bottom.t_hi.y), min(dry_bottom.t_hi.z, dry_bottom.t_hi.w));
                prior_baked = smoothstep(0.015, 0.08, 1.0 - min(min_t_lo, min_t_hi));
            }

            let st0 = bank_stain_vec(0u);
            let st1 = bank_stain_vec(1u);
            let st2 = bank_stain_vec(2u);
            let st3 = bank_stain_vec(3u);

            var sealed = false;
            if (has_mask && entry.mask_slot != UNALLOCATED_SLOT) {
                let mw = mask_buf[mask_tile_word_idx(entry.mask_slot, lx, ly)];
                sealed = unpack_mask_byte(mw, lx) >= MASK_SEAL_THRESHOLD;
            }
            // Under normal drying (`!consolidate_all`), latex-sealed pixels never re-enter a
            // wet/dry cycle (ADR-0009): keep `fix = 0` so `dry_RT` stays bit-exact and any wet
            // pigment already present before masking transfers to `settled_conc` without loss.
            // Under full consolidation (`DRYING_CONSOLIDATE_ALL`), 100% of `w + s` must fold
            // into `dry_RT` before the caller clears `settled_slots`.
            let skip_bake = sealed && !consolidate_all;

            var fix0 = vec4<f32>(0.0);
            var fix1 = vec4<f32>(0.0);
            var fix2 = vec4<f32>(0.0);
            var fix3 = vec4<f32>(0.0);
            if (!skip_bake) {
                fix0 = w0 * bank_new_fixed_frac(st0, consolidate_all) + s0 * bank_settled_fixed_frac(st0, prior_baked, consolidate_all);
                fix1 = w1 * bank_new_fixed_frac(st1, consolidate_all) + s1 * bank_settled_fixed_frac(st1, prior_baked, consolidate_all);
                fix2 = w2 * bank_new_fixed_frac(st2, consolidate_all) + s2 * bank_settled_fixed_frac(st2, prior_baked, consolidate_all);
                fix3 = w3 * bank_new_fixed_frac(st3, consolidate_all) + s3 * bank_settled_fixed_frac(st3, prior_baked, consolidate_all);
            }

            // Skip redundant KM evaluation & 32-byte DryRt write whenever `fix == 0` on existing tiles!
            let has_fix = any((fix0 + fix1 + fix2 + fix3) > vec4<f32>(0.0));
            if (has_fix) {
                let fixed_layer = km_layer_from_conc16(fix0, fix1, fix2, fix3, pigments);
                let dry_composed = kubelka_compose_8(dry_bottom, fixed_layer);
                write_dry_rt_pair(slab_idx, dry_base, dry_composed);
            } else if (needs_init) {
                write_dry_rt_pair(slab_idx, dry_base, dry_bottom);
            }

            var rem0 = max((w0 + s0) - fix0, vec4<f32>(0.0));
            var rem1 = max((w1 + s1) - fix1, vec4<f32>(0.0));
            var rem2 = max((w2 + s2) - fix2, vec4<f32>(0.0));
            var rem3 = max((w3 + s3) - fix3, vec4<f32>(0.0));
            rem0 = select(rem0, vec4<f32>(0.0), rem0 < vec4<f32>(1e-4));
            rem1 = select(rem1, vec4<f32>(0.0), rem1 < vec4<f32>(1e-4));
            rem2 = select(rem2, vec4<f32>(0.0), rem2 < vec4<f32>(1e-4));
            rem3 = select(rem3, vec4<f32>(0.0), rem3 < vec4<f32>(1e-4));

            if (any(rem0 != s0)) { write_settled_bank(0u, entry.settled_slots.x, lx, ly, rem0); }
            if (any(rem1 != s1)) { write_settled_bank(1u, entry.settled_slots.y, lx, ly, rem1); }
            if (any(rem2 != s2)) { write_settled_bank(2u, entry.settled_slots.z, lx, ly, rem2); }
            if (any(rem3 != s3)) { write_settled_bank(3u, entry.settled_slots.w, lx, ly, rem3); }

            var local_nonempty = 0u;
            if (entry.settled_slots.x != UNALLOCATED_SLOT && (rem0.x + rem0.y + rem0.z + rem0.w > 0.0)) {
                local_nonempty |= 1u << 0u;
            }
            if (entry.settled_slots.y != UNALLOCATED_SLOT && (rem1.x + rem1.y + rem1.z + rem1.w > 0.0)) {
                local_nonempty |= 1u << 1u;
            }
            if (entry.settled_slots.z != UNALLOCATED_SLOT && (rem2.x + rem2.y + rem2.z + rem2.w > 0.0)) {
                local_nonempty |= 1u << 2u;
            }
            if (entry.settled_slots.w != UNALLOCATED_SLOT && (rem3.x + rem3.y + rem3.z + rem3.w > 0.0)) {
                local_nonempty |= 1u << 3u;
            }
            if (local_nonempty != 0u) {
                atomicOr(&wg_settled_nonempty, local_nonempty);
            }
        }
        if (tid == 0u) {
            var checked = 0u;
            if (entry.settled_slots.x != UNALLOCATED_SLOT) { checked |= 1u << 0u; }
            if (entry.settled_slots.y != UNALLOCATED_SLOT) { checked |= 1u << 1u; }
            if (entry.settled_slots.z != UNALLOCATED_SLOT) { checked |= 1u << 2u; }
            if (entry.settled_slots.w != UNALLOCATED_SLOT) { checked |= 1u << 3u; }
            atomicOr(&wg_settled_checked, checked);
        }
    }

    workgroupBarrier();
    if (valid && tid == 0u) {
        let s_checked = atomicLoad(&wg_settled_checked) & 0xFu;
        let s_nonempty = atomicLoad(&wg_settled_nonempty) & 0xFu;
        let flags = (s_nonempty << TILE_STAT_HAS_SETTLED_SHIFT) | (s_checked << TILE_STAT_CHECKED_SETTLED_SHIFT);
        if (flags != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], flags);
        }
    }
}
