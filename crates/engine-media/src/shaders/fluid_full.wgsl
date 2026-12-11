// Pass B: Full-resolution (64x64 per tile) free water, capillary absorption,
// wet-mask fiber-pinning hysteresis, backrun wave fronts, perimeter evaporation (`evap_edge`),
// agile continuous/paused/instant drying, and workgroup tile-stats reduction.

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

var<workgroup> wg_max_water: atomic<u32>;
var<workgroup> wg_edge_flags: atomic<u32>;
var<workgroup> wg_any_wet: atomic<u32>;
var<workgroup> sh_ff: array<vec4<f32>, 100>;
var<workgroup> sh_h: array<f32, 100>;
var<workgroup> sh_vel: array<vec2<f32>, 36>;

fn read_full_words_fast(
    px: i32,
    py: i32,
    tile_px0: i32,
    tile_py0: i32,
    local_full_slot: u32,
) -> vec2<u32> {
    if (px < 0 || py < 0 || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
        return vec2<u32>(0u, 0u);
    }
    let lx = px - tile_px0;
    let ly = py - tile_py0;
    if (lx >= 0 && lx < i32(TILE_SIZE) && ly >= 0 && ly < i32(TILE_SIZE)) {
        let idx = full_tile_u32_idx(local_full_slot, u32(lx), u32(ly));
        return vec2<u32>(fluid_full_src[idx], fluid_full_src[idx + 1u]);
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let slot = tile_table[ty * sim.grid_w + tx].fluid_full_slot;
    if (slot == UNALLOCATED_SLOT) {
        return vec2<u32>(0u, 0u);
    }
    let idx = full_tile_u32_idx(slot, u32(px) % TILE_SIZE, u32(py) % TILE_SIZE);
    return vec2<u32>(fluid_full_src[idx], fluid_full_src[idx + 1u]);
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

// Bilinearly upsample half-res velocity from the 6x6 workgroup shared velocity tile.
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

// Symmetric conservative upwind + height-leveling + cohesive surface-tension gravity water flux.
fn water_face_flux(
    w_c: f32,
    m_c: f32,
    w_nb: f32,
    m_nb: f32,
    v_face: f32,
    grav_align: f32,
    grav_mag: f32,
    h_c: f32,
    h_nb: f32,
    transverse_wet_c: f32,
    transverse_wet_nb: f32,
    sizing: f32,
    is_outside_canvas: bool,
) -> f32 {
    if (is_outside_canvas) {
        // Open outer canvas boundary: outward flow drains cleanly off the sheet, zero inflow/bounce!
        let out_v = max(v_face + max(grav_align, 0.0) * 0.35, 0.0);
        return min(out_v, 0.28) * w_c;
    }

    let h_mid = 0.5 * (h_c + h_nb);
    let grav_pos = max(grav_align, 0.0);
    let grav_neg = max(-grav_align, 0.0);
    let wet_both = min(smoothstep(0.02, 0.14, m_c), smoothstep(0.02, 0.14, m_nb));

    // Cohesive surface-tension breakout: prevents 1px vertical comb/icicle filaments by requiring
    // transverse meniscus support (`transverse_wet`) and gentle macro valley guidance rather than
    // extreme per-pixel micro-noise amplification.
    let valley_out = clamp(1.0 - h_mid, 0.0, 1.0);
    let valley_in = valley_out;
    let meniscus_out = smoothstep(0.28, 0.85, transverse_wet_c);
    let meniscus_in = smoothstep(0.28, 0.85, transverse_wet_nb);
    let down_pin = 0.30 + 0.24 * h_mid * sizing;
    let up_pin = 0.30 + 0.24 * h_mid * sizing;
    // Gentle lateral rounding when a heavy bead runs downhill so the tip forms a smooth organic teardrop.
    let lat_break_out = select(
        0.0,
        smoothstep(0.42 + 0.24 * h_nb, 0.66 + 0.24 * h_nb, w_c) * smoothstep(0.35, 0.90, transverse_wet_c),
        grav_mag > 0.2 && abs(grav_align) < 0.15,
    );
    let lat_break_in = select(
        0.0,
        smoothstep(0.42 + 0.24 * h_c, 0.66 + 0.24 * h_c, w_nb) * smoothstep(0.35, 0.90, transverse_wet_nb),
        grav_mag > 0.2 && abs(grav_align) < 0.15,
    );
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

    // Smooth cohesive downhill gravity velocity + subtle paper-relief steering.
    let v_grav_out = grav_pos * (0.95 + 0.60 * valley_out) * smoothstep(0.08, 0.30, w_c);
    let v_grav_in = grav_neg * (0.95 + 0.60 * valley_in) * smoothstep(0.08, 0.30, w_nb);
    let v_slope = (h_c - h_nb) * (0.28 * grav_mag * smoothstep(0.10, 0.35, max(w_c, w_nb)));
    let v_non_grav = select(v_face + v_slope, v_slope, wet_both < 0.20 && grav_pos < 0.15 && grav_neg < 0.15);
    let v_eff = v_non_grav + v_grav_out - v_grav_in;

    // Strictly mass-conserving CFL face caps for ANY gravity direction with zero Nyquist checkerboard:
    // flat board: 4 * 0.19 = 0.76 <= 1.0; tilted board: max 2 downhill (2 * 0.36) + 2 other (2 * 0.13) = 0.98 <= 1.0!
    let is_tilted = grav_mag > 0.10;
    let base_cap = select(0.19, 0.13, is_tilted);
    let cap_out = select(base_cap, 0.36, grav_pos > 0.15);
    let cap_in = select(base_cap, 0.36, grav_neg > 0.15);
    var adv = 0.0;
    if (v_eff > 0.0) {
        let gate = max(wet_both, dry_break_out);
        adv = min(v_eff * gate, cap_out) * w_c;
    } else {
        let gate = max(wet_both, dry_break_in);
        adv = max(v_eff * gate, -cap_in) * w_nb;
    }

    // Diffusive water leveling strictly inside wet regions (capped <= 0.165 to prevent 2D Nyquist
    // checkerboard / halftone instability and zero sideways bloat into dry paper!).
    let diff_w = w_c - w_nb;
    var diff_rate = 0.0;
    if (diff_w > 0.0) {
        let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, m_nb > 0.15 && w_c > w_nb * 1.40);
        diff_rate = min(0.115 * semi_wet_boost * wet_both, 0.165);
    } else {
        let semi_wet_boost = select(1.0, 1.0 + 0.45 * sim.backrun_strength, m_c > 0.15 && w_nb > w_c * 1.40);
        diff_rate = min(0.115 * semi_wet_boost * wet_both, 0.165);
    }
    let diff = diff_rate * diff_w;

    let flux_cap = 0.19 * max(w_c, w_nb);
    let hi_lim = select(min(cap_out * w_c, flux_cap), cap_out * w_c, is_tilted && grav_pos > 0.15);
    let lo_lim = select(min(cap_in * w_nb, flux_cap), cap_in * w_nb, is_tilted && grav_neg > 0.15);
    return clamp(adv + diff, -lo_lim, hi_lim);
}

@compute @workgroup_size(8, 8, 1)
fn fluid_full_step(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    if (lid.x == 0u && lid.y == 0u) {
        atomicStore(&wg_max_water, 0u);
        atomicStore(&wg_edge_flags, 0u);
        atomicStore(&wg_any_wet, 0u);
    }
    workgroupBarrier();

    let tid = lid.y * 8u + lid.x;
    var valid_tile = false;
    var tile_idx = 0u;
    var full_slot = UNALLOCATED_SLOT;
    var half_slot = UNALLOCATED_SLOT;
    var tx = 0u;
    var ty = 0u;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        full_slot = tile_table[tile_idx].fluid_full_slot;
        half_slot = tile_table[tile_idx].fluid_half_slot;
        if (full_slot != UNALLOCATED_SLOT) {
            valid_tile = true;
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

    if (valid_tile) {
        // Cooperatively load 10x10 fluid_full neighborhood into shared memory (100 loads vs 576!).
        for (var idx = tid; idx < 100u; idx += 64u) {
            let sx = idx % 10u;
            let sy = idx / 10u;
            let words = read_full_words_fast(base_px + i32(sx), base_py + i32(sy), tile_px0, tile_py0, full_slot);
            if ((words.x | words.y) != 0u) {
                sh_ff[idx] = unpack_rgba16f(words);
                atomicStore(&wg_any_wet, 1u);
            } else {
                sh_ff[idx] = vec4<f32>(0.0);
            }
        }
    }
    workgroupBarrier();

    let any_wet = atomicLoad(&wg_any_wet) != 0u;
    let lx = gid.x;
    let ly = gid.y;
    let px = tile_px0 + i32(lx);
    let py = tile_py0 + i32(ly);
    let pxf = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5);
    let base_hx = i32((tx * TILE_SIZE + wg_lx) >> 1u) - 1;
    let base_hy = i32((ty * TILE_SIZE + wg_ly) >> 1u) - 1;
    let s_idx = (lid.y + 1u) * 10u + (lid.x + 1u);

    var paper_h = 0.5;
    var paper_abs = 0.5;
    if (valid_tile && any_wet) {
        // Center thread computes full paper support (height + absorbency) and publishes height to `sh_h`.
        let paper = sample_paper_support(pxf, support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
        paper_h = paper.x;
        paper_abs = paper.y;
        sh_h[s_idx] = paper_h;

        // Only the 32 border halo slots sample height-only (skipping aux_tex completely!).
        if (lid.x == 0u) {
            sh_h[s_idx - 1u] = sample_paper_height(pxf - vec2<f32>(1.0, 0.0), support_u, sim.paper_seed, paper_height_tex, paper_sampler);
        }
        if (lid.x == 7u) {
            sh_h[s_idx + 1u] = sample_paper_height(pxf + vec2<f32>(1.0, 0.0), support_u, sim.paper_seed, paper_height_tex, paper_sampler);
        }
        if (lid.y == 0u) {
            sh_h[s_idx - 10u] = sample_paper_height(pxf - vec2<f32>(0.0, 1.0), support_u, sim.paper_seed, paper_height_tex, paper_sampler);
        }
        if (lid.y == 7u) {
            sh_h[s_idx + 10u] = sample_paper_height(pxf + vec2<f32>(0.0, 1.0), support_u, sim.paper_seed, paper_height_tex, paper_sampler);
        }

        // Cooperatively load the 6x6 half-res velocity tile (36 loads vs 1,280!).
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
        let dst_idx = full_tile_u32_idx(full_slot, lx, ly);
        if (!any_wet || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
            fluid_full_dst[dst_idx] = 0u;
            fluid_full_dst[dst_idx + 1u] = 0u;
        } else {
            let c = sh_ff[s_idx];
            let l = sh_ff[s_idx - 1u];
            let r = sh_ff[s_idx + 1u];
            let u = sh_ff[s_idx - 10u];
            let d = sh_ff[s_idx + 10u];
            let ul = sh_ff[s_idx - 11u];
            let ur = sh_ff[s_idx - 9u];
            let dl = sh_ff[s_idx + 9u];
            let dr = sh_ff[s_idx + 11u];

            // Transverse neighbor wetness for surface-tension meniscus cohesion (strictly symmetric per face!).
            let tw_vert_c = 0.5 * (l.z + r.z);
            let tw_vert_d = 0.5 * (dl.z + dr.z);
            let tw_vert_u = 0.5 * (ul.z + ur.z);
            let tw_horiz_c = 0.5 * (u.z + d.z);
            let tw_horiz_r = 0.5 * (ur.z + dr.z);
            let tw_horiz_l = 0.5 * (ul.z + dl.z);

            let sizing = support_u.phys_params.w;
            let h_r = sh_h[s_idx + 1u];
            let h_l = sh_h[s_idx - 1u];
            let h_d = sh_h[s_idx + 10u];
            let h_u = sh_h[s_idx - 10u];

            let vel_c = sample_vel_shared(px, py, base_hx, base_hy);
            let vel_l = sample_vel_shared(px - 1, py, base_hx, base_hy);
            let vel_r = sample_vel_shared(px + 1, py, base_hx, base_hy);
            let vel_u = sample_vel_shared(px, py - 1, base_hx, base_hy);
            let vel_d = sample_vel_shared(px, py + 1, base_hx, base_hy);

            let v_r = 0.5 * (vel_c.x + vel_r.x);
            let v_l = -0.5 * (vel_c.x + vel_l.x);
            let v_d = 0.5 * (vel_c.y + vel_d.y);
            let v_u = -0.5 * (vel_c.y + vel_u.y);
            let grav_mag = length(sim.gravity);

            let flux_r = water_face_flux(c.x, c.z, r.x, r.z, v_r, sim.gravity.x, grav_mag, paper_h, h_r, tw_horiz_c, tw_horiz_r, sizing, px + 1 >= i32(sim.canvas_w));
            let flux_l = water_face_flux(c.x, c.z, l.x, l.z, v_l, -sim.gravity.x, grav_mag, paper_h, h_l, tw_horiz_c, tw_horiz_l, sizing, px - 1 < 0);
            let flux_d = water_face_flux(c.x, c.z, d.x, d.z, v_d, sim.gravity.y, grav_mag, paper_h, h_d, tw_vert_c, tw_vert_d, sizing, py + 1 >= i32(sim.canvas_h));
            let flux_u = water_face_flux(c.x, c.z, u.x, u.z, v_u, -sim.gravity.y, grav_mag, paper_h, h_u, tw_vert_c, tw_vert_u, sizing, py - 1 < 0);

            var free_w = max(c.x - (flux_r + flux_l + flux_d + flux_u), 0.0);

            // Capillary absorption & gentle cotton fiber wicking (`cap_w`).
            let dt = clamp(sim.dt_sec, 0.002, 0.05);
            let cap_capacity = (0.28 + 0.24 * paper_abs) * (1.10 - 0.25 * paper_h);
            let cap_absorb = max(cap_capacity - c.y, 0.0) * min(free_w * 0.65 * dt * (0.6 + 0.8 * paper_abs), free_w);
            free_w = max(free_w - cap_absorb, 0.0);

            // Subtle capillary diffusion through cotton paper fibers (strictly bounded near wet pool
            // so dry gelatin-sized paper never bloats isotropically!).
            let cap_lap = 0.25 * (l.y + r.y + u.y + d.y) - c.y;
            let cap_wick_gate = smoothstep(0.01, 0.20, max(c.z, max(max(l.z, r.z), max(u.z, d.z))));
            let cap_diff = cap_lap * (0.016 * paper_abs * cap_wick_gate);
            var cap_w = clamp(c.y + cap_absorb + cap_diff, 0.0, 0.55);

            // Wet mask with fiber-pinning hysteresis: advancing meniscus is strictly driven by
            // surface `free_w` (never bypassed by capillary wicking!), while receding uses total moisture.
            let advance_thresh = 0.055 + 0.030 * paper_h;
            let total_w = free_w + cap_w;
            var wet_m = c.z;
            if (free_w > advance_thresh) {
                wet_m = max(wet_m, smoothstep(advance_thresh * 0.75, advance_thresh + 0.06, free_w));
            } else if (total_w < 0.012) {
                wet_m = 0.0;
            } else {
                wet_m = min(wet_m, smoothstep(0.010, advance_thresh, free_w + 0.35 * cap_w));
            }

            // Smooth PDE harmonic vapor boundary layer (`evap_edge`):
            // Exact 1.0 along dry-air perimeter, diffusing isotropically ~14 px inward with ZERO radial streaks!
            let min_nb_wet = min(min(l.z, r.z), min(u.z, d.z));
            let on_perimeter = clamp((0.18 - min_nb_wet) * 6.0, 0.0, 1.0) * smoothstep(0.04, 0.25, wet_m);
            let evap_diffused = 0.25 * (l.w + r.w + u.w + d.w) * 0.962;
            let evap_target = clamp(max(on_perimeter, evap_diffused), 0.0, 1.0) * smoothstep(0.01, 0.12, wet_m);
            let evap_e = mix(c.w, evap_target, 0.22);

            // Agile continuous evaporation (~14–22 s for a medium wash at 60 Hz, paused in Paused mode,
            // ~18x accelerated physical burst in InstantBurst mode!).
            var evap_scale = sim.drying_rate;
            if (sim.drying_mode == DRYING_PAUSED) {
                evap_scale = 0.0;
            } else if (sim.drying_mode == DRYING_INSTANT_BURST) {
                evap_scale = sim.drying_rate * 18.0;
            }

            let base_evap = 0.034 * evap_scale * dt;
            let edge_mult = 1.0 + 1.45 * evap_e * sim.edge_darkening_strength;
            let crest_mult = 0.84 + 0.32 * paper_h;
            let evap_loss = base_evap * edge_mult * crest_mult;

            // Evaporate free water first; capillary water evaporates as the free film thins out.
            let free_evap = min(free_w, evap_loss);
            free_w = max(free_w - free_evap, 0.0);
            let rem_evap = max(evap_loss - free_evap, 0.0) + evap_loss * 0.28 * (1.0 - smoothstep(0.02, 0.18, free_w));
            cap_w = max(cap_w - rem_evap, 0.0);

            // Clean dry cutoff so tiles retire cleanly to zero active overhead.
            if (free_w < 0.002 && cap_w < 0.002) {
                free_w = 0.0;
                cap_w = 0.0;
                wet_m = 0.0;
            }
            let final_evap_e = select(0.0, evap_e, wet_m > 0.01);

            let packed = pack_rgba16f(vec4<f32>(free_w, cap_w, wet_m, final_evap_e));
            fluid_full_dst[dst_idx] = packed.x;
            fluid_full_dst[dst_idx + 1u] = packed.y;

            // Reduce tile water max and boundary-wet frontier bits for sparse halo expansion & dry retirement.
            let w_total_u16 = u32(clamp((free_w + cap_w) * 16384.0, 0.0, 65535.0));
            if (w_total_u16 > 0u) {
                atomicMax(&wg_max_water, w_total_u16);
            }
            if (free_w > 0.022 || wet_m > 0.22) {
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
    if (valid_tile && any_wet && lid.x == 0u && lid.y == 0u) {
        let m = atomicLoad(&wg_max_water);
        if (m > 0u) {
            atomicMax(&tile_stats_water[tile_idx], m);
        }
        let f = atomicLoad(&wg_edge_flags);
        if (f != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], f);
        }
    }
}
