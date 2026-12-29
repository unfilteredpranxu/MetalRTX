# PROGRESS.md — MetalRTX Live Tracker

- **Active phase:** Gate 3 — Standard Plan B replay and pack parity, pending A16 validation
- **Last updated:** 2026-12-29 (Prompt 063)
- **Target game build:** MCPE 26.70 (`material.json` version 26, format iteration 2)
- **Target devices:** non-jailbroken iOS/iPadOS (A13–A17 Pro / M-series); 45–60 FPS on A16 Bionic at 7–8 chunks
- **Delivery workflow:** Local `.ipa` files in `build/` → **LocalSend** → **LiveContainer** (no USB auto-install)
- **Hard rules:** see [`AGENTS.md`](AGENTS.md) — never violate the 7 architecture rules.

## Gate 3 · Dec 29 Standard capture

The [063 handoff](docs/agent_logs/2026-12-29_063_codex_standard_world.md) records structural draw routing, live celestial and weather inputs, screen projection and atmospheric fixes, and local actor light. The fixture replays identically with or without the selection line. Its 30 cutout draws comprise 29 RenderChunks and one native sprite. Install both artifacts together because optimized geometry texture slots now follow the manifest.

Six host C++ suites and 44 Studio tests passed. Apple Metal compiled 22 High, four embedded and 16 family fixture shaders. The iPad acceptance run is pending. Validate daytime upper sky, time jumps, actor and cutout coverage, and weather at native and MetalFX resolution.

## Windows Studio

The standalone universal pack converter and rolling Windows release workflow are implemented. All 35 existing Studio tests and the new updater test passed. See the [Windows Studio build log](docs/agent_logs/2026-12-28_060_studio_windows.md).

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
- [x] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX v0.4.1` on `macos-15-intel`
- [x] Inject `build/MetalRTX-v0.4.1.ipa` via `scripts/inject_dylib.py --version v0.4.1` and test on A16 (`iPad15,7`): captured `2ca2cd59.json` showing Pass-3 draw 0 can shift `(W, H)` to `[42..43]`; confirmed system `UIMenu`/`UIAlertController` popups remain unreliable under LiveContainer, motivating the `v0.4.2` plain-`UIButton` inline picker redesign

### Prompt 008 — `MetalRTX v0.4.2` (Universal Sideload IPA, Lightweight UI, Inline Picker & `MetalRTX_Cinema v2.0.0`)

- [x] **Universal Sideloader & LiveContainer IPA Compatibility (`scripts/inject_dylib.py`, `runtime/Package.swift`, `.github/workflows/build-runtime.yml`):**
  - [x] Places `MetalRTX.dylib` at `Payload/<App>.app/Frameworks/MetalRTX.dylib` (`0o755`), patches `LC_ID_DYLIB` and injects single `LC_LOAD_DYLIB` (`@executable_path/Frameworks/MetalRTX.dylib`), removes legacy root dylib & duplicate load commands, strips stale `LC_CODE_SIGNATURE` on both modified Mach-Os without disturbing third-party tweaks
  - [x] Patches `Info.plist` (`UIFileSharingEnabled = True`, `LSSupportsOpeningDocumentsInPlace = True`, preserving XML/binary plist format) for Files app `.mclpack` access across LiveContainer, AltStore, SideStore, Sideloadly, iLoader, and ESign
  - [x] Added post-injection self-check validating dylib presence/`0o755`, single `LC_LOAD_DYLIB`, `LC_ID_DYLIB`, stripped signatures, and valid `Info.plist`
  - [x] Verified zero hardcoded paths across runtime sources (`NSDocumentDirectory` / `NSCachesDirectory` only)
- [x] **Lightweight Zero-Blur UI & Inline Collapsible Picker (`MetalRTXMenu.{h,mm}`):**
  - [x] Removed all `UIVisualEffectView`/`UIBlurEffect`, `showsMenuAsPrimaryAction`, `UIMenu`, `UIAction`, and `UIAlertController` code; plain UIKit controls only (`UIButton`, `UISlider`, `UISwitch`, `UISegmentedControl`)
  - [x] Translucent obsidian `292pt` panel (`rgba(14,17,23,0.92)`, `1pt` hairline border, `cornerRadius=18`), draggable `MRTX · FPS` capsule pill (`cornerRadius=15`, emerald/amber/coral dot, tabular monospaced digits, safe-area clamping)
  - [x] Header (`MetalRTX` + cyan `v0.4.2` badge + master `Shaders` switch + `✕`), exact `"MetalRTX v0.4.2"` string literal retained
  - [x] Pack card with plain `UIButton` toggle + `↻` reload + inline collapsible `packListStack` (cyan active dot/border, logs `pack_picker_tapped` & `pack_selected` to `Documents/metalrtx_debug.txt`) + 1-line status footer (`● Active · <Profile>` / `● Built-in Post-Process` / `● Compiling …` / `● Error: …`)
  - [x] Clean 2-tab switcher (`Shaders`: horizontal profile buttons + scrollable visible-only sliders with value pills and `6pt` insets; `Performance`: `Render Scale 100%/75%/65%`, `MetalFX Spatial`, `Reset Defaults`, `Dump Frame`)
- [x] **Auto-Enable & Auto-Upgrade `MetalRTX_Cinema v2.0.0` (`MRTXPackManager.{h,mm}`):**
  - [x] Semver upgrade check overwrites older bundled packs to `2.0.0` and resets stale per-pack overrides; one-time `v0.4.2` migration selects `MetalRTX_Cinema` (`High`) automatically on first launch
  - [x] Rewrote `MetalRTX_Cinema` pure MSL shaders (4 passes: `bloom_extract`, `bloom_blur`, `ssao_godrays`, `cinema_composite`; 3 function constants: `kSSAOTaps`, `kGodRayTaps`, `kWaterFXEnabled`; 6 visible sliders + 4 hidden profile params): 4-tap closer-derivative normal reconstruction, interleaved-gradient-noise rotated-kernel SSAO (4/8/12/16 taps), BSL/Complementary warm/cool split lighting, dual-path animated reflective water (FBM waves, Beer-Lambert absorption, Schlick Fresnel, sun glints, shoreline foam), Rayleigh/Mie sky + golden sun halo, radial god rays (0/8/12/16 taps), atmospheric haze, bloom, lifted-toe `cinemaACES`, and NaN-safe `safeRGB` output
  - [x] Caught & fixed inverted view-space normal cross product (`cross(dY, dX)` → `cross(dX, dY)`) in both `kRefCinemaShadersMSL` and `MetalRTXShaders.h`, plus water `viewDir` Z sign (`-1.6` → `+1.6`) so ground/walls/water Fresnel/glints orient correctly in right-handed `+Z`-forward view space
- [x] **Guaranteed Live Uniforms & Perspective Fallback (`MetalRTX.mm`):**
  - [x] Monotonic `fmod(CACurrentMediaTime(), 3600.0)` fallback whenever sniffed `frameTimeCounter` is missing, non-finite, `<= 0`, or stagnant for `>= 2` frames
  - [x] Flexible Pass-3 validation accepting `(fullW, fullH)` at `[38..39]` or `[42..43]` (only trusting `tmp[43]` as time for `[38..39]` layout) + 70° vertical FOV Metal `[0,1]` perspective fallback (`near=0.05`, `far=512.0`) when no valid chunk matrix is sniffed
  - [x] Updated `farPlane` consistently to `512.0f` and banner log to `[MetalRTX v0.4.2]`
- [x] Full static verification & synthetic XML/binary IPA `lief` self-check passed (`0` errors, `0` dynamic global ctors, `MRTXFrameUniforms` `368 B` C++/MSL match, `inject_dylib.py` XML+binary PASS)
- [x] Write handoff log `docs/agent_logs/2026-12-23_008_gemini-helium-max_universal_ipa_ui_and_cinema_v2.md`
- [x] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX v0.4.2` (`@executable_path/Frameworks/MetalRTX.dylib`) on `macos-15-intel`
- [x] Inject `build/MetalRTX-v0.4.2.ipa` and test on A16 (`iPad15,7`): confirmed sleek zero-blur UI, inline pack picker, `Low/Med/High/Ultra` profile switching (5.5–13.2 ms cached), 54–60 FPS, and volumetric god rays. Frame dump (`Pass 3` vertex `buffer(0)`) revealed RenderDragon standard-Z `[0,1]` with `near = 0.025` and `ViewProj` at `buf[44..59]` (`col3.w - col3.z = 0.02477`), explaining the `0.9995` distant-ocean sky-strip artifact fixed in `v0.4.3`

### Prompt 009 — `MetalRTX v0.4.3` (Depth Math, Live `ViewProj` Sniffer, `Cinema v2.1.0` & UI Height Fixes)

- [x] **Runtime Depth & Pass-3 Matrix Sniffer (`MetalRTX.mm`, `MetalRTXShaders.h`):**
  - [x] Set `nearPlane = 0.025f`, `farPlane = 512.0f` consistently across `encodeGbufNormalWater`, `executePackOnCommandBuffer`, and `executePostProcessOnCommandBuffer`
  - [x] Fixed Pass-3 (`worldPassIndex == 2`) vertex `buffer(0)` sniffer to read `ViewProj` from `buf[44..59]` (validating finiteness, `|det| > 1e-8`, and `col3.w - col3.z` near signature or `[38..39]`/`[42..43]` drawable dims) plus camera rotation basis rows (`buf[12..14]`, `buf[16..18]`, `buf[20..22]`)
  - [x] Preserved 70° FOV perspective fallback (`near = 0.025f, far = 512.0f`) and monotonic `CACurrentMediaTime()` `frameTimeCounter` fallback
  - [x] Updated `mrtx_gbuf_normal_water_fs` water mask to linear depth gap (`> 0.04`) matching `near = 0.025`
- [x] **`MetalRTX_Cinema v2.1.0` (`MRTXPackManager.mm`):**
  - [x] Bumped bundled version to `2.1.0` (auto-upgrades existing `2.0.0` installs on launch)
  - [x] Replaced every `0.9995` sky mask with `kSkyDepthThreshold = 0.999995` across all depth-reading passes (`bloom_extract`, `ssao_godrays`, `cinema_composite`); switched `linearDepth` to `clamp(safeNear / max(1.0 - nd, 1e-6), safeNear, safeFar)`
  - [x] Fixed water shading to use strict depth-split `(depthtex1 - depthtex0)` / linear thickness gap with `nd0 < 0.999995` guard and `smoothstep(220.0, 28.0, viewZ)` distance fade (eliminates vertical sky/ocean strips)
  - [x] Added SSAO grazing-angle normal bias (`max(0.05, 0.02 * viewZ)`) + smooth depth-discontinuity `rangeCheck` (eliminates dark triangular artifacts on sand/grass)
  - [x] Tightened god-ray radial falloff (`exp(-pow(sunDist * 3.6, 2.1))`, `deltaUV *= 0.68`, `decay *= 0.87`) and enforced exact zero-fog skip when `fogDensity <= 0.0005`
- [x] **UI Panel Height & Slider Clipping (`MetalRTXMenu.mm`):**
  - [x] Updated badge, banner, and exact literal to `"MetalRTX v0.4.3"`
  - [x] Dynamically toggles `scrollHeightConstraint.active = !showPerf` and triggers `layoutIfNeeded` so the `Performance` tab hugs its content tightly with zero empty vertical gap
  - [x] Sized `Shaders` tab scroll height dynamically (`308pt` for 6 sliders with `14pt` bottom `contentLayoutGuide` inset and compact `21pt` slider tracks) so `Atmospheric Fog` / last slider & thumb are 100% visible with comfortable padding
- [x] Static checks passed (`0` errors: exact `"MetalRTX v0.4.3"` literal, `0` `0.9995` in `MRTXPackManager.mm`, `7` `kSkyDepthThreshold` refs, `0` banned UIKit/ARC/typeof/global-ctor issues, `32` unique `mrx_` hooks, C++17 syntax + depth/SSAO numeric checks OK)
- [x] Write handoff log `docs/agent_logs/2026-12-23_009_gemini-helium-high_fix_depth_math_and_ui.md`
- [ ] Push `main` so `.github/workflows/build-runtime.yml` compiles `MetalRTX v0.4.3` on `macos-15-intel`
- [ ] Inject `build/MetalRTX-v0.4.3.ipa` via `~/mc_re/venv/bin/python scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.3` and retest on A16 (`iPad15,7`)

## Phase 1 — Runtime Containment & Instrumentation (CORE DONE IN `v0.3`)

- [ ] Install `xtool` toolchain on Pond OS (lightweight; verify 8 GB RAM/HDD footprint) — optional while CI `macos-15-intel` builds fast
- [x] SwiftPM `dynamic` library skeleton for ARM64 `.dylib` (`MetalRTX` + `MetalRTXLogger`)
- [x] Objective-C method swizzles for `CAMetalLayer`, `MTLDevice`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder`
- [x] `fishhook` for C symbols (`MTLCreateSystemDefaultDevice`)
- [x] Verify no JIT / no W^X / no Dobby / no Cydia Substrate / no inline ARM64 patching
- [x] On-device validation of 1-frame logger output and exact Pass 11 HUD vs world boundary capture

## Phase 2 — Offline AOT Shader Converter (`MetalRTX Studio v0.1` + `v0.2`, `.mclpack`)

- [x] **Prompt 010 — `MetalRTX Studio v0.1` (`studio/`):**
  - [x] Exact `MRTXPackManager` / `MetalRTXShaders.h` contract module (`contract.py`: 368-byte `MRTXFrameUniforms`, `[[buffer(0)]]`, positional `[[texture(N)]]`, `[[sampler(0|1)]]`, `depth2d<float>` for `depthtex0`, `mrtx_fullscreen_vs`)
  - [x] Java `.zip` / folder ingestion + recursive `#include` expansion with cycle detection + `shaders.properties` / `en_US.lang` UI & profile inheritance parser
  - [x] OptiFine/Iris GLSL 120–330 → Vulkan GLSL 450 patcher + `glslangValidator` → `spirv-opt -O` → `spirv-cross` (iOS Metal 2.4) + MSL post-processor + strict static validator (`validator.py`)
  - [x] Offline obsidian drag-and-drop web UI (`studio/web/index.html`) + zero-dep stdlib HTTP server (`studio/server.py`, Python 3.14-safe multipart upload)
  - [x] Verified on synthetic `MiniVibrant_Java.zip`: `2/2` passes converted, `2` deferred to v0.5, `spirv-opt -O` saved `2,300 B` (`9,248 B → 6,948 B`), `7/7` tests passing (`docs/agent_logs/2026-12-23_010_gemini-helium-max_studio_converter_v01.md`)
- [x] **Prompt 011 — `MetalRTX Studio v0.2` (real-world pack support, tested on `sixthsurge/photon`):**
  - [x] Overworld `shaders/world0/` primary pass discovery (`world0/<pass>` overrides root; `world-1/` Nether & `world1/` End tagged as deferred dimension packs) + arbitrary pass indices `deferred..deferred99`, `composite..composite99`, `final`
  - [x] Recursive option scanning across ALL `.glsl`, `.fsh`, `.vsh`, `.inc` files (`settings.glsl`, `include/`, `lib/`, `program/`, `world0/`) with safe 32-uniform / 64-constant slot caps + `texture.<stage>.<sampler>[.<slot>]` parsing
  - [x] Real-world GLSL 330/400 compatibility fixes: standard Iris built-in macros (`MC_HAND_DEPTH`, `MC_VERSION`, etc.), skip preprocessor lines in identifier replacement, exclude `top_level_option_macros` from statement-level `#ifdef` lowering, rename reserved `sampler` params, combined `sampler2D` in GLSL 450 collapsed onto shared MSL `[[sampler(0|1)]]` (fixing helper calls like `cas_filter`, `get_closest_fragment`, `texture_min_4x4`), `float3`/`float2`/`float` MSL output promotion, transitive `const` stripping, safe matrix `#define` RHS rewriting, fallback globals for custom Iris uniforms & struct varyings, `imageStore`/`SSBO` clean deferral
  - [x] Extended `IRIS_UNIFORM_MAP` (`sunAngle`, `shadowAngle`, `moonPosition`, `upPosition`, `shadowLightPosition`, `skyColor`, `fogColor`, `eyeAltitude`, `heldItemId`, `heldBlockLightValue`, `biome_temperature`, `biome_humidity`, `frameTime`, `cameraPositionFract`/`Int`, `gbufferPreviousProjection`/`ModelView`, `shadowProjection`/`ModelView`, etc.)
  - [x] Real Photon Shaders verification (`/home/ocean/Downloads/photon-src` → `build/converted/photon-src.mclpack.zip`, `54,776 B`): **`23/29` `world0/` passes converted + optimized** (`deferred2`, `deferred3`, `composite1`, `composite4`–`composite22`, `final`), **`2` cleanly deferred** (`deferred4`, `composite` — `imageStore`), **`4` failed with exact v0.5 checklist** (`deferred`, `deferred1` — `sampler3D` LUT; `composite2` — `#error` disabled `!DOF`; `composite3` — upstream `#endif` mismatch); `spirv-opt -O`: **`281,292 B → 130,624 B` (saved `150,668 B`, `-53.6%`)**; `46` mapped / `300` discovered options, `4` profiles (`Low/Medium/High/Ultra`), `validator.py`: **`PASSED` (`0` errors, `0` warnings)**
  - [x] Bumped UI/CLI/server to `MetalRTX Studio v0.2`; **`8/8` unit & integration tests passing** (`docs/agent_logs/2026-12-23_011_gemini-helium-high_studio_v02_real_packs.md`)
