[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md) · [日本語](README.ja.md) · [Tiếng Việt](README.vi.md)

# <img src="docs/icon.png" width="48" height="48" align="absmiddle" alt=""> TheOne — Trình chỉnh sửa video và âm thanh cho Mac

[Trang web](https://jianyinlyu.github.io/TheOne/?lang=vi) · [Tải bản xem trước 1](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.1)

TheOne là trình biên tập mã nguồn mở dành cho macOS. Bạn có thể cắt dựng video, trộn âm thanh, chỉnh màu và xuất bản dựng ngay trên một dòng thời gian.

## Tính năng chính

- Biên tập nhiều rãnh video và âm thanh với thao tác dồn khoảng trống, điểm đánh dấu, chuyển cảnh, thay đổi tốc độ, văn bản và phụ đề.
- Chỉnh màu bằng bánh xe màu và LUT, thêm hạt phim, mặt nạ hoặc chế độ hòa trộn.
- Trộn nhạc và lời thoại bằng các nút điều khiển rãnh, đồng hồ mức âm, EQ, tách giọng nói và mức âm lượng mục tiêu.
- Tìm tư liệu theo cảnh hoặc lời thoại, rồi xuất video ngang, dọc hoặc vuông.
- Dùng Magic với mô hình chạy trên Mac hoặc kết nối Claude, ChatGPT/Codex hay Gemini qua công cụ tương ứng.

## Ngôn ngữ

Giao diện hỗ trợ tiếng Việt, tiếng Anh, tiếng Trung phồn thể, tiếng Trung giản thể và tiếng Nhật. TheOne sử dụng ngôn ngữ ưu tiên mà macOS cung cấp cho ứng dụng.

## Cài đặt

Tải [bản xem trước của TheOne](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.1), mở tệp DMG rồi kéo TheOne vào thư mục Ứng dụng. Bản này được ký cục bộ và chưa được Apple công chứng nên macOS có thể chặn ứng dụng khi mở lần đầu. Trang phát hành có mã kiểm tra SHA-256.

TheOne có thể mở dự án `.room` của Editroom và dự án `.cutplay` của Cut and Play. Bạn có thể cài TheOne và Editroom trên cùng một máy Mac, với cài đặt riêng cho từng ứng dụng.

## Biên dịch

Cần máy Mac dùng chip Apple và chạy macOS 14 trở lên. Để biên dịch từ mã nguồn, mở `Editroom.xcodeproj` bằng Xcode 26 trở lên rồi chạy scheme **Editroom**. Ứng dụng tạo ra là `TheOne.app`.

Chạy `./scripts/release.sh` để tạo DMG ký cục bộ, chưa được Apple công chứng, cùng mã kiểm tra SHA-256 trong `dist/`. Mô hình Magic chạy trên thiết bị cần macOS 26 trở lên và Apple Intelligence.

## Giấy phép

TheOne phát triển từ [Editroom](https://github.com/robbietilton/Editroom) của Wonder Assembly LLC. Thông báo bản quyền gốc và giấy phép MIT được giữ trong [LICENSE](LICENSE) và đi kèm ứng dụng.

[FFmpeg](Vendor/ffmpeg/README.md) chạy dưới dạng chương trình riêng theo giấy phép GNU LGPL 2.1 trở lên.
