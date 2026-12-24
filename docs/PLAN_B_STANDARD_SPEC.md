# Plan B Standard RenderChunk Spec & Material Table (MCPE 26.70 Metal Path)

## 1. Scope & Environment Notes
- **Target Path:** MCPE 26.70 Standard Metal Render Path (clean room, no Vibrant Visuals dependency, no JIT/inline code patching).
- **Audit Verification:** 13,842 fields verified across 133 material JSONs, 0 mismatches vs `reg_index * 16` offsets.
- **Environment Status:**
  - `/home/ocean/re_work/Iris` is **UNVERIFIED — needs runtime capture** (not cloned on host yet).
  - `pytest` is not installed on host environment; standard unit tests use `python3 -m unittest discover -s studio/tests -v`.
- **Warning on Constants:** `MetalRTX.mm` `kP06Off*` constants are Vibrant Visuals (VV) PBR path specific and MUST NOT be reused for Standard `RenderChunk`. Standard `RenderChunk` layout differs entirely (e.g. no vertex normals/tangents, different uniform offsets).

---

## 2. RenderChunk Material Specification
Applies to passes: `Opaque`, `AlphaTest`, `Transparent`, `DepthOnlyOpaque`, `DepthOnlyAlphaTest`.

### 2.1 Vertex Attributes
- `a_color0 [[attribute(0)]]`: `float4` (block vertex color / tint)
- `a_position [[attribute(1)]]`: `float3` (chunk-local position)
- `a_texcoord0 [[attribute(2)]]`: `float2` (block atlas UV)
- `a_texcoord1 [[attribute(3)]]`: `float2` (lightmap UV)
- **Instanced Terrain:** adds `i_data1 [[attribute(4)]] float4`, `i_data2 [[attribute(5)]] float4`, `i_data3 [[attribute(6)]] float4`.
- **Normals & Tangents:** **NO vertex normals or tangents in geometry stream**. Flat geometric normals MUST be derived in the fragment shader via `cross(dfdx(v_worldPos), dfdy(v_worldPos))` (or `normalize(cross(dfdx(v_worldPos), dfdy(v_worldPos)))`).

### 2.2 Model Matrix & Chunk Origin
- **No standalone `ChunkOrigin` / `WorldOrigin` uniform**: Standard `RenderChunk` does NOT supply a separate `WorldOrigin` uniform (audited `V_WorldOrigin=None`).
- **Chunk Origin Integration**: Chunk origin is baked into `u_model[0]` at vertex uniform offset `0x140`.
- **World Position Calculation**:
  - Non-instanced: `worldPos = u_model[0] * float4(a_position, 1.0);`
  - Instanced: reconstruct `u_model` matrix from `i_data1`, `i_data2`, `i_data3` instanced attributes.

### 2.3 Uniform Layouts (`_Global`)

#### Vertex Uniform Buffer (`_Global`, Size: `992 B` / `0x3E0`):
| Offset | Field Name | Size | Notes |
|---|---|---|---|
| `0x000` | `ViewPositionAndTime` | 16 B | Camera position (xyz) + time (w) |
| `0x010` | `RenderChunkFogAlpha` | 16 B | Chunk fog alpha parameters |
| `0x020` | `MeshContext` | 16 B | Render mesh parameters |
| `0x030` | `u_view` | 64 B | View matrix |
| `0x070` | `SubPixelOffset` | 16 B | Jitter offset / Subpixel alignment |
| `0x080` | `FogColor` | 16 B | Fog color RGB + intensity |
| `0x090` | `FogAndDistanceControl` | 16 B | Fog start/end distance params |
| `0x0A0` | `u_prevWorldPosOffset` | 16 B | Motion vector offset |
| `0x0B0` | `u_modelViewProj` | 64 B | ModelViewProjection matrix |
| `0x0F0` | `u_modelView` | 64 B | ModelView matrix |
| `0x130` | `u_viewRect` | 16 B | Viewport rectangle dimensions |
| `0x140` | `u_model[4]` | 256 B | Model matrices array (u_model[0] = chunk transform) |
| `0x240` | `u_alphaRef4` | 16 B | Alpha test reference value |
| `0x250` | `u_viewProj` | 64 B | ViewProjection matrix |
| `0x290` | `u_prevViewProj` | 64 B | Previous frame ViewProjection matrix |
| `0x2D0` | `u_invProj` | 64 B | Inverse Projection matrix |
| `0x310` | `u_proj` | 64 B | Projection matrix |
| `0x350` | `u_invViewProj` | 64 B | Inverse ViewProjection matrix |
| `0x390` | `u_invView` | 64 B | Inverse View matrix |
| `0x3D0` | `u_viewTexel` | 16 B | View texel dimensions |

