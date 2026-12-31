# Báo cáo tổng hợp cụm talos-kvm

Người thực hiện: Phạm Ngọc Hưng (cùng Phúc). Cập nhật: 31/12/2026 (bản trước: 25/12).

Báo cáo tổng hợp toàn bộ việc đã làm từ 09/10 và các dịch vụ đang chạy. Chi tiết từng thay đổi theo ngày ở [nhat-ky-thay-doi.md](nhat-ky-thay-doi.md); sơ đồ ở [kien-truc.md](kien-truc.md); cách vào các giao diện ở [truy-cap.md](truy-cap.md).

## Tóm tắt

- **Cụm Kubernetes** chạy Talos Linux v1.14.7, Kubernetes v1.37.2:
  - on-prem: 1 control plane (cp1) và 2 worker (w1, w2), là các VM KVM trên kvm-host2;
  - cloud: worker w3 trên Google Cloud, nối vào cụm bằng KubeSpan (WireGuard).
- **29 ứng dụng** do Argo CD quản lý từ repo này (GitOps; cộng app `root` là 30, kiểm 31/12: tất cả Synced/Healthy). 13 giao diện web dưới tên miền `*.talos.internal`, đăng nhập chung qua Keycloak.
- **CI/CD:** Jenkins trên Google Cloud quét bảo mật, build, ký image, rồi sửa tag trong repo. Argo CD triển khai blue-green có smoke test, phân tích tỉ lệ lỗi và quét ZAP.
- **Bảo mật:**
  - Kyverno chỉ cho chạy image có chữ ký của Jenkins; quét image đang chạy hằng ngày: 31/12 **0 image có CVE CRITICAL** ngoài danh sách bỏ qua có hạn (mục 5);
  - secret ở Vault (seal Shamir, host2 tự mở khoá) và Sealed Secrets, không có secret dạng rõ trong Git.
- **Vận hành:**
  - bật/tắt cụm theo giờ làm bằng script có kiểm tra;
  - backup hằng ngày, mã hoá, lên Backblaze B2 và Google Cloud Storage;
  - giám sát bằng Prometheus/Grafana/VictoriaLogs, cảnh báo về Telegram;
  - trợ lý AI chỉ đọc (Hermes) trả lời trong group Telegram.
- **Hạ tầng Google Cloud** quản lý bằng Terraform (`infra/gcp`), không sửa tay trên Console.
- **Sự cố w3 (23/11–01/12) đã khắc phục:** WireGuard từ mạng lab ra Internet không ổn định; từ 01/12 KubeSpan tới w3 đi qua tunnel TLS qua jenkins-1. Chi tiết ở [bao-cao-su-co-w3.md](bao-cao-su-co-w3.md).
- **Giới hạn lớn nhất về phần cứng:** cả cụm dùng một ổ HDD. Khởi động lạnh mất khoảng 8 phút.

## Tuần 28–31/12/2026

Số liệu lấy từ [nhat-ky-thay-doi.md](nhat-ky-thay-doi.md). Thứ Sáu 01/01 là Tết Dương lịch nên báo cáo làm ngày 31/12.

**Vault không còn phụ thuộc Google Cloud**
- 28/12 chuyển seal từ GCP KMS sang Shamir: Vault ngừng 36 giây, `kv/` không đổi. host2 tự mở khoá, không cần Internet hay người nhập khoá.
- Đã kiểm bằng khởi động lạnh 29/12, 30/12, 31/12 và bằng cách nạp snapshot mới vào một Vault trống (43 giây).

**Database lab**
- MySQL: xoá hẳn volume của pod phụ rồi dựng lại từ dump, đủ 537 dòng sau 2 phút 14 giây, pod chính không gián đoạn (28/12). Trường hợp mất cả hai pod chưa diễn tập trên cụm.

**Vận hành**
- host2 tự tắt sau khi cụm tắt: đạt cả ba tối 28, 29, 30/12, có backup trước khi tắt.
- Đăng nhập captive portal cho host2 từ laptop, không cần màn hình của host2 (29/12). 30/12 gộp thành một script `tools/portal-login.ps1`; 31/12 chạy đạt lần đầu khi portal đang chặn thật, khoảng 23 giây. Chưa thử bật host2 khi rút màn hình.
- image-scan: cả bốn ngày 28–31/12 đều 0 image có CVE CRITICAL ngoài danh sách bỏ qua có hạn.

**Kế hoạch**
- Talos: chưa lên 1.15.0 vì có lỗi đang mở với đúng tổ hợp iscsi-tools và Longhorn của cụm. Đề xuất nâng 1.14.9 ngày 06/01 ([ke-hoach-talos-1.15.md](ke-hoach-talos-1.15.md)).
- Chuyển sang cụm Talos test mới của công ty, nghiêng về rời Google Cloud: đã xếp 29 app thành chuyển, dùng bản có sẵn, bỏ ([ke-hoach-chuyen-cum.md](ke-hoach-chuyen-cum.md)). Chờ thông tin và quyền vào cụm mới.

**Lỗi gặp trong tuần**

| Ngày | Lỗi | Xử lý |
|---|---|---|
| 28/12 | API chậm lúc bật lạnh: w1, w2 cùng kéo image Argo CD mới về HDD chung | Tự hết. Viết `talos-prepull.py` để kéo sẵn image; mới chạy chế độ xem |
| 29/12 | API nghẽn khoảng 1 phút lúc Grafana khởi động trên w1 | Tự hồi phục |
| 30/12 09:41 | w1 thiếu RAM cho page cache, HDD nghẽn khoảng 20 phút: controller-manager restart 6 lần, ổ của Grafana bị ngắt | Dời Keycloak, Velero sang w3, tạo lại pod Grafana. Không mất dữ liệu |
| 30/12 11:09 | Nghẽn lại ở w2, 2 phút sau khi chuyển Grafana sang đó; Vault dừng khoảng 3 phút | Tạm tắt Grafana và Argo CD controller để cụm hồi phục. Lỗi do chính thay đổi sáng hôm đó, vì kết luận sớm khi Grafana vừa Ready |
| 31/12 | Argo CD controller vẫn ở w2 sau bật lạnh, giống hôm trước | Dời về w3 trước khi Grafana lên: theo dõi gần 16 phút, không nghẽn, 0 restart. Ủng hộ giả thuyết w2 thiếu RAM khi chạy cả hai, mới có một lần kiểm |

