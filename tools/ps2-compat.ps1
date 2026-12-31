# ps2-compat.ps1 (Section 108, Win7 branch)
# PowerShell 2.0 compatibility layer for the prepare scripts.
# The prepare host may itself be Windows 7 (PowerShell 2.0, no
# Storage module, no Invoke-WebRequest, no Compress-Archive).
# Every shim below is defined ONLY when the real cmdlet is
# missing, so on Win10/11 nothing changes. Storage shims are
# backed by WMI (Win32_DiskDrive / Win32_DiskPartition /
# Win32_LogicalDisk) for reads and diskpart.exe for writes.
# Pure ASCII, CRLF. Dot-source from each prepare script:
#   . (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "ps2-compat.ps1")

# TLS 1.2 for WebClient/HttpWebRequest on Win7 (needs KB3140245;
# the numeric cast works even where the enum member is absent).
try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]3072 } catch { }

function Compat-AllPartitions {
    $letters = @{}
    $links = @(Get-WmiObject Win32_LogicalDiskToPartition -ErrorAction SilentlyContinue)
    foreach ($l in $links) {
        $ant = [string]$l.Antecedent
        $dep = [string]$l.Dependent
        $diskNo = $null; $partNo = $null; $letter = $null
        if ($ant -match 'Disk #(\d+), Partition #(\d+)') { $diskNo = $Matches[1]; $partNo = $Matches[2] }
        if ($dep -match '"([A-Za-z]):"') { $letter = $Matches[1] }
        if ($null -ne $diskNo -and $null -ne $letter) {
            $letters[("{0},{1}" -f $diskNo, $partNo)] = $letter
        }
    }
    $out = @()
    $parts = @(Get-WmiObject Win32_DiskPartition -ErrorAction SilentlyContinue)
    foreach ($p in $parts) {
        $type = "IFS"
        $wmiType = [string]$p.Type
        if ($wmiType -match "Reserved|MSR") { $type = "Reserved" }
        elseif ($wmiType -match "System|EFI") { $type = "System" }
        elseif ($wmiType -match "Recovery") { $type = "Recovery" }
        elseif ($wmiType -match "Extended") { $type = "Extended" }
        $key = ("{0},{1}" -f $p.DiskIndex, $p.Index)
        $letter = $null
        if ($letters.ContainsKey($key)) { $letter = [char]$letters[$key] }
        $obj = New-Object PSObject
        $obj | Add-Member NoteProperty DiskNumber ([int]$p.DiskIndex)
        $obj | Add-Member NoteProperty PartitionNumber ([int]$p.Index + 1)
        $obj | Add-Member NoteProperty DriveLetter $letter
        $obj | Add-Member NoteProperty Offset ([long]$p.StartingOffset)
        $obj | Add-Member NoteProperty Size ([long]$p.Size)
        $obj | Add-Member NoteProperty Type $type
        $out += $obj
    }
    return $out
}

function Compat-InvokeDiskpart {
    param([string[]]$Lines)
    $tmp = Join-Path $env:TEMP ("diskpart-{0}.txt" -f [guid]::NewGuid().ToString("N"))
    Set-Content -LiteralPath $tmp -Value $Lines -Encoding Ascii
    try {
        $out = & diskpart.exe /s $tmp 2>&1 | Out-String
        if ($out -match "DiskPart has encountered an error|DiskPart.*error") {
            throw ("diskpart failed: {0}" -f (($out -replace "\s+", " ").Trim()))
        }
        return $out
    } finally {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }
}

if (-not (Get-Command Get-Volume -ErrorAction SilentlyContinue)) {
    function Get-Volume {
        param([string]$DriveLetter, [string]$FileSystemLabel)
        $vols = @(Get-WmiObject Win32_LogicalDisk -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveType -eq 3 -or $_.DriveType -eq 2 })
        foreach ($v in $vols) {
            $letter = [char]([string]$v.DeviceID).Substring(0, 1)
            if ($DriveLetter -and ([string]$letter -ne $DriveLetter)) { continue }
            if ($FileSystemLabel -and ([string]$v.VolumeName -ne $FileSystemLabel)) { continue }
            $obj = New-Object PSObject
            $obj | Add-Member NoteProperty DriveLetter $letter
            $obj | Add-Member NoteProperty FileSystemLabel ([string]$v.VolumeName)
            $obj | Add-Member NoteProperty Size ([long]$v.Size)
            $obj | Add-Member NoteProperty SizeRemaining ([long]$v.FreeSpace)
            $obj
        }
    }
}

