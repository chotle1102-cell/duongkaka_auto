@echo off
chcp 65001 >nul
setlocal
title duongkaka auto - Cai dat tu bat Agent tren Windows

set "APP_DIR=%LOCALAPPDATA%\DuongKakaAuto"
set "STARTUP_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
set "VBS_FILE=%STARTUP_DIR%\DuongKakaAuto_Agent.vbs"
set "AGENT_URL=https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/agent.ps1"
set "BAT_URL=https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/Start_Agent.bat"

if /I "%~1"=="remove" (
  if exist "%VBS_FILE%" del /f /q "%VBS_FILE%"
  echo [OK] Da go bo tu dong khoi dong Agent khoi Startup.
  pause
  exit /b 0
)

echo ============================================================
echo  duongkaka auto - Cai dat Agent tu bat cung Windows (1-click)
echo  May tinh: %COMPUTERNAME% ^| User: %USERNAME%
echo ============================================================

if not exist "%APP_DIR%" mkdir "%APP_DIR%" >nul 2>&1

if exist "%~dp0agent.ps1" (
  copy /y "%~dp0agent.ps1" "%APP_DIR%\agent.ps1" >nul
) else (
  echo [1/3] Dang tai agent.ps1 tu GitHub...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '%AGENT_URL%' -OutFile '%APP_DIR%\agent.ps1' -TimeoutSec 15 -UseBasicParsing"
)

if exist "%~dp0Start_Agent.bat" (
  copy /y "%~dp0Start_Agent.bat" "%APP_DIR%\Start_Agent.bat" >nul
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -Command "try { [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '%BAT_URL%' -OutFile '%APP_DIR%\Start_Agent.bat' -TimeoutSec 10 -UseBasicParsing } catch {}"
)

if not exist "%APP_DIR%\agent.ps1" (
  echo [LOI] Khong tai duoc agent.ps1. Kiem tra internet va thu lai!
  pause
  exit /b 1
)

echo [2/3] Dang tao tu khoi dong trong Windows Startup...
> "%VBS_FILE%" echo Set ws = CreateObject("WScript.Shell")
>> "%VBS_FILE%" echo ws.Run "powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File ""%APP_DIR%\agent.ps1"" -Quiet", 0, False

echo [3/3] Dang khoi dong Agent ngam va kiem tra ket noi...
wscript.exe "%VBS_FILE%"
timeout /t 2 /nobreak >nul
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $r = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/ping' -TimeoutSec 3; Write-Host ('[THANH CONG] Agent Online tren may: ' + $r.hostname + ' (v' + $r.version + ')') -ForegroundColor Green } catch { Write-Host '[CANH BAO] Chua ping duoc cong 8765. Thu mo Start_Agent.bat de xem log.' -ForegroundColor Yellow }"

echo.
echo Tu nay moi lan bat may tinh %COMPUTERNAME%, Agent se TU DONG CHAY ngam!
echo De go bo: chay "Install_AutoStart.bat remove"
pause
