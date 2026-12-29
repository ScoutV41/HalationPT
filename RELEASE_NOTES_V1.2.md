# Halation PT V1.2 Release Notes

Halation PT **V1.2** is a full release of the cinematic voxel path-traced shader for **Minecraft Java with Fabric and Iris**. It is built from current `main` at `2a5418f` and includes the shader changes from V1.0 (`7184a22`) through this release.

## Highlights

### Weather-Driven Surface States

- **Snow accumulation** on exposed, upward-facing surfaces. Snow persists after snowfall and melts when conditions warm.
- **Ice formation** on water in cold conditions, growing from the edges inward and melting when temperatures rise.
- **Frost formation** on exposed surfaces in cold, humid conditions.
- **Mud formation** on persistently wet, porous ground.
- Reconnected rain-puddle rendering to the broader surface-state pipeline.

### Fire & Lava Simulation

- Temporal emission flicker for **fire, torches, campfires, and lava**, including a soul-fire variant.
- **Animated lava crust** with drifting dark plates and glowing molten cracks.
- Fire and lava emission integrated with **RTGI/NEE lighting** so illuminated surroundings follow the animation.
- **Floating embers** above visible fire, torches, campfires, and lava.
- Procedural **fire and lava smoke** with soft, rising plumes.
- **Depth-checked heat shimmer** above hot sources, clamped to the active render viewport.

## Fixes and Improvements

- Unified fire and lava emission animation and corrected animated RTGI emitter reuse.
- Fixed translucent liquid surface effects.
- Added a default porous-ground classification for dirt, grass, podzol, mud, gravel, clay, soul sand, soul soil, and related blocks.
- Corrected fire-source depth/LOD reads and aligned fire-effect ray origins with scene space.
- Fixed native terrain effects when using LOD mods.
- Restored required End sky dependencies.
- Hardened shader math against division-by-zero and NaN risks, and preserved normalization for tiny vectors.
- Updated recommended-settings and profile-pinning guidance.

## New In-Game Controls

- Weather-Driven Surface States
- Snow Accumulation and Snow Accumulation Strength
- Ice Formation and Ice Formation Strength
- Frost Formation and Frost Formation Strength
- Mud Formation and Mud Formation Strength
- Fire & Lava Simulation
- Fire Flicker Strength
- Lava Crust Movement and Lava Crust Speed
- Floating Embers and Floating Embers Strength
- Fire & Lava Smoke and Fire & Lava Smoke Strength
- Heat Shimmer and Heat Shimmer Strength

## Validation

- Surface-state regression suite: **6/6 checks passed**.
- Static validation cannot replace an in-game smoke test; a live **Iris/GPU runtime test is still recommended** before publishing.

## Installation

1. Back up your existing shader pack and shader settings.
2. Place `HalationPT-V1.2.zip` in your `.minecraft/shaderpacks` folder. This is a **full pack**, not an overlay; replace V1.0 rather than merging the folders.
3. Launch Minecraft with Fabric and Iris, then select **Halation PT** under **Video Settings → Shader Packs**.

## Requirements

- Minecraft Java with Fabric Loader and Iris Shaders.
- Iris support for `CUSTOM_IMAGES`, `COMPUTE_SHADERS`, and `SSBO`.
- **OptiFine is not supported.**

## Build Reference

- Previous release: **V1.0** — `7184a22`
- This release: **`2a5418f`**
- Shader history covered: **`7184a22..2a5418f`**
