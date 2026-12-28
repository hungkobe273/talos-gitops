# Kiến trúc cụm talos-kvm

Người thực hiện: Hưng, Phúc. Cập nhật: 22/12/2026.

Cụm Kubernetes on-premise trên một máy KVM (kvm-host2), thêm một worker trên Google Cloud nối bằng KubeSpan, vận hành theo GitOps. Code đi từ GitHub qua Jenkins, được quét và ký, rồi Argo CD triển khai blue-green. Cụm kéo image của ứng dụng thẳng từ GHCR và chỉ chạy image có chữ ký của Jenkins (Harbor nội bộ đã bỏ 09/11).

Khi có thay đổi hạ tầng hoặc cấu hình, sửa file này cùng commit và ghi thêm vào [nhat-ky-thay-doi.md](nhat-ky-thay-doi.md).

## 1. Bộ sơ đồ

Sáu hình, đọc từ tổng quát đến chi tiết; mỗi hình trả lời một câu hỏi. Màu theo nhóm: xanh ngọc là nền tảng, cam là bảo mật, xanh lá là ứng dụng, xanh dương là danh tính, tím là giám sát; khung nét đứt là dịch vụ bên ngoài. Trong các hình luồng, nét xanh chuyển động chỉ hướng dữ liệu, nét cam đứt là Kyverno kiểm chữ ký.

### 1.1 Bối cảnh: hệ thống nói chuyện với ai

![Bối cảnh](so-do/boi-canh.svg)

### 1.2 Hạ tầng vật lý: cái gì chạy trên máy nào

![Hạ tầng vật lý](so-do/ha-tang.svg)

Ba VM Talos on-prem dùng chung một ổ HDD của host2 (nút thắt IO: lúc khởi động lạnh 03/11, CPU chờ đĩa 43–64% thời gian). w3 trên GCP có đĩa riêng. Volume dùng local-path nên pod có dữ liệu bị ghim vào đúng một worker. Từ 05/11 tới 09/11 có thêm StorageClass `nfs-host2` (đã gỡ cùng Harbor 09/11): PV nằm trên NFS server của host2 (`/srv/nfs/k8s`, ngoài các VM), mount được từ w1 và w2; Harbor registry (image, chữ ký) chạy trên `nfs-host2` từ 05/11. Test Postgres T1–T8 đạt (pod chuyển node giữ dữ liệu, sập khi ghi tự phục hồi, mất NFS 60 s chỉ treo), nhưng fsync qua NFS chậm gấp 4, nên DB (Harbor postgres, Vault) cùng Grafana, Prometheus, VictoriaLogs vẫn dùng local-path. Anh góp ý 05/11: NFS là một server đơn, không HA. Từ 06/11 có **Longhorn** (StorageClass `longhorn`): mỗi worker w1, w2 có thêm đĩa qcow2 20G `vdb` dành riêng, mỗi PV giữ 2 bản sao trên 2 worker. Test L1–L6: rút điện một worker thì Postgres tự lên ở worker kia sau 4:45 với đủ dữ liệu, sập giữa lúc ghi vẫn toàn vẹn, fdatasync 4,7 ms (NFS 51 ms), Velero backup/khôi phục được dữ liệu volume. Giới hạn: 2 bản sao vẫn cùng ổ HDD của host2, chống mất một node chứ không chống mất host2; và khi mất một worker, worker còn lại chưa chạy được hết pod (memory request w1 69%, w2 67% sau khi bỏ Harbor). Grafana (SQLite) chạy trên Longhorn từ 06/11 (`grafana-longhorn`), Vault từ 10/11 (`data-vault-0`, `audit-vault-0`): w1, w2 không còn PV local-path nào. Harbor và NFS gỡ 09/11. Thử I/O scheduler BFQ trên host2 10/11 để ưu tiên đĩa cho cp1: etcd chậm hơn, đã lùi về mq-deadline (`docs/luu-tru/de-xuat-bfq.md`).

### 1.3 Thành phần trong cụm: ai gọi ai

![Thành phần trong cụm](so-do/thanh-phan.svg)

### 1.4 Luồng đưa code lên production

![Luồng deploy](so-do/luong-deploy.svg)

### 1.5 Backup hằng ngày

![Luồng backup](so-do/luong-backup.svg)

### 1.6 Phụ thuộc bên ngoài

![Phụ thuộc bên ngoài](so-do/phu-thuoc.svg)

Nguồn các hình là file text D2 trong [so-do/](so-do/) (`chung.d2` chứa màu và kiểu dùng chung). Sửa xong thì xuất lại, ví dụ `d2 docs/so-do/ha-tang.d2 docs/so-do/ha-tang.svg`. Logo lấy từ CNCF artwork và Simple Icons, được nhúng thẳng vào SVG.

