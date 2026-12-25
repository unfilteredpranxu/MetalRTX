# 2026-12-25_056_gemini-helium-high_gate1b_depth_msl_ci_and_unified_logger

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 056
- **Exact model / agent name:** Gemini Helium (High)
- **Task:** Gate 1B — Fix `depth2d::sample().r` MSL crash + add macOS CI `kPostProcessMSL` compile check + single unified detailed logger (`metalrtx_full_report.txt`)
- **Status:** completed (committed and pushed on `universal-gbuffers`)

## Prompt Summary

- Branch: `universal-gbuffers` (from `4e16708`). Do not touch `main`; Plan B Standard Bedrock 26.70 only; no locked uniform ABI changes; ARC-clean ObjC++ (`__strong` on all `id<MTLTexture> *` params).
- **Task 1:** Remove `.r` on scalar `worldDepth.sample(nearSamp, uvC)` in `mrtx_gbuf_debug_view_frag` (`MetalRTXShaders.h`), audit all `depth2d::sample()` calls across `MetalRTXShaders.h` and `studio/converter/`, and confirm `gbufDebugView != 0` blits and returns early.
- **Task 2:** Add a fast macOS CI step in `.github/workflows/build-runtime.yml` extracting `kPostProcessMSL` and compiling it with `xcrun --sdk iphoneos metal -std=ios-metal2.4 -Wall -Wno-unused-function -c`.
- **Task 3:** Create a single unified human-readable diagnostic log `Documents/MetalRTX/metalrtx_full_report.txt` mirroring inline `[ERROR]` banners, startup/core PSO health, full active pack breakdown (including geometry/shadow passes), and live `[SNAPSHOT]` blocks on every mode/toggle/pack/profile change and manual dump, with thread-safe bounded file rotation and zero per-frame allocations on the render hot path.

## Result

- **Task 1 (`runtime/Sources/MetalRTX/MetalRTXShaders.h`):**
  - Removed `.r` on `worldDepth.sample(nearSamp, uvC)` inside `mrtx_gbuf_debug_view_frag` (line 997).
  - Audited all 5 `depth2d` variables (`depthTex`, `depthTex0`, `planBDepthTex`, `worldDepth`, `worldDepthTex`) in `kPostProcessMSL` and `studio/converter/`: zero remaining `.sample().r`/`.x` swizzles.
  - Verified `executePackOnCommandBuffer` blits and returns `YES` early when `gbufDebugView != 0` (right after `gbuffers_*` / `synthGBuffer`, before `deferred*`/`composite*`/`final`).
- **Task 2 (`.github/workflows/build-runtime.yml`):**
  - Added step `Compile-check kPostProcessMSL with Apple xcrun metal` before `Build MetalRTX.dylib (arm64, iOS 16+)`, extracting `kPostProcessMSL` to `build/kPostProcessMSL_check.metal` and compiling with `xcrun --sdk iphoneos metal -std=ios-metal2.4 -Wall -Wno-unused-function -c`.
- **Task 3 (Unified Logger — `MRTXPackManager.h/.mm`, `MetalRTXMenu.h/.mm`, `MetalRTX.mm`):**
  - Added `MRTXFullReportReset`, `MRTXFullReportAppend` (thread-safe `os_unfair_lock`, rotates at ~2 MB), and `MRTXFullReportError` (prominent inline `[ERROR]` banner) writing to `<Documents>/MetalRTX/metalrtx_full_report.txt` (existing logs untouched).
  - Mirrored `MRTXSessionLogReset`, `MRTXSessionLogAppend`, `MRTXPackManagerLogDebug`, `writePackErrorLog`, and `writeErrorLogAsync` into `metalrtx_full_report.txt`.
  - Logged `[STARTUP] kPostProcessMSL compile: OK` and `[STARTUP] Core PSOs:` (`OK`/`NIL` for every core PSO + `metalFXScaler`).
  - Expanded `[PACK]` breakdown in `MRTXPackManager.mm` to include `fmtV`, `univ`, `Geometry/Shadow Passes` (`vs`, `fs`, `mrt`, `formats`, `fc63`, `outputs`, `status`), and `Passes` (`mrt(slotCount)`, `status`).
  - Added `MetalRTXNotifySettingsChanged(const char *reason)` (atomic static C string, zero heap allocation) invoked from `MetalRTXMenu.mm` on `shadersEnabled`, `metalFX`, `planBMode`, `gbufDebugView`, `renderScale`, `activePack`, and `profile` changes (plus `"manual_dump"` in `MetalRTXRequestFrameDump`).
  - Factored `attachProbeReadbackHandler(...)` out of `executePackOnCommandBuffer` so both normal frames and the `gbufDebugView != 0` early-return branch emit `[SNAPSHOT reason=...]`, `[UNIFORMS_FULL]`, `[DEPTH_PROBE]`, per-pass `[PROBE]` lines (including `gbuf_debug`), and `[POST_COPY]` into `metalrtx_full_report.txt`.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Removed `.r` on `worldDepth.sample(nearSamp, uvC)` |
