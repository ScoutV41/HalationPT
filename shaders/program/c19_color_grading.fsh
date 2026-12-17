/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c19_color_grading:
  Apply bloom, color grading and tone mapping then convert to rec. 709

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

layout(location = 0) out vec3 scene_color;

/* RENDERTARGETS: 0 */

in vec2 uv;

#if GRADE_WHITE_BALANCE != 6500
flat in mat3 white_balance_matrix;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D colortex0; // bloom tiles
uniform sampler2D colortex3; // fog transmittance
uniform sampler2D colortex5; // scene color

uniform float aspectRatio;
uniform float blindness;
uniform float darknessFactor;
uniform float frameTimeCounter;

uniform float biome_cave;
uniform float time_noon;
uniform float eye_skylight;

#ifdef BIOME_ADAPTIVE_ATMOSPHERE
// Biome-Adaptive Atmosphere blend weights (x: hot & dry, y: cold & snowy,
// z: humid & swampy), computed from already-smoothed custom uniforms
uniform vec3 biome_atmo_weight;
#endif

uniform vec2 view_pixel_size;

#include "/include/post_processing/tonemap_operators.glsl"
#include "/include/utility/bicubic.glsl"
#include "/include/utility/color.glsl"

vec3 get_bloom() {
    // Upsample last bloom tile. 

    vec2 pad_amount = 6.0 * view_pixel_size;
    vec2 uv_src = clamp(uv, pad_amount, 1.0 - pad_amount) * 0.5;

    return BLOOM_UPSAMPLING_FILTER(colortex0, uv_src).rgb;
}

#ifdef CINEMATIC_ANAMORPHIC
// Anamorphic lens flare: horizontal streaks cast by bright light sources
// (sun, lava, emissive blocks). Sampled from the HDR scene color in
// colortex5 so the streak is tonemapped together with the scene. Uses
// quadratic tap spacing for a long, thin streak from few texture reads.
vec3 anamorphic_flare(float exposure) {
    // Zero-cost early exit: skip all 32 texture fetches when dialed out
    if (CINEMATIC_ANAMORPHIC_INTENSITY <= 0.001) {
        return vec3(0.0);
    }

    const float bright_pass_threshold = 2.0;
    const vec3 streak_tint = vec3(0.45, 0.65, 1.0); // cool lens-coating tint

    vec3 flare = vec3(0.0);

    for (int i = 1; i <= 16; ++i) {
        float fi = float(i);
        float offset = fi * fi * view_pixel_size.x * 2.0;

        vec3 tap_neg = max0(texture(colortex5, uv - vec2(offset, 0.0)).rgb);
        vec3 tap_pos = max0(texture(colortex5, uv + vec2(offset, 0.0)).rgb);

        tap_neg = max0(tap_neg * exposure);
        tap_pos = max0(tap_pos * exposure);

        // Soft bright-pass: keep only the luminance above the threshold
        float luma_neg = dot(tap_neg, luminance_weights);
        float luma_pos = dot(tap_pos, luminance_weights);
        vec3 bright_neg = tap_neg * (max0(luma_neg - bright_pass_threshold) / max(luma_neg, eps));
        vec3 bright_pos = tap_pos * (max0(luma_pos - bright_pass_threshold) / max(luma_pos, eps));

        float weight = exp(-0.35 * fi);
        flare += (bright_neg + bright_pos) * weight;
    }

    flare *= mix(vec3(1.0), streak_tint, 0.6);

    return flare * (0.05 * CINEMATIC_ANAMORPHIC_INTENSITY);
}
#endif

// Color grading

vec3 gain(vec3 x, float k) {
    vec3 a = 0.5 * pow(2.0 * mix(x, 1.0 - x, step(0.5, x)), vec3(k));
    return mix(a, 1.0 - a, step(0.5, x));
}

