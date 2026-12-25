"""Pack Inspector & recursive #include Preprocessor for Iris/OptiFine packs.

v0.2 upgrades:
- Treats shaders/world0/ as primary Overworld pass directory whenever present
  (world0/<pass> overrides root shaders/<pass>; root passes act as fallback).
- Keeps world-1/ (Nether) and world1/ (End) clearly tagged as deferred dimension packs.
- Supports arbitrary pass indices: deferred..deferred99, composite..composite99, final.
- Resolves #include relative to both shaders/ root ('/...') and current file's directory.
- Supports .inc shader headers and #pragma once deduplication.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
import posixpath
import re
import zipfile

from .contract import (
    DEFERRED_PASS_PREFIXES,
    IRIS_PROGRAM_FALLBACKS,
    PASS_EXECUTION_ORDER,
    UNIVERSAL_FALLBACK_TARGETS,
    UNIVERSAL_GEOMETRY_PASSES,
)

MAX_ZIP_ENTRIES = 10000
MAX_ZIP_UNCOMPRESSED_BYTES = 256 * 1024 * 1024  # 256 MiB safety cap
MAX_INCLUDE_DEPTH = 48

_TEXT_EXTENSIONS = (".fsh", ".vsh", ".gsh", ".csh", ".glsl", ".inc", ".properties", ".lang", ".txt", ".md")
_INCLUDE_RE = re.compile(r'^[ \t]*#[ \t]*include[ \t]+(?:"([^"]+)"|<([^>]+)>)[ \t]*(?://.*)?$')
_VERSION_RE = re.compile(r"^[ \t]*#[ \t]*version\b.*$")
_PRAGMA_ONCE_RE = re.compile(r"^[ \t]*#[ \t]*pragma[ \t]+once\b.*$")
_COMMENT_STRIP_RE = re.compile(r"//.*?$|/\*.*?\*/", re.MULTILINE | re.DOTALL)
_POST_PASS_NAME_RE = re.compile(r"^(deferred|composite)(\d{1,2})$", re.IGNORECASE)


class PreprocessorError(Exception):
    """Raised when a pack cannot be safely read or inspected."""


@dataclass
class DiscoveredPass:
    name: str
    rel_path: str  # relative to shaders/ (e.g. "world0/composite.fsh")
    raw_source: str
    source_scope: str = "root"  # "world0" | "root"
    vsh_rel_path: str | None = None
    vsh_source: str | None = None
    source_program: str | None = None  # resolved program stem when inherited via Iris fallback chain


@dataclass
class DeferredPass:
    name: str
    rel_path: str
    reason: str = "Deferred to MetalRTX v0.5"


@dataclass
class PackContents:
    source_path: str
    pack_title: str
    shaders_root_prefix: str
    files: dict[str, str]  # normalized posix paths relative to shaders/
    overworld_mode: str = "root"  # "world0" | "root"
    supported_passes: list[DiscoveredPass] = field(default_factory=list)
    deferred_passes: list[DeferredPass] = field(default_factory=list)
    dimension_overrides: list[str] = field(default_factory=list)
    properties_text: str = ""
    en_us_lang_text: str = ""
    warnings: list[str] = field(default_factory=list)


def _normalize_posix(raw: str) -> str:
    p = raw.replace("\\", "/")
    while p.startswith("./"):
        p = p[2:]
    p = posixpath.normpath(p)
    if p == ".":
        return ""
    return p


def _is_safe_zip_member(name: str) -> bool:
    if not name or name.startswith("/") or name.startswith("\\"):
        return False
    parts = PurePosixPath(name.replace("\\", "/")).parts
    return ".." not in parts


def _detect_shaders_prefix(all_paths: list[str]) -> str:
    """Find the shortest prefix ending in 'shaders/' (handles nested zip roots)."""
    candidates: list[str] = []
    for p in all_paths:
        np = _normalize_posix(p)
        parts = np.split("/")
        for idx, part in enumerate(parts):
            if part.lower() == "shaders" and idx < len(parts) - 1:
                candidates.append("/".join(parts[: idx + 1]) + "/")
                break
    if not candidates:
        raise PreprocessorError("No 'shaders/' directory found inside the shader pack.")
    candidates.sort(key=lambda s: (s.count("/"), len(s), s))
    return candidates[0]


def _decode_text(raw: bytes) -> str:
    try:
        return raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        return raw.decode("latin-1", errors="replace")


def _infer_pack_title(source_path: Path, shaders_prefix: str) -> str:
    prefix_parts = [p for p in shaders_prefix.strip("/").split("/") if p]
    if len(prefix_parts) >= 2:
        name = prefix_parts[-2]
    else:
        name = source_path.stem
    cleaned = re.sub(r"[_]+", " ", name).strip()
    cleaned = re.sub(r"-src$", "", cleaned, flags=re.IGNORECASE).strip()
    return cleaned or source_path.stem


def _load_raw_files(input_path: Path) -> tuple[dict[str, str], str, list[str]]:
    if not input_path.exists():
        raise PreprocessorError(f"Input path does not exist: {input_path}")

    raw_map: dict[str, bytes] = {}
    warnings: list[str] = []

    if input_path.is_dir():
        for fp in sorted(input_path.rglob("*")):
            if not fp.is_file():
                continue
            rel = fp.relative_to(input_path).as_posix()
            # Skip hidden VCS directories such as .git/.
            if any(part == ".git" for part in PurePosixPath(rel).parts):
                continue
            if rel.lower().endswith(_TEXT_EXTENSIONS):
                raw_map[rel] = fp.read_bytes()
    elif zipfile.is_zipfile(input_path):
        total_bytes = 0
        with zipfile.ZipFile(input_path, "r") as zf:
            infos = zf.infolist()
            if len(infos) > MAX_ZIP_ENTRIES:
                raise PreprocessorError(
                    f"Archive contains too many entries ({len(infos)} > {MAX_ZIP_ENTRIES})."
                )
            for info in infos:
                if info.is_dir():
                    continue
                norm = info.filename.replace("\\", "/")
                if not _is_safe_zip_member(norm):
                    warnings.append(f"Skipped unsafe archive entry: {info.filename}")
                    continue
                total_bytes += info.file_size
                if total_bytes > MAX_ZIP_UNCOMPRESSED_BYTES:
                    raise PreprocessorError(
                        "Archive uncompressed size exceeds safety limit (256 MiB)."
                    )
                if info.filename.lower().endswith(_TEXT_EXTENSIONS):
                    raw_map[norm] = zf.read(info)
    else:
        raise PreprocessorError(
            f"Unsupported input '{input_path}'. Expected a .zip archive or shader pack folder."
        )

    shaders_prefix = _detect_shaders_prefix(list(raw_map.keys()))
    prefix_lower = shaders_prefix.lower()
    files: dict[str, str] = {}
    for k, v in raw_map.items():
        norm = _normalize_posix(k)
        if norm.lower().startswith(prefix_lower):
            rel = norm[len(shaders_prefix) :]
            if rel:
                files[rel] = _decode_text(v)

    return files, shaders_prefix, warnings


def _is_deferred_pass_name(stem: str) -> bool:
    low = stem.lower()
    return any(low.startswith(prefix) for prefix in DEFERRED_PASS_PREFIXES)


def _is_supported_post_pass_name(stem: str) -> bool:
    low = stem.lower()
    if low == "final":
        return True
    m = _POST_PASS_NAME_RE.match(low)
    if not m:
        return False
    idx_str = m.group(2)
    if not idx_str:
        return True
    idx = int(idx_str)
    return 1 <= idx <= 99


def _collect_dir_stage_files(files: dict[str, str], subdir: str | None) -> tuple[dict[str, str], dict[str, str], list[tuple[str, str]]]:
    """Collect .fsh, .vsh, and .gsh/.csh directly under root (subdir=None) or subdir (e.g. 'world0')."""
    fsh: dict[str, str] = {}
    vsh: dict[str, str] = {}
    other_stages: list[tuple[str, str]] = []

    for rel in sorted(files.keys()):
        parts = rel.split("/")
        if subdir is None:
            if len(parts) != 1:
                continue
        else:
            if len(parts) != 2 or parts[0].lower() != subdir.lower():
                continue

        p = PurePosixPath(rel)
        ext = p.suffix.lower()
        stem = p.stem
        if ext == ".vsh":
            vsh[stem.lower()] = rel
        elif ext == ".fsh":
            fsh[stem.lower()] = rel
        elif ext in (".gsh", ".csh"):
            other_stages.append((f"{stem}{ext}", rel))

    return fsh, vsh, other_stages


def _resolve_program_with_fallback(
    target_name: str,
    merged_fsh: dict[str, tuple[str, str]],
    merged_vsh: dict[str, str],
) -> tuple[str, str, str, str | None] | None:
    """Resolve (source_program, fsh_rel, scope, vsh_rel) using Iris program fallback order."""
    key = target_name.lower()
    chain = (key, *IRIS_PROGRAM_FALLBACKS.get(key, ()))
    for cand in chain:
        if cand in merged_fsh:
            rel_fsh, scope = merged_fsh[cand]
            rel_vsh = merged_vsh.get(cand)
            if rel_vsh is None:
                for vcand in IRIS_PROGRAM_FALLBACKS.get(cand, ()):
                    if vcand in merged_vsh:
                        rel_vsh = merged_vsh[vcand]
                        break
            return cand, rel_fsh, scope, rel_vsh
    return None


def load_pack_contents(input_path: str | Path, *, include_geometry: bool = False) -> PackContents:
    """Inspect a Java shader pack (.zip or folder) and discover Overworld passes."""
    path = Path(input_path)
    files, shaders_prefix, warnings = _load_raw_files(path)

    case_lookup = {k.lower(): k for k in files}
    properties_key = case_lookup.get("shaders.properties")
    properties_text = files.get(properties_key, "") if properties_key else ""

    lang_key = case_lookup.get("lang/en_us.lang")
    en_us_lang_text = files.get(lang_key, "") if lang_key else ""

    # Discover dimension folders (world0, world-1, world1, etc.).
    dim_dirs: set[str] = set()
    has_world0 = False
    world0_dirname = "world0"
    for rel in files:
        parts = rel.split("/")
        if len(parts) > 1 and re.match(r"^world-?\d+$", parts[0].lower()):
            dim_dirs.add(parts[0])
            if parts[0].lower() == "world0":
                has_world0 = True
                world0_dirname = parts[0]

    root_fsh, root_vsh, root_other = _collect_dir_stage_files(files, None)
    w0_fsh, w0_vsh, w0_other = _collect_dir_stage_files(files, world0_dirname) if has_world0 else ({}, {}, [])

    # Merge with world0/<pass> overriding root shaders/<pass>.
    merged_fsh: dict[str, tuple[str, str]] = {k: (v, "root") for k, v in root_fsh.items()}
    for k, v in w0_fsh.items():
        merged_fsh[k] = (v, "world0")

    merged_vsh: dict[str, str] = dict(root_vsh)
    merged_vsh.update(w0_vsh)

    overworld_mode = "world0" if has_world0 else "root"
    supported_passes: list[DiscoveredPass] = []
    deferred_passes: list[DeferredPass] = []
    seen_supported: set[str] = set()

    if include_geometry:
        # Discover Iris geometry + shadow stages in execution order with standard fallback inheritance.
        for gname in UNIVERSAL_GEOMETRY_PASSES:
            gkey = gname.lower()
            is_direct = gkey in merged_fsh
            if not is_direct and gkey not in UNIVERSAL_FALLBACK_TARGETS:
                continue
            resolved = _resolve_program_with_fallback(gkey, merged_fsh, merged_vsh)
            if resolved is None:
                continue
            src_prog, rel_fsh, scope, rel_vsh = resolved
            if rel_vsh is None:
                deferred_passes.append(
                    DeferredPass(
                        name=gname,
                        rel_path=rel_fsh,
                        reason=f"Geometry pass '{gname}' has no paired .vsh (source: {src_prog})",
                    )
                )
                seen_supported.add(gkey)
                continue
            supported_passes.append(
                DiscoveredPass(
                    name=gname,
                    rel_path=rel_fsh,
                    raw_source=files[rel_fsh],
                    source_scope=scope,
                    vsh_rel_path=rel_vsh,
                    vsh_source=files[rel_vsh],
                    source_program=src_prog,
                )
            )
            seen_supported.add(gkey)
            if src_prog == gkey:
                seen_supported.add(src_prog)
            else:
                seen_supported.add(src_prog)

    for pass_name in PASS_EXECUTION_ORDER:
        key = pass_name.lower()
        if key in merged_fsh:
            rel_fsh, scope = merged_fsh[key]
            rel_vsh = merged_vsh.get(key)
            supported_passes.append(
                DiscoveredPass(
                    name=pass_name,
                    rel_path=rel_fsh,
                    raw_source=files[rel_fsh],
                    source_scope=scope,
                    vsh_rel_path=rel_vsh,
                    vsh_source=files[rel_vsh] if rel_vsh else None,
                    source_program=key,
                )
            )
            seen_supported.add(key)

    # Record other stages (.csh/.gsh) in active Overworld scope.
    seen_other: set[str] = set()
    for name, rel in w0_other + root_other:
        if name.lower() in seen_other:
            continue
        seen_other.add(name.lower())
        deferred_passes.append(
            DeferredPass(
                name=name,
                rel_path=rel,
                reason="Deferred to MetalRTX v0.5 (geometry/compute shader stage)",
            )
        )

    # Record deferred world/geometry/shadow fragment passes in Overworld scope.
    for key in sorted(merged_fsh.keys()):
        if key in seen_supported:
            continue
        rel_fsh, _scope = merged_fsh[key]
        stem = PurePosixPath(rel_fsh).stem
        if _is_deferred_pass_name(stem):
            reason = "Deferred to MetalRTX v0.5 (world/geometry/shadow pass)"
        elif _is_supported_post_pass_name(stem):
            reason = "Deferred to MetalRTX v0.5 (post-process pass index > 99)"
        else:
            reason = "Deferred to MetalRTX v0.5 (non-post-process pass stage)"
        deferred_passes.append(DeferredPass(name=stem, rel_path=rel_fsh, reason=reason))

    # Tag non-Overworld dimension folders (world-1 = Nether, world1 = End, etc.) as deferred dimension packs.
    for dim in sorted(dim_dirs):
        if dim.lower() == "world0":
            continue
        dim_label = "Nether" if dim == "world-1" else ("End" if dim == "world1" else dim)
        dim_files = [
            r for r in sorted(files.keys())
            if r.startswith(dim + "/") and r.lower().endswith((".fsh", ".csh", ".gsh"))
        ]
        for rel in dim_files:
            stem = PurePosixPath(rel).stem
            deferred_passes.append(
                DeferredPass(
                    name=f"{dim}/{stem}",
                    rel_path=rel,
                    reason=f"Deferred dimension pack ({dim} / {dim_label}) — Overworld world0 only in Studio v0.6.0",
                )
            )

    if not supported_passes:
        warnings.append(
            "No supported post-process passes (deferred*, composite*, final) found in shaders/world0/ or shaders/."
        )

    return PackContents(
        source_path=str(path),
        pack_title=_infer_pack_title(path, shaders_prefix),
        shaders_root_prefix=shaders_prefix,
        files=files,
        overworld_mode=overworld_mode,
        supported_passes=supported_passes,
        deferred_passes=deferred_passes,
        dimension_overrides=sorted(dim_dirs),
        properties_text=properties_text,
        en_us_lang_text=en_us_lang_text,
        warnings=warnings,
    )


def _resolve_include_path(
    target: str,
    current_rel: str,
    files: dict[str, str],
    case_lookup: dict[str, str],
) -> str | None:
    cleaned = target.replace("\\", "/").strip()
    candidates: list[str] = []
    if cleaned.startswith("/"):
        candidates.append(_normalize_posix(cleaned.lstrip("/")))
    else:
        cur_dir = posixpath.dirname(current_rel)
        if cur_dir:
            candidates.append(_normalize_posix(posixpath.join(cur_dir, cleaned)))
        candidates.append(_normalize_posix(cleaned))

    for cand in candidates:
        if cand in files:
            return cand
        match = case_lookup.get(cand.lower())
        if match is not None:
            return match
    return None


def _sanitize_preprocessor_directives(source: str) -> tuple[str, list[str]]:
    """Repair orphan #endif/#else/#elif lines and auto-close missing #endif at EOF."""
    dir_re = re.compile(r"^[ \t]*#[ \t]*(if|ifdef|ifndef|elif|else|endif)\b")
    out_lines: list[str] = []
    warnings: list[str] = []
    stack: list[tuple[str, int]] = []
    in_block_comment = False

    for line_no, line in enumerate(source.split("\n"), start=1):
        if in_block_comment:
            if "*/" in line:
                in_block_comment = False
            out_lines.append(line)
            continue

        stripped = line.lstrip()
        if not stripped.startswith("//"):
            clean = _COMMENT_STRIP_RE.sub("", line)
            if "/*" in clean and "*/" not in clean:
                in_block_comment = True
                out_lines.append(line)
                continue

        m = dir_re.match(line)
        if not m:
            out_lines.append(line)
            continue

        kw = m.group(1)
        if kw in ("if", "ifdef", "ifndef"):
            stack.append((kw, line_no))
            out_lines.append(line)
        elif kw in ("elif", "else"):
            if not stack:
                msg = f"Sanitized orphan '#{kw}' at expanded line {line_no}."
                warnings.append(msg)
                out_lines.append(f"// [MRTX sanitizer] {msg} Original: {line.strip()}")
            else:
                out_lines.append(line)
        elif kw == "endif":
            if not stack:
                msg = f"Sanitized orphan '#endif' at expanded line {line_no}."
                warnings.append(msg)
                out_lines.append(f"// [MRTX sanitizer] {msg} Original: {line.strip()}")
            else:
                stack.pop()
                out_lines.append(line)

    while stack:
        kw, ln = stack.pop()
        msg = f"Sanitized unclosed '#{kw}' (opened at expanded line {ln}) by appending '#endif' at EOF."
        warnings.append(msg)
        out_lines.append(f"#endif // [MRTX sanitizer] auto-closed '#{kw}' from line {ln}")

    return "\n".join(out_lines), warnings