- [x] **Prompt 012 — `Studio v0.2.1`, Pre-iPad Apple `xcrun metal` CI Gate & `MetalRTX v0.4.4`:**
  - [x] Fixed duplicate `[[position]]` (`gl_FragCoord`) in `studio/converter/msl_compiler.py`: strips fragment `[[position]]` param when `FullscreenOut in [[stage_in]]` is present and injects `float4 <name> = in.position;` as the first line of the fragment body (`0` duplicate `[[position]]` across all `23` Photon `.metal` files)
  - [x] Fixed undeclared `out` struct (`main0_out`) in `studio/converter/msl_compiler.py`: preserves `struct main0_out` (with `[[color(N)]]` stripped) and `main0_out out = {};` whenever the body references `out.<member>`, promoting `color(0)` to `float4` on `return out;` (`deferred2.metal`, `deferred3.metal`, `composite4.metal` verified clean)
  - [x] Added `skipped_by_profile` classification for disabled-option `#error` passes (`composite2` when `!DOF`) in `studio/converter/pipeline.py` & CLI summary in `studio/mclpack_convert.py`
  - [x] Added strict static checks in `studio/converter/validator.py`: duplicate `[[position]]`, undeclared `out.`, missing/attributed `struct main0_out`, and unbalanced `#if`/`#ifdef`/`#ifndef`/`#else`/`#elif`/`#endif` directives
  - [x] Added regression tests in `studio/tests/test_studio.py`: **`10/10` tests OK** (`7.811s`)
  - [x] Re-converted Photon Shaders (`/home/ocean/Downloads/photon-src` → `build/converted/photon-src.mclpack`): **`23` converted, `1` `skipped_by_profile` (`composite2`), `182` deferred, `3` failed** (`deferred`/`deferred1` `sampler3D`, `composite3` upstream `#endif`), `spirv-opt -O`: `281,292 B → 130,624 B` (`-53.6%`), `validator.py`: **`PASSED` (`0` errors, `0` warnings)**
  - [x] Added `verify-studio-metal` job on `macos-15-intel` in `.github/workflows/build-runtime.yml` (runs `studio/tests`, converts `MiniVibrant_Java.zip` + GLSL 330 `world0/`/`gl_FragCoord`/multi-output `main0_out`/`sampler2D`-helper gate fixture, compiles **every** generated `.metal` via `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`)
  - [x] **`MetalRTX v0.4.4` (`runtime/Sources/MetalRTX/`):** bumped version strings to `"MetalRTX v0.4.4"`, kept `scrollHeightConstraint` always active with explicit height recalculation (`[120, 310]`) on every tab switch/pack switch/profile rebuild while hiding `scroll` on `Performance` tab, and added per-pass runtime isolation in `MRTXPackManager.mm` (plus nil-output fallback in `resolvePackInputTexture` in `MetalRTX.mm`)
  - [x] Write handoff log `docs/agent_logs/2026-12-23_012_pre_ipad_metal_gate_and_v044.md`
- [x] **Prompt 013 — `MetalRTX Studio v0.3` (Universal GLSL Converter, Batch Web App, Dockerfile & 5-Family Metal CI Gate):**
  - [x] Legacy GLSL 120/130/150 → 450 normalizer (`studio/converter/glsl_patcher.py`): `attribute` cleanup, `shadow2D`/`shadow2DLod`/`shadow2DProj`/`texture3D*`/`textureCubeLod` lowering (including `vec3` → `.xy` for `sampler2D` shadow bindings), `gl_Color` fallback, `gl_FragColor` → `mrtx_fragColor`, `gl_FragData[N]` → `mrtx_fragData_N` clamped safely to Metal's 8-attachment limit (`0..7`), legacy `GL_ARB_*`/`GL_EXT_*`/`GL_OES_*` extension stripping
  - [x] Directive sanitizer (`studio/converter/preprocessor.py`): repairs orphan `#endif`/`#else`/`#elif` and auto-closes unclosed `#if*` at EOF with warnings (`directive_sanitized` tag) — fixes Photon `composite3`
  - [x] Automatic `sampler3D` → 2D `.xy` fallback (`studio/converter/glsl_patcher.py`, `--no-sampler3d-fallback` opt-out) — converts Photon `deferred` (`67,395` lines) & `deferred1` (`57,957` lines) cleanly with `sampler3d_2d_fallback` tag
  - [x] Compute/SSBO/`imageStore`/`.csh` isolation as `deferred_v05_compute` (`studio/converter/pipeline.py`) + device tiers (`ipad_a16`, `ios_4gb`, `apple_m_series`) recorded in `manifest.json` (`buffer_scale`, `max_active_passes`, `default_profile`)
  - [x] Batch Website Converter (`studio/web/index.html`, `studio/server.py`, `studio/Dockerfile`, `studio/README_WEB.md`): multi-`.zip` drag-and-drop queue (`Queued`/`Converting`/`Ready`/`Fallback Active`), device target selector, per-pack compatibility cards with dialects + expandable per-pass log, `/api/health` (tool versions + targets), `/api/download-batch`, TTL cleanup & upload cap, non-root Hugging Face Spaces / Render Docker container (`PORT=7860`)
  - [x] 5-shader-family fixture generator (`studio/tests/build_family_fixtures.py`) + CI stress test in `.github/workflows/build-runtime.yml` compiling 100% of every emitted `.metal` file via `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`
  - [x] Verified: **`11/11` `studio/tests` OK** (`13.825s`), **Photon Shaders `PASSED` (`26` converted, `1` `skipped_by_profile`, `9` `deferred_v05_compute`, `173` deferred, `0` failed; `spirv-opt -O`: `616,008 B → 420,040 B`, `-195,968 B`; `validator.py`: `PASSED`, `0` errors, `0` warnings; `121,405 B` zip)**, YAML & Dockerfile checks OK
  - [x] Write handoff log `docs/agent_logs/2026-12-23_013_studio_v03_universal_web_converter.md`
- [x] **Prompt 014 — `MetalRTX Studio v0.3.1` (Universal Sampler Binding & Zero Unbound Samplers):**
  - [x] Added missing legacy OptiFine aliases (`shadow`, `watershadow` → `shadowtex0`, `shadowcolor` → `shadowcolor0`) in `studio/converter/contract.py` alongside `gcolor`, `gdepth`, `gnormal`, `composite`, `gaux1`–`4`, `noisetex`, `depthtex1`–`2`, `shadowtex0`–`1`, `shadowcolor0`–`1`, `colortex8`–`15`
  - [x] Upgraded `studio/converter/glsl_patcher.py` for multi-declarator lines (`uniform sampler2D colortex0, colortex1, depthtex0;`), `layout(...)` without `binding=`, precision qualifiers (`lowp`/`mediump`/`highp`), and sampler normalization (`sampler2DShadow`, `sampler2DRect`, `samplerCube`, `isampler2D`, `usampler2D` → `sampler2D`)
  - [x] Added custom sampler auto-binding (`custom_sampler_autobound` → safe `colortex0` fallback slot) plus final catch-all sweep guaranteeing zero unbound `uniform sampler*` lines remain in any emitted `.frag`
  - [x] Bumped version to `0.3.1` across `studio/__init__.py`, `studio/web/index.html`, `studio/server.py`, `studio/mclpack_convert.py`, `studio/converter/pipeline.py`, `studio/converter/glsl_patcher.py`, and fixed stale `Studio v0.2` text in `studio/converter/preprocessor.py`
  - [x] Added regression coverage in `studio/tests/build_family_fixtures.py` (`MakeUp_SEUS_Renewed/composite1.fsh`) and `studio/tests/test_studio.py` (`test_universal_sampler_binding_and_zero_unbound_samplers`) — **`12/12` tests OK** (`15.848s`)
  - [x] Re-converted Photon Shaders: **`PASSED`** (`26` converted, `1` `skipped_by_profile`, `9` `deferred_v05_compute`, `173` deferred, `0` failed; `spirv-opt -O`: `617,564 B → 420,040 B`, `-197,524 B`; `validator.py`: **`True`, `0` errors, `0` warnings**)
  - [x] Write handoff log `docs/agent_logs/2026-12-23_014_studio_v031_universal_sampler_binding.md`
- [x] **Prompt 015 — `MetalRTX Studio v0.4.0` (Self-Healing Compiler Loop & `v0.5` MRT/LUT Codegen):**
  - [x] Real-pack root causes fixed across `photon-src`, `SEUS-Renewed-v1.0.1.zip`, and `MakeUp-UltraFast-9.6.zip`:
    - [x] `OPTIFINE_DEFAULT_CONSTANTS` + pack-wide `_scan_optifine_constants()` + auto-injection of referenced-but-undeclared constants (fixes SEUS `noiseTextureResolution`)
    - [x] `func_selector_enum_macros` preserves `#define TONEMAP_OPERATOR SEUSTonemap` instead of emitting `#define SEUSTonemap 0` (fixes SEUS `final.frag:669`)
    - [x] Deduplicated `in_decls` / `fallback_globals` / `struct_fallback_varyings` (fixes MakeUp `composite.frag:117` `volumetricLightColor` redefinition)
    - [x] Balanced-paren `_rewrite_depth0_samples()` in `msl_compiler.py` (fixes MakeUp `deferred.metal:82` unbalanced `)` on `level(0.0)`)
    - [x] Lowered legacy GLSL 120 `gl_Fog.{color,density,start,end,scale}` in `glsl_patcher.py` and blocked `gl_*` declarations in `auto_repair.py` (fixes SEUS `composite2.frag:1828`)
  - [x] Added deterministic self-healing loop (`studio/converter/auto_repair.py`, up to 4 iterations per pass: `auto_repaired_undeclared`, `auto_repaired_redefinition`, `auto_repaired_binding`, `auto_repaired_type`; isolates unrecoverable passes as `deferred_v06` with passthrough safety fallback if 0 passes convert)
  - [x] Added `runtime_target` (`"v0.5"` default, `"v0.4"` compat) across CLI, server, web UI, `contract.py`, `glsl_patcher.py`, `msl_compiler.py`, `validator.py`, and `pipeline.py`: emits `struct MRTXFragOut` (`[[color(0..7)]]`) + `output_targets` in `v0.5` mode and structured 2D/3D `luts` metadata from `shaders.properties` `texture.*`
  - [x] Bumped version to `0.4.0` across all Studio files, UI, README, and Dockerfile; updated `verify-studio-metal` CI gate in `.github/workflows/build-runtime.yml` to compile both `v0.5` MRT and `v0.4` compat fixtures with `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c` (`>= 12` `.metal` files)
  - [x] Verified: **`14/14` `studio/tests` OK** (`20.282s`); **`photon-src`**: `PASSED` (`26` conv, `5` MRT, `1` skip, `9` compute, `0` v0.6, `0` failed, `0e/0w`, `7` LUTs, `-197,524 B`); **`SEUS-Renewed-v1.0.1.zip`**: `PASSED` (`8` conv, `4` MRT [`v0.5`] / `0` MRT [`v0.4`], `0` v0.6, `0` failed, `0e/0w`, `3` LUTs, `-91,844 B`); **`MakeUp-UltraFast-9.6.zip`**: `PASSED` (`5` conv, `3` MRT, `0` v0.6, `0` failed, `0e/0w`, `5` LUTs, `-50,864 B`)
  - [x] Write handoff log `docs/agent_logs/2026-12-23_015_studio_v04_self_healing_and_v05_codegen.md`
- [ ] `MetalRTX v0.5` follow-ups: native `sampler3D` 3D LUTs (replacing 2D fallback), compute/`imageStore` support (`deferred4`, `composite`, `.csh`), `gbuffers_*` / `shadow` passes, multi-MRT color attachments, live `worldTime`/`rainStrength`/`modelView` uniforms, Nether (`world-1/`) & End (`world1/`) dimension packs

## Phase 3 — `MetalRTX v0.5.0` Runtime & Custom Frame Graph (IN PROGRESS)

### Prompt 016 — `MetalRTX v0.5.0` (MRT Pool, Synth G-Buffer, Live Lighting/Weather & LUTs)

- [x] **8-Target MRT Ping-Pong Pool & Synthetic G-Buffer (`MRTXPackManager.{h,mm}`, `MetalRTXShaders.h`, `MetalRTX.mm`):**
  - [x] Parses `output_targets` (default `["colortex0"]` for `v0.4` compat), `device_target`, `runtime_target`, and `[[color(0..7)]]` slots from `struct MRTXFragOut`
  - [x] Lazy `colortex0..colortex7` `RGBA16Float` `Private` ping-pong pool allocates ONLY referenced slots and releases immediately on pack/Built-in switch
  - [x] Built-in `mrtx_synth_gbuffer_frag` (3 MRT outputs: `colortex0` sanitized color, `colortex1` `gdepth` linear depth + emissive + water/sky mask, `colortex2` `gnormal` NaN-free unit-length view-space normal `* 0.5 + 0.5`) runs for converted Java packs while preserving `mrtx_gbuf_normal_water_fs` for `MetalRTX_Cinema v2.1.0`
  - [x] Final NaN/Inf guard clamp (`safeFinalRGB`) in `mrtx_copy_fs` and `mrtx_composite_fs`; routes pack final output through `mrtx_copy_fs` (zero raw blits)
  - [x] Per-pass compile/PSO isolation (`failedShaderFiles` + `skippedPassCount`) preserved
- [x] **Live Lighting, Weather & Camera Matrix Uniforms (`MetalRTXShaders.h`, `MetalRTX.mm`, `MetalRTXMenu.{h,mm}`):**
  - [x] Preserved `[[buffer(0)]]` `MRTXFrameUniforms` (`368 B`) ABI and added `[[buffer(1)]]` `MRTXExtendedUniforms` (`592 B`) with valid invertible `gbufferProjection`/`ModelView`/previous matrices, `worldTime`, `sunAngle`, `sunPosition`, `moonPosition`, `shadowLightPosition`, `upPosition`, `skyColor`, `fogColor`, `eyeBrightness`/`eyeBrightnessSmooth`, `rainStrength`, smoothly damped `wetness`, `thunderStrength`, `isEyeInWater`, `nightVision`, `blindness`, `frameTimeCounter`, `frameTime`, `frameCounter`
  - [x] Added `Weather Override` (`Auto / Clear / Rain / Storm`) and `Time Override` (`Auto / Noon / Sunset / Night`) controls persisted in `NSUserDefaults`
- [x] **Native 2D & 3D LUT Texture Loader (`MRTXPackManager.mm`):**
  - [x] Parses `luts` (both legacy strings and `v0.4.0` structured objects) with path-traversal protection
  - [x] Loads `.png` (`CGImage` → `MTLTextureType2D` `RGBA8Unorm`) and raw `.dat` (`R8`, `RGB16F`→`RGBA16Float`, `RGBA16F`, `RGBA8` → `2D`/`3D`), with guaranteed `1×1` 2D & `1×1×1` 3D fallbacks
- [x] **`MetalRTX v0.5.0` UI & Verification:**
  - [x] Bumped version banner/badge/literal to `"MetalRTX v0.5.0"` / `"v0.5.0"`, kept non-collapsing `scrollHeightConstraint` (`[120.0, 310.0]`) and tight `Performance` tab, added live telemetry (`Active · <Profile> · <P> passes · <M> MRT · <L> LUTs`)
  - [x] Runtime static audit **PASSED** (`0` errors, `32` unique `mrx_` hooks, `0` banned tokens, `0` global `std::` ctors, balanced C++/ObjC++/MSL, valid JSON, `clang++` `static_assert` `48 / 368 / 592 B` OK); `studio/tests` **`14/14` OK** (`14.786s`)
  - [x] Write handoff log `docs/agent_logs/2026-12-23_016_metalrtx_v05_ultimate_engine.md`
  - [x] Push `main` & test `MetalRTX v0.5.0` on A16 (`iPad15,7`): `MetalRTX_Cinema v2.1.0` clean at 60 FPS; `SEUS-Renewed` compiled 8/8 (black), `SEUS-v11` compiled 3/3 (white), `Complementary` failed `in.texCoord` (3 skipped → magenta), `luts=3(0 loaded)`, profile buttons wrapped mid-word — all root causes diagnosed & fixed in Prompt 017 (`v0.5.1` + `Studio v0.4.1`)

### Prompt 017 — `Studio v0.4.1` & `MetalRTX v0.5.1` (Real-Device Fixes & Fast CI)

- [x] **`Studio v0.4.1`:**
  - [x] Expanded `main0_in` regex + catch-all `in.<alias>` → `in.uv` (`msl_compiler.py`) + static `FullscreenOut` member check (`validator.py`) — fixes `Complementary` `in.texCoord`
  - [x] Mapped `varying vec4 texcoord;` → `vec4(_mrtx_texcoord, 0.0, 1.0)` (`glsl_patcher.py`) — fixes `SEUS-Renewed` & `SEUS-v11` sampling `(0, 0)` everywhere
  - [x] Preserved real `DRAWBUFFERS` indices in `manifest.json` `output_targets` (`pipeline.py`) — fixes `SEUS-Renewed` `46`/`26`/`467`/`67` routing
  - [x] Added `extract_asset_bytes()` (`preprocessor.py`) and bundled real `.png`/`.dat` LUT assets into `.mclpack/textures/...` (`pipeline.py`)
  - [x] Bumped Studio to `0.4.1`; added `test_texcoord_rewrite_validator_vec4_and_lut_bundling` — **`15/15` tests OK** (`20.150s`)
  - [x] 5-pack sweep (`/home/ocean/Downloads`): `Complementary` (`5` conv, `0` `in.texCoord`, `3/3` LUTs), `SEUS-Renewed` (`8/8` conv, `4` MRT, `0` `in.texCoord`, `3/3` LUTs), `SEUS-v11` (`3` conv, `0` `in.texCoord`, `0/0` LUTs; note `10,802x` fixed exposure when `!AVERAGE_EXPOSURE`), `MakeUp` (`5/5` conv, `5/5` LUTs), `photon-src` (`26` conv, `6/7` LUTs) — ALL `PASSED (0e/0w)`, `0` failed, `0` `float2(0.0)` samples in `final.metal`
- [x] **`MetalRTX v0.5.1`:**
  - [x] Clears unseeded referenced `colortex3..7` slots to finite `(0,0,0,1)` each frame, preserves `[[buffer(1)]]` binding, logs `pack_lut_loaded`, and falls back to live `res.worldColor` if `skippedPassCount > 0 && !hasFinalPass`
  - [x] Horizontally scrollable single-line profile bar (`UIScrollView`, intrinsic pill widths, `NSLineBreakByClipping`), tight `Performance` tab (`UIStackViewDistributionFill`, `spacing = 10.0`), bumped `"MetalRTX v0.5.1"` / `"v0.5.1"`
  - [x] Runtime static audit **PASSED** (`0` errors, `0` banned tokens, `0` global `std::` ctors, balanced delimiters, `clang++` `48/368/592 B`)
- [x] **CI Workflow:** `verify-studio-tests` runs on `ubuntu-latest` (~20s); `verify-studio-metal` (`macos-15` `xcrun metal`) is `workflow_dispatch`-only so macOS capacity outages never block `build-runtime`
- [x] Write handoff log `docs/agent_logs/2026-12-23_017_fix_texcoord_luts_seus_and_ui.md`
- [x] Push `main`, inject `build/MetalRTX-v0.5.1.ipa`, re-convert packs with `Studio v0.4.1`, and retest on A16 (`iPad15,7`): **0 compile errors across ALL 5 packs** (`photon-src` 26/26 @ 57 FPS, `SEUS-Renewed` 8/8 @ 41 FPS, `ComplementaryReimagined` 5/5 @ 57 FPS, `SEUS-v11` 3/3 rendering 3D world @ 53 FPS); revealed black-screen/overexposure runtime seeding bugs fixed in Prompt 018 (`v0.5.2`)

### Prompt 018 — `MetalRTX v0.5.2` (Live-Scene Seeding, Shadow-White Defaults, Lit Synth G-Buffer & Exposure/Soft Tonemap)

