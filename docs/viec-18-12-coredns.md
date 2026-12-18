# 18/12: CoreDNS trả `*.talos.internal` về Service traefik (thay hostAliases)

Bối cảnh: từ 14/12 năm thành phần chạy trên w3 (argocd, headlamp, 3 oauth2-proxy) dùng `hostAliases` cứng `keycloak.talos.internal -> ClusterIP traefik`, vì từ w3 không tới được IP LAN của HAProxy trên host2 (xem nhật ký 14/12, `viec-15-12-lenh.md` việc 5). Mục tiêu: một chỗ duy nhất trong CoreDNS, pod nào gọi tên `*.talos.internal` cũng tới traefik qua ClusterIP, rồi gỡ `hostAliases`.

## Chọn cách

| Cách | Ưu | Nhược | Chọn |
|---|---|---|---|
| A. Sửa ConfigMap `kube-system/coredns` (Talos tạo), thêm 1 dòng `rewrite`; Corefile lưu trong repo `talos/coredns/` | Nhỏ, lùi bằng 1 lệnh; plugin `reload` của CoreDNS giữ cấu hình cũ nếu Corefile mới lỗi cú pháp; không đổi machine config | `talosctl upgrade-k8s` ghi đè ConfigMap: phải áp lại sau mỗi lần nâng (ghi vào quy trình nâng) | Có |
| B. `cluster.coreDNS.disabled: true` trên cp1, tự quản CoreDNS bằng manifest trong Git (Argo CD) | GitOps đầy đủ, không bị ghi đè | Đổi machine config cp1, có khoảng không DNS nếu thứ tự sai; Argo CD phụ thuộc DNS nên tự quản DNS bằng Argo CD là vòng tròn | Không, hôm nay |
| C. Giữ `hostAliases` | Không rủi ro | IP cứng, mỗi pod mới lên w3 phải nhớ thêm | Hiện trạng |

Phạm vi: chỉ ảnh hưởng pod (CoreDNS). Node (kube-apiserver OIDC) vẫn phân giải qua host DNS như cũ. Pod on-prem (Grafana) cũng chuyển sang đi traefik qua ClusterIP thay vì HAProxy: cùng traefik, cùng SNI và chứng chỉ, đã thử từ keycloak-0 ngày 14/12.

Đọc cụm 18/12 09:17: cả 13 tên `*.talos.internal` là Ingress của traefik (argocd, demo, demo-preview, gitlab, jenkins, sonarqube, headlamp, keycloak, grafana, alertmanager, prometheus, logs, vault), HAProxy host2 chỉ chuyển tới NodePort traefik 30443/30080. Vậy rewrite wildcard đi đúng chỗ như HAProxy. CoreDNS `v1.14.7` (có `answer auto`), Corefile có `reload`, ConfigMap do `talos` quản (server-side apply). Corefile gốc: `talos/coredns/Corefile.talos-default`; bản mới: `talos/coredns/Corefile` (chỉ thêm 1 dòng `rewrite`).

Đo trước khi đổi (`getent hosts keycloak.talos.internal`): mssql-0 (w3), mysql-0, mysql-1 đều ra IP LAN của HAProxy, chưa phải ClusterIP traefik.

## Dòng thêm vào Corefile

Trong khối `.:53 { ... }`, trước `kubernetes`:

```
rewrite stop name regex (.+)\.talos\.internal\.$ traefik.traefik.svc.cluster.local. answer auto
```

Bản hẹp (chỉ Keycloak):

```
rewrite stop name exact keycloak.talos.internal. traefik.traefik.svc.cluster.local. answer auto
```

`answer auto` sửa tên trong câu trả lời về tên gốc, client không thấy khác.

## Lệnh (đọc, mình tự chạy)

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n kube-system get cm coredns -o jsonpath="{.data.Corefile}"; kubectl -n kube-system get deploy coredns -o wide; kubectl -n traefik get svc traefik -o jsonpath="{.spec.clusterIP}{\"\n\"}"; kubectl get ingress -A -o custom-columns=NS:.metadata.namespace,HOST:.spec.rules[*].host --no-headers; kubectl get ingressroute -A --no-headers 2>/dev/null | wc -l'
```

## Thay đổi (Hưng chạy, sau khi đã báo anh Thắng)

1. Sao lưu ConfigMap đang chạy trên host2:

```bash
ssh kvm-host2 'date +%T; kubectl -n kube-system get cm coredns -o yaml > ~/talos-kvm/coredns-cm.bak-20261218.yaml && wc -l ~/talos-kvm/coredns-cm.bak-20261218.yaml'
```

2. Chép Corefile từ repo lên host2 (từ laptop, trong thư mục repo):

```bash
scp talos/coredns/Corefile kvm-host2:talos-kvm/Corefile.20261218
```

3. Áp Corefile mới:

```bash
ssh kvm-host2 'date +%T; kubectl -n kube-system create cm coredns --from-file=Corefile=$HOME/talos-kvm/Corefile.20261218 --dry-run=client -o yaml | kubectl -n kube-system apply --server-side --force-conflicts -f - && sleep 40 && kubectl -n kube-system logs -l k8s-app=kube-dns --since=1m | grep -iE "reload|error" | tail'
```

Chờ khoảng 30 s (plugin `reload`) rồi xem log có `Reloading complete`, không có lỗi.

## Kiểm

Từ pod sẵn có, không có hostAliases: mssql-0 (w3), mysql-0 và mysql-1 (on-prem), bằng `getent hosts` (không cần pod tạm, không đụng Kyverno):

- `nslookup keycloak.talos.internal` trả ClusterIP traefik;
- HTTPS tới `https://keycloak.talos.internal/realms/talos/.well-known/openid-configuration` trả 200 (CA nội bộ);
- `nslookup kubernetes.default` và một tên Internet vẫn phân giải (không hỏng DNS chung).

Sau đó: đăng nhập Argo CD qua Keycloak bằng trình duyệt (Hưng). Chỉ khi đạt mới gỡ `hostAliases` (commit riêng, 5 chỗ: `bootstrap/argocd-values.yaml` cần `helm upgrade` tay; `platform/headlamp/values.yaml`, `platform/oauth2-proxy/{alertmanager,prometheus,victorialogs}.yaml` qua Argo CD), rồi thử đăng nhập lại.

## Đường lùi

```bash
ssh kvm-host2 'date +%T; grep -v resourceVersion ~/talos-kvm/coredns-cm.bak-20261218.yaml | kubectl -n kube-system apply --server-side --force-conflicts -f - && sleep 40 && kubectl -n kube-system logs -l k8s-app=kube-dns --since=1m | grep -i reload | tail -3'
```

Nếu đã gỡ hostAliases: `git revert` commit gỡ, sync lại, `helm upgrade argocd` lại.

## Sau này

- Sau mỗi `talosctl upgrade-k8s`: áp lại `talos/coredns/Corefile` (ghi vào quy trình nâng).
- Cách B (CoreDNS tự quản) xét khi có ngày bảo trì riêng.

## Tin báo anh Thắng (Hưng gửi trước khi áp)

> Anh Thắng ơi, chiều nay em sửa CoreDNS của cụm: thêm một dòng để tên talos.internal trong pod trỏ thẳng về traefik, thay cho hostAliases. Có bản sao lưu, lùi được trong một phút. Trong lúc đó DNS trong pod có thể chập chờn khoảng một phút, anh tránh deploy giúp em nhé.
