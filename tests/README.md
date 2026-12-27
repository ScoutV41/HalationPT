# Runtime GPU Bottleneck & Telemetry Scripts

Utilities for measuring live GPU power draw, clocks, VRAM growth across shader reloads, and Viewfinder GPU pass timings without manually reading multi-thousand-line diagnostics dumps.

## Scripts

- [`gpu_telemetry.py`](gpu_telemetry.py): Polls AMD `atiadlxx.dll` (ADL2) plus the Windows GPU dedicated memory counter for live ASIC power (W), GFX/MEM clocks (MHz), GFX/MEM activity (%), hotspot temperature, and dedicated VRAM (MB).
  ```sh
  python tests/gpu_telemetry.py 3.0
  python tests/gpu_telemetry.py 2.5 --out=telemetry.json
  ```
- [`record_bottleneck_run.py`](record_bottleneck_run.py): Extracts per-pass GPU timings (`deferred1_a..f`, `deferred4`, `Shadow`, `Terrain`, `composite`), FPS, wall-vs-GPU gap, and live/saved telemetry from a Viewfinder `get_diagnostics` JSON dump and appends a compact row to `bottleneck_results.jsonl` + `bottleneck_results.md`.
  ```sh
  python tests/record_bottleneck_run.py baseline path/to/diagnostics.json 2.5 --out-dir=out
  python tests/record_bottleneck_run.py step1 path/to/diagnostics.json --telemetry=telemetry.json --out-dir=out
  ```

## Offline shader validation

Run the include and preprocessor-structure validator from the repository root:

```sh
python scripts/validate_shaders.py
```

To also run `glslangValidator` on shader entry points, install `glslang-tools` (or set `GLSLANG_VALIDATOR`) and run:

```sh
python scripts/validate_shaders.py --compile
```

Compiler mode is informational: Iris injects runtime uniforms and macros, so an Iris smoke test is still required. The GitHub Actions workflow runs the include/preprocessor check and records the compiler baseline without blocking on Iris-specific differences.

### Surface-state regression checks

Run the weather/fire integration regressions from the repository root:

```sh
python tests/test_surface_state_regressions.py
```

The script checks static integration invariants and shared-formula wiring; it does not replace an Iris runtime smoke test. Run one group while implementing a fix with `--group liquid`, `--group porosity`, `--group lod`, `--group shared-fire`, `--group rtgi`, or `--group source-reads`.

To record the original broken baseline, use `--expect-buggy`. That mode expects every selected fixed-behavior check to fail and must not be used as the post-fix validation mode:

```sh
python tests/test_surface_state_regressions.py --expect-buggy
```
