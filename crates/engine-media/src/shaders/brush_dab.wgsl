// Live 16-Slot GPU Brush Reservoir + 6 Watercolor Tool Shapes
// (Round, Mop, Flat Chisel, Liner, WaterBrush, AbsorbentSponge) + pre-wet support.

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
    tool_param: f32,

    tile_offset: u32,
    tile_count: u32,
    wet_amount_override: f32,
    _pad2: u32,

    // Active 16-slot PigmentRecipe weights (normalized proportions across banks 0..3).
    recipe0: vec4<f32>,
    recipe1: vec4<f32>,
    recipe2: vec4<f32>,
    recipe3: vec4<f32>,
};

struct BrushReservoirGpu {
    water: f32,
    initial_water: f32,
    initial_pigment: f32,
    stroke_dist_mm: f32,

    pigment0: vec4<f32>,
    pigment1: vec4<f32>,
    pigment2: vec4<f32>,
    pigment3: vec4<f32>,

    pickup_p: array<atomic<u32>, 16>,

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
@group(0) @binding(8) var<storage, read_write> fluid_half: array<u32>;

@group(0) @binding(9) var<storage, read_write> wet_conc0: array<u32>;
@group(0) @binding(10) var<storage, read_write> wet_conc1: array<u32>;
@group(0) @binding(11) var<storage, read_write> wet_conc2: array<u32>;
@group(0) @binding(12) var<storage, read_write> wet_conc3: array<u32>;

@group(0) @binding(13) var<storage, read_write> settled_conc0: array<u32>;
@group(0) @binding(14) var<storage, read_write> settled_conc1: array<u32>;
@group(0) @binding(15) var<storage, read_write> settled_conc2: array<u32>;
@group(0) @binding(16) var<storage, read_write> settled_conc3: array<u32>;

@group(0) @binding(17) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(18) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(19) var paper_sampler: sampler;

fn read_wet_bank(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    if (bank == 0u) { return max(unpack_rgba16f(vec2<u32>(wet_conc0[idx], wet_conc0[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 1u) { return max(unpack_rgba16f(vec2<u32>(wet_conc1[idx], wet_conc1[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 2u) { return max(unpack_rgba16f(vec2<u32>(wet_conc2[idx], wet_conc2[idx + 1u])), vec4<f32>(0.0)); }
    return max(unpack_rgba16f(vec2<u32>(wet_conc3[idx], wet_conc3[idx + 1u])), vec4<f32>(0.0));
}

fn write_wet_bank(bank: u32, slot: u32, lx: u32, ly: u32, val: vec4<f32>) {
    if (slot == UNALLOCATED_SLOT) {
        return;
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    let p = pack_rgba16f(val);
    if (bank == 0u) { wet_conc0[idx] = p.x; wet_conc0[idx + 1u] = p.y; }
    else if (bank == 1u) { wet_conc1[idx] = p.x; wet_conc1[idx + 1u] = p.y; }
    else if (bank == 2u) { wet_conc2[idx] = p.x; wet_conc2[idx + 1u] = p.y; }
    else { wet_conc3[idx] = p.x; wet_conc3[idx + 1u] = p.y; }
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

fn write_settled_bank(bank: u32, slot: u32, lx: u32, ly: u32, val: vec4<f32>) {
    if (slot == UNALLOCATED_SLOT) {
        return;
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    let p = pack_rgba16f(val);
    if (bank == 0u) { settled_conc0[idx] = p.x; settled_conc0[idx + 1u] = p.y; }
    else if (bank == 1u) { settled_conc1[idx] = p.x; settled_conc1[idx + 1u] = p.y; }
    else if (bank == 2u) { settled_conc2[idx] = p.x; settled_conc2[idx + 1u] = p.y; }
    else { settled_conc3[idx] = p.x; settled_conc3[idx + 1u] = p.y; }
}

fn bank_lift_vec(bank: u32) -> vec4<f32> {
    let base = bank * 4u;
    return vec4<f32>(
        1.0 - pigments.slots[base + 0u].phys_a.y,
        1.0 - pigments.slots[base + 1u].phys_a.y,
        1.0 - pigments.slots[base + 2u].phys_a.y,
        1.0 - pigments.slots[base + 3u].phys_a.y,
    );
}

fn get_reservoir_bank(bank: u32) -> vec4<f32> {
    if (bank == 0u) { return reservoir.pigment0; }
    if (bank == 1u) { return reservoir.pigment1; }
    if (bank == 2u) { return reservoir.pigment2; }
    return reservoir.pigment3;
}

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
            reservoir.pigment0 = vec4<f32>(0.0);
            reservoir.pigment1 = vec4<f32>(0.0);
            reservoir.pigment2 = vec4<f32>(0.0);
            reservoir.pigment3 = vec4<f32>(0.0);
        } else if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
            let w = clamp(max(dab_u.water_amount, 0.45), 0.05, 1.0);
            reservoir.water = w;
            reservoir.initial_water = w;
            reservoir.initial_pigment = 0.01;
            reservoir.pigment0 = vec4<f32>(0.0);
            reservoir.pigment1 = vec4<f32>(0.0);
            reservoir.pigment2 = vec4<f32>(0.0);
            reservoir.pigment3 = vec4<f32>(0.0);
        } else {
            let w = clamp(dab_u.water_amount, 0.02, 1.0);
            let load = clamp(dab_u.pigment_load, 0.0, 1.0);
            reservoir.water = w;
            reservoir.initial_water = max(w, 0.01);
            reservoir.initial_pigment = max(load, 0.01);

            let r0 = max(dab_u.recipe0, vec4<f32>(0.0));
            let r1 = max(dab_u.recipe1, vec4<f32>(0.0));
            let r2 = max(dab_u.recipe2, vec4<f32>(0.0));
            let r3 = max(dab_u.recipe3, vec4<f32>(0.0));
            let r_sum = (r0.x + r0.y + r0.z + r0.w)
                      + (r1.x + r1.y + r1.z + r1.w)
                      + (r2.x + r2.y + r2.z + r2.w)
                      + (r3.x + r3.y + r3.z + r3.w);

            if (r_sum > 1e-4) {
                let scale = load / r_sum;
                reservoir.pigment0 = r0 * scale;
                reservoir.pigment1 = r1 * scale;
                reservoir.pigment2 = r2 * scale;
                reservoir.pigment3 = r3 * scale;
            } else {
                var p0 = vec4<f32>(0.0);
                var p1 = vec4<f32>(0.0);
                var p2 = vec4<f32>(0.0);
                var p3 = vec4<f32>(0.0);
                let slot = min(dab_u.pigment_slot, 15u);
                let b = slot / 4u;
                let lane = slot % 4u;
                var v = vec4<f32>(0.0);
                if (lane == 0u) { v.x = load; }
                else if (lane == 1u) { v.y = load; }
                else if (lane == 2u) { v.z = load; }
                else { v.w = load; }
                if (b == 0u) { p0 = v; }
                else if (b == 1u) { p1 = v; }
                else if (b == 2u) { p2 = v; }
                else { p3 = v; }
                reservoir.pigment0 = p0;
                reservoir.pigment1 = p1;
                reservoir.pigment2 = p2;
                reservoir.pigment3 = p3;
            }
        }
    }

    for (var i = 0u; i < 16u; i = i + 1u) {
        atomicStore(&reservoir.pickup_p[i], 0u);
    }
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
    if (entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return;
    }

    let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
    let delta = px - dab_u.pos;
    let r_maj = max(dab_u.radius_major, 1.5);
    let r_min = max(dab_u.radius_minor, 1.5);

    let is_flat = (dab_u.flags & DAB_FLAG_CHISEL_FLAT) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_FLAT;
    let is_mop = dab_u.tool_kind == TOOL_WATERCOLOR_MOP;
    let is_liner = dab_u.tool_kind == TOOL_WATERCOLOR_LINER;

    // Orient brush axis: Flat preserves chisel azimuth cleanly; other tools align naturally with velocity.
    let speed = length(dab_u.vel);
    var axis_angle = dab_u.angle_rad;
    if (!is_flat && speed > 20.0) {
        let vel_angle = atan2(dab_u.vel.y, dab_u.vel.x);
        axis_angle = mix(dab_u.angle_rad, vel_angle, clamp((speed - 20.0) / 140.0, 0.0, 0.85));
    }
    let ca = cos(axis_angle);
    let sa = sin(axis_angle);
    let local_x = (delta.x * ca + delta.y * sa) / r_maj;
    let local_y = (-delta.x * sa + delta.y * ca) / r_min;

    // Shape distance: rounded rectangular chisel for WatercolorFlat, organic oval for others.
    var dist = length(vec2<f32>(local_x, local_y));
    if (is_flat) {
        let box_q = abs(vec2<f32>(local_x, local_y)) - vec2<f32>(0.84, 0.74);
        let box_sdf = length(max(box_q, vec2<f32>(0.0))) + min(max(box_q.x, box_q.y), 0.0);
        dist = 1.0 + box_sdf * 1.35;
    }
    if (dist > 1.24) {
        return;
    }

    // Organic natural-hair bristle profile aligned along the stroke direction.
    let seed_phase = fract(dab_u.bristle_seed * 7.31) * 6.2831853;
    let bristle_axis = select(local_y, local_x * 1.45, is_flat);
    let bristle_coord = bristle_axis * (6.0 + 4.5 * dab_u.tilt_factor) + dab_u.bristle_seed * 0.43;
    let bristle_noise = value_noise_2d(
        vec2<f32>(local_x * 2.2 + dab_u.bristle_seed * 1.9, bristle_coord),
        sim.paper_seed ^ 0x33A7u,
    );
    let bristle_wave = 0.5 + 0.5 * sin(bristle_coord * 5.2 + bristle_noise * 3.4 + seed_phase * 0.35);
    let edge_jag_amp = select(0.15, 0.08, is_liner || is_flat);
    let edge_jag = (value_noise_2d(
        vec2<f32>(atan2(local_y, local_x) * 3.8 + seed_phase * 0.2, dab_u.bristle_seed * 1.3),
        sim.paper_seed ^ 0x9E41u,
    ) - 0.5) * edge_jag_amp;

    let paper = sample_paper_support(px, support_u, sim.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_h = paper.x;
    let paper_abs = paper.y;

    // Paper tooth organically breaks up the outer brush meniscus edge (never a sterile circle!).
    var tooth_jag_scale = 0.14;
    if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
        tooth_jag_scale = 0.28;
    } else if (is_mop) {
        tooth_jag_scale = 0.20;
    } else if (is_liner) {
        tooth_jag_scale = 0.07;
    } else if (is_flat) {
        tooth_jag_scale = 0.09;
    }
    let paper_edge_jag = (paper_h - 0.5) * tooth_jag_scale;
    let r_eff = dist + edge_jag * (0.45 + 0.55 * (1.0 - reservoir.water)) + paper_edge_jag;

    // Tool-specific meniscus profile:
    // - Mop: generous soft belly for wide washes
    // - Flat / Liner: crisp architectural chisel / calligraphic edge
    // - Round: authentic flat-topped watercolor meniscus
    var meniscus_mask = smoothstep(1.04, 0.66, r_eff);
    if (is_mop) {
        meniscus_mask = smoothstep(1.08, 0.48, r_eff);
    } else if (is_flat) {
        meniscus_mask = smoothstep(1.02, 0.78, r_eff);
    } else if (is_liner) {
        meniscus_mask = smoothstep(1.02, 0.76, r_eff);
    }
    let bristle_strength = select(1.0, 0.45, is_mop);
    let bristle_mod = mix(
        mix(0.92 + 0.08 * bristle_wave, 0.72 + 0.28 * bristle_wave, 1.0 - smoothstep(0.10, 0.40, reservoir.water)),
        1.0,
        1.0 - bristle_strength,
    );
    let tip_mask = meniscus_mask * bristle_mod;
    if (tip_mask <= 0.001) {
        return;
    }

    let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
    let ff_cur = unpack_rgba16f(vec2<u32>(fluid_full[ff_idx], fluid_full[ff_idx + 1u]));

    var free_w = max(ff_cur.x, 0.0);
    var cap_w = max(ff_cur.y, 0.0);
    var wet_m = clamp(ff_cur.z, 0.0, 1.0);
    let evap_e = clamp(ff_cur.w, 0.0, 1.0);

    let is_lifting = (dab_u.flags & DAB_FLAG_LIFTING) != 0u || dab_u.tool_kind == TOOL_ABSORBENT_SPONGE;
    var tool_dep_scale = 1.0;
    if (is_mop) {
        tool_dep_scale = 1.15;
    } else if (is_liner) {
        tool_dep_scale = 1.28;
    } else if (is_flat) {
        tool_dep_scale = 1.12;
    }
    let dab_w = 0.28 * tip_mask * (0.45 + 0.55 * dab_u.pressure) * tool_dep_scale;

    // Sample wet canvas state sparsely (every 2x2 pixel) for bidirectional 16-slot brush pickup.
    let do_pickup = ((lx & 1u) == 0u) && ((ly & 1u) == 0u) && tip_mask > 0.25;
    if (do_pickup) {
        atomicAdd(&reservoir.touched_pixels, 1u);
        atomicAdd(&reservoir.pickup_water, u32(clamp(free_w, 0.0, 4.0) * 1024.0));
    }

    if (is_lifting) {
        let absorb = clamp(dab_w * 1.45, 0.0, 0.78);
        free_w = free_w * (1.0 - absorb);
        cap_w = cap_w * (1.0 - absorb * 0.45);
        wet_m = select(wet_m, 0.0, free_w + cap_w < 0.012);

        for (var b = 0u; b < 4u; b = b + 1u) {
            let w_slot = entry.wet_conc_slots[b];
            let s_slot = entry.settled_slots[b];
            if (w_slot == UNALLOCATED_SLOT && s_slot == UNALLOCATED_SLOT) {
                continue;
            }
            let lift_vec = bank_lift_vec(b);
            if (w_slot != UNALLOCATED_SLOT) {
                var conc = read_wet_bank(b, w_slot, lx, ly);
                let lift_wet = clamp(lift_vec * (dab_w * 1.35), vec4<f32>(0.0), vec4<f32>(0.80));
                conc = max(conc * (vec4<f32>(1.0) - lift_wet), vec4<f32>(0.0));
                write_wet_bank(b, w_slot, lx, ly, conc);
            }
            if (s_slot != UNALLOCATED_SLOT) {
                var settled = read_settled_bank(b, s_slot, lx, ly);
                let lift_settled = clamp(
                    lift_vec * (dab_w * 0.55 * smoothstep(0.02, 0.25, free_w + cap_w + 0.08)),
                    vec4<f32>(0.0),
                    vec4<f32>(0.55),
                );
                settled = max(settled * (vec4<f32>(1.0) - lift_settled), vec4<f32>(0.0));
                write_settled_bank(b, s_slot, lx, ly, settled);
            }
        }
    } else if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
        let target_w = max(reservoir.water, 0.55) * (0.95 + 0.55 * dab_u.pressure);
        let add_w = max(target_w - free_w * 0.45, 0.0) * dab_w * 1.65;
        free_w = clamp(free_w + add_w, 0.0, 2.4);
        cap_w = clamp(cap_w + add_w * 0.14 * paper_abs, 0.0, 0.65);
        wet_m = max(wet_m, smoothstep(0.02, 0.10, free_w + cap_w));

        let center_dilute = smoothstep(0.95, 0.15, dist);
        for (var b = 0u; b < 4u; b = b + 1u) {
            let w_slot = entry.wet_conc_slots[b];
            let s_slot = entry.settled_slots[b];
            if (w_slot == UNALLOCATED_SLOT && s_slot == UNALLOCATED_SLOT) {
                continue;
            }
            let lift_vec = bank_lift_vec(b);
            var conc = read_wet_bank(b, w_slot, lx, ly);
            var settled = read_settled_bank(b, s_slot, lx, ly);

            if (do_pickup && w_slot != UNALLOCATED_SLOT) {
                let p_base = b * 4u;
                atomicAdd(&reservoir.pickup_p[p_base + 0u], u32(clamp(conc.x, 0.0, 4.0) * 1024.0));
                atomicAdd(&reservoir.pickup_p[p_base + 1u], u32(clamp(conc.y, 0.0, 4.0) * 1024.0));
                atomicAdd(&reservoir.pickup_p[p_base + 2u], u32(clamp(conc.z, 0.0, 4.0) * 1024.0));
                atomicAdd(&reservoir.pickup_p[p_base + 3u], u32(clamp(conc.w, 0.0, 4.0) * 1024.0));
            }

            let resuspend = settled * clamp(lift_vec * (tip_mask * 0.52), vec4<f32>(0.0), vec4<f32>(0.65));
            settled = max(settled - resuspend, vec4<f32>(0.0));
            conc = clamp(conc + resuspend, vec4<f32>(0.0), vec4<f32>(4.5));
            conc = max(
                conc * (vec4<f32>(1.0) - clamp(lift_vec * (dab_w * 0.32 * center_dilute), vec4<f32>(0.0), vec4<f32>(0.42))),
                vec4<f32>(0.0),
            );
            write_wet_bank(b, w_slot, lx, ly, conc);
            write_settled_bank(b, s_slot, lx, ly, settled);
        }
    } else {
        // Painted Watercolor Brushes (Round, Mop, Flat, Liner) with live 16-slot reservoir & dry-brush!
        let brush_wet = clamp(reservoir.water, 0.0, 1.0);
        let dry_factor = 1.0 - smoothstep(0.06, 0.34, brush_wet);

        let crest_thresh = mix(0.0, 0.56 - 0.10 * dab_u.pressure, dry_factor);
        let bristle_bias = (bristle_wave - 0.5) * 0.28 * dry_factor;
        let crest_contact = mix(
            1.0,
            smoothstep(crest_thresh - 0.07, crest_thresh + 0.10, paper_h + bristle_bias),
            dry_factor,
        );
        let water_contact = crest_contact * smoothstep(0.05, 0.28, brush_wet);

        let mop_water_boost = select(1.0, 1.18, is_mop);
        let target_w = brush_wet * (0.78 + 0.62 * dab_u.pressure) * mop_water_boost;
        let add_w = max(target_w - free_w * 0.72, 0.0) * dab_w * 1.35 * water_contact;
        free_w = clamp(free_w + add_w, 0.0, 2.4);
        cap_w = clamp(cap_w + add_w * 0.15 * paper_abs, 0.0, 0.65);

        if (free_w + cap_w > 0.015) {
            wet_m = max(wet_m, smoothstep(0.015, 0.08, free_w + cap_w));
        }

        let dry_settle_ratio = clamp(dry_factor * 0.86, 0.0, 0.90);
        let liner_boost = select(1.0, 1.18, is_liner);

        for (var b = 0u; b < 4u; b = b + 1u) {
            let w_slot = entry.wet_conc_slots[b];
            let s_slot = entry.settled_slots[b];
            let res_p = get_reservoir_bank(b);
            let res_sum = res_p.x + res_p.y + res_p.z + res_p.w;
            if (w_slot == UNALLOCATED_SLOT && s_slot == UNALLOCATED_SLOT) {
                continue;
            }
            var conc = read_wet_bank(b, w_slot, lx, ly);
            if (do_pickup && w_slot != UNALLOCATED_SLOT) {
                let p_base = b * 4u;
                atomicAdd(&reservoir.pickup_p[p_base + 0u], u32(clamp(conc.x, 0.0, 4.0) * 1024.0));
                atomicAdd(&reservoir.pickup_p[p_base + 1u], u32(clamp(conc.y, 0.0, 4.0) * 1024.0));
                atomicAdd(&reservoir.pickup_p[p_base + 2u], u32(clamp(conc.z, 0.0, 4.0) * 1024.0));
                atomicAdd(&reservoir.pickup_p[p_base + 3u], u32(clamp(conc.w, 0.0, 4.0) * 1024.0));
            }
            if (res_sum < 1e-5) {
                continue;
            }
            var settled = read_settled_bank(b, s_slot, lx, ly);
            let target_p = res_p * ((0.68 + 0.48 * dab_u.pressure) * liner_boost);
            let eq_delta = max(target_p - conc * 0.78, vec4<f32>(0.0)) * (dab_w * 1.45);
            let wet_add = eq_delta + res_p * (dab_w * 0.075);
            let dry_add = res_p * (dab_w * 0.62 * (0.78 + 0.42 * dab_u.pressure));
            let dep_p = mix(wet_add, dry_add, dry_factor) * crest_contact;

            conc = clamp(conc + dep_p * (1.0 - dry_settle_ratio), vec4<f32>(0.0), vec4<f32>(4.5));
            settled = clamp(settled + dep_p * dry_settle_ratio, vec4<f32>(0.0), vec4<f32>(4.5));
            write_wet_bank(b, w_slot, lx, ly, conc);
            write_settled_bank(b, s_slot, lx, ly, settled);
        }
    }

    let ff_packed = pack_rgba16f(vec4<f32>(free_w, cap_w, wet_m, evap_e));
    fluid_full[ff_idx] = ff_packed.x;
    fluid_full[ff_idx + 1u] = ff_packed.y;

    // Inject momentum (or outward bloom radial push for WaterBrush) into half-res velocity once per 2x2 cell.
    if (((lx & 1u) == 0u) && ((ly & 1u) == 0u) && entry.fluid_half_slot != UNALLOCATED_SLOT && !is_lifting) {
        let hx = lx >> 1u;
        let hy = ly >> 1u;
        let fh_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);
        let fh_cur = unpack_rgba16f(vec2<u32>(fluid_half[fh_idx], fluid_half[fh_idx + 1u]));
        var u_vel = fh_cur.xy;

        let brush_wet = clamp(reservoir.water, 0.0, 1.0);
        if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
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
        let avg_p0 = vec4<f32>(
            f32(atomicLoad(&reservoir.pickup_p[0])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[1])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[2])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[3])) * inv_n,
        );
        let avg_p1 = vec4<f32>(
            f32(atomicLoad(&reservoir.pickup_p[4])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[5])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[6])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[7])) * inv_n,
        );
        let avg_p2 = vec4<f32>(
            f32(atomicLoad(&reservoir.pickup_p[8])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[9])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[10])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[11])) * inv_n,
        );
        let avg_p3 = vec4<f32>(
            f32(atomicLoad(&reservoir.pickup_p[12])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[13])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[14])) * inv_n,
            f32(atomicLoad(&reservoir.pickup_p[15])) * inv_n,
        );

        // Reservoir capacity from ToolProfile (`tool_param`): Mop (~2.35) depletes slowly,
        // Liner (~0.65) tapers quickly for crisp calligraphic trails!
        let cap_scale = max(dab_u.tool_param, 0.45);
        let travel_eff = max(step_mm, 0.35) / cap_scale;
        let water_deplete = travel_eff * (0.0046 + 0.0022 * dab_u.pressure);
        let pigment_deplete = travel_eff * (0.0038 + 0.0018 * dab_u.pressure);

        if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
            reservoir.water = max(reservoir.water - water_deplete * 0.45, 0.25);
            let taint = clamp(travel_eff * 0.012, 0.0, 0.06);
            reservoir.pigment0 = mix(reservoir.pigment0, avg_p0 * 0.30, taint);
            reservoir.pigment1 = mix(reservoir.pigment1, avg_p1 * 0.30, taint);
            reservoir.pigment2 = mix(reservoir.pigment2, avg_p2 * 0.30, taint);
            reservoir.pigment3 = mix(reservoir.pigment3, avg_p3 * 0.30, taint);
        } else {
            let puddle_blend = clamp(smoothstep(0.25, 0.85, avg_w) * travel_eff * 0.015, 0.0, 0.08);
            reservoir.water = clamp(
                reservoir.water * exp(-water_deplete) + max(avg_w - reservoir.water, 0.0) * puddle_blend * 0.4,
                0.02,
                1.0,
            );
            let decay = exp(-pigment_deplete);
            let pb = puddle_blend * 0.35;
            reservoir.pigment0 = max(reservoir.pigment0 * decay + (avg_p0 - reservoir.pigment0) * pb, vec4<f32>(0.0));
            reservoir.pigment1 = max(reservoir.pigment1 * decay + (avg_p1 - reservoir.pigment1) * pb, vec4<f32>(0.0));
            reservoir.pigment2 = max(reservoir.pigment2 * decay + (avg_p2 - reservoir.pigment2) * pb, vec4<f32>(0.0));
            reservoir.pigment3 = max(reservoir.pigment3 * decay + (avg_p3 - reservoir.pigment3) * pb, vec4<f32>(0.0));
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
