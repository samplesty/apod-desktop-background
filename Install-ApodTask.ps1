#Requires -Version 7.0
<#
.SYNOPSIS
    Installs (or updates) the daily NASA APOD background scheduled job on Windows or macOS.

.DESCRIPTION
    Registers a PowerShell 7 (pwsh) background schedule for the current user:
    - Windows: Registers a Windows Scheduled Task (Daily + AtLogOn + StartWhenAvailable).
    - macOS:   Registers a user LaunchAgent in ~/Library/LaunchAgents (StartCalendarInterval + RunAtLoad).

    By default, also runs an immediate initial update so your desktop wallpaper is refreshed right away.

.PARAMETER TaskName
    Task identifier. Defaults to 'Update-ApodWallpaper' (mapped to 'com.apod.desktop-background' on macOS).

.PARAMETER DailyTime
    Daily local time to run the update (24-hour HH:mm or standard time string). Defaults to '06:00'.

.PARAMETER FitStyle
    Wallpaper fit style passed to Update-ApodWallpaper.ps1. Defaults to 'Fill'.

.PARAMETER OutputDirectory
    Directory where downloaded APOD images, state metadata, and logs are stored.
    Defaults to:
    - Windows: "$env:LOCALAPPDATA\ApodDesktopBackground"
    - macOS:   "~/Library/Application Support/ApodDesktopBackground"

.PARAMETER KeepDays
    Number of days to retain cached APOD images (0 to keep all). Defaults to 30.

.PARAMETER FallbackToLatestImage
    Pass -FallbackToLatestImage to Update-ApodWallpaper.ps1 so video days fall back to the latest photo.

.PARAMETER NoDesktopShortcut
    Pass -NoDesktopShortcut to Update-ApodWallpaper.ps1 so no "NASA APOD" shortcut is created on the Desktop (and remove any existing shortcut).

.PARAMETER SkipInitialRun
    Register the scheduled task / LaunchAgent without immediately running Update-ApodWallpaper.ps1.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'Update-ApodWallpaper',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$DailyTime = '06:00',

    [Parameter()]
    [ValidateSet('Fill', 'Fit', 'Stretch', 'Tile', 'Center', 'Span', 'KeepCurrent')]
    [string]$FitStyle = 'Fill',

    [Parameter()]
    [string]$OutputDirectory = '',

    [Parameter()]
    [ValidateRange(0, 3650)]
    [int]$KeepDays = 30,

    [Parameter()]
    [switch]$FallbackToLatestImage,

    [Parameter()]
    [switch]$NoDesktopShortcut,

    [Parameter()]
    [switch]$SkipInitialRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'platforms/Platform.ps1')

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Get-PlatformDefaultOutputDirectory
}

$scriptPath = Join-Path $PSScriptRoot 'Update-ApodWallpaper.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "Cannot find updater script at '$scriptPath'."
}

$parsedTime = [datetime]::MinValue
if (-not [datetime]::TryParse($DailyTime, [ref]$parsedTime)) {
    throw "Invalid -DailyTime '$DailyTime'. Provide a valid time such as '09:00' or '8:30AM'."
}

$registered = Register-PlatformScheduledTask `
    -TaskName $TaskName `
    -ScheduledTime $parsedTime `
    -ScriptPath $scriptPath `
    -WorkingDirectory $PSScriptRoot `
    -FitStyle $FitStyle `
    -OutputDirectory $OutputDirectory `
    -KeepDays $KeepDays `
    -FallbackToLatestImage $FallbackToLatestImage.IsPresent `
    -NoDesktopShortcut $NoDesktopShortcut.IsPresent `
    -WhatIf:$WhatIfPreference

if ($NoDesktopShortcut) {
    Remove-PlatformDesktopShortcut -WhatIf:$WhatIfPreference
}

if (-not $SkipInitialRun -and -not $WhatIfPreference) {
    Write-Host "`nRunning initial APOD wallpaper update..." -ForegroundColor Cyan
    $invokeParams = @{
        FitStyle        = $FitStyle
        OutputDirectory = $OutputDirectory
        KeepDays        = $KeepDays
    }
    if ($FallbackToLatestImage) {
        $invokeParams['FallbackToLatestImage'] = $true
    }
    if ($NoDesktopShortcut) {
        $invokeParams['NoDesktopShortcut'] = $true
    }
    & $scriptPath @invokeParams
}

return $registered
