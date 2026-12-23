# Talos machine config patches

Bước 1 của [docs/luu-tru/de-xuat-iac.md](../docs/luu-tru/de-xuat-iac.md) (03/11/2026). Thư mục này chỉ chứa **patch**, không chứa
machine config đầy đủ. Machine config có secret của cụm (CA, token, khoá mã hoá etcd, `clusterSecret`) nên vẫn chỉ
nằm trên host2 (`~/talos-kvm/*.yaml`) và trong bundle backup mã hoá. Argo CD không đọc thư mục này.

Đã đối chiếu với cấu hình đang chạy trên cả 4 node ngày 03/11 (`talosctl get machineconfig`, chỉ so các document
không có secret): mọi giá trị khớp.

## Patch nào áp cho node nào

| Patch | cp1 | w1 | w2 | w3 | Nội dung |
|---|---|---|---|---|---|
| `nodes/<node>.yaml` | x | x | x | x | IP tĩnh, gateway, VIP `10.10.10.100` (cp1), DNS công ty (để chỗ trống `COMPANY_DNS_1/2` vì repo public, giá trị thật ở `~/talos-kvm/patch-<node>.yaml` trên host2); w3: nhãn zone, taint `cloud=gcp:NoSchedule`, NTP của GCP |
| `etcd-timeout.yaml` | x | | | | etcd heartbeat 500 ms, election 5 s (HDD chậm, 15/10) |
| `authn-oidc.yaml` | x | | | | kube-apiserver tin ID token Keycloak cho Headlamp (22/10). Lùi: `rollback/authn-oidc-rollback.yaml` |
| `coredns-image.yaml` | (x) | | | | CoreDNS 1.15.0 (document `KubeCoreDNSConfig`), **chưa áp vào machine config** (Deployment đã đổi image tay 23/12), xem `docs/ke-hoach-nang-coredns-1150.md` |
| `timesync-kvm.yaml` | x | x | x | | Đồng bộ giờ qua `/dev/ptp_kvm` (16/10) |
| `statichost-keycloak.yaml` | x | x | x | | `keycloak.talos.internal` → host2 (21/10). IP để chỗ trống `HOST2_LAN_IP` vì repo public (từ 15/11), thay bằng IP LAN của host2 trước khi áp; giá trị đang chạy: `talosctl -n <node> read /etc/hosts` |
| `local-path.yaml` | | x | x | x | UserVolume cho local-path-provisioner (20/10) |
| `kubespan.yaml` | x | x | x | x | KubeSpan, MTU 1380, học thêm endpoint sau NAT (30/10) |
| `kubespan-filter-onprem.yaml` | x | x | x | x | KubeSpan bỏ endpoint 10.148.0.0/20 (IP nội bộ GCP của w3, vô ích từ on-prem). Bộ lọc chỉ áp cho địa chỉ node **tự quảng bá**, nên chỗ cần là w3 (30/11); trên cp1/w1/w2 (27/11) vô hại |
| `flannel-csum.yaml` | x | x | x | x | Tắt checksum offload trên `flannel.1` (VXLAN trong WireGuard, 30/10) |
| `longhorn.yaml` | | x | x | | `UserVolumeConfig` `longhorn` kiểu `disk` trên `/dev/vdb` (đĩa qcow2 20G riêng), mount `/var/mnt/longhorn` cho Longhorn (06/11) |

Patch Harbor (`harbor-registry.yaml`, 27/10–09/11, và `remove-harbor-registry.yaml` dùng để gỡ nó ngày 09/11) đã xoá
khỏi thư mục ngày 15/11; xem lại trong lịch sử git nếu cần. Từ 09/11 StaticHostConfig trên node chỉ còn
`keycloak.talos.internal` (kiểm bằng `talosctl -n <node> read /etc/hosts`).

**Schematic (extension):** w1, w2 dùng [schematics/longhorn.yaml](schematics/longhorn.yaml) (ID `53513e54...`: qemu-guest-agent,
iscsi-tools, util-linux-tools) từ 06/11; cp1 và w3 vẫn schematic cũ `ce4c9805...` (chỉ qemu-guest-agent, [schematics/qga.yaml](schematics/qga.yaml), ID đầy đủ
`ce4c980550dd2ab1b17bbf2b08801c7eb59418eafe8f279833297925d67c7515`). ISO cp1 từ 14/12: `talos-v1.14.7-qga-amd64.iso`
(`https://factory.talos.dev/image/<ID>/v1.14.7/metal-amd64.iso`, sha256
`a71c7a06876c12a0b2307534566ce55c512b54846a707e919802803a891cca75`). Khi upgrade Talos
phải ghi rõ `--image factory.talos.dev/metal-installer/<ID>:<version>` đúng schematic của từng node. Document
`UnattendedInstallConfig` trong machine config của w1, w2 vẫn ghi image `ce4c9805...` (chỉ dùng khi cài lại node), cần
đổi sang `53513e54...` trước lần cài lại.

Không đưa vào: `patch-cp2.yaml`, `patch-cp3.yaml` (cp2, cp3 tắt từ 20/10, VM đã xoá 09/12; file còn trong bundle backup),
`patch-kubespan.yaml` bản đầu (thay bằng bản có `harvestExtraEndpoints`).

## Cách dùng

**Patch là phần cộng thêm vào bản `talosctl gen config`, không áp lại nguyên bộ lên node đang chạy.** Talos gộp danh
sách bằng cách nối thêm: dry-run 03/11 áp cả bộ lên 4 node cho 0 dòng xoá hoặc đổi, nhưng nhân đôi các phần tử danh
sách đã có (IP, route, DNS, `/dev/ptp_kvm`, hostname). Khi sửa node đang chạy, chỉ áp patch của document vừa đổi; nếu
document có danh sách thì xem dry-run để chắc không bị lặp.

Sửa một patch:
1. Sửa file ở đây, commit (chưa push nếu chưa thử).
2. Thử, không ghi gì lên node (chạy trên host2, `TALOSCONFIG=~/talos-kvm/talosconfig`):
   `talosctl -n <ip> patch mc --patch @talos/patches/<file>.yaml --dry-run`
   Không dùng `apply-config --insecure`. Lọc output, không in secret.
3. Áp: bỏ `--dry-run`, thêm `--mode=no-reboot` nếu thay đổi cho phép. Ghi `docs/nhat-ky-thay-doi.md`, push.
4. Chép lại machine config mới về `~/talos-kvm/<node>.yaml` (bản cũ đổi tên `.bak-<ngày>`), để bundle backup có bản mới.

Dựng lại một node từ đầu (ví dụ khôi phục): `talosctl gen config` với `secrets.yaml` lấy từ bundle backup, rồi
`--config-patch @talos/patches/...` theo bảng trên. Cụm diễn tập Velero dùng secret cụm mới, không dùng bộ patch này.
