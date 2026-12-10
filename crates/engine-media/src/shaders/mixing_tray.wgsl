// Live 512x512 Non-Absorbent Ceramic Mixing Tray GPU shader (ADR-0005).
// Uses the exact same 16-slot 8-band Kubelka-Munk spectral model with zero paper tooth
// absorption, zero drying, smooth silky brush mixing/blending, and Display P3 RGBA8 porcelain rendering.
//
// Per-pixel packed layout in `tray_src` / `tray_dst` (`10` u32s = 40 bytes per pixel):
//   [0..1]: bank 0 (slots 0..3)   pack_rgba16f
//   [2..3]: bank 1 (slots 4..7)   pack_rgba16f
//   [4..5]: bank 2 (slots 8..11)  pack_rgba16f
//   [6..7]: bank 3 (slots 12..15) pack_rgba16f
//   [8..9]: water_aux = vec4(water, pool_thickness, 0.0, 0.0) pack_rgba16f

const TRAY_SIZE: u32 = 512u;
const TRAY_STRIDE_U32: u32 = 10u;

struct TrayStrokeUniform {
    pos: vec2<f32>,
    prev_pos: vec2<f32>,
    radius: f32,
    pressure: f32,
    water: f32,
    load: f32,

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

fn dist_to_segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
    let ab = b - a;
    let len_sq = dot(ab, ab);
    if (len_sq < 1e-4) {
        return length(p - a);
    }
    let t = clamp(dot(p - a, ab) / len_sq, 0.0, 1.0);
    return length(p - (a + ab * t));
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

    let px = vec2<f32>(f32(x) + 0.5, f32(y) + 0.5);
    let r = max(tray_u.radius, 8.0);
    let d_seg = dist_to_segment(px, tray_u.prev_pos, tray_u.pos);

    if (d_seg > r * 1.45) {
        write_tray_px(x, y, cur);
        return;
    }

    // Smooth silky porcelain smear: advect pigment gently from behind the brush drag vector
    // + local 4-neighbor ceramic blending so two puddles swirl into a luminous physical mixture!
    let drag = tray_u.pos - tray_u.prev_pos;
    let drag_len = length(drag);
    let drag_dir = select(vec2<f32>(0.0), drag / max(drag_len, 1e-4), drag_len > 0.5);
    let smear_off = clamp(drag_dir * min(drag_len * 0.35, 6.0), vec2<f32>(-6.0), vec2<f32>(6.0));
    let smeared = read_tray_px(i32(round(f32(x) - smear_off.x)), i32(round(f32(y) - smear_off.y)));

    let n_l = read_tray_px(ix - 2, iy);
    let n_r = read_tray_px(ix + 2, iy);
    let n_u = read_tray_px(ix, iy - 2);
    let n_d = read_tray_px(ix, iy + 2);

    let avg_c0 = 0.25 * (n_l.c0 + n_r.c0 + n_u.c0 + n_d.c0);
    let avg_c1 = 0.25 * (n_l.c1 + n_r.c1 + n_u.c1 + n_d.c1);
    let avg_c2 = 0.25 * (n_l.c2 + n_r.c2 + n_u.c2 + n_d.c2);
    let avg_c3 = 0.25 * (n_l.c3 + n_r.c3 + n_u.c3 + n_d.c3);
    let avg_w = 0.25 * (n_l.w.x + n_r.w.x + n_u.w.x + n_d.w.x);

    let mask = smoothstep(r * 1.12, r * 0.22, d_seg);
    let soft_halo = smoothstep(r * 1.42, r * 0.45, d_seg);
    let press = clamp(tray_u.pressure, 0.15, 1.0);

    // Blend current pixel with smeared upstream pigment and neighborhood swirl.
    let swirl = mask * (0.28 + 0.32 * press);
    let diffuse = soft_halo * 0.24;
    cur.c0 = mix(cur.c0, mix(smeared.c0, avg_c0, 0.45), clamp(swirl + diffuse, 0.0, 0.72));
    cur.c1 = mix(cur.c1, mix(smeared.c1, avg_c1, 0.45), clamp(swirl + diffuse, 0.0, 0.72));
    cur.c2 = mix(cur.c2, mix(smeared.c2, avg_c2, 0.45), clamp(swirl + diffuse, 0.0, 0.72));
    cur.c3 = mix(cur.c3, mix(smeared.c3, avg_c3, 0.45), clamp(swirl + diffuse, 0.0, 0.72));
    cur.w.x = mix(cur.w.x, mix(smeared.w.x, avg_w, 0.45), clamp(swirl + diffuse, 0.0, 0.72));

    let load = clamp(tray_u.load, 0.0, 1.0);
    let water = clamp(tray_u.water, 0.05, 1.0);

