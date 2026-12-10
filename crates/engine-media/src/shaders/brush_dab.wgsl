// Live GPU Brush Reservoir + bidirectional watercolor dab deposition + pre-wet support.

struct DabDispatchUniform {
    pos: vec2<f32>,
    vel: vec2<f32>,
    radius_major: f32,
    radius_minor: f32,
    angle_rad: f32,
    pressure: f32,
    water_amount: f32,
    pigment_load: f32,
    pigment_slot: u32,
    tool_kind: u32,
    flags: u32,
    tilt_factor: f32,
    bristle_seed: f32,
    _pad: f32,

    tile_offset: u32,
    tile_count: u32,
    wet_amount_override: f32,
    _pad2: u32,
};

struct BrushReservoirGpu {
    water: f32,
    initial_water: f32,
    initial_pigment: f32,
    stroke_dist_mm: f32,

    pigment: vec4<f32>,

    pickup_p0: atomic<u32>,
    pickup_p1: atomic<u32>,
    pickup_p2: atomic<u32>,
    pickup_p3: atomic<u32>,

    pickup_water: atomic<u32>,
    touched_pixels: atomic<u32>,
    last_pos_x: f32,
    last_pos_y: f32,
};

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;
@group(0) @binding(2) var<uniform> dab_u: DabDispatchUniform;
@group(0) @binding(3) var<uniform> pigments: PigmentTable;

@group(0) @binding(4) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(5) var<storage, read> dab_tiles: array<u32>;
@group(0) @binding(6) var<storage, read_write> reservoir: BrushReservoirGpu;
@group(0) @binding(7) var<storage, read_write> fluid_full: array<u32>;
@group(0) @binding(8) var<storage, read_write> wet_conc: array<u32>;
@group(0) @binding(9) var<storage, read_write> settled_conc: array<u32>;
@group(0) @binding(10) var<storage, read_write> fluid_half: array<u32>;

@group(0) @binding(11) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(12) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(13) var paper_sampler: sampler;

@compute @workgroup_size(1, 1, 1)
fn reservoir_prepare_dab() {
    let is_start = (dab_u.flags & DAB_FLAG_STROKE_START) != 0u;
    let is_lifting = (dab_u.flags & DAB_FLAG_LIFTING) != 0u || dab_u.tool_kind == TOOL_ABSORBENT_SPONGE;

    if (is_start) {
        reservoir.stroke_dist_mm = 0.0;
        reservoir.last_pos_x = dab_u.pos.x;
        reservoir.last_pos_y = dab_u.pos.y;
        if (is_lifting) {
            reservoir.water = 0.0;
            reservoir.initial_water = 0.01;
            reservoir.initial_pigment = 0.01;
            reservoir.pigment = vec4<f32>(0.0);
        } else if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
            let w = clamp(max(dab_u.water_amount, 0.45), 0.05, 1.0);
            reservoir.water = w;
            reservoir.initial_water = w;
            reservoir.initial_pigment = 0.01;
            reservoir.pigment = vec4<f32>(0.0);
        } else {
            let w = clamp(dab_u.water_amount, 0.02, 1.0);
            let load = clamp(dab_u.pigment_load, 0.0, 1.0);
            reservoir.water = w;
            reservoir.initial_water = max(w, 0.01);
            reservoir.initial_pigment = max(load, 0.01);
            var p = vec4<f32>(0.0);
            let slot = min(dab_u.pigment_slot, 3u);
            if (slot == 0u) { p.x = load; }
            else if (slot == 1u) { p.y = load; }
            else if (slot == 2u) { p.z = load; }
            else { p.w = load; }
            reservoir.pigment = p;
        }
    }

    atomicStore(&reservoir.pickup_p0, 0u);
    atomicStore(&reservoir.pickup_p1, 0u);
    atomicStore(&reservoir.pickup_p2, 0u);
    atomicStore(&reservoir.pickup_p3, 0u);
    atomicStore(&reservoir.pickup_water, 0u);
    atomicStore(&reservoir.touched_pixels, 0u);
}

