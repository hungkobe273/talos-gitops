# Kế hoạch tuần 07–11/12/2026

Lab `talos-kvm`. Mỗi ngày: bật host2, đăng nhập portal, kiểm sáng; cuối ngày ghi nhật ký, push main, `~/bin/talos-cluster-stop.sh`.

## Hạn trong và gần tuần

| Hạn | Việc | Ghi chú |
|---|---|---|
| 31/12 | 6 mục ignore CVE trong `platform/image-scan/image-scan.yaml` | nginx: bản vá là 1.30.7/1.31.9; 07/12 mới có 1.31.7 (chưa vá). Longhorn 1.13.1 chưa ra (mới nhất 1.12.2, 1.10.5) |

## Lịch

| Ngày | Giờ Hưng | Việc chính |
|---|---|---|
| T2 07/12 | Cả ngày | Kiểm sáng sau khởi động lạnh (5 mục), quyết rule `KubeAPIShortOutage`; Hermes: kiểm approver, thử restart demo qua Telegram; kế hoạch tuần |
| T3 08/12 | Sáng tới 10:45, chiều tới 15:30 | Kiểm Docker Hub tag nginx 1.31.9/1.30.7; nếu có: Trivy trên laptop, đổi tag `gcp-tools` tunnel-proxy, bỏ 4 mục ignore. Ghi việc còn lại của Hermes (orphans, timeout) |
| T4 09/12 | Sáng | Hermes: xử lý một việc còn lại từ T2 (ưu tiên timeout duyệt) |
| T5 10/12 | Sáng tới 10:45, chiều tới 15:30 | Kiểm lại nginx và Longhorn release; nếu nginx vẫn chưa có: chọn giữa gia hạn ignore (ghi lý do) hoặc build image nginx từ nguồn đã vá |
| T6 11/12 | Cả ngày | Nếu Longhorn 1.13.1 ra: soạn `ke-hoach-longhorn-1.13.1.md` (chưa nâng). Tổng kết tuần vào `bao-cao.md` |

Nâng Longhorn là việc lớn: chỉ lập kế hoạch tuần này, chạy khi có ngày trống cả ngày và đã có bản Velero mới.

## Việc cho Phúc (nếu Phúc đi làm)

Phúc tự chạy lệnh trên máy mình, Hưng/Claude soạn lệnh.

1. Theo dõi tag nginx-unprivileged mỗi sáng, báo khi có `1.31.9-alpine-slim` hoặc `1.30.7-alpine-slim`.
2. Thử Hermes qua Telegram (hỏi đáp chỉ đọc, một lần duyệt restart demo) và ghi lại chỗ khó dùng.
3. Đọc `docs/de-xuat-hermes-hanh-dong.md`, góp ý mục 6 "Đã cân nhắc".

## Ngoài phạm vi tuần

- GCP chỉ sửa qua Terraform; trial GCP hết 22/01/2027, `ghcr-pull` hết 13/01/2027: đưa vào kế hoạch tuần 04/01.
