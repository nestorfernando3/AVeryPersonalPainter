// True 3-Level Sparse Dirty-Tile Spectral Display P3 Compositor (ADR-0003/0004/0005).
// Composes: inverse-Saunderson internal paper -> sparse `below_cache` -> active_layer
// (graphite RG16F -> dry_RT -> settled_conc[0..16] -> wet_conc[0..16], with K & S physically
// scaled by layer opacity) -> sparse `above_cache` -> forward Saunderson k2(w)
// -> 3x8 CIE 1931 2° D65 -> Linear Display P3 + OKLCh gamut map
// + oblique cotton paper raking light (using pre-baked tileable 256x256 macro-noise texture)
// + wet meniscus sheen + graphite satin burnish highlight.
//
// Blend modes:
//   - `LAYER_BLEND_NORMAL (0)`: Exact physical Kubelka (1948) stratified glazing.
//   - `LAYER_BLEND_MULTIPLY_GLAZE (1)`: Artistic (non-physical) subtractive glaze blend mode.
//   - `LAYER_BLEND_SCREEN_LIGHT (2)`: Artistic (non-physical) luminous highlight lift blend mode.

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
    below_atlas_cols: u32,
    above_atlas_cols: u32,
    _pad3: u32,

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
@group(0) @binding(20) var paper_sampler: sampler;
@group(0) @binding(21) var paper_macro_noise_tex: texture_2d<f32>;

@group(0) @binding(22) var below_cache_tex: texture_2d_array<f32>;
@group(0) @binding(23) var<storage, read> below_tile_table: array<u32>;
@group(0) @binding(24) var<storage, read> below_aux_buf: array<u32>;

@group(0) @binding(25) var above_cache_tex: texture_2d_array<f32>;
@group(0) @binding(26) var<storage, read> above_tile_table: array<u32>;
@group(0) @binding(27) var<storage, read> above_aux_buf: array<u32>;

@group(0) @binding(28) var out_composite: texture_storage_2d<rgba16float, write>;
// Masking fluid of the active layer (R8 packed 4 px/u32). Encoded into the composite alpha
// as `1 + coverage` (ADR-0009): every export path clamps alpha to [0, 1], so the film can only
// ever appear in the live viewport, which opts in through `VIEWPORT_FLAG_MASK_OVERLAY`.
@group(0) @binding(29) var<storage, read> mask_buf: array<u32>;
@group(0) @binding(30) var<storage, read> fluid_water_f32: array<vec2<f32>>;

// Physical period of the pre-baked tileable 256x256 paper macro-noise texture (in millimeters).
const PAPER_MACRO_NOISE_PERIOD_MM: f32 = 256.0;

fn comp_scale_rt_vec4_ks(r_in: vec4<f32>, t_in: vec4<f32>, alpha: f32) -> array<vec4<f32>, 2> {
    if (all(r_in < vec4<f32>(1e-5)) && all(t_in > vec4<f32>(0.99999))) {
        return array<vec4<f32>, 2>(vec4<f32>(0.0), vec4<f32>(1.0));
    }
    let r = clamp(r_in, vec4<f32>(0.0), vec4<f32>(0.9999));
    let t = clamp(t_in, vec4<f32>(0.0), vec4<f32>(1.0) - r);
    let t_safe = max(t, vec4<f32>(1e-5));
    let r_safe = max(r, vec4<f32>(1e-5));

    // Exact Kubelka (1948) inverse `(R, T) -> (K, S)` scaled by optical thickness `alpha`.
    let a = max((vec4<f32>(1.0) + r * r - t * t) / (2.0 * r_safe), vec4<f32>(1.0));
    let b = sqrt(max(a * a - vec4<f32>(1.0), vec4<f32>(0.0)));
    let br_over_t = (b * r) / t_safe;
    let bs = log(br_over_t + sqrt(br_over_t * br_over_t + vec4<f32>(1.0)));

    let low_b = b < vec4<f32>(1e-4);
    let s_general = bs / max(b, vec4<f32>(1e-4));
    let s_pure_scatter = r / t_safe;
    var s = select(s_general, s_pure_scatter, low_b);
    var k = max(a - vec4<f32>(1.0), vec4<f32>(0.0)) * s;

    let low_r = r < vec4<f32>(1e-5);
    s = select(s, vec4<f32>(0.0), low_r);
    k = select(k, -log(t_safe), low_r);

    let is_clear = low_r & (t > vec4<f32>(0.99999));
    k = select(k, vec4<f32>(0.0), is_clear);
    s = select(s, vec4<f32>(0.0), is_clear);

    return km_vec4_rt(k * alpha, s * alpha);
}

