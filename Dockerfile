FROM python:3.11-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg curl ca-certificates \
 && rm -rf /var/lib/apt/lists/*
# yt-dlp needs a JavaScript runtime to get past YouTube's download puzzles.
COPY --from=denoland/deno:bin /deno /usr/local/bin/deno

WORKDIR /app
COPY backend/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

RUN useradd --create-home app && mkdir /data && chown app /data
USER app
# Claude Code answers the "Claude: ..." notes. Logs in through CLAUDE_CODE_OAUTH_TOKEN,
# a subscription token, not an API key.
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="/home/app/.local/bin:${PATH}" DISABLE_AUTOUPDATER=1

COPY backend/app ./app
ENV SHERPA_MIX_DATA_DIR=/data PYTHONUNBUFFERED=1

EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
