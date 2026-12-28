"""Deterministic self-healing GLSL 450 repair loop for glslangValidator diagnostics.

Handles the recurring real-world OptiFine/Iris failure classes deterministically
(up to MAX_REPAIR_ITERATIONS per pass) and records every repair tag in reports:
1. 'X' : undeclared identifier  -> OptiFine constants -> Iris uniforms -> typed zero global
2. 'X' : redefinition           -> comment out duplicate top-level declaration
3. 'binding' : sampler requires -> assign next free layout(set = 0, binding = N)
4. type / overload / const      -> safe GLSL 120->450 casts, coord .xy lowering, const strip
"""

from __future__ import annotations

from dataclasses import dataclass, field
import re

from .contract import (
    ALL_KNOWN_SAMPLERS,
    BUFFER_ALIASES,
    IRIS_UNIFORM_MAP,
    OPTIFINE_DEFAULT_CONSTANTS,
    PROTECTED_GEOMETRY_BUILTINS,
)

MAX_REPAIR_ITERATIONS = 4

_ERR_LINE_RE = re.compile(
    r"ERROR:\s*[^\r\n]+?:(\d+):\s*(?:'([^']*)'\s*:\s*)?(.+)"
)


def diagnostic_context(source: str, diagnostics: str) -> str:
    """Resolve only lines glslang rejected, excluding inactive preprocessor branches."""
    lines = source.splitlines()
    numbers = dict.fromkeys(int(m.group(1)) for m in _ERR_LINE_RE.finditer(diagnostics))
    return "\n".join(f"line {n}: {lines[n - 1][:240]}" for n in numbers if 0 < n <= len(lines))


_UNDECLARED_RE = re.compile(r"^undeclared identifier\s*$", re.IGNORECASE)
_REDEF_RE = re.compile(r"^redefinition\s*$", re.IGNORECASE)
_BINDING_RE = re.compile(r"requires\s+layout\s*\(\s*binding\s*=\s*X\s*\)", re.IGNORECASE)
_CONST_ASSIGN_RE = re.compile(r"(?:cannot assign|l-value required.*const|const.*non-constant|must be a constant expression)", re.IGNORECASE)
_NO_MATCHING_OVERLOAD_RE = re.compile(r"no matching overloaded function found", re.IGNORECASE)
_CONVERT_RE = re.compile(r"cannot convert from '([^']+)' to '([^']+)'", re.IGNORECASE)
_SAMPLER_LINE_RE = re.compile(
    r"^[ \t]*(?:layout[ \t]*\([^)]*\)[ \t]*)?uniform[ \t]+(?:(?:lowp|mediump|highp)[ \t]+)?"
    r"([iu]?sampler(?:1D|2D|3D|Cube|2DRect|2DArray)(?:Shadow|Array)?)[ \t]+([^;]+);(.*)$"
)
_HDR_ANCHOR = "// [MRTX auto-repair globals]"
_ZERO_BY_TYPE = {
    "float": "0.0",
    "int": "0",
    "uint": "0u",
    "bool": "false",
    "vec2": "vec2(0.0)",
    "vec3": "vec3(0.0)",
    "vec4": "vec4(0.0)",
    "ivec2": "ivec2(0)",
    "ivec3": "ivec3(0)",
    "ivec4": "ivec4(0)",
    "mat2": "mat2(1.0)",
    "mat3": "mat3(1.0)",
    "mat4": "mat4(1.0)",
}


@dataclass
class RepairOutcome:
    glsl_source: str
    changed: bool
    tags: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    next_binding: int = 0
    new_samplers: list[tuple[str, str, bool]] = field(default_factory=list)  # (logical_name, manifest_name, is_depth_any)


