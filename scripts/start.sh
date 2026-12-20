#!/usr/bin/env bash
# CodeDeploy ApplicationStart: pull the new image from ECR and run it.
set -euo pipefail

source "$(dirname "$0")/../image.env"  # IMAGE and REGION, written by CodeBuild
REGISTRY="${IMAGE%%/*}"                 # part before the first "/"

# Log in to ECR with the instance role, then pull the image
# (Docker only accepts user/password: the user is always "AWS", the password a 12-hour token)
aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$REGISTRY"
docker pull "$IMAGE"

# App settings live in SSM Parameter Store, one parameter per variable:
# /ai-assistant/DATABASE_URL -> DATABASE_URL=... (secrets are decrypted with the instance role)
ENV_FILE=/etc/ai-assistant.env
aws ssm get-parameters-by-path --region "$REGION" --path /ai-assistant/ --with-decryption \
  --query 'Parameters[].[Name,Value]' --output text \
  | sed 's|^/ai-assistant/||; s|\t|=|' > "$ENV_FILE"
chmod 600 "$ENV_FILE"  # only root can read it
echo "Settings from SSM: $(cut -d= -f1 "$ENV_FILE" | tr '\n' ' ')"  # names only, never values

# Start the new container (host port 80 -> app port 8000).
# hf-cache keeps the downloaded embedding model across deploys, so it isn't fetched every time.
docker rm -f ai-assistant >/dev/null 2>&1 || true
docker run -d --name ai-assistant --restart unless-stopped -p 80:8000 \
  --env-file "$ENV_FILE" \
  -v hf-cache:/root/.cache/huggingface \
  "$IMAGE"
