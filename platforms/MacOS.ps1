#Requires -Version 7.0
<#
.SYNOPSIS
    macOS platform implementation for APOD Desktop Background (AppKit NSWorkspace via JXA, launchd LaunchAgent, Desktop Shortcut).
#>

Set-StrictMode -Version Latest

function Get-PlatformName {
    return 'macOS'
}

function Get-PlatformDefaultOutputDirectory {
    return (Join-Path $HOME 'Library/Application Support/ApodDesktopBackground')
}

function Get-PlatformUserAgent {
    return 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ApodDesktopBackground/1.0 (+https://science.nasa.gov/apod/)'
}

function Resolve-PlatformPwshExecutable {
    # Prefer stable symlink locations (/opt/homebrew/bin/pwsh, /usr/local/bin/pwsh) without dereferencing
    # into versioned Homebrew Cellar directories so `brew upgrade` never breaks the LaunchAgent plist.
    $candidates = @(
        '/opt/homebrew/bin/pwsh'
        '/usr/local/bin/pwsh'
        '/usr/local/microsoft/powershell/7/pwsh'
    )
    $cmd = Get-Command pwsh -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.Source) {
        $candidates += $cmd.Source
    }
    $candidates += (Get-Process -Id $PID).MainModule.FileName

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }

    throw 'Unable to locate pwsh (PowerShell 7+) on macOS.'
}

function Convert-PlatformGifToPng {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestinationPath
    )

    $sipsOutput = & /usr/bin/sips -s format png $SourcePath --out $DestinationPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "sips failed to convert '$SourcePath' to PNG (exit $LASTEXITCODE): $($sipsOutput -join ' ')"
    }
}

function Resolve-MacLaunchAgentLabel {
    param([Parameter(Mandatory)][string]$TaskName)

    if ($TaskName -eq 'Update-ApodWallpaper') {
        return 'com.apod.desktop-background'
    }
    if ($TaskName -match '^[A-Za-z0-9.-]+$' -and $TaskName.Contains('.')) {
        return $TaskName
    }
    $sanitized = ($TaskName.ToLowerInvariant() -replace '[^a-z0-9.-]+', '-').Trim('-')
    return "com.apod.$sanitized"
}

function Test-PlatformWallpaperActive {
    param([Parameter(Mandatory)][string]$ExpectedPath)

    if (-not (Test-Path -LiteralPath '/usr/bin/osascript')) {
        return $false
    }

    $fullExpected = [System.IO.Path]::GetFullPath($ExpectedPath)

    $jxaScript = @'
ObjC.import('AppKit');
ObjC.import('Foundation');

function run(argv) {
    var expectedPath = ObjC.unwrap($(argv[0]).stringByStandardizingPath);
    var ws = $.NSWorkspace.sharedWorkspace;
    var screens = $.NSScreen.screens;
    var count = screens.count;
    if (count === 0) {
        return 'false';
    }
    for (var i = 0; i < count; i++) {
        var screen = screens.objectAtIndex(i);
        var url = ws.desktopImageURLForScreen(screen);
        if (!url || !ObjC.unwrap(url) || !ObjC.unwrap(url.path)) {
            return 'false';
        }
        var currentPath = ObjC.unwrap(url.path.stringByStandardizingPath);
        if (currentPath !== expectedPath) {
            return 'false';
        }
    }
    return 'true';
}
'@

    try {
        $result = & /usr/bin/osascript -l JavaScript -e $jxaScript -- $fullExpected 2>$null
        return ($LASTEXITCODE -eq 0 -and ([string]$result).Trim() -eq 'true')
    }
    catch {
        Write-Verbose "macOS NSWorkspace active wallpaper check failed: $($_.Exception.Message)"
        return $false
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

    # Uses AppKit NSWorkspace directly via JavaScript for Automation (JXA).
    # Unlike AppleScript "System Events", NSWorkspace requires no TCC Automation permissions,
    # requires no Xcode Command Line Tools, updates all connected displays, and supports scaling modes.
    $jxaScript = @'
ObjC.import('AppKit');
ObjC.import('Foundation');

function run(argv) {
    var imagePath = argv[0];
    var style = argv[1];
    var ws = $.NSWorkspace.sharedWorkspace;
    var screens = $.NSScreen.screens;
    var count = screens.count;
    if (count === 0) {
        throw new Error('No active displays (NSScreen) detected.');
    }

    var fileUrl = $.NSURL.fileURLWithPath($(imagePath));
    var scalingKey = $.NSWorkspaceDesktopImageScalingKey ? $.NSWorkspaceDesktopImageScalingKey : $('NSWorkspaceDesktopImageScalingKey');
    var clippingKey = $.NSWorkspaceDesktopImageAllowClippingKey ? $.NSWorkspaceDesktopImageAllowClippingKey : $('NSWorkspaceDesktopImageAllowClippingKey');

    for (var i = 0; i < count; i++) {
        var screen = screens.objectAtIndex(i);
        var existing = ws.desktopImageOptionsForScreen(screen);
        var opts = (existing && ObjC.unwrap(existing))
            ? $.NSMutableDictionary.dictionaryWithDictionary(existing)
            : $.NSMutableDictionary.alloc.init;

        if (style !== 'KeepCurrent') {
            // NSImageScaleProportionallyUpOrDown = 3, NSImageScaleAxesIndependently = 1, NSImageScaleNone = 2
            var scaling = 3;
            var allowClipping = true;

            if (style === 'Fill' || style === 'Span') {
                scaling = 3;
                allowClipping = true;
            } else if (style === 'Fit') {
                scaling = 3;
                allowClipping = false;
            } else if (style === 'Stretch') {
                scaling = 1;
                allowClipping = false;
            } else if (style === 'Center' || style === 'Tile') {
                scaling = 2;
                allowClipping = false;
            }

            opts.setObjectForKey($.NSNumber.numberWithInteger(scaling), scalingKey);
            opts.setObjectForKey($.NSNumber.numberWithBool(allowClipping), clippingKey);
        }

        var err = Ref();
        var ok = ws.setDesktopImageURLForScreenOptionsError(fileUrl, screen, opts, err);
        if (!ok) {
            var errMsg = (err[0] && ObjC.unwrap(err[0]) && err[0].localizedDescription)
                ? ObjC.unwrap(err[0].localizedDescription)
                : 'Unknown NSWorkspace error';
            throw new Error('Failed setting wallpaper on display ' + i + ': ' + errMsg);
        }
    }

    return 'OK:' + count;
}
'@

    $output = & /usr/bin/osascript -l JavaScript -e $jxaScript -- $fullImagePath $Style 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "macOS wallpaper update via NSWorkspace failed (exit $LASTEXITCODE): $($output -join ' ')"
    }
}

