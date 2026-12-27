@echo off
setlocal
title duongkaka auto - Cai dat 1 lan (Win 7/8/10/11)

if /I "%~1"=="remove" goto DO_REMOVE

if exist "%~dp0install.ps1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try{[Net.ServicePointManager]::SecurityProtocol=3072}catch{};iex((New-Object Net.WebClient).DownloadString('https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1'))"
)
if errorlevel 1 (
  echo.
  echo [LOI] Cai dat chua thanh cong. Kiem tra internet va thu lai!
)
echo.
pause
exit /b 0

:DO_REMOVE
if exist "%~dp0install.ps1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Remove
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try{[Net.ServicePointManager]::SecurityProtocol=3072}catch{};& ([scriptblock]::Create((New-Object Net.WebClient).DownloadString('https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1'))) -Remove"
)
echo.
pause
exit /b 0
