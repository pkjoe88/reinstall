@echo off
REM First-boot launcher, Win7 branch (Section 87).
REM Embedded eCore has no PowerShell until the FeaturePack stage
REM installs it, so packages are DISM-installed here in bat first
REM (template order from DATA win7\packages\packages.txt), then
REM the machine reboots and this launcher runs the PS stages.
REM Non-Embedded editions have no packages.txt and go straight
REM to PowerShell. Pure ASCII, CRLF.
setlocal
if not exist "%SystemDrive%\first-boot-automation" mkdir "%SystemDrive%\first-boot-automation"
set "LOG=%SystemDrive%\first-boot-automation\first-boot-win7-bat.log"
set "MARKER=%SystemDrive%\first-boot-automation\packages-done.txt"
if exist "%MARKER%" goto :ps_stages
set "DATA_DRIVE="
for /f "tokens=2 delims==" %%D in ('wmic logicaldisk where "VolumeName='REINSTALL-DATA'" get DeviceID /value 2^>nul ^| findstr /b "DeviceID="') do set "DATA_DRIVE=%%D"
if "%DATA_DRIVE%"=="" goto :ps_stages
if not exist "%DATA_DRIVE%\win7\packages\packages.txt" goto :ps_stages
echo [%DATE% %TIME%] Embedded package stage starting >> "%LOG%"
for /f "usebackq delims=" %%P in ("%DATA_DRIVE%\win7\packages\packages.txt") do (
    echo [%DATE% %TIME%] DISM %%P >> "%LOG%"
    dism.exe /Online /Add-Package /PackagePath:"%DATA_DRIVE%\win7\packages\%%P" /NoRestart >> "%LOG%" 2>&1
)
echo done > "%MARKER%"
echo [%DATE% %TIME%] Package stage done, rebooting >> "%LOG%"
schtasks /create /tn FirstBootWin7 /tr "cmd /c %SystemDrive%\windows-first-boot.bat" /sc onstart /ru SYSTEM /rl HIGHEST /f >> "%LOG%" 2>&1
shutdown /r /t 5 /c "Win7 first-boot: package stage reboot"
exit /b 0
:ps_stages
powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%SystemDrive%\first-boot-win7.ps1"
exit /b 0
