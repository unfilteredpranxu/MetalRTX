"""Single source of truth matching MetalRTX runtime contracts verbatim.

Verified against:
- runtime/Sources/MetalRTX/MRTXPackManager.h
- runtime/Sources/MetalRTX/MRTXPackManager.mm
- runtime/Sources/MetalRTX/MetalRTXShaders.h
- runtime/Sources/MetalRTX/MetalRTX.mm (resolvePackInputTexture / executePackOnCommandBuffer)
"""

from __future__ import annotations

from dataclasses import dataclass

FORMAT_VERSION = 1
MAX_UNIFORM_SLOTS = 32
MAX_CONSTANT_SLOTS = 64
FRAME_UNIFORMS_SIZE = 368

SUPPORTED_PACK_TYPES = ("java_converted", "native_metal", "builtin")
SUPPORTED_OPTION_TYPES = ("bool", "float", "int", "enum")
SUPPORTED_OPTION_BINDINGS = ("uniform", "constant")
SUPPORTED_PIXEL_FORMATS = ("rgba16f", "bgra8")
CANONICAL_PROFILE_ORDER = ("Potato", "Very Low", "Low", "Medium", "High", "Ultra", "Extreme")
MAX_METAL_COLOR_ATTACHMENTS = 8
DEFAULT_DEVICE_TARGET = "ipad_a16"
RUNTIME_TARGETS = ("v0.6", "v0.5", "v0.4")
DEFAULT_RUNTIME_TARGET = "v0.6"
MAX_COLOR_TEX_SLOTS = 16
MRTX_MRT_STRUCT_NAME = "MRTXFragOut"

# Built-in OptiFine / Iris directive constants (name -> (glsl_type, default_literal)).
OPTIFINE_DEFAULT_CONSTANTS: dict[str, tuple[str, str]] = {
    "noiseTextureResolution": ("int", "64"),
    "shadowMapResolution": ("int", "2048"),
    "shadowDistance": ("float", "120.0"),
    "shadowDistanceRenderMul": ("float", "1.0"),
    "shadowIntervalSize": ("float", "2.0"),
    "shadowHPL": ("float", "1.0"),
    "sunPathRotation": ("float", "0.0"),
    "wetnessHalflife": ("float", "600.0"),
    "drynessHalflife": ("float", "200.0"),
    "eyeBrightnessHalflife": ("float", "10.0"),
    "centerDepthHalflife": ("float", "1.0"),
    "ambientOcclusionLevel": ("float", "1.0"),
    "voxelDistance": ("float", "64.0"),
    "entityShadowDistanceMul": ("float", "1.0"),
    "maxDrawBuffers": ("int", "8"),
    "shadowHardwareFiltering": ("bool", "false"),
    "shadowHardwareFiltering0": ("bool", "false"),
    "shadowHardwareFiltering1": ("bool", "false"),
    "generateShadowMipmap": ("bool", "false"),
    "generateShadowColorMipmap": ("bool", "false"),
    "shadowtex0Mipmap": ("bool", "false"),
    "shadowtex1Mipmap": ("bool", "false"),
    "shadowcolor0Mipmap": ("bool", "false"),
    "shadowcolor1Mipmap": ("bool", "false"),
    "gcolorClear": ("bool", "true"),
    "gdepthClear": ("bool", "true"),
    "gnormalClear": ("bool", "true"),
    "compositeClear": ("bool", "true"),
    **{f"gaux{i}Clear": ("bool", "true") for i in range(1, 5)},
    **{f"colortex{i}Clear": ("bool", "true") for i in range(16)},
    **{f"colortex{i}MipmapEnabled": ("bool", "false") for i in range(16)},
}

DEVICE_TARGETS: dict[str, dict[str, object]] = {
    "ipad_a16": {
        "id": "ipad_a16",
        "label": "iPad A16 (6 GB)",
        "gpu_family": "Apple8",
        "metal_version": "2.4",
        "ram_gb": 6,
        "default_profile": "High",
        "buffer_scale": 1.0,
        "max_active_passes": 24,
    },
    "ios_4gb": {
        "id": "ios_4gb",
        "label": "iPhone & Older iPad (4 GB)",
        "gpu_family": "Apple7",
        "metal_version": "2.4",
        "ram_gb": 4,
        "default_profile": "Low",
        "buffer_scale": 0.75,
        "max_active_passes": 14,
    },
    "apple_m_series": {
        "id": "apple_m_series",
        "label": "M-Series iPad & Mac",
        "gpu_family": "Apple9",
        "metal_version": "2.4",
        "ram_gb": 8,
        "default_profile": "Ultra",
        "buffer_scale": 1.0,
        "max_active_passes": 32,
    },
}

