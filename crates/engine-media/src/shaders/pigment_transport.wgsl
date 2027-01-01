// Pass C: Full-resolution (64x64 per tile) conservative face-flux pigment advection,
// wet-in-wet diffusion, edge-darkening convective piling, differential valley granulation,
// sedimentation into `settled_conc`, and selective progressive rewetting — parameterized per
// active pigment bank (`0..4` = all 16 pigment slots!).

struct BankUniform {
    bank_index: u32,
    _pad0: u32,
    _pad1: u32,
    _pad2: u32,
};

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;
@group(0) @binding(2) var<uniform> pigments: PigmentTable;
@group(0) @binding(3) var<uniform> bank_u: BankUniform;

@group(0) @binding(4) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(5) var<storage, read> active_tiles: array<u32>;
@group(0) @binding(6) var<storage, read> fluid_half_src: array<u32>;
@group(0) @binding(7) var<storage, read> fluid_full_src: array<u32>;
@group(0) @binding(8) var<storage, read> wet_conc_src: array<u32>;
@group(0) @binding(9) var<storage, read_write> wet_conc_dst: array<u32>;
@group(0) @binding(10) var<storage, read_write> settled_conc: array<u32>;
@group(0) @binding(11) var<storage, read_write> tile_stats_flags: array<atomic<u32>>;

@group(0) @binding(12) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(13) var paper_sampler: sampler;
@group(0) @binding(14) var<storage, read> fluid_water_f32_src: array<vec2<f32>>;
@group(0) @binding(15) var paper_macro_tex: texture_2d<f32>;
// Masking-fluid reserve (`R8x4` packed, ADR-0009): sealed pixels are zero-flux walls.
@group(0) @binding(16) var<storage, read> mask_buf: array<u32>;

// Fast local-tile-first check whether full-res pixel `(px, py)` is sealed by dried masking fluid.
fn px_mask_sealed_fast(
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
var<workgroup> wg_any_work: atomic<u32>;
var<workgroup> wg_has_settled: atomic<u32>;
var<workgroup> sh_ff: array<vec4<f32>, 324>;
var<workgroup> sh_c: array<vec4<f32>, 324>;
var<workgroup> sh_h: array<f32, 324>;
var<workgroup> sh_vel: array<vec2<f32>, 100>;
var<workgroup> sh_seal: array<u32, 324>;

fn read_full_fast(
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
    let zword = fluid_full_src[px_idx];
    if (w.x <= 0.0 && w.y <= 0.0 && zword == 0u) {
        return vec4<f32>(0.0);
    }
    let zw = unpack2x16float(zword);
    return vec4<f32>(max(w.x, 0.0), max(w.y, 0.0), clamp(zw.x, 0.0, 1.0), clamp(zw.y, 0.0, 1.0));
}

fn read_conc_words_fast(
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
        return vec2<u32>(wet_conc_src[idx], wet_conc_src[idx + 1u]);
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let slot = tile_table[ty * sim.grid_w + tx].wet_conc_slots[bank];
    if (slot == UNALLOCATED_SLOT) {
        return vec2<u32>(0u, 0u);
    }
    let idx = full_tile_u32_idx(slot, u32(px) % TILE_SIZE, u32(py) % TILE_SIZE);
    return vec2<u32>(wet_conc_src[idx], wet_conc_src[idx + 1u]);
}

fn read_half_vel_fast(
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
    let hx = u32(gx) % HALF_TILE_SIZE;
    let hy = u32(gy) % HALF_TILE_SIZE;
    let idx = half_tile_u32_idx(slot, hx, hy);
    return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u])).xy;
}

fn sample_vel_shared(px: i32, py: i32, base_hx: i32, base_hy: i32) -> vec2<f32> {
    let hp = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5) * 0.5 - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(hp));
    let f = fract(hp);
    let sx = u32(i0.x - base_hx);
    let sy = u32(i0.y - base_hy);
    let row0 = sy * 10u + sx;
    let v00 = sh_vel[row0];
    let v10 = sh_vel[row0 + 1u];
    let v01 = sh_vel[row0 + 10u];
    let v11 = sh_vel[row0 + 11u];
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

