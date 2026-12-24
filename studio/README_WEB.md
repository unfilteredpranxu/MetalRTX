# MetalRTX Studio v0.5.3 — Web Hosting & Local Run Guide

## 1. Local Launch (Pond OS / Linux / macOS)

Requires `glslangValidator`, `spirv-opt`, and `spirv-cross` on `PATH` (Python stdlib only — zero `pip` packages needed).

```bash
python3 -m studio.server --host 127.0.0.1 --port 8787
```

Open `http://127.0.0.1:8787/` on desktop (or pass `--host 0.0.0.0` to open from iPad Safari on the same LAN).

## 2. One-Click Docker Build

```bash
docker build -f studio/Dockerfile -t metalrtx-studio:v0.5.3 .
docker run --rm -p 7860:7860 metalrtx-studio:v0.5.3
```

## 3. Free Hosting Deployment

- **Hugging Face Spaces (Docker):** Create a new **Docker** Space, push the repository (with `Dockerfile` copied or referenced at `studio/Dockerfile`), and keep default port `7860`. Non-root UID `1000` is preconfigured.
- **Render:** Create a **Web Service** pointing to Docker path `studio/Dockerfile`. Render injects `$PORT` automatically, which `studio/Dockerfile` and `studio/server.py` respect natively.

## API Endpoints

- `GET /api/health` — Returns `studio_version`, `device_targets`, `runtime_targets`, upload/TTL limits, and installed tool versions.
- `POST /api/convert` — Multipart form upload (`file`, optional `runtime_target=v0.5|v0.4`, `device_target=ipad_a16|ios_4gb|apple_m_series`, `no_opt`, `strict`). Returns JSON report + `job_id` + `download_url`.
- `GET /api/download/<job_id>` — Downloads the converted `<PackID>.mclpack.zip`.
- `POST /api/download-batch` — JSON body `{"job_ids": [...]}` returns `MetalRTX_Converted_Packs.zip` containing all requested converted packs.
