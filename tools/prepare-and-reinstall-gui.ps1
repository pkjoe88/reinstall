# prepare-and-reinstall-gui.ps1
# GUI front-end for prepare-and-reinstall.bat (one-click prepare and reinstall).
# Shows the system disk size, lets the user pick the OS size (with a live
# REINSTALL-DATA estimate) and the preserve option, then runs
# prepare-and-reinstall.bat with those values as command-line arguments
# (so the .bat skips its console prompts) in a visible console window.
# The console window stays visible: stage-1 asks for the root password
# there, and the detailed script output goes there. This window tails
# prepare-and-reinstall.log for a step-level view.
# Requires Windows PowerShell 5.1 + .NET Framework (built into Windows 10/11).
# Run as Administrator (the script offers to relaunch elevated).
# This file is UTF-8 with BOM because the UI text is Traditional Chinese.

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:entryPath = $PSCommandPath
if ([string]::IsNullOrEmpty($script:entryPath) -or -not (Test-Path $script:entryPath)) {
    # Compiled to an EXE with PS2EXE, $PSCommandPath may not point at the
    # EXE; the current process image is the EXE itself.
    $script:entryPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
}
$script:toolsDir = Split-Path -Parent $script:entryPath
$script:batPath = Join-Path $script:toolsDir "prepare-and-reinstall.bat"
$script:logPath = Join-Path $script:toolsDir "prepare-and-reinstall.log"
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
$form.Size = New-Object System.Drawing.Size(660, 628)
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
    $lblUnalloc.Text = "未配置空間：約 $unallocGb GB（保留模式需要最後分區之後至少 5 GB）"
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

$radWin11 = New-Object System.Windows.Forms.RadioButton
$radWin11.Text = "Windows 11 LTSC 2024 (zh-TW)"
$radWin11.Location = New-Object System.Drawing.Point(150, 124)
$radWin11.Size = New-Object System.Drawing.Size(200, 24)
$radWin11.Checked = $true
$form.Controls.Add($radWin11)

$radWin10 = New-Object System.Windows.Forms.RadioButton
$radWin10.Text = "Windows 10 LTSC 2021"
$radWin10.Location = New-Object System.Drawing.Point(360, 124)
$radWin10.Size = New-Object System.Drawing.Size(200, 24)
$form.Controls.Add($radWin10)

# Section 92: Win11 English (en-US IoT Enterprise LTSC 2024,
# installed directly as IoT, UI stays English).
$radWin11En = New-Object System.Windows.Forms.RadioButton
$radWin11En.Text = "Windows 11 LTSC 2024 (English)"
$radWin11En.Location = New-Object System.Drawing.Point(150, 148)
$radWin11En.Size = New-Object System.Drawing.Size(210, 24)
$form.Controls.Add($radWin11En)

# Section 80: MBR (Legacy BIOS) mode, Win10 only. Old machines
# that cannot UEFI-boot install Win10 LTSC on an MBR disk;
# Win11 stays UEFI/GPT. Checkbox only enables with Win10.
$chkMbr = New-Object System.Windows.Forms.CheckBox
$chkMbr.Text = "MBR 模式（Legacy BIOS 舊機器，僅 Win10）"
$chkMbr.Location = New-Object System.Drawing.Point(360, 148)
$chkMbr.Size = New-Object System.Drawing.Size(300, 24)
$chkMbr.Enabled = $false
$form.Controls.Add($chkMbr)
$radWin10.Add_CheckedChanged({
    $chkMbr.Enabled = $radWin10.Checked
    if (-not $radWin10.Checked) { $chkMbr.Checked = $false }
})

$lblOs = New-Object System.Windows.Forms.Label
$lblOs.Text = "OS 大小 (GB)："
$lblOs.Location = New-Object System.Drawing.Point(16, 156)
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
$numOs.Location = New-Object System.Drawing.Point(150, 152)
$numOs.Size = New-Object System.Drawing.Size(90, 24)
$form.Controls.Add($numOs)

$lblOsNote = New-Object System.Windows.Forms.Label
$lblOsNote.Text = "預設 140，最小 40"
$lblOsNote.Location = New-Object System.Drawing.Point(250, 156)
$lblOsNote.Size = New-Object System.Drawing.Size(100, 20)
$form.Controls.Add($lblOsNote)

$lblEstimate = New-Object System.Windows.Forms.Label
$lblEstimate.Location = New-Object System.Drawing.Point(16, 184)
$lblEstimate.Size = New-Object System.Drawing.Size(620, 20)
$form.Controls.Add($lblEstimate)

$chkPreserve = New-Object System.Windows.Forms.CheckBox
$chkPreserve.Text = "保留最後一顆分區，在其後面建 DATA（不縮小、不刪除、不改標籤）"
$chkPreserve.Location = New-Object System.Drawing.Point(16, 216)
$chkPreserve.Size = New-Object System.Drawing.Size(620, 24)
$form.Controls.Add($chkPreserve)

$lblPreserveNote = New-Object System.Windows.Forms.Label
$lblPreserveNote.Location = New-Object System.Drawing.Point(36, 242)
$lblPreserveNote.Size = New-Object System.Drawing.Size(600, 36)
$form.Controls.Add($lblPreserveNote)

