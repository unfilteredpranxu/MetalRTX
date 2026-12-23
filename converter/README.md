# converter/ — Offline AOT Shader Converter (`.mclpack`)

**Phase 2+ only. Not implemented yet.**

## Pipeline (fixed by `AGENTS.md`)

```text
Java .zip (resource pack)
  -> shaders.properties JSON UI schema
  -> AST GLSL patcher (OptiFine/Iris rules)
  -> glslang
  -> spirv-opt (auto-FP16 lowering + same-pixel pass fusion)
  -> SPIRV-Cross
  -> optimized .metal MSL source with Metal Function Constants (MTLFunctionConstantValues)
  -> .mclpack (ships optimized MSL; compiled once on-device, cached into MTLBinaryArchive)
```

## Scope

- Offline conversion runs on the Linux dev host; keep tools lightweight for 8 GB RAM / HDD.
- `.mclpack` must contain pre-optimized MSL and function-constant metadata so on-device work is limited to a single compile + `MTLBinaryArchive` caching.
- No Vibrant Visuals dependence and no runtime GLSL/SPIR-V compilation on-device.

## Layout (planned)

```
converter/
  ...  # schema parser, GLSL AST patcher, spirv-opt passes, SPIRV-Cross wrapper, .mclpack packer
```

Unpacked MCPE 26.70 material references live in `docs/renderdragon_metal_map.md` and locally at `~/mc_re/unpacked/`.