**Chuyển sang tuần sau**
- Lấy thông tin và quyền vào cụm Talos mới; chốt hướng Google Cloud (04–06/01). Tới 15/01 chưa có quyền thì dump rồi bỏ ba database lab.
- 06/01: nâng Talos 1.14.9.
- Kiểm bật lạnh với script resume mới: tự đưa Argo CD controller về w3 trước khi bật Grafana (viết và thử trên laptop 31/12).
- 13/01/2027: đổi token `ghcr-pull`. 22/01/2027: hết trial Google Cloud.

## Tuần 21–25/12/2026

Số liệu lấy từ [nhat-ky-thay-doi.md](nhat-ky-thay-doi.md).

**Nâng phiên bản**

| Thành phần | Từ | Lên | Ngày | Ảnh hưởng |
|---|---|---|---|---|
| Longhorn | 1.13.0 | 1.13.1 | 22/12 | Vault, Grafana không gián đoạn khi đổi engine; 3 volume `healthy` suốt quá trình |
| kube-state-metrics | 2.20.0 | 2.21.0 | 23/12 | Không ghi nhận gián đoạn |
| CoreDNS | 1.14.7 | 1.15.0 | 23/12 | Không ghi nhận gián đoạn; đã ghim trong machine config cp1 |
| Grafana | 13.2.3 | 13.2.9 | 23/12 | Grafana ngừng khoảng 3,5 phút |
| Argo CD | 3.6.2 | 3.6.7 | 25/12 | Ứng dụng không bị ảnh hưởng; 30/30 app Synced/Healthy sau khi nâng |

**Database lab**
- MySQL: thêm exporter, 5 alert, dashboard; đường báo Telegram đã thử bằng cách dừng nhân bản thật.
- Xoá pod khi đang ghi: pod phụ không gián đoạn; pod primary gián đoạn 37,7 giây. Cả hai không mất dữ liệu. host2 kiểm mỗi 15 giây và tự gắn lại nhãn primary.
- Khôi phục từ dump: vào pod trống khoảng 2 phút (23/12); đè lên primary đang chạy, ghi bị chặn 5 giây (24/12) và 8 giây (25/12, script đã sửa theo audit), đủ dòng, checksum khớp.
- Redis Cluster thử xong (failover tự động khoảng 9 giây) và đã gỡ (21/12).

**Tài nguyên**
- Hạ request RAM của 8 app theo số đo 7 ngày, bớt 1.760 MiB (22/12). `KubeMemoryOvercommit` tắt.

**Bảo mật**
- Audit cụm 23/12: không có mục high.
- image-scan: 21/12 và 22/12 Failed vì CSDL CVE cập nhật; từ lượt tay 22/12 10:43 tới 25/12 đều 0 image có CVE CRITICAL ngoài danh sách bỏ qua có hạn.

**Vận hành**
- Watchdog: thêm kiểm SMART của ổ đĩa, kết quả backup MySQL; không còn báo nhầm khi tắt cụm có kế hoạch.
- Lượt tự tắt 16:50 ngày 24/12 đạt, xong lúc 16:52:31. Từ 25/12 host2 tự tắt theo cụm, lần chạy thật đầu tiên là chiều 25/12.

**Lỗi gặp trong tuần**

| Ngày | Lỗi | Xử lý |
|---|---|---|
| 21/12 | image-scan Failed vì gói samba trong image Longhorn | Bỏ qua có hạn tới 31/01/2027 sau khi kiểm không tiến trình nào nạp thư viện này |
| 22/12 | image-scan Failed vì grpc-gateway | Nâng CoreDNS, kube-state-metrics, Longhorn; đã bỏ mục bỏ qua |
| 22–23/12 | Service `mysql-primary` không có endpoint gần một ngày, không alert nào báo | Tự gắn lại nhãn primary, thêm alert `MySQLNoPrimary` |
| 23/12 | Watchdog dọn pod cũ chưa từng chạy đúng | Sửa lệnh, đã xoá 53 pod |
| 23/12 | Grafana bị giết khi bật lạnh vì startup probe quá ngắn | Nới từ 300 lên 500 giây |
| 24/12 | Grafana mất quyền xem một dashboard sau bật lạnh | Nạp file dashboard trước khi Grafana chạy; bật lạnh 25/12 đủ 29/29, Ready sau 87 giây (24/12: 308 giây) |

**Chuyển sang tuần sau**
- Kiểm lượt host2 tự tắt đầu tiên (sáng 28/12).
- Tuần 04/01: chốt giữ hay rời Google Cloud và cách mở khoá Vault, trước khi hết trial 22/01/2027 ([đề xuất](de-xuat-gcp-vault.md)).
- 13/01/2027: đổi token `ghcr-pull`.

## 1. Mục tiêu

Dựng và vận hành một cụm Kubernetes theo cách làm của môi trường production:

- Triển khai bằng GitOps; code có pipeline CI/CD từ commit đến cụm, kiểm tra bảo mật ở từng bước.
- Không để lộ secret trong Git; một nơi đăng nhập, phân quyền theo nhóm.
- Có giám sát, cảnh báo, quy trình vận hành hằng ngày, backup ngoài máy và kế hoạch lùi đã diễn tập.

## 2. Hạ tầng

| Máy | Vai trò | Cấu hình | Ghi chú |
|---|---|---|---|
| kvm-host2 | Máy vật lý chạy VM | i7-6700, 16 GB RAM, 1 HDD | Ubuntu; HAProxy :443 cho truy cập từ LAN; chạy backup, watchdog, Hermes |
| cp1 | Control plane | 2 vCPU, 4 GB | VIP API `10.10.10.100:6443` |
| w1 | Worker | 2 vCPU, 4 GB | Longhorn bản sao 1 |
| w2 | Worker | 2 vCPU, 4,5 GB | Longhorn bản sao 2; VictoriaLogs (từ 30/11) |
| w3 | Worker trên Google Cloud | e2-standard-2, 8 GB, asia-southeast1 | Taint `cloud=gcp`; Prometheus, Argo CD controller, Velero...; bật 08:15–17:15 T2–T6 |
| jenkins-1 | CI trên Google Cloud | VM 4 GB | Jenkins, SonarQube |
| gitlab-1 | Git nội bộ trên Google Cloud | VM | GitLab (SSO qua SAML) |

