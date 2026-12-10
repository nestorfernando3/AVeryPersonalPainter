// Live 672x672 Retina Sculpted Glazed-Porcelain Mixing Table GPU shader (ADR-0005).
// Uses the exact same 16-slot 8-band Kubelka-Munk spectral model with:
// - Strict per-pixel `well_id` containment (4 upper concave porcelain cups + 1 wide lower wash terrace;
//   raised porcelain divider crests & outer rim = 255u stay gleaming spotless ceramic white!)
// - Crisp organic surface-tension watercolor puddles with contact-ring pigment pooling
// - Wet-only water-weighted leveling in `tray_relax_pass` (ZERO smearing onto dry bare porcelain!)
// - Silky organic damp-sponge `CleanWipe` with zero jagged cutoff artifacts
// - North-west glazed porcelain & sharp ceramic liquid meniscus Display P3 RGBA8 rendering.
//
// Per-pixel packed layout in `tray_src` / `tray_dst` (`10` u32s = 40 bytes per pixel):
//   [0..1]: bank 0 (slots 0..3)   pack_rgba16f
//   [2..3]: bank 1 (slots 4..7)   pack_rgba16f
//   [4..5]: bank 2 (slots 8..11)  pack_rgba16f
//   [6..7]: bank 3 (slots 12..15) pack_rgba16f
//   [8..9]: water_aux = vec4(water_depth, contact_rim, 0.0, 0.0) pack_rgba16f

const TRAY_SIZE: u32 = 672u;
const TRAY_STRIDE_U32: u32 = 10u;

const TRAY_MODE_MIX_BRUSH: u32 = 0u;
const TRAY_MODE_WATER_DROPPER: u32 = 1u;
const TRAY_MODE_CLEAN_WIPE: u32 = 2u;
const TRAY_MODE_SAMPLE_ONLY: u32 = 3u;

const WELL_NONE: u32 = 255u;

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

