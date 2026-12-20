# Quyền riêng tư

- Betacom không quảng cáo, không thống kê, không tự kiểm tra cập nhật, và **không kết nối Internet** trừ khi bạn bật **Trả lời tự động (Bot)**. Các link trong menu (Betacom, Kiểm tra phiên bản mới, Tải Zalo) chỉ mở trình duyệt khi bạn bấm.
- Khi bật Trả lời tự động, Betacom gọi Zalo Bot Platform (`https://bot-api.zaloplatforms.com`) để nhận tin nhắn gửi tới bot và gửi câu trả lời; Bot Token được lưu trong `config.json`. Nếu bật AI, nội dung tin nhắn nhận được sẽ được gửi tới endpoint AI do bạn cấu hình; khóa API cũng lưu trong `config.json`.
- Trả lời tự động chỉ nhận tin nhắn gửi tới bot Zalo, không đọc tin nhắn trong Zalo. Betacom không sửa Zalo và không chèn mã vào Zalo.
- Dữ liệu nằm trong `~/Library/Application Support/Betacom/` trên máy bạn.
- Quyền "điều khiển Zalo" (Apple Events) chỉ dùng để gửi lệnh *mở lại cửa sổ* khi bạn bấm chọn một tài khoản.
