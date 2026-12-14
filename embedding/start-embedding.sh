#!/usr/bin/env bash
# Runs on the embedding machine (a small always-on CPU box; locally: your PC).
# Serves BAAI/bge-m3 through Hugging Face TEI with an OpenAI-compatible /v1/embeddings API.
# Both the API server and the ingestion job call it, so query and document vectors always match:
#   EMBEDDING_BASE_URL=http://<this machine>:$PORT/v1
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash on Windows: don't rewrite /paths in the docker arguments

PORT="${PORT:-8002}"
MODEL="BAAI/bge-m3"   # fixed: changing it means re-embedding every document (1024-dim vectors)
REVISION="5617a9f61b028005a4858fdac845db406aefb181"  # pinned model version, same as app/config.py
IMAGE="${IMAGE:-ghcr.io/huggingface/text-embeddings-inference:cpu-1.10}"  # GPU box: drop the cpu- prefix

docker rm -f embedding >/dev/null 2>&1 || true
docker run -d --name embedding --restart unless-stopped -p "$PORT:80" \
  -v tei-cache:/data \
  "$IMAGE" \
  --model-id "$MODEL" --revision "$REVISION" \
  ${EMBEDDING_API_KEY:+--api-key "$EMBEDDING_API_KEY"}
# First start downloads the model (~2 GB); ready when http://localhost:$PORT/health answers
