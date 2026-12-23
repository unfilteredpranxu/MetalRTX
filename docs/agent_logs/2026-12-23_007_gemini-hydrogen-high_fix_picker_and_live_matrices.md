# 2026-12-23_007_gemini-hydrogen-high_fix_picker_and_live_matrices

## Metadata

- **Date:** 2026-12-23
- **Prompt number:** 007
- **Exact model / agent name:** Gemini Hydrogen (High)
- **Task:** `MetalRTX v0.4.1` — Fix `Built-in ▾` Pack Picker Tap + `Bloom` Clipping & Wire Live MCPE 26.70 Pass-3 Matrices into `MRTXFrameUniforms`
- **Status:** completed locally (all static checks & matrix inverse unit test pass; ready for `macos-15-intel` CI build and `v0.4.1` LiveContainer test)

## Prompt Summary / Verbatim Instructions

- Fix two UI issues observed in `v0.4` on A16 (`iPad15,7`) and wire live Pass-3 `RenderChunk` matrices discovered in `842c5fc6.json`:
  1. **Pack Picker & `Bloom` Clipping (`MetalRTXMenu.mm`):**
     - Ensure `Built-in ▾` picker opens reliably on a single tap inside LiveContainer/MCPE (`showsMenuAsPrimaryAction = YES`, `userInteractionEnabled = YES` across picker + ancestors, `UIButtonConfiguration` replacing deprecated `contentEdgeInsets`, plus `UIAlertController` action-sheet fallback).
     - Fix top clipping of the `Bloom` label right below `Built-in ▾`.
     - Update panel header to `MetalRTX v0.4.1`.
     - Log discovered pack count & pack IDs to `Documents/metalrtx_debug.txt` inside `MRTXPackManager` on scan/reload.
  2. **Live MCPE 26.70 `RenderChunk` Matrices (`MetalRTX.mm`):**
     - From live A16 `842c5fc6.json` Pass 3 (`RenderChunk`, `stage: "vertex"`, `index: 0`, `storageMode: Shared`): `[0..15]` = projection/view-proj, `[20..31]` = camera rotation rows, `[36..39]` = `(invW, invH, W, H)`, `[43]` = `frameTimeCounter`, `[52..63]` = inverse camera rotation rows.
     - On Pass 3 draw call 0 only (`1 × 256 B` `memcpy`), sanity-check `buf[38..39]` against `(drawableW, drawableH)` within `2.0 px` and populate `MRTXFrameUniforms.viewProj`, guarded `invViewProj` (identity fallback if determinant near 0), and `frameTimeCounter`. Zero allocations, zero overhead in normal gameplay.
  3. Run static verification, update `PROGRESS.md`, write this log, and commit locally on `main` (do not push yet).

## Result

- **What succeeded:**
  - Updated `runtime/Sources/MetalRTX/MetalRTXMenu.mm`:
    - Migrated `packPickerButton` to `UIButtonConfiguration` (`plainButtonConfiguration` + `NSDirectionalEdgeInsetsMake(4, 10, 4, 10)`, zero deprecated `contentEdgeInsets`), enforced `userInteractionEnabled = YES` on `panel`, `rootStack`, `packRow`, `picker`, `scroll`, and `dynStack`, kept `showsMenuAsPrimaryAction = YES`, and attached `onPackPickerFallbackTapped:` (`UIAlertControllerStyleActionSheet` with scene/window `rootViewController` lookup + popover anchor).
    - Fixed `Bloom` label top clipping by disabling automatic scroll inset adjustments (`UIScrollViewContentInsetAdjustmentNever`), adding `6.0pt` top/bottom constraints on `dynStack` inside `scroll`, setting `scroll.clipsToBounds = YES`, `rootStack.spacing = 8.0`, and expanding `scrollHeightConstraint` to `222.0` (`235.0` for `.mclpack`).
    - Updated panel header to `MetalRTX v0.4.1`.
  - Updated `runtime/Sources/MetalRTX/MRTXPackManager.mm`:
    - Added `appendDebugLogLine` logging `pack_scan count=N packs=[...]` to `Documents/metalrtx_debug.txt` inside `rescanPacks`.
  - Updated `runtime/Sources/MetalRTX/MetalRTX.mm` & `docs/renderdragon_metal_map.md`:
    - Added `pendingPass3EncoderPtr` atomic fast-path gate set on Pass 3 (`worldPassIndex == 2`, draw 0 only) and cleared immediately on the first `draw*` or `endEncoding` call.
    - Added `tryCapturePass3LiveMatrices` (`256 B` `memcpy`, `buf[38..39]` dimension check within `2.0 px`, finiteness check, guarded 4×4 `invertMatrix4x4` with `|det| < 1e-8` identity fallback) populating `MRTXFrameUniforms.viewProj`, `invViewProj`, and `frameTimeCounter` (`buf[43]`).
    - Documented the verified Pass-3 `[0..63]` layout in `docs/renderdragon_metal_map.md` Section 3.1.
