/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c1_blend_layers
  Combine:
   - Solid layer
   - Translucent layer
   - Fog
   - Clouds in front of translucents
   - LoD water
   - Rainbow

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

layout(location = 0) out vec3 fragment_color;

/* RENDERTARGETS: 0 */

#ifdef BLOOMY_FOG
layout(location = 1) out float bloomy_fog;

/* RENDERTARGETS: 0,3 */
#endif

in vec2 uv;

flat in vec3 ambient_color;
flat in vec3 water_ambient_color;
flat in vec3 light_color;

#ifdef WORLD_OVERWORLD
#include "/include/fog/overworld/parameters.glsl"
flat in OverworldFogParameters fog_params;
#endif

// ------------
//   Uniforms
// ------------

uniform sampler2D noisetex;

uniform sampler2D colortex0; // scene color
uniform sampler2D colortex3; // refraction data
uniform sampler2D colortex4; // sky map
uniform sampler2D colortex5; // scene history
uniform sampler2D colortex6; // volumetric fog scattering
uniform sampler2D colortex7; // volumetric fog transmittance
uniform sampler2D colortex11; // clouds history
uniform sampler2D colortex12; // clouds data
uniform sampler2D colortex13; // rendered translucent layer
uniform sampler2D colortex2; // stained glass optical filter data
uniform sampler2D colortex1; // gbuffer data 0 / distant water gbuffer

uniform sampler2D depthtex0;
uniform sampler2D depthtex1;

uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;

uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;

uniform mat4 shadowModelView;
uniform mat4 shadowProjection;

uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;

uniform float near;
uniform float far;

uniform float frameTimeCounter;
uniform float sunAngle;
uniform float rainStrength;
uniform float wetness;

uniform int worldTime;
uniform int moonPhase;
uniform int frameCounter;

uniform int isEyeInWater;
uniform float eyeAltitude;
uniform float blindness;
uniform float nightVision;
uniform float darknessFactor;

uniform vec3 light_dir;
uniform vec3 sun_dir;
uniform vec3 moon_dir;

uniform vec2 view_res;
uniform vec2 view_pixel_size;
uniform vec2 taa_offset;

uniform float eye_skylight;

uniform float biome_cave;
uniform float biome_may_rain;
uniform float biome_may_snow;

uniform float time_sunrise;
uniform float time_noon;
uniform float time_sunset;
uniform float time_midnight;

// ------------
//   Includes
// ------------

#define SSRT_LOD
#define TEMPORAL_REPROJECTION

#include "/include/fog/simple_fog.glsl"
#include "/include/fog/underwater_optics.glsl"
#include "/include/misc/lightning_flash.glsl"
#include "/include/misc/lod_mod_support.glsl"
#include "/include/misc/material_masks.glsl"
#include "/include/surface/fire_lava.glsl"
#include "/include/sky/projection.glsl"
#include "/include/utility/camera_split.glsl"
#include "/include/utility/color.glsl"
#include "/include/utility/encoding.glsl"
#include "/include/utility/fast_math.glsl"
#include "/include/utility/space_conversion.glsl"

#ifdef WORLD_OVERWORLD
#include "/include/fog/overworld/analytic.glsl"
#include "/include/sky/clouds/sampling.glsl"

#if defined CLOUD_SHADOWS || defined LOD_MOD_ACTIVE
uniform sampler2D colortex8;
uniform mat4 shadowModelViewInverse;

#include "/include/lighting/cloud_shadows.glsl"
#endif
#endif

#ifdef LOD_MOD_ACTIVE
#include "/include/misc/distant_water.glsl"
#endif

#if defined WORLD_OVERWORLD
// Split the existing air integral at the effective cloud depth. Estimate
// only the extinction in front, preserving the sampled light shafts. Light
// from farther fog crosses the cloud, whereas cloud light traverses only
// the near part of the fog. No inverse of cloud transmission is needed.
vec3 blend_air_and_cloud(
    vec3 scene, vec3 fog_light, vec3 fog_transmission,
    vec4 cloud, float cloud_distance, vec3 direction
) {
    vec3 result = scene * fog_transmission + fog_light;
#ifdef LOD_MOD_ACTIVE
    float fog_range = float(lod_render_distance);
#else
    float fog_range = far;
#endif
    if (cloud.a < 1.0 && cloud_distance < fog_range && isEyeInWater == 0) {
        vec2 mass = air_fog_analytic_airmass(cameraPosition, direction, cloud_distance);
        vec3 front = exp(-fog_params.rayleigh_scattering_coeff * mass.x
                         -fog_params.mie_extinction_coeff * mass.y);
        vec3 difference = max0(front - fog_transmission);
        vec3 behind = difference / max(1.0 - fog_transmission, eps);
        result += cloud.rgb * difference - (1.0 - cloud.a) * behind * fog_light;
    }
    return result;
}
#endif

