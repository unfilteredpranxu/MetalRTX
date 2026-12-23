"""End-to-end AOT conversion pipeline orchestrator (MetalRTX Studio v0.3.1)."""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import shutil
from typing import Any
import zipfile

from .contract import DEFAULT_DEVICE_TARGET, DEVICE_TARGETS, FORMAT_VERSION
from .glsl_patcher import patch_fragment_pass
from .msl_compiler import CompileError, compile_pass_to_msl, detect_toolchain
from .preprocessor import PreprocessorError, expand_includes, load_pack_contents
from .properties_parser import build_pack_config
from .validator import ValidationResult, validate_mclpack


@dataclass
class PassReport:
    name: str
    status: str  # "converted" | "skipped_by_profile" | "deferred" | "deferred_v05_compute" | "failed"
    source_file: str
    shader_file: str | None = None
    fragment_function: str | None = None
    source_glsl_version: str | None = None
    includes: list[str] = field(default_factory=list)
    drawbuffers: list[int] = field(default_factory=list)
    inputs: list[str] = field(default_factory=list)
    output: str | None = None
    pixel_format: str | None = None
    scale: float = 1.0
    is_final: bool = False
    spv_raw_bytes: int = 0
    spv_opt_bytes: int = 0
    spirv_opt_used: bool = False
    fallback_uniforms: list[str] = field(default_factory=list)
    unsupported_extensions: list[str] = field(default_factory=list)
    compatibility_tags: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    error: str | None = None
    reason: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "status": self.status,
            "source_file": self.source_file,
            "shader_file": self.shader_file,
            "fragment_function": self.fragment_function,
            "source_glsl_version": self.source_glsl_version,
            "includes": self.includes,
            "drawbuffers": self.drawbuffers,
            "inputs": self.inputs,
            "output": self.output,
            "pixel_format": self.pixel_format,
            "scale": self.scale,
            "is_final": self.is_final,
            "spv_raw_bytes": self.spv_raw_bytes,
            "spv_opt_bytes": self.spv_opt_bytes,
            "spirv_opt_used": self.spirv_opt_used,
            "fallback_uniforms": self.fallback_uniforms,
            "unsupported_extensions": self.unsupported_extensions,
            "compatibility_tags": self.compatibility_tags,
            "warnings": self.warnings,
            "error": self.error,
            "reason": self.reason,
        }


@dataclass
class ConversionResult:
    success: bool
    pack_id: str
    pack_name: str
    output_dir: str
    zip_path: str | None
    manifest: dict[str, Any]
    report: dict[str, Any]
    validation: ValidationResult


def sanitize_pack_id(raw_name: str) -> str:
    cleaned = re.sub(r"\.zip$", "", raw_name, flags=re.IGNORECASE)
    cleaned = re.sub(r"_Java$", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"[^A-Za-z0-9_\-]+", "_", cleaned).strip("_-")
    return cleaned or "ConvertedPack"


def _write_mclpack_zip(pack_dir: Path, zip_path: Path) -> None:
    if zip_path.exists():
        zip_path.unlink()
    root_folder = pack_dir.name
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for fp in sorted(pack_dir.rglob("*")):
            if fp.is_file():
                arcname = f"{root_folder}/{fp.relative_to(pack_dir).as_posix()}"
                zf.write(fp, arcname=arcname)


def _detect_dialects(pass_reports: list[PassReport], contents_mode: str) -> list[str]:
    dialects: set[str] = set()
    for pr in pass_reports:
        ver = (pr.source_glsl_version or "").strip()
        if ver.startswith("120") or ver.startswith("130") or ver.startswith("140") or ver.startswith("150"):
            dialects.add(f"GLSL {ver.split()[0]}")
        elif ver.startswith("3") or ver.startswith("4"):
            dialects.add(f"GLSL {ver.split()[0]}")
    if contents_mode == "world0":
        dialects.add("Iris world0/")
    elif dialects:
        dialects.add("OptiFine")
    return sorted(dialects)


