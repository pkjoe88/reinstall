# download-win7-extras.ps1 (Section 87, Win7 independent kit)
# Runs on the prepare host (Win7 PS2.0 via ps2-compat, or Win10/11). Caches into
# REINSTALL-DATA\win7\ everything first-boot needs offline:
#   - KB3140245 .msu (TLS 1.1/1.2 WinHTTP default protocols)
#   - Embedded only: zh-TW lp.cab extracted from the MUI ISO
#     (the MUI ISO itself is not cached; only lp.cab is kept)
# Pure ASCII, CRLF.
param(
    [string]$Edition = "ULTIMATE",
    [string]$Arch = "x64",
    [string]$MuiIsoFileName = ""
)
$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")
$ErrorActionPreference = "Stop"

$vol = Get-Volume -FileSystemLabel "REINSTALL-DATA" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $vol -or $null -eq $vol.DriveLetter) { throw "REINSTALL-DATA volume with a drive letter not found." }
$win7Dir = ("{0}:\win7" -f $vol.DriveLetter)
if (-not (Test-Path $win7Dir)) { New-Item -ItemType Directory -Force -Path $win7Dir | Out-Null }
Write-Host ("Win7 extras folder: {0}" -f $win7Dir)

# --- KB3140245 (Microsoft Update Catalog direct links) ---
if ($Arch -eq "x86") {
    $kbUrl = "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/updt/2016/04/windows6.1-kb3140245-x86_cdafb409afbe28db07e2254f40047774a0654f18.msu"
    $kbName = "windows6.1-kb3140245-x86.msu"
} else {
    $kbUrl = "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/updt/2016/04/windows6.1-kb3140245-x64_5b067ffb69a94a6e5f9da89ce88c658e52a0dec0.msu"
    $kbName = "windows6.1-kb3140245-x64.msu"
}
$kbPath = Join-Path $win7Dir $kbName
if ((Test-Path $kbPath) -and ((Get-Item $kbPath).Length -gt 100000)) {
    Write-Host ("KB3140245 already cached: {0}" -f $kbName)
} else {
    Write-Host ("Downloading KB3140245 ({0})..." -f $Arch)
    Invoke-WebRequest -Uri $kbUrl -OutFile $kbPath -UseBasicParsing -TimeoutSec 300
    if ((Get-Item $kbPath).Length -lt 100000) { throw "KB3140245 download looks too small; aborting." }
    Write-Host ("KB3140245 cached ({0} bytes)." -f (Get-Item $kbPath).Length)
}
# Drop the other arch copy so DATA keeps one set only.
Get-ChildItem $win7Dir -Filter "windows6.1-kb3140245-*.msu" |
    Where-Object { $_.Name -ne $kbName } |
    ForEach-Object { Remove-Item $_.FullName -Force }

