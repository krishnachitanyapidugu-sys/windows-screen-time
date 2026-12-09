# Screen Time desktop widget: today's total, categories and top apps. Drag to move.
# Right-click for options (always on top, start with Windows, size, close).
param([string]$Snapshot)   # -Snapshot file.png renders the widget to an image and exits
$ErrorActionPreference = 'Stop'
$App  = Split-Path -Parent $MyInvocation.MyCommand.Path
$Data = Join-Path $env:LOCALAPPDATA 'ScreenTime'
$Cfg  = Join-Path $Data 'widget.json'
$Base = if ($env:SCREENTIME_URL) { $env:SCREENTIME_URL } else { 'http://127.0.0.1:8765' }
if (-not (Test-Path $Data)) { New-Item -ItemType Directory $Data | Out-Null }

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'ScreenTimeWidget', [ref]$created)
if (-not $created -and -not $Snapshot) { exit }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$pyw = ''
$pyFile = Join-Path $App 'python.txt'
if (Test-Path $pyFile) { $pyw = (Get-Content $pyFile -Raw).Trim() }
if (-not $pyw) { $c = Get-Command pythonw -ErrorAction SilentlyContinue; if ($c) { $pyw = $c.Source } }

$settings = @{ Left = -1; Top = -1; Topmost = $false; Apps = 5 }
if (Test-Path $Cfg) {
    try { $j = Get-Content $Cfg -Raw | ConvertFrom-Json; foreach ($k in 'Left','Top','Topmost','Apps') { if ($null -ne $j.$k) { $settings[$k] = $j.$k } } } catch { }
}
function Save-Settings { $settings | ConvertTo-Json | Set-Content -Path $Cfg -Encoding utf8 }

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Screen Time Widget" Width="300" SizeToContent="Height" WindowStyle="None"
        AllowsTransparency="True" Background="Transparent" ShowInTaskbar="False" ResizeMode="NoResize"
        FontFamily="SF Pro Display, Segoe UI Variable Display, Segoe UI">
  <Border CornerRadius="20" Background="#F21C1C1E" BorderBrush="#1AFFFFFF" BorderThickness="1" Padding="18,16,18,14">
    <StackPanel>
      <DockPanel>
        <TextBlock x:Name="CloseBtn" DockPanel.Dock="Right" Text="&#x2715;" Foreground="#5B6170" FontSize="12" Cursor="Hand" ToolTip="Close widget"/>
        <TextBlock Text="SCREEN TIME &#183; TODAY" Foreground="#8E8E93" FontSize="11" FontWeight="SemiBold"/>
      </DockPanel>
      <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
        <TextBlock x:Name="Hours" Text="-" Foreground="White" FontSize="40" FontWeight="Normal"/>
        <TextBlock x:Name="HoursU" Text="h" Foreground="#8B91A0" FontSize="20" VerticalAlignment="Bottom" Margin="2,0,8,7"/>
        <TextBlock x:Name="Mins" Text="" Foreground="White" FontSize="40" FontWeight="Normal"/>
        <TextBlock x:Name="MinsU" Text="m" Foreground="#8B91A0" FontSize="20" VerticalAlignment="Bottom" Margin="2,0,0,7"/>
      </StackPanel>
      <TextBlock x:Name="Delta" Foreground="#8B91A0" FontSize="12" Margin="0,0,0,2"/>
      <Border CornerRadius="4" ClipToBounds="True" Margin="0,10,0,6" Height="8" Background="#2C2C2E">
        <Grid x:Name="CatBar"/>
      </Border>
      <WrapPanel x:Name="CatLegend"/>
      <StackPanel x:Name="AppList" Margin="0,8,0,0"/>
      <DockPanel Margin="0,10,0,0">
        <TextBlock x:Name="OpenBtn" DockPanel.Dock="Right" Text="Open Screen Time &#8250;" Foreground="#0A84FF" FontSize="12" Cursor="Hand"/>
        <TextBlock x:Name="Updated" Foreground="#5B6170" FontSize="11" VerticalAlignment="Center"/>
      </DockPanel>
    </StackPanel>
  </Border>
