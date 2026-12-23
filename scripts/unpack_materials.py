#!/usr/bin/env python3
"""Unpack core MCPE 26.70 `.material.bin` files with lazurite and update the map doc.

Selection (by material filename prefix, case-sensitive):
  RenderChunk*, Sky*, Clouds*, Actor*, UI*, Terrain*, Water*

Outputs:
  ~/mc_re/unpacked/<Material>/...   (lazurite unpack layout, default output root)
  docs/renderdragon_metal_map.md    (auto-generated summary between markers)
  ~/mc_re/unpacked/unpack_summary.json (machine-readable copy of the summary)

Error handling: an individual material failure is logged with its exact lazurite
error and shown as `error` in the summary; the script continues and does not crash.
"""

from __future__ import annotations

import argparse
import importlib.metadata
import importlib.util
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable, Sequence

DEFAULT_MATERIALS_DIR = (
    Path.home()
    / "mc_re"
    / "ipa"
    / "Payload"
    / "minecraftpe.app"
    / "data"
    / "renderer"
    / "materials"
)
DEFAULT_OUTPUT_DIR = Path.home() / "mc_re" / "unpacked"
REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MAP_PATH = REPO_ROOT / "docs" / "renderdragon_metal_map.md"

BEGIN_MARKER = "<!-- BEGIN AUTOGEN:UNPACK_SUMMARY -->"
END_MARKER = "<!-- END AUTOGEN:UNPACK_SUMMARY -->"
MATERIAL_SUFFIX = ".material.bin"

# Ordered: first matching prefix wins (RenderChunk before generic patterns, etc.).
SELECTION_GROUPS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("RenderChunk", re.compile(r"^RenderChunk")),
    ("Sky", re.compile(r"^Sky")),
    ("Clouds", re.compile(r"^Clouds")),
    ("Actor", re.compile(r"^Actor")),
    ("UI*", re.compile(r"^UI")),
    ("Terrain*", re.compile(r"^Terrain")),
    ("Water*", re.compile(r"^Water")),
)

MAX_UNIFORM_NAMES = 24
MAX_BUFFER_NAMES = 16
MAX_SEMANTIC_NAMES = 20
MAX_ERROR_CHARS = 240


@dataclass
class PassInfo:
    name: str
    variant_count: int = 0
    supported_variant_count: int = 0
    stages: set[str] = field(default_factory=set)
    flag_values: dict[str, set[str]] = field(default_factory=dict)
    uniform_names: set[str] = field(default_factory=set)
    sampler_names: set[str] = field(default_factory=set)

    def to_json(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "variant_count": self.variant_count,
            "supported_variant_count": self.supported_variant_count,
            "stages": sorted(self.stages),
            "flag_values": {k: sorted(v) for k, v in sorted(self.flag_values.items())},
            "shader_uniforms": sorted(self.uniform_names),
            "shader_samplers": sorted(self.sampler_names),
        }


@dataclass
class MaterialInfo:
    name: str
    path: Path
    group: str
    status: str = "pending"  # ok | cached | error
    error: str = ""
    elapsed_s: float = 0.0
    version: str = ""
    iteration: str = ""
    parent: str = ""
    passes: list[str] = field(default_factory=list)
    pass_infos: list[PassInfo] = field(default_factory=list)
    uniforms: list[str] = field(default_factory=list)
    buffers: list[str] = field(default_factory=list)
    vertex_inputs: dict[str, str] = field(default_factory=dict)  # semantic -> type
    instanced_semantics: set[str] = field(default_factory=set)
    flag_values: dict[str, set[str]] = field(default_factory=dict)

    @property
    def total_variants(self) -> int:
        return sum(p.variant_count for p in self.pass_infos)

    @property
    def supported_variants(self) -> int:
        return sum(p.supported_variant_count for p in self.pass_infos)

    def to_json(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "file": self.path.name,
            "group": self.group,
            "status": self.status,
            "error": self.error,
            "version": self.version,
            "format_version_iteration": self.iteration,
            "parent": self.parent,
            "passes": self.passes,
            "pass_details": [p.to_json() for p in self.pass_infos],
            "total_variants": self.total_variants,
            "supported_variants": self.supported_variants,
            "uniforms": self.uniforms,
            "buffers": self.buffers,
            "vertex_inputs": self.vertex_inputs,
            "instanced_semantics": sorted(self.instanced_semantics),
        }


# --------------------------------------------------------------------------- #
# lazurite resolution / execution
# --------------------------------------------------------------------------- #


