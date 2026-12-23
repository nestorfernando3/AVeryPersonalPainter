// Shared WGSL structs, packed f16 storage tile helpers, physical cotton paper
// sampling with deterministic 4K anti-tiling variation, 16-slot 8-band Kubelka-Munk math,
// and observational insoluble graphite optics.

const UNALLOCATED_SLOT: u32 = 0xFFFFFFFFu;
const TILE_SIZE: u32 = 64u;
const HALF_TILE_SIZE: u32 = 32u;

const TILE_FLAG_ACTIVE_WET: u32 = 1u << 0u;
const TILE_FLAG_DIRTY_COMPOSITE: u32 = 1u << 1u;
const TILE_FLAG_HAS_DRY_PAINT: u32 = 1u << 2u;
const TILE_FLAG_DRY_RT_NEEDS_INIT: u32 = 1u << 3u;
const TILE_FLAG_HAS_GRAPHITE: u32 = 1u << 4u;
const TILE_FLAG_HAS_MASK: u32 = 1u << 5u;

const DAB_FLAG_STROKE_START: u32 = 1u << 0u;
const DAB_FLAG_STROKE_END: u32 = 1u << 1u;
const DAB_FLAG_LIFTING: u32 = 1u << 2u;
const DAB_FLAG_DRY_MEDIA: u32 = 1u << 3u;
const DAB_FLAG_ERASE_GRAPHITE: u32 = 1u << 4u;
const DAB_FLAG_CHISEL_FLAT: u32 = 1u << 5u;
const DAB_FLAG_FILBERT: u32 = 1u << 6u;
const DAB_FLAG_FAN_BRISTLES: u32 = 1u << 7u;
const DAB_FLAG_DRY_BRISTLE: u32 = 1u << 8u;
const DAB_FLAG_SPLATTER: u32 = 1u << 9u;
const DAB_FLAG_GOUACHE_BODY: u32 = 1u << 10u;
const DAB_FLAG_SUMI_INK: u32 = 1u << 11u;
const DAB_FLAG_DIP_PEN: u32 = 1u << 12u;
const DAB_FLAG_CHARCOAL: u32 = 1u << 13u;
const DAB_FLAG_MASK_APPLY: u32 = 1u << 14u;
const DAB_FLAG_MASK_REMOVE: u32 = 1u << 15u;
const DAB_FLAG_MIRRORED: u32 = 1u << 16u;

const TOOL_WATERCOLOR_ROUND: u32 = 0u;
const TOOL_WATER_BRUSH: u32 = 1u;
const TOOL_ABSORBENT_SPONGE: u32 = 2u;
const TOOL_WATERCOLOR_MOP: u32 = 3u;
const TOOL_WATERCOLOR_FLAT: u32 = 4u;
const TOOL_WATERCOLOR_LINER: u32 = 5u;
const TOOL_GRAPHITE_2H: u32 = 6u;
const TOOL_GRAPHITE_2B: u32 = 7u;
const TOOL_GRAPHITE_6B: u32 = 8u;
const TOOL_KNEADED_ERASER: u32 = 9u;
const TOOL_WATERCOLOR_FILBERT: u32 = 10u;
const TOOL_WATERCOLOR_FAN: u32 = 11u;
const TOOL_WATERCOLOR_DRY_BRISTLE: u32 = 12u;
const TOOL_WATERCOLOR_SPLATTER: u32 = 13u;
const TOOL_GOUACHE_OPAQUE: u32 = 14u;
const TOOL_SUMI_CALLIGRAPHY: u32 = 15u;
const TOOL_DIP_PEN_INK: u32 = 16u;
const TOOL_WILLOW_CHARCOAL: u32 = 17u;
const TOOL_MASKING_FLUID: u32 = 18u;
const TOOL_MASK_REMOVER: u32 = 19u;

// Masking-fluid reserve (ADR-0009): a pixel whose dried latex coverage reaches this threshold is
// sealed. Brush dabs neither deposit nor lift there, and every water/pigment face touching it is
// a zero-flux reflective wall, exactly like the walls toward unallocated tiles.
const MASK_SEAL_THRESHOLD: f32 = 0.5;

const DRYING_NORMAL: u32 = 0u;
const DRYING_PAUSED: u32 = 1u;
const DRYING_INSTANT_BURST: u32 = 2u;
const DRYING_CONSOLIDATE_ALL: u32 = 3u;
const DRYING_MODE_MASK: u32 = 0xFFFFu;
// Set in the upper bits of `SimUniforms.drying_mode` iff at least one tile on the active layer
// currently holds a masking-fluid reserve (`SparseTileManager::has_any_mask()`). Allows simulation
// kernels to uniformly short-circuit all mask lookups when no masking fluid exists on the layer.
const SIM_FLAG_HAS_MASK: u32 = 1u << 16u;

const LAYER_BLEND_NORMAL: u32 = 0u;
const LAYER_BLEND_MULTIPLY_GLAZE: u32 = 1u;
const LAYER_BLEND_SCREEN_LIGHT: u32 = 2u;

const TILE_STAT_EDGE_TOP: u32 = 1u << 0u;
const TILE_STAT_EDGE_RIGHT: u32 = 1u << 1u;
const TILE_STAT_EDGE_BOTTOM: u32 = 1u << 2u;
const TILE_STAT_EDGE_LEFT: u32 = 1u << 3u;
const TILE_STAT_HAS_WET_PIGMENT: u32 = 1u << 4u;
// Bits 8..11 record whether settled_conc bank b (0..3) still has nonzero mass on this tile.
const TILE_STAT_HAS_SETTLED_SHIFT: u32 = 8u;
// Bits 12..15 record whether settled_conc bank b (0..3) was inspected by transport/bake.
const TILE_STAT_CHECKED_SETTLED_SHIFT: u32 = 12u;

