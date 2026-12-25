/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/post/fxaa.fsh
  FXAA v3.11 from
http://blog.simonrodriguez.fr/articles/2016/07/implementing_fxaa.html

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

out vec2 uv;

void main() {
    uv = gl_MultiTexCoord0.xy;

#ifdef FSR1
    // Run on the low-res sub-rectangle; uv then spans the full-screen
    // UV of the scene point, matching the lattice convention.
    vec2 vertex_pos = gl_Vertex.xy * taau_render_scale;
#else
    vec2 vertex_pos = gl_Vertex.xy;
#endif
    gl_Position = vec4(vertex_pos * 2.0 - 1.0, 0.0, 1.0);
}
