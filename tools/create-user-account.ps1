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
# Password: same as the SSH account. It is read from three sources, in
# this order (first usable one wins; see Get-RootPassword):
#   1. Winlogon DefaultPassword -- setup.exe writes the AutoLogon
#      password (plaintext) there when it processes the specialize
#      pass, so it is the primary source for the normal branch (SSH
#      account is root or any non-Administrator name).
#   2. C:\create-user-account.pw -- trans.sh step 8 writes the same
#      base64 that went into the answer file. This covers the
#      Administrator branch, where AutoLogon is deleted from the
#      answer file so there is no DefaultPassword. The file is deleted
#      right after reading, so the password does not stay on disk.
#   3. C:\Windows\Panther\Unattend.xml -- fallback only. Setup.exe
#      STRIPS the password <Value> fields from its cached copy at the
#      end of each configuration pass, so by SetupComplete time the
#      Values are usually empty (this is why the 2026-12-03 live test
#      failed with "no usable password found": the file was there,
#      the passwords had been scrubbed). Do NOT rely on Panther alone.
# The base64 is base64(UTF-16LE(password + "Password")) for the user /
# AutoLogon entries, or base64(UTF-16LE(password +
# "AdministratorPassword")) for the administrator entry (reinstall.sh
# computes it that way, see reinstall.sh password-windows-*-base64).
# Decoding strips a known suffix when present ("AdministratorPassword"
# first -- it itself ends with "Password" -- then "Password"); when
# neither suffix is present the decoded text is used as-is.
# The password lives in memory only: it is never written to any log,
# never printed, and cleared before the script exits. The one exception
# is C:\create-user-account.pw, written by trans.sh (base64, same
# obfuscation as the answer file itself). Section 37: when Phase B
# succeeds the file is KEPT until first logon, where
# first-boot-logon.ps1 re-stores the LSA secret from it and deletes
# it (the secret stored here does not survive OOBE / first logon;
# see Phase B below). When Phase B does not succeed, or the file was
# never needed, it is deleted on exit as before. The section 36
# cleanup task also deletes it as a backstop.
#
# Order (each step verifies before the next one runs):
#   A. Make sure the RDP account exists and is in Administrators.
#   B. Switch Winlogon auto-logon to the RDP account: store the
#      password as an LSA secret named "DefaultPassword" (section 32;
#      the netplwiz / Sysinternals Autologon method), set
#      DefaultUserName and AutoAdminLogon=1, delete any plaintext
#      DefaultPassword registry value, and verify DefaultUserName and
#      AutoAdminLogon read back. The secret is read back and compared
#      inside the C# helper; the password never returns to PowerShell.
#      Why not plaintext: OOBE clears the AutoLogon registry values
#      after first logon (verified live 2026-12-12: values set and
#      verified at SetupComplete were empty after OOBE), so plaintext
#      auto-logon did not survive. Section 32 assumed the LSA secret
#      survives OOBE; the 2026-12-15 live run disproved that (see
#      section 37 in CHANGES.md): the secret stored and read back
#      verified here was gone or wrong by the time auto-logon was
#      tried, and the sign-in screen said the password was
#      incorrect. first-boot-logon.ps1 therefore re-stores the
#      secret at first logon from C:\create-user-account.pw and
#      re-asserts the registry values. Phase B also sets
#      DefaultDomainName (computer name) and
#      DevicePasswordLessBuildVersion=0: the stock value 2
#      (Windows Hello passwordless enforcement) makes Winlogon
#      ignore AutoAdminLogon entirely and reset it to 0.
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
#
# Section 107 (Win7 / PowerShell 2.0): this file is shared by the
# win7 and main branches (identical before this section). Win7
# ships PS2.0 and has no Microsoft.PowerShell.LocalAccounts
# module (Get/New/Set/Enable/Remove-LocalUser and friends are
# Win10/Server 2016+), no Get-Content -Raw (PS3+), and its
# .NET 3.5 has no [string]::IsNullOrWhiteSpace (.NET 4.0+), so
# the whole script died on Win7 and no user account was created.
# Fixes, behaviour-identical on Win10/11:
#   - whole-file reads use [System.IO.File]::ReadAllText;
#   - IsNullOrWhiteSpace uses the Test-IsNullOrWhiteSpace helper;
#   - account operations go through wrappers that keep the
#     LocalAccounts cmdlets when the module exists (main branch
#     behaviour unchanged) and fall back to net.exe user /
#     net.exe localgroup when it does not (Win7). The net.exe
#     fallback omits FullName/Description (cosmetic only) and
#     passes the password as a net.exe argument, so a password
#     containing a double quote can still break it; the
#     LocalAccounts path has no such limit.
#   - self-delete uses $MyInvocation.MyCommand.Path instead of
#     $PSCommandPath (PS3+; $null on PS2, so the script used to
#     stay behind on Win7).