// Reference simulation frequency (60 Hz) for rate-independent dt normalization.
const REF_SIM_HZ: f32 = 60.0;
// Water contrast `|a-b| / (a+b)` at which a backrun starts and reaches full strength.
const BACKRUN_C0: f32 = 0.10;
const BACKRUN_C1: f32 = 0.40;
// Settling multiplier of a fully granulating pigment on paper crests, and its extra gain in pits.
const GRAN_BASE: f32 = 0.55;
const GRAN_VALLEY: f32 = 1.45;
// Sideways drift of suspended granulating pigment toward pits (px/step per unit of height).
const GRAN_DRIFT: f32 = 0.06;
// Pigment drift down a water gradient (backrun) and toward the evaporating edge, px/step.
const BACKRUN_PUSH: f32 = 0.45;
const EDGE_PUSH: f32 = 0.20;
// Share of the water velocity that suspended pigment follows on a level sheet: most of it lags in the
// paper tooth, so a new pass spreads its water without sweeping the previous one away.
const PIGMENT_CARRY: f32 = 0.32;
// Extra evaporation at a wash's contact line relative to the sheet's damp outer rim.
const CONTACT_RIM_EVAP: f32 = 0.40;
// Share of wet-in-wet diffusion that still crosses a pinned contact line (softness of a dry edge).
const CONTACT_LINE_BLEED: f32 = 0.10;
// Inverse physical period (1 / 286 mm) of the baked 256x256 paper macro-noise & anisotropy map.
const INV_MACRO_NOISE_MM: f32 = 1.0 / 286.0;

struct TileEntry {
    fluid_half_slot: u32,
    fluid_full_slot: u32,
    dry_rt_slot: u32,
    graphite_slot: u32,
    wet_conc_slots: vec4<u32>,
    settled_slots: vec4<u32>,
    flags: u32,
    // Masking-fluid `R8` slot (4 pixels packed per `u32`, 1024 words per tile), ADR-0009.
    mask_slot: u32,
    _pad1: u32,
    _pad2: u32,
};

struct SupportUniform {
    paper_refl_lo: vec4<f32>,
    paper_refl_hi: vec4<f32>,
    // [px_per_mm, tile_physical_mm, absorbency, sizing]
    phys_params: vec4<f32>,
    // [height_center, height_gain, warmth, seed_f32]
    grain_params: vec4<f32>,
};

struct PigmentGpu {
    k_lo: vec4<f32>,
    k_hi: vec4<f32>,
    s_lo: vec4<f32>,
    s_hi: vec4<f32>,
    // [granulation, staining, transparency, density_weight]
    phys_a: vec4<f32>,
    // [diffusion_rate, 0, 0, 0]
    phys_b: vec4<f32>,
};

struct PigmentTable {
    slots: array<PigmentGpu, 16>,
};

struct SimUniforms {
    canvas_w: u32,
    canvas_h: u32,
    grid_w: u32,
    grid_h: u32,

    gravity: vec2<f32>,
    dt_sec: f32,
    drying_rate: f32,

    granulation_strength: f32,
    edge_darkening_strength: f32,
    backrun_strength: f32,
    rewet_rate: f32,

    drying_mode: u32,
    paper_seed: u32,
    active_count: u32,
    step_index: u32,
};

struct SpectralPair8 {
    r_lo: vec4<f32>,
    r_hi: vec4<f32>,
    t_lo: vec4<f32>,
    t_hi: vec4<f32>,
};

fn identity_spectral_pair() -> SpectralPair8 {
    return SpectralPair8(
        vec4<f32>(0.0),
        vec4<f32>(0.0),
        vec4<f32>(1.0),
        vec4<f32>(1.0),
    );
}

fn pack_rgba16f(v: vec4<f32>) -> vec2<u32> {
    let clamped = clamp(v, vec4<f32>(-65000.0), vec4<f32>(65000.0));
    return vec2<u32>(pack2x16float(clamped.xy), pack2x16float(clamped.zw));
}

fn unpack_rgba16f(p: vec2<u32>) -> vec4<f32> {
    return vec4<f32>(unpack2x16float(p.x), unpack2x16float(p.y));
}

fn pack_rg16f(v: vec2<f32>) -> u32 {
    let clamped = clamp(v, vec2<f32>(-65000.0), vec2<f32>(65000.0));
    return pack2x16float(clamped);
}

fn unpack_rg16f(p: u32) -> vec2<f32> {
    return unpack2x16float(p);
}

// Unbiased IEEE-754 binary16 stochastic rounding for non-negative scalars (`v in [0, 65000]`).
// Eliminates high-Hz (`120+ Hz`) underflow stalls when per-step settling/rewetting deltas fall
// below half an `f16` ULP while returning `v` untouched whenever `v` is already `f16`-exact.
fn stochastic_round_f16_scalar(v_in: f32, r01: f32) -> f32 {
    let v = clamp(v_in, 0.0, 65000.0);
    if (v <= 0.0) {
        return 0.0;
    }
    let bits = pack2x16float(vec2<f32>(v, 0.0)) & 0xFFFFu;
    let q = unpack2x16float(bits).x;
    if (v == q) {
        return q;
    }
    var lo = q;
    var hi = q;
    if (v > q) {
        if (bits < 0x7BFFu) {
            hi = unpack2x16float(bits + 1u).x;
        }
    } else {
        if (bits > 0u) {
            lo = unpack2x16float(bits - 1u).x;
        }
    }
    let span = hi - lo;
    if (span <= 0.0) {
        return q;
    }
    let frac = clamp((v - lo) / span, 0.0, 1.0);
    return select(lo, hi, r01 < frac);
}

