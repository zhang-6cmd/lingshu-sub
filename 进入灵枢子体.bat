@echo off
chcp 936 >nul
set HERE=%~dp0
if not exist "%HERE%接入配置.json" (
  echo 找不到 接入配置.json，先把它和本文件放一起
  pause
  exit /b 1
)
start "" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%HERE%灵枢子体.ps1" -静默
timeout /t 3 >nul
start "" "http://127.0.0.1:54599/"
exit /b 0