def lazurite_version() -> str:
    try:
        return importlib.metadata.version("lazurite")
    except Exception:
        return "unknown"


def resolve_lazurite(override: str | None) -> tuple[list[str], str]:
    """Return (command_prefix, human_description) for invoking lazurite."""
    if override:
        parts = shlex.split(override)
        if not parts:
            raise SystemExit("--lazurite command is empty")
        return parts, override

    which = shutil.which("lazurite")
    if which:
        return [which], which

    local_bin = Path.home() / ".local" / "bin" / "lazurite"
    if local_bin.is_file() and os.access(local_bin, os.X_OK):
        return [str(local_bin)], str(local_bin)

    if importlib.util.find_spec("lazurite") is not None:
        return [sys.executable, "-m", "lazurite"], f"{sys.executable} -m lazurite"

    raise SystemExit(
        "lazurite is not installed or not found.\n"
        "Install it with:\n"
        "  python3 -m pip install --user --break-system-packages lazurite\n"
        "or pass --lazurite /path/to/lazurite"
    )


def clean_error(text: str, limit: int = MAX_ERROR_CHARS) -> str:
    """Collapse whitespace and keep the tail of a traceback, which is most specific."""
    lines = [ln.strip() for ln in (text or "").splitlines() if ln.strip()]
    joined = " | ".join(lines)
    if len(joined) > limit:
        joined = "..." + joined[-limit:]
    return joined or "unknown error"


def unpack_material(
    laz_cmd: Sequence[str],
    src: Path,
    out_dir: Path,
    *,
    skip_shaders: bool,
    force: bool,
    timeout: float,
) -> tuple[str, str, float]:
    """Unpack one material. Returns (status, error, elapsed_seconds)."""
    stem = src.name[: -len(MATERIAL_SUFFIX)]
    target = out_dir / stem
    t0 = time.monotonic()

    if (target / "material.json").is_file() and not force:
        return "cached", "", 0.0

    if target.exists():
        shutil.rmtree(target)

    cmd = [*laz_cmd, "unpack", str(src), "-o", str(out_dir)]
    if skip_shaders:
        cmd.append("--skip-shaders")

    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return "error", f"timeout after {timeout:g}s running: {' '.join(cmd)}", time.monotonic() - t0
    except OSError as exc:
        return "error", f"failed to launch lazurite ({' '.join(laz_cmd)}): {exc}", time.monotonic() - t0

    elapsed = time.monotonic() - t0
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or f"exit code {proc.returncode}"
        return "error", detail, elapsed
    if not (target / "material.json").is_file():
        return (
            "error",
            f"lazurite exited 0 but {target / 'material.json'} was not created",
            elapsed,
        )
    return "ok", "", elapsed


# --------------------------------------------------------------------------- #
# summary extraction
# --------------------------------------------------------------------------- #


def sorted_semantics(semantics: Iterable[str]) -> list[str]:
    """Sort vertex semantics in a stable, human-friendly order."""

    def key(sem: str) -> tuple[int, str]:
        m = re.match(r"^([A-Z_]+?)(\d+)$", sem)
        if m:
            return (0, f"{m.group(1)}_{int(m.group(2)):02d}")
        return (0, sem)

    return sorted(set(semantics), key=key)


