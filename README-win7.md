# Win7 獨立重灌 kit（§87 起，至 §107）

版本：Ultimate / Enterprise / Professional (VL) / Home Premium /
Embedded Standard 7 SP1（+繁中 MUI），x64 與 x86 都有。
繁中版用 tw_ 原版 ISO；Embedded 只有英文版，prepare 會從 MUI
ISO 抽 zh-TW lp.cab 到 DATA，first-boot 用 DISM 裝上。

注意：
- x86 只能 MBR/Legacy 開機，GUI 會強制 MBR。
- x64 走 UEFI 要開 CSM、關 Secure Boot；舊機器建議直接勾 MBR。
- 流程同 Win10/11 版：版面 C OS 自訂、D MYDATA、DATA 碟尾
  20GB 隱藏；LINE DONE 後刪 line-notify.json。
- 登入方式分版別：Ultimate / Enterprise / Professional 有
  RDP host，安裝中 RDP 用 Administrator、DONE 後 RDP 登入
  user 一次；Home Premium 沒有 RDP host，全程改實體螢幕
  （安裝中看 Administrator、DONE 後實體登入 user 一次），
  不要等 RDP。Embedded 有無 RDP host 視 runtime 元件而定，
  未驗，先以實體螢幕為準。
- prepare 會把目標機全部第三方驅動匯出到 DATA\drivers，
  first-boot 自動安裝；目標機若是 Win10，驅動多數裝不進
  Win7，會跳過並 log，不擋流程。
- Win7 已 EOL，不跑線上 Windows Update。first-boot 先裝
  KB3140245（TLS 1.2），再逐支裝 prepare 下載到 DATA 的官方
  微軟更新鏈（§100：KB3020369→KB3125574 便利彙總→
  KB3172605→KB4490628→KB4474419 SHA-2→KB4536952→
  KB4534310，2020-01 最後免費每月彙總；之後 ESU 需付費
  金鑰，未含），每支重開續裝，失敗 log 不擋 DONE。
- HEU_KMS_Activator.zip（kit tools\ 內）會複製到 DATA 快取，
  DONE 後解壓到 D:\HEU_KMS_Activator\，不自動執行（§101；
  Win7 不放 MAS，§105）。
- Defender 即時保護先關（prepare 預檢會擋）。
- Win7 沒有 USB 3.0 (xHCI) 驅動：鍵盤滑鼠插 USB 2.0 孔
  （黑色）或 PS/2，插 USB 3.0（藍色）安裝中會沒反應。
  流程設計為全程無人值守，不需要輸入；卡住拍照回報。