- Mạng: VM on-prem dùng mạng NAT `10.10.10.0/24` trên host2. Truy cập từ LAN qua HAProxy trên host2, chứng chỉ do CA nội bộ `talos-internal-ca` cấp.
- Phần mềm nền: Talos **v1.14.7** (27/11), Kubernetes **v1.37.2** (16/11), Flannel v0.28.11, KubePrism, VIP Layer 2, Longhorn 1.13.1 (22/12).
- Google Cloud qua Terraform (`infra/gcp`, state ở bucket GCS): VM w3, jenkins-1, gitlab-1; firewall; IP tĩnh; khoá KMS cũ của Vault (không dùng từ 28/12, giữ để lùi); 3 bucket (Velero, backup ngoài máy, Terraform state); lịch tắt bật VM; Cloud SQL thử cho Keycloak. Credit Free Trial hết 22/01/2027.

## 3. Dịch vụ đã triển khai

**Ứng dụng do Argo CD quản lý** (29 app, nguồn là thư mục `argocd-apps/` và `platform/` của repo này):

| Nhóm | Dịch vụ | Phiên bản | Chức năng | Chạy ở |
|---|---|---|---|---|
| GitOps, triển khai | Argo CD | v3.6.7 | Đồng bộ cụm theo repo; app `root` quản lý các app còn lại | on-prem + w3 |
| | Argo Rollouts | v1.10.1 | Blue-green cho demo-app: bản preview, smoke test, phân tích tỉ lệ lỗi, quét ZAP rồi mới chuyển traffic | w3 |
| Ứng dụng mẫu | demo-app | build từ repo `talos-demo-app` | Ứng dụng Go đi qua toàn bộ pipeline; có PDB, 2 bản | on-prem |
| Mạng, chứng chỉ | Traefik | v3.7.18 | Ingress cho 13 giao diện web | on-prem |
| | cert-manager (+ issuers) | v1.21.3 | Cấp chứng chỉ từ CA nội bộ | w3 (ưu tiên) |
| Đăng nhập | Keycloak | 26.8.2 (image tự build) | SSO: OIDC, SAML; nhóm `talos-admins`, `talos-viewers`; DB trên Supabase | w3 (ưu tiên) |
| | oauth2-proxy | v7.15.6 | Chắn đăng nhập cho Prometheus, Alertmanager, VictoriaLogs | w3 (ưu tiên) |
| Secret | Vault | 2.2.2 | Kho secret ứng dụng (KV v2), seal Shamir, host2 tự mở khoá (từ 28/12, trước là GCP KMS), audit log, dữ liệu trên Longhorn | on-prem |
| | External Secrets | v2.14.0 | Đưa secret từ Vault vào pod | w3 (ưu tiên) |
| | Sealed Secrets | | Secret hạ tầng trong Git ở dạng mã hoá | w3 |
| Chính sách | Kyverno | v1.19.2 | Chỉ nhận image demo-app ký bằng khoá Jenkins; 2 bản | on-prem |
| | admission-policies | | ValidatingAdmissionPolicy: bắt buộc khai báo request RAM | |
| Lưu trữ | Longhorn | v1.13.1 | Volume 2 bản sao trên w1, w2 (Vault, Grafana) | on-prem |
| | local-path | | Volume trên đĩa một node (Prometheus, VictoriaLogs) | |
| | snapshot-crds | v8.6.0 | CRD VolumeSnapshot cho CSI của Longhorn (30/11, bỏ log lỗi lặp) | |
| Giám sát | kube-prometheus-stack (app `monitoring`) | Prometheus v3.15.0, Alertmanager v0.34.1, operator v0.94.1 | Metric, cảnh báo về Telegram, Grafana (dữ liệu trên Longhorn) | Prometheus trên w3, Grafana on-prem |
| | VictoriaLogs | v1.53.0 | Lưu log mọi pod; từ 30/11 trên w2 | w2 |
| | OpenTelemetry Collector | 0.162.0 | Thu log pod gửi về VictoriaLogs | mọi node |
| | metrics-server | v0.9.0 | `kubectl top`, metric cho Longhorn (30/11) | on-prem |
| Vận hành | Velero | v1.18.4 | Backup object Kubernetes hằng ngày lên GCS | w3 |
| | descheduler, descheduler-w3 | v0.37.0 | Rải lại pod theo topology; đưa pod ưu tiên w3 về lại w3 | |
| | image-scan | Trivy | CronJob 09:45 T2–T6 quét mọi image đang chạy, báo CVE CRITICAL | w3 |
| | Headlamp | v0.45.0 | Giao diện xem cụm, SSO | w3 (ưu tiên) |
| | gcp-tools | | Proxy từ cụm tới Jenkins, GitLab, SonarQube trên Google Cloud | on-prem |
| | hermes | | ServiceAccount chỉ đọc cho trợ lý AI | |
| Database lab (sync tay) | mysql | 8.4.13 | Primary-replica GTID, 2 pod (mục 11) | w1, w2 |
| | redis | 8.12.2 | 1 master, 1 replica, 3 sentinel | w1, w2, sentinel thứ ba ở cp1 |
| | mssql | SQL Server 2022 | 1 pod, không HA | w3 |

**Giao diện web** (từ LAN, qua HAProxy): `argocd`, `grafana`, `prometheus`, `alertmanager`, `logs`, `keycloak`, `vault`, `headlamp`, `demo`, `demo-preview`, `jenkins`, `gitlab`, `sonarqube` (đều `.talos.internal`).

**Dịch vụ trên host2** (systemd, mã nguồn trong `host2/`):

| Dịch vụ | Chức năng |
|---|---|
| `talos-cluster-stop.sh`, `talos-cluster-resume.service` | Tắt cụm có backup và tách volume sạch; sáng tự trả các app về số bản cũ |
| `talos-backup` (16:45) | Snapshot etcd, dump DB Keycloak, snapshot Vault, khoá Sealed Secrets, CA; mã hoá GPG, đẩy lên B2 và GCS |
| `talos-watchdog` (3 phút) | Kiểm Internet, IO, VM, API, node, Prometheus, tuổi backup, tunnel tới w3 (từ 01/12); gắn taint `out-of-service` khi worker chết; báo Telegram |
| `talos-upstream-check` (09:00) | Báo khi Longhorn hoặc Talos có bản mới |
| `talos-kubespan-nat` | NAT cổng ngẫu nhiên cho KubeSpan ra Internet |
| `kubespan-wstunnel` (từ 01/12) | Đưa KubeSpan tới w3 vào HTTPS qua jenkins-1 (wstunnel); tự kết nối lại, chờ tối đa 30 s |
| `talos-upgrade-node.sh` | Nâng Talos từng node có kiểm trước, kiểm sau |
| Hermes Agent + gateway Telegram | Trợ lý AI chỉ đọc (model miễn phí qua OpenRouter), 6 skill có script; báo cáo log 16:30 T2–T6 |

