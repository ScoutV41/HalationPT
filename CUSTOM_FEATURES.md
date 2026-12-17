# Photon PT — Custom Features Guide

**Pack:** photonPT (Iris-only voxel path-traced shader pack; requires `CUSTOM_IMAGES`, `COMPUTE_SHADERS`, `SSBO` — Iris 1.8+)
**Lineage:** Photon Shaders by SixthSurge → Photon PT path-traced fork by @Ultra119 → **your custom feature layer**
**Custom work range:** 11 commits, `a74f7c7` (base, `origin/main`) → `291b202` (HEAD) — 38 files, ~1,628 insertions. The largest single batch commit is `e0bf6bb`, which landed Ore Glint, Cave Ambience, Eclipse Water/Sky, FSR 1.0, Mood Presets, Cinematic Color Grading, Eye Adaptation, Anamorphic flares and Chromatic Aberration in one pass; the remaining commits each added one polished feature (rain puddles rework, FSR fix, lens raindrops, handheld sway, environmental lens vignette, enhanced underwater optics, biome-adaptive atmosphere, status vignettes, menu visibility + profile pinning).

The features fall into three design tiers:

1. **Always-on atmosphere** (on by default in every profile): Subtle Ore Glint, Cave Ambience Boost, Biome-Adaptive Atmosphere, Rain Puddles.
2. **Opt-in cinematic suite** (default OFF, pinned OFF in the Low–Ultra quality profiles, enabled in the Screenshot profile): Cinematic Color Grading, Mood Preset extras, Eye Adaptation, Anamorphic Flares, Chromatic Aberration, Handheld Sway, Lens Raindrops, Environmental Lens Vignette, Immersive Status Vignettes, Enhanced Underwater Optics, Eclipse Water/Sky.
3. **Rendering options:** AMD FSR 1.0 upscaling (replaces the old TAAU on/off toggle with a three-way `Upscaling Mode`).

---

## 1. Pack Overview & Summary

Photon PT is a compute-shader, voxel-clipmap path tracer: it voxelizes the world around the camera (`RT_CLIPMAP_SIZE`), traces indirect diffuse rays per pixel, denoises temporally, and supports ReSTIR DI/GI resampling plus a world-space multi-bounce radiance cache. On top of that base, the custom layer adds a *film-look* post stack and a set of "diegetic camera" effects, all implemented as post-processing so they never interfere with the path-traced lighting core:

| Feature | Type | Default | Main pass(es) |
|---|---|---|---|
| Subtle Ore Glint | Surface + shading | ON | gbuffers → `d4_deferred_shading` |
| Cave Ambience Boost | Lighting + fog | ON (0.25) | deferred shading + diffuse lighting |
| Biome-Adaptive Atmosphere | Sky/fog/grade | ON (0.50) | atmosphere, fog, `c19` grade |
| Rain Puddles (dynamic) | Surface material | ON (1.00) | gbuffers material stage |
| Eclipse Ocean Water | Water optics | OFF | gbuffers translucent, specular |
| Eclipse Golden-Hour & Godrays | Sky | OFF | atmosphere, crepuscular rays |
| Enhanced Underwater Optics | Water fog + godrays | OFF | `c1`, water fog raymarch (needs VL) |
| AMD FSR 1.0 | Upscaling | OFF (Native) | `composite22` (EASU) + `final` (RCAS) |
| Mood Preset | Grade + fog + bloom | Default | `c19` + fog includes |
| Cinematic Color Grading | Grade | OFF | `c19_color_grading` |
| Cinematic Eye Adaptation | Exposure | OFF | `c4_taa_exposure` (vertex stage) |
| Anamorphic Lens Flares | Lens effect | OFF | `c19` |
| Chromatic Aberration | Lens effect | OFF | `final` |
| Camera Lens Raindrops | Lens effect | OFF | `final` |
| Environmental Lens Vignette | Lens effect | OFF | `final` |
| Immersive Status Vignettes | Lens effect | OFF | `final` |
| Handheld Camera Sway | Lens motion | OFF | `final` |
| Velocity Motion Blur | Motion blur | ON (base) | `c20_motion_blur` (FSR-aware update) |

Key shared plumbing added by the custom work:

