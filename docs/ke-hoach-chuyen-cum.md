# Kế hoạch chuyển sang cụm Talos test mới

Soạn 31/12/2026. Trạng thái: **chuẩn bị, chưa chuyển gì**. Ngày 30/12 anh Hưng (mentor) cho biết công ty đã dựng một cụm Talos test mới, có thể bỏ phần Google Cloud và chuyển sang đó. Chưa có thông tin về cụm mới, nên những chỗ phụ thuộc vào nó ghi **[chờ]**.

Nguồn: `argocd-apps/`, `platform/`, `apps/` của repo này; PVC và request RAM đọc từ cụm sáng 31/12.

## 1. Kết luận

1. Trong 29 app, đề xuất **chuyển 6**, **dùng bản có sẵn của cụm mới cho 21** (cụm mới thiếu cái nào mới mang cái đó sang), **bỏ 2** chỉ phục vụ GCP.
2. Không chép nguyên repo sang được. Bốn thứ gắn chặt với cụm cũ: tên miền `*.talos.internal`, 14 SealedSecret, storageClass, và ràng buộc vào node `w3`, w1, w2.
3. Phần của mình tối thiểu cần khoảng **0,9 GiB** request RAM (demo-app, MySQL, Redis), thêm 1 GiB nếu mang cả SQL Server. Mang hết mọi thứ thì khoảng 8 GiB, chưa tính DaemonSet.
4. Việc làm được ngay mà không cần chờ: mục 6.

## 2. Cần biết về cụm mới [chờ]

| # | Câu hỏi | Quyết định điều gì |
|---|---|---|
| 1 | Phạm vi: cả cụm dành cho lab, hay dùng chung và chỉ được một vài namespace? | Có được cài CRD, webhook, ClusterRole không. Chỉ có namespace thì 21 app hạ tầng gần như không mang được |
| 2 | Quyền: cluster-admin hay admin của namespace? Truy cập bằng gì? | Như trên |
| 3 | CPU, RAM, quota cho phần này? | Có mang SQL Server, monitoring riêng hay không |
| 4 | storageClass nào, có snapshot và backup không? | Thay `local-path-retain` và `longhorn` |
| 5 | Chạy 24/7 hay có giờ tắt? | Có cần script tắt bật, tự mở Vault, tự gắn nhãn MySQL như trên host2 không |
| 6 | Đã có sẵn gì: Argo CD, Vault, ingress, cert-manager, monitoring, log, SSO? | Cột "Xử lý" của nhóm B |
| 7 | Có registry nội bộ không? Node có kéo được từ GHCR, Docker Hub, quay.io không? | Đường lấy image, chữ ký cosign |
| 8 | Argo CD của cụm mới có đọc được repo GitHub này không, hay phải dùng Git nội bộ? | Repo này public: thông tin nội bộ của cụm mới không được ghi vào đây |
| 9 | Tên miền và CA nào? | Mọi Ingress, OIDC, `hostAliases` |
| 10 | Kubernetes và Talos phiên bản nào, có extension iscsi-tools không? | Longhorn, API version |

## 3. Bảng app

Cột **Phụ thuộc** chỉ ghi thứ phải sửa khi chuyển. "Ưu tiên w3" là affinity mềm kèm toleration `cloud=gcp`: không chặn pod chạy ở cụm mới, nhưng nên xoá cho gọn. "Ghim" là ràng buộc cứng: không sửa thì pod Pending.

### A. Chuyển (6)

| App | Dữ liệu | Phụ thuộc | Việc phải làm |
|---|---|---|---|
| demo-app | Không | `demo.talos.internal`, `demo-preview`; SealedSecret `ghcr-pull`; ExternalSecret từ Vault; CRD của Argo Rollouts, External Secrets, Prometheus; job ZAP ưu tiên w3; chữ ký Jenkins (GCP) | Đổi host, seal lại `ghcr-pull`. Rời GCP thì ký image bằng GitHub Actions, đổi khoá ở Kyverno |
| mysql | 2 PVC 2 GiB `local-path-retain`; dump hằng ngày | ExternalSecret từ Vault; hai pod phải ở hai node; nhãn `db-role=primary` do dịch vụ trên host2 gắn lại; cụm mới dùng `platform/mysql-labeler` | Nạp từ dump theo [khoi-phuc-mysql.md](khoi-phuc-mysql.md) |
| redis | 2 PVC 512 MiB, 2 PVC 64 MiB | ExternalSecret từ Vault; sentinel thứ ba đặt trên control plane | Dữ liệu lab, dựng mới. Đặt lại sentinel thứ ba nếu không được chạy trên control plane |
| mssql | 1 PVC 4 GiB trên đĩa w3 | **Ghim w3**; ExternalSecret từ Vault; request 1 GiB | Bỏ ghim, backup rồi nạp lại. Không đủ RAM thì bỏ app này trước tiên |
| image-scan | Không | Ưu tiên w3; quét image của cả cụm nên cần quyền đọc pod mọi namespace; tải CSDL Trivy từ Internet | Cụm dùng chung thì thu về namespace của mình |
| hermes | Không | ClusterRole chỉ đọc; bot chạy trên host2 | Hỏi trước khi mang: bot gửi kết quả lệnh cho mô hình AI bên ngoài. Mặc định **chưa mang** |

