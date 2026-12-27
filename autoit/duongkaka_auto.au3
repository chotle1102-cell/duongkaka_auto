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
Global $g_MaximizeSap = True
Global $g_DeleteOldExport = True

AdlibRegister("_HandleSapPopups", 500)

_RunWorkflow_ZWMS()
_RunWorkflow_MB52()
_RunWorkflow_ZMB52_DuongKaka()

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
    ; Gọi Local Agent hoặc Apps Script endpoint qua WinHttpRequest nếu đã cấu hình URL
    Local $oHttp = ObjCreate("WinHttp.WinHttpRequest.5.1")
    If @error Or Not IsObj($oHttp) Then Return
    Local $payload = '{"sheetId":"' & $sheetId & '","mode":"' & $mode & '","excelPath":"' & StringReplace($excelPath, "\", "\\") & '"}'
    $oHttp.Open("POST", $g_GgsWebAppUrl, False)
    $oHttp.SetRequestHeader("Content-Type", "application/json")
    $oHttp.Send($payload)
EndFunc

Func _HandleSapPopups()
    If WinActive("Confirm Save As") Then Send("!y")
    If WinActive("SAP GUI Security") Then Send("!a")
    If WinActive("License Information for Multiple Logon") Then
        AdlibUnRegister("_HandleSapPopups")
        MsgBox(48, "duongkaka auto", "Phát hiện Multiple Logon — Vui lòng xử lý thủ công rồi nhấn OK.")
        AdlibRegister("_HandleSapPopups", 500)
    EndIf
EndFunc