vec3 apply_glass_filter(vec3 background_color, vec4 glass_filter_data) {
    if (glass_filter_data.a <= 0.5) {
        return background_color;
    }

    return background_color * glass_filter_data.rgb;
}

vec3 blend_layers_with_fog(
    vec3 background_color,
    vec4 translucent_color,
    vec4 glass_filter_data,
    vec3 front_position_world,
    vec3 back_position_world,
    float foreground_transmittance,
    bool is_translucent,
    bool is_water_surface,
    bool is_sky,
    bool front_is_hand,
    bool back_is_hand
) {
    if (back_is_hand) {
        if (is_translucent) {
            background_color
                = apply_glass_filter(background_color, glass_filter_data);
        }

        return background_color * (1.0 - translucent_color.a)
            + translucent_color.rgb;
    }

    // Apply analytic air fog behind translucents (skip when looking into water).

#if defined WORLD_OVERWORLD
    if (is_translucent && !(is_water_surface && isEyeInWater != 1)) {
#ifdef CLOUD_SHADOWS
        vec3 fog_mid_scene = is_sky
            ? (front_position_world - cameraPosition)
            : (0.5 * (front_position_world + back_position_world)
               - cameraPosition);
        float behind_fog_shadow = get_cloud_shadows_fast(colortex8, fog_mid_scene);
#else
        const float behind_fog_shadow = 1.0;
#endif
        mat2x3 analytic_fog = air_fog_analytic(
            front_position_world,
            back_position_world,
            is_sky,
            eye_skylight,
            behind_fog_shadow
        );

        background_color = background_color * analytic_fog[1]
            + foreground_transmittance * analytic_fog[0];
    }
#endif

    if (is_translucent && glass_filter_data.a > 0.5) {
        // Physical optical filter for stained glass. The marker now lives in
        // colortex2, so water refraction data in colortex3 cannot trigger it.
        background_color
            = apply_glass_filter(background_color, glass_filter_data);
        return background_color * (1.0 - translucent_color.a)
            + translucent_color.rgb;
    }

    // Apply RGB Beer-Lambert water transmittance from colortex2 (default 1.0).
    if (is_translucent) {
        background_color *= glass_filter_data.rgb;
    }

    return background_color * (1.0 - translucent_color.a)
        + translucent_color.rgb;
}

#if defined FIRE_EMBERS || defined FIRE_SMOKE || defined HEAT_SHIMMER
// direction_world and view_distance use the view-ray origin in scene space.
// Match that origin after converting to canonical world coordinates.
vec3 get_fire_ray_origin_world() {
    return camera_world_position(cameraPosition)
        + gbufferModelViewInverse[3].xyz;
}

