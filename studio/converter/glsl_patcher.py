"""Lossless Iris/OptiFine GLSL compatibility (120/130/150/330) -> Vulkan GLSL 450 patcher."""

from __future__ import annotations

from dataclasses import dataclass, field
import re

from .contract import (
    ALL_KNOWN_SAMPLERS,
    BUFFER_ALIASES,
    CUTOUT_DISCARD_CONSTANT_ID,
    DEFAULT_RUNTIME_TARGET,
    GEOM_ATLAS_TEXTURE_SLOT,
    GEOM_LIGHTMAP_TEXTURE_SLOT,
    IRIS_UNIFORM_MAP,
    IRIS_UNIFORM_MAP_V08,
    MAX_METAL_COLOR_ATTACHMENTS,
    MRTX_EXTENDED_UNIFORMS_GLSL,
    MRTX_FRAME_UNIFORMS_GLSL,
    MRTX_RENDERCHUNK_VGLOBAL_GLSL,
    MRTX_SHADOW_UNIFORMS_GLSL,
    OPTIFINE_DEFAULT_CONSTANTS,
    RUNTIME_TEXTURES,
    SHADOW_TRIGGER_SAMPLERS,
    SHADOW_TRIGGER_UNIFORMS,
    VERT_EXTENDED_UNIFORMS_BUFFER_SLOT,
    VERT_FRAME_UNIFORMS_BUFFER_SLOT,
    VERT_SHADOW_UNIFORMS_BUFFER_SLOT,
)
from .properties_parser import ManifestOption
from .vsh_lifter import lift_vsh_varyings
from .renderchunk import TRIANGLE_INPUTS
from .contract import UniformMapping


_RENDER_STAGES = (
    "NONE SKY SUNSET CUSTOM_SKY SUN MOON STARS VOID TERRAIN_SOLID TERRAIN_CUTOUT_MIPPED "
    "TERRAIN_CUTOUT ENTITIES BLOCK_ENTITIES DESTROY OUTLINE DEBUG HAND_SOLID "
    "TERRAIN_TRANSLUCENT TRIPWIRE PARTICLES CLOUDS RAIN_SNOW WORLD_BORDER HAND_TRANSLUCENT"
).split()
_STAGE_DEFINES = "\n".join(
    f"#ifndef MC_RENDER_STAGE_{name}\n#define MC_RENDER_STAGE_{name} {n}\n#endif"
    for n, name in enumerate(_RENDER_STAGES)
)


def _property_globals(mapping, bindings, options):
    """Let the GLSL compiler resolve locals that shadow a property uniform.

    A non-const global initializer reads the live UBO for each invocation.
    It also works inside functions, macros and parameter lists with the same
    name, where textual expansion would replace a declaration or its uses.
    """
    declarations = []
    for name in sorted(mapping.keys() & (bindings or {}).keys()):
        expr, _ = _replace_identifier_map(mapping.pop(name), options)
        declarations.append(f"{bindings[name].glsl_type} {name} = {expr};\n")
    return "".join(declarations)

_MRTX_SHADOW2D_HELPER_GLSL = """vec4 _mrtx_shadow2D(sampler2D _s, vec3 _c, bool _filter) {
    if (_c.x < 0.0 || _c.x > 1.0 || _c.y < 0.0 || _c.y > 1.0 || _c.z <= 0.0 || _c.z >= 1.0) return vec4(1.0);
    // R32 is a software comparison sampler. Filter visibility, never depth.
    ivec2 size = textureSize(_s, 0);
    ivec2 hi = size - 1;
    vec2 p = _c.xy * vec2(size) - 0.5;
    vec2 border = min(_c.xy, 1.0 - _c.xy) * vec2(size);
    float coverage = smoothstep(0.5, 3.0, min(border.x, border.y));
    if (!_filter) {
        float d = texelFetch(_s, clamp(ivec2(floor(p + 0.5)), ivec2(0), hi), 0).r;
        return vec4(vec3(mix(1.0, step(_c.z, d), coverage)), 1.0);
    }
    ivec2 a = clamp(ivec2(floor(p)), ivec2(0), hi);
    ivec2 b = clamp(ivec2(floor(p)) + 1, ivec2(0), hi);
    vec4 v = step(vec4(_c.z), vec4(texelFetch(_s, a, 0).r, texelFetch(_s, ivec2(b.x, a.y), 0).r,
                                  texelFetch(_s, ivec2(a.x, b.y), 0).r, texelFetch(_s, b, 0).r));
    vec2 f = fract(p);
    return vec4(vec3(mix(1.0, mix(mix(v.x, v.y, f.x), mix(v.z, v.w, f.x), f.y), coverage)), 1.0);
}"""

_CORE_IN_450_EXTENSIONS = {
    "GL_ARB_explicit_attrib_location",
    "GL_ARB_explicit_uniform_location",
    "GL_ARB_shader_texture_lod",
    "GL_EXT_shader_texture_lod",
    "GL_EXT_gpu_shader4",
    "GL_ARB_texture_gather",
    "GL_ARB_shading_language_420pack",
    "GL_ARB_uniform_buffer_object",
    "GL_ARB_separate_shader_objects",
    "GL_ARB_derivative_control",
    "GL_ARB_gpu_shader5",
    "GL_OES_standard_derivatives",
    "GL_ARB_texture_query_lod",
}

_UNSUPPORTED_EXTENSIONS = {
    "GL_NV_ray_tracing": "Hardware ray tracing extension is unavailable on MetalRTX v0.4.3 (A13-A16).",
    "GL_EXT_ray_tracing": "Hardware ray tracing extension is unavailable on MetalRTX v0.4.3 (A13-A16).",
    "GL_ARB_bindless_texture": "Bindless textures are not supported by MRTXPackManager.",
    "GL_ARB_shader_image_load_store": "Image load/store requires ShaderWrite compute/storage support deferred to v0.5.",
    "GL_EXT_shader_image_load_store": "Image load/store requires ShaderWrite compute/storage support deferred to v0.5.",
    "GL_ARB_compute_shader": "Compute shader features are deferred to MetalRTX v0.5.",
    "GL_ARB_tessellation_shader": "Tessellation shaders are not supported in fullscreen post-process passes.",
    "GL_ARB_geometry_shader4": "Geometry shaders are not supported on Apple Silicon Metal.",
    "GL_EXT_geometry_shader4": "Geometry shaders are not supported on Apple Silicon Metal.",
}

_DRAWBUFFERS_RE = re.compile(r"/\*\s*DRAWBUFFERS\s*:\s*([0-9A-Fa-f]+)\s*\*/")
_RENDERTARGETS_RE = re.compile(r"/\*\s*RENDERTARGETS\s*:\s*([0-9,\s]+)\s*\*/")
_VERSION_LINE_RE = re.compile(r"^[ \t]*#[ \t]*version[ \t]+(\d+)(?:[ \t]+(\w+))?.*$", re.MULTILINE)
_EXT_LINE_RE = re.compile(r"^[ \t]*#[ \t]*extension[ \t]+([A-Za-z0-9_]+)[ \t]*:[ \t]*(\w+).*$")
_UNIFORM_DECL_RE = re.compile(
    r"^[ \t]*(?:layout[ \t]*\([^)]*\)[ \t]*)?uniform[ \t]+(?:lowp|mediump|highp)?[ \t]*"
    r"([A-Za-z0-9_]+)[ \t]+([^;]+);[ \t]*(?://.*|/\*.*\*/[ \t]*)?$"
)
_SAMPLER_TYPE_RE = re.compile(r"^(?:[iu]?sampler(?:1D|2D|3D|Cube|2DRect|2DArray)(?:Shadow|Array)?)$")
_UNBOUND_SAMPLER_LINE_RE = re.compile(
    r"^[ \t]*(?P<layout>layout[ \t]*\((?P<layout_body>[^)]*)\)[ \t]*)?uniform[ \t]+"
    r"(?:(?:lowp|mediump|highp)[ \t]+)?(?P<stype>[iu]?sampler(?:1D|2D|3D|Cube|2DRect|2DArray)(?:Shadow|Array)?)"
    r"[ \t]+(?P<names>[^;]+);[ \t]*(?P<tail>//.*|/\*.*\*/[ \t]*)?$"
)
_VARYING_DECL_RE = re.compile(
    r"^[ \t]*(?:(flat|smooth|noperspective|centroid)[ \t]+)?(?:varying|in)[ \t]+"
    r"(?:lowp|mediump|highp)?[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]+"
    r"([A-Za-z_][A-Za-z0-9_]*(?:[ \t]*,[ \t]*[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*;[ \t]*(?://.*)?$"
)
_CUSTOM_FALLBACK_VALUES: dict[str, str] = {
    "light_dir": "vec3(0.38, 0.80, 0.46)",
    "sun_dir": "vec3(0.38, 0.80, 0.46)",
    "view_light_dir": "vec3(0.38, 0.80, 0.46)",
    "view_sun_dir": "vec3(0.38, 0.80, 0.46)",
    "moon_dir": "vec3(-0.38, -0.80, -0.46)",
    "view_moon_dir": "vec3(-0.38, -0.80, -0.46)",
    "view_up_dir": "vec3(0.0, 1.0, 0.0)",
    "eye_skylight": "1.0",
    "eye_blocklight": "0.0",
    "time_noon": "1.0",
    "day_factor": "1.0",
    "daylight_cycle_enabled": "true",
    "moon_phase_brightness": "1.0",
    "world_age": "0.0",
    "world_age_changed": "false",
}
_GLSL_TYPE_KW = (
    r"(?:float|double|int|uint|bool|vec[234]|dvec[234]|ivec[234]|uvec[234]|bvec[234]|"
    r"mat[234]|mat2x[234]|mat3x[234]|mat4x[234])"
)
_COMPUTE_STORAGE_RE = re.compile(
    r"\b(?:imageLoad|imageStore|imageAtomic\w+|image2D|image3D|uimage2D|iimage2D|uimage3D|iimage3D|"
    r"atomicCounter\w*)\b|\blayout\s*\([^)]*std430[^)]*\)\s*buffer\b"
)
_DEFINE_LINE_RE = re.compile(
    r"^[ \t]*(?://[ \t]*)?#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)\b.*$"
)
_CONST_LINE_RE = re.compile(
    r"^[ \t]*const[ \t]+(float|int|bool)[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[^;]+;[ \t]*(?://.*)?$"
)
_CONST_FORMAT_DECL_RE = re.compile(
    r"^[ \t]*const[ \t]+(?:int|bool|float)[ \t]+(?:colortex\d+|gcolor|gdepth|gnormal|composite|shadow)"
    r"(?:Format|Clear|MipmapEnabled|Resolution|Distance|Interval).*$"
)
_CONST_SPECIAL_IRIS_RE = re.compile(
    r"^[ \t]*const[ \t]+(float|int|bool)[ \t]+(sunPathRotation|ambientOcclusionLevel|eyeBrightnessHalflife|"
    r"centerDepthHalflife|wetnessHalflife|drynessHalflife|shadowMapResolution|shadowDistance|"
    r"shadowDistanceRenderMul|shadowIntervalSize|shadowHPL|entityShadowDistanceMul|maxDrawBuffers|"
    r"noiseTextureResolution|voxelDistance|generateShadowMipmap|generateShadowColorMipmap|"
    r"shadowHardwareFiltering\d*|shadowtex\d+Mipmap|shadowcolor\d+Mipmap|"
    r"colortex\d+(?:Clear|MipmapEnabled)|gcolorClear|gdepthClear|gnormalClear|compositeClear|gaux[1-4]Clear)"
    r"[ \t]*=[ \t]*([^;\r\n]+);[ \t]*(?://.*)?$"
)

_DEPTH_SAMPLERS = {"depthtex0", "depthtex1", "depthtex2", "shadowtex0", "shadowtex1"}
_XYZW = ("x", "y", "z", "w")

_GEOM_SAMPLER_ALIASES: dict[str, str] = {
    "gtexture": "gtexture",
    "texture": "gtexture",
    "tex": "gtexture",
    "lightmap": "lightmap",
    "normals": "normals",
    "specular": "specular",
}

_MRTX_GEOM_HELPERS_GLSL = """vec3 _mrtx_geom_normal() {
    vec3 _rn = cross(dFdy(_mrtx_v_viewPos), dFdx(_mrtx_v_viewPos));
    float _l2 = dot(_rn, _rn);
    vec3 _n = (_l2 > 1e-12) ? (_rn * inversesqrt(_l2)) : vec3(0.0, 0.0, 1.0);
    if (dot(_n, -_mrtx_v_viewPos) < 0.0) _n = -_n;
    return _n;
}

vec4 _mrtx_geom_tangent() {
    vec3 _n = _mrtx_geom_normal();
    vec3 _dp1 = dFdx(_mrtx_v_viewPos);
    vec3 _dp2 = dFdy(_mrtx_v_viewPos);
    vec2 _duv1 = dFdx(_mrtx_v_uv0);
    vec2 _duv2 = dFdy(_mrtx_v_uv0);
    float _sign = _duv1.x*_duv2.y < _duv1.y*_duv2.x ? -1.0 : 1.0;
    vec3 _t = (_dp1 * _duv2.y - _dp2 * _duv1.y) * _sign;
    vec3 _b = (_dp2 * _duv1.x - _dp1 * _duv2.x) * _sign;
    _t = _t - _n * dot(_n, _t);
    float _l2 = dot(_t, _t);
    _t = (_l2 > 1e-20) ? (_t * inversesqrt(_l2))
                       : normalize(cross(abs(_n.y) < 0.99 ? vec3(0,1,0) : vec3(1,0,0), _n));
    return vec4(_t, dot(cross(_n, _t), _b) < 0.0 ? -1.0 : 1.0);
}"""

_MRTX_RIGID_INV_HELPER_GLSL = """mat4 _mrtx_rigid_inv(mat4 _m) {
    mat3 _rt = transpose(mat3(_m));
    vec3 _t = -(_rt * _m[3].xyz);
    return mat4(vec4(_rt[0], 0.0), vec4(_rt[1], 0.0), vec4(_rt[2], 0.0), vec4(_t, 1.0));
}"""

_MRTX_LIGHTMAP_TEX_MAT_GLSL = (
    "const mat4 _MRTX_LIGHTMAP_TEX_MAT = mat4("
    "vec4(1.0 / 256.0, 0.0, 0.0, 0.0), "
    "vec4(0.0, 1.0 / 256.0, 0.0, 0.0), "
    "vec4(0.0, 0.0, 1.0, 0.0), "
    "vec4(1.0 / 32.0, 1.0 / 32.0, 0.0, 1.0));"
)

_IRIS_VERT_INPUT_NAMES: frozenset[str] = frozenset({
    "vaPosition",
    "vaColor",
    "vaUV0",
    "vaUV1",
    "vaUV2",
    "vaNormal",
    "mc_Entity",
    "mc_midTexCoord",
    "at_tangent",
    "at_midBlock",
})

_IRIS_VERT_MAT_NAMES: frozenset[str] = frozenset({
    "modelViewMatrix",
    "modelViewMatrixInverse",
    "projectionMatrix",
    "projectionMatrixInverse",
    "normalMatrix",
    "textureMatrix",
    "chunkOffset",
})

_VERT_IN_DECL_RE = re.compile(
    r"^[ \t]*(?:layout[ \t]*\([^)]*\)[ \t]*)?(?:attribute|in)[ \t]+(?:lowp|mediump|highp)?[ \t]*"
    r"([A-Za-z_][A-Za-z0-9_]*)[ \t]+([^;]+);[ \t]*(?://.*|/\*.*\*/[ \t]*)?$"
)
_VERT_OUT_DECL_RE = re.compile(
    r"^[ \t]*(?:(flat|smooth|noperspective|centroid)[ \t]+)?(?:varying|out)[ \t]+"
    r"(?:lowp|mediump|highp)?[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]+"
    r"([A-Za-z_][A-Za-z0-9_]*(?:[ \t]*,[ \t]*[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*;[ \t]*(?://.*)?$"
)


@dataclass
class LinkedVarying:
    location: int
    qualifier: str  # "" | "flat" | "smooth" | "noperspective" | "centroid"
    glsl_type: str
    name: str


@dataclass
class VaryingLinkResult:
    internal_varyings: list[LinkedVarying]  # view position, UV, light and pulled face normal
    linked: list[LinkedVarying]             # loc >= 3 declared in VSH (matched to FSH where used)
    fsh_only: list[tuple[str, str]]         # (glsl_type, name) read by FSH but not written by VSH
    uses_gl_color: bool = False
    texcoord_indices: list[int] = field(default_factory=list)
    uses_fog_frag_coord: bool = False


@dataclass
class VertexPatchResult:
    pass_name: str
    glsl_source: str
    source_version: str
    vertex_layout: str
    uses_frame_uniforms: bool = True
    uses_extended_uniforms: bool = False
    uses_shadow_uniforms: bool = False
    uses_gl_projection: bool = False
    input_logical_names: list[str] = field(default_factory=list)
    input_manifest_names: list[str] = field(default_factory=list)
    input_is_depth_any: list[bool] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)


def _varying_location_slots(glsl_type: str) -> int:
    """Return number of Vulkan GLSL 450 attribute/varying location slots occupied by a type."""
    if glsl_type in ("mat2", "mat2x2", "mat2x3", "mat2x4"):
        return 2
    if glsl_type in ("mat3", "mat3x2", "mat3x3", "mat3x4"):
        return 3
    if glsl_type in ("mat4", "mat4x2", "mat4x3", "mat4x4"):
        return 4
    return 1


def _rewrite_macro_rhs_symbols(code: str, mapping: dict[str, str]) -> tuple[str, set[str]]:
    """Rewrite identifiers inside non-conditional `#define MACRO <rhs>` lines when mapped symbols are stripped."""
    if not mapping:
        return code, set()
    used: set[str] = set()
    keys_sorted = sorted(mapping.keys(), key=len, reverse=True)
    pat = re.compile(r"(?<![.\w])(" + "|".join(re.escape(k) for k in keys_sorted) + r")\b(?!\s*\()")
    def_re = re.compile(r"^([ \t]*#[ \t]*define[ \t]+)([A-Za-z_][A-Za-z0-9_]*)(\([^)]*\))?([ \t]+)(.+)$")
    out_lines: list[str] = []
    for line in code.split("\n"):
        dm = def_re.match(line)
        if not dm:
            out_lines.append(line)
            continue
        macro_name = dm.group(2)
        if macro_name in mapping:
            out_lines.append(line)
            continue
        rhs = dm.group(5)
        def _repl(m: re.Match[str]) -> str:
            nm = m.group(1)
            used.add(nm)
            return mapping[nm]
        rhs_new = _sub_outside_comments_and_strings(rhs, pat, _repl, skip_preprocessor=False)
        out_lines.append(f"{dm.group(1)}{macro_name}{dm.group(3) or ''}{dm.group(4)}{rhs_new}")
    return "\n".join(out_lines), used


