"""Strict static validator for .mclpack bundles against the MRTXPackManager contract."""

from __future__ import annotations

from dataclasses import dataclass, field
import json
from pathlib import Path
import re
from typing import Any

from .contract import (
    CUTOUT_DISCARD_CONSTANT_ID,
    EXTENDED_UNIFORMS_BUFFER_SLOT,
    EXTENDED_UNIFORMS_STRUCT_FIELDS,
    FORBIDDEN_GLSL_LEFTOVERS,
    FORBIDDEN_MSL_PATTERNS,
    FORMAT_VERSION,
    FRAME_UNIFORMS_BUFFER_SLOT,
    FRAME_UNIFORMS_STRUCT_FIELDS,
    MAX_METAL_COLOR_ATTACHMENTS,
    MAX_UNIFORM_SLOTS,
    MRTX_MRT_STRUCT_NAME,
    RUNTIME_TEXTURES,
    SHADOW_TRIGGER_SAMPLERS,
    SHADOW_UNIFORMS_BUFFER_SLOT,
    SHADOW_UNIFORMS_STRUCT_FIELDS,
    SUPPORTED_FORMAT_VERSIONS,
    SUPPORTED_OPTION_BINDINGS,
    SUPPORTED_OPTION_TYPES,
    SUPPORTED_PACK_TYPES,
    SUPPORTED_PASS_STAGES,
    SUPPORTED_PIXEL_FORMATS,
    SUPPORTED_VERTEX_LAYOUTS,
    UNIVERSAL_FORMAT_VERSION,
    VERT_BEDROCK_GLOBAL_BUFFER_SLOT,
    VERT_STREAM_BUFFER_SLOT,
)


@dataclass
class ValidationResult:
    passed: bool
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    checked_files: list[str] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "passed": self.passed,
            "error_count": len(self.errors),
            "warning_count": len(self.warnings),
            "errors": list(self.errors),
            "warnings": list(self.warnings),
            "checked_files": list(self.checked_files),
        }


def _strip_comments_and_strings(src: str) -> str:
    pat = re.compile(r"//.*?$|/\*.*?\*/|\"(?:\\.|[^\"\\])*\"", re.MULTILINE | re.DOTALL)
    return pat.sub(lambda m: "".join("\n" if c == "\n" else " " for c in m.group(0)), src)


def _check_balanced_delimiters(clean_src: str, file_label: str, errors: list[str]) -> None:
    pairs = {"(": ")", "{": "}", "[": "]"}
    closing = {v: k for k, v in pairs.items()}
    stack: list[tuple[str, int]] = []
    line_no = 1
    for ch in clean_src:
        if ch == "\n":
            line_no += 1
        elif ch in pairs:
            stack.append((ch, line_no))
        elif ch in closing:
            if not stack or stack[-1][0] != closing[ch]:
                errors.append(f"{file_label}:{line_no}: unbalanced delimiter '{ch}'.")
                return
            stack.pop()
    if stack:
        ch, ln = stack[-1]
        errors.append(f"{file_label}:{ln}: unclosed delimiter '{ch}'.")


def _check_balanced_directives(clean_src: str, file_label: str, errors: list[str]) -> None:
    stack: list[tuple[str, int]] = []
    dir_re = re.compile(r"^[ \t]*#[ \t]*(if|ifdef|ifndef|elif|else|endif)\b")
    for line_no, line in enumerate(clean_src.splitlines(), start=1):
        m = dir_re.match(line)
        if not m:
            continue
        kw = m.group(1)
        if kw in ("if", "ifdef", "ifndef"):
            stack.append((kw, line_no))
        elif kw in ("elif", "else"):
            if not stack:
                errors.append(f"{file_label}:{line_no}: stray '#{kw}' without matching '#if'.")
        elif kw == "endif":
            if not stack:
                errors.append(f"{file_label}:{line_no}: stray '#endif' without matching '#if'.")
            else:
                stack.pop()
    if stack:
        kw, ln = stack[-1]
        errors.append(f"{file_label}:{ln}: unclosed '#{kw}' directive.")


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


