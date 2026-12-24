# Kế hoạch: CSDL có HA (MySQL, SQL Server) và Redis trên cụm talos-kvm

Người thực hiện: Hưng. Lập ngày 08/12/2026. Trạng thái 09/12/2026: **MySQL (B3, B4 một phần, B5 phần dump) chạy trên cụm; Redis Sentinel (B1) đã thử**, hiện đang chạy (24/12: redis 2, sentinel 3). Kết quả ở mục 7.

Việc anh giao (Telegram 08/12 14:17): tìm hiểu hệ quản trị CSDL (SQL Server, MySQL); về vận hành thử dựng một cụm SQL Server HA AlwaysOn hoặc MySQL master-slave; tìm hiểu Redis, dựng Redis Cluster và Sentinel; thử đưa các thành phần đó lên Kubernetes.

Tóm tắt đề xuất:

1. CSDL quan hệ: dựng **MySQL 8.4 LTS primary-replica (master-slave, replication bất đồng bộ theo GTID)** bằng StatefulSet tự viết, image chính thức. SQL Server AlwaysOn chỉ tìm hiểu và chạy thử ngoài cụm (laptop), vì không đủ RAM và trên Kubernetes không có cách dựng AG có failover tự động mà miễn phí.
2. Redis: làm **Sentinel trước** (1 master, 1 replica, 3 sentinel), sau đó **Redis Cluster** 3 master + 3 replica như bài thực hành ngắn rồi gỡ.
3. Dữ liệu trên `local-path-retain` (bản sao do chính MySQL/Redis lo), không dùng Longhorn 2 bản sao cho các DB này; lý do ở mục 3.3.
4. Làm theo bước nhỏ, mỗi lúc chỉ chạy một thành phần lớn, vì RAM của w1, w2 gần hết.

## 1. MySQL master-slave hay SQL Server AlwaysOn

### 1.1 So sánh

| Tiêu chí | MySQL 8.4 primary-replica | SQL Server Always On Availability Group |
|---|---|---|
| Giấy phép | MySQL Community: GPLv2, miễn phí, dùng production được | Bản Developer miễn phí nhưng chỉ cho dev/test (lab hợp lệ); production cần Standard/Enterprise trả phí. Express miễn phí nhưng không có AG |
| Image chạy trên Linux/K8s | `docker.io/library/mysql:8.4` (Oracle Linux, chạy không root được, uid 999) | `mcr.microsoft.com/mssql/server:2022-latest` (Ubuntu, chạy uid 10001). Chỉ amd64, cụm là amd64 nên chạy được |
| RAM tối thiểu | Chạy được với khoảng 300–500 MiB mỗi instance (buffer pool 128 MB, tắt performance_schema) | Microsoft yêu cầu **tối thiểu 2 GB mỗi instance**; AG cần ít nhất 2 instance, thực tế 3 (2 replica + witness hoặc 3 replica) |
| HA có sẵn | Replication bất đồng bộ (master-slave), bán đồng bộ (plugin semisync), Group Replication / InnoDB Cluster | Availability Group. Trên Linux, failover tự động cần cluster manager: Pacemaker (ngoài K8s) hoặc DH2i DxEnterprise |
| Cách lên K8s | (a) StatefulSet tự viết; (b) MySQL Operator for Kubernetes của Oracle (InnoDB Cluster: 3 instance + MySQL Router, failover tự động); (c) Percona Operator for MySQL (Group Replication, hoặc async + Orchestrator); (d) Percona XtraDB Cluster Operator (Galera, 3 node); (e) chart Bitnami `mysql` `architecture: replication` | (a) AG `CLUSTER_TYPE = NONE` tự dựng giữa các pod: chỉ đọc mở rộng (read-scale), **không có failover tự động**; (b) DH2i DxOperator + DxEnterprise: failover tự động trên K8s, là phần mềm thương mại (có bản dùng thử/dev, cần đăng ký khoá) ; operator AG của Microsoft (bản preview SQL Server 2019) đã bị bỏ, không dùng |
| Phù hợp lab này | Có: 2 pod vừa khoảng 1 GiB RAM còn trống | Không: 2 x 2 GB vượt xa RAM trống (mục 3) |
| Học được gì | binlog, GTID, `CHANGE REPLICATION SOURCE TO`, `read_only`/`super_read_only`, độ trễ replica, promote tay, errant transaction, RPO của replication bất đồng bộ | Khái niệm AG, listener, chế độ commit đồng bộ/bất đồng bộ, endpoint mirroring, chứng chỉ giữa replica |

Lưu ý về Bitnami: từ cuối tháng 8/2025 Bitnami chuyển image miễn phí sang kho `bitnamilegacy` (không cập nhật bản vá nữa), bản có cập nhật là Bitnami Secure Images trả phí. Job `image-scan` của cụm sẽ sớm báo CVE với image legacy, nên **không dùng chart Bitnami** cho cả MySQL và Redis. Cần kiểm lại tình trạng này lúc làm (trang Bitnami trên GitHub `bitnami/containers`).

### 1.2 Đề xuất

**MySQL 8.4 LTS, 2 pod, replication bất đồng bộ theo GTID, StatefulSet tự viết** (cùng kiểu `platform/keycloak-db`), lý do:

- Đúng thứ anh gợi ý ("MySQL master-slave") và vừa RAM; SQL Server cần ít nhất 4 GB chỉ cho 2 instance, cụm không có.
- Tự viết thì thấy rõ từng bước replication (anh giao để học vận hành); operator che mất các bước đó và tốn thêm RAM (Router, Orchestrator, 3 instance).
- Failover lúc đầu làm tay (promote replica, đổi nhãn pod cho Service), đo được RTO và RPO thật. Khi đã hiểu, bước sau có thể thử MySQL Operator (InnoDB Cluster) để so sánh failover tự động, nếu lúc đó có thêm RAM.

SQL Server: đọc tài liệu AG trên Linux và chạy thử trên laptop bằng Docker (2 container Developer, AG `CLUSTER_TYPE = NONE`, failover tay) nếu laptop còn khoảng 5 GB RAM rảnh. Không đưa lên cụm. Ghi kết quả vào một mục riêng trong file này.

## 2. Redis: Sentinel và Cluster

### 2.1 Hai kiểu HA

| | Sentinel | Redis Cluster |
|---|---|---|
| Mô hình | 1 master + N replica giữ **toàn bộ** dữ liệu; các tiến trình sentinel (ít nhất 3, số lẻ) theo dõi master, bầu chọn và promote replica khi master chết | Dữ liệu chia theo 16384 hash slot cho nhiều master (sharding); mỗi master có replica; các node tự phát hiện lỗi và promote, không cần sentinel |
| Tối thiểu | 1 master, 1 replica, 3 sentinel | 3 master + 3 replica (6 pod) |
| Client | Hỏi sentinel để biết master hiện tại (client phải hỗ trợ Sentinel) | Client phải hỗ trợ cluster (chuyển hướng `MOVED`/`ASK`); lệnh nhiều key chỉ chạy khi các key cùng slot (hash tag `{...}`) |
| Mở rộng | Chỉ mở rộng đọc (thêm replica); ghi giới hạn ở 1 master | Mở rộng cả ghi lẫn dung lượng bằng thêm master, chuyển slot |
| Dùng khi | Dữ liệu vừa RAM một máy, cần HA | Dữ liệu lớn hơn RAM một máy hoặc cần nhiều ghi |

Giấy phép: Redis 8 dùng 3 giấy phép (có AGPLv3, từ 05/2025), image chính thức `docker.io/library/redis:8.x`; dùng nội bộ trong lab không vướng gì. Valkey (fork BSD của Linux Foundation, tương thích giao thức) là lựa chọn thay thế nếu sau này cần giấy phép BSD; ghi chú để biết, lab dùng Redis.

### 2.2 Cách triển khai trên K8s

