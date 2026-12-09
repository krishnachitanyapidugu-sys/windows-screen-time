# Screen Time uninstaller.
Add-Type -AssemblyName PresentationFramework
$Target = Join-Path $env:LOCALAPPDATA 'Programs\ScreenTime'
$Data   = Join-Path $env:LOCALAPPDATA 'ScreenTime'
$Title  = 'Uninstall Screen Time'

$ok = [Windows.MessageBox]::Show('Remove Screen Time from this PC?', $Title, 'YesNo', 'Question')
if ($ok -ne 'Yes') { exit }

Get-CimInstance Win32_Process | Where-Object {
    $_.ProcessId -ne $PID -and $_.CommandLine -and ($_.CommandLine -match 'tracker\.ps1|widget\.ps1|server\.py') -and ($_.CommandLine -match 'ScreenTime')
} | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
if (Get-ScheduledTask -TaskName 'Screen Time Tracker' -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName 'Screen Time Tracker' -Confirm:$false }

foreach ($p in (Join-Path ([Environment]::GetFolderPath('Programs')) 'Screen Time.lnk'),
               (Join-Path ([Environment]::GetFolderPath('Programs')) 'Screen Time Widget.lnk'),
               (Join-Path ([Environment]::GetFolderPath('Desktop'))  'Screen Time.lnk'),
               (Join-Path ([Environment]::GetFolderPath('Startup'))  'Screen Time Widget.lnk')) {
    if (Test-Path $p) { Remove-Item $p -Force }
}
Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ScreenTime' -Recurse -Force -ErrorAction SilentlyContinue

Set-Location $env:TEMP
Start-Sleep -Milliseconds 500
Remove-Item $Target -Recurse -Force -ErrorAction SilentlyContinue

$del = [Windows.MessageBox]::Show("Screen Time was removed.`n`nAlso delete your usage history?`n(Choose No to keep it in case you reinstall.)", $Title, 'YesNo', 'Question')
if ($del -eq 'Yes') { Remove-Item $Data -Recurse -Force -ErrorAction SilentlyContinue }