- **New custom uniforms** in `shaders.properties`: `biome_atmo_weight` (vec3 biome blend weights), `status_freezing` and `status_sneak` (smoothed player-state values).
- **New material mask** `MATERIAL_ORE 111` and block category `block.10111` (all ore tags).
- **New include files:** `include/post_processing/fsr1.glsl`, `include/fog/underwater_optics.glsl`.
- **New render pass:** `composite22` (FSR EASU) for all three dimensions, gated by `UPSCALING_MODE == 2`.
- **`global.glsl`** now defines `FSR1`/`TAAU` from a single `UPSCALING_MODE` enum and derives the internal render scale (FSR presets: 77 / 67 / 59 / 50 %).

---

## 2. Feature-by-Feature Breakdown

### 2.1 Cinematic Color Grading
**What you see:** A filmic look — punchy S-curve contrast, golden-amber highlights, teal-blue shadows, controlled saturation and a subtle edge vignette layered on top of Photon's tonemapping.

**Under the hood:** Implemented entirely in `shaders/program/c19_color_grading.fsh` as `apply_cinematic_grade()`, applied *after* tone mapping in linear Rec.709:
1. Filmic S-curve: square-root into perceptual space, `gain()` with `CINEMATIC_FILM_CONTRAST`, square back — preserves the tonemapper's highlight roll-off.
2. Split-toning: luminance-weighted warm highlight tint `(1.10, 1.00, 0.86)` × `CINEMATIC_HIGHLIGHT_WARMTH` and cool shadow tint `(0.84, 0.94, 1.12)` × `CINEMATIC_SHADOW_COOLNESS`, with 50 % luminance renormalization so it never crushes or clips.
3. Saturation mix by `CINEMATIC_SATURATION`, plus an extra `0.04 × CINEMATIC_VIGNETTE` added to the standard vignette term in the same pass.
Options: `CINEMATIC_COLOR_GRADING` toggle + 5 sliders, all in **Post → Color Grading**.

### 2.2 Mood Presets
**What you see:** One-click atmospheres — Dreamy (soft pastel, lifted shadows, heavy bloom), Vibrant Sunny (warm, punchy, thin fog), Moody Foggy (cool slate, dense fog), Retro (faded orange wash, lifted blacks), Cinema (deep blacks, teal & orange).

**Under the hood:** A single enum `MOOD_PRESET` (`MOOD_DEFAULT…MOOD_CINEMA` in `settings.glsl`) that's compiled in (changing it recompiles the pack) and touches four systems:
- **Fog density:** per-mood multiplier on overworld fog — 1.35× / 0.80× / 2.20× / 1.20× / 1.10× — in both `include/fog/overworld/analytic.glsl` and `include/fog/overworld/raymarched.glsl`.
- **Sun color:** per-mood sun tint in `include/lighting/colors/light_color.glsl` (e.g. warm `1.10, 0.99, 0.86` for Vibrant Sunny).
- **Base grade:** brightness/contrast/saturation multipliers in `grade_input()` in `c19`.
- **Post-tonemap grade + bloom:** `apply_mood_grade()` per-mood color transforms and a bloom-intensity multiplier (Dreamy ×1.85, Retro ×1.30, …) in `c19`.
Deliberately does not overwrite your manual Grade sliders — it multiplies them.

### 2.3 Eclipse Water & Sky Upgrades
**What you see:** `ECLIPSE_WATER` — deeper, more saturated ocean color, crisper sky reflections at grazing angles, and gentle animated foam along shorelines. `ECLIPSE_ATMOSPHERE` — richer, more saturated golden-hour skies and dramatically stronger crepuscular godrays at sunrise/sunset.

