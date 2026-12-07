#Requires -Version 7.0
<#
.SYNOPSIS
    Unregisters the NASA APOD Windows Scheduled Task and optionally removes cached images and logs.

.PARAMETER TaskName
    Name of the Windows Scheduled Task to remove. Defaults to 'Update-ApodWallpaper'.

.PARAMETER OutputDirectory
    Directory where downloaded APOD images, state metadata, and logs are stored.
    Defaults to "$env:LOCALAPPDATA\ApodDesktopBackground".

.PARAMETER RemoveData
    Also delete the OutputDirectory containing cached APOD images, state JSON, and logs.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'Update-ApodWallpaper',

    [Parameter()]
    [string]$OutputDirectory = (Join-Path $env:LOCALAPPDATA 'ApodDesktopBackground'),

    [Parameter()]
    [switch]$RemoveData
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -ne $existingTask) {
    if ($PSCmdlet.ShouldProcess("Scheduled Task '$TaskName'", 'Unregister scheduled task')) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "Unregistered scheduled task '$TaskName'." -ForegroundColor Green
    }
}
else {
    Write-Host "Scheduled task '$TaskName' is not currently registered." -ForegroundColor Yellow
}

if ($RemoveData -and (Test-Path -LiteralPath $OutputDirectory)) {
    if ($PSCmdlet.ShouldProcess($OutputDirectory, 'Remove cached APOD images and logs')) {
        Remove-Item -LiteralPath $OutputDirectory -Recurse -Force
        Write-Host "Removed cached APOD data directory '$OutputDirectory'." -ForegroundColor Green
    }
}
