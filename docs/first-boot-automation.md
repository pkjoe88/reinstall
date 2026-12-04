# 首次開機自動化：語言、FoD、更新、驅動匯出

下次重灌後，裝完不用再手動跑語言、FoD、更新、驅動備份。
首次開機時全部自動跑完（約 30–60 分鐘，看網速），中間會自己重開
兩次，跑完就停，不會再跑。

## 跑什麼（按順序）

| 階段 | 做什麼 | 需要什麼 |
|------|--------|----------|
| LANG | `Install-Language zh-TW`（Windows Update 下載），再設系統地區 | 連網 |
| FOD | 裝 6 個繁中語言功能＋2 個選用功能（線上 DISM）：語言功能 Basic、Fonts.Hant、OCR、Handwriting、TextToSpeech、Speech；選用功能 .NET Framework 3.5（NetFx3）、SMB 1.0/CIFS（SMB1Protocol） | 連網 |
| UPD1 | 裝 KB5043080（DATA 槽預放的 .msu），裝好重開機 | DATA 槽有 .msu |
| UPD2 | 裝 KB5132061（DATA 槽預放的 .msu），裝好重開機 | DATA 槽有 .msu |
| DRIVER | 跑 `tools/backup-nic-driver.ps1`，把正在用的網卡驅動匯出存進 DATA 槽 | DATA 槽 |
| DONE | 刪掉排程工作，把 log 複一份到 DATA 槽 | — |

顯示語言是跟著使用者的，SYSTEM 身分改不到登入的使用者。所以
顯示語言設定是另外一個步驟：首次登入時由 RunOnce 跑
`tools/first-boot-logon.ps1`（登入的使用者身分），設好語言清單與
地區；下次登入（或重開）就生效。語言包還沒裝好時，它會自己重掛
RunOnce、下次登入再試（最多 5 次）。
開始功能表 5 項開關也是 HKCU 設定，同樣由
`tools/first-boot-logon.ps1` 在首次登入時寫（語言檢查之前就先跑，
失敗只寫 log、不會卡住）。
工作列（搜尋僅圖示、工作檢視關、Widgets 關、靠左）與通知（通知
關、請勿打擾開、自動播放通知關）也是 HKCU 設定，同一個腳本在
開始功能表設定之後一起寫；Windows PowerShell 5.1 的開始功能表
捷徑（root 帳號缺了它）也在同一步用 WScript.Shell 重建，已存在
就跳過。

## 怎麼掛進去的

- `trans.sh` 的 `modify_windows()`（第 9 步）從 fork 下載四個檔到
  C: 根目錄：`windows-first-boot.bat`、`first-boot-setup.ps1`、
  `first-boot-logon.ps1`、`backup-nic-driver.ps1`，並把
  `windows-first-boot.bat` 加進首次開機執行的 bat 清單（跑在
  `windows-custom-setup.bat` 之後，所以 Defender／UAC／OneDrive
  調整先跑，語言／FoD／更新後跑）。
- 首次開機（SetupComplete 或開機群組原則，SYSTEM 身分）跑
  `windows-first-boot.bat` → 執行 `first-boot-setup.ps1`。
- `windows-custom-setup.bat`（同樣在首次開機、SYSTEM 身分跑，在
  `windows-first-boot.bat` 之前）除了 WinNTSetup 調整外，也會把
  桌面圖示 5 項全顯示（寫進 Default profile，新帳號首次登入即
  繼承）與關閉 Windows Defender 防火牆（三個設定檔全關，阿達
  2026-12-02 指定；只關防火牆，不關 Defender 防毒）。
