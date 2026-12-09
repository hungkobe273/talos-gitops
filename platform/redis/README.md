# Redis Sentinel (1 master, 1 replica, 3 sentinel)

Trạng thái 09/12/2026: **manifest đã viết, chưa apply**. Thư mục chưa có Application Argo CD
(không có `argocd-apps/redis.yaml`), nên push không tự triển khai. Kế hoạch: `docs/ke-hoach-db-ha.md` mục 2, bước B1.

Đã kiểm: `kubectl kustomize` + `kubeconform -strict` (schema K8s 1.34 + CRD ExternalSecret, ServiceMonitor,
PrometheusRule từ datreeio/CRDs-catalog): 12/12 hợp lệ. Chưa chạy thử image trên laptop (Docker Desktop tắt).

## Thành phần

| Đối tượng | Số pod | Request / limit RAM | Đặt ở | PVC (`local-path-retain`) |
|---|---|---|---|---|
| StatefulSet `redis` (`redis:8.12.2-alpine`) | 2 | redis 64 / 160 MiB + exporter 16 / 48 MiB (init 16 MiB) | w1, w2 (anti-affinity bắt buộc) | 512Mi mỗi pod |
| StatefulSet `sentinel` | 3 | sentinel 24 / 64 MiB + exporter 16 / 48 MiB (init 16 MiB) | w1, w2, cp1 (toleration control-plane) | 64Mi mỗi pod (`sentinel.conf`) |

Cả redis và sentinel khởi động song song (`Parallel`).

**RAM ước tính (request): 2 x 80 + 3 x 40 = 280 MiB** (w1 khoảng 120 MiB, w2 khoảng 120 MiB, cp1 40 MiB).
Exporter `oliver006/redis_exporter:v1.99.0` chạy sidecar trong cả redis và sentinel (bước B2). Không PriorityClass: thiếu RAM thì các pod này bị đẩy trước Keycloak, Vault.

- Mật khẩu: ExternalSecret `redis-auth` đọc Vault `kv/redis/redis` key `password` (một mật khẩu cho
  `requirepass`, `masterauth`, `sentinel auth-pass`, `sentinel sentinel-pass`).
- Tên ổn định: `redis-N.redis-headless.redis.svc.cluster.local`; sentinel `resolve-hostnames yes`,
  `announce-hostnames yes`; replica báo tên DNS (`replica-announce-ip`).
- Init container của redis hỏi các sentinel master hiện tại; không ai trả lời (lần đầu) thì `redis-0`
  làm master. Nhờ vậy master cũ lên lại sẽ tự làm replica.
- `sentinel.conf` trên PVC: sentinel tự ghi master hiện tại, khởi động lạnh không nhận nhầm master cũ.
- `down-after-milliseconds 5000`, quorum 2, `failover-timeout 60000`.
- Redis: `maxmemory 64mb allkeys-lru`, AOF `everysec` + RDB, root filesystem chỉ đọc, uid 999.

## Giám sát và cảnh báo (B2)

- `monitoring.yaml`: Service `redis-metrics`, `sentinel-metrics` (cổng 9121) + ServiceMonitor `redis` (30 s).
- `prometheusrule.yaml` (Telegram qua Alertmanager, ân hạn 20 phút sau khi cp1 boot):

| Alert | Điều kiện | Mức |
|---|---|---|
| `RedisDown` | `redis_up == 0` hoặc target exporter `up == 0`, 5 phút | warning |
| `RedisPodsNotReady` | StatefulSet thiếu pod Ready 10 phút (Pending vì RAM, bị đẩy) | warning |
| `RedisNoMaster` | không pod nào `role=master`, 2 phút | critical |
| `RedisMultipleMasters` | hơn 1 master, 2 phút (split brain) | critical |
| `RedisReplicaDisconnected` | master không có replica nào nối, 10 phút | warning |
| `RedisSentinelQuorumLost` | dưới 2 sentinel trả lời (`redis_up` của exporter sentinel), 5 phút | warning |