def _infer_identifier_type(ident: str, line: str) -> str:
    """Heuristically infer a safe GLSL type for an undeclared identifier from context."""
    low = ident.lower()
    if any(k in low for k in ("matrix", "mat4", "modelview", "projection")):
        return "mat4"
    if "resolution" in low or "count" in low or low.endswith(("index", "id", "mode", "samples")):
        return "int" if re.search(rf"\b(?:int|ivec\d)\s*\(\s*{re.escape(ident)}\b|\[\s*{re.escape(ident)}\s*\]|%\s*{re.escape(ident)}\b", line) else "float"
    if re.search(rf"\b{re.escape(ident)}\s*\.\s*(?:rgba|xyzw|w|a)\b", line):
        return "vec4"
    if re.search(rf"\b{re.escape(ident)}\s*\.\s*(?:rgb|xyz|z|b)\b", line):
        return "vec3"
    if re.search(rf"\b{re.escape(ident)}\s*\.\s*(?:rg|xy|st|uv)\b", line):
        return "vec2"
    if re.search(rf"\b(?:vec4)\s+\w+\s*=\s*{re.escape(ident)}\b|\b{re.escape(ident)}\s*=\s*vec4\b", line):
        return "vec4"
    if re.search(rf"\b(?:vec3)\s+\w+\s*=\s*{re.escape(ident)}\b|\b{re.escape(ident)}\s*=\s*vec3\b", line):
        return "vec3"
    if re.search(rf"\b(?:vec2)\s+\w+\s*=\s*{re.escape(ident)}\b|\b{re.escape(ident)}\s*=\s*vec2\b", line):
        return "vec2"
    if re.search(rf"\b(?:mat4)\s+\w+\s*=\s*{re.escape(ident)}\b|\b{re.escape(ident)}\s*\*\s*vec4\b", line):
        return "mat4"
    if re.search(rf"\b(?:mat3)\s+\w+\s*=\s*{re.escape(ident)}\b|\b{re.escape(ident)}\s*\*\s*vec3\b", line):
        return "mat3"
    if re.search(rf"\bif\s*\(\s*!?\s*{re.escape(ident)}\s*\)|&&\s*!?\s*{re.escape(ident)}\b|\|\|\s*!?\s*{re.escape(ident)}\b", line):
        return "bool"
    if re.search(rf"\b(?:is|has|enable|use|disable)[A-Z_]", ident) or low.startswith(("is_", "has_", "enable_", "use_")):
        return "bool"
    if re.search(rf"\bcolor\b|\bcolour\b", low):
        return "vec3"
    return "float"


def _find_insertion_line(lines: list[str]) -> int:
    """Find safe global-scope insertion index right after uniforms / MRTX header."""
    for i, ln in enumerate(lines):
        if _HDR_ANCHOR in ln:
            return i + 1
    idx = 1
    for i, ln in enumerate(lines[:160]):
        s = ln.strip()
        if (
            s.startswith("layout(")
            or s.startswith("const ")
            or s.startswith("#define ")
            or s.startswith("#endif")
            or s.startswith("} mrtx_u;")
        ):
            idx = i + 1
    return min(idx, len(lines))


def _insert_declarations(lines: list[str], decls: list[str]) -> list[str]:
    if not decls:
        return lines
    pos = _find_insertion_line(lines)
    if pos > 0 and _HDR_ANCHOR in lines[pos - 1]:
        return lines[:pos] + decls + lines[pos:]
    return lines[:pos] + [_HDR_ANCHOR, *decls] + lines[pos:]


def _infer_vec_size(type_desc: str) -> int | None:
    m = re.search(r"([234])-component vector", type_desc)
    if m:
        return int(m.group(1))
    m2 = re.search(r"\b[iub]?vec([234])\b", type_desc)
    if m2:
        return int(m2.group(1))
    return None


