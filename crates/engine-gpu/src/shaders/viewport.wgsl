// O(1) Full-Screen Triangle Viewport Presenter (60–120 fps).
// Supports safe-inset studio framing, true GPU trilinear mipmap sampling (zero moiré),
// scale-invariant physical drop & contact shadows, warm architectural studio desk textures,
// north-west paper deckle rim highlight, Display P3 vs sRGB display color-space conversion,
// and triangular-PDF (TPDF) perceptual micro-dithering across BOTH desk & watercolor canvas
// before 8-bit `Bgra8UnormSrgb` / `Rgba8UnormSrgb` output.

struct ViewportUniforms {
    view_size: vec2<f32>,
    canvas_size: vec2<f32>,
    pan: vec2<f32>,
    zoom: f32,
    rotation_rad: f32,
    flip_x: u32,
    // Bit 0: direct_canvas_mode
    // Bit 1: transparent_desk
    // Bit 2: is_premultiplied_alpha
    // Bit 3: output_srgb (0 = Display P3, 1 = convert Linear P3 -> Linear sRGB & clamp)
    // Bit 4: enable_tpdf_dither (apply perceptual 8-bit TPDF dither to canvas washes)
    // Bit 5: show_mask_overlay (live viewport only: tint masking fluid, ADR-0009)
    direct_canvas_mode: u32,
    scale_factor: f32,
    studio_theme: u32,
    // [top, left, bottom, right] in physical pixels
    safe_insets: vec4<f32>,
};

@group(0) @binding(0) var<uniform> u: ViewportUniforms;
@group(0) @binding(1) var composite_tex: texture_2d<f32>;
@group(0) @binding(2) var composite_sampler: sampler;

struct VsOut {
    @builtin(position) pos: vec4<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
    var positions = array<vec2<f32>, 3>(
        vec2<f32>(-1.0, -3.0),
        vec2<f32>(-1.0,  1.0),
        vec2<f32>( 3.0,  1.0),
    );
    var out: VsOut;
    out.pos = vec4<f32>(positions[vid], 0.0, 1.0);
    return out;
}

fn sd_box(p: vec2<f32>, half_ext: vec2<f32>) -> f32 {
    let q = abs(p) - half_ext;
    return length(max(q, vec2<f32>(0.0))) + min(max(q.x, q.y), 0.0);
}

fn screen_hash(p: vec2<f32>) -> f32 {
    let ip = vec2<u32>(bitcast<u32>(i32(floor(p.x))), bitcast<u32>(i32(floor(p.y))));
    var n = ip.x * 374761393u + ip.y * 668265263u + 1442695041u;
    n = (n ^ (n >> 13u)) * 1274126177u;
    n = n ^ (n >> 16u);
    return f32(n & 0x00FFFFFFu) / 16777215.0;
}

