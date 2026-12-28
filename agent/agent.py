"""
duongkaka auto — Windows Local Agent (agent.py)
Hỗ trợ cả luồng SAP GUI & tác vụ tự do trên Windows (Mở app/web/file, Gõ tiếng Việt, Phím tắt, Chuột, Chụp màn hình, Lệnh CMD, Up Google Sheets).
Cài 1 lần: pip install -r requirements.txt
Chạy nền:  python agent.py  (lắng nghe tại http://127.0.0.1:8765)
"""

import argparse
import getpass
import glob
import json
import os
import re
import socket
import subprocess
import threading
import time
import urllib.request
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pyautogui
import pyperclip

try:
    import ctypes
    from ctypes import wintypes
except ImportError:
    ctypes = None
    wintypes = None

try:
    import openpyxl
except ImportError:
    openpyxl = None

pyautogui.FAILSAFE = True
pyautogui.PAUSE = 0.05

HOST = os.environ.get("AGENT_HOST", "127.0.0.1")
PORT = int(os.environ.get("AGENT_PORT", "8765"))
AGENT_TOKEN = os.environ.get("AGENT_TOKEN", "")
AGENT_VERSION = "2.10.0"
HOSTNAME = socket.gethostname()
USERNAME = getpass.getuser()


def get_lan_ips():
    ips = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("127.") and not ip.startswith("169.254.") and ip not in ips:
                ips.append(ip)
    except OSError:
        pass
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.connect(("8.8.8.8", 80))
        primary = sock.getsockname()[0]
        sock.close()
        if primary and not primary.startswith("127.") and not primary.startswith("169.254."):
            if primary in ips:
                ips.remove(primary)
            ips.insert(0, primary)
    except OSError:
        pass
    return ips

STATE_LOCK = threading.Lock()
STOP_EVENT = threading.Event()
WORKER_STATE = {
    "running": False,
    "current_step": 0,
    "total_steps": 0,
    "last_message": "Sẵn sàng",
    "last_error": "",
    "logs": [],
}

APP_ALIASES = {
    "sap": r"C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe",
    "saplogon": r"C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe",
    "sap gui": r"C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe",
    "notepad": "notepad.exe",
    "ghi chu": "notepad.exe",
    "calc": "calc.exe",
    "calculator": "calc.exe",
    "may tinh": "calc.exe",
    "mspaint": "mspaint.exe",
    "paint": "mspaint.exe",
    "explorer": "explorer.exe",
    "cmd": "cmd.exe",
    "powershell": "powershell.exe",
    "chrome": r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    "edge": r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "msedge": r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "coccoc": r"C:\Program Files\CocCoc\Browser\Application\browser.exe",
    "excel": "excel.exe",
    "file excel": "excel.exe",
    "bảng tính": "excel.exe",
    "bang tinh": "excel.exe",
    "word": "winword.exe",
    "snipping": "snippingtool.exe",
    "taskmgr": "taskmgr.exe",
}

KEY_ALIASES = {
    "mui ten xuong": "down",
    "mũi tên xuống": "down",
    "mui ten ↓": "down",
    "mũi tên ↓": "down",
    "down": "down",
    "mui ten len": "up",
    "mũi tên lên": "up",
    "mui ten ↑": "up",
    "mũi tên ↑": "up",
    "up": "up",
    "mui ten phai": "right",
    "mũi tên phải": "right",
    "mui ten →": "right",
    "mũi tên →": "right",
    "right": "right",
    "mui ten trai": "left",
    "mũi tên trái": "left",
    "mui ten ←": "left",
    "mũi tên ←": "left",
    "left": "left",
    "win": "win",
    "windows": "win",
    "space": "space",
    "dau cach": "space",
    "del": "delete",
    "delete": "delete",
    "backspace": "backspace",
    "pgdn": "pagedown",
    "pagedown": "pagedown",
    "pgup": "pageup",
    "pageup": "pageup",
    "esc": "esc",
    "escape": "esc",
    "enter": "enter",
    "return": "enter",
    "tab": "tab",
    "home": "home",
    "end": "end",
}


def push_log(msg, level="info"):
    ts = time.strftime("%H:%M:%S")
    entry = f"[{ts}] {msg}"
    print(entry, flush=True)
    with STATE_LOCK:
        WORKER_STATE["last_message"] = msg
        if level == "error":
            WORKER_STATE["last_error"] = msg
        WORKER_STATE["logs"].append({"ts": ts, "level": level, "msg": msg})
        if len(WORKER_STATE["logs"]) > 200:
            WORKER_STATE["logs"] = WORKER_STATE["logs"][-200:]


def parse_delay_sec(raw_delay, default_sec=0.8):
    m = re.search(r"([\d.]+)", str(raw_delay or ""))
    if not m:
        return default_sec
    val = float(m.group(1))
    if "ms" in str(raw_delay).lower():
        return max(0.05, val / 1000.0)
    return max(0.05, val)


def sleep_interruptible(seconds):
    deadline = time.monotonic() + max(0.0, seconds)
    while time.monotonic() < deadline:
        if STOP_EVENT.is_set():
            return False
        time.sleep(min(0.1, deadline - time.monotonic()))
    return not STOP_EVENT.is_set()


def resolve_user_path(raw_path):
    p = str(raw_path or "").strip().strip('"').strip("'")
    if not p:
        return ""
    if p.lower().startswith("desktop\\") or p.lower().startswith("desktop/"):
        p = os.path.join(os.path.expanduser("~"), "Desktop", p[8:])
    return os.path.expandvars(os.path.expanduser(p))


def extract_sheet_id(raw):
    m = re.search(r"/spreadsheets/d/([a-zA-Z0-9-_]+)", str(raw or ""))
    return m.group(1) if m else str(raw or "").strip()


def read_excel_rows(xlsx_path, skip_header=True):
    if not openpyxl:
        raise RuntimeError("Thiếu thư viện openpyxl (chạy: pip install openpyxl)")
    if not os.path.exists(xlsx_path):
        raise FileNotFoundError(f"Không thấy file Excel: {xlsx_path}")
    wb = openpyxl.load_workbook(xlsx_path, data_only=True, read_only=True)
    try:
        ws = wb.active
        rows = []
        for idx, row in enumerate(ws.iter_rows(values_only=True)):
            if skip_header and idx == 0:
                continue
            if row and any(cell is not None and str(cell).strip() != "" for cell in row):
                rows.append(["" if c is None else c for c in row])
        return rows
    finally:
        wb.close()


