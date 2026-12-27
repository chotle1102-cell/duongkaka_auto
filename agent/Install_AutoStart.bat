@echo off
chcp 65001 >nul
setlocal
title duongkaka auto - Cai dat 1 lan (Tu bat cung Windows + duongkaka://)

set "APP_DIR=%LOCALAPPDATA%\DuongKakaAuto"
set "STARTUP_DIR=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
set "VBS_FILE=%STARTUP_DIR%\DuongKakaAuto_Agent.vbs"
set "HIDDEN_LAUNCHER=%APP_DIR%\Run_Hidden.vbs"
set "RUNNER_PS1=%APP_DIR%\launch_hidden.ps1"
set "AGENT_URL=https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/agent.ps1"
set "BAT_URL=https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/Start_Agent.bat"

if /I "%~1"=="remove" (
  if exist "%VBS_FILE%" del /f /q "%VBS_FILE%"
  if exist "%HIDDEN_LAUNCHER%" del /f /q "%HIDDEN_LAUNCHER%"
  if exist "%RUNNER_PS1%" del /f /q "%RUNNER_PS1%"
  reg delete "HKCU\Software\Classes\duongkaka" /f >nul 2>&1
  echo [OK] Da go bo tu khoi dong Startup va giao thuc duongkaka://.
  pause
  exit /b 0
)

echo ============================================================
echo  duongkaka auto - Cai dat 1 lan duy nhat (Khong can Admin/Python)
echo  May tinh: %COMPUTERNAME% ^| User: %USERNAME%
echo  Sau khi cai: Mo link web la tu dong chay, khong can bat tay!
echo ============================================================

if not exist "%APP_DIR%" mkdir "%APP_DIR%" >nul 2>&1

if exist "%~dp0agent.ps1" (
  copy /y "%~dp0agent.ps1" "%APP_DIR%\agent.ps1" >nul
) else (
  echo [1/4] Dang tai agent.ps1 moi nhat tu GitHub...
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

echo [2/4] Dang tao trinh chay ngam tu cap nhat (khong hien cua so den)...
> "%RUNNER_PS1%" echo $ErrorActionPreference = 'SilentlyContinue'
>> "%RUNNER_PS1%" echo $appDir = Join-Path $env:LOCALAPPDATA 'DuongKakaAuto'
>> "%RUNNER_PS1%" echo $agentFile = Join-Path $appDir 'agent.ps1'
>> "%RUNNER_PS1%" echo try { $p = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/ping' -TimeoutSec 1; if ($p.ok) { exit 0 } } catch {}
>> "%RUNNER_PS1%" echo try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/agent.ps1' -OutFile "$agentFile.new" -TimeoutSec 5 -UseBasicParsing; if ((Test-Path "$agentFile.new") -and (Get-Item "$agentFile.new").Length -gt 2000) { Move-Item -Force "$agentFile.new" $agentFile } } catch {}
>> "%RUNNER_PS1%" echo if (Test-Path $agentFile) { Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', $agentFile, '-Quiet') }

> "%HIDDEN_LAUNCHER%" echo Set ws = CreateObject("WScript.Shell")
>> "%HIDDEN_LAUNCHER%" echo ws.Run "powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File ""%RUNNER_PS1%""", 0, False

echo [3/4] Dang cai tu khoi dong Windows Startup va giao thuc duongkaka://...
copy /y "%HIDDEN_LAUNCHER%" "%VBS_FILE%" >nul
reg add "HKCU\Software\Classes\duongkaka" /ve /d "URL:DuongKaka Auto Agent" /f >nul
reg add "HKCU\Software\Classes\duongkaka" /v "URL Protocol" /d "" /f >nul
reg add "HKCU\Software\Classes\duongkaka\shell\open\command" /ve /d "wscript.exe \"%HIDDEN_LAUNCHER%\"" /f >nul

echo [4/4] Dang khoi dong Agent ngam va kiem tra ket noi...
wscript.exe "%HIDDEN_LAUNCHER%"
timeout /t 3 /nobreak >nul
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $r = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/ping' -TimeoutSec 3; Write-Host ('[THANH CONG] Agent Online tren may: ' + $r.hostname + ' (v' + $r.version + ')') -ForegroundColor Green } catch { Write-Host '[CANH BAO] Chua ping duoc cong 8765. Thu doi 3 giay roi bam Kiem tra Agent tren web.' -ForegroundColor Yellow }"

echo.
echo [HOAN TAT] Tu nay tren may %COMPUTERNAME%:
echo   - Agent TU DONG CHAY ngam moi khi mo Windows.
echo   - Lo bi tat: bam nut "Bat ngam Agent" ngay tren link web (duongkaka://start).
echo   - Go bo: chay "Install_AutoStart.bat remove"
pause
