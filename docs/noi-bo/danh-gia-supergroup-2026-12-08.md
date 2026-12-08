# Đánh giá: nâng group Telegram lên supergroup (08/12/2026)

Cập nhật cùng ngày: Hưng chọn làm ngay, nâng lúc 09:18. Thực tế chỉ group Hermes cần đổi (group cảnh báo là group khác), nên chỉ sửa env Hermes và chạy lại setup approver; thêm Talos Action làm admin không quyền mới trả lời được. Xem nhật ký 08/12.

Bản đánh giá trước khi làm (giữ nguyên bên dưới).

Gốc: 04/12 bot Talos Action không trả lời được vào tin người hỏi (`replied: false`), vì group thường đánh số tin riêng cho từng bot (Hermes 158, Talos Action 7). Supergroup dùng chung một dãy số tin cho mọi bot.

## Được gì

- Tin duyệt của Talos Action trả lời thẳng vào tin người hỏi: code đã có sẵn (`reply_parameters`, `allow_sending_without_reply`), không phải sửa.
- Thứ tự hội thoại rõ hơn khi nhiều yêu cầu cùng lúc (mỗi tin duyệt gắn với câu hỏi gốc).
- Thêm tuỳ chọn về sau: topic riêng cho cảnh báo / hỏi đáp / duyệt, quyền admin chi tiết, ghim tin, thành viên mới xem được lịch sử.

## Mất gì, tốn gì

- Không lùi được: Telegram không cho hạ supergroup về group thường.
- Mã group đổi (dạng `-100...`). Mã cũ trả lỗi "group chat was upgraded" kèm `migrate_to_chat_id`, các bên gửi tin hỏng cho tới khi sửa. Chỗ phải sửa (6):
  1. `platform/monitoring/values.yaml` Alertmanager `chat_id` (push, Argo CD sync)
  2. `platform/monitoring/values.yaml` Grafana contact point `chatid` (cùng commit)
  3. Hermes env `TELEGRAM_GROUP_ALLOWED_CHATS` (và home channel nếu có) trên host2, restart gateway
  4. approver `TG_CHAT_ID`: chạy lại `k8s-action-setup.sh`
  5. `talos-watchdog.sh` `TG_CHAT_ID`
  6. `talos-upstream-check.sh` `TG_CHAT_ID` (`talos-log-report-send.sh` đọc từ env Hermes, theo mục 3)
- Phiên Hermes theo group (`group_sessions_per_user`) gắn với mã chat: mất ngữ cảnh phiên cũ (chấp nhận được, phiên vẫn hay `/new`).
- Trong lúc chuyển, cảnh báo có thể mất vài phút: làm khi cụm ổn định, không có sự cố mở.
- Mã group nằm trong repo public từ trước (không phải secret), mã mới cũng vậy.

## Cách khác không cần supergroup

- Tin duyệt chép lại một dòng câu hỏi gốc ("Hưng hỏi lúc 09:05: restart demo-app") thay cho reply: sửa approver nhỏ, lùi dễ, nhưng không nhảy tới tin gốc được.
- Để nguyên: Hermes đã chỉ đáp một dòng, nhầm lẫn thấp khi một người dùng.

## Đề xuất

Chưa cần ngay: lab ít người dùng, cách chép câu hỏi gốc đủ dùng. Nếu nâng thì làm vào ngày cả buổi (T6), theo đúng 6 chỗ trên trong một lần, thử lại: cảnh báo test qua Alertmanager, watchdog, một lần duyệt restart demo, kiểm `replied: true` trong `audit.log`.