**Under the hood:**
- *Water:* absorption re-weighting in `include/fog/simple_fog.glsl` (`coeff *= vec3(1.35, 1.15, 0.90)`, blended at 0.65 instead of 0.42); high-angle Fresnel sharpening `mix(fresnel, pow(1−NoV, 4), 0.35)` in both `include/lighting/specular_lighting.glsl` and `gbuffers_all_translucent.fsh`; shoreline foam in `gbuffers_all_translucent.fsh` — two scrolling noise octaves thresholded by water depth (< 0.85 blocks), tinted by `light_color × water_shadow`, raises alpha and reduces transmittance.
- *Sky:* +0.25 constant saturation boost in `atmosphere_post_processing()` in `include/sky/atmosphere.glsl`; a stronger golden morning/evening sun tint `(1.18, 0.88, 0.72) × 1.15` in `light_color.glsl`; crepuscular rays upgraded in `include/sky/crepuscular_rays.glsl` (Henyey-Greenstein g 0.5→0.65, intensity ×1.35–2.15 at low sun, plus a back-scatter lobe).
Options live in **Sky** (Eclipse Golden-Hour & Godrays) and **Water** (Eclipse Ocean Water).

### 2.4 AMD FSR 1.0 Upscaling
**What you see:** Renders the scene internally at 77/67/59/50 % resolution (Ultra Quality/Quality/Balanced/Performance) and upscales with edge-adaptive sharpening — a big framerate win on a path tracer, with far less blur than bilinear.

**Under the hood:**
- `include/post_processing/fsr1.glsl` — a faithful GLSL port of AMD FidelityFX FSR 1.0: `fsr1_easu()` (12-tap anisotropic two-lobe Lanczos2 kernel with edge-direction estimation) and `fsr1_rcas()` (robust contrast-adaptive sharpening with noise attenuation, applied on display-encoded color in `final.fsh`).
- New pass `program/c22_fsr_easu.fsh/.vsh` + `world0/1/-1/composite22.*` wrappers, enabled via `program.*/composite22.enabled = (UPSCALING_MODE == 2)` in `shaders.properties`.
- `include/global.glsl` defines `FSR1` and maps the preset to `taau_render_scale` (0.77/0.67/0.59/0.50).
- Integration fixes so the low-res "active sub-rectangle" (bottom-left of full-size buffers, mirroring the TAAU pipeline) stays intact: `c4_taa_exposure` preserves the lattice and discards out-of-bounds pixels, `c20_motion_blur` and `c21_fxaa` remap their fetch coordinates, and `final.fsh` swaps CAS for RCAS. Commit `0881f17` fixed the "image shrunk into bottom-left box" bug by removing conflicting `size.buffer` overrides in `shaders.properties`.
Options: **Post → Upscaling Mode** (`Native` / `TAAU` / `AMD FSR 1.0`), **FSR 1.0 Quality** preset, **FSR 1.0 RCAS Sharpness** slider.

### 2.5 Cinematic Lens Effects (CLE) & Eye Adaptation
A four-part "virtual camera operator" suite in the **Post → Exposure → Cinematic Camera** submenu:
- **Cinematic Eye Adaptation** — smooths auto-exposure: in `c4_taa_exposure.vsh` the adaptation rate is scaled down (up to ×0.25) and the per-frame EV jump is clamped (4.0 → 1.25 EV/s at full strength), so cave↔sunlight transitions glide instead of snapping. Requires Auto Exposure (Simple or Histogram); `CINEMATIC_EYE_ADAPTATION_STRENGTH` blends both effects.
- **Anamorphic Lens Flares** — `anamorphic_flare()` in `c19`: 32 horizontal taps with quadratic spacing sampled from the HDR scene buffer `colortex5` *before* tonemapping, soft bright-pass at luminance 2.0, cool lens-coating tint `(0.45, 0.65, 1.0)`, exponential falloff `exp(−0.35·i)`, scaled by `0.05 × CINEMATIC_ANAMORPHIC_INTENSITY`. Zero-cost early exit when dialed to 0 (commit `291b202`).
- **Chromatic Aberration** — `apply_chromatic_aberration()` in `final.fsh`: radial red/blue channel offsets growing with squared distance from center (center stays clean), ×1.5 stronger underwater.
- **Handheld Camera Sway** — see 2.8.

