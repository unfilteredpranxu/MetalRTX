#!/usr/bin/env python3
"""Inject MetalRTX.dylib (or MetalRTXLogger.dylib) into an MCPE .ipa locally for LocalSend -> LiveContainer.

Hard rules:
- Never auto-installs onto iPad/iPhone via USB (no xtool dev / usbmuxd).
- Warns loudly about third-party injected dylibs (Hynis, CydiaSubstrate) without modifying them.
- Outputs versioned .ipa files under build/ by default (e.g. build/MetalRTX-v0.3.ipa).
"""

from __future__ import annotations

import argparse
import os
import shutil
import stat
import sys
import tempfile
import zipfile
from pathlib import Path

WARN_KEYWORDS = ("libhynisloader", "hyniswizzlef", "hynis", "cydiasubstrate", "substrate")
SYSTEM_PREFIXES = ("/System/", "/usr/lib/", "/Library/Apple/")
DEFAULT_APP_DIR = "Payload/minecraftpe.app"


def require_lief():
    try:
        import lief  # type: ignore
    except ImportError:
        print(
            "ERROR: Python package 'lief' is not installed.\n"
            "On Pond OS (PEP 668 / Python 3.14 without system pip), install it with:\n"
            "  python3 -m venv /tmp/pip-bootstrap-venv && \\\n"
            "  /tmp/pip-bootstrap-venv/bin/pip --python /usr/bin/python3 install --user --break-system-packages lief",
            file=sys.stderr,
        )
        sys.exit(2)
    return lief


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Inject a Mach-O .dylib into an iOS .ipa locally for LocalSend -> LiveContainer."
    )
    parser.add_argument("--ipa", required=True, help="Path to input MCPE .ipa")
    parser.add_argument("--dylib", required=True, help="Path to MetalRTX.dylib or MetalRTXLogger.dylib (arm64)")
    out_group = parser.add_mutually_exclusive_group(required=True)
    out_group.add_argument(
        "--version",
        help="Version tag (e.g. v0.3); writes build/<dylib-stem>-<version>.ipa",
    )
    out_group.add_argument("--output", help="Custom output .ipa path")
    parser.add_argument(
        "--app-dir",
        default=DEFAULT_APP_DIR,
        help=f"App bundle directory inside the IPA (default: {DEFAULT_APP_DIR})",
    )
    return parser.parse_args()


def resolve_output_path(args: argparse.Namespace) -> Path:
    if args.output:
        return Path(args.output).expanduser().resolve()
    version = args.version.strip()
    if not version:
        raise SystemExit("ERROR: --version must be non-empty.")
    safe_ver = "".join(ch for ch in version if ch.isalnum() or ch in "._-+")
    if not safe_ver:
        raise SystemExit("ERROR: --version contains no valid filename characters.")
    repo_root = Path(__file__).resolve().parent.parent
    prefix = Path(args.dylib).stem or "MetalRTX"
    return repo_root / "build" / f"{prefix}-{safe_ver}.ipa"


def arm64_cpu_type(lief):
    header_cls = getattr(lief.MachO, "Header", None)
    if header_cls is not None and hasattr(header_cls, "CPU_TYPE"):
        return header_cls.CPU_TYPE.ARM64
    return lief.MachO.CPU_TYPES.ARM64


def extract_macho_slice(lief, binary_path: Path):
    parsed = lief.MachO.parse(str(binary_path))
    if parsed is None or len(parsed) == 0:
        raise RuntimeError(f"Failed to parse Mach-O binary: {binary_path}")
    # Prefer ARM64 slice if fat binary.
    arm64 = arm64_cpu_type(lief)
    for b in parsed:
        if b.header.cpu_type == arm64:
            return parsed, b
    return parsed, parsed.at(0)


def collect_load_dylibs(binary) -> list[str]:
    libs: list[str] = []
    for lib in binary.libraries:
        name = getattr(lib, "name", None)
        if name:
            libs.append(str(name))
    return libs


def report_existing_dylibs(libs: list[str]) -> None:
    third_party = [name for name in libs if not name.startswith(SYSTEM_PREFIXES)]
    print(f"Existing non-system LC_LOAD_DYLIB entries ({len(third_party)}):")
    if not third_party:
        print("  (none)")
        return
    for name in third_party:
        print(f"  - {name}")
        low = name.lower()
        if any(k in low for k in WARN_KEYWORDS):
            print(
                f"  [WARNING] Detected third-party injected library: {name}\n"
                "            MetalRTX does NOT inspect, copy, link, or rely on it.\n"
                "            Leaving it unmodified as requested; prefer a clean decrypted IPA if testing isolation."
            )


def copy_zip_entry(src_zf: zipfile.ZipFile, dst_zf: zipfile.ZipFile, info: zipfile.ZipInfo) -> None:
    new_info = zipfile.ZipInfo(filename=info.filename, date_time=info.date_time)
    new_info.compress_type = info.compress_type
    new_info.comment = info.comment
    new_info.extra = info.extra
    new_info.internal_attr = info.internal_attr
    new_info.external_attr = info.external_attr
    new_info.create_system = info.create_system
    new_info.flag_bits = info.flag_bits & ~0x8  # Clear data descriptor bit when rewriting
    data = src_zf.read(info.filename)
    dst_zf.writestr(new_info, data)


