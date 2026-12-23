# Agent Log 013 — `MetalRTX Studio v0.3`: Universal GLSL Converter, Batch Web App, Dockerfile & 5-Family Metal CI Gate

- **Date:** 2026-12-23
- **Prompt:** Prompt 013 (`MetalRTX Studio v0.3`)
- **Exact Model:** Antigravity agent (inherited session model; no explicit model override specified in prompt)
- **Base Commit:** `0e745b7` (`main`)

## Prompt Summary

Upgrade `MetalRTX Studio` from `v0.2.1` to production-grade `v0.3`:
1. Universal GLSL 120/130/150 → 450 dialect normalizer, balanced-directive sanitizer (fixes Photon `composite3` orphan `#endif`), automatic `sampler3D` → 2D fallback (converts Photon `deferred`/`deferred1`), `deferred_v05_compute` isolation for `imageLoad`/`imageStore`/SSBO/`.csh`, and `device_target` tiers (`ipad_a16`, `ios_4gb`, `apple_m_series`).
2. Complete batch Website Converter (`studio/web/index.html`, `studio/server.py`, `studio/Dockerfile`, `studio/README_WEB.md`) with multi-`.zip` drag-and-drop queue, device target selector, `/api/health` tool versions, `/api/download-batch`, TTL cleanup, upload cap, and Docker hosting support.
3. Realistic 5-shader-family test suite (`MiniVibrant`, `MakeUp/SEUS Renewed`, `Complementary`, `Bliss/Photon`, `SEUS PTGI`) + batch Web API tests, and update `verify-studio-metal` in `.github/workflows/build-runtime.yml` to compile 100% of every emitted `.metal` file via `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`.

## Files Changed

- `studio/__init__.py` — Bumped `__version__` to `"0.3.0"`.
- `studio/converter/contract.py` — Added `MAX_METAL_COLOR_ATTACHMENTS = 8`, `DEFAULT_DEVICE_TARGET = "ipad_a16"`, and `DEVICE_TARGETS` (`ipad_a16`, `ios_4gb`, `apple_m_series`).
- `studio/converter/preprocessor.py` — Added `_sanitize_preprocessor_directives` (comments out orphan `#endif`/`#else`/`#elif`, auto-closes unclosed `#if*` at EOF, logs warnings, tracks `directives_sanitized`).
- `studio/converter/glsl_patcher.py` — Added `shadow2D`/`shadow2DLod`/`shadow2DProj` balanced-arg `.xy` lowering (caught real GLSL 120 failure in `MakeUp_SEUS_Renewed` test), `texture3D*`/`textureCubeLod`, `attribute` stripping, `gl_Color` neutral fallback, `gl_FragColor` → `mrtx_fragColor`, `gl_FragData[N]` → `mrtx_fragData_N` clamped to `0..7`, legacy `GL_ARB_*`/`GL_EXT_*`/`GL_OES_*` stripping, automatic `sampler3D` → 2D fallback (`_rewrite_sampler3d_to_2d_fallback`, bound to `colortex0` `texture2d<float>`), `compatibility_tags`, and `is_compute_deferred`.
- `studio/converter/pipeline.py` — Added `device_target` & `fallback_sampler3d` options, `deferred_v05_compute` status (for `imageStore`/SSBO and `.csh`), `dialects_detected`, `fallback_active`, `scale` tuning from `device_target.buffer_scale` (final pass kept at `1.0`), guaranteed `is_final: true` pass when `>= 1` pass converted, bumped `studio_version` to `"0.3.0"`.
- `studio/mclpack_convert.py` — Added `--device-target` and `--no-sampler3d-fallback` flags and updated `v0.3` summary printout (`Dialects`, `Target`, `compute deferred`).
- `studio/server.py` — Added cached tool version probing in `/api/health`, `device_target` handling in `/api/convert`, `job_id` response field, `GET/POST /api/download-batch`, `HOST`/`PORT`/`MRTX_MAX_UPLOAD_MB`/`MRTX_SESSION_TTL_SEC` env vars.
- `studio/web/index.html` — Rebuilt responsive `MetalRTX Studio v0.3` batch converter UI (multi-file queue, live status pills, device target selector, dialect chips, validator badge, expandable per-pass log, individual & Download All batch buttons).
- `studio/Dockerfile` & `studio/README_WEB.md` — Added lean `python:3.12-slim` Docker container (`glslang-tools`, `spirv-tools`, `spirv-cross`, non-root UID 1000, port `7860`, healthcheck) and deployment guide.
- `studio/tests/build_family_fixtures.py` & `studio/tests/test_studio.py` — Added 5-shader-family generator + end-to-end test + batch Web API tests.
- `.github/workflows/build-runtime.yml` — Updated `verify-studio-metal` to convert all 5 family fixtures and compile every emitted `.metal` file via `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`.
- `PROGRESS.md` — Recorded `Studio v0.3` completion and Photon `PASSED` result.

