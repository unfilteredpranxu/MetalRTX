# Agent Handoff Log Template

Copy this template to `docs/agent_logs/YYYY-MM-DD_NNN_<sanitized-model-name>_<task>.md` for every prompt execution. Do **not** overwrite earlier logs. Update `PROGRESS.md` in the same run.

---

# YYYY-MM-DD_NNN_<model>_<task>

## Metadata

- **Date:** YYYY-MM-DD
- **Prompt number:** NNN
- **Exact model / agent name:** `<provider/model-id — display name>` (e.g. `DeepSeek V4.1 Flash 1214 Free`, model ID `deepseek-v4.1-flash-free`, provider `opencode`)
- **Task:** short task name
- **Status:** completed / completed with errors / blocked

## Prompt Summary / Verbatim Instructions

- High-level summary:
- Verbatim key requirements (quote or preserve essential wording):
  - ...
- Out of scope / explicitly forbidden in this prompt:
  - ...

## Result

- What succeeded:
- What failed or was skipped:
- Phase / progress updated? [ ]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `...` | created / modified | ... |

## Verification (commands + real output)

```text
$ <command>
<actual output — do not fabricate>
```

### Unpack Summary (if applicable)

- Selected materials: N / total
- Unpacked OK: N
- Cached: N
- Failed: N
- Errors (exact text, one per material):
  - `<Material>`: `<error>`
- Output location: `~/mc_re/unpacked/`

## Blockers / Risks

- ...

## Next Step

- **Prompt NNN+1:** ...
- Exact command(s) if known: `...`

## Commit

- Commit message: `...`
- Push status: not pushed / pushed; exact command if not pushed: `git push -u origin main`
