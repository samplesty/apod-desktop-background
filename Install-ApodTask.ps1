#Requires -Version 7.0
<#
.SYNOPSIS
    Installs (or updates) the Windows Scheduled Task that updates the desktop background daily with NASA APOD.

.DESCRIPTION
    Registers a PowerShell 7 (pwsh) Windows Scheduled Task for the current interactive user that runs
    Update-ApodWallpaper.ps1 daily at the specified time (and catches up automatically after sleep/power-off
    when network connectivity is available). By default, also runs an immediate initial update so your
    wallpaper is refreshed right away.

.PARAMETER TaskName
    Name of the Windows Scheduled Task. Defaults to 'Update-ApodWallpaper'.

.PARAMETER DailyTime
    Daily local time to run the update (24-hour HH:mm or standard time string). Defaults to '09:00'.

.PARAMETER FitStyle
    Wallpaper fit style passed to Update-ApodWallpaper.ps1. Defaults to 'Fill'.

.PARAMETER OutputDirectory
    Directory where downloaded APOD images, state metadata, and logs are stored.
    Defaults to "$env:LOCALAPPDATA\ApodDesktopBackground".

.PARAMETER KeepDays
    Number of days to retain cached APOD images (0 to keep all). Defaults to 30.

.PARAMETER FallbackToLatestImage
    Pass -FallbackToLatestImage to Update-ApodWallpaper.ps1 so video days fall back to the latest photo.

.PARAMETER SkipInitialRun
    Register the scheduled task without immediately running Update-ApodWallpaper.ps1.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'Update-ApodWallpaper',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$DailyTime = '09:00',

    [Parameter()]
    [ValidateSet('Fill', 'Fit', 'Stretch', 'Tile', 'Center', 'Span', 'KeepCurrent')]
    [string]$FitStyle = 'Fill',

    [Parameter()]
    [string]$OutputDirectory = (Join-Path $env:LOCALAPPDATA 'ApodDesktopBackground'),

    [Parameter()]
    [ValidateRange(0, 3650)]
    [int]$KeepDays = 30,

    [Parameter()]
    [switch]$FallbackToLatestImage,

    [Parameter()]
    [switch]$SkipInitialRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path $PSScriptRoot 'Update-ApodWallpaper.ps1'
if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "Cannot find updater script at '$scriptPath'."
}

function Resolve-PwshExecutable {
    # Prefer native 64-bit PowerShell 7 if installed, falling back to the current pwsh executable
    $candidates = @()
    if ($env:ProgramW6432) {
        $candidates += (Join-Path $env:ProgramW6432 'PowerShell\7\pwsh.exe')
    }
    if ($env:ProgramFiles) {
        $candidates += (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')
    }
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.Source) {
        $candidates += $cmd.Source
    }
    $candidates += (Get-Process -Id $PID).MainModule.FileName

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    throw 'Unable to locate pwsh.exe (PowerShell 7).'
}

$parsedTime = [datetime]::MinValue
if (-not [datetime]::TryParse($DailyTime, [ref]$parsedTime)) {
    throw "Invalid -DailyTime '$DailyTime'. Provide a valid time such as '09:00' or '8:30AM'."
}

$pwshExe = Resolve-PwshExecutable
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

$argParts = @(
    '-NoProfile'
    '-NonInteractive'
    '-WindowStyle', 'Hidden'
    '-ExecutionPolicy', 'Bypass'
    '-File', "`"$scriptPath`""
    '-FitStyle', $FitStyle
    '-OutputDirectory', "`"$OutputDirectory`""
    '-KeepDays', $KeepDays
)
if ($FallbackToLatestImage) {
    $argParts += '-FallbackToLatestImage'
}
$argumentString = $argParts -join ' '

$action = New-ScheduledTaskAction -Execute $pwshExe -Argument $argumentString -WorkingDirectory $PSScriptRoot
$dailyTrigger = New-ScheduledTaskTrigger -Daily -At $parsedTime

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RunOnlyIfNetworkAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 15)

$principal = New-ScheduledTaskPrincipal `
    -UserId $currentUser `
    -LogonType Interactive `
    -RunLevel Limited

$description = 'Updates the Windows Desktop Background daily with the NASA Astronomy Picture of the Day (https://science.nasa.gov/apod/).'

if ($PSCmdlet.ShouldProcess("Scheduled Task '$TaskName' for $currentUser", "Register daily task at $($parsedTime.ToString('HH:mm')) using $pwshExe")) {
    $triggers = @($dailyTrigger)

    # Attempt to include an AtLogOn trigger if permitted (elevated session); fall back cleanly to Daily + StartWhenAvailable when unelevated.
    $registeredTask = $null
    try {
        $logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
        $registeredTask = Register-ScheduledTask `
            -TaskName $TaskName `
            -Action $action `
            -Trigger @($dailyTrigger, $logonTrigger) `
            -Settings $settings `
            -Principal $principal `
            -Description $description `
            -Force `
            -ErrorAction Stop
        Write-Host "Registered scheduled task '$TaskName' (Daily at $($parsedTime.ToString('HH:mm')) + AtLogOn)." -ForegroundColor Green
    }
    catch {
        if ($_.Exception.Message -match 'Access is denied|0x80070005') {
            $registeredTask = Register-ScheduledTask `
                -TaskName $TaskName `
                -Action $action `
                -Trigger $triggers `
                -Settings $settings `
                -Principal $principal `
                -Description $description `
                -Force
            Write-Host "Registered scheduled task '$TaskName' (Daily at $($parsedTime.ToString('HH:mm')), StartWhenAvailable enabled)." -ForegroundColor Green
        }
        else {
            throw
        }
    }

    Write-Host "  Executable : $pwshExe"
    Write-Host "  Script     : $scriptPath"
    Write-Host "  Data Dir   : $OutputDirectory"
    Write-Host "  Fit Style  : $FitStyle"

    if (-not $SkipInitialRun) {
        Write-Host "`nRunning initial APOD wallpaper update..." -ForegroundColor Cyan
        $invokeParams = @{
            FitStyle        = $FitStyle
            OutputDirectory = $OutputDirectory
            KeepDays        = $KeepDays
        }
        if ($FallbackToLatestImage) {
            $invokeParams['FallbackToLatestImage'] = $true
        }
        & $scriptPath @invokeParams
    }

    return $registeredTask
}
