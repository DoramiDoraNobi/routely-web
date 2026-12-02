param(
    [string]$AndroidProjectDir = "C:\Users\User\AndroidStudioProjects\Routely",
    [string]$WebsiteDir = $PSScriptRoot,
    [switch]$PushToGitHub
)

$ErrorActionPreference = "Stop"

function Clean-MarkdownText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    $clean = $Text
    $clean = $clean -replace '\*\*(.+?)\*\*', '$1'
    $clean = $clean -replace '`([^`]+)`', '$1'
    $clean = $clean -replace '\$([^\$]+)\$', '$1'
    $clean = $clean -replace '\\le', '<='
    $clean = $clean -replace '\\ge', '>='
    $clean = $clean -replace '\\sim', '~'
    $clean = $clean -replace '\\text\{([^}]*)\}', '$1'
    $clean = $clean -replace '\\circ', '°'
    $clean = $clean -replace '\s+', ' '
    return $clean.Trim()
}

function Format-IndonesianDate {
    param([datetime]$DateValue, [bool]$IncludeTime = $false)
    $months = @{
        1 = "Jan"; 2 = "Feb"; 3 = "Mar"; 4 = "Apr"; 5 = "Mei"; 6 = "Jun";
        7 = "Jul"; 8 = "Agu"; 9 = "Sep"; 10 = "Okt"; 11 = "Nov"; 12 = "Des"
    }
    $mName = $months[$DateValue.Month]
    if ($IncludeTime) {
        return "{0} {1} {2}, {3:HH:mm} WIB" -f $DateValue.Day, $mName, $DateValue.Year, $DateValue
    }
    return "{0} {1} {2}" -f $DateValue.Day, $mName, $DateValue.Year
}

function Get-AndroidVersionLabel {
    param([int]$MinSdk)
    $map = @{
        21 = "Android 5.0+"; 22 = "Android 5.1+"; 23 = "Android 6.0+";
        24 = "Android 7.0+"; 25 = "Android 7.1+"; 26 = "Android 8.0+";
        27 = "Android 8.1+"; 28 = "Android 9.0+"; 29 = "Android 10+";
        30 = "Android 11+"; 31 = "Android 12+"; 33 = "Android 13+";
        34 = "Android 14+"; 35 = "Android 15+"; 36 = "Android 16+"
    }
    if ($map.ContainsKey($MinSdk)) { return $map[$MinSdk] }
    return "Android API $MinSdk+"
}

# 1. Validate Android project files
$gradlePath = Join-Path $AndroidProjectDir "app\build.gradle.kts"
$changelogPath = Join-Path $AndroidProjectDir "CHANGELOG.md"

if (-not (Test-Path $gradlePath)) {
    throw "File build.gradle.kts tidak ditemukan di: $gradlePath"
}

$gradleContent = [System.IO.File]::ReadAllText($gradlePath, [System.Text.Encoding]::UTF8)

$appId = if ($gradleContent -match 'applicationId\s*=\s*"([^"]+)"') { $Matches[1] } else { "com.example.routely" }
$minSdk = if ($gradleContent -match 'minSdk\s*=\s*(\d+)') { [int]$Matches[1] } else { 26 }
$targetSdk = if ($gradleContent -match 'targetSdk\s*=\s*(\d+)') { [int]$Matches[1] } else { 36 }
$versionCode = if ($gradleContent -match 'versionCode\s*=\s*(\d+)') { [int]$Matches[1] } else { 1 }
$versionName = if ($gradleContent -match 'versionName\s*=\s*"([^"]+)"') { $Matches[1] } else { "1.0" }

# 2. Pick newest APK between debug and release
$apkCandidates = @(
    @{ Type = "release"; Path = (Join-Path $AndroidProjectDir "app\build\outputs\apk\release\app-release.apk") },
    @{ Type = "debug";   Path = (Join-Path $AndroidProjectDir "app\build\outputs\apk\debug\app-debug.apk") }
) | Where-Object { Test-Path $_.Path } | ForEach-Object {
    $item = Get-Item $_.Path
    [PSCustomObject]@{
        Type = $_.Type
        Item = $item
    }
} | Sort-Object { $_.Item.LastWriteTime } -Descending