## 2. Hạ tầng

Sơ đồ: mục 1.2.


| VM | IP | vCPU | RAM | Tên node | Ghi chú |
|---|---|---|---|---|---|
| cp1 | 10.10.10.11 | 2 | 4 GB (3,5 GB tới 12/11) | talos-w9b-tsv | control plane duy nhất từ 20/10 |
| w1 | 10.10.10.21 | 2 | 4 GB (4,5 GB tới 12/11) | talos-hdl-7jo | thường chạy Vault hoặc Grafana (Longhorn, không ghim), Kyverno, Traefik, một pod MySQL và Redis; đĩa thứ hai `vdb` 20G cho Longhorn |
| w2 | 10.10.10.22 | 2 | 4,5 GB | talos-iv6-z5m | ghim VictoriaLogs (30/11); thường chạy Vault hoặc Grafana (Longhorn, không ghim), Kyverno, Traefik, một pod MySQL và Redis; đĩa thứ hai `vdb` 20G cho Longhorn |
| w3 (GCP) | 10.148.0.4 | 2 | 8 GB | w3 | VM GCP e2-standard-2 (asia-southeast1-b), nối cụm bằng KubeSpan (WireGuard) từ 30/10, từ 01/12 đi qua tunnel TLS qua jenkins-1 (wstunnel); taint `cloud=gcp:NoSchedule`; ghim Prometheus (VictoriaLogs về w2 từ 30/11); ưu tiên (preferred, w3 tắt thì về on-prem) Alertmanager, argo-rollouts, sealed-secrets, kube-state-metrics, prometheus-operator, velero, toàn bộ Argo CD (repo-server, applicationset, application-controller, redis từ 06/11; argocd-server từ 14/12, `helm upgrade` tay), Keycloak (14/12), cert-manager, external-secrets, headlamp, 3 oauth2-proxy, metrics-server (14/12), job ZAP, job image-scan. Giữ on-prem có chủ đích: kyverno (webhook cho mọi request API, qua tunnel dễ timeout), traefik (đường vào LAN), coredns (DNS cả cụm), pod có PVC Longhorn hoặc local-path (Longhorn không chạy trên w3; Grafana, Vault, MySQL, Redis). Pod trên w3 không tới được IP LAN của HAProxy host2: từ 18/12 CoreDNS trỏ mọi `*.talos.internal` về Service traefik (mục 7), thay `hostAliases` 14/12. Pod ưu tiên w3 không tự dời khi w3 lên muộn: CronJob `descheduler-w3` chạy phút :55 từ 08:55 tới 16:55 (từ 14/12, trước là :45); bật 08:15–17:15 T2–T6 (job `w3-stop-mon-wed` tắt sớm 10:40 T2/T4; tạm dừng 16–18/11, bật lại 18/11) |
| cp2, cp3 | .12, .13 | | | | đã xoá 09/12 (VM, đĩa, snapshot); muốn HA control plane thì tạo mới |

- Node chạy Talos Linux, không có SSH, quản trị bằng API `talosctl`.
- Dịch vụ truy cập qua HAProxy :443 trên host2 rồi vào Traefik. Tên miền `*.talos.internal`, chứng chỉ do CA nội bộ (cert-manager) cấp. Laptop cần thêm tên vào file hosts ([truy-cap.md](truy-cap.md)).
- Host2 ra Internet qua captive portal của văn phòng. Host2 bị tắt cuối ngày (khoảng 17:00; từ 16/11 T2/T4 cũng làm cả ngày); bật/tắt cụm theo runbook; từ 16/12 cụm tự tắt 16:50 T2–T6 (`talos-cluster-autostop`, báo trước 16:35, hoãn trong ngày bằng `~/talos-kvm/.skip-autostop`). Từ 25/12 (sau khi cài bản mới) host2 cũng tự tắt 5 phút sau khi cụm tắt xong; giữ host2 chạy trong ngày bằng `~/talos-kvm/.keep-host2`, còn VM nào bật thì không tắt. Chốt 17/12: 16:50 là giờ tắt cố định mọi ngày T2–T6, kể cả T3/T5 Hưng về 15:30, vì anh Thắng dùng chung cụm; tắt sớm hơn giờ này phải báo trước anh Thắng.

## 3. Luồng đưa code lên production