def read_material_info(item: MaterialInfo, out_dir: Path) -> None:
    stem = item.path.name[: -len(MATERIAL_SUFFIX)]
    root = out_dir / stem
    try:
        material = json.loads((root / "material.json").read_text(encoding="utf-8"))
    except Exception as exc:  # noqa: BLE001 - report cleanly, don't crash
        item.status = "error"
        item.error = f"cannot read material.json: {exc}"
        return

    item.version = str(material.get("version", ""))
    item.iteration = str(material.get("format_version_iteration", ""))
    item.parent = str(material.get("parent", "") or "")
    item.passes = [str(p) for p in material.get("passes", [])]
    item.uniforms = [str(u) for u in material.get("uniforms", [])]
    item.buffers = [str(b) for b in material.get("buffers", [])]

    for pass_name in item.passes:
        pass_path = root / "passes" / f"{pass_name}.json"
        pinfo = PassInfo(name=pass_name)
        try:
            pdata = json.loads(pass_path.read_text(encoding="utf-8"))
        except Exception as exc:  # noqa: BLE001
            # Keep the pass listed; note partial data on the material.
            if not item.error:
                item.error = f"cannot read pass {pass_name}.json: {exc}"
            item.pass_infos.append(pinfo)
            continue

        variants = pdata.get("variants", []) or []
        pinfo.variant_count = len(variants)
        pinfo.supported_variant_count = sum(1 for v in variants if v.get("is_supported"))

        # Merge flag domain (declared values) and observed variant flags.
        for flag, values in (pdata.get("flag_domain") or {}).items():
            pinfo.flag_values.setdefault(str(flag), set()).update(str(v) for v in values or [])
        for variant in variants:
            for flag, value in (variant.get("flags") or {}).items():
                pinfo.flag_values.setdefault(str(flag), set()).add(str(value))

        for variant in variants:
            for shader in variant.get("shaders", []) or []:
                stage = str(shader.get("stage", ""))
                if stage:
                    pinfo.stages.add(stage)
                if stage == "Vertex":
                    for inp in shader.get("inputs", []) or []:
                        sem = str(inp.get("semantic", "")).strip()
                        typ = str(inp.get("type", "")).strip()
                        if sem:
                            if sem not in item.vertex_inputs or (typ and not item.vertex_inputs[sem]):
                                item.vertex_inputs[sem] = typ
                            if inp.get("per_instance"):
                                item.instanced_semantics.add(sem)
                for u in (shader.get("bgfx_shader") or {}).get("uniforms", []) or []:
                    name = str(u.get("name", ""))
                    if not name:
                        continue
                    if name.startswith("s_"):
                        pinfo.sampler_names.add(name)
                    else:
                        pinfo.uniform_names.add(name)

        for flag, values in pinfo.flag_values.items():
            item.flag_values.setdefault(flag, set()).update(values)
        item.pass_infos.append(pinfo)


# --------------------------------------------------------------------------- #
# markdown generation
# --------------------------------------------------------------------------- #


def md_escape(text: Any) -> str:
    return str(text).replace("|", "\\|").replace("\n", " ").replace("\r", " ").strip()


def compact_list(names: Sequence[str], limit: int, full_location: str) -> str:
    if not names:
        return "—"
    shown = [f"`{md_escape(n)}`" for n in names[:limit]]
    if len(names) > limit:
        return ", ".join(shown) + f" … (+{len(names) - limit} more; see {full_location})"
    return ", ".join(shown)


def format_flags(flag_values: dict[str, set[str]]) -> str:
    if not flag_values:
        return "—"
    parts: list[str] = []
    for flag in sorted(flag_values):
        values = sorted(flag_values[flag])
        if values and set(values) - {"Off", "On"}:
            parts.append(f"`{flag}`[{'/'.join(values)}]")
        else:
            parts.append(f"`{flag}`")
    return ", ".join(parts)