def convert_pack(
    input_path: str | Path,
    output_root: str | Path,
    *,
    pack_id: str | None = None,
    make_zip: bool = False,
    enable_spirv_opt: bool = True,
    strict: bool = False,
    device_target: str = DEFAULT_DEVICE_TARGET,
    fallback_sampler3d: bool = True,
) -> ConversionResult:
    """Convert an Iris/OptiFine Java shader pack (.zip or dir) to a native .mclpack bundle."""
    in_path = Path(input_path)
    out_root = Path(output_root)
    out_root.mkdir(parents=True, exist_ok=True)

    if device_target not in DEVICE_TARGETS:
        device_target = DEFAULT_DEVICE_TARGET
    target_cfg = dict(DEVICE_TARGETS[device_target])
    target_buf_scale = float(target_cfg["buffer_scale"])

    toolchain = detect_toolchain()
    contents = load_pack_contents(in_path)

    resolved_pack_id = sanitize_pack_id(pack_id or in_path.stem)
    pack_dir = out_root / f"{resolved_pack_id}.mclpack"
    if pack_dir.exists():
        shutil.rmtree(pack_dir)
    (pack_dir / "shaders").mkdir(parents=True, exist_ok=True)

    # Step 1: Expand #includes and sanitize directives across all supported post-process passes.
    expanded_by_pass: dict[str, Any] = {}
    expanded_sources: list[str] = []
    global_warnings: list[str] = list(contents.warnings)

    for dp in contents.supported_passes:
        exp = expand_includes(dp.rel_path, dp.raw_source, contents.files)
        expanded_by_pass[dp.name] = exp
        expanded_sources.append(exp.source)
        global_warnings.extend(exp.warnings)

    # Step 2: Parse shaders.properties, en_US.lang, and GLSL #define / const options.
    config = build_pack_config(
        pack_title=contents.pack_title,
        properties_text=contents.properties_text,
        lang_text=contents.en_us_lang_text,
        expanded_sources=expanded_sources,
        all_files=contents.files,
    )
    global_warnings.extend(config.warnings)

    # Step 3: Patch, optimize with SPIRV-Tools, and cross-compile each pass to iOS MSL 2.4.
    pass_reports: list[PassReport] = []
    manifest_passes: list[dict[str, Any]] = []
    prior_buffer_outputs: dict[str, str] = {}
    any_failed = False

    supported_total = len(contents.supported_passes)
    for idx, dp in enumerate(contents.supported_passes):
        exp = expanded_by_pass[dp.name]
        patch = patch_fragment_pass(
            pass_name=dp.name,
            expanded_source=exp.source,
            option_by_glsl=config.option_by_glsl,
            prior_buffer_outputs=prior_buffer_outputs,
            fallback_sampler3d=fallback_sampler3d,
        )
        pass_tags = list(patch.compatibility_tags)
        if getattr(exp, "directives_sanitized", 0) > 0:
            pass_tags.append("directive_sanitized")
        pass_warnings = list(exp.warnings) + list(patch.warnings)

        if dp.vsh_rel_path:
            pass_warnings.append(
                f"Custom vertex shader '{dp.vsh_rel_path}' ignored; fullscreen pass uses mrtx_fullscreen_vs."
            )

        is_final = (dp.name.lower() == "final") or (
            idx == supported_total - 1
            and not any(p.name.lower() == "final" for p in contents.supported_passes)
        )
        pass_scale = 1.0 if is_final else target_buf_scale
        primary_logical = patch.output_targets[0] if patch.output_targets else "colortex0"
        if is_final:
            out_name = "final"
            pixel_format = "bgra8"
        else:
            out_name = f"{primary_logical}_{dp.name}"
            pixel_format = config.colortex_formats.get(primary_logical, "rgba16f")

        if patch.errors:
            err_text = "; ".join(patch.errors)
            is_compute_defer = patch.is_compute_deferred or ("requires MetalRTX v0.5" in err_text)
            if not is_compute_defer:
                any_failed = True
            pass_reports.append(
                PassReport(
                    name=dp.name,
                    status="deferred_v05_compute" if is_compute_defer else "failed",
                    source_file=dp.rel_path,
                    source_glsl_version=patch.source_version,
                    includes=exp.included_files,
                    drawbuffers=patch.drawbuffers,
                    inputs=patch.input_manifest_names,
                    output=out_name,
                    pixel_format=pixel_format,
                    scale=pass_scale,
                    is_final=is_final,
                    fallback_uniforms=patch.used_fallback_uniforms,
                    unsupported_extensions=patch.unsupported_extensions,
                    compatibility_tags=list(dict.fromkeys(pass_tags)),
                    warnings=pass_warnings,
                    error=None if is_compute_defer else err_text,
                    reason=err_text if is_compute_defer else None,
                )
            )
            continue

        try:
            compiled = compile_pass_to_msl(
                patch=patch,
                toolchain=toolchain,
                enable_spirv_opt=enable_spirv_opt,
            )
        except CompileError as exc:
            err_text = str(exc)
            is_disabled_error = bool(re.search(r"['\"]#error['\"]\s*:|\B#error\b", err_text))
            if not is_disabled_error:
                any_failed = True
            pass_reports.append(
                PassReport(
                    name=dp.name,
                    status="skipped_by_profile" if is_disabled_error else "failed",
                    source_file=dp.rel_path,
                    source_glsl_version=patch.source_version,
                    includes=exp.included_files,
                    drawbuffers=patch.drawbuffers,
                    inputs=patch.input_manifest_names,
                    output=out_name,
                    pixel_format=pixel_format,
                    scale=pass_scale,
                    is_final=is_final,
                    fallback_uniforms=patch.used_fallback_uniforms,
                    unsupported_extensions=patch.unsupported_extensions,
                    compatibility_tags=list(dict.fromkeys(pass_tags)),
                    warnings=pass_warnings,
                    error=None if is_disabled_error else err_text,
                    reason=(
                        f"Skipped by profile (#error): {err_text.splitlines()[-1]}"
                        if is_disabled_error
                        else None
                    ),
                )
            )
            continue

        msl_path = pack_dir / compiled.shader_rel_path
        msl_path.write_text(compiled.msl_source, encoding="utf-8")

        manifest_passes.append(
            {
                "name": dp.name,
                "shader_file": compiled.shader_rel_path,
                "fragment_function": compiled.fragment_function,
                "scale": pass_scale,
                "inputs": patch.input_manifest_names,
                "output": out_name,
                "pixel_format": pixel_format,
                "is_final": is_final,
            }
        )

        if not is_final:
            prior_buffer_outputs[primary_logical] = out_name

        merged_warnings = list(dict.fromkeys(pass_warnings + compiled.warnings))
        pass_reports.append(
            PassReport(
                name=dp.name,
                status="converted",
                source_file=dp.rel_path,
                shader_file=compiled.shader_rel_path,
                fragment_function=compiled.fragment_function,
                source_glsl_version=patch.source_version,
                includes=exp.included_files,
                drawbuffers=patch.drawbuffers,
                inputs=patch.input_manifest_names,
                output=out_name,
                pixel_format=pixel_format,
                scale=pass_scale,
                is_final=is_final,
                spv_raw_bytes=compiled.spv_raw_bytes,
                spv_opt_bytes=compiled.spv_opt_bytes,
                spirv_opt_used=compiled.spirv_opt_used,
                fallback_uniforms=patch.used_fallback_uniforms,
                unsupported_extensions=patch.unsupported_extensions,
                compatibility_tags=list(dict.fromkeys(pass_tags)),
                warnings=merged_warnings,
            )
        )

    # Record deferred world/geometry/shadow/compute passes explicitly.
    for dfp in contents.deferred_passes:
        is_csh = dfp.rel_path.lower().endswith(".csh")
        pass_reports.append(
            PassReport(
                name=dfp.name,
                status="deferred_v05_compute" if is_csh else "deferred",
                source_file=dfp.rel_path,
                compatibility_tags=["deferred_v05_compute"] if is_csh else [],
                reason=dfp.reason,
            )
        )

    # Ensure there is always an `is_final: true` pass when at least 1 pass converted.
    if manifest_passes and not any(p["is_final"] for p in manifest_passes):
        manifest_passes[-1]["is_final"] = True
        manifest_passes[-1]["scale"] = 1.0
        manifest_passes[-1]["pixel_format"] = "bgra8"

    # Emit manifest.json matching MRTXPackManager verbatim (+ device_target metadata).
    manifest: dict[str, Any] = {
        "id": resolved_pack_id,
        "name": config.pack_name,
        "author": config.author,
        "version": config.version,
        "format_version": FORMAT_VERSION,
        "type": "java_converted",
        "device_target": target_cfg,
        "profiles": config.profiles,
        "options": [opt.to_manifest_dict() for opt in config.options],
        "passes": manifest_passes,
    }
    (pack_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    # Step 4: Validate generated .mclpack statically.
    validation = validate_mclpack(pack_dir)

    converted_count = sum(1 for pr in pass_reports if pr.status == "converted")
    skipped_profile_count = sum(1 for pr in pass_reports if pr.status == "skipped_by_profile")
    compute_deferred_count = sum(1 for pr in pass_reports if pr.status == "deferred_v05_compute")
    deferred_count = sum(1 for pr in pass_reports if pr.status == "deferred")
    failed_count = sum(1 for pr in pass_reports if pr.status == "failed")
    spirv_opt_any = any(pr.spirv_opt_used for pr in pass_reports)
    raw_total = sum(pr.spv_raw_bytes for pr in pass_reports)
    opt_total = sum(pr.spv_opt_bytes for pr in pass_reports)
    fallback_active = any(
        "sampler3d_2d_fallback" in pr.compatibility_tags
        or "directive_sanitized" in pr.compatibility_tags
        or pr.status == "deferred_v05_compute"
        for pr in pass_reports
    )

    success = (not any_failed) and (converted_count > 0) and validation.passed
    if strict and (validation.warnings or any(pr.warnings for pr in pass_reports)):
        success = False

    dialects = _detect_dialects(pass_reports, contents.overworld_mode)

    report: dict[str, Any] = {
        "studio_version": "0.3.1",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "source_path": str(in_path),
        "shaders_root_prefix": contents.shaders_root_prefix,
        "overworld_mode": contents.overworld_mode,
        "dialects_detected": dialects,
        "device_target": target_cfg,
        "fallback_active": fallback_active,
        "pack_id": resolved_pack_id,
        "pack_name": config.pack_name,
        "author": config.author,
        "version": config.version,
        "profile_order": config.profile_order,
        "profiles_detected": list(config.profiles.keys()),
        "sliders_mapped": [o.option_id for o in config.options if not o.hidden],
        "options_count": len(config.options),
        "total_options_discovered": config.total_options_discovered,
        "custom_textures_declared": list(config.custom_textures.keys()),
        "colortex_formats": config.colortex_formats,
        "toolchain": {
            "glslang": toolchain.glslang_path,
            "spirv_opt": toolchain.spirv_opt_path,
            "spirv_cross": toolchain.spirv_cross_path,
            "spirv_opt_enabled": bool(enable_spirv_opt),
            "spirv_opt_ran": spirv_opt_any,
        },
        "spirv_stats": {
            "raw_bytes": raw_total,
            "opt_bytes": opt_total,
            "saved_bytes": max(0, raw_total - opt_total),
        },
        "summary": {
            "converted": converted_count,
            "skipped_by_profile": skipped_profile_count,
            "deferred_v05_compute": compute_deferred_count,
            "deferred": deferred_count,
            "failed": failed_count,
        },
        "passes": [pr.to_dict() for pr in pass_reports],
        "dimension_overrides": contents.dimension_overrides,
        "warnings": list(dict.fromkeys(global_warnings)),
        "validation": validation.to_dict(),
        "status": "PASSED" if success else "FAILED",
        "notes": [
            "World geometry (gbuffers_*), shadow passes, and compute/imageStore passes are deferred to MetalRTX v0.5.",
            "Texture coordinate origin follows Metal top-left convention (mrtx_fullscreen_vs).",
        ],
    }
    (pack_dir / "conversion_report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    zip_path_str: str | None = None
    if make_zip:
        zp = out_root / f"{resolved_pack_id}.mclpack.zip"
        _write_mclpack_zip(pack_dir, zp)
        zip_path_str = str(zp)

    return ConversionResult(
        success=success,
        pack_id=resolved_pack_id,
        pack_name=config.pack_name,
        output_dir=str(pack_dir),
        zip_path=zip_path_str,
        manifest=manifest,
        report=report,
        validation=validation,
    )
