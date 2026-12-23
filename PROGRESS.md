# PROGRESS.md — MetalRTX Live Tracker

- **Active phase:** Phase 0 — RE & Mapping
- **Last updated:** 2026-12-23 (Prompt 001 — Full Automated Bootstrap + Phase 0 Material Inspection)
- **Target game build:** MCPE 26.70 (`material.json` version 26, format iteration 2)
- **Target devices:** non-jailbroken iOS/iPadOS (A13–A17 Pro / M-series); 45–60 FPS on A16 Bionic at 7–8 chunks
- **Hard rules:** see [`AGENTS.md`](AGENTS.md) — never violate the 6 architecture rules.

## Phase 0 — RE & Mapping (ACTIVE)

### Prompt 001 — Bootstrap + material inspection

- [x] Create repo structure (`AGENTS.md`, `PROGRESS.md`, `README.md`, `.gitignore`, `.antigravityignore`, docs templates, runtime/converter scopes)
- [x] Install/verify `lazurite` (0.13.0; system `pip` was absent and PEP 668 blocked `ensurepip`, so pip was bootstrapped in a temporary venv and `lazurite` installed with `--user --break-system-packages`)
- [x] Inspect MCPE 26.70 material set (`158` `.material.bin` + `materials.index.json`)
- [x] Implement `scripts/unpack_materials.py` (core selection: `RenderChunk*`, `Sky*`, `Clouds*`, `Actor*`, `UI*`, `Terrain*`, `Water*`; error-tolerant per-material unpack + map summary generation)
- [x] Syntax-check and run `scripts/unpack_materials.py` against real MCPE 26.70 materials into `~/mc_re/unpacked/` — result: **40/40 selected materials unpacked, 0 failed** (`286 MB`, `13,038` files)
- [x] Populate `docs/renderdragon_metal_map.md` auto-generated summary (material names, pass names, shader flags, uniform buffers, vertex inputs) — 40 materials, 5,515 variants, format version `26` / iteration `2`
- [x] Write handoff log `docs/agent_logs/2026-12-23_001_deepseek-v4.1-flash-free_bootstrap_and_unpack.md`
- [ ] Complete manual Phase 0 mapping notes in `docs/renderdragon_metal_map.md` (pass ordering, uniform buffer layout/bindings, vertex format details, world-vs-HUD draw-call boundaries)
- [ ] Prompt 002: set up `xtool` on Pond OS + build Phase 0 1-frame Metal logger `.dylib` (swizzle `CAMetalLayer` / `MTLCommandQueue` / `MTLCommandBuffer` / `MTLRenderCommandEncoder` + `fishhook` `MTLCreateSystemDefaultDevice`; log draw calls/render passes; no RenderDragon hooks yet)
- [ ] Use captured draw-call boundaries to finalize world-vs-HUD separation plan and `mc_Entity` material-hash tagging plan

## Phase 1 — Runtime Containment & Instrumentation (PLANNED)

- [ ] Install `xtool` toolchain on Pond OS (lightweight; verify 8 GB RAM/HDD footprint)
- [ ] SwiftPM `dynamic` library skeleton for ARM64 `.dylib`
- [ ] Objective-C method swizzles for `CAMetalLayer`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder`
- [ ] `fishhook` for C symbols (`MTLCreateSystemDefaultDevice`)
- [ ] Verify no JIT / no W^X / no Dobby / no Cydia Substrate / no inline ARM64 patching
- [ ] On-device validation of 1-frame logger output and HUD vs world boundary capture

## Phase 2 — Offline AOT Shader Converter (`.mclpack`) (PLANNED)

- [ ] Java `.zip` resource-pack ingestion + `shaders.properties` JSON UI schema
- [ ] AST GLSL patcher implementing OptiFine/Iris rules
- [ ] `glslang` → `spirv-opt` (auto-FP16 lowering + same-pixel pass fusion) → `SPIRV-Cross`
- [ ] Optimized `.metal` MSL emission with Metal Function Constants (`MTLFunctionConstantValues`)
- [ ] `.mclpack` container format + single on-device compile + `MTLBinaryArchive` cache

## Phase 3 — Custom Metal Frame Graph (Vibrant Visuals-free) (PLANNED)

- [ ] Frame graph core with strict memoryless (`MTLStorageModeMemoryless`) vs private (`MTLStorageModePrivate`) texture policy
- [ ] G-buffer pass
- [ ] Sun shadow pass / voxel grid
- [ ] Material-hash `mc_Entity` tagging + lighting
- [ ] Translucency pass
- [ ] Strict HUD separation

## Phase 4 — Scaling & MetalFX (PLANNED)

- [ ] `MTLFXSpatialScaler` (A13+) first
- [ ] `MTLFXTemporalScaler` with matching `isDepthReversed`, Metal NDC Y-flipped motion vectors (`+0.5*W, -0.5*H`), Halton subpixel jitter, negative mip bias (`log2(W_render / W_display)`)
- [ ] Device profiles: A13 / A14 / A15 / A16 / A17 Pro / M-series
- [ ] Hit 45–60 FPS on A16 Bionic (7–8 chunks)

## Phase 5 — Ray Tracing & Hardening (PLANNED)

- [ ] Non-HWRT voxel DDA path tracer (half/quarter-res Metal compute) + SVGF denoiser for A13–A16
- [ ] Optional `MTLAccelerationStructure` path for A17 Pro / M3+
- [ ] Memory/thermal/build-footprint tuning for 8 GB RAM + HDD host
- [ ] Release hardening, documentation, and regression checks

## Blockers & Notes

- **No blocking issues found in Prompt 001.**
- `Terrain*` pattern matches **0** materials in MCPE 26.70 — terrain chunk materials are named `RenderChunk*` (selected). `UI*`: 6, `Water*`: 3, `Sky*`: 2, `Clouds*`: 2, `Actor*`: 22, `RenderChunk*`: 5; 40 selected of 158 total `.material.bin` files.
- `pip` is not installed on Pond OS Python 3.14 and `ensurepip` is blocked by PEP 668; `lazurite` was installed into `~/.local` via a temporary venv pip. `~/.local/bin` is not on default PATH; the script resolves `lazurite` automatically.
- Unpack details, errors (if any), and command outputs are recorded in `docs/agent_logs/2026-12-23_001_deepseek-v4.1-flash-free_bootstrap_and_unpack.md`.
- Device-side validation (Phase 1) requires access to the target iOS/iPadOS hardware; just noting it as a practical constraint.

## Exact Next Step

**Prompt 002 — Set up `xtool` + build the Phase 0 1-frame Metal Logger `.dylib`**: install/configure `xtool` + SwiftPM dynamic library on Pond OS, swizzle `CAMetalLayer` / `MTLCommandQueue` / `MTLCommandBuffer` / `MTLRenderCommandEncoder` and `fishhook` `MTLCreateSystemDefaultDevice` to record one frame's render passes, draw calls, textures, and world-vs-HUD boundary. Do **not** add speculative RenderDragon/Vibrant Visuals hooks.
