# Builds dist\ScreenTime.zip (the release asset) from the app\ folder.
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force $dist | Out-Null
$zip = Join-Path $dist 'ScreenTime.zip'
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $root 'app\*') -DestinationPath $zip
Write-Host "Built $zip"
