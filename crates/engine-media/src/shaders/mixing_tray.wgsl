// Live 512x512 Sculpted Glazed-Porcelain Mixing Table GPU shader (ADR-0005).
// Uses the exact same 16-slot 8-band Kubelka-Munk spectral model with:
// - Analytic glazed-porcelain dish heightfield: 4 top concave mixing cups + 1 generous lower wash terrace
// - Water-diluted luminous wash equilibrium (capped <= 1.18 total conc, preserving pigment ratios)
// - 2-pass smooth surface-tension relaxation (`tray_relax_pass`) guided by porcelain ridges
// - All 4 MixingTrayToolModes: MixBrush (0), WaterDropper (1), CleanWipe (2), SampleOnly (3)
// - North-west studio glazed-ceramic & liquid meniscus Display P3 RGBA8 rendering.
//
// Per-pixel packed layout in `tray_src` / `tray_dst` (`10` u32s = 40 bytes per pixel):
//   [0..1]: bank 0 (slots 0..3)   pack_rgba16f
//   [2..3]: bank 1 (slots 4..7)   pack_rgba16f
//   [4..5]: bank 2 (slots 8..11)  pack_rgba16f
//   [6..7]: bank 3 (slots 12..15) pack_rgba16f
//   [8..9]: water_aux = vec4(water, pool_thickness, 0.0, 0.0) pack_rgba16f

const TRAY_SIZE: u32 = 672u;
const TRAY_STRIDE_U32: u32 = 10u;

const TRAY_MODE_MIX_BRUSH: u32 = 0u;
const TRAY_MODE_WATER_DROPPER: u32 = 1u;
const TRAY_MODE_CLEAN_WIPE: u32 = 2u;
const TRAY_MODE_SAMPLE_ONLY: u32 = 3u;

struct TrayStrokeUniform {
    pos: vec2<f32>,
    prev_pos: vec2<f32>,
    radius: f32,
    pressure: f32,
    water: f32,
    load: f32,

    mode: u32,
    _pad0: u32,
    _pad1: u32,
    _pad2: u32,

    recipe0: vec4<f32>,
    recipe1: vec4<f32>,
    recipe2: vec4<f32>,
    recipe3: vec4<f32>,

    p3_r_lo: vec4<f32>,
    p3_r_hi: vec4<f32>,
    p3_g_lo: vec4<f32>,
    p3_g_hi: vec4<f32>,
    p3_b_lo: vec4<f32>,
    p3_b_hi: vec4<f32>,
};

@group(0) @binding(0) var<uniform> tray_u: TrayStrokeUniform;
@group(0) @binding(1) var<uniform> pigments: PigmentTable;
@group(0) @binding(2) var<storage, read> tray_src: array<u32>;
@group(0) @binding(3) var<storage, read_write> tray_dst: array<u32>;
@group(0) @binding(4) var<storage, read_write> out_rgba8: array<u32>;

struct TrayPixel {
    c0: vec4<f32>,
    c1: vec4<f32>,
    c2: vec4<f32>,
    c3: vec4<f32>,
    w: vec4<f32>,
};

fn tray_idx(x: u32, y: u32) -> u32 {
    return (y * TRAY_SIZE + x) * TRAY_STRIDE_U32;
}

fn read_tray_px(ix: i32, iy: i32) -> TrayPixel {
    let x = u32(clamp(ix, 0, i32(TRAY_SIZE) - 1));
    let y = u32(clamp(iy, 0, i32(TRAY_SIZE) - 1));
    let base = tray_idx(x, y);
    return TrayPixel(
        max(unpack_rgba16f(vec2<u32>(tray_src[base + 0u], tray_src[base + 1u])), vec4<f32>(0.0)),
        max(unpack_rgba16f(vec2<u32>(tray_src[base + 2u], tray_src[base + 3u])), vec4<f32>(0.0)),
        max(unpack_rgba16f(vec2<u32>(tray_src[base + 4u], tray_src[base + 5u])), vec4<f32>(0.0)),
        max(unpack_rgba16f(vec2<u32>(tray_src[base + 6u], tray_src[base + 7u])), vec4<f32>(0.0)),
        max(unpack_rgba16f(vec2<u32>(tray_src[base + 8u], tray_src[base + 9u])), vec4<f32>(0.0)),
    );
}