#### Fragment Uniform Buffer (`_Global`, Base Size: `960 B` / Dithering: `1040 B` / TextureShift: `1072 B`):
| Offset | Field Name | Size | Notes |
|---|---|---|---|
| `0x000` | `u_view` | 64 B | View matrix |
| `0x040` | `LightDiffuseColorAndIlluminance` | 16 B | Sun/Moon light diffuse color |
| `0x050` | `LightWorldSpaceDirection` | 16 B | Direction vector (sun -> ground; negate for OptiFine `sunPosition`) |
| `0x060` | `GlobalRoughness` | 16 B | Roughness fallback |
| `0x070` | `FogColor` | 16 B | Fog color RGB |
| `0x080` | `u_prevWorldPosOffset` | 16 B | Motion vector offset |
| `0x090` | `u_modelViewProj` | 64 B | ModelViewProjection matrix |
| `0x0D0` | `u_modelView` | 64 B | ModelView matrix |
| `0x110` | `u_viewRect` | 16 B | Viewport rectangle dimensions |
| `0x120` | `u_model[4]` | 256 B | Model matrices array |
| `0x220` | `u_alphaRef4` | 16 B | Alpha test reference value |
| `0x230` | `u_viewProj` | 64 B | ViewProjection matrix |
| `0x270` | `u_prevViewProj` | 64 B | Previous frame ViewProjection matrix |
| `0x2B0` | `u_invProj` | 64 B | Inverse Projection matrix |
| `0x2F0` | `u_proj` | 64 B | Projection matrix |
| `0x330` | `u_invViewProj` | 64 B | Inverse ViewProjection matrix |
| `0x370` | `u_invView` | 64 B | Inverse View matrix |
| `0x3B0` | `u_viewTexel` | 16 B | View texel dimensions |

### 2.4 Textures & Matrix Conventions
- **Textures:**
  - `s_LightMapTexture [[texture(0)]]`: Lightmap texture (blocklight/skylight).
  - `s_MatTexture [[texture(1)]]`: Terrain block atlas texture.
  - `s_SeasonsTexture [[texture(2)]]`: Optional foliage/seasons texture.
- **Fixed-Point Decode Note:** `a_texcoord0` and `a_texcoord1` in standard vertex buffers are passed as normalized/fixed-point values requiring standard UV scaling.
- **Matrix Projection Convention:** RenderDragon Metal shaders use `transpose(u_proj)` and `SubPixelOffset` jitter conventions.

---

## 3. Other Standard Materials Summary Table

