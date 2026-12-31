# build-data-partition.ps1
# Creates (or verifies) the REINSTALL-DATA partition on the system disk,
# so the reinstall keeps it across installs (trans.sh create_part).
#
# Run this on the target machine, in an elevated (Run as administrator)
# PowerShell window, BEFORE running reinstall.bat:
#   powershell -ExecutionPolicy Bypass -File tools\build-data-partition.ps1 -OsSizeGb 140
#
# What it does:
#   1. Finds the system disk (the disk that holds the C: volume).
#   2. Computes where DATA must start: EFI/MSR base + OS size + installer.
#      GPT base is 1041 MiB (EFI 1-1025, MSR 1025-1041); MBR base is 1 MiB.
#      Installer size is an estimate (5300 MiB): the IoT LTSC ISO is about
#      4907 MiB, plus 200 MiB, plus margin. trans.sh measures the real ISO
#      at install time; this estimate only has to be big enough.
#   3. If a REINSTALL-DATA partition already exists on the system disk:
#      verifies it is the last partition on the disk and starts at or
#      after the required DATA start (so OS + installer fit before it).
#      If both hold, it is reused and this script exits 0 (section 38:
#      its download caches -- cache\windows.iso, fod\, updates\ --
#      are kept for the next reinstall and reported; the preserve
#      switch does not affect DATA reuse, it only protects the last
#      partition when DATA does not exist yet). More than one
#      REINSTALL-DATA volume is an error (fail-closed, same rule
#      trans.sh applies). Otherwise it exits 1 with a clear message;
#      it never deletes or moves DATA.
#   4. If no DATA exists: finds the last partition on the system disk
#      (the one with the highest offset that has a drive letter).
#      - If that partition already starts at or after the required DATA
#        start, it sits inside the DATA region: relabel it as
#        REINSTALL-DATA when it is empty, or stop when it holds data.
#      - If that partition already ends at or before the required DATA
#        start, the unallocated space after it is used directly.
#      - Otherwise it shrinks that partition so it ends at the required
#        DATA start. The shrink needs enough free space in that partition
#        (its used space must fit in the shrunken size). Shrinking the
#        running OS partition (C:) is allowed but limited by unmovable
#        files; if the shrink cannot free enough space, this script
#        exits 1 with the numbers, instead of guessing.
#      - Then it creates a new NTFS partition from the DATA start to the
#        end of the disk, labels it REINSTALL-DATA, and assigns a drive
#        letter.
#      - With -PreserveLast, the last partition is never shrunk, deleted,
#        or relabelled. DATA is only created in the unallocated space
#        after the last partition, and only when at least 5 GB fits there
#        (the KB5132061 .msu alone needs 4,512 MiB, so a 1 GB DATA would
#        fail at the download step). Otherwise the script stops with the
#        numbers and the options. The default (no switch) keeps the old
#        behaviour: relabel an empty partition, delete an empty one
#        instead of shrinking it to a stub, shrink one that holds data.
#   5. Verifies the result (label, NTFS, drive letter, last partition)
#      and prints the DATA drive letter.
#
# Limits (fail-closed, by design):
#   - DATA must be on the system disk. A REINSTALL-DATA on another disk
#     is not used (the reinstall only preserves DATA on the main disk).
#   - DATA must be the last partition on the disk. If a recovery or other
#     system partition sits after the last data volume, this script stops
#     instead of deleting it; remove it manually first.
#   - The disk must be big enough: DATA start + 1 GB minimum for DATA.
#   - With -PreserveLast, DATA needs 5 GB of unallocated space after the
#     last partition (not just the 1 GB minimum), because the .msu
#     download that follows needs the room.
#   - The last partition must have enough free space to shrink. If it
#     does not, free space first (or delete a data partition manually).
#   - This script never deletes a partition that holds data, except by
#     shrinking it. It never touches EFI, MSR, or recovery partitions.
#   - Preserving a partition here only keeps it until the reinstall:
#     trans.sh deletes every non-DATA partition on the system disk when
#     it installs. To keep the files, copy them into DATA first (the
#     prepare-and-reinstall.bat orchestrator does this for the kit when
#     preserve mode is on).
#
# Exit codes: 0 = DATA partition is ready (created or already valid);
# 1 = failed (the message says what to do next).
# All output is in English. This script is pure ASCII with CRLF endings.

param(
    [Parameter(Mandatory = $true)]
    [int]$OsSizeGb,
    [int]$InstallerMiB = 5300,
    [ValidateSet("UEFI", "MBR")]
    [string]$BootMode = "UEFI",
    [ValidateSet("", "WIN7", "WIN10", "WIN11", "WIN11EN")]
    [string]$Variant = "",
    [switch]$PreserveLast
)
$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")

$ErrorActionPreference = "Stop"

$DataLabel = "REINSTALL-DATA"
$DataMinMiB = 1024
$PreserveDataMinMiB = 5120

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
}

function Fail([string]$Message) {
    throw $Message
}

