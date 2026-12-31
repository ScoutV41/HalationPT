"""Static regressions for weather/fire surface-state integration.

These checks supplement scripts/validate_shaders.py; they do not replace an Iris
runtime smoke test. Default mode expects the fixed behavior. --expect-buggy is
used only against the original broken baseline and expects each check to fail.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import sys
from typing import Callable

ROOT = Path(__file__).resolve().parents[1]
SHADERS = ROOT / "shaders"


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8-sig")


def compact(text: str) -> str:
    return re.sub(r"\s+", " ", text)


def function_body(text: str, signature: str) -> str:
    start = text.find(signature)
    if start < 0:
        raise ValueError(f"missing function signature: {signature}")
    opening = text.find("{", start + len(signature))
    if opening < 0:
        raise ValueError(f"missing function body: {signature}")
    depth = 0
    for index in range(opening, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[opening : index + 1]
    raise ValueError(f"unterminated function body: {signature}")


def check_liquid() -> tuple[bool, str]:
    text = read("shaders/program/gbuffers_all_translucent.fsh")
    required = (
        "apply_weather_surface_states(",
        "apply_fire_lava_simulation(",
        "uniform float biome_snowy;",
        "uniform float biome_temperature;",
        "uniform float biome_humidity;",
        "uniform float world_age;",
        "mat3 normal_tbn = tbn;",
        "normal_tbn = tbn_fixed;",
        "normal_tangent = normalize(normal * normal_tbn);",
    )
    missing = [item for item in required if item not in text]
    if "surface_effects_enabled" in text:
        missing.append("broad runtime surface guard")
    weather = read("shaders/include/surface/weather_states.glsl")
    if "normal = normalize(mix(normal, flat_normal, ice));" not in weather:
        missing.append("ice normal blending")
    return not missing, "liquid calls/uniforms present" if not missing else f"missing: {missing}"


def check_porosity() -> tuple[bool, str]:
    masks = read("shaders/include/misc/material_masks.glsl")
    material = read("shaders/include/surface/material.glsl")
    properties = read("shaders/block.properties")
    match = re.search(r"#define\s+MATERIAL_POROUS_GROUND\s+(\d+)", masks)
    if not match:
        return False, "MATERIAL_POROUS_GROUND is not defined"
    block_id = int(match.group(1))
    missing = []
    if block_id != 127:
        missing.append(f"expected verified unused ID 127, got {block_id}")
    required_blocks = {
        "dirt", "grass_block", "coarse_dirt", "rooted_dirt", "podzol",
        "mycelium", "mud", "farmland", "moss_block", "pale_moss_block",
        "gravel", "clay", "soul_sand", "soul_soil",
    }
    expected_mapping = str(10000 + block_id)
    for block in sorted(required_blocks):
        assignments = re.findall(
            rf"(?m)^block\.(\d+)\s*=.*\b{re.escape(block)}\b", properties
        )
        if assignments != [expected_mapping]:
            missing.append(f"{block} assignments={assignments}, expected {[expected_mapping]}")
    if "material.porosity = get_hardcoded_porosity(material_mask);" not in material:
        missing.append("porosity assignment in material_from")
    if "if (material_mask == MATERIAL_POROUS_GROUND)" not in material:
        missing.append("default porous-ground material branch")
    if "#if defined HARDCODED_SPECULAR && (!defined SPECULAR_MAPPING || TEXTURE_FORMAT == TEXTURE_FORMAT_OLD)" not in material:
        missing.append("OLD-format porosity default guard")
    # BUG-06: the OLD decoder has no porosity channel, so the hardcoded
    # default must survive when SPECULAR_MAPPING selects TEXTURE_FORMAT_OLD.
    old_decoder = re.search(
        r"#elif TEXTURE_FORMAT == TEXTURE_FORMAT_OLD(.*?)#endif", material, re.S
    )
    if not old_decoder:
        missing.append("OLD specular decoder branch")
    elif "porosity" in old_decoder.group(1):
        missing.append("OLD decoder must not decode porosity")
    return not missing, "dedicated porous-ground mapping present" if not missing else f"missing: {missing}"


def check_lod() -> tuple[bool, str]:
    text = read("shaders/program/d4_deferred_shading.fsh")
    old_guards = (
        "#if defined WORLD_OVERWORLD && !defined LOD_MOD_ACTIVE",
        "#if !defined LOD_MOD_ACTIVE",
    )
    present = [guard for guard in old_guards if guard in text]
    fixed = "bool lod_fragment" in text and "if (!lod_fragment)" in text and not present
    return fixed, "runtime LOD guard present" if fixed else f"old guards={present}, runtime guard missing"


def check_shared_fire() -> tuple[bool, str]:
    fire = compact(read("shaders/include/surface/fire_lava.glsl"))
    rtgi = read("shaders/include/lighting/rt/rtgi_emitters.glsl")
    required_fire = (
        "get_fire_emission_multiplier",
        "get_fire_surface_cell",
        "return crust * (flicker * 0.5 + 0.5);",
    )
    missing = [item for item in required_fire if item not in fire]
    if "vec3 cell_pos = vec3(selected.cell) + 0.5;" in rtgi:
        missing.append("camera-local selected.cell seed")
    if "voxel_to_scene_space" not in rtgi:
        missing.append("voxel-to-world conversion")
    if "get_voxel_emission_animated" not in rtgi:
        missing.append("shared animated emission entry point")
    return not missing, "shared world-space multiplier present" if not missing else f"missing: {missing}"


def check_rtgi_paths() -> tuple[bool, str]:
    emission_files = (
        "shaders/include/lighting/rt/rtgi_emitters.glsl",
        "shaders/include/lighting/rt/path_trace.glsl",
        "shaders/include/lighting/rt/rtgi_restir.glsl",
    )
    fresh_contracts = {
        "shaders/program/rtgi/rtgi_trace.csh": (
            "RTGI_FRESH_REBUILD",
            "sample_emitters_this_pixel = has_emitters;",
        ),
        "shaders/program/rtgi/rtgi_restir_di_temporal.csh": (
            "RTGI_FRESH_REBUILD",
            "const int di_candidates = restir_initial_candidates;",
            "return initial;",
        ),
        "shaders/program/rtgi/rtgi_restir_gi_temporal.csh": (
            "RTGI_FRESH_REBUILD",
            "restir_gi_pack(initial)",
        ),
    }
    missing = [
        path for path in emission_files
        if "get_voxel_emission_animated" not in read(path)
    ]
    for path, required in fresh_contracts.items():
        text = read(path)
        missing.extend(f"{path}: {item}" for item in required if item not in text)
    state = read("shaders/include/lighting/rt/pt_state.glsl")
    state_required = (
        "#if defined FIRE_LAVA_SIMULATION && (defined RTGI_RESTIR_DI || defined RTGI_RESTIR_GI)",
        "#define RTGI_FRESH_REBUILD",
        "#ifdef RTGI_FRESH_REBUILD",
        "| 128u",
    )
    missing.extend(f"pt_state.glsl: {item}" for item in state_required if item not in state)
    return not missing, "all RTGI paths and fresh-rebuild guards covered" if not missing else f"missing: {missing}"


def check_rtgi_emission_guard() -> tuple[bool, str]:
    # BUG-02: the animated emission constructor returns zero for non-emitter
    # IDs, so the path-trace overwrite must be guarded to preserve the
    # hardcoded emission that get_voxel_material() assigns to IDs 19-26.
    text = compact(read("shaders/include/lighting/rt/path_trace.glsl"))
    guarded = (
        "if (voxel_emitter_id(sample_data.block_id)) { "
        "material.emission = get_voxel_emission_animated("
    )
    missing = []
    if guarded not in text:
        missing.append("voxel_emitter_id guard around animated emission overwrite")
    if text.count("material.emission = get_voxel_emission_animated(") != 1:
        missing.append("expected exactly one animated emission assignment")
    if "VoxelMaterial material = get_voxel_material(" not in text:
        missing.append("get_voxel_material call (non-emitter emission source)")
    return not missing, "animated emission guarded to voxel emitters" if not missing else f"missing: {missing}"


def check_source_reads() -> tuple[bool, str]:
    text = read("shaders/program/c1_blend_layers.fsh")
    body = function_body(text, "vec4 read_fire_source")
    required = (
        "source_front_depth",
        "source_back_depth",
        "depthtex0",
        "depthtex1",
        "lod_depth_tex",
    )
    missing = [item for item in required if item not in body]
    helper_signature = "vec3 get_fire_ray_origin_world"
    if helper_signature not in text:
        missing.append("scene-translation-aware ray origin helper")
    else:
        helper = compact(function_body(text, helper_signature))
        for item in ("camera_world_position(cameraPosition)", "gbufferModelViewInverse[3].xyz"):
            if item not in helper:
                missing.append(f"ray origin helper missing {item}")
    for signature in ("vec3 get_fire_embers", "vec4 get_fire_smoke", "vec2 get_heat_shimmer_uv"):
        caller = function_body(text, signature)
        if caller.count("get_fire_ray_origin_world()") != 2:
            missing.append(f"{signature}: expected two scene-aware ray-origin uses")
    return not missing, "matched depth/LOD reads and scene-aware ray origins present" if not missing else f"missing: {missing}"


def check_lod_source_gate() -> tuple[bool, str]:
    # BUG-03: the LOD front/back depth-equality guard ran before the source
    # was classified as native or LOD, so a native opaque source in front of
    # a translucent LOD layer (e.g. distant water) was rejected even though
    # both is_lod_terrain() results were false. The equality guard must run
    # only inside the source_is_lod branch, after classification.
    body = compact(function_body(read("shaders/program/c1_blend_layers.fsh"), "vec4 read_fire_source"))
    equality_guard = "if (source_front_depth_lod != source_back_depth_lod)"
    classification = "bool source_front_is_lod = is_lod_terrain("
    missing = []
    if body.count(equality_guard) != 1:
        missing.append("expected exactly one LOD depth-equality guard")
    for required in (
        classification,
        "if (source_front_is_lod != source_back_is_lod)",
        "if (source_front_depth != source_back_depth)",
        "source_is_lod = source_front_is_lod;",
    ):
        if required not in body:
            missing.append(f"missing: {required}")
    if not missing:
        guard_pos = body.find(equality_guard)
        if body.find(classification) > guard_pos:
            missing.append("LOD equality guard still runs before classification")
        # Brace-match the if (source_is_lod) { ... } block that follows the
        # classification assignment and require the guard to live inside it.
        branch_start = body.find("if (source_is_lod) {")
        if branch_start < 0 or branch_start > guard_pos:
            missing.append("LOD equality guard not inside the source_is_lod branch")
        else:
            depth = 0
            branch_end = -1
            for index in range(branch_start, len(body)):
                if body[index] == "{":
                    depth += 1
                elif body[index] == "}":
                    depth -= 1
                    if depth == 0:
                        branch_end = index
                        break
            if branch_end < 0 or guard_pos > branch_end:
                missing.append("LOD equality guard escapes the source_is_lod branch")
    return not missing, "LOD equality guard scoped to LOD sources" if not missing else f"missing: {missing}"


def check_water_normal_rays() -> tuple[bool, str]:
    # BUG-04: view filtering must use the same explicit scene ray as the
    # caller's direction/distance, not a world position minus a global camera.
    missing = []
    water = compact(read("shaders/include/surface/water_normal.glsl"))
    if "cameraPosition" in water or "world_pos" in water:
        missing.append("shared water normals still use global camera/world position")
    if water.count("vec3 to_surface,") != 3:
        missing.append("expected three explicit to_surface overload parameters")
    for required in (
        "float view_dist = length(to_surface);",
        "float flat_ndotv = abs(dot(flat_normal, to_surface * inv_dist));",
    ):
        if required not in water:
            missing.append(f"water_normal missing: {required}")

    # Raw brace matching is not valid across this entry point's exclusive
    # preprocessor branches, so use targeted full-file assertions instead.
    native = compact(read("shaders/program/gbuffers_all_translucent.fsh"))
    for required in (
        "vec3 to_surface = position_scene - gbufferModelViewInverse[3].xyz;",
        "length_normalize( to_surface, direction_world, view_dist );",
        "get_water_normal_and_roughness( to_surface,",
    ):
        if required not in native:
            missing.append(f"native water missing: {required}")

    distant = compact(read("shaders/include/misc/distant_water.glsl"))
    for required in (
        "vec3 position_scene, vec3 position_world, vec3 direction_world,",
        "vec3 to_surface = water_surface_scene - gbufferModelViewInverse[3].xyz;",
        "float water_view_distance = length(to_surface);",
        "vec3 water_surface_pos = water_surface_scene + camera_world_position(cameraPosition);",
        "get_water_normal_and_roughness( to_surface,",
    ):
        if required not in distant:
            missing.append(f"distant water missing: {required}")
    if "position_world - cameraPosition" in distant:
        missing.append("distant water still subtracts raw cameraPosition")

    blend = compact(read("shaders/program/c1_blend_layers.fsh"))
    for required in (
        "vec3 lod_position_scene = front_position_scene;",
        "lod_position_scene = view_to_scene_space(lod_position_view);",
        "lod_position_world = lod_position_scene + cameraPosition;",
        "vec3 lod_to_surface = lod_position_scene - gbufferModelViewInverse[3].xyz;",
        "length_normalize( lod_to_surface, lod_direction_world, lod_view_distance );",
        "lod_position_scene, lod_position_world, lod_direction_world,",
        "lod_position_scene - back_position_scene,",
    ):
        if required not in blend:
            missing.append(f"LOD water missing: {required}")
    for preserved in (
        "vec3 front_position_world = front_position_scene + cameraPosition;",
        "vec3 back_position_world = back_position_scene + cameraPosition;",
    ):
        if preserved not in blend:
            missing.append(f"global fog position changed: {preserved}")

    return not missing, "explicit scene rays cover native and distant water" if not missing else f"missing: {missing}"


def check_water_displacement_camera() -> tuple[bool, str]:
    # BUG-04: water vertex noise and its LOD fade must use canonical world
    # coordinates, while plant/leaf animation retains its existing convention.
    missing = []
    native_text = read("shaders/program/gbuffers_all_translucent.vsh")
    native = compact(native_text)
    displacement_text = read("shaders/include/vertex/displacement.glsl")
    displacement = compact(displacement_text)
    shadow_text = read("shaders/program/shadow.vsh")
    shadow = compact(function_body(shadow_text, "void main()"))
    solid = compact(read("shaders/program/gbuffers_all_solid.vsh"))

    for name, text in (
        ("native vertex", native_text),
        ("displacement", displacement_text),
        ("shadow vertex", shadow_text),
    ):
        if "/include/utility/camera_split.glsl" not in text:
            missing.append(f"{name} missing camera_split include")

    for required in (
        "vec3 world_pos = position_scene + camera_world_position(cameraPosition);",
    ):
        if required not in native:
            missing.append(f"native displacement missing: {required}")
    for required in (
        "vec2 camera_world_xz = camera_world_position(cameraPosition).xz;",
        "float fade = cubic_length(world_pos.xz - camera_world_xz) / far;",
        "vec3 to_player = eyePosition - world_pos;",
    ):
        if required not in displacement:
            missing.append(f"shared displacement missing: {required}")
    if "world_pos.xz - cameraPosition.xz" in displacement:
        missing.append("LOD fade still mixes canonical world and raw camera positions")

    guarded_water_branch = (
        "#ifdef WATER_DISPLACEMENT if (material_mask == MATERIAL_WATER) { "
        "animation_camera_position = camera_world_position(cameraPosition); } #endif"
    )
    for required in (
        "vec3 animation_camera_position = cameraPosition;",
        guarded_water_branch,
        "pos = pos + animation_camera_position;",
        "pos = pos - animation_camera_position;",
    ):
        if required not in shadow:
            missing.append(f"shadow displacement missing: {required}")
    add_pos = shadow.find("pos = pos + animation_camera_position;")
    animate_pos = shadow.find("pos = animate_vertex(")
    sub_pos = shadow.find("pos = pos - animation_camera_position;")
    if not (0 <= add_pos < animate_pos < sub_pos):
        missing.append("shadow camera conversion does not bracket animate_vertex")
    if "pos = pos + cameraPosition;" in shadow or "pos = pos - cameraPosition;" in shadow:
        missing.append("shadow retains an unmatched raw-camera conversion")

    if "vec3 world_pos = pos + cameraPosition;" not in solid:
        missing.append("solid plant animation camera convention changed")

    return not missing, "water-only canonical displacement preserves plant paths" if not missing else f"missing: {missing}"


def check_deferred4_sky_fallback() -> tuple[bool, str]:
    # C-1: deferred4's diffuse-lighting include reads sky_fallback_color.
    # Both stages must declare the varying, and the vertex stage must provide
    # the sky integral for Overworld/End plus the Nether ambient fallback.
    vertex_text = read("shaders/program/d4_deferred_shading.vsh")
    vertex = compact(vertex_text)
    fragment = compact(read("shaders/program/d4_deferred_shading.fsh"))
    main = compact(function_body(vertex_text, "void main()"))
    missing = []
    for label, text, declaration in (
        ("vertex", vertex, "flat out vec3 sky_fallback_color;"),
        ("fragment", fragment, "flat in vec3 sky_fallback_color;"),
    ):
        count = text.count(declaration)
        if count != 1:
            missing.append(f"{label} declaration count={count}")
    expected_write = (
        "#if defined WORLD_OVERWORLD || defined WORLD_END "
        "sky_fallback_color = integrate_sky_map_hemisphere(); "
        "#else sky_fallback_color = ambient_color; #endif"
    )
    if expected_write not in main:
        missing.append("dimension-specific sky/ambient vertex write")
    write_count = main.count("sky_fallback_color =")
    if write_count != 2:
        missing.append(f"vertex write count={write_count}")
    return (
        not missing,
        "sky fallback varying and dimension fallbacks present"
        if not missing
        else f"missing: {missing}",
    )


@dataclass(frozen=True)
class Check:
    group: str
    name: str
    function: Callable[[], tuple[bool, str]]


CHECKS = (
    Check("liquid", "translucent liquid integration", check_liquid),
    Check("porosity", "default porous-ground data", check_porosity),
    Check("lod", "runtime native/LOD gating", check_lod),
    Check("deferred4", "sky fallback varying interface", check_deferred4_sky_fallback),
    Check("shared-fire", "shared world-space fire multiplier", check_shared_fire),
    Check("rtgi", "RTGI emission and animated reuse", check_rtgi_paths),
    Check("rtgi", "animated emission preserves non-emitters", check_rtgi_emission_guard),
    Check("source-reads", "matched fire-source depth reads", check_source_reads),
    Check("source-reads", "LOD equality guard scoped to LOD sources", check_lod_source_gate),
    Check("water-camera", "native and distant water scene rays", check_water_normal_rays),
    Check("water-camera", "water-only canonical vertex displacement", check_water_displacement_camera),
)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--group",
        choices=("all",) + tuple(check.group for check in CHECKS),
        default="all",
    )
    parser.add_argument(
        "--expect-buggy",
        action="store_true",
        help="expect each selected fixed-behavior check to fail (baseline only)",
    )
    args = parser.parse_args()

    failures = 0
    selected = [check for check in CHECKS if args.group in ("all", check.group)]
    for check in selected:
        try:
            fixed, detail = check.function()
        except Exception as exc:  # A broken check must never count as a reproduced bug.
            print(f"ERROR [{check.group}] {check.name}: {exc}")
            failures += 1
            continue
        passed = not fixed if args.expect_buggy else fixed
        expectation = "bug reproduced" if args.expect_buggy else "fixed"
        print(f"{'PASS' if passed else 'FAIL'} [{check.group}] {check.name} ({expectation}): {detail}")
        failures += 0 if passed else 1

    print(f"{len(selected) - failures}/{len(selected)} checks met expectations")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
