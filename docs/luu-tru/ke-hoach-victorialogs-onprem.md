# Kế hoạch: chuyển VictoriaLogs từ w3 về on-prem (30/11/2026)

Trạng thái: **đã làm 30/11 12:58–13:00** (xem nhật ký). Soạn 30/11, theo phát hiện của Phúc trong buổi nghiên cứu báo cáo log.

## 1. Vấn đề

- VictoriaLogs (`observability/vl-victoria-logs-single-server-0`) đang ghim lên w3 (`nodeAffinity` w3, PV `local-path-retain` trên w3) từ 30/10, khi w1/w2 thiếu RAM.
- Khi w3 tắt hoặc NotReady thì mất **log của cả cụm**, không riêng log của w3:
  - Các ngày 24, 25 và 28/11 không có dòng log nào (sự cố KubeSpan w3 từ 23/11).
  - 30/11 10:40–11:01: job `w3-stop-mon-wed` tắt w3, pod VictoriaLogs Pending.
- otel-collector không có hàng đợi trên đĩa. Khi VictoriaLogs không nhận, collector chỉ thử lại trong bộ nhớ khoảng 5 phút rồi bỏ log.
- Skill `talos-log-report` (16:30) và dashboard "Log tập trung" đều phụ thuộc vào VictoriaLogs.

## 2. Số liệu (kiểm 30/11 11:22)

| | Giá trị |
|---|---|
| VictoriaLogs RSS thực | khoảng 60 MB (`process_resident_memory_bytes`) |
| Request / limit hiện tại | 96Mi / 512Mi |
| Dữ liệu | retention 7 ngày, trần 4 GiB, PVC 5Gi; dữ liệu thật nhỏ (vài chục MB/ngày, khoảng 25.000–130.000 dòng/ngày) |
| w1 (talos-hdl-7jo) | allocatable khoảng 3.414Mi, request 2.954Mi (86 %) |
| w2 (talos-iv6-z5m) | allocatable khoảng 3.912Mi, request 2.946Mi (75 %) |
| Khi w3 tắt | các pod ưu tiên w3 dồn về, w1 97 %, w2 99 % (30/11 10:52) |
| Đĩa local-path | thư mục trên phân vùng EPHEMERAL 51 GB của mỗi node (UserVolume `local-path-provisioner`) |
| StorageClass `local-path-retain` | `WaitForFirstConsumer`, `Retain` |

Kết luận về RAM: VictoriaLogs chỉ xin 96Mi. Đặt lên w2 thì w2 lên khoảng 78 %, vẫn còn khoảng 870Mi. RAM không phải vướng mắc chính. `priorityClassName: talos-pinned` (đang dùng) giúp pod vẫn được xếp chỗ khi w3 tắt và các pod khác dồn về.

## 3. Các phương án

| | A. local-path trên w2 (chọn) | B. Longhorn PVC trên w1/w2 | C. Chạy ngoài cụm trên host2 (systemd/container) |
|---|---|---|---|
| Mất log khi w3 tắt | Không | Không | Không |
| Khi w2 nâng cấp/drain | VictoriaLogs dừng vài phút (PV dính w2) | Pod chuyển sang w1 | Không ảnh hưởng |
| RAM | 96Mi request trên w2 | 96Mi + engine Longhorn | khoảng 60 MB trên host2, mà host2 chỉ còn khoảng 1,7 GB available |
| Đĩa, IO | Ghi lên HDD host2 qua VM w2 | 2 bản sao, ghi đôi lên cùng một HDD | Ghi thẳng lên HDD host2 |
| Độ phức tạp | Đổi values, xoá PVC cũ | Đổi storageClass, thêm 1 volume Longhorn (mất lâu khi khởi động lạnh) | Ra ngoài GitOps, tự quản service, TLS, quyền; otel phải gửi ra ngoài cụm |
| Lùi | Trả values cũ, PV cũ trên w3 vẫn còn (Retain) | Như A | Gỡ service |

**Chọn A.** Đơn giản nhất và vẫn trong GitOps. Log chỉ để xem 7 ngày, không cần HA. Nếu sau này thấy VictoriaLogs dừng mỗi lần nâng w2 là phiền thì chuyển sang B.

Ngoài phạm vi: Prometheus cũng ghim lên w3 nên cũng mất metric khi w3 tắt. Prometheus cần RAM lớn hơn nhiều, nên tính riêng.

## 4. Các bước (Hưng chạy, khoảng 15 phút, nên làm khi w3 còn Ready)

0. Kiểm trước: w3 Ready, Longhorn healthy, app `victoria-logs` Synced.
1. Sửa `platform/victoria-logs/values.yaml`: bỏ `tolerations` của w3; đổi `nodeAffinity` từ `w3` sang `talos-iv6-z5m` (w2); giữ `priorityClassName`, request, retention. Commit, push.
2. Argo CD sync, StatefulSet đổi spec. Pod mới bị Pending vì PVC cũ vẫn dính w3. Xoá PVC và pod để StatefulSet tạo PVC mới trên w2 (PV cũ trên w3 giữ lại do Retain):
   ```bash
   ssh kvm-host2 'date +%T; K="kubectl --kubeconfig $HOME/talos-kvm/kubeconfig"; $K -n observability delete pvc server-volume-vl-victoria-logs-single-server-0 --wait=false; $K -n observability delete pod vl-victoria-logs-single-server-0'
   ```
3. Kiểm sau: pod Running trên w2, PVC mới Bound với PV ở w2, `vl_rows_ingested_total` tăng, dashboard "Log tập trung" có log mới, `bash scripts/log-report.sh 1` chạy được.
4. Log cũ (7 ngày) nằm lại trên PV cũ ở w3, không chuyển: retention chỉ 7 ngày nên không đáng công. Sau 7 ngày xoá PV cũ (`kubectl delete pv <tên>`, local-path xoá thư mục trên w3).
5. Ghi nhật ký; cập nhật `docs/luu-tru/ke-hoach-w3-gcp.md` (VictoriaLogs không còn trên w3) và Pitfalls của skill `talos-log-report` (bỏ câu VictoriaLogs chạy trên w3).

Lùi: revert commit bước 1, rồi xoá PVC mới và pod như bước 2. PVC mới sẽ không gắn lại được PV cũ trên w3 một cách tự động; nếu cần log cũ thì tạo PVC trỏ `volumeName` của PV cũ (đã bỏ `claimRef`).

## 5. Rủi ro

- Trong khoảng 1–2 phút chuyển, collector giữ log trong bộ nhớ và có thể mất một ít log.
- Khi nâng hoặc drain w2, VictoriaLogs dừng vài phút (`talos-upgrade-node.sh` drain, pod không chuyển được vì PV dính w2).
- Log của các pod trên w3 vẫn đi qua KubeSpan. Nếu KubeSpan hỏng thì mất log của pod trên w3, nhưng log on-prem vẫn còn. Như vậy vẫn tốt hơn hiện nay (hiện nay mất cả cụm).
- Thêm IO ghi lên HDD duy nhất của host2: nhỏ (vài chục MB/ngày).
