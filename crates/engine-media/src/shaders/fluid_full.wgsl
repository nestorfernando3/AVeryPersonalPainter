// Pass B: Full-resolution (64x64 per tile) true-f32 free & capillary water transport,
// Curtis et al. (1997) §4.3 capillary diffusion into dry cotton paper fibers with fiber anisotropy,
// zero-flux reflective walls on unallocated tile boundaries, rate-independent dt scaling,
// perimeter evaporation (`evap_edge`), and workgroup tile-stats reduction.

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;

@group(0) @binding(2) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(3) var<storage, read> active_tiles: array<u32>;
@group(0) @binding(4) var<storage, read> fluid_half_src: array<u32>;
@group(0) @binding(5) var<storage, read> fluid_full_src: array<u32>;
@group(0) @binding(6) var<storage, read_write> fluid_full_dst: array<u32>;
@group(0) @binding(7) var<storage, read_write> tile_stats_water: array<atomic<u32>>;
@group(0) @binding(8) var<storage, read_write> tile_stats_flags: array<atomic<u32>>;

@group(0) @binding(9) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(10) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(11) var paper_sampler: sampler;
@group(0) @binding(12) var<storage, read> fluid_water_f32_src: array<vec2<f32>>;
@group(0) @binding(13) var<storage, read_write> fluid_water_f32_dst: array<vec2<f32>>;
@group(0) @binding(14) var paper_macro_tex: texture_2d<f32>;
// Masking-fluid reserve (`R8x4` packed, ADR-0009): sealed pixels are zero-flux walls.
@group(0) @binding(15) var<storage, read> mask_buf: array<u32>;

var<workgroup> wg_max_water: atomic<u32>;
var<workgroup> wg_edge_flags: atomic<u32>;
var<workgroup> wg_any_wet: atomic<u32>;
var<workgroup> sh_ff: array<vec4<f32>, 324>;
var<workgroup> sh_h: array<f32, 324>;
var<workgroup> sh_c2: array<f32, 324>;
var<workgroup> sh_vel: array<vec2<f32>, 100>;
var<workgroup> sh_seal_rows: array<atomic<u32>, 18>;

fn is_sealed_shared(sx: u32, sy: u32) -> bool {
    return (atomicLoad(&sh_seal_rows[sy]) & (1u << sx)) != 0u;
}

