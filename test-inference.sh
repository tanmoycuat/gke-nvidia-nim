#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [[ -f ".env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source ".env"
  set +a
fi

NIM_NAMESPACE="${NIM_NAMESPACE:-nim}"
NIM_RELEASE_NAME="${NIM_RELEASE_NAME:-my-nim}"
NIM_MODEL_NAME="${NIM_MODEL_NAME:-nvidia/nemotron-3-nano-omni-30b-a3b-reasoning}"
LOCAL_PORT="${LOCAL_PORT:-8000}"

SERVICE_NAME="${NIM_RELEASE_NAME}-nim-llm"

echo "==> Checking pods in namespace '${NIM_NAMESPACE}'..."
kubectl get pods -n "$NIM_NAMESPACE"

echo ""
echo "==> Starting port-forward on service/${SERVICE_NAME} -> localhost:${LOCAL_PORT}..."
kubectl port-forward "service/${SERVICE_NAME}" "${LOCAL_PORT}:8000" -n "$NIM_NAMESPACE" >/tmp/nim-port-forward.log 2>&1 &
PF_PID=$!

cleanup() {
  if kill -0 "$PF_PID" >/dev/null 2>&1; then
    kill "$PF_PID" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# Wait briefly for port-forward to bind
sleep 3

echo "==> Checking NIM readiness endpoint..."
if ! curl -sf "http://localhost:${LOCAL_PORT}/v1/health/ready" >/dev/null; then
  echo "WARNING: /v1/health/ready did not return 200 yet. The model may still be downloading or compiling engines."
  echo "         Check pod logs with: kubectl logs -n ${NIM_NAMESPACE} -l app.kubernetes.io/instance=${NIM_RELEASE_NAME} --tail=100"
fi

echo ""
echo "==> Sending chat completion request to model '${NIM_MODEL_NAME}'..."
curl -sS -X POST "http://localhost:${LOCAL_PORT}/v1/chat/completions" \
  -H "accept: application/json" \
  -H "Content-Type: application/json" \
  -d "{
    \"model\": \"${NIM_MODEL_NAME}\",
    \"messages\": [
      {
        \"role\": \"system\",
        \"content\": \"You are a helpful AI assistant running on GKE with NVIDIA NIM.\"
      },
      {
        \"role\": \"user\",
        \"content\": \"What should I do for a 4 day vacation in Spain? Keep it brief.\"
      }
    ],
    \"max_tokens\": 256,
    \"top_p\": 1,
    \"n\": 1,
    \"stream\": false
  }"
echo ""
