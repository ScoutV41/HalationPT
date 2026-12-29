# Bugs

## Audit scope

- **Repository:** HalationPT / photonPT
- **Audited baseline:** `2a5418f` (`main` at the time of the audit)
- **Scope:** Recent shader fixes and their dependent camera, emitter, material, and cache paths; the merge documentation changes; and the untracked `RELEASE_NOTES_V1.2.md`.
- **Source changes:** BUG-01 through BUG-06 are resolved (see Resolution sections below). No tracked bugs remain open. This document serves as a debugging log and remediation guide.
- **Line numbers:** All locations refer to baseline `2a5418f`. Re-check line numbers after subsequent edits.
- **Runtime status:** Static code tracing and repository validation were performed. No live Iris/GPU runtime was available, so visual reproduction and final confirmation still require an in-game smoke test.

### Priority order

Entries are ordered by priority, then by audit order within the same severity.

| Rank | ID | Severity | Finding | Primary location |
|---:|---|---|---|---|
| 1 | BUG-01 | **High** | ~~Translucent hot sources are rejected before material classification~~ **COMPLETED** | `shaders/program/c1_blend_layers.fsh:280-317` |
| 2 | BUG-02 | **Medium** | ~~Animated RTGI emission erases non-emitter emission~~ **COMPLETED** | `shaders/include/lighting/rt/path_trace.glsl:185-191` |
| 3 | BUG-03 | **Medium** | ~~Unrelated LOD background layers reject valid native sources~~ **COMPLETED** | `shaders/program/c1_blend_layers.fsh:291-304` |
| 4 | BUG-04 | **Medium** | ~~Split-camera conversion is inconsistent across the water path~~ **COMPLETED** | `shaders/program/gbuffers_all_translucent.fsh:351` |
| 5 | BUG-05 | **Medium** | ~~World-cache radiance reuse is not invalidated by emitter animation~~ **RESOLVED** | `shaders/include/lighting/rt/rtgi_world_cache.glsl:80-115` |
| 6 | BUG-06 | **Low** | ~~Old-format specular maps disable porous-ground behavior~~ **COMPLETED** | `shaders/include/surface/material.glsl:168-174` |

---

## 1. BUG-01 — Translucent hot sources are rejected before material classification

**Priority:** P1  
**Severity:** High  
**Status:** Completed  
**Affected commit:** `a208bb9` — `Fix fire source depth layer reads`  
**Fix commit:** Pending (uncommitted at time of writing)

### Location

Primary:

- `shaders/program/c1_blend_layers.fsh:280-286` — rejects differing native front/back depths.
- `shaders/program/c1_blend_layers.fsh:313-320` — subsequently reads `colortex1` and classifies the material.

Related:

- `shaders/program/gbuffers_all_translucent.fsh:15-24` — translucent pass render targets are `3,13,2` or `13`, not the opaque `colortex1` G-buffer.
- `shaders/program/gbuffers_all_translucent.fsh:575-600` — native water/lava surface effects, including `apply_fire_lava_simulation()`, are executed in the translucent path.
- `shaders/include/surface/fire_lava.glsl:59-75` — raw material IDs are classified as lava, soul fire, or regular fire.
- `RELEASE_NOTES_V1.2.md:20-21` — advertises floating embers and smoke above visible fire, torches, campfires, and lava.

### Summary

`read_fire_source()` treats differing `depthtex0` and `depthtex1` values as a reason to return `vec4(0.0)`. That condition describes a translucent layer, which is precisely the layer used by hot liquid/fire rendering paths that the effects are intended to support. The function returns before it ever calls `get_fire_source_kind()`.

The comment says that `colortex1` has no translucent material payload. That explains why pairing `colortex1` with the other layer's depth is unsafe, but the current guard also removes the translucent source instead of reading a matching payload.

### Root cause

Depth-layer equality is being used as a proxy for material-payload availability. The code has no translucent hot-source mask/payload path, so it rejects the entire translucent case rather than reconstructing the source from the correct layer.

### Failure scenario

1. Enable `FIRE_LAVA_SIMULATION` and at least one of `FIRE_EMBERS`, `FIRE_SMOKE`, or `HEAT_SHIMMER`.
2. Render a translucent hot source, such as lava handled by `gbuffers_all_translucent`, over opaque terrain.
3. At the source texel, the normal translucent-layer condition is:

   ```text
   source_front_depth != source_back_depth
   ```

4. `read_fire_source()` returns zero at lines 284-285.
5. `get_fire_embers()`, `get_fire_smoke()`, and `get_heat_shimmer_uv()` all treat that zero alpha as “no source,” so the requested effect disappears.

**Actual:** No source is reported for the translucent hot source.  
**Expected:** The source is classified from the matching translucent payload and reconstructed using the front-layer depth, while ambiguous cross-layer reads remain rejected.

### Isolate / reproduce

1. Capture or inspect `depthtex0`, `depthtex1`, and the source texel in `read_fire_source()` with RenderDoc or an existing shader debug view.
2. Confirm that the source is rendered by `gbuffers_all_translucent` and that its front/back depths differ.
3. Confirm that execution returns at `c1_blend_layers.fsh:284-285`, before the `colortex1` fetch at line 313.
4. Compare with an opaque cutout source, such as a torch or campfire, where the native depths match and the existing `colortex1` path can classify the material.
5. Check the translucent pass render targets at `gbuffers_all_translucent.fsh:15-24`; do not assume that `colortex13` contains the same packed material field as `colortex1`.