### B. Dùng bản có sẵn, thiếu mới mang (21)

| App | Dữ liệu | Phụ thuộc | Nếu phải tự mang |
|---|---|---|---|
| argo-rollouts | Không | Ưu tiên w3 | Cần cho demo-app; cài CRD |
| cert-manager | Không | Ưu tiên w3; PriorityClass `talos-core` | Cài CRD |
| cert-manager-issuers | Khoá CA nội bộ | CA `talos-internal-ca` | Ưu tiên dùng issuer của cụm mới; không mang khoá CA cũ sang |
| external-secrets | Không | Vault trong cụm, auth `kubernetes` | Trỏ `ClusterSecretStore` sang Vault của cụm mới, hoặc dùng `SecretStore` theo namespace |
| vault | 2 PVC Longhorn (2 GiB, 1 GiB); snapshot hằng ngày | `vault.talos.internal`; SealedSecret `vault-kms` (bỏ); **tự mở khoá bằng dịch vụ trên host2**; auth `kubernetes` gắn với cụm cũ | Có Vault sẵn thì chỉ tạo lại các secret trong `kv/`. Tự mang: khởi tạo mới, không chép khoá cũ |
| keycloak | DB trên Supabase | `keycloak.talos.internal`; 4 SealedSecret; image riêng trên GHCR; ưu tiên w3 | Không để hai Keycloak cùng dùng một DB: phải có DB riêng, nạp từ `pg_dump` |
| oauth2-proxy | Không | Keycloak, `*.talos.internal`, `hostAliases`, SealedSecret, ưu tiên w3 | Chỉ cần khi tự mang monitoring |
| kyverno | Không | SealedSecret `ghcr-pull`; khoá công khai của Jenkins | Có sẵn thì chỉ mang policy của demo-app. Webhook tác động cả cụm, phải hỏi |
| admission-policies | Không | Không có | **Chặn pod thiếu request RAM ở mọi namespace** trừ `kube-system`: không áp lên cụm dùng chung. Kèm PriorityClass `talos-core`, `talos-pinned` mà app khác đang dùng |
| monitoring | Prometheus 5 GiB trên đĩa w3; Grafana 1 GiB Longhorn | **Prometheus ghim w3**; Grafana tránh w1; 3 SealedSecret; `*.talos.internal` | Có sẵn thì chỉ mang ServiceMonitor, PrometheusRule, dashboard. Bỏ lịch sử metric |
| victoria-logs | 5 GiB `local-path-retain`, giữ 7 ngày | **Ghim w2** | Bỏ log cũ, dựng mới |
| otel-collector | Không | Gửi về VictoriaLogs; đọc log trên đĩa node | Có sẵn hệ thống log thì bỏ |
| traefik | Không | NodePort 30080, 30443; IP ảo của cụm cũ; HAProxy trên host2 | Dùng ingress có sẵn, đổi `ingressClassName` |
| headlamp | Không | `headlamp.talos.internal`; SealedSecret; OIDC ở API server | Không cần nếu cụm mới có giao diện khác |
| sealed-secrets | Khoá giải mã trong cụm | Khoá riêng của từng cụm | Seal lại bằng khoá của cụm mới, **không chép khoá cũ sang** |
| longhorn | Volume của Vault, Grafana | Extension iscsi-tools, ổ `/var/mnt/longhorn`, chỉ w1 và w2 | Dùng storageClass có sẵn |
| local-path | PV trên đĩa node | Toleration w3 | Dùng storageClass có sẵn |
| snapshot-crds | Không | Chỉ cần cho Longhorn | Bỏ nếu không mang Longhorn |
| metrics-server | Không | Ưu tiên w3 | Thường có sẵn |
| velero | Backup trên bucket GCS | **Bucket GCS**, SealedSecret `velero-gcs`, plugin GCP | Chuyển sang B2 qua API S3, hoặc dùng backup của cụm mới |
| descheduler | Không | Chỉnh cho 2 worker của lab | Tác động pod của người khác: không cài lên cụm dùng chung |

