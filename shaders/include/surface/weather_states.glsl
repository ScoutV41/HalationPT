#if !defined INCLUDE_SURFACE_WEATHER_STATES
#define INCLUDE_SURFACE_WEATHER_STATES

#include "/include/misc/material_masks.glsl"
#include "/include/utility/fast_math.glsl"
#include "/include/weather/core.glsl"

#ifndef WEATHER_SURFACE_STATES_STRENGTH
#define WEATHER_SURFACE_STATES_STRENGTH 1.0
#endif

// ---------------------------------------------------------------------------
// Weather-driven surface states: snow accumulation, ice formation, frost,
// and mud. All coverage masks use world-space stable noise so TAA remains
// stable. Every effect is gated by open-sky visibility (same pattern as
// rain puddles) so indoor surfaces are never affected.
// ---------------------------------------------------------------------------

// Shared indoor/exposure gate: block light must be low and sky light high.
float weather_exposure(vec2 light_levels) {
    return (1.0 - cube(light_levels.x))
        * linear_step(14.0 / 15.0, 1.0, light_levels.y);
}

// Upward-facing mask with a soft slope tolerance.
float weather_upward(vec3 flat_normal) {
    return linear_step(0.75, 0.95, flat_normal.y);
}

// Large-scale patchy noise for coverage breakup. Stable in world space.
float weather_patch_noise(vec3 world_pos, float frequency, float offset) {
    return texture(noisetex, world_pos.xz * frequency + offset).w;
}

// ---------------------------------------------------------------------------
// Snow accumulation
// ---------------------------------------------------------------------------
// Snow builds up on upward-facing exposed surfaces when the air temperature
// is below freezing and the biome supports snowfall. Accumulation persists
// after precipitation stops and melts when temperature rises above freezing.
// The melt/freeze cycle is driven by the slow weather temperature signal.

float get_snow_coverage(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    uint material_mask,
    float temperature
) {
#ifndef SNOW_ACCUMULATION
    return 0.0;
#endif

    // Exclude materials that should never hold snow
    if (material_mask == MATERIAL_WATER
        || material_mask == MATERIAL_LEAVES
        || material_mask == MATERIAL_SMALL_PLANTS
        || material_mask == MATERIAL_TALL_PLANTS_LOWER
        || material_mask == MATERIAL_TALL_PLANTS_UPPER
        || material_mask == MATERIAL_LAVA) {
        return 0.0;
    }

    float upward = weather_upward(flat_normal);
    if (upward <= 0.0) {
        return 0.0;
    }

    float exposure = weather_exposure(light_levels);
    if (exposure <= 0.0) {
        return 0.0;
    }

    // Freezing threshold: temperature below ~0.35 allows accumulation.
    // Above ~0.55 everything melts. Hysteresis comes from the slow-moving
    // weather temperature signal itself.
    float freezing = 1.0 - smoothstep(0.35, 0.55, temperature);

    // Biome gate: snowy biomes accumulate readily, temperate biomes only
    // during cold snaps, arid biomes rarely.
    float biome_gate = clamp01(biome_may_snow + 0.3 * biome_snowy);

    // Active snowfall boosts accumulation; existing cover persists via the
    // freezing term even when rainStrength drops to zero.
    float snowfall = rainStrength * biome_may_snow;
    float accumulation = clamp01(freezing * biome_gate + 0.5 * snowfall * freezing);

    if (accumulation <= 0.0) {
        return 0.0;
    }

    // Patchy edges: large-scale noise breaks up the coverage boundary so
    // snow doesn't appear as a uniform overlay.
    float patch = weather_patch_noise(world_pos, 0.08, 17.3);
    float patch_mask = smoothstep(0.30, 0.55, patch + 0.3 * accumulation);

    // Fine detail noise for surface variation
    float detail = weather_patch_noise(world_pos, 0.45, 41.7);

    float coverage = accumulation * patch_mask * upward * exposure;
    coverage *= 0.85 + 0.15 * detail;

    return clamp01(coverage * SNOW_ACCUMULATION_STRENGTH);
}

void apply_snow(
    float coverage,
    inout vec3 albedo,
    inout float roughness,
    inout float porosity,
    inout float sss_amount,
    inout vec3 f0
) {
    if (coverage <= 0.0) {
        return;
    }

    // Snow albedo: bright, slightly blue-tinted white in linear space
    const vec3 snow_albedo = vec3(0.90, 0.93, 0.98);
    albedo = mix(albedo, snow_albedo, coverage);

    // Snow is rough and non-porous
    roughness = mix(roughness, 0.85, coverage);
    porosity = mix(porosity, 0.0, coverage);
    sss_amount = mix(sss_amount, 0.15, coverage);
    f0 = mix(f0, vec3(0.02), coverage);
}

