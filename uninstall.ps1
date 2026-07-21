# ============================================================
# uninstall.ps1 - Restore ZCode config from install backup
# ============================================================

$ErrorActionPreference = 'Stop'
$ConfigPath = Join-Path $env:USERPROFILE '.zcode\cli\config.json'
$markerPath = Join-Path $PSScriptRoot '.last-backup'

Write-Host "=== ZCode Hook PoC Uninstall ===" -ForegroundColor Cyan

if (-not (Test-Path $markerPath)) {
    Write-Host "ERROR: no install marker found at $markerPath" -ForegroundColor Red
    Write-Host "If you edited config.json manually, restore it yourself." -ForegroundColor Yellow
    exit 1
}

$backup = (Get-Content $markerPath -Raw).Trim()
Write-Host "Found backup: $backup" -ForegroundColor Gray

if (-not (Test-Path $backup)) {
    Write-Host "ERROR: backup file missing: $backup" -ForegroundColor Red
    exit 1
}

# Save current (with hooks) before restoring
$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$curBackup = $ConfigPath + '.bak.uninstall.' + $ts
Copy-Item $ConfigPath $curBackup -Force
Write-Host "[OK] Current config saved: $curBackup" -ForegroundColor Gray

# Restore
Copy-Item $backup $ConfigPath -Force
Write-Host "[OK] config.json restored to pre-PoC state" -ForegroundColor Green

Remove-Item $markerPath -Force
Write-Host "[OK] Install marker cleared" -ForegroundColor Green

Write-Host ""
Write-Host "=== Uninstall Complete ===" -ForegroundColor Cyan
Write-Host "Restart ZCode to drop hook execution." -ForegroundColor Yellow
