# backup-nic-driver.ps1
# Back up the network adapter drivers currently in use and upload them to
# the pkjoe88/reinstall fork's GitHub Releases, BEFORE running reinstall.bat.
#
# Run this on the target machine, in an elevated (Run as administrator)
# PowerShell window, while the old Windows is still running:
#   powershell -ExecutionPolicy Bypass -File tools\backup-nic-driver.ps1
#
# First time on a machine, log in to GitHub once with the gh CLI:
#   gh auth login
#
# What it does:
#   1. Finds the physical network adapters that are up (in use).
#   2. Maps each adapter to its driver package: third-party drivers
#      (oemXX.inf) are exported with pnputil; inbox drivers are copied
#      from their DriverStore FileRepository folder.
#   3. Zips the exported packages as intel-nic-driver.zip (fixed name;
#      the driver version is in the release tag, not the file name).
#   4. If the REINSTALL-DATA partition exists (the partition reinstall.sh
#      keeps across reinstalls), saves the zip there and stops; the next
#      reinstall reads it from the local disk, no network or upload needed.
#   5. Otherwise (DATA partition not built yet) uploads the zip to GitHub
#      Releases as tag intel-nic-<DriverVersion>-<yyyymmdd>. If that
#      driver version was already uploaded, the upload is skipped. The
#      nic-driver-latest pointer release is updated to the new zip;
#      trans.sh downloads that release if the Intel website download
#      fails during reinstall and there is no DATA backup yet.
#
# Section 99 (Win7 branch): also export ALL third-party drivers to
# DATA\drivers\ (DISM /online /export-driver) so first-boot-win7
# can reinstall them after the reinstall (pnputil -i -a per INF).
# The target may be running Win10 now: many Win10 drivers will not
# install on Win7 (INF OS version / catalog signing); first-boot
# logs and skips those, never blocks. Best-effort: a failure here
# is logged and never fails the NIC backup. The NIC zip above
# stays: trans.sh needs it during the install stage.
#
# Section 110: full driver backup is best-effort and never blocks.
# Section 111: the NIC driver is a HARD GATE. A Win7 machine with
# no network after reinstall is unreachable, so prepare must prove
# a usable NIC driver exists BEFORE the reinstall starts: either
# (a) the exported backup INF contains the adapter hardware ID
# (PCI VEN/DEV), or (b) the official Intel Win7 legacy package
# (prowin32legacy/prowinx64legacy, pinned size) is cached in DATA.
# The GitHub nic-driver-latest fallback is NOT counted: verified
# 2026-12-31 it returns 404 (no such release) and its OS support
# was never verified for Win7. If neither (a) nor (b) holds, this
# script exits 1 and prepare stops; the system is untouched.
#
# Exit codes: 0 = hard gate passed;
# 1 = hard gate failed (message says what is missing).
# All output is in English. This script is pure ASCII with CRLF endings.

param([string]$Arch = "x86")
$ErrorActionPreference = "Stop"
$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")

$Repo = "pkjoe88/reinstall"
$AssetName = "intel-nic-driver.zip"
$LatestTag = "nic-driver-latest"
$WorkDir = Join-Path $env:TEMP "nic-driver-backup"
$ExportDir = Join-Path $WorkDir "drivers"
$ZipPath = Join-Path $WorkDir $AssetName

function Fail([string]$Message) {
    throw $Message
}


function Normalize-Name([string]$Name) {
    # Section 110: tolerant adapter-name matching across WMI classes.
    if ($null -eq $Name) { return "" }
    $n = $Name.ToLowerInvariant()
    $n = $n -replace "\(r\)", " " -replace "\(tm\)", " " -replace "[^a-z0-9]+", " "
    return ($n -replace "\s+", " ").Trim()
}

function Get-FileDigest([string]$Path) {
    # PS2.0 has no Get-FileHash; use .NET directly.
    try {
        $md5 = [System.Security.Cryptography.MD5]::Create()
        $fs = [System.IO.File]::OpenRead($Path)
        try { $hash = $md5.ComputeHash($fs) } finally { $fs.Close() }
        return ([System.BitConverter]::ToString($hash) -replace "-", "")
    } catch { return $null }
}