# Account names (see header): from C:\create-user-account.conf when
# present and valid, otherwise the defaults below.
$ConfigPath = "$env:SystemDrive\create-user-account.conf"
$DefaultAccountName = "user"
$DefaultRootAccountName = "root"
$AccountName = $DefaultAccountName
$RootAccountName = $DefaultRootAccountName
$UnattendPath = "$env:SystemDrive\Windows\Panther\Unattend.xml"
$PwFilePath = "$env:SystemDrive\create-user-account.pw"
$LogDir = "$env:SystemDrive\first-boot-automation"
$LogFile = Join-Path $LogDir "create-user-account.log"
$WinlogonPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"

$script:plainPassword = $null
$script:ScriptPath = $MyInvocation.MyCommand.Path
# Section 107: LocalAccounts module present = Win10/11 (original
# path); absent = Win7 (net.exe fallback in the wrappers below).
$script:UseLocalAccounts = $false
try {
    if ($null -ne (Get-Command Get-LocalUser -ErrorAction SilentlyContinue)) {
        $script:UseLocalAccounts = $true
    }
} catch { }

function Test-IsNullOrWhiteSpace {
    # [string]::IsNullOrWhiteSpace is .NET 4.0+; Win7 PS2/.NET 3.5
    # does not have it (section 107).
    param([string]$Value)
    if ($null -eq $Value) { return $true }
    return ($Value.Trim().Length -eq 0)
}

function Write-Log {
    param([string]$Message)
    $line = ("[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message)
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -Encoding ascii -ErrorAction Stop } catch { }
}