## Verification Output

1. **`python3 -m unittest discover -s studio/tests -v`:**
   - First run caught `shadow2D(shadowtex0, vec3(uv, d))` in `MakeUp_SEUS_Renewed.zip` (`glslang`: no overload for `texture(sampler2D, vec3)`). Fixed via balanced-arg `shadow2D*` lowering to `(coord).xy`.
   - Re-run: **`Ran 11 tests in 13.825s — OK`** (all 5 families, `device_target` scaling, `composite3` sanitization, `sampler3D` fallback, `SEUS PTGI` compute isolation, `/api/health` tool versions, `/api/convert`, `/api/download/<id>`, and `/api/download-batch`).
2. **Real Photon Shaders (`python3 studio/mclpack_convert.py --input /home/ocean/Downloads/photon-src --output build/converted --zip --device-target ipad_a16`):**
   - **Status: `PASSED`** (`EXIT=0`, `studio_version: 0.3.0`)
   - **Summary:** `{'converted': 26, 'skipped_by_profile': 1, 'deferred_v05_compute': 9, 'deferred': 173, 'failed': 0}`
   - `deferred` (`67,395` lines): `converted` (`sampler3d_2d_fallback`, `gl_fragcoord_remapped`), SPV `168,000 → 140,228 B`
   - `deferred1` (`57,957` lines): `converted` (`mrt_single_attachment`, `sampler3d_2d_fallback`, `gl_fragcoord_remapped`), SPV `156,136 → 145,688 B`
   - `composite3`: `converted` (`directive_sanitized`!), SPV `10,580 → 3,500 B`
   - `composite2`: `skipped_by_profile` (`#error` when `!DOF`)
   - **`spirv-opt -O`:** `616,008 B → 420,040 B` (saved **`195,968 B`**)
   - **`validator.py`:** `passed: True`, `error_count: 0`, `warning_count: 0` across all `26` `.metal` files + `manifest.json`
   - Archive: `build/converted/photon-src.mclpack.zip` (`121,405 bytes`)
3. **Syntax / Infra Checks:**
   - `python3 -m py_compile` on all Studio modules & tests: **OK**.
   - `.github/workflows/build-runtime.yml` YAML validation: **OK** (`['build-runtime', 'verify-studio-metal']`).
   - `studio/Dockerfile` structural validation: **OK** (`FROM python:3.12-slim`, `glslang-tools`, `spirv-tools`, `spirv-cross`, `USER studio`, `EXPOSE 7860`, `HEALTHCHECK`).

## Blockers

- Host Pond OS lacks `xcrun` / `iPhoneOS.sdk` and Docker daemon; the real Apple `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c` stress test across all 5 shader families and `MetalRTX.dylib` `v0.4.4` build execute in GitHub Actions (`macos-15-intel`) once pushed.
- Photon `deferred`/`deferred1` currently use `sampler3D` 2D `.xy` fallback (`sampler3d_2d_fallback` tag); true 3D LUT textures, compute/`imageStore`, `gbuffers_*`, `shadow`, and multi-MRT remain queued for `MetalRTX v0.5`.

## Next Step

1. Review commits and run `git push origin main` to trigger both `verify-studio-metal` (all 5 shader families compiled with Apple `xcrun -sdk iphoneos metal -Werror`) and `build-runtime` (`MetalRTX.dylib` `v0.4.4`).
2. Download `MetalRTX.dylib` and run `~/mc_re/venv/bin/python scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.4`.
3. Transfer `build/MetalRTX-v0.4.4.ipa` + `build/converted/photon-src.mclpack.zip` via **LocalSend → LiveContainer**.
