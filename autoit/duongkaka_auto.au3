; ============================================================================
; duongkaka auto — AutoIt v3 Script (Mặc định chuẩn hóa, có thể biên dịch .exe)
; Nhấn F5 trong SciTE để chạy ngay | Nhấn Ctrl+F7 để đóng gói thành .exe
; ============================================================================
#RequireAdmin
Opt("WinTitleMatchMode", 2)
Opt("SendKeyDelay", 50)

Global $g_SapPath = "C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe"
Global $g_SapUser = "zwmstk"
Global $g_SapPass = "" ; Khuyến nghị nhập hoặc đọc từ biến môi trường / InputBox
Global $g_List1 = "Ch*" & @CRLF & "Da*" & @CRLF & "PL*" & @CRLF & "TM*"
Global $g_GoogleSheetId = "1FScqlkvYp7VcebYv2PTZPk8olaoRAawW6cpxOOAm570"
Global $g_GgsWriteMode = "clear_keep_header" ; clear_keep_header | append_last_row
Global $g_GgsWebAppUrl = "" ; Dán URL Web App Apps Script sau khi Deploy để tự đẩy dữ liệu
Global $g_GgsSheetName = "" ; Để trống nếu ghi vào tab đầu tiên
Global $g_GgsSecret = "" ; Trùng với SHARED_SECRET trong Code.gs (tùy chọn)
Global $g_LocalAgentUrl = "http://127.0.0.1:8765" ; Agent đọc Excel & đẩy thẳng lên Apps Script
Global $g_LockInput = False
Global $g_MaximizeSap = True
Global $g_DeleteOldExport = True
Global $g_Paused = False

HotKeySet("{PAUSE}", "_TogglePause")
HotKeySet("{ESC}", "_EmergencyStop")

AdlibRegister("_HandleSapPopups", 500)
If $g_LockInput Then BlockInput(1)

_RunWorkflow_ZWMS()
_RunWorkflow_MB52()
_RunWorkflow_ZMB52_DuongKaka()

If $g_LockInput Then BlockInput(0)
AdlibUnRegister("_HandleSapPopups")
MsgBox(64, "duongkaka auto", "Đã hoàn tất toàn bộ luồng & đồng bộ!")
Exit

Func _FocusAndMax($title)
    Local $h = WinWaitActive($title, "", 15)
    If $h And $g_MaximizeSap Then WinSetState($h, "", @SW_MAXIMIZE)
EndFunc

Func _RunWorkflow_ZWMS()
    Run($g_SapPath)
    _FocusAndMax("SAP Logon")
    Sleep(2000)
    ClipPut($g_List1)
    Send("^v")
    Sleep(1000)
    Send("{F8}")
    Sleep(15000)
    If $g_DeleteOldExport And FileExists("D:\SAP\TEST.xlsx") Then FileDelete("D:\SAP\TEST.xlsx")
    Send("^+({F7})")
    Sleep(1500)
    Send("D:\SAP\TEST.xlsx{ENTER}")
    Sleep(2000)
    _UploadToGoogleSheets($g_GoogleSheetId, $g_GgsWriteMode, "D:\SAP\TEST.xlsx")
EndFunc

Func _RunWorkflow_MB52()
    _FocusAndMax("SAP")
    Sleep(2000)
    Send("MB52{ENTER}")
    Sleep(1500)
    Send("{F8}")
    Sleep(15000)
    If $g_DeleteOldExport And FileExists("D:\SAP\VIP.xlsx") Then FileDelete("D:\SAP\VIP.xlsx")
    Send("^+({F7})")
    Sleep(1500)
    Send("D:\SAP\VIP.xlsx{ENTER}")
    Sleep(2000)
    _UploadToGoogleSheets($g_GoogleSheetId, $g_GgsWriteMode, "D:\SAP\VIP.xlsx")
EndFunc

Func _RunWorkflow_ZMB52_DuongKaka()
    _FocusAndMax("SAP")
    Sleep(1500)
    Send("ZMB52{ENTER}")
    Sleep(2000)
    Send("^{F9}")
    Sleep(1000)
    Send("/duongkaka{ENTER}")
    Sleep(1500)
    Send("{F8}")
    Sleep(10000)
    Local $outFile = @DesktopDir & "\ZMB52_duongkaka.xlsx"
    If $g_DeleteOldExport And FileExists($outFile) Then FileDelete($outFile)
    Send("^+({F7})")
    Sleep(1500)
    Send($outFile & "{ENTER}")
    Sleep(2000)
    _UploadToGoogleSheets($g_GoogleSheetId, $g_GgsWriteMode, $outFile)
EndFunc

Func _UploadToGoogleSheets($sheetId, $mode, $excelPath)
    If $g_GgsWebAppUrl = "" Or Not FileExists($excelPath) Then Return
    ; Gọi Local Agent (/upload-excel) để đọc Excel trên Windows và đẩy mảng dòng lên Apps Script
    Local $oHttp = ObjCreate("WinHttp.WinHttpRequest.5.1")
    If @error Or Not IsObj($oHttp) Then Return
    $oHttp.SetTimeouts(5000, 5000, 15000, 30000)
    Local $escPath = StringReplace($excelPath, "\", "\\")
    Local $payload = '{"sheetId":"' & $sheetId & '","sheetName":"' & $g_GgsSheetName & '","mode":"' & $mode & '","webappUrl":"' & $g_GgsWebAppUrl & '","secret":"' & $g_GgsSecret & '","excelPath":"' & $escPath & '"}'
    $oHttp.Open("POST", $g_LocalAgentUrl & "/upload-excel", False)
    $oHttp.SetRequestHeader("Content-Type", "application/json; charset=utf-8")
    $oHttp.Send($payload)
EndFunc

Func _HandleSapPopups()
    If WinActive("Confirm Save As") Then Send("!y")
    If WinActive("SAP GUI Security") Then Send("!a")
    If WinActive("License Information for Multiple Logon") Then
        If $g_LockInput Then BlockInput(0)
        AdlibUnRegister("_HandleSapPopups")
        MsgBox(48, "duongkaka auto", "Phát hiện Multiple Logon — Vui lòng xử lý thủ công rồi nhấn OK.")
        If $g_LockInput Then BlockInput(1)
        AdlibRegister("_HandleSapPopups", 500)
    EndIf
EndFunc

Func _TogglePause()
    $g_Paused = Not $g_Paused
    If $g_Paused And $g_LockInput Then BlockInput(0)
    While $g_Paused
        Sleep(200)
    WEnd
    If $g_LockInput Then BlockInput(1)
EndFunc

Func _EmergencyStop()
    If $g_LockInput Then BlockInput(0)
    AdlibUnRegister("_HandleSapPopups")
    MsgBox(48, "duongkaka auto", "Đã dừng khẩn cấp bằng phím ESC!")
    Exit
EndFunc