def _repair_type_on_line(line: str, msg: str) -> tuple[str | None, str | None]:
    """Apply conservative line-level type/overload fixes common in GLSL 120 packs."""
    # 1. `texture(s, vec3)` / `textureLod(s, vec3, lod)` overload mismatch -> lower coord to .xy.
    if _NO_MATCHING_OVERLOAD_RE.search(msg):
        if "texture(" in line:
            new_ln = re.sub(
                r"\b(texture|textureLod)\s*\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*,\s*(vec3\([^)]*\))",
                r"\1(\2, (\3).xy",
                line,
                count=1,
            )
            if new_ln != line:
                return new_ln, "lowered 3D lookup coord to .xy"
        # pow/max/min/clamp/mix/smoothstep with bare int literals (e.g. clamp(x, 0, 1))
        new_ln = line
        for fn in ("pow", "max", "min", "clamp", "mix", "smoothstep", "mod", "step"):
            if f"{fn}(" in new_ln:
                new_ln = re.sub(rf"(?<![.\w])(\d+)(?=[,)\s])", lambda m: f"{m.group(1)}.0", new_ln)
        if new_ln != line:
            return new_ln, "promoted integer literals to float in GLSL math call"

    # 2. const / non-constant expression qualifier mismatch -> drop leading `const`.
    if _CONST_ASSIGN_RE.search(msg):
        new_ln = re.sub(r"^([ \t]*)const([ \t]+)", r"\1", line, count=1)
        if new_ln != line:
            return new_ln, "dropped 'const' qualifier on dynamic expression"

    # 3. Implicit int <-> float / scalar -> vector assignment mismatches.
    cm = _CONVERT_RE.search(msg)
    if cm:
        src_t, dst_t = cm.group(1).lower(), cm.group(2).lower()
        if "int" in src_t and "float" in dst_t and "=" in line:
            lhs, rhs = line.split("=", 1)
            rhs_new = re.sub(r"^(\s*)(-?\d+)(\s*;)", r"\1\2.0\3", rhs)
            if rhs_new != rhs:
                return lhs + "=" + rhs_new, "promoted int literal to float"
        if "float" in src_t and "int" in dst_t and "=" in line:
            lhs, rhs = line.split("=", 1)
            semi_idx = rhs.rfind(";")
            if semi_idx != -1:
                expr = rhs[:semi_idx].strip()
                return f"{lhs}= int({expr}){rhs[semi_idx:]}", "wrapped float expression with int()"
        dst_n = _infer_vec_size(dst_t)
        src_n = _infer_vec_size(src_t)
        if dst_n and src_n is None and "float" in src_t and "=" in line:
            lhs, rhs = line.split("=", 1)
            semi_idx = rhs.rfind(";")
            if semi_idx != -1:
                expr = rhs[:semi_idx].strip()
                return f"{lhs}= vec{dst_n}({expr}){rhs[semi_idx:]}", f"splatted scalar to vec{dst_n}()"
        if dst_n and src_n and src_n > dst_n and "=" in line:
            swz = "xyz"[:dst_n]
            lhs, rhs = line.split("=", 1)
            semi_idx = rhs.rfind(";")
            if semi_idx != -1:
                expr = rhs[:semi_idx].strip()
                return f"{lhs}= ({expr}).{swz}{rhs[semi_idx:]}", f"swizzled vec{src_n} to .{swz}"

    return None, None