// ---------------------------------------------------------------------------
// Ice formation on water
// ---------------------------------------------------------------------------
// When temperature drops below freezing, exposed water surfaces develop an
// ice layer. The ice is smooth, slightly blue-tinted, and highly reflective.
// Coverage grows from the edges inward using noise, and recedes when warm.

float get_ice_coverage(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    uint material_mask,
    float temperature
) {
#ifndef ICE_FORMATION
    return 0.0;
#endif

    if (material_mask != MATERIAL_WATER) {
        return 0.0;
    }

    float exposure = weather_exposure(light_levels);
    if (exposure <= 0.0) {
        return 0.0;
    }

    // Ice forms below ~0.30 temperature, fully melts above ~0.50
    float freezing = 1.0 - smoothstep(0.30, 0.50, temperature);
    if (freezing <= 0.0) {
        return 0.0;
    }

    // Biome gate: cold biomes freeze readily
    float biome_gate = clamp01(biome_may_snow + 0.5 * biome_snowy + 0.2 * biome_may_rain);

    float ice_base = freezing * biome_gate * exposure;
    if (ice_base <= 0.0) {
        return 0.0;
    }

    // Patchy ice growth: noise creates organic-looking ice edges
    float patch = weather_patch_noise(world_pos, 0.12, 73.1);
    float patch_mask = smoothstep(0.25, 0.60, patch + 0.4 * ice_base);

    // Cracks and thickness variation
    float detail = weather_patch_noise(world_pos, 0.35, 91.7);

    float coverage = ice_base * patch_mask;
    coverage *= 0.80 + 0.20 * detail;

    return clamp01(coverage * ICE_FORMATION_STRENGTH);
}

void apply_ice(
    float coverage,
    inout vec3 albedo,
    inout float roughness,
    inout vec3 f0,
    inout float ssr_multiplier,
    inout float sss_amount
) {
    if (coverage <= 0.0) {
        return;
    }

    // Ice: slightly blue-tinted, smooth, reflective
    const vec3 ice_tint = vec3(0.75, 0.85, 0.95);
    albedo = mix(albedo, ice_tint, coverage * 0.6);

    roughness = mix(roughness, 0.08, coverage);
    f0 = mix(f0, vec3(0.02), coverage);
    ssr_multiplier = max(ssr_multiplier, coverage);
    sss_amount = max(sss_amount, coverage * 0.5);
}

// ---------------------------------------------------------------------------
// Frost formation
// ---------------------------------------------------------------------------
// Frost appears on exposed upward surfaces when it's cold and humid but not
// actively precipitating. It's a subtler effect than snow — a crystalline
// white tint with increased roughness, patchy at the edges.

float get_frost_coverage(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    uint material_mask,
    float temperature,
    float humidity
) {
#ifndef FROST_FORMATION
    return 0.0;
#endif

    if (material_mask == MATERIAL_WATER
        || material_mask == MATERIAL_LEAVES
        || material_mask == MATERIAL_LAVA) {
        return 0.0;
    }

    float upward = weather_upward(flat_normal);
    if (upward <= 0.0) {
        return 0.0;
    }

    float exposure = weather_exposure(light_levels);
    if (exposure <= 0.0) {
        return 0.0;
    }

    // Frost forms when cold AND humid, but not during active snowfall
    // (snow coverage handles that case)
    float cold = 1.0 - smoothstep(0.25, 0.45, temperature);
    float moist = smoothstep(0.40, 0.70, humidity);
    float no_snowfall = 1.0 - rainStrength * biome_may_snow;

    float frost_base = cold * moist * no_snowfall * exposure * upward;
    if (frost_base <= 0.0) {
        return 0.0;
    }

    // Crystalline patchy pattern
    float patch = weather_patch_noise(world_pos, 0.15, 133.7);
    float patch_mask = smoothstep(0.35, 0.65, patch);

    float detail = weather_patch_noise(world_pos, 0.60, 177.3);

    float coverage = frost_base * patch_mask * (0.6 + 0.4 * detail);

    return clamp01(coverage * FROST_FORMATION_STRENGTH * 0.7);
}

