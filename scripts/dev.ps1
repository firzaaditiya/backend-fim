<#
.SYNOPSIS
  Run the FIM backend locally for development (Windows).

.DESCRIPTION
  Everything lives in .run\ (git-ignored): the sample site that is watched
  (.run\www, copied from scripts\demo-site), config.json, the ledger
  database and the built binary. Delete .run\ to start over. Create the
  first admin account on the dashboard login page.

  On Windows, quarantine only sets the ReadOnly attribute. For chmod 000
  run the backend in WSL: scripts\demo.ps1 -Linux.

  For a full demo (backend + dashboard in one command) use scripts\demo.ps1.

.PARAMETER Port
  Backend listen port on 127.0.0.1 (default 8080).

.PARAMETER PrepareOnly
  Create .run\ and build .run\bin\fim.exe, but do not start the backend.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\dev.ps1
  powershell -ExecutionPolicy Bypass -File scripts\dev.ps1 -Port 9090
#>
param(
    [int]$Port = 8080,
    [switch]$PrepareOnly
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$root = Join-Path $repo '.run'
$www = Join-Path $root 'www'
$data = Join-Path $root 'data'
$bin = Join-Path $root 'bin'
New-Item -ItemType Directory -Force $www, $data, $bin | Out-Null

if (-not (Test-Path (Join-Path $www 'index.php'))) {
    Copy-Item -Recurse -Force (Join-Path $repo 'scripts\demo-site\*') $www
    # Copy-Item with a wildcard skips dot files such as .htaccess.
    Copy-Item -Force (Join-Path $repo 'scripts\demo-site\.htaccess') $www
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
    # UTF-8 without BOM: encoding/json rejects a BOM.
    $json = $config | ConvertTo-Json
    [System.IO.File]::WriteAllText($configPath, $json, (New-Object System.Text.UTF8Encoding $false))
}

$exe = Join-Path $bin 'fim.exe'
Write-Host 'Building backend...'
Push-Location $repo
try {
    & go build -buildvcs=false -o $exe ./cmd/server
    if ($LASTEXITCODE -ne 0) {
        # Offline with an incomplete module cache: keep the last good build.
        if (-not (Test-Path $exe)) { throw "go build failed (exit $LASTEXITCODE)" }
        Write-Warning "go build failed; using the previous build $exe"
    }
} finally {
    Pop-Location
}
if ($PrepareOnly) { return }

$env:FIM_CONFIG_PATH = $configPath
$env:FIM_COOKIE_SECURE = '0'
$env:FIM_SERVER_PORT = "127.0.0.1:$Port"

Write-Host "FIM backend: http://127.0.0.1:$Port/api/v1/healthz"
Write-Host "Watch path:  $www   (change files here to trigger detections)"
Push-Location $root
try { & $exe } finally { Pop-Location }
