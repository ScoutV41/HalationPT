/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/program/final.glsl:
  CAS, dithering, debug views

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

layout(location = 0) out vec3 fragment_color;

in vec2 uv;

// ------------
//   Uniforms
// ------------

uniform sampler2D colortex0; // Scene color

#if DEBUG_VIEW == DEBUG_VIEW_SAMPLER
uniform sampler2D DEBUG_SAMPLER;
#endif

uniform float viewHeight;
uniform float frameTimeCounter;

#if defined CINEMATIC_CHROMATIC_ABERRATION
uniform vec2 view_pixel_size;
#endif
#if defined CINEMATIC_CHROMATIC_ABERRATION || defined LENS_RAINDROPS
uniform int isEyeInWater;
#endif

#ifdef LENS_RAINDROPS
uniform float rainStrength;
uniform ivec2 eyeBrightnessSmooth;
uniform float viewWidth;
#endif

#if defined WORLD_NETHER
uniform sampler2D shadowtex0;
#endif

#include "/include/post_processing/fsr1.glsl"
#include "/include/utility/bicubic.glsl"
#include "/include/utility/color.glsl"
#include "/include/utility/dithering.glsl"
#include "/include/utility/text_rendering.glsl"

#if DEBUG_VIEW == DEBUG_VIEW_GI
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform vec2 view_res;
uniform vec2 taa_offset;

uniform float near;
uniform float far;

uniform vec3 cameraPosition;
uniform int frameCounter;
uniform sampler2D depthtex0;
uniform sampler2D depthtex1;

#include "/include/utility/space_conversion.glsl"

#include "/include/lighting/rt/voxel_samplers.glsl"

uniform sampler2D rtgi_raw_sampler;
uniform sampler2D rtgi_history_sampler;
uniform sampler2D rtgi_accum_sampler;
uniform sampler2D rtgi_filtered_sampler;
#if GI_DEBUG == GI_DEBUG_HIT
uniform sampler2D rtgi_hit_sampler;
#elif GI_DEBUG == GI_DEBUG_EMITTER
uniform sampler2D rtgi_emitter_debug_sampler;
#endif
#if GI_DEBUG == GI_DEBUG_REJECT
uniform sampler2D rtgi_reject_sampler;
#endif
#if GI_DEBUG == GI_DEBUG_VARIANCE || GI_DEBUG == GI_DEBUG_SPP || GI_DEBUG == GI_DEBUG_BYPASS
uniform sampler2D rtgi_stats_even_sampler;
uniform sampler2D rtgi_stats_odd_sampler;
#endif
#if GI_DEBUG == GI_DEBUG_RESET
uniform sampler2D rtgi_state_sampler;
#endif

#include "/include/debug/gi_debug.glsl"
#endif

const int debug_text_scale = 2;
ivec2 debug_text_position = ivec2(0, int(viewHeight) / debug_text_scale);

#if DEBUG_VIEW == DEBUG_VIEW_WEATHER
#include "/include/misc/debug_weather.glsl"
#endif

vec3 min_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return min(a, min(b, min(c, min(d, f))));
}

vec3 max_of(vec3 a, vec3 b, vec3 c, vec3 d, vec3 f) {
    return max(a, max(b, max(c, max(d, f))));
}

#if defined CINEMATIC_CHROMATIC_ABERRATION
// Edge-weighted chromatic aberration: radial per-channel offsets that grow
// with the squared distance from the screen center, so the frame center
// stays clean and the effect only shows toward the edges. Amplified
// slightly while the camera is underwater.
vec3 apply_chromatic_aberration(vec3 color) {
    const float underwater_boost = 1.5;

    vec2 centered = uv - 0.5;
    float dist_sq = dot(centered, centered);

    float boost = isEyeInWater == 1 ? underwater_boost : 1.0;
    vec2 offset = centered * dist_sq * 2.0 * view_pixel_size
        * CINEMATIC_CA_INTENSITY * 3.0 * boost;

    vec3 sample_r = max0(texture(colortex0, uv + offset).rgb);
    vec3 sample_b = max0(texture(colortex0, uv - offset).rgb);

    color.r = display_eotf(sample_r).r;
    color.b = display_eotf(sample_b).b;

    return color;
}
#endif

#if defined LENS_RAINDROPS

#ifndef LENS_RAINDROPS_INTENSITY
#define LENS_RAINDROPS_INTENSITY 1.0
#endif

// Camera-lens raindrops: procedural droplets that randomly form on the lens
// while it rains under open sky, slowly streak downward under gravity while
// refracting the image, and fade away when the camera steps indoors.