A useful local debug invariant is:

```text
front_depth != back_depth  => current read_fire_source returns 0
front_depth == back_depth => material classification is attempted
```

### Suggested fix

Implement a real translucent-source path rather than only deleting the guard. Encode or otherwise expose the raw hot-source material ID/kind in a matching translucent G-buffer payload, then reconstruct the source with the front depth and that payload.

Design sketch — **the helper does not currently exist and must be implemented**:

```glsl
if (source_front_depth != source_back_depth) {
    return read_translucent_hot_source(source_texel, source_front_depth);
}
```

The helper must:

- Read the translucent layer's own material/hot-source payload.
- Use the translucent front depth for reconstruction.
- Preserve the existing opaque `colortex1` path for opaque sources.
- Reject a payload/depth combination only when the two cannot be matched safely.
- Respect the active TAAU/FSR viewport and the existing native/LOD projection rules.

**Do not** simply remove lines 284-286 while continuing to read `colortex1`; that would pair one layer's material data with another layer's depth and can create false sources or incorrect positions.

If the intended scope is deliberately opaque sources only, the alternative is to remove translucent source claims and classifications explicitly. That would be a feature-scope change, not a fix for the advertised lava/fire behavior.

### Validation / regression checks

- Opaque torch, campfire, and furnace sources still produce effects.
- Translucent lava/fire over opaque terrain, sky, and other translucent layers is classified correctly.
- Water/glass in front of a hot source does not create a false visible source.
- TAAU and FSR1 active-viewport clamping remains intact.
- LOD enabled/disabled cases use the correct projection and depth layer.
- No new cross-layer G-buffer/depth pairing is introduced.

### Fix risk

High. This requires a payload/data-flow decision, not a one-line condition change. Preserve existing `colortex0`–`colortex15` assignments and custom image layouts unless a separate authorization explicitly permits changing them.

### Resolution

**Fixed.** Two files modified:

1. **`shaders/program/gbuffers_all_translucent.fsh`** — Added an `else if (!is_glass)` branch at the end of `main()` (inside `#if defined PROGRAM_GBUFFERS_WATER`) that encodes the hot-source kind from `get_fire_source_kind(material_mask)` into `glass_filter_data.a` (colortex2.a) for non-water, non-glass hot sources. Encoding: `0.125` = lava (kind 1), `0.25` = soul fire (kind 2), `0.375` = regular fire (kind 3). Values ≤ 0.5 avoid the glass detection path (`a > 0.5`) in `c1_blend_layers`, and `rgb` stays at `vec3(1.0)` so translucent blending is unaffected.

2. **`shaders/program/c1_blend_layers.fsh`** — Restructured `read_fire_source()` into two paths:
   - **Translucent** (`front_depth != back_depth`): reads `colortex2.a`, decodes kind via `floor(a * 8.0 + 0.5)`, validates range [1,3], uses `source_front_depth` for reconstruction. Water (`a=0.0`) and glass (`a=1.0`) in front of sources are rejected since their payload cannot be safely paired with the hot source's depth.
   - **Opaque** (`front_depth == back_depth`): existing `colortex1` G-buffer path preserved unchanged, including LOD handling, sky/hand checks.

**Safety:** No changes to `colortex0`–`colortex15` assignments, SSBO bindings, or image layouts. No new uniforms required. Regression tests: 6/6 passed. In-game Iris smoke test still recommended.

---

## 2. BUG-02 — Animated RTGI emission erases non-emitter emission

**Priority:** P2  
**Severity:** Medium  
**Status:** Completed  
**Affected commit:** `d29cf9c` — `Fix RTGI animated emitter reuse`

### Location

Primary:

- `shaders/include/lighting/rt/path_trace.glsl:181-192` — gets a complete `VoxelMaterial`, then unconditionally replaces `material.emission`.

Related:

- `shaders/include/lighting/voxel/voxel_palette.glsl:27-43` — `get_voxel_emission_impl()` returns zero when `!voxel_emitter_id(block_id)`.
- `shaders/include/lighting/voxel/voxel_palette.glsl:56-62` — `get_voxel_emission_animated()` delegates to that implementation.
- `shaders/include/lighting/voxel/voxel_palette.glsl:95-98` — ordinary emitter emission is initialized in `get_voxel_material()`.
- `shaders/include/lighting/voxel/voxel_palette.glsl:210-234` — warped and crimson stems receive hardcoded emission despite not being voxel emitters.

### Summary

The new assignment at `path_trace.glsl:185` replaces all existing emission, including emission deliberately assigned by `get_voxel_material()` for non-emitter materials. `get_voxel_emission_animated()` is not a preserving modifier; it is a voxel-emitter-specific constructor.

### Root cause

The old code used:

```glsl
vec3 emission = material.emission;
```

The new code inserts an unconditional assignment before that read. For non-emitter IDs, the call chain is:

```text
get_voxel_emission_animated()
  -> get_fire_emission_multiplier()
  -> get_voxel_emission_impl()
  -> !voxel_emitter_id(block_id) => vec3(0.0)
```

Thus the assignment destroys information that was already present in `material`.

### Failure scenario

With `HARDCODED_EMISSION` enabled, trace an RTGI ray into a warped stem/hypha (IDs 19–22) or crimson stem/hypha (IDs 23–26):