- [x] **`seedColorMask` & Live-Scene `colortex3..7` Seeding (`MRTXPackManager.h/.mm`, `MetalRTX.mm`):** tracks `writtenSoFarMask` across compiled passes in order (respecting `outputTargets` overrides), logs `seedMask=0x%02x`, and seeds any pre-read `colortex3..7` with Bedrock's live `res.worldColor` via `rgba16fCopyPSO` (`MRTX_SeedLive_C%d`, `pingFlip[i] = true`) instead of black `(0,0,0,1)`
- [x] **Shadow-White & R32Float Depth Fallbacks (`MetalRTX.mm`):** added `1x1` `MTLStorageModeShared` `shadowWhiteTex` (`RGBA16Float` `1.0`) for `shadowtex*`/`shadow`/`watershadow`/`shadowcolor*` (and fallback `noisetex`), plus `depthWhiteTex` (`R32Float` `1.0`) alongside `res.opaqueDepthTex` for `depthtex1`/`depthtex2`/`dhdepthtex*` (never binding `depth2d` `worldDepth` to `texture2d`)
- [x] **Lit Synth G-Buffer (`MetalRTXShaders.h`):** `colortex0` = `(cleanCol, 1.0)`, `colortex1` = `(linearNorm, emissive, skyMask, 1.0)` (non-zero daylight/AO baseline), `colortex2` = `(safeN * 0.5 + 0.5, 1.0)`
- [x] **Pack Exposure & Soft Tonemap (`MetalRTXShaders.h`, `MetalRTX.mm`, `MetalRTXMenu.h/.mm`):** `mrtx_copy_fs` applies `c * gain / (1.0 + c * gain)` when `u.fogIntensity > 0.5` (converted `.mclpack` final presentation only — `MetalRTX_Cinema` & raw copies untouched); compact `Pack Exposure` (`0.10..2.50`, default `1.00`) + `Soft Tonemap` (default `ON`) controls in `Performance` tab persisted in `NSUserDefaults`; bumped `"MetalRTX v0.5.2"` / `"v0.5.2"` / `[MetalRTX v0.5.2]`
- [x] Caught and fixed ARC-banned `@property copyRGBA16F_PSO` → `rgba16fCopyPSO` during static audit
- [x] Runtime static audit **PASSED** (`6 files, 0 errors`, `clang++` `48/368/592 B`, `mrtx_copy_fs` `buffer(0)` OK, `0` banned tokens, `0` stale `v0.5.1`, balanced delimiters) + `studio/tests` **`15/15` OK** (`16.688s`)
- [x] Write handoff log `docs/agent_logs/2026-12-23_018_v052_seed_live_scene_shadow_white_and_tonemap.md`
- [x] Push `main`, inspect real `.mclpack.zip` + iPad A16 logs — revealed `MakeUp` constant-black `final.metal`, `SEUS-R` `128×7680` PNG cap (`loaded=0/3`) & mipmap sampling, and Reinhard flat-gray compression; fixed in Prompt 019 (`v0.5.3` + `Studio v0.4.2`)

### Prompt 019 — `MetalRTX v0.5.3` & `Studio v0.4.2` (Session GPU Probe Logger, `MakeUp` Fix, `SEUS-R` LUTs/Mips & HDR Shoulder)

- [x] **`Studio v0.4.2`:** fixed `_default_for_varying()` (`exposure`/`gamma`/`bright`/`gain`/`sky_luma`/`visible` → `1.0`), added hard validator check rejecting `final` passes with 0 used texture inputs or constant black `float4(0.0, 0.0, 0.0, 1.0)`, added `test_exposure_varying_default_and_validator_rejects_black_final`; **`16/16` tests OK** (`18.189s`); 5-pack sweep `0` errors (`MakeUp final_used=2` with real `colortex1` + `custom_sigmoid`)
- [x] **`MetalRTX v0.5.3` Session Logger & GPU Probe:** `Documents/metalrtx_session_log.txt` (truncated on launch, 1 MB cap) with startup/display/`[PACK]`/`[FRAME_UNIFORMS]`/`[BIND]` blocks + `mrtx_probe_cs` 5-point `access::read` compute probe auto-triggered per `compileToken` & `Dump Frame`
- [x] **`SEUS-R` LUTs, Mipmaps & HDR Shoulder:** raised `loadPNGLut2D()` limit to `16384` (≤16M px) with `textures/` fallback so `128×7680` `RippleAnimation1..3.png` load (`3/3`), added `mipmappedColortexMask` + hardware `generateMipmapsForTexture:`, and switched `mrtx_copy_fs` to ACES-style HDR shoulder only when `peak > 1.0`
- [x] Runtime static audit **PASSED** (`6 files, 0 errors`, `clang++` OK, `0` stale `v0.5.2`, `0` banned tokens, balanced delimiters)
- [x] Write handoff log `docs/agent_logs/2026-12-23_019_v053_session_gpu_probe_and_makeup_lut_fixes.md`
- [x] Push `main`, re-convert packs with `Studio v0.4.2`, inject `build/MetalRTX-v0.5.3.ipa`, and inspect `Documents/metalrtx_session_log.txt` on iPad A16 — probe pinpointed exact `HAS_NAN` passes (`Comp composite4`, `SEUS-R composite`, `photon composite4`), `SEUS-v11` `BGRA8` `final` clamp, corrupted `proj00`/`mv00`, and `noisetex`→`MRTX_ShadowWhite1x1`; fixed in Prompt 020 (`v0.5.4` + `Studio v0.4.3`)

### Prompt 020 — `MetalRTX v0.5.4` & `Studio v0.4.3` (Kill NaNs, Safe Math, Matrix Validation, `RGBA16Float` `final` & `noisetex`→`noise`)

- [x] **`Studio v0.4.3` (`msl_compiler.py`):** injected `_mrtx_finite4`, `_mrtx_powr`, `_mrtx_sqrt`, `_mrtx_rsqrt`, `_mrtx_norm` into every generated `.metal` file and wrapped every fragment/MRT output in `_mrtx_finite4(...)`; **`17/17` tests OK** (`17.588s`); 5-pack sweep `0` errors (`raw_powr=0`, `raw_sqrt` helper defs only, `_mrtx_finite4` on every pass)
- [x] **`MetalRTX v0.5.4` (`MetalRTX.mm`, `MRTXPackManager.mm`, `MetalRTXShaders.h`, `MetalRTXMenu.mm`):** validated `gbufferProjection`/`gbufferModelView` (70° `near=0.05/far=256.0` + identity fallback), rendered non-native `isFinal` into `MTLPixelFormatRGBA16Float`, widened `Pack Exposure` to `0.01..2.50` + `peak > 20.0` log/ACES rolloff, resolved `noisetex`→`noise` LUT first with `MRTX_ProceduralNoise256` fallback
- [x] Runtime static audit **PASSED** (`6 files, 0 errors`, `clang++` OK, `0` stale `v0.5.3`, `0` banned tokens, balanced delimiters)
- [x] Write handoff log `docs/agent_logs/2026-12-24_020_v054_kill_nans_hdr_final_and_noise_lut.md`
- [x] Push `main`, re-convert all 5 packs with `Studio v0.4.3`, inject `build/MetalRTX-v0.5.4.ipa`, and verify `Documents/metalrtx_session_log.txt` on iPad A16 — revealed `fastMathEnabled=YES` stripping `isfinite()`, `SEUS-R` `C1.g=0` cave silhouette, `MakeUp` `colortex1` overwrite, `photon` `colortex8..15` aliasing & `reinhard_inverse` `Inf`, and `SEUS-v11` pre-clamp blowout; fixed in Prompt 021 (`v0.6.0` + `Studio v0.5.0`)

### Prompt 021 — `MetalRTX v0.6.0` & `Studio v0.5.0` (Pack-Aware `gbufferContract`, 16-Slot Pool, `fastMath=NO`, SS Shadows & Deep Per-MRT Probe)

- [x] **Phase 0 Deep Inspection:** read real `gbuffers_terrain`/`deferred`/`composite`/`final` sources across all 5 packs in `~/Downloads/` (`Complementary`, `SEUS-R`, `MakeUp`, `SEUS-v11`, `photon-src`) and recorded exact root causes in log 021
- [x] **`Studio v0.5.0`:** created `studio/converter/gbuffer_analyzer.py` emitting verified `gbufferContract` (`MakeUp` `scene=1`, `Complementary` `norm=4/lm=6`, `SEUS-R` `lm=1 rg/norm=2 oct/mat=3`, `SEUS-v11` `lm=1 gb/recExp=0.9`, `photon` `norm=1 oct/lm=2`), added `_mrtx_log`/`_mrtx_log2`/`_mrtx_acos`/`_mrtx_asin`, `reinhard_inverse` denom guard, `SEUS-v11` `tone_gain_normalized`, and default `--runtime-target v0.6`; **`18/18` tests OK** (`24.248s`), 5-pack sweep `0` errors
- [x] **`MetalRTX v0.6.0`:** disabled fast-math on converted packs (`opts.fastMathEnabled = NO`), expanded lazy pool to 16 slots (`colortex0..15`), added `MRTXSynthGBufferUniforms` (`64 B`), pack-aware 4-MRT `mrtx_synth_gbuffer_frag` (real outdoor skylight + unique `synthDiscardTex` sink), half-res `mrtx_synth_shadow_frag` + `SS Shadows` toggle, `Dimension Override` (`Auto/OW/Nether/End`), and `MetalRTXMenuApplyPackDefaults`
- [x] **Deep Diagnostic Probe (`metalrtx_session_log.txt`):** `[DEPTH_PROBE]` (`depth2d` + `R32F`), `[UNIFORMS_FULL]`, `[BIND]` (inputs + MRT outputs + formats), `16×12` per-MRT `[PROBE]` (`avgRGBA`, `skyRGB`, `terrRGB`, `quadLuma`, `nan`/`inf`/`neg`, auto-flags), and `[POST_COPY]` matching `mrtx_copy_fs`
- [x] Runtime static audit **PASSED** (`6 files, 0 errors`, `clang++` OK, `PP=48 Frame=368 Ext=592 Synth=64`, `0` stale `v0.5.4`, `0` banned tokens, balanced delimiters)
- [x] Write handoff log `docs/agent_logs/2026-12-24_021_v060_pack_gbuffer_16slot_ss_shadows_ultimate_log.md`
- [x] Push `main`, re-convert all 5 packs with `Studio v0.5.0` (`--runtime-target v0.6`), inject `build/MetalRTX-v0.6.0.ipa`, and verify `Documents/metalrtx_session_log.txt` on iPad A16 — revealed MRT ping-pong RW hazard, `Complementary` `BGRA8` PSO vs `RGBA16F` mismatch (`nan=192`), `photon-src` `deferred2` FP16 overflow (`inf=126`), and 4–5× FPS drop from `fastMath=NO`; fixed in Prompt 022 (`v0.6.1` + `Studio v0.5.1`)

### Prompt 022 — `MetalRTX v0.6.1` & `Studio v0.5.1` (MRT Ping-Pong Fix, Bitmask/FP16 Sanitizer, `fastMath=YES` & `[PASS_GRAPH]`)

- [x] **Bug #1 (`MetalRTX.mm`):** fixed MRT ping-pong RW hazard — resolve all inputs before output selection, keep canonical `colortex0..15` reading from `activeColortex[]`, write to `!pingFlip[slot]`, flip & publish `outputs[@"colortexN_<pass>"]` only after `[enc endEncoding]`, and append `[HAZARD_RW_SAME_TEX]` on `[BIND]` if any input pointer equals an output attachment pointer
- [x] **Bug #2A (`MRTXPackManager.mm`):** added `writesColortexPool` so single-target non-final non-native passes writing `colortex0..15` (`Complementary` `composite4`/`composite7`) compile PSOs with `MTLPixelFormatRGBA16Float` instead of `BGRA8Unorm`
- [x] **Bug #2B (`Studio v0.5.1`, `msl_compiler.py`):** added fast-math-proof IEEE-754 bitmask `_mrtx_clean*` / `_mrtx_finite4` with `[-65000.0f, 65000.0f]` FP16 clamp plus clamped `_mrtx_exp` / `_mrtx_exp2` and updated `pow`/`exp`/`exp2` rewrites
- [x] **Bug #2C (`MRTXPackManager.mm`):** restored `opts.fastMathEnabled = YES;` for all packs
- [x] **Defaults & Probe (`MetalRTXMenu.mm`, `MetalRTX.mm`):** defaulted `SS Shadows` to `NO` (one-shot migration `com.metalrtx.v061SSDefaulted`), suppressed false `BLOWN_OUT` on `ss_shadow`, and added zero-overhead 1-frame `[PASS_GRAPH]` recorder covering MCPE + internal `MRTX_*` passes
- [x] Verification: `ABI: PP=48 Frame=368 Ext=592 Synth=64` (0 warnings), hard-rule audit clean (2 historical comments only), **`19/19` tests OK** (`35.362s`), 5-pack real sweep **`0` failures / `0` validator errors** with bitmask+FP16 sanitizer in every `.metal`
- [x] Write handoff log `docs/agent_logs/2026-12-24_022_v061_fix_mrt_pingpong_hazard_fastmath_pass_graph.md`
- [x] Push `main`, re-convert all 5 packs with `Studio v0.5.1` (`--runtime-target v0.6`), inject `build/MetalRTX-v0.6.1.ipa`, and verify `Documents/metalrtx_session_log.txt` on iPad A16 — confirmed `HAZARD_RW_SAME_TEX=0`, `HAS_NAN=0`, `HAS_INF=0`, `MakeUp-UltraFast` 60 FPS & `SEUS-v11.0` 52–60 FPS clean, `photon-src` 26/26 clean; isolated `Complementary` AF error/`composite5` skip and `SEUS-Renewed` `matID=0` terrain wipe (fixed in Prompt 023)

### Prompt 023 — `MetalRTX v0.6.2` & `Studio v0.5.2` (Complementary Full-Screen Fix, SEUS-Renewed Terrain Fix & `[VV_GBUF_PROBE]`)

- [x] **Complementary Reimagined (`glsl_patcher.py`):** removed `#define MC_ANISOTROPIC_FILTERING 0` (eliminated `OPTIFINE_AF_ERROR` / upside-down `beginTextM`, `final.metal` `19,607 → 9,682 B`, `860.0` gone); added `_is_declared_in_active_branch()` (`MC_VERSION=12104` + `brace_depth==0`, killed `inIceCaves` redefinition without breaking `MakeUp` `ditherShift` or `photon` `light_dir`); expanded `_VARYING_DECL_RE` for comma-separated `flat in vec3 upVec, sunVec, eastVec;` (unlocked `deferred1` + `composite5`, **`5 → 7` converted**, `composite6` reads full-screen `colortex3_composite5` instead of `composite4` bloom atlas)
- [x] **SEUS-Renewed (`MetalRTXShaders.h`, `glsl_patcher.py`):** fixed `matOut` (`matID=1/255` land, `6/255` water with `.g=sl`, `0.0` sky — killed sky/cloud terrain wipe) and rewrote `if (matID == ID)` → `if (abs(matID - float(ID)) < 0.5)` (`matid_float_tolerance` on both `composite` & `composite2`)
- [x] **Read-Only `[VV_GBUF_PROBE]` (`MetalRTX.mm`):** zero-dependency 1-frame diagnostic probe sampling `16×12` pixels via `3 KB` staging `MTLBuffer`s for `C0 (RGBA16Uint hex)`, `C1 (RGBA8Unorm)`, `C2 (RGBA16Float)`, `OpaqueDepth` vs `PostWaterDepth`, and `ShadowCascade0 (2048×2048 Depth32Float)` — safely skips `Memoryless`/non-`Store`, logs `mode=Standard (no deferred G-Buffer)` on Standard/Fancy
- [x] Verification: `ABI: PP=48 Frame=368 Ext=592 Synth=64`, `vvHalfToFloat` OK, audit `0` errors (`6` runtime files + zero stale `v0.6.1`/`0.5.1`), **`20/20` tests OK** (`38.344s`), final 5-pack sweep **`0` failures / `0` validator errors / `0` regressions** (`Complementary` `7`, `SEUS-Renewed` `8/8`, `SEUS-v11` `3`, `MakeUp` `5`, `photon-src` `26`)
- [x] Write handoff log `docs/agent_logs/2026-12-24_023_v062_comp_seus_fixes_and_vv_gbuf_probe.md`
- [x] Push `main`, re-convert packs with `Studio v0.5.2` (`--runtime-target v0.6`), inject `build/MetalRTX-v0.6.2.ipa`, and test on iPad A16 — confirmed `6/6` packs `0 NaN / 0 Inf / 0 skipped`, captured VV `metal_frame_dump.json` + `[VV_GBUF_PROBE]`, and isolated Photon quadrant split/`clouds.png`, Complementary bloom `3.52` black-sky/speckles, and SEUS-Renewed giant sun disc (fixed in Prompt 024)

### Prompt 024 — `MetalRTX v0.7.0` & `Studio v0.5.3` (Optional VV Bridge + 3-Pack Root-Cause Fixes)

- [x] **Photon (`glsl_patcher.py`, `pipeline.py`, `MRTXPackManager.mm`):** replaced half-res `colortex6_deferred3` AO read in `composite1` (`fog_transmittance`/`fog_scattering`) with identity `vec3(1.0)`/`vec3(0.0)` (`vl_fog_identity_fallback` matching `(?:_mrtx_tex_)?colortex[67]`), tagged `minecraft:` `clouds.png` as `source_type: "minecraft_builtin"` + `BUILTIN_FALLBACK` (eliminated `MISSING` log noise), and confirmed trailing `colortex0` slots are harmless `_mrtx_unused_tex_*`
- [x] **Complementary (`properties_parser.py`, `glsl_patcher.py`):** stripped `BLOOM_STRENGTH` `10.00` Easter-egg outlier (`max` `10.00 → 0.32`) and clamped `mix(color, blur, clamp(bloomStrength, 0.0, 1.0))` (`bloom_mix_clamped`) to kill negative-extrapolation black sky and neon cyan/yellow speckles
- [x] **SEUS-Renewed (`glsl_patcher.py`):** fixed `_default_for_varying()` so direction `vec3` varyings (`worldSunVector`, `sunVector`, `lightVector`, `worldLightVector`) emit unit-length `vec3(0.3809, 0.8020, 0.4611)` instead of RGB color `(1.0, 0.94, 0.86)` (`|v|=1.617`, which caused the 104° grey sky disc in `RenderSunDisc`)
- [x] **Optional VV Bridge (`MetalRTX.mm`, `MetalRTXShaders.h`, `MetalRTXMenu.{h,mm}`):** preserved Standard mode untouched; added opportunistic VV G-buffer capture (`C0/C1/C2`, `VV_OpaqueDepth` P10, `VV_PostWaterDepth` P12, cached `MRTX_VVShadowCascade0_2DView` from P38 `fragTex[8]`), `mrtx_vv_gbuffer_bridge_frag` (unlit `C1`, world→view `C2` via 48 B `mvRows`, real water depth split), `VV Shadow Bridge` toggle (default `NO`), `[VV Active]` / `[Standard]` pill badge, and one-shot `VV_Gbuf_C0_Hist` + `VV_P38_FragBuf0` (64 floats) probe dumps
- [x] Verification: `ABI: PP=48 Frame=368 Ext=592 Synth=64`, audit `0` errors (`6` runtime files + zero stale `v0.6.2`/`0.5.2`), **`21/21` tests OK** (`41.013s`), 5-pack sweep **`0` failures / `0` validator errors / `0` regressions** (`Complementary` `7`, `SEUS-Renewed` `8/8`, `SEUS-v11` `3`, `MakeUp` `5`, `photon-src` `26`)
- [x] Local toolchain check: Pond OS has no `swift`, `xtool`, or `xcrun` (`build/MetalRTX.dylib` is still `642K` `arm64` from `ci_v062`); `v0.7.0` `.dylib` build awaits CI (`macos-15-intel`)
- [x] Write handoff log `docs/agent_logs/2026-12-24_024_v070_vv_bridge_and_3pack_fixes.md`
- [ ] Push `main` to build `MetalRTX.dylib` `v0.7.0`, re-convert packs with `Studio v0.5.3`, and test Standard + Vibrant Visuals + `Dump Frame` on iPad A16

