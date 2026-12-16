#if !defined INCLUDE_SURFACE_RAIN_PUDDLES
#define INCLUDE_SURFACE_RAIN_PUDDLES

#include "/include/misc/material_masks.glsl"

#ifndef RAIN_PUDDLES_STRENGTH
#define RAIN_PUDDLES_STRENGTH 1.0
#endif

// Concentric raindrop ripples: expanding rings from stable per-cell drop
// centers, faded over their lifetime and thinned out during light rain.
float get_drop_ripples(vec2 coord) {
    const float cell_size = 0.5;       // spacing between raindrops, blocks
    const float ring_frequency = 30.0; // ring wave density
    const float ring_speed = 0.4;      // ring expansion speed, blocks per second
    const float ripple_lifetime = 1.5; // seconds before a ripple fades out

    vec2 cell = floor(coord / cell_size);
    vec2 cell_uv = fract(coord / cell_size);

    // Stable per-cell randoms: no time dependence, so TAA stays stable
    float rnd = texture(noisetex, cell * 0.0127 + 0.5).x;
    vec2 drop_offset = vec2(fract(rnd * 43.7585), fract(rnd * 91.1234)) * 0.5 + 0.25;

    float phase = fract(frameTimeCounter / ripple_lifetime + rnd);
    float d = length(cell_uv - drop_offset) * cell_size;
    float radius = phase * ring_speed * ripple_lifetime;

    float ring = sin((radius - d) * ring_frequency) * exp(-abs(radius - d) * 12.0);
    ring *= (1.0 - phase) * (1.0 - phase);
    ring *= step(rnd, rainStrength); // fewer drops during light rain

    return ring;
}

float get_puddle_noise(vec3 world_pos, vec3 flat_normal, vec2 light_levels) {
    const float puddle_frequency = 0.025;

    float puddle = texture(noisetex, world_pos.xz * puddle_frequency).w;
    puddle = linear_step(0.45, 0.55, puddle) * wetness * biome_may_rain
        * linear_step(0.9, 0.98, flat_normal.y);

    // Prevent puddles from appearing indoors
    puddle *= (1.0 - cube(light_levels.x))
        * linear_step(14.0 / 15.0, 1.0, light_levels.y);

    return puddle;
}

bool get_rain_puddles(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    float porosity,
    uint material_mask,
    inout vec3 normal,
    inout vec3 albedo,
    inout vec3 f0,
    inout float roughness,
    inout float ssr_multiplier
) {
#ifndef RAIN_PUDDLES
    return false;
#endif

    const float puddle_f0 = 0.02;
    const float puddle_roughness = 0.002;
    const float puddle_darkening_factor = 0.33;
    const float puddle_darkening_factor_porous = 0.67;

    if (wetness < 0.0 || biome_may_rain < 0.0
        || material_mask == MATERIAL_LEAVES) {
        return false;
    }

    float strength = RAIN_PUDDLES_STRENGTH;

    // Wet surface layer: darken and smooth slightly even outside puddles,
    // only on upward-facing blocks with open skylight
    float upward = step(0.9, flat_normal.y);
    float open_sky = (1.0 - cube(light_levels.x))
        * linear_step(14.0 / 15.0, 1.0, light_levels.y);
    float wet = clamp(wetness * biome_may_rain, 0.0, 1.0)
        * upward * open_sky * strength;

    albedo *= 1.0 - 0.15 * porosity * wet;
    roughness *= 1.0 - 0.25 * porosity * wet;

    float puddle = get_puddle_noise(world_pos, flat_normal, light_levels)
        * strength; // coverage scales with strength so 0.00 disables fully

    if (puddle < eps) {
        return false;
    }

    // Puddle darkening
    albedo *= 1.0 - puddle_darkening_factor_porous * porosity * puddle * strength;
    puddle *= 1.0 - porosity;
    albedo *= 1.0 - puddle_darkening_factor * puddle * strength;

    // Replace material with puddle material
    f0 = max(f0, mix(f0, vec3(puddle_f0), puddle));
    roughness = puddle_roughness;
    ssr_multiplier = max(ssr_multiplier, puddle);

    // Ripple animation
    const float h = 0.05;
    float ripple0 = get_drop_ripples(world_pos.xz);
    float ripple1 = get_drop_ripples(world_pos.xz + vec2(h, 0.0));
    float ripple2 = get_drop_ripples(world_pos.xz + vec2(0.0, h));

    vec3 ripple_normal = vec3(ripple1 - ripple0, ripple2 - ripple0, h);
    ripple_normal.xy
        *= 0.05
        * strength
        * smoothstep(
               0.0,
               0.1,
               abs(dot(flat_normal, normalize(world_pos - cameraPosition)))
        );
    ripple_normal = normalize(ripple_normal);
    ripple_normal = ripple_normal.xzy; // convert to world space

    normal = mix(normal, flat_normal, puddle);
    normal = mix(normal, ripple_normal, puddle * rainStrength);
    normal = normalize_safe(normal);

    return true;
}

#endif // INCLUDE_SURFACE_RAIN_PUDDLES
