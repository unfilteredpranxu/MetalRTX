# Plan B Standard RenderChunk Specification (MCPE 26.70)

All values in this document are verified directly from `/tmp/audit_plan_b.out` (`SANITY checked=13842 mismatches=0`).

> **Environment Notes:**
> - `/home/ocean/re_work/Iris` is not cloned yet.
> - `pytest` is not installed on Pond OS (`python3 -m unittest` is used for `studio/tests`).

---

## 1. Standard `RenderChunk` (Opaque / AlphaTest / Transparent / DepthOnly)

- **Uniform Buffers / Texture Slots:** `SeasonsTexture` (2), `MatTexture` (1), `LightMapTexture` (0)
- **Vertex Shader `_Global` Size:** `992 B`
- **Fragment Shader `_Global` Size:** `960 B` (`Opaque`/`AlphaTest`/`Transparent`), `896 B` (`DepthOnlyOpaque`/`DepthOnlyAlphaTest`)
- **Vertex Normals:** **NONE** — vertex data contains no `a_normal` or `a_tangent`. Screen-space derivatives (`dfdx`/`dfdy`) are required to reconstruct surface normals.
- **Chunk Origin:** **NONE** — there is no standalone `ChunkOrigin` uniform. Chunk translation is baked into `u_model[0]` at Vertex `_Global` offset `0x140` (and `i_data1/2/3` when instanced, `u_model_used=['4']`).

### Vertex Attributes

| Pass | Vsize | Fsize | Vertex Attributes | Fragment Textures |
| :--- | :---: | :---: | :--- | :--- |
| `Opaque` | `992` | `960` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)`, `(3, float2, a_texcoord1)` | `(0, s_LightMapTexture)`, `(1, s_MatTexture)` |
| `AlphaTest` | `992` | `960` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)`, `(3, float2, a_texcoord1)` | `(0, s_LightMapTexture)`, `(1, s_MatTexture)` |
| `Transparent` | `992` | `960` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)`, `(3, float2, a_texcoord1)` | `(0, s_LightMapTexture)`, `(1, s_MatTexture)` |
| `DepthOnlyOpaque` | `992` | `896` | `(1, float3, a_position)` | *(none)* |
| `DepthOnlyAlphaTest` | `992` | `896` | `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `(1, s_MatTexture)` |

- **Instanced `RenderChunk`:** adds `(4, float4, i_data1)`, `(5, float4, i_data2)`, `(6, float4, i_data3)` (`u_model_used=['4']`).
- **Seasons ON (`seasonsOn`):** adds `(2, s_SeasonsTexture)` and `(2, s_SeasonsTextureSampler)`.
- **Fragment Samplers (`Opaque`):** `(0, s_LightMapTextureSampler)`, `(1, s_MatTextureSampler)`.

### `RenderChunk` `_Global` Byte Offsets

#### Vertex `_Global` (`V_LAYOUT`, 992 B)
| Offset | Field | Size |
| :--- | :--- | :---: |
| `0x000` | `ViewPositionAndTime` | 16 B |
| `0x010` | `RenderChunkFogAlpha` | 16 B |
| `0x020` | `MeshContext` | 16 B |
| `0x030` | `u_view` | 64 B |
| `0x070` | `SubPixelOffset` | 16 B |
| `0x080` | `FogColor` | 16 B |
| `0x090` | `FogAndDistanceControl` | 16 B |
| `0x0a0` | `u_prevWorldPosOffset` | 16 B |
| `0x0b0` | `u_modelViewProj` | 64 B |
| `0x0f0` | `u_modelView` | 64 B |
| `0x130` | `u_viewRect` | 16 B |
| `0x140` | `u_model` | 256 B |
| `0x240` | `u_alphaRef4` | 16 B |
| `0x250` | `u_viewProj` | 64 B |
| `0x290` | `u_prevViewProj` | 64 B |
| `0x2d0` | `u_invProj` | 64 B |
| `0x310` | `u_proj` | 64 B |
| `0x350` | `u_invViewProj` | 64 B |
| `0x390` | `u_invView` | 64 B |
| `0x3d0` | `u_viewTexel` | 16 B |

