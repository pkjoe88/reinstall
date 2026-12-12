# download-fod.ps1
# Cache the zh-TW language / feature CABs into DATA\fod\ so the
# first-boot automation can install them offline at the next reinstall.
#
# Run this on the target machine BEFORE running reinstall.bat, AFTER the
# DATA partition exists (NTFS volume label REINSTALL-DATA). Run as
# Administrator (mounting the ISO needs it).
#
#   powershell -ExecutionPolicy Bypass -File download-fod.ps1
#
# Why: on the 2026-12-11 live run, first-boot LANG ran the online
# Install-Language zh-TW and timed out at 600s, leaving the interface
# in English. Downloading here, during prepare, fails loudly before
# the reinstall starts instead of halfway through first-boot.
#
# Source: Microsoft's official 24H2/25H2 "Languages and Optional
# Features" ISO (build 26100.1, same servicing generation as the IoT
# LTSC 2024 image 26100.1742). Direct link from Microsoft's Azure
# Virtual Desktop language-pack documentation, verified 2026-12-12:
#   https://learn.microsoft.com/en-us/azure/virtual-desktop/windows-11-language-packs
# The ISO is about 6.25 GB; only the CABs listed below are kept.
#
# Behaviour:
#   - Finds the DATA partition by its NTFS label (no drive letter is
#     hard-coded; D: or E: are never assumed to exist).
#   - If DATA\fod\ already holds every CAB below with the expected
#     size, exits 0 without downloading anything (the cache survives
#     reinstalls because DATA survives).
#   - Otherwise downloads the ISO into DATA, verifies its size and
#     SHA-256, mounts it, copies the needed CABs from the ISO's
#     LanguagesAndOptionalFeatures folder into DATA\fod\, dismounts
#     and deletes the ISO. A leftover ISO from an interrupted run is
#     reused only when its size and SHA-256 both match.
#   - Downloads use BITS (Start-BitsTransfer), which resumes an
#     interrupted transfer; if BITS is unavailable the script falls
#     back to Invoke-WebRequest.
#   - Any failure exits 1 so prepare-and-reinstall.bat stops before
#     the reinstall. Nothing on the system has been changed yet.
#   - Cache validation on later runs is name + size. The CABs were
#     extracted from a SHA-256-verified ISO, so their integrity is
#     inherited from that check.
#   - No password is generated, read, or written by this script.
#
# This script is pure ASCII with CRLF endings.

$DataLabel = "REINSTALL-DATA"
$FodDirName = "fod"
$IsoFileName = "26100.1.240331-1435.ge_release_amd64fre_CLIENT_LOF_PACKAGES_OEM.iso"
$IsoUrl = "https://software-static.download.prss.microsoft.com/dbazure/888969d5-f34g-4e03-ac9d-1f9786c66749/26100.1.240331-1435.ge_release_amd64fre_CLIENT_LOF_PACKAGES_OEM.iso"
$IsoSize = 6251841536
$IsoSha256 = "FDBD87C2CD69BA84EF2EA69D5B468938355D0D634B7DE7A1988480F94713A738"

# CABs copied out of the ISO into DATA\fod\. Names and sizes verified
# against the mounted ISO on 2026-12-12. Keep in sync with
# first-boot-setup.ps1 (LANG offline CABs + FOD /Source repo).
$Cabs = @(
    @{ Name = "Microsoft-Windows-LanguageFeatures-Basic-zh-tw-Package~31bf3856ad364e35~amd64~~.cab"; Size = 71951572 },
    @{ Name = "Microsoft-Windows-Client-Language-Pack_x64_zh-tw.cab"; Size = 35662276 },
    @{ Name = "Microsoft-Windows-InternationalFeatures-Taiwan-Package~31bf3856ad364e35~amd64~~.cab"; Size = 23803 },
    @{ Name = "Microsoft-Windows-LanguageFeatures-Fonts-Hant-Package~31bf3856ad364e35~amd64~~.cab"; Size = 13530376 },
    @{ Name = "Microsoft-Windows-LanguageFeatures-Handwriting-zh-tw-Package~31bf3856ad364e35~amd64~~.cab"; Size = 17755829 },
    @{ Name = "Microsoft-Windows-LanguageFeatures-OCR-zh-tw-Package~31bf3856ad364e35~amd64~~.cab"; Size = 3363569 },
    @{ Name = "Microsoft-Windows-LanguageFeatures-Speech-zh-tw-Package~31bf3856ad364e35~amd64~~.cab"; Size = 49570413 },
    @{ Name = "Microsoft-Windows-LanguageFeatures-TextToSpeech-zh-tw-Package~31bf3856ad364e35~amd64~~.cab"; Size = 20574971 },
    @{ Name = "Microsoft-Windows-NetFx3-OnDemand-Package~31bf3856ad364e35~amd64~~.cab"; Size = 71321276 }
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

function Test-CacheComplete {
    param([string]$FodDir)
    foreach ($cab in $Cabs) {
        $p = Join-Path $FodDir $cab.Name
        if (-not (Test-Path $p)) { return $false }
        if ((Get-Item $p).Length -ne $cab.Size) { return $false }
    }
    return $true
}

function Invoke-Download {
    param([string]$Url, [string]$Destination)
    # BITS first (resumes interrupted transfers), Invoke-WebRequest as
    # the fallback. Throws on failure; the caller decides.
    $jobName = "download-fod-iso"
    try {
        $job = Get-BitsTransfer -Name $jobName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $job) {
            if ($job.JobState -eq "Transferred") {
                Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
                return
            }
            if ($job.JobState -in @("Suspended", "Error", "TransientError")) {
                Write-Log "  [bits] resuming previous transfer job."
                Resume-BitsTransfer -BitsJob $job -Asynchronous -ErrorAction Stop
            } else {
                Write-Log ("  [bits] a transfer job is already {0}; waiting for it." -f $job.JobState)
            }
            while ($job.JobState -in @("Queued", "Connecting", "Transferring", "TransientError")) {
                Start-Sleep -Seconds 5
                $job = Get-BitsTransfer -Name $jobName -ErrorAction Stop | Select-Object -First 1
            }
            if ($job.JobState -eq "Transferred") {
                Complete-BitsTransfer -BitsJob $job -ErrorAction Stop
                return
            }
            throw ("BITS job ended in state {0}." -f $job.JobState)
        }
        Write-Log "  [bits] downloading (about 6.25 GB, first time only)..."
        Start-BitsTransfer -Source $Url -Destination $Destination -DisplayName $jobName -ErrorAction Stop
        return
    } catch {
        Write-Log ("  [bits] failed ({0}); falling back to Invoke-WebRequest." -f $_.Exception.Message)
    }
    $oldProgress = $ProgressPreference
    $ProgressPreference = "SilentlyContinue"
    try {
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -ErrorAction Stop
    } finally {
        $ProgressPreference = $oldProgress
    }
}

