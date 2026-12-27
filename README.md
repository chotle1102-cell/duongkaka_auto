# duongkaka auto — Windows SAP RPA & Google Sheets Sync

Bộ công cụ tự động hóa quy trình **SAP GUI / ZWMS → Excel → Google Sheets** gồm giao diện điều khiển web (chạy offline hoặc qua GitHub Pages), Local Agent Python trên Windows, bộ sinh mã AutoIt v3 (`.au3`), và Google Apps Script receiver.

## Cấu trúc thư mục

```text
duongkaka-auto/
├── index.html                 # Web Console điều khiển tất cả trong một (hỗ trợ GitHub Pages)
├── agent/
│   ├── agent.py               # Windows Local Agent (HTTP 127.0.0.1:8765, đa luồng, dừng khẩn cấp, đẩy Excel -> GGS)
│   └── requirements.txt       # pyautogui, pyperclip, openpyxl
├── apps-script/
│   └── Code.gs                # Google Apps Script doPost() tự ghi Sheet (giữ tiêu đề hoặc nối tiếp dòng cuối)
├── autoit/
│   └── duongkaka_auto.au3     # Mã AutoIt v3 tự sinh, biên dịch được sang .exe
├── .gitignore
└── README.md
```

## Những điểm đã tối ưu so với bản gốc

1. **Quản lý trạng thái hợp nhất & Lưu tự động (`localStorage` + Export/Import JSON)**
   - Toàn bộ cấu hình (Tài khoản SAP, Path `saplogon.exe`, Job & Bước thao tác, List 1, Tác vụ đồng bộ Google Sheets, Quy tắc Popup, Tùy chọn An toàn, Dark Mode) được đồng bộ giữa các tab và lưu tự động.
   - Không lưu mật khẩu mặc định vào file cấu hình nếu chưa bật tùy chọn nhớ mật khẩu; hỗ trợ ẩn/hiện mật khẩu và không xuất lộ mật khẩu thật trong `.au3`.
2. **Bảo mật & Chống lỗi DOM (XSS-safe)**
   - Toàn bộ dữ liệu bước thao tác, tên Job, đường dẫn, ID Sheet đều đi qua hàm `escapeHtml()` trước khi render UI.
3. **Thực thi thật qua Local Agent cho TẤT CẢ luồng (`Chạy tất cả`, `Chạy luồng`, `RUN AUTO NGAY`)**
   - `agent.py` chạy tác vụ trong background thread (`GET /status`, `POST /run`, `POST /stop`) để UI cập nhật tiến độ thực tế và nút **Dừng khẩn cấp** dừng được cả Windows Agent lẫn chế độ mô phỏng.
   - Tích hợp đọc file `.xlsx` (`openpyxl`) và gửi thẳng lên Google Apps Script Web App (`POST`).
4. **Tác vụ tự do ngoài luồng (Nói giọng nói / Mô tả thao tác)**
   - Tab **Tác vụ tự do (Nói/Gõ)** cho phép bấm Mic nói tiếng Việt (`Web Speech API`) hoặc gõ mô tả tự nhiên (ví dụ: *Mở Notepad, chờ 1 giây, gõ "Xin chào", nhấn Enter*).
   - Hỗ trợ: Mở ứng dụng (`Notepad`, `Calculator`, `Chrome`, `Edge`, `Excel`, `Word`, `Explorer`...), Mở URL, Mở file/thư mục, Gõ văn bản Unicode/tiếng Việt, Tổ hợp phím tắt (`Ctrl+S`, `Alt+F4`, `Win+D`...), Click/Cuộn chuột, Chụp màn hình ra Desktop, Chạy lệnh CMD, hoặc lưu thẳng thành Job tái sử dụng.
   - Tùy chọn nhập Gemini API Key để phân tích câu mô tả phức tạp.
5. **Sửa lỗi biên dịch AutoIt (`.au3`) & Apps Script (`Code.gs`)**
   - Bổ sung đầy đủ hàm `_UploadToGoogleSheets()`, `_FocusAndMax()`, hỗ trợ `BlockInput`, xóa file Excel cũ trước khi xuất.
   - `Code.gs` bổ sung `LockService`, chuẩn hóa độ dài dòng (`normalizeRows_`), tìm đúng dòng cuối có dữ liệu (`lastNonEmptyRow_`), và `try/catch` trả JSON lỗi rõ ràng.

## Hướng dẫn sử dụng nhanh

### 1. Chạy Web Console
Mở trực tiếp `index.html` trên trình duyệt (hoặc bật **GitHub Pages** sau khi push lên GitHub).

### 2. Bật Windows Local Agent (để chạy thật trên SAP GUI)
```powershell
cd agent
pip install -r requirements.txt
python agent.py
```

### 3. Cấu hình Google Apps Script (nhận dữ liệu Excel)
1. Mở Google Sheets đích → **Tiện ích mở rộng → Apps Script**.
2. Dán nội dung từ `apps-script/Code.gs`.
3. **Deploy → New deployment → Web app** (`Execute as: Me`, `Who has access: Anyone`).
4. Dán URL Web App vừa deploy vào ô **URL Web App Apps Script** trên tab **Đồng bộ Google Sheets** (hoặc **Khai báo nhanh**).

## Đưa lên GitHub

Nếu máy chưa cài Git / GitHub CLI (`gh`), cài plugin GitHub hoặc Git rồi chạy trong thư mục dự án:

```powershell
git init
git add .
git commit -m "feat: optimize duongkaka auto RPA & Google Sheets sync"
gh repo create duongkaka-auto --public --source=. --remote=origin --push
```