fn well_sdf(uv: vec2<f32>, id: u32) -> f32 {
    if (id == 0u) {
        return sd_rounded_box(uv - vec2<f32>(0.1425, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    }
    if (id == 1u) {
        return sd_rounded_box(uv - vec2<f32>(0.3725, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    }
    if (id == 2u) {
        return sd_rounded_box(uv - vec2<f32>(0.6275, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    }
    if (id == 3u) {
        return sd_rounded_box(uv - vec2<f32>(0.8575, 0.25), vec2<f32>(0.1025, 0.20), 0.042);
    }
    if (id == 4u) {
        return sd_rounded_box(uv - vec2<f32>(0.50, 0.73), vec2<f32>(0.46, 0.22), 0.048);
    }
    return 1.0;
}

// Strict per-pixel ceramic well partition:
//   0u..3u = 4 upper rounded-square concave porcelain cups
//   4u     = wide lower open porcelain wash terrace
//   255u   = raised glossy porcelain divider walls & outer rim (NEVER holds paint!)
fn well_id_at(uv: vec2<f32>) -> u32 {
    if (well_sdf(uv, 0u) <= -0.006) { return 0u; }
    if (well_sdf(uv, 1u) <= -0.006) { return 1u; }
    if (well_sdf(uv, 2u) <= -0.006) { return 2u; }
    if (well_sdf(uv, 3u) <= -0.006) { return 3u; }
    if (well_sdf(uv, 4u) <= -0.006) { return 4u; }
    return WELL_NONE;
}

// Inner-wall reach partition for CleanWipe (`well_sdf <= 0.0`): reaches right up to the curved
// porcelain rim wall without ever crossing the raised divider crest into a neighboring well.
fn well_id_at_inner_wall(uv: vec2<f32>) -> u32 {
    if (well_sdf(uv, 0u) <= 0.0) { return 0u; }
    if (well_sdf(uv, 1u) <= 0.0) { return 1u; }
    if (well_sdf(uv, 2u) <= 0.0) { return 2u; }
    if (well_sdf(uv, 3u) <= 0.0) { return 3u; }
    if (well_sdf(uv, 4u) <= 0.0) { return 4u; }
    return WELL_NONE;
}

fn well_id_at_px(ix: i32, iy: i32) -> u32 {
    let x = f32(clamp(ix, 0, i32(TRAY_SIZE) - 1)) + 0.5;
    let y = f32(clamp(iy, 0, i32(TRAY_SIZE) - 1)) + 0.5;
    return well_id_at(vec2<f32>(x, y) / f32(TRAY_SIZE));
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
    let uv_here = px / f32(TRAY_SIZE);
    let is_clean_wipe = tray_u.mode == TRAY_MODE_CLEAN_WIPE;
    let well_here = select(well_id_at(uv_here), well_id_at_inner_wall(uv_here), is_clean_wipe);

    // Glossy porcelain divider walls & outer rim stay spotless gleaming ceramic white.
    if (well_here == WELL_NONE) {
        cur.c0 = vec4<f32>(0.0);
        cur.c1 = vec4<f32>(0.0);
        cur.c2 = vec4<f32>(0.0);
        cur.c3 = vec4<f32>(0.0);
        cur.w = vec4<f32>(0.0);
        write_tray_px(x, y, cur);
        return;
    }

    let r = max(tray_u.radius, 8.0);
    let closest = closest_point_on_segment(px, tray_u.prev_pos, tray_u.pos);
    let d_seg = length(px - closest);

    if (d_seg > r * 1.35) {
        write_tray_px(x, y, cur);
        return;
    }

    // Strict per-well brush containment: NEVER spill paint or wipe over porcelain dividers into another well!
    let brush_uv = closest / f32(TRAY_SIZE);
    let brush_well = select(well_id_at(brush_uv), well_id_at_inner_wall(brush_uv), is_clean_wipe);
    if (brush_well == WELL_NONE || brush_well != well_here) {
        write_tray_px(x, y, cur);
        return;
    }

    let press = clamp(tray_u.pressure, 0.10, 1.0);
    let well_d = well_sdf(uv_here, well_here);
    // Subtle 4.5px glazed wall meniscus so puddles hug curved ceramic bowls smoothly without aliasing.
    let wall_margin = smoothstep(-0.006, -0.013, well_d);

    if (is_clean_wipe) {
        // Silky organic damp-sponge wipe reaching cleanly to the inner basin wall (`well_sdf <= 0.0`)
        // strictly within `well_here == brush_well` with zero jagged teeth and zero residual ghost ring!
        let soft_n = (value_noise_2d(px * 0.042, 0x3C71u) - 0.5) * (r * 0.14);
        let wipe_mask = smoothstep(r * 1.08, r * 0.22, d_seg + soft_n);
        let raw_clear = clamp(wipe_mask * (0.90 + 0.16 * press), 0.0, 1.0);
        // Smooth C1 ramp into pure zero above 0.88 so wiped porcelain is spotless without hard teeth.
        let clean_snap = smoothstep(0.76, 0.88, raw_clear);
        let clear_f = mix(raw_clear, 1.0, clean_snap);
        if (raw_clear >= 0.88) {
            cur.c0 = vec4<f32>(0.0);
            cur.c1 = vec4<f32>(0.0);
            cur.c2 = vec4<f32>(0.0);
            cur.c3 = vec4<f32>(0.0);
            cur.w = vec4<f32>(0.0);
        } else {
            let keep = max(1.0 - clear_f, 0.0);
            let water_keep = keep * (1.0 - smoothstep(0.50, 0.86, raw_clear));
            cur.c0 = max(cur.c0 * keep, vec4<f32>(0.0));
            cur.c1 = max(cur.c1 * keep, vec4<f32>(0.0));
            cur.c2 = max(cur.c2 * keep, vec4<f32>(0.0));
            cur.c3 = max(cur.c3 * keep, vec4<f32>(0.0));
            let next_w = max(cur.w.x * water_keep, 0.0);
            cur.w.x = select(next_w, 0.0, next_w < 0.022);
            cur.w.y = max(cur.w.y * water_keep * water_keep, 0.0);
        }
        write_tray_px(x, y, cur);
        return;
    }

    // Low-frequency organic liquid meniscus wobble (cohesive water bead on porcelain, never airbrush blur!).
    let wob_a = value_noise_2d(px * 0.026, 0x2F19u) - 0.5;
    let wob_b = value_noise_2d(px * 0.062 + vec2<f32>(7.3, 13.1), 0x8B43u) - 0.5;
    let organic_wobble = (wob_a * 0.72 + wob_b * 0.28) * (r * 0.20);
    let d_org = d_seg + organic_wobble;

    if (tray_u.mode == TRAY_MODE_WATER_DROPPER) {
        // Crystal-clear water bead: cohesive liquid edge, gentle core dilution, radial outward pigment push
        // strictly contained inside `well_here`.
        let drop_mask = smoothstep(r * 1.12, r * 0.78, d_org) * wall_margin;
        let core_mask = smoothstep(r * 0.92, r * 0.22, d_org) * wall_margin;
        let drop_rim = smoothstep(r * 1.12, r * 0.94, d_org) * smoothstep(r * 0.72, r * 0.92, d_org) * wall_margin;
        if (drop_mask <= 0.001) {
            write_tray_px(x, y, cur);
            return;
        }

        let vec_out = px - closest;
        let dist_out = length(vec_out);
        let radial_dir = select(vec2<f32>(0.0), vec_out / max(dist_out, 1e-4), dist_out > 0.5);
        let push_len = smoothstep(0.0, r * 0.28, dist_out)
                     * smoothstep(r * 1.14, r * 0.42, dist_out)
                     * (3.2 + 3.4 * press);
        let src_x = i32(round(f32(x) - radial_dir.x * push_len));
        let src_y = i32(round(f32(y) - radial_dir.y * push_len));
        if (well_id_at_px(src_x, src_y) == well_here) {
            let inner_px = read_tray_px(src_x, src_y);
            if (inner_px.w.x > 0.025) {
                let ring_blend = smoothstep(r * 0.20, r * 0.72, dist_out)
                               * smoothstep(r * 1.12, r * 0.80, dist_out)
                               * (0.50 + 0.18 * press) * wall_margin;
                cur.c0 = mix(cur.c0, inner_px.c0, ring_blend);
                cur.c1 = mix(cur.c1, inner_px.c1, ring_blend);
                cur.c2 = mix(cur.c2, inner_px.c2, ring_blend);
                cur.c3 = mix(cur.c3, inner_px.c3, ring_blend);
            }
        }

        let dil_keep = 1.0 - 0.38 * core_mask;
        cur.c0 = max(cur.c0 * dil_keep, vec4<f32>(0.0));
        cur.c1 = max(cur.c1 * dil_keep, vec4<f32>(0.0));
        cur.c2 = max(cur.c2 * dil_keep, vec4<f32>(0.0));
        cur.c3 = max(cur.c3 * dil_keep, vec4<f32>(0.0));

        let target_w = (0.90 + 0.12 * press) * drop_mask;
        cur.w.x = max(cur.w.x, target_w);
        cur.w.y = clamp(max(cur.w.y * 0.85, drop_rim * 0.90), 0.0, 1.0);
        write_tray_px(x, y, cur);
        return;
    }

    // --- TRAY_MODE_MIX_BRUSH (0): Crisp Surface-Tension Watercolor Puddles & Luminous Equilibrium ---
    let puddle_mask = smoothstep(r * 1.02, r * 0.74, d_org) * wall_margin;
    if (puddle_mask <= 0.001) {
        write_tray_px(x, y, cur);
        return;
    }
    let meniscus_rim = smoothstep(r * 1.02, r * 0.86, d_org)
                     * smoothstep(r * 0.62, r * 0.84, d_org)
                     * wall_margin;

    // Swirl / smear strictly from wet neighbors inside the SAME well (zero dry-porcelain bleed!).
    let drag = tray_u.pos - tray_u.prev_pos;
    let drag_len = length(drag);
    let drag_dir = select(vec2<f32>(0.0), drag / max(drag_len, 1e-4), drag_len > 0.5);
    let smear_off = clamp(drag_dir * min(drag_len * 0.40, 7.5), vec2<f32>(-7.5), vec2<f32>(7.5));
    let sm_x = i32(round(f32(x) - smear_off.x));
    let sm_y = i32(round(f32(y) - smear_off.y));
    let sm_valid = well_id_at_px(sm_x, sm_y) == well_here;
    let smeared = read_tray_px(sm_x, sm_y);

    let offsets4 = array<vec2<i32>, 4>(
        vec2<i32>(-2, 0),
        vec2<i32>(2, 0),
        vec2<i32>(0, -2),
        vec2<i32>(0, 2),
    );
    var acc_c0 = vec4<f32>(0.0);
    var acc_c1 = vec4<f32>(0.0);
    var acc_c2 = vec4<f32>(0.0);
    var acc_c3 = vec4<f32>(0.0);
    var acc_w = 0.0;
    var w_sum = 0.0;
    for (var i = 0u; i < 4u; i = i + 1u) {
        let nx = ix + offsets4[i].x;
        let ny = iy + offsets4[i].y;
        if (well_id_at_px(nx, ny) == well_here) {
            let nb = read_tray_px(nx, ny);
            if (nb.w.x > 0.025) {
                let k = nb.w.x;
                acc_c0 += nb.c0 * k;
                acc_c1 += nb.c1 * k;
                acc_c2 += nb.c2 * k;
                acc_c3 += nb.c3 * k;
                acc_w += nb.w.x * k;
                w_sum += k;
            }
        }
    }

    var sw_c0 = cur.c0;
    var sw_c1 = cur.c1;
    var sw_c2 = cur.c2;
    var sw_c3 = cur.c3;
    var sw_w = cur.w.x;

    let has_wet_nb = w_sum > 1e-4;
    let has_wet_smear = sm_valid && smeared.w.x > 0.025;
    if (has_wet_nb || has_wet_smear) {
        let inv_w = 1.0 / max(w_sum, 1e-4);
        let avg_c0 = select(cur.c0, acc_c0 * inv_w, has_wet_nb);
        let avg_c1 = select(cur.c1, acc_c1 * inv_w, has_wet_nb);
        let avg_c2 = select(cur.c2, acc_c2 * inv_w, has_wet_nb);
        let avg_c3 = select(cur.c3, acc_c3 * inv_w, has_wet_nb);
        let avg_w = select(cur.w.x, acc_w * inv_w, has_wet_nb);

        let src_c0 = select(avg_c0, mix(smeared.c0, avg_c0, 0.45), has_wet_smear);
        let src_c1 = select(avg_c1, mix(smeared.c1, avg_c1, 0.45), has_wet_smear);
        let src_c2 = select(avg_c2, mix(smeared.c2, avg_c2, 0.45), has_wet_smear);
        let src_c3 = select(avg_c3, mix(smeared.c3, avg_c3, 0.45), has_wet_smear);
        let src_w = select(avg_w, mix(smeared.w.x, avg_w, 0.45), has_wet_smear);

        let swirl_f = clamp(puddle_mask * (0.34 + 0.30 * press), 0.0, 0.68);
        sw_c0 = mix(cur.c0, src_c0, swirl_f);
        sw_c1 = mix(cur.c1, src_c1, swirl_f);
        sw_c2 = mix(cur.c2, src_c2, swirl_f);
        sw_c3 = mix(cur.c3, src_c3, swirl_f);
        sw_w = mix(cur.w.x, src_w, swirl_f);
    }

    let load = clamp(tray_u.load, 0.0, 1.0);
    let water = clamp(tray_u.water, 0.05, 1.0);

    if (load > 0.01) {
        // Luminous watercolor wash equilibrium preserving exact pigment ratios (capped <= 1.18 total).
        let target_total = clamp(0.24 + 0.72 * load * (1.12 - 0.42 * water), 0.16, 1.04);
        let target0 = tray_u.recipe0 * target_total;
        let target1 = tray_u.recipe1 * target_total;
        let target2 = tray_u.recipe2 * target_total;
        let target3 = tray_u.recipe3 * target_total;

        // Fresh dollop onto dry porcelain lands rich & crisp; mixing into wet puddle blends silkily!
        let dry_boost = select(0.0, 0.28, cur.w.x < 0.04);
        let dep_blend = clamp(
            puddle_mask * (0.34 + 0.30 * press + dry_boost) * (0.40 + 0.60 * load),
            0.0,
            0.84,
        );
        cur.c0 = max(mix(sw_c0, target0, dep_blend), vec4<f32>(0.0));
        cur.c1 = max(mix(sw_c1, target1, dep_blend), vec4<f32>(0.0));
        cur.c2 = max(mix(sw_c2, target2, dep_blend), vec4<f32>(0.0));
        cur.c3 = max(mix(sw_c3, target3, dep_blend), vec4<f32>(0.0));

        let total_c = sum_conc16(cur.c0, cur.c1, cur.c2, cur.c3);
        if (total_c > 1.18) {
            let cap_scale = 1.18 / total_c;
            cur.c0 *= cap_scale;
            cur.c1 *= cap_scale;
            cur.c2 *= cap_scale;
            cur.c3 *= cap_scale;
        }

        let w_cap = clamp(0.36 + 0.66 * water, 0.30, 1.02);
        let w_target = w_cap * puddle_mask;
        // Keep interior water level mirror-smooth across overlapping dabs (zero concentric stamp rings!).
        cur.w.x = max(sw_w, w_target);
        cur.w.y = select(
            cur.w.y * 0.35,
            clamp(max(cur.w.y * 0.72, meniscus_rim * 0.85), 0.0, 1.0),
            cur.w.x < 0.28,
        );
    } else {
        // Clean wet brush (load == 0): gently dilutes and swirls porcelain washes.
        let dil = clamp(puddle_mask * 0.26 * press, 0.0, 0.46);
        cur.c0 = max(sw_c0 * (1.0 - dil), vec4<f32>(0.0));
        cur.c1 = max(sw_c1 * (1.0 - dil), vec4<f32>(0.0));
        cur.c2 = max(sw_c2 * (1.0 - dil), vec4<f32>(0.0));
        cur.c3 = max(sw_c3 * (1.0 - dil), vec4<f32>(0.0));
        let w_target = (0.85 * water) * puddle_mask;
        cur.w.x = max(sw_w, w_target);
        cur.w.y = select(cur.w.y * 0.35, clamp(max(cur.w.y * 0.72, meniscus_rim * 0.65), 0.0, 1.0), cur.w.x < 0.28);
    }

    write_tray_px(x, y, cur);
}

// Wet-only water-weighted surface-tension leveling kernel:
// - Strictly blocked across porcelain dividers (`well_nb != well_here => weight = 0`)
// - Strictly NEVER diffuses onto dry bare porcelain (`cur.w.x <= 0.025 => untouched!`)
// - Drains any trace pigment on `well_id == 255u` divider crests cleanly back to zero.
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

    let px = vec2<f32>(f32(x) + 0.5, f32(y) + 0.5);
    let well_here = well_id_at(px / f32(TRAY_SIZE));

    // Any trace pigment on porcelain divider crests or outer rim drains cleanly off to zero!
    if (well_here == WELL_NONE) {
        cur.c0 = vec4<f32>(0.0);
        cur.c1 = vec4<f32>(0.0);
        cur.c2 = vec4<f32>(0.0);
        cur.c3 = vec4<f32>(0.0);
        cur.w = vec4<f32>(0.0);
        write_tray_px(x, y, cur);
        return;
    }

    if (tray_u.mode == TRAY_MODE_SAMPLE_ONLY || tray_u.mode == TRAY_MODE_CLEAN_WIPE) {
        write_tray_px(x, y, cur);
        return;
    }

    // Dry bare porcelain stays strictly dry — ZERO blurry diffusion halo outside wet puddle boundaries!
    if (cur.w.x <= 0.025) {
        write_tray_px(x, y, cur);
        return;
    }

    let r = max(tray_u.radius, 10.0);
    let d_seg = dist_to_segment(px, tray_u.prev_pos, tray_u.pos);
    let relax_r = r * 2.10;
    if (d_seg > relax_r) {
        write_tray_px(x, y, cur);
        return;
    }

    let offsets = array<vec2<i32>, 8>(
        vec2<i32>(-1, 0),
        vec2<i32>(1, 0),
        vec2<i32>(0, -1),
        vec2<i32>(0, 1),
        vec2<i32>(-1, -1),
        vec2<i32>(1, -1),
        vec2<i32>(-1, 1),
        vec2<i32>(1, 1),
    );
    let base_w = array<f32, 8>(1.0, 1.0, 1.0, 1.0, 0.707, 0.707, 0.707, 0.707);

    var acc_c0 = vec4<f32>(0.0);
    var acc_c1 = vec4<f32>(0.0);
    var acc_c2 = vec4<f32>(0.0);
    var acc_c3 = vec4<f32>(0.0);
    var acc_w = 0.0;
    var w_total = 0.0;
    var dry_neighbors = 0.0;

    for (var i = 0u; i < 8u; i = i + 1u) {
        let nx = ix + offsets[i].x;
        let ny = iy + offsets[i].y;
        let well_nb = well_id_at_px(nx, ny);
        if (well_nb == well_here) {
            let nb = read_tray_px(nx, ny);
            if (nb.w.x > 0.025) {
                let k = base_w[i] * nb.w.x;
                acc_c0 += nb.c0 * k;
                acc_c1 += nb.c1 * k;
                acc_c2 += nb.c2 * k;
                acc_c3 += nb.c3 * k;
                acc_w += nb.w.x * k;
                w_total += k;
            } else {
                dry_neighbors += 1.0;
            }
        } else {
            dry_neighbors += 1.0;
        }
    }

    if (w_total < 1e-4) {
        write_tray_px(x, y, cur);
        return;
    }

    let inv_w = 1.0 / w_total;
    let avg_c0 = acc_c0 * inv_w;
    let avg_c1 = acc_c1 * inv_w;
    let avg_c2 = acc_c2 * inv_w;
    let avg_c3 = acc_c3 * inv_w;
    let avg_w = acc_w * inv_w;

    let zone_fade = smoothstep(relax_r, r * 0.45, d_seg);
    let wet_mobility = smoothstep(0.025, 0.28, cur.w.x);
    var strength = (0.34 + 0.20 * smoothstep(0.18, 0.85, cur.w.x)) * zone_fade * wet_mobility;
    if (tray_u.mode == TRAY_MODE_WATER_DROPPER) {
        strength = clamp(strength * 1.18, 0.0, 0.56);
    } else {
        strength = clamp(strength, 0.0, 0.50);
    }

    cur.c0 = max(mix(cur.c0, avg_c0, strength), vec4<f32>(0.0));
    cur.c1 = max(mix(cur.c1, avg_c1, strength), vec4<f32>(0.0));
    cur.c2 = max(mix(cur.c2, avg_c2, strength), vec4<f32>(0.0));
    cur.c3 = max(mix(cur.c3, avg_c3, strength), vec4<f32>(0.0));
    cur.w.x = max(mix(cur.w.x, avg_w, clamp(strength * 1.15, 0.0, 0.78)), 0.026);

    // Contact-rim indicator strictly tracks TRUE outer puddle boundaries (dissolves cleanly to 0 in deep interiors!).
    let edge_cue = clamp(dry_neighbors * 0.38, 0.0, 1.0);
    let shallow_band = smoothstep(0.03, 0.14, cur.w.x) * smoothstep(0.28, 0.14, cur.w.x);
    let target_rim = max(edge_cue, shallow_band);
    cur.w.y = clamp(mix(cur.w.y, target_rim, 0.68), 0.0, 1.0);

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
    let well_here = well_id_at(uv);
    let h_c = porcelain_surface(uv);
    let eps = 2.5 / f32(TRAY_SIZE);
    let h_l = porcelain_surface(uv - vec2<f32>(eps, 0.0));
    let h_r = porcelain_surface(uv + vec2<f32>(eps, 0.0));
    let h_u = porcelain_surface(uv - vec2<f32>(0.0, eps));
    let h_d = porcelain_surface(uv + vec2<f32>(0.0, eps));

    // Smooth sculpted glazed-porcelain surface normal catching north-west atelier skylight.
    let grad_x = (h_l - h_r) * 3.05;
    let grad_y = (h_u - h_d) * 3.05;
    let n_porcelain = normalize(vec3<f32>(grad_x, grad_y, 1.0));

    let light_dir = normalize(vec3<f32>(-0.48, -0.52, 0.70));
    let half_v = normalize(light_dir + vec3<f32>(0.0, 0.0, 1.0));
    let ndl = dot(n_porcelain, light_dir);

    // Tactile sculpted ceramic bowl depth + crisp glazed divider ridge relief:
    // - Curved concave cup walls catch a graceful warm-stone NW shadow (~212..226 sRGB)
    // - Flat cup floors stay bright luminous warm-white (~244..248 sRGB) so pigment mixes read true!
    // - Rounded porcelain divider crests stay gleaming white glazed ceramic (~252..255 sRGB).
    let wall_curve = smoothstep(0.12, 0.44, h_c) * smoothstep(0.92, 0.46, h_c);
    let well_ao = 1.0 - 0.032 * (1.0 - h_c) - 0.092 * wall_curve;
    let slope_shade = clamp(1.0 + 0.36 * (ndl - 0.70), 0.72, 1.15);
    let north_grad = 1.0 - 0.014 * ((uv.x - 0.5) * 0.6 + (uv.y - 0.5) * 0.7);
    let dish_lit = well_ao * slope_shade * north_grad;

    // Warm glazed studio ceramic body reflectance.
    let shadow_warm = clamp((0.70 - ndl) * 1.4, 0.0, 1.0);
    let ceramic_lo = vec4<f32>(0.938, 0.946, 0.954, 0.959) - vec4<f32>(0.018, 0.012, 0.005, 0.002) * shadow_warm;
    let ceramic_hi = vec4<f32>(0.963, 0.965, 0.962, 0.956);
    let porcelain_lo = clamp(ceramic_lo * dish_lit, vec4<f32>(0.0), vec4<f32>(1.0));
    let porcelain_hi = clamp(ceramic_hi * dish_lit, vec4<f32>(0.0), vec4<f32>(1.0));

    // Strictly mask any pigment/water rendering off divider ridges (well_id == 255u stays pristine ceramic!).
    let w_here = select(px_data.w.x, 0.0, well_here == WELL_NONE);
    let c0_raw = select(px_data.c0, vec4<f32>(0.0), well_here == WELL_NONE);
    let c1_raw = select(px_data.c1, vec4<f32>(0.0), well_here == WELL_NONE);
    let c2_raw = select(px_data.c2, vec4<f32>(0.0), well_here == WELL_NONE);
    let c3_raw = select(px_data.c3, vec4<f32>(0.0), well_here == WELL_NONE);

    // Delicate contact-ring pigment pooling (+12% optical concentration strictly along outer wet puddle edges `0.04..0.28`)!
    let ring_depth = smoothstep(0.04, 0.13, w_here) * smoothstep(0.28, 0.14, w_here);
    let contact_ring = max(ring_depth, px_data.w.y * 0.45 * smoothstep(0.34, 0.12, w_here) * smoothstep(0.03, 0.10, w_here));
    let ring_boost = 1.0 + 0.12 * contact_ring;

    let layer_rt = km_layer_from_conc16(
        c0_raw * ring_boost,
        c1_raw * ring_boost,
        c2_raw * ring_boost,
        c3_raw * ring_boost,
        pigments,
    );
    let d_lo = max(vec4<f32>(1.0) - porcelain_lo * layer_rt.r_lo, vec4<f32>(1e-5));
    let d_hi = max(vec4<f32>(1.0) - porcelain_hi * layer_rt.r_hi, vec4<f32>(1e-5));
    let refl_lo_in = clamp(layer_rt.r_lo + (layer_rt.t_lo * layer_rt.t_lo * porcelain_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let refl_hi_in = clamp(layer_rt.r_hi + (layer_rt.t_hi * layer_rt.t_hi * porcelain_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0));

    let total_c = sum_conc16(c0_raw, c1_raw, c2_raw, c3_raw);
    let k2 = mix(0.08, 0.24, smoothstep(0.0, 0.55, w_here));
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
    let ceramic_spec = pow(max(dot(n_porcelain, half_v), 0.0), 42.0);
    let rim_catch = smoothstep(0.74, 0.94, ndl) * wall_curve;
    let glaze_boost = (0.105 * ceramic_spec * (0.35 + 0.65 * max(ridge_crest, wall_curve))
                     + 0.056 * ridge_crest * smoothstep(0.56, 0.88, ndl)
                     + 0.060 * rim_catch)
                    * (1.0 - 0.55 * smoothstep(0.04, 0.40, total_c));
    lin_p3 = clamp(lin_p3 + vec3<f32>(1.0, 0.997, 0.992) * glaze_boost, vec3<f32>(0.0), vec3<f32>(1.0));

    // Sharp glossy north-west ceramic liquid meniscus specular highlight & clear-water refraction cue!
    if (w_here > 0.025) {
        let wr = read_tray_px(ix + 3, iy).w.x;
        let wl = read_tray_px(ix - 3, iy).w.x;
        let wd = read_tray_px(ix, iy + 3).w.x;
        let wu = read_tray_px(ix, iy - 3).w.x;
        let grad_liq = vec2<f32>(wl - wr, wu - wd);
        let meniscus_slope = length(grad_liq);
        // Suppress tiny internal height ripples so puddles read as mirror-smooth liquid glass with crisp outer rims!
        let slope_gate = smoothstep(0.05, 0.22, meniscus_slope);
        let n_meniscus = normalize(vec3<f32>(grad_liq.x * 2.15 * slope_gate, grad_liq.y * 2.15 * slope_gate, 1.0));
        let n_liquid = normalize(mix(n_porcelain, n_meniscus, smoothstep(0.03, 0.26, w_here)));

        let dome_fade = smoothstep(0.025, 0.24, w_here);
        let spec_sharp = pow(max(dot(n_liquid, half_v), 0.0), 84.0) * (0.18 + 0.82 * slope_gate);
        let spec_broad = pow(max(dot(n_liquid, half_v), 0.0), 24.0);

        // Subtle shadow drop right on the south-east rim of a raised water bead for 3D depth!
        let se_shadow = clamp(dot(grad_liq, vec2<f32>(0.68, 0.73)), 0.0, 0.6)
                      * 0.15 * dome_fade * slope_gate;
        lin_p3 *= (1.0 - se_shadow);

        // Cool luminous refractive rim for crystal-clear water beads on bare white porcelain.
        let clear_water = smoothstep(0.08, 0.50, w_here) * (1.0 - smoothstep(0.01, 0.12, total_c));
        let rim_glint = smoothstep(0.05, 0.24, meniscus_slope) * 0.055 * clear_water;
        lin_p3 = mix(lin_p3, lin_p3 * vec3<f32>(0.952, 0.976, 0.996), clear_water * 0.38);
        lin_p3 = clamp(
            lin_p3 + vec3<f32>(0.99, 0.996, 1.0) * ((spec_sharp * 0.28 + spec_broad * 0.055) * dome_fade + rim_glint),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        );
    }

    let r8 = u32(clamp(encode_p3_srgb_channel(lin_p3.r) * 255.0 + 0.5, 0.0, 255.0));
    let g8 = u32(clamp(encode_p3_srgb_channel(lin_p3.g) * 255.0 + 0.5, 0.0, 255.0));
    let b8 = u32(clamp(encode_p3_srgb_channel(lin_p3.b) * 255.0 + 0.5, 0.0, 255.0));
    out_rgba8[y * TRAY_SIZE + x] = r8 | (g8 << 8u) | (b8 << 16u) | (255u << 24u);
}