// Fast local-tile-first check whether full-res pixel `(px, py)` is sealed by dried masking fluid.
fn full_px_sealed_fast(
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

// Read full-precision `(free_w, cap_w)` from `fluid_water_f32_src` + `(wet_m, evap_e)` from `fluid_full_src`.
fn read_full_cell_f32_fast(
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

// Uniform flat-board water face flux fast path (precomputed `wm_c`, `cap`, `diff_cap`, `diff_base`).
fn water_face_flux_flat(
    w_c: f32,
    m_c: f32,
    wm_c: f32,
    w_nb: f32,
    m_nb: f32,
    v_face_px_per_sec: f32,
    dt: f32,
    cap: f32,
    diff_cap: f32,
    diff_base: f32,
    out_cap: f32,
    is_outside_canvas: bool,
    is_unallocated_wall: bool,
) -> f32 {
    if (is_unallocated_wall) {
        return 0.0;
    }
    let v_face = v_face_px_per_sec * dt;
    if (is_outside_canvas) {
        return min(max(v_face, 0.0), out_cap) * w_c;
    }
    let wet_both = min(wm_c, smoothstep(0.02, 0.14, m_nb)) * contact_line_mobility(m_c, m_nb, 0.0);
    if (wet_both <= 0.0) {
        return 0.0;
    }
    let v_eff = select(v_face, 0.0, wet_both < 0.20);
    let adv = select(max(v_eff * wet_both, -cap) * w_nb, min(v_eff * wet_both, cap) * w_c, v_eff > 0.0);
    let diff_w = w_c - w_nb;
    let semi_cond = select(m_c > 0.15 && w_nb > w_c * 1.40, m_nb > 0.15 && w_c > w_nb * 1.40, diff_w > 0.0);
    let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, semi_cond);
    let diff_rate = min(diff_base * semi_wet_boost * wet_both, diff_cap);
    return clamp(adv + diff_rate * diff_w, -cap * w_nb, cap * w_c);
}

// Symmetric conservative upwind + height-leveling + cohesive surface-tension gravity water flux.
// Strictly rate-independent (all speeds scaled by `dt`) and zero-flux on unallocated tile walls.
fn water_face_flux(
    w_c: f32,
    m_c: f32,
    w_nb: f32,
    m_nb: f32,
    v_face_px_per_sec: f32,
    grav_align: f32,
    grav_mag: f32,
    h_c: f32,
    h_nb: f32,
    transverse_wet_c: f32,
    transverse_wet_nb: f32,
    sizing: f32,
    dt: f32,
    is_outside_canvas: bool,
    is_unallocated_wall: bool,
) -> f32 {
    if (is_unallocated_wall) {
        return 0.0;
    }
    let step_scale = dt * REF_SIM_HZ;
    let v_face = v_face_px_per_sec * dt;

    if (is_outside_canvas) {
        // Open outer canvas boundary: outward flow drains cleanly off the sheet, zero inflow/bounce!
        let out_v = max(v_face + max(grav_align, 0.0) * (0.35 * step_scale), 0.0);
        return min(out_v, min(0.28 * step_scale, 0.28)) * w_c;
    }

    let wet_both = min(smoothstep(0.02, 0.14, m_c), smoothstep(0.02, 0.14, m_nb)) * contact_line_mobility(m_c, m_nb, grav_mag);
    let diff_w = w_c - w_nb;
    let diff_cap = min(0.165 * step_scale, 0.165);

    // Uniform flat-board fast path (zero divergence when `sim.gravity == 0`): skips all 9 gravity/meniscus
    // smoothsteps per face while staying bit-exact with the tilted formula at `grav_mag == 0`.
    if (grav_mag <= 0.0001) {
        if (wet_both <= 0.0) {
            return 0.0;
        }
        let v_eff = select(v_face, 0.0, wet_both < 0.20);
        let cap = min(0.19 * step_scale, 0.19);
        var adv = 0.0;
        if (v_eff > 0.0) {
            adv = min(v_eff * wet_both, cap) * w_c;
        } else {
            adv = max(v_eff * wet_both, -cap) * w_nb;
        }
        var diff_rate = 0.0;
        if (diff_w > 0.0) {
            let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, m_nb > 0.15 && w_c > w_nb * 1.40);
            diff_rate = min(0.115 * step_scale * semi_wet_boost * wet_both, diff_cap);
        } else {
            let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, m_c > 0.15 && w_nb > w_c * 1.40);
            diff_rate = min(0.115 * step_scale * semi_wet_boost * wet_both, diff_cap);
        }
        return clamp(adv + diff_rate * diff_w, -cap * w_nb, cap * w_c);
    }

    let h_mid = 0.5 * (h_c + h_nb);
    let grav_pos = max(grav_align, 0.0);
    let grav_neg = max(-grav_align, 0.0);

    // Cohesive surface-tension breakout: prevents 1px vertical comb/icicle filaments by requiring
    // transverse meniscus support (`transverse_wet`) and gentle macro valley guidance.
    let valley_out = clamp(1.0 - h_mid, 0.0, 1.0);
    let valley_in = valley_out;
    let meniscus_out = smoothstep(0.28, 0.85, transverse_wet_c);
    let meniscus_in = smoothstep(0.28, 0.85, transverse_wet_nb);
    let down_pin = 0.30 + 0.24 * h_mid * sizing;
    let up_pin = 0.30 + 0.24 * h_mid * sizing;
    var lat_break_out = 0.0;
    var lat_break_in = 0.0;
    if (grav_mag > 0.2 && abs(grav_align) < 0.15) {
        lat_break_out = smoothstep(0.42 + 0.24 * h_nb, 0.66 + 0.24 * h_nb, w_c) * smoothstep(0.35, 0.90, transverse_wet_c);
        lat_break_in = smoothstep(0.42 + 0.24 * h_c, 0.66 + 0.24 * h_c, w_nb) * smoothstep(0.35, 0.90, transverse_wet_nb);
    }
    let dry_break_out = select(
        lat_break_out,
        smoothstep(down_pin, down_pin + 0.16, w_c) * meniscus_out,
        grav_pos > 0.15,
    );
    let dry_break_in = select(
        lat_break_in,
        smoothstep(up_pin, up_pin + 0.16, w_nb) * meniscus_in,
        grav_neg > 0.15,
    );

    // Smooth cohesive downhill gravity displacement + subtle paper-relief steering (scaled by dt).
    let v_grav_out = grav_pos * (0.95 + 0.60 * valley_out) * smoothstep(0.08, 0.30, w_c) * step_scale;
    let v_grav_in = grav_neg * (0.95 + 0.60 * valley_in) * smoothstep(0.08, 0.30, w_nb) * step_scale;
    let v_slope = (h_c - h_nb) * (0.28 * grav_mag * smoothstep(0.10, 0.35, max(w_c, w_nb)) * step_scale);
    let v_non_grav = select(v_face + v_slope, v_slope, wet_both < 0.20 && grav_pos < 0.15 && grav_neg < 0.15);
    let v_eff = v_non_grav + v_grav_out - v_grav_in;

    // Strictly mass-conserving AND rate-independent CFL face caps for ANY gravity direction:
    // physical max flux scales linearly with `step_scale = dt * 60` while staying <= 60 Hz CFL ceiling!
    // Diagonal tilts (two downhill faces active simultaneously) cap downhill faces at `0.27` so
    // total 4-face outflow stays <= `2 * 0.27 + 2 * 0.12 = 0.78`, eliminating 2D CFL ringing at 60 Hz!
    let is_tilted = grav_mag > 0.10;
    let is_diag_tilt = abs(sim.gravity.x) > 0.15 && abs(sim.gravity.y) > 0.15;
    let base_cap_60 = select(0.19, select(0.13, 0.12, is_diag_tilt), is_tilted);
    let down_cap_60 = select(0.36, 0.27, is_diag_tilt);
    let cap_out_60 = select(base_cap_60, down_cap_60, grav_pos > 0.15);
    let cap_in_60 = select(base_cap_60, down_cap_60, grav_neg > 0.15);
    let cap_out = min(cap_out_60 * step_scale, cap_out_60);
    let cap_in = min(cap_in_60 * step_scale, cap_in_60);
    var adv = 0.0;
    if (v_eff > 0.0) {
        let gate = max(wet_both, dry_break_out);
        adv = min(v_eff * gate, cap_out) * w_c;
    } else {
        let gate = max(wet_both, dry_break_in);
        adv = max(v_eff * gate, -cap_in) * w_nb;
    }

    // Diffusive water leveling inside wet regions (rate-independent, CFL-capped <= 0.165).
    var diff_rate = 0.0;
    if (diff_w > 0.0) {
        let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, m_nb > 0.15 && w_c > w_nb * 1.40);
        diff_rate = min(0.115 * step_scale * semi_wet_boost * wet_both, diff_cap);
    } else {
        let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, m_c > 0.15 && w_nb > w_c * 1.40);
        diff_rate = min(0.115 * step_scale * semi_wet_boost * wet_both, diff_cap);
    }
    let diff = diff_rate * diff_w;

    let flux_cap = min(0.19 * step_scale, 0.19) * max(w_c, w_nb);
    let hi_lim = select(min(cap_out * w_c, flux_cap), cap_out * w_c, is_tilted && grav_pos > 0.15);
    let lo_lim = select(min(cap_in * w_nb, flux_cap), cap_in * w_nb, is_tilted && grav_neg > 0.15);
    return clamp(adv + diff, -lo_lim, hi_lim);
}

