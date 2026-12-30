# first-boot-logon.ps1
# Re-asserts the Winlogon auto-logon registry values and re-stores
# the auto-logon password LSA secret (section 32: OOBE clears the
# registry values after first logon; section 37: the LSA secret
# stored at SetupComplete does not survive OOBE / first logon
# either, so it is re-stored here from C:\create-user-account.pw,
# which is then deleted; section 34 adds ForceAutoLogon so a manual
# sign-out no longer clears them), starts the completion-notification
# watcher (section 34: a dialog with a sign-out button once
# first-boot reaches DONE), sets the logging-on user's display language to
# zh-TW, sets the UI language override to zh-TW (section 35:
# the language list alone left Settings in English), sets region
# (Taiwan), time zone (Taipei) and culture (zh-TW), copies the
# international settings to the welcome
# screen and new users (section 33), turns off
# the 5 Start menu switches (Personalization > Start), sets the
# taskbar (Search icon only, Task view off, Widgets off, left
# aligned) and notification switches (notifications off, Do Not
# Disturb on, Auto Play notification off), and recreates the
# missing Windows PowerShell 5.1 Start menu shortcut.
# Runs once at first logon via the RunOnce entry created by
# first-boot-setup.ps1. Runs as the logging-on user (not SYSTEM):
# Set-WinUserLanguageList only affects the current user, so it
# cannot run in the SYSTEM first-boot script.
#
# If the zh-TW language pack is not installed yet, the script
# re-registers itself in RunOnce and exits, so it retries at the
# next logon (at most 5 attempts). The display language takes
# effect after the next sign-in.
#
# On success it also drops logon-done.marker in
# C:\Windows\Logs\first-boot\ (section 36), which releases the
# phase B cleanup task to remove the root scripts and state dir.
#
# Log: %TEMP%\first-boot-logon.log
# This script is UTF-8 with BOM and CRLF endings (the completion
# dialog text is Traditional Chinese).

param([switch]$AutoLogonOnly, [switch]$UnlockConsoleOnly)

$LogFile = Join-Path $env:TEMP "first-boot-logon.log"
if ($UnlockConsoleOnly) { $LogFile = "$env:SystemDrive\Windows\Logs\first-boot\unlock-console.log" }
$CountFile = Join-Path $env:TEMP "first-boot-logon.count"
$MaxAttempts = 5
$LogonDoneMarker = "$env:SystemDrive\Windows\Logs\first-boot\logon-done.marker"

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
}


