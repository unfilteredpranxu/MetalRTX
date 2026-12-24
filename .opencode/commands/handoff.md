---
description: Write PROGRESS.md + next numbered agent log, then commit locally on the current branch (no push)
agent: build
---

# /handoff — MetalRTX Handoff + Local Commit

Perform these steps in order. Do not push.

1. **Confirm branch safety:**
   ```sh
   git branch --show-current   # must be plan-b-gbuffers
   ```
   If it is `main`, STOP. Never stage `~/re_work`, extracted materials, IPAs, `.dylib`/`.metallib`,
   `build/` outputs, or unrelated untracked files.

2. **Update `PROGRESS.md`:**
   - Set/refresh the header "Active phase" and "Last updated" lines.
   - Append a new `### Prompt NNN — <title>` section with checked/unchecked task items reflecting what
     actually happened.
   - Update `## Blockers & Notes` and `## Exact Next Step` at the bottom if the state changed.
   - Do not delete or rewrite earlier phase history.

3. **Write the next numbered log** from `docs/agent_logs/TEMPLATE.md`:
   - Next number is the highest existing `NNN` in `docs/agent_logs/` plus one; filename
     `docs/agent_logs/YYYY-MM-DD_NNN_<sanitized-model>_<task>.md` (today's date, lowercase hyphenated
     model/task). Never overwrite an existing log.
   - Include: exact model name + model ID/provider, prompt summary, files created/modified table,
     real verification command output (from `/verify`), blockers/risks, and next step.
   - Fill the Commit section once the message is known.

4. **Stage only intended files and commit locally:**
   ```sh
   git add <only the files this task changed>
   git status --short
   git commit -m "<type>(<scope>): <summary>"
   git log -1 --oneline
   ```
   Do not run `git push`. Report that the commit is local-only on `plan-b-gbuffers`.

5. **Final check:**
   ```sh
   git status --short
   git diff main -- runtime/ studio/ | wc -c
   ```
   Report the commit hash and that `main` was untouched.