def _neutralize_ubo_field_macros(code: str, mapping: dict[str, str]) -> str:
    """Comment out object-like `#define <name> ...` lines that would clobber `mrtx_{u,eu,shu}.<name>` fields.

    In GLSL, object-like macros expand even after `.`, so a pack pattern like
    `#define nightVision nightVisionWithAddedSupport` corrupts `mrtx_eu.nightVision` into
    `mrtx_eu.nightVisionWithAddedSupport`.
    """
    if not mapping:
        return code
    ubo_fields: set[str] = set()
    for expr in mapping.values():
        for m in re.finditer(r"\bmrtx_(?:u|eu|shu)\.([A-Za-z_][A-Za-z0-9_]*)\b", expr):
            ubo_fields.add(m.group(1))
    if not ubo_fields:
        return code
    def_re = re.compile(r"^([ \t]*#[ \t]*define[ \t]+)([A-Za-z_][A-Za-z0-9_]*)(?![A-Za-z0-9_(])(.*)$")
    out_lines: list[str] = []
    for line in code.split("\n"):
        dm = def_re.match(line)
        if dm and dm.group(2) in ubo_fields and re.search(rf"\bmrtx_(?:u|eu|shu)\.{re.escape(dm.group(2))}\b", code):
            out_lines.append(f"// [MRTX protected UBO field] {line.strip()}")
            continue
        out_lines.append(line)
    return "\n".join(out_lines)


_COND_VAR_DECL_RE = re.compile(
    rf"^[ \t]*(?:const[ \t]+|lowp[ \t]+|mediump[ \t]+|highp[ \t]+)?{_GLSL_TYPE_KW}[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*(?:=|;|\[)",
)


def _find_decl_bearing_option_macros(lines: list[str], option_names: set[str]) -> set[str]:
    """Identify option macros whose #ifdef/#ifndef/#if defined blocks declare globals or locals used after #endif."""
    if not option_names:
        return set()
    flagged: set[str] = set()
    ifdef_re = re.compile(r"^[ \t]*#[ \t]*(?:ifdef|ifndef)[ \t]+([A-Za-z_][A-Za-z0-9_]*)\b")
    if_def_re = re.compile(
        r"^[ \t]*#[ \t]*if[ \t]+!?[ \t]*defined[ \t]*\(?\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)?[ \t]*(?://.*)?$"
    )
    # Stack entries: (opt_sym_or_none, start_brace_depth, decl_names_in_block, start_line_idx)
    stack: list[tuple[str | None, int, set[str], int]] = []
    closed_blocks: list[tuple[str, set[str], int]] = []  # (opt_sym, decl_names, endif_line_idx)
    brace_d = 0
    for idx, line in enumerate(lines):
        m1 = ifdef_re.match(line)
        m2 = if_def_re.match(line)
        if m1 or m2:
            sym = (m1 or m2).group(1)
            stack.append((sym if sym in option_names else None, brace_d, set(), idx))
            continue
        if re.match(r"^[ \t]*#[ \t]*if\b", line):
            stack.append((None, brace_d, set(), idx))
            continue
        if re.match(r"^[ \t]*#[ \t]*endif\b", line):
            if stack:
                sym, start_bd, decls, _start_idx = stack.pop()
                if sym is not None and decls:
                    if start_bd == 0:
                        flagged.add(sym)
                    else:
                        closed_blocks.append((sym, decls, idx))
            continue
        if re.match(r"^[ \t]*#[ \t]*(?:else|elif)\b", line):
            continue
        if line.lstrip().startswith("#"):
            continue
        co = _strip_comments_keep_newlines(line)
        if stack:
            dm = _COND_VAR_DECL_RE.match(co)
            if dm:
                vname = dm.group(1)
                for _sym, start_bd, decls, _sidx in stack:
                    if brace_d == start_bd:
                        decls.add(vname)
        brace_d = max(0, brace_d + co.count("{") - co.count("}"))

    if closed_blocks:
        stripped_lines = [_strip_comments_keep_newlines(ln) for ln in lines]
        for sym, decls, endif_idx in closed_blocks:
            if sym in flagged:
                continue
            after_text = "\n".join(stripped_lines[endif_idx + 1 :])
            if any(re.search(rf"(?<![.\w]){re.escape(vn)}\b", after_text) for vn in decls):
                flagged.add(sym)
    return flagged


def _merge_qualifiers(q1: str, q2: str) -> str:
    if "flat" in (q1, q2):
        return "flat"
    if "noperspective" in (q1, q2):
        return "noperspective"
    return q1 or q2


def _scan_stage_varyings(src: str, pattern: re.Pattern[str]) -> dict[str, tuple[str, str]]:
    """Scan top-level varying/in/out declarations (ignoring comments and brace-depth > 0)."""
    out: dict[str, tuple[str, str]] = {}
    clean = _strip_comments_keep_newlines(src)
    brace_d = 0
    for line in clean.split("\n"):
        if brace_d == 0 and not line.lstrip().startswith("#"):
            m = pattern.match(line)
            if m:
                qual = m.group(1) or ""
                vtype = m.group(2)
                for rn in m.group(3).split(","):
                    vn = rn.strip()
                    if vn and not vn.startswith("gl_"):
                        out[vn] = (qual, vtype)
        brace_d = max(0, brace_d + line.count("{") - line.count("}"))
    return out


def link_varying_interface(vsh_expanded: str, fsh_expanded: str) -> VaryingLinkResult:
    """Link VSH out/varying declarations to FSH in/varying declarations with deterministic locations."""
    vsh_vars = _scan_stage_varyings(vsh_expanded, _VERT_OUT_DECL_RE)
    fsh_vars = _scan_stage_varyings(fsh_expanded, _VARYING_DECL_RE)
    vsh_clean = _strip_comments_keep_newlines(vsh_expanded)
    fsh_clean = _strip_comments_keep_newlines(fsh_expanded)

    internal = [
        LinkedVarying(0, "", "vec3", "_mrtx_v_viewPos"),
        LinkedVarying(1, "", "vec2", "_mrtx_v_uv0"),
        LinkedVarying(2, "", "vec2", "_mrtx_v_lmUV"),
        LinkedVarying(3, "flat", "vec3", "_mrtx_v_face"),
    ]
    next_loc = 4
    linked: list[LinkedVarying] = []
    fsh_only: list[tuple[str, str]] = []

    uses_gl_color = bool(re.search(r"\bgl_FrontColor\b", vsh_clean) or re.search(r"\bgl_Color\b", fsh_clean))
    if uses_gl_color:
        linked.append(LinkedVarying(next_loc, "", "vec4", "_mrtx_gl_Color"))
        next_loc += 1

    tc_indices = sorted(
        {
            int(m.group(1))
            for m in re.finditer(r"\bgl_TexCoord\s*\[\s*(\d+)\s*\]", vsh_clean + "\n" + fsh_clean)
            if 0 <= int(m.group(1)) <= 7
        }
    )
    for ti in tc_indices:
        linked.append(LinkedVarying(next_loc, "", "vec4", f"_mrtx_gl_TexCoord_{ti}"))
        next_loc += 1

    uses_fog_frag_coord = bool(
        re.search(r"\bgl_FogFragCoord\b", vsh_clean) or re.search(r"\bgl_FogFragCoord\b", fsh_clean)
    )
    if uses_fog_frag_coord:
        linked.append(LinkedVarying(next_loc, "", "float", "_mrtx_gl_FogFragCoord"))
        next_loc += 1

    for vname in sorted(vsh_vars.keys()):
        vq, vt = vsh_vars[vname]
        if vname in fsh_vars:
            fq, _ft = fsh_vars[vname]
            qual = _merge_qualifiers(vq, fq)
        else:
            qual = vq
        linked.append(LinkedVarying(next_loc, qual, vt, vname))
        next_loc += _varying_location_slots(vt)

    for fname in sorted(fsh_vars.keys()):
        if fname not in vsh_vars:
            _fq, ft = fsh_vars[fname]
            fsh_only.append((ft, fname))

    return VaryingLinkResult(
        internal_varyings=internal,
        linked=linked,
        fsh_only=fsh_only,
        uses_gl_color=uses_gl_color,
        texcoord_indices=tc_indices,
        uses_fog_frag_coord=uses_fog_frag_coord,
    )


def _zero_for_attr_type(atype: str, name: str) -> str:
    if name == "mc_Entity":
        if atype == "vec2":
            return "vec2(-1.0, 0.0)"
        if atype == "vec3":
            return "vec3(-1.0, 0.0, 0.0)"
        if atype == "ivec2":
            return "ivec2(-1, 0)"
        if atype == "ivec4":
            return "ivec4(-1, 0, 0, 0)"
        if atype == "float":
            return "-1.0"
        return "vec4(-1.0, 0.0, 0.0, 0.0)"
    if name == "at_tangent":
        return "vec4(1.0, 0.0, 0.0, 1.0)"
    if atype.startswith("ivec"):
        return f"{atype}(0)"
    if atype in ("int", "uint"):
        return "0" if atype == "int" else "0u"
    return f"{atype}(0.0)"


