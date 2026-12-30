# 一鍵備妥＋重灌：執行一個檔案就完成備份、建 DATA、放 .msu 再跑 reinstall.bat

## 這是什麼

`tools/prepare-and-reinstall.bat` 是總指揮。在目標機上以系統管理員身分
執行它，就依序自動做完重灌前的全部準備，再自動執行 `reinstall.bat`。
不用再分好幾步手動跑備份、建 DATA、下載 .msu、貼 ISO 連結。

## 用法

在目標機（舊 Windows 還活著時）用系統管理員身分執行：

```bat
tools\prepare-and-reinstall.bat
```

執行前要先有 fork 的檔案：`tools\` 底下要有 `prepare-and-reinstall.bat`、
`build-data-partition.ps1`、`backup-preserved-d.ps1`、
`backup-nic-driver.ps1`、`download-updates.ps1`、`download-fod.ps1`、
`get-iso-link.ps1`，上一層要有 `reinstall.bat`。總指揮一開始會檢查，
缺檔案就直接停下來報錯。

執行時會先印出系統碟大小（GB 約數），再問 OS 大小（GB，預設 140、
最小 40），按 Enter 就用預設值，或輸入一個數字。輸入後會再印出預估
的 DATA 大小（以 DATA 起點公式估算）；OS 大到 DATA 沒空間時直接退回
重問。這個值一路用到底：建 DATA 的起點計算、傳給 `reinstall.bat` 的
`--os-size-gb`。接著會問要不要保留最後一顆分區
（預設不保留；選保留時建 DATA 用 `-PreserveLast` 模式，見下節）。

## GUI 版

不想在命令視窗一問一答時，雙擊 `tools\prepare-and-reinstall-gui.exe`
（已簽名，會跳 UAC 要求系統管理員身分；EXE 是
`prepare-and-reinstall-gui.ps1` 用 PS2EXE 編出來的，原始碼在 fork 上，
啟動器 `prepare-and-reinstall-gui.bat` 留著當備援）。視窗上顯示系統碟大小、最後一顆分區、未配置
空間；OS 大小用數字框選（邊選邊算出預估 DATA 大小，跟 §29 同一個公式）；
保留分區用勾選的（勾了才出現「整顆保留磁碟一起複製」的選項）。按
「開始備妥＋重灌」後，GUI 把選好的值當參數傳給
`prepare-and-reinstall.bat`（`OS 大小 保留 Y/N 整碟 Y/N`），.bat 就
跳過提問直接跑，流程跟命令列版完全相同。

GUI 本身不跑流程：實際執行在一個另外開的黑色命令視窗裡，stage-1 問
root 密碼時在那邊輸入，詳細輸出也在那邊；GUI 視窗只顯示
`prepare-and-reinstall.log` 的步驟摘要。黑色視窗跑完不會自己關
（2026-12-11 真機跑時它自己關掉，stage-1 印的 WEB log 網址、SSH
資訊和重開指令跟著消失）：完成後 GUI 狀態列會明示先把黑色視窗裡的
WEB 網址記下來、再手動重開機（`shutdown /r /t 0`），stage-1 不會
自己重開。失敗時狀態列會明示不要重開機。不是管理員身分時，GUI 會問要
不要以系統管理員身分重新啟動。

命令列版也可以直接帶參數，不經 GUI：`prepare-and-reinstall.bat 150 N`
（OS 150GB、不保留；第三個參數只在保留模式用）。參數不合法時改回提問，
不會卡在無限重問。

## 流程（六步，失敗就停）

總指揮依序做六步，每一步都顯示進度、寫 log（同目錄的
`prepare-and-reinstall.log`）。任何一步失敗就停下來報錯，絕不跑
`reinstall.bat`，特別是備份或下載失敗時不會去重灌。

| 步驟 | 做什麼 | 失敗時 |
|---|---|---|
| 1. 建 DATA | `tools/build-data-partition.ps1`：確保 REINSTALL-DATA 分區存在且是最後一顆分區（見下節） | 停下來，報錯說明原因，不繼續 |
| 1b. 備份保留分區（preserve 模式才有） | `tools/backup-preserved-d.ps1`：把保留分區上的 kit（或整顆保留磁碟，問過使用者才做）複製進 DATA 槽的 `preserved-D\`，比對檔案數與總大小驗證 | 停下來，不繼續 |
| 2. 備份驅動 | `tools/backup-nic-driver.ps1`：把使用中的網卡驅動匯出成 `intel-nic-driver.zip` 存進 DATA 槽，並用 DISM 把全部第三方驅動匯出到 DATA `drivers\`（§99，失敗只警告不擋）；first-boot 在 FOD 後用 pnputil 批次裝回 | 停下來，不繼續 |
| 3. 下載 .msu | `tools/download-updates.ps1`：把 KB5132061 下載並驗 SHA，放進 DATA 槽的 `updates\`。已有正確 SHA 的檔案就跳過不重抓 | 停下來，不繼續 |
| 4. 下載 FoD CAB | `tools/download-fod.ps1`：把 zh-TW 語言包與語言功能 CAB 快取進 DATA 槽的 `fod\`，first-boot 離線安裝。快取齊全就跳過；第一次要下載微軟官方語言和可選功能 ISO（約 6.25GB，驗 SHA 後只抽需要的 CAB、刪 ISO） | 停下來，不繼續 |
| 4b. 快取 MAS 備用副本 | `tools/download-mas.ps1`：把 Microsoft-Activation-Script-chts（繁中 MAS）repo zip 下載進 DATA 槽的 `cache\`。安裝完成後 first-boot 在 DONE 階段解壓到 `D:\Microsoft-Activation-Script-chts\`。不能在 prepare 時直接下到 D:，因為重灌時 trans.sh 會刪掉 DATA 以外所有分區，prepare 時的 D: 活不過重灌，只有 DATA 裡的檔案活得下來 | 不停下來：失敗只印 WARNING 繼續（備用工具不是必要步驟）；有舊快取就用舊的，沒有就安裝後 D: 上沒有這份副本 |
| 5. 現生 ISO 連結 | `tools/get-iso-link.ps1`：呼叫 ntriver API 拿一個新的 tempdelivery 直連 | 停下來，不繼續 |
| 6. 跑 reinstall.bat | `reinstall.bat windows --iso "<現生連結>" --image-name "Windows 11 Enterprise LTSC 2024" --os-size-gb <GB>` | reinstall.bat 自己的報錯流程 |

跑 `reinstall.bat` 之前會先印出摘要、等 10 秒（按任意鍵立刻開始，
Ctrl+C 中止），因為下一步會清盤重灌。`reinstall.bat` 仍會在 stage-1
問 root 帳號密碼（總指揮不代填、不寫死密碼），問完印出 WEB log
網址、SSH 資訊和重開指令就結束，不會自己重開機：先把網址記下來，
再手動重開機（`shutdown /r /t 0`）才進安裝環境。

## 執行順序：為什麼先建 DATA

使用者口頭說的順序是備份、建 DATA、放 .msu，但總指揮實際是先建 DATA、
再備份、再下載 .msu。原因是備份腳本只有在 DATA 已存在時才把 zip 存進
DATA，否則會走 GitHub 上傳（要 gh 登入，新機器上沒有）。所以要先有
DATA，備份才落得進 DATA。這不是照抄口頭順序，而是讓流程在全新機器上
真的跑得通的唯一順序。

## 建 DATA 的邏輯與限制

`tools/build-data-partition.ps1` 先找系統碟（C: 所在的磁碟），算出 DATA
起點：EFI／MSR 底座（GPT 是 1041 MiB，MBR 是 1 MiB），加上 OS 大小，
加上 installer 估計 5300 MiB（ISO 約 4907 MiB 加 200 MiB 再加餘裕；
trans.sh 在安裝環境會用實際 ISO 大小再算一次，這裡的估計只要夠大）。

- DATA 已存在且是最後一顆分區、起點夠後面（OS＋installer 放得下）：
  直接沿用，不重建。
- DATA 不存在：找系統碟上最後一顆分區（要有磁碟代號），分三種情形。
  最後一顆分區的起點已在 DATA 起點之後（例如空的 D: 在碟尾）時，
  不縮它、直接把它改標籤成 REINSTALL-DATA（不動檔案；2026-12-02
  就是手動把整顆 D: 改標籤的做法）；它有資料時停下來請使用者決定
  （刪掉它，或手動改標籤）。最後一顆分區橫跨 DATA 起點時先看它空不空：
  空的（已用 <= 100 MiB）就直接刪掉它、不要縮成沒用的小 stub，再從
  DATA 起點建 DATA（2026-12-03 修正：之前是縮小，空的 D: 被縮到只剩
  5.88GB 留在旁邊）；有資料的才縮小它，讓它結束在 DATA 起點（要留
  得下已用資料加 1 GB 餘裕），再從 DATA 起點建一顆 NTFS 分區到碟尾、
  label REINSTALL-DATA、配磁碟代號。
  最後一顆分區已結束在 DATA 起點之前時，直接用後面的未配置空間
  建 DATA。建好後驗證 label、NTFS、磁碟代號、是最後一顆分區。

### 保留模式（`-PreserveLast`）

總指揮問 OS 大小之後會再問要不要保留最後一顆分區（預設不保留）。
選保留時，`build-data-partition.ps1` 會加 `-PreserveLast`：絕不縮小、
不刪除、不改標籤最後一顆分區，只在它之後的未配置空間建 DATA，
而且要至少 5 GB 才建（KB5132061 一個檔就要 4,512 MiB，1 GB 的 DATA
後面下載 .msu 一定失敗，不如一開始就擋下來）。空間不夠就直接停下來
報數字（磁碟大小、保留分區起點／結尾、DATA 起點要求、缺口）與選項，
不硬做。

**保留分區本身活不過重灌。** trans.sh 在安裝時會刪掉系統碟上 DATA
以外所有分區，所以就算建 DATA 時一動都沒動它，重灌後它還是不在。
能活過重灌的只有放進 DATA 的檔案：總指揮在建好 DATA 之後、跑
reinstall.bat 之前，會把保留分區上的 kit 複製進 `DATA:\preserved-D\`
（比對檔案數與總大小驗證，失敗就停）；整顆保留磁碟要不要一起複製
會再問一次（預設不複製，因為可能很大）。重灌後從 DATA 把檔案取回。

幾何上放不放得下，跟 OS 大小無關、跟「保留分區到不到碟尾」有關：
保留分區直達碟尾（後面 0 MiB）時，再小的 OS 也建不出 DATA（這台
240GB 碟、OS 150GB、D: 73GB 就是這個情況：缺 6.9GB 才放得下 1GB
的 DATA、缺 10.9GB 才放得下 5GB 的 DATA）。保留分區之後有未配置
空間、且夠 5GB 時才建得起來。

以下情況明確停下來報錯、絕不硬做：

- DATA 在別顆磁碟（重灌只保留系統碟上的 DATA）。
- DATA 不是最後一顆分區（重灌時 trans.sh 會拒絕這種磁碟）。
- DATA 起點太前面，OS＋installer 放不下（改小 OS 大小，或刪掉 DATA
  讓腳本重建）。
- 磁碟太小，OS＋installer＋DATA（最少 1 GB）放不下。
- 最後一顆分區沒有磁碟代號（系統或還原分區）：腳本不刪系統分區，
  請手動處理。
- 最後一顆分區在 DATA 區內卻有資料：請先刪掉它（資料不要了），或
  手動把它改標籤成 REINSTALL-DATA（磁碟管理，或 `Set-Volume
  -DriveLetter D -NewFileSystemLabel REINSTALL-DATA`），再重跑。
- 最後一顆分區縮不動（可用空間不夠，或有不可移動檔案擋住）：請先清
  出空間，或停用休眠／分頁檔再試，或用磁碟管理手動建 DATA。
- 保留模式下保留分區之後的未配置空間不夠 5 GB：請縮小或刪掉保留分區、
  改小 OS 大小、或把保留分區改標籤成 REINSTALL-DATA（見上節）。

這個腳本絕不刪除有資料的分區（空的才刪，縮小也只縮有資料的），絕不碰 EFI、MSR、還原分區。

## ISO 連結怎麼現生

`tools/get-iso-link.ps1` 呼叫 ntriver API：

```text
PUT https://ntriver.org/api/drive/generate-link?filename=zh-tw_windows_11_enterprise_ltsc_2024_x64_dvd_6287d84d.iso
```

回傳的 JSON 裡有 `"url"`，就是 tempdelivery 直連。連結有效約 6 小時、
可能綁定這台機器的 IP，所以一定要在目標機上現生、重灌前才生，不能拿
舊連結或別台機器的連結。舊連結過期會讓 trans.sh 誤刪已抓好的 ISO
（2026-12-02 早上發生過）。連結會先做 HEAD 檢查（大小要像一片 ISO，
太小就拒用）；HEAD 被擋時只警告、不擋路，因為安裝環境還會再驗 ISO
大小與 SHA。

## 注意事項

- 執行前先關 Defender 即時保護（`reinstall.bat` 開頭用 certutil 下載
  geoip，會被即時保護擋）。總指揮不會關 Defender，只會在找不到
  geoip 時提醒一次；如果 `reinstall.bat` 的 geoip 下載失敗，關掉即時
  保護再重跑總指揮。
- §14 之後重開機前不用拔 USB 碟：GRUB 內嵌 search 設定，不靠寫死的
  prefix 找 grub.cfg，USB 插著也不會掉進 `grub>`。2026-12-11 這次
  重灌就是留著 USB 驗證（見 CHANGES.md §14 的 fix #7 說明）。
- 總指揮跑完不會自己重開機：stage-1 印的 WEB log 網址後面是隨機
  路徑，沒記下來就找不回來。先抄網址，再手動重開機。重開後進安裝
  環境，WinPE 約 10–20 分鐘沒有遠端畫面，不要強制斷電；安裝進度
  可以開 WEB 網址看 log，或 SSH 進 Alpine（帳號 root，密碼是
  stage-1 設的那組），進 WinPE 後兩者都會斷。
- 語言包與語言功能改離線安裝：prepare 階段先把 CAB 快取進
  `DATA:\fod\`（第一次下載 ISO 約 6.25GB，之後重灌直接用快取），
  first-boot 的 LANG／FOD 階段用 DISM 離線裝（`/Source`＋
  `/LimitAccess`），快取不在或離線失敗才退回線上
  `Install-Language`。2026-12-11 真機跑時線上安裝逾時 600 秒、
  介面維持英文，就是改離線的原因。
- KB5043080 不再下載：2026-12-02 實機驗證 KB5132061 可直接裝在
  26100.1742 上，不需要先裝 KB5043080。`tools/download-updates.ps1`
  已改成只下載 KB5132061。
- 保留模式只保檔案、不保分區：trans.sh 在重灌時一定會刪掉保留分區，
  它的檔案已備份在 `DATA:\preserved-D\`，重灌後從 DATA 取回。

## 測試狀況

- `.bat` 維持 UTF-8 with BOM＋CRLF、執行命令純 ASCII、沒有 `::` 註解、
  沒有 IF／FOR 區塊內的 echo 裸括號（2026-12-01 v8 的教訓，逐行檢查過）。
- `.ps1` 維持純 ASCII＋CRLF、括號平衡。
- 保留模式（`-PreserveLast`）的判斷以假數字模擬驗過：240GB 碟、D: 到碟尾時正確停下來報數字；500GB 碟、D: 之後有空間時正確建 DATA。真機切分區要等下次重灌驗。
- `.bat` 的流程以靜態檢查驗過（每步的呼叫、參數、失敗停下邏輯）。
- GUI 版（§30）：`prepare-and-reinstall-gui.ps1` 是 UTF-8 with BOM＋CRLF
  （介面文字是繁體中文），啟動器 `.bat` 純 ASCII＋CRLF；.bat 的參數
  流程以模擬驗過（合法參數跳過提問、不合法改回提問、不會無限重問；
  OS 150GB、碟 228,937 MiB 時 DATA 預估 68,996 MiB，與 2026-12-11
  真機跑的數字一致）。2026-12-11 真機驗通（EXE 版跑完整輪、exit 0），
  但黑色視窗跑完自己關掉、WEB 網址消失；§31 改成視窗留著不關、
  GUI 以 log 標記判定完成並明示手動重開，靜態自測過、待下次真機驗。
- FoD 離線快取（§31）：ISO 大小與 SHA-256、ISO 內 zh-tw CAB 清單
  已在 Windows 上實查（掛載列目錄）；下載、抽 CAB、first-boot 離線
  安裝的完整流程 VM 上跑不了，待下次真機重灌驗。
- VM 上沒有真 Windows，diskpart／Resize-Partition 實際切分區、
  reinstall.bat 實際跑要等下次真機驗。
