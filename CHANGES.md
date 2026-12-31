# reinstall fork 修改記錄

基底：上游 bin456789/reinstall `main`，commit `d9ede3d`（2026-11-27）。
Fork：`pkjoe88/reinstall`（需由阿達本人在 GitHub 按 Fork 後授權，Muse 才能推上去）。

## 為什麼 fork

2026-11-27 實裝 192.168.8.32（Windows to Windows，目標 Windows 11
Enterprise LTSC 2024 繁體中文）時連踩 5 個坑。上游 stage 1 永遠從上游
抓 `trans.sh`（`confhome` 寫死在 `reinstall.sh`，沒有參數可改），
不 fork 的話改了也沒用，所以改版放在 fork。

## 修改一覽

### 1. GRUB 下載加台灣鏡像備援（`reinstall.sh`，`install_grub_win()`）

- 改了什麼：下載 `grub-2.14-for-windows.zip`（EFI）／`grub-2.12-for-windows.zip`
  （BIOS）時，依序嘗試多個鏡像：kernel.org（或 `--force-cn` 時的南大）
  → `mirror.twds.com.tw` → `mirror.ossplanet.net`；全部失敗才報錯退出。
- 為什麼：kernel.org 是 geoip 轉址，有時指到不通的鏡像站；2026-11-27
  正式跑時連線逾時 5 次（curl 28，10 秒 connect timeout）。
- 驗證：2026-11-27 以 `curl -I`／`curl -o /dev/null` 驗過四個網址都回
  HTTP 200（2.14：15,922,047 bytes；2.12：12,734,736 bytes）。注意
  ossplanet 的 2.14 用 HEAD 兩次只回 proxy CONNECT 行、沒回 200，
  改用 GET 才回 200——檔案確實有，HEAD 行為異常而已。
- 未實測：沒真的跑一次完整 stage 1 下載（下次重灌時驗）。

### 2. 一次開機設定：關快速啟動＋回讀驗證（`reinstall.sh`，`install_grub_win()`）

- 改了什麼：(a) stage 1 在 Windows 下先把快速啟動關掉
  （`HiberbootEnabled` 設 0）；(b) 設好 `bootsequence` 後用
  `bcdedit /enum {fwbootmgr}` 回讀，沒看到 `bootsequence` 就大聲警告。
- 為什麼：2026-11-27 正式跑重開機後仍進舊 Windows，一次開機設定沒生效；
  演練用 `shutdown /r` 都正常，懷疑是關機再開＋快速啟動跳過了一次開機設定。
- 驗證：只讀了原始碼確認 `reg`、`bcdedit` 的呼叫方式與本檔既有寫法一致；
  未實測（需下次重灌時看警告有沒有誤報、關快速啟動後是否正常進安裝環境）。

### 3. 安裝環境 DNS：公共 DNS 放最前面（`initrd-network.sh`）

- 改了什麼：網路設定完成後，把 `8.8.8.8`、`1.1.1.1` 寫到
  `/etc/resolv.conf` 最前面（去重後再放，原有 DNS 留在後面）。
- 為什麼：安裝環境的 DHCP DNS 對 `tempdelivery.13376767.xyz` 與
  `raw.githubusercontent.com` 回空答案（aria2 errorCode=19），
  ISO 與 `windows.xml` 下載都失敗。必須放最前面：musl 解析器拿到空答案
  就不再試下一台 DNS；而且本檔既有的靜態 DNS 只有在測試失敗時才加，
  本次是「部分域名壞掉」，測試測不出來，所以改成無條件前置。
- 驗證：`trans.sh` 不重寫 `/etc/resolv.conf`，開機時修好就能撐過
  `/trans.sh` 重跑（2026-11-27 實測：手動改的 resolv.conf 在重跑後仍在）。
  未實測：沒跑過完整安裝環境驗證。

### 4. 斷點續裝（`trans.sh`）

- 改了什麼：
  (a) ISO 下載前先比對：`/os/windows.iso` 已存在且大小與
  `Content-Length` 一致就跳過下載；取不到期望大小時，只要檔案非空就先
  沿用，後續 `wiminfo` 會校驗（損壞的 ISO 會在掛載／讀映像時報錯）。
  (b) 主流程：同一次開機內重跑 `/trans.sh` 時，若 `/tmp/reinstall-resume`
  標記存在、且有 `inst_*` 標籤的 installer 分割區、且 ISO 大小一致，
  就跳過 `create_part`（不清盤），並按固定布局恢復分割區變數與
  installer 標籤；任一證據不足就回全流程。
  (c) `windows.xml` 已存在、非空且 `xmlstarlet val --well-formed` 通過
  時跳過下載（後續的佔位符替換對已替換過的檔案是 no-op）。
- 為什麼：原本重跑就是從頭來，`create_part` 先 `wipefs` 清整碟、ISO
  一起清掉再重下（約 5 GB，2026-11-27 約 6 分鐘）。
- 驗證：只讀了原始碼確認分割布局編號、標籤產生方式、`xda()` 與
  `mount_part_for_iso_installer()` 的依賴。未實測：續裝路徑（跳過清盤、
  恢復變數、跳過下載）需下次在安裝環境重跑時實測；`stat -c %s` 假設
  BusyBox 支援（若不支援改用 `wc -c`）；`xmlstarlet val --well-formed`
  的旗標寫法需實測確認。

### 5. Intel NIC 驅動網址 fallback（`trans.sh`，`get_intel_download_url()`）

- 改了什麼：抓 Intel 下載頁取直鏈失敗時，查已知直鏈表：
  Win11（頁面 id `727998`）與 Win10（頁面 id `18293`）→
  `https://downloadmirror.intel.com/923981/Wired_driver_31.3_x64.zip`
  （31.3，2026-10-16）。只修「取網址」，下載仍走既有的
  `download_via_browser` 流程。其他 id（如 RST）不在表裡，行為不變。
- 為什麼：Intel 下載頁改版，舊網址 302 到下載中心首頁，頁面裡沒有
  downloadmirror 連結，`grep` 無匹配就報錯停住（2026-11-27 實測，
  Line 7418 return 1）。
- 驗證：直鏈 HEAD 回 302 到小寫檔名（檔案存在）；直接跟隨下載回 403
  （AWS WAF，證實仍須走瀏覽器下載）。Win10 的 31.3 檔名、大小
  （38.8 MB）與 Win11 相同，推斷為同一檔案；該頁直鏈 ID 未能直接讀取
  （Intel 擋 curl、頁面 JS 驅動），已在碼中註明。未實測下載與安裝。
  另註：當天現場是另一條路——網卡為 I219-LM／I210，Windows 11 內建
  就有驅動，現場直接跳過 Intel 驅動注入；本 fallback 是給下次備用。

### 6. 自訂首次開機腳本掛接（`trans.sh`，`modify_windows()`；新增 `windows-custom-setup.bat`）

- 改了什麼：`modify_windows()` 在首次開機執行清單的最後加一格，下載
  fork 倉庫根目錄的 `windows-custom-setup.bat`，排進 `bats`，首次開機
  時由 `SetupComplete.cmd`（或開機群組原則，視映像狀態）自動執行
  （SYSTEM 身分）。下載用 `grace=true`，失敗不中斷安裝、只警告跳過。
- 內容（2026-11-27 阿達指定，WinNTSetup「個人調整」風格；2026-11-27
  晚間先後依 WinNTSetup 5.4.2 研究與截圖逐項核對修正，詳見第 7、8 節）：
  右鍵加「命令提示符」、禁下載檔案的安全警告、禁更新後自動重啟、禁第一
  次登錄動畫、禁系統還原、禁故障自動重啟、UAC 改提示靜音、禁 Defender
  （整套）、禁休眠、MergeIDE（開機驅動啟動值）、禁 Windows Search、禁保
  留儲存空間、移除 OneDrive（刪安裝程式）；使用者層級寫進 Default profile
  （新帳號首次登入即生效）：不用核取方塊選取項目、顯示副檔名、桌面顯示
  「我的電腦」、啟動到桌面、新建捷徑不加「快捷方式」字樣。
  沒做的：去快捷方式小箭頭、禁鎖定畫面、顯示隱藏檔、顯示所有系統匣圖示、
  工作列小圖示、桌面小圖示（以上六項截圖上沒勾）；「關閉後安全移除 USB
  設備」（有勾，但查不到它改什麼，見第 8 節）；快速啟動欄／傳統選單／
  XP 風格工作列按鈕（Win11 沒有這些東西）。
- 另修一個潛在 bug：舊版 bat 是 UTF-8 無 BOM，cmd 會用 cp950 解中文，
  右鍵選單的「命令提示符」會寫成亂碼；改版為 UTF-8 with BOM＋CRLF。
- 為什麼：上游沒有加自訂腳本的參數；阿達要一支自己專屬的無人值守
  腳本，下次重灌時自動跑。分區自訂也能這樣解：首次開機的腳本跑
  diskpart 縮 C: 建 D:（安裝流程本身的分區寫死，改不了）。
- 驗證：`bash -n` 通過（trans.sh）；bat 語法無法在 Linux 上驗證，
  靠逐行檢查。未實測（需下次重灌時看腳本有沒有真的跑、效果對不對）。

### 7. WinNTSetup 5.4.2 研究修正（2026-11-27 晚間，`windows-custom-setup.bat`）

- 查了什麼：WinNTSetup「個人調整」每一項背後實際改什麼（MSFN 官方討論串、
  JFX 的 Defender.reg、INI 鍵名對照），以及網上現成的無人值守腳本有沒有
  適合直接拿來用的。完整報告整理成頁面「WinNTSetup 設定研究」
  （artifact slug `winntsetup-she-ding-yan-jiu`）。
- 決策：不換別人的工具，繼續自己寫小批次；數值向 Sophia Script
  （MIT，有 LTSC 2024 專版）與 Win11Debloat（MIT）對照。WinUtil 是互動式
  GUI、UnattendedWinstall 是 answer file（不合 WinNTSetup 套映像的流程）、
  Tiny11 授權未確認、WinHance 不可再散布、AtlasOS/ReviOS 是 GPL、中國
  精簡 ISO 是未授權的改裝映像——都不採用。
- 改了什麼（相對第 6 節初版）：
  (a) Defender：只設 DisableAntiSpyware 在 24H2 上沒用，改整套
  （DisableAntiVirus、TamperProtection=0、即時防護三值、原則兩值、
  IFEO Debugger=NUL 擋 MpCmdRun/MsMpEng/smartscreen、WinDefend Start=4、
  刪 SecurityHealth 開機項）。但首次開機才動手是盡力而為：Defender
  已經在跑、竄改防護可能還原部分值。真正可靠的做法是離線改映像
  （WinNTSetup 本身就是離線寫登錄檔），要在安裝環境裡編輯 Windows
  登錄 hive（需 chntpw/hivex 之類工具，Alpine 安裝環境未驗證有沒有），
  這次先不做；下次重灌後檢查 Defender 是不是真的停了。
  (b) UAC：EnableLUA=0 改成提示靜音三件套（ConsentPromptBehaviorAdmin=0、
  PromptOnSecureDesktop=0、EnableInstallerDetection=0）。全關會壞
  Store/UWP，也可能壞首次登入（JFX 自己說過它造成重開機問題）；靜音版
  效果一樣是點什麼都不跳提示。舊值留一行註解在 bat 裡，堅持全關可取消註解。
  (c) OneDrive：跑 /uninstall 改成直接刪 OneDriveSetup.exe（System32＋
  SysWOW64，takeown＋icacls＋del），再加 DisableFileSyncNGSC=1 原則。
  這才是 WinNTSetup 的做法；/uninstall 是每使用者的，OOBE 仍會跑。
  (d) 去箭頭：shell32.dll,-50 在 Win11 上有時顯示黑方塊，改自製空白
  圖示：32x32 全透明 ICO（4286 bytes，base64 內嵌在 bat 裡，certutil
  還原到 %SystemRoot%\blank.ico），還原失敗才退回 shell32.dll,-50。
  → 第 8 節更正：去箭頭截圖上沒勾，整個空白圖示做法已從 bat 拿掉。
  (e) 補四項使用者設定：AutoCheckSelect=0（截圖第一項，放大確認是
  「用核取方塊選取項目」）、EnableAutoTray=0（顯示所有系統匣圖示）、
  TaskbarSi=0（Win11 版工作列小圖示，24H2 不一定每次都吃）、
  Shell Icon Size=32（桌面小圖示，信心中等）。
  → 第 8 節更正：後三項截圖上根本沒勾，已全部拿掉；「顯示隱藏檔」
  （Hidden=1）同樣沒勾，也拿掉了。AutoCheckSelect=0 是對的，留著。
  (f) 刪「禁第一次登入動畫」（Win8 專用，Win11 無效）；系統還原補第 4 個值
  （CurrentVersion\SystemRestore 的 DisableSR）。
  → 第 8 節更正：「禁第一次登錄動畫」截圖上有勾，寫回去了（bat 內附註
  寫明 Win11 上沒作用）。系統還原第 4 個值是對的，留著。
  (g) 快速啟動欄、傳統選單、XP 風格工作列按鈕、「啟動到桌面」：Win11 沒有，
  不寫。「關閉安裝後移除 USB 設備」查證後不是 WinNTSetup 的設定，不寫。
  → 第 8 節更正：「啟動到桌面」截圖上有勾，寫回去了（bat 內附註寫明
  Win11 本來就進桌面）。「關閉後安全移除 USB 設備」有勾但仍查不到機制，
  見第 8 節。
- 驗證：bat 逐行讀過；內嵌 base64 解回來與原始 ICO 位元組一致（4286 bytes）；
  echo 行 5742 字元（cmd 上限 8191）；UTF-8 with BOM＋CRLF 已確認。
  未實測（需下次重灌時看腳本有沒有真的跑、效果對不對，特別是 Defender
  與 UAC 靜音）。

### 8. 截圖逐項核對修正（2026-11-27 晚間，`windows-custom-setup.bat`）

- 為什麼：阿達指出「去箭頭 我沒勾選吧」，並明訂「只要做我有勾選的就行」。
  我把原始截圖（`workspace/user/media_library/image/3-1314d7c6.png`，
  711x537）分左欄、右欄、系統區三區各放大 3 倍逐格判讀，結果第 6、7 節
  的 bat 內容有六項是誤寫（截圖上沒勾）、四項是漏寫（截圖上有勾沒寫）。
- 刪（截圖上沒勾，bat 誤寫）：
  (a) 去快捷方式小箭頭（空白圖示法，整段拿掉，base64 也刪了）；
  (b) 禁鎖定畫面（NoLockScreen）；
  (c) 顯示隱藏檔案和資料夾（Hidden=1）；
  (d) 顯示所有系統匣圖示（EnableAutoTray=0）；
  (e) 工作列使用小圖示（TaskbarSi=0）；
  (f) 桌面顯示小圖示（Shell Icon Size=32）。
- 補（截圖上有勾，bat 漏寫）：
  (a) 禁止下載檔案的安全警告（SaveZoneInformation=1）；
  (b) 禁用第一次登錄動畫（EnableFirstLogonAnimation=0；Win8 的設定，
  Win11 上沒作用，但有勾就照寫，bat 內附註說明）；
  (c) 啟動到桌面（OpenAtLogon=0，寫進 Default profile；Win11 本來就進
  桌面，但有勾就照寫，bat 內附註說明）；
  (d) MergeIDE：五個開機驅動服務 Start=0（pciide、intelide、atapi、
  storahci、iaStorV）。換硬體搬映像才需要，原機重灌寫了也無害；
  完整版的 CriticalDeviceDatabase 裝置 ID 沒寫（查不到確切的裝置 ID 清單）。
- 唯一沒做的已勾選項目：「關閉後安全移除 USB 設備」。網上查不到這個
  選項背後改了什麼（WinNTSetup 研究與關鍵字搜尋都沒找到）；最可能的解釋
  是 WinNTSetup 程式本身的行為（裝完退出安裝用 USB 隨身碟），不是寫入
  Windows 的設定，而且這次重灌流程根本沒有 USB 安裝碟，所以沒得寫。
  下次跑 WinNTSetup 時若勾它，裝完對照登錄檔差異就能確認它改了什麼。
- 附註：研究頁面「WinNTSetup 設定研究」（artifact slug
  `winntsetup-she-ding-yan-jiu`）的腳本修正段落是按誤讀寫的（去箭頭空白
  圖示、補 TaskbarSi 等），已過時；bat 以本檔為準，頁面待修正。
- 驗證：bat 逐行讀回；UTF-8 with BOM＋CRLF 已確認；刪項六項 grep 全數
  不存在、補項全部存在。未實測（需下次重灌）。

### 9. 使用者提供的 4 個 .reg（2026-11-30，`windows-custom-setup.bat`）

- 來源：阿達直接給的四個 .reg 檔（`DisableLUAC.reg`、`l2tp-nat.reg`、
  `upload.reg`、`upload-0b87a133.reg`）。做法是轉成 `reg add` 寫進 bat，
  不另外帶 .reg 檔（首次開機不用再下載檔案；.reg 是 UTF-16LE，
  push 上 GitHub 也會被擋）。
- 加了什麼：
  (a) UAC 全關：`EnableLUA=0`（DisableLUAC.reg）。原本 bat 是故意只做
  提示靜音；這次是阿達明確給檔要全關，照做；提示靜音三件套留著無害。
  註：全關只會擋 Store／UWP 打包式 App（微軟官方文件有寫），LTSC 沒
  內建 Store 所以實際沒影響；「可能影響首次登入」是 JFX 單方面的說法，
  未驗證，2026-11-30 已依阿達的實測經驗修正說法。
  (b) L2TP 過 NAT：`PolicyAgent\AssumeUDPEncapsulationContextOnSendRule=2`。
  (c) 右鍵「管理員取得所有權」：`HKCR\*\shell\runas`、`HKCR\exefile\shell\runas2`、
  `HKCR\Directory\shell\runas`，命令是 `takeown /f "%1" && icacls "%1" /grant
  administrators:F`（資料夾版加 `/r /d y` 與 `/t`）。bat 裡寫 `%%1`
  才會變成登錄檔裡的 `%1`。
  (d) SMB 訪客驗證：`LanmanWorkstation\Parameters` 的
  `RequireSecuritySignature=0`、`AllowInsecureGuestAuth=1`（連舊 NAS／
  無密碼分享用；會降低 SMB 安全性，只在區網內用）。
- 驗證：bat 逐行讀回；UTF-8 with BOM＋純 CRLF 已確認。未實測（需下次重灌）。

### 10. 重灌前網卡驅動備份上 GitHub（2026-12-02，`tools/backup-nic-driver.ps1`、`trans.sh`；文件 `docs/driver-backup.md`）

- 為什麼：2026-11-27 Intel 下載頁改版抓不到直鏈；2026-12-02 瀏覽器下載流程也觸發不了（頁面打得開、檔案 60 秒沒開始下載），兩次都在驅動這步卡住。Intel 直鏈還會被 AWS WAF 擋 curl，只能走瀏覽器下載。以後每次重灌前，先在舊 Windows 把正在用的網卡驅動匯出傳上 GitHub，重灌時 Intel 掛了就改抓 GitHub，不再看 Intel 臉色。
- 改了什麼：
  (a) 新增 `tools/backup-nic-driver.ps1`（重灌前在目標機用系統管理員身分跑）：找狀態為 Up 的實體網卡 → 用 Win32_PnPSignedDriver 對到驅動包 → 第三方驅動（oemXX.inf）用 `pnputil /export-driver` 匯出，內建驅動從 DriverStore FileRepository 資料夾複製 → 壓成固定檔名 `intel-nic-driver.zip` → 用 `gh release upload` 傳到 fork 的 GitHub Releases。Tag 用驅動版本＋日期（`intel-nic-<版本>-<yyyymmdd>`，版本取匯出驅動的 DriverVersion）；同版本已傳過就跳過不重傳；同時把 `nic-driver-latest` 指標 Release 更新到最新版。gh 沒裝或沒登入時印出手工步驟、不靜默失敗。注意：第一次要在目標機跑一次 `gh auth login`。
  (b) `trans.sh` 的 `add_driver_intel_nic()` 加 GitHub 備援：瀏覽器下載失敗時改抓 `releases/download/nic-driver-latest/intel-nic-driver.zip`（GitHub 不擋 curl，走一般下載）；解壓後沒有 .inf 時也再試一次 GitHub；GitHub 也抓不到就沿用原流程（解壓找不到 .inf 照原樣報錯，不新增失敗模式）。備份包是匯出的驅動資料夾（平鋪版式、沒有 Intel 安裝包的 Win<arch>/<NDIS> 目錄結構），所以加了一段 flat-layout 搜尋：只有 Intel 版式完全沒注入時才跑，用同樣的 VEN/DEV 相容 ID 在 $drv/intel 下不限制路徑找 .inf 注入；已注入的由 cp_drivers 去重。
- 還缺什麼：這次沒有任何驅動包可上傳——舊 Windows 已經被蓋掉（192.168.8.32 正在重灌），`nic-driver-latest` 指標 Release 與第一包驅動要等安裝完成、從新系統跑一次備份腳本後才有。在那之前 trans.sh 的 GitHub 備援抓不到檔案會直接跳過、走原流程（等同沒有備援），不影響現有安裝。
- 驗證：`bash -n` 通過（trans.sh）；.ps1 只做了靜態檢查（純 ASCII、CRLF、括號平衡、每步都有檢查與報錯），VM 上沒有 PowerShell，沒真的跑過；第一次實測是裝完後從新系統跑備份腳本。trans.sh 的 GitHub 備援第一次實測要等下次 Intel 下載失敗時（或手動測）。
- 編號注意：fix #7 原佔 §10，現已改編為 §14 並於 2026-12-11 推出，不能覆蓋本節、§11 或 §12。

### 11. DATA 資料槽：重灌時保留，OS 大小用戶自定（2026-12-02，`trans.sh`、`reinstall.sh`；文件 `docs/data-partition.md`）

- 為什麼：C:、D: 每次重灌都會被清掉（`trans.sh` 的 `create_part` 一開頭就 `wipefs` 整顆碟），沒地方放活得過重灌的東西。現在主碟最後一顆分區是 REINSTALL-DATA（NTFS volume label 認），重灌時保留不清；驅動備份、GitHub token 這類東西放那裡，下次重灌還在。
- 版式（只改 Windows 分支）：EFI 1GiB、MSR 16MiB、OS（用戶指定 GB）、installer（ISO＋200MiB）、DATA（餘下全部到 100%）。BIOS／MBR 同理（OS、installer、DATA 三顆）。
- OS 大小用戶自定，沒有預設值：`reinstall.bat windows ... --os-size-gb <GB>`；沒給參數時 stage-1 會先印整顆硬碟大小（GB）再問 OS 要多大（最小 40GB，最多碟大小減 10GB）。值經 kernel cmdline（`extra_os_size_gb`）傳進 trans.sh；安裝環境收不到值時直接中止，不猜大小。
- 保留規則（fail-closed）：清盤前先 `blkid` 找 LABEL="REINSTALL-DATA"；只能有一個、且必須是位置上最後一個分區，否則中止不清盤。有 DATA 就跳過 `wipefs`，`parted rm` 只刪其他分區，在 DATA 之前重建 EFI／MSR／OS／installer，絕不 `mkfs` DATA。沒 DATA 就整顆清掉重建，碟尾多一顆 DATA。
- 限制：DATA 之前要留得下 OS＋installer（約 6GB），否則中止（手動建 DATA 時，OS 要比舊 C: 小至少一個 installer 才放得下；放不下就刪掉 DATA 讓腳本重建）。裝完首次開機會把 installer 刪掉、C: 自動 extend 吃到 DATA 起點，所以最終 C: 會比指定的 OS 大約一個 installer（約 5.4GB）。`restore_windows_part_devs`（fix #4 斷點續裝）已改按 label／起始位置找分區，不再寫死 1／2／3／4 號（DATA 手動建在 4 號時 installer 是 5 號，parted 實測確認）。
- 驅動來源順序改成 DATA 優先：`add_driver_intel_nic()` 先掛 REINSTALL-DATA 找 `intel-nic-driver.zip`（本機，不用網路），沒有才走 GitHub 備援（§10），GitHub 也沒有才走 Intel 原流程。備份腳本（`tools/backup-nic-driver.ps1`）也改成有 DATA 就存 DATA，沒 DATA 才上傳 GitHub——GitHub 變成 DATA 還沒建好之前的橋接，不是主流程。
- 驗證：`bash -n` 通過（trans.sh、reinstall.sh）；parted 實測 rm 後重建的分區號（DATA=5 時 installer 回 4 號，DATA=4 時 installer 變 5 號）與 awk 位置解析；create_part 邏輯以 stub 測試跑過保留／新建兩路徑（見 `docs/data-partition.md`）。完整安裝實測要等下次重灌。
- 編號注意：fix #7 原佔 §10，現已改編為 §14 並於 2026-12-11 推出；不能覆蓋 §10、本節或 §12。