def _check_fragment_safety(clean_msl: str, sig: str, body_open: int, file_label: str, pass_name: str, errors: list[str]) -> None:
    # 1. Reject duplicate [[position]] (both explicit duplicates and alongside [[stage_in]]).
    pos_count = len(re.findall(r"\[\[position\]\]", sig))
    has_stage_in = "[[stage_in]]" in sig
    if pos_count > 1 or (has_stage_in and pos_count >= 1):
        errors.append(
            f"{file_label}: pass '{pass_name}' has duplicate [[position]] attribute "
            "(remove fragment [[position]] param and initialize from in.position)."
        )

    # 2. Reject undeclared `out.` member accesses inside fragment body.
    body_close = _find_matching_brace(clean_msl, body_open)
    if body_close == -1:
        return
    body = clean_msl[body_open + 1 : body_close]

    # 3. Reject any `in.<field>` inside fragment body that is not a declared member of struct FullscreenOut.
    fs_out_m = re.search(r"\bstruct\s+FullscreenOut\s*\{(.*?)\}\s*;", clean_msl, re.DOTALL)
    allowed_in_fields = {"position", "uv"}
    if fs_out_m:
        parsed_fields = set(
            re.findall(r"\b(?:float[234]?|half[234]?|int[234]?|uint[234]?)\s+([A-Za-z_][A-Za-z0-9_]*)\b", fs_out_m.group(1))
        )
        if parsed_fields:
            allowed_in_fields = parsed_fields
    for im in re.finditer(r"(?<![A-Za-z0-9_.])in\.([A-Za-z_][A-Za-z0-9_]*)\b", body):
        fld = im.group(1)
        if fld not in allowed_in_fields:
            errors.append(
                f"{file_label}: pass '{pass_name}' references 'in.{fld}', which is not a member of "
                f"struct FullscreenOut ({sorted(allowed_in_fields)})."
            )
            break
    if re.search(r"(?<![A-Za-z0-9_])out\.[A-Za-z_]", body):
        has_param_decl = bool(re.search(r"\b[A-Za-z_][A-Za-z0-9_]*\s+out\b", sig))
        has_local_decl = bool(re.search(r"\b[A-Za-z_][A-Za-z0-9_]*\s+out\s*(?:=|;|\[)", body))
        if not has_param_decl and not has_local_decl:
            errors.append(
                f"{file_label}: pass '{pass_name}' references undeclared 'out.' identifier in fragment body."
            )
        elif re.search(r"\bmain0_out\s+out\b", body):
            out_struct = re.search(r"\bstruct\s+main0_out\s*\{(.*?)\}\s*;", clean_msl, re.DOTALL)
            if not out_struct:
                errors.append(
                    f"{file_label}: pass '{pass_name}' declares 'main0_out out' without 'struct main0_out'."
                )
            elif "[[color(" in out_struct.group(1):
                errors.append(
                    f"{file_label}: pass '{pass_name}' 'struct main0_out' must not retain [[color(N)]] attributes."
                )


def _validate_named_struct(
    clean_src: str,
    struct_name: str,
    expected_fields: tuple[tuple[str, str, int, int], ...],
    file_label: str,
    errors: list[str],
    *,
    required: bool = True,
) -> None:
    m = re.search(rf"\bstruct\s+{re.escape(struct_name)}\s*\{{(.*?)\}}\s*;", clean_src, re.DOTALL)
    if not m:
        if required:
            errors.append(f"{file_label}: missing 'struct {struct_name}' definition.")
        return
    body = m.group(1)
    decls = [ln.strip().rstrip(";") for ln in body.split(";") if ln.strip()]
    if len(decls) != len(expected_fields):
        errors.append(
            f"{file_label}: {struct_name} field count mismatch "
            f"(got {len(decls)}, expected {len(expected_fields)})."
        )
        return
    for idx, (decl, (exp_name, exp_type, _off, _sz)) in enumerate(
        zip(decls, expected_fields)
    ):
        norm = re.sub(r"\s+", " ", decl)
        if exp_name == "customParams":
            expected = "float customParams[32]"
        else:
            expected = f"{exp_type} {exp_name}"
        if norm != expected:
            errors.append(
                f"{file_label}: {struct_name} field #{idx} mismatch "
                f"(got '{norm}', expected '{expected}')."
            )


