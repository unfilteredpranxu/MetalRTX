# DEAD_ENDS.md — Confirmed Traps (Do Not Retry)

This file records approaches that were tried on MetalRTX and proven wrong. Check it before
proposing a render-path or shader-math change. Append new dead ends with exact numbers and
evidence (see `AGENTS.md` §4, two-strike rule).

---

## 1. Studio v0.5.3 regex GLSL → MSL translation

- **Tried:** Studio `v0.5.3` (and earlier) converted OptiFine/Iris GLSL to MSL with regex/text-based
  rewrites of GLSL source text (see Prompt 031 audit in
  `docs/agent_logs/2026-12-24_031_gemini-helium-high_studio_v060_seus_renewed.md`).
- **Why it failed:** textual rewriting has no type/AST knowledge; it cannot lower GLSL 450
  semantics (swizzles, overloads, implicit conversions, control flow, varyings, sampler types)
  reliably. Packs converted with wrong semantics silently (e.g. `SEUS-Renewed` `composite` output
  `o0:C4 = (0, 0, 0.5, 0.5)`, `composite2` `o1:C6 = 0.0112`).
- **Replacement:** real compiler pipeline `preprocess → glslangValidator -V → spirv-opt -O →
  spirv-cross --msl --msl-version 20400`, with MSL validator checks.
- **Do NOT:** reintroduce regex GLSL→MSL translation, or "patch" generated MSL by regex without
  the validator.

## 2. Inverted `sunPosition.y` (`-80.46` in the afternoon) from Bedrock's sun-to-ground shadow direction

- **Tried:** deriving solar position by treating Bedrock's lighting direction uniform
  (`LightWorldSpaceDirection`) as a sun-position vector.
- **Why it failed:** Bedrock stores the shadow/light direction as **sun → ground** (pointing from
  the light toward the scene). Negating the convention gives `sunPosition.y = -80.46` in the
  afternoon — the sun below the horizon while the scene is lit.
- **Evidence:** live A16 capture values and the `decomposeSunDir` work logged in
  `docs/agent_logs/2026-12-24_029_v080_vv_verified_gbuffer_and_matrices.md` and
  `2026-12-24_028_v074_vv_full_java_shader_parity.md`.
- **Do NOT:** use the uniform value directly as a sun position. Convert the direction with the
  verified sign and check `y > 0` at noon/afternoon on device before using it for shadows.

## 3. `projFallback = 1` (hardcoded 70° fallback) — broken depth reconstruction and radial motion blur

- **Tried:** in `v0.7.x`, when live projection capture failed, the runtime fell back to a hardcoded
  70° FOV projection (`projFallback=1`).
- **Why it failed:** the real gameplay projection is 75.0° (`u_proj[1][1] ≈ 1.3032`); a 70° fallback
  does not match the live camera, so depth linearization and motion-vector reprojection warp,
  producing broken depth reconstruction and radial motion blur.
- **Evidence:** `docs/agent_logs/2026-12-24_029_v080_vv_verified_gbuffer_and_matrices.md`
  (`75.0°` gameplay lock; runtime log must show `projFallback=0`).
- **Do NOT:** ship a silent projection fallback. Lock the live camera by validating the projection
  matrix (e.g. `proj[1][1] ∈ (1.0, 2.0)`) and fail loudly (`projFallback=1`) if capture fails.

## 4. Shipping iPad builds without an offline numeric dry-run

- **Tried:** iterating on matrix/coordinate/offset bugs by sideloading a new `.ipa` to the iPad and
  reading logs after each attempt (v0.7.x / v0.8.0 cycles).
- **Why it failed:** each device round trip is slow and hides sign/offset errors behind
  confounding visual output; several iterations were consumed discovering constants that a host
  numeric test could have asserted in milliseconds.
- **Rule:** before any `runtime/`/`studio/` commit (and before telling the user to sideload), run the
  host numeric dry-run — synthetic matrices/positions through the exact shader math with asserted
  numeric outputs — plus the ABI check and unit tests (`AGENTS.md` §3).
- **Do NOT:** ask the user to transfer a build whose shader math has not been numerically checked
  offline.

## 5. Using `SEUS Renewed` as the first bring-up pack

- **Tried:** using `SEUS-Renewed-v1.0.1` as the first pack to bring up new render Paths / hooks.
- **Why it failed:** SEUS-Renewed is the most complex pack (8 passes, `.vsh` varying lifting,
  custom shadow distortion, LUTs, 4 MRT); bring-up bugs in the render path and pack-translation
  bugs get mixed together and cannot be told apart.
- **Rule:** bring up new render-path hooks on simple packs first (`MakeUp-UltraFast`, then `BSL`);
  only validate `SEUS Renewed` after the simple packs render correctly.
- **Do NOT:** debug a new hook with SEUS-Renewed as the first/only test pack.