// Read a visible hot source from the existing G-buffer. The returned alpha is
// the source kind from get_fire_source_kind(); zero means no usable source.
// All fetches are clamped to the active render viewport for TAAU and FSR1.
vec4 read_fire_source(
    vec2 source_uv,
    ivec2 full_size,
    ivec2 full_active
) {
    if (any(lessThan(source_uv, vec2(0.0)))
        || any(greaterThan(source_uv, vec2(1.0)))) {
        return vec4(0.0);
    }

    ivec2 source_texel = ivec2(
        source_uv * taau_render_scale * vec2(full_size)
    );
    if (any(lessThan(source_texel, ivec2(0)))
        || any(greaterThanEqual(source_texel, full_active))) {
        return vec4(0.0);
    }

    float source_front_depth = texelFetch(depthtex0, source_texel, 0).x;
    float source_back_depth = texelFetch(depthtex1, source_texel, 0).x;

    float source_depth;
    float source_kind;
    bool source_is_lod = false;

    if (source_front_depth != source_back_depth) {
        // Translucent layer: the translucent water pass encodes hot-source
        // kind in colortex2.a (0.125=lava, 0.25=soul fire, 0.375=regular
        // fire). Water (a=0.0) and glass (a=1.0) in front of a source are
        // rejected since their payload cannot be safely paired with the
        // hot source's depth. Translucent hot sources are native-only.
        vec4 translucent_payload = texelFetch(colortex2, source_texel, 0);
        source_kind = floor(translucent_payload.a * 8.0 + 0.5);
        if (source_kind < 1.0 || source_kind > 3.0) {
            return vec4(0.0);
        }
        source_depth = source_front_depth;
        if (source_depth >= 1.0 || source_depth < hand_depth) {
            return vec4(0.0);
        }
    } else {
        // Opaque layer: read material from the colortex1 G-buffer.
        source_depth = source_front_depth;
#ifdef LOD_MOD_ACTIVE
        float source_front_depth_lod = texelFetch(lod_depth_tex, source_texel, 0).x;
        float source_back_depth_lod = texelFetch(lod_depth_tex_solid, source_texel, 0).x;
        bool source_front_is_lod = is_lod_terrain(source_front_depth, source_front_depth_lod);
        bool source_back_is_lod = is_lod_terrain(source_back_depth, source_back_depth_lod);
        if (source_front_is_lod != source_back_is_lod) {
            return vec4(0.0);
        }
        source_is_lod = source_front_is_lod;
        if (source_is_lod) {
            // LOD depth equality is required only when the LOD layer is the
            // selected source; a translucent LOD background behind a native
            // source must not reject it.
            if (source_front_depth_lod != source_back_depth_lod) {
                return vec4(0.0);
            }
            source_depth = source_front_depth_lod;
        }
#endif

        // Sky is invalid on every layer; the hand threshold is native-only because
        // LOD uses a different projection and has no hand depth layer.
        if (source_depth >= 1.0 || (!source_is_lod && source_depth < hand_depth)) {
            return vec4(0.0);
        }

        vec4 gbuffer_data = texelFetch(colortex1, source_texel, 0);
        uint material_mask = uint(round(
            255.0 * unpack_unorm_2x8(gbuffer_data.y).y
        ));
        source_kind = get_fire_source_kind(material_mask);
        if (source_kind <= 0.0) {
            return vec4(0.0);
        }
    }

    vec2 source_logical_uv = (vec2(source_texel) + 0.5)
        / vec2(full_size) * rcp(taau_render_scale);
    vec3 source_view = screen_to_view_space(
        vec3(source_logical_uv, source_depth),
        true,
        source_is_lod
    );
    vec3 source_world = view_to_scene_space(source_view)
        + camera_world_position(cameraPosition);
    return vec4(source_world, source_kind);
}

#if defined FIRE_EMBERS
// Accumulate a small, fixed set of ember billboards on the view ray at each
// nearby source's depth. This keeps the effect perspective-scaled without
// adding geometry, particles, or another color attachment.
vec3 get_fire_embers(
    vec2 screen_uv,
    vec3 direction_world,
    float view_distance,
    bool is_hand,
    ivec2 full_size,
    ivec2 full_active
) {
    if (FIRE_EMBERS_STRENGTH <= 0.0 || is_hand || isEyeInWater != 0) {
        return vec3(0.0);
    }

    vec3 result = vec3(0.0);
    vec2 logical_pixel = view_pixel_size * rcp(taau_render_scale);

    // Search only below the current pixel: the source is visible underneath
    // the rising effect. Nine taps bound the cost on every profile.
    for (int y = 0; y < 3; ++y) {
        for (int x = 0; x < 3; ++x) {
            vec2 source_offset = vec2(
                float(x - 1) * 9.0 * logical_pixel.x,
                -float(y + 1) * 11.0 * logical_pixel.y
            );
            vec4 source = read_fire_source(
                screen_uv + source_offset,
                full_size,
                full_active
            );
            if (source.a <= 0.0) {
                continue;
            }

            float source_distance = distance(source.xyz, get_fire_ray_origin_world());
            if (source_distance > 32.0
                || view_distance < source_distance - 0.35) {
                continue;
            }

            vec3 ray_position = get_fire_ray_origin_world()
                + direction_world * source_distance;
            vec3 offset = ray_position - source.xyz;
            if (offset.y < -0.10 || offset.y > 2.1
                || length(offset.xz) > 0.9) {
                continue;
            }

            float distance_fade = 1.0 - smoothstep(
                12.0,
                32.0,
                source_distance
            );
            vec3 cell = floor(source.xyz);
            for (int particle = 0; particle < 2; ++particle) {
                float seed = fire_hash(
                    cell + vec3(float(particle) * 17.0, 5.0, 11.0)
                );
                float ember = get_fire_ember(
                    offset,
                    frameTimeCounter,
                    seed
                );
                vec3 ember_color = abs(source.a - 2.0) < 0.5
                    ? vec3(0.20, 0.55, 1.0)
                    : vec3(1.0, 0.20, 0.025);
                result += ember_color * (ember * distance_fade);
            }
        }
    }

    return result * (1.4 * FIRE_EMBERS_STRENGTH);
}
#endif