def _validate_uniforms_struct(clean_src: str, file_label: str, errors: list[str]) -> None:
    _validate_named_struct(clean_src, "MRTXFrameUniforms", FRAME_UNIFORMS_STRUCT_FIELDS, file_label, errors, required=True)
    _validate_named_struct(
        clean_src,
        "MRTXExtendedUniforms",
        EXTENDED_UNIFORMS_STRUCT_FIELDS,
        file_label,
        errors,
        required=bool(re.search(r"\bMRTXExtendedUniforms\s*&", clean_src)),
    )
    _validate_named_struct(
        clean_src,
        "MRTXShadowUniforms",
        SHADOW_UNIFORMS_STRUCT_FIELDS,
        file_label,
        errors,
        required=bool(re.search(r"\bMRTXShadowUniforms\s*&", clean_src)),
    )


def _validate_manifest(manifest: Any, pack_dir: Path, errors: list[str], warnings: list[str]) -> list[dict[str, Any]]:
    if not isinstance(manifest, dict):
        errors.append("manifest.json: top-level JSON value must be an object.")
        return []

    for req_str in ("id", "name", "author", "version", "type"):
        if not isinstance(manifest.get(req_str), str) or not manifest[req_str].strip():
            errors.append(f"manifest.json: missing or invalid string field '{req_str}'.")

    fmt_ver = manifest.get("format_version")
    rt_target = str(manifest.get("runtime_target", ""))
    if fmt_ver not in SUPPORTED_FORMAT_VERSIONS or isinstance(fmt_ver, bool):
        errors.append(f"manifest.json: 'format_version' must be one of {SUPPORTED_FORMAT_VERSIONS}.")
    elif rt_target == "universal" and fmt_ver != UNIVERSAL_FORMAT_VERSION:
        errors.append(
            f"manifest.json: runtime_target 'universal' requires format_version {UNIVERSAL_FORMAT_VERSION}."
        )
    elif rt_target and rt_target != "universal" and fmt_ver != FORMAT_VERSION:
        warnings.append(
            f"manifest.json: format_version {fmt_ver} differs from legacy target '{rt_target}' default ({FORMAT_VERSION})."
        )

    cf_dict = manifest.get("colortex_formats")
    if cf_dict is not None:
        if not isinstance(cf_dict, dict):
            errors.append("manifest.json: 'colortex_formats' must be an object.")
        else:
            for k, v in cf_dict.items():
                if not isinstance(v, str) or v.lower() not in SUPPORTED_PIXEL_FORMATS:
                    errors.append(f"manifest.json: colortex_formats['{k}'] invalid format '{v}'.")

    cc_dict = manifest.get("colortex_clear")
    if cc_dict is not None:
        if not isinstance(cc_dict, dict) or not all(isinstance(v, bool) for v in cc_dict.values()):
            errors.append("manifest.json: 'colortex_clear' must be an object mapping buffer names to booleans.")

    cm_dict = manifest.get("colortex_mipmaps")
    if cm_dict is not None:
        if not isinstance(cm_dict, dict) or not all(isinstance(v, bool) for v in cm_dict.values()):
            errors.append("manifest.json: 'colortex_mipmaps' must be an object mapping buffer names to booleans.")

    shadow_dict = manifest.get("shadow")
    if shadow_dict is not None:
        if not isinstance(shadow_dict, dict):
            errors.append("manifest.json: 'shadow' must be an object.")
        else:
            for req_sk in ("resolution", "distance", "sun_path_rotation", "hardware_filtering"):
                if req_sk not in shadow_dict:
                    errors.append(f"manifest.json: 'shadow' missing required key '{req_sk}'.")

    if manifest.get("type") not in SUPPORTED_PACK_TYPES:
        errors.append(f"manifest.json: 'type' must be one of {SUPPORTED_PACK_TYPES}.")

    options = manifest.get("options")
    opt_lookup: dict[str, dict[str, Any]] = {}
    uniform_slots: set[int] = set()
    const_slots: set[int] = set()

    if not isinstance(options, list):
        errors.append("manifest.json: 'options' must be an array.")
    else:
        for i, opt in enumerate(options):
            if not isinstance(opt, dict):
                errors.append(f"manifest.json: options[{i}] must be an object.")
                continue
            oid = opt.get("id")
            if not isinstance(oid, str) or not oid:
                errors.append(f"manifest.json: options[{i}] missing non-empty 'id'.")
                continue
            if oid in opt_lookup:
                errors.append(f"manifest.json: duplicate option id '{oid}'.")
            opt_lookup[oid] = opt

            for req_str in ("label", "category", "type", "binding"):
                if not isinstance(opt.get(req_str), str) or not opt[req_str]:
                    errors.append(f"manifest.json: option '{oid}' missing string '{req_str}'.")

            otype = opt.get("type")
            binding = opt.get("binding")
            slot = opt.get("slot")

            if otype not in SUPPORTED_OPTION_TYPES:
                errors.append(f"manifest.json: option '{oid}' invalid type '{otype}'.")
            if binding not in SUPPORTED_OPTION_BINDINGS:
                errors.append(f"manifest.json: option '{oid}' invalid binding '{binding}'.")
            if not isinstance(slot, int) or isinstance(slot, bool) or slot < 0:
                errors.append(f"manifest.json: option '{oid}' invalid integer slot '{slot}'.")
            elif binding == "uniform":
                if slot >= MAX_UNIFORM_SLOTS:
                    errors.append(
                        f"manifest.json: option '{oid}' uniform slot {slot} exceeds max {MAX_UNIFORM_SLOTS - 1}."
                    )
                if slot in uniform_slots:
                    errors.append(f"manifest.json: duplicate uniform slot {slot} on option '{oid}'.")
                uniform_slots.add(slot)
            elif binding == "constant":
                if slot in const_slots:
                    errors.append(f"manifest.json: duplicate constant slot {slot} on option '{oid}'.")
                const_slots.add(slot)

            if "default" not in opt:
                errors.append(f"manifest.json: option '{oid}' missing 'default'.")
            if otype == "enum":
                vals = opt.get("values")
                if not isinstance(vals, list) or not vals or not all(isinstance(v, str) for v in vals):
                    errors.append(f"manifest.json: enum option '{oid}' must have non-empty string array 'values'.")
                elif not isinstance(opt.get("default"), int) or not (0 <= opt["default"] < len(vals)):
                    errors.append(f"manifest.json: enum option '{oid}' default must be valid int index.")

    profiles = manifest.get("profiles")
    if not isinstance(profiles, dict) or not profiles:
        errors.append("manifest.json: 'profiles' must be a non-empty object.")
    else:
        for pname, pdict in profiles.items():
            if not isinstance(pdict, dict):
                errors.append(f"manifest.json: profile '{pname}' must be an object.")
                continue
            for opt_id, val in pdict.items():
                if opt_id not in opt_lookup:
                    warnings.append(f"manifest.json: profile '{pname}' references unknown option '{opt_id}'.")
                    continue
                otype = opt_lookup[opt_id].get("type")
                if otype == "bool" and not isinstance(val, bool):
                    errors.append(f"manifest.json: profile '{pname}.{opt_id}' must be bool.")
                elif otype in ("int", "enum") and (not isinstance(val, int) or isinstance(val, bool)):
                    errors.append(f"manifest.json: profile '{pname}.{opt_id}' must be int.")
                elif otype == "float" and (not isinstance(val, (int, float)) or isinstance(val, bool)):
                    errors.append(f"manifest.json: profile '{pname}.{opt_id}' must be numeric.")

    passes = manifest.get("passes")
    valid_passes: list[dict[str, Any]] = []
    if not isinstance(passes, list) or not passes:
        errors.append("manifest.json: 'passes' must be a non-empty array.")
        return []

    final_count = 0
    for i, p in enumerate(passes):
        if not isinstance(p, dict):
            errors.append(f"manifest.json: passes[{i}] must be an object.")
            continue
        for req_str in ("name", "shader_file", "fragment_function", "output", "pixel_format"):
            if not isinstance(p.get(req_str), str) or not p[req_str]:
                errors.append(f"manifest.json: passes[{i}] missing string '{req_str}'.")
        pf = str(p.get("pixel_format", "")).lower()
        if pf not in SUPPORTED_PIXEL_FORMATS:
            errors.append(f"manifest.json: passes[{i}] invalid pixel_format '{p.get('pixel_format')}'.")
        sc = p.get("scale")
        if not isinstance(sc, (int, float)) or isinstance(sc, bool) or sc <= 0.1:
            errors.append(f"manifest.json: passes[{i}] scale must be a number > 0.1.")
        inputs = p.get("inputs")
        if not isinstance(inputs, list) or not all(isinstance(x, str) for x in inputs):
            errors.append(f"manifest.json: passes[{i}] 'inputs' must be an array of strings.")
        if p.get("is_final") is True:
            final_count += 1
        elif not isinstance(p.get("is_final"), bool):
            errors.append(f"manifest.json: passes[{i}] 'is_final' must be a boolean.")
        out_targets = p.get("output_targets")
        if out_targets is not None:
            is_geom_void_ok = p.get("stage") in ("gbuffers", "shadow")
            if not isinstance(out_targets, list) or not all(isinstance(x, str) for x in out_targets) or (not out_targets and not is_geom_void_ok):
                errors.append(f"manifest.json: passes[{i}] 'output_targets' must be a non-empty array of strings.")
            elif len(out_targets) > MAX_METAL_COLOR_ATTACHMENTS:
                errors.append(
                    f"manifest.json: passes[{i}] 'output_targets' exceeds Metal limit ({MAX_METAL_COLOR_ATTACHMENTS})."
                )
        stage_val = p.get("stage")
        if stage_val is not None and stage_val not in SUPPORTED_PASS_STAGES:
            errors.append(f"manifest.json: passes[{i}] invalid stage '{stage_val}'.")
        vlayout_val = p.get("vertex_layout")
        if vlayout_val is not None and vlayout_val not in SUPPORTED_VERTEX_LAYOUTS:
            errors.append(f"manifest.json: passes[{i}] invalid vertex_layout '{vlayout_val}'.")
        vfn_val = p.get("vertex_function")
        if vfn_val is not None and (not isinstance(vfn_val, str) or not vfn_val.strip()):
            errors.append(f"manifest.json: passes[{i}] invalid vertex_function '{vfn_val}'.")
        fb_val = p.get("flip_buffers")
        if fb_val is not None and (not isinstance(fb_val, list) or not all(isinstance(x, str) for x in fb_val)):
            errors.append(f"manifest.json: passes[{i}] 'flip_buffers' must be an array of strings.")
        sf = p.get("shader_file")
        if isinstance(sf, str) and sf:
            if not (pack_dir / sf).is_file():
                errors.append(f"manifest.json: passes[{i}] references missing shader file '{sf}'.")
        valid_passes.append(p)

    if final_count == 0:
        errors.append("manifest.json: at least one pass must set 'is_final': true.")

    return valid_passes