Đã kiểm 09/12: `promtool check rules` (trong pod Prometheus của cụm, đọc từ stdin): 6 rule hợp lệ (sau bản rà 09/12).
Thử sau khi apply: R1 (xoá master) không được làm bắn `RedisNoMaster` vì failover nhanh hơn 2 phút;
`kubectl -n redis scale sts sentinel --replicas=1` thì sau khoảng 5 phút `RedisSentinelQuorumLost` báo Telegram, scale lại 3.
Xem metric: Prometheus `redis_instance_info{namespace="redis"}`, `redis_sentinel_master_ok_sentinels`.
Dashboard Grafana `Redis Sentinel (lab)` (uid `redis-sentinel-lab`, file `grafana-dashboard.yaml`): dashboard 763 của
redis_exporter + hàng "Replication và Sentinel". Lúc thử R1 mở panel "Vai trò từng pod" để thấy master chuyển pod.

## Đưa vào Argo CD (thay cho `kubectl apply -k`)

`argocd-application.yaml` là Application `redis` viết sẵn, **chưa đăng ký** (ngoài `argocd-apps/`, không có trong
kustomization). Khi đến lượt Redis: tạo mật khẩu Vault (bước 1 dưới), rồi
`git mv platform/redis/argocd-application.yaml argocd-apps/redis.yaml`, commit, push; root app tạo Application `redis`
không tự sync, Hưng sync tay. Gỡ: xoá `argocd-apps/redis.yaml` rồi xoá namespace và PV như mục Gỡ
(Application không có finalizer, giống mysql, nên xoá Application không xoá tài nguyên).
Nếu đi đường Argo CD thì bỏ qua bước 2 (`kubectl apply -k`) dưới đây.

## Apply (Hưng chạy, CHANGE; chỉ khi session MySQL không chạy gì lớn)

Đo RAM trước:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl top nodes; for n in talos-hdl-7jo talos-iv6-z5m; do kubectl describe node $n | sed -n "/Allocated resources/,/Events/p" | grep memory; done'
```

1. Tạo mật khẩu trong Vault (không in ra), cùng cách với MySQL:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; cd ~/talos-gitops && git pull -q --rebase && sh platform/vault/run-configure.sh redis-secrets.sh'
```

   (Đường dẫn repo trên host2 theo lần chạy `mysql-secrets.sh`; policy `eso-read` đọc được `kv/data/*`.)

2. Chép thư mục lên host2 rồi apply:

```bash
scp -r platform/redis kvm-host2:/tmp/redis-manifests
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl apply -k /tmp/redis-manifests && kubectl -n redis get externalsecret,secret'
```

3. Chờ Ready (sentinel chạy song song, redis lần lượt redis-0 rồi redis-1):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis get pods -o wide; kubectl -n redis get pvc'
```

4. Kiểm vai trò:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; for p in redis-0 redis-1; do echo == $p; kubectl -n redis exec $p -c redis -- redis-cli --no-auth-warning info replication | grep -E "^role|connected_slaves|master_host|master_link_status"; done; kubectl -n redis exec sentinel-0 -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster; kubectl -n redis exec sentinel-0 -- redis-cli -p 26379 sentinel ckquorum mymaster'
```

Mong đợi: redis-0 `role:master`, `connected_slaves:1`; redis-1 `master_link_status:up`; `ckquorum` trả `OK 3 usable Sentinels`.

(`REDISCLI_AUTH` có sẵn trong container nên `redis-cli` không cần `-a`, mật khẩu không hiện trên dòng lệnh.)

## Thử failover

R1, xoá master. Mở 2 lệnh: một vòng ghi để đo gián đoạn, một lệnh xoá.

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis exec sentinel-0 -- sh -c "for i in \$(seq 1 60); do M=\$(redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1); R=\$(redis-cli -h \$M set k\$i \$(date +%T) 2>&1); echo \$(date +%T) \$M \$R; sleep 1; done"'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis delete pod redis-0 --wait=false'
```

Đo: thời gian từ lúc xoá tới khi vòng ghi trả `OK` với master `redis-1...` (dự kiến 5–15 s).
Log sentinel có `+sdown`, `+odown`, `+switch-master`:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis logs sentinel-0 --since=5m | grep -E "sdown|odown|switch-master|failover"'
```

