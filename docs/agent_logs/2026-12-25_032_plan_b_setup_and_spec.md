# Agent Log — Prompt 032: Plan B Setup and Standard RenderChunk Spec

- **Date:** 2026-12-25
- **Model:** Gemini Helium (Low)
- **Branch:** `plan-b-gbuffers`
- **Task:** Write `docs/PLAN_B_STANDARD_SPEC.md` from `/tmp/audit_plan_b.out`, verify `.opencode/commands/verify.md` `mkdir -p /tmp/opencode` ordering, update `PROGRESS.md`, and commit the Part 1 + spec files locally.

## Result

- **Created** [`docs/PLAN_B_STANDARD_SPEC.md`](../PLAN_B_STANDARD_SPEC.md) directly from `/tmp/audit_plan_b.out` (`SANITY checked=13842 mismatches=0`), covering:
  - Standard `RenderChunk` (`Opaque`/`AlphaTest`/`Transparent`/`DepthOnly`), 4 vertex attrs + instanced `i_data1/2/3`, no vertex normals (`dfdx`/`dfdy` required), no standalone `ChunkOrigin` (baked into `u_model[0]` at V `0x140`), full V/F `_Global` byte offsets, textures `0..2`.
  - `Sky`, `SunMoon`, `Stars`, `Clouds`, `Actor`, `ActorTint`, `ItemInHandColor`, `Particle`, and `UI` tables.
  - Zero-false-positive Metal classifier (`P03`/`P04`/`P10` vs `P13` UI), Shadow Feasibility, and Phase 1 Hook Blueprint.
  - Environment notes: `/home/ocean/re_work/Iris` not cloned yet; `pytest` not installed (`unittest` used).
- **Checked** `.opencode/commands/verify.md`: `mkdir -p /tmp/opencode` is already placed before `cat > /tmp/opencode/abi_check.cpp` (no edit needed).
- **Updated** `PROGRESS.md` active phase to `Phase 1 — Plan B Standard RenderChunk Hook` and appended `Prompt 032`.

## Files Changed

- `docs/PLAN_B_STANDARD_SPEC.md` (new)
- `docs/agent_logs/2026-12-25_032_plan_b_setup_and_spec.md` (new)
- `PROGRESS.md` (modified)

## Blockers

- None. `/home/ocean/re_work/Iris` is not cloned yet; `pytest` is not installed (`python3 -m unittest` is used).

## Next Step

Begin Phase 1 Plan B standard `RenderChunk` hook implementation on `plan-b-gbuffers` following the blueprint in `docs/PLAN_B_STANDARD_SPEC.md`.
