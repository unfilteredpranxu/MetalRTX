# Agent Log 012 — `Studio v0.2.1`, Pre-iPad Apple `xcrun metal` CI Gate & `MetalRTX v0.4.4`

- **Date:** 2026-12-23
- **Prompt:** Prompt 012 (`Studio v0.2.1`, Apple `xcrun -sdk iphoneos metal` CI gate, `MetalRTX v0.4.4`)
- **Exact Model:** Antigravity agent (inherited session model; no explicit model override specified in prompt)
- **Base Commit:** `1d2669e` (`main`)

## Prompt Summary

Stop trial-and-error iPad shader testing by:
1. Fixing duplicate `[[position]]` (`gl_FragCoord`) and undeclared `out` struct (`main0_out`) in `studio/converter/msl_compiler.py`, skipping disabled-option `#error` passes as `skipped_by_profile`, adding strict `validator.py` checks, adding regression tests, and re-converting Photon Shaders with `0` validator errors.
2. Adding a real macOS `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c` CI verification gate in `.github/workflows/build-runtime.yml` (keeping IPA delivery strictly local on Pond OS).
3. Bumping runtime to `"MetalRTX v0.4.4"`, fixing UI slider collapse on tab switching in `MetalRTXMenu.mm` (keeping `scrollHeightConstraint` always active with explicit height recalculation and hiding `scroll` on `Performance` tab), and adding safe per-pass runtime isolation in `MRTXPackManager.mm` (+ nil-output fallback in `MetalRTX.mm`).

## Root Causes Found in Photon v0.2 Output

- **17 generated `.metal` files** (including `deferred2.metal`, `deferred3.metal`, `composite1.metal`, `composite4.metal`, `composite11–22.metal`, `final.metal`) retained `float4 gl_FragCoord [[position]],` alongside `FullscreenOut in [[stage_in]]`.
- **`deferred2.metal`, `deferred3.metal`, and `composite4.metal`** wrote to secondary `out.<member>` fields (`out.clouds_data.*`, `out.ambient_history_data.x`, `out.result.w`) after `struct main0_out` and `main0_out out = {};` were unconditionally stripped.
- **`composite2`** failed with `#error : This program should be disabled if Depth of Field is disabled`.

## Files Changed

- `studio/converter/msl_compiler.py` — Removed duplicate fragment `[[position]]` parameter (`float4`/`half4`) and injected `float4 <name> = in.position;` (or `half4`) at the start of the fragment body; preserved `struct main0_out` (stripping `[[color(N)]]` attributes from members) and `main0_out out = {};` whenever the body references `out.<member>`, promoting `color(0)` to `float4` on `return out;`; bumped header to `Studio v0.2.1`.
- `studio/converter/validator.py` — Added `_check_balanced_directives` (`#if`/`#ifdef`/`#ifndef`/`#elif`/`#else`/`#endif`) and `_check_fragment_safety` (rejects duplicate `[[position]]` or `[[position]]` with `[[stage_in]]`, rejects undeclared `out.` references, and enforces `struct main0_out` exists without `[[color(N)]]`).
- `studio/converter/pipeline.py` — Classified `#error` `CompileError` failures as `skipped_by_profile` instead of `failed`, added `skipped_by_profile` to `summary`, bumped `studio_version` to `"0.2.1"`.
- `studio/mclpack_convert.py` — Printed `skipped_by_profile` count in CLI summary.
- `studio/tests/test_studio.py` — Added `test_validator_catches_position_undeclared_out_and_directives` and `test_fragcoord_multiout_sampler_helper_and_skipped_profile_pass`.
- `.github/workflows/build-runtime.yml` — Added `studio/**` to push paths and added `verify-studio-metal` job on `macos-15-intel` running `unittest`, converting `MiniVibrant_Java.zip` + multi-feature GLSL 330 `world0/`/`gl_FragCoord`/multi-output `main0_out`/`sampler2D`-helper fixture, and compiling every generated `.metal` file via `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` — Updated doc comment to `v0.4.4`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` — Updated banner/badge/exact literal to `"MetalRTX v0.4.4"` / `"v0.4.4"`; added `computeDesiredScrollHeightForPack:` & `applyScrollHeightForPack:` keeping `scrollHeightConstraint.active = YES` with recalculated height clamped to `[120.0, 310.0]` on every tab switch, pack selection, reload, and profile rebuild; hid `optionsScrollView` on `Performance` tab for a tight gap-free layout.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` — Updated version comment to `v0.4.4`.
- `runtime/Sources/MetalRTX/MRTXPackManager.mm` — Added per-pass compile/PSO isolation in `compilePackAsync` (`failedShaderFiles` + `skippedPassCount`, logging failures to `Documents/metalrtx_error.txt` and bypassing only failing passes unless 0 passes remain, reporting `Active · <Profile> (<N> skipped)`).
- `runtime/Sources/MetalRTX/MetalRTX.mm` — Added safe fallback in `resolvePackInputTexture` when an intermediate pass output is absent (bypassed pass) and updated init log to `[MetalRTX v0.4.4]`.
- `PROGRESS.md` — Recorded `Studio v0.2.1`, CI Metal gate, and `MetalRTX v0.4.4`.