def make_exec_zipinfo(arcname: str, mode: int = 0o755) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(filename=arcname)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 3  # Unix
    info.external_attr = (stat.S_IFREG | mode) << 16
    return info


def main() -> int:
    args = parse_args()
    lief = require_lief()

    ipa_path = Path(args.ipa).expanduser().resolve()
    dylib_path = Path(args.dylib).expanduser().resolve()
    out_path = resolve_output_path(args)

    if not ipa_path.is_file():
        print(f"ERROR: Input IPA not found: {ipa_path}", file=sys.stderr)
        return 1
    if not dylib_path.is_file():
        print(f"ERROR: Input dylib not found: {dylib_path}", file=sys.stderr)
        return 1

    app_dir = args.app_dir.strip("/")
    app_exec_name = Path(app_dir).stem
    exec_arcname = f"{app_dir}/{app_exec_name}"
    dylib_name = dylib_path.name
    dylib_arcname = f"{app_dir}/{dylib_name}"
    install_name = f"@executable_path/{dylib_name}"

    out_path.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="metalrtx_inject_") as tmp:
        tmp_dir = Path(tmp)
        orig_bin = tmp_dir / f"{app_exec_name}.orig"
        patched_bin = tmp_dir / f"{app_exec_name}.patched"

        with zipfile.ZipFile(ipa_path, "r") as zf:
            names = set(zf.namelist())
            if exec_arcname not in names:
                # Try locating the main executable by looking for Payload/*.app/<stem>
                print(
                    f"ERROR: Executable '{exec_arcname}' not found inside {ipa_path}.",
                    file=sys.stderr,
                )
                return 1
            orig_bin.write_bytes(zf.read(exec_arcname))

        # Validate the dylib itself parses as a Mach-O ARM64 binary.
        _, dylib_macho = extract_macho_slice(lief, dylib_path)
        if dylib_macho.header.cpu_type != arm64_cpu_type(lief):
            print(
                f"ERROR: {dylib_path} is not ARM64 (detected CPU: {dylib_macho.header.cpu_type}).",
                file=sys.stderr,
            )
            return 1

        # Patch main executable.
        fat_or_thin, binary = extract_macho_slice(lief, orig_bin)
        existing_libs = collect_load_dylibs(binary)
        report_existing_dylibs(existing_libs)

        if install_name in existing_libs:
            print(f"Notice: '{install_name}' is already present in LC_LOAD_DYLIB; refreshing embedded dylib only.")
            shutil.copy2(orig_bin, patched_bin)
        else:
            print(f"Injecting LC_LOAD_DYLIB: {install_name}")
            binary.add_library(install_name)
            if len(fat_or_thin) > 1:
                fat_or_thin.write(str(patched_bin))
            else:
                binary.write(str(patched_bin))

        # Re-parse patched binary to verify injection succeeded.
        _, verify_bin = extract_macho_slice(lief, patched_bin)
        verify_libs = collect_load_dylibs(verify_bin)
        if install_name not in verify_libs:
            raise RuntimeError(f"Verification failed: '{install_name}' missing after patching.")
        print(f"Verified '{install_name}' in patched {exec_arcname}.")

        patched_bytes = patched_bin.read_bytes()
        dylib_bytes = dylib_path.read_bytes()

        tmp_ipa = out_path.with_suffix(".ipa.tmp")
        with zipfile.ZipFile(ipa_path, "r") as src_zf, zipfile.ZipFile(
            tmp_ipa, "w", allowZip64=True
        ) as dst_zf:
            replaced_exec = False
            replaced_dylib = False
            for info in src_zf.infolist():
                if info.filename == exec_arcname:
                    new_info = zipfile.ZipInfo(filename=info.filename, date_time=info.date_time)
                    new_info.compress_type = zipfile.ZIP_DEFLATED
                    new_info.create_system = 3
                    new_info.external_attr = (stat.S_IFREG | 0o755) << 16
                    dst_zf.writestr(new_info, patched_bytes)
                    replaced_exec = True
                elif info.filename == dylib_arcname:
                    dst_zf.writestr(make_exec_zipinfo(dylib_arcname, 0o755), dylib_bytes)
                    replaced_dylib = True
                else:
                    copy_zip_entry(src_zf, dst_zf, info)

            if not replaced_exec:
                raise RuntimeError(f"Internal error: did not write {exec_arcname}")
            if not replaced_dylib:
                dst_zf.writestr(make_exec_zipinfo(dylib_arcname, 0o755), dylib_bytes)

        os.replace(tmp_ipa, out_path)

    size_mb = out_path.stat().st_size / (1024 * 1024)
    print(f"\nSUCCESS: Wrote {out_path} ({size_mb:.1f} MiB)")
    print("Delivery: Transfer via LocalSend -> import into LiveContainer (no USB install performed).")
    print("Note: LiveContainer signs the injected binary on-device when launching.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
