# 2026-12-23_004_gemini-helium-high_metal_postprocess_metalfx

## Metadata

- **Date:** 2026-12-23
- **Prompt number:** 004
- **Exact model / agent name:** Gemini Helium (High)
- **Task:** Phase 1+2 — Custom Metal Frame Interception + Native Shader Pass + MetalFX Spatial Upscaling + In-Game Menu (`MetalRTX v0.3`)
- **Status:** completed locally (all static checks pass; ready for `macos-15-intel` CI build and `v0.3` LiveContainer test)

## Prompt Summary / Verbatim Instructions

- High-level summary: Document the verified 14-pass A16 MCPE 26.70 frame graph from `docs/metal_frame_dump_26.70_a16.json`, build `MetalRTX.dylib` (`v0.3`) with offscreen world-pass interception (Passes 1..10), exact Pass 11 World-End / HUD-Start post-processing (Dual-Kawase Bloom, Atmospheric Distance Fog, ACES Filmic, Exposure, Vibrance, subtle Sharpen/Vignette) cached in `MTLBinaryArchive`, optional `MTLFXSpatialScaler` upscaling (`100% / 75% / 65%`), compact top-right UIKit `MRTX` menu + live FPS pill + on-demand `Dump Frame` button, update `scripts/inject_dylib.py` and `.github/workflows/build-runtime.yml` on `macos-15-intel`, update `PROGRESS.md`, and commit locally.
- Verbatim key constraints:
  - Zero Vibrant Visuals dependency.
  - Non-jailbroken iOS/iPadOS only (W^X safe, NO JIT): Obj-C swizzling + `fishhook` only.
  - Zero non-trivial C++ global constructors (lazy heap singletons / trivial globals only, as fixed in `v0.2`).
  - TBDR / memory hygiene: `MTLStorageModePrivate` with `MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead` only (no `ShaderWrite` or pixel format views so Apple lossless compression stays active). Reuse offscreen textures across frames.
  - Local `.ipa` delivery only (LocalSend → LiveContainer).
  - Shader compilation fallback writes exact Metal compiler error to `<AppSandbox>/Documents/metalrtx_error.txt`.
  - Commit message: `feat(phase1-2): custom Metal world-pass interception, bloom/fog/ACES shaders, MetalFX, and MRTX menu (v0.3)`.

## Result

