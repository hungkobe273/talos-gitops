# Khôi phục MySQL lab

Soạn 24/12/2026. Trạng thái: mục 1 đã diễn tập trên cụm 24/12, PASS (`DELETE` sai 50 dòng, lấy lại đủ kể cả 2 dòng ghi sau dump). Sau đó script được sửa theo audit; bản hiện tại đã chạy lại mục 1 trên cụm 25/12, PASS, và chạy `apply` lần hai thì bị từ chối. Mục 2b (mất một pod, `restore-empty.sh one`) đã diễn tập trên cụm 28/12, PASS: 2 phút 14 giây từ lúc mất volume tới khi replica đủ dữ liệu. Mục 2a (mất cả hai pod, `both`) mới thử với MySQL 8.4.13 bằng Docker trên laptop, **chưa chạy trên cụm**.

## Chọn cách nào

| Tình huống | Cách |
|---|---|
| Một pod chết, dữ liệu còn | Không khôi phục. Pod tự tạo lại, hoặc `promote.sh` rồi `replicate.sh` |
| Lỡ `DROP`, `DELETE`, `UPDATE` sai (replica cũng sai theo) | Mục 1 |
| Một pod mất dữ liệu (PV trống), pod kia còn | Mục 2b |
| Mất dữ liệu cả hai pod | Mục 2a |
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

4. Ghi đè. Dừng trước mọi client ghi bằng `root` (ví dụ `writer.sh`): root không bị chặn trong lúc nạp. Client thường vẫn đọc được nhưng không ghi được, và có vài giây thiếu bảng. Trên cụm mất 5 giây (24/12) và 8 giây (25/12, script đã sửa) với khoảng 530 dòng; dữ liệu nhiều hơn sẽ lâu hơn:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/restore-primary.sh apply; date +%T'
```

   Đạt khi có dòng `PASS`: primary và replica cùng checksum với pod phụ.

5. Dọn pod phụ:

```bash
ssh kvm-host2 'bash ~/talos-gitops/platform/mysql/restore-primary.sh cleanup'
```

**Khi `apply` hoặc `rollback` lỗi:**

- `FAIL: nothing was overwritten`: chưa đổi gì, ghi được mở lại. Sửa nguyên nhân rồi chạy lại.
- `FAIL: ... stays read-only`: đang dở, primary cố ý ở chế độ chỉ đọc. Sửa nguyên nhân rồi chạy lại đúng lệnh đó, hoặc `rollback <file>` (script in sẵn đường dẫn). Pod bị tạo lại và mất nhãn `db-role` thì script tự nhận ra primary, không cần gắn tay.
- `FAIL: could not open writes`: dữ liệu đã đúng nhưng primary còn chỉ đọc. Khi pod trả lời lại thì chạy `cleanup`, lệnh này mở ghi.
- `CHECK: ... replica`: primary đã đúng và đã mở ghi, còn replica chưa theo kịp. Sửa replica (`SHOW REPLICA STATUS`), **không khôi phục lại lần nữa**. Nếu trước đó đã promote pod kia, primary cũ có giao dịch riêng nên đừng nối lại bằng `replicate.sh`: làm trống PV của nó rồi theo mục 2b.
- Đứt ssh giữa chừng: script vẫn chạy tiếp trên host2. Xem `~/talos-kvm/mysql-restore-work/log`, đừng chạy lại khi chưa xong.

Quay về trước lúc `apply`: `rollback <file before-...>`. Dữ liệu ghi sau `apply` sẽ rời khỏi `lab`; script lưu lại thành `before-rollback-*.sql.gz` và in số dòng trước, sau. Muốn lấy lại nội dung đã khôi phục sau khi `rollback`: `rollback <file new-...>`, đừng `prepare` lại từ dump cũ vì binlog giờ có cả lần `rollback` đó. Các bản lưu ở `~/talos-kvm/mysql-restore-work/` không tự xoá.

**Giới hạn:**

- Bỏ một giao dịch mà giao dịch sau phụ thuộc vào nó thì pod phụ có thể dừng nhân bản; `prepare` sẽ báo lỗi, primary không đổi.
- `events` không in thời gian. Dò theo thứ tự và tên bảng.
- Dump lấy từ replica, nơi MySQL tắt mọi event. Sau khôi phục script in tên các event cần `ALTER EVENT ... ENABLE`. Hiện `lab` không có event.
- View trỏ tới bảng đã mất làm `mysqldump` hỏng. `restore-primary.sh` xử lý được trên primary; nếu pod phụ cũng có view đó thì `apply` dừng, chưa đổi gì, và chỉ cách xoá view trên pod phụ. Backup 16:45 thì lưu bản thiếu view đó thành `partial-mysql-*.sql.gz` và báo Telegram; gói offsite vẫn dùng bản đủ gần nhất. Hiện `lab` không có view.

## 2. Pod mất dữ liệu (PV trống)

Pod đã được tạo lại, Ready, mật khẩu trong Vault vẫn là mật khẩu lúc dump. `platform/mysql/restore-empty.sh` từ chối pod còn bảng trong `lab` và dump không có bảng nào của `lab`.

1. Chọn dump. Lấy bản trước lúc hỏng, đừng mặc định bản mới nhất:

```bash
ssh kvm-host2 'ls -lt ~/talos-kvm/mysql-backups/'
```

2a. **Mất cả hai pod.** Dữ liệu sau lúc dump mất hẳn. Phải nạp cả hai vì primary mới không có binlog cũ cho replica trống:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/restore-empty.sh both ~/talos-kvm/mysql-backups/<dump>; date +%T'
```

2b. **Chỉ mất một pod.** Không mất dữ liệu: pod trống nạp dump rồi tự lấy phần còn lại từ pod kia. Dump phải trong 3 ngày. Nếu pod mất dữ liệu là primary thì chạy `promote.sh <pod còn dữ liệu>` **trước tiên**, kẻo pod trống được nhận làm primary:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/restore-empty.sh one ~/talos-kvm/mysql-backups/<dump> <pod trống>; date +%T'
```

Bị ngắt giữa chừng thì chạy lại đúng lệnh đó. Đạt khi `Replica_IO_Running` và `Replica_SQL_Running` đều `Yes`, số dòng hai pod in ở cuối bằng nhau.

## 3. Diễn tập trên cụm

Khoảng 10 phút, dữ liệu lab. Cần w1 hoặc w2 còn 320Mi request.

1. Gây lỗi có chủ đích: tạo dump mới, ghi thêm 2 dòng, xoá 50 dòng cũ nhất. Script in sẵn lệnh `prepare` cho bước sau:

```bash
ssh kvm-host2 'cd ~/talos-gitops && git pull -q --rebase && bash platform/mysql/drill-wrong-delete.sh'
```

2. Làm mục 1 từ bước `prepare`. Đúng thì số dòng bằng lúc dump cộng 2.

**Mất volume của replica (mục 2b)**, khoảng 3 phút. Script tự kiểm điều kiện, làm trống replica, chạy `restore-empty.sh one` rồi so hai pod:

```bash
ssh kvm-host2 'date +%T; bash ~/talos-gitops/platform/mysql/drill-empty-replica.sh; date +%T'
```

PV cũ còn lại ở trạng thái Released, dữ liệu vẫn nằm trên đĩa của worker; xoá tay khi không cần nữa.
