# download-updates.ps1
# Download the cumulative-update .msu file for Windows 11 IoT Enterprise
# LTSC 2024 (build 26100) into the REINSTALL-DATA partition, so the
# first-boot automation can install them offline at the next reinstall.
#
# Run this on the target machine BEFORE running reinstall.bat, AFTER the
# DATA partition exists (NTFS volume label REINSTALL-DATA). Run as
# Administrator (right-click PowerShell -> Run as administrator).
#
#   powershell -ExecutionPolicy Bypass -File download-updates.ps1
#
# Download URLs were taken from the Microsoft Update Catalog download dialog
# on 2026-12-02 and verified: KB5132061 was verified by HTTP range request
# (total size matched, server supports resume). The URL points at
# Microsoft's delivery CDN (catalog.sf.dl.delivery.mp.microsoft.com).
# If Microsoft replaces a file (new revision of the same KB), the URL and
# SHA below must be updated: search the KB number on
# catalog.update.microsoft.com, open the download dialog, and copy the
# direct link. The script checks the size and SHA-256 of every download,
# so a stale URL fails loudly instead of installing the wrong file.
#
# 2026-12-02 live verification: the KB5132061 .msu from the Catalog installs
# directly on 26100.1742 without KB5043080 (the checkpoint) installed first,
# so KB5043080 is not downloaded at all. KB5132061 is the only (required) file.
#
# Section 34 (2026-12-14): before downloading, the script checks the
# Microsoft Update Catalog for a newer Windows 11 24H2 x64 cumulative
# update than the built-in KB5132061 (26100.9974). If one is found,
# its .msu file(s) are downloaded instead (checkpoint + target when
# the Catalog lists both), verified by the SHA1 embedded in the file
# name. Any failure in the check (no result, parse failure, network
# blocked, download failure) falls back to the built-in KB5132061
# below; the check never blocks the prepare flow.
#
# Behaviour:
#   - Finds the DATA partition by its NTFS label (no drive letter is
#     hard-coded; D: or E: are never assumed to exist).
#   - Creates DATA:\updates\ if missing.
#   - A file that is already present with a matching hash is skipped.
#   - Section 38: if the Catalog is unreachable but DATA\updates\
#     already caches a hash-verified target newer than the built-in
#     KB, that cache is used and the built-in is not downloaded.
#     Stale targets are removed only after the new set downloaded
#     OK, so a failed download never destroys a usable cache.
#   - One cumulative update is required: if neither the Catalog
#     update nor the built-in KB5132061 can be downloaded, the
#     script aborts with exit code 1.
#   - Section 96: before any download, caches belonging to the
#     OTHER Windows variants are deleted (ISO cache in DATA\cache
#     and .msu files in DATA\updates), because DATA is 15 GB and
#     holds one variant set; section 79 removed the other
#     version's .msu only after the new set downloaded, which is
#     too late when the disk fills mid-download (2026-12-29:
#     Win10 set + Win11 checkpoint left 535 MB, KB5143899 BITS
#     TransientError "not enough disk space"). Same-variant
#     caches are kept and still hit. DATA\fod is kept: its only
#     file (NetFx3 CAB, ~71 MB) carries no variant in its name,
#     so it cannot be told apart per variant. After cleanup the
#     free space is checked against this variant's estimated
#     need (ISO cache if absent + update set + margin); not
#     enough space fails here with the numbers, before any
#     download starts.
#   - Downloads use BITS (Start-BitsTransfer), which resumes an
#     interrupted transfer from its persisted job. Section 95: a BITS
#     job in TransientError/Error, or with no byte progress for 120
#     seconds, is cancelled and the download falls back to curl.exe
#     (built into Windows 10/11, resumes with -C -), then to
#     Invoke-WebRequest. No path waits forever: BITS and curl both
#     have a 7200-second overall cap.
#   - After every download the size and SHA-256 are verified. A mismatch
#     deletes the file and aborts with a manual-download hint.
#   - No password is generated, read, or written by this script.
#
# This script is pure ASCII with CRLF endings.

param(
    [ValidateSet("10", "11")]
    [string]$WinVer = "11",
    # Section 96: full variant for cache cleanup. Win11 zh and
    # Win11 English share the WinVer 11 update set but have
    # separate ISO caches, so prepare passes the variant through.
    [ValidateSet("10", "11", "11EN")]
    [string]$Variant = ""
)
if ($Variant -eq "") { $Variant = $WinVer }

$DataLabel = "REINSTALL-DATA"
$UpdatesDirName = "updates"

# Built-in fallback: KB5132061 (26100.9974), used when the Catalog
# check finds nothing newer or fails. Name matches the generic
# pattern the first-boot automation installs
# (windows11.0-kb*-x64_*.msu). Keep Url and Sha256 in sync: if the
# Catalog file is replaced, both must be updated together.
$BuiltinKb = 5132061
$BuiltinBuild = 9974
$Files = @(
    @{
        Name   = "windows11.0-kb5132061-x64_aedc878e9e078df2ec7e2cfb98dd5b21831cdbcc.msu"
        Url    = "https://catalog.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/5775e69a-9a06-44b1-9b51-4bb89c81f212/public/windows11.0-kb5132061-x64_aedc878e9e078df2ec7e2cfb98dd5b21831cdbcc.msu"
        Sha256 = "8966A4EA203519C0E082DC1193580B723EC86E21BD72009AC9781E8014AE798B"
        Size   = 4730812571
        Required = $true
    }
)

