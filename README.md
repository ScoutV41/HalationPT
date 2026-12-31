<h1 align="center">Halation PT</h1>

<p align="center">A cinematic voxel path-traced shader for Minecraft Java (Fabric + Iris) by <strong>ScoutV41</strong></p>

![Screenshot](docs/images/0a3f1dfc-c320-4581-964a-05db008e8642.png)

> Halation PT is built on [Photon PT](https://github.com/Ultra119/photon) by Ultra119 — a real-time voxel path-traced fork of [Photon Shaders](https://github.com/sixthsurge/photon) by Benjamin Stott ("SixthSurge").
> It keeps that entire foundation — path-traced global illumination, ray-traced contact occlusion, and Photon's sky, clouds, water, shadows and post-processing — and layers a complete cinematic and immersion suite on top.

## Features (Halation PT additions)

- **Cinematic Color Grading** — filmic color grading preset with split-toning, film contrast, saturation control and a subtle vignette, plus dedicated Film Contrast and Highlight Warmth sliders
- **Mood Presets** — six one-click moods (Default, Dreamy, Vibrant Sunny, Moody Foggy, Retro, Cinema) that reshape atmosphere, bloom and color grading without overriding your manual sliders
- **Eclipse Water & Sky** — Eclipse Ocean Water with deeper absorption, sharper high-angle Fresnel sky reflections and gentle shoreline foam; Eclipse Golden-Hour & Godrays with enhanced sunrise/sunset scattering and stronger crepuscular godrays
- **AMD FSR 1.0 Upscaling** — edge-adaptive spatial upsampling (EASU) with RCAS sharpening and four quality presets (Ultra Quality 77% down to Performance 50%)
- **Cinematic Lens Effects & Eye Adaptation** — smoothed auto-exposure transitions between dark caves and bright sunlight, environmental lens vignettes (creeping ice frost in the cold, underwater refraction at the screen edge), and anamorphic flare
- **Ore Glint & Cave Ambience Boost** — a subtle glinting sparkle on ore blocks and a gentle boost to cave ambience
- **Dynamic Rain Puddles** — rain forms puddles and wets surfaces: porous surfaces darken, upward-facing roughness smooths out, and animated raindrop ripples play across puddles (adjustable strength)
- **Camera Lens Raindrops** — procedural droplets form on the lens during rain under open sky, streak downward with gravity, slightly refract the image and fade away when you step indoors (adjustable intensity)
- **Handheld Camera Sway** — handheld-style camera motion with overscan zoom for cinematic recording
- **Velocity Motion Blur** — cinematic, speed-sensitive blur in motion that also smooths out low framerates
- **Biome-Adaptive Atmosphere** — fog tint, sky warmth and grading subtly shift with the biome: golden-amber haze in hot, dry lands, crisp glacial blue in snow, lush moody mist in humid swamps; transitions smooth over about 30 seconds (adjustable strength)
- **Enhanced Underwater Optics** — improved underwater rendering with corrected Snell's window, underwater volumetric lighting and an intensity slider
- **Immersive Status Vignettes** — subtle screen-edge cues driven by your state: a frost rim while frozen in powder snow, a rhythmic dark pulse during the Warden's darkness or blindness, and a gentle Stealth Focus with darkened peripherals while sneaking (adjustable strength)

The full path-traced core from Photon PT is retained: voxel path-traced global illumination with multi-bounce color bleeding and skylight propagation, ray-traced contact ambient occlusion, physically based colored block lighting and indirect shadows, two-sided translucent foliage light transmission, refined subsurface scattering, and a reworked TAA. The rebalanced quality presets carry over unchanged:

| Preset | Description |
|---|---|
| **Low** | Lightweight quarter-resolution path tracing for maximum performance |
| **Medium** | Balanced half-resolution multi-bounce GI with volumetric fog and RT contact AO |
| **High** | Default gameplay preset with wider GI range, colored shadows, and reflections |
| **Ultra** | Full indirect resampling, water caustics, and colored light shafts |
| **Screenshot** | Native-resolution multi-ray still-frame convergence mode (not intended for gameplay) |

See [CUSTOM_FEATURES.md](CUSTOM_FEATURES.md) for the complete in-game options guide.

## Installation (Fabric + Iris)

1. Install [Fabric Loader](https://fabricmc.net/use/installer/) for your Minecraft version.
2. Install the [Iris Shaders](https://irisshaders.dev/download) mod (bundled with Sodium, available via Modrinth) into your `mods` folder.
3. Download the latest Halation PT archive (or clone this repository directly) and place it in `.minecraft/shaderpacks`.
4. Launch the game and select **Halation PT** in Video Settings → Shader Packs.

> **Note:** OptiFine is not supported. Iris with `CUSTOM_IMAGES`, `COMPUTE_SHADERS`, and `SSBO` support is **required**.

## Recommended Settings for 1440p

- **JVM RAM:** allocate **8–10 GB** to Minecraft's JVM (for example `-Xmx8G` in your launcher's JVM arguments) — enough headroom for path tracing, chunk building and modded setups without garbage-collection stalls
- **Shader preset:** start on **Medium** for smooth 60+ FPS gameplay; move up to **High** if your GPU has headroom
- **Upscaling:** prefer **AMD FSR 1.0 (Quality or Balanced)** for the best FPS-per-quality trade-off at 1440p, or **TAAU** if you favor temporal image stability
- On weaker GPUs, use the **Low** preset or drop the FSR 1.0 quality preset to **Performance**

## Requirements & Compatibility

### Minimum GPU (Medium preset, 1080p @ 60 FPS)
- **NVIDIA:** RTX 2060
- **AMD:** RX 5600 XT
- **Intel:** Arc A580
- **_NOT_** macOS / Apple Metal (unsupported due to OpenGL compute, SSBO, and custom image limitations)

### Mod Support
- [Distant Horizons](https://modrinth.com/mod/distanthorizons)
- [Voxy](https://modrinth.com/mod/voxy)

## Credits & License

- **Halation PT** — maintained by **ScoutV41**
- **[Photon PT](https://github.com/Ultra119/photon)** by **Ultra119** — the voxel path-traced fork this pack is built on
- **[Photon Shaders](https://github.com/sixthsurge/photon)** by **Benjamin Stott ("SixthSurge")** — the original shader that started it all

<details>
<summary>Upstream technique &amp; asset credits</summary>

- **[EminGT](https://github.com/EminGT)** ([Complementary Reimagined](https://www.complementary.dev/shaders/)) — Shadow bias method and Fancy Nether Portal effect inspiration
- **[Jessie](https://github.com/Jessie-LC)** — Hardcoded labPBR metal `f0`/`f82` values, atmosphere ozone distribution, multiple-scattering approximations, and GLSL packing/utility snippets
- **[DrDesten](https://github.com/DrDesten)** — SSR depth tolerance calculation and approximate linear depth
- **[Euphoria Patches](https://www.euphoriapatches.com/)** — Block/foliage metadata references
- **[Eric Bruneton](https://ebruneton.github.io/precomputed_atmospheric_scattering/)** — Precomputed atmospheric scattering mapping functions
- **[Sébastien Hillaire](https://sebh.github.io/publications/egsr2020.pdf)** — Sky-view LUT projection (EGSR 2020)
- **[Sledgehammer Games](https://www.sledgehammergames.com/)** — Bloom downsampling/upsampling filter ([Next Generation Post Processing in Call of Duty: Advanced Warfare](http://www.iryoku.com/next-generation-post-processing-in-call-of-duty-advanced-warfare))
- **[AMD FidelityFX CAS](https://github.com/GPUOpen-Effects/FidelityFX-CAS)** & **[Timothy Lottes](https://gpuopen.com/wp-content/uploads/2016/03/GdcVdrLottes.pdf)** — Contrast-Adaptive Sharpening and Lottes tonemapper
- **[ACES](https://github.com/ampas/aces-dev)** & **[MJP (BakingLab)](https://github.com/TheRealMJP/BakingLab)** — ACES tonemapping and Catmull-Rom bicubic filtering
- **Path-Tracing & Sampling Research** — ReSTIR DI & ReSTIR GI (Bitterli et al. 2020; Ouyang et al. 2021; Lin et al. 2022), Spatiotemporal Blue Noise (Wolfe et al., NVIDIA Research), and Kulla–Conty multi-scattering specular energy compensation
- **[Moments in Graphics](http://momentsingraphics.de/)** — Blue noise texture
- **[NASA Scientific Visualization Studio](https://svs.gsfc.nasa.gov/4851)** — Night-sky galaxy texture

</details>

### License

Halation PT is distributed under the original [Photon Shaders License Agreement](LICENSE) (© 2021–2025 Benjamin Stott ("SixthSurge")). The original license text is included in this repository unchanged; Halation PT's modifications are © 2026 ScoutV41.

In short, the license permits using, modifying and redistributing the pack — **but** it may not be redistributed on platforms that compensate creators (e.g. Modrinth, CurseForge) or sold without explicit written permission from the original author.
