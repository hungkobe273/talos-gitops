# Redis Cluster 3 master + 3 replica (bài thực hành ngắn)

Trạng thái 21/12/2026: **đã gỡ** (chạy trên w3 qua Application Argo CD 09:04–chiều 21/12, xoá `argocd-apps/redis-cluster.yaml`, namespace và PV); kết quả thử ở `docs/ke-hoach-db-ha.md` mục 7.12. Phần dưới (đặt pod lên w1, w2, cp1) là thiết kế 09/12, đã thay bằng 6 pod trên w3. Kế hoạch:
`docs/ke-hoach-db-ha.md` mục 2, bước B6. Chạy xong thì gỡ. Không chạy cùng lúc với MySQL khi w1 còn ít RAM.

Đã kiểm: `kubectl kustomize` + `kubeconform -strict`: 5/5 hợp lệ. Chưa chạy thử image trên laptop.

> **Lưu ý 09/12: chưa chạy được nguyên trạng.** Manifest đặt 2 pod lên cp1 với PVC `local-path-retain`, nhưng cp1 có
> `/var/mnt` chỉ đọc nên local-path không tạo được PV (gặp khi dựng sentinel, commit 3a606ab): 2 pod trên cp1 sẽ kẹt
> Pending. Trước khi thực hành: dồn 6 pod lên w1, w2 (bỏ toleration control-plane, chấp nhận không đủ 3 miền lỗi),
> hoặc chuyển cả 6 pod lên w3, hoặc thêm user volume cho local-path trên cp1.

## Thành phần và RAM

StatefulSet `redis-cluster` 6 pod `redis:8.12.2-alpine`, `maxmemory 32mb`, request 48 MiB, limit 96 MiB
(init 16 MiB, chỉ chạy lúc khởi động). PVC 256Mi `local-path-retain` mỗi pod (`nodes.conf`, AOF).
`topologySpreadConstraints` maxSkew 1 + toleration control-plane: **mỗi node w1, w2, cp1 hai pod**.

**RAM ước tính (request): 6 x 48 = 288 MiB, mỗi node 96 MiB.** Dùng thật mỗi pod rỗng khoảng 10 MiB.

Mật khẩu: ExternalSecret `redis-auth` dùng chung Vault `kv/redis/redis` với bài Sentinel.

## Apply và tạo cluster (Hưng chạy, CHANGE)

```bash
scp -r platform/redis-cluster kvm-host2:/tmp/redis-cluster-manifests
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl apply -k /tmp/redis-cluster-manifests'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster get pods -o wide'
```

Khi 6 pod Ready, tạo cluster (`redis-cli --cluster create` cần IP; client vẫn nhận hostname nhờ
`cluster-preferred-endpoint-type hostname`):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; IPS=$(kubectl -n redis-cluster get pods -l app=redis-cluster -o jsonpath="{range .items[*]}{.status.podIP}:6379 {end}"); kubectl -n redis-cluster exec redis-cluster-0 -- sh -c "redis-cli --cluster create $IPS --cluster-replicas 1 --cluster-yes"'
```

`--cluster-replicas 1`: 3 node đầu làm master chia 16384 slot (0–5460, 5461–10922, 10923–16383), 3 node sau làm replica.
redis-cli chỉ tránh đặt replica cùng IP với master; ở đây mỗi pod một IP nên **phải tự kiểm replica có
nằm khác node với master của nó không**. Thứ tự IP theo danh sách API, không theo node, nên với 2 pod mỗi node
gần như chắc có ít nhất một cặp master/replica cùng node: luôn chạy bước kiểm vị trí và đổi chéo dưới đây trước khi thử C1, C2.
(`REDISCLI_AUTH` có sẵn trong container, `--cluster` cũng dùng nó, không cần `-a` nên mật khẩu không lộ trên dòng lệnh.)

## Kiểm slot và vị trí

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster exec redis-cluster-0 -- redis-cli cluster info | grep -E "cluster_state|slots_assigned|known_nodes|cluster_size"'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster exec redis-cluster-0 -- redis-cli cluster nodes | awk "{print \$2, \$3, \$4, \$9}"; kubectl -n redis-cluster get pods -o custom-columns=POD:.metadata.name,IP:.status.podIP,NODE:.spec.nodeName'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster exec redis-cluster-0 -- redis-cli --cluster check 127.0.0.1:6379'
```

Mong đợi: `cluster_state:ok`, `cluster_slots_assigned:16384`, `cluster_size:3`, `known_nodes:6`; `--cluster check`
báo `[OK] All 16384 slots covered`. Nếu một replica cùng node với master của nó: vào pod replica đó chạy
`redis-cli cluster replicate <node-id master ở node khác>` để đổi chéo.

Ghi thử, xem chuyển hướng `MOVED` (tham số `-c`):

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster exec redis-cluster-0 -- sh -c "for k in a b c d e f; do redis-cli -c set \$k 1; done; redis-cli cluster keyslot a; redis-cli -c set {user1}:x 1; redis-cli -c set {user1}:y 2"'
```

## Thử mất master

C1, xoá một pod master (lấy tên ở bảng `cluster nodes` + IP ở trên), song song chạy vòng ghi:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster exec redis-cluster-1 -- sh -c "for i in \$(seq 1 40); do echo \$(date +%T) \$(redis-cli -c set k\$i \$i 2>&1); sleep 1; done"'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster delete pod <pod-master> --wait=false'
```

Đo: thời gian lỗi `CLUSTERDOWN` / timeout tới khi ghi lại OK (dự kiến khoảng `cluster-node-timeout` 5 s + bầu chọn,
tổng 6–10 s). Sau đó `cluster nodes`: replica cũ thành `master`, pod cũ lên lại (cùng PVC, `nodes.conf` giữ ID,
IP mới báo qua `cluster-announce-ip`) thành `slave`.

C2, giả mất một node: xoá cùng lúc 2 pod trên một node. Nếu node đó chứa 2 master (hoặc master + replica của nó)
thì slot của master đó không còn ai và cụm báo `cluster_state:fail`. Mục đích: thấy vì sao Redis Cluster cần đủ
3 miền lỗi cho 3 master và replica phải lệch node.

Nếu sau C2 hai pod tạo lại (IP mới) không tự nhập lại cụm (`cluster nodes` thấy `fail` hoặc `handshake` kéo dài), nối tay
từ một pod còn sống tới IP mới:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n redis-cluster get pods -o custom-columns=POD:.metadata.name,IP:.status.podIP; kubectl -n redis-cluster exec redis-cluster-0 -- redis-cli cluster meet <IP-mới> 6379'
```

Giới hạn: nếu cả 6 pod cùng tạo lại (khởi động lạnh) và đều đổi IP, các node có thể không tìm lại nhau
(nodes.conf giữ IP cũ). Bài thực hành không giữ qua đêm; nếu xảy ra thì gỡ và tạo lại.

## Gỡ

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl delete -k /tmp/redis-cluster-manifests; kubectl get pv | grep redis-cluster/'
```

Xoá các PV `Released` còn lại (`kubectl delete pv <tên>`) và thư mục dữ liệu trên node như README Sentinel;
xoá `/tmp/redis-cluster-manifests` trên host2. Vault `kv/redis/redis` giữ lại nếu bài Sentinel còn dùng.
