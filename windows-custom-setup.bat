@echo off
chcp 65001 >nul
REM ============================================================
REM 使用者自訂首次開機腳本（pkjoe88/reinstall fork 專屬）
REM 首次開機時由 SetupComplete.cmd 自動執行（SYSTEM 身分，
REM 在首次登入之前跑）。
REM
REM 內容：只做 WinNTSetup「個人調整」截圖上勾選的項目
REM （2026-11-27 逐項放大截圖核對，見 CHANGES.md 第 8 節）。
REM 2026-11-30 另加阿達給的 4 個 .reg：UAC 全關、L2TP 過 NAT、
REM 右鍵「管理員取得所有權」、SMB 訪客驗證（見 CHANGES.md 第 9 節）。
REM 使用者層級的設定寫進 Default 使用者登錄檔，新帳號首次登入即生效。
REM 跑完自行刪除。
REM 2026-12-03 另加建立 user 帳號、自動登入改成 user、刪掉 root：
REM 個人用帳號（RDP／日常用），密碼跟 root 相同，見第 0 節
REM （CHANGES.md 第 24、25 節）。root 只在重灌時需要（Alpine
REM 重開機），Windows 建成之後 SSH 就沒用了，留著礙眼又多餘。
REM
REM 本檔為 UTF-8 with BOM＋開頭 chcp 65001 雙重保險：cmd 讀到 BOM 或
REM 切到 UTF-8 才會正確解中文，右鍵選單的「命令提示符」才不會亂碼。
REM ============================================================

REM ================= 0. 建立 user 帳號＋刪 root =================
REM 阿達指定（2026-12-03）：個人用帳號叫 user，RDP／日常用；裝完
REM 自動建好，不用手動建。密碼跟 root 相同，從
REM C:\Windows\Panther\Unattend.xml 讀出來（詳見
REM tools/create-user-account.ps1；密碼不寫 log、不印螢幕）。
REM 建好 user 後自動登入改成 user、再把 root 刪掉（root 只在重灌
REM 時需要，Windows 建成之後 SSH 就沒用了；最後只剩 user＋
REM Administrator 兩個帳號）。失敗不擋後面流程；腳本不在就跳過。
if exist "%SystemDrive%\create-user-account.ps1" powershell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%SystemDrive%\create-user-account.ps1"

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

REM 使用者帳戶控制：2026-11-30 阿達給了 DisableLUAC.reg，改成全關
REM （EnableLUA=0）。註：全關只會擋 Store／UWP 打包式 App（微軟官方
REM 文件有寫），LTSC 根本沒內建 Store，所以實際上沒影響；他之
REM 前也是這樣裝，沒出過問題。提示靜音三件套留著無害。
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v ConsentPromptBehaviorAdmin /t REG_DWORD /d 0 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v PromptOnSecureDesktop /t REG_DWORD /d 0 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableInstallerDetection /t REG_DWORD /d 0 /f
reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableLUA /t REG_DWORD /d 0 /f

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

REM L2TP VPN 過 NAT（2026-11-30 阿達給的 l2tp-nat.reg）：
REM 允許 L2TP/IPsec 在 NAT 後面建立連線。
reg add "HKLM\SYSTEM\CurrentControlSet\Services\PolicyAgent" /v AssumeUDPEncapsulationContextOnSendRule /t REG_DWORD /d 2 /f

REM 右鍵「管理員取得所有權」（2026-11-30 阿達給的 upload.reg）：
REM 檔案、exe、資料夾右鍵都能一鍵 takeown＋授權給 administrators。
REM 註：bat 裡 %%1 寫出來才是登錄檔裡的 %1。
reg add "HKCR\*\shell\runas" /ve /t REG_SZ /d "管理員取得所有權" /f
reg add "HKCR\*\shell\runas" /v NoWorkingDirectory /t REG_SZ /d "" /f
reg add "HKCR\*\shell\runas\command" /ve /t REG_SZ /d "cmd.exe /c takeown /f \"%%1\" && icacls \"%%1\" /grant administrators:F" /f
reg add "HKCR\*\shell\runas\command" /v IsolatedCommand /t REG_SZ /d "cmd.exe /c takeown /f \"%%1\" && icacls \"%%1\" /grant administrators:F" /f
reg add "HKCR\exefile\shell\runas2" /ve /t REG_SZ /d "管理員取得所有權" /f
reg add "HKCR\exefile\shell\runas2" /v NoWorkingDirectory /t REG_SZ /d "" /f
reg add "HKCR\exefile\shell\runas2\command" /ve /t REG_SZ /d "cmd.exe /c takeown /f \"%%1\" && icacls \"%%1\" /grant administrators:F" /f
reg add "HKCR\exefile\shell\runas2\command" /v IsolatedCommand /t REG_SZ /d "cmd.exe /c takeown /f \"%%1\" && icacls \"%%1\" /grant administrators:F" /f
reg add "HKCR\Directory\shell\runas" /ve /t REG_SZ /d "管理員取得所有權" /f
reg add "HKCR\Directory\shell\runas" /v NoWorkingDirectory /t REG_SZ /d "" /f
reg add "HKCR\Directory\shell\runas\command" /ve /t REG_SZ /d "cmd.exe /c takeown /f \"%%1\" /r /d y && icacls \"%%1\" /grant administrators:F /t" /f
reg add "HKCR\Directory\shell\runas\command" /v IsolatedCommand /t REG_SZ /d "cmd.exe /c takeown /f \"%%1\" /r /d y && icacls \"%%1\" /grant administrators:F /t" /f

