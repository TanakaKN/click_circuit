
$ErrorActionPreference = "Stop"

$BackendDir = "C:\Users\takud\Desktop\flutter\click_circuit\clickcircuit_backend"
$PythonExe = Join-Path $BackendDir "venv\Scripts\python.exe"
$Port = 8000

$HotspotIP = Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object {
        $_.IPAddress -notlike "169.254.*" -and
        $_.IPAddress -ne "127.0.0.1" -and
        $_.InterfaceAlias -match "Wi-Fi|WLAN"
    } |
    Sort-Object InterfaceMetric |
    Select-Object -First 1 -ExpandProperty IPAddress

if (-not $HotspotIP) {
    throw "No Wi-Fi IP detected. Connect to your phone hotspot first."
}

if (-not (Test-Path $PythonExe)) {
    throw "Django virtual environment was not found: $PythonExe"
}

$ApiUrl = "http://${HotspotIP}:$Port"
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
            throw "Port $Port is occupied by an unverified process. Nothing was stopped."
        }
    }

    Write-Host "ClickCircuit Django is already running on port $Port." -ForegroundColor Green
    Write-Host "Phone API address: $ApiUrl"
    Write-Host "No Flutter app was launched."
    Read-Host "Press Enter to close"
    exit 0
}

$ServerCommand = @"
`$env:DJANGO_ALLOWED_HOSTS = 'localhost,127.0.0.1,$HotspotIP'
Set-Location -LiteralPath '$BackendDir'
Write-Host 'ClickCircuit backend: $ApiUrl' -ForegroundColor Green
Write-Host 'Keep this window open while using the app.'
& '$PythonExe' manage.py runserver 0.0.0.0:$Port
Read-Host 'Press Enter to close'
"@

Start-Process powershell.exe -ArgumentList @(
    "-NoExit",
    "-ExecutionPolicy", "Bypass",
    "-Command", $ServerCommand
)

Write-Host "Starting ClickCircuit backend..."
Write-Host "Phone API address: $ApiUrl"

$Ready = $false
for ($i = 1; $i -le 30; $i++) {
    Start-Sleep -Seconds 1
    if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) {
        $Ready = $true
        break
    }
}

if (-not $Ready) {
    throw "Django did not start. Check the backend terminal for errors."
}

Write-Host "Backend is ready. Flutter was not launched." -ForegroundColor Green
Read-Host "Press Enter to finish"
