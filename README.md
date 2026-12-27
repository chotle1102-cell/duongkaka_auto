# duongkaka auto — Windows SAP RPA & Google Sheets Sync

Bộ công cụ tự động hóa quy trình **SAP GUI / ZWMS → Excel → Google Sheets** gồm giao diện điều khiển web (chạy offline hoặc qua GitHub Pages), Local Agent Python trên Windows, bộ sinh mã AutoIt v3 (`.au3`), và Google Apps Script receiver.

## Cấu trúc thư mục

```text
duongkaka-auto/
├── index.html                 # Web Console điều khiển tất cả trong một (hỗ trợ GitHub Pages)
├── agent/
│   ├── Start_Agent.bat        # Khởi chạy 1-click trên Windows (không cần cài Python)
│   ├── agent.ps1              # Windows Local Agent PowerShell 5.1 (HTTP 127.0.0.1:8765, PNA CORS, /upload-excel)
│   ├── agent.py               # Windows Local Agent Python (pyautogui, pyperclip, openpyxl, /upload-excel)
│   └── requirements.txt       # pyautogui, pyperclip, openpyxl
├── apps-script/
│   └── Code.gs                # Google Apps Script v1.2.0 (clear_keep_header | append_last_row | replace_all)
├── autoit/
│   └── duongkaka_auto.au3     # Mã AutoIt v3 tự sinh (PAUSE/ESC hotkey, gọi /upload-excel)
├── .gitignore
└── README.md
```

## Những điểm đã tối ưu & tính năng chính

1. **Quản lý trạng thái hợp nhất & Lưu tự động (`localStorage` + Export/Import JSON)**
   - Đồng bộ toàn bộ cấu hình giữa các tab (Tài khoản SAP, Path `saplogon.exe`, Job & Bước thao tác, List 1, Tab Sheet đích, Tác vụ đồng bộ Google Sheets, Quy tắc Popup, Tùy chọn An toàn, Dark Mode).
   - Hỗ trợ **Chỉnh sửa trực tiếp từng bước** (Sửa / Lên / Xuống / Xóa) trong tab **Job & Bước thao tác**.
   - Không lưu mật khẩu SAP hoặc `Secret GGS` xuống file `.au3`/Git/localStorage.
2. **Bảo mật & Chống lỗi DOM (XSS-safe)**
   - Toàn bộ dữ liệu bước thao tác, tên Job, đường dẫn, ID Sheet đều đi qua hàm `escapeHtml()` trước khi render UI.
3. **Thực thi thật qua Windows Local Agent (`PowerShell Zero-Install` hoặc `Python`)**
   - Hỗ trợ cả 2 chế độ: **1-click `Start_Agent.bat` (`agent.ps1` không cần Python)** và **`agent.py`**.
   - Endpoints trên `http://127.0.0.1:8765`: `GET /status`, `POST /run`, `POST /stop`, và **`POST /upload-excel`** (đọc `.xlsx` / `.csv` / `.tsv` trên Windows rồi đẩy thẳng lên Apps Script Web App).
   - Tích hợp **Test kết nối (GET)**, **Gửi dòng test (POST)** và **Kéo thả `.csv` / `.tsv`** trực tiếp trên trình duyệt trong tab **Đồng bộ Google Sheets**.
4. **Tác vụ tự do ngoài luồng (Nói giọng nói / Mô tả thao tác)**
   - Tab **Tác vụ tự do (Nói/Gõ)** cho phép bấm Mic nói tiếng Việt (`Web Speech API`) hoặc gõ mô tả tự nhiên (ví dụ: *Mở Notepad, chờ 1 giây, gõ "Xin chào", nhấn Enter*).
   - Hỗ trợ: Mở ứng dụng, Mở URL, Mở file/thư mục, Gõ văn bản Unicode, Sao chép Clipboard, Tổ hợp phím tắt, Click/Cuộn chuột, Chụp màn hình ra Desktop, Chạy lệnh CMD, hoặc lưu thẳng thành Job tái sử dụng.
   - Tùy chọn nhập Gemini API Key để phân tích câu mô tả phức tạp.
5. **Hoàn thiện AutoIt (`.au3`) & Apps Script (`Code.gs v1.2.0`)**
   - `_UploadToGoogleSheets()` trong `.au3` định tuyến qua `POST http://127.0.0.1:8765/upload-excel` để đọc file Excel thật trên Windows; tích hợp phím nóng **`PAUSE` / `ESC`** tự nhả `BlockInput(0)`.
   - `Code.gs v1.2.0` bổ sung `LockService`, `normalizeRows_()`, `lastNonEmptyRow_()`, `SHARED_SECRET`, `doGet()` health check và hỗ trợ đủ 3 chế độ `clear_keep_header`, `append_last_row`, `replace_all`.

## Hướng dẫn sử dụng nhanh

### 1. Chạy Web Console
Mở `https://chotle1102-cell.github.io/duongkaka_auto/` (hoặc mở trực tiếp `index.html`).

### 2. Bật Windows Local Agent (chạy thật trên SAP GUI)
- **Cách 1 (Không cần cài Python — khuyên dùng):** Bấm **Tải `Start_Agent.bat`** trên Web Console và nhấp đúp mở file trên Windows.
- **Cách 2 (Dùng Python):**
```powershell
cd agent
pip install -r requirements.txt
python agent.py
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