### Prompt 025 — Re-convert All 5 Packs into `build/converted/` (Studio v0.5.3, `--runtime-target v0.6`)

- [x] Deleted all old entries in `build/converted/` (5 `.mclpack/` dirs + 5 `.mclpack.zip`); originals in `~/Downloads/` (4 zips + `photon-src`, 663 files) verified untouched (identical size/mtime before/after); no source edits, no commit of generated binaries (`build/` gitignored)
- [x] Re-converted all 5 with `python3 studio/mclpack_convert.py --input <pack> --output build/converted --runtime-target v0.6 --zip` (each exit `0`): `ComplementaryReimagined` `7` converted, `SEUS-Renewed` `8/8`, `SEUS-v11` `3`, `MakeUp-UltraFast` `5`, `photon-src` `26` — every pack `PASSED`, **`0` failed / `0` validator errors / `0` warnings**, zip integrity `testzip()=None` for all 5
- [x] Final `.mclpack.zip` for LocalSend: `ComplementaryReimagined_r5_10_1.mclpack.zip` (`215,696 B`), `SEUS-Renewed-v1_0_1.mclpack.zip` (`6,809,862 B`), `SEUS-v11_0.mclpack.zip` (`31,527 B`), `MakeUp-UltraFast-9_6.mclpack.zip` (`192,533 B`), `photon-src.mclpack.zip` (`3,484,437 B`)
- [x] Write handoff log `docs/agent_logs/2026-12-24_025_muse-ember-1.1-free_reconvert_5packs_studio_v053.md`
- [ ] Send the 5 `.mclpack.zip` files via LocalSend → LiveContainer and test with `MetalRTX v0.7.0` on iPad A16

### Prompt 026 — `MetalRTX v0.7.1` (VV `P71`→`P72` Hook + `VV Debug View` X-Ray Mode)

- [x] Fixed `[VV Active]` pass-graph execution trigger (`runtime/Sources/MetalRTX/MetalRTX.mm`): tracks candidate single-draw drawable blits (`P71`) via lazy `vvP71EncMap()` / atomic `vvP71Armed()` fast path (~0.5 ns overhead in Standard mode), executes `MRTX_VVGBufferBridge` → `MRTX_Pack_*` → `MRTX_PackToPostOut` / `MRTX_UpscaleCopy` or `MRTX_PackFinalPresent` (or `MRTX_VVDebugView` when active, or `MRTX_VVSeedWorldColor` for `Built-in` / native packs) right after `P71` ends and before `P72` UI begins
- [x] Added `VV Debug View` 6-option X-ray mode (`Off`, `Albedo`, `Normals`, `Depth`, `Shadow0`, `Lit/Alb`): `MetalRTXMenu.{h,mm}` (`vvDebugView`, `kKeyVVDebugView`, `UISegmentedControl` in Performance tab, reset support), `MetalRTXShaders.h` (`mrtx_vv_debug_view_frag` reusing `PostProcessUniforms` `48 B` ABI), `MetalRTX.mm` (`encodeVVDebugView`, `vvDebugViewPSO`, first-matching `RG11B10Float` P38 snapshot into `vvLitHDRCopyTex` only when `vvDebugView == 5`)
- [x] Fixed VV `[PROBE]` / `[DEPTH_PROBE]` depth source (`probeDepthTex` using `vvPostWaterDepthRaw` / `vvOpaqueDepthRaw` and `vvOpaqueDepthTex` when `useVVBridge`) and added `recordInternalPassForFrameDump()` so `MRTX_*` passes appear in `metal_frame_dump.json` during `Dump Frame`
- [x] Bumped runtime version strings cleanly from `v0.7.0` → `v0.7.1` across all 6 runtime files; kept `studio/` and `[Standard]` mode untouched; verified `ABI OK: PP=48 Frame=368 Ext=592 Synth=64` (`clang++ -std=c++17 -Wall -Wextra -Werror`), `MetalRTXSettingsSnapshot fields=16 init_items=16`, `draw_hooks=6 vvP71RecordDraw_calls=6`, `bad_globals=0`, zero ARC-banned `@property` names, zero bare `typeof(`, zero drawable blits, zero stale `v0.7.0`
- [x] Write handoff log `docs/agent_logs/2026-12-24_025_v071_vv_hook_and_debug_view.md`
- [x] Build `MetalRTX.dylib` `v0.7.1` via CI (`macos-15-intel`), inject `build/MetalRTX-v0.7.1.ipa`, transfer via LocalSend → LiveContainer, and verify `[VV Active]` `MRTX_*` passes (`P80–P93`) + `Depth` debug view on iPad A16 (uncovered 3 capture bugs fixed in `v0.7.2`)

### Prompt 027 — `MetalRTX v0.7.2` (VV G-Buffer Lock, `Shadow0` `R32Float` Fix, `depthtex0` & `P78` `vvLitHDR`)

- [x] Locked `VV_Gbuf_C0/C1/C2` strictly to full-res `2D` exact-format textures (`isExactVVGbuf2D`: `>=1024×512`, `MTLTextureType2D`, exact `gbufW×gbufH`, exact `RGBA16Uint`/`RGBA8Unorm`/`RGBA16Float`) in both `P06–P11` capture and `vvInspectFragmentTexture()` (called from `mrx_setFragmentTexture` and `mrx_setFragmentTexturesRange`), stopping `P60`'s `32×32 RGBA8Unorm` and `390×271 2DArray` from overwriting `C1`/`C2`
- [x] Fixed `P47` deferred lighting detection (`2` `RG11B10Float` color outputs were previously skipped by `!descriptor.colorAttachments[1].texture`), added `vvLightingActive()` fast gate to capture the first `2048×2048 Depth32Float 2DArray` cascade (`ensureVVShadowSlice0View` + `ensureVVShadowR32Copy` → `MRTX_VVShadowCascade0_R32F`), switched `mrtx_vv_debug_view_frag` `Shadow0` (`mode == 4`) to `texture2d<float>` with contrast stretch `clamp((sd - 0.5) * 2.5, 0.0, 1.0)`, and ensured `VV Shadow Bridge` ON sets `vvShadows=1` and binds `MRTX_VVShadowCascade0_R32F` to `shadowtex0/1`
- [x] Bound `depthtex0` in VV mode strictly to `MRTX_VVPostWaterDepth_R32F` (`res.vvPostWaterDepthTex`, fallback `vvOpaqueDepthTex` → `depthWhiteTex`, never raw `D32F_S8`), and tracked the final full-res `RG11B10Float` pass (`P78`, right before `P79` blit) for `Lit/Alb` (`vvDebugView == 5`), removing `vvLitHDREncoderPtr` / `vvMaybeCaptureLitHDROnEnd`
- [x] Bumped all 6 runtime files to `v0.7.2` (`studio/` and `[Standard]` mode untouched); verified `AUDIT PASSED: 0 errors across 6 runtime files`, `ABI OK: PP=48 Frame=368 Ext=592 Synth=64`, `MetalRTXSettingsSnapshot fields=16 init_items=16`, zero stale `v0.7.1`/`v0.7.0`
- [x] Write handoff log `docs/agent_logs/2026-12-24_026_v072_vv_gbuffer_shadow_capture_fix.md`
- [x] Build `MetalRTX.dylib` `v0.7.2` via CI (`macos-15-intel`), inject `build/MetalRTX-v0.7.2.ipa`, transfer via LocalSend → LiveContainer, and verify full-res VV G-buffer (`P06–P10`), `P11/P20` `R32F` depths, `P43` `Shadow0` (`vvShadows=1`), and `P74` HDR on iPad A16 (pinpointed unlit bridge, `MRTX_SeedLive_C*` pollution, `camPos`/matrices, and `Time Override` clipping fixed in `v0.7.3`)

### Prompt 028 — `MetalRTX v0.7.3` (Phase 2A: Real VV Lit HDR Bridge, Live `camPos`/Matrices, Clean Seeding & UI Fix)

- [x] **Real Lit HDR + Per-Pixel Lightmap (`MetalRTX.mm`, `MetalRTXShaders.h`):** renamed `vvLitHDRCopyTex` → `vvLitHDRTex` and copied final full-res `P74` `RG11B10Float` every `[VV Active]` frame (not only `vvDebugView == 5`); bound `vvLitHDR [[texture(5)]]` + `mvRows[2].w` flag into `mrtx_vv_gbuffer_bridge_frag` (`o0` = guarded `cleanLit` with albedo fallback; `o1` = per-pixel `skyLight` `[0.05..1.0]` / `1.0` sky at `d>=0.9999` + conservative warm-excess `blockLight` `[0..1]`); added `[VV_BRIDGE_STATS]` logging for `o0` & `o1`
- [x] **Stop `MRTX_SeedLive_C*` Pollution (`MetalRTX.mm`):** in `[VV Active]` (`useVVBridge`), skips contract slots and clears all non-contract referenced `colortex` slots to `(0, 0, 0, 0)` via `MRTX_Clear_C*` instead of copying scene color; `[Standard]` mode untouched
- [x] **Live VV `camPos` + Matrix Scanner + 128-Float Probe (`MetalRTX.mm`):** extracts live `-camPos` from `P43 fragBuf[0][4..6]` (validated against `gbufW/gbufH` `[20..21]` ±2px), scans `P06 vb[0..3]` & `P43 fb[0..2]` for `Projection` (column/row-major, Metal std-Z / rev-Z → OpenGL `[-1,1]`) and proper non-identity orthonormal `ModelView` 3×3 rotation, logs `vvCamLive=%d`, and emits one-shot `[VV_BUF_PROBE]` (first 128 floats + `MatrixMatch` per slot with `diagLoggedMask`) on first active VV frame and `Dump Frame`
- [x] **Performance Tab Layout Fix (`MetalRTXMenu.mm`):** wrapped `perfTab` in `perfScrollView` (`UIScrollView`, `perfMatchH` `DefaultHigh`), added `UILayoutPriorityRequired` vertical hugging & compression resistance + trailing anchors + `6pt` label-to-segment gap (`spacing = 10pt`) across `Render Scale`, `Weather Override`, `Time Override`, `VV Debug View`, and `Dimension Override`
- [x] Bumped all 6 runtime files to `v0.7.3` (zero stale `v0.7.2`/`v0.7.1`/`v0.7.0`, `studio/` untouched); verified `ABI OK: PP=48 Frame=368 Ext=592 Synth=64`, **`MATRIX TESTS PASSED (4/4)`** (caught & fixed RH/LH Metal std-Z sign bug in unit test!), and `AUDIT PASSED: 0 errors across 6 runtime files`
- [x] Write handoff log `docs/agent_logs/2026-12-24_027_v073_vv_bridge_matrices_and_seed_fix.md`
- [x] Build `MetalRTX.dylib` `v0.7.3` via CI (`macos-15-intel`), inject `build/MetalRTX-v0.7.3.ipa`, transfer via LocalSend → LiveContainer, and verify `SEUS-v11.0`/`Complementary`/`photon` night scenes, 0 `MRTX_SeedLive_C*`, clean Performance tab scrolling, live `camPos` (`vvCamLive=1`), and `P43_FragBuf0[72..127]` shadow cascades on iPad A16 (pinpointed 5 remaining parity gaps fixed in `v0.7.4`)

### Prompt 029 — `MetalRTX v0.7.4` (Phase 2B: Full VV Java Shader Parity & Multi-Pack Graphical Overhaul)

- [x] **`P06` G-Buffer Capture & Validated Matrices (`MetalRTX.mm`):** stopped `vvP06EncoderPtr()` from latching onto `P05` (`MTLLoadActionClear`, 0 draws); latches onto `MTLLoadActionLoad` full-res passes (`P06+`) until both `Projection` and `ModelView` match; wired `mrx_setVertexBuffer`, `mrx_setVertexBuffersRange`, `mrx_setVertexBufferOffset` (cached `p06VertexBufs[4]`), and `mrx_setVertexBytes`; added FOV `[25°..135°]`, `near ∈ (0, 10)`, aspect `±15%`, `invProj*proj≈I`, non-identity `det(R) ∈ [0.92..1.08]`, and sane-`up` validation
- [x] **Cubemap-Shift Carry-Forward (`MetalRTX.mm`):** added `isVVCubemapSize()` rejecting `256/128/64/32/16` square passes everywhere; persisted `carriedVVCamPos`/`Proj`/`View`/`ShadowMat` up to `30` stale frames (`vvCamStaleFrames`), reset only when `!wasVV`; logs `vvCamLive`, `vvCamStale`, `vvShadowMatLive` in `[UNIFORMS_FULL]`
- [x] **Adaptive Pre-Exposure HDR & Openness `o1(lm)` (`MetalRTX.mm`, `MetalRTXShaders.h`):** added 1-thread `mrtx_vv_exposure_cs` compute sampler (`vvExpReadbackBuf`, zero stall) + `computeVVAdaptiveExposureAndEye()` (`[1.0..14.0]` EMA, day/night/sunset targets, highlight cap `8.0/maxLit`, live `eyeBrightness`/`eyeBrightnessSmooth` `0..240`); fed `expGain` via `mvRows[0].w` into `mrtx_vv_gbuffer_bridge_frag` (decoupling outdoor `skyLight` from raw `0.022` pre-exposure radiance so outdoor terrain keeps `0.6..1.0` sky openness even at night, gating `blockLight` warm excess at `litLum > 0.15`); logged `vvExpGain` / `expGain` in `[UNIFORMS_FULL]` and `[VV_BRIDGE_STATS]`
- [x] **Persistent `colortexN.clear = false` History Buffers (`MRTXPackManager.{h,mm}`, `MetalRTX.mm`):** parsed explicit `manifest.json` (`colortex_clear`/`clear`/`persistent_colortex`/per-pass `clear`), `shaders.properties`/GLSL `clear=false` directives, and auto-detected non-contract feedback slots (`seedColorMask & writtenSoFarMask & ~contractMask`); preserves textures and `persistentPingFlipMask` across frames, clears once on load/resize/dimension change (`MRTX_ClearOnce_C*`), logs `persistent (clear=false)=0x... [...]` on pack load
- [x] **Live Shadow Cascade 0 Matrix + Uniform Contract Parity (`MetalRTXShaders.h`, `MetalRTX.mm`):** added `MRTXShadowUniforms` (`256 B` at `[[buffer(2)]]`, keeping `PP=48 Frame=368 Ext=592 Synth=64` untouched!), `tryExtractVVShadowCascade0()` scanning `P43_FragBuf0[72..127]` with synthetic ortho fallback (`makeOrthoShadowMatrices`), continuous smooth HDR shoulder in `mrtx_copy_fs` + `mrtxPostCopyChannel` (zero discontinuity at `peak=1.0`), verified `depthtex0` → `MRTX_VVPostWaterDepth_R32F` & `depthtex1/2` → `MRTX_VVOpaqueDepth_R32F`, camera-rotated `sunPosition`/`moonPosition`/`upPosition`, and true previous-frame reprojection matrices
- [x] Bumped all 6 runtime files to `v0.7.4` (`studio/` & `[Standard]` mode untouched); verified **`ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256`**, **`ALL 7/7 UNIT TESTS PASSED`**, and **`STATIC AUDIT: PASSED (0 errors across 6 runtime files)`**
- [x] Write handoff log `docs/agent_logs/2026-12-24_028_v074_vv_full_java_shader_parity.md`
- [ ] Build `MetalRTX.dylib` `v0.7.4` via CI (`macos-15-intel`) — superseded by `v0.8.0` below

### Prompt 030 — `MetalRTX v0.8.0` (Verified VV G-Buffer Decoder, `_Global` Matrix Lock, Safe Pass Skip & `[GEOM_RUNTIME_CHECK]`)