1. `get_voxel_material()` assigns nonzero emission at `voxel_palette.glsl:218-220` or `231-233`.
2. These IDs are outside the voxel-emitter ranges.
3. `get_voxel_emission_animated()` calls `get_voxel_emission_impl()`, which returns zero at lines 30-31.
4. `path_trace.glsl:185-191` overwrites the nonzero value with zero.
5. Direct/indirect RTGI emission from that surface is lost.

**Actual:** Hardcoded non-emitter emission disappears in the path-traced lighting path.  
**Expected:** Only the intended emitter emission is replaced/animated; unrelated material emission is preserved.

### Isolate / reproduce

1. Enable RTGI and `HARDCODED_EMISSION`.
2. Place warped and crimson stems where their emitted light is visible through RTGI.
3. Compare the emission immediately after `get_voxel_material()` with the value immediately after `path_trace.glsl:185-191` using a local debug build or capture.
4. Evaluate `voxel_emitter_id()` for IDs 19–26 and compare it with the explicit emission assignments in `voxel_palette.glsl`.
5. Repeat with a normal voxel emitter and a fire/lava emitter to ensure the guard recommended below does not disable their animation.

### Suggested fix

Only replace emission for actual voxel emitters. All currently animated fire/lava IDs are voxel emitters, so this preserves the intended animation while retaining unrelated material emission:

```glsl
VoxelMaterial material = get_voxel_material(
    sample_data.block_id, sample_data.color, sample_data.emitter_box
);

if (voxel_emitter_id(sample_data.block_id)) {
    material.emission = get_voxel_emission_animated(
        sample_data.block_id,
        sample_data.emitter_box,
        voxel_to_world_cell(hit.cell),
        voxel_to_scene_space(endpoint) + camera_world_position(cameraPosition),
        frameTimeCounter
    );
}

vec3 emission = material.emission;
```

An equally valid, narrower policy is to call the animated constructor only when `is_animated_fire_emitter(sample_data.block_id)` is true, leaving every other material untouched.

### Validation / regression checks

- Warped/crimson stem emission is identical before and after the fix when animation is disabled.
- Static voxel emitters retain their previous radiance.
- Fire, soul fire, lava, torches, and lava cauldrons still animate.
- Raw ID 47 and crying obsidian ID 124 retain their special existing behavior.
- Non-emitter custom/modded emission is not accidentally cleared.
- Emitter-face occlusion and MIS weighting still operate on the preserved `emission` variable.

### Fix risk

Low to medium. The guard is small, but test both emitter and non-emitter paths; an overly broad fire-only guard could exclude future animated emitter types.

### Resolution

**Fixed.** Two files modified:

1. **`shaders/include/lighting/rt/path_trace.glsl`** — Wrapped the unconditional `material.emission = get_voxel_emission_animated(...)` assignment in `if (voxel_emitter_id(sample_data.block_id)) { ... }` (guard now at lines 185-193). Non-emitter IDs (including warped/crimson stems and hyphae, IDs 19-26) keep the emission assigned by `get_voxel_material()`; actual voxel emitters still receive animated emission unchanged. Raw ID 47 still passes the guard but returns zero via the existing `get_voxel_emission_impl()` special case, and crying obsidian ID 124 (emitter range 114-125) keeps its animated path — both behaviors unchanged.

2. **`tests/test_surface_state_regressions.py`** — Added `check_rtgi_emission_guard()` (group `rtgi`): asserts the `voxel_emitter_id` guard wraps the single animated-emission assignment in `path_trace.glsl` and that the `get_voxel_material()` call is preserved. Verified to fail against the pre-fix baseline (negative control via `git show HEAD`) and pass with the fix.

**Safety:** No changes to `colortex0`–`colortex15` assignments, SSBO bindings, or image layouts. No new uniforms or includes required — `voxel_emitter_id` reaches `path_trace.glsl` through the existing chain `voxel_dda.glsl` → `voxel_storage.glsl` → `voxel_palette.glsl` → `emitter_shape.glsl` → `emitter_ids.glsl`. The other three `get_voxel_emission_animated()` callers (`rtgi_emitters.glsl:556`, `rtgi_restir.glsl:176,313`) were audited and are unaffected: they sample pre-filtered emitter lists and never overwrite `get_voxel_material()` output. Regression tests: 7/7 passed. In-game Iris smoke test still recommended (warped/crimson stem RTGI emission with `HARDCODED_EMISSION` + RTGI enabled; fire/lava/torch animation unchanged).

---

## 3. BUG-03 — Unrelated LOD background layers reject valid native sources

**Priority:** P3  
**Severity:** Medium  
**Status:** Completed  
**Affected commit:** `a208bb9` — `Fix fire source depth layer reads`

### Location

- `shaders/program/c1_blend_layers.fsh:291-295` — unconditionally rejects differing LOD front/back depths.
- `shaders/program/c1_blend_layers.fsh:296-304` — only afterward determines whether the source is LOD and selects the depth.
- `shaders/include/misc/lod_mod_support.glsl:134-136` — defines `is_lod_terrain(depth, depth_lod)` as `depth >= 1.0 && depth_lod < 1.0`.

### Summary

The LOD depth equality check runs before `source_is_lod` is known. A native opaque source can therefore be rejected because a separate LOD layer behind it is translucent, even though both native classification results are false and the native source itself is unambiguous.

### Root cause