## 4. CI/CD

```
push code (talos-demo-app)
  -> Jenkins: gitleaks, test, govulncheck, gosec, SonarQube (có coverage),
     build amd64 + arm64, Trivy quét đúng digest, SBOM CycloneDX, ký cosign
  -> sửa newTag trong repo này
  -> Argo CD đồng bộ -> Argo Rollouts: preview, smoke test, phân tích lỗi, ZAP
  -> chuyển traffic
```

- 27/10 anh chọn Jenkins làm nơi duy nhất được deploy; GitHub Actions, GitLab chỉ build.
- Mỗi cổng đã thử chặn bằng commit hoặc image lỗi cố ý.
- Từ 09/11 bỏ Harbor, cụm kéo image thẳng từ GHCR.
- Image Keycloak tự build bằng GitHub Actions (có Trivy).

## 5. Bảo mật

**Chuỗi cung ứng**
- Kyverno chỉ nhận image ký bằng khoá Jenkins; 2 bản, có PDB.
- ZAP baseline quét bản preview trước khi chuyển traffic.
- Quét image đang chạy hằng ngày: 31/12 56 image, **0 CVE CRITICAL** ngoài 3 mục bỏ qua có hạn, mỗi mục có lý do trong `platform/image-scan/image-scan.yaml`:
  - grpc-gateway (CVE-2026-37236): hết từ 23/12, đã nâng coredns 1.15.0 và kube-state-metrics 2.21.0;
  - samba trong image Longhorn (1.13.1 vẫn còn): tới 31/01/2027;
  - certifi, Go stdlib trong image MySQL: tới 31/01/2027;
  - libexpat1, uv của Longhorn 1.13.0: đã bỏ sáng 23/12.

**Secret**
- Secret hạ tầng chỉ ở dạng SealedSecret; mỗi lần backup có mọi khoá giải mã.
- Biến môi trường ứng dụng ở Vault, External Secrets đưa vào pod.
- File nhạy cảm của cụm (talosconfig, kubeconfig, machine config) chỉ nằm trên host2 quyền 700.
- Bảng hạn credential: [han-credential.md](han-credential.md). Sớm nhất là PAT `ghcr-pull` 13/01/2027.

**Đăng nhập và phân quyền**
- Keycloak realm `talos`:
  - OIDC: Grafana, Argo CD, Headlamp, Vault;
  - SAML: Jenkins, GitLab, SonarQube;
  - oauth2-proxy: Prometheus, Alertmanager, VictoriaLogs.
  - 17/11 tắt "Full scope allowed" ở 8 client: token chỉ mang quyền cần thiết.
- Mỗi công cụ giữ một tài khoản dự phòng khi Keycloak hỏng.
- Pod Security Admission mức restricted cho `demo`, `headlamp`, `kyverno`.
- host2: SSH chỉ nhận khoá, cấm root, chặn đăng nhập từ mạng VM/pod; tắt rpcbind; không có quyền ghi GitHub.
- Repo public: nhánh `main` chặn force-push và xoá nhánh, bật secret scanning; đã bỏ IP LAN công ty khỏi tài liệu và cấu hình.
- Hermes chỉ đọc: RBAC không đọc được Secret, không exec; hook chặn cài gói (pip, apt, sudo...).

**Còn hở**
- sudo không mật khẩu trên host2.
- NetworkPolicy chưa có hiệu lực (Flannel chưa bật bộ thực thi).
- 2 PAT push GHCR có scope rộng hơn cần.

## 6. Vận hành, backup, giám sát

**Hằng ngày**
- Sáng: bật host2, đăng nhập portal công ty (cần để có Internet và đồng bộ giờ), VM tự bật, `talos-cluster-resume` trả app về số bản cũ.
- Cuối ngày: `~/bin/talos-cluster-stop.sh`
  1. backup nếu chưa có lần thành công trong 30 phút gần nhất, lỗi thì không tắt;
  2. thu Grafana, Vault về 0 để Longhorn tách volume sạch;
  3. tắt w3, rồi cp1, w1, w2; thêm `--poweroff` thì tắt cả host2.
- Từ 16/12 cụm tự tắt 16:50 T2–T6 (báo Telegram 16:35). Từ 25/12 host2 cũng tự tắt 10 phút sau khi cụm tắt xong (huỷ được trong 5 phút đầu); giữ host2 chạy trong ngày bằng `~/talos-kvm/.keep-host2`, còn VM nào bật thì không tắt.

**Backup**

| Hạng mục | Chi tiết | Trạng thái |
|---|---|---|
| Nội dung | snapshot etcd, dump DB Keycloak, snapshot Vault, khoá Sealed Secrets, CA nội bộ | Gần nhất OK 30/12 16:45 |
| Ngoài máy | gói mã hoá GPG lên Backblaze B2 và GCS | OK |
| Object Kubernetes | Velero 09:30 T2–T6 lên GCS, giữ 30 ngày | Diễn tập khôi phục toàn cụm lên GCP 05/11: RTO khoảng 51–54 phút, RPO 6–7 phút |
| Khôi phục Vault | snapshot vào Vault mới; snapshot trước 28/12 cần khoá KMS, từ 28/12 cần khoá Shamir | Diễn tập 29/10, 10/11: 59 giây |
| Khôi phục MySQL lab | dump hằng ngày; quy trình ở [khoi-phuc-mysql.md](khoi-phuc-mysql.md) | Diễn tập 23/12 (pod trống, khoảng 2 phút) và 24/12, 25/12 (đè lên primary, ghi bị chặn 5 và 8 giây) |
| Khôi phục etcd | quy trình ở [khoi-phuc-tham-hoa.md](khoi-phuc-tham-hoa.md) | Chưa diễn tập |
| Cảnh báo | Telegram khi một bước lỗi; watchdog báo khi backup cũ hơn 26 giờ | Đã thử |

