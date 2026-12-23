# Agent Log 008 — `MetalRTX v0.4.2`: Universal Sideload IPA, Lightweight UI, Inline Picker & `MetalRTX_Cinema v2.0.0`

- **Date:** 2026-12-23
- **Prompt:** Prompt 008 (`MetalRTX v0.4.2`)
- **Exact Model:** Gemini Helium (XHigh)
- **Base Commit:** `d2f6c61` (`main`)

## Prompt Summary

Deliver `MetalRTX v0.4.2` as one complete local commit covering:
1. Universal LiveContainer + standalone sideloader (`AltStore`, `SideStore`, `Sideloadly`, `iLoader`, `ESign`) IPA compatibility in `scripts/inject_dylib.py`, `runtime/Package.swift`, and `.github/workflows/build-runtime.yml`.
2. Sleek, zero-blur UIKit menu with a draggable `MRTX · FPS` pill, plain-`UIButton` inline collapsible pack picker (zero `UIMenu`, `showsMenuAsPrimaryAction`, `UIAlertController`, `UIVisualEffectView`), live status footer, and `Shaders` | `Performance` tabs (`MetalRTXMenu.{h,mm}`).
3. Auto-upgrade bundled `MetalRTX_Cinema.mclpack` to `v2.0.0` and auto-enable it by default on first `v0.4.2` launch (`MRTXPackManager.{h,mm}`).
4. Guaranteed live `frameTimeCounter` (stagnancy fallback to `fmod(CACurrentMediaTime(), 3600.0)`) and flexible Pass-3 matrix check (`[38..39]` or `[42..43]`) with 70° vertical FOV Metal `[0,1]` perspective fallback (`MetalRTX.mm`).
5. Upgrade `MetalRTX_Cinema` to pure native Metal v2.0.0 shaders (4-tap closer-derivative normals, interleaved-gradient-noise rotated-kernel SSAO, warm/cool BSL split lighting, dual-path animated reflective water, Rayleigh/Mie sky & radial god rays, atmospheric haze, bloom, lifted-toe `cinemaACES`, NaN-safe output).

## Files Changed

- `scripts/inject_dylib.py` — Places dylib at `Payload/<App>.app/Frameworks/MetalRTX.dylib` (`0o755`), patches `LC_ID_DYLIB` and injects a single `LC_LOAD_DYLIB` (`@executable_path/Frameworks/MetalRTX.dylib`), strips legacy root dylib & duplicate load commands, strips stale `LC_CODE_SIGNATURE` on modified Mach-Os without disturbing third-party tweaks, enables `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` in `Info.plist` (preserving XML/binary format), and runs post-injection self-check.
- `runtime/Package.swift` — Updated `MetalRTX` linker `-install_name` to `@executable_path/Frameworks/MetalRTX.dylib`.
- `.github/workflows/build-runtime.yml` — Updated `-install_name` to `@executable_path/Frameworks/MetalRTX.dylib`.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` — Added `MRTXPackManagerLogDebug`, `MRTXPackOption.hidden`, and `-resetActivePackDefaultsWithDevice:`.
- `runtime/Sources/MetalRTX/MRTXPackManager.mm` — Upgraded bundled `MetalRTX_Cinema.mclpack` to `v2.0.0` (4 profiles, 4 passes, 3 function constants, 6 visible sliders + 4 hidden profile params), semver upgrade/override reset, one-time `v0.4.2` auto-default selection, `MTLBinaryArchive` fallback, debug logging to `Documents/metalrtx_debug.txt`. Fixed view-space normal cross product (`cross(dY, dX)` → `cross(dX, dY)`) and water `viewDir` Z sign (`-1.6` → `+1.6`).
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` — Updated header comment for `v0.4.2` while preserving C API compatibility.
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` — Full lightweight UI redesign: draggable `MRTX · FPS` capsule pill (emerald `>=50`, amber `30–49`, coral `<30`, safe-area clamped), obsidian `292pt` panel (zero blur views), `MetalRTX` + `v0.4.2` badge + exact `"MetalRTX v0.4.2"` literal, master `Shaders` switch, plain-`UIButton` inline collapsible pack picker + `↻` reload + 1-line status footer, `Shaders` | `Performance` tabs (profile buttons, hidden-filtered slider rows with mono value pills, `Render Scale`, `MetalFX Spatial`, `Reset Defaults`, `Dump Frame`).
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` — Fixed matching right-handed view-space normal sign in `mrtx_gbuf_normal_water_fs` (`cross(dX, dY)` and sky normal `(0, 0, -1)`).
- `runtime/Sources/MetalRTX/MetalRTX.mm` — Added `makePerspectiveMatrix4x4` (Metal `[0,1]`, standard & reversed Z), `resolveGuaranteedFrameTime` (stagnancy detector + `fmod(CACurrentMediaTime(), 3600.0)` fallback), flexible Pass-3 `[38..39]` / `[42..43]` check (trusting `tmp[43]` time only when `[38..39]` matched), `farPlane = 512.0f`, `MRTXPackManagerLogDebug` forwarding inside `writeErrorLogAsync`, and `[MetalRTX v0.4.2]` init log.
- `PROGRESS.md` — Recorded `v0.4.1` test findings (`2ca2cd59.json`), completed `v0.4.2` checklist, and updated next step.

