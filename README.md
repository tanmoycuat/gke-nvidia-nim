# Deploy an AI Model on GKE with NVIDIA NIM

Deploy **NVIDIA Nemotron-3-Nano-Omni-30B-A3B-Reasoning** (`nvidia/nemotron-3-nano-omni-30b-a3b-reasoning`) on **Google Kubernetes Engine (GKE)** with NVIDIA GPUs using **NVIDIA NIM** microservices and Helm.

Based on the Google Codelab: [Deploy an AI model on GKE with NVIDIA NIM](https://codelabs.developers.google.com/codelabs/nvidia-nim-google-cloud#4).

---

## Repository Contents

| File | Purpose |
| --- | --- |
| `.env.example` | Configuration template (`PROJECT_ID`, `ZONE`, GPU sizing, `NGC_CLI_API_KEY`, model image) |
| `nim_custom_value.yaml` | Helm values for `nvcr.io/nim/nvidia/nemotron-3-nano-omni-30b-a3b-reasoning` |
| `deploy.sh` / `deploy.ps1` | End-to-end deployment script (GKE cluster, GPU node pool, secrets, Helm install) |
| `test-inference.sh` / `test-inference.ps1` | Port-forwards the NIM service and sends an OpenAI-compatible chat request |
| `delete.sh` / `delete.ps1` | Full teardown script (Helm release, PVCs/namespace, GKE cluster, local chart archive) |

---

## GPU Sizing Notes (`nemotron-3-nano-omni-30b-a3b-reasoning`)

`nemotron-3-nano-omni-30b-a3b-reasoning` is a 30B-total / 3.5B-active multimodal MoE reasoning model. Choose a GKE GPU node pool based on precision and available quota:

| Precision | Recommended GKE Machine Type | GPU Accelerator | Total VRAM |
| --- | --- | --- | --- |
| **FP8 (Default)** | `g2-standard-24` | `2x nvidia-l4` | 48 GB |
| **BF16 (Full)** | `a2-ultragpu-1g` or `a3-highgpu-1g` | `1x nvidia-a100-80gb` or `1x nvidia-h100-80gb` | 80 GB |
| **NVFP4 / 8B fallback** | `g2-standard-16` | `1x nvidia-l4` | 24 GB |

> **Tip:** Make sure your GCP project has sufficient GPU quota in your chosen `ZONE` before deploying.

---

## Prerequisites

- A **Google Cloud Project** with billing enabled and GPU quota in your target zone
- **Google Cloud CLI (`gcloud`)** + `gke-gcloud-auth-plugin`, **`kubectl`**, and **`helm`** *(all preinstalled in [Google Cloud Shell](https://shell.cloud.google.com/))*
- An **NVIDIA NGC API Key** (`NGC_CLI_API_KEY`) from [build.nvidia.com](https://build.nvidia.com/explore/discover)

---

## 1. Configure Environment Variables

Copy `.env.example` to `.env` and fill in your GCP Project ID, Zone, and NGC API key (`.env` is gitignored and will never be committed):

```bash
cp .env.example .env
# Edit .env with your PROJECT_ID, ZONE, and NGC_CLI_API_KEY
```

---

## 2. Deploy GKE Cluster & NVIDIA NIM

### Linux / macOS / Google Cloud Shell

```bash
chmod +x deploy.sh test-inference.sh delete.sh
./deploy.sh
```

### Windows (PowerShell)

```powershell
.\deploy.ps1
```

Monitor pod startup until `READY` shows `1/1` (initial model download and engine build can take several minutes):

```bash
kubectl get pods -n nim -w
```

---

## 3. Test Inference

### Linux / macOS / Google Cloud Shell

```bash
./test-inference.sh
```

### Windows (PowerShell)

```powershell
.\test-inference.ps1
```

Or run the manual `port-forward` + `curl` test:

```bash
kubectl port-forward service/my-nim-nim-llm 8000:8000 -n nim
```

In a second terminal:

```bash
curl -X POST http://localhost:8000/v1/chat/completions \
  -H "accept: application/json" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning",
    "messages": [
      {"role": "system", "content": "You are a polite and respectful chatbot helping people plan a vacation."},
      {"role": "user", "content": "What should I do for a 4 day vacation in Spain?"}
    ],
    "max_tokens": 256,
    "top_p": 1,
    "n": 1,
    "stream": false
  }'
```

---

## 4. Delete / Cleanup Script

Always remove the deployment and GKE cluster when done to avoid ongoing GPU and persistent disk charges.

### Run the Delete Script

**Linux / macOS / Google Cloud Shell:**

```bash
./delete.sh
# Or skip confirmation prompt:
./delete.sh --yes
```

**Windows (PowerShell):**

```powershell
.\delete.ps1
# Or skip confirmation prompt:
.\delete.ps1 -Yes
```

### What the Delete Script Runs (Manual Equivalent)

```bash
# 0. Ensure kubectl is pointed at the cluster (works even in a new Cloud Shell session)
gcloud container clusters get-credentials "${CLUSTER_NAME:-nim-demo}" \
  --project="${PROJECT_ID}" \
  --zone="${ZONE:-us-central1-a}"

# 1. Uninstall the NVIDIA NIM Helm release
helm uninstall my-nim -n nim

# 2. Delete the nim namespace (releases the 100Gi PVC / GCP persistent disk cleanly)
kubectl delete namespace nim --ignore-not-found=true --wait=true

# 3. Delete the GKE cluster and GPU node pool (stops all hourly GKE + GPU VM billing)
gcloud container clusters delete "${CLUSTER_NAME:-nim-demo}" \
  --project="${PROJECT_ID}" \
  --zone="${ZONE:-us-central1-a}" \
  --quiet

# 4. Remove downloaded local Helm chart archive
rm -f nim-llm-*.tgz

# 5. Verify zero remaining clusters, GPU VMs, or orphaned disks in the zone
gcloud container clusters list --project="${PROJECT_ID}"
gcloud compute instances list --project="${PROJECT_ID}" --filter="zone:(${ZONE:-us-central1-a})"
gcloud compute disks list --project="${PROJECT_ID}" --filter="zone:(${ZONE:-us-central1-a})"
```
