# prepare-and-reinstall-gui.ps1
# GUI front-end for prepare-win7.bat (one-click prepare and reinstall).
# Shows the system disk size, lets the user pick the OS size (with a live
# REINSTALL-DATA estimate) and the edition/arch/boot-mode options,
# then runs
# prepare-win7.bat with those values as command-line arguments
# (so the .bat skips its console prompts) in a visible console window.
# The console window stays visible: stage-1 asks for the root password
# there, and the detailed script output goes there. This window tails
# prepare-win7.log for a step-level view.
# Runs on Windows 7 PowerShell 2.0 too (Section 108 ps2-compat).
# Run as Administrator (the script offers to relaunch elevated).
# This file is UTF-8 with BOM because the UI text is Traditional Chinese.

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Section 108: $MyInvocation.MyCommand.Path works on PS2.0;
# the automatic script-path variables are PS3+ and empty on Win7.
$script:entryPath = $MyInvocation.MyCommand.Path
if ([string]::IsNullOrEmpty($script:entryPath) -or -not (Test-Path $script:entryPath)) {
    $script:entryPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
}
$script:toolsDir = Split-Path -Parent $script:entryPath
. (Join-Path $script:toolsDir "ps2-compat.ps1")
$script:batPath = Join-Path $script:toolsDir "prepare-win7.bat"
$script:logPath = Join-Path $script:toolsDir "prepare-win7.log"
$script:proc = $null
$script:running = $false
$script:finished = $false
$script:logTail = ""
$script:logOffset = 0