#if defined FIRE_SMOKE
// Accumulate a soft plume on the view ray at each nearby source's depth.
// RGB is density-weighted for a stable average color; alpha is clamped so
// overlapping sources cannot produce an opaque full-screen artifact.
vec4 get_fire_smoke(
    vec2 screen_uv,
    vec3 direction_world,
    float view_distance,
    bool is_hand,
    ivec2 full_size,
    ivec2 full_active
) {
    if (FIRE_SMOKE_STRENGTH <= 0.0 || is_hand || isEyeInWater != 0) {
        return vec4(0.0);
    }

    vec4 result = vec4(0.0);
    vec2 logical_pixel = view_pixel_size * rcp(taau_render_scale);

    for (int y = 0; y < 3; ++y) {
        for (int x = 0; x < 3; ++x) {
            vec2 source_offset = vec2(
                float(x - 1) * 12.0 * logical_pixel.x,
                -float(y + 1) * 16.0 * logical_pixel.y
            );
            vec4 source = read_fire_source(
                screen_uv + source_offset,
                full_size,
                full_active
            );
            if (source.a <= 0.0) {
                continue;
            }

            float source_distance = distance(source.xyz, get_fire_ray_origin_world());
            if (source_distance > 40.0
                || view_distance < source_distance - 0.35) {
                continue;
            }

            vec3 ray_position = get_fire_ray_origin_world()
                + direction_world * source_distance;
            vec3 offset = ray_position - source.xyz;
            if (offset.y <= 0.02 || offset.y >= 3.2
                || length(offset.xz) > 1.4) {
                continue;
            }

            float distance_fade = 1.0 - smoothstep(
                16.0,
                40.0,
                source_distance
            );
            float seed = fire_hash(floor(source.xyz) + vec3(3.0, 9.0, 1.0));
            float density = get_fire_smoke_density(
                offset,
                frameTimeCounter,
                seed
            );
            vec3 smoke_color = abs(source.a - 2.0) < 0.5
                ? vec3(0.16, 0.20, 0.26)
                : vec3(0.16, 0.17, 0.19);
            float warm_base = 1.0 - smoothstep(0.1, 1.1, offset.y);
            smoke_color = mix(
                smoke_color,
                vec3(0.32, 0.12, 0.045),
                warm_base * 0.35
            );
            result.rgb += smoke_color * (density * distance_fade);
            result.a += density * distance_fade;
        }
    }

    float alpha = clamp(
        result.a * (0.24 * FIRE_SMOKE_STRENGTH),
        0.0,
        0.72
    );
    vec3 color = result.rgb / max(result.a, 1e-4);
    return vec4(color, alpha);
}
#endif

#if defined HEAT_SHIMMER
// Build a bounded logical-UV refraction offset from nearby hot sources. The
// result is capped to a few physical pixels before it reaches the scene fetch.
vec2 get_heat_shimmer_uv(
    vec2 screen_uv,
    vec3 direction_world,
    float view_distance,
    bool is_hand,
    ivec2 full_size,
    ivec2 full_active
) {
    if (HEAT_SHIMMER_STRENGTH <= 0.0 || is_hand || isEyeInWater != 0) {
        return vec2(0.0);
    }

    vec2 result = vec2(0.0);
    vec2 logical_pixel = view_pixel_size * rcp(taau_render_scale);

    for (int y = 0; y < 3; ++y) {
        for (int x = 0; x < 3; ++x) {
            vec2 source_offset = vec2(
                float(x - 1) * 8.0 * logical_pixel.x,
                -float(y + 1) * 10.0 * logical_pixel.y
            );
            vec4 source = read_fire_source(
                screen_uv + source_offset,
                full_size,
                full_active
            );
            if (source.a <= 0.0) {
                continue;
            }

            float source_distance = distance(source.xyz, get_fire_ray_origin_world());
            if (source_distance > 28.0
                || view_distance < source_distance - 0.35) {
                continue;
            }

            vec3 ray_position = get_fire_ray_origin_world()
                + direction_world * source_distance;
            vec3 offset = ray_position - source.xyz;
            if (offset.y <= 0.03 || offset.y >= 2.4
                || length(offset.xz) > 0.8) {
                continue;
            }

            float distance_fade = 1.0 - smoothstep(
                10.0,
                28.0,
                source_distance
            );
            float seed = fire_hash(floor(source.xyz) + vec3(7.0, 2.0, 5.0));
            result += get_heat_shimmer_field(
                offset,
                frameTimeCounter,
                seed
            ) * distance_fade;
        }
    }

    return clamp(result, vec2(-1.0), vec2(1.0))
        * logical_pixel * (2.5 * HEAT_SHIMMER_STRENGTH);
}
#endif
#endif