def patch_vertex_pass(
    pass_name: str,
    expanded_source: str,
    option_by_glsl: dict[str, ManifestOption],
    varying_link: VaryingLinkResult,
    *,
    pass_stage: str = "gbuffers",
    vertex_layout: str = "renderchunk",
    pack_constants: dict[str, tuple[str, str]] | None = None,
    property_bindings: dict[str, UniformMapping] | None = None,
) -> VertexPatchResult:
    """Patch an Iris/OptiFine vertex shader (.vsh) onto the Bedrock 26.70 RenderChunk bridge."""
    active_uniform_map = {**IRIS_UNIFORM_MAP_V08, **(property_bindings or {})}
    warnings: list[str] = []
    errors: list[str] = []
    raw_src = expanded_source.replace("\r\n", "\n").replace("\r", "\n")
    vm = _VERSION_LINE_RE.search(raw_src)
    source_version = f"{vm.group(1)} {vm.group(2) or ''}".strip() if vm else "unspecified"
    is_shadow = pass_stage == "shadow"

    custom_attr_types: dict[str, str] = {}
    declared_vert_samplers: dict[str, str] = {}
    declared_vert_custom_samplers: set[str] = set()
    declared_uniform_names: set[str] = set()
    custom_uniform_fallbacks: list[tuple[str, str, str]] = []
    seen_option_defs: set[str] = set()
    pass_optifine_consts: dict[str, tuple[str, str]] = {}
    top_level_option_macros: set[str] = set()

    body_lines = raw_src.split("\n")
    top_level_option_macros.update(_find_decl_bearing_option_macros(body_lines, set(option_by_glsl.keys())))
    brace_d = 0
    for ln in body_lines:
        st = ln.strip()
        if st.startswith("#") and re.match(r"^#[ \t]*(?:if|ifdef|ifndef|elif)\b", st) and brace_d == 0:
            for opt_name in option_by_glsl:
                if re.search(rf"\b{re.escape(opt_name)}\b", st):
                    top_level_option_macros.add(opt_name)
        else:
            co = _strip_comments_keep_newlines(ln)
            brace_d = max(0, brace_d + co.count("{") - co.count("}"))

    # Also keep option macros referenced in macro RHS lines that themselves feed #if directives.
    _macro_def_re = re.compile(r"^[ \t]*#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]+(.+)$")
    _if_syms: set[str] = set()
    for ln in body_lines:
        st = ln.strip()
        if st.startswith("#") and re.match(r"^#[ \t]*(?:if|elif)\b", st):
            _if_syms.update(re.findall(r"\b[A-Za-z_][A-Za-z0-9_]*\b", st))
    for ln in body_lines:
        md = _macro_def_re.match(ln)
        if md and md.group(1) in _if_syms:
            for opt_name in option_by_glsl:
                if re.search(rf"\b{re.escape(opt_name)}\b", md.group(2)):
                    top_level_option_macros.add(opt_name)

    cleaned_lines: list[str] = []
    brace_d = 0
    for line in body_lines:
        if re.match(r"^[ \t]*#[ \t]*version\b", line):
            continue
        em = _EXT_LINE_RE.match(line)
        if em:
            ext_name = em.group(1)
            if ext_name in _CORE_IN_450_EXTENSIONS:
                continue
            if ext_name.startswith(("GL_ARB_", "GL_EXT_", "GL_OES_")):
                cleaned_lines.append(f"// [MRTX stripped extension] {line.strip()}")
                continue
        sm_const = _CONST_SPECIAL_IRIS_RE.match(line)
        if sm_const:
            ctype, cname, cval = sm_const.group(1), sm_const.group(2), sm_const.group(3).strip()
            if ctype == "float":
                cval = cval.rstrip("fF")
            if cname not in option_by_glsl:
                pass_optifine_consts[cname] = (ctype, cval)
            cleaned_lines.append(f"// [MRTX meta] {line.strip()}")
            continue
        if _CONST_FORMAT_DECL_RE.match(line):
            cleaned_lines.append(f"// [MRTX meta] {line.strip()}")
            continue
        dm = _DEFINE_LINE_RE.match(line)
        if dm:
            sym = dm.group(1)
            if sym in option_by_glsl and sym not in top_level_option_macros:
                seen_option_defs.add(sym)
                continue
            cleaned_lines.append(line)
            continue
        cm = _CONST_LINE_RE.match(line)
        if cm and cm.group(2) in option_by_glsl:
            seen_option_defs.add(cm.group(2))
            continue

        if brace_d == 0 and not line.lstrip().startswith("#"):
            # Strip ALL top-level attribute / in declarations (bridging Iris/OptiFine inputs and
            # defaulting unknown pack attributes like blockEntityId to typed const zero).
            im = _VERT_IN_DECL_RE.match(line)
            if im:
                atype = im.group(1)
                names = [
                    re.sub(r"\[[^\]]*\]", "", n.strip().split("=")[0].strip())
                    for n in im.group(2).split(",")
                ]
                names = [n for n in names if n]
                for nm in names:
                    custom_attr_types[nm] = atype
                cleaned_lines.append(f"// [MRTX vertex input bridged] {line.strip()}")
                continue

            # Strip out / varying declarations (re-emitted cleanly via varying_link with matched locations).
            om = _VERT_OUT_DECL_RE.match(line)
            if om:
                names = [n.strip() for n in om.group(3).split(",") if n.strip()]
                if names and all(not n.startswith("gl_") for n in names):
                    cleaned_lines.append(f"// [MRTX linked out] {line.strip()}")
                    continue

            # Strip uniform declarations for Iris matrices/built-ins & map custom uniforms.
            um = _UNIFORM_DECL_RE.match(line)
            if um:
                utype = um.group(1)
                names_clean = re.sub(r"/\*.*?\*/", "", um.group(2))
                names = [
                    re.sub(r"\[[^\]]*\]", "", n.strip().split("=")[0].strip())
                    for n in names_clean.split(",")
                ]
                names = [n for n in names if n]
                if _SAMPLER_TYPE_RE.match(utype):
                    for uname in names:
                        if uname in _GEOM_SAMPLER_ALIASES:
                            declared_vert_samplers[uname] = _GEOM_SAMPLER_ALIASES[uname]
                        elif uname in ALL_KNOWN_SAMPLERS or uname in BUFFER_ALIASES:
                            declared_vert_samplers[uname] = BUFFER_ALIASES.get(uname, uname)
                        else:
                            declared_vert_custom_samplers.add(uname)
                    cleaned_lines.append(f"// [MRTX vertex sampler bridged] {line.strip()}")
                    continue
                unmapped: list[str] = []
                for uname in names:
                    if uname in _IRIS_VERT_MAT_NAMES or uname in active_uniform_map:
                        declared_uniform_names.add(uname)
                    else:
                        unmapped.append(uname)
                if not unmapped:
                    cleaned_lines.append(f"// [MRTX bridged uniform] {line.strip()}")
                    continue
                for uname in unmapped:
                    custom_uniform_fallbacks.append((utype, uname, _default_for_uniform_type(utype, uname)))
                continue

        co = _strip_comments_keep_newlines(line)
        brace_d = max(0, brace_d + co.count("{") - co.count("}"))
        cleaned_lines.append(line)

    const_bool_options = {
        k: v for k, v in option_by_glsl.items() if v.binding == "constant" and v.opt_type == "bool" and k not in top_level_option_macros
    }
    cleaned_lines, converted_bool_opts = _convert_statement_level_ifdefs(cleaned_lines, const_bool_options, warnings)
    body = "\n".join(cleaned_lines)
    body, uses_shadow2d_cmp = _rewrite_compat_samplers(body, pack_constants, raw_src)
    body = _rename_reserved_sampler_params(body)

    # Detect whether pack uses GL-convention projection matrices for gl_Position.
    scan0 = _strip_comments_keep_newlines(body)
    uses_gl_proj_expr = bool(
        is_shadow
        or re.search(
            r"\b(?:projectionMatrix|gl_ProjectionMatrix|gl_ModelViewProjectionMatrix|gbufferProjection|shadowProjection)\b",
            scan0,
        )
    )
    uses_ftransform = bool(re.search(r"\bftransform\s*\(\s*\)", scan0))

    # Rewrite options.
    option_expr_map: dict[str, str] = {}
    spec_const_decls: list[str] = []
    enum_tag_defines: list[str] = []
    code_scan = _strip_comments_keep_newlines(body)
    for glsl_name, mo in option_by_glsl.items():
        if glsl_name in top_level_option_macros:
            continue
        is_ref = bool(re.search(rf"(?<![.\w]){re.escape(glsl_name)}\b", code_scan))
        is_conv = glsl_name in converted_bool_opts
        if not is_ref and not is_conv and glsl_name not in seen_option_defs:
            continue
        if mo.binding == "uniform":
            option_expr_map[glsl_name] = f"mrtx_u.customParamsVec[{mo.slot // 4}].{_XYZW[mo.slot % 4]}"
            if mo.opt_type == "int":
                option_expr_map[glsl_name] = f"int({option_expr_map[glsl_name]})"
        else:
            spec_name = f"MRTX_OPT_{mo.option_id.upper()}"
            if mo.opt_type == "bool":
                spec_const_decls.append(f"layout(constant_id = {mo.slot}) const bool {spec_name} = {'true' if mo.default_val else 'false'};")
            elif mo.opt_type == "int":
                spec_const_decls.append(f"layout(constant_id = {mo.slot}) const int {spec_name} = {int(mo.default_val)};")
            elif mo.opt_type == "float":
                spec_const_decls.append(f"layout(constant_id = {mo.slot}) const float {spec_name} = {repr(float(mo.default_val))};")
            else:
                spec_const_decls.append(f"layout(constant_id = {mo.slot}) const int {spec_name} = {int(mo.default_val)};")
                for eidx, eval_str in enumerate(mo.enum_values):
                    if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", eval_str):
                        enum_tag_defines.append(f"#define {eval_str} {eidx}")
            option_expr_map[glsl_name] = spec_name
    body, _ = _replace_identifier_map(body, option_expr_map)
    body, _ = _rewrite_macro_rhs_symbols(body, option_expr_map)

    # Rewrite gl_TexCoord[i] -> linked _mrtx_gl_TexCoord_i.
    for ti in varying_link.texcoord_indices:
        body = _sub_outside_comments_and_strings(
            body,
            re.compile(rf"\bgl_TexCoord\s*\[\s*{ti}\s*\]"),
            lambda _m, idx=ti: f"_mrtx_gl_TexCoord_{idx}",
            skip_preprocessor=True,
        )

    # Rewrite gl_TextureMatrix[0..1] BEFORE generic identifier pass.
    body = _sub_outside_comments_and_strings(
        body, re.compile(r"\bgl_TextureMatrix\s*\[\s*0\s*\]"), lambda _m: "mat4(1.0)", skip_preprocessor=True
    )
    need_lm_mat = bool(re.search(r"\bgl_TextureMatrix\s*\[\s*1\s*\]", _strip_comments_keep_newlines(body)))
    if need_lm_mat:
        body = _sub_outside_comments_and_strings(
            body, re.compile(r"\bgl_TextureMatrix\s*\[\s*1\s*\]"), lambda _m: "_MRTX_LIGHTMAP_TEX_MAT", skip_preprocessor=True
        )

    # Shadow stage uses shadowModelView/shadowProjection for camera/modelview/projection aliases.
    mv_expr = "mrtx_shu.shadowModelView" if is_shadow else "_mrtx_rc.u_modelView"
    mv_inv_expr = "mrtx_shu.shadowModelViewInverse" if is_shadow else "_mrtx_rigid_inv(_mrtx_rc.u_modelView)"
    proj_expr = "mrtx_shu.shadowProjection" if is_shadow else "mrtx_eu.gbufferProjection"
    proj_inv_expr = "mrtx_shu.shadowProjectionInverse" if is_shadow else "mrtx_eu.gbufferProjectionInverse"
    mvp_expr = f"({proj_expr} * {mv_expr})"
    # RenderChunk vertices are chunk-local. Receivers reconstruct camera-relative
    # world positions, so apply the same transform before the pack's distortion.
    position = ("(mrtx_eu.gbufferModelViewInverse * _mrtx_rc.u_modelView * vec4(a_position, 1.0))"
                if is_shadow else "vec4(a_position, 1.0)")

    if uses_ftransform:
        if is_shadow:
            ft_expr = f"({mvp_expr} * {position})"
        elif uses_gl_proj_expr:
            # Mixed case: keep clip Z in GL [-1, 1] until wrapper remaps once to Metal [0, 1].
            ft_expr = "_mrtx_metal_to_gl_clip(_mrtx_rc.u_modelViewProj * vec4(a_position, 1.0))"
        else:
            ft_expr = "(_mrtx_rc.u_modelViewProj * vec4(a_position, 1.0))"
        body = _sub_outside_comments_and_strings(
            body, re.compile(r"\bftransform\s*\(\s*\)"), lambda _m, e=ft_expr: e, skip_preprocessor=True
        )

    # Rewrite Iris + OptiFine vertex built-ins & matrices.
    actor_stream = pass_name.lower() == "gbuffers_entities" or is_shadow
    pull_triangles = actor_stream or bool(re.search(r"\b(?:vaNormal|gl_Normal|at_tangent|mc_midTexCoord)\b", _strip_comments_keep_newlines(body)))
    need_rigid_inv = False
    vert_map: dict[str, str] = {
        "vaPosition": f"{position}.xyz" if is_shadow else "a_position",
        "vaColor": "a_color0",
        "vaUV0": "_mrtx_dec_uv0",
        "vaUV1": "ivec2(0)",
        "vaUV2": "ivec2(round(_mrtx_dec_lm * 240.0))",
        "vaNormal": "_mrtx_face",
        "at_tangent": "_mrtx_tangent",
        "chunkOffset": "vec3(0.0)",
        "modelViewMatrix": mv_expr,
        "modelViewMatrixInverse": mv_inv_expr,
        "projectionMatrix": proj_expr,
        "projectionMatrixInverse": proj_inv_expr,
        "normalMatrix": f"mat3({mv_expr})",
        "textureMatrix": "mat4(1.0)",
        "gl_Vertex": position,
        "gl_Color": "a_color0",
        "gl_Normal": "_mrtx_face",
        "gl_MultiTexCoord0": "vec4(_mrtx_dec_uv0, 0.0, 1.0)",
        "gl_MultiTexCoord1": "vec4(_mrtx_dec_lm * 240.0, 0.0, 1.0)",
        "gl_MultiTexCoord2": "vec4(_mrtx_dec_lm * 240.0, 0.0, 1.0)",
        "gl_ModelViewMatrix": mv_expr,
        "gl_ModelViewMatrixInverse": mv_inv_expr,
        "gl_ProjectionMatrix": proj_expr,
        "gl_ProjectionMatrixInverse": proj_inv_expr,
        "gl_ModelViewProjectionMatrix": mvp_expr,
        "gl_NormalMatrix": f"mat3({mv_expr})",
        "gl_FrontColor": "_mrtx_gl_Color",
        "gl_FogFragCoord": "_mrtx_gl_FogFragCoord",
        "gl_ClipVertex": "_mrtx_gl_ClipVertex",
    }
    body, used_vert_syms = _replace_uniform_identifiers_safe(body, vert_map)
    if (not is_shadow) and ("modelViewMatrixInverse" in used_vert_syms or "gl_ModelViewMatrixInverse" in used_vert_syms):
        need_rigid_inv = True
    uses_clip_vertex = "gl_ClipVertex" in used_vert_syms

    # Rewrite declared Iris/OptiFine built-in uniforms (mrtx_eu / mrtx_shu / mrtx_u), including macro RHS.
    uniform_expr_map = {k: active_uniform_map[k].expr for k in declared_uniform_names if k in active_uniform_map}
    property_globals = _property_globals(uniform_expr_map, property_bindings, option_expr_map)
    body, _ = _replace_uniform_identifiers_safe(body, uniform_expr_map)
    body, _ = _rewrite_macro_rhs_symbols(body, uniform_expr_map)
    body = _neutralize_ubo_field_macros(body, uniform_expr_map)
    body = property_globals + body

    # Emit typed defaults for custom vertex attributes (mc_Entity, mc_midTexCoord, at_tangent,
    # at_midBlock, blockEntityId, etc.) stripped above. Never shadow linked out varyings
    # (e.g. shared #ifdef VERTEX_SHADER out / #ifdef FRAGMENT_SHADER in declarations).
    linked_varying_names = {lv.name for lv in varying_link.internal_varyings} | {lv.name for lv in varying_link.linked}
    attr_fallback_decls: list[str] = []
    entity_init = ""
    seen_attr_fb: set[str] = set()
    body_attr_scan = _strip_comments_keep_newlines(body)
    for aname in sorted(set(custom_attr_types.keys()) | {"mc_Entity", "mc_midTexCoord", "at_tangent", "at_midBlock"}):
        if aname == "at_tangent" and pull_triangles:
            continue
        if aname in _IRIS_VERT_INPUT_NAMES and aname not in ("mc_Entity", "mc_midTexCoord", "at_tangent", "at_midBlock"):
            continue
        if aname in ("a_color0", "a_position", "a_texcoord0", "a_texcoord1") or aname in seen_attr_fb:
            continue
        if aname in linked_varying_names:
            continue
        if aname in custom_attr_types or re.search(rf"\b{re.escape(aname)}\b", body_attr_scan):
            atype = custom_attr_types.get(aname, "vec4" if aname in ("mc_Entity", "at_tangent", "at_midBlock") else "vec2")
            if atype in _BUILTIN_VARYING_TYPES:
                seen_attr_fb.add(aname)
                if aname == "mc_midTexCoord" and pull_triangles and atype in ("vec2", "vec3", "vec4"):
                    attr_fallback_decls.append(f"#define mc_midTexCoord (vec4(_mrtx_midUV, 0.0, 1.0).{'xyzw'[:int(atype[-1])]})")
                elif aname == "mc_Entity" and vertex_layout == "renderchunk":
                    # Separate from the seven locked uniform blocks. Shadow and
                    # terrain consume exactly the same per-layer material.
                    attr_fallback_decls.extend([
                        "layout(std140, set=2, binding=8) uniform MRTXLayer { ivec4 entity; } _mrtx_layer;",
                        f"{atype} mc_Entity;",
                    ])
                    width = int(atype[-1]) if atype[-1] in "234" else 1
                    entity_init = f"    mc_Entity = {atype}(_mrtx_layer.entity.{'xyzw'[:width]});"
                else:
                    attr_fallback_decls.append(f"const {atype} {aname} = {_zero_for_attr_type(atype, aname)};")

    fallback_globals: list[str] = []
    seen_fb: set[str] = set()
    for utype, uname, expr in custom_uniform_fallbacks:
        if uname not in seen_fb and utype in _BUILTIN_VARYING_TYPES:
            seen_fb.add(uname)
            fallback_globals.append(f"const {utype} {uname} = {expr}; // fallback custom vertex uniform")

    # Rename ALL shader main() definitions -> _mrtx_user_main() (handles shared #ifdef VSH/#ifdef FSH files).
    main_re = re.compile(r"\bvoid\s+main\s*\(\s*(?:void)?\s*\)\s*\{")
    if main_re.search(body):
        body = main_re.sub("void _mrtx_user_main() {", body)
        # View-space clip Y is up. Post passes use Metal's top-left origin and a
        # mirrored projection. Reflect just the subpixel displacement, once.
        body = re.sub(
            r"\bgl_Position\.xy\s*=\s*(\w*jitter\w*)\s*\(\s*gl_Position\.xy\s*,\s*gl_Position\.w\s*\)\s*;",
            r"{ vec2 baseXY = gl_Position.xy; vec2 deltaXY = \1(baseXY, gl_Position.w) - baseXY; "
            r"gl_Position.xy = baseXY + deltaXY * vec2(1.0,-1.0); }", body, flags=re.I)
        wrapper_lines = [
            "",
            "void main() {",
            *(["    if (!_mrtx_load_triangle()) { gl_Position = vec4(0,0,2,1); return; }"] if pull_triangles else []),
            *([entity_init] if entity_init else []),
            "    _mrtx_dec_uv0 = vec2(uvec2(round(a_texcoord0 * 65535.0)) & uvec2(32767u)) / 32768.0;",
            "    vec2 _mrtx_lm = round(a_texcoord1 * 65535.0);",
            "    _mrtx_lm /= 15.0;" if pull_triangles else
            "    _mrtx_lm /= max(_mrtx_lm.x, _mrtx_lm.y) <= 15.0 ? 15.0 : (max(_mrtx_lm.x, _mrtx_lm.y) <= 240.0 ? 240.0 : 65535.0);",
            "    _mrtx_dec_lm = clamp(_mrtx_lm, vec2(0.0), vec2(1.0));",
            *(["    if (_mrtx_pose_count() != 0u) { _mrtx_dec_uv0 = a_texcoord0; _mrtx_dec_lm = a_texcoord1; }"] if actor_stream else []),
            "    _mrtx_v_viewPos = (_mrtx_rc.u_modelView * vec4(a_position, 1.0)).xyz;",
            "    _mrtx_v_uv0 = _mrtx_dec_uv0;",
            "    _mrtx_v_lmUV = _mrtx_dec_lm;",
            ("    _mrtx_v_face = mat3(_mrtx_rc.u_modelView) * _mrtx_face;"
             if pull_triangles else "    _mrtx_v_face = vec3(0.0);"),
            "    _mrtx_user_main();",
        ]
        if is_shadow:
            # GL shadow UV = clip.xy * .5 + .5, with no fullscreen UV inversion.
            wrapper_lines.append("    gl_Position.y = -gl_Position.y;")
        if uses_gl_proj_expr:
            wrapper_lines.append("    gl_Position.z = 0.5 * (gl_Position.z + gl_Position.w);")
        wrapper_lines.append("}")
        body = body.rstrip() + "\n" + "\n".join(wrapper_lines) + "\n"
    else:
        errors.append(f"Vertex pass '{pass_name}' has no void main() entry point.")

    # Inject referenced OptiFine directive constants.
    merged_consts: dict[str, tuple[str, str]] = {}
    merged_consts.update(OPTIFINE_DEFAULT_CONSTANTS)
    if pack_constants:
        merged_consts.update(pack_constants)
    merged_consts.update(pass_optifine_consts)
    scan_c = _strip_comments_keep_newlines(body)
    optifine_const_decls = [
        f"const {ct} {cn} = {cv};"
        for cn, (ct, cv) in merged_consts.items()
        if cn not in option_by_glsl and cn not in seen_fb and re.search(rf"(?<![.\w]){re.escape(cn)}\b", scan_c)
    ]

    # Bind referenced vertex-stage samplers (e.g. noisetex for water/cloud/foliage animation).
    vert_tex_decls: list[str] = []
    vert_input_logical: list[str] = []
    vert_input_manifest: list[str] = []
    vert_input_depth_any: list[bool] = []
    vert_sampler_map: dict[str, str] = {}
    vs_scan = _strip_comments_keep_newlines(body)
    vert_canon_order = [
        "noisetex",
        "lightmap",
        "gtexture",
        "normals",
        "specular",
        *(f"colortex{i}" for i in range(16)),
        "depthtex0",
        "depthtex1",
        "depthtex2",
        "shadowtex0",
        "shadowtex1",
        "shadowcolor0",
        "shadowcolor1",
    ]
    used_vert_orig_to_canon: dict[str, str] = {}
    for orig, canon in declared_vert_samplers.items():
        if re.search(rf"(?<![.\w]){re.escape(orig)}\b(?!\s*\()", vs_scan):
            used_vert_orig_to_canon[orig] = canon
    used_vert_canons = set(used_vert_orig_to_canon.values())
    ordered_vert_canons = [c for c in vert_canon_order if c in used_vert_canons]
    ordered_vert_canons.extend(sorted(c for c in used_vert_canons if c not in ordered_vert_canons))
    for tex_slot, canon in enumerate(ordered_vert_canons):
        tex_var = f"_mrtx_vtex_{canon}"
        vert_tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")
        vert_input_logical.append(canon)
        vert_input_manifest.append(canon)
        vert_input_depth_any.append(canon in _DEPTH_SAMPLERS)
        for orig, oc in used_vert_orig_to_canon.items():
            if oc == canon:
                vert_sampler_map[orig] = tex_var
    for cname in sorted(declared_vert_custom_samplers):
        if not re.search(rf"(?<![.\w]){re.escape(cname)}\b(?!\s*\()", vs_scan):
            continue
        tex_slot = len(vert_input_logical)
        tex_var = f"_mrtx_vtex_custom_{cname}"
        vert_tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")
        vert_input_logical.append(f"custom_{cname}")
        vert_input_manifest.append("colortex0")
        vert_input_depth_any.append(False)
        vert_sampler_map[cname] = tex_var
    if vert_sampler_map:
        body = _replace_sampler_map(body, vert_sampler_map)
    if "_mrtx_vtex_noisetex" in body:
        body, _ = _wrap_noisetex_repeat_coords(body, "_mrtx_vtex_noisetex")

    uses_eu = actor_stream or "mrtx_eu." in body
    uses_shu = "mrtx_shu." in body
    body = _strip_const_for_dynamic_exprs(body)

    # Emit vertex UBOs at non-colliding bindings 0 (Bedrock _Global), 2 (Frame), 3 (Ext), 4 (Shadow).
    fu_vert_glsl = MRTX_FRAME_UNIFORMS_GLSL.replace("binding = 0)", f"binding = {VERT_FRAME_UNIFORMS_BUFFER_SLOT})")
    eu_vert_glsl = MRTX_EXTENDED_UNIFORMS_GLSL.replace("binding = 1)", f"binding = {VERT_EXTENDED_UNIFORMS_BUFFER_SLOT})")
    shu_vert_glsl = MRTX_SHADOW_UNIFORMS_GLSL.replace("binding = 2)", f"binding = {VERT_SHADOW_UNIFORMS_BUFFER_SLOT})")

    header_parts: list[str] = [
        "#version 450",
        _STAGE_DEFINES,
        f"// Patched by MetalRTX Studio (vertex pass: {pass_name}, stage: {pass_stage}, source GLSL: {source_version}, target: universal)",
        "#ifndef MC_VERSION",
        "#define MC_VERSION 12104",
        "#endif",
        "#ifndef MC_GL_VERSION",
        "#define MC_GL_VERSION 410",
        "#endif",
        "#ifndef MC_GLSL_VERSION",
        "#define MC_GLSL_VERSION 410",
        "#endif",
        "#ifndef IS_IRIS",
        "#define IS_IRIS 1",
        "#endif",
        "",
        MRTX_RENDERCHUNK_VGLOBAL_GLSL,
        "",
        fu_vert_glsl,
    ]
    if uses_eu:
        header_parts.extend(["", eu_vert_glsl])
    if uses_shu:
        header_parts.extend(["", shu_vert_glsl])

    # Verified Standard Bedrock 26.70 RenderChunk attributes (stride 20, bufferIndex 1).
    if pull_triangles:
        header_parts.insert(1, "#extension GL_EXT_shader_16bit_storage : require")
    if actor_stream:
        header_parts.append("#define MRTX_ACTOR_STREAM 1")
    header_parts.extend([TRIANGLE_INPUTS] if pull_triangles else [
        "",
        "layout(location = 0) in vec4 a_color0;",
        "layout(location = 1) in vec3 a_position;",
        "layout(location = 2) in vec2 a_texcoord0;",
        "layout(location = 3) in vec2 a_texcoord1;",
        "",
    ])
    for lv in varying_link.internal_varyings:
        q = f"{lv.qualifier} " if lv.qualifier else ""
        header_parts.append(f"layout(location = {lv.location}) {q}out {lv.glsl_type} {lv.name};")
    for lv in varying_link.linked:
        q = f"{lv.qualifier} " if lv.qualifier else ""
        header_parts.append(f"layout(location = {lv.location}) {q}out {lv.glsl_type} {lv.name};")

    header_parts.extend([
        "",
        "vec2 _mrtx_dec_uv0 = vec2(0.0);",
        "vec2 _mrtx_dec_lm = vec2(0.0);",
    ])
    if uses_clip_vertex:
        header_parts.append("vec4 _mrtx_gl_ClipVertex = vec4(0.0);")
    if need_lm_mat:
        header_parts.append(_MRTX_LIGHTMAP_TEX_MAT_GLSL)
    if need_rigid_inv:
        header_parts.extend(["", _MRTX_RIGID_INV_HELPER_GLSL])
    if vert_tex_decls:
        header_parts.extend(["", *vert_tex_decls])
    if uses_shadow2d_cmp:
        header_parts.extend(["", _MRTX_SHADOW2D_HELPER_GLSL])
    if uses_ftransform and uses_gl_proj_expr and not is_shadow:
        header_parts.extend([
            "",
            "vec4 _mrtx_metal_to_gl_clip(vec4 _c) { return vec4(_c.x, _c.y, 2.0 * _c.z - _c.w, _c.w); }",
        ])
    if spec_const_decls:
        header_parts.extend(["", *spec_const_decls])
    if enum_tag_defines:
        header_parts.extend(["", *dict.fromkeys(enum_tag_defines)])
    if attr_fallback_decls:
        header_parts.extend(["", *attr_fallback_decls])
    if optifine_const_decls:
        header_parts.extend(["", *optifine_const_decls])
    if fallback_globals:
        header_parts.extend(["", *fallback_globals])

    return VertexPatchResult(
        pass_name=pass_name,
        glsl_source="\n".join(header_parts) + "\n\n" + body.strip() + "\n",
        source_version=source_version,
        vertex_layout=vertex_layout,
        uses_frame_uniforms=True,
        uses_extended_uniforms=uses_eu,
        uses_shadow_uniforms=uses_shu,
        uses_gl_projection=uses_gl_proj_expr,
        input_logical_names=vert_input_logical,
        input_manifest_names=vert_input_manifest,
        input_is_depth_any=vert_input_depth_any,
        warnings=warnings,
        errors=errors,
    )