fn stochastic_round_f16_vec4(v: vec4<f32>, r01: vec4<f32>) -> vec4<f32> {
    return vec4<f32>(
        stochastic_round_f16_scalar(v.x, r01.x),
        stochastic_round_f16_scalar(v.y, r01.y),
        stochastic_round_f16_scalar(v.z, r01.z),
        stochastic_round_f16_scalar(v.w, r01.w),
    );
}

fn hash21(p: vec2<f32>, seed: u32) -> f32 {
    let ip = vec2<u32>(bitcast<u32>(i32(floor(p.x))), bitcast<u32>(i32(floor(p.y))));
    var n = ip.x * 374761393u + ip.y * 668265263u + seed * 2246822519u;
    n = (n ^ (n >> 13u)) * 1274126177u;
    n = n ^ (n >> 16u);
    return f32(n & 0x00FFFFFFu) / 16777215.0;
}

fn value_noise_2d(p: vec2<f32>, seed: u32) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    let a = hash21(i + vec2<f32>(0.0, 0.0), seed);
    let b = hash21(i + vec2<f32>(1.0, 0.0), seed);
    let c = hash21(i + vec2<f32>(0.0, 1.0), seed);
    let d = hash21(i + vec2<f32>(1.0, 1.0), seed);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// On a level sheet a wash stops at its contact line: paper beyond it is only damp (`wet_mask` from
// capillary creep stays <= 0.85), so free water and suspended pigment must not cross into it. Without
// this, one capillary-wet pixel lets the whole puddle jet out as a tentacle. Tilt releases the pin.
fn contact_line_mobility(m_p: f32, m_q: f32, grav_mag: f32) -> f32 {
    let inside_wash = smoothstep(0.86, 0.96, min(m_p, m_q));
    return mix(inside_wash, 1.0, smoothstep(0.02, 0.15, grav_mag));
}

// Half-resolution counterpart: on a level sheet, paper that is damp but holds no free water is a wall.
fn is_pinned_damp_cell(free_w: f32, wet_m: f32, gravity: vec2<f32>) -> bool {
    return free_w < 0.02 && wet_m < 0.90 && dot(gravity, gravity) < 0.0025;
}

// Backruns need a wet front invading a wash that has already lost its sheen. Between two passes of
// similar or generous wetness the push is zero, otherwise every new stroke sweeps the last one away.
fn backrun_gate(w_p: f32, w_q: f32) -> f32 {
    let lo = min(w_p, w_q);
    let contrast = abs(w_p - w_q) / (w_p + w_q + 0.0001);
    return smoothstep(BACKRUN_C0, BACKRUN_C1, contrast) * (1.0 - smoothstep(0.08, 0.26, lo));
}

// Granulating pigment gathers in paper pits as separate specks. Paper valleys alone form a connected
// net, so flocculation noise breaks them up.
fn granulation_settle_bias(paper_h: f32, px: vec2<f32>) -> f32 {
    let valley = pow(clamp(1.0 - paper_h, 0.0, 1.0), 1.40);
    let floc = value_noise_2d(px * 0.46, 0x6A09E667u) * 0.6 + value_noise_2d(px * 0.19 + vec2<f32>(11.7, 5.3), 0xBB67AE85u) * 0.4;
    return GRAN_BASE + GRAN_VALLEY * valley * (0.30 + 1.40 * smoothstep(0.30, 0.72, floc));
}

fn low_freq_sheet_variation(mm: vec2<f32>, seed: u32) -> f32 {
    let n1 = value_noise_2d(mm * 0.028, seed ^ 0x19B4A31Du);
    let n2 = value_noise_2d(mm * 0.073 + vec2<f32>(17.3, 9.1), seed ^ 0x5E2174A9u);
    let n3 = value_noise_2d(mm * 0.165 + vec2<f32>(3.7, 29.4), seed ^ 0x8F4C103Bu);
    return 0.50 * n1 + 0.32 * n2 + 0.18 * n3;
}

// Sample physical cotton support at canvas pixel `px` using physical `px/mm`
// scaling plus deterministic low-frequency sheet variation to prevent 4K tiling artifacts.
// Returns `vec3(height, absorbency, micro_roughness)`.
fn sample_paper_support(
    px: vec2<f32>,
    support_u: SupportUniform,
    paper_seed: u32,
    height_tex: texture_2d<f32>,
    aux_tex: texture_2d<f32>,
    samp: sampler,
) -> vec3<f32> {
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = px * inv_px_per_mm;

    let uv_main = mm * inv_tile_mm;
    // Irrational-angle secondary octave completely eliminates periodic grid harmonics across 4K.
    let rot_mm = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y);
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = rot_mm * (inv_tile_mm * 0.6993007) + seed_off;

    let raw_h_main = textureSampleLevel(height_tex, samp, uv_main, 0.0).r;
    let raw_h_break = textureSampleLevel(height_tex, samp, uv_break, 0.0).r;
    let aux_main = textureSampleLevel(aux_tex, samp, uv_main, 0.0).rg;

    let h_center = support_u.grain_params.x;
    let h_gain = support_u.grain_params.y;
    let cal_main = clamp(0.5 + (raw_h_main - h_center) * h_gain, 0.02, 0.98);
    let cal_break = clamp(0.5 + (raw_h_break - h_center) * h_gain, 0.02, 0.98);
    let macro_var = low_freq_sheet_variation(mm, paper_seed);

    let height = clamp(cal_main * 0.80 + cal_break * 0.20 + (macro_var - 0.5) * 0.18, 0.02, 0.98);
    let absorbency = clamp(aux_main.r + (0.5 - height) * 0.14 + (macro_var - 0.5) * 0.08, 0.10, 0.98);
    let micro_rough = clamp(aux_main.g * 0.85 + 0.15 * (1.0 - abs(height - 0.5) * 2.0), 0.0, 1.0);
    return vec3<f32>(height, absorbency, micro_rough);
}