- [x] **Exact Verified VV G-Buffer Decoder (`MetalRTXShaders.h`, `MetalRTX.mm`):** added verbatim `VVGBufferDecoded`, `decodeOctahedralNormal`, and `decodeVVGBuffer` from `/home/ocean/re_work/METALRTX_V2_RE_SPEC.md` §2; switched `mrtx_vv_gbuffer_bridge_frag` to integer `.read()` texel reads on `C0` (`RGBA16Uint`: `roughness`/`emissive`/RGBM `blockLightRGB`/`skyLight`), `C1` (`RGBA8Unorm`: true unlit `albedo.rgb` + `metalness`/`subsurface`), and `C2` (`RGBA16Float`: octahedral world→view normal via exact column-major `u_view` at `[[buffer(1)]]` + `motionUV`); added `bridgeMeta` (`[[buffer(2)]]`) and `vvMCEntityZeroTex` (`1×1 R8Uint` at `[[texture(6)]]`), VV-only `SEUS-Renewed` spheremap normal encoding (`normalEncodingMode=3`, matching `SEUS-Renewed/shaders/Common.inc`), `mc_Entity` mapping (`0=sky, 1=terrain, 2=foliage, 5=entity, 6=water`), and expanded `[VV_BRIDGE_STATS]` for `o0..o3`
- [x] **Exact Verified `_Global` Camera & Shadow Matrix Lock (`MetalRTX.mm`):** added `tryExtractVVGameplayProj` (`proj[1][1] ∈ (1.0, 2.0)`, FOV `[50°..110°]`, locking `75.0°` and rejecting `121°`/UI/ortho), `tryExtractVVGlobalP06` (`0x1c0/0x200/0x250/0x290/0x2d0/0x310/0x350` + fragment `0x000/0x010`), and `tryExtractVVDirectionalLightingPass` (`0x160/0x5e0/0x800` + optional `0x0d0/0x4d0/0x5a0/0x890`, `byteLen` no longer truncated at 512 B); hooked `P06` fragment buffers and `DirLight` `setFragmentBufferOffset`; feeds `MRTXShadowUniforms` (`[[buffer(2)]]`, `256 B`) with ortho fallback; logs winning source, byte offset, vertical FOV, and `vvShadowMatLive` in `[UNIFORMS_FULL]`
- [x] **Safe Signature-Based Redundant-Pass Skip (`MetalRTX.mm`, `MetalRTXMenu.{h,mm}`):** added `VVPassClass` / `classifyVVPass()` enforcing Critical Overrides #1 & #2 — NEVER skips `P42` (`WaterPrepass :: DoWaterSurfaceBuffer`), `P43` (`WaterPrepass :: DepthAndNormal` / any full-res `D32F_S8`), `P18` (`2048×2048 D32F`), `P69–P70` (`CompositeTonemap`), or `P71–P73` (UI/HUD/atlas); skips draws only (after capturing `DirectionalLightingPass` `0x160`/`0x800` & `shadowtex0`) when `skipRedundantVVPasses` ON (default `NO`), `shadersEnabled`, `vvDebugView==0`, and a Java shader pack with `hasFinalPass && needsSynthGBuffer` is active; refreshed `MRTX_VVPostWaterDepthCopy` right after `P42`/`P43`; added `Skip Redundant VV` toggle (17 fields in `MetalRTXSettingsSnapshot`, all 3 initializers match)
- [x] **1-Shot Runtime Verification Hook (`MetalRTX.mm`):** swizzled `MTLDevice newRenderPipelineStateWithDescriptor:error:` & `newRenderPipelineStateWithDescriptor:options:reflection:error:` (exact `MTLAutoreleasedRenderPipelineReflection *` signature) and ring-buffer offset tracking; emits one-shot `[GEOM_RUNTIME_CHECK frame=60]` into `metalrtx_session_log.txt` recording live pass indices, `MTLVertexDescriptor` strides/offsets, and `vbOff`/`fbOff` bases
- [x] Bumped all 6 runtime files to `v0.8.0` (`studio/` & `[Standard]` mode untouched; zero stale `v0.7.x`); fixed 10 `-Wunused-const-variable` warnings caught by `-Werror` and triple-pointer typo on `mrx_newRenderPipelineStateOpts`; verified **`ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256`**, **`ALL 8/8 UNIT TESTS PASSED`**, **`MetalRTXSettingsSnapshot fields=17 init_items=17`**, and **`STATIC AUDIT: PASSED (0 errors across 6 runtime files, studio/ diff empty)`**
- [x] Write handoff log `docs/agent_logs/2026-12-24_029_v080_vv_verified_gbuffer_and_matrices.md`
- [x] Scope-hoist hotfix (`MetalRTX.mm`): hoisted `markDirLightCapture` and `skipThisPassDraws` to `mrx_renderCommandEncoderWithDescriptor` function scope (lines 6613–6614; `leaked_after_if=[]`, `STATIC AUDIT: PASSED`; log `docs/agent_logs/2026-12-24_030_gemini-helium-xhigh_fix_v080_flag_scope.md`)
- [ ] Build `MetalRTX.dylib` `v0.8.0` via CI (`macos-15-intel`), inject `build/MetalRTX-v0.8.0.ipa`, transfer via LocalSend → LiveContainer, and verify `SEUS-Renewed-v1.0.1` (+ other 4 packs) with `Skip Redundant VV` OFF vs ON + inspect `[GEOM_RUNTIME_CHECK frame=60]` on iPad A16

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

### Prompt 031 — `Studio v0.6.0` (Real GLSL→SPIR-V→MSL v0.8 Pipeline & SEUS-Renewed-v1.0.1 Fix)

- [x] **Root-cause audit (`studio/` only; `git diff runtime/` = 0 B):** proved 6 causes of `SEUS-Renewed-v1.0.1` failure on live iPad v0.8.0 (`composite o0:C4` = `(0,0,0.5,0.5)` from `noisetex` under `ClampToEdge`; `composite2 o1:C6` = `0.0112` from zeroed `.vsh` `skySHR/G/B` + `timeNoon` + missing `[[buffer(1)]]`/`[[buffer(2)]]`; `gdepthtex` misbound to `colortex0`; `shadow2D` dropped `refZ` + custom shadow distortion mismatch; `normalEncoding` misreported as `octahedral`; `depthtex0` VV `R32Float` type parity).
- [x] **Verified Pond OS toolchain:** `glslangValidator 11:16.7.0`, `spirv-cross vulkan-sdk-1.4.370.0`, `spirv-opt SPIRV-Tools v2026.5`, `clang++ 23.1.7`, `python3 3.14.10`, `pcpp`.
- [x] **Upgraded `studio/` to `v0.6.0` (`runtime_target="v0.8"` default):**
  - `contract.py`: exact `MRTXExtendedUniforms` (`592 B`, `[[buffer(1)]]`) & `MRTXShadowUniforms` (`256 B`, `[[buffer(2)]]`), `IRIS_UNIFORM_MAP_V08`, `gdepthtex`/`depthtex`→`depthtex0` & `shadowtex`→`shadowtex0` aliases, tightened `FORBIDDEN_GLSL_LEFTOVERS`.
  - `vsh_lifter.py` (NEW): lifts `.vsh` `main()` varyings into `void _mrtx_eval_vsh_varyings()` (Allman braces, arity-aware `_mrtx_vsh_` helper dedup, compound `texcoord` strip, `3×4` SH hemisphere loop for `composite2`/`composite3`).
  - `glsl_patcher.py` & `msl_compiler.py`: preserve distinct `[[buffer(0..2)]]`, `_mrtx_shadow2D` software depth compare (`coord.z <= d`), `fract()` `noisetex` repeat wrap, `vv_shadow_linear_ortho` bypass, `depthtex0` as `texture2d<float>` on `v0.8` (`depth2d<float>` on `v0.4`–`v0.6`).
  - `gbuffer_analyzer.py` & `validator.py`: emit `"seus_spheremap"`, validate `MRTXExtendedUniforms`/`MRTXShadowUniforms`, require `[[buffer(2)]]` on shadow-sampling passes, reject `return float4(0)` stubs.
  - Bumped `studio/__init__.py`, `pipeline.py`, `preprocessor.py`, `mclpack_convert.py`, `server.py`, `web/index.html` to `0.6.0`.
- [x] **Reconverted & verified `SEUS-Renewed-v1_0_1.mclpack.zip`:**
  - Path: `/home/ocean/.gemini/antigravity/worktrees/MetalRTX/upgrade_metalrtx_studio/build/converted/SEUS-Renewed-v1_0_1.mclpack.zip` (`6.6M`, `8/8` passes converted, `4 MRT`, `0 auto-repaired`, `0 deferred v0.6`, `0 failed`, `spirv-opt` `363064 B -> 249368 B`, `3/3` LUTs bundled, `normalEncoding="seus_spheremap"`).
  - Automated `.metal` audit: `Total bad files: 0`.
  - Host C++17 ABI check (`clang++ -std=c++17 -Wall -Wextra -Werror` vs `runtime/Sources/MetalRTX/MetalRTXShaders.h`): `ABI CHECK PASSED: 107 static_asserts verified`.
  - Full test suite: `python3 -m unittest discover -s studio/tests -v` → **`Ran 22 tests in 25.133s — OK`**.
- [x] Write handoff log `docs/agent_logs/2026-12-24_031_gemini-helium-high_studio_v060_seus_renewed.md`
- [ ] Transfer `build/converted/SEUS-Renewed-v1_0_1.mclpack.zip` via **LocalSend → LiveContainer** onto iPad A16 (`MetalRTX v0.8.0`) and verify live `composite` `C4`, `composite2` `C6`, `[[buffer(2)]]` shadows, and `depthtex0` `texture2d<float>`.

### Prompt 032 — Plan B Guardrails & Standard Material Spec

- [x] Created `docs/PLAN_B_STANDARD_SPEC.md` from `/tmp/audit_plan_b.out` (`SANITY checked=13842 mismatches=0`) covering standard `RenderChunk`, `Sky`/`SunMoon`/`Stars`/`Clouds`/`Actor`/`ActorTint`/`ItemInHandColor`/`Particle`/`UI` tables, zero-false-positive classifier (`P03`/`P04`/`P10` vs `P13` UI), Shadow Feasibility, and Phase 1 Hook Blueprint.
- [x] Verified `.opencode/commands/verify.md` already has `mkdir -p /tmp/opencode` before `abi_check.cpp`.
- [x] Created handoff log `docs/agent_logs/2026-12-25_032_plan_b_setup_and_spec.md`.

### Prompt 033 — Plan B Phase 1A: Standard RenderChunk Shader & Draw Uniforms

- [x] Added `PlanBDrawUniforms` (`64 B`, `alignas(16)`, `static_assert` size + alignment) with `mode` (`0=Off, 1=Albedo, 2=Normals, 3=SunLit`), `isAlphaTest`, `alphaRef`, `pad`, `sunDirWorld`, `sunColor`, `ambientColor`.
- [x] Added standalone `kPlanBRenderChunkMSL` matching `docs/PLAN_B_STANDARD_SPEC.md`: 4 non-instanced `RenderChunk` attrs, 992 B vertex `_Global` (`u_view@0x030`, `SubPixelOffset@0x070`, `u_model[0]@0x140`, `u_proj@0x310`), `transpose(u_proj)` jittered column `.z`, fragment `s_LightMapTexture(0)`/`s_MatTexture(1)`, alpha-test discard, guarded `cross(dfdx,dfdy)` flat normal, Albedo/Normals/SunLit outputs.
- [x] Existing uniform sizes untouched (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256`); C++17 ABI check PASS, `22/22` unit tests OK, numeric dry-run PASS.
- [x] Handoff log `docs/agent_logs/2026-12-25_033_plan_b_phase1a_shaders.md`.

### Prompt 034 — Plan B Phase 1B: RenderChunk Hook, PSO Cache & Draw Uniforms

- [x] Added lock-protected Bedrock `MTLRenderPipelineState` descriptor cache in `mrx_newRenderPipelineState` / `mrx_newRenderPipelineStateOpts` (vertexDescriptor copy, color/depth/stencil formats, sampleCount, blend state, 4-attribute flag).
- [x] Added lazy `kPlanBRenderChunkMSL` compile on the active device and cached one Plan B PSO per matched Bedrock PSO (cloning cached vertex layout/formats/blending, swapping only vertex+fragment functions; never rebuilt per draw).
- [x] Added `mrx_drawIndexed` hook active only when Plan B mode is 1/2/3 (default Off): matches 16x16 frag texture 0, >=256x256 frag texture 1, vertex buffer 0 length >=992, and cached 4-attribute descriptor; builds `PlanBDrawUniforms` (mode, alpha test on P04 `worldPassIndex == 3` with `alphaRef = 0.5f`, toward-sun from fragment `_Global` `0x050`/`0x060`, clean daytime sun/ambient), binds at `[[buffer(0)]]`, invokes original draw, and restores original PSO and fragment buffer 0 immediately.
- [x] Added Plan B HUD cycle toggle (`Plan B: Off / Albedo / Normals / SunLit`, persisted under `com.metalrtx.planBMode`, default Off) and throttled `[PLAN_B]` telemetry every ~120 frames with `mode`, `hookedDraws`, `skippedDraws`, `psoCacheSize`, `sunDir`.
- [x] Verification PASS: C++17 ABI check OK, `22/22` unit tests OK, static audit balanced delimiters + exact entry names/buffer index match + zero `kP06Off*` inside Plan B block.
- [x] Handoff log `docs/agent_logs/2026-12-25_034_plan_b_phase1b_hook.md`.

### Prompt 035 — Phase 1C: Sodium/Iris Settings HUD Redesign

- [x] Inventoried every existing runtime UI control and preserved all 17 `MetalRTXSettingsSnapshot` settings, active pack selector/profile/dynamic pack options, rescan/reload, Dump Frame, Reset Defaults, FPS/VV telemetry pill, and Plan B mode.
- [x] Rebuilt `runtime/Sources/MetalRTX/MetalRTXMenu.mm` in a Sodium/Iris-style two-column layout: smoked `rgba(10,12,16,0.82)` panels, sharp `0–2pt` corners, `1pt` dark borders/dividers, bold monospaced typography with subtle `1pt` dark text shadow, `2pt` active-section accent bar, and square green-check / red-X toggle checkboxes.
- [x] Left sidebar: live `Search...` field filtering all settings across sections, grouped nav (`MetalRTX` -> General / Plan B / Quality, Shader Packs, Display & UI, Diagnostics), and pack status footer. Right panel: `UIScrollView` with `• <Section>` header and tight single-row label + stepper/checkbox/slider/action controls.
- [x] Added working `GUI Scale` setting (`Auto`, `0.75x`, `1.0x`, `1.25x`, `1.5x`) persisted at `com.metalrtx.guiScale`; `Auto` derives scale from the shorter safe screen dimension. Overlay root tracks `safeAreaInsets` / bounds changes from rotation and iPad split resize, relayouts live, clamps panel to safe area, and keeps row heights `>= 34pt`.
- [x] Paired Plan B control (`Plan B Mode`: Off / Albedo / Normals / SunLit) through new `MetalRTXSetPlanBMode` runtime bridge persisted at `com.metalrtx.planBMode`; removed the old duplicate floating Plan B button from `MetalRTX.mm`. Reset Defaults resets Plan B, GUI Scale, settings, and active pack defaults.
- [x] Verification PASS: C++17 ABI check (`ABI_CHECK_PASS`), `22/22` unit tests OK, static Obj-C++ UI audit PASS (balanced delimiters, `@implementation`/`@end`, all `@selector` targets defined, `safeAreaInsets` + `guiScale` relayout paths, zero placeholder/TODO controls).
- [x] Handoff log `docs/agent_logs/2026-12-25_035_sodium_iris_hud_redesign.md`.

### Prompt 036 — HUD Touch Passthrough Fix

- [x] Root cause: full-screen `MRTXOverlayRootView` was added on top of Minecraft's key window with `userInteractionEnabled = YES` and no `hitTest:withEvent:` override, so it swallowed every touch even while the menu panel was hidden.
- [x] Added strict `hitTest:withEvent:` passthrough on `MRTXOverlayRootView`: closed menu returns `nil` everywhere except inside the floating `MRTX` pill button; open menu hits panel, pill, and full-screen backdrop only.
- [x] Added dimming backdrop view with tap-to-close; `backdrop.hidden = YES` and `backdrop.userInteractionEnabled = NO` whenever closed, and kept overlay out of `makeKeyAndVisible`/key-window stealing.
- [x] Verification PASS: static Obj-C++ UI audit PASS (`hitTest_passthrough=true`, `backdrop_closed_gating=true`, `makeKeyAndVisible=0`, all selectors defined, balanced delimiters), `python3 -m unittest discover -s studio/tests -v` **22/22 OK**.

### Prompt 037 — Phase 1D: Plan B Runtime Reliability, Diagnostics & CI Metal Fix

- [x] Added pure C++17 `runtime/Sources/MetalRTX/MetalRTXPlanBClassifier.h` (`PlanBDrawSignature`, `PlanBMatchResult`, `classifyPlanBDraw`) with zero Obj-C/Metal imports; handles empty draws, VV MRT detection, depth-less HUD draws, texture-size mismatches, and 4 MB ring-buffer/standalone buffer checks (live Standard delta 992 within [960, 1280]).
- [x] Wired `classifyPlanBDraw(...)` into `planBMaybeHookIndexedDraw` and cached descriptor colorAttachmentCount/hasDepth; added exported live diagnostics counters `gPlanBLastFrameHookedDraws`, `gPlanBTotalPsoCached`, `gPlanBPsoCompileStatus` (`0/1/-1`), and `gPlanBDetectedVV` via `MetalRTXPlanBGetDiagnostics` / `MetalRTXPlanBGetMode`.
- [x] Enforced strict mutual exclusion when Plan B mode is 1/2/3: bypasses world offscreen redirect, `MRTX_SynthGBufferPrePass`, `MRTX_VVGBufferBridge`, `MRTX_Pack_*` / `MRTX_PackFinalPresent`, built-in post-process, `executePostProcessOnCommandBuffer`, `executePackOnCommandBuffer`, and legacy VV post-process/pass-skipping. Guarded legacy VV depth copies too.
- [x] Hooked all 4 `MTLDevice` render pipeline creation methods including `newRenderPipelineStateWithDescriptor:completionHandler:` and `newRenderPipelineStateWithDescriptor:options:completionHandler:`; added `[PLAN_B]`, `[PLAN_B_PSO]`, and `[PLAN_B_COMPILE]` session-log + NSLog lines (120-frame throttle plus immediate on mode change/compile error/PSO build).
- [x] Added live 1-line Plan B diagnostic label in the Plan B menu section (0.25s timer while open, invalidated when hidden): VV warning, Standard Mode OFF, or `Standard | Hooked: %u draws | PSO: %s | Cache: %u`; preserved `hitTest:withEvent:` passthrough and zero placeholder controls.
- [x] Added `runtime/tests/test_planb_classifier.cpp` covering Standard RenderChunk, VV MRT, depth-less HUD, sky/entity texture mismatch, wrong ring-buffer delta, empty draw, and standalone buffers.
- [x] Fixed `verify-studio-metal` CI: added `-Wno-unused-function` to `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror` so `static inline` helpers in generated `.metal` files do not fail `-Werror`.
- [x] Verification PASS: C++17 classifier test PASS, ABI struct check PASS (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256`), `22/22` unit tests OK, static Obj-C++ audit PASS.
- [x] Handoff log `docs/agent_logs/2026-12-25_037_deepseek-v4.1-flash-free_planb_reliability_diagnostics.md`.

### Prompt 038 — Plan B Review Fixes: Ring-Buffer SunDir Offset & MSL Atlas Sampler

- [x] `runtime/Sources/MetalRTX/MetalRTX.mm`: restricted the 0x060 (`kPlanBFragOffLightDir1040`) sunDir offset to buffer lengths in `[1024, 1280]`; Bedrock's 4 MB ring buffer now correctly uses 0x050 (`kPlanBFragOffLightDir960`).
- [x] `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`planb_renderchunk_fs`): removed unused `sampler samp [[sampler(0)]]` parameter; defined `constexpr sampler atlasSamp(mag_filter::nearest, min_filter::nearest, mip_filter::linear, address::clamp_to_edge);` inside the function and sample `s_MatTexture.sample(atlasSamp, matUV)`. `s_LightMapTexture` is not sampled in this function.
- [x] Verification PASS: C++17 classifier test (`PLANB_CLASSIFIER_TESTS_PASS`), ABI struct sizes (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64`), studio tests `22/22 OK`, static surgical audit PASS, `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_038_deepseek-v4.1-flash-free_planb_ring_offset_atlas_sampler.md`.

### Prompt 039 — Apple Clang Fix: MTLRenderPipelineReflection Class Type

