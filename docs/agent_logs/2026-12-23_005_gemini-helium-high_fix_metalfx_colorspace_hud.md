# 2026-12-23_005_gemini-helium-high_fix_metalfx_colorspace_hud

## Metadata

- **Date:** 2026-12-23
- **Prompt number:** 005
- **Exact model / agent name:** Gemini Helium (High)
- **Task:** `MetalRTX v0.3.1` — Fix `75%`/`65%` MetalFX rotation/corruption, sRGB shadow crushing/red dirt, and HUD hunger-bar overlap
- **Status:** completed locally (all static checks pass; ready for `macos-15-intel` CI build and `v0.3.1` LiveContainer test)

## Prompt Summary / Verbatim Instructions

- Live A16 (`iPad15,7`, iPadOS 27.4 Beta, `2360×1640`, LiveContainer 3.8.0) test of `v0.3` succeeded at `100%` scale (`52–56 FPS`, zero crashes, working bloom/fog/sliders, crisp native HUD/hand), revealing 3 bugs to fix in `v0.3.1`:
  1. **Bug 1 (CRITICAL):** At `75%` and `65%` scale, left ~70% (`1640/2360`) split horizontally into magenta/green static + 90°-rotated world while right ~30% was unscaled upright. Fix: never use raw `MTLBlitCommandEncoder copyFromTexture:` into `CAMetalDrawable`; default `75%`/`65%` to a Metal bilinear + CAS render-pass upscaler inside `mrtx_composite_fs`; gate `MTLFXSpatialScaler` behind optional menu toggle (default OFF) copying `upscaleOut` via fullscreen render pass quad; write one-time diagnostics to `Documents/metalrtx_debug.txt` when scale != `1.0`; keep redirected world passes consistently scaled and clamped to `[0..scaledW, 0..scaledH]` with Pass 11+ untouched.
  2. **Bug 2:** Crushed black shadows, dark blood-red dirt, and neon green grass under `v0.3` ACES + linear contrast subtraction. Fix: single piecewise `srgbToLinear` input / `linearToSrgb` output; replace harsh ACES + linear contrast subtraction with soft shadow-preserving filmic tonemapper (`softFilmicTonemap`); recalibrate defaults (`Bloom=0.35`, `Fog=0.35`, `Exposure=1.05` range `0.5..1.8`, `Vibrance=0.20`, `Sharpen & Vignette=ON`).
  3. **Bug 3:** Top-right FPS pill overlapped Minecraft's hunger icons. Fix: merge into single sleek `"MRTX · 60"` pill (green ≥ 50, yellow 35–49, red < 35) positioned below the hunger bar (`safeAreaLayoutGuide.topAnchor + 48pt`, `trailingAnchor - 12pt`), add `"MetalFX Spatial (Beta)"` toggle, update header to `"MetalRTX v0.3.1"`.
- Safety constraints preserved: zero non-trivial C++ global constructors, `noexcept` + `try/catch` + `@try/@catch`, non-jailbroken Obj-C swizzling + `fishhook` only, zero Vibrant Visuals dependency, commit locally (do NOT push).

## Result

- **What succeeded:**
  - **Root cause confirmed for Bug 1:** `v0.3` called raw `MTLBlitCommandEncoder copyFromTexture:` from `Private` `upscaleOut` into `Shared` `CAMetalDrawable` (`2360×1640`, where `1640/2360 ≈ 69.5%` matched the reported ~70% split!). All raw blit calls have been completely removed from `MetalRTX.mm` (verified by grep).
  - **Root cause confirmed for Bug 2:** `v0.3` used Narkowicz ACES (which cuts dark linear values nearly in half) followed by linear-space `(mapped - 0.5) * 1.05 + 0.5` (subtracting `0.025` linearly across the image, clamping shadowed dirt to pure black and shifting red-dominant browns toward dark blood-red). Replaced with exact C1 `softFilmicTonemap` (identity on `[0..0.72]`, smooth roll-off above `0.72`, subtle AgX-like highlight desaturation) plus shadow-guarded `applyVibranceLinear`. Verified numerically: `sRGB 0.05 -> 0.052`, `0.15 -> 0.154`, `0.50 -> 0.511`, `0.75 -> 0.767`, `1.00 -> 0.941`.
  - **Bug 3 fixed in `MetalRTXMenu.{h,mm}`:** Single attributed-title pill button (`"MRTX · 60"`) pinned `48pt` below `safeAreaLayoutGuide.topAnchor`, `12pt` from trailing edge; added `"MetalFX Spatial (Beta)"` switch (default OFF); bumped header to `"MetalRTX v0.3.1"`; added one-time `NSUserDefaults` migration (`kCurrentDefaultsVer = 2`) so upgraded installs receive the recalibrated `v0.3.1` defaults immediately.
  - Added `mrtx_copy_fs` fullscreen triangle copy shader & `copyPSO`, `sampleColorCAS` linear 5-tap AMD-CAS reconstruction upscaler, `renderTargetWidth`/`Height` clamping on redirected descriptors, and deduplicated `Documents/metalrtx_debug.txt` diagnostic logging via lazy heap singleton `loggedScaleConfigs()`.