// Color grading applied before tone mapping
// rgb := color in acescg [0, inf]
vec3 grade_input(vec3 rgb) {
    float brightness = 0.83 * GRADE_BRIGHTNESS;
    float contrast = 1.00 * GRADE_CONTRAST;
    float saturation = 0.98 * GRADE_SATURATION;

#if MOOD_PRESET == MOOD_DREAMY
    brightness *= 1.06;
    contrast   *= 0.90;
    saturation *= 0.92;
#elif MOOD_PRESET == MOOD_VIBRANT_SUNNY
    brightness *= 1.04;
    contrast   *= 1.12;
    saturation *= 1.22;
#elif MOOD_PRESET == MOOD_MOODY_FOGGY
    brightness *= 0.92;
    contrast   *= 1.04;
    saturation *= 0.68;
#elif MOOD_PRESET == MOOD_RETRO
    brightness *= 1.02;
    contrast   *= 0.86;
    saturation *= 0.82;
#elif MOOD_PRESET == MOOD_CINEMA
    brightness *= 0.96;
    contrast   *= 1.14;
    saturation *= 1.02;
#endif

    // Brightness
    rgb *= brightness;

    // Contrast
    const float log_midpoint = log2(0.18);
    rgb = log2(rgb + eps);
    rgb = contrast * (rgb - log_midpoint) + log_midpoint;
    rgb = max0(exp2(rgb) - eps);

    // Saturation
    float lum = dot(rgb, luminance_weights);
    rgb = max0(mix(vec3(lum), rgb, saturation));

    // White balance
#if GRADE_WHITE_BALANCE != 6500
    rgb = rgb * rec2020_to_xyz;
    rgb = rgb * white_balance_matrix;
    rgb = rgb * xyz_to_rec2020;
#endif

    rgb = max0(rgb);

    return rgb;
}

#ifdef CINEMATIC_COLOR_GRADING
// Applies filmic S-curve contrast, luminance-preserving split-toning, and saturation in linear Rec. 709.
vec3 apply_cinematic_grade(vec3 rgb) {
    // 1. Filmic S-curve contrast in perceptual space (preserves tonemapper highlight roll-off)
    vec3 p = sqrt(clamp01(rgb));
    p = gain(p, CINEMATIC_FILM_CONTRAST);
    rgb = sqr(p);

    // 2. Warm highlights / cool shadows split-toning
    float luma = dot(rgb, luminance_weights_rec709);
    float shadow_w = smoothstep(0.55, 0.05, luma);
    float highlight_w = smoothstep(0.45, 0.95, luma);

    const vec3 cool_shadow_tint = vec3(0.84, 0.94, 1.12);
    const vec3 warm_highlight_tint = vec3(1.10, 1.00, 0.86);

    vec3 split_tint = mix(vec3(1.0), cool_shadow_tint, shadow_w * CINEMATIC_SHADOW_COOLNESS);
    split_tint *= mix(vec3(1.0), warm_highlight_tint, highlight_w * CINEMATIC_HIGHLIGHT_WARMTH);
    rgb *= split_tint;

    // Partially preserve luminance so split-toning avoids crushing shadows or clipping highlights
    float new_luma = max(dot(rgb, luminance_weights_rec709), eps);
    rgb *= mix(1.0, luma / new_luma, 0.5);

    // 3. Cinematic saturation
    float sat_luma = dot(rgb, luminance_weights_rec709);
    rgb = mix(vec3(sat_luma), rgb, CINEMATIC_SATURATION);

    return clamp01(rgb);
}
#endif

