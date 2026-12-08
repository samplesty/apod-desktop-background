#Requires -Version 7.0
<#
.SYNOPSIS
    Downloads today's NASA Astronomy Picture of the Day (APOD) and sets it as the Desktop Background (Windows & macOS).

.DESCRIPTION
    Fetches the latest NASA APOD from https://science.nasa.gov/apod/ (using the APOD Basic feed and
    article page to resolve the highest-resolution original asset), validates the downloaded image,
    applies the chosen desktop wallpaper fit style, and updates the active desktop background on
    Windows or macOS.

    On days when NASA features a video or interactive embed instead of a photograph:
    - If a previous APOD image is already set, it keeps the existing wallpaper (unless -FallbackToLatestImage is specified).
    - On first run (no cached APOD wallpaper yet) or when -FallbackToLatestImage is passed, it automatically
      falls back to the most recent image entry from the APOD feed.

.PARAMETER OutputDirectory
    Directory where downloaded APOD images, state metadata, and logs are stored.
    Defaults to:
    - Windows: "$env:LOCALAPPDATA\ApodDesktopBackground"
    - macOS:   "~/Library/Application Support/ApodDesktopBackground"

.PARAMETER FitStyle
    Desktop wallpaper fit style. Defaults to 'Fill'.
    Valid values: Fill, Fit, Stretch, Tile, Center, Span, KeepCurrent.

.PARAMETER KeepDays
    Number of days to retain old downloaded APOD images in the images folder.
    Set to 0 to keep all downloaded images indefinitely. Defaults to 30.

.PARAMETER FallbackToLatestImage
    If today's APOD is a video/non-image, fall back to the most recent image APOD instead of keeping the current wallpaper.

.PARAMETER Force
    Re-download and re-apply the wallpaper even if today's APOD image is already active.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [string]$OutputDirectory = '',

    [Parameter()]
    [ValidateSet('Fill', 'Fit', 'Stretch', 'Tile', 'Center', 'Span', 'KeepCurrent')]
    [string]$FitStyle = 'Fill',

    [Parameter()]
    [ValidateRange(0, 3650)]
    [int]$KeepDays = 30,

    [Parameter()]
    [switch]$FallbackToLatestImage,

    [Parameter()]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'platforms/Platform.ps1')

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Get-PlatformDefaultOutputDirectory
}

$PlatformName   = Get-PlatformName
$ApodLandingUrl = 'https://science.nasa.gov/apod/'
$ApodFeedUrl    = 'https://science.nasa.gov/feed/apod-basic/'
$UserAgent      = Get-PlatformUserAgent

$ImagesDir = Join-Path $OutputDirectory 'images'
$StatePath = Join-Path $OutputDirectory 'current-apod.json'
$LogPath   = Join-Path $OutputDirectory 'apod.log'

function Write-ApodLog {
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )

    $timestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = "[$timestamp] [$Level] $Message"

    switch ($Level) {
        'ERROR' { Write-Warning $line }
        'WARN'  { Write-Verbose $line; Write-Host $line -ForegroundColor Yellow }
        default { Write-Host $line }
    }

    try {
        if (-not (Test-Path -LiteralPath $OutputDirectory)) {
            $null = New-Item -ItemType Directory -Path $OutputDirectory -Force
        }
        if ((Test-Path -LiteralPath $LogPath) -and ((Get-Item -LiteralPath $LogPath).Length -gt 1MB)) {
            $tail = Get-Content -LiteralPath $LogPath -Tail 500
            Set-Content -LiteralPath $LogPath -Value $tail -Encoding UTF8
        }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    }
    catch {
        Write-Verbose "Failed to write to log file '$LogPath': $($_.Exception.Message)"
    }
}

function Invoke-HttpGetText {
    param([Parameter(Mandatory)][string]$Uri)

    $response = Invoke-WebRequest -Uri $Uri -Headers @{ 'User-Agent' = $UserAgent } -TimeoutSec 30 -UseBasicParsing
    return [string]$response.Content
}

function ConvertTo-SafeSlug {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return 'apod'
    }
    $slug = $Text.ToLowerInvariant() -replace '[^a-z0-9]+', '-'
    $slug = $slug.Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) {
        return 'apod'
    }
    if ($slug.Length -gt 60) {
        $slug = $slug.Substring(0, 60).TrimEnd('-')
    }
    return $slug
}

