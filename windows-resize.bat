@echo off
mode con cp select=437 >nul

for /f "tokens=2" %%a in ('echo list vol ^| diskpart ^| findstr /i "\<@installer_part_label@\>"') do (echo select vol %%a & echo delete partition) | diskpart
REM Section 82: do NOT extend C: into the middle space.
REM C stays at the chosen OS size; first-boot DONE creates
REM D: MYDATA in the unallocated middle space instead.
del "%~f0"