@compute @workgroup_size(8, 8, 1)
fn apply_dab_tiles(@builtin(global_invocation_id) gid: vec3<u32>) {
    let list_idx = gid.z;
    if (list_idx >= dab_u.tile_count) {
        return;
    }
    let tile_idx = dab_tiles[dab_u.tile_offset + list_idx];
    let tx = tile_idx % sim.grid_w;
    let ty = tile_idx / sim.grid_w;
    let lx = gid.x;
    let ly = gid.y;
    let px_u = tx * TILE_SIZE + lx;
    let py_u = ty * TILE_SIZE + ly;
    if (px_u >= sim.canvas_w || py_u >= sim.canvas_h) {
        return;
    }

    let entry = tile_table[tile_idx];
    if (entry.fluid_full_slot == UNALLOCATED_SLOT || entry.wet_conc_slot == UNALLOCATED_SLOT) {
        return;
    }

    let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
    let delta = px - dab_u.pos;
    let r_maj = max(dab_u.radius_major, 2.0);
    let r_min = max(dab_u.radius_minor, 2.0);

    // Orient brush axis along stroke velocity when moving, falling back to stylus azimuth.
    let speed = length(dab_u.vel);
    var axis_angle = dab_u.angle_rad;
    if (speed > 20.0) {
        let vel_angle = atan2(dab_u.vel.y, dab_u.vel.x);
        axis_angle = mix(dab_u.angle_rad, vel_angle, clamp((speed - 20.0) / 140.0, 0.0, 0.85));
    }
    let ca = cos(axis_angle);
    let sa = sin(axis_angle);
    let local_x = (delta.x * ca + delta.y * sa) / r_maj;
    let local_y = (-delta.x * sa + delta.y * ca) / r_min;
    let dist = length(vec2<f32>(local_x, local_y));
    if (dist > 1.22) {
        return;
    }

    // Organic natural-hair bristle profile aligned along the stroke direction.
    let seed_phase = fract(dab_u.bristle_seed * 7.31) * 6.2831853;
    let bristle_coord = local_y * (6.0 + 4.5 * dab_u.tilt_factor) + dab_u.bristle_seed * 0.43;
    let bristle_noise = value_noise_2d(
        vec2<f32>(local_x * 2.2 + dab_u.bristle_seed * 1.9, bristle_coord),
        sim.paper_seed ^ 0x33A7u,
    );
    let bristle_wave = 0.5 + 0.5 * sin(bristle_coord * 5.2 + bristle_noise * 3.4 + seed_phase * 0.35);
    let edge_jag = (value_noise_2d(
        vec2<f32>(atan2(local_y, local_x) * 3.8 + seed_phase * 0.2, dab_u.bristle_seed * 1.3),
        sim.paper_seed ^ 0x9E41u,
    ) - 0.5) * 0.15;

    let paper = sample_paper_support(px, support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_h = paper.x;
    let paper_abs = paper.y;

    // Paper tooth organically breaks up the outer brush meniscus edge (never a sterile circle!).
    let tooth_jag_scale = select(0.14, 0.28, dab_u.tool_kind == TOOL_WATER_BRUSH);
    let paper_edge_jag = (paper_h - 0.5) * tooth_jag_scale;
    let r_eff = dist + edge_jag * (0.45 + 0.55 * (1.0 - reservoir.water)) + paper_edge_jag;
    // Flat-topped meniscus profile (real wet brush deposits an even wash film with crisp boundary,
    // NOT an airbrush Gaussian dome — essential for authentic watercolor edge darkening!).
    let meniscus_mask = smoothstep(1.04, 0.66, r_eff);
    let bristle_mod = mix(0.92 + 0.08 * bristle_wave, 0.72 + 0.28 * bristle_wave, 1.0 - smoothstep(0.10, 0.40, reservoir.water));
    let tip_mask = meniscus_mask * bristle_mod;
    if (tip_mask <= 0.001) {
        return;
    }

    let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
    let wc_idx = full_tile_u32_idx(entry.wet_conc_slot, lx, ly);

    let ff_cur = unpack_rgba16f(vec2<u32>(fluid_full[ff_idx], fluid_full[ff_idx + 1u]));
    let wc_cur = unpack_rgba16f(vec2<u32>(wet_conc[wc_idx], wet_conc[wc_idx + 1u]));
    var sc_cur = vec4<f32>(0.0);
    let has_settled = entry.settled_slot != UNALLOCATED_SLOT;
    var sc_idx = 0u;
    if (has_settled) {
        sc_idx = full_tile_u32_idx(entry.settled_slot, lx, ly);
        sc_cur = unpack_rgba16f(vec2<u32>(settled_conc[sc_idx], settled_conc[sc_idx + 1u]));
    }

    var free_w = max(ff_cur.x, 0.0);
    var cap_w = max(ff_cur.y, 0.0);
    var wet_m = clamp(ff_cur.z, 0.0, 1.0);
    var evap_e = clamp(ff_cur.w, 0.0, 1.0);
    var conc = max(wc_cur, vec4<f32>(0.0));
    var settled = max(sc_cur, vec4<f32>(0.0));

    let is_lifting = (dab_u.flags & DAB_FLAG_LIFTING) != 0u || dab_u.tool_kind == TOOL_ABSORBENT_SPONGE;
    let dab_w = 0.28 * tip_mask * (0.45 + 0.55 * dab_u.pressure);

    // Record wet canvas state for bidirectional brush pickup (sampled sparsely on every 4th pixel for low atomic contention).
    if (((lx & 1u) == 0u) && ((ly & 1u) == 0u) && tip_mask > 0.25) {
        atomicAdd(&reservoir.touched_pixels, 1u);
        atomicAdd(&reservoir.pickup_water, u32(clamp(free_w, 0.0, 4.0) * 1024.0));
        atomicAdd(&reservoir.pickup_p0, u32(clamp(conc.x, 0.0, 4.0) * 1024.0));
        atomicAdd(&reservoir.pickup_p1, u32(clamp(conc.y, 0.0, 4.0) * 1024.0));
        atomicAdd(&reservoir.pickup_p2, u32(clamp(conc.z, 0.0, 4.0) * 1024.0));
        atomicAdd(&reservoir.pickup_p3, u32(clamp(conc.w, 0.0, 4.0) * 1024.0));
    }

    if (is_lifting) {
        // Thirsty sponge / eraser: absorbs free water and selectively lifts pigment by (1 - staining).
        let absorb = clamp(dab_w * 1.45, 0.0, 0.78);
        free_w = free_w * (1.0 - absorb);
        cap_w = cap_w * (1.0 - absorb * 0.45);
        let lift_vec = vec4<f32>(
            1.0 - pigments.slots[0].phys_a.y,
            1.0 - pigments.slots[1].phys_a.y,
            1.0 - pigments.slots[2].phys_a.y,
            1.0 - pigments.slots[3].phys_a.y,
        );
        let lift_wet = clamp(lift_vec * (dab_w * 1.35), vec4<f32>(0.0), vec4<f32>(0.80));
        let lift_settled = clamp(lift_vec * (dab_w * 0.55 * smoothstep(0.02, 0.25, free_w + cap_w + 0.08)), vec4<f32>(0.0), vec4<f32>(0.55));
        conc = max(conc * (vec4<f32>(1.0) - lift_wet), vec4<f32>(0.0));
        settled = max(settled * (vec4<f32>(1.0) - lift_settled), vec4<f32>(0.0));
        wet_m = select(wet_m, 0.0, free_w + cap_w < 0.012);
    } else if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
        // Clean water brush: floods a fresh water pool (driving crisp blooms/backruns on semi-wet washes!),
        // re-suspends loose low-staining settled pigment so the outward wave sweeps it into a bloom rim,
        // and dilutes/lifts gently at the drop core.
        let target_w = max(reservoir.water, 0.55) * (0.95 + 0.55 * dab_u.pressure);
        let add_w = max(target_w - free_w * 0.45, 0.0) * dab_w * 1.65;
        free_w = clamp(free_w + add_w, 0.0, 2.4);
        cap_w = clamp(cap_w + add_w * 0.14 * paper_abs, 0.0, 0.65);
        wet_m = max(wet_m, smoothstep(0.02, 0.10, free_w + cap_w));

        let lift_vec = vec4<f32>(
            1.0 - pigments.slots[0].phys_a.y,
            1.0 - pigments.slots[1].phys_a.y,
            1.0 - pigments.slots[2].phys_a.y,
            1.0 - pigments.slots[3].phys_a.y,
        );
        // Re-suspend settled pigment immediately under the fresh water flood so the radial wave pushes it outward!
        let resuspend = settled * clamp(lift_vec * (tip_mask * 0.52), vec4<f32>(0.0), vec4<f32>(0.65));
        settled = max(settled - resuspend, vec4<f32>(0.0));
        conc = clamp(conc + resuspend, vec4<f32>(0.0), vec4<f32>(4.5));

        // Gentle clean-water dilution/lifting at the center of the water drop.
        let center_dilute = smoothstep(0.95, 0.15, dist);
        conc = max(conc * (vec4<f32>(1.0) - clamp(lift_vec * (dab_w * 0.32 * center_dilute), vec4<f32>(0.0), vec4<f32>(0.42))), vec4<f32>(0.0));
    } else {
        // Traditional Watercolor Round Brush with live reservoir & natural dry-brush on paper crests!
        let brush_wet = clamp(reservoir.water, 0.0, 1.0);
        // Dryness ramps smoothly as reservoir water drops below 0.34.
        let dry_factor = 1.0 - smoothstep(0.06, 0.34, brush_wet);

        // Paper-crest selectivity: in dry-brush mode, bristles skip paper valleys and catch only crests!
        let crest_thresh = mix(0.0, 0.56 - 0.10 * dab_u.pressure, dry_factor);
        let bristle_bias = (bristle_wave - 0.5) * 0.28 * dry_factor;
        let crest_contact = mix(
            1.0,
            smoothstep(crest_thresh - 0.07, crest_thresh + 0.10, paper_h + bristle_bias),
            dry_factor,
        );
        let water_contact = crest_contact * smoothstep(0.05, 0.28, brush_wet);

        let target_w = brush_wet * (0.78 + 0.62 * dab_u.pressure);
        let add_w = max(target_w - free_w * 0.72, 0.0) * dab_w * 1.35 * water_contact;
        free_w = clamp(free_w + add_w, 0.0, 2.4);
        cap_w = clamp(cap_w + add_w * 0.15 * paper_abs, 0.0, 0.65);

        if (free_w + cap_w > 0.015) {
            wet_m = max(wet_m, smoothstep(0.015, 0.08, free_w + cap_w));
        }

        // Equilibrium-based wet pigment deposition eliminates dab-stepping bands and creates
        // smooth, luminous flat-wash interiors that develop crisp darkened drying rims!
        let target_p = reservoir.pigment * (0.68 + 0.48 * dab_u.pressure);
        let eq_delta = max(target_p - conc * 0.78, vec4<f32>(0.0)) * (dab_w * 1.45);
        let wet_add = eq_delta + reservoir.pigment * (dab_w * 0.075);
        let dry_add = reservoir.pigment * (dab_w * 0.62 * (0.78 + 0.42 * dab_u.pressure));
        let dep_p = mix(wet_add, dry_add, dry_factor) * crest_contact;

        // Dry-brush pigment clings straight onto paper crests (`settled_conc`);
        // wet painting suspends pigment in the fluid film (`wet_conc`) for flow, mixing & granulation.
        let dry_settle_ratio = clamp(dry_factor * 0.86, 0.0, 0.90);
        conc = clamp(conc + dep_p * (1.0 - dry_settle_ratio), vec4<f32>(0.0), vec4<f32>(4.5));
        settled = clamp(settled + dep_p * dry_settle_ratio, vec4<f32>(0.0), vec4<f32>(4.5));
    }

    let ff_packed = pack_rgba16f(vec4<f32>(free_w, cap_w, wet_m, evap_e));
    fluid_full[ff_idx] = ff_packed.x;
    fluid_full[ff_idx + 1u] = ff_packed.y;

    let wc_packed = pack_rgba16f(conc);
    wet_conc[wc_idx] = wc_packed.x;
    wet_conc[wc_idx + 1u] = wc_packed.y;

    if (has_settled) {
        let sc_packed = pack_rgba16f(settled);
        settled_conc[sc_idx] = sc_packed.x;
        settled_conc[sc_idx + 1u] = sc_packed.y;
    }

    // Inject momentum (or outward bloom radial push for WaterBrush) into half-res velocity once per 2x2 cell.
    if (((lx & 1u) == 0u) && ((ly & 1u) == 0u) && entry.fluid_half_slot != UNALLOCATED_SLOT && !is_lifting) {
        let hx = lx >> 1u;
        let hy = ly >> 1u;
        let fh_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);
        let fh_cur = unpack_rgba16f(vec2<u32>(fluid_half[fh_idx], fluid_half[fh_idx + 1u]));
        var u_vel = fh_cur.xy;

        let brush_wet = clamp(reservoir.water, 0.0, 1.0);
        if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
            // Outward radial push from clean water drop center triggers crisp organic blooms!
            let r_len = length(delta);
            if (r_len > 1.5) {
                let radial = delta / r_len;
                let ring_profile = smoothstep(0.05, 0.38, dist) * smoothstep(1.18, 0.50, dist);
                u_vel += radial * (ring_profile * 0.68 * sim.backrun_strength * (0.55 + 0.45 * dab_u.pressure));
            }
        } else if (brush_wet > 0.22) {
            let stroke_imp = clamp(dab_u.vel * 0.00055, vec2<f32>(-0.35), vec2<f32>(0.35));
            u_vel = mix(u_vel, u_vel + stroke_imp, tip_mask * brush_wet * 0.45);
        }

        let max_v = 0.85;
        let v_len = length(u_vel);
        if (v_len > max_v) {
            u_vel = u_vel * (max_v / v_len);
        }
        let fh_packed = pack_rgba16f(vec4<f32>(u_vel.x, u_vel.y, fh_cur.z, fh_cur.w));
        fluid_half[fh_idx] = fh_packed.x;
        fluid_half[fh_idx + 1u] = fh_packed.y;
    }
}

