// Live 16-Slot GPU Brush Reservoir + All 13 Wet Physical Studio Brushes:
// Round, WaterBrush, AbsorbentSponge (cellular sea-sponge pores), Mop, Flat Chisel, Liner,
// Filbert (almond), Fan (8 separated bristle tufts), DryBristle (coarse crest rake),
// Splatter (organic splash droplets), GouacheOpaque (creamy high-body cover),
// SumiCalligraphy (fast flying-white feibai split), DipPenInk (razor steel nib) + pre-wet support.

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

    // Per-brush dynamics: [opacity/body, flow, granulation_boost, 0.0]
    dynamics: vec4<f32>,
    // Inclusive canvas-pixel bounding box `[min_x, min_y, max_x, max_y]` for bbox-restricted dispatch.
    bbox: vec4<u32>,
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
@group(0) @binding(5) var<storage, read_write> reservoir: BrushReservoirGpu;
@group(0) @binding(6) var<storage, read_write> fluid_full: array<u32>;
@group(0) @binding(7) var<storage, read_write> fluid_half: array<u32>;

@group(0) @binding(8) var<storage, read_write> wet_conc0: array<u32>;
@group(0) @binding(9) var<storage, read_write> wet_conc1: array<u32>;
@group(0) @binding(10) var<storage, read_write> wet_conc2: array<u32>;
@group(0) @binding(11) var<storage, read_write> wet_conc3: array<u32>;

@group(0) @binding(12) var<storage, read_write> settled_conc0: array<u32>;
@group(0) @binding(13) var<storage, read_write> settled_conc1: array<u32>;
@group(0) @binding(14) var<storage, read_write> settled_conc2: array<u32>;
@group(0) @binding(15) var<storage, read_write> settled_conc3: array<u32>;

@group(0) @binding(16) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(17) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(18) var paper_sampler: sampler;
@group(0) @binding(19) var<storage, read_write> fluid_water_f32: array<vec2<f32>>;
@group(0) @binding(20) var paper_macro_tex: texture_2d<f32>;
// Masking-fluid reserve (`R8x4` packed, ADR-0009): sealed pixels take neither water nor pigment.
@group(0) @binding(21) var<storage, read> mask_buf: array<u32>;

struct FanTuft {
    tc_sway: f32,
    arch_off: f32,
    hw: f32,
    sub_hw: f32,
    tuft_len: f32,
    sub_freq: f32,
    phase_off: f32,
    tuft_wet: f32,
    h_load_off: f32,
    tuft_wet_clamped: f32,
    load_mul: f32,
};

var<workgroup> sh_fan_tufts: array<FanTuft, 11>;
var<workgroup> wg_touched: atomic<u32>;
var<workgroup> wg_pickup_w: atomic<u32>;
var<workgroup> wg_pickup_p: array<atomic<u32>, 16>;

fn is_mask_sealed(entry: TileEntry, lx: u32, ly: u32) -> bool {
    if ((sim.drying_mode & SIM_FLAG_HAS_MASK) == 0u || entry.mask_slot == UNALLOCATED_SLOT) {
        return false;
    }
    return unpack_mask_byte(mask_buf[mask_tile_word_idx(entry.mask_slot, lx, ly)], lx) >= MASK_SEAL_THRESHOLD;
}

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

fn lerp_angle(a: f32, b: f32, t: f32) -> f32 {
    let diff = (b - a) - 6.2831853 * floor(((b - a) + 3.14159265) / 6.2831853);
    return a + diff * t;
}

