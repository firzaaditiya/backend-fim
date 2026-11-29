<#
.SYNOPSIS
  Harmless change scenarios for a live FIM demo.

.DESCRIPTION
  Changes files in the demo site watched by scripts\demo.ps1, so the next
  scan cycle (at most 30 seconds) shows the detection on the dashboard.
  The files written are inert text markers: nothing is executed and
  nothing leaves the machine.

  When the demo was started with -Linux, the scenario runs inside WSL on
  the Linux copy of the site (scripts/demo-attack.sh).

  Scenarios (expected result on the next scan):
    hashes    print the SHA-256 of every file in the site (what the baseline holds)
    webshell  new PHP file in wp-content/uploads          -> CREATED, quarantined
    upload    new image in wp-content/uploads             -> no event (non-code uploads are excluded)
    modify    append a line to index.php                  -> MODIFIED, quarantined
    delete    delete the theme stylesheet                 -> DELETED, recorded
    chmod     change the plugin file permissions          -> MODE_CHANGED, quarantined
    breach    undo the quarantine of a file outside FIM   -> QUARANTINE_BREACH, quarantined again
    check     show what quarantine does to a file

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\demo-attack.ps1 webshell
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\demo-attack.ps1 check index.php
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('help', 'hashes', 'webshell', 'upload', 'modify', 'delete', 'chmod', 'breach', 'check')]
    [string]$Scenario = 'help',
    # Site-relative path for check and breach (default: the webshell file).
    [Parameter(Position = 1)]
    [string]$Path
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$stateFile = Join-Path $repo '.run\demo-state.json'

$webshell = 'wp-content/uploads/2026/11/wp-cache.php'
$upload = 'wp-content/uploads/2026/11/banner.jpg'
$modified = 'index.php'
$deleted = 'wp-content/themes/demo-theme/style.css'
$chmodded = 'wp-content/plugins/hello-demo/hello-demo.php'

if ($Scenario -eq 'help') {
    Get-Help $MyInvocation.MyCommand.Path -Detailed | Out-String | Write-Host
    exit 0
}

$state = if (Test-Path $stateFile) { Get-Content -Raw $stateFile | ConvertFrom-Json } else { $null }
if ($state -and $state.mode -eq 'linux') {
    $wslRepo = (& wsl.exe -e wslpath -a ($repo -replace '\\', '/') | Select-Object -First 1).Trim()
    & wsl.exe -e bash -c "FIM_DEV_ROOT=`$HOME/fim-demo bash '$wslRepo/scripts/demo-attack.sh' $Scenario '$Path'"
    exit $LASTEXITCODE
}

$site = Join-Path $repo '.run\www'
if (-not (Test-Path (Join-Path $site 'index.php'))) {
    Write-Host 'Demo site not found. Start the demo first: scripts\demo.ps1' -ForegroundColor Red
    exit 1
}

function Get-SitePath([string]$Relative) { Join-Path $site ($Relative -replace '/', '\') }
function Get-Sha256([string]$File) { (Get-FileHash -Algorithm SHA256 -LiteralPath $File).Hash.ToLowerInvariant() }
function Write-Expect([string]$Text) {
    Write-Host "Expected on the next scan (max. 30 s): $Text" -ForegroundColor Yellow
}
function Assert-Writable([string]$File, [string]$Relative) {
    if ((Get-Item -LiteralPath $File).IsReadOnly) {
        Write-Host "$Relative is quarantined (ReadOnly). Release it on the dashboard first." -ForegroundColor Red
        exit 1
    }
}

switch ($Scenario) {
    'hashes' {
        Write-Host "SHA-256 of every file under $site"
        Get-ChildItem -LiteralPath $site -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
            $rel = $_.FullName.Substring($site.Length + 1) -replace '\\', '/'
            $flag = if ($_.IsReadOnly) { ' [ReadOnly]' } else { '' }
            '{0}  {1}{2}' -f (Get-Sha256 $_.FullName), $rel, $flag
        }
    }
    'webshell' {
        $file = Get-SitePath $webshell
        New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
        $marker = "<?php`n// FIM demo marker: stands in for an uploaded webshell. It does nothing.`n"
        [System.IO.File]::WriteAllText($file, $marker)
        Write-Host "Created  $webshell"
        Write-Host "SHA-256  $(Get-Sha256 $file)"
        Write-Expect 'CREATED, file quarantined'
    }
    'upload' {
        $file = Get-SitePath $upload
        New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
        [System.IO.File]::WriteAllText($file, "FIM demo image placeholder`n")
        Write-Host "Created  $upload"
        Write-Expect 'no event: non-code files under wp-content/uploads are excluded (counted as excluded)'
    }
    'modify' {
        $file = Get-SitePath $modified
        Assert-Writable $file $modified
        $before = Get-Sha256 $file
        [System.IO.File]::AppendAllText($file, "// FIM demo: injected line $(Get-Date -Format s)`n")
        Write-Host "Modified $modified"
        Write-Host "SHA-256 before  $before"
        Write-Host "SHA-256 after   $(Get-Sha256 $file)"
        Write-Expect 'MODIFIED, file quarantined'
    }
    'delete' {
        $file = Get-SitePath $deleted
        if (-not (Test-Path -LiteralPath $file)) {
            Write-Host "$deleted is already deleted. Run 'scripts\demo.ps1 reset' to restore the site."
            exit 0
        }
        Remove-Item -Force -LiteralPath $file
        Write-Host "Deleted  $deleted"
        Write-Expect 'DELETED, recorded in the ledger (nothing left to quarantine)'
    }
    'chmod' {
        $file = Get-SitePath $chmodded
        Assert-Writable $file $chmodded
        # Windows has no Unix permissions: the ReadOnly attribute is the mode bit Go reports.
        (Get-Item -LiteralPath $file).IsReadOnly = $true
        Write-Host "Set ReadOnly on $chmodded (Windows equivalent of chmod)"
        Write-Expect 'MODE_CHANGED, file quarantined'
    }
    'breach' {
        $rel = if ($Path) { $Path } else { $webshell }
        $file = Get-SitePath $rel
        if (-not (Test-Path -LiteralPath $file)) { Write-Host "$rel not found." -ForegroundColor Red; exit 1 }
        $item = Get-Item -LiteralPath $file
        if (-not $item.IsReadOnly) { Write-Host "$rel is not quarantined." -ForegroundColor Red; exit 1 }
        $item.IsReadOnly = $false
        Write-Host "Cleared ReadOnly on $rel without FIM (simulated attacker undoing the quarantine)"
        Write-Expect 'QUARANTINE_BREACH, file quarantined again'
    }
    'check' {
        $rel = if ($Path) { $Path } else { $webshell }
        $file = Get-SitePath $rel
        if (-not (Test-Path -LiteralPath $file)) { Write-Host "$rel not found." -ForegroundColor Red; exit 1 }
        $item = Get-Item -LiteralPath $file
        Write-Host "File        $rel"
        Write-Host "Attributes  $($item.Attributes)"
        try {
            # Opening for write does not change the content.
            $stream = [System.IO.File]::OpenWrite($file)
            $stream.Dispose()
            Write-Host 'Write       allowed (not quarantined)' -ForegroundColor Yellow
        } catch {
            Write-Host 'Write       blocked: access denied' -ForegroundColor Green
        }
        Write-Host 'Note: on Windows quarantine only sets ReadOnly, so the file can still be read.'
        Write-Host '      Start the demo with -Linux to show chmod 000 (no read, write or execute).'
    }
}