**Giám sát**
- Prometheus, Alertmanager, Grafana; cảnh báo về Telegram cho demo-app, Argo CD, Keycloak, Vault, Longhorn, ExternalSecret, control plane (apiserver restart, etcd chậm, IO cao), container gần chạm limit RAM, image có CVE CRITICAL.
- Log mọi pod về VictoriaLogs.
- 30/11–01/12 cắt khoảng 42.000 chuỗi Prometheus không rule hay dashboard nào dùng (apiserver, kubelet, Longhorn, Argo CD) để Prometheus nhẹ hơn và có thể chuyển về on-prem. Kết quả 01/12: khoảng 72.000 chuỗi (trước khoảng 130.000), RAM 507Mi sau 33 phút chạy (trước 695Mi).
- Ngoài cụm: watchdog trên host2, upstream-check.

**Trợ lý AI vận hành (Hermes, từ 16/11, anh duyệt)**
- Chạy trên host2 bằng user riêng `hermes`, model miễn phí qua OpenRouter, chỉ đọc. Từ 03/12 tự chuyển sang Gemini free (`gemini-3.5-flash-lite`) khi OpenRouter lỗi; đã thử, tool MCP vẫn chạy. 9router (anh gợi ý 02/12) không dùng: host2 không có Node, gói không kiểm được mã nguồn, hạn mức chưa thiếu.
- Từ 03/12 có skill `k8s-pod-logs`: đọc log pod với IP, host, key đã che.
- 6 skill, mỗi skill là một script cố định để model chỉ chọn và tóm tắt, không tự viết lệnh:
  - `talos-cluster-health`: tình trạng cụm;
  - `k8s-pod-triage`: chẩn đoán pod lỗi;
  - `k8s-manifest-check`: kiểm YAML theo schema của cụm và chính sách;
  - `talos-backup-check`: tuổi và kết quả backup;
  - `talos-upgrade-check`: kiểm trước và sau khi nâng một node;
  - `talos-log-report`: báo cáo log hằng ngày, gửi 16:30 vào group Telegram.
- Từ 27/11 trả lời trong group Telegram "Hermes Management".
- Đã qua một lượt review độc lập (20/11), các lỗi tìm được đã sửa.

**Diễn tập đã làm**
- Tắt có kế hoạch 1 worker (22/10).
- Lùi DB Keycloak (27/10).
- Khôi phục toàn cụm lên GCP (05/11).
- Rút điện w1 nhiều lần (06/11, 10/11): Vault, Keycloak tự lên ở worker kia sau khoảng 3,5 phút.
- Nâng Talos lần lượt cả 4 node (13/11, 27/11); nâng Kubernetes (16/11).

## 7. Dòng thời gian công việc