# Section 69: Windows 10 LTSC 2021 (21H2, build 19044) has no
# built-in fallback .msu; Catalog only, failure skips the update.
# Section 74: Windows 10 cumulative updates released after
# 2025-07-08 (e.g. KB5143583, build 19044.7943) require the
# 2025-07-08 update KB5062554 (build 19044.6093, SSU 19044.6088)
# installed first when installing the standalone Catalog package
# (Microsoft KB5143583 notes). The LTSC 2021 base image is
# 19044.1288, so downloading only the latest .msu leaves first-boot
# with a package wusa will not apply. Win10 therefore downloads
# KB5062554 as a checkpoint plus the latest update; first-boot
# installs the checkpoint in UPD1, reboots, then the latest in UPD2.
$Win10CheckpointKb = 5062554
if ($WinVer -eq "10") {
    $CatalogQuery = "Cumulative Update for Windows 10 Version 21H2 for x64-based Systems"
    $CatalogVersionTag = "version 21H2"
    $CatalogBuildPrefix = "19044"
    $MsuPrefix = "windows10.0"
} else {
    $CatalogQuery = "Cumulative Update for Windows 11 Version 24H2 for x64-based Systems"
    $CatalogVersionTag = "version 24H2"
    $CatalogBuildPrefix = "26100"
    $MsuPrefix = "windows11.0"
}

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
}

function Get-DataDrive {
    $v = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
    if ($null -eq $v) { return $null }
    return $v.DriveLetter
}

function Get-EntryHash {
    param([hashtable]$Entry, [string]$Path)
    # Built-in entries carry Sha256; Catalog entries carry the SHA1
    # embedded in the .msu file name. Returns $null on error.
    try {
        if ($Entry.ContainsKey("Sha1") -and $Entry.Sha1) {
            return (Get-FileHash -Path $Path -Algorithm SHA1 -ErrorAction Stop).Hash.ToUpperInvariant()
        }
        return (Get-FileHash -Path $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant()
    } catch {
        return $null
    }
}

function Get-EntryExpectedHash {
    param([hashtable]$Entry)
    if ($Entry.ContainsKey("Sha1") -and $Entry.Sha1) { return $Entry.Sha1.ToUpperInvariant() }
    return $Entry.Sha256.ToUpperInvariant()
}

function Test-RemoteSize {
    param([string]$Url, [long]$ExpectedSize)
    # HEAD check: catches a stale URL early. A failed HEAD is only a
    # warning (some networks block HEAD); the SHA-256 check after the
    # download is the real verification.
    try {
        $r = Invoke-WebRequest -Uri $Url -Method Head -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
        $len = $r.Headers["Content-Length"]
        if ($null -ne $len) {
            $n = 0
            if ([long]::TryParse([string]$len, [ref]$n)) {
                if ($n -ne $ExpectedSize) {
                    Write-Log ("  [remote] size mismatch: server reports {0} bytes, expected {1}. The Catalog URL may be stale." -f $n, $ExpectedSize)
                    return $false
                }
            }
        }
        Write-Log "  [remote] HEAD OK, size matches."
        return $true
    } catch {
        Write-Log ("  [remote] HEAD check failed ({0}); continuing, SHA-256 will decide." -f $_.Exception.Message)
        return $true
    }
}

function Invoke-BitsDownload {
    param([string]$Url, [string]$Destination, [string]$DisplayName)
    # Section 95: never wait on BITS forever. A job that enters
    # TransientError/Error, or makes no byte progress for 120
    # seconds, is cancelled and $false is returned so the caller
    # falls back to curl.exe. (2026-12-29: KB5143899 sat at 0% in
    # TransientError for 40 minutes; the old loop only handled the
    # "Error" state and printed 0% forever.)
    $stallLimitSec = 120
    $overallLimitSec = 7200
    # Resume a suspended BITS job from a previous run, if one exists.
    # A previous job already in Error/TransientError is removed and
    # reported as failed right away so the fallback runs instead of
    # resuming into the same stall.
    $job = Get-BitsTransfer -Name $DisplayName -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $job) {
        if ($job.JobState -eq "Transferred") {
            Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
            return $true
        }
        if ($job.JobState -in @("Error", "TransientError")) {
            $reason = ""
            if ($null -ne $job.ErrorDescription) { $reason = $job.ErrorDescription }
            Write-Log ("  [bits] previous job is {0} ({1}); cancelling it, will fall back." -f $job.JobState, $reason)
            Remove-BitsTransfer -BitsJob $job -ErrorAction SilentlyContinue
            return $false
        }
        if ($job.JobState -eq "Suspended") {
            Write-Log "  [bits] resuming previous transfer job."
            Resume-BitsTransfer -BitsJob $job -Asynchronous -ErrorAction Stop
        } else {
            Write-Log ("  [bits] a transfer job is already {0}; waiting for it." -f $job.JobState)
        }
    } else {
        $job = Start-BitsTransfer -Source $Url -Destination $Destination -DisplayName $DisplayName -Description "Windows update .msu download" -Asynchronous -ErrorAction Stop
    }
    $startedAt = Get-Date
    $lastBytes = -1
    $lastProgressAt = Get-Date
    while ($true) {
        Start-Sleep -Seconds 10
        $job = Get-BitsTransfer -Name $DisplayName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $job) {
            Write-Log "  [bits] transfer job disappeared; will fall back."
            return $false
        }
        switch ($job.JobState) {
            "Transferred" {
                Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
                return $true
            }
            { $_ -in @("Error", "TransientError") } {
                $reason = ""
                if ($null -ne $job.ErrorDescription) { $reason = $job.ErrorDescription }
                Write-Log ("  [bits] transfer {0}: {1} Cancelling, will fall back." -f $job.JobState, $reason)
                Remove-BitsTransfer -BitsJob $job -ErrorAction SilentlyContinue
                return $false
            }
            default {
                $done = $job.BytesTransferred
                $total = $job.BytesTotal
                if ($done -gt $lastBytes) {
                    $lastBytes = $done
                    $lastProgressAt = Get-Date
                }
                if ($total -gt 0) {
                    Write-Log ("  [bits] {0} / {1} bytes ({2}%)" -f $done, $total, [int](100 * $done / $total))
                } else {
                    Write-Log ("  [bits] {0} bytes (total unknown, state {1})" -f $done, $job.JobState)
                }
                $stalledSec = [int]((Get-Date) - $lastProgressAt).TotalSeconds
                if ($stalledSec -ge $stallLimitSec) {
                    Write-Log ("  [bits] no progress for {0}s (state {1}, {2} bytes); cancelling, will fall back." -f $stalledSec, $job.JobState, $done)
                    Remove-BitsTransfer -BitsJob $job -ErrorAction SilentlyContinue
                    return $false
                }
                $elapsedSec = [int]((Get-Date) - $startedAt).TotalSeconds
                if ($elapsedSec -ge $overallLimitSec) {
                    Write-Log ("  [bits] overall limit {0}s reached; cancelling, will fall back." -f $overallLimitSec)
                    Remove-BitsTransfer -BitsJob $job -ErrorAction SilentlyContinue
                    return $false
                }
            }
        }
    }
}

