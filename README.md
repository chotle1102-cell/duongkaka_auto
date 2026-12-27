# duongkaka auto — Windows SAP RPA & Google Sheets Sync

Bộ công cụ tự động hóa quy trình **SAP GUI / ZWMS → Excel → Google Sheets** gồm giao diện điều khiển web (chạy offline hoặc qua GitHub Pages), Local Agent Python trên Windows, bộ sinh mã AutoIt v3 (`.au3`), và Google Apps Script receiver.

## Cấu trúc thư mục

```text
duongkaka-auto/
├── index.html                 # Web Console điều khiển tất cả trong một (hỗ trợ GitHub Pages)
├── agent/
│   ├── Install_AutoStart.bat  # Cài đặt 1-click tự bật Agent ngầm cùng Windows (không cần Admin/Python)
│   ├── Start_Agent.bat        # Khởi chạy 1-click trên Windows (tự cập nhật từ GitHub, hỗ trợ LAN mode)
│   ├── agent.ps1              # Windows Local Agent v2.1.0 (PowerShell 5.1, Excel COM, hostname, X-Agent-Token, /upload-excel)
│   ├── agent.py               # Windows Local Agent v2.1.0 (Python, openpyxl, --host/--port/--token, /upload-excel)
│   └── requirements.txt       # pyautogui, pyperclip, openpyxl
├── apps-script/
│   └── Code.gs                # Google Apps Script v1.2.0 (clear_keep_header | append_last_row | replace_all)
├── autoit/
│   └── duongkaka_auto.au3     # Mã AutoIt v3 tự sinh (PAUSE/ESC hotkey, gọi /upload-excel)
├── .gitignore
└── README.md
```

## Những điểm đã tối ưu & tính năng chính

1. **2 chế độ đăng nhập riêng biệt (`SAP chuẩn` | `ZWMS riêng`) & Quản lý Job hợp nhất**
   - **`SAP chuẩn`** và **`ZWMS riêng`** lưu độc lập User, Connection/Hệ thống, Client, Đường dẫn `.exe`/URL, Link/ID Google Sheets, Tên tab Sheet và Chế độ ghi GGS (`clear_keep_header` | `append_last_row` | `replace_all`).
   - Hỗ trợ **Setup auto mẫu** theo chế độ đang chọn, **Chạy Job này** trực tiếp, **Copy link Job** (`#jobcfg=...`, không bao giờ kèm mật khẩu/secret), và **Chỉnh sửa trực tiếp từng bước** (Sửa / Lên / Xuống / Xóa).
   - Không lưu mật khẩu SAP/ZWMS, `Secret GGS` hay `Token Agent` xuống file `.au3`/Git/`localStorage`/URL.
2. **Cài Agent 1 lần duy nhất — Mở link web là chạy (`duongkaka://start`)**
   - **`Install_AutoStart.bat`**: chạy **đúng 1 lần** trên mỗi máy Windows (không cần Python/Admin) → tự cài vào `%LOCALAPPDATA%\DuongKakaAuto\`, tạo Startup launcher chạy ngầm + tự cập nhật `agent.ps1` từ GitHub, và đăng ký giao thức **`duongkaka://start`** (`HKCU\Software\Classes\duongkaka`). Lỡ tắt Agent chỉ cần bấm **Bật ngầm Agent** ngay trên link web. Gỡ cài đặt: `Install_AutoStart.bat remove`.
   - **`Start_Agent.bat`**: tùy chọn chạy tạm không cài đặt (tự cập nhật từ GitHub, kiểm tra single-instance).
   - **Chế độ LAN đa máy tính**: `Start_Agent.bat lan <token>` (hoặc `python agent.py --host 0.0.0.0 --token <token>`), sau đó thêm URL `http://<IP_LAN>:8765` vào thanh **Máy chạy Agent** trên Web Console (tự hiển thị `Online: <COMPUTERNAME>`).