# --- Embedded: zh-TW lp.cab from the MUI ISO ---
if ($Edition -eq "EMBEDDED") {
    if ([string]::IsNullOrEmpty($MuiIsoFileName)) { throw "Embedded selected but no MUI ISO filename was passed." }
    $lpPath = Join-Path $win7Dir ("lp-zh-TW-{0}.cab" -f $Arch)
    if ((Test-Path $lpPath) -and ((Get-Item $lpPath).Length -gt 1000000)) {
        Write-Host "zh-TW lp.cab already cached."
    } else {
        Write-Host ("Generating fresh MUI ISO link for {0}..." -f $MuiIsoFileName)
        $api = ("https://ntriver.org/api/drive/generate-link?filename={0}" -f $MuiIsoFileName)
        $resp = Invoke-RestMethod -Method Put -Uri $api -Headers @{"X-Original-Referrer"="direct"} -TimeoutSec 60
        if ($null -eq $resp -or [string]::IsNullOrEmpty([string]$resp.url)) { throw "ntriver API did not return a MUI ISO URL." }
        $muiIso = Join-Path $env:TEMP $MuiIsoFileName
        Write-Host "Downloading MUI ISO to TEMP (about 1.3 GB, not cached in DATA)..."
        Invoke-WebRequest -Uri ([string]$resp.url) -OutFile $muiIso -UseBasicParsing -TimeoutSec 1800
        if (-not (Get-Command Mount-DiskImage -ErrorAction SilentlyContinue)) {
            throw "Embedded lp.cab extraction needs Mount-DiskImage (Win8+); on a Win7 prepare host, pre-cache lp-zh-TW-$Arch.cab in DATA\win7 or prepare from Win10/11."
        }
        $img = Mount-DiskImage -ImagePath $muiIso -PassThru
        try {
            $letter = ($img | Get-Volume).DriveLetter
            $root = ("{0}:\" -f $letter)
            # MUI ISO layout is not documented; find every lp.cab and
            # pick the zh-TW one by DISM package info, never by name.
            $cands = @(Get-ChildItem $root -Recurse -Filter "lp.cab" -ErrorAction SilentlyContinue)
            Write-Host ("Found {0} lp.cab candidate(s) in MUI ISO." -f $cands.Count)
            $picked = $null
            foreach ($c in $cands) {
                $info = & dism.exe /English /Get-PackageInfo /PackagePath:$($c.FullName) 2>&1 | Out-String
                if ($info -match "zh-TW") { $picked = $c; break }
            }
            if ($null -eq $picked) { throw "No zh-TW lp.cab found in the MUI ISO; aborting so first-boot does not guess." }
            Copy-Item $picked.FullName $lpPath -Force
            Write-Host ("zh-TW lp.cab cached from {0} ({1} bytes)." -f $picked.FullName, (Get-Item $lpPath).Length)
        } finally {
            Dismount-DiskImage -ImagePath $muiIso -ErrorAction SilentlyContinue | Out-Null
            Remove-Item $muiIso -Force -ErrorAction SilentlyContinue
        }
    }
}
# --- Section 100: Win7 update chain (official Microsoft only) ---
# SP1 -> KB3020369 (2015 SSU) -> KB3125574 convenience rollup
# (to Apr 2016) -> KB3172605 (Jul 2016 rollup) -> KB4490628
# (2019 SSU) -> KB4474419 v3 (SHA-2) -> KB4536952 (2020 SSU,
# x64 only link verified; recommended, not required) ->
# KB4534310 (Jan 2020 monthly rollup, last free rollup).
# ESU updates after Jan 2020 need a paid ESU key and are NOT
# included; no third-party pack (Simplix) is used. All URLs are
# Microsoft download/catalog hosts, HEAD-verified 2026-12-30 with
# exact sizes below; a cached file with the wrong size is
# re-downloaded. Cached in DATA\win7\updates\ for first-boot.
$updDir = Join-Path $win7Dir "updates"
if (-not (Test-Path $updDir)) { New-Item -ItemType Directory -Force -Path $updDir | Out-Null }
if ($Arch -eq "x86") {
    $chain = @(
        @("01-KB3020369-x86.msu", "https://download.microsoft.com/download/C/0/8/C0823F43-BFE9-4147-9B0A-35769CBBE6B0/Windows6.1-KB3020369-x86.msu", 4229968),
        @("02-KB3125574-x86.msu", "https://catalog.s.download.windowsupdate.com/d/msdownload/update/software/updt/2016/05/windows6.1-kb3125574-v4-x86_ba1ff5537312561795cc04db0b02fbb0a74b2cbd.msu", 331377414),
        @("03-KB3172605-x86.msu", "https://download.microsoft.com/download/C/D/5/CD5DE7B2-E857-4BD4-AA9C-6B30C3E1735A/Windows6.1-KB3172605-x86.msu", 19091604),
        @("04-KB4490628-x86.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2019/03/windows6.1-kb4490628-x86_3cdb3df55b9cd7ef7fcb24fc4e237ea287ad0992.msu", 4217422),
        @("05-KB4474419-x86.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2019/09/windows6.1-kb4474419-v3-x86_0f687d50402790f340087c576886501b3223bec6.msu", 35919018),
        @("07-KB4534310-x86.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2020/01/windows6.1-kb4534310-x86_887a5caab59437e8f23aa5a4608950455bb37537.msu", 215140627)
    )
} else {
    $chain = @(
        @("01-KB3020369-x64.msu", "https://download.microsoft.com/download/5/D/0/5D0821EB-A92D-4CA2-9020-EC41D56B074F/Windows6.1-KB3020369-x64.msu", 9575735),
        @("02-KB3125574-x64.msu", "https://catalog.s.download.windowsupdate.com/d/msdownload/update/software/updt/2016/05/windows6.1-kb3125574-v4-x64_2dafb1d203c8964239af3048b5dd4b1264cd93b9.msu", 500046015),
        @("03-KB3172605-x64.msu", "https://download.microsoft.com/download/5/6/0/560504D4-F91A-4DEB-867F-C713F7821374/Windows6.1-KB3172605-x64.msu", 30659457),
        @("04-KB4490628-x64.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2019/03/windows6.1-kb4490628-x64_d3de52d6987f7c8bdc2c015dca69eac96047c76e.msu", 9543846),
        @("05-KB4474419-x64.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2019/09/windows6.1-kb4474419-v3-x64_b5614c6cea5cb4e198717789633dca16308ef79c.msu", 55853327),
        @("06-KB4536952-x64.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2020/01/windows6.1-kb4536952-x64_87f81056110003107fa0e0ec35a3b600ef300a14.msu", 9583079),
        @("07-KB4534310-x64.msu", "https://catalog.s.download.windowsupdate.com/c/msdownload/update/software/secu/2020/01/windows6.1-kb4534310-x64_4dc78a6eeb14e2eac1ede7381f4a93658c8e2cdc.msu", 329224110)
    )
}
# Drop the other arch chain so DATA keeps one set only.
$otherArch = "x64"; if ($Arch -eq "x64") { $otherArch = "x86" }
Get-ChildItem $updDir -Filter ("*-{0}.msu" -f $otherArch) -ErrorAction SilentlyContinue |
    ForEach-Object { Remove-Item $_.FullName -Force; Write-Host ("Removed other-arch update {0}." -f $_.Name) }
$needBytes = [long]0
foreach ($u in $chain) {
    $dest = Join-Path $updDir $u[0]
    if (-not ((Test-Path $dest) -and ((Get-Item $dest).Length -eq [long]$u[2]))) { $needBytes += [long]$u[2] }
}
$freeBytes = [long](Get-Volume -DriveLetter $vol.DriveLetter).SizeRemaining
Write-Host ("Win7 update chain: {0} package(s), {1} MiB to download, DATA free {2} MiB." -f $chain.Count, [math]::Floor($needBytes / 1MB), [math]::Floor($freeBytes / 1MB))
if ($needBytes -gt ($freeBytes - 256MB)) {
    throw ("Not enough space on DATA for the Win7 update chain: need {0} MiB, free {1} MiB. Delete old caches on DATA and re-run." -f [math]::Floor($needBytes / 1MB), [math]::Floor($freeBytes / 1MB))
}
foreach ($u in $chain) {
    $dest = Join-Path $updDir $u[0]
    if ((Test-Path $dest) -and ((Get-Item $dest).Length -eq [long]$u[2])) {
        Write-Host ("Update cached: {0}" -f $u[0]); continue
    }
    Write-Host ("Downloading {0} ({1} MiB)..." -f $u[0], [math]::Floor([long]$u[2] / 1MB))
    Invoke-WebRequest -Uri $u[1] -OutFile $dest -UseBasicParsing -TimeoutSec 1800
    if ((Get-Item $dest).Length -ne [long]$u[2]) {
        throw ("{0} downloaded size {1} != expected {2}; aborting so first-boot does not install a corrupt package." -f $u[0], (Get-Item $dest).Length, $u[2])
    }
    Write-Host ("Update cached: {0} ({1} bytes)." -f $u[0], (Get-Item $dest).Length)
}
Write-Host "Win7 update chain ready (to Jan 2020 KB4534310; ESU after that needs a paid key, not included)."
Write-Host "Win7 extras ready."
exit 0
