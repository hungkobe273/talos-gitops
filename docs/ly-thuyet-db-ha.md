# Ghi chú lý thuyết: CSDL quan hệ, replication, failover, SQL Server AG, Redis

Người viết: Hưng, 09/12/2026. Đi kèm `ke-hoach-db-ha.md` (kế hoạch) và manifest `platform/redis`, `platform/redis-cluster`.

## 1. CSDL quan hệ (RDBMS)

- Dữ liệu là các bảng (hàng, cột), quan hệ giữa bảng bằng khoá chính/khoá ngoại, truy vấn bằng SQL.
- Giao dịch ACID: Atomicity (hết hoặc không), Consistency (ràng buộc luôn đúng), Isolation (các mức
  READ COMMITTED, REPEATABLE READ...), Durability (đã commit thì không mất, nhờ ghi log trước: redo log
  InnoDB, transaction log SQL Server, WAL PostgreSQL).
- MySQL (InnoDB) và SQL Server đều ghi log thay đổi; replication chính là gửi log này sang máy khác rồi phát lại.

## 2. Replication

| Kiểu | Cách chạy | Mất dữ liệu khi primary chết (RPO) | Độ trễ ghi |
|---|---|---|---|
| Bất đồng bộ (async, mặc định MySQL) | Primary commit xong mới gửi binlog; replica nhận và phát lại sau | Có thể mất các giao dịch replica chưa nhận | Thấp nhất |
| Bán đồng bộ (semisync, plugin `rpl_semi_sync_source`) | Primary chờ **ít nhất 1 replica xác nhận đã nhận** (ghi relay log) rồi mới trả OK cho client; quá `rpl_semi_sync_source_timeout` thì tự rơi về async | Gần 0 khi còn semisync | Thêm 1 vòng mạng |
| Group Replication / InnoDB Cluster | Các node đồng thuận (giao thức kiểu Paxos) trên mỗi giao dịch; cần đa số (3 node chịu mất 1); single-primary hoặc multi-primary; MySQL Shell + Router lo failover cho client | 0 khi còn đa số | Cao hơn, nhạy với mạng |

**GTID** (Global Transaction ID, dạng `server_uuid:số`): mỗi giao dịch có một ID toàn cục. Replica biết mình
đã có những GTID nào (`gtid_executed`) nên chỉ cần `SOURCE_AUTO_POSITION=1`, không phải tìm tên file binlog
và vị trí. Lợi ích chính khi failover: trỏ replica sang primary mới là xong. Rủi ro: *errant transaction*,
giao dịch ghi thẳng vào replica (có GTID của replica) mà primary không có; khi replica đó được promote thì
các node khác thiếu giao dịch này. Phòng bằng `super_read_only=ON` trên replica.

**Failover**: phát hiện primary chết, chọn replica mới nhất, promote (tắt read-only, ngừng replication),
trỏ các replica khác và client sang nó, rào (fence) primary cũ để nó không nhận ghi nữa (tránh split-brain).
Hai số đo: **RTO** (bao lâu thì ghi lại được) và **RPO** (mất bao nhiêu dữ liệu). Làm tay (bài MySQL của lab),
hoặc tự động bằng công cụ: Orchestrator, MySQL Router + InnoDB Cluster, operator trên K8s; với Redis là Sentinel.

Tài liệu:
- MySQL 8.4 Replication: https://dev.mysql.com/doc/refman/8.4/en/replication.html
- GTID: https://dev.mysql.com/doc/refman/8.4/en/replication-gtids-concepts.html
- Semisync: https://dev.mysql.com/doc/refman/8.4/en/replication-semisync.html
- Group Replication: https://dev.mysql.com/doc/refman/8.4/en/group-replication.html
- InnoDB Cluster: https://dev.mysql.com/doc/mysql-shell/8.4/en/mysql-innodb-cluster.html

## 3. SQL Server Always On Availability Group

- **AG**: nhóm database được sao chép từ 1 primary replica sang tối đa 8 secondary (bản Enterprise; Standard chỉ có
  *Basic AG* 2 replica, 1 database). Mỗi secondary chọn commit **đồng bộ** (primary chờ secondary ghi log
  xuống đĩa, failover không mất dữ liệu) hoặc **bất đồng bộ** (xa, chấp nhận mất). Secondary có thể cho đọc
  (readable secondary). **Listener**: tên/IP ảo luôn trỏ primary. Dữ liệu đi qua *database mirroring endpoint*
  (cổng 5022), xác thực giữa replica bằng chứng chỉ trên Linux.
