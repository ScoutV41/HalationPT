/*
--------------------------------------------------------------------------------

  Photon Shader by SixthSurge

  program/c22_fsr_easu.vsh:
  Vertex shader for AMD FSR 1.0 EASU spatial upscaling

--------------------------------------------------------------------------------
*/

#include "/include/global.glsl"

out vec2 uv;

void main() {
    uv = gl_MultiTexCoord0.xy;

    gl_Position = vec4(gl_Vertex.xy * 2.0 - 1.0, 0.0, 1.0);
}
