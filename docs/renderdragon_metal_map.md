# RenderDragon → Metal Map (MCPE 26.70)

This document maps the MCPE 26.70 RenderDragon material format and render passes to the custom MetalRTX Metal frame graph. It is the Phase 0 working document.

- **Source material set:** `~/mc_re/ipa/Payload/minecraftpe.app/data/renderer/materials` (local, not committed)
- **Unpacked output:** `~/mc_re/unpacked/` (local, not committed)
- **Unpacker:** `scripts/unpack_materials.py` (wraps `lazurite`)
- **Observed format:** `material.json` `version: 26`, `format_version_iteration: 2`
- **Status:** Auto-generated summary is populated; remaining template sections are to be completed from the unpacked data in later Phase 0 prompts. No speculative RenderDragon hooks belong here.

> Hard constraints reminder: MetalRTX has **zero Vibrant Visuals dependency**, runs on **non-jailbroken iOS/iPadOS** (method swizzling + `fishhook` only), and builds natively on Linux with `xtool`. See [`../AGENTS.md`](../AGENTS.md).

---

## 1. `.material.bin` Container Layout (observed)

`lazurite unpack <Material>.material.bin -o <out_dir>` produces:

```text
<out_dir>/<Material>/
  material.json                    # material metadata + lists of buffers/uniforms/passes
  passes/
    <PassName>.json                # pass metadata, variants, flags, shader bindings
    <PassName>/
      0.Metal.Vertex.metal         # restored MSL-like source per variant/stage
      0.Metal.Fragment.metal
      ...
  uniforms/
    <UniformName>.json             # uniform type/count/default
  buffers/
    <BufferName>.json              # texture/buffer binding + sampler metadata
```

### 1.1 `material.json` fields

| Field | Observed value / meaning |
| --- | --- |
| `version` | `26` (MCPE 26.70 material format) |
| `format_version_iteration` | `2` |
| `name` | Material name (e.g. `RenderChunk`, `Sky`, `Actor`, `UIBase`) |
| `parent` | Parent material name or empty string (e.g. `Actor` → `ActorBase`) |
| `buffers` | List of texture/buffer names in `buffers/*.json` |
| `uniforms` | List of material uniform names in `uniforms/*.json` |
| `uniform_overrides` | Per-material uniform override map (empty in sampled materials) |
| `passes` | List of pass names in `passes/*.json` |

### 1.2 `passes/<PassName>.json` fields

