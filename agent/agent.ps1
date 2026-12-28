# duongkaka auto - Windows Local Agent (PowerShell 5.1, khong can cai Python)
# Lắng nghe tai http://127.0.0.1:8765/ (ho tro CORS + Private Network Access cho GitHub Pages)

param(
    [int]$Port = 8765,
    [string]$BindHost = '127.0.0.1',
    [string]$Token = '',
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]([Net.ServicePointManager]::SecurityProtocol -bor 3072)
} catch {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]3072 } catch {}
}

$AgentVersion = '2.10.0'
$ComputerName = $env:COMPUTERNAME
$PrefixHost = if ($BindHost -eq '0.0.0.0' -or $BindHost -eq '+') { '+' } else { $BindHost }
$Prefix = "http://${PrefixHost}:${Port}/"

function Convert-JsonObjToPsObject($Obj) {
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        $ht = @{}
        foreach ($k in $Obj.Keys) {
            $ht[[string]$k] = Convert-JsonObjToPsObject $Obj[$k]
        }
        return (New-Object PSObject -Property $ht)
    }
    if ($Obj -is [System.Collections.IEnumerable] -and -not ($Obj -is [string])) {
        $arr = @()
        foreach ($item in $Obj) {
            $arr += ,(Convert-JsonObjToPsObject $item)
        }
        return $arr
    }
    return $Obj
}

function ConvertTo-JsonSafe($Obj) {
    if (Get-Command ConvertTo-Json -ErrorAction SilentlyContinue) {
        return ($Obj | ConvertTo-Json -Depth 6 -Compress)
    }
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = 16777216
    return $ser.Serialize($Obj)
}

function ConvertFrom-JsonSafe([string]$JsonText) {
    if (-not $JsonText) { return $null }
    if (Get-Command ConvertFrom-Json -ErrorAction SilentlyContinue) {
        return ($JsonText | ConvertFrom-Json)
    }
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = 16777216
    return (Convert-JsonObjToPsObject ($ser.DeserializeObject($JsonText)))
}

function Invoke-HttpPostJson([string]$Url, [string]$BodyJson, [int]$TimeoutSec) {
    if (Get-Command Invoke-RestMethod -ErrorAction SilentlyContinue) {
        return (Invoke-RestMethod -Uri $Url -Method Post -ContentType 'text/plain; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($BodyJson)) -TimeoutSec $TimeoutSec -MaximumRedirection 5)
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = 'POST'
    $req.ContentType = 'text/plain; charset=utf-8'
    $req.ContentLength = $bytes.Length
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.AllowAutoRedirect = $true
    $req.MaximumAutomaticRedirections = 5
    $reqStream = $req.GetRequestStream()
    try { $reqStream.Write($bytes, 0, $bytes.Length) } finally { $reqStream.Close() }
    $resp = $req.GetResponse()
    try {
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $txt = $sr.ReadToEnd()
        $sr.Close()
        try { return (ConvertFrom-JsonSafe $txt) } catch { return $txt }
    } finally {
        $resp.Close()
    }
}

function Test-AgentPingLocal([int]$PortNum, [int]$TimeoutMs) {
    try {
        $req = [System.Net.WebRequest]::Create("http://127.0.0.1:${PortNum}/ping")
        $req.Timeout = $TimeoutMs
        $req.ReadWriteTimeout = $TimeoutMs
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $txt = $sr.ReadToEnd()
            $sr.Close()
            return ($txt -match '"ok"\s*:\s*true')
        } finally {
            $resp.Close()
        }
    } catch {
        return $false
    }
}

function Get-LanIps {
    $out = @()
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName())
        foreach ($a in $addrs) {
            if ($a.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                $ip = $a.IPAddressToString
                if ($ip -and ($ip -notlike '127.*') -and ($ip -notlike '169.254.*') -and ($out -notcontains $ip)) {
                    $out += $ip
                }
            }
        }
    } catch {}
    if ($out.Count -eq 0) {
        try {
            $ni = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }
            foreach ($x in $ni) {
                if ($x.IPAddress -and ($out -notcontains $x.IPAddress)) { $out += [string]$x.IPAddress }
            }
        } catch {}
    }
    return @($out)
}

function Write-AgentFileLog([string]$Text) {
    try {
        $dir = Join-Path $env:LOCALAPPDATA 'DuongKakaAuto'
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $line = "[{0}] {1}`r`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text
        [System.IO.File]::AppendAllText((Join-Path $dir 'agent.log'), $line, [System.Text.Encoding]::UTF8)
    } catch {}
}

$State = [hashtable]::Synchronized(@{
    Running     = $false
    Stop        = $false
    CurrentStep = 0
    TotalSteps  = 0
    LastMessage = 'San sang'
    LastError   = ''
    Logs        = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
})

function Add-AgentLog {
    param([string]$Message, [string]$Level = 'info')
    $ts = (Get-Date).ToString('HH:mm:ss')
    Write-Host "[$ts] $Message"
    $State.LastMessage = $Message
    if ($Level -eq 'error') { $State.LastError = $Message }
    [void]$State.Logs.Add(@{ ts = $ts; level = $Level; msg = $Message })
    while ($State.Logs.Count -gt 200) { $State.Logs.RemoveAt(0) }
}