// Height-only cotton support sample with precomputed `macro_var` and pre-rotated UV coordinates
// (used for 5-tap raking-light normal stencils so `low_freq_sheet_variation` runs ONCE instead of 5x!).
fn sample_paper_height_uv(
    uv_main: vec2<f32>,
    uv_break: vec2<f32>,
    h_center: f32,
    h_gain: f32,
    macro_offset: f32,
    height_tex: texture_2d<f32>,
    samp: sampler,
) -> f32 {
    let raw_h_main = textureSampleLevel(height_tex, samp, uv_main, 0.0).r;
    let raw_h_break = textureSampleLevel(height_tex, samp, uv_break, 0.0).r;
    let cal_main = clamp(0.5 + (raw_h_main - h_center) * h_gain, 0.02, 0.98);
    let cal_break = clamp(0.5 + (raw_h_break - h_center) * h_gain, 0.02, 0.98);
    return clamp(cal_main * 0.80 + cal_break * 0.20 + macro_offset, 0.02, 0.98);
}

// Height-only cotton support sample (identical to `sample_paper_support().x`, skipping `aux_tex` lookup).
fn sample_paper_height(
    px: vec2<f32>,
    support_u: SupportUniform,
    paper_seed: u32,
    height_tex: texture_2d<f32>,
    samp: sampler,
) -> f32 {
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = px * inv_px_per_mm;

    let uv_main = mm * inv_tile_mm;
    let rot_mm = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y);
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = rot_mm * (inv_tile_mm * 0.6993007) + seed_off;
    let macro_var = low_freq_sheet_variation(mm, paper_seed);

    return sample_paper_height_uv(
        uv_main,
        uv_break,
        support_u.grain_params.x,
        support_u.grain_params.y,
        (macro_var - 0.5) * 0.18,
        height_tex,
        samp,
    );
}

// Sample baked 256x256 tileable paper macro-noise & nematic fiber anisotropy texture:
//   .x = macro_var in [0, 1] (replaces 12-hash low_freq_sheet_variation)
//   .y = secondary sheet tone variation in [0, 1]
//   .z = fiber anisotropy c2 = coherence * cos(2*theta) in [-1, 1]
//   .w = fiber anisotropy s2 = coherence * sin(2*theta) in [-1, 1]
fn sample_paper_macro_aniso(
    mm: vec2<f32>,
    macro_tex: texture_2d<f32>,
    samp: sampler,
) -> vec4<f32> {
    let raw = textureSampleLevel(macro_tex, samp, mm * INV_MACRO_NOISE_MM, 0.0);
    return vec4<f32>(raw.x, raw.y, raw.z * 2.0 - 1.0, raw.w * 2.0 - 1.0);
}

// Physical cotton support sample using the baked 256x256 macro-noise texture (zero hash21!).
// Returns `vec3(height, absorbency, micro_roughness)`.
fn sample_paper_support_baked(
    px: vec2<f32>,
    support_u: SupportUniform,
    height_tex: texture_2d<f32>,
    aux_tex: texture_2d<f32>,
    macro_tex: texture_2d<f32>,
    samp: sampler,
) -> vec3<f32> {
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = px * inv_px_per_mm;

    let uv_main = mm * inv_tile_mm;
    let rot_mm = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y);
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = rot_mm * (inv_tile_mm * 0.6993007) + seed_off;

    let raw_h_main = textureSampleLevel(height_tex, samp, uv_main, 0.0).r;
    let raw_h_break = textureSampleLevel(height_tex, samp, uv_break, 0.0).r;
    let aux_main = textureSampleLevel(aux_tex, samp, uv_main, 0.0).rg;
    let macro_var = textureSampleLevel(macro_tex, samp, mm * INV_MACRO_NOISE_MM, 0.0).r;

    let h_center = support_u.grain_params.x;
    let h_gain = support_u.grain_params.y;
    let cal_main = clamp(0.5 + (raw_h_main - h_center) * h_gain, 0.02, 0.98);
    let cal_break = clamp(0.5 + (raw_h_break - h_center) * h_gain, 0.02, 0.98);

    let height = clamp(cal_main * 0.80 + cal_break * 0.20 + (macro_var - 0.5) * 0.18, 0.02, 0.98);
    let absorbency = clamp(aux_main.r + (0.5 - height) * 0.14 + (macro_var - 0.5) * 0.08, 0.10, 0.98);
    let micro_rough = clamp(aux_main.g * 0.85 + 0.15 * (1.0 - abs(height - 0.5) * 2.0), 0.0, 1.0);
    return vec3<f32>(height, absorbency, micro_rough);
}

