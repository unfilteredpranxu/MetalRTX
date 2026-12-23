# 2026-12-23_006_gemini-helium-high_mclpack_loader_and_sniffer

## Metadata

- **Date:** 2026-12-23
- **Prompt number:** 006
- **Exact model / agent name:** Gemini Helium (High)
- **Task:** `MetalRTX v0.4` — Universal Native Metal `.mclpack` Loader, Dynamic Profiles/Settings UI, Pre-Water Buffer Split (`depthtex1`/`colortex1`), & Pass-3 Uniform Sniffer
- **Status:** completed locally (all static checks & JSON validation pass; ready for `macos-15-intel` CI build and `v0.4` LiveContainer test)

## Prompt Summary / Verbatim Instructions

- Build `MetalRTX v0.4` directly on the native Metal `.mclpack` architecture (zero OpenGL/MoltenVK/Iris translation at runtime):
  1. `MRTXPackManager.{h,mm}`: scan `Documents/MetalRTX/packs/` (auto-create), parse `manifest.json` (metadata, `profiles`, typed `options` with `"uniform"`/`"constant"` bindings, ordered `passes`), async compile on background serial GCD queue with `MTLFunctionConstantValues` + `MTLBinaryArchive` caching (`Library/Caches/metalrtx_pack_<hash>.metallib`), atomic swap, safe error fallback writing `Documents/metalrtx_error.txt`, and auto-install reference native pack `MetalRTX_Cinema.mclpack` (`Low/Medium/High/Ultra`, GTAO contact shadows, `depthtex1` animated water Fresnel & ripples, bloom, fog).
  2. World buffers & uniforms (`MetalRTX.mm` + `MetalRTXShaders.h`): preserve all `v0.3.1` fixes (`quadCopyPSO`, 5-tap CAS default upscaler, optional `MTLFXSpatialScaler`, clean sRGB/linear, `MRTX · 60` pill), snapshot pre-water `opaqueDepthTex` (`depthtex1`, `R32Float`, `Private`) via fullscreen depth-copy render pass before Pass 10 (guarded for fewer passes), generate `gbufNormalWaterTex` (`colortex1`, `RGBA16Float`), pass standard `MRTXFrameUniforms` (`[[buffer(0)]]`), and execute active `.mclpack` pass graph at Pass 11 feeding into CAS/MetalFX + `quadCopyPSO`.
  3. Menu (`MetalRTXMenu.{h,mm}`): header `MetalRTX v0.4`, Shader Pack picker (`Built-in` + `.mclpack` packs + `Reload`), status line, scrollable dynamic `Profile` + manifest-driven controls persisted per-pack in `NSUserDefaults`, global controls always visible.
  4. Zero-overhead Pass-3 `RenderChunk` uniform sniffer inside `Dump Frame` (first 3 draws of Pass 3, up to 64 finite floats from bytes/CPU-readable buffers → `"renderChunkUniformSamples"` in `Documents/metal_frame_dump.json`).
  5. Update `runtime/Package.swift` and `.github/workflows/build-runtime.yml`, run static verification suite, update `PROGRESS.md`, commit locally (do NOT push).
- Strict rules enforced: non-jailbroken W^X safe, Obj-C swizzling + `fishhook` only, zero non-trivial C++ global constructors, `noexcept` + `try/catch` + `@try/@catch`, zero raw `MTLBlitCommandEncoder` drawable blits, zero ARC-banned `@property` names (`copy/new/alloc/mutableCopy` + `[A-Z]`).

## Result

- **What succeeded:**
  - Created `runtime/Sources/MetalRTX/MRTXPackManager.{h,mm}` implementing full `.mclpack` discovery, `manifest.json` parsing, `MTLFunctionConstantValues` specialization, `MTLBinaryArchive` caching, async background serial GCD compilation, atomic pack swap, error logging, per-pack `NSUserDefaults` persistence, and auto-installation of `MetalRTX_Cinema.mclpack` (`Low/Medium/High/Ultra`, 8 options, 3 native passes).
  - Updated `runtime/Sources/MetalRTX/MetalRTXShaders.h` with `MRTXFrameUniforms` (`368` B, exact 16-byte Metal alignment verified with `static_assert`), `mrtx_depth_copy_fs`, and `mrtx_gbuf_normal_water_fs` (edge-preserving finite-difference view-space normals + `depthtex0` vs `depthtex1` water/transparent mask).
  - Updated `runtime/Sources/MetalRTX/MetalRTX.mm` to allocate `opaqueDepthTex` (`R32Float`, `Private`) and `gbufNormalWaterTex` (`RGBA16Float`, `Private`), snapshot pre-water depth before Pass 10 (`worldPassIndex == 9`, with Pass 11 fallback), execute active `.mclpack` pass graphs into the existing CAS/MetalFX/`quadCopyPSO` output stage, bootstrap `MRTXPackManager` asynchronously off the `dyld` constructor thread (zero constructor I/O stall), and add the zero-overhead Pass-3 `RenderChunk` uniform sniffer (`renderChunkUniformSamples`, `schemaVersion: 2`, safe `NaN`/`Inf` → `NSNull` handling).
  - Upgraded `runtime/Sources/MetalRTX/MetalRTXMenu.{h,mm}` to `MetalRTX v0.4` with native iOS 16 `UIMenu` Shader Pack picker, `↻` Reload button, status line, scrollable dynamic Profile + manifest options UI (switching cleanly between `Built-in` and any `.mclpack`), and always-visible global controls (`Shaders`, `Render Scale`, `MetalFX Spatial (Beta)`, `Dump Frame`).
  - Updated `runtime/Package.swift` and `.github/workflows/build-runtime.yml` (`macos-15-intel`) to compile `MRTXPackManager.mm`.
  - **Self-caught critical syntax bug before commit:** caught `@R"JSON(...)"JSON` / `@R"MSL(...)"MSL` invalid Objective-C++ raw string prefixes in `MRTXPackManager.mm` and converted them to `const char *const` + `[NSString stringWithUTF8String:]`. Also matched intermediate/final pack RT pixel format directly to `cp.outputPixelFormat` so PSO and attachment formats can never mismatch.
