/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c19_color_grading:
  Apply bloom, color grading and tone mapping then convert to rec. 709

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

out vec2 uv;

#if GRADE_WHITE_BALANCE != 6500
flat out mat3 white_balance_matrix;
#endif

#include "/include/post_processing/aces/utility.glsl"
#include "/include/utility/color.glsl"

void main() {
    uv = gl_MultiTexCoord0.xy;

#if GRADE_WHITE_BALANCE != 6500
    vec3 src_xyz = blackbody(float(GRADE_WHITE_BALANCE)) * rec2020_to_xyz;
    vec3 dst_xyz = blackbody(6500.0) * rec2020_to_xyz;
    white_balance_matrix = get_chromatic_adaptation_matrix(src_xyz, dst_xyz);
#endif

#ifdef FSR1
    // Run on the low-res sub-rectangle; uv then spans the full-screen
    // UV of the scene point, matching the lattice convention.
    vec2 vertex_pos = gl_Vertex.xy * taau_render_scale;
#else
    vec2 vertex_pos = gl_Vertex.xy;
#endif
    gl_Position = vec4(vertex_pos * 2.0 - 1.0, 0.0, 1.0);
}
