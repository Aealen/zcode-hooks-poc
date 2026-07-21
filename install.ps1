# ============================================================
# install.ps1 - Install ZCode Hook PoC into ZCode config
# ============================================================

$ErrorActionPreference = 'Stop'
$ConfigPath = Join-Path $env:USERPROFILE '.zcode\cli\config.json'
$HookScript = Join-Path $PSScriptRoot 'hook-dispatch.ps1'

Write-Host "=== ZCode Hook PoC Install ===" -ForegroundColor Cyan

if (-not (Test-Path $ConfigPath)) {
    Write-Host "ERROR: ZCode config not found: $ConfigPath" -ForegroundColor Red
    exit 1
}

if (-not (Test-Path $HookScript)) {
    Write-Host "ERROR: hook script not found: $HookScript" -ForegroundColor Red
    exit 1
}

# Backup
$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$Backup = $ConfigPath + '.bak.poc.' + $ts
Copy-Item $ConfigPath $Backup -Force
Write-Host "[OK] Backup saved: $Backup" -ForegroundColor Green

# Build hook command (use process type to avoid cmd.exe quote-mangling issues)
# IMPORTANT: Avoid WindowsApps symlinks (App Execution Aliases) - they often fail
# when spawned by cross-platform runtimes. Prefer real PowerShell 5.1 binary.
$pwshCandidates = @(
    "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe",
    'C:\Program Files\PowerShell\7\pwsh.exe'
)
$PwshExe = $null
foreach ($p in $pwshCandidates) {
    if (Test-Path $p) { $PwshExe = $p; break }
}
if (-not $PwshExe) { $PwshExe = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" }
Write-Host "[OK] Using shell: $PwshExe" -ForegroundColor Green

# process-type hook: argument vector, no shell, no quote issues
$hookArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$HookScript)

function Build-Hook {
    param([int]$TimeoutMs)
    return @{
        type      = 'process'
        command   = $PwshExe
        args      = $hookArgs
        timeoutMs = $TimeoutMs
    }
}

# Build events block as pure JSON string (avoid PSCustomObject merge issues)
$eventsJson = @"
{
  "PreToolUse": [
    { "hooks": [ $(Build-Hook -TimeoutMs 600000 | ConvertTo-Json -Compress) ] }
  ],
  "PermissionRequest": [
    { "hooks": [ $(Build-Hook -TimeoutMs 600000 | ConvertTo-Json -Compress) ] }
  ],
  "PostToolUse": [
    { "hooks": [ $(Build-Hook -TimeoutMs 10000 | ConvertTo-Json -Compress) ] }
  ],
  "Stop": [
    { "hooks": [ $(Build-Hook -TimeoutMs 10000 | ConvertTo-Json -Compress) ] }
  ]
}
"@

# Read current config as raw text, parse, inject hooks
$rawConfig = Get-Content $ConfigPath -Raw -Encoding UTF8
$config = $rawConfig | ConvertFrom-Json

# Remove existing hooks if present, then add new
if ($config.PSObject.Properties.Name -contains 'hooks') {
    $config.hooks = $null
}

$hooksObj = @{
    enabled = $true
    events  = $eventsJson | ConvertFrom-Json
}

# Use Add-Member to attach (this works reliably on PS 5.1)
$config | Add-Member -MemberType NoteProperty -Name 'hooks' -Value $hooksObj -Force

# Write back as UTF8 NoBOM
$outJson = $config | ConvertTo-Json -Depth 30
[System.IO.File]::WriteAllText($ConfigPath, $outJson, [System.Text.UTF8Encoding]::new($false))
Write-Host "[OK] Hook config injected" -ForegroundColor Green

# Record backup path for uninstall
$markerPath = Join-Path $PSScriptRoot '.last-backup'
Set-Content $markerPath $Backup -Encoding UTF8
Write-Host "[OK] Backup marker saved" -ForegroundColor Green

Write-Host ""
Write-Host "=== Install Complete ===" -ForegroundColor Cyan
Write-Host "Next steps:" -ForegroundColor Yellow
Write-Host "  1. Fully quit ZCode and reopen (required to reload hooks)" -ForegroundColor Yellow
Write-Host "  2. Run: .\start.ps1" -ForegroundColor Yellow
Write-Host "  3. Browser will open http://127.0.0.1:7777/" -ForegroundColor Yellow
Write-Host ""
Write-Host "To uninstall: .\uninstall.ps1" -ForegroundColor Gray
