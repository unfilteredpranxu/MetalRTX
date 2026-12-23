# Agent Log 017 — Studio v0.4.1 & MetalRTX v0.5.1: `in.texCoord`, `vec4 texcoord`, `DRAWBUFFERS`, Real LUT Bundling, UI Polish & Fast CI

- **Date:** 2026-12-23
- **Model / Agent:** Antigravity (exact backend model ID not exposed in session metadata)
- **Branch / Base Commit:** `main` (base `002f389`, local commit follows — **not pushed**)
- **Task:** Prompt 017 — Fix every issue discovered in real iPad A16 testing of `MetalRTX v0.5.0` (`ComplementaryReimagined` `in.texCoord`, missing bundled LUT files across all packs, `SEUS-Renewed` black screen / `SEUS-v11` white screen root causes, `DRAWBUFFERS` routing, wrapped profile buttons, `Performance` tab spacing) and update CI so `verify-studio-tests` runs fast on `ubuntu-latest` while `macos-15` `xcrun metal` is `workflow_dispatch`-only.

## Real-Device Root Causes Discovered & Fixed

1. **`ComplementaryReimagined r5.10.1` `in.texCoord` compile error (`composite6`, `composite7`, `final`):**
   - `noperspective in vec2 texCoord;` caused `spirv-cross` to emit `[[user(locn0)]]` with extra qualifiers that bypassed our old `main0_in` regex.
   - **Fix (`studio/converter/msl_compiler.py`):** Expanded `main0_in` member regex for `float[234]?`/`half[234]?` + extra `[[...]]` qualifiers AND added a catch-all rewrite replacing any leftover `in.<alias>` (not `uv`/`position`) with `in.uv`.
   - **Fix (`studio/converter/validator.py`):** Added static check rejecting any `in.<field>` inside a fragment body not declared in `struct FullscreenOut`.
2. **Missing LUT files (`luts=3(0 loaded)` / `lut_fallback`) in `.mclpack` bundles:**
   - Studio previously recorded `luts` metadata in `manifest.json` without copying `.png`/`.dat` asset bytes into the `.mclpack`.
   - **Fix (`studio/converter/preprocessor.py`, `studio/converter/pipeline.py`):** Added `extract_asset_bytes()` (zip + folder, `shaders/<path>` and root fallback, path-traversal safe) and copied real assets into `<output>.mclpack/textures/...`, updating `luts[].path` and adding `bundled: true/false` + `luts_bundled_count`.