@dataclass
class PatchResult:
    pass_name: str
    glsl_source: str
    source_version: str
    drawbuffers: list[int]
    input_logical_names: list[str]  # logical names (colortex0, depthtex0, ...)
    input_manifest_names: list[str]  # resolved manifest names (may point to earlier pass output)
    input_is_depth0: list[bool]  # True where MSL binding must be depth2d<float>
    input_is_depth_any: list[bool]  # True where nearest sampler should be used
    output_targets: list[str]  # e.g. ["colortex0"]
    used_uniform_options: list[str]
    used_constant_options: list[ManifestOption]
    used_fallback_uniforms: list[str]
    unsupported_extensions: list[str]
    compatibility_tags: list[str] = field(default_factory=list)
    sampler3d_names: list[str] = field(default_factory=list)
    uses_extended_uniforms: bool = False
    uses_shadow_uniforms: bool = False
    vsh_varyings_lifted: list[str] = field(default_factory=list)
    is_compute_deferred: bool = False
    warnings: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)


def _strip_comments_keep_newlines(src: str) -> str:
    def repl(m: re.Match[str]) -> str:
        text = m.group(0)
        if text.startswith("/*"):
            return "".join("\n" if ch == "\n" else " " for ch in text)
        return " " * len(text)

    return re.sub(r"//.*?$|/\*.*?\*/", repl, src, flags=re.MULTILINE | re.DOTALL)


def _eval_simple_if_expr(expr: str, mc_version: int) -> bool | None:
    """Evaluate simple preprocessor guards (#if 0/1, #if true/false, MC_VERSION cmp)."""
    cleaned = expr.strip()
    if cleaned in ("0", "false", "FALSE"):
        return False
    if cleaned in ("1", "true", "TRUE"):
        return True
    if "&&" in cleaned or "||" in cleaned:
        return None
    m_mc = re.fullmatch(r"\(?\s*MC_VERSION\s*(>=|<=|>|<|==|!=)\s*(\d+)\s*\)?", cleaned)
    if not m_mc:
        return None
    op, rhs = m_mc.group(1), int(m_mc.group(2))
    ops = {
        ">=": lambda a, b: a >= b,
        "<=": lambda a, b: a <= b,
        ">": lambda a, b: a > b,
        "<": lambda a, b: a < b,
        "==": lambda a, b: a == b,
        "!=": lambda a, b: a != b,
    }
    return ops[op](mc_version, rhs)


def _parse_drawbuffers_all(raw_src: str, *, mc_version: int = 12104) -> list[int]:
    """Parse /* DRAWBUFFERS:... */ and /* RENDERTARGETS:... */ across #if branches.

    Skips //-commented lines and provably inactive #if 0 / MC_VERSION branches,
    then returns the most complete deduplicated target list (preferring
    RENDERTARGETS over DRAWBUFFERS and later directives on equal length).
    """
    # Stack entries: (state: True | False | None, branch_taken: bool, is_evaluable: bool)
    stack: list[tuple[bool | None, bool, bool]] = []
    candidates: list[tuple[int, int, int, list[int]]] = []  # (len, is_rt, order_idx, targets)
    order_idx = 0

    def _is_inactive() -> bool:
        return any(s is False for s, _taken, _ev in stack)

    def _dedup(vals: list[int]) -> list[int]:
        out: list[int] = []
        for v in vals:
            if v not in out:
                out.append(v)
        return out

    for line in raw_src.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        stripped = line.strip()
        if stripped.startswith("#"):
            m_if = re.match(r"^#[ \t]*if[ \t]+(.+)$", stripped)
            m_ifdef = re.match(r"^#[ \t]*if(?:n?def)\b", stripped)
            m_elif = re.match(r"^#[ \t]*elif[ \t]+(.+)$", stripped)
            if m_if and not stripped.startswith(("#ifdef", "#ifndef")):
                expr = re.sub(r"//.*$|/\*.*?\*/", "", m_if.group(1)).strip()
                ev = _eval_simple_if_expr(expr, mc_version)
                if ev is None:
                    stack.append((None, False, False))
                else:
                    stack.append((ev, ev, True))
            elif m_ifdef:
                stack.append((None, False, False))
            elif m_elif and stack:
                prev_state, taken, is_ev = stack[-1]
                expr = re.sub(r"//.*$|/\*.*?\*/", "", m_elif.group(1)).strip()
                ev = _eval_simple_if_expr(expr, mc_version) if is_ev else None
                if not is_ev or ev is None:
                    stack[-1] = (None, False, False)
                elif taken:
                    stack[-1] = (False, True, True)
                else:
                    stack[-1] = (ev, ev, True)
            elif re.match(r"^#[ \t]*else\b", stripped) and stack:
                prev_state, taken, is_ev = stack[-1]
                if not is_ev or prev_state is None:
                    stack[-1] = (None, False, False)
                else:
                    next_state = not taken
                    stack[-1] = (next_state, True, True)
            elif re.match(r"^#[ \t]*endif\b", stripped) and stack:
                stack.pop()
            continue

        if _is_inactive():
            continue

        # Strip // single-line comments so commented examples don't hijack target lists.
        no_line_comment = re.sub(r"//.*$", "", line)
        for m in _DRAWBUFFERS_RE.finditer(no_line_comment):
            parsed: list[int] = []
            for ch in m.group(1):
                try:
                    parsed.append(int(ch, 16))
                except ValueError:
                    continue
            dedup = _dedup(parsed)
            if dedup:
                candidates.append((len(dedup), 0, order_idx, dedup))
                order_idx += 1
        for rt in _RENDERTARGETS_RE.finditer(no_line_comment):
            parsed = [int(p.strip()) for p in rt.group(1).split(",") if p.strip().isdigit()]
            dedup = _dedup(parsed)
            if dedup:
                candidates.append((len(dedup), 1, order_idx, dedup))
                order_idx += 1

    if not candidates:
        return []
    _best_len, _best_rt, _best_idx, best_targets = max(candidates, key=lambda c: (c[0], c[1], c[2]))
    return best_targets


def _parse_drawbuffers(raw_src: str) -> list[int]:
    targets = _parse_drawbuffers_all(raw_src)
    return targets if targets else [0]


_BUILTIN_VARYING_TYPES = {
    "vec2", "vec3", "vec4", "float", "int", "uint", "bool",
    "ivec2", "ivec3", "ivec4", "uvec2", "uvec3", "uvec4",
    "mat2", "mat3", "mat4", "mat2x3", "mat2x4", "mat3x2", "mat3x4", "mat4x2", "mat4x3",
}


def _default_for_varying(vtype: str, vname: str) -> str:
    if vtype not in _BUILTIN_VARYING_TYPES:
        return ""  # custom struct: emit zero-initialized global declaration
    low = vname.lower()
    if vtype == "vec3":
        is_color = any(k in low for k in ("color", "tint", "col"))
        is_dir = any(k in low for k in ("vector", "dir")) or low.endswith("vec")
        if is_dir and not is_color:
            if "east" in low or "right" in low:
                return "vec3(1.0, 0.0, 0.0)"
            if "up" in low:
                return "vec3(0.0, 1.0, 0.0)"
            if "moon" in low:
                return "vec3(-0.3809, -0.8020, -0.4611)"
            if "sun" in low or "light" in low:
                # Unit-length direction vector (~36 deg above horizon). Never return an RGB color
                # (e.g. SEUS-Renewed RenderSunDisc dots worldDir with worldSunVector; |v|>1 creates a 104 deg disc!).
                return "vec3(0.3809, 0.8020, 0.4611)"
        if "up" in low:
            return "vec3(0.0, 1.0, 0.0)"
        if "sun" in low:
            return "vec3(1.0, 0.94, 0.86)"
        if "sky" in low:
            return "vec3(0.42, 0.66, 0.96)"
        if "moon" in low:
            return "vec3(0.35, 0.45, 0.68)"
        if "ambient" in low:
            return "vec3(0.18, 0.24, 0.36)"
        if "light" in low:
            return "vec3(1.0, 0.95, 0.88)"
        return "vec3(0.0)"
    if vtype == "vec4":
        return "vec4(0.0, 0.0, 0.0, 1.0)"
    if vtype == "vec2":
        return "vec2(0.0)"
    if vtype == "float":
        if any(k in low for k in ("exposure", "gamma", "bright", "gain", "sky_luma", "visible")):
            return "1.0"
        return "0.0"
    if vtype == "int":
        return "0"
    if vtype == "uint":
        return "0u"
    if vtype == "bool":
        return "false"
    if vtype == "mat2":
        return "mat2(1.0)"
    if vtype == "mat3":
        return "mat3(1.0)"
    if vtype == "mat4":
        return "mat4(1.0)"
    if vtype == "mat2x3":
        return "mat2x3(0.0)"
    if vtype == "mat2x4":
        return "mat2x4(0.0)"
    return f"{vtype}(0.0)"


def _default_for_uniform_type(utype: str, uname: str) -> str:
    if uname in _CUSTOM_FALLBACK_VALUES:
        return _CUSTOM_FALLBACK_VALUES[uname]
    if utype == "float":
        return "0.0"
    if utype == "int":
        return "0"
    if utype == "uint":
        return "0u"
    if utype == "bool":
        return "false"
    if utype == "vec2":
        return "vec2(0.0)"
    if utype == "vec3":
        return "vec3(0.0)"
    if utype == "vec4":
        return "vec4(0.0)"
    if utype == "ivec2":
        return "ivec2(0)"
    if utype == "ivec3":
        return "ivec3(0)"
    if utype == "ivec4":
        return "ivec4(0)"
    if utype == "mat3":
        return "mat3(1.0)"
    if utype == "mat4":
        return "mat4(1.0)"
    return f"{utype}(0)"


def _rename_reserved_sampler_params(code: str) -> str:
    """Rename GLSL 400 compatibility parameter named `sampler` (reserved keyword in Vulkan GLSL 450)."""
    # Find function definitions whose parameter list contains `sampler2D sampler` (or `sampler3D sampler`).
    fn_re = re.compile(
        r"\b(?:[A-Za-z_][A-Za-z0-9_]*)[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(([^)]*\bsampler(?:2D|3D|Cube)\s+sampler\b[^)]*)\)[ \t]*\{"
    )
    out = code
    offset = 0
    while True:
        m = fn_re.search(out, offset)
        if not m:
            break
        open_brace = m.end() - 1
        depth = 0
        close_brace = -1
        for i in range(open_brace, len(out)):
            if out[i] == "{":
                depth += 1
            elif out[i] == "}":
                depth -= 1
                if depth == 0:
                    close_brace = i
                    break
        if close_brace == -1:
            break
        new_params = re.sub(r"\bsampler\b", "_mrtx_samp_arg", m.group(2))
        body = out[open_brace : close_brace + 1]
        new_body = _sub_outside_comments_and_strings(
            body,
            re.compile(r"(?<![.\w])sampler\b"),
            lambda _mm: "_mrtx_samp_arg",
            skip_preprocessor=True,
        )
        prefix = out[: m.start(2)]
        between = out[m.end(2) : open_brace]
        suffix = out[close_brace + 1 :]
        out = prefix + new_params + between + new_body + suffix
        offset = len(prefix) + len(new_params) + len(between) + len(new_body)
    # Also fix forward declarations if any.
    out = re.sub(r"(\bsampler(?:2D|3D|Cube)\s+)sampler\b", r"\1_mrtx_samp_arg", out)
    return out


def _replace_uniform_identifiers_safe(code: str, mapping: dict[str, str]) -> tuple[str, set[str]]:
    """Replace declared uniform identifiers without touching locals, struct fields, or shadowed fn params."""
    if not mapping:
        return code, set()
    used: set[str] = set()
    keys_sorted = sorted(mapping.keys(), key=len, reverse=True)
    # Mask function bodies where a parameter shadows one of the uniform names.
    param_fn_re = re.compile(r"\b[A-Za-z_][A-Za-z0-9_]*[ \t]+\w+[ \t]*\(([^){;]*)\)[ \t]*\{")
    protected_spans: list[tuple[int, int, set[str]]] = []
    for fm in param_fn_re.finditer(code):
        p_text = fm.group(1)
        shadowed = {k for k in mapping if re.search(rf"\b{_GLSL_TYPE_KW}\s+{re.escape(k)}\b", p_text)}
        if shadowed:
            ob = fm.end() - 1
            depth = 0
            cb = -1
            for i in range(ob, len(code)):
                if code[i] == "{":
                    depth += 1
                elif code[i] == "}":
                    depth -= 1
                    if depth == 0:
                        cb = i
                        break
            if cb != -1:
                protected_spans.append((fm.start(1), cb + 1, shadowed))

    simple_pat = re.compile(r"(?<![.\w])(" + "|".join(re.escape(k) for k in keys_sorted) + r")\b")
    token_re = re.compile(r"//.*?$|/\*.*?\*/|\"(?:\\.|[^\"\\])*\"", re.MULTILINE | re.DOTALL)

    def _is_shadowed(pos: int, name: str) -> bool:
        for s, e, names in protected_spans:
            if s <= pos < e and name in names:
                return True
        # Guard against local declarations like `vec2 view_pixel_size = ...`
        line_start = code.rfind("\n", 0, pos) + 1
        before = code[line_start:pos]
        if re.search(rf"\b{_GLSL_TYPE_KW}\s+$", before):
            return True
        return False

    out_lines: list[str] = []
    cursor = 0
    for line in code.split("\n"):
        line_start = cursor
        cursor += len(line) + 1
        stripped = line.lstrip()
        if stripped.startswith("#"):
            out_lines.append(line)
            continue
        # Process non-comment/non-string spans inside line.
        seg_out: list[str] = []
        pos = 0
        for tm in token_re.finditer(line):
            if tm.start() > pos:
                chunk = line[pos : tm.start()]
                def _repl(mm: re.Match[str], base=line_start + pos) -> str:
                    nm = mm.group(1)
                    if _is_shadowed(base + mm.start(), nm):
                        return nm
                    used.add(nm)
                    return mapping[nm]
                seg_out.append(simple_pat.sub(_repl, chunk))
            seg_out.append(tm.group(0))
            pos = tm.end()
        if pos < len(line):
            chunk = line[pos:]
            def _repl_tail(mm: re.Match[str], base=line_start + pos) -> str:
                nm = mm.group(1)
                if _is_shadowed(base + mm.start(), nm):
                    return nm
                used.add(nm)
                return mapping[nm]
            seg_out.append(simple_pat.sub(_repl_tail, chunk))
        out_lines.append("".join(seg_out))
    return "\n".join(out_lines), used


def _replace_sampler_map(code: str, mapping: dict[str, str]) -> str:
    """Replace sampler identifiers in code AND `#define ALIAS <sampler>` lines (skipping #undef/#if and fn calls)."""
    if not mapping:
        return code
    keys_sorted = sorted(mapping.keys(), key=len, reverse=True)
    pat = re.compile(r"(?<![.\w])(" + "|".join(re.escape(k) for k in keys_sorted) + r")\b(?!\s*\()")
    out_lines: list[str] = []
    in_block = False
    for line in code.split("\n"):
        if in_block:
            if "*/" in line:
                in_block = False
            out_lines.append(line)
            continue
        stripped = line.lstrip()
        if stripped.startswith("#"):
            # Only rewrite RHS of `#define MACRO <sampler>` alias lines (e.g. #define SRC_SAMPLER colortex0).
            dm = re.match(r"^([ \t]*#[ \t]*define[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+)(.+)$", line)
            if dm and not re.match(r"^colortex\d+$|^depthtex\d+$|^shadow(?:tex|color)\d+$", dm.group(1).split()[-1]):
                rhs = dm.group(2)
                rhs_new = _sub_outside_comments_and_strings(rhs, pat, lambda m: mapping[m.group(1)], skip_preprocessor=False)
                out_lines.append(dm.group(1) + rhs_new)
            else:
                out_lines.append(line)
            continue
        if "/*" in stripped and "*/" not in stripped and not stripped.startswith("//"):
            in_block = True
        out_lines.append(_sub_outside_comments_and_strings(line, pat, lambda m: mapping[m.group(1)], skip_preprocessor=False))
    return "\n".join(out_lines)


def _sub_outside_comments_and_strings(
    text: str,
    pattern: re.Pattern[str],
    repl_fn,
    *,
    skip_preprocessor: bool = False,
) -> str:
    """Apply regex substitution on code segments only (skipping //, /* */, "..." and optionally #... lines)."""
    if skip_preprocessor:
        out_lines: list[str] = []
        in_block = False
        for line in text.split("\n"):
            if in_block:
                if "*/" in line:
                    in_block = False
                out_lines.append(line)
                continue
            stripped = line.lstrip()
            if stripped.startswith("#"):
                out_lines.append(line)
                continue
            if "/*" in stripped and "*/" not in stripped and not stripped.startswith("//"):
                in_block = True
            out_lines.append(_sub_outside_comments_and_strings(line, pattern, repl_fn, skip_preprocessor=False))
        return "\n".join(out_lines)

    token_re = re.compile(r"//.*?$|/\*.*?\*/|\"(?:\\.|[^\"\\])*\"", re.MULTILINE | re.DOTALL)
    out: list[str] = []
    pos = 0
    for m in token_re.finditer(text):
        if m.start() > pos:
            out.append(pattern.sub(repl_fn, text[pos : m.start()]))
        out.append(m.group(0))
        pos = m.end()
    if pos < len(text):
        out.append(pattern.sub(repl_fn, text[pos:]))
    return "".join(out)


