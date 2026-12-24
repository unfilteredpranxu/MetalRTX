---
description: Run the MetalRTX local verification gate (branch, ABI, tests, numeric dry-run, status)
agent: build
---

# /verify — MetalRTX Local Verification Gate

Run every check below from the repository root and report the REAL output for each. Do not fix
failures silently; if a check fails, show the exact command and output, and stop.

1. **Confirm the branch** — must be `plan-b-gbuffers`:
   ```sh
   git branch --show-current
   ```
   If it is `main` or anything else, STOP and report; do not run further steps.

2. **C++17 ABI check** (`runtime/Sources/MetalRTX/MetalRTXShaders.h`):
   ```sh
   mkdir -p /tmp/opencode
   cat > /tmp/opencode/abi_check.cpp <<'CPP'
   #include <cstddef>
   #include <cstdio>
   #include "runtime/Sources/MetalRTX/MetalRTXShaders.h"
   int main() {
       (void)metalrtx::kPostProcessMSL;
       std::printf("ABI OK: PP=%zu Frame=%zu Ext=%zu Synth=%zu Shadow=%zu\n",
           sizeof(metalrtx::PostProcessUniforms), sizeof(metalrtx::MRTXFrameUniforms),
           sizeof(metalrtx::MRTXExtendedUniforms), sizeof(metalrtx::MRTXSynthGBufferUniforms),
           sizeof(metalrtx::MRTXShadowUniforms));
       return 0;
   }
   CPP
   clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode/abi_check.cpp -o /tmp/opencode/abi_check && /tmp/opencode/abi_check
   ```
   Expected output: `ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256`.

3. **Studio tests** (`studio/tests`):
   ```sh
   python3 -m pytest studio/tests -q || python3 -m unittest discover -s studio/tests -v
   ```
   Note: `pytest` is not installed on Pond OS; the unittest fallback is the current authoritative run
   (expected: `22` tests, `OK`).

4. **Offline numeric dry-run** (shader math with asserted numbers):
   ```sh
   ls scripts/*dry* scripts/*numeric* studio/tests/*dry* 2>/dev/null
   ```
   Run the matching script(s) if present. If none exists for the area you changed, say so explicitly
   in the report — per `AGENTS.md` §3 a numeric dry-run is required before any `runtime/`/`studio/`
   commit, so add one in the same commit rather than skipping the gate.

5. **Working tree status** (no accidental staging of `~/re_work`, build outputs or other agents' logs):
   ```sh
   git status --short
   git diff main -- runtime/ studio/ | head -5
   ```
   Report whether `runtime/` / `studio/` diff is empty.

## Report format

For each step print: the command, exit status, and real output. End with a summary line such as
`VERIFY: PASS` or `VERIFY: FAIL (<step>)`. Never claim a check passed without showing its output.
