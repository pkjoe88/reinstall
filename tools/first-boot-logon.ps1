# first-boot-logon.ps1
# Sets the logging-on user's display language to zh-TW.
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

try {
    Write-Log "first-boot-logon.ps1 started."
    $count = 0
    if (Test-Path $CountFile) {
        $raw = Get-Content $CountFile -TotalCount 1 -ErrorAction SilentlyContinue
        [int]::TryParse($raw, [ref]$count) | Out-Null
    }
    $count++
    Set-Content -Path $CountFile -Value $count -Encoding ascii -Force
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