1. **Push code** lên GitHub (talos-demo-app). Jenkins kiểm tra repo 5 phút một lần.
2. **Jenkins quét, build và ký**: gitleaks quét toàn bộ lịch sử Git, test có coverage, govulncheck, gosec, quality gate SonarQube; build image amd64 + arm64, đẩy lên GHCR một lần; Trivy quét đúng digest vừa đẩy; SBOM CycloneDX; ký cosign. Cổng nào lỗi thì dừng, không có image được ký.
3. **Jenkins sửa `newTag`** trong `apps/demo-app/kustomization.yaml` của repo này và push.
4. **Argo CD đồng bộ** commit mới vào Rollout của demo-app. Mọi thay đổi trong cụm đi qua Git; sửa tay sẽ bị self-heal đưa về.
5. **Blue-green**: pod preview kéo image thẳng từ `ghcr.io/hungkobe273/talos-demo-app` (từ 09/11; trước đó qua bản sao Harbor, chờ replicate 10 phút); Kyverno từ chối nếu image không có chữ ký của Jenkins. Preview phải qua smoke test, phân tích tỉ lệ lỗi và quét ZAP rồi mới nhận traffic. Bản cũ giữ thêm 10 phút để quay lại nhanh.

Đo ngày 28/10: từ lúc push tới lúc bản mới nhận traffic khoảng 12 phút (pipeline khoảng 6 phút, blue-green khoảng 6 phút). Kéo image từ Harbor 5 đến 7 giây (Harbor đã bỏ 09/11, nay kéo từ GHCR, bỏ được khoảng chờ replicate).

GitHub Actions và GitLab CE vẫn build cùng app để so sánh, nhưng chỉ tạo image `sha-*` không ký và không deploy.

## 4. Thành phần trong cụm

29 ứng dụng Argo CD (đếm 22/12) theo mô hình app-of-apps: `bootstrap/root.yaml` apply tay một lần, app `root` quản lý các app còn lại trong `argocd-apps/`.

