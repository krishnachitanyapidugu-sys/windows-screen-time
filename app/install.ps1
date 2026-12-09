# Screen Time installer (per-user, no admin needed).
# Installs to %LOCALAPPDATA%\Programs\ScreenTime, keeps your data in %LOCALAPPDATA%\ScreenTime.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$Src    = Split-Path -Parent $MyInvocation.MyCommand.Path
$Target = Join-Path $env:LOCALAPPDATA 'Programs\ScreenTime'
$Data   = Join-Path $env:LOCALAPPDATA 'ScreenTime'
$Title  = 'Screen Time Setup'

function Fail($msg) { [Windows.MessageBox]::Show($msg, $Title, 'OK', 'Error') | Out-Null; exit 1 }

try {
    # 1. Python is needed for the dashboard
    $pyw = $null
    $c = Get-Command pythonw.exe -ErrorAction SilentlyContinue
    if ($c) { $pyw = $c.Source }
    if (-not $pyw) {
        $py = Get-Command py.exe -ErrorAction SilentlyContinue
        if ($py) { $exe = (& $py.Source -3 -c "import sys;print(sys.executable)" 2>$null); if ($exe) { $cand = Join-Path (Split-Path $exe) 'pythonw.exe'; if (Test-Path $cand) { $pyw = $cand } } }
    }
    if (-not $pyw -and (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        $ans = [Windows.MessageBox]::Show("Screen Time needs Python 3, which isn't installed.`n`nInstall Python now with winget? (free, about 30 MB)", $Title, 'YesNo', 'Question')
        if ($ans -eq 'Yes') {
            Start-Process winget.exe -ArgumentList 'install', '-e', '--id', 'Python.Python.3.12', '--scope', 'user', '--accept-package-agreements', '--accept-source-agreements' -Wait
            $cand = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\pythonw.exe'
            if (Test-Path $cand) { $pyw = $cand }
        }
    }
    if (-not $pyw) { Fail "Screen Time needs Python 3 (free, from python.org or the Microsoft Store).`nInstall Python, then run this setup again." }

    # 2. Stop anything already running (older versions included)
    Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -and
        ($_.CommandLine -match 'tracker\.ps1|widget\.ps1|server\.py') -and ($_.CommandLine -match 'ScreenTime')
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    foreach ($t in @('Screen Time Tracker')) {
        if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $t -Confirm:$false }
    }
    Start-Sleep -Milliseconds 500

    # 3. Copy the app
    New-Item -ItemType Directory -Force $Target, $Data | Out-Null
    foreach ($f in 'tracker.ps1', 'server.py', 'dashboard.html', 'widget.ps1', 'uninstall.ps1', 'screentime.ico') {
        Copy-Item (Join-Path $Src $f) (Join-Path $Target $f) -Force
    }
    Set-Content -Path (Join-Path $Target 'python.txt') -Value $pyw -Encoding utf8

    # 5. Background tracker, started at every sign-in
    $hidden = "--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File"
    $action   = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$hidden `"$Target\tracker.ps1`""
    $trigger  = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName 'Screen Time Tracker' -Action $action -Trigger $trigger -Settings $settings -Description 'Records which app/website you use, for the Screen Time app.' -Force | Out-Null
    Start-ScheduledTask -TaskName 'Screen Time Tracker'

    # 6. Shortcuts: Start Menu, Desktop, and the widget at sign-in
    $ws = New-Object -ComObject WScript.Shell
    function New-Shortcut($path, $exe, $argList, $desc) {
        $l = $ws.CreateShortcut($path); $l.TargetPath = $exe; $l.Arguments = $argList; $l.WorkingDirectory = $Target
        $l.IconLocation = "$Target\screentime.ico,0"; $l.Description = $desc; $l.Save()
    }
    $programs = [Environment]::GetFolderPath('Programs')
    $desktop  = [Environment]::GetFolderPath('Desktop')
    $startup  = [Environment]::GetFolderPath('Startup')
    $conhost  = "$env:SystemRoot\System32\conhost.exe"
    New-Shortcut (Join-Path $programs 'Screen Time.lnk') $pyw "`"$Target\server.py`"" 'Screen Time for this PC'
    New-Shortcut (Join-Path $desktop  'Screen Time.lnk') $pyw "`"$Target\server.py`"" 'Screen Time for this PC'
    New-Shortcut (Join-Path $programs 'Screen Time Widget.lnk') $conhost "$hidden `"$Target\widget.ps1`"" 'Screen Time desktop widget'
    New-Shortcut (Join-Path $startup  'Screen Time Widget.lnk') $conhost "$hidden `"$Target\widget.ps1`"" 'Screen Time desktop widget'

    # 7. Show up in Settings > Apps (with Uninstall)
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ScreenTime'
    New-Item -Path $key -Force | Out-Null
    $size = [int]((Get-ChildItem $Target | Measure-Object Length -Sum).Sum / 1KB)
    $props = @{
        DisplayName = 'Screen Time'; DisplayVersion = '1.0.0'; Publisher = 'windows-screen-time (open source)'
        DisplayIcon = "$Target\screentime.ico"; InstallLocation = $Target; InstallDate = (Get-Date).ToString('yyyyMMdd')
        UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Target\uninstall.ps1`""
    }
    foreach ($k in $props.Keys) { New-ItemProperty -Path $key -Name $k -Value $props[$k] -PropertyType String -Force | Out-Null }
    foreach ($k in 'NoModify', 'NoRepair') { New-ItemProperty -Path $key -Name $k -Value 1 -PropertyType DWord -Force | Out-Null }
    New-ItemProperty -Path $key -Name 'EstimatedSize' -Value $size -PropertyType DWord -Force | Out-Null

    # 9. Launch (through Explorer, so they run as the normal user even if setup was elevated)
    Start-Process explorer.exe -ArgumentList "`"$(Join-Path $programs 'Screen Time Widget.lnk')`""
    Start-Process explorer.exe -ArgumentList "`"$(Join-Path $programs 'Screen Time.lnk')`""
    [Windows.MessageBox]::Show("Screen Time is installed.`n`n- Open it from the Start Menu or the desktop icon.`n- The widget is on your desktop (right-click it for options) and starts with Windows.`n- Uninstall any time from Settings > Apps.", $Title, 'OK', 'Information') | Out-Null
}
catch { Fail "Setup failed: $($_.Exception.Message)" }