function Invoke-FallbackDownload {
    param([string]$Url, [string]$Destination)
    # Section 95: direct download fallback. curl.exe ships with
    # Windows 10 1803+ / Windows 11 (System32\curl.exe) and resumes
    # a partial file with -C -. --speed-limit/--speed-time abort a
    # stalled transfer instead of hanging; --max-time caps the
    # whole attempt. Invoke-WebRequest is the last resort.
    $curl = Join-Path $env:SystemRoot "System32\curl.exe"
    if (-not (Test-Path $curl)) {
        $cmd = Get-Command curl.exe -ErrorAction SilentlyContinue
        if ($null -ne $cmd) { $curl = $cmd.Source } else { $curl = $null }
    }
    if ($null -ne $curl) {
        $resume = (Test-Path $Destination) -and ((Get-Item $Destination).Length -gt 0)
        for ($attempt = 1; $attempt -le 2; $attempt++) {
            $curlArgs = @("-L", "--fail", "--retry", "3", "--retry-delay", "5",
                          "--connect-timeout", "30",
                          "--speed-limit", "1024", "--speed-time", "120",
                          "--max-time", "7200")
            if ($resume) { $curlArgs += @("-C", "-") }
            $curlArgs += @("-o", $Destination, $Url)
            Write-Log ("  [fallback] curl.exe download (attempt {0}, resume={1}) ..." -f $attempt, $resume)
            & $curl @curlArgs
            $code = $LASTEXITCODE
            if ($code -eq 0) { return $true }
            Write-Log ("  [fallback] curl.exe exited with code {0}." -f $code)
            if ($resume) {
                # Server may not support range resume (curl 33) or the
                # partial file may be unusable: delete and retry fresh.
                Write-Log "  [fallback] discarding partial file and retrying without resume."
                Remove-Item $Destination -Force -ErrorAction SilentlyContinue
                $resume = $false
            } else {
                break
            }
        }
        return $false
    }
    Write-Log "  [fallback] curl.exe not found, using Invoke-WebRequest (no resume)."
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 7200 -ErrorAction Stop
    return $true
}