| Nhóm | App Argo CD | Chart / phiên bản | Vai trò |
|---|---|---|---|
| Nền tảng | root | | app-of-apps |
| | Argo CD (cài bằng Helm, `bootstrap/argocd-values.yaml`) | argo-cd 10.20.13 (Argo CD v3.6.7, từ 25/12) | GitOps, Server-Side Diff; application-controller RSS trung bình khoảng 530 MiB (đo 13/11, [de-xuat-argocd-3.6.md](luu-tru/de-xuat-argocd-3.6.md)) |
| | traefik | traefik 42.4.0 (Traefik v3.7.18, từ 16/11) | ingress |
| | cert-manager, cert-manager-issuers | cert-manager v1.21.3 (từ 12/11) | chứng chỉ từ CA nội bộ `talos-internal-ca` |
| | sealed-secrets | 2.20.0 | secret mã hóa nằm trong Git |
| | local-path | | lưu trữ trên đĩa worker |
| | longhorn | longhorn 1.13.1 (từ 22/12) | StorageClass `longhorn`: mỗi PV 2 bản sao trên w1 và w2 (đĩa riêng `vdb` 20G mỗi worker), node chết thì pod lên worker kia với đúng dữ liệu (từ 06/11, theo góp ý NFS không HA) |
| | descheduler | 0.37.0 | cân bằng lại pod giữa w1 và w2, mỗi 30 phút (từ 13/11, trước là 10 phút); từ 13/11 có thêm plugin `RemovePodsViolatingTopologySpreadConstraint` xét cả `ScheduleAnyway`, để demo-app không nằm cả 2 pod trên một worker |
| | argo-rollouts | 2.43.8 | blue-green và phân tích |
| | admission-policies | | PriorityClass `talos-core` (2000, từ 06/11: Traefik, Keycloak, Kyverno, cert-manager, External Secrets, Vault) và `talos-pinned` (1000, pod bị ghim); ValidatingAdmissionPolicy `require-memory-request` (Deny + Audit từ 05/11) |
| | gcp-tools | | pod nginx `tunnel-proxy` và Ingress cho Jenkins, GitLab, SonarQube trên GCP (qua tunnel SSH của host2) |
| Bảo mật | kyverno | 3.9.2 (Kyverno 1.19.2, từ 12/11) | ImageValidatingPolicy: chỉ nhận image ký bằng khoá Jenkins, webhook chỉ ở ns demo. Từ 13/11 admission controller chạy 2 bản (một bản mỗi worker), PDB `minAvailable: 1`: policy để `failurePolicy: Fail`, nên chỉ một bản thì lúc bản đó bị drain không tạo được pod demo-app nào |
| | vault | 0.34.1, image Vault 2.2.2 (từ 17/11) | secret của ứng dụng, seal Shamir (từ 28/12, trước là GCP KMS), `vault-unseal.service` trên host2 tự mở khoá, audit log |
| | external-secrets | 2.14.0 | đưa secret từ Vault vào Secret của pod |
| | image-scan | | CronJob Trivy 09:45 T2–T6 (12:30 tới 16/11) quét mọi image đang chạy, alert `ImageScanCritical` khi có CVE CRITICAL (từ 01/12 chỉ xét job quét mới nhất; `KubeJobFailed` của job image-scan vào receiver `null`). Từ 13/11 có danh sách bỏ qua có hạn (`trivyignore.yaml`, mỗi mục có lý do và ngày hết hạn) cho các mã CRITICAL chưa nâng được; 22/12 còn 6 mục (Longhorn, MySQL, grpc-gateway), sớm nhất 15/01/2027 |
| Danh tính | keycloak | keycloakx 7.4.0, image Keycloak 26.8.2 (từ 16/11; image optimized `ghcr.io/hungkobe273/talos-keycloak`, build bằng GitHub Actions) | SSO OIDC/SAML, DB trên Supabase |
| | oauth2-proxy | | đăng nhập Keycloak trước Prometheus, Alertmanager, vmui của VictoriaLogs (`logs.talos.internal`, chỉ mở `/select`) |
| | headlamp | 0.45.0 | giao diện cụm |
| Giám sát | monitoring | kube-prometheus-stack 92.2.0 | Prometheus, Alertmanager, Grafana |
| Log tập trung | victoria-logs | victoria-logs-single 0.13.10 | lưu log 7 ngày (tối đa 4 GiB), tra cứu bằng vmui `https://logs.talos.internal/select/vmui/` (LogsQL, theo trường, từ 05/11, anh duyệt); Grafana dashboard "Log tập trung" chỉ để theo dõi (số dòng theo pod, dòng có chữ error) |
| | otel-collector | opentelemetry-collector 0.176.0 | DaemonSet trên cả 4 node, đọc `/var/log/pods`, gắn namespace/pod/container, đẩy OTLP về VictoriaLogs; từ 05/11 tách log JSON thành trường ngay lúc thu (processor `transform/parse`, namespace `demo`, `argocd`), `level` thành severity |
| Backup | velero | velero 12.2.2 (Velero v1.18.4, plugin GCP v1.14.4) | backup object Kubernetes lên bucket GCS `talos-kvm-velero-vtc` 09:30 T2–T6, giữ 30 ngày; ưu tiên chạy trên w3. node-agent (backup dữ liệu PV Longhorn theo file, kopia) có từ 06/11, **tắt từ 10/11** vì không backup nào dùng mà mỗi lần khởi động đọc khoảng 215 MB từ HDD; dữ liệu Vault đã nằm trong gói backup 16:45, Grafana dựng lại từ Git. Cần thì bật tạm `deployNodeAgent` |
| Khác | descheduler-w3, metrics-server, snapshot-crds, hermes | descheduler 0.37.0, metrics-server 3.14.0 | descheduler-w3 đưa pod ưu tiên w3 về lại w3 (phút 55 mỗi giờ, 08:55–16:55 T2–T6); metrics-server cho `kubectl top`; CRD VolumeSnapshot; ServiceAccount chỉ đọc cho Hermes |
| Database lab | mysql, redis, mssql | MySQL 8.4.13, Redis 8.12.2, SQL Server 2022 | thực hành HA ([ke-hoach-db-ha.md](ke-hoach-db-ha.md)); **không tự sync**: push xong phải sync tay thì thay đổi mới áp |
| Ứng dụng | demo-app | | app Go mẫu, Rollout blue-green, 2 pod rải 2 worker (`topologySpreadConstraints`); từ 13/11 có PDB `maxUnavailable: 1` nên drain chỉ đuổi từng pod một |

Talos v1.14.7 trên cả 4 node (từ 27/11, nâng từng node bằng `host2/bin/talos-upgrade-node.sh`, [ke-hoach-talos-1.14.7.md](luu-tru/ke-hoach-talos-1.14.7.md)), Kubernetes v1.37.2 (từ 16/11, `talosctl upgrade-k8s`), CNI Flannel 0.28.11. MTU của pod là 1330: flannel lấy MTU KubeSpan 1380 trừ 50 byte VXLAN, nên gói từ pod sang w3 không vượt MTU. Card `flannel.1` giữ MTU cũ (1410 trên w3, 1450 trên các node còn lại) tới lần khởi động lại node, vẫn lớn hơn gói của pod nên không ảnh hưởng.

## 5. Bảo mật