#### Fragment `_Global` (`F_LAYOUT`, 960 B)
| Offset | Field | Size |
| :--- | :--- | :---: |
| `0x000` | `u_view` | 64 B |
| `0x040` | `LightDiffuseColorAndIlluminance` | 16 B |
| `0x050` | `LightWorldSpaceDirection` | 16 B |
| `0x060` | `GlobalRoughness` | 16 B |
| `0x070` | `FogColor` | 16 B |
| `0x080` | `u_prevWorldPosOffset` | 16 B |
| `0x090` | `u_modelViewProj` | 64 B |
| `0x0d0` | `u_modelView` | 64 B |
| `0x110` | `u_viewRect` | 16 B |
| `0x120` | `u_model` | 256 B |
| `0x220` | `u_alphaRef4` | 16 B |
| `0x230` | `u_viewProj` | 64 B |
| `0x270` | `u_prevViewProj` | 64 B |
| `0x2b0` | `u_invProj` | 64 B |
| `0x2f0` | `u_proj` | 64 B |
| `0x330` | `u_invViewProj` | 64 B |
| `0x370` | `u_invView` | 64 B |
| `0x3b0` | `u_viewTexel` | 16 B |

### `RenderChunk` Variants (Reference)
- **`RenderChunkBillboard`:** `Vsize=976`, `Fsize=960` (`DepthOnly*` `Fsize=896`). Drops `SubPixelOffset` from `V_LAYOUT` (`u_modelViewProj` at `0x0a0`, `u_model` at `0x130`, `u_viewProj` at `0x240`, `u_proj` at `0x300`). `DepthOnlyOpaque`/`DepthOnlyAlphaTest` keep `(0, float4, a_color0)`.
- **`TextureShiftRenderChunk`:** `Vsize=992`, `Fsize=1072` (`AlphaTest` `1088`, `DepthOnlyOpaque` `896`, `DepthOnlyAlphaTest` `1008`). Adds buffer `('TextureShiftBufferData', 3)` and attribute `(4, float2, a_texcoord2)`.

---

## 2. Other Standard Material Tables

### Summary Table

| Material / Pass | Vsize | Fsize | Buffers | Vertex Attributes | Fragment Textures |
| :--- | :---: | :---: | :--- | :--- | :--- |
| `Sky/Opaque` | `928` | `928` | `[]` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `[]` |
| `SunMoon/Transparent` | `896` | `944` | `SunMoonTexture(0)` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `(0, s_SunMoonTexture)` |
| `Stars/Transparent` | `896` | `944` | `[]` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `[]` |
| `Clouds/Transparent` | `944` | `928` | `[]` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `[]` |
| `Actor/Opaque` | `1504` | `1008` | `MatTexture1(1)`, `MatTexture(0)` | `(0, float4, a_color0)`, `(1, float, a_indices)`, `(2, float4, a_normal)`, `(3, float3, a_position)`, `(4, float2, a_texcoord0)` | `(0, s_MatTexture)` |
| `ActorTint/Opaque` | `1504` | `1008` | `MatTexture1(1)`, `MatTexture(0)` | `(0, float4, a_color0)`, `(1, float, a_indices)`, `(2, float4, a_normal)`, `(3, float3, a_position)`, `(4, float2, a_texcoord0)` | `(0, s_MatTexture)`, `(1, s_MatTexture1)` |
| `ItemInHandColor/Opaque` | `976` | `976` | `[]` | `(0, float4, a_color0)`, `(2, float3, a_position)`, `(3, float2, a_texcoord0)` | `[]` |
| `Particle/Transparent` | `928` | `928` | `ParticleTexture(0)` | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `(0, s_ParticleTexture)` |
| `UI/Sprite/Transparent` | `896` | `928` | — | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `(0, s_MatTexture)` |
| `UI/Text/Transparent` | `928` | `928` | — | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `(0, s_GlyphTexture)` |
| `UI/Fill/Transparent` | `896` | `928` | — | `(0, float4, a_color0)`, `(1, float3, a_position)` | `[]` |
| `UI/Glint/Transparent` | `944` | `944` | — | `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)` | `(0, s_GlintTexture)`, `(1, s_MatTexture)` |
| `UI/Base/Transparent` | `896` | `928` | — | `(0, float3, a_position)` | `[]` |

