# AGENTS.md — MetalRTX Agent Rules (branch `plan-b-gbuffers`)

MetalRTX is a clean-room custom Metal render path for Minecraft: Bedrock Edition (MCPE) 26.70 on
non-jailbroken iOS/iPadOS. No Vibrant Visuals dependency, no JIT / inline code patching (ObjC method
swizzling + `fishhook` only), and local `.ipa` delivery only (`build/` → LocalSend → LiveContainer,
never USB auto-install). `CLAUDE.md` is a symlink to this file.

## 1. Branch & Repository Safety
- The active branch is `plan-b-gbuffers`. Do all work and commits ONLY on this branch.
- NEVER touch `main` (no checkout, merge, reset or commit on it) and NEVER `git push`.
- NEVER stage or commit `/home/ocean/re_work/` or any `~/re_work` content, extracted materials,
  IPAs, `.dylib`/`.metallib` or `build/` outputs. Stage only intended files; leave unrelated
  untracked files (e.g. other agents' logs) alone.
- Do not modify `runtime/` or `studio/` unless the current prompt explicitly says so.
- Before committing, run `git diff main -- runtime/ studio/`; it must be empty unless this task
  intentionally changed them.

## 2. Zero Guessing (Evidence Rule)
- Every vertex attribute slot, `[[buffer(N)]]` / `[[texture(N)]]` / `[[sampler(N)]]` binding, byte
  offset, matrix transpose / sign, coordinate handedness and flag MUST be cited from:
  1. `docs/PLAN_B_STANDARD_SPEC.md` (audited Standard material tables),
  2. `/home/ocean/re_work/Iris` source (when present — currently absent on this host), or
  3. live iPad logs/dumps (`docs/metal_frame_dump_26.70_a16.json`, `metalrtx_session_log.txt`,
     `[GEOM_RUNTIME_CHECK]` lines).
- If a fact is in none of those, write "UNVERIFIED — needs runtime capture" in the spec/log instead
  of inventing a value.
- Derive byte offsets from the emitted MSL `struct _Global` declaration order and cross-check them
  against `bgfx_shader.uniforms[].reg_index`; never hand-guess offsets or matrix signs.

## 3. Mandatory Local Gate (before EVERY `runtime/` or `studio/` commit)
1. **C++17 ABI check:** compile a tiny host TU including `runtime/Sources/MetalRTX/MetalRTXShaders.h`
   with `clang++ -std=c++17 -Wall -Wextra -Werror` (reference `metalrtx::kPostProcessMSL` so the
   unused-const-variable `-Werror` does not fire). All `static_assert`s must pass.
2. **Tests:** `python3 -m pytest studio/tests -q`; if pytest is unavailable on the host, use
   `python3 -m unittest discover -s studio/tests -v`.
3. **Offline numeric dry-run:** run the repo's numeric dry-run script (synthetic matrices/positions
   through the exact shader math with asserted numbers). If no script exists for the area you
   touched, add one in the same commit.
- Record the REAL output of all three in the agent log. Never tell the user to sideload or test a
  build that has not passed all three checks.

## 4. Two-Strike Anti-Loop Rule
- If the same bug fails twice in a row (same failing test, assert, or log value), STOP. Do not try a
  third speculative fix.
- Log the exact numbers, the failed hypothesis and the cause (or "unknown — needs capture") in
  `docs/DEAD_ENDS.md`, report to the user, and end the turn.
- Read `docs/DEAD_ENDS.md` before attempting any new render-path or shader-math approach.

## 5. Mandatory Handoff (before each local commit)
- Update `PROGRESS.md` (active phase, task checkboxes, blockers, exact next step).
- Write the next numbered log `docs/agent_logs/YYYY-MM-DD_NNN_<sanitized-model>_<task>.md` from
  `docs/agent_logs/TEMPLATE.md`: exact model name + ID, prompt, result, files changed, real
  verification output, blockers, next step. Never overwrite an earlier log.
- Commit locally on `plan-b-gbuffers` with a conventional-style message; do not push.

## 6. Context & API Hygiene
- Never dump full material JSON or frame dumps into context. Filter with short Python or `rg`
  scripts that print only the needed fields (<150 lines of output).
- Keep one-off helper scripts in `/tmp/opencode`; do not commit them.
- Keep the host light: Python stdlib only unless explicitly required; avoid heavy toolchains/daemons.
- No speculative hooks: implement only what the current prompt specifies.