- [x] `runtime/Sources/MetalRTX/MetalRTX.mm` (`mrx_newRenderPipelineStateOptsCompletion`): replaced all 4 occurrences of `id<MTLRenderPipelineReflection>` with `MTLRenderPipelineReflection *` (class, not protocol).
- [x] Grep audit: `rg -n "id<MTLRenderPipelineReflection>" runtime` has 0 matches; `MTLRenderPipelineReflection *` present in the completion hook.
- [x] `git diff --check` clean; commit local only, no push.
- [x] Handoff log `docs/agent_logs/2026-12-25_039_deepseek-v4.1-flash-free_planb_reflection_class_type.md`.

### Prompt 040 — Phase 1E: Plan B Early-Exit Skip Diagnostics & Device Hook Fallback

- [x] `runtime/Sources/MetalRTX/MetalRTX.mm`: added atomic per-frame Plan B skip counters in `PlanBRuntimeState` for every early exit in `planBMaybeHookIndexedDraw`: `encMiss`, `psoNil`, `descMiss`, `attrMismatch` (with `lastAttrCount` and `lastVDNil`), `skipEmpty`, `skipVV`, `skipNoDepth`, `skipTex`, `skipBuf`; snapshot `descs.size()` and counters at frame boundary.
- [x] Added throttled `[PLAN_B_SKIP] descs=<N> encMiss=<N> psoNil=<N> descMiss=<N> attrMismatch=<N>(lastAttr=<N>,vdNil=<0|1>) empty=<N> vv=<N> noDepth=<N> tex=<N> buf=<N>` logging to `MRTXSessionLogAppend` every 120 present frames when Plan B mode is active and `frameHooked == 0`, with immediate first log on mode change (reset sentinel/skip state in `MetalRTXSetPlanBMode`).
- [x] Added `MetalRTXPlanBGetSkipDiagnostics` helper returning top skip reason, current `descs.size()`, and `lastAttrCount`; `MetalRTXMenu.mm` appends `| Skip: <reason> descs=<N> attr=<N>` to the 1-line Plan B banner when `Hooked == 0`.
- [x] Added idempotent `mrx_registerPlanBDeviceIfNeeded(id<MTLDevice>)` wired from `mrx_MTLCreateSystemDefaultDevice`, `CAMetalLayer.nextDrawable`, new swizzled `CAMetalLayer.setDevice:`, and `mrx_renderCommandEncoderWithDescriptor:` via `cmdBuf.device`.
- [x] Mandatory verification PASS: classifier `PLANB_CLASSIFIER_TESTS_PASS`, ABI sizes `PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64`, studio tests `22/22 OK`, reflection grep 0 matches, static audit PASS, `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_040_deepseek-v4.1-flash-free_planb_early_exit_diagnostics.md`.

### Prompt 041 — Phase 1F: Complete Plan B Draw Wiring & End-to-End Fix

- [x] `runtime/Sources/MetalRTX/MetalRTX.mm`: added `PlanBIndexedDrawKind` (`kPlain`, `kInst`, `kInstBase`), refactored `planBMaybeHookIndexedDraw` to accept `kind`, `instanceCount`, `baseVertex`, `baseInstance`, and wired it into all 3 indexed draw hooks (`mrx_drawIndexed` 5-arg, `mrx_drawIndexedInst` 6-arg, `mrx_drawIndexedInstBase` 8-arg) using exact matching `IMP` function pointer casts in `switch (kind)`.
- [x] Added `thread_local bool g_planBInDrawHook = false;` + RAII `PlanBDrawHookGuard` around internal `[enc setRenderPipelineState:...]`, `[enc setFragmentBytes:...]`, and `[enc setFragmentBuffer:...]` swap/restore calls inside `planBMaybeHookIndexedDraw`; bypassed recording (calling `orig` directly) when active at the top of `mrx_setRenderPipelineState`, `mrx_setFragmentBuffer`, and `mrx_setFragmentBytes`.
- [x] Updated `planBGetOrBuildPSO(id<MTLRenderPipelineState> origPSO, id<MTLDevice> fallbackDevice)` to set `st.device = fallbackDevice` when `!st.device && fallbackDevice`, passing `((id<MTLRenderCommandEncoder>)enc).device` from `planBMaybeHookIndexedDraw`.
- [x] Kept all Phase 1E skip diagnostics (`[PLAN_B_SKIP]`, HUD `Skip:` line, `mrx_registerPlanBDeviceIfNeeded`) intact; audited `kPlanBRenderChunkMSL` and Plan B paths for Apple Clang Obj-C++ issues.
- [x] Verification PASS: classifier `PLANB_CLASSIFIER_TESTS_PASS`, `clang++` ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64`, `studio/tests` `Ran 22 tests in 0.036s — OK (skipped=19)` (no `glslang`/`spirv-cross` on VM), `planBMaybeHookIndexedDraw` in all 3 draw hooks, `id<MTLRenderPipelineReflection>` 0 matches, `git diff --check` clean, delimiter/static audit OK.
- [x] Handoff log `docs/agent_logs/2026-12-25_041_antigravity_planb_draw_wiring_fix.md`.

### Prompt 042 — Phase 1F: Plan B Live MVP Projection, Outward Normals & `0x060` SunDir Fix

- [x] Live A16 test of `188bf9f` confirmed `Standard | Hooked: 327 draws | PSO: OK | Cache: 4` at 58–60 FPS (zero crashes); `metal_frame_dump.json` (`pass=3 draw=0`, vertex offset `406944`, fragment offset `407936`, delta `992 B`) pinned column-major `u_view @ 0x030`, `u_modelViewProj @ 0x0B0`, `u_modelView @ 0x0F0`, and fragment `LightWorldSpaceDirection @ 0x060` even on 4 MB ring buffers.
- [x] `runtime/Sources/MetalRTX/MetalRTXShaders.h`: verified all hex offsets in `PlanBRenderChunkVGlobal`, replaced `transpose(u.u_proj)` chain with `out.position = u.u_modelViewProj * localPos;`, computed camera-relative `v_worldPos = invViewRot * (u.u_modelView * localPos).xyz`, fixed outward normal winding to `cross(dfdy, dfdx)` (Metal top-left `+y` down) with `dot(n, -in.v_worldPos) < 0.0` flip for two-sided alpha-test cards; kept `s_LightMapTexture` `texture(0)`, `s_MatTexture` `texture(1)`, and `matSample.a < u.alphaRef` discard intact.
- [x] `runtime/Sources/MetalRTX/MetalRTX.mm` (`planBResolveSunDir`): removed `1024..1280` length gate, clamped `fragBuf0Bytes` availability, reads `0x060` first (bounds + finite + `lenSq > 1e-8f`), negates to ground→sun, falls back to `0x050`, then `(0, 1, 0)`.
- [x] Verification PASS: classifier `PLANB_CLASSIFIER_TESTS_PASS`, `clang++` ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64`, `studio/tests` `Ran 22 tests in 0.041s — OK (skipped=19)` (no `glslang`/`spirv-cross` on VM), `transpose(u.u_proj)` 0 matches, `git diff --check` clean, C++/MSL delimiter balance OK, numeric dry-run OK.
- [x] Handoff log `docs/agent_logs/2026-12-25_042_antigravity_planb_mvp_sundir_fix.md`.

### Prompt 043 — Phase 1F: Plan B Flagged UV Decode, Strict SunDir Validation & PSO Attr Log

- [x] Live A16 test of `19124d5` confirmed `Normals` mode renders 100% pixel-perfect 3D Minecraft terrain at 60 FPS (`Hooked: 283–343 draws | PSO: OK | Cache: 4`).
- [x] `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`planb_renderchunk_vs`): decoded bit-15 flagged `ushort2Normalized` `a_texcoord0` with `fract(in.a_texcoord0 * 2.0)` BEFORE rasterizer interpolation (exact `1/64 × 1/64` tile bounds on all 3 live quads), plus guarded `a_texcoord1` lightmap decode (`ushort2Normalized` / `ushort2` / `0..1`, clamped `[0.03125, 0.96875]`).
- [x] `runtime/Sources/MetalRTX/MetalRTX.mm`: confirmed against `docs/PLAN_B_STANDARD_SPEC.md` §2.3 that `frag+0x000` is `u_view` (camera pitch row), NOT sun dir; updated `planBResolveSunDir` to check `0x050` then `0x060` with strict `|raw[3]| <= 0.01f`, `lenSq ∈ [0.90, 1.10]`, and negated `sy > 0.0f` checks, falling back to lock-free `planBFallbackSunX/Y/Z()` updated once/present by `planBUpdateFallbackSunWorld()` (live `worldTime` sunWorld, or normalized `(0.30, 0.85, 0.43)` when underground/night/unset).
- [x] Folded original `vertexDescriptor` attributes `0..3` (`format`, `offset`, `bufferIndex`, `stride`) into the single `[PLAN_B_PSO]` log line in `planBGetOrBuildPSO` (4 lines/session).
- [x] Verification PASS: classifier `PLANB_CLASSIFIER_TESTS_PASS`, `clang++` ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64`, `studio/tests` `Ran 22 tests in 0.028s — OK (skipped=19)`, numeric dry-run (all 3 live quads + lightmap + `sunDir` rejection) OK, C++/MSL delimiter balance OK, `id<MTLRenderPipelineReflection>` 0 matches, `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_043_antigravity_planb_uv_sundir_pso_attrs.md`.

### Prompt 044 — Phase 1F: Plan B Phase 1 Polish (Alpha Discard, `cache=2` Rejection & Noon Wrap Lighting)

- [x] Live A16 test of `826361c` confirmed crisp 60–63 FPS Minecraft terrain in Albedo, Normals, and SunLit, and `[PLAN_B_PSO]` logged exact live RenderChunk vertex attrs (`[0:f9@8, 1:f27@0, 2:f19@12, 3:f19@16]`, stride 20, bufferIndex 1) vs mismatched `cache=2` (`[0:f9@16, 1:f12@12, 2:f27@0, 3:f19@8]`).
- [x] `runtime/Sources/MetalRTX/MetalRTX.mm` + `MetalRTXShaders.h`: set `du.alphaRef = isBlended ? 0.05f : 0.5f;` from `cachedDesc.blendingEnabled[0]` and switched `planb_renderchunk_fs` discard to `if (u.alphaRef > 0.0 && matSample.a < u.alphaRef) discard_fragment();` before `mode == 1 / 2 / 3` branching (removes black flower squares & solid grass rectangles in `Normals`, preserves semi-transparent water).
- [x] `runtime/Sources/MetalRTX/MetalRTXPlanBClassifier.h` + `MetalRTX.mm` + `runtime/tests/test_planb_classifier.cpp`: added `isStandardRenderChunkVertexLayout(attrCount, a0Fmt, a0Off, a1Fmt, a1Off)` requiring `attrCount==4 && attr[0]=f9@8 && attr[1]=f27@0`, rejecting `cache=2` while matching `cache=1/3/4`; added unit test coverage.
- [x] `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`planb_renderchunk_fs` `mode == 3`): replaced flat Lambert diffuse with wrap diffuse + hemisphere ambient (`hemi = 0.38 + 0.14 * (n.y * 0.5 + 0.5)`, `light = hemi + 0.52 * mix(wrapNdl, ndl, 0.65)`), giving natural noon lighting on vertical foliage/sides (`top=1.04, side=0.497, bot=0.38`).
- [x] Verification PASS: classifier `PLANB_CLASSIFIER_TESTS_PASS`, `clang++` ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64`, `studio/tests` `Ran 22 tests in 0.038s — OK (skipped=19)`, dry-run + compile-order + shader-order + delimiter balance audits OK, `id<MTLRenderPipelineReflection>` 0 matches, `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_044_antigravity_planb_phase1_polish.md`.

### Prompt 045 — Plan B Phase 2A: Live Camera Matrices & View-Space Sun into `FrameUniforms`

- [x] Audited `populateFrameAndExtendedUniforms`, `makePerspectiveMatrix4x4` (`fallback70`), `tryExtractVVPerspectiveProj`, `mulBasis3x3Vec3`, and `UNIFORMS_FULL` (`MetalRTX.mm` + `MetalRTXShaders.h`):
  - Column-major `float[16]` layout (`m[col * 4 + row]`), Y-up (`m[5] > 0`), right-handed `-Z` forward (`m[11] = -1`).
  - `fallback70` (`makePerspectiveMatrix4x4`) writes Metal `[0, 1]` Z formulas into `out[10]/out[14]`, whereas Java packs / `tryExtractVVPerspectiveProj` expect OpenGL `[-1, 1]` NDC Z (`row2_gl = 2.0 * row2_metal - row3_metal` for Standard-Z Metal `[0, 1]`).
  - `gbufferModelView` is pure camera rotation (`translation = (0,0,0)`), right-handed `-Z` forward; `sunPosition`/`moonPosition`/`shadowLightPosition`/`upPosition` rotate world vectors by `gbufferModelView` 3x3 rows via `mulBasis3x3Vec3`, normalize, and scale by `100.0f`.