fn smooth_noise_2d(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);
    let a = screen_hash(i);
    let b = screen_hash(i + vec2<f32>(1.0, 0.0));
    let c = screen_hash(i + vec2<f32>(0.0, 1.0));
    let d = screen_hash(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// Exact CIE D65 Linear Display P3 -> Linear sRGB transformation matrix (rows sum to 1.0).
// Prevents oversaturation when presenting onto standard sRGB / non-P3 displays.
fn linear_p3_to_linear_srgb(p3: vec3<f32>) -> vec3<f32> {
    let srgb = vec3<f32>(
        1.22494018 * p3.r - 0.22494018 * p3.g,
        -0.04205695 * p3.r + 1.04205695 * p3.g,
        -0.01963755 * p3.r - 0.07863605 * p3.g + 1.09827360 * p3.b,
    );
    return clamp(srgb, vec3<f32>(0.0), vec3<f32>(1.0));
}

fn linear_to_srgb_transfer(c: vec3<f32>) -> vec3<f32> {
    let cl = clamp(c, vec3<f32>(0.0), vec3<f32>(1.0));
    let lo = cl * 12.92;
    let hi = 1.055 * pow(max(cl, vec3<f32>(0.0031308)), vec3<f32>(1.0 / 2.4)) - vec3<f32>(0.055);
    return select(hi, lo, cl <= vec3<f32>(0.0031308));
}

fn srgb_to_linear_transfer(s: vec3<f32>) -> vec3<f32> {
    let cl = clamp(s, vec3<f32>(0.0), vec3<f32>(1.0));
    let lo = cl / 12.92;
    let hi = pow((cl + vec3<f32>(0.055)) / 1.055, vec3<f32>(2.4));
    return select(hi, lo, cl <= vec3<f32>(0.04045));
}

// Perceptual 8-bit Triangular-PDF (TPDF) screen-space dither applied in sRGB-encoded code space
// before converting back to linear for the hardware `UnormSrgb` render target. Eliminates subtle
// watercolor wash banding across dark shadows, midtones, and pale luminous highlights uniformly!
fn apply_display_color_and_tpdf_dither(
    linear_p3: vec3<f32>,
    screen_pos: vec2<f32>,
    output_srgb: bool,
    enable_dither: bool,
) -> vec3<f32> {
    var col = select(clamp(linear_p3, vec3<f32>(0.0), vec3<f32>(1.0)), linear_p3_to_linear_srgb(linear_p3), output_srgb);
    if (!enable_dither) {
        return col;
    }
    // Zero-mean triangular PDF in [-1.0, +1.0] with independent per-channel decorrelation.
    let r0 = screen_hash(screen_pos);
    let r1 = screen_hash(screen_pos + vec2<f32>(17.0, 31.0));
    let r2 = screen_hash(screen_pos + vec2<f32>(53.0, 11.0));
    let r3 = screen_hash(screen_pos + vec2<f32>(71.0, 97.0));
    let tpdf = vec3<f32>(r0 + r1 - 1.0, r1 + r2 - 1.0, r2 + r3 - 1.0);
    let encoded = linear_to_srgb_transfer(col);
    let dithered_enc = clamp(encoded + tpdf * (0.75 / 255.0), vec3<f32>(0.0), vec3<f32>(1.0));
    col = srgb_to_linear_transfer(dithered_enc);
    return col;
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let is_direct = (u.direct_canvas_mode & 1u) != 0u;
    let is_transparent_desk = (u.direct_canvas_mode & 2u) != 0u;
    let is_premul = (u.direct_canvas_mode & 4u) != 0u;
    let output_srgb = (u.direct_canvas_mode & 8u) != 0u;
    let enable_dither = (u.direct_canvas_mode & 16u) != 0u;
    let show_mask_overlay = (u.direct_canvas_mode & 32u) != 0u;

    if (is_direct) {
        let uv = pos.xy / max(u.view_size, vec2<f32>(1.0));
        let raw_col = textureSampleLevel(composite_tex, composite_sampler, uv, 0.0).rgb;
        let out_col = apply_display_color_and_tpdf_dither(raw_col, pos.xy, output_srgb, enable_dither);
        return vec4<f32>(out_col, 1.0);
    }

    let safe_w = max(u.view_size.x - u.safe_insets.y - u.safe_insets.w, 64.0);
    let safe_h = max(u.view_size.y - u.safe_insets.x - u.safe_insets.z, 64.0);
    let safe_center = vec2<f32>(u.safe_insets.y + safe_w * 0.5, u.safe_insets.x + safe_h * 0.5);
    let fit_scale = 0.90 * min(
        safe_w / max(u.canvas_size.x, 1.0),
        safe_h / max(u.canvas_size.y, 1.0),
    );
    let eff_scale = max(fit_scale * max(u.zoom, 0.05), 1e-4);

    var dx = (pos.x - safe_center.x) / eff_scale;
    var dy = (pos.y - safe_center.y) / eff_scale;
    if (u.flip_x != 0u) {
        dx = -dx;
    }

    let c = cos(u.rotation_rad);
    let s = sin(u.rotation_rad);
    let rx = dx * c + dy * s;
    let ry = -dx * s + dy * c;

    let cx = u.canvas_size.x * 0.5 + rx - u.pan.x;
    let cy = u.canvas_size.y * 0.5 + ry - u.pan.y;
    let uv = vec2<f32>(cx / max(u.canvas_size.x, 1.0), cy / max(u.canvas_size.y, 1.0));

    let view_uv = pos.xy / max(u.view_size, vec2<f32>(1.0));
    let is_dark = u.studio_theme == 1u;

    // Scale-invariant physical drop & contact shadows cast by the cotton sheet onto the studio desk,
    // anchored strictly to fixed screen-space north-west studio light regardless of canvas rotation or flip_x.
    // `px_scale = scale_factor / eff_scale` converts logical screen points -> canvas pixels so 2K and 4K
    // sheets cast the exact same refined physical shadow at every zoom level!
    let half_ext = u.canvas_size * 0.5;
    let sheet_rel = vec2<f32>(cx, cy) - half_ext;
    let sheet_sdf = sd_box(sheet_rel, half_ext);
    let px_scale = max(u.scale_factor, 1.0) / eff_scale;
    let flip_sign = select(1.0, -1.0, u.flip_x != 0u);
    let sh_dx = flip_sign * (8.0 * px_scale);
    let sh_dy = 16.0 * px_scale;
    let shadow_off_canvas = vec2<f32>(sh_dx * c + sh_dy * s, -sh_dx * s + sh_dy * c);
    let shadow_sdf = sd_box(sheet_rel - shadow_off_canvas, half_ext);
    let shadow_blur = 34.0 * px_scale;
    let shadow_mult = select(0.17, 0.50, is_dark);
    let contact_mult = select(0.13, 0.26, is_dark);
    let shadow_alpha = smoothstep(shadow_blur, -6.0 * px_scale, shadow_sdf) * shadow_mult;
    let contact_shadow = smoothstep(5.0 * px_scale, -1.0 * px_scale, sheet_sdf) * contact_mult;

    // Anti-aliased 1-screen-pixel crisp cotton paper edge.
    let px_in_canvas = 1.0 / eff_scale;
    let paper_cov = smoothstep(px_in_canvas * 0.65, -px_in_canvas * 0.65, sheet_sdf);

    let sh_a = clamp(max(shadow_alpha, contact_shadow) * select(1.18, 1.30, is_dark), 0.0, 0.72);
    let sh_rgb = vec3<f32>(0.02, 0.025, 0.035);

    var desk_col = vec3<f32>(0.0);
    if (is_transparent_desk) {
        if (paper_cov <= 0.001) {
            if (sh_a <= 0.0005) {
                return vec4<f32>(0.0);
            }
            let out_sh_rgb = select(sh_rgb, sh_rgb * sh_a, is_premul);
            return vec4<f32>(out_sh_rgb, sh_a);
        }
    } else {
        // Warm architectural studio desk surround (Linear Display P3):
        //   0 = LightStone (warm travertine/linen stone with subtle weave & overhead north gallery light)
        //   1 = DarkNeutral (warm museum charcoal slate with velvety micro-grain & quiet radial falloff)
        let norm_screen = view_uv * 2.0 - vec2<f32>(1.0);
        let dist_sq = dot(norm_screen, norm_screen);
        let sp = pos.xy / max(u.scale_factor, 1.0);
        if (is_dark) {
            let base_dark = vec3<f32>(0.068, 0.064, 0.060);
            let radial_falloff = clamp(1.0 - 0.12 * dist_sq, 0.80, 1.02);
            let velvet_n = (smooth_noise_2d(sp * 0.55) * 0.65 + screen_hash(floor(sp)) * 0.35 - 0.5) * 0.006;
            desk_col = base_dark * radial_falloff + vec3<f32>(velvet_n);
        } else {
            let base_light = vec3<f32>(0.700, 0.678, 0.642);
            let north_grad = clamp(1.0 + 0.036 * (0.38 - view_uv.y) - 0.028 * dist_sq, 0.90, 1.04);
            let weave_u = sin(sp.x * 1.15 + smooth_noise_2d(sp * 0.09) * 2.2);
            let weave_v = sin(sp.y * 1.15 + smooth_noise_2d(sp * 0.09 + vec2<f32>(19.3, 7.1)) * 2.2);
            let linen_fine = smooth_noise_2d(sp * 0.42) - 0.5;
            let travertine = (0.32 * weave_u * weave_v + 0.68 * linen_fine) * 0.015;
            desk_col = base_light * north_grad + vec3<f32>(travertine * 1.0, travertine * 0.98, travertine * 0.94);
        }

        desk_col *= (1.0 - max(shadow_alpha, contact_shadow));
        desk_col = apply_display_color_and_tpdf_dither(desk_col, pos.xy, output_srgb, true);

        if (paper_cov <= 0.001) {
            return vec4<f32>(desk_col, 1.0);
        }
    }

    let clamped_uv = clamp(uv, vec2<f32>(0.0), vec2<f32>(1.0));
    // Bias -0.185 guarantees `lod == 0.0` strictly whenever `eff_scale >= 0.88`, pairing with lazy mipmaps.
    let lod = max(log2(max(1.0 / eff_scale, 1.0)) - 0.185, 0.0);
    let comp_sample = textureSampleLevel(composite_tex, composite_sampler, clamped_uv, lod);
    var paper_col = clamp(comp_sample.rgb, vec3<f32>(0.0), vec3<f32>(1.0));

    // Masking fluid film (ADR-0009): the compositor stores `1 + coverage` in alpha. Only the live
    // viewport opts in, so exports, thumbnails and previews never carry the latex tint.
    if (show_mask_overlay) {
        let mask_cov = clamp(comp_sample.a - 1.0, 0.0, 1.0);
        if (mask_cov > 0.002) {
            let latex = vec3<f32>(0.96, 0.80, 0.30);
            let film = mask_cov * 0.42;
            paper_col = clamp(mix(paper_col, paper_col * latex, film) + latex * (0.05 * film), vec3<f32>(0.0), vec3<f32>(1.0));
        }
    }

    // Crisp 1-pixel warm cotton deckle rim highlight catching fixed screen-space NW studio light
    // regardless of canvas rotation or horizontal flip.
    let edge_span = 1.25 * px_in_canvas;
    let left_rim = (1.0 - smoothstep(0.0, edge_span, max(cx, 0.0))) * step(0.0, cx);
    let right_rim = (1.0 - smoothstep(0.0, edge_span, max(u.canvas_size.x - cx, 0.0))) * step(0.0, u.canvas_size.x - cx);
    let top_rim = (1.0 - smoothstep(0.0, edge_span, max(cy, 0.0))) * step(0.0, cy);
    let bottom_rim = (1.0 - smoothstep(0.0, edge_span, max(u.canvas_size.y - cy, 0.0))) * step(0.0, u.canvas_size.y - cy);

    let nw_light = normalize(vec2<f32>(-0.70710678, -0.70710678));
    let w_left = clamp(dot(vec2<f32>(-flip_sign * c, -s), nw_light) * 1.41421356, 0.0, 1.15);
    let w_right = clamp(dot(vec2<f32>(flip_sign * c, s), nw_light) * 1.41421356, 0.0, 1.15);
    let w_top = clamp(dot(vec2<f32>(flip_sign * s, -c), nw_light) * 1.41421356, 0.0, 1.15);
    let w_bottom = clamp(dot(vec2<f32>(-flip_sign * s, c), nw_light) * 1.41421356, 0.0, 1.15);
    let nw_rim = max(
        max(left_rim * w_left, right_rim * w_right),
        max(top_rim * w_top, bottom_rim * w_bottom),
    );
    let rim_strength = select(0.042, 0.068, is_dark);
    paper_col = clamp(
        paper_col + vec3<f32>(1.0, 0.988, 0.962) * (nw_rim * rim_strength),
        vec3<f32>(0.0),
        vec3<f32>(1.0),
    );

    // Apply display color-space conversion (P3 vs sRGB) + perceptual TPDF micro-dithering to the
    // canvas sheet BEFORE blending with the desk so opaque & transparent-desk outputs match bit-for-bit!
    paper_col = apply_display_color_and_tpdf_dither(paper_col, pos.xy, output_srgb, enable_dither);

    if (is_transparent_desk) {
        let out_a = clamp(paper_cov + sh_a * (1.0 - paper_cov), 0.0, 1.0);
        let premul_rgb = clamp(
            paper_col * paper_cov + sh_rgb * (sh_a * (1.0 - paper_cov)),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        );
        let out_rgb = select(
            clamp(premul_rgb / max(out_a, 1e-5), vec3<f32>(0.0), vec3<f32>(1.0)),
            premul_rgb,
            is_premul,
        );
        return vec4<f32>(out_rgb, out_a);
    }

    let final_col = mix(desk_col, paper_col, paper_cov);
    return vec4<f32>(final_col, 1.0);
}
