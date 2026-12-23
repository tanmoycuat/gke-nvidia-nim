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

echo "==> This will permanently delete all test resources to stop hourly GCP billing:"
echo "    - Helm release: ${NIM_RELEASE_NAME} (namespace: ${NIM_NAMESPACE})"
echo "    - Kubernetes namespace & PVCs (100Gi persistent disk): ${NIM_NAMESPACE}"
echo "    - GKE cluster + system & GPU node pools: ${CLUSTER_NAME} in ${ZONE} (project: ${PROJECT_ID})"
echo ""

if [[ "${1:-}" != "--yes" && "${1:-}" != "-y" ]]; then
  read -r -p "Continue? [y/N] " confirm
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
fi

echo ""
echo "==> 1/5 Fetching cluster credentials (so PVCs/disks can be cleanly released)..."
if gcloud container clusters describe "$CLUSTER_NAME" --project="$PROJECT_ID" --zone="$ZONE" >/dev/null 2>&1; then
  gcloud container clusters get-credentials "$CLUSTER_NAME" \
    --project="$PROJECT_ID" \
    --zone="$ZONE" || true

  echo ""
  echo "==> 2/5 Uninstalling Helm release '${NIM_RELEASE_NAME}' (if present)..."
  if command -v helm >/dev/null 2>&1; then
    helm uninstall "$NIM_RELEASE_NAME" -n "$NIM_NAMESPACE" >/dev/null 2>&1 || true
  fi

  echo ""
  echo "==> 3/5 Deleting Kubernetes namespace '${NIM_NAMESPACE}' to delete PVCs/GCP disks..."
  if command -v kubectl >/dev/null 2>&1; then
    kubectl delete namespace "$NIM_NAMESPACE" --ignore-not-found=true --wait=true --timeout=180s || true
  fi

  echo ""
  echo "==> 4/5 Deleting GKE cluster '${CLUSTER_NAME}' (and GPU node pool) in zone '${ZONE}'..."
  gcloud container clusters delete "$CLUSTER_NAME" \
    --project="$PROJECT_ID" \
    --zone="$ZONE" \
    --quiet
else
  echo "    Cluster '${CLUSTER_NAME}' not found in zone '${ZONE}' (already deleted)."
fi

echo ""
echo "==> 5/5 Cleaning up local chart files and verifying no billable resources remain..."
rm -f nim-llm-*.tgz

echo ""
echo "--- Remaining GKE clusters in project '${PROJECT_ID}' ---"
gcloud container clusters list --project="$PROJECT_ID" || true

echo ""
echo "--- Remaining Compute VMs in zone '${ZONE}' ---"
gcloud compute instances list --project="$PROJECT_ID" --filter="zone:(${ZONE})" || true

echo ""
echo "--- Remaining Persistent Disks in zone '${ZONE}' ---"
gcloud compute disks list --project="$PROJECT_ID" --filter="zone:(${ZONE})" || true

echo ""
echo "==> Cleanup complete! Verify the lists above are empty so no hourly charges continue."