# Exact field order, MSL type, byte offset, and byte size matching
# metalrtx::MRTXFrameUniforms in runtime/Sources/MetalRTX/MetalRTXShaders.h
# and MRTXPackManager.mm.
FRAME_UNIFORMS_STRUCT_FIELDS: tuple[tuple[str, str, int, int], ...] = (
    ("resolution", "float2", 0, 8),
    ("invResolution", "float2", 8, 8),
    ("renderScale", "float", 16, 4),
    ("frameTimeCounter", "float", 20, 4),
    ("frameIndex", "uint", 24, 4),
    ("nearPlane", "float", 28, 4),
    ("farPlane", "float", 32, 4),
    ("isReversedZ", "float", 36, 4),
    ("_pad0", "float2", 40, 8),
    ("skyColor", "float4", 48, 16),
    ("fogColor", "float4", 64, 16),
    ("viewProj", "float4x4", 80, 64),
    ("invViewProj", "float4x4", 144, 64),
    ("cameraPosition", "float4", 208, 16),
    ("sunDirection", "float4", 224, 16),
    ("customParams", "float[32]", 240, 128),
)

# Runtime-provided buffers (see resolvePackInputTexture in MetalRTX.mm).
# NOTE: depthtex0 is MTLPixelFormatDepth32Float_Stencil8 (depth2d<float>),
# while depthtex1 is MTLPixelFormatR32Float (texture2d<float>).
RUNTIME_TEXTURES: dict[str, str] = {
    "colortex0": "texture2d<float>",
    "colortex1": "texture2d<float>",
    "depthtex0": "depth2d<float>",
    "depthtex1": "texture2d<float>",
}

# Fixed sampler indices bound by executePackOnCommandBuffer in MetalRTX.mm.
LINEAR_SAMPLER_SLOT = 0
NEAREST_SAMPLER_SLOT = 1
FRAME_UNIFORMS_BUFFER_SLOT = 0

# Iris/OptiFine legacy buffer name aliases -> canonical name.
BUFFER_ALIASES: dict[str, str] = {
    "gcolor": "colortex0",
    "gdepth": "colortex1",
    "gnormal": "colortex2",
    "composite": "colortex3",
    "gaux1": "colortex4",
    "gaux2": "colortex5",
    "gaux3": "colortex6",
    "gaux4": "colortex7",
    "shadow": "shadowtex0",
    "watershadow": "shadowtex0",
    "shadowcolor": "shadowcolor0",
    "waterShadowColor": "shadowcolor0",
    "shadowtex0HW": "shadowtex0",
    "shadowtex1HW": "shadowtex1",
}

ALL_KNOWN_SAMPLERS: tuple[str, ...] = (
    *(f"colortex{i}" for i in range(16)),
    "depthtex0",
    "depthtex1",
    "depthtex2",
    "dhDepthTex",
    "dhDepthTex0",
    "dhDepthTex1",
    "noisetex",
    "shadow",
    "watershadow",
    "shadowcolor",
    "shadowtex0",
    "shadowtex1",
    "shadowtex0HW",
    "shadowtex1HW",
    "shadowcolor0",
    "shadowcolor1",
    "waterShadowColor",
    "gcolor",
    "gdepth",
    "gnormal",
    "composite",
    "gaux1",
    "gaux2",
    "gaux3",
    "gaux4",
)

# Exact Iris/OptiFine execution order for supported post-process passes (0..99).
PASS_EXECUTION_ORDER: tuple[str, ...] = (
    "deferred",
    *(f"deferred{i}" for i in range(1, 100)),
    "composite",
    *(f"composite{i}" for i in range(1, 100)),
    "final",
)

