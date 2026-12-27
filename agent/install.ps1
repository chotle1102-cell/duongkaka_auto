# duongkaka auto - Windows 7/8/10/11 1-line Installer (no Admin, no Python, no .bat download)
# Win+R -> paste:
# powershell -NoP -EP Bypass -c "try{[Net.ServicePointManager]::SecurityProtocol=3072}catch{};iex((New-Object Net.WebClient).DownloadString('https://raw.githubusercontent.com/chotle1102-cell/duongkaka_auto/main/agent/install.ps1'))"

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

function Enable-Tls12Safe {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]([Net.ServicePointManager]::SecurityProtocol -bor 3072)
    } catch {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]3072 } catch {}
    }
}

function Download-FileSafe([string]$Url, [string]$OutFile, [int]$TimeoutSec) {
    $tmp = $OutFile + '.tmp'
    $req = [System.Net.WebRequest]::Create($Url)
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $resp = $req.GetResponse()
    try {
        $inStream = $resp.GetResponseStream()
        $outStream = [System.IO.File]::Create($tmp)
        try {
            $buf = New-Object byte[] 8192
            while ($true) {
                $read = $inStream.Read($buf, 0, $buf.Length)
                if ($read -le 0) { break }
                $outStream.Write($buf, 0, $read)
            }
        } finally {
            $outStream.Close()
            $inStream.Close()
        }
    } finally {
        $resp.Close()
    }
    if ((Test-Path $tmp) -and (Get-Item $tmp).Length -gt 500) {
        if (Test-Path $OutFile) { Remove-Item -Force $OutFile -ErrorAction SilentlyContinue }
        Move-Item -Force $tmp $OutFile
    } elseif (Test-Path $tmp) {
        Remove-Item -Force $tmp -ErrorAction SilentlyContinue
    }
}

function Test-AgentPing([int]$PortNum, [int]$TimeoutMs) {
    try {
        $req = [System.Net.WebRequest]::Create("http://127.0.0.1:${PortNum}/ping")
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $txt = $sr.ReadToEnd()
            $sr.Close()
            return $txt
        } finally {
            $resp.Close()
        }
    } catch {
        return ''
    }
}