function Get-UpdateFile {
    param([hashtable]$Entry, [string]$UpdatesDir)
    $dest = Join-Path $UpdatesDir $Entry.Name
    $display = ("msu-{0}" -f $Entry.Name)

    $expectedHash = Get-EntryExpectedHash -Entry $Entry
    if (Test-Path $dest) {
        $sha = Get-EntryHash -Entry $Entry -Path $dest
        if ($sha -eq $expectedHash) {
            $size = (Get-Item $dest).Length
            Write-Log ("[SKIP] {0} already present ({1} bytes, hash OK)." -f $Entry.Name, $size)
            return $true
        }
        Write-Log ("[REDO] {0} exists but hash does not match (found {1}); deleting and re-downloading." -f $Entry.Name, $sha)
        Remove-Item $dest -Force -ErrorAction Stop
    }

    if ($Entry.Size -gt 0) {
        if (-not (Test-RemoteSize -Url $Entry.Url -ExpectedSize $Entry.Size)) {
            Write-Log ("[ERROR] {0}: the download URL looks stale. Get a fresh link from catalog.update.microsoft.com (search the KB number, open the download dialog) and update Url/Sha256 in this script." -f $Entry.Name)
            return $false
        }
        Write-Log ("[GET] Downloading {0} ({1} bytes) ..." -f $Entry.Name, $Entry.Size)
    } else {
        Write-Log ("[GET] Downloading {0} ..." -f $Entry.Name)
    }
    $ok = $false
    $bitsAvailable = $null -ne (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue)
    if ($bitsAvailable) {
        try {
            $ok = Invoke-BitsDownload -Url $Entry.Url -Destination $dest -DisplayName $display
        } catch {
            Write-Log ("  [bits] download threw: {0}" -f $_.Exception.Message)
            $ok = $false
        }
    }
    if (-not $ok) {
        # Section 95: BITS unavailable, errored, or stalled and was
        # cancelled above; try the direct download before giving up.
        try {
            $ok = Invoke-FallbackDownload -Url $Entry.Url -Destination $dest
        } catch {
            Write-Log ("[ERROR] fallback download failed: {0}" -f $_.Exception.Message)
            $ok = $false
        }
    }
    if (-not $ok) {
        Write-Log ("[ERROR] {0} could not be downloaded." -f $Entry.Name)
        return $false
    }

    if (-not (Test-Path $dest)) {
        Write-Log ("[ERROR] {0} is missing after download." -f $Entry.Name)
        return $false
    }
    $size = (Get-Item $dest).Length
    if (($Entry.Size -gt 0) -and ($size -ne $Entry.Size)) {
        Write-Log ("[ERROR] {0} size mismatch: got {1} bytes, expected {2}. Deleting the file." -f $Entry.Name, $size, $Entry.Size)
        Remove-Item $dest -Force -ErrorAction SilentlyContinue
        return $false
    }
    $sha = Get-EntryHash -Entry $Entry -Path $dest
    if ($sha -ne $expectedHash) {
        Write-Log ("[ERROR] {0} hash mismatch (got {1}). Deleting the file." -f $Entry.Name, $sha)
        Remove-Item $dest -Force -ErrorAction SilentlyContinue
        Write-Log ("[HINT] Download it manually from catalog.update.microsoft.com (search the KB number, open the download dialog): {0}  hash must be {1}." -f $Entry.Name, $expectedHash)
        return $false
    }
    Write-Log ("[OK] {0} downloaded and verified ({1} bytes, hash OK)." -f $Entry.Name, $size)
    return $true
}

