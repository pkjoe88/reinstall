# download-mas.ps1
# Cache the Microsoft-Activation-Script-chts repo zip into the
# REINSTALL-DATA partition so first-boot can place an extracted copy
# at D:\Microsoft-Activation-Script-chts\ after the reinstall
# (section 39). The user asked for the tool to simply be there,
# ready to use, once the install finishes.
#
# Run this on the target machine BEFORE running reinstall.bat, AFTER
# the DATA partition exists (NTFS volume label REINSTALL-DATA). It is
# normally run by prepare-and-reinstall.bat as step 4b.
#
# Why not download straight to D: here? The D: partition that exists
# during prepare does not survive the reinstall: trans.sh deletes
# every non-DATA partition on the install disk (see section 23).
# Only files inside DATA survive, so the zip is cached in
# DATA\cache\ (same convention as cache\windows.iso, section 38)
# and first-boot-setup.ps1 extracts it to D: in the DONE stage.
#
# Source: the user's own fork, default branch master (verified
# 2026-12-16: refs/heads/main is 404, master is the default):
#   https://codeload.github.com/pkjoe88/Microsoft-Activation-Script-chts/zip/refs/heads/master
# The zip is about 0.5 MB and extracts to about 2 MB. No git needed.
#
# Behaviour:
#   - Finds DATA by its NTFS label (no drive letter is hard-coded).
#   - Downloads to a .tmp file first, verifies the zip opens and
#     contains MAS\All-In-One-Version-KL\MAS_AIO.cmd, then replaces
#     DATA\cache\Microsoft-Activation-Script-chts.zip. A failed or
#     invalid download never destroys the previous cache.
#   - Every prepare run fetches the latest master, so the copy
#     placed after the reinstall is current.
#   - Best-effort by design: this is a spare tool, not a required
#     install step. Any failure logs a WARNING and exits 0 so
#     prepare-and-reinstall.bat continues. If the download fails
#     but an older cache exists, first-boot still places that.
#   - TLS 1.2 is forced on: Windows PowerShell 5.1 defaults can be
#     too old for GitHub (same fix as download-updates.ps1).
#   - No password is generated, read, or written by this script.
#
# This script is pure ASCII with CRLF endings.

$DataLabel = "REINSTALL-DATA"
$CacheDirName = "cache"
$ZipName = "Microsoft-Activation-Script-chts.zip"
$ZipUrl = "https://codeload.github.com/pkjoe88/Microsoft-Activation-Script-chts/zip/refs/heads/master"
$MarkerEntry = "MAS/All-In-One-Version-KL/MAS_AIO.cmd"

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

function Test-MasZip {
    param([string]$Path)
    # The zip is usable only if it opens and really is the MAS repo:
    # some entry must end with the marker path (the archive has a
    # top-level Microsoft-Activation-Script-chts-master folder).
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
        try {
            foreach ($entry in $zip.Entries) {
                if ($entry.FullName -like ("*/" + $MarkerEntry)) { return $true }
            }
            return $false
        } finally {
            $zip.Dispose()
        }
    } catch {
        return $false
    }
}

# Section 102: the user-supplied dControl.zip rides in the kit
# next to this script (never in the GitHub repo). Cache it into
# DATA\cache\ like MAS so first-boot can place it at D:\dControl\.
# Best-effort: missing zip logs and never blocks prepare. It is
# never executed here.
function Copy-DControlZip {
    param([string]$Drive)
    try {
        $src = Join-Path $PSScriptRoot "dControl.zip"
        if (-not (Test-Path $src)) {
            Write-Log "[dControl] No dControl.zip next to this script in the kit; spare copy skipped."
            return
        }
        $cacheDir = ("{0}:\{1}" -f $Drive, $CacheDirName)
        if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null }
        $dest = Join-Path $cacheDir "dControl.zip"
        Copy-Item $src $dest -Force -ErrorAction Stop
        Write-Log ("[dControl] Cached {0} ({1} bytes). first-boot will extract it to D:\dControl\." -f $dest, (Get-Item $dest).Length)
    } catch {
        Write-Log ("[dControl] WARNING: caching dControl.zip failed: {0}" -f $_.Exception.Message)
    }
}

$drive = Get-DataDrive
if ($null -eq $drive) {
    Write-Log "WARNING: no REINSTALL-DATA partition found; MAS spare copy skipped. The reinstall can continue."
    exit 0
}
Copy-DControlZip $drive
$cacheDir = ("{0}:\{1}" -f $drive, $CacheDirName)
$zipPath = Join-Path $cacheDir $ZipName
$tmpPath = $zipPath + ".tmp"
try {
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Write-Log ("Downloading Microsoft-Activation-Script-chts (master) to {0}..." -f $zipPath)
    Invoke-WebRequest -Uri $ZipUrl -OutFile $tmpPath -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
    if (-not (Test-MasZip $tmpPath)) {
        throw "downloaded file is not a valid MAS repo zip"
    }
    Move-Item $tmpPath $zipPath -Force -ErrorAction Stop
    $size = (Get-Item $zipPath).Length
    Write-Log ("MAS spare copy cached: {0} ({1} bytes). first-boot will extract it to D:\Microsoft-Activation-Script-chts\." -f $zipPath, $size)
} catch {
    Write-Log ("WARNING: MAS download failed ({0})." -f $_.Exception.Message)
    try { if (Test-Path $tmpPath) { Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue } } catch { }
    if (Test-Path $zipPath) {
        Write-Log "Keeping the previous cached copy; first-boot will place that one."
    } else {
        Write-Log "No cached copy either; D:\Microsoft-Activation-Script-chts\ will be absent after the reinstall. The reinstall can continue."
    }
}
exit 0
