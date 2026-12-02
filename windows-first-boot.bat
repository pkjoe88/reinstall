@echo off
REM First-boot automation launcher (pkjoe88/reinstall fork).
REM Runs tools/first-boot-setup.ps1 as SYSTEM from SetupComplete.cmd
REM or the startup Group Policy. The orchestrator is idempotent and
REM resumes across reboots through a scheduled task, so running this
REM more than once is harmless. Do not delete this file; the
REM orchestrator manages its own cleanup.
if not exist "%SystemDrive%\first-boot-automation" mkdir "%SystemDrive%\first-boot-automation"
powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%SystemDrive%\first-boot-setup.ps1"
exit /b 0