R2, master cũ lên lại: chạy lại lệnh kiểm vai trò ở bước 4: redis-0 phải là `role:slave` của redis-1.

R3, mất quorum: xoá 2 sentinel rồi xoá master ngay; sentinel còn lại chỉ thấy `+sdown`, không failover tới khi
sentinel kia lên lại (StatefulSet tạo lại sau vài giây nên cửa sổ thử ngắn; muốn giữ lâu thì
`kubectl -n redis scale sts sentinel --replicas=1`, thử xong scale lại 3).

> **Lưu ý 09/12 (sau commit 3a606ab): sentinel đang dùng `emptyDir`, không còn PVC** (cp1 có `/var/mnt` chỉ đọc nên
> local-path không tạo được PV cho sentinel đặt trên cp1). R4, R4b và mục khôi phục dưới đây viết cho sentinel có PVC,
> **chưa đúng với cấu hình hiện tại**: xem mục "Giới hạn đã biết". Chưa chạy R4/R4b cho tới khi sửa.

R4, khởi động lạnh sau failover (kiểm bản sửa 09/12: pod đã từng chạy không tự nhận master). Làm sau R1, R2,
khi master đang là **redis-1** (nếu chưa: `kubectl -n redis exec sentinel-0 -c sentinel -- redis-cli -p 26379 sentinel failover mymaster`).

1. Ghi một khoá đánh dấu lên master hiện tại và kiểm replica đã nhận:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; M=$(kubectl -n redis exec sentinel-0 -c sentinel -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1); echo master=$M; kubectl -n redis exec sentinel-0 -c sentinel -- redis-cli -h $M set r4 "$(date +%T)"; sleep 2; for p in redis-0 redis-1; do echo "$p $(kubectl -n redis exec $p -c redis -- redis-cli --no-auth-warning get r4) $(kubectl -n redis exec $p -c redis -- redis-cli info replication | grep ^role)"; done'
```

   Mong đợi: master là `redis-1...`; cả hai pod trả cùng giá trị `r4`; redis-1 `role:master`, redis-0 `role:slave`.

2. Xoá cùng lúc cả 5 pod (giả khởi động lạnh: sentinel và redis lên lại cùng lúc, IP mới):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis delete pod redis-0 redis-1 sentinel-0 sentinel-1 sentinel-2 --wait=false'
```

3. Theo dõi tới khi 5 pod Ready, xem log init (pod đã từng chạy phải hỏi được sentinel, không được dòng "làm master mặc định"):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis get pods -o wide; for p in redis-0 redis-1; do echo == $p; kubectl -n redis logs $p -c config; kubectl -n redis logs $p -c config --previous 2>/dev/null | tail -2; done'
```

4. Kiểm kết quả:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; for s in sentinel-0 sentinel-1 sentinel-2; do echo "$s $(kubectl -n redis exec $s -c sentinel -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1)"; done; kubectl -n redis exec sentinel-0 -c sentinel -- redis-cli -p 26379 sentinel ckquorum mymaster; for p in redis-0 redis-1; do echo "$p $(kubectl -n redis exec $p -c redis -- redis-cli --no-auth-warning get r4) $(kubectl -n redis exec $p -c redis -- redis-cli info replication | grep -E "^role|master_link_status" | tr "\r\n" "  ")"; done; kubectl -n redis get pods -o custom-columns=POD:.metadata.name,INIT_RESTARTS:.status.initContainerStatuses[0].restartCount,RESTARTS:.status.containerStatuses[*].restartCount; kubectl -n redis logs sentinel-0 -c sentinel --since=15m | grep -E "switch-master|convert-to-slave|sdown|odown"; for p in redis-0 redis-1; do echo == $p; kubectl -n redis logs $p -c redis --since=15m | grep -E "MASTER MODE|MASTER <-> REPLICA sync|Full resync"; done'
```

