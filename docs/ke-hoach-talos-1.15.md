# Kế hoạch nâng Talos v1.14.7 lên v1.15

Soạn 30/12/2026. **Mới là kế hoạch, chưa nâng gì.**

## 1. Kết luận

1. **Chưa nâng lên v1.15.0.** Có một lỗi đang mở đúng với tổ hợp của cụm này ([siderolabs/talos#15431](https://github.com/siderolabs/talos/issues/15431), mở 28/12): Talos 1.15.0, iscsi-tools v0.2.0, Longhorn 1.13.1. Sau khi khởi động lại cả cụm, `ext-iscsid` treo trên 3 trong 4 worker, không tắt được cả bằng SIGKILL. Cụm này bật lạnh mỗi sáng, tức là lặp lại đúng điều kiện đó mỗi ngày.
2. **Tuần 04/01 nâng lên v1.14.9**, đề xuất thứ Tư 06/01. Tài liệu Talos khuyên lên bản vá mới nhất của nhánh đang dùng trước khi sang nhánh sau [2], nên bước này đằng nào cũng cần.
3. **v1.15 làm khi đủ điều kiện ở mục 3.** Chưa đặt ngày; nếu rời GCP thì nên làm sau 25/01, khi không còn phải nâng w3.

Người báo lỗi chưa rõ bản cuối cùng chạy tốt, và nói iscsi-tools không đổi giữa hai nhánh. Vì vậy chưa kết luận được lỗi do 1.15; chỉ biết nó xảy ra trên 1.15.0. Tới 30/12 issue chưa có trả lời.

## 2. Đã kiểm 30/12

| Mục | Kết quả |
|---|---|
| Bản phát hành | v1.15.0 ngày 23/12; **chưa có v1.15.1**. v1.14.9 ngày 22/12 |
| Kubernetes | Talos 1.15 hỗ trợ 1.33 tới 1.38 [1]. Cụm ở 1.37.2: giữ nguyên, không nâng K8s cùng lúc |
| Longhorn 1.13.1 | Chỉ ghi đã thử với Talos 1.13.4 và K8s 1.33 tới 1.36 [3]. Cụm hiện tại (1.14.7, 1.37.2) vốn đã ngoài danh sách |
| Extension | iscsi-tools v0.2.0 ở cả hai bản. qemu-guest-agent 11.1.1 ở 1.14.9, 11.1.4 ở 1.15.0. util-linux-tools 2.42.2 và 2.42.4 |
| Installer | Image Factory có cả v1.14.9 và v1.15.0 cho cả ba schematic |
| etcd | 3.7.4 lên 3.7.5 ở cả hai bản, cùng nhánh 3.7 |
| Kernel | 1.14.9 giữ nhánh 6.18; 1.15.0 sang 7.3 |

### Thay đổi của 1.15 có đụng tới cụm này không

| Thay đổi | Ảnh hưởng ở đây |
|---|---|
| CRI và kubelet chỉ chạy khi mọi volume cần thiết sẵn sàng (có cả trong 1.14.9) | Volume trên cp1, w1, w2 đều `ready`. w3 kiểm trước khi nâng |
| containerd ghi từng layer xuống đĩa (`syncfs`) khi giải nén image | **Có.** Kéo image chậm hơn và thêm I/O trên HDD chung. Đổi lại, mất điện không làm hỏng image. Giữ mặc định, và kéo sẵn image (`host2/bin/talos-prepull.py`) càng cần |
| kubelet dọn image từ 75 % đĩa (trước là 85 %) | w1 46 %, w2 57 %: chưa chạm, nhưng w2 cần theo dõi. Chạm ngưỡng thì image kéo sẵn bị xoá |
| Cấu hình containerd v4 | Repo không có `CRICustomizationConfig` nào; kiểm trên node ở bước 1 |
| IPVS không nạp sẵn | Không: kube-proxy chạy chế độ `nftables` |
| `trustdCheckExtKeyUsage` | Không tự bật ở cụm cũ. Chỉ bật cho worker sau khi cp1 đã lên 1.15 |
| Khoá CA mới (P-384) | Chỉ áp cho cụm mới. CA hiện tại giữ nguyên |
| KubeSpan | Release notes không nêu thay đổi phá vỡ. **Có thêm `filters.peerEndpoints`**: node tự bỏ địa chỉ do peer quảng bá mà nó không tới được. Đây là thứ còn thiếu ở sự cố w3 (30/11: `filters.endpoints` chỉ lọc địa chỉ node tự quảng bá). Chỉ đáng dùng nếu còn giữ w3 |
| etcd do controller quản lý | Đổi `extraArgs` sẽ tự restart etcd, không cần reboot node như 1.14. Mục `.cluster.etcd` cũ vẫn dùng được |

## 3. Điều kiện để lên 1.15

Đủ cả bốn mới đặt ngày:

1. Issue #15431 đã có nguyên nhân, và bản định nâng có bản sửa (hoặc xác nhận không liên quan tới iscsi-tools trên 1.15).
2. Có v1.15.1 trở lên.
3. Cụm đã chạy v1.14.9 qua ít nhất ba lần bật lạnh.
4. Có trọn một ngày làm, và sáng hôm sau có người kiểm bật lạnh. Không nâng vào thứ Sáu.

## 4. Các bước (dùng cho v1.14.9, sau này đổi phiên bản cho 1.15)

Ước lượng theo lần 27/11: khoảng 90 phút cho bốn node. Bắt đầu sau khi bật lạnh đã yên và image-scan 09:45 đã xong.

1. **Kiểm trước.** 4 node Ready, 3 volume Longhorn `healthy`, Vault mở, mọi app Synced/Healthy, PSI io thấp. Chạy script không có `--yes` cho từng node. Mọi volume Talos `ready`:
   `talosctl -n <ip> get volumestatus`.
2. **Backup.** `~/bin/vault-snapshot.sh`, `~/bin/talos-etcd-backup.sh`, xem file mới khác 0 byte. Script còn chụp thêm một bản etcd trước khi nâng cp1.
3. **Kéo sẵn installer**, từng node một, chờ PSI io xuống:
   `talosctl -n <ip> --namespace system image pull factory.talos.dev/<loại>-installer/<schematic>:v1.14.9`.
   Script in đúng tên installer ở lượt chạy thử.
4. **Nâng lần lượt**, mỗi node chờ script thoát 0 mới sang node sau:

   | Thứ tự | Node | Lý do |
   |---|---|---|
   | 1 | w3 `10.148.0.4` | Không có Longhorn, không nằm trên HDD chung |
   | 2 | w2 `10.10.10.22` | Có Longhorn, iscsi |
   | 3 | w1 `10.10.10.21` | Như w2 |
   | 4 | cp1 `10.10.10.11` | Control plane duy nhất: API ngừng vài phút |

   `host2/bin/talos-upgrade-node.sh <ip> v1.14.9 --yes`
5. **Sau w2, dừng lại kiểm iSCSI** trước khi sang w1: `talosctl -n 10.10.10.22 service ext-iscsid` đang chạy, log không đứng, 3 volume `healthy`.
6. **Nâng `talosctl` trên host2** lên cùng bản sau khi cả bốn node đã xong, kiểm sha256, giữ bản cũ.
7. **Kiểm sau.** KubeSpan `up` cả ba peer, CoreDNS còn dòng `rewrite`, MySQL nhân bản, Sentinel, Vault, Grafana. Chạy `talos-prepull.py`.
8. **Sáng hôm sau** kiểm bật lạnh. Chỉ kết luận đạt sau khi Grafana Ready.

Riêng 1.15, thêm hai việc:

- `talosctl -n 10.10.10.11 upgrade-k8s --to 1.37.2 --dry-run` để xem flannel 0.29.0; áp riêng, sau khi các node đã ổn.
- Đổi ISO khôi phục của cp1 cho cùng nhánh, như lần 14/12.

## 5. Dừng và lùi

| Tình huống | Làm gì |
|---|---|
| Node không lên được bản mới | Talos tự quay về bản cũ (hai bản cài A và B) |
| Node lên nhưng workload lỗi | `talosctl -e 10.10.10.11 -n <ip> rollback`, node khởi động lại về bản trước |
| Drain hết giờ | Không uncordon rồi chạy lại ngay. Chờ Longhorn `healthy` (bài học 27/11) |
| `ext-iscsid` treo | Dừng nâng, không đụng worker còn lại. `rollback` node đó; nếu không tắt được thì tắt VM từ host2 |
| cp1 hỏng etcd | Khôi phục từ bản chụp theo [khoi-phuc-tham-hoa.md](khoi-phuc-tham-hoa.md) |

- Chỉ giữ một bản trước đó. Nâng thêm lần nữa là mất đường lùi về bản đầu.
- Không áp cấu hình kiểu mới của 1.15 cho tới khi chắc không cần lùi: bản 1.14 có thể không đọc được.

## 6. Còn phải kiểm

- `CRICustomizationConfig` trên node (chỉ xem tên tài liệu, không in cấu hình).

## Nguồn

1. [Talos 1.15 support matrix](https://docs.siderolabs.com/talos/v1.15/getting-started/support-matrix)
2. [Upgrading Talos 1.15](https://docs.siderolabs.com/talos/v1.15/configure-your-talos-cluster/lifecycle-management/upgrading-talos), [release notes v1.15.0](https://github.com/siderolabs/talos/releases/tag/v1.15.0), [v1.14.9](https://github.com/siderolabs/talos/releases/tag/v1.14.9)
3. [Longhorn 1.13.1 best practices](https://longhorn.io/docs/1.13.1/best-practices/)
