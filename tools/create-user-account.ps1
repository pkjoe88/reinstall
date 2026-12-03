# create-user-account.ps1
# First boot: create the RDP local account, switch auto-logon to it,
# then delete the SSH account (pkjoe88/reinstall fork).
# Called by windows-custom-setup.bat during SetupComplete (SYSTEM identity,
# before first logon).
#
# Why: stage-1 asks for two usernames (CHANGES.md section 26): the SSH
# account (install-environment account; Alpine can only reboot as root)
# and the RDP account (personal / daily use). The SSH account exists only
# because the reinstall needs it; once Windows is built, SSH is no longer
# used, so the SSH account is just clutter. The user wants only two
# accounts left in Windows: the RDP account and the built-in Administrator
# (untouched, kept as a backup). The RDP account is created here with the
# same password as the SSH account, auto-logon is switched to it, and the
# SSH account is deleted -- in that order.
#
# Account names: trans.sh writes the stage-1 answers to
# C:\create-user-account.conf as SSH_USERNAME=... / RDP_USERNAME=...
# (step 8, next to this script). This script reads that file; a missing
# or invalid file falls back to "user" / "root", so installs from before
# section 26 behave exactly as before. Names are validated with the same
# rules as reinstall.sh assert_username_valid (not empty, not "none",
# none of / \ [ ] : | < > + = ; , ? * % @).
# The config file is left in place after the run (usernames only, no
# secrets); this script deletes itself, as before.
#
# Guards: if the RDP username is the same as the SSH username there is
# only one account, so nothing is deleted. If the SSH account is the
# built-in Administrator it cannot be deleted, so it is left alone.
#
# Password: same as the SSH account. It is read from C:\Windows\Panther\Unattend.xml
# (cached by setup.exe; trans.sh also copies the substituted answer file
# there in step 10). The <Value> is base64(UTF-16LE(password + "Password"))
# for the user / AutoLogon entries, or base64(UTF-16LE(password +
# "AdministratorPassword")) for the administrator entry (reinstall.sh
# computes it that way, see reinstall.sh password-windows-*-base64).
# The password lives in memory only: it is never written to any log or
# file, never printed, and cleared before the script exits.
#
# Order (each step verifies before the next one runs):
#   A. Make sure the RDP account exists and is in Administrators.
#   B. Switch Winlogon auto-logon to the RDP account (DefaultUserName,
#      DefaultPassword left alone unless missing, AutoAdminLogon=1),
#      and verify DefaultUserName reads back as the RDP account.
#   C. Delete the SSH account -- only if A and B both verified. If the
#      RDP account is not ready or auto-logon still points at the SSH
#      account, the SSH account is left alone (better an extra account
#      than a locked-out machine).
#
# Failure never blocks the rest of first boot: any error is logged and
# the script exits 0 (windows-custom-setup.bat continues with the rest).
#
# Log: C:\first-boot-automation\create-user-account.log
# This script is pure ASCII with CRLF endings.

# Account names (see header): from C:\create-user-account.conf when
# present and valid, otherwise the defaults below.
$ConfigPath = "$env:SystemDrive\create-user-account.conf"
$DefaultAccountName = "user"
$DefaultRootAccountName = "root"
$AccountName = $DefaultAccountName
$RootAccountName = $DefaultRootAccountName
$UnattendPath = "$env:SystemDrive\Windows\Panther\Unattend.xml"
$LogDir = "$env:SystemDrive\first-boot-automation"
$LogFile = Join-Path $LogDir "create-user-account.log"
$WinlogonPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"

$script:plainPassword = $null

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

function Get-RootPassword {
    if ($null -ne $script:plainPassword) { return $script:plainPassword }
    if (-not (Test-Path $UnattendPath)) {
        Write-Log "create-user-account: Unattend.xml not found, cannot read password"
        return $null
    }
    try {
        [xml]$xml = Get-Content -Path $UnattendPath -Raw -Encoding utf8 -ErrorAction Stop
    } catch {
        Write-Log ("create-user-account: cannot read Unattend.xml: {0}" -f $_.Exception.Message)
        return $null
    }
    $candidates = @(
        @("//*[local-name()='AutoLogon']/*[local-name()='Password']/*[local-name()='Value']", "Password"),
        @("//*[local-name()='LocalAccount']/*[local-name()='Password']/*[local-name()='Value']", "Password"),
        @("//*[local-name()='AdministratorPassword']/*[local-name()='Value']", "AdministratorPassword")
    )
    foreach ($c in $candidates) {
        $value = Get-ValueText -XmlDoc $xml -XPath $c[0]
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        $plain = Get-PasswordFromValue -Base64Value $value -Suffix $c[1]
        if ($null -ne $plain) {
            $script:plainPassword = $plain
            return $plain
        }
    }
    Write-Log "create-user-account: no usable password found in Unattend.xml (Value missing or suffix mismatch)"
    return $null
}