### Key `_Global` Layouts

- **`Sky/Opaque`:**
  - `V_LAYOUT`: `0x000:FogColor(16B)` `0x010:u_modelViewProj(64B)` `0x050:u_modelView(64B)` `0x090:u_viewRect(16B)` `0x0a0:u_model(256B)` `0x1a0:u_alphaRef4(16B)` `0x1b0:u_viewProj(64B)` `0x1f0:SkyColor(16B)` `0x200:u_invProj(64B)` `0x240:u_prevWorldPosOffset(16B)` `0x250:u_view(64B)` `0x290:u_proj(64B)` `0x2d0:u_invViewProj(64B)` `0x310:u_invView(64B)` `0x350:u_prevViewProj(64B)` `0x390:u_viewTexel(16B)`
  - `F_LAYOUT`: *(empty)*
- **`SunMoon/Transparent`:**
  - `V_LAYOUT`: `0x000:u_modelViewProj(64B)` `0x040:u_modelView(64B)` `0x080:u_viewRect(16B)` `0x090:u_model(256B)` `0x190:u_alphaRef4(16B)` `0x1a0:u_viewProj(64B)` `0x1e0:u_invProj(64B)` `0x220:u_prevWorldPosOffset(16B)` `0x230:u_view(64B)` `0x270:u_proj(64B)` `0x2b0:u_invViewProj(64B)` `0x2f0:u_invView(64B)` `0x330:u_prevViewProj(64B)` `0x370:u_viewTexel(16B)`
  - `F_LAYOUT`: `0x000:SunMoonColor(16B)` `0x010:LightWorldSpaceDirection(16B)` `0x020:LightDiffuseColorAndIlluminance(16B)` `0x030:u_modelViewProj(64B)` `0x070:u_modelView(64B)` `0x0b0:u_viewRect(16B)` `0x0c0:u_model(256B)` `0x1c0:u_alphaRef4(16B)` `0x1d0:u_viewProj(64B)` `0x210:u_invProj(64B)` `0x250:u_prevWorldPosOffset(16B)` `0x260:u_view(64B)` `0x2a0:u_proj(64B)` `0x2e0:u_invViewProj(64B)` `0x320:u_invView(64B)` `0x360:u_prevViewProj(64B)` `0x3a0:u_viewTexel(16B)`
- **`Stars/Transparent`:**
  - `V_LAYOUT`: identical to `SunMoon/Transparent` (`u_modelViewProj` `0x000`, `u_model` `0x090`, `u_viewProj` `0x1a0`, `u_view` `0x230`, `u_proj` `0x270`).
  - `F_LAYOUT`: identical offsets to `SunMoon/Transparent`, with `0x000:StarsColor(16B)`.
- **`Clouds/Transparent`:**
  - `V_LAYOUT`: `0x000:SubPixelOffset(16B)` `0x010:CloudColor(16B)` `0x020:u_modelViewProj(64B)` `0x060:u_modelView(64B)` `0x0a0:u_viewRect(16B)` `0x0b0:u_model(256B)` `0x1b0:u_alphaRef4(16B)` `0x1c0:u_viewProj(64B)` `0x200:u_invProj(64B)` `0x240:u_prevWorldPosOffset(16B)` `0x250:u_view(64B)` `0x290:u_proj(64B)` `0x2d0:u_invViewProj(64B)` `0x310:u_invView(64B)` `0x350:u_prevViewProj(64B)` `0x390:DistanceControl(16B)` `0x3a0:u_viewTexel(16B)`
  - `F_LAYOUT`: *(empty)*