- Chart Bitnami `redis` (architecture `replication` + `sentinel.enabled`) và `redis-cluster`: tiện nhưng vướng vấn đề image legacy ở mục 1.1, bỏ.
- Operator OT-Container-Kit `redis-operator` (Apache 2.0): có CRD `Redis`, `RedisReplication`, `RedisSentinel`, `RedisCluster`. Ít YAML nhưng thêm một controller và CRD (bài học cert-manager 16/10: CRD lớn làm Argo CD nặng). Để làm phương án so sánh sau.
- **StatefulSet tự viết, image `redis:8.x` chính thức** (đề xuất): Sentinel gồm StatefulSet `redis` 2 pod + StatefulSet `sentinel` 3 pod; Cluster gồm StatefulSet 6 pod + Job chạy `redis-cli --cluster create ... --cluster-replicas 1` một lần.

Thứ tự: **Sentinel trước** (nhẹ nhất, khoảng 200 MiB, failover tự động thấy ngay trong một buổi), Cluster sau (6 pod, chỉ chạy lúc thực hành rồi gỡ).

Chi tiết cần làm đúng:

- Pod Redis đổi IP khi tạo lại, nên dùng tên DNS ổn định của headless Service: `replica-announce-ip redis-1.redis-headless.redis.svc.cluster.local`, sentinel bật `resolve-hostnames yes`, `announce-hostnames yes`.
- Sentinel tự ghi trạng thái (master hiện tại, các sentinel khác) vào `sentinel.conf`: để file này trên PVC nhỏ 64Mi (hoặc init container dò master hiện tại qua `INFO replication` trước khi chạy), nếu không sau khởi động lạnh sentinel sẽ nhận nhầm master cũ.
- Quorum 2/3; sentinel thứ 3 cần nằm ở miền lỗi thứ ba: đặt lên cp1 (toleration `node-role.kubernetes.io/control-plane`, chỉ khoảng 20 MiB). Không đặt lên w3: tunnel đứt là sentinel trên w3 thấy "master chết" giả.
- Redis đặt `maxmemory 64mb`, `maxmemory-policy allkeys-lru`, AOF `appendfsync everysec` (giảm ghi HDD).
- Redis Cluster: chỉ có 2 worker nên 3 master không chia đủ 3 miền lỗi; mất một worker có thể mất 2/3 master và cụm Redis dừng (cần đa số master còn sống để bầu). Bài thực hành: đặt 3 master lên w1, w2, cp1 (replica lệch node) để thấy vì sao cần 3 miền lỗi; ghi rõ giới hạn này.

## 3. Tài nguyên

### 3.1 Số đo 08/12/2026 14:22–14:25 (lệnh đọc qua host2)

| Node | Vai trò | Allocatable RAM | Memory request | Còn trống theo request | RAM dùng thật (working set) | Đĩa ephemeral còn trống |
|---|---|---|---|---|---|---|
| w1 `talos-hdl-7jo` | worker | 3414 MiB | 2618 MiB (76 %) | **khoảng 800 MiB** | 2593 MiB, còn khả dụng 1304 MiB | 31,4 / 47,8 GiB |
| w2 `talos-iv6-z5m` | worker | 3912 MiB | 2930 MiB (74 %) | **khoảng 980 MiB** | 2285 MiB, còn khả dụng 2110 MiB | 26,5 / 47,8 GiB |
| cp1 `talos-w9b-tsv` | control plane (taint) | 3286 MiB | 1028 MiB (31 %) | khoảng 2,2 GiB | 2517 MiB, còn khả dụng 1380 MiB | 14,1 / 17,8 GiB |
| w3 (GCP) | worker, taint `cloud=gcp` | 7440 MiB | 2684 MiB (36 %) | khoảng 4,7 GiB | 2217 MiB | không đo (không đặt DB ở đây) |

CPU: mỗi node 1950m allocatable, request 25–49 %, dùng thật 9–14 %: CPU không phải giới hạn, RAM và ổ HDD mới là giới hạn.

host2: 15,6 GiB RAM, 3 VM chiếm 12,5 GiB (cp1 4 GiB, w1 4 GiB, w2 4,5 GiB), còn khả dụng khoảng 3,7 GiB; 8 luồng CPU; ổ `/` còn 787 GiB.

Longhorn: mỗi worker một đĩa 20 GiB, đã đặt 4 GiB (3 volume: Grafana 1G, Vault 1G + 2G, mỗi volume 2 bản sao), `storage-minimal-available-percentage` 25 %, over-provisioning 100 %: còn đặt được khoảng 11 GiB mỗi node.

