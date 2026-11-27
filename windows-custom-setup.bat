@echo off
chcp 65001 >nul
REM ============================================================
REM 使用者自訂首次開機腳本（pkjoe88/reinstall fork 專屬）
REM 首次開機時由 SetupComplete.cmd 自動執行（SYSTEM 身分，
REM 在首次登入之前跑）。
REM
REM 內容：只做 WinNTSetup「個人調整」截圖上勾選的項目
REM （2026-11-27 逐項放大截圖核對，見 CHANGES.md 第 8 節）。
REM 使用者層級的設定寫進 Default 使用者登錄檔，新帳號首次登入即生效。
REM 跑完自行刪除。
REM
REM 本檔為 UTF-8 with BOM＋開頭 chcp 65001 雙重保險：cmd 讀到 BOM 或
REM 切到 UTF-8 才會正確解中文，右鍵選單的「命令提示符」才不會亂碼。
REM ============================================================

REM ================= 1. 系統層級（HKLM） =================

REM 右鍵功能表加「命令提示符」（資料夾、磁碟機、空白處）
REM 注意：Win11 新版右鍵選單會把它收到「顯示更多選項」裡。
reg add "HKCR\Directory\shell\cmd" /ve /t REG_SZ /d "命令提示符" /f
reg add "HKCR\Directory\shell\cmd\command" /ve /t REG_SZ /d "cmd.exe /s /k pushd \"%%V\"" /f
reg add "HKCR\Drive\shell\cmd" /ve /t REG_SZ /d "命令提示符" /f
reg add "HKCR\Drive\shell\cmd\command" /ve /t REG_SZ /d "cmd.exe /s /k pushd \"%%V\"" /f
reg add "HKCR\Directory\Background\shell\cmd" /ve /t REG_SZ /d "命令提示符" /f
reg add "HKCR\Directory\Background\shell\cmd\command" /ve /t REG_SZ /d "cmd.exe /s /k pushd \"%%V\"" /f

REM 禁止下載檔案的安全警告（不保留區域資訊）
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Attachments" /v SaveZoneInformation /t REG_DWORD /d 1 /f

REM 禁用 Windows 更新後自動重啟
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU" /v NoAutoRebootWithLoggedOnUsers /t REG_DWORD /d 1 /f

REM 禁用第一次登錄動畫（Win8 的設定，Win11 上沒作用；截圖有勾，照寫）
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableFirstLogonAnimation /t REG_DWORD /d 0 /f

REM 禁用系統還原（原則＋服務兩處）
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore" /v DisableSR /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore" /v DisableConfig /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore" /v DisableSR /t REG_DWORD /d 1 /f

REM 禁用系統故障時自動重啟
reg add "HKLM\SYSTEM\CurrentControlSet\Control\CrashControl" /v AutoReboot /t REG_DWORD /d 0 /f

REM 使用者帳戶控制：不全關，改成「管理員自動允許、不跳提示、不切安全桌面」
REM （EnableLUA=0 會壞 Store/UWP，也可能壞首次登入；JFX 自己說過它造成
REM 重開機問題。效果：點什麼都不會再跳 UAC 提示。如堅持全關，取消下面
REM 那行的註解。）
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v ConsentPromptBehaviorAdmin /t REG_DWORD /d 0 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v PromptOnSecureDesktop /t REG_DWORD /d 0 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableInstallerDetection /t REG_DWORD /d 0 /f
REM reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableLUA /t REG_DWORD /d 0 /f

