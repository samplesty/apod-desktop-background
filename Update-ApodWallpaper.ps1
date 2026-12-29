#Requires -Version 7.0
<#
.SYNOPSIS
    Downloads today's NASA Astronomy Picture of the Day (APOD) and sets it as the Desktop Background (Windows & macOS).

.DESCRIPTION
    Fetches the latest NASA APOD from https://science.nasa.gov/apod/ (using the APOD Basic feed and
    article page to resolve the highest-resolution original asset), validates the downloaded image,
    applies the chosen desktop wallpaper fit style, updates the active desktop background on
    Windows or macOS, and maintains a "NASA APOD" shortcut on your Desktop pointing to the active
    picture's NASA article page.

    On days when NASA features a video or interactive embed instead of a photograph:
    - By default, automatically selects a random high-resolution APOD photograph from a previous day
      (keeping that chosen photo for the rest of the day unless -Force or -Random is passed).
    - If -FallbackToLatestImage is specified, falls back to the most recent image entry from the APOD feed instead.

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
    If today's APOD is a video/non-image, fall back to the most recent image from the recent APOD feed instead of picking a random archive photo.

.PARAMETER Random
    Pick and apply a random APOD photograph from the archive immediately, even if today's APOD is an image.

.PARAMETER Force
    Re-download and re-apply the wallpaper (or pick a fresh random APOD on a video day) even if today's wallpaper is already active.

.PARAMETER NoDesktopShortcut
    Skip creating or updating the "NASA APOD" web shortcut on the Desktop.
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
    [switch]$Random,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$NoDesktopShortcut
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'platforms/Platform.ps1')

if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = Get-PlatformDefaultOutputDirectory
}