if (-not (Get-Command Get-Partition -ErrorAction SilentlyContinue)) {
    function Get-Partition {
        param([string]$DriveLetter, [int]$DiskNumber = -1, $Volume)
        if ($null -ne $Volume -and $null -ne $Volume.DriveLetter) {
            $DriveLetter = [string]$Volume.DriveLetter
        }
        $all = @(Compat-AllPartitions)
        foreach ($p in $all) {
            if ($DiskNumber -ge 0 -and $p.DiskNumber -ne $DiskNumber) { continue }
            if ($DriveLetter -and ([string]$p.DriveLetter -ne $DriveLetter)) { continue }
            $p
        }
    }
}

if (-not (Get-Command Get-Disk -ErrorAction SilentlyContinue)) {
    function Get-Disk {
        param([int]$Number = -1, [Parameter(ValueFromPipeline = $true)]$InputObject)
        process {
            $want = $Number
            if ($null -ne $InputObject -and $null -ne $InputObject.DiskNumber) {
                $want = [int]$InputObject.DiskNumber
            }
            $drives = @(Get-WmiObject Win32_DiskDrive -ErrorAction SilentlyContinue)
            foreach ($d in $drives) {
                if ($want -ge 0 -and [int]$d.Index -ne $want) { continue }
                $parts = @(Compat-AllPartitions | Where-Object { $_.DiskNumber -eq [int]$d.Index } |
                    Sort-Object Offset)
                $style = "MBR"
                $wmiParts = @(Get-WmiObject Win32_DiskPartition -ErrorAction SilentlyContinue |
                    Where-Object { $_.DiskIndex -eq [int]$d.Index })
                foreach ($wp in $wmiParts) {
                    if ([string]$wp.Type -match "^GPT") { $style = "GPT" }
                }
                $alloc = [long]0
                $largest = [long]0
                $cursor = [long]0
                foreach ($p in $parts) {
                    $alloc += [long]$p.Size
                    $gap = [long]$p.Offset - $cursor
                    if ($gap -gt $largest) { $largest = $gap }
                    $end = [long]$p.Offset + [long]$p.Size
                    if ($end -gt $cursor) { $cursor = $end }
                }
                $tail = [long]$d.Size - $cursor
                if ($tail -gt $largest) { $largest = $tail }
                $obj = New-Object PSObject
                $obj | Add-Member NoteProperty Number ([int]$d.Index)
                $obj | Add-Member NoteProperty Size ([long]$d.Size)
                $obj | Add-Member NoteProperty PartitionStyle $style
                $obj | Add-Member NoteProperty AllocatedSize $alloc
                $obj | Add-Member NoteProperty LargestFreeExtent $largest
                $obj
            }
        }
    }
}

if (-not (Get-Command New-Partition -ErrorAction SilentlyContinue)) {
    function New-Partition {
        param([int]$DiskNumber, [long]$Offset, [long]$Size, [switch]$AssignDriveLetter)
        $used = @()
        foreach ($v in @(Get-WmiObject Win32_LogicalDisk -ErrorAction SilentlyContinue)) {
            $used += ([string]$v.DeviceID).Substring(0, 1).ToUpper()
        }
        $letter = $null
        foreach ($cand in @("E","F","G","H","I","J","K","L","M","N","O","P","Q","R","S","T","U","V","W","X","Y","Z","D")) {
            if ($used -notcontains $cand) { $letter = $cand; break }
        }
        $offsetKb = [long][math]::Floor($Offset / 1KB)
        $sizeMb = [long][math]::Floor($Size / 1MB)
        $lines = @(
            ("select disk {0}" -f $DiskNumber),
            ("create partition primary offset={0} size={1}" -f $offsetKb, $sizeMb)
        )
        if ($AssignDriveLetter -and $null -ne $letter) {
            $lines += ("assign letter={0}" -f $letter)
        }
        Compat-InvokeDiskpart $lines | Out-Null
        Start-Sleep -Seconds 2
        $created = @(Compat-AllPartitions | Where-Object {
            $_.DiskNumber -eq $DiskNumber -and [math]::Abs([long]$_.Offset - $Offset) -lt 2MB
        } | Select-Object -First 1)
        if ($created.Count -eq 0) { throw "New-Partition (diskpart) did not create the partition." }
        return $created[0]
    }
}