def repair_glsl_errors(
    glsl_source: str,
    compiler_output: str,
    *,
    pack_constants: dict[str, tuple[str, str]] | None = None,
    next_binding: int = 0,
    prior_buffer_outputs: dict[str, str] | None = None,
    is_geometry: bool = False,
) -> RepairOutcome:
    """Analyze glslangValidator stderr/stdout and apply one deterministic repair pass."""
    lines = glsl_source.split("\n")
    decls_to_insert: list[str] = []
    tags: list[str] = []
    notes: list[str] = []
    new_samplers: list[tuple[str, str, bool]] = []
    seen_undeclared: set[str] = set()
    seen_redef_lines: set[int] = set()
    seen_binding_lines: set[int] = set()
    changed = False
    cur_binding = next_binding
    pbo = prior_buffer_outputs or {}
    merged_consts: dict[str, tuple[str, str]] = dict(OPTIFINE_DEFAULT_CONSTANTS)
    if pack_constants:
        merged_consts.update(pack_constants)

    for raw_err in compiler_output.splitlines():
        em = _ERR_LINE_RE.search(raw_err)
        if not em:
            continue
        line_no = int(em.group(1))
        ident = (em.group(2) or "").strip()
        msg = em.group(3).strip()
        if line_no < 1 or line_no > len(lines):
            continue
        line_idx = line_no - 1
        src_line = lines[line_idx]

        # 1. Undeclared identifier -> OptiFine constant -> Iris uniform -> typed zero fallback.
        if ident and _UNDECLARED_RE.match(msg):
            if ident in seen_undeclared:
                continue
            # Avoid duplicate injection if already inserted earlier.
            if re.search(rf"^[ \t]*(?:const[ \t]+)?(?:[A-Za-z0-9_]+)[ \t]+{re.escape(ident)}\b", glsl_source, re.MULTILINE):
                continue
            if re.search(rf"^[ \t]*#[ \t]*define[ \t]+{re.escape(ident)}\b", glsl_source, re.MULTILINE):
                continue
            seen_undeclared.add(ident)
            # In geometry stages, never silently zero-inject known Iris/OptiFine built-ins/attributes
            # so any vertex/fragment patcher gap fails loudly during offline testing.
            if is_geometry and ident in PROTECTED_GEOMETRY_BUILTINS:
                notes.append(f"Refused auto-repair zero-injection for protected geometry symbol '{ident}' (line {line_no})")
                continue
            # Identifiers starting with "gl_" are reserved in GLSL 450; never declare them as globals.
            if ident.startswith("gl_"):
                if ident == "gl_Fog":
                    lines[line_idx] = (
                        src_line.replace("gl_Fog.color", "vec4(mrtx_u.fogColor.rgb, 1.0)")
                        .replace("gl_Fog.density", "0.0")
                        .replace("gl_Fog.start", "16.0")
                        .replace("gl_Fog.end", "256.0")
                        .replace("gl_Fog.scale", "(1.0 / 240.0)")
                    )
                    if lines[line_idx] != src_line:
                        notes.append(f"Replaced legacy gl_Fog member on line {line_no}")
                        if "auto_repaired_undeclared" not in tags:
                            tags.append("auto_repaired_undeclared")
                        changed = True
                continue
            if ident in merged_consts:
                ctype, cval = merged_consts[ident]
                decls_to_insert.append(f"const {ctype} {ident} = {cval}; // [auto_repaired_undeclared: OptiFine constant]")
                notes.append(f"Injected OptiFine constant '{ctype} {ident} = {cval}' (line {line_no})")
            elif ident in IRIS_UNIFORM_MAP:
                um = IRIS_UNIFORM_MAP[ident]
                if "mrtx_u." in um.expr:
                    decls_to_insert.append(f"#define {ident} ({um.expr}) // [auto_repaired_undeclared: Iris uniform]")
                else:
                    decls_to_insert.append(f"const {um.glsl_type} {ident} = {um.expr}; // [auto_repaired_undeclared: Iris uniform]")
                notes.append(f"Injected Iris uniform fallback '{ident}' -> {um.expr} (line {line_no})")
            else:
                inferred = _infer_identifier_type(ident, src_line)
                zero_val = _ZERO_BY_TYPE.get(inferred, "0.0")
                decls_to_insert.append(f"{inferred} {ident} = {zero_val}; // [auto_repaired_undeclared: inferred]")
                notes.append(f"Injected inferred fallback '{inferred} {ident} = {zero_val}' (line {line_no})")
            if "auto_repaired_undeclared" not in tags:
                tags.append("auto_repaired_undeclared")
            changed = True
            continue

        # 2. Redefinition -> comment out duplicate declaration on reported line.
        if ident and _REDEF_RE.match(msg):
            if line_idx in seen_redef_lines:
                continue
            stripped = src_line.strip()
            # Only safely comment out self-contained declarations (not opening braces of function bodies).
            if stripped.endswith(";") and not stripped.startswith("//"):
                seen_redef_lines.add(line_idx)
                lines[line_idx] = f"// [auto_repaired_redefinition] {stripped}"
                notes.append(f"Commented out duplicate declaration of '{ident}' at line {line_no}")
                if "auto_repaired_redefinition" not in tags:
                    tags.append("auto_repaired_redefinition")
                changed = True
                continue

        # 3. Unbound sampler -> assign next free layout(set = 0, binding = N).
        if _BINDING_RE.search(msg):
            if line_idx in seen_binding_lines:
                continue
            sm = _SAMPLER_LINE_RE.match(src_line)
            if sm:
                seen_binding_lines.add(line_idx)
                raw_names = re.sub(r"/\*.*?\*/", "", sm.group(2))
                repl_lines: list[str] = []
                for rn in raw_names.split(","):
                    uname = re.sub(r"\[[^\]]*\]", "", rn.strip().split("=")[0].strip())
                    if not uname:
                        continue
                    slot = cur_binding
                    cur_binding += 1
                    canon = BUFFER_ALIASES.get(uname, uname) if (uname in ALL_KNOWN_SAMPLERS or uname in BUFFER_ALIASES) else "colortex0"
                    manifest_fb = pbo.get(canon, canon)
                    repl_lines.append(
                        f"layout(set = 0, binding = {slot}) uniform sampler2D {uname}; // [auto_repaired_binding]"
                    )
                    new_samplers.append((uname, manifest_fb, canon in ("depthtex0", "depthtex1", "depthtex2")))
                    notes.append(f"Auto-bound sampler '{uname}' to binding={slot} (line {line_no})")
                if repl_lines:
                    lines[line_idx] = "\n".join(repl_lines)
                    if "auto_repaired_binding" not in tags:
                        tags.append("auto_repaired_binding")
                    changed = True
                    continue

        # 4. Type / overload / const-qualifier repair.
        fixed_ln, fix_desc = _repair_type_on_line(src_line, msg)
        if fixed_ln is not None and fixed_ln != src_line:
            lines[line_idx] = fixed_ln
            notes.append(f"Line {line_no}: {fix_desc}")
            if "auto_repaired_type" not in tags:
                tags.append("auto_repaired_type")
            changed = True

    if decls_to_insert:
        lines = _insert_declarations(lines, decls_to_insert)

    return RepairOutcome(
        glsl_source="\n".join(lines),
        changed=changed,
        tags=tags,
        notes=notes,
        next_binding=cur_binding,
        new_samplers=new_samplers,
    )
