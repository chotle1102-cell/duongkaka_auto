@echo off
chcp 65001 >nul
setlocal
title duongkaka auto - Windows Local Agent (Auto-Update)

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
  echo [duongkaka auto] Dang kiem tra ban agent.ps1 moi nhat tu GitHub...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try { [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '%AGENT_URL%' -OutFile '%APP_DIR%\agent.ps1.tmp' -TimeoutSec 6 -UseBasicParsing; if ((Get-Item '%APP_DIR%\agent.ps1.tmp').Length -gt 2000) { Move-Item -Force '%APP_DIR%\agent.ps1.tmp' '%APP_DIR%\agent.ps1'; Write-Host 'Da cap nhat ban moi nhat!' -ForegroundColor Green } } catch { Write-Host 'Khong co mang - dung ban da luu tren may.' -ForegroundColor Yellow }"
)

if not exist "%AGENT_FILE%" (
  echo [LOI] Khong tim thay hoac khong tai duoc agent.ps1! Hay kiem tra ket noi mang.
  pause
  exit /b 1
)

if /I "%BIND_HOST%"=="0.0.0.0" (
  echo [LAN MODE] Dang bat Agent cho nhieu may tinh trong mang LAN tren port %PORT%...
  echo Neu Windows chan, chay PowerShell Admin 1 lan: netsh http add urlacl url=http://+:%PORT%/ user=Everyone
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%AGENT_FILE%" -Port %PORT% -BindHost "%BIND_HOST%" -Token "%TOKEN%"
if errorlevel 1 (
  echo.
  echo [duongkaka auto] Agent dung voi ma loi %errorlevel%.
  pause
)
