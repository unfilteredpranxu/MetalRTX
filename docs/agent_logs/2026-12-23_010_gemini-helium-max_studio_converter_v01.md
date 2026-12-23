# 2026-12-23_010_gemini-helium-max_studio_converter_v01

## Metadata

- **Date:** 2026-12-23
- **Prompt number:** 010
- **Exact model / agent name:** Gemini Helium (XHigh) (handoff log filename per prompt: `gemini-helium-max`)
- **Task:** Build `MetalRTX Studio v0.1` offline AOT `.mclpack` converter, validator, drag-and-drop web UI, and automated end-to-end tests under `studio/`.
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- High-level summary:
  Build `MetalRTX Studio v0.1` strictly under `studio/`: a lossless AOT converter + validator + zero-dependency drag-and-drop web app converting Iris / OptiFine Java Edition shader packs (`.zip` or folder) into Apple Silicon–optimized native Metal 2.4 `.mclpack` bundles loadable directly in `MetalRTX` on iPad/iPhone.
- Verbatim parallel-run safety rules:
  - Read-only access to `runtime/` and `docs/`.
  - Must NOT edit, delete, or touch ANY file in `runtime/`, `scripts/`, `.github/`, or `PROGRESS.md`.
  - Must NOT run `git add`, `git commit`, or `git push`.
  - All new code strictly under `studio/`; handoff log strictly at `docs/agent_logs/2026-12-23_010_gemini-helium-max_studio_converter_v01.md`.

## Result