- `windows-custom-setup.bat` 開頭還會建立 RDP 帳號（阿達
  2026-12-03 指定：個人用帳號，RDP／日常用；stage-1 問到的
  RDP Username，預設 `user`，可自訂——見 CHANGES.md 第 26 節）。
  呼叫 `tools/create-user-account.ps1`，帳號名稱從
  `C:\create-user-account.conf` 讀（trans.sh 第 8 步寫進去的
  `SSH_USERNAME`／`RDP_USERNAME`；沒有這個檔案就預設 `user`／
  `root`）。密碼依序從三個來源讀：Winlogon `DefaultPassword`
  （setup 處理 AutoLogon 時寫的明文密碼，主要來源）、
  `C:\create-user-account.pw`（trans.sh 第 8 步寫的 base64，
  跟應答檔裡同一個值；SSH 帳號是 Administrator、沒有
  DefaultPassword 時用）、最後才是
  `C:\Windows\Panther\Unattend.xml`（備援——setup 會在每個
  pass 結束時把快取在 Panther 的密碼 `<Value>` 清掉，2026-12-03
  真機首驗就是因為只靠 Panther 才讀不到密碼；見 CHANGES.md
  第 28 節）。base64 解開是 UTF-16LE，先試
  `AdministratorPassword` 後綴、再試 `Password` 後綴、都沒有就
  整段當密碼用；讀完 `.pw` 檔立刻刪掉。用同一個密碼
  建 RDP 帳號並加進 Administrators 群組。建好之後把 Winlogon
  自動登入改成 RDP 帳號（`DefaultUserName`＝RDP 帳號名，
  `DefaultPassword` 不動、`AutoAdminLogon`＝1，寫完讀回驗證），
  再把 SSH 帳號刪掉——SSH 帳號只在重灌時需要（Alpine 重開機），
  Windows 建成之後 SSH 就沒用了；最後只剩 RDP 帳號＋Administrator
  兩個帳號。刪之前先驗過 RDP 帳號在 Administrators 群組裡、自動
  登入已改成 RDP 帳號，任一項不通過就不刪（寧可多一個帳號，也不
  要鎖住自己）。兩個名字相同時只留一個帳號、不刪；SSH 帳號是內建
  Administrator 時也不刪。帳號已存在就跳過不重建；失敗只寫 log、
  不擋後面流程。密碼不寫 log、不印螢幕。
- `first-boot-setup.ps1` 是狀態機：進度寫在
  `C:\first-boot-automation\state.txt`（`階段|次數`），重開後由
  排程工作 `FirstBootAutomation`（SYSTEM，開機觸發）接著跑；每
  階段最多試 3 次，超過就跳過。更新裝好要重開時（DISM 回 3010
  或 1641）會先把下一階段寫進 state.txt 再自動重開（60 秒後），
  重開後接著跑下一階段；同一階段最多重開 2 次，超過就寫 log 警
  告、不重開、直接往下跑，不會無限迴圈。KB5043080（UPD1）失敗
  （例如 exit 552）是預期的，不會觸發重開。同時間只跑一份
  （mutex），跑完刪掉排程工作。

## 下次重灌前準備（checklist）

1. **建好 DATA 槽**：重灌時 `trans.sh` 會自己在碟尾建（見
   `docs/data-partition.md`）；想先建好也可以在舊 Windows 用磁碟
   管理縮 C: 建一顆，label 取 `REINSTALL-DATA`。
