# 2026-12-25_054_gemini-helium-high_gate1_bsl_mrt_and_gbuf_debug_view

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 054
- **Exact model / agent name:** Gemini Helium (High)
- **Task:** Gate 1 — BSL Golden Target: root-cause `gbuffers_terrain` `mrt=1` + reconcile geometry `output_targets` + add on-device G-Buffer Debug View toggle
- **Status:** completed (committed and pushed on `universal-gbuffers`)

## Prompt Summary

- Branch: `universal-gbuffers` (from `3474fcc`). Never touch `main`; Plan B Standard Bedrock 26.70 only; no locked uniform ABI changes; ARC-clean ObjC++ (`__strong` on all `id<MTLTexture> *` params).
- **Task 1:** Trace `BSL_v10.1.10` `gbuffers_terrain.fsh` through `studio/converter/` to find why live logs showed `mrt=1` (`r11f_g11f_b10f`) while `gbufferContract` listed `scene=0, lm=1(rg), norm=2(view_01), mat=3`; fix root cause cleanly in `studio/converter/`; re-convert `BSL_v10.1.10_universal`; add regression test in `studio/tests/test_studio.py`.
- **Task 2:** Add an on-device `GBuf Debug` cycle button (`OFF` -> `C0 Albedo` -> `C1 Lightmap` -> `C2 Normals` -> `C3 Material` -> `Linear Depth` -> `OFF`, default `OFF`) blitting raw `C0..C3` or linearized `depthtex0` before MetalFX upscale / hand / HUD.
- Run studio tests, ABI checks, ARC pointer audit, `git diff --check`, log handoff, update `PROGRESS.md`, commit on `universal-gbuffers`, and push to `origin universal-gbuffers`.

## Root Cause Found (BSL `gbuffers_terrain` `mrt=1`)

1. **BSL v10.1.10 `gbuffers_terrain` is legitimately single-target (`mrt=1`) in default/High profile:**
   - In `shaders/raw/BSL_v10.1.10.zip`:
     - `shaders/lib/settings.glsl:64,69`: both `//#define MCBL_SS` and `//#define ADVANCED_MATERIALS` are commented out by default.
     - `shaders/shaders.properties:4-7`: `profile.HIGH` does **not** define `MCBL_SS` or `ADVANCED_MATERIALS`.
     - `shaders/program/gbuffers_terrain.glsl:424-444`: only `/* DRAWBUFFERS:0 */ gl_FragData[0] = albedo;` is active (BSL computes forward lighting inside `gbuffers_terrain` and outputs lit scene color to `colortex0`, `r11f_g11f_b10f`). Even with `MCBL_SS` + `ADVANCED_MATERIALS` enabled, BSL writes `{0, 8, 3, 6, 7}` — it **never** writes `colortex1` (which is `vlAlbedo` / volumetric light from `gbuffers_water` & `composite`) or `colortex2` (which is TAA history, `colortex2Clear = false`).
     - `gbufferContract: scene=0 norm=2(view_01) lm=1(rg) mat=3` is a **legacy v0.5/v0.6 synthetic G-buffer contract** emitted by `studio/converter/gbuffer_analyzer.py` and **ignored** in universal replay (`encodeUniversalGBufferReplay`).
   - We did **not** fabricate fake `C1..C3` outputs in BSL's shader (per zero-guessing / zero per-pack hardcoding rules).
2. **Real `studio/converter/` bug uncovered & fixed:**
   - `_parse_drawbuffers_all()` scans un-preprocessed `#ifdef` branches, so BSL's `manifest.json` falsely listed 5 phantom targets (`['colortex0', 'colortex8', 'colortex3', 'colortex6', 'colortex7']`) for `gbuffers_terrain` (and 4 for `gbuffers_water`, 4 for `gbuffers_clouds`, 5 for `entities`/`block`/`textured`/`basic`/`hand`), because `pipeline.py:353` copied `patch.output_targets` without reconciling against `compiled.mrt_color_slots` (unlike fullscreen passes at `pipeline.py:595`).
   - `msl_compiler.py:1127` defaulted `mrt_color_slots = [0]` even for `fragment void` geometry passes (like `gbuffers_clouds`).
   - `validator.py:384` required non-empty `output_targets` even for `fragment void` geometry passes.
   - `MRTXPackManager.mm:3052` logged `gbufferContract:` without noting `(legacy synth only, unused in universal)` on universal packs.