## Verification Output

1. **Static Audit (`python3`):**
   - Zero `showsMenuAsPrimaryAction`, `UIAlertController`, `UIMenu`, `UIAction`, `UIVisualEffectView`, `UIBlurEffect`, `rebuildPackPickerMenu`, `onPackPickerFallbackTapped`, `.menu =` in `MetalRTXMenu.mm`.
   - Zero bare `typeof(`, zero `contentEdgeInsets`, zero `@R"`, zero ARC-banned `@property` names (`copy*`/`new*`/`alloc*`/`mutableCopy*`), zero `blitCommandEncoder`/`copyFromTexture:`, zero hardcoded `/var/`/`/home/`/`/Users/` paths, zero non-trivial C++ global containers/mutexes, zero non-const ObjC global object literals.
   - Exact `"MetalRTX v0.4.2"` literal present in `MetalRTXMenu.mm`.
   - `32` unique `mrx_` hook definitions.
   - `MetalRTX_Cinema` `manifest.json` valid: `name=MetalRTX Cinema`, `v=2.0.0`, `profiles=['Low', 'Medium', 'High', 'Ultra']`, `10` options (`6` visible, `4` hidden), `4` passes, single `is_final` pass, all texture/buffer/sampler/function-constant/customParams indices verified (`[0, 1, 2, 3, 4, 5, 6]`).
   - Both `kRefCinemaShadersMSL` and `kPostProcessMSL` balanced (`cross(dX, dY)` count `2` in each), `<cmath>` included in `MetalRTX.mm`.
   - Note: initial regex check flagged declaration `float customParams[32];` and function `std::string fromNSString(`; re-run targeting `.customParams[n]` and variable declarations returned `RESULT: 0 errors`.
2. **Host `clang++` Checks:**
   - `MetalRTXShaders.h` syntax check (`-std=c++17 -fsyntax-only`): **OK**.
   - C++ vs MSL `MRTXFrameUniforms` field-by-field `offsetof`/`sizeof` `static_assert` (`368 B`, `PostProcessUniforms = 48 B`): **OK**.
   - `makePerspectiveMatrix4x4` + `invertMatrix4x4` test: `rev=0 nearNDC=-0.00000 farNDC=1.00000 maxInvErr=1.19e-07`, `rev=1 nearNDC=1.00000 farNDC=0.00000 maxInvErr=1.19e-07`: **OK**.
   - Zero dynamic global constructors check (`clang++ -O2 -S`, checking `GLOBAL__sub_I`/`.init_array`): **OK**.
3. **Injector Check (`py_compile` + `~/mc_re/venv/bin/python`, `lief 1.0.0-d05b3499b`):**
   - `python3 -m py_compile scripts/inject_dylib.py`: **OK**.
   - Synthetic IPA end-to-end tests with legacy root `MetalRTX.dylib` + duplicate `@executable_path/MetalRTX.dylib` load commands for both **XML** and **binary** `Info.plist`: **PASS** (`Frameworks/MetalRTX.dylib` at `0o755`, legacy root dylib removed, single `LC_LOAD_DYLIB` & `LC_ID_DYLIB` == `@executable_path/Frameworks/MetalRTX.dylib`, `LC_CODE_SIGNATURE` stripped from both Mach-Os, `UIFileSharingEnabled=True`, `LSSupportsOpeningDocumentsInPlace=True`).

## Blockers

- Host Pond OS lacks `swift`, `xtool`, and `iPhoneOS.sdk`; full `arm64-apple-ios` compilation of `MetalRTX v0.4.2` awaits `.github/workflows/build-runtime.yml` on `macos-15-intel`.
- System `/usr/bin/python3` does not have `lief`; run `scripts/inject_dylib.py` with `~/mc_re/venv/bin/python`.

## Next Step

1. Push `main` (`git push origin main`) to trigger `.github/workflows/build-runtime.yml` (`macos-15-intel`).
2. Download `MetalRTX.dylib` and run:
   `~/mc_re/venv/bin/python scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.2`
3. Transfer `build/MetalRTX-v0.4.2.ipa` via **LocalSend** to **LiveContainer** (and standalone sideloader if desired) and verify `MetalRTX_Cinema v2.0.0`, draggable `MRTX · FPS` pill, inline pack/profile switching, and `Documents/metalrtx_debug.txt`.