- **What succeeded:**
  - Read `AGENTS.md`, `PROGRESS.md`, `docs/renderdragon_metal_map.md`, `docs/metal_frame_dump_26.70_a16.json` (parsed all 14 passes, 586 draws, Apple A16 `2360×1640`, MetalFX Spatial+Temporal supported), `docs/agent_logs/2026-12-23_003_deepseek-v4.1-flash-free_fix_static_init.md`, `runtime/Package.swift`, `.github/workflows/build-logger.yml`, and `scripts/inject_dylib.py`.
  - Updated `docs/renderdragon_metal_map.md` Sections 2 and 5 with the exact verified 14-pass A16 frame graph and Pass 1 (`Clear+Clear`) / Pass 11 (`Load+Clear`) world boundaries.
  - Created `runtime/Sources/MetalRTX/`:
    - `include/MetalRTX.h`
    - `Vendor/fishhook.{h,c}` (copied from verified Phase 0 vendor)
    - `MetalRTXShaders.h` — embedded MSL pipeline (`mrtx_fullscreen_vs`, `mrtx_bloom_extract_fs`, `mrtx_kawase_down_fs`, `mrtx_kawase_up_fs`, `mrtx_composite_fs`) with 48-byte `PostProcessUniforms`, `sRGB ↔ linear`, Dual-Kawase bloom with sky suppression, nearest-filtered depth linearization supporting both standard-Z and reversed-Z (auto-detected from Pass 1 `clearDepth`), adaptive horizon atmospheric fog, ACES Filmic tonemapping, exposure, contrast, vibrance, and edge-safe CAS-lite sharpening + subtle vignette.
    - `MetalRTXMenu.{h,mm}` — semi-transparent top-right `MRTX` pill + live `FPS` pill + floating touch-friendly settings card (`Shaders` switch, `Bloom`, `Atmospheric Fog`, `Exposure`, `Vibrance` sliders, `MetalFX Scale` `100%/75%/65%` segmented control, `Sharpen & Vignette` switch, `Dump Frame` button) persisted in `NSUserDefaults`.
    - `MetalRTX.mm` — lazy heap singletons (zero non-trivial C++ globals), `noexcept` + C++ `try/catch` + Obj-C `@try/@catch` swizzle helpers, ARC `MRTXRenderResources` object container, `MTLBinaryArchive` cache at `Library/Caches/metalrtx_cache.metallib`, `Documents/metalrtx_error.txt` safe fallback, viewport/scissor scaling & clamping on redirected encoders for `75%`/`65%` scale, optional `MTLFXSpatialScaler` with drawable usage verification + `MRTX_UpscaleOut` blit fallback, and on-demand 1-frame logger.
  - **Key architectural safeguard (important design note):** Verified MCPE's existing `MTLRenderPipelineState`s are compiled for `MTLPixelFormatBGRA8Unorm` color + `Depth32Float_Stencil8` depth/stencil. Redirecting them directly to an `RGBA16Float` `worldColor` texture would trigger a fatal Metal PSO `pixelFormat` validation crash. Therefore `v0.3` dynamically matches `worldColor` to the drawable's exact `pixelFormat` (`BGRA8Unorm`, `Private`, `RenderTarget | ShaderRead`) while keeping all working Bloom targets in `RGBA16Float`. True HDR `RGBA16Float` `worldColor` will follow via `newRenderPipelineStateWithDescriptor:` cloning in Phase 3.
  - Updated `runtime/Package.swift` (added `MetalRTX` dynamic library product while preserving `MetalRTXLogger`), `scripts/inject_dylib.py` (auto-names `build/<dylib-stem>-<version>.ipa`), and replaced `.github/workflows/build-logger.yml` with `.github/workflows/build-runtime.yml` (`macos-15-intel`, builds & uploads `MetalRTX.dylib` artifact only).
  - Updated `PROGRESS.md`: marked Phase 0 `[x]` Complete and Phase 1+2 ready for `v0.3` test.
- **What could not run natively on Pond OS:**
  - `arm64-apple-ios` compilation (`swift` / `xtool` / `iPhoneOS.sdk` not installed on Pond OS); first real compile will run on `.github/workflows/build-runtime.yml` (`macos-15-intel`).