// Physical cotton support + nematic fiber anisotropy `c2` using a SINGLE baked `macro_tex` fetch.
// Returns `vec4(height, absorbency, micro_roughness, c2)`.
fn sample_paper_support_aniso_baked(
    px: vec2<f32>,
    support_u: SupportUniform,
    height_tex: texture_2d<f32>,
    aux_tex: texture_2d<f32>,
    macro_tex: texture_2d<f32>,
    samp: sampler,
) -> vec4<f32> {
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = px * inv_px_per_mm;

    let uv_main = mm * inv_tile_mm;
    let rot_mm = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y);
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = rot_mm * (inv_tile_mm * 0.6993007) + seed_off;

    let raw_h_main = textureSampleLevel(height_tex, samp, uv_main, 0.0).r;
    let raw_h_break = textureSampleLevel(height_tex, samp, uv_break, 0.0).r;
    let aux_main = textureSampleLevel(aux_tex, samp, uv_main, 0.0).rg;
    let raw_macro = textureSampleLevel(macro_tex, samp, mm * INV_MACRO_NOISE_MM, 0.0);
    let macro_var = raw_macro.r;
    let c2 = raw_macro.z * 2.0 - 1.0;

    let h_center = support_u.grain_params.x;
    let h_gain = support_u.grain_params.y;
    let cal_main = clamp(0.5 + (raw_h_main - h_center) * h_gain, 0.02, 0.98);
    let cal_break = clamp(0.5 + (raw_h_break - h_center) * h_gain, 0.02, 0.98);

    let height = clamp(cal_main * 0.80 + cal_break * 0.20 + (macro_var - 0.5) * 0.18, 0.02, 0.98);
    let absorbency = clamp(aux_main.r + (0.5 - height) * 0.14 + (macro_var - 0.5) * 0.08, 0.10, 0.98);
    let micro_rough = clamp(aux_main.g * 0.85 + 0.15 * (1.0 - abs(height - 0.5) * 2.0), 0.0, 1.0);
    return vec4<f32>(height, absorbency, micro_rough, c2);
}

// Height-only cotton support sample using the baked 256x256 macro-noise texture (zero hash21!).
fn sample_paper_height_baked(
    px: vec2<f32>,
    support_u: SupportUniform,
    height_tex: texture_2d<f32>,
    macro_tex: texture_2d<f32>,
    samp: sampler,
) -> f32 {
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = px * inv_px_per_mm;

    let uv_main = mm * inv_tile_mm;
    let rot_mm = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y);
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = rot_mm * (inv_tile_mm * 0.6993007) + seed_off;
    let macro_var = textureSampleLevel(macro_tex, samp, mm * INV_MACRO_NOISE_MM, 0.0).r;

    return sample_paper_height_uv(
        uv_main,
        uv_break,
        support_u.grain_params.x,
        support_u.grain_params.y,
        (macro_var - 0.5) * 0.18,
        height_tex,
        samp,
    );
}

// Height + nematic fiber anisotropy `(height, c2, s2)` using the baked 256x256 macro-noise map.
fn sample_paper_height_aniso_baked(
    px: vec2<f32>,
    support_u: SupportUniform,
    height_tex: texture_2d<f32>,
    macro_tex: texture_2d<f32>,
    samp: sampler,
) -> vec3<f32> {
    let inv_px_per_mm = 1.0 / max(support_u.phys_params.x, 0.5);
    let inv_tile_mm = 1.0 / max(support_u.phys_params.y, 4.0);
    let mm = px * inv_px_per_mm;

    let uv_main = mm * inv_tile_mm;
    let rot_mm = vec2<f32>(0.7986355 * mm.x - 0.6018150 * mm.y, 0.6018150 * mm.x + 0.7986355 * mm.y);
    let seed_off = vec2<f32>(support_u.grain_params.w * 0.37, support_u.grain_params.w * 0.71);
    let uv_break = rot_mm * (inv_tile_mm * 0.6993007) + seed_off;
    let macro_aniso = sample_paper_macro_aniso(mm, macro_tex, samp);

    let h = sample_paper_height_uv(
        uv_main,
        uv_break,
        support_u.grain_params.x,
        support_u.grain_params.y,
        (macro_aniso.x - 0.5) * 0.18,
        height_tex,
        samp,
    );
    return vec3<f32>(h, macro_aniso.z, macro_aniso.w);
}

// Compute pixel element offset for a full-res 64x64 `vec2<f32>` water slab (4096 pixels/tile).
fn full_tile_px_idx(slot: u32, lx: u32, ly: u32) -> u32 {
    return slot * 4096u + ly * TILE_SIZE + lx;
}

// Compute packed `u32` base offset for a full-res 64x64 tile pixel (2 u32s per pixel = 8192 u32s/tile).
fn full_tile_u32_idx(slot: u32, lx: u32, ly: u32) -> u32 {
    return (slot * 4096u + ly * TILE_SIZE + lx) * 2u;
}

// Compute packed `u32` base offset for a half-res 32x32 tile cell (2 u32s per cell = 2048 u32s/tile).
fn half_tile_u32_idx(slot: u32, hx: u32, hy: u32) -> u32 {
    return (slot * 1024u + hy * HALF_TILE_SIZE + hx) * 2u;
}

// Compute packed `u32` base offset for a DryRt 64x64 tile pixel (8 u32s per pixel = 32768 u32s/tile).
fn dry_rt_u32_idx(local_slot: u32, lx: u32, ly: u32) -> u32 {
    return (local_slot * 4096u + ly * TILE_SIZE + lx) * 8u;
}

// Compute the packed `u32` word holding a masking-fluid `R8` 64x64 tile pixel (1024 u32s/tile).
fn mask_tile_word_idx(slot: u32, lx: u32, ly: u32) -> u32 {
    return slot * 1024u + (ly * TILE_SIZE + lx) / 4u;
}

// Extract one pixel's masking-fluid coverage in `[0, 1]` from its packed `R8x4` word.
fn unpack_mask_byte(word: u32, lx: u32) -> f32 {
    return f32((word >> ((lx & 3u) * 8u)) & 0xFFu) * (1.0 / 255.0);
}

// Compute packed `u32` offset for a Graphite RG16F 64x64 tile pixel (1 u32 per pixel = 4096 u32s/tile).
fn graphite_tile_u32_idx(slot: u32, lx: u32, ly: u32) -> u32 {
    return slot * 4096u + ly * TILE_SIZE + lx;
}