| Giai đoạn | Việc chính |
|---|---|
| 09–20/10 | Dựng cụm Talos trên KVM (lúc đầu 3 control plane, 20/10 giảm còn 1 vì RAM và IO). Argo CD, Traefik, cert-manager, kube-prometheus-stack, VictoriaLogs. Sự cố lộ secret 14/10: reset cụm, tạo secret mới |
| 21–31/10 | Keycloak SSO cho mọi công cụ; Vault + External Secrets; Sealed Secrets. Jenkins, GitLab, SonarQube trên GCP; pipeline đầy đủ cổng bảo mật, ký image, Kyverno. Argo Rollouts blue-green. Backup ngoài máy B2 + GCS. 30/10 thêm w3 trên GCP qua KubeSpan |
| 01–09/11 | Velero; diễn tập khôi phục toàn cụm lên GCP (05/11). Longhorn 2 bản sao, Grafana sang Longhorn. Terraform hoá toàn bộ GCP (06/11). Bỏ Harbor, kéo image từ GHCR (09/11) |
| 10–15/11 | Vault sang Longhorn; script tắt/bật cụm có kiểm tra; watchdog. Audit bảo mật 10–12/11 và đóng các mục chính (SSH, quyền GitHub, credential, cảnh báo control plane, khôi phục thảm hoạ). Nâng Talos v1.14.6, Argo CD v3.6.1; vá HA sau 2 sự cố lúc nâng |
| 16–22/11 | Nâng Kubernetes 1.37.2, Keycloak 26.8.2, Traefik 3.7.18, Vault 2.2.2. Thu hẹp scope token Keycloak. Hermes Agent: đề xuất, cài, 5 skill, review độc lập. descheduler-w3 |
| 23–27/11 | Nâng Argo CD 3.6.2. Sự cố w3 (KubeSpan) bắt đầu 23/11. Talos v1.14.7 cả 4 node, hết CVE brotli của flannel. Hermes qua Telegram |
| 30/11 | Bộ lọc endpoint KubeSpan trên w3. VictoriaLogs về w2. metrics-server. CRD VolumeSnapshot. Skill báo cáo log hằng ngày. Bắt đầu cắt chuỗi Prometheus |
| 01/12 | Argo CD bỏ thêm chuỗi metric. Khắc phục sự cố w3: KubeSpan đi qua tunnel TLS qua jenkins-1 (wstunnel) ([bao-cao-su-co-w3.md](bao-cao-su-co-w3.md)) |
| 02–04/12 | Tunnel w3 tự lên sau khởi động lạnh (3 lần). Prometheus bớt chuỗi (head khoảng 74 nghìn), request RAM 704Mi -> 600Mi, không OOM. Hermes: MCP Kubernetes chỉ đọc, skill `k8s-pod-logs` (che IP, secret), fallback Gemini khi OpenRouter lỗi; bỏ ý dùng 9router. Gia hạn 4 CVE nginx tới 31/12. 04/12: Prometheus `scrapeTimeout` 10s -> 25s (scrape apiserver qua tunnel chạm timeout, báo giả `KubeAPIShortOutage`); `DemoAppDown` ân hạn 20 phút sau boot; watchdog tự xoá pod `Succeeded` sót sau tắt cụm; key OpenRouter mới cho Hermes (tới 04/03/2027), thử Hermes chỉ chạy Gemini (chạy được nhưng chậm 2–8 lần); Hermes hỏi RAM node dùng `kubectl top nodes` (6 request còn 2). Rút gọn docs sự cố w3 |
| 07–11/12 | Bớt báo giả lúc khởi động lạnh: `KubeAPIShortOutage` cần 3 lần hỏng/5 phút, KSM liveness nới, `AlertmanagerClusterDown` ân hạn 20 phút sau boot. CVE nginx tunnel-proxy hết (1.31.7); 2 CVE Longhorn gia hạn tới 31/01/2027 (chưa có 1.13.1, không tiến trình nào nạp thư viện lỗi). Hermes: group lên supergroup, tin duyệt trả lời vào tin gốc, chặn yêu cầu trùng bằng script; audit phần LLM (34 lỗi, không còn high), hook chặn đọc `~/.hermes`, `~/.kube`, `.env` và gửi file ra ngoài, approver chỉ nhận file thường nhỏ, bot không đưa lại lệnh bị chặn (thử qua Telegram 09/12); code Hermes khoá khỏi user hermes (root sở hữu, chattr +i); rào mạng ra theo uid hermes bằng nftables (chỉ loopback, API 6443, HTTPS 443). 09/12: MySQL 8.4 primary-replica (GTID, 2 pod w1/w2) chạy trên cụm, promote tay gián đoạn ghi 15 s, RPO 0, mysqldump từ replica vào backup 16:45; Redis Sentinel thử tạm: failover tự động khoảng 7 s, không mất ghi, thiếu quorum thì không failover; Redis Sentinel lần đầu dùng sentinel `emptyDir` (cp1 không tạo được PV local-path). 09/12: xoá VM cp2, cp3 (tắt từ 20/10), giữ ISO Talos cp1 đang gắn. 10/12: MySQL diễn tập khôi phục từ dump (pod tạm, 104 dòng, `gtid_executed` khớp) và primary chết đột ngột (force delete + promote: gián đoạn ghi khoảng 9,2 s, RPO 0, không GTID errant; force delete chưa phải crash thật), replica thử nối lại khoảng 100 phút. Redis Sentinel tách 2 StatefulSet: 2 sentinel trên worker với PVC `local-path-retain`, 1 sentinel trên cp1 `emptyDir`; R1 failover gián đoạn ghi khoảng 7 s không mất ghi, R2 master cũ về replica, R3 còn 1 sentinel thì không failover, R4 xoá cùng lúc 5 pod sau failover: Ready khoảng 43 s, master giữ redis-1, dữ liệu còn (R4b chưa chạy). SQL Server 2022 AG trên 2 VM ngoài cụm (bước 1–4, `ke-hoach-db-ha.md` mục 7.7): AG `ag1` CLUSTER_TYPE=NONE, đồng bộ; failover có kế hoạch đổi vai 2,5–4,0 s, primary chết thì force 0,9 s, ghi lại sau 1,6 s. Bài học: primary cũ bật lại tự lên PRIMARY (split-brain), phải OFFLINE rồi SET ROLE = SECONDARY (lần đầu Msg 41104, sau 40 s được); script sửa thứ tự OFFLINE trước force và chờ SYNCHRONIZED trước khi ghi (Msg 988). Bước 5 (Pacemaker) còn lại. image-scan: 2 CVE của `mysql:8.4.13-oraclelinux9` (certifi trong mysql-shell, Go stdlib trong gosu) ignore theo đường dẫn tới 31/01/2027, pod không nạp các file này. Offsite B2: lỗi HTTP 503 lúc tắt cụm 10/12, script `talos-offsite-b2.sh` thêm thử lại tối đa 5 lần (5xx, 408, 429, lỗi mạng). Thứ Sáu 11/12: không làm |
| 14–18/12 | Dời thêm tải on-prem lên w3 (cert-manager, external-secrets, headlamp, oauth2-proxy, metrics-server, Keycloak, argocd-server): request RAM w1 98 % xuống 83 %, w2 91 % xuống 71 %, w3 29 % lên 45 % (14/12). Lỗi đăng nhập Argo CD sau khi dời: pod trên w3 không tới được IP LAN của `keycloak.talos.internal`, sửa tạm bằng `hostAliases` trỏ ClusterIP traefik cho 5 thành phần, 18/12 thay bằng một dòng `rewrite` trong CoreDNS cho mọi `*.talos.internal`. descheduler-w3 lịch :45 sang :55. ISO khôi phục cp1 lên `talos-v1.14.7-qga` (khớp bản đang chạy). Cảnh báo `WorkerMemoryRequestsHigh` (>90 % request RAM worker). 16/12: `talos-net-precheck` (phát hiện captive portal lúc boot, khởi động lại tunnel khi có mạng), watchdog `w3_oos_reconcile` (taint out-of-service cho w3 chỉ khi chắc chắn đã tắt); tự tắt cụm 16:35 báo, 16:50 tắt (Telegram); thêm anh Thắng (HAProxy, Keycloak `talos-admins`, GitHub). SQL Server AG bước 5: Pacemaker + replica configuration-only, failover tự động 32,1 s, primary cũ tự về secondary. 17/12: SQL Server 1 instance trên K8s qua Argo CD (w3, PVC `local-path-retain`, mật khẩu ở Vault), xoá pod thử: Ready lại sau 94 s, dữ liệu còn; giờ tắt cố định 16:50 T2–T6 |
| 21/12 | w3 còn cordon từ lần tắt tay 18/12 (graceful node shutdown), kubelet tự gỡ khi w3 khởi động; thêm alert `NodeCordonedTooLong` (>1 giờ). Redis Cluster 3 master + 3 replica trên w3 (B6): xoá pod master gián đoạn 7 s không failover, master treo (`DEBUG SLEEP`) failover tự động 9 s |
| 22/12 | Nâng Longhorn 1.13.0 lên 1.13.1 (sửa hai lỗi mất dữ liệu khi dựng lại bản sao), Vault và Grafana không gián đoạn khi đổi engine ([ke-hoach-nang-longhorn-1131.md](ke-hoach-nang-longhorn-1131.md)). image-scan: 21/12 và 09:45 22/12 lỗi vì CVE mới (samba, grpc-gateway), thêm ignore có hạn, quét lại 0 CRITICAL. Hạ request RAM 8 app theo số đo 7 ngày, bớt 1.760 MiB: w1 48 %, w2 64 %, w3 70 %, `KubeMemoryOvercommit` tắt. Khởi động lạnh lần thứ hai gặp captive portal: `talos-net-precheck` báo đúng và tự khởi động lại tunnel |
| 23/12 | Nâng CoreDNS 1.15.0, kube-state-metrics 2.21.0, Grafana 13.2.9. MySQL: exporter, alert, dashboard, tự gắn nhãn primary; bài M1, M2 và diễn tập khôi phục đạt. Watchdog kiểm SMART. Audit cụm: không có mục high |
| 24/12 | Khôi phục MySQL đè lên primary: diễn tập đạt, ghi bị chặn 5 giây. Backup MySQL hỏng thì báo Telegram. Watchdog không báo nhầm khi tắt cụm có kế hoạch. Sửa lỗi Grafana mất quyền dashboard sau bật lạnh |
| 25/12 | Nâng Argo CD 3.6.7. Bật lạnh: Grafana đủ 29/29 dashboard. host2 tự tắt sau khi cụm tắt |
| 28–31/12 | Vault chuyển sang seal Shamir, host2 tự mở khoá. MySQL: dựng lại pod phụ từ dump. host2 tự tắt ba tối liên tiếp. Hai lần nghẽn HDD ngày 30/12 do worker thiếu RAM. Script đăng nhập portal từ laptop. Kế hoạch nâng Talos và chuyển sang cụm mới |