void apply_frost(
    float coverage,
    inout vec3 albedo,
    inout float roughness
) {
    if (coverage <= 0.0) {
        return;
    }

    // Frost: subtle white crystalline tint
    const vec3 frost_tint = vec3(0.85, 0.90, 0.95);
    albedo = mix(albedo, frost_tint, coverage * 0.5);
    roughness = mix(roughness, min(roughness + 0.3, 1.0), coverage);
}

// ---------------------------------------------------------------------------
// Mud formation
// ---------------------------------------------------------------------------
// Persistent wetness on porous surfaces (dirt, sand, grass, etc.) in warm
// biomes turns the surface to mud: darker, browner, and rougher. Dries out
// slowly when wetness decreases.

float get_mud_coverage(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    uint material_mask,
    float porosity,
    float temperature
) {
#ifndef MUD_FORMATION
    return 0.0;
#endif

    if (material_mask == MATERIAL_WATER
        || material_mask == MATERIAL_LEAVES
        || material_mask == MATERIAL_LAVA) {
        return 0.0;
    }

    // Mud only forms on porous materials
    if (porosity <= 0.01) {
        return 0.0;
    }

    float upward = weather_upward(flat_normal);
    if (upward <= 0.0) {
        return 0.0;
    }

    float exposure = weather_exposure(light_levels);
    if (exposure <= 0.0) {
        return 0.0;
    }

    // Mud forms when persistently wet AND warm enough (not frozen)
    float warm = smoothstep(0.40, 0.60, temperature);
    float wet = smoothstep(0.30, 0.70, wetness * biome_may_rain);

    float mud_base = wet * warm * exposure * upward * porosity;
    if (mud_base <= 0.0) {
        return 0.0;
    }

    // Patchy mud distribution
    float patch = weather_patch_noise(world_pos, 0.10, 211.9);
    float patch_mask = smoothstep(0.30, 0.60, patch + 0.3 * mud_base);

    float coverage = mud_base * patch_mask;

    return clamp01(coverage * MUD_FORMATION_STRENGTH);
}

void apply_mud(
    float coverage,
    inout vec3 albedo,
    inout float roughness
) {
    if (coverage <= 0.0) {
        return;
    }

    // Mud: dark brown, rough
    const vec3 mud_tint = vec3(0.12, 0.08, 0.05);
    albedo = mix(albedo, albedo * mud_tint * 4.0, coverage * 0.7);
    roughness = mix(roughness, min(roughness + 0.2, 1.0), coverage);
}

// ---------------------------------------------------------------------------
// Main entry point
// ---------------------------------------------------------------------------

bool apply_weather_surface_states(
    vec3 world_pos,
    vec3 flat_normal,
    vec2 light_levels,
    uint material_mask,
    inout Material material,
    inout vec3 normal
) {
#ifndef WEATHER_SURFACE_STATES
    return false;
#endif

#if !defined WORLD_OVERWORLD
    return false;
#endif

    // Early out: no weather states active in hot dry conditions
    Weather weather = get_weather(true);

    if (weather.temperature > 0.60 && wetness < 0.01 && rainStrength < 0.01) {
        return false;
    }

    bool modified = false;

    // Snow accumulation (cold + precipitation)
    float snow = get_snow_coverage(
        world_pos, flat_normal, light_levels, material_mask, weather.temperature
    );
    if (snow > 0.0) {
        apply_snow(
            snow,
            material.albedo,
            material.roughness,
            material.porosity,
            material.sss_amount,
            material.f0
        );
        modified = true;
    }

    // Ice formation on water (cold)
    float ice = get_ice_coverage(
        world_pos, flat_normal, light_levels, material_mask, weather.temperature
    );
    if (ice > 0.0) {
        apply_ice(
            ice,
            material.albedo,
            material.roughness,
            material.f0,
            material.ssr_multiplier,
            material.sss_amount
        );
        normal = normalize(mix(normal, flat_normal, ice));
        modified = true;
    }

    // Frost (cold + humid, no active snowfall)
    float frost = get_frost_coverage(
        world_pos, flat_normal, light_levels, material_mask,
        weather.temperature, weather.humidity
    );
    if (frost > 0.0) {
        apply_frost(frost, material.albedo, material.roughness);
        modified = true;
    }

    // Mud (warm + persistent wetness on porous surfaces)
    float mud = get_mud_coverage(
        world_pos, flat_normal, light_levels, material_mask,
        material.porosity, weather.temperature
    );
    if (mud > 0.0) {
        apply_mud(mud, material.albedo, material.roughness);
        modified = true;
    }

    return modified;
}

#endif // INCLUDE_SURFACE_WEATHER_STATES
