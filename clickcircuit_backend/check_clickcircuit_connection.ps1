
$ErrorActionPreference = "Stop"

$Port = 8000

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host " ClickCircuit Development Connection Check" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# Find the active Wi-Fi IPv4 address.
$WifiIP = Get-NetIPAddress `
    -AddressFamily IPv4 `
    -InterfaceAlias "Wi-Fi" `
    -ErrorAction SilentlyContinue |
    Where-Object {
        $_.IPAddress -notlike "169.254.*" -and
        $_.IPAddress -ne "127.0.0.1"
    } |
    Select-Object -First 1 -ExpandProperty IPAddress

if (-not $WifiIP) {
    Write-Host "ERROR: No active Wi-Fi IPv4 address was found." -ForegroundColor Red
    Write-Host "Connect your computer to the mobile hotspot and try again."
    Read-Host "Press Enter to exit"
    exit 1
}

Write-Host "Computer Wi-Fi IP: $WifiIP" -ForegroundColor Green
Write-Host "API base URL:      http://${WifiIP}:${Port}" -ForegroundColor Yellow
Write-Host ""

# Check whether Django responds on the computer's network IP.
$Connection = Test-NetConnection `
    -ComputerName $WifiIP `
    -Port $Port `
    -WarningAction SilentlyContinue

if ($Connection.TcpTestSucceeded) {
    Write-Host "SUCCESS: Port $Port is reachable on this computer." -ForegroundColor Green
    Write-Host "Now test the API URL from your phone's browser."
}
else {
    Write-Host "WARNING: Port $Port is not reachable." -ForegroundColor Red
    Write-Host "Start Django using:"
    Write-Host "python manage.py runserver 0.0.0.0:8000" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Remember: update baseUrl in Flutter if the IP changed."
Write-Host ""
Read-Host "Press Enter to exit"
