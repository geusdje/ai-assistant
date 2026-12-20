#!/usr/bin/env bash
# CodeDeploy ValidateService: fail the deployment if the app isn't healthy.
set -euo pipefail

# Health check: the server answers only after loading the embedding model, and a new instance
# first downloads it (~2-4 GB), so try up to 120 times, 5 seconds apart (~10 minutes total)
for _ in $(seq 1 120); do
  # App answered: remove images no container uses and report success
  if curl -fs http://localhost/health >/dev/null; then  # -s: no error line on every try
    docker image prune -af >/dev/null
    echo "Healthy"
    exit 0
  fi
  sleep 5  # not up yet, wait and try again
done

# App never came up: print its logs and fail (CodeDeploy rolls back)
echo "Health check failed" >&2
docker logs ai-assistant >&2 || true
exit 1
