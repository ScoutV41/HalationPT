/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c22_fsr_easu.fsh:
  AMD FidelityFX FSR 1.0 EASU (Edge-Adaptive Spatial Upsampling)

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

layout(location = 0) out vec3 scene_color;

#ifdef MOTION_BLUR
#ifdef FXAA
/* RENDERTARGETS: 13 */
#else
/* RENDERTARGETS: 0 */
#endif
#else
#ifdef FXAA
/* RENDERTARGETS: 0 */
#else
/* RENDERTARGETS: 13 */
#endif
#endif

in vec2 uv;

#ifdef MOTION_BLUR
#ifdef FXAA
uniform sampler2D colortex0;
#define SRC_SAMPLER colortex0
#else
uniform sampler2D colortex13;
#define SRC_SAMPLER colortex13
#endif
#else
#ifdef FXAA
uniform sampler2D colortex13;
#define SRC_SAMPLER colortex13
#else
uniform sampler2D colortex0;
#define SRC_SAMPLER colortex0
#endif
#endif

uniform vec2 view_res;

#include "/include/post_processing/fsr1.glsl"

void main() {
    scene_color = fsr1_easu(SRC_SAMPLER, uv, view_res, taau_render_scale);
}

#ifndef FSR1
#error "This program should be disabled if FSR1 is disabled"
#endif
