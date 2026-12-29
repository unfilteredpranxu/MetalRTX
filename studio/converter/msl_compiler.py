"""Native toolchain runner (glslangValidator -> spirv-opt -> spirv-cross) & MSL post-processor."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from .auto_repair import MAX_REPAIR_ITERATIONS, diagnostic_context, repair_glsl_errors
from .contract import (
    ATLAS_SAMPLER_SLOT,
    DEFAULT_RUNTIME_TARGET,
    EXTENDED_UNIFORMS_BUFFER_SLOT,
    FRAME_UNIFORMS_BUFFER_SLOT,
    LINEAR_SAMPLER_SLOT,
    MAX_METAL_COLOR_ATTACHMENTS,
    MRTX_EXTENDED_UNIFORMS_MSL,
    MRTX_FRAME_UNIFORMS_MSL,
    MRTX_FULLSCREEN_VS_MSL,
    MRTX_MRT_STRUCT_NAME,
    MRTX_RENDERCHUNK_VGLOBAL_MSL,
    MRTX_SHADOW_UNIFORMS_MSL,
    NEAREST_SAMPLER_SLOT,
    SHADOW_UNIFORMS_BUFFER_SLOT,
    VERT_BEDROCK_GLOBAL_BUFFER_SLOT,
    VERT_EXTENDED_UNIFORMS_BUFFER_SLOT,
    VERT_FRAME_UNIFORMS_BUFFER_SLOT,
    VERT_SHADOW_UNIFORMS_BUFFER_SLOT,
)
from .glsl_patcher import PatchResult, VertexPatchResult

_DEPTH_HELPERS_MSL = """
static inline float4 mrtx_sample_depth(depth2d<float> d, sampler s, float2 uv) {
    float v = d.sample(s, uv);
    return float4(v, v, v, 1.0);
}