@compute @workgroup_size(1, 1, 1)
fn reservoir_commit_dab() {
    let px_per_mm = max(support_u.phys_params.x, 0.5);
    let last_pos = vec2<f32>(reservoir.last_pos_x, reservoir.last_pos_y);
    let step_mm = length(dab_u.pos - last_pos) / px_per_mm;
    reservoir.last_pos_x = dab_u.pos.x;
    reservoir.last_pos_y = dab_u.pos.y;
    reservoir.stroke_dist_mm += step_mm;

    let is_lifting = (dab_u.flags & DAB_FLAG_LIFTING) != 0u || dab_u.tool_kind == TOOL_ABSORBENT_SPONGE;
    let count = f32(atomicLoad(&reservoir.touched_pixels));

    if (!is_lifting && count > 0.5) {
        let inv_n = 1.0 / (count * 1024.0);
        let avg_w = f32(atomicLoad(&reservoir.pickup_water)) * inv_n;
        let avg_p = vec4<f32>(
            f32(atomicLoad(&reservoir.pickup_p0)) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p1)) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p2)) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p3)) * inv_n,
        );

        // Smooth physical depletion per millimeter of brush travel on cold-press paper:
        // ~110 mm of continuous painting transitions a loaded brush smoothly toward dry-brush!
        let travel_eff = max(step_mm, 0.35);
        let water_deplete = travel_eff * (0.0046 + 0.0022 * dab_u.pressure);
        let pigment_deplete = travel_eff * (0.0038 + 0.0018 * dab_u.pressure);

        if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
            reservoir.water = max(reservoir.water - water_deplete * 0.45, 0.25);
            // Water brush picks up a faint hint of canvas pigment when dragging through wet pools.
            reservoir.pigment = mix(reservoir.pigment, avg_p * 0.30, clamp(travel_eff * 0.012, 0.0, 0.06));
        } else {
            // Bidirectional canvas-to-brush exchange: wet puddles slightly replenish brush moisture & taint pigment.
            let puddle_blend = clamp(smoothstep(0.25, 0.85, avg_w) * travel_eff * 0.015, 0.0, 0.08);
            reservoir.water = clamp(reservoir.water * exp(-water_deplete) + max(avg_w - reservoir.water, 0.0) * puddle_blend * 0.4, 0.02, 1.0);
            reservoir.pigment = max(
                reservoir.pigment * exp(-pigment_deplete) + (avg_p - reservoir.pigment) * (puddle_blend * 0.35),
                vec4<f32>(0.0),
            );
        }
    }
}