3. **Bộ phân tích đa bước tiếng Việt & Engine `Thao tác Excel` trực tiếp (COM / `openpyxl`)**
   - Tab **Tác vụ tự do (Nói/Gõ)** xử lý chính xác mô tả **đa bước**: danh sách đánh số (`1. ... 2. ...`, `Bước 1: ...`), câu nối tiếng Việt (`sau đó`, `tiếp theo`, `rồi`, `xong`, `và <hành động>`), dấu phẩy/chấm/mũi tên (`→`, `->`), câu nói liền không dấu phẩy, và bảo vệ nội dung trong ngoặc kép (`"..."`).
   - Hỗ trợ bước **`Thao tác Excel`** chạy **trực tiếp qua Excel COM (`agent.ps1`) hoặc `openpyxl` (`agent.py`)** không dùng phím tắt ribbon dễ lỗi hay khóa file: `open_file`, `rename_sheet`, `add_sheet`, `delete_sheet`, `select_sheet`, `copy_sheet`, `write_cell` (cả `ghi ô A1 giá trị "X"` và `ghi "X" vào ô A1`), `clear_sheet` (giữ tiêu đề hoặc toàn bộ), `autofit`, `save_file`, `close_excel`.
   - Ví dụ mô tả chạy thẳng: `Mở file Excel D:\SAP\TEST.xlsx. Đổi tên sheet Sheet1 thành TonKho. Ghi "Tổng hợp" vào ô A1. Căn chỉnh cột. Lưu file. Up lên Google Sheets.`
   - Hỗ trợ xem tổng thời gian ước tính, **Thêm bước / Sửa / Lên / Xuống / Xóa**, hoặc lưu thẳng thành Job tái sử dụng.
4. **Thực thi thật & Đồng bộ Google Sheets (`POST /upload-excel` + `Code.gs v1.2.0`)**
   - Endpoints trên Agent: `GET /ping`, `GET /status`, `POST /run`, `POST /stop`, `POST /upload-excel` (đọc `.xlsx` / `.csv` / `.tsv` rồi đẩy lên Apps Script).
   - Tab **Đồng bộ Google Sheets** có **Test kết nối (GET)**, **Gửi dòng test (POST)**, **Đẩy qua Agent**, và **kéo thả `.csv` / `.tsv`** trực tiếp từ trình duyệt.
5. **Hoàn thiện AutoIt (`.au3`)**
   - `_UploadToGoogleSheets()` định tuyến qua `POST http://127.0.0.1:8765/upload-excel`; tích hợp phím nóng **`PAUSE` / `ESC`** tự nhả `BlockInput(0)`.

## Hướng dẫn sử dụng nhanh

### 1. Chạy Web Console
Mở `https://chotle1102-cell.github.io/duongkaka_auto/` (hoặc mở trực tiếp `index.html`).

### 2. Bật Windows Local Agent trên 1 hoặc nhiều máy tính
- **Khuyên dùng (Tự bật mỗi khi mở máy, không cần Python):** Tải **`Install_AutoStart.bat`** trên Web Console và nhấp đúp chạy 1 lần trên mỗi máy tính.
- **Chạy ngay không cài đặt:** Tải **`Start_Agent.bat`** và nhấp đúp.
- **Điều khiển máy khác trong mạng LAN:** Trên máy đích chạy `Start_Agent.bat lan <mat_ma>`, rồi chọn/lưu `http://<IP_MAY_DICH>:8765` + `Token Agent` trên thanh **Máy chạy Agent**.
- **Hoặc dùng Python:**
```powershell
cd agent
pip install -r requirements.txt
python agent.py --host 127.0.0.1 --port 8765
```

### 3. Cấu hình Google Apps Script (nhận dữ liệu Excel / CSV)
1. Mở Google Sheets đích → **Tiện ích mở rộng → Apps Script**.
2. Dán nội dung từ `apps-script/Code.gs` (hoặc copy trên tab **Đồng bộ Google Sheets**).
3. **Deploy → New deployment → Web app** (`Execute as: Me`, `Who has access: Anyone`).
4. Dán URL Web App `/exec` vào ô **URL Web App Apps Script** trên Web Console → bấm **Test kết nối (GET)** và **Gửi dòng test (POST)**.

## Đưa lên GitHub

```powershell
git init
git add .
git commit -m "feat: optimize duongkaka auto RPA & Google Sheets sync"
gh repo create duongkaka_auto --public --source=. --remote=origin --push
```