// Exponentially stable 2-constant Kubelka-Munk for thickness-multiplied `(K, S)` per band.
fn km_band_rt(k_val: f32, s_val: f32) -> vec2<f32> {
    let ki = max(k_val, 0.0);
    let si = max(s_val, 0.0);
    if (ki + si < 1e-6) {
        return vec2<f32>(0.0, 1.0);
    }
    if (si < 1e-5) {
        return vec2<f32>(0.0, clamp(exp(-ki), 0.0, 1.0));
    }
    let a = 1.0 + ki / si;
    let b = sqrt(max(a * a - 1.0, 0.0));
    let bs = b * si;
    if (b < 1e-4) {
        let denom = 1.0 + si;
        return vec2<f32>(clamp(si / denom, 0.0, 1.0), clamp(1.0 / denom, 0.0, 1.0));
    }
    let e1 = exp(-bs);
    let e = e1 * e1;
    let denom = max((a + b) - (a - b) * e, 1e-6);
    let inv_denom = 1.0 / denom;
    let r = clamp((1.0 - e) * inv_denom, 0.0, 1.0);
    let t = clamp((2.0 * b * e1) * inv_denom, 0.0, 1.0);
    return vec2<f32>(r, t);
}

// Branchless 4-band vectorized Kubelka-Munk `(R, T)` returning `array(r_vec4, t_vec4)`.
// Eliminates 24 scalar branches per pixel while preserving exact Beer-Lambert & conservative limits.
fn km_vec4_rt(k_in: vec4<f32>, s_in: vec4<f32>) -> array<vec4<f32>, 2> {
    let ki = max(k_in, vec4<f32>(0.0));
    let si = max(s_in, vec4<f32>(0.0));
    let si_safe = max(si, vec4<f32>(1e-5));
    let a = vec4<f32>(1.0) + ki / si_safe;
    let b = sqrt(max(a * a - vec4<f32>(1.0), vec4<f32>(0.0)));
    let bs = b * si;
    let e1 = exp(-bs);
    let e = e1 * e1;
    let inv_denom = vec4<f32>(1.0) / max((a + b) - (a - b) * e, vec4<f32>(1e-6));
    var r = clamp((vec4<f32>(1.0) - e) * inv_denom, vec4<f32>(0.0), vec4<f32>(1.0));
    var t = clamp((2.0 * b * e1) * inv_denom, vec4<f32>(0.0), vec4<f32>(1.0));

    // Conservative pure-scattering limit (`b < 1e-4`).
    let low_b = b < vec4<f32>(1e-4);
    if (any(low_b)) {
        let inv_1ps = vec4<f32>(1.0) / (vec4<f32>(1.0) + si);
        r = select(r, clamp(si * inv_1ps, vec4<f32>(0.0), vec4<f32>(1.0)), low_b);
        t = select(t, clamp(inv_1ps, vec4<f32>(0.0), vec4<f32>(1.0)), low_b);
    }

    // Pure Beer-Lambert limit (`si < 1e-5`): almost never triggered for physical pigments.
    let low_s = si < vec4<f32>(1e-5);
    if (any(low_s)) {
        r = select(r, vec4<f32>(0.0), low_s);
        t = select(t, clamp(exp(-ki), vec4<f32>(0.0), vec4<f32>(1.0)), low_s);
    }

    // Zero-mass identity (`ki + si < 1e-6`).
    let zero_m = (ki + si) < vec4<f32>(1e-6);
    r = select(r, vec4<f32>(0.0), zero_m);
    t = select(t, vec4<f32>(1.0), zero_m);
    return array<vec4<f32>, 2>(r, t);
}