// Uniformly pre-wet the entire cotton paper support (`wet_entire_support`).
@compute @workgroup_size(8, 8, 1)
fn wet_entire_support_pass(@builtin(global_invocation_id) gid: vec3<u32>) {
    let list_idx = gid.z;
    if (list_idx >= dab_u.tile_count) {
        return;
    }
    let tile_idx = dab_tiles[dab_u.tile_offset + list_idx];
    let tx = tile_idx % sim.grid_w;
    let ty = tile_idx / sim.grid_w;
    let lx = gid.x;
    let ly = gid.y;
    let px_u = tx * TILE_SIZE + lx;
    let py_u = ty * TILE_SIZE + ly;
    if (px_u >= sim.canvas_w || py_u >= sim.canvas_h) {
        return;
    }

    let entry = tile_table[tile_idx];
    if (entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return;
    }

    let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
    let paper = sample_paper_support(px, support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);

    let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
    let ff_cur = unpack_rgba16f(vec2<u32>(fluid_full[ff_idx], fluid_full[ff_idx + 1u]));

    let amt = clamp(dab_u.wet_amount_override, 0.05, 1.2);
    let local_w = amt * (0.88 + 0.24 * (1.0 - paper.x));
    let new_free = clamp(max(ff_cur.x, local_w * 0.72), 0.0, 2.0);
    let new_cap = clamp(max(ff_cur.y, local_w * 0.38 * paper.y), 0.0, 0.65);
    let new_wet = max(ff_cur.z, smoothstep(0.02, 0.10, new_free + new_cap));

    let packed = pack_rgba16f(vec4<f32>(new_free, new_cap, new_wet, ff_cur.w));
    fluid_full[ff_idx] = packed.x;
    fluid_full[ff_idx + 1u] = packed.y;
}
