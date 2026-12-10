// True 3-Level Dirty-Tile Spectral Display P3 Compositor (ADR-0003/0004/0005).
// Composes: bare_paper -> below_cache_RT -> active_layer (graphite RG16F -> dry_RT ->
// settled_conc[0..16] -> wet_conc[0..16], scaled by layer opacity) -> above_cache_RT
// -> Saunderson k2(w) -> 3x8 CIE 1931 2° D65 -> Linear Display P3 + OKLCh gamut map
// + oblique cotton paper raking light + wet meniscus sheen + graphite satin burnish highlight.

struct CompositorUniforms {
    canvas_w: u32,
    canvas_h: u32,
    grid_w: u32,
    grid_h: u32,

    gravity: vec2<f32>,
    render_mode: u32,     // 0 = StudioPaper, 1 = MoistureMap
    paper_seed: u32,

    dirty_count: u32,
    has_below: u32,
    has_above: u32,
    active_blend_mode: u32,

    active_opacity: f32,
    _pad1: f32,
    _pad2: f32,
    _pad3: f32,

    // Preintegrated 3x8 matrix: 8-band reflectance -> Linear Display P3 (CIE 1931 2° D65).
    p3_r_lo: vec4<f32>,
    p3_r_hi: vec4<f32>,
    p3_g_lo: vec4<f32>,
    p3_g_hi: vec4<f32>,
    p3_b_lo: vec4<f32>,
    p3_b_hi: vec4<f32>,
};

@group(0) @binding(0) var<uniform> comp_u: CompositorUniforms;
@group(0) @binding(1) var<uniform> support_u: SupportUniform;
@group(0) @binding(2) var<uniform> pigments: PigmentTable;

@group(0) @binding(3) var<storage, read> tile_table: array<TileEntry>;
@group(0) @binding(4) var<storage, read> dirty_tiles: array<u32>;
@group(0) @binding(5) var<storage, read> fluid_full: array<u32>;

@group(0) @binding(6) var<storage, read> wet_conc0: array<u32>;
@group(0) @binding(7) var<storage, read> wet_conc1: array<u32>;
@group(0) @binding(8) var<storage, read> wet_conc2: array<u32>;
@group(0) @binding(9) var<storage, read> wet_conc3: array<u32>;

@group(0) @binding(10) var<storage, read> settled_conc0: array<u32>;
@group(0) @binding(11) var<storage, read> settled_conc1: array<u32>;
@group(0) @binding(12) var<storage, read> settled_conc2: array<u32>;
@group(0) @binding(13) var<storage, read> settled_conc3: array<u32>;

@group(0) @binding(14) var<storage, read> dry_rt_slab0: array<u32>;
@group(0) @binding(15) var<storage, read> dry_rt_slab1: array<u32>;
@group(0) @binding(16) var<storage, read> dry_rt_slab2: array<u32>;
@group(0) @binding(17) var<storage, read> dry_rt_slab3: array<u32>;

@group(0) @binding(18) var<storage, read> graphite: array<u32>;

@group(0) @binding(19) var paper_height_tex: texture_2d<f32>;
@group(0) @binding(20) var paper_aux_tex: texture_2d<f32>;
@group(0) @binding(21) var paper_sampler: sampler;
@group(0) @binding(22) var below_cache_tex: texture_2d_array<f32>;
@group(0) @binding(23) var above_cache_tex: texture_2d_array<f32>;
@group(0) @binding(24) var out_composite: texture_storage_2d<rgba16float, write>;