static inline float4 mrtx_read_depth(depth2d<float> d, uint2 coord) {
    float v = d.read(coord);
    return float4(v, v, v, 1.0);
}
""".strip()

_SAFE_MATH_HELPERS_MSL = """
static inline float _mrtx_clean1(float x) {
    uint b = as_type<uint>(x);
    return ((b & 0x7F800000u) == 0x7F800000u) ? 0.0f : clamp(x, -65000.0f, 65000.0f);
}
static inline float2 _mrtx_clean2(float2 v) {
    uint2 b = as_type<uint2>(v);
    return clamp(select(v, float2(0.0f), (b & 0x7F800000u) == 0x7F800000u), float2(-65000.0f), float2(65000.0f));
}
static inline float3 _mrtx_clean3(float3 v) {
    uint3 b = as_type<uint3>(v);
    return clamp(select(v, float3(0.0f), (b & 0x7F800000u) == 0x7F800000u), float3(-65000.0f), float3(65000.0f));
}
static inline float4 _mrtx_clean4(float4 v) {
    uint4 b = as_type<uint4>(v);
    return clamp(select(v, float4(0.0f), (b & 0x7F800000u) == 0x7F800000u), float4(-65000.0f), float4(65000.0f));
}
// Fast-math-proof IEEE-754 bitmask NaN/Inf sanitizer + FP16-safe clamp (prevents RGBA16F overflow to Inf).
static inline float4 _mrtx_finite4(float4 v) {
    uint4 bits = as_type<uint4>(v);
    bool4 bad = ((bits & 0x7F800000u) == 0x7F800000u);
    float4 clean = select(v, float4(0.0f, 0.0f, 0.0f, 1.0f), bad);
    return clamp(clean, float4(-65000.0f), float4(65000.0f));
}
static inline float  _mrtx_powr(float a, float b)   { return exp2(clamp(_mrtx_clean1(b) * log2(clamp(_mrtx_clean1(a), 1e-5f, 65000.0f)), -80.0f, 15.0f)); }
static inline float2 _mrtx_powr(float2 a, float2 b) { return exp2(clamp(_mrtx_clean2(b) * log2(clamp(_mrtx_clean2(a), float2(1e-5f), float2(65000.0f))), float2(-80.0f), float2(15.0f))); }
static inline float3 _mrtx_powr(float3 a, float3 b) { return exp2(clamp(_mrtx_clean3(b) * log2(clamp(_mrtx_clean3(a), float3(1e-5f), float3(65000.0f))), float3(-80.0f), float3(15.0f))); }
static inline float4 _mrtx_powr(float4 a, float4 b) { return exp2(clamp(_mrtx_clean4(b) * log2(clamp(_mrtx_clean4(a), float4(1e-5f), float4(65000.0f))), float4(-80.0f), float4(15.0f))); }
static inline float2 _mrtx_powr(float2 a, float b)  { return exp2(clamp(float2(_mrtx_clean1(b)) * log2(clamp(_mrtx_clean2(a), float2(1e-5f), float2(65000.0f))), float2(-80.0f), float2(15.0f))); }
static inline float3 _mrtx_powr(float3 a, float b)  { return exp2(clamp(float3(_mrtx_clean1(b)) * log2(clamp(_mrtx_clean3(a), float3(1e-5f), float3(65000.0f))), float3(-80.0f), float3(15.0f))); }
static inline float4 _mrtx_powr(float4 a, float b)  { return exp2(clamp(float4(_mrtx_clean1(b)) * log2(clamp(_mrtx_clean4(a), float4(1e-5f), float4(65000.0f))), float4(-80.0f), float4(15.0f))); }
// Preserve signed infinity for optical depth: exp(-infinity) tends to
// zero. Sanitize NaNs only after bounding the exponent, including vector lanes.
static inline float  _mrtx_exp(float x)   { return exp(_mrtx_clean1(clamp(x, -80.0f, 10.0f))); }
static inline float2 _mrtx_exp(float2 x)  { return exp(_mrtx_clean2(clamp(x, float2(-80.0f), float2(10.0f)))); }
static inline float3 _mrtx_exp(float3 x)  { return exp(_mrtx_clean3(clamp(x, float3(-80.0f), float3(10.0f)))); }
static inline float4 _mrtx_exp(float4 x)  { return exp(_mrtx_clean4(clamp(x, float4(-80.0f), float4(10.0f)))); }
static inline float  _mrtx_exp2(float x)  { return exp2(_mrtx_clean1(clamp(x, -80.0f, 15.0f))); }
static inline float2 _mrtx_exp2(float2 x) { return exp2(_mrtx_clean2(clamp(x, float2(-80.0f), float2(15.0f)))); }
static inline float3 _mrtx_exp2(float3 x) { return exp2(_mrtx_clean3(clamp(x, float3(-80.0f), float3(15.0f)))); }
static inline float4 _mrtx_exp2(float4 x) { return exp2(_mrtx_clean4(clamp(x, float4(-80.0f), float4(15.0f)))); }
static inline float  _mrtx_sqrt(float x)   { return sqrt(max(_mrtx_clean1(x), 0.0f)); }
static inline float2 _mrtx_sqrt(float2 x)  { return sqrt(max(_mrtx_clean2(x), float2(0.0f))); }
static inline float3 _mrtx_sqrt(float3 x)  { return sqrt(max(_mrtx_clean3(x), float3(0.0f))); }
static inline float4 _mrtx_sqrt(float4 x)  { return sqrt(max(_mrtx_clean4(x), float4(0.0f))); }
static inline float  _mrtx_rsqrt(float x)  { return rsqrt(max(_mrtx_clean1(x), 1e-8f)); }
static inline float2 _mrtx_rsqrt(float2 x) { return rsqrt(max(_mrtx_clean2(x), float2(1e-8f))); }
static inline float3 _mrtx_rsqrt(float3 x) { return rsqrt(max(_mrtx_clean3(x), float3(1e-8f))); }
static inline float4 _mrtx_rsqrt(float4 x) { return rsqrt(max(_mrtx_clean4(x), float4(1e-8f))); }
static inline float2 _mrtx_norm(float2 v) { float2 c = _mrtx_clean2(v); float l = dot(c, c); return (l > 1e-8f) ? (c * rsqrt(l)) : float2(0.0f); }
static inline float3 _mrtx_norm(float3 v) { float3 c = _mrtx_clean3(v); float l = dot(c, c); return (l > 1e-8f) ? (c * rsqrt(l)) : float3(0.0f, 0.0f, 1.0f); }
static inline float4 _mrtx_norm(float4 v) { float4 c = _mrtx_clean4(v); float l = dot(c, c); return (l > 1e-8f) ? (c * rsqrt(l)) : float4(0.0f, 0.0f, 0.0f, 1.0f); }
static inline float  _mrtx_log(float x)   { return log(clamp(_mrtx_clean1(x), 1e-6f, 65000.0f)); }
static inline float2 _mrtx_log(float2 x)  { return log(clamp(_mrtx_clean2(x), float2(1e-6f), float2(65000.0f))); }
static inline float3 _mrtx_log(float3 x)  { return log(clamp(_mrtx_clean3(x), float3(1e-6f), float3(65000.0f))); }
static inline float4 _mrtx_log(float4 x)  { return log(clamp(_mrtx_clean4(x), float4(1e-6f), float4(65000.0f))); }
static inline float  _mrtx_log2(float x)  { return log2(clamp(_mrtx_clean1(x), 1e-6f, 65000.0f)); }
static inline float2 _mrtx_log2(float2 x) { return log2(clamp(_mrtx_clean2(x), float2(1e-6f), float2(65000.0f))); }
static inline float3 _mrtx_log2(float3 x) { return log2(clamp(_mrtx_clean3(x), float3(1e-6f), float3(65000.0f))); }
static inline float4 _mrtx_log2(float4 x) { return log2(clamp(_mrtx_clean4(x), float4(1e-6f), float4(65000.0f))); }
static inline float  _mrtx_acos(float x)  { return acos(clamp(_mrtx_clean1(x), -1.0f, 1.0f)); }
static inline float2 _mrtx_acos(float2 x) { return acos(clamp(_mrtx_clean2(x), float2(-1.0f), float2(1.0f))); }
static inline float3 _mrtx_acos(float3 x) { return acos(clamp(_mrtx_clean3(x), float3(-1.0f), float3(1.0f))); }
static inline float4 _mrtx_acos(float4 x) { return acos(clamp(_mrtx_clean4(x), float4(-1.0f), float4(1.0f))); }
static inline float  _mrtx_asin(float x)  { return asin(clamp(_mrtx_clean1(x), -1.0f, 1.0f)); }
static inline float2 _mrtx_asin(float2 x) { return asin(clamp(_mrtx_clean2(x), float2(-1.0f), float2(1.0f))); }
static inline float3 _mrtx_asin(float3 x) { return asin(clamp(_mrtx_clean3(x), float3(-1.0f), float3(1.0f))); }
static inline float4 _mrtx_asin(float4 x) { return asin(clamp(_mrtx_clean4(x), float4(-1.0f), float4(1.0f))); }
""".strip()


def _rewrite_safe_math(code: str) -> str:
    """Replace Metal math ops that yield NaN/Inf on negative/zero/overflow inputs with safe inline helpers."""
    code = re.sub(r"\bfast::powr\s*\(", "_mrtx_powr(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])powr\s*\(", "_mrtx_powr(", code)
    code = re.sub(r"\bfast::pow\s*\(", "_mrtx_powr(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])pow\s*\(", "_mrtx_powr(", code)
    code = re.sub(r"\bfast::exp2\s*\(", "_mrtx_exp2(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])exp2\s*\(", "_mrtx_exp2(", code)
    code = re.sub(r"\bfast::exp\s*\(", "_mrtx_exp(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])exp\s*\(", "_mrtx_exp(", code)
    code = re.sub(r"\bfast::inversesqrt\s*\(", "_mrtx_rsqrt(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])inversesqrt\s*\(", "_mrtx_rsqrt(", code)
    code = re.sub(r"\bfast::rsqrt\s*\(", "_mrtx_rsqrt(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])rsqrt\s*\(", "_mrtx_rsqrt(", code)
    code = re.sub(r"\bfast::sqrt\s*\(", "_mrtx_sqrt(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])sqrt\s*\(", "_mrtx_sqrt(", code)
    code = re.sub(r"\bfast::normalize\s*\(", "_mrtx_norm(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])normalize\s*\(", "_mrtx_norm(", code)
    code = re.sub(r"\bfast::log2\s*\(", "_mrtx_log2(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])log2\s*\(", "_mrtx_log2(", code)
    code = re.sub(r"\bfast::log\s*\(", "_mrtx_log(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])log\s*\(", "_mrtx_log(", code)
    code = re.sub(r"\bfast::acos\s*\(", "_mrtx_acos(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])acos\s*\(", "_mrtx_acos(", code)
    code = re.sub(r"\bfast::asin\s*\(", "_mrtx_asin(", code)
    code = re.sub(r"(?<![A-Za-z0-9_:])asin\s*\(", "_mrtx_asin(", code)
    return code


@dataclass
class ToolchainInfo:
    glslang_path: str | None
    spirv_opt_path: str | None
    spirv_cross_path: str | None

    @property
    def can_compile(self) -> bool:
        return bool(self.glslang_path and self.spirv_cross_path)


@dataclass
class CompiledPassResult:
    pass_name: str
    fragment_function: str
    shader_rel_path: str
    msl_source: str
    spv_raw_bytes: int
    spv_opt_bytes: int
    spirv_opt_used: bool
    vertex_function: str = "mrtx_fullscreen_vs"
    is_mrt: bool = False
    mrt_color_slots: list[int] = field(default_factory=lambda: [0])
    repairs_applied: list[str] = field(default_factory=list)
    repair_notes: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)


class CompileError(Exception):
    """Raised when glslang, spirv-opt, or spirv-cross fails for a pass."""


def detect_toolchain() -> ToolchainInfo:
    def locate(name: str) -> str | None:
        if getattr(sys, "frozen", False):
            bundled = Path(sys._MEIPASS) / f"{name}.exe"
            if bundled.is_file():
                return str(bundled)
        return shutil.which(name)

    glslang_path = locate("glslangValidator") or locate("glslang")
    spirv_opt_path = locate("spirv-opt")
    spirv_cross_path = locate("spirv-cross")
    return ToolchainInfo(
        glslang_path=glslang_path,
        spirv_opt_path=spirv_opt_path,
        spirv_cross_path=spirv_cross_path,
    )


def _run_tool(command: list[str]) -> subprocess.CompletedProcess[str]:
    flags = subprocess.CREATE_NO_WINDOW if sys.platform == "win32" else 0
    return subprocess.run(command, capture_output=True, text=True, errors="replace", creationflags=flags)


def _find_matching_brace(text: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(text)):
        ch = text[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def _strip_struct_block(text: str, struct_name: str) -> str:
    pat = re.compile(rf"\bstruct\s+{re.escape(struct_name)}\s*\{{")
    while True:
        m = pat.search(text)
        if not m:
            break
        open_idx = m.end() - 1
        close_idx = _find_matching_brace(text, open_idx)
        if close_idx == -1:
            break
        end_idx = close_idx + 1
        while end_idx < len(text) and text[end_idx] in " \t\r\n;":
            if text[end_idx] == ";":
                end_idx += 1
                break
            end_idx += 1
        text = text[: m.start()] + text[end_idx:]
    return text


def _strip_color_attrs_from_struct(text: str, struct_name: str) -> str:
    """Keep struct main0_out intact while removing [[color(N)]] attributes from members."""
    pat = re.compile(rf"\bstruct\s+{re.escape(struct_name)}\s*\{{")
    m = pat.search(text)
    if not m:
        return text
    open_idx = m.end() - 1
    close_idx = _find_matching_brace(text, open_idx)
    if close_idx == -1:
        return text
    inner = text[open_idx + 1 : close_idx]
    inner_clean = re.sub(r"\s*\[\[color\(\d+\)\]\]", "", inner)
    return text[: open_idx + 1] + inner_clean + text[close_idx:]


def _rewrite_custom_params_vec(msl: str) -> str:
    """Map mrtx_u.customParamsVec[k].x/y/z/w -> mrtx_u.customParams[k*4 + idx]."""
    comp_map = {"x": 0, "y": 1, "z": 2, "w": 3}

    def repl(m: re.Match[str]) -> str:
        vec_idx = int(m.group(1))
        comp = comp_map[m.group(2)]
        return f"customParams[{vec_idx * 4 + comp}]"

    return re.sub(r"customParamsVec\[(\d+)\]\.([xyzw])\b", repl, msl)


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


def _rewrite_depth0_samples(msl: str, depth0_var_names: list[str]) -> str:
    """Rewrite depthtex0 sample()/read() calls using balanced paren matching (handles level(0.0), etc.)."""
    out = msl
    for var in depth0_var_names:
        call_re = re.compile(rf"\b{re.escape(var)}\.(sample|read)\s*\(")
        parts: list[str] = []
        pos = 0
        while True:
            m = call_re.search(out, pos)
            if not m:
                parts.append(out[pos:])
                break
            parts.append(out[pos : m.start()])
            kind = m.group(1)
            open_p = m.end() - 1
            depth = 0
            close_p = -1
            for i in range(open_p, len(out)):
                if out[i] == "(":
                    depth += 1
                elif out[i] == ")":
                    depth -= 1
                    if depth == 0:
                        close_p = i
                        break
            if close_p == -1:
                parts.append(out[m.start() :])
                break
            args = _split_top_level_args(out[open_p + 1 : close_p])
            if kind == "sample" and len(args) >= 2:
                parts.append(f"mrtx_sample_depth({var}, {args[0]}, {args[1]})")
            elif kind == "read" and len(args) >= 1:
                parts.append(f"mrtx_read_depth({var}, {args[0]})")
            else:
                parts.append(out[m.start() : close_p + 1])
            pos = close_p + 1
        out = "".join(parts)
    return out


def _promote_to_float4(expr: str, ftype: str) -> str:
    if ftype == "float3":
        return f"float4({expr}, 1.0)"
    if ftype == "float2":
        return f"float4({expr}, 0.0, 1.0)"
    if ftype == "float":
        return f"float4({expr}, {expr}, {expr}, 1.0)"
    return expr


def _normalize_function_signature(
    msl: str,
    frag_name: str,
    patch: PatchResult,
    warnings: list[str],
    *,
    runtime_target: str = DEFAULT_RUNTIME_TARGET,
    is_final: bool = False,
) -> tuple[str, list[str], bool, list[int]]:
    """Patch main0 -> frag_name, exact FullscreenOut stage_in, buffer/texture/sampler slots, and v0.5 MRT."""
    frag_re = re.compile(r"\bfragment\s+(main0_out|float4)\s+main0\s*\((.*?)\)\s*\{", re.DOTALL)
    m = frag_re.search(msl)
    if not m:
        raise CompileError(
            f"Pass '{patch.pass_name}': could not locate generated fragment entry point 'main0' in SPIRV-Cross MSL output."
        )

    ret_type = m.group(1)
    raw_params = m.group(2)
    body_open = m.end() - 1
    body_close = _find_matching_brace(msl, body_open)
    if body_close == -1:
        raise CompileError(f"Pass '{patch.pass_name}': unbalanced braces in SPIRV-Cross MSL output.")
    body = msl[body_open + 1 : body_close]

    # Parse fragment parameter list cleanly.
    params = [p.strip() for p in raw_params.split(",") if p.strip()]
    new_params: list[str] = ["FullscreenOut in [[stage_in]]"]
    pos_inject_lines: list[str] = []
    depth0_var_names: list[str] = []
    has_ubo_param = False
    has_eu_param = False
    has_shu_param = False

    # Build map from texture logical name -> (slot, is_depth0, is_depth_any)
    tex_slot_lookup = {
        f"_mrtx_tex_{canon}": (idx, patch.input_is_depth0[idx], patch.input_is_depth_any[idx])
        for idx, canon in enumerate(patch.input_logical_names)
    }
    sampler_rewrites: dict[str, str] = {}
    need_lin_samp = False
    need_near_samp = False

    pos_param_re = re.compile(r"\b(float4|half4)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[position\]\]")

    for p in params:
        if "[[stage_in]]" in p:
            continue
        pm_pos = pos_param_re.search(p)
        if pm_pos:
            ptype, pname = pm_pos.group(1), pm_pos.group(2)
            if ptype == "half4":
                pos_inject_lines.append(f"    half4 {pname} = half4(in.position);")
            else:
                pos_inject_lines.append(f"    float4 {pname} = in.position;")
            continue
        if "[[position]]" in p:
            pm_any = re.search(r"([A-Za-z_][A-Za-z0-9_]*)\s*\[\[position\]\]", p)
            if pm_any:
                pos_inject_lines.append(f"    float4 {pm_any.group(1)} = in.position;")
            continue
        if "MRTXExtendedUniforms" in p:
            has_eu_param = True
            pm = re.search(r"MRTXExtendedUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            ubo_var = pm.group(1) if pm else "mrtx_eu"
            new_params.append(f"constant MRTXExtendedUniforms& {ubo_var} [[buffer({EXTENDED_UNIFORMS_BUFFER_SLOT})]]")
            continue
        if "MRTXShadowUniforms" in p:
            has_shu_param = True
            pm = re.search(r"MRTXShadowUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            ubo_var = pm.group(1) if pm else "mrtx_shu"
            new_params.append(f"constant MRTXShadowUniforms& {ubo_var} [[buffer({SHADOW_UNIFORMS_BUFFER_SLOT})]]")
            continue
        if "[[buffer(" in p or "MRTXFrameUniforms" in p:
            has_ubo_param = True
            pm = re.search(r"MRTXFrameUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            ubo_var = pm.group(1) if pm else "mrtx_u"
            new_params.append(f"constant MRTXFrameUniforms& {ubo_var} [[buffer({FRAME_UNIFORMS_BUFFER_SLOT})]]")
            continue
        if "_mrtx_lin_samp" in p:
            need_lin_samp = True
            continue
        if "_mrtx_near_samp" in p:
            need_near_samp = True
            continue
        if "texture2d<" in p:
            tm = re.search(r"texture2d<float>\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            tvar = tm.group(1) if tm else None
            if tvar and tvar in tex_slot_lookup:
                slot, is_depth0, _is_depth_any = tex_slot_lookup[tvar]
                if is_depth0:
                    new_params.append(f"depth2d<float> {tvar} [[texture({slot})]]")
                    depth0_var_names.append(tvar)
                else:
                    new_params.append(f"texture2d<float> {tvar} [[texture({slot})]]")
                continue
            new_params.append(p)
            continue
        if "sampler " in p:
            sm = re.search(r"sampler\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            svar = sm.group(1) if sm else None
            if svar and svar.endswith("Smplr"):
                base_tex = svar[: -len("Smplr")]
                meta = tex_slot_lookup.get(base_tex)
                if meta and meta[2]:
                    sampler_rewrites[svar] = "_mrtx_near_samp"
                    need_near_samp = True
                else:
                    sampler_rewrites[svar] = "_mrtx_lin_samp"
                    need_lin_samp = True
                continue
            new_params.append(p)
            continue
        new_params.append(p)

    if need_lin_samp:
        new_params.append(f"sampler _mrtx_lin_samp [[sampler({LINEAR_SAMPLER_SLOT})]]")
    if need_near_samp:
        new_params.append(f"sampler _mrtx_near_samp [[sampler({NEAREST_SAMPLER_SLOT})]]")

    if not has_ubo_param:
        new_params.append(f"constant MRTXFrameUniforms& mrtx_u [[buffer({FRAME_UNIFORMS_BUFFER_SLOT})]]")
    if patch.uses_extended_uniforms and not has_eu_param:
        new_params.append(f"constant MRTXExtendedUniforms& mrtx_eu [[buffer({EXTENDED_UNIFORMS_BUFFER_SLOT})]]")
    if patch.uses_shadow_uniforms and not has_shu_param:
        new_params.append(f"constant MRTXShadowUniforms& mrtx_shu [[buffer({SHADOW_UNIFORMS_BUFFER_SLOT})]]")
    emit_eu_struct = patch.uses_extended_uniforms or has_eu_param
    emit_shu_struct = patch.uses_shadow_uniforms or has_shu_param

    # Remap ALL SPIRV-Cross stage_in varying fields (including [[center_no_perspective]], [[flat]],
    # texCoord, _mrtx_texcoord, etc.) -> FullscreenOut's `in.uv`.
    in_struct_m = re.search(r"struct\s+main0_in\s*\{(.*?)\};", msl, re.DOTALL)
    if in_struct_m:
        field_names = re.findall(
            r"\b(?:float[234]?|half[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[user\(locn\d+\)[^\]]*\]\]",
            in_struct_m.group(1),
        )
        for fn in field_names:
            if fn not in ("uv", "position"):
                body = re.sub(rf"(?<![A-Za-z0-9_.])in\.{re.escape(fn)}\b", "in.uv", body)
    # Catch-all: rewrite any leftover `in.<alias>` UV references (e.g., `in.texCoord`) not declared in FullscreenOut.
    body = re.sub(
        r"(?<![A-Za-z0-9_.])in\.(?!uv\b|position\b)([A-Za-z_][A-Za-z0-9_]*)\b",
        "in.uv",
        body,
    )

    # Handle main0_out safely:
    # NEVER strip struct main0_out or `main0_out out = {};` when the body writes to `out.<member>`.
    # Strip [[color(N)]] attributes from struct main0_out always.
    # In v0.5 mode (for non-final passes with >= 2 targets), emit struct MRTXFragOut { float4 colorN [[color(N)]]; ... }.
    keep_main0_out_struct = False
    is_mrt = False
    mrt_color_slots: list[int] = [0]
    mrt_struct_decl = ""
    frag_ret_type = "float4"

    if ret_type == "main0_out":
        out_struct_m = re.search(r"struct\s+main0_out\s*\{(.*?)\};", msl, re.DOTALL)
        primary_field = "mrt_out_0"
        primary_type = "float4"
        color_fields: list[tuple[int, str, str]] = []  # (slot, ftype, fname)
        if out_struct_m:
            fields = re.findall(
                r"(float[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[color\((\d+)\)\]\]",
                out_struct_m.group(1),
            )
            for ftype, fname, fslot in fields:
                slot_i = int(fslot)
                if slot_i < MAX_METAL_COLOR_ATTACHMENTS:
                    color_fields.append((slot_i, ftype, fname))
                if slot_i == 0:
                    primary_field = fname
                    primary_type = ftype
            color_fields.sort(key=lambda t: t[0])

        out_var_m = re.search(r"\bmain0_out\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:=\s*\{\s*\})?\s*;", body)
        out_var_name = out_var_m.group(1) if out_var_m else "out"
        has_out_member_refs = bool(re.search(rf"\b{re.escape(out_var_name)}\.", body))
        secondary_fields = [fn for sl, _ft, fn in color_fields if sl > 0]

        if runtime_target in ("v0.5", "v0.6", "v0.8", "universal") and not is_final and len(color_fields) >= 2 and out_struct_m:
            is_mrt = True
            keep_main0_out_struct = True
            frag_ret_type = MRTX_MRT_STRUCT_NAME
            mrt_color_slots = [sl for sl, _ft, _fn in color_fields]
            struct_members = [
                f"    float4 color{sl} [[color({sl})]];" for sl, _ft, _fn in color_fields
            ]
            mrt_struct_decl = f"struct {MRTX_MRT_STRUCT_NAME} {{\n" + "\n".join(struct_members) + "\n};"
            assign_lines = [f"{MRTX_MRT_STRUCT_NAME} _mrtx_mrt_out;"]
            for sl, ft, fn in color_fields:
                promoted = _promote_to_float4(f"{out_var_name}.{fn}", ft)
                assign_lines.append(f"_mrtx_mrt_out.color{sl} = _mrtx_finite4({promoted});")
            assign_lines.append("return _mrtx_mrt_out;")
            mrt_ret_block = "{\n        " + "\n        ".join(assign_lines) + "\n    }"
            body = re.sub(rf"\breturn\s+{re.escape(out_var_name)}\s*;", mrt_ret_block, body)
        else:
            if secondary_fields:
                warnings.append(
                    f"Pass '{patch.pass_name}': kept struct main0_out for secondary MRT writes {secondary_fields} "
                    "and returned color(0) only to match MRTXPackManager single color attachment."
                )

            if has_out_member_refs and out_struct_m:
                keep_main0_out_struct = True
                ret_expr = f"return _mrtx_finite4({_promote_to_float4(f'{out_var_name}.{primary_field}', primary_type)});"
                body = re.sub(rf"\breturn\s+{re.escape(out_var_name)}\s*;", ret_expr, body)
            else:
                zero_expr = f"{primary_type}(0.0)"
                body = re.sub(
                    rf"\bmain0_out\s+{re.escape(out_var_name)}\s*(?:=\s*\{{\s*\}})?\s*;",
                    f"{primary_type} _mrtx_out0 = {zero_expr};",
                    body,
                )
                body = re.sub(rf"\b{re.escape(out_var_name)}\.{re.escape(primary_field)}\b", "_mrtx_out0", body)
                ret_expr = f"return _mrtx_finite4({_promote_to_float4('_mrtx_out0', primary_type)});"
                body = re.sub(rf"\breturn\s+{re.escape(out_var_name)}\s*;", ret_expr, body)

    # Also sanitize any direct `return <expr>;` on float4 fragment entry points not returning _mrtx_mrt_out.
    if not is_mrt:
        body = re.sub(
            r"\breturn\s+(?!_mrtx_finite4\b|_mrtx_mrt_out\b)([^;]+);",
            lambda rm: f"return _mrtx_finite4({rm.group(1).strip()});",
            body,
        )

    # Rewrite per-texture SPIRV-Cross Smplr aliases -> shared runtime linear/nearest samplers.
    for old_s, new_s in sampler_rewrites.items():
        body = re.sub(rf"\b{re.escape(old_s)}\b", new_s, body)

    # Rewrite depth0 sample/read calls to return float4 via helper so swizzles work identically.
    if depth0_var_names:
        body = _rewrite_depth0_samples(body, depth0_var_names)

    # Rewrite NaN-prone Metal math calls (powr/sqrt/rsqrt/inversesqrt/normalize) in fragment body.
    body = _rewrite_safe_math(body)

    # Inject `float4 gl_FragCoord = in.position;` as the first line(s) of the fragment body.
    if pos_inject_lines:
        stripped_leading = body.lstrip("\n")
        body = "\n" + "\n".join(pos_inject_lines) + "\n" + stripped_leading

    # Reconstruct fragment function with exact indentation.
    sig_params = ",\n    ".join(new_params)
    new_frag = f"fragment {frag_ret_type} {frag_name}(\n    {sig_params}\n) {{{body}}}"

    # Remove old main0_in / MRTXFrameUniforms / main0; preserve or strip main0_out safely.
    head = _rewrite_safe_math(msl[: m.start()])
    tail = _rewrite_safe_math(msl[body_close + 1 :])
    combined = head + "\n" + new_frag + "\n" + tail
    combined = _strip_struct_block(combined, "main0_in")
    if keep_main0_out_struct:
        combined = _strip_color_attrs_from_struct(combined, "main0_out")
    else:
        combined = _strip_struct_block(combined, "main0_out")
    combined = _strip_struct_block(combined, "MRTXFrameUniforms")
    combined = _strip_struct_block(combined, "MRTXExtendedUniforms")
    combined = _strip_struct_block(combined, "MRTXShadowUniforms")

    # Clean duplicate standard headers and inject exact runtime contract preamble.
    combined = re.sub(r"^[ \t]*#include\s+<metal_stdlib>\s*\n?", "", combined, flags=re.MULTILINE)
    combined = re.sub(r"^[ \t]*#include\s+<simd/simd\.h>\s*\n?", "", combined, flags=re.MULTILINE)
    combined = re.sub(r"^[ \t]*using\s+namespace\s+metal;\s*\n?", "", combined, flags=re.MULTILINE)
    combined = _rewrite_custom_params_vec(combined)

    preamble_parts = [
        f"// Generated by MetalRTX Studio v0.6.0 — Pass: {patch.pass_name} (target: {runtime_target})",
        "// Target: Apple Silicon iOS/iPadOS Metal 2.4 (full float precision preserved)",
        "#include <metal_stdlib>",
        "#include <simd/simd.h>",
        "using namespace metal;",
        "",
        MRTX_FRAME_UNIFORMS_MSL,
    ]
    if emit_eu_struct:
        preamble_parts.extend(["", MRTX_EXTENDED_UNIFORMS_MSL])
    if emit_shu_struct:
        preamble_parts.extend(["", MRTX_SHADOW_UNIFORMS_MSL])
    preamble_parts.extend([
        "",
        MRTX_FULLSCREEN_VS_MSL,
        "",
        _SAFE_MATH_HELPERS_MSL,
    ])
    if mrt_struct_decl:
        preamble_parts.extend(["", mrt_struct_decl])
    if depth0_var_names:
        preamble_parts.extend(["", _DEPTH_HELPERS_MSL])

    final_msl = "\n".join(preamble_parts) + "\n\n" + combined.strip() + "\n"
    final_msl = re.sub(r"\n{3,}", "\n\n", final_msl)
    return final_msl, depth0_var_names, is_mrt, mrt_color_slots


def compact_texture_bindings(msl: str, entry: str, names: list[str]) -> str:
    """Keep the manifest and this entry's Metal texture indices in lockstep.

    Geometry and fullscreen inputs are resolved by name at runtime.
    """
    fn = re.search(rf"\b{re.escape(entry)}\s*\((.*?)\)\s*\{{", msl, re.DOTALL)
    if not fn:
        raise CompileError(f"Missing Metal entry point {entry}")
    end = _find_matching_brace(msl, fn.end() - 1)
    if end < 0:
        raise CompileError(f"Unterminated Metal entry point {entry}")
    body = msl[fn.end():end]
    params = _split_top_level_args(fn.group(1))
    pattern = re.compile(r"\b(\w+)\s+\[\[texture\((\d+)\)\]\]")
    by_slot: dict[int, tuple[str, str]] = {}
    kept = []
    for param in params:
        match = pattern.search(param)
        if not match:
            kept.append(param)
            continue
        var, slot = match[1], int(match[2])
        if slot >= len(names):
            raise CompileError(f"{entry} has no manifest input for texture({slot})")
        if not var.startswith("_mrtx_unused_tex_") and re.search(rf"\b{var}\b", body):
            by_slot[slot] = var, param

    compact: list[str] = []
    first: dict[tuple[str, str], str] = {}
    for slot, (var, param) in sorted(by_slot.items()):
        name = names[slot]
        # A versioned color input and a live alias read the same active side.
        key = (re.sub(r"^(colortex\d+)_.*$", r"\1", name), param.split()[0])
        if key in first:
            body = re.sub(rf"\b{var}\b", first[key], body)
            continue
        first[key] = var
        kept.append(param.replace(f"[[texture({slot})]]", f"[[texture({len(compact)})]]"))
        compact.append(name)
    names[:] = compact
    signature = "\n    " + ",\n    ".join(kept) + "\n"
    result = msl[:fn.start(1)] + signature + msl[fn.end(1):fn.end()] + body + msl[end:]
    # SPIRV-Cross can leave anonymous zero aggregates behind after folding
    # an unreachable branch. Only remove unreferenced generated constants.
    return re.sub(
        r"^constant\s+\w+\s+(_\d+)\s*=\s*\{\};[ \t]*\n",
        lambda m: "" if len(re.findall(rf"\b{m[1]}\b", result)) == 1 else m[0],
        result, flags=re.MULTILINE,
    )


def _postprocess_msl_bindings(
    msl: str,
    frag_name: str,
    patch: PatchResult,
    warnings: list[str],
    *,
    runtime_target: str = DEFAULT_RUNTIME_TARGET,
    is_final: bool = False,
) -> tuple[str, bool, list[int]]:
    """Normalize SPIRV-Cross textures and ensure deterministic input texture bindings."""
    final_msl, _, is_mrt, mrt_color_slots = _normalize_function_signature(
        msl, frag_name, patch, warnings, runtime_target=runtime_target, is_final=is_final
    )

    frag_m = re.search(
        rf"\bfragment\s+(?:{re.escape(MRTX_MRT_STRUCT_NAME)}|float4)\s+{re.escape(frag_name)}\s*\((.*?)\)\s*\{{",
        final_msl,
        re.DOTALL,
    )
    if frag_m:
        param_block = frag_m.group(1)
        existing_tex_slots = {int(s) for s in re.findall(r"\[\[texture\((\d+)\)\]\]", param_block)}
        missing_params: list[str] = []
        for idx, canon in enumerate(patch.input_logical_names):
            if idx not in existing_tex_slots:
                t_type = "depth2d<float>" if patch.input_is_depth0[idx] else "texture2d<float>"
                missing_params.append(f"{t_type} _mrtx_unused_tex_{canon} [[texture({idx})]]")
        if missing_params:
            updated_params = param_block.rstrip() + ",\n    " + ",\n    ".join(missing_params) + "\n"
            final_msl = final_msl[: frag_m.start(1)] + updated_params + final_msl[frag_m.end(1) :]

    for mo in patch.used_constant_options:
        if f"[[function_constant({mo.slot})]]" not in final_msl:
            warnings.append(
                f"Pass '{patch.pass_name}': function_constant({mo.slot}) ({mo.option_id}) "
                "was eliminated as dead code by optimizer."
            )

    return final_msl, is_mrt, mrt_color_slots


def compile_pass_to_msl(
    patch: PatchResult,
    toolchain: ToolchainInfo,
    enable_spirv_opt: bool = True,
    *,
    runtime_target: str = DEFAULT_RUNTIME_TARGET,
    is_final: bool = False,
    enable_auto_repair: bool = True,
    pack_constants: dict[str, tuple[str, str]] | None = None,
    prior_buffer_outputs: dict[str, str] | None = None,
) -> CompiledPassResult:
    """Run glslangValidator (with deterministic auto-repair loop) -> spirv-opt (-O) -> spirv-cross."""
    if not toolchain.glslang_path:
        raise CompileError("Neither 'glslangValidator' nor 'glslang' was found on PATH.")
    if not toolchain.spirv_cross_path:
        raise CompileError("'spirv-cross' was not found on PATH.")

    safe_name = re.sub(r"[^a-zA-Z0-9_]+", "_", patch.pass_name).strip("_") or "pass"
    frag_name = f"mrtx_{safe_name}_fs"
    shader_rel_path = f"shaders/{safe_name}.metal"
    warnings = list(patch.warnings)
    repairs_applied: list[str] = []
    repair_notes: list[str] = []
    active_glsl = patch.glsl_source
    next_binding = len(patch.input_logical_names)

    with tempfile.TemporaryDirectory(prefix="mrtx_studio_") as tmpdir:
        tmp = Path(tmpdir)
        frag_path = tmp / f"{safe_name}.frag"
        spv_raw_path = tmp / f"{safe_name}.raw.spv"
        spv_opt_path = tmp / f"{safe_name}.opt.spv"
        raw_msl_path = tmp / f"{safe_name}.raw.metal"

        glsl_cmd = [
            toolchain.glslang_path,
            "-V",
            "--target-env",
            "vulkan1.1",
            "-S",
            "frag",
            "-o",
            str(spv_raw_path),
            str(frag_path),
        ]

        # Stage 1: Vulkan GLSL 450 -> SPIR-V (with up to MAX_REPAIR_ITERATIONS deterministic repairs)
        attempt = 0
        while True:
            frag_path.write_text(active_glsl, encoding="utf-8")
            if spv_raw_path.exists():
                spv_raw_path.unlink()
            proc = _run_tool(glsl_cmd)
            if proc.returncode == 0 and spv_raw_path.exists():
                break
            detail = (proc.stdout + "\n" + proc.stderr).strip()
            is_profile_error = bool(re.search(r"['\"]#error['\"]\s*:|\B#error\b", detail))
            if not enable_auto_repair or is_profile_error or attempt >= MAX_REPAIR_ITERATIONS:
                raise CompileError(f"glslang failed for pass '{patch.pass_name}':\n{detail}\n{diagnostic_context(active_glsl, detail)}")
            outcome = repair_glsl_errors(
                active_glsl,
                detail,
                pack_constants=pack_constants,
                next_binding=next_binding,
                prior_buffer_outputs=prior_buffer_outputs,
            )
            if not outcome.changed:
                raise CompileError(f"glslang failed for pass '{patch.pass_name}':\n{detail}\n{diagnostic_context(active_glsl, detail)}")
            active_glsl = outcome.glsl_source
            next_binding = outcome.next_binding
            for tag in outcome.tags:
                if tag not in repairs_applied:
                    repairs_applied.append(tag)
            repair_notes.extend(outcome.notes)
            for s_name, s_manifest, s_depth_any in outcome.new_samplers:
                patch.input_logical_names.append(f"auto_{s_name}")
                patch.input_manifest_names.append(s_manifest)
                patch.input_is_depth0.append(False)
                patch.input_is_depth_any.append(s_depth_any)
            attempt += 1

        spv_raw_bytes = spv_raw_path.stat().st_size
        active_spv_path = spv_raw_path
        spv_opt_bytes = spv_raw_bytes
        spirv_opt_used = False

        # Stage 2: Lossless SPIR-V optimization (-O)
        if enable_spirv_opt and toolchain.spirv_opt_path:
            opt_cmd = [toolchain.spirv_opt_path, "-O", str(spv_raw_path), "-o", str(spv_opt_path)]
            opt_proc = _run_tool(opt_cmd)
            if opt_proc.returncode == 0 and spv_opt_path.exists():
                active_spv_path = spv_opt_path
                spv_opt_bytes = spv_opt_path.stat().st_size
                spirv_opt_used = True
            else:
                opt_err = (opt_proc.stdout + "\n" + opt_proc.stderr).strip()
                warnings.append(f"spirv-opt skipped for '{patch.pass_name}': {opt_err or 'non-zero exit'}")
        elif enable_spirv_opt and not toolchain.spirv_opt_path:
            warnings.append("spirv-opt not installed; emitted unoptimized SPIR-V (still lossless).")

        # Stage 3: SPIR-V -> iOS Metal 2.4 MSL (full float precision preserved)
        cross_cmd = [
            toolchain.spirv_cross_path,
            "--msl",
            "--msl-version",
            "20400",
            "--msl-ios",
            "--msl-decoration-binding",
            str(active_spv_path),
            "--output",
            str(raw_msl_path),
        ]
        cross_proc = _run_tool(cross_cmd)
        if cross_proc.returncode != 0 or not raw_msl_path.exists():
            detail = (cross_proc.stdout + "\n" + cross_proc.stderr).strip()
            raise CompileError(f"spirv-cross failed for pass '{patch.pass_name}':\n{detail}")

        raw_msl = raw_msl_path.read_text(encoding="utf-8")

    # Stage 4: Inject exact MRTXPackManager contract & clean stage_in/position/main0_out/MRT/depth0 bindings.
    final_msl, is_mrt, mrt_color_slots = _postprocess_msl_bindings(
        raw_msl, frag_name, patch, warnings, runtime_target=runtime_target, is_final=is_final
    )

    return CompiledPassResult(
        pass_name=patch.pass_name,
        fragment_function=frag_name,
        shader_rel_path=shader_rel_path,
        msl_source=final_msl,
        spv_raw_bytes=spv_raw_bytes,
        spv_opt_bytes=spv_opt_bytes,
        spirv_opt_used=spirv_opt_used,
        is_mrt=is_mrt,
        mrt_color_slots=mrt_color_slots,
        repairs_applied=repairs_applied,
        repair_notes=repair_notes,
        warnings=warnings,
    )


def _strip_msl_boilerplate(msl: str) -> str:
    msl = _strip_struct_block(msl, "MRTXFrameUniforms")
    msl = _strip_struct_block(msl, "MRTXExtendedUniforms")
    msl = _strip_struct_block(msl, "MRTXShadowUniforms")
    msl = _strip_struct_block(msl, "MRTXRenderChunkVGlobal")
    msl = re.sub(r"^[ \t]*#include\s+<metal_stdlib>\s*\n?", "", msl, flags=re.MULTILINE)
    msl = re.sub(r"^[ \t]*#include\s+<simd/simd\.h>\s*\n?", "", msl, flags=re.MULTILINE)
    msl = re.sub(r"^[ \t]*using\s+namespace\s+metal;\s*\n?", "", msl, flags=re.MULTILINE)
    return _rewrite_custom_params_vec(msl)


def _run_glsl_to_msl_raw(
    stage_flag: str,
    label: str,
    glsl_source: str,
    toolchain: ToolchainInfo,
    *,
    enable_spirv_opt: bool,
    enable_auto_repair: bool,
    is_geometry: bool,
    pack_constants: dict[str, tuple[str, str]] | None,
    prior_buffer_outputs: dict[str, str] | None,
    patch_for_samplers: PatchResult | None,
    warnings: list[str],
    repairs_applied: list[str],
    repair_notes: list[str],
) -> tuple[str, int, int, bool]:
    active_glsl = glsl_source
    next_binding = len(patch_for_samplers.input_logical_names) if patch_for_samplers else 0
    with tempfile.TemporaryDirectory(prefix="mrtx_geom_") as tmpdir:
        tmp = Path(tmpdir)
        src_path = tmp / f"{label}.{stage_flag}"
        spv_raw_path = tmp / f"{label}.raw.spv"
        spv_opt_path = tmp / f"{label}.opt.spv"
        raw_msl_path = tmp / f"{label}.raw.metal"
        cmd = [
            toolchain.glslang_path,
            "-V",
            "--target-env",
            "vulkan1.1",
            "-S",
            stage_flag,
            "-o",
            str(spv_raw_path),
            str(src_path),
        ]
        attempt = 0
        while True:
            src_path.write_text(active_glsl, encoding="utf-8")
            if spv_raw_path.exists():
                spv_raw_path.unlink()
            proc = _run_tool(cmd)
            if proc.returncode == 0 and spv_raw_path.exists():
                break
            detail = (proc.stdout + "\n" + proc.stderr).strip()
            is_profile_error = bool(re.search(r"['\"]#error['\"]\s*:|\B#error\b", detail))
            if not enable_auto_repair or is_profile_error or attempt >= MAX_REPAIR_ITERATIONS:
                raise CompileError(f"glslang ({stage_flag}) failed for '{label}':\n{detail}\n{diagnostic_context(active_glsl, detail)}")
            outcome = repair_glsl_errors(
                active_glsl,
                detail,
                pack_constants=pack_constants,
                next_binding=next_binding,
                prior_buffer_outputs=prior_buffer_outputs,
                is_geometry=is_geometry,
            )
            if not outcome.changed:
                raise CompileError(f"glslang ({stage_flag}) failed for '{label}':\n{detail}\n{diagnostic_context(active_glsl, detail)}")
            active_glsl = outcome.glsl_source
            next_binding = outcome.next_binding
            for tag in outcome.tags:
                if tag not in repairs_applied:
                    repairs_applied.append(tag)
            repair_notes.extend(outcome.notes)
            if patch_for_samplers is not None:
                for s_name, s_manifest, s_depth_any in outcome.new_samplers:
                    patch_for_samplers.input_logical_names.append(f"auto_{s_name}")
                    patch_for_samplers.input_manifest_names.append(s_manifest)
                    patch_for_samplers.input_is_depth0.append(False)
                    patch_for_samplers.input_is_depth_any.append(s_depth_any)
            attempt += 1

        spv_raw_bytes = spv_raw_path.stat().st_size
        active_spv = spv_raw_path
        spv_opt_bytes = spv_raw_bytes
        spirv_opt_used = False
        if enable_spirv_opt and toolchain.spirv_opt_path:
            opt_proc = _run_tool([toolchain.spirv_opt_path, "-O", str(spv_raw_path), "-o", str(spv_opt_path)])
            if opt_proc.returncode == 0 and spv_opt_path.exists():
                active_spv = spv_opt_path
                spv_opt_bytes = spv_opt_path.stat().st_size
                spirv_opt_used = True
            else:
                warnings.append(f"spirv-opt skipped for '{label}' ({stage_flag}).")

        cross_proc = _run_tool(
            [
                toolchain.spirv_cross_path,
                "--msl",
                "--msl-version",
                "20400",
                "--msl-ios",
                "--msl-decoration-binding",
                str(active_spv),
                "--output",
                str(raw_msl_path),
            ],
        )
        if cross_proc.returncode != 0 or not raw_msl_path.exists():
            detail = (cross_proc.stdout + "\n" + cross_proc.stderr).strip()
            raise CompileError(f"spirv-cross ({stage_flag}) failed for '{label}':\n{detail}")
        return raw_msl_path.read_text(encoding="utf-8"), spv_raw_bytes, spv_opt_bytes, spirv_opt_used


def _normalize_geometry_vertex_msl(
    raw_msl: str,
    safe_name: str,
    vert_name: str,
    vert_patch: VertexPatchResult | None = None,
) -> str:
    """Rename main0 -> vert_name and isolate main0_in/main0_out structs while preserving attributes, buffer slots & vertex samplers."""
    vin_struct = f"{safe_name}_vert_in"
    vout_struct = f"{safe_name}_vert_out"
    code = _strip_msl_boilerplate(raw_msl)
    code = re.sub(r"\bmain0_in\b", vin_struct, code)
    code = re.sub(r"\bmain0_out\b", vout_struct, code)

    vtex_lookup: dict[str, tuple[int, bool]] = {}
    if vert_patch is not None:
        vtex_lookup = {
            f"_mrtx_vtex_{canon}": (idx, vert_patch.input_is_depth_any[idx])
            for idx, canon in enumerate(vert_patch.input_logical_names)
        }

    vert_re = re.compile(rf"\bvertex\s+{re.escape(vout_struct)}\s+main0\s*\((.*?)\)\s*\{{", re.DOTALL)
    vm = vert_re.search(code)
    if vm:
        body_open = vm.end() - 1
        body_close = _find_matching_brace(code, body_open)
        if body_close != -1:
            raw_params = vm.group(1)
            body = code[body_open + 1 : body_close]
            params = [p.strip() for p in raw_params.split(",") if p.strip()]
            new_params: list[str] = []
            sampler_rewrites: dict[str, str] = {}
            need_lin = False
            need_near = False
            for p in params:
                if "MRTXRenderChunkVGlobal" in p:
                    pm = re.search(r"MRTXRenderChunkVGlobal&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
                    new_params.append(f"constant MRTXRenderChunkVGlobal& {pm.group(1) if pm else '_mrtx_rc'} [[buffer({VERT_BEDROCK_GLOBAL_BUFFER_SLOT})]]")
                    continue
                if "MRTXFrameUniforms" in p:
                    pm = re.search(r"MRTXFrameUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
                    new_params.append(f"constant MRTXFrameUniforms& {pm.group(1) if pm else 'mrtx_u'} [[buffer({VERT_FRAME_UNIFORMS_BUFFER_SLOT})]]")
                    continue
                if "MRTXExtendedUniforms" in p:
                    pm = re.search(r"MRTXExtendedUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
                    new_params.append(f"constant MRTXExtendedUniforms& {pm.group(1) if pm else 'mrtx_eu'} [[buffer({VERT_EXTENDED_UNIFORMS_BUFFER_SLOT})]]")
                    continue
                if "MRTXShadowUniforms" in p:
                    pm = re.search(r"MRTXShadowUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
                    new_params.append(f"constant MRTXShadowUniforms& {pm.group(1) if pm else 'mrtx_shu'} [[buffer({VERT_SHADOW_UNIFORMS_BUFFER_SLOT})]]")
                    continue
                if "texture2d<" in p:
                    tm = re.search(r"texture2d<float>\s+([A-Za-z_][A-Za-z0-9_]*)", p)
                    tvar = tm.group(1) if tm else None
                    if tvar and tvar in vtex_lookup:
                        slot, _is_d = vtex_lookup[tvar]
                        new_params.append(f"texture2d<float> {tvar} [[texture({slot})]]")
                        continue
                if "sampler " in p:
                    sm = re.search(r"sampler\s+([A-Za-z_][A-Za-z0-9_]*)", p)
                    svar = sm.group(1) if sm else None
                    if svar and svar.endswith("Smplr"):
                        base_tex = svar[: -len("Smplr")]
                        meta = vtex_lookup.get(base_tex)
                        if base_tex == "_mrtx_vtex_gtexture":
                            sampler_rewrites[svar] = "_mrtx_vatlas_samp"
                        elif meta and meta[1]:
                            sampler_rewrites[svar] = "_mrtx_vnear_samp"
                            need_near = True
                        else:
                            sampler_rewrites[svar] = "_mrtx_vlin_samp"
                            need_lin = True
                        continue
                new_params.append(p)
            if "_mrtx_vatlas_samp" in sampler_rewrites.values():
                new_params.append(f"sampler _mrtx_vatlas_samp [[sampler({ATLAS_SAMPLER_SLOT})]]")
            if need_lin:
                new_params.append(f"sampler _mrtx_vlin_samp [[sampler({LINEAR_SAMPLER_SLOT})]]")
            if need_near:
                new_params.append(f"sampler _mrtx_vnear_samp [[sampler({NEAREST_SAMPLER_SLOT})]]")
            for old_s, new_s in sampler_rewrites.items():
                body = re.sub(rf"\b{re.escape(old_s)}\b", new_s, body)
            head = code[: vm.start()]
            tail = code[body_close + 1 :]
            new_vert = f"vertex {vout_struct} {vert_name}(\n    " + ",\n    ".join(new_params) + f"\n) {{{body}}}"
            code = head + new_vert + tail
            code = _rewrite_safe_math(code)
            return code.strip()

    # Fallback path if vertex signature didn't match exact regex above.
    code = re.sub(
        r"constant\s+MRTXRenderChunkVGlobal&\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[buffer\(\d+\)\]\]",
        rf"constant MRTXRenderChunkVGlobal& \1 [[buffer({VERT_BEDROCK_GLOBAL_BUFFER_SLOT})]]",
        code,
    )
    code = re.sub(
        r"constant\s+MRTXFrameUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[buffer\(\d+\)\]\]",
        rf"constant MRTXFrameUniforms& \1 [[buffer({VERT_FRAME_UNIFORMS_BUFFER_SLOT})]]",
        code,
    )
    code = re.sub(
        r"constant\s+MRTXExtendedUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[buffer\(\d+\)\]\]",
        rf"constant MRTXExtendedUniforms& \1 [[buffer({VERT_EXTENDED_UNIFORMS_BUFFER_SLOT})]]",
        code,
    )
    code = re.sub(
        r"constant\s+MRTXShadowUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[buffer\(\d+\)\]\]",
        rf"constant MRTXShadowUniforms& \1 [[buffer({VERT_SHADOW_UNIFORMS_BUFFER_SLOT})]]",
        code,
    )
    code = re.sub(rf"\bvertex\s+{re.escape(vout_struct)}\s+main0\s*\(", f"vertex {vout_struct} {vert_name}(", code)
    code = _rewrite_safe_math(code)
    return code.strip()


def _normalize_geometry_fragment_msl(
    raw_msl: str,
    safe_name: str,
    frag_name: str,
    patch: PatchResult,
    warnings: list[str],
) -> tuple[str, bool, list[int], list[str]]:
    """Normalize a geometry fragment shader preserving its real [[stage_in]] varyings and MRT outputs."""
    fin_struct = f"{safe_name}_frag_in"
    fout_struct = f"{safe_name}_frag_out"
    code = _strip_msl_boilerplate(raw_msl)
    code = re.sub(r"\bmain0_in\b", fin_struct, code)
    code = re.sub(r"\bmain0_out\b", fout_struct, code)

    frag_re = re.compile(rf"\bfragment\s+({re.escape(fout_struct)}|float4|void)\s+main0\s*\((.*?)\)\s*\{{", re.DOTALL)
    m = frag_re.search(code)
    if not m:
        raise CompileError(f"Geometry pass '{patch.pass_name}': could not locate fragment entry point 'main0'.")
    ret_type = m.group(1)
    raw_params = m.group(2)
    body_open = m.end() - 1
    body_close = _find_matching_brace(code, body_open)
    if body_close == -1:
        raise CompileError(f"Geometry pass '{patch.pass_name}': unbalanced braces in fragment MSL.")
    body = code[body_open + 1 : body_close]

    tex_slot_lookup = {
        f"_mrtx_tex_{canon}": (idx, patch.input_is_depth0[idx], patch.input_is_depth_any[idx])
        for idx, canon in enumerate(patch.input_logical_names)
    }
    params = [p.strip() for p in raw_params.split(",") if p.strip()]
    new_params: list[str] = []
    sampler_rewrites: dict[str, str] = {}
    depth0_var_names: list[str] = []
    need_lin_samp = False
    need_near_samp = False
    has_fu = False
    has_eu = False
    has_shu = False
    has_stage_in = False

    for p in params:
        if "[[stage_in]]" in p:
            has_stage_in = True
            new_params.append(p)
            continue
        if "MRTXExtendedUniforms" in p:
            has_eu = True
            pm = re.search(r"MRTXExtendedUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            new_params.append(f"constant MRTXExtendedUniforms& {pm.group(1) if pm else 'mrtx_eu'} [[buffer({EXTENDED_UNIFORMS_BUFFER_SLOT})]]")
            continue
        if "MRTXShadowUniforms" in p:
            has_shu = True
            pm = re.search(r"MRTXShadowUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            new_params.append(f"constant MRTXShadowUniforms& {pm.group(1) if pm else 'mrtx_shu'} [[buffer({SHADOW_UNIFORMS_BUFFER_SLOT})]]")
            continue
        if "MRTXFrameUniforms" in p:
            has_fu = True
            pm = re.search(r"MRTXFrameUniforms&\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            new_params.append(f"constant MRTXFrameUniforms& {pm.group(1) if pm else 'mrtx_u'} [[buffer({FRAME_UNIFORMS_BUFFER_SLOT})]]")
            continue
        if "texture2d<" in p:
            tm = re.search(r"texture2d<float>\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            tvar = tm.group(1) if tm else None
            if tvar and tvar in tex_slot_lookup:
                slot, is_depth0, _is_depth_any = tex_slot_lookup[tvar]
                if is_depth0:
                    new_params.append(f"depth2d<float> {tvar} [[texture({slot})]]")
                    depth0_var_names.append(tvar)
                else:
                    new_params.append(f"texture2d<float> {tvar} [[texture({slot})]]")
                continue
        if "sampler " in p:
            sm = re.search(r"sampler\s+([A-Za-z_][A-Za-z0-9_]*)", p)
            svar = sm.group(1) if sm else None
            if svar and svar.endswith("Smplr"):
                base_tex = svar[: -len("Smplr")]
                meta = tex_slot_lookup.get(base_tex)
                if base_tex == "_mrtx_tex_gtexture":
                    sampler_rewrites[svar] = "_mrtx_atlas_samp"
                elif meta and meta[2]:
                    sampler_rewrites[svar] = "_mrtx_near_samp"
                    need_near_samp = True
                else:
                    sampler_rewrites[svar] = "_mrtx_lin_samp"
                    need_lin_samp = True
                continue
        new_params.append(p)

    if not has_stage_in and f"struct {fin_struct}" in code:
        new_params.insert(0, f"{fin_struct} in [[stage_in]]")
    if "_mrtx_atlas_samp" in sampler_rewrites.values():
        new_params.append(f"sampler _mrtx_atlas_samp [[sampler({ATLAS_SAMPLER_SLOT})]]")
    if need_lin_samp:
        new_params.append(f"sampler _mrtx_lin_samp [[sampler({LINEAR_SAMPLER_SLOT})]]")
    if need_near_samp:
        new_params.append(f"sampler _mrtx_near_samp [[sampler({NEAREST_SAMPLER_SLOT})]]")
    if not has_fu:
        new_params.append(f"constant MRTXFrameUniforms& mrtx_u [[buffer({FRAME_UNIFORMS_BUFFER_SLOT})]]")
    if patch.uses_extended_uniforms and not has_eu:
        new_params.append(f"constant MRTXExtendedUniforms& mrtx_eu [[buffer({EXTENDED_UNIFORMS_BUFFER_SLOT})]]")
    if patch.uses_shadow_uniforms and not has_shu:
        new_params.append(f"constant MRTXShadowUniforms& mrtx_shu [[buffer({SHADOW_UNIFORMS_BUFFER_SLOT})]]")

    existing_tex_slots = {int(s) for p in new_params for s in re.findall(r"\[\[texture\((\d+)\)\]\]", p)}
    for idx, canon in enumerate(patch.input_logical_names):
        if idx not in existing_tex_slots:
            t_type = "depth2d<float>" if patch.input_is_depth0[idx] else "texture2d<float>"
            new_params.append(f"{t_type} _mrtx_unused_tex_{canon} [[texture({idx})]]")

    is_mrt = False
    mrt_color_slots: list[int] = [] if ret_type == "void" else [0]
    frag_ret_type = ret_type
    mrt_struct_decl = ""
    strip_fout_color_attrs = False
    if ret_type == fout_struct:
        out_m = re.search(rf"struct\s+{re.escape(fout_struct)}\s*\{{(.*?)\}};", code, re.DOTALL)
        color_fields = re.findall(
            r"(float[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[color\((\d+)\)\]\]",
            out_m.group(1) if out_m else "",
        )
        color_slots = sorted((int(sl), ft, fn) for ft, fn, sl in color_fields if int(sl) < MAX_METAL_COLOR_ATTACHMENTS)
        if len(color_slots) >= 2:
            is_mrt = True
            mrt_color_slots = [sl for sl, _ft, _fn in color_slots]
            frag_ret_type = f"{safe_name}_MRTOut"
            strip_fout_color_attrs = True
            members = [f"    float4 color{sl} [[color({sl})]];" for sl, _ft, _fn in color_slots]
            mrt_struct_decl = f"struct {frag_ret_type} {{\n" + "\n".join(members) + "\n};"
            out_var_m = re.search(rf"\b{re.escape(fout_struct)}\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:=\s*\{{\s*\}})?\s*;", body)
            out_var = out_var_m.group(1) if out_var_m else "out"
            assigns = [f"{frag_ret_type} _mrtx_mrt_out;"]
            for sl, ft, fn in color_slots:
                assigns.append(f"_mrtx_mrt_out.color{sl} = _mrtx_finite4({_promote_to_float4(f'{out_var}.{fn}', ft)});")
            assigns.append("return _mrtx_mrt_out;")
            body = re.sub(rf"\breturn\s+{re.escape(out_var)}\s*;", "{\n        " + "\n        ".join(assigns) + "\n    }", body)
        elif len(color_slots) == 1:
            sl, ft, fn = color_slots[0]
            mrt_color_slots = [sl]

    for old_s, new_s in sampler_rewrites.items():
        body = re.sub(rf"\b{re.escape(old_s)}\b", new_s, body)
    if depth0_var_names:
        body = _rewrite_depth0_samples(body, depth0_var_names)
    body = _rewrite_safe_math(body)

    sig_params = ",\n    ".join(new_params)
    new_frag = f"fragment {frag_ret_type} {frag_name}(\n    {sig_params}\n) {{{body}}}"
    head = _rewrite_safe_math(code[: m.start()])
    if strip_fout_color_attrs:
        head = _strip_color_attrs_from_struct(head, fout_struct)
    tail = _rewrite_safe_math(code[body_close + 1 :])
    combined = ((mrt_struct_decl + "\n\n") if mrt_struct_decl else "") + head + "\n" + new_frag + "\n" + tail
    return combined.strip(), is_mrt, mrt_color_slots, depth0_var_names


def _extract_top_level_template_blocks(msl: str) -> list[tuple[int, int, str]]:
    """Locate top-level `template<...> { ... }[;]` blocks using balanced braces."""
    blocks: list[tuple[int, int, str]] = []
    tpl_re = re.compile(r"^[ \t]*template\s*<[^>]+>", re.MULTILINE)
    pos = 0
    while True:
        m = tpl_re.search(msl, pos)
        if not m:
            break
        open_b = msl.find("{", m.end())
        semi_before = msl.find(";", m.end())
        if open_b == -1 or (semi_before != -1 and semi_before < open_b):
            pos = m.end()
            continue
        close_b = _find_matching_brace(msl, open_b)
        if close_b == -1:
            break
        end_idx = close_b + 1
        if end_idx < len(msl) and msl[end_idx] == ";":
            end_idx += 1
        norm = re.sub(r"\s+", " ", msl[m.start() : end_idx]).strip()
        blocks.append((m.start(), end_idx, norm))
        pos = end_idx
    return blocks


def _dedup_spirv_cross_templates(vs_msl: str, fs_msl: str) -> str:
    """Drop duplicate `spirv-cross` template helpers (e.g. mod, spvSMod, spvUnsafeArray) from fragment stage."""
    vs_sigs = {norm for _s, _e, norm in _extract_top_level_template_blocks(vs_msl)}
    if not vs_sigs:
        return fs_msl
    fs_blocks = _extract_top_level_template_blocks(fs_msl)
    if not fs_blocks:
        return fs_msl
    out_parts: list[str] = []
    cursor = 0
    for start, end, norm in fs_blocks:
        if norm in vs_sigs:
            # Also drop an immediately preceding single-line spirv-cross helper comment when present.
            chunk = fs_msl[cursor:start]
            chunk = re.sub(r"// Implementation of the GLSL[^\n]*\n[ \t]*$", "", chunk)
            out_parts.append(chunk)
            cursor = end
        else:
            out_parts.append(fs_msl[cursor:end])
            cursor = end
    out_parts.append(fs_msl[cursor:])
    return "".join(out_parts)


def compile_geometry_pair_to_msl(
    vert_patch: VertexPatchResult,
    frag_patch: PatchResult,
    toolchain: ToolchainInfo,
    enable_spirv_opt: bool = True,
    *,
    enable_auto_repair: bool = True,
    pack_constants: dict[str, tuple[str, str]] | None = None,
    prior_buffer_outputs: dict[str, str] | None = None,
) -> CompiledPassResult:
    """Compile a paired geometry vertex+fragment shader into one combined iOS Metal 2.4 .metal file."""
    if not toolchain.glslang_path:
        raise CompileError("Neither 'glslangValidator' nor 'glslang' was found on PATH.")
    if not toolchain.spirv_cross_path:
        raise CompileError("'spirv-cross' was not found on PATH.")

    safe_name = re.sub(r"[^a-zA-Z0-9_]+", "_", frag_patch.pass_name).strip("_") or "geom"
    vert_name = f"mrtx_{safe_name}_vs"
    frag_name = f"mrtx_{safe_name}_fs"
    shader_rel_path = f"shaders/{safe_name}.metal"
    warnings = list(dict.fromkeys(vert_patch.warnings + frag_patch.warnings))
    repairs_applied: list[str] = []
    repair_notes: list[str] = []

    raw_vs_msl, v_raw_b, v_opt_b, v_opt_used = _run_glsl_to_msl_raw(
        "vert", safe_name, vert_patch.glsl_source, toolchain,
        enable_spirv_opt=enable_spirv_opt, enable_auto_repair=enable_auto_repair,
        is_geometry=True, pack_constants=pack_constants, prior_buffer_outputs=prior_buffer_outputs,
        patch_for_samplers=None, warnings=warnings, repairs_applied=repairs_applied, repair_notes=repair_notes,
    )
    raw_fs_msl, f_raw_b, f_opt_b, f_opt_used = _run_glsl_to_msl_raw(
        "frag", safe_name, frag_patch.glsl_source, toolchain,
        enable_spirv_opt=enable_spirv_opt, enable_auto_repair=enable_auto_repair,
        is_geometry=True, pack_constants=pack_constants, prior_buffer_outputs=prior_buffer_outputs,
        patch_for_samplers=frag_patch, warnings=warnings, repairs_applied=repairs_applied, repair_notes=repair_notes,
    )

    vs_msl = _normalize_geometry_vertex_msl(raw_vs_msl, safe_name, vert_name, vert_patch=vert_patch)
    fs_msl, is_mrt, mrt_color_slots, depth0_vars = _normalize_geometry_fragment_msl(
        raw_fs_msl, safe_name, frag_name, frag_patch, warnings
    )
    fs_msl = _dedup_spirv_cross_templates(vs_msl, fs_msl)

    preamble_parts = [
        f"// Generated by MetalRTX Studio — Geometry Pass: {frag_patch.pass_name} (target: universal)",
        "// Target: Apple Silicon iOS/iPadOS Metal 2.4",
        "#include <metal_stdlib>",
        "#include <simd/simd.h>",
        "using namespace metal;",
        "",
        MRTX_RENDERCHUNK_VGLOBAL_MSL,
        "",
        MRTX_FRAME_UNIFORMS_MSL,
    ]
    if vert_patch.uses_extended_uniforms or frag_patch.uses_extended_uniforms:
        preamble_parts.extend(["", MRTX_EXTENDED_UNIFORMS_MSL])
    if vert_patch.uses_shadow_uniforms or frag_patch.uses_shadow_uniforms:
        preamble_parts.extend(["", MRTX_SHADOW_UNIFORMS_MSL])
    preamble_parts.extend(["", _SAFE_MATH_HELPERS_MSL])
    if depth0_vars:
        preamble_parts.extend(["", _DEPTH_HELPERS_MSL])

    combined_msl = "\n".join(preamble_parts) + "\n\n// --- Vertex Stage ---\n" + vs_msl + "\n\n// --- Fragment Stage ---\n" + fs_msl + "\n"
    combined_msl = re.sub(r"\n{3,}", "\n\n", combined_msl)

    return CompiledPassResult(
        pass_name=frag_patch.pass_name,
        vertex_function=vert_name,
        fragment_function=frag_name,
        shader_rel_path=shader_rel_path,
        msl_source=combined_msl,
        spv_raw_bytes=v_raw_b + f_raw_b,
        spv_opt_bytes=v_opt_b + f_opt_b,
        spirv_opt_used=(v_opt_used or f_opt_used),
        is_mrt=is_mrt,
        mrt_color_slots=mrt_color_slots,
        repairs_applied=repairs_applied,
        repair_notes=repair_notes,
        warnings=warnings,
    )
