# download-updates.ps1
# Download the two cumulative-update .msu files for Windows 11 IoT Enterprise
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
# on 2026-12-02 and verified: KB5043080 was fully downloaded and its SHA-256
# matched the Catalog file; KB5132061 was verified by HTTP range request
# (total size matched, server supports resume). Both URLs point at
# Microsoft's delivery CDN (catalog.sf.dl.delivery.mp.microsoft.com).
# If Microsoft replaces a file (new revision of the same KB), the URL and
# SHA below must be updated: search the KB number on
# catalog.update.microsoft.com, open the download dialog, and copy the
# direct link. The script checks the size and SHA-256 of every download,
# so a stale URL fails loudly instead of installing the wrong file.
#
# 2026-12-02 live verification: the KB5132061 .msu from the Catalog installs
# directly on 26100.1742 without KB5043080 (the checkpoint) installed first.
# KB5043080 is therefore downloaded first as a belt-and-braces step, NOT a
# prerequisite: if its download fails the script warns, skips it, and still
# downloads KB5132061. KB5132061 is the required file.
#
# Behaviour:
#   - Finds the DATA partition by its NTFS label (no drive letter is
#     hard-coded; D: or E: are never assumed to exist).
#   - Creates DATA:\updates\ if missing.
#   - A file that is already present with a matching SHA-256 is skipped.
#   - KB5043080 is optional (Required = $false): a failed download only
#     warns and the script continues with KB5132061. KB5132061 is
#     required: a failed download aborts with exit code 1.
#   - Downloads use BITS (Start-BitsTransfer), which resumes an
#     interrupted transfer from its persisted job; if BITS is unavailable
#     the script falls back to Invoke-WebRequest.
#   - After every download the size and SHA-256 are verified. A mismatch
#     deletes the file and aborts with a manual-download hint.
#   - No password is generated, read, or written by this script.
#
# This script is pure ASCII with CRLF endings.

$DataLabel = "REINSTALL-DATA"
$UpdatesDirName = "updates"

# Settings: one entry per file. Name is the exact file name the first-boot
# automation looks for (pattern windows11.0-kb5043080-x64_*.msu /
# windows11.0-kb5132061-x64_*.msu). Keep Url and Sha256 in sync: if the
# Catalog file is replaced, both must be updated together.
$Files = @(
    @{
        Name   = "windows11.0-kb5043080-x64_953449672073f8fb99badb4cc6d5d7849b9c83e8.msu"
        Url    = "https://catalog.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/d8b7f92b-bd35-4b4c-96e5-46ce984b31e0/public/windows11.0-kb5043080-x64_953449672073f8fb99badb4cc6d5d7849b9c83e8.msu"
        Sha256 = "819632610A101AF11C72907FB13FF05B5FB4222C0E263EE9A03BCC1D1D5F26A4"
        Size   = 533761740
        Required = $false
    },
    @{
        Name   = "windows11.0-kb5132061-x64_aedc878e9e078df2ec7e2cfb98dd5b21831cdbcc.msu"
        Url    = "https://catalog.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/5775e69a-9a06-44b1-9b51-4bb89c81f212/public/windows11.0-kb5132061-x64_aedc878e9e078df2ec7e2cfb98dd5b21831cdbcc.msu"
        Sha256 = "8966A4EA203519C0E082DC1193580B723EC86E21BD72009AC9781E8014AE798B"
        Size   = 4730812571
        Required = $true
    }
)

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

function Get-FileSha256 {
    param([string]$Path)
    try {
        $h = Get-FileHash -Path $Path -Algorithm SHA256 -ErrorAction Stop
        return $h.Hash.ToUpperInvariant()
    } catch {
        return $null
    }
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
    # Resume a suspended BITS job from a previous run, if one exists.
    $job = Get-BitsTransfer -Name $DisplayName -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $job) {
        if ($job.JobState -eq "Transferred") {
            Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
            return $true
        }
        if ($job.JobState -in @("Suspended", "Error", "TransientError")) {
            Write-Log "  [bits] resuming previous transfer job."
            Resume-BitsTransfer -BitsJob $job -Asynchronous -ErrorAction Stop
        } else {
            Write-Log ("  [bits] a transfer job is already {0}; waiting for it." -f $job.JobState)
        }
    } else {
        $job = Start-BitsTransfer -Source $Url -Destination $Destination -DisplayName $DisplayName -Description "Windows update .msu download" -Asynchronous -ErrorAction Stop
    }
    while ($true) {
        Start-Sleep -Seconds 10
        $job = Get-BitsTransfer -Name $DisplayName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $job) {
            Write-Log "  [bits] transfer job disappeared."
            return $false
        }
        switch ($job.JobState) {
            "Transferred" {
                Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
                return $true
            }
            "Error" {
                $reason = ""
                if ($null -ne $job.ErrorDescription) { $reason = $job.ErrorDescription }
                Write-Log ("  [bits] transfer failed: {0}" -f $reason)
                Remove-BitsTransfer -BitsJob $job -ErrorAction SilentlyContinue
                return $false
            }
            default {
                $done = $job.BytesTransferred
                $total = $job.BytesTotal
                if ($total -gt 0) {
                    Write-Log ("  [bits] {0} / {1} bytes ({2}%)" -f $done, $total, [int](100 * $done / $total))
                }
            }
        }
    }
}