## 8. Sự cố đã gặp và cách xử lý

| Thời điểm | Sự cố | Xử lý |
|---|---|---|
| 14/10 | Lệnh dry-run ở maintenance mode in config kèm secret | Reset cụm, tạo secret mới. Cấm lệnh này; xem Secret chỉ theo tên khoá |
| 15–16/10 | Thiếu RAM, Grafana thrash page cache, API gián đoạn | Giảm RAM control plane, nâng limit Grafana, DB Grafana lên PVC |
| 20/10 | RAM và IO không đủ cho 3 control plane | Còn 1 control plane; chấp nhận rủi ro mất API khi cp1 lỗi |
| 28/10 | Host2 mất Internet: Vault không unseal, Argo CD không đọc được Git | Đăng nhập lại portal; thêm cảnh báo `VaultNotReady` |
| 29–30/10 | Khởi động lạnh 25–50 phút, OOM-kill | Request RAM theo p95 thực tế, PriorityClass, chuyển Prometheus và bộ điều khiển lên w3 |
| 06/11, 10/11, 12/11 | kube-apiserver bị kill vì etcd chậm (IO của HDD) | Thêm RAM cho cp1, giảm ghi etcd, 5 cảnh báo control plane. Gốc vẫn là HDD |
| 06/11 | Rút điện w1: Keycloak chờ 20 phút vì pod kẹt Terminating | Watchdog gắn taint `out-of-service` cho worker chết |
| 10/11 | Cả ngày không có backup | Stop script tự backup trước khi tắt; watchdog báo tuổi backup |
| 13/11 | jenkins-1 treo khi build (hết RAM) | Cài sẵn công cụ, giới hạn RAM container test, dọn cache sau mỗi build |
| 13/11 | Nâng Argo CD: hook kẹt 40 phút vì limit RAM nhỏ | Nâng limit; thêm cảnh báo `ContainerMemoryNearLimit` |
| 13/11 | Nâng Talos w1: demo-app ngừng 17 phút | PDB cho demo-app, Kyverno 2 bản, descheduler |
| 13/11 | Nâng Talos cp1: Vault treo 18 phút (engine volume Longhorn chết) | Longhorn tự xoá pod StatefulSet khi volume tách bất thường; mở Telegram khi bảo trì |
| 23/11 | host2 không tắt cuối tuần (khả năng mất điện), đồng hồ mất giờ | Đồng bộ lại giờ; kiểm giờ là bước đầu mỗi sáng |
| 23/11–01/12 | w3 mất KubeSpan, NotReady | Khắc phục 01/12: KubeSpan đi qua tunnel TLS qua jenkins-1. Chi tiết: [bao-cao-su-co-w3.md](bao-cao-su-co-w3.md) |
| 10/12 | Lab SQL Server AG: primary cũ bật lại sau force failover tự lên PRIMARY (split-brain), rejoin lỗi Msg 41104 | OFFLINE rồi SET ROLE = SECONDARY, thử lại; script rejoin hạ vai primary cũ trước |
| 10/12 | Offsite B2 trả HTTP 503 lúc tắt cụm, unit backup Failed | `talos-offsite-b2.sh` thử lại có giãn cách, báo lỗi theo bước và mã HTTP |
| 14/12 | Sau khi dời Argo CD, Keycloak lên w3: đăng nhập Argo CD treo, pod trên w3 không tới được IP LAN của HAProxy (`*.talos.internal`) | `hostAliases` keycloak.talos.internal -> ClusterIP traefik cho argocd, headlamp, 3 oauth2-proxy; đề xuất thay bằng CoreDNS |
| 15/12 | Khởi động lạnh khi host2 chưa qua captive portal: mất Internet tới khoảng 09:28, tunnel tới w3 không nối, 24 pod cũ kẹt `Terminating` trên w3, 4 StatefulSet không chạy (Keycloak, Prometheus, Alertmanager, Argo CD controller) | Đăng nhập portal thì tự hồi phục. Sửa gốc 16/12: `talos-net-precheck` ghi `/run/talos-net/state` và khởi động lại tunnel khi có mạng; watchdog gắn taint `out-of-service` cho w3 khi lease kubelet cũ hơn dấu tắt `.w3-stopped-at` (chắc chắn không còn container chạy), mất mạng thì chỉ báo |

## 9. Giới hạn hiện tại

- **Một ổ HDD cho cả cụm:** etcd chậm khi khởi động lạnh hoặc rollout lớn.
- **Một control plane:** mất cp1 là mất API; etcd 1 member.
- **Một máy vật lý:** ổ đĩa đã chạy khoảng 59.700 giờ (23/12, SMART chưa có lỗi; watchdog kiểm `disk_health`); backup đã có bản ngoài máy.
- **Phụ thuộc Internet qua portal công ty:** mất mạng thì Keycloak không vào DB, Argo CD không đọc Git.
- **w3 phụ thuộc đường hầm qua jenkins-1:** jenkins-1 tắt hoặc tunnel rớt là w3 mất kết nối. Prometheus ghim trên w3 nên không có metric khi w3 mất; khi đó pod ưu tiên w3 dồn về w1/w2. Sau khi hạ request 22/12, tính theo request thì phần còn lại vừa sát: 22/12 dư khoảng 100 MiB, tính lại 23/12 thiếu khoảng 64 MiB, nên vài pod phụ (ưu tiên 0) có thể Pending; nhóm `talos-core` vẫn đủ chỗ.
- **Volume Longhorn chưa có nơi backup riêng:** Vault có snapshot hằng ngày, Grafana chỉ có 2 bản sao trên cùng ổ HDD (dashboard dựng lại từ Git). Longhorn không hỗ trợ hạ phiên bản.
- **Log dịch vụ Talos** (etcd, kubelet) chỉ nằm trong RAM node, giữ khoảng 45 phút.

