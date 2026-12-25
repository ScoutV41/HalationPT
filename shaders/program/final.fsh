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

// A=colortex0 and B=colortex13. Each enabled optional post pass toggles
// the logical output buffer, so select the sampler with matching parity.
#ifdef FSR1
#ifdef MOTION_BLUR
#ifdef FXAA
#define SCENE_SAMPLER colortex13
#else
#define SCENE_SAMPLER colortex0
#endif
#else
#ifdef FXAA
#define SCENE_SAMPLER colortex0
#else
#define SCENE_SAMPLER colortex13
#endif
#endif
#else
#ifdef MOTION_BLUR
#ifdef FXAA
#define SCENE_SAMPLER colortex0
#else
#define SCENE_SAMPLER colortex13
#endif
#else
#ifdef FXAA
#define SCENE_SAMPLER colortex13
#else
#define SCENE_SAMPLER colortex0
#endif
#endif
#endif

uniform sampler2D SCENE_SAMPLER; // Scene color

#if DEBUG_VIEW == DEBUG_VIEW_SAMPLER
uniform sampler2D DEBUG_SAMPLER;
#endif

uniform float viewHeight;
uniform float frameTimeCounter;

#if defined CINEMATIC_CHROMATIC_ABERRATION
uniform vec2 view_pixel_size;
#endif
#if defined CINEMATIC_CHROMATIC_ABERRATION || defined LENS_RAINDROPS || defined ENVIRONMENTAL_LENS_VIGNETTE || defined IMMERSIVE_STATUS_VIGNETTES
uniform int isEyeInWater;
#endif

#ifdef LENS_RAINDROPS
uniform float rainStrength;
uniform float viewWidth;
#endif
#if defined LENS_RAINDROPS || defined ENVIRONMENTAL_LENS_VIGNETTE
uniform ivec2 eyeBrightnessSmooth;
#endif

#if defined HANDHELD_CAMERA_SWAY || defined ENVIRONMENTAL_LENS_VIGNETTE || defined IMMERSIVE_STATUS_VIGNETTES
uniform float aspectRatio;
#endif

#if defined ENVIRONMENTAL_LENS_VIGNETTE
uniform float biome_snowy;
#endif

#if defined IMMERSIVE_STATUS_VIGNETTES
uniform float blindness;
uniform float darknessFactor;
uniform float status_freezing; // smoothed custom uniform defined in shaders.properties
uniform float status_sneak;    // smoothed custom uniform defined in shaders.properties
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

    vec3 sample_r = max0(texture(SCENE_SAMPLER, uv + offset).rgb);
    vec3 sample_b = max0(texture(SCENE_SAMPLER, uv - offset).rgb);

    color.r = display_eotf(sample_r).r;
    color.b = display_eotf(sample_b).b;

    return color;
}
#endif

#if defined LENS_RAINDROPS

#ifndef LENS_RAINDROPS_INTENSITY
#define LENS_RAINDROPS_INTENSITY 1.0 // [0.0 0.25 0.5 0.75 1.0 1.25 1.5 1.75 2.0]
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

        vec3 through = display_eotf(max0(texture(SCENE_SAMPLER, through_uv).rgb));

        // Subtle chromatic dispersion inside the droplet
        vec2 split = refraction * refract_scale * 0.25;
        through.r = display_eotf(max0(texture(SCENE_SAMPLER, clamp(through_uv + split, vec2(0.0), vec2(1.0)))).rgb).r;
        through.b = display_eotf(max0(texture(SCENE_SAMPLER, clamp(through_uv - split, vec2(0.0), vec2(1.0)))).rgb).b;

        vec3 result = color * (1.0 - 0.15 * amount); // faint contact shadow
        result = mix(result, through, amount);
        result += highlight * visibility * 0.3;

        color = result;
    }

    return color;
}

#endif

#if defined ENVIRONMENTAL_LENS_VIGNETTE

#ifndef ENVIRONMENTAL_LENS_VIGNETTE_STRENGTH
#define ENVIRONMENTAL_LENS_VIGNETTE_STRENGTH 1.0 // [0.0 0.25 0.5 0.75 1.0 1.25 1.5 1.75 2.0]
#endif

