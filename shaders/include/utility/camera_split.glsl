#if !defined INCLUDE_UTILITY_CAMERA_SPLIT
#define INCLUDE_UTILITY_CAMERA_SPLIT

// Iris can rebase cameraPosition in large world-coordinate increments. These
// split uniforms retain the unshifted camera position when available.
uniform ivec3 cameraPositionInt;
uniform vec3 cameraPositionFract;

bool camera_has_split_position() {
    return cameraPositionInt != ivec3(0) || cameraPositionFract != vec3(0.0);
}

vec3 camera_world_position(vec3 camera_position) {
    return camera_has_split_position()
        ? vec3(cameraPositionInt) + cameraPositionFract
        : camera_position;
}

#endif // INCLUDE_UTILITY_CAMERA_SPLIT
