<#
.SYNOPSIS
  Run the FIM backend locally for development (Windows).

.DESCRIPTION
  Everything lives in .run\ (git-ignored): a sample web root to watch
  (.run\www), config.json and the ledger database. Delete .run\ to start
  over. Create the first admin account on the dashboard login page.

  On Windows, quarantine only sets the ReadOnly attribute; use Linux to
  exercise chmod 000 behaviour.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\dev.ps1
  powershell -ExecutionPolicy Bypass -File scripts\dev.ps1 -Port 9090
#>
param([int]$Port = 8080)

$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

$root = Join-Path (Get-Location) '.run'
$www = Join-Path $root 'www'
$data = Join-Path $root 'data'
New-Item -ItemType Directory -Force (Join-Path $www 'wp-content\plugins'), $data | Out-Null

$index = Join-Path $www 'index.php'
if (-not (Test-Path $index)) {
    Set-Content -Encoding ascii $index "<?php`n// FIM local demo site`necho 'ok';"
    Set-Content -Encoding ascii (Join-Path $www 'wp-content\plugins\demo.php') "<?php`n// demo plugin"
}

$configPath = Join-Path $data 'config.json'
if (-not (Test-Path $configPath)) {
    $config = [ordered]@{
        server_port       = "127.0.0.1:$Port"
        login_path        = '/api/v1/secure-gate'
        cookie_secure     = $false
        watch_paths       = @($www)
        scan_interval_sec = 30
        worker_count      = 4
        allowed_origins   = @()
        db_path           = (Join-Path $data 'fim.db')
    }
    # UTF-8 tanpa BOM agar encoding/json di Go membacanya.
    $json = $config | ConvertTo-Json
    [System.IO.File]::WriteAllText($configPath, $json, (New-Object System.Text.UTF8Encoding $false))
}

$env:FIM_CONFIG_PATH = $configPath
$env:FIM_COOKIE_SECURE = '0'
$env:FIM_SERVER_PORT = "127.0.0.1:$Port"

Write-Host "FIM backend: http://127.0.0.1:$Port/api/v1/healthz"
Write-Host "Watch path:  $www   (edit files here to trigger detections)"
go run ./cmd/server
