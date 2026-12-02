# first-boot-progress.ps1
# First-boot automation progress window (pkjoe88/reinstall fork).
#
# Runs as the logging-on user (NOT SYSTEM) via the RunOnce entry
# "FirstBootProgress" registered by first-boot-setup.ps1. It shows the
# current stage, a progress bar and the last log lines by polling
# C:\first-boot-automation\state.txt and first-boot.log every 2 seconds.
#
# Why it must run as the user: the automation itself runs as SYSTEM
# (session 0), and a SYSTEM process cannot show a window on the
# user's desktop. So this UI is a separate script, launched at logon.
#
# Behaviour:
#   - On start it re-registers its own RunOnce entry, so it reappears
#     after each automatic reboot (UPD1 / UPD2) at the next logon.
#   - If state.txt is missing it shows "準備中..." and keeps waiting.
#   - When the state becomes DONE it shows 100% + "完成", removes its
#     RunOnce entry, and closes after about 5 seconds.
#   - Closing the window manually is fine: it comes back at the next
#     logon (the RunOnce entry is still registered).
#
# Progress: 6 stages (LANG, FOD, UPD1, UPD2, DRIVER, DONE). The bar
# shows completed stages / 6; inside FOD it also counts the installed
# items ("[FOD] OK:" lines: 6 language capabilities + 2 optional
# features) for finer movement.
#
# State file: C:\first-boot-automation\state.txt ("STAGE|ATTEMPTS")
# Log file:   C:\first-boot-automation\first-boot.log
# Own log:    %TEMP%\first-boot-progress.log
# This script is UTF-8 with BOM (it contains Chinese strings) with CRLF endings.

$StateDir = "$env:SystemDrive\first-boot-automation"
$StateFile = Join-Path $StateDir "state.txt"
$LogFile = Join-Path $StateDir "first-boot.log"
$OwnLogFile = Join-Path $env:TEMP "first-boot-progress.log"
$ProgressScriptPath = "$env:SystemDrive\first-boot-progress.ps1"
$RunOnceKey = "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce"
$RunOnceName = "FirstBootProgress"
$RunOnceCmd = "powershell -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $ProgressScriptPath"

$Stages = @("LANG", "FOD", "UPD1", "UPD2", "DRIVER", "DONE")
$StageNames = @{
    "LANG"   = "安裝繁體中文語言包"
    "FOD"    = "安裝語言功能"
    "UPD1"   = "安裝更新 KB5043080"
    "UPD2"   = "安裝更新 KB5132061"
    "DRIVER" = "備份網卡驅動"
    "DONE"   = "完成"
}
$PollIntervalMs = 2000
$NoStateTimeoutSec = 1800
$DoneCloseDelaySec = 5

