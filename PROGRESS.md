# PROGRESS.md — MetalRTX Live Tracker

- **Active phase:** Phase 2 — Native `.mclpack` Loader, Live Pass-3 Matrices & Pack Picker Fix (`v0.4.1` ready for CI + LiveContainer test)
- **Last updated:** 2026-12-23 (Prompt 007 — `MetalRTX v0.4.1`: fix `Built-in ▾` pack picker tap + `Bloom` clipping, log pack scan, wire live Pass-3 matrices into `MRTXFrameUniforms`)
- **Target game build:** MCPE 26.70 (`material.json` version 26, format iteration 2)
- **Target devices:** non-jailbroken iOS/iPadOS (A13–A17 Pro / M-series); 45–60 FPS on A16 Bionic at 7–8 chunks
- **Delivery workflow:** Local `.ipa` files in `build/` → **LocalSend** → **LiveContainer** (no USB auto-install)
- **Hard rules:** see [`AGENTS.md`](AGENTS.md) — never violate the 7 architecture rules.

## Phase 0 — RE & Mapping (COMPLETE ✅)

### Prompt 001 — Bootstrap + material inspection

- [x] Create repo structure (`AGENTS.md`, `PROGRESS.md`, `README.md`, `.gitignore`, `.antigravityignore`, docs templates, runtime/converter scopes)
- [x] Install/verify `lazurite` (0.13.0; system `pip` was absent and PEP 668 blocked `ensurepip`, so pip was bootstrapped in a temporary venv and `lazurite` installed with `--user --break-system-packages`)
- [x] Inspect MCPE 26.70 material set (`158` `.material.bin` + `materials.index.json`)
- [x] Implement `scripts/unpack_materials.py` (core selection: `RenderChunk*`, `Sky*`, `Clouds*`, `Actor*`, `UI*`, `Terrain*`, `Water*`; error-tolerant per-material unpack + map summary generation)
- [x] Syntax-check and run `scripts/unpack_materials.py` against real MCPE 26.70 materials into `~/mc_re/unpacked/` — result: **40/40 selected materials unpacked, 0 failed** (`286 MB`, `13,038` files)
- [x] Populate `docs/renderdragon_metal_map.md` auto-generated summary (material names, pass names, shader flags, uniform buffers, vertex inputs) — 40 materials, 5,515 variants, format version `26` / iteration `2`
- [x] Write handoff log `docs/agent_logs/2026-12-23_001_deepseek-v4.1-flash-free_bootstrap_and_unpack.md`

### Prompt 002 — Toolchain check + 1-frame Metal logger + local IPA injector