# --- admin check: offer to relaunch elevated ---
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$script:isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $script:isAdmin) {
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "這個工具要以系統管理員身分執行，才能建分區、備份驅動。`r`n要現在以系統管理員身分重新啟動嗎？",
        "需要系統管理員身分",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
    if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
        if ($script:entryPath -like "*.exe") {
            Start-Process -FilePath $script:entryPath -Verb RunAs
        } else {
            Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$script:entryPath`""
        }
    }
    exit
}

# --- read disk info (same source as the .bat: C: partition -> its disk) ---
$script:diskMib = 0
$script:diskGb = 0
$script:unallocMib = 0
$script:lastLetter = ""
$script:lastGb = 0
try {
    $disk = Get-Partition -DriveLetter C | Get-Disk
    $script:diskMib = [int]($disk.Size / 1MB)
    $script:diskGb = [int]($script:diskMib / 1024)
    $alloc = $disk.AllocatedSize
    if ($null -eq $alloc) {
        $parts = Get-Partition -DiskNumber $disk.Number
        $sum = 0
        foreach ($p in $parts) { $sum += $p.Size }
        $alloc = $sum
    }
    $script:unallocMib = [int](($disk.Size - $alloc) / 1MB)
    if ($script:unallocMib -lt 0) { $script:unallocMib = 0 }
    $last = Get-Partition -DiskNumber $disk.Number | Sort-Object PartitionNumber | Select-Object -Last 1
    if ([string]::IsNullOrEmpty($last.DriveLetter)) {
        $script:lastLetter = "無代號"
    } else {
        $script:lastLetter = $last.DriveLetter + ":"
    }
    $script:lastGb = [int]($last.Size / 1GB)
} catch {
    # Disk info unavailable: the form shows "讀不到", the .bat reads it again.
}

# --- form ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "一鍵備妥＋重灌（GUI）"
$form.Size = New-Object System.Drawing.Size(660, 668)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = "一鍵備妥＋重灌"
$lblTitle.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 14, [System.Drawing.FontStyle]::Bold)
$lblTitle.Location = New-Object System.Drawing.Point(16, 12)
$lblTitle.Size = New-Object System.Drawing.Size(600, 28)
$form.Controls.Add($lblTitle)

$lblDisk = New-Object System.Windows.Forms.Label
if ($script:diskMib -gt 0) {
    $lblDisk.Text = "系統碟：約 $script:diskGb GB（C: 所在的磁碟）"
} else {
    $lblDisk.Text = "系統碟：讀不到（執行時由 .bat 再讀）"
}
$lblDisk.Location = New-Object System.Drawing.Point(16, 48)
$lblDisk.Size = New-Object System.Drawing.Size(620, 20)
$form.Controls.Add($lblDisk)

$lblLast = New-Object System.Windows.Forms.Label
if ($script:diskMib -gt 0) {
    $lblLast.Text = "最後一顆分區：$script:lastLetter，約 $script:lastGb GB"
} else {
    $lblLast.Text = "最後一顆分區：讀不到"
}
$lblLast.Location = New-Object System.Drawing.Point(16, 72)
$lblLast.Size = New-Object System.Drawing.Size(620, 20)
$form.Controls.Add($lblLast)

$lblUnalloc = New-Object System.Windows.Forms.Label
if ($script:diskMib -gt 0) {
    $unallocGb = [int]($script:unallocMib / 1024)
    $lblUnalloc.Text = "未配置空間：約 $unallocGb GB"
} else {
    $lblUnalloc.Text = "未配置空間：讀不到"
}
$lblUnalloc.Location = New-Object System.Drawing.Point(16, 96)
$lblUnalloc.Size = New-Object System.Drawing.Size(620, 20)
$form.Controls.Add($lblUnalloc)

$lblWinVer = New-Object System.Windows.Forms.Label
$lblWinVer.Text = "安裝版本："
$lblWinVer.Location = New-Object System.Drawing.Point(16, 128)
$lblWinVer.Size = New-Object System.Drawing.Size(120, 20)
$form.Controls.Add($lblWinVer)

# RadioButton grouping in WinForms is per parent container: with
# all seven radios directly on the form they formed ONE group, so
# picking x86/x64 unchecked the edition (2026-12-30 live report).
# Edition and arch radios now live in separate panels.
$pnlEdition = New-Object System.Windows.Forms.Panel
$pnlEdition.Location = New-Object System.Drawing.Point(140, 120)
$pnlEdition.Size = New-Object System.Drawing.Size(496, 56)
$form.Controls.Add($pnlEdition)

$script:radEditions = @{}
# Section 87 GUI layout fix (2026-12-30): each edition radio gets
# only its own column width. The old fixed 290px width at 150px
# column spacing made Ultimate/Home Premium paint over Enterprise,
# Professional (VL) and Embedded, so only two editions were visible.
$editionDefs = @(
    @("ULTIMATE", "Ultimate", 10, 4, 140),
    @("ENTERPRISE", "Enterprise", 160, 4, 140),
    @("PROVL", "Professional (VL)", 310, 4, 186),
    @("HOMEPREMIUM", "Home Premium", 10, 28, 140),
    @("EMBEDDED", "Embedded Standard 7 SP1 + 繁中 MUI", 160, 28, 336)
)
foreach ($def in $editionDefs) {
    $rad = New-Object System.Windows.Forms.RadioButton
    $rad.Text = $def[1]
    $rad.Location = New-Object System.Drawing.Point($def[2], $def[3])
    $rad.Size = New-Object System.Drawing.Size($def[4], 24)
    if ($def[0] -eq "ULTIMATE") { $rad.Checked = $true }
    $pnlEdition.Controls.Add($rad)
    $script:radEditions[$def[0]] = $rad
}

$lblArch = New-Object System.Windows.Forms.Label
$lblArch.Text = "架構："
$lblArch.Location = New-Object System.Drawing.Point(16, 180)
$lblArch.Size = New-Object System.Drawing.Size(120, 20)
$form.Controls.Add($lblArch)

$pnlArch = New-Object System.Windows.Forms.Panel
$pnlArch.Location = New-Object System.Drawing.Point(140, 172)
$pnlArch.Size = New-Object System.Drawing.Size(496, 32)
$form.Controls.Add($pnlArch)

$radX64 = New-Object System.Windows.Forms.RadioButton
$radX64.Text = "x64"
$radX64.Location = New-Object System.Drawing.Point(10, 4)
$radX64.Size = New-Object System.Drawing.Size(80, 24)
$radX64.Checked = $true
$pnlArch.Controls.Add($radX64)

$radX86 = New-Object System.Windows.Forms.RadioButton
$radX86.Text = "x86（32 位元，只能 MBR/Legacy 開機）"
$radX86.Location = New-Object System.Drawing.Point(100, 4)
$radX86.Size = New-Object System.Drawing.Size(396, 24)
$pnlArch.Controls.Add($radX86)

# Section 87: Win7 MBR is the main path for old machines; x86
# cannot UEFI-boot at all, so x86 forces MBR on and locks it.
$chkMbr = New-Object System.Windows.Forms.CheckBox
$chkMbr.Text = "MBR 模式（Legacy BIOS 舊機器；x86 強制）"
$chkMbr.Location = New-Object System.Drawing.Point(150, 204)
$chkMbr.Size = New-Object System.Drawing.Size(400, 24)
$form.Controls.Add($chkMbr)
$radX86.Add_CheckedChanged({
    if ($radX86.Checked) { $chkMbr.Checked = $true; $chkMbr.Enabled = $false }
    else { $chkMbr.Enabled = $true }
})

$lblOs = New-Object System.Windows.Forms.Label
$lblOs.Text = "OS 大小 (GB)："
$lblOs.Location = New-Object System.Drawing.Point(16, 240)
$lblOs.Size = New-Object System.Drawing.Size(120, 20)
$form.Controls.Add($lblOs)

$numOs = New-Object System.Windows.Forms.NumericUpDown
$numOs.Minimum = 40
if ($script:diskGb -gt 0) {
    $numOs.Maximum = [Math]::Max(40, $script:diskGb - 6)
} else {
    $numOs.Maximum = 500
}
$numOs.Value = 140
$numOs.Increment = 10
$numOs.Location = New-Object System.Drawing.Point(150, 236)
$numOs.Size = New-Object System.Drawing.Size(90, 24)
$form.Controls.Add($numOs)

$lblOsNote = New-Object System.Windows.Forms.Label
$lblOsNote.Text = "預設 140，最小 40"
$lblOsNote.Location = New-Object System.Drawing.Point(250, 240)
$lblOsNote.Size = New-Object System.Drawing.Size(200, 20)
$form.Controls.Add($lblOsNote)

$lblEstimate = New-Object System.Windows.Forms.Label
$lblEstimate.Location = New-Object System.Drawing.Point(16, 268)
$lblEstimate.Size = New-Object System.Drawing.Size(620, 20)
$form.Controls.Add($lblEstimate)

$lblSummary = New-Object System.Windows.Forms.Label
$lblSummary.Location = New-Object System.Drawing.Point(16, 292)
$lblSummary.Size = New-Object System.Drawing.Size(620, 20)
$lblSummary.Font = New-Object System.Drawing.Font("Microsoft JhengHei", 10, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($lblSummary)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = "開始備妥＋重灌"
$btnStart.Location = New-Object System.Drawing.Point(16, 320)
$btnStart.Size = New-Object System.Drawing.Size(200, 36)
$form.Controls.Add($btnStart)

$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Text = "關閉"
$btnClose.Location = New-Object System.Drawing.Point(232, 320)
$btnClose.Size = New-Object System.Drawing.Size(100, 36)
$form.Controls.Add($btnClose)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = "尚未開始"
$lblStatus.Location = New-Object System.Drawing.Point(16, 368)
$lblStatus.Size = New-Object System.Drawing.Size(620, 36)
$form.Controls.Add($lblStatus)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = "詳細輸出在黑色命令視窗裡；stage-1 問 root 密碼時在那邊輸入。這個視窗只顯示步驟摘要（prepare-win7.log）。"
$lblHint.Location = New-Object System.Drawing.Point(16, 408)
$lblHint.Size = New-Object System.Drawing.Size(620, 36)
$form.Controls.Add($lblHint)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = "Vertical"
$txtLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$txtLog.Location = New-Object System.Drawing.Point(16, 448)
$txtLog.Size = New-Object System.Drawing.Size(620, 150)
$form.Controls.Add($txtLog)

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500

# --- estimate: same formula as the .bat (GPT base 1041 MiB + OS + installer 5300 MiB) ---
function Update-Estimate {
    $os = [int]$numOs.Value
    if ($script:diskMib -le 0) {
        $lblEstimate.Text = "預估 DATA 大小：讀不到系統碟大小，執行時由 .bat 再算"
        $lblEstimate.ForeColor = [System.Drawing.Color]::Black
        $btnStart.Enabled = $true
        return
    }
    # Section 81: Section 77/79 layout - DATA is fixed 20 GB at the
    # disk tail, the middle remainder becomes D: MYDATA. The old
    # formula reported MYDATA+DATA combined as the DATA size.
    $mydataMib = $script:diskMib - 1041 - ($os * 1024) - 5300 - 20480
    if ($mydataMib -lt 0) {
        $maxOsGb = [int](($script:diskMib - 1041 - 5300 - 20480) / 1024)
        $lblEstimate.Text = "OS 太大：放不下 installer 加碟尾固定 20GB DATA，這顆碟 OS 上限約 $maxOsGb GB"
        $lblEstimate.ForeColor = [System.Drawing.Color]::Red
        $btnStart.Enabled = $false
    } else {
        $mydataGb = [int]($mydataMib / 1024)
        $lblEstimate.Text = "預估版面：D MYDATA 約 $mydataGb GB，DATA 固定 20GB 在碟尾，裝完隱藏"
        $lblEstimate.ForeColor = [System.Drawing.Color]::Black
        $btnStart.Enabled = $true
    }
}

function Update-Summary {
    $editionText = "（未選）"
    foreach ($k in $script:radEditions.Keys) {
        if ($script:radEditions[$k].Checked) { $editionText = $script:radEditions[$k].Text }
    }
    $archText = "x64"
    if ($radX86.Checked) { $archText = "x86" }
    $bootText = "UEFI"
    if ($chkMbr.Checked) { $bootText = "MBR" }
    $lblSummary.Text = "目前選擇：Win7 " + $editionText + " / " + $archText + " / " + $bootText + " / OS " + [int]$numOs.Value + " GB"
}

foreach ($k in $script:radEditions.Keys) { $script:radEditions[$k].Add_CheckedChanged({ Update-Summary }) }
$radX64.Add_CheckedChanged({ Update-Summary })
$radX86.Add_CheckedChanged({ Update-Summary })
$chkMbr.Add_CheckedChanged({ Update-Summary })
$numOs.Add_ValueChanged({ Update-Estimate; Update-Summary })

$btnClose.Add_Click({ $form.Close() })

$btnStart.Add_Click({
    $os = [int]$numOs.Value
    # Preserve option removed from the GUI (never used, same as
    # mainline Section 94); always pass N N so prepare-win7.bat
    # does not prompt. Script-side preserve logic stays for the
    # manual .bat entry point.
    $preserve = "N"
    $whole = "N"
    if (($script:diskMib -gt 0) -and (($script:diskMib - 1041 - ($os * 1024) - 5300 - 20480) -lt 0)) {
        [System.Windows.Forms.MessageBox]::Show("OS 太大：放不下 installer 加碟尾固定 20GB DATA，請改小一點。", "OS 太大",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }
    if (-not (Test-Path $script:batPath)) {
        [System.Windows.Forms.MessageBox]::Show("找不到 prepare-win7.bat（應與這個 GUI 在同一個 tools 目錄）。", "缺少檔案",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }
    # /k, not /c: the black window must stay open after the .bat ends.
    # Stage-1 prints the WEB log URL, the SSH info and the reboot
    # command there; with /c the window closed itself and that output
    # was lost (2026-12-11 live run). Completion is detected from the
    # log markers below, not from the process exiting.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $edition = "ULTIMATE"
    foreach ($k in $script:radEditions.Keys) { if ($script:radEditions[$k].Checked) { $edition = $k } }
    $arch = "x64"
    if ($radX86.Checked) { $arch = "x86" }
    $bootMode = "UEFI"
    if ($chkMbr.Checked) { $bootMode = "MBR" }
    # Section 109: cmd /k needs the whole command wrapped in an
    # extra pair of quotes or the arguments after the quoted .bat
    # path are dropped and the .bat prompts for OS size again.
    $psi.Arguments = '/k ""' + $script:batPath + '" ' + $os + ' ' + $preserve + ' ' + $whole + ' ' + $edition + ' ' + $arch + ' ' + $bootMode + '"'
    $psi.WorkingDirectory = $script:toolsDir
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $false
    try {
        $script:proc = [System.Diagnostics.Process]::Start($psi)
    } catch {
        [System.Windows.Forms.MessageBox]::Show("啟動失敗：" + $_.Exception.Message, "啟動失敗",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }
    $script:logOffset = 0
    if (Test-Path $script:logPath) { $script:logOffset = (Get-Item $script:logPath).Length }
    $script:running = $true
    $script:finished = $false
    $script:logTail = ""
    $btnStart.Enabled = $false
    $numOs.Enabled = $false
    foreach ($k in $script:radEditions.Keys) { $script:radEditions[$k].Enabled = $false }
    $radX64.Enabled = $false
    $radX86.Enabled = $false
    $chkMbr.Enabled = $false
    $lblStatus.Text = "執行中：黑色命令視窗裡在跑，stage-1 問密碼時在那邊輸入。"
    $txtLog.AppendText("開始執行：Win7 $edition $arch $bootMode，OS $os GB，不保留分區（固定）`r`n")
    $timer.Start()
})

$timer.Add_Tick({
    if (Test-Path $script:logPath) {
        try {
            $fs = New-Object System.IO.FileStream($script:logPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            if ($fs.Length -lt $script:logOffset) { $script:logOffset = 0 }
            if ($fs.Length -gt $script:logOffset) {
                $fs.Seek($script:logOffset, [System.IO.SeekOrigin]::Begin) | Out-Null
                $buf = New-Object byte[] ($fs.Length - $script:logOffset)
                $read = $fs.Read($buf, 0, $buf.Length)
                $script:logOffset = $fs.Position
                if ($read -gt 0) {
                    $text = [System.Text.Encoding]::Default.GetString($buf, 0, $read)
                    $txtLog.AppendText($text)
                    # Match against a rolling tail so a marker split
                    # across two 500 ms reads is still detected.
                    $script:logTail = $script:logTail + $text
                    if ($script:logTail.Length -gt 500) { $script:logTail = $script:logTail.Substring($script:logTail.Length - 500) }
                    if ($script:running -and -not $script:finished) {
                        if ($script:logTail -match "reinstall\.bat finished\. Exit code: (\d+)") {
                            $script:finished = $true
                            if ($Matches[1] -eq "0") {
                                $lblStatus.Text = "完成。黑色視窗不會自己關：WEB log 網址和 SSH 資訊在裡面，先記下來，再手動重開機（shutdown /r /t 0）。"
                            } else {
                                $lblStatus.Text = "失敗（結束碼 " + $Matches[1] + "）。黑色視窗留著，看裡面的錯誤訊息；不要重開機。"
                            }
                        } elseif ($script:logTail -match "\[FAIL\]") {
                            $script:finished = $true
                            $lblStatus.Text = "失敗。黑色視窗留著，看裡面的錯誤訊息；重灌沒有開始，不要重開機。"
                        }
                    }
                }
            }
            $fs.Close()
        } catch {
            # Log file is being written; try again on the next tick.
        }
    }
    if ($script:running -and $null -ne $script:proc -and $script:proc.HasExited) {
        $timer.Stop()
        $script:running = $false
        if (-not $script:finished) {
            $lblStatus.Text = "黑色視窗已關閉，但 log 裡沒有完成或失敗標記，結果不明。看 prepare-win7.log 確認，不要直接重開機。"
        }
        $btnStart.Enabled = $true
        $numOs.Enabled = $true
        foreach ($k in $script:radEditions.Keys) { $script:radEditions[$k].Enabled = $true }
        $radX64.Enabled = $true
        $radX86.Enabled = $true
        $chkMbr.Enabled = $true
        Update-Estimate
    }
})

$form.Add_FormClosed({ $timer.Stop() })

Update-Estimate
Update-Summary
[void]$form.ShowDialog()
