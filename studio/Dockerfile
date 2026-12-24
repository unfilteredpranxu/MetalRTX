# MetalRTX Studio v0.5.2 — Lightweight Web Converter Container
# Deploy directly to Hugging Face Spaces (Docker) or Render with zero setup.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HOST=0.0.0.0 \
    PORT=7860 \
    MRTX_MAX_UPLOAD_MB=64 \
    MRTX_SESSION_TTL_SEC=1800 \
    MRTX_STUDIO_QUIET=0

RUN apt-get update && apt-get install -y --no-install-recommends \
      glslang-tools \
      spirv-tools \
      spirv-cross \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -u 1000 studio

WORKDIR /app
COPY --chown=studio:studio studio/ /app/studio/

USER studio
EXPOSE 7860

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD python3 -c "import os, urllib.request; urllib.request.urlopen(f'http://127.0.0.1:{os.environ.get(\"PORT\", \"7860\")}/api/health')" || exit 1

CMD ["sh", "-c", "python3 -m studio.server --host ${HOST:-0.0.0.0} --port ${PORT:-7860}"]