$WorkerScript = {
    param($PayloadJson, $State)

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    try { Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue } catch {}

    if (-not ('DuongKaka.Win32' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace DuongKaka {
    public static class Win32 {
        [StructLayout(LayoutKind.Sequential)]
        public struct POINT {
            public int x;
            public int y;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct CURSORINFO {
            public int cbSize;
            public int flags;
            public IntPtr hCursor;
            public POINT ptScreenPos;
        }

        [DllImport("user32.dll", SetLastError = true)]
        public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool SetCursorPos(int X, int Y);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern void mouse_event(uint dwFlags, uint dx, uint dy, int dwData, UIntPtr dwExtraInfo);

        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll")]
        public static extern bool IsHungAppWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool GetCursorInfo(ref CURSORINFO pci);

        [DllImport("user32.dll")]
        public static extern IntPtr LoadCursor(IntPtr hInstance, int lpCursorName);

        public const uint KEYEVENTF_KEYUP = 0x0002;
        public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        public const uint MOUSEEVENTF_LEFTUP = 0x0004;
        public const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
        public const uint MOUSEEVENTF_RIGHTUP = 0x0010;
        public const uint MOUSEEVENTF_WHEEL = 0x0800;

        public static string GetActiveTitle(IntPtr hWnd) {
            if (hWnd == IntPtr.Zero) return "";
            StringBuilder sb = new StringBuilder(512);
            GetWindowText(hWnd, sb, sb.Capacity);
            return sb.ToString();
        }

        public static bool IsBusyCursor() {
            try {
                CURSORINFO ci = new CURSORINFO();
                ci.cbSize = Marshal.SizeOf(typeof(CURSORINFO));
                if (!GetCursorInfo(ref ci) || ci.hCursor == IntPtr.Zero) return false;
                IntPtr hWait = LoadCursor(IntPtr.Zero, 32514); // IDC_WAIT
                IntPtr hAppStart = LoadCursor(IntPtr.Zero, 32650); // IDC_APPSTARTING
                return (ci.hCursor == hWait || ci.hCursor == hAppStart);
            } catch {
                return false;
            }
        }

        public static void PressVk(byte vk) {
            keybd_event(vk, 0, 0, UIntPtr.Zero);
            System.Threading.Thread.Sleep(25);
            keybd_event(vk, 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
        }

        public static void Hotkey(byte[] vks) {
            for (int i = 0; i < vks.Length; i++) {
                keybd_event(vks[i], 0, 0, UIntPtr.Zero);
                System.Threading.Thread.Sleep(15);
            }
            for (int i = vks.Length - 1; i >= 0; i--) {
                keybd_event(vks[i], 0, KEYEVENTF_KEYUP, UIntPtr.Zero);
                System.Threading.Thread.Sleep(15);
            }
        }
    }
}
'@
    }

    function WLog([string]$Msg, [string]$Lvl = 'info') {
        $ts = (Get-Date).ToString('HH:mm:ss')
        Write-Host "[$ts] $Msg"
        $State.LastMessage = $Msg
        if ($Lvl -eq 'error') { $State.LastError = $Msg }
        [void]$State.Logs.Add(@{ ts = $ts; level = $Lvl; msg = $Msg })
        while ($State.Logs.Count -gt 200) { $State.Logs.RemoveAt(0) }
    }

    function Convert-JsonObjToPsObject($Obj) {
        if ($null -eq $Obj) { return $null }
        if ($Obj -is [System.Collections.IDictionary]) {
            $ht = @{}
            foreach ($k in $Obj.Keys) { $ht[[string]$k] = Convert-JsonObjToPsObject $Obj[$k] }
            return (New-Object PSObject -Property $ht)
        }
        if ($Obj -is [System.Collections.IEnumerable] -and -not ($Obj -is [string])) {
            $arr = @()
            foreach ($item in $Obj) { $arr += ,(Convert-JsonObjToPsObject $item) }
            return $arr
        }
        return $Obj
    }
    function ConvertTo-JsonSafe($Obj) {
        if (Get-Command ConvertTo-Json -ErrorAction SilentlyContinue) { return ($Obj | ConvertTo-Json -Depth 6 -Compress) }
        Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $ser.MaxJsonLength = 16777216
        return $ser.Serialize($Obj)
    }
    function ConvertFrom-JsonSafe([string]$JsonText) {
        if (-not $JsonText) { return $null }
        if (Get-Command ConvertFrom-Json -ErrorAction SilentlyContinue) { return ($JsonText | ConvertFrom-Json) }
        Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $ser.MaxJsonLength = 16777216
        return (Convert-JsonObjToPsObject ($ser.DeserializeObject($JsonText)))
    }
    function Invoke-HttpPostJson([string]$Url, [string]$BodyJson, [int]$TimeoutSec) {
        if (Get-Command Invoke-RestMethod -ErrorAction SilentlyContinue) {
            return (Invoke-RestMethod -Uri $Url -Method Post -ContentType 'text/plain; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($BodyJson)) -TimeoutSec $TimeoutSec -MaximumRedirection 5)
        }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Method = 'POST'; $req.ContentType = 'text/plain; charset=utf-8'; $req.ContentLength = $bytes.Length
        $req.Timeout = $TimeoutSec * 1000; $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.AllowAutoRedirect = $true; $req.MaximumAutomaticRedirections = 5
        $rs = $req.GetRequestStream(); try { $rs.Write($bytes, 0, $bytes.Length) } finally { $rs.Close() }
        $rp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($rp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $t = $sr.ReadToEnd(); $sr.Close()
            try { return (ConvertFrom-JsonSafe $t) } catch { return $t }
        } finally { $rp.Close() }
    }

    function Sleep-Interruptible([double]$Seconds) {
        $msTotal = [int][Math]::Max(50, $Seconds * 1000)
        $elapsed = 0
        while ($elapsed -lt $msTotal) {
            if ($State.Stop) { return $false }
            $chunk = [Math]::Min(100, $msTotal - $elapsed)
            Start-Sleep -Milliseconds $chunk
            $elapsed += $chunk
        }
        return (-not $State.Stop)
    }

    function Resolve-WinPath([string]$Raw) {
        $p = ([string]$Raw).Trim().Trim('"').Trim("'")
        if (-not $p) { return '' }
        if ($p -match '^(?i)desktop[\\/](.+)$') {
            $desk = [Environment]::GetFolderPath('Desktop')
            $p = Join-Path $desk $Matches[1]
        }
        return [Environment]::ExpandEnvironmentVariables($p)
    }

    function Set-ClipUnicode([string]$Text) {
        if ($null -eq $Text -or $Text -eq '') { return }
        [System.Windows.Forms.Clipboard]::SetText([string]$Text)
    }

    function Paste-Text([string]$Text) {
        if ($null -eq $Text -or $Text -eq '') { return }
        Set-ClipUnicode $Text
        Start-Sleep -Milliseconds 40
        [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x56)) # Ctrl+V
    }

    function Get-VkCode([string]$Tok) {
        $k = ($Tok -replace '\([^)]*\)', '').Trim().ToLower()
        $map = @{
            'ctrl' = 0x11; 'control' = 0x11
            'alt' = 0x12; 'shift' = 0x10; 'win' = 0x5B; 'windows' = 0x5B
            'tab' = 0x09; 'enter' = 0x0D; 'return' = 0x0D; 'esc' = 0x1B; 'escape' = 0x1B
            'space' = 0x20; 'del' = 0x2E; 'delete' = 0x2E; 'backspace' = 0x08
            'home' = 0x24; 'end' = 0x23; 'pgup' = 0x21; 'pageup' = 0x21; 'pgdn' = 0x22; 'pagedown' = 0x22
            'up' = 0x26; 'down' = 0x28; 'left' = 0x25; 'right' = 0x27
            'mũi tên lên' = 0x26; 'mũi tên ↓' = 0x28; 'mũi tên xuống' = 0x28
            'mũi tên ↑' = 0x26; 'mũi tên trái' = 0x25; 'mũi tên ←' = 0x25
            'mũi tên phải' = 0x27; 'mũi tên →' = 0x27
            'mui ten len' = 0x26; 'mui ten xuong' = 0x28
            'mui ten trai' = 0x25; 'mui ten phai' = 0x27
            'f1' = 0x70; 'f2' = 0x71; 'f3' = 0x72; 'f4' = 0x73; 'f5' = 0x74; 'f6' = 0x75
            'f7' = 0x76; 'f8' = 0x77; 'f9' = 0x78; 'f10' = 0x79; 'f11' = 0x7A; 'f12' = 0x7B
            'prtsc' = 0x2C; 'printscreen' = 0x2C
        }
        if ($map.ContainsKey($k)) { return [byte]$map[$k] }
        if ($k.Length -eq 1) {
            $ch = [char]::ToUpperInvariant($k[0])
            $code = [int]$ch
            if (($code -ge 48 -and $code -le 57) -or ($code -ge 65 -and $code -le 90)) {
                return [byte]$code
            }
        }
        return [byte]0
    }

    function Send-ParsedKey([string]$Detail, [int]$Qty) {
        $raw = ($Detail -replace '\([^)]*\)', '').Trim()
        if ($raw -match '\+') {
            $parts = $raw -split '\+' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
            $vks = @()
            foreach ($p in $parts) {
                $vk = Get-VkCode $p
                if ($vk -gt 0) { $vks += $vk }
            }
            if ($vks.Count -gt 0) {
                for ($n = 0; $n -lt $Qty; $n++) {
                    if ($State.Stop) { return }
                    [DuongKaka.Win32]::Hotkey([byte[]]$vks)
                    Start-Sleep -Milliseconds 40
                }
                return
            }
        }
        $singleVk = Get-VkCode $raw
        if ($singleVk -eq 0) {
            if ($raw -match '(?i)(f1[0-2]|f[1-9])') { $singleVk = Get-VkCode $Matches[1] }
        }
        if ($singleVk -gt 0) {
            for ($n = 0; $n -lt $Qty; $n++) {
                if ($State.Stop) { return }
                [DuongKaka.Win32]::PressVk($singleVk)
                Start-Sleep -Milliseconds 40
            }
        }
    }

    function Open-AppTarget([string]$Target) {
        $t = ([string]$Target).Trim()
        $low = $t.ToLower()
        $aliases = @{
            'sap' = 'C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe'
            'saplogon' = 'C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe'
            'sap gui' = 'C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe'
            'notepad' = 'notepad.exe'; 'ghi chú' = 'notepad.exe'; 'ghi chu' = 'notepad.exe'
            'calc' = 'calc.exe'; 'calculator' = 'calc.exe'; 'máy tính' = 'calc.exe'; 'may tinh' = 'calc.exe'
            'paint' = 'mspaint.exe'; 'mspaint' = 'mspaint.exe'; 'explorer' = 'explorer.exe'
            'cmd' = 'cmd.exe'; 'powershell' = 'powershell.exe'; 'taskmgr' = 'taskmgr.exe'
            'chrome' = 'chrome.exe'; 'google chrome' = 'chrome.exe'; 'edge' = 'msedge.exe'; 'coccoc' = 'browser.exe'
            'excel' = 'excel.exe'; 'file excel' = 'excel.exe'; 'bảng tính' = 'excel.exe'; 'bang tinh' = 'excel.exe'; 'word' = 'winword.exe'
        }
        $resolved = if ($aliases.ContainsKey($low)) { $aliases[$low] } else { Resolve-WinPath $t }
        try {
            Start-Process -FilePath $resolved
        } catch {
            if ($resolved -eq 'chrome.exe' -or $resolved -eq 'browser.exe') {
                WLog "Khong thay $resolved - thu mo Microsoft Edge..." 'warn'
                Start-Process -FilePath 'msedge.exe'
            } else {
                throw
            }
        }
    }

    function Upload-ExcelToGgs($Url, $SheetId, $Mode, $XlsxPath, $Secret, $SheetName = '') {
        if (-not $Url) {
            WLog 'Chua nhap URL Web App Apps Script - bo qua buoc day GGS.' 'warn'
            return
        }
        $resolved = Resolve-WinPath $XlsxPath
        if (-not (Test-Path $resolved)) {
            throw "Khong tim thay file du lieu: $resolved"
        }
        $skipHeader = ($Mode -ne 'replace_all')
        $ext = [System.IO.Path]::GetExtension($resolved).ToLowerInvariant()
        $rows = @()
        if ($ext -eq '.csv' -or $ext -eq '.tsv' -or $ext -eq '.txt') {
            $delim = if ($ext -eq '.tsv') { "`t" } else { ',' }
            $lines = Get-Content -LiteralPath $resolved -Encoding UTF8
            $idx = 0
            foreach ($line in $lines) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                if ($skipHeader -and $idx -eq 0) { $idx++; continue }
                $rows += ,($line -split $delim)
                $idx++
            }
        } else {
            $excel = $null
            $wb = $null
            try {
                $excel = New-Object -ComObject Excel.Application
                $excel.Visible = $false
                $excel.DisplayAlerts = $false
                $wb = $excel.Workbooks.Open($resolved, $null, $true)
                $ws = $wb.Worksheets.Item(1)
                $used = $ws.UsedRange
                $vals = $used.Value2
                $rMax = $used.Rows.Count
                $cMax = $used.Columns.Count
                $startR = if ($skipHeader) { 2 } else { 1 }
                if ($rMax -ge $startR) {
                    for ($r = $startR; $r -le $rMax; $r++) {
                        $rowArr = New-Object object[] $cMax
                        $hasVal = $false
                        for ($c = 1; $c -le $cMax; $c++) {
                            $v = if ($vals -is [object[,]]) { $vals[$r, $c] } else { $vals }
                            if ($null -ne $v -and ([string]$v).Trim() -ne '') { $hasVal = $true }
                            $rowArr[$c - 1] = if ($null -eq $v) { '' } else { $v }
                        }
                        if ($hasVal) { $rows += ,$rowArr }
                    }
                }
            } finally {
                if ($wb) { $wb.Close($false) | Out-Null; [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wb) }
                if ($excel) {
                    $excel.Quit()
                    [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($excel)
                }
                [GC]::Collect()
            }
        }
        $body = ConvertTo-JsonSafe @{
            sheetId   = $SheetId
            sheetName = [string]$SheetName
            mode      = if ($Mode) { $Mode } else { 'clear_keep_header' }
            secret    = [string]$Secret
            rows      = $rows
        }
        $resp = Invoke-HttpPostJson $Url $body 30
        if ($resp -is [string]) {
            throw "Apps Script khong tra ve JSON (kiem tra Deploy Web app: Execute as Me, Access Anyone)."
        }
        if (-not $resp.ok) {
            throw "Apps Script tra loi: $($resp.error)"
        }
        WLog "Da ghi $($resp.written) dong len Google Sheet ($($resp.sheet))." 'ok'
        return $resp
    }

    $ExcelCtx = @{ App = $null; Wb = $null; Path = ''; Created = $false; Visible = $false }

    function Get-CleanSheetName([string]$Name) {
        $n = ($Name -replace '[\\/\?\*\[\]:]', '_').Trim()
        if ($n.Length -gt 31) { $n = $n.Substring(0, 31) }
        return $n
    }

    function Release-ExcelCom {
        param([bool]$CloseHiddenOnly = $true)
        try {
            if ($ExcelCtx.Wb -and (-not $CloseHiddenOnly -or -not $ExcelCtx.Visible)) {
                $ExcelCtx.Wb.Close($false) | Out-Null
            }
        } catch {}
        try {
            if ($ExcelCtx.App -and $ExcelCtx.Created -and (-not $CloseHiddenOnly -or -not $ExcelCtx.Visible)) {
                $ExcelCtx.App.Quit()
            }
        } catch {}
        if ($ExcelCtx.Wb) { try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ExcelCtx.Wb) } catch {} }
        if ($ExcelCtx.App) { try { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ExcelCtx.App) } catch {} }
        $ExcelCtx.Wb = $null; $ExcelCtx.App = $null; $ExcelCtx.Created = $false; $ExcelCtx.Visible = $false
        [GC]::Collect()
    }

    function Save-ExcelWorkbook($Wb) {
        if (-not $Wb) { return '' }
        if ($Wb.Path) {
            $Wb.Save()
            $ExcelCtx.Path = [string]$Wb.FullName
            return $ExcelCtx.Path
        }
        $desk = [Environment]::GetFolderPath('Desktop')
        $outPath = Join-Path $desk ("duongkaka_excel_{0}.xlsx" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $Wb.SaveAs($outPath)
        $ExcelCtx.Path = $outPath
        return $outPath
    }

    function Ensure-ExcelWorkbook {
        param([string]$FilePath, [bool]$ShowWindow = $false)
        $explicitPath = if ($FilePath) { Resolve-WinPath $FilePath } else { '' }

        # Nếu không truyền đường dẫn cụ thể: ưu tiên workbook đang thao tác trong phiên hiện tại
        if (-not $explicitPath -and $ExcelCtx.Wb) {
            if ($ShowWindow -and $ExcelCtx.App) {
                $ExcelCtx.App.Visible = $true
                $ExcelCtx.Visible = $true
            }
            return $ExcelCtx.Wb
        }

        $target = if ($explicitPath) { $explicitPath } elseif ($ExcelCtx.Path) { Resolve-WinPath $ExcelCtx.Path } else { '' }

        if ($target -and $ExcelCtx.Wb -and ($ExcelCtx.Path -ieq $target)) {
            if ($ShowWindow -and $ExcelCtx.App) {
                $ExcelCtx.App.Visible = $true
                $ExcelCtx.Visible = $true
            }
            return $ExcelCtx.Wb
        }

        if ($ExcelCtx.Wb -and $target) {
            try { [void](Save-ExcelWorkbook $ExcelCtx.Wb) } catch {}
            Release-ExcelCom -CloseHiddenOnly $true
        }

        $app = $null
        $wb = $null
        try {
            $app = [System.Runtime.InteropServices.Marshal]::GetActiveObject('Excel.Application')
            if ($target) {
                foreach ($openWb in $app.Workbooks) {
                    if ($openWb.FullName -ieq $target) {
                        $wb = $openWb
                        $ExcelCtx.Created = $false
                        $ExcelCtx.Visible = [bool]$app.Visible
                        break
                    }
                }
            } elseif ($app.Workbooks.Count -gt 0) {
                $wb = $app.ActiveWorkbook
                if (-not $wb) { $wb = $app.Workbooks.Item(1) }
                $ExcelCtx.Created = $false
                $ExcelCtx.Visible = [bool]$app.Visible
                if ($wb.Path) { $target = [string]$wb.FullName }
            }
        } catch {}

        if (-not $wb) {
            if (-not $app) {
                $app = New-Object -ComObject Excel.Application
                $ExcelCtx.Created = $true
            }
            $app.DisplayAlerts = $false
            $app.Visible = $ShowWindow
            $ExcelCtx.Visible = $ShowWindow
            if ($target -and (Test-Path -LiteralPath $target)) {
                $wb = $app.Workbooks.Open($target)
            } elseif ($target) {
                $dir = Split-Path -Parent $target
                if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                $wb = $app.Workbooks.Add()
                $wb.SaveAs($target)
                WLog "Da tao file Excel moi: $target" 'ok'
            } else {
                $wb = $app.Workbooks.Add()
                $app.Visible = $true
                $ExcelCtx.Visible = $true
                WLog 'Da mo file Excel moi (chua luu duong dan).' 'ok'
            }
        } elseif ($ShowWindow -and $app) {
            $app.Visible = $true
            $ExcelCtx.Visible = $true
        }

        $ExcelCtx.App = $app
        $ExcelCtx.Wb = $wb
        $ExcelCtx.Path = $target
        return $wb
    }

    function Find-ExcelSheet($Wb, [string]$SheetRef) {
        $ref = ([string]$SheetRef).Trim()
        if (-not $ref) { return $Wb.ActiveSheet }
        if ($ref -match '^\d+$') {
            $idx = [int]$ref
            if ($idx -ge 1 -and $idx -le $Wb.Worksheets.Count) { return $Wb.Worksheets.Item($idx) }
            throw "Khong co sheet thu $idx (file co $($Wb.Worksheets.Count) sheet)."
        }
        foreach ($ws in $Wb.Worksheets) {
            if ($ws.Name -ieq $ref) { return $ws }
        }
        throw "Khong tim thay sheet '$ref'."
    }

    function Invoke-ExcelStep($Step) {
        $action = ([string]$(if ($Step.action) { $Step.action } else { $Step.value })).Trim().ToLower()
        $fileArg = [string]$Step.file
        $sheetArg = [string]$Step.sheet
        $newName = Get-CleanSheetName ([string]$Step.newName)
        $cellArg = ([string]$Step.cell).Trim()
        $textArg = [string]$Step.text
        $keepHeader = if ($null -ne $Step.keepHeader) { [bool]$Step.keepHeader } else { $true }

        if ($action -eq 'open_file') {
            $wb = Ensure-ExcelWorkbook -FilePath $fileArg -ShowWindow $true
            WLog "Da mo Excel qua COM: $($ExcelCtx.Path) (sheet: $($wb.ActiveSheet.Name))" 'ok'
            return
        }

        $wb = Ensure-ExcelWorkbook -FilePath $fileArg -ShowWindow $ExcelCtx.Visible

        switch ($action) {
            'rename_sheet' {
                if (-not $newName) { throw 'Thieu ten sheet moi (newName).' }
                $ws = Find-ExcelSheet $wb $sheetArg
                $old = $ws.Name
                if ($old -ieq $newName) { WLog "Sheet '$old' da mang ten nay." 'info'; return }
                foreach ($other in $wb.Worksheets) {
                    if ($other.Name -ieq $newName) { throw "Ten sheet '$newName' da ton tai." }
                }
                $ws.Name = $newName
                WLog "Da doi ten sheet '$old' -> '$newName'." 'ok'
            }
            'add_sheet' {
                $targetName = if ($newName) { $newName } elseif ($sheetArg) { Get-CleanSheetName $sheetArg } else { '' }
                foreach ($other in $wb.Worksheets) {
                    if ($targetName -and ($other.Name -ieq $targetName)) {
                        $other.Activate()
                        WLog "Sheet '$targetName' da ton tai - da chuyen sang sheet nay." 'info'
                        return
                    }
                }
                $newWs = $wb.Worksheets.Add([Type]::Missing, $wb.Worksheets.Item($wb.Worksheets.Count))
                if ($targetName) { $newWs.Name = $targetName }
                $newWs.Activate()
                WLog "Da tao sheet moi '$($newWs.Name)'." 'ok'
            }
            'delete_sheet' {
                if ($wb.Worksheets.Count -le 1) { throw 'Khong the xoa sheet cuoi cung trong file Excel.' }
                $ws = Find-ExcelSheet $wb $sheetArg
                $delName = $ws.Name
                $ExcelCtx.App.DisplayAlerts = $false
                $ws.Delete()
                WLog "Da xoa sheet '$delName'." 'ok'
            }
            'select_sheet' {
                $ws = Find-ExcelSheet $wb $sheetArg
                $ws.Activate()
                WLog "Da chuyen sang sheet '$($ws.Name)'." 'ok'
            }
            'copy_sheet' {
                $ws = Find-ExcelSheet $wb $sheetArg
                $ws.Copy([Type]::Missing, $wb.Worksheets.Item($wb.Worksheets.Count))
                $copied = $wb.Worksheets.Item($wb.Worksheets.Count)
                if ($newName) {
                    foreach ($other in $wb.Worksheets) {
                        if ($other.Name -ieq $newName) { throw "Ten sheet '$newName' da ton tai." }
                    }
                    $copied.Name = $newName
                }
                WLog "Da nhan ban sheet '$($ws.Name)' -> '$($copied.Name)'." 'ok'
            }
            'write_cell' {
                if (-not $cellArg) { throw 'Thieu dia chi o Excel (vd: A1).' }
                $ws = Find-ExcelSheet $wb $sheetArg
                $ws.Range($cellArg).Value2 = $textArg
                WLog "Da ghi '$textArg' vao o $cellArg (sheet '$($ws.Name)')." 'ok'
            }
            'clear_sheet' {
                $ws = Find-ExcelSheet $wb $sheetArg
                $used = $ws.UsedRange
                if ($keepHeader -and $used.Rows.Count -gt 1) {
                    $ws.Range($ws.Cells.Item(2, 1), $ws.Cells.Item($used.Rows.Count, $used.Columns.Count)).ClearContents() | Out-Null
                    WLog "Da xoa noi dung sheet '$($ws.Name)' (giu dong tieu de)." 'ok'
                } elseif (-not $keepHeader) {
                    $ws.Cells.ClearContents() | Out-Null
                    WLog "Da xoa toan bo sheet '$($ws.Name)'." 'ok'
                }
            }
            'autofit' {
                $ws = Find-ExcelSheet $wb $sheetArg
                $ws.Columns.AutoFit() | Out-Null
                WLog "Da can chinh do rong cot sheet '$($ws.Name)'." 'ok'
            }
            'save_file' {
                $savedPath = Save-ExcelWorkbook $wb
                WLog "Da luu file Excel: $savedPath" 'ok'
            }
            'close_excel' {
                $savedPath = Save-ExcelWorkbook $wb
                WLog "Da luu va dong file Excel: $savedPath" 'ok'
                Release-ExcelCom -CloseHiddenOnly $false
                $ExcelCtx.Path = ''
            }
            default {
                throw "Khong ho tro thao tac Excel: '$action'."
            }
        }
    }

    function Find-SapSession([string]$PreferConn = '') {
        try {
            $sapGui = [Microsoft.VisualBasic.Interaction]::GetObject('SAPGUI')
            if (-not $sapGui) { return $null }
            $engine = $sapGui.GetScriptingEngine()
            if (-not $engine -or $engine.Children.Count -lt 1) { return $null }
            $fgHwnd = [DuongKaka.Win32]::GetForegroundWindow()
            $fgTitle = [DuongKaka.Win32]::GetActiveTitle($fgHwnd)
            $fallback = $null
            for ($c = 0; $c -lt $engine.Children.Count; $c++) {
                $conn = $engine.Children($c)
                if (-not $conn) { continue }
                $desc = ''
                try { $desc = [string]$conn.Description } catch {}
                for ($s = 0; $s -lt $conn.Children.Count; $s++) {
                    $sess = $conn.Children($s)
                    if (-not $sess) { continue }
                    if (-not $fallback) { $fallback = $sess }
                    if ($PreferConn -and $desc -like "*$PreferConn*") { return $sess }
                    try {
                        $wt = [string]$sess.ActiveWindow.Text
                        if ($fgTitle -and $wt -and ($fgTitle -like "*$wt*")) { return $sess }
                    } catch {}
                }
            }
            return $fallback
        } catch {
            return $null
        }
    }

    function Get-SapScriptingState {
        try {
            $sess = Find-SapSession ''
            if (-not $sess) { return $null }
            $sbar = ''
            $sbarType = ''
            try {
                $sb = $sess.findById('wnd[0]/sbar', $false)
                if ($sb) {
                    $sbarType = [string]$sb.MessageType
                    $sbar = [string]$sb.Text
                }
            } catch {}
            return @{
                ok       = $true
                busy     = [bool]$sess.Busy
                tx       = [string]$sess.Info.Transaction
                title    = [string]$sess.ActiveWindow.Text
                sbarType = $sbarType
                sbarText = $sbar
            }
        } catch {
            return $null
        }
    }

    function Get-WaitSnapshot {
        $hwnd = [DuongKaka.Win32]::GetForegroundWindow()
        $title = [DuongKaka.Win32]::GetActiveTitle($hwnd)
        return @{
            hwnd  = $hwnd
            title = $title
            sap   = (Get-SapScriptingState)
        }
    }

    function Test-SmartWaitStep([string]$StepType, [string]$Detail, [string]$Val, [string]$WaitMode, [bool]$GlobalSmart) {
        if ($WaitMode -eq 'fixed') { return $false }
        if ($WaitMode -in @('smart', 'title')) { return $true }
        if (-not $GlobalSmart) { return $false }
        if ($StepType -in @('Đăng nhập', 'Xuất Excel', 'Mở cửa sổ SAP mới')) { return $true }
        if ($StepType -like 'Chọn phím*' -or $StepType -like 'Phím*') {
            $k = "$Val $Detail"
            return ($k -match '(?i)\b(f8|enter|f3|f12|f9|f7|shift\+f5|alt\+f4|ctrl\+f9|ctrl\+shift\+f7)\b')
        }
        if ($StepType -eq 'Chờ màn hình') {
            return ($Detail -match '(?i)(sap|chuyển|chuyen|load|xong|màn hình|man hinh|cửa sổ|cua so)')
        }
        return $false
    }

    function Wait-ForSapReady($Before, [double]$TimeoutSec = 60, [string]$TargetTitle = '', [double]$MinSec = 0.4) {
        if ($TimeoutSec -lt 5) { $TimeoutSec = 60 }
        if ($MinSec -lt 0.25) { $MinSec = 0.25 }
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $sawBusy = $false
        $sawChange = $false
        $idleStreak = 0
        if (-not (Sleep-Interruptible 0.3)) { return $false }

        while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
            if ($State.Stop) { return $false }
            $elapsed = $sw.Elapsed.TotalSeconds
            $hwnd = [DuongKaka.Win32]::GetForegroundWindow()
            $title = [DuongKaka.Win32]::GetActiveTitle($hwnd)
            $busyCur = [DuongKaka.Win32]::IsBusyCursor()
            $hung = $false
            if ($hwnd -ne [IntPtr]::Zero) {
                try { $hung = [DuongKaka.Win32]::IsHungAppWindow($hwnd) } catch {}
            }
            $sap = Get-SapScriptingState

            if ($sap) {
                if ($sap.busy) { $sawBusy = $true }
                if ($Before -and $Before.sap) {
                    if ($sap.tx -ne $Before.sap.tx -or $sap.title -ne $Before.sap.title) { $sawChange = $true }
                    if ($sap.sbarText -and ($sap.sbarText -ne $Before.sap.sbarText) -and ($sap.sbarType -in @('E', 'A'))) {
                        WLog "[CANH BAO SAP] StatusBar $($sap.sbarType): $($sap.sbarText)" 'warn'
                        return $false
                    }
                }
                $tMatch = $true
                if ($TargetTitle) {
                    $tMatch = ($sap.title -like "*$TargetTitle*" -or $sap.tx -like "*$TargetTitle*" -or $title -like "*$TargetTitle*")
                }
                if (-not $sap.busy -and -not $busyCur -and -not $hung -and $tMatch) {
                    $idleStreak++
                    if ($elapsed -ge $MinSec -and (($sawBusy -and $idleStreak -ge 2) -or ($sawChange -and $idleStreak -ge 2) -or ($TargetTitle -and $idleStreak -ge 2) -or $idleStreak -ge 8)) {
                        WLog ("SAP san sang sau {0:N1}s [Tx={1} | {2}]" -f $elapsed, $sap.tx, $sap.title) 'ok'
                        return $true
                    }
                } else {
                    $idleStreak = 0
                }
            } else {
                if ($busyCur -or $hung) { $sawBusy = $true }
                if ($Before -and ($title -ne $Before.title -or $hwnd -ne $Before.hwnd)) { $sawChange = $true }
                $winMatch = $true
                if ($TargetTitle) { $winMatch = ($title -like "*$TargetTitle*") }
                if (-not $busyCur -and -not $hung -and $winMatch) {
                    $idleStreak++
                    if ($elapsed -ge $MinSec -and (($sawChange -and $idleStreak -ge 3) -or ($sawBusy -and $idleStreak -ge 3) -or ($TargetTitle -and $idleStreak -ge 2) -or $idleStreak -ge 18)) {
                        WLog ("Man hinh san sang sau {0:N1}s [{1}]" -f $elapsed, $title) 'ok'
                        return $true
                    }
                } else {
                    $idleStreak = 0
                }
            }
            if (-not (Sleep-Interruptible 0.18)) { return $false }
        }
        WLog "[CANH BAO] Het thoi gian cho SAP ($TimeoutSec s) - tiep tuc buoc ke tiep." 'warn'
        return $false
    }

    function Wait-ForFileReady([string]$FilePath, [double]$TimeoutSec = 60) {
        if (-not $FilePath) { return $false }
        if ($TimeoutSec -lt 5) { $TimeoutSec = 60 }
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $lastSize = -1
        $stable = 0
        while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
            if ($State.Stop) { return $false }
            if (Test-Path $FilePath) {
                try {
                    $fi = Get-Item $FilePath -ErrorAction Stop
                    if ($fi.Length -gt 0) {
                        $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
                        $fs.Close()
                        if ($fi.Length -eq $lastSize) {
                            $stable++
                            if ($stable -ge 2) {
                                WLog ("File xuat da san sang ({0} byte) sau {1:N1}s: {2}" -f $fi.Length, $sw.Elapsed.TotalSeconds, $FilePath) 'ok'
                                return $true
                            }
                        } else {
                            $lastSize = $fi.Length
                            $stable = 0
                        }
                    }
                } catch {
                    $stable = 0
                }
            }
            if (-not (Sleep-Interruptible 0.3)) { return $false }
        }
        WLog "[CANH BAO] Het thoi gian cho file xuat: $FilePath" 'warn'
        return $false
    }

    $State.Running = $true
    $State.CurrentStep = 0
    $State.LastError = ''
    try {
        $p = ConvertFrom-JsonSafe $PayloadJson
        $steps = @($p.steps)
        $State.TotalSteps = $steps.Count
        WLog "Bat dau thuc thi $($steps.Count) buoc tren Windows..." 'ok'

        $sapPath = if ($p.sapPath) { [string]$p.sapPath } else { 'C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe' }
        $excelPath = if ($p.excelPath) { [string]$p.excelPath } else { 'D:\SAP\TEST.xlsx' }
        $globalSmartWait = if ($null -ne $p.smartWait) { [bool]$p.smartWait } else { $true }
        $defaultTimeoutSec = if ($p.timeoutSec -and [double]$p.timeoutSec -ge 10) { [double]$p.timeoutSec } else { 60 }
        $hasExcelActions = (@($steps | Where-Object { [string]$_.type -eq 'Thao tác Excel' })).Count -gt 0
        $justOpenedBrowser = $false

        for ($i = 0; $i -lt $steps.Count; $i++) {
            if ($State.Stop) {
                WLog 'Da dung theo lenh nguoi dung.' 'warn'
                break
            }
            $State.CurrentStep = $i + 1
            $s = $steps[$i]
            $stype = [string]$s.type
            $detail = [string]$s.detail
            $val = [string]$s.value
            $waitMode = if ($s.waitMode) { ([string]$s.waitMode).ToLower() } else { 'auto' }
            $waitTitle = if ($s.waitTitle) { [string]$s.waitTitle } else { '' }
            $stepTimeoutSec = if ($s.maxWaitSec -and [double]$s.maxWaitSec -ge 5) { [double]$s.maxWaitSec } else { $defaultTimeoutSec }
            $qty = if ($s.qty -and [int]$s.qty -gt 0) { [int]$s.qty } else { 1 }
            $sec = 0.8
            if ($s.delay -match '([\d.]+)') {
                $sec = [double]$Matches[1]
                if ($s.delay -match '(?i)ms') { $sec = $sec / 1000.0 }
            }
            $useSmart = Test-SmartWaitStep $stype $detail $val $waitMode $globalSmartWait
            $beforeWait = if ($useSmart) { Get-WaitSnapshot } else { $null }

            WLog "Buoc $($i + 1)/$($steps.Count): [$stype] $detail (x$qty)$(if ($useSmart) { ' [SmartWait]' } else { '' })"

            switch -Wildcard ($stype) {
                'Đăng nhập' {
                    $stepMode = ([string]$(if ($s.mode) { $s.mode } elseif ($p.mode) { $p.mode } else { 'sap' })).Trim().ToLower()
                    $prof = $null
                    if ($p.credentialsByMode -and $p.credentialsByMode.$stepMode) {
                        $prof = $p.credentialsByMode.$stepMode
                    }
                    $overrideProf = [bool]$s.overrideProfile
                    $loginPath = [string]$(if ($overrideProf -and $s.sapPath) { $s.sapPath } elseif ($prof -and $prof.sapPath) { $prof.sapPath } elseif ($s.sapPath) { $s.sapPath } else { $sapPath })
                    $loginUser = [string]$(if ($overrideProf -and $s.user) { $s.user } elseif ($prof -and $prof.user) { $prof.user } elseif ($s.user) { $s.user } else { $p.user })
                    $loginPass = [string]$(if ($prof -and $prof.pass) { $prof.pass } else { $p.pass })
                    $loginConn = [string]$(if ($overrideProf -and $s.connection) { $s.connection } elseif ($prof -and $null -ne $prof.connection -and ([string]$prof.connection -ne '')) { $prof.connection } elseif ($s.connection) { $s.connection } else { $p.connection })
                    $loginClient = [string]$(if ($overrideProf -and $s.client) { $s.client } elseif ($prof -and $null -ne $prof.client -and ([string]$prof.client -ne '')) { $prof.client } elseif ($s.client) { $s.client } else { $p.client })
                    $modeLabel = if ($stepMode -eq 'zwms') { 'ZWMS' } else { 'SAP chuan' }
                    WLog "Dang nhap thong minh [$modeLabel] User=$loginUser$(if ($loginConn) { " | Conn=$loginConn" })$(if ($loginClient) { " | Client=$loginClient" })" 'info'

                    # 1. Kiem tra neu session SAP/ZWMS da dang nhap san thi bo qua
                    $sess = Find-SapSession $loginConn
                    if ($sess -and ($loginPath -notmatch '^https?://')) {
                        $chkUser = $null
                        try { $chkUser = $sess.findById('wnd[0]/usr/txtRSYST-BNAME', $false) } catch {}
                        if (-not $chkUser) {
                            $txNow = ''
                            try { $txNow = [string]$sess.Info.Transaction } catch {}
                            WLog "[$modeLabel] Da dang nhap san (Tx=$txNow) - bo qua buoc dien User/Pass." 'ok'
                            continue
                        }
                    }

                    # 2. Mo web hoac SAP Logon va cho cua so thuc su xuat hien
                    if ($loginPath -match '^https?://') {
                        Start-Process $loginPath
                        if (-not (Sleep-Interruptible $sec)) { break }
                    } elseif (-not $sess) {
                        if (Test-Path $loginPath) {
                            Start-Process -FilePath $loginPath
                        } else {
                            WLog "Khong thay $loginPath, tiep tuc neu ung dung dang mo." 'warn'
                        }
                        # Cho cua so SAP Logon xuat hien (toi da 15s)
                        $logonSw = [System.Diagnostics.Stopwatch]::StartNew()
                        $sawLogon = $false
                        while ($logonSw.Elapsed.TotalSeconds -lt 15 -and -not $State.Stop) {
                            $fgT = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                            if ($fgT -match '(?i)SAP Logon') { $sawLogon = $true; break }
                            if (Find-SapSession $loginConn) { break }
                            if (-not (Sleep-Interruptible 0.25)) { break }
                        }
                        if (-not $sawLogon) { if (-not (Sleep-Interruptible ([Math]::Min($sec, 2.0)))) { break } }

                        $tPrev = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                        if ($loginConn) {
                            [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x46)) # Ctrl+F
                            Start-Sleep -Milliseconds 300
                            Paste-Text $loginConn
                            Start-Sleep -Milliseconds 300
                            [DuongKaka.Win32]::PressVk(0x0D)
                            Start-Sleep -Milliseconds 900
                            # SAP Logon 750+: Enter dau co khi chi loc -> gui Tab + Enter / Enter lan 2 neu van o SAP Logon
                            if ([DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow()) -match '(?i)SAP Logon') {
                                [DuongKaka.Win32]::PressVk(0x09)
                                Start-Sleep -Milliseconds 150
                                [DuongKaka.Win32]::PressVk(0x0D)
                                Start-Sleep -Milliseconds 900
                            }
                            if ([DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow()) -match '(?i)SAP Logon') {
                                [DuongKaka.Win32]::PressVk(0x0D)
                            }
                        } else {
                            # SAP chuan: chi can goi SAP Logon len -> Enter vao ket noi mac dinh
                            WLog "[$modeLabel] Da mo SAP Logon - tu dong nhan Enter vao ket noi mac dinh..." 'info'
                            Start-Sleep -Milliseconds 450
                            [DuongKaka.Win32]::PressVk(0x0D)
                            Start-Sleep -Milliseconds 950
                            if ([DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow()) -match '(?i)SAP Logon') {
                                [DuongKaka.Win32]::PressVk(0x0D)
                            }
                        }
                        # Cho cua so chuyen khoi SAP Logon (toi da 30s)
                        $connSw = [System.Diagnostics.Stopwatch]::StartNew()
                        while ($connSw.Elapsed.TotalSeconds -lt 30 -and -not $State.Stop) {
                            $sess = Find-SapSession $loginConn
                            if ($sess) { break }
                            $tNow = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                            if ($tNow -and ($tNow -notmatch '(?i)SAP Logon') -and ($tNow -ne $tPrev)) { break }
                            if (-not (Sleep-Interruptible 0.25)) { break }
                        }
                        Start-Sleep -Milliseconds 500
                    }

                    # 3. Uu tien dien chinh xac tung o Client/User/Pass qua SAP GUI Scripting COM
                    $waitSessSw = [System.Diagnostics.Stopwatch]::StartNew()
                    while (-not $sess -and $waitSessSw.Elapsed.TotalSeconds -lt 10 -and ($loginPath -notmatch '^https?://') -and -not $State.Stop) {
                        $sess = Find-SapSession $loginConn
                        if ($sess) { break }
                        if (-not (Sleep-Interruptible 0.25)) { break }
                    }

                    if ($sess -and ($loginPath -notmatch '^https?://')) {
                        $fClient = $null; $fUser = $null; $fPass = $null
                        try { $fClient = $sess.findById('wnd[0]/usr/txtRSYST-MANDT', $false) } catch {}
                        try { $fUser = $sess.findById('wnd[0]/usr/txtRSYST-BNAME', $false) } catch {}
                        try { $fPass = $sess.findById('wnd[0]/usr/pwdRSYST-BCODE', $false) } catch {}
                        if ($fUser -and $fPass) {
                            WLog "[$modeLabel] Nhan dien man hinh dang nhap SAP (RSYST) - tu dong dien User/Pass & Enter." 'ok'
                            if ($loginClient -and $fClient) { $fClient.text = $loginClient }
                            if ($loginUser) { $fUser.text = $loginUser }
                            if ($loginPass) { $fPass.text = $loginPass }
                            $loginBefore = Get-WaitSnapshot
                            try { $sess.findById('wnd[0]').sendVKey(0) } catch { [DuongKaka.Win32]::PressVk(0x0D) }
                            [void](Wait-ForSapReady $loginBefore 30 '' 0.8)
                            continue
                        } else {
                            WLog "[$modeLabel] Da o ben trong SAP (khong con o dang nhap RSYST)." 'ok'
                            continue
                        }
                    }

                    # 4. Du phong Win32 (khi tat SAP Scripting hoac dang nhap web ZWMS)
                    $activeTitle = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                    if ($activeTitle -match '(?i)SAP Easy Access') {
                        WLog "[$modeLabel] Da o man hinh SAP Easy Access - bo qua dien User/Pass." 'ok'
                        continue
                    }
                    if (($loginPath -notmatch '^https?://') -and ($activeTitle -match '(?i)SAP Logon')) {
                        WLog "[$modeLabel] Canh bao: van dang o cua so SAP Logon (chua mo duoc ket noi) - dung dien User/Pass de tranh go nham." 'warn'
                        continue
                    }
                    WLog "[$modeLabel] Tu dong dien User/Pass qua Win32 tren cua so: $activeTitle" 'info'
                    if ($loginClient) {
                        Paste-Text $loginClient
                        [DuongKaka.Win32]::PressVk(0x09)
                        Start-Sleep -Milliseconds 180
                    }
                    if ($loginUser) {
                        Paste-Text $loginUser
                        [DuongKaka.Win32]::PressVk(0x09)
                        Start-Sleep -Milliseconds 180
                    }
                    if ($loginPass) {
                        $loginBeforeW = Get-WaitSnapshot
                        Paste-Text $loginPass
                        Start-Sleep -Milliseconds 120
                        [DuongKaka.Win32]::PressVk(0x0D)
                        [void](Wait-ForSapReady $loginBeforeW 30 '' 0.8)
                    }
                }
                'Thao tác Excel' {
                    Invoke-ExcelStep $s
                }
                'Chọn phím*' { Send-ParsedKey $(if ($val) { $val } else { $detail }) $qty }
                'Phím*'      { Send-ParsedKey $(if ($val) { $val } else { $detail }) $qty }
                'Mở ứng dụng' {
                    $appTarget = $(if ($val) { $val } else { $detail })
                    $appLow = ([string]$appTarget).Trim().ToLower()
                    if ($hasExcelActions -and ($appLow -in @('excel', 'file excel', 'excel.exe', 'bảng tính', 'bang tinh'))) {
                        [void](Ensure-ExcelWorkbook -FilePath '' -ShowWindow $true)
                        WLog 'Da mo Excel qua COM (san sang thao tac sheet/o).' 'ok'
                        $justOpenedBrowser = $false
                    } else {
                        Open-AppTarget $appTarget
                        $justOpenedBrowser = ($appLow -in @('chrome', 'edge', 'coccoc', 'google chrome', 'msedge'))
                    }
                }
                'Mở trang web' {
                    $u = ($(if ($val) { $val } else { $detail })).Trim()
                    if ($u -notmatch '^https?://') { $u = 'https://' + $u }
                    Start-Process $u
                    $justOpenedBrowser = $false
                }
                'Mở file / thư mục' {
                    $target = Resolve-WinPath $(if ($val) { $val } else { $detail })
                    $isExcel = $target -match '\.(xlsx|xls|xlsm)$'
                    if ($isExcel -and $hasExcelActions) {
                        [void](Ensure-ExcelWorkbook -FilePath $target -ShowWindow $true)
                        WLog "Da mo Excel truc tiep (khong khoa file): $target" 'ok'
                    } else {
                        if (-not (Test-Path $target)) { throw "Khong tim thay: $target" }
                        Start-Process -FilePath $target
                    }
                    $justOpenedBrowser = $false
                }
                'Gõ văn bản' {
                    $txt = if ($val -ne '') { $val } else { $detail }
                    if ($justOpenedBrowser -and ($txt -match '^(?i)(https?://)?[a-z0-9-]+\.[a-z]{2,}')) {
                        # Tap trung thanh dia chi trinh duyet (Ctrl+L) truoc khi dan URL/ten mien
                        [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x4C))
                        Start-Sleep -Milliseconds 120
                    }
                    $justOpenedBrowser = $false
                    for ($n = 0; $n -lt $qty; $n++) {
                        if ($State.Stop) { break }
                        Paste-Text $txt
                    }
                }
                'Sao chép Clipboard' {
                    $txt = if ($val -ne '') { $val } else { $detail }
                    Set-ClipUnicode $txt
                }
                'Chụp màn hình' {
                    $outImg = Resolve-WinPath $(if ($val) { $val } else { $detail })
                    if (-not $outImg -or $outImg -notmatch '\.(png|jpg|jpeg)$') {
                        $outImg = Join-Path ([Environment]::GetFolderPath('Desktop')) ("duongkaka_shot_{0}.png" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
                    }
                    $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
                    $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
                    $g = [System.Drawing.Graphics]::FromImage($bmp)
                    $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
                    $bmp.Save($outImg, [System.Drawing.Imaging.ImageFormat]::Png)
                    $g.Dispose(); $bmp.Dispose()
                    WLog "Da luu anh man hinh: $outImg" 'ok'
                }
                'Chạy lệnh Windows' {
                    $cmdStr = ($(if ($val) { $val } else { $detail })).Trim()
                    $psi = New-Object System.Diagnostics.ProcessStartInfo
                    $psi.FileName = 'cmd.exe'
                    $psi.Arguments = "/c $cmdStr"
                    $psi.RedirectStandardOutput = $true
                    $psi.RedirectStandardError = $true
                    $psi.UseShellExecute = $false
                    $psi.CreateNoWindow = $true
                    $proc = [System.Diagnostics.Process]::Start($psi)
                    if (-not $proc.WaitForExit(30000)) {
                        try { $proc.Kill() } catch {}
                        throw "Lenh CMD qua thoi gian 30 giay: $cmdStr"
                    }
                    $outTxt = (($proc.StandardOutput.ReadToEnd()) + "`n" + ($proc.StandardError.ReadToEnd())).Trim()
                    if ($outTxt) {
                        $short = if ($outTxt.Length -gt 280) { $outTxt.Substring(0, 280) + '...' } else { $outTxt }
                        WLog "CMD: $short" $(if ($proc.ExitCode -eq 0) { 'ok' } else { 'warn' })
                    }
                }
                'Rê / Click chuột' {
                    $txt = if ($val) { $val } else { $detail }
                    if ($txt -match '(?i)cuộn xuống') {
                        [DuongKaka.Win32]::mouse_event([DuongKaka.Win32]::MOUSEEVENTF_WHEEL, 0, 0, -400 * $qty, [UIntPtr]::Zero)
                    } elseif ($txt -match '(?i)cuộn lên') {
                        [DuongKaka.Win32]::mouse_event([DuongKaka.Win32]::MOUSEEVENTF_WHEEL, 0, 0, 400 * $qty, [UIntPtr]::Zero)
                    } else {
                        $x = 540; $y = 320
                        if ($txt -match '(\d+)\s*,\s*(\d+)') { $x = [int]$Matches[1]; $y = [int]$Matches[2] }
                        [void][DuongKaka.Win32]::SetCursorPos($x, $y)
                        if ($txt -notmatch '(?i)rê') {
                            if ($txt -match '(?i)phải') {
                                [DuongKaka.Win32]::mouse_event([DuongKaka.Win32]::MOUSEEVENTF_RIGHTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                                [DuongKaka.Win32]::mouse_event([DuongKaka.Win32]::MOUSEEVENTF_RIGHTUP, 0, 0, 0, [UIntPtr]::Zero)
                            } else {
                                $clicks = if ($txt -match '(?i)đúp') { 2 } else { 1 }
                                for ($c = 0; $c -lt $clicks; $c++) {
                                    [DuongKaka.Win32]::mouse_event([DuongKaka.Win32]::MOUSEEVENTF_LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
                                    [DuongKaka.Win32]::mouse_event([DuongKaka.Win32]::MOUSEEVENTF_LEFTUP, 0, 0, 0, [UIntPtr]::Zero)
                                    Start-Sleep -Milliseconds 60
                                }
                            }
                        }
                    }
                }
                'Dán List' { Paste-Text ([string]$p.list1) }
                'Chờ màn hình' { }
                'Xuất Excel' {
                    $expDir = ''
                    $expFile = ''
                    if ($s.excelDir) { $expDir = [string]$s.excelDir }
                    if ($s.excelFile) { $expFile = [string]$s.excelFile }
                    if (-not $expDir -or -not $expFile) {
                        $fullCand = $excelPath
                        if ($val -and ($val -match '[\\/]')) { $fullCand = $val }
                        elseif ($detail -match '([A-Za-z]:\\[^\s,;|"]+|Desktop\\[^\s,;|"]+)') { $fullCand = $Matches[1] }
                        $fullCand = Resolve-WinPath $fullCand
                        if (-not $expDir) { $expDir = [System.IO.Path]::GetDirectoryName($fullCand) }
                        if (-not $expFile) { $expFile = [System.IO.Path]::GetFileName($fullCand) }
                    }
                    $expDir = Resolve-WinPath $expDir
                    if (-not $expDir) { $expDir = 'D:\SAP' }
                    if (-not $expDir.EndsWith('\')) { $expDir += '\' }
                    if (-not $expFile) { $expFile = 'TEST.xlsx' }
                    if ($expFile -notmatch '(?i)\.(xlsx|xls|xlsm|csv)$') { $expFile += '.xlsx' }
                    if (-not (Test-Path $expDir)) {
                        New-Item -ItemType Directory -Path $expDir -Force | Out-Null
                    }
                    $outX = Join-Path $expDir $expFile
                    if ($p.deleteOldBeforeExport -and (Test-Path $outX)) { Remove-Item -Force $outX -ErrorAction SilentlyContinue }

                    $exportBefore = Get-WaitSnapshot
                    [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x10, 0x76)) # Ctrl+Shift+F7
                    Start-Sleep -Milliseconds 700
                    $popT = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                    if ($popT -match '(?i)Spreadsheet|Select') {
                        [DuongKaka.Win32]::PressVk(0x0D)
                        Start-Sleep -Milliseconds 700
                    }

                    $usedScripting = $false
                    $sessExp = Find-SapSession ''
                    if ($sessExp) {
                        $oDyPath = $null; $oDyFile = $null
                        try { $oDyPath = $sessExp.findById('wnd[1]/usr/ctxtDY_PATH', $false) } catch {}
                        try { $oDyFile = $sessExp.findById('wnd[1]/usr/ctxtDY_FILENAME', $false) } catch {}
                        if ($oDyPath -and $oDyFile) {
                            WLog "Xuat Excel qua SAP Scripting - Path: $expDir | File: $expFile" 'info'
                            $oDyPath.text = $expDir
                            $oDyFile.text = $expFile
                            $oBtn = $null
                            try { $oBtn = $sessExp.findById('wnd[1]/tbar[0]/btn[0]', $false) } catch {}
                            if ($oBtn) { $oBtn.press() } else { [DuongKaka.Win32]::PressVk(0x0D) }
                            $usedScripting = $true
                        }
                    }

                    if (-not $usedScripting) {
                        WLog "Xuat Excel qua Save As - Path: $expDir | File: $expFile" 'info'
                        $swSave = [System.Diagnostics.Stopwatch]::StartNew()
                        while ($swSave.Elapsed.TotalSeconds -lt 10 -and -not $State.Stop) {
                            $wt = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                            if ($wt -match '(?i)Save|Luu|Lưu|Export') { break }
                            if (-not (Sleep-Interruptible 0.2)) { break }
                        }
                        # Dan Path vao thanh dia chi (Alt+D)
                        [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x44))
                        Start-Sleep -Milliseconds 250
                        Paste-Text $expDir
                        Start-Sleep -Milliseconds 200
                        [DuongKaka.Win32]::PressVk(0x0D)
                        Start-Sleep -Milliseconds 400
                        # Dat ten file vao o File name (Alt+N)
                        [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x4E))
                        Start-Sleep -Milliseconds 200
                        [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x41)) # Ctrl+A
                        Start-Sleep -Milliseconds 100
                        Paste-Text $expFile
                        Start-Sleep -Milliseconds 200
                        [DuongKaka.Win32]::PressVk(0x0D)
                    }

                    Start-Sleep -Milliseconds 700
                    $afterT = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                    if ($afterT -match '(?i)Confirm Save As') { [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x59)) }
                    if ($afterT -match '(?i)SAP GUI Security') { [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x41)) }
                    [void](Wait-ForFileReady $outX $stepTimeoutSec)
                    $ExcelCtx.Path = $outX
                }
                'Chọn file upload' {
                    $upDir = if ($s.uploadDir) { [string]$s.uploadDir } else { 'D:\SAP\UPLOAD\' }
                    $upPat = if ($s.uploadFile) { ([string]$s.uploadFile).Trim() } else { '*.xlsx' }
                    $upPick = if ($s.uploadPick) { ([string]$s.uploadPick).ToLower().Trim() } else { 'latest' }
                    $upTrig = if ($s.uploadTrigger) { ([string]$s.uploadTrigger).ToLower().Trim() } else { 'none' }
                    $upDir = Resolve-WinPath $upDir
                    if (-not $upDir) { $upDir = 'D:\SAP\UPLOAD\' }
                    if (-not $upDir.EndsWith('\')) { $upDir += '\' }
                    if (-not $upPat) { $upPat = '*.*' }

                    $chosenFull = ''
                    $chosenName = ''
                    if ($upPick -eq 'dialog') {
                        $ofd = New-Object System.Windows.Forms.OpenFileDialog
                        $ofd.Title = 'duongkaka auto - Chon file upload len ZWMS'
                        if (Test-Path $upDir) { $ofd.InitialDirectory = $upDir }
                        $ofd.Filter = "Files ($upPat)|$upPat|All Files (*.*)|*.*"
                        if ($ofd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK -or -not $ofd.FileName) {
                            throw 'Nguoi dung da huy chon file upload.'
                        }
                        $chosenFull = $ofd.FileName
                        $upDir = [System.IO.Path]::GetDirectoryName($chosenFull) + '\'
                        $chosenName = [System.IO.Path]::GetFileName($chosenFull)
                    } elseif ($upPat -match '[\*\?]' -or $upPick -eq 'latest' -or $upPick -eq 'first') {
                        if (-not (Test-Path $upDir)) { throw "Khong tim thay thu muc upload: $upDir" }
                        $files = @(Get-ChildItem -Path $upDir -Filter $upPat -File -ErrorAction Stop)
                        if ($files.Count -eq 0) { throw "Khong co file nao khop mau '$upPat' trong: $upDir" }
                        $picked = if ($upPick -eq 'first') {
                            ($files | Sort-Object Name)[0]
                        } else {
                            ($files | Sort-Object LastWriteTime -Descending)[0]
                        }
                        $chosenFull = $picked.FullName
                        $chosenName = $picked.Name
                    } else {
                        $chosenName = $upPat
                        $chosenFull = Join-Path $upDir $upPat
                        if (-not (Test-Path $chosenFull)) { throw "Khong tim thay file upload: $chosenFull" }
                    }

                    WLog "Da chon file upload ZWMS: $chosenFull" 'ok'
                    $ExcelCtx.Path = $chosenFull

                    if ($upTrig -eq 'f4') {
                        [DuongKaka.Win32]::PressVk(0x73) # F4
                        Start-Sleep -Milliseconds 700
                    }

                    $usedScripting = $false
                    $sessUp = Find-SapSession ''
                    if ($sessUp) {
                        $oDyPath = $null; $oDyFile = $null
                        try { $oDyPath = $sessUp.findById('wnd[1]/usr/ctxtDY_PATH', $false) } catch {}
                        try { $oDyFile = $sessUp.findById('wnd[1]/usr/ctxtDY_FILENAME', $false) } catch {}
                        if ($oDyPath -and $oDyFile) {
                            $oDyPath.text = $upDir
                            $oDyFile.text = $chosenName
                            $oBtn = $null
                            try { $oBtn = $sessUp.findById('wnd[1]/tbar[0]/btn[0]', $false) } catch {}
                            if ($oBtn) { $oBtn.press() } else { [DuongKaka.Win32]::PressVk(0x0D) }
                            $usedScripting = $true
                        }
                    }

                    if (-not $usedScripting) {
                        $foundDlg = $false
                        $swDlg = [System.Diagnostics.Stopwatch]::StartNew()
                        while ($swDlg.Elapsed.TotalSeconds -lt 6 -and -not $State.Stop) {
                            $wt = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                            if ($wt -match '(?i)Open|Mở|Choose|Select|Browse|Upload') { $foundDlg = $true; break }
                            if (-not (Sleep-Interruptible 0.2)) { break }
                        }
                        if ($foundDlg) {
                            [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x44)) # Alt+D
                            Start-Sleep -Milliseconds 250
                            Paste-Text $upDir
                            Start-Sleep -Milliseconds 200
                            [DuongKaka.Win32]::PressVk(0x0D)
                            Start-Sleep -Milliseconds 400
                            [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x4E)) # Alt+N
                            Start-Sleep -Milliseconds 200
                            [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x41)) # Ctrl+A
                            Start-Sleep -Milliseconds 100
                            Paste-Text $chosenName
                            Start-Sleep -Milliseconds 200
                            [DuongKaka.Win32]::PressVk(0x0D)
                        } else {
                            [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x41))
                            Start-Sleep -Milliseconds 80
                            Paste-Text $chosenFull
                        }
                    }

                    Start-Sleep -Milliseconds 600
                    $afterUpT = [DuongKaka.Win32]::GetActiveTitle([DuongKaka.Win32]::GetForegroundWindow())
                    if ($afterUpT -match '(?i)SAP GUI Security') { [DuongKaka.Win32]::Hotkey([byte[]]@(0x12, 0x41)) }
                }
                'Mở cửa sổ SAP mới' {
                    $nsMode = ([string]$(if ($s.sessionMode) { $s.sessionMode } elseif ($s.mode) { $s.mode } elseif ($p.mode) { $p.mode } else { 'sap' })).Trim().ToLower()
                    $nsProf = if ($p.credentialsByMode -and $p.credentialsByMode.$nsMode) { $p.credentialsByMode.$nsMode } else { $null }
                    $nsConn = [string]$(if ($s.connection) { $s.connection } elseif ($nsProf -and $nsProf.connection) { $nsProf.connection } else { $p.connection })
                    $rawCode = [string]$(if ($s.sessionTcode) { $s.sessionTcode } elseif ($val) { $val } else { '' })
                    $cleanCode = ($rawCode.Trim() -replace '^/[oOnN]\s*', '').Trim()
                    $cmdTxt = if ($cleanCode) { "/o$cleanCode" } else { '/o' }
                    $nsLbl = if ($nsMode -eq 'zwms') { 'ZWMS' } else { 'SAP chuan' }
                    WLog "Mo cua so moi [$nsLbl]$(if ($nsConn) { " | Conn=$nsConn" }) -> $cmdTxt" 'info'

                    $usedCom = $false
                    $sessNs = Find-SapSession $nsConn
                    if ($sessNs) {
                        $cntBefore = 0
                        try { $cntBefore = [int]$sessNs.Parent.Children.Count } catch {}
                        if ($cntBefore -ge 6) {
                            WLog '[CANH BAO] Ket noi SAP nay da mo toi da 6 cua so (gioi han SAP GUI) - dung cua so hien tai hoac dong bot 1 cua so.' 'warn'
                        }
                        if ($cleanCode) {
                            $okcd = $null
                            try { $okcd = $sessNs.findById('wnd[0]/tbar[0]/okcd', $false) } catch {}
                            if ($okcd) {
                                try {
                                    $okcd.text = $cmdTxt
                                    $sessNs.findById('wnd[0]').sendVKey(0)
                                    $usedCom = $true
                                    WLog "Da mo cua so SAP moi qua Scripting COM: $cmdTxt" 'ok'
                                } catch {}
                            }
                        } else {
                            try {
                                $sessNs.CreateSession()
                                $usedCom = $true
                                WLog 'Da goi CreateSession() mo cua so SAP moi.' 'ok'
                            } catch {}
                        }
                        if ($usedCom -and $cntBefore -gt 0 -and $cntBefore -lt 6) {
                            $swNs = [System.Diagnostics.Stopwatch]::StartNew()
                            while ($swNs.Elapsed.TotalSeconds -lt 10 -and -not $State.Stop) {
                                $cntNow = $cntBefore
                                try { $cntNow = [int]$sessNs.Parent.Children.Count } catch {}
                                if ($cntNow -gt $cntBefore) {
                                    WLog "Cua so SAP moi da san sang (tong $cntNow cua so)." 'ok'
                                    break
                                }
                                if (-not (Sleep-Interruptible 0.25)) { break }
                            }
                        }
                    }

                    if (-not $usedCom) {
                        WLog "Dung phim tat Win32 (Ctrl+/ -> $cmdTxt -> Enter) de mo cua so SAP moi." 'info'
                        [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0xBF)) # Ctrl+/
                        Start-Sleep -Milliseconds 220
                        [DuongKaka.Win32]::Hotkey([byte[]]@(0x11, 0x41)) # Ctrl+A
                        Start-Sleep -Milliseconds 80
                        Paste-Text $cmdTxt
                        Start-Sleep -Milliseconds 150
                        [DuongKaka.Win32]::PressVk(0x0D) # Enter
                    }
                    Start-Sleep -Milliseconds 350
                }
                'Up Google Sheets' {
                    if ($ExcelCtx.Wb) { try { [void](Save-ExcelWorkbook $ExcelCtx.Wb) } catch {} }
                    $srcX = if ($ExcelCtx.Path) { $ExcelCtx.Path } else { $excelPath }
                    if ($detail -match '([A-Za-z]:\\[^\s,;|]+|Desktop\\[^\s,;|]+)') { $srcX = $Matches[1] }
                    $gModeKey = ([string]$(if ($s.mode) { $s.mode } elseif ($p.mode) { $p.mode } else { 'sap' })).Trim().ToLower()
                    $gProf = if ($p.credentialsByMode -and $p.credentialsByMode.$gModeKey) { $p.credentialsByMode.$gModeKey } else { $null }
                    $effGgsId = [string]$(if ($s.ggsSheetId) { $s.ggsSheetId } elseif ($gProf -and $gProf.ggsSheetId) { $gProf.ggsSheetId } else { $p.ggsSheetId })
                    $effGgsTab = [string]$(if ($s.ggsSheetName) { $s.ggsSheetName } elseif ($gProf -and $gProf.ggsSheetName) { $gProf.ggsSheetName } else { $p.ggsSheetName })
                    $effGgsMode = [string]$(if ($s.ggsMode) { $s.ggsMode } elseif ($gProf -and $gProf.ggsMode) { $gProf.ggsMode } elseif ($p.ggsMode) { $p.ggsMode } else { 'clear_keep_header' })
                    [void](Upload-ExcelToGgs ([string]$p.ggsWebAppUrl) $effGgsId $effGgsMode $srcX ([string]$p.ggsSecret) $effGgsTab)
                }
                default {
                    $txt = ($(if ($val) { $val } else { $detail }) -split '→')[0].Trim()
                    Paste-Text $txt
                }
            }

            if ($useSmart -and $stype -ne 'Xuất Excel') {
                [void](Wait-ForSapReady $beforeWait $stepTimeoutSec $waitTitle ([Math]::Min($sec, 1.5)))
            } elseif (-not (Sleep-Interruptible ([Math]::Min($sec, $(if ($stype -eq 'Xuất Excel') { 1.0 } else { 999 }))))) {
                WLog 'Da dung giua buoc cho.' 'warn'
                break
            }
        }
        if (-not $State.Stop) {
            WLog 'Hoan tat toan bo tac vu tren Windows!' 'ok'
        }
    } catch {
        WLog "Loi thuc thi: $($_.Exception.Message)" 'error'
    } finally {
        Release-ExcelCom -CloseHiddenOnly $true
        $State.Running = $false
        $State.Stop = $false
    }
}