## Result

- **Task 1 (Studio MRT Reconciliation):**
  - `studio/converter/msl_compiler.py`: set `mrt_color_slots = []` when `ret_type == "void"`.
  - `studio/converter/pipeline.py`: reconciled non-shadow geometry pass `output_targets` against `compiled.mrt_color_slots` (drops phantom dead-`#ifdef` targets like BSL `C8/C3/C6/C7`, preserves active MRT outputs, includes undeclared extra `gl_FragData[N]` writes like SEUS `gbuffers_skybasic`, and emits `[]` for `fragment void` passes like BSL `gbuffers_clouds`).
  - `studio/converter/validator.py`: allowed `output_targets == []` when `stage in ("gbuffers", "shadow")`.
  - `runtime/Sources/MetalRTX/MRTXPackManager.mm`: annotated `gbufferContract` log line as `(legacy synth only, unused in universal)` when `info.isUniversalPack` is `YES`.
  - `studio/tests/test_studio.py`: added `test_geom_output_targets_reconciled_with_compiled_msl` covering all 4 cases (`#ifdef`-inflated single-output `gbuffers_terrain`, active 4-target MRT `gbuffers_water`, undeclared 2-target `gbuffers_skybasic`, and `fragment void` `gbuffers_clouds`).
  - Re-converted `shaders/prepared/BSL_v10.1.10_universal.mclpack`: `status=PASSED`, `validator passed=True errors=0 warnings=0`, `GEOM_MISMATCHES=0`, `dup_tpl=[]`, `leftovers=[]`, `terrain_fc63=True`, `terrain_discard=True`.
- **Task 2 (On-Device G-Buffer Debug View Toggle):**
  - `runtime/Sources/MetalRTX/MetalRTXMenu.h` / `MetalRTXMenu.mm`: added in-memory `gbufDebugView` (default `0=OFF`, not persisted so restarts always start clean) and `GBuf Debug` row under `Plan B` section (`OFF`, `C0 Albedo`, `C1 Lightmap`, `C2 Normals`, `C3 Material`, `Linear Depth`).
  - `runtime/Sources/MetalRTX/MetalRTXShaders.h`: added `mrtx_gbuf_debug_view_frag` reusing `PostProcessUniforms` (48 B, zero ABI changes). Modes `1..4` blit raw `colortex0..3` (black if unallocated via `u.vibrance <= 0.5`); mode `5` samples `depth2d<float>` (`depthtex0`), linearizes via `eu.nearPlane`/`eu.farPlane` into `[0, 1]` grayscale (near = dark, far = bright, sky = `1.0`).
  - `runtime/Sources/MetalRTX/MetalRTX.mm`: compiled `gbufDebugViewPSO` alongside `vvDebugViewPSO`, and inside `executePackOnCommandBuffer` (immediately after `gbuffers_*` / `synthGBuffer` and before `deferred*`/`composite*`, before MetalFX upscale / hand / HUD) blits the active debug mode with zero per-frame heap allocations. When `OFF`, rendering is 100% unchanged.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `studio/converter/msl_compiler.py` | modified | `mrt_color_slots = []` for `fragment void` geometry passes |
