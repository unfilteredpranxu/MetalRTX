"""Release discovery and Windows executable handoff for Studio."""

import base64
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.request import Request, urlopen

REPO = "unfilteredpranxu/MetalRTX"
RELEASE_API = f"https://api.github.com/repos/{REPO}/releases/tags/studio-latest"
ASSET_ROOT = f"https://github.com/{REPO}/releases/download/studio-latest/"
EXE_NAME = "MetalRTX-Studio.exe"


@dataclass(frozen=True)
class Update:
    sha: str
    size: int
    sha256: str


def _request(url):
    return Request(url, headers={"User-Agent": "MetalRTX-Studio"})


def _read_json(url, opener):
    with opener(_request(url), timeout=5) as response:
        return json.loads(response.read(1_048_576))


def check_for_update(build_sha, opener=urlopen):
    """Return a newer publication candidate, or None when the check is unavailable."""
    try:
        release = _read_json(RELEASE_API, opener)
        assets = {asset["name"]: asset for asset in release["assets"]}
        if any(assets[name]["browser_download_url"] != ASSET_ROOT + name
               for name in ("version.json", EXE_NAME)):
            return None
        version = _read_json(ASSET_ROOT + "version.json", opener)
        sha = version["sha"].lower()
        if not re.fullmatch(r"[0-9a-f]{7,40}", sha) or sha == build_sha.lower():
            return None
        asset = assets[EXE_NAME]
        digest = version["sha256"].lower()
        if not re.fullmatch(r"[0-9a-f]{64}", digest) or asset["size"] <= 0:
            return None
        if asset.get("digest") and asset["digest"] != f"sha256:{digest}":
            return None
        return Update(sha, asset["size"], digest)
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return None


# Leave paths in environment variables so cmd never parses executable filenames.
# Stage on the destination volume and replace atomically once the old EXE unlocks.
_REPLACE_SCRIPT = r"""
$ErrorActionPreference = 'Stop'
$target = $env:MRTX_UPDATE_TARGET
$stage = $target + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
try {
    $running = Get-Process -Id ([int]$env:MRTX_UPDATE_PID) -ErrorAction SilentlyContinue
    if ($running -and -not $running.WaitForExit(30000)) { throw 'Studio is still running.' }
    [IO.File]::Copy($env:MRTX_UPDATE_SOURCE, $stage)
    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        try {
            [IO.File]::Replace($stage, $target, [NullString]::Value)
            break
        } catch [IO.IOException] {
            if ($attempt -eq 39) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
} catch {
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Studio update failed')
} finally {
    Remove-Item -LiteralPath $stage, $env:MRTX_UPDATE_SOURCE -Force -ErrorAction SilentlyContinue
}
$env:PYINSTALLER_RESET_ENVIRONMENT = '1'
Start-Process -FilePath $target -WorkingDirectory (Split-Path -LiteralPath $target)
"""


def download_and_restart(update):
    directory = Path(tempfile.mkdtemp(prefix="MetalRTX-Studio-"))
    download = directory / EXE_NAME
    helper = directory / "restart.bat"
    try:
        digest = hashlib.sha256()
        size = 0
        with urlopen(_request(ASSET_ROOT + EXE_NAME), timeout=30) as response, download.open("wb") as output:
            while chunk := response.read(128 * 1024):
                size += len(chunk)
                if size > update.size:
                    raise ValueError("The update download exceeded the expected size.")
                digest.update(chunk)
                output.write(chunk)
        if size != update.size or digest.hexdigest() != update.sha256:
            raise ValueError("The release changed or the update download was incomplete. Restart Studio to check again.")

        script = base64.b64encode(_REPLACE_SCRIPT.encode("utf-16-le")).decode("ascii")
        helper.write_text(
            '@echo off\n'
            f'"%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe" '
            f'-NoProfile -NonInteractive -EncodedCommand {script}\n'
            'del "%~f0" & cd /d "%TEMP%" & rd "%~dp0"\n',
            encoding="ascii",
        )
        env = os.environ | {
            "MRTX_UPDATE_TARGET": sys.executable,
            "MRTX_UPDATE_SOURCE": str(download),
            "MRTX_UPDATE_PID": str(os.getpid()),
        }
        subprocess.Popen(
            [str(Path(os.environ["SystemRoot"]) / "System32" / "cmd.exe"), "/d", "/c", helper.name],
            cwd=directory, env=env, creationflags=subprocess.CREATE_NO_WINDOW, close_fds=True,
        )
    except Exception:
        shutil.rmtree(directory, ignore_errors=True)
        raise