// Environmental lens vignette: two procedural edge effects driven by what
// surrounds the camera. Inside powder snow or cold, dark surroundings a
// crystalline ice-frost rim creeps in from the edges of the screen and melts
// back near warm block light such as torches and lava. Submerged underwater,
// the edges of the view refract like water pressing against the lens.

float environmental_lens_hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Smooth value noise in [0, 1]
float environmental_lens_noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n00 = environmental_lens_hash(i);
    float n10 = environmental_lens_hash(i + vec2(1.0, 0.0));
    float n01 = environmental_lens_hash(i + vec2(0.0, 1.0));
    float n11 = environmental_lens_hash(i + vec2(1.0, 1.0));
    return mix(mix(n00, n10, f.x), mix(n01, n11, f.x), f.y);
}

vec3 apply_environmental_lens_vignette(vec3 color) {
    float strength = clamp(ENVIRONMENTAL_LENS_VIGNETTE_STRENGTH, 0.0, 2.0);
    if (strength <= 0.0) return color;

    float t = frameTimeCounter;

    // Chebyshev edge distance: 0 at the center, 1 along all four screen edges
    vec2 centered = (uv - 0.5) * vec2(aspectRatio, 1.0);
    vec2 edge_q = abs(uv - 0.5) * 2.0;
    float edge_dist = max(edge_q.x, edge_q.y);

    // Eye light levels, both already temporally smoothed
    float blocklight = clamp(float(eyeBrightnessSmooth.x) / 240.0, 0.0, 1.0);
    float skylight   = clamp(float(eyeBrightnessSmooth.y) / 240.0, 0.0, 1.0);

    // --------------------------
    //   Crystalline ice frost
    // --------------------------

    // Frost only forms inside powder snow, or in dark, cold (snowy)
    // surroundings away from both skylight and block light. It never forms
    // while the camera is submerged in water or lava.
    float frost_allowed = float(isEyeInWater == 0 || isEyeInWater == 3);
    float darkness = 1.0 - smoothstep(0.05, 0.45, max(skylight, blocklight));
    float frost_environment = frost_allowed * max(float(isEyeInWater == 3), biome_snowy * darkness);

    // Warm block light such as torches and lava melts the frost back
    float warmth = smoothstep(0.05, 0.55, blocklight);
    float frost_amount = frost_environment * (1.0 - 0.9 * warmth);

    if (frost_amount > 1e-3) {
        // Slowly drifting noise gives the rim an irregular, crystalline
        // boundary. The perturbation fades toward the border so the frost
        // always stays anchored to the edges of the screen.
        vec2 frost_p = centered * 2.5 + vec2(t * 0.04, -t * 0.03);
        float drift = environmental_lens_noise(frost_p) - 0.5;
        float facets = abs(environmental_lens_noise(frost_p * 2.3 + 17.3) - 0.5) * 2.0 - 0.5;

        float boundary = edge_dist - (drift * 0.45 + facets * 0.18) * (1.0 - edge_dist);
        float rim = smoothstep(0.60, 0.95, boundary);

        if (rim > 0.0) {
            // Crystalline refraction inside the frost
            vec2 refract_offset = facets * rim * 0.012 * vec2(0.8, -0.6);
            vec3 through = display_eotf(max0(texture(SCENE_SAMPLER, clamp(uv + refract_offset, vec2(0.0), vec2(1.0))).rgb));

            // Rare glints that blink as the frost slowly shifts
            vec2 cell = floor(centered * 18.0 + drift * 6.0);
            float glint = smoothstep(0.995, 1.0, environmental_lens_hash(cell + floor(t * 2.0) * 0.37));

            vec3 icy = vec3(0.70, 0.80, 0.95);
            float color_luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
            vec3 frosted = mix(mix(vec3(color_luma), icy, 0.45), through, 0.5) + glint * icy * rim * 0.6;

            float coverage = clamp(rim * frost_amount * strength * 0.9, 0.0, 1.0);
            color = mix(color, frosted, coverage);
        }
    }

    // ------------------------------
    //   Underwater refraction edge
    // ------------------------------

    if (isEyeInWater == 1) {
        // Organic, slowly moving wobble from two decorrelated noise channels
        vec2 water_p = centered * 2.0;
        vec2 wobble = vec2(
            environmental_lens_noise(water_p * 1.5 + vec2(t * 0.32, t * 0.21)) - 0.5,
            environmental_lens_noise(water_p * 1.5 + vec2(t * 0.26 + 7.3, t * 0.18 + 3.1)) - 0.5
        );

        float edge_v = smoothstep(0.30, 1.0, edge_dist);

        // Water pressing against the lens bends the image near the edges
        vec2 refract_uv = clamp(uv + wobble * (edge_v * edge_v) * 0.05 * strength, vec2(0.0), vec2(1.0));
        vec3 through = display_eotf(max0(texture(SCENE_SAMPLER, refract_uv).rgb));
        color = mix(color, through, edge_v * 0.85);

        // Faint darkening with a cool tint right at the very edge
        float rim_v = smoothstep(0.75, 1.0, edge_dist + wobble.x * 0.1);
        color = mix(color, color * vec3(0.65, 0.80, 0.85), rim_v * 0.5 * min(strength, 1.0));
    }

    return color;
}

