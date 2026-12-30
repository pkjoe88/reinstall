# first-boot-setup.ps1
# First-boot automation orchestrator (pkjoe88/reinstall fork).
# Runs as SYSTEM from SetupComplete.cmd (via windows-first-boot.bat) and
# resumes across reboots through a scheduled task (FirstBootAutomation).
#
# Stages, in order:
#   LANG    Install the zh-TW language pack, then set the system
#           locale. Offline first: if DATA\fod\ holds the CAB cache
#           (download-fod.ps1 put it there during prepare), install
#           from there with DISM; otherwise fall back to
#           Install-Language from Windows Update. The per-user display
#           language is set by first-boot-logon.ps1 at first logon.
#   FOD     Install the 6 zh-TW language capabilities plus 2 optional
#           features (NetFx3, SMB1Protocol) via DISM, offline from
#           DATA\fod\ when the cache is present (/Source + /LimitAccess),
#           online otherwise. Returns REBOOT if any DISM call needs a
#           reboot (exit 3010/1641).
#   UPD1    Install the checkpoint .msu (Win11 KB5043080 / Win10
#           KB5062554, section 74) from the
#           REINSTALL-DATA partition (X:\updates\...) when present,
#           then reboot.
#   UPD2    Install every other cumulative-update .msu in
#           X:\updates\ (generic windows11.0-kb*-x64_*.msu, section
#           34: download-updates.ps1 fetches the newest one from the
#           Microsoft Update Catalog, so no KB number is hard-coded
#           here), in ascending KB-number order, then reboot.
#   DRIVER  Section 99: install the full third-party driver backup
#           from DATA\drivers\ (exported by prepare with DISM) via
#           pnputil /add-driver /subdirs /install, then run
#           backup-nic-driver.ps1 to refresh the NIC zip on DATA.
#   DONE    Remove the scheduled task; copy the log to DATA if present.
#           Section 39: extract the cached
#           Microsoft-Activation-Script-chts zip from DATA\cache\
#           to D:\Microsoft-Activation-Script-chts\ (best-effort,
#           logged, never blocks DONE).
#           Section 36 cleanup phase A: archive the logs to
#           C:\Windows\Logs\first-boot\, delete the big setup
#           residue (Windows.old, $Windows.~BT, Intel) and clear the
#           install residue on the REINSTALL-DATA partition
#           (intel-nic-driver.zip and the log copy there). Section 38:
#           the fod / updates / cache\windows.iso download caches on
#           DATA are KEPT so the next reinstall skips re-downloading
#           them (hash-verified before reuse).
#           The state
#           file and the root scripts stay for now: the completion
#           watcher polls state.txt and first-boot-logon.ps1 may
#           still retry at later logons. Phase B (a one-shot
#           FirstBootCleanup task at logon) removes them once the
#           logon script reports success via a marker file.
#
# Any stage may be skipped (missing files, no network). Failures are
# logged and never block the desktop. When DISM reports that an
# update installed but needs a reboot (exit 3010, or 1641), the
# script saves the next stage, logs, and reboots automatically; the
# scheduled task resumes at the next stage after the reboot. A stage
# may trigger at most 2 reboots; if it asks for a third, the script
# logs a warning and continues without rebooting (no infinite reboot
# loop). A checkpoint failure (e.g. exit 552) is logged and never
# blocks UPD2; on Win10 below 19044.6093 UPD2 then skips later KBs
# loudly (section 74) instead of applying a package that cannot land. A state file records
# progress so a reboot resumes at the next stage. Each stage is
# attempted at most 3 times.
#
# Log: C:\first-boot-automation\first-boot.log
# State: C:\first-boot-automation\state.txt ("STAGE|ATTEMPTS")
# .msu files (pre-placed by download-updates.ps1 before reinstall):
#   X:\updates\windows11.0-kb*-x64_<sha1>.msu
#   (X: = REINSTALL-DATA partition; the SHA1 embedded in the file
#   name is verified before install. KB5043080 / KB5062554 are the
#   checkpoints and install in UPD1; every other KB in UPD2.)
#
# This script is pure ASCII with CRLF endings.

$StateDir = "$env:SystemDrive\first-boot-automation"
$StateFile = Join-Path $StateDir "state.txt"
$LogFile = Join-Path $StateDir "first-boot.log"
$TaskName = "FirstBootAutomation"
$CleanupTaskName = "FirstBootCleanup"
$CleanupDir = "$env:SystemDrive\Windows\Logs\first-boot"
$CleanupScriptPath = Join-Path $CleanupDir "first-boot-cleanup.ps1"
$LogonDoneMarker = Join-Path $CleanupDir "logon-done.marker"
$ScriptPath = "$env:SystemDrive\first-boot-setup.ps1"
$LogonScriptPath = "$env:SystemDrive\first-boot-logon.ps1"
$ProgressScriptPath = "$env:SystemDrive\first-boot-progress.ps1"
$BackupScriptPath = "$env:SystemDrive\backup-nic-driver.ps1"
$DataLabel = "REINSTALL-DATA"
$UpdatesDirName = "updates"
$FodDirName = "fod"
$LangPackCabName = "Microsoft-Windows-Client-Language-Pack_x64_zh-tw.cab"
$MsuPattern = "windows*.0-kb*-x64_*.msu"
# Section 74: Win11 checkpoint KB5043080; Win10 checkpoint
# KB5062554 (2025-07-08, build 19044.6093). Later Win10 cumulative
# updates require KB5062554 installed first on the standalone
# package path, so UPD1 installs checkpoints, reboots, UPD2 the rest.
$CheckpointKbs = @(5043080, 5062554)
# Section 99: DRIVER runs right after FOD, before UPD, so the
# NIC driver from the full backup is in before anything needs
# the network (LINE notify, online FOD fallback already passed).
$Stages = @("LANG", "FOD", "DRIVER", "UPD1", "UPD1V", "UPD1V2", "UPD2", "UPD3", "EDITION", "DONE")
$MaxAttempts = 3
$MaxRebootsPerStage = 2
$RebootExitCodes = @(3010, 1641)

$Capabilities = @(
    "Language.Basic~~~zh-TW~0.0.1.0",
    "Language.Fonts.Hant~~~und-Hant~0.0.1.0",
    "Language.OCR~~~zh-TW~0.0.1.0",
    "Language.Handwriting~~~zh-TW~0.0.1.0",
    "Language.TextToSpeech~~~zh-TW~0.0.1.0",
    "Language.Speech~~~zh-TW~0.0.1.0"
)

# Optional Windows features installed in the FOD stage (same DISM
# mechanism as the language capabilities). NetFx3 (.NET Framework 3.5)
# payload comes from the DATA\fod\ cache when present, else it
# downloads from Windows Update; a failure is logged and skipped.
$OptionalFeatures = @(
    "NetFx3",
    "SMB1Protocol"
)

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
}

function Get-State {
    if (-not (Test-Path $StateFile)) { return @{ Stage = "LANG"; Attempts = 0 } }
    $raw = Get-Content $StateFile -TotalCount 1 -ErrorAction SilentlyContinue
    if ([string]::IsNullOrWhiteSpace($raw)) { return @{ Stage = "LANG"; Attempts = 0 } }
    $parts = $raw.Split("|")
    $stage = $parts[0].Trim()
    if ($Stages -notcontains $stage) { return @{ Stage = "LANG"; Attempts = 0 } }
    $attempts = 0
    if ($parts.Count -ge 2) { [int]::TryParse($parts[1].Trim(), [ref]$attempts) | Out-Null }
    return @{ Stage = $stage; Attempts = $attempts }
}

function Set-State {
    param([string]$Stage, [int]$Attempts)
    Set-Content -Path $StateFile -Value ("{0}|{1}" -f $Stage, $Attempts) -Encoding ascii -Force
}

function Test-Network {
    try {
        if (Test-Connection -ComputerName 8.8.8.8 -Count 2 -Quiet -ErrorAction Stop) { return $true }
    } catch { }
    try {
        $null = [System.Net.Dns]::GetHostEntry("www.microsoft.com")
        return $true
    } catch { }
    return $false
}

function Get-DataDrive {
    $v = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
    if ($null -eq $v) { return $null }
    return $v.DriveLetter
}

function Get-FodRepo {
    # DATA\fod\ CAB cache prepared by download-fod.ps1. Returns the
    # folder path only when the language pack CAB is really there;
    # anything else means "no offline cache, use the online path".
    $drive = Get-DataDrive
    if ($null -eq $drive) { return $null }
    $repo = ("{0}:\{1}" -f $drive, $FodDirName)
    if (Test-Path (Join-Path $repo $LangPackCabName)) { return $repo }
    return $null
}