- **`Actor/Opaque` & `ActorTint/Opaque`:**
  - `V_LAYOUT`: `0x000:SubPixelOffset(16B)` `0x010:OverlayColor(16B)` `0x020:FogControl(16B)` `0x030:FogColor(16B)` `0x040:u_prevWorldPosOffset(16B)` `0x050:u_modelViewProj(64B)` `0x090:Bones(512B)` `0x290:u_modelView(64B)` `0x2d0:u_viewRect(16B)` `0x2e0:u_model(256B)` `0x3e0:u_alphaRef4(16B)` `0x3f0:u_viewProj(64B)` `0x430:u_prevViewProj(64B)` `0x470:u_invProj(64B)` `0x4b0:UVAnimation(16B)` `0x4c0:u_view(64B)` `0x500:u_proj(64B)` `0x540:u_invViewProj(64B)` `0x580:u_invView(64B)` `0x5c0:TileLightColor(16B)` `0x5d0:u_viewTexel(16B)`
  - `F_LAYOUT`: `0x000:OverlayColor(16B)` `0x010:MatColor(16B)` `0x020:LightWorldSpaceDirection(16B)` `0x030:u_prevWorldPosOffset(16B)` `0x040:u_modelViewProj(64B)` `0x080:MultiplicativeTintColor(16B)` `0x090:u_modelView(64B)` `0x0d0:u_viewRect(16B)` `0x0e0:u_model(256B)` `0x1e0:ColorBased(16B)` `0x1f0:ChangeColor(16B)` `0x200:u_alphaRef4(16B)` `0x210:u_viewProj(64B)` `0x250:u_prevViewProj(64B)` `0x290:u_invProj(64B)` `0x2d0:LightDiffuseColorAndIlluminance(16B)` `0x2e0:u_view(64B)` `0x320:u_proj(64B)` `0x360:u_invViewProj(64B)` `0x3a0:u_invView(64B)` `0x3e0:u_viewTexel(16B)`
- **`ItemInHandColor/Opaque`:**
  - `V_LAYOUT`: `0x000:SubPixelOffset(16B)` `0x010:OverlayColor(16B)` `0x020:FogControl(16B)` `0x030:FogColor(16B)` `0x040:u_prevWorldPosOffset(16B)` `0x050:u_modelViewProj(64B)` `0x090:u_modelView(64B)` `0x0d0:u_viewRect(16B)` `0x0e0:u_model(256B)` `0x1e0:u_alphaRef4(16B)` `0x1f0:u_viewProj(64B)` `0x230:u_prevViewProj(64B)` `0x270:u_invProj(64B)` `0x2b0:u_view(64B)` `0x2f0:u_proj(64B)` `0x330:u_invViewProj(64B)` `0x370:u_viewTexel(16B)` `0x380:u_invView(64B)` `0x3c0:TileLightColor(16B)`
  - `F_LAYOUT`: `0x000:OverlayColor(16B)` `0x010:LightWorldSpaceDirection(16B)` `0x020:u_prevWorldPosOffset(16B)` `0x030:u_modelViewProj(64B)` `0x070:u_modelView(64B)` `0x0b0:u_viewRect(16B)` `0x0c0:u_model(256B)` `0x1c0:ColorBased(16B)` `0x1d0:ChangeColor(16B)` `0x1e0:u_alphaRef4(16B)` `0x1f0:u_viewProj(64B)` `0x230:u_prevViewProj(64B)` `0x270:u_invProj(64B)` `0x2b0:LightDiffuseColorAndIlluminance(16B)` `0x2c0:u_view(64B)` `0x300:u_proj(64B)` `0x340:u_invViewProj(64B)` `0x380:u_viewTexel(16B)` `0x390:u_invView(64B)`
- **`Particle/Transparent`:**
  - `V_LAYOUT`: `0x000:FogColor(16B)` `0x010:FogAndDistanceControl(16B)` `0x020:u_modelViewProj(64B)` `0x060:u_modelView(64B)` `0x0a0:u_viewRect(16B)` `0x0b0:u_model(256B)` `0x1b0:u_alphaRef4(16B)` `0x1c0:u_viewProj(64B)` `0x200:u_invProj(64B)` `0x240:u_prevWorldPosOffset(16B)` `0x250:u_view(64B)` `0x290:u_proj(64B)` `0x2d0:u_invViewProj(64B)` `0x310:u_invView(64B)` `0x350:u_prevViewProj(64B)` `0x390:u_viewTexel(16B)`
  - `F_LAYOUT`: *(empty)*

