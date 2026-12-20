# Quyền riêng tư

Betacom là phần mềm mã nguồn mở (MIT); mọi điều dưới đây đều kiểm tra được trong mã nguồn.

## Kết nối Internet

Betacom không quảng cáo, không thống kê sử dụng và không tự kiểm tra cập nhật. Betacom không kết nối Internet trừ khi bạn bật **Cài đặt → Trả lời tự động (Bot)**.

Khi bật Trả lời tự động, Betacom dùng WinHTTP gọi Zalo Bot Platform (`https://bot-api.zaloplatforms.com`) để nhận tin nhắn gửi tới bot và gửi câu trả lời. Bot Token bạn nhập được lưu trong `config.json` trên máy. Nếu bạn bật AI, nội dung tin nhắn nhận được sẽ được gửi tới endpoint AI do bạn cấu hình; khóa API cũng được lưu trong `config.json`. Betacom không gửi dữ liệu tới máy chủ nào khác.

Trả lời tự động chỉ nhận tin nhắn người dùng gửi tới bot Zalo (Zalo Bot Platform), không đọc tin nhắn trong cửa sổ Zalo PC.

Các phiên Zalo bên trong vẫn kết nối máy chủ của Zalo như khi bạn dùng Zalo bình thường; Betacom không can thiệp vào kết nối đó.

Các link trong app (Trang chủ Betacom, Kiểm tra phiên bản mới, Tải Zalo PC) chỉ mở trình duyệt khi bạn bấm vào.

## Betacom không làm gì với Zalo

- Không sửa file của Zalo, không chèn mã (DLL injection) vào Zalo.
- Không đọc cơ sở dữ liệu tin nhắn của Zalo.
- Không cần quyền Administrator.

## Thông báo tin nhắn mới

Để hiện chấm đỏ và thông báo, Betacom đọc chữ đang hiển thị trong danh sách hội thoại của cửa sổ Zalo qua **UI Automation** — chuẩn hỗ trợ tiếp cận của Windows, giống trình đọc màn hình. Việc này diễn ra hoàn toàn trên máy bạn; nội dung không được lưu lại hay gửi đi.

## Dữ liệu trên máy

Tất cả nằm trong `%LOCALAPPDATA%\Betacom\`:

- `config.json` — tên tài khoản do bạn đặt, màu và các cài đặt.
- `profiles\<id>\` — dữ liệu Zalo của từng tài khoản (do Zalo tạo ra) và ảnh đại diện bạn chọn.
- `log.txt` — nhật ký kỹ thuật (mở app, mở/tắt phiên Zalo, lỗi, sự kiện bot), không chứa nội dung tin nhắn.

Xóa một tài khoản trong Betacom sẽ xóa thư mục dữ liệu của tài khoản đó trên máy.

## Kiểm tra file tải về

Khi bản phát hành có kèm `SHA256SUMS.txt`, so mã băm của file tải về với giá trị trong đó. Tính mã băm trong PowerShell:

```
Get-FileHash .\betacom.exe -Algorithm SHA256
```
