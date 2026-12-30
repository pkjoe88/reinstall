# Win7 獨立重灌 kit（§87 草稿）

版本：Ultimate / Enterprise / Professional (VL) / Home Premium /
Embedded Standard 7 SP1（+繁中 MUI），x64 與 x86 都有。
繁中版用 tw_ 原版 ISO；Embedded 只有英文版，prepare 會從 MUI
ISO 抽 zh-TW lp.cab 到 DATA，first-boot 用 DISM 裝上。

注意：
- x86 只能 MBR/Legacy 開機，GUI 會強制 MBR。
- x64 走 UEFI 要開 CSM、關 Secure Boot；舊機器建議直接勾 MBR。
- Home Premium 沒有 RDP host，DONE 後改實體螢幕登入 user。
- 流程同 Win10/11 版：版面 C OS 自訂、D MYDATA、DATA 碟尾
  20GB 隱藏；Administrator RDP、DONE 後 RDP user 登入一次；
  LINE DONE 後刪 line-notify.json。
- prepare 會把目標機全部第三方驅動匯出到 DATA\drivers，
  first-boot 自動安裝；目標機若是 Win10，驅動多數裝不進
  Win7，會跳過並 log，不擋流程。
- Win7 已 EOL，不跑 Windows Update；first-boot 只裝
  KB3140245（TLS 1.2）與必要的語言包/驅動。
- Defender 即時保護先關（prepare 預檢會擋）。
- Win7 沒有 USB 3.0 (xHCI) 驅動：鍵盤滑鼠插 USB 2.0 孔
  （黑色）或 PS/2，插 USB 3.0（藍色）安裝中會沒反應。
  流程設計為全程無人值守，不需要輸入；卡住拍照回報。
