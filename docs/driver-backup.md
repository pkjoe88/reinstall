# 重灌前網卡驅動備份（每次重灌前先跑一次）

## 為什麼要備份

Intel 驅動下載在重灌時連續出過兩次問題：2026-11-27 下載頁改版抓不到
直鏈；2026-12-02 瀏覽器下載流程觸發不了（頁面打得開、檔案一直沒開始
下載）。Intel 直鏈還會被 AWS WAF 擋 curl，只能走瀏覽器下載。

從此以後，每次重灌前先在舊 Windows 跑一次備份腳本，把正在用的網卡驅動
匯出，存進 REINSTALL-DATA 分區（重灌時保留的那顆，見
`docs/data-partition.md`）。重灌時 `trans.sh` 先從 DATA 槽本機讀，
不用網路；DATA 還沒建好才改抓 GitHub 備份包，GitHub 也沒有才走 Intel。

## 重灌前流程（每次都做）

在目標機（舊 Windows 還活著時），用系統管理員身分開 PowerShell：

```powershell
powershell -ExecutionPolicy Bypass -File tools\backup-nic-driver.ps1
```

第一次在這台機器上跑之前，如果還沒有 REINSTALL-DATA 分區，先登入一次
GitHub（之後不用再登）：

```powershell
gh auth login
```

（有 DATA 分區時不用登入，zip 直接存進去。）

跑完再跑 `reinstall.bat`。腳本每一步都會印出來；有問題會直接停住並說明。

## 備份腳本做了什麼

1. 找狀態為 Up 的實體網卡（都沒 Up 就改找全部實體網卡）。
2. 用 Win32_PnPSignedDriver 對到每張網卡的驅動包。
3. 第三方驅動（oemXX.inf）用 `pnputil /export-driver` 匯出；內建驅動
   從 DriverStore FileRepository 資料夾複製（內建驅動沒有 oem 編號，
   pnputil 匯不出來）。
4. 壓成固定檔名 `intel-nic-driver.zip`（每張網卡一個子目錄，.inf／.sys／
   .cat 都在裡面）。
5. 有 REINSTALL-DATA 分區就把 zip 存進去（`X:\intel-nic-driver.zip`），
   結束，不上傳。沒有 DATA 分區才傳到 fork 的 GitHub Releases：
   - 版本化 Release：tag 是 `intel-nic-<驅動版本>-<yyyymmdd>`，版本取匯出
     驅動的 DriverVersion（例如 `intel-nic-12.19.2.45-20261202`）。
     同版本已傳過就跳過，不重傳。
   - 指標 Release：`nic-driver-latest`，永遠指向最新一包；`trans.sh`
     只認這個固定網址，不用解析 API。
   GitHub 是 DATA 還沒建好之前的橋接；DATA 建好之後就用不到了。
6. gh 沒裝或沒登入時（且沒有 DATA 分區），腳本會印出手工上傳步驟，
   不靜默失敗；zip 會留在 `%TEMP%\nic-driver-backup\intel-nic-driver.zip`。

## trans.sh 怎麼用備份包

`add_driver_intel_nic()` 的驅動來源順序：

1. 先掛 REINSTALL-DATA 分區，找 `intel-nic-driver.zip`，有就直接用
   （本機讀，不用網路）。
2. 沒有 DATA 備份 → 走原流程：瀏覽器下載 Intel 直鏈
   （`download_via_browser`）。
3. 瀏覽器下載失敗 → 改抓 GitHub `nic-driver-latest` 的
   `intel-nic-driver.zip`（GitHub 不擋 curl，走一般下載）。
4. 解壓後沒有 .inf（瀏覽器下載到錯誤頁面等）→ 再試一次 GitHub。
5. GitHub 也抓不到 → 沿用原流程（解壓找不到 .inf 照原樣報錯）。

備份包是匯出的驅動資料夾（平鋪版式，沒有 Intel 安裝包的
`Win<arch>/<NDIS>` 目錄結構），所以 `trans.sh` 在 Intel 版式完全沒注入
時，會再用同樣的 VEN/DEV 相容 ID 在解壓目錄下不限制路徑找一次 .inf
注入；已注入的不會重複。

## 還缺什麼

2026-12-02 這次沒有任何驅動包可上傳：舊 Windows 已經被蓋掉，
`nic-driver-latest` 指標 Release 與第一包驅動，要等 192.168.8.32 安裝
完成、從新系統跑一次備份腳本後才有。在那之前 GitHub 備援抓不到檔案會
直接跳過、走原流程，不影響現有安裝。第一包傳好之後，下次重灌 DATA
槽建好，驅動就從 DATA 槽讀，GitHub 備援就用不到了。

## 手工備援（gh 不能用時）

腳本會印出完整指令；大意是先 `winget install GitHub.cli`、`gh auth login`，
再照腳本印的 `gh release create`／`gh release upload` 指令手動傳。