function Invoke-JobTimed {
    param([scriptblock]$Script, [object[]]$ArgumentList, [int]$TimeoutSec, [string]$Name)
    Write-Log ("  [job] {0} (timeout {1}s)" -f $Name, $TimeoutSec)
    try {
        $job = Start-Job -ScriptBlock $Script -ArgumentList $ArgumentList
    } catch {
        Write-Log ("  [job] {0} could not start: {1}" -f $Name, $_.Exception.Message)
        return [PSCustomObject]@{ TimedOut = $false; ExitCode = $null; Output = $_.Exception.Message; Success = $false }
    }
    $done = Wait-Job -Job $job -Timeout $TimeoutSec
    if ($null -eq $done) {
        Write-Log ("  [job] {0} timed out after {1}s; stopping job." -f $Name, $TimeoutSec)
        Stop-Job -Job $job | Out-Null
        Remove-Job -Job $job -Force | Out-Null
        return [PSCustomObject]@{ TimedOut = $true; ExitCode = $null; Output = ""; Success = $false }
    }
    if ($job.State -eq "Failed") {
        $reason = ""
        if ($null -ne $job.JobStateInfo.Reason) { $reason = $job.JobStateInfo.Reason.Message }
        Write-Log ("  [job] {0} failed: {1}" -f $Name, $reason)
        Remove-Job -Job $job -Force | Out-Null
        return [PSCustomObject]@{ TimedOut = $false; ExitCode = $null; Output = $reason; Success = $false }
    }
    $out = Receive-Job -Job $job
    Remove-Job -Job $job -Force | Out-Null
    if ($null -eq $out) {
        return [PSCustomObject]@{ TimedOut = $false; ExitCode = $null; Output = "job returned no result"; Success = $false }
    }
    if ($out -is [array]) { $out = $out[-1] }
    return $out
}

function Initialize-FirstBoot {
    $exists = $false
    try { $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop; $exists = $true } catch { $exists = $false }
    if (-not $exists) {
        $action = "powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $ScriptPath"
        $r = & schtasks.exe /create /tn $TaskName /tr $action /sc onstart /ru SYSTEM /rl HIGHEST /f 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) { Write-Log ("Registered scheduled task '{0}' (SYSTEM, at startup) for reboot resume." -f $TaskName) }
        else { Write-Log ("WARNING: could not register scheduled task '{0}': {1}" -f $TaskName, $r) }
    } else {
        Write-Log ("Scheduled task '{0}' already exists." -f $TaskName)
    }
    $runOnceCmd = "powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $LogonScriptPath"
    & reg.exe add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" /v FirstBootLogon /t REG_SZ /d $runOnceCmd /f | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Log "Registered RunOnce entry for the first-logon language script." }
    else { Write-Log "WARNING: could not register the RunOnce entry." }
    if (Test-Path $ProgressScriptPath) {
        $progressCmd = "powershell -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $ProgressScriptPath"
        & reg.exe add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" /v FirstBootProgress /t REG_SZ /d $progressCmd /f | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Log "Registered RunOnce entry for the progress UI." }
        else { Write-Log "WARNING: could not register the RunOnce entry for the progress UI." }
    } else {
        Write-Log "Progress UI script not found; skipping its RunOnce entry."
    }
}

function Test-EnglishInstall {
    # Section 92: Win11 English (en-US IoT ISO) must stay English.
    # The unattend locale comes from the image default language, so
    # an en-* system locale means the English variant; zh-TW rounds
    # always report zh-TW here. Never install zh-TW on English.
    try { return ((Get-WinSystemLocale).Name -like "en-*") } catch { return $false }
}

function Invoke-LangStage {
    if (Test-EnglishInstall) { Write-Log "[LANG] English install (en-US IoT); zh-TW language pack skipped, UI stays English."; return }
    # Section 58: zh-TW ISO installs Traditional Chinese natively;
    # skip the language pack when system locale is already zh-TW.
    try { if ((Get-WinSystemLocale).Name -eq "zh-TW") { Write-Log "[LANG] System locale already zh-TW (zh-TW ISO); language pack skipped."; return } } catch { }
    Write-Log "[LANG] Installing Traditional Chinese language pack (zh-TW)..."
    $installed = $false
    $repo = Get-FodRepo
    if ($null -ne $repo) {
        # Offline path: Add-Package the CABs cached in DATA\fod\, in
        # the official order (Basic, language pack, Taiwan package).
        # Online Install-Language timed out at 600s on the 2026-12-11
        # live run; the cache exists so this stage needs no network.
        $cabNames = @(
            "Microsoft-Windows-LanguageFeatures-Basic-zh-tw-Package~31bf3856ad364e35~amd64~~.cab",
            $LangPackCabName,
            "Microsoft-Windows-InternationalFeatures-Taiwan-Package~31bf3856ad364e35~amd64~~.cab"
        )
        $cabs = @($cabNames | ForEach-Object { Join-Path $repo $_ } | Where-Object { Test-Path $_ })
        if ($cabs.Count -lt $cabNames.Count) {
            # Section 66: language CABs are no longer cached (zh-TW
            # ISO). An incomplete set must not count as installed.
            Write-Log ("[LANG] Offline language CABs incomplete ({0}/{1}); falling back to online Install-Language." -f $cabs.Count, $cabNames.Count)
            $repo = $null
        } else {
        Write-Log ("[LANG] Offline CAB cache found at {0} ({1} CABs). Installing offline..." -f $repo, $cabs.Count)
        $r = Invoke-JobTimed -Script {
            param([string[]]$Cabs)
            $out = ""
            foreach ($cab in $Cabs) {
                $o = dism /online /add-package /packagepath:$cab /norestart 2>&1 | Out-String
                $code = $LASTEXITCODE
                $out += $o
                if ($code -ne 0 -and $code -ne 3010) {
                    return [PSCustomObject]@{ TimedOut = $false; ExitCode = $code; Output = $out; Success = $false }
                }
            }
            return [PSCustomObject]@{ TimedOut = $false; ExitCode = 0; Output = $out; Success = $true }
        } -ArgumentList @(,$cabs) -TimeoutSec 600 -Name "Offline language pack (DISM Add-Package)"
        if ($r.Success) {
            $installed = $true
            Write-Log "[LANG] Offline language pack install OK."
        } else {
            Write-Log ("[LANG] Offline install failed (exit {0}); falling back to online Install-Language." -f $r.ExitCode)
        }
        }
    }
    if (-not $installed -and -not (Test-Network)) {
        Write-Log "[LANG] SKIP: no offline cache and no network (cannot reach 8.8.8.8 or resolve www.microsoft.com). Run set-language-zh-tw.ps1 manually later."
        return
    }
    for ($i = 1; (-not $installed) -and ($i -le 2); $i++) {
        $r = Invoke-JobTimed -Script {
            try {
                $o = Install-Language -Language zh-TW | Out-String
                [PSCustomObject]@{ TimedOut = $false; ExitCode = 0; Output = $o; Success = $true }
            } catch {
                [PSCustomObject]@{ TimedOut = $false; ExitCode = 1; Output = $_.Exception.Message; Success = $false }
            }
        } -ArgumentList @() -TimeoutSec 600 -Name ("Install-Language attempt {0}" -f $i)
        if ($r.Success) { $installed = $true; break }
        Write-Log ("[LANG] Install-Language attempt {0} failed: {1}" -f $i, $r.Output)
        if ($i -lt 2) { Start-Sleep -Seconds 60 }
    }
    if (-not $installed) {
        Write-Log "[LANG] SKIP: Install-Language failed after retries. Run set-language-zh-tw.ps1 manually later."
        return
    }
    Write-Log "[LANG] Language pack installed. Setting system locale to zh-TW..."
    try {
        Set-WinSystemLocale -SystemLocale zh-TW
        Write-Log "[LANG] System locale set to zh-TW."
    } catch {
        Write-Log ("[LANG] WARNING: Set-WinSystemLocale failed: {0}" -f $_.Exception.Message)
    }
    $intl = & dism.exe /online /get-intl 2>&1 | Out-String
    if ($intl -match "zh-TW") { Write-Log "[LANG] Verified: zh-TW is in the installed language list." }
    else { Write-Log "[LANG] WARNING: zh-TW not found in 'dism /online /get-intl' output." }
    Write-Log "[LANG] Done. The per-user display language is set by first-boot-logon.ps1 at first logon."
}

