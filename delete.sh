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

PROJECT_ID="${PROJECT_ID:-}"
ZONE="${ZONE:-us-central1-a}"
CLUSTER_NAME="${CLUSTER_NAME:-nim-demo}"
NIM_NAMESPACE="${NIM_NAMESPACE:-nim}"
NIM_RELEASE_NAME="${NIM_RELEASE_NAME:-my-nim}"

if [[ -z "$PROJECT_ID" || "$PROJECT_ID" == "your-gcp-project-id" ]]; then
  echo "ERROR: Set PROJECT_ID in .env or environment before running." >&2
  exit 1
fi

echo "==> This will permanently remove:"
echo "    - Helm release: ${NIM_RELEASE_NAME} (namespace: ${NIM_NAMESPACE})"
echo "    - Kubernetes namespace & PVCs: ${NIM_NAMESPACE}"
echo "    - GKE cluster (and GPU node pool): ${CLUSTER_NAME} in ${ZONE} (project: ${PROJECT_ID})"
echo ""

if [[ "${1:-}" != "--yes" && "${1:-}" != "-y" ]]; then
  read -r -p "Continue? [y/N] " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

echo ""
echo "==> 1/4 Uninstalling Helm release '${NIM_RELEASE_NAME}' (if present)..."
if command -v helm >/dev/null 2>&1; then
  helm uninstall "$NIM_RELEASE_NAME" -n "$NIM_NAMESPACE" >/dev/null 2>&1 || true
fi

echo ""
echo "==> 2/4 Deleting Kubernetes namespace '${NIM_NAMESPACE}' to release PVCs/disks..."
if command -v kubectl >/dev/null 2>&1; then
  kubectl delete namespace "$NIM_NAMESPACE" --ignore-not-found=true --wait=true --timeout=180s || true
fi

echo ""
echo "==> 3/4 Deleting GKE cluster '${CLUSTER_NAME}' in zone '${ZONE}'..."
gcloud container clusters delete "$CLUSTER_NAME" \
  --project="$PROJECT_ID" \
  --zone="$ZONE" \
  --quiet

echo ""
echo "==> 4/4 Cleaning up downloaded local Helm chart archives..."
rm -f nim-llm-*.tgz

echo ""
echo "==> Cleanup complete! All GKE cluster and NIM resources have been removed."