function Find-DriverStoreFolderForOem([string]$OemInf) {
    # Section 110: FileRepository folders hold the ORIGINAL inf name,
    # never oemXX.inf (that name lives only in Windows\Inf), so the
    # old "folder containing oemXX.inf" search always found nothing
    # on Win7. Windows\Inf\oemXX.inf is a byte copy of the original
    # inf, so match by content digest instead.
    $oemPath = Join-Path (Join-Path $env:SystemRoot "Inf") $OemInf
    if (-not (Test-Path $oemPath)) { return $null }
    $digest = Get-FileDigest $oemPath
    if ($null -eq $digest) { return $null }
    $repo = Join-Path $env:SystemRoot "System32\DriverStore\FileRepository"
    foreach ($folder in @(Get-ChildItem $repo -ErrorAction SilentlyContinue | Where-Object { $_.PSIsContainer })) {
        foreach ($inf in @(Get-ChildItem $folder.FullName -Filter "*.inf" -ErrorAction SilentlyContinue)) {
            if ((Get-FileDigest $inf.FullName) -eq $digest) { return $folder }
        }
    }
    return $null
}


function Get-HardwareId([string]$InstanceId) {
    # PCI\VEN_8086&DEV_1533&SUBSYS_... -> VEN_8086&DEV_1533
    if ($InstanceId -match "(?i)VEN_([0-9A-F]{4})&DEV_([0-9A-F]{4})") {
        return ("VEN_{0}&DEV_{1}" -f $Matches[1].ToUpper(), $Matches[2].ToUpper())
    }
    return $null
}

function Test-InfHasHardwareId([string]$Dir, [string]$HardwareId) {
    # Section 111 hard gate (a): an exported INF must name this
    # exact adapter, and a .sys must sit next to the package.
    if (-not $HardwareId) { return $false }
    $infs = @(Get-ChildItem $Dir -Recurse -Filter "*.inf" -ErrorAction SilentlyContinue)
    $sys = @(Get-ChildItem $Dir -Recurse -Filter "*.sys" -ErrorAction SilentlyContinue)
    if ($sys.Count -eq 0) { return $false }
    foreach ($inf in $infs) {
        try { $text = [System.IO.File]::ReadAllText($inf.FullName) } catch { continue }
        if ($text.ToUpper().Contains($HardwareId)) { return $true }
    }
    return $false
}

function Get-IntelLegacyPackage([string]$DataDrive, [string]$Arch) {
    # Section 111 hard gate (b): cache the official Intel Win7
    # legacy package in DATA while prepare still has network.
    # URL and size verified reachable 2026-12-31; the package INF
    # (e1r6232.inf) contains PCI\VEN_8086&DEV_1533 (I210).
    if ($Arch -eq "x64") {
        $name = "prowinx64legacy.exe"; $expect = 51490824
    } else {
        $name = "prowin32legacy.exe"; $expect = 45118104
    }
    $url = "https://downloadmirror.intel.com/18713/eng/" + $name
    $dest = ("{0}:\intel-nic-win7-legacy.exe" -f $DataDrive)
    if ((Test-Path $dest) -and ((Get-Item $dest).Length -eq $expect)) {
        Write-Host ("      [nic-gate] Intel Win7 legacy package already cached: {0} ({1} bytes)." -f $dest, $expect)
        return $true
    }
    # Section 112: Win7 PS2.0/.NET 3.5 cannot do TLS 1.2 to Intel
    # (connection closed, 2026-12-31) even with SecurityProtocol
    # forced. Try downloaders that carry their own TLS first:
    # cygwin curl (installed by reinstall.bat on this host),
    # then certutil (WinHTTP), then Invoke-WebRequest.
    Write-Host ("      [nic-gate] Downloading Intel Win7 legacy package {0} ..." -f $url)
    $downloaded = $false
    $curlExe = Join-Path $env:SystemDrive "cygwin\bin\curl.exe"
    if (Test-Path $curlExe) {
        & $curlExe -L --insecure --fail -o $dest $url
        if (($LASTEXITCODE -eq 0) -and (Test-Path $dest) -and ((Get-Item $dest).Length -eq $expect)) { $downloaded = $true }
        else { Write-Host "      [nic-gate] cygwin curl download did not produce the expected file; trying next method." }
    }
    if (-not $downloaded) {
        & certutil.exe -urlcache -f -split $url $dest | Out-Null
        if ((Test-Path $dest) -and ((Get-Item $dest).Length -eq $expect)) { $downloaded = $true }
        else { Write-Host "      [nic-gate] certutil download did not produce the expected file; trying next method." }
    }
    if (-not $downloaded) {
        try {
            Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -TimeoutSec 1800
        } catch {
            Write-Host ("      [nic-gate] WARNING: Intel legacy download failed: {0}" -f $_.Exception.Message)
            return $false
        }
    }
    if ((Test-Path $dest) -and ((Get-Item $dest).Length -eq $expect)) {
        Write-Host ("      [nic-gate] Intel Win7 legacy package cached: {0} ({1} bytes)." -f $dest, $expect)
        return $true
    }
    $got = 0; if (Test-Path $dest) { $got = (Get-Item $dest).Length }
    Write-Host ("      [nic-gate] WARNING: Intel legacy package size mismatch: got {0}, expected {1}." -f $got, $expect)
    return $false
}

