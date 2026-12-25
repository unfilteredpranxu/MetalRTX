# 2026-12-25_053_gemini-helium-xhigh_universal_gbuffers_audit_fixes

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 053
- **Exact model / agent name:** Gemini Helium (XHigh)
- **Task:** Fix all 4 forensic audit findings (1 P0 + 3 P1) on `universal-gbuffers` prior to macOS CI build
- **Status:** completed (local commit on `universal-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- Fix 4 generic audit findings on `universal-gbuffers` without pushing, without pack-specific hacks, without ABI changes, and without `id<MTLRenderPipelineReflection>`:
  1. **P0:** Deduplicate `spirv-cross` `template<...>` helpers (e.g. `mod`, `spvSMod`, `spvUnsafeArray`) inside combined geometry `.metal` files (`msl_compiler.py`) + regression test in `studio/tests/test_studio.py`.
  2. **P1 #1:** Inject `layout(constant_id = 63) const bool MRTX_CUTOUT_DISCARD = false;` cutout alpha-test on `gtexture` alpha `< 0.5` at `_mrtx_v_uv0` in `gbuffers_terrain`/`gbuffers_terrain_cutout`, accept slot `63` in `validator.py` for `"universal"`, and specialize a second `gbuffers_terrain_cutout` PSO (`fc63=true`) in `MRTXPackManager.mm` (`fc63=false` on opaque `gbuffers_terrain`).
  3. **P1 #2:** Clear `terrainWrittenMask` slots at frame start in `encodeUniversalGBufferReplay` Step A while `gbuffers_skybasic` is not yet replayed (preserving non-terrain temporal buffers).
  4. **P1 #3:** Blit-copy self-aliased `waterPass` `colortexPingA[N]` → `colortexPingB[N]` (`MRTX_UnivPreWaterSnapshot`) right before Step D and bind `colortexPingB[N]` instead of `res.shadowWhiteTex`.
- Re-convert all 4 packs in `shaders/raw/` → `shaders/prepared/`, verify zero duplicate templates, zero leftovers, cutout `discard_fragment()` in all 4 `gbuffers_terrain.metal`, validator `PASSED (e=0)`, run full local gate, and commit locally on `universal-gbuffers`.

## Result

- What succeeded:
  - All 4 fixes applied cleanly with zero pack-specific branches, zero locked ABI changes, and zero `id<MTLRenderPipelineReflection>`.
  - Re-converted all 4 packs in `shaders/prepared/` (`task-545`, 8m57s):
    - `MakeUp-UltraFast-9.6b_universal`: `PASSED | val=True (e=0) | converted=17 | failed=0 | deferred_v06=0 | auto_repaired=0`
    - `BSL_v10.1.10_universal`: `PASSED | val=True (e=0) | converted=22 | failed=0 | deferred_v06=0 | auto_repaired=1 | deferred_v05_compute=3`
    - `ComplementaryReimagined_r5.10.1_universal`: `PASSED | val=True (e=0) | converted=20 | failed=0 | deferred_v06=0 | auto_repaired=11 | deferred_v05_compute=3`
    - `SEUS-Renewed-v1.0.1_universal`: `PASSED | val=True (e=0) | converted=20 | failed=0 | deferred_v06=0 | auto_repaired=0`
  - Post-sweep audit confirmed across all 4 packs: `dup_tpl=[]`, `leftovers=[]`, `bad_depth=[]`, `vbuf_coll=[]`, `terrain_fc63=True`, `terrain_discard=True`, `terrain_mod_count` = `0` (`BSL`), `1` (`Complementary`), `1` (`MakeUp`), `1` (`SEUS`).
  - Added regression test `test_audit_dedup_templates_and_cutout_fc63` in `studio/tests/test_studio.py`.
- What failed or was skipped:
  - Nothing failed on final verification. `xcrun metal` / `iPhoneOS.sdk` remain unavailable on Linux, so Apple Metal compilation happens on macOS CI next.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `studio/converter/contract.py` | modified | Added `CUTOUT_DISCARD_CONSTANT_ID = 63` |
| `studio/converter/glsl_patcher.py` | modified | Injected `MRTX_CUTOUT_DISCARD` (`constant_id = 63`) `gtexture` alpha `< 0.5` discard on `gbuffers_terrain`/`gbuffers_terrain_cutout` |
| `studio/converter/msl_compiler.py` | modified | Added `_extract_top_level_template_blocks()` and `_dedup_spirv_cross_templates()` in `compile_geometry_pair_to_msl()` |
| `studio/converter/validator.py` | modified | Allowed `CUTOUT_DISCARD_CONSTANT_ID` (`63`) in `universal` manifests |
| `studio/tests/test_studio.py` | modified | Added `test_audit_dedup_templates_and_cutout_fc63` |
| `runtime/Sources/MetalRTX/MRTXPackManager.mm` | modified | Bound `fc63=false` on opaque `gbuffers_terrain` and compiled specialized `gbuffers_terrain_cutout` PSO (`fc63=true`) |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Step A `forceTerrainClear` for sky-smear prevention + Step D `MRTX_UnivPreWaterSnapshot` blit copy and `waterReadOverrides` |
| `PROGRESS.md` | modified | Updated header and added Prompt 053 entry |
| `docs/agent_logs/2026-12-25_053_gemini-helium-xhigh_universal_gbuffers_audit_fixes.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ task-547: ABI + C++ + ObjC++ balance/ARC/reflection + P1 invariants + git diff --check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32
PLANB_CLASSIFIER_TESTS_PASS
PLANB_CLASSIFIER_TESTS_PASS
PLANB_MATH_TESTS_PASS
PLANB_MATH_TESTS_PASS
OK MRTXPackManager.h / MRTXPackManager.mm / MetalRTX.mm / ... (11/11 balanced, zero id<MTLRenderPipelineReflection>, zero ARC-banned prefixes)
OK P1 runtime invariants present
GIT DIFF CHECK OK

$ task-546: python3 -m unittest discover -s studio/tests -v
Ran 31 tests in 121.986s
OK

$ post-sweep forensic check on shaders/prepared/*_universal.mclpack
BSL_v10.1.10_universal.mclpack: dup_tpl=[] leftovers=[] bad_depth=[] vbuf_coll=[] terrain_fc63=True terrain_discard=True terrain_mod_count=0
ComplementaryReimagined_r5.10.1_universal.mclpack: dup_tpl=[] leftovers=[] bad_depth=[] vbuf_coll=[] terrain_fc63=True terrain_discard=True terrain_mod_count=1
MakeUp-UltraFast-9.6b_universal.mclpack: dup_tpl=[] leftovers=[] bad_depth=[] vbuf_coll=[] terrain_fc63=True terrain_discard=True terrain_mod_count=1
SEUS-Renewed-v1.0.1_universal.mclpack: dup_tpl=[] leftovers=[] bad_depth=[] vbuf_coll=[] terrain_fc63=True terrain_discard=True terrain_mod_count=1
ALL 4 PACKS PASSED P0 + P1 VERIFICATION
```

## Blockers / Risks

- Host Linux lacks `xcrun metal` / `iPhoneOS.sdk`; ready to push `universal-gbuffers` for macOS CI build when authorized by the user.

## Next Step

- Build `MetalRTX.dylib` on macOS CI from `universal-gbuffers` (when user authorizes push), inject local `.ipa`, and sideload via LocalSend → LiveContainer for live testing on iPad A16 (`MakeUp-UltraFast-9.6b_universal` → `BSL` → `Complementary` → `SEUS-Renewed`).

## Commit

- Commit message: `fix(universal): deduplicate MSL templates, add fc63 cutout, clear terrain sky, snapshot pre-water`
- Push status: not pushed