- **Chuỗi cung ứng**: mọi cổng của Jenkins đã thử bằng commit hoặc image lỗi cố ý. Image không ký bị Kyverno từ chối (Kyverno đọc chữ ký trên GHCR). Khoá công khai cosign ở `platform/cosign/cosign.pub`. Image đang chạy được quét lại mỗi ngày làm việc (app `image-scan`); 02/11 còn 11/48 image có CVE CRITICAL, phân tích ở `TTS_QTDV/design/cve-con-lai-02-11.md`; 13/11 còn 0 sau khi nâng Argo CD 3.6.1 và bỏ qua có hạn 3 mã chờ bản nâng (Longhorn 2, flannel 1).
- **Secret**: hạ tầng dùng Sealed Secrets. Biến môi trường của ứng dụng nằm ở Vault (`kv/demo/demo-app`), External Secrets đưa vào pod; đổi giá trị không cần commit.
- **Đăng nhập**: Keycloak SSO cho Grafana, Argo CD, Headlamp, Vault, Jenkins, GitLab, SonarQube, và Prometheus, Alertmanager, vmui của VictoriaLogs qua oauth2-proxy. Quyền theo nhóm `talos-admins`, `talos-viewers`. Mỗi công cụ giữ một tài khoản dự phòng khi Keycloak hỏng.
- **Mạng**: dịch vụ chỉ mở trong LAN qua HAProxy. w3 nối cụm bằng WireGuard (KubeSpan). Từ 01/12 gói KubeSpan tới w3 đi qua wstunnel: host2 (unit `kubespan-wstunnel`, DNAT UDP 51820) -> `wss://jenkins-1:443` (unit `kubespan-wstunnel-server`, chỉ chuyển tới 10.148.0.4:51820, path prefix bí mật ngoài Git) -> w3 qua mạng nội bộ GCP. Firewall GCP chỉ mở cho IP công ty: UDP 51820 và API Talos tới w3, TCP 443 tới jenkins-1 (`jenkins-wstunnel`). jenkins-1 tắt thì w3 mất kết nối; watchdog `w3_tunnel` báo Telegram. Chi tiết: [bao-cao-su-co-w3.md](bao-cao-su-co-w3.md).
- **SSH vào host2** (từ 13/11, `host2/ssh/`): cấm root, tắt keyboard-interactive; từ mạng VM `10.10.10.0/24` và mạng pod `10.244.0.0/16` không ai đăng nhập được (`DenyUsers *`), nên pod bị chiếm không SSH ngược lên host2. Từ 13/11 SSH chỉ nhận khoá (giai đoạn B, `20-no-password.conf`); mật khẩu mới chỉ dùng cho sudo. host2 không còn quyền ghi lên GitHub (remote HTTPS chỉ đọc). rpcbind (cổng 111) đã `mask`, host2 không dùng NFS.

## 6. Vận hành