</Window>
'@
$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in 'CloseBtn','Hours','HoursU','Mins','MinsU','Delta','CatBar','CatLegend','AppList','OpenBtn','Updated') { $ui[$n] = $win.FindName($n) }

$CatColors = @{ 'Browser' = '#4C8BF5'; 'Games' = '#FB923C'; 'Utilities' = '#94A3B8'; 'Entertainment' = '#F43F5E'; 'Social' = '#F59E0B'
                'Productivity & AI' = '#22C55E'; 'Communication' = '#38BDF8'; 'Shopping' = '#E879F9'; 'News & Reading' = '#A3A3FF'
                'Jobs' = '#14B8A6'; 'Other' = '#64748B' }
function Brush($hex) { [Windows.Media.BrushConverter]::new().ConvertFromString($hex) }
$script:Rank = @{}
$RankColors = @('#0A84FF', '#5AC8FA', '#FF9F0A')
function CatBrush($c) { if ($script:Rank.ContainsKey($c) -and $script:Rank[$c] -lt 3) { Brush $RankColors[$script:Rank[$c]] } else { Brush '#636366' } }
function AppBrush($a) { Brush '#48484A' }
function Dur([double]$s) {
    $h = [math]::Floor($s / 3600); $m = [math]::Floor(($s % 3600) / 60)
    if ($h -gt 0) { "{0}h {1}m" -f $h, $m } elseif ($m -gt 0) { "{0}m" -f $m } elseif ($s -gt 0) { '<1m' } else { '0m' }
}
function Star([double]$v) { [Windows.GridLength]::new([math]::Max($v, 0.0001), [Windows.GridUnitType]::Star) }

$wc = New-Object System.Net.WebClient
$wc.Encoding = [System.Text.Encoding]::UTF8
$yesterday = @{ Date = ''; Total = $null }

