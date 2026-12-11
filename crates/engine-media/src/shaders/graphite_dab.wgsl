// Observational Dry Graphite (2H / 2B / 6B) & Kneaded Eraser compute pass
// following Sousa & Buchanan (1999/2000) over the shared R16Unorm cotton heightfield.
// Writes EXCLUSIVELY to sparse `graphite RG16F` (`[density, burnish]`), leaving all
// watercolor channels (`fluid_full`, `wet_conc`, `settled_conc`, `dry_RT`) 100% untouched.
// `apply_mask_dab` (ADR-0009) likewise writes ONLY the sparse masking-fluid `R8` channel.

struct GraphiteDabUniform {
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

    recipe0: vec4<f32>,
    recipe1: vec4<f32>,
    recipe2: vec4<f32>,
    recipe3: vec4<f32>,

    // Per-brush dynamics: [opacity/body, flow, granulation_boost, 0.0]
    dynamics: vec4<f32>,
    // Inclusive canvas-pixel bounding box `[min_x, min_y, max_x, max_y]` for bbox-restricted dispatch.
    bbox: vec4<u32>,
};

@group(0) @binding(0) var<uniform> sim: SimUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;
@group(0) @binding(2) var<uniform> dab_u: GraphiteDabUniform;

@group(0) @binding(3) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(4) var<storage, read> dab_tiles: array<u32>;
@group(0) @binding(5) var<storage, read_write> graphite: array<u32>;

@group(0) @binding(6) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(7) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(8) var paper_sampler: sampler;
@group(0) @binding(9) var paper_macro_tex: texture_2d<f32>;
// Masking-fluid reserve (`R8x4` packed, ADR-0009), written only by `apply_mask_dab`.
@group(0) @binding(10) var<storage, read_write> mask_buf: array<u32>;

