"""Lossless Iris/OptiFine GLSL compatibility (120/130/150/330) -> Vulkan GLSL 450 patcher."""

from __future__ import annotations

from dataclasses import dataclass, field
import re

from .contract import (
    ALL_KNOWN_SAMPLERS,
    BUFFER_ALIASES,
    IRIS_UNIFORM_MAP,
    MRTX_FRAME_UNIFORMS_GLSL,
    RUNTIME_TEXTURES,
)
from .properties_parser import ManifestOption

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
    r"^[ \t]*uniform[ \t]+(?:lowp|mediump|highp)?[ \t]*([A-Za-z0-9_]+)[ \t]+([^;]+);[ \t]*(?://.*)?$"
)
_VARYING_DECL_RE = re.compile(
    r"^[ \t]*(?:(flat|smooth|noperspective|centroid)[ \t]+)?(?:varying|in)[ \t]+"
    r"(?:lowp|mediump|highp)?[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]+"
    r"([A-Za-z_][A-Za-z0-9_]*)[ \t]*;[ \t]*(?://.*)?$"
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
    r"^[ \t]*const[ \t]+(?:float|int|bool)[ \t]+(?:sunPathRotation|ambientOcclusionLevel|eyeBrightnessHalflife|"
    r"centerDepthHalflife|wetnessHalflife|drynessHalflife|shadowMapResolution|shadowDistance|"
    r"noiseTextureResolution|voxelDistance|generateShadowMipmap|shadowHardwareFiltering\d*|"
    r"colortex\d+Clear|gcolorClear|gdepthClear|gnormalClear|compositeClear)[ \t]*=[^;]+;[ \t]*(?://.*)?$"
)

_DEPTH_SAMPLERS = {"depthtex0", "depthtex1", "depthtex2"}
_XYZW = ("x", "y", "z", "w")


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
    warnings: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)


def _strip_comments_keep_newlines(src: str) -> str:
    def repl(m: re.Match[str]) -> str:
        text = m.group(0)
        if text.startswith("/*"):
            return "".join("\n" if ch == "\n" else " " for ch in text)
        return " " * len(text)

    return re.sub(r"//.*?$|/\*.*?\*/", repl, src, flags=re.MULTILINE | re.DOTALL)


def _parse_drawbuffers(raw_src: str) -> list[int]:
    m = _DRAWBUFFERS_RE.search(raw_src)
    if m:
        digits = m.group(1)
        out = []
        for ch in digits:
            try:
                out.append(int(ch, 16))
            except ValueError:
                continue
        if out:
            return out
    rt = _RENDERTARGETS_RE.search(raw_src)
    if rt:
        out = []
        for part in rt.group(1).split(","):
            part = part.strip()
            if part.isdigit():
                out.append(int(part))
        if out:
            return out
    return [0]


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
    """Replace sampler identifiers in code AND `#define ALIAS <sampler>` lines (skipping #undef/#if)."""
    if not mapping:
        return code
    keys_sorted = sorted(mapping.keys(), key=len, reverse=True)
    pat = re.compile(r"(?<![.\w])(" + "|".join(re.escape(k) for k in keys_sorted) + r")\b")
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