def generate_markdown(
    items: Sequence[MaterialInfo],
    source_dir: Path,
    out_dir: Path,
    *,
    laz_desc: str,
    laz_ver: str,
    skip_shaders: bool,
    now: str,
) -> str:
    total_files = sum(1 for _ in source_dir.glob(f"*{MATERIAL_SUFFIX}"))
    group_counts: dict[str, int] = {}
    for label, _ in SELECTION_GROUPS:
        group_counts[label] = sum(1 for it in items if it.group == label)

    ok = sum(1 for it in items if it.status in ("ok", "cached"))
    cached = sum(1 for it in items if it.status == "cached")
    failed = [it for it in items if it.status == "error"]

    versions = sorted({it.version for it in items if it.version})
    iterations = sorted({it.iteration for it in items if it.iteration})

    lines: list[str] = []
    lines.append(f"_Generated: {now}_")
    lines.append("")
    lines.append(f"- **Source:** `{source_dir}`")
    lines.append(f"- **Output:** `{out_dir}`")
    lines.append(f"- **lazurite:** `{laz_desc}` (version `{laz_ver}`)")
    lines.append(f"- **Selected:** {len(items)} of {total_files} `{MATERIAL_SUFFIX}` files")
    lines.append(
        "- **Selection counts:** "
        + ", ".join(f"`{label}`={count}" for label, count in group_counts.items())
    )
    lines.append(f"- **Result:** {ok} available ({cached} cached from prior run), {len(failed)} failed")
    lines.append(f"- **Observed material format:** version `{', '.join(versions) or '?'}`, iteration `{', '.join(iterations) or '?'}`")
    lines.append(f"- **Shaders unpacked:** {'no (`--skip-shaders`)' if skip_shaders else 'yes (restored .metal MSL source)'}")
    lines.append("")

    if not items:
        lines.append("**No matching materials found.**")
        return "\n".join(lines)

    lines.append("### Material Summary")
    lines.append("")
    lines.append("| Material | Group | Passes | Variants (supported/total) | Shader flags | Status |")
    lines.append("| --- | --- | --- | --- | --- | --- |")
    for it in items:
        passes = ", ".join(f"`{p}`" for p in it.passes) if it.passes else "—"
        variants = f"{it.supported_variants}/{it.total_variants}" if it.pass_infos else "—"
        flags = format_flags(it.flag_values)
        if it.status == "ok":
            status = "ok"
        elif it.status == "cached":
            status = "cached"
        else:
            status = "error: " + md_escape(clean_error(it.error))
        lines.append(
            f"| `{md_escape(it.name)}` | {md_escape(it.group)} | {passes} | {variants} | {flags} | {status} |"
        )

    lines.append("")
    lines.append("### Material Detail (uniforms, buffers, vertex inputs)")
    lines.append("")
    lines.append(
        "| Material | Uniform buffers (`uniforms[]`) | Texture/buffer bindings (`buffers[]`) | Vertex input semantics |"
    )
    lines.append("| --- | --- | --- | --- |")
    for it in items:
        if it.status == "error" and not (it.uniforms or it.buffers or it.vertex_inputs):
            lines.append(f"| `{md_escape(it.name)}` | — | — | — |")
            continue
        marker = f"`{it.name}/material.json`"
        uniforms = compact_list(it.uniforms, MAX_UNIFORM_NAMES, marker)
        buffers = compact_list(it.buffers, MAX_BUFFER_NAMES, marker)
        sem_parts: list[str] = []
        for sem in sorted_semantics(it.vertex_inputs)[:MAX_SEMANTIC_NAMES]:
            typ = it.vertex_inputs.get(sem, "")
            inst = "*" if sem in it.instanced_semantics else ""
            sem_parts.append(f"`{md_escape(sem)}{inst}`" + (f"({md_escape(typ)})" if typ else ""))
        sems = ", ".join(sem_parts) or "—"
        extra = len(it.vertex_inputs) - MAX_SEMANTIC_NAMES
        if extra > 0:
            sems += f" … (+{extra} more)"
        lines.append(f"| `{md_escape(it.name)}` | {uniforms} | {buffers} | {sems} |")

    lines.append("")
    lines.append("`*` = `per_instance: true` in the vertex shader input. Parent materials: "
                 + (", ".join(f"`{it.name}`→`{it.parent}`" for it in items if it.parent) or "none") + ".")
    lines.append("")

    lines.append("### Unpack Errors")
    lines.append("")
    if failed:
        for it in failed:
            lines.append(f"- **`{it.name}`**: {md_escape(it.error)}")
    else:
        lines.append("- None — all selected materials unpacked successfully.")

    lines.append("")
    lines.append("### Notes")
    lines.append("")
    missing_groups = [label for label, count in group_counts.items() if count == 0]
    if missing_groups:
        lines.append(
            "- No materials matched: " + ", ".join(f"`{label}`" for label in missing_groups) + "."
        )
    lines.append(
        "- Full per-pass details (variants, shader bindings, inputs) are in "
        "`~/mc_re/unpacked/<Material>/passes/*.json`."
    )
    lines.append("")
    return "\n".join(lines)


def update_map_document(map_path: Path, generated: str) -> None:
    block = f"{BEGIN_MARKER}\n{generated}\n{END_MARKER}"
    if map_path.is_file():
        text = map_path.read_text(encoding="utf-8")
        if BEGIN_MARKER in text and END_MARKER in text:
            before = text.split(BEGIN_MARKER, 1)[0]
            after = text.split(END_MARKER, 1)[1]
            new_text = f"{before}{block}{after}"
        else:
            new_text = text.rstrip() + "\n\n## Auto-Generated Unpack Summary\n\n" + block + "\n"
    else:
        new_text = "# RenderDragon → Metal Map (MCPE 26.70)\n\n" + block + "\n"
    map_path.parent.mkdir(parents=True, exist_ok=True)
    map_path.write_text(new_text, encoding="utf-8")