| `studio/converter/pipeline.py` | modified | Reconcile geometry `output_targets` against `compiled.mrt_color_slots` |
| `studio/converter/validator.py` | modified | Allow `output_targets == []` on `gbuffers`/`shadow` void passes |
| `studio/tests/test_studio.py` | modified | Added `test_geom_output_targets_reconciled_with_compiled_msl` |
| `runtime/Sources/MetalRTX/MRTXPackManager.mm` | modified | Annotated `gbufferContract` log line as legacy synth only in universal mode |
| `runtime/Sources/MetalRTX/MetalRTXMenu.h` | modified | Added `int gbufDebugView` to `MetalRTXSettingsSnapshot` |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | modified | Added `GBuf Debug` cycle control (default `OFF`, in-memory) under `planb` |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Added `mrtx_gbuf_debug_view_frag` (reuses `PostProcessUniforms` 48 B) |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Added `gbufDebugViewPSO` and raw G-buffer / linearized `depthtex0` blit path |
| `PROGRESS.md` | modified | Updated header and appended Prompt 054 |
| `docs/agent_logs/2026-12-25_054_gemini-helium-high_gate1_bsl_mrt_and_gbuf_debug_view.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ task-676: C++17 ABI check + C++ tests + ObjC++ balance/ARC/reflection + kPostProcessMSL check + git diff --check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256
(static_asserts also verified in MetalRTXShaders.h: PlanBDrawUniforms=64, PlanBGBufferUniforms=32)
PLANB_CLASSIFIER_TESTS_PASS (x2: g++, clang++)
PLANB_MATH_TESTS_PASS (x2: g++, clang++)
OK MRTXPackManager.h (braces=2/2, parens=166/166, brackets=2/2)
OK MRTXPackManager.mm (braces=367/367, parens=1015/1015, brackets=1093/1093)
OK MetalRTX.mm (braces=1591/1591, parens=6002/6002, brackets=2678/2678)
OK MetalRTXMenu.h (braces=2/2, parens=11/11, brackets=0/0)
OK MetalRTXMenu.mm (braces=247/247, parens=919/919, brackets=905/905)
OK MetalRTXPlanBClassifier.h (braces=6/6, parens=13/13, brackets=0/0)
OK MetalRTXPlanBMath.h (braces=53/53, parens=199/199, brackets=491/491)
OK MetalRTXShaders.h (braces=8/8, parens=20/20, brackets=33/33)
OK kPostProcessMSL balanced & mrtx_gbuf_debug_view_frag unique
GIT DIFF CHECK OK

$ task-674: python3 -m unittest discover -s studio/tests -v
Ran 32 tests in 106.223s
OK

$ BSL_v10.1.10_universal.mclpack re-conversion + validator + MSL hygiene
BSL status=PASSED success=True errors=0
  shadow                 out=['shadowtex0'] msl_outs=1 void=False ok=True
  gbuffers_skybasic      out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_skytextured   out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_clouds        out=[] msl_outs=0 void=True ok=True
  gbuffers_terrain       out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_water         out=['colortex0', 'colortex1'] msl_outs=2 void=False ok=True
  gbuffers_entities      out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_block         out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_textured      out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_basic         out=['colortex0'] msl_outs=1 void=False ok=True
  gbuffers_hand          out=['colortex0'] msl_outs=1 void=False ok=True
GEOM_MISMATCHES=0
terrain_fc63=True terrain_discard=True
BSL validator: passed=True errors=0 warnings=0
dup_tpl=[] leftovers=[]
```

## Blockers / Risks

- Host Linux lacks `xcrun metal` / `iPhoneOS.sdk`; macOS CI build + on-device iPad A16 testing is required to confirm Xcode/Metal compilation of `mrtx_gbuf_debug_view_frag` and visually inspect `C0`–`C3` and `Linear Depth`.
- Re-converting the other 3 prepared packs (`MakeUp`, `Complementary`, `SEUS`) will also pick up the `output_targets` reconciliation fix on the next sweep.
- Because BSL v10.1.10 default/High is forward-lit (`gbuffers_terrain` writes only `C0`), `C1` (`vlAlbedo`) will legitimately stay black on land pixels (unless water is visible) and `C2` (TAA history) stays black until `composite3`/`5`/`7` populate it; if future testing wants BSL's optional multi-target PBR G-buffer (`08367`), `MCBL_SS` + `ADVANCED_MATERIALS` must be enabled in BSL pack options.

## Next Step

- **Gate 2:** Build `MetalRTX.dylib` on macOS CI from `universal-gbuffers`, sideload the updated `.ipa` + re-converted `BSL_v10.1.10_universal.mclpack` via LocalSend → LiveContainer, use the new `GBuf Debug` toggle (`C0 Albedo`, `C1 Lightmap`, `C2 Normals`, `C3 Material`, `Linear Depth`) to verify BSL's `C0` terrain rendering and `depthtex0` Z-convention/range on-device, then move to clean BSL daylight verification.
