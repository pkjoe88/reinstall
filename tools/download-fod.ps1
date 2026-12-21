# download-fod.ps1
# Section 66: zh-TW ISO is native Traditional Chinese (section 58)
# and section 65 removed the language CABs. The only CAB left was
# NetFx3 (71 MB), but fetching it meant downloading the whole
# 6.25 GB Languages and Optional Features ISO on every fresh DATA.
# NetFx3 installs online from Windows Update in the FOD stage, so
# this step no longer downloads anything: it only reports whether a
# NetFx3 CAB cache from an earlier run is present. Always exits 0;
# a missing cache never blocks the reinstall.
#
# This script is pure ASCII with CRLF endings.

$DataLabel = "REINSTALL-DATA"
$NetFx3CabName = "Microsoft-Windows-NetFx3-OnDemand-Package~31bf3856ad364e35~amd64~~.cab"

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
}

$v = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
if ($null -eq $v) {
    Write-Log "No REINSTALL-DATA volume found; skipping FoD cache check. NetFx3 will install online."
    exit 0
}
$cabPath = Join-Path ("{0}:\fod" -f $v.DriveLetter) $NetFx3CabName
if (Test-Path $cabPath) {
    Write-Log ("NetFx3 CAB cache present: {0}. First-boot will use it offline." -f $cabPath)
} else {
    Write-Log "No NetFx3 CAB cache. Skipping download (zh-TW ISO needs no language CABs); NetFx3 will install online in first-boot."
}
exit 0
