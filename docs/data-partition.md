# DATA 資料槽：重灌時保留的分區

## 為什麼要有這顆分區

`trans.sh` 的 `create_part` 一開頭就 `wipefs` 整顆主碟，C:、D:
每次重灌都會被清掉。從此主碟最後一顆分區是 REINSTALL-DATA
（NTFS volume label 認），重灌時保留不清；驅動備份、GitHub token
這類東西放那裡，下次重灌還在。

## 版式（只改 Windows 分支）

EFI：EFI 1GiB、MSR 16MiB、OS（用戶指定 GB）、installer
（ISO＋200MiB，約 5.4GB）、DATA（餘下全部到 100%）。
BIOS／MBR 同理：OS、installer、DATA 三顆。

裝完首次開機會把 installer 刪掉、C: 自動 extend 吃到 DATA 起點，
所以最終 C: 會比指定的 OS 大約一個 installer（約 5.4GB）。

## 用法：OS 大小用戶自定，沒有預設值

重灌時二選一：

```bat
reinstall.bat windows --iso "<URL>" --image-name "Windows 11 IoT Enterprise LTSC 2024" --os-size-gb 100
```

沒給 `--os-size-gb` 時，stage-1 會先印出整顆主硬碟大小（GB），
再問 OS 要多大（最小 40GB，最多碟大小減 10GB）。值經 kernel
cmdline（`extra_os_size_gb`）傳進安裝環境；安裝環境收不到值時
直接中止，不猜大小。

## 保留規則（fail-closed）

- 清盤前先 `blkid` 找 LABEL="REINSTALL-DATA"：只能有一個、且必須
  是位置上最後一個分區，否則中止不清盤。
- 有 DATA：跳過 `wipefs`，`parted rm` 只刪其他分區，在 DATA 之前
  重建 EFI／MSR／OS／installer，絕不 `mkfs` DATA。
- 沒 DATA：整顆清掉重建，碟尾多一顆 DATA（餘下全部）。
- DATA 之前要留得下 OS＋installer（約 6GB），否則中止。

## 手動建 DATA（想現在就有，不等下次重灌）

在舊 Windows 的磁碟管理縮 C:、建一顆 NTFS 分區，label 設為
`REINSTALL-DATA`，放在碟尾（最後一個分區）。注意：DATA 之前要
留得下 OS＋installer——也就是新 OS 要比舊 C: 小至少約 6GB，
否則下次重灌會中止（錯誤訊息會說明）。放不下就刪掉 DATA，
讓腳本下次自己建。

不手動建也沒關係：下次重灌時腳本會自己在碟尾建一顆。

## 驅動來源順序：DATA → GitHub → Intel

`add_driver_intel_nic()` 先掛 REINSTALL-DATA 找
`intel-nic-driver.zip`（本機讀，不用網路），沒有才走 GitHub 備援
（`nic-driver-latest`），GitHub 也沒有才走 Intel 原流程。

備份腳本（`tools/backup-nic-driver.ps1`）也一樣：有 DATA 就把 zip
存進 DATA 槽，不上傳；沒 DATA 才走 GitHub 上傳。GitHub 變成
DATA 還沒建好之前的橋接——下次重灌 DATA 還沒建好，驅動仍要靠
GitHub；DATA 建好之後，GitHub 就用不到了。

## DATA 槽也放更新檔與首次開機 log

- 更新檔：首次開機自動化（見 `docs/first-boot-automation.md`）要的兩個
  .msu 放在 DATA 槽的 `updates\`：KB5043080 與 KB5132061，裝之前驗
  SHA-256。放一次就好，重灌不會清掉。可以用
  `tools/download-updates.ps1` 自動下載（DATA 建好後在目標機用系統
  管理員身分跑；BITS 續傳、抓完驗 SHA；KB5043080 可選、KB5132061
  必要——2026-12-02 實機驗證 KB5132061 可直接裝在 26100.1742 上，
  不需要先裝 KB5043080）。
- 首次開機 log：跑完會複一份到 `X:\first-boot-automation\first-boot.log`。
- 驅動備份也放 DATA 槽根目錄（`X:\intel-nic-driver.zip`）。

## 這次裝完的機器（192.168.8.32）

這次重灌時還沒有 DATA 槽（功能是裝完才推的），下次重灌才會建。
想現在就有：在磁碟管理縮 C: 建一顆 label 為 REINSTALL-DATA 的槽，
下次重灌就會保留。驅動第一包也還沒傳：從新系統跑一次備份腳本，
有 DATA 就存 DATA，沒 DATA 就傳 GitHub。

## 測試狀況

- `bash -n` 通過（trans.sh、reinstall.sh）。
- parted 實測：rm 後重建的分區號（DATA=5 時 installer 回 4 號，
  DATA=4 時 installer 變 5 號）與 awk 位置解析都驗過；也驗過
  DATA 之前沒空間放 installer 時，舊版式會建不起來（所以程式
  碼先檢查空間，不夠就中止）。
- create_part 的保留／新建兩路徑以 stub 測試跑過（分割表結果與
  mkfs 呼叫都符合預期；mkfs.ntfs 本身在 VM 上沒有，沒真的格式化）。
- BIOS／MBR 分支邏輯相同，但只實測了 EFI；第一次完整安裝實測
  是下次重灌。