#if MOOD_PRESET != MOOD_DEFAULT
// Applies post-tonemap mood grading in linear Rec. 709 [0, 1].
vec3 apply_mood_grade(vec3 rgb) {
    float luma = dot(rgb, luminance_weights_rec709);

#if MOOD_PRESET == MOOD_DREAMY
    // Soft pastel highlights and gentle shadow lift
    float hi_w = smoothstep(0.55, 1.00, luma);
    float lo_w = 1.0 - smoothstep(0.00, 0.35, luma);
    rgb = mix(rgb, vec3(1.00, 0.96, 0.99), hi_w * 0.14);
    rgb = mix(rgb, vec3(0.030, 0.025, 0.040), lo_w * 0.45);
#elif MOOD_PRESET == MOOD_VIBRANT_SUNNY
    // Warm golden sunlight highlights
    float warm_w = smoothstep(0.25, 0.90, luma);
    rgb *= mix(vec3(1.0), vec3(1.06, 1.01, 0.90), warm_w);
#elif MOOD_PRESET == MOOD_MOODY_FOGGY
    // Cool desaturated slate atmosphere
    rgb *= mix(vec3(0.86, 0.94, 1.08), vec3(0.95, 0.98, 1.02), luma);
#elif MOOD_PRESET == MOOD_RETRO
    // Soft warm orange wash with lifted faded blacks
    rgb = rgb * vec3(1.08, 0.97, 0.82) + vec3(0.035, 0.022, 0.012);
#elif MOOD_PRESET == MOOD_CINEMA
    // Deep blacks with teal-and-orange split-toning
    rgb = max0(rgb - 0.012) * 1.03;
    float shadow_w = smoothstep(0.50, 0.05, luma);
    float highlight_w = smoothstep(0.45, 0.95, luma);
    vec3 split_tint = mix(vec3(1.0), vec3(0.80, 0.98, 1.12), shadow_w * 0.55);
    split_tint *= mix(vec3(1.0), vec3(1.14, 0.98, 0.84), highlight_w * 0.55);
    rgb *= split_tint;
#endif

    return clamp01(rgb);
}
#endif

// Color grading applied after tone mapping
// rgb := color in linear rec.709 [0, 1]
vec3 grade_output(vec3 rgb) {
    // Convert to roughly perceptual RGB for color grading
    rgb = sqrt(rgb);

    // HSL color grading inspired by Tech's color grading setup in Lux Shaders

    const float orange_sat_boost = GRADE_ORANGE_SAT_BOOST;
    const float teal_sat_boost = GRADE_TEAL_SAT_BOOST;
    const float green_sat_boost = GRADE_GREEN_SAT_BOOST;
    const float green_hue_shift = GRADE_GREEN_HUE_SHIFT / 360.0;

    vec3 hsl = rgb_to_hsl(rgb);

    // Oranges
    float orange = isolate_hue(hsl, 30.0, 20.0);
    hsl.y *= 1.0 + orange_sat_boost * orange;

    // Teals
    float teal = isolate_hue(hsl, 210.0, 20.0);
    hsl.y *= 1.0 + teal_sat_boost * teal;

    // Greens
    float green = isolate_hue(hsl, 90.0, 44.0);
    hsl.x += green_hue_shift * green;
    hsl.y *= 1.0 + green_sat_boost * green;

    rgb = hsl_to_rgb(hsl);

    rgb = gain(rgb, 1.05);

    rgb = sqr(rgb);

#ifdef CINEMATIC_COLOR_GRADING
    rgb = apply_cinematic_grade(rgb);
#endif

#if MOOD_PRESET != MOOD_DEFAULT
    rgb = apply_mood_grade(rgb);
#endif

#ifdef BIOME_ADAPTIVE_ATMOSPHERE
    // Biome-Adaptive Atmosphere: subtle grade shift, faded out underground
    vec3 atmo_w = biome_atmo_weight * BIOME_ADAPTIVE_ATMOSPHERE_STRENGTH
        * (1.0 - biome_cave);

    vec3 grade_tint = vec3(1.0);
    // Hot, dry biomes: warm golden-amber grade
    grade_tint = mix(grade_tint, vec3(1.03, 1.00, 0.94), atmo_w.x);
    // Cold, snowy biomes: crisp glacial blue grade
    grade_tint = mix(grade_tint, vec3(0.95, 0.99, 1.06), atmo_w.y);
    // Humid, swampy biomes: lush, moody green-teal grade
    grade_tint = mix(grade_tint, vec3(0.96, 1.02, 0.98), atmo_w.z);

    vec3 tinted = rgb * grade_tint;
    float grade_luma = dot(rgb, luminance_weights_rec709);
    tinted *= mix(1.0, grade_luma / max(dot(tinted, luminance_weights_rec709), eps), 0.5);
    rgb = clamp01(mix(rgb, tinted, 0.6));

    // Slightly more vibrant in hot, dry biomes; moodier in humid ones
    float sat_luma = dot(rgb, luminance_weights_rec709);
    rgb = mix(vec3(sat_luma), rgb, 1.0 + 0.04 * atmo_w.x - 0.05 * atmo_w.z);
#endif

    return rgb;
}