### 12. 首次開機自動化：語言、FoD、更新、驅動匯出全自動（2026-12-02，`trans.sh`；文件 `docs/first-boot-automation.md`）

- 為什麼：之前每次重灌完都要手動跑語言、FoD、更新、驅動備份四件事。現在下次重灌後首次開機全部自動跑完，約 30–60 分鐘，中間自己重開兩次，跑完就停。
- 改了什麼：
  (a) 新增 `tools/first-boot-setup.ps1`（狀態機，SYSTEM 身分）：LANG 裝語言包（`Install-Language zh-TW`，重試 2 次、每次限時 10 分鐘）→ FOD 裝 6 個語言功能（線上 DISM，各重試 2 次、限時 5 分鐘）→ UPD1 裝 KB5043080（DATA 槽預放的 .msu，先驗 SHA-256）→ 重開 → UPD2 裝 KB5132061 → 重開 → DRIVER 跑 `tools/backup-nic-driver.ps1` 匯出網卡驅動存 DATA 槽 → DONE 刪排程工作。進度寫在 `C:\first-boot-automation\state.txt`，重開後由排程工作 `FirstBootAutomation`（SYSTEM，開機觸發）接著跑；每階段最多試 3 次，超過就跳過；最多重開 2 次；任何一階段失敗只寫 log、不擋桌面。
  (b) 新增 `tools/first-boot-logon.ps1`（首次登入時 RunOnce 跑，登入的使用者身分）：設顯示語言與地區；語言包還沒裝好時自己重掛 RunOnce、下次登入再試（最多 5 次）。驗證用 `(Get-WinUserLanguageList)[0].LanguageTag`，同時接受 `zh-TW` 與 `zh-Hant-TW`（2026-12-02 手動跑語言腳本時踩過的兩個坑）。
  (c) 新增 `windows-first-boot.bat`（進入點，跑在 `windows-custom-setup.bat` 之後），`trans.sh` 的 `modify_windows()` 第 9 步從 fork 下載四個檔（兩個新 .ps1、`backup-nic-driver.ps1`、launcher bat，grace=true，下載失敗不中斷安裝）並把 launcher 加進首次開機 bat 清單。
  (d) .msu 不下載、改讀 DATA 槽預放的檔（`X:\updates\`，KB5043080 與 KB5132061，先驗 SHA-256）；兩個都沒放或 SHA 對不上就跳過更新階段、寫 log，不讓首次開機失敗（只缺 KB5043080 時跳過 UPD1、直接裝 KB5132061——2026-12-02 實機驗證可直接裝在 26100.1742 上）。沒網路時語言／FoD 限時重試後跳過，更新與驅動照跑。
- 下次重灌前準備：建好 DATA 槽、放兩個 .msu（路徑與 SHA 見 `docs/first-boot-automation.md`）、跑一次驅動備份、跑 `reinstall.bat`（`--os-size-gb` 照舊）。
- 驗證：`bash -n` 通過（trans.sh）；.ps1／.bat 靜態檢查通過（純 ASCII、CRLF、括號平衡）；狀態機邏輯以模擬跑過 13 項檢查（正常流程 2 次重開、沒 .msu 0 次重開、沒網路跳過語言／FoD、KB1 缺檔、KB2 失敗、階段連續失敗 3 次跳過、DONE 後重跑直接退出）。排程工作、RunOnce、Install-Language、DISM、重開接續都沒在真 Windows 跑過，完整實測是下次重灌。
- 編號注意：fix #7 原佔 §10，現已改編為 §14 並於 2026-12-11 推出；不能覆蓋 §10、§11 或本節。

### 13. 重灌前 .msu 自動下載（2026-12-02，`tools/download-updates.ps1`；文件 `docs/first-boot-automation.md`、`docs/data-partition.md`）

- 為什麼：首次開機自動化（§12）要的兩個 .msu 以前要手動去 Microsoft Update Catalog 下載、再放進 DATA 槽。現在 DATA 槽建好後，在目標機跑一支腳本就自動抓好、驗好 SHA-256。
- 改了什麼：新增 `tools/download-updates.ps1`（重灌前在目標機用系統管理員身分跑）：依 NTFS label REINSTALL-DATA 找 DATA 槽（找不到就報錯退出，提示先建 DATA 槽；不寫死磁碟代號）；沒有 `updates\` 就建立；已存在且 SHA-256 相符的檔就跳過；下載用 BITS（Start-BitsTransfer，中斷後可從保留的工作續傳），BITS 不可用時 fallback 到 Invoke-WebRequest；下載完驗大小與 SHA-256，對不上就刪檔報錯退出並給手動下載提示。下載網址與 SHA 寫在腳本開頭當設定。
- 下載網址來源與驗證：兩個網址取自 Microsoft Update Catalog 下載對話框（catalog.update.microsoft.com 搜 KB 號 → DownloadDialog.aspx），指向微軟 delivery CDN（catalog.sf.dl.delivery.mp.microsoft.com）。KB5043080（533,761,740 bytes）在 VM 上完整下載一次，SHA-256 與已知值一致；KB5132061（4,730,812,571 bytes）以 HTTP range request 驗過總大小一致且伺服器支援續傳（Accept-Ranges: bytes），沒有下載 5GB。網址若失效（微軟改版）要更新腳本開頭的設定，SHA 驗證會讓錯的檔裝不上。
- 2026-12-02 實機驗證：KB5132061 的 Catalog .msu 可以直接裝在 26100.1742 上，不需要先裝 KB5043080 checkpoint（當天 KB5043080 因 ACL 錯誤失敗，KB5132061 仍成功）。所以 KB5043080 是可選的：腳本先抓它，失敗就警告、跳過、繼續抓 KB5132061；KB5132061 是必要的，抓不到就報錯退出。首次開機自動化的 UPD1→UPD2 順序不變（有 KB5043080 就先裝，沒有就跳過 UPD1、直接裝 KB5132061）。先前「沒有 KB5043080 就裝不上 KB5132061」的說法是錯的。
- 驗證：.ps1 靜態檢查通過（純 ASCII、CRLF、括號平衡、引號成對）；邏輯以模擬跑過（已存在＋SHA 相符→跳過；KB1 下載失敗→警告繼續、結束碼 0；KB2 下載失敗→結束碼 1；SHA 不符→刪檔）。VM 上沒有 PowerShell，.ps1 沒真的跑過；BITS 續傳、Invoke-WebRequest fallback、首次在乾淨目標機跑，都要等下次重灌前實測。
- 編號注意：fix #7 原佔 §10，現已改編為 §14 並於 2026-12-11 推出；不能覆蓋 §10、§11、§12 或本節。

### 14. GRUB 內嵌 search 設定，不靠寫死的 prefix 找 grub.cfg（2026-12-01，`reinstall.sh`，`install_grub_win()`，僅 EFI）

- 改了什麼：`grub-mkimage` 加 `-c` 內嵌一段開機設定（`$tmp/grub-early.cfg`）：
  `search --no-floppy --file --set=root /grub.cfg` 再 `configfile /grub.cfg`。
  內嵌設定先跑，全碟找 grub.cfg；找不到才照舊走 prefix 查找，原行為不變。
  search／configfile／ntfs／part_gpt 模組本來就已在 `grub_modules` 裡，不用改模組。
- 為什麼：2026-12-01 正式重灌 192.168.8.32，stage-1 兩次完成、ESP 的
  grubx64.efi 也在，但重開機進不了安裝環境、最後掉到 `grub>` 命令列。
  查明是 `grub-probe` 依 Windows 磁碟編號把 prefix 寫死成 `(hd0)`，韌體
  開機時卻把另一顆 MBR 碟（插在機器上的 USB 碟）排成 hd0、系統碟變成 hd1，
  GRUB 在錯的碟上找 grub.cfg。拔掉 USB 重開就直接進了安裝環境。
  內嵌 search 後磁碟順序再怎麼變都找得到，不用再拔 USB、不用手動打 configfile。
- 驗證：QEMU＋OVMF 開機測試（2026-12-01，VM 上的 GRUB 2.12，模組與腳本
  相同；測試碟照實機佈局：hd0＝MBR USB 碟、hd1＝GPT 系統碟 ESP＋MSR＋C:、
  hd2＝MBR 第二顆碟，prefix 故意寫死 `(hd0)/`）。對照組（不內嵌）掉到
  `grub>` 命令列、45 秒無動作，重現當天故障；修復組有 USB 碟與無 USB 碟
  兩種情況都找到 grub.cfg、出現選單、自動開機。C: 測試分割區用 FAT32
  （VM 沒有 loop 裝置寫不進 NTFS；ntfs 模組已內嵌，且 11-27 實機已證明
  GRUB 讀得到 NTFS 的 C:）。
- 推出：2026-12-11 阿達拍板推出。Cygwin 下的 stage-1 實際執行未測，需下次重灌驗證。

### 15. OOBE 全自動跳過：首次開機直接到登入畫面（2026-12-02，`windows.xml`、`trans.sh`）

- 為什麼：2026-12-02 重灌後首次開機停在 OOBE「選擇裝置隱私設定」頁，要手動按 Accept。`windows.xml` 的 oobeSystem 用的是已廢棄的 `SkipMachineOOBE`／`SkipUserOOBE`：Win11 24H2 已忽略它們，且 `SkipMachineOOBE=true` 時 `ProtectYourPC` 會被忽略，導致隱私設定頁仍跳出。阿達要以後重灌全自動：跑完 `reinstall.bat` 一路到登入畫面，不用再按 OOBE。
- 改了什麼：
  (a) `windows.xml` 的 oobeSystem／`Microsoft-Windows-Shell-Setup`／`OOBE`：拿掉 `SkipMachineOOBE`／`SkipUserOOBE`，改用各頁面獨立設定（Microsoft「Automate OOBE」建議做法）：`HideEULAPage=true`（不變）、`HideOEMRegistrationScreen=true`、`HideOnlineAccountScreens=true`（不跳 Microsoft 帳號登入）、`HideWirelessSetupInOOBE=true`、`ProtectYourPC=3`（關閉 Express 設定：6 項隱私全關，跳過隱私設定頁）。`UserAccounts` 不動（root／Administrator 由 trans.sh 以 stage-1 輸入的密碼替換，不寫死密碼、不建新使用者）。`windows.xml` 就是 setup.exe 用的應答檔（`/unattend:X:\windows.xml`，並快取到 `C:\Windows\Panther\Unattend.xml`），所以改這裡就生效。
  (b) `trans.sh` 的 `modify_windows()` 第 10 步（防禦性備份）：把已替換好的 `/tmp/autounattend.xml` 複製一份到 install.wim 內的 `Windows\Panther\Unattend.xml`。setup.exe 會把 windows.xml 快取到 Panther（內容相同，覆蓋無影響）；若未覆蓋，OOBE 仍會讀到正確設定。只在 `install_windows()` 流程（`/tmp/autounattend.xml` 存在）時執行，`modify_os_on_disk()` 路徑跳過；失敗不中斷安裝（warn 後繼續）。
  (c) 首次開機自動化（§12）不受影響：`SetupComplete.cmd` 在 specialize 結束、OOBE 開始前跑，排程工作 `FirstBootAutomation` 是開機觸發，RunOnce 在首次登入跑；OOBE 跳過後照樣執行，使用者以 root 用 RDP 登入即可。
- 驗證：兩個 XML 都 well-formed（python ElementTree）；`bash -n` 通過（trans.sh）；DATA 保留檢查第 3249 行未動（`$2+0` 數字比對仍在）；注入邏輯以模擬目錄驗過（檔案確實落在 `Windows\Panther\Unattend.xml`、複本 well-formed）。未實測：OOBE 是否真的跳過、是否直接到登入畫面，需下次重灌實機驗證；若隱私頁仍出現，備案是 specialize 階段預寫隱私登錄值。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §15。

### 16. 首次開機進度條：登入時桌面顯示進度（2026-12-02，`tools/first-boot-progress.ps1`、`trans.sh`；文件 `docs/first-boot-automation.md`）

- 為什麼：首次開機自動化（§12）在背景以 SYSTEM 跑，沒有視窗，使用者只能開 log 檔看跑到哪。現在登入時桌面會跳出一個進度條視窗，顯示目前階段、進度條與最後幾行 log。
- 改了什麼：
  (a) 新增 `tools/first-boot-progress.ps1`（Windows Forms 視窗，登入的使用者身分跑）：每 2 秒讀 `C:\first-boot-automation\state.txt` 與 log，顯示階段名稱（中文）＋進度（6 階段：LANG、FOD、UPD1、UPD2、DRIVER、DONE；FOD 還會數已裝好的功能數讓進度更細）。狀態檔還沒出現時顯示「準備中...」；讀不到也不報錯閃退。
  (b) 啟動機制是 RunOnce（`FirstBootProgress`）：`first-boot-setup.ps1` 的 `Initialize-FirstBoot` 在每次開機時註冊它；進度條自己啟動時也會重掛一次，所以兩次自動重開後、使用者下次登入時會再出現。狀態變 DONE 時顯示 100%＋「完成」，約 5 秒後自動關掉並刪掉 RunOnce；手動關掉也沒關係，下次登入會再出現。SYSTEM 任務無法在使用者桌面顯示 UI（session 0 隔離），所以進度條一定要另外用登入的身分跑，不能由 SYSTEM 任務直接啟動。
  (c) `trans.sh` 的 `modify_windows()` 第 9 步之後獨立下載 `tools/first-boot-progress.ps1` 到 C:（grace=true，不放進四個檔的 && 鏈，下載失敗只代表沒有進度條，不影響自動化本身）。
- 權限與編碼：state.txt／log 由 SYSTEM 寫在 `C:\first-boot-automation\`，目錄繼承 C: 的 ACL（Administrators 完整、Users 可讀），登入的 root（系統管理員）讀得到；UI 讀檔失敗時當作「準備中...」，不閃退。UI 有中文字串，.ps1 用 UTF-8 with BOM 存。
- 驗證：.ps1 靜態檢查通過（括號平衡、結構檢查）；進度對照以模擬驗過（6 階段→0/17/33/50/67/100%、FOD 子進度、DONE 自動關、無狀態檔 30 分鐘逾時關閉）；trans.sh `bash -n` 通過。VM 上沒有 PowerShell 與真 Windows，.ps1 語法解析、WinForms 視窗實際顯示、重開後再出現、DONE 自動關都要等下次真機重灌驗。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，§15 是 OOBE 全自動跳過，本節為 §16。

### 17. 首次開機自動重開：DISM 回 3010 時自動重開（2026-12-02，`tools/first-boot-setup.ps1`；文件 `docs/first-boot-automation.md`）

- 為什麼：2026-12-02 實機驗證，UPD2（KB5132061）的 DISM 回傳 exit 3010（裝好、要重開才生效），但腳本只寫 log「No reboot for this stage」就繼續跑 DRIVER 到 DONE、刪掉排程任務，完全沒重開。更新裝好了卻沒生效，要使用者手動重開。阿達要的是無人值守，下次要自動重開。
- 改了什麼：
  (a) `Invoke-UpdateStage`：DISM 回 3010（或 1641，`$RebootExitCodes`）時回傳 "REBOOT"（之前只有 exit 0 和逾時才回 "REBOOT"，3010 被當成失敗走 "NEXT"）。這是根因：3010 是「裝好、要重開」，不是失敗。
  (b) 主迴圈的 REBOOT 分支加防呆：同一階段最多重開 2 次（`$MaxRebootsPerStage = 2`，用 attempts 當計數）。第 3 次再要求重開時寫 log 警告、不重開、直接往下跑，不會無限迴圈。重開前一定先把下一階段寫進 state.txt（`Set-State` 在 `shutdown.exe` 之前），否則重開後會重跑同一階段。
  (c) UPD1（KB5043080）失敗不重開：它的 exit 552 不在 `$RebootExitCodes` 裡，所以還是走 "NEXT"；只有真正要重開的碼（3010／1641）才重開。
  (d) 順手修掉 `Invoke-UpdateStage` 失敗訊息裡誤導的括號（之前 UPD2 失敗也寫「KB5043080 errors are often 'already installed'」）。
- 驗證：.ps1 靜態檢查通過（純 ASCII、CRLF、括號平衡、函數定義與呼叫對照）；狀態機邏輯以 Python 模擬驗過（UPD2 3010 重開 1 次接 DRIVER、UPD1 552 不重開、UPD2 回 0 照樣重開、同一階段重開上限 2 次、狀態寫不進去卡住時重開 2 次後不重開直接往下）。VM 上沒有 PowerShell 與真 Windows，.ps1 語法解析、shutdown 實際重開、重開後排程任務接續都要等下次真機重灌驗。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §17。

### 18. 每次開機自動登入 root（2026-12-02，`windows.xml`、`trans.sh`）

- 為什麼：2026-12-02 乾淨重灌完成後，每次開機都要手動登入 root（RDP 登入），阿達要下次重灌後每次開機都自動登入 root，不用再手動登入。首次開機自動化本身是 SYSTEM 排程任務（不用登入也會跑），但進度條 UI 要在使用者桌面顯示、顯示語言 RunOnce 要在登入時跑，自動登入讓整套流程真正無人值守。
- 改了什麼：
  (a) `windows.xml` 的 specialize pass 新增 `Microsoft-Windows-Shell-Setup`／`AutoLogon`：`Username=root`、`Enabled=true`、`Password` 是 `%autologon_password%`（`PlainText=false`，base64）。不設 `LogonCount`：不設就是每次開機都自動登入；設了只會登入 N 次就停。不設 `Domain`：本機帳號、電腦名稱是自動產生的，省略 Domain 時 Windows 用本機電腦登入。AutoLogon 在 specialize、oobeSystem、auditSystem 三個 pass 都有效（Microsoft 文件），這裡放 specialize。
  (b) `trans.sh` 的帳號密碼段：root（一般帳號）分支把 `%autologon_password%` 換成 stage-1 密碼的 base64（跟 `%user_password%` 同一個 `$password_base64`）；Administrator 分支用 xmlstarlet 刪掉 `//x:AutoLogon`（那條路沒有 root 帳號，留著會是壞掉的設定）。
- 密碼與安全：AutoLogon 的密碼在應答檔裡是 base64（跟 UserAccounts 密碼同一個機制），裝完會快取在 `C:\Windows\Panther\Unattend.xml`（跟 UserAccounts 密碼一樣）。這是自動登入本來就有的特性。密碼不寫進任何 log 或文件，只存在應答檔與 Panther 快取裡。`LogonCount` 不設的風險：Microsoft 文件寫「`LogonCount` must be specified if `AutoLogon` is used」，省略它理論上是每次都登入，但要下次真機重灌驗證才知道是否真的每次都登入；若沒生效，備案是設一個很大的 `LogonCount` 或改用登錄機制（Winlogon `AutoAdminLogon`）。
- 驗證：windows.xml well-formed（python ElementTree）；替換邏輯以模擬驗過（root 分支：`%autologon_password%` 換成 base64、AutoLogon 保留、AdministratorPassword 刪掉；Administrator 分支：AutoLogon 與 LocalAccounts 都刪掉；替換後 XML 仍 well-formed）；trans.sh `bash -n` 通過。VM 上沒有真 Windows，AutoLogon 是否真的每次開機都登入要等下次真機重灌驗。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §18。

### 19. FOD 階段加裝 .NET Framework 3.5 與 SMB 1.0/CIFS（2026-12-02，`tools/first-boot-setup.ps1`、`tools/first-boot-progress.ps1`；文件 `docs/first-boot-automation.md`）

- 為什麼：2026-12-02 192.168.8.32 乾淨重灌完成後，阿達要裝 .NET Framework 3.5（包括 .NET 2.0 和 3.0）與 SMB 1.0/CIFS 檔案共用支援，當下是手動用 DISM 裝；他要下次重灌時首次開機自動化就自動裝好，不用手動裝。
- 改了什麼：
  (a) `Invoke-FodStage` 新增 `$OptionalFeatures`（`NetFx3`、 `SMB1Protocol`），跟 6 個語言功能同一個 DISM 機制：每個功能最多試 2 次（每次限時 300 秒，失敗隔 30 秒重試）、失敗後用 `dism /online /get-feature` 查 `State : Enabled`（已啟用就當成功）。NetFx3 用 `dism /online /enable-feature /featurename:NetFx3 /all`，SMB1Protocol 同理。
  (b) NetFx3 要從 Windows Update 下載檔案，機器有網路才裝得起來；沒網路時整個 FOD 階段跳過（原有 `Test-Network` 檢查），下載失敗時寫 log 警告、跳過繼續，不會讓自動化卡住或失敗，之後手動跑 `DISM /Online /Enable-Feature /FeatureName:NetFx3 /All` 補。SMB 1.0 是舊版功能，DISM 還是能裝，失敗一樣寫 log 跳過，之後手動跑 `DISM /Online /Enable-Feature /FeatureName:SMB1Protocol /All` 補。
  (c) FOD 階段現在會回傳 "REBOOT"／"NEXT"：任一 DISM 回 3010／1641（裝好、要重開）時回傳 "REBOOT"，主迴圈用既有的 §17 自動重開機制處理（先存下一階段再重開，同一階段最多重開 2 次）。之前 FOD 不回傳結果，所以 3010 不會觸發重開；NetFx3／SMB 1.0 通常不用重開，但有備無患。
  (d) 進度條 `tools/first-boot-progress.ps1` 的 FOD 子進度從 6 項改成 8 項（6 個語言功能＋2 個選用功能），`"[FOD] OK:"` 照數。
- 驗證：.ps1 靜態檢查通過（純 ASCII、CRLF、括號平衡、函數定義與呼叫對照）；FOD 邏輯以 Python 模擬驗過（6 功能＋2 特徵全成功、NetFx3 下載失敗跳過不卡住、任一回 3010 觸發重開、重開上限 2 次）。VM 上沒有 PowerShell 與真 Windows，DISM 實際安裝、進度條 8 項計數都要等下次真機重灌驗。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §19（auto-login 已佔 §18）。

### 20. 桌面圖示 5 項全顯示＋關閉 Windows Defender 防火牆＋開始功能表 5 項全關（2026-12-02，`windows-custom-setup.bat`、`tools/first-boot-logon.ps1`）

- 為什麼：2026-12-02 乾淨重灌完成後，阿達用截圖指定三批設定，下次重灌要自動做好，不用手動設：(1) 桌面圖示設定 5 項全勾（本機、使用者文件、網路、資源回收筒、控制台）；(2) 私人與公用網路的 Windows Defender 防火牆都關閉；(3) 個人化 > 開始 5 項全關（最近新增的應用程式、建議的檔案／最近使用的檔案／捷徑清單項目、提示／捷徑／新應用程式建議、常用應用程式、帳戶相關通知）。
- 改了什麼：
  (a) 桌面圖示：`windows-custom-setup.bat` 第 2 節（Default profile）補上其餘 4 個 GUID（本機原本就有了）：使用者文件 `{59031a47-3f72-44a7-89c5-5595fe6b30ee}`、網路 `{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}`、資源回收筒 `{645FF040-5081-101B-9F08-00AA002F954E}`、控制台 `{5399E694-6CE5-4D6C-8FCE-1D8870FDCBA0}`，值都是 DWORD 0（0=顯示、1=隱藏），寫進 `HKU\DefaultUser\...\HideDesktopIcons\NewStartPanel`。GUID 已用兩個獨立來源核對過（sysadmin.co.in、fastfetch 文件）。
  (b) 防火牆：同檔第 1 節（系統層級）加 `netsh advfirewall set allprofiles state off`（Microsoft Learn 文件語法），私人／公用／網域三個設定檔全關。只關防火牆，不是關 Defender 防毒；防火牆服務本身不停（Microsoft 明說停服務是不支援的做法）。
  (c) 開始功能表：`tools/first-boot-logon.ps1` 新增 `Set-StartMenuSettings`，在首次登入時以登入的使用者身分寫 8 個 HKCU 的 DWORD 0：`HKCU\...\CurrentVersion\Start` 的 `ShowRecentList`（最近新增的應用程式）、`ShowFrequentList`（常用應用程式）、`ShowSuggestedFiles`（建議的檔案）；`HKCU\...\Explorer\Advanced` 的 `Start_TrackDocs`（最近使用的檔案／捷徑清單項目）、`Start_TrackProgs`（常用應用程式背後的追蹤）、`Start_IrisRecommendations`（提示／捷徑／新應用程式建議）、`Start_AccountNotifications`（帳戶相關通知）；`HKCU\...\ContentDeliveryManager` 的 `SubscribedContent-338388Enabled`（開始偶爾顯示的建議，同一批建議的後端）。每個開關對應的值都已核對過（Winhance 文件列出每個開關的登錄值，ElevenForum、Setup Foundry、Win11Debloat 交叉確認）。