REM SMB 訪客驗證（2026-11-30 阿達給的 upload-0b87a133.reg）：
REM 允許不安全的訪客登入、不強制簽章，連舊 NAS／無密碼分享用。
REM 注意：這會降低 SMB 安全性，只在區網內用。
reg add "HKLM\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" /v RequireSecuritySignature /t REG_DWORD /d 0 /f
reg add "HKLM\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" /v AllowInsecureGuestAuth /t REG_DWORD /d 1 /f

REM 關閉 Windows Defender 防火牆（私人／公用／網域三個設定檔全關）
REM 2026-12-02 阿達指定：截圖裡私人與公用網路都選「關閉 Windows
REM Defender 防火牆」。注意：這只關防火牆，不是關 Defender 防毒；
REM 關防火牆會降低防護，只在區網內用。netsh 是支援的寫法，設定
REM 會寫進登錄檔、重開機後仍有效。網域設定檔也一起關（本機沒加
REM 網域，所以沒差）。驗證：控制台 → Windows Defender 防火牆 →
REM 自訂設定，兩邊都應顯示「關閉」。
netsh advfirewall set allprofiles state off

REM ================= 2. 使用者層級（寫進 Default profile） =================
REM 新帳號（user、Administrator）首次登入時繼承這些設定。
reg load HKU\DefaultUser "%SystemDrive%\Users\Default\NTUSER.DAT"
if errorlevel 1 goto :skip_user

REM 檔案總管不用核取方塊選取項目（截圖第一項）
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v AutoCheckSelect /t REG_DWORD /d 0 /f
REM 顯示已知檔案類型的副檔名
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" /v HideFileExt /t REG_DWORD /d 0 /f
REM 桌面顯示「我的電腦」圖示
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {20D04FE0-3AEA-1069-A2D8-08002B30309D} /t REG_DWORD /d 0 /f
REM 桌面顯示使用者文件、網路、資源回收筒、控制台圖示
REM （2026-12-02 阿達指定：桌面圖示設定 5 項全勾。值 0=顯示、
REM 1=隱藏。寫進 Default profile，新帳號首次登入即繼承，桌面
REM 第一次出現時 5 個圖示就都在，不用登出再登入。GUID 已核對：
REM 使用者文件 {59031a47-3f72-44a7-89c5-5595fe6b30ee}、網路
REM {F02C1A0D-BE21-4350-88B0-7367FC96EF3C}、資源回收筒
REM {645FF040-5081-101B-9F08-00AA002F954E}、控制台
REM {5399E694-6CE5-4D6C-8FCE-1D8870FDCBA0}。）
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {59031a47-3f72-44a7-89c5-5595fe6b30ee} /t REG_DWORD /d 0 /f
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {F02C1A0D-BE21-4350-88B0-7367FC96EF3C} /t REG_DWORD /d 0 /f
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {645FF040-5081-101B-9F08-00AA002F954E} /t REG_DWORD /d 0 /f
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v {5399E694-6CE5-4D6C-8FCE-1D8870FDCBA0} /t REG_DWORD /d 0 /f
REM 啟動到桌面（Win11 本來就進桌面；截圖有勾，照寫）
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer\StartPage" /v OpenAtLogon /t REG_DWORD /d 0 /f
REM 新建快捷方式不加「快捷方式」字樣
reg add "HKU\DefaultUser\Software\Microsoft\Windows\CurrentVersion\Explorer" /v link /t REG_BINARY /d 00000000 /f

reg unload HKU\DefaultUser
:skip_user

del "%~f0"
