# MetalRTX — Universal iOS Metal Shader Loader & Future Built-In LOD Engine

## 1. Product Vision (Why This Exists)
- **MetalRTX** is a native iOS/iPadOS `arm64` **Universal Java Shader Loader** (`.dylib`, zero JIT) for Minecraft Bedrock `26.70` on Apple Silicon Metal.
- **Core Goal**: Run **every Java OptiFine/Iris shader pack universally** (BSL, SEUS, Complementary, Solas, etc.) through a clean universal G-buffer + clean-room shader compiler pipeline—never hardcoded to a single pack.
- **Long-Term Roadmap**: Built-in **native Metal LOD system** (Distant Horizons-style extended view distance integrated directly with the universal shader pipeline) after Gate 2 & Gate 3 shader parity are rock-solid.

## 2. Hard Boundaries (NON-NEGOTIABLE)
- **Branch**: `universal-gbuffers` ONLY (NEVER touch `main`).
- **Target**: **Plan B on Standard Bedrock 26.70 ONLY** — NEVER touch, hook, or route through Vibrant Visuals / VV Bridge.
- **Hardware & Delivery**: iPad A16 (`iPad15,7`, iOS `27.4.0`, `2360x1640`), built on GitHub Actions macOS (`build-runtime.yml`, manual `workflow_dispatch` on `universal-gbuffers`), tested via LocalSend -> LiveContainer Tweaks (never rebuild `.ipa` for dev tests).
- **Golden Test Pack (Gate 2)**: `BSL_v10.1.10_universal` / `High` (`fmtV=2`, `univ=1`, `compileMs=92.1`). Fixes must be **universal** (spec-accurate OptiFine/Iris conventions), NOT BSL-only hacks.
- **Locked Uniform ABI Struct Sizes** (NEVER change without updating BOTH runtime AND pack bindings in lockstep):
  `PP=48`, `Frame=368`, `Ext=592`, `Synth=64`, `Shadow=256`, `PlanB=64`, `PlanBGBufferUniforms=32`.
- **ARC-Clean ObjC++ (`-fobjc-arc`)**: Explicit `__strong` on any `id<MTLTexture> *` pointer param.
- **Forward Declarations**: Forward-declare any function called in `[SNAPSHOT]` or earlier in `MetalRTX.mm`.
- **Clean-Room Rule**: Original MetalRTX code only.

## 3. Strict Execution & Anti-Loop Rules (REAL PROGRESS ONLY)
- **NO testing/checking loops**: Do NOT burn turns re-reading the same files, running repetitive shell/grep/check loops, or doing speculative refactors.
- **One-pass surgical workflow**:
  1. Locate exact symbols with ripgrep/search and read ONLY 60-120 line slices (NEVER read or dump full `MetalRTX.mm` or raw JSON).
  2. Confirm root cause from actual code + live `07c11cf` telemetry below.
  3. Implement the real, universal fix cleanly—no cosmetic edits, no dead code, no fake workarounds.
  4. Run **ONE** final verification pass (`git diff --check`, brace/paren/bracket balance, ABI size check, ARC check).
  5. Log the change in `docs/agent_logs/` and update `PROGRESS.md`.
  6. **STOP and report immediately.** Do NOT `git push`.
- **No guessing loops**: If any single sub-issue genuinely cannot be proven statically from the codebase, add the minimal diagnostic probe needed (if appropriate), note it in 1 sentence, and move on—never spin.

## 4. Verified Project History (DO NOT REGRESS)
- **Gate 1 & Gate 1B (`07c11cf`) — COMPLETE & LIVE-VERIFIED on iPad A16**:
  - `kPostProcessMSL`: `OK`
  - `BSL_v10.1.10_universal/High`: `compileMs=92.1`
  - `12/12` Geo/Shadow PSOs `OK` (`gbuffers_terrain mrt=1`, `gbuffers_water mrt=2`, `gbuffers_clouds mrt=0`)
  - `11/11` Post Passes `OK`
  - `LUTs (2/2)`: `noise (512x512)`, `colortex7 (853x480)`
  - `univReplay=1`, `terrain=242(cutout=60)`, `water=52`, `depthSync=1`

## 5. Active Task — Gate 2 (Verified Live iPad Telemetry from `07c11cf`)
**Captured frame**: `metalrtx_full_report.txt` (`frame=3950`, `worldTime=8560`)
- **Uniforms & Matrices**:
  - `sunPos=(-19.22, 76.08, 61.99)`, `upPos=(0.00, 100.00, -0.97)`, `sunAngle=0.3567`, `eyeB=(190, 240)`, `camPos=(0.0, 64.0, 0.0)`
  - `projDiag=(0.393, 0.566, -1.000, -0.050)`, `projSrc=planB@0xb0`, `mvDet=1.000`, `P[3][2]=-0.025000248` (`near=0.025`)
- **Render Pass Color Probes**:
  - `PASS 0 worldColor`: sky `(0.537, 0.706, 0.978)`, terr `(0.309, 0.380, 0.223)`
  - `PASS 1 univ_gbuffer`: sky `(0.003, 0.002, 0.001)`, terr `(0.099, 0.092, 0.034)`
  - `PASS 3 deferred1`: sky `(0.284, 0.190, 0.110)` (at `worldTime=6000`: `(0.154, 0.102, 0.058)`)
  - `PASS 18 final`: sky `(0.472, 0.341, 0.210)`, terr `(0.196, 0.191, 0.115)`

### Exact 6 Gate 2 Bugs to Fix Universally
1. **Orange noon sky**: `PASS 3 deferred1` sky is `(0.284, 0.190, 0.110)` at `worldTime=8560` (`(0.154, 0.102, 0.058)` at `worldTime=6000`) instead of blue noon sky.
2. **Pitch-black volumetric clouds**: Clouds render pitch-black (`gbuffers_clouds mrt=0` / deferred cloud lighting & sky/sun vector convention).
3. **Dark yellow-olive opaque terrain in `gbuffers_terrain` `C0`**: `PASS 0 worldColor` terr `(0.309, 0.380, 0.223)` drops to `(0.099, 0.092, 0.034)` in `PASS 1 univ_gbuffer`.
4. **`depthtex0` <-> `gbufferProjectionInverse` Z-convention mismatch**: Align Metal `[0,1]` / reversed-Z depth with OpenGL `[-1,1]` clip-space expected by universal Java shader packs (`projDiag=(0.393,0.566,-1.000,-0.050)`, `P[3][2]=-0.025000248`).
5. **`Linear Depth` debug view contrast**: Fix depth linearization/scaling so `Linear Depth` debug view shows clear near-to-far contrast.
6. **`metalFXScaler=NIL`**: Fix MetalFX scaler initialization on iPad A16 (`2360x1640`, iOS 16+ arm64) or log the exact reason if hardware/format constraints reject it.

## 6. Future Gates (Reference Only — Do NOT Implement Yet)
- **Gate 3**: Universal multi-pack visual parity (water, shadows, lighting, bloom), A16 performance, and clean-room `glslang` + `SPIRV-Cross` compiler pipeline so any Java shader pack works out of the box.
- **Gate 4+**: Built-in native Metal LOD engine integrated with the universal G-buffer & shader pipeline.