function Get-LatestCatalogUpdate {
    param([int]$ExactKb = 0)
    # Section 34: find the newest Windows 11 24H2 x64 cumulative
    # update in the Microsoft Update Catalog. Returns a hashtable
    # @{ Kb; Build; UpdateId } or $null when nothing newer than the
    # built-in update is found or the check fails for any reason
    # (the caller then falls back to the built-in KB5132061).
    # Preview and Hotpatch rows are excluded explicitly; the row
    # with the highest 26100.x build wins (result order is the
    # site's behaviour, not a guarantee).
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $query = $CatalogQuery
        if ($ExactKb -gt 0) { $query = ("KB{0}" -f $ExactKb) }
        $url = "https://www.catalog.update.microsoft.com/Search.aspx?q=" + [Uri]::EscapeDataString($query)
        if ($ExactKb -gt 0) {
            Write-Log ("[catalog] Checking Microsoft Update Catalog for checkpoint KB{0}..." -f $ExactKb)
        } else {
            Write-Log ("[catalog] Checking Microsoft Update Catalog for a newer Win{0} x64 cumulative update..." -f $WinVer)
        }
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        $html = [string]$resp.Content
        $rowPattern = "id='([0-9a-fA-F-]{36})_link'[^>]*>\s*([^<]+?)\s*</a>"
        $best = $null
        foreach ($m in [regex]::Matches($html, $rowPattern)) {
            $title = ($m.Groups[2].Value -replace "\s+", " ").Trim()
            if ($title -notmatch "Cumulative Update") { continue }
            if ($title -notmatch $CatalogVersionTag) { continue }
            if ($title -notmatch "x64-based Systems") { continue }
            if ($title -match "Preview|Hotpatch|Dynamic") { continue }
            # Win11 titles carry "(26100.x)"; Win10 titles do not
            # carry a build (verified live 2026-12-21), so build is
            # optional and KB number is the sort key fallback.
            $km = [regex]::Match($title, ("\(KB(\d+)\)(?:\s*\(" + $CatalogBuildPrefix + "\.(\d+)\))?"))
            if (-not $km.Success) { continue }
            $kb = [int]$km.Groups[1].Value
            if (($ExactKb -gt 0) -and ($kb -ne $ExactKb)) { continue }
            $build = 0
            if ($km.Groups[2].Success) { $build = [int]$km.Groups[2].Value }
            if (($null -eq $best) -or ($build -gt $best.Build) -or (($build -eq $best.Build) -and ($kb -gt $best.Kb))) {
                $best = @{ Kb = $kb; Build = $build; UpdateId = $m.Groups[1].Value }
            }
        }
        if ($null -eq $best) {
            Write-Log "[catalog] No matching cumulative update row found."
            return $null
        }
        if ($ExactKb -gt 0) {
            Write-Log ("[catalog] Checkpoint in Catalog: KB{0}." -f $best.Kb)
            return $best
        }
        Write-Log ("[catalog] Latest in Catalog: KB{0} ({1}.{2})." -f $best.Kb, $CatalogBuildPrefix, $best.Build)
        if (($WinVer -eq "11") -and ($best.Build -le $BuiltinBuild)) {
            Write-Log "[catalog] Nothing newer than the built-in update; using built-in KB5132061."
            return $null
        }
        return $best
    } catch {
        Write-Log ("[catalog] Check failed ({0}); using built-in KB5132061." -f $_.Exception.Message)
        return $null
    }
}

function Get-CatalogDownloadEntries {
    param([hashtable]$Update)
    # POST the Catalog download dialog for the update and collect
    # every windows11.0-kb*-x64_<sha1>.msu link (checkpoint + target
    # when both are listed). Returns an array of file entries in
    # Get-UpdateFile shape, or $null on any failure.
    try {
        $body = 'updateIDs=[{"size":0,"languages":"","uidInfo":"' + $Update.UpdateId + '","updateID":"' + $Update.UpdateId + '"}]'
        $resp = Invoke-WebRequest -Uri "https://www.catalog.update.microsoft.com/DownloadDialog.aspx" -Method Post -Body $body -ContentType "application/x-www-form-urlencoded" -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        $html = [string]$resp.Content
        $linkPattern = "https://[^\s'""<>]+/(" + [regex]::Escape($MsuPrefix) + "-kb(\d+)-x64_([0-9a-fA-F]{40})\.msu)"
        $entries = @()
        $seen = @{}
        foreach ($m in [regex]::Matches($html, $linkPattern)) {
            $name = $m.Groups[1].Value
            if ($seen.ContainsKey($name)) { continue }
            $seen[$name] = $true
            $entries += @{
                Name     = $name
                Url      = $m.Value
                Sha1     = $m.Groups[3].Value.ToUpperInvariant()
                Size     = 0
                Required = $true
            }
        }
        if ($entries.Count -eq 0) {
            Write-Log ("[catalog] Download dialog for KB{0} listed no .msu links." -f $Update.Kb)
            $dbgIdx = $html.IndexOf(".msu")
            Write-Log ("[catalog] dialog html length {0}, first .msu at {1}" -f $html.Length, $dbgIdx)
            if ($dbgIdx -ge 0) {
                $dbgStart = [Math]::Max(0, $dbgIdx - 200)
                Write-Log ("[catalog] snippet: {0}" -f $html.Substring($dbgStart, [Math]::Min(320, $html.Length - $dbgStart)))
            }
            return $null
        }
        foreach ($e in $entries) {
            Write-Log ("[catalog] KB{0} file: {1}" -f $Update.Kb, $e.Name)
        }
        return ,$entries
    } catch {
        Write-Log ("[catalog] Download dialog failed ({0})." -f $_.Exception.Message)
        return $null
    }
}