function Write-ProgressLog {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    try { Add-Content -Path $OwnLogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
}

function Register-ProgressRunOnce {
    & reg.exe add $RunOnceKey /v $RunOnceName /t REG_SZ /d $RunOnceCmd /f 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Remove-ProgressRunOnce {
    & reg.exe delete $RunOnceKey /v $RunOnceName /f 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Get-ProgressState {
    try {
        if (-not (Test-Path $StateFile)) { return $null }
        $raw = Get-Content $StateFile -TotalCount 1 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $stage = $raw.Split("|")[0].Trim()
        if ($Stages -notcontains $stage) { return @{ Stage = "LANG" } }
        return @{ Stage = $stage }
    } catch { return $null }
}

function Get-LogTail {
    param([int]$Count = 8)
    try {
        if (-not (Test-Path $LogFile)) { return @() }
        return @(Get-Content -Path $LogFile -Tail $Count -ErrorAction Stop)
    } catch { return @() }
}

function Get-ProgressPercent {
    param([string]$Stage, [string[]]$LogLines)
    if ($Stage -eq "DONE") { return 100 }
    $idx = [Array]::IndexOf($Stages, $Stage)
    if ($idx -lt 0) { $idx = 0 }
    $sub = 0.0
    if ($Stage -eq "FOD") {
        $ok = 0
        foreach ($l in $LogLines) { if ($l -match "\[FOD\] OK:") { $ok++ } }
        if ($ok -gt 8) { $ok = 8 }
        $sub = $ok / 8.0
    }
    $pct = [int][math]::Round(($idx + $sub) * 100 / 6)
    if ($pct -gt 100) { $pct = 100 }
    if ($pct -lt 0) { $pct = 0 }
    return $pct
}

function Get-DetailText {
    param([string[]]$LogLines)
    if ($LogLines.Count -eq 0) { return "" }
    $last = $LogLines[$LogLines.Count - 1]
    return ($last -replace '^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] ', "")
}

# --- main ---
try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
} catch {
    Write-ProgressLog ("WinForms is not available: {0}" -f $_.Exception.Message)
    exit 0
}

$startTime = Get-Date
$script:closeCountdown = -1
$script:closeMessage = ""
$script:doneHandled = $false

$initialState = Get-ProgressState
if ($null -ne $initialState -and $initialState.Stage -eq "DONE") {
    Write-ProgressLog "State is already DONE at startup; showing completion briefly."
} else {
    if (Register-ProgressRunOnce) { Write-ProgressLog "Registered RunOnce entry so the window reappears at the next logon." }
    else { Write-ProgressLog "WARNING: could not register the RunOnce entry (first-boot-setup.ps1 also registers it at every boot)." }
}

[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = "首次開機自動化"
$form.Size = New-Object System.Drawing.Size(560, 360)
$form.StartPosition = "CenterScreen"
$form.TopMost = $true
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false
$form.MinimizeBox = $true

$lblStage = New-Object System.Windows.Forms.Label
$lblStage.Location = New-Object System.Drawing.Point(16, 16)
$lblStage.Size = New-Object System.Drawing.Size(520, 32)
$lblStage.Font = New-Object System.Drawing.Font($lblStage.Font, [System.Drawing.FontStyle]::Bold)
$lblStage.Text = "準備中..."
$form.Controls.Add($lblStage)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(16, 56)
$bar.Size = New-Object System.Drawing.Size(520, 28)
$bar.Minimum = 0
$bar.Maximum = 100
$bar.Value = 0
$bar.Style = "Continuous"
$form.Controls.Add($bar)

$lblDetail = New-Object System.Windows.Forms.Label
$lblDetail.Location = New-Object System.Drawing.Point(16, 92)
$lblDetail.Size = New-Object System.Drawing.Size(520, 20)
$lblDetail.AutoEllipsis = $true
$lblDetail.Text = "正在等待首次開機自動化開始..."
$form.Controls.Add($lblDetail)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(16, 120)
$txtLog.Size = New-Object System.Drawing.Size(520, 150)
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = "Vertical"
$txtLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$form.Controls.Add($txtLog)

$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Location = New-Object System.Drawing.Point(460, 282)
$btnClose.Size = New-Object System.Drawing.Size(76, 28)
$btnClose.Text = "關閉"
$btnClose.Add_Click({ $form.Close() })
$form.Controls.Add($btnClose)
$form.CancelButton = $btnClose

function Update-ProgressUI {
    if ($script:closeCountdown -ge 0) {
        $script:closeCountdown -= ($PollIntervalMs / 1000)
        if ($script:closeCountdown -le 0) {
            $timer.Stop()
            $form.Close()
            return
        }
        $lblDetail.Text = ("{0}（{1} 秒後關閉）" -f $script:closeMessage, [math]::Max(1, [int][math]::Ceiling($script:closeCountdown)))
        return
    }

    $state = Get-ProgressState
    if ($null -eq $state) {
        $elapsed = (Get-Date) - $startTime
        if ($elapsed.TotalSeconds -gt $NoStateTimeoutSec) {
            Write-ProgressLog "No state file after 30 minutes; closing the window."
            $lblStage.Text = "找不到狀態檔"
            $lblDetail.Text = "自動化可能尚未開始或已被移除，視窗即將關閉。"
            $script:closeMessage = "找不到狀態檔"
            $script:closeCountdown = 4
            return
        }
        $lblStage.Text = "準備中..."
        $bar.Value = 0
        $lblDetail.Text = "正在等待首次開機自動化開始..."
        return
    }

    $stage = $state.Stage
    $logLines = Get-LogTail -Count 8
    $pct = Get-ProgressPercent -Stage $stage -LogLines $logLines
    $bar.Value = $pct
    $idx = [Array]::IndexOf($Stages, $stage)
    if ($idx -lt 0) { $idx = 0 }
    $lblStage.Text = ("{0} ({1}/6)" -f $StageNames[$stage], ($idx + 1))
    $detail = Get-DetailText -LogLines $logLines
    if ([string]::IsNullOrWhiteSpace($detail)) {
        $detail = "正在執行，請稍候..."
    }
    $lblDetail.Text = $detail
    $txtLog.Text = ($logLines -join "`r`n")
    if ($txtLog.Text.Length -gt 0) {
        $txtLog.SelectionStart = $txtLog.Text.Length
        $txtLog.ScrollToCaret()
    }

    if ($stage -eq "DONE" -and -not $script:doneHandled) {
        $script:doneHandled = $true
        Write-ProgressLog "State is DONE; removing the RunOnce entry and closing in a few seconds."
        [void](Remove-ProgressRunOnce)
        $lblStage.Text = "完成 (6/6)"
        $bar.Value = 100
        $script:closeMessage = "完成"
        $script:closeCountdown = $DoneCloseDelaySec
    }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $PollIntervalMs
$timer.Add_Tick({ Update-ProgressUI })

Write-ProgressLog "first-boot-progress.ps1 started."
Update-ProgressUI
$timer.Start()
[void][System.Windows.Forms.Application]::Run($form)
$timer.Stop()
Write-ProgressLog "first-boot-progress.ps1 closed."