// Evaluate 8-band Kubelka-Munk `(R, T)` for all 16 pigment slots (4 banks x 4 slots).
fn km_layer_from_conc16(
    c0: vec4<f32>,
    c1: vec4<f32>,
    c2: vec4<f32>,
    c3: vec4<f32>,
    pigments: PigmentTable,
) -> SpectralPair8 {
    let b0 = max(c0, vec4<f32>(0.0));
    let b1 = max(c1, vec4<f32>(0.0));
    let b2 = max(c2, vec4<f32>(0.0));
    let b3 = max(c3, vec4<f32>(0.0));
    let s0 = b0.x + b0.y + b0.z + b0.w;
    let s1 = b1.x + b1.y + b1.z + b1.w;
    let s2 = b2.x + b2.y + b2.z + b2.w;
    let s3 = b3.x + b3.y + b3.z + b3.w;
    if (s0 + s1 + s2 + s3 < 1e-6) {
        return identity_spectral_pair();
    }

    var k_lo = vec4<f32>(0.0);
    var k_hi = vec4<f32>(0.0);
    var s_lo = vec4<f32>(0.0);
    var s_hi = vec4<f32>(0.0);

    if (s0 > 1e-6) {
        k_lo += b0.x * pigments.slots[0].k_lo + b0.y * pigments.slots[1].k_lo + b0.z * pigments.slots[2].k_lo + b0.w * pigments.slots[3].k_lo;
        k_hi += b0.x * pigments.slots[0].k_hi + b0.y * pigments.slots[1].k_hi + b0.z * pigments.slots[2].k_hi + b0.w * pigments.slots[3].k_hi;
        s_lo += b0.x * pigments.slots[0].s_lo + b0.y * pigments.slots[1].s_lo + b0.z * pigments.slots[2].s_lo + b0.w * pigments.slots[3].s_lo;
        s_hi += b0.x * pigments.slots[0].s_hi + b0.y * pigments.slots[1].s_hi + b0.z * pigments.slots[2].s_hi + b0.w * pigments.slots[3].s_hi;
    }
    if (s1 > 1e-6) {
        k_lo += b1.x * pigments.slots[4].k_lo + b1.y * pigments.slots[5].k_lo + b1.z * pigments.slots[6].k_lo + b1.w * pigments.slots[7].k_lo;
        k_hi += b1.x * pigments.slots[4].k_hi + b1.y * pigments.slots[5].k_hi + b1.z * pigments.slots[6].k_hi + b1.w * pigments.slots[7].k_hi;
        s_lo += b1.x * pigments.slots[4].s_lo + b1.y * pigments.slots[5].s_lo + b1.z * pigments.slots[6].s_lo + b1.w * pigments.slots[7].s_lo;
        s_hi += b1.x * pigments.slots[4].s_hi + b1.y * pigments.slots[5].s_hi + b1.z * pigments.slots[6].s_hi + b1.w * pigments.slots[7].s_hi;
    }
    if (s2 > 1e-6) {
        k_lo += b2.x * pigments.slots[8].k_lo + b2.y * pigments.slots[9].k_lo + b2.z * pigments.slots[10].k_lo + b2.w * pigments.slots[11].k_lo;
        k_hi += b2.x * pigments.slots[8].k_hi + b2.y * pigments.slots[9].k_hi + b2.z * pigments.slots[10].k_hi + b2.w * pigments.slots[11].k_hi;
        s_lo += b2.x * pigments.slots[8].s_lo + b2.y * pigments.slots[9].s_lo + b2.z * pigments.slots[10].s_lo + b2.w * pigments.slots[11].s_lo;
        s_hi += b2.x * pigments.slots[8].s_hi + b2.y * pigments.slots[9].s_hi + b2.z * pigments.slots[10].s_hi + b2.w * pigments.slots[11].s_hi;
    }
    if (s3 > 1e-6) {
        k_lo += b3.x * pigments.slots[12].k_lo + b3.y * pigments.slots[13].k_lo + b3.z * pigments.slots[14].k_lo + b3.w * pigments.slots[15].k_lo;
        k_hi += b3.x * pigments.slots[12].k_hi + b3.y * pigments.slots[13].k_hi + b3.z * pigments.slots[14].k_hi + b3.w * pigments.slots[15].k_hi;
        s_lo += b3.x * pigments.slots[12].s_lo + b3.y * pigments.slots[13].s_lo + b3.z * pigments.slots[14].s_lo + b3.w * pigments.slots[15].s_lo;
        s_hi += b3.x * pigments.slots[12].s_hi + b3.y * pigments.slots[13].s_hi + b3.z * pigments.slots[14].s_hi + b3.w * pigments.slots[15].s_hi;
    }

    let rt_lo = km_vec4_rt(k_lo, s_lo);
    let rt_hi = km_vec4_rt(k_hi, s_hi);
    return SpectralPair8(rt_lo[0], rt_hi[0], rt_lo[1], rt_hi[1]);
}

// Neutral-warm observational graphite optical layer `(K_g, S_g)` seated directly on cotton fibers,
// underneath watercolor glazes within the same layer (ADR-0004).
fn km_graphite_layer(density: f32, burnish: f32) -> SpectralPair8 {
    let d = clamp(density, 0.0, 4.5);
    if (d < 1e-5) {
        return identity_spectral_pair();
    }
    let b = clamp(burnish, 0.0, 1.0);
    let charcoal_matte = (1.0 - smoothstep(0.0, 0.12, b)) * smoothstep(1.2, 2.8, d);
    let k_lo = vec4<f32>(1.42, 1.35, 1.30, 1.26) * (d * (1.0 + 0.14 * charcoal_matte));
    let k_hi = vec4<f32>(1.24, 1.22, 1.20, 1.19) * (d * (1.0 + 0.14 * charcoal_matte));
    let s_base = (mix(0.048, 0.018, charcoal_matte) + 0.082 * b) * d;
    let s_lo = vec4<f32>(s_base * 0.96, s_base * 0.98, s_base, s_base * 1.01);
    let s_hi = vec4<f32>(s_base * 1.02, s_base * 1.03, s_base * 1.03, s_base * 1.02);

    let rt_lo = km_vec4_rt(k_lo, s_lo);
    let rt_hi = km_vec4_rt(k_hi, s_hi);
    return SpectralPair8(rt_lo[0], rt_hi[0], rt_lo[1], rt_hi[1]);
}

// Energy-conserving optical glaze intensity scaling (`opacity` in `[0, 1]`).
fn scale_spectral_pair_opacity(pair: SpectralPair8, opacity: f32) -> SpectralPair8 {
    let a = clamp(opacity, 0.0, 1.0);
    if (a >= 0.999) {
        return pair;
    }
    if (a <= 0.001) {
        return identity_spectral_pair();
    }
    return SpectralPair8(
        pair.r_lo * a,
        pair.r_hi * a,
        mix(vec4<f32>(1.0), pair.t_lo, a),
        mix(vec4<f32>(1.0), pair.t_hi, a),
    );
}

