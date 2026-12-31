@echo off
REM Section 109: no chcp 65001. On Win7 cmd it breaks redirection
REM and set /p (cannot write to specified device) and makes the log
REM UTF-8 while the GUI reads cp950. This file is pure ASCII.
REM prepare-and-reinstall.bat
REM One-click prepare and reinstall for Windows 11 Enterprise LTSC 2024 (zh-TW, converted to IoTEnterpriseS in first-boot).
REM Run this file as Administrator on the target machine. It runs the
REM preparation steps in order, then starts reinstall.bat automatically:
REM   Step 1. Build the REINSTALL-DATA partition
REM   Step 1b. (preserve mode only) Copy the preserved partition
REM   contents into DATA, because trans.sh deletes every non-DATA
REM   partition during the reinstall
REM   Step 2. Back up ALL drivers (plus NIC zip) into DATA
REM   Step 3. Download the latest cumulative update into DATA\updates
REM   Step 4. Check NetFx3 CAB cache in DATA\fod (no download; zh-TW ISO)
REM   Step 4b. Cache HEU_KMS_Activator.zip into the DATA cache
REM   (best-effort; first-boot extracts it to D:\HEU_KMS_Activator\
REM   after the reinstall, because the prepare-time D: partition
REM   is deleted by trans.sh. Section 105: Win7 carries no MAS.)
REM   Step 5. Generate a fresh ISO download link
REM   Step 6. Run reinstall.bat
REM If any step fails, the script stops and does NOT start the reinstall.
REM The reinstall itself will ask for the root account password in stage-1
REM and print the WEB log URL, SSH info and the reboot command. It does
REM NOT reboot by itself: copy the URL first, then reboot manually.
REM See docs/prepare-and-reinstall.md for the full flow and limits.
REM
REM Order note: DATA is built FIRST, before the driver backup. The backup
REM script saves the zip into DATA only when DATA already exists; without
REM DATA it falls back to a GitHub upload, which needs gh login and is not
REM the local flow this script is for. So the build order is DATA, backup,
REM updates, FoD CABs, ISO link, reinstall, even though the user lists
REM backup first.
REM
REM Preserve note: if the user asks to keep the last partition, Step 1
REM passes -PreserveLast to build-data-partition.ps1, which never shrinks,
REM deletes, or relabels it and only builds DATA in the free space after
REM it. Step 1b then copies the kit (and, if asked, the whole preserved
REM drive) into DATA:\preserved-D\, because trans.sh deletes the preserved
REM partition itself during the reinstall; only the files in DATA survive.
REM
REM This file is pure ASCII with CRLF endings, no BOM, no chcp.
REM Chinese appears only in REM comments and prompt strings.
REM
REM Command-line arguments (2026-12-11, GUI): prepare-and-reinstall.bat [OS_SIZE] [Y|N] [Y|N]
REM   %1 = OS size in GB (number, minimum 40); empty or invalid = ask
REM   %2 = preserve the last partition (Y/N); empty or invalid = ask
REM   %3 = also copy the whole preserved drive (Y/N, preserve mode only)
REM Each argument is used once: if it fails validation the script asks
REM instead of looping on the bad value. No arguments = ask everything.
REM Do not put a bare parenthesis in an echo line inside an IF or FOR block.
REM All user-visible messages go through the :log subroutine, and error
REM exits go through the :fail labels below, so no echo sits inside a block.

setlocal
cd /d "%~dp0"