Đo lại ngay trước mỗi bước (giá trị đổi theo pod đang chạy):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl top nodes; for n in talos-hdl-7jo talos-iv6-z5m; do kubectl describe node $n | sed -n "/Allocated resources/,/Events/p" | grep memory; done'
```

### 3.2 Ngân sách RAM dự kiến (request)

| Thành phần | Pod | Request mỗi pod | Tổng | Đặt ở đâu |
|---|---|---|---|---|
| MySQL | 2 (`mysqld` + exporter) | 480 + 32 MiB | khoảng 1 GiB | 1 pod w1, 1 pod w2 (anti-affinity) |
| Redis Sentinel: redis | 2 (redis + exporter) | 64 + 24 MiB | 176 MiB | w1, w2 |
| Redis Sentinel: sentinel | 3 | 24 MiB | 72 MiB | w1, w2, cp1 |
| Redis Cluster (tạm) | 6 | 48 MiB | 288 MiB | w1, w2, cp1 mỗi node 2 |

Hệ quả:

- **Không chạy cùng lúc cả MySQL và Redis trên w1** khi chưa có thêm RAM: MySQL + Redis Sentinel cần khoảng 650 MiB trên w1, chỉ còn khoảng 150 MiB, và lúc mất một worker thì worker còn lại vốn đã không chứa hết app (kien-truc mục 4). Các pod DB **không** gắn PriorityClass `talos-core`/`talos-pinned` (ưu tiên 0), nên lúc thiếu RAM chúng bị đẩy ra trước, không đẩy Keycloak, Vault. Như vậy hợp lý vì chúng đã có bản sao ở node kia.
- Nếu muốn chạy cả hai lâu dài: nâng w1 từ 4 GiB lên 4,5 GiB (bằng w2; w1 từng chạy 4,5 GiB tới 12/11), host2 còn khoảng 3,2 GiB. Đây là thay đổi VM, khởi động lại w1, cần cân nhắc riêng; chưa làm trong kế hoạch này.
- MySQL giảm RAM: `innodb_buffer_pool_size=128M`, `performance_schema=OFF`, `max_connections=50`, `innodb_log_buffer_size=8M`; limit 768 MiB để còn chỗ cho thread và sort buffer. Cảnh báo `ContainerMemoryNearLimit` đã có sẵn trong cụm sẽ báo nếu sát limit.
- Mọi container (kể cả init) phải có `resources.requests.memory`, nếu không policy `require-memory-request` từ chối pod.

### 3.3 Đặt ở node nào, StorageClass nào

- **w1, w2**: chạy dữ liệu. **cp1**: chỉ sentinel thứ 3 và (tạm) 2 pod Redis Cluster, cần toleration. **Không đặt lên w3**: đường tới w3 đi qua wstunnel ở jenkins-1, mất khoảng 1 % gói UDP, w3 tắt ngoài giờ 08:15–17:15 và mất kết nối khi jenkins-1 tắt; replica ở đó sẽ trễ và sentinel ở đó báo giả. Không cần thêm gì để tránh w3, vì pod không có toleration `cloud=gcp` thì không lên w3; ghi rõ trong manifest để người đọc biết.
- **StorageClass `local-path-retain`** cho MySQL và Redis, không dùng `longhorn`. Lý do:
  - MySQL replication và Redis replication đã giữ 2 bản dữ liệu ở 2 node. Đặt thêm trên Longhorn 2 bản sao thì mỗi lần ghi thành 4 lần ghi, cả 4 vào cùng ổ HDD của host2 (nút thắt IO chính của cụm).
  - Volume Longhorn phải thêm vào `WORKLOADS` của `talos-cluster-stop.sh` để được tách sạch lúc tắt cụm; `local-path` không cần.
  - Pod bị ghim vào node theo PV: đúng ý, mỗi node giữ một bản; node chết thì replica ở node kia được promote.
  - Đổi lại: mất hẳn một node thì phải dựng lại replica từ đầu (clone từ primary). Đây chính là bài thực hành.
  - Longhorn vẫn là phương án so sánh: có thể làm một test đo `sysbench` ghi trên `local-path` và `longhorn` cho MySQL 1 instance để có số liệu báo anh.
- Dung lượng PVC: MySQL 2 GiB mỗi pod, Redis 512 MiB mỗi pod, sentinel 64 MiB. Các node còn 26–31 GiB đĩa ephemeral nên dư.

## 4. Đưa vào GitOps

### 4.1 Cấu trúc repo

```
platform/mysql/            StatefulSet, Service, ConfigMap my.cnf, ExternalSecret, ServiceMonitor, PrometheusRule
platform/redis/            StatefulSet redis + sentinel, Service, ConfigMap, ExternalSecret, ServiceMonitor, PrometheusRule
platform/redis-cluster/    chỉ khi thực hành Cluster, gỡ sau
argocd-apps/mysql.yaml     Application -> namespace mysql
argocd-apps/redis.yaml     Application -> namespace redis
```

- Namespace riêng `mysql`, `redis`, tạo bằng `managedNamespaceMetadata` với nhãn PSA `restricted` như app `keycloak`. Image chính thức chạy được không root: MySQL uid 999, Redis uid 999, `seccompProfile: RuntimeDefault`, `capabilities.drop: [ALL]`, `readOnlyRootFilesystem` nếu được (Redis được; MySQL cần thư mục `/var/run/mysqld` ghi được: emptyDir).
- Application: lần đầu sync tay, chạy ổn mới bật `automated` (`prune`, `selfHeal`), giống cách làm với Keycloak. `selfHeal` không cản thử failover vì failover chỉ đổi nhãn trên **pod** (Argo CD quản lý StatefulSet, không quản lý nhãn pod thêm bằng tay).
- Không mở ra ngoài: chỉ ClusterIP, không IngressRoute Traefik. Truy cập để thử bằng `kubectl exec` hoặc `port-forward`.
- Phiên bản image ghim tag cụ thể (ví dụ `mysql:8.4.x`, `redis:8.x.y`), kiểm bản mới nhất và quét Trivy trên laptop trước khi commit, giống quy trình nginx 07/12. Job `image-scan` sẽ tự quét các image mới mỗi sáng.

### 4.2 MySQL: cách dựng replication

- StatefulSet `mysql` 2 pod, `podAntiAffinity` bắt buộc theo hostname. ConfigMap `my.cnf` chung: `gtid_mode=ON`, `enforce_gtid_consistency=ON`, `log_bin`, `binlog_expire_logs_seconds=259200` (3 ngày), `server_id` lấy theo số thứ tự pod (init container ghi `server_id = 100 + ordinal`), pod 1 khởi động với `super_read_only=ON`.
- Init container cho pod replica (ordinal khác 0) khi thư mục dữ liệu trống: clone từ primary bằng plugin `clone` (có sẵn trong MySQL 8.4, không cần xtrabackup), rồi `CHANGE REPLICATION SOURCE TO SOURCE_HOST='mysql-0.mysql-headless', SOURCE_AUTO_POSITION=1, SOURCE_SSL=1 ...; START REPLICA`.
- Service:
  - `mysql-primary`: selector `app=mysql, db-role=primary` (nhãn `db-role` gắn vào pod bằng `kubectl label`, lúc đầu cho `mysql-0`). Ứng dụng ghi vào Service này.
  - `mysql-read`: selector `app=mysql`, đọc từ mọi pod.
  - `mysql-headless`: cho DNS ổn định giữa các pod.
  - Ghi chú giới hạn: pod tạo lại thì mất nhãn `db-role`, Service primary không có endpoint tới khi gắn lại. Bước sau có thể thêm một script nhỏ (hoặc chuyển sang MySQL Operator) để làm việc này tự động.
- Bán đồng bộ (`rpl_semi_sync_source_enabled`) để thử ở bước failover: so RPO giữa bất đồng bộ và bán đồng bộ.

### 4.3 Secret

- Mật khẩu (MySQL root, user replication, user ứng dụng thử, user exporter; Redis `requirepass`/`masterauth`, ACL cho exporter) để ở **Vault** `kv/db/mysql`, `kv/db/redis`, đưa vào pod bằng **ExternalSecret** qua `ClusterSecretStore` Vault đã có, như biến môi trường của demo-app. Không có gì trong Git, đổi giá trị không cần commit.
- Hưng tạo giá trị (CHANGE): `vault kv put kv/db/mysql root=$(openssl rand -base64 24) ...` và thêm policy Vault cho đường dẫn `kv/db/*` nếu store hiện tại chưa đọc được (kiểm policy của role ESO trước).
- Vì sao không SealedSecret như hạ tầng: các mật khẩu này là của ứng dụng, cần xoay vòng; mẫu Vault + ESO đã chạy với demo-app. Lưu ý: mật khẩu MySQL root chỉ áp ở lần khởi tạo, đổi Secret sau đó phải `ALTER USER` (như ghi chú ở `keycloak-db`).
- Khởi động lạnh: Secret đã có trong cụm từ lần trước nên pod DB không phải chờ Vault (+7 phút); chỉ lần tạo đầu tiên cần Vault Ready.

### 4.4 Backup

- Velero `velero-daily` (09:30 T2–T6) đã lấy mọi namespace (`includedNamespaces: ["*"]`) nên tự có object của `mysql`, `redis`. Velero **không** lấy dữ liệu PV (node-agent tắt từ 10/11), nên cần backup logic:
  - MySQL: thêm vào gói backup 16:45 trên host2 một bước `kubectl -n mysql exec mysql-1 -- mysqldump --single-transaction --all-databases --triggers --routines --events --source-data=2` (dump từ **replica** để không tải primary), nén, mã hoá chung gói GPG như dump Keycloak, lỗi thì báo Telegram như các bước khác.
  - Redis: dữ liệu là cache thử nghiệm, chỉ lấy `BGSAVE` rồi chép `dump.rdb` nếu cần; ghi rõ là không backup.
- Diễn tập khôi phục: dựng một pod MySQL tạm trong namespace riêng, nạp dump, so số dòng; ghi thời gian vào `khoi-phuc-tham-hoa.md`.

### 4.5 Giám sát và cảnh báo

- Exporter chạy sidecar: `prom/mysqld-exporter` (user riêng chỉ có quyền `PROCESS, REPLICATION CLIENT, SELECT`), `oliver006/redis_exporter`. ServiceMonitor trong namespace của app; Prometheus của cụm đã bật chọn mọi ServiceMonitor và PrometheusRule (`*SelectorNilUsesHelmValues: false`), không phải sửa values monitoring.
- PrometheusRule (gửi Telegram qua Alertmanager như các rule khác, có ân hạn lúc khởi động lạnh giống `prometheusrule-alertmanager.yaml`):
  - `MySQLDown`: `mysql_up == 0` 5 phút.
  - `MySQLReplicationStopped`: `mysql_slave_status_slave_io_running == 0 or mysql_slave_status_slave_sql_running == 0` 5 phút (tên metric kiểm lại theo bản exporter, bản mới có thể dùng `replica`).
  - `MySQLReplicationLag`: `mysql_slave_status_seconds_behind_master > 60` 10 phút.
  - `MySQLNoPrimary`: Service `mysql-primary` không có endpoint 5 phút (`kube_endpoint_address{namespace="mysql",endpoint="mysql-primary"}`).
  - `RedisDown`: `redis_up == 0` 5 phút; `RedisNoMaster`: không pod nào `redis_instance_info{role="master"}`; `RedisSentinelQuorumLost`: số sentinel thấy được nhỏ hơn 2.
- Dashboard: nhập dashboard cộng đồng của mysqld-exporter và redis_exporter qua sidecar Grafana (ConfigMap), không sửa tay trên UI. MySQL (23/12): tự viết, `platform/mysql/grafana-dashboard.yaml`.

### 4.6 Thử failover

Chung: một pod client trong namespace (ví dụ `mysql-client`) chạy vòng lặp mỗi giây ghi một dòng có thời gian (`INSERT INTO t(ts) VALUES (NOW(3))`) qua Service primary và ghi lỗi ra log. Thời gian gián đoạn = khoảng trống giữa hai lần ghi thành công; mất dữ liệu (RPO) = số dòng client báo thành công nhưng không có trên primary mới. Mỗi test ghi giờ bắt đầu (`date +%T`) và kết quả vào nhật ký.

MySQL:

| Test | Làm gì | Đo |
|---|---|---|
| M1 | Xoá pod replica `mysql-1` | Primary không gián đoạn; replica bắt kịp sau bao lâu |
| M2 | Xoá pod primary `mysql-0` (StatefulSet tạo lại cùng node, cùng PV) | Thời gian ghi gián đoạn (dự kiến 30–90 s trên HDD); nhớ gắn lại nhãn `db-role` |
| M3 | Giả lập mất node primary: `kubectl cordon` node của `mysql-0` rồi xoá pod (PV ghim node nên pod nằm Pending), rồi **promote tay** `mysql-1` (`STOP REPLICA; RESET REPLICA ALL; SET GLOBAL super_read_only=OFF, read_only=OFF`), đổi nhãn `db-role` | RTO (phụ thuộc người làm) và RPO với async; lặp lại với bán đồng bộ |
| M4 | Đưa primary cũ về làm replica (`CHANGE REPLICATION SOURCE TO ... SOURCE_AUTO_POSITION=1`), kiểm errant transaction bằng so `gtid_executed` | Có GTID lạ không, cách xử lý |

Redis Sentinel:

| Test | Làm gì | Đo |
|---|---|---|
| R1 | Xoá pod master | Thời gian tới khi `SENTINEL get-master-addr-by-name` trả master mới (dự kiến 5–15 s với `down-after-milliseconds 5000`); số lệnh ghi lỗi |
| R2 | Pod master cũ lên lại | Có tự thành replica không (kiểm `INFO replication`) |
| R3 | Xoá 2 sentinel cùng lúc | Không đủ quorum thì không failover: xác nhận hành vi |

Redis Cluster: C1 xoá một master, đo thời gian replica được promote (`cluster-node-timeout 5000`), `redis-cli -c` ghi liên tục; C2 xoá 2 master trên cùng node (giả mất node) để thấy cụm Redis báo `CLUSTER DOWN` khi mất đa số.

Không rút điện VM (virsh) trong các test này: đã thử mất worker ngày 06/11 và 10/11 cho Longhorn, rút điện thêm chỉ tăng tải HDD. Nếu cần test mất node thật thì làm riêng, Hưng chạy, có mở Telegram.

## 5. Lịch theo bước nhỏ

Mỗi bước kết thúc bằng: ghi nhật ký, cập nhật `kien-truc.md`/`bao-cao.md` nếu có thay đổi trên cụm, push main.

| Bước | Nội dung | Thời gian | Cách lùi |
|---|---|---|---|
| B0 | Đọc tài liệu MySQL replication, Redis Sentinel/Cluster; chốt tag image, quét Trivy trên laptop; đo lại RAM (mục 3.1) | 1 buổi, chỉ đọc | Không có gì để lùi |
| B1 | **Redis Sentinel**: Vault `kv/db/redis`, ExternalSecret, StatefulSet redis 2 + sentinel 3, sync tay; test R1–R3 | 1 buổi sáng | Xoá Application `redis` (finalizer xoá cả namespace), xoá PV `local-path-retain` còn lại (Retain) và thư mục trên node; `vault kv metadata delete kv/db/redis` |
| B2 | Exporter + ServiceMonitor + PrometheusRule cho Redis; thử alert bằng cách xoá master | 1–2 giờ | Revert commit |
| B3 | Gỡ Redis Sentinel (hoặc giữ nếu đã nâng RAM w1). **MySQL**: Vault `kv/db/mysql`, ExternalSecret, StatefulSet 2 pod, clone + replication, Service, client ghi thử | 1 ngày | Xoá Application `mysql`, xoá PV và thư mục; dữ liệu chỉ là dữ liệu thử |
| B4 | Test M1–M4, thử bán đồng bộ, ghi bảng RTO/RPO | 1 buổi | Nếu hỏng replication: xoá PVC replica, để init container clone lại |
| B5 | Exporter, alert MySQL; thêm bước dump vào gói backup 16:45; diễn tập khôi phục | 1 buổi | Bỏ bước dump khỏi script (bản sao `.bak`), revert commit rule |
| B6 | **Redis Cluster** tạm: 6 pod, Job tạo cluster, test C1–C2, rồi gỡ (21/12: xong C1 trên w3, C2 bỏ vì 1 node, xem 7.12) | 1 buổi | Xoá Application `redis-cluster`, PV |
| B7 | SQL Server AG trên laptop (Docker, 2 container Developer, `CLUSTER_TYPE = NONE`), ghi lại các bước và giới hạn; tìm hiểu DH2i DxOperator ở mức tài liệu | 1 buổi, ngoài cụm | Xoá container |
| B8 | Báo cáo anh: bảng so sánh, số đo failover, đề xuất có giữ lâu dài không (cần nâng RAM w1 hay không) | 1 giờ | – |

Rủi ro chung và cách giảm:

- Thiếu RAM làm pod khác bị đẩy: chỉ chạy một thành phần lớn mỗi lúc; DB không có PriorityClass nên bị đẩy trước; xem `kubectl top nodes` trước và sau mỗi bước.
- Thêm tải HDD lúc khởi động lạnh: MySQL đọc thêm khoảng vài trăm MB khi khởi động. Sau B3 đo lại mốc cold start bằng `coldstart-watch`; nếu Keycloak, Vault chậm hơn rõ thì để MySQL `replicas: 0` khi không thực hành.
- Không đụng các app đang chạy (Keycloak dùng Supabase, Vault, demo-app); DB lab này không phục vụ app nào.

## 6. Bước đầu tiên đề xuất (một buổi sáng)

B1 Redis Sentinel: ít thành phần nhất (khoảng 250 MiB), không cần clone dữ liệu, và có failover tự động để đo ngay. Trình tự trong buổi:

1. Đo lại RAM (mục 3.1), chốt tag `redis:8.x.y`, quét Trivy (khoảng 20 phút).
2. Hưng tạo mật khẩu trong Vault `kv/db/redis` (CHANGE), kiểm ESO đọc được.
3. Commit `platform/redis` + `argocd-apps/redis.yaml` (sync tay), chờ 2 redis + 3 sentinel Ready (khoảng 30 phút kể cả sửa lỗi).
4. Test R1–R3, ghi số đo vào nhật ký (khoảng 1 giờ).

Nếu trong buổi còn thời gian: viết sẵn manifest MySQL (B3) nhưng chưa sync.

## 7. SQL Server Always On AG trên 2 VM ngoài cụm (bổ sung 09/12)

Anh mentor 09/12: dựng thử SQL Server AlwaysOn trên VM trước. Hai VM này là máy Linux thường, **không thuộc cụm Kubernetes**: không chạy Talos, không join cụm, không do Argo CD quản lý; SSH vào được. Failover do SQL Server và Pacemaker lo.

### 7.1 Tài nguyên và giờ chạy

- host2: 16 GB RAM, 8 vCPU, một HDD. Khi cụm chạy chỉ còn khả dụng khoảng 1,4 GiB (đo 09/12 10:01), nên **chỉ chạy 2 VM SQL lúc cụm K8s tắt** (sau `talos-cluster-stop.sh`, trước khi tắt host2) hoặc ngày không bật cụm.
- Mỗi VM: Ubuntu 24.04 server, 2 vCPU, **2,5 GiB RAM** (SQL Server cần tối thiểu 2 GB), đĩa qcow2 25G. Đặt `memory.memorylimitmb = 1536` để chừa RAM cho hệ điều hành và Pacemaker.
- cp2, cp3 đã xoá 09/12 để dọn chỗ. ISO Talos giữ nguyên (cp1 còn dùng).
- Autostart tắt, để host2 khởi động sáng không tranh RAM với cụm.

### 7.2 Mạng

- Mạng libvirt riêng `sql-net`, NAT, dải `10.20.0.0/24`, tách khỏi `talos-net` (10.10.10.x) để không lẫn với node Talos.
- `sql1` 10.20.0.11, `sql2` 10.20.0.12, listener AG 10.20.0.20 (bước 4). Tên máy ghi vào `/etc/hosts` của cả hai.
- Cổng: 1433 (client), 5022 (endpoint mirroring giữa hai replica), 2224/3121/5403-5405 (Pacemaker/Corosync, bước 4).
- Chưa mở đường từ cụm K8s sang `sql-net`; chỉ làm khi có app cần.

### 7.3 Các bước

| Bước | Việc | Kết quả mong đợi | Thời gian |
|---|---|---|---|
| 1 | Tạo `sql-net`, 2 VM bằng `virt-install` + cloud-init (user, khoá SSH, IP tĩnh) | SSH vào `sql1`, `sql2`; ping nhau | 45 phút (HDD chậm) |
| 2 | Cài SQL Server 2022 **Developer** từ repo Microsoft (`mssql-server`, `mssql-tools18`), `mssql-conf setup`, bật `hadr.hadrenabled 1`, restart | `sqlcmd` vào được cả hai, `SERVERPROPERTY('IsHadrEnabled') = 1` | 45 phút |
| 3 | AG kiểu `CLUSTER_TYPE = NONE`: tạo login/certificate trên `sql1`, chép cert sang `sql2`, endpoint 5022 hai bên, tạo DB `labdb` (full recovery, backup đầu), `CREATE AVAILABILITY GROUP ag1` SYNCHRONOUS_COMMIT, `sql2` JOIN, seeding tự động | `sys.dm_hadr_database_replica_states` hai bên `SYNCHRONIZED`; ghi ở `sql1` đọc được ở `sql2` (secondary cho phép đọc) | 60 phút |
| 4 | Failover bằng tay: `ALTER AVAILABILITY GROUP ag1 FORCE_FAILOVER_ALLOW_DATA_LOSS` trên `sql2` (AG `NONE` chỉ có cách này), rồi đưa `sql1` về secondary | `sql2` thành primary, dữ liệu còn đủ; ghi lại các lệnh và thời gian | 30 phút |
| 5 | (ngày sau) Pacemaker: AG `CLUSTER_TYPE = EXTERNAL`, gói `mssql-server-ha`, `pcs` cluster 2 node + **replica thứ ba configuration-only** hoặc quorum device để tránh split-brain, resource AG + IP listener 10.20.0.20 | Tắt `sql1` thì Pacemaker tự đưa `sql2` lên, client nối listener vẫn chạy | 2–3 giờ |

Bước 1–4 đủ để báo "đã dựng AG và thử failover". Bước 5 là phần giống production. Với 2 node, Pacemaker cần trọng tài: Microsoft khuyên 3 replica, trong đó một có thể là configuration-only chạy SQL Server Express (RAM nhỏ hơn); nếu không đủ RAM thì tạm tắt fencing/quorum và ghi rõ đó là lab.

### 7.4 Repo và bảo mật

- Script và ghi chú ở `host2/sqlserver-ag/` (tạo mạng, tạo VM, cài đặt, T-SQL tạo AG), không đặt chung manifest K8s.
- Mật khẩu `sa`, mật khẩu certificate, khoá SSH: chỉ trên host2 (file quyền 600), không vào repo public. Script đọc mật khẩu từ biến môi trường hoặc file.
- Không dùng IP LAN công ty trong docs; dải `10.20.0.0/24` là mạng NAT nội bộ host2.

### 7.5 Gỡ

`virsh destroy` + `virsh undefine sqlN --remove-all-storage` cho từng VM, `virsh net-destroy sql-net` + `net-undefine`. Không đụng `talos-net` và các VM của cụm.

### 7.6 So với MySQL trên K8s (mục 4)

| | MySQL trên K8s | SQL Server AG trên VM |
|---|---|---|
| Sao chép | Binlog GTID, bất đồng bộ | Log giao dịch, đồng bộ hoặc bất đồng bộ |
| Failover | Bằng tay (promote replica) | Bước 4 bằng tay, bước 5 tự động qua Pacemaker |
| Điểm vào cho app | Service K8s trỏ primary | Listener AG (IP ảo) |
| Ai lo hạ tầng | Kubernetes (StatefulSet, PVC) | Mình tự lo VM, mạng, Pacemaker |

### 7.7 Kết quả thực tế 09/12

Chạy sau khi tắt cụm (10:27). Script: `host2/sqlserver-ag/` (README có các lệnh).

| Bước | Giờ | Kết quả thực tế |
|---|---|---|
| 1 | 10:28:00–10:29:35 | Xong. `sql-net` (autostart tắt), `sql1` 10.20.0.11, `sql2` 10.20.0.12, 2 vCPU, 2,5 GiB, autostart tắt; SSH và ping nhau được. Tải ảnh Ubuntu 24.04 mất 57 giây, cả bước dưới 2 phút (ước 45). |
| 2 | 10:30–10:57 | Xong. SQL Server 2022 Developer 16.0.4335.5 + mssql-tools18 trên cả hai, `IsHadrEnabled = 1`, `memorylimitmb 1536`. Hai lỗi, đã sửa trong script (xem dưới). |
| 3 | 10/12 13:22 | Xong, xem 7.8. |
| 4 | 10/12 13:34–14:51 | Xong, kể cả primary chết và split-brain, xem 7.8. |
| 5 | 16/12 13:55–15:16 | Xong: failover tự động 32,1 s, primary cũ tự về secondary; xem 7.10. |

Lỗi gặp ở bước 2:

- Microsoft chưa có repo SQL Server 2022 cho Ubuntu 24.04, script dùng repo 22.04. Bản đó cần `liblber-2.5.so.0`, noble chỉ có 2.6, nên `sqlservr` không chạy. Sửa: lấy riêng gói `libldap-2.5-0` từ `jammy-updates` (ghim priority, gói khác vẫn của noble).
- Lần dừng dịch vụ đầu tiên sau setup bị treo ở `deactivating` (unit đặt `TimeoutStopSec` 30 phút), gặp trên cả hai máy. Sửa: chờ tối đa 90 giây rồi `systemctl kill --signal=SIGKILL` (lệnh này báo lỗi "auxiliary processes" nhưng vẫn giết được tiến trình), rồi start.
- Nếu dựng lại từ đầu nên dùng Ubuntu 22.04 (bản Microsoft hỗ trợ chính thức) để tránh cả hai lỗi.

Trạng thái cuối ngày: 2 VM tắt bằng `virsh shutdown`, không xoá; mật khẩu ở `~/sqlserver-ag/secrets.env` (600) trên host2. Buổi sau: tắt cụm, `virsh start sql1 sql2`, chạy bước 3 rồi 4 (khoảng 20 phút).

### 7.8 Kết quả 10/12: bước 3 và 4

Chạy sau khi cụm tắt (10:47), VM bật 13:09. Script sửa trong ngày (commit 7e9b37e, 19490c4, e602144, be2bfb0 và commit ghi tài liệu này).

| Việc | Giờ | Kết quả |
|---|---|---|
| Bật `sql-net`, sql1, sql2 | 13:09:16–13:10:44 | `mssql-server` active, `IsHadrEnabled = 1` hai bên |
| Bước 3 `./03-ag.sh` | 13:22:15–13:22:55 (40 s) | certificate, endpoint 5022, `labdb`, `ag1` (NONE, SYNCHRONOUS_COMMIT, seeding tự động); hai bên `SYNCHRONIZED` sau khoảng 7 s; ghi ở sql1 đọc được ở sql2 |
| Failover có kế hoạch sql1 sang sql2 | 13:34:59 | đổi vai 2,5 s; ghi lại được sau khoảng 6–7 s (theo errorlog); dữ liệu đủ |
| Failover có kế hoạch sql2 sang sql1 | 14:20:20 | đổi vai 4,0 s; ghi lại được sau 9,4 s (script đo); dữ liệu đủ |
| sql1 chết (`virsh destroy`, đang là primary) | 14:25:22 | `./04-failover.sh sql2 --down`: đổi vai 0,9 s, ghi lại được sau 1,6 s; không mất dòng (sql1 vừa đồng bộ) |
| sql1 bật lại | 14:26:19 | **split-brain**: sql1 tự lên PRIMARY_NORMAL, hai máy cùng PRIMARY, không thấy nhau |
| Rejoin sql1 | 14:50:14–14:51:06 | OFFLINE sql1 (về RESOLVING), `SET ROLE = SECONDARY` lần đầu lỗi 41104, chạy lại sau 40 s thì được; resume; hai bên `SYNCHRONIZED`, 5 dòng hai bên |

Lỗi và bài học:

- Failover có kế hoạch với `CLUSTER_TYPE = NONE`: phải `ALTER AVAILABILITY GROUP ag1 OFFLINE` ở primary cũ, rồi `FORCE_FAILOVER_ALLOW_DATA_LOSS` ở máy mới, rồi mới `SET (ROLE = SECONDARY)` và `SET HADR RESUME` ở máy cũ. Hạ vai trước khi force báo Msg 41104 (script ban đầu sai thứ tự).
- Với `REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 1`, ngay sau đổi vai ghi bị chặn (Msg 988) khoảng 1 s cho tới khi máy cũ đồng bộ lại. Script chờ `SYNCHRONIZED` trước khi ghi. Khi primary cũ chết, script đặt lại về 0, nếu không mọi lệnh ghi bị chặn.
- AG kiểu NONE không có trọng tài: máy chết bật lại vẫn giữ vai PRIMARY, gây split-brain cho tới khi người vận hành hạ vai bằng tay. App nối thẳng vào sql1 lúc đó có thể ghi vào bản sai. Đây là lý do chính để làm bước 5 (Pacemaker, `CLUSTER_TYPE = EXTERNAL`).
- `last_id` nhảy 2 lên 1002 rồi 2002 sau mỗi lần đổi vai: IDENTITY cache 1000 giá trị bị bỏ, không mất dòng. App cần id liên tục thì tắt `IDENTITY_CACHE` hoặc dùng sequence.
- Đặt `TimeoutStopSec=90` cho `mssql-server` trong VM để `virsh shutdown` không treo (lỗi dừng của 09/12).

Còn lại (bước 5, ngày khác): Pacemaker + `mssql-server-ha`, AG `CLUSTER_TYPE = EXTERNAL`, listener 10.20.0.20, trọng tài thứ ba.

Ước tính RAM cho trọng tài:

| Cách | RAM thêm | Ghi chú |
|---|---|---|
| VM `sql3` replica configuration-only (SQL Server Express) | 2 GiB VM, `memorylimitmb` 1024 | Microsoft khuyên dùng cho AG 2 replica đồng bộ; tổng 3 VM khoảng 7 GiB |
| Quorum device `corosync-qnetd` chạy trên host2 | dưới 100 MiB, không cần VM | chỉ giải quorum Pacemaker, AG vẫn 2 replica |

Khi cụm tắt host2 còn khả dụng khoảng 14,6 GiB (đo 10/12 10:48), nên cả hai cách đều vừa; khi cụm chạy thì không chạy được VM SQL nào (mục 7.1).

### 7.9 Bước 5: Pacemaker, thiết kế 16/12

Viết sáng 16/12 khi cụm còn chạy (không bật VM); chạy chiều sau khi cụm tắt.

| Việc | Chọn | Lý do |
|---|---|---|
| Trọng tài | VM `sql3` 10.20.0.13, SQL Server 2022 **Express**, replica `CONFIGURATION_ONLY`, 2 vCPU, 2304 MiB, `memorylimitmb` 1024 | Microsoft khuyên cho AG 2 replica đồng bộ. Giữ bản cấu hình AG (sequence number) nên replica chết bật lại không tự nhận PRIMARY; đồng thời là node Pacemaker thứ ba cho quorum. Không chọn 2048 MiB vì SQL Server từ chối chạy dưới khoảng 2000 MB, VM 2048 MiB báo thiếu |
| RAM | 2560 + 2560 + 2304 = 7424 MiB | Cụm tắt còn khoảng 14,6 GiB; cụm chạy thì không bật (7.1) |
| AG | Xoá `ag1` (NONE), tạo lại `CLUSTER_TYPE = EXTERNAL`, `FAILOVER_MODE = EXTERNAL`, sql1 + sql2 `SYNCHRONOUS_COMMIT`, sql3 `CONFIGURATION_ONLY` | Kiểu cluster không đổi được bằng ALTER. `labdb` giữ nguyên ở primary hiện tại; bản RESTORING ở secondary bị xoá để seeding tự động làm lại |
| Cluster | Pacemaker + Corosync + pcs trên 3 node, tên `sqlag`, bật tự chạy khi VM khởi động | Primary cũ bật lại tự vào cluster, agent đưa về SECONDARY |
| Resource | `ag_cluster` (`ocf:mssql:ag`, gói `mssql-server-ha`) promotable, `failure-timeout=60s`; `virtualip` (`ocf:heartbeat:IPaddr2` 10.20.0.20/24) colocation với vai Promoted, order promote rồi start | Listener là IP ảo đi theo primary; AG kiểu EXTERNAL không có listener do SQL Server quản |
| Đăng nhập cho agent | Login `pacemakerLogin` (VIEW SERVER STATE; ALTER, CONTROL, VIEW DEFINITION trên `ag1`), mật khẩu trong `/var/opt/mssql/secrets/passwd` (root, 400) trên mỗi VM và `secrets.env` trên host2 | Không vào repo |
| Fencing | `stonith-enabled=false` | Xem dưới |

Fencing: lab không có STONITH thật. `fence_virsh` cần VM SSH vào host2 với quyền chạy `virsh`; `fence_xvm` cần thêm `fence_virtd` trên host2 nghe trên `virbr-sql`. Cả hai cho VM SQL quyền tắt mọi VM trên host2, kể cả `cp1`, `w1`, `w2` của cụm, và thêm một dịch vụ trên host2 (một HDD, không được restart libvirtd). Hôm nay chọn tắt STONITH.

Rủi ro khi tắt STONITH, chấp nhận vì là lab:

- Node bị treo (không phải tắt hẳn) mà vẫn giữ IP 10.20.0.20: Pacemaker coi là đã chết và bật IP ở node mới, có thể trùng IP trong lúc ngắn. Node mất quorum (một mình với 2 node kia) sẽ tự dừng resource (`no-quorum-policy=stop` mặc định), nên chỉ xảy ra khi node treo hẳn.
- Ghi dữ liệu sai chỗ được chặn ở tầng AG: primary mới chỉ được đưa lên khi đủ đa số replica giữ sequence number mới nhất (sql3 là một phiếu), primary cũ quay lại ở RESOLVING tới khi agent hạ thành SECONDARY. Khác bước 4 (NONE) là không còn split-brain do máy chết bật lại.
- Microsoft không hỗ trợ cấu hình production không có fencing. Nếu làm thật: `fence_xvm` với khoá riêng và host riêng cho VM SQL, hoặc fencing qua IPMI của máy vật lý.

Thứ tự chạy (trên host2, cụm đã tắt, trong `~/sqlserver-ag-scripts`):

| Lệnh | Việc | Ước tính |
|---|---|---|
| thêm `PACEMAKER_PASSWORD`, `HACLUSTER_PASSWORD` vào `~/sqlserver-ag/secrets.env` | mật khẩu mới, file vẫn 600 | 2 phút |
| `virsh net-start sql-net; virsh start sql1; virsh start sql2` | bật lab cũ | 2 phút |
| `./01-net-vm.sh sql3` | tạo VM sql3 | 3 phút |
| `./02-install-sql.sh sql3` | SQL Server Express, HADR, `memorylimitmb` 1024 | 15–25 phút (HDD) |
| `./06-ag-external.sh` | cert + endpoint sql3, login agent, xoá và tạo lại `ag1` EXTERNAL, chờ SYNCHRONIZED | 5 phút |
| `./07-pacemaker.sh` | cài gói 3 node, `pcs cluster setup`, resource, constraint | 15–20 phút |
| `./08-auto-failover-test.sh` | `virsh destroy` primary, đo listener gián đoạn, bật lại máy cũ, kiểm nó về SECONDARY | 5 phút |
| `./stop.sh` | `pcs cluster stop --all` rồi tắt 3 VM | 2 phút |

`08` đo trên đồng hồ của sql3: vòng lặp ghi qua 10.20.0.20 mỗi 0,5 s, lấy khoảng từ lần ghi cuối vào primary cũ tới lần ghi đầu vào primary mới. `04-failover.sh` chỉ dùng cho AG kiểu NONE; với EXTERNAL failover có kế hoạch dùng `pcs resource move ag_cluster-clone sql2 --promoted`.

Điểm chưa chắc, kiểm khi chạy: SQL Express có nhận endpoint `ROLE = ALL` không (script tự lùi về `WITNESS`); `mssql-server-ha` bản repo 22.04 cài được trên Ubuntu 24.04 cùng Pacemaker của noble không; `pcs host auth` đọc mật khẩu từ stdin không (lùi về `-p`, mật khẩu thoáng qua trong `ps` của sql1).

### 7.10 Kết quả 16/12: bước 5

Cụm tắt 13:37, VM bật 13:55.

| Việc | Giờ | Kết quả |
|---|---|---|
| Tạo sql3 (`01-net-vm.sh sql3`, `02-install-sql.sh sql3`) | 13:57–14:05 | Express 16.0.4335.5, `hadr = 1`; lần dừng dịch vụ đầu vẫn treo, script tự SIGKILL |
| 5a `06-ag-external.sh` | 14:24:17–14:25:14 | Primary lúc đó là sql2 (từ 10/12). `ag1` xoá và tạo lại kiểu `external`, sql1/sql2 `SYNCHRONOUS_COMMIT` + `FAILOVER_MODE EXTERNAL`, sql3 `CONFIGURATION_ONLY`, `REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 0`. sql1 SYNCHRONIZED sau khoảng 2 s; 6 dòng đọc được hai bên |
| 5b `07-pacemaker.sh` | 15:03:16–15:10:52 | Cài gói khoảng 2 phút mỗi node; `pcs cluster setup` + resource khoảng 1 phút. `Promoted: [ sql2 ]`, `Unpromoted: [ sql1 sql3 ]`, `virtualip` Started sql2, host2 ping 10.20.0.20 được, ghi/đọc qua AG đạt |
| 5c `08-auto-failover-test.sh 60` | 15:13:31–15:15:43 | `virsh destroy sql2` (primary) 15:13:46. Client ghi qua 10.20.0.20 mỗi 0,5 s từ sql3: lần ghi cuối vào sql2 rồi 12 lần lỗi kết nối, lần ghi đầu vào sql1 sau **32,1 s** (Pacemaker tự promote sql1, IP ảo chuyển theo). Bật lại sql2 15:14:31: tự vào cluster, về **SECONDARY SYNCHRONIZED sau 66 s**, không split-brain (khác 10/12). Dữ liệu đủ: 53 dòng hai bên. 15:16:03 tắt 3 VM và `sql-net` |

So với bước 4: failover tay mất 0,9–4 s nhưng cần người chạy lệnh và có split-brain khi máy chết bật lại; Pacemaker mất 32 s nhưng không cần người, máy cũ tự hạ vai. Phần lớn 32 s là thời gian Corosync/Pacemaker kết luận node mất (token timeout, bầu lại DC) và agent kiểm sequence number trước khi promote; mỗi lần thử lỗi tốn 2,6 s (login timeout 2 s) nên sai số khoảng 2,6 s. Việc sau: xem log Pacemaker trên sql1 để tách thời gian từng phần, thử giảm `token` của Corosync.

Khác thiết kế 7.9:

- SQL Express từ chối `ROLE = ALL` ("not supported on this edition"); endpoint sql3 là `ROLE = WITNESS`, vẫn đủ cho replica configuration-only.
- `mssql-server-ha` (repo 22.04) phụ thuộc gói `resource-agents`, Ubuntu 24.04 đã tách thành `resource-agents-base`/`-extra` và bỏ tên cũ. Script tạo gói rỗng `resource-agents` (1:4.13.0-0lab1) phụ thuộc `resource-agents-base`. Agent `ocf:mssql:ag` chạy được với Pacemaker 2.1.6 của noble.
- `pcs host auth` đọc mật khẩu từ stdin được, không cần `-p`.
- pcs báo cảnh báo cú pháp `promotable notify=true` sắp đổi (cần `meta` sau `promotable`); chưa ảnh hưởng.

Lỗi script trong ngày (đã sửa): `virsh ... | grep -q` dưới `pipefail` báo sai; `scp` từ Windows làm file mới mất quyền chạy (chạy `chmod +x *.sh` sau khi chép); `cluster_type_desc` trả chữ thường; `apt-cache show` trả 0 cho gói không có phiên bản.

### 7.11 SQL Server 1 instance trên K8s qua Argo CD (17/12)

Không HA, chỉ để cho thấy SQL Server chạy được trên Kubernetes của lab (AG có failover tự động trên K8s cần phần mềm thương mại, mục 3). Manifest `platform/mssql`, Application `argocd-apps/mssql.yaml` (không tự sync).

- Đặt cố định w3 (request 2 GiB, từ 22/12 là 1 GiB; limit 2,5 GiB, `MSSQL_MEMORY_LIMIT_MB=1792`); w1, w2 không đủ RAM. PVC 4Gi `local-path-retain` trên đĩa w3 (Longhorn không chạy trên w3). Mật khẩu `sa` ở Vault `kv/mssql/mssql`, ExternalSecret `mssql-auth`, repo không chứa mật khẩu. Service ClusterIP `mssql.mssql:1433`, không mở ra ngoài.
- 09:10 tạo mật khẩu Vault; 09:11 root app tạo Application (khoảng 1 phút sau push), Hưng sync tay 09:11:28. w3 tải image 626 MB nén trong 42 s, pod Running và Ready khoảng 90 s sau sync; Argo CD Synced/Healthy.
- 09:13 sqlcmd: `SQL Server 2022 (RTM-CU27) 16.0.4295.3`, tạo `labdb`, bảng `t`, ghi 1 dòng qua Service `mssql.mssql.svc,1433` đạt.
- RAM: pod dùng 579 MiB lúc rỗng. `node:memory_requests:ratio` 09:13: w3 0,68 (đã gồm 2 GiB của mssql), w1 0,70, w2 0,97 (pod ưu tiên w3 chưa được descheduler dời về, không liên quan mssql).
- 13:26 thử xoá pod `mssql-0` (xoá êm, ân hạn 60 s): pod cũ tắt hết 62 s, pod mới tạo 13:27:47 trên w3 với cùng PVC, container chạy sau 2 s, `labdb` lên 13:28:09 (roll forward 94 giao dịch, 0 rollback), Ready 13:28:19 (readinessProbe chu kỳ 20 s). Tổng 94 s, thời gian khởi động thật khoảng 30 s. `SELECT COUNT(*) FROM labdb.dbo.t` = 1, dữ liệu còn nguyên.
- 14:19 kết nối từ laptop bằng SSMS 20.2.1 qua đường ống tạm, không mở Service ra ngoài: `ssh -t -L 14331:127.0.0.1:14331 kvm-host2 'kubectl -n mssql port-forward pod/mssql-0 14331:1433 --address 127.0.0.1'`, SSMS Server name `tcp:127.0.0.1,14331`, login `sa`, Trust server certificate. Ghi `localhost,14331` thì SSMS hết giờ (đường ống vẫn trả lời TDS sau 151 ms), ghi rõ `tcp:127.0.0.1` thì vào được. 14:21 từ SSMS đọc dòng id 1 (ts 02:13:23 UTC, tức 09:13 VN, còn qua lần tạo lại pod), INSERT thêm một dòng, `COUNT(*)` = 2. Không có `-t` thì đóng cửa sổ xong `kubectl port-forward` vẫn sót trên host2 giữ cổng.
- Hạn chế: w3 tắt ngoài giờ thì pod kẹt tới khi w3 lên; mất VM w3 là mất dữ liệu (chỉ dữ liệu thử). Image Ubuntu có thể làm image-scan báo CVE.

### 7.12 Redis Cluster 3 master + 3 replica trên K8s (B6, 21/12)

**Quy mô và chỗ đặt.** Giữ 3 master + 3 replica: không có replica thì giết master chỉ làm mất 1/3 slot, không có failover để đo. Request RAM 08:55: w1 0,886, w2 0,808, w3 0,657, nên dồn cả 6 pod lên w3 (`nodeSelector` + toleration `cloud=gcp`, PVC `local-path-retain`), thêm 288 MiB, w3 lên khoảng 0,70. Giới hạn: một node là một miền lỗi, chỉ thử được mất pod hoặc master treo, không thử mất node (C2 bỏ). Application Argo CD `redis-cluster` sync tay (host2 không có `argocd` CLI, sync trên UI).

**Sửa khi dựng.**
- Redis 8.12.2 không khởi động (`FATAL CONFIG FILE ERROR`) nếu cluster bus 16379 không có TLS: thêm `cluster-bus-port-protected-mode no` (lab; production dùng `tls-cluster yes`).
- Đổi ConfigMap phải xoá pod hoặc `rollout restart` vì init container mới chép lại redis.conf.

**Kết quả** (`redis-cli --cluster create ... --cluster-replicas 1`: master pod 0, 1, 2; replica 4, 5, 3; `cluster_state:ok`, 16384 slot). Ghi key `c` (slot 7365, master redis-cluster-1) mỗi 0,5 s bằng `redis-cli -c`:

| Thử | Cách | Gián đoạn ghi | Failover |
|---|---|---|---|
| C1a xoá pod master | `kubectl delete pod redis-cluster-1` | khoảng 7 s (02:18:16–02:18:23 UTC: DNS không phân giải, refused, `CLUSTERDOWN`) | **Không**: pod tạo lại cùng PVC (`nodes.conf`) trong khoảng 5 s, trước khi hết `cluster-node-timeout` 5 s và bầu chọn, vẫn là master |
| C1b đóng băng tiến trình | `kubectl debug --target=redis` + `kill -STOP` | 0 | Không tác dụng: redis-server là PID 1, kernel bỏ qua SIGSTOP gửi tới init từ cùng pid namespace |
| C1c master treo | `enable-debug-command local`, `redis-cli debug sleep 25` trên redis-cluster-1 | khoảng **9 s** (OK cuối 03:18:19, lỗi timeout rồi `CLUSTERDOWN`, OK lại 03:18:28) | **Có**: redis-cluster-5 lên master, redis-cluster-1 tỉnh lại thành replica |

`rollout restart` lần lượt 6 pod (đổi IP hết): cụm tự nhập lại, `cluster_state:ok`, vai trò giữ nguyên (nhờ `cluster-announce-ip` và `nodes.conf` trên PVC).

**Nhận xét.** Trên K8s, mất pod kiểu êm được xử lý bằng tạo lại pod (khoảng 7 s), nhanh hơn ngưỡng failover; failover của Redis Cluster dùng cho master treo hoặc mất node (khoảng 9 s, gần Sentinel 7 s). Khác Sentinel: dữ liệu chia 3 phần theo slot, client phải hiểu `MOVED` (`-c`), key nhiều phần phải chung hash tag (`{user1}:x`).

## 7. Kết quả 09/12/2026

| Mục | Kết quả |
|---|---|
| MySQL triển khai | `platform/mysql`, 2 pod `mysql:8.4.13-oraclelinux9`, request 320Mi, từ 22/12 là 256Mi (thật 153–194 MiB, p95 7 ngày 211 MiB). Vault `kv/mysql/mysql` (quy ước `kv/<ns>/<app>`, không phải `kv/db/mysql`). Replication dựng tay bằng `replicate.sh`, không dùng clone plugin |
| M3 promote tay | Gián đoạn ghi 15,3 s (13 s chờ mysqld tắt, `promote.sh` 1,3 s), RPO 0 khi primary tắt sạch |
| M4 primary cũ về replica | Đạt, không lỗi errant GTID dù replica có 5 GTID riêng từ entrypoint |
| M1 xoá pod replica (23/12, `drill-restart.sh replica`) | Ghi không gián đoạn: 45 ok, 0 lỗi, RPO 0. mysql-1 Ready và bắt kịp sau 28 s |
| M2 xoá pod primary (23/12, `drill-restart.sh primary`) | Ghi gián đoạn 39,7 s, 38 lần lỗi, RPO 0, không GTID errant: tắt sạch 14 s, tạo lại và khởi động 22 s (Ready sau 36 s), watchdog gắn nhãn sau đó khoảng 3 s. Lần này may vì trùng nhịp 09:30 của watchdog (mỗi 3 phút); xấu nhất ước khoảng 3 phút 45 giây. Sau khi có service `talos-watchdog-mysql` (15 giây), đo lại 09:35: 37,7 s, nhãn về trước cả lúc pod Ready; xấu nhất ước dưới 1 phút |
| M3b primary chết đột ngột (10/12, `drill-crash.sh`) | Gián đoạn ghi khoảng 9,2 s, RPO 0; force delete chưa phải crash thật |
| Bán đồng bộ | Chưa làm |
| Backup | `host2/bin/mysql-lab-backup.sh` 16:45 từ replica, vào gói offsite. Diễn tập khôi phục vào pod trống đạt 10/12 (`restore-drill.sh`); khôi phục đè lên primary đang có dữ liệu: `khoi-phuc-mysql.md`, `restore-primary.sh` (diễn tập trên cụm 24/12, PASS) |
| Redis Sentinel R1–R3 | R1 khoảng 7 s không mất ghi; R2 master cũ tự làm replica; R3 thiếu quorum không failover. 24/12: đang chạy đủ |
| Exporter, alert MySQL | 23/12: `platform/mysql/exporter.yaml`, `prometheusrule.yaml` (đã chạy; thử `MySQLReplicaStopped` tới Telegram đạt) |

Khác kế hoạch và việc sau:

- `super_read_only` không đặt trong my.cnf (chặn entrypoint lần khởi tạo đầu); replica bật bằng `SET PERSIST`, giữ qua khởi động lại.
- Nhãn `db-role` mất khi pod tạo lại (đã thấy lúc scale 0 rồi 2): sau khởi động lạnh Service `mysql-primary` không có endpoint tới khi gắn tay. 23/12: `mysql_label` trong watchdog host2 tự gắn lại, alert `MySQLNoPrimary` báo khi quá 5 phút.
- cp1 không có volume local-path (`/var/mnt` chỉ đọc): sentinel trên cp1 dùng emptyDir. Muốn sentinel giữ trạng thái phải thêm user volume cho cp1 trong machine config Talos. Hiện phải gỡ hoặc scale 0 Redis trước khi tắt cụm.
- Image `mysql:8.4.13-oraclelinux9` có 2 CVE critical (image-scan 09/12): quét `8.4.13.1` trên laptop rồi đổi tag; lần sau quét Trivy trước khi commit như mục 4.1.
- RAM: MySQL và Redis cùng lúc làm w1 còn khoảng 356 MiB request; hôm nay chạy luân phiên.
