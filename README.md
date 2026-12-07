# APOD Desktop Background

Updates your Windows Desktop Background daily with the [NASA Astronomy Picture of the Day (APOD)](https://science.nasa.gov/apod/) using PowerShell 7 (`pwsh`) and Windows Task Scheduler.

## Features

- **Full-Resolution NASA APOD Photos**: Resolves the uncompressed original image from `science.nasa.gov/apod` (via the official APOD Basic feed and article page, with automatic fallback across asset endpoints).
- **Graceful Video-Day Handling**: Detects days when APOD features a video or interactive embed instead of a photo—preserving your existing high-resolution wallpaper (or optionally falling back to the most recent photo).
- **PowerShell 7 Scheduled Task**: Registers an interactive per-user scheduled task (no administrator elevation required) with battery support, network-availability gating, automatic catch-up (`StartWhenAvailable`) if your PC was asleep or off, and automatic retries.
- **Self-Maintaining Local Cache**: Stores downloaded photos, `current-apod.json` metadata, and `apod.log` under `%LOCALAPPDATA%\ApodDesktopBackground` and prunes images older than 30 days by default.

## Prerequisites

- Windows 10 or Windows 11
- PowerShell 7+ (`pwsh`)

## Quick Start

From a `pwsh` terminal in this repository:

```powershell
# Register the daily scheduled task (default 09:00 local time, Fill fit style) and update wallpaper now
.\Install-ApodTask.ps1
```

### Installer Options

```powershell
# Custom daily schedule, Fit wallpaper mode, and fallback to latest photo on video days
.\Install-ApodTask.ps1 -DailyTime '08:00' -FitStyle Fit -FallbackToLatestImage

# Register the task without immediately changing your current wallpaper
.\Install-ApodTask.ps1 -SkipInitialRun
```

| Parameter | Default | Description |
| --- | --- | --- |
| `-TaskName` | `Update-ApodWallpaper` | Name of the Windows Scheduled Task |
| `-DailyTime` | `09:00` | Daily local run time |
| `-FitStyle` | `Fill` | `Fill`, `Fit`, `Stretch`, `Tile`, `Center`, `Span`, or `KeepCurrent` |
| `-OutputDirectory` | `$env:LOCALAPPDATA\ApodDesktopBackground` | Directory for images, state JSON, and logs |
| `-KeepDays` | `30` | Days to retain downloaded images (`0` keeps all) |
| `-FallbackToLatestImage` | `$false` | On video days, fall back to the most recent photo APOD |
| `-SkipInitialRun` | `$false` | Skip running the updater immediately after registering the task |

## Manual Usage

You can invoke the updater directly at any time:

```powershell
# Update desktop wallpaper now (skips download if today's APOD is already active)
.\Update-ApodWallpaper.ps1

# Force re-download and re-apply
.\Update-ApodWallpaper.ps1 -Force

# Preview what would happen without modifying your wallpaper
.\Update-ApodWallpaper.ps1 -WhatIf
```

## Uninstall

```powershell
# Unregister the scheduled task (keeps downloaded photos)
.\Uninstall-ApodTask.ps1

# Unregister the scheduled task and delete cached photos/logs
.\Uninstall-ApodTask.ps1 -RemoveData
```

## Logs & Cached Images

By default, files are stored in `%LOCALAPPDATA%\ApodDesktopBackground`:

- `images\` — Downloaded APOD photos (`YYYY-MM-DD_<title>.jpg`)
- `current-apod.json` — Metadata for the currently applied APOD wallpaper
- `apod.log` — Timestamped execution log