function ConvertTo-XmlEscaped {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '' }
    return [System.Security.SecurityElement]::Escape($Value)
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
    if ([string]::IsNullOrWhiteSpace($desktopDir) -and -not [string]::IsNullOrWhiteSpace($HOME)) {
        $desktopDir = Join-Path $HOME 'Desktop'
    }

    if ([string]::IsNullOrWhiteSpace($desktopDir)) {
        return ''
    }

    return (Join-Path $desktopDir 'NASA APOD.webloc')
}

function Format-PlatformDesktopShortcutContent {
    param([Parameter(Mandatory)][string]$Url)

    $parsedUri = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$parsedUri) -or
        ($parsedUri.Scheme -ne 'https' -and $parsedUri.Scheme -ne 'http')) {
        throw "Invalid shortcut URL '$Url'. Expected an absolute HTTP/HTTPS URL."
    }
    $normalizedUrl = $parsedUri.AbsoluteUri
    $escapedUrl = ConvertTo-XmlEscaped $normalizedUrl
    $content = @(
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
        '<plist version="1.0">'
        '<dict>'
        '    <key>URL</key>'
        "    <string>$escapedUrl</string>"
        '</dict>'
        '</plist>'
        ''
    ) -join "`n"

    return [PSCustomObject]@{
        NormalizedUrl = $normalizedUrl
        Content       = $content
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
        throw 'Unable to resolve the macOS Desktop directory path.'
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
    $label = Resolve-MacLaunchAgentLabel -TaskName $TaskName
    $launchAgentsDir = Join-Path $HOME 'Library/LaunchAgents'
    $plistPath = Join-Path $launchAgentsDir "$label.plist"

    $progArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($item in @(
        $pwshExe
        '-NoProfile'
        '-NonInteractive'
        '-File'
        $ScriptPath
        '-FitStyle'
        $FitStyle
        '-OutputDirectory'
        $OutputDirectory
        '-KeepDays'
        "$KeepDays"
    )) {
        $progArgs.Add($item)
    }
    if ($FallbackToLatestImage) {
        $progArgs.Add('-FallbackToLatestImage')
    }
    if ($NoDesktopShortcut) {
        $progArgs.Add('-NoDesktopShortcut')
    }

    $argsXml = ($progArgs | ForEach-Object { "        <string>$(ConvertTo-XmlEscaped $_)</string>" }) -join "`n"
    $stdoutLog = Join-Path $OutputDirectory 'launchd-stdout.log'
    $stderrLog = Join-Path $OutputDirectory 'launchd-stderr.log'
    $hour = $ScheduledTime.Hour
    $minute = $ScheduledTime.Minute

    function New-LaunchAgentPlistXml([bool]$IncludeRunAtLoad) {
        $runAtLoadBlock = if ($IncludeRunAtLoad) {
            "    <key>RunAtLoad</key>`n    <true/>`n"
        }
        else {
            ''
        }
        return @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$(ConvertTo-XmlEscaped $label)</string>
    <key>ProgramArguments</key>
    <array>
$argsXml
    </array>
    <key>WorkingDirectory</key>
    <string>$(ConvertTo-XmlEscaped $WorkingDirectory)</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
$runAtLoadBlock    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>$hour</integer>
        <key>Minute</key>
        <integer>$minute</integer>
    </dict>
    <key>ProcessType</key>
    <string>Background</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$(ConvertTo-XmlEscaped $HOME)</string>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StandardOutPath</key>
    <string>$(ConvertTo-XmlEscaped $stdoutLog)</string>
    <key>StandardErrorPath</key>
    <string>$(ConvertTo-XmlEscaped $stderrLog)</string>
</dict>
</plist>
"@
    }

    if ($PSCmdlet.ShouldProcess("macOS LaunchAgent '$label' ($plistPath)", "Register daily LaunchAgent at $($ScheduledTime.ToString('HH:mm')) using $pwshExe")) {
        if (-not (Test-Path -LiteralPath $launchAgentsDir)) {
            $null = New-Item -ItemType Directory -Path $launchAgentsDir -Force
        }
        if (-not (Test-Path -LiteralPath $OutputDirectory)) {
            $null = New-Item -ItemType Directory -Path $OutputDirectory -Force
        }

        $uid = (& /usr/bin/id -u).Trim()

        # Unload existing agent if already loaded
        $null = & /bin/launchctl bootout "gui/$uid/$label" 2>$null
        if (Test-Path -LiteralPath $plistPath) {
            $null = & /bin/launchctl bootout "gui/$uid" $plistPath 2>$null
        }

        # Bootstrap without RunAtLoad first so launchd doesn't spawn a background run that races with
        # Install-ApodTask.ps1 (or violates -SkipInitialRun), then persist RunAtLoad=true on disk for future logins.
        Set-Content -LiteralPath $plistPath -Value (New-LaunchAgentPlistXml -IncludeRunAtLoad $false) -Encoding utf8NoBOM

        if (Test-Path -LiteralPath '/usr/bin/plutil') {
            $lintOut = & /usr/bin/plutil -lint $plistPath 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Generated LaunchAgent plist failed validation: $($lintOut -join ' ')"
            }
        }

        $bootOut = & /bin/launchctl bootstrap "gui/$uid" $plistPath 2>&1
        if ($LASTEXITCODE -ne 0) {
            # Fallback for older macOS session contexts
            $loadOut = & /bin/launchctl load -w $plistPath 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to load LaunchAgent '$label': bootstrap=($($bootOut -join ' ')); load=($($loadOut -join ' '))"
            }
        }

        Set-Content -LiteralPath $plistPath -Value (New-LaunchAgentPlistXml -IncludeRunAtLoad $true) -Encoding utf8NoBOM
        if (Test-Path -LiteralPath '/usr/bin/plutil') {
            $lintOut = & /usr/bin/plutil -lint $plistPath 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Final LaunchAgent plist failed validation: $($lintOut -join ' ')"
            }
        }

        Write-Host "Registered macOS LaunchAgent '$label' (Daily at $($ScheduledTime.ToString('HH:mm')) + RunAtLoad)." -ForegroundColor Green
        Write-Host "  Plist        : $plistPath"
        Write-Host "  Executable   : $pwshExe"
        Write-Host "  Script       : $ScriptPath"
        Write-Host "  Data Dir     : $OutputDirectory"
        Write-Host "  Fit Style    : $FitStyle"
        Write-Host "  Desktop Link : $(if ($NoDesktopShortcut) { 'Disabled (-NoDesktopShortcut)' } else { Get-PlatformDesktopShortcutPath })"

        return [PSCustomObject]@{
            Label     = $label
            PlistPath = $plistPath
            Schedule  = $ScheduledTime.ToString('HH:mm')
        }
    }
}

function Unregister-PlatformScheduledTask {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$TaskName
    )

    $label = Resolve-MacLaunchAgentLabel -TaskName $TaskName
    $plistPath = Join-Path $HOME "Library/LaunchAgents/$label.plist"
    $uid = (& /usr/bin/id -u).Trim()

    $listCheck = & /bin/launchctl print "gui/$uid/$label" 2>$null
    $isLoaded = ($LASTEXITCODE -eq 0)
    $hasPlist = Test-Path -LiteralPath $plistPath

    if ($isLoaded -or $hasPlist) {
        if ($PSCmdlet.ShouldProcess("macOS LaunchAgent '$label' ($plistPath)", 'Unload and remove LaunchAgent')) {
            $null = & /bin/launchctl bootout "gui/$uid/$label" 2>$null
            if ($hasPlist) {
                $null = & /bin/launchctl bootout "gui/$uid" $plistPath 2>$null
                Remove-Item -LiteralPath $plistPath -Force
            }
            Write-Host "Unregistered macOS LaunchAgent '$label'." -ForegroundColor Green
        }
    }
    else {
        Write-Host "macOS LaunchAgent '$label' is not currently registered." -ForegroundColor Yellow
    }
}
