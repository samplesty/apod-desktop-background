#Requires -Version 7.0
<#
.SYNOPSIS
    Unregisters the NASA APOD scheduled job (Windows Scheduled Task or macOS LaunchAgent), removes the desktop shortcut, and optionally removes cached data.

.PARAMETER TaskName
    Task identifier to remove. Defaults to 'Update-ApodWallpaper' (mapped to 'com.apod.desktop-background' on macOS).

.PARAMETER OutputDirectory
    Directory where downloaded APOD images, state metadata, and logs are stored.
    Defaults to:
    - Windows: "$env:LOCALAPPDATA\ApodDesktopBackground"
    - macOS:   "~/Library/Application Support/ApodDesktopBackground"

.PARAMETER RemoveData
    Also delete the OutputDirectory containing cached APOD images, state JSON, and logs.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$TaskName = 'Update-ApodWallpaper',

    [Parameter()]
    [string]$OutputDirectory = '',

    [Parameter()]
    [switch]$RemoveData
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'platforms/Platform.ps1')

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Get-PlatformDefaultOutputDirectory
}

Unregister-PlatformScheduledTask -TaskName $TaskName -WhatIf:$WhatIfPreference
Remove-PlatformDesktopShortcut -WhatIf:$WhatIfPreference

if ($RemoveData -and (Test-Path -LiteralPath $OutputDirectory)) {
    if ($PSCmdlet.ShouldProcess($OutputDirectory, 'Remove cached APOD images and logs')) {
        Remove-Item -LiteralPath $OutputDirectory -Recurse -Force
        Write-Host "Removed cached APOD data directory '$OutputDirectory'." -ForegroundColor Green
    }
}