function Start-Server {
    if ($pyw -and (Test-Path $pyw)) { Start-Process -FilePath $pyw -ArgumentList "`"$App\server.py`"", '--no-browser' -WindowStyle Hidden }
}

function Get-Day($date) { $wc.DownloadString("$Base/api/day?date=$date") | ConvertFrom-Json }

function Update-Widget {
    $today = (Get-Date).ToString('yyyy-MM-dd')
    try { $d = Get-Day $today }
    catch {
        $ui.Updated.Text = 'Starting Screen Time...'
        Start-Server
        return
    }
    $h = [math]::Floor($d.total / 3600); $m = [math]::Floor(($d.total % 3600) / 60)
    $ui.Hours.Text = "$h"; $ui.Mins.Text = "$m"

    $yd = (Get-Date).AddDays(-1).ToString('yyyy-MM-dd')
    if ($yesterday.Date -ne $yd) { try { $yesterday.Total = (Get-Day $yd).total; $yesterday.Date = $yd } catch { } }
    if ($yesterday.Total) {
        $ui.Delta.Text = if ($d.total -gt $yesterday.Total) { "Already {0} more than all of yesterday ({1})" -f (Dur ($d.total - $yesterday.Total)), (Dur $yesterday.Total) }
                         else { "Yesterday: {0} in total" -f (Dur $yesterday.Total) }
    } else { $ui.Delta.Text = '' }

    $script:Rank = @{}; $r = 0; foreach ($c in $d.categories) { $script:Rank[$c[0]] = $r; $r++ }
    # category bar + legend (top 3, like Screen Time)
    $ui.CatBar.Children.Clear(); $ui.CatBar.ColumnDefinitions.Clear(); $ui.CatLegend.Children.Clear()
    $i = 0
    foreach ($c in $d.categories) {
        $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = Star $c[1]; $ui.CatBar.ColumnDefinitions.Add($cd)
        $r = New-Object Windows.Controls.Border; $r.Background = CatBrush $c[0]; [Windows.Controls.Grid]::SetColumn($r, $i)
        [void]$ui.CatBar.Children.Add($r); $i++
    }
    foreach ($c in ($d.categories | Select-Object -First 3)) {
        $sp = New-Object Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'; $sp.Margin = '0,0,12,2'
        $dot = New-Object Windows.Shapes.Ellipse; $dot.Width = 7; $dot.Height = 7; $dot.Fill = CatBrush $c[0]; $dot.Margin = '0,0,5,0'; $dot.VerticalAlignment = 'Center'
        $t = New-Object Windows.Controls.TextBlock; $t.Text = "$($c[0]) $(Dur $c[1])"; $t.Foreground = Brush '#8E8E93'; $t.FontSize = 11
        [void]$sp.Children.Add($dot); [void]$sp.Children.Add($t); [void]$ui.CatLegend.Children.Add($sp)
    }

    # top apps
    $ui.AppList.Children.Clear()
    $apps = @($d.apps | Select-Object -First ([int]$settings.Apps))
    $max = if ($apps.Count) { [math]::Max(1, $apps[0].seconds) } else { 1 }
    foreach ($a in $apps) {
        $g = New-Object Windows.Controls.Grid; $g.Margin = '0,5,0,5'
        foreach ($w in @([Windows.GridLength]::new(30), (Star 1), [Windows.GridLength]::new(60))) {
            $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = $w; $g.ColumnDefinitions.Add($cd)
        }
        $icoBox = New-Object Windows.Controls.Grid; $icoBox.Width = 22; $icoBox.Height = 22; $icoBox.HorizontalAlignment = 'Left'
        $letter = New-Object Windows.Controls.TextBlock; $letter.Text = $a.name.Substring(0, 1).ToUpper(); $letter.Foreground = Brush '#8E8E93'
        $letter.HorizontalAlignment = 'Center'; $letter.VerticalAlignment = 'Center'; $letter.FontWeight = 'Bold'
        [void]$icoBox.Children.Add($letter)
        try {
            $bmp = New-Object Windows.Media.Imaging.BitmapImage
            $bmp.BeginInit(); $bmp.UriSource = [Uri]("$Base/api/appicon?proc=" + [Uri]::EscapeDataString($a.proc)); $bmp.EndInit()
            $img = New-Object Windows.Controls.Image; $img.Source = $bmp; $img.Width = 20; $img.Height = 20
            [void]$icoBox.Children.Add($img)
        } catch { }
        [Windows.Controls.Grid]::SetColumn($icoBox, 0); [void]$g.Children.Add($icoBox)

        $mid = New-Object Windows.Controls.StackPanel; $mid.VerticalAlignment = 'Center'
        $nm = New-Object Windows.Controls.TextBlock; $nm.Text = $a.name; $nm.Foreground = Brush '#EEF0F4'; $nm.FontSize = 13; $nm.TextTrimming = 'CharacterEllipsis'
        $barG = New-Object Windows.Controls.Grid; $barG.Height = 4; $barG.Margin = '0,4,6,0'
        $c1 = New-Object Windows.Controls.ColumnDefinition; $c1.Width = Star ($a.seconds / $max)
        $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = Star (1 - $a.seconds / $max)
        $barG.ColumnDefinitions.Add($c1); $barG.ColumnDefinitions.Add($c2)
        $bar = New-Object Windows.Controls.Border; $bar.CornerRadius = 2; $bar.Background = AppBrush $a
        [void]$barG.Children.Add($bar)
        [void]$mid.Children.Add($nm); [void]$mid.Children.Add($barG)
        [Windows.Controls.Grid]::SetColumn($mid, 1); [void]$g.Children.Add($mid)

        $tm = New-Object Windows.Controls.TextBlock; $tm.Text = Dur $a.seconds; $tm.Foreground = Brush '#8E8E93'; $tm.FontSize = 12
        $tm.HorizontalAlignment = 'Right'; $tm.VerticalAlignment = 'Center'
        [Windows.Controls.Grid]::SetColumn($tm, 2); [void]$g.Children.Add($tm)
        [void]$ui.AppList.Children.Add($g)
    }
    if (-not $apps.Count) {
        $t = New-Object Windows.Controls.TextBlock; $t.Text = 'No screen time yet today.'; $t.Foreground = Brush '#636366'
        [void]$ui.AppList.Children.Add($t)
    }
    $ui.Updated.Text = 'Updated ' + (Get-Date).ToString('h:mm tt')
}

function Open-Dashboard { if ($pyw) { Start-Process -FilePath $pyw -ArgumentList "`"$App\server.py`"" } }

# --- startup shortcut toggle
$StartupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Screen Time Widget.lnk'
function Set-Startup([bool]$on) {
    if ($on) {
        $ws = New-Object -ComObject WScript.Shell
        $l = $ws.CreateShortcut($StartupLnk)
        $l.TargetPath = "$env:SystemRoot\System32\conhost.exe"
        $l.Arguments = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$App\widget.ps1`""
        $l.IconLocation = "$App\screentime.ico,0"; $l.WorkingDirectory = $App; $l.Save()
    } elseif (Test-Path $StartupLnk) { Remove-Item $StartupLnk }
}

# --- context menu
$menu = New-Object Windows.Controls.ContextMenu
function Add-Item($text, $action, [bool]$checkable = $false, [bool]$checked = $false) {
    $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $text; $mi.IsCheckable = $checkable; $mi.IsChecked = $checked
    $mi.Add_Click($action); [void]$menu.Items.Add($mi); $mi
}
[void](Add-Item 'Open Screen Time' { Open-Dashboard })
[void](Add-Item 'Refresh now' { Update-Widget })
[void]$menu.Items.Add((New-Object Windows.Controls.Separator))
[void](Add-Item 'Always on top' { $win.Topmost = $this.IsChecked; $settings.Topmost = $this.IsChecked; Save-Settings } $true ([bool]$settings.Topmost))
[void](Add-Item 'Start with Windows' { Set-Startup $this.IsChecked } $true (Test-Path $StartupLnk))
[void](Add-Item 'Show 3 apps' { $settings.Apps = 3; Save-Settings; Update-Widget })
[void](Add-Item 'Show 5 apps' { $settings.Apps = 5; Save-Settings; Update-Widget })
[void](Add-Item 'Show 8 apps' { $settings.Apps = 8; Save-Settings; Update-Widget })
[void]$menu.Items.Add((New-Object Windows.Controls.Separator))
[void](Add-Item 'Close widget' { $win.Close() })
$win.ContextMenu = $menu

# --- window behaviour
$win.Topmost = [bool]$settings.Topmost
if ($settings.Left -ge 0 -and $settings.Top -ge 0 -and
    $settings.Left -lt [Windows.SystemParameters]::VirtualScreenWidth - 50 -and $settings.Top -lt [Windows.SystemParameters]::VirtualScreenHeight - 50) {
    $win.WindowStartupLocation = 'Manual'; $win.Left = $settings.Left; $win.Top = $settings.Top
} else {
    $win.WindowStartupLocation = 'Manual'
    $win.Left = [Windows.SystemParameters]::WorkArea.Right - 324; $win.Top = [Windows.SystemParameters]::WorkArea.Top + 24
}
$win.Add_MouseLeftButtonDown({ if ($_.OriginalSource -ne $ui.OpenBtn -and $_.OriginalSource -ne $ui.CloseBtn) { try { $win.DragMove() } catch { } } })
$win.Add_LocationChanged({ $settings.Left = [int]$win.Left; $settings.Top = [int]$win.Top })
$win.Add_Closing({ Save-Settings })
$ui.CloseBtn.Add_MouseLeftButtonUp({ $win.Close() })
$ui.OpenBtn.Add_MouseLeftButtonUp({ Open-Dashboard })

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(60)
$timer.Add_Tick({ Update-Widget })
if ($Snapshot) {
    $win.Add_ContentRendered({
        Update-Widget; $win.UpdateLayout()
        $win.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Background)
        Start-Sleep -Milliseconds 800
        $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$win.ActualWidth * 2), ([int]$win.ActualHeight * 2), 192, 192, ([Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($win.Content)
        $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder; $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [IO.File]::Create($Snapshot); $enc.Save($fs); $fs.Close(); $win.Close()
    })
    $win.Left = -2000; [void]$win.ShowDialog(); exit
}
$win.Add_Loaded({
    Update-Widget
    if ($ui.Updated.Text -like 'Starting*') { $timer.Interval = [TimeSpan]::FromSeconds(4) }
    $timer.Start()
})
$timer.Add_Tick({ if ($timer.Interval.TotalSeconds -lt 60 -and $ui.Updated.Text -like 'Updated*') { $timer.Interval = [TimeSpan]::FromSeconds(60) } })
[void]$win.ShowDialog()