function Stop-OldAgentProcesses {
    # Win7/PS2-safe: use netstat + Get-WmiObject (no Get-NetTCPConnection / Get-CimInstance)
    try {
        $lines = cmd.exe /c "netstat -ano -p tcp" 2>$null
        foreach ($ln in $lines) {
            if ($ln -match ':8765\s+.*LISTENING\s+(\d+)\s*$') {
                $opid = [int]$Matches[1]
                if ($opid -gt 4 -and $opid -ne $PID) {
                    Stop-Process -Id $opid -Force -ErrorAction SilentlyContinue
                }
            }
        }
    } catch {}
    try {
        $procs = Get-WmiObject Win32_Process -ErrorAction SilentlyContinue
        foreach ($pr in $procs) {
            if ($pr.ProcessId -ne $PID -and $pr.CommandLine -and ($pr.CommandLine -match 'agent\.ps1|DuongKakaAuto')) {
                Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {}
}

if ($Remove) {
    Stop-OldAgentProcesses
    foreach ($f in @($vbsStartup, $hiddenVbs, $runnerPs1)) {
        if (Test-Path $f) { Remove-Item -Force $f -ErrorAction SilentlyContinue }
    }
    try { Remove-Item -Path 'HKCU:\Software\Classes\duongkaka' -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    Write-Host '[OK] Da go bo tu khoi dong Startup va giao thuc duongkaka://.' -ForegroundColor Green
    return
}

Write-Host '============================================================' -ForegroundColor Cyan
Write-Host ' duongkaka auto - Cai dat 1 lan (Ho tro Win 7 / 8 / 10 / 11)' -ForegroundColor Cyan
Write-Host " May tinh: $env:COMPUTERNAME | User: $env:USERNAME | PS v$($PSVersionTable.PSVersion.Major)" -ForegroundColor Cyan
Write-Host '============================================================' -ForegroundColor Cyan

if (-not (Test-Path $appDir)) {
    New-Item -ItemType Directory -Path $appDir -Force | Out-Null
}

Enable-Tls12Safe

Write-Host '[1/4] Dang tai agent.ps1 moi nhat tu GitHub...'
try {
    Download-FileSafe $agentUrl $agentFile 20
} catch {
    if (-not (Test-Path $agentFile)) {
        Write-Host '[LOI] Khong tai duoc tu GitHub (Win7 cu can bat TLS 1.2 / KB3140245).' -ForegroundColor Red
        throw
    }
    Write-Host '[LUU Y] Khong ket noi duoc GitHub, dung ban agent.ps1 da co san.' -ForegroundColor Yellow
}
if (-not (Test-Path $agentFile) -or (Get-Item $agentFile).Length -lt 2000) {
    throw 'Khong tai duoc agent.ps1. Vui long kiem tra ket noi mang!'
}

try { Download-FileSafe $batUrl $batFile 10 } catch {}

Write-Host '[2/4] Dang tao trinh chay ngam tu cap nhat...'
$runnerLines = @(
    "`$ErrorActionPreference = 'SilentlyContinue'",
    "`$appDir = Join-Path `$env:LOCALAPPDATA 'DuongKakaAuto'",
    "`$agentFile = Join-Path `$appDir 'agent.ps1'",
    "try { `$r = (New-Object Net.WebClient).DownloadString('http://127.0.0.1:8765/ping'); if (`$r -match '""ok""\s*:\s*true') { exit 0 } } catch {}",
    "try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]([Net.ServicePointManager]::SecurityProtocol -bor 3072) } catch { try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]3072 } catch {} }",
    "try { `$wc = New-Object Net.WebClient; `$tmp = `$agentFile + '.new'; `$wc.DownloadFile('$agentUrl', `$tmp); if ((Test-Path `$tmp) -and (Get-Item `$tmp).Length -gt 2000) { if (Test-Path `$agentFile) { Remove-Item -Force `$agentFile -ErrorAction SilentlyContinue }; Move-Item -Force `$tmp `$agentFile } } catch {}",
    "if (Test-Path `$agentFile) { Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', ('`"' + `$agentFile + '`"'), '-Quiet') }"
)
[System.IO.File]::WriteAllText($runnerPs1, ($runnerLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($true)))

$vbsContent = "Set ws = CreateObject(""WScript.Shell"")`r`nws.Run ""powershell.exe -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File """"$runnerPs1"""""", 0, False`r`n"
[System.IO.File]::WriteAllText($hiddenVbs, $vbsContent, [System.Text.Encoding]::ASCII)

Write-Host '[3/4] Dang cai Startup tu bat & giao thuc duongkaka://...'
Copy-Item -Force $hiddenVbs $vbsStartup
$protoKey = 'HKCU:\Software\Classes\duongkaka'
$cmdKey = 'HKCU:\Software\Classes\duongkaka\shell\open\command'
if (-not (Test-Path $protoKey)) { New-Item -Path $protoKey -Force | Out-Null }
Set-ItemProperty -Path $protoKey -Name '(Default)' -Value 'URL:DuongKaka Auto Agent'
Set-ItemProperty -Path $protoKey -Name 'URL Protocol' -Value ''
if (-not (Test-Path $cmdKey)) { New-Item -Path $cmdKey -Force | Out-Null }
Set-ItemProperty -Path $cmdKey -Name '(Default)' -Value "wscript.exe `"$hiddenVbs`""

Write-Host '[4/4] Dang dong ban Agent cu (neu co) va khoi dong ban moi ngam...'
Stop-OldAgentProcesses
Start-Sleep -Milliseconds 600
Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$hiddenVbs`""
Start-Sleep -Seconds 3

$online = $false
for ($i = 0; $i -lt 5; $i++) {
    $pingTxt = Test-AgentPing 8765 2000
    if ($pingTxt -match '"ok"\s*:\s*true') {
        $ver = ''
        if ($pingTxt -match '"version"\s*:\s*"([^"]+)"') { $ver = $Matches[1] }
        Write-Host "[THANH CONG] Agent Online tren may: $env:COMPUTERNAME (v$ver)" -ForegroundColor Green
        $online = $true
        break
    }
    Start-Sleep -Seconds 1
}

if (-not $online) {
    Write-Host '[LUU Y] Agent dang khoi dong. Doi 2-3 giay roi bam "Kiem tra" tren web.' -ForegroundColor Yellow
}

Write-Host ''
Write-Host 'Tu nay mo link web la tu nhan Agent (Win 7/8/10/11)!' -ForegroundColor Green
Write-Host 'Web: https://chotle1102-cell.github.io/duongkaka_auto/' -ForegroundColor Cyan
