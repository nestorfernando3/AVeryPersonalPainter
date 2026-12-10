// Pass C: Full-resolution (64x64 per tile) conservative face-flux pigment advection,
// wet-in-wet diffusion, edge-darkening convective piling, differential valley granulation,
// sedimentation into `settled_conc`, and selective progressive rewetting.

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;
@group(0) @binding(2) var<uniform> pigments: PigmentTable;

@group(0) @binding(3) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(4) var<storage, read> active_tiles: array<u32>;
@group(0) @binding(5) var<storage, read> fluid_half_src: array<u32>;
@group(0) @binding(6) var<storage, read> fluid_full_src: array<u32>;
@group(0) @binding(7) var<storage, read> wet_conc_src: array<u32>;
@group(0) @binding(8) var<storage, read_write> wet_conc_dst: array<u32>;
@group(0) @binding(9) var<storage, read_write> settled_conc: array<u32>;
@group(0) @binding(10) var<storage, read_write> tile_stats_flags: array<atomic<u32>>;

@group(0) @binding(11) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(12) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(13) var paper_sampler: sampler;

var<workgroup> wg_has_pigment: atomic<u32>;

fn read_full(px: i32, py: i32) -> vec4<f32> {
    if (px < 0 || py < 0 || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
        return vec4<f32>(0.0);
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let entry = tile_table[ty * sim.grid_w + tx];
    if (entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let lx = u32(px) % TILE_SIZE;
    let ly = u32(py) % TILE_SIZE;
    let idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
    return unpack_rgba16f(vec2<u32>(fluid_full_src[idx], fluid_full_src[idx + 1u]));
}

fn read_conc(px: i32, py: i32) -> vec4<f32> {
    if (px < 0 || py < 0 || px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
        return vec4<f32>(0.0);
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let entry = tile_table[ty * sim.grid_w + tx];
    if (entry.wet_conc_slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let lx = u32(px) % TILE_SIZE;
    let ly = u32(py) % TILE_SIZE;
    let idx = full_tile_u32_idx(entry.wet_conc_slot, lx, ly);
    return max(unpack_rgba16f(vec2<u32>(wet_conc_src[idx], wet_conc_src[idx + 1u])), vec4<f32>(0.0));
}

fn read_half_vel(gx: i32, gy: i32) -> vec2<f32> {
    let half_w = i32(sim.grid_w * HALF_TILE_SIZE);
    let half_h = i32(sim.grid_h * HALF_TILE_SIZE);
    if (gx < 0 || gy < 0 || gx >= half_w || gy >= half_h) {
        return vec2<f32>(0.0);
    }
    let tx = u32(gx) / HALF_TILE_SIZE;
    let ty = u32(gy) / HALF_TILE_SIZE;
    let entry = tile_table[ty * sim.grid_w + tx];
    if (entry.fluid_half_slot == UNALLOCATED_SLOT) {
        return vec2<f32>(0.0);
    }
    let hx = u32(gx) % HALF_TILE_SIZE;
    let hy = u32(gy) % HALF_TILE_SIZE;
    let idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);
    return unpack_rgba16f(vec2<u32>(fluid_half_src[idx], fluid_half_src[idx + 1u])).xy;
}

fn sample_vel(px: i32, py: i32) -> vec2<f32> {
    let hp = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5) * 0.5 - vec2<f32>(0.5);
    let i0 = vec2<i32>(floor(hp));
    let f = fract(hp);
    let v00 = read_half_vel(i0.x, i0.y);
    let v10 = read_half_vel(i0.x + 1, i0.y);
    let v01 = read_half_vel(i0.x, i0.y + 1);
    let v11 = read_half_vel(i0.x + 1, i0.y + 1);
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

// Strictly symmetric, mass-conserving face flux for all 4 pigment slots simultaneously:
// includes fluid advection + evaporative edge suction + backrun radial push + wet-in-wet diffusion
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
    diff_rates: vec4<f32>,
    gran_drift_rates: vec4<f32>,
    is_outside_canvas: bool,
) -> vec4<f32> {
    if (is_outside_canvas) {
        // Open outer boundary: pigment drains cleanly off the canvas edge with outward water flow.
        let out_rate = clamp(v_face + max(grav_align, 0.0) * 0.30, 0.0, 0.22) * smoothstep(0.02, 0.15, ff_p.x);
        return c_p * out_rate;
    }

    // Wet-to-dry face gating: pigment NEVER crosses into dry paper — instead it accumulates crisply
    // against the pinned perimeter, forming unmistakable watercolor edge darkening!
    let wet_link = min(smoothstep(0.015, 0.10, ff_p.z), smoothstep(0.015, 0.10, ff_q.z));
    if (wet_link < 0.001) {
        return vec4<f32>(0.0);
    }

    let film_p = smoothstep(0.015, 0.16, ff_p.x + ff_p.y * 0.35);
    let film_q = smoothstep(0.015, 0.16, ff_q.x + ff_q.y * 0.35);
    let film_link = min(film_p, film_q);
    let h_mid = 0.5 * (h_p + h_q);

    // Shared antisymmetric convective speed across face (p -> q):
    // 1. Half-res fluid velocity (carries gravity drips, brush momentum, pressure projection)
    // 2. Smooth harmonic capillary edge suction toward `evap_edge` (borde de secado, zero streaks!)
    // 3. Backrun pressure wave when fresh high free_w surges into a lower free_w semi-wet wash (coliflores!)
    // 4. Donor-gated downhill gravity bead transport so pigment rides ALL THE WAY down with running water!
    let v_edge = 0.74 * sim.edge_darkening_strength * (ff_q.w - ff_p.w);
    let backrun_tooth = 1.38 - 0.78 * h_mid;
    let v_backrun = 1.15 * sim.backrun_strength * (ff_p.x - ff_q.x) * film_link * backrun_tooth;
    let valley_out = pow(clamp(1.0 - h_q, 0.0, 1.0), 1.40);
    let valley_in = pow(clamp(1.0 - h_p, 0.0, 1.0), 1.40);
    let v_grav_out = max(grav_align, 0.0) * (0.45 + 2.55 * valley_out) * smoothstep(0.05, 0.24, ff_p.x);
    let v_grav_in = max(-grav_align, 0.0) * (0.45 + 2.55 * valley_in) * smoothstep(0.05, 0.24, ff_q.x);
    let v_slope = (h_p - h_q) * (0.50 * length(sim.gravity) * film_link);
    let v_base = (v_face + v_edge + v_backrun + v_slope + v_grav_out - v_grav_in) * wet_link;

    // 5. Differential granulation valley drift (heavy granulating pigments migrate off crests into valleys!)
    let valley_slope = (h_p - h_q) * (0.34 * sim.granulation_strength * film_link * wet_link);
    // Strictly mass-conserving CFL face caps for ANY gravity direction:
    // flat board: 4 * 0.22 = 0.88 <= 1.0; tilted board: max 2 downhill (2 * 0.36) + 2 other (2 * 0.13) = 0.98 <= 1.0!
    let is_tilted = length(sim.gravity) > 0.10;
    let base_cap = select(0.22, 0.13, is_tilted);
    let cap_out = select(base_cap, 0.36, grav_align > 0.15);
    let cap_in = select(base_cap, 0.36, grav_align < -0.15);
    let v_slot = clamp(vec4<f32>(v_base) + gran_drift_rates * valley_slope, vec4<f32>(-cap_in), vec4<f32>(cap_out));

    // Upwind advective flux per slot.
    let adv_out = max(v_slot, vec4<f32>(0.0)) * c_p;
    let adv_in = min(v_slot, vec4<f32>(0.0)) * c_q;
    let adv = adv_out + adv_in;

    // Wet-in-wet lateral diffusion scaled by each pigment's `diffusion_rate`.
    let d_coeff = clamp(diff_rates * (0.14 * film_link * wet_link), vec4<f32>(0.0), vec4<f32>(0.145));
    let diff = d_coeff * (c_p - c_q);

    return clamp(adv + diff, -cap_in * c_q, cap_out * c_p);
}

@compute @workgroup_size(8, 8, 1)
fn pigment_transport_step(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
) {
    if (lid.x == 0u && lid.y == 0u) {
        atomicStore(&wg_has_pigment, 0u);
    }
    workgroupBarrier();

    var valid_tile = false;
    var tile_idx = 0u;
    if (gid.z < sim.active_count) {
        tile_idx = active_tiles[gid.z];
        let entry = tile_table[tile_idx];
        if (entry.wet_conc_slot != UNALLOCATED_SLOT && entry.fluid_full_slot != UNALLOCATED_SLOT) {
            valid_tile = true;
            let tx = tile_idx % sim.grid_w;
            let ty = tile_idx / sim.grid_w;
            let lx = gid.x;
            let ly = gid.y;
            let px = i32(tx * TILE_SIZE + lx);
            let py = i32(ty * TILE_SIZE + ly);
            let dst_idx = full_tile_u32_idx(entry.wet_conc_slot, lx, ly);

            if (px >= i32(sim.canvas_w) || py >= i32(sim.canvas_h)) {
                let z = pack_rgba16f(vec4<f32>(0.0));
                wet_conc_dst[dst_idx] = z.x;
                wet_conc_dst[dst_idx + 1u] = z.y;
            } else {
                let ff_c = read_full(px, py);
                let ff_r = read_full(px + 1, py);
                let ff_l = read_full(px - 1, py);
                let ff_d = read_full(px, py + 1);
                let ff_u = read_full(px, py - 1);

                let c_c = read_conc(px, py);
                let c_r = read_conc(px + 1, py);
                let c_l = read_conc(px - 1, py);
                let c_d = read_conc(px, py + 1);
                let c_u = read_conc(px, py - 1);

                let pxf = vec2<f32>(f32(px) + 0.5, f32(py) + 0.5);
                let h_c = sample_paper_support(pxf, support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
                let h_r = sample_paper_support(pxf + vec2<f32>(1.0, 0.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
                let h_l = sample_paper_support(pxf - vec2<f32>(1.0, 0.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
                let h_d = sample_paper_support(pxf + vec2<f32>(0.0, 1.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
                let h_u = sample_paper_support(pxf - vec2<f32>(0.0, 1.0), support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;

                let vel_c = sample_vel(px, py);
                let vel_r = sample_vel(px + 1, py);
                let vel_l = sample_vel(px - 1, py);
                let vel_d = sample_vel(px, py + 1);
                let vel_u = sample_vel(px, py - 1);

                let v_r = 0.5 * (vel_c.x + vel_r.x);
                let v_l = -0.5 * (vel_c.x + vel_l.x);
                let v_d = 0.5 * (vel_c.y + vel_d.y);
                let v_u = -0.5 * (vel_c.y + vel_u.y);

                let diff_rates = vec4<f32>(
                    pigments.slots[0].phys_b.x,
                    pigments.slots[1].phys_b.x,
                    pigments.slots[2].phys_b.x,
                    pigments.slots[3].phys_b.x,
                );
                let gran_vec = vec4<f32>(
                    pigments.slots[0].phys_a.x,
                    pigments.slots[1].phys_a.x,
                    pigments.slots[2].phys_a.x,
                    pigments.slots[3].phys_a.x,
                );
                let stain_vec = vec4<f32>(
                    pigments.slots[0].phys_a.y,
                    pigments.slots[1].phys_a.y,
                    pigments.slots[2].phys_a.y,
                    pigments.slots[3].phys_a.y,
                );
                let density_vec = vec4<f32>(
                    pigments.slots[0].phys_a.w,
                    pigments.slots[1].phys_a.w,
                    pigments.slots[2].phys_a.w,
                    pigments.slots[3].phys_a.w,
                );
                let gran_drift_rates = gran_vec * density_vec;

                let f_r = pigment_face_flux(c_c, ff_c, h_c, c_r, ff_r, h_r, v_r, sim.gravity.x, diff_rates, gran_drift_rates, px + 1 >= i32(sim.canvas_w));
                let f_l = pigment_face_flux(c_c, ff_c, h_c, c_l, ff_l, h_l, v_l, -sim.gravity.x, diff_rates, gran_drift_rates, px - 1 < 0);
                let f_d = pigment_face_flux(c_c, ff_c, h_c, c_d, ff_d, h_d, v_d, sim.gravity.y, diff_rates, gran_drift_rates, py + 1 >= i32(sim.canvas_h));
                let f_u = pigment_face_flux(c_c, ff_c, h_c, c_u, ff_u, h_u, v_u, -sim.gravity.y, diff_rates, gran_drift_rates, py - 1 < 0);

                var conc = clamp(c_c - (f_r + f_l + f_d + f_u), vec4<f32>(0.0), vec4<f32>(5.0));

                // Read liftable settled pigment bank 0.
                let has_settled = entry.settled_slot != UNALLOCATED_SLOT;
                var sc_idx = 0u;
                var settled = vec4<f32>(0.0);
                if (has_settled) {
                    sc_idx = full_tile_u32_idx(entry.settled_slot, lx, ly);
                    settled = max(unpack_rgba16f(vec2<u32>(settled_conc[sc_idx], settled_conc[sc_idx + 1u])), vec4<f32>(0.0));
                }

                let dt = clamp(sim.dt_sec, 0.002, 0.05);
                let free_w = ff_c.x;
                let cap_w = ff_c.y;
                let evap_e = ff_c.w;

                // Differential granulation & sedimentation into cotton paper valleys (`wet_conc -> settled_conc`).
                // Keep pigment mobile while glistening wet (`free_w > 0.22`) so edge darkening & blooms
                // sweep freely, then lock sharply into valleys & rims as the film thins!
                let valley = pow(clamp(1.0 - h_c, 0.0, 1.0), 1.40);
                let gran_bias = mix(vec4<f32>(1.0), vec4<f32>(0.14 + 2.45 * valley), clamp(gran_vec * sim.granulation_strength, vec4<f32>(0.0), vec4<f32>(1.0)));

                // Flowing gravity bead suppresses premature settling while the bead is actively sliding downhill!
                let grav_mag = length(sim.gravity);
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

                // Progressive selective rewetting (`settled_conc -> wet_conc`).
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

                if (has_settled) {
                    let sc_packed = pack_rgba16f(settled);
                    settled_conc[sc_idx] = sc_packed.x;
                    settled_conc[sc_idx + 1u] = sc_packed.y;
                }

                if (conc.x + conc.y + conc.z + conc.w > 0.0005) {
                    atomicStore(&wg_has_pigment, 1u);
                }
            }
        }
    }

    workgroupBarrier();
    if (valid_tile && lid.x == 0u && lid.y == 0u) {
        if (atomicLoad(&wg_has_pigment) != 0u) {
            atomicOr(&tile_stats_flags[tile_idx], TILE_STAT_HAS_WET_PIGMENT);
        }
    }
}