fn total_reservoir_pigment() -> f32 {
    let p0 = reservoir.pigment0;
    let p1 = reservoir.pigment1;
    let p2 = reservoir.pigment2;
    let p3 = reservoir.pigment3;
    return (p0.x + p0.y + p0.z + p0.w)
         + (p1.x + p1.y + p1.z + p1.w)
         + (p2.x + p2.y + p2.z + p2.w)
         + (p3.x + p3.y + p3.z + p3.w);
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
fn apply_dab_tiles(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
) {
    let tid = lid.y * 8u + lid.x;
    let is_flat = (dab_u.flags & DAB_FLAG_CHISEL_FLAT) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_FLAT;
    let is_mop = dab_u.tool_kind == TOOL_WATERCOLOR_MOP;
    let is_liner = dab_u.tool_kind == TOOL_WATERCOLOR_LINER;
    let is_filbert = (dab_u.flags & DAB_FLAG_FILBERT) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_FILBERT;
    let is_fan = (dab_u.flags & DAB_FLAG_FAN_BRISTLES) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_FAN;
    let is_dry_bristle = (dab_u.flags & DAB_FLAG_DRY_BRISTLE) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_DRY_BRISTLE;
    let is_splatter = (dab_u.flags & DAB_FLAG_SPLATTER) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_SPLATTER;
    let is_gouache = (dab_u.flags & DAB_FLAG_GOUACHE_BODY) != 0u || dab_u.tool_kind == TOOL_GOUACHE_OPAQUE;
    let is_sumi = (dab_u.flags & DAB_FLAG_SUMI_INK) != 0u || dab_u.tool_kind == TOOL_SUMI_CALLIGRAPHY;
    let is_dip_pen = (dab_u.flags & DAB_FLAG_DIP_PEN) != 0u || dab_u.tool_kind == TOOL_DIP_PEN_INK;
    let is_lifting = (dab_u.flags & DAB_FLAG_LIFTING) != 0u || dab_u.tool_kind == TOOL_ABSORBENT_SPONGE;

    // Initialize workgroup pickup reduction accumulators (skipped on lifting sponge) and
    // precompute the 11 dab-uniform WatercolorFan bristle tufts ONCE per workgroup (64x fewer hashes!).
    if (!is_lifting) {
        if (tid == 0u) {
            atomicStore(&wg_touched, 0u);
            atomicStore(&wg_pickup_w, 0u);
        }
        if (tid < 16u) {
            atomicStore(&wg_pickup_p[tid], 0u);
        }
    }
    if (is_fan && tid < 11u) {
        let splay = 0.84 + 0.22 * dab_u.pressure;
        let tf = f32(tid);
        let base_cx = -0.86 + tf * 0.172;
        let h_pos = hash21(vec2<f32>(tf * 1.73, 11.3), sim.paper_seed ^ 0x4F21u) - 0.5;
        let h_w = hash21(vec2<f32>(tf * 2.37, 23.9), sim.paper_seed ^ 0x2B95u);
        let h_len = hash21(vec2<f32>(tf * 3.19, 41.1), sim.paper_seed ^ 0x8E37u);
        let h_dry = hash21(vec2<f32>(tf * 2.91, 37.7), sim.paper_seed ^ 0x7A4Du);
        let h_load = hash21(vec2<f32>(tf * 4.13, 59.3), sim.paper_seed ^ 0xC19Du);

        let tc = (base_cx + h_pos * 0.145) * splay;
        let sway = (value_noise_2d(vec2<f32>(tf * 2.7, dab_u.bristle_seed * 0.22), sim.paper_seed ^ 0x91B3u) - 0.5) * 0.068;
        let edge_ness = clamp(abs(tc), 0.0, 1.0);
        let dry_thresh = 0.08 + 0.44 * edge_ness * edge_ness + 0.18 * h_dry;
        let tuft_wet = smoothstep(dry_thresh - 0.14, dry_thresh + 0.26, reservoir.water);
        let tuft_hw = (0.35 + 0.40 * h_w) * 0.105 * (0.82 + 0.28 * dab_u.pressure) * mix(0.36, 1.0, tuft_wet);
        let tuft_len = max((0.68 + 0.38 * h_len) * (1.0 - 0.22 * edge_ness * edge_ness), 0.25);

        sh_fan_tufts[tid] = FanTuft(
            tc + sway,
            0.28 * tc * tc - 0.11,
            max(tuft_hw, 0.010),
            max(tuft_hw, 0.016),
            tuft_len,
            4.6 + 4.2 * h_w,
            h_dry * 6.2831853,
            tuft_wet,
            (h_load - 0.5) * 0.14,
            clamp(tuft_wet * 1.10, 0.0, 1.0),
            (0.58 + 0.42 * h_load) * (0.38 + 0.62 * tuft_wet),
        );
    }
    workgroupBarrier();

    // Per-pixel dab evaluation (NO early `return` before the trailing workgroup reduction barrier!).
    let px_u = dab_u.bbox.x + gid.x;
    let py_u = dab_u.bbox.y + gid.y;
    let in_bounds = px_u <= dab_u.bbox.z && py_u <= dab_u.bbox.w && px_u < sim.canvas_w && py_u < sim.canvas_h;
    if (in_bounds) {
        let tx = px_u / TILE_SIZE;
        let ty = py_u / TILE_SIZE;
        let lx = px_u % TILE_SIZE;
        let ly = py_u % TILE_SIZE;
        let tile_idx = ty * sim.grid_w + tx;
        let entry = tile_table[tile_idx];

        // Dried masking fluid seals the paper: no water, no pigment, no lifting underneath it.
        if (entry.fluid_full_slot != UNALLOCATED_SLOT && !is_mask_sealed(entry, lx, ly)) {
            let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
            let delta = px - dab_u.pos;
            let min_rad = select(1.5, 0.85, is_dip_pen);
            let r_maj = max(dab_u.radius_major, min_rad);
            let r_min = max(dab_u.radius_minor, min_rad);

            // Circular-safe brush axis orientation (zero angle-wrap jumps across -pi / +pi).
            let speed = length(dab_u.vel);
            let vel_angle = atan2(dab_u.vel.y, dab_u.vel.x);
            var axis_angle = dab_u.angle_rad;
            if (is_fan || is_dry_bristle) {
                if (speed > 8.0) {
                    let perp_vel = vel_angle + 1.5707963;
                    let tilt_follow = clamp((dab_u.tilt_factor - 0.28) / 0.45, 0.0, 1.0);
                    axis_angle = lerp_angle(perp_vel, dab_u.angle_rad, tilt_follow);
                } else {
                    axis_angle = dab_u.angle_rad;
                }
            } else if (is_filbert) {
                let tilt_follow = clamp((dab_u.tilt_factor - 0.05) / 0.15, 0.0, 1.0);
                let upright_axis = select(dab_u.angle_rad, lerp_angle(dab_u.angle_rad, vel_angle, clamp((speed - 12.0) / 100.0, 0.0, 0.88)), speed > 12.0) + 0.48;
                axis_angle = lerp_angle(upright_axis, dab_u.angle_rad, tilt_follow);
            } else if (!is_flat && speed > 12.0) {
                let vel_weight = clamp((speed - 12.0) / 100.0, 0.0, 0.88) * (1.0 - smoothstep(0.10, 0.35, dab_u.tilt_factor));
                axis_angle = lerp_angle(dab_u.angle_rad, vel_angle, vel_weight);
            }

            let ca = cos(axis_angle);
            let sa = sin(axis_angle);
            let local_x = (delta.x * ca + delta.y * sa) / r_maj;
            let local_y = (-delta.x * sa + delta.y * ca) / r_min;

            // Tool-specific analytic distance field:
            var dist = length(vec2<f32>(local_x, local_y));
            if (is_flat) {
                let box_q = abs(vec2<f32>(local_x, local_y)) - vec2<f32>(0.84, 0.74);
                let box_sdf = length(max(box_q, vec2<f32>(0.0))) + min(max(box_q.x, box_q.y), 0.0);
                dist = 1.0 + box_sdf * 1.35;
            } else if (is_filbert) {
                let fx = abs(local_x);
                let fy = abs(local_y);
                dist = pow(pow(fx, 2.1) + pow(fy, 2.4), 1.0 / 2.25);
            } else if (is_fan || is_dry_bristle) {
                let y_curve = select(local_y, local_y + 0.30 * local_x * local_x - 0.12, is_fan);
                dist = max(abs(local_x), abs(y_curve));
            }

            if (dist <= 1.24) {
                // AbsorbentSponge does not depend on paper height/absorbency: skip 4 texture fetches!
                var paper_h = 0.5;
                var paper_abs = 0.5;
                if (!is_lifting) {
                    let paper = sample_paper_support_baked(px, support_u, paper_height_tex, paper_aux_tex, paper_macro_tex, paper_sampler);
                    paper_h = paper.x;
                    paper_abs = paper.y;
                }

                // Organic natural-hair bristle profile aligned along the stroke direction (only for tools that use it).
                let seed_phase = fract(dab_u.bristle_seed * 7.31) * 6.2831853;
                var bristle_noise = 0.5;
                var bristle_wave = 0.5;
                if (!is_lifting && !is_gouache) {
                    let bristle_axis = select(local_y, local_x * 1.45, is_flat || is_fan || is_dry_bristle);
                    let bristle_coord = bristle_axis * (6.0 + 4.5 * dab_u.tilt_factor) + dab_u.bristle_seed * 0.43;
                    bristle_noise = value_noise_2d(
                        vec2<f32>(local_x * 2.2 + dab_u.bristle_seed * 1.9, bristle_coord),
                        sim.paper_seed ^ 0x33A7u,
                    );
                    bristle_wave = 0.5 + 0.5 * sin(bristle_coord * 5.2 + bristle_noise * 3.4 + seed_phase * 0.35);
                }

                var r_eff = dist;
                if (!is_lifting && !is_fan && !is_dry_bristle) {
                    var edge_jag_amp = 0.16;
                    if (is_liner || is_flat) {
                        edge_jag_amp = 0.08;
                    } else if (is_dip_pen) {
                        edge_jag_amp = 0.04;
                    } else if (is_gouache) {
                        edge_jag_amp = 0.09;
                    } else if (is_splatter) {
                        edge_jag_amp = 0.14;
                    }
                    let edge_jag = (value_noise_2d(
                        vec2<f32>(atan2(local_y, local_x) * 3.8 + seed_phase * 0.2, dab_u.bristle_seed * 1.3),
                        sim.paper_seed ^ 0x9E41u,
                    ) - 0.5) * edge_jag_amp;

                    var tooth_jag_scale = 0.19;
                    if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
                        tooth_jag_scale = 0.28;
                    } else if (is_mop) {
                        tooth_jag_scale = 0.24;
                    } else if (is_filbert) {
                        tooth_jag_scale = 0.18;
                    } else if (is_liner) {
                        tooth_jag_scale = 0.07;
                    } else if (is_flat) {
                        tooth_jag_scale = 0.09;
                    } else if (is_gouache) {
                        tooth_jag_scale = 0.11;
                    } else if (is_dip_pen) {
                        tooth_jag_scale = 0.06;
                    } else if (is_sumi) {
                        tooth_jag_scale = 0.12;
                    } else if (is_splatter) {
                        tooth_jag_scale = 0.11;
                    }
                    let paper_edge_jag = (paper_h - 0.5) * tooth_jag_scale;
                    r_eff = dist + edge_jag * (0.45 + 0.55 * (1.0 - reservoir.water)) + paper_edge_jag;
                }

                var g_ridge_n = 0.5;
                var g_ridges = 1.0;
                if (is_gouache) {
                    g_ridge_n = value_noise_2d(
                        vec2<f32>(local_y * 9.5 + 3.1, 1.7),
                        sim.paper_seed ^ 0x6D23u,
                    );
                    let g_ridge_along = value_noise_2d(
                        vec2<f32>(local_y * 5.0 + 1.3, dab_u.bristle_seed * 0.12),
                        sim.paper_seed ^ 0x92A5u,
                    );
                    let g_ridge_lo = 0.5 + 0.5 * sin(local_y * 24.0 + g_ridge_n * 4.4);
                    let g_ridge_hi = 0.5 + 0.5 * sin(local_y * 52.0 + g_ridge_n * 5.8 + g_ridge_along * 1.1);
                    g_ridges = 0.68 + 0.52 * (g_ridge_lo * 0.60 + g_ridge_hi * 0.40);
                }

                let sumi_vel_dry = select(0.0, smoothstep(200.0, 560.0, speed), is_sumi);

                var tip_mask = 0.0;
                if (is_lifting) {
                    let sp_macro = value_noise_2d(
                        px * 0.068 + vec2<f32>(dab_u.bristle_seed * 0.55, dab_u.bristle_seed * 0.35),
                        sim.paper_seed ^ 0x4C19u,
                    );
                    let sp_mid = value_noise_2d(px * 0.19 + vec2<f32>(11.3, 7.7), sim.paper_seed ^ 0xA83Du);
                    let sp_fine = value_noise_2d(px * 0.44 + vec2<f32>(3.1, 19.4), sim.paper_seed ^ 0x71F3u);
                    let pore_field = sp_macro * 0.44 + sp_mid * 0.40 + sp_fine * 0.16;
                    let sponge_pores = smoothstep(0.32, 0.66, pore_field);
                    let sponge_clusters = smoothstep(0.24, 0.58, sp_macro * 0.65 + sp_mid * 0.35);
                    let organic_env = smoothstep(1.08 + (sp_macro - 0.5) * 0.34, 0.24, dist);
                    tip_mask = organic_env * (0.20 + 0.80 * sponge_pores) * (0.34 + 0.66 * sponge_clusters);
                } else if (is_fan) {
                    // WatercolorFan: read the 11 dab-uniform tufts from workgroup cache!
                    var fan_acc = 0.0;
                    for (var ti = 0u; ti < 11u; ti = ti + 1u) {
                        let tuft = sh_fan_tufts[ti];
                        let rel_x = local_x - tuft.tc_sway;
                        let dx_t = abs(rel_x) / tuft.hw;
                        if (dx_t < 1.30) {
                            let y_arch = local_y + tuft.arch_off;
                            let dy_t = abs(y_arch) / tuft.tuft_len;
                            let lat_prof = smoothstep(1.14, 0.14, dx_t);
                            let len_prof = smoothstep(1.06, 0.22, dy_t);
                            let sub_phase = rel_x / tuft.sub_hw;
                            let sub_hair = 0.5 + 0.5 * sin(sub_phase * tuft.sub_freq + tuft.phase_off + bristle_noise * 1.9);
                            let split_mask = mix(smoothstep(0.34, 0.86, sub_hair), 0.66 + 0.34 * sub_hair, tuft.tuft_wet);
                            let crest_touch = mix(smoothstep(0.36, 0.74, paper_h + tuft.h_load_off), 1.0, tuft.tuft_wet_clamped);
                            let tuft_val = lat_prof * len_prof * split_mask * crest_touch * tuft.load_mul;
                            fan_acc = max(fan_acc, tuft_val);
                        }
                    }
                    let outer_env = smoothstep(1.16, 0.84, abs(local_x));
                    tip_mask = fan_acc * outer_env;
                } else if (is_dry_bristle) {
                    let u_rake = local_x + (dab_u.bristle_seed - 0.5) * 0.025;
                    let rake_macro = value_noise_2d(vec2<f32>(u_rake * 7.2 + 4.3, 2.1), sim.paper_seed ^ 0x5B21u);
                    let rake_strands = 0.5 + 0.5 * sin(u_rake * 36.0 + rake_macro * 4.6);
                    let coarse_mask = smoothstep(0.26, 0.74, rake_macro * 0.52 + rake_strands * 0.48);
                    let rake_env = smoothstep(1.04, 0.54, abs(local_x)) * smoothstep(1.02, 0.36, abs(local_y));
                    tip_mask = rake_env * coarse_mask;
                } else if (is_sumi) {
                    let meniscus_mask = smoothstep(1.04, 0.72, r_eff);
                    let y_warp = local_y + 0.04 * sin(local_y * 9.5);
                    let feibai_n = value_noise_2d(vec2<f32>(y_warp * 6.5 + 1.9, 3.7), sim.paper_seed ^ 0x8E15u);
                    let feibai_wave = 0.5 + 0.5 * sin(y_warp * 24.0 + feibai_n * 4.0);
                    let feibai_split = smoothstep(0.18 + 0.38 * sumi_vel_dry, 0.76, feibai_n * 0.42 + feibai_wave * 0.58);
                    let sumi_bristle = mix(0.92 + 0.08 * bristle_wave, feibai_split, sumi_vel_dry * 0.92);
                    tip_mask = meniscus_mask * sumi_bristle;
                } else {
                    var meniscus_mask = smoothstep(1.06, 0.60, r_eff);
                    if (is_mop) {
                        meniscus_mask = smoothstep(1.10, 0.42, r_eff);
                    } else if (is_filbert) {
                        meniscus_mask = smoothstep(1.06, 0.48, r_eff);
                    } else if (is_flat) {
                        meniscus_mask = smoothstep(1.02, 0.78, r_eff);
                    } else if (is_liner) {
                        meniscus_mask = smoothstep(1.02, 0.76, r_eff);
                    } else if (is_splatter) {
                        meniscus_mask = smoothstep(1.02, 0.74, r_eff);
                    } else if (is_gouache) {
                        meniscus_mask = smoothstep(1.04, 0.72, r_eff);
                    } else if (is_dip_pen) {
                        meniscus_mask = smoothstep(1.01, 0.85, r_eff);
                    }
                    let bristle_strength = select(1.0, 0.40, is_mop || is_dip_pen || is_splatter);
                    var bristle_mod = mix(
                        mix(0.92 + 0.08 * bristle_wave, 0.72 + 0.28 * bristle_wave, 1.0 - smoothstep(0.10, 0.40, reservoir.water)),
                        1.0,
                        1.0 - bristle_strength,
                    );
                    if (is_gouache) {
                        bristle_mod = clamp(0.74 + 0.28 * (g_ridges - 0.68) / 0.52, 0.70, 1.0);
                    }
                    tip_mask = meniscus_mask * bristle_mod;
                }

                if (tip_mask > 0.001) {
                    let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
                    let fw_idx = full_tile_px_idx(entry.fluid_full_slot, lx, ly);
                    let fw_cur = fluid_water_f32[fw_idx];
                    let ff_zw = unpack2x16float(fluid_full[ff_idx + 1u]);

                    var free_w = max(fw_cur.x, 0.0);
                    var cap_w = max(fw_cur.y, 0.0);
                    var wet_m = clamp(ff_zw.x, 0.0, 1.0);
                    let evap_e = clamp(ff_zw.y, 0.0, 1.0);

                    var tool_dep_scale = 1.0;
                    if (is_mop) {
                        tool_dep_scale = 1.15;
                    } else if (is_liner) {
                        tool_dep_scale = 1.28;
                    } else if (is_flat) {
                        tool_dep_scale = 1.12;
                    } else if (is_filbert) {
                        tool_dep_scale = 1.08;
                    } else if (is_fan) {
                        tool_dep_scale = 1.18;
                    } else if (is_dry_bristle) {
                        tool_dep_scale = 1.26;
                    } else if (is_splatter) {
                        tool_dep_scale = 1.24;
                    } else if (is_gouache) {
                        tool_dep_scale = 1.32;
                    } else if (is_sumi) {
                        tool_dep_scale = 1.38;
                    } else if (is_dip_pen) {
                        tool_dep_scale = 1.44;
                    }
                    let dyn_opacity = clamp(dab_u.dynamics.x, 0.05, 1.0);
                    let dyn_flow = clamp(dab_u.dynamics.y, 0.10, 1.0);
                    let dyn_gran_boost = clamp(dab_u.dynamics.z, 0.0, 1.0);

                    let dab_w = 0.28 * tip_mask * (0.45 + 0.55 * dab_u.pressure) * tool_dep_scale * dyn_flow;

                    // Sample wet canvas state sparsely (every 2x2 pixel) into workgroup accumulators
                    // (skipped completely on lifting sponge, cutting global atomic contention 16x!).
                    let do_pickup = !is_lifting && ((lx & 1u) == 0u) && ((ly & 1u) == 0u) && tip_mask > 0.25;
                    if (do_pickup) {
                        atomicAdd(&wg_touched, 1u);
                        atomicAdd(&wg_pickup_w, u32(clamp(free_w, 0.0, 4.0) * 1024.0));
                    }

                    if (is_lifting) {
                        let absorb = clamp(dab_w * 1.60, 0.0, 0.82);
                        free_w = free_w * (1.0 - absorb);
                        cap_w = cap_w * (1.0 - absorb * 0.48);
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
                                let lift_wet = clamp(lift_vec * (dab_w * 1.55), vec4<f32>(0.0), vec4<f32>(0.84));
                                conc = max(conc * (vec4<f32>(1.0) - lift_wet), vec4<f32>(0.0));
                                write_wet_bank(b, w_slot, lx, ly, conc);
                            }
                            if (s_slot != UNALLOCATED_SLOT) {
                                var settled = read_settled_bank(b, s_slot, lx, ly);
                                let lift_settled = clamp(
                                    lift_vec * (dab_w * 0.65 * smoothstep(0.02, 0.25, free_w + cap_w + 0.08)),
                                    vec4<f32>(0.0),
                                    vec4<f32>(0.62),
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
                                atomicAdd(&wg_pickup_p[p_base + 0u], u32(clamp(conc.x, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 1u], u32(clamp(conc.y, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 2u], u32(clamp(conc.z, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 3u], u32(clamp(conc.w, 0.0, 4.0) * 1024.0));
                            }

                            if (w_slot != UNALLOCATED_SLOT && s_slot != UNALLOCATED_SLOT) {
                                let resuspend = settled * clamp(lift_vec * (tip_mask * 0.52), vec4<f32>(0.0), vec4<f32>(0.65));
                                let wet_headroom = max(vec4<f32>(4.5) - conc, vec4<f32>(0.0));
                                let transfer = min(resuspend, wet_headroom);
                                settled = max(settled - transfer, vec4<f32>(0.0));
                                conc = conc + transfer;
                                write_wet_bank(b, w_slot, lx, ly, conc);
                                write_settled_bank(b, s_slot, lx, ly, settled);
                            }
                        }
                    } else if (is_gouache) {
                        let brush_wet = clamp(reservoir.water, 0.04, 1.0);
                        let light_touch_dry = (1.0 - smoothstep(0.30, 0.62, dab_u.pressure)) * 0.42;
                        let gouache_dry = clamp(max(1.0 - smoothstep(0.05, 0.35, brush_wet), light_touch_dry), 0.0, 1.0);
                        let g_crest_thresh = mix(0.0, 0.52 - 0.14 * dab_u.pressure, gouache_dry);
                        let g_crest_contact = mix(
                            1.0,
                            smoothstep(g_crest_thresh - 0.08, g_crest_thresh + 0.10, paper_h + (g_ridge_n - 0.5) * 0.28),
                            gouache_dry,
                        );

                        let target_w = brush_wet * (0.30 + 0.20 * dab_u.pressure);
                        let add_w = max(target_w - free_w * 0.85, 0.0) * dab_w * 0.52 * g_crest_contact;
                        free_w = clamp(free_w + add_w, 0.0, 0.82);
                        cap_w = clamp(cap_w + add_w * 0.16 * paper_abs, 0.0, 0.34);
                        if (free_w + cap_w > 0.015) {
                            wet_m = max(wet_m, smoothstep(0.015, 0.08, free_w + cap_w));
                        }

                        let impasto_rim = smoothstep(0.76, 0.90, dist) * smoothstep(1.03, 0.92, dist);
                        let impasto_boost = 1.0 + 0.22 * impasto_rim * (0.55 + 0.45 * dab_u.pressure);
                        let g_gran_bias = mix(1.0, 0.45 + 1.35 * pow(clamp(1.0 - paper_h, 0.0, 1.0), 1.3), dyn_gran_boost);

                        let gouache_settle = mix(0.62, 0.84, gouache_dry);
                        let load_f = 0.38 + 0.62 * clamp(dab_u.pigment_load, 0.0, 1.0);
                        let cover = clamp(
                            tip_mask * dyn_opacity * (0.62 + 0.34 * dab_u.pressure) * load_f * g_crest_contact * (0.45 + 0.55 * dyn_flow),
                            0.0,
                            0.94,
                        );

                        for (var b = 0u; b < 4u; b = b + 1u) {
                            let w_slot = entry.wet_conc_slots[b];
                            let s_slot = entry.settled_slots[b];
                            if (w_slot == UNALLOCATED_SLOT && s_slot == UNALLOCATED_SLOT) {
                                continue;
                            }
                            let res_p = get_reservoir_bank(b);

                            var conc = read_wet_bank(b, w_slot, lx, ly);
                            var settled = read_settled_bank(b, s_slot, lx, ly);

                            if (do_pickup && w_slot != UNALLOCATED_SLOT) {
                                let p_base = b * 4u;
                                atomicAdd(&wg_pickup_p[p_base + 0u], u32(clamp(conc.x, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 1u], u32(clamp(conc.y, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 2u], u32(clamp(conc.z, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 3u], u32(clamp(conc.w, 0.0, 4.0) * 1024.0));
                            }

                            let target_body = res_p * (1.68 * (0.72 + 0.42 * dab_u.pressure) * g_ridges * impasto_boost * g_gran_bias);
                            let target_wet = target_body * (1.0 - gouache_settle);
                            let target_settled = target_body * gouache_settle;

                            conc = clamp(mix(conc, target_wet, cover), vec4<f32>(0.0), vec4<f32>(4.5));
                            settled = clamp(
                                mix(settled, settled * (1.0 - cover * 0.72) + target_settled, cover),
                                vec4<f32>(0.0),
                                vec4<f32>(4.5),
                            );
                            write_wet_bank(b, w_slot, lx, ly, conc);
                            write_settled_bank(b, s_slot, lx, ly, settled);
                        }
                    } else {
                        let brush_wet = clamp(reservoir.water, 0.0, 1.0);
                        var dry_factor = 1.0 - smoothstep(0.06, 0.34, brush_wet);
                        if (is_dry_bristle) {
                            dry_factor = max(dry_factor, 0.78);
                        } else if (is_fan) {
                            dry_factor = max(dry_factor, 0.36);
                        } else if (is_sumi) {
                            dry_factor = max(dry_factor, sumi_vel_dry * 0.86);
                        } else if (is_dip_pen) {
                            dry_factor = 0.0;
                        }

                        var crest_thresh = mix(0.0, 0.56 - 0.10 * dab_u.pressure, dry_factor);
                        if (is_dry_bristle) {
                            crest_thresh = mix(0.46, 0.57, 1.0 - dab_u.pressure * 0.48);
                        }
                        let bristle_bias = (bristle_wave - 0.5) * select(0.28, 0.34, is_dry_bristle) * dry_factor;
                        let crest_contact = mix(
                            1.0,
                            smoothstep(crest_thresh - 0.07, crest_thresh + 0.10, paper_h + bristle_bias),
                            dry_factor,
                        );
                        let water_contact = crest_contact * smoothstep(0.05, 0.28, brush_wet);

                        var water_scale = 1.0;
                        if (is_mop) {
                            water_scale = 1.20;
                        } else if (is_fan) {
                            water_scale = 0.52;
                        } else if (is_dry_bristle) {
                            water_scale = 0.18;
                        } else if (is_splatter) {
                            water_scale = 1.15;
                        } else if (is_sumi) {
                            water_scale = 0.88 * (1.0 - 0.72 * sumi_vel_dry);
                        } else if (is_dip_pen) {
                            water_scale = 0.26;
                        }

                        let target_w = brush_wet * (0.78 + 0.62 * dab_u.pressure) * water_scale;
                        let add_w = max(target_w - free_w * 0.72, 0.0) * dab_w * 1.35 * water_contact;
                        free_w = clamp(free_w + add_w, 0.0, 2.4);
                        cap_w = clamp(cap_w + add_w * 0.15 * paper_abs, 0.0, 0.65);

                        if (free_w + cap_w > 0.015) {
                            wet_m = max(wet_m, smoothstep(0.015, 0.08, free_w + cap_w));
                        }

                        var settle_ratio = clamp(dry_factor * 0.86, 0.0, 0.90);
                        if (is_dip_pen) {
                            settle_ratio = max(settle_ratio, 0.68);
                        } else if (is_sumi) {
                            settle_ratio = max(settle_ratio, 0.38 + 0.45 * sumi_vel_dry);
                        } else if (is_fan) {
                            settle_ratio = max(settle_ratio, 0.35);
                        }

                        var conc_boost = 1.0;
                        if (is_liner) {
                            conc_boost = 1.18;
                        } else if (is_sumi) {
                            conc_boost = 1.38;
                        } else if (is_dip_pen) {
                            conc_boost = 1.44;
                        } else if (is_dry_bristle) {
                            conc_boost = 1.24;
                        } else if (is_splatter) {
                            conc_boost = 1.16 + 0.18 * smoothstep(0.45, 0.92, dist);
                        }

                        let valley_f = pow(clamp(1.0 - paper_h, 0.0, 1.0), 1.35);
                        let gran_valley_bias = mix(1.0, 0.30 + 1.85 * valley_f, dyn_gran_boost);
                        settle_ratio = clamp(settle_ratio + dyn_gran_boost * 0.28 * valley_f, 0.0, 0.92);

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
                                atomicAdd(&wg_pickup_p[p_base + 0u], u32(clamp(conc.x, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 1u], u32(clamp(conc.y, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 2u], u32(clamp(conc.z, 0.0, 4.0) * 1024.0));
                                atomicAdd(&wg_pickup_p[p_base + 3u], u32(clamp(conc.w, 0.0, 4.0) * 1024.0));
                            }
                            if (res_sum < 1e-5) {
                                continue;
                            }
                            var settled = read_settled_bank(b, s_slot, lx, ly);
                            let target_p = res_p * ((0.68 + 0.48 * dab_u.pressure) * conc_boost * dyn_opacity * gran_valley_bias);
                            let eq_delta = max(target_p - conc * 0.78, vec4<f32>(0.0)) * (dab_w * 1.45);
                            let wet_add = eq_delta + res_p * (dab_w * 0.075 * conc_boost * dyn_opacity * gran_valley_bias);
                            let dry_add = res_p * (dab_w * 0.64 * conc_boost * dyn_opacity * gran_valley_bias * (0.78 + 0.42 * dab_u.pressure));
                            let dep_p = mix(wet_add, dry_add, dry_factor) * crest_contact;

                            conc = clamp(conc + dep_p * (1.0 - settle_ratio), vec4<f32>(0.0), vec4<f32>(4.5));
                            settled = clamp(settled + dep_p * settle_ratio, vec4<f32>(0.0), vec4<f32>(4.5));
                            write_wet_bank(b, w_slot, lx, ly, conc);
                            write_settled_bank(b, s_slot, lx, ly, settled);
                        }
                    }

                    fluid_water_f32[fw_idx] = vec2<f32>(free_w, cap_w);
                    let ff_packed = pack_rgba16f(vec4<f32>(free_w, cap_w, wet_m, evap_e));
                    fluid_full[ff_idx] = ff_packed.x;
                    fluid_full[ff_idx + 1u] = ff_packed.y;

                    if (((lx & 1u) == 0u) && ((ly & 1u) == 0u) && entry.fluid_half_slot != UNALLOCATED_SLOT && !is_lifting && !is_dip_pen) {
                        let hx = lx >> 1u;
                        let hy = ly >> 1u;
                        let fh_idx = half_tile_u32_idx(entry.fluid_half_slot, hx, hy);
                        let fh_cur = unpack_rgba16f(vec2<u32>(fluid_half[fh_idx], fluid_half[fh_idx + 1u]));
                        var u_vel = fh_cur.xy;

                        let brush_wet = clamp(reservoir.water, 0.0, 1.0);
                        if (dab_u.tool_kind == TOOL_WATER_BRUSH) {
                            let r_len = length(delta);
                            if (r_len > 1.0) {
                                let radial = delta / r_len;
                                let ring_profile = smoothstep(0.02, 0.28, dist) * smoothstep(1.18, 0.45, dist);
                                u_vel += radial * (ring_profile * 0.96 * REF_SIM_HZ * sim.backrun_strength * (0.55 + 0.45 * dab_u.pressure));
                            }
                        } else if (is_splatter) {
                            let r_len = length(delta);
                            if (r_len > 0.8) {
                                let radial = delta / r_len;
                                let splash_ring = smoothstep(0.08, 0.45, dist) * smoothstep(1.12, 0.55, dist);
                                u_vel += radial * (splash_ring * 0.38 * REF_SIM_HZ * brush_wet * (0.55 + 0.45 * dab_u.pressure));
                            }
                        } else if (!is_gouache && !is_dry_bristle && brush_wet > 0.22) {
                            let imp_scale = select(0.00055 * REF_SIM_HZ, 0.00025 * REF_SIM_HZ, is_fan);
                            let stroke_imp = clamp(dab_u.vel * imp_scale, vec2<f32>(-0.35 * REF_SIM_HZ), vec2<f32>(0.35 * REF_SIM_HZ));
                            u_vel = mix(u_vel, u_vel + stroke_imp, tip_mask * brush_wet * 0.45);
                        }

                        let max_v = 0.85 * REF_SIM_HZ;
                        let v_len = length(u_vel);
                        if (v_len > max_v) {
                            u_vel = u_vel * (max_v / v_len);
                        }
                        let fh_packed = pack_rgba16f(vec4<f32>(u_vel.x, u_vel.y, fh_cur.z, fh_cur.w));
                        fluid_half[fh_idx] = fh_packed.x;
                        fluid_half[fh_idx + 1u] = fh_packed.y;
                    }
                }
            }
        }
    }

    // Flush per-workgroup pickup sums once into global `BrushReservoirGpu`.
    workgroupBarrier();
    if (!is_lifting) {
        if (tid == 0u) {
            let t = atomicLoad(&wg_touched);
            if (t > 0u) {
                atomicAdd(&reservoir.touched_pixels, t);
                let pw = atomicLoad(&wg_pickup_w);
                if (pw > 0u) {
                    atomicAdd(&reservoir.pickup_water, pw);
                }
            }
        }
        if (tid < 16u) {
            let pp = atomicLoad(&wg_pickup_p[tid]);
            if (pp > 0u) {
                atomicAdd(&reservoir.pickup_p[tid], pp);
            }
        }
    }
}

@compute @workgroup_size(1, 1, 1)
fn reservoir_commit_dab() {
    let px_per_mm = max(support_u.phys_params.x, 0.5);
    let last_pos = vec2<f32>(reservoir.last_pos_x, reservoir.last_pos_y);
    let is_splatter = (dab_u.flags & DAB_FLAG_SPLATTER) != 0u || dab_u.tool_kind == TOOL_WATERCOLOR_SPLATTER;
    var step_mm = length(dab_u.pos - last_pos) / px_per_mm;
    if (is_splatter) {
        // Satellite splatter droplets jump radially across the spray radius without dragging the bristles;
        // cap per-droplet depletion so long splatter flicks stay rich and vibrant!
        step_mm = min(step_mm, 1.4);
    }
    reservoir.last_pos_x = dab_u.pos.x;
    reservoir.last_pos_y = dab_u.pos.y;
    reservoir.stroke_dist_mm += step_mm;

    let is_lifting = (dab_u.flags & DAB_FLAG_LIFTING) != 0u || dab_u.tool_kind == TOOL_ABSORBENT_SPONGE;
    let is_gouache = (dab_u.flags & DAB_FLAG_GOUACHE_BODY) != 0u || dab_u.tool_kind == TOOL_GOUACHE_OPAQUE;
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
            let pickup_atten = select(1.0, 0.32, is_gouache);
            let puddle_blend = clamp(smoothstep(0.25, 0.85, avg_w) * travel_eff * 0.015 * pickup_atten, 0.0, 0.08);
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
    let tile_idx = gid.z;
    if (tile_idx >= dab_u.tile_count) {
        return;
    }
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
    if (is_mask_sealed(entry, lx, ly)) {
        return;
    }

    let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
    let paper = sample_paper_support_baked(px, support_u, paper_height_tex, paper_aux_tex, paper_macro_tex, paper_sampler);

    let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
    let fw_idx = full_tile_px_idx(entry.fluid_full_slot, lx, ly);
    let fw_cur = fluid_water_f32[fw_idx];
    let ff_zw = unpack2x16float(fluid_full[ff_idx + 1u]);

    let amt = clamp(dab_u.wet_amount_override, 0.05, 1.2);
    let local_w = amt * (0.88 + 0.24 * (1.0 - paper.x));
    let new_free = clamp(max(fw_cur.x, local_w * 0.72), 0.0, 2.0);
    let new_cap = clamp(max(fw_cur.y, local_w * 0.38 * paper.y), 0.0, 0.65);
    let new_wet = max(ff_zw.x, smoothstep(0.02, 0.10, new_free + new_cap));

    fluid_water_f32[fw_idx] = vec2<f32>(new_free, new_cap);
    let packed = pack_rgba16f(vec4<f32>(new_free, new_cap, new_wet, ff_zw.y));
    fluid_full[ff_idx] = packed.x;
    fluid_full[ff_idx + 1u] = packed.y;
}
