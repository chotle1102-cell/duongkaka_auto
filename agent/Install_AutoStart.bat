@echo off
setlocal
title duongkaka auto - Cai dat 1 lan duy nhat

if /I "%~1"=="remove" goto DO_REMOVE

if exist "%~dp0install.ps1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-Expression (Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1' -TimeoutSec 20)"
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
  powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; & ([scriptblock]::Create((Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1' -TimeoutSec 20))) -Remove"
)
echo.
pause
exit /b 0