// Symmetric mass-conserving capillary wicking flux into dry & semi-dry cotton paper fibers
// (Curtis et al. 1997 §4.3), modulated by paper grain height, gelatin sizing, and nematic fiber
// orientation `c2_mid` (`axis_sign = +1.0` for X faces, `-1.0` for Y faces).
fn cap_face_flux(
    cap_c: f32,
    cap_nb: f32,
    h_c: f32,
    h_nb: f32,
    c2_c: f32,
    c2_nb: f32,
    axis_sign: f32,
    base_abs: f32,
    cap_k_base: f32,
    cap_lim: f32,
    is_outside_canvas: bool,
    is_unallocated_wall: bool,
) -> f32 {
    if (is_outside_canvas || is_unallocated_wall) {
        return 0.0;
    }
    let peak_cap = max(cap_c, cap_nb);
    if (peak_cap <= 0.032) {
        return 0.0;
    }
    // Dry-brush / trace films stay crisp; wet washes creep organically into adjacent dry fibers.
    let drive_gate = smoothstep(0.032, 0.11, peak_cap);
    let h_mid = 0.5 * (h_c + h_nb);
    let c2_mid = 0.5 * (c2_c + c2_nb);
    let abs_mid = clamp(base_abs + (0.5 - h_mid) * 0.24, 0.12, 0.98);
    let valley_cond = clamp(1.32 - 0.72 * h_mid, 0.35, 1.35);
    let aniso_cond = clamp(1.0 + 0.32 * axis_sign * c2_mid, 0.60, 1.40);
    let k_cap = min(cap_k_base * abs_mid * valley_cond * aniso_cond * drive_gate, cap_lim);
    return k_cap * (cap_c - cap_nb);
}

