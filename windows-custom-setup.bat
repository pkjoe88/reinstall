@echo off
REM ============================================================
REM 使用者自訂首次開機腳本（pkjoe88/reinstall fork 專屬）
REM
REM 首次開機時由 SetupComplete.cmd 自動執行（SYSTEM 身分，
REM 在首次登入之前跑）。trans.sh 的 modify_windows() 會把它
REM 排進首次開機的執行清單。
REM
REM 內容以後再填：把要自動做的事寫在下面，跑完會自行刪除。
REM ============================================================

REM 範例 1：縮小 C: 並建立 D:（先寫 diskpart 腳本再呼叫）
REM echo select volume c > "%TEMP%\shrink.txt"
REM echo shrink desired=51200 >> "%TEMP%\shrink.txt"
REM echo create partition primary >> "%TEMP%\shrink.txt"
REM echo format fs=ntfs quick label=Data >> "%TEMP%\shrink.txt"
REM echo assign letter=D >> "%TEMP%\shrink.txt"
REM diskpart /s "%TEMP%\shrink.txt"

REM 範例 2：用 winget 裝軟體（網路設定已在前面跑完）
REM winget install --id Microsoft.PowerToys -e --accept-source-agreements --accept-package-agreements

del "%~f0"
