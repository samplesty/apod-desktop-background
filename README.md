# APOD Desktop Background

Updates your **Windows** or **macOS** Desktop Background daily with the [NASA Astronomy Picture of the Day (APOD)](https://science.nasa.gov/apod/) using PowerShell 7 (`pwsh`).

## Features

- **Cross-Platform Shared Core (`Windows` & `macOS`)**: One shared updater and installer powered by thin OS modules under `platforms/`.
- **Full-Resolution NASA APOD Photos**: Resolves the uncompressed original image from `science.nasa.gov/apod` (via the official APOD Basic feed and article page, with automatic fallback across asset endpoints).
- **Multi-Monitor & Virtual Desktop Support**:
  - **Windows 10/11**: Updates all connected monitors via the Shell `IDesktopWallpaper` COM API (with `SystemParametersInfo` fallback), has Explorer itself apply the image to every Windows 11 virtual desktop so switching desktops cannot bring back the previous photo (Windows 11 24H2 and later; on older builds the updater falls back to writing the Virtual Desktop registry overrides), and updates `Custom.theme` so theme reloads / cloud theme sync never revert your wallpaper.
  - **macOS**: Updates all connected displays via AppKit `NSWorkspace` (`osascript -l JavaScript`)—requires no Xcode tools and triggers no macOS TCC permission popups.
- **Random Archive Fallback on Video Days**: When NASA features a video or interactive embed instead of a photo, automatically draws a random high-resolution APOD photograph from NASA's archive (or use `-FallbackToLatestImage` to pick the most recent feed photo instead).
- **"Read About This Picture" Desktop Shortcut**: Automatically creates and updates a `NASA APOD` web shortcut on your Desktop (`.url` on Windows, `.webloc` on macOS) pointing directly to the active wallpaper's NASA APOD article page—including on random or archive fallback days (opt out anytime with `-NoDesktopShortcut`).
- **Native Per-User Scheduling (No Admin / `sudo` Required)**:
  - **Windows**: Per-user Task Scheduler job (`Daily` + `AtLogOn` + `StartWhenAvailable` catch-up + automatic network retries).
  - **macOS**: Per-user `launchd` LaunchAgent (`~/Library/LaunchAgents/com.apod.desktop-background.plist`) with `StartCalendarInterval` (catches up on wake from sleep) and `RunAtLoad` (runs at login).
- **Self-Maintaining Local Cache**: Stores downloaded photos, `current-apod.json` metadata, and `apod.log` locally and prunes images older than 30 days by default.

## Prerequisites

- **PowerShell 7+ (`pwsh`)**
  - **Windows 10 / 11**: `winget install --id Microsoft.PowerShell`
  - **macOS**: `brew install --cask powershell`

## Quick Start

From `pwsh` in this repository (on either Windows or macOS):

```powershell
# Register the daily scheduled job (default 06:00 local time, Fill fit style) and update wallpaper now
./Install-ApodTask.ps1
```

> **macOS Tip (Multiple Spaces)**: In **System Settings → Wallpaper**, keep **Show on all Spaces** enabled so every Desktop Space updates together automatically. If you want to preview what the installer will register before running it, pass `-WhatIf`:
> ```powershell
> pwsh -File ./Install-ApodTask.ps1 -WhatIf
> ```

### Installer Options

```powershell
# Custom daily schedule, Fit wallpaper mode, and fallback to latest photo on video days
./Install-ApodTask.ps1 -DailyTime '08:00' -FitStyle Fit -FallbackToLatestImage

# Register the schedule without immediately changing your current wallpaper
./Install-ApodTask.ps1 -SkipInitialRun
```

| Parameter | Default | Description |
| --- | --- | --- |
| `-TaskName` | `Update-ApodWallpaper` | Windows Scheduled Task name (maps to `com.apod.desktop-background` on macOS) |
| `-DailyTime` | `06:00` | Daily local run time |
| `-FitStyle` | `Fill` | `Fill`, `Fit`, `Stretch`, `Tile`, `Center`, `Span`, or `KeepCurrent` |
| `-OutputDirectory` | OS default (see below) | Directory for images, state JSON, and logs |
| `-KeepDays` | `30` | Days to retain downloaded images (`0` keeps all) |
| `-FallbackToLatestImage` | `$false` | On video days, fall back to the most recent feed photo instead of a random archive photo |
| `-NoDesktopShortcut` | `$false` | Do not create or update the `NASA APOD` article shortcut on the Desktop (removes any existing shortcut) |
| `-SkipInitialRun` | `$false` | Skip running the updater immediately after registering the schedule |

## Manual Usage

You can invoke the updater directly at any time:

```powershell
# Update desktop wallpaper now (skips download if today's APOD is already active on all displays)
./Update-ApodWallpaper.ps1

# Force re-download and re-apply (or roll a fresh random APOD on a video day)
./Update-ApodWallpaper.ps1 -Force

# Pick and apply a random APOD photo from NASA's archive at any time
./Update-ApodWallpaper.ps1 -Random

# Update wallpaper without creating or updating the Desktop shortcut
./Update-ApodWallpaper.ps1 -NoDesktopShortcut

# Preview what would happen without modifying your wallpaper
./Update-ApodWallpaper.ps1 -WhatIf
```

## Uninstall

```powershell
# Unregister the Scheduled Task / macOS LaunchAgent and remove the Desktop shortcut (keeps downloaded photos)
./Uninstall-ApodTask.ps1

# Unregister and delete cached photos/logs
./Uninstall-ApodTask.ps1 -RemoveData
```

## Where Files Live

| Item | Windows | macOS |
| --- | --- | --- |
| **Schedule** | Task Scheduler `\Update-ApodWallpaper` | `~/Library/LaunchAgents/com.apod.desktop-background.plist` |
| **Desktop Shortcut** | `Desktop\NASA APOD.url` | `~/Desktop/NASA APOD.webloc` |
| **Images** | `%LOCALAPPDATA%\ApodDesktopBackground\images\` | `~/Library/Application Support/ApodDesktopBackground/images/` |
| **State JSON** | `%LOCALAPPDATA%\ApodDesktopBackground\current-apod.json` | `~/Library/Application Support/ApodDesktopBackground/current-apod.json` |
| **Log** | `%LOCALAPPDATA%\ApodDesktopBackground\apod.log` | `~/Library/Application Support/ApodDesktopBackground/apod.log` |
