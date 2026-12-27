"""
duongkaka auto — Windows Local Agent (agent.py)
Cài 1 lần: pip install -r requirements.txt
Chạy nền:  python agent.py  (lắng nghe tại http://127.0.0.1:8765)
"""

import json
import os
import re
import subprocess
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pyautogui
import pyperclip

try:
    import openpyxl
except ImportError:
    openpyxl = None

pyautogui.FAILSAFE = True
pyautogui.PAUSE = 0.05

HOST = "127.0.0.1"
PORT = 8765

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


def parse_delay_sec(raw_delay, default_sec=1.0):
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
    rows = read_excel_rows(xlsx_path, skip_header=True)
    body = json.dumps({
        "sheetId": extract_sheet_id(sheet_id),
        "sheetName": sheet_name,
        "mode": mode or "clear_keep_header",
        "secret": secret or "",
        "rows": rows,
    }, default=str).encode("utf-8")
    req = urllib.request.Request(
        webapp_url,
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        res_text = resp.read().decode("utf-8", errors="replace")
    res_json = json.loads(res_text)
    if not res_json.get("ok"):
        raise RuntimeError(f"Apps Script trả lỗi: {res_json.get('error', res_text)}")
    push_log(f"Đã ghi {res_json.get('written', len(rows))} dòng vào Google Sheet ({res_json.get('sheet', '')})", "ok")


def press_combo_or_key(detail, qty):
    d = detail.lower()
    hotkey_map = [
        ("ctrl + shift + f7", ("ctrl", "shift", "f7")),
        ("ctrl+shift+f7", ("ctrl", "shift", "f7")),
        ("ctrl + space", ("ctrl", "space")),
        ("ctrl + f9", ("ctrl", "f9")),
        ("shift + f5", ("shift", "f5")),
        ("alt + f4", ("alt", "f4")),
        ("ctrl + a", ("ctrl", "a")),
        ("ctrl + c", ("ctrl", "c")),
        ("ctrl + v", ("ctrl", "v")),
    ]
    for pattern, keys in hotkey_map:
        if pattern in d:
            for _ in range(qty):
                if STOP_EVENT.is_set():
                    return
                pyautogui.hotkey(*keys)
            return

    single_map = [
        ("tab", "tab"),
        ("enter", "enter"),
        ("esc", "esc"),
        ("↓", "down"),
        ("down", "down"),
        ("↑", "up"),
        ("up", "up"),
        ("→", "right"),
        ("right", "right"),
        ("←", "left"),
        ("left", "left"),
        ("f8", "f8"),
    ]
    for pattern, key in single_map:
        if pattern in d:
            for _ in range(qty):
                if STOP_EVENT.is_set():
                    return
                pyautogui.press(key)
            return


def run_steps(payload):
    sap_path = payload.get("sapPath") or r"C:\Program Files (x86)\SAP\FrontEnd\SAPgui\saplogon.exe"
    steps = payload.get("steps") or []
    user = str(payload.get("user") or "").strip()
    password = str(payload.get("pass") or "")
    list1 = str(payload.get("list1") or "")
    excel_path = str(payload.get("excelPath") or r"D:\SAP\TEST.xlsx")
    ggs_url = str(payload.get("ggsWebAppUrl") or "").strip()
    ggs_id = str(payload.get("ggsSheetId") or "").strip()
    ggs_mode = str(payload.get("ggsMode") or "clear_keep_header")
    ggs_secret = str(payload.get("ggsSecret") or "")

    with STATE_LOCK:
        WORKER_STATE["running"] = True
        WORKER_STATE["current_step"] = 0
        WORKER_STATE["total_steps"] = len(steps)
        WORKER_STATE["last_error"] = ""

    push_log(f"Bắt đầu thực thi {len(steps)} bước...", "ok")
    try:
        for idx, step in enumerate(steps, start=1):
            if STOP_EVENT.is_set():
                push_log("Đã dừng theo lệnh người dùng.", "warn")
                break
            with STATE_LOCK:
                WORKER_STATE["current_step"] = idx

            stype = step.get("type", "")
            detail = str(step.get("detail", ""))
            qty = max(1, int(step.get("qty") or 1))
            sec = parse_delay_sec(step.get("delay"), 1.0)
            push_log(f"Bước {idx}/{len(steps)}: [{stype}] {detail} (×{qty})")

            if stype == "Đăng nhập":
                if os.path.exists(sap_path):
                    subprocess.Popen([sap_path])
                else:
                    push_log(f"Cảnh báo: không tìm thấy {sap_path}, vẫn tiếp tục nếu SAP đang mở.", "warn")
                if not sleep_interruptible(sec):
                    break
                if user:
                    pyperclip.copy(user)
                    pyautogui.hotkey("ctrl", "v")
                    pyautogui.press("tab")
                if password:
                    pyperclip.copy(password)
                    pyautogui.hotkey("ctrl", "v")
                    pyautogui.press("enter")
            elif stype in ("Chọn phím", "Phím"):
                press_combo_or_key(detail, qty)
            elif stype == "Dán List":
                pyperclip.copy(list1)
                pyautogui.hotkey("ctrl", "v")
            elif stype in ("Rê / Click chuột", "Click / Tọa độ"):
                m = re.search(r"(\d+)\s*,\s*(\d+)", detail)
                x, y = (int(m.group(1)), int(m.group(2))) if m else (540, 320)
                if "rê chuột" in detail.lower():
                    pyautogui.moveTo(x, y, duration=0.2)
                elif "đúp" in detail.lower():
                    pyautogui.doubleClick(x, y)
                else:
                    pyautogui.click(x, y)
            elif stype == "Chờ màn hình":
                pass
            elif stype == "Xuất Excel":
                pyautogui.hotkey("ctrl", "shift", "f7")
                if not sleep_interruptible(1.0):
                    break
                m_path = re.search(r"([A-Za-z]:\\[^\s]+|Desktop\\[^\s]+)", detail)
                target_path = m_path.group(1) if m_path else excel_path
                if target_path.lower().startswith("desktop\\"):
                    target_path = os.path.join(os.path.expanduser("~"), target_path)
                if payload.get("deleteOldBeforeExport") and os.path.exists(target_path):
                    try:
                        os.remove(target_path)
                    except OSError:
                        pass
                pyperclip.copy(target_path)
                pyautogui.hotkey("ctrl", "v")
                pyautogui.press("enter")
            elif stype == "Up Google Sheets":
                m_path = re.search(r"([A-Za-z]:\\[^\s]+)", detail)
                src_excel = m_path.group(1) if m_path else excel_path
                upload_excel_to_ggs(ggs_url, ggs_id, ggs_mode, src_excel, secret=ggs_secret)
            else:
                text = detail.split("→")[0].strip()
                pyperclip.copy(text)
                pyautogui.hotkey("ctrl", "v")

            if not sleep_interruptible(sec):
                push_log("Đã dừng giữa bước chờ.", "warn")
                break
        else:
            push_log("Hoàn tất toàn bộ chu trình trên Windows!", "ok")
    except Exception as exc:
        push_log(f"Lỗi thực thi: {exc}", "error")
    finally:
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
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self._send_json(204, {})

    def do_GET(self):
        if self.path == "/status":
            with STATE_LOCK:
                snap = dict(WORKER_STATE)
                snap["logs"] = list(WORKER_STATE["logs"][-40:])
            self._send_json(200, {"ok": True, "agent": "duongkaka-auto", **snap})
            return
        self._send_json(200, {"ok": True, "agent": "duongkaka-auto", "port": PORT})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length).decode("utf-8") if length > 0 else "{}"
        payload = json.loads(raw or "{}")

        if self.path == "/stop":
            STOP_EVENT.set()
            push_log("Nhận lệnh dừng khẩn cấp từ Web Console.", "warn")
            self._send_json(200, {"ok": True, "stopping": True})
            return

        with STATE_LOCK:
            already_running = WORKER_STATE["running"]
        if already_running:
            self._send_json(409, {"ok": False, "error": "Agent đang chạy luồng khác. Hãy dừng trước khi chạy mới."})
            return

        STOP_EVENT.clear()
        steps = payload.get("steps") or []
        threading.Thread(target=run_steps, args=(payload,), daemon=True).start()
        self._send_json(200, {"ok": True, "stepsCount": len(steps)})


if __name__ == "__main__":
    print(f"duongkaka auto Local Agent đang lắng nghe tại http://{HOST}:{PORT}", flush=True)
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