- **What succeeded:**
  - Read and verified the exact runtime contract from `runtime/Sources/MetalRTX/MRTXPackManager.h`, `MRTXPackManager.mm`, `MetalRTXShaders.h`, and `MetalRTX.mm` (`resolvePackInputTexture` / `executePackOnCommandBuffer`).
  - Implemented `studio/converter/` modular pipeline:
    - `contract.py`: single source of truth for `MRTXFrameUniforms` (368 bytes, 16 exact fields), texture/sampler/buffer slots, Iris uniform mappings + documented v0.4.3 fallback constants, canonical pass order, and forbidden MSL/GLSL validation rules.
    - `preprocessor.py`: zip-slip/size-safe `.zip` and folder loader (nested top-level dir detection), recursive `#include` expansion with cycle detection & comment awareness preserving `#ifdef`/`#ifndef`/`#if` logic intact, Iris pass ordering (`deferred`..`deferred15`, `composite`..`composite15`, `final`), and explicit `"Deferred to MetalRTX v0.5"` logging for `gbuffers_*`, `shadow*`, `prepare*`, `begin*`, `setup*`, `dh_*`, geometry/compute shaders, and dimension overrides.
    - `properties_parser.py`: `shaders.properties` parser (`profile.LOW/MEDIUM/HIGH/ULTRA` with inheritance and `!` negations, `sliders`, `colortex*Format`), `shaders/lang/en_US.lang` parser, `#define` / `const` option extractor with live `uniform` (`customParams[0..31]`) vs `constant` (`[[function_constant(N)]]`) slot allocation.
    - `glsl_patcher.py`: lossless GLSL 120/130/150/330 compatibility → Vulkan GLSL 450 patcher (`DRAWBUFFERS` / `RENDERTARGETS`, `varying`/`gl_TexCoord[0]` → `layout(location = 0) in vec2`, `texture2D*` upgrades, `gl_FragColor`/`gl_FragData[0..3]` mapping, legacy alias resolution, cross-pass buffer chaining so `final` receives `composite`'s output instead of raw `colortex0`, brace-depth-aware `#ifdef` lowering for bool specialization constants, and per-pass diagnostics for unsupported extensions).
    - `msl_compiler.py`: `glslangValidator -V --target-env vulkan1.1 -S frag` → lossless `spirv-opt -O` → `spirv-cross --msl --msl-version 20400 --msl-ios --msl-decoration-binding`, followed by MSL post-processing injecting the exact 368-byte `MRTXFrameUniforms`, `FullscreenOut` + `mrtx_fullscreen_vs`, `depth2d<float>` wrapper helpers for `depthtex0`, exact `[[buffer(0)]]`/`[[texture(N)]]`/`[[sampler(0|1)]]` bindings, and `customParamsVec[k].c` → `customParams[k*4+idx]` rewriting. Full `float` precision preserved everywhere.
    - `validator.py`: strict static `.mclpack` validator verifying `manifest.json` schema/types/slots/profiles/passes, balanced delimiters, entry points, exact `MRTXFrameUniforms` field order, `[[buffer(0)]]`/`[[texture(N)]]`/`[[sampler(0|1)]]`/`[[function_constant(N)]]` alignment, zero desktop-only MSL constructs (`depth2d_ms`, `imageblock`, `raytracing::`, etc.), and zero GLSL leftovers (`gl_FragData`, `texture2D`, `varying`, etc.).
    - `pipeline.py`: end-to-end orchestrator writing `<PackID>.mclpack/` (`manifest.json`, `shaders/*.metal`, `conversion_report.json`) and optional `<PackID>.mclpack.zip`.
  - Built CLI (`studio/mclpack_convert.py`).
  - Built zero-dependency obsidian web UI (`studio/web/index.html`) and stdlib HTTP server (`studio/server.py`, Python 3.14-safe multipart upload parsing via `email.parser.BytesParser`, TTL-managed `.mclpack.zip` downloads).
  - Generated synthetic Iris/OptiFine test fixture `studio/tests/fixtures/MiniVibrant_Java.zip` (nested root, profile inheritance, `en_US.lang`, `#include "/common/tonemap.glsl"`, `composite.fsh` with `depthtex0` + `#ifdef FOG_ENABLED`, `final.fsh` with ACES tonemap + vignette, plus `gbuffers_terrain.fsh` & `shadow.fsh` deferred stubs).
  - Verified CLI conversion, `spirv-opt`, `validator.py`, 7/7 `unittest` tests, and live HTTP server smoke test (`GET /`, `GET /api/health`, `POST /api/convert`).
- **What failed or was skipped:** None.
- **Phase / progress updated?** No (`PROGRESS.md` intentionally untouched per parallel-run safety rule).

## Launch Commands

- **CLI converter:**
  ```bash
  python3 studio/mclpack_convert.py --input <path/to/pack.zip> --output <out_dir/> --zip
  ```
- **Web UI server (default `http://127.0.0.1:8787`):**
  ```bash
  python3 studio/server.py
  # or custom port:
  python3 studio/server.py --port 8787
  ```
- **Unit & integration tests:**
  ```bash
  python3 -m unittest discover -s studio/tests -v
  ```

## Verified `MRTXPackManager` Runtime Contract

Verified directly against `runtime/Sources/MetalRTX/MRTXPackManager.h`, `MRTXPackManager.mm`, `MetalRTXShaders.h`, and `MetalRTX.mm`:

- **`manifest.json`:** `id`, `name`, `author`, `version`, `format_version` (`1`), `type` (`"java_converted"`), `profiles` (object mapping profile names such as `Low`/`Medium`/`High`/`Ultra` to `{option_id: value}`), `options` (`id`, `label`, `category`, `type`: `bool|float|int|enum`, `binding`: `uniform|constant`, `slot`, `hidden`, `default`, optional `min`/`max`/`step`/`values`), `passes` (`name`, `shader_file`, `fragment_function`, `scale`, `inputs`, `output`, `pixel_format`: `rgba16f|bgra8`, `is_final`).
- **`MRTXFrameUniforms` (`[[buffer(0)]]`, 368 bytes exact):**
  - `0`: `float2 resolution`
  - `8`: `float2 invResolution`
  - `16`: `float renderScale`
  - `20`: `float frameTimeCounter`
  - `24`: `uint frameIndex`
  - `28`: `float nearPlane`
  - `32`: `float farPlane`
  - `36`: `float isReversedZ`
  - `40`: `float2 _pad0`
  - `48`: `float4 skyColor`
  - `64`: `float4 fogColor`
  - `80`: `float4x4 viewProj`
  - `144`: `float4x4 invViewProj`
  - `208`: `float4 cameraPosition`
  - `224`: `float4 sunDirection`
  - `240`: `float customParams[32]` (128 bytes; GLSL std140 uses `vec4 customParamsVec[8]` then rewrites to `customParams[k*4+c]`)
- **Texture & sampler bindings (`executePackOnCommandBuffer`):**
  - `[[texture(N)]]` binds positionally from `manifest.passes[i].inputs[N]`:
    - `colortex0` → `res.worldColor` (`texture2d<float>`)
    - `colortex1` → `res.gbufNormalWaterTex` (`texture2d<float>`, `.xyz` view normal, `.w` water mask)
    - `depthtex0` → `res.worldDepth` (`depth2d<float>`, `Depth32Float_Stencil8`)
    - `depthtex1` → `res.opaqueDepthTex` (`texture2d<float>`, `R32Float`)
    - Other names → `outputs[inputName]` (earlier pass `output` target; converter chains e.g. `composite` → `colortex0_composite` so `final` does not collide with `resolvePackInputTexture`'s hardcoded `"colortex0"`).
  - `[[sampler(0)]]` → `res.linearSampler`
  - `[[sampler(1)]]` → `res.nearestSampler`
- **Vertex entry point & stage-in:** `mrtx_fullscreen_vs` returning `FullscreenOut { float4 position [[position]]; float2 uv; }`. Fragment entry points accept `FullscreenOut in [[stage_in]]`.
- **Function constants:** `[[function_constant(slot)]]` matching `options[binding == "constant"].slot` (`bool`, `int`, `enum` as `int` index, `float`).

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `studio/__init__.py` | created | Package marker (`0.1.0`) |
| `studio/mclpack_convert.py` | created | CLI entry point |
| `studio/server.py` | created | Zero-dep stdlib HTTP server (`GET /`, `/api/health`, `/api/download/<tok>`, `POST /api/convert`) |
| `studio/converter/__init__.py` | created | Package exports |
| `studio/converter/contract.py` | created | Exact runtime contract constants & uniform map |
| `studio/converter/preprocessor.py` | created | Zip/dir inspector, recursive `#include`, cycle detection, Iris pass discovery |
| `studio/converter/properties_parser.py` | created | `shaders.properties`, `en_US.lang`, `#define`/`const` options, profile inheritance |
| `studio/converter/glsl_patcher.py` | created | Lossless GLSL 120–330 → Vulkan GLSL 450 patcher |
| `studio/converter/msl_compiler.py` | created | `glslangValidator` → `spirv-opt -O` → `spirv-cross` MSL 2.4 + post-processor |
| `studio/converter/validator.py` | created | Strict static `.mclpack` validator |
| `studio/converter/pipeline.py` | created | End-to-end conversion orchestrator & report/zip writer |
| `studio/web/index.html` | created | Offline obsidian drag-and-drop web UI |
| `studio/tests/__init__.py` | created | Test package marker |
| `studio/tests/build_fixture.py` | created | Synthetic `MiniVibrant_Java.zip` fixture generator |
| `studio/tests/fixtures/MiniVibrant_Java.zip` | created | 2,987-byte test shader pack fixture |
| `studio/tests/test_studio.py` | created | 7 unit + E2E + HTTP server tests |
| `studio/tests/out/MiniVibrant.mclpack/` | created | End-to-end verified converted pack output |
| `studio/tests/out/MiniVibrant.mclpack.zip` | created | LocalSend-ready `.mclpack.zip` archive |
| `docs/agent_logs/2026-12-23_010_gemini-helium-max_studio_converter_v01.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ python3 studio/tests/build_fixture.py && python3 studio/mclpack_convert.py --input studio/tests/fixtures/MiniVibrant_Java.zip --output studio/tests/out/ --zip && MRTX_STUDIO_QUIET=1 python3 -m unittest discover -s studio/tests -v
Wrote fixture: /home/ocean/.gemini/antigravity/worktrees/MetalRTX/studio_converter_v01/studio/tests/fixtures/MiniVibrant_Java.zip (2987 bytes)
[MetalRTX Studio v0.1] MiniVibrant Java (MiniVibrant) -> PASSED
  Output:    studio/tests/out/MiniVibrant.mclpack
  Archive:   studio/tests/out/MiniVibrant.mclpack.zip
  Profiles:  Low, Medium, High, Ultra
  Sliders:   5 mapped / 5 options total
  Passes:    2 converted, 2 deferred to v0.5, 0 failed
  spirv-opt: YES (9248 B -> 6948 B, saved 2300 B)
    [CONVERTED] composite: shaders/composite.metal (rgba16f)
    [CONVERTED] final: shaders/final.metal (bgra8)
    [DEFERRED ] gbuffers_terrain: Deferred to MetalRTX v0.5 (world/geometry/shadow pass)
    [DEFERRED ] shadow: Deferred to MetalRTX v0.5 (world/geometry/shadow pass)
test_cli_invocation (test_studio.EndToEndConversionTests.test_cli_invocation) ... ok
test_convert_minivibrant_end_to_end (test_studio.EndToEndConversionTests.test_convert_minivibrant_end_to_end) ... ok
test_validator_catches_bad_msl_and_leftovers (test_studio.EndToEndConversionTests.test_validator_catches_bad_msl_and_leftovers) ... ok
test_include_expansion_and_cycle_detection (test_studio.PreprocessorAndPropertiesTests.test_include_expansion_and_cycle_detection) ... ok
test_nested_zip_discovery_and_pass_order (test_studio.PreprocessorAndPropertiesTests.test_nested_zip_discovery_and_pass_order) ... ok
test_profile_inheritance_and_lang_labels (test_studio.PreprocessorAndPropertiesTests.test_profile_inheritance_and_lang_labels) ... ok
test_get_index_and_post_convert_and_download (test_studio.WebServerTests.test_get_index_and_post_convert_and_download) ... ok

----------------------------------------------------------------------
Ran 7 tests in 3.024s

OK
```

- `spirv-opt` ran successfully via `/usr/bin/spirv-opt`:
  - `composite`: 4,112 B → 3,324 B
  - `final`: 5,136 B → 3,624 B
  - Total: **9,248 B → 6,948 B** (saved **2,300 B**, ~25% reduction, lossless `-O`).
- Toolchain detected: `/usr/bin/glslangValidator` (`11:16.7.0`), `/usr/bin/spirv-opt` (`v2026.5`), `/usr/bin/spirv-cross` (`vulkan-sdk-1.4.370.0`).
- Live HTTP server smoke test (`python3 studio/server.py --port 18787`):
  ```text
  HEALTH: 200 {"ok": true, "studio_version": "0.1.0", "toolchain": {"glslang": "/usr/bin/glslangValidator", "spirv_opt": "/usr/bin/spirv-opt", "spirv_cross": "/usr/bin/spirv-cross", "ready": true}}
  INDEX: 200 24351 bytes
  CONVERT: PASSED pack_id= MiniVibrant zip= MiniVibrant.mclpack.zip bytes= 4563 dl= /api/download/eqAVkYd3yTI5AW5AoEUQfLPQ
  SPIRV_OPT: True {'raw_bytes': 9248, 'opt_bytes': 6948, 'saved_bytes': 2300}
  ```
- Parallel-run safety check:
  ```text
  $ git status --short
  ?? studio/
  ```
  (plus this handoff log added under `docs/agent_logs/`).

## Known v0.1 Limitations / Blockers

- **Deferred stages (MetalRTX v0.5):** `gbuffers_*`, `shadow*`, `prepare*`, `begin*`, `setup*`, `dh_*`, geometry/compute stages, and dimension overrides (`world0`/`world-1`/`world1`) are detected and explicitly logged as `"Deferred to MetalRTX v0.5"` in `conversion_report.json` instead of being silently dropped or corrupted.
- **Single color attachment per pass:** `MRTXPackManager` v0.4.3 attaches `colorAttachments[0]` only; shaders declaring multiple `DRAWBUFFERS` emit clear warnings and trim secondary MRT outputs in MSL post-processing.
- **Uniform fallbacks (documented in `studio/converter/contract.py` & `conversion_report.json`):** `gbufferProjection`/`gbufferProjectionInverse` approximate with combined `viewProj`/`invViewProj`; `gbufferModelView`/`gbufferModelViewInverse` use identity; `previousCameraPosition` mirrors `cameraPosition`; `worldTime`/`worldDay`/`sunAngle`/`rainStrength`/`wetness`/`isEyeInWater`/`blindness`/`nightVision`/`frameTime` use constant fallbacks until populated by `MetalRTX` runtime.
- **Unprovided samplers:** `colortex2`..`colortex15`, `noisetex`, and `shadow*` samplers are warned in `conversion_report.json` unless produced by an earlier converted pass; `depthtex2` aliases to `depthtex1` with a warning.
- **UV origin:** Converted passes follow Metal's top-left UV origin (`mrtx_fullscreen_vs`) so screen texture samples stay upright and aligned.
- **On-device compile verification pending:** Pond OS has no Apple `metal` compiler (`xcrun`), so generated `.metal` files are statically validated + generated via official `glslangValidator`/`spirv-opt`/`spirv-cross --msl-ios` and should be smoke-tested on iPad/iPhone inside `MetalRTX`.

## Next Step

- Test `studio/tests/out/MiniVibrant.mclpack.zip` and real lightweight Java post-process packs (via LocalSend → `Files/On My iPad/Minecraft/MetalRTX/packs/`) on-device in `MetalRTX`.
- In `MetalRTX Studio v0.2` / `v0.5`: add `MRT` multi-target pass support, `noisetex` procedural texture generation, real `worldTime`/`rainStrength`/`modelView` uniforms as runtime exposes them, and `gbuffers_*` / `shadow` pass compilation once `MetalRTX v0.5` lands.

## Commit

- **Not committed / not pushed** (strictly forbidden by parallel-run safety rule in this prompt).