def _convert_statement_level_ifdefs(
    lines: list[str],
    const_bool_options: dict[str, ManifestOption],
    warnings: list[str],
) -> tuple[list[str], set[str]]:
    """Convert brace-depth >= 1 #ifdef/#ifndef/#if defined() for bool spec constants to if (...)."""
    out: list[str] = []
    converted_opts: set[str] = set()
    brace_depth = 0
    # Stack entries: ("converted", opt_name) | ("kept", None)
    cond_stack: list[tuple[str, str | None]] = []

    ifdef_re = re.compile(r"^[ \t]*#[ \t]*(ifdef|ifndef)[ \t]+([A-Za-z_][A-Za-z0-9_]*)\b")
    if_def_re = re.compile(
        r"^[ \t]*#[ \t]*if[ \t]+(!?)[ \t]*defined[ \t]*\(?\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)?[ \t]*(?://.*)?$"
    )
    else_re = re.compile(r"^[ \t]*#[ \t]*else\b")
    endif_re = re.compile(r"^[ \t]*#[ \t]*endif\b")
    if_any_re = re.compile(r"^[ \t]*#[ \t]*if\b")

    for line in lines:
        code_only = _strip_comments_keep_newlines(line)
        m_ifdef = ifdef_re.match(line)
        m_if_def = if_def_re.match(line)

        if m_ifdef or m_if_def:
            if m_ifdef:
                negated = m_ifdef.group(1) == "ifndef"
                sym = m_ifdef.group(2)
            else:
                negated = m_if_def.group(1) == "!"
                sym = m_if_def.group(2)

            if sym in const_bool_options and brace_depth >= 1:
                mo = const_bool_options[sym]
                spec_name = f"MRTX_OPT_{mo.option_id.upper()}"
                cond_expr = f"!{spec_name}" if negated else spec_name
                out.append(f"if ({cond_expr}) {{ // converted from #{m_ifdef.group(1) if m_ifdef else 'if defined'} {sym}")
                cond_stack.append(("converted", sym))
                converted_opts.add(sym)
                continue
            else:
                if sym in const_bool_options and brace_depth == 0:
                    warnings.append(
                        f"Top-level #ifdef {sym} kept as preprocessor directive (cannot safely lower to runtime if)."
                    )
                cond_stack.append(("kept", None))
                out.append(line)
                continue

        if if_any_re.match(line):
            cond_stack.append(("kept", None))
            out.append(line)
            continue

        if else_re.match(line):
            if cond_stack and cond_stack[-1][0] == "converted":
                out.append("} else {")
                continue
            out.append(line)
            continue

        if endif_re.match(line):
            if cond_stack:
                kind, _ = cond_stack.pop()
                if kind == "converted":
                    out.append("}")
                    continue
            out.append(line)
            continue

        # Update brace depth ignoring comments.
        brace_depth += code_only.count("{") - code_only.count("}")
        if brace_depth < 0:
            brace_depth = 0
        out.append(line)

    return out, converted_opts


def _replace_identifier_map(code: str, mapping: dict[str, str]) -> tuple[str, set[str]]:
    if not mapping:
        return code, set()
    used: set[str] = set()
    keys_sorted = sorted(mapping.keys(), key=len, reverse=True)
    pat = re.compile(r"(?<![.\w])(" + "|".join(re.escape(k) for k in keys_sorted) + r")\b")

    def repl(m: re.Match[str]) -> str:
        name = m.group(1)
        used.add(name)
        return mapping[name]

    new_code = _sub_outside_comments_and_strings(code, pat, repl, skip_preprocessor=True)
    return new_code, used


def _rewrite_compat_samplers(
    code: str, constants: dict[str, tuple[str, str]] | None = None, declarations: str = "",
) -> tuple[str, bool]:
    # Lower legacy GLSL 120 shadow2D(s, vec3(uv, refZ)) using real depth comparison helper
    # (runtime binds shadowtex0/1 as R32Float texture2d<float>, NOT hardware depth2d).
    uses_shadow2d_cmp = False
    compares = set(re.findall(r"\bsampler2DShadow\s+(\w+)", _strip_comments_keep_newlines(declarations or code)))
    functions = r"shadow2DLod|shadow2DProj|shadow2D"
    if compares:
        functions += r"|textureLod|textureProj|texture"
    shadow_call_re = re.compile(r"\b(" + functions + r")\s*\(")
    directives = constants or {}
    default = directives.get("shadowHardwareFiltering", ("bool", "false"))
    parts: list[str] = []
    pos = 0
    while True:
        m = shadow_call_re.search(code, pos)
        if not m:
            parts.append(code[pos:])
            break
        parts.append(code[pos : m.start()])
        fn = m.group(1)
        open_p = m.end() - 1
        depth = 0
        close_p = -1
        for i in range(open_p, len(code)):
            if code[i] == "(":
                depth += 1
            elif code[i] == ")":
                depth -= 1
                if depth == 0:
                    close_p = i
                    break
        if close_p == -1:
            parts.append(code[m.start() :])
            break
        args = _split_top_level_args(code[open_p + 1 : close_p])
        modern = fn.startswith("texture")
        if len(args) >= 2 and (not modern or args[0].strip() in compares):
            uses_shadow2d_cmp = True
            sampler_name = args[0].strip()
            index = "1" if sampler_name.startswith("shadowtex1") else "0"
            flag = directives.get("shadowHardwareFiltering" + index, default)[1].lower()
            bilinear = "true" if flag in ("true", "1") or sampler_name.endswith("HW") else "false"
            coord = args[1]
            if fn.endswith("Proj"):
                coord = f"({coord}).xyz / ({coord}).w"
            call = f"_mrtx_shadow2D({sampler_name}, {coord}, {bilinear})"
            parts.append(call + ".r" if modern else call)
        else:
            parts.append(code[m.start() : close_p + 1])
        pos = close_p + 1
    code = "".join(parts)

    repls = [
        (r"\btexture2DLodEXT\s*\(", "textureLod("),
        (r"\btexture2DLod\s*\(", "textureLod("),
        (r"\btexture2DGradARB\s*\(", "textureGrad("),
        (r"\btexture2DGrad\s*\(", "textureGrad("),
        (r"\btexture2DProj\s*\(", "textureProj("),
        (r"\btexture2DBias\s*\(", "texture("),
        (r"\btexture2D\s*\(", "texture("),
        (r"\btexture3DLod\s*\(", "textureLod("),
        (r"\btexture3D\s*\(", "texture("),
        (r"\btextureCubeLod\s*\(", "textureLod("),
        (r"\btextureCube\s*\(", "texture("),
    ]
    pat_list = [(re.compile(p), r) for p, r in repls]
    cur = code
    for pat, r in pat_list:
        cur = _sub_outside_comments_and_strings(cur, pat, lambda _m, rep=r: rep, skip_preprocessor=True)
    return cur, uses_shadow2d_cmp


def _wrap_noisetex_repeat_coords(code: str, noise_var: str = "_mrtx_tex_noisetex") -> tuple[str, bool]:
    """Wrap noisetex lookup UVs with fract() because MetalRTX linearSampler uses ClampToEdge.

    Prevents SEUS-Renewed GetWaves()/textureSmooth() from clamping outside [0,1] and
    collapsing composite C4 wavesNormal to flat (0, 0, 0.5, 0.5).
    """
    call_re = re.compile(rf"\b(texture|textureLod|textureGrad)\s*\(\s*{re.escape(noise_var)}\s*,")
    parts: list[str] = []
    pos = 0
    changed = False
    while True:
        m = call_re.search(code, pos)
        if not m:
            parts.append(code[pos:])
            break
        parts.append(code[pos : m.start()])
        fn = m.group(1)
        open_p = code.find("(", m.start())
        depth = 0
        close_p = -1
        for i in range(open_p, len(code)):
            if code[i] == "(":
                depth += 1
            elif code[i] == ")":
                depth -= 1
                if depth == 0:
                    close_p = i
                    break
        if close_p == -1:
            parts.append(code[m.start() :])
            break
        args = _split_top_level_args(code[open_p + 1 : close_p])
        if len(args) >= 2 and not args[1].startswith("fract("):
            args[1] = f"fract({args[1]})"
            changed = True
            parts.append(f"{fn}({', '.join(args)})")
        else:
            parts.append(code[m.start() : close_p + 1])
        pos = close_p + 1
    return "".join(parts), changed


def _initialize_lifted_globals(body: str, varyings: set[str]) -> str:
    """Run lifted vertex code before globals that consume its outputs.

    GLSL initializes globals before main. Guard each possible first consumer
    so conditional branches still evaluate the vertex helper exactly once.
    Leave the ordinary main entry call for shaders without such globals.
    """
    decl = re.compile(r"^\s*(?:const\s+)?(?:float|int|uint|bool|[biu]?vec[234]|mat[234])\s+\w+\s*=\s*(.*)")
    use = re.compile(r"(?<![.\w])(?:" + "|".join(map(re.escape, sorted(varyings))) + r")\b")
    depth = 0
    result = []
    for line, clean in zip(body.split("\n"), _strip_comments_keep_newlines(body).split("\n")):
        if not depth and (match := decl.match(clean)) and use.search(match[1]):
            result.extend((
                "#ifndef MRTX_VSH_INITIALIZED",
                "#define MRTX_VSH_INITIALIZED",
                "void _mrtx_eval_vsh_varyings();",
                "bool _mrtx_vsh_ready = (_mrtx_eval_vsh_varyings(), true);",
                "#endif",
            ))
        result.append(line)
        if not clean.lstrip().startswith("#"):
            depth += clean.count("{") - clean.count("}")
    return "\n".join(result)


def _inject_vsh_eval_call(body: str) -> str:
    """Inject `_mrtx_eval_vsh_varyings();` right at the start of fragment `void main() {`."""
    m = re.search(r"\bvoid\s+main\s*\(\s*(?:void)?\s*\)\s*\{", body)
    if not m:
        return body
    ins = m.end()
    return body[:ins] + "\n#ifndef MRTX_VSH_INITIALIZED\n    _mrtx_eval_vsh_varyings();\n#endif\n" + body[ins:]


def _split_top_level_args(arg_str: str) -> list[str]:
    args: list[str] = []
    depth = 0
    start = 0
    for i, ch in enumerate(arg_str):
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth = max(0, depth - 1)
        elif ch == "," and depth == 0:
            args.append(arg_str[start:i].strip())
            start = i + 1
    tail = arg_str[start:].strip()
    if tail:
        args.append(tail)
    return args


def _rewrite_sampler3d_to_2d_fallback(code: str, s3d_names: set[str]) -> tuple[str, bool]:
    """Downgrade sampler3D types and 3D lookups to safe 2D .xy lookups for pre-v0.5 runtimes."""
    # Collect parameter names and macro aliases referring to sampler3D textures.
    tracked: set[str] = set(s3d_names)
    for m in re.finditer(r"\bsampler3D\s+([A-Za-z_][A-Za-z0-9_]*)\b", code):
        tracked.add(m.group(1))
    # Follow simple `#define ALIAS <s3d>` macros (e.g. Photon ATMOSPHERE_SCATTERING_LUT depthtex0).
    changed = True
    while changed:
        changed = False
        for m in re.finditer(r"^[ \t]*#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]+([A-Za-z_][A-Za-z0-9_]*)\b", code, re.MULTILINE):
            alias, target = m.group(1), m.group(2)
            if target in tracked and alias not in tracked:
                tracked.add(alias)
                changed = True

    if not tracked:
        return code, False

    # Rewrite calls whose first argument is a tracked sampler3D identifier.
    call_re = re.compile(r"\b(texture|textureLod|textureGrad|texelFetch|textureSize)\s*\(")
    out: list[str] = []
    pos = 0
    rewrote_any = False
    while True:
        m = call_re.search(code, pos)
        if not m:
            out.append(code[pos:])
            break
        out.append(code[pos : m.start()])
        fn = m.group(1)
        open_paren = m.end() - 1
        depth = 0
        close_paren = -1
        for i in range(open_paren, len(code)):
            if code[i] == "(":
                depth += 1
            elif code[i] == ")":
                depth -= 1
                if depth == 0:
                    close_paren = i
                    break
        if close_paren == -1:
            out.append(code[m.start() :])
            break
        arg_text = code[open_paren + 1 : close_paren]
        args = _split_top_level_args(arg_text)
        first_id = args[0].strip() if args else ""
        if first_id in tracked:
            rewrote_any = True
            if fn == "texture" and len(args) >= 2:
                extra = f", {', '.join(args[2:])}" if len(args) > 2 else ""
                out.append(f"texture({args[0]}, ({args[1]}).xy{extra})")
            elif fn == "textureLod" and len(args) >= 3:
                out.append(f"textureLod({args[0]}, ({args[1]}).xy, {args[2]})")
            elif fn == "textureGrad" and len(args) >= 4:
                out.append(f"textureGrad({args[0]}, ({args[1]}).xy, ({args[2]}).xy, ({args[3]}).xy)")
            elif fn == "texelFetch" and len(args) >= 3:
                out.append(f"texelFetch({args[0]}, ({args[1]}).xy, {args[2]})")
            elif fn == "textureSize" and len(args) >= 2:
                out.append(f"ivec3(textureSize({args[0]}, {args[1]}), 1)")
            else:
                out.append(code[m.start() : close_paren + 1])
        else:
            out.append(code[m.start() : close_paren + 1])
        pos = close_paren + 1

    rewritten = "".join(out)
    # Finally downgrade type keyword sampler3D -> sampler2D outside comments/strings.
    rewritten = _sub_outside_comments_and_strings(
        rewritten,
        re.compile(r"\bsampler3D\b"),
        lambda _m: "sampler2D",
    )
    return rewritten, (rewrote_any or ("sampler3D" in code))


def _strip_const_for_dynamic_exprs(code: str) -> str:
    """Iteratively drop `const` from declarations referencing dynamic mrtx_u, MRTX_OPT_, or un-consted vars."""
    const_decl_re = re.compile(
        r"^([ \t]*)const([ \t]+(?:float|int|uint|bool|vec[234]|ivec[234]|mat[234])[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*=.*)$"
    )
    lines = code.split("\n")
    dynamic_names: set[str] = set()
    changed = True
    while changed:
        changed = False
        new_lines: list[str] = []
        for line in lines:
            if "layout(constant_id" not in line:
                m = const_decl_re.match(line)
                if m:
                    rhs = line.split("=", 1)[1] if "=" in line else ""
                    is_dyn = ("mrtx_u." in rhs) or ("MRTX_OPT_" in rhs) or any(
                        re.search(rf"\b{re.escape(dn)}\b", rhs) for dn in dynamic_names
                    )
                    if is_dyn:
                        dynamic_names.add(m.group(3))
                        new_lines.append(f"{m.group(1)}{m.group(2)}")
                        changed = True
                        continue
            new_lines.append(line)
        lines = new_lines
    return "\n".join(lines)


