# ALang Sony Drive

App iOS riêng cho ALang: chụp sự kiện bằng Sony A7 V, ảnh JPEG tự bay về iPhone và tự upload lên Google Drive, không cần thao tác gì trong lúc chụp.

Có 2 chế độ:

1. **Chụp realtime (chính)** — App tự chạy FTP server trên iPhone. Máy ảnh bật Auto FTP Transfer, chụp xong tự gửi JPEG qua Wi-Fi/hotspot. App nhận vào hàng đợi và tự upload Google Drive ngay, có retry khi mất mạng, chống trùng.
2. **Ảnh cũ qua cáp (phụ)** — Cắm USB-C, máy ảnh ở chế độ MassStorage(MSC), chọn thư mục DCIM, app quét JPEG mới và upload. Lưu ý: ở chế độ MSC máy ảnh **không chụp được** khi đang cắm cáp, nên chỉ dùng lấy ảnh đã chụp xong.

## Cách dùng realtime khi chụp sự kiện

### Chuẩn bị 1 lần

1. Tạo Google OAuth Client ID (xem mục dưới), mở app > Cài đặt (bánh răng), dán Client ID, bấm **Đăng nhập Google**.
2. Trong Cài đặt, đặt tên folder Drive (mặc định `Sony A7 V`).

### Mỗi buổi chụp

1. Bật **Điểm truy cập cá nhân (Personal Hotspot)** trên iPhone, hoặc nối iPhone và máy ảnh vào cùng một Wi-Fi.
2. Mở app, tab **Chụp realtime**, bấm **Bắt đầu phiên chụp**. App hiện Host / Port / User / Password.
3. Cài đặt trên Sony A7 V:
   - MENU > Network > Wi-Fi > Wi-Fi Settings: nối vào hotspot iPhone (hoặc Wi-Fi chung).
   - MENU > Network > FTP Transfer > FTP Transfer Func. > **FTP Function: On**.
   - Tạo FTP Server mới: nhập **Host, Port (2121), User, Password** đúng như app hiển thị. Secure Protocol: **Off** (FTP thường trong mạng nội bộ), Passive Mode: **On**.
   - **Auto FTP Transfer: On**.
   - **Auto FTP Target: All** (gửi mọi ảnh) hoặc **Protect Only** (chỉ gửi ảnh ALang bấm Protect khi xem lại — hợp khi chỉ muốn gửi ảnh chọn lọc).
   - **RAW+J/H Transfer Target: JPEG** (chỉ gửi JPEG, RAW giữ trên thẻ).
4. Cứ chụp bình thường. Màn hình app hiện lớn: đã nhận bao nhiêu, đã lên Drive bao nhiêu, lỗi bao nhiêu. Không cần bấm gì thêm.
5. Chụp xong bấm **Dừng phiên chụp**.

### Giới hạn iOS chạy nền — quan trọng

- **Giữ app mở, màn hình sáng trong lúc chụp sự kiện** để nhận FTP liên tục. App tự giữ màn hình không tắt khi phiên chụp đang chạy.
- Nếu chuyển app khác hoặc khóa màn hình lâu, iOS có thể tạm dừng FTP server; ảnh máy ảnh gửi lúc đó sẽ lỗi phía máy ảnh và cần gửi lại. Ảnh đã nhận vào app thì không mất: mở lại app, bấm Bắt đầu, app tự upload nốt phần còn thiếu.
- Mất mạng: app tự thử upload lại tối đa 5 lần chờ tăng dần; vẫn lỗi thì ảnh giữ trong máy, phiên sau tự up tiếp.

## Chế độ phụ: lấy ảnh cũ qua cáp USB-C

1. Trên A7 V: MENU > Setup > USB > USB Cnct Mode (PORT1) > **MassStorage(MSC)**.
2. Cắm cáp USB-C dữ liệu vào **USB PORT 1** của máy ảnh và iPhone.
3. Trong app, tab **Ảnh cũ qua cáp** > **Chọn thư mục DCIM** > chọn thư mục DCIM trên thẻ nhớ.
4. App quét JPEG, ảnh đã upload trước đó tự đánh dấu. Chọn ảnh rồi bấm **Upload ảnh đã chọn** hoặc **Upload tất cả ảnh mới**.

## Tạo Google OAuth Client ID (làm 1 lần, khoảng 5 phút)

1. Mở https://console.cloud.google.com, tạo project mới.
2. **APIs & Services > Library**: tìm và bật **Google Drive API**.
3. **OAuth consent screen**: chọn **External**, điền tên app, thêm email Google của ALang vào **Test users**.
4. **Credentials > Create Credentials > OAuth client ID**: loại **iOS**, điền **Bundle ID**: `com.alang.sonydrive`.
5. Sao chép **Client ID** (client iOS không có Client Secret), dán vào app > Cài đặt > Lưu > Đăng nhập Google.

App chỉ xin quyền `drive.file`: chỉ nhìn thấy và tạo file/folder do chính app tạo trên Drive, không đọc toàn bộ Drive của ALang. Refresh token lưu trong Keychain của iPhone.

Bundle ID của app: `com.alang.sonydrive`.

## Build IPA bằng GitHub Actions

1. ALang tạo repo GitHub trống mới (public), đẩy toàn bộ thư mục này lên.
2. File `build-ipa.yml` đang để ở thư mục gốc theo quy ước: ALang chuyển nó vào `.github/workflows/build-ipa.yml` trong giao diện web GitHub (một lần duy nhất).
3. Mỗi lần đẩy code lên nhánh `main`, GitHub Actions tự build trên máy macOS và cho tải artifact **ALangSonyDrive-unsigned-ipa**.
4. Tải file `.ipa` về, ký và cài bằng sideloader quen thuộc của ALang (AltStore/SideStore/ứng dụng ký bằng chứng chỉ của ALang).

## Cấu trúc code

- `ALangSonyDrive/FTPServer.swift` — FTP server trên iPhone (Network framework, passive mode).
- `ALangSonyDrive/AppStore.swift` — phiên chụp realtime, hàng đợi upload tự động + retry, quét DCIM chống trùng.
- `ALangSonyDrive/DriveAuth.swift` — OAuth2 PKCE tự implement, refresh token trong Keychain.
- `ALangSonyDrive/DriveUploader.swift` — Google Drive API, resumable upload từng khúc 8 MB.
- `ALangSonyDrive/ContentView.swift` — giao diện tiếng Việt, nút lớn, trạng thái realtime.
- `ALangSonyDrive/SettingsView.swift` — Cài đặt Client ID, folder Drive, hướng dẫn tạo OAuth client.
- `project.yml` — cấu hình XcodeGen sinh project khi build.
- `build-ipa.yml` — workflow GitHub Actions build unsigned IPA (để ở root, ALang tự chuyển vào `.github/workflows`).