# Pass prefixes recognized as world/geometry/shadow passes deferred to MetalRTX v0.5.
DEFERRED_PASS_PREFIXES: tuple[str, ...] = (
    "gbuffers_",
    "shadow",
    "prepare",
    "begin",
    "setup",
    "dh_",
    "clrwl_",
)


@dataclass(frozen=True)
class UniformMapping:
    name: str
    glsl_type: str
    expr: str
    is_fallback: bool = False
    note: str = ""


# Iris/OptiFine built-in uniforms -> MRTXFrameUniforms UBO expressions (std140 name: mrtx_u).
IRIS_UNIFORM_MAP: dict[str, UniformMapping] = {
    "viewWidth": UniformMapping("viewWidth", "float", "mrtx_u.resolution.x"),
    "viewHeight": UniformMapping("viewHeight", "float", "mrtx_u.resolution.y"),
    "aspectRatio": UniformMapping(
        "aspectRatio",
        "float",
        "(mrtx_u.resolution.x / max(mrtx_u.resolution.y, 1.0))",
    ),
    "frameTimeCounter": UniformMapping("frameTimeCounter", "float", "mrtx_u.frameTimeCounter"),
    "frameCounter": UniformMapping("frameCounter", "int", "int(mrtx_u.frameIndex)"),
    "frameTime": UniformMapping(
        "frameTime",
        "float",
        "(1.0 / 60.0)",
        is_fallback=True,
        note="Constant 60 Hz frame delta fallback in v0.4.3",
    ),
    "near": UniformMapping("near", "float", "mrtx_u.nearPlane"),
    "far": UniformMapping("far", "float", "mrtx_u.farPlane"),
    "gbufferProjection": UniformMapping(
        "gbufferProjection",
        "mat4",
        "mrtx_u.viewProj",
        is_fallback=True,
        note="Approximated with combined viewProj in MetalRTX v0.4.3",
    ),
    "gbufferProjectionInverse": UniformMapping(
        "gbufferProjectionInverse",
        "mat4",
        "mrtx_u.invViewProj",
        is_fallback=True,
        note="Approximated with combined invViewProj in MetalRTX v0.4.3",
    ),
    "gbufferPreviousProjection": UniformMapping(
        "gbufferPreviousProjection",
        "mat4",
        "mrtx_u.viewProj",
        is_fallback=True,
        note="Approximated with current viewProj (previous frame matrix not yet populated in v0.4.3)",
    ),
    "gbufferModelView": UniformMapping(
        "gbufferModelView",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (separate modelView not yet populated in v0.4.3)",
    ),
    "gbufferModelViewInverse": UniformMapping(
        "gbufferModelViewInverse",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (separate modelViewInverse not yet populated in v0.4.3)",
    ),
    "gbufferPreviousModelView": UniformMapping(
        "gbufferPreviousModelView",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (previous modelView not yet populated in v0.4.3)",
    ),
    "shadowProjection": UniformMapping(
        "shadowProjection",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (shadow pass deferred to v0.5)",
    ),
    "shadowProjectionInverse": UniformMapping(
        "shadowProjectionInverse",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (shadow pass deferred to v0.5)",
    ),
    "shadowModelView": UniformMapping(
        "shadowModelView",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (shadow pass deferred to v0.5)",
    ),
    "shadowModelViewInverse": UniformMapping(
        "shadowModelViewInverse",
        "mat4",
        "mat4(1.0)",
        is_fallback=True,
        note="Constant identity fallback (shadow pass deferred to v0.5)",
    ),
    "sunPosition": UniformMapping("sunPosition", "vec3", "mrtx_u.sunDirection.xyz"),
    "moonPosition": UniformMapping(
        "moonPosition",
        "vec3",
        "(-mrtx_u.sunDirection.xyz)",
        is_fallback=True,
        note="Derived as -sunDirection in v0.4.3",
    ),
    "shadowLightPosition": UniformMapping(
        "shadowLightPosition",
        "vec3",
        "mrtx_u.sunDirection.xyz",
        is_fallback=True,
        note="Mapped to sunDirection in v0.4.3",
    ),
    "upPosition": UniformMapping(
        "upPosition",
        "vec3",
        "vec3(0.0, 1.0, 0.0)",
        is_fallback=True,
        note="Constant world-up vector fallback in v0.4.3",
    ),
    "cameraPosition": UniformMapping("cameraPosition", "vec3", "mrtx_u.cameraPosition.xyz"),
    "previousCameraPosition": UniformMapping(
        "previousCameraPosition",
        "vec3",
        "mrtx_u.cameraPosition.xyz",
        is_fallback=True,
        note="Matches current cameraPosition (previous frame position not yet populated in v0.4.3)",
    ),
    "cameraPositionInt": UniformMapping(
        "cameraPositionInt",
        "ivec3",
        "ivec3(floor(mrtx_u.cameraPosition.xyz))",
        is_fallback=True,
        note="Derived from cameraPosition in v0.4.3",
    ),
    "cameraPositionFract": UniformMapping(
        "cameraPositionFract",
        "vec3",
        "fract(mrtx_u.cameraPosition.xyz)",
        is_fallback=True,
        note="Derived from cameraPosition in v0.4.3",
    ),
    "previousCameraPositionInt": UniformMapping(
        "previousCameraPositionInt",
        "ivec3",
        "ivec3(floor(mrtx_u.cameraPosition.xyz))",
        is_fallback=True,
        note="Matches current cameraPositionInt in v0.4.3",
    ),
    "previousCameraPositionFract": UniformMapping(
        "previousCameraPositionFract",
        "vec3",
        "fract(mrtx_u.cameraPosition.xyz)",
        is_fallback=True,
        note="Matches current cameraPositionFract in v0.4.3",
    ),
    "eyeAltitude": UniformMapping("eyeAltitude", "float", "mrtx_u.cameraPosition.y"),
    "worldTime": UniformMapping(
        "worldTime",
        "int",
        "6000",
        is_fallback=True,
        note="Constant noon (6000) fallback (worldTime not yet populated in v0.4.3)",
    ),
    "worldDay": UniformMapping(
        "worldDay",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback (worldDay not yet populated in v0.4.3)",
    ),
    "sunAngle": UniformMapping(
        "sunAngle",
        "float",
        "0.25",
        is_fallback=True,
        note="Constant noon (0.25) fallback (sunAngle not yet populated in v0.4.3)",
    ),
    "shadowAngle": UniformMapping(
        "shadowAngle",
        "float",
        "0.25",
        is_fallback=True,
        note="Constant noon (0.25) fallback (shadowAngle not yet populated in v0.4.3)",
    ),
    "moonPhase": UniformMapping(
        "moonPhase",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback in v0.4.3",
    ),
    "rainStrength": UniformMapping(
        "rainStrength",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback (rainStrength not yet populated in v0.4.3)",
    ),
    "thunderStrength": UniformMapping(
        "thunderStrength",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback in v0.4.3",
    ),
    "wetness": UniformMapping(
        "wetness",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback (wetness not yet populated in v0.4.3)",
    ),
    "isEyeInWater": UniformMapping(
        "isEyeInWater",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback (isEyeInWater not yet populated in v0.4.3)",
    ),
    "blindness": UniformMapping(
        "blindness",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback in v0.4.3",
    ),
    "darknessFactor": UniformMapping(
        "darknessFactor",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback in v0.4.3",
    ),
    "darknessLightFactor": UniformMapping(
        "darknessLightFactor",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback in v0.4.3",
    ),
    "nightVision": UniformMapping(
        "nightVision",
        "float",
        "0.0",
        is_fallback=True,
        note="Constant 0.0 fallback in v0.4.3",
    ),
    "heldItemId": UniformMapping(
        "heldItemId",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback in v0.4.3",
    ),
    "heldItemId2": UniformMapping(
        "heldItemId2",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback in v0.4.3",
    ),
    "heldBlockLightValue": UniformMapping(
        "heldBlockLightValue",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback in v0.4.3",
    ),
    "heldBlockLightValue2": UniformMapping(
        "heldBlockLightValue2",
        "int",
        "0",
        is_fallback=True,
        note="Constant 0 fallback in v0.4.3",
    ),
    "eyeBrightness": UniformMapping(
        "eyeBrightness",
        "ivec2",
        "ivec2(240, 240)",
        is_fallback=True,
        note="Constant outdoor brightness fallback in v0.4.3",
    ),
    "eyeBrightnessSmooth": UniformMapping(
        "eyeBrightnessSmooth",
        "ivec2",
        "ivec2(240, 240)",
        is_fallback=True,
        note="Constant outdoor brightness fallback in v0.4.3",
    ),
    "biome_temperature": UniformMapping(
        "biome_temperature",
        "float",
        "0.7",
        is_fallback=True,
        note="Constant temperate biome fallback in v0.4.3",
    ),
    "biome_humidity": UniformMapping(
        "biome_humidity",
        "float",
        "0.5",
        is_fallback=True,
        note="Constant temperate biome fallback in v0.4.3",
    ),
    "centerDepthSmooth": UniformMapping(
        "centerDepthSmooth",
        "float",
        "0.5",
        is_fallback=True,
        note="Constant 0.5 fallback in v0.4.3",
    ),
    "fogStart": UniformMapping("fogStart", "float", "16.0", is_fallback=True, note="Fallback fog start in v0.4.3"),
    "fogEnd": UniformMapping("fogEnd", "float", "256.0", is_fallback=True, note="Fallback fog end in v0.4.3"),
    "fogMode": UniformMapping("fogMode", "int", "9729", is_fallback=True, note="GL_LINEAR fallback in v0.4.3"),
    "fogDensity": UniformMapping("fogDensity", "float", "0.0", is_fallback=True, note="Fallback fog density in v0.4.3"),
    "hideGUI": UniformMapping("hideGUI", "bool", "false", is_fallback=True, note="Fallback in v0.4.3"),
    "isRightHanded": UniformMapping("isRightHanded", "bool", "true", is_fallback=True, note="Fallback in v0.4.3"),
    "alphaTestRef": UniformMapping("alphaTestRef", "float", "0.1", is_fallback=True, note="Fallback in v0.4.3"),
    "skyColor": UniformMapping("skyColor", "vec3", "mrtx_u.skyColor.rgb"),
    "fogColor": UniformMapping("fogColor", "vec3", "mrtx_u.fogColor.rgb"),
    "view": UniformMapping("view", "vec2", "mrtx_u.resolution", is_fallback=True, note="Alias for resolution"),
    "view_res": UniformMapping("view_res", "vec2", "mrtx_u.resolution", is_fallback=True, note="Alias for resolution"),
    "view_pixel_size": UniformMapping("view_pixel_size", "vec2", "mrtx_u.invResolution", is_fallback=True, note="Alias for invResolution"),
    "taa_offset": UniformMapping("taa_offset", "vec2", "vec2(0.0)", is_fallback=True, note="Zero jitter fallback in v0.4.3"),
    "dhNearPlane": UniformMapping("dhNearPlane", "float", "mrtx_u.farPlane", is_fallback=True, note="Distant Horizons disabled in v0.4.3"),
    "dhFarPlane": UniformMapping("dhFarPlane", "float", "mrtx_u.farPlane", is_fallback=True, note="Distant Horizons disabled in v0.4.3"),
    "dhProjection": UniformMapping("dhProjection", "mat4", "mrtx_u.viewProj", is_fallback=True, note="DH fallback in v0.4.3"),
    "dhProjectionInverse": UniformMapping("dhProjectionInverse", "mat4", "mrtx_u.invViewProj", is_fallback=True, note="DH fallback in v0.4.3"),
    "screenBrightness": UniformMapping("screenBrightness", "float", "1.0", is_fallback=True, note="Constant 1.0 fallback in v0.4.3"),
    "relativeEyePosition": UniformMapping("relativeEyePosition", "vec3", "vec3(0.0)", is_fallback=True, note="Fallback in v0.4.3"),
    "entityColor": UniformMapping("entityColor", "vec4", "vec4(0.0)", is_fallback=True, note="Fallback in v0.4.3"),
    "entityId": UniformMapping("entityId", "int", "0", is_fallback=True, note="Fallback in v0.4.3"),
    "blockEntityId": UniformMapping("blockEntityId", "int", "0", is_fallback=True, note="Fallback in v0.4.3"),
    "is_sneaking": UniformMapping("is_sneaking", "bool", "false", is_fallback=True, note="Fallback in v0.4.3"),
    "is_sprinting": UniformMapping("is_sprinting", "bool", "false", is_fallback=True, note="Fallback in v0.4.3"),
    "is_on_ground": UniformMapping("is_on_ground", "bool", "true", is_fallback=True, note="Fallback in v0.4.3"),
    "is_hurt": UniformMapping("is_hurt", "bool", "false", is_fallback=True, note="Fallback in v0.4.3"),
    "is_invisible": UniformMapping("is_invisible", "bool", "false", is_fallback=True, note="Fallback in v0.4.3"),
    "is_burning": UniformMapping("is_burning", "bool", "false", is_fallback=True, note="Fallback in v0.4.3"),
    "is_first_person": UniformMapping("is_first_person", "bool", "true", is_fallback=True, note="Fallback in v0.4.3"),
}

