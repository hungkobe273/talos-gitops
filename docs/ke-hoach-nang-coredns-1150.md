# Nâng CoreDNS 1.14.7 lên 1.15.0

Lý do: `CVE-2026-37236` (grpc-gateway) trong coredns 1.14.7, ignore trong image-scan hết hạn 15/01/2027. Trạng thái 23/12/2026: xong cả 4 bước (đổi image 09:09–09:10, machine config cp1 09:15); image-scan 09:45 đạt, `critical_images=0`.

## Đã kiểm 23/12

| Mục | Kết quả |
|---|---|
| Talos kèm CoreDNS nào | 1.14.7 và 1.14.9 đều kèm CoreDNS 1.14.7, nên nâng Talos trong nhánh 1.14 không giải được. Nhánh main (1.15) kèm 1.15.0 nhưng mới tới rc.0 |
| trivy 0.76.1, CRITICAL có bản vá | coredns 1.15.0: 0 |
| Corefile của mình | Chạy thử image 1.15.0 trên laptop với `talos/coredns/Corefile` (thay plugin `kubernetes` bằng `hosts`, vì không có API): nạp được, `keycloak.talos.internal` ra địa chỉ của Service traefik, `/ready` OK. Phần plugin `kubernetes` chỉ kiểm được trên cụm |
| Deployment | 2 replica (w1, w2), `maxUnavailable: 1`: luôn còn 1 bản trả lời |

## Cách làm

Đổi image trên Deployment trước (lùi nhanh), chạy ổn rồi mới ghi vào machine config cp1 (`talos/patches/coredns-image.yaml`) để `talosctl upgrade-k8s` lần sau không trả về 1.14.7. ConfigMap (dòng `rewrite`) không bị đụng ở cả hai bước, nhưng vẫn kiểm lại sau mỗi bước.

1. Đổi image:

```bash
ssh kvm-host2 'date +%T; kubectl -n kube-system set image deploy/coredns coredns=registry.k8s.io/coredns/coredns:v1.15.0 && kubectl -n kube-system rollout status deploy/coredns --timeout=300s; date +%T'
```

2. Kiểm: 2 pod Ready bản 1.15.0, log không lỗi; từ mysql-0 (w1), mysql-1 (w2), mssql-0 (w3) `getent hosts` cho `keycloak.talos.internal` (ra ClusterIP traefik), `kubernetes.default.svc.cluster.local`, một tên Internet; Corefile còn dòng `rewrite`; Argo CD không app nào xấu đi.

3. Ghi vào machine config cp1, xem dry-run trước (không in toàn bộ config vì có secret):

```bash
ssh kvm-host2 'cd ~/talos-gitops && git pull -q --rebase; date +%T; TALOSCONFIG=~/talos-kvm/talosconfig talosctl -n 10.10.10.11 patch mc --patch @talos/patches/coredns-image.yaml --mode=no-reboot --dry-run 2>&1 | grep -iE "^[+-].*coredns|image:|reboot|error"'
```

Dry-run 23/12 chỉ thêm đúng dòng `image: ...v1.15.0` vào document `KubeCoreDNSConfig` (dạng cũ `.cluster.coreDNS` bị từ chối). Áp patch không đụng Deployment hay ConfigMap đang chạy: `manifest_apply.go` của Talos 1.14.7 bỏ qua object đã tồn tại, chỉ `upgrade-k8s` mới ghi lại. Đúng thì chạy lại lệnh, bỏ `--dry-run`; sau đó chép machine config mới về `~/talos-kvm/` theo `talos/README.md`.

4. Bỏ ignore `CVE-2026-37236`, chờ image-scan 09:45 đạt.

## Đường lùi

```bash
ssh kvm-host2 'date +%T; kubectl -n kube-system rollout undo deploy/coredns && kubectl -n kube-system rollout status deploy/coredns --timeout=300s'
```

Machine config: `talosctl patch mc` đổi image về `v1.14.7`, sửa cả `~/talos-kvm/cp1.yaml`.

Image đã ghim trong machine config, nên khi lên Talos bản kèm CoreDNS mới hơn 1.15.0 phải nâng hoặc bỏ dòng `image` này.
