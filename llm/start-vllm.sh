#!/usr/bin/env bash
# Runs on the dedicated GPU machine (locally: your PC with an NVIDIA GPU).
# Starts vLLM's OpenAI-compatible server. Needs Docker with the NVIDIA runtime.
# The API server then uses
#   LLM_PROVIDER=vllm  LLM_BASE_URL=http://<this machine>:$PORT/v1  LLM_MODEL=$MODEL
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash on Windows: don't rewrite /paths in the docker arguments

PORT="${PORT:-8001}"                               # 8000 is the API server
MODEL="${MODEL:-Qwen/Qwen2.5-7B-Instruct-AWQ}"     # 4-bit, fits a 16-24 GB GPU
IMAGE="${IMAGE:-vllm/vllm-openai:v0.34.0}"
API_KEY="${VLLM_API_KEY:?set VLLM_API_KEY (the API server sends it as LLM_API_KEY)}"

docker rm -f vllm >/dev/null 2>&1 || true
docker run -d --name vllm --restart unless-stopped --gpus all -p "$PORT:8000" \
  -v vllm-cache:/root/.cache/huggingface \
  "$IMAGE" \
  --model "$MODEL" \
  --max-model-len 8192 \
  --gpu-memory-utilization 0.90 \
  --api-key "$API_KEY"
# Model download + load takes a few minutes; ready when http://localhost:$PORT/v1/models answers