@compute @workgroup_size(8, 8, 1)
fn apply_graphite_dab(@builtin(global_invocation_id) gid: vec3<u32>) {
    let px_u = dab_u.bbox.x + gid.x;
    let py_u = dab_u.bbox.y + gid.y;
    if (px_u > dab_u.bbox.z || py_u > dab_u.bbox.w || px_u >= sim.canvas_w || py_u >= sim.canvas_h) {
        return;
    }
    let tx = px_u / TILE_SIZE;
    let ty = py_u / TILE_SIZE;
    let lx = px_u % TILE_SIZE;
    let ly = py_u % TILE_SIZE;
    let tile_idx = ty * sim.grid_w + tx;

    let entry = tile_table[tile_idx];
    if (entry.graphite_slot == UNALLOCATED_SLOT) {
        return;
    }

    let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
    let delta = px - dab_u.pos;
    let r_maj = max(dab_u.radius_major, 1.2);
    let r_min = max(dab_u.radius_minor, 1.2);

    let ca = cos(dab_u.angle_rad);
    let sa = sin(dab_u.angle_rad);
    let local_x = (delta.x * ca + delta.y * sa) / r_maj;
    let local_y = (-delta.x * sa + delta.y * ca) / r_min;
    let dist = length(vec2<f32>(local_x, local_y));
    let is_charcoal = (dab_u.flags & DAB_FLAG_CHARCOAL) != 0u || dab_u.tool_kind == TOOL_WILLOW_CHARCOAL;
    let max_dist = select(1.15, 1.26, is_charcoal);
    if (dist > max_dist) {
        return;
    }

    let paper = sample_paper_support_baked(px, support_u, paper_height_tex, paper_aux_tex, paper_macro_tex, paper_sampler);
    let paper_h = paper.x;
    let micro_rough = paper.z;

    let g_idx = graphite_tile_u32_idx(entry.graphite_slot, lx, ly);
    let g_cur = max(unpack_rg16f(graphite[g_idx]), vec2<f32>(0.0));
    var density = g_cur.x;
    var burnish = clamp(g_cur.y, 0.0, 1.0);

    let pressure = clamp(dab_u.pressure, 0.02, 1.0);
    let dyn_opacity = clamp(dab_u.dynamics.x, 0.05, 1.0);
    let dyn_flow = clamp(dab_u.dynamics.y, 0.10, 1.0);
    let dyn_gran_boost = clamp(dab_u.dynamics.z, 0.0, 1.0);
    let is_eraser = (dab_u.flags & DAB_FLAG_ERASE_GRAPHITE) != 0u || dab_u.tool_kind == TOOL_KNEADED_ERASER;

    if (is_eraser) {
        // Tactile soft kneaded rubber eraser:
        // - Normal pressure (`pressure <= 0.85`): gentle Gaussian press-lift (~18-26% per dab),
        //   lifting graphite preferentially off raised cotton crests first, building smoothly across
        //   passes, and gently lifting highlights on a single stationary "dab lift" tap.
        // - High-pressure `"pinch lift"` (`pressure > 0.85`): smoothly tightens the eraser core and
        //   ramps lift cleanly up to ~82-90% for crisp specular highlights on graphite/charcoal!
        let pinch = smoothstep(0.84, 0.98, pressure);
        let core_falloff = mix(2.6, 3.35, pinch);
        let outer_cut = mix(1.16, 1.02, pinch);
        let inner_cut = mix(0.88, 0.72, pinch);
        let gauss = exp(-dist * dist * core_falloff) * smoothstep(outer_cut, inner_cut, dist);
        if (gauss <= 0.002) {
            return;
        }
        let crest_reach = mix(mix(0.32 + 0.68 * paper_h, 0.92, pressure), 1.0, pinch);
        let base_lift_rate = 0.18 + 0.14 * pressure;
        let eff_lift_rate = mix(base_lift_rate, 0.88, pinch) * dyn_opacity * dyn_flow;
        let max_lift = mix(0.32, 0.90, pinch);
        let lift_frac = clamp(gauss * eff_lift_rate * crest_reach, 0.0, max_lift);
        let floor_lift = mix(0.030, 0.14, pinch) * gauss * (0.45 + 0.55 * pressure) * crest_reach * dyn_opacity;
        density = max(density * (1.0 - lift_frac) - floor_lift, 0.0);
        burnish = max(burnish * (1.0 - lift_frac * mix(0.60, 0.88, pinch)), 0.0);
        graphite[g_idx] = pack_rg16f(vec2<f32>(density, burnish));
        return;
    }

    // Lead-grade & charcoal observational physics (Sousa & Buchanan 1999/2000):
    // 2H = high clay / hard fine crest bite; 2B = balanced expressive;
    // 6B = rich velvety + high satin burnish; WillowCharcoal = ultra-matte deep carbon + powdery dust!
    var max_density = 1.95;
    var crest_lo = 0.44;
    var crest_hi = 0.14;
    var deposit_rate = 0.36;
    var burnish_gain = max(dab_u.tool_param, 0.08);
    var tip_sharpness = 0.42;

    if (is_charcoal) {
        max_density = 4.2;
        crest_lo = 0.36;
        crest_hi = 0.03;
        deposit_rate = 0.68;
        burnish_gain = 0.0;
        tip_sharpness = 0.20;
    } else if (dab_u.tool_kind == TOOL_GRAPHITE_2H) {
        max_density = 0.95;
        crest_lo = 0.58;
        crest_hi = 0.28;
        deposit_rate = 0.22;
        burnish_gain = 0.09;
        tip_sharpness = 0.62;
    } else if (dab_u.tool_kind == TOOL_GRAPHITE_6B) {
        max_density = 3.45;
        crest_lo = 0.30;
        crest_hi = 0.04;
        deposit_rate = 0.54;
        burnish_gain = 0.74;
        tip_sharpness = 0.28;
    } else {
        // Graphite2B default
        max_density = 2.05;
        crest_lo = 0.44;
        crest_hi = 0.14;
        deposit_rate = 0.38;
        burnish_gain = 0.32;
        tip_sharpness = 0.45;
    }

    // Tilt side-shading (`altitude < 45°`): broad pencil flank glides gently over paper crowns,
    // revealing luminous cotton valleys between shaded graphite ridges!
    let side_shade = clamp((dab_u.tilt_factor - 0.32) / 0.68, 0.0, 1.0);
    let eff_pressure = pressure * mix(1.0, 0.62, side_shade);

    // Subtle organic graphite-grain micro-striations along pencil lead contact.
    let grain_n = value_noise_2d(
        vec2<f32>(local_x * 3.5 + dab_u.bristle_seed * 4.1, local_y * 7.5 + dab_u.bristle_seed * 2.3),
        sim.paper_seed ^ 0x5A17u,
    );
    let edge_soft = mix(0.24, tip_sharpness, 1.0 - side_shade * 0.65);
    var core_mask = smoothstep(1.02 + (grain_n - 0.5) * 0.14, edge_soft, dist);

    // Willow Charcoal: rich dusty powdery outer charcoal scatter & stronger fibrous cotton bite!
    var dust_add = 0.0;
    if (is_charcoal) {
        let dust_lo = value_noise_2d(px * 0.17 + vec2<f32>(dab_u.bristle_seed * 2.7, 5.1), sim.paper_seed ^ 0xB31Du);
        let dust_hi = value_noise_2d(px * 0.54 + vec2<f32>(19.3, dab_u.bristle_seed * 4.9), sim.paper_seed ^ 0x62E9u);
        let dust_grain = dust_lo * 0.48 + dust_hi * 0.52;
        let dust_ring = smoothstep(1.25, 0.62, dist) * smoothstep(0.45, 0.88, dist + 0.15 * dust_lo);
        let powdery_speckle = pow(clamp(dust_grain, 0.0, 1.0), 2.1) * dust_ring * (0.35 + 0.65 * paper_h);
        core_mask = smoothstep(1.04 + (dust_lo - 0.5) * 0.24, edge_soft, dist) * (0.72 + 0.28 * dust_hi);
        dust_add = powdery_speckle * 0.48 * (0.45 + 0.55 * eff_pressure);
    }

    if (core_mask <= 0.001 && dust_add <= 0.001) {
        return;
    }

    // Tooth-compaction feedback: burnishing (`bruñido`) flattens paper crests slightly so
    // subsequent heavy 6B passes fill micro-valleys smoothly and build satin graphite sheen!
    let compacted_h = mix(paper_h, 0.74, burnish * 0.58);
    let tooth_thresh = mix(crest_lo, crest_hi, eff_pressure) + side_shade * 0.14 + dyn_gran_boost * 0.10;
    let rough_amp = select(0.12, 0.22, is_charcoal);
    let grain_bite = smoothstep(
        tooth_thresh - 0.10,
        tooth_thresh + 0.16,
        compacted_h + (micro_rough - 0.5) * rough_amp + (grain_n - 0.5) * 0.12,
    );

    // Paper-cavity saturation prevents unnatural digital over-blackening while allowing rich 6B/Charcoal darks.
    let eff_max_density = max_density * (0.25 + 0.75 * dyn_opacity);
    let capacity_rem = clamp(1.0 - density / max(eff_max_density, 0.05), 0.04, 1.0);
    let dep = (deposit_rate * core_mask * grain_bite * (0.28 + 0.72 * eff_pressure) + dust_add) * capacity_rem * dyn_flow;
    density = clamp(density + dep, 0.0, eff_max_density);

    if (is_charcoal) {
        // Pure matte willow carbon: zero metallic graphite burnish (gently dulls any underlying sheen).
        burnish = max(burnish * (1.0 - core_mask * 0.35), 0.0);
    } else {
        // Burnishing builds fastest on high pressure & high graphite load (6B), flattening crests.
        let burnish_drive = dep * burnish_gain * smoothstep(0.28, 0.88, pressure) * (0.45 + 0.55 * compacted_h);
        burnish = clamp(burnish + burnish_drive * 0.72, 0.0, 1.0);
    }

    graphite[g_idx] = pack_rg16f(vec2<f32>(density, burnish));
}

