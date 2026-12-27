#if !defined INCLUDE_SURFACE_FIRE_LAVA
#define INCLUDE_SURFACE_FIRE_LAVA

#include "/include/misc/material_masks.glsl"
#include "/include/utility/fast_math.glsl"

// ---------------------------------------------------------------------------
// Fire and lava simulation: temporal flicker for fire-based emitters and
// animated crust movement for lava surfaces. All noise is world-space stable
// so TAA remains stable. Flicker is seeded per block position so adjacent
// fire blocks flicker independently.
//
// This include is pure-function: all time/position inputs are passed as
// parameters so it can be used from both raster and compute contexts.
// ---------------------------------------------------------------------------

#ifndef FIRE_FLICKER_STRENGTH
#define FIRE_FLICKER_STRENGTH 1.0
#endif

#ifndef LAVA_CRUST_SPEED
#define LAVA_CRUST_SPEED 1.0
#endif

// ---------------------------------------------------------------------------
// Hash-based value noise for flicker (cheap, no texture fetch needed in
// compute contexts where noisetex may not be bound)
// ---------------------------------------------------------------------------

float fire_hash(vec3 p) {
    p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float fire_noise(vec3 x) {
    vec3 i = floor(x);
    vec3 f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(mix(fire_hash(i + vec3(0.0, 0.0, 0.0)), fire_hash(i + vec3(1.0, 0.0, 0.0)), f.x),
            mix(fire_hash(i + vec3(0.0, 1.0, 0.0)), fire_hash(i + vec3(1.0, 1.0, 0.0)), f.x), f.y),
        mix(mix(fire_hash(i + vec3(0.0, 0.0, 1.0)), fire_hash(i + vec3(1.0, 0.0, 1.0)), f.x),
            mix(fire_hash(i + vec3(0.0, 1.0, 1.0)), fire_hash(i + vec3(1.0, 1.0, 1.0)), f.x), f.y),
        f.z
    );
}

#ifndef FIRE_EMBERS_STRENGTH
#define FIRE_EMBERS_STRENGTH 1.0
#endif

// ---------------------------------------------------------------------------
// Shared fire-source classification for raster effects. The return value is
// 0 for a non-source, 1 for lava, 2 for soul fire, and 3 for regular fire.
// Keep this raw-mask based: deferred shading remaps emitter palette IDs later.
// ---------------------------------------------------------------------------

float get_fire_source_kind(uint material_mask) {
    if (material_mask == 39u || material_mask == 121u) {
        return 1.0;
    }
    if (material_mask == 43u || material_mask == 116u) {
        return 2.0;
    }
    if (material_mask == 36u || material_mask == 40u
        || material_mask == 114u || material_mask == 118u
        || material_mask == 120u || material_mask == 123u) {
        return 3.0;
    }
    return 0.0;
}

bool is_animated_fire_emitter(uint material_mask) {
    return get_fire_source_kind(material_mask) != 0.0;
}

// Raster positions often lie exactly on a block face. Nudge along the surface
// normal before flooring so the animation seed belongs to the owning block.
ivec3 get_fire_surface_cell(vec3 world_pos, vec3 normal) {
    float normal_length_sq = dot(normal, normal);
    vec3 unit_normal = normal_length_sq > 1e-8
        ? normal * inversesqrt(normal_length_sq)
        : vec3(0.0, 1.0, 0.0);
    return ivec3(floor(world_pos - unit_normal * 0.002));
}

// Evaluate one world-space ember at an offset from its source. The seed is
// stable per source/particle, while life cycles continuously upward. This is
// deliberately texture-free so the include remains usable in compute shaders.
float get_fire_ember(vec3 offset, float time, float seed) {
    float life = fract(time * 0.38 + seed);
    float angle = fire_hash(vec3(seed * 31.0, 4.7, 9.2)) * 6.2831853;
    float spread = mix(
        0.12,
        0.42,
        fire_hash(vec3(seed * 17.0, 1.3, 8.1))
    );
    vec3 center = vec3(
        cos(angle) * spread + sin(time * 1.3 + seed * 19.0) * life * 0.12,
        0.12 + life * 1.65,
        sin(angle) * spread
    );

    vec3 delta = offset - center;
    float size = mix(0.055, 0.022, life);
    float ember_distance = length(delta * vec3(1.0, 1.35, 1.0));
    float particle = 1.0 - smoothstep(size * 0.35, size, ember_distance);
    float envelope = smoothstep(0.0, 0.08, life)
        * (1.0 - smoothstep(0.72, 1.0, life));
    return particle * envelope;
}

#ifndef FIRE_SMOKE_STRENGTH
#define FIRE_SMOKE_STRENGTH 1.0
#endif

// Return a soft density for a rising smoke plume at an offset from its source.
// The plume widens and drifts with height; animated value noise breaks up the
// silhouette without requiring a texture or a particle buffer.
float get_fire_smoke_density(vec3 offset, float time, float seed) {
    if (offset.y <= 0.02 || offset.y >= 3.2) {
        return 0.0;
    }

    float height = clamp(offset.y / 3.2, 0.0, 1.0);
    vec2 wind = vec2(time * 0.035 + seed * 0.7, time * 0.012);
    vec2 plume_xz = offset.xz - wind * height;
    float radius = mix(0.18, 0.72, height);
    float radial = length(plume_xz);
    float plume = 1.0 - smoothstep(radius * 0.25, radius, radial);
    float vertical = smoothstep(0.02, 0.22, offset.y)
        * (1.0 - smoothstep(1.9, 3.2, offset.y));
    float noise = fire_noise(vec3(
        offset.xz * 2.1 + vec2(time * 0.06, -time * 0.04),
        offset.y * 1.3 - time * 0.25 + seed * 17.0
    ));
    return plume * vertical * mix(0.35, 1.0, noise);
}