- [x] Add Rule #7 (Local `.ipa` Delivery Only: LocalSend → LiveContainer) to `AGENTS.md`
- [x] Audit Pond OS toolchain & disk (`df -h ~`: **83G available**; `clang 23.1.7`, `lld`/`ld64.lld`, `python3 3.14.10` present; `swift`, `xtool`, `iPhoneOS.sdk`, `insert_dylib`, `zsign`, `lief` **missing**)
- [x] Inspect unpacked `RenderChunk`, `UISprite`, `UIText`, and `Sky` Metal shader metadata; recorded `_Global` byte sizes (~896–992 B at `[[buffer(0)]]`) and texture/attribute slots in `docs/renderdragon_metal_map.md`
- [x] Scaffold `runtime/` (`Package.swift`, `MetalRTXLogger.h`, vendored `fishhook.{c,h}`, `MetalRTXLogger.mm`) — non-jailbroken ObjC swizzling + `fishhook` only, auto-trigger > 15 passes + top-right UIKit `Dump Frame` button, writes `<Documents>/metal_frame_dump.json`, caps 250 draws/pass, zero Metal object retention
- [x] Create `scripts/inject_dylib.py` (versioned `build/MetalRTXLogger-<version>.ipa`, warns on third-party dylibs like Hynis/CydiaSubstrate without modifying them, never USB-installs); verified `py_compile`, `--help`, and clean missing-`lief` exit
- [x] Add `.github/workflows/build-logger.yml` (`macos-latest`, artifact upload only — no USB install) because `xtool` / `iPhoneOS.sdk` are not installed yet on Pond OS
- [x] Write handoff log `docs/agent_logs/2026-12-23_002_gemini-helium-high_metal_logger.md`
- [x] Compile `MetalRTXLogger.dylib` (`arm64-apple-ios`) via GitHub Actions artifact download (`MetalRTXLogger-arm64-dylib`, built in 21s on `macos-latest`)
- [x] Install `lief` on Pond OS and run `scripts/inject_dylib.py --ipa <clean.ipa> --dylib MetalRTXLogger.dylib --version v0.1`
- [x] Transfer `build/MetalRTXLogger-v0.1.ipa` via LocalSend → LiveContainer — dylib loaded cleanly (image index 10) and `MetalRTXLoggerInit()` ran, but aborted inside `swizzleInstanceMethod` (`std::__1::__throw_overflow_error` → `std::__1::__next_prime` while inserting `mrx_nextDrawable` into uninitialized global `g_origImps`; fixed in Prompt 003 / `v0.2`)
- [x] Transfer `build/MetalRTXLogger-v0.2.ipa` via LocalSend → LiveContainer, capture `Documents/metal_frame_dump.json` (`docs/metal_frame_dump_26.70_a16.json`, 14 passes, 586 draws, Apple A16 GPU `2360×1640`, MetalFX Spatial+Temporal supported), and finalize Phase 0 frame-graph & world-vs-HUD boundary notes in `docs/renderdragon_metal_map.md`

### Prompt 003 — Phase 0 Hotfix: `v0.2` static-init-order crash fix

- [x] Audit all file-scope / namespace-scope globals in `runtime/Sources/MetalRTXLogger/MetalRTXLogger.mm` (`g_origImps`, swizzled-class sets, mutexes, capture atomics, `DeviceMetadata`, `FrameDump`, `g_activeEncoders`)
- [x] Replace every non-trivial C++ global (`std::mutex`, `std::unordered_map`, `std::unordered_set`, `std::atomic`, `std::string`/`std::vector`-bearing structs) with function-local heap-allocated singleton accessors — zero dynamic C++ global constructors remain; only trivially initialized `bool`/pointer/`__weak` globals stay at file scope
- [x] Harden `getOrigImp` and `swizzleInstanceMethod` with `noexcept`, C++ `try/catch (...)` + Objective-C `@try/@catch`, thread-safe lookup/insert under `swizzleMutex()`, and safe failure if recording `origImp` throws
- [x] Local static verification: delimiters balanced (`{}` 232/232, `()` 1081/1081, `[]` 119/119), no remaining old global identifiers or file-scope `std::` variable declarations, host `clang++` singleton assembly emitted `0` `global_var_init`/`cxx_global` symbols, `__weak` global emitted plain BSS `.quad 0`; `scripts/inject_dylib.py` and `.github/workflows/build-logger.yml` untouched
- [x] Write handoff log `docs/agent_logs/2026-12-23_003_deepseek-v4.1-flash-free_fix_static_init.md`
- [x] Push `main` so `.github/workflows/build-logger.yml` rebuilds `MetalRTXLogger-arm64-dylib` from the `v0.2` source (`macos-15-intel` runner)
- [x] Inject `build/MetalRTXLogger-v0.2.ipa` via `scripts/inject_dylib.py --version v0.2`
- [x] Transfer `build/MetalRTXLogger-v0.2.ipa` via LocalSend → LiveContainer, confirm `MetalRTXLoggerInit()` passes `registerCAMetalLayer()`, and capture `Documents/metal_frame_dump.json` (saved as `docs/metal_frame_dump_26.70_a16.json`)

## Phase 1+2 — Frame Interception, Native Shader Pass, MetalFX Spatial & Menu (`v0.3` — READY FOR TEST)

### Prompt 004 — `MetalRTX v0.3`

