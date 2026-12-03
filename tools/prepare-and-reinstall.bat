@echo off
REM prepare-and-reinstall.bat
REM One-click prepare and reinstall for Windows 11 IoT Enterprise LTSC 2024.
REM Run this file as Administrator on the target machine. It runs the
REM preparation steps in order, then starts reinstall.bat automatically:
REM   Step 1. Build the REINSTALL-DATA partition
REM   Step 2. Back up the NIC drivers into DATA
REM   Step 3. Download KB5132061 into DATA\updates
REM   Step 4. Generate a fresh ISO download link
REM   Step 5. Run reinstall.bat
REM If any step fails, the script stops and does NOT start the reinstall.
REM The reinstall itself will ask for the root account password in stage-1
REM and will reboot the machine into the installer.
REM See docs/prepare-and-reinstall.md for the full flow and limits.
REM
REM Order note: DATA is built FIRST, before the driver backup. The backup
REM script saves the zip into DATA only when DATA already exists; without
REM DATA it falls back to a GitHub upload, which needs gh login and is not
REM the local flow this script is for. So the build order is DATA, backup,
REM updates, ISO link, reinstall, even though the user lists backup first.
REM
REM This file is UTF-8 with BOM and CRLF endings. Commands are pure ASCII.
REM Chinese appears only in REM comments and prompt strings.
REM Do not put a bare parenthesis in an echo line inside an IF or FOR block.
REM All user-visible messages go through the :log subroutine, and error
REM exits go through the :fail labels below, so no echo sits inside a block.

setlocal
cd /d "%~dp0"

REM --- configuration ---
set "ISO_FILENAME=en-us_windows_11_iot_enterprise_ltsc_2024_x64_dvd_f6b14814.iso"
set "IMAGE_NAME=Windows 11 IoT Enterprise LTSC 2024"
set "TOOLS_DIR=%~dp0"
set "REINSTALL_BAT=%~dp0..\reinstall.bat"
set "LOG_FILE=%~dp0prepare-and-reinstall.log"
set "ISO_URL_FILE=%TEMP%\prepare-and-reinstall-iso-url.txt"

echo ============================================================ > "%LOG_FILE%"
echo prepare-and-reinstall started %DATE% %TIME% >> "%LOG_FILE%"
echo ============================================================ >> "%LOG_FILE%"

call :log "prepare-and-reinstall: one-click prepare and reinstall"
call :log "Log file: %LOG_FILE%"

REM --- admin check ---
fltmc >nul 2>&1
if errorlevel 1 goto :not_admin
call :log "Running as Administrator."

REM --- required files check ---
if not exist "%TOOLS_DIR%build-data-partition.ps1" goto :missing_files
if not exist "%TOOLS_DIR%backup-nic-driver.ps1" goto :missing_files
if not exist "%TOOLS_DIR%download-updates.ps1" goto :missing_files
if not exist "%TOOLS_DIR%get-iso-link.ps1" goto :missing_files
if not exist "%REINSTALL_BAT%" goto :missing_files
call :log "All required files are present."

REM --- warn if geoip is missing ---
REM reinstall.bat downloads geoip with certutil at the start. If Defender
REM real-time protection blocks certutil, that download fails. This script
REM does not touch Defender; it only warns so the user can turn real-time
REM protection off first if the geoip download fails.
if not exist "%~dp0..\geoip" call :log "NOTE: no geoip file found next to reinstall.bat. If reinstall.bat fails downloading geoip, turn off Defender real-time protection and run this script again."

REM --- ask OS size ---
:ask_os_size
set "OS_SIZE="
set /p "OS_SIZE=OS size in GB, default 140, minimum 40: "
if "%OS_SIZE%"=="" set "OS_SIZE=140"
echo %OS_SIZE% | findstr /r "^[0-9][0-9]*$" >nul
if errorlevel 1 goto :bad_os_size
if %OS_SIZE% LSS 40 goto :bad_os_size
call :log "OS size: %OS_SIZE% GB"
goto :os_size_ok
:bad_os_size
call :log "Invalid OS size. Enter a number, minimum 40."
goto :ask_os_size
:os_size_ok

REM --- Step 1: build DATA ---
call :log "[1/4] Building the REINSTALL-DATA partition..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%build-data-partition.ps1" -OsSizeGb %OS_SIZE%
if errorlevel 1 goto :fail_data
call :log "[1/4] REINSTALL-DATA partition is ready."

REM --- Step 2: driver backup ---
call :log "[2/4] Backing up the NIC drivers into DATA..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%backup-nic-driver.ps1"
if errorlevel 1 goto :fail_backup
call :log "[2/4] NIC driver backup done."

REM --- Step 3: download .msu ---
call :log "[3/4] Downloading KB5132061 into DATA updates folder..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%download-updates.ps1"
if errorlevel 1 goto :fail_msu
call :log "[3/4] KB5132061 is ready."

REM --- Step 4: generate a fresh ISO link ---
call :log "[4/4] Generating a fresh ISO download link..."
if exist "%ISO_URL_FILE%" del /q "%ISO_URL_FILE%" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%get-iso-link.ps1" -OutFile "%ISO_URL_FILE%"
if errorlevel 1 goto :fail_iso
if not exist "%ISO_URL_FILE%" goto :fail_iso
set "ISO_URL="
set /p ISO_URL=<"%ISO_URL_FILE%"
if "%ISO_URL%"=="" goto :fail_iso
call :log "[4/4] Fresh ISO link generated."

REM --- summary and confirmation ---
call :log "All preparation steps are done."
call :log "OS size: %OS_SIZE% GB"
call :log "ISO link: fresh link, valid about 6 hours."
call :log "Next: reinstall.bat will ask for the root account password, then reboot into the installer."
call :log "Press Ctrl+C now to abort, or wait 10 seconds to start the reinstall."
timeout /t 10

REM --- Step 5: run reinstall.bat ---
call :log "[5/5] Starting reinstall.bat..."
call "%REINSTALL_BAT%" windows --iso "%ISO_URL%" --image-name "%IMAGE_NAME%" --os-size-gb %OS_SIZE%
set "REINSTALL_EXIT=%ERRORLEVEL%"
call :log "reinstall.bat finished."
exit /b %REINSTALL_EXIT%

:not_admin
call :log "[FAIL] Please run this script as Administrator."
call :log "[FAIL] Right-click prepare-and-reinstall.bat and choose Run as administrator."
exit /b 1

:missing_files
call :log "[FAIL] A required file is missing. Run this script from the fork tools folder with reinstall.bat in the parent folder."
call :log "[FAIL] Needed: build-data-partition.ps1, backup-nic-driver.ps1, download-updates.ps1, get-iso-link.ps1, and ..\reinstall.bat."
exit /b 1

:fail_data
call :log "[FAIL] Step 1 failed: could not build the REINSTALL-DATA partition."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_backup
call :log "[FAIL] Step 2 failed: NIC driver backup did not complete."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_msu
call :log "[FAIL] Step 3 failed: KB5132061 download did not complete."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_iso
call :log "[FAIL] Step 4 failed: could not generate a fresh ISO download link."
call :log "[FAIL] Check the network and try again. The reinstall was NOT started."
exit /b 1

:log
echo [%DATE% %TIME%] %~1
echo [%DATE% %TIME%] %~1 >> "%LOG_FILE%"
exit /b 0
