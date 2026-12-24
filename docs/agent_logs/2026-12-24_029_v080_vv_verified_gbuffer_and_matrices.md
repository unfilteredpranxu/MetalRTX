# Agent Log 029 — MetalRTX v0.8.0: Verified VV G-Buffer Decoder, `_Global` Matrix Lock, Safe Pass Skip & `[GEOM_RUNTIME_CHECK]`

- **Date:** 2026-12-24
- **Model:** Gemini Helium (XHigh)
- **Branch / Worktree:** `metalrtx_v08_upgrade` (base commit `75fd7d2`, `/home/ocean/.gemini/antigravity/worktrees/MetalRTX/metalrtx_v08_upgrade`; `main` stays at `75fd7d2` in `/home/ocean/MetalRTX` until fast-forwarded)
- **Result:** Complete & locally committed (not pushed; Pond OS lacks `swift`/`xtool`/`xcrun` for ARM64 iOS `.dylib` compilation)

## Prompt Summary

Implement **`MetalRTX v0.8.0` (Hero Pack: `SEUS-Renewed-v1.0.1`)** strictly grounded in `/home/ocean/re_work/METALRTX_V2_RE_SPEC.md` (and read-only `/home/ocean/re_work/extracted_specs/key_materials_summary.json`), keeping `studio/` and `[Standard]` mode untouched and preserving exact uniform ABIs (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256`):
1. Exact verified `decodeVVGBuffer` / `decodeOctahedralNormal` in `mrtx_vv_gbuffer_bridge_frag` (`C1` unlit albedo + metalness/subsurface, `C2` octahedral world→view normal + motionUV, `C0` roughness/emissive/RGBM `blockLightRGB`/`skyLight`).
2. Exact `_Global` byte-offset extractors (`P06` `0x1c0/0x200/0x250/0x290/0x2d0/0x310/0x350` + fragment `0x000/0x010`, `75.0°` gameplay lock rejecting `121°`/UI/ortho; `DirectionalLightingPass` `0x160/0x5e0/0x800` captured **before** skipping its draw).
3. Safe signature-based redundant-pass skip (`Skip Redundant VV` toggle, default `NO`) enforcing **Critical Override #1** (NEVER skip `P42`/`P43` water or `P71–P73` UI/HUD/atlas) and **Critical Override #2** (RGBM `C0.yz` `blockLightRGB` + `DirectionalLightingPass` `0x160`/`0x800` capture before skip).
4. 1-shot `MTLDevice newRenderPipelineStateWithDescriptor:` + frame-60 `[GEOM_RUNTIME_CHECK]` hook recording `MTLVertexDescriptor` strides/offsets, ring-buffer offsets, and live `P06–P73` pass indices.
5. Version bump `v0.7.4 → v0.8.0`, ABI + verbatim host C++17 unit tests + static audit, `PROGRESS.md` update, this log, and local commit (no push).

## Verified Spec Citations Used

- `/home/ocean/re_work/METALRTX_V2_RE_SPEC.md`:
  - §1.1 `RenderChunkPrepass :: GeometryPrepass` (`P06`, `928B`): `0x000` `LightDiffuseColorAndIlluminance`, `0x010` `LightWorldSpaceDirection`, `0x1c0` `u_viewProj`, `0x200` `u_invProj`, `0x250` `u_view`, `0x290` `u_proj`, `0x2d0` `u_invViewProj`, `0x310` `u_invView`, `0x350` `u_prevViewProj`.
  - §1.4 `DeferredMixedResolutionLightingPrepass :: DirectionalLightingPass` (`2512B`): `0x0d0` `DirectionalLightSourceDiffuseColorAndIlluminance`, `0x160` `CascadesShadowProj[8]`, `0x4d0` `u_view`, `0x5a0` `DirectionalLightSourceWorldSpaceDirection`, `0x5e0` `CascadesShadowInvProj[8]`, `0x800` `DirectionalLightSourceShadowDirection`, `0x890` `u_proj`.
  - §1.5 Gameplay projection lock: `proj[1][1] > 1.0 && proj[1][1] < 2.0` (`75.0°`, `1.3032`, `0.9056`, `-1.0010`, `-0.1001`).
  - §2 Verified `VVGBufferDecoded`, `decodeOctahedralNormal`, and `decodeVVGBuffer` MSL formulas (checked `fast::clamp` exists in Apple MSL spec).
  - §3 Pass-matching table (with Critical Overrides #1 & #2 protecting `P42`/`P43` water and capturing `0x160`/`0x800` before skipping `DirectionalLightingPass` draws).
  - §5 "Needs 1-Shot Runtime Check" items (`MTLVertexDescriptor` strides/offsets, ring-buffer offsets, live `P06–P73` pass indices).
- Read-only cross-checks:
  - `/home/ocean/re_work/extracted_specs/key_materials_summary.json`: confirmed `DirectionalLightingPass` outputs 2 color attachments (`bgfx_FragData0/1`, no depth), `DiscreteIndirectCombinedLightingPass` outputs 3 attachments, `WaterPrepass :: DoWaterSurfaceBuffer` outputs 3 MRT (`uint4, float4, float4`), `WaterPrepass :: DepthAndNormal` outputs 1 `float4` + depth, `RTXPostFX.Bloom` / `ToneMapping` single `float4`.
  - `SEUS-Renewed-v1.0.1` sources (`/home/ocean/Downloads/SEUS-Renewed-v1.0.1.zip`): confirmed `Common.inc:16` `EncodeNormal` / `DecodeNormal` uses **spheremap** encoding on `viewNormal` (`p = sqrt(z*8+8); xy/p + 0.5`), and `composite2.fsh:420-437` defines `matID` (`0=sky, 1=land, 2=grass/foliage, 3=leaves, 5=entityPlayer, 6=water`) — explaining why our VV-only `normalEncodingMode = 3` (`mrtxEncodeSEUSSpheremap`) gives `SEUS-Renewed` exact round-tripped normals without touching `studio/` or `photon-src` (`octahedral`).

## Files Changed (6 runtime files + `PROGRESS.md` + log; `studio/` untouched)

- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`+178/-89` lines, version `v0.8.0`):
  - Added `mrtxEncodeSEUSSpheremap`, verbatim `VVGBufferDecoded`, `decodeOctahedralNormal`, and `decodeVVGBuffer`.
  - Upgraded `mrtx_vv_gbuffer_bridge_frag` to exact integer `.read()` reads on `C0` (`RGBA16Uint`), `C1` (`RGBA8Unorm`), `C2` (`RGBA16Float`), `vvMCEntity [[texture(6)]]` (`R8Uint`), exact column-major `constant float4x4 &u_view [[buffer(1)]]`, and `constant float4 &bridgeMeta [[buffer(2)]]` (`x=expGain, y=hasC1, z=hasC0, w=hasMCEntity`).
  - Replaced old `v0.7.4` post-lit HDR approximations with exact unlit `g.albedo` (`o0`), exact RGBM `blockLight` / `skyLight` / `emissive` (`o1`), exact `worldNormal`/`viewNormal` (`o2`, fixing the old `v0.7.4` transpose bug on `mvRows`!), and exact `smoothness` / `metallic` (or water `skyLight`) / `mc_Entity` `(matId + 0.1)/255.0` (`o3`).
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` (`+2/-1`) & `MetalRTXMenu.mm` (`+31/-5`):
  - Added `BOOL skipRedundantVVPasses;` (default `NO`, `com.metalrtx.skipRedundantVVPasses`, 17 struct fields matching all 3 initializers), `Skip Redundant VV` switch in Performance tab, reset support, bumped to `v0.8.0`.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` (`+1/-1`) & `MRTXPackManager.mm` (`+2/-2`):
  - Bumped version comments/default banner to `v0.8.0`.
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`+1532` net across edits):
  - Added `kP06Off*` / `kDirLightOff*` verified constants, `vvMCEntityZeroTex` (`1×1 R8Uint`), `VVPassClass` / `VVPassDescSig` / `vvLabelContainsCI` / `classifyVVPass` / `isVVPassSkippable` / `isJavaPackReadyForVVSkip`.
  - Added `tryExtractVVGameplayProj` (`proj[1][1] ∈ (1.0, 2.0)`, FOV `[50°..110°]`), `isValidColMajorView3x3` (allows identity when looking along `-Z`), `tryExtractVVGlobalP06`, `decomposeOrthoShadowVP`, and `tryExtractVVDirectionalLightingPass`.
  - Upgraded `inspectVVUniformBytes` (removed 512 B truncation before exact `_Global` extraction), hooked `P06` fragment buffers & `DirLight` `setFragmentBufferOffset`, preserved legacy fallback scanner only when exact extractors don't lock, and locked verified `u_proj`/`u_view` against overwrite by `121°`/UI/ortho matrices.
  - Added `vvShouldSkipDraw` fast path (atomic `vvSkipArmed()`) in all 6 `mrx_draw*` hooks, keeping `setFragmentBuffer*` / `setFragmentTexture*` active on `DirectionalLightingPass` so `0x160`/`0x5e0`/`0x800` + `shadowtex0` are captured **before** skipping draws, with `encoder.label` safeguard and `vvSkippedPasses` decrement if un-skipped.
  - Refreshed `MRTX_VVPostWaterDepthCopy` inside `vvMaybeRunOnP71End()` so `depthtex0` always captures final `P42`/`P43` post-water depth.
  - Swizzled `MTLDevice newRenderPipelineStateWithDescriptor:error:` & `newRenderPipelineStateWithDescriptor:options:reflection:error:` (fixed `MTLAutoreleasedRenderPipelineReflection *` exact double-pointer signature!) and emits one-shot `[GEOM_RUNTIME_CHECK frame=60]` into `metalrtx_session_log.txt`.
  - Updated `encodeVVGBufferBridge`, `populateFrameAndExtendedUniforms` (preferring `u_view` `0x250`, `liveShadowDir`/`liveLightDir`), VV-only `SEUS-Renewed` `normalEncodingMode = 3`, `[UNIFORMS_FULL]`, and `[VV_BRIDGE_STATS]` (`o0..o3`).
  - Bumped all version strings/banners to `v0.8.0`.
- `PROGRESS.md`: updated active phase, last updated, added Prompt 030 checklist, updated Exact Next Step.

## Issues Caught & Fixed During Verification

1. **Old `v0.7.4` `mvRows` transpose bug:** `encodeVVGBufferBridge` previously packed columns of column-major `eu.gbufferModelView` as rows, applying `mv^-1` instead of `u_view`. Fixed by passing exact column-major `float4x4 u_view` at `[[buffer(1)]]`.
2. **Old `v0.7.4` 512 B truncation bug:** `inspectVVUniformBytes` truncated reads to `128` floats (`512 B`), which couldn't reach `u_view` (`0x250`), `u_proj` (`0x290`), `u_prevViewProj` (`0x350`), or `DirectionalLightingPass` `0x800`. Fixed by passing full `byteLen` to exact `_Global` extractors.
3. **`-Wunused-const-variable` under `-Werror`:** Removed/commented 10 unused reference-only constants (`kDirLightOff*` and `kMCEntity*`) caught by `clang++ -std=c++17 -Wall -Wextra -Werror`.
4. **`MTLAutoreleasedRenderPipelineReflection *` signature:** Caught before commit that `MTLAutoreleasedRenderPipelineReflection` already typedefs `__autoreleasing MTLRenderPipelineReflection *`, avoiding an accidental triple pointer in `mrx_newRenderPipelineStateOpts`.

## Verification Output

- **ABI Check (`clang++ -std=c++17 -Wall -Wextra -Werror`):**
  `ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256`
- **8-Part Verbatim Host C++17 Unit Tests (`clang++ -std=c++17 -Wall -Wextra -Werror`):**
  - `[1/8] decodeOctahedralNormal & decodeVVGBuffer: PASS`
  - `[2/8] Exact _Global P06 0x290 75.0 deg lock vs 121 deg/UI reject: PASS`
  - `[3/8] DirectionalLightingPass 0x160 shadow + 0x800 dir extraction: PASS`
  - `[4/8] Signature pass classification & skip safety (P42/P43/P71-P73 preserved): PASS`
  - `[5/8] Legacy Projection (StdZ/RevZ) + ModelView + cubemap reject: PASS`
  - `[6/8] Cubemap-shift carry-forward (30 frames + recover): PASS`
  - `[7/8] Adaptive exposure & continuous shoulder (day=8.08537x bright=1x): PASS`
  - `[8/8] SEUS-Renewed spheremap round-trip & ortho shadow fallback: PASS`
  - **`ALL 8/8 UNIT TESTS PASSED`**
- **Static Audit (all 6 runtime files, re-checked `MetalRTX.mm` after final signature fix):**
  - `MetalRTXSettingsSnapshot fields=17 init_items=17 (all 3 match)`
  - `MetalRTX.mm post-edit check: OK`
  - `STATIC AUDIT: PASSED (0 errors across 6 runtime files, studio/ diff empty)`
  - Zero stale `v0.7.4`/`v0.7.3`/`v0.7.2`/`v0.7.1`/`v0.7.0`, balanced delimiters incl. embedded MSL, zero ARC-banned `@property`, zero bare `typeof(`, zero forbidden tokens (`Dobby`/`MSHookFunction`/`CydiaSubstrate`), zero non-trivial global C++ ctors.

## Blockers

- **Pond OS toolchain:** `swift`, `xtool`, and `xcrun`/`iPhoneOS.sdk` are not installed on Pond OS, so `arm64-apple-ios` `.dylib` compilation and Apple Metal compilation of updated `MetalRTXShaders.h` must run in GitHub Actions (`.github/workflows/build-runtime.yml`, `macos-15-intel`).
- **Worktree branch:** Session runs in worktree `/home/ocean/.gemini/antigravity/worktrees/MetalRTX/metalrtx_v08_upgrade` on branch `metalrtx_v08_upgrade` (branched from `main` @ `75fd7d2`). Committed locally without pushing or mutating `/home/ocean/MetalRTX`. Fast-forward with `git -C /home/ocean/MetalRTX merge --ff-only metalrtx_v08_upgrade`.

## Exact Next Step

1. Merge locally (`git -C /home/ocean/MetalRTX merge --ff-only metalrtx_v08_upgrade`) and push `main` when ready so CI builds `MetalRTX.dylib` **`v0.8.0`** on `macos-15-intel`.
2. Inject `build/MetalRTX-v0.8.0.ipa` via `scripts/inject_dylib.py` and test `SEUS-Renewed-v1.0.1` (+ other 4 packs) in `[VV Active]` mode via LocalSend → LiveContainer with `Skip Redundant VV` **OFF** first, then **ON**.
3. Inspect `metalrtx_session_log.txt` for `[GEOM_RUNTIME_CHECK frame=60]`, `projSrc=P06_*@0x290 fov=75.0 projFallback=0`, `vvShadowMatLive=1 shadowSrc=DirLight@0x160`, `[VV_BRIDGE_STATS]` (`o0..o3`), and `waterPreserved` (`p42`/`p43`).