// Masking fluid (`MaskingFluid`) & rubber pickup (`MaskRemover`) dab, ADR-0009.
// Each invocation owns ONE packed `u32` word (4 horizontally adjacent pixels of the same tile), so
// neighboring invocations never race on a shared word. `gid.x` walks 4-pixel groups starting at the
// 4-aligned left edge of the dab bbox.
@compute @workgroup_size(8, 8, 1)
fn apply_mask_dab(@builtin(global_invocation_id) gid: vec3<u32>) {
    let px0 = (dab_u.bbox.x & ~3u) + gid.x * 4u;
    let py_u = dab_u.bbox.y + gid.y;
    if (px0 > dab_u.bbox.z || py_u > dab_u.bbox.w || px0 >= sim.canvas_w || py_u >= sim.canvas_h) {
        return;
    }
    let tx = px0 / TILE_SIZE;
    let ty = py_u / TILE_SIZE;
    let lx0 = px0 % TILE_SIZE;
    let ly = py_u % TILE_SIZE;
    let entry = tile_table[ty * sim.grid_w + tx];
    if (entry.mask_slot == UNALLOCATED_SLOT) {
        return;
    }

    let is_remove = (dab_u.flags & DAB_FLAG_MASK_REMOVE) != 0u || dab_u.tool_kind == TOOL_MASK_REMOVER;
    let r_maj = max(dab_u.radius_major, 1.0);
    let r_min = max(dab_u.radius_minor, 1.0);
    let ca = cos(dab_u.angle_rad);
    let sa = sin(dab_u.angle_rad);
    let pressure = clamp(dab_u.pressure, 0.02, 1.0);
    let dyn_flow = clamp(dab_u.dynamics.y, 0.10, 1.0);

    let w_idx = mask_tile_word_idx(entry.mask_slot, lx0, ly);
    let word = mask_buf[w_idx];
    var out_word = 0u;
    for (var i = 0u; i < 4u; i += 1u) {
        let px_u = px0 + i;
        let cur = f32((word >> (i * 8u)) & 0xFFu) * (1.0 / 255.0);
        var next = cur;
        if (px_u < sim.canvas_w) {
            let px = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);
            let delta = px - dab_u.pos;
            let local_x = (delta.x * ca + delta.y * sa) / r_maj;
            let local_y = (-delta.x * sa + delta.y * ca) / r_min;
            let dist = length(vec2<f32>(local_x, local_y));
            if (is_remove) {
                // Rubbing lifts the dried latex film in a few passes; a firm press clears it at once.
                let rub = smoothstep(1.08, 0.55, dist) * mix(0.55, 1.0, pressure) * dyn_flow;
                next = cur * (1.0 - clamp(rub, 0.0, 1.0));
                if (next < 0.03) {
                    next = 0.0;
                }
            } else {
                // Liquid latex dries into a continuous film with a crisp, slightly soft rim.
                let film = smoothstep(1.0, 0.80, dist);
                next = max(cur, film);
            }
        }
        let q = u32(clamp(round(next * 255.0), 0.0, 255.0));
        out_word |= q << (i * 8u);
    }
    mask_buf[w_idx] = out_word;
}
