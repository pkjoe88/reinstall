# create-user-account.ps1
# Create the "user" local account at first boot (pkjoe88/reinstall fork).
# Called by windows-custom-setup.bat during SetupComplete (SYSTEM identity,
# before first logon). The account is the user's personal account: root is
# for SSH, "user" is for RDP / daily use. The user does not log in as
# Administrator directly.
#
# Password: same as root. It is read from C:\Windows\Panther\Unattend.xml
# (cached by setup.exe; trans.sh also copies the substituted answer file
# there in step 10). The <Value> is base64(UTF-16LE(password + "Password"))
# for the user / AutoLogon entries, or base64(UTF-16LE(password +
# "AdministratorPassword")) for the administrator entry (reinstall.sh
# computes it that way, see reinstall.sh password-windows-*-base64).
# The password lives in memory only: it is never written to any log or
# file, never printed, and cleared before the script exits.
#
# Failure never blocks the rest of first boot: any error is logged and
# the script exits 0 (windows-custom-setup.bat continues with the rest).
# If the account already exists, it is left alone.
#
# Log: C:\first-boot-automation\create-user-account.log
# This script is pure ASCII with CRLF endings.

$AccountName = "user"
$UnattendPath = "$env:SystemDrive\Windows\Panther\Unattend.xml"
$LogDir = "$env:SystemDrive\first-boot-automation"
$LogFile = Join-Path $LogDir "create-user-account.log"

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
}

function Get-PasswordFromValue {
    param([string]$Base64Value, [string]$Suffix)
    if ([string]::IsNullOrWhiteSpace($Base64Value)) { return $null }
    try {
        $bytes = [Convert]::FromBase64String($Base64Value.Trim())
        $text = [System.Text.Encoding]::Unicode.GetString($bytes)
    } catch {
        return $null
    }
    if (-not $text.EndsWith($Suffix)) { return $null }
    $plain = $text.Substring(0, $text.Length - $Suffix.Length)
    if ([string]::IsNullOrEmpty($plain)) { return $null }
    return $plain
}

function Get-ValueText {
    param($XmlDoc, [string]$XPath)
    try {
        $node = $XmlDoc.SelectSingleNode($XPath)
    } catch {
        return $null
    }
    if ($null -eq $node) { return $null }
    return $node.InnerText
}

try {
    if (-not (Test-Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }

    Write-Log "create-user-account: start (account=$AccountName)"

    $existing = Get-LocalUser -Name $AccountName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Write-Log "create-user-account: account $AccountName already exists, skip"
        return
    }

    if (-not (Test-Path $UnattendPath)) {
        Write-Log "create-user-account: Unattend.xml not found, skip (create the account by hand)"
        return
    }

    try {
        [xml]$xml = Get-Content -Path $UnattendPath -Raw -Encoding utf8 -ErrorAction Stop
    } catch {
        Write-Log ("create-user-account: cannot read Unattend.xml: {0}" -f $_.Exception.Message)
        return
    }

    $plainPassword = $null
    $candidates = @(
        @("//*[local-name()='AutoLogon']/*[local-name()='Password']/*[local-name()='Value']", "Password"),
        @("//*[local-name()='LocalAccount']/*[local-name()='Password']/*[local-name()='Value']", "Password"),
        @("//*[local-name()='AdministratorPassword']/*[local-name()='Value']", "AdministratorPassword")
    )
    foreach ($c in $candidates) {
        $value = Get-ValueText -XmlDoc $xml -XPath $c[0]
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        $plainPassword = Get-PasswordFromValue -Base64Value $value -Suffix $c[1]
        if ($null -ne $plainPassword) { break }
    }

    if ($null -eq $plainPassword) {
        Write-Log "create-user-account: no usable password found in Unattend.xml (Value missing or suffix mismatch), skip"
        return
    }

    try {
        $secure = ConvertTo-SecureString -String $plainPassword -AsPlainText -Force
        New-LocalUser -Name $AccountName -Password $secure -FullName $AccountName -Description "Personal account (RDP / daily use)" -ErrorAction Stop | Out-Null
        Write-Log "create-user-account: account $AccountName created"
    } catch {
        Write-Log ("create-user-account: failed to create account {0}: {1}" -f $AccountName, $_.Exception.Message)
        return
    } finally {
        $plainPassword = $null
        $secure = $null
    }

    try {
        Add-LocalGroupMember -Group "Administrators" -Member $AccountName -ErrorAction Stop
        $inAdmins = Get-LocalGroupMember -Group "Administrators" -ErrorAction SilentlyContinue | Where-Object { ($_.Name -eq $AccountName) -or ($_.Name.EndsWith("\" + $AccountName)) }
        if ($null -eq $inAdmins) {
            Write-Log "create-user-account: account $AccountName created but not found in Administrators, check by hand"
        } else {
            Write-Log "create-user-account: account $AccountName added to Administrators"
        }
    } catch {
        Write-Log ("create-user-account: failed to add {0} to Administrators: {1}" -f $AccountName, $_.Exception.Message)
    }
} catch {
    Write-Log ("create-user-account: unexpected error: {0}" -f $_.Exception.Message)
} finally {
    Write-Log "create-user-account: done"
    if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {
        Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
}