The code validates all four depth values as one group instead of validating the depth layer selected for the source. Background LOD translucency is irrelevant when the source is native geometry with matching native front/back depths.

### Failure scenario

Use these independent example values at a source texel:

```text
source_front_depth     = 0.5
source_back_depth      = 0.5
source_front_depth_lod = 0.4
source_back_depth_lod  = 0.6
```

Current execution:

1. Native depths match, so lines 284-286 pass.
2. LOD depths differ, so lines 293-295 return zero.
3. The later classification is never reached, although:

   ```text
   is_lod_terrain(0.5, 0.4) = false
   is_lod_terrain(0.5, 0.6) = false
   ```

**Actual:** A valid native source is discarded because of an unrelated LOD background layer.  
**Expected:** The native source is accepted using native depth; LOD depth equality is required only when the selected source is LOD.

### Isolate / reproduce

1. Enable Distant Horizons or Voxy (`LOD_MOD_ACTIVE`).
2. Place a native opaque hot source in front of a translucent LOD layer, such as distant water.
3. Capture the four depth values at the source texel.
4. Confirm that native depths match and both `is_lod_terrain()` results are false, but execution returns at line 294.
5. Compare with the same source with LOD disabled; the native path can classify it.

The following truth table isolates the bad branch:

| Native front/back | LOD front/back | Native source classification | Current result |
|---|---|---|---|
| Equal, `< 1.0` | Different | Both false | Rejected at line 294 |
| Equal, `< 1.0` | Equal | Both false | Accepted for material lookup |
| Different | Any | Translucent native layer | Rejected at line 284 |

### Suggested fix

Determine the source classification first, then validate only the selected layer. Keep the existing native-layer ambiguity check and the LOD classification mismatch check.

```glsl
bool source_front_is_lod = is_lod_terrain(
    source_front_depth, source_front_depth_lod
);
bool source_back_is_lod = is_lod_terrain(
    source_back_depth, source_back_depth_lod
);

if (source_front_is_lod != source_back_is_lod) {
    return vec4(0.0);
}

source_is_lod = source_front_is_lod;
if (source_is_lod) {
    if (source_front_depth_lod != source_back_depth_lod) {
        return vec4(0.0);
    }
    source_depth = source_front_depth_lod;
}
```

Remove the unconditional LOD equality return at current lines 293-295. Do not weaken the native front/back check, which prevents cross-layer material/depth pairing.

### Validation / regression checks

- Native opaque source with translucent LOD behind it is accepted.
- Native translucent source remains rejected unless BUG-01's separate translucent payload path handles it.
- LOD source with mismatched LOD layers is rejected.
- LOD source with matching layers uses `source_front_depth_lod` and the LOD projection.
- Sky, hand, native/LOD classification mismatch, TAAU, and FSR1 cases retain their existing guards.

### Fix risk

Low. The change is localized, but test both Distant Horizons and Voxy because their depth-texture macros differ.

### Resolution

**Fixed.** Two files modified:

1. **`shaders/program/c1_blend_layers.fsh`** — In `read_fire_source()`'s opaque branch (`#ifdef LOD_MOD_ACTIVE` block), removed the unconditional LOD front/back depth-equality return that ran before classification (at lines 308-310 after the BUG-01 fix) and moved it inside the `if (source_is_lod)` branch, after the `is_lod_terrain()` classification and the native/LOD mismatch check. LOD depth equality is now enforced only when the LOD layer is the selected source; a native opaque source in front of a translucent LOD layer (e.g. distant water) is accepted using native depth. The native front/back check, the classification mismatch guard, and the BUG-01 translucent `colortex2.a` payload path are unchanged.

2. **`tests/test_surface_state_regressions.py`** — Added `check_lod_source_gate()` (group `source-reads`): asserts exactly one LOD depth-equality guard exists in `read_fire_source()`, that `is_lod_terrain()` classification precedes it, and that it sits inside the brace-matched `if (source_is_lod)` block. Verified to fail against the pre-fix baseline (negative control via `git show HEAD`: "LOD equality guard still runs before classification" / "not inside the source_is_lod branch") and pass with the fix. Regression tests: 8/8 passed.

**Safety:** No changes to `colortex0`–`colortex15` assignments, SSBO bindings, or image layouts. No new uniforms or includes required. Behavior change is intentional: native sources in front of translucent LOD layers now produce fire effects. The edge case "native sky + differing translucent LOD depths" still rejects, now via the LOD-source layer-mismatch path (same outcome). In-game Iris smoke test still recommended (Distant Horizons and Voxy; native torch/campfire in front of distant water).

---

## 4. BUG-04 — Split-camera conversion is inconsistent across the water path

**Priority:** P4  
**Severity:** Medium  
**Status:** Completed

**Affected commits:** `ed04b2f` changed the fragment caller; `092f9a4` introduced the shared split-camera helper

### Location

Primary:

- `shaders/program/gbuffers_all_translucent.fsh:351` — fragment `world_pos` uses `camera_world_position(cameraPosition)`.
- `shaders/program/gbuffers_all_translucent.fsh:458-467` — that `world_pos` is passed into water-normal generation.

Related:

