#!/usr/bin/env python3
"""MetalRTX Studio v0.2 — Lightweight stdlib HTTP server for the drag-and-drop web UI."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from email import policy
from email.parser import BytesParser
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import urlparse

_REPO_ROOT = Path(__file__).resolve().parent.parent
if str(_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_REPO_ROOT))

from studio import __version__  # noqa: E402
from studio.converter.msl_compiler import detect_toolchain  # noqa: E402
from studio.converter.pipeline import convert_pack, sanitize_pack_id  # noqa: E402
from studio.converter.preprocessor import PreprocessorError  # noqa: E402

WEB_DIR = Path(__file__).resolve().parent / "web"
MAX_UPLOAD_BYTES = 64 * 1024 * 1024  # 64 MiB
SESSION_TTL_SECONDS = 3600  # 1 hour


@dataclass
class DownloadArtifact:
    token: str
    filename: str
    zip_path: Path
    session_dir: Path
    created_at: float


class ArtifactStore:
    def __init__(self, ttl_seconds: int = SESSION_TTL_SECONDS) -> None:
        self._ttl = ttl_seconds
        self._lock = threading.Lock()
        self._items: dict[str, DownloadArtifact] = {}

    def put(self, filename: str, zip_path: Path, session_dir: Path) -> DownloadArtifact:
        self.cleanup()
        token = secrets.token_urlsafe(18)
        art = DownloadArtifact(
            token=token,
            filename=filename,
            zip_path=zip_path,
            session_dir=session_dir,
            created_at=time.time(),
        )
        with self._lock:
            self._items[token] = art
        return art

    def get(self, token: str) -> DownloadArtifact | None:
        self.cleanup()
        with self._lock:
            return self._items.get(token)

    def cleanup(self) -> None:
        now = time.time()
        expired: list[DownloadArtifact] = []
        with self._lock:
            for tok, art in list(self._items.items()):
                if now - art.created_at > self._ttl:
                    expired.append(self._items.pop(tok))
        for art in expired:
            shutil.rmtree(art.session_dir, ignore_errors=True)

    def clear(self) -> None:
        with self._lock:
            all_items = list(self._items.values())
            self._items.clear()
        for art in all_items:
            shutil.rmtree(art.session_dir, ignore_errors=True)


_ARTIFACTS = ArtifactStore()


def _parse_multipart(content_type: str, body: bytes) -> tuple[str | None, bytes | None, dict[str, str]]:
    """Parse multipart/form-data cleanly using stdlib email.parser (Python 3.14-safe)."""
    raw_msg = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode("utf-8") + body
    msg = BytesParser(policy=policy.default).parsebytes(raw_msg)
    if not msg.is_multipart():
        return None, None, {}

    file_name: str | None = None
    file_bytes: bytes | None = None
    fields: dict[str, str] = {}

    for part in msg.iter_parts():
        cd = part.get("Content-Disposition", "")
        if "form-data" not in cd:
            continue
        name = part.get_param("name", header="Content-Disposition")
        fname = part.get_filename()
        payload = part.get_payload(decode=True)
        if payload is None:
            continue
        if fname is not None:
            file_name = os.path.basename(fname) or "shader_pack.zip"
            file_bytes = payload
        elif name:
            fields[name] = payload.decode("utf-8", errors="replace").strip()

    return file_name, file_bytes, fields


def _safe_filename(name: str) -> str:
    base = os.path.basename(name or "shader_pack.zip")
    cleaned = re.sub(r"[^A-Za-z0-9._\-]+", "_", base).strip("._")
    if not cleaned:
        cleaned = "shader_pack.zip"
    if not cleaned.lower().endswith(".zip"):
        cleaned += ".zip"
    return cleaned


class StudioRequestHandler(BaseHTTPRequestHandler):
    server_version = f"MetalRTXStudio/{__version__}"

    def log_message(self, format: str, *args: Any) -> None:
        if os.environ.get("MRTX_STUDIO_QUIET") == "1":
            return
        super().log_message(format, *args)

    def _send_json(self, status_code: int, payload: dict[str, Any]) -> None:
        data = json.dumps(payload, indent=2).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        route = parsed.path

        if route in ("/", "/index.html"):
            index_path = WEB_DIR / "index.html"
            if not index_path.is_file():
                self._send_json(404, {"error": "UI file studio/web/index.html not found."})
                return
            html = index_path.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(html)
            return

        if route == "/api/health":
            tc = detect_toolchain()
            self._send_json(
                200,
                {
                    "ok": True,
                    "studio_version": __version__,
                    "toolchain": {
                        "glslang": tc.glslang_path,
                        "spirv_opt": tc.spirv_opt_path,
                        "spirv_cross": tc.spirv_cross_path,
                        "ready": tc.can_compile,
                    },
                },
            )
            return

        if route.startswith("/api/download/"):
            token = route[len("/api/download/") :].strip("/")
            art = _ARTIFACTS.get(token)
            if not art or not art.zip_path.is_file():
                self._send_json(404, {"error": "Download expired or not found."})
                return
            data = art.zip_path.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Disposition", f'attachment; filename="{art.filename}"')
            self.send_header("Content-Length", str(len(data)))
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(data)
            return

        self._send_json(404, {"error": f"Not found: {route}"})

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path != "/api/convert":
            self._send_json(404, {"error": f"Not found: {parsed.path}"})
            return

        try:
            content_len = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(400, {"error": "Invalid Content-Length header."})
            return

        if content_len <= 0:
            self._send_json(400, {"error": "Empty request body."})
            return
        if content_len > MAX_UPLOAD_BYTES:
            self._send_json(413, {"error": f"Upload exceeds {MAX_UPLOAD_BYTES // (1024 * 1024)} MiB limit."})
            return

        body = self.rfile.read(content_len)
        ctype = self.headers.get("Content-Type", "")
        fields: dict[str, str] = {}

        if ctype.lower().startswith("multipart/form-data"):
            fname, file_bytes, fields = _parse_multipart(ctype, body)
            if not file_bytes:
                self._send_json(400, {"error": "No shader pack file found in multipart upload (expected field 'file')."})
                return
            upload_name = _safe_filename(fname or "shader_pack.zip")
        else:
            file_bytes = body
            upload_name = _safe_filename(self.headers.get("X-Filename", "shader_pack.zip"))

        enable_opt = fields.get("no_opt", "0").lower() not in ("1", "true", "yes")
        strict = fields.get("strict", "0").lower() in ("1", "true", "yes")
        pack_id_override = fields.get("pack_id") or None
        if pack_id_override:
            pack_id_override = sanitize_pack_id(pack_id_override)

        session_dir = Path(tempfile.mkdtemp(prefix="mrtx_studio_web_"))
        try:
            in_zip = session_dir / upload_name
            out_dir = session_dir / "out"
            in_zip.write_bytes(file_bytes)

            res = convert_pack(
                in_zip,
                out_dir,
                pack_id=pack_id_override,
                make_zip=True,
                enable_spirv_opt=enable_opt,
                strict=strict,
            )

            download_url: str | None = None
            zip_filename: str | None = None
            zip_size = 0
            keep_session = False
            if res.zip_path and Path(res.zip_path).is_file():
                zp = Path(res.zip_path)
                zip_filename = zp.name
                zip_size = zp.stat().st_size
                art = _ARTIFACTS.put(zip_filename, zp, session_dir)
                download_url = f"/api/download/{art.token}"
                keep_session = True

            self._send_json(
                200 if res.success else 422,
                {
                    "status": res.report["status"],
                    "success": res.success,
                    "pack_id": res.pack_id,
                    "pack_name": res.pack_name,
                    "manifest": res.manifest,
                    "report": res.report,
                    "validation": res.validation.to_dict(),
                    "download_url": download_url,
                    "zip_filename": zip_filename,
                    "zip_size_bytes": zip_size,
                },
            )
            if not keep_session:
                shutil.rmtree(session_dir, ignore_errors=True)
        except PreprocessorError as exc:
            shutil.rmtree(session_dir, ignore_errors=True)
            self._send_json(400, {"status": "FAILED", "success": False, "error": str(exc)})
        except Exception as exc:  # pragma: no cover - safety net
            shutil.rmtree(session_dir, ignore_errors=True)
            self._send_json(500, {"status": "FAILED", "success": False, "error": f"Internal error: {exc}"})


def create_server(host: str = "127.0.0.1", port: int = 8787) -> ThreadingHTTPServer:
    return ThreadingHTTPServer((host, port), StudioRequestHandler)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="metalrtx-studio-server",
        description="Serve the MetalRTX Studio v0.2 drag-and-drop shader converter web UI.",
    )
    parser.add_argument("--host", default="127.0.0.1", help="Bind address (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8787, help="Listen port (default: 8787)")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    server = create_server(args.host, args.port)
    print(f"MetalRTX Studio v{__version__} listening at http://{args.host}:{args.port}/")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down MetalRTX Studio server.")
    finally:
        server.server_close()
        _ARTIFACTS.clear()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
