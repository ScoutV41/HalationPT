#if !defined INCLUDE_POST_PROCESSING_FSR1
#define INCLUDE_POST_PROCESSING_FSR1

#include "/include/utility/color.glsl"

// Perceptual luma approximation used by AMD FSR 1.0 EASU/RCAS
float fsr1_luma(vec3 rgb) {
    return rgb.g * 0.5 + (rgb.r * 0.25 + rgb.b * 0.25);
}

// Accumulates a single EASU elliptical Lanczos2-like tap
void fsr1_easu_tap(
    inout vec3 accum_color,
    inout float accum_weight,
    vec2 offset,
    vec2 dir,
    vec2 len_sq,
    float lob,
    float clp,
    vec3 c
) {
    // Rotate offset into edge-aligned coordinate frame
    vec2 v;
    v.x = offset.x * dir.x + offset.y * dir.y;
    v.y = offset.x * (-dir.y) + offset.y * dir.x;

    // Anisotropic scaling along edge vs perpendicular to edge
    v *= len_sq;

    float d2 = min(dot(v, v), clp);
    // Approximated 2-lobe Lanczos2 window: (25/16 * (2/5 * d2 - 1)^2 - (25/16 - 1)) * (lob * d2 - 1)^2
    float w_b = (2.0 / 5.0) * d2 - 1.0;
    float w_a = lob * d2 - 1.0;
    w_b *= w_b;
    w_a *= w_a;
    w_b = (25.0 / 16.0) * w_b - (25.0 / 16.0 - 1.0);
    float w = w_b * w_a;

    accum_color += c * w;
    accum_weight += w;
}

// Accumulates directional edge gradient & anisotropy from a 4-tap cross
void fsr1_easu_set(
    inout vec2 dir,
    inout float len,
    vec2 pp,
    bool bi_s,
    bool bi_t,
    bool bi_u,
    bool bi_v,
    float luma_a,
    float luma_b,
    float luma_c,
    float luma_d,
    float luma_e
) {
    float w = 0.0;
    if (bi_s) w = (1.0 - pp.x) * (1.0 - pp.y);
    if (bi_t) w = pp.x * (1.0 - pp.y);
    if (bi_u) w = (1.0 - pp.x) * pp.y;
    if (bi_v) w = pp.x * pp.y;

    float dc = luma_d - luma_c;
    float cb = luma_c - luma_b;
    float len_x = max(abs(dc), abs(cb));
    len_x = len_x > 1e-5 ? 1.0 / len_x : 0.0;
    float dir_x = luma_d - luma_b;
    dir.x += dir_x * w;
    len_x = clamp(abs(dir_x) * len_x, 0.0, 1.0);
    len_x *= len_x;
    len += len_x * w;

    float ec = luma_e - luma_c;
    float ca = luma_c - luma_a;
    float len_y = max(abs(ec), abs(ca));
    len_y = len_y > 1e-5 ? 1.0 / len_y : 0.0;
    float dir_y = luma_e - luma_a;
    dir.y += dir_y * w;
    len_y = clamp(abs(dir_y) * len_y, 0.0, 1.0);
    len_y *= len_y;
    len += len_y * w;
}