- `shaders/program/gbuffers_all_translucent.vsh:147-160` — water vertex displacement still computes `world_pos` with raw `cameraPosition`.
- `shaders/include/surface/water_normal.glsl:126-130` — `to_surface` subtracts raw `cameraPosition`, affecting `flat_ndotv` and footprint.
- `shaders/include/surface/water_normal.glsl:242` — the convenience overload also computes view distance with raw `cameraPosition`.
- `shaders/include/utility/camera_split.glsl:4-16` — documents Iris camera rebasing and defines the canonical position helper.

### Summary

The fragment path migrated to canonical world coordinates, but dependent vertex and water-normal calculations did not migrate with it. When split and raw camera positions differ, the same logical surface is evaluated using two different coordinate conventions.

### Root cause

`camera_world_position(cameraPosition)` can return `cameraPositionInt + cameraPositionFract`, while raw `cameraPosition` may be rebased by Iris. The fragment caller adds the canonical position, but the callee subtracts the raw position:

```text
new to_surface - old to_surface
  = camera_world_position(cameraPosition) - cameraPosition
```

That delta changes view-dependent water calculations. The vertex shader also evaluates displacement using the old convention while the fragment shader evaluates waves using the new one.

### Failure scenario

1. Travel across an Iris camera-rebase boundary (the camera code describes increments of approximately 30,000 blocks), or use a capture where split and raw camera uniforms differ.
2. Enable `WATER_DISPLACEMENT` and `WATER_WAVES`.
3. The fragment's `world_pos` changes to the canonical convention at line 351.
4. `water_normal.glsl:126` still subtracts raw `cameraPosition`, so `flat_ndotv`, footprint, and wave filtering receive a different vector.
5. `gbuffers_all_translucent.vsh:151` evaluates displacement with yet another world-position value, so geometry and fragment wave coordinates can disagree or jump at the rebase boundary.

**Actual:** View-dependent water filtering and/or displacement changes discontinuously when the camera is rebased.  
**Expected:** Vertex displacement, fragment world position, and water-normal calculations use one consistent camera convention.

### Isolate / reproduce

1. Capture `cameraPosition`, `cameraPositionInt`, and `cameraPositionFract` before and after a rebase boundary.
2. Evaluate `camera_world_position(cameraPosition) - cameraPosition`; a nonzero delta isolates the affected configuration.
3. Compare the vertex `world_pos` at `gbuffers_all_translucent.vsh:151` with the fragment `world_pos` at line 351 for the same surface.
4. Inspect `to_surface` at `water_normal.glsl:126` and the resulting `flat_ndotv`/footprint.
5. Repeat at ordinary coordinates, where the fallback helper returns raw `cameraPosition` and the discrepancy should disappear.

### Suggested fix

Use one convention throughout the water path and make the camera-space dependency explicit. Ensure `camera_split.glsl` is included before every new use.

For a canonical-world-position implementation:

```glsl
vec3 camera_world = camera_world_position(cameraPosition);
vec3 world_pos = position_scene + camera_world;
```

Use the same canonical position in the vertex shader and in water-normal code:

```glsl
vec3 to_surface = world_pos - camera_world_position(cameraPosition);
```

**Preferred robust alternative:** pass an explicit camera-relative vector into `get_water_normal_and_roughness()` instead of recomputing it from a global uniform. For example, derive it from the same scene-space ray origin used for `direction_world`/`view_dist`, and update all overloads and callers together.

Do not change only the shared helper without auditing every caller. `shaders/include/misc/distant_water.glsl` also calls water-normal generation and may still use the older convention. Audit related world-space users such as rain-puddle and vertex-animation code for the same mixed-pattern issue.

### Validation / regression checks

- Ordinary, non-rebased coordinates retain the previous water appearance.
- Positive and negative rebase boundaries do not produce a wave/displacement jump.
- Native water, distant water, underwater rendering, and flowing water use consistent vectors.
- Distant Horizons and Voxy paths are checked separately.
- TAA/TAAU reprojection remains stable.
- All shared water-normal overloads and callers are migrated together.

### Fix risk

Medium. This is a coordinate-convention change across shared code. A local replacement can fix native water while breaking distant water or another caller.

### Resolution

**Fixed.** The water path now makes camera-space dependencies explicit instead of reconstructing view rays from incompatible world positions and global camera uniforms.

1. **`shaders/include/surface/water_normal.glsl`** — All three water-normal overloads now accept an explicit scene-relative `to_surface` vector. The convenience overload derives `view_dist` with `length(to_surface)`, and the shared calculation no longer reads `world_pos` or `cameraPosition`.
2. **`shaders/program/gbuffers_all_translucent.fsh`** — Native water computes `position_scene - gbufferModelViewInverse[3].xyz` once and uses that same ray for `direction_world`, `view_dist`, and water-normal filtering. Canonical `world_pos` remains in use for stable noise coordinates and existing material/weather/fire consumers.
3. **`shaders/include/misc/distant_water.glsl` and `shaders/program/c1_blend_layers.fsh`** — Distant water receives separate scene and existing world positions. The LOD caller derives a local scene ray, direction, and view distance, including when LOD water is behind a native translucent layer. The 1/8-block water-surface adjustment is applied to both the normal ray and its distance, while a separate canonical world position drives wave noise. Existing world positions used by reflections and the global front/back positions used by fog and blending were preserved.
4. **`shaders/program/gbuffers_all_translucent.vsh`, `shaders/include/vertex/displacement.glsl`, and `shaders/program/shadow.vsh`** — Native and shadow water displacement now use canonical world coordinates, and the LOD displacement fade uses the same canonical camera space. Shadow conversion is guarded by `WATER_DISPLACEMENT` and `MATERIAL_WATER`, with matched addition/subtraction around `animate_vertex()`. Plant/leaf animation and the solid vertex path retain their previous raw-camera convention.
5. **`tests/test_surface_state_regressions.py`** — Added two `water-camera` checks covering native/distant scene-ray flow, all shared overloads, LOD branch data flow, matched shadow conversion, and plant-path preservation. Both checks fail against the pre-fix baseline and pass with the fix.

