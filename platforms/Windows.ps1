#Requires -Version 7.0
<#
.SYNOPSIS
    Windows platform implementation for APOD Desktop Background (IDesktopWallpaper COM, Virtual Desktops, Task Scheduler, Desktop Shortcut).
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

function Get-PlatformDesktopShortcutPath {
    param(
        [Parameter()][string]$DesktopDirectory = ''
    )

    $desktopDir = $DesktopDirectory
    if ([string]::IsNullOrWhiteSpace($desktopDir)) {
        $desktopDir = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory)
    }
    if ([string]::IsNullOrWhiteSpace($desktopDir)) {
        $desktopDir = [Environment]::GetFolderPath([Environment+SpecialFolder]::DesktopDirectory, [Environment+SpecialFolderOption]::DoNotVerify)
    }
    if ([string]::IsNullOrWhiteSpace($desktopDir) -and -not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $desktopDir = Join-Path $env:USERPROFILE 'Desktop'
    }
    if ([string]::IsNullOrWhiteSpace($desktopDir) -and -not [string]::IsNullOrWhiteSpace($HOME)) {
        $desktopDir = Join-Path $HOME 'Desktop'
    }

    if ([string]::IsNullOrWhiteSpace($desktopDir)) {
        return ''
    }

    return (Join-Path $desktopDir 'NASA APOD.url')
}

function Format-PlatformDesktopShortcutContent {
    param([Parameter(Mandatory)][string]$Url)

    $parsedUri = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$parsedUri) -or
        ($parsedUri.Scheme -ne 'https' -and $parsedUri.Scheme -ne 'http')) {
        throw "Invalid shortcut URL '$Url'. Expected an absolute HTTP/HTTPS URL."
    }
    $normalizedUrl = $parsedUri.AbsoluteUri
    return [PSCustomObject]@{
        NormalizedUrl = $normalizedUrl
        Content       = "[InternetShortcut]`r`nURL=$normalizedUrl`r`n"
    }
}

function Test-PlatformDesktopShortcutCurrent {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter()][string]$DesktopDirectory = ''
    )

    try {
        $shortcutPath = Get-PlatformDesktopShortcutPath -DesktopDirectory $DesktopDirectory
        if ([string]::IsNullOrWhiteSpace($shortcutPath) -or -not (Test-Path -LiteralPath $shortcutPath -PathType Leaf -ErrorAction SilentlyContinue)) {
            return $false
        }
        $formatted = Format-PlatformDesktopShortcutContent -Url $Url
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $existing = [System.IO.File]::ReadAllText($shortcutPath, $utf8NoBom)
        return [string]::Equals($existing, $formatted.Content, [System.StringComparison]::Ordinal)
    }
    catch {
        return $false
    }
}

function Set-PlatformDesktopShortcut {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter()][string]$DesktopDirectory = ''
    )

    $formatted = Format-PlatformDesktopShortcutContent -Url $Url
    $normalizedUrl = $formatted.NormalizedUrl
    $content = $formatted.Content

    $shortcutPath = Get-PlatformDesktopShortcutPath -DesktopDirectory $DesktopDirectory
    if ([string]::IsNullOrWhiteSpace($shortcutPath)) {
        throw 'Unable to resolve the Windows Desktop directory path.'
    }

    $parentDir = Split-Path -Parent $shortcutPath
    if ([string]::IsNullOrWhiteSpace($parentDir) -or -not (Test-Path -LiteralPath $parentDir -PathType Container)) {
        throw "Desktop directory does not exist: '$parentDir'"
    }

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
        $existing = [System.IO.File]::ReadAllText($shortcutPath, $utf8NoBom)
        if ([string]::Equals($existing, $content, [System.StringComparison]::Ordinal)) {
            return [PSCustomObject]@{
                Path    = $shortcutPath
                Url     = $normalizedUrl
                Updated = $false
            }
        }
    }

    [System.IO.File]::WriteAllText($shortcutPath, $content, $utf8NoBom)
    return [PSCustomObject]@{
        Path    = $shortcutPath
        Url     = $normalizedUrl
        Updated = $true
    }
}

