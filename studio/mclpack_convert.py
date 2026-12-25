#!/usr/bin/env python3
"""MetalRTX Studio v0.6.0 CLI — Convert Iris/OptiFine Java shader packs to native .mclpack bundles."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

# Ensure repo root is importable when invoked as `python3 studio/mclpack_convert.py`.
_REPO_ROOT = Path(__file__).resolve().parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from studio.converter.pipeline import convert_pack  # noqa: E402
from studio.converter.preprocessor import PreprocessorError  # noqa: E402


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="mclpack_convert",
        description="Losslessly AOT-convert Iris/OptiFine Java shader packs into Apple Silicon Metal .mclpack bundles.",
    )
    parser.add_argument("--input", "-i", required=True, help="Path to Java shader pack .zip or folder")
    parser.add_argument("--output", "-o", required=True, help="Output directory for <PackID>.mclpack")
    parser.add_argument("--pack-id", help="Override output pack ID (default: derived from input name)")
    parser.add_argument("--zip", action="store_true", help="Also emit <PackID>.mclpack.zip ready for LocalSend")
    parser.add_argument(
        "--device-target",
        default="ipad_a16",
        choices=["ipad_a16", "ios_4gb", "apple_m_series"],
        help="Target Apple device tier metadata & buffer scaling (default: ipad_a16)",
    )
    parser.add_argument(
        "--runtime-target",
        default="v0.8",
        choices=["v0.8", "v0.6", "v0.5", "v0.4", "universal"],
        help="Target MetalRTX runtime contract: universal (Plan B hardware depth, format_version=2), v0.8, v0.6, v0.5, or v0.4",
    )
    parser.add_argument("--no-sampler3d-fallback", action="store_true", help="Disable 2D fallback shim for sampler3D LUTs")
    parser.add_argument("--no-auto-repair", action="store_true", help="Disable deterministic GLSL auto-repair loop")
    parser.add_argument("--no-opt", action="store_true", help="Disable lossless spirv-opt -O pass")
    parser.add_argument("--strict", action="store_true", help="Fail if any validation or pass warnings occur")
    parser.add_argument("--json-summary", action="store_true", help="Print JSON conversion report to stdout")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        res = convert_pack(
            args.input,
            args.output,
            pack_id=args.pack_id,
            make_zip=args.zip,
            enable_spirv_opt=not args.no_opt,
            strict=args.strict,
            device_target=args.device_target,
            runtime_target=args.runtime_target,
            fallback_sampler3d=not args.no_sampler3d_fallback,
            enable_auto_repair=not args.no_auto_repair,
        )
    except PreprocessorError as exc:
        if args.json_summary:
            print(json.dumps({"status": "FAILED", "error": str(exc)}, indent=2))
        else:
            print(f"[MetalRTX Studio] ERROR: {exc}", file=sys.stderr)
        return 1

    if args.json_summary:
        print(json.dumps(res.report, indent=2))
    else:
        summ = res.report["summary"]
        tc = res.report["toolchain"]
        stats = res.report["spirv_stats"]
        status = res.report["status"]
        print(f"[MetalRTX Studio v0.6.0] {res.pack_name} ({res.pack_id}) -> {status}")
        print(f"  Output:    {res.output_dir}")
        if res.zip_path:
            print(f"  Archive:   {res.zip_path}")
        print(f"  Runtime:   MetalRTX {res.report.get('runtime_target', 'v0.5')}")
        print(f"  Target:    {res.report['device_target']['label']} ({res.report['device_target']['id']})")
        print(f"  Dialects:  {', '.join(res.report.get('dialects_detected', [])) or 'N/A'}")
        print(f"  Profiles:  {', '.join(res.report['profile_order'])}")
        print(
            f"  Sliders:   {len(res.report['sliders_mapped'])} visible / "
            f"{res.report['options_count']} mapped / "
            f"{res.report.get('total_options_discovered', res.report['options_count'])} discovered"
        )
        skipped = summ.get("skipped_by_profile", 0)
        comp_def = summ.get("deferred_v05_compute", 0)
        repaired = summ.get("auto_repaired", 0)
        mrt_cnt = summ.get("mrt_passes", 0)
        def_v06 = summ.get("deferred_v06", 0)
        print(
            f"  Passes:    {summ['converted']} converted ({repaired} auto-repaired, {mrt_cnt} MRT), "
            f"{skipped} skipped by profile, {comp_def} compute deferred, {def_v06} deferred v0.6, "
            f"{summ['deferred']} deferred to v0.5, {summ['failed']} failed"
        )
        print(
            f"  spirv-opt: {'YES' if tc['spirv_opt_ran'] else 'NO'} "
            f"({stats['raw_bytes']} B -> {stats['opt_bytes']} B, saved {stats['saved_bytes']} B)"
        )
        for p in res.report["passes"]:
            tag = p["status"].upper()
            extra = p["reason"] or p["error"] or f"{p['shader_file']} ({p['pixel_format']})"
            print(f"    [{tag:<9}] {p['name']}: {extra}")
        if res.validation.errors:
            print("  Validation errors:")
            for err in res.validation.errors:
                print(f"    - {err}")

    return 0 if res.success else 1


if __name__ == "__main__":
    raise SystemExit(main())
