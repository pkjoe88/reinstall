# get-iso-link.ps1
# Calls the ntriver API (PUT since the 2026-12-20 site change; GET now
# redirects to the download index) to generate a fresh direct link for
# the Windows 11 Enterprise LTSC 2024 zh-TW ISO.
#
# The link is valid for about 6 hours and may be bound to this machine's
# IP, so it must be generated on the target machine, right before the
# reinstall, not copied from another machine or an old message. An expired
# link makes trans.sh delete a good ISO and re-download an error page
# (seen 2026-12-02), so a fresh link is generated every run.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File tools\get-iso-link.ps1 -OutFile <path>
#
# The link is written to OutFile (no trailing newline). The script prints
# the link to the console as well.
#
# Exit codes: 0 = link written to OutFile; 1 = failed (the message says
# what to do next).
# All output is in English. This script is pure ASCII with CRLF endings.

param(
    [string]$IsoFileName = "zh-tw_windows_11_enterprise_ltsc_2024_x64_dvd_6287d84d.iso",
    [Parameter(Mandatory = $true)]
    [string]$OutFile
)
$script:ToolsDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:ToolsDir "ps2-compat.ps1")

$ErrorActionPreference = "Stop"

$ApiUrl = ("https://ntriver.org/api/drive/generate-link?filename={0}" -f $IsoFileName)

function Fail([string]$Message) {
    throw $Message
}

try {
    Write-Host "[1/2] Calling the ntriver API for a fresh ISO link..."
    Write-Host ("      {0}" -f $ApiUrl)
    $url = $null
    try {
        $resp = Invoke-RestMethod -Method Put -Uri $ApiUrl -Headers @{"X-Original-Referrer"="direct"} -TimeoutSec 60 -ErrorAction Stop
        if ($null -ne $resp -and $null -ne $resp.url) {
            $url = [string]$resp.url
        }
    } catch {
        Write-Host ("      Invoke-RestMethod failed ({0}); trying raw content." -f $_.Exception.Message)
    }
    if ([string]::IsNullOrEmpty($url)) {
        $raw = (Invoke-WebRequest -Method Put -Uri $ApiUrl -Headers @{"X-Original-Referrer"="direct"} -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop).Content
        if ($raw -match '"url"\s*:\s*"([^"]+)"') {
            $url = $Matches[1]
        }
    }
    if ([string]::IsNullOrEmpty($url)) {
        Fail "The ntriver API did not return a URL. Check the network and try again."
    }
    if ($url -notlike "http*") {
        Fail ("The ntriver API returned something that is not a URL: {0}" -f $url)
    }

    Write-Host "[2/2] Validating the link..."
    try {
        $head = Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
        $len = $head.Headers["Content-Length"]
        if ($null -ne $len) {
            $n = 0
            if ([long]::TryParse([string]$len, [ref]$n)) {
                Write-Host ("      Link answers HEAD, Content-Length {0} bytes." -f $n)
                if ($n -lt 100000000) {
                    Fail ("The link answers HEAD but reports only {0} bytes; Win7 ISOs are about 2.5-3.6 GB. The link looks wrong; do not use it." -f $n)
                }
            }
        }
    } catch {
        Write-Host ("      HEAD check failed ({0}); continuing anyway, the installer will verify the ISO size and SHA." -f $_.Exception.Message)
    }

    [System.IO.File]::WriteAllText($OutFile, $url, [System.Text.Encoding]::ASCII)
    Write-Host ""
    Write-Host "[OK] Fresh ISO link generated (valid about 6 hours):"
    Write-Host ("  {0}" -f $url)
    exit 0
} catch {
    Write-Host ""
    Write-Host ("FAILED: {0}" -f $_.Exception.Message)
    exit 1
}