- **Phase / progress updated?** [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXMenu.mm` | modified | `UIButtonConfiguration` pack picker + `UIAlertController` fallback, `UIScrollView` inset/clipping fix, header `MetalRTX v0.4.1` |
| `runtime/Sources/MetalRTX/MRTXPackManager.mm` | modified | Logs discovered pack count & IDs to `Documents/metalrtx_debug.txt` on scan/reload |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Pass-3 draw-0 live matrix/time capture (`buf[0..15]`, `buf[38..39]` validation, `buf[43]`, guarded `invertMatrix4x4`) into `MRTXFrameUniforms` |
| `docs/renderdragon_metal_map.md` | modified | Documented live A16 Pass-3 `RenderChunk` vertex `buffer(0)` layout (`842c5fc6.json`) |
| `PROGRESS.md` | modified | Recorded Prompt 007 `v0.4.1` fixes and updated next step |
| `docs/agent_logs/2026-12-23_007_gemini-hydrogen-high_fix_picker_and_live_matrices.md` | created | This log |

## Verification (commands + real output)

```text
$ grep -rnE '@property.*(copy|new|alloc|mutableCopy)[A-Z]' runtime/Sources/MetalRTX/
ZERO ARC-banned properties: OK

$ grep -rnP '(?<![a-zA-Z0-9_])typeof\s*\(' runtime/Sources/MetalRTX/
ZERO bare typeof(: OK

$ grep -rn 'blitCommandEncoder\|copyFromTexture' runtime/Sources/MetalRTX/
runtime/Sources/MetalRTX/MetalRTX.mm:1352:    // (NEVER raw MTLBlitCommandEncoder copyFromTexture, which rotated/corrupted

$ grep -rn '@R"' runtime/Sources/MetalRTX/
ZERO @R" errors: OK

$ grep -rn 'contentEdgeInsets' runtime/Sources/MetalRTX/
ZERO contentEdgeInsets: OK

$ # C/C++ header syntax checks + invertMatrix4x4 unit test (projection matrix + singular fallback)
invertMatrix4x4 unit test: OK

$ # Delimiters, static-init, and menu audit
runtime/Sources/MetalRTX/MRTXPackManager.h: OK (120 lines, {}=0, ()=71, []=0, bad_globals=0)
runtime/Sources/MetalRTX/MRTXPackManager.mm: OK (1326 lines, {}=129, ()=349, []=353, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXMenu.h: OK (46 lines, {}=2, ()=9, []=0, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXMenu.mm: OK (968 lines, {}=110, ()=312, []=410, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTXShaders.h: OK (366 lines, {}=3, ()=4, []=10, bad_globals=0)
runtime/Sources/MetalRTX/MetalRTX.mm: OK (2482 lines, {}=361, ()=1621, []=573, bad_globals=0)
MetalRTXMenu v0.4.1 checks: OK
```

## Blockers / Risks

- **First `arm64-apple-ios` compile of `v0.4.1` awaits CI:** `.github/workflows/build-runtime.yml` on `macos-15-intel`.
- **On-device verification items for `v0.4.1`:**
  - Verify tapping `Built-in ▾` opens the pack list on first tap (either via `UIMenu` or `UIAlertController` fallback) and switching to `MetalRTX Cinema` works cleanly.
  - Verify `Bloom` label has zero top clipping inside the floating panel.
  - Verify `Documents/metalrtx_debug.txt` logs `pack_scan count=... packs=[MetalRTX_Cinema]`.
  - Verify `MRTXFrameUniforms.viewProj` / `invViewProj` / `frameTimeCounter` populate cleanly from Pass 3 without matrix artifacts.

## Next Step

1. Push `main` to trigger `.github/workflows/build-runtime.yml` (`macos-15-intel`) and download `MetalRTX.dylib`.
2. Run `python3 scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.4.1` → `build/MetalRTX-v0.4.1.ipa`.
3. Transfer via **LocalSend → LiveContainer** and test all `v0.4.1` fixes on A16 (`iPad15,7`).

## Commit

- Commit message: `fix(v0.4.1): fix pack picker tap and clipping, log pack scan, and wire live Pass-3 matrices`
- Push status: not pushed (`git push -u origin main`)
