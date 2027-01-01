# first-boot-win7.ps1 (Section 87, Win7 independent branch)
# PowerShell 2.0 compatible on purpose: no Storage module, no
# Invoke-RestMethod, no ConvertFrom-Json, no Expand-Archive.
# Disk work goes through diskpart + WMI. Stages resume across
# reboots via a scheduled task, same pattern as first-boot-setup.ps1.
# Stages: TLS -> MUI -> DRIVER -> UPDATE -> DONE. Pure ASCII, CRLF.
# Section 113: LINE logon instruction splits by edition (Home
# Premium has no RDP host: physical screen only); DONE LINE is
# sent AFTER the disk stage (D: MYDATA / HEU / hide DATA) and
# reports its result; C:\create-user-account.pw is deleted by an
# on-logon cleanup task (Win7 has no first-boot-logon).
# Section 100: UPDATE installs the official Microsoft chain in
# DATA\win7\updates (to Jan 2020 KB4534310) one package per
# reboot-resume step; failures log and never block DONE.
# Section 99: DRIVER installs the full DATA\drivers backup with a
# per-INF timeout; cross-version failures are logged, never block.
# Section 107: PS2 has no Get-Content -Raw (that is PS3+); every
# whole-file read below uses [System.IO.File]::ReadAllText, or
# Get-State throws, the stage never advances, and the resume task
# reboot-loops in TLS forever (LINE reads die the same way).
$ErrorActionPreference = "Continue"
$TaskName = "FirstBootWin7"
$StateDir = "C:\first-boot-automation"
$StateFile = Join-Path $StateDir "win7-state.txt"
$LogFile = Join-Path $StateDir "first-boot-win7.log"
$Stages = @("TLS", "MUI", "DRIVER", "UPDATE", "DONE")
if (-not (Test-Path $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }

function Write-Log {
    param([string]$Text)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Text)
    Add-Content -Path $LogFile -Value $line -Encoding ascii
    Write-Host $line
}
function Get-State {
    if (-not (Test-Path $StateFile)) { return "TLS" }
    try {
        $raw = ([System.IO.File]::ReadAllText($StateFile)).Trim()
    } catch {
        Write-Log ("State file unreadable ({0}); starting at TLS." -f $_.Exception.Message)
        return "TLS"
    }
    if ($Stages -contains $raw) { return $raw }
    return "TLS"
}
function Set-State {
    param([string]$Stage)
    Set-Content -Path $StateFile -Value $Stage -Encoding ascii -Force
}
function Get-DataDrive {
    $v = Get-WmiObject Win32_Volume -Filter "Label='REINSTALL-DATA'" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -eq $v -or [string]::IsNullOrEmpty($v.DriveLetter)) { return $null }
    return $v.DriveLetter.TrimEnd(":")
}
function Get-EditionId {
    try {
        $v = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name EditionID -ErrorAction Stop).EditionID
        if (-not [string]::IsNullOrEmpty($v)) { return $v }
    } catch { }
    return "unknown"
}
function Get-LogonInstruction {
    # Section 113: Starter/HomeBasic/HomePremium cannot host RDP.
    param([string]$Account)
    $ed = Get-EditionId
    if (@("Starter","HomeBasic","HomePremium") -contains $ed) {
        return ("Please log in once as {0} on the physical screen (this edition has no RDP host) to finish setup." -f $Account)
    }
    return ("Please RDP log in once as {0} to finish setup." -f $Account)
}
function Register-PwCleanupTask {
    # Section 113: .pw must survive until first logon (LSA secret
    # re-store source on mainline; Win7 runs no first-boot-logon,
    # so nothing deleted it and the password file stayed forever).
    # Delete it at next logon, then delete this task.
    $pw = "$env:SystemDrive\create-user-account.pw"
    if (-not (Test-Path $pw)) { Write-Log "[DONE] No create-user-account.pw; cleanup task not needed."; return }
    $cmd = 'cmd /c del /f /q "C:\create-user-account.pw" & schtasks /delete /tn FirstBootWin7PwCleanup /f'
    & schtasks.exe /create /tn "FirstBootWin7PwCleanup" /tr $cmd /sc onlogon /ru SYSTEM /rl HIGHEST /f 2>&1 | Out-Null
    Write-Log ("[DONE] create-user-account.pw cleanup task registered for next logon (schtasks exit {0})." -f $LASTEXITCODE)
}
function Invoke-Diskpart {
    param([string[]]$Lines)
    $script = Join-Path $env:TEMP "win7-diskpart.txt"
    Set-Content -Path $script -Value $Lines -Encoding ascii -Force
    $out = & diskpart.exe /s $script 2>&1 | Out-String
    Write-Log ("diskpart: " + ($out -replace "\s+", " ").Trim())
    return $out
}
function Send-LineNotify {
    param([string]$Text)
    $drive = Get-DataDrive
    if ($null -eq $drive) { Write-Log "[LINE] No DATA drive; skipped."; return $false }
    $cfgPath = ("{0}:\line-notify.json" -f $drive)
    if (-not (Test-Path $cfgPath)) { Write-Log "[LINE] No line-notify.json; skipped."; return $false }
    try {
        $raw = [System.IO.File]::ReadAllText($cfgPath)
    } catch {
        Write-Log ("[LINE] line-notify.json unreadable: {0}" -f $_.Exception.Message)
        return $false
    }
    $token = $null; $userId = $null
    if ($raw -match '"token"\s*:\s*"([^"]+)"') { $token = $Matches[1] }
    if ($raw -match '"userId"\s*:\s*"([^"]+)"') { $userId = $Matches[1] }
    if ([string]::IsNullOrEmpty($token) -or [string]::IsNullOrEmpty($userId)) {
        Write-Log "[LINE] line-notify.json missing token/userId; skipped."; return $false
    }
    try {
        # TLS 1.2 enum value; PS2/.NET 3.5 has no named member.
        [Net.ServicePointManager]::SecurityProtocol = [Enum]::ToObject([Net.SecurityProtocolType], 3072)
        $esc = $Text.Replace("\", "\\").Replace('"', '\"')
        $body = '{"to":"' + $userId + '","messages":[{"type":"text","text":"' + $esc + '"}]}'
        $wc = New-Object Net.WebClient
        $wc.Headers.Add("Authorization", ("Bearer {0}" -f $token))
        $wc.Headers.Add("Content-Type", "application/json")
        $wc.Encoding = [Text.Encoding]::UTF8
        [void]$wc.UploadString("https://api.line.me/v2/bot/message/push", "POST", $body)
        Write-Log "[LINE] Sent."
        return $true
    } catch {
        Write-Log ("[LINE] WARNING: send failed: {0}" -f $_.Exception.Message)
        return $false
    }
}
function Register-ResumeTask {
    $cmd = 'powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\first-boot-win7.ps1"'
    & schtasks.exe /create /tn $TaskName /tr $cmd /sc onstart /ru SYSTEM /rl HIGHEST /f 2>&1 | Out-Null
    Write-Log ("Resume task registered (schtasks exit {0})." -f $LASTEXITCODE)
}
function Invoke-TlsStage {
    $drive = Get-DataDrive
    if ($null -ne $drive) {
        $msu = Get-ChildItem ("{0}:\win7" -f $drive) -Filter "windows6.1-kb3140245-*.msu" -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($null -ne $msu) {
            Write-Log ("[TLS] Installing {0}..." -f $msu.Name)
            $p = Start-Process wusa.exe -ArgumentList ('"{0}" /quiet /norestart' -f $msu.FullName) -Wait -PassThru
            Write-Log ("[TLS] wusa exit {0} (3010/0 ok, 2359302 already installed)." -f $p.ExitCode)
        } else { Write-Log "[TLS] WARNING: KB3140245 msu not in DATA win7 folder." }
    }
    # WinHTTP default protocols + Schannel + .NET strong crypto.
    foreach ($path in @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp",
        "HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Internet Settings\WinHttp")) {
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
        New-ItemProperty -Path $path -Name "DefaultSecureProtocols" -Value 0xA00 -PropertyType DWord -Force | Out-Null
    }
    foreach ($proto in @("TLS 1.1", "TLS 1.2")) {
        $path = ("HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\{0}\Client" -f $proto)
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
        New-ItemProperty -Path $path -Name "Enabled" -Value 1 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $path -Name "DisabledByDefault" -Value 0 -PropertyType DWord -Force | Out-Null
    }
    foreach ($path in @("HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319",
                        "HKLM:\SOFTWARE\Wow6432Node\Microsoft\.NETFramework\v4.0.30319")) {
        if (Test-Path $path) {
            New-ItemProperty -Path $path -Name "SchUseStrongCrypto" -Value 1 -PropertyType DWord -Force | Out-Null
        }
    }
    Write-Log "[TLS] Registry set; rebooting so KB3140245 takes effect."
    Set-State "MUI"
    Register-ResumeTask
    & shutdown.exe /r /t 5 /c "Win7 first-boot: TLS stage reboot" | Out-Null
    exit 0
}
function Invoke-MuiStage {
    # Early LINE now that TLS 1.2 is live (WinPE-done equivalent).
    $marker = Join-Path $StateDir "early-line-sent.txt"
    if (-not (Test-Path $marker)) {
        $sent = Send-LineNotify -Text ("Reinstall: Win7 first-boot started, {0} ({1}). {2}" -f $env:COMPUTERNAME, (Get-Date -Format "yyyy-MM-dd HH:mm"), (Get-LogonInstruction "Administrator"))
        if ($sent) { Set-Content -Path $marker -Value "sent" -Encoding ascii }
    }
    $drive = Get-DataDrive
    $lp = $null
    if ($null -ne $drive) {
        $lp = Get-ChildItem ("{0}:\win7" -f $drive) -Filter "lp-zh-TW-*.cab" -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    if ($null -eq $lp) {
        Write-Log "[MUI] No lp-zh-TW cab in DATA (non-Embedded zh-TW ISO); skipped."
        Set-State "DRIVER"; return
    }
    Write-Log ("[MUI] Installing {0} via DISM..." -f $lp.Name)
    $out = & dism.exe /Online /Add-Package /PackagePath:$($lp.FullName) /NoRestart 2>&1 | Out-String
    Write-Log ("[MUI] DISM exit {0}: {1}" -f $LASTEXITCODE, ($out -replace "\s+", " ").Trim())
    # System/UI locale to zh-TW for new users and the welcome screen.
    & control.exe "intl.cpl,,/f:`"C:\locale-zh-tw.xml`"" 2>&1 | Out-Null
    & bcdedit.exe /set "{current}" locale zh-TW 2>&1 | Out-Null
    Set-State "DRIVER"
    Register-ResumeTask
    Write-Log "[MUI] Rebooting to apply language pack."
    & shutdown.exe /r /t 5 /c "Win7 first-boot: MUI stage reboot" | Out-Null
    exit 0
}
function Invoke-DriverStage {
    $drive = Get-DataDrive
    if ($null -eq $drive) { Write-Log "[DRIVER] No DATA; skipped."; Set-State "UPDATE"; return }
    $roots = @()
    foreach ($d in @("drivers", "nic-driver", "driver-backup")) {
        $p = ("{0}:\{1}" -f $drive, $d)
        if (Test-Path $p) { $roots += $p }
    }
    $infs = @()
    foreach ($r in $roots) { $infs += @(Get-ChildItem $r -Recurse -Filter "*.inf" -ErrorAction SilentlyContinue) }
    Write-Log ("[DRIVER] {0} INF file(s) found in DATA backup." -f $infs.Count)
    # Section 99: drivers were exported from the previous OS, which
    # may be Win10; most Win10 packages cannot install on Win7 (INF
    # OS version, SHA256-only catalogs) and an unsigned package can
    # pop a driver-signing dialog that would hang an unattended run
    # forever. Run each pnputil with a 30 s timeout and kill it on
    # expiry; failures are counted and logged, never block DONE.
    $okCount = 0; $failCount = 0; $timeoutCount = 0
    foreach ($inf in $infs) {
        # Win7 pnputil: -i -a only; no /add-driver or /subdirs.
        $code = $null
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = "pnputil.exe"
            $psi.Arguments = ('-i -a "{0}"' -f $inf.FullName)
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $proc = [System.Diagnostics.Process]::Start($psi)
            if ($proc.WaitForExit(30000)) {
                $code = $proc.ExitCode
            } else {
                $timeoutCount++
                try { $proc.Kill() } catch { }
                Write-Log ("[DRIVER] pnputil {0} TIMED OUT after 30 s (signing dialog?); killed, skipped." -f $inf.Name)
                continue
            }
        } catch {
            Write-Log ("[DRIVER] pnputil {0} failed to run: {1}" -f $inf.Name, $_.Exception.Message)
            $failCount++
            continue
        }
        if ($code -eq 0) { $okCount++ } else { $failCount++ }
        Write-Log ("[DRIVER] pnputil {0} exit {1}." -f $inf.Name, $code)
    }
    Write-Log ("[DRIVER] Done: {0} installed/added, {1} failed (cross-version is normal), {2} timed out." -f $okCount, $failCount, $timeoutCount)
    Set-State "UPDATE"
}
function Invoke-UpdateStage {
    # Section 100: install DATA\win7\updates\*.msu in name order.
    # Progress marker lists finished packages; a 3010 (or any
    # success on the big rollups) reboots and resumes, so each
    # package lands on a clean servicing state. wusa exit codes:
    # 0 ok, 3010 reboot required, 2359302 already installed,
    # 2149842967 (0x80240017) not applicable. Failures are logged
    # and skipped; DONE is never blocked. Embedded Standard 7
    # takes the same packages; not-applicable ones just log.
    $drive = Get-DataDrive
    $resultFile = Join-Path $StateDir "update-result.txt"
    if ($null -eq $drive) {
        Write-Log "[UPDATE] No DATA; skipped."
        Set-Content -Path $resultFile -Value "skipped (no DATA)" -Encoding ascii -Force
        Set-State "DONE"; return
    }
    $updDir = ("{0}:\win7\updates" -f $drive)
    $pkgs = @()
    if (Test-Path $updDir) { $pkgs = @(Get-ChildItem $updDir -Filter "*.msu" | Sort-Object Name) }
    if ($pkgs.Count -eq 0) {
        Write-Log "[UPDATE] No update packages in DATA win7 updates; skipped."
        Set-Content -Path $resultFile -Value "skipped (no packages)" -Encoding ascii -Force
        Set-State "DONE"; return
    }
    $doneFile = Join-Path $StateDir "update-done.txt"
    $done = @()
    if (Test-Path $doneFile) { $done = @(Get-Content $doneFile | Where-Object { $_ -ne "" }) }
    $failFile = Join-Path $StateDir "update-failed.txt"
    foreach ($pkg in $pkgs) {
        if ($done -contains $pkg.Name) { continue }
        Write-Log ("[UPDATE] Installing {0}..." -f $pkg.Name)
        $code = $null
        try {
            $proc = Start-Process wusa.exe -ArgumentList ('"{0}" /quiet /norestart' -f $pkg.FullName) -Wait -PassThru
            $code = $proc.ExitCode
        } catch {
            Write-Log ("[UPDATE] {0} failed to run: {1}" -f $pkg.Name, $_.Exception.Message)
            Add-Content -Path $failFile -Value $pkg.Name -Encoding ascii
            Add-Content -Path $doneFile -Value $pkg.Name -Encoding ascii
            continue
        }
        Write-Log ("[UPDATE] {0} wusa exit {1}." -f $pkg.Name, $code)
        if ($code -ne 0 -and $code -ne 3010 -and $code -ne 2359302) {
            Add-Content -Path $failFile -Value ("{0} exit {1}" -f $pkg.Name, $code) -Encoding ascii
        }
        Add-Content -Path $doneFile -Value $pkg.Name -Encoding ascii
        $remaining = @($pkgs | Where-Object { ($done -notcontains $_.Name) -and ($_.Name -ne $pkg.Name) })
        if ($remaining.Count -gt 0) {
            Write-Log ("[UPDATE] Rebooting before next package ({0} left)." -f $remaining.Count)
            Set-State "UPDATE"
            Register-ResumeTask
            & shutdown.exe /r /t 5 /c "Win7 first-boot: update stage reboot" | Out-Null
            exit 0
        }
    }
    $failed = @()
    if (Test-Path $failFile) { $failed = @(Get-Content $failFile | Where-Object { $_ -ne "" }) }
    if ($failed.Count -eq 0) {
        $summary = ("updated to Jan 2020 rollup KB4534310 ({0} packages)" -f $pkgs.Count)
    } else {
        $summary = ("update chain finished with {0} failure(s): {1}" -f $failed.Count, ($failed -join "; "))
    }
    Write-Log ("[UPDATE] Done: {0}." -f $summary)
    Set-Content -Path $resultFile -Value $summary -Encoding ascii -Force
    Set-State "DONE"
}
function Resolve-DriveLetterD {
    # Section 104 (Win7): D: must end up as MYDATA on the OS disk.
    # After prepare deletes old MYDATA/DATA, Windows can hand D:
    # to a partition on ANOTHER disk (2026-12-30: second disk was
    # E:, became D:). Move it to the next free letter via diskpart
    # (Win7 has no Storage module / Set-Partition). Letter only;
    # data on the other disk is never touched.
    param([int]$DiskNum)
    $dVol = Get-WmiObject Win32_Volume -Filter "DriveLetter='D:'" -ErrorAction SilentlyContinue
    if ($null -eq $dVol) { return $true }
    $dPart = Get-WmiObject -Query "ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='D:'} WHERE AssocClass=Win32_LogicalDiskToPartition" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (($null -ne $dPart) -and ($dPart.DiskIndex -eq $DiskNum) -and ($dVol.Label -eq "MYDATA")) {
        Write-Log "[DONE] Section 104: D: is already MYDATA on the OS disk."
        return $true
    }
    $used = @(Get-WmiObject Win32_LogicalDisk -ErrorAction SilentlyContinue | ForEach-Object { $_.DeviceID.TrimEnd(":") })
    $newLetter = $null
    foreach ($cand in @("E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z")) {
        if ($used -notcontains $cand) { $newLetter = $cand; break }
    }
    if ($null -eq $newLetter) {
        Write-Log "[DONE] WARNING: Section 104: D: is taken and no free letter E-Z to move it to; MYDATA may fail."
        return $false
    }
    $where = if ($null -ne $dPart) { "disk {0} partition {1}" -f $dPart.DiskIndex, ($dPart.Index + 1) } else { "unknown disk" }
    [void](Invoke-Diskpart @("select volume D", "remove letter=D", ("assign letter={0}" -f $newLetter)))
    Write-Log ("[DONE] Section 104: D: was '{0}' on {1} (not MYDATA on OS disk {2}); moved letter D: -> {3}: via diskpart (letter only, data untouched) so MYDATA can take D:." -f $dVol.Label, $where, $DiskNum, $newLetter)
    return $true
}

function Install-HeuCopy {
    # Section 101 (Win7 only): extract the user-supplied
    # HEU_KMS_Activator.zip cached in DATA\cache\ to
    # D:\HEU_KMS_Activator\ after D: MYDATA exists and before
    # DATA is hidden. Never executed. Best-effort: log, never
    # block DONE. No Expand-Archive on Win7; Shell.Application
    # COM unzip (same as Install-MasSpareCopy).
    $drive = Get-DataDrive
    if ($null -eq $drive) { Write-Log "[HEU] No REINSTALL-DATA; skipped."; return "HEU: skipped (no DATA)" }
    $zip = ("{0}:\cache\HEU_KMS_Activator.zip" -f $drive)
    if (-not (Test-Path $zip)) { Write-Log "[HEU] No cached zip; skipped."; return "HEU: skipped (no cached zip)" }
    $dVol = Get-WmiObject Win32_Volume -Filter "DriveLetter='D:'" -ErrorAction SilentlyContinue
    if ($null -eq $dVol) { Write-Log "[HEU] No D: volume (MYDATA not created); skipped."; return "HEU: FAILED (no D: MYDATA)" }
    if ($dVol.Label -ne "MYDATA") { Write-Log ("[HEU] WARNING: D: label is '{0}', not MYDATA (section 104); skipped." -f $dVol.Label); return "HEU: FAILED (D: is not MYDATA)" }
    $dest = "D:\HEU_KMS_Activator"
    $stage = "C:\.heu-staging"
    try {
        if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        $shell = New-Object -ComObject Shell.Application
        $zipNs = $shell.NameSpace($zip)
        if ($null -eq $zipNs) { throw "zip could not be opened" }
        $destNs = $shell.NameSpace($stage)
        # Section 107: CopyHere is asynchronous; checking for the
        # exe immediately races the extraction. Poll until the exe
        # exists and the staged file sizes stop changing (max
        # about 120 s), then verify.
        $destNs.CopyHere($zipNs.Items(), 0x14)
        $exe = $null
        $lastSize = -1
        $stableChecks = 0
        for ($i = 0; $i -lt 60; $i++) {
            Start-Sleep -Seconds 2
            $exe = Get-ChildItem $stage -Filter "HEU_KMS_Activator*.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
            $files = @(Get-ChildItem $stage -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
            $size = 0
            foreach ($f in $files) { $size += $f.Length }
            if (($null -ne $exe) -and ($size -eq $lastSize) -and ($size -gt 0)) {
                $stableChecks++
                if ($stableChecks -ge 2) { break }
            } else {
                $stableChecks = 0
            }
            $lastSize = $size
        }
        if ($null -eq $exe) { throw "extracted zip has no HEU_KMS_Activator exe after waiting for CopyHere (Defender may have removed it)" }
        if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Get-ChildItem $stage -Force | ForEach-Object { Move-Item $_.FullName $dest -Force }
        Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
        Write-Log ("[HEU] Copy placed at {0} ({1} verified, not executed)." -f $dest, $exe.Name)
        return "HEU: placed at D:\HEU_KMS_Activator (not executed)"
    } catch {
        Write-Log ("[HEU] WARNING: {0}" -f $_.Exception.Message)
        try { if (Test-Path $stage) { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue } } catch { }
        return ("HEU: FAILED ({0})" -f $_.Exception.Message)
    }
}
function Invoke-DoneStage {
    # Section 113: disk stage FIRST, DONE LINE after it. The old
    # order sent DONE before D: MYDATA / HEU / hide DATA, so a
    # disk-stage failure was never reported. LINE still goes out
    # before line-notify.json is deleted and DATA is hidden.
    Write-Log "[DONE] Win7 first-boot automation finished."
    & schtasks.exe /delete /tn $TaskName /f 2>&1 | Out-Null
    Register-PwCleanupTask
    $diskResult = "D: MYDATA unknown"
    $heuResult = "HEU: not attempted"
    try {
        $cPart = Get-WmiObject -Query "ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='C:'} WHERE AssocClass=Win32_LogicalDiskToPartition" |
            Select-Object -First 1
        $diskNum = $cPart.DiskIndex
        $inst = Get-WmiObject Win32_Volume -Filter "Label LIKE 'inst_%'" -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($null -ne $inst -and -not [string]::IsNullOrEmpty($inst.DriveLetter)) {
            $instPart = Get-WmiObject -Query ("ASSOCIATORS OF {{Win32_LogicalDisk.DeviceID='{0}'}} WHERE AssocClass=Win32_LogicalDiskToPartition" -f $inst.DriveLetter) |
                Select-Object -First 1
            if ($null -ne $instPart -and $instPart.DiskIndex -eq $diskNum) {
                [void](Invoke-Diskpart @(
                    ("select disk {0}" -f $diskNum),
                    ("select partition {0}" -f ($instPart.Index + 1)),
                    "delete partition override"))
                Write-Log "[DONE] Installer partition deleted."
            }
        }
        [void](Resolve-DriveLetterD -DiskNum $diskNum)
        $dVol = Get-WmiObject Win32_Volume -Filter "DriveLetter='D:'" -ErrorAction SilentlyContinue
        if (($null -ne $dVol) -and ($dVol.Label -eq "MYDATA")) {
            Write-Log "[DONE] D: MYDATA already exists; creation skipped."
            $diskResult = "D: MYDATA ok (already existed)"
        } elseif ($null -eq $dVol) {
            [void](Invoke-Diskpart @(
                ("select disk {0}" -f $diskNum),
                "create partition primary",
                "format quick fs=ntfs label=MYDATA",
                "assign letter=D"))
            Write-Log "[DONE] D: MYDATA creation attempted via diskpart."
            $verifyVol = Get-WmiObject Win32_Volume -Filter "DriveLetter='D:'" -ErrorAction SilentlyContinue
            $verifyPart = Get-WmiObject -Query "ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='D:'} WHERE AssocClass=Win32_LogicalDiskToPartition" -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if (($null -ne $verifyVol) -and ($verifyVol.Label -eq "MYDATA") -and ($null -ne $verifyPart) -and ($verifyPart.DiskIndex -eq $diskNum)) {
                Write-Log ("[DONE] Section 104 verified: D: MYDATA is on OS disk {0}." -f $diskNum)
                $diskResult = "D: MYDATA ok (created, verified on OS disk)"
            } else {
                Write-Log "[DONE] WARNING: Section 104 verify failed: D: is not MYDATA on the OS disk."
                $diskResult = "D: MYDATA FAILED (verify failed, check disk layout)"
            }
        } else {
            $diskResult = ("D: MYDATA FAILED (D: label is '{0}')" -f $dVol.Label)
            Write-Log ("[DONE] WARNING: {0}" -f $diskResult)
        }
        # Section 101: HEU copy to D: while DATA still has a letter.
        try { $heuResult = Install-HeuCopy } catch { $heuResult = ("HEU: FAILED ({0})" -f $_.Exception.Message); Write-Log ("[HEU] WARNING: {0}" -f $_.Exception.Message) }
    } catch {
        Write-Log ("[DONE] WARNING: disk stage failed: {0}" -f $_.Exception.Message)
        $diskResult = ("disk stage FAILED ({0})" -f $_.Exception.Message)
    }
    $os = Get-WmiObject Win32_OperatingSystem
    $edition = $os.Caption
    $act = "Activation: unknown"
    try {
        $prod = Get-WmiObject SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" |
            Select-Object -First 1
        if ($null -ne $prod) {
            if ($prod.LicenseStatus -eq 1) { $act = "Activation: licensed" }
            else { $act = ("Activation: status {0}" -f $prod.LicenseStatus) }
        }
    } catch { }
    $updResult = "update: unknown"
    $updFile = Join-Path $StateDir "update-result.txt"
    if (Test-Path $updFile) {
        try { $updResult = ("update: {0}" -f ([System.IO.File]::ReadAllText($updFile)).Trim()) } catch { }
    }
    [void](Send-LineNotify -Text ("Reinstall done: {0} Win7 first-boot DONE ({1}). Edition: {2}. {3}. {4}. {5}. {6}. {7}" -f $env:COMPUTERNAME, (Get-Date -Format "yyyy-MM-dd HH:mm"), $edition, $act, $updResult, $diskResult, $heuResult, (Get-LogonInstruction "user")))
    # Section 86 rule: token file must not stay on DATA.
    $drive = Get-DataDrive
    if ($null -ne $drive) {
        try { Copy-Item $LogFile ("{0}:\first-boot-win7.log" -f $drive) -Force } catch { }
        $cfg = ("{0}:\line-notify.json" -f $drive)
        if (Test-Path $cfg) {
            Remove-Item $cfg -Force -ErrorAction SilentlyContinue
            Write-Log "[DONE] line-notify.json deleted from DATA."
        }
        [void](Invoke-Diskpart @(("select volume {0}" -f $drive), ("remove letter={0}" -f $drive)))
        Write-Log "[DONE] REINSTALL-DATA letter removed (hidden)."
    }
    Set-State "DONE"
}

$stage = Get-State
Write-Log ("Win7 first-boot stage: {0}" -f $stage)
switch ($stage) {
    "TLS"    { Invoke-TlsStage }
    "MUI"    { Invoke-MuiStage }
    "DRIVER" { Invoke-DriverStage; Invoke-UpdateStage; Invoke-DoneStage }
    "UPDATE" { Invoke-UpdateStage; Invoke-DoneStage }
    "DONE"   { Write-Log "Already DONE; nothing to do." }
}