# Exact MSL struct matching MetalRTXShaders.h (368 bytes) & MRTXPackManager.mm.
MRTX_FRAME_UNIFORMS_MSL = """struct MRTXFrameUniforms {
    float2 resolution;
    float2 invResolution;
    float renderScale;
    float frameTimeCounter;
    uint frameIndex;
    float nearPlane;
    float farPlane;
    float isReversedZ;
    float2 _pad0;
    float4 skyColor;
    float4 fogColor;
    float4x4 viewProj;
    float4x4 invViewProj;
    float4 cameraPosition;
    float4 sunDirection;
    float customParams[32];
};"""

# Exact fullscreen vertex shader matching MRTXPackManager.mm.
MRTX_FULLSCREEN_VS_MSL = """struct FullscreenOut {
    float4 position [[position]];
    float2 uv;
};

vertex FullscreenOut mrtx_fullscreen_vs(uint vid [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    FullscreenOut out;
    float2 p = positions[vid];
    out.position = float4(p, 0.0, 1.0);
    out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}"""

# GLSL 450 std140 mirror of MRTXFrameUniforms (368 bytes).
# customParamsVec[8] (8 * 16B = 128B) maps 1:1 to MSL float customParams[32] (128B).
MRTX_FRAME_UNIFORMS_GLSL = """layout(std140, set = 0, binding = 0) uniform MRTXFrameUniforms {
    vec2 resolution;
    vec2 invResolution;
    float renderScale;
    float frameTimeCounter;
    uint frameIndex;
    float nearPlane;
    float farPlane;
    float isReversedZ;
    vec2 _pad0;
    vec4 skyColor;
    vec4 fogColor;
    mat4 viewProj;
    mat4 invViewProj;
    vec4 cameraPosition;
    vec4 sunDirection;
    vec4 customParamsVec[8];
} mrtx_u;"""