function Invoke-FodStage {
    $repo = Get-FodRepo
    $hasNetwork = Test-Network
    if ($null -ne $repo) {
        Write-Log ("[FOD] Checking zh-TW language capabilities (already-installed ones skipped) + NetFx3/SMB1Protocol offline from {0}..." -f $repo)
    } else {
        Write-Log "[FOD] Checking zh-TW language capabilities (already-installed ones skipped) + NetFx3/SMB1Protocol via online DISM..."
    }
    if (($null -eq $repo) -and (-not $hasNetwork)) {
        Write-Log "[FOD] SKIP: no offline cache and no network. Run install-lang-features.bat manually later."
        return "NEXT"
    }
    $failed = @()
    $needsReboot = $false
    # Section 92: English install skips zh-TW capabilities, but
    # NetFx3/SMB1Protocol below still run.
    $capsToInstall = $Capabilities
    if (Test-EnglishInstall) {
        Write-Log "[FOD] English install; zh-TW language capabilities skipped."
        $capsToInstall = @()
    }
    foreach ($cap in $capsToInstall) {
        # Section 65: zh-TW ISO already carries the zh-TW language
        # capabilities; skip ones already installed instead of
        # reinstalling them from the FoD cache (which no longer
        # downloads language CABs).
        $capState = & dism.exe /online /get-capability /capabilityname:$cap 2>&1 | Out-String
        if ($capState -match "State\s*:\s*Installed") {
            Write-Log ("[FOD] {0} is already installed; skipped." -f $cap)
            continue
        }
        $ok = $false
        for ($i = 1; $i -le 2; $i++) {
            $useRepo = ""
            if (($null -ne $repo) -and (($i -eq 1) -or (-not $hasNetwork))) { $useRepo = $repo }
            $r = Invoke-JobTimed -Script {
                param([string]$Cap, [string]$Repo)
                if ($Repo -ne "") {
                    $o = dism /online /add-capability /capabilityname:$Cap /source:$Repo /limitaccess 2>&1 | Out-String
                } else {
                    $o = dism /online /add-capability /capabilityname:$Cap 2>&1 | Out-String
                }
                $code = $LASTEXITCODE
                [PSCustomObject]@{ TimedOut = $false; ExitCode = $code; Output = $o; Success = ($code -eq 0) }
            } -ArgumentList @($cap, $useRepo) -TimeoutSec 300 -Name ("Add-Capability {0} attempt {1}" -f $cap, $i)
            if ($null -ne $r.ExitCode -and $r.ExitCode -in $RebootExitCodes) { $needsReboot = $true }
            if ($r.Success) { $ok = $true; break }
            Write-Log ("[FOD] {0} attempt {1} failed (exit {2})." -f $cap, $i, $r.ExitCode)
            if ($i -lt 2) { Start-Sleep -Seconds 30 }
        }
        if (-not $ok) {
            $state = & dism.exe /online /get-capability /capabilityname:$cap 2>&1 | Out-String
            if ($state -match "State\s*:\s*Installed") {
                Write-Log ("[FOD] {0} is already installed." -f $cap)
                $ok = $true
            }
        }
        if ($ok) { Write-Log ("[FOD] OK: {0}" -f $cap) }
        else { Write-Log ("[FOD] FAILED: {0} (will not block the rest)." -f $cap); $failed += $cap }
    }
    foreach ($feat in $OptionalFeatures) {
        $ok = $false
        for ($i = 1; $i -le 2; $i++) {
            $useRepo = ""
            if (($null -ne $repo) -and (($i -eq 1) -or (-not $hasNetwork))) { $useRepo = $repo }
            $r = Invoke-JobTimed -Script {
                param([string]$Feat, [string]$Repo)
                if ($Repo -ne "") {
                    $o = dism /online /enable-feature /featurename:$Feat /all /source:$Repo /limitaccess 2>&1 | Out-String
                } else {
                    $o = dism /online /enable-feature /featurename:$Feat /all 2>&1 | Out-String
                }
                $code = $LASTEXITCODE
                [PSCustomObject]@{ TimedOut = $false; ExitCode = $code; Output = $o; Success = ($code -eq 0) }
            } -ArgumentList @($feat, $useRepo) -TimeoutSec 900 -Name ("Enable-Feature {0} attempt {1}" -f $feat, $i)
            if ($null -ne $r.ExitCode -and $r.ExitCode -in $RebootExitCodes) { $needsReboot = $true }
            if ($r.Success) { $ok = $true; break }
            Write-Log ("[FOD] {0} attempt {1} failed (exit {2})." -f $feat, $i, $r.ExitCode)
            if ($i -lt 2) { Start-Sleep -Seconds 30 }
        }
        if (-not $ok) {
            $state = & dism.exe /online /get-feature /featurename:$feat 2>&1 | Out-String
            if ($state -match "State\s*:\s*Enabled") {
                Write-Log ("[FOD] {0} is already enabled." -f $feat)
                $ok = $true
            }
        }
        if ($ok) { Write-Log ("[FOD] OK: {0}" -f $feat) }
        else {
            if ($feat -eq "NetFx3") {
                Write-Log "[FOD] FAILED: NetFx3 (will not block the rest). It downloads its payload from Windows Update; install it manually later with: DISM /Online /Enable-Feature /FeatureName:NetFx3 /All"
            } else {
                Write-Log ("[FOD] FAILED: {0} (will not block the rest)." -f $feat)
            }
            $failed += $feat
        }
    }
    if ($failed.Count -eq 0) { Write-Log "[FOD] Done: all 6 capabilities + 2 optional features installed." }
    else { Write-Log ("[FOD] Done with failures ({0}): {1}" -f $failed.Count, ($failed -join ", ")) }
    if ($needsReboot) { return "REBOOT" }
    return "NEXT"
}

function Get-UpdateMsus {
    param([string]$DriveLetter, [bool]$CheckpointOnly)
    # Section 34: generic cumulative-update discovery. Every
    # windows11.0-kb<kb>-x64_<sha1>.msu in DATA\updates\ is a
    # candidate; the SHA1 embedded in the file name is verified
    # before install (no hard-coded KB numbers or hashes, so a
    # newer Catalog download just works). UPD1 takes only the
    # checkpoint KBs; UPD2 takes everything else. Order is
    # ascending KB number (checkpoint first by stage, then older
    # targets before newer ones). Returns an array (possibly
    # empty) of @{ Kb; Name; Path }.
    $dir = ("{0}:\{1}" -f $DriveLetter, $UpdatesDirName)
    $files = @(Get-ChildItem -Path $dir -Filter $MsuPattern -File -ErrorAction SilentlyContinue)
    $result = @()
    foreach ($f in $files) {
        $m = [regex]::Match($f.Name, "^windows(1[01])\.0-kb(\d+)-x64_([0-9a-fA-F]{40})\.msu$")
        if (-not $m.Success) {
            Write-Log ("  Ignoring {0}: name does not carry a KB number and SHA1." -f $f.Name)
            continue
        }
        # Section 79: never offer the other version's packages.
        # DATA holds one version set, but a stale set from a
        # previous version choice must not reach wusa.
        $cvBuild = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue).CurrentBuild
        $wantPrefix = if ([string]$cvBuild -eq "19044") { "10" } else { "11" }
        if ($m.Groups[1].Value -ne $wantPrefix) {
            Write-Log ("  Ignoring {0}: windows{1}.0 package on build {2}." -f $f.Name, $m.Groups[1].Value, $cvBuild)
            continue
        }
        $kb = [int]$m.Groups[2].Value
        if ($CheckpointOnly -and ($kb -notin $CheckpointKbs)) { continue }
        if ((-not $CheckpointOnly) -and ($kb -in $CheckpointKbs)) { continue }
        Write-Log ("  Found {0} ({1} bytes)." -f $f.FullName, $f.Length)
        $hash = (Get-FileHash -Algorithm SHA1 -Path $f.FullName).Hash
        if ($hash -ne $m.Groups[3].Value.ToUpperInvariant()) {
            Write-Log ("  WARNING: SHA1 mismatch for {0}. Expected {1}, got {2}. Skipping this update." -f $f.Name, $m.Groups[3].Value.ToUpperInvariant(), $hash)
            continue
        }
        Write-Log "  SHA1 verified."
        $result += @{ Kb = $kb; Name = $f.Name; Path = $f.FullName }
    }
    return @($result | Sort-Object { $_.Kb })
}

function Invoke-UpdateStage {
    param([string]$Stage, [bool]$CheckpointOnly)
    if ($CheckpointOnly) {
        Write-Log ("[{0}] Installing checkpoint update(s) from REINSTALL-DATA..." -f $Stage)
    } else {
        Write-Log ("[{0}] Installing cumulative update(s) from REINSTALL-DATA..." -f $Stage)
    }
    $drive = Get-DataDrive
    if ($null -eq $drive) {
        Write-Log ("[{0}] SKIP: no REINSTALL-DATA partition. Put the .msu files in X:\updates\ before reinstall." -f $Stage)
        return "NEXT"
    }
    $msus = @(Get-UpdateMsus -DriveLetter $drive -CheckpointOnly $CheckpointOnly)
    if (-not $CheckpointOnly) {
        # Section 74: on Win10 below build 19044.6093 the checkpoint
        # KB5062554 has not landed (missing or failed in UPD1), so a
        # later cumulative package will not apply; skip it loudly
        # instead of letting wusa report a misleading result. Windows
        # Update can still catch up after install.
        $cv = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
        if ($null -ne $cv -and [string]$cv.CurrentBuild -eq "19044" -and [int]$cv.UBR -lt 6093) {
            $kept = @()
            foreach ($msu in $msus) {
                if ($msu.Kb -gt 5062554) {
                    Write-Log ("[{0}] SKIP KB{1}: build 19044.{2} is below 19044.6093; checkpoint KB5062554 must install and reboot first." -f $Stage, $msu.Kb, $cv.UBR)
                } else { $kept += $msu }
            }
            $msus = @($kept)
        }
    }
    if ($msus.Count -eq 0) {
        Write-Log ("[{0}] SKIP: no matching .msu found (or SHA1 mismatch) in {1}:\updates\. Update skipped." -f $Stage, $drive)
        return "NEXT"
    }
    $installedAny = $false
    foreach ($msu in $msus) {
        $kbName = ("KB{0}" -f $msu.Kb)
        Write-Log ("[{0}] Installing {1} (this can take several minutes)..." -f $Stage, $kbName)
        $r = Invoke-JobTimed -Script {
            param([string]$Msu)
            $o = wusa.exe "$Msu" /quiet /norestart 2>&1 | Out-String
            $code = $LASTEXITCODE
            [PSCustomObject]@{ TimedOut = $false; ExitCode = $code; Output = $o; Success = ($code -eq 0) }
        } -ArgumentList @($msu.Path) -TimeoutSec 7200 -Name ("wusa {0}" -f $kbName)
        if ($r.TimedOut) {
            Write-Log ("[{0}] TIMEOUT installing {1}; rebooting anyway (it may still have installed)." -f $Stage, $kbName)
            $installedAny = $true
        } elseif ($r.Success) {
            Write-Log ("[{0}] {1} installed." -f $Stage, $kbName)
            $installedAny = $true
        } elseif ($r.ExitCode -in $RebootExitCodes) {
            Write-Log ("[{0}] {1} installed, but wusa returned exit code {2} (reboot required)." -f $Stage, $kbName, $r.ExitCode)
            $installedAny = $true
        } else {
            Write-Log ("[{0}] WARNING: wusa returned exit code {1} for {2}. Continuing (the update may already be installed or not applicable)." -f $Stage, $r.ExitCode, $kbName)
        }
    }
    if ($installedAny) {
        Write-Log ("[{0}] Rebooting to apply the update..." -f $Stage)
        return "REBOOT"
    }
    Write-Log ("[{0}] Nothing installed; no reboot for this stage." -f $Stage)
    return "NEXT"
}


