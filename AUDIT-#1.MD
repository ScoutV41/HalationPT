# AUDIT-#1 — Full-Pack Read-Only Inspection (HalationPT / photonPT)

| | |
|---|---|
| **Repository** | HalationPT / photonPT (`C:\Users\aiden\Downloads\photonPT`) |
| **Audited commit** | `9065832` (`main`, working tree clean) |
| **Audit date** | 2026-12-31 |
| **Scope** | All 655 shader files (~37.8k lines): `shaders/program/` (shared implementations), `shaders/include/` (libraries), `shaders/world0` / `world1` / `world-1` (per-dimension entry wrappers), `shaders.properties`, `settings.glsl`, `lang/en_us.lang`, `block/entity/item.properties` |
| **Method** | (1) Repo validators: `scripts/validate_shaders.py` (655 files, static world-branch checks — **PASS**) and `tests/test_surface_state_regressions.py` (**10/10 PASS**). (2) Custom macro-aware include-flattening harness compiling **all 459 entry points** through `glslangValidator` with Iris-accurate runtime stubs (**390 compile clean**, 69 with errors — all triaged below). (3) Five parallel deep-read audits (fire/lava + blend layers, RTGI/voxel/ReSTIR, water/weather/materials, sky/post-processing, gbuffers/shadow/varyings). (4) Independent re-verification of every top finding against source, git history, and Iris/Colorwheel documentation. |
| **Caveats** | No live GPU/Iris runtime was available. Findings marked **[verified]** were confirmed by direct code reading, numerical evaluation, or minimal glslang repro. Findings marked **[reported]** come from the deep-read audits with quoted code evidence but were not independently re-derived. Compile results reflect the **default config** plus LOD/DH variants; non-default option matrices (POM, NORMAL_MAPPING, FSR1, TAAU, COLORWHEEL, FIRE_LAVA_SIMULATION off, …) were not all compiled — see §9.4. |

---

## 1. How to use this document

- **Fix status update:** C-1, C-2, and C-3 are **Fixed** on current `main`. The findings below preserve the original audit of commit `9065832`; all other findings remain unchanged.
- Findings are ordered **Critical → High → Medium → Low → Verified clean / not issues** (§4–§8). Each entry has: **location**, **summary**, **root cause**, **failure scenario**, **evidence**, **recommended fix**, and **how to verify**.
- **Fix order matters.** §3 explains the regression history: the three Critical findings all come from one commit (`e1ebcd9`). Fix those first — they are pack-loading blockers.
- Follow the repo workflow (AGENTS.md): **one feature/fix per clean commit**, plan before editing, re-read every modified `.glsl/.fsh/.vsh/.csh` after each edit, run the validators after each fix, and **ask before pushing** to `https://github.com/ScoutV41/HalationPT`.
- §9 contains the complete fix/verify playbook: commands, the compile harness, the config matrix to compile, the in-game smoke-test checklist, and how to add regression tests.

---

## 2. Executive summary

1. **The pack at HEAD has three guaranteed GLSL compile errors in mainline, default-enabled programs** (C-1…C-3). All three are regressions from commit `e1ebcd9` ("Remove dead code found in full-pack review", 2026-12-17), which removed uniform/varying declarations that are still read from **include files** — the dead-code review only looked at each program file in isolation. Iris rejects a pack when a program fails to compile, so this likely prevents the pack from loading in-game until fixed.
2. **Two spec-illegal constructs** (`patch` as an identifier in 28 programs; `imageSize()` at `#version 400` in the TAA pass) compile only on lenient drivers (NVIDIA) and fail on strict ones (Mesa/Intel/AMD) (H-1, H-5).
3. **The BUG-01 fix (translucent hot sources) is composition-unsafe**: water in front of lava is not rejected, glass anywhere in the column kills lava effects, and two lava layers misdecode as soul fire (H-2). The encoding needs a redesign, not a patch.
4. Everything else is Medium/Low: FXAA edge-direction bug, cloud-shadow feedback loop, End fog above-volume bug, waterfall wave direction, ReSTIR temporal weighting (gated off in shipped profiles), world-cache query-side staleness, and assorted latent/robustness items.
5. **All six previously tracked bugs (BUG-01…BUG-06) are still fixed** and the repo's own regression suite passes 10/10 — but see the caveats attached to BUG-01 (H-2, M-7) and BUG-05 (L-1).

---

## 3. Regression history (why these bugs exist)

### 3.1 The `e1ebcd9` dead-code removal (2026-12-17) — source of C-1…C-3

Commit `e1ebcd9` "Remove dead code found in full-pack review" removed declarations it judged unused **per program file**. Three of those declarations were actually read from **include files** pulled in by the same program:

| Removed in `e1ebcd9` | Still read from | Finding |
|---|---|---|
| `flat in/out vec3 sky_fallback_color` + vertex write (`integrate_sky_map_hemisphere()`) in `d4_deferred_shading.vsh/.fsh` | `include/lighting/diffuse_lighting.glsl:109,126,393` (reads added 2026-11-23 in `5aa8c73`/`5804056`, i.e. **before** the removal) | **C-1** |
| `uniform int moonPhase;` in `program/gbuffers_weather.fsh` | `include/sky/atmosphere.glsl:104` via `weather_color.glsl:4` | **C-2** |
| `uniform float near; uniform float far;` + four `gbuffer*` mat4 uniforms in `program/gbuffers_armor_glint.vsh` | `include/utility/space_conversion.glsl:12,19,25` (include kept at `gbuffers_armor_glint.vsh:17`) | **C-3** |

**Lesson for future cleanups:** a declaration is only dead if no file in the program's **transitive include closure** references it. Grep the whole `shaders/` tree for the identifier before removing, and re-run the compile harness (§9.3) afterwards.

**Action item:** re-audit *every* removal in `e1ebcd9` under **non-default configs** (its other removals — `d0_sky_map`, `d2_clouds_upscaling`, `c11`, `c19`, `c20`, `final`, `shadow_trace_temporal`, `d1_clouds`, `gbuffers_basic`, `gbuffers_all_solid`, `dh_water`, `distortion.glsl` — compile clean in the default config, but e.g. POM/NORMAL_MAPPING/FSR1/TAAU/COLORWHEEL branches were not all compiled; see §9.4).

### 3.2 Status of previously tracked bugs (BUG-01…BUG-06)