## 10. Hạn cần theo dõi

| Hạn | Việc | Làm gì khi tới hạn |
|---|---|---|
| 13/01/2027 | Token `ghcr-pull` | Tạo token mới, cập nhật Sealed Secret |
| 22/01/2027 | Hết trial Google Cloud (300 USD) | Không Upgrade thì tài nguyên GCP dừng (w3, Jenkins, GitLab, Velero, bản offsite GCS; Vault không còn phụ thuộc từ 28/12); Upgrade thì từ đây là tiền thật. Chốt tuần 04/01 |
| 31/01/2027 | `SUSE-SU-2026:6029-1` (samba) trong image Longhorn 1.13.1 | Nâng khi có bản Longhorn vá; chưa có thì kiểm lại `/proc/*/maps` rồi xét gia hạn. libexpat1 và uv bỏ sáng 23/12 |
| 31/01/2027 | 2 CVE `mysql:8.4.13-oraclelinux9` (certifi trong mysql-shell, Go stdlib trong gosu) ignore theo đường dẫn | Đổi tag khi có bản 8.4 mới hết CVE; không thì kiểm lại `/proc/*/maps` |
| 04/03/2027 | Key OpenRouter của Hermes (`hermes-host2-2`, tạo 04/12, hạn mức 0 USD) hết hạn | Tạo key mới bằng `set-openrouter-key.sh`, restart gateway; Gemini là dự phòng |

## 11. Tổng kết DB HA (09–21/12)

Số liệu lấy từ [ke-hoach-db-ha.md](ke-hoach-db-ha.md) (mục 7.7–7.11 và kết quả 09/12) và nhật ký. RAM là request hoặc cấu hình VM, không phải đo tải.

| | MySQL 8.4 GTID (K8s) | Redis Sentinel (K8s) | SQL Server AG trên VM | SQL Server trên K8s | Redis Cluster (K8s) |
|---|---|---|---|---|---|
| Kiểu HA | Primary-replica, binlog GTID bất đồng bộ, 2 pod w1/w2, PVC `local-path-retain` | 1 master + 1 replica, 3 sentinel (2 worker, 1 cp1 `emptyDir`) | AG đồng bộ sql1/sql2 + sql3 configuration-only, Pacemaker, IP ảo listener | Không HA: 1 pod StatefulSet trên w3 | 3 master + 3 replica chia 16384 slot, 6 pod trên w3, PVC `local-path-retain` |
| Failover | Tay (`promote.sh`, đổi nhãn `db-role`) | Tự động (sentinel quorum) | Bước 4 tay (`CLUSTER_TYPE = NONE`); bước 5 tự động (`EXTERNAL` + Pacemaker) | Không có; K8s tạo lại pod cùng PVC | Tự động (đa số master đánh dấu FAIL, replica được bầu) |
| Thời gian đo được | Promote khi primary tắt sạch: gián đoạn ghi 15,3 s, RPO 0; primary chết đột ngột (force delete): khoảng 9,2 s, RPO 0 | R1 xoá master: khoảng 7 s, không mất ghi; R4 xoá cùng lúc 5 pod: Ready khoảng 43 s | Tay: đổi vai 0,9–4,0 s, ghi lại sau 1,6–9,4 s; tự động (`virsh destroy` primary): 32,1 s, primary cũ về SECONDARY sau 66 s | Xoá pod: Ready lại sau 94 s (62 s tắt êm, khoảng 30 s khởi động), dữ liệu còn | Xoá pod master: gián đoạn 7 s, không failover (pod tạo lại kịp); master treo (`DEBUG SLEEP`): failover 9 s |
| RAM | Request 256Mi mỗi pod (22/12, trước 320Mi; p95 7 ngày 211 MiB) | Kế hoạch: redis 64 + 24 MiB mỗi pod, sentinel 24 MiB | 3 VM: 2560 + 2560 + 2304 MiB; chỉ chạy khi cụm tắt | Request 1 GiB (22/12, trước 2 GiB), limit 2,5 GiB; dùng tối đa 908 MiB trong 7 ngày gần như không tải | Request 48 MiB x 6 = 288 MiB (w3 0,66 lên khoảng 0,70) |
| Bài học | Nhãn `db-role` mất khi pod tạo lại (Service primary không endpoint); `super_read_only` không đặt trong my.cnf | Sentinel trên cp1 không có PV local-path; thiếu quorum thì đúng là không failover (R3) | AG NONE không có trọng tài: primary chết bật lại gây split-brain; thứ tự OFFLINE trước force; Ubuntu 24.04 cần sửa gói (libldap, `resource-agents`); không có STONITH (lab) | Chỉ vừa w3 (w1, w2 thiếu RAM); w3 tắt ngoài giờ thì DB không chạy; SSMS cần `tcp:127.0.0.1,14331` | Redis 8.12 cần `cluster-bus-port-protected-mode no` hoặc TLS bus; `kill -STOP` không treo được PID 1; client phải dùng `-c` và hash tag |
| Việc còn lại | Bán đồng bộ (M1, M2, exporter, alert, dashboard, tự gắn nhãn primary xong 23/12) | R4b; volume cho sentinel trên cp1 | Tách thời gian 32 s theo log Pacemaker, thử giảm `token` Corosync; fencing nếu làm thật | Không làm AG trên K8s (cần phần mềm thương mại); xem image-scan cho image Ubuntu | Đã gỡ khỏi cụm 21/12, manifest còn ở `platform/redis-cluster`; mất node (C2) cần 3 node đủ RAM |

Nhận xét: failover tay nhanh nhất (vài giây) nhưng cần người và dễ split-brain; tự động chậm hơn (Sentinel 7 s, Redis Cluster 9 s, Pacemaker 32 s) nhưng không cần người. Giới hạn chung của lab là RAM (22/12 request w1 48 %, w2 64 %, nhưng phải chừa chỗ cho pod dồn về khi w3 mất) và một ổ HDD.