REM --- configuration ---
REM Section 87: Win7 independent kit. Args: %4 edition, %5 arch,
REM %6 boot mode. Editions share ISOs where the WIM already holds
REM several editions: Ultimate ISO also carries Home Premium;
REM Enterprise and Professional VL have their own ISOs; Embedded
REM Standard 7 SP1 runtime plus zh-TW MUI from the MUI ISO.
set "EDITION=%~4"
if not "%EDITION%"=="ENTERPRISE" if not "%EDITION%"=="PROVL" if not "%EDITION%"=="HOMEPREMIUM" if not "%EDITION%"=="EMBEDDED" set "EDITION=ULTIMATE"
set "ARCH=%~5"
if not "%ARCH%"=="x86" set "ARCH=x64"
REM x86 cannot UEFI-boot; force MBR. x64 may use either; MBR is
REM the main path for Legacy-only machines, UEFI needs CSM on
REM and Secure Boot off for Win7.
set "BOOTMODE=%~6"
if not "%BOOTMODE%"=="MBR" set "BOOTMODE=UEFI"
if "%ARCH%"=="x86" set "BOOTMODE=MBR"
set "FORCE_BOOT_ARG="
if "%BOOTMODE%"=="MBR" set "FORCE_BOOT_ARG=--force-boot-mode bios"
set "MUI_FILENAME="
if "%EDITION%"=="ULTIMATE" if "%ARCH%"=="x64" set "ISO_FILENAME=tw_windows_7_ultimate_with_sp1_x64_dvd_u_677414.iso"
if "%EDITION%"=="ULTIMATE" if "%ARCH%"=="x86" set "ISO_FILENAME=tw_windows_7_ultimate_with_sp1_x86_dvd_u_677488.iso"
if "%EDITION%"=="HOMEPREMIUM" if "%ARCH%"=="x64" set "ISO_FILENAME=tw_windows_7_ultimate_with_sp1_x64_dvd_u_677414.iso"
if "%EDITION%"=="HOMEPREMIUM" if "%ARCH%"=="x86" set "ISO_FILENAME=tw_windows_7_ultimate_with_sp1_x86_dvd_u_677488.iso"
if "%EDITION%"=="ENTERPRISE" if "%ARCH%"=="x64" set "ISO_FILENAME=tw_windows_7_enterprise_with_sp1_x64_dvd_u_677689.iso"
if "%EDITION%"=="ENTERPRISE" if "%ARCH%"=="x86" set "ISO_FILENAME=tw_windows_7_enterprise_with_sp1_x86_dvd_u_677723.iso"
if "%EDITION%"=="PROVL" if "%ARCH%"=="x64" set "ISO_FILENAME=tw_windows_7_professional_with_sp1_vl_build_x64_dvd_u_677829.iso"
if "%EDITION%"=="PROVL" if "%ARCH%"=="x86" set "ISO_FILENAME=tw_windows_7_professional_with_sp1_vl_build_x86_dvd_u_677771.iso"
if "%EDITION%"=="EMBEDDED" if "%ARCH%"=="x64" set "ISO_FILENAME=en_windows_embedded_standard_7_sp1_runtime_x64_dvd_651894.iso"
if "%EDITION%"=="EMBEDDED" if "%ARCH%"=="x86" set "ISO_FILENAME=en_windows_embedded_standard_7_sp1_runtime_x86_dvd_651894.iso"
if "%EDITION%"=="EMBEDDED" if "%ARCH%"=="x64" set "MUI_FILENAME=en_windows_embedded_standard_7_sp1_for_mui_x64_dvd_669676.iso"
if "%EDITION%"=="EMBEDDED" if "%ARCH%"=="x86" set "MUI_FILENAME=en_windows_embedded_standard_7_sp1_for_mui_x86_dvd_669659.iso"
set "IMAGE_NAME=Windows 7 ULTIMATE"
if "%EDITION%"=="ENTERPRISE" set "IMAGE_NAME=Windows 7 ENTERPRISE"
if "%EDITION%"=="PROVL" set "IMAGE_NAME=Windows 7 PROFESSIONAL"
if "%EDITION%"=="HOMEPREMIUM" set "IMAGE_NAME=Windows 7 HOMEPREMIUM"
if "%EDITION%"=="EMBEDDED" set "IMAGE_NAME=Windows Embedded Standard 7"
set "TOOLS_DIR=%~dp0"
set "REINSTALL_BAT=%~dp0..\reinstall.bat"
set "LOG_FILE=%~dp0prepare-win7.log"
set "ISO_URL_FILE=%TEMP%\prepare-win7-iso-url.txt"

