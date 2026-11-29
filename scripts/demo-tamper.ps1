<#
.SYNOPSIS
  Show that editing a ledger record breaks the hash chain.

.DESCRIPTION
  Takes a ledger export (Audit Trail > Export JSON on the dashboard), writes
  a copy in which one detection record names a different file, as an
  attacker hiding a webshell would, and checks both with the standalone
  verifier (cmd/verify). The original verifies; the edited copy fails at
  the edited block. The export itself and the running backend are not
  changed.

.PARAMETER ExportFile
  Ledger export to use. Default: the newest fim-ledger-export*.json in the
  Downloads folder.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\demo-tamper.ps1
#>
param([string]$ExportFile)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$run = Join-Path $repo '.run'

if (-not $ExportFile) {
    $latest = Get-ChildItem -Path (Join-Path $env:USERPROFILE 'Downloads') -Filter 'fim-ledger-export*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $latest) {
        Write-Host 'No export found in Downloads. On the dashboard open Audit Trail and click Export JSON, or pass -ExportFile.' -ForegroundColor Red
        exit 1
    }
    $ExportFile = $latest.FullName
}
$ExportFile = (Resolve-Path $ExportFile).Path

$text = [System.IO.File]::ReadAllText($ExportFile)
$blocks = @(($text | ConvertFrom-Json).blocks)
if ($blocks.Count -lt 2) {
    Write-Host 'The export has fewer than two blocks. Run a scenario first (scripts\demo-attack.ps1 webshell).' -ForegroundColor Red
    exit 1
}

# Prefer a detection record; otherwise the newest block.
$detections = 'CREATED', 'MODIFIED', 'MODE_CHANGED', 'UNREADABLE', 'QUARANTINE_BREACH', 'DELETED'
$target = $blocks | Where-Object { $detections -contains $_.action -and $_.file_path } | Select-Object -First 1
if (-not $target) { $target = $blocks[-1] }

$original = [string]$target.file_path
$leafStart = [Math]::Max($original.LastIndexOf('/'), $original.LastIndexOf('\')) + 1
$forged = if ($original) { $original.Substring(0, $leafStart) + 'readme.txt' } else { 'readme.txt' }

# Edit the JSON text of that one block only, so nothing else changes.
$idAt = $text.IndexOf('"id": "' + $target.id + '"')
if ($idAt -lt 0) { Write-Host 'Unexpected export format.' -ForegroundColor Red; exit 1 }
$pathRegex = New-Object System.Text.RegularExpressions.Regex '"file_path":\s*"(?:[^"\\]|\\.)*"'
$match = $pathRegex.Match($text, $idAt)
if (-not $match.Success) { Write-Host 'Unexpected export format.' -ForegroundColor Red; exit 1 }
$forgedJson = '"file_path": ' + ($forged | ConvertTo-Json)
$tampered = $text.Substring(0, $match.Index) + $forgedJson + $text.Substring($match.Index + $match.Length)

New-Item -ItemType Directory -Force (Join-Path $run 'bin') | Out-Null
$tamperedFile = Join-Path $run 'ledger-tampered.json'
[System.IO.File]::WriteAllText($tamperedFile, $tampered, (New-Object System.Text.UTF8Encoding $false))

$verifier = Join-Path $run 'bin\fim-verify.exe'
Push-Location $repo
try {
    & go build -buildvcs=false -o $verifier ./cmd/verify
    if ($LASTEXITCODE -ne 0 -and -not (Test-Path $verifier)) { throw 'go build ./cmd/verify failed' }
} finally {
    Pop-Location
}

Write-Host ''
Write-Host "Block $($target.id) ($($target.action))"
Write-Host "  original file_path  $original"
Write-Host "  edited file_path    $forged"
Write-Host ''
Write-Host "1) Original export: $ExportFile" -ForegroundColor Cyan
& $verifier $ExportFile
Write-Host "   exit code $LASTEXITCODE (0 = chain intact)"
Write-Host ''
Write-Host "2) Edited copy: $tamperedFile" -ForegroundColor Cyan
& $verifier $tamperedFile
Write-Host "   exit code $LASTEXITCODE (1 = chain broken)"