### 2.6 Subtle Ore Glint & Cave Ambience Boost
- **Ore Glint** — marks every ore via `block.10111` (ore block tags) → new `MATERIAL_ORE` mask. In `include/surface/material.glsl`: warm-hued bright pixels become metallic specks (`f0 = albedo`, `is_metal`, roughness 0.35), colorful bright pixels become gems (`f0 0.25`, roughness 0.25), the stone matrix stays dielectric (0.04 / 0.8); plus a faint micro-emission `0.03 × albedo` on bright mineral pixels. In `d4_deferred_shading.fsh`, a world-space cell hash drives a view-angle-dependent twinkle (`pow5(1−NoV)²` × slow sine × darkness × 0.10) that is temporally stable for TAA and only shows in the dark.
- **Cave Ambience Boost** — two parts: (1) `include/lighting/diffuse_lighting.glsl` lifts the *minimum* ambient light only where skylight ≈ 0 (`CAVE_AMBIENCE_BOOST × 0.20 × rcp_pi × ambient × pow8(1−skylight)`) — torch lighting and path-traced shadows are untouched; (2) `d4_deferred_shading.fsh` adds a subtle depth mist over 0–32 m in unlit caves, blocked where blocklight is strong so torch-lit areas never wash out.
Options: **Materials → Subtle Ore Glint**, **Lighting → Light Sources → Cave Ambience Boost** (0.00–1.00 slider).

### 2.7 Rain Puddles (dynamic rework)
**What you see:** During rain, porous outdoor surfaces visibly darken and smooth over; puddles pool on flat ground with *concentric expanding raindrop rings* (not the old scrolling noise), thinner during light rain, and everything fades when the rain stops or you go indoors.

**Under the hood:** `include/surface/rain_puddles.glsl` rewritten: `get_drop_ripples()` uses per-cell stable hashes (TAA-friendly — drop centers never time-scintillate), 0.5 m cells, ring frequency 30, expansion 0.4 m/s, 1.5 s lifetime; ring amplitude gated by `rainStrength`. A new *wet-surface layer* darkens albedo (−15 % × porosity) and roughness (−25 % × porosity) on upward-facing, open-sky blocks even outside puddles. Puddle detection now accepts gentle slopes (`linear_step(0.9, 0.98, normal.y)` instead of a hard `step(0.99)`). `RAIN_PUDDLES_STRENGTH` (0–2) scales coverage, darkening and ripple amplitude; 0.00 fully disables.
Options: **Materials → Rain Puddles / Rain Puddles Strength**.

### 2.8 Handheld Camera Sway
**What you see:** A gentle handheld-camera drift — slow wandering, breathing motion (~1.2 Hz), micro hand-tremor and a tiny roll — like a camera operator on a cinematic walk. Edges of the frame stay covered at any strength.

**Under the hood:** `handheld_camera_sway_uv()` in `final.fsh`: four decorrelated motion octaves (noise wander + sines at 1.25/2.9/5.1 Hz) mapped to ≤ ~2 px of offset per axis at strength 1, plus a micro-tilt ≤ ~0.06°/unit. A fixed **1.01× overscan zoom** plus a final UV clamp guarantees no black borders (worst-case offset ~0.0037 UV vs. 0.005 margin at strength 2). Because it resamples at fractional positions, enabling it routes `final.fsh` through the bicubic (Catmull-Rom 0.6) fetch instead of the texel-exact CAS / FSR-RCAS path — i.e. while swaying, FSR 1.0's sharpening stage is bypassed. `HANDHELD_CAMERA_SWAY_STRENGTH` 0–2 (1.0 is very subtle; up to 2.0 stays border-safe).

### 2.9 Biome-Adaptive Atmosphere
**What you see:** The mood of the *world* changes with the biome — hot/desert areas get a golden-amber haze and slightly more vibrant grade, snowy areas a crisp glacial blue, swamps/jungles a lush green-teal mist. Transitions crossfade over ~30 seconds at biome borders; underground it fades out; Nether/End are untouched.

**Under the hood:** A new custom uniform `uniform.vec3.biome_atmo_weight` in `shaders.properties` — `(arid, snowy + 0.5·taiga, swamp + 0.5·jungle)` built from Photon's already-smoothed biome uniforms (the 30 s smoothing is inherited from those). Three consumers:
- **Sky tint:** `include/sky/atmosphere.glsl` multiplies near-white per-axis tints and renormalizes luminance so it reads as hue, not brightness (50 % mix).
- **Fog tint:** `include/weather/fog.glsl` tints Rayleigh and Mie scattering coefficients (and adds +10 % humid mist density) without changing optical depth scale.
- **Grade tint:** `c19_color_grading.fsh` applies a matching post-tonemap tint + saturation nudge (±4–5 %), faded by `biome_cave`.
`BIOME_ADAPTIVE_ATMOSPHERE_STRENGTH` (0–1.5, default 0.50) scales all three. ON by default in all profiles.
Options: **Fog → Biome-Adaptive Atmosphere / Biome Atmosphere Strength**.

