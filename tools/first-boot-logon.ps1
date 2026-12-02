# first-boot-logon.ps1
# Sets the logging-on user's display language to zh-TW, and turns
# off the 5 Start menu switches (Personalization > Start): recently
# added apps, suggested files / recent items, tips / shortcuts / new
# apps recommendations, most used apps, account-related notifications.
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
# Log: %TEMP%\first-boot-logon.log
# This script is pure ASCII with CRLF endings.

$LogFile = Join-Path $env:TEMP "first-boot-logon.log"
$CountFile = Join-Path $env:TEMP "first-boot-logon.count"
$MaxAttempts = 5

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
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

try {
    Write-Log "first-boot-logon.ps1 started."
    $count = 0
    if (Test-Path $CountFile) {
        $raw = Get-Content $CountFile -TotalCount 1 -ErrorAction SilentlyContinue
        [int]::TryParse($raw, [ref]$count) | Out-Null
    }
    $count++
    Set-Content -Path $CountFile -Value $count -Encoding ascii -Force
    Set-StartMenuSettings
    if ($count -gt $MaxAttempts) {
        Write-Log ("Giving up after {0} attempts. The display language was not set; set it in Settings > Time & language > Language." -f $MaxAttempts)
        exit 0
    }
    $current = (Get-WinUserLanguageList)[0].LanguageTag
    if ($current -in @("zh-TW", "zh-Hant-TW")) {
        Write-Log ("Display language is already {0}. Nothing to do." -f $current)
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
        exit 0
    }
    Write-Log ("WARNING: display language is still {0} after setting it." -f $after)
    if (Register-RunOnce) { Write-Log "Re-registered RunOnce; will retry at next logon." }
    exit 1
} catch {
    Write-Log ("FAILED: {0}" -f $_.Exception.Message)
    exit 1
}