- Trên Windows, AG dựa vào Windows Server Failover Cluster (WSFC) để phát hiện lỗi và failover tự động.
  Trên Linux không có WSFC: `CLUSTER_TYPE = EXTERNAL` dùng **Pacemaker** (failover tự động), hoặc
  `CLUSTER_TYPE = NONE` (chỉ read-scale, failover bằng tay, có thể mất dữ liệu).
- **Vì sao không chạy trên cụm lab**:
  1. RAM: Microsoft yêu cầu tối thiểu 2 GB mỗi instance, AG cần ít nhất 2–3 instance; w1, w2 chỉ còn khoảng 0,8–1 GB request trống.
  2. Kubernetes không có Pacemaker; failover tự động trên K8s cần DH2i DxOperator/DxEnterprise (thương mại).
     Operator AG của Microsoft (preview 2019) đã bỏ. Tự dựng `CLUSTER_TYPE = NONE` thì không có failover tự động,
     tức không phải HA thật.
  3. Giấy phép: bản Developer miễn phí chỉ cho dev/test (lab dùng được, nhưng không đại diện cho production).
  Nên lab học AG ở mức tài liệu và chạy thử trên laptop bằng Docker.

Tài liệu:
- AG tổng quan: https://learn.microsoft.com/en-us/sql/database-engine/availability-groups/windows/overview-of-always-on-availability-groups-sql-server
- AG trên Linux: https://learn.microsoft.com/en-us/sql/linux/sql-server-linux-availability-group-overview
- Read-scale AG (CLUSTER_TYPE NONE): https://learn.microsoft.com/en-us/sql/linux/sql-server-linux-availability-group-configure-rs
- Yêu cầu hệ thống SQL Server trên Linux: https://learn.microsoft.com/en-us/sql/linux/sql-server-linux-setup
- Container SQL Server: https://learn.microsoft.com/en-us/sql/linux/quickstart-install-connect-docker

## 4. Redis

### 4.1 Persistence

| | RDB (snapshot) | AOF (append only file) |
|---|---|---|
| Cách làm | `fork()` rồi ghi toàn bộ dữ liệu ra `dump.rdb` theo lịch `save` hoặc `BGSAVE` | Ghi mỗi lệnh ghi vào file; định kỳ rewrite cho gọn |
| Mất khi crash | Mọi thay đổi từ lần snapshot cuối (phút) | `appendfsync everysec`: khoảng 1 s; `always`: gần 0 nhưng chậm |
| File / khởi động | Nhỏ, nạp nhanh, tiện backup | Lớn hơn, nạp chậm hơn |
| Lưu ý | `fork` cần RAM cho copy-on-write: limit phải lớn hơn `maxmemory` | Ghi đĩa liên tục |

Thường bật cả hai (lab: AOF `everysec` + RDB). Cache thuần thì có thể tắt hết.

### 4.2 Sentinel và Cluster

| | Sentinel | Cluster |
|---|---|---|
| Dữ liệu | Toàn bộ trên 1 master, replica là bản sao | Chia 16384 hash slot cho nhiều master |
| Phát hiện lỗi | Tiến trình sentinel riêng (≥ 3, quorum) | Chính các node qua cluster bus (cổng +10000) |
| Client | Hỏi sentinel lấy master (`SENTINEL get-master-addr-by-name`) | Client cluster-aware, xử lý `MOVED`/`ASK`; lệnh nhiều key cần cùng slot (hash tag `{...}`) |
| Mở rộng | Đọc (thêm replica) | Ghi và dung lượng (thêm master, chuyển slot) |
| Tối thiểu | 1 master + 1 replica + 3 sentinel | 3 master + 3 replica |
| Database số | Có `SELECT 0..15` | Chỉ db 0 |

**Khi nào dùng**: dữ liệu vừa RAM một máy và tải ghi một máy chịu được, cần HA: Sentinel (đơn giản, mọi lệnh
chạy được). Dữ liệu lớn hơn một máy hoặc cần nhiều ghi: Cluster. Cả hai đều replication bất đồng bộ, nên
failover có thể mất ghi gần nhất (giảm bằng `min-replicas-to-write`, `WAIT`). Cluster cần 3 miền lỗi cho 3
master: lab chỉ có w1, w2, cp1 trên cùng host2 nên chỉ chống lỗi pod/VM.

Tài liệu:
- Persistence: https://redis.io/docs/latest/operate/oss_and_stack/management/persistence/
- Replication: https://redis.io/docs/latest/operate/oss_and_stack/management/replication/
- Sentinel: https://redis.io/docs/latest/operate/oss_and_stack/management/sentinel/
- Cluster tutorial: https://redis.io/docs/latest/operate/oss_and_stack/management/scaling/
- Cluster spec: https://redis.io/docs/latest/operate/oss_and_stack/reference/cluster-spec/
- Image chính thức: https://hub.docker.com/_/redis