if (-not $apkCandidates -or $apkCandidates.Count -eq 0) {
    throw "Belum ada file APK yang ditemukan di $AndroidProjectDir\app\build\outputs\apk"
}

$newestApk = $apkCandidates[0]
$sourceApk = $newestApk.Item
$sourceHash = (Get-FileHash -Path $sourceApk.FullName -Algorithm SHA256).Hash.ToLowerInvariant()

$downloadsDir = Join-Path $WebsiteDir "downloads"
if (-not (Test-Path $downloadsDir)) {
    New-Item -ItemType Directory -Force -Path $downloadsDir | Out-Null
}
$targetApkPath = Join-Path $downloadsDir "routely.apk"

$apkUpdated = $false
if (-not (Test-Path $targetApkPath)) {
    Copy-Item $sourceApk.FullName $targetApkPath -Force
    $apkUpdated = $true
} else {
    $targetHash = (Get-FileHash -Path $targetApkPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($targetHash -ne $sourceHash) {
        Copy-Item $sourceApk.FullName $targetApkPath -Force
        $apkUpdated = $true
    }
}

$sizeMb = ([math]::Round($sourceApk.Length / 1MB, 1)).ToString([System.Globalization.CultureInfo]::InvariantCulture) + " MB"

# 3. Parse CHANGELOG.md
$releases = @()
if (Test-Path $changelogPath) {
    $lines = [System.IO.File]::ReadAllLines($changelogPath, [System.Text.Encoding]::UTF8)
    $current = $null
    $inFeatures = $false
    $inVerification = $false

    foreach ($rawLine in $lines) {
        $line = $rawLine.Trim()

        if ($line -match '^##\s+\[(\d{4}-\d{2}-\d{2})\]\s+[—-]\s+(.+)$') {
            if ($null -ne $current) {
                $releases += $current
            }
            $dateStr = $Matches[1]
            $parsedDate = [datetime]::ParseExact($dateStr, "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture)
            $current = [ordered]@{
                date          = $dateStr
                dateFormatted = Format-IndonesianDate -DateValue $parsedDate -IncludeTime $false
                title         = Clean-MarkdownText $Matches[2]
                highlights    = New-Object System.Collections.Generic.List[string]
                verification  = New-Object System.Collections.Generic.List[string]
            }
            $inFeatures = $false
            $inVerification = $false
            continue
        }

        if ($null -eq $current) { continue }

        if ($line -match '^###\s+') {
            $inFeatures = ($line -match 'Fitur Baru|Peningkatan Kode')
            $inVerification = ($line -match 'Verifikasi')
            continue
        }

        if ($inFeatures -and $line -match '^-\s+\*\*(.+?)\*\*(.*)$') {
            $itemTitle = Clean-MarkdownText $Matches[1]
            if ($itemTitle -and $current.highlights.Count -lt 6) {
                $current.highlights.Add($itemTitle.TrimEnd(':'))
            }
            continue
        }

        if ($inVerification -and $line -match '^-\s+(.+)$') {
            $verText = Clean-MarkdownText $Matches[1]
            if ($verText -and $current.verification.Count -lt 3) {
                $current.verification.Add($verText)
            }
            continue
        }
    }

    if ($null -ne $current) {
        $releases += $current
    }
}

$releasesForJson = @($releases | Select-Object -First 8 | ForEach-Object {
    [ordered]@{
        date          = $_.date
        dateFormatted = $_.dateFormatted
        title         = $_.title
        highlights    = @($_.highlights)
        verification  = @($_.verification)
    }
})

$latestRelease = if ($releasesForJson.Count -gt 0) {
    $releasesForJson[0]
} else {
    [ordered]@{
        date          = $sourceApk.LastWriteTime.ToString("yyyy-MM-dd")
        dateFormatted = Format-IndonesianDate -DateValue $sourceApk.LastWriteTime -IncludeTime $false
        title         = "Routely Android Build"
        highlights    = @("Build terbaru dari proyek Android Routely")
        verification  = @()
    }
}

# 4. Write version.json (UTF-8 without BOM)
$now = Get-Date
$payload = [ordered]@{
    app = [ordered]@{
        name        = "Routely"
        packageId   = $appId
        versionName = $versionName
        versionCode = $versionCode
        displayVersion = "v$versionName (Build $versionCode)"
        minSdk      = $minSdk
        minAndroid  = Get-AndroidVersionLabel -MinSdk $minSdk
        targetSdk   = $targetSdk
    }
    apk = [ordered]@{
        fileName         = "Routely-v$versionName-b$versionCode.apk"
        downloadUrl      = "downloads/routely.apk"
        sizeBytes        = $sourceApk.Length
        sizeFormatted    = $sizeMb
        sha256           = $sourceHash
        sha256Short      = $sourceHash.Substring(0, 12)
        buildType        = $newestApk.Type
        builtAtIso       = $sourceApk.LastWriteTime.ToString("yyyy-MM-ddTHH:mm:ssK")
        builtAtFormatted = Format-IndonesianDate -DateValue $sourceApk.LastWriteTime -IncludeTime $true
    }
    syncedAtIso       = $now.ToString("yyyy-MM-ddTHH:mm:ssK")
    syncedAtFormatted = Format-IndonesianDate -DateValue $now -IncludeTime $true
    totalReleases     = $releases.Count
    latestRelease     = $latestRelease
    releases          = $releasesForJson
}

$jsonPath = Join-Path $WebsiteDir "version.json"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# Skip rewriting version.json if app/apk/releases content did not change (prevents noisy commits)
$coreNew = [ordered]@{
    app           = $payload.app
    apk           = $payload.apk
    totalReleases = $payload.totalReleases
    latestRelease = $payload.latestRelease
    releases      = $payload.releases
} | ConvertTo-Json -Depth 6

$shouldWriteJson = $true
if (Test-Path $jsonPath) {
    try {
        $existingObj = [System.IO.File]::ReadAllText($jsonPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $coreOld = [ordered]@{
            app           = $existingObj.app
            apk           = $existingObj.apk
            totalReleases = $existingObj.totalReleases
            latestRelease = $existingObj.latestRelease
            releases      = $existingObj.releases
        } | ConvertTo-Json -Depth 6
        if ($coreNew -eq $coreOld) {
            $shouldWriteJson = $false
        }
    } catch {
        $shouldWriteJson = $true
    }
}

if ($shouldWriteJson) {
    $jsonText = $payload | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($jsonPath, $jsonText, $utf8NoBom)
    Write-Output "Synced version.json -> v$versionName (Build $versionCode), APK: $($newestApk.Type) ($sizeMb, updated=$apkUpdated), Releases: $($releases.Count)"
} else {
    Write-Output "No Android changes detected -> v$versionName (Build $versionCode), APK: $($newestApk.Type) ($sizeMb, updated=$apkUpdated), Releases: $($releases.Count)"
}

# 5. Optional auto-push to GitHub Pages repo
if ($PushToGitHub) {
    Push-Location $WebsiteDir
    $prevErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $statusLines = git status --porcelain 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git status gagal: $statusLines" }

        if ($statusLines) {
            git -c core.autocrlf=false add index.html version.json downloads/routely.apk sync-from-android.ps1 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "git add gagal" }

            $staged = git diff --cached --name-only 2>&1
            if ($staged) {
                $commitMsg = "chore(sync): Routely Android v$versionName ($($latestRelease.date))"
                $commitOut = git commit -m $commitMsg 2>&1
                if ($LASTEXITCODE -ne 0) { throw "git commit gagal: $commitOut" }

                $pushOut = git push origin main 2>&1
                if ($LASTEXITCODE -ne 0) { throw "git push gagal: $pushOut" }
                Write-Output "Pushed website updates to GitHub: $commitMsg"
            } else {
                Write-Output "No staged website changes to push."
            }
        } else {
            Write-Output "Website already up to date with GitHub."
        }
    } finally {
        $ErrorActionPreference = $prevErrorAction
        Pop-Location
    }
}