float vignette(vec2 uv) {
    const float vignette_size = 16.0;
    float vignette_intensity = 0.0;
#ifdef VIGNETTE
    vignette_intensity += 0.08 * VIGNETTE_INTENSITY;
#endif
#ifdef CINEMATIC_COLOR_GRADING
    vignette_intensity += 0.04 * CINEMATIC_VIGNETTE;
#endif

    float darkness_pulse = 1.0 - dampen(abs(cos(2.0 * frameTimeCounter)));

    float vignette
        = vignette_size * (uv.x * uv.y - uv.x) * (uv.x * uv.y - uv.y);
    vignette = pow(
        vignette,
        vignette_intensity + 0.1 * biome_cave + 0.3 * blindness
            + 0.2 * darkness_pulse * darknessFactor
    );

    return vignette;
}

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);

    scene_color = texelFetch(colortex5, texel, 0).rgb;

    float exposure = texelFetch(colortex5, ivec2(0), 0).a;

#ifdef BLOOM
    vec3 bloom = get_bloom();
    float bloom_intensity = 0.12 * BLOOM_INTENSITY;
#if MOOD_PRESET == MOOD_DREAMY
    bloom_intensity *= 1.85;
#elif MOOD_PRESET == MOOD_VIBRANT_SUNNY
    bloom_intensity *= 1.10;
#elif MOOD_PRESET == MOOD_MOODY_FOGGY
    bloom_intensity *= 1.25;
#elif MOOD_PRESET == MOOD_RETRO
    bloom_intensity *= 1.30;
#elif MOOD_PRESET == MOOD_CINEMA
    bloom_intensity *= 1.05;
#endif

    scene_color = mix(scene_color, bloom, bloom_intensity);

#ifdef BLOOMY_FOG
    float fog_transmittance = texture(colortex3, uv * taau_render_scale).x;
    scene_color = mix(
        bloom,
        scene_color,
        pow(fog_transmittance, BLOOMY_FOG_INTENSITY)
    );
#endif
#endif

    scene_color *= exposure;

#ifdef CINEMATIC_ANAMORPHIC
    scene_color += anamorphic_flare(exposure);
#endif

#if defined VIGNETTE || defined CINEMATIC_COLOR_GRADING
    scene_color *= vignette(uv);
#endif

    scene_color = grade_input(scene_color);

    scene_color = tonemap(scene_color);

    scene_color = clamp01(scene_color * working_to_display_color);
    scene_color = grade_output(scene_color);

#if 0 // Tonemap plot
	const float scale = 2.0;
	vec2 uv_scaled = uv * scale * vec2(1.0, 1.0 / aspectRatio);
	float x = uv_scaled.x;
	float y = tonemap(vec3(x)).x;

	if (abs(uv_scaled.x - 1.0) < 0.001 * scale) scene_color = vec3(1.0, 0.0, 0.0);
	if (abs(uv_scaled.y - 1.0) < 0.001 * scale) scene_color = vec3(1.0, 0.0, 0.0);
	if (abs(uv_scaled.y - y) < 0.001 * scale) scene_color = vec3(1.0);
#endif
}