- [x] Update `docs/renderdragon_metal_map.md` with verified 14-pass A16 26.70 frame graph (Pass 1 Clear+Clear World-Start, Passes 2..10 world, Pass 11 Load+Clear exact World-End/HUD-Start, Passes 12..13 Hand+HUD)
- [x] Build `runtime/Sources/MetalRTX/` (`MetalRTX.h`, `MetalRTXShaders.h`, `MetalRTXMenu.{h,mm}`, `MetalRTX.mm`, vendored `fishhook.{c,h}`):
  - [x] Zero non-trivial C++ global constructors (lazy heap singletons + `os_unfair_lock` + `MRTXRenderResources` ObjC container)
  - [x] `noexcept` + C++ `try/catch` + ObjC `@try/@catch` swizzle helpers (`method_exchangeImplementations` + `fishhook` only)
  - [x] Redirects Passes 1..10 to `Private` (`RenderTarget | ShaderRead`, no `ShaderWrite`) offscreen targets matching drawable `pixelFormat` (`BGRA8Unorm`) so immutable MCPE PSOs never fail format validation
  - [x] Scales & clamps `setViewport:` / `setViewports:count:` / `setScissorRect:` / `setScissorRects:count:` on redirected encoders when render scale < 1.0 (`75%` / `65%`)
  - [x] Embedded MSL post-process pipeline compiled once and cached in `MTLBinaryArchive` (`Library/Caches/metalrtx_cache.metallib`): 3-mip Dual-Kawase Bloom (`RGBA16Float`), depth-aware Atmospheric Fog (respects `clearDepth` reversed/standard Z, nearest depth sampler), ACES Filmic tonemap + Exposure + Vibrance + Contrast, subtle CAS-lite Sharpening & Vignette
  - [x] Optional `MTLFXSpatialScaler` upscaling with drawable usage check & `MRTX_UpscaleOut` + blit fallback
  - [x] Safe fallback: writes shader/pipeline errors to `Documents/metalrtx_error.txt` and renders vanilla cleanly
  - [x] On-demand Phase 0 `Dump Frame` logger preserved inside `MRTX` menu
