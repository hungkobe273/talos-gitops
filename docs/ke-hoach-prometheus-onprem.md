# Phương án: Prometheus khi w3 tắt (30/11/2026)

Trạng thái: **phân tích, chưa làm.** Cùng câu hỏi với [ke-hoach-victorialogs-onprem.md](ke-hoach-victorialogs-onprem.md), nhưng Prometheus nặng hơn nhiều.

## 1. Số liệu (30/11 13:14, có metrics-server)

| | Giá trị |
|---|---|
| Prometheus RAM thực | 695Mi (container `prometheus`) + 12Mi config-reloader |
| Request / limit | 704Mi + 48Mi / 1Gi + 96Mi |
| Chuỗi trong head | khoảng 130.700 |
| Mẫu ghi vào | khoảng 4.240 mẫu/giây |
| Dữ liệu | retention 7d / 3GB, PVC 5Gi local-path trên w3, block hiện 365 MB |
| w1 | request 2.506Mi / khoảng 3.414Mi (73 %), còn khoảng 900Mi |
| w2 (đã nhận VictoriaLogs) | request 3.042Mi / khoảng 3.912Mi (77 %), còn khoảng 870Mi |
| Khi w3 tắt | các pod ưu tiên w3 dồn về, w1/w2 lên 97–99 % (30/11 10:52) |

Kết luận: Prometheus vừa đủ chỗ trên w1 khi w3 đang chạy (w1 lên khoảng 95 %). Nhưng đúng lúc cần, tức khi w3 tắt, các pod ưu tiên w3 dồn về w1/w2 sẽ không còn chỗ. Với priority `talos-pinned`, Prometheus sẽ đẩy các pod đó (Argo CD repo-server/controller, argo-rollouts, Velero...) sang Pending. Đổi metric lấy Argo CD là không đáng.

## 2. Các phương án

| | Lợi | Tốn / rủi ro |
|---|---|---|
| **A. Chuyển nguyên Prometheus về w1** | Không mất metric khi w3 tắt | w1 khoảng 95 %; khi w3 tắt, Argo CD và các pod khác Pending; nâng w1 thì mất metric |
| **B. Cắt bớt chuỗi rồi mới chuyển (chọn)** | 130k chuỗi là nhiều cho cụm 4 node. Bỏ các histogram ít dùng (apiserver `*_bucket`, etcd, kubelet `rest_client`, `workqueue`...) có thể giảm còn khoảng 50–70k chuỗi, RAM khoảng 350–400Mi. Lúc đó A vừa chỗ | Phải kiểm dashboard/alert nào dùng metric bị bỏ; làm theo từng bước bằng `metricRelabelings`/tắt bớt ServiceMonitor trong values `kube-prometheus-stack` |
| C. Prometheus agent on-prem, `remote_write` lên Prometheus w3 | Agent giữ WAL khi w3 tắt rồi gửi bù | Thêm một Prometheus nữa (agent vẫn giữ chuỗi trong RAM, khoảng 200–300Mi cho 130k chuỗi); phức tạp hơn; WAL chỉ giữ được vài giờ |
| D. Chạy ngoài cụm trên host2 | Không chiếm RAM node | host2 chỉ còn khoảng 1,7 GB available; ra ngoài GitOps |
| E. Giữ nguyên, chấp nhận khoảng trống | Không tốn gì | Mất metric mỗi lần w3 hỏng (23–28/11 mất cả tuần). Giờ w3 chỉ tắt cùng cụm 17:15 (job 10:40 T2/T4 đã tạm dừng 30/11), bộ lọc KubeSpan đã áp lên w3 nên ít hỏng hơn. `talos-watchdog` trên host2 vẫn báo Telegram khi cụm chết |

**Đề xuất:** làm E ngay (không làm gì thêm, theo dõi xem sau khi sửa KubeSpan w3 còn hỏng nữa không). Song song làm B vì có lợi dù không chuyển: Prometheus nhẹ hơn, khởi động lạnh nhanh hơn. Sau B, nếu w3 còn hỏng thì chuyển Prometheus về w1 (A), lúc đó chỉ còn khoảng 400Mi.

## 3. Bước kế cho B (chỉ đọc, chưa đổi gì)

1. Đo chuỗi theo job và theo metric:
   `topk(20, count by (__name__)({__name__=~".+"}))`, `count by (job)({__name__=~".+"})`.
2. Đối chiếu với các dashboard Grafana và PrometheusRule đang dùng (trong `platform/monitoring/` và các `prometheusrule.yaml`), để không bỏ metric đang có người dùng.
3. Soạn diff values `kube-prometheus-stack` (`metricRelabelings` drop) và thử trên một job trước.
