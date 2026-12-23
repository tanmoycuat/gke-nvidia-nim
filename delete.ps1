[CmdletBinding()]
param(
    [switch]$Yes
)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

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

$PROJECT_ID       = Get-EnvOrDefault "PROJECT_ID" ""
$ZONE             = Get-EnvOrDefault "ZONE" "us-central1-a"
$CLUSTER_NAME     = Get-EnvOrDefault "CLUSTER_NAME" "nim-demo"
$NIM_NAMESPACE    = Get-EnvOrDefault "NIM_NAMESPACE" "nim"
$NIM_RELEASE_NAME = Get-EnvOrDefault "NIM_RELEASE_NAME" "my-nim"

if (-not $PROJECT_ID -or $PROJECT_ID -eq "your-gcp-project-id") {
    throw "Set PROJECT_ID in .env or environment before running."
}

Write-Host "==> This will permanently delete all test resources to stop hourly GCP billing:" -ForegroundColor Yellow
Write-Host "    - Helm release: $NIM_RELEASE_NAME (namespace: $NIM_NAMESPACE)"
Write-Host "    - Kubernetes namespace & PVCs (100Gi persistent disk): $NIM_NAMESPACE"
Write-Host "    - GKE cluster + system & GPU node pools: $CLUSTER_NAME in $ZONE (project: $PROJECT_ID)"

if (-not $Yes) {
    $confirm = Read-Host "`nContinue? [y/N]"
    if ($confirm -notin @("y", "Y", "yes", "YES")) {
        Write-Host "Aborted."
        exit 0
    }
}

Write-Host "`n==> 1/5 Checking GKE cluster and fetching credentials..." -ForegroundColor Cyan
gcloud container clusters describe "$CLUSTER_NAME" --project="$PROJECT_ID" --zone="$ZONE" 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
    gcloud container clusters get-credentials "$CLUSTER_NAME" --project="$PROJECT_ID" --zone="$ZONE" 2>$null | Out-Null

    Write-Host "`n==> 2/5 Uninstalling Helm release '$NIM_RELEASE_NAME' (if present)..." -ForegroundColor Cyan
    if (Get-Command helm -ErrorAction SilentlyContinue) {
        helm uninstall "$NIM_RELEASE_NAME" -n "$NIM_NAMESPACE" 2>$null | Out-Null
    }

    Write-Host "`n==> 3/5 Deleting Kubernetes namespace '$NIM_NAMESPACE' to delete PVCs/GCP disks..." -ForegroundColor Cyan
    if (Get-Command kubectl -ErrorAction SilentlyContinue) {
        kubectl delete namespace "$NIM_NAMESPACE" --ignore-not-found=true --wait=true --timeout=180s 2>$null | Out-Null
    }

    Write-Host "`n==> 4/5 Deleting GKE cluster '$CLUSTER_NAME' (and GPU node pool) in zone '$ZONE'..." -ForegroundColor Cyan
    gcloud container clusters delete "$CLUSTER_NAME" `
        --project="$PROJECT_ID" `
        --zone="$ZONE" `
        --quiet
    if ($LASTEXITCODE -ne 0) { throw "Failed to delete GKE cluster." }
} else {
    Write-Host "    Cluster '$CLUSTER_NAME' not found in zone '$ZONE' (already deleted)."
}

Write-Host "`n==> 5/5 Cleaning up local chart files and verifying no billable resources remain..." -ForegroundColor Cyan
Remove-Item -Path "nim-llm-*.tgz" -Force -ErrorAction SilentlyContinue

Write-Host "`n--- Remaining GKE clusters in project '$PROJECT_ID' ---" -ForegroundColor Cyan
gcloud container clusters list --project="$PROJECT_ID"

Write-Host "`n--- Remaining Compute VMs in zone '$ZONE' ---" -ForegroundColor Cyan
gcloud compute instances list --project="$PROJECT_ID" --filter="zone:($ZONE)"

Write-Host "`n--- Remaining Persistent Disks in zone '$ZONE' ---" -ForegroundColor Cyan
gcloud compute disks list --project="$PROJECT_ID" --filter="zone:($ZONE)"

Write-Host "`n==> Cleanup complete! Verify the lists above are empty so no hourly charges continue." -ForegroundColor Green