---

## 3. Zero-False-Positive Metal Classifier (`P03` / `P04` / `P10` vs `P13` UI)

Distinguish standard `RenderChunk` draws (`P03` Opaque, `P04` AlphaTest, `P10` Transparent) from `P13` UI draws without relying on Vibrant Visuals:

1. **Uniform buffer size check:** `Vsize == 992` and `Fsize == 960` for standard `RenderChunk` (`RenderChunkBillboard` uses `Vsize == 976`, `TextureShiftRenderChunk` uses `Fsize == 1072/1088`). All `UI/*` passes use `Vsize` in `{896, 928, 944}` and `Fsize` in `{928, 944}`.
2. **Vertex attribute signature:**
   - `RenderChunk` (`Opaque`/`AlphaTest`/`Transparent`): 4 attributes — `(0, float4, a_color0)`, `(1, float3, a_position)`, `(2, float2, a_texcoord0)`, `(3, float2, a_texcoord1)` (optional instanced `4..6` `i_data1/2/3`).
   - `UI/*`: at most 3 attributes (never `a_texcoord1` at location `3`).
3. **Fragment texture binding signature:**
   - `RenderChunk`: binds `s_LightMapTexture` at slot `0` AND `s_MatTexture` at slot `1` (plus optional `s_SeasonsTexture` at slot `2`).
   - `UI/Sprite`: only `s_MatTexture` at slot `0`. `UI/Text`: `s_GlyphTexture` at slot `0`. `UI/Fill` & `UI/Base`: empty. `UI/Glint`: `s_GlintTexture(0)` + `s_MatTexture(1)`.

---

## 4. Shadow Feasibility

From `SHADOW_FACTS` in `/tmp/audit_plan_b.out`:
- `worldPos`: `out._entryPointOutput_v_worldPos = _905;`
- `gl_Position`: `out.gl_Position = (_mtl_u.u_view * float4(_904.xyz, 1.0)) * _1091;`
- `normal refs`: `0`

**Conclusion:** Real sun shadow rendering is feasible on standard `RenderChunk` with zero Vibrant Visuals dependency:
- Chunk-local positions (`a_position` at attr `1`) are transformed by `u_model[0]` (V `_Global` `0x140`, or instanced `i_data1/2/3`) into world space.
- Multiply world-space position by a sun-view orthographic `WorldViewProj` matrix to rasterize a `Private` shadow depth map before the main world pass.
- Reconstruct normals in the fragment shader via `dfdx`/`dfdy` for shadow bias / diffuse shading.

---

## 5. Phase 1 Hook Blueprint

1. **Swizzle hooks (non-jailbroken ObjC only):** Intercept `MTLRenderCommandEncoder` `setRenderPipelineState:`, `setVertexBuffer:offset:atIndex:`, `setFragmentBuffer:offset:atIndex:`, `setFragmentTexture:atIndex:`, and `drawIndexedPrimitives:*`.
2. **Classify `RenderChunk`:** Apply Section 3 (`Vsize==992`, `Fsize==960`, 4 attrs including `a_texcoord1`, textures `0` + `1`). Ignore `P13` UI passes completely.
3. **Extract per-frame & per-chunk matrices:** Read `u_view` (`0x030`), `u_modelViewProj` (`0x0b0`), `u_model` (`0x140`), `u_viewProj` (`0x250`), `u_proj` (`0x310`) from vertex `_Global`, and `LightWorldSpaceDirection` (`0x050`) from fragment `_Global`.
4. **Emit G-buffer / shadow pass:** Render chunk-local `a_position` into the sun shadow map using sun-view `WorldViewProj`, and compute screen-space normals with `dfdx`/`dfdy` during lighting.
