# MetalRTX

A clean-room, custom Metal rendering path for **Minecraft: Bedrock Edition (MCPE) 26.70** on **non-jailbroken iOS/iPadOS** — built natively on Linux.

> **Status: Phase 0 — RE & Mapping (early, not playable).**
> The repository is bootstrapped and MCPE 26.70 `.material.bin` inspection is underway. There is **no runtime renderer, no on-device injection yet, and nothing here is production-ready.** No speculative RenderDragon hooks are included.

## What MetalRTX is

MetalRTX replaces Bedrock's rendering path with its own Metal frame graph rather than relying on Vibrant Visuals or deferred rendering. It targets non-jailbroken devices with no JIT and no W^X violations.

### Architecture (target state)

- **Zero Vibrant Visuals dependency.** MetalRTX owns the frame graph: G-buffer, sun shadow pass / voxel grid, material-hash `mc_Entity` tagging, lighting, translucency, and HUD separation.
- **Non-jailbroken runtime containment.** Objective-C method swizzling (`method_exchangeImplementations` on `CAMetalLayer`, `MTLCommandQueue`, `MTLCommandBuffer`, `MTLRenderCommandEncoder`) plus `fishhook` for C symbols such as `MTLCreateSystemDefaultDevice`. No Dobby, no Cydia Substrate, no inline ARM64 patching.
- **Native Linux builds via `xtool`.** ARM64 `.dylib`s are built on Pond OS (Arch-based Linux) with `xtool` + a SwiftPM `dynamic` library. No WSL2 or macOS required for daily development.
- **Offline AOT shader converter (`.mclpack`).** Java `.zip` → `shaders.properties` JSON UI schema → AST GLSL patcher (OptiFine/Iris rules) → `glslang` → `spirv-opt` (auto-FP16 lowering + same-pixel pass fusion) → `SPIRV-Cross` → optimized `.metal` MSL with Metal Function Constants (`MTLFunctionConstantValues`). `.mclpack` ships pre-optimized MSL that compiles once on-device and caches into `MTLBinaryArchive`.
- **Apple Silicon TBDR & MetalFX.**
  - `MTLStorageModeMemoryless` only for same-pass `(x, y)` tile attachments (`[[color(n)]]`).
  - `MTLStorageModePrivate` (no unneeded `ShaderWrite` or pixel-format views) for textures sampled by neighbor pixels, shadow maps, TAA, and MetalFX.
  - MetalFX Spatial first (`MTLFXSpatialScaler`, A13+), then Temporal (`MTLFXTemporalScaler`) with matching `isDepthReversed`, Metal NDC Y-flipped motion vectors (`+0.5*W, -0.5*H`), Halton subpixel jitter, negative mip bias (`log2(W_render / W_display)`), and strict HUD separation.
  - Scaling target: **45–60 FPS on A16 Bionic (7–8 chunks)**, with profiles for A13 / A14 / A15 / A17 Pro / M-series.
- **Ray tracing without hardware RT (A13–A16).** Half/quarter-resolution Metal compute voxel DDA path tracer + SVGF denoiser, with an optional `MTLAccelerationStructure` path for A17 Pro / M3+.

### Current phase (Phase 0 — RE & Mapping)

- [x] Repository bootstrap: rules, progress tracking, ignores, README, log template, map template.
- [x] `lazurite` installed and verified; MCPE 26.70 material set inspected.
- [x] Core materials unpacked to `~/mc_re/unpacked/` (local, ignored) with a generated summary in [`docs/renderdragon_metal_map.md`](docs/renderdragon_metal_map.md).
- [ ] Complete pass/uniform/vertex-format notes and world-vs-HUD boundary model in the mapping doc.
- [ ] Prompt 002: `xtool` setup + Phase 0 1-frame Metal logger `.dylib` (no RenderDragon hooks yet).

## Roadmap

| Phase | Scope | Status |
| --- | --- | --- |
| 0 | RE & Mapping: material unpack, RenderDragon→Metal map, 1-frame Metal logger | Active |
| 1 | Runtime containment: `xtool` dynamic library, swizzles + fishhook, draw-call tracing | Planned |
| 2 | Offline AOT converter: `.mclpack`, GLSL AST patcher, SPIR-V optimization, MSL + function constants | Planned |
| 3 | Custom Metal frame graph: G-buffer, shadows/voxel grid, material tagging, lighting, translucency, HUD separation | Planned |
| 4 | Scaling & MetalFX: Spatial → Temporal, jitter/mip bias, per-device profiles, 45–60 FPS target | Planned |
| 5 | Non-HWRT voxel DDA path tracer + SVGF; optional HW RT path; hardening | Planned |

Detailed live status, blockers, and the next exact step are tracked in [`PROGRESS.md`](PROGRESS.md).

## Repository layout

```
AGENTS.md                     Hard architecture rules and agent conventions (read first)
PROGRESS.md                   Live phase checklist, blockers, exact next step
README.md                     This file
docs/
  renderdragon_metal_map.md   MCPE 26.70 RenderDragon → Metal mapping + auto-generated unpack summary
  agent_logs/                 Per-prompt multi-model handoff logs + TEMPLATE.md
scripts/
  unpack_materials.py         lazurite wrapper: unpack core .material.bin files + update the map summary
runtime/                      Runtime dylib (Phase 1+; scope only for now)
converter/                    Offline AOT .mclpack converter (Phase 2+; scope only for now)
```

## Development environment

- Host: Pond OS (Arch-based Linux), Fish shell, Intel Core i3-2100, ~8 GB RAM, HDD.
- Python 3.10+ for scripts; `lazurite` for `.material.bin` unpacking.
- Extracted IPA assets are expected at `~/mc_re/ipa/Payload/minecraftpe.app/data/renderer/materials` (not part of this repo).
- Example:

  ```python
  python3 scripts/unpack_materials.py ~/mc_re/ipa/Payload/minecraftpe.app/data/renderer/materials
  ```

  This unpacks selected core materials into `~/mc_re/unpacked/` and refreshes the generated table in `docs/renderdragon_metal_map.md`.

## Legal / scope

- Not affiliated with, endorsed by, or associated with Mojang Studios or Microsoft.
- No game assets, IPAs, or proprietary binaries are redistributed in this repository.
- Only use with an IPA and material dump you legally own; you are responsible for complying with the Minecraft EULA and local law.
- No third-party injected `.dylib`s or frameworks (for example Hynis or CydiaSubstrate) are used or supported.
