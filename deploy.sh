#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Load .env if present
if [[ -f ".env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source ".env"
  set +a
fi

# Defaults matching the GKE NVIDIA NIM Codelab + Nemotron-3-Nano-Omni-30B-A3B-Reasoning
PROJECT_ID="${PROJECT_ID:-}"
REGION="${REGION:-us-central1}"
ZONE="${ZONE:-us-central1-a}"
CLUSTER_NAME="${CLUSTER_NAME:-nim-demo}"
CLUSTER_MACHINE_TYPE="${CLUSTER_MACHINE_TYPE:-e2-standard-4}"
NODE_POOL_MACHINE_TYPE="${NODE_POOL_MACHINE_TYPE:-g2-standard-24}"
GPU_TYPE="${GPU_TYPE:-nvidia-l4}"
GPU_COUNT="${GPU_COUNT:-2}"

NGC_CLI_API_KEY="${NGC_CLI_API_KEY:-}"
NIM_IMAGE_REPO="${NIM_IMAGE_REPO:-nvcr.io/nim/nvidia/nemotron-3-nano-omni-30b-a3b-reasoning}"
NIM_IMAGE_TAG="${NIM_IMAGE_TAG:-latest}"
NIM_HELM_CHART_VERSION="${NIM_HELM_CHART_VERSION:-1.3.0}"
NIM_NAMESPACE="${NIM_NAMESPACE:-nim}"
NIM_RELEASE_NAME="${NIM_RELEASE_NAME:-my-nim}"
NIM_STORAGE_CLASS="${NIM_STORAGE_CLASS:-premium-rwo}"
NIM_PERSISTENCE_SIZE="${NIM_PERSISTENCE_SIZE:-100Gi}"
NIM_SHM_SIZE="${NIM_SHM_SIZE:-32Gi}"

# Validate prerequisites
for cmd in gcloud kubectl helm; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: '$cmd' is not installed or not in PATH." >&2
    exit 1
  fi
done

if [[ -z "$PROJECT_ID" || "$PROJECT_ID" == "your-gcp-project-id" ]]; then
  echo "ERROR: Set PROJECT_ID in .env or environment before running." >&2
  exit 1
fi

if [[ -z "$NGC_CLI_API_KEY" || "$NGC_CLI_API_KEY" == "nvapi-your-api-key-here" ]]; then
  echo "ERROR: Set NGC_CLI_API_KEY in .env or environment before running." >&2
  exit 1
fi

echo "==> Deployment Configuration"
echo "    PROJECT_ID:             $PROJECT_ID"
echo "    ZONE:                   $ZONE"
echo "    CLUSTER_NAME:           $CLUSTER_NAME"
echo "    CLUSTER_MACHINE_TYPE:   $CLUSTER_MACHINE_TYPE"
echo "    NODE_POOL_MACHINE_TYPE: $NODE_POOL_MACHINE_TYPE"
echo "    GPU:                    ${GPU_COUNT}x ${GPU_TYPE}"
echo "    NIM_IMAGE:              ${NIM_IMAGE_REPO}:${NIM_IMAGE_TAG}"
echo "    HELM_CHART:             nim-llm-${NIM_HELM_CHART_VERSION}.tgz"

echo ""
echo "==> 1/6 Enabling required GCP APIs (container.googleapis.com)..."
gcloud services enable container.googleapis.com --project="$PROJECT_ID"

echo ""
echo "==> 2/6 Creating GKE cluster '${CLUSTER_NAME}' (if not already present)..."
if gcloud container clusters describe "$CLUSTER_NAME" --project="$PROJECT_ID" --location="$ZONE" >/dev/null 2>&1; then
  echo "    Cluster '${CLUSTER_NAME}' already exists; skipping creation."
else
  gcloud container clusters create "$CLUSTER_NAME" \
    --project="$PROJECT_ID" \
    --location="$ZONE" \
    --release-channel=rapid \
    --machine-type="$CLUSTER_MACHINE_TYPE" \
    --num-nodes=1
fi

echo ""
echo "==> 3/6 Creating GPU node pool 'gpupool' (if not already present)..."
if gcloud container node-pools describe gpupool --cluster="$CLUSTER_NAME" --project="$PROJECT_ID" --location="$ZONE" >/dev/null 2>&1; then
  echo "    Node pool 'gpupool' already exists; skipping creation."
else
  gcloud container node-pools create gpupool \
    --accelerator "type=${GPU_TYPE},count=${GPU_COUNT},gpu-driver-version=latest" \
    --project="$PROJECT_ID" \
    --location="$ZONE" \
    --cluster="$CLUSTER_NAME" \
    --machine-type="$NODE_POOL_MACHINE_TYPE" \
    --num-nodes=1
fi

echo ""
echo "==> 4/6 Fetching GKE cluster credentials..."
gcloud container clusters get-credentials "$CLUSTER_NAME" \
  --project="$PROJECT_ID" \
  --location="$ZONE"

echo ""
echo "==> 5/6 Fetching NVIDIA NIM Helm chart and configuring Kubernetes secrets..."
CHART_FILE="nim-llm-${NIM_HELM_CHART_VERSION}.tgz"
if [[ ! -f "$CHART_FILE" ]]; then
  helm fetch "https://helm.ngc.nvidia.com/nim/charts/${CHART_FILE}" \
    --username='$oauthtoken' \
    --password="$NGC_CLI_API_KEY"
else
  echo "    Using existing local chart '${CHART_FILE}'."
fi

kubectl create namespace "$NIM_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret docker-registry registry-secret \
  --docker-server=nvcr.io \
  --docker-username='$oauthtoken' \
  --docker-password="$NGC_CLI_API_KEY" \
  --namespace="$NIM_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic ngc-api \
  --from-literal=NGC_API_KEY="$NGC_CLI_API_KEY" \
  --namespace="$NIM_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

echo ""
echo "==> 6/6 Installing/upgrading NVIDIA NIM Helm release '${NIM_RELEASE_NAME}'..."
helm upgrade --install "$NIM_RELEASE_NAME" "$CHART_FILE" \
  --namespace "$NIM_NAMESPACE" \
  -f nim_custom_value.yaml \
  --set "image.repository=${NIM_IMAGE_REPO}" \
  --set "image.tag=${NIM_IMAGE_TAG}" \
  --set "resources.limits.nvidia\.com/gpu=${GPU_COUNT}" \
  --set "resources.requests.nvidia\.com/gpu=${GPU_COUNT}" \
  --set "persistence.storageClass=${NIM_STORAGE_CLASS}" \
  --set "persistence.size=${NIM_PERSISTENCE_SIZE}" \
  --set "shmSize=${NIM_SHM_SIZE}"

echo ""
echo "==> Deployment submitted! Checking pod status..."
kubectl get pods -n "$NIM_NAMESPACE"

echo ""
echo "Next steps:"
echo "  1. Watch until the NIM pod is Running & Ready (initial model download can take several minutes):"
echo "     kubectl get pods -n ${NIM_NAMESPACE} -w"
echo "  2. Test the OpenAI-compatible inference endpoint:"
echo "     ./test-inference.sh"
echo "  3. When finished, delete all cloud resources to stop GPU billing:"
echo "     ./delete.sh"