- [x] Compact top-right UIKit `MRTX` menu + live `FPS` pill (Shaders ON/OFF, Bloom, Fog, Exposure, Vibrance, MetalFX Scale `100%/75%/65%`, Sharpen & Vignette, Dump Frame), persisted in `NSUserDefaults`
- [x] Update `runtime/Package.swift` (adds `MetalRTX` dynamic library product), `scripts/inject_dylib.py` (auto-names `build/<dylib-stem>-<version>.ipa`), and replace `build-logger.yml` with `.github/workflows/build-runtime.yml` on `macos-15-intel` building `MetalRTX.dylib`
- [x] Static checks passed (Python `py_compile`/`--help`, YAML CI check, C/C++ header syntax, `PostProcessUniforms` 48-byte `static_assert`, brace/paren/bracket balances, 0 bad C++ globals, 0 forbidden tokens, 32 unique `mrx_` hooks)
- [x] Write handoff log `docs/agent_logs/2026-12-23_004_gemini-helium-high_metal_postprocess_metalfx.md`
- [x] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX.dylib` on `macos-15-intel`
- [x] Download `MetalRTX-arm64-dylib`, run `python3 scripts/inject_dylib.py --ipa <input.ipa> --dylib MetalRTX.dylib --version v0.3`
- [x] Transfer `build/MetalRTX-v0.3.ipa` via LocalSend → LiveContainer and test on A16 (`iPad15,7`, iPadOS 27.4 Beta, `2360×1640`, LiveContainer 3.8.0): **100% scale succeeded at 52–56 FPS, zero crashes, working bloom/fog/sliders, crisp native HUD/hand**. Found 3 bugs fixed in `v0.3.1`:
  1. `75%`/`65%` MetalFX Spatial + raw blit caused 90° rotated bottom + magenta/green corruption on left ~70% (`1640/2360`).
  2. Crushed black shadows / dark blood-red dirt & neon green grass from ACES toe + linear `(mapped - 0.5) * 1.05 + 0.5` subtraction.
  3. Separate top-right FPS pill overlapped Minecraft's hunger icons.

### Prompt 005 — `MetalRTX v0.3.1` (Upscaler, Color Space, HUD Pill Fixes)

- [x] **Bug 1 (Upscaler & Zero Raw Blit):** Removed all `MTLBlitCommandEncoder` `copyFromTexture:` calls; added `mrtx_copy_fs` fullscreen triangle copy pass; made bilinear + AMD-CAS render-pass upscaling the default for `75%`/`65%` scale; gated `MTLFXSpatialScaler` behind optional menu toggle (`MetalFX Spatial (Beta)`, default OFF) with `Private` `ShaderWrite | ShaderRead | RenderTarget` `upscaleOut` copied via fullscreen pass; clamped `renderTargetWidth`/`Height` when redirected; added deduplicated `Documents/metalrtx_debug.txt` diagnostic logging for non-100% scales
- [x] **Bug 2 (Linear sRGB & Shadow-Preserving Tonemapper):** Single piecewise `srgbToLinear` on input / `linearToSrgb` on output; replaced harsh `acesFilmic` + linear contrast subtraction with C1 `softFilmicTonemap` (neutral toe, AgX-like highlight desaturation); gentle shadow-guarded `applyVibranceLinear`; recalibrated defaults (`bloom=0.35`, `fog=0.35`, `exposure=1.05`, `vibrance=0.20`, `exposure` range `0.5..1.8`) with one-time `NSUserDefaults` migration (`defaultsVersion = 2`)
- [x] **Bug 3 (HUD Overlap & Menu Polish):** Merged `MRTX` button + live FPS readout into a single compact `MRTX · 60` pill (`88×26 pt`, green ≥ 50, yellow 35–49, red < 35) positioned below the hunger bar (`safe.topAnchor + 48pt`, `trailingAnchor - 12pt`); added `MetalFX Spatial (Beta)` switch; updated panel header to `MetalRTX v0.3.1`
- [x] Static verification suite passed (zero raw blits, C/C++ header syntax, `PostProcessUniforms` 48-byte layout, balanced delimiters + embedded MSL, 0 bad C++ globals, 0 dynamic global constructors, 32 unique `mrx_` hooks, tonemap math curve check)
- [x] Write handoff log `docs/agent_logs/2026-12-23_005_gemini-helium-high_fix_metalfx_colorspace_hud.md`
- [x] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX v0.3.1` on `macos-15-intel` (including `7ca591b` ARC rename `copyPSO` → `quadCopyPSO`)
- [ ] Inject `build/MetalRTX-v0.3.1.ipa` (or proceed straight to `v0.4`) via `scripts/inject_dylib.py` and test on A16 (`iPad15,7`)

### Prompt 006 — `MetalRTX v0.4` (Universal `.mclpack` Loader, Pre-Water Buffers & Uniform Sniffer)

- [x] Created `runtime/Sources/MetalRTX/MRTXPackManager.{h,mm}`:
  - [x] Scans `Documents/MetalRTX/packs/` (auto-creates if missing) and parses `manifest.json` (`format_version`, `type`, `profiles`, typed `options` with `"uniform"` / `"constant"` bindings, ordered `passes`)
  - [x] Async compilation on background serial GCD queue with `MTLFunctionConstantValues` + `MTLBinaryArchive` caching (`Library/Caches/metalrtx_pack_<hash>.metallib`); atomic swap keeps Minecraft stall-free; errors write `Documents/metalrtx_error.txt` and keep active/built-in pipeline
  - [x] Auto-installs reference native pack `MetalRTX_Cinema.mclpack` (`Low / Medium / High / Ultra` profiles, `[[function_constant(0)]]` GTAO contact shadows, `[[function_constant(1)]]` `depthtex1` animated water Fresnel & ripples, bloom, fog, shadow-preserving filmic tonemap)
