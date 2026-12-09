# One-line installer for Screen Time for Windows.
#   irm https://raw.githubusercontent.com/krishnachitanyapidugu-sys/windows-screen-time/main/install.ps1 | iex
# Downloads the latest release, unpacks it to a temp folder and runs its installer.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$url = 'https://github.com/krishnachitanyapidugu-sys/windows-screen-time/releases/latest/download/ScreenTime.zip'
$zip = Join-Path $env:TEMP 'ScreenTime.zip'
$dir = Join-Path $env:TEMP 'ScreenTime-setup'

Write-Host 'Downloading Screen Time...' -ForegroundColor Cyan
Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
Expand-Archive -Path $zip -DestinationPath $dir -Force
Write-Host 'Installing...' -ForegroundColor Cyan
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'install.ps1')
Write-Host 'Done. Look for "Screen Time" in the Start Menu.' -ForegroundColor Green