- [x] Added pure C++17 header `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` with double-precision `planBInvertMat4Double`, `planBMat4MulDouble`, `planBInvertMat4`, `planBConvertMetalProjToGL`, `planBExtractNearFarFromGLProj`, and `planBExtractLiveCamera` (validates all 48 floats finite, `u_view` orthonormal `|det| ∈ [0.90, 1.10]`, `|det(u_modelView)| >= 1e-6`, `P_metal = u_modelViewProj * inv(u_modelView)`, Metal→OpenGL NDC Z conversion, `P[0], P[5] ∈ (0.1, 8.0)`, `|P[11]| > 0.01`, `P * inv(P) ≈ I`, `near`/`far` extraction with infinite-far fallback).
- [x] Wired passive once-per-frame capture in `runtime/Sources/MetalRTX/MetalRTX.mm`: `PlanBLiveCameraFrame` + lazy heap singletons (`planBCameraMutex`, `planBLiveCameraState`, `planBCamLastCapturedFrame`), `planBTryCaptureLiveCamera`, `planBCopyRecentLiveCamera` (accepts current or 1-frame-prior capture), runs even when `planBMode == 0` (OFF) without PSO swap or skip-counter pollution.
- [x] Wired live matrices into `finishedFrame` at `isWorldEnd` (when `!finishedFrame.vvActive`, highest priority), setting `projSrc="planB"`, `projOffset=0x0B0`, `mvSrc="planB"`, `hasLiveNearFar`, and `liveNearPlane`/`liveFarPlane`; forwarded `eu.nearPlane`/`eu.farPlane` to `SynthGBufferUniforms`; updated `isValidProjection` & `UNIFORMS_FULL` (`projFallback`/`mvFallback`) for `planB` without touching VV or `fallback70`/`identity` menu fallback; reset camera fields at `isWorldStart`.
- [x] Added `runtime/tests/test_planb_math.cpp` (double/float inverse, large chunk translation recovery, Metal→GL NDC Z & `near`/`far`, reverse-Z, live A16 values & infinite-far fallback, identity view, NaN/Inf/singular/non-orthonormal/bad-proj rejections).
- [x] Verification PASS: `test_planb_classifier` (`PLANB_CLASSIFIER_TESTS_PASS`), `test_planb_math` (`PLANB_MATH_TESTS_PASS`, both `g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64`, `studio/tests` `Ran 22 tests in 0.038s — OK (skipped=19)`, compile-order + delimiter balance + `id<MTLRenderPipelineReflection>` 0 matches + `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_045_antigravity_planb_phase2a_live_matrices.md`.

### Prompt 046 — Plan B Phase 2B: Dedicated 4-MRT G-Buffer Replay Pass (`MRTX_PlanBGBufferPass`)

- [x] Audited `MRTX_SynthGBufferPrePass`, `MRTXPackManager.mm` (`colortex0..3` `RGBA16Float` at `renderW x renderH`), `gbufferContract` encodings, gamma/sRGB `colortex0` color space, depth wiring (`depthtex0` `Depth32Float_Stencil8`/`Depth32Float`, `depthtex1` `R32Float`), and pass order; confirmed live RenderChunk attribute layout (`attr[0]=a_color0 f9@8`, `attr[1]=a_position f27@0`, `attr[2]=a_texcoord0 f19@12`, `attr[3]=a_texcoord1 f19@16`, stride 20, bufferIndex 1).
- [x] Fixed pre-existing bug where `normalEncodingModeFromString` omitted `"seus_spheremap"` -> `3` and `SEUS-Renewed` `normMode=3` override only fired under `useVVBridge`.
- [x] `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h`: added pure C++17 helpers (`planBClassifyPassKind`, `planBDecodeLightmapUV`, `planBOrientViewNormal`, `planBEncodeOctahedral`, `planBEncodeSEUSSpheremap`, `planBDecodeSEUSSpheremap`).
- [x] `runtime/Sources/MetalRTX/MetalRTXShaders.h`: added `PlanBDepthMergeOut` + `mrtx_planb_depth_hw_merge_fs` (`[[depth(any)]]`), internal 32 B `PlanBGBufferUniforms` (`static_assert` size=32, align=16; 6 locked public ABIs untouched), and standalone `kPlanBGBufferMSL` (`planb_gbuffer_vs` / `planb_gbuffer_fs` with entity/mob/hand protection via `worldDepthTex.read`).
- [x] `runtime/Sources/MetalRTX/MetalRTX.mm`: added `MRTX_PlanBGBufferPass` resources (`planBDepthMergePSO`, `planBDepthWriteState`, `planBDepthMergeState`, `planBDepthTex`, `planBSyncedDepthTex`), passive `PlanBRecordedDraw` recording (cap `4096`, `fragTex1 != nil`, `skippedNoTex`), `planBEnsureGBufferPSO`, `encodePlanBGBufferReplay` (4-MRT `Load` + `D32F` `Clear(1.0)`, Opaque/AlphaTest `alphaRef=0.5`, `depthtex1` copy via `depthCopyPSO`, Water `alphaRef=0.05` overwrite, `min(planBDepth, worldDepth)` merge into `planBSyncedDepthTex` bound as `depthtex0`), `setCullMode:`/`setFrontFacingWinding:` swizzles, full `g_planBInDrawHook` guards, cleanup on `isWorldStart`/mode switch/non-pack exits, and throttled `PLANB_GBUF` telemetry.
- [x] `runtime/tests/test_planb_math.cpp`: added unit tests for pass-kind classification, lightmap UV decode, view-normal orientation, SEUS spheremap round-trip, and octahedral bounds.
- [x] Verification PASS: `test_planb_classifier` (`PLANB_CLASSIFIER_TESTS_PASS`), `test_planb_math` (`PLANB_MATH_TESTS_PASS`, `g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32`, `studio/tests` `Ran 22 tests in 0.038s — OK (skipped=19)`, delimiter balance + compile-order (18/18) + ARC prop + shader symbol checks OK, `id<MTLRenderPipelineReflection>` 0 matches, `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_046_antigravity_planb_phase2b_mrt_gbuffer.md` (committed locally on `plan-b-gbuffers`, not pushed).

### Prompt 047 — Plan B Phase 2B Micro-Fix: Pre-Water Depth Discard & `0..240` Lightmap Band

- [x] `runtime/Sources/MetalRTX/MetalRTXShaders.h` + `MetalRTX.mm`: split `preWaterDepthTex [[texture(2)]]` (`res.opaqueDepthTex ?: res.depthWhiteTex`, P09 `R32Float` snapshot) and `worldDepthTex [[texture(3)]]` (`res.worldDepth`); `planb_gbuffer_fs` checks `preWaterDepthTex.read(coord).r` for `passKind != 2u` (no underwater terrain discard) and `worldDepthTex.read(coord)` for `passKind == 2u`.
- [x] `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` + `MetalRTXShaders.h` + `runtime/tests/test_planb_math.cpp`: added `0..240` lightmap band thresholds (`< 0.0003` → `65535/15`, `[0.0003, 0.005)` → `65535/240`, `> 1.001` → `/(lmMax > 15.5 ? 240 : 15)`) and unit tests (`240/65535→1.0`, `128/65535→128/240`, `20.0→20/240`, `300.0→1.0`).
- [x] Confirmed `planBDepthMergePSO` (`colorAttachments[0].pixelFormat=Invalid`, `depthAttachmentPixelFormat=Depth32Float`) and `planBDepthMergeState` (`Always`, `depthWriteEnabled=YES`) at `MetalRTX.mm:1385-1412`, and `res.depthWhiteTex` is `1x1 R32Float`.
- [x] Verification PASS: `test_planb_classifier` & `test_planb_math` (`g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), ABI `PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32`, `studio/tests` `Ran 22 tests in 0.043s — OK (skipped=19)`, balance checks OK, `git diff --check` clean, zero `id<MTLRenderPipelineReflection>`.
- [x] Handoff log `docs/agent_logs/2026-12-25_047_antigravity_planb_phase2b_microfix.md`.

### Prompt 048 — Universal G-Buffers Milestone M1 (`studio/` Schema, Directives & `universal` Target)

- [x] Full `colortex` & `gaux1..4Format` preservation in `studio/converter/contract.py` + `studio/converter/properties_parser.py`:
  - [x] Preserves `r8`, `rg8`, `rgba8`, `rgba8_snorm`, `bgra8`, `r16f`, `rg16f`, `rgba16f`, `r32f`, `rg32f`, `rgba32f`, `rgb10_a2`, `r11f_g11f_b10f` (fallback `rgba16f` only for unknown/unmapped GL formats).
  - [x] Extended `_CONST_FORMAT_RE` for `gaux1..4Format` (canonicalized to `colortex4..7`) and trailing inline comments.
  - [x] Added `parse_pipeline_directives()` parsing `colortex<N>.clear` / `clearColor`, `colortex<N>.mipmap`, `flip.<pass>.colortex<N>`, `blend.<pass>[.<buf>]`, `alphaTest.<pass>`, `depthWrite.<pass>`, `culling.<pass>`, and shadow config (`shadowMapResolution`, `shadowDistance`, `sunPathRotation`, `shadowHardwareFiltering*`).
- [x] Unified `#if`-aware `_parse_drawbuffers_all()` / `_parse_drawbuffers()` in `studio/converter/glsl_patcher.py` (reused by `gbuffer_analyzer.py`), skipping `//` comments and provably inactive `#if 0` / `MC_VERSION` branches and choosing the most complete target list (preferring `RENDERTARGETS` on equal length).
- [x] Added `runtime_target = "universal"` (`UNIVERSAL_FORMAT_VERSION = 2`) across `contract.py`, `glsl_patcher.py`, `msl_compiler.py`, `validator.py`, `pipeline.py`, and `mclpack_convert.py`: emits hardware `depth2d<float>` for `depthtex0` (preserving `"v0.8"` `texture2d<float>` backward compatibility) and native `MRTXFragOut` MRT structs.
- [x] Extended `manifest.json` with top-level `colortex_formats`, `colortex_clear`, `colortex_clear_colors`, `colortex_mipmaps`, `shadow`, and per-pass `stage`, `vertex_function`, `vertex_layout`, `blend`, `alpha_test`, `depth_write`, `cull`, `flip_buffers`.
- [x] Kept `shaders/` in `.gitignore` (untouched `shaders/raw/`) and updated `sanitize_pack_id()` + `pipeline.py` default naming so `"universal"` preserves full versioned names (incl. folders with dots like `UnivDemo_v1.2.3`) + `_universal` suffix.
- [x] Added `test_m1_formats_gaux_directives_and_drawbuffers` and `test_m1_universal_target_depthtex0_and_manifest_schema` in `studio/tests/test_studio.py`; updated `WebServerTests` `runtime_targets` list.
- [x] Verification PASS: `python3 -m unittest discover -s studio/tests -v` (`Ran 24 tests in 35.725s — OK`), `git diff --check` clean, zero `runtime/` edits.
- [x] Handoff log `docs/agent_logs/2026-12-25_048_gemini-helium-xhigh_universal_gbuffers_m1_schema.md`.

### Prompt 049 — Universal G-Buffers Milestone M2 (Iris-First + OptiFine Legacy Geometry Compiler)

- [x] Stage discovery & Iris fallback inheritance (`studio/converter/contract.py`, `studio/converter/preprocessor.py`):
  - [x] Added `UNIVERSAL_GEOMETRY_PASSES`, `UNIVERSAL_FALLBACK_TARGETS`, `IRIS_PROGRAM_FALLBACKS`, `VERT_*_BUFFER_SLOT`, `GEOM_*_TEXTURE_SLOT`, `PROTECTED_GEOMETRY_BUILTINS`, and `MRTX_RENDERCHUNK_VGLOBAL_{GLSL,MSL}` (992 B / `0x3E0`).
  - [x] `load_pack_contents(..., include_geometry=(runtime_target == "universal"))` discovers & pairs `.vsh`+`.fsh` for `shadow*`, `gbuffers_*`, `deferred*`, `composite*`, `final`, resolving fallbacks (`source_program`) while keeping `v0.8` unchanged.
- [x] Iris + OptiFine vertex patcher & varying linker (`studio/converter/glsl_patcher.py`):
  - [x] Added `link_varying_interface()` linking internal varyings (`loc 0..2`: `_mrtx_v_viewPos`, `_mrtx_v_uv0`, `_mrtx_v_lmUV`), `gl_FrontColor`/`gl_Color`, `gl_TexCoord[i]`, `gl_FogFragCoord`, and matched `out`/`in` varyings (`loc >= 3`) with merged `flat`/`noperspective`/`smooth` qualifiers and safe `const` defaults for `.fsh`-only inputs.
  - [x] Added `patch_vertex_pass()` bridging both modern Iris (`vaPosition`, `vaColor`, `vaUV0`, `vaUV2`, `vaNormal`, `modelViewMatrix*`, `projectionMatrix*`, `normalMatrix`, `textureMatrix`, `chunkOffset`) and legacy OptiFine (`gl_Vertex`, `gl_Color`, `gl_Normal`, `gl_MultiTexCoord0..2`, `ftransform()`, `gl_ModelViewMatrix*`, `gl_ProjectionMatrix*`, `gl_ModelViewProjectionMatrix`, `gl_NormalMatrix`, `gl_TextureMatrix[0..1]`, `gl_FrontColor`, `gl_TexCoord[0..7]`, `gl_FogFragCoord`, `gl_ClipVertex`, `mc_Entity`, `mc_midTexCoord`, `at_tangent`, `at_midBlock`) onto Bedrock 26.70 `RenderChunk` attrs `0..3` + `buffer(0)` (`_Global`) + non-colliding vertex UBOs `buffer(2/3/4)`.
  - [x] Decodes `a_texcoord0` bit-15 flag (`step(0.5, ...)`) and `a_texcoord1` (`0..15` / `0..240` bands); remaps GL `[-1, 1]` Z → Metal `[0, 1]` Z (`0.5 * (z + w)`) without double-converting pure `ftransform()` camera passes.
  - [x] Extended `patch_fragment_pass()` for `shadow`/`gbuffers` stages: locks `texture(0)=lightmap`, `texture(1)=gtexture` (`normals`/`specular` at `2`/`3`), guards `_replace_sampler_map` with `(?!\s*\()` so `uniform sampler2D texture;` never corrupts GLSL 450 `texture(...)` calls, and injects `dFdx`/`dFdy` `_mrtx_geom_normal()` & `_mrtx_geom_tangent()`.
- [x] Vertex+fragment MSL compiler, auto-repair guard & validator (`msl_compiler.py`, `auto_repair.py`, `validator.py`, `pipeline.py`):
  - [x] Added `compile_geometry_pair_to_msl()` (`-S vert` + `-S frag` → combined `shaders/<pass>.metal` with unique `<pass>_vert_in`/`_vert_out`/`_frag_in`/`_frag_out`/`_MRTOut` structs and preserved `[[stage_in]]`/`[[attribute(N)]]`/`[[user(locnN)]]`).
  - [x] Disabled blind zero-injection in `repair_glsl_errors(..., is_geometry=True)` for `PROTECTED_GEOMETRY_BUILTINS`.
  - [x] Updated `validator.py` for geometry pairs (checks `MRTXRenderChunkVGlobal` @ `[[buffer(0)]]`, forbids `[[buffer(1)]]` collision, matches fragment `[[user(locnN)]]` types against vertex outputs).
  - [x] Fixed offset-shift bug caught by test: `_strip_color_attrs_from_struct` now runs on `head` after slicing `code[: m.start()]`.
- [x] Added `test_m2_modern_iris_geometry_pack_universal`, `test_m2_legacy_optifine_geometry_pack_universal`, and `test_m2_auto_repair_refuses_protected_geometry_builtins_and_z_math`.
- [x] Verification PASS: `python3 -m unittest discover -s studio/tests -v` (`Ran 27 tests in 55.167s — OK`), `git diff --check` clean, zero `runtime/` changes.
- [x] Handoff log `docs/agent_logs/2026-12-25_049_gemini-helium-xhigh_universal_gbuffers_m2_geometry_compiler.md`.

### Prompt 050 — Universal G-Buffers Milestone M3 (Offline 4-Pack Real-Shader Sweep)

- [x] Ran `studio/mclpack_convert.py` / `convert_pack(..., runtime_target="universal")` offline against all 4 real Java packs in `shaders/raw/` into `shaders/prepared/` (zero pack-specific hacks, zero `runtime/` or `shaders/raw/` edits):
  - `MakeUp-UltraFast-9.6b_universal`: **PASSED**, `val=True (e=0)`, `17/17` converted (`failed=0`, `deferred_v06=0`, `auto_repaired=0`).
  - `BSL_v10.1.10_universal`: **PASSED**, `val=True (e=0)`, `22/22` converted (`failed=0`, `deferred_v06=0`, `auto_repaired=1`, `deferred_v05_compute=3` `.csh`).
  - `ComplementaryReimagined_r5.10.1_universal`: **PASSED**, `val=True (e=0)`, `20/20` converted (`failed=0`, `deferred_v06=0`, `auto_repaired=11`, `deferred_v05_compute=3` `.csh`).
  - `SEUS-Renewed-v1.0.1_universal`: **PASSED**, `val=True (e=0)`, `20/20` converted (`failed=0`, `deferred_v06=0`, `auto_repaired=0`).
- [x] Generic fixes applied across `studio/converter/` (zero pack-name branches):
  - `pipeline.py`: strip browser duplicate suffixes (` (1)`) in `sanitize_pack_id()` preserving dotted versions; classify active `glslang` compute/storage errors as `deferred_v05_compute` (`_is_active_compute_error()`).
  - `properties_parser.py`: skip Voxy/out-of-range buffers (`colortex>=16`, `canon_buf is None`).
  - `glsl_patcher.py`: `_varying_location_slots()` (`mat2`/`mat3`/`mat4` slot counts), `_rewrite_macro_rhs_symbols()`, `_neutralize_ubo_field_macros()` (protects `mrtx_{u,eu,shu}.<field>` from object-like `#define <field> ...` shadowing), refined `_find_decl_bearing_option_macros()` (preserves `#ifdef` only for global decls or locals referenced after `#endif`, fixing `MiniVibrant` `[[function_constant(0)]]` regression), `#if`-RHS option retention, strip all top-level vertex `attribute`/`in` decls with typed defaults (excluding linked varying names), rename all `void main()` definitions, call `_rewrite_compat_samplers()` / `_rename_reserved_sampler_params()` and bridge vertex `uniform sampler2D` declarations (incl. `fract()` repeat wrap on `noisetex`), defer compute/storage detection to `glslang` in `"universal"` mode, map legacy/Iris matrices (`gl_ModelViewMatrix*`, `gl_ProjectionMatrix*`, `gl_NormalMatrix`, etc.) in geometry fragment passes, and bind `.vsh` samplers propagated by `vsh_lifter.py`.
  - `vsh_lifter.py`: track `extra_samplers` referenced inside lifted `_mrtx_eval_vsh_varyings()`.
  - `msl_compiler.py`: normalize vertex texture/sampler slots (`[[texture(N)]]`, `[[sampler(0/1)]]`) and allow `fragment void main0()` geometry passes.
  - `validator.py`: require `MRTXExtendedUniforms` / `MRTXShadowUniforms` when `MRTXExtendedUniforms&` / `MRTXShadowUniforms&` is referenced (fixes vertex `[[buffer(2)]]` `MRTXFrameUniforms` false positive).
- [x] Added 3 synthetic regression unit tests in `studio/tests/test_studio.py` (`test_m3_matrix_varyings_shared_ifdef_vertex_sampler_and_frag_matrices`, `test_m3_vsh_lifter_sampler_and_active_compute_deferral`, `test_m3_validator_vertex_buffer2_not_shadow_uniforms`).
- [x] Audited all 4 prepared packs: zero `FORBIDDEN_GLSL_LEFTOVERS`, `depthtex0` bound exclusively as `depth2d<float>`, zero vertex `[[buffer(1)]]` collisions (`[0, 2, 3, 4]` on MakeUp/BSL/Complementary, `[0, 3, 4]` on SEUS).
- [x] Verification PASS: `python3 -m unittest discover -s studio/tests -v` (`Ran 30 tests in 52.161s — OK`), `git diff --check` clean, `git diff 22e21ff -- runtime/` = 0 lines, zero untracked/staged files under `shaders/`.
- [x] Handoff log `docs/agent_logs/2026-12-25_050_gemini-helium-xhigh_universal_gbuffers_m3_4pack_sweep.md`.

### Prompt 051 — Universal G-Buffers Milestone M4 (`MRTXPackManager` Universal v2 Loader & Geometry PSOs)

- [x] Upgraded `runtime/Sources/MetalRTX/MRTXPackManager.h` and `MRTXPackManager.mm` strictly (`MetalRTX.mm` untouched, 6 locked public uniform struct ABIs untouched, zero `id<MTLRenderPipelineReflection>`):
  - [x] Mapped all 13 `colortex_formats` strings (`r8`, `rg8`, `rgba8`, `rgba8_snorm`, `bgra8`, `r16f`, `rg16f`, `rgba16f`, `r32f`, `rg32f`, `rgba32f`, `rgb10_a2`, `r11f_g11f_b10f`) to exact `MTLPixelFormat` values (fallback & legacy `format_version == 1` remain `MTLPixelFormatRGBA16Float`).
  - [x] Added `colortexFormats[16]`, `colortexClearColors[16]`, `colortexClearMask`, `colortexMipmapsMask`, `shadowResolution`, `shadowDistance`, `sunPathRotation`, `shadowHardwareFiltering0/1`, `formatVersion`, `isUniversalPack`, `hasCompiledGBuffers`, `geometryPasses`, and quick-lookup pointers (`gbuffersTerrainPass`, `gbuffersTerrainCutoutPass`, `gbuffersWaterPass`, `gbuffersEntitiesPass`, `gbuffersSkyBasicPass`, `shadowPass`) on `MRTXCompiledPack` (plus `colortexFormatAtSlot:`/`colortexClearColorAtSlot:` helpers).
  - [x] Added universal pass properties on `MRTXCompiledPass` (`stage`, `sourceProgram`, `vertexFunctionName`, `vertexLayout`, `vertexInputSlots`, `isVoidFragment`, `blendEnabled`, `blendSrcRGB`, `blendDstRGB`, `blendSrcAlpha`, `blendDstAlpha`, `hasAlphaTest`, `alphaTestRef`, `depthWriteEnabled`, `cullMode`, `flipBuffersMask`).
  - [x] Updated `ensureTargetsForCompiledPack` to allocate `colortexPingA/B[0..15]` using each slot's exact `colortexFormats[i]` and recreate targets whenever resolution or any slot's `pixelFormat` changes (skipping mipmaps on non-filterable 32F formats).
  - [x] Matched non-final `format_version == 2` PSO color attachment formats byte-for-byte against `colortexFormats[N]` (keeping `format_version == 1` on `RGBA16Float` and converted `final` on `RGBA16Float`).
  - [x] Kept `compiled.passes` strictly fullscreen (`deferred*`/`composite*`/`final`) so `MetalRTX.mm` cannot accidentally execute `gbuffers_*`/`shadow` as fullscreen passes; compiled geometry PSOs into `compiled.geometryPasses` using the verified Bedrock 26.70 `RenderChunk` `MTLVertexDescriptor` (stride `20`, `bufferIndex=1`, attrs `0..3`), `Depth32Float`, per-buffer blend overrides (guarded against 32F formats), `fragment void` 0-color-attachment support, `MTLBinaryArchive` caching, and `[MetalRTX] Universal GBuffer PSO:` logging.
- [x] Verification PASS: ABI check (`PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32`), `test_planb_classifier` & `test_planb_math` (`g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), ObjC++ brace/paren/bracket balance + ARC prefix + helper compile-order (9/9) + zero `id<MTLRenderPipelineReflection>` + zero file-scope `std::` globals + 33/33 header properties + 4-pack manifest/MSL dry-run, `python3 -m unittest discover -s studio/tests -v` (`Ran 30 tests in 41.107s — OK`), `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_051_gemini-helium-xhigh_universal_gbuffers_m4_pack_manager.md`.

### Prompt 052 — Universal G-Buffers Milestone M5 (`MetalRTX.mm` Universal Replay & Standard Persistence)

- [x] Added `encodeUniversalGBufferReplay(...)` (`collectUniversalPassAttachments`, `sameUniversalAttachmentLayout`), `univMaybeEmitGBufTelemetry(...)`, `res.neutralNormalTex` (`128,128,255,255`), `res.neutralSpecularTex` (`0,0,0,0`), and `res.planBDepthReadOnlyState` in `runtime/Sources/MetalRTX/MetalRTX.mm` (zero mutations to Bedrock `P03`/`P04`/`P10` RPDs, 6 locked public uniform struct ABIs untouched, zero `id<MTLRenderPipelineReflection>`).
- [x] Wired `!useVVBridge && pack.isUniversalPack && pack.hasCompiledGBuffers && pack.gbuffersTerrainPass.pipelineState != nil` in `executePackOnCommandBuffer` (bypassing `encodeSynthGBuffer` and legacy `encodePlanBGBufferReplay`):
  - [x] Step A: clear/preserve every `colortexN` in `pack.referencedColortexMask` (honoring `persistentColortexMask` + `persistentClearedMask` + `colortexClearColorAtSlot:N`; prevents `seedColorMask` from overwriting geometry-written slots).
  - [x] Step B: Pass 1 `gbuffers_terrain` + `gbuffers_terrain_cutout` (splits cutout into its own `MTLLoadActionLoad` encoder when distinct with a different attachment layout); binds vertex `[[buffer(0/1/2/3/4)]]`, fragment `[[buffer(0/1/2)]]`, fragment+vertex samplers `[[sampler(0/1)]]`, `d.tex0 ?: res.shadowWhiteTex` @ `[[texture(0)]]`, `d.tex1` @ `[[texture(1)]]`, neutral `normals`/`specular` @ `[[texture(2/3)]]`, plus safe non-aliased resolution for `inputNames[2..N]` and `vertexInputSlots`.
  - [x] Step C: `MRTX_PlanBOpaqueDepthCopy` (`res.planBDepthTex` → `res.opaqueDepthTex`, `depthtex1`).
  - [x] Step D: Pass 2 `gbuffers_water` (`pack.gbuffersWaterPass ?: pack.gbuffersTerrainPass`) replaying `passKind == 2` draws (`MTLLoadActionLoad` color + depth).
  - [x] Step E: `MRTX_PlanBDepthMerge` (`min(planBDepth, worldDepth)` → `res.planBSyncedDepthTex` for `depthtex0` `depth2d<float>`), sets `pingFlip[N] = false` + `activeColortex[N] = colortexPingA[N]` for all written slots, and regenerates mipmaps where declared/sampled.
  - [x] Step F: removed `useVVBridge &&` gate on `persistentColortexMask` at both sites in `executePackOnCommandBuffer` so `clear=false` persists cleanly in Standard Bedrock mode.
- [x] Added defensive fullscreen-only stage/layout guard in `pack.passes` loop; added throttled `[MetalRTX] UNIV_GBUF: enabled=%d terrain=%u water=%u skippedNoTex=%u depthSync=%d persistMask=0x%04x` telemetry.
- [x] Relaxed `s_MatTexture` (`ft1`) atlas check via `isStandardTerrainAtlasSize(w, h)` (`width >= 512 && height >= 512`) in `MetalRTXPlanBClassifier.h` + `MetalRTX.mm` and updated `runtime/tests/test_planb_classifier.cpp`.
- [x] Verification PASS: ABI check (`PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32`), `test_planb_classifier` & `test_planb_math` (`g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), all 11 `runtime/Sources/MetalRTX/` files brace/paren/bracket balanced + zero ARC-banned property prefixes + zero `id<MTLRenderPipelineReflection>`, M5 invariant/compile-order checks (`6/6`, zero `useVVBridge` on `persistentColortexMask`), `python3 -m unittest discover -s studio/tests -v` (`Ran 30 tests in 79.179s — OK`), `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_052_gemini-helium-xhigh_universal_gbuffers_m5_replay.md`.

### Prompt 053 — Pre-CI Forensic Audit Fixes (1 P0 + 3 P1)

- [x] **P0 (`studio/converter/msl_compiler.py`):** Added `_extract_top_level_template_blocks()` and `_dedup_spirv_cross_templates()` inside `compile_geometry_pair_to_msl()` so duplicate `template<...>` helpers (`mod`, `spvSMod`, `spvUnsafeArray`, etc.) emitted in both vertex and fragment stages appear only once in combined `.metal` files; added `test_audit_dedup_templates_and_cutout_fc63` in `studio/tests/test_studio.py`.
- [x] **P1 #1 (`contract.py`, `glsl_patcher.py`, `validator.py`, `MRTXPackManager.mm`):** Added `CUTOUT_DISCARD_CONSTANT_ID = 63` (`MRTX_CUTOUT_DISCARD`), injected `if (MRTX_CUTOUT_DISCARD && texture(_mrtx_tex_gtexture, _mrtx_v_uv0).a < 0.5) discard;` in `gbuffers_terrain`/`gbuffers_terrain_cutout`, allowed slot `63` in `validator.py` for `"universal"`, set `fc63=false` on opaque `gbuffers_terrain`, and built a specialized `gbuffers_terrain_cutout` PSO (`fc63=true`) from the same library when no separate cutout file exists.
- [x] **P1 #2 (`runtime/Sources/MetalRTX/MetalRTX.mm`):** In `encodeUniversalGBufferReplay` Step A, cleared `terrainWrittenMask` slots at frame start while `gbuffers_skybasic` is not yet replayed (eliminates sky smear on `clear=false` terrain slots like MakeUp `C1/C4` and Complementary `C4` while keeping non-terrain persistent temporal buffers preserved).
- [x] **P1 #3 (`runtime/Sources/MetalRTX/MetalRTX.mm`):** Before Step D (`gbuffers_water`), blit-copied any self-aliased `colortexN` (read AND written by `waterPass`, e.g. MakeUp `C4`, SEUS `C4/C5`) from `colortexPingA[N]` → `colortexPingB[N]` (`MRTX_UnivPreWaterSnapshot`) and bound `colortexPingB[N]` via `waterReadOverrides` instead of `res.shadowWhiteTex`.
- [x] Re-converted all 4 real packs in `shaders/raw/` → `shaders/prepared/` (`MakeUp-UltraFast-9.6b`: 17/17, `BSL_v10.1.10`: 22/22, `ComplementaryReimagined_r5.10.1`: 20/20, `SEUS-Renewed-v1.0.1`: 20/20) — all `PASSED | val=True (e=0)`, `dup_tpl=[]`, `leftovers=[]`, `bad_depth=[]`, `vbuf_coll=[]`, `terrain_fc63=True`, `terrain_discard=True` (`terrain_mod_count`: BSL=0, Comp=1, MakeUp=1, SEUS=1).
- [x] Verification PASS: ABI check (`PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32`), `test_planb_classifier` & `test_planb_math` (`g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), all 11 `runtime/Sources/MetalRTX/` balance/ARC/zero-reflection audits, P1 runtime invariants, `python3 -m unittest discover -s studio/tests -v` (`Ran 31 tests in 121.986s — OK`), `git diff --check` clean, `shaders/` status empty.
- [x] Handoff log `docs/agent_logs/2026-12-25_053_gemini-helium-xhigh_universal_gbuffers_audit_fixes.md`.

### Prompt 054 — Gate 1: BSL `gbuffers_terrain` MRT Root Cause + Reconciliation + On-Device G-Buffer Debug View

- [x] **BSL `mrt=1` Root Cause Verified:** Confirmed from `shaders/raw/BSL_v10.1.10.zip` (`lib/settings.glsl:64,69`, `shaders.properties:4-7`, `program/gbuffers_terrain.glsl:424-444`) that BSL v10.1.10 default & `profile.HIGH` disable both `MCBL_SS` and `ADVANCED_MATERIALS`, so `gbuffers_terrain` legitimately emits only `/* DRAWBUFFERS:0 */` (forward-lit `colortex0`, `r11f_g11f_b10f`). `C1` is `vlAlbedo`/`vl` (water/composite) and `C2` is TAA history (`colortex2Clear = false`). `gbufferContract` (`scene=0, lm=1, norm=2, mat=3`) is legacy v0.5/v0.6 synthetic metadata only and is ignored in universal mode.
- [x] **Studio Geometry `output_targets` Reconciliation Fix (`msl_compiler.py`, `pipeline.py`, `validator.py`):** Set `mrt_color_slots = []` for `fragment void` geometry passes, reconciled non-shadow geometry `output_targets` against `compiled.mrt_color_slots` (dropping phantom dead-`#ifdef` targets like BSL `C8/C3/C6/C7`, preserving active MRTs, adding undeclared writes like SEUS `gbuffers_skybasic`, emitting `[]` for `fragment void` passes like `gbuffers_clouds`), and allowed `output_targets == []` for `gbuffers`/`shadow` in `validator.py`. Annotated `gbufferContract` log line as `(legacy synth only, unused in universal)` in `MRTXPackManager.mm`.
- [x] Re-converted `shaders/prepared/BSL_v10.1.10_universal.mclpack` (`status=PASSED`, `validator passed=True errors=0 warnings=0`, `GEOM_MISMATCHES=0`, `dup_tpl=[]`, `leftovers=[]`, `terrain_fc63=True`, `terrain_discard=True`) and added `test_geom_output_targets_reconciled_with_compiled_msl` in `studio/tests/test_studio.py`.
- [x] **On-Device G-Buffer Debug View (`MetalRTXMenu.h`, `MetalRTXMenu.mm`, `MetalRTXShaders.h`, `MetalRTX.mm`):** Added in-memory `GBuf Debug` cycle row under `Plan B` (`OFF` -> `C0 Albedo` -> `C1 Lightmap` -> `C2 Normals` -> `C3 Material` -> `Linear Depth` -> `OFF`, default `OFF`) + `mrtx_gbuf_debug_view_frag` (reusing `PostProcessUniforms` 48 B) blitting raw `C0..C3` right after `gbuffers_*` (before `deferred*`/`composite*`) or linearized `depthtex0` (`[0, 1]`, near = dark, far = bright, sky = `1.0`) before MetalFX upscale / hand / HUD.
- [x] Verification PASS: ABI check (`PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32`), `test_planb_classifier` & `test_planb_math` (`g++` & `clang++ -std=c++17 -Wall -Wextra -Werror`), all 8 `runtime/Sources/MetalRTX/` files balanced + zero `id<MTLRenderPipelineReflection>` + zero unqualified `id<...> *` in `MetalRTX.mm`/`MRTXPackManager.mm`, `kPostProcessMSL` balanced, `python3 -m unittest discover -s studio/tests -v` (`Ran 32 tests in 106.223s — OK`), `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_054_gemini-helium-high_gate1_bsl_mrt_and_gbuf_debug_view.md`.

### Prompt 055 — 1-Line CI Compile Fix (`MRTXPackManager.mm:3053`)

- [x] Replaced `info.isUniversalPack` (property lives on `MRTXCompiledPack`, not `MRTXPackInfo`) with in-scope `BOOL isUniversalPack` (already used at lines 2914 and 3016) in `runtime/Sources/MetalRTX/MRTXPackManager.mm:3053`.
- [x] Verified `git diff --check` clean and zero remaining `info.isUniversalPack` references.
- [x] Handoff log `docs/agent_logs/2026-12-25_055_gemini-helium-high_fix_isuniversalpack_log.md`.

### Prompt 056 — Gate 1B: `depth2d::sample().r` Fix + CI MSL Check + Unified `metalrtx_full_report.txt` Logger

- [x] Removed `.r` on scalar `worldDepth.sample(nearSamp, uvC)` in `mrtx_gbuf_debug_view_frag` (`MetalRTXShaders.h:997`); audited all 5 `depth2d` variables (`depthTex`, `depthTex0`, `planBDepthTex`, `worldDepth`, `worldDepthTex`) and `studio/converter/` — zero remaining swizzles on `depth2d::sample()`.
- [x] Added `Compile-check kPostProcessMSL with Apple xcrun metal` step in `.github/workflows/build-runtime.yml` before `Build MetalRTX.dylib (arm64, iOS 16+)`.
- [x] Added unified `Documents/MetalRTX/metalrtx_full_report.txt` logger (`MRTXFullReportReset/Append/Error` in `MRTXPackManager.h/.mm`, 2 MB rotation, `os_unfair_lock`, mirroring session/debug/pack/runtime errors with inline `[ERROR]` banners; existing logs preserved).
- [x] Logged `[STARTUP] kPostProcessMSL compile: OK` + core PSO health table, expanded `[PACK]` breakdown with `Geometry/Shadow Passes` (`vs`, `fs`, `mrt`, `formats`, `fc63`, `outputs`, `status`), added `MetalRTXNotifySettingsChanged(const char *reason)` on toggle/pack/profile changes (`MetalRTXMenu.h/.mm`), added `[SNAPSHOT reason=...]` block, and factored `attachProbeReadbackHandler(...)` so `gbufDebugView != 0` early-return frames also probe `gbuf_debug`.
- [x] Verification PASS: `kPostProcessMSL` extracted (46626 bytes) + zero `depth2d::sample()` swizzles, `ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256`, `PLANB_CLASSIFIER_TESTS_PASS` (×2), `PLANB_MATH_TESTS_PASS` (×2), 8/8 `runtime/Sources/MetalRTX/` files balanced + zero `id<MTLRenderPipelineReflection>` + zero unqualified `id<...> *`, CI YAML valid, `python3 -m unittest discover -s studio/tests -v` (`Ran 32 tests in 98.733s — OK`), `git diff --check` clean.
- [x] Handoff log `docs/agent_logs/2026-12-25_056_gemini-helium-high_gate1b_depth_msl_ci_and_unified_logger.md`.

### Prompt 057 — CI Compile Fix (`MetalRTX.mm` Forward Decls + `gbufDebugView` Init)

- [x] Added forward declarations for `planBHookedDraws()`, `planBSkippedDraws()`, and `planBLastFrameHookedDraws()` matching their exact definitions (`lines 5155, 5156, 5159`) in `runtime/Sources/MetalRTX/MetalRTX.mm`.
- [x] Added explicit `0` initializer for `gbufDebugView` in `ActiveWorldFrame::settings` (`MetalRTX.mm:443`) to clear `-Wmissing-field-initializers`.
- [x] Verified `git diff --check` and ObjC++ brace/paren/bracket balance on `MetalRTX.mm`.
- [x] Handoff log `docs/agent_logs/2026-12-25_057_gemini-helium-medium_fix_metalrtx_ci_decls.md`.

### Prompt 058 — Gate 2 Standard Plan B corrections, pending device validation

- Updated solar timing, manifest sun-path rotation, default C0/C1 clears and fullscreen ray reconstruction. Kept the pack's real output counts and added an opaque atlas and lighting probe.
- Kept the live OpenGL projection conversion, aligned fallback and reversed-Z replay with it, and switched Linear Depth to a logarithmic display of reconstructed distance.
- Moved the meaningful MetalFX status to the Standard target allocation stage. Native resolution and disabled scaling are explicit states.
- [Gate 2 implementation and remaining A16 checks](docs/agent_logs/2026-12-28_058_gate2_planb.md). No pack regeneration required.

### Prompt 059 — Standard 26.70 universal replay and Studio conversion

Frame 3995 on `d44c842` verified the sky, normalized depth and scaled MetalFX. The supplied pack inspection identifies missing terrain sunlight, a fixed vertex basis and jitter, and filtered atlas seams. Composite intentionally squares C0. The new runtime and Studio changes preserve that transfer, lower live custom uniforms, reconstruct per-triangle normals and tangents, separate atlas sampling, restore P03 cutout routing and run deferred before water. See the [audit, limits and acceptance checks](docs/agent_logs/2026-12-28_059_planb_runtime_audit.md).

The three C++ suites passed. All 35 Studio cases passed across the initial run and the targeted rerun of three corrected cases. Gate 2 still needs device validation. The exact Java source pack and an Apple SDK were unavailable locally.

## Next device check

Pair the new runtime and reconverted High pack in LiveContainer. Capture a comparable Standard world frame with opaque and cutout terrain, actors, water, a visible overlay and the sun in view. Compare replay counts, actor poses, damage tint, sky, history, depth and GPU timing at native and scaled resolution. See [Gate 3 implementation and limits](docs/agent_logs/2026-12-29_062_gate3_standard.md).

### Prior test plan for d44c842

**Gate 2 — Verify Depth Reconstruction + Clean BSL Daylight:**
1. Build the updated `MetalRTX.dylib` with manual macOS CI on `universal-gbuffers` and transfer it via LocalSend to LiveContainer Tweaks with the existing universal pack.
2. Toggle `GBuf Debug` on-device (`C0 Albedo`, `C1 Lightmap`, `C2 Normals`, `C3 Material`, `Linear Depth`) to verify BSL's forward-lit `C0` terrain and `depthtex0` linear depth range/Z-convention, then verify clean BSL daylight rendering.
3. Re-sweep `MakeUp`, `Complementary`, and `SEUS` to pick up the `output_targets` reconciliation fix, then proceed to M6 (`gbuffers_entities` / `gbuffers_skybasic` / `gbuffers_clouds` / `shadow` replay).


### Prompt 061 · 2026-12-28 · Gate 2C and confirmed Gate 3 paths

- Standard 26.70 Plan B now matches each MRT and seed copy format. Normals use the live camera and sun direction follows the pack orbit. Studio preserves local shader variables and reports conversion failures before ZIP publication.
- P02 and P03 generate the shared shadow depth and shadow color. P02, P03 and P10 receive layer IDs from block.properties. Other world draws gain capture-only signatures for later identification. No new entity, hand or sky routes.
- Four C++ suites and 38 Studio tests passed. The High pack converted and compiled to iOS AIR for all 22 selected programs. A macOS runtime build and live A16 confirmation are pending, including scaled MetalFX and the next frame dump.
- [Engineering log](docs/agent_logs/2026-12-28_061_gate2c_planb.md)

### Prompt 062 · 2026-12-29 · Standard 26.70 Gate 3

- Corrected the P02/P03 layer mapping, added P04/P05 geometry and shadow replay, and kept late textured overlays separate from water. Procedural sky runs at far depth. The native hand and HUD follow presentation.
- Studio compacts optimized texture signatures, preserves explicit blending rules and supplies actor, tile midpoint and material debug inputs. The runtime snapshots geometry feedback, retains forward depth after water, batches initial clears and avoids unnecessary mip generation.
- Camera motion is continuous relative to a section anchor. The capture does not establish an absolute world origin. Celestial time uses the star transform when available. Live status effects and per-block identities remain unverified.
- Five host suites and 40 Studio tests passed. High converted 22 selected programs with zero repairs or failures. Apple Metal compiled 22 pack and four embedded sources for iOS. Rebuild both components together. [Engineering log](docs/agent_logs/2026-12-29_062_gate3_standard.md).


## 2026-12-29 · Gate 3 Standard history and quality profiles

Based on the Dec 29 `b396d5d` capture. Plan B retains independent N-1 history, matches geometry jitter to screen space, culls confirmed shadow casters, anchors the cloud layer and updates the live sun path. Universal Studio now specializes the profile and TAA graphs, reduces bloom atlas cost, elides the proven identity and folds presentation into compatible final shaders. Replay validates pulled triangles, exposes face normals and per-vertex light, and tests the eye column against visible fluid and solid surfaces.

Local coverage includes all seven C++ suites, 48 Studio tests, 150 BSL Metal sources across ten graph variants and 20 embedded/fixture shaders. Hardware acceptance remains open for motion, water, atmospheric lighting and GPU time. Dynamic block identity and distinct hand/particle effects require further evidence. See [engineering notes](docs/agent_logs/2026-12-29_064_standard_history_profiles.md).