    if (load > 0.01) {
        // Deposit brush recipe into the porcelain puddle with luminous ceramic dilution
        // and smooth asymptotic water dome (zero flat-clamp plateau crease!).
        let dep = mask * (0.34 + 0.36 * press) * load;
        let target0 = tray_u.recipe0 * (1.18 * load);
        let target1 = tray_u.recipe1 * (1.18 * load);
        let target2 = tray_u.recipe2 * (1.18 * load);
        let target3 = tray_u.recipe3 * (1.18 * load);
        cur.c0 = clamp(mix(cur.c0, cur.c0 * 0.58 + target0, dep), vec4<f32>(0.0), vec4<f32>(2.4));
        cur.c1 = clamp(mix(cur.c1, cur.c1 * 0.58 + target1, dep), vec4<f32>(0.0), vec4<f32>(2.4));
        cur.c2 = clamp(mix(cur.c2, cur.c2 * 0.58 + target2, dep), vec4<f32>(0.0), vec4<f32>(2.4));
        cur.c3 = clamp(mix(cur.c3, cur.c3 * 0.58 + target3, dep), vec4<f32>(0.0), vec4<f32>(2.4));
        let w_cap = 1.15 * water;
        cur.w.x = cur.w.x + max(w_cap - cur.w.x, 0.0) * clamp(mask * (0.34 + 0.28 * press), 0.0, 0.65);
    } else {
        // Clean wet brush (load == 0): dilutes & gently washes puddles on the ceramic tray.
        let dil = clamp(mask * 0.28 * press, 0.0, 0.50);
        cur.c0 = max(cur.c0 * (1.0 - dil), vec4<f32>(0.0));
        cur.c1 = max(cur.c1 * (1.0 - dil), vec4<f32>(0.0));
        cur.c2 = max(cur.c2 * (1.0 - dil), vec4<f32>(0.0));
        cur.c3 = max(cur.c3 * (1.0 - dil), vec4<f32>(0.0));
        let w_cap = 1.05 * water;
        cur.w.x = cur.w.x + max(w_cap - cur.w.x, 0.0) * clamp(mask * 0.40, 0.0, 0.60);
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

    // Subtle warm ceramic porcelain dish shading (recessed glazed studio palette).
    let uv = (vec2<f32>(f32(x) + 0.5, f32(y) + 0.5) / f32(TRAY_SIZE)) * 2.0 - vec2<f32>(1.0);
    let edge_d = max(abs(uv.x), abs(uv.y));
    let rim_shade = 1.0 - 0.045 * smoothstep(0.76, 1.0, edge_d);
    let north_grad = 1.0 - 0.016 * (uv.x * 0.45 + uv.y * 0.55);
    let porcelain_lo = vec4<f32>(0.938, 0.944, 0.949, 0.953) * (rim_shade * north_grad);
    let porcelain_hi = vec4<f32>(0.955, 0.956, 0.955, 0.952) * (rim_shade * north_grad);

    let layer_rt = km_layer_from_conc16(px_data.c0, px_data.c1, px_data.c2, px_data.c3, pigments);
    let d_lo = max(vec4<f32>(1.0) - porcelain_lo * layer_rt.r_lo, vec4<f32>(1e-5));
    let d_hi = max(vec4<f32>(1.0) - porcelain_hi * layer_rt.r_hi, vec4<f32>(1e-5));
    let refl_lo_in = clamp(layer_rt.r_lo + (layer_rt.t_lo * layer_rt.t_lo * porcelain_lo) / d_lo, vec4<f32>(0.0), vec4<f32>(1.0));
    let refl_hi_in = clamp(layer_rt.r_hi + (layer_rt.t_hi * layer_rt.t_hi * porcelain_hi) / d_hi, vec4<f32>(0.0), vec4<f32>(1.0));

    let w_here = px_data.w.x;
    let k2 = mix(0.10, 0.28, smoothstep(0.0, 0.6, w_here));
    let refl_lo = saunderson_ceramic(refl_lo_in, 0.032, k2);
    let refl_hi = saunderson_ceramic(refl_hi_in, 0.032, k2);

    var lin_p3 = vec3<f32>(
        dot(tray_u.p3_r_lo, refl_lo) + dot(tray_u.p3_r_hi, refl_hi),
        dot(tray_u.p3_g_lo, refl_lo) + dot(tray_u.p3_g_hi, refl_hi),
        dot(tray_u.p3_b_lo, refl_lo) + dot(tray_u.p3_b_hi, refl_hi),
    );
    lin_p3 = clamp(lin_p3, vec3<f32>(0.0), vec3<f32>(1.0));

    // Soft glossy ceramic puddle meniscus highlight along smooth curved liquid domes.
    if (w_here > 0.03) {
        let wr = read_tray_px(ix + 4, iy).w.x;
        let wl = read_tray_px(ix - 4, iy).w.x;
        let wd = read_tray_px(ix, iy + 4).w.x;
        let wu = read_tray_px(ix, iy - 4).w.x;
        let n_m = normalize(vec3<f32>((wl - wr) * 1.45, (wu - wd) * 1.45, 1.0));
        let light_dir = normalize(vec3<f32>(-0.42, -0.46, 0.78));
        let half_v = normalize(light_dir + vec3<f32>(0.0, 0.0, 1.0));
        let spec = pow(max(dot(n_m, half_v), 0.0), 38.0);
        let dome_fade = smoothstep(0.03, 0.35, w_here);
        lin_p3 = clamp(lin_p3 + vec3<f32>(0.98, 0.99, 1.0) * (spec * 0.16 * dome_fade), vec3<f32>(0.0), vec3<f32>(1.0));
    }

    let r8 = u32(clamp(encode_p3_srgb_channel(lin_p3.r) * 255.0 + 0.5, 0.0, 255.0));
    let g8 = u32(clamp(encode_p3_srgb_channel(lin_p3.g) * 255.0 + 0.5, 0.0, 255.0));
    let b8 = u32(clamp(encode_p3_srgb_channel(lin_p3.b) * 255.0 + 0.5, 0.0, 255.0));
    out_rgba8[y * TRAY_SIZE + x] = r8 | (g8 << 8u) | (b8 << 16u) | (255u << 24u);
}