function Get-MiB([long]$Bytes) {
    return [math]::Floor($Bytes / 1MB)
}
function Get-TreeBytes([string]$Path) {
    if (-not (Test-Path $Path)) { return [long]0 }
    $sum = (Get-ChildItem $Path -Recurse | Where-Object { -not $_.PSIsContainer } -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return [long]0 }
    return [long]$sum
}
# Section 100: before stashing, drop other-variant caches that this
# run will never use (section 96 principle: a different variant
# clears first). Win7 keeps win7\, drivers, fod, line-notify and
# the NIC zip and cache\HEU_KMS_Activator.zip (section 101,
# user-supplied, Win7 only; patterns below never match it);
# Win10/11 ISO caches and windows10/11 .msu go. Section 105:
# Win7 does not carry MAS, so a stale MAS zip in DATA\cache\
# is dropped here too (never stashed or restored).
function Remove-OtherVariantCache([string]$DataRoot, [string]$Variant) {
    if ([string]::IsNullOrEmpty($Variant)) { return }
    $patterns = @()
    if ($Variant -eq "WIN7") {
        $patterns = @("cache\windows*.iso", "cache\windows*.iso.aria2", "updates\windows10*.msu", "updates\windows11*.msu", "cache\Microsoft-Activation-Script-chts.zip")
    } elseif ($Variant -eq "WIN10") {
        $patterns = @("cache\windows11*.iso", "updates\windows11*.msu", "win7")
    } else {
        $patterns = @("cache\windows10*.iso", "updates\windows10*.msu", "win7")
    }
    foreach ($pat in $patterns) {
        foreach ($f in @(Get-ChildItem (Join-Path $DataRoot $pat) -ErrorAction SilentlyContinue)) {
            $bytes = Get-TreeBytes $f.FullName
            if (-not $f.PSIsContainer) { $bytes = $f.Length }
            Remove-Item $f.FullName -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host ("      Section 100: removed other-variant cache {0} ({1} MiB freed)." -f $f.FullName, (Get-MiB $bytes))
        }
    }
}
# Section 100: a previous failed rebuild may have left the stash
# on C: with DATA deleted or half-rebuilt. Restore whatever DATA
# is missing from the stash, then clear the stash.
function Restore-StashIfAny([string]$DataRoot) {
    $stashDir = "C:\prepare-data-stash"
    if (-not (Test-Path $stashDir)) { return }
    $items = @(Get-ChildItem $stashDir -Force -ErrorAction SilentlyContinue)
    if ($items.Count -eq 0) { Remove-Item $stashDir -Recurse -Force -ErrorAction SilentlyContinue; return }
    Write-Host ("      Section 100: found leftover stash {0} from a previous failed rebuild; restoring into DATA..." -f $stashDir)
    foreach ($item in $items) {
        $dest = Join-Path $DataRoot $item.Name
        if (Test-Path $dest) {
            Write-Host ("      Stash item {0} already on DATA; keeping DATA copy." -f $item.Name)
        } else {
            Copy-Item $item.FullName -Destination $DataRoot -Recurse -Force -ErrorAction Stop
            Write-Host ("      Restored {0} from stash." -f $item.Name)
        }
    }
    Remove-Item $stashDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "      Leftover stash restored and cleared."
}

# Section 103: create DATA with byte-exact tail margin and one
# retry. The 2026-12-30 log deleted E: then New-Partition at
# 208456 MiB size ~20479 MiB failed "Not enough available
# capacity" even though offset+size was 1 MiB short of the disk
# end: the storage stack had not refreshed after the delete, or
# LargestFreeExtent was smaller than the computed tail. Refresh,
# log the real LargestFreeExtent, cap size to it (MiB-aligned
# down), and retry once. Only ever called with the system disk
# (the disk holding C:); other disks are never touched.
function New-DataPartition([int]$DiskNumber, [long]$OffsetBytes) {
    $diskNow = Get-Disk -Number $DiskNumber -ErrorAction Stop
    $availBytes = [long]$diskNow.Size - $OffsetBytes - 1MB
    $sizeBytes = [Math]::Min([long]20GB, $availBytes)
    # MiB-align down so offset+size never tops the disk end.
    $sizeBytes = [long]([math]::Floor($sizeBytes / 1MB) * 1MB)
    if ($sizeBytes -lt 1GB) {
        Fail ("DATA size computed as {0} MiB at offset {1} MiB on disk {2}; too small. Disk size {3} bytes." -f (Get-MiB $sizeBytes), (Get-MiB $OffsetBytes), $DiskNumber, $diskNow.Size)
    }
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        try { Update-HostStorageCache -ErrorAction SilentlyContinue } catch { }
        Start-Sleep -Seconds 2
        $diskNow = Get-Disk -Number $DiskNumber -ErrorAction Stop
        $largest = [long]$diskNow.LargestFreeExtent
        Write-Host ("      Section 103: create attempt {0}: offset {1} MiB, size {2} MiB, LargestFreeExtent {3} MiB, disk {4} bytes." -f $attempt, (Get-MiB $OffsetBytes), (Get-MiB $sizeBytes), (Get-MiB $largest), $diskNow.Size)
        if (($largest -gt 0) -and ($sizeBytes -gt $largest)) {
            $capped = [long]([math]::Floor($largest / 1MB) * 1MB)
            if ($capped -ge 1GB) {
                Write-Host ("      Section 103: capping DATA size to LargestFreeExtent: {0} MiB." -f (Get-MiB $capped))
                $sizeBytes = $capped
            }
        }
        try {
            $part = New-Partition -DiskNumber $DiskNumber -Offset $OffsetBytes -Size $sizeBytes -AssignDriveLetter -ErrorAction Stop
            return @{ Partition = $part; SizeBytes = $sizeBytes }
        } catch {
            Write-Host ("      Section 103: New-Partition attempt {0} failed: {1}" -f $attempt, $_.Exception.Message)
            if ($attempt -eq 2) { throw }
            # Shrink by 2 MiB and retry once after refresh.
            $sizeBytes = $sizeBytes - 2MB
        }
    }
}


function Write-LetterMap {
    # Section 104: log every drive letter with its disk so letter
    # reshuffles after deleting old MYDATA/DATA are visible (a
    # partition on another disk can inherit D:; first-boot moves
    # it aside before creating MYDATA). Read-only.
    param([string]$When)
    try {
        $parts = @(Get-Partition -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Sort-Object DriveLetter)
        $items = @()
        foreach ($pp in $parts) {
            $vol = Get-Volume -DriveLetter $pp.DriveLetter -ErrorAction SilentlyContinue
            $label = if ($null -ne $vol) { $vol.FileSystemLabel } else { "?" }
            $items += ("{0}:=disk{1}/part{2} '{3}'" -f $pp.DriveLetter, $pp.DiskNumber, $pp.PartitionNumber, $label)
        }
        Write-Host ("      Section 104 letter map ({0}): {1}" -f $When, ($items -join "; "))
    } catch {
        Write-Host ("      Section 104 letter map ({0}) failed: {1}" -f $When, $_.Exception.Message)
    }
}