function Remove-PlatformDesktopShortcut {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()][string]$DesktopDirectory = ''
    )

    $shortcutPath = Get-PlatformDesktopShortcutPath -DesktopDirectory $DesktopDirectory
    if (-not [string]::IsNullOrWhiteSpace($shortcutPath) -and (Test-Path -LiteralPath $shortcutPath -PathType Leaf -ErrorAction SilentlyContinue)) {
        if ($PSCmdlet.ShouldProcess($shortcutPath, 'Remove NASA APOD desktop shortcut')) {
            try {
                Remove-Item -LiteralPath $shortcutPath -Force
                Write-Host "Removed desktop shortcut '$shortcutPath'." -ForegroundColor Green
            }
            catch {
                Write-Warning "Could not remove desktop shortcut '$shortcutPath': $($_.Exception.Message)"
            }
        }
    }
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

    [ComImport]
    [Guid("6D5140C1-7436-11CE-8034-00AA006009FA")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IServiceProvider10 {
        [PreserveSig]
        int QueryService(ref Guid service, ref Guid riid, out IntPtr ppvObject);
    }

    [ComImport]
    [Guid("92CA9DCD-5622-4BBA-A805-5E9F541BD8C9")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IObjectArray {
        [PreserveSig]
        int GetCount(out int count);

        [PreserveSig]
        int GetAt(int index, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out object obj);
    }

    // Undocumented. Declaration order IS the vtable: inserting, removing or reordering a method
    // silently redirects every later call to the wrong slot, which can crash Explorer or delete a
    // virtual desktop. Layout cross-checked against MScholtes/VirtualDesktop (VirtualDesktop11-24H2.cs)
    // and Ciantic/VirtualDesktopAccessor, and verified at runtime by VerifyLayout below.
    [ComImport]
    [Guid("3F07F4BE-B107-441A-AF0F-39D82529072C")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IVirtualDesktop {
        [PreserveSig]
        int IsViewVisible(IntPtr view, out int visible);

        [PreserveSig]
        int GetId(out Guid id);
    }

    [ComImport]
    [Guid("53F5CA0B-158F-4124-900C-057158060B27")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IVirtualDesktopManagerInternal {
        [PreserveSig]
        int GetCount(out int count);

        [PreserveSig]
        int MoveViewToDesktop(IntPtr view, IVirtualDesktop desktop);

        [PreserveSig]
        int CanViewMoveDesktops(IntPtr view, out int canMove);

        [PreserveSig]
        int GetCurrentDesktop(out IVirtualDesktop desktop);

        [PreserveSig]
        int GetDesktops(out IObjectArray desktops);

        [PreserveSig]
        int GetAdjacentDesktop(IVirtualDesktop from, int direction, out IVirtualDesktop desktop);

        [PreserveSig]
        int SwitchDesktop(IVirtualDesktop desktop);

        [PreserveSig]
        int SwitchDesktopAndMoveForegroundView(IVirtualDesktop desktop);

        [PreserveSig]
        int CreateDesktop(out IVirtualDesktop desktop);

        [PreserveSig]
        int MoveDesktop(IVirtualDesktop desktop, int index);

        [PreserveSig]
        int RemoveDesktop(IVirtualDesktop desktop, IVirtualDesktop fallback);

        [PreserveSig]
        int FindDesktop(ref Guid desktopId, out IVirtualDesktop desktop);

        [PreserveSig]
        int GetDesktopSwitchIncludeExcludeViews(IVirtualDesktop desktop, out IObjectArray included, out IObjectArray excluded);

        [PreserveSig]
        int SetDesktopName(IVirtualDesktop desktop, IntPtr name);

        [PreserveSig]
        int SetDesktopWallpaper(IVirtualDesktop desktop, IntPtr path);

        [PreserveSig]
        int UpdateWallpaperPathForAllDesktops(IntPtr path);
    }

    public static class VirtualDesktopWallpaper {
        private static readonly Guid ClsidImmersiveShell = new Guid("C2F03A33-21F5-47FA-B4BB-156362A2F239");
        private static readonly Guid ServiceVirtualDesktopManagerInternal = new Guid("C5E0CDCA-7B6E-41B2-9FC4-D93975CC467B");
        private static readonly Guid IidVirtualDesktopManagerInternal = new Guid("53F5CA0B-158F-4124-900C-057158060B27");
        private static readonly Guid IidVirtualDesktop = new Guid("3F07F4BE-B107-441A-AF0F-39D82529072C");

        [DllImport("combase.dll", CharSet = CharSet.Unicode)]
        private static extern int WindowsCreateString(
            [MarshalAs(UnmanagedType.LPWStr)] string source, int length, out IntPtr hstring);

        [DllImport("combase.dll")]
        private static extern int WindowsDeleteString(IntPtr hstring);

        // Prove the vtable really is the one declared above before invoking a mutating slot: the
        // shell's own desktop list must agree with the registry the caller read independently.
        private static void VerifyLayout(IVirtualDesktopManagerInternal manager, Guid[] expectedIds, Guid expectedCurrent) {
            int count;
            int hr = manager.GetCount(out count);
            if (hr < 0) {
                throw new InvalidOperationException("GetCount failed (0x" + hr.ToString("X8") + ").");
            }
            if (count != expectedIds.Length) {
                throw new InvalidOperationException(
                    "shell reports " + count + " virtual desktops, registry lists " + expectedIds.Length + ".");
            }

            IVirtualDesktop current;
            hr = manager.GetCurrentDesktop(out current);
            if (hr < 0 || current == null) {
                throw new InvalidOperationException("GetCurrentDesktop failed (0x" + hr.ToString("X8") + ").");
            }
            try {
                Guid currentId;
                hr = current.GetId(out currentId);
                if (hr < 0) {
                    throw new InvalidOperationException("IVirtualDesktop.GetId failed (0x" + hr.ToString("X8") + ").");
                }
                if (currentId != expectedCurrent) {
                    throw new InvalidOperationException("shell's current desktop does not match the registry.");
                }
            }
            finally {
                Marshal.ReleaseComObject(current);
            }

            IObjectArray desktops;
            hr = manager.GetDesktops(out desktops);
            if (hr < 0 || desktops == null) {
                throw new InvalidOperationException("GetDesktops failed (0x" + hr.ToString("X8") + ").");
            }
            try {
                int arrayCount;
                hr = desktops.GetCount(out arrayCount);
                if (hr < 0 || arrayCount != expectedIds.Length) {
                    throw new InvalidOperationException("desktop array holds " + arrayCount + " entries, expected " + expectedIds.Length + ".");
                }
                for (int i = 0; i < arrayCount; i++) {
                    Guid iid = IidVirtualDesktop;
                    object item;
                    hr = desktops.GetAt(i, ref iid, out item);
                    if (hr < 0 || item == null) {
                        throw new InvalidOperationException("GetAt(" + i + ") failed (0x" + hr.ToString("X8") + ").");
                    }
                    try {
                        Guid id;
                        hr = ((IVirtualDesktop)item).GetId(out id);
                        if (hr < 0) {
                            throw new InvalidOperationException("GetId failed for desktop " + i + " (0x" + hr.ToString("X8") + ").");
                        }
                        if (Array.IndexOf(expectedIds, id) < 0) {
                            throw new InvalidOperationException("shell reported a virtual desktop the registry does not list.");
                        }
                    }
                    finally {
                        Marshal.ReleaseComObject(item);
                    }
                }
            }
            finally {
                Marshal.ReleaseComObject(desktops);
            }
        }

        public static void UpdateAllDesktops(string imagePath, Guid[] expectedIds, Guid expectedCurrent) {
            object shell = Activator.CreateInstance(Type.GetTypeFromCLSID(ClsidImmersiveShell, throwOnError: true));
            try {
                Guid service = ServiceVirtualDesktopManagerInternal;
                Guid iid = IidVirtualDesktopManagerInternal;
                IntPtr managerPtr;
                int hr = ((IServiceProvider10)shell).QueryService(ref service, ref iid, out managerPtr);
                if (hr < 0 || managerPtr == IntPtr.Zero) {
                    throw new InvalidOperationException(
                        "IVirtualDesktopManagerInternal unavailable (QueryService 0x" + hr.ToString("X8") + ").");
                }

                object managerRaw = Marshal.GetObjectForIUnknown(managerPtr);
                Marshal.Release(managerPtr);
                try {
                    IVirtualDesktopManagerInternal manager = (IVirtualDesktopManagerInternal)managerRaw;
                    VerifyLayout(manager, expectedIds, expectedCurrent);

                    IntPtr hstring;
                    hr = WindowsCreateString(imagePath, imagePath.Length, out hstring);
                    if (hr < 0) {
                        Marshal.ThrowExceptionForHR(hr);
                    }
                    try {
                        hr = manager.UpdateWallpaperPathForAllDesktops(hstring);
                        if (hr < 0) {
                            throw new InvalidOperationException(
                                "UpdateWallpaperPathForAllDesktops failed (0x" + hr.ToString("X8") + ").");
                        }
                    }
                    finally {
                        WindowsDeleteString(hstring);
                    }
                }
                finally {
                    Marshal.ReleaseComObject(managerRaw);
                }
            }
            finally {
                if (shell != null && Marshal.IsComObject(shell)) {
                    Marshal.ReleaseComObject(shell);
                }
            }
        }
    }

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

function Write-PlatformWallpaperWarning {
    param([Parameter(Mandatory)][string]$Message)

    if (Get-Command Write-ApodLog -ErrorAction SilentlyContinue) {
        Write-ApodLog -Level 'WARN' -Message $Message
    }
    else {
        Write-Verbose $Message
    }
}

function Get-LiveVirtualDesktopState {
    $vdKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops'
    $props = Get-ItemProperty -LiteralPath $vdKey -ErrorAction SilentlyContinue
    if ($null -eq $props -or
        -not $props.PSObject.Properties['VirtualDesktopIDs'] -or
        -not $props.PSObject.Properties['CurrentVirtualDesktop']) {
        return $null
    }

    $packed = [byte[]]$props.VirtualDesktopIDs
    $current = [byte[]]$props.CurrentVirtualDesktop
    if ($packed.Length -eq 0 -or ($packed.Length % 16) -ne 0 -or $current.Length -ne 16) {
        return $null
    }

    # VirtualDesktopIDs is the live desktops' GUIDs packed end to end. It is the only list of LIVE
    # desktops: the Desktops\{GUID} subkeys accumulate and outlive the desktops they describe.
    $ids = [System.Collections.Generic.List[guid]]::new()
    for ($offset = 0; $offset -lt $packed.Length; $offset += 16) {
        $chunk = [byte[]]::new(16)
        [Array]::Copy($packed, $offset, $chunk, 0, 16)
        $ids.Add([guid]::new($chunk))
    }

    return [pscustomobject]@{
        Ids     = [guid[]]$ids.ToArray()
        Current = [guid]::new($current)
    }
}

function Update-AllVirtualDesktopWallpapers {
    param([Parameter(Mandatory)][string]$ImagePath)

    # IVirtualDesktopManagerInternal's IID and method order last changed in 24H2 (build 26100); the
    # layout declared in Initialize-WallpaperInterop is only known-good from that build on.
    $build = [Environment]::OSVersion.Version.Build
    if ($build -lt 26100) {
        Write-PlatformWallpaperWarning "Windows build $build predates 24H2, so Explorer's virtual desktop interface is not addressed; inactive desktops keep whatever the registry sync left them."
        return
    }

    $state = Get-LiveVirtualDesktopState
    if ($null -eq $state) {
        Write-PlatformWallpaperWarning 'Virtual desktop registry state is unreadable; skipping the Explorer virtual desktop update.'
        return
    }

    try {
        Initialize-WallpaperInterop
        [ApodNative.VirtualDesktopWallpaper]::UpdateAllDesktops($ImagePath, $state.Ids, $state.Current)
    }
    catch {
        Write-PlatformWallpaperWarning "Could not update virtual desktop wallpapers through Explorer ($($_.Exception.Message)); inactive desktops may revert on a desktop switch."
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
        Write-PlatformWallpaperWarning "IDesktopWallpaper COM update unavailable ($($_.Exception.Message)); falling back to SystemParametersInfo."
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

    # IDesktopWallpaper only reaches the CURRENT virtual desktop, and Explorer keeps every desktop's
    # wallpaper path in memory — it never reads the registry writes above back, and re-applies its own
    # copy on a desktop switch. Only Explorer itself can update the other desktops durably.
    Update-AllVirtualDesktopWallpapers -ImagePath $fullImagePath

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
        [Parameter()][bool]$FallbackToLatestImage = $false,
        [Parameter()][bool]$NoDesktopShortcut = $false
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
    if ($NoDesktopShortcut) {
        $argParts += '-NoDesktopShortcut'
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

        Write-Host "  Executable   : $pwshExe"
        Write-Host "  Script       : $ScriptPath"
        Write-Host "  Data Dir     : $OutputDirectory"
        Write-Host "  Fit Style    : $FitStyle"
        Write-Host "  Desktop Link : $(if ($NoDesktopShortcut) { 'Disabled (-NoDesktopShortcut)' } else { Get-PlatformDesktopShortcutPath })"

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