REM 禁用 Windows Defender（JFX Defender.reg 的做法，首次開機時盡力而為；
REM 只設 DisableAntiSpyware 在 24H2 上沒用，整套才有機會。竄改防護若已
REM 啟動，部分值可能被還原。真正可靠的做法是離線改映像，見 CHANGES.md
REM 第 7 節。）
reg delete "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" /v SecurityHealth /f >nul 2>&1
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer" /v SmartScreenEnabled /t REG_SZ /d Off /f
reg add "HKLM\SOFTWARE\Microsoft\Windows Defender" /v DisableAntiSpyware /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows Defender" /v DisableAntiVirus /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows Defender\Features" /v TamperProtection /t REG_DWORD /d 0 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows Defender\Real-Time Protection" /v DisableRealtimeMonitoring /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows Defender\Real-Time Protection" /v DisableAntiSpywareRealtimeProtection /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows Defender\Real-Time Protection" /v DpaDisabled /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows Defender" /v DisableAntiSpyware /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows Defender" /v DisableAntiVirus /t REG_DWORD /d 1 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\MpCmdRun.exe" /v Debugger /t REG_SZ /d NUL /f
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\MsMpEng.exe" /v Debugger /t REG_SZ /d NUL /f
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\smartscreen.exe" /v Debugger /t REG_SZ /d NUL /f
reg add "HKLM\SYSTEM\CurrentControlSet\Services\WinDefend" /v Start /t REG_DWORD /d 4 /f
sc config WinDefend start= disabled >nul 2>&1
sc stop WinDefend >nul 2>&1

REM 禁用休眠
powercfg /hibernate off

REM MergeIDE：讓 IDE/AHCI/NVMe 開機驅動隨開機載入（換硬體搬映像才需要；
REM 原機重灌本來就有，寫了也無害。完整版還包含 CriticalDeviceDatabase
REM 的裝置 ID，這裡只寫服務啟動值。）
reg add "HKLM\SYSTEM\CurrentControlSet\Services\pciide" /v Start /t REG_DWORD /d 0 /f
reg add "HKLM\SYSTEM\CurrentControlSet\Services\intelide" /v Start /t REG_DWORD /d 0 /f
reg add "HKLM\SYSTEM\CurrentControlSet\Services\atapi" /v Start /t REG_DWORD /d 0 /f
reg add "HKLM\SYSTEM\CurrentControlSet\Services\storahci" /v Start /t REG_DWORD /d 0 /f
reg add "HKLM\SYSTEM\CurrentControlSet\Services\iaStorV" /v Start /t REG_DWORD /d 0 /f

REM 禁用 Windows Search 服務
sc config WSearch start= disabled
sc stop WSearch >nul 2>&1

REM 禁用 Windows 保留儲存空間
DISM.exe /Online /Set-ReservedStorageState /State:Disabled

REM 移除 OneDrive：直接刪安裝程式（WinNTSetup 的做法），OOBE 就不會跑它；
REM 再加原則擋同步用戶端。注意：安裝程式被刪後，下次功能更新可能補回來。
taskkill /f /im OneDrive.exe >nul 2>&1
takeown /f "%SystemRoot%\System32\OneDriveSetup.exe" >nul 2>&1
icacls "%SystemRoot%\System32\OneDriveSetup.exe" /grant SYSTEM:F >nul 2>&1
del /f "%SystemRoot%\System32\OneDriveSetup.exe" >nul 2>&1
takeown /f "%SystemRoot%\SysWOW64\OneDriveSetup.exe" >nul 2>&1
icacls "%SystemRoot%\SysWOW64\OneDriveSetup.exe" /grant SYSTEM:F >nul 2>&1
del /f "%SystemRoot%\SysWOW64\OneDriveSetup.exe" >nul 2>&1
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive" /v DisableFileSyncNGSC /t REG_DWORD /d 1 /f

REM ================= 2. 使用者層級（寫進 Default profile） =================
REM 新帳號（root、Administrator）首次登入時繼承這些設定。
reg load HKU\DefaultUser "%SystemDrive%\Users\Default\NTUSER.DAT"
if errorlevel 1 goto :skip_user

REM 檔案總管不用核取方塊選取項目（截圖第一項）
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v AutoCheckSelect /t REG_DWORD /d 0 /f
REM 顯示已知檔案類型的副檔名
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v HideFileExt /t REG_DWORD /d 0 /f
REM 桌面顯示「我的電腦」圖示
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {20D04FE0-3AEA-1069-A2D8-08002B30309D} /t REG_DWORD /d 0 /f
REM 啟動到桌面（Win11 本來就進桌面；截圖有勾，照寫）
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\StartPage" /v OpenAtLogon /t REG_DWORD /d 0 /f
REM 新建快捷方式不加「快捷方式」字樣
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer" /v link /t REG_BINARY /d 00000000 /f

reg unload HKU\DefaultUser
:skip_user

del "%~f0"