3. **`SEUS-Renewed` black screen & `SEUS-v11` white screen — THREE compounding root causes discovered:**
   - **Cause A (`varying vec4 texcoord;` dropped to `(0, 0)`):** `glsl_patcher.py` only mapped `varying vec2 texcoord;`, so `SEUS-Renewed` and `SEUS-v11` (both `varying vec4 texcoord;`) fell back to `const vec4 texcoord = vec4(0.0, 0.0, 0.0, 1.0);` — sampling pixel `(0, 0)` for the entire screen! Fixed by mapping `varying vec4` UV names to `vec4(_mrtx_texcoord, 0.0, 1.0)` (`vec4_texcoord_remapped`). Verified `0` `.sample(..., float2(0.0))` calls left in `Complementary`, `SEUS-Renewed`, and `SEUS-v11` `final.metal`!
   - **Cause B (`DRAWBUFFERS` overwritten in `pipeline.py`):** `SEUS-Renewed` `composite` (`DRAWBUFFERS:46`), `composite2` (`26`), `composite5` (`467`), `composite6` (`67`) were overwritten to `['colortex0', 'colortex1', ...]`, corrupting `colortex0` and breaking `final`'s `colortex4_composite5` / `colortex6_composite6` inputs. Fixed by preserving `patch.output_targets` in `pipeline.py`.
   - **Cause C (Unseeded secondary `colortex` slots + `SEUS-v11` fixed `10,802x` gain):** In `MetalRTX.mm` (`v0.5.1`), added `encodeClearColorTexture()` clearing unseeded referenced `colortex3..7` slots to finite `(0, 0, 0, 1)` each frame, verified `[[buffer(1)]]` (`MRTXExtendedUniforms`) binding on every `.mclpack` pass, added `hasFinalPass` fallback (presents live `res.worldColor` via `mrtx_copy_fs` if a pack's `final` pass was skipped, preventing magenta/black screens), and logged `pack_lut_loaded id=<id> loaded=<L>/<T> fallback=<F>`. Noted that `SEUS-v11` `final.metal` multiplies by `0.617 * 350.0 * 50.0 = 10,802x` when `AVERAGE_EXPOSURE == false` because Bedrock lacks `gbuffers_*` HDR pre-scaling (test with `AVERAGE_EXPOSURE` enabled or pending Phase 3 `gbuffers_*`).
4. **UI Polish (`runtime/Sources/MetalRTX/MetalRTXMenu.h/.mm`):**
   - Bumped version literal & badge to **`"MetalRTX v0.5.1"`** / **`"v0.5.1"`**.
   - Replaced squeezed fixed-width profile row with a **horizontal `UIScrollView`** (`showsHorizontalScrollIndicator = NO`, `alwaysBounceHorizontal = YES`) containing intrinsic-width single-line pill buttons (`NSLineBreakByClipping`, horizontal hugging/compression-resistance `Required`, `titleLineBreakMode = NSLineBreakByClipping` on iOS 15+) so 5–8 profile packs never wrap into `Lo/w` or `Extrem/e`.
   - Tightened `Performance` tab (`UIStackViewDistributionFill`, `spacing = 10.0`).
5. **CI Reliability (`.github/workflows/build-runtime.yml`):**
   - Added fast `verify-studio-tests` job on **`ubuntu-latest`** (`apt` `glslang-tools spirv-tools spirv-cross`, `studio/tests`, 5-family `v0.5` + `v0.4` conversion).
   - Gated `verify-studio-metal` (`macos-15` `xcrun metal -Werror`) behind `if: github.event_name == 'workflow_dispatch'` so macOS runner outages never block `build-runtime`.

## Files Modified

- `studio/__init__.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, `studio/README_WEB.md`, `studio/Dockerfile` (bumped to `0.4.1`)
- `studio/converter/preprocessor.py` (`extract_asset_bytes`, `v0.4.1` text)
- `studio/converter/glsl_patcher.py` (`varying vec4 texcoord` → `vec4(_mrtx_texcoord, 0.0, 1.0)`, `v0.4.1`)
- `studio/converter/msl_compiler.py` (`main0_in` qualifier regex + catch-all `in.<alias>` → `in.uv`, `v0.4.1`)
- `studio/converter/validator.py` (rejects fragment `in.<field>` not in `struct FullscreenOut`)
- `studio/converter/pipeline.py` (preserves real `DRAWBUFFERS` `output_targets`, copies real LUT files into `.mclpack/textures/...`, `luts_bundled_count`, `v0.4.1`)
- `studio/tests/test_studio.py` (added `test_texcoord_rewrite_validator_vec4_and_lut_bundling`, updated version `0.4.1`)
- `runtime/Sources/MetalRTX/MRTXPackManager.h/.mm` (`hasFinalPass`, `pack_lut_loaded` summary, `v0.5.1`)
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`encodeClearColorTexture` for `colortex3..7`, `!hasFinalPass && skippedPassCount > 0` live scene fallback, `[MetalRTX v0.5.1]`)
- `runtime/Sources/MetalRTX/MetalRTXMenu.h/.mm` (horizontal scrollable profile bar, tight `Performance` tab, `"MetalRTX v0.5.1"` / `"v0.5.1"`)
- `.github/workflows/build-runtime.yml` (`verify-studio-tests` on `ubuntu-latest`, `verify-studio-metal` `workflow_dispatch`-only)
- `PROGRESS.md`, `docs/agent_logs/2026-12-23_017_fix_texcoord_luts_seus_and_ui.md` (this file)

## Verification Results

- CI YAML check (`verify-studio-tests` = `ubuntu-latest`, `verify-studio-metal` = `workflow_dispatch`): **OK**
- `python3 -m py_compile ...`: **OK**
- `python3 -m unittest discover -s studio/tests -v`: **`Ran 15 tests in 20.150s — OK`**
- Runtime `v0.5.1` static audit (`"MetalRTX v0.5.1"`, `"v0.5.1"`, `[MetalRTX v0.5.1]`, `0` banned tokens, `0` global `std::` ctors, balanced delimiters, valid embedded JSON, `clang++` `48 / 368 / 592 B`): **PASSED (0 errors)**
- Real 5-pack sweep (`/home/ocean/Downloads`, `runtime_target=v0.5`):

| Pack | Status | Converted | MRT | Skipped | Compute | `deferred_v06` | Failed | Validator | `in.texCoord` | Bundled LUTs |
|---|---|---:|---:|---:|---:|---:|---:|---|---:|---:|
| `ComplementaryReimagined_r5_10_1` | **PASSED** | `5` | `1` | `0` | `5` | `2` (`deferred1`, `composite5`) | **`0`** | `True (0e/0w)` | **`0`** | **`3/3`** |
| `SEUS-Renewed-v1_0_1` | **PASSED** | `8` | `4` | `0` | `0` | `0` | **`0`** | `True (0e/0w)` | **`0`** | **`3/3`** |
| `SEUS-v11_0` | **PASSED** | `3` | `0` | `0` | `0` | `2` (`composite`, `composite1`) | **`0`** | `True (0e/0w)` | **`0`** | `0/0` |
| `MakeUp-UltraFast-9_6` | **PASSED** | `5` | `3` | `0` | `0` | `0` | **`0`** | `True (0e/0w)` | **`0`** | **`5/5`** |
| `photon-src` | **PASSED** | `26` | `5` | `1` | `9` | `0` | **`0`** | `True (0e/0w)` | **`0`** | **`6/7`** *(7th is virtual `minecraft:textures/environment/clouds.png`)* |

- `final.metal` `.sample(..., float2(0.0))` check: `Complementary=0`, `SEUS-v11=0`, `SEUS-Renewed=0` (all using real `in.uv`).

## Blockers & Notes

- `SEUS-v11.0` `final.metal` uses a hardcoded `0.617 * 350.0 * 50.0` (`10,802x`) brightness multiplier when `AVERAGE_EXPOSURE == false`, which expects Java `gbuffers_*` HDR pre-scaling; toggling `AVERAGE_EXPOSURE` on or adding Phase 3 `gbuffers_*` addresses that exposure scale.
- Local branch `main` is ahead of `origin/main` (`002f389`); do NOT push until reviewed.

## Exact Next Step

1. Review and push `main` (`git push origin main`) to build **`MetalRTX v0.5.1`** (`build-runtime`) and run fast `verify-studio-tests` on `ubuntu-latest` (without macOS Metal gate blocking CI).
2. Re-convert `ComplementaryReimagined_r5.10.1.zip`, `SEUS-Renewed-v1.0.1.zip`, `MakeUp-UltraFast-9.6.zip`, `photon-src`, and `SEUS-v11.0.zip` with `Studio v0.4.1`, inject `build/MetalRTX-v0.5.1.ipa`, and retest on iPad A16 (`pack_lut_loaded`, horizontal profile scroll bar, tight `Performance` tab, and fixed `SEUS-Renewed` / `Complementary` rendering).
