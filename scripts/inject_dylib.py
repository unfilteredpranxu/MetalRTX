#!/usr/bin/env python3
"""Inject MetalRTX.dylib (or MetalRTXLogger.dylib) into an MCPE .ipa locally.

Universal sideloader & LiveContainer compatibility (v0.4.2):
- Places the dylib at Payload/<App>.app/Frameworks/<dylib_name> (0o755).
- Ensures LC_ID_DYLIB == @executable_path/Frameworks/<dylib_name>.
- Injects exactly one LC_LOAD_DYLIB == @executable_path/Frameworks/<dylib_name>
  (removes any stale legacy @executable_path/<dylib_name> entry/file on upgrade).
- Strips stale LC_CODE_SIGNATURE on modified Mach-Os without corrupting __LINKEDIT
  or existing third-party tweaks so LiveContainer, AltStore, SideStore, Sideloadly /
  SideInstaller, iLoader, and ESign re-sign cleanly.
- Sets UIFileSharingEnabled=True and LSSupportsOpeningDocumentsInPlace=True in Info.plist.
- Runs a full post-injection self-check against the written .ipa and fails loudly on errors.
- Never auto-installs onto iPad/iPhone via USB (no xtool dev / usbmuxd).
"""

from __future__ import annotations

import argparse
import os
import plistlib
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
            "Use the project venv (~/mc_re/venv/bin/python) or install with:\n"
            "  python3 -m venv /tmp/pip-bootstrap-venv && \\\n"
            "  /tmp/pip-bootstrap-venv/bin/pip --python /usr/bin/python3 install --user --break-system-packages lief",
            file=sys.stderr,
        )
        sys.exit(2)
    return lief


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Inject a Mach-O .dylib into Frameworks/ inside an iOS .ipa for LiveContainer & sideloaders."
    )
    parser.add_argument("--ipa", required=True, help="Path to input MCPE .ipa")
    parser.add_argument("--dylib", required=True, help="Path to MetalRTX.dylib or MetalRTXLogger.dylib (arm64)")
    out_group = parser.add_mutually_exclusive_group(required=True)
    out_group.add_argument(
        "--version",
        help="Version tag (e.g. v0.4.2); writes build/<dylib-stem>-<version>.ipa",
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


def id_dylib_type(lief):
    return lief.MachO.LoadCommand.TYPE.ID_DYLIB


def code_sig_type(lief):
    return lief.MachO.LoadCommand.TYPE.CODE_SIGNATURE


def extract_macho_slice(lief, binary_path: Path):
    parsed = lief.MachO.parse(str(binary_path))
    if parsed is None or len(parsed) == 0:
        raise RuntimeError(f"Failed to parse Mach-O binary: {binary_path}")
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


def get_id_dylib_name(lief, binary) -> str | None:
    id_type = id_dylib_type(lief)
    for cmd in binary.commands:
        if cmd.command == id_type:
            name = getattr(cmd, "name", None)
            if name:
                return str(name)
    return None


def strip_code_signature(lief, binary, label: str) -> bool:
    if not getattr(binary, "has_code_signature", False):
        cs_type = code_sig_type(lief)
        has_cs = any(c.command == cs_type for c in binary.commands)
        if not has_cs:
            return False
    if hasattr(binary, "remove_signature"):
        binary.remove_signature()
        print(f"Stripped stale LC_CODE_SIGNATURE from {label}.")
        return True
    cs_type = code_sig_type(lief)
    for cmd in list(binary.commands):
        if cmd.command == cs_type:
            binary.remove(cmd)
            print(f"Removed LC_CODE_SIGNATURE command from {label}.")
            return True
    return False


def remove_dylib_load_command(binary, target_name: str) -> bool:
    if hasattr(binary, "remove_library"):
        for lib in list(binary.libraries):
            if str(getattr(lib, "name", "")) == target_name:
                binary.remove_library(target_name)
                return True
    for cmd in list(binary.commands):
        if str(getattr(cmd, "name", "")) == target_name:
            binary.remove(cmd)
            return True
    return False


def write_macho(fat_or_thin, binary, out_path: Path) -> None:
    if len(fat_or_thin) > 1:
        fat_or_thin.write(str(out_path))
    else:
        binary.write(str(out_path))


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
                "            Leaving it unmodified; prefer a clean decrypted IPA if testing isolation."
            )


def patch_info_plist(raw_data: bytes) -> bytes:
    is_binary = raw_data.startswith(b"bplist")
    fmt = plistlib.FMT_BINARY if is_binary else plistlib.FMT_XML
    plist = plistlib.loads(raw_data)
    if not isinstance(plist, dict):
        raise RuntimeError("Info.plist root element is not a dictionary.")
    plist["UIFileSharingEnabled"] = True
    plist["LSSupportsOpeningDocumentsInPlace"] = True
    return plistlib.dumps(plist, fmt=fmt, sort_keys=False)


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


