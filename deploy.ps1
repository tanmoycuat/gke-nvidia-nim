[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

# Load .env if present
if (Test-Path ".env") {
    Get-Content ".env" | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith("#") -and $line.Contains("=")) {
            $parts = $line.Split("=", 2)
            $key = $parts[0].Trim()
            $val = $parts[1].Trim().Trim('"').Trim("'")
            if (-not [Environment]::GetEnvironmentVariable($key)) {
                [Environment]::SetEnvironmentVariable($key, $val, "Process")
            }
        }
    }
}

function Get-EnvOrDefault([string]$Name, [string]$Default) {
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($v)) { return $Default }
    return $v
}

$PROJECT_ID             = Get-EnvOrDefault "PROJECT_ID" ""
$ZONE                   = Get-EnvOrDefault "ZONE" "us-central1-a"
$CLUSTER_NAME           = Get-EnvOrDefault "CLUSTER_NAME" "nim-demo"
$CLUSTER_MACHINE_TYPE   = Get-EnvOrDefault "CLUSTER_MACHINE_TYPE" "e2-standard-4"
$NODE_POOL_MACHINE_TYPE = Get-EnvOrDefault "NODE_POOL_MACHINE_TYPE" "g2-standard-24"
$GPU_TYPE               = Get-EnvOrDefault "GPU_TYPE" "nvidia-l4"
$GPU_COUNT              = Get-EnvOrDefault "GPU_COUNT" "2"

$NGC_CLI_API_KEY        = Get-EnvOrDefault "NGC_CLI_API_KEY" ""
$NIM_IMAGE_REPO         = Get-EnvOrDefault "NIM_IMAGE_REPO" "nvcr.io/nim/nvidia/nemotron-3-nano-omni-30b-a3b-reasoning"
$NIM_IMAGE_TAG          = Get-EnvOrDefault "NIM_IMAGE_TAG" "latest"
$NIM_HELM_CHART_VERSION = Get-EnvOrDefault "NIM_HELM_CHART_VERSION" "1.3.0"
$NIM_NAMESPACE          = Get-EnvOrDefault "NIM_NAMESPACE" "nim"
$NIM_RELEASE_NAME       = Get-EnvOrDefault "NIM_RELEASE_NAME" "my-nim"
$NIM_STORAGE_CLASS      = Get-EnvOrDefault "NIM_STORAGE_CLASS" "premium-rwo"
$NIM_PERSISTENCE_SIZE   = Get-EnvOrDefault "NIM_PERSISTENCE_SIZE" "100Gi"
$NIM_SHM_SIZE           = Get-EnvOrDefault "NIM_SHM_SIZE" "32Gi"

foreach ($cmd in @("gcloud", "kubectl", "helm")) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        throw "Required CLI '$cmd' is not installed or not in PATH."
    }
}

if (-not $PROJECT_ID -or $PROJECT_ID -eq "your-gcp-project-id") {
    throw "Set PROJECT_ID in .env or environment before running."
}
if (-not $NGC_CLI_API_KEY -or $NGC_CLI_API_KEY -eq "nvapi-your-api-key-here") {
    throw "Set NGC_CLI_API_KEY in .env or environment before running."
}

Write-Host "==> Deployment Configuration" -ForegroundColor Cyan
Write-Host "    PROJECT_ID:             $PROJECT_ID"
Write-Host "    ZONE:                   $ZONE"
Write-Host "    CLUSTER_NAME:           $CLUSTER_NAME"
Write-Host "    CLUSTER_MACHINE_TYPE:   $CLUSTER_MACHINE_TYPE"
Write-Host "    NODE_POOL_MACHINE_TYPE: $NODE_POOL_MACHINE_TYPE"
Write-Host "    GPU:                    ${GPU_COUNT}x $GPU_TYPE"
Write-Host "    NIM_IMAGE:              ${NIM_IMAGE_REPO}:${NIM_IMAGE_TAG}"
Write-Host "    HELM_CHART:             nim-llm-${NIM_HELM_CHART_VERSION}.tgz"

Write-Host "`n==> 1/6 Enabling container.googleapis.com..." -ForegroundColor Cyan
gcloud services enable container.googleapis.com --project="$PROJECT_ID"
if ($LASTEXITCODE -ne 0) { throw "Failed to enable GKE API." }

