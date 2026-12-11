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
@group(0) @binding(13) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(14) var paper_sampler: sampler;

var<workgroup> wg_has_pigment: atomic<u32>;
var<workgroup> wg_any_work: atomic<u32>;
var<workgroup> sh_ff: array<vec4<f32>, 100>;
var<workgroup> sh_c: array<vec4<f32>, 100>;
var<workgroup> sh_h: array<f32, 100>;
var<workgroup> sh_vel: array<vec2<f32>, 36>;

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
    if (lx >= 0 && lx < i32(TILE_SIZE) && ly >= 0 && ly < i32(TILE_SIZE)) {
        let idx = full_tile_u32_idx(local_full_slot, u32(lx), u32(ly));
        let w0 = fluid_full_src[idx];
        let w1 = fluid_full_src[idx + 1u];
        if ((w0 | w1) == 0u) {
            return vec4<f32>(0.0);
        }
        return unpack_rgba16f(vec2<u32>(w0, w1));
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let slot = tile_table[ty * sim.grid_w + tx].fluid_full_slot;
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, u32(px) % TILE_SIZE, u32(py) % TILE_SIZE);
    let w0 = fluid_full_src[idx];
    let w1 = fluid_full_src[idx + 1u];
    if ((w0 | w1) == 0u) {
        return vec4<f32>(0.0);
    }
    return unpack_rgba16f(vec2<u32>(w0, w1));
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
    let row0 = sy * 6u + sx;
    let v00 = sh_vel[row0];
    let v10 = sh_vel[row0 + 1u];
    let v01 = sh_vel[row0 + 6u];
    let v11 = sh_vel[row0 + 7u];
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

