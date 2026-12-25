# 2026-12-25_035_sodium_iris_hud_redesign

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 035
- **Exact model / agent name:** `DeepSeek V4.1 Flash 1214 Free` (model ID `deepseek-v4.1-flash-free`, provider `opencode`)
- **Task:** Phase 1C Sodium/Iris-style MetalRTX settings HUD redesign
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- Inspect existing HUD/runtime controls and inventory every real setting/toggle/slider/pack selector/diagnostic action.
- Redesign MetalRTX in-game UI to Sodium/Iris settings aesthetic: smoked translucent dark panels `rgba(10,12,16,0.82)`, `0–2pt` corners, `1pt` dark borders/dividers, bold monospaced typography with 1pt dark shadow, 2pt vertical active-section accent bar, square checkboxes (green check / red X), zero rounded card bloat/neon/emoji/placeholders.
- Add 2-column layout with left live `Search...` sidebar + grouped nav (`MetalRTX` -> General/Plan B/Quality, `Shader Packs`, `Display & UI`, `Diagnostics`) and right `UIScrollView` with tight single-row controls.
- Keep minimal floating toggle button. Respect `safeAreaInsets` on iPhone/iPad portrait/landscape/split; add working `GUI Scale` (`Auto`, `0.75x`, `1.0x`, `1.25x`, `1.5x`) persisted at `com.metalrtx.guiScale`; relayout live on scale/rotation with row height >=32pt.
- Keep every existing setting wired including Plan B `Off / Albedo / Normals / SunLit`, VV/shader controls, pack selector, profiles, dynamic pack options, FPS/VV badge, Dump Frame, Reset Defaults.
- Run one-shell verification gate (ABI, 22 tests, static Obj-C++ UI audit); update `PROGRESS.md`, write this log, commit locally on `plan-b-gbuffers`, no push.

## Result

- Rewrote `runtime/Sources/MetalRTX/MetalRTXMenu.mm` with Sodium/Iris-style two-column settings UI while preserving all persisted settings keys/default migration, pack manager wiring, dynamic pack options, FPS/VV pill, dump callback and reset behavior.
- Added `MetalRTXSetPlanBMode(int)` bridge in `runtime/Sources/MetalRTX/MetalRTX.mm` and removed the old duplicate Plan B floating button from `MetalRTX.mm`; Plan B control now lives in the Plan B section and remains paired with `planBModeAtomic`.
- Added `com.metalrtx.guiScale` persistence, safe-area-aware overlay layout callback, rotation/resize relayout, and GUI Scale relayout.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | rewritten | Sodium/Iris two-column settings UI with real controls |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | added `MetalRTXSetPlanBMode`, removed old duplicate Plan B pill/button |
| `PROGRESS.md` | modified | Phase 1C marked complete |
| `docs/agent_logs/2026-12-25_035_sodium_iris_hud_redesign.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode/abi_check_035.cpp -o /tmp/opencode/abi_check_035 && /tmp/opencode/abi_check_035 && echo "ABI_CHECK_PASS"
ABI_CHECK_PASS

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 13.820s
OK

$ python3 static Obj-C++ UI audit (balanced delimiters, @implementation/@end, @selector targets, safeAreaInsets+guiScale relayout, placeholder/TODO markers)
STATIC_UI_AUDIT_PASS delims_ok=true ifaces=3 impls=3 ends=6 selectors=['onCheckboxTapped:', 'onDumpTapped:', 'onPillPanned:', 'onReloadPacks:', 'onResetDefaultsTapped:', 'onSearchChanged:', 'onSectionTapped:', 'onSliderChanged:', 'onStepperNext:', 'onStepperPrev:', 'onTogglePanel:'] safeAreaInsets+guiScale_relayout=true placeholders=0
```

## Blockers / Risks

- Linux host has no iOS UIKit SDK, so Objective-C++ UI compilation/runtime layout could not be built here; verify on iPad/iPhone A16 target during next device build.
- Auto GUI scale is clamped to fit safe screen dimensions; on very short landscape iPhones the panel uses compact scale and scrollable right pane.

## Next Step

- **Prompt 036:** build runtime IPA, install via LocalSend/LiveContainer, and validate 2-column layout, live search, GUI Scale and rotation/safe-area relayout on iPad + iPhone.

## Commit

- Commit message: `feat(ui): redesign MetalRTX HUD with Sodium/Iris-style settings menu`
- Push status: not pushed
