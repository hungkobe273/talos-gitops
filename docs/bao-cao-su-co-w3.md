# Báo cáo sự cố w3 mất kết nối (23/11 – 01/12/2026)

Người thực hiện: Hưng. Ngày: 01/12/2026, rút gọn 04/12/2026. Chi tiết theo ngày ở [nhat-ky-thay-doi.md](nhat-ky-thay-doi.md).

## Tóm tắt

- **Hiện tượng:** từ 23/11, w3 (worker Talos trên Google Cloud, e2-standard-2) gần như không nối được với 3 node on-prem (cp1, w1, w2 trên kvm-host2) qua KubeSpan (WireGuard do Talos quản lý, UDP 51820). w3 NotReady.
- **Nguyên nhân:** WireGuard UDP từ mạng lab ra Internet không đi được ổn định. Không phải lỗi của w3, Talos hay cấu hình KubeSpan (đã loại trừ: endpoint, khoá, đồng hồ, MTU, firewall GCP, NAT trên host2).
- **Ảnh hưởng:**
  - Prometheus ghim trên w3 (PV local-path), nên không thu metric khi w3 mất kết nối.
  - Argo CD: `argocd-application-controller-0` ưu tiên w3; khi w3 mất, pod kẹt rồi Pending vì thiếu RAM. Argo CD không sync được.
  - Các pod ưu tiên w3 dồn về w1/w2: request RAM w1 98 %, w2 80 %. Backup Keycloak từng Pending (23/11, 25/11).
  - Dịch vụ chính on-prem (Keycloak, Vault, demo-app, Grafana, VictoriaLogs) vẫn chạy.
- **Đã khắc phục (01/12, 14:58):** KubeSpan tới w3 đi qua tunnel TLS qua jenkins-1. w3 Ready, Prometheus và Argo CD controller chạy lại trên w3.

## Cách nối hiện tại

```
cp1/w1/w2 -> UDP 51820 -> host2 DNAT vào wstunnel client (10.10.10.1:51820)
  -> tunnel TLS tới jenkins-1 (cổng 443)
  -> wstunnel server trên jenkins-1 (chỉ cho tới 10.148.0.4:51820)
  -> w3 qua mạng nội bộ Google Cloud
```

- host2: unit `kubespan-wstunnel` ([host2/systemd/kubespan-wstunnel.service](../host2/systemd/kubespan-wstunnel.service)). Luật DNAT khớp theo cổng; node không thấy khác biệt.
- jenkins-1: unit `kubespan-wstunnel-server` ([infra/gcp/jenkins-1/](../infra/gcp/jenkins-1/kubespan-wstunnel-server.service)). Path prefix bí mật ở `/etc/default/kubespan-wstunnel` hai máy, không có trong Git. wstunnel v10.7.1, kiểm sha256.
- Terraform: firewall `jenkins-wstunnel` (TCP 443, nguồn giới hạn), tag cho jenkins-1.
- Theo dõi: talos-watchdog kiểm `w3_tunnel` trong giờ w3 bật. Khởi động lạnh 02/12, 03/12, 04/12: tunnel tự lên.
- Gỡ: `sudo systemctl disable --now kubespan-wstunnel` trên host2 (xoá DNAT, xoá conntrack).
- Hạn chế: jenkins-1 thành điểm trung gian (lịch bật trùng w3).