function Test-UserInAdministrators {
    param([string]$Name)
    try {
        $members = Get-LocalGroupMember -Group "Administrators" -ErrorAction Stop
    } catch {
        return $false
    }
    foreach ($m in $members) {
        if (($m.Name -eq $Name) -or ($m.Name.EndsWith("\" + $Name))) { return $true }
    }
    return $false
}

function Test-AccountNameValid {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $Name = $Name.Trim()
    if ($Name.ToLowerInvariant() -eq "none") { return $false }
    # Same illegal set as reinstall.sh assert_username_valid:
    # / \ [ ] : | < > + = ; , ? * % @ (plus double quote, not allowed in SAM names)
    if ($Name -match '[/\\:\[\]|<>+=;,?*%@"]') { return $false }
    return $true
}

function Read-AccountConfig {
    # Read SSH_USERNAME / RDP_USERNAME from the config file written by
    # trans.sh step 8. Missing file, unreadable file or invalid names
    # keep the defaults; nothing here fails the script.
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        Write-Log "create-user-account: config file not found, using defaults (account=$DefaultAccountName, ssh account=$DefaultRootAccountName)"
        return
    }
    $sshName = $null
    $rdpName = $null
    try {
        foreach ($line in (Get-Content -LiteralPath $ConfigPath -ErrorAction Stop)) {
            $line = $line.Trim()
            if (($line -eq "") -or $line.StartsWith("#")) { continue }
            $eq = $line.IndexOf("=")
            if ($eq -le 0) { continue }
            $key = $line.Substring(0, $eq).Trim()
            $value = $line.Substring($eq + 1).Trim()
            if ($key -eq "SSH_USERNAME") { $sshName = $value }
            elseif ($key -eq "RDP_USERNAME") { $rdpName = $value }
        }
    } catch {
        Write-Log ("create-user-account: cannot read config file, using defaults: {0}" -f $_.Exception.Message)
        return
    }
    if (Test-AccountNameValid -Name $sshName) {
        $script:RootAccountName = $sshName.Trim()
    } else {
        Write-Log "create-user-account: SSH username in config is missing or invalid, using default"
    }
    if (Test-AccountNameValid -Name $rdpName) {
        $script:AccountName = $rdpName.Trim()
    } else {
        Write-Log "create-user-account: RDP username in config is missing or invalid, using default"
    }
    Write-Log ("create-user-account: using account={0}, ssh account={1}" -f $script:AccountName, $script:RootAccountName)
}

try {
    if (-not (Test-Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }

    Read-AccountConfig
    $sameName = ($AccountName.ToLowerInvariant() -eq $RootAccountName.ToLowerInvariant())
    $sshIsBuiltinAdmin = ($RootAccountName.ToLowerInvariant() -eq "administrator")
    Write-Log ("create-user-account: start (account={0}, ssh account={1}, switch auto-logon, delete ssh account)" -f $AccountName, $RootAccountName)

    # ---- Phase A: make sure the RDP account exists and is in Administrators ----
    $userReady = $false
    $existing = Get-LocalUser -Name $AccountName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Write-Log "create-user-account: account $AccountName already exists"
        if (Test-UserInAdministrators -Name $AccountName) {
            Write-Log "create-user-account: account $AccountName already in Administrators"
            $userReady = $true
        } else {
            try {
                Add-LocalGroupMember -Group "Administrators" -Member $AccountName -ErrorAction Stop
                if (Test-UserInAdministrators -Name $AccountName) {
                    Write-Log "create-user-account: account $AccountName added to Administrators"
                    $userReady = $true
                } else {
                    Write-Log "create-user-account: account $AccountName still not in Administrators after add, will not delete root"
                }
            } catch {
                Write-Log ("create-user-account: failed to add {0} to Administrators: {1}" -f $AccountName, $_.Exception.Message)
            }
        }
    } else {
        $pw = Get-RootPassword
        if ($null -eq $pw) {
            Write-Log "create-user-account: no password available, cannot create account, will not delete ssh account"
        } else {
            $secure = $null
            try {
                $secure = ConvertTo-SecureString -String $pw -AsPlainText -Force
                New-LocalUser -Name $AccountName -Password $secure -FullName $AccountName -Description "Personal account (RDP / daily use)" -ErrorAction Stop | Out-Null
                Write-Log "create-user-account: account $AccountName created"
            } catch {
                Write-Log ("create-user-account: failed to create account {0}: {1}" -f $AccountName, $_.Exception.Message)
            } finally {
                $secure = $null
            }
            if ($null -ne (Get-LocalUser -Name $AccountName -ErrorAction SilentlyContinue)) {
                try {
                    Add-LocalGroupMember -Group "Administrators" -Member $AccountName -ErrorAction Stop
                    if (Test-UserInAdministrators -Name $AccountName) {
                        Write-Log "create-user-account: account $AccountName added to Administrators"
                        $userReady = $true
                    } else {
                        Write-Log "create-user-account: account $AccountName created but not found in Administrators, will not delete root"
                    }
                } catch {
                    Write-Log ("create-user-account: failed to add {0} to Administrators: {1}" -f $AccountName, $_.Exception.Message)
                }
            }
        }
    }

    # ---- Phase B: switch Winlogon auto-logon to the RDP account ----
    $autologonSwitched = $false
    if (-not $userReady) {
        Write-Log ("create-user-account: {0} account not ready, skip auto-logon switch and ssh account deletion" -f $AccountName)
    } else {
        try {
            if (-not (Test-Path $WinlogonPath)) {
                New-Item -Path $WinlogonPath -Force -ErrorAction Stop | Out-Null
            }
            $currentUser = $null
            try { $currentUser = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultUserName" -ErrorAction Stop).DefaultUserName } catch { $currentUser = $null }
            if ($currentUser -ne $AccountName) {
                Set-ItemProperty -Path $WinlogonPath -Name "DefaultUserName" -Value $AccountName -Type String -ErrorAction Stop
                Write-Log "create-user-account: auto-logon DefaultUserName set to $AccountName"
            } else {
                Write-Log "create-user-account: auto-logon DefaultUserName already $AccountName"
            }
            $currentPass = $null
            try { $currentPass = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultPassword" -ErrorAction Stop).DefaultPassword } catch { $currentPass = $null }
            if ([string]::IsNullOrEmpty($currentPass)) {
                $pw2 = Get-RootPassword
                if ($null -eq $pw2) {
                    Write-Log "create-user-account: auto-logon DefaultPassword missing and password not available, will not delete ssh account"
                } else {
                    Set-ItemProperty -Path $WinlogonPath -Name "DefaultPassword" -Value $pw2 -Type String -ErrorAction Stop
                    Write-Log "create-user-account: auto-logon DefaultPassword set (value not logged)"
                }
            }
            Set-ItemProperty -Path $WinlogonPath -Name "AutoAdminLogon" -Value "1" -Type String -ErrorAction Stop
            $verifyUser = $null
            $verifyPass = $null
            try { $verifyUser = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultUserName" -ErrorAction Stop).DefaultUserName } catch { $verifyUser = $null }
            try { $verifyPass = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultPassword" -ErrorAction Stop).DefaultPassword } catch { $verifyPass = $null }
            if (($verifyUser -eq $AccountName) -and (-not [string]::IsNullOrEmpty($verifyPass))) {
                Write-Log "create-user-account: auto-logon verified (user=$AccountName, password present)"
                $autologonSwitched = $true
            } else {
                Write-Log "create-user-account: auto-logon verify failed, will not delete root"
            }
        } catch {
            Write-Log ("create-user-account: failed to switch auto-logon: {0}" -f $_.Exception.Message)
        }
    }

    # ---- Phase C: delete the SSH account (only if A and B both verified) ----
    if ((-not $userReady) -or (-not $autologonSwitched)) {
        Write-Log "create-user-account: safety gate not passed, ssh account left alone"
    } elseif ($sameName) {
        # RDP username is the same as the SSH username: there is only one
        # account, and deleting it would leave no account at all.
        Write-Log ("create-user-account: RDP username is the same as SSH username ({0}), keeping the only account; nothing to delete" -f $AccountName)
    } elseif ($sshIsBuiltinAdmin) {
        # The SSH account is the built-in Administrator: it cannot be
        # deleted (and it is the backup account), so leave it alone.
        Write-Log "create-user-account: SSH account is the built-in Administrator, leaving it alone"
    } else {
        $rootExisting = Get-LocalUser -Name $RootAccountName -ErrorAction SilentlyContinue
        if ($null -eq $rootExisting) {
            Write-Log ("create-user-account: ssh account {0} does not exist, nothing to delete" -f $RootAccountName)
        } else {
            # Final re-check right before the irreversible step.
            if (-not (Test-UserInAdministrators -Name $AccountName)) {
                Write-Log ("create-user-account: {0} no longer in Administrators, will not delete ssh account" -f $AccountName)
            } else {
                try {
                    Remove-LocalUser -Name $RootAccountName -ErrorAction Stop
                    if ($null -eq (Get-LocalUser -Name $RootAccountName -ErrorAction SilentlyContinue)) {
                        Write-Log ("create-user-account: ssh account {0} deleted" -f $RootAccountName)
                    } else {
                        Write-Log ("create-user-account: ssh account {0} delete reported success but account still exists" -f $RootAccountName)
                    }
                } catch {
                    Write-Log ("create-user-account: failed to delete ssh account {0}: {1}" -f $RootAccountName, $_.Exception.Message)
                }
            }
        }
    }
} catch {
    Write-Log ("create-user-account: unexpected error: {0}" -f $_.Exception.Message)
} finally {
    $script:plainPassword = $null
    Write-Log "create-user-account: done"
    if ($PSCommandPath -and (Test-Path -LiteralPath $PSCommandPath)) {
        Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
}