| Material | Passes | Vsize | Fsize | Vertex Attributes | Fragment Textures |
|---|---|---|---|---|---|
| `Sky` | Opaque | 928 B | 928 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | None |
| `SunMoon` | Transparent | 896 B | 944 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | `s_SunMoonTexture(0)` |
| `Stars` | Transparent | 896 B | 944 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | None |
| `Clouds` | Transparent | 944 B | 928 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | None |
| `Actor` | Opaque | 1504 B | 1008 B | `a_color0(0)`, `a_indices(1)`, `a_normal(2)`, `a_position(3)`, `a_texcoord0(4)` | `s_MatTexture(0)` |
| `ActorTint` | Opaque | 1504 B | 1008 B | `a_color0(0)`, `a_indices(1)`, `a_normal(2)`, `a_position(3)`, `a_texcoord0(4)` | `s_MatTexture(0)`, `s_MatTexture1(1)` |
| `ItemInHandColor` | Opaque | 976 B | 976 B | `a_color0(0)`, `a_position(2)`, `a_texcoord0(3)` | None |
| `Particle` | Transparent | 928 B | 928 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | `s_ParticleTexture(0)` |
| `UI/Sprite` | Transparent | 896 B | 928 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | `s_MatTexture(0)` |
| `UI/Text` | Transparent | 928 B | 928 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | `s_GlyphTexture(0)` |
| `UI/Fill` | Transparent | 896 B | 928 B | `a_color0(0)`, `a_position(1)` | None |
| `UI/Glint` | Transparent | 944 B | 944 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | `s_GlintTexture(0)`, `s_MatTexture(1)` |
| `UI/Base` | Transparent | 896 B | 928 B | `a_position(0)` | None |
| `UI/Blit` | Transparent | 896 B | 928 B | `a_color0(0)`, `a_position(1)`, `a_texcoord0(2)` | `s_MatTexture(0)` |

---

## 4. Zero-False-Positive Classifier (`MetalRTX.mm`)

To reliably classify draw calls as Standard `RenderChunk` without false positives from UI, Actor, or Sky draws:
1. **Pass Boundary:** Match pass indices (`P03` Opaque ~313 draws, `P04` AlphaTest ~139 draws, `P10` Transparent/Water ~88 draws vs `P13` UI ~26 draws).
2. **Fragment Textures:** Verify texture bindings match terrain atlas (`s_MatTexture` slot 1, `s_LightMapTexture` slot 0).
3. **Buffer Count & Sizes:** Standard `RenderChunk` uses `2 vb + 1 fb` pattern with exact vertex buffer size (`992 B`) and fragment buffer size (`960 B` / `1040 B` / `1072 B`).
4. **Buffer Delta Fingerprint (`fb0 - vb0`):** `992` / `-1040` for `RenderChunk` vs `1504` for `Actor` vs `896`/`976` for `UI`.
5. **`MTLVertexDescriptor` Reflection:** `recordGeomVertexDescriptor` checks vertex attributes: exact 4 attributes (`a_color0`, `a_position`, `a_texcoord0`, `a_texcoord1`) for non-instanced or 7 attributes for instanced, vs UI (2–3 attrs) vs Actor (5 attrs with `a_indices` and `a_normal`).

---

## 5. Shadow Feasibility & Phase 1 Hook Blueprint

### 5.1 Shadow Feasibility
- Chunk-local `a_position` + `u_model[0]` (`0x140`) allows re-issuing `RenderChunk` draws with custom sun-view `WorldViewProj` matrices into a shadow depth map.
- Instanced geometry builds model matrices from `i_data1/2/3`.
- `AlphaTest` draws require sampling `s_MatTexture(1)` to discard fragments where `alpha < 0.5`.
- **Frustum Culling Caveat:** Chunk draw calls are culled by the game engine against the camera frustum; terrain outside camera view will not produce shadow geometry unless re-requested or cached.

### 5.2 Phase 1 Blueprint
1. Hook Standard `RenderChunk` draws during passes `P03` (Opaque), `P04` (AlphaTest), and `P10` (Transparent).
2. Swap in a minimal G-buffer Pipeline State Object (PSO):
   - `colortex0`: Albedo + Alpha
   - `colortex1`: Encoded geometric normal derived via `dfdx`/`dfdy`
   - `colortex2`: Lightmap UV / torch & sky lighting
   - `depthtex0`: Hardware depth attachment
3. Blit `colortex0` and normal debug view to the screen buffer for visual verification.
