# AGENTS.md — MetalRTX Agent Rules & Conventions

MetalRTX is a clean-room, custom Metal render path for Minecraft: Bedrock Edition (MCPE) 26.70 on **non-jailbroken iOS/iPadOS**, developed natively on Pond OS (Arch-based Linux, Fish shell, Intel Core i3-2100, ~8 GB RAM, HDD) without macOS or WSL2.

All AI agents and human contributors MUST follow the rules below. Do not violate them for convenience, and do not invent speculative hooks outside the current prompt.

## Hard Architecture Rules (NEVER VIOLATE)

1. **Zero Vibrant Visuals dependency.**
   Do NOT hook, require, or rely on Bedrock's Vibrant Visuals / deferred rendering mode. MetalRTX owns its entire custom Metal frame graph: G-buffer, sun shadow pass / voxel grid, material-hash `mc_Entity` tagging, lighting, translucency, and HUD separation.

2. **Non-jailbroken iOS/iPadOS only (no JIT / no W^X violations).**
   Do NOT use Dobby, Cydia Substrate, or inline ARM64 code patching. Use ONLY Objective-C method swizzling (`method_exchangeImplementations` on `CAMetalLayer`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder`) plus `fishhook` for C symbols (e.g. `MTLCreateSystemDefaultDevice`).

3. **Native Linux builds via `xtool`.**
   Use `xtool` + a SwiftPM `dynamic` library to compile ARM64 `.dylib`s on Pond OS. NO WSL2. NO macOS required for daily development. Keep tooling lightweight for 8 GB RAM / HDD.

4. **Offline AOT Converter (`.mclpack`).**
   Pipeline: Java `.zip` → `shaders.properties` JSON UI schema → AST GLSL patcher (OptiFine/Iris rules) → `glslang` → `spirv-opt` (auto-FP16 lowering + same-pixel pass fusion) → `SPIRV-Cross` → optimized `.metal` MSL source with Metal Function Constants (`MTLFunctionConstantValues`). `.mclpack` ships optimized MSL source that compiles once on-device and caches into `MTLBinaryArchive`.

5. **Apple Silicon TBDR & MetalFX Rules.**
   - `MTLStorageModeMemoryless` ONLY for same-pass `(x, y)` tile attachments (`[[color(n)]]`).
   - `MTLStorageModePrivate` (without unneeded `ShaderWrite` or pixel-format views to preserve lossless compression) for any texture sampled by neighbor pixels, shadow maps, TAA, or MetalFX.
   - MetalFX Spatial first (`MTLFXSpatialScaler`, A13+), then Temporal (`MTLFXTemporalScaler`) with matching `isDepthReversed`, Metal NDC Y-flipped motion vectors (`+0.5*W, -0.5*H`), Halton subpixel jitter, negative mip bias (`log2(W_render / W_display)`), and strict HUD separation.
   - Scaling target: 45–60 FPS on A16 Bionic (7–8 chunks), with profiles for A13 / A14 / A15 / A17 Pro / M-series.
   - Non-HWRT ray tracing (A13–A16): half/quarter-res Metal compute voxel DDA path tracer + SVGF denoiser (optional `MTLAccelerationStructure` path for A17 Pro / M3+).

6. **Mandatory Multi-Model Logging Rule.**
   Every AI agent/model executing a prompt MUST:
   - Write a log at `docs/agent_logs/YYYY-MM-DD_NNN_<model>_<task>.md` recording the prompt, exact model name, result, files changed, verification output, blockers, and next step.
   - Update `PROGRESS.md` before finishing.

7. **Local `.ipa` Delivery Only (LocalSend → LiveContainer).**
   Do NOT auto-install builds onto an iPad/iPhone via USB (`xtool dev` / `usbmuxd`). Always output versioned `.ipa` files directly on Pond OS inside `build/` (e.g., `build/MetalRTXLogger-v0.1.ipa`) so the user can transfer them via **LocalSend** and test multiple versions side-by-side in **LiveContainer**.

## Repository Conventions

- **Never commit game assets or build artifacts.** Source IPAs, unpacked materials, `.dylib`, `.metallib`, `build/`, `.build/`, and temporary dumps stay out of git via `.gitignore` and `.antigravityignore`.
- **Keep RE assets outside the repo.** The extracted IPA/materials and unpacked output live under `~/mc_re/` (e.g. `~/mc_re/ipa/...`, `~/mc_re/unpacked/`).
- **Never inspect, copy, link, or rely on third-party injected `.dylib`s or frameworks from the user's IPA** (such as Hynis or CydiaSubstrate).
- **No speculative hooks.** Implement only what the current prompt specifies. Phase 0 is material inspection, mapping, and the 1-frame Metal logger only.
- **Verify before claiming success.** Run syntax checks and the actual command; record real output and errors in the agent log. If something fails, log the exact error instead of hiding it.
- **Keep the host light.** Scripts must use the Python standard library unless a dependency is explicitly required (e.g. `lazurite` for `.material.bin` unpacking). Avoid heavy toolchains/daemons on the 8 GB / HDD machine.
- **Phase discipline.** Current active phase and exact next step live at the top of `PROGRESS.md`; update checkboxes and blockers in the same prompt that changes status.
- **Agent log naming.** Use `YYYY-MM-DD_NNN_<sanitized-model-name>_<task>.md` (e.g. `2026-12-23_001_deepseek-v4.1-flash-free_bootstrap_and_unpack.md`), include the exact model name in the body, and never overwrite earlier logs.
- **Map updates.** Keep `docs/renderdragon_metal_map.md` factual. The auto-generated section between `<!-- BEGIN AUTOGEN:UNPACK_SUMMARY -->` and `<!-- END AUTOGEN:UNPACK_SUMMARY -->` is owned by `scripts/unpack_materials.py`; edit the surrounding template sections by hand only with observed data.
- **Lazurite invocation.** `lazurite` may be installed in `~/.local/bin` (not on default PATH). `scripts/unpack_materials.py` resolves `lazurite` from PATH, `~/.local/bin`, or `python3 -m lazurite`.
- **Git workflow.** Commit locally on `main` with descriptive conventional-style messages. Do not push unless push auth is configured and confirmed; otherwise report the exact `git push -u origin main` command.
