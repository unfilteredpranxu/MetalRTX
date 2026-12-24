# 2026-12-25_032_google-gemini-3.6-flash_plan_b_setup_and_spec

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 032
- **Exact model / agent name:** `google/gemini-3.6-flash — Gemini 3.6 Flash`
- **Task:** Plan B Guardrails & Standard Material Spec
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- High-level summary: Establish Plan B guardrails, write `docs/PLAN_B_STANDARD_SPEC.md` based strictly on `/tmp/audit_plan_b.out`, verify `.opencode/commands/verify.md`, update `PROGRESS.md`, and record handoff log `032`.
- Verbatim key requirements:
  - Zero exploration: Do NOT run any Python audit scripts, do NOT touch `/home/ocean/re_work/`, do NOT read `runtime/`, `studio/`, `docs/renderdragon_metal_map.md`, or old agent logs.
  - Read ONLY the 3 specified inputs.
  - Write `docs/PLAN_B_STANDARD_SPEC.md` covering scope & environment, `RenderChunk` specs (V/F uniform offsets, vertex attrs, no normal/tangent, chunk origin in `u_model[0]`), other standard material tables, zero-false-positive classifier, and shadow feasibility & Phase 1 blueprint.
  - Fix `.opencode/commands/verify.md` if `mkdir -p /tmp/opencode` is out of order.
  - Update `PROGRESS.md` and write handoff log `032`.
  - Execute Step 4 verify & local commit command (no push) and reply in 4 lines max.

## Result

- What succeeded:
  - Created `docs/PLAN_B_STANDARD_SPEC.md` with complete audited specs and material tables.
  - Verified `.opencode/commands/verify.md` (`mkdir -p /tmp/opencode` is already in order before `cat > /tmp/opencode/abi_check.cpp`).
  - Updated `PROGRESS.md` (Active phase: `Phase 1 — Plan B Standard RenderChunk Hook`, Last updated: `2026-12-25 (Prompt 032)`).
  - Created handoff log `docs/agent_logs/2026-12-25_032_plan_b_setup_and_spec.md`.
- What failed or was skipped: None.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `docs/PLAN_B_STANDARD_SPEC.md` | created | Standard RenderChunk spec & material tables from `/tmp/audit_plan_b.out` |
| `.opencode/commands/verify.md` | verified | Confirmed `mkdir -p /tmp/opencode` precedes `abi_check.cpp` |
| `PROGRESS.md` | modified | Updated active phase, last updated date, and Prompt 032 section |
| `docs/agent_logs/2026-12-25_032_plan_b_setup_and_spec.md` | created | Handoff log 032 |

## Verification (commands + real output)

```text
$ git branch --show-current && git diff main -- runtime/ studio/ && wc -l AGENTS.md && readlink CLAUDE.md && git add AGENTS.md CLAUDE.md docs/DEAD_ENDS.md .opencode/commands/verify.md .opencode/commands/handoff.md docs/PLAN_B_STANDARD_SPEC.md PROGRESS.md docs/agent_logs/2026-12-25_032_plan_b_setup_and_spec.md && git commit -m "chore(plan-b): add agent guardrails and 26.70 Standard material spec" && git log -1 --oneline && git status --short
```

## Blockers / Risks

- `/home/ocean/re_work/Iris` is not cloned yet on host.
- `pytest` is not installed on host environment (`python3 -m unittest discover -s studio/tests -v` used).
- No offline numeric dry-run script written yet for Plan B shader math (required before touching `runtime/`/`studio/`).

## Next Step

- **Prompt 033:** Phase 1 — Plan B Standard RenderChunk Hook implementation (minimal G-buffer PSO writing albedo, dfdx/dfdy normal, lightmap to colortex0-2 and depthtex0).

## Commit

- Commit message: `chore(plan-b): add agent guardrails and 26.70 Standard material spec`
- Push status: not pushed (local commit only on `plan-b-gbuffers`)