2. **放兩個 .msu 到 DATA 槽的 `updates\` 資料夾**（放一次就好，
   重灌不會清掉；以後有新的累積更新就換新檔）：
   - `windows11.0-kb5043080-x64_953449672073f8fb99badb4cc6d5d7849b9c83e8.msu`
     （533,761,740 bytes）
     SHA-256：`819632610a101af11c72907fb13ff05b5fb4222c0e263ee9a03bcc1d1d5f26a4`
   - `windows11.0-kb5132061-x64_aedc878e9e078df2ec7e2cfb98dd5b21831cdbcc.msu`
     （4,730,812,571 bytes）
     SHA-256：`8966a4ea203519c0e082dc1193580b723ec86e21bd72009ac9781e8014ae798b`
   - 檔名只要符合 `windows11.0-kb5043080-x64_*.msu`／
     `windows11.0-kb5132061-x64_*.msu` 就認得（後面那串雜湊不一樣
     也沒關係）；裝之前一定先驗 SHA-256，對不上就跳過並寫 log。
   - 2026-12-02 實機驗證：KB5132061 的 Catalog .msu 可以直接裝在
     26100.1742 上，不需要先裝 KB5043080（checkpoint）。所以
     KB5043080 是可選的：有放就先裝（UPD1），沒放就跳過 UPD1、
     直接裝 KB5132061（UPD2）；KB5132061 是必要的。
   - 自動下載：DATA 槽建好後，在目標機用系統管理員身分跑
     `tools/download-updates.ps1`（從 fork 的 GitHub raw 下載），
     它會用 BITS 把兩個 .msu 抓到 `updates\` 並驗 SHA-256；已
     經在的檔（SHA 對得上）就跳過不重抓。
3. **跑一次驅動備份**（舊 Windows 還活著時，有 DATA 就存 DATA，
   見 `docs/driver-backup.md`）。不跑也沒關係：首次開機最後一步
   會自己匯出一次。
4. 跑 `reinstall.bat`（`--os-size-gb` 照舊）。

## 首次開機會看到什麼

- 機器在首次登入前就開始跑（語言下載＋FoD 約 10–20 分鐘），然後
  為了更新自己重開兩次。**請等它重開完、跑完再登入**；中途登入
  也沒關係，但更新那次重開會把你登出。
- 第一次看到的桌面可能是英文的：登入時 RunOnce 會把顯示語言設
  成繁中，**登出再登入一次（或重開）就是繁中桌面**。
- 第一次登入的桌面就有 5 個圖示（本機、RDP 帳號的使用者文件、網路、
  資源回收筒、控制台）；防火牆已關（控制台 → Windows Defender
  防火牆 → 自訂設定可驗，或跑 `netsh advfirewall show allprofiles state`）。
- 登入畫面只有 RDP 帳號（自動登入，不用選；預設叫 `user`，stage-1
  可自訂）與 Administrator 可選，SSH 帳號（預設 `root`）已經在首次
  開機刪掉了；RDP 帳號的密碼跟安裝時 SSH 帳號的密碼相同。用 RDP
  帳號登入就是繁中桌面（首次登入 RunOnce 會設顯示語言），桌面同樣
  有 5 個圖示（新帳號首次登入繼承 Default profile）。
- 第一次登入時 `first-boot-logon.ps1` 也會把開始功能表 5 項都關掉
  （最近新增的應用程式、建議的檔案／最近使用的檔案／捷徑清單項目、
  提示／捷徑／新應用程式建議、常用應用程式、帳戶相關通知），設定 →
  個人化 → 開始可驗。
- 第一次登入時同一個腳本也會把工作列設成搜尋僅圖示、工作檢視關、
  Widgets 關、靠左；通知設成總開關關、請勿打擾開、自動播放通知關；
  開始功能表的 Windows PowerShell 5.1 捷徑也會重建（點了能打開）。
  設定 → 個人化 → 工作列、設定 → 系統 → 通知可驗。
- 全部跑完約 30–60 分鐘（看網速與機器速度）。跑完不會再重開。

## 進度條

- 登入時桌面會跳出「首次開機自動化」視窗：顯示目前階段（中文，
  例如「安裝更新 KB5132061 (4/6)」）、進度條與最後幾行 log，
  每 2 秒更新一次。
- 兩次自動重開後，下次登入時視窗會再出現（RunOnce 機制）。狀態
  變成 DONE 時顯示 100%＋「完成」，約 5 秒後自動關掉。
- 手動關掉視窗也沒關係，下次登入會再出現。狀態檔還沒出現時顯示
  「準備中...」。
- 進度條自己的 log：`%TEMP%\first-boot-progress.log`（登入的使用
  者自己的 Temp）。
- 原理：自動化本身以 SYSTEM 跑（session 0），無法在使用者桌面
  顯示視窗，所以進度條是另外一支腳本（`tools/first-boot-progress.ps1`），
  由 RunOnce 在登入時以使用者的身分啟動，只讀狀態檔與 log，不動
  自動化本身。

## 沒放 .msu／沒網路／某階段失敗時

- **沒放 .msu**：兩個都沒放時更新階段跳過、寫 log 警告，語言、
  FoD、驅動照跑，不會讓首次開機失敗。只缺 KB5043080 時跳過
  UPD1、直接裝 KB5132061（2026-12-02 實機驗證可直接裝）。之
  後手動跑 `install-updates.bat` 補更新即可。
- **.msu 的 SHA 對不上**：當作沒放，跳過並寫 log。
- **沒網路**：語言與 FoD 階段各重試 2 次（每次限時 10／5 分鐘），
  還是不行就跳過並寫 log；更新（本機 .msu）與驅動匯出不受影響，
  照常跑。之後手動跑 `set-language-zh-tw.ps1` 與
  `install-lang-features.bat` 補。
- **任何一階段失敗**：只寫 log、繼續下一階段，絕不會卡住桌面。
  失敗的階段以後手動補跑對應的腳本即可（上面三支都還在）。
- **FoD 的 NetFx3／SMB1Protocol 失敗**：只寫 log、繼續往下跑，不會
  卡住。NetFx3 要從 Windows Update 下載檔案，沒網路或下載失敗都會
  跳過，之後手動跑 `DISM /Online /Enable-Feature /FeatureName:NetFx3
  /All` 補；SMB 1.0 失敗時手動跑 `DISM /Online /Enable-Feature
  /FeatureName:SMB1Protocol /All` 補。任一回 3010 時 FOD 會觸發自動
  重開（§17 機制），重開後接著跑下一階段。

## Log 在哪

- 主 log：`C:\first-boot-automation\first-boot.log`（跑完會再複一份
  到 `X:\first-boot-automation\first-boot.log`，X: 是 DATA 槽）。
- 進度：`C:\first-boot-automation\state.txt`（最後應停在
  `DONE|0`；卡在哪一階段、重試幾次都看得到）。
- 登入那步的 log：`%TEMP%\first-boot-logon.log`（登入的使用者
  自己的 Temp）。
- 建 RDP 帳號、改自動登入、刪 SSH 帳號的 log：
  `C:\first-boot-automation\create-user-account.log`（失敗原因、
  已存在跳過、自動登入改了沒、SSH 帳號刪了沒都寫在這裡；密碼不會
  出現在 log 裡）。帳號名稱的設定檔在 `C:\create-user-account.conf`
  （trans.sh 第 8 步寫的，帳號名稱而已、沒有密碼）。
- 看 log 最後幾行就知道哪個階段跳過／失敗，照上面的手動補跑即可。

## 測試狀況

- `bash -n` 通過（trans.sh）；.ps1／.bat 靜態檢查通過（純 ASCII、
  CRLF、括號平衡）。
- 狀態機邏輯以模擬跑過 13 項檢查：正常流程（2 次重開）、沒 .msu
  （0 次重開）、沒網路（語言／FoD 跳過、更新照跑）、KB1 缺檔、
  KB2 失敗（各 1 次重開）、某階段連續失敗 3 次跳過、DONE 後重跑
  直接退出。
- 2026-12-02 實機發現 UPD2 的 DISM 回 3010 卻沒重開（只寫 log
  繼續跑到 DONE，更新沒生效），已修：3010／1641 現在會觸發自動
  重開。狀態機邏輯以模擬驗過：UPD2 3010 重開 1 次接 DRIVER、
  UPD1 552 不重開、UPD2 回 0 照樣重開、同一階段重開上限 2 次、
  狀態寫不進去卡住時重開 2 次後不重開直接往下（不會無限迴圈）。
- 2026-12-02 FOD 階段加裝 NetFx3（.NET Framework 3.5）與 SMB1Protocol
  （SMB 1.0/CIFS）：跟 6 個語言功能同一個 DISM 機制，失敗只寫 log 跳
  過、不卡住；NetFx3 要從 Windows Update 下載，沒網路或下載失敗會跳
  過；FOD 回 3010／1641 時觸發自動重開（§17 機制）。邏輯以模擬驗過。
- 2026-12-02 首次登入加工作列（搜尋僅圖示、工作檢視關、Widgets 關、
  靠左）與通知（通知關、請勿打擾開、自動播放通知關）設定，以及
  PowerShell 5.1 捷徑重建：跟開始功能表同一個 HKCU 機制，每個值都
  對兩個以上獨立來源核對過登錄鍵與值；.ps1 靜態檢查通過（純 ASCII、
  CRLF、括號平衡、三個函數都有定義且有呼叫）。實際生效要等下次真
  機重灌驗。
- 沒測到：VM 上沒有真 Windows 首次開機環境，排程工作、RunOnce、
  Install-Language、DISM、重開接續都沒在真機跑過。**完整實測是
  下次重灌。**