function Invoke-CheckpointVerifyStage {
    param([bool]$Final)
    # Section 93: wusa exit 3010 is not proof the checkpoint
    # landed. 2026-12-28: KB5062554 returned 3010, rebooted, build
    # stayed 19044.1288, UPD2/UPD3 skipped, edition conversion
    # failed silently. Verify UBR after the reboot; reinstall the
    # checkpoint once; if still below target, mark the failure so
    # DONE reports it instead of pretending success. Manual rerun
    # of the same .msu took about an hour, hence the 7200s wusa
    # timeout in Invoke-UpdateStage.
    $cv = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
    if ($null -eq $cv -or [string]$cv.CurrentBuild -ne "19044") {
        Write-Log "[UPD1V] Not Win10 build 19044; checkpoint verify skipped."
        return "NEXT"
    }
    if ([int]$cv.UBR -ge 6093) {
        Write-Log ("[UPD1V] Checkpoint verified: build 19044.{0} >= 19044.6093." -f $cv.UBR)
        # Section 99: a retry that landed must clear any stale
        # failure marker, or DONE reports a failure that recovered.
        try { Remove-Item (Join-Path $StateDir "upd-failed.marker") -Force -ErrorAction SilentlyContinue } catch { }
        return "NEXT"
    }
    if ($Final) {
        Write-Log ("[UPD1V] FAILED: build still 19044.{0} after checkpoint reinstall; update NOT applied, IoT conversion will fail. Marking failure for DONE report." -f $cv.UBR)
        try { Set-Content -Path (Join-Path $StateDir "upd-failed.marker") -Value ("19044.{0}" -f $cv.UBR) -Encoding ascii -Force } catch { }
        return "NEXT"
    }
    Write-Log ("[UPD1V] WARNING: build 19044.{0} is below 19044.6093 after UPD1 reboot; checkpoint did not land. Reinstalling checkpoint once..." -f $cv.UBR)
    return (Invoke-UpdateStage -Stage "UPD1V" -CheckpointOnly $true)
}

function Get-ActivationStatusText {
    # Section 61: report whether Windows is activated.
    # LicenseStatus 1 = Licensed; 5 = Notification (not activated).
    try {
        $p = Get-CimInstance SoftwareLicensingProduct -ErrorAction Stop |
            Where-Object { $_.PartialProductKey -and $_.Name -like "Windows*" } |
            Select-Object -First 1
        if ($null -eq $p) { return "Activation: unknown (no Windows product found)" }
        if ([int]$p.LicenseStatus -eq 1) { return "Activation: Activated" }
        return ("Activation: NOT activated (LicenseStatus {0})" -f $p.LicenseStatus)
    } catch {
        return ("Activation: unknown ({0})" -f $_.Exception.Message)
    }
}

function Get-EditionText {
    # Section 73: DONE LINE reports the edition too, so a failed
    # IoT conversion is visible without opening the log.
    # Section 99: read EditionID from the registry. The old DISM
    # parse matched the English "Current Edition :" label only;
    # on zh-TW DISM prints a localized label, the regex missed,
    # edition came back "unknown" and DONE warned about a failed
    # conversion that had actually succeeded (2026-12-30 MBR
    # round: Converted to IoTEnterpriseS, DONE still warned).
    try {
        $cv = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction Stop
        if ($cv.EditionID) { return ("Edition: {0}" -f $cv.EditionID) }
        return "Edition: unknown (no EditionID in registry)"
    } catch {
        return ("Edition: unknown ({0})" -f $_.Exception.Message)
    }
}

function Invoke-EditionStage {
    # Section 58: zh-TW ISO is EnterpriseS; convert to
    # IoTEnterpriseS with the published GVLK (edition change only,
    # activation is separate). Best-effort, never blocks DONE.
    # Section 73: the Windows 10 IoT Enterprise LTSC 2021 key only
    # works on build 19044.2905 or newer (2023-05 cumulative update
    # or successor, per Microsoft). On the base 19044.1288 image
    # the conversion silently stays EnterpriseS, so log that
    # explicitly instead of a generic warning.
    try {
        $cv = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
        if ($null -ne $cv -and [string]$cv.CurrentBuild -eq "19044" -and [int]$cv.UBR -lt 2905) {
            Write-Log ("[EDITION] WARNING: build 19044.{0} is below 19044.2905; the Win10 IoT LTSC 2021 conversion key will not take effect until a cumulative update is installed and the machine rebooted. Conversion will be attempted anyway." -f $cv.UBR)
        }
        $cur = (& dism.exe /online /get-currentedition 2>&1 | Out-String)
        if ($cur -match "IoTEnterpriseS") {
            Write-Log "[EDITION] Already IoTEnterpriseS; nothing to do."
        } else {
            Write-Log "[EDITION] Converting EnterpriseS to IoTEnterpriseS (GVLK)..."
            # Section 93: GVLK differs per version. Win10 IoT
            # Enterprise LTSC 2021 = QPM6N-...; Win11 = KBN8V-...
            # The Win11 key on Win10 fails 0xC004E016.
            $gvlk = if ($null -ne $cv -and [string]$cv.CurrentBuild -eq "19044") { "QPM6N-7J2WJ-P88HH-P3YRH-YY74H" } else { "KBN8V-HFGQ4-MGXVD-347P6-PDQGT" }
            $o = & cscript.exe //nologo "$env:SystemRoot\System32\slmgr.vbs" /ipk $gvlk 2>&1 | Out-String
            Write-Log ("[EDITION] slmgr /ipk: {0}" -f ($o.Trim() -replace "\s+", " "))
            $after = (& dism.exe /online /get-currentedition 2>&1 | Out-String)
            if ($after -match "IoTEnterpriseS") { Write-Log "[EDITION] Converted to IoTEnterpriseS." }
            else { Write-Log "[EDITION] WARNING: edition is not IoTEnterpriseS after conversion." }
        }
        Write-Log ("[ACTIVATION] {0}" -f (Get-ActivationStatusText))
    } catch { Write-Log ("[EDITION] WARNING: conversion failed: {0}" -f $_.Exception.Message) }
}

function Invoke-DriverStage {
    # Section 99: install the full driver backup prepare exported
    # to DATA\drivers\ (DISM /export-driver). Cross-version
    # packages (Win11 backup into Win10) may fail; that is logged,
    # never blocks DONE. pnputil exit 3010 = installed, reboot
    # needed to finish; the UPD reboots that follow cover it.
    try {
        $drive0 = Get-DataDrive
        if ($null -eq $drive0) {
            Write-Log "[DRIVER] No REINSTALL-DATA partition; full driver install skipped."
        } else {
            $drvDir = ("{0}:\drivers" -f $drive0)
            $infs = @(Get-ChildItem $drvDir -Recurse -Filter "*.inf" -ErrorAction SilentlyContinue)
            if ($infs.Count -eq 0) {
                Write-Log ("[DRIVER] No driver packages in {0}; full driver install skipped." -f $drvDir)
            } else {
                Write-Log ("[DRIVER] Installing {0} driver packages from {1} (pnputil)..." -f $infs.Count, $drvDir)
                $o = & pnputil.exe /add-driver ("{0}\*.inf" -f $drvDir) /subdirs /install 2>&1 | Out-String
                $code = $LASTEXITCODE
                $added = ([regex]::Matches($o, "Driver package added successfully")).Count
                $failed = ([regex]::Matches($o, "Failed to add driver package")).Count
                Write-Log ("[DRIVER] pnputil exit {0}; added {1}, failed {2} (cross-version failures are expected and harmless)." -f $code, $added, $failed)
            }
        }
    } catch {
        Write-Log ("[DRIVER] WARNING: full driver install failed (continuing): {0}" -f $_.Exception.Message)
    }
    Write-Log "[DRIVER] Exporting the NIC driver in use to REINSTALL-DATA..."
    if (-not (Test-Path $BackupScriptPath)) {
        Write-Log ("[DRIVER] SKIP: {0} not found on this machine." -f $BackupScriptPath)
        return
    }
    $p = Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", $BackupScriptPath) -NoNewWindow -PassThru
    if (-not $p.WaitForExit(600000)) {
        Write-Log "[DRIVER] TIMEOUT after 10 minutes; stopping."
        try { $p.Kill() } catch { }
        $p.WaitForExit() | Out-Null
        return
    }
    Write-Log ("[DRIVER] backup-nic-driver.ps1 exited with code {0}." -f $p.ExitCode)
    $drive = Get-DataDrive
    if ($null -ne $drive) {
        $zip = ("{0}:\intel-nic-driver.zip" -f $drive)
        if (Test-Path $zip) {
            $size = (Get-Item $zip).Length
            Write-Log ("[DRIVER] Driver backup is on the DATA partition: {0} ({1} bytes)." -f $zip, $size)
        } else {
            Write-Log "[DRIVER] WARNING: no intel-nic-driver.zip on the DATA partition after the backup run."
        }
    } else {
        Write-Log "[DRIVER] No REINSTALL-DATA partition; the backup script falls back to GitHub upload (needs gh login)."
    }
}