Đạt khi:
- master vẫn là `redis-1...` (hoặc sentinel failover có chủ đích, có `+switch-master` trong log), **không** phải redis-0 tự nhận;
- cả hai pod còn khoá `r4` đúng giá trị ở bước 1 (không mất dữ liệu);
- redis-0 `role:slave`, `master_link_status:up`; `ckquorum` trả `OK 3 usable Sentinels`;
- log redis-1 không có `Full resync` từ redis-0 và log redis-0 không có `MASTER MODE` (Prometheus scrape 30 s có thể bỏ sót
  vài giây có 2 master, nên đọc log là chính; `RedisMultipleMasters` không bắn là điều kiện phụ);
- cột `INIT_RESTARTS` cho biết init container phải thử lại mấy lần (mỗi lần tối đa khoảng 2 phút 10 s), ghi vào nhật ký.

Không đạt thì ghi lại log init (`-c config`) và log sentinel (`kubectl -n redis logs sentinel-0 -c sentinel --since=10m`), đặc biệt
dòng "chưa sentinel nào trả lời master" lặp nhiều lần (pod restart liên tục) hoặc sentinel thoát vì không phân giải được tên master.
Ghi thời gian từ bước 2 tới khi 5 pod Ready vào nhật ký.

R4b, sentinel cũ (cùng R4 nhưng một sentinel giữ master cũ): trước failover sang redis-1, xoá file trạng thái của một sentinel
không được (PVC), nên làm bằng cách dừng nó trong lúc failover: `kubectl -n redis scale sts sentinel --replicas=2` (dừng
sentinel-2), failover sang redis-1, ghi `r4`, rồi xoá cùng lúc redis-0, redis-1, sentinel-0, sentinel-1 và scale lại 3
(sentinel-2 lên với file cũ ghi redis-0). Đạt khi giống R4: init in master redis-1 (đa số 2/3), sentinel-2 tự cập nhật
theo hai sentinel kia (`get-master-addr-by-name` trên sentinel-2 ra redis-1 sau vài giây).

Đưa master về redis-0 (không bắt buộc): `kubectl -n redis exec sentinel-0 -- redis-cli -p 26379 sentinel failover mymaster`.

## Khôi phục khi sentinel mất trạng thái

Không kẹt vĩnh viễn: sentinel mất PVC tạo lại `sentinel.conf` theo dõi redis-0. Mất 1 sentinel thì 2 sentinel kia sửa nó
qua gossip, và init redis cần đa số nên không nghe theo một sentinel cũ. Mất cả 3 sau một lần failover (master thật là
redis-1) thì sentinel sẽ trả redis-0; làm tay:

1. Tìm pod có dữ liệu mới nhất: so `master_repl_offset` và `DBSIZE` của redis-0, redis-1.

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; for p in redis-0 redis-1; do echo "$p $(kubectl -n redis exec $p -c redis -- redis-cli info replication | grep -E "^role|master_repl_offset" | tr "\r\n" "  ") dbsize=$(kubectl -n redis exec $p -c redis -- redis-cli dbsize)"; done'
```

2. Trỏ cả 3 sentinel sang pod đó (ví dụ redis-1), chạy trong từng sentinel (`REDISCLI_AUTH` có sẵn, mật khẩu lấy từ biến môi trường, không gõ tay):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; for s in sentinel-0 sentinel-1 sentinel-2; do kubectl -n redis exec $s -c sentinel -- sh -c "redis-cli -p 26379 sentinel remove mymaster; redis-cli -p 26379 sentinel monitor mymaster redis-1.redis-headless.redis.svc.cluster.local 6379 2; redis-cli -p 26379 sentinel set mymaster auth-pass \$REDISCLI_AUTH; redis-cli -p 26379 sentinel set mymaster down-after-milliseconds 5000; redis-cli -p 26379 sentinel set mymaster failover-timeout 60000"; done'
```

3. `kubectl -n redis delete pod redis-0` (pod kia) để init hỏi lại và làm replica của master mới; kiểm như bước 4 của R4.