**Safety:** No changes to `colortex0`–`colortex15` assignments, SSBO bindings, custom image layouts, exposed shader options, or language entries. Only the existing camera-split helper and uniforms are included in the affected stages.

**Validation:** `scripts/validate_shaders.py` validated 655 shader files and the static world-branch check passed. `tests/test_surface_state_regressions.py` passed 10/10 checks; both new negative controls failed on the pre-fix baseline as expected. Targeted `glslangValidator` checks passed 10/10 modified entry-point/feature variants (native water with parallax/LOD, DH/Voxy compositing, shadow water/LOD/fallback, and solid plants) after the temporary harness supplied Iris runtime declarations and normalized existing preprocessor line continuations; repository sources were not altered for those workarounds. `git diff --check` was clean. No live Iris/GPU runtime was available, so in-game smoke testing remains required for positive/negative rebase boundaries, native and distant water, Distant Horizons/Voxy, TAA/TAAU, and shadow/plant preservation.

Related raw-camera consumers in rain puddles and specular reflections were audited but intentionally left for separate, focused fixes.

---

## 5. BUG-05 — World-cache radiance reuse is not invalidated by emitter animation

**Priority:** P5  
**Severity:** Medium  
**Status:** Resolved

**Affected commits:** Animated emission was unified in `092f9a4`; `d29cf9c` added fresh ReSTIR rebuilding but did not cover this cache path

### Location

Primary:

- `shaders/include/lighting/rt/rtgi_world_cache.glsl:80-115` — cache lookup accepts matching radiance without an animation generation check.
- `shaders/include/lighting/rt/path_trace.glsl:311-318` — multi-bounce path tracing adds cached radiance.
- `shaders/program/rtgi/rtgi_temporal.csh:380-387` — disocclusion handling uses the bilinear world-cache prior.

Related:

- `shaders/include/lighting/rt/rtgi_world_cache.glsl:180-214` — deposits radiance with only a `force_reset` flag.
- `shaders/program/rtgi/rtgi_restir_spatial.csh:908-916` — passes `rtgi_guide_emitter_changed` as the deposit reset flag.
- `shaders/program/rtgi/rtgi_restir_di_temporal.csh:354-358` and `rtgi_restir_gi_temporal.csh:228-233` — set the guide flag for emitter removal.
- `shaders/settings.glsl:62-65,269` — the default profile enables RTGI emitter sampling/ReSTIR/world cache and fire/lava simulation.

### Summary

The ReSTIR fresh-rebuild work prevents certain packed reservoirs from retaining animated candidate history, but the world radiance cache is a separate reuse mechanism. Its key is based on world cell and face, and its lookup has no `frameTimeCounter`, fire-animation, or generation validation. Animated emitter radiance can therefore be reused after the emitter multiplier changes.

### Root cause

The cache stores outgoing radiance, not just static geometry. Animation changes that radiance every frame, but the invalidation signal used by the cache is `rtgi_guide_emitter_changed`, which is driven by emitter removal rather than ordinary flicker/crust animation.

The lookup condition at `rtgi_world_cache.glsl:97-104` checks the key and finite/age values, but not whether the radiance was produced for the current animation state. Both the direct query and the bilinear disocclusion query are affected.

### Failure scenario

1. Use the default profile with `RTGI_WORLD_CACHE` and `FIRE_LAVA_SIMULATION` enabled.
2. Place fire or lava where its light contributes to a wall's outgoing radiance.
3. Let the cache populate, then allow flicker or lava crust animation to change the emitter radiance.
4. Trace a multi-bounce path or trigger a disocclusion that queries the cache.
5. The cached value can be added/used as a prior even though it was produced with an older animation multiplier.

**Actual:** Indirect light can lag or retain stale animated-emitter radiance; the fresh ReSTIR reservoir rebuild does not prevent this separate reuse.  
**Expected:** Animated contributions are either rebuilt for the current frame or use an explicitly defined, documented temporal-filtering policy with bounded latency.

### Isolate / reproduce

1. Compare otherwise identical scenes with the world cache enabled and disabled while fire/lava animation is active.
2. Inspect a cache hit at `rtgi_world_cache.glsl:97-104` and record the radiance and age across frames.
3. Change only `frameTimeCounter`/the animation state while leaving geometry and emitter membership unchanged.
4. Verify that `rtgi_guide_emitter_changed` remains clear; it is not an animation-change signal.
5. Check both query consumers: `path_trace.glsl:316` and `rtgi_temporal.csh:386`.
6. Determine whether the observed smoothing is intentional temporal denoising or stale reuse. If smoothing is intentional, document the maximum acceptable latency and test that it is bounded.

### Suggested fix

Choose one of these approaches:

