// Fused Multi-Bank Pass C: Processes all active pigment banks (up to 4 banks = 16 pigment slots)
// in ONE single compute dispatch, sharing 10x10 fluid_full, 10x10 paper height, 6x6 half-res velocity,
// optional 10x10 mask cache, and all 4 conservative hydrodynamic face geometries across every bank.
//
// Phase 0 performs an early `wg_bank_has_work` scan across active banks (checking both `wet_conc`
// stencil words and center `settled_conc` words so `force_dry_settle` and rewetting are 100%
// preserved) BEFORE fetching `sh_ff`, `sh_h` (288 tex fetches/wg), `sh_vel`, `sh_seal`, or running
// `compute_face_hydro` / `pow(...)`. All `workgroupBarrier()` calls sit in strictly uniform flow.

struct BankMaskUniform {
    active_mask: u32,
    _pad0: u32,
    _pad1: u32,
    _pad2: u32,
};

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;
@group(0) @binding(2) var<uniform> pigments: PigmentTable;
@group(0) @binding(3) var<uniform> bank_mask_u: BankMaskUniform;

@group(0) @binding(4) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(5) var<storage, read> active_tiles: array<u32>;
@group(0) @binding(6) var<storage, read> fluid_half_src: array<u32>;
@group(0) @binding(7) var<storage, read> fluid_full_src: array<u32>;

@group(0) @binding(8) var<storage, read> wet_conc_src0: array<u32>;
@group(0) @binding(9) var<storage, read> wet_conc_src1: array<u32>;
@group(0) @binding(10) var<storage, read> wet_conc_src2: array<u32>;
@group(0) @binding(11) var<storage, read> wet_conc_src3: array<u32>;

@group(0) @binding(12) var<storage, read_write> wet_conc_dst0: array<u32>;
@group(0) @binding(13) var<storage, read_write> wet_conc_dst1: array<u32>;
@group(0) @binding(14) var<storage, read_write> wet_conc_dst2: array<u32>;
@group(0) @binding(15) var<storage, read_write> wet_conc_dst3: array<u32>;

@group(0) @binding(16) var<storage, read_write> settled_conc0: array<u32>;
@group(0) @binding(17) var<storage, read_write> settled_conc1: array<u32>;
@group(0) @binding(18) var<storage, read_write> settled_conc2: array<u32>;
@group(0) @binding(19) var<storage, read_write> settled_conc3: array<u32>;

@group(0) @binding(20) var<storage, read_write> tile_stats_flags: array<atomic<u32>>;

@group(0) @binding(21) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(22) var paper_sampler: sampler;
@group(0) @binding(23) var<storage, read> fluid_water_f32_src: array<vec2<f32>>;
@group(0) @binding(24) var paper_macro_tex: texture_2d<f32>;
// Masking-fluid reserve (`R8x4` packed, ADR-0009): sealed pixels are zero-flux walls.
@group(0) @binding(25) var<storage, read> mask_buf: array<u32>;

// Fast local-tile-first check whether full-res pixel `(px, py)` is sealed by dried masking fluid.
fn px_mask_sealed_fast_m(
    px: i32,
    py: i32,
    tile_px0: i32,
    tile_py0: i32,
    local_mask_slot: u32,
) -> bool {
    if (px < 0 || py < 0 || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
        return false;
    }
    let lx = px - tile_px0;
    let ly = py - tile_py0;
    var slot = UNALLOCATED_SLOT;
    var ux = 0u;
    var uy = 0u;
    if (lx >= 0 && lx < i32(TILE_SIZE) && ly >= 0 && ly < i32(TILE_SIZE)) {
        slot = local_mask_slot;
        ux = u32(lx);
        uy = u32(ly);
    } else {
        let tx = u32(px) / TILE_SIZE;
        let ty = u32(py) / TILE_SIZE;
        slot = tile_table[ty * sim.grid_w + tx].mask_slot;
        ux = u32(px) % TILE_SIZE;
        uy = u32(py) % TILE_SIZE;
    }
    if (slot == UNALLOCATED_SLOT) {
        return false;
    }
    return unpack_mask_byte(mask_buf[mask_tile_word_idx(slot, ux, uy)], ux) >= MASK_SEAL_THRESHOLD;
}

var<workgroup> wg_has_pigment: atomic<u32>;
var<workgroup> wg_bank_has_work: atomic<u32>;
var<workgroup> wg_settled_nonempty: atomic<u32>;
var<workgroup> wg_settled_checked: atomic<u32>;
var<workgroup> sh_ff: array<vec4<f32>, 100>;
var<workgroup> sh_c: array<vec4<f32>, 100>;
var<workgroup> sh_h: array<f32, 100>;
var<workgroup> sh_vel: array<vec2<f32>, 36>;
var<workgroup> sh_seal: array<u32, 100>;