# --- section 36: post-completion cleanup ---
# Phase A runs inside the DONE stage (SYSTEM): archive logs, delete
# Windows.old / $Windows.~BT / Intel and clear the install caches
# on the REINSTALL-DATA partition. Phase B is a separate script
# written to C:\Windows\Logs\first-boot\ and run by the
# FirstBootCleanup scheduled task at every logon; it does nothing
# until first-boot-logon.ps1 has written logon-done.marker (display
# language confirmed zh-TW), then removes the root scripts, the
# state directory and itself (the task). Splitting it this way
# keeps state.txt alive for the completion watcher and keeps the
# logon script alive for its RunOnce retries. Every step is
# best-effort: a cleanup failure is logged and never blocks DONE
# or the completion dialog. Markers make each phase run once.

function Save-LogArchive {
    try {
        if (-not (Test-Path $CleanupDir)) { New-Item -ItemType Directory -Force -Path $CleanupDir | Out-Null }
        # The logon script runs as the user and must be able to drop
        # logon-done.marker here; grant Users modify on this folder
        # only (it holds logs and markers, nothing sensitive).
        & icacls.exe $CleanupDir /grant "*S-1-5-32-545:(OI)(CI)M" /Q 2>&1 | Out-Null
        if (Test-Path $LogFile) { Copy-Item $LogFile (Join-Path $CleanupDir "first-boot.log") -Force }
        if (Test-Path $StateFile) { Copy-Item $StateFile (Join-Path $CleanupDir "state.txt") -Force }
        Write-Log ("[CLEANUP] Logs archived to {0}." -f $CleanupDir)
    } catch {
        Write-Log ("[CLEANUP] WARNING: could not archive logs: {0}" -f $_.Exception.Message)
    }
}