fn write_tray_px(x: u32, y: u32, p: TrayPixel) {
    let base = tray_idx(x, y);
    let p0 = pack_rgba16f(p.c0);
    let p1 = pack_rgba16f(p.c1);
    let p2 = pack_rgba16f(p.c2);
    let p3 = pack_rgba16f(p.c3);
    let pw = pack_rgba16f(p.w);
    tray_dst[base + 0u] = p0.x; tray_dst[base + 1u] = p0.y;
    tray_dst[base + 2u] = p1.x; tray_dst[base + 3u] = p1.y;
    tray_dst[base + 4u] = p2.x; tray_dst[base + 5u] = p2.y;
    tray_dst[base + 6u] = p3.x; tray_dst[base + 7u] = p3.y;
    tray_dst[base + 8u] = pw.x; tray_dst[base + 9u] = pw.y;
}

fn sum_conc16(c0: vec4<f32>, c1: vec4<f32>, c2: vec4<f32>, c3: vec4<f32>) -> f32 {
    return (c0.x + c0.y + c0.z + c0.w)
         + (c1.x + c1.y + c1.z + c1.w)
         + (c2.x + c2.y + c2.z + c2.w)
         + (c3.x + c3.y + c3.z + c3.w);
}

fn sd_rounded_box(p: vec2<f32>, b: vec2<f32>, r: f32) -> f32 {
    let q = abs(p) - b + vec2<f32>(r);
    return length(max(q, vec2<f32>(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

fn well_recess(uv: vec2<f32>, center: vec2<f32>, half_ext: vec2<f32>, corner_r: f32) -> f32 {
    let d = sd_rounded_box(uv - center, half_ext, corner_r);
    // Smooth glazed porcelain cup slope dropping from rounded divider crest into basin floor.
    let wall = smoothstep(0.010, -0.038, d);
    // Subtle concave floor dish so puddles naturally pool toward cup interior.
    let bowl = smoothstep(0.0, -0.120, d) * 0.22;
    return clamp(wall * 0.78 + bowl, 0.0, 1.0);
}

// Analytic sculpted porcelain mixing dish heightfield in normalized [0, 1]^2:
// - Top half (y in [0.05..0.45]): 4 rounded-square concave porcelain mixing cups
// - Bottom half (y in [0.51..0.95]): 1 wide open porcelain wash terrace
// Returns height in [0.0, 1.0] where 0.0 = deepest concave cup floor, 1.0 = smooth glazed ridge crest.
fn porcelain_surface(uv: vec2<f32>) -> f32 {
    let r0 = well_recess(uv, vec2<f32>(0.1425, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    let r1 = well_recess(uv, vec2<f32>(0.3725, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    let r2 = well_recess(uv, vec2<f32>(0.6275, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    let r3 = well_recess(uv, vec2<f32>(0.8575, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    let r_terrace = well_recess(uv, vec2<f32>(0.50, 0.73), vec2<f32>(0.46, 0.22), 0.048);
    let recess = max(max(r0, r1), max(r2, max(r3, r_terrace)));
    // Soft ceramic rim bevel around the very perimeter of the porcelain dish.
    let outer_d = sd_rounded_box(uv - vec2<f32>(0.5, 0.5), vec2<f32>(0.486, 0.486), 0.056);
    let outer_lip = smoothstep(0.0, 0.018, outer_d) * 0.24;
    return clamp(1.0 - recess - outer_lip, 0.0, 1.0);
}

fn porcelain_height_at_px(ix: i32, iy: i32) -> f32 {
    let uv = (vec2<f32>(f32(clamp(ix, 0, i32(TRAY_SIZE) - 1)) + 0.5, f32(clamp(iy, 0, i32(TRAY_SIZE) - 1)) + 0.5)) / f32(TRAY_SIZE);
    return porcelain_surface(uv);
}

// Smooth physical ridge barrier weight in [0.04, 1.0]:
// 1.0 on level cup floors, smoothly attenuated across porcelain divider walls so puddles pool cleanly inside wells.
fn ridge_passability(h_here: f32, h_nb: f32) -> f32 {
    let peak = max(h_here, h_nb);
    let wall_atten = 1.0 - 0.88 * smoothstep(0.42, 0.84, peak);
    let slope_atten = 1.0 - 0.64 * smoothstep(0.08, 0.34, abs(h_here - h_nb));
    return clamp(wall_atten * slope_atten, 0.04, 1.0);
}

fn closest_point_on_segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> vec2<f32> {
    let ab = b - a;
    let len_sq = dot(ab, ab);
    if (len_sq < 1e-4) {
        return a;
    }
    let t = clamp(dot(p - a, ab) / len_sq, 0.0, 1.0);
    return a + ab * t;
}

fn dist_to_segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
    return length(p - closest_point_on_segment(p, a, b));
}

@compute @workgroup_size(8, 8, 1)
fn tray_stroke_pass(@builtin(global_invocation_id) gid: vec3<u32>) {
    let x = gid.x;
    let y = gid.y;
    if (x >= TRAY_SIZE || y >= TRAY_SIZE) {
        return;
    }

    let ix = i32(x);
    let iy = i32(y);
    var cur = read_tray_px(ix, iy);

    if (tray_u.mode == TRAY_MODE_SAMPLE_ONLY) {
        write_tray_px(x, y, cur);
        return;
    }

    let px = vec2<f32>(f32(x) + 0.5, f32(y) + 0.5);
    let r = max(tray_u.radius, 8.0);
    let closest = closest_point_on_segment(px, tray_u.prev_pos, tray_u.pos);
    let d_seg = length(px - closest);

    if (d_seg > r * 1.50) {
        write_tray_px(x, y, cur);
        return;
    }

    let press = clamp(tray_u.pressure, 0.15, 1.0);
    let mask = smoothstep(r * 1.12, r * 0.20, d_seg);
    let soft_halo = smoothstep(r * 1.48, r * 0.42, d_seg);
    let h_here = porcelain_height_at_px(ix, iy);

    if (tray_u.mode == TRAY_MODE_CLEAN_WIPE) {
        // Absorbent sponge wipe cleanly clears touched pigment AND water back to pristine white porcelain
        // with a soft organic damp-sponge edge instead of a rigid stencil circle!
        let wipe_n = (value_noise_2d(px * 0.085, 0x3C71u) - 0.5) * 7.5;
        let wipe_mask = smoothstep(r * 1.18, r * 0.16, d_seg + wipe_n);
        let clear_f = clamp(0.88 * wipe_mask * (0.86 + 0.18 * press), 0.0, 0.94);
        let keep = 1.0 - clear_f;
        cur.c0 = max(cur.c0 * keep, vec4<f32>(0.0));
        cur.c1 = max(cur.c1 * keep, vec4<f32>(0.0));
        cur.c2 = max(cur.c2 * keep, vec4<f32>(0.0));
        cur.c3 = max(cur.c3 * keep, vec4<f32>(0.0));
        cur.w.x = max(cur.w.x * keep, 0.0);
        // Cleanly snap faint wiped residue to pristine bare porcelain.
        if (sum_conc16(cur.c0, cur.c1, cur.c2, cur.c3) < 0.006 && cur.w.x < 0.015) {
            cur.c0 = vec4<f32>(0.0);
            cur.c1 = vec4<f32>(0.0);
            cur.c2 = vec4<f32>(0.0);
            cur.c3 = vec4<f32>(0.0);
            cur.w.x = 0.0;
        }
        write_tray_px(x, y, cur);
        return;
    }

    if (tray_u.mode == TRAY_MODE_WATER_DROPPER) {
        // Crystal-clear water droplet: hydrates to 1.0, dilutes center pigment gently,
        // and radially expands surrounding pigment outward into a delicate translucent wash!
        let vec_out = px - closest;
        let dist_out = length(vec_out);
        let radial_dir = select(vec2<f32>(0.0), vec_out / max(dist_out, 1e-4), dist_out > 0.5);
        let push_len = smoothstep(0.0, r * 0.30, dist_out)
                     * smoothstep(r * 1.48, r * 0.38, dist_out)
                     * (2.8 + 3.0 * press);
        let src_x = i32(round(f32(x) - radial_dir.x * push_len));
        let src_y = i32(round(f32(y) - radial_dir.y * push_len));
        let h_in = porcelain_height_at_px(src_x, src_y);
        let pass_in = ridge_passability(h_here, h_in);
        let inner_px = read_tray_px(src_x, src_y);

        // Push pigment gently outward in the expanding meniscus ring while diluting the droplet core.
        let ring_blend = smoothstep(r * 0.18, r * 0.72, dist_out)
                       * smoothstep(r * 1.48, r * 0.85, dist_out)
                       * (0.48 + 0.18 * press) * pass_in;
        cur.c0 = mix(cur.c0, inner_px.c0, ring_blend);
        cur.c1 = mix(cur.c1, inner_px.c1, ring_blend);
        cur.c2 = mix(cur.c2, inner_px.c2, ring_blend);
        cur.c3 = mix(cur.c3, inner_px.c3, ring_blend);

        let dil_keep = 1.0 - 0.34 * mask;
        cur.c0 = max(cur.c0 * dil_keep, vec4<f32>(0.0));
        cur.c1 = max(cur.c1 * dil_keep, vec4<f32>(0.0));
        cur.c2 = max(cur.c2 * dil_keep, vec4<f32>(0.0));
        cur.c3 = max(cur.c3 * dil_keep, vec4<f32>(0.0));

        // Gently wet the porcelain well floor; thin slightly on high divider ridges.
        let well_hold = mix(1.0, 0.55, smoothstep(0.55, 0.95, h_here));
        let target_w = 1.0 * well_hold;
        cur.w.x = mix(cur.w.x, max(cur.w.x, target_w), clamp(mask * (0.58 + 0.32 * press) + soft_halo * 0.22, 0.0, 0.92));

        write_tray_px(x, y, cur);
        return;
    }

    // --- TRAY_MODE_MIX_BRUSH (0): Luminous True-Watercolor Swirl & Equilibrium Mixing ---
    let drag = tray_u.pos - tray_u.prev_pos;
    let drag_len = length(drag);
    let drag_dir = select(vec2<f32>(0.0), drag / max(drag_len, 1e-4), drag_len > 0.5);
    let smear_off = clamp(drag_dir * min(drag_len * 0.38, 6.5), vec2<f32>(-6.5), vec2<f32>(6.5));
    let sm_x = i32(round(f32(x) - smear_off.x));
    let sm_y = i32(round(f32(y) - smear_off.y));
    let smeared = read_tray_px(sm_x, sm_y);
    // Intentional brush drags smoothly carry paint over porcelain ridges (lightly attenuated).
    let smear_pass = 0.48 + 0.52 * ridge_passability(h_here, porcelain_height_at_px(sm_x, sm_y));

    let p_l = ridge_passability(h_here, porcelain_height_at_px(ix - 2, iy));
    let p_r = ridge_passability(h_here, porcelain_height_at_px(ix + 2, iy));
    let p_u = ridge_passability(h_here, porcelain_height_at_px(ix, iy - 2));
    let p_d = ridge_passability(h_here, porcelain_height_at_px(ix, iy + 2));
    let w_sum = max(p_l + p_r + p_u + p_d, 1e-4);

    let n_l = read_tray_px(ix - 2, iy);
    let n_r = read_tray_px(ix + 2, iy);
    let n_u = read_tray_px(ix, iy - 2);
    let n_d = read_tray_px(ix, iy + 2);

    let avg_c0 = (n_l.c0 * p_l + n_r.c0 * p_r + n_u.c0 * p_u + n_d.c0 * p_d) / w_sum;
    let avg_c1 = (n_l.c1 * p_l + n_r.c1 * p_r + n_u.c1 * p_u + n_d.c1 * p_d) / w_sum;
    let avg_c2 = (n_l.c2 * p_l + n_r.c2 * p_r + n_u.c2 * p_u + n_d.c2 * p_d) / w_sum;
    let avg_c3 = (n_l.c3 * p_l + n_r.c3 * p_r + n_u.c3 * p_u + n_d.c3 * p_d) / w_sum;
    let avg_w = (n_l.w.x * p_l + n_r.w.x * p_r + n_u.w.x * p_u + n_d.w.x * p_d) / w_sum;

    let swirl = mask * (0.28 + 0.30 * press) * smear_pass;
    let diffuse = soft_halo * 0.24;
    let mix_f = clamp(swirl + diffuse, 0.0, 0.72);

    let sw_c0 = mix(cur.c0, mix(smeared.c0, avg_c0, 0.46), mix_f);
    let sw_c1 = mix(cur.c1, mix(smeared.c1, avg_c1, 0.46), mix_f);
    let sw_c2 = mix(cur.c2, mix(smeared.c2, avg_c2, 0.46), mix_f);
    let sw_c3 = mix(cur.c3, mix(smeared.c3, avg_c3, 0.46), mix_f);
    let sw_w = mix(cur.w.x, mix(smeared.w.x, avg_w, 0.46), mix_f);

    let load = clamp(tray_u.load, 0.0, 1.0);
    let water = clamp(tray_u.water, 0.05, 1.0);

    if (load > 0.01) {
        // Water-diluted luminous wash equilibrium: mixes pigment proportions cleanly
        // without unbounded accumulation so Ultramarine + Indian Yellow stays glowing emerald green!
        let ridge_thin = mix(1.0, 0.80, smoothstep(0.58, 0.96, h_here));
        let target_total = clamp(0.20 + 0.72 * load * (1.12 - 0.44 * water), 0.14, 1.02) * ridge_thin;
        let target0 = tray_u.recipe0 * target_total;
        let target1 = tray_u.recipe1 * target_total;
        let target2 = tray_u.recipe2 * target_total;
        let target3 = tray_u.recipe3 * target_total;

        let dep_blend = clamp(mask * (0.30 + 0.32 * press) * (0.36 + 0.64 * load), 0.0, 0.68);
        cur.c0 = max(mix(sw_c0, target0, dep_blend), vec4<f32>(0.0));
        cur.c1 = max(mix(sw_c1, target1, dep_blend), vec4<f32>(0.0));
        cur.c2 = max(mix(sw_c2, target2, dep_blend), vec4<f32>(0.0));
        cur.c3 = max(mix(sw_c3, target3, dep_blend), vec4<f32>(0.0));

        // Softly cap total combined concentration across all 16 slots <= 1.18 preserving exact ratios!
        let total_c = sum_conc16(cur.c0, cur.c1, cur.c2, cur.c3);
        if (total_c > 1.18) {
            let cap_scale = 1.18 / total_c;
            cur.c0 *= cap_scale;
            cur.c1 *= cap_scale;
            cur.c2 *= cap_scale;
            cur.c3 *= cap_scale;
        }

        let w_cap = clamp(0.26 + 0.84 * water, 0.22, 1.08) * mix(1.0, 0.72, smoothstep(0.60, 0.96, h_here));
        cur.w.x = sw_w + max(w_cap - sw_w, 0.0) * clamp(mask * (0.38 + 0.28 * press), 0.0, 0.72);
    } else {
        // Clean wet brush (load == 0): gently dilutes and swirls porcelain washes.
        let dil = clamp(mask * 0.26 * press, 0.0, 0.46);
        cur.c0 = max(sw_c0 * (1.0 - dil), vec4<f32>(0.0));
        cur.c1 = max(sw_c1 * (1.0 - dil), vec4<f32>(0.0));
        cur.c2 = max(sw_c2 * (1.0 - dil), vec4<f32>(0.0));
        cur.c3 = max(sw_c3 * (1.0 - dil), vec4<f32>(0.0));
        let w_cap = 1.02 * water;
        cur.w.x = sw_w + max(w_cap - sw_w, 0.0) * clamp(mask * 0.42, 0.0, 0.65);
    }

    write_tray_px(x, y, cur);
}

// Smooth 8-neighbor surface-tension leveling kernel inside wet porcelain regions
// (attenuated across porcelain divider walls via `ridge_passability`), executed twice per stroke
// inside the same CommandEncoder so brush stamps melt into silky liquid watercolor puddles!
@compute @workgroup_size(8, 8, 1)
fn tray_relax_pass(@builtin(global_invocation_id) gid: vec3<u32>) {
    let x = gid.x;
    let y = gid.y;
    if (x >= TRAY_SIZE || y >= TRAY_SIZE) {
        return;
    }

    let ix = i32(x);
    let iy = i32(y);
    var cur = read_tray_px(ix, iy);

    if (tray_u.mode == TRAY_MODE_SAMPLE_ONLY) {
        write_tray_px(x, y, cur);
        return;
    }

    let px = vec2<f32>(f32(x) + 0.5, f32(y) + 0.5);
    let r = max(tray_u.radius, 10.0);
    let d_seg = dist_to_segment(px, tray_u.prev_pos, tray_u.pos);
    let relax_r = r * 2.35;

    if (d_seg > relax_r) {
        write_tray_px(x, y, cur);
        return;
    }

    // Keep wiped porcelain interiors crisp & spotless; softly feather only outer residual rims.
    if (tray_u.mode == TRAY_MODE_CLEAN_WIPE && d_seg < r * 0.85) {
        write_tray_px(x, y, cur);
        return;
    }

    let h_here = porcelain_height_at_px(ix, iy);

    let offsets = array<vec2<i32>, 8>(
        vec2<i32>(-2, 0),
        vec2<i32>(2, 0),
        vec2<i32>(0, -2),
        vec2<i32>(0, 2),
        vec2<i32>(-1, -1),
        vec2<i32>(1, -1),
        vec2<i32>(-1, 1),
        vec2<i32>(1, 1),
    );
    let base_w = array<f32, 8>(1.0, 1.0, 1.0, 1.0, 0.78, 0.78, 0.78, 0.78);

    var acc_c0 = vec4<f32>(0.0);
    var acc_c1 = vec4<f32>(0.0);
    var acc_c2 = vec4<f32>(0.0);
    var acc_c3 = vec4<f32>(0.0);
    var acc_w = 0.0;
    var w_total = 0.0;
    var max_nb_w = cur.w.x;

    for (var i = 0u; i < 8u; i = i + 1u) {
        let nx = ix + offsets[i].x;
        let ny = iy + offsets[i].y;
        let nb = read_tray_px(nx, ny);
        let h_nb = porcelain_height_at_px(nx, ny);
        let pass_w = ridge_passability(h_here, h_nb);
        // Encourage wet fluid leveling while softly feathering glistening liquid menisci onto porcelain.
        let wet_affinity = 0.30 + 0.70 * smoothstep(0.005, 0.14, max(cur.w.x, nb.w.x));
        let k = base_w[i] * pass_w * wet_affinity;
        acc_c0 += nb.c0 * k;
        acc_c1 += nb.c1 * k;
        acc_c2 += nb.c2 * k;
        acc_c3 += nb.c3 * k;
        acc_w += nb.w.x * k;
        w_total += k;
        max_nb_w = max(max_nb_w, nb.w.x);
    }

    if (max_nb_w < 0.012 || w_total < 1e-4) {
        write_tray_px(x, y, cur);
        return;
    }

    let inv_w = 1.0 / w_total;
    let avg_c0 = acc_c0 * inv_w;
    let avg_c1 = acc_c1 * inv_w;
    let avg_c2 = acc_c2 * inv_w;
    let avg_c3 = acc_c3 * inv_w;
    let avg_w = acc_w * inv_w;

    let zone_fade = smoothstep(relax_r, r * 0.40, d_seg);
    let wet_mobility = smoothstep(0.012, 0.24, max_nb_w);
    var strength = (0.30 + 0.22 * smoothstep(0.15, 0.85, max_nb_w)) * zone_fade * wet_mobility;
    if (tray_u.mode == TRAY_MODE_WATER_DROPPER) {
        strength = clamp(strength * 1.28, 0.0, 0.62);
    } else if (tray_u.mode == TRAY_MODE_CLEAN_WIPE) {
        strength *= 0.22;
    } else {
        strength = clamp(strength, 0.0, 0.54);
    }

    cur.c0 = max(mix(cur.c0, avg_c0, strength), vec4<f32>(0.0));
    cur.c1 = max(mix(cur.c1, avg_c1, strength), vec4<f32>(0.0));
    cur.c2 = max(mix(cur.c2, avg_c2, strength), vec4<f32>(0.0));
    cur.c3 = max(mix(cur.c3, avg_c3, strength), vec4<f32>(0.0));
    cur.w.x = max(mix(cur.w.x, avg_w, strength * 0.92), 0.0);

    let total_c = sum_conc16(cur.c0, cur.c1, cur.c2, cur.c3);
    if (total_c > 1.18) {
        let cap_scale = 1.18 / total_c;
        cur.c0 *= cap_scale;
        cur.c1 *= cap_scale;
        cur.c2 *= cap_scale;
        cur.c3 *= cap_scale;
    }

    write_tray_px(x, y, cur);
}

fn encode_p3_srgb_channel(v: f32) -> f32 {
    let x = clamp(v, 0.0, 1.0);
    if (x <= 0.0031308) {
        return 12.92 * x;
    }
    return 1.055 * pow(x, 1.0 / 2.4) - 0.055;
}

fn saunderson_ceramic(r: vec4<f32>, k1: f32, k2: f32) -> vec4<f32> {
    let rc = clamp(r, vec4<f32>(0.0), vec4<f32>(1.0));
    let denom = max(vec4<f32>(1.0) - k2 * rc, vec4<f32>(1e-5));
    return clamp(vec4<f32>(k1) + (1.0 - k1) * (1.0 - k2) * rc / denom, vec4<f32>(0.0), vec4<f32>(1.0));
}

@compute @workgroup_size(8, 8, 1)
fn tray_render_rgba8(@builtin(global_invocation_id) gid: vec3<u32>) {
    let x = gid.x;
    let y = gid.y;
    if (x >= TRAY_SIZE || y >= TRAY_SIZE) {
        return;
    }

    let ix = i32(x);
    let iy = i32(y);
    let px_data = read_tray_px(ix, iy);

    let uv = vec2<f32>(f32(x) + 0.5, f32(y) + 0.5) / f32(TRAY_SIZE);
    let h_c = porcelain_surface(uv);
    let eps = 2.5 / f32(TRAY_SIZE);
    let h_l = porcelain_surface(uv - vec2<f32>(eps, 0.0));
    let h_r = porcelain_surface(uv + vec2<f32>(eps, 0.0));
    let h_u = porcelain_surface(uv - vec2<f32>(0.0, eps));
    let h_d = porcelain_surface(uv + vec2<f32>(0.0, eps));

    // Smooth sculpted glazed-porcelain surface normal catching north-west atelier skylight.
    let grad_x = (h_l - h_r) * 2.85;
    let grad_y = (h_u - h_d) * 2.85;
    let n_porcelain = normalize(vec3<f32>(grad_x, grad_y, 1.0));

    let light_dir = normalize(vec3<f32>(-0.48, -0.52, 0.70));
    let half_v = normalize(light_dir + vec3<f32>(0.0, 0.0, 1.0));
    let ndl = dot(n_porcelain, light_dir);

    // Tactile sculpted ceramic bowl depth + crisp glazed divider ridge relief:
    // - Curved concave cup walls catch a graceful warm-stone NW shadow (~212..226 sRGB)
    // - Flat cup floors stay bright luminous warm-white (~244..248 sRGB) so pigment mixes read true!
    // - Rounded porcelain divider crests catch crisp warm-white north-light glaze highlights (~253..255).
    let wall_curve = smoothstep(0.12, 0.44, h_c) * smoothstep(0.92, 0.46, h_c);
    let well_ao = 1.0 - 0.032 * (1.0 - h_c) - 0.088 * wall_curve;
    let slope_shade = clamp(1.0 + 0.34 * (ndl - 0.70), 0.72, 1.14);
    let north_grad = 1.0 - 0.014 * ((uv.x - 0.5) * 0.6 + (uv.y - 0.5) * 0.7);
    let dish_lit = well_ao * slope_shade * north_grad;

    // Warm glazed studio ceramic body reflectance (slightly cooler ivory on sunlit ridges, warmer in cup shadow).
    let shadow_warm = clamp((0.70 - ndl) * 1.4, 0.0, 1.0);
    let ceramic_lo = vec4<f32>(0.935, 0.944, 0.952, 0.957) - vec4<f32>(0.018, 0.012, 0.005, 0.002) * shadow_warm;
    let ceramic_hi = vec4<f32>(0.961, 0.963, 0.960, 0.954);
    let porcelain_lo = clamp(ceramic_lo * dish_lit, vec4<f32>(0.0), vec4<f32>(1.0));
    let porcelain_hi = clamp(ceramic_hi * dish_lit, vec4<f32>(0.0), vec4<f32>(1.0));

    let layer_rt = km_layer_from_conc16(px_data.c0, px_data.c1, px_data.c2, px_data.c3, pigments);
    let d_lo = max(vec4<f32>(1.0) - porcelain_lo * layer_rt.r_lo, vec4<f32>(1e-5));
    let d_hi = max(vec4<f32>(1.0) - porcelain_hi * layer_rt.r_hi, vec4<f32>(1e-5));
    let refl_lo_in = clamp(layer_rt.r_lo + (layer_rt.t_lo * layer_rt.t_lo * porcelain_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let refl_hi_in = clamp(layer_rt.r_hi + (layer_rt.t_hi * layer_rt.t_hi * porcelain_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0));

    let w_here = px_data.w.x;
    let total_c = sum_conc16(px_data.c0, px_data.c1, px_data.c2, px_data.c3);
    let k2 = mix(0.08, 0.24, smoothstep(0.0, 0.60, w_here));
    let refl_lo = saunderson_ceramic(refl_lo_in, 0.028, k2);
    let refl_hi = saunderson_ceramic(refl_hi_in, 0.028, k2);

    var lin_p3 = vec3<f32>(
        dot(tray_u.p3_r_lo, refl_lo) + dot(tray_u.p3_r_hi, refl_hi),
        dot(tray_u.p3_g_lo, refl_lo) + dot(tray_u.p3_g_hi, refl_hi),
        dot(tray_u.p3_b_lo, refl_lo) + dot(tray_u.p3_b_hi, refl_hi),
    );
    lin_p3 = clamp(lin_p3, vec3<f32>(0.0), vec3<f32>(1.0));

    // Crisp glazed porcelain ridge crest & ceramic micro-specular sheen!
    let ridge_crest = smoothstep(0.62, 0.96, h_c);
    let ceramic_spec = pow(max(dot(n_porcelain, half_v), 0.0), 34.0);
    let rim_catch = smoothstep(0.74, 0.94, ndl) * wall_curve;
    let glaze_boost = (0.095 * ceramic_spec * (0.35 + 0.65 * max(ridge_crest, wall_curve))
                     + 0.048 * ridge_crest * smoothstep(0.58, 0.88, ndl)
                     + 0.055 * rim_catch)
                    * (1.0 - 0.50 * smoothstep(0.05, 0.45, total_c));
    lin_p3 = clamp(lin_p3 + vec3<f32>(1.0, 0.996, 0.990) * glaze_boost, vec3<f32>(0.0), vec3<f32>(1.0));

    // Soft glistening liquid puddle meniscus highlight + subtle refractive clear-water cue!
    if (w_here > 0.02) {
        let wr = read_tray_px(ix + 3, iy).w.x;
        let wl = read_tray_px(ix - 3, iy).w.x;
        let wd = read_tray_px(ix, iy + 3).w.x;
        let wu = read_tray_px(ix, iy - 3).w.x;
        let n_meniscus = normalize(vec3<f32>((wl - wr) * 1.55, (wu - wd) * 1.55, 1.0));
        let n_liquid = normalize(mix(n_porcelain, n_meniscus, smoothstep(0.03, 0.32, w_here)));

        let dome_fade = smoothstep(0.02, 0.34, w_here);
        let spec_liq = pow(max(dot(n_liquid, half_v), 0.0), 44.0);
        // Subtle cool luminous refractive rim for crystal-clear water drops on bare white porcelain.
        let clear_water = smoothstep(0.08, 0.55, w_here) * (1.0 - smoothstep(0.01, 0.14, total_c));
        let meniscus_slope = length(vec2<f32>(wl - wr, wu - wd));
        let rim_glint = smoothstep(0.03, 0.25, meniscus_slope) * 0.045 * clear_water;
        lin_p3 = mix(lin_p3, lin_p3 * vec3<f32>(0.955, 0.978, 0.996), clear_water * 0.35);
        lin_p3 = clamp(
            lin_p3 + vec3<f32>(0.985, 0.995, 1.0) * (spec_liq * 0.17 * dome_fade + rim_glint),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        );
    }

    let r8 = u32(clamp(encode_p3_srgb_channel(lin_p3.r) * 255.0 + 0.5, 0.0, 255.0));
    let g8 = u32(clamp(encode_p3_srgb_channel(lin_p3.g) * 255.0 + 0.5, 0.0, 255.0));
    let b8 = u32(clamp(encode_p3_srgb_channel(lin_p3.b) * 255.0 + 0.5, 0.0, 255.0));
    out_rgba8[y * TRAY_SIZE + x] = r8 | (g8 << 8u) | (b8 << 16u) | (255u << 24u);
}
