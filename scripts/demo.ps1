<#
.SYNOPSIS
  Start, stop or reset the complete FIM demo (backend + dashboard) on Windows.

.DESCRIPTION
  start   Build the backend, start it and the dashboard dev server, each in
          its own window, wait until both answer, then open the browser.
  stop    Stop the backend and the dashboard.
  status  Show what is running.
  reset   Stop, then delete all demo data: accounts, ledger, baseline and
          the sample site. The next start begins from a clean state.

  By default the backend runs natively on Windows, where quarantine only
  sets the ReadOnly attribute. With -Linux it runs inside WSL (Ubuntu), so
  quarantine applies real chmod 000, exactly as on the production server.

  Requires Go 1.26 and Node.js 22.12+ (and Go inside WSL for -Linux). The
  dashboard repository is expected next to this one (..\frontend-fim).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\demo.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Linux
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 stop
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('start', 'stop', 'status', 'reset')]
    [string]$Action = 'start',
    [switch]$Linux,
    [int]$Port = 8080,
    [string]$FrontendDir,
    [switch]$NoBrowser,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$run = Join-Path $repo '.run'
$stateFile = Join-Path $run 'demo-state.json'
$dashboardPort = 3000
$dashboardUrl = "http://localhost:$dashboardPort"
$healthUrl = "http://127.0.0.1:$Port/api/v1/healthz"
# Inside WSL: on the Linux filesystem, because chmod is a no-op on /mnt/<drive>.
$linuxRoot = '$HOME/fim-demo'
if (-not $FrontendDir) { $FrontendDir = Join-Path (Split-Path $repo -Parent) 'frontend-fim' }

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Stop-WithError([string]$Message) {
    Write-Host "ERROR: $Message" -ForegroundColor Red
    exit 1
}

function Test-Http([string]$Url) {
    try {
        $res = Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 -Uri $Url
        return $res.StatusCode -eq 200
    } catch {
        return $false
    }
}

function Wait-Http([string]$Url, [int]$Seconds, [System.Diagnostics.Process]$Process) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Http $Url) { return $true }
        if ($Process -and $Process.HasExited) { return $false }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

function Test-PortFree([int]$TcpPort) {
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback), $TcpPort
    try {
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        $listener.Stop()
    }
}

function Read-State {
    if (-not (Test-Path $stateFile)) { return $null }
    return Get-Content -Raw $stateFile | ConvertFrom-Json
}

function Get-WslPath([string]$WindowsPath) {
    $out = & wsl.exe -e wslpath -a ($WindowsPath -replace '\\', '/')
    if ($LASTEXITCODE -ne 0 -or -not $out) { Stop-WithError "wslpath failed for $WindowsPath" }
    return ($out | Select-Object -First 1).Trim()
}

function Stop-ProcessTree([int]$ProcessId, [string[]]$ExpectedNames) {
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    # Guard against a recycled PID that now belongs to another program.
    if ($proc -and $ExpectedNames -contains $proc.ProcessName) {
        & taskkill.exe /PID $ProcessId /T /F 2>&1 | Out-Null
    }
}

function Stop-Demo {
    $state = Read-State
    if (-not $state) {
        Write-Host 'No demo state found; nothing to stop.'
        return
    }
    if ($state.frontendPid) { Stop-ProcessTree $state.frontendPid @('node') }
    if ($state.mode -eq 'linux') {
        & wsl.exe -e pkill -f 'fim-demo/bin/fim' 2>&1 | Out-Null
        if ($state.backendPid) { Stop-ProcessTree $state.backendPid @('wsl') }
    } elseif ($state.backendPid) {
        Stop-ProcessTree $state.backendPid @('fim')
    }
    Remove-Item -Force $stateFile
    Write-Host 'Demo stopped.'
}

function Show-Status {
    $state = Read-State
    if ($state) {
        Write-Host "Mode:      $($state.mode)  (started $($state.startedAt))"
        Write-Host "Watch path: $($state.watchPath)"
    } else {
        Write-Host 'Mode:      not started by demo.ps1'
    }
    $api = if (Test-Http $healthUrl) { 'running' } else { 'not reachable' }
    $ui = if (Test-Http $dashboardUrl) { 'running' } else { 'not reachable' }
    Write-Host "Backend:   $api  ($healthUrl)"
    Write-Host "Dashboard: $ui  ($dashboardUrl)"
}

function Reset-Demo {
    if (-not $Force) {
        $answer = Read-Host 'Delete all demo data (accounts, ledger, baseline, sample site)? Type yes'
        if ($answer -ne 'yes') {
            Write-Host 'Cancelled.'
            return
        }
    }
    Stop-Demo
    # Quarantined files are ReadOnly; -Force removes them as well.
    foreach ($dir in 'www', 'data', 'ledger-tampered.json') {
        $path = Join-Path $run $dir
        if (Test-Path $path) { Remove-Item -Recurse -Force $path }
    }
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        # chmod 000 files and their directories must be writable to be removed.
        & wsl.exe -e bash -c "if [ -d $linuxRoot ]; then chmod -R u+rwX $linuxRoot; rm -rf $linuxRoot; fi" 2>&1 | Out-Null
    }
    Write-Host 'Demo data deleted. Run "scripts\demo.ps1" (or with -Linux) to start fresh.'
}