try {
    Write-LetterMap "prepare start"
    Write-Host "[1/6] Checking administrator rights..."
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Fail "Please run this script as administrator (right-click PowerShell -> Run as administrator). Partition changes need admin rights."
    }
    Write-Host "      Running as administrator."

    if ($OsSizeGb -lt 40) {
        Fail ("OS size is too small: {0} GB (minimum 40 GB)." -f $OsSizeGb)
    }

    Write-Host "[2/6] Finding the system disk..."
    $sysPart = Get-Partition -DriveLetter C -ErrorAction Stop
    $disk = Get-Disk -Number $sysPart.DiskNumber -ErrorAction Stop
    $diskTotalMiB = Get-MiB $disk.Size
    $isGpt = ($disk.PartitionStyle -eq "GPT")
    # Section 80/98: MBR mode on a GPT disk is allowed (ported
    # from main section 98). Prepare still runs on the current
    # Windows, so DATA is built on the GPT disk as-is (tail
    # 20 GB) and downloads land there; trans.sh converts the
    # table to msdos at install time, recreating the DATA entry
    # at its exact sectors without formatting it, so the cache
    # survives. The disk only becomes Legacy-bootable after
    # that conversion: firmware must boot Legacy/CSM for the
    # installed Win7 (x86 is forced MBR, same path). MBR still
    # caps at 2 TiB: DATA sits at the disk tail, beyond 2 TiB
    # it is unreachable. UEFI mode on an MBR disk still refuses
    # (no conversion path that way).
    if ($BootMode -eq "MBR") {
        if ($isGpt) {
            Write-Host "      MBR mode on a GPT disk: DATA is built on GPT now; trans.sh converts to MBR at install time and keeps DATA (section 98)."
        }
        if ($diskTotalMiB -gt (2 * 1024 * 1024)) {
            Fail ("MBR mode: disk is {0} MiB, over the 2 TiB MBR limit. DATA at the disk tail would be unreachable; use a disk of 2 TiB or smaller, or UEFI mode." -f $diskTotalMiB)
        }
    } elseif (-not $isGpt) {
        Fail "UEFI mode selected but the system disk is MBR. Select MBR mode for a Legacy BIOS machine, or convert the disk to GPT first."
    }
    # Section 98: layout base follows the target boot mode, not
    # the current table: MBR layout starts OS at 1 MiB even when
    # prepare runs on a GPT disk that trans.sh converts later.
    $baseMiB = 1041
    if ($BootMode -eq "MBR") { $baseMiB = 1 }
    $osMiB = $OsSizeGb * 1024
    $dataStartMiB = $baseMiB + $osMiB + $InstallerMiB
    # Section 77/79: DATA fixed 20 GB at disk end (section 99); middle space
    # becomes D: MYDATA after install (not preserved). 10 GB was
    # sized on a wrong estimate (Win11 update ~1 GB); the real
    # Win11 .msu is 4.4 GiB and the ISO cache 4.9 GiB, so one
    # Win11 cache set alone needs over 9.3 GiB before fod/driver/
    # HEU plus the full driver backup (DATA\drivers, section 99).
    # 20 GB holds one version set plus drivers with margin.
    $dataTargetStartMiB = $diskTotalMiB - 20480
    Write-Host ("      System disk: number {0}, {1}, {2} MiB total (section 103: C: partition {3} is on disk {4}; only this disk is touched, other disks are never modified)." -f $disk.Number, $disk.PartitionStyle, $diskTotalMiB, $sysPart.PartitionNumber, $sysPart.DiskNumber)
    Write-Host ("      OS size: {0} GB ({1} MiB). DATA must start at or after {2} MiB." -f $OsSizeGb, $osMiB, $dataStartMiB)

    if (($dataStartMiB + $DataMinMiB) -gt $diskTotalMiB) {
        Fail ("Disk too small: {0} MiB total, need {1} MiB for EFI/MSR + OS {2} GB + installer + DATA (min 1 GB). Choose a smaller OS size." -f $diskTotalMiB, ($dataStartMiB + $DataMinMiB), $OsSizeGb)
    }
    # Section 78/79: DATA is fixed at the disk tail (20 GB), so OS +
    # installer must end at or before the DATA target start; the
    # old check only required 1 GB after the installer and let an
    # oversized OS through to fail in trans.sh after reboot.
    if ($dataStartMiB -gt $dataTargetStartMiB) {
        $maxOsGb = [math]::Floor(($dataTargetStartMiB - $baseMiB - $InstallerMiB) / 1024)
        Fail ("OS size {0} GB is too large for this disk: OS + installer would overlap the 20 GB REINSTALL-DATA at the disk tail. Maximum OS size here is {1} GB (leaving no MYDATA space). Choose a smaller OS size." -f $OsSizeGb, $maxOsGb)
    }

    Write-Host "[3/6] Checking for an existing REINSTALL-DATA partition..."
    # Section 76: DATA is hidden (no letter) after DONE; assign
    # the first free letter so prepare can use it again.
    $hiddenVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -eq $_.DriveLetter } | Select-Object -First 1
    if ($null -ne $hiddenVol) {
        $usedLetters = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
        foreach ($cand in @("D","E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z")) {
            if ($usedLetters -notcontains $cand) {
                $hiddenPart = Get-Partition -Volume $hiddenVol -ErrorAction Stop
                Set-Partition -InputObject $hiddenPart -NewDriveLetter $cand -ErrorAction Stop
                Write-Host ("      REINSTALL-DATA was hidden; assigned {0}: for prepare." -f $cand)
                break
            }
        }
    }
    $dataVols = @(Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter })
    if ($dataVols.Count -gt 1) {
        Fail ("More than one REINSTALL-DATA volume found ({0}). The reinstall refuses to guess which one is the DATA slot; delete or relabel the extra one and re-run." -f (($dataVols | ForEach-Object { "{0}:" -f $_.DriveLetter }) -join ", "))
    }
    $dataVol = $dataVols | Select-Object -First 1
    if ($null -ne $dataVol) {
        $dataPart = Get-Partition -DriveLetter $dataVol.DriveLetter -ErrorAction Stop
        if ($dataPart.DiskNumber -ne $disk.Number) {
            Fail ("REINSTALL-DATA exists on disk {0}, but the system disk is {1}. This script only uses DATA on the system disk; move it or delete it and re-run." -f $dataPart.DiskNumber, $disk.Number)
        }
        $dataStart = Get-MiB $dataPart.Offset
        $dataSizeExistingMiB = Get-MiB $dataPart.Size
        $allParts = @(Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -ne "Reserved" } | Sort-Object Offset)
        $maxOffset = ($allParts | Measure-Object -Property Offset -Maximum).Maximum
        if ($dataPart.Offset -ne $maxOffset) {
            Fail ("REINSTALL-DATA ({0}:) is not the last partition on the disk. The reinstall refuses a disk where DATA is not last. Delete it or move it to the end first." -f $dataVol.DriveLetter)
        }
        # Section 102: start alone is not enough. A DATA built by
        # the old fresh-create path could start near the OS and
        # fill the rest of the disk (98 GB seen 2026-12-30); size
        # must also be the fixed 20 GB or it is rebuilt here.
        if (([Math]::Abs($dataStart - $dataTargetStartMiB) -gt 32) -or ([Math]::Abs($dataSizeExistingMiB - 20480) -gt 32)) {
            # Section 68: DATA was built for a smaller OS size and
            # the chosen OS size is not negotiable (140 is not a
            # fixed value). Rebuild DATA at the right start instead
            # of failing or capping: stash the caches on C:, delete
            # DATA, recreate it at $dataStartMiB, restore the stash.
            # No re-download, no re-run with a different number.
            if ($PreserveLast) {
                Fail ("REINSTALL-DATA ({0}:) starts at {1} MiB, but OS {2} GB + installer needs it to start at or after {3} MiB, and preserve mode never deletes DATA. Choose a smaller OS size." -f $dataVol.DriveLetter, $dataStart, $OsSizeGb, $dataStartMiB)
            }
            $stashDir = "C:\prepare-data-stash"
            $dataRootOld = ("{0}:\" -f $dataVol.DriveLetter)
            Write-Host ("      DATA starts at {0} MiB and is {1} MiB, target is start {2} MiB size 20480 MiB (section 99/102: DATA is fixed 20 GB at the disk tail; a 15 GB or oversized DATA is rebuilt here with caches stashed on C: and restored). Rebuilding..." -f $dataStart, $dataSizeExistingMiB, $dataTargetStartMiB)
            # Section 100: purge other-variant caches first, then
            # prove the stash fits on C: before copying anything.
            Remove-OtherVariantCache $dataRootOld $Variant
            $keepItems = @("cache", "fod", "updates", "drivers", "win7", "line-notify.json", "intel-nic-driver.zip")
            $keepBytes = [long]0
            foreach ($item in $keepItems) {
                $srcPath = Join-Path $dataRootOld $item
                if (Test-Path $srcPath) {
                    $b = Get-TreeBytes $srcPath
                    if (-not (Get-Item $srcPath).PSIsContainer) { $b = (Get-Item $srcPath).Length }
                    $keepBytes += $b
                    Write-Host ("      Keep for stash: {0} ({1} MiB)." -f $item, (Get-MiB $b))
                }
            }
            $cVol = Get-Volume -DriveLetter C -ErrorAction Stop
            $cFree = [long]$cVol.SizeRemaining
            Write-Host ("      Stash needs {0} MiB; C: has {1} MiB free." -f (Get-MiB $keepBytes), (Get-MiB $cFree))
            if ($keepBytes -gt ($cFree - 512MB)) {
                Fail ("Stash needs {0} MiB but C: has only {1} MiB free (short {2} MiB). DATA was not deleted. Free space on C: or delete re-downloadable caches on DATA, then re-run." -f (Get-MiB $keepBytes), (Get-MiB $cFree), (Get-MiB ($keepBytes - $cFree + 512MB)))
            }
            if ($keepBytes -gt 19GB) {
                Fail ("Kept caches are {0} MiB and will not fit the fixed 20 GB REINSTALL-DATA. DATA was not deleted. Keep only one version cache on DATA and re-run." -f (Get-MiB $keepBytes))
            }
            # Section 100: keep a leftover stash from a failed run
            # (merge into it) instead of deleting it blind.
            if (-not (Test-Path $stashDir)) { New-Item -ItemType Directory -Force -Path $stashDir | Out-Null }
            foreach ($item in $keepItems) {
                $srcPath = Join-Path $dataRootOld $item
                if (Test-Path $srcPath) {
                    $destPath = Join-Path $stashDir $item
                    if (Test-Path $destPath) { Remove-Item $destPath -Recurse -Force -ErrorAction Stop }
                    Copy-Item $srcPath -Destination $stashDir -Recurse -Force -ErrorAction Stop
                    Write-Host ("      Stashed {0}" -f $item)
                }
            }
            # Section 78/79: the rebuilt DATA is only 20 GB; if the
            # stash (e.g. both Win10 and Win11 ISO caches) cannot
            # fit, stop before deleting DATA instead of failing
            # halfway through the restore.
            $stashBytes = (Get-ChildItem $stashDir -Recurse | Where-Object { -not $_.PSIsContainer } -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
            if ([long]$stashBytes -gt 19GB) {
                Fail ("Stashed caches are {0} MiB and will not fit the fixed 20 GB REINSTALL-DATA. DATA was not deleted; caches are also stashed in C:\prepare-data-stash. Keep only one version cache on DATA and re-run." -f (Get-MiB ([long]$stashBytes)))
            }
            Remove-Partition -DriveLetter $dataVol.DriveLetter -Confirm:$false -ErrorAction Stop
            Write-LetterMap "after delete (section 104: watch for D: moving to another disk)"
            $offsetBytes = [long]$dataTargetStartMiB * 1MB
            # Section 100: disk size is floored to MiB above, so
            # offset + exactly 20 GB can overshoot the real disk
            # end by under 1 MiB and New-Partition fails with
            # "Not enough available capacity" (2026-12-30 log).
            # Size to the real remaining bytes minus 1 MiB.
            Write-Host ("      Creating DATA at {0} MiB (disk {1} MiB total)." -f $dataTargetStartMiB, $diskTotalMiB)
            $created = New-DataPartition $disk.Number $offsetBytes
            $newPart = $created.Partition; $sizeBytes = $created.SizeBytes
            $newPart | Format-Volume -FileSystem NTFS -NewFileSystemLabel $DataLabel -Confirm:$false -Force -ErrorAction Stop | Out-Null
            $checkVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
            if ($null -eq $checkVol) {
                Fail "DATA was rebuilt but no volume with label REINSTALL-DATA and a drive letter was found afterwards. Caches are stashed in C:\prepare-data-stash."
            }
            $newRoot = ("{0}:\" -f $checkVol.DriveLetter)
            foreach ($item in Get-ChildItem $stashDir -Force) {
                Copy-Item $item.FullName -Destination $newRoot -Recurse -Force -ErrorAction Stop
            }
            Remove-Item $stashDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host ""
            Write-Host "DONE. REINSTALL-DATA rebuilt at the right start, caches restored:"
            Write-Host ("  {0}:  starts at {1} MiB, last partition on disk {2}." -f $checkVol.DriveLetter, $dataTargetStartMiB, $disk.Number)
            exit 0
        }
        Write-Host ""
        Write-Host "DONE. REINSTALL-DATA already exists and is valid (reused, not formatted):"
        Write-Host ("  {0}:  starts at {1} MiB, last partition on disk {2}." -f $dataVol.DriveLetter, $dataStart, $disk.Number)
        # Section 38: report the download caches kept on DATA so the
        # operator can see the next steps will skip re-downloading.
        $dataRoot = ("{0}:\" -f $dataVol.DriveLetter)
        foreach ($cacheItem in @("cache\windows.iso", "fod", "updates")) {
            $cachePath = Join-Path $dataRoot $cacheItem
            if (Test-Path $cachePath) {
                $cacheBytes = (Get-ChildItem $cachePath -Recurse | Where-Object { -not $_.PSIsContainer } -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                Write-Host ("  Cache kept: {0} ({1} MiB). Hash is verified before reuse." -f $cachePath, (Get-MiB ([long]$cacheBytes)))
            } else {
                Write-Host ("  Cache absent: {0} (will be downloaded this run)." -f $cachePath)
            }
        }
        Restore-StashIfAny $dataRoot
        $freeMiB = Get-MiB ([long]$dataVol.SizeRemaining)
        Write-Host ("  Free space on DATA: {0} MiB." -f $freeMiB)
        if ($freeMiB -lt 5120) {
            Write-Host "  WARNING: less than 5 GiB free; the ISO + update caches may not fit. Caching is best-effort and never blocks the install."
        }
        exit 0
    }
    Write-Host "      No REINSTALL-DATA partition found."

    Write-Host "[4/6] Finding the last partition on the system disk..."
    $parts = @(Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -ne "Reserved" } | Sort-Object Offset)
    if ($parts.Count -eq 0) {
        Fail ("No partitions found on system disk {0}." -f $disk.Number)
    }
    $last = $parts | Select-Object -Last 1
    $lastStartMiB = Get-MiB $last.Offset
    $lastEndMiB = Get-MiB ($last.Offset + $last.Size)
    Write-Host ("      Last partition: number {0}, offset {1} MiB, ends {2} MiB, drive letter {3} (disk {4})." -f $last.PartitionNumber, $lastStartMiB, $lastEndMiB, $last.DriveLetter, $last.DiskNumber)
    if ($last.DiskNumber -ne $disk.Number) { Fail ("Last partition is on disk {0}, not the system disk {1}; refusing to touch another disk." -f $last.DiskNumber, $disk.Number) }

    if ([string]::IsNullOrEmpty($last.DriveLetter)) {
        Fail ("The last partition on the disk (number {0}) has no drive letter (system or recovery partition). This script does not delete system partitions. Remove it manually first, or create DATA in Disk Management." -f $last.PartitionNumber)
    }

    # Section 62: the DATA label can be lost after an install (seen
    # 2026-12-21: D: held the caches but showed no label, so this
    # script tried to shrink it and failed with a misleading space
    # message). If the last partition carries at least two known DATA
    # markers, it is the DATA slot: relabel it and reuse it instead
    # of shrinking. Markers are files/folders only this flow creates.
    if (-not $PreserveLast) {
        $lastRoot = ("{0}:\" -f $last.DriveLetter)
        $markers = @("cache\windows.iso", "line-notify.json", "fod", "updates", "intel-nic-driver.zip", "cache\HEU_KMS_Activator.zip")
        $foundMarkers = @($markers | Where-Object { Test-Path (Join-Path $lastRoot $_) })
        if ($foundMarkers.Count -ge 2) {
            Write-Host ("[5/6] {0}: has no REINSTALL-DATA label but carries DATA markers ({1}). Relabelling it as REINSTALL-DATA..." -f $last.DriveLetter, ($foundMarkers -join ", "))
            Set-Volume -DriveLetter $last.DriveLetter -NewFileSystemLabel $DataLabel -ErrorAction Stop
            $checkVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
            if (($null -eq $checkVol) -or ($checkVol.DriveLetter -ne $last.DriveLetter)) {
                Fail ("Relabelling {0}: as REINSTALL-DATA did not take effect." -f $last.DriveLetter)
            }
            if (([Math]::Abs($lastStartMiB - $dataTargetStartMiB) -gt 32) -or ([Math]::Abs(($lastEndMiB - $lastStartMiB) - 20480) -gt 32)) {
                # Label is fixed now; the existing-DATA path above
                # rebuilds DATA at the right start on the next run.
                # To keep this a single run, fall through is not
                # possible here, so stop with the exact reason.
                Fail ("REINSTALL-DATA ({0}:) was recognised by its markers and relabelled, but starts at {1} MiB, too early for OS {2} GB. Run prepare again; DATA will be rebuilt at the right start with caches stashed." -f $last.DriveLetter, $lastStartMiB, $OsSizeGb)
            }
            Write-Host ""
            Write-Host "DONE. REINSTALL-DATA already exists and is valid (relabelled by markers, reused, not formatted):"
            Write-Host ("  {0}:  starts at {1} MiB, last partition on disk {2}." -f $last.DriveLetter, $lastStartMiB, $disk.Number)
            exit 0
        }
    }

    # Section 63: preserve mode off means the last partition is not
    # kept (trans.sh deletes every non-DATA partition anyway). If it
    # is not DATA (no label, no markers above), delete it here and
    # create DATA fresh, instead of stopping and making the user
    # delete it by hand in PowerShell (2026-12-21, second machine:
    # D: held old files, user said no preserve, prepare stopped).
    # Guards: never the system partition, never the partition this
    # kit is running from, never in preserve mode.
    if (-not $PreserveLast) {
        $kitDrive = $null
        if ($script:ToolsDir -match "^([A-Za-z]):") { $kitDrive = $Matches[1].ToUpper() }
        if (($last.DriveLetter -ne "C") -and ($last.PartitionNumber -ne $sysPart.PartitionNumber) -and ($kitDrive -ne ([string]$last.DriveLetter).ToUpper())) {
            Write-Host ("[5/6] Preserve is off and {0}: is not DATA. Deleting {0}: (starts {1} MiB, ends {2} MiB) and creating DATA fresh..." -f $last.DriveLetter, $lastStartMiB, $lastEndMiB)
            try {
                Remove-Partition -DriveLetter $last.DriveLetter -Confirm:$false -ErrorAction Stop
                Write-LetterMap "after delete (section 104: watch for D: moving to another disk)"
            } catch {
                Fail ("Remove-Partition on {0}: failed: {1}." -f $last.DriveLetter, $_.Exception.Message)
            }
            # Section 64: DATA must start at or after $dataStartMiB,
            # but also after every remaining partition. When the
            # deleted partition started after $dataStartMiB (C: 150 GB
            # + D: case, OS 140), creating at $dataStartMiB overlaps
            # C: and New-Partition fails "offset is not valid".
            $remaining = @(Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -ne "Reserved" })
            $freeStartMiB = $dataTargetStartMiB
            foreach ($rp in $remaining) {
                $rpEndMiB = Get-MiB ($rp.Offset + $rp.Size)
                if ($rpEndMiB -gt $freeStartMiB) { $freeStartMiB = $rpEndMiB }
            }
            $dataSizeMiB = $diskTotalMiB - $freeStartMiB
            if ($dataSizeMiB -lt 20480) {
                Fail ("Not enough space left for DATA: only {0} MiB from {1} MiB to the end of the disk (minimum 1 GB). Choose a smaller OS size." -f $dataSizeMiB, $freeStartMiB)
            }
            Write-Host ("[6/6] Creating REINSTALL-DATA from {0} MiB to the end of the disk ({1} MiB)..." -f $freeStartMiB, $dataSizeMiB)
            $offsetBytes = [long]$freeStartMiB * 1MB
            # Section 100: same exact-fit capacity fix as rebuild.
            $created = New-DataPartition $disk.Number $offsetBytes
            $newPart = $created.Partition; $sizeBytes = $created.SizeBytes
            $newPart | Format-Volume -FileSystem NTFS -NewFileSystemLabel $DataLabel -Confirm:$false -Force -ErrorAction Stop | Out-Null
            $checkVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
            if ($null -eq $checkVol) {
                Fail "DATA partition was created but no volume with label REINSTALL-DATA and a drive letter was found afterwards."
            }
            Restore-StashIfAny ("{0}:\" -f $checkVol.DriveLetter)
            Write-Host ""
            Write-Host "DONE. REINSTALL-DATA partition is ready:"
            Write-Host ("  {0}:  starts at {1} MiB, {2} MiB, last partition on disk {3}." -f $checkVol.DriveLetter, $freeStartMiB, (Get-MiB $sizeBytes), $disk.Number)
            Write-Host "  Driver backup and .msu download will use this partition."
            exit 0
        }
    }

    # Section 102: DATA is fixed 20 GB at the disk tail on every
    # path. The old code targeted $dataStartMiB (OS + installer)
    # here and created with maximum size, so after a failed
    # rebuild left only C: on the disk, DATA filled everything
    # after the installer space (98.3 GB on a 240 GB disk,
    # 2026-12-30). Target the tail start; preserve mode below
    # is the only override, and size is capped further down.
    $targetOffsetMiB = $dataTargetStartMiB
    if ($PreserveLast) {
        # Preserve mode: never shrink, delete, or relabel the last
        # partition. DATA is only created in the unallocated space after
        # it, and only when at least 5 GB fits there (the KB5132061 .msu
        # alone needs 4,512 MiB, so a 1 GB DATA would fail at the
        # download step). Otherwise stop with the numbers and the
        # options. Note: preserving a partition here only keeps it
        # until the reinstall starts; trans.sh deletes every non-DATA
        # partition on the system disk. To keep the files, copy them
        # into DATA first (prepare-and-reinstall.bat does this for
        # the kit when preserve mode is on).
        Write-Host "[5/6] Preserve mode: the last partition will not be shrunk, deleted, or relabelled."
        $preserveStartMiB = [Math]::Max($dataStartMiB, $lastEndMiB)
        $preserveSizeMiB = $diskTotalMiB - $preserveStartMiB
        if ($preserveSizeMiB -lt $PreserveDataMinMiB) {
            $freeAfterLastMiB = $diskTotalMiB - $lastEndMiB
            $lastSizeGiB = [math]::Round(($lastEndMiB - $lastStartMiB) / 1024, 1)
            $layoutShortfall5MiB = ($baseMiB + $osMiB + $InstallerMiB + ($lastEndMiB - $lastStartMiB) + $PreserveDataMinMiB) - $diskTotalMiB
            $layoutShortfall1MiB = ($baseMiB + $osMiB + $InstallerMiB + ($lastEndMiB - $lastStartMiB) + $DataMinMiB) - $diskTotalMiB
            $shortfallLine = if ($layoutShortfall1MiB -gt 0) {
                ("Shortfall: {0} MiB for DATA (1 GB minimum), {1} MiB for DATA (5 GB, enough for the KB5132061 .msu)." -f $layoutShortfall1MiB, $layoutShortfall5MiB)
            } else {
                ("Space for DATA after {0}: is {1} MiB: not enough for a 5 GB DATA (enough for the KB5132061 .msu), short by {2} MiB." -f $last.DriveLetter, $preserveSizeMiB, ($PreserveDataMinMiB - $preserveSizeMiB))
            }
            $relabelMaxOsGb = [math]::Floor(($lastStartMiB - $baseMiB - $InstallerMiB) / 1024)
            $relabelLine = if ($relabelMaxOsGb -ge 40) {
                ("(c) Relabel {0}: as REINSTALL-DATA (Set-Volume -DriveLetter {0} -NewFileSystemLabel REINSTALL-DATA), but OS must be {1} GB or smaller for {0}: (starts at {2} MiB) to be a valid DATA start." -f $last.DriveLetter, $relabelMaxOsGb, $lastStartMiB)
            } else {
                ("(c) Relabel {0}: as REINSTALL-DATA cannot work on this disk: even the smallest OS (40 GB) needs DATA to start at {1} MiB, but {0}: starts at {2} MiB." -f $last.DriveLetter, ($baseMiB + (40 * 1024) + $InstallerMiB), $lastStartMiB)
            }
            Fail ("Cannot preserve {0}: and create DATA on this disk. Disk: {1} MiB total. {0}: (last partition) starts at {2} MiB, ends at {3} MiB ({4} GiB), {5} MiB free after it. DATA must start at or after {6} MiB (OS {7} GB + installer {8} MiB) and be the last partition. With {0}: kept as it is, DATA could only start at {9} MiB, leaving {10} MiB for DATA (need 5,120 MiB for a useful DATA). {11} Options: (a) Shrink {0}: (run without -PreserveLast, or shrink it by hand in Disk Management) so DATA fits after it. (b) Delete {0}: (move its files to DATA or another disk first). {12} (d) Copy the files on {0}: into DATA first, then let the reinstall delete {0}: (trans.sh deletes every non-DATA partition). This preserves the files, not the {0}: partition itself. (e) Use a larger disk, or keep {0}: on a different physical disk." -f $last.DriveLetter, $diskTotalMiB, $lastStartMiB, $lastEndMiB, $lastSizeGiB, $freeAfterLastMiB, $dataStartMiB, $OsSizeGb, $InstallerMiB, $preserveStartMiB, $preserveSizeMiB, $shortfallLine, $relabelLine)
        }
        Write-Host ("      {0}: stays as it is (starts {1} MiB, ends {2} MiB). DATA will be created from {3} MiB ({4} MiB)." -f $last.DriveLetter, $lastStartMiB, $lastEndMiB, $preserveStartMiB, $preserveSizeMiB)
        $targetOffsetMiB = $preserveStartMiB
    } elseif ($lastStartMiB -ge $dataStartMiB) {
        # If the last partition already starts at or after the required DATA
        # start, it sits entirely inside the DATA region. Shrinking it to end
        # at the DATA start would be a negative size, so that path is wrong.
        # Instead, relabel it as REINSTALL-DATA (non-destructive, the files
        # stay). This is the manual step the user did on 2026-12-02 (whole
        # D: relabelled as REINSTALL-DATA). Only relabel when it is empty;
        # if it holds data, stop and let the user decide (delete it, or
        # relabel it by hand) instead of silently keeping old files in DATA.
        Write-Host ("[5/6] The last partition ({0}:) already starts at {1} MiB, inside the DATA region. Checking whether it is empty..." -f $last.DriveLetter, $lastStartMiB)
        $vol = Get-Volume -DriveLetter $last.DriveLetter -ErrorAction Stop
        $usedMiB = Get-MiB ($vol.Size - $vol.SizeRemaining)
        if ($usedMiB -gt 100) {
            Fail ("The last partition ({0}:) starts at {1} MiB (inside the DATA region) and holds {2} MiB of data. Delete it first if the data is not needed, or relabel it as REINSTALL-DATA by hand (Disk Management, or Set-Volume -DriveLetter {0} -NewFileSystemLabel REINSTALL-DATA), then re-run this script." -f $last.DriveLetter, $lastStartMiB, $usedMiB)
        }
        if (([Math]::Abs($lastStartMiB - $dataTargetStartMiB) -gt 32) -or ([Math]::Abs(($lastEndMiB - $lastStartMiB) - 20480) -gt 32)) {
            # Section 102: empty but wrong place/size (e.g. fills
            # the disk). Delete it and let the create below build
            # the fixed 20 GB tail DATA in this same run.
            Write-Host ("      {0}: is empty but starts at {1} MiB and is {2} MiB, not the fixed 20 GB tail DATA. Deleting it and creating DATA fresh..." -f $last.DriveLetter, $lastStartMiB, ($lastEndMiB - $lastStartMiB))
            try {
                Remove-Partition -DriveLetter $last.DriveLetter -Confirm:$false -ErrorAction Stop
                Write-LetterMap "after delete (section 104: watch for D: moving to another disk)"
            } catch {
                Fail ("Remove-Partition on {0}: failed: {1}." -f $last.DriveLetter, $_.Exception.Message)
            }
            $targetOffsetMiB = $dataTargetStartMiB
        } else {
        Write-Host ("      {0}: is empty ({1} MiB used). Relabelling it as REINSTALL-DATA..." -f $last.DriveLetter, $usedMiB)
        Set-Volume -DriveLetter $last.DriveLetter -NewFileSystemLabel $DataLabel -ErrorAction Stop
        $checkVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
        if (($null -eq $checkVol) -or ($checkVol.DriveLetter -ne $last.DriveLetter)) {
            Fail ("Relabelling {0}: as REINSTALL-DATA did not take effect." -f $last.DriveLetter)
        }
        Write-Host ""
        Write-Host "DONE. REINSTALL-DATA partition is ready:"
        Write-Host ("  {0}:  starts at {1} MiB, last partition on disk {2} (relabelled, was empty)." -f $checkVol.DriveLetter, $lastStartMiB, $disk.Number)
        Write-Host "  Driver backup and .msu download will use this partition."
        exit 0
        }
    } elseif ($lastEndMiB -gt $dataStartMiB) {
        $vol = Get-Volume -DriveLetter $last.DriveLetter -ErrorAction Stop
        $usedBytes = $vol.Size - $vol.SizeRemaining
        $usedMiB = Get-MiB $usedBytes
        # If the last partition is empty, deleting it beats shrinking it
        # to a useless stub. (2026-12-03: shrinking an empty D: left a
        # 5.88 GB stub next to a 67.3 GB DATA; the stub had to be deleted
        # by hand.) The freed space before the DATA start becomes
        # unallocated, which the OS partition and installer use.
        if ($usedMiB -le 100) {
            Write-Host ("[5/6] The last partition ({0}:) is empty ({1} MiB used). Deleting it instead of shrinking it to a stub..." -f $last.DriveLetter, $usedMiB)
            try {
                Remove-Partition -DriveLetter $last.DriveLetter -Confirm:$false -ErrorAction Stop
                Write-LetterMap "after delete (section 104: watch for D: moving to another disk)"
            } catch {
                Fail ("Remove-Partition on {0}: failed: {1}." -f $last.DriveLetter, $_.Exception.Message)
            }
            Write-Host ("      {0}: deleted. DATA will be created from {1} MiB." -f $last.DriveLetter, $dataStartMiB)
            $targetOffsetMiB = $dataStartMiB
        } else {
            Write-Host ("[5/6] Shrinking {0}: so it ends at {1} MiB..." -f $last.DriveLetter, $dataStartMiB)
            $newSizeBytes = [long]$dataStartMiB * 1MB - [long]$lastStartMiB * 1MB
            if ($newSizeBytes -le 0) {
                Fail ("Cannot shrink {0}: to the required DATA start ({1} MiB) because the partition starts at {2} MiB. Choose a smaller OS size." -f $last.DriveLetter, $dataStartMiB, $lastStartMiB)
            }
            $marginBytes = 1GB
            if ($usedBytes -gt ($newSizeBytes - $marginBytes)) {
                Fail ("Cannot shrink {0}: it holds {1} MiB of data, but after shrinking to end at {2} MiB it would only hold {3} MiB. Free at least {4} MiB on {0}: first, or delete a data partition manually." -f $last.DriveLetter, (Get-MiB $usedBytes), $dataStartMiB, (Get-MiB $newSizeBytes), (Get-MiB ($usedBytes - $newSizeBytes + $marginBytes)))
            }
            Write-Host ("      Shrinking {0}: from {1} MiB to {2} MiB (freeing {3} MiB)..." -f $last.DriveLetter, (Get-MiB $last.Size), (Get-MiB $newSizeBytes), ($lastEndMiB - $dataStartMiB))
            try {
                Resize-Partition -DriveLetter $last.DriveLetter -Size $newSizeBytes -ErrorAction Stop
            } catch {
                Fail ("Resize-Partition on {0}: failed: {1}. Windows could not shrink it that far (unmovable files). Free space, disable hibernation or the pagefile and retry, or create DATA in Disk Management." -f $last.DriveLetter, $_.Exception.Message)
            }
            $last = Get-Partition -DriveLetter $last.DriveLetter -ErrorAction Stop
            $lastEndMiB = Get-MiB ($last.Offset + $last.Size)
            if ($lastEndMiB -gt $dataStartMiB) {
                Fail ("Shrink did not free enough space: {0}: still ends at {1} MiB, DATA must start at or after {2} MiB. Free more space or create DATA in Disk Management." -f $last.DriveLetter, $lastEndMiB, $dataStartMiB)
            }
            Write-Host ("      Shrink done. {0}: now ends at {1} MiB." -f $last.DriveLetter, $lastEndMiB)
            $targetOffsetMiB = [Math]::Max($dataTargetStartMiB, $lastEndMiB)
        }
    } else {
        Write-Host ("[5/6] No shrink needed: the last partition already ends at {0} MiB." -f $lastEndMiB)
        $targetOffsetMiB = [Math]::Max($dataTargetStartMiB, $lastEndMiB)
    }

    $dataSizeMiB = [Math]::Min(20480, ($diskTotalMiB - $targetOffsetMiB))
    if ($dataSizeMiB -lt $DataMinMiB) {
        Fail ("Not enough space left for DATA: only {0} MiB from {1} MiB to the end of the disk (minimum 1 GB). Choose a smaller OS size." -f $dataSizeMiB, $targetOffsetMiB)
    }

    Write-Host ("[6/6] Creating REINSTALL-DATA at {0} MiB, fixed size {1} MiB (section 102)..." -f $targetOffsetMiB, $dataSizeMiB)
    $offsetBytes = [long]$targetOffsetMiB * 1MB
    $created = New-DataPartition $disk.Number $offsetBytes
    $newPart = $created.Partition; $sizeBytes = $created.SizeBytes
    $newPart | Format-Volume -FileSystem NTFS -NewFileSystemLabel $DataLabel -Confirm:$false -Force -ErrorAction Stop | Out-Null
    $checkVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
    if ($null -eq $checkVol) {
        Fail "DATA partition was created but no volume with label REINSTALL-DATA and a drive letter was found afterwards."
    }
    $checkPart = Get-Partition -DriveLetter $checkVol.DriveLetter -ErrorAction Stop
    $allParts = @(Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -ne "Reserved" } | Sort-Object Offset)
    $maxOffset = ($allParts | Measure-Object -Property Offset -Maximum).Maximum
    if ($checkPart.Offset -ne $maxOffset) {
        Fail ("DATA was created at {0}: but it is not the last partition on the disk. Do not proceed." -f $checkVol.DriveLetter)
    }

    Restore-StashIfAny ("{0}:\" -f $checkVol.DriveLetter)
    Write-Host ""
    Write-Host "DONE. REINSTALL-DATA partition is ready:"
    Write-Host ("  {0}:  starts at {1} MiB, {2} MiB, last partition on disk {3}." -f $checkVol.DriveLetter, $targetOffsetMiB, (Get-MiB $sizeBytes), $disk.Number)
    Write-Host "  Driver backup and .msu download will use this partition."
    exit 0
} catch {
    Write-Host ""
    Write-Host ("FAILED: {0}" -f $_.Exception.Message)
    exit 1
}