# Section 36: tell the phase B cleanup task the logon script is
# done for good, so it may delete C:\first-boot-logon.ps1 and the
# other root residue at this logon. Only called on the success
# paths; if the language never sets, no marker and nothing is
# deleted, so a manual re-run stays possible.
function Write-LogonDoneMarker {
    try {
        $dir = Split-Path $LogonDoneMarker -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Set-Content -Path $LogonDoneMarker -Value (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Encoding ascii -Force -ErrorAction Stop
        Write-Log "Wrote logon-done marker for cleanup phase B."
    } catch {
        Write-Log ("WARNING: could not write logon-done marker: {0}" -f $_.Exception.Message)
    }
}

function Register-RunOnce {
    $cmd = "powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\first-boot-logon.ps1"
    & reg.exe add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" /v FirstBootLogon /t REG_SZ /d $cmd /f | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# Start menu switches (Personalization > Start), all off. These are
# HKCU values, so this must run as the logging-on user, not SYSTEM.
# Each value is a DWORD 0 (off). Verified against Winhance docs and
# ElevenForum: ShowRecentList / ShowFrequentList / ShowSuggestedFiles
# (HKCU\...\CurrentVersion\Start), Start_TrackDocs / Start_TrackProgs /
# Start_IrisRecommendations / Start_AccountNotifications
# (HKCU\...\Explorer\Advanced), SubscribedContent-338388Enabled
# (HKCU\...\ContentDeliveryManager). Start_TrackProgs and
# SubscribedContent-338388Enabled are the backends behind the
# "most used apps" and "suggestions in Start" toggles; setting them
# too makes sure the toggles stay off. Idempotent: safe to run on
# every logon attempt. A failed value is logged and skipped.
function Set-StartMenuSettings {
    $values = @(
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Start", "ShowRecentList", "Show recently added apps"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Start", "ShowFrequentList", "Show most used apps"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Start", "ShowSuggestedFiles", "Show suggested files in Start"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "Start_TrackDocs", "Show recently opened items in Start, Jump Lists, and File Explorer"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "Start_TrackProgs", "Track app launches (behind most used apps)"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "Start_IrisRecommendations", "Show recommendations for tips, shortcuts, new apps, and more"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "Start_AccountNotifications", "Show account-related notifications"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager", "SubscribedContent-338388Enabled", "Show suggestions occasionally in Start")
    )
    foreach ($v in $values) {
        try {
            if (-not (Test-Path $v[0])) { New-Item -Path $v[0] -Force | Out-Null }
            Set-ItemProperty -Path $v[0] -Name $v[1] -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-Log ("Start menu: {0} set to off." -f $v[2])
        } catch {
            Write-Log ("WARNING: could not turn off '{0}': {1}" -f $v[2], $_.Exception.Message)
        }
    }
}

# Taskbar and notification switches. These are HKCU values, so this
# must run as the logging-on user, not SYSTEM, same as the Start menu
# settings above. Idempotent: safe to run on every logon attempt.
# A failed value is logged and skipped.
# Registry sources (each value verified against at least two
# independent sources; see CHANGES.md section 21):
# - Search icon only: HKCU\...\CurrentVersion\Search,
#   SearchboxTaskbarMode: 0=Hidden, 1=Icon only, 2=Search box,
#   3=Icon and label (ElevenForum, PureInfoTech, geekrewind).
# - Task view off: HKCU\...\Explorer\Advanced, ShowTaskViewButton:
#   0=hide, 1=show (NinjaOne, geekrewind, MajorGeeks, askvg).
# - Widgets off: HKCU\...\Explorer\Advanced, TaskbarDa: 0=hide,
#   1=show. Hiding the button also removes Widgets notification
#   badges and announcements from the taskbar (Setup Foundry).
#   The Widgets board's own "Show announcements" toggle has no
#   registry backing (NinjaOne), so it is not set here.
# - Taskbar left: HKCU\...\Explorer\Advanced, TaskbarAl: 0=Left,
#   1=Center (PowerShell Gallery, geekrewind, BleepingComputer).
# - Notifications off: HKCU\...\PushNotifications, ToastEnabled:
#   0=off, 1=on (ElevenForum, PureInfoTech, Winaero).
# - Do Not Disturb on: HKCU\...\Notifications\Settings,
#   NOC_GLOBAL_SETTING_TOASTS_ENABLED: 0 turns toast banners off,
#   which is the Do Not Disturb effect (banners and sounds
#   suppressed, notifications still collected in Notification
#   Center); 1 turns them back on (dellenny, m3datarecovery,
#   WindowsDeveloperConfig README). Note the value is 0 to turn
#   Do Not Disturb ON, same as Notifications off above, but a
#   different key. The legacy QuietHours key is not used: it
#   governs automatic rules, not the main toggle.
# - Auto Play notification off: HKCU\...\Notifications\Settings\
#   Windows.SystemToast.AutoPlay, Enabled: 0=off (My Digital Life
#   forums lists the per-sender sub-keys; thewindowsclub confirms
#   the per-app Enabled DWORD mechanism). The sub-key is created
#   if it does not exist yet.
function Set-TaskbarAndNotificationSettings {
    $values = @(
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Search", "SearchboxTaskbarMode", 1, "Taskbar Search: icon only"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "ShowTaskViewButton", 0, "Taskbar Task view: off"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "TaskbarDa", 0, "Taskbar Widgets: off (also removes Widgets notification badges)"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "TaskbarAl", 0, "Taskbar alignment: left"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications", "ToastEnabled", 0, "Notifications: off"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings", "NOC_GLOBAL_SETTING_TOASTS_ENABLED", 0, "Do Not Disturb: on (toast banners off)"),
        @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\Windows.SystemToast.AutoPlay", "Enabled", 0, "Auto Play notification: off")
    )
    foreach ($v in $values) {
        try {
            if (-not (Test-Path $v[0])) { New-Item -Path $v[0] -Force | Out-Null }
            Set-ItemProperty -Path $v[0] -Name $v[1] -Value $v[2] -Type DWord -Force -ErrorAction Stop
            Write-Log ("Taskbar/notification: {0} set." -f $v[3])
        } catch {
            Write-Log ("WARNING: could not set '{0}': {1}" -f $v[3], $_.Exception.Message)
        }
    }
}

# Windows PowerShell 5.1 Start menu shortcut. A profile's Start
# menu can be missing "Windows PowerShell 5.1.lnk" (clicking it
# errors "Windows cannot find ...\Windows PowerShell 5.1.lnk"),
# even though powershell.exe itself runs fine from Win+R. Recreate
# the shortcut with WScript.Shell (do not copy one from elsewhere;
# it may not exist there). Section 97: this used to repair only
# $env:APPDATA (the logging-on user), so the Administrator profile
# kept the broken shortcut (seen live 2026-12-30 on the English
# round; the zh-TW rounds had the same gap). Repair the current
# profile plus user, Administrator and Default (when the profile
# folder exists), so every account this install creates is
# covered. Idempotent: skips a profile whose shortcut already
# exists, never overwrites. A failure on one profile is logged
# and does not block the others. WorkingDirectory is that
# profile's home folder, same as the stock shortcut.
function Repair-PowerShellShortcut {
    $profiles = @()
    if ($env:APPDATA -and $env:USERPROFILE) {
        $profiles += @{ Name = $env:USERNAME; AppData = $env:APPDATA; Home = $env:USERPROFILE }
    }
    foreach ($name in @("user", "Administrator", "Default")) {
        $homeDir = Join-Path $env:SystemDrive ("Users\" + $name)
        if (Test-Path $homeDir) {
            $profiles += @{ Name = $name; AppData = (Join-Path $homeDir "AppData\Roaming"); Home = $homeDir }
        }
    }
    $seen = @{}
    foreach ($prof in $profiles) {
        try {
            $folder = Join-Path $prof.AppData "Microsoft\Windows\Start Menu\Programs\Windows PowerShell"
            $lnk = Join-Path $folder "Windows PowerShell 5.1.lnk"
            $key = $lnk.ToLowerInvariant()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            if (Test-Path $lnk) {
                Write-Log ("PowerShell shortcut already exists for {0}; nothing to do." -f $prof.Name)
                continue
            }
            if (-not (Test-Path $folder)) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
            $target = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
            $shell = New-Object -ComObject WScript.Shell
            $sc = $shell.CreateShortcut($lnk)
            $sc.TargetPath = $target
            $sc.WorkingDirectory = $prof.Home
            $sc.Save()
            Write-Log ("PowerShell shortcut created for {0}." -f $prof.Name)
        } catch {
            Write-Log ("WARNING: could not create PowerShell shortcut for {0}: {1}" -f $prof.Name, $_.Exception.Message)
        }
    }
}

# Auto-logon (CHANGES.md sections 32 and 37). OOBE clears the
# Winlogon AutoLogon registry values after first logon, so the values
# create-user-account.ps1 set at SetupComplete do not survive.
# Section 32 assumed the LSA secret survives; the 2026-12-15 live
# run disproved that: registry values re-asserted by hand plus
# DevicePasswordLessBuildVersion 2->0 made Winlogon try auto-logon,
# and the sign-in screen said the password was incorrect, even
# though the secret had been stored and read back verified at
# SetupComplete and the same password created the account. Setting
# the password again through netplwiz fixed it. So the secret is
# re-stored here, at first logon (after OOBE), from
# C:\create-user-account.pw (base64, same value trans.sh put in the
# answer file; create-user-account.ps1 keeps it for this when its
# Phase B succeeded). The .pw file is deleted after a successful
# re-store; on failure it is kept for the next logon retry, and the
# section 36 cleanup task deletes it as a backstop. When the .pw
# file is missing (modify_os path), only the registry values are
# re-asserted, as before.
# Also re-asserted (section 37): DefaultDomainName (computer name,
# never set before) and DevicePasswordLessBuildVersion=0 (stock 2
# is Windows Hello passwordless enforcement; Winlogon then ignores
# AutoAdminLogon and resets it to 0 on reboot, with no failed-logon
# event -- seen live 2026-12-15).
# The account name comes from C:\create-user-account.conf (written
# by trans.sh), falling back to "user" when the file or the value
# is missing or invalid. Writing HKLM and storing an LSA secret
# need an administrator token: the RDP account is in Administrators
# and UAC is off (EnableLUA=0), so this normally succeeds; a failure
# is logged and skipped, never blocking the display-language work
# below. Idempotent: registry values that are already correct are
# left alone, but the secret re-store runs whenever the .pw file is
# present, even if the registry already looks right.

function Set-AutoLogonSecret {
    # Store the auto-logon password as an LSA secret named
    # "DefaultPassword" (the netplwiz / Sysinternals Autologon
    # method; CHANGES.md section 32). Winlogon reads the secret when
    # AutoAdminLogon=1 and no plaintext DefaultPassword registry value
    # exists. Returns 0 on success (stored and read back verified
    # inside the C# helper; the password never comes back into
    # PowerShell), a positive Win32 error code on API failure, or -1
    # when the read-back does not match or the helper cannot run.
    # LSA_UNICODE_STRING lengths are in bytes: Length excludes the
    # null terminator, MaximumLength includes it.
    param([string]$Password)
    if ([string]::IsNullOrEmpty($Password)) { return -1 }
    try {
        if (-not ("ReinstallLsaSecret" -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class ReinstallLsaSecret
{
    [StructLayout(LayoutKind.Sequential)]
    private struct LSA_UNICODE_STRING
    {
        public ushort Length;        // bytes, excluding null terminator
        public ushort MaximumLength; // bytes, including null terminator
        public IntPtr Buffer;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LSA_OBJECT_ATTRIBUTES
    {
        public int Length;
        public IntPtr RootDirectory;
        public IntPtr ObjectName;
        public uint Attributes;
        public IntPtr SecurityDescriptor;
        public IntPtr SecurityQualityOfService;
    }

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern uint LsaOpenPolicy(ref LSA_UNICODE_STRING SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, uint DesiredAccess, out IntPtr PolicyHandle);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern uint LsaStorePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, ref LSA_UNICODE_STRING PrivateData);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern uint LsaRetrievePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, out IntPtr PrivateData);

    [DllImport("advapi32.dll")]
    private static extern uint LsaFreeMemory(IntPtr Buffer);

    [DllImport("advapi32.dll")]
    private static extern uint LsaClose(IntPtr PolicyHandle);

    [DllImport("advapi32.dll")]
    private static extern uint LsaNtStatusToWinError(uint Status);

    private const uint POLICY_GET_PRIVATE_INFORMATION = 0x00000004;
    private const uint POLICY_CREATE_SECRET = 0x00000020;

    private static LSA_UNICODE_STRING InitString(string s)
    {
        LSA_UNICODE_STRING u = new LSA_UNICODE_STRING();
        u.Buffer = Marshal.StringToHGlobalUni(s);
        u.Length = (ushort)(s.Length * 2);
        u.MaximumLength = (ushort)((s.Length + 1) * 2);
        return u;
    }

    private static void FreeString(ref LSA_UNICODE_STRING u)
    {
        if (u.Buffer != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(u.Buffer);
            u.Buffer = IntPtr.Zero;
        }
    }

    // Returns 0 when the secret was stored and read back identical,
    // a positive Win32 error code on API failure, -1 on mismatch.
    public static int StoreAndVerify(string key, string value)
    {
        LSA_OBJECT_ATTRIBUTES oa = new LSA_OBJECT_ATTRIBUTES();
        oa.Length = Marshal.SizeOf(oa);
        LSA_UNICODE_STRING systemName = new LSA_UNICODE_STRING(); // local system
        IntPtr policy;
        uint status = LsaOpenPolicy(ref systemName, ref oa,
            POLICY_CREATE_SECRET | POLICY_GET_PRIVATE_INFORMATION, out policy);
        if (status != 0) return (int)LsaNtStatusToWinError(status);
        LSA_UNICODE_STRING keyName = InitString(key);
        LSA_UNICODE_STRING data = InitString(value);
        try
        {
            status = LsaStorePrivateData(policy, ref keyName, ref data);
            if (status != 0) return (int)LsaNtStatusToWinError(status);
            IntPtr retrieved;
            status = LsaRetrievePrivateData(policy, ref keyName, out retrieved);
            if (status != 0) return (int)LsaNtStatusToWinError(status);
            try
            {
                LSA_UNICODE_STRING r = (LSA_UNICODE_STRING)Marshal.PtrToStructure(retrieved, typeof(LSA_UNICODE_STRING));
                string roundTrip = Marshal.PtrToStringUni(r.Buffer, r.Length / 2);
                if (roundTrip != null) roundTrip = roundTrip.TrimEnd('\0');
                return (roundTrip == value) ? 0 : -1;
            }
            finally
            {
                LsaFreeMemory(retrieved);
            }
        }
        finally
        {
            FreeString(ref keyName);
            FreeString(ref data);
            LsaClose(policy);
        }
    }
}
'@
        }
        return [ReinstallLsaSecret]::StoreAndVerify("DefaultPassword", $Password)
    } catch {
        return -1
    }
}

function Restore-AutoLogonSecret {
    # Re-store the LSA secret from C:\create-user-account.pw
    # (section 37). Returns $true when the secret was stored and
    # verified (the .pw file is then deleted), $false otherwise
    # (the .pw file is kept for a retry). The password is never
    # logged.
    $pwPath = "$env:SystemDrive\create-user-account.pw"
    $keepPath = "$env:SystemDrive\Windows\Logs\first-boot\autologon.pw"
    if (-not (Test-Path -LiteralPath $pwPath)) { $pwPath = $keepPath }
    if (-not (Test-Path -LiteralPath $pwPath)) {
        Write-Log "No create-user-account.pw; skipping LSA secret re-store."
        return $false
    }
    $plain = $null
    try {
        $raw = (Get-Content -LiteralPath $pwPath -Raw -ErrorAction Stop).Trim()
        $bytes = [Convert]::FromBase64String($raw)
        $text = [System.Text.Encoding]::Unicode.GetString($bytes)
        if ($text.EndsWith("AdministratorPassword")) {
            $plain = $text.Substring(0, $text.Length - "AdministratorPassword".Length)
        } elseif ($text.EndsWith("Password")) {
            $plain = $text.Substring(0, $text.Length - "Password".Length)
        } else {
            $plain = $text
        }
    } catch {
        Write-Log ("WARNING: could not decode create-user-account.pw: {0}" -f $_.Exception.Message)
        return $false
    }
    if ([string]::IsNullOrEmpty($plain)) {
        Write-Log "WARNING: create-user-account.pw decoded to an empty password; keeping the file."
        return $false
    }
    $status = Set-AutoLogonSecret -Password $plain
    # Section 47: built-in Administrator is disabled with no
    # password, so RDP as Administrator cannot log on (2026-12-16).
    # Enable it with the same password; user stays on the console
    # auto-logon, Administrator is the RDP account.
    try {
        $secure = ConvertTo-SecureString $plain -AsPlainText -Force
        Set-LocalUser -Name Administrator -Password $secure -ErrorAction Stop
        Enable-LocalUser -Name Administrator -ErrorAction Stop
        Write-Log "Administrator enabled with the auto-logon password for RDP."
    } catch {
        Write-Log ("WARNING: could not enable Administrator: {0}" -f $_.Exception.Message)
    }
    $plain = $null
    if ($status -ne 0) {
        Write-Log ("WARNING: LSA secret re-store failed (status {0}); keeping create-user-account.pw for retry." -f $status)
        return $false
    }
    Write-Log "Auto-logon password re-stored as LSA secret (value not logged)."
    # Section 46: keep a copy for the startup re-store task; the
    # LSA secret alone does not survive reboot (2026-12-16: sign-out
    # auto-logon worked, reboot failed 0xC000006A). Restrict ACL to
    # SYSTEM/Administrators.
    try {
        $keepDir = Split-Path $keepPath -Parent
        if (-not (Test-Path $keepDir)) { New-Item -ItemType Directory -Force -Path $keepDir | Out-Null }
        Copy-Item -LiteralPath $pwPath -Destination $keepPath -Force -ErrorAction Stop
        & icacls.exe $keepPath /inheritance:r /grant:r "SYSTEM:(F)" "Administrators:(F)" | Out-Null
        if ($pwPath -ne $keepPath) { Remove-Item -LiteralPath $pwPath -Force -ErrorAction Stop }
        Write-Log "autologon.pw kept for startup re-store task."
    } catch {
        Write-Log ("WARNING: could not keep autologon.pw: {0}" -f $_.Exception.Message)
    }
    return $true
}
# Section 53 handler: runs as SYSTEM from the
# UnlockConsoleOnRdpDisconnect event task. Reads the newest
# LocalSessionManager event 24; only when the disconnected
# session belongs to the auto-logon (console) account and came
# from a remote address does it tscon that session back to the
# console, undoing the disconnect lock. Anything else is logged
# and ignored, so an Administrator RDP disconnect never puts
# Administrator on the physical screen.
function Invoke-UnlockConsole {
    try {
        Start-Sleep -Seconds 2
        $evt = Get-WinEvent -FilterHashtable @{LogName="Microsoft-Windows-TerminalServices-LocalSessionManager/Operational"; Id=24} -MaxEvents 1 -ErrorAction Stop
        if (((Get-Date) - $evt.TimeCreated).TotalMinutes -gt 2) {
            Write-Log "UnlockConsole: newest disconnect event is stale; ignoring."
            return
        }
        $eventUser = [string]$evt.Properties[0].Value
        $sessionId = [int]$evt.Properties[1].Value
        $address = [string]$evt.Properties[2].Value
        $leaf = ($eventUser -split "\\")[-1]
        $consoleUser = $null
        try { $consoleUser = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" -Name "DefaultUserName" -ErrorAction Stop).DefaultUserName } catch { $consoleUser = $null }
        if (-not $consoleUser) { $consoleUser = "user" }
        if (($leaf -ne $consoleUser) -or ($address -eq "LOCAL") -or ($address -eq "")) {
            Write-Log ("UnlockConsole: ignoring disconnect (user={0}, session={1}, address={2})." -f $eventUser, $sessionId, $address)
            return
        }
        & "$env:SystemRoot\System32\tscon.exe" $sessionId /dest:console
        Write-Log ("UnlockConsole: tscon {0} /dest:console exit code {1} (user={2})." -f $sessionId, $LASTEXITCODE, $eventUser)
    } catch {
        Write-Log ("WARNING: UnlockConsole failed: {0}" -f $_.Exception.Message)
    }
}

function Set-AutoLogonRegistry {
    # Section 37: re-store the secret first; it may be gone even
    # when the registry values look correct.
    $null = Restore-AutoLogonSecret
    try {
        $accountName = "user"
        $configPath = "$env:SystemDrive\create-user-account.conf"
        if (Test-Path -LiteralPath $configPath) {
            foreach ($line in (Get-Content -LiteralPath $configPath -ErrorAction Stop)) {
                $line = $line.Trim()
                if ($line.StartsWith("RDP_USERNAME=")) {
                    $candidate = $line.Substring("RDP_USERNAME=".Length).Trim()
                    if (($candidate -ne "") -and ($candidate.ToLowerInvariant() -ne "none") -and ($candidate -notmatch '[/\\:\[\]|<>+=;,?*%@"]')) {
                        $accountName = $candidate
                    }
                }
            }
        }
        $winlogonPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"
        $currentAuto = $null
        $currentUser = $null
        $currentForce = $null
        $hasCount = $false
        try { $currentAuto = (Get-ItemProperty -Path $winlogonPath -Name "AutoAdminLogon" -ErrorAction Stop).AutoAdminLogon } catch { $currentAuto = $null }
        try { $currentUser = (Get-ItemProperty -Path $winlogonPath -Name "DefaultUserName" -ErrorAction Stop).DefaultUserName } catch { $currentUser = $null }
        try { $currentForce = (Get-ItemProperty -Path $winlogonPath -Name "ForceAutoLogon" -ErrorAction Stop).ForceAutoLogon } catch { $currentForce = $null }
        try { $null = (Get-ItemProperty -Path $winlogonPath -Name "AutoLogonCount" -ErrorAction Stop).AutoLogonCount; $hasCount = $true } catch { $hasCount = $false }
        $currentDomain = $null
        try { $currentDomain = (Get-ItemProperty -Path $winlogonPath -Name "DefaultDomainName" -ErrorAction Stop).DefaultDomainName } catch { $currentDomain = $null }
        $passwordLessPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device"
        $currentPasswordLess = $null
        try { $currentPasswordLess = (Get-ItemProperty -Path $passwordLessPath -Name "DevicePasswordLessBuildVersion" -ErrorAction Stop).DevicePasswordLessBuildVersion } catch { $currentPasswordLess = $null }
        # Section 49: register the section 46 startup task
        # unconditionally, before the already-set early return
        # below. Phase B already writes every value checked there,
        # so on first logon the values are usually already correct
        # and the old placement (after the registry writes) was
        # never reached: the task was never registered and the
        # secret was never re-stored at boot.
        try {
            $taskScript = "$env:SystemDrive\Windows\Logs\first-boot\first-boot-logon.ps1"
            if ($PSCommandPath -ne $taskScript) {
                Copy-Item -LiteralPath $PSCommandPath -Destination $taskScript -Force -ErrorAction Stop
            }
            $tr = "powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $taskScript -AutoLogonOnly"
            & schtasks.exe /create /tn FirstBootAutoLogon /tr $tr /sc onstart /ru SYSTEM /rl highest /f | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-Log "FirstBootAutoLogon startup task registered."
            } else {
                Write-Log ("WARNING: schtasks create FirstBootAutoLogon exit code {0}." -f $LASTEXITCODE)
            }
        } catch {
            Write-Log ("WARNING: could not register startup task: {0}" -f $_.Exception.Message)
        }
        # Section 53: RDP disconnect of the console account locks
        # the console session (seen live 2026-12-17), and no policy
        # stops that lock; section 52 only covers Win+L, idle and
        # screen saver. Register an event task on LocalSessionManager
        # event 24 (session disconnected) that re-attaches the
        # console account's session to the console with tscon,
        # which leaves it unlocked. The handler ignores other
        # accounts (Administrator RDP disconnects must not take
        # over the physical screen) and LOCAL disconnects.
        try {
            $unlockAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $taskScript -UnlockConsoleOnly"
            $unlockTrigger = New-CimInstance -ClassName MSFT_TaskEventTrigger -Namespace "Root/Microsoft/Windows/TaskScheduler" -ClientOnly
            $unlockTrigger.Enabled = $true
            $unlockTrigger.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-TerminalServices-LocalSessionManager/Operational"><Select Path="Microsoft-Windows-TerminalServices-LocalSessionManager/Operational">*[System[(EventID=24)]]</Select></Query></QueryList>'
            $unlockPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
            $unlockSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
            Register-ScheduledTask -TaskName "UnlockConsoleOnRdpDisconnect" -Action $unlockAction -Trigger $unlockTrigger -Principal $unlockPrincipal -Settings $unlockSettings -Force -ErrorAction Stop | Out-Null
            Write-Log "UnlockConsoleOnRdpDisconnect event task registered."
        } catch {
            # Section 93: CIM event-trigger registration failed on
            # Win10 (Subscription property error, 2026-12-28 log).
            # Fall back to schtasks onevent registration.
            Write-Log ("WARNING: CIM unlock-console registration failed ({0}); trying schtasks fallback." -f $_.Exception.Message)
            try {
                $tr2 = "powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $taskScript -UnlockConsoleOnly"
                & schtasks.exe /create /tn UnlockConsoleOnRdpDisconnect /tr $tr2 /sc onevent /ec "Microsoft-Windows-TerminalServices-LocalSessionManager/Operational" /mo "*[System[(EventID=24)]]" /ru SYSTEM /rl highest /f | Out-Null
                if ($LASTEXITCODE -eq 0) { Write-Log "UnlockConsoleOnRdpDisconnect registered via schtasks fallback." }
                else { Write-Log ("WARNING: schtasks fallback exit code {0}; unlock-console task absent." -f $LASTEXITCODE) }
            } catch { Write-Log ("WARNING: unlock-console fallback failed: {0}" -f $_.Exception.Message) }
        }
        # Section 51/52: no locking. Seen live 2026-12-17: the
        # console session was logged in as user but locked, so the
        # physical monitor sat at the password prompt - not an
        # unattended desktop. Section 51 wrote DisableLockWorkstation
        # under HKLM, but that value is per-user (HKCU, Remove Lock
        # Computer user policy); the HKLM copy does nothing, and
        # NoLockScreen only skips the lock-screen picture, it does
        # not stop locking. Section 52 writes the HKCU value when
        # running as the logging-on user (the SYSTEM -AutoLogonOnly
        # run would hit the SYSTEM profile, so it is skipped there;
        # the first-logon run persists it), disables the screen
        # saver lock, and zeroes the machine inactivity limit.
        # Unconditional, before the early return.
        try {
            $policyPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"
            Set-ItemProperty -Path $policyPath -Name "InactivityTimeoutSecs" -Value 0 -Type DWord -ErrorAction Stop
            $personalizationPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization"
            if (-not (Test-Path $personalizationPath)) {
                New-Item -Path $personalizationPath -Force -ErrorAction Stop | Out-Null
            }
            Set-ItemProperty -Path $personalizationPath -Name "NoLockScreen" -Value 1 -Type DWord -ErrorAction Stop
            $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            if ($identity -ne "NT AUTHORITY\SYSTEM") {
                $userPolicyPath = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"
                if (-not (Test-Path $userPolicyPath)) {
                    New-Item -Path $userPolicyPath -Force -ErrorAction Stop | Out-Null
                }
                Set-ItemProperty -Path $userPolicyPath -Name "DisableLockWorkstation" -Value 1 -Type DWord -ErrorAction Stop
                Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "ScreenSaveActive" -Value "0" -Type String -ErrorAction Stop
                Set-ItemProperty -Path "HKCU:\Control Panel\Desktop" -Name "ScreenSaverIsSecure" -Value "0" -Type String -ErrorAction Stop
                Write-Log "Locking disabled (HKCU DisableLockWorkstation=1, screen saver off, InactivityTimeoutSecs=0, NoLockScreen=1)."
            } else {
                Write-Log "Locking: machine values set (InactivityTimeoutSecs=0, NoLockScreen=1); HKCU values set at first logon."
            }
        } catch {
            Write-Log ("WARNING: could not disable locking: {0}" -f $_.Exception.Message)
        }
        if (($currentAuto -eq "1") -and ($currentUser -eq $accountName) -and ($currentForce -eq "1") -and (-not $hasCount) -and ($currentDomain -eq $env:COMPUTERNAME) -and ($currentPasswordLess -eq 0)) {
            Write-Log "Auto-logon registry values already set; nothing to do."
            return
        }
        Set-ItemProperty -Path $winlogonPath -Name "DefaultUserName" -Value $accountName -Type String -ErrorAction Stop
        Set-ItemProperty -Path $winlogonPath -Name "AutoAdminLogon" -Value "1" -Type String -ErrorAction Stop
        # Section 34: without ForceAutoLogon, Windows clears
        # AutoAdminLogon/DefaultUserName on manual sign-out (seen
        # live 2026-12-14: sign out for the language switch, reboot,
        # stuck at the login page). ForceAutoLogon=1 (same REG_SZ
        # type as AutoAdminLogon) keeps auto-logon across sign-outs
        # and reboots; signing out logs straight back in. Remove
        # AutoLogonCount so a leftover count cannot disable
        # auto-logon after N logons.
        Set-ItemProperty -Path $winlogonPath -Name "ForceAutoLogon" -Value "1" -Type String -ErrorAction Stop
        if ($hasCount) {
            Remove-ItemProperty -Path $winlogonPath -Name "AutoLogonCount" -ErrorAction Stop
            Write-Log "AutoLogonCount registry value removed."
        }
        # Section 37: DefaultDomainName (computer name) and
        # DevicePasswordLessBuildVersion=0; with the stock 2,
        # Winlogon ignores AutoAdminLogon and resets it to 0.
        Set-ItemProperty -Path $winlogonPath -Name "DefaultDomainName" -Value $env:COMPUTERNAME -Type String -ErrorAction Stop
        if (-not (Test-Path $passwordLessPath)) {
            New-Item -Path $passwordLessPath -Force -ErrorAction Stop | Out-Null
        }
        Set-ItemProperty -Path $passwordLessPath -Name "DevicePasswordLessBuildVersion" -Value 0 -Type DWord -ErrorAction Stop
        try { Remove-ItemProperty -Path $winlogonPath -Name "DefaultPassword" -ErrorAction Stop } catch { }
        Write-Log ("Auto-logon registry values re-asserted (user={0}, ForceAutoLogon=1, DefaultDomainName=computer name, DevicePasswordLessBuildVersion=0)." -f $accountName)
    } catch {
        Write-Log ("WARNING: could not re-assert auto-logon registry values: {0}" -f $_.Exception.Message)
    }
}

# Region, time zone and culture (CHANGES.md section 33). Nothing
# set these before, so a clean reinstall came up United States /
# Pacific and needed a manual fix. GeoId 237 is Taiwan; the time
# zone id is "Taipei Standard Time" (both verified manually on
# 2026-12-12). This runs before the display-language early exit
# below: when the language is already zh-TW the old code exited
# before even Set-Culture. Idempotent; each setting is logged
# and a failure is skipped, never blocking the rest.
# GeoId for the other profiles (section 97). Set-WinHomeLocation
# only changes the current user's home location (GeoId is a
# per-user setting, HKCU\Control Panel\International\Geo\Nation,
# REG_SZ), so the Administrator profile kept the install image's
# default: 244 (United States) on the English round, checked live
# 2026-12-30; zh-TW rounds had the same gap. Write Nation=237
# (Taiwan) into the user, Administrator and Default profile hives
# directly: through HKEY_USERS\<SID> when that profile is loaded,
# otherwise by loading its NTUSER.DAT under a temporary key and
# unloading it again. The current user is skipped (the cmdlet
# above already handled it). Each profile is read back after the
# write; a failure is logged and never blocks the rest.
function Set-GeoIdForOtherProfiles {
    $targets = @()
    try {
        $profileList = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
        foreach ($sub in (Get-ChildItem $profileList -ErrorAction Stop)) {
            $imagePath = (Get-ItemProperty $sub.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
            if (-not $imagePath) { continue }
            $imagePath = [Environment]::ExpandEnvironmentVariables($imagePath)
            $name = Split-Path $imagePath -Leaf
            if ($name -in @("user", "Administrator")) {
                $targets += @{ Name = $name; Sid = $sub.PSChildName; Home = $imagePath }
            }
        }
    } catch {
        Write-Log ("WARNING: could not enumerate profiles for GeoId: {0}" -f $_.Exception.Message)
    }
    $defaultHome = Join-Path $env:SystemDrive "Users\Default"
    if (Test-Path (Join-Path $defaultHome "NTUSER.DAT")) {
        $targets += @{ Name = "Default"; Sid = $null; Home = $defaultHome }
    }
    foreach ($t in $targets) {
        if ($t.Name -eq $env:USERNAME) { continue }
        $loadedKey = $null
        try {
            $hiveRoot = $null
            if ($t.Sid -and (Test-Path ("Registry::HKEY_USERS\" + $t.Sid))) {
                $hiveRoot = "Registry::HKEY_USERS\" + $t.Sid
            } else {
                $dat = Join-Path $t.Home "NTUSER.DAT"
                if (-not (Test-Path $dat)) {
                    Write-Log ("GeoId: profile {0} has no NTUSER.DAT; skipping." -f $t.Name)
                    continue
                }
                $loadedKey = "FirstBootGeoTemp"
                & reg.exe load ("HKU\" + $loadedKey) $dat | Out-Null
                if ($LASTEXITCODE -ne 0) { throw ("reg load failed with exit code {0}" -f $LASTEXITCODE) }
                $hiveRoot = "Registry::HKEY_USERS\" + $loadedKey
            }
            $geoKey = $hiveRoot + "\Control Panel\International\Geo"
            if (-not (Test-Path $geoKey)) { New-Item -Path $geoKey -Force | Out-Null }
            $before = (Get-ItemProperty $geoKey -ErrorAction SilentlyContinue).Nation
            if ($before -eq "237") {
                Write-Log ("Region already Taiwan (GeoId 237) for {0}; nothing to do." -f $t.Name)
            } else {
                Set-ItemProperty -Path $geoKey -Name "Nation" -Value "237" -Type String -ErrorAction Stop
                $after = (Get-ItemProperty $geoKey -ErrorAction Stop).Nation
                if ($after -ne "237") { throw ("read-back Nation is {0}, expected 237" -f $after) }
                Write-Log ("Region set to Taiwan (GeoId 237, was {0}) for {1}." -f $before, $t.Name)
            }
        } catch {
            Write-Log ("WARNING: could not set GeoId for {0}: {1}" -f $t.Name, $_.Exception.Message)
        } finally {
            if ($loadedKey) {
                [GC]::Collect()
                Start-Sleep -Milliseconds 200
                & reg.exe unload ("HKU\" + $loadedKey) | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    Write-Log ("WARNING: could not unload temporary GeoId hive for {0} (exit {1}); it will clear at reboot." -f $t.Name, $LASTEXITCODE)
                }
            }
        }
    }
}

function Set-RegionTimeZoneAndCulture {
    try {
        $geoId = (Get-WinHomeLocation).GeoId
        if ($geoId -eq 237) {
            Write-Log "Region already Taiwan (GeoId 237); nothing to do."
        } else {
            Set-WinHomeLocation -GeoId 237 -ErrorAction Stop
            Write-Log ("Region set to Taiwan (GeoId 237, was {0})." -f $geoId)
        }
    } catch {
        Write-Log ("WARNING: could not set region: {0}" -f $_.Exception.Message)
    }
    Set-GeoIdForOtherProfiles
    try {
        $tzId = (Get-TimeZone).Id
        if ($tzId -eq "Taipei Standard Time") {
            Write-Log "Time zone already Taipei Standard Time; nothing to do."
        } else {
            Set-TimeZone -Id "Taipei Standard Time" -ErrorAction Stop
            Write-Log ("Time zone set to Taipei Standard Time (was {0})." -f $tzId)
        }
    } catch {
        Write-Log ("WARNING: could not set time zone: {0}" -f $_.Exception.Message)
    }
    try {
        $culture = (Get-Culture).Name
        if ($culture -like "en-*") {
            # Section 92: English install keeps en-US culture;
            # region and time zone above still set Taiwan/Taipei.
            Write-Log ("Culture is {0} (English install); leaving it." -f $culture)
        } elseif ($culture -eq "zh-TW") {
            Write-Log "Culture already zh-TW; nothing to do."
        } else {
            Set-Culture -CultureInfo zh-TW -ErrorAction Stop
            Write-Log ("Culture set to zh-TW (was {0})." -f $culture)
        }
    } catch {
        Write-Log ("WARNING: could not set culture: {0}" -f $_.Exception.Message)
    }
}

# UI language override (CHANGES.md section 35). Setting only the
# user language list (Set-WinUserLanguageList below) made the
# desktop Chinese but left Settings in English on the 2026-12-14
# live run: Get-WinUILanguageOverride returned nothing and the
# installed UI culture stayed en-US. The override is the setting
# Windows uses for the UI language after the next sign-in, so set
# it explicitly to zh-TW (the canonical tag for the installed
# pack; the language list reports it as zh-Hant-TW) and log the
# read-back value. Idempotent; a failure is logged and skipped.
# Callers run this before Copy-SettingsToWelcomeScreen so the
# welcome screen copy includes the override.
function Set-DisplayLanguageOverride {
    try {
        $before = Get-WinUILanguageOverride -ErrorAction Stop
        $beforeName = "(none)"
        if ($null -ne $before) { $beforeName = $before.Name }
        if ($beforeName -in @("zh-TW", "zh-Hant-TW")) {
            Write-Log ("UI language override is already {0}; nothing to do." -f $beforeName)
            return
        }
        Set-WinUILanguageOverride -Language zh-TW -ErrorAction Stop
        $after = Get-WinUILanguageOverride -ErrorAction Stop
        $afterName = "(none)"
        if ($null -ne $after) { $afterName = $after.Name }
        Write-Log ("UI language override set to {0} (was {1}). It takes effect after the next sign-in." -f $afterName, $beforeName)
    } catch {
        Write-Log ("WARNING: could not set UI language override: {0}" -f $_.Exception.Message)
    }
}

# Welcome screen (login page) language (CHANGES.md section 33).
# The desktop can be zh-TW while the login page stays English,
# because the welcome screen uses the system account's settings.
# Copy-UserInternationalSettingsToSystem copies the current
# user's language/culture/region to the welcome screen and to
# new user accounts. It must only run once the current user's
# display language is zh-TW, otherwise it would copy English
# over the login page; the callers below guarantee that (already
# zh-TW, or just set successfully). Needs an administrator token
# (writes HKU\.DEFAULT); the RDP account is in Administrators
# and UAC is off, and a failure is logged and skipped.
function Copy-SettingsToWelcomeScreen {
    # Section 93: cmdlet exists on Win11 only; Win10 log showed
    # CommandNotFound. Skip cleanly there (zh-TW ISO welcome
    # screen is already Chinese).
    if (-not (Get-Command Copy-UserInternationalSettingsToSystem -ErrorAction SilentlyContinue)) {
        Write-Log "Copy-UserInternationalSettingsToSystem not available on this Windows version; welcome-screen copy skipped."
        return
    }
    try {
        Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true -ErrorAction Stop
        Write-Log "International settings copied to welcome screen and new users."
    } catch {
        Write-Log ("WARNING: could not copy settings to welcome screen: {0}" -f $_.Exception.Message)
    }
}

# Completion notification (section 34). First-boot can finish with
# no reboot and no visible sign, leaving the user waiting at an
# English desktop (2026-12-14 live run). This starts a hidden
# watcher in the user's session that polls the first-boot state
# file until DONE, then shows a dialog once (marker file) saying
# setup is complete and the display language is zh-TW, with a
# sign-out button so the Chinese UI takes effect. The watcher is
# needed because this script can run before first-boot is DONE
# (2026-12-14: logon 11:20, DONE 11:21). A named mutex keeps a
# retry logon from stacking watchers. Runs in the user session,
# so the dialog is visible locally and over RDP.
function Start-CompletionNotification {
    try {
        $markerFile = Join-Path $env:TEMP "first-boot-done-notified.marker"
        if (Test-Path $markerFile) {
            Write-Log "Completion notification already shown; nothing to do."
            return
        }
        $stateFile = Join-Path $env:SystemDrive "first-boot-automation\state.txt"
        $watcherFile = Join-Path $env:TEMP "first-boot-done-notify.ps1"
        $watcher = @'
param([string]$StateFile, [string]$MarkerFile, [string]$LogFile)
function Write-WatcherLog {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch { }
}
$mutex = $null
$acquired = $false
try {
    $mutex = New-Object System.Threading.Mutex($false, "Global\FirstBootDoneNotify")
    try { $acquired = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true } catch { $acquired = $false }
    if (-not $acquired) { exit 0 }
    if (Test-Path $MarkerFile) { exit 0 }
    $deadline = (Get-Date).AddHours(12)
    $done = $false
    while ((Get-Date) -lt $deadline) {
        try {
            $raw = Get-Content $StateFile -TotalCount 1 -ErrorAction Stop
            if ($raw -match "^\s*DONE\b") { $done = $true; break }
        } catch { }
        Start-Sleep -Seconds 20
    }
    if (-not $done) {
        Write-WatcherLog "Completion watcher timed out waiting for DONE; no dialog shown."
        exit 0
    }
    Set-Content -Path $MarkerFile -Value (Get-Date -Format "yyyy-MM-dd HH:mm:ss") -Encoding ascii -Force
    Write-WatcherLog "First-boot DONE; showing completion dialog."
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "首次安裝完成"
    $form.Size = New-Object System.Drawing.Size(480, 210)
    $form.StartPosition = "CenterScreen"
    $form.TopMost = $true
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $label = New-Object System.Windows.Forms.Label
    $label.Text = "首次安裝已完成。`r`n重新啟動後會自動登入回桌面。"
    try {
        $editionId = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction Stop).EditionID
        if ($editionId -ne "IoTEnterpriseS") {
            $label.Text += "`r`n警告：更新未套用、尚未轉成 IoTEnterpriseS，請看 first-boot log。"
            $form.Size = New-Object System.Drawing.Size(480, 250)
        }
    } catch { }
    $label.Location = New-Object System.Drawing.Point(20, 20)
    $label.Size = New-Object System.Drawing.Size(440, 70)
    $form.Controls.Add($label)
    $logoutButton = New-Object System.Windows.Forms.Button
    $logoutButton.Text = "立即重新啟動"
    $logoutButton.Location = New-Object System.Drawing.Point(210, 115)
    $logoutButton.Size = New-Object System.Drawing.Size(110, 36)
    $logoutButton.Add_Click({ $form.Tag = "logout"; $form.Close() })
    $form.Controls.Add($logoutButton)
    $laterButton = New-Object System.Windows.Forms.Button
    $laterButton.Text = "稍後"
    $laterButton.Location = New-Object System.Drawing.Point(335, 115)
    $laterButton.Size = New-Object System.Drawing.Size(110, 36)
    $laterButton.Add_Click({ $form.Tag = "later"; $form.Close() })
    $form.Controls.Add($laterButton)
    $form.AcceptButton = $logoutButton
    [void]$form.ShowDialog()
    if ($form.Tag -eq "logout") {
        Write-WatcherLog "Completion dialog: restart now."
        & shutdown.exe /r /t 0
    } else {
        Write-WatcherLog "Completion dialog: dismissed (later)."
    }
} catch {
    Write-WatcherLog ("Completion watcher failed: {0}" -f $_.Exception.Message)
} finally {
    if ($acquired -and ($null -ne $mutex)) {
        try { $mutex.ReleaseMutex() } catch { }
        $mutex.Dispose()
    }
}
'@
        Set-Content -Path $watcherFile -Value $watcher -Encoding UTF8 -Force -ErrorAction Stop
        $args = @("-NoLogo", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", $watcherFile, "-StateFile", $stateFile, "-MarkerFile", $markerFile, "-LogFile", $LogFile)
        Start-Process -FilePath "powershell.exe" -ArgumentList $args -WindowStyle Hidden -ErrorAction Stop | Out-Null
        Write-Log "Completion notification watcher started."
    } catch {
        Write-Log ("WARNING: could not start completion notification watcher: {0}" -f $_.Exception.Message)
    }
}

try {
    Write-Log "first-boot-logon.ps1 started."
    if ($UnlockConsoleOnly) {
        Invoke-UnlockConsole
        exit 0
    }
    if ($AutoLogonOnly) {
        Set-AutoLogonRegistry
        exit 0
    }
    $count = 0
    if (Test-Path $CountFile) {
        $raw = Get-Content $CountFile -TotalCount 1 -ErrorAction SilentlyContinue
        [int]::TryParse($raw, [ref]$count) | Out-Null
    }
    $count++
    Set-Content -Path $CountFile -Value $count -Encoding ascii -Force
    Set-StartMenuSettings
    Set-TaskbarAndNotificationSettings
    Repair-PowerShellShortcut
    Set-AutoLogonRegistry
    Set-RegionTimeZoneAndCulture
    Start-CompletionNotification
    if ($count -gt $MaxAttempts) {
        Write-Log ("Giving up after {0} attempts. The display language was not set; set it in Settings > Time & language > Language." -f $MaxAttempts)
        exit 0
    }
    $current = (Get-WinUserLanguageList)[0].LanguageTag
    if ($current -like "en-*") {
        # Section 92: English install stays English; do not set
        # zh-TW list/override. Region/time zone already set above.
        Write-Log ("Display language is {0} (English install); leaving it English." -f $current)
        Copy-SettingsToWelcomeScreen
        Write-LogonDoneMarker
        exit 0
    }
    if ($current -in @("zh-TW", "zh-Hant-TW")) {
        Write-Log ("Display language is already {0}." -f $current)
        Set-DisplayLanguageOverride
        Copy-SettingsToWelcomeScreen
        Write-LogonDoneMarker
        exit 0
    }
    Write-Log ("Current display language is {0}; setting zh-TW..." -f $current)
    try {
        Set-WinUserLanguageList -LanguageList zh-TW -Force -ErrorAction Stop
    } catch {
        Write-Log ("Set-WinUserLanguageList failed (language pack may not be installed yet): {0}" -f $_.Exception.Message)
        if (Register-RunOnce) { Write-Log "Re-registered RunOnce; will retry at next logon." }
        else { Write-Log "WARNING: could not re-register RunOnce." }
        exit 1
    }
    try {
        Set-Culture -CultureInfo zh-TW -ErrorAction Stop
    } catch {
        Write-Log ("WARNING: Set-Culture failed: {0}" -f $_.Exception.Message)
    }
    try {
        Set-WinSystemLocale -SystemLocale zh-TW -ErrorAction Stop
    } catch {
        Write-Log ("WARNING: Set-WinSystemLocale failed: {0}" -f $_.Exception.Message)
    }
    $after = (Get-WinUserLanguageList)[0].LanguageTag
    if ($after -in @("zh-TW", "zh-Hant-TW")) {
        Write-Log ("Display language is now {0}. It takes effect after the next sign-in." -f $after)
        Set-DisplayLanguageOverride
        Copy-SettingsToWelcomeScreen
        Write-LogonDoneMarker
        exit 0
    }
    Write-Log ("WARNING: display language is still {0} after setting it." -f $after)
    if (Register-RunOnce) { Write-Log "Re-registered RunOnce; will retry at next logon." }
    exit 1
} catch {
    Write-Log ("FAILED: {0}" -f $_.Exception.Message)
    exit 1
}
