# Section 48: optional LINE completion-notification config.
# Prompts for the LINE channel access token and user ID during
# prepare and writes DATA\line-notify.json, which first-boot reads
# at DONE (section 45). Empty input skips; existing file is kept
# unless the user chooses to overwrite. Never blocks reinstall.
$ErrorActionPreference = "Continue"
$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")
try {
    $data = Get-Volume -FileSystemLabel "REINSTALL-DATA" -ErrorAction Stop |
        Where-Object { $_.DriveLetter } | Select-Object -First 1
    if (-not $data) { Write-Host "[line] REINSTALL-DATA not found; skipping."; exit 0 }
    $path = "$($data.DriveLetter):\line-notify.json"
    if (Test-Path -LiteralPath $path) {
        $ans = Read-Host "[line] line-notify.json already exists on DATA. Overwrite? [y/N]"
        if ($ans -notmatch '^[Yy]') { Write-Host "[line] Keeping existing config."; exit 0 }
    }
    Write-Host "[line] Optional: LINE notification when reinstall finishes."
    $token = Read-Host "[line] LINE_CHANNEL_ACCESS_TOKEN (blank to skip)"
    if (([string]::IsNullOrEmpty($token) -or $token.Trim() -eq "")) { Write-Host "[line] Skipped."; exit 0 }
    $userId = Read-Host "[line] LINE_USER_ID"
    if (([string]::IsNullOrEmpty($userId) -or $userId.Trim() -eq "")) { Write-Host "[line] No user ID; skipped."; exit 0 }
    $escToken = $token.Trim().Replace("\", "\\").Replace('"', '\"')
    $escUser = $userId.Trim().Replace("\", "\\").Replace('"', '\"')
    $json = ('{{"token":"{0}","userId":"{1}"}}' -f $escToken, $escUser)
    Set-Content -LiteralPath $path -Value $json -Encoding ascii -Force
    Write-Host "[line] Wrote $path"
} catch {
    Write-Host ("[line] WARNING: {0}" -f $_.Exception.Message)
}
exit 0