# Desktop-only MSL tokens forbidden for iOS/iPadOS Apple Silicon packs.
FORBIDDEN_MSL_PATTERNS: tuple[tuple[str, str], ...] = (
    (r"\bdepth2d_ms\b", "depth2d_ms is not supported for MetalRTX post-process passes"),
    (r"\btexture2d_ms\b", "texture2d_ms is not supported for MetalRTX post-process passes"),
    (r"\bimageblock\b", "imageblock is not supported in standard MRTXPackManager fragment passes"),
    (r"\braytracing::", "raytracing:: constructs are unavailable in MetalRTX v0.4.3 / A13-A16"),
    (r"\bdepth2d_ms_array\b", "depth2d_ms_array is not supported on MetalRTX post-process passes"),
)

# Unresolved GLSL compatibility leftovers forbidden in final MSL output.
FORBIDDEN_GLSL_LEFTOVERS: tuple[tuple[str, str], ...] = (
    (r"\bgl_FragData\b", "Unresolved GLSL gl_FragData"),
    (r"\bgl_FragColor\b", "Unresolved GLSL gl_FragColor"),
    (r"\bgl_TexCoord\b", "Unresolved GLSL gl_TexCoord"),
    (r"\btexture2D\s*\(", "Unresolved GLSL texture2D()"),
    (r"\btexture2DLod\s*\(", "Unresolved GLSL texture2DLod()"),
    (r"\btexture2DGradARB\s*\(", "Unresolved GLSL texture2DGradARB()"),
    (r"\bvarying\s+", "Unresolved GLSL varying declaration"),
    (r"\battribute\s+", "Unresolved GLSL attribute declaration"),
    (r"\buniform\s+sampler2D\b", "Unresolved GLSL uniform sampler2D"),
)
