# ============================================
# CLICKCIRCUIT - POSTGRESQL SHUTDOWN SCRIPT
# ============================================

$ErrorActionPreference = "Stop"

# PostgreSQL configuration
$pgCtl = "C:\Program Files\PostgreSQL\18\bin\pg_ctl.exe"
$dataDirectory = "C:\Program Files\PostgreSQL\18\data"

Write-Host ""
Write-Host "============================================" -ForegroundColor Cyan
Write-Host "       CLICKCIRCUIT DATABASE SHUTDOWN" -ForegroundColor Cyan
Write-Host "============================================" -ForegroundColor Cyan
Write-Host ""

# Check PostgreSQL installation
if (-not (Test-Path $pgCtl)) {
    Write-Host "ERROR: pg_ctl.exe was not found." -ForegroundColor Red
    Read-Host "Press Enter to close"
    exit 1
}

# Check database directory
if (-not (Test-Path $dataDirectory)) {
    Write-Host "ERROR: PostgreSQL data directory was not found." -ForegroundColor Red
    Read-Host "Press Enter to close"
    exit 1
}

# Check whether PostgreSQL is running
$statusOutput = & $pgCtl status -D $dataDirectory 2>&1
$statusExitCode = $LASTEXITCODE
$statusText = $statusOutput -join "`n"

if ($statusExitCode -ne 0 -or $statusText -notmatch "server is running") {
    Write-Host "PostgreSQL is already stopped." -ForegroundColor Yellow
    Write-Host $statusText
    Read-Host "Press Enter to close"
    exit 0
}

Write-Host "PostgreSQL instance detected:" -ForegroundColor Green
Write-Host $statusText

Write-Host ""
Write-Host "Stopping PostgreSQL gracefully..." -ForegroundColor Yellow
Write-Host "Closing existing database connections..."
Write-Host ""

# Graceful shutdown
& $pgCtl stop -D $dataDirectory -m fast -w -t 60

$stopExitCode = $LASTEXITCODE

if ($stopExitCode -ne 0) {
    Write-Host ""
    Write-Host "ERROR: PostgreSQL shutdown was unsuccessful." -ForegroundColor Red
    Write-Host "No processes have been forcefully terminated."
    Read-Host "Press Enter to close"
    exit 1
}

# Verify shutdown
Start-Sleep -Seconds 2

$verifyOutput = & $pgCtl status -D $dataDirectory 2>&1
$verifyExitCode = $LASTEXITCODE
$verifyText = $verifyOutput -join "`n"

if ($verifyExitCode -ne 0 -and $verifyText -match "no server running") {

    Write-Host ""
    Write-Host "============================================" -ForegroundColor Green
    Write-Host " DATABASE SHUTDOWN SUCCESSFUL" -ForegroundColor Green
    Write-Host "============================================" -ForegroundColor Green

}
else {

    Write-Host ""
    Write-Host "WARNING: Please verify PostgreSQL shutdown." -ForegroundColor Yellow
    Write-Host $verifyText

}

Write-Host ""
Read-Host "Press Enter to close"