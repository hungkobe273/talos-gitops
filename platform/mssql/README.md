# SQL Server 2022 Developer trên w3 (1 instance, không HA)

Trạng thái 17/12/2026: **đã đăng ký Argo CD** (`argocd-apps/mssql.yaml`, không tự sync, Hưng sync tay). Mục "Apply" bước 2 không dùng nữa.
Mục đích: cho thấy SQL Server chạy được trên Kubernetes của lab. Không phải HA: AG cần ít nhất 2 instance
và failover tự động trên K8s cần phần mềm thương mại (xem `docs/ly-thuyet-db-ha.md` mục 3).

## Thành phần

| Đối tượng | Giá trị |
|---|---|
| Image | `mcr.microsoft.com/mssql/server:2022-CU27-ubuntu-22.04` (2,34 GB, pull lần đầu trên w3) |
| Đặt ở | **w3** cố định (nodeAffinity hostname + toleration `cloud=gcp`) |
| RAM | request 1 GiB (22/12, trước 2 GiB), limit 2,5 GiB, `MSSQL_MEMORY_LIMIT_MB=1792` |
| CPU | request 250m |
| Đĩa | PVC 4Gi `local-path-retain` trên w3, mount `/var/opt/mssql` |
| Mật khẩu `sa` | Vault `kv/mssql/mssql` key `sa_password`, ExternalSecret `mssql-auth` |
| Truy cập | Service ClusterIP `mssql.mssql:1433`, không mở ra ngoài |
| securityContext | uid 10001, drop ALL + `NET_BIND_SERVICE` (PSA restricted cho phép) |

Vì sao w3: SQL Server cần tối thiểu 2 GB; w1, w2 chỉ còn khoảng 0,8–1 GiB request trống, w3 còn khoảng 4,7 GiB (đo 09:04).
Đổi lại:
- w3 tắt ngoài giờ 08:15–17:15 và mất kết nối khi jenkins-1 tắt: ngoài giờ pod kẹt `Terminating`/`Unknown` trên node NotReady (StatefulSet không tạo lại tới khi w3 lên), Argo CD báo Degraded; w3 lên lại thì pod tự chạy. Không sao với app này.
- Dữ liệu nằm trên đĩa w3 (local-path): mất VM w3 là mất dữ liệu. Chỉ dùng dữ liệu thử, không backup.
- Job `image-scan` sẽ quét image này mỗi sáng; image lớn, có thể báo CVE của Ubuntu. Gỡ xong thì hết.

## Đưa vào Argo CD (thay cho `kubectl apply -k`)

`argocd-application.yaml` là Application `mssql` viết sẵn, **chưa đăng ký** (ngoài `argocd-apps/`, không có trong
kustomization). Khi muốn chạy: tạo mật khẩu Vault (bước 1 dưới), rồi
`git mv platform/mssql/argocd-application.yaml argocd-apps/mssql.yaml`, commit, push; root app tạo Application `mssql`
không tự sync, Hưng sync tay lúc w3 đang bật. Gỡ: xoá `argocd-apps/mssql.yaml` rồi xoá namespace và PV như mục Gỡ
(Application không có finalizer, giống mysql). Nếu đi đường Argo CD thì bỏ qua bước 2 (`kubectl apply -k`).

## Apply (Hưng chạy, CHANGE; giờ w3 đang bật, sau khi session MySQL xong)

1. Mật khẩu trong Vault:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; cd ~/talos-gitops && git pull -q --rebase && sh platform/vault/run-configure.sh mssql-secrets.sh'
```

2. Apply:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; cd ~/talos-gitops && kubectl apply -k platform/mssql && kubectl -n mssql get externalsecret,secret'
```

3. Chờ pull image (vài phút) và Ready:

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n mssql get pods -o wide; kubectl -n mssql get events --sort-by=.lastTimestamp | tail -5'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n mssql logs mssql-0 | grep -E "Developer Edition|ready for client|Permission denied|error" | head'
```

## Thử

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n mssql exec mssql-0 -- sh -c "SQLCMDPASSWORD=\"\$MSSQL_SA_PASSWORD\" /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -W -Q \"SELECT @@VERSION; CREATE DATABASE labdb; \""'
```

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; kubectl -n mssql exec mssql-0 -- sh -c "SQLCMDPASSWORD=\"\$MSSQL_SA_PASSWORD\" /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -d labdb -W -Q \"CREATE TABLE t(id INT IDENTITY PRIMARY KEY, ts DATETIME2 DEFAULT SYSDATETIME()); INSERT INTO t DEFAULT VALUES; SELECT COUNT(*) FROM t;\""; kubectl top pod -n mssql'
```

Thử pod tạo lại giữ dữ liệu: `kubectl -n mssql delete pod mssql-0`, chờ Ready, chạy lại `SELECT COUNT(*) FROM labdb.dbo.t`
(đo thời gian khởi động lại, kể cả recovery).

## Kết nối từ laptop (SSMS)

Đường ống tạm, chỉ nghe ở localhost hai đầu, đóng cửa sổ là mất (`-t` để kubectl trên host2 tắt theo):

```powershell
ssh -t -L 14331:127.0.0.1:14331 kvm-host2 'kubectl -n mssql port-forward pod/mssql-0 14331:1433 --address 127.0.0.1'
```

SSMS: Server name `tcp:127.0.0.1,14331` (không dùng `localhost`), SQL Server Authentication `sa`, tick Trust server certificate.

## Gỡ

```bash
ssh -o BatchMode=yes kvm-host2 'date +%T; cd ~/talos-gitops && kubectl delete -k platform/mssql; kubectl get pv | grep mssql/'
```

Xoá PV `Released` còn lại (`kubectl delete pv <tên>`) và thư mục PV trên w3; Vault `vault kv metadata delete kv/mssql/mssql`.