- 為什麼放這裡：桌面圖示與防火牆放在 `windows-custom-setup.bat`（首次開機、SYSTEM 身分、SetupComplete、首次登入之前跑）。防火牆是系統層級設定，SYSTEM 就能改；桌面圖示是 HKCU 設定，但這裡寫的是 Default 使用者的登錄檔（`reg load HKU\DefaultUser`），新帳號（root）首次登入時從 Default 繼承，所以第一次出現的桌面 5 個圖示就都在，不用等登入後再改、不用重整 Explorer、不用登出再登入（沿用檔案裡原本就有的「本機」圖示那一行）。開始功能表也是 HKCU 設定，但它是登入後才要套用的使用者偏好，放在 `first-boot-logon.ps1`（RunOnce、登入的使用者身分），在語言檢查之前就先跑（冪等，語言已是繁中時也會跑；語言還沒裝好重掛 RunOnce 時下次登入再跑一次也沒關係）。沒有動 `first-boot-setup.ps1` 的狀態機、沒有動進度條（跟 FoD §19 不衝突）。
- 安全提醒：關防火牆是阿達明確指定的（截圖為證），不是預設建議；關防火牆會降低防護，只在區網內用。沒有動 Defender 防毒（即時保護、WinDefend 服務）——那條線 2026-12-02 已結案不做了。
- 驗證：.bat 維持 UTF-8 with BOM＋CRLF＋開頭 chcp 65001（本檔既有慣例，中文只在 REM 註解與既有的登錄值字串裡，新增的執行命令全是 ASCII）；netsh 語法已對 Microsoft Learn 文件核對；5 個桌面圖示 GUID 已核對；.ps1 維持純 ASCII＋CRLF，括號平衡，`Set-StartMenuSettings` 有定義且有呼叫，8 個值每一個都有寫入與失敗寫 log 的路徑。VM 上沒有真 Windows，桌面圖示真的出現、防火牆真的關閉、開始功能表 5 項真的全關要等下次真機重灌驗。驗證方法：桌面看 5 個圖示在不在；控制台 → Windows Defender 防火牆 → 自訂設定，兩邊都應顯示「關閉」，或跑 `netsh advfirewall show allprofiles state`；設定 → 個人化 → 開始，5 項都應是關閉。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §20（§18 auto-login、§19 FoD 已推）。

### 21. 工作列＋通知設定＋PowerShell 5.1 捷徑修復（2026-12-02，`tools/first-boot-logon.ps1`；文件 `docs/first-boot-automation.md`）

- 為什麼：2026-12-02 乾淨重灌完成後，阿達用截圖指定工作列與通知的狀態，下次重灌要自動做好，不用手動設；另外提醒開始功能表裡 Windows PowerShell 5.1 的捷徑不見了（點了跳錯），也要一起修。
- 改了什麼：
  (a) 工作列：`tools/first-boot-logon.ps1` 新增 `Set-TaskbarAndNotificationSettings`，在首次登入時以登入的使用者身分寫 HKCU（跟開始功能表同一個機制）：搜尋僅圖示（`HKCU\...\CurrentVersion\Search` 的 `SearchboxTaskbarMode`=1）、工作檢視關（`HKCU\...\Explorer\Advanced` 的 `ShowTaskViewButton`=0）、Widgets 關（同鍵 `TaskbarDa`=0）、工作列圖示靠左（同鍵 `TaskbarAl`=0）。
  (b) 通知：同一函數寫：通知總開關關（`HKCU\...\PushNotifications` 的 `ToastEnabled`=0）、請勿打擾開（`HKCU\...\Notifications\Settings` 的 `NOC_GLOBAL_SETTING_TOASTS_ENABLED`=0）、自動播放通知關（`HKCU\...\Notifications\Settings\Windows.SystemToast.AutoPlay` 的 `Enabled`=0，不存在時先建子鍵）。
  (c) PowerShell 5.1 捷徑：新增 `Repair-PowerShellShortcut`，首次登入時檢查 `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Windows PowerShell\Windows PowerShell 5.1.lnk` 在不在，不在就用 WScript.Shell 的 CreateShortcut 建立，目標 `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`、工作目錄是使用者家目錄（跟原廠捷徑一樣）；資料夾不存在先建立；已存在就跳過（冪等）。
- 為什麼放這裡：這 8 項（工作列 4、通知 3、捷徑 1）都是 HKCU／登入的使用者設定，放在 `first-boot-logon.ps1`（RunOnce、登入的使用者身分），在語言檢查之前、開始功能表設定之後就先跑（冪等，語言還沒裝好重掛 RunOnce 時下次登入再跑一次也沒關係）。每個值都有 try/catch，失敗寫 log 警告、跳過繼續，不會卡住。
- 登錄值查證：每個值都對兩個以上獨立來源核對過。搜尋 `SearchboxTaskbarMode`：0=隱藏、1=僅圖示、2=搜尋方塊、3=圖示加標籤（ElevenForum、PureInfoTech、geekrewind；2 與 3 的順序有一個來源寫反，但「僅圖示=1」全部一致）。工作檢視 `ShowTaskViewButton`：0=隱藏、1=顯示（NinjaOne、geekrewind、MajorGeeks、askvg）。Widgets `TaskbarDa`：0=隱藏、1=顯示（Setup Foundry、askvg、kapilarya、itechguides）；隱藏按鈕後 Widgets 的徽章通知與公告也不會出現在工作列（Setup Foundry）；Widgets 面板裡自己的「在工作列上顯示公告」沒有登錄值可寫（NinjaOne），所以不設——按鈕藏起來就看不到徽章與公告了。對齊 `TaskbarAl`：0=靠左、1=置中（PowerShell Gallery、geekrewind、BleepingComputer）。通知 `ToastEnabled`：0=關、1=開（ElevenForum、PureInfoTech、Winaero）。請勿打擾 `NOC_GLOBAL_SETTING_TOASTS_ENABLED`：0 是把 toast 橫幅關掉、就是請勿打擾的效果（橫幅與音效壓住、通知仍進通知中心），1 是開回來（dellenny、m3datarecovery、WindowsDeveloperConfig README 明寫「Toast notifications off (Do Not Disturb)」就是這個值）。注意：請勿打擾開的值是 0，跟通知關一樣是 0、但鍵不同；舊的 QuietHours 鍵沒用（那是管自動規則的，不是主開關）。自動播放 `Windows.SystemToast.AutoPlay`＋`Enabled`=0（My Digital Life 論壇列出各通知寄件者的子鍵；thewindowsclub 確認每個應用程式的 Enabled DWORD 機制）。
- 驗證：.ps1 維持純 ASCII＋CRLF（209 行，0 個非 ASCII），括號平衡，三個函數都有定義且有呼叫，7 個工作列／通知值與捷徑建立都有寫入與失敗寫 log 的路徑；邏輯以 Python 模擬驗過（7 值解析、呼叫順序、冪等）。VM 上沒有 PowerShell 與真 Windows，工作列與通知真的變成截圖的樣子、PowerShell 捷徑真的出現要等下次真機重灌驗。驗證方法：設定 → 個人化 → 工作列（搜尋僅圖示、工作檢視關、Widgets 關、靠左）；設定 → 系統 → 通知（通知關、請勿打擾開、自動播放關）；開始功能表點 Windows PowerShell 5.1 能打開。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §21。

### 22. 一鍵備妥＋重灌：執行一個檔案就完成備份、建 DATA、放 .msu 再跑 reinstall.bat（2026-12-02，`tools/prepare-and-reinstall.bat`、`tools/build-data-partition.ps1`、`tools/get-iso-link.ps1`、`tools/download-updates.ps1`；文件 `docs/prepare-and-reinstall.md`）

- 為什麼：2026-12-02 乾淨重灌完成後，阿達說明天要再重做一台乾淨的，狀態是全新的、所有操作重新開始（包括備份與下載）。他希望執行一個檔案就把備份、建 DATA、放 .msu 自動完成，之後自動執行 reinstall.bat，不要再分好幾步手動跑。
- 改了什麼：
  (a) 新增 `tools/prepare-and-reinstall.bat`（總指揮，UTF-8 with BOM＋CRLF，執行命令純 ASCII）。以系統管理員身分執行後依序做五步：建 DATA、備份網卡驅動、下載 KB5132061、現生 ISO 連結、跑 reinstall.bat。每一步都顯示進度、寫 log（`prepare-and-reinstall.log`），失敗就停下來報錯、絕不跑 reinstall.bat。跑 reinstall.bat 之前先印出摘要、等 10 秒（按任意鍵立刻開始，Ctrl+C 中止），因為下一步會重開機清盤。
  (b) 新增 `tools/build-data-partition.ps1`（建 DATA 的輔助腳本）。先找系統碟（C: 所在的磁碟），算出 DATA 起點（EFI／MSR 底座 1041 MiB 或 MBR 1 MiB，加上 OS 大小、加上 installer 估計 5300 MiB）。DATA 已存在且是最後一顆分區、起點夠後面時直接沿用；否則找最後一顆分區（要有磁碟代號）分三種情形：最後一顆分區的起點已在 DATA 起點之後（例如空的 D: 在碟尾）時，不縮它、直接把它改標籤成 REINSTALL-DATA（不動檔案；2026-12-02 就是手動把整顆 D: 改標籤的做法），有資料時停下來請使用者決定；最後一顆分區橫跨 DATA 起點時縮小它（要留得下已用資料加 1 GB 餘裕），再從 DATA 起點建一顆 NTFS 分區到碟尾、label REINSTALL-DATA、配磁碟代號；最後一顆分區已結束在 DATA 起點之前時，直接用後面的未配置空間建 DATA。建好後驗證 label、NTFS、磁碟代號、是最後一顆分區。以下情況明確停下來報錯、絕不硬做：DATA 在別顆磁碟、DATA 不是最後一顆分區、DATA 起點太前面（OS＋installer 放不下）、磁碟太小、最後一顆分區沒有磁碟代號（系統／還原分區）、最後一顆分區在 DATA 區內卻有資料（請先刪掉或手動改標籤）、縮不動（可用空間不夠或有不可移動檔案）。
  (c) 新增 `tools/get-iso-link.ps1`（現生 ISO 連結的輔助腳本）。呼叫 ntriver API（`https://ntriver.org/api/drive/generate-link?filename=en-us_windows_11_iot_enterprise_ltsc_2024_x64_dvd_f6b14814.iso`）拿一個新的 tempdelivery 直連，寫進暫存檔給總指揮讀。連結有效約 6 小時、可能綁定這台機器的 IP，所以一定要在目標機上現生、重灌前才生，不能拿舊連結或別台機器的連結（舊連結過期會讓 trans.sh 誤刪已抓好的 ISO，2026-12-02 早上發生過）。連結會先做 HEAD 檢查（大小要像一片 ISO，太小就拒用）；HEAD 被擋時只警告、不擋路，因為安裝環境還會再驗 ISO 大小與 SHA。
  (d) `tools/download-updates.ps1` 改成只下載 KB5132061（跟本地已驗過的 KB5132061-only 版一致；fork 原本是雙檔版，KB5043080 可選）。KB5043080 已被取代、不用再下載；順手把結尾那句殘留的「Both .msu files」改成正確的「KB5132061 is ready」，並拿掉已無作用的 optional 檔處理。
- 執行順序（重要）：總指揮是先建 DATA、再備份、再下載 .msu、再現生連結、再跑 reinstall.bat。使用者口頭說的順序是備份、建 DATA、放 .msu，但備份腳本只有在 DATA 已存在時才把 zip 存進 DATA，否則會走 GitHub 上傳（要 gh 登入，新機器上沒有）；所以要先有 DATA，備份才落得進 DATA。這不是照抄口頭順序，而是讓流程在全新機器上真的跑得通的唯一順序，寫在總指揮檔頭與文件裡。
- OS 大小：總指揮開頭會問（預設 140、最小 40），輸入後一路用到底（建 DATA 的起點計算、傳給 reinstall.bat 的 `--os-size-gb`）。不寫死，因為每台機器的碟大小不同。
- reinstall.bat 的參數：總指揮跑 `reinstall.bat windows --iso "<現生連結>" --image-name "Windows 11 IoT Enterprise LTSC 2024" --os-size-gb <GB>`。連結用雙引號包起來傳（網址裡有 `?` 與 `&`）。reinstall.bat 仍會在 stage-1 問 root 帳號密碼（總指揮不代填、不寫死密碼），問完才重開機進安裝環境。
- 驗證：.bat 維持 UTF-8 with BOM＋CRLF、執行命令純 ASCII、沒有 `::` 註解、沒有 IF／FOR 區塊內的 echo 裸括號（2026-12-01 v8 的教訓，逐行檢查過）；.ps1 維持純 ASCII＋CRLF、括號平衡；.bat 的流程以靜態檢查驗過（每步的呼叫、參數、失敗停下邏輯）。VM 上沒有真 Windows，diskpart／Resize-Partition 實際切分區、reinstall.bat 實際跑要等下次真機驗。
- 2026-12-03 真機首跑抓到一個 bug：OS 大小驗證 `echo %OS_SIZE% | findstr` 因為 `|` 前有空格，echo 會多輸出一個尾端空格，`^[0-9][0-9]*$` 永遠對不上，連合法的 150 都被判無效。已修正：`|` 前的空格拿掉（`echo %OS_SIZE%| findstr`），驗過 150 通過、非數字仍擋下。
- 2026-12-03 真機首跑抓到第二個問題：磁碟是全新的、最後一顆 D: 是空的（73GB），OS 150GB 要求 DATA 從 159,941 MiB 起，D: 起點在 154,000 MiB 左右、橫跨 DATA 起點，腳本照原設計把它縮小到只剩 5.88GB，旁邊再建 67.3GB 的 DATA，留下一個沒用的小 D:。已修正：縮小之前先檢查，空的（已用 <= 100 MiB）就直接刪掉它、不要縮成小 stub，DATA 照樣從要求的起點建；有資料的才縮小。這個修正只動 build-data-partition.ps1。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §22。

### 23. 保留最後一顆分區同時建 DATA：`-PreserveLast` 模式＋內容備份進 DATA（2026-12-03，`tools/build-data-partition.ps1`、`tools/prepare-and-reinstall.bat`、新增 `tools/backup-preserved-d.ps1`；文件 `docs/prepare-and-reinstall.md`）