@compute @workgroup_size(16, 16, 1)
fn fluid_full_step(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    let has_mask = (sim.drying_mode & SIM_FLAG_HAS_MASK) != 0u;
    let drying_mode = sim.drying_mode & DRYING_MODE_MASK;
    if (tid == 0u) {
        atomicStore(&wg_max_water, 0u);
        atomicStore(&wg_edge_flags, 0u);
        atomicStore(&wg_any_wet, 0u);
    }
    if (has_mask && tid < 18u) {
        atomicStore(&sh_seal_rows[tid], 0u);
    }
    workgroupBarrier();

    var valid_tile = false;
    var tile_idx = 0u;
    var full_slot = UNALLOCATED_SLOT;
    var half_slot = UNALLOCATED_SLOT;
    var local_mask_slot = UNALLOCATED_SLOT;
    var tx = 0u;
    var ty = 0u;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        full_slot = entry.fluid_full_slot;
        half_slot = entry.fluid_half_slot;
        if (full_slot != UNALLOCATED_SLOT) {
            valid_tile = true;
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
    let s_idx = (lid.y + 1u) * 18u + (lid.x + 1u);

    if (valid_tile) {
        let p_int = full_tile_px_idx(full_slot, lx, ly);
        let fw_int = fluid_water_f32_src[p_int];
        let zw_word = fluid_full_src[p_int];
        var c_int = vec4<f32>(0.0);
        if (fw_int.x > 0.0 || fw_int.y > 0.0 || zw_word != 0u) {
            let zw = unpack2x16float(zw_word);
            c_int = vec4<f32>(max(fw_int.x, 0.0), max(fw_int.y, 0.0), clamp(zw.x, 0.0, 1.0), clamp(zw.y, 0.0, 1.0));
        }
        sh_ff[s_idx] = c_int;
        if (c_int.x > 0.0 || c_int.y > 0.0 || c_int.z > 0.0) {
            atomicStore(&wg_any_wet, 1u);
        }
        if (has_mask && local_mask_slot != UNALLOCATED_SLOT) {
            if (unpack_mask_byte(mask_buf[mask_tile_word_idx(local_mask_slot, lx, ly)], lx) >= MASK_SEAL_THRESHOLD) {
                atomicOr(&sh_seal_rows[lid.y + 1u], 1u << (lid.x + 1u));
            }
        }
        if (tid < 68u) {
            var sx = 0u;
            var sy = 0u;
            if (tid < 64u) {
                let side = tid >> 4u;
                let k = tid & 15u;
                if (side == 0u) {
                    sx = 0u; sy = k + 1u;
                } else if (side == 1u) {
                    sx = 17u; sy = k + 1u;
                } else if (side == 2u) {
                    sx = k + 1u; sy = 0u;
                } else {
                    sx = k + 1u; sy = 17u;
                }
            } else {
                let c = tid - 64u;
                sx = select(0u, 17u, (c & 1u) != 0u);
                sy = select(0u, 17u, (c & 2u) != 0u);
            }
            let h_idx = sy * 18u + sx;
            let gx = base_px + i32(sx);
            let gy = base_py + i32(sy);
            let cell = read_full_cell_f32_fast(gx, gy, tile_px0, tile_py0, full_slot);
            sh_ff[h_idx] = cell;
            if (has_mask && full_px_sealed_fast(gx, gy, tile_px0, tile_py0, local_mask_slot)) {
                atomicOr(&sh_seal_rows[sy], 1u << sx);
            }
            if (cell.x > 0.0 || cell.y > 0.0 || cell.z > 0.0) {
                atomicStore(&wg_any_wet, 1u);
            }
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;
    let pxf = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5);
    let base_hx = i32((tx * TILE_SIZE + wg_lx) >> 1u) - 1;
    let base_hy = i32((ty * TILE_SIZE + wg_ly) >> 1u) - 1;

    var paper_h = 0.5;
    var paper_abs = 0.5;
    var paper_c2 = 0.0;
    if (valid_tile && any_wet) {
        let paper = sample_paper_support_aniso_baked(pxf, support_u, paper_height_tex, paper_aux_tex, paper_macro_tex, paper_sampler);
        paper_h = paper.x;
        paper_abs = paper.y;
        paper_c2 = paper.w;
        sh_h[s_idx] = paper_h;
        sh_c2[s_idx] = paper_c2;

        // Cooperative zero-divergence 64-pixel border halo load (2 full SIMD groups).
        if (tid < 64u) {
            let side = tid >> 4u;
            let k = tid & 15u;
            var sx = 0u;
            var sy = 0u;
            if (side == 0u) {
                sx = 0u; sy = k + 1u;
            } else if (side == 1u) {
                sx = 17u; sy = k + 1u;
            } else if (side == 2u) {
                sx = k + 1u; sy = 0u;
            } else {
                sx = k + 1u; sy = 17u;
            }
            let h_idx = sy * 18u + sx;
            let hpxf = vec2<f32>(f32(base_px + i32(sx)) + 0.5, f32(base_py + i32(sy)) + 0.5);
            let ha = sample_paper_height_aniso_baked(hpxf, support_u, paper_height_tex, paper_macro_tex, paper_sampler);
            sh_h[h_idx] = ha.x;
            sh_c2[h_idx] = ha.y;
        }

        // Cooperatively load the 10x10 half-res velocity tile (100 loads for 256 px!).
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
        let fw_dst_idx = full_tile_px_idx(full_slot, lx, ly);
        if (!any_wet || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
            fluid_water_f32_dst[fw_dst_idx] = vec2<f32>(0.0);
            fluid_full_dst[fw_dst_idx] = 0u;
        } else {
            let c = sh_ff[s_idx];
            let l = sh_ff[s_idx - 1u];
            let r = sh_ff[s_idx + 1u];
            let u = sh_ff[s_idx - 18u];
            let d = sh_ff[s_idx + 18u];

            // Zero-flux reflective walls on unallocated neighbor tiles (inside canvas bounds).
            let wall_r = (lx == TILE_SIZE - 1u) && (tx + 1u < sim.grid_w)
                && (tile_table[tile_idx + 1u].fluid_full_slot == UNALLOCATED_SLOT);
            let wall_l = (lx == 0u) && (tx > 0u)
                && (tile_table[tile_idx - 1u].fluid_full_slot == UNALLOCATED_SLOT);
            let wall_d = (ly == TILE_SIZE - 1u) && (ty + 1u < sim.grid_h)
                && (tile_table[tile_idx + sim.grid_w].fluid_full_slot == UNALLOCATED_SLOT);
            let wall_u = (ly == 0u) && (ty > 0u)
                && (tile_table[tile_idx - sim.grid_w].fluid_full_slot == UNALLOCATED_SLOT);

            // Masking-fluid walls (ADR-0009): a face is sealed when either side is under dried latex.
            var flow_wall_r = wall_r;
            var flow_wall_l = wall_l;
            var flow_wall_d = wall_d;
            var flow_wall_u = wall_u;
            if (has_mask) {
                let slx = lid.x + 1u;
                let sly = lid.y + 1u;
                let row_c = atomicLoad(&sh_seal_rows[sly]);
                let sealed_c = (row_c & (1u << slx)) != 0u;
                flow_wall_r = wall_r || sealed_c || ((row_c & (1u << (slx + 1u))) != 0u);
                flow_wall_l = wall_l || sealed_c || ((row_c & (1u << (slx - 1u))) != 0u);
                flow_wall_d = wall_d || sealed_c || is_sealed_shared(slx, sly + 1u);
                flow_wall_u = wall_u || sealed_c || is_sealed_shared(slx, sly - 1u);
            }

            let out_r = px + 1 >= i32(sim.canvas_w);
            let out_l = px - 1 < 0;
            let out_d = py + 1 >= i32(sim.canvas_h);
            let out_u = py - 1 < 0;

            let grav_mag = length(sim.gravity);
            // Diagonal neighbors & transverse meniscus averages are only needed when tilted (`grav_mag > 0`).
            var tw_vert_c = 0.0;
            var tw_vert_d = 0.0;
            var tw_vert_u = 0.0;
            var tw_horiz_c = 0.0;
            var tw_horiz_r = 0.0;
            var tw_horiz_l = 0.0;
            if (grav_mag > 0.0001) {
                let ul_z = sh_ff[s_idx - 19u].z;
                let ur_z = sh_ff[s_idx - 17u].z;
                let dl_z = sh_ff[s_idx + 17u].z;
                let dr_z = sh_ff[s_idx + 19u].z;
                tw_vert_c = 0.5 * (l.z + r.z);
                tw_vert_d = 0.5 * (dl_z + dr_z);
                tw_vert_u = 0.5 * (ul_z + ur_z);
                tw_horiz_c = 0.5 * (u.z + d.z);
                tw_horiz_r = 0.5 * (ur_z + dr_z);
                tw_horiz_l = 0.5 * (ul_z + dl_z);
            }

            let base_abs = support_u.phys_params.z;
            let sizing = support_u.phys_params.w;
            let h_r = sh_h[s_idx + 1u];
            let h_l = sh_h[s_idx - 1u];
            let h_d = sh_h[s_idx + 18u];
            let h_u = sh_h[s_idx - 18u];
            let c2_r = sh_c2[s_idx + 1u];
            let c2_l = sh_c2[s_idx - 1u];
            let c2_d = sh_c2[s_idx + 18u];
            let c2_u = sh_c2[s_idx - 18u];

            // Exact algebraic parity bilinear upsampling of face-centered half-res velocities:
            // mathematically identical to 5 calls to `sample_vel_shared`, with zero `floor`/`fract`
            // and 12 scalar TG loads instead of 40!
            let bx = (lid.x >> 1u) + 1u;
            let by = (lid.y >> 1u) + 1u;
            let ox = lid.x & 1u;
            let oy = lid.y & 1u;

            let ry0 = (by - 1u + oy) * 10u;
            let ry1 = ry0 + 10u;
            let wy = select(0.75, 0.25, oy == 1u);
            let vx_m = mix(sh_vel[ry0 + bx - 1u].x, sh_vel[ry1 + bx - 1u].x, wy);
            let vx_0 = mix(sh_vel[ry0 + bx].x, sh_vel[ry1 + bx].x, wy);
            let vx_p = mix(sh_vel[ry0 + bx + 1u].x, sh_vel[ry1 + bx + 1u].x, wy);
            let vx_3tap = 0.125 * vx_m + 0.75 * vx_0 + 0.125 * vx_p;
            let v_r = select(vx_3tap, 0.5 * (vx_0 + vx_p), ox == 1u);
            let v_l = -select(0.5 * (vx_m + vx_0), vx_3tap, ox == 1u);

            let cx0 = bx - 1u + ox;
            let cx1 = cx0 + 1u;
            let wx = select(0.75, 0.25, ox == 1u);
            let row_ym = (by - 1u) * 10u;
            let row_y0 = by * 10u;
            let row_yp = (by + 1u) * 10u;
            let vy_m = mix(sh_vel[row_ym + cx0].y, sh_vel[row_ym + cx1].y, wx);
            let vy_0 = mix(sh_vel[row_y0 + cx0].y, sh_vel[row_y0 + cx1].y, wx);
            let vy_p = mix(sh_vel[row_yp + cx0].y, sh_vel[row_yp + cx1].y, wx);
            let vy_3tap = 0.125 * vy_m + 0.75 * vy_0 + 0.125 * vy_p;
            let v_d = select(vy_3tap, 0.5 * (vy_0 + vy_p), oy == 1u);
            let v_u = -select(0.5 * (vy_m + vy_0), vy_3tap, oy == 1u);

            let dt = clamp(sim.dt_sec, 0.0005, 0.05);
            let step_scale = dt * REF_SIM_HZ;

            var flux_r = 0.0;
            var flux_l = 0.0;
            var flux_d = 0.0;
            var flux_u = 0.0;
            if (grav_mag <= 0.0001) {
                let wm_c = smoothstep(0.02, 0.14, c.z);
                let cap_f = min(0.19 * step_scale, 0.19);
                let diff_cap_f = min(0.165 * step_scale, 0.165);
                let diff_base_f = 0.115 * step_scale;
                let out_cap_f = min(0.28 * step_scale, 0.28);
                flux_r = water_face_flux_flat(c.x, c.z, wm_c, r.x, r.z, v_r, dt, cap_f, diff_cap_f, diff_base_f, out_cap_f, out_r, flow_wall_r);
                flux_l = water_face_flux_flat(c.x, c.z, wm_c, l.x, l.z, v_l, dt, cap_f, diff_cap_f, diff_base_f, out_cap_f, out_l, flow_wall_l);
                flux_d = water_face_flux_flat(c.x, c.z, wm_c, d.x, d.z, v_d, dt, cap_f, diff_cap_f, diff_base_f, out_cap_f, out_d, flow_wall_d);
                flux_u = water_face_flux_flat(c.x, c.z, wm_c, u.x, u.z, v_u, dt, cap_f, diff_cap_f, diff_base_f, out_cap_f, out_u, flow_wall_u);
            } else {
                flux_r = water_face_flux(c.x, c.z, r.x, r.z, v_r, sim.gravity.x, grav_mag, paper_h, h_r, tw_horiz_c, tw_horiz_r, sizing, dt, out_r, flow_wall_r);
                flux_l = water_face_flux(c.x, c.z, l.x, l.z, v_l, -sim.gravity.x, grav_mag, paper_h, h_l, tw_horiz_c, tw_horiz_l, sizing, dt, out_l, flow_wall_l);
                flux_d = water_face_flux(c.x, c.z, d.x, d.z, v_d, sim.gravity.y, grav_mag, paper_h, h_d, tw_vert_c, tw_vert_d, sizing, dt, out_d, flow_wall_d);
                flux_u = water_face_flux(c.x, c.z, u.x, u.z, v_u, -sim.gravity.y, grav_mag, paper_h, h_u, tw_vert_c, tw_vert_u, sizing, dt, out_u, flow_wall_u);
            }

            var free_w = max(c.x - (flux_r + flux_l + flux_d + flux_u), 0.0);

            // Capillary absorption from free surface water into cotton paper fiber pores (`cap_w`).
            let cap_capacity = (0.30 + 0.26 * paper_abs) * (1.12 - 0.28 * paper_h);
            let cap_absorb = max(cap_capacity - c.y, 0.0) * min(free_w * 0.72 * dt * (0.6 + 0.8 * paper_abs), free_w);
            free_w = max(free_w - cap_absorb, 0.0);

            // Curtis et al. (1997) §4.3 conservative capillary diffusion into dry cotton paper fibers.
            let sizing_factor = clamp(1.35 - 0.70 * sizing, 0.45, 1.15);
            let cap_lim = min(0.16 * step_scale, 0.16);
            let cap_k_base = 0.145 * step_scale * sizing_factor;
            let cf_r = cap_face_flux(c.y, r.y, paper_h, h_r, paper_c2, c2_r, 1.0, base_abs, cap_k_base, cap_lim, out_r, flow_wall_r);
            let cf_l = cap_face_flux(c.y, l.y, paper_h, h_l, paper_c2, c2_l, 1.0, base_abs, cap_k_base, cap_lim, out_l, flow_wall_l);
            let cf_d = cap_face_flux(c.y, d.y, paper_h, h_d, paper_c2, c2_d, -1.0, base_abs, cap_k_base, cap_lim, out_d, flow_wall_d);
            let cf_u = cap_face_flux(c.y, u.y, paper_h, h_u, paper_c2, c2_u, -1.0, base_abs, cap_k_base, cap_lim, out_u, flow_wall_u);
            var cap_w = max(c.y + cap_absorb - (cf_r + cf_l + cf_d + cf_u), 0.0);
            let cap_max = 0.65;
            if (cap_w > cap_max) {
                free_w += cap_w - cap_max;
                cap_w = cap_max;
            }

            // Wet mask with fiber-pinning hysteresis + Curtis §4.3 capillary dry-paper expansion.
            let advance_thresh = 0.055 + 0.030 * paper_h;
            let cap_wet_thresh = 0.058 + 0.052 * paper_h * sizing;
            let total_w = free_w + cap_w;
            var wet_m = c.z;
            if (free_w > advance_thresh) {
                wet_m = max(wet_m, smoothstep(advance_thresh * 0.75, advance_thresh + 0.06, free_w));
            }
            if (cap_w > cap_wet_thresh) {
                let cap_advance = smoothstep(cap_wet_thresh, cap_wet_thresh + 0.060, cap_w) * 0.85;
                wet_m = max(wet_m, cap_advance);
            }
            if (total_w < 0.012) {
                wet_m = 0.0;
            } else if (free_w <= advance_thresh && cap_w <= cap_wet_thresh) {
                wet_m = min(wet_m, smoothstep(0.010, advance_thresh, free_w + 0.50 * cap_w));
            }

            // Smooth PDE harmonic vapor boundary layer (`evap_edge`), rate-independent in `dt`.
            let nb_l_z = select(l.z, c.z, wall_l);
            let nb_r_z = select(r.z, c.z, wall_r);
            let nb_u_z = select(u.z, c.z, wall_u);
            let nb_d_z = select(d.z, c.z, wall_d);
            let nb_l_w = select(l.w, c.w, wall_l);
            let nb_r_w = select(r.w, c.w, wall_r);
            let nb_u_w = select(u.w, c.w, wall_u);
            let nb_d_w = select(d.w, c.w, wall_d);
            let min_nb_wet = min(min(nb_l_z, nb_r_z), min(nb_u_z, nb_d_z));
            // Evaporation peaks at the sheet's outer damp rim and at the wash's own contact line, which
            // is where the coffee-ring edge must form.
            let damp_rim = clamp((0.18 - min_nb_wet) * 6.0, 0.0, 1.0) * smoothstep(0.04, 0.25, wet_m);
            let contact_rim = clamp((0.92 - min_nb_wet) * 8.0, 0.0, 1.0) * smoothstep(0.86, 0.96, wet_m);
            let on_perimeter = max(damp_rim, CONTACT_RIM_EVAP * contact_rim);
            let evap_relax = 1.0 - exp(-14.9 * dt);
            let evap_nbr_avg = 0.25 * (nb_l_w + nb_r_w + nb_u_w + nb_d_w);
            let evap_pde = clamp(c.w + evap_relax * ((evap_nbr_avg - c.w) - 0.038 * c.w), 0.0, 1.0);
            let evap_e = max(evap_pde, on_perimeter) * smoothstep(0.01, 0.12, wet_m);

            var evap_scale = sim.drying_rate;
            if (drying_mode == DRYING_PAUSED) {
                evap_scale = 0.0;
            } else if (drying_mode == DRYING_INSTANT_BURST) {
                evap_scale = sim.drying_rate * 18.0;
            }

            let base_evap = 0.034 * evap_scale * dt;
            let edge_mult = 1.0 + 1.45 * evap_e * sim.edge_darkening_strength;
            let crest_mult = 0.84 + 0.32 * paper_h;
            let evap_loss = base_evap * edge_mult * crest_mult;

            let free_evap = min(free_w, evap_loss);
            free_w = max(free_w - free_evap, 0.0);
            let rem_evap = max(evap_loss - free_evap, 0.0) + evap_loss * 0.28 * (1.0 - smoothstep(0.02, 0.18, free_w));
            cap_w = max(cap_w - rem_evap, 0.0);

            if (drying_mode != DRYING_PAUSED && free_w < 0.002 && cap_w < 0.002) {
                free_w = 0.0;
                cap_w = 0.0;
                wet_m = 0.0;
            }
            let final_evap_e = select(0.0, evap_e, wet_m > 0.01);

            fluid_water_f32_dst[fw_dst_idx] = vec2<f32>(free_w, cap_w);
            fluid_full_dst[fw_dst_idx] = pack_rg16f(vec2<f32>(wet_m, final_evap_e));

            let w_sum = free_w + cap_w;
            if (w_sum > 0.0) {
                let w_total_u = max(1u, u32(clamp(w_sum * 16384.0, 0.0, 65535.0)));
                atomicMax(&wg_max_water, w_total_u);
            }
            if (free_w > 0.022 || cap_w > 0.022 || wet_m > 0.22) {
                var ebits = 0u;
                if (ly < 4u) { ebits |= TILE_STAT_EDGE_TOP; }
                if (lx >= TILE_SIZE - 4u) { ebits |= TILE_STAT_EDGE_RIGHT; }
                if (ly >= TILE_SIZE - 4u) { ebits |= TILE_STAT_EDGE_BOTTOM; }
                if (lx < 4u) { ebits |= TILE_STAT_EDGE_LEFT; }
                if (ebits != 0u) {
                    atomicOr(&wg_edge_flags, ebits);
                }
            }
        }
    }

    workgroupBarrier();
    if (valid_tile && any_wet && tid == 0u) {
        let m = atomicLoad(&wg_max_water);
        if (m > 0u) {
            atomicMax(&tile_stats_water[tile_idx], m);
        }
        let e = atomicLoad(&wg_edge_flags);
        if (e != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], e);
        }
    }
}