def make_file_zipinfo(arcname: str, mode: int, date_time=None) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(filename=arcname, date_time=date_time or (2026, 1, 1, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 3  # Unix
    info.external_attr = (stat.S_IFREG | mode) << 16
    return info


def self_check_output_ipa(
    lief,
    out_ipa: Path,
    exec_arcname: str,
    dylib_arcname: str,
    plist_arcname: str,
    dylib_name: str,
    install_name: str,
    tmp_dir: Path,
) -> None:
    print("\nRunning post-injection self-check...")
    with zipfile.ZipFile(out_ipa, "r") as zf:
        infos = {info.filename: info for info in zf.infolist()}

        # (a) Frameworks/<dylib> exists with 0o755 permissions.
        if dylib_arcname not in infos:
            raise RuntimeError(f"Self-check FAILED: missing '{dylib_arcname}' in output IPA.")
        mode = (infos[dylib_arcname].external_attr >> 16) & 0o777
        if mode != 0o755:
            raise RuntimeError(f"Self-check FAILED: '{dylib_arcname}' mode is {oct(mode)}, expected 0o755.")
        print(f"  [OK] {dylib_arcname} present with mode 0o755")

        # (b) Main Mach-O parses cleanly with exactly one load command for <dylib_name>.
        chk_exec = tmp_dir / "verify_exec"
        chk_exec.write_bytes(zf.read(exec_arcname))
        _, exec_bin = extract_macho_slice(lief, chk_exec)
        exec_libs = collect_load_dylibs(exec_bin)
        matches = [lib for lib in exec_libs if Path(lib).name == dylib_name]
        if matches != [install_name]:
            raise RuntimeError(
                f"Self-check FAILED: expected exactly ['{install_name}'] in {exec_arcname}, found {matches}."
            )
        if getattr(exec_bin, "has_code_signature", False):
            raise RuntimeError(f"Self-check FAILED: stale LC_CODE_SIGNATURE still present on {exec_arcname}.")
        print(f"  [OK] {exec_arcname} has exactly one LC_LOAD_DYLIB -> {install_name} (no stale signature)")

        # Embedded dylib LC_ID_DYLIB verification.
        chk_dylib = tmp_dir / "verify_dylib"
        chk_dylib.write_bytes(zf.read(dylib_arcname))
        _, dylib_bin = extract_macho_slice(lief, chk_dylib)
        actual_id = get_id_dylib_name(lief, dylib_bin)
        if actual_id != install_name:
            raise RuntimeError(
                f"Self-check FAILED: {dylib_arcname} LC_ID_DYLIB is '{actual_id}', expected '{install_name}'."
            )
        if getattr(dylib_bin, "has_code_signature", False):
            raise RuntimeError(f"Self-check FAILED: stale LC_CODE_SIGNATURE still present on {dylib_arcname}.")
        print(f"  [OK] {dylib_arcname} LC_ID_DYLIB == {install_name} (no stale signature)")

        # (c) Info.plist parses cleanly and enables Files app sharing.
        if plist_arcname not in infos:
            raise RuntimeError(f"Self-check FAILED: missing '{plist_arcname}' in output IPA.")
        plist = plistlib.loads(zf.read(plist_arcname))
        if not isinstance(plist, dict):
            raise RuntimeError("Self-check FAILED: Info.plist root is not a dictionary.")
        if plist.get("UIFileSharingEnabled") is not True:
            raise RuntimeError("Self-check FAILED: UIFileSharingEnabled != True.")
        if plist.get("LSSupportsOpeningDocumentsInPlace") is not True:
            raise RuntimeError("Self-check FAILED: LSSupportsOpeningDocumentsInPlace != True.")
        print("  [OK] Info.plist valid (UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True)")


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
    plist_arcname = f"{app_dir}/Info.plist"
    dylib_name = dylib_path.name
    legacy_dylib_arcname = f"{app_dir}/{dylib_name}"
    dylib_arcname = f"{app_dir}/Frameworks/{dylib_name}"
    install_name = f"@executable_path/Frameworks/{dylib_name}"

    out_path.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="metalrtx_inject_") as tmp:
        tmp_dir = Path(tmp)
        orig_bin = tmp_dir / f"{app_exec_name}.orig"
        patched_bin = tmp_dir / f"{app_exec_name}.patched"
        orig_dylib = tmp_dir / f"{dylib_name}.orig"
        patched_dylib = tmp_dir / f"{dylib_name}.patched"

        with zipfile.ZipFile(ipa_path, "r") as zf:
            names = set(zf.namelist())
            if exec_arcname not in names:
                print(
                    f"ERROR: Executable '{exec_arcname}' not found inside {ipa_path}.",
                    file=sys.stderr,
                )
                return 1
            if plist_arcname not in names:
                print(
                    f"ERROR: Info.plist '{plist_arcname}' not found inside {ipa_path}.",
                    file=sys.stderr,
                )
                return 1
            orig_bin.write_bytes(zf.read(exec_arcname))
            raw_plist = zf.read(plist_arcname)

        # Validate & patch dylib LC_ID_DYLIB + strip stale signature.
        orig_dylib.write_bytes(dylib_path.read_bytes())
        dylib_fat, dylib_macho = extract_macho_slice(lief, orig_dylib)
        if dylib_macho.header.cpu_type != arm64_cpu_type(lief):
            print(
                f"ERROR: {dylib_path} is not ARM64 (detected CPU: {dylib_macho.header.cpu_type}).",
                file=sys.stderr,
            )
            return 1

        id_type = id_dylib_type(lief)
        cur_id = get_id_dylib_name(lief, dylib_macho)
        if cur_id != install_name:
            print(f"Patching LC_ID_DYLIB on {dylib_name}: '{cur_id}' -> '{install_name}'")
            for cmd in dylib_macho.commands:
                if cmd.command == id_type:
                    cmd.name = install_name
                    break
        else:
            print(f"LC_ID_DYLIB already set: {install_name}")
        strip_code_signature(lief, dylib_macho, dylib_name)
        write_macho(dylib_fat, dylib_macho, patched_dylib)

        # Patch main executable: deduplicate any prior load command for dylib_name,
        # inject @executable_path/Frameworks/<dylib_name>, and strip stale signature.
        fat_or_thin, binary = extract_macho_slice(lief, orig_bin)
        existing_libs = collect_load_dylibs(binary)
        report_existing_dylibs(existing_libs)

        matching_libs = [lib for lib in existing_libs if Path(lib).name == dylib_name]
        for old_lib in matching_libs:
            if old_lib != install_name:
                print(f"Removing legacy LC_LOAD_DYLIB: {old_lib}")
                remove_dylib_load_command(binary, old_lib)

        # Ensure exactly one entry matching install_name.
        refreshed_libs = collect_load_dylibs(binary)
        count_exact = sum(1 for lib in refreshed_libs if lib == install_name)
        if count_exact == 0:
            print(f"Injecting LC_LOAD_DYLIB: {install_name}")
            binary.add_library(install_name)
        elif count_exact > 1:
            print(f"Deduplicating {count_exact} entries for {install_name}")
            for _ in range(count_exact - 1):
                remove_dylib_load_command(binary, install_name)
        else:
            print(f"LC_LOAD_DYLIB already present: {install_name}")

        strip_code_signature(lief, binary, exec_arcname)
        write_macho(fat_or_thin, binary, patched_bin)

        # Patch Info.plist for Files app access (standalone sideloaders + LiveContainer).
        patched_plist = patch_info_plist(raw_plist)
        print("Patched Info.plist: UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True")

        patched_bytes = patched_bin.read_bytes()
        dylib_bytes = patched_dylib.read_bytes()

        tmp_ipa = out_path.with_suffix(".ipa.tmp")
        with zipfile.ZipFile(ipa_path, "r") as src_zf, zipfile.ZipFile(
            tmp_ipa, "w", allowZip64=True
        ) as dst_zf:
            replaced_exec = False
            replaced_dylib = False
            replaced_plist = False
            for info in src_zf.infolist():
                if info.filename == exec_arcname:
                    dst_zf.writestr(make_file_zipinfo(exec_arcname, 0o755, info.date_time), patched_bytes)
                    replaced_exec = True
                elif info.filename == dylib_arcname:
                    dst_zf.writestr(make_file_zipinfo(dylib_arcname, 0o755), dylib_bytes)
                    replaced_dylib = True
                elif info.filename == legacy_dylib_arcname:
                    print(f"Removing legacy root dylib entry: {legacy_dylib_arcname}")
                    continue
                elif info.filename == plist_arcname:
                    orig_mode = (info.external_attr >> 16) & 0o777
                    dst_zf.writestr(make_file_zipinfo(plist_arcname, orig_mode or 0o644, info.date_time), patched_plist)
                    replaced_plist = True
                else:
                    copy_zip_entry(src_zf, dst_zf, info)

            if not replaced_exec:
                raise RuntimeError(f"Internal error: did not write {exec_arcname}")
            if not replaced_plist:
                raise RuntimeError(f"Internal error: did not write {plist_arcname}")
            if not replaced_dylib:
                dst_zf.writestr(make_file_zipinfo(dylib_arcname, 0o755), dylib_bytes)

        os.replace(tmp_ipa, out_path)

        # Full post-injection self-check against the written IPA.
        self_check_output_ipa(
            lief,
            out_path,
            exec_arcname,
            dylib_arcname,
            plist_arcname,
            dylib_name,
            install_name,
            tmp_dir,
        )

    size_mb = out_path.stat().st_size / (1024 * 1024)
    print(f"\nSUCCESS: Wrote {out_path} ({size_mb:.1f} MiB)")
    print("Delivery: Transfer via LocalSend -> LiveContainer, AltStore, SideStore, Sideloadly, iLoader, or ESign.")
    print("Note: No USB install performed; sideloader re-signs the app & Frameworks/MetalRTX.dylib cleanly.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
