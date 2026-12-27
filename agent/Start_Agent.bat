@echo off
setlocal
title duongkaka auto - Local Agent (Win 7/8/10/11)

set "APP_DIR=%LOCALAPPDATA%\DuongKakaAuto"
set "AGENT_URL=https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/agent.ps1"
set "AGENT_FILE=%~dp0agent.ps1"
set "BIND_HOST=127.0.0.1"
set "PORT=8765"
set "TOKEN="

if /I "%~1"=="lan" set "BIND_HOST=0.0.0.0"
if not "%~2"=="" set "TOKEN=%~2"

if not exist "%APP_DIR%" mkdir "%APP_DIR%" >nul 2>&1

if not exist "%AGENT_FILE%" (
  set "AGENT_FILE=%APP_DIR%\agent.ps1"
  echo [duongkaka auto] Dang kiem tra ban agent.ps1 moi nhat...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try{[Net.ServicePointManager]::SecurityProtocol=3072}catch{};try{$wc=New-Object Net.WebClient;$t='%APP_DIR%\agent.ps1.tmp';$wc.DownloadFile('%AGENT_URL%',$t);if((Get-Item $t).Length -gt 2000){if(Test-Path '%APP_DIR%\agent.ps1'){Remove-Item -Force '%APP_DIR%\agent.ps1'};Move-Item -Force $t '%APP_DIR%\agent.ps1';Write-Host 'Da cap nhat ban moi!' -ForegroundColor Green}}catch{Write-Host 'Khong co mang - dung ban da luu.' -ForegroundColor Yellow}"
)

if not exist "%AGENT_FILE%" (
  echo [LOI] Khong tim thay hoac khong tai duoc agent.ps1!
  pause
  exit /b 1
)

if /I "%BIND_HOST%"=="0.0.0.0" (
  echo [LAN MODE] Dang bat Agent mang LAN tren port %PORT%...
  echo Neu Windows chan, chay PowerShell Admin 1 lan: netsh http add urlacl url=http://+:%PORT%/ user=Everyone
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%AGENT_FILE%" -Port %PORT% -BindHost "%BIND_HOST%" -Token "%TOKEN%"
if errorlevel 1 (
  echo.
  echo [duongkaka auto] Agent dung voi ma loi %errorlevel%.
  pause
)