(Lệnh `sentinel set ... auth-pass` đưa mật khẩu vào tham số tiến trình trong pod sentinel vài mili giây; chấp nhận cho lab.)

## Gỡ

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl delete -k /tmp/redis-manifests; kubectl get pv | grep -E "redis/(data-redis|data-sentinel)"'
```

PV `local-path-retain` còn lại (Retain): xoá từng PV đã liệt kê (`kubectl delete pv <tên>`), rồi xoá thư mục
dữ liệu trên node (thư mục `/var/mnt/local-path-provisioner/pvc-...` theo đường dẫn trong `kubectl get pv <tên> -o yaml`).
Vault: `vault kv metadata delete kv/redis/redis` (nếu bài Cluster không còn dùng). Xoá `/tmp/redis-manifests` trên host2.

## Giới hạn đã biết

- **Sentinel trên `emptyDir` (từ 09/12, commit 3a606ab) làm mất bảo vệ khởi động lạnh.** Pod sentinel tạo lại thì
  `sentinel.conf` viết lại từ đầu, theo dõi redis-0. Kịch bản mất dữ liệu: failover sang redis-1, ghi thêm, rồi tắt cả cụm
  (hoặc cả 3 sentinel cùng restart); khi bật, cả 3 sentinel trả lời redis-0, init redis thấy đa số redis-0 nên redis-1
  (dữ liệu mới hơn) làm replica và bị đồng bộ đè. Mất 1 sentinel thì không sao (2 sentinel kia còn trạng thái, gossip sửa).
  Cách làm tạm: **gỡ hoặc scale Redis về 0 trước khi tắt cụm**; nếu đã failover thì `sentinel failover` về redis-0
  trước khi tắt. Hai cách sửa, chưa làm:
  1. cho sentinel đặt trên cp1 có chỗ ghi được (Talos user volume cho local-path trên cp1), hoặc không đặt sentinel
     trên cp1 (mất miền lỗi thứ ba), để quay lại PVC;
  2. sửa init redis: khi đã có marker, so `master_repl_offset` của 2 pod và chọn pod lớn hơn khi sentinel vừa mất
     trạng thái (ví dụ `SENTINEL MASTER mymaster` báo `config-epoch` 0), không tin đa số sentinel.
  Sau khi sửa mới chạy R4, R4b.

- Mật khẩu nằm dạng rõ trong `/data/sentinel.conf` (hiện là emptyDir) và `redis.conf` (emptyDir); thư mục PV local-path trên node
  có quyền 0777. Chấp nhận được cho lab (đã ghi khi rà 09/12).
- Khởi động lạnh: pod redis đã từng chạy chờ đa số sentinel trả lời master (tối đa khoảng 2 phút 10 s rồi restart thử
  lại), không tự nhận master. Script đã giả lập 9 tình huống trên laptop bằng `sh` của Git Bash, chưa chạy bằng busybox thật. Cần kiểm thật lần khởi động lạnh đầu tiên: sentinel có giữ đúng master sau failover không
  (`sentinel get-master-addr-by-name`), và `redis_instance_info{service="sentinel-metrics"}` không mang `role="master"`.
- Sau lần CONFIG REWRITE đầu, xem `/data/sentinel.conf` còn dòng `requirepass` hay đã thành dòng `user default ...`; nếu
  thành `user default` thì lệnh sed đổi mật khẩu trong `init-sentinel.sh` không còn tác dụng khi xoay mật khẩu.
- Mật khẩu phải chỉ gồm chữ và số (`redis-secrets.sh` sinh chuỗi hex): khoảng trắng, `"`, `#`, `&`, `|` làm hỏng
  `redis.conf`, `sentinel.conf` và lệnh sed.

- Client phải hỗ trợ Sentinel (hỏi master qua Service `sentinel:26379`), không có Service trỏ cố định vào master.
- Hai worker cùng một host2: mất host2 là mất hết, Sentinel chỉ chống lỗi pod/VM.
- Async replication: ghi đã trả OK trên master có thể mất khi failover (có thể giảm bằng `min-replicas-to-write 1`,
  đổi lại mất replica thì master từ chối ghi).