fn comp_scale_spectral_pair_ks(pair: SpectralPair8, opacity: f32) -> SpectralPair8 {
    let a = clamp(opacity, 0.0, 1.0);
    if (a >= 0.999) {
        return pair;
    }
    if (a <= 0.001) {
        return identity_spectral_pair();
    }
    let lo = comp_scale_rt_vec4_ks(pair.r_lo, pair.t_lo, a);
    let hi = comp_scale_rt_vec4_ks(pair.r_hi, pair.t_hi, a);
    return SpectralPair8(lo[0], hi[0], lo[1], hi[1]);
}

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
    var w0 = 0u;
    var w1 = 0u;
    if (bank == 0u) { w0 = wet_conc0[idx]; w1 = wet_conc0[idx + 1u]; }
    else if (bank == 1u) { w0 = wet_conc1[idx]; w1 = wet_conc1[idx + 1u]; }
    else if (bank == 2u) { w0 = wet_conc2[idx]; w1 = wet_conc2[idx + 1u]; }
    else { w0 = wet_conc3[idx]; w1 = wet_conc3[idx + 1u]; }
    if ((w0 | w1) == 0u) {
        return vec4<f32>(0.0);
    }
    return max(unpack_rgba16f(vec2<u32>(w0, w1)), vec4<f32>(0.0));
}

fn read_settled_ro(bank: u32, slot: u32, lx: u32, ly: u32) -> vec4<f32> {
    if (slot == UNALLOCATED_SLOT) {
        return vec4<f32>(0.0);
    }
    let idx = full_tile_u32_idx(slot, lx, ly);
    var w0 = 0u;
    var w1 = 0u;
    if (bank == 0u) { w0 = settled_conc0[idx]; w1 = settled_conc0[idx + 1u]; }
    else if (bank == 1u) { w0 = settled_conc1[idx]; w1 = settled_conc1[idx + 1u]; }
    else if (bank == 2u) { w0 = settled_conc2[idx]; w1 = settled_conc2[idx + 1u]; }
    else { w0 = settled_conc3[idx]; w1 = settled_conc3[idx + 1u]; }
    if ((w0 | w1) == 0u) {
        return vec4<f32>(0.0);
    }
    return max(unpack_rgba16f(vec2<u32>(w0, w1)), vec4<f32>(0.0));
}