def upload_excel_to_ggs(webapp_url, sheet_id, mode, xlsx_path, sheet_name="", secret=""):
    if not webapp_url:
        push_log("Chưa cấu hình URL Web App Apps Script — bỏ qua bước gửi HTTP.", "warn")
        return
    rows = read_excel_rows(xlsx_path, skip_header=(mode != "replace_all"))
    body = json.dumps({
        "sheetId": extract_sheet_id(sheet_id),
        "sheetName": str(sheet_name or "").strip(),
        "mode": mode or "clear_keep_header",
        "secret": secret or "",
        "rows": rows,
    }, default=str).encode("utf-8")
    req = urllib.request.Request(
        webapp_url,
        data=body,
        headers={"Content-Type": "text/plain; charset=utf-8"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        res_text = resp.read().decode("utf-8", errors="replace")
    res_json = json.loads(res_text)
    if not res_json.get("ok"):
        raise RuntimeError(f"Apps Script trả lỗi: {res_json.get('error', res_text)}")
    push_log(f"Đã ghi {res_json.get('written', len(rows))} dòng vào Google Sheet ({res_json.get('sheet', '')})", "ok")
    return res_json


def normalize_key_token(tok):
    t = tok.strip().lower()
    t = re.sub(r"\s*\(.*?\)\s*", "", t).strip()
    if t in KEY_ALIASES:
        return KEY_ALIASES[t]
    return t


def press_combo_or_key(detail, qty):
    raw = re.sub(r"\([^)]*\)", "", str(detail or "")).strip()
    raw_lower = raw.lower()
    # Kiểm tra tổ hợp Ctrl+..., Alt+..., Shift+..., Win+...
    if "+" in raw_lower:
        parts = [normalize_key_token(p) for p in raw_lower.split("+") if p.strip()]
        if parts:
            for _ in range(qty):
                if STOP_EVENT.is_set():
                    return
                pyautogui.hotkey(*parts)
            return

    for k, v in KEY_ALIASES.items():
        if k in raw_lower:
            for _ in range(qty):
                if STOP_EVENT.is_set():
                    return
                pyautogui.press(v)
            return

    m_fn = re.search(r"\b(f1[0-2]|f[1-9])\b", raw_lower)
    key_name = m_fn.group(1) if m_fn else raw_lower
    if key_name:
        for _ in range(qty):
            if STOP_EVENT.is_set():
                return
            pyautogui.press(key_name)


def open_app_target(target_raw):
    t = str(target_raw or "").strip()
    low = t.lower()
    resolved = APP_ALIASES.get(low, "")
    if not resolved:
        for alias, exe_path in APP_ALIASES.items():
            if alias in low:
                resolved = exe_path
                break
    target = resolve_user_path(resolved or t)
    if resolved and resolved.endswith(".exe") and os.path.isabs(resolved) and not os.path.exists(resolved):
        # Fallback thử mở qua Windows shell App Paths (vd chrome / msedge / coccoc)
        base_exe = os.path.basename(resolved)
        try:
            os.startfile(base_exe)
        except OSError:
            if base_exe.lower() in ("chrome.exe", "browser.exe"):
                push_log(f"Không thấy {base_exe} — thử mở Microsoft Edge...", "warn")
                os.startfile("msedge.exe")
            else:
                raise
        return
    try:
        if os.path.exists(target):
            os.startfile(target)
        else:
            subprocess.Popen([target])
    except OSError:
        try:
            os.startfile(target)
        except OSError:
            if os.path.basename(target).lower() in ("chrome.exe", "browser.exe"):
                push_log(f"Không thấy {target} — thử mở Microsoft Edge...", "warn")
                os.startfile("msedge.exe")
            else:
                raise


def clean_sheet_name(name):
    return re.sub(r'[\\/?*\[\]:]', '_', str(name or '')).strip()[:31]


def find_excel_sheet(wb, sheet_ref):
    ref = str(sheet_ref or "").strip()
    if not ref:
        return wb.active
    if ref.isdigit():
        idx = int(ref) - 1
        if 0 <= idx < len(wb.sheetnames):
            return wb[wb.sheetnames[idx]]
        raise IndexError(f"Không có sheet thứ {ref} (file có {len(wb.sheetnames)} sheet).")
    for name in wb.sheetnames:
        if name.lower() == ref.lower():
            return wb[name]
    raise KeyError(f"Không tìm thấy sheet '{ref}'.")


def ensure_excel_wb(ctx, file_path, default_path):
    if not openpyxl:
        raise RuntimeError("Thiếu thư viện openpyxl (chạy: pip install openpyxl)")
    explicit = resolve_user_path(file_path) if str(file_path or "").strip() else ""
    if not explicit and ctx.get("wb") is not None:
        return ctx["wb"]
    target = explicit or resolve_user_path(ctx.get("path") or "")
    if not target:
        cand = resolve_user_path(default_path) if default_path else ""
        drive_root = os.path.splitdrive(cand)[0]
        if cand and (os.path.exists(cand) or (drive_root and os.path.exists(drive_root + os.sep)) or not drive_root):
            target = cand
        else:
            target = os.path.join(os.path.expanduser("~"), "Desktop", f"duongkaka_excel_{time.strftime('%Y%m%d_%H%M%S')}.xlsx")
    if ctx.get("wb") is not None and ctx.get("path", "").lower() == target.lower():
        return ctx["wb"]
    if ctx.get("wb") is not None and ctx.get("dirty"):
        ctx["wb"].save(ctx["path"])
        ctx["wb"].close()
    if os.path.exists(target):
        wb = openpyxl.load_workbook(target)
    else:
        os.makedirs(os.path.dirname(target) or ".", exist_ok=True)
        wb = openpyxl.Workbook()
        wb.save(target)
        push_log(f"Đã tạo file Excel mới: {target}", "ok")
    ctx["wb"] = wb
    ctx["path"] = target
    ctx["dirty"] = False
    return wb


def run_excel_action(step, ctx, default_path):
    action = str(step.get("action") or step.get("value") or "").strip().lower()
    file_arg = str(step.get("file") or "")
    sheet_arg = str(step.get("sheet") or "")
    new_name = clean_sheet_name(step.get("newName") or "")
    cell_arg = str(step.get("cell") or "").strip()
    text_arg = "" if step.get("text") is None else str(step.get("text"))
    keep_header = True if step.get("keepHeader") is None else bool(step.get("keepHeader"))

    if action == "open_file":
        ensure_excel_wb(ctx, file_arg, default_path)
        ctx["open_after"] = True
        push_log(f"Đã nạp Excel: {ctx['path']} (sheet: {ctx['wb'].active.title})", "ok")
        return

    wb = ensure_excel_wb(ctx, file_arg, default_path)

    if action == "rename_sheet":
        if not new_name:
            raise ValueError("Thiếu tên sheet mới (newName).")
        ws = find_excel_sheet(wb, sheet_arg)
        old = ws.title
        if old.lower() == new_name.lower():
            push_log(f"Sheet '{old}' đã mang tên này.")
            return
        if any(n.lower() == new_name.lower() for n in wb.sheetnames):
            raise ValueError(f"Tên sheet '{new_name}' đã tồn tại.")
        ws.title = new_name
        ctx["dirty"] = True
        push_log(f"Đã đổi tên sheet '{old}' → '{new_name}'.", "ok")
    elif action == "add_sheet":
        tname = new_name or clean_sheet_name(sheet_arg)
        if tname and any(n.lower() == tname.lower() for n in wb.sheetnames):
            wb.active = wb.sheetnames.index(next(n for n in wb.sheetnames if n.lower() == tname.lower()))
            push_log(f"Sheet '{tname}' đã tồn tại — đã chọn sheet này.")
            return
        ws = wb.create_sheet(title=tname or None)
        wb.active = wb.sheetnames.index(ws.title)
        ctx["dirty"] = True
        push_log(f"Đã tạo sheet mới '{ws.title}'.", "ok")
    elif action == "delete_sheet":
        if len(wb.sheetnames) <= 1:
            raise ValueError("Không thể xóa sheet cuối cùng trong file Excel.")
        ws = find_excel_sheet(wb, sheet_arg)
        dname = ws.title
        del wb[dname]
        ctx["dirty"] = True
        push_log(f"Đã xóa sheet '{dname}'.", "ok")
    elif action == "select_sheet":
        ws = find_excel_sheet(wb, sheet_arg)
        wb.active = wb.sheetnames.index(ws.title)
        push_log(f"Đã chuyển sang sheet '{ws.title}'.", "ok")
    elif action == "copy_sheet":
        ws = find_excel_sheet(wb, sheet_arg)
        copied = wb.copy_worksheet(ws)
        if new_name:
            if any(n.lower() == new_name.lower() for n in wb.sheetnames):
                raise ValueError(f"Tên sheet '{new_name}' đã tồn tại.")
            copied.title = new_name
        ctx["dirty"] = True
        push_log(f"Đã nhân bản sheet '{ws.title}' → '{copied.title}'.", "ok")
    elif action == "write_cell":
        if not cell_arg:
            raise ValueError("Thiếu địa chỉ ô Excel (vd: A1).")
        ws = find_excel_sheet(wb, sheet_arg)
        ws[cell_arg] = text_arg
        ctx["dirty"] = True
        push_log(f"Đã ghi '{text_arg}' vào ô {cell_arg} (sheet '{ws.title}').", "ok")
    elif action == "clear_sheet":
        ws = find_excel_sheet(wb, sheet_arg)
        start_r = 2 if keep_header else 1
        for row in ws.iter_rows(min_row=start_r, max_row=ws.max_row, max_col=ws.max_column):
            for c in row:
                c.value = None
        ctx["dirty"] = True
        push_log(f"Đã xóa nội dung sheet '{ws.title}' ({'giữ tiêu đề' if keep_header else 'toàn bộ'}).", "ok")
    elif action == "autofit":
        ws = find_excel_sheet(wb, sheet_arg)
        for col_cells in ws.columns:
            max_len = max((len(str(c.value or "")) for c in col_cells), default=8)
            col_letter = col_cells[0].column_letter
            ws.column_dimensions[col_letter].width = min(max(max_len + 3, 10), 60)
        ctx["dirty"] = True
        push_log(f"Đã căn chỉnh độ rộng cột sheet '{ws.title}'.", "ok")
    elif action == "save_file":
        wb.save(ctx["path"])
        ctx["dirty"] = False
        push_log(f"Đã lưu file Excel: {ctx['path']}", "ok")
    elif action == "close_excel":
        if ctx.get("dirty"):
            wb.save(ctx["path"])
            ctx["dirty"] = False
        wb.close()
        ctx["wb"] = None
        ctx["open_after"] = False
        push_log(f"Đã lưu và đóng file Excel: {ctx['path']}", "ok")
    else:
        raise ValueError(f"Không hỗ trợ thao tác Excel: '{action}'.")


def find_sap_session(prefer_conn=""):
    try:
        import win32com.client  # optional
        sap_gui = win32com.client.GetObject("SAPGUI")
        if not sap_gui:
            return None
        engine = sap_gui.GetScriptingEngine
        if not engine or engine.Children.Count < 1:
            return None
        _hwnd, fg_title, _hung = get_active_window_info()
        fg_low = (fg_title or "").lower()
        pref_low = (prefer_conn or "").strip().lower()
        fallback = None
        for i_c in range(int(engine.Children.Count)):
            conn = engine.Children(i_c)
            if not conn:
                continue
            desc = ""
            try:
                desc = str(conn.Description or "")
            except Exception:
                pass
            for i_s in range(int(conn.Children.Count)):
                sess = conn.Children(i_s)
                if not sess:
                    continue
                if fallback is None:
                    fallback = sess
                if pref_low and pref_low in desc.lower():
                    return sess
                try:
                    wt = str(sess.ActiveWindow.Text or "")
                    if fg_low and wt and wt.lower() in fg_low:
                        return sess
                except Exception:
                    pass
        return fallback
    except Exception:
        return None


def get_sap_scripting_state():
    try:
        sess = find_sap_session("")
        if not sess:
            return None
        sbar_type, sbar_text = "", ""
        try:
            sb = sess.findById("wnd[0]/sbar", False)
            if sb:
                sbar_type = str(sb.MessageType or "")
                sbar_text = str(sb.Text or "")
        except Exception:
            pass
        return {
            "ok": True,
            "busy": bool(sess.Busy),
            "tx": str(sess.Info.Transaction or ""),
            "title": str(sess.ActiveWindow.Text or ""),
            "sbarType": sbar_type,
            "sbarText": sbar_text,
        }
    except Exception:
        return None


def get_active_window_info():
    if os.name != "nt" or ctypes is None:
        return (0, "", False)
    try:
        user32 = ctypes.windll.user32
        hwnd = int(user32.GetForegroundWindow() or 0)
        if not hwnd:
            return (0, "", False)
        buf = ctypes.create_unicode_buffer(512)
        user32.GetWindowTextW(hwnd, buf, 512)
        hung = bool(user32.IsHungAppWindow(hwnd))
        return (hwnd, buf.value or "", hung)
    except Exception:
        return (0, "", False)


def is_busy_cursor():
    if os.name != "nt" or ctypes is None or wintypes is None:
        return False
    try:
        class CURSORINFO(ctypes.Structure):
            _fields_ = [
                ("cbSize", wintypes.DWORD),
                ("flags", wintypes.DWORD),
                ("hCursor", wintypes.HANDLE),
                ("ptScreenPos", wintypes.POINT),
            ]
        ci = CURSORINFO()
        ci.cbSize = ctypes.sizeof(CURSORINFO)
        user32 = ctypes.windll.user32
        if not user32.GetCursorInfo(ctypes.byref(ci)) or not ci.hCursor:
            return False
        h_wait = user32.LoadCursorW(None, 32514)      # IDC_WAIT
        h_app = user32.LoadCursorW(None, 32650)       # IDC_APPSTARTING
        return ci.hCursor in (h_wait, h_app)
    except Exception:
        return False


def get_wait_snapshot():
    hwnd, title, _hung = get_active_window_info()
    return {"hwnd": hwnd, "title": title, "sap": get_sap_scripting_state()}


def should_smart_wait_step(stype, detail, value, wait_mode, global_smart):
    wm = str(wait_mode or "auto").lower()
    if wm == "fixed":
        return False
    if wm in ("smart", "title"):
        return True
    if not global_smart:
        return False
    if stype in ("Đăng nhập", "Xuất Excel", "Mở cửa sổ SAP mới"):
        return True
    if stype in ("Chọn phím", "Phím", "Phím tắt", "hotkey"):
        return bool(re.search(r"\b(f8|enter|f3|f12|f9|f7|shift\+f5|alt\+f4|ctrl\+f9|ctrl\+shift\+f7)\b", f"{value} {detail}", re.I))
    if stype in ("Chờ màn hình", "wait"):
        return bool(re.search(r"(sap|chuyển|chuyen|load|xong|màn hình|man hinh|cửa sổ|cua so)", str(detail or ""), re.I))
    return False


def wait_for_sap_ready(before, timeout_sec=60.0, target_title="", min_sec=0.4):
    timeout_sec = max(5.0, float(timeout_sec or 60.0))
    min_sec = max(0.25, float(min_sec or 0.4))
    start = time.monotonic()
    saw_busy = False
    saw_change = False
    idle_streak = 0
    if not sleep_interruptible(0.3):
        return False

    target_low = str(target_title or "").strip().lower()
    while (time.monotonic() - start) < timeout_sec:
        if STOP_EVENT.is_set():
            return False
        elapsed = time.monotonic() - start
        hwnd, title, hung = get_active_window_info()
        busy_cur = is_busy_cursor()
        sap = get_sap_scripting_state()

        if sap:
            if sap.get("busy"):
                saw_busy = True
            prev_sap = (before or {}).get("sap") or {}
            if prev_sap:
                if sap.get("tx") != prev_sap.get("tx") or sap.get("title") != prev_sap.get("title"):
                    saw_change = True
                if sap.get("sbarText") and sap.get("sbarText") != prev_sap.get("sbarText") and sap.get("sbarType") in ("E", "A"):
                    push_log(f"[CẢNH BÁO SAP] StatusBar {sap['sbarType']}: {sap['sbarText']}", "warn")
                    return False
            t_match = True
            if target_low:
                t_match = (target_low in sap.get("title", "").lower()) or (target_low in sap.get("tx", "").lower()) or (target_low in title.lower())
            if not sap.get("busy") and not busy_cur and not hung and t_match:
                idle_streak += 1
                if elapsed >= min_sec and ((saw_busy and idle_streak >= 2) or (saw_change and idle_streak >= 2) or (target_low and idle_streak >= 2) or idle_streak >= 8):
                    push_log(f"SAP sẵn sàng sau {elapsed:.1f}s [Tx={sap.get('tx', '')} | {sap.get('title', '')}]", "ok")
                    return True
            else:
                idle_streak = 0
        else:
            if busy_cur or hung:
                saw_busy = True
            if before and (title != before.get("title") or hwnd != before.get("hwnd")):
                saw_change = True
            win_match = (not target_low) or (target_low in title.lower())
            if not busy_cur and not hung and win_match:
                idle_streak += 1
                if elapsed >= min_sec and ((saw_change and idle_streak >= 3) or (saw_busy and idle_streak >= 3) or (target_low and idle_streak >= 2) or idle_streak >= 18):
                    push_log(f"Màn hình sẵn sàng sau {elapsed:.1f}s [{title}]", "ok")
                    return True
            else:
                idle_streak = 0
        if not sleep_interruptible(0.18):
            return False

    push_log(f"[CẢNH BÁO] Hết thời gian chờ SAP ({timeout_sec:.0f}s) — tiếp tục bước kế tiếp.", "warn")
    return False


def wait_for_file_ready(file_path, timeout_sec=60.0):
    if not file_path:
        return False
    timeout_sec = max(5.0, float(timeout_sec or 60.0))
    start = time.monotonic()
    last_size = -1
    stable = 0
    while (time.monotonic() - start) < timeout_sec:
        if STOP_EVENT.is_set():
            return False
        if os.path.exists(file_path):
            try:
                sz = os.path.getsize(file_path)
                if sz > 0:
                    with open(file_path, "ab"):
                        pass
                    if sz == last_size:
                        stable += 1
                        if stable >= 2:
                            push_log(f"File xuất đã sẵn sàng ({sz} byte) sau {time.monotonic() - start:.1f}s: {file_path}", "ok")
                            return True
                    else:
                        last_size = sz
                        stable = 0
            except OSError:
                stable = 0
        if not sleep_interruptible(0.3):
            return False
    push_log(f"[CẢNH BÁO] Hết thời gian chờ file xuất: {file_path}", "warn")
    return False


def run_steps(payload):
    sap_path = payload.get("sapPath") or r"C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe"
    steps = payload.get("steps") or []
    user = str(payload.get("user") or "").strip()
    password = str(payload.get("pass") or "")
    list1 = str(payload.get("list1") or "")
    excel_path = resolve_user_path(payload.get("excelPath") or r"D:\SAP\TEST.xlsx")
    ggs_url = str(payload.get("ggsWebAppUrl") or "").strip()
    ggs_id = str(payload.get("ggsSheetId") or "").strip()
    ggs_sheet_name = str(payload.get("ggsSheetName") or "").strip()
    ggs_mode = str(payload.get("ggsMode") or "clear_keep_header")
    ggs_secret = str(payload.get("ggsSecret") or "")
    global_smart_wait = True if payload.get("smartWait") is None else bool(payload.get("smartWait"))
    default_timeout_sec = max(10.0, float(payload.get("timeoutSec") or 60.0))
    has_excel_actions = any(s.get("type") == "Thao tác Excel" for s in steps)
    excel_ctx = {"wb": None, "path": "", "dirty": False, "open_after": False}
    just_opened_browser = False

    with STATE_LOCK:
        WORKER_STATE["running"] = True
        WORKER_STATE["current_step"] = 0
        WORKER_STATE["total_steps"] = len(steps)
        WORKER_STATE["last_error"] = ""

    push_log(f"Bắt đầu thực thi {len(steps)} bước trên Windows...", "ok")
    try:
        for idx, step in enumerate(steps, start=1):
            if STOP_EVENT.is_set():
                push_log("Đã dừng theo lệnh người dùng.", "warn")
                break
            with STATE_LOCK:
                WORKER_STATE["current_step"] = idx

            stype = step.get("type", "")
            detail = str(step.get("detail", ""))
            value = str(step.get("value", ""))
            wait_mode = str(step.get("waitMode") or "auto").lower()
            wait_title = str(step.get("waitTitle") or "").strip()
            step_timeout_sec = max(5.0, float(step.get("maxWaitSec") or default_timeout_sec))
            qty = max(1, int(step.get("qty") or 1))
            sec = parse_delay_sec(step.get("delay"), 0.8)
            use_smart = should_smart_wait_step(stype, detail, value, wait_mode, global_smart_wait)
            before_wait = get_wait_snapshot() if use_smart else None
            push_log(f"Bước {idx}/{len(steps)}: [{stype}] {detail} (×{qty})" + (" [SmartWait]" if use_smart else ""))

            if stype == "Đăng nhập":
                creds_map = payload.get("credentialsByMode") or {}
                step_mode = str(step.get("mode") or payload.get("mode") or "sap").strip().lower()
                prof = creds_map.get(step_mode) if isinstance(creds_map, dict) else None
                prof = prof if isinstance(prof, dict) else {}
                override_prof = bool(step.get("overrideProfile"))
                login_path = str((step.get("sapPath") if override_prof and step.get("sapPath") else None) or prof.get("sapPath") or step.get("sapPath") or sap_path).strip()
                login_user = str((step.get("user") if override_prof and step.get("user") else None) or prof.get("user") or step.get("user") or user).strip()
                login_pass = str(prof.get("pass") if prof.get("pass") else password)
                login_conn = str((step.get("connection") if override_prof and step.get("connection") else None) or (prof.get("connection") if prof.get("connection") else None) or step.get("connection") or payload.get("connection") or "").strip()
                login_client = str((step.get("client") if override_prof and step.get("client") else None) or (prof.get("client") if prof.get("client") else None) or step.get("client") or payload.get("client") or "").strip()
                mode_lbl = "ZWMS" if step_mode == "zwms" else "SAP chuẩn"
                push_log(f"Đăng nhập thông minh [{mode_lbl}] User={login_user}" + (f" | Conn={login_conn}" if login_conn else "") + (f" | Client={login_client}" if login_client else ""), "info")

                is_web_login = bool(re.match(r"^https?://", login_path, re.I))
                sess = None if is_web_login else find_sap_session(login_conn)
                if sess:
                    chk_user = None
                    try:
                        chk_user = sess.findById("wnd[0]/usr/txtRSYST-BNAME", False)
                    except Exception:
                        pass
                    if not chk_user:
                        tx_now = ""
                        try:
                            tx_now = str(sess.Info.Transaction or "")
                        except Exception:
                            pass
                        push_log(f"[{mode_lbl}] Đã đăng nhập sẵn (Tx={tx_now}) — bỏ qua bước điền User/Pass.", "ok")
                        continue

                if is_web_login:
                    webbrowser.open(login_path)
                    if not sleep_interruptible(sec):
                        break
                elif not sess:
                    if os.path.exists(login_path):
                        try:
                            subprocess.Popen([login_path])
                        except OSError:
                            os.startfile(login_path)
                    else:
                        push_log(f"Cảnh báo: không thấy {login_path}, tiếp tục nếu ứng dụng đang mở.", "warn")
                    logon_deadline = time.monotonic() + 15.0
                    saw_logon = False
                    while time.monotonic() < logon_deadline and not STOP_EVENT.is_set():
                        _h, fg_t, _hung = get_active_window_info()
                        if "sap logon" in (fg_t or "").lower():
                            saw_logon = True
                            break
                        if find_sap_session(login_conn):
                            break
                        if not sleep_interruptible(0.25):
                            break
                    if not saw_logon and not sleep_interruptible(min(sec, 2.0)):
                        break

                    _h, t_prev, _hung = get_active_window_info()
                    if login_conn:
                        pyautogui.hotkey("ctrl", "f")
                        time.sleep(0.3)
                        pyperclip.copy(login_conn)
                        pyautogui.hotkey("ctrl", "v")
                        time.sleep(0.3)
                        pyautogui.press("enter")
                        time.sleep(0.9)
                        _h, t_cur, _hung = get_active_window_info()
                        if "sap logon" in (t_cur or "").lower():
                            pyautogui.press("tab")
                            time.sleep(0.15)
                            pyautogui.press("enter")
                            time.sleep(0.9)
                        _h, t_cur, _hung = get_active_window_info()
                        if "sap logon" in (t_cur or "").lower():
                            pyautogui.press("enter")
                    else:
                        push_log(f"[{mode_lbl}] Đã mở SAP Logon — tự động nhấn Enter vào kết nối mặc định...", "info")
                        time.sleep(0.45)
                        pyautogui.press("enter")
                        time.sleep(0.95)
                        _h, t_cur, _hung = get_active_window_info()
                        if "sap logon" in (t_cur or "").lower():
                            pyautogui.press("enter")

                    conn_deadline = time.monotonic() + 30.0
                    while time.monotonic() < conn_deadline and not STOP_EVENT.is_set():
                        sess = find_sap_session(login_conn)
                        if sess:
                            break
                        _h, t_now, _hung = get_active_window_info()
                        if t_now and ("sap logon" not in t_now.lower()) and (t_now != t_prev):
                            break
                        if not sleep_interruptible(0.25):
                            break
                    time.sleep(0.5)

                if not is_web_login and not sess:
                    wait_sess_end = time.monotonic() + 10.0
                    while time.monotonic() < wait_sess_end and not STOP_EVENT.is_set():
                        sess = find_sap_session(login_conn)
                        if sess:
                            break
                        if not sleep_interruptible(0.25):
                            break

                if sess and not is_web_login:
                    f_client = f_user = f_pass = None
                    try:
                        f_client = sess.findById("wnd[0]/usr/txtRSYST-MANDT", False)
                        f_user = sess.findById("wnd[0]/usr/txtRSYST-BNAME", False)
                        f_pass = sess.findById("wnd[0]/usr/pwdRSYST-BCODE", False)
                    except Exception:
                        pass
                    if f_user and f_pass:
                        push_log(f"[{mode_lbl}] Nhận diện màn hình đăng nhập SAP (RSYST) — tự động điền User/Pass & Enter.", "ok")
                        if login_client and f_client:
                            f_client.text = login_client
                        if login_user:
                            f_user.text = login_user
                        if login_pass:
                            f_pass.text = login_pass
                        login_before = get_wait_snapshot()
                        try:
                            sess.findById("wnd[0]").sendVKey(0)
                        except Exception:
                            pyautogui.press("enter")
                        wait_for_sap_ready(login_before, 30.0, "", 0.8)
                        continue
                    push_log(f"[{mode_lbl}] Đã ở bên trong SAP (không còn ô đăng nhập RSYST).", "ok")
                    continue

                _h, active_title, _hung = get_active_window_info()
                if "sap easy access" in (active_title or "").lower():
                    push_log(f"[{mode_lbl}] Đã ở màn hình SAP Easy Access — bỏ qua điền User/Pass.", "ok")
                    continue
                if not is_web_login and "sap logon" in (active_title or "").lower():
                    push_log(f"[{mode_lbl}] Cảnh báo: vẫn đang ở cửa sổ SAP Logon (chưa mở được kết nối) — dừng điền User/Pass để tránh gõ nhầm.", "warn")
                    continue
                push_log(f"[{mode_lbl}] Tự động điền User/Pass qua Win32 trên cửa sổ: {active_title}", "info")
                if login_client:
                    pyperclip.copy(login_client)
                    pyautogui.hotkey("ctrl", "v")
                    pyautogui.press("tab")
                    time.sleep(0.18)
                if login_user:
                    pyperclip.copy(login_user)
                    pyautogui.hotkey("ctrl", "v")
                    pyautogui.press("tab")
                    time.sleep(0.18)
                if login_pass:
                    login_before_w = get_wait_snapshot()
                    pyperclip.copy(login_pass)
                    pyautogui.hotkey("ctrl", "v")
                    time.sleep(0.12)
                    pyautogui.press("enter")
                    wait_for_sap_ready(login_before_w, 30.0, "", 0.8)
            elif stype == "Thao tác Excel":
                run_excel_action(step, excel_ctx, excel_path)
            elif stype in ("Chọn phím", "Phím", "Phím tắt", "hotkey"):
                press_combo_or_key(value or detail, qty)
            elif stype in ("Mở ứng dụng", "open_app"):
                app_target = (value or detail).strip()
                if has_excel_actions and app_target.lower() in ("excel", "file excel", "excel.exe", "bảng tính", "bang tinh"):
                    ensure_excel_wb(excel_ctx, "", excel_path)
                    excel_ctx["open_after"] = True
                    push_log(f"Đã nạp Excel để thao tác trước khi mở hiển thị: {excel_ctx['path']}", "ok")
                    just_opened_browser = False
                else:
                    open_app_target(app_target)
                    just_opened_browser = app_target.lower() in ("chrome", "edge", "coccoc", "google chrome", "msedge")
            elif stype in ("Mở trang web", "open_url"):
                url = (value or detail).strip()
                if not re.match(r"^https?://", url, re.I):
                    url = "https://" + url
                webbrowser.open(url)
                just_opened_browser = False
            elif stype in ("Mở file / thư mục", "open_path"):
                target = resolve_user_path(value or detail)
                is_excel = bool(re.search(r"\.(xlsx|xls|xlsm)$", target, re.I))
                if is_excel and has_excel_actions:
                    ensure_excel_wb(excel_ctx, target, excel_path)
                    excel_ctx["open_after"] = True
                    push_log(f"Đã nạp Excel để thao tác trước khi mở hiển thị: {target}", "ok")
                else:
                    if not os.path.exists(target):
                        raise FileNotFoundError(f"Không tìm thấy đường dẫn: {target}")
                    os.startfile(target)
                just_opened_browser = False
            elif stype in ("Gõ văn bản", "type_text"):
                txt = value if value != "" else detail
                if just_opened_browser and re.match(r"^(https?://)?[a-z0-9-]+\.[a-z]{2,}", txt, re.I):
                    pyautogui.hotkey("ctrl", "l")
                    time.sleep(0.12)
                just_opened_browser = False
                for _ in range(qty):
                    if STOP_EVENT.is_set():
                        break
                    pyperclip.copy(txt)
                    pyautogui.hotkey("ctrl", "v")
            elif stype in ("Sao chép Clipboard", "copy_text"):
                pyperclip.copy(value if value != "" else detail)
            elif stype in ("Chụp màn hình", "screenshot"):
                out_img = resolve_user_path(value or detail)
                if not out_img or not re.search(r"\.(png|jpg|jpeg)$", out_img, re.I):
                    fname = f"duongkaka_shot_{time.strftime('%Y%m%d_%H%M%S')}.png"
                    out_img = os.path.join(os.path.expanduser("~"), "Desktop", fname)
                os.makedirs(os.path.dirname(out_img), exist_ok=True)
                pyautogui.screenshot(out_img)
                push_log(f"Đã lưu ảnh chụp màn hình: {out_img}", "ok")
            elif stype in ("Chạy lệnh Windows", "run_cmd"):
                cmd_str = (value or detail).strip()
                proc = subprocess.run(["cmd.exe", "/c", cmd_str], capture_output=True, text=True, timeout=30)
                out_txt = (proc.stdout or proc.stderr or "").strip()
                if out_txt:
                    push_log(f"CMD output: {out_txt[:300]}", "ok" if proc.returncode == 0 else "warn")
            elif stype == "Dán List":
                pyperclip.copy(list1)
                pyautogui.hotkey("ctrl", "v")
            elif stype in ("Rê / Click chuột", "Click / Tọa độ", "mouse"):
                target_txt = value or detail
                if "cuộn xuống" in target_txt.lower() or "scroll down" in target_txt.lower():
                    pyautogui.scroll(-400 * qty)
                elif "cuộn lên" in target_txt.lower() or "scroll up" in target_txt.lower():
                    pyautogui.scroll(400 * qty)
                else:
                    m = re.search(r"(\d+)\s*,\s*(\d+)", target_txt)
                    x, y = (int(m.group(1)), int(m.group(2))) if m else (540, 320)
                    if "rê chuột" in target_txt.lower():
                        pyautogui.moveTo(x, y, duration=0.2)
                    elif "phải" in target_txt.lower():
                        pyautogui.rightClick(x, y)
                    elif "đúp" in target_txt.lower():
                        pyautogui.doubleClick(x, y)
                    else:
                        pyautogui.click(x, y)
            elif stype in ("Chờ màn hình", "wait"):
                pass
            elif stype == "Xuất Excel":
                exp_dir = str(step.get("excelDir") or "").strip()
                exp_file = str(step.get("excelFile") or "").strip()
                if not exp_dir or not exp_file:
                    full_cand = excel_path
                    if value and ("\\" in value or "/" in value):
                        full_cand = value
                    else:
                        m_path = re.search(r'([A-Za-z]:\\[^\s,;|"]+|Desktop\\[^\s,;|"]+)', detail)
                        if m_path:
                            full_cand = m_path.group(1)
                    full_cand = resolve_user_path(full_cand)
                    if not exp_dir:
                        exp_dir = os.path.dirname(full_cand)
                    if not exp_file:
                        exp_file = os.path.basename(full_cand)
                exp_dir = resolve_user_path(exp_dir) or r"D:\SAP"
                if not exp_dir.endswith(("\\", "/")):
                    exp_dir += "\\"
                exp_file = exp_file or "TEST.xlsx"
                if not re.search(r"\.(xlsx|xls|xlsm|csv)$", exp_file, re.I):
                    exp_file += ".xlsx"
                try:
                    os.makedirs(exp_dir, exist_ok=True)
                except OSError:
                    pass
                target_path = os.path.join(exp_dir, exp_file)
                if payload.get("deleteOldBeforeExport") and target_path and os.path.exists(target_path):
                    try:
                        os.remove(target_path)
                    except OSError:
                        pass

                pyautogui.hotkey("ctrl", "shift", "f7")
                time.sleep(0.7)
                _h, pop_t, _hung = get_active_window_info()
                if pop_t and re.search(r"(spreadsheet|select)", pop_t, re.I):
                    pyautogui.press("enter")
                    time.sleep(0.7)

                used_scripting = False
                sess_exp = find_sap_session("")
                if sess_exp:
                    o_dy_path = o_dy_file = None
                    try:
                        o_dy_path = sess_exp.findById("wnd[1]/usr/ctxtDY_PATH", False)
                        o_dy_file = sess_exp.findById("wnd[1]/usr/ctxtDY_FILENAME", False)
                    except Exception:
                        pass
                    if o_dy_path and o_dy_file:
                        push_log(f"Xuất Excel qua SAP Scripting — Path: {exp_dir} | File: {exp_file}", "info")
                        o_dy_path.text = exp_dir
                        o_dy_file.text = exp_file
                        try:
                            o_btn = sess_exp.findById("wnd[1]/tbar[0]/btn[0]", False)
                            if o_btn:
                                o_btn.press()
                            else:
                                pyautogui.press("enter")
                        except Exception:
                            pyautogui.press("enter")
                        used_scripting = True

                if not used_scripting:
                    push_log(f"Xuất Excel qua Save As — Path: {exp_dir} | File: {exp_file}", "info")
                    save_deadline = time.monotonic() + 10.0
                    while time.monotonic() < save_deadline and not STOP_EVENT.is_set():
                        _h, wt, _hung = get_active_window_info()
                        if wt and re.search(r"(save|lưu|luu|export)", wt, re.I):
                            break
                        if not sleep_interruptible(0.2):
                            break
                    # Dán Path vào thanh địa chỉ (Alt+D)
                    pyautogui.hotkey("alt", "d")
                    time.sleep(0.25)
                    pyperclip.copy(exp_dir)
                    pyautogui.hotkey("ctrl", "v")
                    time.sleep(0.2)
                    pyautogui.press("enter")
                    time.sleep(0.4)
                    # Đặt tên file vào ô File name (Alt+N)
                    pyautogui.hotkey("alt", "n")
                    time.sleep(0.2)
                    pyautogui.hotkey("ctrl", "a")
                    time.sleep(0.1)
                    pyperclip.copy(exp_file)
                    pyautogui.hotkey("ctrl", "v")
                    time.sleep(0.2)
                    pyautogui.press("enter")

                time.sleep(0.7)
                _h, after_t, _hung = get_active_window_info()
                if after_t and "confirm save as" in after_t.lower():
                    pyautogui.hotkey("alt", "y")
                if after_t and "sap gui security" in after_t.lower():
                    pyautogui.hotkey("alt", "a")
                wait_for_file_ready(target_path, step_timeout_sec)
                excel_ctx["path"] = target_path
            elif stype == "Chọn file upload":
                up_dir = resolve_user_path(str(step.get("uploadDir") or r"D:\SAP\UPLOAD\\").strip()) or r"D:\SAP\UPLOAD"
                if not up_dir.endswith(("\\", "/")):
                    up_dir += os.sep
                up_pat = str(step.get("uploadFile") or "*.xlsx").strip() or "*.*"
                up_pick = str(step.get("uploadPick") or "latest").strip().lower()
                up_trig = str(step.get("uploadTrigger") or "none").strip().lower()

                chosen_full = ""
                chosen_name = ""
                if up_pick == "dialog":
                    try:
                        import tkinter as tk
                        from tkinter import filedialog
                        root = tk.Tk()
                        root.withdraw()
                        root.attributes("-topmost", True)
                        chosen_full = filedialog.askopenfilename(
                            title="duongkaka auto — Chọn file upload lên ZWMS",
                            initialdir=up_dir if os.path.isdir(up_dir) else os.path.expanduser("~"),
                            filetypes=[("Files", up_pat), ("All files", "*.*")],
                        )
                        root.destroy()
                    except Exception as exc:
                        raise RuntimeError(f"Không mở được hộp chọn file: {exc}")
                    if not chosen_full:
                        raise RuntimeError("Người dùng đã hủy chọn file upload.")
                    up_dir = os.path.dirname(chosen_full) + os.sep
                    chosen_name = os.path.basename(chosen_full)
                elif ("*" in up_pat or "?" in up_pat or up_pick in ("latest", "first")):
                    if not os.path.isdir(up_dir):
                        raise FileNotFoundError(f"Không tìm thấy thư mục upload: {up_dir}")
                    matches = [p for p in glob.glob(os.path.join(up_dir, up_pat)) if os.path.isfile(p)]
                    if not matches:
                        raise FileNotFoundError(f"Không có file nào khớp mẫu '{up_pat}' trong: {up_dir}")
                    if up_pick == "first":
                        matches.sort(key=lambda p: os.path.basename(p).lower())
                    else:
                        matches.sort(key=lambda p: os.path.getmtime(p), reverse=True)
                    chosen_full = matches[0]
                    chosen_name = os.path.basename(chosen_full)
                else:
                    chosen_name = up_pat
                    chosen_full = os.path.join(up_dir, up_pat)
                    if not os.path.isfile(chosen_full):
                        raise FileNotFoundError(f"Không tìm thấy file upload: {chosen_full}")

                push_log(f"Đã chọn file upload ZWMS: {chosen_full}", "ok")
                excel_ctx["path"] = chosen_full

                if up_trig == "f4":
                    pyautogui.press("f4")
                    time.sleep(0.7)

                used_scripting = False
                sess_up = find_sap_session("")
                if sess_up:
                    o_dy_path = o_dy_file = None
                    try:
                        o_dy_path = sess_up.findById("wnd[1]/usr/ctxtDY_PATH", False)
                        o_dy_file = sess_up.findById("wnd[1]/usr/ctxtDY_FILENAME", False)
                    except Exception:
                        pass
                    if o_dy_path and o_dy_file:
                        o_dy_path.text = up_dir
                        o_dy_file.text = chosen_name
                        try:
                            o_btn = sess_up.findById("wnd[1]/tbar[0]/btn[0]", False)
                            if o_btn:
                                o_btn.press()
                            else:
                                pyautogui.press("enter")
                        except Exception:
                            pyautogui.press("enter")
                        used_scripting = True

                if not used_scripting:
                    found_dlg = False
                    dlg_deadline = time.monotonic() + 6.0
                    while time.monotonic() < dlg_deadline and not STOP_EVENT.is_set():
                        _h, wt, _hung = get_active_window_info()
                        if wt and re.search(r"(open|mở|mo|choose|select|browse|upload)", wt, re.I):
                            found_dlg = True
                            break
                        if not sleep_interruptible(0.2):
                            break
                    if found_dlg:
                        pyautogui.hotkey("alt", "d")
                        time.sleep(0.25)
                        pyperclip.copy(up_dir)
                        pyautogui.hotkey("ctrl", "v")
                        time.sleep(0.2)
                        pyautogui.press("enter")
                        time.sleep(0.4)
                        pyautogui.hotkey("alt", "n")
                        time.sleep(0.2)
                        pyautogui.hotkey("ctrl", "a")
                        time.sleep(0.1)
                        pyperclip.copy(chosen_name)
                        pyautogui.hotkey("ctrl", "v")
                        time.sleep(0.2)
                        pyautogui.press("enter")
                    else:
                        pyautogui.hotkey("ctrl", "a")
                        time.sleep(0.08)
                        pyperclip.copy(chosen_full)
                        pyautogui.hotkey("ctrl", "v")

                time.sleep(0.6)
                _h, after_up_t, _hung = get_active_window_info()
                if after_up_t and "sap gui security" in after_up_t.lower():
                    pyautogui.hotkey("alt", "a")
            elif stype == "Mở cửa sổ SAP mới":
                ns_creds = payload.get("credentialsByMode") or {}
                ns_mode = str(step.get("sessionMode") or step.get("mode") or payload.get("mode") or "sap").strip().lower()
                ns_prof = ns_creds.get(ns_mode) if isinstance(ns_creds, dict) else {}
                ns_prof = ns_prof if isinstance(ns_prof, dict) else {}
                ns_conn = str(step.get("connection") or ns_prof.get("connection") or payload.get("connection") or "").strip()
                raw_code = str(step.get("sessionTcode") or value or "").strip()
                clean_code = re.sub(r"^/[oOnN]\s*", "", raw_code).strip()
                cmd_txt = f"/o{clean_code}" if clean_code else "/o"
                ns_lbl = "ZWMS" if ns_mode == "zwms" else "SAP chuẩn"
                push_log(f"Mở cửa sổ mới [{ns_lbl}]" + (f" | Conn={ns_conn}" if ns_conn else "") + f" → {cmd_txt}", "info")

                used_com = False
                sess_ns = find_sap_session(ns_conn)
                if sess_ns:
                    cnt_before = 0
                    try:
                        cnt_before = int(sess_ns.Parent.Children.Count)
                    except Exception:
                        pass
                    if cnt_before >= 6:
                        push_log("[CẢNH BÁO] Kết nối SAP này đã mở tối đa 6 cửa sổ (giới hạn SAP GUI) — hãy đóng bớt 1 cửa sổ.", "warn")
                    if clean_code:
                        try:
                            okcd = sess_ns.findById("wnd[0]/tbar[0]/okcd", False)
                            if okcd:
                                okcd.text = cmd_txt
                                sess_ns.findById("wnd[0]").sendVKey(0)
                                used_com = True
                                push_log(f"Đã mở cửa sổ SAP mới qua Scripting COM: {cmd_txt}", "ok")
                        except Exception:
                            pass
                    else:
                        try:
                            sess_ns.CreateSession()
                            used_com = True
                            push_log("Đã gọi CreateSession() mở cửa sổ SAP mới.", "ok")
                        except Exception:
                            pass
                    if used_com and 0 < cnt_before < 6:
                        deadline_ns = time.monotonic() + 10.0
                        while time.monotonic() < deadline_ns and not STOP_EVENT.is_set():
                            cnt_now = cnt_before
                            try:
                                cnt_now = int(sess_ns.Parent.Children.Count)
                            except Exception:
                                pass
                            if cnt_now > cnt_before:
                                push_log(f"Cửa sổ SAP mới đã sẵn sàng (tổng {cnt_now} cửa sổ).", "ok")
                                break
                            if not sleep_interruptible(0.25):
                                break

                if not used_com:
                    push_log(f"Dùng phím tắt Win32 (Ctrl+/ → {cmd_txt} → Enter) để mở cửa sổ SAP mới.", "info")
                    pyautogui.hotkey("ctrl", "/")
                    time.sleep(0.22)
                    pyautogui.hotkey("ctrl", "a")
                    time.sleep(0.08)
                    pyperclip.copy(cmd_txt)
                    pyautogui.hotkey("ctrl", "v")
                    time.sleep(0.15)
                    pyautogui.press("enter")
                time.sleep(0.35)
            elif stype == "Up Google Sheets":
                if excel_ctx.get("wb") is not None and excel_ctx.get("dirty"):
                    excel_ctx["wb"].save(excel_ctx["path"])
                    excel_ctx["dirty"] = False
                m_path = re.search(r"([A-Za-z]:\\[^\s,;|]+|Desktop\\[^\s,;|]+)", detail)
                src_excel = resolve_user_path(m_path.group(1) if m_path else (excel_ctx.get("path") or excel_path))
                g_creds = payload.get("credentialsByMode") or {}
                g_mode_key = str(step.get("mode") or payload.get("mode") or "sap").strip().lower()
                g_prof = g_creds.get(g_mode_key) if isinstance(g_creds, dict) else {}
                g_prof = g_prof if isinstance(g_prof, dict) else {}
                eff_ggs_id = str(step.get("ggsSheetId") or g_prof.get("ggsSheetId") or ggs_id).strip()
                eff_ggs_tab = str(step.get("ggsSheetName") or g_prof.get("ggsSheetName") or ggs_sheet_name).strip()
                eff_ggs_mode = str(step.get("ggsMode") or g_prof.get("ggsMode") or ggs_mode or "clear_keep_header").strip()
                upload_excel_to_ggs(ggs_url, eff_ggs_id, eff_ggs_mode, src_excel, sheet_name=eff_ggs_tab, secret=ggs_secret)
            else:
                text = (value or detail).split("→")[0].strip()
                pyperclip.copy(text)
                pyautogui.hotkey("ctrl", "v")

            if use_smart and stype != "Xuất Excel":
                wait_for_sap_ready(before_wait, step_timeout_sec, wait_title, min(sec, 1.5))
            elif not sleep_interruptible(min(sec, 1.0) if stype == "Xuất Excel" else sec):
                push_log("Đã dừng giữa bước chờ.", "warn")
                break
        else:
            push_log("Hoàn tất toàn bộ tác vụ trên Windows!", "ok")
    except Exception as exc:
        push_log(f"Lỗi thực thi: {exc}", "error")
    finally:
        if excel_ctx.get("wb") is not None:
            try:
                if excel_ctx.get("dirty"):
                    excel_ctx["wb"].save(excel_ctx["path"])
                    push_log(f"Đã tự động lưu file Excel: {excel_ctx['path']}", "ok")
                excel_ctx["wb"].close()
            except Exception as exc:
                push_log(f"Cảnh báo lưu Excel: {exc}", "warn")
        if excel_ctx.get("open_after") and excel_ctx.get("path") and os.path.exists(excel_ctx["path"]):
            try:
                os.startfile(excel_ctx["path"])
            except Exception:
                pass
        with STATE_LOCK:
            WORKER_STATE["running"] = False
        STOP_EVENT.clear()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        return

    def _send_json(self, code, data):
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-Agent-Token, Access-Control-Request-Private-Network")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if code != 204:
            self.wfile.write(body)

    def _is_authorized(self):
        if not AGENT_TOKEN:
            return True
        return self.headers.get("X-Agent-Token", "") == AGENT_TOKEN

    def do_OPTIONS(self):
        self._send_json(204, {})

    def do_GET(self):
        path = self.path.split("?", 1)[0].rstrip("/")
        meta = {
            "ok": True,
            "agent": "duongkaka-auto-py",
            "version": AGENT_VERSION,
            "hostname": HOSTNAME,
            "username": USERNAME,
            "port": PORT,
            "lanIps": get_lan_ips(),
            "authRequired": bool(AGENT_TOKEN),
        }
        if path == "/status":
            with STATE_LOCK:
                snap = dict(WORKER_STATE)
                snap["logs"] = list(WORKER_STATE["logs"])
            self._send_json(200, {**meta, **snap})
            return
        self._send_json(200, meta)

    def do_POST(self):
        if not self._is_authorized():
            self._send_json(401, {"ok": False, "error": "Sai hoặc thiếu X-Agent-Token."})
            return
        path = self.path.split("?", 1)[0].rstrip("/")
        try:
            length = int(self.headers.get("Content-Length", 0) or 0)
            raw = self.rfile.read(length).decode("utf-8") if length > 0 else "{}"
            payload = json.loads(raw or "{}")
        except (ValueError, json.JSONDecodeError) as exc:
            self._send_json(400, {"ok": False, "error": f"JSON không hợp lệ: {exc}"})
            return

        if path == "/stop":
            STOP_EVENT.set()
            push_log("Nhận lệnh dừng khẩn cấp từ Web Console.", "warn")
            self._send_json(200, {"ok": True, "stopping": True})
            return

        if path == "/upload-excel":
            try:
                src_excel = resolve_user_path(payload.get("excelPath") or r"D:\SAP\TEST.xlsx")
                res = upload_excel_to_ggs(
                    str(payload.get("webappUrl") or payload.get("ggsWebAppUrl") or "").strip(),
                    str(payload.get("sheetId") or payload.get("ggsSheetId") or "").strip(),
                    str(payload.get("mode") or payload.get("ggsMode") or "clear_keep_header"),
                    src_excel,
                    sheet_name=str(payload.get("sheetName") or payload.get("ggsSheetName") or "").strip(),
                    secret=str(payload.get("secret") or payload.get("ggsSecret") or ""),
                )
                self._send_json(200, {"ok": True, **(res or {})})
            except Exception as exc:
                push_log(f"Lỗi upload-excel: {exc}", "error")
                self._send_json(500, {"ok": False, "error": str(exc)})
            return

        if path not in ("/run", ""):
            self._send_json(404, {"ok": False, "error": f"Không hỗ trợ endpoint: {path}"})
            return

        steps = payload.get("steps") or []
        with STATE_LOCK:
            if WORKER_STATE["running"]:
                self._send_json(409, {"ok": False, "error": "Agent đang chạy luồng khác. Hãy dừng trước khi chạy mới."})
                return
            WORKER_STATE["running"] = True
            WORKER_STATE["current_step"] = 0
            WORKER_STATE["total_steps"] = len(steps)
            WORKER_STATE["last_error"] = ""
            WORKER_STATE["last_message"] = "Đang khởi động..."
            WORKER_STATE["logs"] = []

        STOP_EVENT.clear()
        threading.Thread(target=run_steps, args=(payload,), daemon=True).start()
        self._send_json(200, {"ok": True, "stepsCount": len(steps)})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="duongkaka auto Windows Local Agent")
    parser.add_argument("--host", default=HOST, help="Bind host (127.0.0.1 or 0.0.0.0 for LAN)")
    parser.add_argument("--port", type=int, default=PORT, help="Listen port (default 8765)")
    parser.add_argument("--token", default=AGENT_TOKEN, help="Optional X-Agent-Token for LAN security")
    args = parser.parse_args()
    HOST, PORT, AGENT_TOKEN = args.host, args.port, args.token

    # Single-instance check
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{PORT}/ping", timeout=1.0) as r:
            if r.status == 200:
                print(f"Agent đang chạy sẵn trên {HOSTNAME} (port {PORT}).", flush=True)
                raise SystemExit(0)
    except SystemExit:
        raise
    except Exception:
        pass

    print(f"duongkaka auto Local Agent v{AGENT_VERSION} | PC: {HOSTNAME} ({USERNAME}) | http://{HOST}:{PORT}", flush=True)
    if AGENT_TOKEN:
        print("Đã bật bảo vệ X-Agent-Token.", flush=True)
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