$PlatformName      = Get-PlatformName
$ApodLandingUrl    = 'https://science.nasa.gov/apod/'
$ApodFeedUrl       = 'https://science.nasa.gov/feed/apod-basic/'
$ApodArchiveApiUrl = 'https://science.nasa.gov/wp-json/wp/v2/image-article'
$ApodRandomUrl     = 'https://science.nasa.gov/apod/random-apod/'
$ApodRandomApiUrl  = 'https://science.nasa.gov/wp-json/smd/v1/embed-post'
$UserAgent         = Get-PlatformUserAgent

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

    function Normalize-ApodUrl([string]$rawUrl) {
        if ([string]::IsNullOrWhiteSpace($rawUrl)) { return '' }
        $u = ConvertFrom-HtmlEntities $rawUrl
        if ($u.StartsWith('/')) {
            return "https://science.nasa.gov$u"
        }
        return $u
    }

    function Add-CandidateUrl([string]$rawUrl) {
        $u = Normalize-ApodUrl $rawUrl
        if ($u -match '^https?://' -and -not $urlList.Contains($u)) {
            $urlList.Add($u)
        }
    }

    $articleUrl = Normalize-ApodUrl $articleUrl

    $figAnchor = [regex]::Match($hero, '<figure[^>]*class="[^"]*hds-media-inner[^"]*"[^>]*>\s*<a[^>]+href="([^"]+)"', 'IgnoreCase,Singleline')
    if ($figAnchor.Success) {
        $href = Normalize-ApodUrl $figAnchor.Groups[1].Value
        if ($href -match '/image-article/') {
            if ([string]::IsNullOrWhiteSpace($articleUrl)) {
                $articleUrl = $href
            }
        }
        elseif ($href -match '/content/dam/|\.(?:jpe?g|png|bmp|webp|gif)(?:\?|$)') {
            Add-CandidateUrl $href
        }
    }

    if ([string]::IsNullOrWhiteSpace($articleUrl)) {
        $articleAnchor = [regex]::Match($hero, '<a[^>]+href="([^"]*/image-article/[^"]+)"', 'IgnoreCase,Singleline')
        if ($articleAnchor.Success) {
            $candidateArticleUrl = Normalize-ApodUrl $articleAnchor.Groups[1].Value
            if ($candidateArticleUrl -match '^https?://') {
                $articleUrl = $candidateArticleUrl
            }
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

function Invoke-RandomApodHtmlFetch {
    $requestBody = @{
        currentPostId = 1260551
        attributes    = @{
            selectedPostTypes                = @('image-article')
            selectedCategory                 = '22766'
            selectedInternalTerm             = '0'
            selectedOrg                      = '22768'
            displayFeaturedImageAndTitleOnly = $false
            randomizePost                    = $true
        }
    } | ConvertTo-Json -Depth 5

    try {
        $resp = Invoke-RestMethod `
            -Method Post `
            -Uri $ApodRandomApiUrl `
            -Headers @{ 'User-Agent' = $UserAgent } `
            -ContentType 'application/json' `
            -Body $requestBody `
            -TimeoutSec 30
        if ($null -ne $resp -and -not [string]::IsNullOrWhiteSpace($resp.html)) {
            return [string]$resp.html
        }
    }
    catch {
        Write-Verbose "Random APOD REST endpoint failed ($($_.Exception.Message)); falling back to $ApodRandomUrl."
    }

    return Invoke-HttpGetText -Uri "${ApodRandomUrl}?cb=$([guid]::NewGuid().ToString('N'))"
}

function Resolve-RandomModernLandscapeApod {
    param([string]$ExcludeDate = '')

    # Query a random page from the last ~3 years of APODs (category 22766) with embedded media dimensions
    for ($pageAttempt = 1; $pageAttempt -le 3; $pageAttempt++) {
        $randomPage = Get-Random -Minimum 1 -Maximum 46
        $uri = "${ApodArchiveApiUrl}?categories=22766&per_page=25&page=${randomPage}&_embed=wp:featuredmedia"

        try {
            $posts = @(Invoke-RestMethod -Uri $uri -Headers @{ 'User-Agent' = $UserAgent } -TimeoutSec 30)
            if ($posts.Count -eq 0) { continue }

            foreach ($post in ($posts | Sort-Object { Get-Random })) {
                $postDate = ''
                $parsedDt = [datetime]::MinValue
                if ($post.date -and [datetime]::TryParse([string]$post.date, [ref]$parsedDt)) {
                    $postDate = $parsedDt.ToString('yyyy-MM-dd')
                }
                if (-not [string]::IsNullOrWhiteSpace($ExcludeDate) -and $postDate -eq $ExcludeDate) {
                    continue
                }

                $fm = $null
                if ($post._embedded -and $post._embedded.PSObject.Properties['wp:featuredmedia']) {
                    $fmArr = @($post._embedded.'wp:featuredmedia')
                    if ($fmArr.Count -gt 0) { $fm = $fmArr[0] }
                }
                if ($null -eq $fm -or $null -eq $fm.media_details) { continue }

                $w = 0
                $h = 0
                if ($fm.media_details.PSObject.Properties['width'])  { $w = [int]$fm.media_details.width }
                if ($fm.media_details.PSObject.Properties['height']) { $h = [int]$fm.media_details.height }
                $srcUrl = if ($fm.PSObject.Properties['source_url']) { [string]$fm.source_url } else { '' }

                # Require genuine high-res landscape desktop proportions (>= 1800x1000, aspect ratio 1.25..2.6)
                if ($w -lt 1800 -or $h -lt 1000) { continue }
                $aspect = $w / [double]$h
                if ($aspect -lt 1.25 -or $aspect -gt 2.6) { continue }
                if ($srcUrl -match 'first_frame') { continue }

                $rawTitle = if ($post.title -and $post.title.rendered) { ConvertFrom-HtmlEntities ([string]$post.title.rendered) } else { '' }
                $cleanTitle = ($rawTitle -replace '^APOD:\s*\d{4}\s+[A-Za-z]+\s+\d{1,2}\s*[\u2013\u2014:-]\s*', '').Trim()
                $articleLink = [string]$post.link

                if (-not [string]::IsNullOrWhiteSpace($articleLink)) {
                    $articleHtml = Invoke-HttpGetText -Uri $articleLink
                    $resolved = Resolve-ApodMediaFromHtml `
                        -Html $articleHtml `
                        -FallbackTitle $cleanTitle `
                        -FallbackDate $postDate `
                        -FallbackArticleUrl $articleLink `
                        -FallbackImageUrl $srcUrl

                    if ($resolved.MediaType -eq 'image' -and $resolved.ImageUrls.Count -gt 0) {
                        Write-ApodLog -Message "Selected random widescreen APOD from $($resolved.Date) (${w}x${h}): '$($resolved.Title)'."
                        return $resolved
                    }
                }
            }
        }
        catch {
            Write-Verbose "Modern APOD archive page $randomPage lookup failed: $($_.Exception.Message)"
        }
    }

    return $null
}

function Resolve-RandomApodImage {
    param([string]$ExcludeDate = '')

    $modernPick = Resolve-RandomModernLandscapeApod -ExcludeDate $ExcludeDate
    if ($null -ne $modernPick) {
        return $modernPick
    }

    $maxAttempts = 10
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            $randomHtml = Invoke-RandomApodHtmlFetch
            $candidate = Resolve-ApodMediaFromHtml -Html $randomHtml

            if ($candidate.MediaType -ne 'image' -or $candidate.ImageUrls.Count -eq 0) {
                Write-Verbose "Random draw #$attempt ('$($candidate.Title)') is '$($candidate.MediaType)'; drawing again..."
                continue
            }

            if (-not [string]::IsNullOrWhiteSpace($ExcludeDate) -and $candidate.Date -eq $ExcludeDate) {
                Write-Verbose "Random draw #$attempt matched excluded date ($ExcludeDate); drawing again..."
                continue
            }

            # Require high-res landscape proportions (>= 1600px wide, aspect >= 1.25) during the first 8 draws
            if ($attempt -le 8) {
                $hero = Get-HeroSection -Html $randomHtml
                $imgTag = [regex]::Match($hero, '<img\b[^>]+>', 'IgnoreCase').Value
                if ($imgTag) {
                    $wMatch = [regex]::Match($imgTag, '\bwidth="(\d+)"', 'IgnoreCase')
                    $hMatch = [regex]::Match($imgTag, '\bheight="(\d+)"', 'IgnoreCase')
                    if ($wMatch.Success -and $hMatch.Success) {
                        $w = [int]$wMatch.Groups[1].Value
                        $h = [int]$hMatch.Groups[1].Value
                        if ($w -gt 0 -and $h -gt 0) {
                            $aspect = $w / [double]$h
                            if ($w -lt 1600 -or $aspect -lt 1.25 -or $aspect -gt 2.6) {
                                Write-Verbose "Random draw #$attempt ('$($candidate.Title)', ${w}x${h}) is not high-res landscape; drawing again..."
                                continue
                            }
                        }
                    }
                }
            }

            $resolved = $candidate
            if ($candidate.ArticleUrl -and $candidate.ArticleUrl -ne $ApodLandingUrl -and $candidate.ArticleUrl -match '/image-article/') {
                try {
                    $articleHtml = Invoke-HttpGetText -Uri $candidate.ArticleUrl
                    $articleResolved = Resolve-ApodMediaFromHtml `
                        -Html $articleHtml `
                        -FallbackTitle $candidate.Title `
                        -FallbackDate $candidate.Date `
                        -FallbackArticleUrl $candidate.ArticleUrl
                    if ($articleResolved.MediaType -eq 'image' -and $articleResolved.ImageUrls.Count -gt 0) {
                        $resolved = $articleResolved
                    }
                }
                catch {
                    Write-Verbose "Could not fetch full article page for random APOD '$($candidate.ArticleUrl)': $($_.Exception.Message)"
                }
            }

            Write-ApodLog -Message "Selected random APOD from $($resolved.Date): '$($resolved.Title)'."
            return $resolved
        }
        catch {
            Write-Verbose "Random APOD attempt #$attempt failed: $($_.Exception.Message)"
        }
    }

    Write-ApodLog -Level 'WARN' -Message 'Random APOD generator did not return an image after multiple attempts; falling back to latest feed image.'
    return Resolve-TargetApod -AllowFallbackToOlderImage $true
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

            $finalItem = Get-Item -LiteralPath $finalPath
            $finalItem.LastWriteTime = Get-Date

            return [PSCustomObject]@{
                FilePath    = $finalPath
                ResolvedUrl = $url
                Bytes       = $finalItem.Length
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

function Sync-ApodDesktopShortcut {
    param(
        [string]$ArticleUrl
    )

    if ($NoDesktopShortcut) {
        return
    }

    $targetUrl = if (-not [string]::IsNullOrWhiteSpace($ArticleUrl)) { $ArticleUrl } else { $ApodLandingUrl }
    if (-not $Force -and (Test-PlatformDesktopShortcutCurrent -Url $targetUrl)) {
        return
    }

    $shortcutPath = Get-PlatformDesktopShortcutPath
    if ([string]::IsNullOrWhiteSpace($shortcutPath)) {
        Write-ApodLog -Level 'WARN' -Message 'Could not determine Desktop folder path; skipping desktop shortcut update.'
        return
    }

    if ($PSCmdlet.ShouldProcess($shortcutPath, "Update NASA APOD desktop shortcut -> $targetUrl")) {
        try {
            $result = Set-PlatformDesktopShortcut -Url $targetUrl
            if ($null -ne $result -and $result.Updated) {
                Write-ApodLog -Message "Updated desktop shortcut '$($result.Path)' -> $($result.Url)"
            }
        }
        catch {
            Write-ApodLog -Level 'WARN' -Message "Could not update desktop shortcut '$shortcutPath': $($_.Exception.Message)"
        }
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

    $prevAppliedForDate = ''
    $prevDate = ''
    if ($null -ne $currentState) {
        if ($currentState.PSObject.Properties['Date'] -and $currentState.Date) {
            $prevDate = [string]$currentState.Date
        }
        if ($currentState.PSObject.Properties['AppliedForDate'] -and $currentState.AppliedForDate) {
            $prevAppliedForDate = [string]$currentState.AppliedForDate
        }
        else {
            $prevAppliedForDate = $prevDate
        }
    }

    $isRandomSelection = $false
    $reusingTodayRandomCache = $false

    if ($Random) {
        $targetScheduleDate = (Get-Date).ToString('yyyy-MM-dd')
        $apod = Resolve-RandomApodImage -ExcludeDate $prevDate
        $isRandomSelection = $true
    }
    else {
        $apod = Resolve-TargetApod -AllowFallbackToOlderImage $FallbackToLatestImage.IsPresent
        $targetScheduleDate = $apod.Date

        if ($apod.MediaType -ne 'image' -or $apod.ImageUrls.Count -eq 0) {
            if (-not $Force -and $hasValidCachedImage -and ($prevAppliedForDate -eq $targetScheduleDate)) {
                $cachedArticleUrl = if ($currentState.PSObject.Properties['ArticleUrl'] -and $currentState.ArticleUrl) { [string]$currentState.ArticleUrl } else { $ApodLandingUrl }
                if (($currentState.FitStyle -eq $FitStyle) -and (Test-PlatformWallpaperActive -ExpectedPath $currentState.LocalPath)) {
                    Sync-ApodDesktopShortcut -ArticleUrl $cachedArticleUrl
                    Write-ApodLog -Message "Today's APOD ('$($apod.Title)' on $targetScheduleDate) is '$($apod.MediaType)'; random fallback APOD '$($currentState.Title)' ($($currentState.Date)) is already active on desktop. Use -Force to pick a new random APOD."
                    return
                }

                Write-ApodLog -Message "Today's APOD ('$($apod.Title)' on $targetScheduleDate) is '$($apod.MediaType)'; re-applying cached fallback APOD '$($currentState.Title)' ($($currentState.Date))."
                $apod = [PSCustomObject]@{
                    Date       = $currentState.Date
                    Title      = $currentState.Title
                    ArticleUrl = $cachedArticleUrl
                    MediaType  = 'image'
                    ImageUrls  = @($currentState.ImageUrl)
                }
                $isRandomSelection = $true
                $reusingTodayRandomCache = $true
            }
            else {
                Write-ApodLog -Message "Today's APOD ('$($apod.Title)' on $targetScheduleDate) is '$($apod.MediaType)', not an image; picking a random APOD photo from a previous day..."
                $apod = Resolve-RandomApodImage -ExcludeDate $prevDate
                $isRandomSelection = $true
            }
        }
    }

    $sameCachedApod = (-not $Force) -and (-not $Random) -and $hasValidCachedImage -and (
        $reusingTodayRandomCache -or ((-not $isRandomSelection) -and ($prevDate -eq $apod.Date))
    )
    if ($sameCachedApod -and ($currentState.FitStyle -eq $FitStyle) -and (Test-PlatformWallpaperActive -ExpectedPath $currentState.LocalPath)) {
        Sync-ApodDesktopShortcut -ArticleUrl $apod.ArticleUrl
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
        elseif ($isRandomSelection) {
            $downloaded = $null
            for ($dlAttempt = 1; $dlAttempt -le 3; $dlAttempt++) {
                try {
                    $downloaded = Save-ApodImage -CandidateUrls $apod.ImageUrls -Date $apod.Date -Title $apod.Title
                    break
                }
                catch {
                    if ($dlAttempt -eq 3) { throw }
                    Write-ApodLog -Level 'WARN' -Message "Random APOD download failed ($($_.Exception.Message)); drawing another random APOD..."
                    $apod = Resolve-RandomApodImage -ExcludeDate $apod.Date
                }
            }
            $downloaded
        }
        else {
            Save-ApodImage -CandidateUrls $apod.ImageUrls -Date $apod.Date -Title $apod.Title
        }

        Set-PlatformDesktopWallpaper -ImagePath $saved.FilePath -Style $FitStyle

        $newState = [PSCustomObject]@{
            Date             = $apod.Date
            AppliedForDate   = $targetScheduleDate
            IsRandomFallback = $isRandomSelection
            Title            = $apod.Title
            ArticleUrl       = $apod.ArticleUrl
            ImageUrl         = $saved.ResolvedUrl
            LocalPath        = $saved.FilePath
            Bytes            = $saved.Bytes
            FitStyle         = $FitStyle
            Platform         = $PlatformName
            UpdatedAt        = (Get-Date).ToString('o')
        }
        $newState | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $StatePath -Encoding UTF8

        Remove-ExpiredImages -RetentionDays $KeepDays -ActiveFilePath $saved.FilePath
        Write-ApodLog -Message "Updated $PlatformName desktop background to '$($apod.Title)' ($($apod.Date)) -> $($saved.FilePath) ($([Math]::Round($saved.Bytes / 1KB, 1)) KB, FitStyle=$FitStyle)."
    }

    Sync-ApodDesktopShortcut -ArticleUrl $apod.ArticleUrl
}
catch {
    Write-ApodLog -Level 'ERROR' -Message $_.Exception.Message
    throw
}
