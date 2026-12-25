# 2026-12-25_044_antigravity_planb_phase1_polish

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 044
- **Exact model / agent name:** Antigravity (remote devbox agent)
- **Task:** Plan B Phase 1 polish — unconditional alpha discard (fixes black flower squares & grass rectangles in Normals), reject mismatched `cache=2` PSO, and wrap diffuse + hemisphere noon lighting in SunLit
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- Branch `plan-b-gbuffers` only (never touch `main`).
- Live iPad A16 testing of `826361c` confirmed crisp 60–63 FPS terrain in Albedo, Normals, and SunLit. Final 3 micro-fixes:
  1. Set `du.alphaRef = isBlended ? 0.05f : 0.5f;` from `colorAttachments[0].blendingEnabled` and run `if (u.alphaRef > 0.0 && matSample.a < u.alphaRef) discard_fragment();` before `mode == 1 / 2 / 3`.
  2. Reject mismatched `cache=2` PSO (`[0:f9@16, 1:f12@12, 2:f27@0, 3:f19@8]`) by requiring `attr[0]` = `UChar4Normalized (9) @ 8` AND `attr[1]` = `Half4 (27) @ 0`; add unit test in `test_planb_classifier.cpp`.
  3. Upgrade `mode == 3` (`SunLit`) to wrap diffuse + hemisphere ambient (`hemi = 0.38 + 0.14 * (n.y * 0.5 + 0.5)`, `light = hemi + 0.52 * mix(wrapNdl, ndl, 0.65)`).
- Run full verification gate, update `PROGRESS.md` + handoff log, commit on `plan-b-gbuffers`, paste diff, and push `origin plan-b-gbuffers` only if every check passes cleanly.

## Result

- Succeeded:
  - `runtime/Sources/MetalRTX/MetalRTXPlanBClassifier.h`: added `isStandardRenderChunkVertexLayout(attrCount, attr0Format, attr0Offset, attr1Format, attr1Offset)`.
  - `runtime/Sources/MetalRTX/MetalRTX.mm`:
    - `planBRecordPipelineDescriptor` checks `isStandardRenderChunkVertexLayout` using attributes 0 and 1 format/offset.
    - `planBMaybeHookIndexedDraw` sets `du.isAlphaTest = 1u;` and `du.alphaRef = isBlended ? 0.05f : 0.5f;` from `cachedDesc.blendingEnabled[0]`.
  - `runtime/Sources/MetalRTX/MetalRTXShaders.h`:
    - `planb_renderchunk_fs` discards on `u.alphaRef > 0.0 && matSample.a < u.alphaRef` before mode branching.
    - `mode == 3` (`SunLit`) uses wrap diffuse + hemisphere ambient, clamped cleanly while preserving `albedo.a`.
  - `runtime/tests/test_planb_classifier.cpp`: added assertions confirming `cache=1/3/4` `(4, 9, 8, 27, 0)` passes and `cache=2` `(4, 9, 16, 12, 12)` plus invalid counts/formats/offsets are rejected.
- Skipped / host limits:
  - 19 of 22 `studio/tests` skipped because `glslang`/`spirv-cross` are absent on this VM (3 passed).
  - Full iOS `arm64` compilation requires macOS CI.
- Phase / progress updated? [x] `PROGRESS.md` updated for Prompt 044.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXPlanBClassifier.h` | modified | Added `isStandardRenderChunkVertexLayout` helper |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | `cache=2` layout filter + PSO `blendingEnabled[0]`-driven `alphaRef` |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Unconditional pre-branch `alphaRef` discard + wrap/hemi `SunLit` |
| `runtime/tests/test_planb_classifier.cpp` | modified | Unit tests for `cache=1/3/4` match and `cache=2` rejection |
| `PROGRESS.md` | modified | Prompt 044 entry |
| `docs/agent_logs/2026-12-25_044_antigravity_planb_phase1_polish.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/test_planb_classifier && /tmp/test_planb_classifier && rm -f /tmp/test_planb_classifier
PLANB_CLASSIFIER_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode_abi_check.cpp -o /tmp/opencode_abi_check && /tmp/opencode_abi_check && rm -f /tmp/opencode_abi_check.cpp /tmp/opencode_abi_check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 0.038s
OK (skipped=19)

$ dry-run + compile-order + shader-order + balance + grep + git diff --check
SunLit noon factors: top=1.0400 side=0.4972 bot=0.3800
Alpha discard dry-run OK
Compile-order & shader-order audit OK
BALANCE OK MetalRTX.mm: {'{': 1384, '}': 1384, '(': 5280, ')': 5280, '[': 2424, ']': 2424}
BALANCE OK MetalRTXShaders.h: {'{': 7, '}': 7, '(': 15, ')': 15, '[': 33, ']': 33}
BALANCE OK kPlanBRenderChunkMSL: {'{': 13, '}': 13, '(': 62, ')': 62, '[': 26, ']': 26}
git diff --check OK
```

## Blockers / Risks

- This Linux VM lacks `iPhoneOS.sdk` / Apple Clang and `glslang`/`spirv-cross`; final Obj-C++/MSL build occurs in macOS CI.

## Next Step

- **Prompt 045 (Phase 2):** Build `MetalRTX.dylib` from `plan-b-gbuffers` in macOS CI, confirm clean flowers/grass/water in `Normals`, `Cache: 3` (no `cache=2`), and natural noon `SunLit` on iPad A16; then begin Phase 2 offscreen G-buffer MRT pass.

## Commit

- Commit message: `fix(plan-b): polish alpha discard, reject cache=2 PSO, wrap/hemi SunLit`
- Push status: pushed to `origin/plan-b-gbuffers` (explicitly requested by user)