Write-Host "`n==> 2/6 Creating GKE cluster '$CLUSTER_NAME' (if not already present)..." -ForegroundColor Cyan
gcloud container clusters describe "$CLUSTER_NAME" --project="$PROJECT_ID" --location="$ZONE" 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "    Cluster '$CLUSTER_NAME' already exists; skipping creation."
} else {
    gcloud container clusters create "$CLUSTER_NAME" `
        --project="$PROJECT_ID" `
        --location="$ZONE" `
        --release-channel=rapid `
        --machine-type="$CLUSTER_MACHINE_TYPE" `
        --num-nodes=1
    if ($LASTEXITCODE -ne 0) { throw "Failed to create GKE cluster." }
}

Write-Host "`n==> 3/6 Creating GPU node pool 'gpupool' (if not already present)..." -ForegroundColor Cyan
gcloud container node-pools describe gpupool --cluster="$CLUSTER_NAME" --project="$PROJECT_ID" --location="$ZONE" 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "    Node pool 'gpupool' already exists; skipping creation."
} else {
    gcloud container node-pools create gpupool `
        --accelerator "type=${GPU_TYPE},count=${GPU_COUNT},gpu-driver-version=latest" `
        --project="$PROJECT_ID" `
        --location="$ZONE" `
        --cluster="$CLUSTER_NAME" `
        --machine-type="$NODE_POOL_MACHINE_TYPE" `
        --num-nodes=1
    if ($LASTEXITCODE -ne 0) { throw "Failed to create GPU node pool." }
}

Write-Host "`n==> 4/6 Fetching GKE cluster credentials..." -ForegroundColor Cyan
gcloud container clusters get-credentials "$CLUSTER_NAME" --project="$PROJECT_ID" --location="$ZONE"
if ($LASTEXITCODE -ne 0) { throw "Failed to get cluster credentials." }

Write-Host "`n==> 5/6 Fetching NVIDIA NIM Helm chart and configuring Kubernetes secrets..." -ForegroundColor Cyan
$CHART_FILE = "nim-llm-${NIM_HELM_CHART_VERSION}.tgz"
if (-not (Test-Path $CHART_FILE)) {
    helm fetch "https://helm.ngc.nvidia.com/nim/charts/${CHART_FILE}" `
        --username='$oauthtoken' `
        --password="$NGC_CLI_API_KEY"
    if ($LASTEXITCODE -ne 0) { throw "Failed to fetch NIM Helm chart." }
} else {
    Write-Host "    Using existing local chart '$CHART_FILE'."
}

kubectl create namespace "$NIM_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
if ($LASTEXITCODE -ne 0) { throw "Failed to create namespace." }

kubectl create secret docker-registry registry-secret `
    --docker-server=nvcr.io `
    --docker-username='$oauthtoken' `
    --docker-password="$NGC_CLI_API_KEY" `
    --namespace="$NIM_NAMESPACE" `
    --dry-run=client -o yaml | kubectl apply -f -
if ($LASTEXITCODE -ne 0) { throw "Failed to create registry-secret." }

kubectl create secret generic ngc-api `
    --from-literal="NGC_API_KEY=$NGC_CLI_API_KEY" `
    --namespace="$NIM_NAMESPACE" `
    --dry-run=client -o yaml | kubectl apply -f -
if ($LASTEXITCODE -ne 0) { throw "Failed to create ngc-api secret." }

Write-Host "`n==> 6/6 Installing/upgrading NVIDIA NIM Helm release '$NIM_RELEASE_NAME'..." -ForegroundColor Cyan
helm upgrade --install "$NIM_RELEASE_NAME" "$CHART_FILE" `
    --namespace "$NIM_NAMESPACE" `
    -f nim_custom_value.yaml `
    --set "image.repository=$NIM_IMAGE_REPO" `
    --set "image.tag=$NIM_IMAGE_TAG" `
    --set "resources.limits.nvidia\.com/gpu=$GPU_COUNT" `
    --set "resources.requests.nvidia\.com/gpu=$GPU_COUNT" `
    --set "persistence.storageClass=$NIM_STORAGE_CLASS" `
    --set "persistence.size=$NIM_PERSISTENCE_SIZE" `
    --set "shmSize=$NIM_SHM_SIZE"
if ($LASTEXITCODE -ne 0) { throw "Helm install/upgrade failed." }

Write-Host "`n==> Deployment submitted! Checking pod status..." -ForegroundColor Green
kubectl get pods -n "$NIM_NAMESPACE"

Write-Host "`nNext steps:"
Write-Host "  1. Watch pod readiness: kubectl get pods -n $NIM_NAMESPACE -w"
Write-Host "  2. Test inference:      .\test-inference.ps1"
Write-Host "  3. Delete resources:    .\delete.ps1"
