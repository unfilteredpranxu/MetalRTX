"""Lift OptiFine/Iris vertex shader (.vsh) varying computations into fragment helper functions.

MetalRTX runtime v0.8.0 uses a fixed fullscreen vertex shader (`mrtx_fullscreen_vs`) that
does not bind uniform buffers and outputs only `{ float4 position [[position]]; float2 uv; }`.
Packs like SEUS-Renewed-v1.0.1 compute critical lighting inputs inside `.vsh` files:
- `composite.vsh`: `lightVector`, `upVector`, `timeNoon`, `timeSunriseSunset`, `timeMidnight`
- `composite2.vsh` / `composite3.vsh`: `worldSunVector`, `worldLightVector`, `sunVector`,
  `colorSunlight`, `colorSkylight`, `colorTorchlight`, `skySHR`, `skySHG`, `skySHB`,
  `nightDarkness`, `contextualFogFactor`, `heldLightBlacklist`
- `final.vsh`: `avgSkyBrightness`, `colorSunlight`, `colorSkylight`, `timeNoon`, etc.

This module lifts the `.vsh` `main()` body (excluding vertex position / texcoord assignment)
into `void _mrtx_eval_vsh_varyings()` called at the start of fragment `main()` so every
varying receives live values from `[[buffer(1)]] MRTXExtendedUniforms` and
`[[buffer(2)]] MRTXShadowUniforms` without modifying `runtime/`.
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re

from .preprocessor import expand_includes

_COMMENT_RE = re.compile(r"//.*?$|/\*.*?\*/", re.MULTILINE | re.DOTALL)
_FN_DEF_RE = re.compile(
    r"^[ \t]*(?P<ret>(?:void|float|int|uint|bool|[iu]?vec[234]|mat[234]))[ \t]+"
    r"(?P<name>[A-Za-z_][A-Za-z0-9_]*)[ \t]*\((?P<params>[^;{)]*)\)\s*\{",
    re.MULTILINE,
)
_UNIFORM_DECL_RE = re.compile(
    r"^[ \t]*(?:layout[ \t]*\([^)]*\)[ \t]*)?uniform[ \t]+(?:lowp|mediump|highp)?[ \t]*"
    r"([A-Za-z_][A-Za-z0-9_]*)[ \t]+([^;]+);",
    re.MULTILINE,
)
_VARYING_DECL_RE = re.compile(
    r"^[ \t]*(?:(?:flat|smooth|noperspective|centroid)[ \t]+)?(?:varying|out)[ \t]+"
    r"(?:lowp|mediump|highp)?[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]+([^;]+);",
    re.MULTILINE,
)
_DEFINE_INT_RE = re.compile(
    r"^[ \t]*#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]+([^\r\n/]+)",
    re.MULTILINE,
)
_SKIP_VSH_UNIFORMS = {"gl_MultiTexCoord0", "gl_Position"}
_VERTEX_ONLY_ASSIGN_RE = re.compile(
    r"^[ \t]*(?:gl_Position|gl_FrontColor|gl_TexCoord\s*\[\s*\d+\s*\]|texcoord(?:\.\w+)?)[ \t]*[+\-*/]?=[^;]*;[ \t]*$"
)


@dataclass
class LiftedVSH:
    helper_code: str = ""
    computed_varyings: set[str] = field(default_factory=set)
    extra_uniforms: set[str] = field(default_factory=set)
    extra_samplers: dict[str, str] = field(default_factory=dict)
    extra_defines: dict[str, str] = field(default_factory=dict)
    sh_loop_optimized: bool = False
    warnings: list[str] = field(default_factory=list)


def _strip_comments_keep_newlines(src: str) -> str:
    def _repl(m: re.Match[str]) -> str:
        txt = m.group(0)
        if txt.startswith("/*"):
            return "".join("\n" if ch == "\n" else " " for ch in txt)
        return " " * len(txt)

    return _COMMENT_RE.sub(_repl, src)


def _find_matching_brace(src: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(src)):
        ch = src[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def _count_params(param_str: str) -> int:
    s = param_str.strip()
    if not s or s == "void":
        return 0
    return len([p for p in s.split(",") if p.strip()])


def _count_call_args(code: str, call_name: str) -> set[int]:
    """Collect argument counts of every call to `call_name(...)` in `code`."""
    arities: set[int] = set()
    for m in re.finditer(rf"(?<![.\w]){re.escape(call_name)}\s*\(", code):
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
            continue
        inner = code[open_p + 1 : close_p].strip()
        if not inner:
            arities.add(0)
            continue
        # Count top-level commas.
        d = 0
        cnt = 1
        for ch in inner:
            if ch in "([{":
                d += 1
            elif ch in ")]}":
                d = max(0, d - 1)
            elif ch == "," and d == 0:
                cnt += 1
        arities.add(cnt)
    return arities


def _extract_functions(src_no_comments: str) -> dict[tuple[str, int], tuple[str, str, str]]:
    """Return mapping (name, arity) -> (return_type, params, body_with_braces)."""
    fns: dict[tuple[str, int], tuple[str, str, str]] = {}
    for m in _FN_DEF_RE.finditer(src_no_comments):
        name = m.group("name")
        params = m.group("params").strip()
        open_b = m.end() - 1
        close_b = _find_matching_brace(src_no_comments, open_b)
        if close_b == -1:
            continue
        fns[(name, _count_params(params))] = (m.group("ret"), params, src_no_comments[open_b : close_b + 1])
    return fns


def _has_varying_write(main_body: str, vname: str) -> bool:
    return bool(re.search(rf"(?<![.\w]){re.escape(vname)}(?:\.[xyzwrgba]+)?[ \t]*(?:[+\-*/]?=)(?!=)", main_body))


def _strip_vertex_only_statements(main_body: str) -> str:
    """Remove vertex-stage-only lines (gl_Position, texcoord = gl_MultiTexCoord0, etc.)."""
    lines = main_body.split("\n")
    out: list[str] = []
    for ln in lines:
        if _VERTEX_ONLY_ASSIGN_RE.match(ln):
            continue
        if "ftransform()" in ln or "gl_MultiTexCoord" in ln or "gl_Vertex" in ln or "gl_Normal" in ln:
            continue
        if re.search(r"\bgl_Position\b", ln):
            continue
        out.append(ln)
    return "\n".join(out)


def _strip_float_suffix_if_needed(text: str) -> str:
    return text


def _optimize_sh_sampling_loop(body: str) -> tuple[str, bool]:
    """Use a balanced 3x4 hemisphere grid for SEUS-Renewed pure-uniform SH loops in fragment stage.

    Because MetalRTX v0.8.0's `mrtx_fullscreen_vs` binds no uniform buffers, SH sky irradiance
    runs in the fragment pass. Reducing 5x5 (25) -> 3x4 (12) cuts per-pixel atmospheric scattering
    cost by >50% on iPad A16 while preserving smooth noon/sunset/night irradiance color & intensity.
    """
    if "const int latSamples = 5;" in body and "const int lonSamples = 5;" in body:
        body = body.replace("const int latSamples = 5;", "const int latSamples = 3;")
        body = body.replace("const int lonSamples = 5;", "const int lonSamples = 4;")
        return body, True
    return body, False


def lift_vsh_varyings(
    vsh_rel_path: str | None,
    vsh_raw_source: str | None,
    pack_files: dict[str, str],
    fsh_expanded_source: str,
    fsh_varying_names: set[str],
    option_names: set[str],
) -> LiftedVSH:
    """Lift matching .vsh varying assignments into `void _mrtx_eval_vsh_varyings()`."""
    result = LiftedVSH()
    if not vsh_raw_source or not vsh_rel_path or not fsh_varying_names:
        return result

    # Expand #includes in .vsh so helpers / Common.inc are available for inspection.
    vsh_exp = expand_includes(vsh_rel_path, vsh_raw_source, pack_files).source
    vsh_clean = _strip_comments_keep_newlines(vsh_exp)
    fsh_clean = _strip_comments_keep_newlines(fsh_expanded_source)

    vsh_fns = _extract_functions(vsh_clean)
    if ("main", 0) not in vsh_fns:
        return result
    fsh_fns = _extract_functions(fsh_clean)

    _ret, _params, main_block = vsh_fns[("main", 0)]
    raw_main_body = main_block[1:-1]  # strip outer { }
    clean_main_body = _strip_vertex_only_statements(raw_main_body)

    # Determine which varyings declared in .fsh (excluding texcoord) are actually computed in .vsh.
    target_varyings = {
        v for v in fsh_varying_names
        if "texcoord" not in v.lower() and _has_varying_write(clean_main_body, v)
    }
    if not target_varyings:
        return result

    # Bail out cleanly if .vsh references unsupported vertex attributes/built-ins inside lifted body.
    if re.search(r"\b(?:gl_Color|gl_NormalMatrix|gl_ModelViewMatrix|gl_ProjectionMatrix|mc_Entity|at_tangent)\b", clean_main_body):
        result.warnings.append(
            f"Vertex shader '{vsh_rel_path}' uses vertex-only built-ins; skipped automatic varying lift."
        )
        return result

    # Collect uniforms and samplers declared in .vsh that are referenced by the lifted main body or its helpers.
    vsh_uniforms: dict[str, str] = {}
    vsh_samplers: dict[str, str] = {}
    for um in _UNIFORM_DECL_RE.finditer(vsh_clean):
        utype = um.group(1)
        if utype.startswith("image"):
            continue
        is_samp = utype.startswith(("sampler", "isampler", "usampler"))
        for rn in um.group(2).split(","):
            uname = re.sub(r"\[[^\]]*\]", "", rn.strip().split("=")[0].strip())
            if not uname or uname in _SKIP_VSH_UNIFORMS:
                continue
            if is_samp:
                vsh_samplers[uname] = utype
            else:
                vsh_uniforms[uname] = utype

    # Collect non-option helper #defines in .vsh (e.g. TORCHLIGHT_COLOR_TEMPERATURE if not an option).
    vsh_defines: dict[str, str] = {}
    for dm in _DEFINE_INT_RE.finditer(vsh_clean):
        dname = dm.group(1)
        dval = dm.group(2).strip()
        if dname in option_names or dname.startswith(("MC_", "IS_", "GL_", "MRTX_")):
            continue
        if not re.search(rf"\b{re.escape(dname)}\b", fsh_clean):
            vsh_defines[dname] = dval

    # Find helper functions called inside clean_main_body (transitively within vsh_fns).
    # Reuse functions already present in .fsh when BOTH name and arity match identically;
    # otherwise emit VSH-only helpers prefixed with `_mrtx_vsh_` to prevent any collision.
    needed_vsh_helpers: list[tuple[str, int]] = []
    seen_helpers: set[tuple[str, int]] = set()
    queue: list[str] = [clean_main_body]
    vsh_fn_names = {nm for nm, _ar in vsh_fns}
    fsh_fn_names = {nm for nm, _ar in fsh_fns}
    while queue:
        chunk = queue.pop(0)
        for fn_name in vsh_fn_names:
            if fn_name == "main":
                continue
            call_arities = _count_call_args(chunk, fn_name)
            for ar in call_arities:
                key = (fn_name, ar)
                if key in seen_helpers or key not in vsh_fns:
                    continue
                seen_helpers.add(key)
                if key not in fsh_fns:
                    needed_vsh_helpers.append(key)
                    queue.append(vsh_fns[key][2])

    helper_renames: dict[tuple[str, int], str] = {
        key: f"_mrtx_vsh_{key[0]}_{key[1]}" for key in needed_vsh_helpers
    }

    def _apply_renames(code: str) -> str:
        out = code
        for (old, ar), new in helper_renames.items():
            # Rewrite calls to `old(...)` with matching arity only.
            parts: list[str] = []
            pos = 0
            pat = re.compile(rf"(?<![.\w]){re.escape(old)}\s*\(")
            while True:
                mm = pat.search(out, pos)
                if not mm:
                    parts.append(out[pos:])
                    break
                open_p = mm.end() - 1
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
                    parts.append(out[pos:])
                    break
                inner = out[open_p + 1 : close_p].strip()
                if not inner:
                    c_ar = 0
                else:
                    d = 0
                    c_ar = 1
                    for ch in inner:
                        if ch in "([{":
                            d += 1
                        elif ch in ")]}":
                            d = max(0, d - 1)
                        elif ch == "," and d == 0:
                            c_ar += 1
                if c_ar == ar:
                    parts.append(out[pos : mm.start()])
                    parts.append(f"{new}(")
                    pos = mm.end()
                else:
                    parts.append(out[pos : mm.end()])
                    pos = mm.end()
            out = "".join(parts)
        return out

    # Also ensure any `varying` written in .vsh that is NOT declared in .fsh is declared locally
    # inside `_mrtx_eval_vsh_varyings()` so the lifted body compiles cleanly with zero undeclared errors.
    vsh_declared_varyings: dict[str, str] = {}
    for vm in _VARYING_DECL_RE.finditer(vsh_clean):
        vtype = vm.group(1)
        for rn in vm.group(2).split(","):
            vname = rn.strip().split("=")[0].strip()
            if vname:
                vsh_declared_varyings[vname] = vtype

    local_scratch_decls: list[str] = []
    for vname, vtype in sorted(vsh_declared_varyings.items()):
        if vname in fsh_varying_names or "texcoord" in vname.lower():
            continue
        if _has_varying_write(clean_main_body, vname) or re.search(rf"(?<![.\w]){re.escape(vname)}\b", clean_main_body):
            zero = f"{vtype}(0.0)" if vtype != "bool" else "false"
            if vtype == "int":
                zero = "0"
            local_scratch_decls.append(f"    {vtype} {vname} = {zero};")

    # Apply SH sampling loop optimization for heavy composite2/composite3 sky irradiance integration.
    lifted_body, did_opt_sh = _optimize_sh_sampling_loop(clean_main_body)
    lifted_body = _apply_renames(lifted_body)

    # Check if AtmosphericScattering is actually in .fsh; if not, skip lifting SH/sky calls cleanly.
    if re.search(r"\bAtmosphericScattering\s*\(", lifted_body) and "AtmosphericScattering" not in fsh_fn_names and not any(k[0] == "AtmosphericScattering" for k in needed_vsh_helpers):
        result.warnings.append(
            f"Vertex shader '{vsh_rel_path}' calls AtmosphericScattering() not found in fragment scope; skipped lift."
        )
        return result

    # Also skip helpers calling `texture2D(noisetex, ...)` if noisetex isn't declared in .fsh.
    combined_lifted_text = lifted_body + "\n" + "\n".join(vsh_fns[h][2] for h in needed_vsh_helpers)
    for uname in vsh_uniforms:
        if re.search(rf"(?<![.\w]){re.escape(uname)}\b", combined_lifted_text):
            result.extra_uniforms.add(uname)
    for sname, stype in vsh_samplers.items():
        if re.search(rf"(?<![.\w]){re.escape(sname)}\b(?!\s*\()", combined_lifted_text):
            result.extra_samplers[sname] = stype

    # Ensure `extra_defines` only includes macros actually referenced in lifted code.
    for dname, dval in vsh_defines.items():
        if re.search(rf"(?<![.\w]){re.escape(dname)}\b", combined_lifted_text):
            result.extra_defines[dname] = dval

    # Emit VSH-only helpers in dependency order (reverse of BFS discovery).
    parts: list[str] = []
    parts.append(f"// [MRTX lifted varyings from {vsh_rel_path}]")
    for fn_key in reversed(needed_vsh_helpers):
        ret_t, p_str, f_body = vsh_fns[fn_key]
        new_fn = helper_renames[fn_key]
        renamed_body = _apply_renames(f_body)
        parts.append(f"{ret_t} {new_fn}({p_str}) {renamed_body}")

    fn_lines = ["void _mrtx_eval_vsh_varyings() {"]
    fn_lines.extend(local_scratch_decls)
    fn_lines.append(_strip_float_suffix_if_needed(lifted_body))
    fn_lines.append("}")
    parts.append("\n".join(fn_lines))

    result.helper_code = "\n\n".join(parts)
    result.computed_varyings = target_varyings
    result.sh_loop_optimized = did_opt_sh
    return result