@dataclass
class PreprocessResult:
    source: str
    included_files: list[str] = field(default_factory=list)
    missing_includes: list[str] = field(default_factory=list)
    cycles: list[str] = field(default_factory=list)
    directives_sanitized: int = 0
    warnings: list[str] = field(default_factory=list)


def extract_asset_bytes(
    input_path: str | Path,
    shaders_root_prefix: str,
    rel_asset_path: str,
) -> tuple[bytes, str] | None:
    """Locate a binary LUT/texture asset inside a shader pack (.zip or folder).

    Searches `shaders/<rel_asset_path>` first, then pack root `<rel_asset_path>`,
    case-insensitively, rejecting any path traversal (`..` / absolute paths).
    """
    cleaned = rel_asset_path.replace("\\", "/").strip().lstrip("/")
    if not cleaned or ":" in cleaned or ".." in PurePosixPath(cleaned).parts:
        return None
    norm_rel = _normalize_posix(cleaned)
    if not norm_rel:
        return None

    prefix_norm = shaders_root_prefix.replace("\\", "/")
    if prefix_norm and not prefix_norm.endswith("/"):
        prefix_norm += "/"
    parent_prefix = ""
    parts = [p for p in prefix_norm.strip("/").split("/") if p]
    if len(parts) >= 2:
        parent_prefix = "/".join(parts[:-1]) + "/"

    candidates = [
        prefix_norm + norm_rel,
        (parent_prefix + norm_rel) if parent_prefix else norm_rel,
        norm_rel,
    ]
    candidates_low = [c.lower() for c in candidates]
    path = Path(input_path)

    if path.is_dir():
        for cand in candidates:
            fp = path / cand
            if fp.is_file():
                return fp.read_bytes(), norm_rel
        # Case-insensitive fallback scan inside shaders/ dir.
        shaders_dir = path / prefix_norm.rstrip("/") if prefix_norm else path
        if shaders_dir.is_dir():
            target_low = norm_rel.lower()
            for fp in shaders_dir.rglob("*"):
                if not fp.is_file():
                    continue
                rel_fp = fp.relative_to(shaders_dir).as_posix()
                if rel_fp.lower() == target_low:
                    return fp.read_bytes(), rel_fp
        return None

    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path, "r") as zf:
            name_map = {
                _normalize_posix(info.filename).lower(): info
                for info in zf.infolist()
                if not info.is_dir() and _is_safe_zip_member(info.filename.replace("\\", "/"))
            }
            for cand_low in candidates_low:
                info = name_map.get(cand_low)
                if info is not None and info.file_size <= 32 * 1024 * 1024:
                    return zf.read(info), norm_rel
    return None