- **Phase / progress updated?** [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `docs/renderdragon_metal_map.md` | modified | Added verified 14-pass A16 MCPE 26.70 frame graph + Pass 1/Pass 11 boundaries |
| `runtime/Package.swift` | modified | Added `MetalRTX` dynamic library product (iOS 16+, weak `MetalFX`, `@executable_path/MetalRTX.dylib`) |
| `runtime/Sources/MetalRTX/include/MetalRTX.h` | created | Public C API (`MetalRTXRequestFrameDump`) |
| `runtime/Sources/MetalRTX/Vendor/fishhook.h` | created | Vendored BSD-3 `fishhook` header |
| `runtime/Sources/MetalRTX/Vendor/fishhook.c` | created | Vendored BSD-3 `fishhook` implementation |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | created | Embedded MSL Dual-Kawase Bloom + Fog + ACES/Vibrance + Sharpen/Vignette shaders + `PostProcessUniforms` (48 B) |
| `runtime/Sources/MetalRTX/MetalRTXMenu.h` | created | Menu settings struct + lifecycle C API |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | created | Top-right `MRTX` pill, live `FPS` pill, floating settings panel, `NSUserDefaults` persistence |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | created | Frame interception, offscreen TBDR targets, `MTLBinaryArchive`, MetalFX Spatial, viewport/scissor scaling, on-demand logger |
| `scripts/inject_dylib.py` | modified | Supports `MetalRTX.dylib` & auto-names `build/<dylib-stem>-<version>.ipa` |
| `.github/workflows/build-runtime.yml` | created | Replaces `build-logger.yml`; builds `MetalRTX.dylib` on `macos-15-intel` |
| `.github/workflows/build-logger.yml` | deleted | Replaced by `build-runtime.yml` |
| `PROGRESS.md` | modified | Marked Phase 0 complete and Phase 1+2 `v0.3` ready for CI + device test |
| `docs/agent_logs/2026-12-23_004_gemini-helium-high_metal_postprocess_metalfx.md` | created | This log |

## Verification (commands + real output)

```text
$ python3 -m py_compile scripts/inject_dylib.py
py_compile: OK

$ python3 -c "import pathlib, yaml; ... assert d['jobs']['build-runtime']['runs-on'] == 'macos-15-intel' ..."
build-runtime.yml: OK (macos-15-intel, MetalRTX.dylib)

$ clang -fsyntax-only -Wall -Wextra runtime/Sources/MetalRTX/include/MetalRTX.h && \
  clang -fsyntax-only -Wall -Wextra runtime/Sources/MetalRTX/Vendor/fishhook.h && \
  clang++ -std=c++17 -fsyntax-only -Wall -Wextra runtime/Sources/MetalRTX/MetalRTXShaders.h
headers + static_assert(48B): OK

$ # Delimiter, static-init, forbidden-token, MSL, and unique mrx_ hook audit
runtime/Sources/MetalRTX/MetalRTX.mm: OK (1972 lines, {}=295, ()=1370, []=172, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXMenu.mm: OK (521 lines, {}=50, ()=176, []=207, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXShaders.h: OK (272 lines, {}=2, ()=2, []=0, bad_globals=0)
Embedded MSL: OK ({}=24, ()=190, []=48)
Unique mrx_ hook functions: 32

$ # PostProcessUniforms layout check
PostProcessUniforms layout OK (48 bytes)

$ # Host clang++ global constructor check on lazy heap singleton pattern
0
```

## Blockers / Risks

- **First `arm64-apple-ios` compile of `v0.3` awaits CI:** `.github/workflows/build-runtime.yml` on `macos-15-intel` will verify Objective-C++/ARC + `MetalFX.framework` header compilation.
- **On-device validation items for `v0.3`:**
  - Confirm `worldColor` (`BGRA8Unorm`) + Pass 11 detection run cleanly with zero flickering or black screen.
  - Confirm `clearDepth`-based standard/reversed-Z detection produces natural atmospheric fog distance curve (tune `0.0078` density constant after visual inspection if needed).
  - Confirm `MTLFXSpatialScaler` `75%`/`65%` viewport/scissor scaling matches crisp full-res HUD with zero offset.
  - Confirm `MRTX` menu placement and touch responsiveness on `iPad15,7` landscape.
- **`worldColor` HDR upgrade deferred to Phase 3:** True `RGBA16Float` world capture requires cloning MCPE's `MTLRenderPipelineState`s at creation time (`newRenderPipelineStateWithDescriptor:`).

## Next Step

1. Push `main` so `.github/workflows/build-runtime.yml` builds `MetalRTX-arm64-dylib` on `macos-15-intel`.
2. Download `MetalRTX.dylib` and run `python3 scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.3` -> `build/MetalRTX-v0.3.ipa`.
3. Transfer via **LocalSend → LiveContainer** and test visually on A16 (`iPad15,7`).

## Commit

- Commit message: `feat(phase1-2): custom Metal world-pass interception, bloom/fog/ACES shaders, MetalFX, and MRTX menu (v0.3)`
- Push status: not pushed (`git push -u origin main`)