### 2.10 Enhanced Underwater Optics (absorption & godrays)
**What you see:** Underwater, red light dies fast — shallows read rich turquoise, depth falls into abyssal blue — and animated sun shafts stream down through the surface much more strongly.

**Under the hood:** New include `include/fog/underwater_optics.glsl`:
- `enhanced_underwater_absorption()` — per-channel gain `(R 2.75, G 1.35, B 1.0)` blended by `ENHANCED_UNDERWATER_INTENSITY`, steepening the Beer-Lambert spectrum (Smith & Baker 1981-style) while your existing underwater absorption sliders keep scaling the result.
- `enhanced_underwater_scattering_tint()` — blue-weighted scattering `(0.82, 1.02, 1.22)`.
Applied in three places: the raymarched underwater fog `include/fog/water_fog_vl.glsl` (which also gains the **godrays** — an extra faster-scrolling shaft layer on the caustics field plus a contrast boost `caustics²`×1.35, requires **Volumetric Light**), the simple water fog fallback in `simple_fog.glsl`, and the translucent-layer analytic fog in `c1_blend_layers.fsh`. Only active when `isEyeInWater == 1`.
Options: **Water → Enhanced Underwater Optics / Underwater Optics Intensity** (0–2).

### 2.11 Immersive Status Vignettes
**What you see:** A frost rim creeps in from the screen edges while you're frozen in powder snow (and melts back after leaving); during the Warden's darkness or blindness, a rhythmic heartbeat-like dark pulse plays on the edges; sneaking applies a soft "Stealth Focus" — dimmed periphery, slightly contrastier center. Nothing ever covers the screen center.

**Under the hood:** Two new smoothed uniforms in `shaders.properties`: `status_freezing` (rises ~1 s inside powder snow via `isEyeInWater == 3`, melts ~2 s after leaving) and `status_sneak` (0.3 s ease in/out of `isSneaking`). `apply_immersive_status_vignettes()` in `final.fsh` combines them with `blindness` / `darknessFactor`: Chebyshev edge-distance masks keep everything anchored to the borders; the pulse is `pow(sin(t·3.49), 6)` (one beat ≈ 1.8 s); strength is capped at 1.5 so high slider values stay tasteful.
Options: **Post → Immersive Status Vignettes / Immersive Status Vignettes Strength** (0–2).

### 2.12 Environmental Lens Vignette
**What you see:** Submerge and the edges of the view wobble and darken like water pressing against the lens; stand in powder snow or a cold, dark place and a crystalline ice-frost rim creeps in — then melts away near torches and lava.

**Under the hood:** `apply_environmental_lens_vignette()` in `final.fsh`. Frost: gated by `isEyeInWater` (3 or 0), `biome_snowy` and darkness of both eye light levels; a slowly drifting two-octave value noise perturbs the rim boundary (anchored to edges), adds crystalline refraction, an icy tint `(0.70, 0.80, 0.95)` and rare blinking glints; warm blocklight (`eyeBrightnessSmooth.x`) melts it back. Underwater (`isEyeInWater == 1`): two decorrelated noise channels drive an edge-weighted refraction wobble plus a cool dark rim `(0.65, 0.80, 0.85)`.
Options: **Post → Environmental Lens Vignette / Environmental Lens Vignette Strength** (0–2).

### 2.13 Camera Lens Raindrops
**What you see:** While it rains and you're under open sky, droplets bead on the camera lens, slowly streak downward under gravity while refracting the image behind them, and evaporate away when you step under a roof.

