# backup-preserved-d.ps1
# Copies the contents of the preserved partition into REINSTALL-DATA
# before the reinstall, because trans.sh deletes every non-DATA
# partition on the system disk when it installs. Only the files copied
# into DATA survive the reinstall; the preserved partition itself does
# not.
#
# Run this on the target machine, in an elevated PowerShell window,
# AFTER build-data-partition.ps1 -PreserveLast has created DATA and
# BEFORE reinstall.bat runs (the prepare-and-reinstall.bat orchestrator
# calls it in that order):
#   powershell -ExecutionPolicy Bypass -File tools\backup-preserved-d.ps1 -KitPath D:\prepare-reinstall-kit
#
# What it does:
#   1. Finds the REINSTALL-DATA volume (by label) and the drive the kit
#      sits on (from -KitPath).
#   2. Copies the kit folder into DATA:\preserved-D\<kit folder name>
#      with robocopy /MIR, then verifies the copy by comparing file
#      count and total bytes between source and destination.
#   3. With -WholeDrive, copies the whole preserved drive instead
#      (into DATA:\preserved-D\), after checking that DATA has enough
#      free space. The whole-drive copy includes the kit, so the
#      kit-only copy is skipped in that case. System folders that even
#      an administrator cannot read (System Volume Information,
#      $RECYCLE.BIN, Recovery) are excluded from both the copy and the
#      verification count.
#   4. Never copies the system drive (C:) as a whole drive, and never
#      copies DATA into itself (if the kit already sits on DATA, there
#      is nothing to back up).
#
# Exit codes: 0 = copy verified (or nothing to copy); 1 = failed.
# All output is in English. This script is pure ASCII with CRLF endings.

param(
    [Parameter(Mandatory = $true)]
    [string]$KitPath,
    [switch]$WholeDrive
)
$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")

$ErrorActionPreference = "Stop"

$DataLabel = "REINSTALL-DATA"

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

function Get-FileStats([string]$Path, [string[]]$ExcludeTopDirs) {
    $files = @(Get-ChildItem -Path $Path -Recurse -Force | Where-Object { -not $_.PSIsContainer } -ErrorAction Stop)
    $count = 0
    $bytes = 0
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($Path.Length).TrimStart("\")
        # Only exclude files inside an excluded top-level folder; a file
        # sitting directly in the source root is never excluded, even if
        # its name happens to match an excluded folder name.
        if ($rel -like "*\*") {
            $top = ($rel -split "\\")[0]
            if ($ExcludeTopDirs -contains $top) { continue }
        }
        $count++
        $bytes += $f.Length
    }
    return @{ Count = $count; Bytes = $bytes }
}

function Copy-WithVerify([string]$Source, [string]$Destination, [string]$What, [string[]]$ExcludeTopDirs) {
    $srcFull = (Resolve-Path -LiteralPath $Source).Path
    Write-Log ("Copying {0} from {1} to {2} ..." -f $What, $srcFull, $Destination)
    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -ItemType Directory -Path $Destination -Force -ErrorAction Stop | Out-Null
    }
    # A drive root as a robocopy source must not end with a quoted
    # backslash (cmdline parsing turns \" into an escaped quote); use
    # the "D:\." form instead.
    $sourceArg = $srcFull
    if ($sourceArg -match '^[A-Za-z]:\\$') { $sourceArg = $sourceArg + "." }
    $robocopyArgs = @($sourceArg, $Destination, "/MIR", "/R:2", "/W:5", "/NP", "/NFL", "/NDL")
    if ($ExcludeTopDirs.Count -gt 0) {
        $robocopyArgs += "/XD"
        foreach ($d in $ExcludeTopDirs) { $robocopyArgs += $d }
    }
    robocopy @robocopyArgs
    if ($LASTEXITCODE -ge 8) {
        Fail ("robocopy failed for {0} (exit code {1}). See the robocopy output above." -f $What, $LASTEXITCODE)
    }
    $srcStats = Get-FileStats $srcFull $ExcludeTopDirs
    $dstStats = Get-FileStats $Destination $ExcludeTopDirs
    if (($srcStats.Count -ne $dstStats.Count) -or ($srcStats.Bytes -ne $dstStats.Bytes)) {
        Fail ("Copy verification failed for {0}: source has {1} files ({2} bytes), destination has {3} files ({4} bytes)." -f $What, $srcStats.Count, $srcStats.Bytes, $dstStats.Count, $dstStats.Bytes)
    }
    Write-Log ("Verified {0}: {1} files, {2} bytes." -f $What, $dstStats.Count, $dstStats.Bytes)
}

try {
    Write-Host "[1/3] Finding REINSTALL-DATA and the kit drive..."
    $dataVol = Get-Volume -FileSystemLabel $DataLabel -ErrorAction SilentlyContinue | Where-Object { $null -ne $_.DriveLetter } | Select-Object -First 1
    if ($null -eq $dataVol) {
        Fail "No volume with label REINSTALL-DATA was found. Run build-data-partition.ps1 first."
    }
    $dataDrive = $dataVol.DriveLetter
    if (-not (Test-Path -LiteralPath $KitPath)) {
        Write-Host ("      Kit folder not found at {0}. Nothing to back up." -f $KitPath)
        exit 0
    }
    $kitFull = (Resolve-Path -LiteralPath $KitPath).Path
    $kitDrive = (Split-Path -Qualifier $kitFull).TrimEnd(":")
    $kitName = (Get-Item -LiteralPath $kitFull).Name
    if ($kitDrive -eq $dataDrive) {
        Write-Host ("      The kit already sits on DATA ({0}:). Nothing to back up." -f $dataDrive)
        exit 0
    }
    $destRoot = ("{0}:\preserved-D" -f $dataDrive)
    Write-Host ("      DATA drive: {0}:. Kit: {1} (drive {2}:)." -f $dataDrive, $kitFull, $kitDrive)

    if ($WholeDrive) {
        if ($kitDrive -eq "C") {
            Fail "The kit sits on C:, the system drive. The whole-drive copy only works for a data drive (for example D:). Copy the files you need into DATA by hand, or move the kit to the data drive first."
        }
        Write-Host "[2/3] Copying the whole preserved drive into DATA..."
        $srcVol = Get-Volume -DriveLetter $kitDrive -ErrorAction Stop
        $usedBytes = $srcVol.Size - $srcVol.SizeRemaining
        $dataVolNow = Get-Volume -DriveLetter $dataDrive -ErrorAction Stop
        if ($usedBytes -gt $dataVolNow.SizeRemaining) {
            Fail ("Not enough free space on DATA ({0}:): the preserved drive ({1}:) holds {2} MiB, but DATA has only {3} MiB free." -f $dataDrive, $kitDrive, (Get-MiB $usedBytes), (Get-MiB $dataVolNow.SizeRemaining))
        }
        Copy-WithVerify ("{0}:\" -f $kitDrive) $destRoot ("the whole {0}: drive" -f $kitDrive) @("System Volume Information", '$RECYCLE.BIN', "Recovery")
    } else {
        Write-Host "[2/3] Copying the kit folder into DATA..."
        Copy-WithVerify $kitFull ("{0}\{1}" -f $destRoot, $kitName) "the kit folder" @()
    }

    Write-Host "[3/3] Done."
    Write-Host ("      Preserved contents are in {0}:\preserved-D\." -f $dataDrive)
    Write-Host ("      WARNING: trans.sh will delete the {0}: partition during the reinstall. Take the files back from DATA after the reinstall." -f $kitDrive)
    exit 0
} catch {
    Write-Host ""
    Write-Host ("FAILED: {0}" -f $_.Exception.Message)
    exit 1
}
