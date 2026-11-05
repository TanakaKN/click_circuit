# ClickCircuit PostgreSQL Preflight + Development Launcher
# Checks PostgreSQL before launching the existing ClickCircuit development script.
# Save this file in:
# C:\Users\takud\Desktop\flutter\click_circuit\clickcircuit_backend
#
# Run from PowerShell:
# .\start_clickcircuit_with_postgres.ps1

$ErrorActionPreference = "Stop"

$ServiceName = "postgresql-x64-18"
$BackendDirectory = "C:\Users\takud\Desktop\flutter\click_circuit\clickcircuit_backend"
$ExistingScript = Join-Path $BackendDirectory "start_clickcircuit_dev.ps1"

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

Write-Host ""
Write-Host "=== ClickCircuit PostgreSQL Check ===" -ForegroundColor Cyan
Write-Host "Checking Windows service: $ServiceName"

try {
    $service = Get-Service -Name $ServiceName -ErrorAction Stop
}
catch {
    Write-Host "ERROR: PostgreSQL service '$ServiceName' was not found." -ForegroundColor Red
    Write-Host "Check that PostgreSQL is installed and that the service name is correct."
    exit 1
}

if ($service.Status -ne "Running") {
    Write-Host "PostgreSQL is $($service.Status). Attempting to start it..." -ForegroundColor Yellow

    if (Test-IsAdministrator) {
        Start-Service -Name $ServiceName
    }
    else {
        # Ask Windows for elevation only for starting the service.
        # The main development script will continue in this normal PowerShell session.
        $elevatedCommand = "Start-Service -Name '$ServiceName'; (Get-Service -Name '$ServiceName').WaitForStatus('Running',[TimeSpan]::FromSeconds(30))"
        $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($elevatedCommand))

        try {
            $elevatedProcess = Start-Process -FilePath "powershell.exe" `
                -Verb RunAs `
                -Wait `
                -PassThru `
                -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-EncodedCommand", $encodedCommand)
        }
        catch {
            Write-Host "ERROR: Windows did not allow the elevated PostgreSQL start." -ForegroundColor Red
            Write-Host "Approve the Windows permission prompt, or open PowerShell as Administrator and run:"
            Write-Host "Start-Service $ServiceName" -ForegroundColor Yellow
            exit 1
        }

        if ($elevatedProcess.ExitCode -ne 0) {
            Write-Host "ERROR: The elevated command could not start PostgreSQL (exit code $($elevatedProcess.ExitCode))." -ForegroundColor Red
            Write-Host "Open PowerShell as Administrator and run: Start-Service $ServiceName"
            exit 1
        }
    }

    # Wait for the service to report Running.
    $service = Get-Service -Name $ServiceName
    try {
        $service.WaitForStatus("Running", [TimeSpan]::FromSeconds(30))
    }
    catch {
        Write-Host "ERROR: PostgreSQL did not reach Running status within 30 seconds." -ForegroundColor Red
        exit 1
    }
}
else {
    Write-Host "PostgreSQL is already running." -ForegroundColor Green
}

$service = Get-Service -Name $ServiceName
if ($service.Status -ne "Running") {
    Write-Host "ERROR: PostgreSQL status is '$($service.Status)', not Running." -ForegroundColor Red
    exit 1
}

Write-Host "PostgreSQL is running." -ForegroundColor Green

if (-not (Test-Path -LiteralPath $ExistingScript)) {
    Write-Host "ERROR: Could not find the existing development script:" -ForegroundColor Red
    Write-Host $ExistingScript
    Write-Host "Make sure this new script is saved in the backend folder and the existing script is present."
    exit 1
}

Set-Location -LiteralPath $BackendDirectory
Write-Host ""
Write-Host "Starting the existing ClickCircuit development script..." -ForegroundColor Cyan
Write-Host "Script: $ExistingScript"
Write-Host ""

& $ExistingScript

if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