- **Phase / progress updated?** [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MRTXPackManager.h` | created | Public Obj-C API for `.mclpack` metadata, options, compiled passes, and async manager |
| `runtime/Sources/MetalRTX/MRTXPackManager.mm` | created | Pack scanner, manifest parser, async `MTLFunctionConstantValues` + `MTLBinaryArchive` compiler, and embedded `MetalRTX_Cinema.mclpack` |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Added `MRTXFrameUniforms` (368 B), `mrtx_depth_copy_fs`, `mrtx_gbuf_normal_water_fs`, `reconstructViewPos` |
| `runtime/Sources/MetalRTX/MetalRTXMenu.h` | modified | Added `MetalRTXDeviceCallback` parameter to `MetalRTXMenuInstallWithRetry` |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | modified | `MetalRTX v0.4` header, `UIMenu` Shader Pack picker + Reload, status label, scrollable dynamic Profile & Options UI |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Pre-water `depthtex1` & `colortex1` passes, `.mclpack` pass graph execution, Pass-3 `RenderChunk` uniform sniffer, async pack bootstrap |
| `runtime/Package.swift` | modified | Added `MRTXPackManager.mm` to `MetalRTX` target |
| `.github/workflows/build-runtime.yml` | modified | Added `MRTXPackManager.mm` compile & link step |
| `PROGRESS.md` | modified | Recorded Prompt 006 `v0.4` completion and updated next step |
| `docs/agent_logs/2026-12-23_006_gemini-helium-high_mclpack_loader_and_sniffer.md` | created | This log |

## Verification (commands + real output)

```text
$ grep -rn '@R"' runtime/Sources/MetalRTX/
ZERO @R" errors: OK

$ grep -rn 'blitCommandEncoder\|copyFromTexture' runtime/Sources/MetalRTX/
runtime/Sources/MetalRTX/MetalRTX.mm:1245:    // (NEVER raw MTLBlitCommandEncoder copyFromTexture, which rotated/corrupted

$ grep -rnE '@property.*(copy|new|alloc|mutableCopy)[A-Z]' runtime/Sources/MetalRTX/
ZERO ARC-banned properties: OK

$ # build-runtime.yml YAML + source check
build-runtime.yml: OK

$ # C/C++ header syntax + MRTXFrameUniforms / PostProcessUniforms layout static_assert
PostProcessUniforms=48B, MRTXFrameUniforms=368B: OK

$ # Delimiters, static-init, JSON manifest, embedded MSL & unique hook audit
runtime/Sources/MetalRTX/MRTXPackManager.h: OK (120 lines, {}=0, ()=71, []=0, bad_globals=0)
runtime/Sources/MetalRTX/MRTXPackManager.mm: OK (1305 lines, {}=126, ()=339, []=343, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXMenu.h: OK (46 lines, {}=2, ()=9, []=0, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXMenu.mm: OK (869 lines, {}=94, ()=284, []=375, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXShaders.h: OK (366 lines, {}=3, ()=4, []=10, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTX.mm: OK (2345 lines, {}=343, ()=1534, []=244, bad_globals=0)
MetalRTX_Cinema manifest.json: OK (profiles=['Low', 'Medium', 'High', 'Ultra'], options=8, passes=3)
MSL MetalRTXShaders.h kPostProcessMSL: OK ({}=29, ()=271, []=70)
MSL MRTXPackManager.mm kRefCinemaShadersMSL: OK ({}=24, ()=211, []=57)
Unique mrx_ hooks: 32, Pass-3 sniffer key present: OK

$ # Host clang++ global constructor check
0
```

## Blockers / Risks

- **First `arm64-apple-ios` compile of `v0.4` awaits CI:** `.github/workflows/build-runtime.yml` on `macos-15-intel`.
- **On-device verification items for `v0.4`:**
  - Confirm `Documents/MetalRTX/packs/MetalRTX_Cinema.mclpack/` auto-creates cleanly inside LiveContainer app data.
  - Confirm async compile completes without hitching and switching `Built-in` ↔ `MetalRTX Cinema` and `Low / Medium / High / Ultra` works live.
  - Confirm `depthtex1` vs `depthtex0` water mask cleanly targets water/transparent geometry for Fresnel reflections & ripples (tune threshold `0.00012` if needed on A16).
  - Pull `Documents/metal_frame_dump.json` after tapping `Dump Frame` looking at opaque terrain and inspect `"renderChunkUniformSamples"` to extract `WorldViewProj` / camera / sun layout for `v0.5` real dynamic shadow maps.

## Next Step

1. Push `main` to trigger `.github/workflows/build-runtime.yml` (`macos-15-intel`) and download `MetalRTX.dylib`.
2. Run `python3 scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4` → `build/MetalRTX-v0.4.ipa`.
3. Transfer via **LocalSend → LiveContainer**, test `MetalRTX Cinema` + profiles + `75%`/`65%` CAS, and capture `Dump Frame` with Pass-3 uniform samples.

## Commit

- Commit message: `feat(v0.4): universal native Metal .mclpack loader, dynamic UI, pre-water buffers, and Pass-3 uniform sniffer`
- Push status: not pushed (`git push -u origin main`)