fn sample_vel_shared_x(px: i32, py: i32, base_hx: i32, base_hy: i32) -> f32 {
    let hp = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5) * 0.5 - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(hp));
    let f = fract(hp);
    let sx = u32(i0.x - base_hx);
    let sy = u32(i0.y - base_hy);
    let row0 = sy * 10u + sx;
    return mix(
        mix(sh_vel[row0].x, sh_vel[row0 + 1u].x, f.x),
        mix(sh_vel[row0 + 10u].x, sh_vel[row0 + 11u].x, f.x),
        f.y,
    );
}

fn sample_vel_shared_y(px: i32, py: i32, base_hx: i32, base_hy: i32) -> f32 {
    let hp = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5) * 0.5 - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(hp));
    let f = fract(hp);
    let sx = u32(i0.x - base_hx);
    let sy = u32(i0.y - base_hy);
    let row0 = sy * 10u + sx;
    return mix(
        mix(sh_vel[row0].y, sh_vel[row0 + 1u].y, f.x),
        mix(sh_vel[row0 + 10u].y, sh_vel[row0 + 11u].y, f.x),
        f.y,
    );
}

// Strictly symmetric, mass-conserving face flux for the active bank's 4 pigment slots:
// rate-independent fluid advection + evaporative edge suction + backrun radial push +
// wet-in-wet diffusion + differential valley-settling drift (granulation), with zero-flux
// reflective walls on unallocated neighbor tiles!
fn pigment_face_flux(
    c_p: vec4<f32>,
    ff_p: vec4<f32>,
    h_p: f32,
    c_q: vec4<f32>,
    ff_q: vec4<f32>,
    h_q: f32,
    v_face_px_per_sec: f32,
    grav_align: f32,
    grav_mag: f32,
    diff_rates: vec4<f32>,
    gran_drift_rates: vec4<f32>,
    dt: f32,
    is_outside_canvas: bool,
    is_unallocated_wall: bool,
) -> vec4<f32> {
    if (is_unallocated_wall) {
        return vec4<f32>(0.0);
    }
    let step_scale = dt * REF_SIM_HZ;
    let v_face = v_face_px_per_sec * dt;

    if (is_outside_canvas) {
        let out_rate = clamp(v_face + max(grav_align, 0.0) * (0.30 * step_scale), 0.0, min(0.22 * step_scale, 0.22)) * smoothstep(0.02, 0.15, ff_p.x);
        return c_p * out_rate;
    }

    let wet_link = min(smoothstep(0.015, 0.10, ff_p.z), smoothstep(0.015, 0.10, ff_q.z));
    if (wet_link < 0.001) {
        return vec4<f32>(0.0);
    }

    let film_p = smoothstep(0.015, 0.16, ff_p.x + ff_p.y * 0.35);
    let film_q = smoothstep(0.015, 0.16, ff_q.x + ff_q.y * 0.35);
    let film_link = min(film_p, film_q);
    let h_mid = 0.5 * (h_p + h_q);

    let v_edge = EDGE_PUSH * step_scale * sim.edge_darkening_strength * (ff_q.w - ff_p.w);
    let backrun_tooth = 1.38 - 0.78 * h_mid;
    let v_backrun = BACKRUN_PUSH * step_scale * sim.backrun_strength * (ff_p.x - ff_q.x) * film_link * backrun_tooth * backrun_gate(ff_p.x, ff_q.x);
    var v_grav = 0.0;
    if (grav_mag > 0.0001) {
        let valley_mid = clamp(1.0 - h_mid, 0.0, 1.0);
        let v_grav_out = max(grav_align, 0.0) * (0.95 + 0.60 * valley_mid) * smoothstep(0.05, 0.24, ff_p.x) * step_scale;
        let v_grav_in = max(-grav_align, 0.0) * (0.95 + 0.60 * valley_mid) * smoothstep(0.05, 0.24, ff_q.x) * step_scale;
        let v_slope = (h_p - h_q) * (0.28 * grav_mag * film_link * step_scale);
        v_grav = v_slope + v_grav_out - v_grav_in;
    }
    let carry = mix(PIGMENT_CARRY, 1.0, smoothstep(0.02, 0.15, grav_mag));
    let v_base = (carry * v_face + v_edge + v_backrun + v_grav) * wet_link * contact_line_mobility(ff_p.z, ff_q.z, grav_mag);

    let valley_slope = (h_p - h_q) * (GRAN_DRIFT * sim.granulation_strength * film_link * wet_link * step_scale);
    let is_tilted = grav_mag > 0.10;
    let is_diag_tilt = abs(sim.gravity.x) > 0.15 && abs(sim.gravity.y) > 0.15;
    let base_cap_60 = select(0.185, select(0.13, 0.12, is_diag_tilt), is_tilted);
    let down_cap_60 = select(0.36, 0.27, is_diag_tilt);
    let cap_out_60 = select(base_cap_60, down_cap_60, grav_align > 0.15);
    let cap_in_60 = select(base_cap_60, down_cap_60, grav_align < -0.15);
    let cap_out = min(cap_out_60 * step_scale, cap_out_60);
    let cap_in = min(cap_in_60 * step_scale, cap_in_60);
    let v_slot = clamp(vec4<f32>(v_base) + gran_drift_rates * valley_slope, vec4<f32>(-cap_in), vec4<f32>(cap_out));

    let adv_out = max(v_slot, vec4<f32>(0.0)) * c_p;
    let adv_in = min(v_slot, vec4<f32>(0.0)) * c_q;
    let adv = adv_out + adv_in;

    // Smooth wet-on-wet inter-bloom diffusion strictly capped <= 0.135 (scaled by dt) to prevent
    // 2D Nyquist checkerboard/halftone oscillations while keeping rate-independent organic edges!
    let deep_wet = min(smoothstep(0.20, 0.52, ff_p.x), smoothstep(0.20, 0.52, ff_q.x));
    let diff_base = mix(0.105, 0.135, deep_wet) * step_scale;
    let diff_cap = min(0.135 * step_scale, 0.135);
    let d_coeff = clamp(diff_rates * (diff_base * film_link * wet_link * mix(CONTACT_LINE_BLEED, 1.0, contact_line_mobility(ff_p.z, ff_q.z, grav_mag))), vec4<f32>(0.0), vec4<f32>(diff_cap));
    let diff = d_coeff * (c_p - c_q);

    return clamp(adv + diff, -cap_in * c_q, cap_out * c_p);
}

