#if !defined INCLUDE_FOG_UNDERWATER_OPTICS
#define INCLUDE_FOG_UNDERWATER_OPTICS

// ------------------------------------------------------------------------------
//   Enhanced Underwater Optics (optional; only applied when isEyeInWater == 1)
//
// Physically inspired tweaks on top of the user-configured water fog:
//  - Steeper Beer-Lambert absorption spectrum: clear water absorbs red light
//    roughly an order of magnitude faster than blue (cf. Smith & Baker 1981),
//    so shallow water reads rich turquoise and depth falls into abyssal blue.
//  - A slightly blue-weighted scattering tint for the same reason.
//
// The gains are blended in with ENHANCED_UNDERWATER_INTENSITY so the existing
// WATER_ABSORPTION_*_UNDERWATER sliders keep scaling the result.
// ------------------------------------------------------------------------------

#ifdef ENHANCED_UNDERWATER_OPTICS

// Per-channel emphasis applied on top of the base absorption coefficients.
// Red is multiplied the hardest, green moderately, blue not at all.
vec3 enhanced_underwater_absorption(vec3 base_absorption) {
    const vec3 channel_gain = vec3(2.75, 1.35, 1.0); // R, G, B
    return base_absorption * mix(vec3(1.0), channel_gain, ENHANCED_UNDERWATER_INTENSITY);
}

// Spectral weighting of the scattering coefficient, shifted towards blue so
// volumetric fog shifts from turquoise near the surface to deep blue below.
vec3 enhanced_underwater_scattering_tint() {
    return mix(vec3(1.0), vec3(0.82, 1.02, 1.22), ENHANCED_UNDERWATER_INTENSITY);
}

#endif // ENHANCED_UNDERWATER_OPTICS

#endif // INCLUDE_FOG_UNDERWATER_OPTICS
