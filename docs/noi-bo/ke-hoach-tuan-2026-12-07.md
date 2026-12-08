# Kế hoạch tuần 07–11/12/2026

Lab `talos-kvm`. Mỗi ngày: bật host2, đăng nhập portal, kiểm sáng; cuối ngày ghi nhật ký, push main, `~/bin/talos-cluster-stop.sh`.

## Hạn trong và gần tuần

| Hạn | Việc | Ghi chú |
|---|---|---|
| 31/12 | 2 mục ignore CVE Longhorn trong `platform/image-scan/image-scan.yaml` | nginx xong 07/12 (1.31.7). Longhorn 1.13.1 chưa ra (mới nhất 1.12.2, 1.10.5) |

## Lịch

| Ngày | Giờ Hưng | Việc chính |
|---|---|---|
| T2 07/12 | Cả ngày | Kiểm sáng sau khởi động lạnh (5 mục), quyết rule `KubeAPIShortOutage`; Hermes: kiểm approver, thử restart demo qua Telegram; kế hoạch tuần |
| T3 08/12 | Sáng tới 10:45, chiều tới 15:30 | Kiểm sáng: KSM không còn restart lúc khởi động lạnh, `KubeAPIShortOutage` không bật, image-scan 09:45 `critical_images=0`. (nginx, orphans, timeout Hermes đã xong 07/12) |
| T4 09/12 | Sáng | Kiểm sáng: `AlertmanagerClusterDown` không bật lúc khởi động lạnh (adf2d69), tin cảnh báo Telegram vẫn tới group cảnh báo. (Hermes tin trùng, supergroup đã xong 08/12). Tiếp audit LLM: thử hook mới (đã sửa, chưa commit), cài approver 8b662f2 + hook bằng `setup-host2.sh` và `k8s-action-setup.sh`; khoá code Hermes khỏi user hermes (chown root + chattr); cân nhắc giới hạn mạng ra |
| T5 10/12 | Sáng tới 10:45, chiều tới 15:30 | Kiểm lại Longhorn release (08/12: mới nhất 1.12.2, 1.10.5, chưa có 1.13.1 hay rc). nginx không còn việc (1.31.7 từ 07/12, vẫn là tag mới nhất 08/12) |
| T6 11/12 | Cả ngày | Nếu Longhorn 1.13.1 ra: soạn `ke-hoach-longhorn-1.13.1.md` (chưa nâng). Tổng kết tuần vào `bao-cao.md` |

Nâng Longhorn là việc lớn: chỉ lập kế hoạch tuần này, chạy khi có ngày trống cả ngày và đã có bản Velero mới.

## Việc cho Phúc (nếu Phúc đi làm)

Phúc tự chạy lệnh trên máy mình, Hưng/Claude soạn lệnh.

1. Theo dõi tag nginx-unprivileged mỗi sáng, báo khi có `1.31.9-alpine-slim` hoặc `1.30.7-alpine-slim`.
2. Thử Hermes qua Telegram (hỏi đáp chỉ đọc, một lần duyệt restart demo) và ghi lại chỗ khó dùng.
3. Đọc `docs/de-xuat-hermes-hanh-dong.md`, góp ý mục 6 "Đã cân nhắc".

## Ngoài phạm vi tuần

- GCP chỉ sửa qua Terraform; trial GCP hết 22/01/2027, `ghcr-pull` hết 13/01/2027: đưa vào kế hoạch tuần 04/01.