function Remove-ResidueTree {
    param([string]$Path)
    if (-not (Test-Path $Path)) {
        Write-Log ("[CLEANUP] {0} not present; nothing to delete." -f $Path)
        return
    }
    Write-Log ("[CLEANUP] Deleting {0} (this can take minutes for Windows.old)..." -f $Path)
    $started = Get-Date
    try {
        # Windows.old / $Windows.~BT are owned by TrustedInstaller;
        # plain Remove-Item fails on most files. Take ownership,
        # grant Administrators full control, mirror an empty folder
        # over the tree with robocopy (handles long paths; /XJ does
        # not follow junctions), then remove the empty root.
        & takeown.exe /F $Path /R /D Y 2>&1 | Out-Null
        Write-Log ("[CLEANUP] takeown {0} exit {1}." -f $Path, $LASTEXITCODE)
        & icacls.exe $Path /grant "*S-1-5-32-544:F" /T /C /Q 2>&1 | Out-Null
        Write-Log ("[CLEANUP] icacls {0} exit {1}." -f $Path, $LASTEXITCODE)
        $emptyDir = Join-Path $CleanupDir "empty"
        if (-not (Test-Path $emptyDir)) { New-Item -ItemType Directory -Force -Path $emptyDir | Out-Null }
        & robocopy.exe $emptyDir $Path /MIR /XJ /NFL /NDL /NJH /NJS /NP /R:1 /W:1 2>&1 | Out-Null
        $roboCode = $LASTEXITCODE
        Write-Log ("[CLEANUP] robocopy mirror {0} exit {1} (0-7 is success)." -f $Path, $roboCode)
        & cmd.exe /c ("rd /s /q `"{0}`"" -f $Path) 2>&1 | Out-Null
        if (Test-Path $Path) {
            Remove-Item $Path -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Log ("[CLEANUP] WARNING: deleting {0} raised: {1}" -f $Path, $_.Exception.Message)
    }
    $elapsed = [int]((Get-Date) - $started).TotalSeconds
    if (Test-Path $Path) {
        Write-Log ("[CLEANUP] WARNING: {0} still exists after {1}s; leaving it for manual deletion." -f $Path, $elapsed)
    } else {
        Write-Log ("[CLEANUP] Deleted {0} in {1}s." -f $Path, $elapsed)
    }
}

function Remove-DataResidue {
    # Section 36 (DATA part), narrowed by section 38: once DONE,
    # delete only the install residue on the REINSTALL-DATA
    # partition: the first-boot-automation log copy (the archive
    # in $CleanupDir is the keeper). The download caches (fod CABs,
    # updates .msu files, cache\windows.iso) are KEPT for the next
    # reinstall, which hash-verifies them before reuse and falls
    # back to downloading on any mismatch. Nothing else is touched:
    # in preserve mode the DATA partition may hold user data. The
    # drive letter is never assumed; Get-DataDrive finds the volume
    # by label. Best-effort: no DATA partition or a failed delete is
    # logged, never blocks.
    $drive = Get-DataDrive
    if ($null -eq $drive) {
        Write-Log "[CLEANUP] No REINSTALL-DATA partition; DATA cleanup skipped."
        return
    }
    Write-Log ("[CLEANUP] Keeping download caches on {0}: for the next reinstall (section 38): {1}, {2}, cache\windows.iso, cache\Microsoft-Activation-Script-chts.zip." -f $drive, $FodDirName, $UpdatesDirName)
    # Section 41: intel-nic-driver.zip is KEPT. trans.sh reads it
    # first on the next reinstall; deleting it forced the Intel
    # download path, whose hardcoded link had rotted (2026-12-16).
    $targets = @()
    # The DATA log copy only goes once the archive copy really
    # exists, so a failed archive never loses the only log.
    if (Test-Path (Join-Path $CleanupDir "first-boot.log")) {
        $targets += ("{0}:\first-boot-automation" -f $drive)
    } else {
        Write-Log "[CLEANUP] WARNING: no archived log in $CleanupDir; keeping the DATA log copy."
    }
    foreach ($target in $targets) {
        if (-not (Test-Path $target)) {
            Write-Log ("[CLEANUP] {0} not present; nothing to delete." -f $target)
            continue
        }
        try {
            Remove-Item $target -Recurse -Force -ErrorAction Stop
            Write-Log ("[CLEANUP] Deleted {0}." -f $target)
        } catch {
            Write-Log ("[CLEANUP] WARNING: could not delete {0}: {1}" -f $target, $_.Exception.Message)
        }
    }
}

function Invoke-CleanupPhaseA {
    $marker = Join-Path $CleanupDir "cleanup-phasea.marker"
    if (Test-Path $marker) {
        Write-Log "[CLEANUP] Phase A already ran (marker present); skipping."
        return
    }
    Save-LogArchive
    Remove-ResidueTree -Path "$env:SystemDrive\Windows.old"
    Remove-ResidueTree -Path "$env:SystemDrive\`$Windows.~BT"
    Remove-ResidueTree -Path "$env:SystemDrive\Intel"
    Remove-DataResidue
    try {
        Set-Content -Path $marker -Value (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Encoding ascii -Force
    } catch { }
    Save-LogArchive
}

function Register-CleanupTask {
    # Phase B script: runs as SYSTEM at every logon, exits quietly
    # until the logon script's success marker exists.
    $cleanup = @'
$CleanupDir = "$env:SystemDrive\Windows\Logs\first-boot"
$LogFile = Join-Path $CleanupDir "cleanup.log"
function Write-CleanupLog {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    try { Add-Content -Path $LogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
}
try {
    if (Test-Path (Join-Path $CleanupDir "cleanup.marker")) { exit 0 }
    if (-not (Test-Path (Join-Path $CleanupDir "logon-done.marker"))) { exit 0 }
    # Give the completion watcher (20s poll) time to see DONE in
    # state.txt before the state directory disappears.
    Start-Sleep -Seconds 60
    Write-CleanupLog "Phase B cleanup starting (logon script reported success)."
    $stateDir = "$env:SystemDrive\first-boot-automation"
    try {
        if (Test-Path (Join-Path $stateDir "first-boot.log")) {
            Copy-Item (Join-Path $stateDir "first-boot.log") (Join-Path $CleanupDir "first-boot.log") -Force
        }
        if (Test-Path (Join-Path $stateDir "state.txt")) {
            Copy-Item (Join-Path $stateDir "state.txt") (Join-Path $CleanupDir "state.txt") -Force
        }
        Get-ChildItem "$env:SystemDrive\Users\*\AppData\Local\Temp\first-boot-logon.log" -ErrorAction SilentlyContinue |
            ForEach-Object { Copy-Item $_.FullName (Join-Path $CleanupDir "first-boot-logon.log") -Force }
    } catch {
        Write-CleanupLog ("WARNING: final log archive failed: {0}" -f $_.Exception.Message)
    }
    $rootFiles = @(
        "backup-nic-driver.ps1",
        "create-user-account.conf",
        "create-user-account.pw",
        "first-boot-logon.ps1",
        "first-boot-progress.ps1",
        "first-boot-setup.ps1",
        "windows-first-boot.bat"
    )
    foreach ($name in $rootFiles) {
        $path = Join-Path $env:SystemDrive $name
        try {
            if (Test-Path $path) {
                Remove-Item $path -Force -ErrorAction Stop
                Write-CleanupLog ("Deleted {0}." -f $path)
            }
        } catch {
            Write-CleanupLog ("WARNING: could not delete {0}: {1}" -f $path, $_.Exception.Message)
        }
    }
    try {
        if (Test-Path $stateDir) {
            Remove-Item $stateDir -Recurse -Force -ErrorAction Stop
            Write-CleanupLog ("Deleted {0}." -f $stateDir)
        }
    } catch {
        Write-CleanupLog ("WARNING: could not delete {0}: {1}" -f $stateDir, $_.Exception.Message)
    }
    Set-Content -Path (Join-Path $CleanupDir "cleanup.marker") -Value (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Encoding ascii -Force
    & schtasks.exe /delete /tn "FirstBootCleanup" /f 2>&1 | Out-Null
    & schtasks.exe /delete /tn "FirstBootAutomation" /f 2>&1 | Out-Null
    Write-CleanupLog "Phase B cleanup finished; scheduled tasks removed. Logs stay in this folder."
} catch {
    Write-CleanupLog ("FAILED: {0}" -f $_.Exception.Message)
}
'@
    try {
        if (-not (Test-Path $CleanupDir)) { New-Item -ItemType Directory -Force -Path $CleanupDir | Out-Null }
        Set-Content -Path $CleanupScriptPath -Value $cleanup -Encoding ascii -Force -ErrorAction Stop
        $action = "powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $CleanupScriptPath"
        $r = & schtasks.exe /create /tn $CleanupTaskName /tr $action /sc onlogon /ru SYSTEM /rl HIGHEST /f 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) {
            Write-Log ("[CLEANUP] Registered scheduled task '{0}' (SYSTEM, at logon) for phase B." -f $CleanupTaskName)
        } else {
            Write-Log ("[CLEANUP] WARNING: could not register '{0}': {1}" -f $CleanupTaskName, $r)
        }
    } catch {
        Write-Log ("[CLEANUP] WARNING: phase B setup failed: {0}" -f $_.Exception.Message)
    }
}

# --- section 39: MAS spare copy on D: ---
# prepare cached the Microsoft-Activation-Script-chts repo zip in
# DATA\cache\ (download-mas.ps1) because the prepare-time D:
# partition is deleted by trans.sh during the reinstall; only DATA
# survives. Here, in the DONE stage, extract it to
# D:\Microsoft-Activation-Script-chts\ so the tool is simply there
# when the install finishes. Best-effort throughout: no cache, no
# usable D:, or a failed extract is logged and never blocks DONE.
# The cached zip stays in DATA (section 36/38 cleanup keeps it), so
# the next reinstall can place it again even if prepare could not
# download a fresh copy.

# --- section 45: LINE completion notification ---
# Unattended reinstalls have no screen to watch, so at DONE push a
# LINE message. Credentials live only in DATA\line-notify.json
# ({"token":"...","userId":"U..."}), created by the user on the
# DATA partition; never in the repo or kit. No config = skip.
# Best-effort: any failure is logged and never blocks DONE.
function Send-LineNotify {
    param([string]$Text)
    $drive = Get-DataDrive
    if ($null -eq $drive) { return $false }
    $cfgPath = ("{0}:\line-notify.json" -f $drive)
    if (-not (Test-Path $cfgPath)) {
        Write-Log "[LINE] No line-notify.json on DATA; notification skipped."
        return $false
    }
    try {
        $cfg = Get-Content $cfgPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ([string]::IsNullOrEmpty($cfg.token) -or [string]::IsNullOrEmpty($cfg.userId)) {
            Write-Log "[LINE] line-notify.json missing token/userId; skipped."
            return $false
        }
        $text = $Text
        $body = @{ to = $cfg.userId; messages = @(@{ type = "text"; text = $text }) } | ConvertTo-Json -Depth 4
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $null = Invoke-RestMethod -Uri "https://api.line.me/v2/bot/message/push" -Method Post -Headers @{ Authorization = ("Bearer {0}" -f $cfg.token) } -ContentType "application/json" -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 30 -ErrorAction Stop
        Write-Log "[LINE] Notification sent."
        return $true
    } catch {
        Write-Log ("[LINE] WARNING: notification failed: {0}" -f $_.Exception.Message)
        return $false
    }
}

# Section 56: the early (WinPE-done) notification must only be marked
# sent after LINE actually accepts it. At first-boot start the network
# or the DATA drive letter may not be ready yet; section 55 wrote the
# marker even when the send failed, so the one early message was lost
# for the whole round. Retry at every stage boundary until it sends.
function Invoke-EarlyLineNotify {
    $earlyMarker = Join-Path $StateDir "line-early-notify.marker"
    if (Test-Path $earlyMarker) { return }
    $sent = $false
    try { $sent = Send-LineNotify -Text ("Reinstall: WinPE done, {0} first-boot started ({1}). Please RDP log in once as Administrator." -f $env:COMPUTERNAME, (Get-Date -Format "yyyy-MM-dd HH:mm")) } catch { Write-Log ("[LINE] WARNING: early notify failed: {0}" -f $_.Exception.Message) }
    if ($sent) {
        try { Set-Content -Path $earlyMarker -Value (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Encoding ascii -Force } catch { }
    } else {
        Write-Log "[LINE] Early notification not sent yet; will retry at the next stage."
    }
}

function Resolve-DriveLetterD {
    # Section 104: D: must end up as MYDATA on the OS disk. After
    # prepare deletes the old MYDATA/DATA on the OS disk, Windows
    # can hand D: to a partition on ANOTHER disk (real machine
    # 2026-12-30: second disk was E:, became D:). Move such a
    # partition to the next free letter (E..Z, skipping letters in
    # use incl. DATA's current letter). Letter only; data on the
    # other disk is never touched. Returns $true when D: is free
    # or already MYDATA on the OS disk.
    param([int]$SysDisk)
    $dVol = Get-Volume -DriveLetter D -ErrorAction SilentlyContinue
    if ($null -eq $dVol) { return $true }
    $dPart = Get-Partition -DriveLetter D -ErrorAction SilentlyContinue
    if (($null -ne $dPart) -and ($dPart.DiskNumber -eq $SysDisk) -and ($dVol.FileSystemLabel -eq "MYDATA")) {
        Write-Log "[DONE] Section 104: D: is already MYDATA on the OS disk."
        return $true
    }
    $used = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
    $newLetter = $null
    foreach ($cand in @("E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z")) {
        if ($used -notcontains $cand) { $newLetter = $cand; break }
    }
    if ($null -eq $newLetter) {
        Write-Log "[DONE] WARNING: Section 104: D: is taken and no free letter E-Z to move it to; MYDATA may fail."
        return $false
    }
    $where = if ($null -ne $dPart) { "disk {0} partition {1}" -f $dPart.DiskNumber, $dPart.PartitionNumber } else { "unknown disk" }
    Set-Partition -DriveLetter D -NewDriveLetter $newLetter -ErrorAction Stop
    Write-Log ("[DONE] Section 104: D: was '{0}' on {1} (not MYDATA on OS disk {2}); moved letter D: -> {3}: (letter only, data untouched) so MYDATA can take D:." -f $dVol.FileSystemLabel, $where, $SysDisk, $newLetter)
    return $true
}

function Install-MasSpareCopy {
    # Section 89: run AFTER D: MYDATA is created. Before that, D: is
    # the installer partition or DATA itself, so earlier sections
    # either placed the copy on DATA (hidden afterwards, section
    # 76) or on C:. DATA is already hidden at this point, so give
    # it a temporary letter to read the cached zip, then remove
    # the letter again. Best-effort: log and never block DONE.
    # The MAS tool itself is never executed here.
    $target = Get-Volume -DriveLetter D -ErrorAction SilentlyContinue
    if ($null -eq $target) {
        Write-Log "[MAS] No D: volume (MYDATA not created); spare copy skipped."
        return
    }
    if ($target.FileSystemLabel -ne "MYDATA") {
        Write-Log ("[MAS] WARNING: D: label is '{0}', not MYDATA (section 104); spare copy skipped." -f $target.FileSystemLabel)
        return
    }
    if (("D:") -eq $env:SystemDrive) {
        Write-Log "[MAS] WARNING: D: is the system drive; spare copy skipped."
        return
    }
    if ($target.SizeRemaining -lt 50MB) {
        Write-Log ("[MAS] WARNING: D: has only {0} bytes free; spare copy skipped." -f $target.SizeRemaining)
        return
    }
    $dataVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $dataVol) {
        Write-Log "[MAS] No REINSTALL-DATA partition; spare copy skipped."
        return
    }
    $tempLetter = $null
    $dataPart = $null
    try {
        if ($null -ne $dataVol.DriveLetter) {
            $zipPath = ("{0}:\cache\Microsoft-Activation-Script-chts.zip" -f $dataVol.DriveLetter)
        } else {
            $used = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
            foreach ($cand in @("X","Y","Z","W","V","U","T","S","R","Q","P","O","N","M","L","K","J","I","H","G","F","E")) {
                if ($used -notcontains $cand) { $tempLetter = $cand; break }
            }
            if ($null -eq $tempLetter) { throw "no free drive letter for DATA" }
            $dataPart = Get-Partition -Volume $dataVol -ErrorAction Stop
            Add-PartitionAccessPath -InputObject $dataPart -AccessPath ("{0}:\" -f $tempLetter) -ErrorAction Stop
            $zipPath = ("{0}:\cache\Microsoft-Activation-Script-chts.zip" -f $tempLetter)
        }
        if (-not (Test-Path $zipPath)) {
            Write-Log ("[MAS] No cached zip at {0}; spare copy skipped." -f $zipPath)
            return
        }
        $destDir = "D:\Microsoft-Activation-Script-chts"
        $stageDir = "C:\.mas-staging"
        try {
            if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force -ErrorAction Stop }
            New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
            Expand-Archive -Path $zipPath -DestinationPath $stageDir -Force -ErrorAction Stop
            $inner = Get-ChildItem $stageDir -Directory | Select-Object -First 1
            if ($null -eq $inner) { throw "extracted zip has no top-level folder" }
            $marker = Join-Path $inner.FullName "MAS\All-In-One-Version-KL\MAS_AIO.cmd"
            if (-not (Test-Path $marker)) { throw "extracted zip is missing MAS_AIO.cmd (Defender may have removed it)" }
            if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force -ErrorAction Stop }
            Move-Item $inner.FullName $destDir -ErrorAction Stop
            Remove-Item $stageDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log ("[MAS] Spare copy placed at {0} (MAS_AIO.cmd verified)." -f $destDir)
        } catch {
            Write-Log ("[MAS] WARNING: placing the spare copy failed: {0}" -f $_.Exception.Message)
            try { if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force -ErrorAction SilentlyContinue } } catch { }
        }
    } catch {
        Write-Log ("[MAS] WARNING: spare copy step failed: {0}" -f $_.Exception.Message)
    } finally {
        if (($null -ne $tempLetter) -and ($null -ne $dataPart)) {
            try {
                Remove-PartitionAccessPath -InputObject $dataPart -AccessPath ("{0}:\" -f $tempLetter) -ErrorAction Stop
                Write-Log ("[MAS] Temporary DATA letter {0}: removed (hidden again)." -f $tempLetter)
            } catch {
                Write-Log ("[MAS] WARNING: could not remove temporary DATA letter {0}: {1}" -f $tempLetter, $_.Exception.Message)
            }
        }
    }
}
function Install-DControlCopy {
    # Section 102: user-supplied dControl.zip cached in DATA\cache\
    # by prepare (download-mas.ps1). Place it at D:\dControl\ after
    # MYDATA exists, same rules as MAS: best-effort, log only,
    # never executed here.
    $target = Get-Volume -DriveLetter D -ErrorAction SilentlyContinue
    if ($null -eq $target) { Write-Log "[dControl] No D: volume; spare copy skipped."; return }
    if ($target.FileSystemLabel -ne "MYDATA") { Write-Log ("[dControl] WARNING: D: label is '{0}', not MYDATA (section 104); spare copy skipped." -f $target.FileSystemLabel); return }
    if (("D:\") -eq $env:SystemDrive) { Write-Log "[dControl] WARNING: D: is the system drive; spare copy skipped."; return }
    if ($target.SizeRemaining -lt 50MB) { Write-Log ("[dControl] WARNING: D: has only {0} bytes free; spare copy skipped." -f $target.SizeRemaining); return }
    $dataVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $dataVol) { Write-Log "[dControl] No REINSTALL-DATA partition; spare copy skipped."; return }
    $tempLetter = $null
    $dataPart = $null
    try {
        if ($null -ne $dataVol.DriveLetter) {
            $zipPath = ("{0}:\cache\dControl.zip" -f $dataVol.DriveLetter)
        } else {
            $used = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
            foreach ($cand in @("X","Y","Z","W","V","U","T","S","R","Q","P","O","N","M","L","K","J","I","H","G","F","E")) {
                if ($used -notcontains $cand) { $tempLetter = $cand; break }
            }
            if ($null -eq $tempLetter) { throw "no free drive letter for DATA" }
            $dataPart = Get-Partition -Volume $dataVol -ErrorAction Stop
            Add-PartitionAccessPath -InputObject $dataPart -AccessPath ("{0}:\" -f $tempLetter) -ErrorAction Stop
            $zipPath = ("{0}:\cache\dControl.zip" -f $tempLetter)
        }
        if (-not (Test-Path $zipPath)) {
            Write-Log ("[dControl] No cached zip at {0}; spare copy skipped." -f $zipPath)
            return
        }
        $destDir = "D:\dControl"
        $stageDir = "C:\.dcontrol-staging"
        try {
            if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force -ErrorAction Stop }
            New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
            Expand-Archive -Path $zipPath -DestinationPath $stageDir -Force -ErrorAction Stop
            if (-not (Test-Path (Join-Path $stageDir "dControl.exe"))) { throw "extracted zip is missing dControl.exe (Defender may have removed it)" }
            if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force -ErrorAction Stop }
            Move-Item $stageDir $destDir -ErrorAction Stop
            Write-Log ("[dControl] Spare copy placed at {0} (dControl.exe verified)." -f $destDir)
        } catch {
            Write-Log ("[dControl] WARNING: placing the spare copy failed: {0}" -f $_.Exception.Message)
            try { if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force -ErrorAction SilentlyContinue } } catch { }
        }
    } catch {
        Write-Log ("[dControl] WARNING: spare copy step failed: {0}" -f $_.Exception.Message)
    } finally {
        if (($null -ne $tempLetter) -and ($null -ne $dataPart)) {
            try {
                Remove-PartitionAccessPath -InputObject $dataPart -AccessPath ("{0}:\" -f $tempLetter) -ErrorAction Stop
                Write-Log ("[dControl] Temporary DATA letter {0}: removed (hidden again)." -f $tempLetter)
            } catch {
                Write-Log ("[dControl] WARNING: could not remove temporary DATA letter {0}: {1}" -f $tempLetter, $_.Exception.Message)
            }
        }
    }
}
function Install-CloseRdpScript {
    # Section 90: after D: MYDATA exists, drop close-rdp-3389.bat
    # on D: for the user to run himself when he no longer needs
    # RDP. Never executed here: RDP is required during install
    # (Administrator, then user first logon), so closing 3389 is
    # the user's own final step. Best-effort: log, never block DONE.
    $target = Get-Volume -DriveLetter D -ErrorAction SilentlyContinue
    if ($null -eq $target) {
        Write-Log "[RDP] No D: volume (MYDATA not created); close-rdp script skipped."
        return
    }
    if ($target.FileSystemLabel -ne "MYDATA") {
        Write-Log ("[RDP] WARNING: D: label is '{0}', not MYDATA (section 104); close-rdp script skipped." -f $target.FileSystemLabel)
        return
    }
    if (("D:") -eq $env:SystemDrive) {
        Write-Log "[RDP] WARNING: D: is the system drive; close-rdp script skipped."
        return
    }
    $batLines = @(
        "@echo off"
        "chcp 65001 >nul"
        "net session >nul 2>&1"
        "if %errorlevel% neq 0 ("
        "  echo Please right-click and Run as administrator."
        "  pause"
        "  exit /b 1"
        ")"
        "reg add `"HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server`" /v fDenyTSConnections /t REG_DWORD /d 1 /f"
        "netsh advfirewall firewall set rule group=`"Remote Desktop`" new enable=No"
        "sc stop TermService"
        "sc config TermService start=disabled"
        "echo."
        "echo RDP 3389 closed. Remote Desktop disabled."
        "pause"
    )
    try {
        $batPath = "D:\close-rdp-3389.bat"
        Set-Content -Path $batPath -Value ($batLines -join "`r`n") -Encoding ascii -Force -ErrorAction Stop
        if (Test-Path $batPath) {
            Write-Log ("[RDP] Close-RDP script placed at {0} (not executed)." -f $batPath)
        } else {
            Write-Log "[RDP] WARNING: close-rdp script write reported success but file is missing."
        }
    } catch {
        Write-Log ("[RDP] WARNING: placing close-rdp script failed: {0}" -f $_.Exception.Message)
    }
}

function Invoke-DoneStage {
    Write-Log "[DONE] First-boot automation finished."
    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        Write-Log ("Removed scheduled task '{0}'." -f $TaskName)
    } catch {
        & schtasks.exe /delete /tn $TaskName /f 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Log ("Removed scheduled task '{0}' (via schtasks)." -f $TaskName) }
        else { Write-Log ("WARNING: could not remove scheduled task '{0}'." -f $TaskName) }
    }
    $drive = Get-DataDrive
    if ($null -ne $drive) {
        $destDir = ("{0}:\first-boot-automation" -f $drive)
        try {
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
            Copy-Item $LogFile (Join-Path $destDir "first-boot.log") -Force
            Write-Log ("Copied the log to {0}." -f $destDir)
        } catch {
            Write-Log ("WARNING: could not copy the log to DATA: {0}" -f $_.Exception.Message)
        }
    }
    $activationText = Get-ActivationStatusText
    Write-Log ("[ACTIVATION] {0}" -f $activationText)
    $editionText = Get-EditionText
    Write-Log ("[EDITION] {0}" -f $editionText)
    $updWarning = ""
    if ((Test-Path (Join-Path $StateDir "upd-failed.marker")) -or ($editionText -notmatch "IoTEnterpriseS")) {
        $updWarning = " WARNING: update not applied / not converted to IoTEnterpriseS; check first-boot log UPD1V/EDITION."
        Write-Log ("[DONE]{0}" -f $updWarning)
    }
    try { Send-LineNotify -Text ("Reinstall done: {0} first-boot DONE ({1}). {2}. {3}.{4} Please RDP log in once as user to finish setup." -f $env:COMPUTERNAME, (Get-Date -Format "yyyy-MM-dd HH:mm"), $editionText, $activationText, $updWarning) } catch { Write-Log ("[LINE] WARNING: notify step failed: {0}" -f $_.Exception.Message) }
    # Section 86: delete line-notify.json after the DONE message.
    # It holds the LINE token; leaving it on DATA risks misuse if
    # the disk/machine changes hands. Next reinstall asks again
    # during prepare step 4c.
    try {
        $lineDrive = Get-DataDrive
        if ($null -ne $lineDrive) {
            $lineCfg = ("{0}:\line-notify.json" -f $lineDrive)
            if (Test-Path $lineCfg) {
                Remove-Item $lineCfg -Force -ErrorAction Stop
                Write-Log "[DONE] line-notify.json deleted from DATA."
            }
        }
    } catch {
        Write-Log ("[DONE] WARNING: could not delete line-notify.json: {0}" -f $_.Exception.Message)
    }
    try { Invoke-CleanupPhaseA } catch { Write-Log ("[CLEANUP] WARNING: phase A failed: {0}" -f $_.Exception.Message) }
    try { Register-CleanupTask } catch { Write-Log ("[CLEANUP] WARNING: phase B registration failed: {0}" -f $_.Exception.Message) }
    # Section 76: hide REINSTALL-DATA (remove its drive letter)
    # so D: stays free for the user's own use. Scripts find DATA
    # by label; prepare assigns a letter again next reinstall.
    try {
        $hideDrive = Get-DataDrive
        if ($null -ne $hideDrive) {
            $hidePart = Get-Partition -DriveLetter $hideDrive -ErrorAction Stop
            Remove-PartitionAccessPath -InputObject $hidePart -AccessPath ("{0}:\" -f $hideDrive) -ErrorAction Stop
            Write-Log ("[DONE] REINSTALL-DATA drive letter {0}: removed (hidden)." -f $hideDrive)
        }
    } catch {
        Write-Log ("[DONE] WARNING: could not hide REINSTALL-DATA: {0}" -f $_.Exception.Message)
    }
    # Section 77/78: create D: MYDATA in the unallocated middle
    # space (between OS and the hidden 10 GB DATA). The installer
    # partition (label inst_*, usually D:) still sits between OS
    # and the middle space at DONE; delete it first or MYDATA
    # either fails on the taken D: letter or loses 5.3 GB to a
    # leftover installer partition. Contents are not preserved.
    try {
        $sysDisk = (Get-Partition -DriveLetter C -ErrorAction Stop).DiskNumber
        $instVol = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystemLabel -like "inst_*" } | Select-Object -First 1
        if ($null -ne $instVol) {
            $instPart = if ($null -ne $instVol.DriveLetter) { Get-Partition -DriveLetter $instVol.DriveLetter -ErrorAction Stop } else { Get-Partition -Volume $instVol -ErrorAction Stop }
            if (($instPart.DiskNumber -eq $sysDisk) -and ($instVol.FileSystemLabel -ne "REINSTALL-DATA")) {
                Remove-Partition -InputObject $instPart -Confirm:$false -ErrorAction Stop
                Write-Log ("[DONE] Installer partition {0} deleted before MYDATA creation." -f $instVol.FileSystemLabel)
            }
        }
        [void](Resolve-DriveLetterD -SysDisk $sysDisk)
        $diskObj = Get-Disk -Number $sysDisk -ErrorAction Stop
        $existingMy = Get-Volume -DriveLetter D -ErrorAction SilentlyContinue
        if (($null -ne $existingMy) -and ($existingMy.FileSystemLabel -eq "MYDATA")) {
            Write-Log "[DONE] D: MYDATA already exists; creation skipped."
        } elseif ($diskObj.LargestFreeExtent -gt 1GB) {
            $myPart = New-Partition -DiskNumber $sysDisk -UseMaximumSize -DriveLetter D -ErrorAction Stop
            $myPart | Format-Volume -FileSystem NTFS -NewFileSystemLabel "MYDATA" -Confirm:$false -Force -ErrorAction Stop | Out-Null
            Write-Log "[DONE] D: MYDATA created in the middle space."
            $verifyVol = Get-Volume -DriveLetter D -ErrorAction SilentlyContinue
            $verifyPart = Get-Partition -DriveLetter D -ErrorAction SilentlyContinue
            if (($null -ne $verifyVol) -and ($verifyVol.FileSystemLabel -eq "MYDATA") -and ($null -ne $verifyPart) -and ($verifyPart.DiskNumber -eq $sysDisk)) {
                Write-Log ("[DONE] Section 104 verified: D: MYDATA is on OS disk {0}." -f $sysDisk)
            } else {
                Write-Log "[DONE] WARNING: Section 104 verify failed: D: is not MYDATA on the OS disk."
            }
        } else {
            Write-Log "[DONE] No middle space for MYDATA; skipped."
        }
    } catch {
        Write-Log ("[DONE] WARNING: could not create D: MYDATA: {0}" -f $_.Exception.Message)
    }
    # Section 89: place the MAS spare copy on D: only now that
    # D: MYDATA exists (see Install-MasSpareCopy).
    try { Install-MasSpareCopy } catch { Write-Log ("[MAS] WARNING: spare copy step failed: {0}" -f $_.Exception.Message) }
    # Section 102: dControl spare copy on D:, same rules as MAS.
    try { Install-DControlCopy } catch { Write-Log ("[dControl] WARNING: spare copy step failed: {0}" -f $_.Exception.Message) }
    # Section 90: drop close-rdp-3389.bat on D: for the user to
    # run himself after setup (see Install-CloseRdpScript).
    try { Install-CloseRdpScript } catch { Write-Log ("[RDP] WARNING: close-rdp script step failed: {0}" -f $_.Exception.Message) }
    Write-Log "All first-boot stages are done. This script will not run again."
}

# --- main ---
if (-not (Test-Path $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }

$mutex = $null
$mutexAcquired = $false
try {
    $mutex = New-Object System.Threading.Mutex($false, "Global\FirstBootAutomation")
    try {
        $mutexAcquired = $mutex.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
        $mutexAcquired = $true
    } catch {
        $mutexAcquired = $false
    }
    if (-not $mutexAcquired) {
        Write-Host "Another first-boot-setup instance is running; exiting."
        exit 0
    }
    Write-Log "first-boot-setup.ps1 started."
    Initialize-FirstBoot
    $state = Get-State
    Write-Log ("Current state: {0} (attempt {1})." -f $state.Stage, $state.Attempts)
    # Section 55/56: notify as soon as the WinPE stage is over and
    # Windows first-boot starts, so the user can RDP in once as
    # Administrator and watch the install. Marker only after a
    # successful send; retried at each stage boundary below.
    Invoke-EarlyLineNotify
    while ($true) {
        $stage = $state.Stage
        if ($stage -ne "DONE") { Invoke-EarlyLineNotify }
        if ($stage -eq "DONE") {
            Invoke-DoneStage
            break
        }
        if ($state.Attempts -ge $MaxAttempts) {
            Write-Log ("Stage {0} was attempted {1} times; skipping it." -f $stage, $state.Attempts)
            $nextIndex = $Stages.IndexOf($stage) + 1
            $state = @{ Stage = $Stages[$nextIndex]; Attempts = 0 }
            Set-State -Stage $state.Stage -Attempts 0
            continue
        }
        Set-State -Stage $stage -Attempts ($state.Attempts + 1)
        $result = "NEXT"
        if ($stage -eq "LANG") { Invoke-LangStage }
        elseif ($stage -eq "FOD") { $result = Invoke-FodStage }
        elseif ($stage -eq "UPD1") { $result = Invoke-UpdateStage -Stage "UPD1" -CheckpointOnly $true }
        elseif ($stage -eq "UPD1V") { $result = Invoke-CheckpointVerifyStage -Final $false }
        elseif ($stage -eq "UPD1V2") { $result = Invoke-CheckpointVerifyStage -Final $true }
        elseif ($stage -eq "UPD2") { $result = Invoke-UpdateStage -Stage "UPD2" -CheckpointOnly $false }
        elseif ($stage -eq "UPD3") { $result = Invoke-UpdateStage -Stage "UPD3" -CheckpointOnly $false }
        elseif ($stage -eq "DRIVER") { Invoke-DriverStage }
        elseif ($stage -eq "EDITION") { Invoke-EditionStage }
        $nextIndex = $Stages.IndexOf($stage) + 1
        $nextStage = $Stages[$nextIndex]
        if ($result -eq "REBOOT") {
            # Attempts doubles as the per-stage reboot counter: a stage
            # that returns REBOOT is only re-run if its state was not
            # advanced, so each attempt that returns REBOOT is one
            # reboot for that stage. Cap it so a stage that keeps
            # asking for a reboot cannot loop forever. The state is
            # always written (to the next stage) BEFORE rebooting,
            # otherwise the same stage would run again after reboot.
            $rebootsThisStage = $state.Attempts + 1
            if ($rebootsThisStage -le $MaxRebootsPerStage) {
                Set-State -Stage $nextStage -Attempts 0
                Write-Log ("Rebooting in 60 seconds to continue with {0} (stage {1} requested a reboot; reboot {2} of {3} allowed for this stage)..." -f $nextStage, $stage, $rebootsThisStage, $MaxRebootsPerStage)
                & shutdown.exe /r /t 60 /c "First-boot automation: continuing after reboot."
                exit 0
            }
            Write-Log ("WARNING: Stage {0} has already requested a reboot {1} times (attempt {2}); the per-stage reboot cap ({3}) is reached. Not rebooting; continuing with {4} instead." -f $stage, $MaxRebootsPerStage, $rebootsThisStage, $MaxRebootsPerStage, $nextStage)
        }
        $state = @{ Stage = $nextStage; Attempts = 0 }
        Set-State -Stage $nextStage -Attempts 0
    }
} finally {
    if ($mutexAcquired -and ($null -ne $mutex)) {
        try { $mutex.ReleaseMutex() } catch { }
        $mutex.Dispose()
    }
}