function Invoke-DirectExcelUpload {
    param($Payload)
    $url = [string]$(if ($Payload.webappUrl) { $Payload.webappUrl } else { $Payload.ggsWebAppUrl })
    if (-not $url) { throw 'Thieu URL Web App Apps Script (webappUrl).' }
    $sheetId = [string]$(if ($Payload.sheetId) { $Payload.sheetId } else { $Payload.ggsSheetId })
    $sheetName = [string]$(if ($Payload.sheetName) { $Payload.sheetName } else { $Payload.ggsSheetName })
    $mode = [string]$(if ($Payload.mode) { $Payload.mode } elseif ($Payload.ggsMode) { $Payload.ggsMode } else { 'clear_keep_header' })
    $secret = [string]$(if ($Payload.secret) { $Payload.secret } else { $Payload.ggsSecret })
    $rawPath = [string]$(if ($Payload.excelPath) { $Payload.excelPath } else { 'D:\SAP\TEST.xlsx' })
    $rawPath = $rawPath.Trim().Trim('"').Trim("'")
    if ($rawPath -match '^(?i)desktop[\\/](.+)$') {
        $rawPath = Join-Path ([Environment]::GetFolderPath('Desktop')) $Matches[1]
    }
    $resolved = [Environment]::ExpandEnvironmentVariables($rawPath)
    if (-not (Test-Path $resolved)) { throw "Khong tim thay file: $resolved" }

    $skipHeader = ($mode -ne 'replace_all')
    $ext = [System.IO.Path]::GetExtension($resolved).ToLowerInvariant()
    $rows = @()
    if ($ext -eq '.csv' -or $ext -eq '.tsv' -or $ext -eq '.txt') {
        $delim = if ($ext -eq '.tsv') { "`t" } else { ',' }
        $idx = 0
        foreach ($line in (Get-Content -LiteralPath $resolved -Encoding UTF8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            if ($skipHeader -and $idx -eq 0) { $idx++; continue }
            $rows += ,($line -split $delim)
            $idx++
        }
    } else {
        $excel = $null; $wb = $null
        try {
            $excel = New-Object -ComObject Excel.Application
            $excel.Visible = $false
            $excel.DisplayAlerts = $false
            $wb = $excel.Workbooks.Open($resolved, $null, $true)
            $ws = $wb.Worksheets.Item(1)
            $used = $ws.UsedRange
            $vals = $used.Value2
            $rMax = $used.Rows.Count
            $cMax = $used.Columns.Count
            $startR = if ($skipHeader) { 2 } else { 1 }
            if ($rMax -ge $startR) {
                for ($r = $startR; $r -le $rMax; $r++) {
                    $rowArr = New-Object object[] $cMax
                    $hasVal = $false
                    for ($c = 1; $c -le $cMax; $c++) {
                        $v = if ($vals -is [object[,]]) { $vals[$r, $c] } else { $vals }
                        if ($null -ne $v -and ([string]$v).Trim() -ne '') { $hasVal = $true }
                        $rowArr[$c - 1] = if ($null -eq $v) { '' } else { $v }
                    }
                    if ($hasVal) { $rows += ,$rowArr }
                }
            }
        } finally {
            if ($wb) { $wb.Close($false) | Out-Null; [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wb) }
            if ($excel) { $excel.Quit(); [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($excel) }
            [GC]::Collect()
        }
    }
    $body = ConvertTo-JsonSafe @{ sheetId = $sheetId; sheetName = $sheetName; mode = $mode; secret = $secret; rows = $rows }
    $resp = Invoke-HttpPostJson $url $body 30
    if ($resp -is [string] -or -not $resp.ok) {
        $errTxt = if ($resp -is [string]) { 'Apps Script khong tra ve JSON' } else { [string]$resp.error }
        throw "Apps Script loi: $errTxt"
    }
    Add-AgentLog "Upload truc tiep thanh cong: $($resp.written) dong -> $($resp.sheet)" 'ok'
    return $resp
}

function Send-JsonResponse {
    param($Response, [int]$StatusCode, $DataObj)
    $Response.StatusCode = $StatusCode
    $Response.Headers['Access-Control-Allow-Origin'] = '*'
    $Response.Headers['Access-Control-Allow-Private-Network'] = 'true'
    $Response.Headers['Access-Control-Allow-Headers'] = 'Content-Type, X-Agent-Token, Access-Control-Request-Private-Network'
    $Response.Headers['Access-Control-Allow-Methods'] = 'GET, POST, OPTIONS'
    $Response.ContentType = 'application/json; charset=utf-8'
    if ($StatusCode -eq 204) {
        $Response.Close()
        return
    }
    $json = ConvertTo-JsonSafe $DataObj
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Response.ContentLength64 = $bytes.Length
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.Close()
}

# Single-instance check: thoat em neu da co Agent dang chay tren port nay
if (Test-AgentPingLocal $Port 1000) {
    if (-not $Quiet) {
        Write-Host "duongkaka auto Agent da chay san tren may $ComputerName (port $Port)!" -ForegroundColor Green
    }
    exit 0
}

$Listener = New-Object System.Net.HttpListener
$Listener.Prefixes.Add($Prefix)
$Listener.Start()

$ActivePs = $null
$ActiveRs = $null
$ActiveHandle = $null

if (-not $Quiet) {
    Write-Host "============================================================" -ForegroundColor Green
    Write-Host " duongkaka auto Windows Local Agent v$AgentVersion (Win 7/8/10/11)" -ForegroundColor Green
    Write-Host " May tinh (PC): $ComputerName | User: $env:USERNAME | PS v$($PSVersionTable.PSVersion.Major)" -ForegroundColor White
    Write-Host " Dang lang nghe tai: $Prefix" -ForegroundColor Cyan
    if ($Token) { Write-Host " Bao ve X-Agent-Token: BAT" -ForegroundColor Yellow }
    if ($PrefixHost -eq '+') {
        $ips = @(Get-LanIps)
        if ($ips.Count -gt 0) { Write-Host (" IP LAN de dan vao Web Console: " + (($ips | ForEach-Object { "http://${_}:${Port}" }) -join ', ')) -ForegroundColor Cyan }
    }
    Write-Host " Giu cua so nay mo khi bam RUN tren trinh duyet!" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Green
}

try {
    while ($Listener.IsListening) {
        $ctx = $Listener.GetContext()
        $req = $ctx.Request
        $res = $ctx.Response

        try {
            if ($req.HttpMethod -eq 'OPTIONS') {
                Send-JsonResponse $res 204 @{}
                continue
            }

            $path = $req.Url.AbsolutePath.TrimEnd('/')
            if ($req.HttpMethod -eq 'GET') {
                $lanList = @(Get-LanIps)
                $meta = @{
                    ok           = $true
                    agent        = 'duongkaka-auto-ps'
                    version      = $AgentVersion
                    hostname     = $ComputerName
                    username     = $env:USERNAME
                    port         = $Port
                    lanIps       = $lanList
                    authRequired = [bool]$Token
                }
                if ($path -eq '/status') {
                    $recent = @()
                    $count = $State.Logs.Count
                    for ($k = 0; $k -lt $count; $k++) { $recent += $State.Logs[$k] }
                    $meta.running      = [bool]$State.Running
                    $meta.current_step = [int]$State.CurrentStep
                    $meta.total_steps  = [int]$State.TotalSteps
                    $meta.last_message = [string]$State.LastMessage
                    $meta.last_error   = [string]$State.LastError
                    $meta.logs         = $recent
                }
                Send-JsonResponse $res 200 $meta
                continue
            }

            if ($req.HttpMethod -eq 'POST') {
                if ($Token -and $req.Headers['X-Agent-Token'] -ne $Token) {
                    Send-JsonResponse $res 401 @{ ok = $false; error = 'Sai hoac thieu X-Agent-Token.' }
                    continue
                }
                $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
                $bodyText = $reader.ReadToEnd()
                $reader.Close()

                if ($path -eq '/stop') {
                    $State.Stop = $true
                    Add-AgentLog 'Nhan lenh dung khan cap tu Web.' 'warn'
                    Send-JsonResponse $res 200 @{ ok = $true; stopping = $true }
                    continue
                }

                $parsed = if ($bodyText) { ConvertFrom-JsonSafe $bodyText } else { @{ steps = @() } }

                if ($path -eq '/upload-excel') {
                    try {
                        $uResp = Invoke-DirectExcelUpload $parsed
                        Send-JsonResponse $res 200 @{
                            ok      = $true
                            sheet   = [string]$uResp.sheet
                            written = [int]$uResp.written
                            mode    = [string]$uResp.mode
                        }
                    } catch {
                        Add-AgentLog "Loi upload-excel: $($_.Exception.Message)" 'error'
                        Send-JsonResponse $res 500 @{ ok = $false; error = $_.Exception.Message }
                    }
                    continue
                }

                if ($path -ne '/run' -and $path -ne '') {
                    Send-JsonResponse $res 404 @{ ok = $false; error = "Khong ho tro endpoint: $path" }
                    continue
                }

                if ($State.Running) {
                    Send-JsonResponse $res 409 @{ ok = $false; error = 'Agent dang chay luong khac. Hay dung truoc khi chay moi.' }
                    continue
                }

                if ($ActivePs -and $ActiveHandle -and $ActiveHandle.IsCompleted) {
                    try { [void]$ActivePs.EndInvoke($ActiveHandle) } catch {}
                    try { $ActivePs.Dispose() } catch {}
                    try { $ActiveRs.Close(); $ActiveRs.Dispose() } catch {}
                    $ActivePs = $null; $ActiveRs = $null; $ActiveHandle = $null
                }

                $stepCnt = @($parsed.steps).Count
                # Dat trang thai dong bo truoc khi tra HTTP 200 de tranh race condition khi Web poll /status
                $State.Stop = $false
                $State.Running = $true
                $State.CurrentStep = 0
                $State.TotalSteps = $stepCnt
                $State.LastError = ''
                $State.LastMessage = 'Dang khoi dong...'
                $State.Logs.Clear()

                $ActiveRs = [RunspaceFactory]::CreateRunspace()
                $ActiveRs.ApartmentState = [System.Threading.ApartmentState]::STA
                $ActiveRs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
                $ActiveRs.Open()
                $ActivePs = [PowerShell]::Create()
                $ActivePs.Runspace = $ActiveRs
                [void]$ActivePs.AddScript($WorkerScript).AddArgument($bodyText).AddArgument($State)
                $ActiveHandle = $ActivePs.BeginInvoke()

                Send-JsonResponse $res 200 @{ ok = $true; stepsCount = $stepCnt }
            }
        } catch {
            Add-AgentLog "Loi xu ly HTTP: $($_.Exception.Message)" 'error'
            Write-AgentFileLog "HTTP ERROR: $($_.Exception.Message)"
            try { Send-JsonResponse $res 400 @{ ok = $false; error = $_.Exception.Message } } catch {}
        }
    }
} catch {
    Write-AgentFileLog "FATAL: $($_.Exception.Message)"
    if (-not $Quiet) { Write-Host "[LOI NGHIEM TRONG] $($_.Exception.Message)" -ForegroundColor Red }
} finally {
    if ($ActivePs) { try { $ActivePs.Dispose() } catch {} }
    if ($ActiveRs) { try { $ActiveRs.Close(); $ActiveRs.Dispose() } catch {} }
    if ($Listener) { try { $Listener.Stop(); $Listener.Close() } catch {} }
}
