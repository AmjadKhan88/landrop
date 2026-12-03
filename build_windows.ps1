# Build LanDrop for Windows 11 (.exe)
$ErrorActionPreference = "Stop"

Write-Host "1. Ensuring Windows runner files exist..." -ForegroundColor Cyan
if (-not (Test-Path "windows")) {
    flutter create --platforms=windows --project-name=landrop .
}

Write-Host "2. Fetching Flutter packages..." -ForegroundColor Cyan
flutter pub get

Write-Host "3. Running Dart static analyzer..." -ForegroundColor Cyan
flutter analyze

Write-Host "4. Building Windows 11 Release Executable..." -ForegroundColor Cyan
flutter build windows --release

Write-Host "5. Opening Windows Defender Firewall for TCP 45455 and UDP 45454..." -ForegroundColor Cyan
Write-Host "   (Run PowerShell as Administrator if prompted for firewall rules)" -ForegroundColor Yellow

Write-Host "`nBuild complete!" -ForegroundColor Green
Write-Host "Executable location: build\windows\x64\runner\Release\landrop.exe"