@compute @workgroup_size(16, 16, 1)
fn pigment_transport_step(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_has_pigment, 0u);
        atomicStore(&wg_any_work, 0u);
        atomicStore(&wg_has_settled, 0u);
    }
    workgroupBarrier();

    let has_mask = (sim.drying_mode & SIM_FLAG_HAS_MASK) != 0u;
    let drying_mode = sim.drying_mode & DRYING_MODE_MASK;
    let bank = min(bank_u.bank_index, 3u);
    let p_base = bank * 4u;

    var valid_tile = false;
    var tile_idx = 0u;
    var wet_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    var half_slot = UNALLOCATED_SLOT;
    var settled_slot = UNALLOCATED_SLOT;
    var local_mask_slot = UNALLOCATED_SLOT;
    var tx = 0u;
    var ty = 0u;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        wet_slot = entry.wet_conc_slots[bank];
        full_slot = entry.fluid_full_slot;
        if (wet_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            valid_tile = true;
            half_slot = entry.fluid_half_slot;
            settled_slot = entry.settled_slots[bank];
            local_mask_slot = entry.mask_slot;
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
        }
    }

    let tile_px0 = i32(tx * TILE_SIZE);
    let tile_py0 = i32(ty * TILE_SIZE);
    let wg_lx = wid.x * 16u;
    let wg_ly = wid.y * 16u;
    let base_px = tile_px0 + i32(wg_lx) - 1;
    let base_py = tile_py0 + i32(wg_ly) - 1;
    let lx = gid.x;
    let ly = gid.y;
    let px = tile_px0 + i32(lx);
    let py = tile_py0 + i32(ly);
    let has_settled = settled_slot != UNALLOCATED_SLOT;

    let s_idx = (lid.y + 1u) * 18u + (lid.x + 1u);
    var h_sx = 0u;
    var h_sy = 0u;
    if (tid < 64u) {
        let side = tid >> 4u;
        let k = tid & 15u;
        if (side == 0u) {
            h_sx = 0u; h_sy = k + 1u;
        } else if (side == 1u) {
            h_sx = 17u; h_sy = k + 1u;
        } else if (side == 2u) {
            h_sx = k + 1u; h_sy = 0u;
        } else {
            h_sx = k + 1u; h_sy = 17u;
        }
    }
    let h_idx = h_sy * 18u + h_sx;
    let h_gx = base_px + i32(h_sx);
    let h_gy = base_py + i32(h_sy);

    var sc_idx = 0u;
    var settled_words = vec2<u32>(0u, 0u);

    if (valid_tile) {
        // Direct interior load + cooperative 64-pixel border halo (skipping 4 unused corners, zero %18/18!).
        let wc_idx = full_tile_u32_idx(wet_slot, lx, ly);
        let int_words = vec2<u32>(wet_conc_src[wc_idx], wet_conc_src[wc_idx + 1u]);
        if ((int_words.x | int_words.y) != 0u) {
            sh_c[s_idx] = max(unpack_rgba16f(int_words), vec4<f32>(0.0));
            atomicStore(&wg_any_work, 1u);
        } else {
            sh_c[s_idx] = vec4<f32>(0.0);
        }
        if (tid < 64u) {
            let words = read_conc_words_fast(h_gx, h_gy, tile_px0, tile_py0, wet_slot, bank);
            if ((words.x | words.y) != 0u) {
                sh_c[h_idx] = max(unpack_rgba16f(words), vec4<f32>(0.0));
                atomicStore(&wg_any_work, 1u);
            } else {
                sh_c[h_idx] = vec4<f32>(0.0);
            }
        }
        // Check if center pixel has settled pigment that could rewet.
        if (has_settled && px < i32(sim.canvas_w) && py < i32(sim.canvas_h)) {
            sc_idx = full_tile_u32_idx(settled_slot, lx, ly);
            settled_words = vec2<u32>(settled_conc[sc_idx], settled_conc[sc_idx + 1u]);
            if ((settled_words.x | settled_words.y) != 0u) {
                atomicStore(&wg_any_work, 1u);
            }
        }
    }
    workgroupBarrier();

    let any_work = atomicLoad(&wg_any_work) != 0u;
    let base_hx = i32((tx * TILE_SIZE + wg_lx) >> 1u) - 1;
    let base_hy = i32((ty * TILE_SIZE + wg_ly) >> 1u) - 1;

    if (valid_tile && any_work) {
        // Direct interior load + cooperative 64-pixel border halo for `sh_ff`, `sh_h`, and `sh_seal`!
        let p_int = full_tile_px_idx(full_slot, lx, ly);
        let fw_int = fluid_water_f32_src[p_int];
        let zw_word = fluid_full_src[p_int];
        var ff_int = vec4<f32>(max(fw_int.x, 0.0), max(fw_int.y, 0.0), 0.0, 0.0);
        if (zw_word != 0u) {
            let zw = unpack2x16float(zw_word);
            ff_int.z = max(zw.x, 0.0);
            ff_int.w = max(zw.y, 0.0);
        }
        sh_ff[s_idx] = ff_int;
        sh_h[s_idx] = sample_paper_height_baked(vec2<f32>(f32(px) + 0.5, f32(py) + 0.5), support_u, paper_height_tex, paper_macro_tex, paper_sampler);
        if (has_mask) {
            var sealed_int = 0u;
            if (local_mask_slot != UNALLOCATED_SLOT) {
                sealed_int = select(0u, 1u, unpack_mask_byte(mask_buf[mask_tile_word_idx(local_mask_slot, lx, ly)], lx) >= MASK_SEAL_THRESHOLD);
            }
            sh_seal[s_idx] = sealed_int;
        }
        if (tid < 64u) {
            sh_ff[h_idx] = read_full_fast(h_gx, h_gy, tile_px0, tile_py0, full_slot);
            sh_h[h_idx] = sample_paper_height_baked(vec2<f32>(f32(h_gx) + 0.5, f32(h_gy) + 0.5), support_u, paper_height_tex, paper_macro_tex, paper_sampler);
            if (has_mask) {
                sh_seal[h_idx] = select(0u, 1u, px_mask_sealed_fast(h_gx, h_gy, tile_px0, tile_py0, local_mask_slot));
            }
        }
        // Cooperatively load 10x10 half-res velocity tile (100 loads for 256 px!).
        if (tid < 100u) {
            let tile_hx0 = i32(tx * HALF_TILE_SIZE);
            let tile_hy0 = i32(ty * HALF_TILE_SIZE);
            let vx = base_hx + i32(tid % 10u);
            let vy = base_hy + i32(tid / 10u);
            sh_vel[tid] = read_half_vel_fast(vx, vy, tile_hx0, tile_hy0, half_slot);
        }
    }
    workgroupBarrier();

    if (valid_tile) {
        let dst_idx = full_tile_u32_idx(wet_slot, lx, ly);
        if (!any_work || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
            wet_conc_dst[dst_idx] = 0u;
            wet_conc_dst[dst_idx + 1u] = 0u;
        } else {
            let ff_c = sh_ff[s_idx];
            let ff_r = sh_ff[s_idx + 1u];
            let ff_l = sh_ff[s_idx - 1u];
            let ff_d = sh_ff[s_idx + 18u];
            let ff_u = sh_ff[s_idx - 18u];

            let c_c = sh_c[s_idx];
            let c_r = sh_c[s_idx + 1u];
            let c_l = sh_c[s_idx - 1u];
            let c_d = sh_c[s_idx + 18u];
            let c_u = sh_c[s_idx - 18u];

            let h_c = sh_h[s_idx];
            let h_r = sh_h[s_idx + 1u];
            let h_l = sh_h[s_idx - 1u];
            let h_d = sh_h[s_idx + 18u];
            let h_u = sh_h[s_idx - 18u];

            let vel_c = sample_vel_shared(px, py, base_hx, base_hy);
            let v_r = 0.5 * (vel_c.x + sample_vel_shared_x(px + 1, py, base_hx, base_hy));
            let v_l = -0.5 * (vel_c.x + sample_vel_shared_x(px - 1, py, base_hx, base_hy));
            let v_d = 0.5 * (vel_c.y + sample_vel_shared_y(px, py + 1, base_hx, base_hy));
            let v_u = -0.5 * (vel_c.y + sample_vel_shared_y(px, py - 1, base_hx, base_hy));
            let grav_mag = length(sim.gravity);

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
            let dt = clamp(sim.dt_sec, 0.0005, 0.05);

            var wall_r = false;
            if (lx == TILE_SIZE - 1u && tx + 1u < sim.grid_w) {
                let nb = tile_table[tile_idx + 1u];
                wall_r = (nb.fluid_full_slot == UNALLOCATED_SLOT) || (nb.wet_conc_slots[bank] == UNALLOCATED_SLOT);
            }
            var wall_l = false;
            if (lx == 0u && tx > 0u) {
                let nb = tile_table[tile_idx - 1u];
                wall_l = (nb.fluid_full_slot == UNALLOCATED_SLOT) || (nb.wet_conc_slots[bank] == UNALLOCATED_SLOT);
            }
            var wall_d = false;
            if (ly == TILE_SIZE - 1u && ty + 1u < sim.grid_h) {
                let nb = tile_table[tile_idx + sim.grid_w];
                wall_d = (nb.fluid_full_slot == UNALLOCATED_SLOT) || (nb.wet_conc_slots[bank] == UNALLOCATED_SLOT);
            }
            var wall_u = false;
            if (ly == 0u && ty > 0u) {
                let nb = tile_table[tile_idx - sim.grid_w];
                wall_u = (nb.fluid_full_slot == UNALLOCATED_SLOT) || (nb.wet_conc_slots[bank] == UNALLOCATED_SLOT);
            }

            // Masking fluid seals faces exactly like unallocated tiles (ADR-0009).
            if (has_mask) {
                let sealed_c = sh_seal[s_idx] != 0u;
                wall_r = wall_r || sealed_c || sh_seal[s_idx + 1u] != 0u;
                wall_l = wall_l || sealed_c || sh_seal[s_idx - 1u] != 0u;
                wall_d = wall_d || sealed_c || sh_seal[s_idx + 18u] != 0u;
                wall_u = wall_u || sealed_c || sh_seal[s_idx - 18u] != 0u;
            }
            let f_r = pigment_face_flux(c_c, ff_c, h_c, c_r, ff_r, h_r, v_r, sim.gravity.x, grav_mag, diff_rates, gran_drift_rates, dt, px + 1 >= i32(sim.canvas_w), wall_r);
            let f_l = pigment_face_flux(c_c, ff_c, h_c, c_l, ff_l, h_l, v_l, -sim.gravity.x, grav_mag, diff_rates, gran_drift_rates, dt, px - 1 < 0, wall_l);
            let f_d = pigment_face_flux(c_c, ff_c, h_c, c_d, ff_d, h_d, v_d, sim.gravity.y, grav_mag, diff_rates, gran_drift_rates, dt, py + 1 >= i32(sim.canvas_h), wall_d);
            let f_u = pigment_face_flux(c_c, ff_c, h_c, c_u, ff_u, h_u, v_u, -sim.gravity.y, grav_mag, diff_rates, gran_drift_rates, dt, py - 1 < 0, wall_u);

            var conc = clamp(c_c - (f_r + f_l + f_d + f_u), vec4<f32>(0.0), vec4<f32>(5.0));

            var settled = vec4<f32>(0.0);
            if (has_settled && (settled_words.x | settled_words.y) != 0u) {
                settled = max(unpack_rgba16f(settled_words), vec4<f32>(0.0));
            }
            let settled_orig = settled;

            let free_w = ff_c.x;
            let cap_w = ff_c.y;
            let evap_e = ff_c.w;

            let gran_bias = mix(vec4<f32>(1.0), vec4<f32>(granulation_settle_bias(h_c, vec2<f32>(f32(px), f32(py)))), clamp(gran_vec * sim.granulation_strength, vec4<f32>(0.0), vec4<f32>(1.0)));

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

            let settle_frac = clamp(
                gran_bias * density_vec * (settle_base * dt * thin_boost * edge_boost),
                vec4<f32>(0.0),
                vec4<f32>(0.85),
            );
            var delta_settle = conc * settle_frac;

            if (free_w < 0.002 && cap_w < 0.002) {
                delta_settle = conc;
            }

            var delta_rewet = vec4<f32>(0.0);
            if (has_settled && free_w > 0.14 && drying_mode != DRYING_INSTANT_BURST) {
                let rewet_drive = smoothstep(0.14, 0.55, free_w) * sim.rewet_rate * 0.34 * dt;
                let lift_ability = clamp(vec4<f32>(1.0) - stain_vec, vec4<f32>(0.0), vec4<f32>(1.0));
                let rewet_frac = clamp(lift_ability * rewet_drive, vec4<f32>(0.0), vec4<f32>(0.28));
                delta_rewet = settled * rewet_frac;
            }

            let net_to_settled = delta_settle - delta_rewet;
            if (has_settled) {
                if (any(net_to_settled != vec4<f32>(0.0))) {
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
                    // Preserve exact mass conservation if stochastic round-up exceeds remaining `conc`.
                    let avail_max = settled_orig + conc;
                    settled_q = select(settled_q, min(settled_target, avail_max), settled_q > avail_max);
                    let actual_net = settled_q - settled_orig;
                    settled = settled_q;
                    conc = clamp(conc - actual_net, vec4<f32>(0.0), vec4<f32>(5.0));
                } else {
                    settled = max(settled + net_to_settled, vec4<f32>(0.0));
                    conc = max(conc - net_to_settled, vec4<f32>(0.0));
                }
            } else {
                conc = max(conc - delta_settle, vec4<f32>(0.0));
            }

            let wc_packed = pack_rgba16f(conc);
            wet_conc_dst[dst_idx] = wc_packed.x;
            wet_conc_dst[dst_idx + 1u] = wc_packed.y;

            if (has_settled && any(settled != settled_orig)) {
                let sc_packed = pack_rgba16f(settled);
                settled_conc[sc_idx] = sc_packed.x;
                settled_conc[sc_idx + 1u] = sc_packed.y;
            }
            if (has_settled && (settled.x + settled.y + settled.z + settled.w > 1e-4)) {
                atomicStore(&wg_has_settled, 1u);
            }

            if (conc.x + conc.y + conc.z + conc.w > 0.0005) {
                atomicStore(&wg_has_pigment, 1u);
            }
        }
    }

    workgroupBarrier();
    if (valid_tile && lid.x == 0u && lid.y == 0u) {
        var flags = 0u;
        if (any_work && atomicLoad(&wg_has_pigment) != 0u) {
            flags |= TILE_STAT_HAS_WET_PIGMENT;
        }
        if (has_settled) {
            flags |= 1u << (TILE_STAT_CHECKED_SETTLED_SHIFT + bank);
            if (atomicLoad(&wg_has_settled) != 0u) {
                flags |= 1u << (TILE_STAT_HAS_SETTLED_SHIFT + bank);
            }
        }
        if (flags != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], flags);
        }
    }
}
