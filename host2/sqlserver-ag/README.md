# SQL Server Always On AG lab (2 VM ngoài cụm K8s)

Kế hoạch: `docs/ke-hoach-db-ha.md` mục 7. Hai VM `sql1` (10.20.0.11), `sql2` (10.20.0.12) trên mạng libvirt `sql-net` (NAT 10.20.0.0/24) của host2. Không thuộc cụm Talos, không Argo CD.

Chỉ bật khi cụm K8s đã tắt (`~/bin/talos-cluster-stop.sh`), vì mỗi VM 2,5 GiB RAM.

## Chuẩn bị (một lần, trên host2)

1. Chép thư mục này lên host2: `scp -r host2/sqlserver-ag kvm-host2:~/sqlserver-ag-scripts` (từ laptop).
2. Tạo file mật khẩu, không vào repo:
   `mkdir -p ~/sqlserver-ag && cp ~/sqlserver-ag-scripts/secrets.env.example ~/sqlserver-ag/secrets.env && chmod 600 ~/sqlserver-ag/secrets.env`, rồi sửa 3 mật khẩu.

Script tự tạo khoá `~/sqlserver-ag/id_ed25519` để host2 SSH vào VM (user `ubuntu`); khoá trong `~/.ssh/authorized_keys` của host2 cũng được đưa vào VM.

## Các bước

| Bước | Lệnh (trên host2) | Kiểm |
|---|---|---|
| 1 | `./01-net-vm.sh` | in hostname + IP mỗi VM, `sql1-to-sql2 ok` |
| 2 | `./02-install-sql.sh` (hoặc `./02-install-sql.sh sql1`) | `hadr = 1`, edition Developer |
| 3 | `./03-ag.sh` | hai bên `SYNCHRONIZED`; ghi ở primary, đọc được ở secondary |
| 4 | `./04-failover.sh sql2` | `sql2` PRIMARY, số dòng `probe` không đổi; in thời gian đổi vai |
| 4b | `./04-failover.sh sql1` | đưa vai về `sql1` |
| 5 chuẩn bị | `./01-net-vm.sh sql3 && ./02-install-sql.sh sql3` | sql3 10.20.0.13, Express |
| 5a | `./06-ag-external.sh` | `ag1` kiểu EXTERNAL, sql3 CONFIGURATION_ONLY, hai bên `SYNCHRONIZED` |
| 5b | `./07-pacemaker.sh` | `pcs status`: ag_cluster Promoted ở primary, virtualip 10.20.0.20 cùng node |
| 5c | `./08-auto-failover-test.sh` | in thời gian listener gián đoạn; primary cũ về SECONDARY SYNCHRONIZED |
| kiểm | `./check.sh --no-write` | chỉ đọc |
| tắt | `./stop.sh` | `virsh shutdown`, không xoá |
| gỡ | `./05-remove.sh --yes` | xoá VM, đĩa, `sql-net`; giữ ảnh gốc |

Failover với `CLUSTER_TYPE = NONE` chỉ có lệnh `FORCE_FAILOVER_ALLOW_DATA_LOSS`. Theo cách Microsoft hướng dẫn cho failover có kế hoạch, script đặt `REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 1`, hạ primary cũ xuống secondary trước, rồi mới force trên máy mới, cuối cùng `SET HADR RESUME` ở máy cũ, nên không mất dữ liệu. Khi primary cũ chết hẳn: `./04-failover.sh sql2 --down`, sau đó `./04-failover.sh rejoin sql1`.

Mật khẩu chỉ đi qua stdin của SSH (biến `SQLCMDPASSWORD`, `:setvar`), không nằm trên dòng lệnh. Certificate chép sql1 -> sql2 qua pipe, không lưu ở host2.

## Bước 5 (Pacemaker)

Thiết kế ở `docs/ke-hoach-db-ha.md` mục 7.9. Cần thêm `PACEMAKER_PASSWORD`, `HACLUSTER_PASSWORD` vào `secrets.env` (xem `secrets.env.example`). Sau bước 5 không dùng `04-failover.sh` nữa (chỉ cho AG kiểu NONE); failover có kế hoạch: `sudo pcs resource move ag_cluster-clone sql2 --promoted` trên một VM. STONITH tắt (lab), rủi ro ghi ở 7.9.
