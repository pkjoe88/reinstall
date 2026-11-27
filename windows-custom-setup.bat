@echo off
REM ============================================================
REM 使用者自訂首次開機腳本（pkjoe88/reinstall fork 專屬）
REM 首次開機時由 SetupComplete.cmd 自動執行（SYSTEM 身分，
REM 在首次登入之前跑）。
REM
REM 內容：WinNTSetup「個人調整」風格的系統優化（2026-11-27 阿達指定，
REM 照截圖上勾選的項目）。
REM 使用者層級的設定寫進 Default 使用者登錄檔，新帳號首次登入即生效。
REM 跑完自行刪除。
REM ============================================================

REM ================= 1. 系統層級（HKLM） =================

REM 右鍵功能表加「命令提示符」（資料夾、磁碟機、空白處）
reg add "HKCR\Directory\shell\cmd" /ve /t REG_SZ /d "命令提示符" /f
reg add "HKCR\Directory\shell\cmd\command" /ve /t REG_SZ /d "cmd.exe /s /k pushd \"%%V\"" /f
reg add "HKCR\Drive\shell\cmd" /ve /t REG_SZ /d "命令提示符" /f
reg add "HKCR\Drive\shell\cmd\command" /ve /t REG_SZ /d "cmd.exe /s /k pushd \"%%V\"" /f
reg add "HKCR\Directory\Background\shell\cmd" /ve /t REG_SZ /d "命令提示符" /f
reg add "HKCR\Directory\Background\shell\cmd\command" /ve /t REG_SZ /d "cmd.exe /s /k pushd \"%%V\"" /f

REM 刪除快捷方式小箭頭
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Shell Icons" /v 29 /t REG_SZ /d "%SystemRoot%\System32\shell32.dll,-50" /f

REM 禁用 Windows 更新後自動重啟
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" /v NoAutoRebootWithLoggedOnUsers /t REG_DWORD /d 1 /f

REM 禁用第一次登入動畫
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableFirstLogonAnimation /t REG_DWORD /d 0 /f

REM 禁用鎖定畫面
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\Personalization" /v NoLockScreen /t REG_DWORD /d 1 /f

REM 禁用系統還原
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore" /v DisableSR /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore" /v DisableConfig /t REG_DWORD /d 1 /f

REM 禁用系統故障時自動重啟
reg add "HKLM\SYSTEM\CurrentControlSet\Control\CrashControl" /v AutoReboot /t REG_DWORD /d 0 /f

REM 禁用使用者帳戶控制（UAC，重開機後生效）
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableLUA /t REG_DWORD /d 0 /f

REM 禁用 Windows Defender（若竄改防護開著，可能會被還原）
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows Defender" /v DisableAntiSpyware /t REG_DWORD /d 1 /f
powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "Set-MpPreference -DisableRealtimeMonitoring $true"

REM 禁用休眠
powercfg /hibernate off

REM 禁用 Windows Search 服務
sc config WSearch start= disabled
sc stop WSearch >nul 2>&1

REM 禁用 Windows 保留儲存空間
DISM.exe /Online /Set-ReservedStorageState /State:Disabled

REM 移除 OneDrive（執行解除安裝程式）
taskkill /f /im OneDrive.exe >nul 2>&1
if exist "%SystemRoot%\System32\OneDriveSetup.exe" "%SystemRoot%\System32\OneDriveSetup.exe" /uninstall
if exist "%SystemRoot%\SysWOW64\OneDriveSetup.exe" "%SystemRoot%\SysWOW64\OneDriveSetup.exe" /uninstall

REM ================= 2. 使用者層級（寫進 Default profile） =================
REM 新帳號（root、Administrator）首次登入時繼承這些設定。
reg load HKU\DefaultUser "%SystemDrive%\Users\Default\NTUSER.DAT"
if errorlevel 1 goto :skip_user

REM 顯示隱藏檔案和資料夾
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v Hidden /t REG_DWORD /d 1 /f
REM 顯示已知檔案類型的副檔名
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v HideFileExt /t REG_DWORD /d 0 /f
REM 桌面顯示「我的電腦」圖示
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {20D04FE0-3AEA-1069-A2D8-08002B30309D} /t REG_DWORD /d 0 /f
REM 新建快捷方式不加「快捷方式」字樣
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer" /v link /t REG_BINARY /d 00000000 /f

reg unload HKU\DefaultUser
:skip_user

del "%~f0"
