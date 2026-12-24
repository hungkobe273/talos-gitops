# Khôi phục MySQL lab

Soạn 24/12/2026. Trạng thái: script đã thử trên laptop (cặp MySQL 8.4.13 bằng Docker), **chưa diễn tập trên cụm**.

## Chọn cách nào

| Tình huống | Cách |
|---|---|
| Một pod chết, dữ liệu còn | Không khôi phục. Pod tự tạo lại, hoặc `promote.sh` rồi `replicate.sh` |
| Lỡ `DROP`, `DELETE`, `UPDATE` sai (replica cũng sai theo) | Mục 1 |
| Mất dữ liệu cả hai pod | Mục 2 |
| Chỉ kiểm backup còn nạp được | `restore-drill.sh` |

Đừng đổ thẳng file dump vào primary đang chạy. Dump đặt `GTID_PURGED`, trùng GTID đang có nên lệnh dừng ngay. Ép chạy tiếp thì dump tắt ghi binlog, phần nạp vào không sang replica.

## 1. Lỡ xoá hoặc sửa sai

`platform/mysql/restore-primary.sh` dựng một pod phụ từ dump, cho nó nhân bản từ primary để lấy hết dữ liệu ghi sau lúc dump, trừ đúng giao dịch hỏng. Xem kết quả trên pod phụ rồi mới ghi đè database `lab`. User và mật khẩu không đổi.

Dump nằm ở `~/talos-kvm/mysql-backups/`, phải có **trước** lúc xảy ra lỗi. Binlog chỉ giữ 3 ngày, nên chỉ dump trong khoảng đó mới lấy lại được dữ liệu sau lúc dump. Làm sớm.

1. Tìm GTID của giao dịch hỏng (chỉ đọc). Mỗi dòng gồm file binlog, GTID, loại lệnh, tên bảng:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/restore-primary.sh events | tail -30'
```

2. Dựng pod phụ, chưa đụng primary. Thay `<dump>` và `<gtid>`; nhiều giao dịch thì cách nhau dấu phẩy:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/restore-primary.sh prepare ~/talos-kvm/mysql-backups/<dump> --skip <gtid>; date +%T'
```

   Script in số dòng và checksum từng bảng ở primary và ở pod phụ. Không lấy lại được binlog thì thay `--skip <gtid>` bằng `--to-dump`: dữ liệu về đúng lúc dump, **mọi thứ ghi sau đó mất**.

3. Kiểm dữ liệu trên pod phụ:

```bash
ssh kvm-host2 'bash ~/talos-gitops/platform/mysql/restore-primary.sh sql "SELECT COUNT(*), MAX(ts) FROM lab.t"'
```

4. Ghi đè. Trong lúc này client đọc được nhưng không ghi được, và có vài giây thiếu bảng. Trên laptop mất 7 giây, trên HDD sẽ lâu hơn:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/restore-primary.sh apply; date +%T'
```

   Đạt khi có dòng `PASS`: primary và replica cùng checksum với pod phụ.

5. Dọn pod phụ:

```bash
ssh kvm-host2 'bash ~/talos-gitops/platform/mysql/restore-primary.sh cleanup'
```

**Khi `apply` lỗi:**

- `FAIL: nothing was overwritten`: chưa đổi gì, ghi đã mở lại.
- `FAIL: ... stays read-only`: đang dở, primary cố ý ở chế độ chỉ đọc. Sửa nguyên nhân rồi chạy lại `apply`, hoặc quay về trạng thái trước đó bằng `rollback <file>` (đường dẫn script đã in ra).
- `CHECK: ... replica`: primary đã đúng và đã mở ghi, còn replica chưa theo kịp. Xem `SHOW REPLICA STATUS`.

Các bản lưu `before-*.sql.gz` ở `~/talos-kvm/mysql-restore-work/` không tự xoá.

**Giới hạn:**

- Bỏ một giao dịch mà giao dịch sau phụ thuộc vào nó thì pod phụ có thể dừng nhân bản; `prepare` sẽ báo lỗi, primary không đổi.
- `events` không in thời gian. Dò theo thứ tự và tên bảng.
- View trỏ tới bảng đã mất làm `mysqldump` hỏng. `restore-primary.sh` xử lý được, nhưng backup 16:45 thì chỉ in `WARN` và bỏ bản dump ngày đó. Hiện `lab` không có view.

## 2. Mất dữ liệu cả hai pod

Hai pod đã được tạo lại với PV trống, mysqld đã sẵn sàng (Ready), mật khẩu trong Vault vẫn là mật khẩu lúc dump. Lệnh này **xoá sạch dữ liệu hiện có** của cả hai pod, chỉ dùng khi chúng trống:

```bash
ssh kvm-host2 'date +%T; export KUBECONFIG=~/talos-kvm/kubeconfig; set -o pipefail; dump=$(ls -t ~/talos-kvm/mysql-backups/mysql-*.sql.gz | head -1); echo $dump; for p in mysql-0 mysql-1; do { echo "RESET BINARY LOGS AND GTIDS;"; zcat $dump; echo "FLUSH LOCAL PRIVILEGES;"; } | kubectl -n mysql exec -i $p -c mysql -- sh -c "MYSQL_PWD=\$MYSQL_ROOT_PASSWORD mysql -uroot" && echo "$p nap xong"; done; sh ~/talos-gitops/platform/mysql/replicate.sh mysql-0 mysql-1; date +%T'
```

Phải nạp cả hai pod: primary mới không còn binlog cũ, nên replica trống không tự lấy được phần trong dump. Đạt khi `Replica_IO_Running` và `Replica_SQL_Running` đều `Yes`, số dòng `lab.t` hai bên bằng nhau. Dữ liệu sau lúc dump mất hẳn.

`FLUSH LOCAL PRIVILEGES` chứ không phải `FLUSH PRIVILEGES`: lệnh sau ghi vào binlog và tạo GTID thừa trên replica (gặp lúc thử 24/12).

## 3. Diễn tập trên cụm

Khoảng 10 phút, dữ liệu lab. Cần w1 hoặc w2 còn 320Mi request.

1. Tạo dump mới: `~/bin/mysql-lab-backup.sh` trên host2.
2. Ghi thêm vài dòng, rồi xoá nhầm có chủ đích:

```bash
ssh kvm-host2 'date +%T; echo "INSERT INTO t(ts,src) VALUES(NOW(3),\"sau-dump\"),(NOW(3),\"sau-dump\"); DELETE FROM t WHERE id<=50; SELECT COUNT(*) FROM t;" | kubectl --kubeconfig ~/talos-kvm/kubeconfig -n mysql exec -i mysql-0 -c mysql -- sh -c "MYSQL_PWD=\$MYSQL_ROOT_PASSWORD mysql -uroot lab"'
```

3. Làm mục 1. Đúng thì số dòng bằng lúc dump cộng 2.