// AMD FidelityFX FSR 1.0 EASU (Edge-Adaptive Spatial Upsampling)
// Samples strictly inside the [0, render_scale] active sub-rectangle of tex.
vec3 fsr1_easu(sampler2D tex, vec2 uv, float render_scale) {
    ivec2 tex_size = textureSize(tex, 0);
    // Match rtgi_active_size so the clamp window equals the rasterized
    // active sub-rectangle exactly.
    vec2 input_size = max(ceil(vec2(tex_size) * render_scale - 0.5), vec2(1.0));
    ivec2 max_texel = ivec2(input_size) - 1;

    vec2 pp = uv * input_size - 0.5;
    vec2 fp = floor(pp);
    pp -= fp;

    ivec2 base = ivec2(fp);

    // 12-tap neighborhood:
    //     b c
    //   e f g h
    //   i j k l
    //     n o
    vec3 b = texelFetch(tex, clamp(base + ivec2( 0, -1), ivec2(0), max_texel), 0).rgb;
    vec3 c = texelFetch(tex, clamp(base + ivec2( 1, -1), ivec2(0), max_texel), 0).rgb;
    vec3 e = texelFetch(tex, clamp(base + ivec2(-1,  0), ivec2(0), max_texel), 0).rgb;
    vec3 f = texelFetch(tex, clamp(base + ivec2( 0,  0), ivec2(0), max_texel), 0).rgb;
    vec3 g = texelFetch(tex, clamp(base + ivec2( 1,  0), ivec2(0), max_texel), 0).rgb;
    vec3 h = texelFetch(tex, clamp(base + ivec2( 2,  0), ivec2(0), max_texel), 0).rgb;
    vec3 i = texelFetch(tex, clamp(base + ivec2(-1,  1), ivec2(0), max_texel), 0).rgb;
    vec3 j = texelFetch(tex, clamp(base + ivec2( 0,  1), ivec2(0), max_texel), 0).rgb;
    vec3 k = texelFetch(tex, clamp(base + ivec2( 1,  1), ivec2(0), max_texel), 0).rgb;
    vec3 l = texelFetch(tex, clamp(base + ivec2( 2,  1), ivec2(0), max_texel), 0).rgb;
    vec3 n = texelFetch(tex, clamp(base + ivec2( 0,  2), ivec2(0), max_texel), 0).rgb;
    vec3 o = texelFetch(tex, clamp(base + ivec2( 1,  2), ivec2(0), max_texel), 0).rgb;

    float b_l = fsr1_luma(b);
    float c_l = fsr1_luma(c);
    float e_l = fsr1_luma(e);
    float f_l = fsr1_luma(f);
    float g_l = fsr1_luma(g);
    float h_l = fsr1_luma(h);
    float i_l = fsr1_luma(i);
    float j_l = fsr1_luma(j);
    float k_l = fsr1_luma(k);
    float l_l = fsr1_luma(l);
    float n_l = fsr1_luma(n);
    float o_l = fsr1_luma(o);

    vec2 dir = vec2(0.0);
    float len = 0.0;
    fsr1_easu_set(dir, len, pp, true,  false, false, false, b_l, e_l, f_l, g_l, j_l);
    fsr1_easu_set(dir, len, pp, false, true,  false, false, c_l, f_l, g_l, h_l, k_l);
    fsr1_easu_set(dir, len, pp, false, false, true,  false, f_l, i_l, j_l, k_l, n_l);
    fsr1_easu_set(dir, len, pp, false, false, false, true,  g_l, j_l, k_l, l_l, o_l);

    float dir_len2 = dot(dir, dir);
    bool zero_dir = dir_len2 < (1.0 / 32768.0);
    dir = zero_dir ? vec2(1.0, 0.0) : dir * inversesqrt(dir_len2);

    len = len * 0.5;
    len *= len;

    float stretch = 1.0 / max(abs(dir.x), abs(dir.y));
    vec2 len2 = vec2(
        1.0 + (stretch - 1.0) * len,
        1.0 - 0.5 * len
    );
    float lob = 0.5 + ((1.0 / 4.0 - 0.04) - 0.5) * len;
    float clp = 1.0 / lob;

    vec3 min4 = min(min(f, g), min(j, k));
    vec3 max4 = max(max(f, g), max(j, k));

    vec3 accum_color = vec3(0.0);
    float accum_weight = 0.0;

    fsr1_easu_tap(accum_color, accum_weight, vec2( 0.0, -1.0) - pp, dir, len2, lob, clp, b);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 1.0, -1.0) - pp, dir, len2, lob, clp, c);
    fsr1_easu_tap(accum_color, accum_weight, vec2(-1.0,  0.0) - pp, dir, len2, lob, clp, e);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 0.0,  0.0) - pp, dir, len2, lob, clp, f);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 1.0,  0.0) - pp, dir, len2, lob, clp, g);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 2.0,  0.0) - pp, dir, len2, lob, clp, h);
    fsr1_easu_tap(accum_color, accum_weight, vec2(-1.0,  1.0) - pp, dir, len2, lob, clp, i);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 0.0,  1.0) - pp, dir, len2, lob, clp, j);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 1.0,  1.0) - pp, dir, len2, lob, clp, k);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 2.0,  1.0) - pp, dir, len2, lob, clp, l);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 0.0,  2.0) - pp, dir, len2, lob, clp, n);
    fsr1_easu_tap(accum_color, accum_weight, vec2( 1.0,  2.0) - pp, dir, len2, lob, clp, o);

    return clamp(accum_color / max(accum_weight, 1e-5), min4, max4);
}

// AMD FidelityFX FSR 1.0 RCAS (Robust Contrast Adaptive Sharpening)
// Returns display-encoded sRGB color.
vec3 fsr1_rcas(sampler2D tex, ivec2 texel, float sharpness) {
    ivec2 max_texel = textureSize(tex, 0) - 1;

    vec3 n = display_eotf(texelFetch(tex, clamp(texel + ivec2( 0, -1), ivec2(0), max_texel), 0).rgb);
    vec3 w = display_eotf(texelFetch(tex, clamp(texel + ivec2(-1,  0), ivec2(0), max_texel), 0).rgb);
    vec3 m = display_eotf(texelFetch(tex, clamp(texel,                  ivec2(0), max_texel), 0).rgb);
    vec3 e = display_eotf(texelFetch(tex, clamp(texel + ivec2( 1,  0), ivec2(0), max_texel), 0).rgb);
    vec3 s = display_eotf(texelFetch(tex, clamp(texel + ivec2( 0,  1), ivec2(0), max_texel), 0).rgb);

    // Luma times 2 approximation
    float n_l = n.b * 0.5 + (n.r * 0.5 + n.g);
    float w_l = w.b * 0.5 + (w.r * 0.5 + w.g);
    float m_l = m.b * 0.5 + (m.r * 0.5 + m.g);
    float e_l = e.b * 0.5 + (e.r * 0.5 + e.g);
    float s_l = s.b * 0.5 + (s.r * 0.5 + s.g);

    // Noise detection
    float nz = 0.25 * (n_l + w_l + e_l + s_l) - m_l;
    float max_l = max(max(n_l, w_l), max(max(e_l, s_l), m_l));
    float min_l = min(min(n_l, w_l), min(min(e_l, s_l), m_l));
    nz = clamp(abs(nz) / max(max_l - min_l, 1e-5), 0.0, 1.0);
    nz = -0.5 * nz + 1.0;

    // Min and max of ring
    vec3 min4 = min(min(n, w), min(e, s));
    vec3 max4 = max(max(n, w), max(e, s));

    // Immediate constants for RCAS sharpening limit
    const float rcas_limit = 0.25 - (1.0 / 16.0);
    vec3 hit_min = min(min4, m) / max(4.0 * max4, vec3(1e-5));
    vec3 hit_max = (1.0 - max(max4, m)) / min(4.0 * min4 - 1.0, vec3(-1e-5));
    vec3 lobe_rgb = max(-hit_min, hit_max);
    float lobe = max(-rcas_limit, min(max_of(lobe_rgb), 0.0)) * sharpness;

    // Apply noise attenuation
    lobe *= nz;

    vec3 out_color = (lobe * (n + w + e + s) + m) / (4.0 * lobe + 1.0);
    return clamp01(out_color);
}

#endif // INCLUDE_POST_PROCESSING_FSR1