echo ============================================================ > "%LOG_FILE%"
echo prepare-win7 started %DATE% %TIME% >> "%LOG_FILE%"
echo ============================================================ >> "%LOG_FILE%"

call :log "prepare-win7: one-click prepare and reinstall"
call :log "Log file: %LOG_FILE%"

REM --- admin check ---
fltmc >nul 2>&1
if errorlevel 1 goto :not_admin
call :log "Running as Administrator."

REM --- required files check ---
if not exist "%TOOLS_DIR%build-data-partition.ps1" goto :missing_files
if not exist "%TOOLS_DIR%backup-preserved-d.ps1" goto :missing_files
if not exist "%TOOLS_DIR%backup-nic-driver.ps1" goto :missing_files
if not exist "%TOOLS_DIR%download-win7-extras.ps1" goto :missing_files
if not exist "%TOOLS_DIR%cache-heu.ps1" goto :missing_files
if not exist "%TOOLS_DIR%setup-line-notify.ps1" goto :missing_files
if not exist "%TOOLS_DIR%get-iso-link.ps1" goto :missing_files
if not exist "%TOOLS_DIR%ps2-compat.ps1" goto :missing_files
if not exist "%REINSTALL_BAT%" goto :missing_files
call :log "All required files are present."

REM --- warn if geoip is missing ---
REM reinstall.bat downloads geoip with certutil at the start. If Defender
REM real-time protection blocks certutil, that download fails. This script
REM does not touch Defender; it only warns so the user can turn real-time
REM protection off first if the geoip download fails.
if not exist "%~dp0..\geoip" call :log "NOTE: no geoip file found next to reinstall.bat. If reinstall.bat fails downloading geoip, turn off Defender real-time protection and run this script again."

REM --- Section 81: Defender preflight, fail fast ---
REM 2026-12-22 live run: prepare finished all steps, then stage-1
REM died silently and both windows vanished, no error anywhere.
REM The log showed the geoip warning above, so Defender real-time
REM protection still on is the prime suspect (not proven). Turning
REM it off is a manual step before
REM stage-1, so check it here at the start instead of after the
REM 6-minute prepare. UNKNOWN (no Defender cmdlet, third-party AV)
REM never blocks; only a confirmed ON stops the run.
set "DEFENDER_RT=UNKNOWN"
for /f %%D in ('powershell -NoLogo -NoProfile -NonInteractive -Command "try { if ((Get-MpComputerStatus -ErrorAction Stop).RealTimeProtectionEnabled) { 'ON' } else { 'OFF' } } catch { 'UNKNOWN' }"') do set "DEFENDER_RT=%%D"
call :log "Defender real-time protection: %DEFENDER_RT%."
if "%DEFENDER_RT%"=="ON" goto :fail_defender