function Get-PasswordFromValue {
    # Decode a base64(UTF-16LE(...)) password value. Returns a hashtable
    # @{ Plain = <password>; Case = <which suffix rule matched> }, or
    # $null when the value is empty, is not valid base64, or decodes to
    # an empty string. Suffix order matters: "AdministratorPassword"
    # itself ends with "Password", so it must be tried FIRST, otherwise
    # a "Password" strip would leave "Administrator" behind. When
    # neither suffix is present the decoded text is used as-is.
    param([string]$Base64Value)
    if (Test-IsNullOrWhiteSpace -Value $Base64Value) { return $null }
    try {
        $bytes = [Convert]::FromBase64String($Base64Value.Trim())
        $text = [System.Text.Encoding]::Unicode.GetString($bytes)
    } catch {
        return $null
    }
    if ([string]::IsNullOrEmpty($text)) { return $null }
    if ($text.EndsWith("AdministratorPassword")) {
        $plain = $text.Substring(0, $text.Length - "AdministratorPassword".Length)
        if ([string]::IsNullOrEmpty($plain)) { return $null }
        return @{ Plain = $plain; Case = "AdministratorPassword-suffix" }
    }
    if ($text.EndsWith("Password")) {
        $plain = $text.Substring(0, $text.Length - "Password".Length)
        if ([string]::IsNullOrEmpty($plain)) { return $null }
        return @{ Plain = $plain; Case = "Password-suffix" }
    }
    return @{ Plain = $text; Case = "as-is" }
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

function Get-WinlogonDefaultPassword {
    # Primary source. When the answer file configures AutoLogon,
    # setup.exe writes its password (plaintext) to Winlogon
    # DefaultPassword during the specialize pass, and it is still there
    # at SetupComplete time. Returns $null when the value is missing
    # or empty (Administrator branch: AutoLogon is deleted from the
    # answer file, so there is no DefaultPassword at all).
    try {
        $v = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultPassword" -ErrorAction Stop).DefaultPassword
    } catch {
        return $null
    }
    if ([string]::IsNullOrEmpty($v)) { return $null }
    return $v
}

function Get-PasswordFromPwFile {
    # Secondary source. trans.sh step 8 writes the stage-1 password
    # (the same base64 that went into the answer file) to
    # C:\create-user-account.pw. This covers the Administrator branch,
    # where there is no Winlogon DefaultPassword. Section 37: the
    # file is NOT deleted here; the caller deletes it on exit unless
    # Phase B succeeded, in which case first-boot-logon.ps1 consumes
    # and deletes it at first logon. Returns the same hashtable as
    # Get-PasswordFromValue, or $null when the file is missing,
    # unreadable, empty, or undecodable.
    if (-not (Test-Path -LiteralPath $PwFilePath)) { return $null }
    $raw = $null
    try {
        $raw = [System.IO.File]::ReadAllText($PwFilePath)
    } catch {
        $raw = $null
    }
    if (Test-IsNullOrWhiteSpace -Value $raw) { return $null }
    return Get-PasswordFromValue -Base64Value $raw.Trim()
}

function Get-RootPassword {
    if ($null -ne $script:plainPassword) { return $script:plainPassword }

    # 1. Winlogon DefaultPassword (setup writes it for AutoLogon).
    $pw = Get-WinlogonDefaultPassword
    if ($null -ne $pw) {
        Write-Log "create-user-account: password read from Winlogon DefaultPassword"
        $script:plainPassword = $pw
        return $pw
    }

    # 2. Base64 file written by trans.sh step 8 (Administrator branch).
    $decoded = Get-PasswordFromPwFile
    if ($null -ne $decoded) {
        Write-Log ("create-user-account: password read from create-user-account.pw ({0})" -f $decoded.Case)
        $script:plainPassword = $decoded.Plain
        return $decoded.Plain
    }

    # 3. Panther Unattend.xml (fallback only). Setup.exe strips the
    #    password <Value> fields from its cached copy at the end of
    #    each configuration pass, so this usually finds nothing -- that
    #    is expected, not an error.
    if (-not (Test-Path $UnattendPath)) {
        Write-Log "create-user-account: Unattend.xml not found, cannot read password"
    } else {
        try {
            [xml]$xml = [System.IO.File]::ReadAllText($UnattendPath, [System.Text.Encoding]::UTF8)
        } catch {
            Write-Log ("create-user-account: cannot read Unattend.xml: {0}" -f $_.Exception.Message)
            $xml = $null
        }
        if ($null -ne $xml) {
            $candidates = @(
                "//*[local-name()='AutoLogon']/*[local-name()='Password']/*[local-name()='Value']",
                "//*[local-name()='LocalAccount']/*[local-name()='Password']/*[local-name()='Value']",
                "//*[local-name()='AdministratorPassword']/*[local-name()='Value']"
            )
            foreach ($xp in $candidates) {
                $value = Get-ValueText -XmlDoc $xml -XPath $xp
                if (Test-IsNullOrWhiteSpace -Value $value) { continue }
                $decoded = Get-PasswordFromValue -Base64Value $value
                if ($null -ne $decoded) {
                    Write-Log ("create-user-account: password read from Unattend.xml ({0})" -f $decoded.Case)
                    $script:plainPassword = $decoded.Plain
                    return $decoded.Plain
                }
            }
        }
    }
    Write-Log "create-user-account: no usable password found (Winlogon DefaultPassword missing, create-user-account.pw missing or undecodable, Unattend.xml Value missing or undecodable)"
    return $null
}

function Test-UserInAdministrators {
    param([string]$Name)
    if ($script:UseLocalAccounts) {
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
    # Win7 fallback: parse "net localgroup Administrators"; member
    # names are listed one per line after the dashed separator.
    try {
        $out = & net.exe localgroup Administrators 2>&1
        if ($LASTEXITCODE -ne 0) { return $false }
        $inMembers = $false
        foreach ($line in $out) {
            $s = ("{0}" -f $line).Trim()
            if ($s -match "^-+$") { $inMembers = $true; continue }
            if (-not $inMembers) { continue }
            if (($s -eq $Name) -or ($s.EndsWith("\" + $Name))) { return $true }
        }
    } catch {
        return $false
    }
    return $false
}

function Test-LocalAccountExists {
    param([string]$Name)
    if ($script:UseLocalAccounts) {
        return ($null -ne (Get-LocalUser -Name $Name -ErrorAction SilentlyContinue))
    }
    & net.exe user $Name 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Add-AccountToAdministrators {
    # Throws on failure, like Add-LocalGroupMember -ErrorAction Stop.
    param([string]$Name)
    if ($script:UseLocalAccounts) {
        Add-LocalGroupMember -Group "Administrators" -Member $Name -ErrorAction Stop
        return
    }
    & net.exe localgroup Administrators $Name /add 2>&1 | Out-Null
    # 1378 = already a member; the caller re-tests membership.
    if (($LASTEXITCODE -ne 0) -and ($LASTEXITCODE -ne 1378)) {
        throw ("net localgroup Administrators {0} /add failed with exit code {1}" -f $Name, $LASTEXITCODE)
    }
}

function New-PersonalAccount {
    # Throws on failure, like New-LocalUser -ErrorAction Stop.
    param([string]$Name, [string]$Password)
    if ($script:UseLocalAccounts) {
        $secure = $null
        try {
            $secure = ConvertTo-SecureString -String $Password -AsPlainText -Force
            New-LocalUser -Name $Name -Password $secure -FullName $Name -Description "Personal account (RDP / daily use)" -ErrorAction Stop | Out-Null
        } finally {
            $secure = $null
        }
        return
    }
    & net.exe user $Name $Password /add /active:yes /expires:never 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw ("net user {0} /add failed with exit code {1}" -f $Name, $LASTEXITCODE)
    }
}

function Enable-AdministratorAccount {
    # Set the built-in Administrator password and enable it (Phase
    # A2). Throws on failure, like Set/Enable-LocalUser -ErrorAction
    # Stop. The account name "Administrator" is the same assumption
    # the LocalAccounts path already made.
    param([string]$Password)
    if ($script:UseLocalAccounts) {
        $secureAdmin = ConvertTo-SecureString -String $Password -AsPlainText -Force
        Set-LocalUser -Name Administrator -Password $secureAdmin -ErrorAction Stop
        Enable-LocalUser -Name Administrator -ErrorAction Stop
        return
    }
    & net.exe user Administrator $Password 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw ("net user Administrator (set password) failed with exit code {0}" -f $LASTEXITCODE)
    }
    & net.exe user Administrator /active:yes 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw ("net user Administrator /active:yes failed with exit code {0}" -f $LASTEXITCODE)
    }
}

function Remove-LocalAccount {
    # Throws on failure, like Remove-LocalUser -ErrorAction Stop.
    param([string]$Name)
    if ($script:UseLocalAccounts) {
        Remove-LocalUser -Name $Name -ErrorAction Stop
        return
    }
    & net.exe user $Name /delete 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw ("net user {0} /delete failed with exit code {1}" -f $Name, $LASTEXITCODE)
    }
}

function Test-AccountNameValid {
    param([string]$Name)
    if (Test-IsNullOrWhiteSpace -Value $Name) { return $false }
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

function Set-AutoLogonSecret {
    # Store the auto-logon password as an LSA secret named
    # "DefaultPassword" (the netplwiz / Sysinternals Autologon
    # method; CHANGES.md section 32). Winlogon reads the secret when
    # AutoAdminLogon=1 and no plaintext DefaultPassword registry value
    # exists. Returns 0 on success (stored and read back verified
    # inside the C# helper; the password never comes back into
    # PowerShell), a positive Win32 error code on API failure, or -1
    # when the read-back does not match or the helper cannot run.
    # LSA_UNICODE_STRING lengths are in bytes: Length excludes the
    # null terminator, MaximumLength includes it.
    param([string]$Password)
    if ([string]::IsNullOrEmpty($Password)) { return -1 }
    try {
        if (-not ("ReinstallLsaSecret" -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class ReinstallLsaSecret
{
    [StructLayout(LayoutKind.Sequential)]
    private struct LSA_UNICODE_STRING
    {
        public ushort Length;        // bytes, excluding null terminator
        public ushort MaximumLength; // bytes, including null terminator
        public IntPtr Buffer;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LSA_OBJECT_ATTRIBUTES
    {
        public int Length;
        public IntPtr RootDirectory;
        public IntPtr ObjectName;
        public uint Attributes;
        public IntPtr SecurityDescriptor;
        public IntPtr SecurityQualityOfService;
    }

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern uint LsaOpenPolicy(ref LSA_UNICODE_STRING SystemName, ref LSA_OBJECT_ATTRIBUTES ObjectAttributes, uint DesiredAccess, out IntPtr PolicyHandle);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern uint LsaStorePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, ref LSA_UNICODE_STRING PrivateData);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern uint LsaRetrievePrivateData(IntPtr PolicyHandle, ref LSA_UNICODE_STRING KeyName, out IntPtr PrivateData);

    [DllImport("advapi32.dll")]
    private static extern uint LsaFreeMemory(IntPtr Buffer);

    [DllImport("advapi32.dll")]
    private static extern uint LsaClose(IntPtr PolicyHandle);

    [DllImport("advapi32.dll")]
    private static extern uint LsaNtStatusToWinError(uint Status);

    private const uint POLICY_GET_PRIVATE_INFORMATION = 0x00000004;
    private const uint POLICY_CREATE_SECRET = 0x00000020;

    private static LSA_UNICODE_STRING InitString(string s)
    {
        LSA_UNICODE_STRING u = new LSA_UNICODE_STRING();
        u.Buffer = Marshal.StringToHGlobalUni(s);
        u.Length = (ushort)(s.Length * 2);
        u.MaximumLength = (ushort)((s.Length + 1) * 2);
        return u;
    }

    private static void FreeString(ref LSA_UNICODE_STRING u)
    {
        if (u.Buffer != IntPtr.Zero)
        {
            Marshal.FreeHGlobal(u.Buffer);
            u.Buffer = IntPtr.Zero;
        }
    }

    // Returns 0 when the secret was stored and read back identical,
    // a positive Win32 error code on API failure, -1 on mismatch.
    public static int StoreAndVerify(string key, string value)
    {
        LSA_OBJECT_ATTRIBUTES oa = new LSA_OBJECT_ATTRIBUTES();
        oa.Length = Marshal.SizeOf(oa);
        LSA_UNICODE_STRING systemName = new LSA_UNICODE_STRING(); // local system
        IntPtr policy;
        uint status = LsaOpenPolicy(ref systemName, ref oa,
            POLICY_CREATE_SECRET | POLICY_GET_PRIVATE_INFORMATION, out policy);
        if (status != 0) return (int)LsaNtStatusToWinError(status);
        LSA_UNICODE_STRING keyName = InitString(key);
        LSA_UNICODE_STRING data = InitString(value);
        try
        {
            status = LsaStorePrivateData(policy, ref keyName, ref data);
            if (status != 0) return (int)LsaNtStatusToWinError(status);
            IntPtr retrieved;
            status = LsaRetrievePrivateData(policy, ref keyName, out retrieved);
            if (status != 0) return (int)LsaNtStatusToWinError(status);
            try
            {
                LSA_UNICODE_STRING r = (LSA_UNICODE_STRING)Marshal.PtrToStructure(retrieved, typeof(LSA_UNICODE_STRING));
                string roundTrip = Marshal.PtrToStringUni(r.Buffer, r.Length / 2);
                if (roundTrip != null) roundTrip = roundTrip.TrimEnd('\0');
                return (roundTrip == value) ? 0 : -1;
            }
            finally
            {
                LsaFreeMemory(retrieved);
            }
        }
        finally
        {
            FreeString(ref keyName);
            FreeString(ref data);
            LsaClose(policy);
        }
    }
}
'@ -ErrorAction Stop
        }
        return [ReinstallLsaSecret]::StoreAndVerify("DefaultPassword", $Password)
    } catch {
        Write-Log ("create-user-account: LSA secret helper failed: {0}" -f $_.Exception.Message)
        return -1
    }
}

$autologonSwitched = $false
try {
    if (-not (Test-Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }

    Read-AccountConfig
    if ($script:UseLocalAccounts) {
        Write-Log "create-user-account: LocalAccounts module found, using LocalAccounts cmdlets (section 107)"
    } else {
        Write-Log "create-user-account: no LocalAccounts module (Win7/PS2), using net.exe fallback (section 107)"
    }
    $sameName = ($AccountName.ToLowerInvariant() -eq $RootAccountName.ToLowerInvariant())
    $sshIsBuiltinAdmin = ($RootAccountName.ToLowerInvariant() -eq "administrator")
    Write-Log ("create-user-account: start (account={0}, ssh account={1}, switch auto-logon, delete ssh account)" -f $AccountName, $RootAccountName)

    # ---- Phase A: make sure the RDP account exists and is in Administrators ----
    $userReady = $false
    if (Test-LocalAccountExists -Name $AccountName) {
        Write-Log "create-user-account: account $AccountName already exists"
        if (Test-UserInAdministrators -Name $AccountName) {
            Write-Log "create-user-account: account $AccountName already in Administrators"
            $userReady = $true
        } else {
            try {
                Add-AccountToAdministrators -Name $AccountName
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
            try {
                New-PersonalAccount -Name $AccountName -Password $pw
                Write-Log "create-user-account: account $AccountName created"
            } catch {
                Write-Log ("create-user-account: failed to create account {0}: {1}" -f $AccountName, $_.Exception.Message)
            }
            if (Test-LocalAccountExists -Name $AccountName) {
                try {
                    Add-AccountToAdministrators -Name $AccountName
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

    # ---- Phase A2 (section 54): enable built-in Administrator early ----
    # RDP during installation uses Administrator (user is reserved for
    # the console / first manual logon after DONE). Section 47 enabled
    # Administrator only in first-boot-logon, which does not run until
    # someone logs on, so RDP as Administrator failed during the whole
    # first-boot stage (2026-12-18, credential invalid). Enable it here
    # in SetupComplete with the same password instead; first-boot-logon
    # re-asserts it later, harmlessly.
    if ($userReady -and -not $sshIsBuiltinAdmin) {
        $pwAdmin = Get-RootPassword
        if ($null -eq $pwAdmin) {
            Write-Log "create-user-account: no password available, cannot enable Administrator for RDP"
        } else {
            try {
                Enable-AdministratorAccount -Password $pwAdmin
                Write-Log "create-user-account: Administrator enabled with the same password for RDP during installation (section 54)"
            } catch {
                Write-Log ("create-user-account: WARNING: could not enable Administrator: {0}" -f $_.Exception.Message)
            }
        }
    }

    # ---- Phase B: switch Winlogon auto-logon to the RDP account ----
    if (-not $userReady) {
        Write-Log ("create-user-account: {0} account not ready, skip auto-logon switch and ssh account deletion" -f $AccountName)
    } else {
        try {
            if (-not (Test-Path $WinlogonPath)) {
                New-Item -Path $WinlogonPath -Force -ErrorAction Stop | Out-Null
            }
            # Read the password BEFORE touching the registry values:
            # the primary source is the plaintext DefaultPassword setup
            # wrote for the SSH account auto-logon, and this phase
            # deletes that value once the password is in the LSA secret.
            $pw2 = Get-RootPassword
            if ($null -eq $pw2) {
                Write-Log "create-user-account: password not available, cannot set auto-logon, will not delete ssh account"
            } else {
                $secretStatus = Set-AutoLogonSecret -Password $pw2
                if ($secretStatus -ne 0) {
                    Write-Log ("create-user-account: storing auto-logon password as LSA secret failed (status {0}), will not delete ssh account" -f $secretStatus)
                } else {
                    Write-Log "create-user-account: auto-logon password stored as LSA secret (value not logged)"
                    $currentUser = $null
                    try { $currentUser = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultUserName" -ErrorAction Stop).DefaultUserName } catch { $currentUser = $null }
                    if ($currentUser -ne $AccountName) {
                        Set-ItemProperty -Path $WinlogonPath -Name "DefaultUserName" -Value $AccountName -Type String -ErrorAction Stop
                        Write-Log "create-user-account: auto-logon DefaultUserName set to $AccountName"
                    } else {
                        Write-Log "create-user-account: auto-logon DefaultUserName already $AccountName"
                    }
                    # No plaintext password in the registry: Winlogon
                    # reads the LSA secret when DefaultPassword is
                    # absent. Delete the value setup wrote for the SSH
                    # account (section 32).
                    try {
                        Remove-ItemProperty -Path $WinlogonPath -Name "DefaultPassword" -ErrorAction Stop
                        Write-Log "create-user-account: plaintext DefaultPassword registry value removed"
                    } catch {
                        Write-Log "create-user-account: no plaintext DefaultPassword registry value to remove"
                    }
                    Set-ItemProperty -Path $WinlogonPath -Name "AutoAdminLogon" -Value "1" -Type String -ErrorAction Stop
                    # Section 34: ForceAutoLogon=1 (same REG_SZ type
                    # as AutoAdminLogon) so a manual sign-out does
                    # not clear auto-logon (2026-12-14 live run:
                    # sign out, reboot, stuck at login page), and
                    # remove AutoLogonCount so a leftover count
                    # cannot disable auto-logon after N logons.
                    Set-ItemProperty -Path $WinlogonPath -Name "ForceAutoLogon" -Value "1" -Type String -ErrorAction Stop
                    try {
                        Remove-ItemProperty -Path $WinlogonPath -Name "AutoLogonCount" -ErrorAction Stop
                        Write-Log "create-user-account: AutoLogonCount registry value removed"
                    } catch {
                        Write-Log "create-user-account: no AutoLogonCount registry value to remove"
                    }
                    # Section 37: DefaultDomainName was never set and
                    # DevicePasswordLessBuildVersion was 2 (stock
                    # Windows 11 Windows Hello passwordless
                    # enforcement). With 2, Winlogon ignores
                    # AutoAdminLogon and resets it to 0 on reboot
                    # (2026-12-15 live: set 1 by hand, reboot,
                    # AutoAdminLogon=0, no failed-logon event).
                    # netplwiz only worked after setting it to 0.
                    Set-ItemProperty -Path $WinlogonPath -Name "DefaultDomainName" -Value $env:COMPUTERNAME -Type String -ErrorAction Stop
                    $passwordLessPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device"
                    if (-not (Test-Path $passwordLessPath)) {
                        New-Item -Path $passwordLessPath -Force -ErrorAction Stop | Out-Null
                    }
                    Set-ItemProperty -Path $passwordLessPath -Name "DevicePasswordLessBuildVersion" -Value 0 -Type DWord -ErrorAction Stop
                    Write-Log "create-user-account: DefaultDomainName set to computer name, DevicePasswordLessBuildVersion set to 0"
                    $verifyUser = $null
                    $verifyAuto = $null
                    $verifyForce = $null
                    $verifyDomain = $null
                    $verifyPasswordLess = $null
                    try { $verifyUser = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultUserName" -ErrorAction Stop).DefaultUserName } catch { $verifyUser = $null }
                    try { $verifyAuto = (Get-ItemProperty -Path $WinlogonPath -Name "AutoAdminLogon" -ErrorAction Stop).AutoAdminLogon } catch { $verifyAuto = $null }
                    try { $verifyForce = (Get-ItemProperty -Path $WinlogonPath -Name "ForceAutoLogon" -ErrorAction Stop).ForceAutoLogon } catch { $verifyForce = $null }
                    try { $verifyDomain = (Get-ItemProperty -Path $WinlogonPath -Name "DefaultDomainName" -ErrorAction Stop).DefaultDomainName } catch { $verifyDomain = $null }
                    try { $verifyPasswordLess = (Get-ItemProperty -Path $passwordLessPath -Name "DevicePasswordLessBuildVersion" -ErrorAction Stop).DevicePasswordLessBuildVersion } catch { $verifyPasswordLess = $null }
                    if (($verifyUser -eq $AccountName) -and ($verifyAuto -eq "1") -and ($verifyForce -eq "1") -and ($verifyDomain -eq $env:COMPUTERNAME) -and ($verifyPasswordLess -eq 0)) {
                        Write-Log "create-user-account: auto-logon verified (user=$AccountName, password in LSA secret)"
                        $autologonSwitched = $true
                    } else {
                        Write-Log "create-user-account: auto-logon verify failed, will not delete root"
                    }
                }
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
        if (-not (Test-LocalAccountExists -Name $RootAccountName)) {
            Write-Log ("create-user-account: ssh account {0} does not exist, nothing to delete" -f $RootAccountName)
        } else {
            # Final re-check right before the irreversible step.
            if (-not (Test-UserInAdministrators -Name $AccountName)) {
                Write-Log ("create-user-account: {0} no longer in Administrators, will not delete ssh account" -f $AccountName)
            } else {
                try {
                    Remove-LocalAccount -Name $RootAccountName
                    if (-not (Test-LocalAccountExists -Name $RootAccountName)) {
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
    if (Test-Path -LiteralPath $PwFilePath) {
        if ($autologonSwitched) {
            # Section 37: keep the .pw file until first logon;
            # first-boot-logon.ps1 re-stores the LSA secret from it
            # (the secret stored at SetupComplete does not survive
            # OOBE / first logon) and deletes the file. The section
            # 36 cleanup task deletes it as a backstop.
            Write-Log "create-user-account: keeping create-user-account.pw for first-logon LSA re-store"
        } else {
            Remove-Item -LiteralPath $PwFilePath -Force -ErrorAction SilentlyContinue
        }
    }
    if ($script:ScriptPath -and (Test-Path -LiteralPath $script:ScriptPath)) {
        Remove-Item -LiteralPath $script:ScriptPath -Force -ErrorAction SilentlyContinue
    }
}
