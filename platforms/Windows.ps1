#Requires -Version 7.0
<#
.SYNOPSIS
    Windows platform implementation for APOD Desktop Background (IDesktopWallpaper COM, Virtual Desktops, Task Scheduler).
#>

Set-StrictMode -Version Latest

function Get-PlatformName {
    return 'Windows'
}

function Get-PlatformDefaultOutputDirectory {
    return (Join-Path $env:LOCALAPPDATA 'ApodDesktopBackground')
}

function Get-PlatformUserAgent {
    return 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) ApodDesktopBackground/1.0 (+https://science.nasa.gov/apod/)'
}

function Resolve-PlatformPwshExecutable {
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

function Convert-PlatformGifToPng {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestinationPath
    )

    Add-Type -AssemblyName System.Drawing
    $bmp = [System.Drawing.Image]::FromFile($SourcePath)
    try {
        $bmp.Save($DestinationPath, [System.Drawing.Imaging.ImageFormat]::Png)
    }
    finally {
        $bmp.Dispose()
    }
}

function Initialize-WallpaperInterop {
    if ('ApodNative.WallpaperSetter' -as [type]) {
        return
    }

    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ApodNative {
    public enum DesktopWallpaperPosition {
        Center = 0,
        Tile = 1,
        Stretch = 2,
        Fit = 3,
        Fill = 4,
        Span = 5
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [ComImport]
    [Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IDesktopWallpaper {
        [PreserveSig]
        int SetWallpaper(
            [MarshalAs(UnmanagedType.LPWStr)] string monitorID,
            [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);

        [PreserveSig]
        int GetWallpaper(
            [MarshalAs(UnmanagedType.LPWStr)] string monitorID,
            [MarshalAs(UnmanagedType.LPWStr)] out string wallpaper);

        [PreserveSig]
        int GetMonitorDevicePathAt(
            uint monitorIndex,
            [MarshalAs(UnmanagedType.LPWStr)] out string monitorID);

        [PreserveSig]
        int GetMonitorDevicePathCount(out uint count);

        [PreserveSig]
        int GetMonitorRECT(
            [MarshalAs(UnmanagedType.LPWStr)] string monitorID,
            out RECT displayRect);

        [PreserveSig]
        int SetBackgroundColor(uint color);

        [PreserveSig]
        int GetBackgroundColor(out uint color);

        [PreserveSig]
        int SetPosition(DesktopWallpaperPosition position);

        [PreserveSig]
        int GetPosition(out DesktopWallpaperPosition position);
    }

    [ComImport]
    [Guid("C2CF3110-460E-4FC1-B9D0-8A1C0C9CC4BD")]
    public class DesktopWallpaperCom { }

    public static class WallpaperSetter {
        private static readonly Guid ClsidDesktopWallpaper = new Guid("C2CF3110-460E-4FC1-B9D0-8A1C0C9CC4BD");

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, string pvParam, uint fWinIni);

        public static bool AreAttachedMonitorsUsingWallpaperCom(string expectedPath) {
            Type comType = Type.GetTypeFromCLSID(ClsidDesktopWallpaper, throwOnError: true);
            object raw = Activator.CreateInstance(comType);
            try {
                IDesktopWallpaper dw = (IDesktopWallpaper)raw;
                uint monCount;
                if (dw.GetMonitorDevicePathCount(out monCount) < 0 || monCount == 0) {
                    string wall;
                    int hr = dw.GetWallpaper(null, out wall);
                    return (hr == 0 && string.Equals(wall, expectedPath, StringComparison.OrdinalIgnoreCase));
                }

                int attachedChecked = 0;
                for (uint i = 0; i < monCount; i++) {
                    string monId;
                    if (dw.GetMonitorDevicePathAt(i, out monId) == 0 && !string.IsNullOrEmpty(monId)) {
                        RECT rect;
                        if (dw.GetMonitorRECT(monId, out rect) == 0) {
                            attachedChecked++;
                            string monWall;
                            int hrMon = dw.GetWallpaper(monId, out monWall);
                            if (hrMon != 0 || string.IsNullOrEmpty(monWall) ||
                                !string.Equals(monWall, expectedPath, StringComparison.OrdinalIgnoreCase)) {
                                return false;
                            }
                        }
                    }
                }

                return (attachedChecked > 0);
            }
            finally {
                if (raw != null && Marshal.IsComObject(raw)) {
                    Marshal.ReleaseComObject(raw);
                }
            }
        }

        public static void SetWallpaperCom(string imagePath, bool updatePosition, DesktopWallpaperPosition position) {
            Type comType = Type.GetTypeFromCLSID(ClsidDesktopWallpaper, throwOnError: true);
            object raw = Activator.CreateInstance(comType);
            try {
                IDesktopWallpaper dw = (IDesktopWallpaper)raw;
                if (updatePosition) {
                    int hrPos = dw.SetPosition(position);
                    if (hrPos < 0) {
                        Marshal.ThrowExceptionForHR(hrPos);
                    }
                }

                int hrAll = dw.SetWallpaper(null, imagePath);
                bool anySucceeded = (hrAll >= 0);

                uint monCount;
                if (dw.GetMonitorDevicePathCount(out monCount) >= 0) {
                    for (uint i = 0; i < monCount; i++) {
                        string monId;
                        if (dw.GetMonitorDevicePathAt(i, out monId) == 0 && !string.IsNullOrEmpty(monId)) {
                            RECT rect;
                            if (dw.GetMonitorRECT(monId, out rect) == 0) {
                                int hrMon = dw.SetWallpaper(monId, imagePath);
                                if (hrMon >= 0) {
                                    anySucceeded = true;
                                }
                            }
                        }
                    }
                }

                if (!anySucceeded) {
                    Marshal.ThrowExceptionForHR(hrAll);
                }
            }
            finally {
                if (raw != null && Marshal.IsComObject(raw)) {
                    Marshal.ReleaseComObject(raw);
                }
            }
        }
    }
}
'@
}

function Get-TranscodedWallpaperSource {
    try {
        $props = Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name 'TranscodedImageCache' -ErrorAction SilentlyContinue
        if ($null -ne $props -and $props.TranscodedImageCache -is [byte[]] -and $props.TranscodedImageCache.Length -gt 24) {
            $bytes = [byte[]]$props.TranscodedImageCache
            $decoded = [System.Text.Encoding]::Unicode.GetString($bytes, 24, [Math]::Min($bytes.Length - 24, 520))
            return ($decoded -replace "`0.*$", '').Trim()
        }
    }
    catch {
        Write-Verbose "Could not read TranscodedImageCache: $($_.Exception.Message)"
    }
    return $null
}

function Test-PlatformWallpaperActive {
    param([Parameter(Mandatory)][string]$ExpectedPath)

    $normalizedExpected = [System.IO.Path]::GetFullPath($ExpectedPath)

    $transcodedSource = Get-TranscodedWallpaperSource
    if (-not [string]::IsNullOrWhiteSpace($transcodedSource)) {
        if (-not [string]::Equals($transcodedSource, $normalizedExpected, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    $vdDesktopsKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops\Desktops'
    if (Test-Path -LiteralPath $vdDesktopsKey) {
        foreach ($subKey in (Get-ChildItem -LiteralPath $vdDesktopsKey -ErrorAction SilentlyContinue)) {
            $vdProps = Get-ItemProperty -LiteralPath $subKey.PSPath -ErrorAction SilentlyContinue
            if ($null -ne $vdProps -and $vdProps.PSObject.Properties['Wallpaper']) {
                $vdWall = [string]$vdProps.Wallpaper
                if (-not [string]::IsNullOrWhiteSpace($vdWall) -and
                    -not [string]::Equals($vdWall, $normalizedExpected, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return $false
                }
            }
        }
    }

    try {
        Initialize-WallpaperInterop
        if (-not [ApodNative.WallpaperSetter]::AreAttachedMonitorsUsingWallpaperCom($normalizedExpected)) {
            return $false
        }
    }
    catch {
        Write-Verbose "IDesktopWallpaper active check unavailable: $($_.Exception.Message)"
    }

    return $true
}

function Sync-VirtualDesktopWallpapers {
    param([Parameter(Mandatory)][string]$ImagePath)

    $vdDesktopsKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops\Desktops'
    if (-not (Test-Path -LiteralPath $vdDesktopsKey)) {
        return
    }

    foreach ($subKey in (Get-ChildItem -LiteralPath $vdDesktopsKey -ErrorAction SilentlyContinue)) {
        try {
            $vdProps = Get-ItemProperty -LiteralPath $subKey.PSPath -ErrorAction SilentlyContinue
            if ($null -ne $vdProps -and $vdProps.PSObject.Properties['Wallpaper']) {
                Set-ItemProperty -LiteralPath $subKey.PSPath -Name 'Wallpaper' -Value $ImagePath
            }
        }
        catch {
            Write-Verbose "Could not update VirtualDesktop key '$($subKey.PSChildName)': $($_.Exception.Message)"
        }
    }
}

function Sync-WindowsThemeWallpaper {
    param(
        [Parameter(Mandatory)][string]$ImagePath,
        [Parameter(Mandatory)][string]$Style
    )

    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        return
    }

    $userThemesDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Themes'
    $candidateThemes = [System.Collections.Generic.List[string]]::new()
    $customThemePath = Join-Path $userThemesDir 'Custom.theme'
    $candidateThemes.Add($customThemePath)

    try {
        $themesReg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes' -Name 'CurrentTheme' -ErrorAction SilentlyContinue
        if ($null -ne $themesReg -and -not [string]::IsNullOrWhiteSpace($themesReg.CurrentTheme)) {
            $activeTheme = [System.IO.Path]::GetFullPath([System.Environment]::ExpandEnvironmentVariables($themesReg.CurrentTheme))
            $normalizedUserDir = [System.IO.Path]::GetFullPath($userThemesDir)
            if ($activeTheme.StartsWith($normalizedUserDir, [System.StringComparison]::OrdinalIgnoreCase) -and
                -not ($candidateThemes | Where-Object { [string]::Equals($_, $activeTheme, [System.StringComparison]::OrdinalIgnoreCase) })) {
                $candidateThemes.Add($activeTheme)
            }
        }
    }
    catch {
        Write-Verbose "Could not inspect CurrentTheme registry value: $($_.Exception.Message)"
    }

    $posIntMap = @{
        'Center'  = '0'
        'Tile'    = '1'
        'Stretch' = '2'
        'Fit'     = '3'
        'Fill'    = '4'
        'Span'    = '5'
    }
    $writeFileTime = ([datetime]::Now).ToFileTime().ToString()

    foreach ($themePath in $candidateThemes) {
        if (-not (Test-Path -LiteralPath $themePath)) {
            continue
        }

        try {
            # Use Latin1 (1:1 single-byte preserve) so Windows-1252 bytes like 0xA9 (©) are never corrupted
            $rawText = [System.IO.File]::ReadAllText($themePath, [System.Text.Encoding]::Latin1)
            $newline = if ($rawText.Contains("`r`n")) { "`r`n" } else { "`n" }
            $lines = $rawText -split '\r?\n'
            $outLines = [System.Collections.Generic.List[string]]::new()

            $inDesktopSection = $false
            $foundDesktopSection = $false
            $updatedWallpaper = $false
            $updatedWriteTime = $false
            $updatedPosition = ($Style -eq 'KeepCurrent')

            foreach ($line in $lines) {
                $trimmed = $line.Trim()
                if ($trimmed -match '^\[(.+)\]$') {
                    if ($inDesktopSection) {
                        if (-not $updatedWallpaper) { $outLines.Add("Wallpaper=$ImagePath") }
                        if (-not $updatedPosition)  { $outLines.Add("PicturePosition=$($posIntMap[$Style])") }
                        if (-not $updatedWriteTime) { $outLines.Add("WallpaperWriteTime=$writeFileTime") }
                    }
                    $inDesktopSection = [string]::Equals($Matches[1], 'Control Panel\Desktop', [System.StringComparison]::OrdinalIgnoreCase)
                    if ($inDesktopSection) {
                        $foundDesktopSection = $true
                    }
                    $outLines.Add($line)
                    continue
                }

                if ($inDesktopSection) {
                    if ($trimmed -match '^Wallpaper\s*=') {
                        $outLines.Add("Wallpaper=$ImagePath")
                        $updatedWallpaper = $true
                        continue
                    }
                    if ($trimmed -match '^WallpaperWriteTime\s*=') {
                        $outLines.Add("WallpaperWriteTime=$writeFileTime")
                        $updatedWriteTime = $true
                        continue
                    }
                    if ($Style -ne 'KeepCurrent' -and $trimmed -match '^PicturePosition\s*=') {
                        $outLines.Add("PicturePosition=$($posIntMap[$Style])")
                        $updatedPosition = $true
                        continue
                    }
                }

                $outLines.Add($line)
            }

            if ($inDesktopSection) {
                if (-not $updatedWallpaper) { $outLines.Add("Wallpaper=$ImagePath") }
                if (-not $updatedPosition)  { $outLines.Add("PicturePosition=$($posIntMap[$Style])") }
                if (-not $updatedWriteTime) { $outLines.Add("WallpaperWriteTime=$writeFileTime") }
            }

            if ($foundDesktopSection) {
                $newText = ($outLines -join $newline)
                [System.IO.File]::WriteAllText($themePath, $newText, [System.Text.Encoding]::Latin1)
            }
        }
        catch {
            Write-Verbose "Could not update Windows theme file '$themePath': $($_.Exception.Message)"
        }
    }
}

function Set-PlatformDesktopWallpaper {
    param(
        [Parameter(Mandatory)][string]$ImagePath,
        [Parameter(Mandatory)][string]$Style
    )

    $fullImagePath = [System.IO.Path]::GetFullPath($ImagePath)
    if (-not (Test-Path -LiteralPath $fullImagePath)) {
        throw "Wallpaper image path does not exist: '$fullImagePath'"
    }

    Initialize-WallpaperInterop

    # Ensure Windows background mode is set to Picture (0) rather than Solid Color (1) or Slideshow/Spotlight (2)
    $explorerWallpapersKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Wallpapers'
    if (Test-Path -LiteralPath $explorerWallpapersKey) {
        Set-ItemProperty -Path $explorerWallpapersKey -Name 'BackgroundType' -Value 0 -Type DWord -ErrorAction SilentlyContinue
    }

    $desktopKey = 'HKCU:\Control Panel\Desktop'
    if ($Style -ne 'KeepCurrent') {
        $styleMap = @{
            'Fill'    = @{ WallpaperStyle = '10'; TileWallpaper = '0' }
            'Fit'     = @{ WallpaperStyle = '6';  TileWallpaper = '0' }
            'Stretch' = @{ WallpaperStyle = '2';  TileWallpaper = '0' }
            'Tile'    = @{ WallpaperStyle = '0';  TileWallpaper = '1' }
            'Center'  = @{ WallpaperStyle = '0';  TileWallpaper = '0' }
            'Span'    = @{ WallpaperStyle = '22'; TileWallpaper = '0' }
        }
        $cfg = $styleMap[$Style]
        Set-ItemProperty -Path $desktopKey -Name 'WallpaperStyle' -Value $cfg.WallpaperStyle
        Set-ItemProperty -Path $desktopKey -Name 'TileWallpaper'  -Value $cfg.TileWallpaper
    }

    Sync-VirtualDesktopWallpapers -ImagePath $fullImagePath

    # 1. Update modern Windows 10/11 Shell via IDesktopWallpaper COM API (handles multi-monitor & virtual desktops in Explorer)
    $comOk = $false
    try {
        $updatePos = ($Style -ne 'KeepCurrent')
        $pos = [ApodNative.DesktopWallpaperPosition]::Fill
        if ($updatePos) {
            $posMap = @{
                'Center'  = [ApodNative.DesktopWallpaperPosition]::Center
                'Tile'    = [ApodNative.DesktopWallpaperPosition]::Tile
                'Stretch' = [ApodNative.DesktopWallpaperPosition]::Stretch
                'Fit'     = [ApodNative.DesktopWallpaperPosition]::Fit
                'Fill'    = [ApodNative.DesktopWallpaperPosition]::Fill
                'Span'    = [ApodNative.DesktopWallpaperPosition]::Span
            }
            $pos = $posMap[$Style]
        }

        [ApodNative.WallpaperSetter]::SetWallpaperCom($fullImagePath, $updatePos, $pos)
        $comOk = $true
    }
    catch {
        if (Get-Command Write-ApodLog -ErrorAction SilentlyContinue) {
            Write-ApodLog -Level 'WARN' -Message "IDesktopWallpaper COM update unavailable ($($_.Exception.Message)); falling back to SystemParametersInfo."
        }
    }

    # 2. Fallback to legacy Win32 SystemParametersInfo only if IDesktopWallpaper COM was unavailable
    $spiOk = $false
    $spiErr = 0
    if (-not $comOk) {
        $SPI_SETDESKWALLPAPER = [uint32]0x0014
        $SPIF_UPDATEINIFILE   = [uint32]0x0001
        $SPIF_SENDCHANGE      = [uint32]0x0002

        $spiOk = [ApodNative.WallpaperSetter]::SystemParametersInfo(
            $SPI_SETDESKWALLPAPER,
            0,
            $fullImagePath,
            ($SPIF_UPDATEINIFILE -bor $SPIF_SENDCHANGE)
        )
        if (-not $spiOk) {
            $spiErr = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
        }
    }

    # Re-sync Virtual Desktop registry entries so inactive Windows 11 virtual desktops also receive the new wallpaper
    Sync-VirtualDesktopWallpapers -ImagePath $fullImagePath

    if (-not $comOk -and -not $spiOk) {
        throw "Failed to update Windows desktop wallpaper (IDesktopWallpaper COM failed and SystemParametersInfo returned Win32 error $spiErr)."
    }

    # Keep user's saved Windows .theme (e.g. Custom.theme) in sync so theme reloads / cloud sync don't revert to an old photo
    Sync-WindowsThemeWallpaper -ImagePath $fullImagePath -Style $Style
}

function Register-PlatformScheduledTask {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][datetime]$ScheduledTime,
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string]$FitStyle,
        [Parameter(Mandatory)][string]$OutputDirectory,
        [Parameter(Mandatory)][int]$KeepDays,
        [Parameter()][bool]$FallbackToLatestImage = $false
    )

    $pwshExe = Resolve-PlatformPwshExecutable
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

    $argParts = @(
        '-NoProfile'
        '-NonInteractive'
        '-WindowStyle', 'Hidden'
        '-ExecutionPolicy', 'Bypass'
        '-File', "`"$ScriptPath`""
        '-FitStyle', $FitStyle
        '-OutputDirectory', "`"$OutputDirectory`""
        '-KeepDays', $KeepDays
    )
    if ($FallbackToLatestImage) {
        $argParts += '-FallbackToLatestImage'
    }
    $argumentString = $argParts -join ' '

    $action = New-ScheduledTaskAction -Execute $pwshExe -Argument $argumentString -WorkingDirectory $WorkingDirectory
    $dailyTrigger = New-ScheduledTaskTrigger -Daily -At $ScheduledTime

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

    if ($PSCmdlet.ShouldProcess("Windows Scheduled Task '$TaskName' for $currentUser", "Register daily task at $($ScheduledTime.ToString('HH:mm')) using $pwshExe")) {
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
            Write-Host "Registered Windows Scheduled Task '$TaskName' (Daily at $($ScheduledTime.ToString('HH:mm')) + AtLogOn)." -ForegroundColor Green
        }
        catch {
            if ($_.Exception.Message -match 'Access is denied|0x80070005') {
                $registeredTask = Register-ScheduledTask `
                    -TaskName $TaskName `
                    -Action $action `
                    -Trigger @($dailyTrigger) `
                    -Settings $settings `
                    -Principal $principal `
                    -Description $description `
                    -Force
                Write-Host "Registered Windows Scheduled Task '$TaskName' (Daily at $($ScheduledTime.ToString('HH:mm')), StartWhenAvailable enabled)." -ForegroundColor Green
            }
            else {
                throw
            }
        }

        Write-Host "  Executable : $pwshExe"
        Write-Host "  Script     : $ScriptPath"
        Write-Host "  Data Dir   : $OutputDirectory"
        Write-Host "  Fit Style  : $FitStyle"

        return $registeredTask
    }
}

function Unregister-PlatformScheduledTask {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$TaskName
    )

    $existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $existingTask) {
        if ($PSCmdlet.ShouldProcess("Windows Scheduled Task '$TaskName'", 'Unregister scheduled task')) {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
            Write-Host "Unregistered Windows Scheduled Task '$TaskName'." -ForegroundColor Green
        }
    }
    else {
        Write-Host "Windows Scheduled Task '$TaskName' is not currently registered." -ForegroundColor Yellow
    }
}