float lens_raindrops_hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Evaluates the droplet owned by one grid cell at the absolute grid position p
// and keeps it whenever it is the strongest droplet found so far.

void lens_raindrops_cell(vec2 cell, vec2 p, float intensity, inout float mask, inout vec2 refraction, inout float highlight) {
    float h = lens_raindrops_hash(cell);

    // One droplet slot per cell, recycled over time with a random phase
    float period = mix(2.5, 6.5, fract(h * 7.31));
    float phase = frameTimeCounter / period + fract(h * 13.73);
    float cycle = floor(phase);
    float t = fract(phase);

    // Each cycle the slot spawns a droplet with some probability, so droplets
    // randomly form and disappear instead of covering the whole lens
    float density = clamp(0.10 + 0.45 * intensity, 0.05, 0.90);
    float roll = lens_raindrops_hash(cell + vec2(mod(cycle, 64.0) + 0.5));
    if (roll > density) return;

    // Droplet size, random spawn point within the cell and fall distance
    float radius = mix(0.10, 0.20, fract(h * 3.77)) * (0.7 + 0.3 * clamp(intensity, 0.0, 1.5));
    vec2 spawn = cell + vec2(fract(h * 5.17), mix(0.72, 0.92, fract(h * 9.41)));
    float fall = mix(0.6, 1.1, fract(h * 11.3));
    vec2 local = p - (spawn + vec2(0.0, -fall * t * t)); // gravity

    // The droplet elongates vertically as it accelerates downward
    local.y /= 1.0 + 2.5 * t * t;

    float d = length(local) / radius;
    if (d >= 1.0) return;

    // Fades in on formation and evaporates toward the end of the fall
    float life = smoothstep(0.0, 0.12, t) * (1.0 - smoothstep(0.75, 1.0, t));
    float m = (1.0 - smoothstep(0.85, 1.0, d)) * life;
    if (m <= 0.0) return;

    // Spherical-cap normal drives the refraction offset
    vec2 n_xy = local / max(radius, 1e-4);
    float n_z = sqrt(max(1.0 - dot(n_xy, n_xy), 0.0));
    vec2 r = n_xy * (1.0 - n_z) * radius * 0.35;

    // Specular catchlight from the upper left
    float hl = pow(clamp(dot(vec3(n_xy, n_z), normalize(vec3(-0.4, 0.6, 0.6))), 0.0, 1.0), 24.0);

    if (m > mask) {
        mask = m;
        refraction = r;
        highlight = hl * m;
    }
}

vec3 apply_lens_raindrops(vec3 color) {
    // Only while raining and under open sky. Both inputs are already smoothed,
    // so droplets fade away instead of popping when stepping under a roof.
    float sky_exposure = clamp(float(eyeBrightnessSmooth.y) / 240.0, 0.0, 1.0);
    float visibility = rainStrength * sky_exposure;
    if (visibility < 1e-3 || isEyeInWater != 0) return color;

    float intensity = clamp(LENS_RAINDROPS_INTENSITY, 0.0, 2.0);

    // Aspect-corrected cell grid so droplets stay circular
    const float cell_size = 0.15;
    vec2 grid_pos = vec2(uv.x * viewWidth / viewHeight, uv.y) / cell_size;
    vec2 cell = floor(grid_pos);

    // Droplets are continuous across cell borders, so neighbouring cells are
    // evaluated as well and the strongest droplet wins
    float mask = 0.0;
    vec2 refraction = vec2(0.0);
    float highlight = 0.0;

    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            lens_raindrops_cell(cell + vec2(float(i), float(j)), grid_pos, intensity, mask, refraction, highlight);
        }
    }

    if (mask > 0.0) {
        float amount = mask * visibility;
        float refract_scale = (0.4 + 0.6 * clamp(intensity, 0.0, 1.0)) * cell_size;
        vec2 through_uv = clamp(uv + refraction * refract_scale, vec2(0.0), vec2(1.0));

        vec3 through = display_eotf(max0(texture(colortex0, through_uv).rgb));

        // Subtle chromatic dispersion inside the droplet
        vec2 split = refraction * refract_scale * 0.25;
        through.r = display_eotf(max0(texture(colortex0, clamp(through_uv + split, vec2(0.0), vec2(1.0)))).rgb).r;
        through.b = display_eotf(max0(texture(colortex0, clamp(through_uv - split, vec2(0.0), vec2(1.0)))).rgb).b;

        vec3 result = color * (1.0 - 0.15 * amount); // faint contact shadow
        result = mix(result, through, amount);
        result += highlight * visibility * 0.3;

        color = result;
    }

    return color;
}