- 為什麼：2026-12-03 真機首跑，空的 D:（73GB）橫跨 DATA 起點，腳本照原設計把它縮到 5.88GB、旁邊建 67.3GB 的 DATA，阿達說「你縮錯大小了」；接著他說重灌相關腳本都在 D: 上、不能直接刪 D:，要先確定如何保留 D: 並建 DATA。設計報告見 `~/workspace/reinstall-study/preserve-d-design.md`。阿達 2026-12-03 10:00 說「重點是我希望你幫我直接改啊」——不要再問、不要再給報告，直接把設計實作出來推上 fork，下次重灌就能用。
- 關鍵結論（先講清楚，免得誤會）：(a) 這台 240GB 碟上「D: 原樣不動＋建 DATA」幾何上不可能：D: 是 153,917–228,881 MiB、直達碟尾，後面剩 0 MiB，DATA 必須是最後一顆、起點 ≥159,941 MiB，沒地方放；OS 改到最小 40GB 也沒用（關鍵是 D: 佔了碟尾，不是 OS 太大）。缺口：DATA 1GB 時缺 7,047 MiB、DATA 5GB 時缺 11,143 MiB（設計報告寫 11,023 是算錯：那個和用的是 5,000 MiB 不是 5,120 MiB，正確的和是 240,025 MiB）。(b) 就算幾何上放得下，D: 這個分區本身也活不過重灌：trans.sh 的保留路徑會刪掉 DATA 以外所有分區。所以「保留 D:」只能是內容活（搬進 DATA），不是分區活；分區要活只有兩種可能：D: 改標籤成 DATA，或 D: 在別顆碟。
- 改了什麼：
  (a) `tools/build-data-partition.ps1` 加 `[switch]$PreserveLast`（param 區，OsSizeGb 之後）。Preserve 模式下絕不縮小、刪除、改標籤最後一顆分區：判斷放在 relabel／shrink 之前，`$preserveStart = max(DATA 起點要求, 最後一顆結尾)`、`$preserveSize = 磁碟總大小 - $preserveStart`，`$preserveSize >= 5120` 才建 DATA（有用最小值 5 GB：KB5132061 一個檔就要 4,512 MiB，1 GB 的 DATA 後面下載 .msu 一定失敗），否則 fail-closed，報磁碟大小、保留分區起點／結尾／結尾後剩餘、DATA 起點要求、缺口（1GB 與 5GB 兩種算法）與五個選項（縮小／刪除／改標籤／先把檔案搬進 DATA／換大碟或放別顆碟）。Preserve 模式下跳過 relabel 與 shrink 分支；不加 `-PreserveLast` 時預設行為不變（空的刪、有資料的縮、relabel 等）。
  (b) 新增 `tools/backup-preserved-d.ps1`。建 DATA 成功後、跑 reinstall.bat 之前跑：把 kit（`-KitPath`，總指揮傳 `%~dp0..`）用 robocopy /MIR 複製到 `DATA:\preserved-D\<kit 資料夾名>`，再比對檔案數與總大小驗證，失敗就停；`-WholeDrive` 時改複製整顆保留磁碟到 `DATA:\preserved-D\`（先檢查 DATA 空間夠不夠、拒絕複製 C: 整顆、排除連管理員都讀不到的 System Volume Information／`$RECYCLE.BIN`／Recovery，驗證計數也排除同一批）。kit 已經在 DATA 上時直接跳過（沒東西要備份）。
  (c) `tools/prepare-and-reinstall.bat`：問 OS 大小之後再問要不要保留最後一顆分區（預設 N），選保留時呼叫建 DATA 腳本加 `-PreserveLast`；建 DATA 成功後、跑 reinstall.bat 之前，新增保留備份步驟（kit 一定複製，整顆保留磁碟再問一次、預設不複製），完成後印警告「trans.sh 會刪掉保留分區，檔案已備份在 DATA:\preserved-D\，重灌後從 DATA 取回」。備份失敗就停、不跑 reinstall.bat（新增 `:fail_preserve`）。總指揮的必要檔案檢查也加上 `backup-preserved-d.ps1`。
  (d) 文件 `docs/prepare-and-reinstall.md`：流程表加 1b 步驟、建 DATA 一節加保留模式說明、trans.sh 會刪保留分區的警告、DATA 有用最小值 5GB、幾何可行條件（保留分區到不到碟尾才是分界線，不是 OS 大小）。
- 驗證：.bat 維持 UTF-8 with BOM＋CRLF、執行命令純 ASCII、沒有 `::` 註解、沒有 IF／FOR 區塊內的 echo 裸括號；.ps1 維持純 ASCII＋CRLF、括號平衡；preserve 判斷以假數字模擬驗過（240GB 碟、D: 到碟尾時正確 Fail 並報出 7,047／11,023 MiB 缺口；500GB 碟、D: 之後有 247,956 MiB 時正確建 DATA，起點 228,881 MiB）。VM 上沒有真 Windows，實際切分區、robocopy 備份、重灌要等下次真機驗。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §23。



### 24. 首次開機自動建立 user 帳號：個人用帳號，密碼跟 root 相同（2026-12-03，新增 `tools/create-user-account.ps1`、`windows-custom-setup.bat`、`trans.sh`；文件 `docs/first-boot-automation.md`）

- 為什麼：阿達重灌時把帳號命名為 root（SSH 用），個人習慣不直接用 Administrator 登入，裝完都會再另外建一個使用者帳號自己用。2026-12-03 他說了，那個帳號就叫 `user`（RDP／日常用）。之前每次重灌都要他手動建，現在首次開機自動建好。
- 改了什麼：
  (a) 新增 `tools/create-user-account.ps1`（純 ASCII＋CRLF）。由 `windows-custom-setup.bat` 在 SetupComplete 時呼叫（SYSTEM 身分，首次登入之前跑）。從 `C:\Windows\Panther\Unattend.xml` 讀密碼：先試 AutoLogon 的 `<Value>`，再試 LocalAccount 的 `<Value>`，最後試 AdministratorPassword 的 `<Value>`。`<Value>` 是 base64（UTF-16LE 編碼的 `密碼＋"Password"`，AutoLogon／LocalAccount）或 `密碼＋"AdministratorPassword"`（AdministratorPassword），reinstall.sh 就是這樣算的（`password-windows-user-base64`／`password-windows-administrator-base64`）；解開後去掉尾端後綴就是明文密碼，跟 root 的密碼相同。密碼只在記憶體裡用：絕不寫進任何 log、檔案，不印到螢幕，用完就清掉（`$plainPassword = $null`）；建立帳號用 `New-LocalUser`＋SecureString，不走 `net user`（命令列會洩漏密碼）。建好後加進 Administrators 群組並驗證在群組裡。帳號已存在時跳過不重建。
  (b) `windows-custom-setup.bat` 開頭加第 0 節：檔案在就呼叫 `create-user-account.ps1`，不在就跳過。失敗不擋後面流程（UAC、防火牆、桌面圖示等照跑）。
  (c) `trans.sh` 第 8 步加下載 `tools/create-user-account.ps1` 到 C: 根目錄（跟 `windows-custom-setup.bat` 同一步，grace=true，下載失敗只警告、不中斷安裝）。
- 失敗處理：Unattend.xml 找不到、讀不到、密碼解不開（Value 缺失或後綴對不上）、建立失敗、加群組失敗，全部只寫 log、不擋後面流程、不影響首次開機自動化（語言／FoD／更新／驅動照跑）。Log 在 `C:\first-boot-automation\create-user-account.log`。腳本跑完自行刪除（跟 `windows-custom-setup.bat` 同一個慣例），log 留著。
- 注意：這次正在跑的重灌（2026-12-03，stage-1 剛輸入 root）也可能吃到新版——trans.sh 下載首次開機腳本是在安裝環境裡、stage-1 之後；推得夠快就吃得到，吃不到也沒關係（下次重灌一定吃得到，帳號手動建即可）。
- 驗證：.ps1 維持純 ASCII＋CRLF、括號平衡；解碼邏輯以假 Unattend.xml 模擬驗過（AutoLogon／LocalAccount／AdministratorPassword 三種 Value、密碼本身以 Password 結尾、Value 缺失、base64 損壞，全部正確；模擬的 log 輸出裡沒有出現密碼）。VM 上沒有 PowerShell 與真 Windows，實際建立帳號、加群組、首次登入要等下次真機重灌驗。驗證方法：裝完登入畫面應有 `user` 帳號可選，用 root 的密碼能登入；`net localgroup Administrators` 應列出 `user`。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §24。
- 補註（§25，2026-12-03）：本節寫的「登入畫面除了 root 還有 user」已被 §25 取代——首次開機改完自動登入、刪掉 root 後，登入畫面只剩 user（自動登入）與 Administrator 可選，root 不在了。

### 25. 首次開機刪掉 root、自動登入改成 user：Windows 只留 user＋Administrator 兩個帳號（2026-12-03，`tools/create-user-account.ps1`、`windows-custom-setup.bat`；文件 `docs/first-boot-automation.md`）

- 為什麼：stage-1 一定要輸入 root（Alpine 安裝環境只有 root 能重開機），但 Windows 建成之後 SSH 就沒用了，root 留著礙眼又多餘。阿達 2026-12-03 說 Windows 裡只留 2 個帳號：user（RDP／日常用）＋Administrator（內建，不動，當備援）。所以首次開機建好 user 之後，把自動登入改成 user、再把 root 刪掉。
- 改了什麼（都在 `tools/create-user-account.ps1`，`windows-custom-setup.bat` 只改註解、呼叫不變；`trans.sh` 不用改，第 8 步本來就下載這支腳本）：
  (a) 順序：建 user → 改自動登入成 user → 刪 root。建 user 的邏輯跟 §24 相同（Unattend.xml 解密碼、New-LocalUser＋SecureString、加進 Administrators 群組），但改成旗標式流程：user 已存在時不再直接 return，而是繼續往下走改自動登入、刪 root（否則重跑一次就什麼都不做）。
  (b) 改自動登入：寫 Winlogon 機碼 `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon` 的 `DefaultUserName`＝`user`（REG_SZ），`DefaultPassword` 不動（user 的密碼跟 root 相同，setup 寫進去的值直接沿用；只有缺了才從 Unattend.xml 解出來補寫），`AutoAdminLogon`＝`1`（REG_SZ）。寫完讀回驗證：DefaultUserName 必須是 `user`、DefaultPassword 必須存在，否則不刪 root。DefaultDomainName 不動（本機帳號預設就是本機網域）。
  (c) 刪 root：`Remove-LocalUser -Name root`，刪完驗證帳號已不存在。刪之前三重檢查：user 存在且在 Administrators 群組裡、自動登入已驗證改成 user、刪之前最後再驗一次 user 還在群組裡。任一項不通過就不刪、只寫 log（寧可多一個帳號，也不要把自己鎖在外面）。root 不存在時直接跳過（例如安裝時帳號就是 user）。Administrator 帳號完全不動（重灌腳本怎麼設它就保持那樣）。
- 失敗處理：建 user 失敗、改自動登入失敗、刪 root 失敗，全部只寫 log、不擋後面流程（語言／FoD／更新／驅動照跑），結束碼永遠 0。Log 跟 §24 同一個檔案 `C:\first-boot-automation\create-user-account.log`。密碼絕不寫 log、不印螢幕（log 行已逐行檢查過，沒有任何一行引用密碼變數）。
- 注意：root 的使用者設定檔資料夾（`C:\Users\root`）刪帳號時不會一起刪；不過首次登入還沒發生過、設定檔還沒建立，所以正常情況下根本沒有這個資料夾，不用另外清。
- 驗證：.ps1 維持純 ASCII＋CRLF、括號平衡（三種算法都對得上）；邏輯以 Python 模擬驗過 10 個情境（正常流程、user 已存在、user 不在群組、沒密碼、登錄寫入失敗、DefaultPassword 缺失且無密碼可補、root 不存在、DefaultPassword 缺失但密碼可補、重跑冪等、自動登入本來就是 user），全部正確；模擬的 log 輸出裡沒有出現密碼。VM 上沒有 PowerShell 與真 Windows，實際建帳號、改自動登入、刪 root、重開機自動登入 user 要等下次真機重灌驗。驗證方法：裝完 `net user` 應只列出 user 和 Administrator（root 不在）；重開機應直接自動登入 user，不會跳回登入畫面；`net localgroup Administrators` 應列出 user。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §25。
- 補註（§26，2026-12-03）：本節寫死的 `user`／`root` 現在由 stage-1 問到的 RDP／SSH 使用者名稱決定（預設不變），見 §26。

### 26. stage-1 一次問兩個使用者名稱：SSH Username＋RDP Username（RDP 名稱可自訂）（2026-12-03，`reinstall.sh`、`trans.sh`、`tools/create-user-account.ps1`；文件 `docs/first-boot-automation.md`）

- 為什麼：阿達 2026-12-03 說要改 stage-1 的 Username 提示，改成一次問兩個：SSH Username（重灌用，預設 root）＋RDP Username（個人用，預設 user，可自訂）。之前 §24／§25 的 RDP 帳號名稱 `user` 是寫死在 `create-user-account.ps1` 裡的，stage-1 問了也沒用；現在問到的名字真的會傳進首次開機自動化。
- 改了什麼：
  (a) `reinstall.sh` `prompt_username()`：SSH Username 照原來問（標籤從 `Username:` 改成 `SSH Username:`，預設值不變：Windows 留空用 administrator、其他系統留空用 root）；Windows 才再問 RDP Username（預設 `user`，留空就用 `user`），兩個都用同一套驗證（`assert_username_valid` 改成可帶參數，不帶就驗 `$username`；trans.sh 沒有這個函數，不用同步）。`--username` 照舊；新增 `--rdp-username` 參數（只在 Windows 有效，寫進 `get_long_opts_windows()` 與 usage 的 For Windows Only 一節），給了參數就不問那一項。非 Windows 不問 RDP。`build_extra_cmdline()` 把 `rdp_username` 加進 kernel cmdline（`extra_rdp_username`），trans.sh 本來就通用解析 `extra_*`，不用改解析邏輯。Windows 的安裝資訊也改印兩個名字（SSH Username／RDP Username）。
  (b) `trans.sh` `modify_windows()` 第 8 步：下載 `create-user-account.ps1` 之後，把兩個名字寫進 C: 根目錄的 `create-user-account.conf`（`SSH_USERNAME=...`／`RDP_USERNAME=...`，RDP 沒填就預設 `user`）。設定檔只有帳號名稱、沒有密碼；跑完留在 C: 根目錄（除錯用，帳號名稱而已）。
  (c) `tools/create-user-account.ps1`：開頭讀設定檔（沒有、讀不到或名字不合法就用預設 `user`／`root`，跟 §25 之前的行為完全一樣）；名字驗證跟 reinstall.sh 同一套規則（不為空、不是 `none`、不用 `/ \ [ ] : | < > + = ; , ? * % @`）。兩個名字相同時只建一個帳號、不刪（刪了就沒帳號了）；SSH 帳號是內建 Administrator 時不刪（內建帳號刪不掉，也是備援帳號）。其餘流程不變（建 RDP 帳號 → 自動登入改成它 → 刪 SSH 帳號，三重檢查照舊）。
- 向後相容：舊版流程（沒有設定檔、或 `--username` 只給一個）全部照舊：設定檔缺失就預設 `user`／`root`；RDP 沒問到就預設 `user`。`windows-custom-setup.bat` 不用改（照樣不帶參數呼叫腳本）；`windows.xml` 不用改（RDP 帳號還是首次開機建，不是安裝時建）。`create-user-account.ps1` 跑完照樣自行刪除，log 照舊。
- 驗證：.sh 用 `bash -n` 過語法、.ps1 維持純 ASCII＋CRLF、括號平衡；提示邏輯與設定檔讀取／防呆邏輯以模擬驗過（預設值、留空、只給 `--username`、只給 `--rdp-username`、兩個名字相同、SSH 是 administrator、設定檔缺失／損壞／名字不合法，全部正確；模擬的 log 輸出裡沒有出現密碼）。VM 上沒有 PowerShell 與真 Windows，實際問兩個名字、建自訂名稱帳號、刪 SSH 帳號、重開機自動登入 RDP 帳號要等下次真機重灌驗。驗證方法：下次重灌時 stage-1 應問 SSH Username 與 RDP Username；裝完 `net user` 應只列出自訂的 RDP 帳號和 Administrator（SSH 帳號已刪）；重開機應直接自動登入 RDP 帳號。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §26。

### 27. OOBE 跳過補洞：oobeSystem 加 International-Core，地區與鍵盤頁不再出現（2026-12-03，`windows.xml`）

- 為什麼：2026-12-03 真機重灌，§15 第一次實機驗證失敗：首次開機停在 OOBE「Is this the right country or region?」國家／地區選擇頁（預設 United States），要手動選 Taiwan、按 Yes 才能繼續。§15 的五個 Hide 設定（HideEULAPage、HideOEMRegistrationScreen、HideOnlineAccountScreens、HideWirelessSetupInOOBE、ProtectYourPC=3）管不到地區頁與鍵盤配置頁：這兩頁由 oobeSystem 的 `Microsoft-Windows-International-Core` 元件控制，windows.xml 的 oobeSystem 裡沒有這個元件，OOBE 一定會顯示它們。
- 改了什麼：`windows.xml` 的 oobeSystem 加 `Microsoft-Windows-International-Core` 元件（跟 windowsPE 的 `Microsoft-Windows-International-Core-WinPE` 同一個寫法），四個值都用 `%locale%`：`InputLocale`、`SystemLocale`、`UILanguage`、`UserLocale`。trans.sh 本來就會把全部 `%locale%` 替換成映像的 Default Language（第 8770、8778 行，`locale=$(get_selected_image_prop 'Default Language')` 加 sed），所以不用改 trans.sh，地區與鍵盤頁都會被跳過。§15 的五個 Hide 設定不動（它們是對的，只是管不到這兩頁）。
- 注意：地區預設是映像的 Default Language（en-US IoT LTSC 映像就是 en-US），不是台灣；首次開機自動化（§12）裝好語言包後會把顯示語言與地區改成 zh-TW，最終狀態不變。其他 OOBE 頁面（隱私、帳號、WiFi）還沒驗證過，下次重灌要從頭確認 OOBE 是否真的全跳過。
- 驗證：XML well-formed（python ElementTree）；`%locale%` 替換成 en-US 與 zh-TW 後都 well-formed；oobeSystem 現在有 International-Core 與 Shell-Setup 兩個元件，五個 Hide 設定原封不動。VM 上沒有真 Windows，OOBE 是否真的全跳過要等下次真機重灌驗。驗證方法：下次重灌後首次開機應直接到登入畫面，不出現國家／地區、鍵盤、隱私、帳號、WiFi 任何一頁。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §27。

### 28. 首次開機讀密碼改走 Winlogon DefaultPassword＋.pw 檔：Panther 的密碼會被 setup 清掉（2026-12-04，`tools/create-user-account.ps1`、`trans.sh`、`windows.xml`；文件 `docs/first-boot-automation.md`）

- 為什麼：2026-12-03 真機重灌，首次開機自動化 state 是 DONE，但 `create-user-account.log` 寫「no usable password found in Unattend.xml (Value missing or suffix mismatch)」：user 沒建出來、root 沒刪。原因是 Windows Setup 會在每個 pass 結束時把快取在 Panther 的 Unattend.xml 裡的密碼 `<Value>` 清掉（兩個獨立來源都這樣寫；setup 自己的行為），SetupComplete 時檔案還在、但密碼欄位已經是空的。§24／§25 假設「裝完密碼會快取在 Panther」是錯的——setup 其實有吃到正確密碼（root 帳號建好了、自動登入 root 也成功了），只是吃完就清掉，不留給別人讀。
- 改了什麼：
  (a) `tools/create-user-account.ps1` 讀密碼改成三個來源，依序試：(1) Winlogon `DefaultPassword`（setup 在 specialize 處理 AutoLogon 時寫進去的明文密碼；SSH 帳號是 root 等一般帳號時一定有，是主要來源）；(2) C: 根目錄的 `create-user-account.pw`（trans.sh 第 8 步寫的 base64，跟應答檔裡同一個值；SSH 帳號是 Administrator 時 AutoLogon 被刪、沒有 DefaultPassword，就靠這個）；(3) Panther 的 Unattend.xml（留著當備援，例如 setup 沒跑過的流程）。解碼放寬：base64 解開是 UTF-16LE，先試 `AdministratorPassword` 後綴（一定要先試這個，它本身以 `Password` 結尾）、再試 `Password` 後綴、都沒有就整段當密碼用；三種情況都寫 log（只寫是哪種，不寫密碼）。`.pw` 檔讀完立刻刪（讀成功或失敗都刪），腳本結束時再檢查一次，密碼不留碟上。
  (b) `trans.sh` `modify_windows()` 第 8 步：寫完 `create-user-account.conf` 之後，`$password_base64` 非空時再寫一份到 C: 根目錄的 `create-user-account.pw`（跟 conf 同一個位置、同一個寫法）。`$password_base64` 是全域變數（`install_windows()` 第 8785／8796 行設定，`modify_windows /wim` 在第 9004 行呼叫，在同一個 shell 裡看得到）；`modify_os_on_disk()` 路徑沒有這個變數時跳過不寫，腳本改走 DefaultPassword。
  (c) `windows.xml` 註解修正：AutoLogon 那段本來寫「裝完會快取在 Panther」，改成寫明 setup 會清掉 Panther 的密碼、改走 DefaultPassword／.pw 檔（功能不變，只改註解）。
- 安全門不變：三個來源都讀不到可用密碼時，不建帳號、不刪 SSH 帳號，只寫 log（log 行寫明試過哪三個來源）。密碼還是不寫 log、不印螢幕、不留檔案。
- 驗證：.ps1 維持純 ASCII＋CRLF、括號平衡；解碼邏輯以 Python 模擬驗過（Password 後綴、AdministratorPassword 後綴、無後綴、Value 缺失、base64 損壞、密碼本身以 Password 結尾，全部正確；模擬的 log 輸出裡沒有出現密碼）。trans.sh 用 bash -n 過語法；windows.xml 用 python ElementTree 驗過 well-formed。VM 上沒有 PowerShell 與真 Windows，實際讀密碼、建 user、改自動登入、刪 root 要等下次真機重灌驗。驗證方法：裝完 net user 應只列出 user 和 Administrator（root 不在）；create-user-account.log 應寫從 Winlogon DefaultPassword 讀到密碼；C: 根目錄不應留下 create-user-account.pw。
- 編號注意：§14 為 fix #7（GRUB 內嵌 early config），已於 2026-12-11 推出，本節為 §28。

### 29. 問 OS 大小前先顯示系統碟大小與預估 DATA 大小（2026-12-11，`tools/prepare-and-reinstall.bat`；文件 `docs/prepare-and-reinstall.md`）

- 為什麼：2026-12-11 阿達跑到 OS 大小提示時問「這個是不是該改一改」：舊提示只說預設 140、最小 40，沒告訴使用者碟多大、DATA 會剩多少，等於盲填。2026-12-02 的設計本來就說要先讀出整顆硬碟大小再讓用戶決定，這段一直沒做。
- 改了什麼：問 OS 大小之前，先以 PowerShell 讀 C: 所在系統碟大小並印出（約數 GB，讀不到就跳過、不擋路）；輸入通過驗證後，再按 DATA 起點公式（底座 1041 MiB＋OS 大小＋installer 5300 MiB，GPT 底座計算）算出預估 DATA 大小並印出；OS 大到 DATA 沒空間時直接退回重問，不等建 DATA 那步才失敗。
- 驗證：.bat 維持 UTF-8 with BOM＋CRLF、執行命令純 ASCII、沒有 IF／FOR 區塊內的 echo；算式以 240GB 碟、OS 150GB 驗算：DATA 約 67GB，與 12/03 真機的 67.3GB 一致。真機跑新版提示待下次重灌驗（本次阿達等改好再重跑）。

### 30. 一鍵備妥改成 GUI 視窗：系統碟／OS 大小／保留分區用選的不用打字（2026-12-11，新增 `tools/prepare-and-reinstall-gui.ps1`、`tools/prepare-and-reinstall-gui.bat`，`tools/prepare-and-reinstall.bat`；文件 `docs/prepare-and-reinstall.md`）

- 為什麼：2026-12-11 阿達跑到 OS 大小提示時說「這個就不能做成有 GUI 介面的嗎」：cmd 一問一答容易看漏（§29 印出的系統碟大小他第一眼就說「一樣啊」），而且 stage-1 之前三個問題都要守著打字。這次重灌他就要用 GUI 版，停掉 cmd 那輪也沒差。
- 改了什麼：
  (a) 新增 `tools/prepare-and-reinstall-gui.ps1`（WinForms，UTF-8 with BOM＋CRLF，介面文字是繁體中文）：視窗顯示系統碟大小（跟 .bat 同一個來源：C: 分區 → 所在磁碟）、最後一顆分區（代號＋大小）、未配置空間；OS 大小用數字框（預設 140、最小 40、上限是碟大小減 6GB），改數字就即時算出預估 DATA 大小（跟 §29 同一個公式：碟 MiB − 1041 − OS×1024 − 5300），OS 大到 DATA 沒空間時顯示紅字、開始按鈕停用；保留分區用勾選（勾了才出現「整顆保留磁碟一起複製」），勾保留時顯示後面未配置空間夠不夠 5GB（不夠顯示紅字，但不擋開始，.ps1 執行時會自己停下來）。不是管理員身分時，GUI 問要不要以系統管理員身分重新啟動。
  (b) 新增 `tools/prepare-and-reinstall-gui.bat`（純 ASCII＋CRLF，雙擊啟動器）：只做一件事，用 PowerShell 啟動 GUI；GUI 啟動失敗時 pause 讓錯誤停在畫面上。
  (c) `tools/prepare-and-reinstall.bat` 接受命令列參數：`prepare-and-reinstall.bat [OS 大小] [保留 Y/N] [整碟 Y/N]`，合法就跳過提問直接跑；參數不合法（不是數字、小於 40、不是 Y/N、OS 大到 DATA 沒空間）時改回提問，不會卡在無限重問（每個參數只用一次、用過就清掉）。不帶參數時行為跟以前完全相同。流程本身不變：GUI 只是把選好的值傳給 .bat，建 DATA、備份、抓 .msu、生 ISO 連結、跑 reinstall.bat 還是 .bat 在做。
  (d) GUI 不跑流程、不接 stdin：按開始後，GUI 在一個另外開的黑色命令視窗裡跑 .bat，stage-1 問 root 密碼時在那邊輸入，詳細輸出也在那邊；GUI 視窗每 0.5 秒讀 `prepare-and-reinstall.log` 顯示步驟摘要，.bat 結束時顯示結束碼。關掉 GUI 視窗不會停掉命令視窗裡的流程。
  (e) EXE 版（2026-12-11 稍晚，阿達問「就不能直接就是 EXE 檔？」）：同一個 .ps1 用 PS2EXE 編成 `tools\prepare-and-reinstall-gui.exe`（-noConsole、-requireAdmin），再用 `D:\opencode\sign-all.ps1` 簽名；.ps1 加上 entryPath 判斷（編成 EXE 時 $PSCommandPath 不一定指到 EXE，改走目前處理程序的映像檔路徑找 tools 目錄；提權重啟時 EXE 直接重啟自己）。EXE 只是入口，流程還是 .bat 在跑，旁邊的 .ps1 腳本都要留著。EXE 是二進位檔，push_files 推不上去，fork 上只有原始碼；EXE 在公司電腦編好、簽好之後放進 kit zip。
- 驗證：.bat 維持 UTF-8 with BOM＋CRLF、執行命令純 ASCII、沒有 IF／FOR 區塊內的 echo；參數流程以模擬驗過 8 種組合（合法跳過提問、三種不合法都改回提問、OS 220GB 正確因 DATA 沒空間退回重問）；.ps1 括號平衡、沒有 PowerShell 7 才有的語法、預估公式與 .bat 相同（碟 228,937 MiB、OS 150GB 算出 DATA 68,996 MiB，跟 2026-12-11 真機跑的數字一致）。VM 上沒有 Windows 桌面，GUI 視窗本身沒跑起來測過；第一次真機使用就是 2026-12-11 這次重灌（阿達停掉 cmd 那輪、改用 GUI 跑）。
- 注意：之前列為 §30 候選的四項（KB5132061 裝了 UBR 不變、首次開機語言覆寫空白、SMB1Protocol 逾時、DRIVER log 空白結束碼）仍暫緩、不在本節，等阿達重開再編號。

### 31. GUI 黑色視窗留著不關＋FoD 語言/功能 CAB 離線預下載（2026-12-12，`tools/prepare-and-reinstall-gui.ps1`、`tools/prepare-and-reinstall.bat`、新增 `tools/download-fod.ps1`、`tools/first-boot-setup.ps1`；文件 `docs/prepare-and-reinstall.md`）

- 為什麼：2026-12-11 真機重灌兩個問題。(1) GUI 用 `cmd /c` 開黑色視窗跑 prepare，跑完視窗自己關掉，stage-1 印的 WEB log 網址（隨機路徑）、SSH 資訊和手動重開指令跟著消失，阿達原話「沒有印出可以檢視的方法...就只能乾等啊」。(2) first-boot LANG 階段線上 `Install-Language zh-TW` 跑滿 600 秒逾時，介面維持英文，要事後手動補裝。阿達問 prepare 階段能否先把需要的東西下載好。
- 改了什麼：
  (a) GUI 改用 `cmd /k`，黑色視窗跑完留著不關；完成判定改看 log 標記（`reinstall.bat finished. Exit code: N` 或 `[FAIL]`，500 字 rolling tail 防標記被 0.5 秒讀取切半；開始時跳過舊 log 防誤觸），不看 process 結束。成功時狀態列明示「先記 WEB 網址，再手動重開機（shutdown /r /t 0）」；失敗或標記不明明示不要重開機。prepare 的完成 log 加結束碼，「then reboot into the installer」改成明說不會自己重開。
  (b) 新增 `tools/download-fod.ps1`，prepare 流程加第 4 步（建 DATA、備份驅動、下載 KB5132061 之後，生 ISO 連結之前；步驟編號改 [1/5]…[5/5]＋[6/6]）：`DATA\fod\` 快取齊全（9 個 CAB，名稱＋大小驗證）就跳過；否則下載微軟官方 24H2/25H2 Languages and Optional Features ISO（build 26100.1，6,251,841,536 bytes，SHA-256 `FDBD87C2CD69BA84EF2EA69D5B468938355D0D634B7DE7A1988480F94713A738`，2026-12-12 在 Windows 上實下載驗證），驗大小與 SHA、掛載、只抽 zh-TW 語言包／語言功能／字型／NetFx3 等 CAB 到 `DATA\fod\`、卸載刪 ISO。失敗走 `[FAIL]` 停下，系統還沒動。快取在 DATA 裡，之後重灌不用重抓整顆 ISO。
  (c) `tools/first-boot-setup.ps1` LANG／FOD 改離線優先：`DATA\fod\` 在就用 DISM 離線裝（LANG 以 Add-Package 裝 Basic、語言包、Taiwan 三個 CAB；FOD 的 6 個語言 capability 與 NetFx3、SMB1Protocol 以 `/Source`＋`/LimitAccess` 指快取），不在或離線失敗才退回線上 `Install-Language`／線上 DISM。狀態機（LANG→FOD→UPD1→UPD2→DRIVER→DONE、attempts、reboot cap）不變。ISO 內沒有 SMB1 專用 CAB（只有 SmbDirect，不同功能），SMB1 能否用同一 repo 離線啟用未實測，設計成先試離線、失敗退回線上，不假設一併解決。
- 驗證：格式檢查（.bat／GUI .ps1 UTF-8 with BOM＋CRLF、first-boot 與 download-fod 純 ASCII＋CRLF、括號平衡、無 PS7-only 語法、.bat 無 IF/FOR 區塊內 echo 裸括號）；標記 regex 模擬（結束碼 0/1/3010、[FAIL]、標記被切半）；prepare 參數流程模擬；download-fod 快取判斷邏輯模擬；ISO 大小/SHA 與 ISO 內 zh-tw CAB 清單在 devil-pc 實下載、掛載列目錄確認。VM 上沒有 Windows 桌面與真 Windows，GUI 留窗顯示、FoD 下載抽 CAB、first-boot 離線安裝都未真機驗，下次重灌才是真機驗證（檢查點：黑色視窗跑完不關、GUI 狀態列出現手動重開指示、first-boot log 顯示離線安裝、介面直接繁中）。
- 注意：之前暫緩的四項（KB5132061 裝了 UBR 不變、首次開機語言覆寫空白、SMB1Protocol 逾時、DRIVER log 空白結束碼）仍暫緩；本節的離線來源可能順帶改善 SMB1 逾時，但未驗證前不算解決。

### 32. 自動登入持久化：密碼改存 LSA secret、首次登入補設 registry（2026-12-12，`tools/create-user-account.ps1`、`tools/first-boot-logon.ps1`）

- 為什麼：2026-12-12 真機實查，`create-user-account.ps1` 在 SetupComplete 設定 Winlogon AutoAdminLogon／DefaultUserName／DefaultPassword 並驗證通過（log 有寫），但 OOBE 完成、首次登入後阿達查 registry，AutoAdminLogon 與 DefaultUserName 都是空的，開機不會自動登入。OOBE 會清掉 AutoLogon registry 值，§25 的設計意圖（自動登入持久切到 RDP user）用明文 registry 做法活不過 OOBE。
- 改了什麼：
  (a) `tools/create-user-account.ps1` Phase B：密碼改存 LSA secret（key 名 `DefaultPassword`，netplwiz／Sysinternals Autologon 的做法；advapi32 P/Invoke `LsaOpenPolicy`＋`LsaStorePrivateData`，`LSA_UNICODE_STRING` 長度以 bytes 計、Length 不含 null、MaximumLength 含 null），存完在 C# helper 內以 `LsaRetrievePrivateData` 讀回比對，密碼不回 PowerShell、不 log。registry 只留 AutoAdminLogon=1 與 DefaultUserName，明文 DefaultPassword 值刪除（setup 為 SSH 帳號寫的那份）。密碼讀取順序不變（§28 三來源：Winlogon DefaultPassword → `create-user-account.pw` → Panther），且在刪 registry 值之前先讀。LSA 存失敗或讀回不符，安全門不通過、不刪 SSH 帳號（fail-safe 跟以前一樣）。同名帳號不刪、Administrator 分支、config 缺失 fallback user／root 行為不變。
  (b) `tools/first-boot-logon.ps1`：首次登入補設 AutoAdminLogon=1 與 DefaultUserName（帳號名讀 `C:\create-user-account.conf` 的 RDP_USERNAME，讀不到或不合法用預設 user），防 OOBE 清掉 registry 值；LSA secret 不會被 OOBE 清。寫 HKLM 失敗只 log、不中斷顯示語言等原有功能。冪等，值已正確就跳過。
- 驗證：格式檢查（兩檔純 ASCII＋CRLF、括號平衡、無 PS7-only 語法）；P/Invoke 簽名與 `LSA_UNICODE_STRING` 長度慣例對照公開實作查證（Length＝字元數×2、MaximumLength＝（字元數＋1）×2）；流程模擬（同名帳號、config 缺失、HKLM 寫入失敗不中斷）。VM 上沒有真 Windows，LSA secret 儲存與自動登入未真機驗，下次重灌才是驗證（檢查點：重開機直接進 user 桌面、Winlogon AutoAdminLogon=1／DefaultUserName=user、registry 無明文 DefaultPassword）。
- 注意：kit 不含這兩支腳本（trans.sh 安裝時從 fork 抓），GUI 未改，EXE 與 kit 沿用 §31，不用重建。

### 33. 地區／時區／登入頁語言：first-boot 首次登入自動設台灣（2026-12-14 推，`tools/first-boot-logon.ps1`）

- 為什麼：first-boot 從未設 WinHomeLocation、TimeZone 與 welcome screen，且顯示語言已是 zh-TW 時提早 exit、連 Set-Culture 都跳過。2026-12-12 乾淨重灌後地區 United States、時區 Pacific、登入頁英文，全靠手動補（Set-WinHomeLocation -GeoId 237、Set-TimeZone 'Taipei Standard Time'、Copy-UserInternationalSettingsToSystem，當天手動驗通）。不補的話每次重灌都要再手動一次。
- 改了什麼（只改 `tools/first-boot-logon.ps1`）：
  (a) 新增 `Set-RegionTimeZoneAndCulture`：地區台灣（GeoId 237）、時區 Taipei Standard Time、文化 zh-TW，逐項比對現值、已正確就跳過（冪等），失敗只 log 不中斷。呼叫點放在顯示語言提早 exit 之前、嘗試次數上限檢查之前，所以語言已繁中或語言包還沒裝好時也會先設好地區／時區。
  (b) 新增 `Copy-SettingsToWelcomeScreen`：`Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true`，把目前使用者的語言／文化／地區同步到登入頁與新使用者。只在顯示語言確認 zh-TW 時呼叫（本來就繁中的分支、或剛設定成功的分支），避免把英文抄到登入頁；語言包未裝、要等下次登入重試時不呼叫，下次成功再同步。需管理員權杖（寫 HKU\.DEFAULT），RDP 帳號在 Administrators 且 UAC 關閉，失敗只 log。
- 驗證：格式檢查（純 ASCII＋CRLF、括號平衡、無 PS7-only 語法）；與 §32 版 diff 只含上述新增與兩個呼叫點。VM 上沒有真 Windows，未真機驗；下次重灌檢查點：進桌面地區台灣、時區台北、登出後登入頁繁中，`%TEMP%\first-boot-logon.log` 有三項設定與 welcome screen 同步的 log。
- 注意：kit 不含這支腳本（trans.sh 安裝時從 fork 抓），GUI 未改，EXE 與 kit 沿用 §31，不用重建。

### 34. 自動查新補釘＋完成通知視窗＋ForceAutoLogon（2026-12-14，`tools/download-updates.ps1`、`tools/first-boot-setup.ps1`、`tools/first-boot-logon.ps1`、`tools/create-user-account.ps1`、`tools/first-boot-progress.ps1`）

- 為什麼：2026-12-14 真機驗證 §31／§33 驗通，但三個問題。(1) 補釘寫死 11 月的 KB5132061（26100.9974），12 月已出 KB5143899（26100.10253），且 KB5132061 這次 DISM 錯誤 -2146498504 未裝上、UBR 停在 1742；阿達要求以後下載前先檢查有沒有較新補釘。(2) first-boot 跑完沒有自動重啟也沒有任何提示，桌面停在英文只能傻等，阿達要求至少彈通知視窗。(3) §32 差一步：手動登出讓中文生效時，Windows 清掉 Winlogon AutoAdminLogon／DefaultUserName（無 ForceAutoLogon 會重置），重開機停在登入頁。
- 改了什麼：
  (a) `tools/download-updates.ps1` 下載前先查 Microsoft Update Catalog：GET Search.aspx 搜 24H2 x64 累積更新，解析結果列（須含 Cumulative Update／version 24H2／x64-based Systems，明文排除 Preview／Hotpatch，取 build 最大者）；比內建 KB5132061（26100.9974）新就 POST DownloadDialog.aspx 取全部 `windows11.0-kb*-x64_<sha1>.msu` 連結（checkpoint＋target 可能兩檔）逐檔下載，以檔名內嵌 SHA1 驗證；下載前清掉 DATA\updates\ 內舊 target（只動同樣式檔、保留 KB5043080 checkpoint）。查不到／解析失敗／網路擋住／新包下載失敗，一律退回內建 KB5132061（原 Url／SHA-256 保留），不擋 prepare 流程。
  (b) `tools/first-boot-setup.ps1` UPD 階段通用化：不再寫死 KB5043080／KB5132061 檔名與 SHA-256。掃 DATA\updates\ 的 `windows11.0-kb*-x64_<sha1>.msu`，UPD1 裝 KB5043080 checkpoint（沒有就跳過），UPD2 裝其餘全部、依 KB 號由小到大，逐檔驗檔名 SHA1；DISM 失敗沿用 continue 行為，有裝上才重開。`tools/first-boot-progress.ps1` 進度文字同步改通用（checkpoint／累積更新）。
  (c) `tools/first-boot-logon.ps1` 完成通知：設定完成後啟隱藏 watcher（使用者工作階段，RDP 可見）輪詢 `C:\first-boot-automation\state.txt` 直到 DONE（最長 6 小時、mutex 防重複、marker 檔只彈一次），彈繁中對話框「首次安裝完成，顯示語言已設繁中」，附「立即登出」與「稍後」按鈕；登出後 ForceAutoLogon 自動登回中文桌面。此檔改 UTF-8 with BOM（對話框中文）。
  (d) ForceAutoLogon：`tools/first-boot-logon.ps1` 補設與 `tools/create-user-account.ps1` Phase B 都同時寫 ForceAutoLogon=1（REG_SZ，與 AutoAdminLogon 同型別）並刪除 AutoLogonCount（若存在）；create-user-account 驗證納入 ForceAutoLogon。密碼仍只存 LSA secret、registry 無明文。代價：登出會自動登回，換帳號需按住 Shift。
- 驗證：Catalog 搜尋頁 2026-12-14 在 VM 實測 GET 200，解析邏輯以同一 regex 模擬通過（最新 KB5143899／10253、Preview 列正確濾掉、Safe OS 列不誤判）；格式檢查（download-updates／first-boot-setup／create-user-account 純 ASCII＋CRLF，first-boot-logon／first-boot-progress UTF-8 BOM＋CRLF，括號平衡、無 PS7-only 語法）；與 head diff 逐行審。未實測：DownloadDialog POST（VM 出口擋 POST，目標機應可）、新補釘真下載與 DISM 安裝（UBR 是否跳到 target build）、完成通知彈窗與立即登出、ForceAutoLogon 登出自動登回；下次重灌驗證，fallback 保底是內建 KB5132061。
- 注意：download-updates.ps1 在 kit 內，kit 已重包（EXE 不重編）；其餘腳本安裝時從 fork 抓。

### 35. 顯示語言覆寫：[設定] 還是英文（2026-12-14，`tools/first-boot-logon.ps1`）

- 為什麼：2026-12-14 真機驗證，桌面已繁中，但點進 [設定] 裡面還是英文。實查輸出：使用者語言清單第一個是 zh-Hant-TW、文化 zh-TW，但 `Get-WinUILanguageOverride` 是空的、InstalledUICulture 還是 en-US。腳本只用 `Set-WinUserLanguageList` 設語言清單，從未設 UI 語言覆寫；桌面看起來中文，[設定] 這種 App 仍吃 en-US。這也是 §30／§31 註記裡暫緩的「首次開機語言覆寫空白」，這次真機確認會影響 [設定]，不再暫緩。
- 改了什麼（只改 `tools/first-boot-logon.ps1`）：新增 `Set-DisplayLanguageOverride`，先讀 `Get-WinUILanguageOverride`，已是 zh-TW／zh-Hant-TW 就跳過（冪等），否則 `Set-WinUILanguageOverride -Language zh-TW`（已安裝語言包的標準標籤；語言清單回報的是 zh-Hant-TW），設完讀回並寫 log（原值→新值），失敗只 log 不中斷。兩個呼叫點都在顯示語言確認繁中之後、`Copy-SettingsToWelcomeScreen` 之前：本來就繁中的分支、與剛設定成功的分支，讓登入頁同步也帶到覆寫。語言包未裝、要等下次登入重試時不呼叫，下次成功再設。
- 驗證：格式檢查（UTF-8 with BOM＋CRLF、括號平衡、無 PS7-only 語法）；以 §34 head（commit 118c5155）為底 diff，只含新函數、兩個呼叫點與檔頭註解。VM 上沒有真 Windows，未真機驗；下次重灌檢查點：登出再登入後 [設定] 是中文，`Get-WinUILanguageOverride` 有值（Name 為 zh-TW），`%TEMP%\first-boot-logon.log` 有「UI language override set to ...」一行。
- 注意：kit 不含這支腳本（trans.sh 安裝時從 fork 抓），GUI 未改，EXE 與 kit 不用重建。

### 36. first-boot 完成後自動清理（2026-12-15，`tools/first-boot-setup.ps1`、`tools/first-boot-logon.ps1`）

- 為什麼：2026-12-15 重灌驗證完成（§34／§35，介面中文），C: 根目錄殘留 `$Windows.~BT`、`Windows.old`、`Intel`、`first-boot-automation` 資料夾與 6 個根目錄腳本／設定檔。阿達拍板「自動清理加進腳本，這次先手動清」。
- 改了什麼（清理分兩階段，失敗只 log、不擋 DONE 與完成通知）：
  (a) Phase A 在 DONE 階段（SYSTEM）跑：先把 first-boot.log／state.txt 存一份到 `C:\Windows\Logs\first-boot\`，再刪 `Windows.old`、`$Windows.~BT`、`Intel`，並清 DATA（REINSTALL-DATA，以 volume label 找磁碟代號、不寫死）上的安裝暫存四項：`fod` 語言包快取、`updates` 補釘、`intel-nic-driver.zip` 驅動備份、`first-boot-automation` log 副本（log 副本只在封存副本確認存在後才刪，避免封存失敗時把唯一的 log 刪掉）。只刪這四項，不格式化 DATA、不動其他檔案（preserve 模式下 DATA 可能有使用者資料）；找不到 DATA 就 log 跳過。2026-12-15 阿達看完 E: 殘留後拍板加這段（「完成後這些也就沒有留著的必要了」）。刪除法：takeown＋icacls 授權 Administrators，再 robocopy 空資料夾鏡像（`/MIR /XJ` 不跟 junction、處理長路徑）後 rd；不用 cleanmgr（要預設 StateFlags、LTSC 上行為不穩）也不用 DISM 元件清理（那清 WinSxS、不清 Windows.old）。marker 防重跑。
  (b) Phase B 是 DONE 階段寫出的 `C:\Windows\Logs\first-boot\first-boot-cleanup.ps1`＋排程任務 FirstBootCleanup（SYSTEM、每次登入觸發）：等 `first-boot-logon.ps1` 成功設好顯示語言、寫下 logon-done.marker 才動作（先等 60 秒讓完成通知 watcher 讀到 state.txt 的 DONE），存最後一份 log 後刪根目錄 6 檔（backup-nic-driver.ps1、create-user-account.conf、first-boot-logon.ps1、first-boot-progress.ps1、first-boot-setup.ps1、windows-first-boot.bat）與 `first-boot-automation` 資料夾，寫 cleanup.marker 並註銷 FirstBootCleanup／FirstBootAutomation 兩個排程。分兩階段是因為 state.txt 要留給完成通知 watcher 輪詢、logon 腳本可能還要 RunOnce 重試（最多 5 次登入），DONE 當下全刪會弄壞這兩件事。語言一直設不好就沒有 marker、Phase B 不刪，保留手動重跑的可能。`inetpub`／`PerfLogs` 是系統的，不動；log 永久留 `C:\Windows\Logs\first-boot\` 可查。
- 驗證：格式檢查（first-boot-setup 純 ASCII＋CRLF、first-boot-logon UTF-8 BOM＋CRLF、括號平衡、無 PS7-only 語法）；與 §35 head diff 為純新增。VM 上沒有真 Windows，takeown／icacls／robocopy 刪 Windows.old 的實際效果、Phase B 排程觸發與 marker 時序都未真機驗；下次重灌檢查點：DONE 後 Windows.old／$Windows.~BT／Intel 消失、DATA 上 fod／updates／intel-nic-driver.zip／first-boot-automation 消失（其他檔案不動）、完成通知照常彈、登入後根目錄 6 檔與 first-boot-automation 消失、`C:\Windows\Logs\first-boot\` 有 log 與 cleanup.marker、排程任務兩個都不在。
- 注意：kit 不含這兩支腳本（trans.sh 安裝時從 fork 抓），GUI 未改，EXE 與 kit 不用重建。

### 37. 自動登入修復：PasswordLess=0、DefaultDomainName、首次登入重存 LSA secret（2026-12-15，`tools/create-user-account.ps1`、`tools/first-boot-logon.ps1`、`tools/first-boot-setup.ps1`）

- 為什麼：2026-12-15 真機重灌（§34／§35 驗通、UBR 10253）後自動登入仍不通，實體螢幕停登入頁、RDP 可登入。逐項實查三個原因：(1) `DevicePasswordLessBuildVersion=2`（Windows 11 預設的 Windows Hello 無密碼強制），Winlogon 直接忽略 AutoAdminLogon 並在重開機時把它改回 0（手動補 AutoAdminLogon=1＋DefaultUserName=user 重開，變 0，Security log 無 4625 失敗，代表根本沒嘗試）；改 0 後才有嘗試。(2) `DefaultDomainName` 從未設定。(3) 補齊後開機顯示「登入密碼不正確」：§32 在 SetupComplete 存的 LSA secret 活不過 OOBE／首次登入（§32 假設 secret 不會被 OOBE 清，這次證明不成立；secret 當時存完有讀回驗證、同一密碼也建了帳號且 RDP 登得進去，所以不是存法格式錯，是之後被清掉或覆寫）。阿達用 netplwiz 取消勾選重設密碼後自動登入通了，證明 LSA DefaultPassword 正確存法有效。
- 改了什麼：
  (a) `tools/create-user-account.ps1` Phase B：加寫 DefaultDomainName（電腦名）與 DevicePasswordLessBuildVersion=0（PasswordLess\Device 機碼不存在就建），驗證納入這兩項；安全門不變。`create-user-account.pw` 不再讀完就刪：Phase B 成功時保留到首次登入（給 (b) 重存 secret），不成功才刪。
  (b) `tools/first-boot-logon.ps1`：首次登入（OOBE 之後）先從 `C:\create-user-account.pw` 解碼（base64 UTF-16LE、去 Password／AdministratorPassword 後綴，跟 §28 同規則）重存 LSA secret（同一套 advapi32 P/Invoke，存完讀回比對，密碼不 log），成功後刪 .pw 檔，失敗保留等下次登入重試；.pw 不存在（modify_os 路徑）只補 registry。registry 補設加 DefaultDomainName 與 DevicePasswordLessBuildVersion=0，冪等判斷納入；secret 重存不受 registry 已正確的提早跳過影響（.pw 在就重存）。
  (c) `tools/first-boot-setup.ps1` §36 Phase B 清理清單加 `create-user-account.pw` 當保底（logon 腳本沒成功刪時，清理階段刪掉，不留密碼檔在根目錄）。
- 驗證：格式檢查（create-user-account／first-boot-setup 純 ASCII＋CRLF、first-boot-logon UTF-8 BOM＋CRLF、括號平衡、無 PS7-only 語法）；diff 範圍審。VM 上沒有真 Windows，未真機驗；下次重灌檢查點：實體螢幕開機直進 user 桌面（不停登入頁、不顯示密碼不正確）、登出自動登回、Winlogon AutoAdminLogon 維持 1／DefaultUserName=user／DefaultDomainName=電腦名／ForceAutoLogon=1、DevicePasswordLessBuildVersion=0、registry 無明文 DefaultPassword、C: 根目錄無 create-user-account.pw、`%TEMP%\first-boot-logon.log` 有 LSA re-store 與 .pw deleted 兩行。
- 注意：kit 不含這三支腳本（trans.sh 安裝時從 fork 抓），EXE 與 kit 不用重建。代價：.pw（base64 混淆，跟應答檔同等級）在首次登入前留在 C: 根目錄，比 §32 多留一段時間；首次登入重存成功即刪，清理階段保底刪。

### 38. DATA 快取保留：第二次重灌跳過下載（2026-12-16 草稿，`trans.sh`、`tools/first-boot-setup.ps1`、`tools/download-updates.ps1`、`tools/build-data-partition.ps1`）

- 為什麼：2026-12-14、12-15 兩輪重灌，ISO（4.7GB）、FoD 語言包、補釘全部重新下載。查清現況：DATA 分割區本來就沿用不格式化（build-data-partition 驗證通過就 reuse，trans.sh 也保留 DATA 槽），download-fod／download-updates 本來就有「快取齊全＋hash 驗過就跳過」；快取會失是三個原因：(1) ISO 從未存到 DATA，下載到 installer 分割區 `/os/windows.iso`，下次重灌該分割區被清掉；(2) §36 清理完成後刪 DATA 的 fod／updates，把既有的跳過邏輯廢掉；(3) download-updates 在 Catalog 查不到時退回下載較舊的內建 KB，且新包下載前先刪舊 target，下載失敗會把可用快取一起刪掉。阿達拍板保留快取（DATA 空間確認足夠）。
- 改了什麼：
  (a) `trans.sh` install_windows：下載前先掛 REINSTALL-DATA（ntfs3 rw，掛不上就停用快取、不擋安裝），`cache/windows.iso` 存在且大小（5,144,817,664）＋SHA-256（4f59662a…）都符就直接掛載使用、跳過 aria2；不符就照舊下載，下載完驗證是已知 IoT LTSC ISO 才複製進快取（tmp＋mv 原子換檔，失敗只 warn）。其他 ISO 不進快取、不會污染。斷點續裝的 /os/windows.iso 邏輯不變。
  (b) `tools/first-boot-setup.ps1` §36 清理縮小：DATA 只刪 intel-nic-driver.zip 與 log 副本，fod／updates／cache\windows.iso 快取保留給下次重灌（log 明寫保留）。C: 殘留清理與 Phase B 不變。
  (c) `tools/download-updates.ps1`：Catalog 查不到／下載不完整時，先找 DATA\updates\ 內 hash 驗過、比內建 KB 新的快取 target，有就用它、跳過內建下載；舊 target 改到新包整組下載成功後才刪，下載失敗不毀快取。Catalog 正常時行為不變（查新版、有新抓新刪舊）。
  (d) `tools/build-data-partition.ps1`：多個 REINSTALL-DATA volume 直接報錯（fail-closed，與 trans.sh exactly-one 規則一致，原本只取第一個）；沿用 DATA 時列出三項快取存在與大小、剩餘空間，少於 10 GiB 警告快取可能放不下（不擋流程）。preserve 勾選與否 DATA 快取都保留，preserve 只管最後分割區保護。
  (e) download-fod.ps1 不用改：CAB 齊全＋逐檔 SHA-256 驗過本來就跳過 FoD ISO 下載，§36 不再刪 fod 後自動生效。
- 驗證：格式檢查（ps1 純 ASCII＋CRLF、括號平衡、無 PS7-only 語法；trans.sh bash -n 通過，diff 只在 install_windows 下載段）。VM 上沒有真 Windows／Alpine 真機，未真機驗；下次重灌檢查點：第二次跑 prepare，build-data 顯示 DATA reused＋快取清單、download-fod 顯示 cache complete、download-updates 顯示 [SKIP] 或 [cache]、Alpine 階段顯示 ISO cache hit 跳過 aria2、裝完 DATA 上 fod／updates／cache\windows.iso 都還在。
- 注意：build-data-partition.ps1 與 download-updates.ps1 在 kit 內，kit 需重包（換這兩檔，EXE 不重編，GUI 未改）；trans.sh／first-boot-setup.ps1 安裝時從 fork 抓。第一次／換機／無快取行為與現在相同，裝完留約 10GB 快取在 DATA。

### 39. prepare 自動下載 Microsoft-Activation-Script-chts，安裝完放在 D: 備用（2026-12-16 草稿，新增 `tools/download-mas.ps1`、`tools/prepare-and-reinstall.bat`、`tools/first-boot-setup.ps1`；文件 `docs/prepare-and-reinstall.md`）

- 為什麼：阿達 2026-12-16 要求安裝前把 https://github.com/pkjoe88/Microsoft-Activation-Script-chts（繁中 MAS）下載到 D: 備用，拍板「加進 prepare 腳本，每次自動下載到 D:」，並補充「重點就是安裝完後要有這個檔案存在就對了」。但 prepare 時的 D: 活不過重灌：trans.sh 刪 DATA 以外所有分區（§23），直接下到 D: 會被刪掉。所以走 §38 快取路線：prepare 下載 zip 進 DATA 快取，first-boot 安裝完成後解壓到 D:，結果一樣是安裝完 D:\Microsoft-Activation-Script-chts\ 就在。
- 改了什麼：
  (a) 新增 `tools/download-mas.ps1`：從 codeload 下載 master 分支 zip（2026-12-16 實查 default branch 是 master，main 回 404；zip 約 0.5MB、解壓約 2MB，無 git 依賴，強制 TLS 1.2）到 DATA\cache\Microsoft-Activation-Script-chts.zip。先下 .tmp、驗證 zip 能開且含 MAS\All-In-One-Version-KL\MAS_AIO.cmd 才換檔，下載失敗不毀舊快取。每次 prepare 抓最新版。best-effort：任何失敗印 WARNING、exit 0，不擋重灌（備用工具不是必要步驟）；有舊快取 first-boot 照樣放舊的。
  (b) `tools/prepare-and-reinstall.bat`：FoD 之後、ISO 連結之前加步驟 4b 呼叫 download-mas.ps1，失敗不停；必要檔案檢查加 download-mas.ps1。GUI 只呼叫 .bat、參數介面沒變，GUI 與 EXE 不用改。
  (c) `tools/first-boot-setup.ps1`：DONE 階段清理前新增 Install-MasSpareCopy，把 DATA\cache\ 的 zip 解壓到 D:\Microsoft-Activation-Script-chts\（去掉 archive 的頂層 -master 資料夾，內容直接放）。先解到 D:\.mas-staging 驗證 MAS_AIO.cmd 存在，才刪舊副本換新（preserve 模式留下的舊版會被最新版取代，壞 zip 不毀好副本）。D: 不存在、D: 是 DATA 或系統碟、空間不足 50MB、解壓失敗都只 log 不擋 DONE；zip 留在 DATA 快取，§36/§38 清理明寫保留，下次重灌還能再放。
  (d) 安裝後磁碟代號：C: 系統、D: 通常是 installer 分割區（NTFS、標籤 inst_*，在 OS 之後 DATA 之前；2026-12-15 真機 DATA 是 E:，與此佈局吻合）、E: DATA。first-boot 只認字面 D: 並排除 DATA／系統碟兩種異常，不猜其他代號；D: 不存在就跳過並 log，zip 還在 DATA 可手動解。
- 驗證：格式檢查（download-mas／first-boot-setup 純 ASCII＋CRLF、.bat UTF-8 BOM＋CRLF 且新增行純 ASCII、括號平衡、無 PS7-only 語法）；下載 URL 在 VM 實測可達（codeload master 回 200、543,931 bytes、zip 內含 MAS_AIO.cmd，main 回 404）。VM 無 pwsh、未真機驗；下次重灌檢查點：prepare log 有 [4b/5] 與 MAS spare copy cached、first-boot log 有 [MAS] Spare copy placed、裝完 D:\Microsoft-Activation-Script-chts\MAS\All-In-One-Version-KL\MAS_AIO.cmd 存在、DATA\cache\Microsoft-Activation-Script-chts.zip 還在。
- 注意：download-mas.ps1 與 prepare-and-reinstall.bat、docs 在 kit 內，kit 需重包（加一檔、換兩檔，12→13 檔，EXE 不重編）；first-boot-setup.ps1 安裝時從 fork 抓。

## §40 Intel 網卡驅動直鏈修正（2026-12-16）

- 什麼：`trans.sh` Intel 驅動備援直鏈由 `downloadmirror.intel.com/923981/` 改為 `931390/`（Wired_driver_31.3_x64.zip）。
- 為什麼：2026-12-16 真機重灌，舊連結瀏覽器下載逾時、GitHub 備援 release 不存在，安裝停在 No .inf file。阿達從 Intel 官網抓到正確連結；實測舊連結 302 後 403，新連結 200、40,693,420 bytes。
- 驗證：curl HEAD 實測新連結；真機重跑 /trans.sh 待驗。

## §41 網卡驅動備份三層備援修復（2026-12-16）

- 根因：2026-12-16 真機重灌停在 No .inf file。三層全失效：①DATA 有 intel-nic-driver.zip（300,139 bytes），但 §38 已把 DATA 掛在 /data-cache，copy_data_part_nic_driver 再掛同一裝置到 /data 失敗回傳 1，備份沒被用上；②Intel 備援直鏈編號過期（§40 已修）；③GitHub nic-driver-latest release 從未建立。
- 修法：trans.sh 先查 /data-cache/intel-nic-driver.zip 再走掛載；first-boot 清理保留 intel-nic-driver.zip 不刪（§36 原本會刪）。
- 驗證：bash -n；真機重跑待驗。

## §42 first-boot-logon.ps1 語法修復（2026-12-16）

- 根因：§37 新增 Set-AutoLogonSecret 時漏了 Add-Type here-string 結尾與 try/catch 收尾，腳本 ParserError 從未執行：自動登入沒修、語言/地區/時區設定沒跑、logon-done.marker 沒寫（清理 phase B 因此沒觸發）。2026-12-16 真機停在登入頁查出。
- 修法：補上 here-string 結尾、StoreAndVerify 呼叫與 catch。
- 驗證：真機下載新版先做 Parser 檢查再執行，待驗。

## §43 自動登入/MAS/SMB1 修復（2026-12-16）

- 自動登入：AutoAdminLogon/ForceAutoLogon 改 DWORD 1（原 REG_SZ "1"：登出自動登回通、重開機值被清，netplwiz 手動設則通）；LSA secret MaximumLength 改與 Length 相同（netplwiz/Sysinternals 格式）；清除明文 DefaultPassword 值。
- MAS：無 D: 時把 D: 指派給 DATA 磁碟區再解壓（2026-12-16 log「no D: volume」）。
- SMB1：Enable-Feature 逾時 300s 改 900s（2026-12-16 兩次 300s 逾時）。
- 設定內頁英文：本節未改，待本輪驗證時再對照。
- 驗證：真機再跑一輪待驗。

## §44 §43 自動登入改法更正（2026-12-16 草稿，未推）

- §43 把 AutoAdminLogon/ForceAutoLogon 改成 DWORD、LSA MaximumLength 改與 Length 相同，查證後方向錯誤：Microsoft 文件明寫 AutoAdminLogon 是 REG_SZ "1"（netplwiz 寫的也是 REG_SZ）；公開的 LSA autologon 實作 MaximumLength 含 null terminator（(len+1)*2），原寫法才是慣例。
- 本節還原這兩處為 REG_SZ "1" 與 MaximumLength=(len+1)*2；§43 的 MAS 無 D: 指派、SMB1 逾時 900s、清除明文 DefaultPassword 保留。
- 重開機自動登入被清的根因仍未證實。本輪真正的新變因是 §42 修好後 first-boot-logon 在首次登入自動執行（2026-12-16 是 DONE 後手動跑），連同設定內頁中文一起驗；若仍被清，再對照 netplwiz 寫入值逐項比對，不要再猜型別。

## §45 LINE 完成通知（2026-12-16）

- 無人值守重灌沒螢幕可看，first-boot DONE 時推 LINE 通知（電腦名稱＋時間）。
- 憑證只放 DATA 的 line-notify.json（{"token":"...","userId":"U..."}，使用者自己建），不進 repo/kit；沒設定檔就跳過，失敗只 log 不擋 DONE。
- 驗證：真機待驗（需先在 DATA 建 line-notify.json）。

## §46 開機排程重存 secret＋MAS 路徑修復（2026-12-16）

- 自動登入：2026-12-16 真機值全對、登出自動登回通、重開失敗 0xC000006A（密碼不對），LSA secret 活不過重開。改法：first-boot-logon 保留 autologon.pw（ACL 只給 SYSTEM/Administrators）到 C:\Windows\Logs\first-boot\，註冊 FirstBootAutoLogon 開機排程（SYSTEM）每次開機重存 secret＋補登入值。
- MAS：指派 D: 後 zip 路徑改用 D:\cache\...（原用舊 E: 路徑失敗）。
- 同輪驗證：設定全中文、SMB1 Enabled。
- 驗證：真機再跑一輪待驗。

## §47 啟用 Administrator 供 RDP（2026-12-16）

- 內建 Administrator 停用且無密碼，RDP 登不進去。first-boot-logon 重存 secret 時一併啟用 Administrator、密碼同 user；user 留主控台自動登入，Administrator 當 RDP 帳號。
- 驗證：真機再跑一輪待驗。

## §48 prepare 填 LINE 設定（2026-12-16）

- prepare 新增步驟 4c setup-line-notify.ps1：詢問 LINE token 與 user ID，寫入 DATA\line-notify.json；空白跳過、已有檔案先問是否覆寫、不擋重灌。kit 需重建（新工具＋bat）。
- 驗證：真機再跑一輪待驗。

## §50 first-boot-setup 編碼修復（2026-12-17）

- §45 LINE 訊息中文讓無 BOM 的 first-boot-setup.ps1 在 cp950 PowerShell ParserError，排程結果 1、階段停住。改英文訊息＋UTF-8 BOM。
- 驗證：真機待驗。

## §51 關閉鎖定畫面（2026-12-17）

- 真機：console 已自動登入 user 但被鎖定，實體螢幕停密碼頁，不算無人值守桌面。`first-boot-logon.ps1` 無條件設 `DisableLockWorkstation=1`＋`NoLockScreen=1`（在提早返回之前，同 §49 位置）。
- 驗證：真機待驗（2026-12-18 不 RDP 輪）。

## §52 鎖定修正（2026-12-17）

- §51 把 `DisableLockWorkstation` 寫在 HKLM，但該值是 per-user（HKCU，Remove Lock Computer 使用者原則），HKLM 那份沒作用；`NoLockScreen` 只跳過鎖定畫面圖片，不阻止鎖定。
- §52：首次登入以 user 身分跑時寫 HKCU `DisableLockWorkstation=1`、關螢幕保護鎖定（`ScreenSaveActive=0`、`ScreenSaverIsSecure=0`）；HKLM 寫 `InactivityTimeoutSecs=0`（關閒置自動鎖定）並保留 `NoLockScreen=1`。SYSTEM 的 `-AutoLogonOnly` 執行跳過 HKCU（會寫到 SYSTEM 設定檔）。
- 未證實：同帳號 RDP 斷線造成的 console 鎖定沒有官方關閉開關，`DisableLockWorkstation` 是否擋得住未驗；不 RDP 的無人值守輪不受影響。
- 驗證：已推 fork（dd03ebb6）；真機待驗（不 RDP 輪看實體螢幕直進桌面；另可手動 Win+L 確認不鎖）。

## §53 RDP 斷線解鎖 console（草稿，未推）

- §52 只擋 Win+L／閒置／螢幕保護鎖定；同帳號（user）RDP 斷線把 console 工作階段鎖住沒有官方關閉開關。2026-12-17 建議 1+3 一起做，實際推的 §52（dd03ebb6）只有第 1 條，tscon 那條沒進去，§53 補上。
- `first-boot-logon.ps1` 無條件註冊事件排程 `UnlockConsoleOnRdpDisconnect`（SYSTEM）：LocalSessionManager 事件 24（工作階段中斷連線）觸發 `-UnlockConsoleOnly`，讀最新事件，只在中斷的是自動登入帳號（Winlogon DefaultUserName）且來源不是 LOCAL 時，用 `tscon <session> /dest:console` 把工作階段接回實體螢幕解鎖；Administrator RDP 斷線直接忽略，不會把 Administrator 送上實體螢幕。事件超過 2 分鐘視為舊事件忽略。log 在 `C:\Windows\Logs\first-boot\unlock-console.log`。
- kit 不用換（腳本安裝時從 fork 抓）。
- 驗證：推上 fork 後真機待驗。不 RDP 輪只驗排程有註冊、流程不受影響；tscon 解鎖要另外用 user RDP 連入再斷線，看實體螢幕是否自己回到桌面、Administrator RDP 斷線是否不動 console。

## 使用方式

下次重灌時跑 fork 版的 `reinstall.bat`（會從
`raw.githubusercontent.com/pkjoe88/reinstall/main` 抓 `reinstall.sh`，
其餘檔案也走同一個 fork）。其餘用法與上游相同。

## 回退方式

fork 版若行為異常，直接跑上游原版的 `reinstall.bat`
（`bin456789/reinstall`）即可，什麼都不用改。

## 已知限制

- `confhome` 假設 fork 已建立為 `pkjoe88/reinstall`；尚未建立，需由
  阿達本人在 GitHub 按 Fork 後授權。
- geoip 判定為中國時，`reinstall.sh` 與 `reinstall.bat` 會把 confhome
  換成上游 CN 鏡像／代理，fork 會被繞過（台灣不受影響）。
- Fork 之後需跟著上游更新，否則會越差越遠。
- 以上修改皆未經完整安裝實測：`bash -n` 已通過（reinstall.sh、
  trans.sh、initrd-network.sh），shellcheck 未裝。下次重灌是第一次實測。

## §54 自動登入改為安裝完成後處理（2026-12-18）

- 2026-12-18 嚴格不 RDP 輪：LINE DONE 有到、安裝無人值守跑完，但實體螢幕停登入頁，console 未登入，Security 無自動登入嘗試紀錄（Winlogon 值全對、PasswordLess=0）。首次登入腳本沒登入就不跑，secret 未重存。
- 阿達拍板：安裝過程不要求自動登入。流程改為 DONE 推 LINE 後手動以 user 登入一次（實體或 RDP），首次登入腳本設好自動登入、啟用 Administrator、語言設定；之後重開直進桌面（2026-12-18 真機已驗：手動登入後重開會進桌面）。
- 設定內頁在首次登入後可能仍英文，登出再登入後變中文（完成通知彈窗已提示立即登出）。
- 程式不需改：現行 first-boot-logon 本來就在首次登入做上述設定。§54 只定流程與判準，安裝驗證不再要求無人值守直進桌面。
- 過程中 RDP 用 Administrator（阿達 2026-12-18 明訂）：§47 原本在首次登入腳本才啟用 Administrator，安裝過程中 RDP Administrator 進不去（2026-12-18 認證無效）。§54 改在 create-user-account Phase A2（SetupComplete）就以同密碼啟用 Administrator，first-boot 階段即可 RDP Administrator 監看；首次登入腳本的重複啟用保留無害。

## §55 LINE 提前通知（2026-12-18）

- 阿達明訂：LINE 通知提前，WinPE 階段完成、Windows first-boot 開始時就推，通知用戶用 RDP 以 Administrator 登入一次監看安裝；DONE 時再推一次，通知 RDP 以 user 登入一次完成首次登入設定。
- first-boot-setup 的 Send-LineDoneNotify 改通用 Send-LineNotify -Text；main 開始時以 marker 防重複推早鳥通知。訊息英文（cp950/BOM 教訓 §50）。
- 驗證：格式檢查後推 fork，真機下一輪驗兩封 LINE。

## §57 完成通知改立即重新啟動（2026-12-18）

- 真機結果：DONE 後 RDP user 登入、按「立即登出」後實體螢幕停登入頁不自動登回；重新啟動後直進桌面。阿達結論：語言裝完要重新啟動，不是立即登出。
- 完成對話框改「立即重新啟動」（shutdown /r /t 0），文案同步。
- 同輪 log 發現 §53 unlock-console 排程註冊失敗：MSFT_TaskEventTrigger 無 Enabled 屬性（Exception setting "Enabled"），拿掉該行，觸發器預設啟用。

## §56 LINE 提前通知失敗重試（2026-12-18）

- §55 靜態審查發現：early marker 在送出失敗時也寫入。first-boot 剛開始時網路或 DATA 磁碟代號可能還沒就緒，Send-LineNotify 失敗後整輪不會再推提前通知，用戶就等不到叫他 RDP Administrator 的那封。
- Send-LineNotify 改回傳成功/失敗；Invoke-EarlyLineNotify 只在 LINE 真的接受後寫 marker，失敗在每個 stage 邊界重試，DONE 時不再補推（DONE 通知本身會推）。
- 訊息維持英文；檔案 UTF-8 BOM。真機下一輪驗：WinPE 完成後收到提前通知、DONE 收到第二封。

## §58 直接裝繁體中文 ISO＋轉 IoT＋更新改 wusa（2026-12-18）

- 阿達拍板：改直接裝繁體中文版，裝完再轉 IoTEnterpriseS，再把更新補上。根因：en-US ISO 加語言包後桌面中文但[設定]／Windows 安全性英文，多輪未解。
- ISO 換官方 zh-tw_windows_11_enterprise_ltsc_2024_x64_dvd_6287d84d.iso（5,268,121,600 bytes，SHA-256 3140708f…730c，ntriver 同來源）：prepare ISO_FILENAME、get-iso-link 預設、trans.sh ISO 快取 size/SHA 同步。DATA 舊 en ISO 快取會因 size 不符自動下載新的覆蓋。
- LANG 階段：系統地區已 zh-TW 就跳過語言包（繁中 ISO 原生）。
- 新增 EDITION 階段（DRIVER 後、DONE 前）：EnterpriseS 以公開 GVLK 轉 IoTEnterpriseS（只轉版本，啟用另行），已是 IoT 就跳過，失敗不擋 DONE。
- 更新改 wusa：2026-12-18 真機 DISM Add-Package checkpoint KB5043080 回 552、target 裝了 UBR 沒變；手動 wusa 兩支都回 0。UPD1/UPD2 改 wusa /quiet /norestart。
- kit 需重建（prepare bat＋get-iso-link 在 kit 內）；first-boot-setup/trans.sh 安裝時抓 fork。

## §59 映像名稱對應繁中 Enterprise ISO（2026-12-18 晚間靜態審查）

- §58 換繁中 Enterprise LTSC ISO，但 prepare 的 IMAGE_NAME 仍是舊的「Windows 11 IoT Enterprise LTSC 2024」；Enterprise ISO 內只有 Enterprise／Enterprise N 兩個映像，trans.sh 整行比對不到會停下來等 SSH 手動輸入 /image-name，無人值守會卡住。
- prepare IMAGE_NAME 改「Windows 11 Enterprise LTSC 2024」（裝完由 §58 EDITION 階段轉 IoTEnterpriseS）。
- trans.sh 加備援：找不到指定映像時自動去掉名稱中的「IoT 」再比對一次，仍找不到才照舊等手動輸入。
- kit 需重建（prepare bat 在 kit 內；GUI 只呼叫 bat，EXE 不用重編）；trans.sh 安裝時抓 fork。
- 未真機驗：zh-tw ISO 內映像實際名稱未實測，依官方 Enterprise LTSC ISO 結構（Enterprise＋Enterprise N）推定；備援邏輯就是為了名稱推定錯誤時也不卡住。
- 2026-12-19 早上補第二層備援：prepare 已改非 IoT 名稱後，第一層「去掉 IoT」備援不會觸發；若 zh-tw WIM 實際名稱與推定不同（例如沒年份），仍會卡住等輸入。第二層改為：精確比對失敗時，從映像清單挑唯一的非 N、非 IoT「Enterprise＋LTSC」映像自動用；候選 0 個或 2 個以上不猜、照舊等手動輸入。bash -n 通過，四種清單模擬（有年份／沒年份／含 IoT／無 Enterprise）結果正確。未真機驗。

## §60 ntriver API 改 PUT（2026-12-21）

- 2026-12-21 真機 prepare 第 5 步失敗：get-iso-link 用 GET 呼叫 ntriver API 拿不到 URL，重灌未開始（未清盤）。
- 根因：ntriver 2026-12-20 改版，/api/drive/generate-link 的 GET 改 302 轉下載索引頁；新版 DriveLinkGenerator 改用 PUT（加 X-Original-Referrer header），網頁另有 Turnstile，但 API 本身不驗 token。zh-tw 與舊 en-us 檔名 GET 都一樣被轉，證實是 API 改版不是檔名問題。
- 修法：get-iso-link.ps1 的 Invoke-RestMethod 與備援 Invoke-WebRequest 都改 -Method Put 並帶 X-Original-Referrer: direct。
- 驗證：阿達在目標機手動 PUT 實測 success True、bytes 5268121600 與 ISO 大小一致；腳本 ASCII、CRLF、括號平衡檢查通過。kit 需重建（get-iso-link 在 kit 內）。

## §61 DONE 通知加啟用狀態（2026-12-21）

- 阿達要求：加上是否啟用。2026-12-21 真機輪（§59＋§60）結果：[設定]中文、IoTEnterpriseS、UBR 10253 都通，但 LicenseStatus 5 未啟用，手動 slmgr /ato 回 0x8007007B（GVLK 找 KMS 主機失敗），這輪沒自動吃到數位授權；啟用仍是手動步驟（MAS 備用副本在 D:，腳本不自動跑）。
- first-boot-setup 新增 Get-ActivationStatusText：查 SoftwareLicensingProduct 的 LicenseStatus，1 寫 Activated、其他寫 NOT activated (LicenseStatus N)、查不到寫 unknown，不擋 DONE。
- EDITION 轉版後查一次寫 log；DONE 時再查一次寫 log 並加進 DONE LINE 訊息。DONE 當下狀態之後啟用不會更新 LINE。
- kit 不用重建（first-boot 安裝時抓 fork）。

## §62 DATA 標籤遺失時以標記檔認回（2026-12-21）

- 2026-12-21 下一輪 prepare 第 1 步失敗：D:（88.1GB、剩 81.8GB）裝著上一輪快取但 REINSTALL-DATA 標籤不見，build-data-partition 認不出 DATA，想把 D: 縮小重建，報誤導性的空間不足。根因是標籤遺失，不是空間。
- 另一個現實：DATA 起始 153918 MiB，OS 150GB＋installer 5300MiB 需要 DATA 起始 >=159941 MiB，塞不下；這顆碟 DATA 不動時 OS 上限 144GB。
- 修法：build-data-partition 在縮小/刪除分支前先查最後分割區的 DATA 標記（cache\windows.iso、line-notify.json、fod、updates、intel-nic-driver.zip、Microsoft-Activation-Script-chts，至少兩個命中）：命中就自動貼回 REINSTALL-DATA 標籤並沿用；起始太早時明確報 OS 上限 GB 數，不再報縮小空間不足。preserve 模式不動。
- kit 需重建（build-data-partition 在 kit 內）。

## §63 不保留時自動刪最後分割區建 DATA（2026-12-21）

- 換一台電腦測：C: 150GB＋D: 88.1GB（舊檔案、不用保留），prepare 第 1 步停下來要用戶手動刪 D:。阿達明訂不想手動跑 PowerShell，改好再一次測。
- 修法：preserve 關閉時，最後分割區不是 DATA（無標籤、§62 標記不到兩個）就直接刪掉它、在 DATA 起始位置建新 DATA，不再停下來。preserve 開啟時行為不變，永遠不刪。
- 防呆：不刪系統分割區、不刪 kit 所在分割區。preserve 沒勾就是不保留的決定，trans.sh 本來也會刪非 DATA 分割區。
- kit 需重建（build-data-partition 在 kit 內）。

## §64 刪分割區後 DATA 起始取空閒空間起點（2026-12-21）

- §63 真機第一跑：D: 刪成功，但 New-Partition 在 149701 MiB 建 DATA 失敗「The specified offset is not valid」——C: 實際結束在 153918 MiB，149701 落在 C: 裡面。DATA 起始是下限不是固定位置。
- 修法：刪完後重查剩餘分割區，DATA 起始取 max(下限, 最後分割區結束位置)。
- kit 需重建（build-data-partition 在 kit 內）。

## §65 繁中 ISO 不再下載語言 CAB（2026-12-21）

- 阿達問：已經用繁中 ISO 安裝了，為什麼還下載語言檔。prepare 第 4 步 download-fod 仍抓 6.25GB FoD ISO 只為抽 9 個 CAB，其中 8 個是 zh-TW 語言 CAB，§58 後 LANG 階段已跳過、根本沒人裝。
- 修法：download-fod 只保留 NetFx3 CAB（FOD 階段還要用）；first-boot FOD 階段先查每個 zh-TW capability 是否已安裝，已安裝就跳過（繁中 ISO 原生帶），缺的才走線上 DISM。
- kit 需重建（download-fod 在 kit 內；first-boot 安裝時抓 fork）。

## §66 全流程舊假設清理（2026-12-21）

- 阿達要求順便檢查還有哪裡。查到：(1) download-fod §65 後只剩 NetFx3，但仍下載 6.25GB FoD ISO 抽 71MB CAB；改成只查快取、不下載，NetFx3 走線上安裝，永遠 exit 0。(2) first-boot LANG 離線路徑在語言 CAB 不齊時會把空安裝當成功；加不齊就落回線上。(3) prepare bat 的 BOM 讓 @echo off 變亂碼、整支 bat 逐行印出來；拿掉 BOM、第二行 chcp 65001。(4) prepare/docs 舊文字：KB5132061、IoT 映像名、en-us ISO 連結更新為現行繁中流程。
- kit 需重建（download-fod、prepare bat、docs 在 kit 內；first-boot 安裝時抓 fork）。

## §67 DATA 起始太早時自動縮 OS 大小（2026-12-21）

- DATA 用 140GB 布局建好後改選 150GB，prepare 第 1 步直接失敗要用戶重跑改數字，反覆操作。阿達明訂不要反覆做無意義的操作。
- 修法：既有 DATA 起始太早時不失敗，算出塞得下的最大 OS GB 數，寫 override 檔給 prepare bat 接手，整輪用縮小後的 OS 大小跑完，快取不動。標記認回分支同理。
- kit 需重建（build-data-partition、prepare bat 在 kit 內）。

## §68 OS 大小照用戶選的，DATA 重建不縮水（2026-12-21）

- §67 自動縮 OS 大小被阿達否決：140 不是固定的，選幾 GB 就要幾 GB。
- 修法：既有 DATA 起始太早時，把快取（cache、fod、updates、line-notify.json、intel-nic-driver.zip）先複製到 C:\prepare-data-stash，刪 DATA、在正確起始重建、還原快取。不縮 OS、不重下載、不重跑。preserve 模式仍不刪 DATA，照舊報錯。
- kit 需重建（build-data-partition、prepare bat 在 kit 內）。

## §69 安裝版本選擇 Win10/Win11（2026-12-21）

- 阿達要求加功能：安裝 WIN10 或 WIN11。拍板 Win10 用 LTSC 2021 繁中、轉 IoTEnterpriseS（與 Win11 LTSC 2024 同路線）。
- GUI 加版本單選（Win11 LTSC 2024 預設 / Win10 LTSC 2021），第 4 個參數傳給 prepare bat；bat 依版本換 ISO 檔名與映像名（Win10: zh-tw_windows_10_enterprise_ltsc_2021_x64_dvd_80dba877.iso、Windows 10 Enterprise LTSC 2021，5,034,770,432 bytes）。
- download-updates 加 -WinVer：Win10 查 Catalog 21H2/19044、msu 前綴 windows10.0，無內建備援、抓不到就跳過更新不擋重灌；first-boot UPD 認 windows10/11 兩種 msu。
- trans.sh ISO 快取分版：Win11 cache/windows.iso（size+SHA）、Win10 cache/windows10.iso（size 驗證，SHA 未釘），互不污染。
- EDITION 轉版金鑰兩版相同（IoT LTSC GVLK），first-boot 不用改金鑰。
- 未真機驗：Win10 ISO 內映像實際名稱依官方結構推定，trans.sh §59 備援（挑唯一非 N、非 IoT Enterprise+LTSC）兜底；GUI EXE 需重編簽名。

## §70 Win10 Catalog 標題無 build 號（2026-12-21）

- 阿達追問 Win10 更新有沒有改到。實查 Catalog：Win10 21H2 標題只有 (KBxxxx)，不像 Win11 有 (26100.x)，§69 的正則要求 build 會全部不匹配、更新被跳過。
- 修法：build 改可選，無 build 時用 KB 號排序；排除 Dynamic Cumulative。實查當下最新 KB5143583（2026-12）。
- kit 需重建（download-updates 在 kit 內）。

## §71 Win10 msu 連結比對漏改（2026-12-21）

- §69 的 linkPattern 替換沒套上（字串不匹配、靜默失敗），仍寫死 windows11.0，Win10 dialog 有連結也比對不到。阿達真機跑出「listed no .msu links」。
- 修法：linkPattern 用 $MsuPrefix 組。kit 需重建。

## §72 dialog 無連結時印診斷（2026-12-21）

- §71 修完真機仍 listed no .msu links。加診斷輸出：dialog html 長度、第一個 .msu 位置與前後片段，下次跑直接看得到差異。

## §73 Win10 轉 IoT 需先有累積更新，DONE 通知加版本（2026-12-21 草稿，未推）

- 2026-12-21 Win10 真機輪：D:\updates 空的（§69/§70 更新下載洞），first-boot 在原始 build 19044.1288 跑 EDITION 轉版，阿達發現沒轉成 IoT。Microsoft 文件：Win10 IoT Enterprise LTSC 2021 的轉版金鑰需要 2023-05 累積更新（19044.2905）或更新版本才生效，原始映像上不會轉。金鑰本身兩版相同沒錯，缺的是更新前置條件。
- 修法：first-boot EDITION 階段先查 build/UBR，19044 且 UBR<2905 時明確寫 log 說明原因（仍嘗試轉版、不擋 DONE）；DONE LINE 比照 §61 啟用狀態，加上 Edition: 目前版本，轉版失敗不用開 log 就看得到。
- kit 不用重建（first-boot 安裝時抓 fork）。

## §74 更新第二遍 UPD3（2026-12-21）

- Win10 累積更新有前置條件（SSU／較早累積更新）：KB5143583 第一次 wusa 只裝前置部分（UBR 1288→7725，目標 7943），重開後還要再裝一次，阿達問能否自動。
- 修法：first-boot 加 UPD3 階段，對同一批 msu 再跑一遍；已裝好的回警告碼、不重開。Win11 多跑一遍無害。
- kit 不用重建（first-boot 安裝時抓 fork）。

## §75 Win10 checkpoint KB5062554（2026-12-21）

- §74 的 UPD3 第二遍不夠：Win10 最新累積更新獨立安裝前須先有 KB5062554（2025-07-08，build 19044.6093、SSU 19044.6088），原始 19044.1288 直接裝最新版不會套用。
- 修法：download-updates Win10 連 KB5062554 checkpoint 一起抓；first-boot UPD1 裝 checkpoint（5043080/5062554）、UPD2 裝最新版、UPD3 再跑一遍；UBR<6093 時明確 SKIP 寫 log。
- kit 需重建（download-updates 在 kit 內）。

## §76 REINSTALL-DATA 隱藏（2026-12-21）

- 阿達的 D: 有其他用途，拍板 DATA 隱藏不給代號。
- first-boot DONE 結尾移除 DATA 代號；MAS 備份改放 C:\Microsoft-Activation-Script-chts（原本放 D: 其實是 DATA 本身，隱藏後拿不到）。
- prepare build-data 開頭：DATA 無代號時自動配第一個空代號，後續步驟照常；trans.sh 本來就認標籤。
- kit 需重建（build-data 在 kit 內）。

## §77 版面 C OS / D MYDATA / DATA 10GB 隱藏（2026-12-21）

- 阿達計畫：C: OS 自訂、D: MYDATA（不保留）、最後 REINSTALL-DATA 固定 10GB 隱藏。只留一版快取 10GB 夠。
- build-data：DATA 固定建在碟尾 10GB，位置不對就 stash 快取重建；新建也只切 10GB。
- first-boot DONE：隱藏 DATA 後在中間未配置空間建 D: MYDATA（NTFS），內容不跨重灌保留。
- kit 需重建（build-data 在 kit 內）。未真機驗。

## §78 明天真機前審查修正（2026-12-21 草稿，未推）

- §77 first-boot 建 MYDATA 前沒處理 installer 分割區（標籤 inst_*、5.3GB、通常佔 D:）：D: 被佔時 MYDATA 建不起來；installer 無代號時 MYDATA 會建在它後面、中間留 5.3GB 殘骸。修法：DONE 隱藏 DATA 後先刪同碟 inst_* 分割區，再建 D: MYDATA。
- build-data 空間檢查仍是舊假設（installer 後留 1GB 就過）：OS 選太大會通過 prepare、重開後才在 trans.sh 撞 DATA。修法：OS+installer 結束位置不得超過碟尾 10GB DATA 起始，超了直接報這顆碟 OS 上限 GB 數。
- DATA 重建 stash 加大小守門：快取超過 9GB（例如兩版 ISO 都留著）時在刪 DATA 前停下，不在還原一半才失敗。
- kit 需重建（build-data 在 kit 內；first-boot 安裝時抓 fork）。未真機驗。

## §79 DATA 改 15GB＋換版清舊更新（2026-12-21 草稿，未推）

- 10GB 是照錯誤估計定的（Win11 更新約 1GB）：實際 Win11 .msu 4,730,812,571 bytes（4.4 GiB）、ISO 快取 5,268,121,600 bytes（4.9 GiB），一版 Win11 快取就 9.3 GiB 起跳，還沒算 fod／驅動／MAS。明天若測 Win11，DATA 重建成 10GB 後裡面是 Win10 快取約 7GB、剩約 2.5GB，下載 Win11 .msu 那步就會爆、prepare 直接停。
- build-data：DATA 固定改碟尾 15GB（target start、-Size、stash 守門 14GB、§63 路徑空間檢查同步）。
- download-updates：Remove-StaleTargetMsus 改清另一版本的 .msu（只留本版 checkpoint），換版不留舊套佔空間。
- first-boot：Get-UpdateMsus 依 CurrentBuild 只收本版 windows10.0／windows11.0 套件，舊套殘留也不進 wusa。
- kit 需重建（build-data＋download-updates 在 kit 內；first-boot 安裝時抓 fork）。括號平衡、CRLF、BOM 驗過，未真機驗。

## §80 MBR 模式（Legacy BIOS 舊機器，僅 Win10）（2026-12-22 草稿，未推）

- 背景：舊機器只能 Legacy BIOS 開機。Win10 LTSC 2021 本身支援 MBR 安裝；上游 trans.sh/reinstall.sh 本來就有 BIOS 分支（stage-1 i386-pc grub＋g2ldr＋bootsector BCD 項、trans.sh msdos 分割表＋OS boot 旗標、unattend InstallTo PartitionID 1），§80 只補接線與守門，UEFI 路徑不動。
- GUI：Win10 選項下加「MBR 模式」勾選框，選 Win11 自動取消並停用；第 5 參數傳 MBR/UEFI。EXE 需重編簽名。
- prepare bat：第 5 參數 BOOTMODE，MBR 且 Win10 才生效（Win11 強制 UEFI）；傳 `-BootMode` 給 build-data、傳 `--force-boot-mode bios` 給 reinstall.bat。
- build-data：`-BootMode` 參數；模式與碟的 PartitionStyle 不符直接停（MBR 模式配 GPT 碟、UEFI 模式配 MBR 碟），MBR 碟超過 2 TiB 直接停（DATA 在碟尾會超出 MBR 可定址範圍）。幾何本來就分 GPT base 1041／MBR base 1，不用改。
- MBR 版面（主分割區上限 4，實際最多 3）：OS（active）→ installer → 未配置（MYDATA 未來位置）→ DATA 碟尾 15GB。first-boot DONE 刪 installer 後在中間建 D: MYDATA、隱藏 DATA，MBR 下同樣是主分割區，不超限。轉 IoT、更新、LINE 都不變。
- 未真機驗：stage-1 g2ldr 開機、trans.sh MBR 切碟、WinPE setup 在 MBR 的開機寫入（bootmgr/bootsect 由 setup 處理）、first-boot MYDATA 建立。kit 需重建（GUI EXE＋bat＋build-data）。

## §81 Defender 預檢 fail-fast＋版面估計修正（2026-12-22 草稿，未推）

- 2026-12-22 真機：prepare 全步完成、16:38 進 reinstall.bat 後 stage-1 無聲死掉，GUI 與黑窗一起消失，log 只到 [6/6]，開機項沒建。log 開頭有 geoip 警告，Defender 即時保護未關是最可能原因（未證實）。
- prepare bat 開頭加 Defender 預檢：Get-MpComputerStatus 確認即時保護 ON 就立刻停並說明，什麼都還沒改；OFF 繼續，查不到（UNKNOWN，第三方防毒）不擋。不要跑完 6 分鐘 prepare 才死在 stage-1。
- 版面估計公式漏改 §77/§79：bat 與 GUI 還用舊公式把 MYDATA+DATA 合計報成 DATA 大小（log 寫 67GB），OS 上限守門也少扣碟尾 15GB。改為報 MYDATA 約多少＋DATA 固定 15GB，OS 太大在 GUI/bat 就擋下並報上限。
- GUI 順手修：黑窗結束後重新啟用 Win10/Win11 與 MBR 勾選（原本只啟用開始鈕與 OS 大小）。
- 驗證：CRLF/BOM 沿用原檔、括號平衡、舊公式已清、公式以 223GB 碟 OS150 驗算 MYDATA 約 51GB。未真機驗；推了 GUI 要重編簽名、kit 重建。

## §82 C 不再吃掉 MYDATA 空間（2026-12-23）

- 2026-12-22 Win11 輪真機結果：DONE 完成但沒有 D 槽。分割區實查 C 223GB 吃滿、DATA 15GB 隱藏，中間 MYDATA 空間被 C 吃掉。
- 根因：上游 windows-resize.bat 在刪 installer 分割區後對 C 執行 diskpart extend（無大小上限），把 C 一路擴到 DATA 前，first-boot DONE 建 MYDATA 時已無未配置空間（LargestFreeExtent 不足，log 寫 skipped）。§77 版面設計時漏了這個上游行為。
- 修法：windows-resize.bat 只刪 installer、不 extend。C 停在自訂 OS 大小，中間空間留給 first-boot DONE 建 D: MYDATA（§78 邏輯不變，installer 已刪時該步自動跳過）。
- 驗證：CRLF 沿用、extend 行已移除且只移除一行。未真機驗；下次重灌驗 C 大小＝自訂值、D: MYDATA 出現。

## §83 GRUB 解壓 7z segfault fallback（2026-12-23）

- 重跑 Win11 輪 stage-1：GRUB zip 下載成功，cygwin 7z 解壓 segfault（exit 139），reinstall.bat 中止，分割區未動。
- 修法：7z 失敗改用 unzip（同樣排除 i386-efi/locale/themes），不再整段中止。
- 驗證：bash -n 通過、替換只命中一處。未真機驗，重跑即驗。

## §84 prepare 刪舊 reinstall.sh 快取（2026-12-23）

- §83 推上後連跑兩次仍 segfault、錯誤行號 3705 是舊版：reinstall.bat 只在 reinstall.sh 不存在時下載，kit 目錄裡的舊 copy 一直被沿用，fork 新版永遠抓不到。
- 修法：prepare step 6 前刪掉 reinstall.bat 旁的 reinstall.sh，stage-1 每次抓最新。
- 驗證：BOM/CRLF 沿用、替換只命中一處。kit 需重建（bat 在 kit 裡）。

## §85 GRUB 解壓 fallback 改 PowerShell（2026-12-23）

- §83 的 unzip fallback 真機不存在（cygwin 沒裝 unzip，exit 127）。
- 改 PowerShell Expand-Archive（Windows 內建），全解壓，多的 i386-efi/locale/themes 無害。
- 驗證：bash -n 通過。重跑即驗（§84 kit 會自動刪舊 reinstall.sh 抓新版）。

## §86 DONE 後刪 line-notify.json（2026-12-23）

- 阿達明訂：安裝完一定要刪 DATA 上的 line-notify.json，裡面有 LINE token，被拿去做其他用途就毀了。
- first-boot DONE 發完 LINE 後、隱藏 DATA 前刪除；下次重灌 prepare 4c 重新問 token/user ID。
- 驗證：插入點在 DONE Send-LineNotify 之後、Get-DataDrive 還找得到 DATA。未真機驗。

## §88 完成通知拿掉語言措辭（2026-12-28）

- 2026-12-28 Win11 真機輪全過；首次登入完成通知還寫「顯示語言已設定為繁體中文、重新啟動後介面變中文」，但現在直接裝繁中 ISO、進桌面就是中文，阿達指出不用再提語言。
- first-boot-logon.ps1 通知改為「首次安裝已完成。重新啟動後會自動登入回桌面。」，「立即重新啟動」按鈕保留（自動登入重開生效）。
- 驗證：BOM 保留、只改一行字串、按鈕邏輯未動。腳本安裝時從 fork 抓，kit 不用換。

## §89 MAS 備用副本改在 D: MYDATA 建好後放置（2026-12-28）

- 根因：2026-12-28 Win11 真機輪，MAS zip 留在隱藏 DATA 的 cache\，D: 沒有 Microsoft-Activation-Script-chts，阿達手動複製解壓。查 first-boot-setup.ps1：Install-MasSpareCopy 在 DONE 早期（建 D: MYDATA 之前）就跑，當時 D: 是 installer 分割區或 DATA 本身，§76 因此把目的地改成 C:\Microsoft-Activation-Script-chts，跟 §39 原意（安裝完 D:\Microsoft-Activation-Script-chts\ 要存在）不符。
- 修法：Install-MasSpareCopy 移到 Invoke-DoneStage 最後、D: MYDATA 建好且 DATA 已隱藏之後才跑；目的地改回 D:\Microsoft-Activation-Script-chts。DATA 已隱藏，暫配一個未用代號（X 起往下找）讀 cache\ zip，讀完移除代號恢復隱藏。D: 不存在、D: 是 DATA/系統碟、空間不足、zip 不在、解壓或 MAS_AIO.cmd 驗證失敗（含 Defender 攔截）都只寫 log 不擋 DONE；不自動執行 MAS 本身。
- 驗證：BOM/CRLF 保留、括號平衡、純 ASCII、prepare 下載位置（DATA\cache\Microsoft-Activation-Script-chts.zip，download-mas.ps1）與 first-boot 讀取位置一致。未真機驗，下一輪檢查 first-boot log [MAS] Spare copy placed at D:\... 與 D:\Microsoft-Activation-Script-chts\MAS\All-In-One-Version-KL\MAS_AIO.cmd 存在。腳本安裝時從 fork 抓，kit 不用換。

## §90 DONE 後在 D: 放關閉 RDP 腳本（2026-12-28）

- 阿達要求：reinstall 完成後把關 3389 的腳本放在 D:，他自己執行。安裝中途要用 RDP（Administrator、user 首次登入），所以只放檔、不自動執行。
- first-boot-setup.ps1 新增 Install-CloseRdpScript，在 Invoke-DoneStage 最後（D: MYDATA 建好、MAS 放置之後）寫 D:\close-rdp-3389.bat：管理員檢查、fDenyTSConnections=1、停用 Remote Desktop 防火牆規則群組、停用 TermService。D: 不存在、D: 是 DATA/系統碟、寫檔失敗都只寫 log 不擋 DONE，比照 MAS。
- 驗證：BOM/CRLF 保留、括號平衡、新函數純 ASCII；產生的 bat 內容與已自測版逐行一致（ASCII、CRLF、IF 區塊 echo 無裸括號）。未真機驗，下一輪檢查 D:\close-rdp-3389.bat 存在與 log [RDP] Close-RDP script placed。腳本安裝時從 fork 抓，kit 不用換。

## §91 Win10 選擇被 Win11 ISO 快取蓋掉（2026-12-28）

- 根因：2026-12-28 先跑 Win11 輪全過（DATA cache/windows.iso 已快取），同台 GUI 選 Win10 LTSC 2021 重跑卻裝成 Win11。查 trans.sh ISO 快取：Win10 快取分支有 URL 大小核對，Win11 快取分支（windows.iso，size+SHA-256）完全沒核對這次要裝的版本，選 Win10 時仍命中 Win11 快取、跳過下載；IMAGE_NAME 是 Win10 名稱，映像比對再靠 §59 唯一 Enterprise LTSC fallback 選中 Win11 映像，默默裝錯版。
- 修法：trans.sh 以 image_name（reinstall.sh 已轉小寫）判斷 want_win10，只有對應版本的快取可命中（Win10 只用 windows10.iso、Win11 只用 windows.iso），不符就走正常下載；log 印出選擇映像與兩份快取存在狀態。§59 fallback 加版本守門：候選必須含相同主版本（Windows 10/11），不能跨版。prepare-and-reinstall.bat 開頭 log 印 Selected Windows version/ISO/image。
- 驗證：bash -n 通過；快取判斷 6 種組合（選擇 x 兩份快取有無）模擬全對，含本次事故組合（選 Win10、只有 Win11 快取 -> 下載）。未真機驗，重跑 Win10 即驗，log 應見 want_win10=true 且不命中 windows.iso。trans.sh 安裝時從 fork 抓；prepare bat 在 kit 裡，kit 需重建才有新 log（不影響修法本體）。

## §92 Win11 英文版選項（en-US IoT 直裝，2026-12-28）

- 阿達要求 Win11 多一個直接安裝英文版，裝完保持英文不轉中文，並問是否可直接下載 IoT 版。查證：ntriver 有 en-us_windows_11_iot_enterprise_ltsc_2024_x64_dvd_f6b14814.iso，PUT generate-link 實測 success，bytes 5,144,817,664、sha256 4f59662a96fc1da48c1b415d6c369d08af55ddd64e8f1c84e0166d9e50405d7a，與已知英文 IoT ISO 大小一致。直接裝 IoT 映像（Windows 11 IoT Enterprise LTSC 2024），first-boot EDITION 階段本來就判 Already IoTEnterpriseS 跳過轉版。
- GUI 新增第三選項 Windows 11 LTSC 2024 (English)，傳 WINVER=11EN；prepare bat 對應英文 IoT ISO/映像名，download-updates 仍以 WinVer 11 查更新。trans.sh 快取三版分開：Win10 windows10.iso、Win11 繁中 windows.iso、Win11 英文 windows11-en.iso（size+SHA-256 釘版），want_variant 守門不跨版命中（§91 教訓）；寫入新快取時刪其他版 ISO，DATA 15GB 只留一版。
- 英文不轉中文：unattend locale 由映像 Default Language 帶 en-US；first-boot-setup 以 system locale en-* 判英文版，LANG 跳過 zh-TW 語言包、FOD 跳過 zh-TW capabilities（NetFx3/SMB1 照跑）；first-boot-logon 英文版不設 zh-TW 清單/override/culture，地區台灣、時區 Taipei 照設。完成通知 §88 措辭共用。
- 驗證：三種選擇 x 快取存在組合模擬 15 組全對（不跨版命中）；BOM/CRLF/括號平衡；跨檔名稱（11EN、ISO 檔名、映像名、windows11-en.iso）一致。未真機驗：英文輪 log 應見 want_variant=win11en、[LANG] English install、EDITION Already IoTEnterpriseS、介面英文。

## §93 Win10 checkpoint 驗證/重試、空更新組擋 prepare、轉版金鑰分版（2026-12-29）

- 根因：2026-12-28 Win10 輪 UPD1 checkpoint KB5062554 wusa 回 3010、重開後 build 仍 19044.1288（未套上），UPD2/UPD3 跳過、EDITION 失敗，默默交出 EnterpriseS。隔天手動重裝同一 msu 約 1 小時後 UBR 7725、重開 7943，轉 IoT 成功——msu 本身沒問題，流程缺驗證/重試，wusa timeout 1800s 也可能太短。另查出 EDITION 轉版金鑰寫死 Win11 的 KBN8V，Win10 應為 QPM6N（Win11 金鑰在 Win10 回 0xC004E016）。
- 修法：first-boot 新增 UPD1V/UPD1V2 階段——checkpoint 重開後驗 UBR>=6093，沒上去重裝 checkpoint 一次再重開再驗，仍失敗寫 upd-failed.marker，DONE LINE 與完成對話框都明講「更新未套用、未轉 IoT」；wusa timeout 1800->7200s；完成通知 watcher 等待 6->12 小時。EDITION 金鑰依 build 分版（19044 用 QPM6N、其餘 KBN8V）。download-updates.ps1 Win10 更新組為空（下載失敗且無快取）改 exit 1，prepare 在破壞步驟前停下，不再印 ready。first-boot-logon：unlock-console CIM 註冊先設 Enabled、失敗 fallback schtasks onevent；Copy-UserInternationalSettingsToSystem 先查 cmdlet 存在（Win10 沒有）跳過不報 WARNING。
- 驗證：結構檢查（括號平衡/BOM/CRLF/ASCII）、三變體流程模擬。未真機驗，下一輪 Win10 log 應見 [UPD1V] Checkpoint verified 與 EDITION Converted to IoTEnterpriseS。download-updates.ps1 在 kit 裡，kit 需重包。

## §94 GUI 版面修正＋移除保留分區選項（2026-12-29）

- 根因：§92 新增的 Windows 11 LTSC 2024 (English) radio 在 y=148，OS 大小欄位在 y=152-156，兩者重疊把自訂大小輸入欄蓋住（阿達截圖實測）。
- 修法：OS 大小列下移到 y=180，預估版面 y=212；依阿達要求移除「保留最後一顆分區」勾選、說明文字與「整顆保留磁碟複製到 DATA」勾選（他從沒保留過），GUI 固定傳 N N 給 .bat 不觸發詢問，行為固定不保留。腳本端保留邏輯（prepare .bat %2/%3、build-data-partition -PreserveLast、backup-preserved-d）保留給手動 .bat 入口，未刪除。按鈕以下上移，視窗 660x560。
- 驗證：18 個控制項矩形重疊檢查全過（零重疊）；devil-pc PowerShell Parser PARSE_OK；PS2EXE 重編、sign-all 簽名 Valid，EXE 43,904 bytes，內含 Section 94 標記且無保留選項文字。未真機驗，下一輪開 GUI 目視確認 OS 大小欄位與三個版本選項不重疊、無保留選項。

## §95 download-updates BITS 停滯偵測＋curl fallback（2026-12-29）

- 根因：阿達實測 §94 kit，Win11 KB5143899 最新版 msu（4,769,295,620 bytes）BITS 下載 40 分鐘 0%，Get-BitsTransfer 顯示 JobState=TransientError、BytesTransferred=0（checkpoint KB5043080 那包正常）。舊 Invoke-BitsDownload 迴圈只處理 Error 狀態，TransientError 落入 default 無限印 0%，且無停滯/總時上限；BITS 失敗也直接報錯、不走 fallback。
- 修法：BITS 進入 TransientError/Error 立即取消並回失敗；BytesTransferred 120 秒無進展視為停滯取消；整體上限 7200 秒。上一輪殘留的 Error/TransientError job 不再 resume，直接移除走 fallback。BITS 失敗/不可用改走 Invoke-FallbackDownload：優先 System32\curl.exe（Win10 1803+/Win11 內建，-L --fail --retry 3、--speed-limit 1024 --speed-time 120 防停滯、--max-time 7200、-C - 續傳，續傳失敗刪 partial 重下一次），curl 不存在才 Invoke-WebRequest（TimeoutSec 7200）。下載後大小/hash 驗證不變。
- 驗證：純 ASCII、CRLF、無 BOM、大括號平衡；BITS 正常/TransientError/停滯/慢速有進展四路徑邏輯模擬正確。VM 無 pwsh，未做 PowerShell parse。未真機驗：重跑應見 checkpoint 命中快取、KB5143899 若 BITS 再 TransientError 會印 cancelling, will fall back 後改 curl 下載。download-updates.ps1 在 kit 裡，kit 需重包。

## §96 換版先清舊版快取＋下載前空間檢查（2026-12-29）

- 根因：阿達實測英文版輪，DATA 15GB 同時留 Win10 ISO+更新與 Win11 checkpoint，只剩 535MB，KB5143899 BITS TransientError「磁碟空間不足」卡 40 分鐘。§79 清其他版 .msu 是在新版下載成功之後才清，太晚；ISO 快取三版（windows.iso／windows10.iso／windows11-en.iso）prepare 階段也沒清。阿達拍板：換版本就要先清舊版快取（不保留分區、也不保留舊版快取）。
- 修法：download-updates.ps1 新增 -Variant（10／11／11EN，prepare .bat 傳入；Win11 繁中與英文共用更新組但 ISO 快取分開）。下載前先刪其他 variant 的 ISO 快取（含 .aria2 殘檔）與其他版 .msu（windows10.0／windows11.0 前綴分辨），逐檔 log 刪了什麼、共釋放多少；同版快取保留命中。DATA\fod 保留不刪：只有 NetFx3 CAB（約 71MB），檔名無版本資訊、分不出 variant。清理後檢查空間：估算本輪需要＝本版 ISO 快取缺失時全額（繁中 5,268,121,600／Win10 5,034,770,432／英文 5,144,817,664 bytes）＋更新組預留（Win11 5.6GB、Win10 2.0GB，扣已快取同版 .msu；同版已有 2 支視為齊全不預留，避免誤擋同版重跑）＋256MB 餘裕；不足就印出 free／need／short 數字直接失敗停下，不開始下載。
- 驗證：四情境模擬全對（Win10→11EN 刪兩版 ISO＋Win10 更新組、釋放約 12.1GB 後空間足；11繁中→Win10；11EN→11繁中只刪英文 ISO、更新組保留；同版重跑不刪、快取命中）；DATA 真被其他檔案塞滿時明確失敗。download-updates.ps1 純 ASCII、CRLF、無 BOM、括號平衡；VM 無 pwsh，未做 PowerShell parse。未真機驗：重跑英文版應見 [cache] Section 96 removing... 與 [space] DATA free... 兩段 log。kit 需重包（download-updates.ps1＋prepare .bat 在 kit 裡）。

## §97 PowerShell 捷徑與 GeoId 補到所有 profile（2026-12-30）

- 英文版真機輪驗通（2026-12-30 阿達貼回）：IoTEnterpriseS 直裝、26100.10253、en-US、Taipei Standard Time、D: MYDATA、MAS 與 close-rdp-3389.bat 皆 True、Settings 英文。§92／§94–§96 該輪一起驗掉。
- 尾巴一：Administrator 開始功能表點 PowerShell 報 cannot find `...\Windows PowerShell 5.1.lnk`（繁中輪也有此問題）。根因：Repair-PowerShellShortcut 只修 $env:APPDATA（登入的 user），Administrator profile 沒被碰到。修法：修當前 profile＋user、Administrator、Default（資料夾存在才做），缺就建、已存在不覆蓋，單一 profile 失敗只 log 不擋其他。
- 尾巴二：Administrator 查 Get-WinHomeLocation 回 GeoId 244。244 是 United States（英文 ISO 預設），台灣是 237。根因：GeoId 是 per-user 設定（HKCU\Control Panel\International\Geo\Nation，REG_SZ），Set-WinHomeLocation 只改當前 user，Administrator 沒被設到；繁中輪同樣受影響（只是沒在 Administrator 查過）。時區 Taipei 是 machine-wide、已正確不動。修法：新增 Set-GeoIdForOtherProfiles，把 Nation=237 寫進 user、Administrator、Default 的 profile hive（已載入走 HKEY_USERS\<SID>，未載入 reg load NTUSER.DAT 寫完 unload），寫後回讀驗證，失敗只 log。
- 驗證：first-boot-logon.ps1 保留 BOM＋CRLF、括號平衡；VM 無 pwsh，未做 PowerShell parse。未真機驗：下一輪 log 應見 PowerShell shortcut created/already exists for Administrator 與 Region set to Taiwan (GeoId 237...) for Administrator，Administrator 查 Get-WinHomeLocation 應回 237。first-boot 腳本安裝時從 fork 抓，不在 kit 內；kit 仍重包保持一致。

## §98 Win10 MBR 模式在 GPT 碟自動轉 MBR＋prepare bat 去 BOM（2026-12-30）

- 根因：阿達英文版結案後試 Win10 MBR（OS 120GB、223GB GPT 碟），prepare Step 1 被 §80 守門擋下（MBR 模式但系統碟 GPT），重灌未啟動。查證 trans.sh：有 REINSTALL-DATA 時走保留路徑、絕不 mklabel，所以就算 prepare 放行，bios 模式也只會在 GPT 表上建 OS/installer、碟維持 GPT，Legacy 開不了——守門擋下的問題是真的，但叫他手動先轉碟不合理（prepare 還在現行 Windows 上跑、DATA 要先建好下載）。
- 修法：build-data-partition.ps1 MBR+GPT 改放行並印說明，DATA 照常建在 GPT 碟尾 15GB 下載快取；布局 base 改依目標 BootMode（MBR=1MiB）而非現行表。trans.sh bios＋DATA 保留路徑新增 GPT 偵測：讀 DATA 精確 start/end sector，mklabel msdos 後依序建 OS、installer，再以 -a none 用精確 sector 重建 DATA 分區表項（不格式化、NTFS 與快取不動），重建後驗 blkid label 仍是 REINSTALL-DATA 才繼續。MBR 主分區數：安裝中 OS+installer+DATA=3，裝完 installer 刪掉建 MYDATA 仍 3，不超過 4。UEFI+MBR 維持拒絕（無反向轉換路徑）。>2TiB MBR 拒絕不變。
- 另 prepare-and-reinstall.bat 開頭 BOM 讓 @echo off 失效、整份腳本逐行 echo（§66 曾去 BOM，後來又被寫回）。去 BOM 後純 ASCII＋chcp 65001＋CRLF；kit 內三支 .bat 全查無 BOM（reinstall.bat 本來無 BOM、中文靠 cp437 設定，prepare GUI bat 純 ASCII）。
- 驗證：bash -n trans.sh 通過（sh -n 的既有 process substitution 報錯與 head 相同、非本次引入）；parted 輸出 awk 解析模擬（GPT 表、DATA sector 讀取）正確；三情境布局模擬（MBR on GPT／MBR on MBR／UEFI GPT，223GB、OS 120GB）installer 都放得進 DATA 前。VM 無 parted/pwsh，未做實碟轉換與 PowerShell parse。未真機驗：重跑 Win10 MBR，prepare 應印 MBR mode on a GPT disk 說明、trans log 應見 Converting GPT disk to MBR 與 conversion done；裝完韌體要切 Legacy/CSM 才開得了新 Win10。kit 需重包（build-data＋prepare bat 在 kit 內，trans.sh 安裝時從 fork 抓）。

## §99 全驅動備份＋自動安裝、DATA 20GB、修 DONE 誤報（2026-12-30）

- MBR 輪真機驗通（2026-12-30 阿達貼回）：Win10 IoTEnterpriseS 19044.7943、PartitionStyle MBR（GPT 碟自動轉 MBR、DATA 快取保留）、checkpoint UPD1V 重裝後驗證 19044.6093、EDITION Converted to IoTEnterpriseS。§80／§93／§98 該輪驗掉。DONE 卻誤報 WARNING update not applied、Edition: unknown。
- DONE 誤報根因：Get-EditionText 用 DISM /get-currentedition 輸出比對英文 "Current Edition :"，繁中 DISM 印本地化標籤、regex 對不到回 unknown，DONE 警告條件（marker 存在或 edition 不含 IoTEnterpriseS）被 unknown 觸發。修法：Edition 改讀 registry EditionID；UPD1V 驗證成功時清 upd-failed.marker（重試恢復不留假失敗）。
- 全驅動備份（阿達要求取代只備網卡）：prepare Step 2 的 backup-nic-driver.ps1 新增 Export-AllDrivers，DISM /online /export-driver 把全部第三方驅動匯出到 DATA\drivers\（先清舊備份），log 套件數與大小，失敗只警告不擋重灌；NIC zip 保留（trans.sh 安裝階段要用）。first-boot DRIVER 階段提前到 FOD 後、UPD 前（網卡先通），pnputil /add-driver DATA\drivers\*.inf /subdirs /install 批次安裝（DATA 以 label 找），log added/failed 數，跨版本失敗屬正常、不擋 DONE；之後照舊刷新 NIC zip。
- DATA 15GB 改 20GB（阿達拍板，驅動備份要空間）：build-data-partition（target start、-Size、stash 上限 19GB、stash 清單加 drivers）、prepare .bat 與 GUI 估算公式（15360->20480）、download-updates 註解。既有 15GB DATA 起點與新 target 差 5120MiB，觸發既有 rebuild 路徑：快取 stash 到 C:、刪 DATA、碟尾重建 20GB、還原快取，log 說明。
- 驗證：編碼/BOM/CRLF/括號平衡、跨檔 15GB 常數搜尋、三 variant 布局估算模擬。VM 無 pwsh，未做 PowerShell parse。未真機驗：下一輪 prepare 應見 [drivers] Exporting... 與套件數，first-boot log 應見 [DRIVER] pnputil exit... added/failed，DONE Edition 應印 IoTEnterpriseS 不再誤報。

§87 GUI 選取狀態修復（2026-12-30，阿達錄影實測）：先選版本、再選
位元後版本 radio 選取消失。根因：WinForms RadioButton 以父容器
分組，七顆 radio 全直接放在 form 上是同一組，選 x86/x64 就取消
版本選取。修法：版本與架構 radio 分別放進獨立 Panel 分組，選取
互不干擾；加「目前選擇」摘要列即時顯示版本／位元／MBR 或 UEFI／
OS 大小，任何切換都更新。驗證：24 控制項矩形零重疊、BOM＋CRLF、
括號平衡。未真機驗。

## §100 DATA rebuild 修復＋Win7 自動更新（2026-12-30，win7 分支）
- DATA rebuild 失敗根因：New-Partition 在碟尾 offset 用恰好 20GB，磁碟大小 floor 到 MiB 後可能超出實碟尾不到 1MiB，報 Not enough available capacity。改以實碟剩餘 bytes-1MiB 為上限。stash 前先清其他版本快取（Win7 清 cache\windows*.iso、windows10/11 .msu，§96 原則）、先算保留量 vs C: 可用空間不足明確報差額；失敗殘留 C:\prepare-data-stash 下次重跑自動還原進 DATA。主線同病一併修（main 分支）。
- Win7 自動更新（阿達批准）：prepare 下載官方微軟更新鏈到 DATA\win7\updates（KB3020369→KB3125574 便利彙總→KB3172605→KB4490628→KB4474419 v3 SHA-2→KB4536952 x64→KB4534310 2020-01 最後免費每月彙總），URL 全微軟主機、大小逐檔核對；first-boot 新增 UPDATE 階段逐支 wusa 安裝、每支重開續裝、失敗 log 不擋 DONE、DONE LINE 註明更新結果。2020-01 後 ESU 需付費金鑰未含；不用 Simplix 第三方包。Embedded 同鏈、不適用者 log 跳過。
- 未真機驗。

## §101 HEU_KMS_Activator 放 D 槽（Win7 only，2026-12-30）

- 阿達提供自己的 HEU_KMS_Activator.zip（4,656,471 bytes，內含 HEU_KMS_Activator_v65.0.2.exe），要求每次 Win7 重灌裝完自動移到 D 槽、不自動執行，比照 MAS（§89）；Win10/Win11 主線不用，不動 main。
- zip 只放進 win7 kit 的 tools\ 與 DATA\cache\，不推上 GitHub 公開 repo（fork 只推腳本邏輯）。prepare Step 4b 的 download-mas.ps1 順帶把 kit 內的 zip 複製到 DATA\cache\HEU_KMS_Activator.zip；找不到 zip 就 log 跳過、不擋流程。DATA rebuild stash 的 cache\ 整包保留、§100 清其他版本快取的 pattern（windows*.iso／windows10/11 .msu）不會刪到它。
- first-boot-win7 DONE 階段在 D: MYDATA 建好後、DATA 隱藏前，用 Shell.Application COM 解壓（Win7 無 Expand-Archive）到 D:\HEU_KMS_Activator\，驗 exe 存在；失敗 log 不擋 DONE，絕不自動執行。
- 未真機驗：下一輪 prepare 應見 [HEU] Cached...，first-boot log 應見 [HEU] Copy placed at D:\HEU_KMS_Activator。

## §102 DATA 被建到 98GB 修復（2026-12-30，win7 分支）

- 根因：build-data-partition 第三條建立路徑 target 用 OS+installer 起點並以 maximum size 建立，§100 漏修這條；rebuild 失敗刪掉 DATA 後重跑走這條，DATA 填滿剩餘空間（240GB 碟上 98.3GB）。
- 修法：所有路徑 DATA 固定碟尾 20GB，final create target 改碟尾起點、size 封頂 20GB；既有 DATA 加大小檢查，偏離就 rebuild（stash 快取保留，含 HEU zip、drivers、win7 更新），98GB 那台重跑自動重建回 20GB；relabel 路徑同驗起點+大小。
- 未真機驗。

## §103 DATA 建立容量失敗重試＋只動 OS 碟（2026-12-30）
- 同主線 §103：三條建立路徑統一 New-DataPartition，byte 精算留餘量、刷新後查 LargestFreeExtent 封頂、失敗重試一次；系統碟以 C: 為準 log 證據，其他碟不動。
- 未真機驗。

## §104 磁碟代號衝突：D: 被第二顆碟佔走（2026-12-30）
- 真機現況：兩顆 240GB MBR，Disk0（OS 碟）C 120GB＋E REINSTALL-DATA 20GB＋中間約 83GB 未配置；Disk1 整顆原本 E 代號，舊 D（MYDATA）被刪後自動遞補成 D。first-boot 建 MYDATA 要用 D:，會衝突或建錯。
- 修法：first-boot 建 MYDATA 前 Resolve-DriveLetterD——D: 若不是 OS 碟上的 MYDATA，把它移到下一個可用字母（E-Z，避開使用中含 DATA 當下代號），只改代號不動資料、log 明寫哪顆碟哪個分區 D->X；主線用 Set-Partition -NewDriveLetter，Win7 無 Storage module 用 diskpart remove/assign letter。MYDATA 建後驗證代號 D、標籤 MYDATA、在 OS 碟，失敗 log 警告。MAS/dControl/close-rdp/HEU 放置前加驗 D 標籤必須 MYDATA，防放錯碟。
- prepare build-data-partition 新增 Write-LetterMap：開始與每次刪分區後 log 全部代號對應碟/分區/標籤，代號遞補看得見。
- 未真機驗。

## §105 Win7 移除 MAS（2026-12-30）

- 阿達明訂 Win7 不需要 Microsoft-Activation-Script-chts.zip（主線 MAS 不動）。
- prepare Step 4b 改跑 cache-heu.ps1（原 download-mas.ps1 的 HEU 部分獨立出來）：不再下載 MAS；DATA\cache\ 既有 MAS zip 主動刪除。build-data §100 清其他版本快取 pattern 加 cache\Microsoft-Activation-Script-chts.zip，stash 不保留它；DATA 識別 marker 改 cache\HEU_KMS_Activator.zip。
- first-boot-win7 移除 Install-MasSpareCopy 與 DONE 階段呼叫，不再解壓 MAS 到 C:\Microsoft-Activation-Script-chts。HEU 保留（§101）。
- 未真機驗。

## §106 Win7 首輪失敗修復：回應檔不存在的設定（2026-12-30）

- 真機首輪（x86 Home Premium）：安裝中黑畫面、硬碟不動、ping 不到；重開後「安裝 Windows」錯誤對話框：無法處理自動安裝回應檔案 C:\Windows\Panther\...，某個元件或設定不存在；鍵鼠全動不了無法按確定。
- 根因：windows.xml 的 OOBE HideOEMRegistrationScreen 是 Windows 8 才有的設定，Win7 不存在（cloudbase windows-imaging-tools 範本明註 Vista/7/2008/2008R2 要註解掉）。逐項核對其餘設定：ProtectYourPC=3、HideWirelessSetupInOOBE、powercpl PreferredPlan、ErrorReportingCore DisableWER、SQMApi CEIPEnabled、TerminalServices-LocalSessionManager、Networking-MPSSVC-Svc、PnpCustomizationsNonWinPE、Deployment RunSynchronous、Shell-Setup AutoLogon（specialize 合法 pass）、UserAccounts、International-Core 皆 Win7 有效，保留。
- 修法（trans.sh 產生 autounattend 時，nt_ver=6.1）：刪 HideOEMRegistrationScreen 行；加 NetworkLocation=Work（Win7 有效）避免 OOBE 網路位置頁等輸入。Embedded 同為 6.1 同路徑。
- USB 鍵鼠：不塞第三方 xHCI 驅動（來源不可靠）；README 提醒插 USB 2.0/PS2，流程全程無人值守不需輸入。
- 自測：bash -n trans.sh 過；模擬 sed 後 XML well-formed、OOBE 段正確。未真機驗，阿達明天重裝驗證。

## §107 Win7 重跑前靜態審計四修（2026-12-30，win7 分支）

- 背景：§106 後、明天重跑前靜態審計（以 win7 head bac9bf4e 為底）再抓到四個必修洞，未修會在真機上以「卡住／帳號沒建／等人按」形式爆掉；本節只補靜態審計的洞，不宣稱修好就能跑通，全部未真機驗。
- 修一 first-boot-win7.ps1：Get-State（原 28 行）、Send-LineNotify（56 行）、DONE 更新結果（346 行）用 Get-Content -Raw，-Raw 是 PS3+，Win7 PS2.0 沒有——Get-State 丟錯、階段不前進、resume 排程開機重跑，TLS 無限重開機迴圈，LINE 讀設定同樣全滅。改 [System.IO.File]::ReadAllText 並加 try/catch（讀不到回 TLS／跳過 LINE／更新結果 unknown，不讓 DONE 死掉）。全檔再 grep PS3+ 用法（-Tail、IsNullOrWhiteSpace、[ordered]、-in/-notin、ConvertFrom-Json、Expand-Archive、Get-CimInstance、Storage/LocalAccounts cmdlet、Get-ChildItem -File/-Directory、::new()、class）：除註解提及外無殘留；-contains/-notcontains、Get-WmiObject、New-Object -ComObject、Start-Sleep -Seconds 皆 PS2 可用。
- 修二 create-user-account.ps1 在 Win7 整支失效：LocalAccounts 模組 cmdlet（Get/New/Set/Enable/Remove-LocalUser、Get/Add-LocalGroupMember）是 Win10/Server 2016+，另有 Get-Content -Raw（2 處）與 [string]::IsNullOrWhiteSpace（.NET 4.0，4 處）。查證此檔主線共用：win7 與 main 原本同一版（同 SHA 77de1862）。修法做版本判斷：Get-Command Get-LocalUser 找得到模組走原 LocalAccounts 路徑（主線行為不變），找不到（Win7）走 net.exe 等價路徑——net user <user> <密碼> /add /active:yes /expires:never 建 user、net localgroup Administrators <user> /add（1378 已是成員視為成功、事後重驗）、net user Administrator <密碼>＋/active:yes 啟用 Administrator、net user <root> /delete 刪 root，成員檢查解析 net localgroup 輸出、存在檢查用 net user 離開碼；每步失敗 throw、沿用原 try/catch 與「A+B 都驗過才刪 root」安全門。-Raw/IsNullOrWhiteSpace 改 ReadAllText/Test-IsNullOrWhiteSpace helper（全版本等價）；順修 $PSCommandPath（PS3+，PS2 為 $null、腳本不會自刪）改 $MyInvocation.MyCommand.Path。net.exe 路徑限制：不設 FullName/Description（純外觀）、密碼走 net.exe 參數（含雙引號的密碼可能失敗，LocalAccounts 路徑無此限）。
- 修三 windows.xml specialize Shell-Setup 缺 ComputerName：OOBE 電腦名稱頁可能等人按（USB3 鍵鼠在 Win7 沒反應，按不了）。加 <ComputerName>*</ComputerName>（隨機名稱，specialize 合法 pass，Win7/10/11 皆合法）。影響面：只改 win7 分支的 windows.xml，main 不動；查證兩分支 windows.xml 與 trans.sh 原本都沒有 ComputerName 處理，不會重複元素；trans.sh 在 username=Administrator 時刪 AutoLogon，ComputerName 保留。選改 windows.xml 而非 trans.sh 注入：錨點唯一、不用 sed 猜位置、同開機重跑不會重複加。
- 修四 trans.sh §106 NetworkLocation 插入不冪等：同開機重跑會重用 /tmp/autounattend.xml（已存在且 well-formed 就跳過下載），無守衛 sed 會插第二次 NetworkLocation。加 grep -q "<NetworkLocation>" 守衛；HideOEMRegistrationScreen 刪除本來就冪等。
- 次要修：HEU 解壓 CopyHere 是非同步，原碼立刻驗 exe 會競態誤報；改輪詢等 exe 出現且 staging 檔案大小連續兩次（各 2 秒）不變才驗證搬移，上限約 120 秒，逾時仍無 exe 才 throw（log 不擋 DONE 不變）。README-win7.md 更新：§100 更新鏈（原寫「不跑 Windows Update、只裝 KB3140245」已過時）、Home Premium 無 RDP 與「Administrator RDP、DONE 後 RDP user」矛盾改分版別寫明、補 HEU 放 D 槽（§101/§105）。
- push 目標：本節整包推 win7 分支；create-user-account.ps1 是共用檔，另備 win7-s107-main-push 同步推 main（同檔＋main 版 CHANGES 短條目，§105/§106 為 win7 only 不進 main），主線行為不變，推不推 main 由阿達點頭決定——不推的話兩分支此檔就此分岔，之後改此檔要記得兩邊。
- 自測：bash -n trans.sh 過；模擬 nt 6.1 sed 連跑兩次 NetworkLocation 只出現一次、HideOEMRegistrationScreen 已刪、XML well-formed、ComputerName 只出現一次且在 specialize；ps1 括號/brace 平衡、純 ASCII 無 BOM、CRLF；grep 確認 first-boot-win7 無 -Raw/IsNullOrWhiteSpace 等 PS3+ 殘留，create-user-account 的 LocalAccounts cmdlet 只剩模組存在路徑（wrapper 內）、-Raw/IsNullOrWhiteSpace/$PSCommandPath 無殘留。VM 無 pwsh，未做 PowerShell parse。未真機驗：PS2 實跑（ReadAllText、net.exe 建帳號/加群組/啟用 Administrator/刪 root、net localgroup 輸出解析）、ComputerName * 是否跳過 Win7 OOBE 電腦名稱頁、HEU 輪詢、§100 更新鏈與 §106 回應檔修復本身，明天重跑一起驗。

### 108. Win7 prepare host PS2.0 compatibility (2026-12-31)

- Evidence: on the user's rebuilt Win7 Home Premium x86, the GUI
  opened but disk info was unreadable and Start said
  prepare-win7.bat was missing next to it. Root cause: the whole
  prepare set assumed Win10/11 PowerShell 5.1 (automatic script
  path variables are PS3+, Storage cmdlets are Win8+).
- New tools/ps2-compat.ps1, dot-sourced by every prepare script,
  defines shims only when the real cmdlet is missing: Storage
  reads via WMI, writes via diskpart/format/label;
  Invoke-WebRequest/RestMethod via HttpWebRequest (TLS 1.2);
  Compress-Archive via Shell.Application; Get-NetAdapter /
  Get-PnpDevice / Get-CimInstance via WMI.
- GUI path via $MyInvocation.MyCommand.Path; setup-line-notify
  drops IsNullOrWhiteSpace/ConvertTo-Json/simplified Where-Object;
  get-iso-link drops Set-Content -NoNewline; Get-ChildItem
  -File/-Directory replaced; backup-nic-driver falls back to
  DriverStore copies where DISM/pnputil export is absent (Win7);
  prepare-win7.bat reads disk size via WMI.
- Known limit: Embedded lp.cab extraction still needs
  Mount-DiskImage (Win8+) or a pre-cached lp.cab on a Win7 host;
  it now fails with that exact message instead of a missing
  cmdlet error.
- Not yet verified on real Win7 hardware.

## Section 110: Win7 driver backup mapping + never block reinstall (2026-12-31)

- Real Win7 Home Premium x86: DATA built (F: 20479MiB), then
  [drivers] copied 0 packages and step [3/8] failed with "Cannot
  find PnP device for adapter: Intel(R) I210", stopping prepare.
- Root causes: (1) Win32_PnPEntity.PNPClass exists only on Win8+;
  the ps2-compat Get-PnpDevice shim filtered on it, so on Win7
  every device was dropped. Mapping now uses
  Win32_NetworkAdapter.PNPDeviceID with tolerant name matching
  (strip (R)/(TM)/punctuation, partial match) as fallback.
  (2) FileRepository folders hold original inf names, never
  oemXX.inf (that name lives only in Windows\Inf), so the Win7
  all-driver fallback copied 0 packages. It now enumerates
  Windows\Inf\oem*.inf and copies the FileRepository folder whose
  inf content digest matches (oem inf is a byte copy of the
  original); no match copies the inf alone with a warning. The
  NIC export fallback uses the same digest lookup.
- Driver backup is best-effort and never blocks: backup script
  failures log WARNING and exit 0, and prepare-win7.bat step 2
  warns and continues on error. Without the NIC zip, trans.sh
  falls back to Intel download, then GitHub nic-driver-latest.
- Not yet verified on real Win7 hardware.


### 111. Win7 網卡驅動硬門檻（2026-12-31）

- 阿達指出 GitHub nic-driver 備援是 Win11 用的、Win7 裝不裝得上未驗，遠端沒網路全毀。實查：nic-driver-latest 資產回 404（根本不存在），Win7 路徑移除此備援、不再計入。
- 硬門檻（prepare Step 2，推翻 §110 不擋原則、只限網卡）：備份 INF 含目前網卡硬體 ID（VEN/DEV）且有 .sys，或 Intel 官方 Win7 legacy 包（prowin32legacy 45,118,104／prowinx64legacy 51,490,824 bytes，2026-12-31 實測可達、INF 含 I210 DEV_1533）已下載驗大小存 DATA\intel-nic-win7-legacy.exe；兩者皆無 exit 1，prepare 停、系統不動。
- trans.sh Win7 順序：DATA 驗證備份 zip → DATA Intel legacy 包 → Intel 下載；GitHub 備援只留非 Win7。
- 未真機驗。