function ConvertFrom-HtmlEntities {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Net.WebUtility]::HtmlDecode($Text).Trim()
}

function Get-FeedCandidates {
    $candidates = [System.Collections.Generic.List[object]]::new()

    try {
        Write-Verbose "Fetching APOD RSS feed from $ApodFeedUrl"
        $xmlText = Invoke-HttpGetText -Uri $ApodFeedUrl
        [xml]$rss = $xmlText
        $ns = [System.Xml.XmlNamespaceManager]::new($rss.NameTable)
        $ns.AddNamespace('apod', 'https://science.nasa.gov/apod/')

        foreach ($item in $rss.rss.channel.item) {
            $pubDateRaw = [string]$item.pubDate
            $dateStr = (Get-Date).ToString('yyyy-MM-dd')
            $parsedDate = [datetimeoffset]::MinValue
            if ([datetimeoffset]::TryParse($pubDateRaw, [ref]$parsedDate)) {
                $dateStr = $parsedDate.UtcDateTime.ToString('yyyy-MM-dd')
            }

            $hdNode = $item.SelectSingleNode('apod:hdurl', $ns)
            $hdUrl = if ($null -ne $hdNode) { ConvertFrom-HtmlEntities $hdNode.InnerText } else { '' }

            $candidates.Add([PSCustomObject]@{
                Date       = $dateStr
                Title      = ConvertFrom-HtmlEntities ([string]$item.title)
                ArticleUrl = ConvertFrom-HtmlEntities ([string]$item.link)
                FeedHdUrl  = $hdUrl
            })
        }
    }
    catch {
        Write-ApodLog -Level 'WARN' -Message "RSS feed lookup failed ($($_.Exception.Message)); falling back to direct HTML scrape of $ApodLandingUrl."
    }

    return $candidates
}

function Get-HeroSection {
    param([Parameter(Mandatory)][string]$Html)

    $marker = 'media-detail-hero__media'
    $idx = $Html.LastIndexOf($marker, [System.StringComparison]::OrdinalIgnoreCase)
    if ($idx -lt 0) {
        return $Html
    }
    $len = [Math]::Min(12000, $Html.Length - $idx)
    return $Html.Substring($idx, $len)
}