if (-not (Get-Command Remove-Partition -ErrorAction SilentlyContinue)) {
    function Remove-Partition {
        param([string]$DriveLetter, [switch]$Confirm)
        $part = @(Compat-AllPartitions | Where-Object { [string]$_.DriveLetter -eq $DriveLetter } |
            Select-Object -First 1)
        if ($part.Count -eq 0) { throw ("Remove-Partition: no partition with letter {0}." -f $DriveLetter) }
        $p = $part[0]
        Compat-InvokeDiskpart @(
            ("select disk {0}" -f $p.DiskNumber),
            ("select partition {0}" -f $p.PartitionNumber),
            "delete partition override"
        ) | Out-Null
        Start-Sleep -Seconds 2
    }
}

if (-not (Get-Command Set-Partition -ErrorAction SilentlyContinue)) {
    function Set-Partition {
        param($InputObject, [string]$NewDriveLetter)
        Compat-InvokeDiskpart @(
            ("select disk {0}" -f $InputObject.DiskNumber),
            ("select partition {0}" -f $InputObject.PartitionNumber),
            ("assign letter={0}" -f $NewDriveLetter)
        ) | Out-Null
        Start-Sleep -Seconds 1
    }
}

if (-not (Get-Command Resize-Partition -ErrorAction SilentlyContinue)) {
    function Resize-Partition {
        param([string]$DriveLetter, [long]$Size)
        $part = @(Compat-AllPartitions | Where-Object { [string]$_.DriveLetter -eq $DriveLetter } |
            Select-Object -First 1)
        if ($part.Count -eq 0) { throw ("Resize-Partition: no partition with letter {0}." -f $DriveLetter) }
        $p = $part[0]
        $shrinkMb = [long][math]::Floor(([long]$p.Size - $Size) / 1MB)
        if ($shrinkMb -le 0) { throw "Resize-Partition shim only shrinks." }
        Compat-InvokeDiskpart @(
            ("select disk {0}" -f $p.DiskNumber),
            ("select partition {0}" -f $p.PartitionNumber),
            ("shrink desired={0}" -f $shrinkMb)
        ) | Out-Null
        Start-Sleep -Seconds 2
    }
}

if (-not (Get-Command Format-Volume -ErrorAction SilentlyContinue)) {
    function Format-Volume {
        param(
            [Parameter(ValueFromPipeline = $true)]$InputObject,
            [string]$FileSystem = "NTFS",
            [string]$NewFileSystemLabel,
            [switch]$Confirm,
            [switch]$Force
        )
        process {
            $letter = [string]$InputObject.DriveLetter
            if ([string]::IsNullOrEmpty($letter)) { throw "Format-Volume shim needs a drive letter." }
            $out = & format.com ("{0}:" -f $letter) ("/FS:{0}" -f $FileSystem) ("/V:{0}" -f $NewFileSystemLabel) /Q /Y 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) { throw ("format.com failed: {0}" -f (($out -replace "\s+", " ").Trim())) }
        }
    }
}

if (-not (Get-Command Set-Volume -ErrorAction SilentlyContinue)) {
    function Set-Volume {
        param([string]$DriveLetter, [string]$NewFileSystemLabel)
        & label.exe ("{0}:" -f $DriveLetter) $NewFileSystemLabel | Out-Null
        if ($LASTEXITCODE -ne 0) { throw ("label.exe failed for {0}:." -f $DriveLetter) }
    }
}

if (-not (Get-Command Update-HostStorageCache -ErrorAction SilentlyContinue)) {
    function Update-HostStorageCache { Start-Sleep -Seconds 1 }
}

if (-not (Get-Command Get-CimInstance -ErrorAction SilentlyContinue)) {
    function Get-CimInstance {
        param([Parameter(Position = 0)][string]$ClassName)
        Get-WmiObject $ClassName
    }
}

if (-not (Get-Command Get-NetAdapter -ErrorAction SilentlyContinue)) {
    function Get-NetAdapter {
        param([switch]$Physical)
        $adapters = @(Get-WmiObject Win32_NetworkAdapter -ErrorAction SilentlyContinue |
            Where-Object { $_.PhysicalAdapter -eq $true })
        foreach ($a in $adapters) {
            $status = "Disconnected"
            if ($a.NetConnectionStatus -eq 2) { $status = "Up" }
            $obj = New-Object PSObject
            $obj | Add-Member NoteProperty InterfaceDescription ([string]$a.Name)
            $obj | Add-Member NoteProperty Status $status
            $obj | Add-Member NoteProperty PNPDeviceID ([string]$a.PNPDeviceID)
            $obj | Add-Member NoteProperty NetConnectionID ([string]$a.NetConnectionID)
            $obj
        }
    }
}

