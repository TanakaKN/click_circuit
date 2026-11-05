
$ErrorActionPreference = "Stop"

$BackendDir = "C:\Users\takud\Desktop\flutter\click_circuit\clickcircuit_backend"
$MobileDir = "C:\Users\takud\Desktop\flutter\click_circuit\clickcircuit_mobile"
$PythonExe = Join-Path $BackendDir "venv\Scripts\python.exe"
$Port = 8000

Write-Host "`n=== ClickCircuit Local Development ===" -ForegroundColor Cyan

# Find the active Wi-Fi IPv4 address.
$HotspotIP = Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object {
        $_.IPAddress -notlike "169.254.*" -and
        $_.IPAddress -ne "127.0.0.1" -and
        $_.InterfaceAlias -match "Wi-Fi|WLAN"
    } |
    Sort-Object InterfaceMetric |
    Select-Object -First 1 -ExpandProperty IPAddress

if (-not $HotspotIP) {
    Write-Host "ERROR: No Wi-Fi IPv4 address was detected." -ForegroundColor Red
    Write-Host "Connect your computer to your phone hotspot, then try again."
    Read-Host "Press Enter to exit"
    exit 1
}

$ApiBaseUrl = "http://${HotspotIP}:$Port"

Write-Host "Detected IP: $HotspotIP"
Write-Host "Flutter API: $ApiBaseUrl"

# Confirm the project files and tools exist.
if (-not (Test-Path $PythonExe)) {
    throw "Django virtual-environment Python was not found: $PythonExe"
}
if (-not (Test-Path (Join-Path $MobileDir "pubspec.yaml"))) {
    throw "Flutter project was not found: $MobileDir"
}
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw "Flutter was not found on PATH. Open a terminal where Flutter works."
}

# Check whether port 8000 is already occupied.
$Connections = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)

if ($Connections.Count -gt 0) {
    $ProcessIds = @($Connections | Select-Object -ExpandProperty OwningProcess -Unique)

    foreach ($ProcessId in $ProcessIds) {
        $ProcessInfo = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId"

        $IsClickCircuitDjango = (
            $ProcessInfo -and
            $ProcessInfo.Name -match "^python(w)?\.exe$" -and
            $ProcessInfo.CommandLine -like "*manage.py*runserver*0.0.0.0:$Port*" -and
            $ProcessInfo.CommandLine -like "*$BackendDir*"
        )

        if (-not $IsClickCircuitDjango) {
            throw "Port $Port is occupied by an unverified process (PID $ProcessId). Nothing was stopped. Close or investigate that process before retrying."
        }
    }

    Write-Host "Verified existing ClickCircuit Django server. Restarting it for the current IP..." -ForegroundColor Yellow

    foreach ($ProcessId in $ProcessIds) {
        Stop-Process -Id $ProcessId -Force
    }

    Start-Sleep -Seconds 2
}

# Start Django with the currently detected IP allowed.
$DjangoCommand = @"
`$env:DJANGO_ALLOWED_HOSTS = 'localhost,127.0.0.1,$HotspotIP'
Set-Location -LiteralPath '$BackendDir'
& '$PythonExe' manage.py runserver 0.0.0.0:$Port
"@

Start-Process -FilePath "powershell.exe" `
    -WorkingDirectory $BackendDir `
    -ArgumentList @(
        "-NoExit",
        "-ExecutionPolicy", "Bypass",
        "-Command", $DjangoCommand
    )

# Wait for Django to begin listening.
$ServerReady = $false

for ($Attempt = 1; $Attempt -le 30; $Attempt++) {
    Start-Sleep -Seconds 1

    $Listener = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
    if ($Listener) {
        $ServerReady = $true
        break
    }
}

if (-not $ServerReady) {
    throw "Django did not start listening on port $Port within 30 seconds. Check the Django terminal for errors."
}

Write-Host "Django is listening on port $Port." -ForegroundColor Green
Write-Host "Launching Flutter with the detected API URL..." -ForegroundColor Green

Set-Location -LiteralPath $MobileDir
flutter run "--dart-define=API_BASE_URL=$ApiBaseUrl"