# --------------------------------------------------------------------------- #
# main
# --------------------------------------------------------------------------- #


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Unpack core MCPE 26.70 .material.bin files with lazurite and refresh "
            "docs/renderdragon_metal_map.md auto-generated summary."
        )
    )
    parser.add_argument(
        "materials_dir",
        nargs="?",
        default=str(DEFAULT_MATERIALS_DIR),
        help=f"directory containing *.material.bin (default: {DEFAULT_MATERIALS_DIR})",
    )
    parser.add_argument(
        "-o",
        "--output",
        default=str(DEFAULT_OUTPUT_DIR),
        help=f"unpacked output directory (default: {DEFAULT_OUTPUT_DIR})",
    )
    parser.add_argument(
        "--map",
        default=str(DEFAULT_MAP_PATH),
        help=f"mapping markdown file to update (default: {DEFAULT_MAP_PATH})",
    )
    parser.add_argument(
        "--lazurite",
        default=None,
        help="explicit lazurite command/executable (default: auto-resolve)",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="re-unpack even when <output>/<Material>/material.json already exists",
    )
    parser.add_argument(
        "--skip-shaders",
        action="store_true",
        help="pass --skip-shaders to lazurite (metadata only, much smaller output)",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=300.0,
        help="per-material unpack timeout in seconds (default: 300)",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="exit non-zero if any selected material fails to unpack",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="list selected materials and exit without unpacking/updating",
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    source_dir = Path(args.materials_dir).expanduser().resolve()
    out_dir = Path(args.output).expanduser().resolve()
    map_path = Path(args.map).expanduser().resolve()

    if not source_dir.is_dir():
        print(f"error: materials directory not found: {source_dir}", file=sys.stderr)
        return 2

    all_material_files = sorted(
        p for p in source_dir.iterdir() if p.is_file() and p.name.endswith(MATERIAL_SUFFIX)
    )
    selected: list[MaterialInfo] = []
    for path in all_material_files:
        stem = path.name[: -len(MATERIAL_SUFFIX)]
        for label, pattern in SELECTION_GROUPS:
            if pattern.search(stem):
                selected.append(MaterialInfo(name=stem, path=path, group=label))
                break

    group_counts = {
        label: sum(1 for it in selected if it.group == label) for label, _ in SELECTION_GROUPS
    }
    print(
        f"[select] {len(selected)} of {len(all_material_files)} .material.bin matched: "
        + ", ".join(f"{k}={v}" for k, v in group_counts.items())
    )

    if args.dry_run:
        for it in selected:
            print(f"  {it.group:12s} {it.name}")
        return 0

    if not selected:
        print("warning: no materials matched the selection patterns", file=sys.stderr)

    laz_cmd, laz_desc = resolve_lazurite(args.lazurite)
    laz_ver = lazurite_version()
    print(f"[lazurite] {laz_desc} (version {laz_ver})")

    out_dir.mkdir(parents=True, exist_ok=True)

    for idx, it in enumerate(selected, 1):
        prefix = f"[{idx:02d}/{len(selected)}] {it.name}"
        status, err, elapsed = unpack_material(
            laz_cmd,
            it.path,
            out_dir,
            skip_shaders=args.skip_shaders,
            force=args.force,
            timeout=args.timeout,
        )
        it.status = status
        it.error = err
        it.elapsed_s = elapsed
        if status == "ok":
            print(f"{prefix}: ok ({elapsed:.2f}s)")
        elif status == "cached":
            print(f"{prefix}: cached")
        else:
            print(f"{prefix}: ERROR ({elapsed:.2f}s): {err}", file=sys.stderr)

        if status in ("ok", "cached"):
            read_material_info(it, out_dir)
        # Error materials still appear in the summary with their exact error.

    now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    generated = generate_markdown(
        selected,
        source_dir,
        out_dir,
        laz_desc=laz_desc,
        laz_ver=laz_ver,
        skip_shaders=args.skip_shaders,
        now=now,
    )
    update_map_document(map_path, generated)

    summary_json_path = out_dir / "unpack_summary.json"
    summary_payload = {
        "generated": now,
        "source": str(source_dir),
        "output": str(out_dir),
        "lazurite": {"command": laz_desc, "version": laz_ver},
        "selected_count": len(selected),
        "total_material_files": len(all_material_files),
        "group_counts": group_counts,
        "materials": [it.to_json() for it in selected],
    }
    summary_json_path.write_text(json.dumps(summary_payload, indent=2) + "\n", encoding="utf-8")

    ok = sum(1 for it in selected if it.status in ("ok", "cached"))
    cached = sum(1 for it in selected if it.status == "cached")
    failed = [it for it in selected if it.status == "error"]
    print(
        f"[summary] {len(selected)} selected: {ok} available ({cached} cached), "
        f"{len(failed)} failed; map updated: {map_path}"
    )
    if failed:
        print("[errors]", file=sys.stderr)
        for it in failed:
            print(f"  - {it.name}: {it.error}", file=sys.stderr)
        if args.strict:
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
