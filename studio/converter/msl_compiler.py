"""Native toolchain runner (glslangValidator -> spirv-opt -> spirv-cross) & MSL post-processor."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from .contract import (
    FRAME_UNIFORMS_BUFFER_SLOT,
    LINEAR_SAMPLER_SLOT,
    MRTX_FRAME_UNIFORMS_MSL,
    MRTX_FULLSCREEN_VS_MSL,
    NEAREST_SAMPLER_SLOT,
)
from .glsl_patcher import PatchResult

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
    warnings: list[str] = field(default_factory=list)


class CompileError(Exception):
    """Raised when glslang, spirv-opt, or spirv-cross fails for a pass."""


def detect_toolchain() -> ToolchainInfo:
    glslang_path = shutil.which("glslangValidator") or shutil.which("glslang")
    spirv_opt_path = shutil.which("spirv-opt")
    spirv_cross_path = shutil.which("spirv-cross")
    return ToolchainInfo(
        glslang_path=glslang_path,
        spirv_opt_path=spirv_opt_path,
        spirv_cross_path=spirv_cross_path,
    )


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


def _rewrite_depth0_samples(msl: str, depth0_var_names: list[str]) -> str:
    """Rewrite depthtex0 sample()/read() calls through float4 wrapper helpers so swizzles work."""
    out = msl
    for var in depth0_var_names:
        # tex.sample(samp, uv, ...) -> mrtx_sample_depth(tex, samp, uv)
        pat_sample = re.compile(rf"\b{re.escape(var)}\.sample\s*\(([^,]+),\s*([^,\)]+)(?:,[^\)]*)?\)")
        out = pat_sample.sub(rf"mrtx_sample_depth({var}, \1, \2)", out)
        # tex.read(uint2(...), ...) -> mrtx_read_depth(tex, uint2(...))
        pat_read = re.compile(rf"\b{re.escape(var)}\.read\s*\(([^,\)]+)(?:,[^\)]*)?\)")
        out = pat_read.sub(rf"mrtx_read_depth({var}, \1)", out)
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
) -> tuple[str, list[str]]:
    """Patch main0 -> frag_name, exact FullscreenOut stage_in, buffer/texture/sampler slots."""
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

    # Remap SPIRV-Cross stage_in texcoord field (`in._mrtx_texcoord` or `in.texcoord`) -> `in.uv`.
    in_struct_m = re.search(r"struct\s+main0_in\s*\{(.*?)\};", msl, re.DOTALL)
    if in_struct_m:
        field_names = re.findall(r"float2\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[user\(locn0\)\]\]", in_struct_m.group(1))
        for fn in field_names:
            body = re.sub(rf"\bin\.{re.escape(fn)}\b", "in.uv", body)

    # Handle main0_out safely:
    # NEVER strip struct main0_out or `main0_out out = {};` when the body writes to `out.<member>`.
    # Strip [[color(N)]] attributes from struct members and promote color(0) to float4 on `return out;`.
    keep_main0_out_struct = False
    if ret_type == "main0_out":
        out_struct_m = re.search(r"struct\s+main0_out\s*\{(.*?)\};", msl, re.DOTALL)
        primary_field = "mrt_out_0"
        primary_type = "float4"
        secondary_fields: list[str] = []
        if out_struct_m:
            fields = re.findall(
                r"(float[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[color\((\d+)\)\]\]",
                out_struct_m.group(1),
            )
            for ftype, fname, fslot in fields:
                if int(fslot) == 0:
                    primary_field = fname
                    primary_type = ftype
                else:
                    secondary_fields.append(fname)

        out_var_m = re.search(r"\bmain0_out\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:=\s*\{\s*\})?\s*;", body)
        out_var_name = out_var_m.group(1) if out_var_m else "out"
        has_out_member_refs = bool(re.search(rf"\b{re.escape(out_var_name)}\.", body))

        if secondary_fields:
            warnings.append(
                f"Pass '{patch.pass_name}': kept struct main0_out for secondary MRT writes {secondary_fields} "
                "and returned color(0) only to match MRTXPackManager single color attachment."
            )

        if has_out_member_refs and out_struct_m:
            keep_main0_out_struct = True
            ret_expr = f"return {_promote_to_float4(f'{out_var_name}.{primary_field}', primary_type)};"
            body = re.sub(rf"\breturn\s+{re.escape(out_var_name)}\s*;", ret_expr, body)
        else:
            zero_expr = f"{primary_type}(0.0)"
            body = re.sub(
                rf"\bmain0_out\s+{re.escape(out_var_name)}\s*(?:=\s*\{{\s*\}})?\s*;",
                f"{primary_type} _mrtx_out0 = {zero_expr};",
                body,
            )
            body = re.sub(rf"\b{re.escape(out_var_name)}\.{re.escape(primary_field)}\b", "_mrtx_out0", body)
            ret_expr = f"return {_promote_to_float4('_mrtx_out0', primary_type)};"
            body = re.sub(rf"\breturn\s+{re.escape(out_var_name)}\s*;", ret_expr, body)

    # Rewrite per-texture SPIRV-Cross Smplr aliases -> shared runtime linear/nearest samplers.
    for old_s, new_s in sampler_rewrites.items():
        body = re.sub(rf"\b{re.escape(old_s)}\b", new_s, body)

    # Rewrite depth0 sample/read calls to return float4 via helper so swizzles work identically.
    if depth0_var_names:
        body = _rewrite_depth0_samples(body, depth0_var_names)

    # Inject `float4 gl_FragCoord = in.position;` as the first line(s) of the fragment body.
    if pos_inject_lines:
        stripped_leading = body.lstrip("\n")
        body = "\n" + "\n".join(pos_inject_lines) + "\n" + stripped_leading

    # Reconstruct fragment function with exact indentation.
    sig_params = ",\n    ".join(new_params)
    new_frag = f"fragment float4 {frag_name}(\n    {sig_params}\n) {{{body}}}"

    # Remove old main0_in / MRTXFrameUniforms / main0; preserve or strip main0_out safely.
    head = msl[: m.start()]
    tail = msl[body_close + 1 :]
    combined = head + "\n" + new_frag + "\n" + tail
    combined = _strip_struct_block(combined, "main0_in")
    if keep_main0_out_struct:
        combined = _strip_color_attrs_from_struct(combined, "main0_out")
    else:
        combined = _strip_struct_block(combined, "main0_out")
    combined = _strip_struct_block(combined, "MRTXFrameUniforms")

    # Clean duplicate standard headers and inject exact runtime contract preamble.
    combined = re.sub(r"^[ \t]*#include\s+<metal_stdlib>\s*\n?", "", combined, flags=re.MULTILINE)
    combined = re.sub(r"^[ \t]*#include\s+<simd/simd\.h>\s*\n?", "", combined, flags=re.MULTILINE)
    combined = re.sub(r"^[ \t]*using\s+namespace\s+metal;\s*\n?", "", combined, flags=re.MULTILINE)
    combined = _rewrite_custom_params_vec(combined)

    preamble_parts = [
        f"// Generated by MetalRTX Studio v0.2.1 — Pass: {patch.pass_name}",
        "// Target: Apple Silicon iOS/iPadOS Metal 2.4 (full float precision preserved)",
        "#include <metal_stdlib>",
        "#include <simd/simd.h>",
        "using namespace metal;",
        "",
        MRTX_FRAME_UNIFORMS_MSL,
        "",
        MRTX_FULLSCREEN_VS_MSL,
    ]
    if depth0_var_names:
        preamble_parts.extend(["", _DEPTH_HELPERS_MSL])

    final_msl = "\n".join(preamble_parts) + "\n\n" + combined.strip() + "\n"
    final_msl = re.sub(r"\n{3,}", "\n\n", final_msl)
    return final_msl, depth0_var_names


def _postprocess_msl_bindings(
    msl: str,
    frag_name: str,
    patch: PatchResult,
    warnings: list[str],
) -> str:
    """Normalize SPIRV-Cross textures and ensure deterministic input texture bindings."""
    final_msl, _ = _normalize_function_signature(msl, frag_name, patch, warnings)

    frag_m = re.search(rf"\bfragment\s+float4\s+{re.escape(frag_name)}\s*\((.*?)\)\s*\{{", final_msl, re.DOTALL)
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

    return final_msl


def compile_pass_to_msl(
    patch: PatchResult,
    toolchain: ToolchainInfo,
    enable_spirv_opt: bool = True,
) -> CompiledPassResult:
    """Run glslangValidator -> spirv-opt (-O) -> spirv-cross (MSL 2.4 iOS) -> post-process."""
    if not toolchain.glslang_path:
        raise CompileError("Neither 'glslangValidator' nor 'glslang' was found on PATH.")
    if not toolchain.spirv_cross_path:
        raise CompileError("'spirv-cross' was not found on PATH.")

    safe_name = re.sub(r"[^a-zA-Z0-9_]+", "_", patch.pass_name).strip("_") or "pass"
    frag_name = f"mrtx_{safe_name}_fs"
    shader_rel_path = f"shaders/{safe_name}.metal"
    warnings = list(patch.warnings)

    with tempfile.TemporaryDirectory(prefix="mrtx_studio_") as tmpdir:
        tmp = Path(tmpdir)
        frag_path = tmp / f"{safe_name}.frag"
        spv_raw_path = tmp / f"{safe_name}.raw.spv"
        spv_opt_path = tmp / f"{safe_name}.opt.spv"
        raw_msl_path = tmp / f"{safe_name}.raw.metal"

        frag_path.write_text(patch.glsl_source, encoding="utf-8")

        # Stage 1: Vulkan GLSL 450 -> SPIR-V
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
        proc = subprocess.run(glsl_cmd, capture_output=True, text=True)
        if proc.returncode != 0 or not spv_raw_path.exists():
            detail = (proc.stdout + "\n" + proc.stderr).strip()
            raise CompileError(f"glslang failed for pass '{patch.pass_name}':\n{detail}")

        spv_raw_bytes = spv_raw_path.stat().st_size
        active_spv_path = spv_raw_path
        spv_opt_bytes = spv_raw_bytes
        spirv_opt_used = False

        # Stage 2: Lossless SPIR-V optimization (-O)
        if enable_spirv_opt and toolchain.spirv_opt_path:
            opt_cmd = [toolchain.spirv_opt_path, "-O", str(spv_raw_path), "-o", str(spv_opt_path)]
            opt_proc = subprocess.run(opt_cmd, capture_output=True, text=True)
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
        cross_proc = subprocess.run(cross_cmd, capture_output=True, text=True)
        if cross_proc.returncode != 0 or not raw_msl_path.exists():
            detail = (cross_proc.stdout + "\n" + cross_proc.stderr).strip()
            raise CompileError(f"spirv-cross failed for pass '{patch.pass_name}':\n{detail}")

        raw_msl = raw_msl_path.read_text(encoding="utf-8")

    # Stage 4: Inject exact MRTXPackManager contract & clean stage_in/position/main0_out/depth0 bindings.
    final_msl = _postprocess_msl_bindings(raw_msl, frag_name, patch, warnings)

    return CompiledPassResult(
        pass_name=patch.pass_name,
        fragment_function=frag_name,
        shader_rel_path=shader_rel_path,
        msl_source=final_msl,
        spv_raw_bytes=spv_raw_bytes,
        spv_opt_bytes=spv_opt_bytes,
        spirv_opt_used=spirv_opt_used,
        warnings=warnings,
    )