- [x] Upgraded `MetalRTXShaders.h` & `MetalRTX.mm`:
  - [x] Added `MRTXFrameUniforms` (`368` B, `[[buffer(0)]]`, verified offsets via `static_assert`)
  - [x] Added pre-water `opaqueDepthTex` (`depthtex1`, `R32Float`, `Private`) fullscreen depth-copy snapshot before Pass 10 (with fallback before Pass 11) and `gbufNormalWaterTex` (`colortex1`, `RGBA16Float`: `.xyz` view-space normal, `.w` water/transparent mask)
  - [x] Runs active `.mclpack` pass graph at Pass 11 feeding into existing `75%`/`65%` CAS or `MTLFXSpatialScaler` + `quadCopyPSO` pipeline (Pass 12..13 Hand/HUD native)
  - [x] Added zero-overhead **Pass-3 `RenderChunk` uniform sniffer** gated strictly behind `Dump Frame` (first 3 draw calls, up to 64 finite floats per CPU-readable buffer/bytes slot → `"renderChunkUniformSamples"` in `Documents/metal_frame_dump.json`, `NaN`/`Inf` safely serialized as `null`)
  - [x] Fixed `@R"..."` ObjC++ raw string syntax trap (converted to `const char *const` + `stringWithUTF8String:`) and matched pack final RT format to `cp.outputPixelFormat`