#endif

// FidelityFX contrast-adaptive sharpening filter
// https://github.com/GPUOpen-Effects/FidelityFX-CAS
vec3 cas_filter(sampler2D sampler, ivec2 texel, const float sharpness) {
#ifndef CAS
    return display_eotf(texelFetch(sampler, texel, 0).rgb);
#endif

    // Fetch 3x3 neighborhood
    // a b c
    // d e f
    // g h i
    vec3 a = texelFetch(sampler, texel + ivec2(-1, -1), 0).rgb;
    vec3 b = texelFetch(sampler, texel + ivec2(0, -1), 0).rgb;
    vec3 c = texelFetch(sampler, texel + ivec2(1, -1), 0).rgb;
    vec3 d = texelFetch(sampler, texel + ivec2(-1, 0), 0).rgb;
    vec3 e = texelFetch(sampler, texel, 0).rgb;
    vec3 f = texelFetch(sampler, texel + ivec2(1, 0), 0).rgb;
    vec3 g = texelFetch(sampler, texel + ivec2(-1, 1), 0).rgb;
    vec3 h = texelFetch(sampler, texel + ivec2(0, 1), 0).rgb;
    vec3 i = texelFetch(sampler, texel + ivec2(1, 1), 0).rgb;

    // Convert to sRGB before performing CAS
    a = display_eotf(a);
    b = display_eotf(b);
    c = display_eotf(c);
    d = display_eotf(d);
    e = display_eotf(e);
    f = display_eotf(f);
    g = display_eotf(g);
    h = display_eotf(h);
    i = display_eotf(i);

    // Soft min and max. These are 2x bigger (factored out the extra multiply)
    vec3 min_color = min_of(d, e, f, b, h);
    min_color += min_of(min_color, a, c, g, i);

    vec3 max_color = max_of(d, e, f, b, h);
    max_color += max_of(max_color, a, c, g, i);

    // Smooth minimum distance to the signal limit divided by smooth max
    vec3 w = clamp01(min(min_color, 2.0 - max_color) / max_color);
    w = 1.0 - sqr(1.0 - w); // Shaping amount of sharpening
    w *= -1.0 / mix(8.0, 5.0, sharpness);

    // Filter shape:
    // 0 w 0
    // w 1 w
    // 0 w 0
    vec3 weight_sum = 1.0 + 4.0 * w;
    return clamp01((b + d + f + h) * w + e) / weight_sum;
}


void main() {

    ivec2 texel = ivec2(gl_FragCoord.xy);

#ifdef FSR1
    fragment_color = fsr1_rcas(colortex0, texel, FSR1_RCAS_SHARPNESS);
#else
    if (abs(MC_RENDER_QUALITY - 1.0) < 0.01) {
        fragment_color
            = cas_filter(colortex0, texel, CAS_INTENSITY * 2.0 - 1.0);
    } else {
        fragment_color = catmull_rom_filter_fast_rgb(colortex0, uv, 0.6);
        fragment_color = display_eotf(fragment_color);
    }
#endif

#ifdef CINEMATIC_CHROMATIC_ABERRATION
    fragment_color = apply_chromatic_aberration(fragment_color);
#endif

#ifdef LENS_RAINDROPS
    fragment_color = apply_lens_raindrops(fragment_color);
#endif

    fragment_color = dither_8bit(fragment_color, bayer16(vec2(texel)));

#if DEBUG_VIEW == DEBUG_VIEW_SAMPLER
    if (clamp(texel, ivec2(0), ivec2(textureSize(DEBUG_SAMPLER, 0))) == texel) {
        fragment_color = texelFetch(DEBUG_SAMPLER, texel, 0).rgb;
        fragment_color = display_eotf(fragment_color);
    }
#elif DEBUG_VIEW == DEBUG_VIEW_WEATHER
    debug_weather(fragment_color);
#elif DEBUG_VIEW == DEBUG_VIEW_GI
    fragment_color = gi_debug_view(texel, uv, fragment_color);
    fragment_color = gi_debug_stamp_swatch(fragment_color, texel);
#endif

#if defined WORLD_NETHER
    // Must sample shadowtex0 so that the shadow map is rendered
    if (uv.x < 0.0) {
        fragment_color = texture(shadowtex0, uv).rgb;
    }
#endif
}

#include "/include/buffers.glsl"
