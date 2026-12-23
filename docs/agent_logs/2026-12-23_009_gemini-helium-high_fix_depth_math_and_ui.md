# Agent Log 009 — `MetalRTX v0.4.3`: Depth Math (`near = 0.025`), Pass-3 `ViewProj`, `Cinema v2.1.0` & UI Height Fixes

- **Date:** 2026-12-23
- **Prompt:** Prompt 009 (`MetalRTX v0.4.3`)
- **Exact Model:** Gemini Helium (High)
- **Base Commit:** `7b711b8` (`main`)
- **Parallel Safety:** Touched ONLY `runtime/Sources/MetalRTX/*`, `PROGRESS.md`, and this log; `studio/` was untouched and unstaged.

## Prompt Summary

Based on real iPad A16 (`v0.4.2`) testing (54–60 FPS, sleek zero-blur UI, inline pack picker, 5.5–13.2 ms cached profile switches, working god rays) and the `Pass 3` vertex `buffer(0)` dump revealing RenderDragon standard-Z `[0, 1]` with `near = 0.025` and `ViewProj` at `buf[44..59]` (`col3.w - col3.z = 0.02477`):
1. Fix runtime `nearPlane = 0.025f`, `farPlane = 512.0f`, and Pass-3 matrix capture at `buf[44..59]` (plus camera rotation basis rows `buf[12..14]`, `buf[16..18]`, `buf[20..22]`) with fallback perspective matrix and monotonic `frameTimeCounter`.
2. Upgrade bundled `MetalRTX_Cinema` → `v2.1.0`: replace `0.9995` sky mask with `0.999995`, linearize depth via `near / max(1.0 - d, 1e-6)`, fix water detection/distance fade, add SSAO grazing-angle normal bias (`max(0.05, 0.02 * linearZ)`) + smooth `rangeCheck`, tighten god-ray radial falloff, and enforce exact zero fog when `fogDensity == 0.00`.
3. Update UI version literal/badge to `"MetalRTX v0.4.3"`, remove `Performance` tab empty gap, and prevent `Shaders` tab bottom slider/thumb clipping.

## Files Changed

- `runtime/Sources/MetalRTX/MetalRTX.mm` — Set `nearPlane = 0.025f`, `farPlane = 512.0f` in `encodeGbufNormalWater`, `executePackOnCommandBuffer`, and `executePostProcessOnCommandBuffer`; rewrote `tryCapturePass3LiveMatrices` to read `ViewProj` from `buf[44..59]` (checking finiteness, `|det| > 1e-8`, and `col3.w - col3.z` near signature or `[38..39]`/`[42..43]` dims) and capture basis rows `buf[12..14]`, `buf[16..18]`, `buf[20..22]` into `ActiveWorldFrame.liveCamBasis`; updated init log to `[MetalRTX v0.4.3]`.
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` — Updated `mrtx_gbuf_normal_water_fs` water mask to use linear depth gap (`zOpaque - zC > 0.04`) matching `near = 0.025`.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` — Updated version comment to `v0.4.3`.
- `runtime/Sources/MetalRTX/MRTXPackManager.mm` — Bumped bundled `MetalRTX_Cinema` to `2.1.0` (auto-upgrades existing `2.0.0` installs); added `constant float kSkyDepthThreshold = 0.999995;` and replaced all `0.9995` checks (`0` remaining); updated `linearDepth` to `clamp(safeNear / max(1.0 - nd, 1e-6), safeNear, safeFar)`; replaced dual-path chroma water with guarded depth-split detection (`nd0 < kSkyDepthThreshold`) and `smoothstep(220.0, 28.0, viewZ)` distance fade; added SSAO `bias = max(0.05, 0.02 * viewZ)` and smooth `rangeCheck`; tightened god-ray radial mask (`exp(-pow(max(sunDist * 3.6, 0.0), 2.1))`, `deltaUV *= 0.68`, `decay *= 0.87`); enforced zero fog skip when `fogDensity <= 0.0005`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` — Updated doc comment to `v0.4.3`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` — Updated `kMRTXVersionBanner` / `kMRTXVersionBadge` to `"MetalRTX v0.4.3"` / `"v0.4.3"`; dynamically deactivated `scrollHeightConstraint` on `Performance` tab with immediate `layoutIfNeeded` so the tab wraps tightly with zero empty gap; tuned slider row height (`21pt` track, `6pt` stack spacing, `14pt` bottom `contentLayoutGuide` inset, dynamic `scrollHeightConstraint` up to `310pt` / `308pt` for 6 sliders) so the bottom slider and thumb render unclipped.
- `PROGRESS.md` — Recorded `v0.4.2` live test findings, completed `v0.4.3` checklist, and updated next step.

## Verification Output

- **Python static audit:** `0` errors
  - Exact `"MetalRTX v0.4.3"` literal present in `MetalRTXMenu.mm`.
  - `grep 0.9995` in `MRTXPackManager.mm`: **0** matches (`kSkyDepthThreshold = 0.999995` used in 7 places).
  - `0.025f` and `tmp[44]` present in `MetalRTX.mm`.
  - Zero `showsMenuAsPrimaryAction`, `UIAlertController`, `UIMenu`, `UIAction`, `UIVisualEffectView`, `UIBlurEffect`, `contentEdgeInsets`, bare `typeof(`, ARC-banned `@property` names, or raw drawable blits.
  - Balanced delimiters across all 6 runtime files and both embedded MSL blocks; `32` unique `mrx_` hooks.
  - `MetalRTX_Cinema` manifest `v=2.1.0`, `10` options, `4` passes.
- **Depth/SSAO math check (`near = 0.025`):**
  - `dist=1.0m`: `d=0.975000`, `sky=False`, `linZ=1.00`, `ssaoBias=0.050`
  - `dist=10.0m`: `d=0.997500`, `sky=False`, `linZ=10.00`, `ssaoBias=0.200`
  - `dist=50.0m`: `d=0.999500`, `sky=False`, `linZ=50.00`, `ssaoBias=1.000`
  - `dist=200.0m`: `d=0.999875`, `sky=False`, `linZ=200.00`, `ssaoBias=4.000`
  - `dist=500.0m`: `d=0.999950`, `sky=False`, `linZ=500.00`, `ssaoBias=10.000`
- **Host `clang++` checks:**
  - `MetalRTXShaders.h` C++17 `-fsyntax-only`: **OK**.
  - Zero dynamic global constructors check (`clang++ -O2 -S`): **OK**.

## Blockers

- Host Pond OS lacks `swift`, `xtool`, and `iPhoneOS.sdk`; full `arm64-apple-ios` compilation awaits `.github/workflows/build-runtime.yml` on `macos-15-intel`.

## Next Step

1. Push `main` (`git push origin main`) to trigger `.github/workflows/build-runtime.yml` (`macos-15-intel`).
2. Download `MetalRTX.dylib` and run:
   `~/mc_re/venv/bin/python scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.3`
3. Transfer `build/MetalRTX-v0.4.3.ipa` via **LocalSend → LiveContainer** and verify ocean/sky strips, sand SSAO, god-ray focus, zero-fog clarity, `Performance` tab height, and bottom slider visibility on A16.
