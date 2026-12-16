/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c22_fsr_easu.fsh:
  AMD FidelityFX FSR 1.0 EASU (Edge-Adaptive Spatial Upsampling)

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

layout(location = 0) out vec3 scene_color;

/* RENDERTARGETS: 0 */

in vec2 uv;

uniform sampler2D colortex0;

uniform vec2 view_res;

#include "/include/post_processing/fsr1.glsl"

void main() {
    scene_color = fsr1_easu(colortex0, uv, view_res, taau_render_scale);
}

#ifndef FSR1
#error "This program should be disabled if FSR1 is disabled"
#endif
