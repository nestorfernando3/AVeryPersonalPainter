// O(1) Full-Screen Triangle Viewport Presenter (60–120 fps).
// Supports both `StudioTheme::LightStone` (0: warm studio stone/linen surround)
// and `StudioTheme::DarkNeutral` (1: calm neutral dark desk surround).

struct ViewportUniforms {
    view_size: vec2<f32>,
    canvas_size: vec2<f32>,
    pan: vec2<f32>,
    zoom: f32,
    rotation_rad: f32,
    flip_x: u32,
    direct_canvas_mode: u32,
    scale_factor: f32,
    studio_theme: u32,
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

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    if (u.direct_canvas_mode != 0u) {
        let uv = pos.xy / max(u.view_size, vec2<f32>(1.0));
        let col = textureSampleLevel(composite_tex, composite_sampler, uv, 0.0).rgb;
        return vec4<f32>(clamp(col, vec3<f32>(0.0), vec3<f32>(1.0)), 1.0);
    }

    let fit_scale = 0.90 * min(
        u.view_size.x / max(u.canvas_size.x, 1.0),
        u.view_size.y / max(u.canvas_size.y, 1.0),
    );
    let eff_scale = max(fit_scale * max(u.zoom, 0.05), 1e-4);

    var dx = (pos.x - u.view_size.x * 0.5) / eff_scale;
    var dy = (pos.y - u.view_size.y * 0.5) / eff_scale;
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

    // Neutral architectural studio desk surround (Linear Display P3):
    //   0 = LightStone (calm warm gallery linen/stone)
    //   1 = DarkNeutral (calm neutral warm charcoal)
    let norm_screen = (pos.xy / max(u.view_size, vec2<f32>(1.0))) * 2.0 - vec2<f32>(1.0);
    let dist_sq = dot(norm_screen, norm_screen);
    let is_dark = u.studio_theme == 1u;

    let vig_strength = select(0.055, 0.14, is_dark);
    let vignette = clamp(1.0 - vig_strength * dist_sq, 0.78, 1.02);
    let base_desk = select(
        vec3<f32>(0.640, 0.625, 0.600),
        vec3<f32>(0.070, 0.066, 0.061),
        is_dark,
    );
    var desk_col = base_desk * vignette;

    // Analytical soft drop shadow cast by the cotton watercolor sheet onto the studio desk.
    let half_ext = u.canvas_size * 0.5;
    let sheet_rel = vec2<f32>(cx, cy) - half_ext;
    let sheet_sdf = sd_box(sheet_rel, half_ext);
    let shadow_sdf = sd_box(sheet_rel - vec2<f32>(10.0, 20.0) / max(u.zoom, 0.5), half_ext);
    let shadow_blur = 38.0 / max(u.zoom, 0.4);
    let shadow_mult = select(0.18, 0.52, is_dark);
    let contact_mult = select(0.12, 0.25, is_dark);
    let shadow_alpha = smoothstep(shadow_blur, -6.0, shadow_sdf) * shadow_mult;
    let contact_shadow = smoothstep(7.0 / max(u.zoom, 0.4), -1.0, sheet_sdf) * contact_mult;
    desk_col *= (1.0 - max(shadow_alpha, contact_shadow));

    // Anti-aliased 1-screen-pixel crisp cotton paper edge.
    let px_in_canvas = 1.0 / eff_scale;
    let paper_cov = smoothstep(px_in_canvas * 0.65, -px_in_canvas * 0.65, sheet_sdf);

    if (paper_cov <= 0.001) {
        return vec4<f32>(desk_col, 1.0);
    }

    let clamped_uv = clamp(uv, vec2<f32>(0.0), vec2<f32>(1.0));
    let paper_col = textureSampleLevel(composite_tex, composite_sampler, clamped_uv, 0.0).rgb;
    let final_col = mix(desk_col, clamp(paper_col, vec3<f32>(0.0), vec3<f32>(1.0)), paper_cov);
    return vec4<f32>(final_col, 1.0);
}