function Start-Demo {
    if (Read-State) {
        if ((Test-Http $healthUrl) -or (Test-Http $dashboardUrl)) {
            Stop-WithError 'The demo is already running. Use "scripts\demo.ps1 status" or "scripts\demo.ps1 stop".'
        }
        # Windows were closed by hand: clear what is left of the last run.
        Stop-Demo
    }
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Stop-WithError 'Node.js not found; install Node.js 22.12 or newer.' }
    if (-not (Test-Path (Join-Path $FrontendDir 'package.json'))) {
        Stop-WithError "Dashboard repository not found at $FrontendDir (clone frontend-fim next to backend-fim or pass -FrontendDir)."
    }
    if (-not (Test-PortFree $Port)) { Stop-WithError "Port $Port is already in use. Stop the other program or pass -Port." }
    if (-not (Test-PortFree $dashboardPort)) { Stop-WithError "Port $dashboardPort is already in use (dashboard). Stop the other program." }
    New-Item -ItemType Directory -Force $run | Out-Null

    # 1. Dashboard dependencies (only when missing: needs internet once).
    $vite = Join-Path $FrontendDir 'node_modules\vite\bin\vite.js'
    if (-not (Test-Path $vite)) {
        Write-Step 'Installing dashboard dependencies (npm ci)'
        Push-Location $FrontendDir
        try {
            & npm.cmd ci --no-audit --no-fund
            if ($LASTEXITCODE -ne 0) { Stop-WithError 'npm ci failed.' }
        } finally {
            Pop-Location
        }
    }

    # 2. Backend in its own window, so its log stays visible.
    if ($Linux) {
        if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { Stop-WithError 'WSL is not installed.' }
        $wslRepo = Get-WslPath $repo
        $watchPath = (& wsl.exe -e bash -c "echo $linuxRoot/www" | Select-Object -First 1).Trim()
        Write-Step 'Starting backend in WSL (quarantine = chmod 000)'
        $inner = "FIM_DEV_ROOT=$linuxRoot FIM_DEV_PORT=$Port exec bash '$wslRepo/scripts/dev.sh'"
        $backend = Start-Process -FilePath 'wsl.exe' -ArgumentList "-e bash -c `"$inner`"" -PassThru
        $mode = 'linux'
    } else {
        if (-not (Get-Command go -ErrorAction SilentlyContinue)) { Stop-WithError 'Go not found; install Go 1.26.' }
        Write-Step 'Building backend'
        & (Join-Path $PSScriptRoot 'dev.ps1') -Port $Port -PrepareOnly
        $watchPath = Join-Path $run 'www'
        Write-Step 'Starting backend on Windows (quarantine = ReadOnly attribute)'
        $env:FIM_CONFIG_PATH = Join-Path $run 'data\config.json'
        $env:FIM_COOKIE_SECURE = '0'
        $env:FIM_SERVER_PORT = "127.0.0.1:$Port"
        $backend = Start-Process -FilePath (Join-Path $run 'bin\fim.exe') -WorkingDirectory $run -PassThru
        $mode = 'windows'
    }
    $state = [ordered]@{
        mode       = $mode
        port       = $Port
        watchPath  = $watchPath
        backendPid = $backend.Id
        frontendPid = $null
        startedAt  = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    }
    $state | ConvertTo-Json | Set-Content -Encoding UTF8 $stateFile

    # The first WSL start compiles the backend, which can take a minute.
    if (-not (Wait-Http $healthUrl 240 $backend)) {
        Stop-Demo
        Stop-WithError 'Backend did not start. Read the error in its window, or run scripts\dev.ps1 to see it here.'
    }
    Write-Host "    backend ready: $healthUrl"

    # 3. Dashboard dev server (Vite proxies /api to the backend).
    Write-Step 'Starting dashboard'
    $env:FIM_API_PORT = "$Port"
    $frontend = Start-Process -FilePath 'node' -ArgumentList "`"$vite`"" -WorkingDirectory $FrontendDir -PassThru
    $state.frontendPid = $frontend.Id
    $state | ConvertTo-Json | Set-Content -Encoding UTF8 $stateFile
    if (-not (Wait-Http $dashboardUrl 60 $frontend)) {
        Stop-Demo
        Stop-WithError 'Dashboard did not start. Run "npm run dev" in the frontend-fim folder to see the error.'
    }
    Write-Host "    dashboard ready: $dashboardUrl"

    if (-not $NoBrowser) { Start-Process "$dashboardUrl/secure-gate" }

    $quarantine = if ($mode -eq 'linux') { 'chmod 000 (WSL)' } else { 'ReadOnly attribute (Windows)' }
    Write-Host ''
    Write-Host 'FIM demo is running' -ForegroundColor Green
    Write-Host "  Dashboard   $dashboardUrl"
    Write-Host "  Backend     $healthUrl"
    Write-Host "  Watch path  $watchPath"
    Write-Host "  Quarantine  $quarantine"
    Write-Host ''
    Write-Host 'Next: sign in, then Settings > Initialize baseline > Start monitoring.'
    Write-Host 'Scenarios:  scripts\demo-attack.ps1 help'
    Write-Host 'Stop:       scripts\demo.ps1 stop'
}

switch ($Action) {
    'start' { Start-Demo }
    'stop' { Stop-Demo }
    'status' { Show-Status }
    'reset' { Reset-Demo }
}