function Export-AllDrivers {
    # Section 99: full third-party driver backup into DATA\drivers.
    try {
        $vol = Get-Volume -FileSystemLabel "REINSTALL-DATA" -ErrorAction SilentlyContinue |
            Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
        if ($null -eq $vol) {
            Write-Host "      [drivers] No REINSTALL-DATA partition; full driver export skipped."
            return
        }
        $dest = ("{0}:\drivers" -f $vol.DriveLetter)
        if (Test-Path $dest) {
            Write-Host ("      [drivers] Clearing previous driver backup at {0}..." -f $dest)
            Remove-Item $dest -Recurse -Force -ErrorAction Stop
        }
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Write-Host ("      [drivers] Exporting all third-party drivers to {0} (DISM)..." -f $dest)
        $o = & dism.exe /online /export-driver /destination:$dest 2>&1 | Out-String
        $code = $LASTEXITCODE
        if ($code -ne 0) {
            # Section 108: Win7 DISM has no /export-driver. Fall back
            # to copying every oem*.inf DriverStore folder by hand.
            Write-Host "      [drivers] DISM export unavailable (Win7?); copying DriverStore oem packages..."
            # Section 110: oemXX.inf names live in Windows\Inf, not in
            # FileRepository folders (those hold original inf names),
            # so enumerate Windows\Inf\oem*.inf and copy the matching
            # FileRepository folder found by inf content digest.
            $infDir = Join-Path $env:SystemRoot "Inf"
            $oemInfs = @(Get-ChildItem $infDir -Filter "oem*.inf" -ErrorAction SilentlyContinue)
            Write-Host ("      [drivers] Found {0} oem inf file(s) in {1}." -f $oemInfs.Count, $infDir)
            foreach ($oem in $oemInfs) {
                $folder = Find-DriverStoreFolderForOem $oem.Name
                if ($null -ne $folder) {
                    Copy-Item $folder.FullName (Join-Path $dest $folder.Name) -Recurse -Force -ErrorAction SilentlyContinue
                } else {
                    # No DriverStore match: keep at least the inf itself
                    # so the package is visible in the log/backup.
                    $only = Join-Path $dest ([System.IO.Path]::GetFileNameWithoutExtension($oem.Name))
                    New-Item -ItemType Directory -Force -Path $only | Out-Null
                    Copy-Item $oem.FullName $only -Force -ErrorAction SilentlyContinue
                    Write-Host ("      [drivers] WARNING: no DriverStore folder matched {0}; copied inf only." -f $oem.Name)
                }
            }
            if ($oemInfs.Count -eq 0) {
                Write-Host "      [drivers] No third-party oem drivers on this machine; nothing to copy."
            }
            $code = 0
        }
        $infs = @(Get-ChildItem $dest -Recurse -Filter "*.inf" -ErrorAction SilentlyContinue)
        $bytes = (Get-ChildItem $dest -Recurse | Where-Object { -not $_.PSIsContainer } -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        Write-Host ("      [drivers] DISM exit {0}; {1} driver packages, {2} MiB in {3}." -f $code, $infs.Count, [math]::Round($bytes / 1MB), $dest)
        if ($code -ne 0) { Write-Host ("      [drivers] WARNING: DISM export reported errors; continuing. {0}" -f ($o.Trim() -replace "\s+", " ")) }
    } catch {
        Write-Host ("      [drivers] WARNING: full driver export failed (continuing): {0}" -f $_.Exception.Message)
    }
}

try {
    Write-Host "[1/8] Checking administrator rights..."
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Fail "Please run this script as administrator (right-click PowerShell -> Run as administrator). pnputil export needs admin rights."
    }
    Write-Host "      Running as administrator."
    Export-AllDrivers

    Write-Host "[2/8] Finding network adapters in use..."
    $adapters = @(Get-NetAdapter -Physical | Where-Object { $_.Status -eq "Up" })
    if ($adapters.Count -eq 0) {
        Write-Host "      No adapter is up. Falling back to all physical adapters."
        $adapters = @(Get-NetAdapter -Physical)
    }
    if ($adapters.Count -eq 0) {
        Fail "No physical network adapter found on this machine."
    }
    foreach ($a in $adapters) {
        Write-Host ("      Adapter: {0}  Status: {1}" -f $a.InterfaceDescription, $a.Status)
    }

    Write-Host "[3/8] Mapping adapters to driver packages..."
    $drivers = @()
    # Section 110: map via Win32_NetworkAdapter.PNPDeviceID (present
    # on Win7) instead of PnP friendly-name equality. Win32_PnPEntity
    # has no PNPClass on Win7, so the old Get-PnpDevice -Class Net
    # filter returned nothing there.
    $wmiAdapters = @(Get-WmiObject Win32_NetworkAdapter -ErrorAction SilentlyContinue)
    foreach ($a in $adapters) {
        $instanceId = $null
        if ($a.PSObject.Properties["PNPDeviceID"] -and $a.PNPDeviceID) {
            $instanceId = [string]$a.PNPDeviceID
        }
        if (-not $instanceId) {
            $want = Normalize-Name $a.InterfaceDescription
            $match = $null
            foreach ($w in $wmiAdapters) {
                $have = Normalize-Name ([string]$w.Name)
                if ($have -eq $want) { $match = $w; break }
                if ($null -eq $match -and $want -and ($have.Contains($want) -or $want.Contains($have))) { $match = $w }
            }
            if ($null -ne $match) { $instanceId = [string]$match.PNPDeviceID }
        }
        if (-not $instanceId) {
            Fail ("Cannot find PnP device for adapter: {0}" -f $a.InterfaceDescription)
        }
        $dev = New-Object PSObject
        $dev | Add-Member NoteProperty InstanceId $instanceId
        $signed = Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceID -eq $dev.InstanceId } | Select-Object -First 1
        if ($null -eq $signed) {
            $wantName = Normalize-Name $a.InterfaceDescription
            $signed = Get-CimInstance Win32_PnPSignedDriver | Where-Object { (Normalize-Name ([string]$_.Description)) -eq $wantName } | Select-Object -First 1
        }
        if ($null -eq $signed) {
            Fail ("Cannot find signed driver for adapter: {0} (InstanceId: {1})" -f $a.InterfaceDescription, $dev.InstanceId)
        }
        Write-Host ("      {0} -> {1}  version {2}  provider {3}" -f $a.InterfaceDescription, $signed.InfName, $signed.DriverVersion, $signed.DriverProviderName)
        $drvObj = New-Object PSObject
        $drvObj | Add-Member NoteProperty Adapter $a.InterfaceDescription
        $drvObj | Add-Member NoteProperty InfName $signed.InfName
        $drvObj | Add-Member NoteProperty Version $signed.DriverVersion
        $drvObj | Add-Member NoteProperty Provider $signed.DriverProviderName
        $drvObj | Add-Member NoteProperty InstanceId $dev.InstanceId
        $drivers += $drvObj
    }
    # Dedupe by InfName: two ports can share one driver package.
    $drivers = @($drivers | Sort-Object InfName -Unique)

    Write-Host "[4/8] Exporting driver packages..."
    if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $ExportDir | Out-Null
    foreach ($d in $drivers) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($d.InfName)
        $dest = Join-Path $ExportDir $base
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        if ($d.InfName -match "^oem\d+\.inf$") {
            Write-Host ("      Exporting {0} with pnputil..." -f $d.InfName)
            pnputil /export-driver $d.InfName $dest
            if ($LASTEXITCODE -ne 0) {
                # Section 108: Win7 pnputil has no /export-driver;
                # copy the DriverStore folder holding this oem inf.
                Write-Host "      pnputil export unavailable (Win7?); copying DriverStore folder..."
                $found = Find-DriverStoreFolderForOem $d.InfName
                if ($null -eq $found) {
                    Fail ("Cannot export {0}: pnputil failed and no DriverStore folder holds it." -f $d.InfName)
                }
                Copy-Item (Join-Path $found.FullName "*") $dest -Recurse -Force
            }
        } else {
            Write-Host ("      {0} is an inbox driver; copying its DriverStore folder..." -f $d.InfName)
            $repo = Join-Path $env:SystemRoot "System32\DriverStore\FileRepository"
            $candidates = @(Get-ChildItem $repo | Where-Object { $_.PSIsContainer } | Where-Object { $_.Name -like "$base.inf_*" -and (Test-Path (Join-Path $_.FullName $d.InfName)) })
            if ($candidates.Count -eq 0) {
                Fail ("Cannot find DriverStore folder for inbox driver {0}." -f $d.InfName)
            }
            $src = ($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
            Write-Host ("      Copying from {0} ..." -f $src)
            Copy-Item (Join-Path $src "*") $dest -Recurse -Force
        }
        $infCount = @(Get-ChildItem $dest -Recurse -Filter "*.inf").Count
        if ($infCount -eq 0) {
            Fail ("Exported driver folder has no .inf file: {0}" -f $dest)
        }
        Write-Host ("      Exported {0} ({1} .inf file(s)) to {2}" -f $d.InfName, $infCount, $dest)
    }

    Write-Host "[5/8] Zipping driver packages..."
    if (Test-Path $ZipPath) { Remove-Item $ZipPath -Force }
    Compress-Archive -Path (Join-Path $ExportDir "*") -DestinationPath $ZipPath -Force
    if (-not (Test-Path $ZipPath)) {
        Fail ("Compress-Archive did not create {0}." -f $ZipPath)
    }
    $zipSize = (Get-Item $ZipPath).Length
    if ($zipSize -le 0) {
        Fail ("Zip file is empty: {0}." -f $ZipPath)
    }
    Write-Host ("      Created {0} ({1} bytes)." -f $ZipPath, $zipSize)

    Write-Host "[5b/8] Verifying NIC driver hard gate (Section 111)..."
    $script:NicGateBackup = $false
    foreach ($d in $drivers) {
        $hwid = Get-HardwareId $d.InstanceId
        if ($hwid -and (Test-InfHasHardwareId $ExportDir $hwid)) {
            Write-Host ("      [nic-gate] Backup INF matches adapter hardware ID {0} ({1})." -f $hwid, $d.Adapter)
            $script:NicGateBackup = $true
        } else {
            Write-Host ("      [nic-gate] WARNING: no exported INF contains hardware ID {0} ({1})." -f $hwid, $d.Adapter)
        }
    }

    Write-Host "[6/8] Checking for REINSTALL-DATA partition..."
    $dataVol = Get-Volume -FileSystemLabel "REINSTALL-DATA" -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
    if ($null -ne $dataVol) {
        $dataPath = ("{0}:\{1}" -f $dataVol.DriveLetter, $AssetName)
        Write-Host ("      Found REINSTALL-DATA partition ({0}:). Saving zip there; no GitHub upload needed." -f $dataVol.DriveLetter)
        Copy-Item $ZipPath $dataPath -Force
        $copied = Get-Item $dataPath -ErrorAction SilentlyContinue
        if (($null -eq $copied) -or ($copied.Length -ne $zipSize)) {
            Fail ("Copy to {0} failed (size mismatch or missing file)." -f $dataPath)
        }
        $intelOk = Get-IntelLegacyPackage ([string]$dataVol.DriveLetter) $Arch
        if (-not $script:NicGateBackup -and -not $intelOk) {
            Fail "NIC HARD GATE FAILED: backup INF does not match the adapter hardware ID and the Intel Win7 legacy package could not be cached in DATA. Reinstall NOT started; fix the NIC driver backup or network download first."
        }
        Write-Host ("      [nic-gate] PASSED (backup verified: {0}; Intel legacy cached: {1})." -f $script:NicGateBackup, $intelOk)
        Write-Host ""
        Write-Host "DONE. Driver backup saved to DATA partition:"
        Write-Host ("  {0} ({1} bytes)" -f $dataPath, $copied.Length)
        Write-Host "  Next reinstall will read it from there; no network needed."
        exit 0
    }
    Write-Host "      No REINSTALL-DATA partition found."
    if (-not $script:NicGateBackup) {
        Fail "NIC HARD GATE FAILED: no DATA partition and backup INF does not match the adapter hardware ID. Reinstall NOT started."
    }
    Write-Host "      [nic-gate] PASSED (backup verified). GitHub upload is extra only, not counted as a Win7 fallback."

    Write-Host "[7/8] Checking GitHub CLI (gh)..."
    $version = ($drivers | Sort-Object InfName | Select-Object -First 1).Version
    $date = Get-Date -Format "yyyyMMdd"
    $tag = "intel-nic-$version-$date"
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    if ($null -eq $gh) {
        Write-Host "      gh CLI is not installed. The driver zip is ready; upload it manually:"
        Write-Host "        1. Install gh: winget install GitHub.cli"
        Write-Host "        2. Log in once: gh auth login"
        Write-Host ("        3. Upload: gh release create {0} --repo {1} --title 'NIC driver backup {0}' --notes 'Backed up by tools/backup-nic-driver.ps1' '{2}'" -f $tag, $Repo, $ZipPath)
        Write-Host ("        4. Update the latest pointer: gh release upload {0} '{1}' --repo {2} --clobber" -f $LatestTag, $ZipPath, $Repo)
        Write-Host ("      Zip kept at: {0}" -f $ZipPath)
        exit 0
    }
    gh auth status --hostname github.com
    if ($LASTEXITCODE -ne 0) {
        Write-Host "      gh is installed but not logged in. Log in once and re-run this script:"
        Write-Host "        gh auth login"
        Write-Host ("      Zip kept at: {0}" -f $ZipPath)
        exit 0
    }
    Write-Host "      gh is installed and logged in."

    Write-Host ("[7/8] Checking whether driver version {0} was already uploaded..." -f $version)
    $existingTags = @(gh release list --repo $Repo --limit 100 --json tagName --jq ".[].tagName")
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("      Could not list releases (gh exit code {0}); will upload anyway." -f $LASTEXITCODE)
        $existingTags = @()
    }
    $prefix = "intel-nic-$version-"
    $already = @($existingTags | Where-Object { $_ -like "$prefix*" })
    if ($already.Count -gt 0) {
        Write-Host ("      Version {0} was already uploaded as {1}; skipping upload." -f $version, ($already -join ", "))
        Write-Host ("      Zip kept at: {0}" -f $ZipPath)
        exit 0
    }

    Write-Host ("[8/8] Uploading to GitHub Releases as {0}..." -f $tag)
    $notes = @(
        "NIC driver backup, exported on $date from $env:COMPUTERNAME.",
        "Created by tools/backup-nic-driver.ps1. Run it before reinstall.bat;",
        "trans.sh reads the backup from the REINSTALL-DATA partition first;",
        "this GitHub release is the fallback until that partition exists.",
        ""
    ) -join "`n"
    foreach ($d in ($drivers | Sort-Object InfName)) {
        $notes += ("- {0}: {1} version {2} ({3})" -f $d.Adapter, $d.InfName, $d.Version, $d.Provider) + "`n"
    }
    gh release create $tag --repo $Repo --title "NIC driver backup $tag" --notes $notes $ZipPath
    if ($LASTEXITCODE -ne 0) {
        Fail ("gh release create {0} failed with exit code {1}." -f $tag, $LASTEXITCODE)
    }
    Write-Host ("      Uploaded {0} to release {1}." -f $AssetName, $tag)

    gh release view $LatestTag --repo $Repo | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("      Creating pointer release {0}..." -f $LatestTag)
        gh release create $LatestTag --repo $Repo --title "NIC driver backup (latest)" --notes "Pointer to the latest backed-up NIC driver package. Updated by tools/backup-nic-driver.ps1; trans.sh reads the REINSTALL-DATA partition first and downloads this release only if that partition has no backup."
        if ($LASTEXITCODE -ne 0) {
            Fail ("gh release create {0} failed with exit code {1}." -f $LatestTag, $LASTEXITCODE)
        }
    }
    gh release upload $LatestTag $ZipPath --repo $Repo --clobber
    if ($LASTEXITCODE -ne 0) {
        Fail ("gh release upload to {0} failed with exit code {1}." -f $LatestTag, $LASTEXITCODE)
    }
    Write-Host ("      Updated pointer release {0}." -f $LatestTag)

    Write-Host ""
    Write-Host "DONE. Driver backup uploaded:"
    Write-Host ("  Release: https://github.com/{0}/releases/tag/{1}" -f $Repo, $tag)
    Write-Host ("  Latest:  https://github.com/{0}/releases/download/{1}/{2}" -f $Repo, $LatestTag, $AssetName)
    Write-Host ("  Zip kept at: {0}" -f $ZipPath)
    exit 0
} catch {
    Write-Host ""
    Write-Host ("FAIL: NIC driver hard gate did not pass: {0}" -f $_.Exception.Message)
    Write-Host "FAIL: reinstall NOT started. A Win7 machine with no NIC driver is unreachable; fix this first."
    exit 1
}