- [x] Upgraded `MetalRTXMenu.{h,mm}` to `MetalRTX v0.4`: native iOS 16 `UIMenu` Shader Pack picker (`Built-in` + discovered `.mclpack` + `↻` Reload), status line, scrollable dynamic `Profile` + manifest options UI persisted per-pack in `NSUserDefaults`, global controls always visible
- [x] Updated `runtime/Package.swift` and `.github/workflows/build-runtime.yml` to compile `MRTXPackManager.mm`
- [x] Static verification suite passed (zero `@R"` errors, zero raw blits, zero ARC-banned properties, valid CI YAML, `PostProcessUniforms=48B`, `MRTXFrameUniforms=368B`, valid `MetalRTX_Cinema` `manifest.json`, balanced C++/ObjC++/MSL delimiters, `bad_globals=0`, `0` dynamic global constructors, `32` unique `mrx_` hooks)
- [x] Write handoff log `docs/agent_logs/2026-12-23_006_gemini-helium-high_mclpack_loader_and_sniffer.md`
- [x] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX v0.4` on `macos-15-intel` (including `66562ad` `__typeof__(self)` C++17 fix)
- [x] Inject `build/MetalRTX-v0.4.ipa` via `scripts/inject_dylib.py --version v0.4` and test on A16 (`iPad15,7`): captured live Pass-3 `RenderChunk` uniform buffer (`842c5fc6.json`: `[0..15]` viewProj, `[20..31]` cam rot rows, `[36..39]` `(invW, invH, 2360, 1640)`, `[43]` `frameTimeCounter`, `[52..63]` inv cam rot rows) and identified `Built-in ▾` pack picker tap + `Bloom` top label clipping fixes for `v0.4.1`

### Prompt 007 — `MetalRTX v0.4.1` (Pack Picker Tap, Clipping & Live Pass-3 Matrices)

- [x] **Pack Picker & `Bloom` Clipping (`MetalRTXMenu.mm`):**
  - [x] Replaced deprecated `contentEdgeInsets` with `UIButtonConfiguration` (`plainButtonConfiguration` + `NSDirectionalEdgeInsetsMake(4, 10, 4, 10)`), set `showsMenuAsPrimaryAction = YES`, `userInteractionEnabled = YES` across `panel`, `rootStack`, `packRow`, `picker`, `scroll`, and `dynStack`, and added `UIAlertController` action-sheet fallback (`onPackPickerFallbackTapped:`) using scene/window VC lookup
  - [x] Fixed top clipping of `Bloom` label below picker (`contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever`, `6pt` top/bottom `dynStack` insets inside `scroll`, `rootStack.spacing = 8pt`, `scrollHeightConstraint = 222/235pt`)
  - [x] Updated panel header to `MetalRTX v0.4.1`
- [x] **Pack Scan Diagnostic Log (`MRTXPackManager.mm`):** Appends discovered pack count & IDs to `Documents/metalrtx_debug.txt` on scan/reload
- [x] **Live Pass-3 `RenderChunk` Matrices (`MetalRTX.mm` + `docs/renderdragon_metal_map.md`):**
  - [x] Added fast atomic gate (`pendingPass3EncoderPtr`) capturing 1 `256 B` `memcpy` on Pass 3 (`worldPassIndex == 2`) draw 0 from `Shared` `vertex` `index: 0` (cleared immediately on first draw / `endEncoding`)
  - [x] Sanity-checks `buf[38..39]` against `(fullW, fullH)` within `2.0 px` and finiteness of `buf[0..15]`, populates `MRTXFrameUniforms.viewProj`, guarded 4×4 `invViewProj` (identity fallback if `|det| < 1e-8`), and `frameTimeCounter` (`buf[43]`)
- [x] Static verification passed (0 ARC-banned properties, 0 bare `typeof(`, 0 raw drawable blits, 0 `@R"`, 0 `contentEdgeInsets`, `invertMatrix4x4` unit test passed, balanced delimiters, 0 bad C++ globals)
- [x] Write handoff log `docs/agent_logs/2026-12-23_007_gemini-hydrogen-high_fix_picker_and_live_matrices.md`
- [ ] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX v0.4.1` on `macos-15-intel`
- [ ] Inject `build/MetalRTX-v0.4.1.ipa` via `scripts/inject_dylib.py --version v0.4.1` and test on A16 (`iPad15,7`): verify `Built-in ▾` opens cleanly on 1 tap, `Bloom` unclipped, `MetalRTX_Cinema` profiles + live `viewProj`/`frameTimeCounter`, and check `Documents/metalrtx_debug.txt`

## Phase 1 — Runtime Containment & Instrumentation (CORE DONE IN `v0.3`)

- [ ] Install `xtool` toolchain on Pond OS (lightweight; verify 8 GB RAM/HDD footprint) — optional while CI `macos-15-intel` builds fast
- [x] SwiftPM `dynamic` library skeleton for ARM64 `.dylib` (`MetalRTX` + `MetalRTXLogger`)
- [x] Objective-C method swizzles for `CAMetalLayer`, `MTLDevice`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder`
- [x] `fishhook` for C symbols (`MTLCreateSystemDefaultDevice`)
- [x] Verify no JIT / no W^X / no Dobby / no Cydia Substrate / no inline ARM64 patching
- [x] On-device validation of 1-frame logger output and exact Pass 11 HUD vs world boundary capture

## Phase 2 — Offline AOT Shader Converter (`.mclpack`) (PLANNED)

- [ ] Java `.zip` resource-pack ingestion + `shaders.properties` JSON UI schema
- [ ] AST GLSL patcher implementing OptiFine/Iris rules
- [ ] `glslang` → `spirv-opt` (auto-FP16 lowering + same-pixel pass fusion) → `SPIRV-Cross`
- [ ] Optimized `.metal` MSL emission with Metal Function Constants (`MTLFunctionConstantValues`)
- [ ] `.mclpack` container format + single on-device compile + `MTLBinaryArchive` cache

## Phase 3 — Custom Metal Frame Graph (Vibrant Visuals-free) (PLANNED)

- [ ] Frame graph core with strict memoryless (`MTLStorageModeMemoryless`) vs private (`MTLStorageModePrivate`) texture policy
- [ ] G-buffer pass
- [ ] Sun shadow pass / voxel grid
- [ ] Material-hash `mc_Entity` tagging + lighting
- [ ] Translucency pass
- [ ] Strict HUD separation

## Phase 4 — Scaling & MetalFX (PLANNED)

- [ ] `MTLFXSpatialScaler` (A13+) first
- [ ] `MTLFXTemporalScaler` with matching `isDepthReversed`, Metal NDC Y-flipped motion vectors (`+0.5*W, -0.5*H`), Halton subpixel jitter, negative mip bias (`log2(W_render / W_display)`)
- [ ] Device profiles: A13 / A14 / A15 / A16 / A17 Pro / M-series
- [ ] Hit 45–60 FPS on A16 Bionic (7–8 chunks)

## Phase 5 — Ray Tracing & Hardening (PLANNED)

- [ ] Non-HWRT voxel DDA path tracer (half/quarter-res Metal compute) + SVGF denoiser for A13–A16
- [ ] Optional `MTLAccelerationStructure` path for A17 Pro / M3+
- [ ] Memory/thermal/build-footprint tuning for 8 GB RAM + HDD host
- [ ] Release hardening, documentation, and regression checks

## Blockers & Notes

- **Build toolchain not installed yet on Pond OS (Prompt 002):** `swift`, `xtool`, `iPhoneOS.sdk`, `insert_dylib`, `zsign`, and Python `lief` are missing (disk is healthy: `83G` available on `/home`). No large SDKs were downloaded automatically. `.github/workflows/build-logger.yml` provides an immediate `macos-latest` artifact build path until `xtool` + `iPhoneOS.sdk` are set up locally.
- **Python `lief` required to run `scripts/inject_dylib.py`:** `pip` is absent on Pond OS Python 3.14 (PEP 668). Install `lief` using the same temporary-venv `--user --break-system-packages` pattern used for `lazurite`.
- **Host syntax check limit:** `fishhook.c` fails on Linux host clang as expected (`fatal error: 'mach/mach.h' file not found`) because Darwin/iOS SDK headers are not installed. Both C headers passed `clang -fsyntax-only`, `scripts/inject_dylib.py` passed `py_compile`, `.github/workflows/build-logger.yml` passed `yaml.safe_load`, and `MetalRTXLogger.mm` passed delimiter/forbidden-token checks. Full `arm64-apple-ios` compilation awaits CI or `xtool` + `iPhoneOS.sdk`.
- `Terrain*` pattern matches **0** materials in MCPE 26.70 — terrain chunk materials are named `RenderChunk*` (selected). `UI*`: 6, `Water*`: 3, `Sky*`: 2, `Clouds*`: 2, `Actor*`: 22, `RenderChunk*`: 5; 40 selected of 158 total `.material.bin` files.
- `pip` is not installed on Pond OS Python 3.14 and `ensurepip` is blocked by PEP 668; `lazurite` was installed into `~/.local` via a temporary venv pip. `~/.local/bin` is not on default PATH; the script resolves `lazurite` automatically.
- **Device-side validation requires transferring the versioned `.ipa` from `build/` via LocalSend to LiveContainer on the target iPad/iPhone.**
- **Resolved `v0.1` LiveContainer crash (Prompt 003):** `MetalRTXLoggerInit()` accessed global `std::unordered_map g_origImps` before its C++ constructor on iPad15,7 / A16 / iPadOS 27.4 Beta / LiveContainer 3.8.0; `v0.2` removes all non-trivial C++ file-scope globals via lazy heap singletons and wraps swizzle lookup/insert in exception-safe `noexcept` helpers. Rebuild + device retest pending.

## Exact Next Step

**Build & device-test `MetalRTX v0.4.1` on A16 (`iPad15,7`):**
1. Push `main` so `.github/workflows/build-runtime.yml` builds `MetalRTX-arm64-dylib` (`v0.4.1`) on `macos-15-intel`; download `MetalRTX.dylib`.
2. Run `python3 scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.1` to create `build/MetalRTX-v0.4.1.ipa`.
3. Transfer via **LocalSend → LiveContainer**, verify `Built-in ▾` pack picker opens on single tap, `Bloom` label has zero top clipping, switch `Built-in` ↔ `MetalRTX Cinema`, check `Documents/metalrtx_debug.txt` pack scan log, and confirm live `viewProj`/`frameTimeCounter` drive `MetalRTX_Cinema` ripples & effects cleanly.