## Verification Output

1. **`python3 -m unittest discover -s studio/tests -v`:** **`Ran 10 tests in 7.811s — OK`**.
2. **Photon Shaders re-conversion (`/home/ocean/Downloads/photon-src` → `build/converted/photon-src.mclpack`):**
   - `studio_version: 0.2.1`
   - `summary: {'converted': 23, 'skipped_by_profile': 1, 'deferred': 182, 'failed': 3}` (`composite2` cleanly `skipped_by_profile`; remaining `3` failed are `deferred`/`deferred1` `sampler3D` and `composite3` upstream `#endif` mismatch).
   - `spirv-opt -O`: `281,292 B -> 130,624 B` (saved `150,668 B`).
   - `validation passed: True`, `error_count: 0`, `warning_count: 0`.
   - `grep -n "\[\[position\]\]" build/converted/photon-src.mclpack/shaders/*.metal | grep -v "float4 position \[\[position\]\];"` → **0** duplicates.
   - Spot-checked tails of `deferred2.metal` (`return out.clouds_history;`), `deferred3.metal` (`return out.ambient;`), and `composite4.metal` (`return float4(out.bloom_input, 1.0);`).
3. **CI YAML & Runtime static audit:**
   - `build-runtime.yml` valid YAML, jobs: `['build-runtime', 'verify-studio-metal']`.
   - Runtime audit: **`0` errors**, exact `"MetalRTX v0.4.4"` literal present, `scrollHeightConstraint.active = YES` and `optionsScrollView.hidden = showPerf` confirmed, `failedShaderFiles`/`skippedPassCount` confirmed, zero banned UIKit/ARC/`typeof`/`contentEdgeInsets`/raw-blit tokens, balanced delimiters across all 6 runtime files, `32` unique `mrx_` hooks.
   - `clang++ -std=c++17 -fsyntax-only` on `MetalRTXShaders.h`: **OK**.

## Blockers

- Host Pond OS lacks `xcrun` / `iPhoneOS.sdk` / `swift` / `xtool`; the real Apple `xcrun -sdk iphoneos metal -std=ios-metal2.4` check and `MetalRTX.dylib` `v0.4.4` build execute in GitHub Actions (`macos-15-intel`) once pushed.
- Photon `deferred`/`deferred1` (`sampler3D` 3D LUTs) and `composite3` (upstream `#endif` mismatch) remain queued for `MetalRTX v0.5` / future preprocessor work.

## Next Step

1. Review commit and run `git push origin main` to trigger both `verify-studio-metal` and `build-runtime` on `macos-15-intel`.
2. Download `MetalRTX.dylib` (`v0.4.4`) and run:
   `~/mc_re/venv/bin/python scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.4`
3. Transfer `build/MetalRTX-v0.4.4.ipa` via **LocalSend → LiveContainer** and test Photon (`build/converted/photon-src.mclpack.zip`) + `MetalRTX_Cinema v2.1.0`.
