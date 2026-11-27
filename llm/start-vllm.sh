#!/usr/bin/env bash
# Runs on the dedicated GPU machine: start vLLM's OpenAI-compatible server on port 8000.
# Needs Docker with the NVIDIA runtime. The API servers then use
#   LLM_PROVIDER=vllm  LLM_BASE_URL=http://<this machine's private IP>:8000/v1  LLM_MODEL=$MODEL
set -euo pipefail

MODEL="${MODEL:-Qwen/Qwen2.5-7B-Instruct-AWQ}"   # 4-bit, fits a 16-24 GB GPU
IMAGE="${IMAGE:-vllm/vllm-openai:latest}"        # pin a version once one is tested
API_KEY="${VLLM_API_KEY:?set VLLM_API_KEY (API servers send it as LLM_API_KEY)}"

docker rm -f vllm >/dev/null 2>&1 || true
docker run -d --name vllm --restart unless-stopped --gpus all -p 8000:8000 \
  -v /opt/hf-cache:/root/.cache/huggingface \
  "$IMAGE" \
  --model "$MODEL" \
  --max-model-len 8192 \
  --gpu-memory-utilization 0.90 \
  --api-key "$API_KEY"
# Model download + load takes a few minutes; ready when http://localhost:8000/v1/models answers