$drive = Get-DataDrive
if ($null -eq $drive) {
    Write-Log "ERROR: no REINSTALL-DATA partition found. Build DATA first (build-data-partition.ps1)."
    exit 1
}
$dataRoot = ("{0}:\" -f $drive)
$fodDir = Join-Path $dataRoot $FodDirName
$isoPath = Join-Path $dataRoot $IsoFileName
Write-Log ("DATA partition: {0}  FoD cache: {1}" -f $dataRoot, $fodDir)

if (Test-CacheComplete -FodDir $fodDir) {
    Write-Log ("FoD CAB cache is complete ({0} CABs). Nothing to download." -f $Cabs.Count)
    exit 0
}
Write-Log "FoD CAB cache is incomplete; downloading the Languages and Optional Features ISO..."

try {
    if (-not (Test-Path $fodDir)) { New-Item -ItemType Directory -Path $fodDir -Force | Out-Null }

    $isoOk = $false
    if (Test-Path $isoPath) {
        if ((Get-Item $isoPath).Length -eq $IsoSize) {
            Write-Log "Found a leftover ISO with the expected size; verifying SHA-256..."
            if ((Get-FileSha256 -Path $isoPath) -eq $IsoSha256) {
                Write-Log "Leftover ISO SHA-256 verified; reusing it."
                $isoOk = $true
            } else {
                Write-Log "Leftover ISO SHA-256 mismatch; deleting and downloading again."
            }
        } else {
            Write-Log "Found a leftover ISO with the wrong size; deleting and downloading again."
        }
        if (-not $isoOk) { Remove-Item $isoPath -Force }
    }
    if (-not $isoOk) {
        Invoke-Download -Url $IsoUrl -Destination $isoPath
        $len = (Get-Item $isoPath).Length
        if ($len -ne $IsoSize) {
            throw ("Downloaded ISO size mismatch: got {0} bytes, expected {1}." -f $len, $IsoSize)
        }
        Write-Log "ISO size OK. Verifying SHA-256 (6.25 GB, takes a moment)..."
        $hash = Get-FileSha256 -Path $isoPath
        if ($hash -ne $IsoSha256) {
            throw ("Downloaded ISO SHA-256 mismatch: got {0}, expected {1}." -f $hash, $IsoSha256)
        }
        Write-Log "ISO SHA-256 verified."
    }

    Write-Log "Mounting ISO and copying CABs..."
    $img = Mount-DiskImage -ImagePath $isoPath -PassThru -ErrorAction Stop
    try {
        $vol = $img | Get-Volume
        if ($null -eq $vol -or $null -eq $vol.DriveLetter) {
            throw "Mounted ISO has no drive letter."
        }
        $repo = ("{0}:\LanguagesAndOptionalFeatures" -f $vol.DriveLetter)
        if (-not (Test-Path $repo)) {
            throw ("LanguagesAndOptionalFeatures folder not found in the ISO ({0})." -f $repo)
        }
        foreach ($cab in $Cabs) {
            $src = Join-Path $repo $cab.Name
            if (-not (Test-Path $src)) {
                throw ("CAB not found in ISO: {0}" -f $cab.Name)
            }
            if ((Get-Item $src).Length -ne $cab.Size) {
                throw ("CAB size mismatch in ISO: {0} is {1} bytes, expected {2}." -f $cab.Name, (Get-Item $src).Length, $cab.Size)
            }
            Copy-Item -Path $src -Destination (Join-Path $fodDir $cab.Name) -Force -ErrorAction Stop
            Write-Log ("  copied {0} ({1} bytes)" -f $cab.Name, $cab.Size)
        }
    } finally {
        Dismount-DiskImage -ImagePath $isoPath -ErrorAction SilentlyContinue | Out-Null
    }

    if (-not (Test-CacheComplete -FodDir $fodDir)) {
        throw "FoD CAB cache is still incomplete after copying."
    }
    Remove-Item $isoPath -Force -ErrorAction SilentlyContinue
    Write-Log ("FoD CAB cache ready in {0} ({1} CABs). ISO deleted." -f $fodDir, $Cabs.Count)
    exit 0
} catch {
    Write-Log ("ERROR: {0}" -f $_.Exception.Message)
    Write-Log "FoD CAB cache was NOT completed. The reinstall must not start."
    exit 1
}