struct FaceHydro {
    // mode: 0 = dry/no-link, 1 = interior link, 2 = outside canvas drain
    mode: u32,
    v_base: f32,
    valley_slope: f32,
    diff_factor: f32,
    diff_cap: f32,
    cap_in: f32,
    cap_out: f32,
    outside_rate: f32,
};

fn read_full_fast_m(
    px: i32,
    py: i32,
    tile_px0: i32,
    tile_py0: i32,
    local_full_slot: u32,
) -> vec4<f32> {
    if (px < 0 || py < 0 || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
        return vec4<f32>(0.0);
    }
    let lx = px - tile_px0;
    let ly = py - tile_py0;
    var slot = UNALLOCATED_SLOT;
    var ux = 0u;
    var uy = 0u;
    if (lx >= 0 && lx < i32(TILE_SIZE) && ly >= 0 && ly < i32(TILE_SIZE)) {
        slot = local_full_slot;
        ux = u32(lx);
        uy = u32(ly);
    } else {
        let tx = u32(px) / TILE_SIZE;
        let ty = u32(py) / TILE_SIZE;
        slot = tile_table[ty * sim.grid_w + tx].fluid_full_slot;
        ux = u32(px) % TILE_SIZE;
        uy = u32(py) % TILE_SIZE;
    }
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let px_idx = full_tile_px_idx(slot, ux, uy);
    let w = fluid_water_f32_src[px_idx];
    let zword = fluid_full_src[px_idx * 2u + 1u];
    if (w.x <= 0.0 && w.y <= 0.0 && zword == 0u) {
        return vec4<f32>(0.0);
    }
    let zw = unpack2x16float(zword);
    return vec4<f32>(max(w.x, 0.0), max(w.y, 0.0), clamp(zw.x, 0.0, 1.0), clamp(zw.y, 0.0, 1.0));
}

fn read_wet_bank_words(bank: u32, idx: u32) -> vec2<u32> {
    if (bank == 0u) { return vec2<u32>(wet_conc_src0[idx], wet_conc_src0[idx + 1u]); }
    if (bank == 1u) { return vec2<u32>(wet_conc_src1[idx], wet_conc_src1[idx + 1u]); }
    if (bank == 2u) { return vec2<u32>(wet_conc_src2[idx], wet_conc_src2[idx + 1u]); }
    return vec2<u32>(wet_conc_src3[idx], wet_conc_src3[idx + 1u]);
}

fn write_wet_bank_words(bank: u32, idx: u32, w: vec2<u32>) {
    if (bank == 0u) {
        wet_conc_dst0[idx] = w.x;
        wet_conc_dst0[idx + 1u] = w.y;
    } else if (bank == 1u) {
        wet_conc_dst1[idx] = w.x;
        wet_conc_dst1[idx + 1u] = w.y;
    } else if (bank == 2u) {
        wet_conc_dst2[idx] = w.x;
        wet_conc_dst2[idx + 1u] = w.y;
    } else {
        wet_conc_dst3[idx] = w.x;
        wet_conc_dst3[idx + 1u] = w.y;
    }
}

fn read_settled_bank_words(bank: u32, idx: u32) -> vec2<u32> {
    if (bank == 0u) { return vec2<u32>(settled_conc0[idx], settled_conc0[idx + 1u]); }
    if (bank == 1u) { return vec2<u32>(settled_conc1[idx], settled_conc1[idx + 1u]); }
    if (bank == 2u) { return vec2<u32>(settled_conc2[idx], settled_conc2[idx + 1u]); }
    return vec2<u32>(settled_conc3[idx], settled_conc3[idx + 1u]);
}

fn write_settled_bank_words(bank: u32, idx: u32, w: vec2<u32>) {
    if (bank == 0u) {
        settled_conc0[idx] = w.x;
        settled_conc0[idx + 1u] = w.y;
    } else if (bank == 1u) {
        settled_conc1[idx] = w.x;
        settled_conc1[idx + 1u] = w.y;
    } else if (bank == 2u) {
        settled_conc2[idx] = w.x;
        settled_conc2[idx + 1u] = w.y;
    } else {
        settled_conc3[idx] = w.x;
        settled_conc3[idx + 1u] = w.y;
    }
}

