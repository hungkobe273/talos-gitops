# Cụm Talos mới: demo-app, MySQL, Redis

Lớp riêng cho cụm mới, **chưa áp ở đâu**. Bối cảnh và thứ tự chuyển: [ke-hoach-chuyen-cum.md](../../docs/ke-hoach-chuyen-cum.md).

Phần chung là chính các thư mục cụm `talos-kvm` đang dùng (`apps/demo-app`, `platform/mysql`, `platform/redis`), không phải bản chép: Jenkins sửa tag demo-app một chỗ, cả hai cụm cùng thấy. Vì vậy sửa phần chung là sửa luôn cụm đang chạy.

| Khác với cụm hiện tại | demo-app | mysql | redis |
|---|---|---|---|
| Lấy từ `settings/settings.yaml` | host, ingress, issuer, Prometheus, kho secret | storageClass, kho secret | storageClass, kho secret |
| Bỏ | ưu tiên w3 của job ZAP, `ghcr-pull` cũ | – | `sentinel-cp` ghim control plane |

## Trước khi áp

1. Điền `settings/settings.yaml`. Repo này public: giá trị nội bộ thì để bản sao trong Git nội bộ.
2. Seal lại `ghcr-pull` bằng khoá của cụm mới, thêm vào `demo-app/`.
3. Tạo secret trong kho secret của cụm mới, cùng đường dẫn: `demo/demo-app`, `mysql/mysql`, `redis/redis`.
4. Kiểm: `kubectl kustomize clusters/new-cluster/demo-app` (rồi `mysql`, `redis`) không còn `CHANGE-ME`.
5. Tạo Argo CD `Application` trỏ vào từng thư mục này. **Không đặt trong `argocd-apps/`**: `root` của cụm cũ sẽ cài luôn lên cụm cũ.

## Cần ở cụm mới

- CRD: Argo Rollouts, External Secrets, Prometheus Operator. Prometheus phải chọn ServiceMonitor của mình (MySQL đang dùng nhãn `release: kps`).
- Node nhận pod thường: MySQL 2, Redis 3 (ba sentinel ở ba node). Chỉ có 2 worker thì xem chú thích trong `redis/kustomization.yaml`.
- MySQL: nhân bản và user `exporter` phải dựng tay một lần (`replicate.sh`, `exporter-user.sh`). Nhãn `db-role=primary` do `mysql-labeler` tự gắn lại, dùng user `exporter`.
- demo-app: job ZAP kéo image khoảng 1,15 GB từ GHCR.