fn read_dry_rt_ro(slab_idx: u32, base: u32) -> SpectralPair8 {
    var w0 = 0u; var w1 = 0u; var w2 = 0u; var w3 = 0u;
    var w4 = 0u; var w5 = 0u; var w6 = 0u; var w7 = 0u;
    if (slab_idx == 0u) {
        w0 = dry_rt_slab0[base + 0u]; w1 = dry_rt_slab0[base + 1u];
        w2 = dry_rt_slab0[base + 2u]; w3 = dry_rt_slab0[base + 3u];
        w4 = dry_rt_slab0[base + 4u]; w5 = dry_rt_slab0[base + 5u];
        w6 = dry_rt_slab0[base + 6u]; w7 = dry_rt_slab0[base + 7u];
    } else if (slab_idx == 1u) {
        w0 = dry_rt_slab1[base + 0u]; w1 = dry_rt_slab1[base + 1u];
        w2 = dry_rt_slab1[base + 2u]; w3 = dry_rt_slab1[base + 3u];
        w4 = dry_rt_slab1[base + 4u]; w5 = dry_rt_slab1[base + 5u];
        w6 = dry_rt_slab1[base + 6u]; w7 = dry_rt_slab1[base + 7u];
    } else if (slab_idx == 2u) {
        w0 = dry_rt_slab2[base + 0u]; w1 = dry_rt_slab2[base + 1u];
        w2 = dry_rt_slab2[base + 2u]; w3 = dry_rt_slab2[base + 3u];
        w4 = dry_rt_slab2[base + 4u]; w5 = dry_rt_slab2[base + 5u];
        w6 = dry_rt_slab2[base + 6u]; w7 = dry_rt_slab2[base + 7u];
    } else {
        w0 = dry_rt_slab3[base + 0u]; w1 = dry_rt_slab3[base + 1u];
        w2 = dry_rt_slab3[base + 2u]; w3 = dry_rt_slab3[base + 3u];
        w4 = dry_rt_slab3[base + 4u]; w5 = dry_rt_slab3[base + 5u];
        w6 = dry_rt_slab3[base + 6u]; w7 = dry_rt_slab3[base + 7u];
    }
    return SpectralPair8(
        unpack_rgba16f(vec2<u32>(w0, w1)),
        unpack_rgba16f(vec2<u32>(w2, w3)),
        unpack_rgba16f(vec2<u32>(w4, w5)),
        unpack_rgba16f(vec2<u32>(w6, w7)),
    );
}