fn read_conc_words_fast_m(
    px: i32,
    py: i32,
    tile_px0: i32,
    tile_py0: i32,
    local_wet_slot: u32,
    bank: u32,
) -> vec2<u32> {
    if (px < 0 || py < 0 || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
        return vec2<u32>(0u, 0u);
    }
    let lx = px - tile_px0;
    let ly = py - tile_py0;
    if (lx >= 0 && lx < i32(TILE_SIZE) && ly >= 0 && ly < i32(TILE_SIZE)) {
        let idx = full_tile_u32_idx(local_wet_slot, u32(lx), u32(ly));
        return read_wet_bank_words(bank, idx);
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let slot = tile_table[ty * sim.grid_w + tx].wet_conc_slots[bank];
    if (slot == UNALLOCATED_SLOT) {
        return vec2<u32>(0u, 0u);
    }
    let idx = full_tile_u32_idx(slot, u32(px) % TILE_SIZE, u32(py) % TILE_SIZE);
    return read_wet_bank_words(bank, idx);
}

fn read_half_vel_fast_m(
    gx: i32,
    gy: i32,
    tile_hx0: i32,
    tile_hy0: i32,
    local_half_slot: u32,
) -> vec2<f32> {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return vec2<f32>(0.0);
    }
    if (local_half_slot != UNALLOCATED_SLOT) {
        let lhx = gx - tile_hx0;
        let lhy = gy - tile_hy0;
        if (lhx >= 0 && lhx < i32(HALF_TILE_SIZE) && lhy >= 0 && lhy < i32(HALF_TILE_SIZE)) {
            let idx = half_tile_u32_idx(local_half_slot, u32(lhx), u32(lhy));
            return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u])).xy;
        }
    }
    let tx = u32(gx) / HALF_TILE_SIZE;
    let ty = u32(gy) / HALF_TILE_SIZE;
    let slot = tile_table[ty * sim.grid_w + tx].fluid_half_slot;
    if (slot == UNALLOCATED_SLOT) {
        return vec2<f32>(0.0);
    }
    let idx = half_tile_u32_idx(slot, u32(gx) % HALF_TILE_SIZE, u32(gy) % HALF_TILE_SIZE);
    return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u])).xy;
}

fn sample_vel_shared_m(px: i32, py: i32, base_hx: i32, base_hy: i32) -> vec2<f32> {
    let hp = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5) * 0.5 - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(hp));
    let f = fract(hp);
    let sx = u32(i0.x - base_hx);
    let sy = u32(i0.y - base_hy);
    let row0 = sy * 6u + sx;
    let v00 = sh_vel[row0];
    let v10 = sh_vel[row0 + 1u];
    let v01 = sh_vel[row0 + 6u];
    let v11 = sh_vel[row0 + 7u];
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