def patch_fragment_pass(
    pass_name: str,
    expanded_source: str,
    option_by_glsl: dict[str, ManifestOption],
    prior_buffer_outputs: dict[str, str],
    *,
    fallback_sampler3d: bool = True,
    property_bindings: dict[str, UniformMapping] | None = None,
    pack_constants: dict[str, tuple[str, str]] | None = None,
    runtime_target: str = DEFAULT_RUNTIME_TARGET,
    vsh_rel_path: str | None = None,
    vsh_source: str | None = None,
    pack_files: dict[str, str] | None = None,
    pass_stage: str = "composite",
    varying_link: VaryingLinkResult | None = None,
) -> PatchResult:
    """Patch a preprocessed Iris/OptiFine fragment shader into Vulkan GLSL 450."""
    is_geometry = pass_stage in ("shadow", "gbuffers")
    warnings: list[str] = []
    errors: list[str] = []
    unsupported_exts: list[str] = []
    compat_tags: list[str] = []
    is_compute_deferred = False
    use_v08_ubos = runtime_target != "v0.4"
    active_uniform_map = IRIS_UNIFORM_MAP_V08 if use_v08_ubos else IRIS_UNIFORM_MAP
    if runtime_target == "universal" and property_bindings:
        active_uniform_map = {**active_uniform_map, **property_bindings}

    raw_src = expanded_source.replace("\r\n", "\n").replace("\r", "\n")
    drawbuffers = _parse_drawbuffers(raw_src)
    output_targets = [f"colortex{idx}" for idx in drawbuffers[:MAX_METAL_COLOR_ATTACHMENTS]]
    if len(drawbuffers) > 1:
        if runtime_target in ("v0.5", "v0.6", "v0.8", "universal"):
            compat_tags.append("mrt_v05_native")
        else:
            compat_tags.append("mrt_single_attachment")
            warnings.append(
                f"Pass '{pass_name}' writes multiple DRAWBUFFERS {drawbuffers}; "
                "MRTXPackManager v0.4.4 attaches colorAttachments[0] only, so secondary MRT outputs "
                "are preserved in struct main0_out without [[color(N)]] attributes."
            )

    vm = _VERSION_LINE_RE.search(raw_src)
    source_version = f"{vm.group(1)} {vm.group(2) or ''}".strip() if vm else "unspecified"
    if vm and int(vm.group(1)) <= 150:
        compat_tags.append(f"glsl_legacy_{vm.group(1)}")

    # Identify constant bool options for brace-depth-aware #ifdef conversion.
    const_bool_options: dict[str, ManifestOption] = {
        k: v
        for k, v in option_by_glsl.items()
        if v.binding == "constant" and v.opt_type == "bool"
    }

    # Check for compute/SSBO/imageStore constructs unsupported in fragment passes.
    # In 'universal' mode, defer detection to glslangValidator so #ifdef-guarded optional
    # voxel/imageStore paths (off by default) do not block compiling real shadow/gbuffers passes.
    if runtime_target != "universal":
        cs_match = _COMPUTE_STORAGE_RE.search(_strip_comments_keep_newlines(raw_src))
        if cs_match:
            is_compute_deferred = True
            compat_tags.append("deferred_v05_compute")
            errors.append(
                f"Unsupported compute/storage construct '{cs_match.group(0)}' "
                "(imageLoad/imageStore/SSBO requires MetalRTX v0.5 compute support)."
            )

    # Scan preprocessor lines, extensions, declarations, varyings, and option definitions.
    declared_samplers: dict[str, str] = {}  # declared_name -> canonical name
    declared_custom_samplers: set[str] = set()  # unknown/custom samplers -> safe colortex0 fallback
    declared_uniform_names: set[str] = set()
    custom_uniform_fallbacks: list[tuple[str, str, str]] = []  # (utype, uname, expr)
    kept_varyings: list[tuple[str, str, str]] = []  # (qualifier, type, name)
    seen_option_defs: set[str] = set()
    top_level_option_macros: set[str] = set()
    declared_sampler3d: set[str] = set()
    declared_samplercube: set[str] = set()
    pass_optifine_consts: dict[str, tuple[str, str]] = {}

    # Detect enum options whose allowed identifiers name real GLSL functions (e.g. SEUS TONEMAP_OPERATOR -> SEUSTonemap).
    # Emitting `#define SEUSTonemap 0` would corrupt `vec3 SEUSTonemap(vec3 color)`.
    raw_no_comments = _strip_comments_keep_newlines(raw_src)
    declared_fn_names = set(
        re.findall(
            r"\b(?:void|bool|int|uint|float|double|vec[234]|ivec[234]|uvec[234]|bvec[234]|mat[234]|mat[234]x[234])"
            r"[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(",
            raw_no_comments,
        )
    )
    func_selector_enum_macros: set[str] = set()
    for opt_name, mo in option_by_glsl.items():
        if mo.opt_type == "enum" and any(ev in declared_fn_names for ev in mo.enum_values):
            func_selector_enum_macros.add(opt_name)
            top_level_option_macros.add(opt_name)
            compat_tags.append("func_enum_macro_preserved")
            warnings.append(
                f"Preserved function-selector enum macro '{opt_name}' as native #define "
                f"(values match declared GLSL functions)."
            )

    # Check which option symbols appear in top-level #if/#ifdef OR guard variable declarations
    # OR feed macros used in #if/#elif BEFORE stripping their #define.
    body_lines = raw_src.split("\n")
    top_level_option_macros.update(_find_decl_bearing_option_macros(body_lines, set(option_by_glsl.keys())))
    brace_d = 0
    _if_syms_frag: set[str] = set()
    for ln in body_lines:
        stripped = ln.strip()
        if stripped.startswith("#") and re.match(r"^#[ \t]*(?:if|ifdef|ifndef|elif)\b", stripped):
            if re.match(r"^#[ \t]*(?:if|elif)\b", stripped):
                _if_syms_frag.update(re.findall(r"\b[A-Za-z_][A-Za-z0-9_]*\b", stripped))
            if brace_d == 0:
                for opt_name in option_by_glsl:
                    if re.search(rf"\b{re.escape(opt_name)}\b", stripped):
                        top_level_option_macros.add(opt_name)
        else:
            co = _strip_comments_keep_newlines(ln)
            brace_d += co.count("{") - co.count("}")
            if brace_d < 0:
                brace_d = 0
    _macro_def_re_f = re.compile(r"^[ \t]*#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]+(.+)$")
    for ln in body_lines:
        md = _macro_def_re_f.match(ln)
        if md and md.group(1) in _if_syms_frag:
            for opt_name in option_by_glsl:
                if re.search(rf"\b{re.escape(opt_name)}\b", md.group(2)):
                    top_level_option_macros.add(opt_name)

    cleaned_lines: list[str] = []
    for line in body_lines:
        # Remove old #version.
        if re.match(r"^[ \t]*#[ \t]*version\b", line):
            continue

        # Handle #extension pragmas cleanly (strip GL_ARB_*/GL_EXT_* that break Vulkan GLSL 450).
        em = _EXT_LINE_RE.match(line)
        if em:
            ext_name = em.group(1)
            ext_behavior = em.group(2)
            if ext_name in _CORE_IN_450_EXTENSIONS:
                continue
            if ext_name in _UNSUPPORTED_EXTENSIONS:
                unsupported_exts.append(ext_name)
                msg = f"Unsupported extension '{ext_name}' ({ext_behavior}): {_UNSUPPORTED_EXTENSIONS[ext_name]}"
                warnings.append(msg)
                cleaned_lines.append(f"/* MRTX WARNING: {msg} */")
                continue
            if ext_name.startswith(("GL_ARB_", "GL_EXT_", "GL_OES_")):
                warnings.append(
                    f"Stripped legacy extension '{ext_name}: {ext_behavior}' for Vulkan GLSL 450 compatibility."
                )
                cleaned_lines.append(f"// [MRTX stripped extension] {line.strip()}")
                continue
            warnings.append(f"Pass-through extension '{ext_name}: {ext_behavior}' (verify Vulkan compatibility).")
            cleaned_lines.append(line)
            continue

        # Capture & comment out Iris special const declarations; re-emit referenced ones cleanly below.
        if _CONST_FORMAT_DECL_RE.match(line):
            cleaned_lines.append(f"// [MRTX meta] {line.strip()}")
            continue
        sm_const = _CONST_SPECIAL_IRIS_RE.match(line)
        if sm_const:
            ctype, cname, cval = sm_const.group(1), sm_const.group(2), sm_const.group(3).strip()
            if ctype == "float":
                cval = cval.rstrip("fF")
            if cname not in option_by_glsl:
                pass_optifine_consts[cname] = (ctype, cval)
                cleaned_lines.append(f"// [MRTX meta] {line.strip()}")
                continue
            cleaned_lines.append(f"// [MRTX meta] {line.strip()}")
            continue

        # Strip option #define / const declarations that we will re-emit cleanly as uniform/spec-const.
        dm = _DEFINE_LINE_RE.match(line)
        if dm:
            sym = dm.group(1)
            if sym in option_by_glsl and sym not in top_level_option_macros:
                seen_option_defs.add(sym)
                continue
            # Also keep non-option #define lines (and top-level-guarded option macros) intact!
            cleaned_lines.append(line)
            continue

        cm = _CONST_LINE_RE.match(line)
        if cm:
            sym = cm.group(2)
            if sym in option_by_glsl:
                seen_option_defs.add(sym)
                continue

        # Strip uniform declarations for mapped samplers (incl. multi-declarator & layout(...)) and built-in uniforms.
        um = _UNIFORM_DECL_RE.match(line)
        if um:
            utype = um.group(1)
            names_part = um.group(2)
            # Clean any inline /* ... */ comment inside multi-declarator list before splitting.
            names_clean = re.sub(r"/\*.*?\*/", "", names_part)
            names = [
                re.sub(r"\[[^\]]*\]", "", n.strip().split("=")[0].strip())
                for n in names_clean.split(",")
            ]
            names = [n for n in names if n]
            if utype == "sampler3D":
                for uname in names:
                    declared_sampler3d.add(uname)
                if fallback_sampler3d:
                    compat_tags.append("sampler3d_2d_fallback")
                    warnings.append(
                        f"3D LUT sampler '{', '.join(names)}' (sampler3D) mapped to safe 2D fallback (colortex0 .xy lookup) pending MetalRTX v0.5 3D textures."
                    )
                    cleaned_lines.append(f"// [MRTX sampler3D -> 2D fallback] {line.strip()}")
                else:
                    warnings.append(
                        f"3D LUT sampler '{', '.join(names)}' (sampler3D) is not yet provided by MRTXPackManager v0.4.4."
                    )
                    cleaned_lines.append(f"// [MRTX unsupported sampler3D] {line.strip()}")
                continue
            if _SAMPLER_TYPE_RE.match(utype):
                if utype == "samplerCube":
                    for uname in names:
                        declared_samplercube.add(uname)
                for uname in names:
                    if is_geometry and uname in _GEOM_SAMPLER_ALIASES:
                        canon = _GEOM_SAMPLER_ALIASES[uname]
                        declared_samplers[uname] = canon
                    elif uname in ALL_KNOWN_SAMPLERS or uname in BUFFER_ALIASES:
                        canon = BUFFER_ALIASES.get(uname, uname)
                        declared_samplers[uname] = canon
                        if "Shadow" in utype:
                            warnings.append(
                                f"Shadow sampler '{utype} {uname}' uses software depth comparison on '{canon}'."
                            )
                        elif utype != "sampler2D":
                            warnings.append(
                                f"Sampler '{utype} {uname}' normalized to sampler2D '{canon}'."
                            )
                    else:
                        declared_custom_samplers.add(uname)
                        if "custom_sampler_autobound" not in compat_tags:
                            compat_tags.append("custom_sampler_autobound")
                        warnings.append(
                            f"Custom sampler '{utype} {uname}' auto-bound to safe colortex0 fallback slot."
                        )
                continue
            # Built-in Iris uniform?
            unmapped_names: list[str] = []
            for uname in names:
                if uname in active_uniform_map:
                    declared_uniform_names.add(uname)
                else:
                    unmapped_names.append(uname)
            if not unmapped_names:
                continue
            if len(unmapped_names) < len(names):
                for uname in unmapped_names:
                    expr = _default_for_uniform_type(utype, uname)
                    custom_uniform_fallbacks.append((utype, uname, expr))
                    warnings.append(
                        f"Custom Iris uniform '{utype} {uname}' defaulted to {expr} (not yet populated in v0.4.3)."
                    )
                continue
            for uname in unmapped_names:
                expr = _default_for_uniform_type(utype, uname)
                custom_uniform_fallbacks.append((utype, uname, expr))
                warnings.append(
                    f"Custom Iris uniform '{utype} {uname}' defaulted to {expr} (not yet populated in v0.4.3)."
                )
            continue

        # Strip legacy `attribute` declarations if encountered in stray includes.
        if re.match(r"^[ \t]*attribute[ \t]+", line):
            warnings.append(f"Stripped legacy fragment attribute declaration: {line.strip()}")
            cleaned_lines.append(f"// [MRTX legacy attribute] {line.strip()}")
            continue

        # Strip varying / in declarations from vertex stage and record for mapping
        # (including comma-separated lists like `flat in vec3 upVec, sunVec, eastVec;`).
        varm = _VARYING_DECL_RE.match(line)
        if varm:
            qual = varm.group(1) or ""
            vtype = varm.group(2)
            for raw_vn in varm.group(3).split(","):
                vname = raw_vn.strip()
                if vname:
                    kept_varyings.append((qual, vtype, vname))
            continue

        cleaned_lines.append(line)

    # Convert statement-level #ifdef/#ifndef for bool spec constants into runtime `if (...)`.
    # Exclude macros that also guard top-level declarations (they remain preprocessor #defines).
    safe_const_bool_options = {
        k: v for k, v in const_bool_options.items() if k not in top_level_option_macros
    }
    cleaned_lines, converted_bool_opts = _convert_statement_level_ifdefs(
        cleaned_lines, safe_const_bool_options, warnings
    )
    body = "\n".join(cleaned_lines)

    # Upgrade legacy GLSL texture* functions, rename reserved `sampler` params,
    # and apply automatic 2D-fallback lowering for sampler3D 3D LUTs when enabled.
    body, uses_shadow2d_cmp = _rewrite_compat_samplers(body, pack_constants, expanded_source)
    if uses_shadow2d_cmp:
        compat_tags.append("shadow2d_sw_compare")

    # Lift matching vertex shader (.vsh) varying computations into fragment helper (v0.8+, fullscreen only).
    fsh_varying_names = {vn for _q, _vt, vn in kept_varyings}
    lifted_vsh = None
    vsh_computed_varyings: set[str] = set()
    if not is_geometry and use_v08_ubos and vsh_source and vsh_rel_path and pack_files is not None:
        lifted_vsh = lift_vsh_varyings(
            vsh_rel_path=vsh_rel_path,
            vsh_raw_source=vsh_source,
            pack_files=pack_files,
            fsh_expanded_source=raw_src,
            fsh_varying_names=fsh_varying_names,
            option_names=set(option_by_glsl.keys()),
        )
        warnings.extend(lifted_vsh.warnings)
        if lifted_vsh.computed_varyings:
            vsh_computed_varyings = set(lifted_vsh.computed_varyings)
            compat_tags.append("vsh_varyings_lifted")
            if lifted_vsh.sh_loop_optimized:
                compat_tags.append("sh_loop_3x4")
            for u_extra in lifted_vsh.extra_uniforms:
                if u_extra in active_uniform_map:
                    declared_uniform_names.add(u_extra)
            for s_extra in lifted_vsh.extra_samplers:
                if s_extra in declared_samplers or s_extra in declared_custom_samplers:
                    continue
                if s_extra in ALL_KNOWN_SAMPLERS or s_extra in BUFFER_ALIASES:
                    declared_samplers[s_extra] = BUFFER_ALIASES.get(s_extra, s_extra)
                else:
                    declared_custom_samplers.add(s_extra)
            vsh_helper_lowered, vsh_uses_s2d = _rewrite_compat_samplers(lifted_vsh.helper_code, pack_constants, vsh_source)
            if vsh_uses_s2d:
                uses_shadow2d_cmp = True
                if "shadow2d_sw_compare" not in compat_tags:
                    compat_tags.append("shadow2d_sw_compare")
            # Insert lifted helper right before `void main()`.
            main_pos = re.search(r"\bvoid\s+main\s*\(\s*(?:void)?\s*\)\s*\{", body)
            if main_pos:
                body = body[: main_pos.start()] + vsh_helper_lowered + "\n\n" + body[main_pos.start() :]
                if runtime_target == "universal":
                    body = _initialize_lifted_globals(body, vsh_computed_varyings)
                body = _inject_vsh_eval_call(body)
            else:
                vsh_computed_varyings.clear()
                lifted_vsh = None

    body = _rename_reserved_sampler_params(body)
    if fallback_sampler3d and (declared_sampler3d or "sampler3D" in body):
        body, did_s3d = _rewrite_sampler3d_to_2d_fallback(body, declared_sampler3d)
        if did_s3d and "sampler3d_2d_fallback" not in compat_tags:
            compat_tags.append("sampler3d_2d_fallback")
    if declared_samplercube or "samplerCube" in body:
        body, _did_cube = _rewrite_sampler3d_to_2d_fallback(body, declared_samplercube)
        body = _sub_outside_comments_and_strings(
            body, re.compile(r"\bsamplerCube\b"), lambda _m: "sampler2D", skip_preprocessor=True
        )
    # Normalize any remaining parameter/helper sampler types (sampler2DShadow / Rect / i/u sampler2D) -> sampler2D.
    body = _sub_outside_comments_and_strings(
        body,
        re.compile(r"\b(?:sampler2DShadow|sampler2DRect|sampler2DArrayShadow|samplerCubeShadow|isampler2D|usampler2D)\b"),
        lambda _m: "sampler2D",
        skip_preprocessor=True,
    )

    # Replace legacy gl_Color: linked varying for geometry passes, neutral vec4(1.0) for fullscreen.
    if re.search(r"\bgl_Color\b", _strip_comments_keep_newlines(body)):
        if is_geometry and varying_link is not None and varying_link.uses_gl_color:
            body = _sub_outside_comments_and_strings(
                body, re.compile(r"\bgl_Color\b"), lambda _m: "_mrtx_gl_Color", skip_preprocessor=True
            )
        else:
            compat_tags.append("gl_color_fallback")
            warnings.append("Replaced legacy 'gl_Color' with neutral vec4(1.0) fallback.")
            body = _sub_outside_comments_and_strings(
                body, re.compile(r"\bgl_Color\b"), lambda _m: "vec4(1.0)", skip_preprocessor=True
            )
    if is_geometry:
        if varying_link is not None and varying_link.uses_fog_frag_coord:
            body = _sub_outside_comments_and_strings(
                body, re.compile(r"\bgl_FogFragCoord\b"), lambda _m: "_mrtx_gl_FogFragCoord", skip_preprocessor=True
            )
        if re.search(r"\bat_tangent\b", _strip_comments_keep_newlines(body)):
            body = _sub_outside_comments_and_strings(
                body, re.compile(r"\bat_tangent\b"), lambda _m: "_mrtx_geom_tangent()", skip_preprocessor=True
            )
        if re.search(r"\b(?:gl_Normal|vaNormal)\b", _strip_comments_keep_newlines(body)):
            body = _sub_outside_comments_and_strings(
                body, re.compile(r"\b(?:gl_Normal|vaNormal)\b"), lambda _m: "_mrtx_geom_normal()", skip_preprocessor=True
            )
        frag_mv = "mrtx_shu.shadowModelView" if pass_stage == "shadow" else "mrtx_eu.gbufferModelView"
        frag_mv_inv = "mrtx_shu.shadowModelViewInverse" if pass_stage == "shadow" else "mrtx_eu.gbufferModelViewInverse"
        frag_proj = "mrtx_shu.shadowProjection" if pass_stage == "shadow" else "mrtx_eu.gbufferProjection"
        frag_proj_inv = "mrtx_shu.shadowProjectionInverse" if pass_stage == "shadow" else "mrtx_eu.gbufferProjectionInverse"
        frag_mat_map = {
            "gl_ModelViewMatrix": frag_mv,
            "gl_ModelViewMatrixInverse": frag_mv_inv,
            "gl_ProjectionMatrix": frag_proj,
            "gl_ProjectionMatrixInverse": frag_proj_inv,
            "gl_ModelViewProjectionMatrix": f"({frag_proj} * {frag_mv})",
            "gl_NormalMatrix": f"mat3({frag_mv})",
            "modelViewMatrix": frag_mv,
            "modelViewMatrixInverse": frag_mv_inv,
            "projectionMatrix": frag_proj,
            "projectionMatrixInverse": frag_proj_inv,
            "normalMatrix": f"mat3({frag_mv})",
        }
        body, _ = _replace_uniform_identifiers_safe(body, frag_mat_map)

    # Replace legacy GLSL 120 gl_Fog.* built-ins with MRTXFrameUniforms / standard fallbacks.
    if re.search(r"\bgl_Fog\b", _strip_comments_keep_newlines(body)):
        compat_tags.append("gl_fog_fallback")
        warnings.append("Replaced legacy 'gl_Fog.*' with MRTXFrameUniforms.fogColor / standard fog fallbacks.")
        fog_repls = [
            (r"\bgl_Fog\.color\b", "vec4(mrtx_u.fogColor.rgb, 1.0)"),
            (r"\bgl_Fog\.density\b", "0.0"),
            (r"\bgl_Fog\.start\b", "16.0"),
            (r"\bgl_Fog\.end\b", "256.0"),
            (r"\bgl_Fog\.scale\b", "(1.0 / 240.0)"),
        ]
        for fpat, frep in fog_repls:
            body = _sub_outside_comments_and_strings(
                body, re.compile(fpat), lambda _m, r=frep: r, skip_preprocessor=True
            )

    if re.search(r"\bgl_FragCoord\b", _strip_comments_keep_newlines(body)):
        compat_tags.append("gl_fragcoord_remapped")

    # General safety fix 1: clamp reinhard_inverse(rgb) denominator so rgb >= 1.0 never yields Inf -> black.
    body = re.sub(
        r"\breturn\s+([A-Za-z_][A-Za-z0-9_]*)\s*/\s*\(\s*1\.0f?\s*-\s*\1\s*\)\s*;",
        lambda rm: f"return {rm.group(1)} / max(1.0 - {rm.group(1)}, vec3(1e-3));",
        body,
    )

    # General safety fix 2: normalize hardcoded legacy desktop HDR multipliers inside final.fsh
    # (e.g., SEUS-v11 CalculateExposure *= 350.0 followed by *= 50.0 * BRIGHTNESS_LEVEL) when
    # Bedrock supplies sRGB [0..1] rather than HDR radiance pre-attenuated by gbuffers_*.
    if pass_name.lower() == "final" and "CalculateExposure" in body and re.search(r"\*=?\s*50\.0\s*\*", body):
        if "tone_gain_normalized" not in compat_tags:
            compat_tags.append("tone_gain_normalized")
        body = re.sub(r"(\bcolor(?:\.rgb)?\s*\*=\s*)350\.0f?\s*;", r"\g<1>1.0;", body)
        body = re.sub(r"(\bcolor(?:\.rgb)?\s*\*=\s*)50\.0f?(\s*\*)", r"\g<1>1.5\g<2>", body)
        warnings.append(
            "Normalized legacy desktop-HDR pre-tonemap gain (350x / 50x -> 1.0x / 1.5x) for sRGB Bedrock scene input."
        )

    # Map varyings: geometry stages use linked locations from link_varying_interface;
    # fullscreen stages map texcoord -> layout(location = 0) in vec2 and extras -> fallback globals.
    in_decls: list[str] = []
    fallback_globals: list[str] = []
    struct_fallback_varyings: list[tuple[str, str]] = []
    seen_fallback_names: set[str] = set()
    texcoord_name: str | None = None
    vec4_texcoord_aliases: list[str] = []
    if is_geometry and varying_link is not None:
        for lv in varying_link.internal_varyings:
            q_prefix = f"{lv.qualifier} " if lv.qualifier else ""
            in_decls.append(f"layout(location = {lv.location}) {q_prefix}in {lv.glsl_type} {lv.name};")
            seen_fallback_names.add(lv.name)
        for lv in varying_link.linked:
            q_prefix = f"{lv.qualifier} " if lv.qualifier else ""
            in_decls.append(f"layout(location = {lv.location}) {q_prefix}in {lv.glsl_type} {lv.name};")
            seen_fallback_names.add(lv.name)
        for ft, fn in varying_link.fsh_only:
            if fn in seen_fallback_names:
                continue
            seen_fallback_names.add(fn)
            if ft in _BUILTIN_VARYING_TYPES:
                default_expr = _default_for_varying(ft, fn)
                fallback_globals.append(f"const {ft} {fn} = {default_expr}; // unwritten varying fallback")
            else:
                struct_fallback_varyings.append((ft, fn))
        for ti in varying_link.texcoord_indices:
            body = _sub_outside_comments_and_strings(
                body,
                re.compile(rf"\bgl_TexCoord\s*\[\s*{ti}\s*\]"),
                lambda _m, idx=ti: f"_mrtx_gl_TexCoord_{idx}",
                skip_preprocessor=True,
            )
    else:
        for qual, vtype, vname in kept_varyings:
            is_uv_varying = ("texcoord" in vname.lower() or "uv" in vname.lower() or "coord" in vname.lower())
            if vtype == "vec2" and texcoord_name is None and is_uv_varying:
                texcoord_name = vname
                seen_fallback_names.add(vname)
                q_prefix = f"{qual} " if qual else ""
                in_decls.append(f"layout(location = 0) {q_prefix}in vec2 {vname};")
            elif vtype == "vec4" and is_uv_varying and texcoord_name is None:
                # Classic OptiFine packs (SEUS Renewed, SEUS v11) declare `varying vec4 texcoord;`.
                # Map to fullscreen UV vec4(_mrtx_texcoord, 0.0, 1.0) so shaders never sample (0, 0)!
                texcoord_name = "_mrtx_texcoord"
                seen_fallback_names.add("_mrtx_texcoord")
                seen_fallback_names.add(vname)
                q_prefix = f"{qual} " if qual else ""
                in_decls.append(f"layout(location = 0) {q_prefix}in vec2 _mrtx_texcoord;")
                vec4_texcoord_aliases.append(vname)
                compat_tags.append("vec4_texcoord_remapped")
            elif vname in seen_fallback_names:
                continue
            elif vtype in _BUILTIN_VARYING_TYPES:
                seen_fallback_names.add(vname)
                default_expr = _default_for_varying(vtype, vname)
                if vname in vsh_computed_varyings:
                    fallback_globals.append(f"{vtype} {vname} = {default_expr}; // lifted from .vsh")
                else:
                    fallback_globals.append(f"const {vtype} {vname} = {default_expr}; // fallback varying")
                    warnings.append(
                        f"Varying '{vtype} {vname}' has no fullscreen VS counterpart; initialized to {default_expr}."
                    )
            else:
                seen_fallback_names.add(vname)
                struct_fallback_varyings.append((vtype, vname))
                warnings.append(
                    f"Struct varying '{vtype} {vname}' has no fullscreen VS counterpart; replaced with zero-initialized global."
                )

    if vec4_texcoord_aliases:
        alias_map = {nm: f"vec4({texcoord_name}, 0.0, 1.0)" for nm in vec4_texcoord_aliases}
        body, _ = _replace_uniform_identifiers_safe(body, alias_map)

    # Append fallback globals for unmapped custom Iris uniforms (deduplicated across varyings/includes
    # and skipped only when the shader body already declares that variable in an active MC_VERSION branch,
    # e.g. Complementary's `float inIceCaves = 0.0;` under `#if MC_VERSION >= 260400 ... #else`, while
    # preserving MakeUp's `ditherShift` fallback whose non-uniform decl lives under inactive `#if MC_VERSION < 11300`).
    def _is_declared_in_active_branch(src_no_comments: str, var_name: str, mc_ver: int = 12104) -> bool:
        decl_re = re.compile(
            rf"^[ \t]*(?:const\s+|lowp\s+|mediump\s+|highp\s+)?(?:float|int|uint|bool|[iu]?vec[234]|mat[234])\s+{re.escape(var_name)}\s*(?:=|;|\[)"
        )
        mc_cmp_re = re.compile(r"MC_VERSION\s*(>=|<=|>|<|==|!=)\s*(\d+)")
        ops = {
            ">=": lambda a, b: a >= b,
            "<=": lambda a, b: a <= b,
            ">": lambda a, b: a > b,
            "<": lambda a, b: a < b,
            "==": lambda a, b: a == b,
            "!=": lambda a, b: a != b,
        }
        # Stack entries: (branch_state: True/False/None, is_mc_version: bool)
        stack: list[tuple[bool | None, bool]] = []
        brace_depth = 0
        for raw_ln in src_no_comments.split("\n"):
            st = raw_ln.strip()
            if st.startswith("#"):
                if re.match(r"^#\s*if\b", st):
                    m_mc = mc_cmp_re.search(st)
                    if m_mc and st.count("&&") == 0 and st.count("||") == 0:
                        val = ops[m_mc.group(1)](mc_ver, int(m_mc.group(2)))
                        stack.append((val, True))
                    else:
                        stack.append((None, False))
                elif re.match(r"^#\s*if(?:n?def)\b", st):
                    stack.append((None, False))
                elif re.match(r"^#\s*elif\b", st) and stack:
                    m_mc = mc_cmp_re.search(st)
                    if m_mc and st.count("&&") == 0 and st.count("||") == 0 and stack[-1][1]:
                        prev = stack[-1][0]
                        val = (not prev) and ops[m_mc.group(1)](mc_ver, int(m_mc.group(2)))
                        stack[-1] = (val, True)
                    else:
                        stack[-1] = (None, False)
                elif re.match(r"^#\s*else\b", st) and stack:
                    prev, is_mc = stack[-1]
                    stack[-1] = ((not prev) if (is_mc and prev is not None) else None, is_mc)
                elif re.match(r"^#\s*endif\b", st) and stack:
                    stack.pop()
                continue
            if brace_depth == 0 and not any(state is False for state, _ in stack):
                if decl_re.match(raw_ln):
                    return True
            brace_depth = max(0, brace_depth + raw_ln.count("{") - raw_ln.count("}"))
        return False

    body_no_comments_for_decl = _strip_comments_keep_newlines(body)
    for utype, uname, expr in custom_uniform_fallbacks:
        if uname in seen_fallback_names:
            continue
        if _is_declared_in_active_branch(body_no_comments_for_decl, uname):
            seen_fallback_names.add(uname)
            continue
        seen_fallback_names.add(uname)
        if utype in _BUILTIN_VARYING_TYPES:
            fallback_globals.append(f"const {utype} {uname} = {expr}; // fallback custom Iris uniform")
        else:
            struct_fallback_varyings.append((utype, uname))

    # Handle gl_TexCoord[0] (fullscreen fallback only; geometry passes already linked gl_TexCoord[i]).
    if not is_geometry and re.search(r"\bgl_TexCoord\s*\[\s*0\s*\]", _strip_comments_keep_newlines(body)):
        if texcoord_name is None:
            texcoord_name = "_mrtx_texcoord"
            in_decls.append("layout(location = 0) in vec2 _mrtx_texcoord;")
        body = _sub_outside_comments_and_strings(
            body,
            re.compile(r"\bgl_TexCoord\s*\[\s*0\s*\](?:\.(?:st|xy))?"),
            lambda _m, tc=texcoord_name: tc,
        )

    if not is_geometry and texcoord_name is None:
        in_decls.append("layout(location = 0) in vec2 _mrtx_texcoord;")

    # Handle gl_FragColor / gl_FragData[N] (clamped safely to Metal's 8-attachment limit 0..7).
    code_no_comments = _strip_comments_keep_newlines(body)
    uses_frag_color = bool(re.search(r"\bgl_FragColor\b", code_no_comments))
    raw_frag_data_indices = sorted({int(m.group(1)) for m in re.finditer(r"\bgl_FragData\s*\[\s*(\d+)\s*\]", code_no_comments)})
    out_decls: list[str] = []
    out_slots: dict[int, str] = {}
    if uses_frag_color:
        out_slots[0] = "mrtx_fragColor"
        body = _sub_outside_comments_and_strings(
            body, re.compile(r"\bgl_FragColor\b"), lambda _m: "mrtx_fragColor", skip_preprocessor=True
        )
    for idx in raw_frag_data_indices:
        clamped_idx = idx if idx < MAX_METAL_COLOR_ATTACHMENTS else (MAX_METAL_COLOR_ATTACHMENTS - 1)
        if idx >= MAX_METAL_COLOR_ATTACHMENTS:
            warnings.append(
                f"Pass '{pass_name}': clamped gl_FragData[{idx}] to Metal attachment limit {clamped_idx}."
            )
        var_name = out_slots.get(clamped_idx, f"mrtx_fragData_{clamped_idx}")
        out_slots[clamped_idx] = var_name
        body = _sub_outside_comments_and_strings(
            body,
            re.compile(rf"\bgl_FragData\s*\[\s*{idx}\s*\]"),
            lambda _m, v=var_name: v,
            skip_preprocessor=True,
        )
    if not out_slots and not re.search(r"\blayout\s*\([^)]*location\s*=\s*\d+[^)]*\)\s*out\b", code_no_comments):
        if not re.search(r"\bout\s+vec4\b", code_no_comments):
            out_slots[0] = "mrtx_fragColor"
    for idx in sorted(out_slots.keys()):
        out_decls.append(f"layout(location = {idx}) out vec4 {out_slots[idx]};")
    if any(idx > 0 for idx in out_slots):
        if runtime_target in ("v0.5", "v0.6", "v0.8", "universal"):
            if "mrt_v05_native" not in compat_tags:
                compat_tags.append("mrt_v05_native")
        else:
            if "mrt_single_attachment" not in compat_tags:
                compat_tags.append("mrt_single_attachment")
            warnings.append(
                f"Pass '{pass_name}' writes gl_FragData indices {sorted(out_slots.keys())}; "
                "only attachment 0 is currently bound by MRTXPackManager v0.4.4."
            )

    # Replace option references (uniform -> customParamsVec, constant -> spec const).
    option_expr_map: dict[str, str] = {}
    spec_const_decls: list[str] = []
    enum_tag_defines: list[str] = []
    used_uniform_options: list[str] = []
    used_constant_options: list[ManifestOption] = []
    code_scan = _strip_comments_keep_newlines(body)

    for glsl_name, mo in option_by_glsl.items():
        if glsl_name in top_level_option_macros:
            continue
        is_referenced = bool(re.search(rf"(?<![.\w]){re.escape(glsl_name)}\b", code_scan))
        is_conv = glsl_name in converted_bool_opts
        if not is_referenced and not is_conv and glsl_name not in seen_option_defs:
            continue

        if mo.binding == "uniform":
            vec_idx = mo.slot // 4
            comp = _XYZW[mo.slot % 4]
            expr = f"mrtx_u.customParamsVec[{vec_idx}].{comp}"
            if mo.opt_type == "int":
                expr = f"int({expr})"
            option_expr_map[glsl_name] = expr
            if is_referenced:
                used_uniform_options.append(mo.option_id)
        else:
            spec_name = f"MRTX_OPT_{mo.option_id.upper()}"
            if mo.opt_type == "bool":
                default_lit = "true" if mo.default_val else "false"
                spec_const_decls.append(
                    f"layout(constant_id = {mo.slot}) const bool {spec_name} = {default_lit};"
                )
            elif mo.opt_type == "int":
                spec_const_decls.append(
                    f"layout(constant_id = {mo.slot}) const int {spec_name} = {int(mo.default_val)};"
                )
            elif mo.opt_type == "float":
                fv = repr(float(mo.default_val))
                spec_const_decls.append(
                    f"layout(constant_id = {mo.slot}) const float {spec_name} = {fv};"
                )
            else:  # enum
                spec_const_decls.append(
                    f"layout(constant_id = {mo.slot}) const int {spec_name} = {int(mo.default_val)};"
                )
                for eidx, eval_str in enumerate(mo.enum_values):
                    if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", eval_str):
                        enum_tag_defines.append(f"#define {eval_str} {eidx}")
            option_expr_map[glsl_name] = spec_name
            if is_referenced or is_conv:
                used_constant_options.append(mo)

    body, _ = _replace_identifier_map(body, option_expr_map)
    body, _ = _rewrite_macro_rhs_symbols(body, option_expr_map)

    # Replace ONLY declared Iris built-in uniforms with MRTX UBO expressions (eu/shu/u),
    # including RHS of non-conditional #define macros (e.g. #define FRAME_TIME frameTimeCounter * ...).
    uniform_expr_map = {k: active_uniform_map[k].expr for k in declared_uniform_names if k in active_uniform_map}
    property_globals = _property_globals(uniform_expr_map, property_bindings, option_expr_map)
    body, used_iris_uniforms = _replace_uniform_identifiers_safe(body, uniform_expr_map)
    body, used_macro_uniforms = _rewrite_macro_rhs_symbols(body, uniform_expr_map)
    body = _neutralize_ubo_field_macros(body, uniform_expr_map)
    body = property_globals + body
    used_iris_uniforms |= used_macro_uniforms
    used_fallback_uniforms: list[str] = []
    for uname in sorted(used_iris_uniforms):
        um = active_uniform_map[uname]
        if um.is_fallback:
            used_fallback_uniforms.append(f"{uname}: {um.note}")
    for utype, uname, expr in custom_uniform_fallbacks:
        used_fallback_uniforms.append(f"{uname}: custom Iris uniform ({utype}) defaulted to {expr}")

    # _rewrite_macro_rhs_symbols already handled matrix aliases. A second
    # sampler rewrite here would also replace local declarations and globals.

    # Determine actually referenced samplers in deterministic order.
    code_scan = _strip_comments_keep_newlines(body)
    canon_preferred_order = [
        *(f"colortex{i}" for i in range(16)),
        "depthtex0",
        "depthtex1",
        "depthtex2",
        "noisetex",
        "shadowtex0",
        "shadowtex1",
        "shadowcolor0",
        "shadowcolor1",
    ]
    used_orig_to_canon: dict[str, str] = {}
    for orig, canon in declared_samplers.items():
        if re.search(rf"(?<![.\w]){re.escape(orig)}\b(?!\s*\()", code_scan):
            used_orig_to_canon[orig] = canon

    used_canons = set(used_orig_to_canon.values())
    if is_geometry:
        # Stable pre-optimization order. Final Metal indices follow the live manifest inputs.
        ordered_canons = ["lightmap", "gtexture"]
        for opt_g in ("normals", "specular"):
            if opt_g in used_canons:
                ordered_canons.append(opt_g)
        for c in canon_preferred_order:
            if c in used_canons and c not in ordered_canons:
                ordered_canons.append(c)
        ordered_canons.extend(sorted(c for c in used_canons if c not in ordered_canons))
    else:
        ordered_canons = [c for c in canon_preferred_order if c in used_canons]
        ordered_canons.extend(sorted(c for c in used_canons if c not in ordered_canons))

    tex_decls: list[str] = []
    input_logical_names: list[str] = []
    input_manifest_names: list[str] = []
    input_is_depth0: list[bool] = []
    input_is_depth_any: list[bool] = []
    sampler_expr_map: dict[str, str] = {}

    for tex_slot, canon in enumerate(ordered_canons):
        tex_var = f"_mrtx_tex_{canon}"
        # In MetalRTX v0.8.0 VV mode, depthtex0 binds MRTX_VVPostWaterDepth_R32F (texture2d<float>);
        # in universal / v0.4-v0.6 Standard mode, depthtex0 binds hardware depth (depth2d<float>).
        is_depth0 = (canon == "depthtex0") and (runtime_target != "v0.8")
        is_depth_any = canon in _DEPTH_SAMPLERS
        tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")

        manifest_name = canon if is_geometry else prior_buffer_outputs.get(canon, canon)
        if not is_geometry and canon not in RUNTIME_TEXTURES and canon not in prior_buffer_outputs:
            warnings.append(
                f"Pass '{pass_name}' samples '{canon}', which is not provided by MRTXPackManager v0.4.3 "
                "or written by an earlier pass."
            )
        if canon == "depthtex2" and canon not in prior_buffer_outputs:
            manifest_name = "depthtex1"
            warnings.append(
                f"Pass '{pass_name}' samples 'depthtex2'; aliased to 'depthtex1' (pre-water depth)."
            )

        input_logical_names.append(canon)
        input_manifest_names.append(manifest_name)
        input_is_depth0.append(is_depth0)
        input_is_depth_any.append(is_depth_any)

        for orig, oc in used_orig_to_canon.items():
            if oc == canon:
                sampler_expr_map[orig] = tex_var

    # Bind safe 2D fallback sampler2D slots for any lowered sampler3D LUT declarations.
    s3d_sampler_map: dict[str, str] = {}
    if fallback_sampler3d and declared_sampler3d:
        for s3d_name in sorted(declared_sampler3d):
            if not re.search(rf"(?<![.\w]){re.escape(s3d_name)}\b", code_scan):
                continue
            tex_slot = len(input_logical_names)
            tex_var = f"_mrtx_tex_s3d_{s3d_name}"
            tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")
            input_logical_names.append(f"s3d_{s3d_name}")
            # Always bind colortex0 as safe texture2d<float> fallback (never depth2d<float>).
            input_manifest_names.append("colortex0")
            input_is_depth0.append(False)
            input_is_depth_any.append(False)
            s3d_sampler_map[s3d_name] = tex_var

    # Bind safe 2D fallback sampler2D slots for any unknown/custom samplers (e.g. customNoiseTex).
    custom_sampler_map: dict[str, str] = {}
    if declared_custom_samplers:
        for cname in sorted(declared_custom_samplers):
            if not re.search(rf"(?<![.\w]){re.escape(cname)}\b", code_scan):
                continue
            tex_slot = len(input_logical_names)
            tex_var = f"_mrtx_tex_custom_{cname}"
            tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")
            input_logical_names.append(f"custom_{cname}")
            input_manifest_names.append("colortex0")
            input_is_depth0.append(False)
            input_is_depth_any.append(False)
            custom_sampler_map[cname] = tex_var

    body = _replace_sampler_map(body, sampler_expr_map)
    if s3d_sampler_map:
        body = _replace_sampler_map(body, s3d_sampler_map)
    if custom_sampler_map:
        body = _replace_sampler_map(body, custom_sampler_map)

    # Emulate GL_REPEAT on noisetex (MetalRTX linearSampler uses ClampToEdge).
    if "_mrtx_tex_noisetex" in body:
        body, did_wrap_noise = _wrap_noisetex_repeat_coords(body, "_mrtx_tex_noisetex")
        if did_wrap_noise and "noisetex_repeat_wrap" not in compat_tags:
            compat_tags.append("noisetex_repeat_wrap")

    # Neutralize SEUS-Renewed custom shadow-pass distortion & z-compression when targeting
    # undistorted live VV cascade-0 ortho shadow maps (DirLight@0x160).
    if runtime_target != "universal" and use_v08_ubos and ("shadowtex1" in used_canons or "shadowtex0" in used_canons):
        distort_pat = re.compile(
            r"^[ \t]*worldposition\.xy\s*\*=\s*0\.95f?\s*/\s*distortFactor\s*;",
            re.MULTILINE,
        )
        zmix_pat = re.compile(
            r"^[ \t]*worldposition\.z\s*=\s*mix\s*\(\s*worldposition\.z\s*,\s*0\.5f?\s*,\s*0\.8f?\s*\)\s*;",
            re.MULTILINE,
        )
        did_linear_shadow = False
        if distort_pat.search(body):
            body = distort_pat.sub("// [MRTX vv_shadow_linear_ortho] skipped shadow.vsh XY distortion", body)
            did_linear_shadow = True
        if zmix_pat.search(body):
            body = zmix_pat.sub("// [MRTX vv_shadow_linear_ortho] skipped shadow.vsh Z compression", body)
            did_linear_shadow = True
        if did_linear_shadow and "vv_shadow_linear_ortho" not in compat_tags:
            compat_tags.append("vv_shadow_linear_ortho")

    # Final catch-all sweep: guarantee ZERO unbound `uniform sampler*` lines remain anywhere in body.
    final_body_lines: list[str] = []
    auto_sampler_rewrites: dict[str, str] = {}
    in_block_c = False
    for ln in body.split("\n"):
        if in_block_c:
            if "*/" in ln:
                in_block_c = False
            final_body_lines.append(ln)
            continue
        stripped_ln = ln.lstrip()
        if not stripped_ln.startswith("//") and "/*" in _strip_comments_keep_newlines(ln):
            if "*/" not in ln:
                in_block_c = True
        um2 = _UNBOUND_SAMPLER_LINE_RE.match(ln)
        if um2:
            layout_body = um2.group("layout_body") or ""
            if not re.search(r"\bbinding\s*=", layout_body):
                raw_names = re.sub(r"/\*.*?\*/", "", um2.group("names"))
                for rn in raw_names.split(","):
                    uname = re.sub(r"\[[^\]]*\]", "", rn.strip().split("=")[0].strip())
                    if not uname:
                        continue
                    tex_slot = len(input_logical_names)
                    tex_var = f"_mrtx_tex_auto_{uname}"
                    tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")
                    canon_fb = BUFFER_ALIASES.get(uname, uname) if (uname in ALL_KNOWN_SAMPLERS or uname in BUFFER_ALIASES) else "colortex0"
                    manifest_fb = prior_buffer_outputs.get(canon_fb, canon_fb)
                    input_logical_names.append(f"auto_{uname}")
                    input_manifest_names.append(manifest_fb)
                    input_is_depth0.append(False)
                    input_is_depth_any.append(canon_fb in _DEPTH_SAMPLERS)
                    auto_sampler_rewrites[uname] = tex_var
                    if "custom_sampler_autobound" not in compat_tags:
                        compat_tags.append("custom_sampler_autobound")
                    warnings.append(
                        f"Catch-all auto-bound sampler '{uname}' to binding={tex_slot} (fallback: {manifest_fb})."
                    )
                final_body_lines.append(f"// [MRTX catch-all bound sampler] {ln.strip()}")
                continue
        final_body_lines.append(ln)
    body = "\n".join(final_body_lines)
    if auto_sampler_rewrites:
        body = _replace_sampler_map(body, auto_sampler_rewrites)

    # Insert zero-initialized struct varying fallbacks right after their struct definition so type is in scope.
    for sv_type, sv_name in struct_fallback_varyings:
        struct_def_re = re.compile(rf"(\bstruct\s+{re.escape(sv_type)}\s*\{{[^}}]*\}}\s*;)", re.DOTALL)
        if struct_def_re.search(body):
            body = struct_def_re.sub(rf"\1\n{sv_type} {sv_name}; // fallback struct varying", body, count=1)
        else:
            fallback_globals.append(f"// [MRTX unresolved struct varying] {sv_type} {sv_name};")

    # Drop `const` from any declaration now referencing dynamic mrtx_u / MRTX_OPT_.
    body = _strip_const_for_dynamic_exprs(body)

    # Inject referenced-but-undeclared OptiFine/Iris directive constants (pack value -> default).
    merged_optifine_consts: dict[str, tuple[str, str]] = {}
    merged_optifine_consts.update(OPTIFINE_DEFAULT_CONSTANTS)
    if pack_constants:
        merged_optifine_consts.update(pack_constants)
    merged_optifine_consts.update(pass_optifine_consts)

    optifine_const_decls: list[str] = []
    scan_for_consts = _strip_comments_keep_newlines(body)
    already_defined_syms = seen_fallback_names | set(declared_uniform_names) | set(declared_samplers.keys())
    already_defined_syms |= set(re.findall(r"\bconst[ \t]+(?:int|float|bool)[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*=", scan_for_consts))
    for cname, (ctype, cval) in merged_optifine_consts.items():
        if cname in option_by_glsl or cname in already_defined_syms:
            continue
        if not re.search(rf"(?<![.\w]){re.escape(cname)}\b", scan_for_consts):
            continue
        optifine_const_decls.append(f"const {ctype} {cname} = {cval}; // OptiFine directive constant")
        seen_fallback_names.add(cname)

    # Clamp bloom mix factor to [0, 1] so outlier strengths (e.g. Complementary's 10.00 Easter egg)
    # never extrapolate negatively (color * -2.52 -> black sky & cyan/yellow speckles).
    bloom_mix_re = re.compile(r"\bmix\s*\(\s*color\s*,\s*blur\s*,\s*bloomStrength\s*\)")
    if bloom_mix_re.search(_strip_comments_keep_newlines(body)):
        body = _sub_outside_comments_and_strings(
            body,
            bloom_mix_re,
            lambda _m: "mix(color, blur, clamp(bloomStrength, 0.0, 1.0))",
        )
        if "bloom_mix_clamped" not in compat_tags:
            compat_tags.append("bloom_mix_clamped")

    # Guard Photon-style c1_blend_layers when volumetric fog pass (composite) was deferred to compute:
    # prior colortex6 points at half-res deferred3 AO [0..0.5, 0..0.5], which otherwise multiplies sky
    # into a crosshair-aligned top-left pink/peach quadrant vs zero elsewhere.
    if (
        pass_name.lower() == "composite1"
        and prior_buffer_outputs
        and prior_buffer_outputs.get("colortex6", "").endswith("_deferred3")
        and "fog_transmittance" in body
    ):
        patched_vl = False
        if re.search(r"vec3\s+fog_transmittance\s*=\s*smooth_filter\s*\(\s*(?:_mrtx_tex_)?colortex6\s*,\s*uv\s*\)\s*\.rgb\s*;", body):
            body = re.sub(
                r"vec3\s+fog_transmittance\s*=\s*smooth_filter\s*\(\s*(?:_mrtx_tex_)?colortex6\s*,\s*uv\s*\)\s*\.rgb\s*;",
                "vec3 fog_transmittance = vec3(1.0); // [MRTX deferred VL fallback]",
                body,
            )
            patched_vl = True
        if re.search(r"vec3\s+fog_scattering\s*=\s*smooth_filter\s*\(\s*(?:_mrtx_tex_)?colortex7\s*,\s*uv\s*\)\s*\.rgb\s*;", body):
            body = re.sub(
                r"vec3\s+fog_scattering\s*=\s*smooth_filter\s*\(\s*(?:_mrtx_tex_)?colortex7\s*,\s*uv\s*\)\s*\.rgb\s*;",
                "vec3 fog_scattering = vec3(0.0); // [MRTX deferred VL fallback]",
                body,
            )
            patched_vl = True
        if patched_vl and "vl_fog_identity_fallback" not in compat_tags:
            compat_tags.append("vl_fog_identity_fallback")

    # Tolerance-safe float material ID comparison for RGBA16Float G-buffers (e.g. SEUS-Renewed
    # GetMaterialMask uses `if (matID == ID)` which relies on 8-bit UNORM rounding of `(id + 0.1) / 255.0`).
    matid_eq_re = re.compile(r"\bif\s*\(\s*matID\s*==\s*ID\s*\)")
    if matid_eq_re.search(_strip_comments_keep_newlines(body)):
        body = _sub_outside_comments_and_strings(
            body,
            matid_eq_re,
            lambda _m: "if (abs(matID - float(ID)) < 0.5)",
        )
        if "matid_float_tolerance" not in compat_tags:
            compat_tags.append("matid_float_tolerance")

    # Generic cutout alpha-test discard gated by specialization constant 63 (MRTX_CUTOUT_DISCARD):
    # - Opaque gbuffers_terrain PSO specializes fc63=false (dead-code eliminated by Apple Metal).
    # - Cutout gbuffers_terrain_cutout PSO specializes fc63=true (discards gtexture alpha < 0.5 even on
    #   R11F_G11F_B10F targets or targets packing material IDs into .a).
    if (
        is_geometry
        and runtime_target == "universal"
        and pass_name.lower() in ("gbuffers_terrain", "gbuffers_terrain_cutout")
        and varying_link is not None
        and "gtexture" in input_logical_names
        and not any(mo.binding == "constant" and mo.slot == CUTOUT_DISCARD_CONSTANT_ID for mo in option_by_glsl.values())
    ):
        main_m = re.search(r"\bvoid\s+main\s*\(\s*(?:void)?\s*\)\s*\{", body)
        if main_m:
            spec_const_decls.append(
                f"layout(constant_id = {CUTOUT_DISCARD_CONSTANT_ID}) const bool MRTX_CUTOUT_DISCARD = false;"
            )
            cutout_stmt = (
                "\n    if (MRTX_CUTOUT_DISCARD && texture(_mrtx_tex_gtexture, _mrtx_v_uv0).a < 0.5) discard;\n"
            )
            body = body[: main_m.end()] + cutout_stmt + body[main_m.end() :]
            if "cutout_fc63_discard" not in compat_tags:
                compat_tags.append("cutout_fc63_discard")

    # Forward packs need not store material inputs anywhere. A per-draw
    # debug selector visualizes the actual interpolants in the first output.
    if (is_geometry and runtime_target == "universal" and varying_link is not None
            and 0 in out_slots and "gtexture" in input_logical_names
            and pass_name.lower() in ("gbuffers_terrain", "gbuffers_terrain_cutout",
                                       "gbuffers_water", "gbuffers_entities", "shadow")):
        main_m = re.search(r"\bvoid\s+main\s*\(\s*(?:void)?\s*\)\s*\{", body)
        if main_m:
            in_decls.append("layout(std140, set=2, binding=3) uniform MRTXMaterialView { ivec4 draw; } _mrtx_view;")
            if pass_name.lower() == "shadow":
                stmt = "\n    if (_mrtx_view.draw.y != 0 && texture(_mrtx_tex_gtexture, _mrtx_v_uv0).a < 0.5) discard;\n"
            else:
                stmt = """
    if (_mrtx_view.draw.x > 0) {
        vec4 texel = texture(_mrtx_tex_gtexture, _mrtx_v_uv0);
        vec3 n = dot(_mrtx_v_face, _mrtx_v_face) > 1e-12 ? normalize(_mrtx_v_face) : _mrtx_geom_normal();
        if (_mrtx_view.draw.y != 0 && texel.a < 0.5) discard;
        vec3 rgb = texel.rgb;
        if (_mrtx_view.draw.x == 2) rgb = vec3(_mrtx_v_lmUV, 0.0);
        if (_mrtx_view.draw.x == 3) rgb = n * 0.5 + 0.5;
        if (_mrtx_view.draw.x == 4) {
            uint id = uint(_mrtx_view.draw.z);
            rgb = vec3(uvec3(id, id >> 8, id >> 16) & 255u) / 255.0;
        }
        MRTX_DEBUG_OUTPUT = vec4(rgb, 1.0);
        return;
    }
""".replace("MRTX_DEBUG_OUTPUT", out_slots[0])
            body = body[:main_m.end()] + stmt + body[main_m.end():]

    # Determine whether [[buffer(1)]] MRTXExtendedUniforms & [[buffer(2)]] MRTXShadowUniforms are needed.
    uses_extended_uniforms = bool(use_v08_ubos and ("mrtx_eu." in body))
    uses_shadow_uniforms = bool(
        use_v08_ubos
        and (
            ("mrtx_shu." in body)
            or bool(declared_uniform_names & SHADOW_TRIGGER_UNIFORMS)
            or bool(set(declared_samplers.keys()) & SHADOW_TRIGGER_SAMPLERS)
            or bool(used_canons & SHADOW_TRIGGER_SAMPLERS)
        )
    )

    # Assemble final Vulkan GLSL 450 source.
    header_parts: list[str] = [
        "#version 450",
        _STAGE_DEFINES if runtime_target == "universal" else "",
        f"// Patched by MetalRTX Studio v0.6.0 (pass: {pass_name}, source GLSL: {source_version}, target: {runtime_target})",
        "",
        "// Standard Iris / OptiFine built-in preprocessor macros",
        "#ifndef MC_VERSION",
        "#define MC_VERSION 12104",
        "#endif",
        "#ifndef MC_GL_VERSION",
        "#define MC_GL_VERSION 410",
        "#endif",
        "#ifndef MC_GLSL_VERSION",
        "#define MC_GLSL_VERSION 410",
        "#endif",
        "#ifndef MC_HAND_DEPTH",
        "#define MC_HAND_DEPTH 0.125",
        "#endif",
        "#ifndef MC_RENDER_QUALITY",
        "#define MC_RENDER_QUALITY 1.0",
        "#endif",
        "#ifndef MC_SHADOW_QUALITY",
        "#define MC_SHADOW_QUALITY 1.0",
        "#endif",
        # Note: Do NOT define MC_ANISOTROPIC_FILTERING when AF is disabled — OptiFine/Iris only
        # defines it when AF > 0, and packs like Complementary test `#ifdef MC_ANISOTROPIC_FILTERING`
        # to trigger their red "Important Error: disable Anisotropic Filtering" overlay.
        "#ifndef MC_FXAA_LEVEL",
        "#define MC_FXAA_LEVEL 0",
        "#endif",
        "#ifndef MC_NORMAL_MAP",
        "#define MC_NORMAL_MAP 1",
        "#endif",
        "#ifndef MC_SPECULAR_MAP",
        "#define MC_SPECULAR_MAP 1",
        "#endif",
        "#ifndef IS_IRIS",
        "#define IS_IRIS 1",
        "#endif",
        "",
        MRTX_FRAME_UNIFORMS_GLSL,
    ]
    if uses_extended_uniforms:
        header_parts.append("")
        header_parts.append(MRTX_EXTENDED_UNIFORMS_GLSL)
    if uses_shadow_uniforms:
        header_parts.append("")
        header_parts.append(MRTX_SHADOW_UNIFORMS_GLSL)
    if lifted_vsh and lifted_vsh.extra_defines:
        header_parts.append("")
        for dk, dv in sorted(lifted_vsh.extra_defines.items()):
            header_parts.append(f"#ifndef {dk}")
            header_parts.append(f"#define {dk} {dv}")
            header_parts.append("#endif")
    if uses_shadow2d_cmp:
        header_parts.append("")
        header_parts.append(_MRTX_SHADOW2D_HELPER_GLSL)
    if tex_decls:
        header_parts.append("")
        header_parts.extend(tex_decls)
    if spec_const_decls:
        header_parts.append("")
        header_parts.extend(spec_const_decls)
    if enum_tag_defines:
        header_parts.append("")
        header_parts.extend(dict.fromkeys(enum_tag_defines))
    if in_decls:
        header_parts.append("")
        header_parts.extend(in_decls)
    if out_decls:
        header_parts.append("")
        header_parts.extend(out_decls)
    if optifine_const_decls:
        header_parts.append("")
        header_parts.extend(optifine_const_decls)
    if fallback_globals:
        header_parts.append("")
        header_parts.extend(fallback_globals)
    if is_geometry:
        header_parts.append("")
        header_parts.append(_MRTX_GEOM_HELPERS_GLSL)

    final_glsl = "\n".join(header_parts) + "\n\n" + body.strip() + "\n"

    return PatchResult(
        pass_name=pass_name,
        glsl_source=final_glsl,
        source_version=source_version,
        drawbuffers=drawbuffers,
        input_logical_names=input_logical_names,
        input_manifest_names=input_manifest_names,
        input_is_depth0=input_is_depth0,
        input_is_depth_any=input_is_depth_any,
        output_targets=output_targets,
        used_uniform_options=sorted(set(used_uniform_options)),
        used_constant_options=used_constant_options,
        used_fallback_uniforms=used_fallback_uniforms,
        unsupported_extensions=unsupported_exts,
        compatibility_tags=list(dict.fromkeys(compat_tags)),
        sampler3d_names=sorted(declared_sampler3d),
        uses_extended_uniforms=uses_extended_uniforms,
        uses_shadow_uniforms=uses_shadow_uniforms,
        vsh_varyings_lifted=sorted(vsh_computed_varyings),
        is_compute_deferred=is_compute_deferred,
        warnings=warnings,
        errors=errors,
    )