| Field | Observed value / meaning |
| --- | --- |
| `name` | Pass name (e.g. `Opaque`, `AlphaTest`, `Transparent`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`) |
| `supported_platforms` | Flags for `Direct3D_SM40/50/60/65`, `Direct3D_XB1/XBX`, `GLSL_120/430`, `ESSL_310/320`, `Metal`, `Vulkan`, `PSSL`, `Unknown` |
| `fallback_pass` | Fallback pass name, or `""` |
| `default_blend_mode` | Default blend mode string, or `""` |
| `flag_domain` | Map of shader flag name → allowed values (e.g. `{"Dithering": ["Off", "On"], "Instancing": ["Off", "On"], "Seasons": ["Off", "On"]}`) |
| `output_binding_signature` | Output/binding signature hash |
| `variants[]` | One entry per flag combination: `is_supported`, `flags` map, `shaders[]` |

### 1.3 Shader entry fields (`variants[].shaders[]`)

| Field | Meaning |
| --- | --- |
| `file_name` | e.g. `0.Metal.Fragment.metal` |
| `stage` | `Vertex` or `Fragment` |
| `platform` | `Metal` |
| `inputs[]` | `{name, type, semantic, per_instance, precision, interpolation}` |
| `hash` | Shader hash |
| `bgfx_shader` | `{hash, uniforms[], group_size, attributes, size}` |

`bgfx_shader.uniforms[]` entries are `{name, type_bits, count, reg_index, reg_count}`. Names include engine/global uniforms (`u_view`, `u_viewProj`, `u_prevViewProj`, `u_invProj`, `u_proj`, `u_invViewProj`, `u_invView`, `u_viewTexel`, `u_modelViewProj`, `u_modelView`, `u_model[4]`, `u_viewRect`, `u_alphaRef4`, `u_prevWorldPosOffset`), material uniforms, and samplers (`s_<BufferName>`).

### 1.4 `uniforms/<UniformName>.json`

Observed keys: `name`, `type` (e.g. `vec4`), `count`, `default[]`.

### 1.5 `buffers/<BufferName>.json`

Observed keys: `name`, `register_slot`, `binding_slot`, `type` (e.g. `texture2D`), `precision`, `access`, `texture_format`, `default_texture`, `unordered_access`, `slot_count`, `texture_path`, `unknown`, `sampler_state`, `custom_type_info`.

---

## 2. Pass Names & Pipeline Roles (to complete from unpacked data)

> Fill from the auto-generated table below and the unpacked pass JSON. Do not guess: record only observed pass names and their stages/flags.

| Material group | Observed passes | World / HUD / Post | MetalRTX custom frame-graph owner |
| --- | --- | --- | --- |
| `RenderChunk*` (terrain) | TODO | World (opaque/alpha-test/transparent/depth-only) | Custom terrain G-buffer + shadow/voxel grid |
| `Actor*` | TODO | World (opaque/alpha-test/transparent/depth-only) | Custom G-buffer / forward+ pass |
| `Sky*` | TODO | World (sky) | Custom sky pass |
| `Clouds*` | TODO | World (clouds) | Custom cloud pass |
| `Water*` | TODO | World (water) | Custom translucency/water pass |
| `Terrain*` | None found in 26.70 set | — | Terrain uses `RenderChunk*` |
| `UI*` | TODO | HUD | Separate HUD pass (strict separation, no MetalFX) |

### Pass ordering / dependencies (verified live on Apple A16, MCPE 26.70, 2360×1640)

Source capture: [`docs/metal_frame_dump_26.70_a16.json`](metal_frame_dump_26.70_a16.json) (`deviceName: "Apple A16 GPU"`, `Apple7=true`, `Apple8=true`, `Apple9=false`, `Common3=true`, `metalFXSpatial=true`, `metalFXTemporal=true`, `totalRenderPasses: 14`, `totalDrawCalls: 586`, `frameCaptureComplete: true`).

| Pass | Draws | Color (`BGRA8Unorm`, `Shared`, `RenderTarget` only) | Depth / Stencil (`Depth32Float_Stencil8`, `Private`, `RenderTarget` only) | Observed textures (`fragmentTextures`) | Role |
| --- | --- | --- | --- | --- | --- |
| 0 | 0 | `Load` / `Store` | `Load` / `Store` | — | Pre-frame setup / tail |
| 1 | 0 | **`Clear` / `Store`** | **`Clear` / `Store`** | — | **World-Start boundary** |
| 2 | 1 | `Load` / `Store` | `Load` / `Store` | — | Sky dome |
| 3 | 313 (250 rec) | `Load` / `Store` | `Load` / `Store` | `(0) 16×16`, `(1) 1024×512` | Opaque terrain (`RenderChunk/Opaque`) |
| 4 | 139 | `Load` / `Store` | `Load` / `Store` | `(0) 16×16 / 28×21`, `(1) 1024×512` | AlphaTest foliage (`RenderChunk/AlphaTest`) |
| 5 | 6 | `Load` / `Store` | `Load` / `Store` | `(0) 64×64 / 128×64` | Actors / entities |
| 6 | 8 | `Load` / `Store` | `Load` / `Store` | `(0) 32×32`, `(1) 32×32` | Particles |
| 7 | 2 | `Load` / `Store` | `Load` / `Store` | — | Clouds |
| 8 | 1 | `Load` / `Store` | `Load` / `Store` | — | Celestial / sky layer |
| 9 | 1 | `Load` / `Store` | `Load` / `Store` | `(0) 32×32` | Sun / Moon |
| 10 | 88 | `Load` / `Store` | `Load` / `Store` | `(0) 16×16`, `(1) 1024×512` | Water / Transparent (`RenderChunk/Transparent`) |
| 11 | 0 | **`Load` / `Store`** | **`Clear` / `Store`** | — | **Exact World-End / HUD-Start boundary** |
| 12 | 1 | `Load` / `Store` | `Load` / `Store` | `(0) 256×256` | First-person hand / held item |
| 13 | 26 | `Load` / `Store` | `Load` / `Store` | `(0) 1×22 / 4×4 / 14×4 / 16×16` | HUD / UI |

Key hardware constraints discovered in the live dump:
- All 14 passes render to the drawable color texture (`BGRA8Unorm`, `Shared`, `RenderTarget` only — **no `ShaderRead`**) and depth texture (`Depth32Float_Stencil8`, `Private`, `RenderTarget` only — **no `ShaderRead`**).
- Therefore MetalRTX redirects Passes 1..10 to its own `Private` offscreen targets with `RenderTarget | ShaderRead` (NO `ShaderWrite`, NO pixel format views to preserve Apple Silicon lossless compression).
- Because MCPE's existing `MTLRenderPipelineState`s are compiled for `BGRA8Unorm` color + `Depth32Float_Stencil8` depth/stencil, `v0.3` matches `worldColor` to the drawable's `pixelFormat` (`BGRA8Unorm`) to avoid pipeline-format validation crashes, and runs Bloom/Fog/ACES/Vibrance working buffers in `RGBA16Float`. (True HDR `RGBA16Float` `worldColor` requires `newRenderPipelineStateWithDescriptor:` cloning in Phase 3.)
- Notice `vb0=[(4194304, False)]`: BGFX uses a 4 MiB transient dynamic vertex buffer ring on slot 0.

---

## 3. Uniform Buffers & Engine Globals (to complete)

### 3.1 Engine/global Metal buffer layout

- Verified live on A16 (`842c5fc6.json`, Pass 3 `RenderChunk`, `stage: "vertex"`, `index: 0`, `storageMode: Shared`):
  - `[0..15]` (`float4x4`): projection / view-proj matrix block
  - `[20..31]` (`3×float4`): orthonormal camera rotation matrix rows (`vec4` aligned)
  - `[36..39]` (`float4`): `(invWidth, invHeight, width, height)` (e.g. `0.0004237, 0.0006098, 2360, 1640`)
  - `[43]` (`float`): `frameTimeCounter` (e.g. `301.60`)
  - `[52..63]` (`3×float4`): transpose / inverse camera rotation rows
- Observed global field names in `RenderChunk` shaders include: `u_view`, `u_viewProj`, `u_prevViewProj`, `u_invProj`, `u_proj`, `u_invViewProj`, `u_invView`, `u_viewTexel`, `u_modelViewProj`, `u_modelView`, `u_model[4]`, `u_viewRect`, `u_alphaRef4`, `u_prevWorldPosOffset`, plus material globals such as `FogColor`, `FogAndDistanceControl`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `GlobalRoughness`, `SubPixelOffset`, `ViewPositionAndTime`.

### 3.2 Per-material uniform lists

See the auto-generated **Material detail** table below. Full defaults and types live in `~/mc_re/unpacked/<Material>/uniforms/*.json`.

### 3.3 Uniform buffer binding decisions

- Observed restored MSL signatures (MCPE 26.70 `0.Metal.*.metal`):
  - `RenderChunk/Opaque` Vertex: `constant _Global& _mtl_u [[buffer(0)]]` (`~992 B`, 20 fields); attributes `a_color0 [[attribute(0)]]`, `a_position [[attribute(1)]]`, `a_texcoord0 [[attribute(2)]]`, `a_texcoord1 [[attribute(3)]]`.
  - `RenderChunk/Opaque` Fragment: `constant _Global& _mtl_u [[buffer(0)]]` (`~960 B`, 18 fields); `s_LightMapTexture [[texture(0)]]`, `s_MatTexture [[texture(1)]]`, `sampler(0)`, `sampler(1)`.
  - `UISprite/Transparent` Vertex: `constant _Global& _mtl_u [[buffer(0)]]` (`~896 B`, 14 fields); `a_color0 [[attribute(0)]]`, `a_position [[attribute(1)]]`, `a_texcoord0 [[attribute(2)]]`.
  - `UISprite/Transparent` Fragment: `constant _Global& _mtl_u [[buffer(0)]]` (`~928 B`, 16 fields); `s_MatTexture [[texture(0)]]`, `sampler(0)`.
  - `UIText/Transparent` Fragment: `constant _Global& _mtl_u [[buffer(0)]]` (`~928 B`, 16 fields); `s_GlyphTexture [[texture(0)]]`, `sampler(0)`.
  - `Sky/Opaque` Vertex: `constant _Global& _mtl_u [[buffer(0)]]` (`~928 B`, 16 fields); `a_color0 [[attribute(0)]]`, `a_position [[attribute(1)]]`, `a_texcoord0 [[attribute(2)]]`.
- Runtime verification target (Prompt 002 `MetalRTXLogger`): confirm live `vertexBuffers[0]` / `fragmentBuffers[0]` byte lengths (~896–992 B) and `fragmentTextures[0..1]` bindings on iPad.
- TODO: decide MetalRTX binding indices (argument buffer vs explicit slots) and document here.
- TODO: note overlap between RenderDragon material uniforms and custom frame-graph parameters (which are preserved, which are replaced).

---

## 4. Vertex Formats & Attributes (to complete)

Observed shader `inputs[]` carry `name`, `type`, `semantic`, `per_instance`, `precision`, `interpolation`. Semantics observed in sampled materials include `POSITION`, `NORMAL`, `TANGENT`, `BLENDINDICES`, `COLOR0–COLOR3`, `TEXCOORD0–TEXCOORD7` (with `TEXCOORD5/6/7` sometimes `per_instance: true` for instancing data).

- TODO: table of vertex formats per material/pass: semantic → MSL type → `MTLVertexFormat` → buffer index/stride.
- TODO: confirm per-instance step function (`MTLVertexStepFunctionPerInstance`) and `instanceData0/1/2` mapping.
- TODO: compare restored `xlatMtlMain` outputs/varyings with fragment inputs to finalize `MTLRenderPipelineDescriptor` vertex descriptors.

---

## 5. World vs HUD Draw-Call Boundaries (verified from A16 live capture)

- **World-Start signal (Pass 1):** Drawable color `loadAction == Clear` AND depth `loadAction == Clear` (0 draws).
- **World Passes (Passes 2..10):** 559 total draws (`Sky`, `Opaque Terrain`, `AlphaTest`, `Actors`, `Particles`, `Clouds`, `Sun/Moon`, `Water/Transparent`).
- **Exact World-End / HUD-Start signal (Pass 11):** Drawable color `loadAction == Load` AND depth `loadAction == Clear` (0 draws).
- **HUD Passes (Passes 12..13):** First-person hand (1 draw) + HUD/UI (26 draws) rendered natively at full `2360×1640` on top of the post-processed (and optionally MetalFX-upscaled) world output.
- Strict MetalFX separation is therefore exact at Pass 11 — no HUD/UI elements are touched by Fog, Bloom, Tonemapping, or MetalFX Spatial upscaling.

---

## 6. Material-Hash `mc_Entity` Tagging (to complete)

- TODO: identify which world materials need per-draw/per-vertex material-hash tagging (`mc_Entity`) and how RenderDragon currently passes material data (uniforms/buffers/vertex attributes).
- TODO: document the MetalRTX encoding for `mc_Entity` and where it is injected without using Vibrant Visuals.

---

## 7. Open Questions / Blockers

- No `Terrain*` materials exist in the MCPE 26.70 material set; terrain is covered by `RenderChunk*`.
- Device-side draw-call ordering and HUD boundary require the Phase 0 Metal logger (Prompt 002).
- TODO: note any material that fails to unpack or uses unsupported features.

---

## 8. Auto-Generated Unpack Summary

The section below is generated by `scripts/unpack_materials.py`. Do not hand-edit between the markers; re-run the script instead.

<!-- BEGIN AUTOGEN:UNPACK_SUMMARY -->
_Generated: 2026-12-23 07:45 UTC_

- **Source:** `/home/ocean/mc_re/ipa/Payload/minecraftpe.app/data/renderer/materials`
- **Output:** `/home/ocean/mc_re/unpacked`
- **lazurite:** `/home/ocean/.local/bin/lazurite` (version `0.13.0`)
- **Selected:** 40 of 158 `.material.bin` files
- **Selection counts:** `RenderChunk`=5, `Sky`=2, `Clouds`=2, `Actor`=22, `UI*`=6, `Terrain*`=0, `Water*`=3
- **Result:** 40 available (0 cached from prior run), 0 failed
- **Observed material format:** version `26`, iteration `2`
- **Shaders unpacked:** yes (restored .metal MSL source)

### Material Summary

| Material | Group | Passes | Variants (supported/total) | Shader flags | Status |
| --- | --- | --- | --- | --- | --- |
| `Actor` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 360/360 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorBanner` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 160/160 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `Tinting`[Disabled/Enabled] | ok |
| `ActorBannerForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 160/160 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `PointLightShading`, `Tinting`[Disabled/Enabled] | ok |
| `ActorBannerPrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 64/64 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `Tinting`[Disabled/Enabled] | ok |
| `ActorBase` | Actor | `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 144/144 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 360/360 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `PointLightShading` | ok |
| `ActorGlint` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 120/120 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorGlintForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 120/120 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `PointLightShading` | ok |
| `ActorGlintPrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 48/48 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorMultiTexture` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 240/240 | `Change_Color`[Multi/Off/On], `ColorSecondTexture`, `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorMultiTextureForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 240/240 | `Change_Color`[Multi/Off/On], `ColorSecondTexture`, `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `PointLightShading` | ok |
| `ActorMultiTexturePrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 96/96 | `Change_Color`[Multi/Off/On], `ColorSecondTexture`, `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorPattern` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 320/320 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `Tinting`[Disabled/Enabled], `UIEntity`[Disabled/Enabled] | ok |
| `ActorPatternForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 1152/1152 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `MultiColorTint`, `PointLightShading`, `Tinting`[Disabled/Enabled] | ok |
| `ActorPatternGlint` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 320/320 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `Tinting`[Disabled/Enabled], `UIEntity`[Disabled/Enabled] | ok |
| `ActorPatternGlintForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 384/384 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `MultiColorTint`, `PointLightShading`, `Tinting`[Disabled/Enabled] | ok |
| `ActorPatternGlintPrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 144/144 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `MultiColorTint`, `Tinting`[Disabled/Enabled] | ok |
| `ActorPatternPrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 432/432 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `MultiColorTint`, `Tinting`[Disabled/Enabled] | ok |
| `ActorPrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 144/144 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorTint` | Actor | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 120/120 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `ActorTintForwardPBR` | Actor | `ForwardPBROpaque`, `ForwardPBRAlphaTest`, `DepthOnlyOpaque`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 120/120 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture`, `PointLightShading` | ok |
| `ActorTintPrepass` | Actor | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 48/48 | `Change_Color`[Multi/Off/On], `Emissive`[Emissive/EmissiveOnly/Off], `Fancy`, `Instancing`, `MaskedMultitexture` | ok |
| `Clouds` | Clouds | `Transparent` | 2/2 | `Instancing` | ok |
| `CloudsForwardPBR` | Clouds | `MotionOnly`, `ForwardPBRTransparentSkyProbe`, `ForwardPBRTransparent`, `DepthOnlyAlphaTest` | 8/8 | `Instancing` | ok |
| `RenderChunk` | RenderChunk | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 40/40 | `Dithering`, `Instancing`, `Seasons` | ok |
| `RenderChunkBillboard` | RenderChunk | `Transparent`, `Opaque`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`, `AlphaTest` | 40/40 | `Dithering`, `Instancing`, `Seasons` | ok |
| `RenderChunkForwardPBR` | RenderChunk | `ForwardPBRTransparent`, `ForwardPBROpaque`, `ForwardPBRAlphaTest` | 48/48 | `Dithering`, `Instancing`, `PointLightShading`, `Seasons` | ok |
| `RenderChunkPrepass` | RenderChunk | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 24/24 | `Dithering`, `Instancing`, `Seasons` | ok |
| `RenderChunkPrepassBillboard` | RenderChunk | `GeometryPrepass`, `GeometryPrepassAlphaTest`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest` | 20/20 | `Dithering`, `Instancing`, `Seasons` | ok |
| `Sky` | Sky | `Opaque` | 2/2 | `Instancing` | ok |
| `SkyProbeDeferredShading` | Sky | `Fallback`, `DoDeferredShading` | 2/2 | — | ok |
| `UIBase` | UI* | `Transparent` | 2/2 | `Grayscale` | ok |
| `UIBlit` | UI* | `Transparent` | 2/2 | `Grayscale` | ok |
| `UIFill` | UI* | `Transparent` | 1/1 | `Grayscale` | ok |
| `UIGlint` | UI* | `Transparent` | 1/1 | — | ok |
| `UISprite` | UI* | `Transparent`, `Blend`, `AlphaTest` | 6/6 | `Grayscale`, `MultiColorTint` | ok |
| `UIText` | UI* | `Transparent` | 8/8 | `ALPHA_TEST`, `FONT_TYPE`[Bitmap/BitmapSmooth/MSDF/TrueType], `Grayscale` | ok |
| `WaterExtinction` | Water* | `WaterExtinction` | 1/1 | — | ok |
| `WaterPrepass` | Water* | `DoWaterSurfaceBuffer`, `DepthOnlyAlphaTest`, `DepthAndNormal` | 8/8 | `Instancing`, `Seasons` | ok |
| `WaterSimulation` | Water* | `VerticalFFT`, `UpdateSpectrum`, `InitSpectrum`, `HorizontalFFT` | 4/4 | — | ok |

### Material Detail (uniforms, buffers, vertex inputs)

| Material | Uniform buffers (`uniforms[]`) | Texture/buffer bindings (`buffers[]`) | Vertex input semantics |
| --- | --- | --- | --- |
| `Actor` | `UVAnimation`, `TintedAlphaTestEnabled`, `TileLightIntensity`, `OverlayColor`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `FogControl`, `FogColor`, `HudOpacity`, `MultiplicativeTintColor`, `DitheringEnabledToggle`, `TileLightColor`, `DitherParams2`, `UseAlphaRewrite`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset`, `ActorFPEpsilon`, `DitherParams`, `MatColor`, `BlockLightColor` | `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorBanner` | `UseAlphaRewrite`, `BannerUVOffsetsAndScales`, `LightDiffuseColorAndIlluminance`, `UVAnimation`, `TintedAlphaTestEnabled`, `DitheringEnabledToggle`, `TileLightIntensity`, `OverlayColor`, `LightWorldSpaceDirection`, `HudOpacity`, `FogControl`, `FogColor`, `TileLightColor`, `DitherParams2`, `ColorBased`, `ChangeColor`, `SubPixelOffset`, `DitherParams`, `ActorFPEpsilon`, `MatColor`, `BannerColors`, `BlockLightColor`, `Bones`, `MultiplicativeTintColor` | `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorBannerForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `WaterExtinctionCoefficients`, `WaterAlbedoExtinction`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor`, `QuantizationParameters`, `TileLightColor`, `PointLightNdLFloor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength` … (+81 more; see `ActorBannerForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorBannerPrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TintedAlphaTestEnabled`, `TileLightColor`, `SubsurfaceUniform`, `SubPixelOffset`, `RoughnessUniform`, `PrevWorld`, `OverlayColor`, `LightWorldSpaceDirection`, `HudOpacity`, `FogControl`, `FogColor`, `EmissiveUniform`, `PBRTextureFlags`, `PrevBones`, `DitherParams2`, `BannerBasePBRTextureData`, `ColorBased`, `ChangeColor`, `Bones`, `MetalnessUniform`, `DitherParams`, `ActorFPEpsilon` … (+9 more; see `ActorBannerPrepass/material.json`) | `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorBase` | `UVAnimation`, `TintedAlphaTestEnabled`, `TileLightIntensity`, `TileLightColor`, `OverlayColor`, `MultiplicativeTintColor`, `BlockLightColor`, `MatColor`, `LightDiffuseColorAndIlluminance`, `HudOpacity`, `FogControl`, `FogColor`, `LightWorldSpaceDirection`, `UseAlphaRewrite`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset`, `ActorFPEpsilon` | `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor`, `QuantizationParameters`, `TileLightColor`, `PointLightNdLFloor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `WaterSurfaceWaveParameters` … (+78 more; see `ActorForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorGlint` | `UseAlphaRewrite`, `ActorFPEpsilon`, `UVScale`, `LightDiffuseColorAndIlluminance`, `UVAnimation`, `GlintColor`, `TintedAlphaTestEnabled`, `DitheringEnabledToggle`, `TileLightIntensity`, `OverlayColor`, `LightWorldSpaceDirection`, `HudOpacity`, `MatColor`, `BlockLightColor`, `FogControl`, `FogColor`, `MultiplicativeTintColor`, `TileLightColor`, `DitherParams2`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset`, `DitherParams` | `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorGlintForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `WaterExtinctionCoefficients`, `WaterAlbedoExtinction`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `PreExposureEnabled`, `UVScale`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor`, `QuantizationParameters`, `TileLightColor` … (+80 more; see `ActorGlintForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorGlintPrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TileLightColor`, `SubsurfaceUniform`, `SubPixelOffset`, `RoughnessUniform`, `PrevWorld`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `HudOpacity`, `FogControl`, `FogColor`, `MatColor`, `TintedAlphaTestEnabled`, `GlintColor`, `BlockLightColor`, `PBRTextureFlags`, `EmissiveUniform`, `MultiplicativeTintColor`, `TileLightIntensity`, `DitheringEnabledToggle`, `PrevBones` … (+8 more; see `ActorGlintPrepass/material.json`) | `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorMultiTexture` | `UVAnimation`, `TintedAlphaTestEnabled`, `TileLightIntensity`, `OverlayColor`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `FogControl`, `FogColor`, `HudOpacity`, `MultiplicativeTintColor`, `DitheringEnabledToggle`, `TileLightColor`, `DitherParams2`, `UseAlphaRewrite`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset`, `ActorFPEpsilon`, `DitherParams`, `MatColor`, `BlockLightColor` | `MatTexture2`, `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorMultiTextureForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor`, `QuantizationParameters`, `TileLightColor`, `PointLightNdLFloor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `WaterSurfaceWaveParameters` … (+78 more; see `ActorMultiTextureForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `ShadowCascades`, `MatTexture2`, `PreviousFrameAverageLuminance`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorMultiTexturePrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TintedAlphaTestEnabled`, `TileLightColor`, `SubsurfaceUniform`, `RoughnessUniform`, `PrevWorld`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `HudOpacity`, `FogControl`, `FogColor`, `MatColor`, `BlockLightColor`, `PBRTextureFlags`, `EmissiveUniform`, `MultiplicativeTintColor`, `TileLightIntensity`, `DitheringEnabledToggle`, `PrevBones`, `DitherParams2`, `Bones` … (+6 more; see `ActorMultiTexturePrepass/material.json`) | `MatTexture2`, `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPattern` | `UseAlphaRewrite`, `TintedAlphaTestEnabled`, `DitheringEnabledToggle`, `TileLightIntensity`, `HudOpacity`, `PatternUVOffsetsAndScales`, `PatternCount`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `PatternColors`, `FogControl`, `FogColor`, `MultiplicativeTintColor`, `TileLightColor`, `DitherParams2`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset`, `ActorFPEpsilon`, `DitherParams`, `MatColor` … (+1 more; see `ActorPattern/material.json`) | `MatTexture2`, `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPatternForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `WaterExtinctionCoefficients`, `WaterAlbedoExtinction`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor`, `QuantizationParameters`, `TileLightColor`, `PointLightNdLFloor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength` … (+81 more; see `ActorPatternForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `ShadowCascades`, `MatTexture2`, `PreviousFrameAverageLuminance`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPatternGlint` | `UseAlphaRewrite`, `DitheringEnabledToggle`, `TileLightIntensity`, `HudOpacity`, `PatternUVOffsetsAndScales`, `PatternCount`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `MatColor`, `BlockLightColor`, `TintedAlphaTestEnabled`, `GlintColor`, `PatternColors`, `FogControl`, `FogColor`, `MultiplicativeTintColor`, `TileLightColor`, `DitherParams2`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset` … (+3 more; see `ActorPatternGlint/material.json`) | `MatTexture2`, `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPatternGlintForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `WaterExtinctionCoefficients`, `WaterAlbedoExtinction`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `VolumeNearFar`, `VolumeDimensions`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `PreExposureEnabled`, `UVScale`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor` … (+83 more; see `ActorPatternGlintForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `ShadowCascades`, `MatTexture2`, `PreviousFrameAverageLuminance`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPatternGlintPrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TileLightColor`, `SubsurfaceUniform`, `SubPixelOffset`, `RoughnessUniform`, `PrevWorld`, `HudOpacity`, `PatternUVOffsetsAndScales`, `PatternCount`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `PatternColors`, `FogControl`, `FogColor`, `MatColor`, `TintedAlphaTestEnabled`, `GlintColor`, `BlockLightColor`, `PBRTextureFlags`, `EmissiveUniform`, `MultiplicativeTintColor` … (+11 more; see `ActorPatternGlintPrepass/material.json`) | `MatTexture2`, `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPatternPrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TintedAlphaTestEnabled`, `TileLightColor`, `SubsurfaceUniform`, `SubPixelOffset`, `RoughnessUniform`, `PrevWorld`, `HudOpacity`, `PatternUVOffsetsAndScales`, `PatternCount`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `PatternColors`, `FogControl`, `FogColor`, `MatColor`, `BlockLightColor`, `PBRTextureFlags`, `EmissiveUniform`, `MultiplicativeTintColor`, `TileLightIntensity` … (+9 more; see `ActorPatternPrepass/material.json`) | `MatTexture2`, `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorPrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TintedAlphaTestEnabled`, `TileLightColor`, `SubsurfaceUniform`, `RoughnessUniform`, `PrevWorld`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `HudOpacity`, `FogControl`, `FogColor`, `MatColor`, `BlockLightColor`, `PBRTextureFlags`, `EmissiveUniform`, `MultiplicativeTintColor`, `TileLightIntensity`, `DitheringEnabledToggle`, `PrevBones`, `DitherParams2`, `Bones` … (+6 more; see `ActorPrepass/material.json`) | `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorTint` | `UVAnimation`, `TintedAlphaTestEnabled`, `TileLightIntensity`, `OverlayColor`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `FogControl`, `FogColor`, `HudOpacity`, `MultiplicativeTintColor`, `DitheringEnabledToggle`, `TileLightColor`, `DitherParams2`, `UseAlphaRewrite`, `Bones`, `ChangeColor`, `ColorBased`, `SubPixelOffset`, `ActorFPEpsilon`, `DitherParams`, `MatColor`, `BlockLightColor` | `MatTexture1`, `MatTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorTintForwardPBR` | `WorldOrigin`, `WaterSurfaceParameters`, `WaterSurfaceOctaveParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UseAlphaRewrite`, `CascadesShadowProj`, `IBLSkyFadeParameters`, `LightWorldSpaceDirection`, `UndergroundFogColor`, `SkyAmbientLightColorIntensity`, `FogColor`, `UVAnimation`, `TintedAlphaTestEnabled`, `Time`, `DitheringEnabledToggle`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SubPixelOffset`, `SkyHorizonColor`, `QuantizationParameters`, `TileLightColor`, `PointLightNdLFloor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `WaterSurfaceWaveParameters` … (+78 more; see `ActorTintForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `NormalTexture`, `BrdfLUT`, `MatTexture1`, `CausticsTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `ActorTintPrepass` | `ViewPositionAndTime`, `UseAlphaRewrite`, `TintedAlphaTestEnabled`, `TileLightColor`, `SubsurfaceUniform`, `RoughnessUniform`, `PrevWorld`, `OverlayColor`, `LightWorldSpaceDirection`, `UVAnimation`, `LightDiffuseColorAndIlluminance`, `HudOpacity`, `FogControl`, `FogColor`, `MatColor`, `BlockLightColor`, `PBRTextureFlags`, `EmissiveUniform`, `MultiplicativeTintColor`, `TileLightIntensity`, `DitheringEnabledToggle`, `PrevBones`, `DitherParams2`, `Bones` … (+6 more; see `ActorTintPrepass/material.json`) | `MatTexture1`, `NormalTexture`, `MatTexture`, `MERSTexture` | `BLENDINDICES`(int), `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `Clouds` | `SubPixelOffset`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `DistanceControl`, `CloudColor` | — | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `CloudsForwardPBR` | `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `UndergroundFogColor`, `Time`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `WorldOrigin`, `SubPixelOffset`, `SkySamplesConfig`, `SkyProbeUVFadeParameters`, `SkyHorizonColor`, `ViewportScale`, `SkyAmbientLightColorIntensity`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `SunDir`, `QuantizationParameters`, `PointLightNdLFloor`, `NdLFloor`, `MoonDir`, `LightWorldSpaceDirection`, `CloudColor`, `LastSpecularIBLIdx`, `MoonColor`, `IBLParameters`, `PlayerShadowProj` … (+45 more; see `CloudsForwardPBR/material.json`) | `VoxelBuffer`, `ShadowCascades`, `ScatteringBuffer`, `PreviousFrameAverageLuminance`, `SpecularIBLRecords`, `GpuEntryBuffer`, `CausticsTexture`, `SkyAmbientSamples`, `BrdfLUT` | `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD4`(int), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `RenderChunk` | `RenderChunkFogAlpha`, `SubPixelOffset`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `ViewPositionAndTime`, `MeshContext`, `GlobalRoughness`, `FogColor`, `FogAndDistanceControl`, `DitherParams2`, `DitherParams` | `SeasonsTexture`, `MatTexture`, `LightMapTexture` | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD1`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `RenderChunkBillboard` | `RenderChunkFogAlpha`, `SubPixelOffset`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `ViewPositionAndTime`, `MeshContext`, `GlobalRoughness`, `FogColor`, `FogAndDistanceControl`, `DitherParams2`, `DitherParams` | `SeasonsTexture`, `MatTexture`, `LightMapTexture` | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD1`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `RenderChunkForwardPBR` | `WaterSurfaceParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `WaterSurfaceEnabledAndExtinctionDistShift`, `UndergroundFogColor`, `Time`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `WorldOrigin`, `SubPixelOffset`, `SkyHorizonColor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `SunDir`, `QuantizationParameters`, `PreExposureEnabled`, `PointLightShadowAtlasResolution`, `PointLightNdLFloor`, `PointLightInvProj`, `PointLightAttenuationWindow`, `ManhattanDistAttenuationEnabled`, `CascadesShadowProj`, `CloudShadowProj`, `LightDiffuseColorAndIlluminance`, `GlobalRoughness`, `LastSpecularIBLIdx` … (+57 more; see `RenderChunkForwardPBR/material.json`) | `zLights`, `VoxelBuffer`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `CausticsTexture`, `SeasonsTexture`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `LightMapTexture`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `MatTexture`, `PBRData`, `BrdfLUT` | `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD1`(vec2), `TEXCOORD4`(int), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `RenderChunkPrepass` | `ViewPositionAndTime`, `GlobalRoughness`, `SubPixelOffset`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `DitherParams2`, `DitherParams` | `SeasonsTexture`, `PBRData`, `MatTexture`, `LightMapTexture` | `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD1`(vec2), `TEXCOORD4`(int), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `RenderChunkPrepassBillboard` | `ViewPositionAndTime`, `GlobalRoughness`, `SubPixelOffset`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `DitherParams2`, `DitherParams` | `SeasonsTexture`, `PBRData`, `MatTexture`, `LightMapTexture` | `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD1`(vec2), `TEXCOORD4`(int), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `Sky` | `SkyColor`, `LightWorldSpaceDirection`, `LightDiffuseColorAndIlluminance`, `FogColor` | — | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `SkyProbeDeferredShading` | `WaterSurfaceParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `WaterSurfaceEnabledAndExtinctionDistShift`, `UndergroundFogColor`, `Time`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `WorldOrigin`, `SubPixelOffset`, `SkySamplesConfig`, `SkyProbeUVFadeParameters`, `SkyHorizonColor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `SunDir`, `QuantizationParameters`, `PreExposureEnabled`, `PointLightShadowAtlasResolution`, `PointLightNdLFloor`, `ManhattanDistAttenuationEnabled`, `LastSpecularIBLIdx`, `MoonColor`, `IBLParameters`, `PointLightAttenuationWindow`, `PlayerShadowProj` … (+55 more; see `SkyProbeDeferredShading/material.json`) | `zLights`, `VoxelBuffer`, `SkyAmbientSamples`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `ScatteringBuffer`, `PointLightShadowTextureAtlas`, `ColorMetalnessSubsurface`, `EmissiveAmbientLinearRoughness`, `Normal`, `SceneDepth`, `zLightLookupArray`, `SpecularIBLRecords`, `GpuEntryBuffer`, `CausticsTexture`, `BrdfLUT` | `POSITION`(vec3), `TEXCOORD0`(vec2) |
| `UIBase` | `TintColor`, `HudOpacity` | — | `POSITION`(vec3) |
| `UIBlit` | `TintColor`, `HudOpacity` | `MatTexture` | `POSITION`(vec3), `TEXCOORD0`(vec2) |
| `UIFill` | `TintColor`, `HudOpacity` | — | `COLOR0`(vec4), `POSITION`(vec3) |
| `UIGlint` | `UVScale`, `TintColor`, `UVRotation`, `GlintColor`, `UVOffset`, `HudOpacity` | `MatTexture`, `GlintTexture` | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2) |
| `UISprite` | `TintColor`, `HudOpacity`, `ChangeColor` | `MatTexture` | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2) |
| `UIText` | `ShadowColor`, `TintColor`, `OutlineCutoff`, `OutlineColor`, `HudOpacity`, `ShadowSmoothRadius`, `GlyphCutoff`, `HalfTexelOffset`, `GlyphSmoothRadius`, `ShadowOffset`, `GlyphHeight` | `GlyphTexture` | `COLOR0`(vec4), `POSITION`(vec3), `TEXCOORD0`(vec2) |
| `WaterExtinction` | `WorldOrigin`, `WaterSurfaceParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `WaterSurfaceEnabledAndExtinctionDistShift`, `UndergroundFogColor`, `Time`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `SkyHorizonColor`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `SunDir`, `QuantizationParameters`, `PointLightNdLFloor`, `NdLFloor`, `ViewportScale`, `SkyAmbientLightColorIntensity`, `MoonDir`, `AmbientLightParams`, `QuantizationPrecisionRoundingParameters`, `LastSpecularIBLIdx`, `MoonColor`, `IBLParameters`, `PlayerShadowProj`, `FogSkyBlend` … (+41 more; see `WaterExtinction/material.json`) | `zBiomeInfoBuffer`, `WaterDepth`, `VoxelBuffer`, `PreviousFrameAverageLuminance`, `ShadowCascades`, `BiomeBlendingMap`, `ScatteringBuffer`, `GpuEntryBuffer`, `SpecularIBLRecords`, `SceneDepth`, `CausticsTexture`, `BrdfLUT` | `POSITION`(vec3), `TEXCOORD0`(vec2) |
| `WaterPrepass` | `WaterSurfaceParameters`, `VolumeScatteringEnabledAndPointLightVolumetricsEnabled`, `WaterSurfaceEnabledAndExtinctionDistShift`, `UndergroundFogColor`, `Time`, `SubsurfaceScatteringContributionAndDiffuseWrapValueAndFalloffScale`, `WorldOrigin`, `SubPixelOffset`, `SkyHorizonColor`, `ViewportScale`, `SkyAmbientLightColorIntensity`, `ShadowFilterOffsetAndRangeFarAndMapSizeAndNormalOffsetStrength`, `RenderChunkFogAlpha`, `SunDir`, `QuantizationParameters`, `PointLightNdLFloor`, `NdLFloor`, `MoonDir`, `LightWorldSpaceDirection`, `CascadesShadowProj`, `CloudShadowProj`, `LightDiffuseColorAndIlluminance`, `AmbientLightParams`, `QuantizationPrecisionRoundingParameters` … (+45 more; see `WaterPrepass/material.json`) | `zBiomeInfoBuffer`, `VoxelBuffer`, `CausticsTexture`, `SeasonsTexture`, `BiomeBlendingMap`, `ScatteringBuffer`, `ShadowCascades`, `PreviousFrameAverageLuminance`, `SceneDepth`, `LightMapTexture`, `SpecularIBLRecords`, `GpuEntryBuffer`, `MatTexture`, `PBRData`, `BrdfLUT` | `COLOR0`(vec4), `NORMAL`(vec4), `POSITION`(vec3), `TANGENT`(vec4), `TEXCOORD0`(vec2), `TEXCOORD1`(vec2), `TEXCOORD4`(int), `TEXCOORD5*`(vec4), `TEXCOORD6*`(vec4), `TEXCOORD7*`(vec4) |
| `WaterSimulation` | `WaterWaveDampening`, `WaterResolution`, `WaterSimTime`, `StockhamFftSubTransformSize`, `WaterWindAlignment`, `WaterPatchSize`, `WaterWindVelocity`, `G` | `SimTexture` | `POSITION`(vec3), `TEXCOORD0`(vec2) |

`*` = `per_instance: true` in the vertex shader input. Parent materials: `Actor`→`ActorBase`, `ActorBanner`→`Actor`, `ActorBannerForwardPBR`→`ActorForwardPBR`, `ActorBannerPrepass`→`ActorPrepass`, `ActorForwardPBR`→`ActorBase`, `ActorGlint`→`Actor`, `ActorGlintForwardPBR`→`ActorForwardPBR`, `ActorGlintPrepass`→`ActorPrepass`, `ActorMultiTexture`→`Actor`, `ActorMultiTextureForwardPBR`→`ActorForwardPBR`, `ActorMultiTexturePrepass`→`ActorPrepass`, `ActorPattern`→`Actor`, `ActorPatternForwardPBR`→`ActorForwardPBR`, `ActorPatternGlint`→`ActorPattern`, `ActorPatternGlintForwardPBR`→`ActorPatternForwardPBR`, `ActorPatternGlintPrepass`→`ActorPatternPrepass`, `ActorPatternPrepass`→`ActorPrepass`, `ActorPrepass`→`ActorBase`, `ActorTint`→`Actor`, `ActorTintForwardPBR`→`ActorForwardPBR`, `ActorTintPrepass`→`ActorPrepass`, `SkyProbeDeferredShading`→`DeferredShadingBase`, `UIBlit`→`UI/Base`, `UIFill`→`UI/Base`, `UISprite`→`UI/Fill`, `UIText`→`UI/Fill`.

### Unpack Errors

- None — all selected materials unpacked successfully.

### Notes

- No materials matched: `Terrain*`.
- Full per-pass details (variants, shader bindings, inputs) are in `~/mc_re/unpacked/<Material>/passes/*.json`.

<!-- END AUTOGEN:UNPACK_SUMMARY -->
