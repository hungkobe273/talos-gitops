# Lệnh cho việc 15/12 (Phúc chạy trên host2, dán kết quả lại)

Session chỉ soạn lệnh, không vào được cụm. Việc 2 (kien-truc) và việc 4 (rule) đã viết sẵn trong commit cùng file này.

## Việc 1: kiểm khởi động lạnh

```bash
kubectl get nodes -o wide
kubectl get pods -A --field-selector=status.phase=Pending
# sau 08:55: log descheduler-w3 (namespace tìm bằng -A)
kubectl get jobs -A | grep descheduler-w3
kubectl logs -n <ns> job/<job-moi-nhat> | grep -iE "evict|w3|NotReady"
# pod đang ở đâu (các pod ưu tiên w3 phải lên w3)
kubectl get pods -A -o wide --field-selector spec.nodeName=w3
kubectl get pods -A -o wide | grep -E "argocd|keycloak|cert-manager|external-secrets|headlamp|oauth2-proxy|metrics-server|alertmanager" | awk '{print $1, $2, $8}'
# MySQL replication (replica là pod không phải primary; 14/12 primary mysql-0)
kubectl exec -n mysql mysql-1 -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SHOW REPLICA STATUS\G"' | grep -E "Running|Seconds_Behind|Last_.*Error"
# Redis Sentinel
kubectl exec -n redis sentinel-0 -- redis-cli -p 26379 SENTINEL get-master-addr-by-name mymaster
kubectl exec -n redis sentinel-0 -- redis-cli -p 26379 SENTINEL ckquorum mymaster
# sau 09:45: image-scan
kubectl get jobs -n demo | grep image-scan
kubectl logs -n demo job/<image-scan-moi-nhat> | grep -E "critical_images|result=error"
```

Đăng nhập Keycloak bằng trình duyệt: argocd, headlamp, prometheus `.talos.internal`. Nếu treo: `kubectl logs` pod đó, tìm "OIDC".
(Tên namespace, tên master Sentinel, biến mật khẩu MySQL: chỉnh theo README `platform/mysql`, `platform/redis` nếu khác.)

## Việc 3: pod trên w3 gọi `*.talos.internal` (chỉ đọc)

Rà tĩnh trong repo (đã làm): các workload ưu tiên w3 gọi `keycloak.talos.internal` là Argo CD (đã alias), headlamp,
3 oauth2-proxy (đã alias). Keycloak tự đặt hostname nhưng không tự gọi qua tên này. Grafana gọi Keycloak nhưng ở w1.
Không thấy file values/manifest nào khác của pod ưu tiên w3 trỏ tới `*.talos.internal`. Kiểm trên cụm (env, ConfigMap, Secret không có trong Git):

```bash
for p in $(kubectl get pods -A --field-selector spec.nodeName=w3 -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'); do
  ns=${p%/*}; n=${p#*/}
  kubectl get pod -n $ns $n -o yaml | grep -q "talos.internal" && echo "SPEC  $p: $(kubectl get pod -n $ns $n -o yaml | grep -o '[a-z0-9-]*\.talos\.internal' | sort -u | tr '\n' ' ')"
done
# ConfigMap trong các namespace có pod trên w3
for ns in $(kubectl get pods -A --field-selector spec.nodeName=w3 -o jsonpath='{.items[*].metadata.namespace}' | tr ' ' '\n' | sort -u); do
  kubectl get cm -n $ns -o yaml | grep -o '[a-z0-9-]*\.talos\.internal' | sort -u | sed "s|^|CM $ns: |"
done
# alias đang có
kubectl get pods -A -o jsonpath='{range .items[?(@.spec.hostAliases)]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'
```

Kết quả `SPEC` trùng 5 chỗ có alias là bình thường; tên trong ConfigMap chỉ là URL redirect cho trình duyệt (argocd-cm `url`) thì cũng không sao. Chỗ khác: ghi nhật ký, chưa sửa.

## Việc 4: kiểm rule đã nạp

Rule ở `platform/monitoring/manifests/prometheusrule-node-requests.yaml`, Argo CD đọc nhánh `main` nên phải lên `main` trước.

```bash
kubectl get prometheusrule -n monitoring node-memory-requests
kubectl exec -n monitoring prometheus-kps-prometheus-0 -c prometheus -- wget -qO- 'localhost:9090/api/v1/rules?rule_name[]=WorkerMemoryRequestsHigh' | head -c 600; echo
kubectl exec -n monitoring prometheus-kps-prometheus-0 -c prometheus -- wget -qO- 'localhost:9090/api/v1/query?query=node:memory_requests:ratio'
```

Giá trị mong đợi gần số nhật ký 14/12 (w1 khoảng 0,76, w2 0,51, w3 0,59). Tên pod Prometheus chỉnh theo `kubectl get pods -n monitoring`.

## Việc 5: đề xuất rewrite CoreDNS (chưa áp dụng)

Mục tiêu: bỏ 5 `hostAliases` (IP ClusterIP cứng) bằng một chỗ: CoreDNS trả `keycloak.talos.internal` về Service traefik.

- Talos tạo CoreDNS; sửa tay ConfigMap sẽ bị ghi đè khi `talosctl upgrade-k8s`. Cách đúng: patch machine config cp1
  `cluster.coreDNS.disabled: true` rồi tự quản CoreDNS (manifest trong Git), hoặc `cluster.inlineManifests`. Cả hai là thay đổi lớn
  trên DNS của cả cụm, chỉ làm khi Hưng có mặt.
- Phương án nhẹ hơn: `rewrite name keycloak.talos.internal traefik.traefik.svc.cluster.local` chỉ ảnh hưởng pod; node (kube-apiserver
  OIDC) vẫn qua `StaticHostConfig` host2 như cũ. Nhưng mọi pod on-prem (Grafana) cũng đi qua traefik ClusterIP thay vì HAProxy: vẫn
  được vì cùng SNI/cert, đã kiểm từ keycloak-0 ngày 14/12.
- Rủi ro: CoreDNS lỗi cú pháp thì cả cụm mất DNS; Talos host DNS (forward) có thể trả lời trước CoreDNS cho pod dùng `hostDNS.forwardKubeDNSToHost`.
- Đề nghị: để nguyên `hostAliases` hôm nay, Hưng quyết. Thêm ghi chú: hostAliases phải sửa khi Service traefik đổi ClusterIP.

Kiểm trước khi quyết (chỉ đọc):

```bash
kubectl get cm -n kube-system coredns -o yaml
talosctl -n <cp1> get machineconfig -o yaml | grep -A5 -i coredns
kubectl get svc -n traefik traefik -o jsonpath='{.spec.clusterIP}{"\n"}'   # phải là 10.107.12.237
```

## Cuối ngày

```bash
~/bin/talos-cluster-stop.sh
```