fn read_free_water_neighbor(px: i32, py: i32, tile_px0: i32, tile_py0: i32, local_full_slot: u32) -> f32 {
    if (px < 0 || py < 0 || px >= i32(comp_u.canvas_w) || py >= i32(comp_u.canvas_h)) {
        return 0.0;
    }
    let lx = px - tile_px0;
    let ly = py - tile_py0;
    if (local_full_slot != UNALLOCATED_SLOT && lx >= 0 && lx < i32(TILE_SIZE) && ly >= 0 && ly < i32(TILE_SIZE)) {
        return max(fluid_water_f32[full_tile_px_idx(local_full_slot, u32(lx), u32(ly))].x, 0.0);
    }
    let tx = u32(px) / TILE_SIZE;
    let ty = u32(py) / TILE_SIZE;
    let slot = tile_table[ty * comp_u.grid_w + tx].fluid_full_slot;
    if (slot == UNALLOCATED_SLOT) {
        return 0.0;
    }
    return max(fluid_water_f32[full_tile_px_idx(slot, u32(px) % TILE_SIZE, u32(py) % TILE_SIZE)].x, 0.0);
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

// Exact inverse Saunderson (1942) correction: converts measured external dry paper reflectance
// `R_ext` into true internal reflectance `R_int` before Kubelka-Munk layer composition so forward
// Saunderson `k2(w)` is never double-applied to bare cotton paper!
fn saunderson_inverse4(r_ext: vec4<f32>, k1: f32, k2_dry: f32) -> vec4<f32> {
    let x = max(clamp(r_ext, vec4<f32>(0.0), vec4<f32>(1.0)) - vec4<f32>(k1), vec4<f32>(0.0));
    let denom = max(vec4<f32>((1.0 - k1) * (1.0 - k2_dry)) + k2_dry * x, vec4<f32>(1e-5));
    return clamp(x / denom, vec4<f32>(0.0), vec4<f32>(1.0));
}

fn signed_cbrt(x: f32) -> f32 {
    return select(-pow(-x, 1.0 / 3.0), pow(x, 1.0 / 3.0), x >= 0.0);
}

fn linear_p3_to_oklab(c: vec3<f32>) -> vec3<f32> {
    let l = 0.4813798551 * c.r + 0.4621183723 * c.g + 0.0565017725 * c.b;
    let m = 0.2288319424 * c.r + 0.6532168190 * c.g + 0.1179512386 * c.b;
    let s = 0.0839457536 * c.r + 0.2241652693 * c.g + 0.6918889771 * c.b;

    let l_ = signed_cbrt(l);
    let m_ = signed_cbrt(m);
    let s_ = signed_cbrt(s);

    let okl = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
    let oka = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
    let okb = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;
    return vec3<f32>(okl, oka, okb);
}

// Zero-trig Cartesian OKLab chroma bisection (eliminates sqrt, atan2, cos, sin while preserving exact OKLCh L & h!).
fn gamut_map_linear_p3_oklch(c: vec3<f32>) -> vec3<f32> {
    if (c.r >= 0.0 && c.g >= 0.0 && c.b >= 0.0 && c.r <= 1.0 && c.g <= 1.0 && c.b <= 1.0) {
        return c;
    }
    let lab = linear_p3_to_oklab(c);
    let okl = lab.x;
    if (okl <= 0.0) {
        return vec3<f32>(0.0);
    }
    if (okl >= 1.0) {
        return vec3<f32>(1.0);
    }
    let dl = 0.3963377922 * lab.y + 0.2158037581 * lab.z;
    let dm = -0.1055613423 * lab.y - 0.0638541748 * lab.z;
    let ds = -0.0894841821 * lab.y - 1.2914855379 * lab.z;
    var lo = 0.0;
    var hi = 1.0;
    for (var i = 0; i < 12; i = i + 1) {
        let mid = 0.5 * (lo + hi);
        let l_ = okl + mid * dl;
        let m_ = okl + mid * dm;
        let s_ = okl + mid * ds;
        let l = l_ * l_ * l_;
        let m = m_ * m_ * m_;
        let s = s_ * s_ * s_;
        let probe = vec3<f32>(
            3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
            -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
            -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
        );
        if (probe.r >= 0.0 && probe.g >= 0.0 && probe.b >= 0.0 && probe.r <= 1.0 && probe.g <= 1.0 && probe.b <= 1.0) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    let l_ = okl + lo * dl;
    let m_ = okl + lo * dm;
    let s_ = okl + lo * ds;
    let l = l_ * l_ * l_;
    let m = m_ * m_ * m_;
    let s = s_ * s_ * s_;
    return clamp(
        vec3<f32>(
            3.1277689573 * l - 2.2571357663 * m + 0.1293668090 * s,
            -1.0910090160 * l + 2.4133317135 * m - 0.3223226975 * s,
            -0.0260108092 * l - 0.5080413222 * m + 1.5340521314 * s,
        ),
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );
}

// `active_blend_mode`:
//   - 0 (`LAYER_BLEND_NORMAL`): exact physical Kubelka (1948) stratified glazing.
//   - 1 (`LAYER_BLEND_MULTIPLY_GLAZE`): artistic (non-physical) subtractive glaze blend mode.
//   - 2 (`LAYER_BLEND_SCREEN_LIGHT`): artistic (non-physical) luminous lift blend mode.
fn compose_three_levels_over_paper(
    paper_int_lo: vec4<f32>,
    paper_int_hi: vec4<f32>,
    below_rt: SpectralPair8,
    active_rt: SpectralPair8,
    above_rt: SpectralPair8,
    active_blend_mode: u32,
    tile_has_below: bool,
    active_has_media: bool,
    tile_has_above: bool,
) -> array<vec4<f32>, 2> {
    var stack_ba: SpectralPair8;
    if (!active_has_media) {
        stack_ba = below_rt;
    } else if (!tile_has_below && active_blend_mode == 0u) {
        stack_ba = active_rt;
    } else {
        stack_ba = compose_spectral_blend(below_rt, active_rt, active_blend_mode);
    }
    var stack = stack_ba;
    if (tile_has_above) {
        stack = kubelka_compose_8(stack_ba, above_rt);
    }

    let d_lo = max(vec4<f32>(1.0) - paper_int_lo * stack.r_lo, vec4<f32>(1e-5));
    let d_hi = max(vec4<f32>(1.0) - paper_int_hi * stack.r_hi, vec4<f32>(1e-5));

    let refl_lo = clamp(stack.r_lo + (stack.t_lo * stack.t_lo * paper_int_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let refl_hi = clamp(stack.r_hi + (stack.t_hi * stack.t_hi * paper_int_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0));
    return array<vec4<f32>, 2>(refl_lo, refl_hi);
}

var<workgroup> sh_fw: array<f32, 324>;
var<workgroup> wg_any_free_w: atomic<u32>;

@compute @workgroup_size(16, 16, 1)
fn composite_dirty_tiles(
    @builtin(global_invocation_id) gid: vec3<u32>,
    @builtin(local_invocation_id) lid: vec3<u32>,
    @builtin(workgroup_id) wid: vec3<u32>,
) {
    let tid = lid.y * 16u + lid.x;
    if (tid == 0u) {
        atomicStore(&wg_any_free_w, 0u);
    }
    workgroupBarrier();

    var valid_tile = false;
    var valid_px = false;
    var tile_idx = 0u;
    var tx = 0u;
    var ty = 0u;
    var px_u = 0u;
    var py_u = 0u;
    var full_slot = UNALLOCATED_SLOT;
    var fw = vec2<f32>(0.0);
    var free_w = 0.0;
    let lx = gid.x;
    let ly = gid.y;
    let active_op = clamp(comp_u.active_opacity, 0.0, 1.0);
    let s_idx = (lid.y + 1u) * 18u + (lid.x + 1u);

    if (gid.z < comp_u.dirty_count) {
        valid_tile = true;
        tile_idx = dirty_tiles[gid.z];
        tx = tile_idx % comp_u.grid_w;
        ty = tile_idx / comp_u.grid_w;
        px_u = tx * TILE_SIZE + lx;
        py_u = ty * TILE_SIZE + ly;
        full_slot = tile_table[tile_idx].fluid_full_slot;
        if (px_u < comp_u.canvas_w && py_u < comp_u.canvas_h) {
            valid_px = true;
            if (full_slot != UNALLOCATED_SLOT) {
                fw = max(fluid_water_f32[full_tile_px_idx(full_slot, lx, ly)], vec2<f32>(0.0));
                free_w = fw.x * active_op;
                if (free_w > 0.02) {
                    atomicStore(&wg_any_free_w, 1u);
                }
            }
            sh_fw[s_idx] = fw.x;
        } else {
            sh_fw[s_idx] = 0.0;
        }
    }
    workgroupBarrier();

    // Populate 64-pixel 1-cell border halo of `sh_fw` ONLY when at least one pixel in the 16x16 block has wet sheen!
    if (atomicLoad(&wg_any_free_w) != 0u && valid_tile && tid < 64u) {
        let tile_px0 = i32(tx * TILE_SIZE);
        let tile_py0 = i32(ty * TILE_SIZE);
        let base_px = tile_px0 + i32(wid.x * 16u) - 1;
        let base_py = tile_py0 + i32(wid.y * 16u) - 1;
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
        sh_fw[sy * 18u + sx] = read_free_water_neighbor(base_px + i32(sx), base_py + i32(sy), tile_px0, tile_py0, full_slot);
    }
    workgroupBarrier();

    if (!valid_px) {
        return;
    }

    let pix_i = vec2<i32>(i32(px_u), i32(py_u));
    let entry = tile_table[tile_idx];
    let pxf = vec2<f32>(f32(px_u) + 0.5, f32(py_u) + 0.5);

    // Physical-scale cotton paper sampling + oblique micro-relief normal in mm space:
    // samples the pre-baked tileable 256x256 macro-noise texture ONCE per pixel (replaces 24 hashes/px!)
    // and derives all 4 normal-tap UVs by cheap linear offsets.
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = pxf * inv_px_per_mm;
    let uv_main = mm * inv_tile_mm;
    let break_scale = inv_tile_mm * 0.6993007;
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y) * break_scale + seed_off;

    let h_center = support_u.grain_params.x;
    let h_gain = support_u.grain_params.y;
    let macro_rg = textureSampleLevel(
        paper_macro_noise_tex,
        paper_sampler,
        mm * (1.0 / PAPER_MACRO_NOISE_PERIOD_MM),
        0.0,
    ).rg;
    let macro_var = macro_rg.r;
    let macro_off = (macro_var - 0.5) * 0.18;

    let step_px = max(0.24 * support_u.phys_params.x, 1.0);
    let step_mm = step_px * inv_px_per_mm;
    let du_main = step_mm * inv_tile_mm;
    let duv_bx = vec2<f32>(0.7986355, 0.6018150) * (step_mm * break_scale);
    let duv_by = vec2<f32>(-0.6018150, 0.7986355) * (step_mm * break_scale);

    let paper_h = sample_paper_height_uv(uv_main, uv_break, h_center, h_gain, macro_off, paper_height_tex, paper_sampler);
    let h_r = sample_paper_height_uv(uv_main + vec2<f32>(du_main, 0.0), uv_break + duv_bx, h_center, h_gain, macro_off, paper_height_tex, paper_sampler);
    let h_l = sample_paper_height_uv(uv_main - vec2<f32>(du_main, 0.0), uv_break - duv_bx, h_center, h_gain, macro_off, paper_height_tex, paper_sampler);
    let h_d = sample_paper_height_uv(uv_main + vec2<f32>(0.0, du_main), uv_break + duv_by, h_center, h_gain, macro_off, paper_height_tex, paper_sampler);
    let h_u = sample_paper_height_uv(uv_main - vec2<f32>(0.0, du_main), uv_break - duv_by, h_center, h_gain, macro_off, paper_height_tex, paper_sampler);
    let n_paper = normalize(vec3<f32>((h_l - h_r) * 1.45, (h_u - h_d) * 1.45, 1.0));

    // Level 1: Sparse tile-backed `below_cache` (blank tiles short-circuit to identity with 0 VRAM!).
    var below_rt = identity_spectral_pair();
    var below_aux = vec2<f32>(0.0);
    var tile_has_below = false;
    if (comp_u.has_below != 0u) {
        let b_slot = below_tile_table[tile_idx];
        if (b_slot != UNALLOCATED_SLOT) {
            let b_cols = max(comp_u.below_atlas_cols, 1u);
            let b_pix = vec2<i32>(
                i32((b_slot % b_cols) * TILE_SIZE + lx),
                i32((b_slot / b_cols) * TILE_SIZE + ly),
            );
            below_rt = SpectralPair8(
                textureLoad(below_cache_tex, b_pix, 0, 0),
                textureLoad(below_cache_tex, b_pix, 1, 0),
                textureLoad(below_cache_tex, b_pix, 2, 0),
                textureLoad(below_cache_tex, b_pix, 3, 0),
            );
            below_aux = max(unpack_rg16f(below_aux_buf[b_slot * 4096u + ly * TILE_SIZE + lx]), vec2<f32>(0.0));
            tile_has_below = true;
        }
    }

    // Level 3: Sparse tile-backed `above_cache` (blank tiles short-circuit to identity with 0 VRAM!).
    var above_rt = identity_spectral_pair();
    var above_aux = vec2<f32>(0.0);
    var tile_has_above = false;
    if (comp_u.has_above != 0u) {
        let a_slot = above_tile_table[tile_idx];
        if (a_slot != UNALLOCATED_SLOT) {
            let a_cols = max(comp_u.above_atlas_cols, 1u);
            let a_pix = vec2<i32>(
                i32((a_slot % a_cols) * TILE_SIZE + lx),
                i32((a_slot / a_cols) * TILE_SIZE + ly),
            );
            above_rt = SpectralPair8(
                textureLoad(above_cache_tex, a_pix, 0, 0),
                textureLoad(above_cache_tex, a_pix, 1, 0),
                textureLoad(above_cache_tex, a_pix, 2, 0),
                textureLoad(above_cache_tex, a_pix, 3, 0),
            );
            above_aux = max(unpack_rg16f(above_aux_buf[a_slot * 4096u + ly * TILE_SIZE + lx]), vec2<f32>(0.0));
            tile_has_above = true;
        }
    }

    // Level 2: Active layer (graphite -> dry_RT -> settled[0..16] -> wet[0..16]),
    // physically scaling optical thickness `(K, S) -> (active_op * K, active_op * S)`.
    var active_rt = identity_spectral_pair();
    var active_burnish = 0.0;
    var active_has_media = false;
    let tile_has_any_media = entry.graphite_slot != UNALLOCATED_SLOT
        || (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u)
        || any(entry.wet_conc_slots != vec4<u32>(UNALLOCATED_SLOT))
        || any(entry.settled_slots != vec4<u32>(UNALLOCATED_SLOT));
    if (active_op > 0.001 && tile_has_any_media) {
        if (entry.graphite_slot != UNALLOCATED_SLOT) {
            let g_idx = graphite_tile_u32_idx(entry.graphite_slot, lx, ly);
            let gw = graphite[g_idx];
            if (gw != 0u) {
                let g = max(unpack_rg16f(gw), vec2<f32>(0.0));
                if (g.x > 1e-5) {
                    active_rt = km_graphite_layer(g.x * active_op, g.y);
                    active_burnish = clamp(g.y, 0.0, 1.0) * active_op;
                    active_has_media = true;
                }
            }
        }

        if (entry.dry_rt_slot != UNALLOCATED_SLOT && (entry.flags & TILE_FLAG_DRY_RT_NEEDS_INIT) == 0u) {
            let slab_idx = (entry.dry_rt_slot >> 24u) & 0xFFu;
            let local_slot = entry.dry_rt_slot & 0x00FFFFFFu;
            let dry_base = dry_rt_u32_idx(local_slot, lx, ly);
            let dry_rt = comp_scale_spectral_pair_ks(read_dry_rt_ro(slab_idx, dry_base), active_op);
            if (active_has_media) {
                active_rt = kubelka_compose_8(active_rt, dry_rt);
            } else {
                active_rt = dry_rt;
            }
            active_has_media = true;
        }

        let c0 = (read_wet_ro(0u, entry.wet_conc_slots.x, lx, ly) + read_settled_ro(0u, entry.settled_slots.x, lx, ly)) * active_op;
        let c1 = (read_wet_ro(1u, entry.wet_conc_slots.y, lx, ly) + read_settled_ro(1u, entry.settled_slots.y, lx, ly)) * active_op;
        let c2 = (read_wet_ro(2u, entry.wet_conc_slots.z, lx, ly) + read_settled_ro(2u, entry.settled_slots.z, lx, ly)) * active_op;
        let c3 = (read_wet_ro(3u, entry.wet_conc_slots.w, lx, ly) + read_settled_ro(3u, entry.settled_slots.w, lx, ly)) * active_op;

        let has_ws = (c0.x + c0.y + c0.z + c0.w + c1.x + c1.y + c1.z + c1.w
            + c2.x + c2.y + c2.z + c2.w + c3.x + c3.y + c3.z + c3.w) > 1e-6;
        if (has_ws) {
            let ws_rt = km_layer_from_conc16(c0, c1, c2, c3, pigments);
            if (active_has_media) {
                active_rt = kubelka_compose_8(active_rt, ws_rt);
            } else {
                active_rt = ws_rt;
            }
            active_has_media = true;
        }
    }

    let cap_w = fw.y * active_op;
    let active_wet_opt = clamp(free_w * 1.45 + cap_w * 0.45, 0.0, 1.0);
    let wet_optical = max(active_wet_opt, max(below_aux.x, above_aux.x));
    let total_burnish = clamp(max(active_burnish, max(below_aux.y, above_aux.y)), 0.0, 1.0);

    // Warm natural cotton paper spectrum (measured external reflectance -> inverse Saunderson ->
    // internal reflectance for exact Kubelka-Munk layering -> forward Saunderson k2(w)).
    let k1 = 0.026;
    let k2_dry = saunderson_k2_for_water(0.0);
    let sheet_tone = 1.0 + (macro_rg.g - 0.5) * 0.022;
    let wet_paper_darken = 1.0 - 0.048 * smoothstep(0.0, 0.55, max(free_w + cap_w, wet_optical * 0.45));
    let paper_ext_lo = clamp(support_u.paper_refl_lo * (sheet_tone * wet_paper_darken), vec4<f32>(0.0), vec4<f32>(1.0));
    let paper_ext_hi = clamp(support_u.paper_refl_hi * (sheet_tone * wet_paper_darken), vec4<f32>(0.0), vec4<f32>(1.0));

    var refl_lo: vec4<f32>;
    var refl_hi: vec4<f32>;
    if (!tile_has_below && !tile_has_above && !active_has_media && wet_optical <= 0.0) {
        // Bare dry cotton paper: `saunderson_apply4(saunderson_inverse4(paper_ext, k1, k2_dry), k1, k2_dry) == paper_ext`.
        refl_lo = paper_ext_lo;
        refl_hi = paper_ext_hi;
    } else {
        let paper_int_lo = saunderson_inverse4(paper_ext_lo, k1, k2_dry);
        let paper_int_hi = saunderson_inverse4(paper_ext_hi, k1, k2_dry);

        var refl_internal = array<vec4<f32>, 2>(paper_int_lo, paper_int_hi);
        if (tile_has_below || tile_has_above || active_has_media) {
            refl_internal = compose_three_levels_over_paper(
                paper_int_lo,
                paper_int_hi,
                below_rt,
                active_rt,
                above_rt,
                comp_u.active_blend_mode,
                tile_has_below,
                active_has_media,
                tile_has_above,
            );
        }

        // Continuous Saunderson boundary shift `k2(w)` (smooth matte-to-satin wet darkening, zero dry pop!).
        let k2 = saunderson_k2_for_water(wet_optical);
        refl_lo = saunderson_apply4(refl_internal[0], k1, k2);
        refl_hi = saunderson_apply4(refl_internal[1], k1, k2);
    }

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
        let b1 = max(dot(n_burn, half_v), 0.0);
        let b2 = b1 * b1;
        let b4 = b2 * b2;
        let b8 = b4 * b4;
        let burn_lobe = b8 * b8;
        let burn_sheen = (0.010 + 0.085 * burn_lobe) * smoothstep(0.04, 0.85, total_burnish) * (0.65 + 0.35 * paper_h);
        color_p3 = clamp(color_p3 + vec3<f32>(0.76, 0.75, 0.73) * burn_sheen, vec3<f32>(0.0), vec3<f32>(1.0));
    }

    // Subtle wet specular sheen modulated by fluid meniscus normal, oblique light & gravity tilt.
    if (free_w > 0.02) {
        let wr = sh_fw[s_idx + 1u];
        let wl = sh_fw[s_idx - 1u];
        let wd = sh_fw[s_idx + 18u];
        let wu = sh_fw[s_idx - 18u];
        let n_meniscus = normalize(vec3<f32>(
            (wl - wr) * 1.9 - comp_u.gravity.x * 0.14,
            (wu - wd) * 1.9 - comp_u.gravity.y * 0.14,
            1.0,
        ));
        let n_wet = normalize(mix(n_paper, n_meniscus, smoothstep(0.04, 0.35, free_w)));
        let s1 = max(dot(n_wet, half_v), 0.0);
        let s2 = s1 * s1;
        let s4 = s2 * s2;
        let s8 = s4 * s4;
        let s16 = s8 * s8;
        let s32 = s16 * s16;
        let spec_lobe = s32 * s8 * s4;
        let wet_sheen = (0.018 + 0.13 * spec_lobe) * smoothstep(0.03, 0.42, free_w);
        color_p3 = clamp(color_p3 + vec3<f32>(0.97, 0.985, 1.0) * wet_sheen, vec3<f32>(0.0), vec3<f32>(1.0));
    }

    // Auxiliary Moisture Map visualization (`RenderMode::MoistureMap`).
    if (comp_u.render_mode == 1u) {
        var evap_e = 0.0;
        if (full_slot != UNALLOCATED_SLOT) {
            let zword = fluid_full[full_tile_px_idx(full_slot, lx, ly)];
            if (zword != 0u) {
                evap_e = clamp(unpack2x16float(zword).y, 0.0, 1.0) * active_op;
            }
        }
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

    var mask_cov = 0.0;
    if (entry.mask_slot != UNALLOCATED_SLOT) {
        mask_cov = unpack_mask_byte(mask_buf[mask_tile_word_idx(entry.mask_slot, lx, ly)], lx);
    }
    textureStore(out_composite, pix_i, vec4<f32>(color_p3, 1.0 + mask_cov));
}
