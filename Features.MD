# Halation PT — Feature Ideas

Halation PT already has a strong cinematic/post-processing suite, so the best next additions prioritize **world simulation and path-tracing quality** over additional lens effects.

| Priority | Feature | What it would add | Effort |
|---:|---|---|---|
| 1 | ~~**Weather-driven surface states**~~ ✅ **COMPLETED** | ~~Snow accumulation and melting, ice formation, persistent wetness, mud, and frost on exposed surfaces. This naturally extends the existing rain-puddle and biome-atmosphere systems.~~ Implemented in commit `216ef61` — includes snow accumulation, ice formation on water, frost, mud, and wires up the previously orphaned rain puddles call. | ~~Medium~~ Done |
| 2 | ~~**Fire and lava simulation**~~ ✅ **COMPLETED** | ~~Flickering firelight, floating embers, smoke, lava crust movement, and heat shimmer. Ideally, fire and lava would also feed the existing voxel emitter/RTGI lighting rather than only affecting bloom.~~ Implemented in commit `e449f55` — includes temporal flicker for fire/torches/campfires/lava, animated lava crust movement, soul fire variant, and RTGI/NEE emitter integration. All formerly deferred follow-ups are now completed: floating embers (`ba3ee01`), smoke (`0eb33e0`), and heat shimmer (`ed6faf1`). | ~~Medium–high~~ Done |
| 3 | **Refractive and transmissive materials** | Rough glass, ice, colored glass, honey/slime, absorption through thick materials, and light-focused caustics. Builds on the existing refraction, SSS, and water work. | High |
| 4 | **Gust-based wind ecosystem** | Coordinated foliage movement, wind-blown leaves/pollen, changing rain slant, and cloud movement driven by the same gust strength. The pack already has wind and foliage controls to build on. | Medium |
| 5 | **Adaptive path-tracing sampling** | Spend more rays on noisy or high-contrast regions and fewer on stable areas, with better temporal denoising. This could improve image quality without raising the cost of every preset. | High |
| 6 | **Accessibility and recording modes** | A photosensitivity mode that limits lightning, pulses, flashes, and camera motion; a reduce-motion option; and optional cinematic framing/letterbox presets. | Low–medium |
| 7 | **More dynamic sky events** | Volumetric lightning, drifting fog banks, meteor showers, and stronger storm-cloud lighting. These would complement the existing aurora, galaxy, rainbow, and cloud systems. | Medium–high |

## Completed Priority 2 follow-ups

- ✅ **Floating embers** — completed in commit `ba3ee01`; optional, profile-scaled procedural particles using the existing G-buffer source IDs.
- ✅ **Smoke** — completed in commit `0eb33e0`; optional, profile-scaled rising plumes blended before fog and temporal accumulation.
- ✅ **Heat shimmer** — completed in commit `ed6faf1`; optional, depth-checked refraction clamped to the active render viewport.

## Recommendation

~~Start with **weather-driven surface states**, beginning with snow accumulation/melting and ice on exposed water. It would make the world feel more alive without requiring another full-screen effect, and it fits the pack’s current weather/material architecture.~~ ✅ **DONE** — implemented in commit `216ef61`.

The next biggest visual upgrade is **refractive and transmissive materials** (Priority 3). The Priority 2 fire/lava follow-ups are complete.

## Implementation notes

- Keep new features optional and profile-scaled.
- New emitter or refraction work needs particular care around the existing `colortex` and SSBO assignments.
- Persistent footprints or explosion-reactive effects would likely require additional Iris/mod data rather than being reliably shader-only.