if (-not (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue)) {
    function Get-PnpDevice {
        param([string]$Class, [string]$Status)
        $devs = @(Get-WmiObject Win32_PnPEntity -ErrorAction SilentlyContinue)
        foreach ($d in $devs) {
            # Section 110: Win32_PnPEntity.PNPClass exists only on
            # Win8+; on Win7 it is empty and filtering on it dropped
            # every device. Only filter when the property has a value.
            if ($Class -and $d.PNPClass -and ([string]$d.PNPClass -ne $Class)) { continue }
            if ($Status -and ([string]$d.Status -ne $Status)) { continue }
            $obj = New-Object PSObject
            $obj | Add-Member NoteProperty FriendlyName ([string]$d.Name)
            $obj | Add-Member NoteProperty InstanceId ([string]$d.DeviceID)
            $obj
        }
    }
}

if (-not (Get-Command Invoke-WebRequest -ErrorAction SilentlyContinue)) {
    function Invoke-WebRequest {
        param(
            [string]$Uri,
            [string]$OutFile,
            [switch]$UseBasicParsing,
            [int]$TimeoutSec = 0,
            [string]$Method = "GET",
            [hashtable]$Headers
        )
        $req = [System.Net.HttpWebRequest]::Create($Uri)
        $req.Method = $Method
        $req.UserAgent = "Mozilla/5.0"
        if ($TimeoutSec -gt 0) { $req.Timeout = $TimeoutSec * 1000 }
        if ($null -ne $Headers) {
            foreach ($k in $Headers.Keys) { $req.Headers.Add($k, [string]$Headers[$k]) }
        }
        if ($Method -eq "PUT" -or $Method -eq "POST") { $req.ContentLength = 0 }
        $resp = $req.GetResponse()
        try {
            $headersOut = @{}
            foreach ($k in $resp.Headers.AllKeys) { $headersOut[$k] = $resp.Headers[$k] }
            $content = ""
            if ($Method -ne "HEAD") {
                $stream = $resp.GetResponseStream()
                if ($OutFile) {
                    $fs = [System.IO.File]::Create($OutFile)
                    try {
                        $buf = New-Object byte[] 65536
                        while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                            $fs.Write($buf, 0, $n)
                        }
                    } finally { $fs.Close() }
                } else {
                    $reader = New-Object System.IO.StreamReader($stream)
                    try { $content = $reader.ReadToEnd() } finally { $reader.Close() }
                }
            }
            $obj = New-Object PSObject
            $obj | Add-Member NoteProperty Content $content
            $obj | Add-Member NoteProperty Headers $headersOut
            $obj | Add-Member NoteProperty StatusCode ([int]$resp.StatusCode)
            return $obj
        } finally { $resp.Close() }
    }
}

if (-not (Get-Command Invoke-RestMethod -ErrorAction SilentlyContinue)) {
    function Invoke-RestMethod {
        param(
            [string]$Uri,
            [string]$Method = "GET",
            [hashtable]$Headers,
            [int]$TimeoutSec = 0
        )
        $r = Invoke-WebRequest -Uri $Uri -Method $Method -Headers $Headers -TimeoutSec $TimeoutSec
        $obj = New-Object PSObject
        if ([string]$r.Content -match '"url"\s*:\s*"([^"]+)"') {
            $obj | Add-Member NoteProperty url $Matches[1]
        }
        return $obj
    }
}

if (-not (Get-Command Compress-Archive -ErrorAction SilentlyContinue)) {
    function Compress-Archive {
        param([string]$Path, [string]$DestinationPath, [switch]$Force)
        if (Test-Path $DestinationPath) { Remove-Item $DestinationPath -Force }
        # Empty zip header, then Shell.Application CopyHere (async: wait).
        [System.IO.File]::WriteAllBytes($DestinationPath,
            [byte[]]@(80, 75, 5, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        $shell = New-Object -ComObject Shell.Application
        $zipFolder = $shell.NameSpace($DestinationPath)
        $items = @(Get-ChildItem $Path)
        foreach ($item in $items) {
            $zipFolder.CopyHere($item.FullName, 16)
        }
        $deadline = (Get-Date).AddMinutes(10)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 500
            if (@($zipFolder.Items()).Count -ge $items.Count) { break }
        }
        Start-Sleep -Seconds 1
    }
}