#ifndef HEAT_SHIMMER_STRENGTH
#define HEAT_SHIMMER_STRENGTH 1.0
#endif

// Return a small animated refraction field above a hot source. Two independent
// noise channels provide the direction; the vertical envelope keeps the effect
// out of the source surface and fades it before the top of the plume.
vec2 get_heat_shimmer_field(vec3 offset, float time, float seed) {
    if (offset.y <= 0.03 || offset.y >= 2.4) {
        return vec2(0.0);
    }

    float vertical = smoothstep(0.03, 0.18, offset.y)
        * (1.0 - smoothstep(1.2, 2.4, offset.y));
    float noise_x = fire_noise(vec3(
        offset.xz * 3.2 + vec2(time * 0.17, -time * 0.11),
        offset.y * 2.4 - time * 1.1 + seed * 13.0
    ));
    float noise_y = fire_noise(vec3(
        offset.xz * 4.1 + vec2(-time * 0.09, time * 0.14),
        offset.y * 3.1 - time * 1.7 + seed * 7.0
    ));
    float mask = vertical * mix(0.35, 1.0, noise_x);
    return (vec2(noise_x, noise_y) * 2.0 - 1.0) * mask;
}

// ---------------------------------------------------------------------------
// Fire flicker
// ---------------------------------------------------------------------------
// Returns a multiplier in [1.0 - amplitude, 1.0 + amplitude] that modulates
// emission brightness. Uses two octaves of value noise scrolling upward at
// different speeds, seeded by block position so each fire block flickers
// independently. Soul fire uses a slower, subtler curve.

float get_fire_flicker(ivec3 cell, float time, bool is_soul) {
#ifndef FIRE_LAVA_SIMULATION
    return 1.0;
#endif

    // Seed per canonical world cell so adjacent fires flicker independently.
    vec3 cell_f = vec3(cell);
    float seed = fire_hash(cell_f);

    // Time offsets per block to desynchronize neighbors
    float t = time + seed * 37.0;

    float speed = is_soul ? 1.5 : 3.0;
    float amplitude = is_soul ? 0.15 : 0.30;

    // Two octaves scrolling upward (fire rises)
    float n1 = fire_noise(vec3(cell_f.xz * 1.7, t * speed + seed * 13.0));
    float n2 = fire_noise(vec3(cell_f.xz * 4.3 + 17.0, t * speed * 2.3 + seed * 7.0));

    float flicker = (n1 * 0.65 + n2 * 0.35) * 2.0 - 1.0; // [-1, 1]

    return 1.0 + flicker * amplitude * FIRE_FLICKER_STRENGTH;
}

// ---------------------------------------------------------------------------
// Lava crust movement
// ---------------------------------------------------------------------------
// Returns a multiplier for lava emission. Molten cracks glow bright ( > 1.0),
// cooled crust darkens ( < 1.0). The crust pattern slowly scrolls to simulate
// convection. Uses texture-based noise when available for smoother results.

float get_lava_crust(ivec3 cell, vec3 world_pos, float time) {
#ifndef LAVA_CRUST_MOVEMENT
    return 1.0;
#endif

    // The canonical cell seeds the animation; world_pos supplies the actual
    // surface pattern coordinates so raster and RTGI share one formula.
    float seed = fire_hash(vec3(cell));
    float t = time * 0.15 * LAVA_CRUST_SPEED + seed * 23.0;

    // Large-scale crust plates
    float plate = fire_noise(vec3(world_pos.xz * 0.8 + vec2(t, t * 0.7), seed * 5.0));

    // Fine crack detail
    float crack = fire_noise(vec3(world_pos.xz * 3.5 - vec2(t * 1.3, t), seed * 11.0));

    // Crust: dark plates with bright molten cracks between them
    float crust_mask = smoothstep(0.35, 0.65, plate);
    float crack_mask = smoothstep(0.55, 0.80, crack);

    // Molten cracks glow brighter, crust plates dim
    float brightness = mix(0.55, 1.0, crust_mask); // crust dimming
    brightness += crack_mask * (1.0 - crust_mask) * 0.8; // crack glow

    // Subtle global pulse (lava "breathing")
    brightness *= 0.92 + 0.08 * sin(time * 0.7 + seed * 6.2831);

    return brightness;
}

// ---------------------------------------------------------------------------
// Shared raster/RTGI entry points
// ---------------------------------------------------------------------------

// material_mask is the RAW block/mask ID, before emitter_palette_id remapping.
// The canonical cell controls the seed; world_pos controls the crust pattern.
float get_fire_emission_multiplier(
    uint material_mask,
    ivec3 cell,
    vec3 world_pos,
    float time
) {
#ifndef FIRE_LAVA_SIMULATION
    return 1.0;
#endif

    float source_kind = get_fire_source_kind(material_mask);
    if (source_kind == 0.0) {
        return 1.0;
    }

    float flicker = get_fire_flicker(cell, time, source_kind == 2.0);
    if (source_kind == 1.0) {
        float crust = get_lava_crust(cell, world_pos, time);
        return crust * (flicker * 0.5 + 0.5);
    }
    return flicker;
}

// Raster entry point — called after material_from() and specular decoding.
void apply_fire_lava_simulation(
    vec3 world_pos,
    vec3 normal,
    uint material_mask,
    float time,
    inout vec3 emission
) {
#if !defined FIRE_LAVA_SIMULATION
    return;
#endif

    // Early out: no emission to modulate
    if (max_of(emission) <= 0.0) {
        return;
    }

    ivec3 cell = get_fire_surface_cell(world_pos, normal);
    emission *= get_fire_emission_multiplier(material_mask, cell, world_pos, time);
}

#endif // INCLUDE_SURFACE_FIRE_LAVA
