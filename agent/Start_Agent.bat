@echo off
chcp 65001 >nul
title duongkaka auto — Windows Local Agent (127.0.0.1:8765)
set "SCRIPT_DIR=%~dp0"
if exist "%SCRIPT_DIR%agent.ps1" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%agent.ps1"
) else (
  echo Dang tai agent.ps1 tu GitHub...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/agent.ps1' -OutFile '%SCRIPT_DIR%agent.ps1'"
  if exist "%SCRIPT_DIR%agent.ps1" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%agent.ps1"
  ) else (
    echo Khong tai duoc agent.ps1. Kiem tra ket noi mang!
    pause
  )
)