- **Phase / progress updated?** [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Added `mrtx_copy_fs`, `sampleColorCAS`, `softFilmicTonemap`, `applyVibranceLinear`; removed harsh `acesFilmic` and linear contrast subtraction; single piecewise `srgbToLinear` / `linearToSrgb`; sky-sampled fog blend |
| `runtime/Sources/MetalRTX/MetalRTXMenu.h` | modified | Added `BOOL useMetalFXSpatial` to `MetalRTXSettingsSnapshot`; updated exposure range comment `0.5 - 1.8` |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | modified | Merged `"MRTX · FPS"` pill below hunger bar (`top +48pt`, `trailing -12pt`); added `"MetalFX Spatial (Beta)"` toggle; recalibrated defaults + one-time `defaultsVersion = 2` migration; header `"MetalRTX v0.3.1"` |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Removed all raw `MTLBlitCommandEncoder` / `copyFromTexture:` calls; added `copyPSO`; default CAS upscaler at `75%`/`65%`; optional `MTLFXSpatialScaler` behind toggle with fullscreen copy pass; `renderTargetWidth`/`Height` scaling; deduplicated `Documents/metalrtx_debug.txt` logger; bumped log banner to `v0.3.1` |
| `PROGRESS.md` | modified | Recorded `v0.3` A16 test result and Prompt 005 `v0.3.1` fixes; updated next step |
| `docs/agent_logs/2026-12-23_005_gemini-helium-high_fix_metalfx_colorspace_hud.md` | created | This log |

## Verification (commands + real output)

```text
$ grep -n "blitCommandEncoder\|copyFromTexture" runtime/Sources/MetalRTX/MetalRTX.mm
1024:    // (NEVER raw MTLBlitCommandEncoder copyFromTexture, which rotated/corrupted
(comment only — ZERO executable raw blits remain)

$ clang -fsyntax-only -Wall -Wextra runtime/Sources/MetalRTX/include/MetalRTX.h && \
  clang -fsyntax-only -Wall -Wextra runtime/Sources/MetalRTX/Vendor/fishhook.h && \
  clang++ -std=c++17 -fsyntax-only -Wall -Wextra runtime/Sources/MetalRTX/MetalRTXShaders.h
headers + static_assert(48B): OK

$ # Delimiter, static-init, forbidden-token, MSL, hook, and menu audit
runtime/Sources/MetalRTX/MetalRTX.mm: OK (2024 lines, {}=299, ()=1399, []=175, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXMenu.mm: OK (539 lines, {}=57, ()=192, []=199, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXShaders.h: OK (307 lines, {}=2, ()=2, []=0, bad_globals=0)
Embedded MSL: OK ({}=26, ()=216, []=54)
Unique mrx_ hook functions: 32
Menu checks: OK (v0.3.1, merged pill, y=48pt, MetalFX toggle)

$ # PostProcessUniforms struct alignment
PostProcessUniforms layout OK (48 bytes)

$ # Host clang++ global constructor check on lazy heap singleton pattern
0

$ # softFilmicTonemap math sanity check (exposure=1.05)
  sRGB in=0.05 -> lin=0.0039 -> out sRGB=0.052 (delta=+0.002)
  sRGB in=0.15 -> lin=0.0196 -> out sRGB=0.154 (delta=+0.004)
  sRGB in=0.25 -> lin=0.0509 -> out sRGB=0.256 (delta=+0.006)
  sRGB in=0.50 -> lin=0.2140 -> out sRGB=0.511 (delta=+0.011)
  sRGB in=0.75 -> lin=0.5225 -> out sRGB=0.767 (delta=+0.017)
  sRGB in=1.00 -> lin=1.0000 -> out sRGB=0.941 (delta=-0.059)
```

## Blockers / Risks

- **First `arm64-apple-ios` compile of `v0.3.1` awaits CI:** `.github/workflows/build-runtime.yml` on `macos-15-intel`.
- **On-device verification items for `v0.3.1`:**
  - Verify `75%` and `65%` scale with default CAS upscaler render upright, crisp, and corruption-free with improved FPS on A16.
  - Verify toggling **MetalFX Spatial (Beta)** ON uses fullscreen copy pass cleanly (check `Documents/metalrtx_debug.txt` for exact dimensions/format and note whether iPadOS 27.4 Beta's scaler itself still corrupts or works cleanly without raw blit).
  - Verify shadow detail, dirt brown tone, grass saturation, and sky-matched fog blend look natural side-by-side with **Shaders OFF**.
  - Verify `"MRTX · FPS"` pill clears hunger drumsticks completely on `iPad15,7` landscape.

## Next Step

1. Push `main` so `.github/workflows/build-runtime.yml` builds `MetalRTX-arm64-dylib` (`v0.3.1`) on `macos-15-intel`.
2. Download `MetalRTX.dylib` and run `python3 scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.3.1` -> `build/MetalRTX-v0.3.1.ipa`.
3. Transfer via **LocalSend → LiveContainer** and test all 3 fixes on A16 (`iPad15,7`).

## Commit

- Commit message: `fix(v0.3.1): replace raw blit with CAS/fullscreen copy, fix linear sRGB tonemap, merge MRTX FPS pill`
- Push status: not pushed (`git push -u origin main`)