// Strictly symmetric, mass-conserving face flux for the active bank's 4 pigment slots:
// fluid advection + evaporative edge suction + backrun radial push + wet-in-wet diffusion
// + differential valley-settling drift (granulation)!
fn pigment_face_flux(
    c_p: vec4<f32>,
    ff_p: vec4<f32>,
    h_p: f32,
    c_q: vec4<f32>,
    ff_q: vec4<f32>,
    h_q: f32,
    v_face: f32,
    grav_align: f32,
    grav_mag: f32,
    diff_rates: vec4<f32>,
    gran_drift_rates: vec4<f32>,
    is_outside_canvas: bool,
) -> vec4<f32> {
    if (is_outside_canvas) {
        let out_rate = clamp(v_face + max(grav_align, 0.0) * 0.30, 0.0, 0.22) * smoothstep(0.02, 0.15, ff_p.x);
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

    let v_edge = 0.74 * sim.edge_darkening_strength * (ff_q.w - ff_p.w);
    let backrun_tooth = 1.38 - 0.78 * h_mid;
    let v_backrun = 1.15 * sim.backrun_strength * (ff_p.x - ff_q.x) * film_link * backrun_tooth;
    let valley_mid = clamp(1.0 - h_mid, 0.0, 1.0);
    let v_grav_out = max(grav_align, 0.0) * (0.95 + 0.60 * valley_mid) * smoothstep(0.05, 0.24, ff_p.x);
    let v_grav_in = max(-grav_align, 0.0) * (0.95 + 0.60 * valley_mid) * smoothstep(0.05, 0.24, ff_q.x);
    let v_slope = (h_p - h_q) * (0.28 * grav_mag * film_link);
    let v_base = (v_face + v_edge + v_backrun + v_slope + v_grav_out - v_grav_in) * wet_link;

    let valley_slope = (h_p - h_q) * (0.34 * sim.granulation_strength * film_link * wet_link);
    let is_tilted = grav_mag > 0.10;
    let base_cap = select(0.185, 0.13, is_tilted);
    let cap_out = select(base_cap, 0.36, grav_align > 0.15);
    let cap_in = select(base_cap, 0.36, grav_align < -0.15);
    let v_slot = clamp(vec4<f32>(v_base) + gran_drift_rates * valley_slope, vec4<f32>(-cap_in), vec4<f32>(cap_out));

    let adv_out = max(v_slot, vec4<f32>(0.0)) * c_p;
    let adv_in = min(v_slot, vec4<f32>(0.0)) * c_q;
    let adv = adv_out + adv_in;

    // Smooth wet-on-wet inter-bloom diffusion strictly capped <= 0.135 to prevent 2D Nyquist
    // checkerboard/halftone oscillations while keeping organic capillary edges!
    let deep_wet = min(smoothstep(0.20, 0.52, ff_p.x), smoothstep(0.20, 0.52, ff_q.x));
    let diff_base = mix(0.105, 0.135, deep_wet);
    let d_coeff = clamp(diff_rates * (diff_base * film_link * wet_link), vec4<f32>(0.0), vec4<f32>(0.135));
    let diff = d_coeff * (c_p - c_q);

    return clamp(adv + diff, -cap_in * c_q, cap_out * c_p);
}

@compute @workgroup_size(8, 8, 1)
fn pigment_transport_step(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    if (lid.x == 0u && lid.y == 0u) {
        atomicStore(&wg_has_pigment, 0u);
        atomicStore(&wg_any_work, 0u);
    }
    workgroupBarrier();

    let bank = min(bank_u.bank_index, 3u);
    let p_base = bank * 4u;
    let tid = lid.y * 8u + lid.x;

    var valid_tile = false;
    var tile_idx = 0u;
    var wet_slot = UNALLOCATED_SLOT;
    var full_slot = UNALLOCATED_SLOT;
    var half_slot = UNALLOCATED_SLOT;
    var settled_slot = UNALLOCATED_SLOT;
    var tx = 0u;
    var ty = 0u;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        wet_slot = tile_table[tile_idx].wet_conc_slots[bank];
        full_slot = tile_table[tile_idx].fluid_full_slot;
        if (wet_slot != UNALLOCATED_SLOT && full_slot != UNALLOCATED_SLOT) {
            valid_tile = true;
            half_slot = tile_table[tile_idx].fluid_half_slot;
            settled_slot = tile_table[tile_idx].settled_slots[bank];
            tx = tile_idx % sim.grid_w;
            ty = tile_idx / sim.grid_w;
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
    let has_settled = settled_slot != UNALLOCATED_SLOT;

    var sc_idx = 0u;
    var settled_words = vec2<u32>(0u, 0u);

    if (valid_tile) {
        // Cooperatively load 10x10 `sh_c` (skipping unused 4 corners).
        for (var idx = tid; idx < 100u; idx += 64u) {
            let sx = idx % 10u;
            let sy = idx / 10u;
            let is_corner = (sx == 0u || sx == 9u) && (sy == 0u || sy == 9u);
            if (!is_corner) {
                let words = read_conc_words_fast(base_px + i32(sx), base_py + i32(sy), tile_px0, tile_py0, wet_slot, bank);
                if ((words.x | words.y) != 0u) {
                    sh_c[idx] = max(unpack_rgba16f(words), vec4<f32>(0.0));
                    atomicStore(&wg_any_work, 1u);
                } else {
                    sh_c[idx] = vec4<f32>(0.0);
                }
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
        // Cooperatively load 10x10 `sh_ff` & `sh_h` (height-only, ZERO aux_tex!) skipping 4 corners.
        for (var idx = tid; idx < 100u; idx += 64u) {
            let sx = idx % 10u;
            let sy = idx / 10u;
            let is_corner = (sx == 0u || sx == 9u) && (sy == 0u || sy == 9u);
            if (!is_corner) {
                let gx = base_px + i32(sx);
                let gy = base_py + i32(sy);
                sh_ff[idx] = read_full_fast(gx, gy, tile_px0, tile_py0, full_slot);
                let pxc = vec2<f32>(f32(gx) + 0.5, f32(gy) + 0.5);
                sh_h[idx] = sample_paper_height(pxc, support_u, sim.paper_seed, paper_height_tex, paper_sampler);
            }
        }
        // Cooperatively load 6x6 half-res velocity tile (36 loads vs 1,280!).
        if (tid < 36u) {
            let tile_hx0 = i32(tx * HALF_TILE_SIZE);
            let tile_hy0 = i32(ty * HALF_TILE_SIZE);
            let vx = base_hx + i32(tid % 6u);
            let vy = base_hy + i32(tid / 6u);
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
            let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);
            let ff_c = sh_ff[s_idx];
            let ff_r = sh_ff[s_idx + 1u];
            let ff_l = sh_ff[s_idx - 1u];
            let ff_d = sh_ff[s_idx + 10u];
            let ff_u = sh_ff[s_idx - 10u];

            let c_c = sh_c[s_idx];
            let c_r = sh_c[s_idx + 1u];
            let c_l = sh_c[s_idx - 1u];
            let c_d = sh_c[s_idx + 10u];
            let c_u = sh_c[s_idx - 10u];

            let h_c = sh_h[s_idx];
            let h_r = sh_h[s_idx + 1u];
            let h_l = sh_h[s_idx - 1u];
            let h_d = sh_h[s_idx + 10u];
            let h_u = sh_h[s_idx - 10u];

            let vel_c = sample_vel_shared(px, py, base_hx, base_hy);
            let vel_r = sample_vel_shared(px + 1, py, base_hx, base_hy);
            let vel_l = sample_vel_shared(px - 1, py, base_hx, base_hy);
            let vel_d = sample_vel_shared(px, py + 1, base_hx, base_hy);
            let vel_u = sample_vel_shared(px, py - 1, base_hx, base_hy);

            let v_r = 0.5 * (vel_c.x + vel_r.x);
            let v_l = -0.5 * (vel_c.x + vel_l.x);
            let v_d = 0.5 * (vel_c.y + vel_d.y);
            let v_u = -0.5 * (vel_c.y + vel_u.y);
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

            let f_r = pigment_face_flux(c_c, ff_c, h_c, c_r, ff_r, h_r, v_r, sim.gravity.x, grav_mag, diff_rates, gran_drift_rates, px + 1 >= i32(sim.canvas_w));
            let f_l = pigment_face_flux(c_c, ff_c, h_c, c_l, ff_l, h_l, v_l, -sim.gravity.x, grav_mag, diff_rates, gran_drift_rates, px - 1 < 0);
            let f_d = pigment_face_flux(c_c, ff_c, h_c, c_d, ff_d, h_d, v_d, sim.gravity.y, grav_mag, diff_rates, gran_drift_rates, py + 1 >= i32(sim.canvas_h));
            let f_u = pigment_face_flux(c_c, ff_c, h_c, c_u, ff_u, h_u, v_u, -sim.gravity.y, grav_mag, diff_rates, gran_drift_rates, py - 1 < 0);

            var conc = clamp(c_c - (f_r + f_l + f_d + f_u), vec4<f32>(0.0), vec4<f32>(5.0));

            var settled = vec4<f32>(0.0);
            if (has_settled && (settled_words.x | settled_words.y) != 0u) {
                settled = max(unpack_rgba16f(settled_words), vec4<f32>(0.0));
            }
            let settled_orig = settled;

            let dt = clamp(sim.dt_sec, 0.002, 0.05);
            let free_w = ff_c.x;
            let cap_w = ff_c.y;
            let evap_e = ff_c.w;

            let valley = pow(clamp(1.0 - h_c, 0.0, 1.0), 1.40);
            let gran_bias = mix(vec4<f32>(1.0), vec4<f32>(0.14 + 2.45 * valley), clamp(gran_vec * sim.granulation_strength, vec4<f32>(0.0), vec4<f32>(1.0)));

            let flow_keep_suspended = 1.0 - 0.80 * clamp(grav_mag, 0.0, 1.0) * smoothstep(0.05, 0.22, free_w);

            let thin_factor = 1.0 - smoothstep(0.015, 0.26, free_w);
            let thin_boost = 0.65 + 7.5 * thin_factor * thin_factor;
            let edge_boost = 1.0 + 3.0 * evap_e * sim.edge_darkening_strength * flow_keep_suspended;
            var settle_base = 0.080 * flow_keep_suspended;
            if (sim.drying_mode == DRYING_INSTANT_BURST) {
                settle_base = 1.45;
            } else if (sim.drying_mode == DRYING_PAUSED) {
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

            conc = max(conc - delta_settle, vec4<f32>(0.0));
            settled = clamp(settled + delta_settle, vec4<f32>(0.0), vec4<f32>(5.0));

            if (has_settled && free_w > 0.14 && sim.drying_mode != DRYING_INSTANT_BURST) {
                let rewet_drive = smoothstep(0.14, 0.55, free_w) * sim.rewet_rate * 0.34 * dt;
                let lift_ability = clamp(vec4<f32>(1.0) - stain_vec, vec4<f32>(0.0), vec4<f32>(1.0));
                let rewet_frac = clamp(lift_ability * rewet_drive, vec4<f32>(0.0), vec4<f32>(0.28));
                let delta_rewet = settled * rewet_frac;
                settled = max(settled - delta_rewet, vec4<f32>(0.0));
                conc = clamp(conc + delta_rewet, vec4<f32>(0.0), vec4<f32>(5.0));
            }

            let wc_packed = pack_rgba16f(conc);
            wet_conc_dst[dst_idx] = wc_packed.x;
            wet_conc_dst[dst_idx + 1u] = wc_packed.y;

            if (has_settled && any(settled != settled_orig)) {
                let sc_packed = pack_rgba16f(settled);
                settled_conc[sc_idx] = sc_packed.x;
                settled_conc[sc_idx + 1u] = sc_packed.y;
            }

            if (conc.x + conc.y + conc.z + conc.w > 0.0005) {
                atomicStore(&wg_has_pigment, 1u);
            }
        }
    }

    workgroupBarrier();
    if (valid_tile && any_work && lid.x == 0u && lid.y == 0u) {
        if (atomicLoad(&wg_has_pigment) != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], TILE_STAT_HAS_WET_PIGMENT);
        }
    }
}