$chkWhole = New-Object System.Windows.Forms.CheckBox
$chkWhole.Text = "同時把整顆保留磁碟的內容都複製到 DATA（預設只複製 kit）"
$chkWhole.Location = New-Object System.Drawing.Point(36, 280)
$chkWhole.Size = New-Object System.Drawing.Size(600, 24)
$chkWhole.Enabled = $false
$form.Controls.Add($chkWhole)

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
$lblHint.Text = "詳細輸出在黑色命令視窗裡；stage-1 問 root 密碼時在那邊輸入。這個視窗只顯示步驟摘要（prepare-and-reinstall.log）。"
$lblHint.Location = New-Object System.Drawing.Point(16, 408)
$lblHint.Size = New-Object System.Drawing.Size(620, 36)
$form.Controls.Add($lblHint)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = "Vertical"
$txtLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$txtLog.Location = New-Object System.Drawing.Point(16, 448)
$txtLog.Size = New-Object System.Drawing.Size(620, 130)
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
    # Section 81: Section 77/79 layout - DATA is fixed 15 GB at the
    # disk tail, the middle remainder becomes D: MYDATA. The old
    # formula reported MYDATA+DATA combined as the DATA size.
    $mydataMib = $script:diskMib - 1041 - ($os * 1024) - 5300 - 15360
    if ($mydataMib -lt 0) {
        $maxOsGb = [int](($script:diskMib - 1041 - 5300 - 15360) / 1024)
        $lblEstimate.Text = "OS 太大：放不下 installer 加碟尾固定 15GB DATA，這顆碟 OS 上限約 $maxOsGb GB"
        $lblEstimate.ForeColor = [System.Drawing.Color]::Red
        $btnStart.Enabled = $false
    } else {
        $mydataGb = [int]($mydataMib / 1024)
        $lblEstimate.Text = "預估版面：D MYDATA 約 $mydataGb GB，DATA 固定 15GB 在碟尾，裝完隱藏"
        $lblEstimate.ForeColor = [System.Drawing.Color]::Black
        $btnStart.Enabled = $true
    }
}

function Update-PreserveNote {
    if ($chkPreserve.Checked) {
        $chkWhole.Enabled = $true
        $unallocGb = [int]($script:unallocMib / 1024)
        $lblPreserveNote.Text = "保留模式：trans.sh 重灌時還是會刪掉這顆分區，檔案要先備份進 DATA 才活得下來。後面未配置空間約 $unallocGb GB，不夠 5 GB 時執行會直接停下來（不會動任何分區）。"
        if ($script:diskMib -gt 0 -and $script:unallocMib -lt 5120) {
            $lblPreserveNote.ForeColor = [System.Drawing.Color]::Red
        } else {
            $lblPreserveNote.ForeColor = [System.Drawing.Color]::Black
        }
    } else {
        $chkWhole.Enabled = $false
        $chkWhole.Checked = $false
        $lblPreserveNote.Text = "不保留：最後一顆分區會依 build-data-partition 的規則處理（空的刪掉重建 DATA，有資料的縮小，不會刪資料）。"
        $lblPreserveNote.ForeColor = [System.Drawing.Color]::Black
    }
}

$numOs.Add_ValueChanged({ Update-Estimate })
$chkPreserve.Add_CheckedChanged({ Update-PreserveNote })

$btnClose.Add_Click({ $form.Close() })

$btnStart.Add_Click({
    $os = [int]$numOs.Value
    $preserve = "N"
    $whole = "N"
    if ($chkPreserve.Checked) { $preserve = "Y" }
    if ($chkWhole.Checked) { $whole = "Y" }
    if (($script:diskMib -gt 0) -and (($script:diskMib - 1041 - ($os * 1024) - 5300 - 15360) -lt 0)) {
        [System.Windows.Forms.MessageBox]::Show("OS 太大：放不下 installer 加碟尾固定 15GB DATA，請改小一點。", "OS 太大",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }
    if (-not (Test-Path $script:batPath)) {
        [System.Windows.Forms.MessageBox]::Show("找不到 prepare-and-reinstall.bat（應與這個 GUI 在同一個 tools 目錄）。", "缺少檔案",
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
    $winVer = "11"
    if ($radWin10.Checked) { $winVer = "10" }
    if ($radWin11En.Checked) { $winVer = "11EN" }
    $bootMode = "UEFI"
    if ($chkMbr.Checked) { $bootMode = "MBR" }
    $psi.Arguments = "/k `"$script:batPath`" $os $preserve $whole $winVer $bootMode"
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
    $radWin11.Enabled = $false
    $radWin10.Enabled = $false
    $radWin11En.Enabled = $false
    $chkMbr.Enabled = $false
    $chkPreserve.Enabled = $false
    $chkWhole.Enabled = $false
    $lblStatus.Text = "執行中：黑色命令視窗裡在跑，stage-1 問密碼時在那邊輸入。"
    $txtLog.AppendText("開始執行：Win$winVer $bootMode，OS $os GB，保留=$preserve，整碟備份=$whole`r`n")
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
            $lblStatus.Text = "黑色視窗已關閉，但 log 裡沒有完成或失敗標記，結果不明。看 prepare-and-reinstall.log 確認，不要直接重開機。"
        }
        $btnStart.Enabled = $true
        $numOs.Enabled = $true
        $radWin11.Enabled = $true
        $radWin10.Enabled = $true
        $radWin11En.Enabled = $true
        $chkMbr.Enabled = $true
        $chkPreserve.Enabled = $true
        Update-PreserveNote
        Update-Estimate
    }
})

$form.Add_FormClosed({ $timer.Stop() })

Update-Estimate
Update-PreserveNote
[void]$form.ShowDialog()