| ID | Fix | Status at HEAD | Caveats found in this audit |
|---|---|---|---|
| BUG-01 | Translucent hot-source payload in `colortex2.a` (`gbuffers_all_translucent.fsh:811-817`, `c1_blend_layers.fsh:285-325`) | Present, structurally intact | **H-2** (encoding not composition-safe), **M-7** (non-water translucents don't write the payload) |
| BUG-02 | `voxel_emitter_id` guard around animated emission (`path_trace.glsl:185-193`) | Present, coherent | none |
| BUG-03 | LOD depth-equality guard scoped inside `if (source_is_lod)` (`c1_blend_layers.fsh:313-325`) | Present, coherent | none |
| BUG-04 | Explicit scene-space `to_surface` rays for water normals | Present, coherent | **M-5** (rain puddles / specular / sculk still mix conventions — known-deferred in the original BUG-04 resolution notes) |
| BUG-05 | `world_cache_max_age` 3.0 vs 16.0 under `FIRE_LAVA_SIMULATION` (`rtgi_world_cache.glsl:24-28`) | Present, coherent for deposited slots | **L-1** (query side never checks staleness/age) |
| BUG-06 | Porosity default survives OLD specular format (`material.glsl:168-176`) | Present, coherent | none |

Repo validation at HEAD: `validate_shaders.py` **PASS** (655 files + world-branch checks); `test_surface_state_regressions.py` **10/10 PASS**.

---

## 4. CRITICAL — guaranteed compile failures (fix first)

### C-1 — `sky_fallback_color` undeclared: deferred4 fails to compile (Overworld + End) **[verified — Fixed]**

- **Location:** reads at `shaders/include/lighting/diffuse_lighting.glsl:109` (Overworld branch), `:126` (End branch), `:393` (foliage SSS fill, `PROGRAM_DEFERRED4 && WORLD_OVERWORLD`). Declaration removed from `shaders/program/d4_deferred_shading.vsh/.fsh` in `e1ebcd9`. Entry points affected: `shaders/world0/deferred4.fsh`, `shaders/world1/deferred4.fsh` (wrapper `#version 430`, defines `PROGRAM_DEFERRED4`; includes `/program/d4_deferred_shading.fsh` which includes `diffuse_lighting.glsl` **unconditionally at line 146**). Nether takes the `WORLD_NETHER` branch (`ambient_color`) and does not hit this error.
- **Summary:** the fragment shader references an identifier declared nowhere in the pack (not in GLSL, not in `shaders.properties` custom uniforms) → guaranteed compile error on any compiler.
- **Root cause:** see §3.1 — dead-code removal missed reads living in an include.
- **Failure scenario:** load the pack in Iris → `deferred4` (deferred shading pass, enabled by default; no `program.*.deferred4.enabled=false` exists in `shaders.properties`) fails to compile → Iris error screen / pack rejected.
- **Evidence:**
  ```glsl
  // diffuse_lighting.glsl:107-109
  #if defined PROGRAM_DEFERRED4
  #if defined WORLD_OVERWORLD
      vec3 sky_up = sky_fallback_color * SKYLIGHT_I;
  // :126  vec3 environment = sky_fallback_color;   (End branch)
  // :393  vec3 foliage_sky_fill = sky_fallback_color * (...)
  ```
  `grep -rn sky_fallback_color shaders/` returns only these three read sites — no declaration anywhere.
- **Recommended fix (choose one):**
  1. **Restore the varying** (preferred — preserves the Nov-23 lighting intent): re-add `flat out vec3 sky_fallback_color;` + the write `sky_fallback_color = integrate_sky_map_hemisphere();` (Overworld/End) / `= ambient_color;` (Nether) in `d4_deferred_shading.vsh`, and `flat in vec3 sky_fallback_color;` in `d4_deferred_shading.fsh`. The pre-`e1ebcd9` code is recoverable via `git show e1ebcd9~1:shaders/program/d4_deferred_shading.vsh`.
  2. Replace the three reads with `ambient_color` (changes the lighting design — the reads were added deliberately in `5804056` "Improve skylight and water ambient lighting").
- **How to verify:** recompile `world0/deferred4.fsh` + `world1/deferred4.fsh` with the harness (§9.3) — must be clean; in-game: Overworld/End deferred shading renders, foliage backsides lit, no Iris error screen. Add a regression check asserting `sky_fallback_color` is declared in every entry whose include closure reads it (pattern: §9.5).

### C-2 — `moonPhase` undeclared: gbuffers_weather fails to compile (all 3 dimensions) **[verified — Fixed]**

- **Location:** read at `shaders/include/sky/atmosphere.glsl:104` inside `atmosphere_mie_phase_moon()` (function is **not** inside any `#if` gate — gates in that file are at lines 74-81, 118-122, 130-149, 215+). Declaration `uniform int moonPhase;` was removed from `shaders/program/gbuffers_weather.fsh` in `e1ebcd9`. Include chain: `gbuffers_weather.fsh` → `include/lighting/colors/weather_color.glsl:4` → `include/sky/atmosphere.glsl` (unconditional). Entry points: `world0/world1/world-1/gbuffers_weather.fsh` (all `#version 400 compatibility`).
- **Summary:** rain/snow particle program references `moonPhase` with no declaration in its include closure → guaranteed compile error.
- **Failure scenario:** load the pack → `gbuffers_weather` fails to compile in every dimension → pack rejected by Iris. (Rain/snow rendering would also be broken if Iris tolerated the failure.)
- **Evidence:**
  ```glsl
  // atmosphere.glsl:101-104 (ungated)
  vec3 atmosphere_mie_phase_moon(float nu) {
      float moonIntensity = 1.02;
      float t = float(moonPhase) / 4.0;
  ```
  `atmosphere.glsl` declares only `atmosphere_saturation_boost_amount` (:72) and `biome_atmo_weight` (:79). Other includers of `atmosphere.glsl` declare `moonPhase` themselves (`c0_vl.fsh:78`, `c1_blend_layers.fsh:85`, `d0_sky_map.fsh:81`, `d0_sky_map.vsh:46`) — `gbuffers_weather.fsh` no longer does.
- **Recommended fix:** re-add `uniform int moonPhase;` to the uniform block of `shaders/program/gbuffers_weather.fsh` (recover exact placement via `git show e1ebcd9~1:shaders/program/gbuffers_weather.fsh`).
- **How to verify:** recompile all three `gbuffers_weather.fsh` entries — clean; in-game: rain/snow particles render in all dimensions.

### C-3 — `near`/`far` and `gbuffer*` matrices undeclared: gbuffers_armor_glint.vsh fails to compile (all 3 dimensions) **[verified — Fixed]**

- **Location:** reads at `shaders/include/utility/space_conversion.glsl:12` (`linearize_depth(float depth)`), `:19` (`reverse_linear_depth(float linear_z)`), `:25` (`linearize_depth_fast(float depth)`) — all ungated, referencing `near`/`far`. The removed declarations were `near`/`far` plus `gbufferModelView`, `gbufferModelViewInverse`, `gbufferProjection`, and `gbufferProjectionInverse`, all required by the include closure; the include itself was kept (line 17). Entry points: `world0/world1/world-1/gbuffers_armor_glint.vsh` (+ the dormant `clrwl_gbuffers_glint.vsh` variants).
- **Summary:** enchantment-glint vertex program references `near`/`far` and four `gbuffer*` matrices with no declarations in its include closure (`global.glsl` declares none of them) → guaranteed compile error. Note GLSL compiles all function bodies, so the error fires even though `main()` never calls these overloads; first-error termination initially masked the missing matrix declarations.
- **Failure scenario:** load the pack → `gbuffers_armor_glint` fails to compile in every dimension → pack rejected; enchanted-item glint broken regardless.
- **Evidence:**
  ```glsl
  // space_conversion.glsl:12 (no #if gate, only the include guard)
  float linearize_depth(float depth) { return linearize_depth(near, far, depth); }
  ```
  Contrast: `gbuffers_all_solid.vsh:68-69` and `gbuffers_all_translucent.vsh` still declare `uniform float near; uniform float far;` — only `gbuffers_armor_glint.vsh` lost them.
- **Recommended fix:** re-add `uniform float near; uniform float far;` plus `uniform mat4 gbufferModelView;`, `uniform mat4 gbufferModelViewInverse;`, `uniform mat4 gbufferProjection;`, and `uniform mat4 gbufferProjectionInverse;` to `gbuffers_armor_glint.vsh` before `space_conversion.glsl`. First-error compiler termination can hide the matrix errors behind `near`/`far`, so verify the whole include closure.
- **How to verify:** recompile all three `gbuffers_armor_glint.vsh` entries — clean; in-game: enchantment glint renders on armor/items.

---

## 5. HIGH

### H-1 — Reserved keyword `patch` used as a variable: 28 mainline programs fail on strict compilers **[verified]**

- **Location:** `shaders/include/surface/weather_states.glsl:94, 171, 252, 327` — `float patch = weather_patch_noise(...)`. Included (ungated) by `shaders/program/gbuffers_all_translucent.fsh` and `shaders/program/d4_deferred_shading.fsh`.
- **Affected entry points (28):** in **each** of `world0`, `world1`, `world-1`: `gbuffers_water.fsh`, `gbuffers_textured.fsh`, `gbuffers_block_translucent.fsh`, `gbuffers_entities_translucent.fsh`, `gbuffers_hand_water.fsh`, `gbuffers_lightning.fsh`, `gbuffers_particles_translucent.fsh`, `gbuffers_spidereyes.fsh`, `clrwl_gbuffers_translucent.fsh`; plus `world-1/deferred4.fsh`. (Only line 94 is reported per entry because compilation terminates at the first error; lines 171/252/327 have the identical pattern.)
- **Summary:** `patch` is a reserved GLSL keyword at `#version 400+` (all affected wrappers are `#version 400`/`430`). Spec-illegal identifier → strict compilers (Mesa, Intel, AMD) reject; lenient drivers (NVIDIA) typically accept, which is why this shipped unnoticed.
- **Root cause:** introduced with the weather-states feature in `216ef61` (2026-12-27). The `#ifndef SNOW_ACCUMULATION / return 0.0; / #endif` gate at line 50-52 does **not** remove the rest of the function body from compilation — GLSL compiles unreachable code.
- **Failure scenario:** any user on a strict driver loads the pack → all translucent programs + weather states fail to compile → pack rejected. On NVIDIA: works, masking the bug.
- **Evidence:** `glslangValidator` on any affected entry: `ERROR: ... weather_states.glsl:94: '' : syntax error, unexpected PATCH, expecting COMMA or SEMICOLON`.
- **Recommended fix:** rename the variable at all four sites (e.g. `float patch_noise = weather_patch_noise(...);` and update the two uses per site: `patch_mask` lines 95, 172, 253, 328).
- **How to verify:** recompile the 28 entries — clean; grep `weather_states.glsl` for `\bpatch\b` used as an identifier — zero hits; ideally test on a non-NVIDIA driver or Mesa.

### H-2 — BUG-01 hot-source encoding is composition-unsafe (water/glass/lava stacking) **[verified — regression class: previous debugging session]**

- **Location:** decode at `shaders/program/c1_blend_layers.fsh:285-298` (translucent branch of `read_fire_source()`); encode at `shaders/program/gbuffers_all_translucent.fsh:811-817` (hot-source kind), `:808-809` (water write), `:743-745` (glass write); blend equation at `shaders/shaders.properties:464`.
- **Summary:** the BUG-01 fix encodes the hot-source kind in `colortex2.a` (0.125=lava, 0.25=soul fire, 0.375=fire, 1.0=glass, 0.0=water/none) and decodes with `floor(a*8+0.5)` accepted in `[1,3]`. But `colortex2.a` is accumulated with the **"over"** alpha equation, so stacked translucent layers corrupt the value:
  1. **Water in front of a hot source is NOT rejected** (the fix's comment claims it is). Water writes `a=0.0`; blend alpha = `src.a·1 + dst.a·(1−src.a)` = `dst.a` → the lava marker **survives** and `source_depth` is taken from `depthtex0` = the **water surface** → embers/smoke/heat-shimmer anchor to and draw over the water surface; the `view_distance < source_distance − 0.35` occlusion cull also compares against the wrong depth. (Marker survives in either draw order.)
  2. **Glass anywhere in the column kills the effect** (false negative): glass behind lava → `a = 0.125 + 1.0·(1−0.125) = 1.0` → decode `floor(8.5)=8` → rejected. Only glass *in front* was meant to reject; lava directly visible in front of a glass wall silently loses embers/smoke/shimmer.
  3. **Two lava layers misdecode**: lava fall in front of a lava lake → `a = 0.125 + 0.125·0.875 = 0.234375` → `floor(2.375) = 2` → **soul fire** (blue embers/smoke on orange lava).
- **Failure scenarios:** lava fall into water; lava lake seen through a water surface; waterlogged block in front of lava; lava in front of a stained-glass wall; two lava layers along one ray.
- **Evidence:**
  ```glsl
  // shaders.properties:464
  blend.gbuffers_water.colortex2 = DST_COLOR ZERO ONE ONE_MINUS_SRC_ALPHA
  // gbuffers_all_translucent.fsh:808-809 (water)
  glass_filter_data = vec4(water_transmittance, 0.0);
  // :743-745 (glass)          :815-817 (hot source)
  glass_filter_data = vec4(transmittance, 1.0);
  glass_filter_data.a = hot_source_kind * 0.125;
  // c1_blend_layers.fsh:293-298 (decode)
  vec4 translucent_payload = texelFetch(colortex2, source_texel, 0);
  source_kind = floor(translucent_payload.a * 8.0 + 0.5);
  if (source_kind < 1.0 || source_kind > 3.0) { return vec4(0.0); }
  source_depth = source_front_depth;   // front layer = water surface
  ```
- **Recommended fix:** make alpha **replace** instead of "over" so the front-most drawn layer's payload wins: `blend.gbuffers_water.colortex2 = DST_COLOR ZERO ONE ZERO` (rgb stays multiplicative `DST_COLOR ZERO`). With back-to-front translucent drawing this makes water-in-front write `a=0` (correct reject), lava-in-front-of-glass write `0.125` (correct accept), and stacked lava resolve to the front layer's kind. **Alternative:** keep the blend and harden the decode — reject `a > 0.5` explicitly and decode nearest-kind with tolerance. Whichever is chosen, re-check the stained-glass filter path in `c1_blend_layers` (`a > 0.5` glass detection) still behaves for stacked glass.
- **How to verify:** (a) unit-check the blend math for the 6 stacking combinations (water/lava, glass/lava front+behind, lava/lava, glass/glass); (b) in-game with `FIRE_LAVA_SIMULATION` + `FIRE_EMBERS`/`FIRE_SMOKE`/`HEAT_SHIMMER`: lava fall into water (effects must NOT appear on the water surface), lava behind glass wall (effects must appear), lava in front of glass (must appear), two stacked lava layers (must be orange, not blue); (c) add a regression test asserting the alpha blend equation for `gbuffers_water.colortex2` (pattern §9.5).

### H-3 — End volumetric fog disappears when the camera is above the fog volume **[verified]**

- **Location:** `shaders/include/fog/end_fog_vl.glsl:96-103` ("Above volume" branch).
- **Summary:** when `eyeAltitude >= volume_top` (256.0) and the ray points downward, both `distance_to_volume_start` and `distance_to_volume_end` are set to `distance_to_upper_plane`; the guard at :102 (`end <= start`) then returns `(scattering=0, transmittance=1)` — **zero fog**. The exit plane for a downward ray from above must be the **lower** plane (as the "Inside volume" branch at :92-95 and the overworld `raymarched.glsl` both do).
- **Failure scenario:** End dimension, camera at y≥256 (build ceiling eye ≈256.6, elytra, creative flight) looking down at the island → the End's signature purple fog vanishes for sky and terrain rays.
- **Evidence:**
  ```glsl
  } else {
      // Above volume
      distance_to_volume_start = distance_to_upper_plane;
      distance_to_volume_end
          = world_dir.y < 0.0 ? distance_to_upper_plane : -1.0;   // line 98 — should be lower_plane
  }
  if (distance_to_volume_end <= distance_to_volume_start) {
      return mat2x3(vec3(0.0), vec3(1.0));                        // zero fog
  }
  ```
- **Recommended fix:** `distance_to_volume_end = world_dir.y < 0.0 ? distance_to_lower_plane : -1.0;`
- **How to verify:** in-game in the End at y=300 looking down — fog must be present and continuous across the y=256 boundary (fly up/down through it); compare against the "Inside volume" branch behavior just below 256.

### H-4 — COLORWHEEL build of the translucent program assigns to an `in` varying **[verified — affects Colorwheel-mod users only]**

- **Location:** `shaders/program/gbuffers_all_translucent.fsh:32` (`in vec2 light_levels;` declared unconditionally), `:492-493` (under `#if defined COLORWHEEL`: passes `light_levels` as an output argument to `clrwl_computeFragment(...)` and then assigns `light_levels = clamp(...)`).
- **Summary:** fragment inputs are read-only in GLSL; both the `inout`/`out` argument pass and the assignment are illegal → the translucent/water program fails to compile **when the Colorwheel mod is installed** (Colorwheel — djefrey/Colorwheel — loads the `clrwl_*` programs and provides `clrwl_computeFragment`; vanilla Iris ignores those files). The sibling `gbuffers_all_solid.fsh:45-49` implements the same feature correctly:
  ```glsl
  #ifdef COLORWHEEL
  vec2 light_levels;              // writable global
  float colorwheel_ao_unused;
  #else
  in vec2 light_levels;
  #endif
  ```
  The translucent file drifted from that pattern.
- **Failure scenario:** any Colorwheel configuration → `clrwl_gbuffers_translucent` (water/lava/glass pass) fails to compile → broken translucency or loader error for every Colorwheel user.
- **Recommended fix:** mirror the solid-file pattern in `gbuffers_all_translucent.fsh` (declare a writable global under `#ifdef COLORWHEEL`, `in` otherwise), or copy to a local before the call. Note `clrwl_computeFragment` itself is **mod-provided** (Colorwheel docs: djefrey.github.io/colorwheel) — do not "fix" it by defining it in-pack.
- **How to verify:** compile the `clrwl_gbuffers_translucent.fsh` entries with `COLORWHEEL` defined (harness §9.3 supports extra defines) — clean; in-game with Colorwheel installed: water/lava/glass render correctly.

### H-5 — `imageSize()` used at `#version 400`: composite4 (TAA/exposure pass) **[verified]**

- **Location:** usage at `shaders/program/c4_taa_exposure.fsh:268` (`ivec2 bank_size = imageSize(taa_even_img);`, inside `#if defined TAA` at :267); image declarations at `:36-37` (inside `#ifdef TAA` at :32 — gates are consistent); wrapper `shaders/world0/composite4.fsh` (and world1/world-1) is `#version 400 compatibility` and only enables `GL_ARB_shader_image_load_store` (via `global.glsl`).
- **Summary:** `imageSize()` requires GLSL 4.30 or `GL_ARB_shader_image_size` — a **different** extension from the one enabled. At `#version 400` the call has no matching overload on spec-compliant compilers. TAA is enabled by default (`settings.glsl:356`), so this is active in the default config. (The `.csh` compute passes use `imageSize` too but are `#version 430` — fine.)
- **Failure scenario:** strict driver → composite4 fails to compile with TAA on (default) → pack rejected or TAA/exposure broken. Lenient drivers may expose `imageSize` early, masking it. Minimal repro confirmed with glslang: `#version 400 compatibility` + `#extension GL_ARB_shader_image_load_store : enable` + `imageSize(image2D)` → `ERROR: 'imageSize' : no matching overloaded function found`.
- **Recommended fix:** bump the three `composite4` wrappers to `#version 430 compatibility` (check no other code in the closure relies on 400-only behavior), **or** replace `imageSize(taa_even_img)` with the known bank size (the images are full-view-size per `shaders.properties:522-523`, so `ivec2(view_res)` or the equivalent uniform works).
- **How to verify:** recompile the three `composite4.fsh` entries — clean; in-game with TAA on: no compile error, exposure/TAA stable.

---

## 6. MEDIUM

### M-1 — FXAA edge-direction estimators have their middle terms crossed **[verified numerically]**
- **Location:** `shaders/program/c21_fxaa.fsh:117-118` (definitions), `:128-133` (estimators), `:136` (tie-break).
- **Summary:** `luma_horizontal = luma_d + luma_u` (vertical neighbors) and `luma_vertical = luma_l + luma_r` (horizontal neighbors) are **named swapped relative to their use**: `edge_horizontal`'s middle term must be the vertical center difference `|−2·luma + (luma_d+luma_u)|` but uses `luma_vertical` (`luma_l+luma_r`), and symmetrically for `edge_vertical`. Result: straight edges of either orientation tie 2-vs-2 and the `>=` tie-break always resolves to `is_horizontal = true` → vertical edges get `gradient1=gradient2=0` → exploration terminates instantly → **no directional blur on vertical edges** (building corners, tree trunks, block silhouettes). Horizontal edges only work by tie-break luck.
- **Numerical proof:** vertical edge (L=DL=UL=0, M=U=D=R=UR=DR=1): current code gives `edge_horizontal=2`, `edge_vertical=2` → tie → horizontal (wrong). Un-swapped: `0` vs `4` → vertical (correct).
- **Recommended fix:** swap the two middle terms:
  ```glsl
  float edge_horizontal = abs(-2.0 * luma_l + luma_left_corners)
      + abs(-2.0 * luma + luma_horizontal) * 2.0     // was luma_vertical
      + abs(-2.0 * luma_r + luma_right_corners);
  float edge_vertical = abs(-2.0 * luma_u + luma_up_corners)
      + abs(-2.0 * luma + luma_vertical) * 2.0       // was luma_horizontal
      + abs(-2.0 * luma_d + luma_down_corners);
  ```
  (Equivalently, swap the definitions at :117-118 — but check all other uses first.)
- **How to verify:** in-game with FXAA on and TAA off, look at straight vertical vs horizontal high-contrast edges — both must be smoothed directionally; or port the estimator into a small numeric test with the edge patterns above.

### M-2 — Cloud-shadow filter samples its own draw buffer (feedback loop + cross-fragment races) **[verified]**
- **Location:** `shaders/program/p2_cloud_shadow_filter.fsh:5` (`/* RENDERTARGETS: 8 */`), `:8` (`uniform sampler2D colortex8;`), `:14` (own-texel read), `:45-46` (12 neighbor taps via `textureLod(colortex8, ...)`) — all while writing location 0 = colortex8. Enabled by default: `shaders.properties:168` `program.world0/prepare2.enabled = CLOUD_SHADOWS`. Milder same shape in `p1_cloud_shadows.fsh:14,109` (same-texel read-before-write).
- **Summary:** sampling a texture concurrently attached to the current framebuffer is undefined behavior; worse, p2's neighbor taps race with *other fragments'* writes in the same draw, so the penumbra filter consumes a mix of pre- and post-filter texels (order-dependent output).
- **Failure scenario:** every frame with `CLOUD_SHADOWS` on (default) → nondeterministic/driver-dependent cloud-shadow penumbra (striping or stale-data artifacts on strict/tile-based drivers).
- **Recommended fix:** ping-pong — have p2 write to a scratch target and add a cheap copy back to colortex8 (no `flip.prepare*` ping-pong exists in `shaders.properties` today), or split into a read-only filter pass + copy pass.
- **How to verify:** in-game: cloud-shadow penumbra stable across frames and identical on two different GPUs/drivers; capture the pass in RenderDoc and confirm no texture is simultaneously bound as sampler and draw buffer.

### M-3 — Waterfall/vertical-side waves advect upward **[verified code/comment contradiction; confirm sign in-game]**
- **Location:** `shaders/program/gbuffers_all_translucent.fsh:435-444` — `:441` `flow_dir = (vec3(0.0, 1.0, 0.0) * tbn_fixed).xy;` under the comment "Calculate downward direction in tangent space."
- **Summary:** for vertical side faces (`abs(flat_normal.y) < eps`), the tangent-space projection of world **+Y** reconstructs to world **+Y (up)** for typical TBN handedness, and the FBM scroll advects the wave pattern along `+wave_dir` → waterfall waves scroll **up**. The slope branch on the same lines correctly uses downhill `normalize(flat_normal.xz)`, so sides and slopes disagree, and the code contradicts its own comment.
- **Failure scenario:** any vertical water side (waterfall, aquarium wall) with `WATER_WAVES` on (default) → waves visibly crawl upward.
- **Recommended fix:** `flow_dir = (vec3(0.0, -1.0, 0.0) * tbn_fixed).xy;` — but **verify TBN handedness first** (the sign depends on the bitangent construction at the top of the function); the objective defect is the code/comment contradiction plus the disagreement with the slope branch.
- **How to verify:** in-game, stand in front of a waterfall with `WATER_WAVES` on — surface detail must move downward, matching flowing-water slopes.

### M-4 — Rain-puddle roughness applied unconditionally, ignoring coverage **[verified]**
- **Location:** `shaders/include/surface/rain_puddles.glsl:92-104` — `:103` `roughness = puddle_roughness;` (hard set to 0.002) once `puddle ≥ eps` (:92).
- **Summary:** every other puddle channel scales with coverage (`albedo` darkening :97, `f0` mix :102, normal mix, `ssr_multiplier` :104), and the mask has soft edges (`linear_step(0.45, 0.55, noise)`), so puddle borders get a mirror-roughness discontinuity → GGX fireflies/aliasing rings. Also ignores `RAIN_PUDDLES_STRENGTH` (at 0.25 strength the whole puddle still gets full mirror roughness while darkening is 4× weaker). Called from `d4_deferred_shading.fsh:392`; `RAIN_PUDDLES` on by default.
- **Recommended fix:** `roughness = mix(roughness, puddle_roughness, puddle);`
- **How to verify:** in-game during rainfall on open-sky ground: puddle edges must blend smoothly (no bright specular ring), and lowering `RAIN_PUDDLES_STRENGTH` must visibly weaken the mirror effect.

### M-5 — Residual BUG-04 camera-convention mixing (known-deferred) **[verified locations; latent]**
- **Location:** producers use the rebase-stable convention — `d4_deferred_shading.fsh:265` and `gbuffers_all_translucent.fsh:351` build `position_world = position_scene + camera_world_position(cameraPosition)` — but consumers still do raw-`cameraPosition` math: `rain_puddles.glsl:119` (`normalize(world_pos - cameraPosition)`), `specular_lighting.glsl:330` (`distance(world_pos, hit_pos_scene + cameraPosition)`), `:349` (cloud-shadow midpoint), `:354-356` (`air_fog_analytic(world_pos, hit_pos_scene + cameraPosition, ...)`), `material.glsl:699,776` (sculk emission fade `distance(world_pos, cameraPosition)`).
- **Summary:** when Iris rebases `cameraPosition` in large-coordinate increments and provides `cameraPositionInt/Fract` (the exact scenario `include/utility/camera_split.glsl` exists for), each expression is off by the rebase delta. When `camera_world_position(...) == cameraPosition` (no rebase) everything coincides — which is why this is latent. The original BUG-04 resolution notes explicitly deferred rain puddles and specular reflections "for separate, focused fixes."
- **Failure scenario:** travel across an Iris camera-rebase boundary (~30k blocks) → puddle ripple grazing fade at wrong angles, SSR fog/cloud-shadow lookups offset, sculk glow radius wrong; native-water reflections disagree with the (all-raw, self-consistent) DH-water path in `c1_blend_layers`.
- **Recommended fix:** use `camera_world_position(cameraPosition)` in the five consumer sites (all transitively include `utility/camera_split.glsl`), or pass explicit scene-space rays as was done for the BUG-04 water normals. Audit `tests/test_surface_state_regressions.py::check_water_normal_rays`, which pins the LOD path to the raw convention — update deliberately.
- **How to verify:** the only reliable test is in-game at a rebase boundary (or a captured frame where split and raw camera uniforms differ): water/puddle/SSR appearance must not jump when crossing it.

### M-6 — ReSTIR DI/GI temporal reuse dilutes the current sample when history fails re-validation **[reported; code pattern verified; gated off in shipped profiles]**
- **Location:** `shaders/program/rtgi/rtgi_restir_di_temporal.csh:196` (`m0` denominator includes `m1_count·p1_of_0` unconditionally when the initial sample is valid), `:212` (`combined.count = min(initial.count + prev.count, cap)` always adds `prev.count`); same pattern in `rtgi_restir_gi_temporal.csh:266,283`; `rtgi_trace.csh:338-344` sets `initial_gi.count = RTGI_RAY_COUNT` even when the sample is empty. The GI-temporal comment at `rtgi_restir_gi_temporal.csh:258-259` states the intended invariant ("set p1_of_0 = 0 (m0 = 1.0)") that the DI pass violates.
- **Summary:** when the previous reservoir's selected sample fails re-validation (`prev_valid=false`) but the reservoir was non-empty, the current frame's valid sample is scaled by `m0 < 1` and the stored count grows by samples that contributed zero weight → compounding darkening over following frames (the reduced weight is reused as `prev.weight` next frame).
- **Failure scenario:** **only when `FIRE_LAVA_SIMULATION` is OFF** (⇒ `RTGI_FRESH_REBUILD` undefined, so the `#ifdef` early-return at `rtgi_restir_di_temporal.csh:180-184` is skipped — all shipped profiles enable `FIRE_LAVA_SIMULATION`, so this is dormant in every profile). Example: a torch lighting a pixel becomes occluded (door closes) → direct emitter light dims ~87% that frame and stays dimmed while validation keeps failing.
- **Recommended fix:** `float m1_eff = prev_valid ? m1_count : 0.0;` used in `m0`'s denominator, and `combined.count = min(initial.count + (prev_valid ? prev.count : 0u), cap);`; likewise use `initial.sample_data.kind != empty ? initial.count : 0` for `m0_count` in the GI pass.
- **How to verify:** with `FIRE_LAVA_SIMULATION` off and ReSTIR DI on: occlude/reveal an emitter and confirm indirect light recovers within a frame or two instead of decaying multiplicatively; compare against the GI-temporal invariant comment.

### M-7 — Non-water translucent programs never write `colortex2`, so hot sources behind them are detected at the occluder's depth **[reported; targets verified]**
- **Location:** `shaders/program/gbuffers_all_translucent.fsh:15-24` — only `PROGRAM_GBUFFERS_WATER` gets `layout(location = 2) out vec4 glass_filter_data;` + `/* RENDERTARGETS: 3,13,2 */`; all other translucent programs render `/* RENDERTARGETS: 13 */` only. Decode side: `c1_blend_layers.fsh:285-298` tests only `front != back` plus `colortex2.a`.
- **Summary:** `read_fire_source()`'s translucent branch cannot tell whether the front layer wrote a payload. If a lava fragment also covered the pixel earlier, the stale `a=0.125` is read and paired with the **occluder's** front depth → embers/smoke/shimmer drawn on top of the occluding surface (translucent entity/item, block-translucent surface, particle, `gbuffers_textured` geometry, hand-water).
- **Failure scenario:** lava behind a translucent entity or particle → fire effects appear on the occluder.
- **Recommended fix:** have the non-water translucent programs also write location 2 with a reject sentinel (e.g. `vec4(1.0,1.0,1.0,1.0)` — glass-like, `a > 0.5` rejects), or add a per-program "wrote colortex2" flag bit. Coordinate with the H-2 redesign so the sentinel semantics stay consistent.
- **How to verify:** in-game: place lava behind stained glass *and* behind translucent entities/particles — effects must be rejected in both cases, and must still appear for unobstructed lava.

### M-8 — `dh_terrain` declares conditional `RENDERTARGETS: 1,2` with no location-1 output **[verified; latent — options off by default]**
- **Location:** `shaders/program/dh_terrain.fsh:14-26` — only `layout(location = 0) out vec4 gbuffer_data_0;` exists, but `#ifdef NORMAL_MAPPING` / `#ifdef SPECULAR_MAPPING` switch the targets to `1,2`. Both options are commented out by default (`settings.glsl:252-253`). Reader: `d4_deferred_shading.fsh:237-238` fetches `colortex2` under `#if defined NORMAL_MAPPING || defined SPECULAR_MAPPING`; `buffers.glsl` sets `colortex2Clear = false` (stale data persists).
- **Summary:** with either option enabled and Distant Horizons installed, Iris binds colortex2 as draw buffer 1 for DH terrain, the shader never writes it, and deferred shading decodes stale/previous-frame normals for all DH terrain. `gbuffers_all_solid.fsh` avoids this by declaring `layout(location = 1)` and zero-initializing it.
- **Failure scenario:** DH + `NORMAL_MAPPING` or `SPECULAR_MAPPING` enabled → all DH terrain lit with garbage/stale normals while vanilla terrain is correct.
- **Recommended fix:** either delete the two conditional `RENDERTARGETS: 1,2` lines (keep `/* RENDERTARGETS: 1 */`), or add `layout(location = 1) out vec4 gbuffer_data_1;` and clear it in `main()` (`gbuffer_data_1 = vec4(0.0);`) — matching `gbuffers_all_solid.fsh`.
- **How to verify:** compile `dh_terrain` entries with `NORMAL_MAPPING`/`SPECULAR_MAPPING` defined (harness extra defines); in-game with DH + normal mapping: DH terrain shading matches vanilla terrain.

---

## 7. LOW

| ID | Location | Summary | Recommended fix |
|---|---|---|---|
| **L-1** | `include/lighting/rt/rtgi_world_cache.glsl:99-118` (query), `:24-29` (max_age/evict constants), consumer `path_trace.glsl:311-318`; eviction in `program/rtgi/rtgi_world_cache_resolve.csh:60-62` | World-cache **query** validates only key match + `ba.y >= 1.0`; the stale-frame counter and `world_cache_max_age` are never checked on read. The BUG-05 fix (max_age 3.0/16.0) only bounds EMA convergence for *deposited* slots — a slot that stops receiving deposits keeps serving old radiance at full weight until eviction (≤64 frames). | Reject/fade entries by staleness (`hdr.y`) on query; clamp/attenuate by `min(ba.y, world_cache_max_age)` at the `path_trace.glsl:318` call site. |
| **L-2** | `rtgi_world_cache_resolve.csh:60-62` + `rtgi_world_cache.glsl:102-104` | Eviction zeroes `w0` mid-probe-chain; queries stop at the first empty slot → entries beyond an evicted slot become unreachable (false misses), and re-deposit can insert a duplicate key (first probe hit wins, possibly the older copy). | Backward-shift deletion on evict, or probe all 4 slots on query instead of stopping at the first empty. |
| **L-3** | `rtgi_world_cache.glsl:198-206` | 31-bit key (`hash2(...) | 1u`) over 65536 slots with no collision verification — at full occupancy ≈1 colliding (cell,face) pair expected; two unrelated block faces silently exchange radiance. | Store a second verification word (XOR-fold of cell coords) in unused `w0.y` high bits and compare on query/deposit. |
| **L-4** | `include/lighting/rt/path_trace.glsl:304-305`, `program/rtgi/rtgi_trace.csh:232-245` | With `sample_emitters=false`, a b==0 emitter hit adds full un-MIS'd `emission` to `indirect_radiance` while ReSTIR DI independently shades the same light → `w_DI + w_BSDF > 1` (double-count). Gated behind `!RTGI_FRESH_REBUILD && INFO<=3 && !full_di`. | Scale b==0 emitter emission by the complementary MIS weight, or route it to `direct_rgb`. |
| **L-5** | `include/surface/fire_lava.glsl:59-72`; `block.properties:300-303` | `get_fire_source_kind()` lists material IDs 120, 121, 123 but skips **122** (`block.10122 = magma_block shroomlight`, `block.properties:302`) → magma blocks/shroomlights get no flicker/crust/embers/shimmer while lit furnaces (123) do. | Add `\|\| material_mask == 122u` to the lava branch (kind 1) — or document the exclusion as intentional. |
| **L-6** | `include/surface/fire_lava.glsl:80-86` (`get_fire_surface_cell`), `:175-200`; caller `d4_deferred_shading.fsh:419-425` | Fire/crust/ember seeds hash an **fp32 world position** (`ivec3(floor(world_pos - ...))`); past ~2²⁴ blocks (world border 3.0e7) cells collapse to 1-block steps and hash/noise precision degrades well before that (~1e6). The pack deliberately uses `cameraPositionInt/Fract` elsewhere for this reason. | Hash the canonical integer cell (`cameraPositionInt`-based, as `voxel_to_world_cell()` does) instead of the fp32 world position. |
| **L-7** | `program/c5_c10_bloom_downsample.fsh:57,64` | Tile-0 FSR1 clamp inset is computed in full-screen uv then scaled by `taau_render_scale`, so the effective inset shrinks to `3·s` lattice texels while taps reach ±2.5 → outermost fragments sample outside the `[0,s]` lattice sub-rect (stale data) for every FSR1 preset → colored bloom fringing at the screen edge. Tiles 1-5 unaffected. | Clamp after scaling, in lattice units (`clamp(uv * taau_render_scale, 2.5*view_pixel_size, taau_render_scale - 2.5*view_pixel_size)`). |
| **L-8** | `program/c12_bloom_gaussian_0.fsh:61`, `program/c13_bloom_gaussian_1.fsh:81` | Out-of-bounds `texelFetch` executes unconditionally and is then multiplied by a zero weight — spec-undefined; `undefined * 0.0` is NaN on drivers returning NaN/Inf → poisons the whole bloom chain. Benign on drivers returning 0. | Skip the fetch when `weight == 0.0` (`if (weight > 0.0) { ... }`). |
| **L-9** | `program/c11_bloom_merge_buffers.fsh:24-26` | `tile_index = int(-log2(1.0 - uv.x))` is unbounded; for `uv.x ≥ 0.984375` odd indices 7,9,11… pass the `(tile_index & 1) == 1` test and copy stale colortex13 data into colortex0. No visible failure today (downstream reads only valid tiles) — latent garbage-copy. | Add `&& tile_index <= 5` to the condition (c12/c13 already bound it). |
| **L-10** | `include/fog/overworld/analytic.glsl:15-41` | The analytic airmass claims to be the "exact piecewise integral of raymarched.glsl's height-clamped density" but omits (a) the `linear_step(air_fog_volume_bottom, SEA_LEVEL, y)` bottom fade and (b) the `[volume_bottom, volume_top]` march clamp → below y≈63 the analytic airmass is up to ~2× the VL value (at y=50: 1.0 vs ≈0.46); below y=39 full density where VL is zero. Affects analytic-fog consumers (d0 sky-map reflections). | Restrict `y_lo`/`y_hi` to the volume range and apply the same bottom fade, or document the mismatch. |
| **L-11** | `include/surface/material.glsl:530` | `if (material_mask < 30)` compares `uint` against an `int` literal (siblings use `28u` etc.) — implicit int→uint conversion is desktop GLSL 4.0+ only; a compile error under `#version 330` (which `scripts/validate_shaders.py --compile` uses). Legal on the shipping 400/430 wrappers. | `if (material_mask < 30u)`. |
| **L-12** | `include/surface/material.glsl:126-138` (3-arg `decode_specular_map`, `out bool parallax_shadow` at :129, only written at :133 under `#if defined POM && defined POM_SHADOW`); caller `d4_deferred_shading.fsh:364,379` | `out` parameter left uninitialized when POM/POM_SHADOW are off → caller's variable is undefined after the call. Currently only read under the same gate (latent UB). | Hoist `parallax_shadow = false;` above the `#if`. |
| **L-13** | `include/surface/weather_states.glsl:50-52, 143-145, 220-222, 292-294, 362-364`; same pattern `include/surface/fire_lava.glsl:248,273` | Feature gates are `#ifndef FEATURE return 0.0; #endif` followed by an **unguarded** body that still references `FEATURE_STRENGTH` macros (e.g. `SNOW_ACCUMULATION_STRENGTH` at :103). GLSL compiles unreachable code, so manually deleting both the `#define FEATURE` and its `..._STRENGTH` line in `settings.glsl` breaks compilation despite the early return. The Iris GUI only toggles the boolean line, so shipped configs are safe — fragile, not broken. (Related: this ungated-body pattern is why H-1's `patch` keyword compiles even with the feature off.) | Wrap bodies: `#ifdef FEATURE …body… #else return 0.0; #endif`. |
| **L-14** | `program/gbuffers_basic.fsh:19-22, 78-86` | `/* RENDERTARGETS: 0,1,2 */` unconditional and `layout(location = 2)` declared, but `gbuffer_data_1` is written only under `NORMAL_MAPPING` (`.xy`) / `SPECULAR_MAPPING` (`.zw`) — both off by default → a bound draw buffer is never written (undefined contents; `colortex2Clear = false`). Latent: d4 only reads colortex2 under those options. | Add `gbuffer_data_1 = vec4(0.0);` before the conditional writes (matching `gbuffers_all_solid.fsh`), or make the targets conditional. |
| **L-15** | `include/global.glsl:280` (`MC_HAND_DEPTH`), `include/lighting/shadows/pcss.glsl:46`, `include/fog/water_fog_vl.glsl:69`, `include/fog/overworld/raymarched.glsl:146` (`MC_SHADOW_QUALITY`), `program/final.fsh:664` (`MC_RENDER_QUALITY`) | These OptiFine/Iris-provided macros are used in **active code** (not `#ifdef` guards) with no in-pack fallback. They are loader-provided in practice (Iris docs list `MC_HAND_DEPTH` and `MC_RENDER_STAGE_*`; `MC_SHADOW_QUALITY`/`MC_RENDER_QUALITY` are inherited from Photon, commit `40a03e0` 2022, which runs on Iris; the repo's own `scripts/validate_shaders.py:265` injects `#define MC_SHADOW_QUALITY 1.0`). Iris issue #1253 documents versions where `MC_HAND_DEPTH` was not supplied. Robustness risk, not a confirmed bug. | Add fallbacks in `global.glsl`: `#ifndef MC_HAND_DEPTH / #define MC_HAND_DEPTH 0.125 / #endif`, same for `MC_SHADOW_QUALITY 1.0` and `MC_RENDER_QUALITY 1.0`. |
| **L-16** | e.g. `program/c5_c10_bloom_downsample.fsh:19` (`#define bloom_tile_offset(i) \` multi-line macro), multi-line `#if` conditions in `include/vertex/displacement.glsl:4,13`, `include/vertex/utility.glsl:8,17,21`, `program/gbuffers_all_translucent.fsh:135,151` | Backslash line-continuations inside preprocessor directives. glslang rejects them ("line continuation not supported for this version"); desktop GPU drivers accept them, so this works in practice on Iris. Portability note only — but it also breaks naive tooling (it broke this audit's first harness pass). | Optional: unroll the multi-line macros/conditions if tooling compatibility matters. |

---

## 8. Verified clean / NOT issues (do not re-report)

**Historical fixes:** BUG-01…BUG-06 all present and structurally intact at HEAD (see §3.2 for the two caveats). Repo validators pass: `validate_shaders.py` 655 files + world-branch checks; `test_surface_state_regressions.py` 10/10.

**Compile harness:** 390/459 entry points compile clean under the default config (with Iris-accurate stubs). All 69 erroring entries are accounted for by C-1…C-3, H-1, H-2/H-4/H-5 clusters, the intentional `#error` guards, and harness artifacts listed below.

**Structure & interfaces (deep-traced, no defects):**
- All `.vsh`↔`.fsh` varying interfaces match (names, types, `flat` qualifiers), including macro-gated blocks — checked pairs: `gbuffers_all_solid`, `gbuffers_all_translucent`, `gbuffers_basic`, `gbuffers_damagedblock`, `gbuffers_armor_glint`, `gbuffers_skytextured`, `gbuffers_weather`, `shadow`, `dh_terrain`, `dh_water`, `prepare1/2` vs `p0_clouds_prep.vsh`, `d0`/`d4`. `gbuffers_spidereyes`' conditional include picks the same branch in `.vsh` and `.fsh`.
- SSBO/image bindings match `shaders.properties` (`bufferObject.0/1/2`, all `image.*`); duplicate `bufferObject`/`image.*` declarations in properties are mutually-exclusive `#if` branches (e.g. `image.voxel_img` ×8 for the 8 `RT_CLIPMAP_SIZE` values) — **not** conflicts.
- Emitter index layout vs allocation: marks-image heights match `emitter_level_offset/count` for every `RT_CLIPMAP_SIZE`; dispatch sizes cover max level counts. Voxel DDA math, stair decode, step budget, skip hierarchy all verified. Emitter octree PMF/MIS formulas consistent between query and sample; all PDF divisions guarded. Reservoir pack/unpack layouts non-overlapping; SSBO indexing bounds-checked. Reprojection/history math consistent; NaN/Inf guards present at every radiance store traced.
- Tonemap/ACES (matrices, tonescales, srgb/lab/blackbody), encoding pack/unpack round-trips (`unorm_2x4/2x8`, rgbe8, material-mask `pack_unorm_2x8` — exact for all 256 values), bloom downsample/upsample kernels (CoD:AW 13-tap, Karis weights sum to 1.0), TAA history/neighborhood clipping/exposure staging, FSR1 EASU/RCAS (faithful to AMD reference), motion blur reprojection, DOF CoC math, cloud raymarch step schedules, star/aurora/crepuscular/rainbow projection, sky-map reserved-column protocol, POM path signatures, underwater/fog optics guards — all traced clean.

**False positives discarded during this audit (do not re-report):**
- `clrwl_computeFragment` "undefined" — it is **provided by the Colorwheel mod** (djefrey/Colorwheel shader-pack contract; docs: djefrey.github.io/colorwheel). Only H-4 (the `in`-varying assignment) is a real defect.
- `#error` in `c2_dof.fsh:106` / `c22_fsr_easu.fsh:57` — intentional guards; `shaders.properties` disables those programs when the feature is off (`program.world0/composite2.enabled = DOF`; composite22 gated on `UPSCALING_MODE == 2`).
- `dhMaterialId` / `DH_BLOCK_*` / `dhDepthTex1` / `MC_RENDER_STAGE_*` / `MC_HAND_DEPTH` "undeclared" — loader-injected by Iris/DH (Iris docs: shaders.properties reference → macros, render stages, DH support). The pack even carries a `#ifndef DH_BLOCK_GRASS` fallback showing awareness of version differences.
- Custom uniforms declared in `shaders.properties` (`uniform.vec2.taa_offset`, `view_res`, `light_dir`, `biome_*`, …) are **auto-declared by Iris** in every program; the pack's own manual declarations of the same names are fine (Iris skips existing declarations).
- Screen options "missing" from `settings.glsl` (NORMAL_MAPPING, POM, DOF, LENS_RAINDROPS, …) are **commented-out defaults** (`//#define …`) — the pack's documented convention for default-off options, not defects.
- `program/` vs `world0/` `dh_*` file duplication — intentional: `world*/` files are 5-line wrappers (`#version` + world macro + program macro + `#include "/program/…"`); verified byte-identical apart from the world macro.
- Duplicate-looking properties keys (`flip.composite22.*`, `program.*.enabled`, `moonPhase` lines) — mutually-exclusive `#if` branches or line-continuation values, not conflicts.
- `gbuffers_skytextured.vsh` TAA jitter 0.75 vs 0.66 elsewhere — harmless (its fragment shader unconditionally discards).
- Rainbow `modf` array indexing, tonemap NaN propagation, d3_ao mixed-size draw buffers — investigated and rejected by the audits.

---

## 9. Fix & verification playbook

### 9.1 Workflow rules (from AGENTS.md — binding)
1. **One fix per clean commit**, on a clean tree. Plan the edit first; get approval before editing.
2. After every edit, re-read the modified `.glsl/.fsh/.vsh/.csh` for syntax, type mismatches (`vec3` vs `vec4`), undefined macros, missing semicolons.
3. Do **not** alter existing `colortex0`–`colortex15` assignments, SSBO bindings, or custom image layouts unless explicitly authorized (note: H-2's recommended fix *does* change a blend equation in `shaders.properties` — treat that as requiring explicit sign-off).
4. New/changed uniforms must be declared in GLSL **and** exposed in `shaders.properties` + `shaders/lang/en_us.lang`.
5. Run the validators after each fix (§9.2). **Ask before pushing** to `https://github.com/ScoutV41/HalationPT`.

### 9.2 Commands
```bash
cd /c/Users/aiden/Downloads/photonPT
PYTHONDONTWRITEBYTECODE=1 python scripts/validate_shaders.py        # include graph + preprocessor structure (655 files)
PYTHONDONTWRITEBYTECODE=1 python tests/test_surface_state_regressions.py   # 10 textual regression checks
# glslangValidator (Vulkan SDK installed at):
/c/VulkanSDK/1.4.370.0/Bin/glslangValidator.exe -S frag|vert|comp <file>
```
Note: `validate_shaders.py --compile` mode is **informational only** — it reports Iris-injected identifiers (`MC_HAND_DEPTH`, …) as undeclared; do not treat those as findings.

### 9.3 Compile harness (how this audit compiled all 459 entry points — rebuild or reuse)
The harness used for this audit lives at `C:\Users\aiden\AppData\Local\Temp\flatten_compile2.py` (temp may be cleaned; algorithm below is sufficient to rebuild). For each entry point in `shaders/world0|world1|world-1` (`.fsh/.vsh/.csh`):
1. **Flatten `#include`s recursively** with a real mini-preprocessor: track `#define/#undef`, evaluate `#if/#ifdef/#ifndef/#elif/#else/#endif` (support `defined X`, `!`, `&&`, `||`, comparisons, macro expansion; undefined identifiers → 0), resolve `/…` includes against `shaders/`, honor include guards, detect cycles.
2. **Join backslash-continued lines before directive processing** — the pack uses `\` continuations inside `#if` and `#define` (L-16); without this, branches are mis-evaluated and you get phantom "undeclared identifier" errors.
3. **Prelude stubs (Iris-accurate):** `#ifndef`-guarded defines for `IS_IRIS`, `MC_VERSION`, `MC_GL_VERSION`, `MC_HAND_DEPTH 0.125`, `MC_SHADOW_QUALITY 1.0`, `MC_RENDER_STAGE_*` (23 values); for `dh_*` entries also `DISTANT_HORIZONS`, `DH_BLOCK_*` and `in int dhMaterialId;` (**`flat in int` for fragment stages** — integer varyings need `flat`); declare `shaders.properties` custom uniforms (`uniform.<type>.<name>`) **only if the flattened body doesn't already declare them** (Iris skips existing declarations — blind stubbing causes redefinition errors).
4. Run `glslangValidator -S frag|vert|comp` and map error line numbers back to original files via a line-map.
5. **Triage rule:** an "undeclared identifier" error is real only if the identifier is (a) not Iris/DH-injected (see §8 list), (b) not a properties custom uniform, and (c) not declared anywhere in the entry's include closure. Everything else is a harness artifact.

### 9.4 Config matrix to compile after fixes (findings are config-gated)
Default config alone misses several bugs. Compile each entry under at least: default; `+NORMAL_MAPPING`; `+SPECULAR_MAPPING`; `+POM` (`+POM_SHADOW`); `UPSCALING_MODE=FSR1` (`+FSR1`); `+TAAU`; `+DISTANT_HORIZONS` (dh_* entries); `+VOXY`; `COLORWHEEL` (clrwl_* entries); `FIRE_LAVA_SIMULATION` **off** (activates M-6/L-4 paths); `+DOF`; `+BLOOM`. Pass extra defines to the harness as `NAME=VALUE` arguments.

### 9.5 Adding regression tests
Follow `tests/test_surface_state_regressions.py`: each check asserts a **behavioral invariant** (guard structure, blend equation, declaration presence in the include closure), and must be **verified to fail against the pre-fix baseline** (negative control via `git show <base>:<file>`). Suggested new checks: C-1/C-2/C-3 declaration-presence in include closure; H-1 no-identifier-`patch`; H-2 alpha blend equation for `gbuffers_water.colortex2`; H-5 composite4 `#version`/imageSize; M-1 FXAA middle-term pairing.

### 9.6 In-game smoke-test checklist (Iris; no GPU was available for this audit)
1. **Pack loads with no Iris error screen** (validates C-1…C-3, H-1, H-5 on your driver).
2. Rain/snow particles render in all three dimensions (C-2); enchantment glint renders (C-3); Overworld + End deferred shading and foliage backsides lit correctly (C-1).
3. Fire/lava (H-2, M-7): lava fall into water (no effects on water surface); lava behind glass wall (effects present); lava in front of glass (present); two stacked lava layers (orange, not blue); lava behind translucent entities/particles (rejected); magma block next to player (L-5 — decide intended behavior).
4. End dimension at y=300 looking down, then fly down through y=256 — fog continuous (H-3).
5. FXAA on, TAA off: straight vertical AND horizontal high-contrast edges both anti-aliased (M-1).
6. Cloud shadows stable across frames; no striping (M-2). Waterfall surface detail moves downward (M-3). Rain puddle edges smooth, strength slider scales the mirror effect (M-4).
7. TAA on: no compile error, exposure stable (H-5). Bloom with FSR1: no colored fringe at screen edges (L-7).
8. With Colorwheel mod installed: translucent/water rendering correct (H-4). With DH + normal mapping: DH terrain shading matches vanilla (M-8).
9. Rebase test (M-5): travel past ~30k blocks; water/puddles/SSR must not jump.
10. With `FIRE_LAVA_SIMULATION` off + ReSTIR on: occlude/reveal a torch — indirect light recovers quickly, no multiplicative decay (M-6).

### 9.7 Suggested fix order
1. **C-1, C-2, C-3 — Fixed** (pack-loading blockers resolved in separate commits).
2. **H-1** (`patch` rename — mechanical, 4 sites) and **H-5** (version bump or constant).
3. **H-2 + M-7 together** (redesign the `colortex2.a` payload semantics once, not twice — requires sign-off per §9.1.3).
4. **H-3, H-4** (small, isolated).
5. Mediums (M-1…M-8) in any order; **L-1…L-16** as time permits; re-audit `e1ebcd9` removals under the §9.4 matrix.

---

## 10. Appendix — Iris/loader-provided identifiers (reference for future audits)

Provided by the loader, **not** declared in-pack (do not report as undeclared): `MC_HAND_DEPTH`, `MC_SHADOW_QUALITY`, `MC_RENDER_QUALITY`, `MC_VERSION`, `MC_GL_VERSION`, `IS_IRIS`, `MC_RENDER_STAGE_*` (23 stages), `DH_BLOCK_*`, `dhMaterialId`, `dhDepthTex1`, `DISTANT_HORIZONS`/`VOXY` (mod-dependent), `clrwl_computeFragment` (Colorwheel mod), and all `shaders.properties` custom uniforms (`uniform.<type>.<name>` — auto-declared by Iris when not already declared in GLSL). Standard uniforms (`near`, `far`, `moonPhase`, `entityId`, `renderStage`, `cameraPosition`, `frameTimeCounter`, …) are **NOT** auto-declared — packs must declare them (Iris docs: "Rendering Uniforms"); the pack declares them per program file, which is exactly why the `e1ebcd9` removals broke things.

*End of AUDIT-#1.*