// https://iquilezles.org/www/articles/texture/texture.htm
vec4 smooth_filter(sampler2D sampler, vec2 coord) {
    vec2 res = vec2(textureSize(sampler, 0));

    coord = coord * res + 0.5;

    vec2 i, f = modf(coord, i);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    coord = i + f;

    coord = (coord - 0.5) / res;
    return texture(sampler, coord);
}

void main() {
    ivec2 texel = ivec2(gl_FragCoord.xy);

    // Sample textures

    float front_depth = texelFetch(depthtex0, texel, 0).x;
    float back_depth = texelFetch(depthtex1, texel, 0).x;

    vec4 refraction_data = texelFetch(colortex3, texel, 0);
    vec4 glass_filter_data = texelFetch(colortex2, texel, 0);
    vec4 translucent_color = texelFetch(colortex13, texel, 0);

#if defined VL
    vec3 fog_transmittance = smooth_filter(colortex6, uv).rgb;
    vec3 fog_scattering = smooth_filter(colortex7, uv).rgb;
#endif

    // LoD mod support

#ifdef LOD_MOD_ACTIVE
    float front_depth_lod = texelFetch(lod_depth_tex, texel, 0).x;
    float back_depth_lod = texelFetch(lod_depth_tex_solid, texel, 0).x;

    bool front_is_lod_terrain = is_lod_terrain(front_depth, front_depth_lod);
    bool back_is_lod_terrain = is_lod_terrain(back_depth, back_depth_lod);

    bool is_translucent_lod = front_depth_lod != back_depth_lod;
#else
#define front_depth_lod front_depth
#define back_depth_lod back_depth
#define front_is_lod_terrain false
#define back_is_lod_terrain false
#define is_translucent_lod false
#endif

    bool is_translucent = front_depth != back_depth;
    bool is_sky = back_depth == 1.0 && back_depth_lod == 1.0;
    bool is_glass_filter = is_translucent && glass_filter_data.a > 0.5;
    bool is_water_surface
        = is_translucent && !is_glass_filter && refraction_data != vec4(0.0);

    // Space conversions

    bool front_is_hand;
    bool back_is_hand;
    fix_hand_depth(front_depth, front_is_hand);
    fix_hand_depth(back_depth, back_is_hand);

    vec3 front_position_screen
        = vec3(uv, front_is_lod_terrain ? front_depth_lod : front_depth);
    bool still_sky = is_sky && !is_translucent && !is_translucent_lod
        && isEyeInWater == 0 && sky_is_stationary(colortex4);
    vec3 front_position_view = screen_to_view_space(
        front_position_screen,
        !still_sky,
        front_is_lod_terrain
    );
    vec3 front_position_scene = view_to_scene_space(front_position_view);
    vec3 front_position_world = front_position_scene + cameraPosition;

    vec3 back_position_screen
        = vec3(uv, back_is_lod_terrain ? back_depth_lod : back_depth);
    vec3 back_position_view
        = screen_to_view_space(back_position_screen, !still_sky, back_is_lod_terrain);
    vec3 back_position_scene = view_to_scene_space(back_position_view);
    vec3 back_position_world = back_position_scene + cameraPosition;

    vec3 front_to_surface
        = front_position_scene - gbufferModelViewInverse[3].xyz;
    vec3 direction_world;
    float view_distance;
    length_normalize(
        front_to_surface,
        direction_world,
        view_distance
    );

    // Refraction

    ivec2 full_size = textureSize(depthtex1, 0);
    ivec2 full_active = clamp(
        ivec2(ceil(vec2(full_size) * taau_render_scale - 0.5)),
        ivec2(1),
        full_size
    );
    vec2 fb_min = vec2(0.5) / vec2(full_size);
    vec2 fb_max = (vec2(full_active) - 0.5) / vec2(full_size);

    vec2 refracted_uv = uv;
    float layer_dist = abs(view_distance - length(back_position_view));

#if REFRACTION != REFRACTION_OFF
    if (is_translucent && !is_glass_filter
        && refraction_data != vec4(0.0)) {
        vec2 normal_tangent = vec2(
            unsplit_2x8(refraction_data.xy) * 2.0 - 1.0,
            unsplit_2x8(refraction_data.zw) * 2.0 - 1.0
        );

        vec2 candidate_uv = uv
            + normal_tangent.xy * rcp(max(view_distance, 1.0))
                * min(layer_dist, 8.0) * (0.1 * REFRACTION_INTENSITY);

        // Validate the refracted sample in the scaled framebuffer domain and
        // compare positive linear view depth across vanilla and LoD providers.
        if (clamp01(candidate_uv) == candidate_uv) {
            vec2 candidate_fb
                = clamp(candidate_uv * taau_render_scale, fb_min, fb_max);
            ivec2 refracted_texel = clamp(
                ivec2(candidate_fb * vec2(full_size)),
                ivec2(0),
                full_active - 1
            );
            float depth_refracted = texelFetch(depthtex1, refracted_texel, 0).x;
            float z_refracted;
#ifdef LOD_MOD_ACTIVE
            if (depth_refracted >= 1.0) {
                float depth_lod_ref
                    = texelFetch(lod_depth_tex_solid, refracted_texel, 0).x;
                z_refracted = depth_lod_ref < 1.0
                    ? screen_to_view_space_depth(
                          lod_projection_matrix_inverse,
                          depth_lod_ref
                      )
                    : 1e6;
            } else
#endif
            {
                fix_hand_depth(depth_refracted);
                z_refracted = depth_refracted < 1.0
                    ? screen_to_view_space_depth(
                          gbufferProjectionInverse,
                          depth_refracted
                      )
                    : 1e6;
            }

            if (z_refracted >= -front_position_view.z) {
                refracted_uv = candidate_uv;
            }
        }
    }
#endif

#if defined HEAT_SHIMMER
    // Keep water/glass refraction and LOD projection paths untouched. Accept
    // the shimmer fetch only when it stays in the active viewport and does not
    // cross a significant nearer-depth discontinuity.
    if (!is_translucent && !front_is_lod_terrain && !back_is_lod_terrain) {
        vec2 shimmer_uv = refracted_uv + get_heat_shimmer_uv(
            uv,
            direction_world,
            view_distance,
            front_is_hand || back_is_hand,
            full_size,
            full_active
        );
        if (clamp01(shimmer_uv) == shimmer_uv) {
            ivec2 shimmer_texel = ivec2(
                shimmer_uv * taau_render_scale * vec2(full_size)
            );
            if (all(greaterThanEqual(shimmer_texel, ivec2(0)))
                && all(lessThan(shimmer_texel, full_active))) {
                float shimmer_depth = texelFetch(
                    depthtex1,
                    shimmer_texel,
                    0
                ).x;
                bool shimmer_depth_ok = true;
                if (back_depth < 1.0 && shimmer_depth < 1.0) {
                    float heat_current_z = screen_to_view_space_depth(
                        gbufferProjectionInverse,
                        back_depth
                    );
                    float heat_sample_z = screen_to_view_space_depth(
                        gbufferProjectionInverse,
                        shimmer_depth
                    );
                    shimmer_depth_ok = heat_sample_z >= heat_current_z - 0.35;
                }
                if (shimmer_depth_ok) {
                    refracted_uv = shimmer_uv;
                }
            }
        }
    }
#endif

    vec2 refracted_fb_uv
        = clamp(refracted_uv * taau_render_scale, fb_min, fb_max);
    fragment_color = texture(colortex0, refracted_fb_uv).rgb;
    // Deferred shading already integrated clouds over the opaque surface.
    // Keep its background premultiplied by cloud transmission, separating
    // only the foreground source while blending water, glass and fog.
    vec4 foreground = vec4(0.0, 0.0, 0.0, 1.0);
#if defined WORLD_OVERWORLD
    float cloud_distance;
    vec4 cloud = read_clouds_and_aurora(refracted_uv, cloud_distance);
    if (cloud_distance < view_distance && !front_is_hand && !back_is_hand) {
        foreground = cloud;
        fragment_color -= foreground.rgb;
        translucent_color.rgb *= foreground.a;
    }
#endif
    vec3 original_color = fragment_color;

    // Draw LoD water

#if defined LOD_MOD_ACTIVE
    if (front_depth_lod != back_depth_lod) {
        // if there is a layer of LoD water behind the translucent layer, these
        // will store the position of that layer
        vec3 lod_position_screen = front_position_screen;
        vec3 lod_position_view = front_position_view;
        vec3 lod_position_scene = front_position_scene;
        vec3 lod_position_world = front_position_world;

        // detect whether translucent LoD terrain may be behind the translucent
        // layer
        float z_mc
            = screen_to_view_space_depth(gbufferProjectionInverse, front_depth);
        float z_lod = screen_to_view_space_depth(
            lod_projection_matrix_inverse,
            front_depth_lod
        );

        const float error_margin = 1.0;
        bool lod_behind_translucent
            = z_lod > z_mc + error_margin && back_depth == 1.0;

        if (front_is_lod_terrain || lod_behind_translucent) {
            if (lod_behind_translucent) {
                lod_position_screen = vec3(uv, front_depth_lod);
                lod_position_view = screen_to_view_space(
                    lod_projection_matrix_inverse,
                    lod_position_screen,
                    true
                );
                lod_position_scene = view_to_scene_space(lod_position_view);
                lod_position_world = lod_position_scene + cameraPosition;
            }

            // Unpack gbuffer data

            vec4 gbuffer_data = texelFetch(colortex1, texel, 0);
#ifdef VOXY
            // Opaque LoD pixels still hold their original G-buffer here.
            bool is_water = is_translucent_lod
                && unpack_unorm_2x8(gbuffer_data.y).y > 0.0;
#endif

            mat4x2 data = mat4x2(
                unpack_unorm_2x8(gbuffer_data.x),
                unpack_unorm_2x8(gbuffer_data.y),
                unpack_unorm_2x8(gbuffer_data.z),
                unpack_unorm_2x8(gbuffer_data.w)
            );

            vec3 tint = vec3(data[0], data[1].x);
            vec3 flat_normal = decode_unit_vector(data[2]);
            vec2 light_levels = data[3];

#ifdef DISTANT_HORIZONS
            uint material_mask = uint(255.0 * data[1].y);
            bool is_water = material_mask == MATERIAL_WATER;
#else
            float water_alpha = data[1].y;
#endif

            if (is_water) { // Water
                vec3 water_transmittance;
                vec3 lod_to_surface
                    = lod_position_scene - gbufferModelViewInverse[3].xyz;
                vec3 lod_direction_world;
                float lod_view_distance;
                length_normalize(
                    lod_to_surface,
                    lod_direction_world,
                    lod_view_distance
                );

                vec3 water_color = draw_distant_water(
                    lod_position_screen,
                    lod_position_view,
                    lod_position_scene,
                    lod_position_world,
                    lod_direction_world,
                    flat_normal,
                    tint,
                    light_levels,
                    lod_view_distance,
                    length_knowing_direction(
                        lod_position_scene - back_position_scene,
                        lod_direction_world
                    ),
                    water_transmittance
                );

                fragment_color = fragment_color * water_transmittance
                    + foreground.a * water_color;
            }

            back_position_world = lod_behind_translucent
                ? lod_position_world
                : back_position_world;
        }
    }
#endif

    // Blend layers

    fragment_color = blend_layers_with_fog(
        fragment_color,
        translucent_color,
        glass_filter_data,
        front_position_world,
        back_position_world,
        foreground.a,
        is_translucent,
        is_water_surface,
        is_sky,
        front_is_hand,
        back_is_hand
    );

    // Border fog

#ifdef BORDER_FOG
    fragment_color = mix(
        original_color,
        fragment_color,
        border_fog(front_position_scene, direction_world)
    );
#endif

    fragment_color += foreground.rgb;

#if defined FIRE_EMBERS
    // Add embers before fog so the existing atmospheric extinction applies.
    fragment_color += get_fire_embers(
        uv,
        direction_world,
        view_distance,
        front_is_hand || back_is_hand,
        full_size,
        full_active
    );
#endif

#if defined FIRE_SMOKE
    // Alpha-blend smoke before fog as well, keeping it in the scene's HDR
    // lighting path rather than applying it as a display-space overlay.
    vec4 smoke_sample = get_fire_smoke(
        uv,
        direction_world,
        view_distance,
        front_is_hand || back_is_hand,
        full_size,
        full_active
    );
    fragment_color = fragment_color * (1.0 - smoke_sample.a)
        + smoke_sample.rgb * smoke_sample.a;
#endif

    // Blend fog

#if defined VL
    // Volumetric fog

#if defined WORLD_OVERWORLD
    fragment_color = blend_air_and_cloud(
        fragment_color, fog_scattering, fog_transmittance,
        foreground, cloud_distance, direction_world
    );
#else
    fragment_color = fragment_color * fog_transmittance + fog_scattering;
#endif

#ifdef BLOOMY_FOG
    bloomy_fog
        = clamp01(dot(fog_transmittance, vec3(luminance_weights_rec2020)));
    bloomy_fog = isEyeInWater == 1.0 ? sqrt(bloomy_fog) : bloomy_fog;
#endif
#endif

#if !defined VL
    // Analytic fog

    if (isEyeInWater == 1) {
        // Underwater fog
        vec3 uw_light_dir = light_dir;
#ifdef SNELLS_WINDOW
        if (light_dir.y > 0.0) {
            const float air_over_water = 1.000293 / 1.333;
            uw_light_dir
                = -refract(-light_dir, vec3(0.0, 1.0, 0.0), air_over_water);
        }
#endif
        float LoV = dot(direction_world, uw_light_dir);
        vec3 underwater_abs
            = vec3(
                  WATER_ABSORPTION_R_UNDERWATER,
                  WATER_ABSORPTION_G_UNDERWATER,
                  WATER_ABSORPTION_B_UNDERWATER
              )
            * rec709_to_working_color * 0.85;
#ifdef ENHANCED_UNDERWATER_OPTICS
        underwater_abs = enhanced_underwater_absorption(underwater_abs);
#endif

        mat2x3 analytic_fog = water_fog_simple(
            light_color,
            water_ambient_color,
            underwater_abs,
            vec2(0.0, eye_skylight),
            view_distance,
            LoV,
            15.0 * (1.0 - eye_skylight)
        );

        fragment_color *= analytic_fog[1];
        fragment_color += analytic_fog[0];

#ifdef BLOOMY_FOG
        bloomy_fog = sqrt(clamp01(dot(analytic_fog[1], vec3(0.33))));
#endif
    } else {
#if defined WORLD_OVERWORLD
        // Overworld fog
#ifdef CLOUD_SHADOWS
#ifdef LOD_MOD_ACTIVE
        float fog_end = float(lod_render_distance);
#else
        float fog_end = far;
#endif
        vec3 fog_sample_scene = is_sky
            ? direction_world * (0.5 * fog_end)
            : 0.5 * front_position_scene;
        float analytic_fog_shadow
            = get_cloud_shadows_fast(colortex8, fog_sample_scene);
#else
        const float analytic_fog_shadow = 1.0;
#endif

        mat2x3 analytic_fog = air_fog_analytic(
            cameraPosition,
            front_position_world,
            is_sky,
            eye_skylight,
            analytic_fog_shadow
        );

        fragment_color = blend_air_and_cloud(
            fragment_color, analytic_fog[0], analytic_fog[1],
            foreground, cloud_distance, direction_world
        );

#ifdef BLOOMY_FOG
        bloomy_fog
            = clamp01(dot(analytic_fog[1], vec3(luminance_weights_rec2020)));
        bloomy_fog = isEyeInWater == 1 ? sqrt(bloomy_fog) : bloomy_fog;
#endif
#else
#ifdef BLOOMY_FOG
        bloomy_fog = 1.0;
#endif
#endif
    }
#endif

#ifdef BLOOMY_FOG
#if defined WORLD_NETHER
    bloomy_fog
        = spherical_fog(
              view_distance,
              nether_fog_start,
              nether_bloomy_fog_density
          ) * 0.33
        + 0.67;
#elif defined WORLD_END
    bloomy_fog = bloomy_fog * 0.5 + 0.5;
#endif
#endif
}