function Resolve-ApodMediaFromHtml {
    param(
        [Parameter(Mandatory)][string]$Html,
        [string]$FallbackTitle = '',
        [string]$FallbackDate = '',
        [string]$FallbackArticleUrl = '',
        [string]$FallbackImageUrl = ''
    )

    $hero = Get-HeroSection -Html $Html

    $title = $FallbackTitle
    if ([string]::IsNullOrWhiteSpace($title)) {
        $hMatch = [regex]::Match($hero, '<h[12][^>]*class="[^"]*display-48[^"]*"[^>]*>(.*?)</h[12]>', 'IgnoreCase,Singleline')
        if ($hMatch.Success) {
            $title = ConvertFrom-HtmlEntities ($hMatch.Groups[1].Value -replace '<[^>]+>', '')
        }
    }

    $dateStr = $FallbackDate
    if ([string]::IsNullOrWhiteSpace($dateStr)) {
        $dMatch = [regex]::Match($hero, '<th[^>]*>\s*Date\s*</th>\s*<td[^>]*>(.*?)</td>', 'IgnoreCase,Singleline')
        if ($dMatch.Success) {
            $rawDate = ConvertFrom-HtmlEntities ($dMatch.Groups[1].Value -replace '<[^>]+>', '')
            $dt = [datetime]::MinValue
            if ([datetime]::TryParse($rawDate, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$dt)) {
                $dateStr = $dt.ToString('yyyy-MM-dd')
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($dateStr)) {
        $dateStr = (Get-Date).ToString('yyyy-MM-dd')
    }

    $isVideo = ($hero -match 'wp-block-nasa-blocks-video|<video\b|<iframe\b') -and ($hero -notmatch 'wp-block-image')
    if ($isVideo) {
        return [PSCustomObject]@{
            Date       = $dateStr
            Title      = $title
            ArticleUrl = if ($FallbackArticleUrl) { $FallbackArticleUrl } else { $ApodLandingUrl }
            MediaType  = 'video'
            ImageUrls  = @()
        }
    }

    $articleUrl = $FallbackArticleUrl
    $urlList = [System.Collections.Generic.List[string]]::new()

    function Add-CandidateUrl([string]$rawUrl) {
        if ([string]::IsNullOrWhiteSpace($rawUrl)) { return }
        $u = ConvertFrom-HtmlEntities $rawUrl
        if ($u.StartsWith('/')) {
            $u = "https://science.nasa.gov$u"
        }
        if ($u -match '^https?://' -and -not $urlList.Contains($u)) {
            $urlList.Add($u)
        }
    }

    $figAnchor = [regex]::Match($hero, '<figure[^>]*class="[^"]*hds-media-inner[^"]*"[^>]*>\s*<a[^>]+href="([^"]+)"', 'IgnoreCase,Singleline')
    if ($figAnchor.Success) {
        $href = ConvertFrom-HtmlEntities $figAnchor.Groups[1].Value
        if ($href -match '/image-article/') {
            if ([string]::IsNullOrWhiteSpace($articleUrl)) {
                $articleUrl = $href
            }
        }
        elseif ($href -match '/content/dam/|\.(?:jpe?g|png|bmp|webp)(?:\?|$)') {
            Add-CandidateUrl $href
        }
    }

    $figImg = [regex]::Match($hero, '<figure[^>]*class="[^"]*hds-media-inner[^"]*"[^>]*>.*?<img[^>]+src="([^"]+)"', 'IgnoreCase,Singleline')
    $primaryImgSrc = if ($figImg.Success) { ConvertFrom-HtmlEntities $figImg.Groups[1].Value } else { $FallbackImageUrl }

    foreach ($src in @($primaryImgSrc, $FallbackImageUrl)) {
        if ([string]::IsNullOrWhiteSpace($src)) { continue }
        $cleanSrc = ConvertFrom-HtmlEntities $src
        $noQuery = ($cleanSrc -split '\?')[0]

        if ($noQuery -match '^https://assets\.science\.nasa\.gov/dynamicimage/assets/(.+)$') {
            Add-CandidateUrl "https://assets.science.nasa.gov/content/dam/$($Matches[1])"
            Add-CandidateUrl $noQuery
        }
        Add-CandidateUrl $cleanSrc
    }

    $mediaType = if ($urlList.Count -gt 0) { 'image' } else { 'unknown' }

    return [PSCustomObject]@{
        Date       = $dateStr
        Title      = if ($title) { $title } else { "NASA APOD $dateStr" }
        ArticleUrl = if ($articleUrl) { $articleUrl } else { $ApodLandingUrl }
        MediaType  = $mediaType
        ImageUrls  = @($urlList)
    }
}

function Resolve-TargetApod {
    param([bool]$AllowFallbackToOlderImage)

    $candidates = @(Get-FeedCandidates)

    if ($candidates.Count -eq 0) {
        $landingHtml = Invoke-HttpGetText -Uri $ApodLandingUrl
        $initial = Resolve-ApodMediaFromHtml -Html $landingHtml
        if ($initial.ArticleUrl -and $initial.ArticleUrl -ne $ApodLandingUrl) {
            try {
                $articleHtml = Invoke-HttpGetText -Uri $initial.ArticleUrl
                return Resolve-ApodMediaFromHtml -Html $articleHtml -FallbackTitle $initial.Title -FallbackDate $initial.Date -FallbackArticleUrl $initial.ArticleUrl
            }
            catch {
                Write-Verbose "Article page fetch failed, using landing page media resolution: $($_.Exception.Message)"
            }
        }
        return $initial
    }

    for ($i = 0; $i -lt $candidates.Count; $i++) {
        $c = $candidates[$i]
        $resolved = $null

        if (-not [string]::IsNullOrWhiteSpace($c.ArticleUrl)) {
            try {
                $articleHtml = Invoke-HttpGetText -Uri $c.ArticleUrl
                $resolved = Resolve-ApodMediaFromHtml `
                    -Html $articleHtml `
                    -FallbackTitle $c.Title `
                    -FallbackDate $c.Date `
                    -FallbackArticleUrl $c.ArticleUrl `
                    -FallbackImageUrl $c.FeedHdUrl
            }
            catch {
                Write-ApodLog -Level 'WARN' -Message "Could not load article page '$($c.ArticleUrl)': $($_.Exception.Message)"
            }
        }

        if ($null -eq $resolved) {
            $landingHtml = Invoke-HttpGetText -Uri $ApodLandingUrl
            $resolved = Resolve-ApodMediaFromHtml `
                -Html $landingHtml `
                -FallbackTitle $c.Title `
                -FallbackDate $c.Date `
                -FallbackArticleUrl $c.ArticleUrl `
                -FallbackImageUrl $c.FeedHdUrl
        }

        if ($resolved.MediaType -eq 'image') {
            if ($i -gt 0) {
                Write-ApodLog -Message "Selected most recent image APOD from $($resolved.Date): '$($resolved.Title)'."
            }
            return $resolved
        }

        if (-not $AllowFallbackToOlderImage) {
            return $resolved
        }

        Write-ApodLog -Message "APOD for $($c.Date) ('$($c.Title)') is '$($resolved.MediaType)'; checking previous day..."
    }

    throw "No valid image APOD entry could be found from $ApodLandingUrl."
}

function Get-ImageFormatFromBytes {
    param([Parameter(Mandatory)][byte[]]$Bytes)

    if ($Bytes.Length -lt 12) { return $null }

    # JPEG: FF D8 FF
    if ($Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8 -and $Bytes[2] -eq 0xFF) {
        return '.jpg'
    }
    # PNG: 89 50 4E 47 0D 0A 1A 0A
    if ($Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47) {
        return '.png'
    }
    # BMP: 42 4D
    if ($Bytes[0] -eq 0x42 -and $Bytes[1] -eq 0x4D) {
        return '.bmp'
    }
    # GIF: 47 49 46 38
    if ($Bytes[0] -eq 0x47 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x38) {
        return '.gif'
    }
    # WEBP: RIFF....WEBP
    if ($Bytes[0] -eq 0x52 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x46 -and
        $Bytes[8] -eq 0x57 -and $Bytes[9] -eq 0x45 -and $Bytes[10] -eq 0x42 -and $Bytes[11] -eq 0x50) {
        return '.webp'
    }

    return $null
}

function Save-ApodImage {
    param(
        [Parameter(Mandatory)][string[]]$CandidateUrls,
        [Parameter(Mandatory)][string]$Date,
        [Parameter(Mandatory)][string]$Title
    )

    if (-not (Test-Path -LiteralPath $ImagesDir)) {
        $null = New-Item -ItemType Directory -Path $ImagesDir -Force
    }

    $slug = ConvertTo-SafeSlug -Text $Title
    $tempFile = Join-Path $ImagesDir ".download-$([guid]::NewGuid().ToString('N')).tmp"
    $lastError = $null

    foreach ($url in $CandidateUrls) {
        try {
            Write-ApodLog -Message "Downloading image from: $url"
            Invoke-WebRequest -Uri $url -OutFile $tempFile -Headers @{ 'User-Agent' = $UserAgent } -TimeoutSec 60 -UseBasicParsing

            # -Force: on macOS, pwsh treats dot-prefixed files as hidden and Get-Item cannot find them otherwise.
            $fileInfo = Get-Item -LiteralPath $tempFile -Force
            if ($fileInfo.Length -lt 1024) {
                throw "Downloaded payload is unexpectedly small ($($fileInfo.Length) bytes)."
            }

            $headerBytes = [byte[]]::new(16)
            $fs = [System.IO.File]::OpenRead($tempFile)
            try {
                $read = $fs.Read($headerBytes, 0, $headerBytes.Length)
            }
            finally {
                $fs.Dispose()
            }

            $ext = Get-ImageFormatFromBytes -Bytes $headerBytes[0..($read - 1)]
            if ($null -eq $ext) {
                throw "Downloaded content from '$url' is not a recognized image format."
            }

            if ($ext -eq '.gif') {
                $finalPath = Join-Path $ImagesDir "${Date}_${slug}.png"
                Convert-PlatformGifToPng -SourcePath $tempFile -DestinationPath $finalPath
                Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
            }
            else {
                $finalPath = Join-Path $ImagesDir "${Date}_${slug}${ext}"
                Move-Item -LiteralPath $tempFile -Destination $finalPath -Force
            }

            return [PSCustomObject]@{
                FilePath    = $finalPath
                ResolvedUrl = $url
                Bytes       = (Get-Item -LiteralPath $finalPath).Length
            }
        }
        catch {
            $lastError = $_
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
            Write-ApodLog -Level 'WARN' -Message "Download candidate failed ($url): $($_.Exception.Message)"
        }
    }

    throw "All image download candidates failed. Last error: $($lastError.Exception.Message)"
}

function Remove-ExpiredImages {
    param(
        [int]$RetentionDays,
        [string]$ActiveFilePath
    )

    if ($RetentionDays -le 0 -or -not (Test-Path -LiteralPath $ImagesDir)) {
        return
    }

    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    Get-ChildItem -LiteralPath $ImagesDir -File | Where-Object {
        $_.FullName -ne $ActiveFilePath -and $_.LastWriteTime -lt $cutoff
    } | ForEach-Object {
        Write-ApodLog -Message "Removing old cached image: $($_.Name)"
        Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
    }
}

# --- Main Execution ---
try {
    $currentState = $null
    $hasValidCachedImage = $false

    if (Test-Path -LiteralPath $StatePath) {
        try {
            $currentState = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
            if ($currentState.LocalPath -and (Test-Path -LiteralPath $currentState.LocalPath)) {
                $hasValidCachedImage = $true
            }
        }
        catch {
            Write-ApodLog -Level 'WARN' -Message "Existing state file '$StatePath' could not be parsed; ignoring."
        }
    }

    $allowOlderFallback = $FallbackToLatestImage.IsPresent -or (-not $hasValidCachedImage)
    $apod = Resolve-TargetApod -AllowFallbackToOlderImage $allowOlderFallback

    if ($apod.MediaType -ne 'image' -or $apod.ImageUrls.Count -eq 0) {
        Write-ApodLog -Message "Today's APOD ('$($apod.Title)' on $($apod.Date)) is '$($apod.MediaType)', not an image. Keeping current wallpaper."
        return
    }

    $sameCachedApod = (-not $Force) -and $hasValidCachedImage -and ($currentState.Date -eq $apod.Date)
    if ($sameCachedApod -and ($currentState.FitStyle -eq $FitStyle) -and (Test-PlatformWallpaperActive -ExpectedPath $currentState.LocalPath)) {
        Write-ApodLog -Message "APOD for $($apod.Date) ('$($apod.Title)') is already active on desktop ($($currentState.LocalPath)). Use -Force to re-apply."
        return
    }

    if ($PSCmdlet.ShouldProcess("$PlatformName Desktop Wallpaper ($FitStyle)", "Set NASA APOD '$($apod.Title)' ($($apod.Date))")) {
        $saved = if ($sameCachedApod) {
            Write-ApodLog -Message "Applying cached APOD image on disk: $($currentState.LocalPath)"
            [PSCustomObject]@{
                FilePath    = $currentState.LocalPath
                ResolvedUrl = $currentState.ImageUrl
                Bytes       = (Get-Item -LiteralPath $currentState.LocalPath).Length
            }
        }
        else {
            Save-ApodImage -CandidateUrls $apod.ImageUrls -Date $apod.Date -Title $apod.Title
        }

        Set-PlatformDesktopWallpaper -ImagePath $saved.FilePath -Style $FitStyle

        $newState = [PSCustomObject]@{
            Date        = $apod.Date
            Title       = $apod.Title
            ArticleUrl  = $apod.ArticleUrl
            ImageUrl    = $saved.ResolvedUrl
            LocalPath   = $saved.FilePath
            Bytes       = $saved.Bytes
            FitStyle    = $FitStyle
            Platform    = $PlatformName
            UpdatedAt   = (Get-Date).ToString('o')
        }
        $newState | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $StatePath -Encoding UTF8

        Remove-ExpiredImages -RetentionDays $KeepDays -ActiveFilePath $saved.FilePath
        Write-ApodLog -Message "Updated $PlatformName desktop background to '$($apod.Title)' ($($apod.Date)) -> $($saved.FilePath) ($([Math]::Round($saved.Bytes / 1KB, 1)) KB, FitStyle=$FitStyle)."
    }
}
catch {
    Write-ApodLog -Level 'ERROR' -Message $_.Exception.Message
    throw
}