- **Backup** hằng ngày 16:45 trên host2 (ngoài cụm): snapshot etcd, dump DB Keycloak (Supabase), snapshot Vault (dump DB Harbor tới 09/11); gom thành một gói mã hóa GPG, đẩy lên Backblaze B2 và Google Cloud Storage (từ 30/10; tài khoản ghi lên GCS chỉ thêm được, không xoá được). Lỗi bước nào thì báo Telegram. Đã thử giải mã gói backup; đã diễn tập khôi phục Vault (29/10; 10/11 lại trên Longhorn: 59 s từ snapshot tới đọc được secret) và **toàn cụm lên GCP (05/11): RTO chính 51 phút (demo-app trả 200 từ cụm mới), RTO đầy đủ 54 phút, RPO 6–7 phút**; ước lượng chạy sạch khoảng 40 phút. Từ 03/11 thêm Velero backup object Kubernetes lên GCS (bucket riêng, chặn public, SA chỉ có quyền với object của bucket này); dữ liệu PV local-path vẫn lấy từ gói hằng ngày; từ 06/11 Velero có node-agent để backup dữ liệu PV Longhorn theo file khi cần. Từ 13/11 gói backup có cả khoá Sealed Secrets (xuất mỗi lần) và file dựng lại w3/host2; quy trình khôi phục theo từng kịch bản: [khoi-phuc-tham-hoa.md](khoi-phuc-tham-hoa.md).
- **Cảnh báo**: Prometheus/Alertmanager báo Telegram khi cụm còn sống (demo-app, ExternalSecret, Keycloak, `VaultNotReady`, `VaultDown`, `ImageScanCritical`, `VeleroBackupFailed`, `VeleroNoRecentBackup`; từ 10/11 Longhorn: `LonghornVolumeFaulted` 5 phút, `LonghornVolumeDegraded` 20 phút, `LonghornNodeNotReady`, `LonghornDiskAlmostFull` > 80%; từ 13/11 5 cảnh báo control plane như `KubeAPIShortOutage`, `EtcdRequestsSlow`, và `ContainerMemoryNearLimit` khi RSS > 90 % limit RAM trong 10 phút). Hằng sáng 09:00 T2–T6 `talos-upstream-check` trên host2 báo Telegram khi Longhorn hoặc Talos có bản mới. Sự cố Vault 13/11 cho thấy cảnh báo đã gửi đúng nhưng không ai xem Telegram lúc bảo trì: lúc nâng cấp phải mở Telegram. Watchdog trên host2 (`host2/bin/talos-watchdog.sh`) và healthchecks.io báo khi cả cụm chết; từ 05/11 watchdog kiểm dung lượng đĩa (09/11 bỏ kiểm `nfs-server` khi gỡ NFS, nay đo `/var/lib/libvirt/images`); từ 06/11 watchdog gắn taint `node.kubernetes.io/out-of-service` khi VM worker đã tắt hẳn và node không Ready (để StatefulSet như Keycloak chuyển được node), gỡ khi VM chạy lại; từ 10/11 `eso_kick`: Vault đã Ready mà ClusterSecretStore hoặc ExternalSecret còn lỗi thì annotate để External Secrets thử lại ngay, mỗi lần watchdog chạy (3 phút) (ESO tự lùi thời gian thử lại tới khoảng 16 phút sau mỗi lần Vault dừng). Service `talos-watchdog-mysql` trên host2 (23/12, vòng lặp 15 giây) gắn lại nhãn `db-role=primary` khi pod MySQL primary tạo lại.
- **Hermes (trợ lý qua Telegram)**: chỉ đọc cụm. Hành động ghi (restart, xoá pod lỗi, chạy CronJob trong `demo`, `traefik`, `keycloak`) đi qua dịch vụ `k8s-action-approver` trên host2: bot Talos Action đăng tin có nút Duyệt / Từ chối, trả lời vào tin người hỏi; chỉ chạy sau khi có người bấm Duyệt, bằng SA `hermes-actor` quyền hẹp. Group Hermes là supergroup từ 08/12 (để hai bot trả lời chéo được; Talos Action là admin không quyền). Yêu cầu trùng (cùng hành động, đối tượng trong 30 phút) bị script chặn cho tới khi người dùng đồng ý tạo mới. Chi tiết: [de-xuat-hermes-hanh-dong.md](de-xuat-hermes-hanh-dong.md).
- **Log tập trung** (30/10): OpenTelemetry Collector thu log mọi pod, đẩy về VictoriaLogs; tra cứu bằng vmui sau oauth2-proxy (`talos-admins`, `talos-viewers`); Grafana chỉ giữ dashboard theo dõi và datasource cho cảnh báo từ log. Chọn VictoriaLogs thay SigNoz vì SigNoz tự host không có SSO và cần ClickHouse 2–4 GiB RAM; đầu thu là OTLP chuẩn nên đổi backend chỉ cần đổi exporter. Từ 05/11 (anh góp ý tra theo trường như ELK): log JSON (demo-app, Argo CD, Keycloak) được tách thành trường lúc thu, `level` đổi thành `severity_text` chuẩn, tra theo trường và hàm tổng hợp, ví dụ `route:* | stats by (status) count()`; vmui cho tra tự do.
- **Khởi động lạnh**: đo lại 06/11 sau khi có Longhorn: dịch vụ chính (demo, Harbor, Keycloak) lên trong khoảng 6–6,5 phút; 09/11 cold start thật (tính cả lúc host2 boot) Keycloak +7:42, Grafana +10:51, Grafana (trên Longhorn, chờ Longhorn khởi động) khoảng 9 phút; cụm đọc khoảng 8,4 GB từ HDD lúc khởi động. 10/11 sáng (sau khi bỏ Harbor): xanh khoảng +9:00, Grafana +8:55; 12/11 cold start thật (CSI 1 bản): Keycloak +6:37, Vault +7:14, Grafana +7:57. 10/11 09:51 thử sau khi Vault sang Longhorn (chỉ tắt bật VM): Keycloak +5:44, Vault +6:52 (chờ Longhorn gắn lại volume, chậm hơn local-path khoảng 1 phút), Grafana +8:14, xanh +8:33. `coldstart-watch` trên host2 ghi các mốc mỗi lần host2 boot (`~/talos-kvm/coldstart-logs/`). Trước Longhorn: khoảng 6 phút (5:59, đo 03/11 13:16) từ lúc bật VM tới khi mọi app Healthy, không can thiệp tay, có khởi động lại host2; trước các bản sửa ngày 03/11 là khoảng 11 phút. Keycloak có sidecar `prefetch` đọc tuần tự jar vào page cache nên JVM khởi động 25–29 giây thay vì 98–111 giây; Grafana tắt 16 plugin không dùng. Nút thắt vẫn là ổ HDD: lúc khởi động cụm đọc khoảng 5,5 GB, ba pod về cuối (Keycloak, harbor-jobservice, Grafana) chỉ cách nhau 11 giây. Tắt cụm bằng `talosctl shutdown --force`, control plane trước rồi worker, để pod giữ nguyên node (từ 03/11, xem nhật ký). **Từ 10/11 tắt bằng `host2/bin/talos-cluster-stop.sh`**: tạm dừng Argo CD cho app có volume Longhorn (`monitoring`, `vault`, annotation `skip-reconcile`), thu Grafana và Vault về 0, chờ volume `detached` rồi mới tắt cp1, w1, w2; lúc host2 boot `talos-cluster-resume.service` chờ instance-manager Longhorn trên w1, w2 Ready rồi trả replicas và trả app cho Argo CD. Volume không còn `faulted` và không dựng lại bản sao (instance-manager đọc khoảng 0,42 GB thay vì 1,55 GB). Cold start thật 10/11 11:35 (tính từ libvirtd): API +1:55, Keycloak +6:26, **Vault +6:49, store Vault Valid +7:19, Grafana +8:01**, cả cụm xanh trước +10:30; lần 10:22 (tắt kiểu cũ, volume faulted) là Vault +7:11, Grafana +9:17.
- **Mất một worker** (test 06/11, rút điện w1): Longhorn giữ dữ liệu (2 bản sao), watchdog gắn taint `out-of-service`, các pod `talos-core` đẩy pod ưu tiên thấp (Grafana, Argo CD UI, Headlamp...) để chạy trên worker còn lại: Keycloak trả lời lại sau khoảng 5,5 phút, Harbor và demo không gián đoạn. Giới hạn: RAM dùng thật của 2 worker (khoảng 4,5 GiB) lớn hơn một worker (3,9 GiB) nên không chạy được hết app. Test lại 10/11 13:49 sau khi Vault sang Longhorn và CSI sidecar còn 1 bản (rút điện w1, nơi có vault-0, keycloak-0 và csi-attacher): taint +1:55, csi-attacher lên ở w2 +2:39, **Vault Ready trên w2 +3:34, store Vault Valid +3:35, Keycloak +3:46**, demo-app luôn còn 1 pod Ready; Grafana bị đẩy ra (Pending) tới khi w1 về. Bật lại w1: taint gỡ +1:15, 3 volume dựng lại bản sao và `healthy` sau +4:26, Grafana +5:53. Ổ HDD chung có lúc làm etcd trượt health check, Talos gỡ VIP khoảng 25 s.
- **Tầng GCP bằng Terraform** (`infra/gcp`, từ 06/11): 40 tài nguyên (3 VM, 2 IP, image, 6 firewall, lịch bật/tắt và snapshot, job Scheduler, 3 bucket, 4 SA, 2 custom role, 5 quyền IAM, KMS, Cloud SQL, 9 API) đã import vào state ở bucket `talos-kvm-tfstate-vtc` (versioning), `plan` báo `No changes`. w3, `jenkins-1`, `gitlab-1` bật 08:15–17:15 T2–T6; 3 job Cloud Scheduler `*-stop-mon-wed` (SA `w3-stopper`, tắt sớm T2/T4 từ 10/11) tạm dừng 16/11 vì T2/T4 làm cả ngày, bật lại 18/11, tạm dừng lại từ 30/11; chi phí ước khoảng 72 USD/tháng (62 USD nếu tắt sớm T2/T4), chưa đối chiếu với Billing, chi tiết `docs/luu-tru/de-xuat-giam-chi-phi-gcp.md`. Sửa hạ tầng GCP qua Terraform, không sửa tay trên Console.
- **Nâng Talos** (từ 13/11): `host2/bin/talos-upgrade-node.sh <ip> <version>` chỉ in kế hoạch và kiểm trước; thêm `--yes` mới nâng. Script đọc schematic đang chạy trên node để giữ extension, kiểm node Ready, Longhorn healthy và còn replica ở node khác, chụp etcd trước khi nâng cp1, xoá pod CSI Longhorn trên node (PDB `minAvailable: 1` với 1 replica chặn drain), rồi chờ cụm ổn định. Thứ tự đã dùng: w2, w1, w3, cp1. Sau khi nâng worker, các pod ưu tiên w3 dồn về w1/w2 cần `rollout restart` để về lại w3.
- **Request RAM** (đo lại 22/12 theo Prometheus 7 ngày): hạ request 8 app, giữ limit; w1 48 %, w2 64 %, cp1 32 %, w3 70 %. Tính theo request, mất w3 thì phần còn lại vừa sát (22/12 dư khoảng 100 MiB, tính lại 23/12 thiếu khoảng 64 MiB; vài pod phụ có thể Pending, nhóm `talos-core` vẫn đủ chỗ): thêm app mới có thể làm `KubeMemoryOvercommit` bật lại. SQL Server chạy tải nặng thì tăng request lại.
- **Nâng Longhorn** (22/12, 1.13.1): backup Vault và etcd, đổi `targetRevision`, chờ pod lên hết, rồi đổi engine từng volume, Vault sau cùng ([ke-hoach-nang-longhorn-1131.md](ke-hoach-nang-longhorn-1131.md)). Không hạ phiên bản được. Kéo image mất khoảng 15 phút trên HDD chung và làm `ControlPlaneIOPressure` bật, nên không nâng thứ khác cùng lúc.
- **Runbook**: bật/tắt hằng ngày, kiểm tra backup, xử lý các lỗi đã gặp (ngoài repo, file `talos-kvm-runbook.md`).