fn read_wet_ro(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    if (bank == 0u) { return max(unpack_rgba16f(vec2<u32>(wet_conc0[idx], wet_conc0[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 1u) { return max(unpack_rgba16f(vec2<u32>(wet_conc1[idx], wet_conc1[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 2u) { return max(unpack_rgba16f(vec2<u32>(wet_conc2[idx], wet_conc2[idx + 1u])), vec4<f32>(0.0)); }
    return max(unpack_rgba16f(vec2<u32>(wet_conc3[idx], wet_conc3[idx + 1u])), vec4<f32>(0.0));
}

fn read_settled_ro(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    if (bank == 0u) { return max(unpack_rgba16f(vec2<u32>(settled_conc0[idx], settled_conc0[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 1u) { return max(unpack_rgba16f(vec2<u32>(settled_conc1[idx], settled_conc1[idx + 1u])), vec4<f32>(0.0)); }
    if (bank == 2u) { return max(unpack_rgba16f(vec2<u32>(settled_conc2[idx], settled_conc2[idx + 1u])), vec4<f32>(0.0)); }
    return max(unpack_rgba16f(vec2<u32>(settled_conc3[idx], settled_conc3[idx + 1u])), vec4<f32>(0.0));
}

fn read_free_water_neighbor(px: i32, py: i32) -> f32 {
    if (px < 0 || py < 0 || px >= i32(comp_u.canvas_w) || py >= i32(comp_u.canvas_h)) {
        return 0.0;
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let entry = tile_table[ty * comp_u.grid_w + tx];
    if (entry.fluid_full_slot == UNALLOCATED_SLOT) {
        return 0.0;
    }
    let lx = u32(px) % TILE_SIZE;
    let ly = u32(py) % TILE_SIZE;
    let idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
    return max(unpack_rgba16f(vec2<u32>(fluid_full[idx], fluid_full[idx + 1u])).x, 0.0);
}

fn saunderson_k2_for_water(w: f32) -> f32 {
    let wc = clamp(w, 0.0, 1.0);
    let s = wc * wc * (3.0 - 2.0 * wc);
    return 0.06 + 0.22 * s;
}

fn saunderson_apply4(r: vec4<f32>, k1: f32, k2: f32) -> vec4<f32> {
    let rc = clamp(r, vec4<f32>(0.0), vec4<f32>(1.0));
    let denom = max(vec4<f32>(1.0) - k2 * rc, vec4<f32>(1e-5));
    return clamp(vec4<f32>(k1) + (1.0 - k1) * (1.0 - k2) * rc / denom, vec4<f32>(0.0), vec4<f32>(1.0));
}

fn signed_cbrt(x: f32) -> f32 {
    return select(-pow(-x, 1.0 / 3.0), pow(x, 1.0 / 3.0), x >= 0.0);
}

fn linear_p3_to_oklch(c: vec3<f32>) -> vec3<f32> {
    let l = 0.4813798551 * c.r + 0.4621183723 * c.g + 0.0565017725 * c.b;
    let m = 0.2288319424 * c.r + 0.6532168190 * c.g + 0.1179512386 * c.b;
    let s = 0.0839457536 * c.r + 0.2241652693 * c.g + 0.6918889771 * c.b;

    let l_ = signed_cbrt(l);
    let m_ = signed_cbrt(m);
    let s_ = signed_cbrt(s);

    let okl = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
    let oka = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
    let okb = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;
    return vec3<f32>(okl, sqrt(oka * oka + okb * okb), atan2(okb, oka));
}

fn oklch_to_linear_p3(lch: vec3<f32>) -> vec3<f32> {
    let oka = lch.y * cos(lch.z);
    let okb = lch.y * sin(lch.z);

    let l_ = lch.x + 0.3963377922 * oka + 0.2158037581 * okb;
    let m_ = lch.x - 0.1055613423 * oka - 0.0638541748 * okb;
    let s_ = lch.x - 0.0894841821 * oka - 1.2914855379 * okb;

    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;

    return vec3<f32>(
        3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
        -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
        -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
    );
}

fn gamut_map_linear_p3_oklch(c: vec3<f32>) -> vec3<f32> {
    if (c.r >= 0.0 && c.g >= 0.0 && c.b >= 0.0 && c.r <= 1.0 && c.g <= 1.0 && c.b <= 1.0) {
        return c;
    }
    let lch = linear_p3_to_oklch(c);
    if (lch.x <= 0.0) {
        return vec3<f32>(0.0);
    }
    if (lch.x >= 1.0) {
        return vec3<f32>(1.0);
    }
    var lo = 0.0;
    var hi = lch.y;
    for (var i = 0; i < 12; i = i + 1) {
        let mid = 0.5 * (lo + hi);
        let probe = oklch_to_linear_p3(vec3<f32>(lch.x, mid, lch.z));
        if (probe.r >= 0.0 && probe.g >= 0.0 && probe.b >= 0.0 && probe.r <= 1.0 && probe.g <= 1.0 && probe.b <= 1.0) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    return clamp(oklch_to_linear_p3(vec3<f32>(lch.x, lo, lch.z)), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn compose_three_levels_over_paper(
    paper_lo: vec4<f32>,
    paper_hi: vec4<f32>,
    below_rt: SpectralPair8,
    active_rt: SpectralPair8,
    above_rt: SpectralPair8,
    active_blend_mode: u32,
) -> array<vec4<f32>, 2> {
    let stack_ba = compose_spectral_blend(below_rt, active_rt, active_blend_mode);
    let stack = kubelka_compose_8(stack_ba, above_rt);

    let d_lo = max(vec4<f32>(1.0) - paper_lo * stack.r_lo, vec4<f32>(1e-5));
    let d_hi = max(vec4<f32>(1.0) - paper_hi * stack.r_hi, vec4<f32>(1e-5));

    let refl_lo = clamp(stack.r_lo + (stack.t_lo * stack.t_lo * paper_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let refl_hi = clamp(stack.r_hi + (stack.t_hi * stack.t_hi * paper_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0));
    return array<vec4<f32>, 2>(refl_lo, refl_hi);
}

@compute @workgroup_size(8, 8, 1)
fn composite_dirty_tiles(@builtin(global_invocation_id) gid: vec3<u32>) {
    if (gid.z >= comp_u.dirty_count) {
        return;
    }
    let tile_idx = dirty_tiles[gid.z];
    let tx = tile_idx % comp_u.grid_w;
    let ty = tile_idx / comp_u.grid_w;
    let lx = gid.x;
    let ly = gid.y;
    let px_u = tx * TILE_SIZE + lx;
    let py_u = ty * TILE_SIZE + ly;
    if (px_u >= comp_u.canvas_w || py_u >= comp_u.canvas_h) {
        return;
    }

    let pix_i = vec2<i32>(i32(px_u), i32(py_u));
    let entry = tile_table[tile_idx];
    let pxf = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);

    // Physical-scale cotton paper sampling + oblique micro-relief normal in mm space.
    let paper = sample_paper_support(pxf, support_u, comp_u.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler);
    let paper_h = paper.x;
    let step_px = max(0.24 * support_u.phys_params.x, 1.0);
    let h_r = sample_paper_support(pxf + vec2<f32>(step_px, 0.0), support_u, comp_u.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
    let h_l = sample_paper_support(pxf - vec2<f32>(step_px, 0.0), support_u, comp_u.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
    let h_d = sample_paper_support(pxf + vec2<f32>(0.0, step_px), support_u, comp_u.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
    let h_u = sample_paper_support(pxf - vec2<f32>(0.0, step_px), support_u, comp_u.paper_seed, paper_height_tex, paper_aux_tex, paper_sampler).x;
    let n_paper = normalize(vec3<f32>((h_l - h_r) * 1.45, (h_u - h_d) * 1.45, 1.0));

    // Level 1: Pre-baked `below_cache_RT` (all visible layers strictly below active layer).
    var below_rt = identity_spectral_pair();
    var below_aux = vec4<f32>(0.0);
    if (comp_u.has_below != 0u) {
        below_rt = SpectralPair8(
            textureLoad(below_cache_tex, pix_i, 0, 0),
            textureLoad(below_cache_tex, pix_i, 1, 0),
            textureLoad(below_cache_tex, pix_i, 2, 0),
            textureLoad(below_cache_tex, pix_i, 3, 0),
        );
        below_aux = textureLoad(below_cache_tex, pix_i, 4, 0);
    }

    // Level 3: Pre-baked `above_cache_RT` (all visible layers strictly above active layer).
    var above_rt = identity_spectral_pair();
    var above_aux = vec4<f32>(0.0);
    if (comp_u.has_above != 0u) {
        above_rt = SpectralPair8(
            textureLoad(above_cache_tex, pix_i, 0, 0),
            textureLoad(above_cache_tex, pix_i, 1, 0),
            textureLoad(above_cache_tex, pix_i, 2, 0),
            textureLoad(above_cache_tex, pix_i, 3, 0),
        );
        above_aux = textureLoad(above_cache_tex, pix_i, 4, 0);
    }

    // Level 2: Active layer (graphite -> dry_RT -> settled[0..16] -> wet[0..16], scaled by opacity).
    var ff = vec4<f32>(0.0);
    if (entry.fluid_full_slot != UNALLOCATED_SLOT) {
        let ff_idx = full_tile_u32_idx(entry.fluid_full_slot, lx, ly);
        ff = max(unpack_rgba16f(vec2<u32>(fluid_full[ff_idx], fluid_full[ff_idx + 1u])), vec4<f32>(0.0));
    }

    var active_rt = identity_spectral_pair();
    var active_burnish = 0.0;
    let active_op = clamp(comp_u.active_opacity, 0.0, 1.0);
    if (active_op > 0.001) {
        var base_rt = identity_spectral_pair();
        if (entry.graphite_slot != UNALLOCATED_SLOT) {
            let g_idx = graphite_tile_u32_idx(entry.graphite_slot, lx, ly);
            let g = max(unpack_rg16f(graphite[g_idx]), vec2<f32>(0.0));
            if (g.x > 1e-5) {
                base_rt = km_graphite_layer(g.x, g.y);
                active_burnish = clamp(g.y, 0.0, 1.0) * active_op;
            }
        }

        if (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
            let slab_idx = (entry.dry_rt_slot >> 24u) & 0xFFu;
            let local_slot = entry.dry_rt_slot & 0x00FFFFFFu;
            let dry_base = dry_rt_u32_idx(local_slot, lx, ly);
            let dry_rt = read_dry_rt_ro(slab_idx, dry_base);
            base_rt = kubelka_compose_8(base_rt, dry_rt);
        }

        let c0 = read_wet_ro(0u, entry.wet_conc_slots.x, lx, ly) + read_settled_ro(0u, entry.settled_slots.x, lx, ly);
        let c1 = read_wet_ro(1u, entry.wet_conc_slots.y, lx, ly) + read_settled_ro(1u, entry.settled_slots.y, lx, ly);
        let c2 = read_wet_ro(2u, entry.wet_conc_slots.z, lx, ly) + read_settled_ro(2u, entry.settled_slots.z, lx, ly);
        let c3 = read_wet_ro(3u, entry.wet_conc_slots.w, lx, ly) + read_settled_ro(3u, entry.settled_slots.w, lx, ly);

        let ws_rt = km_layer_from_conc16(c0, c1, c2, c3, pigments);
        let composed_active = kubelka_compose_8(base_rt, ws_rt);
        active_rt = scale_spectral_pair_opacity(composed_active, active_op);
    }

    let free_w = ff.x * active_op;
    let cap_w = ff.y * active_op;
    let evap_e = ff.w * active_op;
    let active_wet_opt = clamp(free_w * 1.45 + cap_w * 0.45, 0.0, 1.0);
    let wet_optical = max(active_wet_opt, max(below_aux.x, above_aux.x));
    let total_burnish = clamp(max(active_burnish, max(below_aux.y, above_aux.y)), 0.0, 1.0);

    // Warm natural cotton paper spectrum with subtle wet-fiber darkening & deterministic macro feel.
    let mm = pxf / max(support_u.phys_params.x, 0.5);
    let sheet_tone = 1.0 + (low_freq_sheet_variation(mm, comp_u.paper_seed ^ 0x7712u) - 0.5) * 0.022;
    let wet_paper_darken = 1.0 - 0.048 * smoothstep(0.0, 0.55, max(free_w + cap_w, wet_optical * 0.45));
    let paper_lo = clamp(support_u.paper_refl_lo * (sheet_tone * wet_paper_darken), vec4<f32>(0.0), vec4<f32>(1.0));
    let paper_hi = clamp(support_u.paper_refl_hi * (sheet_tone * wet_paper_darken), vec4<f32>(0.0), vec4<f32>(1.0));

    let refl_internal = compose_three_levels_over_paper(
        paper_lo,
        paper_hi,
        below_rt,
        active_rt,
        above_rt,
        comp_u.active_blend_mode,
    );

    // Continuous Saunderson boundary shift `k2(w)` (smooth matte-to-satin wet darkening, zero dry pop!).
    let k1 = 0.026;
    let k2 = saunderson_k2_for_water(wet_optical);
    let refl_lo = saunderson_apply4(refl_internal[0], k1, k2);
    let refl_hi = saunderson_apply4(refl_internal[1], k1, k2);

    // Exact 8-band -> Linear Display P3 tristimulus conversion + perceptual OKLCh gamut mapping.
    let raw_p3 = vec3<f32>(
        dot(comp_u.p3_r_lo, refl_lo) + dot(comp_u.p3_r_hi, refl_hi),
        dot(comp_u.p3_g_lo, refl_lo) + dot(comp_u.p3_g_hi, refl_hi),
        dot(comp_u.p3_b_lo, refl_lo) + dot(comp_u.p3_b_hi, refl_hi),
    );
    var color_p3 = gamut_map_linear_p3_oklch(raw_p3);

    // Oblique studio north-light anchored in paper space for tactile cotton tooth relief.
    let light_dir = normalize(vec3<f32>(-0.42, -0.46, 0.78));
    let half_v = normalize(light_dir + vec3<f32>(0.0, 0.0, 1.0));
    let ndl = dot(n_paper, light_dir);
    let puddle_smooth = smoothstep(0.18, 0.75, free_w);
    let tooth_flatten = max(puddle_smooth * 0.65, total_burnish * 0.48);
    let tooth_shade = mix(
        clamp(0.955 + 0.105 * (ndl - 0.78) - 0.032 * (1.0 - paper_h), 0.88, 1.04),
        1.0,
        tooth_flatten,
    );
    color_p3 = clamp(color_p3 * tooth_shade, vec3<f32>(0.0), vec3<f32>(1.0));

    // Graphite satin burnish highlight (`bruñido`) on heavily worked 6B crests.
    if (total_burnish > 0.04) {
        let n_burn = normalize(mix(n_paper, vec3<f32>(0.0, 0.0, 1.0), total_burnish * 0.55));
        let burn_lobe = pow(max(dot(n_burn, half_v), 0.0), 16.0);
        let burn_sheen = (0.010 + 0.085 * burn_lobe) * smoothstep(0.04, 0.85, total_burnish) * (0.65 + 0.35 * paper_h);
        color_p3 = clamp(color_p3 + vec3<f32>(0.76, 0.75, 0.73) * burn_sheen, vec3<f32>(0.0), vec3<f32>(1.0));
    }

    // Subtle wet specular sheen modulated by fluid meniscus normal, oblique light & gravity tilt.
    if (free_w > 0.02) {
        let px_i = i32(px_u);
        let py_i = i32(py_u);
        let wr = read_free_water_neighbor(px_i + 1, py_i);
        let wl = read_free_water_neighbor(px_i - 1, py_i);
        let wd = read_free_water_neighbor(px_i, py_i + 1);
        let wu = read_free_water_neighbor(px_i, py_i - 1);
        let n_meniscus = normalize(vec3<f32>(
            (wl - wr) * 1.9 - comp_u.gravity.x * 0.14,
            (wu - wd) * 1.9 - comp_u.gravity.y * 0.14,
            1.0,
        ));
        let n_wet = normalize(mix(n_paper, n_meniscus, smoothstep(0.04, 0.35, free_w)));
        let spec_lobe = pow(max(dot(n_wet, half_v), 0.0), 44.0);
        let wet_sheen = (0.018 + 0.13 * spec_lobe) * smoothstep(0.03, 0.42, free_w);
        color_p3 = clamp(color_p3 + vec3<f32>(0.97, 0.985, 1.0) * wet_sheen, vec3<f32>(0.0), vec3<f32>(1.0));
    }

    // Auxiliary Moisture Map visualization (`RenderMode::MoistureMap`).
    if (comp_u.render_mode == 1u) {
        let luma = dot(color_p3, vec3<f32>(0.2290, 0.6917, 0.0793));
        var base = vec3<f32>(0.76 * luma + 0.18) * vec3<f32>(0.96, 0.97, 0.99);
        let cap_alpha = clamp(cap_w * 1.35, 0.0, 0.58);
        base = mix(base, vec3<f32>(0.07, 0.48, 0.55), cap_alpha);
        let free_alpha = clamp(free_w * 1.15, 0.0, 0.88);
        let free_col = mix(vec3<f32>(0.04, 0.38, 0.88), vec3<f32>(0.09, 0.78, 0.98), clamp(free_w * 0.85, 0.0, 1.0));
        base = mix(base, free_col, free_alpha);
        let edge_alpha = clamp(evap_e * 0.82, 0.0, 0.82);
        base = mix(base, vec3<f32>(0.90, 0.99, 1.0), edge_alpha);
        color_p3 = clamp(base, vec3<f32>(0.0), vec3<f32>(1.0));
    }

    textureStore(out_composite, pix_i, vec4<f32>(color_p3, 1.0));
}