#endif

#if defined IMMERSIVE_STATUS_VIGNETTES

#ifndef IMMERSIVE_STATUS_VIGNETTES_STRENGTH
#define IMMERSIVE_STATUS_VIGNETTES_STRENGTH 1.0 // [0.0 0.25 0.5 0.75 1.0 1.25 1.5 1.75 2.0]
#endif

// Immersive status vignettes: subtle screen-edge cues driven by the player's
// own state. A creeping frost rim forms while frozen in powder snow, a
// rhythmic dark pulse vignette plays during the Warden's darkness or
// blindness, and sneaking applies a gentle "Stealth Focus" with darkened
// peripherals and a slightly contrastier center. Every effect is anchored to
// the edges of the screen and fades to nothing at the center.

float status_vignette_hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Smooth value noise in [0, 1]
float status_vignette_noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n00 = status_vignette_hash(i);
    float n10 = status_vignette_hash(i + vec2(1.0, 0.0));
    float n01 = status_vignette_hash(i + vec2(0.0, 1.0));
    float n11 = status_vignette_hash(i + vec2(1.0, 1.0));
    return mix(mix(n00, n10, f.x), mix(n01, n11, f.x), f.y);
}

vec3 apply_immersive_status_vignettes(vec3 color) {
    float strength = clamp(IMMERSIVE_STATUS_VIGNETTES_STRENGTH, 0.0, 2.0);
    if (strength <= 0.0) return color;

    float t = frameTimeCounter;

    // Chebyshev edge distance: 0 at the center, 1 along all four screen edges
    vec2 centered = (uv - 0.5) * vec2(aspectRatio, 1.0);
    vec2 edge_q = abs(uv - 0.5) * 2.0;
    float edge_dist = max(edge_q.x, edge_q.y);

    // Cap applied to every effect so high slider values stay non-intrusive
    float amount = min(strength, 1.5);

    // --------------------------
    //   Creeping frost rim
    // --------------------------

    // status_freezing (shaders.properties) rises slowly while the camera is
    // inside powder snow and melts back faster after leaving, so the rim
    // creeps in instead of popping.
    if (status_freezing > 1e-3) {
        // Slowly drifting noise gives the rim an irregular, crystalline
        // boundary that stays anchored to the edges of the screen
        vec2 frost_p = centered * 2.2 + vec2(t * 0.05, -t * 0.04);
        float drift = status_vignette_noise(frost_p) - 0.5;

        float boundary = edge_dist - drift * 0.35 * (1.0 - edge_dist);
        float rim = smoothstep(0.58, 0.96, boundary);

        float coverage = clamp(rim * status_freezing * 0.45 * amount, 0.0, 1.0);

        // Icy, slightly lifted tint toward the edges of the screen
        vec3 icy = vec3(0.72, 0.82, 0.96);
        color = mix(color, mix(color, icy, 0.30) + vec3(0.06 * rim), coverage);
    }

    // ------------------------------
    //   Rhythmic dark pulse vignette
    // ------------------------------

    // The Warden's darkness (darknessFactor) and blindness share one
    // heartbeat-shaped pulse so both read as a rhythm rather than a flat dim
    float dark_env = max(blindness, darknessFactor);
    if (dark_env > 1e-3) {
        // One thump every ~1.8 s, with a short decay after each peak
        float beat = pow(max(0.0, sin(t * 3.49)), 6.0);
        float pulse = dark_env * (0.55 + 0.45 * beat);

        // Only the edges darken; the center of the view stays usable
        float vign = smoothstep(0.25, 1.0, edge_dist);
        color *= 1.0 - vign * pulse * 0.45 * amount;
    }

    // -----------------
    //   Stealth Focus
    // -----------------

    // Sneaking narrows attention: the periphery dims slightly and the center
    // gains a touch of contrast. status_sneak is smoothed so the change eases
    // in and out instead of popping.
    if (status_sneak > 1e-3) {
        float sneak = status_sneak * amount;

        float periph = smoothstep(0.35, 1.0, edge_dist);
        color *= 1.0 - periph * sneak * 0.22;

        // Contrast boost around mid-gray, masked to the center of the screen
        float center_mask = 1.0 - smoothstep(0.15, 0.60, edge_dist);
        vec3 boosted = clamp((color - 0.5) * (1.0 + 0.12 * sneak) + 0.5, 0.0, 1.0);
        color = mix(color, boosted, center_mask);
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

    ivec2 max_texel = max(textureSize(sampler, 0) - 1, ivec2(0));

    // Fetch 3x3 neighborhood
    // a b c
    // d e f
    // g h i
    vec3 a = texelFetch(sampler, clamp(texel + ivec2(-1, -1), ivec2(0), max_texel), 0).rgb;
    vec3 b = texelFetch(sampler, clamp(texel + ivec2(0, -1), ivec2(0), max_texel), 0).rgb;
    vec3 c = texelFetch(sampler, clamp(texel + ivec2(1, -1), ivec2(0), max_texel), 0).rgb;
    vec3 d = texelFetch(sampler, clamp(texel + ivec2(-1, 0), ivec2(0), max_texel), 0).rgb;
    vec3 e = texelFetch(sampler, texel, 0).rgb;
    vec3 f = texelFetch(sampler, clamp(texel + ivec2(1, 0), ivec2(0), max_texel), 0).rgb;
    vec3 g = texelFetch(sampler, clamp(texel + ivec2(-1, 1), ivec2(0), max_texel), 0).rgb;
    vec3 h = texelFetch(sampler, clamp(texel + ivec2(0, 1), ivec2(0), max_texel), 0).rgb;
    vec3 i = texelFetch(sampler, clamp(texel + ivec2(1, 1), ivec2(0), max_texel), 0).rgb;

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
    vec3 w = clamp01(min(min_color, 2.0 - max_color) / max(max_color, vec3(eps)));
    w = 1.0 - sqr(1.0 - w); // Shaping amount of sharpening
    w *= -1.0 / mix(8.0, 5.0, sharpness);

    // Filter shape:
    // 0 w 0
    // w 1 w
    // 0 w 0
    vec3 weight_sum = 1.0 + 4.0 * w;
    return clamp01((b + d + f + h) * w + e) / weight_sum;
}


#if defined HANDHELD_CAMERA_SWAY

#ifndef HANDHELD_CAMERA_SWAY_STRENGTH
#define HANDHELD_CAMERA_SWAY_STRENGTH 1.0 // [0.0 0.25 0.5 0.75 1.0 1.25 1.5 1.75 2.0]
#endif

// Handheld camera sway: a gentle, multi-frequency drift of the sampled image
// that mimics a camera operator's breathing and small hand movements, plus a
// micro-tilt. A 1.01x overscan zoom shrinks the sampled area so the sway and
// the tilt can never reach past the edges of the frame, and the final clamp
// guarantees that no black borders can appear at any strength.

float sway_hash(float n) {
    return fract(sin(n) * 43758.5453123);
}

// Smooth 1D value noise in [-1, 1] for the slow wandering drift
float sway_noise(float x) {
    float i = floor(x);
    float f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(sway_hash(i), sway_hash(i + 1.0), f) * 2.0 - 1.0;
}

vec2 handheld_camera_sway_uv(vec2 base_uv) {
    float strength = clamp(HANDHELD_CAMERA_SWAY_STRENGTH, 0.0, 2.0);
    if (strength <= 0.0) return base_uv;

    float t = frameTimeCounter;

    // Multi-frequency organic motion: a slow wandering drift, a breathing
    // oscillation and two faster hand-tremor octaves, decorrelated between
    // the axes. Peak combined amplitude is ~1.6 units per axis.
    vec2 sway = vec2(0.0);
    sway += vec2(sway_noise(t * 0.11), sway_noise(t * 0.11 + 37.7));
    sway += vec2(sin(t * 1.25), sin(t * 1.05 + 1.3)) * 0.40;
    sway += vec2(sin(t * 2.9 + 0.7), cos(t * 3.3 + 2.1)) * 0.14;
    sway += vec2(sin(t * 5.1 + 4.4), cos(t * 4.7 + 0.9)) * 0.07;

    // Map to UV offsets: at strength 1 the drift peaks well under two pixels
    // per axis at 1080p. The x offset is divided by the aspect ratio so both
    // axes move by the same number of pixels.
    vec2 offset = sway * (0.0008 * strength);
    offset.x /= aspectRatio;

    // Micro-tilt: a slow roll of at most ~0.06 degrees per unit strength
    float tilt = (0.6 * sin(t * 0.35) + 0.4 * sway_noise(t * 0.07 + 11.3)) * 0.0011 * strength;

    // Safe overscan: the 1% zoom leaves a 0.005 UV margin per edge, which the
    // offsets and the tilt cannot exceed (worst case ~0.0037 at strength 2)
    const float overscan = 1.01;
    vec2 centered = (base_uv - 0.5) / overscan;

    float sin_tilt = sin(tilt);
    float cos_tilt = cos(tilt);
    centered = vec2(
        centered.x * cos_tilt - centered.y * sin_tilt,
        centered.x * sin_tilt + centered.y * cos_tilt
    );

    return clamp(centered + offset + 0.5, vec2(0.0), vec2(1.0));
}

#endif


void main() {

    ivec2 texel = ivec2(gl_FragCoord.xy);

#ifdef HANDHELD_CAMERA_SWAY
    // The sway resamples the scene at fractional positions, which the
    // texel-exact FSR1/CAS fetches cannot do, so the swayed base fetch uses
    // the bicubic path instead
    fragment_color = catmull_rom_filter_fast_rgb(SCENE_SAMPLER, handheld_camera_sway_uv(uv), 0.6);
    fragment_color = display_eotf(fragment_color);
#else
#ifdef FSR1
    fragment_color = fsr1_rcas(SCENE_SAMPLER, texel, FSR1_RCAS_SHARPNESS);
#else
    if (abs(MC_RENDER_QUALITY - 1.0) < 0.01) {
        fragment_color
            = cas_filter(SCENE_SAMPLER, texel, CAS_INTENSITY * 2.0 - 1.0);
    } else {
        fragment_color = catmull_rom_filter_fast_rgb(SCENE_SAMPLER, uv, 0.6);
        fragment_color = display_eotf(fragment_color);
    }
#endif
#endif

#ifdef CINEMATIC_CHROMATIC_ABERRATION
    fragment_color = apply_chromatic_aberration(fragment_color);
#endif

#ifdef LENS_RAINDROPS
    fragment_color = apply_lens_raindrops(fragment_color);
#endif

#ifdef ENVIRONMENTAL_LENS_VIGNETTE
    fragment_color = apply_environmental_lens_vignette(fragment_color);
#endif

#ifdef IMMERSIVE_STATUS_VIGNETTES
    fragment_color = apply_immersive_status_vignettes(fragment_color);
#endif

    fragment_color = dither_8bit(fragment_color, bayer16(vec2(texel)));

#if DEBUG_VIEW == DEBUG_VIEW_SAMPLER
    if (all(equal(clamp(texel, ivec2(0), ivec2(textureSize(DEBUG_SAMPLER, 0)) - 1), texel))) {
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