### C. Bỏ (2)

| App | Lý do |
|---|---|
| descheduler-w3 | Chỉ để đưa pod về w3 |
| gcp-tools | Proxy tới Jenkins, GitLab, SonarQube trên GCP qua đường hầm của host2 |

App `root` và Argo CD không nằm trong 29 app. Argo CD của cụm mới có sẵn thì tạo một `Application` hoặc `AppProject` riêng trỏ vào thư mục riêng, **không trỏ vào `argocd-apps/` cũ**: `root` bật tự đồng bộ và tự xoá, sẽ cài cả 29 app.

## 4. Phụ thuộc chung

| Phụ thuộc | Hiện trạng | Cách xử lý |
|---|---|---|
| `*.talos.internal` | 13 giao diện; máy người dùng khai trong file hosts, trỏ về HAProxy trên host2; cũng nằm trong cấu hình OIDC và SAML | Đưa host ra overlay theo cụm. Tên miền mới **[chờ]** |
| SealedSecret | 14 cái trên cụm, ở 9 namespace: 3 `ghcr-pull`, 3 của Keycloak, 3 của monitoring, còn lại Argo CD, Headlamp, oauth2-proxy, `vault-kms`, `velero-gcs`. Repo còn cái thứ 15 (`keycloak-db`, chỉ dùng khi diễn tập) | Tạo lại từ giá trị gốc, seal bằng chứng chỉ cụm mới. Chỉ `ghcr-pull` cần cho nhóm A |
| ExternalSecret | 4 cái: demo-app, mysql, redis, mssql | Cần Vault của cụm mới, hoặc thay bằng SealedSecret |
| storageClass | `local-path-retain` (MySQL, Redis, SQL Server, Prometheus, VictoriaLogs), `longhorn` (Vault, Grafana) | Đổi sang class của cụm mới **[chờ]** |
| Node | Tên w1, w2, `w3` và taint `cloud=gcp` nằm trong khoảng 20 file | Overlay cụm mới bỏ hết |
| Dịch vụ trên host2 | Tự mở Vault, gắn nhãn MySQL primary, backup, watchdog, HAProxy, Hermes | Không đi theo cụm. Mỗi cái cần bản chạy trong cụm hoặc bỏ |
| GCP | Jenkins (build, ký, sửa tag), Velero, backup GCS | Xem [de-xuat-gcp-vault.md](de-xuat-gcp-vault.md) mục 4 |

**Request RAM đo 31/12** (pod thường, MiB): SQL Server 1.024, MySQL 536, Redis 280, demo-app 32; monitoring 1.560, Argo CD 1.360, Keycloak 656, Longhorn 384, Kyverno 352, cert-manager 288, Traefik 288, External Secrets 272, Vault 256.

## 5. Thứ tự chuyển (khi có quyền)

1. Đọc cụm mới, điền mục 2, chốt cột "Xử lý" của nhóm B.
2. Điền `clusters/new-cluster/settings/settings.yaml`, tạo `Application` riêng; seal lại `ghcr-pull`.
3. demo-app trước, vì không có dữ liệu. Xong khi truy cập được qua tên miền mới.
4. Redis, rồi MySQL nạp từ dump. So số dòng và checksum với bản cũ như các lần diễn tập.
5. SQL Server nếu đủ RAM.
6. Chạy song song ít nhất một tuần. Cụm cũ là đường lùi; chỉ dừng khi bản mới đã qua một lần khôi phục từ backup.

## 6. Làm được ngay, không cần chờ

| Việc | Lợi | Tốn |
|---|---|---|
| ~~Tách demo-app, MySQL, Redis theo cụm~~ **Xong 31/12**: [clusters/new-cluster](../clusters/new-cluster/README.md), điền một file `settings.yaml` là dùng được. Không di chuyển thư mục cũ vì Jenkins và Argo CD đang trỏ vào đó | Có quyền là chuyển được | – |
| Ký image bằng GitHub Actions | Cần cho mọi hướng rời GCP | Vừa; đổi khoá ở Kyverno |
| Diễn tập `platform/mysql-labeler` trên cụm hiện tại (đã viết và thử trên laptop 31/12) | MySQL ở cụm mới không cần host2 | Khoảng 15 phút, ghi MySQL lab gián đoạn khoảng 40 giây |

## 7. Mốc

- **15/01/2027:** chưa có quyền vào cụm mới thì dùng phương án lùi trong [de-xuat-gcp-vault.md](de-xuat-gcp-vault.md): dump rồi bỏ ba database lab để vừa hai worker.
- **22/01/2027:** hết trial GCP. Chưa xoá gì trên GCP trước khi chốt.
