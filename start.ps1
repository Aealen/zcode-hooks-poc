# ============================================================
# start.ps1 - Launch the event bus and open browser
# ============================================================

$ErrorActionPreference = 'Stop'
$BusScript = Join-Path $PSScriptRoot 'bus\server.js'
$URL = 'http://127.0.0.1:7777/'

Write-Host "=== ZCode Hook PoC Bus Launcher ===" -ForegroundColor Cyan

# Check node
try {
    $nodeVer = (& node --version 2>$null)
    if (-not $nodeVer) { throw "no node" }
    Write-Host "[OK] Node.js: $nodeVer" -ForegroundColor Green
} catch {
    Write-Host "ERROR: Node.js not found in PATH" -ForegroundColor Red
    exit 1
}

# Check if port already taken
$inUse = $false
try {
    $conns = Get-NetTCPConnection -LocalPort 7777 -State Listen -ErrorAction Stop
    if ($conns) {
        $inUse = $true
        Write-Host "WARN: port 7777 already in use, bus may already be running" -ForegroundColor Yellow
    }
} catch {}

if (-not $inUse) {
    Write-Host "Starting bus: $BusScript" -ForegroundColor Gray
    Start-Process -FilePath 'node' -ArgumentList $BusScript -WorkingDirectory $PSScriptRoot
    Start-Sleep -Seconds 2
} else {
    Write-Host "Reusing existing bus on port 7777" -ForegroundColor Gray
}

# Open browser
Write-Host "Opening browser: $URL" -ForegroundColor Gray
Start-Process $URL

Write-Host ""
Write-Host "=== Bus Started ===" -ForegroundColor Cyan
Write-Host "  URL: $URL" -ForegroundColor Green
Write-Host "  Status: $URL" + 'status' -ForegroundColor Gray
Write-Host ""
Write-Host "Now trigger tool calls in ZCode to see events." -ForegroundColor Yellow
Write-Host "(ZCode must be restarted after install.ps1)" -ForegroundColor Yellow