1. **Least invasive:** bypass world-cache reads for paths containing animated-emitter contributions while `FIRE_LAVA_SIMULATION` is active, and deposit only current-frame data for those paths.
2. **Generation tagging:** tag volatile cache entries with an animation generation and reject entries from older generations in both `world_cache_query_with_age()` and `world_cache_query_bilinear()`.
3. **Explicit temporal policy:** if smoothed animation is intentional, define and enforce a maximum age/latency for animated entries rather than allowing indefinite reuse.

Illustrative generation check — **schema sketch, not a drop-in patch**:

```glsl
if (hdr.x == key && (!hdr.animated || hdr.frame == frameCounter)) {
    // Accept cached radiance.
}
```

The project rules prohibit changing existing SSBO bindings or custom image layouts unless explicitly authorized. Therefore, prefer a bypass or verify usable existing metadata/reserved bits before considering any layout change. Do not add fields to `WorldCacheSlot` or change buffer bindings casually.

**Important:** Calling `world_cache_deposit(..., force_reset = true)` every frame is not sufficient by itself; a subsequent lookup can still read the previous frame's radiance. The read side must also reject stale animated entries.

### Validation / regression checks

- Static scenes retain cache hits and performance.
- Animated fire/lava scenes do not reuse radiance from an unacceptable older generation.
- Both multi-bounce and disocclusion query paths honor the policy.
- Emitter removal still forces the existing reset behavior.
- Camera movement, grid snaps, and world-cell hashing do not reintroduce stale entries.
- Measure the performance cost of bypassing or invalidating animated entries.
- Document any intentional temporal smoothing and its maximum latency.

### Fix risk

Medium to high. Incorrect invalidation can cause flicker, light popping, or a significant cache-performance regression. Runtime visual testing is especially important here.

### Resolution

**Resolved.** Fix commit `1184d8d` was merged into `main` through `ad609fe`.

- `shaders/include/lighting/rt/rtgi_world_cache.glsl` now uses `world_cache_max_age = 3.0` when `FIRE_LAVA_SIMULATION` is active, instead of `16.0`. This adopts the explicit temporal-policy option with bounded latency for animated emitters; static scenes retain the original `16.0` window.
- No SSBO bindings, custom image layouts, or `WorldCacheSlot` fields were changed.
- Post-merge validation passed: 655 shader files, the static world-branch check, and 10/10 regression checks.

**Remaining verification:** No live Iris/GPU runtime was available. In-game confirmation of animated fire/lava latency, static-scene cache behavior, and performance is still recommended. The resolved status records the merged policy and static validation, not a visual runtime certification.

---

## 6. BUG-06 — Old-format specular maps disable porous-ground behavior

**Priority:** P6  
**Severity:** Low  
**Status:** Completed

**Affected commit:** `f718e7d` — `Add default porous ground classification`

### Location

Primary:

- `shaders/include/surface/material.glsl:168-175` — returns default porosity only when `HARDCODED_SPECULAR` is defined and `SPECULAR_MAPPING` is not defined.
- `shaders/include/surface/material.glsl:200` — assigns that value to `material.porosity`.

Related:

- `shaders/include/surface/material.glsl:110-123` — the `TEXTURE_FORMAT_OLD` decoder updates roughness, metalness, F0, emission, and SSR multiplier, but never sets porosity.
- `shaders/include/surface/weather_states.glsl:302-305` — mud formation returns zero when porosity is at most `0.01`.
- `shaders/include/misc/material_masks.glsl:16-17` — defines `MATERIAL_POROUS_GROUND` as 127.
- `shaders/block.properties:423-427` — maps dirt, grass, podzol, mud, gravel, clay, soul sand, soul soil, and related blocks to `block.10127`.

### Summary

The new default porosity is suppressed for every `SPECULAR_MAPPING` configuration. That is reasonable only when the selected specular format can actually provide a replacement porosity value. The OLD decoder cannot provide one, so the material remains at zero porosity.

### Root cause

The preprocessor guard treats all specular mapping formats as equivalent:

```glsl
#if defined HARDCODED_SPECULAR && !defined SPECULAR_MAPPING
```

However, the LAB decoder has porosity decoding logic, while the OLD decoder does not. The guard therefore removes the default without installing a replacement in the OLD configuration.

### Failure scenario

1. Enable `HARDCODED_SPECULAR`, `SPECULAR_MAPPING`, and `TEXTURE_FORMAT_OLD`.
2. Enable `MUD_FORMATION` and/or `RAIN_PUDDLES`.
3. Render an exposed, wet, warm block mapped to `MATERIAL_POROUS_GROUND`, such as dirt or grass.
4. `get_hardcoded_porosity()` returns `0.0` because `SPECULAR_MAPPING` is defined.
5. `decode_specular_map()` takes the OLD branch and leaves porosity unchanged.
6. `get_mud_coverage()` returns zero at `weather_states.glsl:303-304`; porosity-dependent rain wetting/puddle behavior is also lost.

**Actual:** The new ground classification has no effect in this supported configuration.  
**Expected:** OLD specular maps preserve the default porosity because they cannot override it; LAB maps may continue to use resource-pack porosity precedence.

### Isolate / reproduce

1. Select the resource-pack `TEXTURE_FORMAT_OLD` option and enable specular mapping.
2. Inspect `material.porosity` immediately after `material_from()` and again after `decode_specular_map()` for a block mapped by `block.10127`.
3. Confirm that the first value is zero due to the guard and that the OLD decoder does not change it.
4. Compare with `TEXTURE_FORMAT_LAB` and with specular mapping disabled, where the default value `0.65` can survive.
5. Test a warm, wet, open-sky, upward-facing surface to isolate the mud early-out from biome/weather gates.

