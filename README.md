# Screen Time for Windows

**Phone-style Screen Time / Digital Wellbeing for your Windows PC.** See how long you spend in every app, and on every website in Chrome and Brave, with a dashboard and a desktop widget. Everything stays on your computer.

<p align="center">
  <img src="docs/day.png" width="38%" alt="Day view: total, week chart, hourly chart by category, most used apps">
  <img src="docs/week.png" width="38%" alt="Week view: daily average, week chart by category, most used apps">
  <img src="docs/widget.png" width="22%" alt="Desktop widget">
</p>
<p align="center"><sub>Screenshots use demo data.</sub></p>

- ⏱ **Every app**: time per app, how often you opened it, and which windows/files you used
- 🌐 **Every website** in Chrome & Brave (all profiles): time per site and per page, with favicons
- 📊 **Day & Week views**: hourly chart, categories (Productivity, Entertainment, Social…), first/last use, sessions, longest session, site switches, week-over-week change
- 🧩 **Desktop widget**: today's total, categories and top apps at a glance; drag anywhere, optional always-on-top, starts with Windows
- 🔊 Counts YouTube / Netflix / Spotify playing in the background; stops counting after 10 min idle
- 🔒 **Private**: no account, no cloud, no telemetry. Data lives in `%LOCALAPPDATA%\ScreenTime`

## Install

**Option 1: one line** (open PowerShell and paste):

```powershell
irm https://raw.githubusercontent.com/krishnachitanyapidugu-sys/windows-screen-time/main/install.ps1 | iex
```

**Option 2: download**: grab `ScreenTime.zip` from the [latest release](https://github.com/krishnachitanyapidugu-sys/windows-screen-time/releases/latest), unzip it, and double-click **`Install Screen Time.cmd`**.

Then open **Screen Time** (dashboard) or **Screen Time Widget** from the Start Menu.

**Requirements:** Windows 10/11 and Python 3.8+ (the installer offers to install Python via `winget` if it's missing). No admin rights needed.

## How it works

| Piece | What it does |
| --- | --- |
| `tracker.ps1` | Runs hidden at sign-in (Task Scheduler). Every 5 s it records the app/window you're using to `activity.tsv`. Idle > 10 min stops counting unless the app is playing sound. |
| `server.py` | Small local server on `127.0.0.1:8765` (this PC only). Turns the log into reports, names websites using your browser history, and opens the dashboard in its own app window. |
| `dashboard.html` | The Day/Week dashboard. |
| `widget.ps1` | The WPF desktop widget. Right-click it for options. |
| `install.ps1` / `uninstall.ps1` | Per-user install to `%LOCALAPPDATA%\Programs\ScreenTime`, Start Menu/desktop shortcuts, and an entry in **Settings › Apps** for uninstalling. |

Days before you installed are estimated from Chrome/Brave history (browsers only); from install onwards everything is tracked live.

## Uninstall

**Settings › Apps › Installed apps › Screen Time › Uninstall.** You'll be asked whether to keep your usage history.

## Notes

- Why not a signed `.exe`? Windows Smart App Control blocks unsigned executables, so this ships as scripts that you can read before running.
- Edge or Chrome is used to show the dashboard in an app window (no tabs or address bar); without them it opens in your default browser.
- Building the release zip: `.\build.ps1` → `dist\ScreenTime.zip`.

## License

MIT
