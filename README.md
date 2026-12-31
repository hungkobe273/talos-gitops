# talos-gitops

Repo GitOps của cụm talos-kvm (Talos Linux, 1 control plane + 2 worker trên kvm-host2, thêm worker w3 trên Google Cloud nối bằng KubeSpan). Argo CD đọc repo này và đưa cụm về đúng trạng thái khai báo ở đây; không `kubectl apply` tay cho ứng dụng.

## Tài liệu

| File | Nội dung |
|---|---|
| [docs/bao-cao.md](docs/bao-cao.md) | Báo cáo hiện trạng: tóm tắt, bảo mật, vận hành, sự cố, giới hạn, việc tiếp theo |
| [docs/kien-truc.md](docs/kien-truc.md) | Sơ đồ tổng thể, hạ tầng, luồng đưa code lên production, bảng thành phần và phiên bản |
| [docs/truy-cap.md](docs/truy-cap.md) | Link và cách đăng nhập các giao diện (Argo CD, Grafana, Headlamp, Vault, ...) |
| [docs/nhat-ky-thay-doi.md](docs/nhat-ky-thay-doi.md) | Nhật ký thay đổi theo ngày, kể cả thay đổi ngoài repo |
| [docs/ke-hoach-db-ha.md](docs/ke-hoach-db-ha.md) | Kế hoạch và kết quả thực hành HA database (MySQL, Redis, SQL Server) |
| [docs/khoi-phuc-tham-hoa.md](docs/khoi-phuc-tham-hoa.md) | Khôi phục khi mất worker, cp1, host2 hoặc cả cụm |
| [docs/ke-hoach-chuyen-cum.md](docs/ke-hoach-chuyen-cum.md) | Chuẩn bị chuyển sang cụm Talos mới: bảng 29 app, phụ thuộc, việc còn chờ |
| [docs/han-credential.md](docs/han-credential.md) | Bảng hạn credential |
| [docs/luu-tru/ke-hoach-w3-gcp.md](docs/luu-tru/ke-hoach-w3-gcp.md) | Kế hoạch worker w3 trên GCP (KubeSpan), đã duyệt 30/10 |

Quy ước: thay đổi nào làm khác kiến trúc, phiên bản hoặc cách truy cập thì sửa file tương ứng trong `docs/` ngay trong cùng commit, và thêm một dòng vào `docs/nhat-ky-thay-doi.md`.

## Cấu trúc repo

```text
talos-gitops/
├── bootstrap/        # apply tay một lần: root.yaml (app-of-apps), values Argo CD, secret OIDC của Argo CD
├── argocd-apps/      # 29 Application do root quản lý (mỗi file một app)
├── platform/         # values Helm, manifest và SealedSecret của từng thành phần nền tảng
│   ├── traefik, cert-manager, local-path, longhorn, descheduler, argo-rollouts, admission-policies
│   ├── monitoring, headlamp, oauth2-proxy, victoria-logs, otel-collector, image-scan
│   ├── velero, gcp-tools, metrics-server, snapshot-crds, hermes
│   ├── mysql, redis, mssql (database lab, sync tay), redis-cluster (thử, không phải app)
│   ├── keycloak, keycloak-db (chỉ dùng cho diễn tập khôi phục, không còn là app)
│   └── vault, external-secrets, kyverno, cosign (khoá công khai ký image)
├── clusters/new-cluster/  # lớp riêng cho cụm Talos mới (demo-app, mysql, redis), chưa áp ở đâu
├── apps/demo-app/    # Rollout blue-green, AnalysisTemplate (smoke, tỉ lệ lỗi, ZAP), ExternalSecret
└── docs/
```

## Thứ tự đồng bộ (sync wave)

| Wave | App |
|---|---|
| -2 | sealed-secrets, cert-manager |
| -1 | cert-manager-issuers, local-path, longhorn, monitoring |
| 0 | traefik, argo-rollouts, descheduler, descheduler-w3, admission-policies, snapshot-crds, hermes |
| 1 | vault, external-secrets, kyverno, headlamp, gcp-tools, metrics-server, velero, demo-app |
| 2 | victoria-logs |
| 3 | keycloak, otel-collector, image-scan |
| 4 | oauth2-proxy; mysql, redis, mssql (không tự sync, phải sync tay) |

Sealed Secrets và cert-manager lên trước để các app sau giải mã được secret và có chứng chỉ. demo-app đứng sau Vault/External Secrets (lấy `.env`) và Kyverno (kiểm chữ ký image).

## Ai sửa repo này

- **Jenkins** (deploy key có quyền ghi): chỉ sửa `newTag` trong `apps/demo-app/kustomization.yaml` sau khi image qua đủ các cổng và đã ký.
- **Người vận hành**: mọi thay đổi khác, qua commit. Lùi bằng `git revert <hash cụ thể>`.
- **Argo CD** (deploy key chỉ đọc): đọc repo, `selfHeal` đưa cụm về đúng repo nếu có ai sửa tay.

## Dựng lại từ đầu

1. Cài Argo CD: `helm install argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.13 -n argocd --create-namespace -f bootstrap/argocd-values.yaml`
2. `kubectl apply -f bootstrap/argocd-oidc-keycloak-sealed.yaml -f bootstrap/root.yaml`
3. Khoá giải mã Sealed Secrets phải được khôi phục từ backup trước khi các SealedSecret trong repo dùng được. Vault cần khoá trong `vault-init.json` (Shamir, 2 trong 3 khoá); Keycloak cần dữ liệu DB từ backup. Chi tiết trong runbook (ngoài repo).