function Invoke-FallbackDownload {
    param([string]$Url, [string]$Destination)
    Write-Log "  [fallback] BITS is unavailable, using Invoke-WebRequest (no resume)."
    Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -ErrorAction Stop
    return $true
}

function Get-UpdateFile {
    param([hashtable]$Entry, [string]$UpdatesDir)
    $dest = Join-Path $UpdatesDir $Entry.Name
    $display = ("msu-{0}" -f $Entry.Name)

    if (Test-Path $dest) {
        $sha = Get-FileSha256 -Path $dest
        if ($sha -eq $Entry.Sha256) {
            $size = (Get-Item $dest).Length
            Write-Log ("[SKIP] {0} already present ({1} bytes, SHA-256 OK)." -f $Entry.Name, $size)
            return $true
        }
        Write-Log ("[REDO] {0} exists but SHA-256 does not match (found {1}); deleting and re-downloading." -f $Entry.Name, $sha)
        Remove-Item $dest -Force -ErrorAction Stop
    }

    if (-not (Test-RemoteSize -Url $Entry.Url -ExpectedSize $Entry.Size)) {
        Write-Log ("[ERROR] {0}: the download URL looks stale. Get a fresh link from catalog.update.microsoft.com (search the KB number, open the download dialog) and update Url/Sha256 in this script." -f $Entry.Name)
        return $false
    }

    Write-Log ("[GET] Downloading {0} ({1} bytes) ..." -f $Entry.Name, $Entry.Size)
    $ok = $false
    $bitsAvailable = $null -ne (Get-Command Start-BitsTransfer -ErrorAction SilentlyContinue)
    try {
        if ($bitsAvailable) {
            $ok = Invoke-BitsDownload -Url $Entry.Url -Destination $dest -DisplayName $display
        } else {
            $ok = Invoke-FallbackDownload -Url $Entry.Url -Destination $dest
        }
    } catch {
        Write-Log ("[ERROR] download failed: {0}" -f $_.Exception.Message)
        $ok = $false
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
    if ($size -ne $Entry.Size) {
        Write-Log ("[ERROR] {0} size mismatch: got {1} bytes, expected {2}. Deleting the file." -f $Entry.Name, $size, $Entry.Size)
        Remove-Item $dest -Force -ErrorAction SilentlyContinue
        return $false
    }
    $sha = Get-FileSha256 -Path $dest
    if ($sha -ne $Entry.Sha256) {
        Write-Log ("[ERROR] {0} SHA-256 mismatch (got {1}). Deleting the file." -f $Entry.Name, $sha)
        Remove-Item $dest -Force -ErrorAction SilentlyContinue
        Write-Log ("[HINT] Download it manually from catalog.update.microsoft.com (search the KB number, open the download dialog): {0}  SHA-256 must be {1}." -f $Entry.Name, $Entry.Sha256)
        return $false
    }
    Write-Log ("[OK] {0} downloaded and verified ({1} bytes, SHA-256 OK)." -f $Entry.Name, $size)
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

$failedRequired = @()
$failedOptional = @()
foreach ($entry in $Files) {
    if (-not (Get-UpdateFile -Entry $entry -UpdatesDir $updatesDir)) {
        if ($entry.Required) { $failedRequired += $entry.Name } else { $failedOptional += $entry.Name }
    }
}

if ($failedRequired.Count -gt 0) {
    Write-Host ("[FAIL] {0} required file(s) could not be downloaded: {1}" -f $failedRequired.Count, ($failedRequired -join ", "))
    Write-Host "[FAIL] The first-boot automation will skip the update stage. Fix the download (see the [HINT] lines above), then run this script again."
    exit 1
}

if ($failedOptional.Count -gt 0) {
    Write-Host ("[DONE with warning] KB5132061 is ready in {0} and SHA-256 verified. KB5043080 could not be downloaded ({1}); the first-boot automation will skip UPD1 and install KB5132061 directly (verified 2026-12-02: KB5132061 installs on 26100.1742 without the checkpoint). Next: run tools/backup-nic-driver.ps1 (driver backup), then reinstall.bat." -f $updatesDir, ($failedOptional -join ", "))
    exit 0
}

Write-Host ("[DONE] Both .msu files are in {0} and SHA-256 verified. Next: run tools/backup-nic-driver.ps1 (driver backup), then reinstall.bat." -f $updatesDir)
exit 0