fn compute_face_hydro(
    ff_p: vec4<f32>,
    h_p: f32,
    ff_q: vec4<f32>,
    h_q: f32,
    v_face_px_per_sec: f32,
    grav_align: f32,
    grav_mag: f32,
    dt: f32,
    is_outside_canvas: bool,
    is_unallocated_fluid_wall: bool,
) -> FaceHydro {
    if (is_unallocated_fluid_wall) {
        return FaceHydro(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    }
    let step_scale = dt * REF_SIM_HZ;
    let v_face = v_face_px_per_sec * dt;

    if (is_outside_canvas) {
        let out_rate = clamp(v_face + max(grav_align, 0.0) * (0.30 * step_scale), 0.0, min(0.22 * step_scale, 0.22)) * smoothstep(0.02, 0.15, ff_p.x);
        return FaceHydro(2u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, out_rate);
    }
    let wet_link = min(smoothstep(0.015, 0.10, ff_p.z), smoothstep(0.015, 0.10, ff_q.z));
    if (wet_link < 0.001) {
        return FaceHydro(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    }
    let film_p = smoothstep(0.015, 0.16, ff_p.x + ff_p.y * 0.35);
    let film_q = smoothstep(0.015, 0.16, ff_q.x + ff_q.y * 0.35);
    let film_link = min(film_p, film_q);
    let h_mid = 0.5 * (h_p + h_q);

    let v_edge = 0.74 * step_scale * sim.edge_darkening_strength * (ff_q.w - ff_p.w);
    let backrun_tooth = 1.38 - 0.78 * h_mid;
    let v_backrun = 1.15 * step_scale * sim.backrun_strength * (ff_p.x - ff_q.x) * film_link * backrun_tooth;
    let valley_mid = clamp(1.0 - h_mid, 0.0, 1.0);
    let v_grav_out = max(grav_align, 0.0) * (0.95 + 0.60 * valley_mid) * smoothstep(0.05, 0.24, ff_p.x) * step_scale;
    let v_grav_in = max(-grav_align, 0.0) * (0.95 + 0.60 * valley_mid) * smoothstep(0.05, 0.24, ff_q.x) * step_scale;
    let v_slope = (h_p - h_q) * (0.28 * grav_mag * film_link * step_scale);
    let v_base = (v_face + v_edge + v_backrun + v_slope + v_grav_out - v_grav_in) * wet_link;

    let valley_slope = (h_p - h_q) * (0.34 * sim.granulation_strength * film_link * wet_link * step_scale);
    let is_tilted = grav_mag > 0.10;
    let is_diag_tilt = abs(sim.gravity.x) > 0.15 && abs(sim.gravity.y) > 0.15;
    let base_cap_60 = select(0.185, select(0.13, 0.12, is_diag_tilt), is_tilted);
    let down_cap_60 = select(0.36, 0.27, is_diag_tilt);
    let cap_out_60 = select(base_cap_60, down_cap_60, grav_align > 0.15);
    let cap_in_60 = select(base_cap_60, down_cap_60, grav_align < -0.15);
    let cap_out = min(cap_out_60 * step_scale, cap_out_60);
    let cap_in = min(cap_in_60 * step_scale, cap_in_60);

    let deep_wet = min(smoothstep(0.20, 0.52, ff_p.x), smoothstep(0.20, 0.52, ff_q.x));
    let diff_base = mix(0.105, 0.135, deep_wet) * step_scale;
    let diff_factor = diff_base * film_link * wet_link;
    let diff_cap = min(0.135 * step_scale, 0.135);
    return FaceHydro(1u, v_base, valley_slope, diff_factor, diff_cap, cap_in, cap_out, 0.0);
}

fn eval_bank_face_flux(
    fh: FaceHydro,
    c_p: vec4<f32>,
    c_q: vec4<f32>,
    diff_rates: vec4<f32>,
    gran_drift_rates: vec4<f32>,
    is_bank_wall: bool,
) -> vec4<f32> {
    if (is_bank_wall || fh.mode == 0u) {
        return vec4<f32>(0.0);
    }
    if (fh.mode == 2u) {
        return c_p * fh.outside_rate;
    }
    let v_slot = clamp(
        vec4<f32>(fh.v_base) + gran_drift_rates * fh.valley_slope,
        vec4<f32>(-fh.cap_in),
        vec4<f32>(fh.cap_out),
    );
    let adv = max(v_slot, vec4<f32>(0.0)) * c_p + min(v_slot, vec4<f32>(0.0)) * c_q;
    let d_coeff = clamp(diff_rates * fh.diff_factor, vec4<f32>(0.0), vec4<f32>(fh.diff_cap));
    let diff = d_coeff * (c_p - c_q);
    return clamp(adv + diff, -fh.cap_in * c_q, fh.cap_out * c_p);
}

@compute @workgroup_size(8, 8, 1)
fn pigment_transport_multi_step(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 8u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_has_pigment, 0u);
        atomicStore(&wg_bank_has_work, 0u);
        atomicStore(&wg_settled_nonempty, 0u);
        atomicStore(&wg_settled_checked, 0u);
    }
    workgroupBarrier();

    let has_mask = (sim.drying_mode & SIM_FLAG_HAS_MASK) != 0u;
    let drying_mode = sim.drying_mode & DRYING_MODE_MASK;
    let active_mask = bank_mask_u.active_mask;

    var has_tile = false;
    var tile_idx = 0u;
    var full_slot = UNALLOCATED_SLOT;
    var half_slot = UNALLOCATED_SLOT;
    var local_mask_slot = UNALLOCATED_SLOT;
    var wet_slots = vec4<u32>(UNALLOCATED_SLOT);
    var settled_slots = vec4<u32>(UNALLOCATED_SLOT);
    var tx = 0u;
    var ty = 0u;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        full_slot = entry.fluid_full_slot;
        if (full_slot != UNALLOCATED_SLOT) {
            wet_slots = entry.wet_conc_slots;
            settled_slots = entry.settled_slots;
            if (any(wet_slots != vec4<u32>(UNALLOCATED_SLOT))) {
                has_tile = true;
                half_slot = entry.fluid_half_slot;
                local_mask_slot = entry.mask_slot;
                tx = tile_idx % sim.grid_w;
                ty = tile_idx / sim.grid_w;
            }
        }
    }

    let tile_px0 = i32(tx * TILE_SIZE);
    let tile_py0 = i32(ty * TILE_SIZE);
    let wg_lx = wid.x * 8u;
    let wg_ly = wid.y * 8u;
    let base_px = tile_px0 + i32(wg_lx) - 1;
    let base_py = tile_py0 + i32(wg_ly) - 1;
    let lx = gid.x;
    let ly = gid.y;
    let px = tile_px0 + i32(lx);
    let py = tile_py0 + i32(ly);
    let in_canvas = px < i32(sim.canvas_w) && py < i32(sim.canvas_h);
    let base_hx = i32((tx * TILE_SIZE + wg_lx) >> 1u) - 1;
    let base_hy = i32((ty * TILE_SIZE + wg_ly) >> 1u) - 1;

    // Phase 0: Scan active banks for ANY wet or settled pigment BEFORE fetching `sh_ff`,
    // `sh_h` (288 tex fetches/wg), `sh_vel`, `sh_seal`, or running `compute_face_hydro`.
    // Also caches per-bank `settled_conc` raw words in registers to avoid reading them twice.
    var settled_words_all = array<vec2<u32>, 4>(
        vec2<u32>(0u, 0u),
        vec2<u32>(0u, 0u),
        vec2<u32>(0u, 0u),
        vec2<u32>(0u, 0u),
    );
    if (has_tile) {
        for (var bank = 0u; bank < 4u; bank = bank + 1u) {
            if ((active_mask & (1u << bank)) == 0u) {
                continue;
            }
            let wet_slot = wet_slots[bank];
            if (wet_slot == UNALLOCATED_SLOT) {
                continue;
            }
            let settled_slot = settled_slots[bank];
            let has_settled = settled_slot != UNALLOCATED_SLOT;
            if (has_settled && tid == 0u) {
                atomicOr(&wg_settled_checked, 1u << bank);
            }
            var found = false;
            if (has_settled && in_canvas) {
                let sc_idx = full_tile_u32_idx(settled_slot, lx, ly);
                let sw = read_settled_bank_words(bank, sc_idx);
                settled_words_all[bank] = sw;
                if ((sw.x | sw.y) != 0u) {
                    found = true;
                }
            }
            if (!found) {
                for (var idx = tid; idx < 100u; idx += 64u) {
                    let sx = idx % 10u;
                    let sy = idx / 10u;
                    let is_corner = (sx == 0u || sx == 9u) && (sy == 0u || sy == 9u);
                    if (!is_corner) {
                        let words = read_conc_words_fast_m(base_px + i32(sx), base_py + i32(sy), tile_px0, tile_py0, wet_slot, bank);
                        if ((words.x | words.y) != 0u) {
                            found = true;
                            break;
                        }
                    }
                }
            }
            if (found) {
                atomicOr(&wg_bank_has_work, 1u << bank);
            }
        }
    }
    workgroupBarrier();

    let work_mask = atomicLoad(&wg_bank_has_work);

    // Phase 1: Load shared hydrodynamics ONCE for ALL active banks ONLY when at least one bank has work!
    if (has_tile && work_mask != 0u) {
        for (var idx = tid; idx < 100u; idx += 64u) {
            let sx = idx % 10u;
            let sy = idx / 10u;
            let is_corner = (sx == 0u || sx == 9u) && (sy == 0u || sy == 9u);
            if (!is_corner) {
                let gx = base_px + i32(sx);
                let gy = base_py + i32(sy);
                sh_ff[idx] = read_full_fast_m(gx, gy, tile_px0, tile_py0, full_slot);
                let pxc = vec2<f32>(f32(gx) + 0.5, f32(gy) + 0.5);
                sh_h[idx] = sample_paper_height_baked(pxc, support_u, paper_height_tex, paper_macro_tex, paper_sampler);
                if (has_mask) {
                    sh_seal[idx] = select(0u, 1u, px_mask_sealed_fast_m(gx, gy, tile_px0, tile_py0, local_mask_slot));
                }
            }
        }
        if (tid < 36u) {
            let tile_hx0 = i32(tx * HALF_TILE_SIZE);
            let tile_hy0 = i32(ty * HALF_TILE_SIZE);
            let vx = base_hx + i32(tid % 6u);
            let vy = base_hy + i32(tid / 6u);
            sh_vel[tid] = read_half_vel_fast_m(vx, vy, tile_hx0, tile_hy0, half_slot);
        }
    }
    workgroupBarrier();

    // Precompute bank-independent hydrodynamics & settling scalars ONCE per pixel!
    let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);
    var face_r = FaceHydro(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    var face_l = FaceHydro(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    var face_d = FaceHydro(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    var face_u = FaceHydro(0u, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    var valley_factor = 0.0;
    var settle_common = 0.0;
    var rewet_drive = 0.0;
    var force_dry_settle = false;

    if (has_tile && in_canvas && work_mask != 0u) {
        let ff_c = sh_ff[s_idx];
        let ff_r = sh_ff[s_idx + 1u];
        let ff_l = sh_ff[s_idx - 1u];
        let ff_d = sh_ff[s_idx + 10u];
        let ff_u = sh_ff[s_idx - 10u];

        let h_c = sh_h[s_idx];
        let h_r = sh_h[s_idx + 1u];
        let h_l = sh_h[s_idx - 1u];
        let h_d = sh_h[s_idx + 10u];
        let h_u = sh_h[s_idx - 10u];

        let vel_c = sample_vel_shared_m(px, py, base_hx, base_hy);
        let vel_r = sample_vel_shared_m(px + 1, py, base_hx, base_hy);
        let vel_l = sample_vel_shared_m(px - 1, py, base_hx, base_hy);
        let vel_d = sample_vel_shared_m(px, py + 1, base_hx, base_hy);
        let vel_u = sample_vel_shared_m(px, py - 1, base_hx, base_hy);

        let v_r = 0.5 * (vel_c.x + vel_r.x);
        let v_l = -0.5 * (vel_c.x + vel_l.x);
        let v_d = 0.5 * (vel_c.y + vel_d.y);
        let v_u = -0.5 * (vel_c.y + vel_u.y);
        let grav_mag = length(sim.gravity);
        let dt = clamp(sim.dt_sec, 0.0005, 0.05);

        let tile_fwall_r = (lx == TILE_SIZE - 1u) && (tx + 1u < sim.grid_w)
            && (tile_table[tile_idx + 1u].fluid_full_slot == UNALLOCATED_SLOT);
        let tile_fwall_l = (lx == 0u) && (tx > 0u)
            && (tile_table[tile_idx - 1u].fluid_full_slot == UNALLOCATED_SLOT);
        let tile_fwall_d = (ly == TILE_SIZE - 1u) && (ty + 1u < sim.grid_h)
            && (tile_table[tile_idx + sim.grid_w].fluid_full_slot == UNALLOCATED_SLOT);
        let tile_fwall_u = (ly == 0u) && (ty > 0u)
            && (tile_table[tile_idx - sim.grid_w].fluid_full_slot == UNALLOCATED_SLOT);
        // Masking fluid seals faces exactly like unallocated tiles: no advection, no diffusion (ADR-0009).
        var fwall_r = tile_fwall_r;
        var fwall_l = tile_fwall_l;
        var fwall_d = tile_fwall_d;
        var fwall_u = tile_fwall_u;
        if (has_mask) {
            let sealed_c = sh_seal[s_idx] != 0u;
            fwall_r = tile_fwall_r || sealed_c || sh_seal[s_idx + 1u] != 0u;
            fwall_l = tile_fwall_l || sealed_c || sh_seal[s_idx - 1u] != 0u;
            fwall_d = tile_fwall_d || sealed_c || sh_seal[s_idx + 10u] != 0u;
            fwall_u = tile_fwall_u || sealed_c || sh_seal[s_idx - 10u] != 0u;
        }

        face_r = compute_face_hydro(ff_c, h_c, ff_r, h_r, v_r, sim.gravity.x, grav_mag, dt, px + 1 >= i32(sim.canvas_w), fwall_r);
        face_l = compute_face_hydro(ff_c, h_c, ff_l, h_l, v_l, -sim.gravity.x, grav_mag, dt, px - 1 < 0, fwall_l);
        face_d = compute_face_hydro(ff_c, h_c, ff_d, h_d, v_d, sim.gravity.y, grav_mag, dt, py + 1 >= i32(sim.canvas_h), fwall_d);
        face_u = compute_face_hydro(ff_c, h_c, ff_u, h_u, v_u, -sim.gravity.y, grav_mag, dt, py - 1 < 0, fwall_u);

        let free_w = ff_c.x;
        let cap_w = ff_c.y;
        let evap_e = ff_c.w;

        let valley = pow(clamp(1.0 - h_c, 0.0, 1.0), 1.40);
        valley_factor = 0.14 + 2.45 * valley;

        let flow_keep_suspended = 1.0 - 0.80 * clamp(grav_mag, 0.0, 1.0) * smoothstep(0.05, 0.22, free_w);
        let thin_factor = 1.0 - smoothstep(0.015, 0.26, free_w);
        let thin_boost = 0.65 + 7.5 * thin_factor * thin_factor;
        let edge_boost = 1.0 + 3.0 * evap_e * sim.edge_darkening_strength * flow_keep_suspended;
        var settle_base = 0.080 * flow_keep_suspended;
        if (drying_mode == DRYING_INSTANT_BURST) {
            settle_base = 1.45;
        } else if (drying_mode == DRYING_PAUSED) {
            settle_base = 0.045 * flow_keep_suspended;
        }
        settle_common = settle_base * dt * thin_boost * edge_boost;
        force_dry_settle = free_w < 0.002 && cap_w < 0.002;
        if (free_w > 0.14 && drying_mode != DRYING_INSTANT_BURST) {
            rewet_drive = smoothstep(0.14, 0.55, free_w) * sim.rewet_rate * 0.34 * dt;
        }
    }

    // Phase 2: Iterate uniformly over active global banks (0..4) reusing `sh_c` & precomputed `face_*`!
    for (var bank = 0u; bank < 4u; bank = bank + 1u) {
        if ((active_mask & (1u << bank)) == 0u) {
            continue;
        }

        let wet_slot = wet_slots[bank];
        let settled_slot = settled_slots[bank];
        let bank_valid = has_tile && wet_slot != UNALLOCATED_SLOT;
        let has_settled = settled_slot != UNALLOCATED_SLOT;
        let bank_has_work = (work_mask & (1u << bank)) != 0u;

        if (bank_valid && bank_has_work) {
            for (var idx = tid; idx < 100u; idx += 64u) {
                let sx = idx % 10u;
                let sy = idx / 10u;
                let is_corner = (sx == 0u || sx == 9u) && (sy == 0u || sy == 9u);
                if (!is_corner) {
                    let words = read_conc_words_fast_m(base_px + i32(sx), base_py + i32(sy), tile_px0, tile_py0, wet_slot, bank);
                    if ((words.x | words.y) != 0u) {
                        sh_c[idx] = max(unpack_rgba16f(words), vec4<f32>(0.0));
                    } else {
                        sh_c[idx] = vec4<f32>(0.0);
                    }
                }
            }
        }
        workgroupBarrier();

        if (bank_valid) {
            let dst_idx = full_tile_u32_idx(wet_slot, lx, ly);
            if (!bank_has_work || !in_canvas) {
                write_wet_bank_words(bank, dst_idx, vec2<u32>(0u, 0u));
            } else {
                let p_base = bank * 4u;
                let diff_rates = vec4<f32>(
                    pigments.slots[p_base + 0u].phys_b.x,
                    pigments.slots[p_base + 1u].phys_b.x,
                    pigments.slots[p_base + 2u].phys_b.x,
                    pigments.slots[p_base + 3u].phys_b.x,
                );
                let gran_vec = vec4<f32>(
                    pigments.slots[p_base + 0u].phys_a.x,
                    pigments.slots[p_base + 1u].phys_a.x,
                    pigments.slots[p_base + 2u].phys_a.x,
                    pigments.slots[p_base + 3u].phys_a.x,
                );
                let stain_vec = vec4<f32>(
                    pigments.slots[p_base + 0u].phys_a.y,
                    pigments.slots[p_base + 1u].phys_a.y,
                    pigments.slots[p_base + 2u].phys_a.y,
                    pigments.slots[p_base + 3u].phys_a.y,
                );
                let density_vec = vec4<f32>(
                    pigments.slots[p_base + 0u].phys_a.w,
                    pigments.slots[p_base + 1u].phys_a.w,
                    pigments.slots[p_base + 2u].phys_a.w,
                    pigments.slots[p_base + 3u].phys_a.w,
                );
                let gran_drift_rates = gran_vec * density_vec;

                let bwall_r = (lx == TILE_SIZE - 1u) && (tx + 1u < sim.grid_w)
                    && (tile_table[tile_idx + 1u].wet_conc_slots[bank] == UNALLOCATED_SLOT);
                let bwall_l = (lx == 0u) && (tx > 0u)
                    && (tile_table[tile_idx - 1u].wet_conc_slots[bank] == UNALLOCATED_SLOT);
                let bwall_d = (ly == TILE_SIZE - 1u) && (ty + 1u < sim.grid_h)
                    && (tile_table[tile_idx + sim.grid_w].wet_conc_slots[bank] == UNALLOCATED_SLOT);
                let bwall_u = (ly == 0u) && (ty > 0u)
                    && (tile_table[tile_idx - sim.grid_w].wet_conc_slots[bank] == UNALLOCATED_SLOT);

                let c_c = sh_c[s_idx];
                let f_r = eval_bank_face_flux(face_r, c_c, sh_c[s_idx + 1u], diff_rates, gran_drift_rates, bwall_r);
                let f_l = eval_bank_face_flux(face_l, c_c, sh_c[s_idx - 1u], diff_rates, gran_drift_rates, bwall_l);
                let f_d = eval_bank_face_flux(face_d, c_c, sh_c[s_idx + 10u], diff_rates, gran_drift_rates, bwall_d);
                let f_u = eval_bank_face_flux(face_u, c_c, sh_c[s_idx - 10u], diff_rates, gran_drift_rates, bwall_u);

                var conc = clamp(c_c - (f_r + f_l + f_d + f_u), vec4<f32>(0.0), vec4<f32>(5.0));

                let settled_words = settled_words_all[bank];
                var settled = vec4<f32>(0.0);
                if (has_settled && (settled_words.x | settled_words.y) != 0u) {
                    settled = max(unpack_rgba16f(settled_words), vec4<f32>(0.0));
                }
                let settled_orig = settled;

                let gran_bias = mix(
                    vec4<f32>(1.0),
                    vec4<f32>(valley_factor),
                    clamp(gran_vec * sim.granulation_strength, vec4<f32>(0.0), vec4<f32>(1.0)),
                );
                let settle_frac = clamp(
                    gran_bias * density_vec * settle_common,
                    vec4<f32>(0.0),
                    vec4<f32>(0.85),
                );
                var delta_settle = conc * settle_frac;
                if (force_dry_settle) {
                    delta_settle = conc;
                }

                var delta_rewet = vec4<f32>(0.0);
                if (has_settled && rewet_drive > 0.0) {
                    let lift_ability = clamp(vec4<f32>(1.0) - stain_vec, vec4<f32>(0.0), vec4<f32>(1.0));
                    let rewet_frac = clamp(lift_ability * rewet_drive, vec4<f32>(0.0), vec4<f32>(0.28));
                    delta_rewet = settled * rewet_frac;
                }

                let net_to_settled = delta_settle - delta_rewet;
                if (has_settled && any(net_to_settled != vec4<f32>(0.0))) {
                    let settled_target = clamp(settled + net_to_settled, vec4<f32>(0.0), vec4<f32>(5.0));
                    let r_base = sim.step_index * 17u + bank * 97u;
                    let p_coord = vec2<f32>(f32(px), f32(py));
                    let rand4 = vec4<f32>(
                        hash21(p_coord, r_base + 1u),
                        hash21(p_coord, r_base + 2u),
                        hash21(p_coord, r_base + 3u),
                        hash21(p_coord, r_base + 4u),
                    );
                    var settled_q = stochastic_round_f16_vec4(settled_target, rand4);
                    let avail_max = settled_orig + conc;
                    settled_q = select(settled_q, min(settled_target, avail_max), settled_q > avail_max);
                    let actual_net = settled_q - settled_orig;
                    settled = settled_q;
                    conc = clamp(conc - actual_net, vec4<f32>(0.0), vec4<f32>(5.0));
                } else {
                    conc = max(conc - delta_settle, vec4<f32>(0.0));
                }

                write_wet_bank_words(bank, dst_idx, pack_rgba16f(conc));
                if (has_settled && any(settled != settled_orig)) {
                    let sc_idx = full_tile_u32_idx(settled_slot, lx, ly);
                    write_settled_bank_words(bank, sc_idx, pack_rgba16f(settled));
                }
                if (has_settled && (settled.x + settled.y + settled.z + settled.w > 1e-4)) {
                    atomicOr(&wg_settled_nonempty, 1u << bank);
                }
                if (conc.x + conc.y + conc.z + conc.w > 0.0005) {
                    atomicStore(&wg_has_pigment, 1u);
                }
            }
        }
        workgroupBarrier();
    }

    if (has_tile && tid == 0u) {
        var flags = 0u;
        if (atomicLoad(&wg_has_pigment) != 0u) {
            flags |= TILE_STAT_HAS_WET_PIGMENT;
        }
        let s_checked = atomicLoad(&wg_settled_checked) & 0xFu;
        let s_nonempty = atomicLoad(&wg_settled_nonempty) & 0xFu;
        flags |= (s_nonempty << TILE_STAT_HAS_SETTLED_SHIFT) | (s_checked << TILE_STAT_CHECKED_SETTLED_SHIFT);
        if (flags != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], flags);
        }
    }
}