| `.github/workflows/build-runtime.yml` | modified | Added `Compile-check kPostProcessMSL with Apple xcrun metal` step |
| `runtime/Sources/MetalRTX/MRTXPackManager.h` | modified | Declared `MRTXFullReportReset/Append/Error` |
| `runtime/Sources/MetalRTX/MRTXPackManager.mm` | modified | Implemented unified `metalrtx_full_report.txt`, mirrored all logs/errors, expanded `[PACK]` geometry/shadow breakdown |
| `runtime/Sources/MetalRTX/MetalRTXMenu.h` | modified | Declared `MetalRTXNotifySettingsChanged` |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | modified | Fired `MetalRTXNotifySettingsChanged` on `shadersEnabled`, `metalFX`, `planBMode`, `gbufDebugView`, `renderScale`, pack, and profile changes |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Logged startup/PSO health, added `[SNAPSHOT]` header, factored `attachProbeReadbackHandler`, probed `gbuf_debug` on early return, mirrored runtime errors |
| `PROGRESS.md` | modified | Updated header and appended Prompt 056 |
| `docs/agent_logs/2026-12-25_056_gemini-helium-high_gate1b_depth_msl_ci_and_unified_logger.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ task-776: MSL depth2d audit + kPostProcessMSL extraction + ABI + C++ + ObjC++ balance/ARC + CI YAML + git diff --check
depth2d vars: ['depthTex', 'depthTex0', 'planBDepthTex', 'worldDepth', 'worldDepthTex']
OK kPostProcessMSL extracted (46626 bytes), zero depth2d::sample() swizzles, balanced
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256
PLANB_CLASSIFIER_TESTS_PASS (x2: g++, clang++)
PLANB_MATH_TESTS_PASS (x2: g++, clang++)
OK MRTXPackManager.h (braces=2/2, parens=169/169, brackets=2/2)
OK MRTXPackManager.mm (braces=385/385, parens=1055/1055, brackets=1132/1132)
OK MetalRTX.mm (braces=1598/1598, parens=6045/6045, brackets=2683/2683)
OK MetalRTXMenu.h (braces=2/2, parens=12/12, brackets=0/0)
OK MetalRTXMenu.mm (braces=247/247, parens=928/928, brackets=907/907)
OK MetalRTXPlanBClassifier.h (braces=6/6, parens=13/13, brackets=0/0)
OK MetalRTXPlanBMath.h (braces=53/53, parens=199/199, brackets=491/491)
OK MetalRTXShaders.h (braces=8/8, parens=20/20, brackets=33/33)
CI build-runtime steps: ['Checkout repository', 'Compile-check kPostProcessMSL with Apple xcrun metal', 'Build MetalRTX.dylib (arm64, iOS 16+)', 'Upload MetalRTX.dylib artifact']
GIT DIFF CHECK OK

$ task-777: python3 -m unittest discover -s studio/tests -v
Ran 32 tests in 98.733s
OK
```

## Blockers / Risks

- Host Linux lacks `xcrun metal` / `iPhoneOS.sdk`; the new macOS CI step will now catch any `kPostProcessMSL` syntax/type errors immediately before producing a `.dylib`.

## Next Step

- Pull macOS CI `MetalRTX.dylib` from `universal-gbuffers`, sideload `.ipa` + re-converted `BSL_v10.1.10_universal.mclpack` via LocalSend → LiveContainer, test `GBuf Debug` (`C0 Albedo` + `Linear Depth`) on iPad A16, and share `Documents/MetalRTX/metalrtx_full_report.txt` to confirm Gate 2 depth reconstruction and clean BSL daylight.