def _rewrite_compat_samplers(code: str) -> str:
    repls = [
        (r"\btexture2DLodEXT\s*\(", "textureLod("),
        (r"\btexture2DLod\s*\(", "textureLod("),
        (r"\btexture2DGradARB\s*\(", "textureGrad("),
        (r"\btexture2DGrad\s*\(", "textureGrad("),
        (r"\btexture2DProj\s*\(", "textureProj("),
        (r"\btexture2DBias\s*\(", "texture("),
        (r"\btexture2D\s*\(", "texture("),
        (r"\btextureCube\s*\(", "texture("),
        (r"\bshadow2D\s*\(", "texture("),
    ]
    pat_list = [(re.compile(p), r) for p, r in repls]
    cur = code
    for pat, r in pat_list:
        cur = _sub_outside_comments_and_strings(cur, pat, lambda _m, rep=r: rep)
    return cur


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
) -> PatchResult:
    """Patch a preprocessed Iris/OptiFine fragment shader into Vulkan GLSL 450."""
    warnings: list[str] = []
    errors: list[str] = []
    unsupported_exts: list[str] = []

    raw_src = expanded_source.replace("\r\n", "\n").replace("\r", "\n")
    drawbuffers = _parse_drawbuffers(raw_src)
    output_targets = [f"colortex{idx}" for idx in drawbuffers]
    if len(drawbuffers) > 1:
        warnings.append(
            f"Pass '{pass_name}' writes multiple DRAWBUFFERS {drawbuffers}; "
            "MRTXPackManager v0.4.3 attaches colorAttachments[0] only, so secondary MRT outputs "
            "will be preserved in GLSL compilation and warned/trimmed in MSL post-processing."
        )

    vm = _VERSION_LINE_RE.search(raw_src)
    source_version = f"{vm.group(1)} {vm.group(2) or ''}".strip() if vm else "unspecified"

    # Identify constant bool options for brace-depth-aware #ifdef conversion.
    const_bool_options: dict[str, ManifestOption] = {
        k: v
        for k, v in option_by_glsl.items()
        if v.binding == "constant" and v.opt_type == "bool"
    }

    # Check for compute/SSBO/imageStore constructs unsupported in v0.4.3 fragment passes.
    cs_match = _COMPUTE_STORAGE_RE.search(_strip_comments_keep_newlines(raw_src))
    if cs_match:
        errors.append(
            f"Unsupported compute/storage construct '{cs_match.group(0)}' "
            "(imageLoad/imageStore/SSBO requires MetalRTX v0.5 compute support)."
        )

    # Scan preprocessor lines, extensions, declarations, varyings, and option definitions.
    declared_samplers: dict[str, str] = {}  # declared_name -> canonical name
    declared_uniform_names: set[str] = set()
    custom_uniform_fallbacks: list[tuple[str, str, str]] = []  # (utype, uname, expr)
    kept_varyings: list[tuple[str, str, str]] = []  # (qualifier, type, name)
    seen_option_defs: set[str] = set()
    top_level_option_macros: set[str] = set()
    declared_sampler3d: set[str] = set()

    # Check which option symbols appear in top-level #if/#ifdef BEFORE stripping their #define.
    body_lines = raw_src.split("\n")
    brace_d = 0
    for ln in body_lines:
        stripped = ln.strip()
        if stripped.startswith("#") and re.match(r"^#[ \t]*(?:if|ifdef|ifndef|elif)\b", stripped):
            if brace_d == 0:
                for opt_name in option_by_glsl:
                    if re.search(rf"\b{re.escape(opt_name)}\b", stripped):
                        top_level_option_macros.add(opt_name)
        else:
            co = _strip_comments_keep_newlines(ln)
            brace_d += co.count("{") - co.count("}")
            if brace_d < 0:
                brace_d = 0

    cleaned_lines: list[str] = []
    for line in body_lines:
        # Remove old #version.
        if re.match(r"^[ \t]*#[ \t]*version\b", line):
            continue

        # Handle #extension.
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
            warnings.append(f"Pass-through extension '{ext_name}: {ext_behavior}' (verify Vulkan compatibility).")
            cleaned_lines.append(line)
            continue

        # Drop Iris special const declarations (e.g. colortex0Format, sunPathRotation).
        if _CONST_FORMAT_DECL_RE.match(line) or _CONST_SPECIAL_IRIS_RE.match(line):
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

        # Strip uniform declarations for mapped samplers and built-in Iris uniforms.
        um = _UNIFORM_DECL_RE.match(line)
        if um:
            utype = um.group(1)
            names_part = um.group(2)
            names = [n.strip().split("=")[0].strip() for n in names_part.split(",")]
            if utype in ("sampler2D", "sampler2DShadow"):
                kept_names: list[str] = []
                for uname in names:
                    if uname in ALL_KNOWN_SAMPLERS or uname in BUFFER_ALIASES:
                        canon = BUFFER_ALIASES.get(uname, uname)
                        declared_samplers[uname] = canon
                        if utype == "sampler2DShadow":
                            warnings.append(f"Shadow sampler '{uname}' detected (shadow pass deferred to v0.5).")
                    else:
                        kept_names.append(uname)
                if not kept_names:
                    continue
                warnings.append(
                    f"Custom sampler '{', '.join(kept_names)}' is not provided by MRTXPackManager v0.4.3."
                )
                cleaned_lines.append(line)
                continue
            if utype == "sampler3D":
                for uname in names:
                    declared_sampler3d.add(uname)
                warnings.append(
                    f"3D LUT sampler '{', '.join(names)}' (sampler3D) is not yet provided by MRTXPackManager v0.4.3."
                )
                cleaned_lines.append(f"// [MRTX unsupported sampler3D] {line.strip()}")
                continue
            # Built-in Iris uniform?
            unmapped_names: list[str] = []
            for uname in names:
                if uname in IRIS_UNIFORM_MAP:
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

        # Strip varying / in declarations from vertex stage and record for mapping.
        varm = _VARYING_DECL_RE.match(line)
        if varm:
            qual = varm.group(1) or ""
            vtype = varm.group(2)
            vname = varm.group(3)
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

    # Upgrade legacy GLSL texture* functions and rename reserved `sampler` params.
    body = _rewrite_compat_samplers(body)
    body = _rename_reserved_sampler_params(body)

    # Map varyings: texcoord -> layout(location = 0) in vec2 <name>; extras -> fallback globals.
    in_decls: list[str] = []
    fallback_globals: list[str] = []
    struct_fallback_varyings: list[tuple[str, str]] = []
    texcoord_name: str | None = None
    for qual, vtype, vname in kept_varyings:
        if vtype == "vec2" and texcoord_name is None and (
            "texcoord" in vname.lower() or "uv" in vname.lower() or "coord" in vname.lower()
        ):
            texcoord_name = vname
            q_prefix = f"{qual} " if qual else ""
            in_decls.append(f"layout(location = 0) {q_prefix}in vec2 {vname};")
        elif vtype in _BUILTIN_VARYING_TYPES:
            default_expr = _default_for_varying(vtype, vname)
            fallback_globals.append(f"const {vtype} {vname} = {default_expr}; // fallback varying")
            warnings.append(
                f"Varying '{vtype} {vname}' has no fullscreen VS counterpart; initialized to {default_expr}."
            )
        else:
            struct_fallback_varyings.append((vtype, vname))
            warnings.append(
                f"Struct varying '{vtype} {vname}' has no fullscreen VS counterpart; replaced with zero-initialized global."
            )

    # Append fallback globals for unmapped custom Iris uniforms.
    seen_custom_u: set[str] = set()
    for utype, uname, expr in custom_uniform_fallbacks:
        if uname in seen_custom_u:
            continue
        seen_custom_u.add(uname)
        if utype in _BUILTIN_VARYING_TYPES:
            fallback_globals.append(f"const {utype} {uname} = {expr}; // fallback custom Iris uniform")
        else:
            struct_fallback_varyings.append((utype, uname))

    # Handle gl_TexCoord[0].
    if re.search(r"\bgl_TexCoord\s*\[\s*0\s*\]", _strip_comments_keep_newlines(body)):
        if texcoord_name is None:
            texcoord_name = "_mrtx_texcoord"
            in_decls.append("layout(location = 0) in vec2 _mrtx_texcoord;")
        body = _sub_outside_comments_and_strings(
            body,
            re.compile(r"\bgl_TexCoord\s*\[\s*0\s*\](?:\.(?:st|xy))?"),
            lambda _m, tc=texcoord_name: tc,
        )
        # If someone wrote gl_TexCoord[0].st after .pq or vec4 context, remaining bare matched above.

    if texcoord_name is None:
        in_decls.append("layout(location = 0) in vec2 _mrtx_texcoord;")

    # Handle gl_FragColor / gl_FragData[N].
    code_no_comments = _strip_comments_keep_newlines(body)
    uses_frag_color = bool(re.search(r"\bgl_FragColor\b", code_no_comments))
    frag_data_indices = sorted({int(m.group(1)) for m in re.finditer(r"\bgl_FragData\s*\[\s*(\d+)\s*\]", code_no_comments)})
    out_decls: list[str] = []
    out_slots: set[int] = set()
    if uses_frag_color:
        out_slots.add(0)
        body = _sub_outside_comments_and_strings(
            body, re.compile(r"\bgl_FragColor\b"), lambda _m: "mrt_out_0"
        )
    for idx in frag_data_indices:
        out_slots.add(idx)
        body = _sub_outside_comments_and_strings(
            body,
            re.compile(rf"\bgl_FragData\s*\[\s*{idx}\s*\]"),
            lambda _m, i=idx: f"mrt_out_{i}",
        )
    if not out_slots and not re.search(r"\blayout\s*\([^)]*location\s*=\s*\d+[^)]*\)\s*out\b", code_no_comments):
        # Preserve shaders that declare custom `out vec4` already; otherwise default slot 0.
        if not re.search(r"\bout\s+vec4\b", code_no_comments):
            out_slots.add(0)
    for idx in sorted(out_slots):
        out_decls.append(f"layout(location = {idx}) out vec4 mrt_out_{idx};")
    if any(idx > 0 for idx in out_slots):
        warnings.append(
            f"Pass '{pass_name}' writes gl_FragData indices {sorted(out_slots)}; "
            "only attachment 0 is currently bound by MRTXPackManager v0.4.3."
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

    # Replace ONLY declared Iris built-in uniforms with MRTXFrameUniforms UBO expressions.
    uniform_expr_map = {k: IRIS_UNIFORM_MAP[k].expr for k in declared_uniform_names if k in IRIS_UNIFORM_MAP}
    body, used_iris_uniforms = _replace_uniform_identifiers_safe(body, uniform_expr_map)
    used_fallback_uniforms: list[str] = []
    for uname in sorted(used_iris_uniforms):
        um = IRIS_UNIFORM_MAP[uname]
        if um.is_fallback:
            used_fallback_uniforms.append(f"{uname}: {um.note}")
    for utype, uname, expr in custom_uniform_fallbacks:
        used_fallback_uniforms.append(f"{uname}: custom Iris uniform ({utype}) defaulted to {expr}")

    # Rewrite RHS of `#define ALIAS <matrix_uniform>` lines ONLY (e.g. combined_projection_matrix_inverse -> gbufferProjectionInverse).
    # Never expand short/common names like view_pixel_size that also appear as local variable names.
    long_uniform_map = {
        k: IRIS_UNIFORM_MAP[k].expr
        for k in declared_uniform_names
        if k in IRIS_UNIFORM_MAP and k.startswith(("gbuffer", "shadow", "dhProjection"))
    }
    if long_uniform_map:
        body = _replace_sampler_map(body, long_uniform_map)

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
        if re.search(rf"(?<![.\w]){re.escape(orig)}\b", code_scan):
            used_orig_to_canon[orig] = canon

    used_canons = set(used_orig_to_canon.values())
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
        is_depth0 = canon == "depthtex0"
        is_depth_any = canon in _DEPTH_SAMPLERS
        # Use combined sampler2D in Vulkan GLSL 450 so user-defined helper functions
        # accepting `sampler2D` (e.g. cas_filter, get_closest_fragment) compile cleanly.
        # msl_compiler.py rewrites emitted samplers to shared [[sampler(0)]] / [[sampler(1)]].
        tex_decls.append(f"layout(set = 0, binding = {tex_slot}) uniform sampler2D {tex_var};")

        manifest_name = prior_buffer_outputs.get(canon, canon)
        if canon not in RUNTIME_TEXTURES and canon not in prior_buffer_outputs:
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

    body = _replace_sampler_map(body, sampler_expr_map)

    # Insert zero-initialized struct varying fallbacks right after their struct definition so type is in scope.
    for sv_type, sv_name in struct_fallback_varyings:
        struct_def_re = re.compile(rf"(\bstruct\s+{re.escape(sv_type)}\s*\{{[^}}]*\}}\s*;)", re.DOTALL)
        if struct_def_re.search(body):
            body = struct_def_re.sub(rf"\1\n{sv_type} {sv_name}; // fallback struct varying", body, count=1)
        else:
            fallback_globals.append(f"// [MRTX unresolved struct varying] {sv_type} {sv_name};")

    # Drop `const` from any declaration now referencing dynamic mrtx_u / MRTX_OPT_.
    body = _strip_const_for_dynamic_exprs(body)

    # Assemble final Vulkan GLSL 450 source.
    header_parts: list[str] = [
        "#version 450",
        f"// Patched by MetalRTX Studio v0.2 (pass: {pass_name}, source GLSL: {source_version})",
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
        "#ifndef MC_ANISOTROPIC_FILTERING",
        "#define MC_ANISOTROPIC_FILTERING 0",
        "#endif",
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
    if fallback_globals:
        header_parts.append("")
        header_parts.extend(fallback_globals)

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
        warnings=warnings,
        errors=errors,
    )
