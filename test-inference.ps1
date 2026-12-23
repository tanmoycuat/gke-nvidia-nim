[CmdletBinding()]
param(
    [int]$LocalPort = 8000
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

$NIM_NAMESPACE    = Get-EnvOrDefault "NIM_NAMESPACE" "nim"
$NIM_RELEASE_NAME = Get-EnvOrDefault "NIM_RELEASE_NAME" "my-nim"
$NIM_MODEL_NAME   = Get-EnvOrDefault "NIM_MODEL_NAME" "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning"
$SERVICE_NAME     = "${NIM_RELEASE_NAME}-nim-llm"

Write-Host "==> Checking pods in namespace '$NIM_NAMESPACE'..." -ForegroundColor Cyan
kubectl get pods -n "$NIM_NAMESPACE"

Write-Host "`n==> Starting port-forward on service/$SERVICE_NAME -> localhost:$LocalPort..." -ForegroundColor Cyan
$pfProc = Start-Process -FilePath "kubectl" `
    -ArgumentList @("port-forward", "service/$SERVICE_NAME", "${LocalPort}:8000", "-n", "$NIM_NAMESPACE") `
    -PassThru -NoNewWindow

try {
    Start-Sleep -Seconds 3

    $body = @{
        model      = $NIM_MODEL_NAME
        messages   = @(
            @{ role = "system"; content = "You are a helpful AI assistant running on GKE with NVIDIA NIM." }
            @{ role = "user";   content = "What should I do for a 4 day vacation in Spain? Keep it brief." }
        )
        max_tokens = 256
        top_p      = 1
        n          = 1
        stream     = $false
    } | ConvertTo-Json -Depth 5

    Write-Host "`n==> Sending chat completion request to '$NIM_MODEL_NAME'..." -ForegroundColor Cyan
    $response = Invoke-RestMethod -Uri "http://localhost:${LocalPort}/v1/chat/completions" `
        -Method Post `
        -ContentType "application/json" `
        -Body $body

    $response | ConvertTo-Json -Depth 10
}
finally {
    if ($pfProc -and -not $pfProc.HasExited) {
        Stop-Process -Id $pfProc.Id -Force -ErrorAction SilentlyContinue
    }
}