def expand_includes(
    entry_rel_path: str,
    source: str,
    files: dict[str, str],
) -> PreprocessResult:
    """Recursively expand #include directives while preserving #ifdef/#ifndef/#if intact.

    Respects comments, detects include cycles, and honors #pragma once per pass.
    """
    case_lookup = {k.lower(): k for k in files}
    included_files: list[str] = []
    missing_includes: list[str] = []
    cycles: list[str] = []
    warnings: list[str] = []
    pragma_once_seen: set[str] = set()

    def _walk(cur_rel: str, cur_src: str, stack: list[str], is_root: bool) -> str:
        if len(stack) > MAX_INCLUDE_DEPTH:
            msg = f"Max #include depth ({MAX_INCLUDE_DEPTH}) exceeded at '{cur_rel}'."
            warnings.append(msg)
            return f"/* MRTX: {msg} */\n"

        out_lines: list[str] = []
        in_block_comment = False
        lines = cur_src.replace("\r\n", "\n").replace("\r", "\n").split("\n")

        for line in lines:
            if in_block_comment:
                end_idx = line.find("*/")
                if end_idx != -1:
                    in_block_comment = False
                out_lines.append(line)
                continue

            stripped = line.lstrip()
            if not stripped.startswith("//"):
                line_for_comment = _COMMENT_STRIP_RE.sub("", line)
                if "/*" in line_for_comment and "*/" not in line_for_comment:
                    in_block_comment = True
                    out_lines.append(line)
                    continue

            if _PRAGMA_ONCE_RE.match(line):
                pragma_once_seen.add(cur_rel.lower())
                continue

            match = _INCLUDE_RE.match(line)
            if match:
                target = match.group(1) or match.group(2)
                resolved = _resolve_include_path(target, cur_rel, files, case_lookup)
                if resolved is None:
                    missing_includes.append(f"{cur_rel}: {target}")
                    warnings.append(f"Missing #include '{target}' referenced from '{cur_rel}'.")
                    out_lines.append(f'/* MRTX WARNING: missing #include "{target}" */')
                    continue
                if resolved.lower() in pragma_once_seen:
                    continue
                if resolved in stack:
                    cyc = " -> ".join([*stack, resolved])
                    cycles.append(cyc)
                    warnings.append(f"Cyclic #include skipped: {cyc}")
                    out_lines.append(f'/* MRTX WARNING: cyclic #include "{resolved}" skipped */')
                    continue

                included_files.append(resolved)
                out_lines.append(f"// BEGIN_INCLUDE {resolved}")
                expanded = _walk(resolved, files[resolved], [*stack, resolved], is_root=False)
                out_lines.append(expanded.rstrip("\n"))
                out_lines.append(f"// END_INCLUDE {resolved}")
                continue

            # Strip duplicate #version lines inside included files.
            if not is_root and _VERSION_RE.match(line):
                continue

            out_lines.append(line)

        return "\n".join(out_lines) + "\n"

    result_src = _walk(entry_rel_path, source, [entry_rel_path], is_root=True)
    result_src, san_warnings = _sanitize_preprocessor_directives(result_src)
    warnings.extend(san_warnings)
    dedup_includes = list(dict.fromkeys(included_files))
    return PreprocessResult(
        source=result_src,
        included_files=dedup_includes,
        missing_includes=missing_includes,
        cycles=cycles,
        directives_sanitized=len(san_warnings),
        warnings=warnings,
    )
