# cache-heu.ps1 (Win7 only, section 101/105)
# Cache the user-supplied HEU_KMS_Activator.zip sitting next to
# this script in the kit into DATA\cache\, so first-boot can
# extract it to D:\HEU_KMS_Activator\ after the reinstall.
# The zip is the user's own file: it ships in the kit and DATA
# cache only, never in the public repo. Missing zip = log and
# skip. Best-effort, never executed here, always exits 0.
#
# Section 105: Win7 no longer carries
# Microsoft-Activation-Script-chts (user decision 2026-12-30;
# main branch keeps MAS). Any stale MAS zip left in DATA\cache\
# by an earlier prepare is deleted here so it is not stashed,
# restored or extracted again.
#
# This script is pure ASCII with CRLF endings.

$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")
$DataLabel = "REINSTALL-DATA"
$CacheDirName = "cache"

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

$drive = Get-DataDrive
if ($null -eq $drive) {
    Write-Log "WARNING: no REINSTALL-DATA partition found; HEU spare copy skipped. The reinstall can continue."
    exit 0
}
$cacheDir = ("{0}:\{1}" -f $drive, $CacheDirName)
try {
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null }
    $staleMas = Join-Path $cacheDir "Microsoft-Activation-Script-chts.zip"
    if (Test-Path $staleMas) {
        Remove-Item $staleMas -Force -ErrorAction Stop
        Write-Log "[HEU] Removed stale Microsoft-Activation-Script-chts.zip from DATA cache (section 105: Win7 does not carry MAS)."
    }
    $heuSrc = Join-Path $script:ToolsDir "HEU_KMS_Activator.zip"
    if (-not (Test-Path $heuSrc)) {
        Write-Log "[HEU] No HEU_KMS_Activator.zip next to this script; skipped."
    } else {
        $heuDst = Join-Path $cacheDir "HEU_KMS_Activator.zip"
        Copy-Item $heuSrc $heuDst -Force -ErrorAction Stop
        Write-Log ("[HEU] Cached {0} ({1} bytes). first-boot will extract it to D:\HEU_KMS_Activator\ (not executed)." -f $heuDst, (Get-Item $heuDst).Length)
    }
} catch {
    Write-Log ("[HEU] WARNING: caching HEU_KMS_Activator.zip failed: {0}" -f $_.Exception.Message)
}
exit 0
