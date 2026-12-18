// Copy the completed sky map into dedicated previous-frame history storage.
// Iris runs this compute pass after the deferred sky-map pass and before deferred1.

const ivec3 workGroups = ivec3(24, 14, 1);
layout(local_size_x = 8, local_size_y = 8) in;

uniform sampler2D colortex4;
layout(rgba16f) writeonly uniform image2D sky_map_history_img;

void main() {
    ivec2 texel = ivec2(gl_GlobalInvocationID.xy);
    if (texel.x >= 192 || texel.y >= 108) {
        return;
    }

    imageStore(sky_map_history_img, texel, texelFetch(colortex4, texel, 0));
}
