# duongkaka auto - Windows 1-line Installer (no Admin, no Python, no .bat download)
# Usage:   irm https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1 | iex
# Remove:  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1))) -Remove

param([switch]$Remove)

$ErrorActionPreference = 'Stop'
$appDir = Join-Path $env:LOCALAPPDATA 'DuongKakaAuto'
$startupDir = [Environment]::GetFolderPath('Startup')
$vbsStartup = Join-Path $startupDir 'DuongKakaAuto_Agent.vbs'
$hiddenVbs = Join-Path $appDir 'Run_Hidden.vbs'
$runnerPs1 = Join-Path $appDir 'launch_hidden.ps1'
$agentFile = Join-Path $appDir 'agent.ps1'
$batFile = Join-Path $appDir 'Start_Agent.bat'
$agentUrl = 'https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/agent.ps1'
$batUrl = 'https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/Start_Agent.bat'

if ($Remove) {
    foreach ($f in @($vbsStartup, $hiddenVbs, $runnerPs1)) {
        if (Test-Path $f) { Remove-Item -Force $f -ErrorAction SilentlyContinue }
    }
    try { Remove-Item -Path 'HKCU:\Software\Classes\duongkaka' -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    Write-Host '[OK] Da go bo tu khoi dong Startup va giao thuc duongkaka://.' -ForegroundColor Green
    return
}

Write-Host '============================================================' -ForegroundColor Cyan
Write-Host ' duongkaka auto - Cai dat 1 lan duy nhat (Khong can Admin)' -ForegroundColor Cyan
Write-Host " May tinh: $env:COMPUTERNAME | User: $env:USERNAME" -ForegroundColor Cyan
Write-Host '============================================================' -ForegroundColor Cyan

if (-not (Test-Path $appDir)) {
    New-Item -ItemType Directory -Path $appDir -Force | Out-Null
}

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Write-Host '[1/4] Dang tai agent.ps1 moi nhat tu GitHub...'
Invoke-WebRequest -Uri $agentUrl -OutFile $agentFile -TimeoutSec 20 -UseBasicParsing
if (-not (Test-Path $agentFile) -or (Get-Item $agentFile).Length -lt 2000) {
    throw 'Khong tai duoc agent.ps1. Vui long kiem tra ket noi mang!'
}

try {
    Invoke-WebRequest -Uri $batUrl -OutFile $batFile -TimeoutSec 10 -UseBasicParsing
} catch {}

Write-Host '[2/4] Dang tao trinh chay ngam tu cap nhat...'
$runnerLines = @(
    "`$ErrorActionPreference = 'SilentlyContinue'",
    "`$appDir = Join-Path `$env:LOCALAPPDATA 'DuongKakaAuto'",
    "`$agentFile = Join-Path `$appDir 'agent.ps1'",
    "try { `$p = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/ping' -TimeoutSec 1; if (`$p.ok) { exit 0 } } catch {}",
    "try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri '$agentUrl' -OutFile `"`$agentFile.new`" -TimeoutSec 5 -UseBasicParsing; if ((Test-Path `"`$agentFile.new`") -and (Get-Item `"`$agentFile.new`").Length -gt 2000) { Move-Item -Force `"`$agentFile.new`" `$agentFile } } catch {}",
    "if (Test-Path `$agentFile) { Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', ('`"' + `$agentFile + '`"'), '-Quiet') }"
)
[System.IO.File]::WriteAllText($runnerPs1, ($runnerLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($true)))

$vbsContent = "Set ws = CreateObject(""WScript.Shell"")`r`nws.Run ""powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File """"$runnerPs1"""""", 0, False`r`n"
[System.IO.File]::WriteAllText($hiddenVbs, $vbsContent, [System.Text.Encoding]::ASCII)

Write-Host '[3/4] Dang cai Startup tu bat & giao thuc duongkaka://...'
Copy-Item -Force $hiddenVbs $vbsStartup
$protoKey = 'HKCU:\Software\Classes\duongkaka'
$cmdKey = 'HKCU:\Software\Classes\duongkaka\shell\open\command'
New-Item -Path $protoKey -Force | Out-Null
Set-ItemProperty -Path $protoKey -Name '(Default)' -Value 'URL:DuongKaka Auto Agent'
Set-ItemProperty -Path $protoKey -Name 'URL Protocol' -Value ''
New-Item -Path $cmdKey -Force | Out-Null
Set-ItemProperty -Path $cmdKey -Name '(Default)' -Value "wscript.exe `"$hiddenVbs`""

Write-Host '[4/4] Dang dong ban Agent cu (neu co) va khoi dong ban moi ngam...'
try {
    $oldConns = Get-NetTCPConnection -LocalPort 8765 -State Listen -ErrorAction SilentlyContinue
    foreach ($c in $oldConns) {
        if ($c.OwningProcess -and $c.OwningProcess -ne $PID) {
            Stop-Process -Id $c.OwningProcess -Force -ErrorAction SilentlyContinue
        }
    }
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -and ($_.CommandLine -match 'agent\.ps1|DuongKakaAuto')
    } | ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 600
} catch {}
Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$hiddenVbs`""
Start-Sleep -Seconds 3

$online = $false
for ($i = 0; $i -lt 4; $i++) {
    try {
        $r = Invoke-RestMethod -Uri 'http://127.0.0.1:8765/ping' -TimeoutSec 2
        if ($r.ok) {
            Write-Host "[THANH CONG] Agent Online tren may: $($r.hostname) (v$($r.version))" -ForegroundColor Green
            $online = $true
            break
        }
    } catch {
        Start-Sleep -Seconds 1
    }
}

if (-not $online) {
    Write-Host '[LUU Y] Agent dang khoi dong. Hay doi 2-3 giay roi bam "Kiem tra" tren web.' -ForegroundColor Yellow
}

Write-Host ''
Write-Host 'Tu nay mo link web la chay tu dong, khong can bat Agent thu cong nua!' -ForegroundColor Green
Write-Host 'Web: https://chotle1102-cell.github.io/duongkaka_auto/' -ForegroundColor Cyan