**Under the hood:** `apply_lens_raindrops()` in `final.fsh`: an aspect-corrected grid (0.15 cells) where each cell owns one droplet slot recycled on a random 2.5–6.5 s period with a spawn probability tied to `LENS_RAINDROPS_INTENSITY`; each droplet falls with `t²` gravity, elongates vertically, and uses a spherical-cap normal to compute a refraction offset plus chromatic dispersion (±25 % channel split) and an upper-left catchlight specular; a 3×3 neighborhood scan lets droplets span cell borders. Visibility = `rainStrength × smoothed eye skylight`, so drops fade (not pop) indoors; disabled underwater. Full intensity range 0–2.
Options: **Post → Camera Lens Raindrops / Lens Raindrops Intensity**.

### 2.14 Velocity Motion Blur (base feature, FSR-updated)
**What you see:** Cinematic smear proportional to how fast the camera and world move — also softens low framerates.

**Under the hood:** The pass itself is Photon PT's velocity (camera-reprojection) motion blur in `program/c20_motion_blur.fsh` (`MOTION_BLUR_SAMPLES` taps along the reprojection path, depth-weighted). The custom work's contribution: with FSR 1.0 active, tap coordinates now map 1:1 to the low-res lattice instead of being scaled by the render scale, so blur taps stay correct at reduced internal resolution. Toggles: **Post → Motion Blur / Motion Blur Intensity** (0–2).

---

## 3. Shader Settings Menu Map

Open via **Video Settings → Shader Packs → select photonPT → Shader Pack Settings**. The main screen shows: `Photon PT (INFO)` + profile selector + `[World] [Lighting] [Sky] [Fog] [Materials] [Water] [Post-Processing] [Misc] [Mod Options]`.

Every custom control, exactly where it lives:

| Navigation path | Option (exact label) | Type / range | Default |
|---|---|---|---|
| **Main → profile** | Low / Medium / High / Ultra / Screenshot | preset | — |
| Main → **Lighting** → *Light Sources* | **Cave Ambience Boost** | slider 0.00–1.00 | 0.25 |
| Main → **Sky** (bottom) | **Eclipse Golden-Hour & Godrays** | toggle | OFF |
| Main → **Fog** | **Biome-Adaptive Atmosphere** | toggle | ON |
| Main → **Fog** | **Biome Atmosphere Strength** | slider 0.00–1.50 | 0.50 |
| Main → **Materials** | **Subtle Ore Glint** | toggle | ON |
| Main → **Materials** | **Rain Puddles** | toggle | ON |
| Main → **Materials** | **Rain Puddles Strength** | slider 0.00–2.00 | 1.00 |
| Main → **Water** | **Eclipse Ocean Water** | toggle | OFF |
| Main → **Water** | **Enhanced Underwater Optics** | toggle | OFF |
| Main → **Water** | **Underwater Optics Intensity** | slider 0.00–2.00 | 1.00 |
| Main → **Post-Processing** | **Mood Preset** | Default / Dreamy / Vibrant Sunny / Moody Foggy / Retro / Cinema | Default |
| Post → **Upscaling Mode** | Native / TAAU / **AMD FSR 1.0** | enum | Native |
| Post | **TAAU Render Scale** | 0.50–1.00 | 0.75 |
| Post | **FSR 1.0 Quality** | Ultra Quality / Quality / Balanced / Performance | Quality |
| Post | **FSR 1.0 RCAS Sharpness** | slider 0.00–1.00 | 0.20 |
| Post | **Motion Blur** / **Motion Blur Intensity** | toggle / slider 0.00–2.00 | ON / 1.00 |
| Post | **Camera Lens Raindrops** | toggle | OFF |
| Post | **Lens Raindrops Intensity** | slider 0.00–2.00 | 1.00 |
| Post | **Environmental Lens Vignette** | toggle | OFF |
| Post | **Environmental Lens Vignette Strength** | slider 0.00–2.00 | 1.00 |
| Post | **Immersive Status Vignettes** | toggle | OFF |
| Post | **Immersive Status Vignettes Strength** | slider 0.00–2.00 | 1.00 |
| Post → **Color Grading** (submenu) | **Cinematic Color Grading** | toggle | OFF |
| Post → Color Grading | **Cinematic Film Contrast** | slider 0.50–1.80 | 1.12 |
| Post → Color Grading | **Highlight Warmth** | slider 0.00–1.00 | 0.18 |
| Post → Color Grading | **Shadow Coolness** | slider 0.00–1.00 | 0.18 |
| Post → Color Grading | **Cinematic Saturation** | slider 0.00–2.00 | 1.06 |
| Post → Color Grading | **Cinematic Vignette** | slider 0.00–1.00 | 0.25 |
| Post → **Exposure** (submenu) → **Cinematic Camera** (submenu) | **Cinematic Eye Adaptation** | toggle | OFF |
| … Cinematic Camera | **Eye Adaptation Smoothness** | slider 0.00–1.00 | 0.50 |
| … Cinematic Camera | **Anamorphic Lens Flares** | toggle | OFF |
| … Cinematic Camera | **Anamorphic Intensity** | slider 0.00–1.00 | 0.50 |
| … Cinematic Camera | **Chromatic Aberration** | toggle | OFF |
| … Cinematic Camera | **Chromatic Aberration Strength** | slider 0.00–1.00 | 0.50 |
| … Cinematic Camera | **Handheld Camera Sway** | toggle | OFF |
| … Cinematic Camera | **Handheld Sway Strength** | slider 0.00–2.00 | 1.00 |