function Find-CachedTargetUpdate {
    param([string]$UpdatesDir)
    # Section 38: look for a cached cumulative-update target newer
    # than the built-in KB, verified by the SHA1 in its file name.
    # Returns a label like "KB5143899 (cached)" or $null. Used only
    # when the Catalog path failed, so a previous run's newer .msu
    # is not thrown away for the older built-in download.
    $bestKb = $BuiltinKb
    if ($WinVer -eq "10") { $bestKb = $Win10CheckpointKb }
    $bestName = $null
    $existing = @(Get-ChildItem -Path $UpdatesDir -Filter ($MsuPrefix + "-kb*-x64_*.msu") -File -ErrorAction SilentlyContinue)
    foreach ($f in $existing) {
        if ($f.Name -notmatch ("^" + [regex]::Escape($MsuPrefix) + "-kb(\d+)-x64_([0-9a-fA-F]{40})\.msu$")) { continue }
        $kb = [int]$Matches[1]
        if ($kb -le $bestKb) { continue }
        $sha1 = $Matches[2].ToUpperInvariant()
        try {
            $actual = (Get-FileHash -Path $f.FullName -Algorithm SHA1 -ErrorAction Stop).Hash.ToUpperInvariant()
        } catch {
            Write-Log ("[cache] Could not hash {0}: {1}" -f $f.Name, $_.Exception.Message)
            continue
        }
        if ($actual -ne $sha1) {
            Write-Log ("[cache] {0} SHA1 mismatch; ignoring the cached file." -f $f.Name)
            continue
        }
        $bestKb = $kb
        $bestName = $f.Name
    }
    if ($null -eq $bestName) { return $null }
    if ($WinVer -eq "10") {
        # Section 74: a cached latest update without the KB5062554
        # checkpoint will not install on the base image; do not
        # treat it as a usable cache.
        $checkpointCached = $false
        foreach ($f in $existing) {
            if ($f.Name -notmatch ("^" + [regex]::Escape($MsuPrefix) + "-kb" + $Win10CheckpointKb + "-x64_([0-9a-fA-F]{40})\.msu$")) { continue }
            try {
                $actual = (Get-FileHash -Path $f.FullName -Algorithm SHA1 -ErrorAction Stop).Hash.ToUpperInvariant()
            } catch { continue }
            if ($actual -eq $Matches[1].ToUpperInvariant()) { $checkpointCached = $true }
        }
        if (-not $checkpointCached) {
            Write-Log ("[cache] Cached KB{0} has no hash-verified checkpoint KB{1} beside it; not using it as the update set." -f $bestKb, $Win10CheckpointKb)
            return $null
        }
    }
    Write-Log ("[cache] Found hash-verified cached update {0} (KB{1})." -f $bestName, $bestKb)
    return ("KB{0} (cached on DATA)" -f $bestKb)
}

function Remove-StaleTargetMsus {
    param([string]$UpdatesDir, [object[]]$KeepEntries)
    # Remove target .msu files from a previous month so first-boot
    # never sees two different targets. Only the generic
    # windows1x.0-kb*-x64_*.msu shape is touched, files in the new
    # set are kept, and this version's checkpoint file is kept
    # (it may still be needed even when the dialog did not list
    # it). Section 79: the OTHER version's .msu files are removed
    # too -- DATA is 15 GB and holds one version set; leaving the
    # Win10 set in place while downloading the 4.4 GiB Win11 .msu
    # (or vice versa) overflows DATA and first-boot would try to
    # install the wrong version's packages.
    $keep = @{}
    foreach ($e in $KeepEntries) { $keep[$e.Name] = $true }
    $existing = @(Get-ChildItem -Path $UpdatesDir -Filter "windows1*.0-kb*-x64_*.msu" -File -ErrorAction SilentlyContinue)
    $keepCheckpoint = if ($WinVer -eq "10") { "5062554" } else { "5043080" }
    foreach ($f in $existing) {
        if ($keep.ContainsKey($f.Name)) { continue }
        if ($f.Name -match ("^" + [regex]::Escape($MsuPrefix) + "-kb" + $keepCheckpoint + "-x64_")) { continue }
        Write-Log ("[catalog] Removing stale update file {0}." -f $f.Name)
        Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
    }
}

function Remove-OtherVariantCaches {
    param([string]$Drive, [string]$UpdatesDir)
    # Section 96: delete caches of the other variants BEFORE
    # downloading this variant's set. ISO caches live in
    # DATA\cache (trans.sh writes them, section 91/92 names);
    # update .msu files live in DATA\updates and are told apart
    # by the windows10.0 / windows11.0 prefix. Same-variant
    # files are never touched here, so a same-variant re-run
    # still hits its cache. Every deletion is logged with the
    # bytes freed.
    $isoCacheByVariant = @{
        "11"   = "windows.iso"
        "10"   = "windows10.iso"
        "11EN" = "windows11-en.iso"
    }
    $freed = [long]0
    $cacheDir = ("{0}:\cache" -f $Drive)
    foreach ($v in $isoCacheByVariant.Keys) {
        if ($v -eq $Variant) { continue }
        foreach ($suffix in @("", ".aria2")) {
            $path = Join-Path $cacheDir ($isoCacheByVariant[$v] + $suffix)
            if (Test-Path $path) {
                $size = (Get-Item $path).Length
                Write-Log ("[cache] Section 96: removing other-variant ISO cache {0} ({1} bytes, variant {2}, this run is {3})." -f $path, $size, $v, $Variant)
                Remove-Item $path -Force -ErrorAction SilentlyContinue
                if (-not (Test-Path $path)) { $freed += $size }
            }
        }
    }
    $otherPrefix = if ($WinVer -eq "10") { "windows11.0" } else { "windows10.0" }
    $others = @(Get-ChildItem -Path $UpdatesDir -Filter ($otherPrefix + "-kb*-x64_*.msu") -File -ErrorAction SilentlyContinue)
    foreach ($f in $others) {
        Write-Log ("[cache] Section 96: removing other-variant update {0} ({1} bytes, this run is Win{2})." -f $f.FullName, $f.Length, $WinVer)
        Remove-Item $f.FullName -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path $f.FullName)) { $freed += $f.Length }
    }
    if ($freed -gt 0) {
        Write-Log ("[cache] Section 96: freed {0} bytes of other-variant caches." -f $freed)
    } else {
        Write-Log "[cache] Section 96: no other-variant caches to remove."
    }
    return $freed
}