REM --- show system disk size before asking (2026-12-11: the old prompt
REM asked for OS size without showing the disk size or the DATA remainder,
REM so the user had to decide blind) ---
for /f %%G in ('powershell -NoLogo -NoProfile -NonInteractive -Command "$l=Get-WmiObject Win32_LogicalDiskToPartition | Where-Object { $_.Dependent -match 'C:' } | Select-Object -First 1; if ($l.Antecedent -match 'Disk #(\d+)') { $d=Get-WmiObject Win32_DiskDrive | Where-Object { $_.Index -eq [int]$Matches[1] }; [int]($d.Size / 1MB) }"') do set "DISK_MIB=%%G"
if not defined DISK_MIB goto :ask_os_size
if %DISK_MIB% LEQ 0 goto :ask_os_size
set /a DISK_GB=DISK_MIB / 1024
call :log "System disk: about %DISK_GB% GB."

REM --- command-line arguments: each is used once, then cleared ---
set "OS_ARG=%~1"
set "PRESERVE_ARG=%~2"
set "WHOLE_ARG=%~3"

REM --- ask OS size ---
:ask_os_size
set "OS_SIZE="
if not "%OS_ARG%"=="" set "OS_SIZE=%OS_ARG%"
set "OS_ARG="
if "%OS_SIZE%"=="" set /p "OS_SIZE=OS size in GB, default 140, minimum 40: "
if "%OS_SIZE%"=="" set "OS_SIZE=140"
echo %OS_SIZE%| findstr /r "^[0-9][0-9]*$" >nul
if errorlevel 1 goto :bad_os_size
if %OS_SIZE% LSS 40 goto :bad_os_size
call :log "OS size: %OS_SIZE% GB"
if not defined DISK_MIB goto :os_size_ok
REM Section 81: estimate follows the Section 77/79 layout. DATA is
REM fixed 20 GB at the disk tail (section 99); the middle remainder is MYDATA.
REM The old formula reported MYDATA+DATA combined as the DATA size
REM (2026-12-22 log said 67 GB) and let an oversized OS through to
REM fail in build-data-partition instead of here.
set /a MYDATA_MIB=DISK_MIB - 1041 - OS_SIZE*1024 - 5300 - 20480
if %MYDATA_MIB% LSS 0 goto :bad_os_size_data
set /a MYDATA_GB=MYDATA_MIB / 1024
call :log "Estimated layout: C OS %OS_SIZE% GB, D MYDATA about %MYDATA_GB% GB, REINSTALL-DATA fixed 20 GB at disk tail."
goto :os_size_ok
:bad_os_size_data
set /a MAX_OS_GB=(DISK_MIB - 1041 - 5300 - 20480) / 1024
call :log "OS size %OS_SIZE% GB leaves no room for the installer plus the fixed 20 GB REINSTALL-DATA on this disk. Maximum OS size here is %MAX_OS_GB% GB. Enter a smaller size."
goto :ask_os_size
:bad_os_size
call :log "Invalid OS size. Enter a number, minimum 40."
goto :ask_os_size
:os_size_ok

REM --- ask whether to preserve the last partition ---
:ask_preserve
set "PRESERVE_ANSWER="
if not "%PRESERVE_ARG%"=="" set "PRESERVE_ANSWER=%PRESERVE_ARG%"
set "PRESERVE_ARG="
if "%PRESERVE_ANSWER%"=="" set /p "PRESERVE_ANSWER=Keep the last partition as it is and build DATA after it? (Y/N, default N): "
if "%PRESERVE_ANSWER%"=="" set "PRESERVE_ANSWER=N"
if /i "%PRESERVE_ANSWER%"=="Y" goto :preserve_yes
if /i "%PRESERVE_ANSWER%"=="N" goto :preserve_no
call :log "Please answer Y or N."
goto :ask_preserve
:preserve_yes
set "PRESERVE_FLAG=-PreserveLast"
call :log "Preserve mode: the last partition will not be shrunk, deleted, or relabelled."
goto :preserve_done
:preserve_no
set "PRESERVE_FLAG="
:preserve_done

REM --- Step 1: build DATA ---
call :log "[1/5] Building the REINSTALL-DATA partition..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%build-data-partition.ps1" -OsSizeGb %OS_SIZE% -BootMode %BOOTMODE% -Variant WIN7 %PRESERVE_FLAG%
if errorlevel 1 goto :fail_data
call :log "[1/5] REINSTALL-DATA partition is ready."

REM --- Preserve backup (only when -PreserveLast was used) ---
REM DATA now exists, so the preserved contents can be copied into it.
REM This must run before reinstall.bat: trans.sh deletes the preserved
REM partition during the reinstall, so only files in DATA survive.
if "%PRESERVE_FLAG%"=="" goto :skip_preserve_backup
call :log "[preserve] Backing up the preserved partition contents into DATA..."
:ask_whole_drive
set "WHOLE_ANSWER="
if not "%WHOLE_ARG%"=="" set "WHOLE_ANSWER=%WHOLE_ARG%"
set "WHOLE_ARG="
if "%WHOLE_ANSWER%"=="" set /p "WHOLE_ANSWER=Also copy the whole preserved drive into DATA? (Y/N, default N): "
if "%WHOLE_ANSWER%"=="" set "WHOLE_ANSWER=N"
if /i "%WHOLE_ANSWER%"=="Y" goto :whole_drive_yes
if /i "%WHOLE_ANSWER%"=="N" goto :whole_drive_no
call :log "Please answer Y or N."
goto :ask_whole_drive
:whole_drive_yes
set "WHOLE_FLAG=-WholeDrive"
goto :whole_drive_done
:whole_drive_no
set "WHOLE_FLAG="
:whole_drive_done
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%backup-preserved-d.ps1" -KitPath "%~dp0.." %WHOLE_FLAG%
if errorlevel 1 goto :fail_preserve
call :log "[preserve] Preserved contents are backed up in DATA:\preserved-D\."
call :log "[preserve] WARNING: trans.sh deletes every non-DATA partition during the reinstall."
call :log "[preserve] WARNING: The preserved partition itself will be gone. Take its files back from DATA after the reinstall."
:skip_preserve_backup

REM --- Step 2: driver backup ---
call :log "[2/5] Backing up all drivers into DATA (NIC zip plus full DISM export)..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%backup-nic-driver.ps1" -Arch %ARCH%
if errorlevel 1 goto :fail_backup
call :log "[2/5] Driver backup step done."

REM --- Step 3: download .msu ---
call :log "[3/5] Caching Win7 extras into DATA win7 folder..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%download-win7-extras.ps1" -Edition %EDITION% -Arch %ARCH% -MuiIsoFileName "%MUI_FILENAME%"
if errorlevel 1 goto :fail_msu
call :log "[3/5] Win7 extras are ready."

REM --- Step 4: check FoD cache ---
call :log "[4/5] No FoD step for Win7; skipped."

REM --- Step 4b: cache the HEU spare copy in DATA (best-effort) ---
REM Section 101/105: the user-supplied HEU_KMS_Activator.zip goes
REM into the DATA cache and first-boot extracts it to D: in the
REM DONE stage (never executed). Win7 carries no MAS; cache-heu.ps1
REM also deletes any stale MAS zip from the DATA cache. A failure
REM here never stops the flow: it logs a WARNING and exits 0.
call :log "[4b/5] Caching HEU_KMS_Activator.zip in DATA (best-effort)..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%cache-heu.ps1"
call :log "[4b/5] HEU spare copy step done. See the lines above for cached or WARNING."
call :log "[4c/5] LINE completion notification setup (optional, blank to skip)..."
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%setup-line-notify.ps1"
call :log "[4c/5] LINE setup step done."

REM --- Step 5: generate a fresh ISO link ---
call :log "[5/5] Generating a fresh ISO download link..."
if exist "%ISO_URL_FILE%" del /q "%ISO_URL_FILE%" >nul 2>&1
powershell -NoProfile -ExecutionPolicy Bypass -File "%TOOLS_DIR%get-iso-link.ps1" -IsoFileName "%ISO_FILENAME%" -OutFile "%ISO_URL_FILE%"
if errorlevel 1 goto :fail_iso
if not exist "%ISO_URL_FILE%" goto :fail_iso
set "ISO_URL="
set /p ISO_URL=<"%ISO_URL_FILE%"
if "%ISO_URL%"=="" goto :fail_iso
call :log "[5/5] Fresh ISO link generated."

REM --- summary and confirmation ---
call :log "All preparation steps are done."
call :log "OS size: %OS_SIZE% GB"
if not "%PRESERVE_FLAG%"=="" call :log "Preserve mode: the last partition contents are backed up in DATA:\preserved-D\."
call :log "ISO link: fresh link, valid about 6 hours."
call :log "Next: reinstall.bat will ask for the root account password, then print the WEB log URL, SSH info and the reboot command. It does NOT reboot by itself: copy the URL first, then reboot manually."
call :log "Press Ctrl+C now to abort, or wait 10 seconds to start the reinstall."
timeout /t 10

REM --- Step 6: run reinstall.bat ---
REM Section 84: reinstall.bat only downloads reinstall.sh when it
REM is missing, so a stale copy next to it silently runs old code
REM (2026-12-23: three runs hit the pre-section-83 7z segfault).
REM Always delete the cached copy so stage-1 fetches current code.
if exist "%~dp0..\reinstall.sh" del /q "%~dp0..\reinstall.sh" >nul 2>&1
call :log "[6/6] Starting reinstall.bat..."
call "%REINSTALL_BAT%" windows --iso "%ISO_URL%" --image-name "%IMAGE_NAME%" --os-size-gb %OS_SIZE% %FORCE_BOOT_ARG%
set "REINSTALL_EXIT=%ERRORLEVEL%"
call :log "reinstall.bat finished. Exit code: %REINSTALL_EXIT%"
REM Section 112: never tell the user to reboot unless the GRUB
REM boot config actually landed. 2026-12-31 stage-1 died on a
REM console echo after GRUB install, grub.cfg was missing, and
REM reboot landed on the grub> prompt.
set "GRUBCFG=%SystemDrive%\grub.cfg"
if "%BOOTMODE%"=="MBR" set "GRUBCFG=%SystemDrive%\grub\grub.cfg"
if not exist "%GRUBCFG%" goto :fail_grubcfg
for %%A in ("%GRUBCFG%") do if %%~zA LSS 100 goto :fail_grubcfg
call :log "grub.cfg verified: %GRUBCFG% - safe to reboot into stage-1."
exit /b %REINSTALL_EXIT%

:fail_grubcfg
call :log "[FAIL] grub.cfg is missing or empty: %GRUBCFG% - stage-1 did not finish writing the boot config."
call :log "[FAIL] Do NOT reboot (you would land on the grub> prompt). Fix the cause above and run this script again."
exit /b 1

:not_admin
call :log "[FAIL] Please run this script as Administrator."
call :log "[FAIL] Right-click prepare-and-reinstall.bat and choose Run as administrator."
exit /b 1

:missing_files
call :log "[FAIL] A required file is missing. Run this script from the fork tools folder with reinstall.bat in the parent folder."
call :log "[FAIL] Needed: build-data-partition.ps1, backup-preserved-d.ps1, backup-nic-driver.ps1, download-win7-extras.ps1, cache-heu.ps1, setup-line-notify.ps1, get-iso-link.ps1, ps2-compat.ps1, and ..\reinstall.bat."
exit /b 1

:fail_defender
call :log "[FAIL] Defender real-time protection is ON. Stage-1 downloads geoip and Cygwin with certutil and dies silently when Defender blocks it."
call :log "[FAIL] Turn off Defender real-time protection first, then run this script again. Nothing was changed yet."
exit /b 1

:fail_data
call :log "[FAIL] Step 1 failed: could not build the REINSTALL-DATA partition."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_preserve
call :log "[FAIL] Preserve backup failed: the preserved partition contents were not copied into DATA."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_backup
call :log "[FAIL] Step 2 failed: NIC driver hard gate did not pass (Section 111)."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_msu
call :log "[FAIL] Step 3 failed: Win7 extras download did not complete."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1
:fail_fod
call :log "[FAIL] Step 4 failed: FoD CAB download did not complete."
call :log "[FAIL] See the log file for details. The reinstall was NOT started."
exit /b 1

:fail_iso
call :log "[FAIL] Step 5 failed: could not generate a fresh ISO download link."
call :log "[FAIL] Check the network and try again. The reinstall was NOT started."
exit /b 1

:log
echo [%DATE% %TIME%] %~1
echo [%DATE% %TIME%] %~1 >> "%LOG_FILE%"
exit /b 0
