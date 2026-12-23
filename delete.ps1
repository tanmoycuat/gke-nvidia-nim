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

Write-Host "==> This will permanently remove:" -ForegroundColor Yellow
Write-Host "    - Helm release: $NIM_RELEASE_NAME (namespace: $NIM_NAMESPACE)"
Write-Host "    - Kubernetes namespace & PVCs: $NIM_NAMESPACE"
Write-Host "    - GKE cluster (and GPU node pool): $CLUSTER_NAME in $ZONE (project: $PROJECT_ID)"

if (-not $Yes) {
    $confirm = Read-Host "`nContinue? [y/N]"
    if ($confirm -notin @("y", "Y", "yes", "YES")) {
        Write-Host "Aborted."
        exit 0
    }
}

Write-Host "`n==> 1/4 Uninstalling Helm release '$NIM_RELEASE_NAME' (if present)..." -ForegroundColor Cyan
if (Get-Command helm -ErrorAction SilentlyContinue) {
    helm uninstall "$NIM_RELEASE_NAME" -n "$NIM_NAMESPACE" 2>$null | Out-Null
}

Write-Host "`n==> 2/4 Deleting Kubernetes namespace '$NIM_NAMESPACE' to release PVCs/disks..." -ForegroundColor Cyan
if (Get-Command kubectl -ErrorAction SilentlyContinue) {
    kubectl delete namespace "$NIM_NAMESPACE" --ignore-not-found=true --wait=true --timeout=180s 2>$null | Out-Null
}

Write-Host "`n==> 3/4 Deleting GKE cluster '$CLUSTER_NAME' in zone '$ZONE'..." -ForegroundColor Cyan
gcloud container clusters delete "$CLUSTER_NAME" `
    --project="$PROJECT_ID" `
    --zone="$ZONE" `
    --quiet
if ($LASTEXITCODE -ne 0) { throw "Failed to delete GKE cluster." }

Write-Host "`n==> 4/4 Cleaning up downloaded local Helm chart archives..." -ForegroundColor Cyan
Remove-Item -Path "nim-llm-*.tgz" -Force -ErrorAction SilentlyContinue

Write-Host "`n==> Cleanup complete! All GKE cluster and NIM resources have been removed." -ForegroundColor Green