function Test-DataSpace {
    param([string]$Drive, [string]$UpdatesDir)
    # Section 96: estimate this variant's remaining need and
    # fail before downloading when DATA cannot hold it, instead
    # of dying mid-download with a BITS disk-full error.
    # Components (measured 2026-12-29, rounded up):
    #   ISO cache, only when this variant's cache file is absent
    #     or the wrong size (trans.sh re-downloads then):
    #     Win11 zh 5268121600, Win10 5034770432,
    #     Win11 EN 5144817664 bytes.
    #   Update set reserve: Win11 checkpoint+latest about
    #     5.3 GB, reserve 5.6 GB; Win10 checkpoint+latest about
    #     1.8 GB, reserve 2.0 GB. Same-variant .msu bytes already
    #     on DATA count against the reserve.
    #   Margin 256 MB for fod/MAS/driver/log growth.
    # DATA\fod is not estimated: the NetFx3 CAB is about 71 MB
    # and already inside the margin when present.
    $isoSizeByVariant = @{
        "11"   = [long]5268121600
        "10"   = [long]5034770432
        "11EN" = [long]5144817664
    }
    $isoNameByVariant = @{
        "11"   = "windows.iso"
        "10"   = "windows10.iso"
        "11EN" = "windows11-en.iso"
    }
    $isoNeed = [long]0
    $isoPath = Join-Path ("{0}:\cache" -f $Drive) $isoNameByVariant[$Variant]
    if ((Test-Path $isoPath) -and ((Get-Item $isoPath).Length -eq $isoSizeByVariant[$Variant])) {
        Write-Log ("[space] ISO cache present: {0} ({1} bytes)." -f $isoPath, $isoSizeByVariant[$Variant])
    } else {
        $isoNeed = $isoSizeByVariant[$Variant]
        Write-Log ("[space] ISO cache absent or wrong size; reserving {0} bytes for {1}." -f $isoNeed, $isoPath)
    }
    $updateReserve = if ($WinVer -eq "10") { [long]2000000000 } else { [long]5600000000 }
    $existing = @(Get-ChildItem -Path $UpdatesDir -Filter ($MsuPrefix + "-kb*-x64_*.msu") -File -ErrorAction SilentlyContinue)
    $existingBytes = [long]0
    foreach ($f in $existing) { $existingBytes += $f.Length }
    $updateNeed = $updateReserve - $existingBytes
    if ($updateNeed -lt 0) { $updateNeed = [long]0 }
    if ($existing.Count -ge 2) {
        # Checkpoint + target already cached: the set is complete
        # and downloads will hash-skip, so the reserve headroom
        # must not block a same-variant re-run on a nearly full
        # DATA.
        $updateNeed = [long]0
    }
    $margin = [long]268435456
    $needed = $isoNeed + $updateNeed + $margin
    $vol = Get-Volume -DriveLetter $Drive -ErrorAction SilentlyContinue
    if ($null -eq $vol) {
        Write-Log "[space] Could not read DATA free space; continuing without the space check."
        return $true
    }
    $free = [long]$vol.SizeRemaining
    Write-Log ("[space] DATA free {0} bytes; estimated need {1} bytes (ISO {2} + updates {3} after {4} cached + margin {5})." -f $free, $needed, $isoNeed, $updateNeed, $existingBytes, $margin)
    if ($free -lt $needed) {
        Write-Host ("[FAIL] REINSTALL-DATA does not have room for the Win{0} cache set: free {1} bytes, estimated need {2} bytes, short by {3} bytes." -f $Variant, $free, $needed, ($needed - $free))
        Write-Host "[FAIL] Other-variant caches were already removed above. Free space on DATA (old preserved-D, logs, or manual files), then run prepare again. Nothing was downloaded."
        return $false
    }
    return $true
}

# --- main ---

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[ERROR] Please run this script as Administrator (right-click PowerShell -> Run as administrator)."
    exit 1
}

$drive = Get-DataDrive
if ($null -eq $drive) {
    Write-Host ("[ERROR] No partition with NTFS label {0} found. Create the DATA partition first (see docs/data-partition.md: Disk Management, shrink the last partition, new NTFS volume, label {0}, must be the last partition on the disk), then run this script again." -f $DataLabel)
    exit 1
}
Write-Log ("DATA partition found at {0}: (label {1})." -f $drive, $DataLabel)