## 7. Giới hạn đã biết

- Một ổ HDD dùng chung cho etcd, Prometheus và kéo image: IO là giới hạn chính.
- Chỉ 1 control plane để tiết kiệm RAM: mất cp1 thì mất API cho tới khi bật lại.
- Phụ thuộc Internet qua captive portal: mất mạng thì Keycloak không vào được DB (Supabase), Argo CD không đọc được Git, w3 rời cụm (mất Prometheus). Vault không cần Internet để mở khoá từ 28/12, đổi lại khoá mở nằm trên host2 và host2 phải chạy thì Vault mới tự mở. Tunnel tới GCP có `ConnectTimeout` để tự nối lại khi đăng nhập portal muộn. Từ 16/12: `talos-net-precheck.service` kiểm `generate_204` lúc boot, ghi `/run/talos-net/state` (OK, PORTAL, NONE), ssh vào host2 thấy cảnh báo, có mạng thì khởi động lại tunnel ngay. Không chặn VM: cụm on-prem lên được không cần Internet, w3 do lịch GCP bật.
- Khởi động lạnh khi tunnel tới w3 chưa nối (15/12): pod cũ trên w3 kẹt `Terminating`, StatefulSet ưu tiên w3 (keycloak-0, alertmanager-0, argocd-application-controller-0) không chạy. Từ 16/12 watchdog (`w3_oos_reconcile`) gắn taint `out-of-service` lên w3 chỉ khi lease kubelet w3 cũ hơn dấu `.w3-stopped-at` mà `talos-cluster-stop.sh` ghi lúc đã tắt hẳn w3 (w3 chưa chạy pod nào từ lúc tắt), gỡ ngay khi kubelet w3 gia hạn lease. w3 từng sống lại rồi mới mất (có thể chỉ mất mạng, pod vẫn chạy) thì không tự gắn, chỉ báo. Prometheus ghim w3 (local-path) vẫn chờ w3.
- w3 không tới được `*.talos.internal` và host2: từ 18/12 CoreDNS rewrite mọi `*.talos.internal` về Service traefik cho mọi pod (`talos/coredns/Corefile`, ConfigMap do Talos quản: áp lại sau mỗi `talosctl upgrade-k8s`), thay `hostAliases` 14/12. Pod trên w3 dùng DNS qua TCP vì UDP qua đường hầm mất khoảng 1% gói.
- Volume local-path còn lại (Prometheus, SQL Server trên w3; VictoriaLogs trên w2; MySQL, Redis trên w1, w2) ghim vào một node: node đó tắt thì dịch vụ đó ngừng. Vault và Grafana đã trên Longhorn (10/11, 06/11).
- Tắt cụm bằng lệnh tay (không qua `talos-cluster-stop.sh`) hoặc mất điện khi volume Longhorn còn gắn: lúc bật lại Longhorn đánh dấu volume `faulted`, dựng lại bản sao (đọc thêm khoảng 1,1 GB), Vault và Grafana chờ thêm 1–2 phút. App mới có PVC Longhorn phải thêm vào danh sách `WORKLOADS` của script. Từ 12/11 script kiểm trước: 30 phút gần nhất chưa có backup thành công thì tự chạy backup, lỗi thì không tắt.
- Longhorn instance-manager trên một worker bị tạo lại (13/11, lúc cp1 khởi động lại khi nâng Talos) làm engine của volume chết, ext4 trong pod báo I/O error. Vault treo 18 phút tới khi xoá pod bằng tay. Từ 13/11 Longhorn tự xoá pod StatefulSet (Vault) khi volume bị tách bất thường (`blacklistForAutoDeletePodWhenVolumeDetachedUnexpectedly` chỉ còn ReplicaSet, Deployment); đổi lại Vault có thể chậm khoảng 1 phút lúc khởi động lạnh.
- Resume phải chờ instance-manager Longhorn trên cả w1 và w2 (khoảng +5:50) thì Vault, Grafana mới được bật; đây là phần lớn thời gian chờ của hai app này.