**Profile pinning (important):** Low/Medium/High/Ultra force the whole cinematic/lens group OFF (Lens Raindrops, Environmental Lens Vignette, Immersive Status Vignettes, Handheld Sway, Anamorphic, Chromatic Aberration, Eye Adaptation, Enhanced Underwater Optics) while keeping Ore Glint, Rain Puddles, Biome-Adaptive Atmosphere and Cave Ambience Boost ON — so switching profiles resets your cinematic toggles. Only the **Screenshot** profile enables the cinematic group (it deliberately keeps Eye Adaptation OFF for a stable exposure). Set your cinematic options *after* picking a profile.

### Recommended settings — 1440p, RX 9070 XT + Ryzen 7 7800X3D

Your GPU comfortably handles this path tracer at 1440p; the CPU side is a non-issue on the 7800X3D.

**Core (start here):**
- Profile: **High** (RTGI half-res, ReSTIR DI, world-space cache, 2048² shadows @ 10 chunks, PT 2 bounces). Step up to **Ultra** if you want ReSTIR GI and 160 m shadows and are still above your target fps; drop to **Medium** only in massive survival bases with `Entity Shadows` off.
- `PT Light Distance`: **8 Chunks (128 m)** stays affordable at High; **4–6 Chunks** if you chase 120+ fps.
- `Auto Exposure`: **Histogram** (best-behaved with Eye Adaptation). Volumetric Light: **ON** (needed for underwater godrays and light shafts).

**Custom features — recommended "daily gameplay" set:**
- Biome-Adaptive Atmosphere **ON, 0.50** · Cave Ambience Boost **0.25** · Subtle Ore Glint **ON** · Rain Puddles **ON, 1.00** — all free or near-free, on by default.
- **Cinematic Eye Adaptation ON, 0.50** — the single best QoL addition; pair with Histogram auto exposure.
- Chromatic Aberration **OFF** (or 0.25 if you like the look) · Anamorphic **OFF** for gameplay (tiny cost only when on) · Lens Raindrops / Environmental Lens Vignette / Immersive Status Vignettes — **ON at 1.0 each if you enjoy immersion**; all are final-pass, single-screen effects with negligible cost on this GPU.
- Handheld Sway **OFF** for gameplay (it forces bicubic resampling and disables FSR sharpening); enable at 0.75–1.0 only for recording.

**Upscaling:** Prefer **Native** at 1440p. If you want more headroom in dense scenes, **AMD FSR 1.0, Quality preset (67 % → internal ~1715×965) with RCAS Sharpness 0.20–0.35** — visually the strongest option here since TAA stays off its temporal ghosting path. TAAU 0.75 is the alternative if you want temporal AA to do the scaling.

**Full cinematic preset (screenshots/recording):** load the **Screenshot** profile (enables the entire lens suite + maxed PT quality), then just add Eye Adaptation 0.50, Handheld Sway 1.0, Mood Preset **Cinema** or **Dreamy**, and Eclipse Water/Sky + Enhanced Underwater Optics ON for water scenes.

---

*Provenance: compiled from `git log` / `git diff a74f7c7..291b202`, `shaders/shaders.properties` and `shaders/lang/en_US.lang`. No shader code was modified in producing this document.*