// Kubelka (1948) stratified composition of `top` layered over `bottom`.
fn kubelka_compose_8(bottom: SpectralPair8, top: SpectralPair8) -> SpectralPair8 {
    let r1_lo = clamp(bottom.r_lo, vec4<f32>(0.0), vec4<f32>(0.9999));
    let t1_lo = clamp(bottom.t_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let r2_lo = clamp(top.r_lo, vec4<f32>(0.0), vec4<f32>(0.9999));
    let t2_lo = clamp(top.t_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let d_lo = max(vec4<f32>(1.0) - r1_lo * r2_lo, vec4<f32>(1e-5));

    let r1_hi = clamp(bottom.r_hi, vec4<f32>(0.0), vec4<f32>(0.9999));
    let t1_hi = clamp(bottom.t_hi, vec4<f32>(0.0), vec4<f32>(1.0));
    let r2_hi = clamp(top.r_hi, vec4<f32>(0.0), vec4<f32>(0.9999));
    let t2_hi = clamp(top.t_hi, vec4<f32>(0.0), vec4<f32>(1.0));
    let d_hi = max(vec4<f32>(1.0) - r1_hi * r2_hi, vec4<f32>(1e-5));

    return SpectralPair8(
        clamp(r2_lo + (t2_lo * t2_lo * r1_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0)),
        clamp(r2_hi + (t2_hi * t2_hi * r1_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0)),
        clamp((t1_lo * t2_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0)),
        clamp((t1_hi * t2_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0)),
    );
}

// Spectral layer blend mode compositor shared across level caches, dirty-tile compositor, and GPU merge:
//   0 = Normal:        exact Kubelka (1948) stratified glazing.
//   1 = MultiplyGlaze: pure subtractive transparent glaze (`R_eff = R_top * 0.12`, `T_eff = T_top^2`)
//                      deepening shadows richly without milky scatter haze.
//   2 = ScreenLight:   luminous optical screen lift (`1 - (1 - R_bot) * (1 - lift * src_top)`)
//                      lifting reflectance smoothly toward sunlit paper white while preserving grain.
fn compose_spectral_blend(bottom: SpectralPair8, top: SpectralPair8, blend_mode: u32) -> SpectralPair8 {
    if (blend_mode == LAYER_BLEND_MULTIPLY_GLAZE) {
        let glaze_top = SpectralPair8(
            clamp(top.r_lo * 0.12, vec4<f32>(0.0), vec4<f32>(0.9999)),
            clamp(top.r_hi * 0.12, vec4<f32>(0.0), vec4<f32>(0.9999)),
            clamp(top.t_lo * top.t_lo, vec4<f32>(0.0), vec4<f32>(1.0)),
            clamp(top.t_hi * top.t_hi, vec4<f32>(0.0), vec4<f32>(1.0)),
        );
        return kubelka_compose_8(bottom, glaze_top);
    }

    if (blend_mode == LAYER_BLEND_SCREEN_LIGHT) {
        let r_bot_lo = clamp(bottom.r_lo, vec4<f32>(0.0), vec4<f32>(0.96));
        let r_bot_hi = clamp(bottom.r_hi, vec4<f32>(0.0), vec4<f32>(0.96));
        let t_bot_lo = clamp(bottom.t_lo, vec4<f32>(0.0), vec4<f32>(1.0));
        let t_bot_hi = clamp(bottom.t_hi, vec4<f32>(0.0), vec4<f32>(1.0));

        let r_top_lo = clamp(top.r_lo, vec4<f32>(0.0), vec4<f32>(0.96));
        let r_top_hi = clamp(top.r_hi, vec4<f32>(0.0), vec4<f32>(0.96));
        let t_top_lo = clamp(top.t_lo, vec4<f32>(0.0), vec4<f32>(1.0));
        let t_top_hi = clamp(top.t_hi, vec4<f32>(0.0), vec4<f32>(1.0));

        let cov_lo = clamp(vec4<f32>(1.0) - t_top_lo + r_top_lo, vec4<f32>(0.0), vec4<f32>(1.0));
        let cov_hi = clamp(vec4<f32>(1.0) - t_top_hi + r_top_hi, vec4<f32>(0.0), vec4<f32>(1.0));
        let top_cov = max(
            max(max(cov_lo.x, cov_lo.y), max(cov_lo.z, cov_lo.w)),
            max(max(cov_hi.x, cov_hi.y), max(cov_hi.z, cov_hi.w)),
        );
        if (top_cov < 1e-5) {
            return bottom;
        }

        // Evaluate luminous top-layer contribution (covers both opaque scattering and transparent washes).
        let illum_lo = clamp(r_top_lo + t_top_lo * t_top_lo * 0.95, vec4<f32>(0.0), vec4<f32>(1.0));
        let illum_hi = clamp(r_top_hi + t_top_hi * t_top_hi * 0.95, vec4<f32>(0.0), vec4<f32>(1.0));
        let src_lo = clamp(max(r_top_lo, illum_lo * top_cov), vec4<f32>(0.0), vec4<f32>(0.96));
        let src_hi = clamp(max(r_top_hi, illum_hi * top_cov), vec4<f32>(0.0), vec4<f32>(0.96));

        let lift = 0.85;
        let r_out_lo = clamp(
            vec4<f32>(1.0) - (vec4<f32>(1.0) - r_bot_lo) * (vec4<f32>(1.0) - lift * src_lo),
            vec4<f32>(0.0),
            vec4<f32>(0.96),
        );
        let r_out_hi = clamp(
            vec4<f32>(1.0) - (vec4<f32>(1.0) - r_bot_hi) * (vec4<f32>(1.0) - lift * src_hi),
            vec4<f32>(0.0),
            vec4<f32>(0.96),
        );
        let t_out_lo = clamp(min(t_bot_lo, vec4<f32>(1.0) - r_out_lo), vec4<f32>(0.0), vec4<f32>(1.0));
        let t_out_hi = clamp(min(t_bot_hi, vec4<f32>(1.0) - r_out_hi), vec4<f32>(0.0), vec4<f32>(1.0));
        return SpectralPair8(r_out_lo, r_out_hi, t_out_lo, t_out_hi);
    }

    return kubelka_compose_8(bottom, top);
}