def validate_mclpack(pack_dir: str | Path) -> ValidationResult:
    """Validate an entire .mclpack directory statically."""
    root = Path(pack_dir)
    errors: list[str] = []
    warnings: list[str] = []
    checked_files: list[str] = []

    if not root.is_dir():
        return ValidationResult(passed=False, errors=[f"Pack directory does not exist: {root}"])

    manifest_path = root / "manifest.json"
    if not manifest_path.is_file():
        return ValidationResult(passed=False, errors=["Missing manifest.json"])
    checked_files.append("manifest.json")

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return ValidationResult(passed=False, errors=[f"Failed to parse manifest.json: {exc}"])

    passes = _validate_manifest(manifest, root, errors, warnings)
    shader_cache: dict[str, tuple[str, str]] = {}

    for p in passes:
        sf = p.get("shader_file")
        frag_fn = p.get("fragment_function")
        vert_fn = p.get("vertex_function") or "mrtx_fullscreen_vs"
        pass_stage = str(p.get("stage") or "")
        is_geom_pass = (pass_stage in ("shadow", "gbuffers")) or (vert_fn != "mrtx_fullscreen_vs")
        pass_name = p.get("name", "?")
        inputs = p.get("inputs", [])
        if not isinstance(sf, str) or not (root / sf).is_file():
            continue

        if sf not in shader_cache:
            try:
                raw_msl = (root / sf).read_text(encoding="utf-8")
            except OSError as exc:
                errors.append(f"{sf}: failed to read file: {exc}")
                continue
            clean_msl = _strip_comments_and_strings(raw_msl)
            shader_cache[sf] = (raw_msl, clean_msl)
            checked_files.append(sf)

            if not raw_msl.strip():
                errors.append(f"{sf}: shader file is empty.")
                continue

            _check_balanced_delimiters(clean_msl, sf, errors)
            _check_balanced_directives(clean_msl, sf, errors)
            _validate_uniforms_struct(clean_msl, sf, errors)

            if is_geom_pass:
                if not re.search(rf"\bvertex\s+[A-Za-z_][A-Za-z0-9_]*\s+{re.escape(vert_fn)}\s*\(", clean_msl):
                    errors.append(f"{sf}: missing geometry vertex entry point '{vert_fn}'.")
            elif not re.search(r"\bvertex\s+FullscreenOut\s+mrtx_fullscreen_vs\s*\(", clean_msl):
                errors.append(f"{sf}: missing vertex entry point 'mrtx_fullscreen_vs'.")

            for pat, msg in FORBIDDEN_MSL_PATTERNS:
                if re.search(pat, clean_msl):
                    errors.append(f"{sf}: {msg}.")

            for pat, msg in FORBIDDEN_GLSL_LEFTOVERS:
                if re.search(pat, clean_msl):
                    errors.append(f"{sf}: {msg}.")

        raw_msl, clean_msl = shader_cache[sf]
        if not isinstance(frag_fn, str) or not frag_fn:
            continue

        if is_geom_pass:
            vm = re.search(
                rf"\bvertex\s+([A-Za-z_][A-Za-z0-9_]*)\s+{re.escape(vert_fn)}\s*\((.*?)\)\s*\{{",
                clean_msl,
                re.DOTALL,
            )
            vout_struct_name = ""
            if not vm:
                errors.append(f"{sf}: pass '{pass_name}' missing vertex entry point '{vert_fn}'.")
            else:
                vout_struct_name = vm.group(1)
                vsig = vm.group(2)
                if f"MRTXRenderChunkVGlobal" not in vsig or f"[[buffer({VERT_BEDROCK_GLOBAL_BUFFER_SLOT})]]" not in vsig:
                    errors.append(
                        f"{sf}: pass '{pass_name}' vertex entry missing MRTXRenderChunkVGlobal [[buffer({VERT_BEDROCK_GLOBAL_BUFFER_SLOT})]]."
                    )
                for bslot_s in re.findall(r"\[\[buffer\((\d+)\)\]\]", vsig):
                    if int(bslot_s) == VERT_STREAM_BUFFER_SLOT:
                        errors.append(
                            f"{sf}: pass '{pass_name}' vertex buffer binding collides with Bedrock vertex stream [[buffer({VERT_STREAM_BUFFER_SLOT})]]."
                        )

            fm = re.search(
                rf"\bfragment\s+([A-Za-z_][A-Za-z0-9_]*)\s+{re.escape(frag_fn)}\s*\((.*?)\)\s*\{{",
                clean_msl,
                re.DOTALL,
            )
            if not fm:
                errors.append(
                    f"{sf}: pass '{pass_name}' missing geometry fragment entry point '{frag_fn}'."
                )
                continue
            sig = fm.group(2)
            # Verify every fragment [[user(locnN)]] input exists in vertex output with matching type.
            fin_m = re.search(r"([A-Za-z_][A-Za-z0-9_]*)\s+[A-Za-z_][A-Za-z0-9_]*\s*\[\[stage_in\]\]", sig)
            if fin_m and vout_struct_name:
                fin_struct_m = re.search(rf"\bstruct\s+{re.escape(fin_m.group(1))}\s*\{{(.*?)\}}\s*;", clean_msl, re.DOTALL)
                vout_struct_m = re.search(rf"\bstruct\s+{re.escape(vout_struct_name)}\s*\{{(.*?)\}}\s*;", clean_msl, re.DOTALL)
                if fin_struct_m and vout_struct_m:
                    v_locs = {
                        int(loc): typ
                        for typ, loc in re.findall(
                            r"\b(float[234]?|int[234]?|uint[234]?|half[234]?)\s+[A-Za-z_][A-Za-z0-9_]*\s*\[\[user\(locn(\d+)\)",
                            vout_struct_m.group(1),
                        )
                    }
                    for typ, loc_s in re.findall(
                        r"\b(float[234]?|int[234]?|uint[234]?|half[234]?)\s+[A-Za-z_][A-Za-z0-9_]*\s*\[\[user\(locn(\d+)\)",
                        fin_struct_m.group(1),
                    ):
                        loc = int(loc_s)
                        if loc not in v_locs:
                            errors.append(
                                f"{sf}: pass '{pass_name}' fragment locn{loc} missing from vertex output '{vout_struct_name}'."
                            )
                        elif v_locs[loc] != typ:
                            errors.append(
                                f"{sf}: pass '{pass_name}' locn{loc} type mismatch (vert '{v_locs[loc]}' vs frag '{typ}')."
                            )
        else:
            fm = re.search(
                rf"\bfragment\s+(float4|{re.escape(MRTX_MRT_STRUCT_NAME)})\s+{re.escape(frag_fn)}\s*\((.*?)\)\s*\{{",
                clean_msl,
                re.DOTALL,
            )
            if not fm:
                errors.append(
                    f"{sf}: pass '{pass_name}' missing fragment entry point "
                    f"'fragment (float4|{MRTX_MRT_STRUCT_NAME}) {frag_fn}(...)'."
                )
                continue

            ret_kind = fm.group(1)
            sig = fm.group(2)
            if ret_kind == MRTX_MRT_STRUCT_NAME:
                if p.get("is_final") is True:
                    errors.append(
                        f"{sf}: final pass '{pass_name}' must return float4, not '{MRTX_MRT_STRUCT_NAME}'."
                    )
                mrt_m = re.search(rf"\bstruct\s+{re.escape(MRTX_MRT_STRUCT_NAME)}\s*\{{(.*?)\}}\s*;", clean_msl, re.DOTALL)
                if not mrt_m:
                    errors.append(f"{sf}: pass '{pass_name}' returns '{MRTX_MRT_STRUCT_NAME}' without defining the struct.")
                else:
                    color_slots = [int(s) for s in re.findall(r"\[\[color\((\d+)\)\]\]", mrt_m.group(1))]
                    if not color_slots:
                        errors.append(f"{sf}: struct {MRTX_MRT_STRUCT_NAME} has no [[color(N)]] outputs.")
                    elif any(sl >= MAX_METAL_COLOR_ATTACHMENTS for sl in color_slots):
                        errors.append(
                            f"{sf}: struct {MRTX_MRT_STRUCT_NAME} contains color slot >= {MAX_METAL_COLOR_ATTACHMENTS}."
                        )
            _check_fragment_safety(clean_msl, sig, fm.end() - 1, sf, pass_name, errors)
        # A specialized universal entry may have no frame/shadow dependencies.
        # Check the actual stage, not declarations belonging to its vertex pair.
        body_end = _find_matching_brace(clean_msl, fm.end() - 1)
        fragment = clean_msl[fm.end():body_end]
        rt_target = str(manifest.get("runtime_target", ""))
        specialized = rt_target == "universal" and body_end >= 0
        if ((not specialized or re.search(r"\bmrtx_u\b", fragment))
                and f"[[buffer({FRAME_UNIFORMS_BUFFER_SLOT})]]" not in sig):
            errors.append(f"{sf}: pass '{pass_name}' missing MRTXFrameUniforms [[buffer({FRAME_UNIFORMS_BUFFER_SLOT})]].")

        # Require [[buffer(2)]] MRTXShadowUniforms for v0.8+ passes that sample shadow maps.
        if (rt_target != "v0.4" and any(in_name in SHADOW_TRIGGER_SAMPLERS for in_name in inputs)
                and (not specialized or re.search(r"\bmrtx_shu\b", fragment))):
            if f"[[buffer({SHADOW_UNIFORMS_BUFFER_SLOT})]]" not in sig:
                errors.append(
                    f"{sf}: pass '{pass_name}' samples shadow maps but is missing "
                    f"MRTXShadowUniforms [[buffer({SHADOW_UNIFORMS_BUFFER_SLOT})]]."
                )

        # Reject constant zero stub returns in composite* / final passes.
        if pass_name.lower().startswith("composite") or p.get("is_final") is True:
            body_close_stub = _find_matching_brace(clean_msl, fm.end() - 1)
            fb_stub = clean_msl[fm.end() : body_close_stub] if body_close_stub != -1 else ""
            if re.search(r"\breturn\s+(?:_mrtx_finite4\s*\(\s*)?float4\s*\(\s*0(?:\.0+)?\s*\)\s*\)?\s*;", fb_stub):
                errors.append(f"{sf}: pass '{pass_name}' contains stubbed return float4(0).")

        # Hard check on final pass: reject constant-black outputs or passes with 0 used texture inputs.
        if p.get("is_final") is True:
            all_tex_vars = re.findall(
                r"\b(?:depth2d|texture2d)<float>\s+([A-Za-z_][A-Za-z0-9_]*)\s*\[\[texture\(\d+\)\]\]",
                sig,
            )
            used_tex_vars = [v for v in all_tex_vars if not v.startswith("_mrtx_unused_tex_")]
            body_close = _find_matching_brace(clean_msl, fm.end() - 1)
            frag_body = clean_msl[fm.end() : body_close] if body_close != -1 else ""
            is_const_black = bool(
                re.search(
                    r"\breturn\s+float4\s*\(\s*0(?:\.0+)?\s*,\s*0(?:\.0+)?\s*,\s*0(?:\.0+)?\s*,\s*1(?:\.0+)?\s*\)\s*;",
                    frag_body,
                )
                or (
                    re.search(
                        r"\b(?:out\.)?[A-Za-z_][A-Za-z0-9_]*\s*=\s*float4\s*\(\s*0(?:\.0+)?\s*,\s*0(?:\.0+)?\s*,\s*0(?:\.0+)?\s*,\s*1(?:\.0+)?\s*\)\s*;",
                        frag_body,
                    )
                    and ".sample(" not in frag_body
                )
            )
            if not used_tex_vars:
                errors.append(
                    f"{sf}: final pass '{pass_name}' has 0 used texture inputs "
                    "(all samplers eliminated as _mrtx_unused_tex_* or none bound)."
                )
            elif is_const_black:
                errors.append(
                    f"{sf}: final pass '{pass_name}' returns constant black float4(0.0, 0.0, 0.0, 1.0)."
                )

        # Validate texture bindings match manifest.passes[i].inputs index-for-index.
        tex_matches = re.findall(
            r"\b(depth2d|texture2d)<float>\s+[A-Za-z_][A-Za-z0-9_]*\s*\[\[texture\((\d+)\)\]\]",
            sig,
        )
        bound_by_slot: dict[int, str] = {int(slot): f"{kind}<float>" for kind, slot in tex_matches}
        for idx, in_name in enumerate(inputs):
            if idx not in bound_by_slot:
                errors.append(f"{sf}: pass '{pass_name}' missing [[texture({idx})]] for input '{in_name}'.")
                continue
            expected_kind = RUNTIME_TEXTURES.get(in_name)
            if in_name == "depthtex0" and rt_target == "v0.8":
                expected_kind = "texture2d<float>"
            if expected_kind and bound_by_slot[idx] != expected_kind:
                errors.append(
                    f"{sf}: pass '{pass_name}' slot [[texture({idx})]] ('{in_name}') has type "
                    f"'{bound_by_slot[idx]}', expected '{expected_kind}'."
                )

        # Geometry owns a third sampler exclusively for the material atlas.
        for s_slot_str in re.findall(r"\[\[sampler\((\d+)\)\]\]", sig):
            s_slot = int(s_slot_str)
            if s_slot not in (0, 1) and not (is_geom_pass and s_slot == 2):
                errors.append(
                    f"{sf}: pass '{pass_name}' uses unsupported [[sampler({s_slot})]]."
                )

        # Validate declared function constants exist in manifest options with binding == "constant".
        declared_fcs = {int(x) for x in re.findall(r"\[\[function_constant\((\d+)\)\]\]", clean_msl)}
        manifest_fc_slots = {
            opt.get("slot")
            for opt in (manifest.get("options") or [])
            if isinstance(opt, dict) and opt.get("binding") == "constant"
        }
        if rt_target == "universal":
            manifest_fc_slots.add(CUTOUT_DISCARD_CONSTANT_ID)
        for fc_slot in sorted(declared_fcs):
            if fc_slot not in manifest_fc_slots:
                errors.append(
                    f"{sf}: [[function_constant({fc_slot})]] has no matching constant option in manifest.json."
                )

    return ValidationResult(
        passed=(len(errors) == 0),
        errors=errors,
        warnings=warnings,
        checked_files=checked_files,
    )