### Suggested fix

Allow the default when the OLD format is selected, while retaining LAB resource-pack precedence:

```glsl
float get_hardcoded_porosity(uint material_mask) {
#if defined HARDCODED_SPECULAR && (!defined SPECULAR_MAPPING || TEXTURE_FORMAT == TEXTURE_FORMAT_OLD)
    if (material_mask == MATERIAL_POROUS_GROUND) {
        return 0.65;
    }
#endif
    return 0.0;
}
```

If porosity is intended to be independent of the hardcoded-specular toggle as well, remove `HARDCODED_SPECULAR` from the guard too. That is a separate policy decision; the minimal fix for the confirmed OLD-format bug is to add the `TEXTURE_FORMAT_OLD` exception.

### Validation / regression checks

- OLD format with specular mapping retains porosity `0.65` for `MATERIAL_POROUS_GROUND`.
- LAB dielectric specular maps still override porosity from the resource pack.
- LAB metal branches retain their intended precedence.
- No-specular-mapping behavior is unchanged.
- Mud formation and rain-puddle porosity effects work under warm/wet/exposed conditions.
- Every block in `block.10127` retains exactly one intended material assignment.
- Explicitly test and document the chosen behavior when `HARDCODED_SPECULAR` is disabled.

### Fix risk

Low. The change is preprocessor-local, but resource-pack precedence and the independent material/weather toggles must be tested together.

### Resolution

**Fixed.** Two files modified:

1. **`shaders/include/surface/material.glsl`** — Widened the `get_hardcoded_porosity()` preprocessor guard (now at line 172) from `#if defined HARDCODED_SPECULAR && !defined SPECULAR_MAPPING` to `#if defined HARDCODED_SPECULAR && (!defined SPECULAR_MAPPING || TEXTURE_FORMAT == TEXTURE_FORMAT_OLD)`. The `0.65` default porosity for `MATERIAL_POROUS_GROUND` now survives when `SPECULAR_MAPPING` selects the OLD format, whose decoder has no porosity channel; LAB resource-pack precedence is unchanged because the LAB decoder still overrides porosity from the map.

2. **`tests/test_surface_state_regressions.py`** — Updated `check_porosity()` (group `porosity`): asserts the new OLD-format guard string and that the OLD `decode_specular_map()` branch contains no porosity write. Verified to fail against the pre-fix baseline (negative control via `git show HEAD`: the new guard string is absent) and pass with the fix. Regression tests: 8/8 passed.

**Safety:** No changes to `colortex0`–`colortex15` assignments, SSBO bindings, or image layouts. No new uniforms or includes required — `TEXTURE_FORMAT`/`TEXTURE_FORMAT_OLD` originate in `settings.glsl`, reached via `global.glsl` before `material.glsl` in every consumer, the same pre-existing dependency as the `#if TEXTURE_FORMAT == TEXTURE_FORMAT_LAB` decoder selection. Behavior change is intentional and limited to the `HARDCODED_SPECULAR` + `SPECULAR_MAPPING` + `TEXTURE_FORMAT_OLD` configuration; all other configurations are bit-identical (verified by compiling the extracted function under all four macro configurations with glslangValidator, with compile-time branch assertions). The separate policy question of porosity when `HARDCODED_SPECULAR` is disabled remains open by design. In-game Iris smoke test still recommended (OLD-format resource pack with specular mapping; mud formation and rain puddles on dirt/grass).

---

## Validation performed and remaining test gaps

### Passed

```bash
PYTHONDONTWRITEBYTECODE=1 python scripts/validate_shaders.py
PYTHONDONTWRITEBYTECODE=1 python tests/test_surface_state_regressions.py
```

Results at the audited baseline:

- `validate_shaders.py`: **655 shader files validated**; static world-branch checks passed.
- `test_surface_state_regressions.py`: **6/6 checks passed**.

These regression checks are primarily textual/integration invariants. Their pass result does not disprove the data-flow, depth-selection, coordinate-convention, or cache-lifetime findings above.

### Compiler validation limitation

```bash
PYTHONDONTWRITEBYTECODE=1 python scripts/validate_shaders.py --compile
```

Compiler mode did not provide a clean signal. It reported `MC_HAND_DEPTH` as undeclared across entry points and also reported unrelated `gbuffers_spidereyes` line-continuation errors. These failures were not used as evidence for or against the findings in this document.

### Other checks

- `git diff --check HEAD~5..HEAD` reported only a blank-line-at-EOF warning in `CUSTOM_FEATURES.md:222`.
- At the start of the documentation task, `Bugs.MD` did not exist and `RELEASE_NOTES_V1.2.md` was the only untracked file.
- No live Iris/GPU test was available.

### Recommended fix workflow

1. Fix one bug per clean, focused commit, starting with BUG-01 through BUG-03.
2. Re-read every modified `.glsl`, `.fsh`, `.vsh`, and `.csh` file for syntax, type, include, and preprocessor errors after each edit.
3. Add targeted regression coverage for the actual failure condition, not only for the presence of a function or macro.
4. Run the static validators and an in-game Iris smoke test after each fix.
5. Test the edge cases listed in each entry, especially LOD mods, camera rebasing, resource-pack formats, and cache-enabled profiles.
6. Do not push to the remote repository without explicit user approval.