$updatesDir = ("{0}:\{1}" -f $drive, $UpdatesDirName)
if (-not (Test-Path $updatesDir)) {
    New-Item -ItemType Directory -Path $updatesDir -Force -ErrorAction Stop | Out-Null
    Write-Log ("Created {0}." -f $updatesDir)
} else {
    Write-Log ("Using {0}." -f $updatesDir)
}

# Section 96: clear other-variant caches and check space
# before any download (see header). Failing here stops prepare
# before the reinstall, with the numbers in the log.
$null = Remove-OtherVariantCaches -Drive $drive -UpdatesDir $updatesDir
if (-not (Test-DataSpace -Drive $drive -UpdatesDir $updatesDir)) { exit 1 }

$downloadedLabel = $null
$catalogUpdate = Get-LatestCatalogUpdate
if ($null -ne $catalogUpdate) {
    $catalogEntries = Get-CatalogDownloadEntries -Update $catalogUpdate
    if (($null -ne $catalogEntries) -and ($WinVer -eq "10") -and ($catalogUpdate.Kb -gt $Win10CheckpointKb)) {
        # Section 74: latest alone will not install on 19044.1288;
        # the KB5062554 checkpoint must be in the same set.
        $checkpointUpdate = Get-LatestCatalogUpdate -ExactKb $Win10CheckpointKb
        $checkpointEntries = $null
        if ($null -ne $checkpointUpdate) {
            $checkpointEntries = Get-CatalogDownloadEntries -Update $checkpointUpdate
        }
        if ($null -eq $checkpointEntries) {
            Write-Log ("[catalog] Checkpoint KB{0} could not be fetched; not caching the latest update alone." -f $Win10CheckpointKb)
            $catalogEntries = $null
        } else {
            $seenNames = @{}
            foreach ($entry in $catalogEntries) { $seenNames[$entry.Name] = $true }
            foreach ($entry in $checkpointEntries) {
                if (-not $seenNames.ContainsKey($entry.Name)) { $catalogEntries += $entry }
            }
            Write-Log ("[catalog] Win10 update set: checkpoint KB{0} first, then KB{1} (first-boot reboots between UPD1 and UPD2)." -f $Win10CheckpointKb, $catalogUpdate.Kb)
        }
    }
    if ($null -ne $catalogEntries) {
        $catalogOk = $true
        foreach ($entry in $catalogEntries) {
            if (-not (Get-UpdateFile -Entry $entry -UpdatesDir $updatesDir)) {
                $catalogOk = $false
            }
        }
        if ($catalogOk) {
            # Section 38: remove stale targets only now that the new
            # set is complete, so a failed download keeps the cache.
            Remove-StaleTargetMsus -UpdatesDir $updatesDir -KeepEntries $catalogEntries
            $downloadedLabel = ("KB{0} ({1}.{2})" -f $catalogUpdate.Kb, $CatalogBuildPrefix, $catalogUpdate.Build)
        } else {
            Write-Log ("[catalog] KB{0} download incomplete; falling back to built-in KB5132061." -f $catalogUpdate.Kb)
        }
    }
}

if ($null -eq $downloadedLabel) {
    # Section 38: Catalog unreachable/incomplete, but a newer
    # hash-verified target may already be cached on DATA from a
    # previous run. Prefer it over downloading the older built-in.
    $downloadedLabel = Find-CachedTargetUpdate -UpdatesDir $updatesDir
    if ($null -ne $downloadedLabel) {
        Write-Log ("[cache] Using {0}; skipping the built-in KB{1} download." -f $downloadedLabel, $BuiltinKb)
    }
}

if (($null -eq $downloadedLabel) -and ($WinVer -eq "10")) {
    # Section 93: an empty Win10 update set must fail prepare here,
    # before anything destructive. Without checkpoint KB5062554 +
    # latest, first-boot cannot update 19044.1288 or convert to
    # IoTEnterpriseS; exiting 0 used to print "update is ready"
    # and silently ship EnterpriseS (2026-12-28 live run).
    Write-Host "[FAIL] No Win10 update set available (checkpoint KB5062554 + latest cumulative): download failed and no hash-verified cache on DATA."
    Write-Host "[FAIL] Stopping before reinstall. Fix the network/download (see [catalog]/[cache] lines above), then run prepare again."
    exit 1
}
if ($null -eq $downloadedLabel) {
    $failedRequired = @()
    foreach ($entry in $Files) {
        if (-not (Get-UpdateFile -Entry $entry -UpdatesDir $updatesDir)) {
            if ($entry.Required) { $failedRequired += $entry.Name }
        }
    }
    if ($failedRequired.Count -gt 0) {
        Write-Host ("[FAIL] {0} required file(s) could not be downloaded: {1}" -f $failedRequired.Count, ($failedRequired -join ", "))
        Write-Host "[FAIL] The first-boot automation will skip the update stage. Fix the download (see the [HINT] lines above), then run this script again."
        exit 1
    }
    $downloadedLabel = "KB5132061 (26100.9974, built-in)"
}

Write-Host ("[DONE] {0} is ready in {1} and hash verified." -f $downloadedLabel, $updatesDir)
exit 0
