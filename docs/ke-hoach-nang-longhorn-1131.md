# Kế hoạch nâng Longhorn 1.13.0 lên 1.13.1

Soạn 22/12/2026. **Đã làm bước 1–5 ngày 22/12 (10:54–11:22)**, còn bước 7 sáng 23/12. Bước 6: ignore libexpat1 và uv chỉ bỏ sau bước 7, vì instance-manager và engine-image 1.13.0 còn chạy nên vẫn bị quét.

## Vì sao nâng

- Sửa lỗi mất dữ liệu V1 (cụm chỉ dùng V1): ghi không căn 4 KiB khi replica đang rebuild ([#14447](https://github.com/longhorn/longhorn/issues/14447)), rebuild nhanh bỏ sót snapshot ([#14096](https://github.com/longhorn/longhorn/issues/14096)). Cụm tắt bật mỗi ngày nên rebuild có thể xảy ra bất cứ lúc nào.
- Sửa instance-manager panic khi rebuild ([#14251](https://github.com/longhorn/longhorn/issues/14251)) và treo lúc login iSCSI ([#13606](https://github.com/longhorn/longhorn/issues/13606)).
- Trivy 22/12 (DB 01:12 UTC): 1.13.1 hết libexpat1, uv và grpc-gateway (csi-resizer 2.3.1). Còn samba `SUSE-SU-2026:6029-1`, giữ ignore tới 31/01/2027.

## Hiện trạng (22/12, 10:34)

3 volume, đều `attached healthy`, 2 replica (w1, w2): `data-vault-0`, `audit-vault-0`, `grafana-longhorn`. Đĩa trống 18,7/19,9 GiB mỗi worker. **Không có backup target của Longhorn**: đường lùi cho Vault là raft snapshot, volume Grafana không có bản sao riêng ngoài 2 replica.

So `helm template` 1.13.0 và 1.13.1 với values hiện tại: đổi image, bỏ rule TCP/3260 trong NetworkPolicy của instance-manager (chart 1.13.1 ghi mặc định không ảnh hưởng vì initiator cùng node), CRD thêm trường. Không setting nào đổi.

## Rủi ro

- **Longhorn không hỗ trợ hạ phiên bản.** Khi longhorn-manager 1.13.1 đã chạy thì không quay về 1.13.0; hỏng thì sửa tiếp hoặc dựng lại từ backup.
- Engine đổi riêng từng volume (`concurrent-automatic-engine-upgrade-per-node-limit` = 0), nên nâng manager không đụng volume đang chạy. Làm Grafana trước, Vault sau.
- HDD chung: kéo khoảng 12 image trên 2 worker. Không làm lúc cold start hay lúc image-scan (09:45).

## Các bước (khoảng 45 phút, bắt đầu trước 14:30 để xong trước 15:30)

1. Kiểm trước: 4 node Ready, 3 volume `healthy`, Vault unsealed, app longhorn Synced/Healthy.
2. Backup: `~/bin/vault-snapshot.sh` và `~/bin/talos-etcd-backup.sh`, xem file mới có dung lượng khác 0.
3. Git: `targetRevision: 1.13.1` trong `argocd-apps/longhorn.yaml`, sửa ghi chú phiên bản trong `platform/longhorn/values.yaml`, push. Đợi longhorn-manager, driver, CSI và engine image `v1.13.1` sẵn sàng trên cả hai worker, 3 volume vẫn `healthy`.
4. Đổi engine (live) volume Grafana sang `v1.13.1` trong Longhorn UI (Upgrade Engine). Đợi `healthy`, mở Grafana.
5. Đổi engine `audit-vault-0`, rồi `data-vault-0`, mỗi cái đợi `healthy`. Kiểm Vault unsealed, store ESO Valid.
6. Dọn: bỏ `SUSE-SU-2026:4619-1` và `GHSA-hq85-5cpj-mr62` khỏi trivyignore, bỏ `csi-resizer` khỏi mục `CVE-2026-37236`; đổi mốc trong `host2/bin/talos-upstream-check.sh` sang v1.13.1.
7. instance-manager 1.13.0 còn giữ tới khi volume detach. Lần tắt 16:50 detach hết, sáng hôm sau kiểm chỉ còn instance-manager 1.13.1 rồi mới chạy image-scan xác nhận (trước đó image cũ vẫn bị quét).

## Dừng và xử lý

- Bước 3 lỗi: volume đang gắn vẫn chạy bằng engine cũ. Không hạ chart; đọc log longhorn-manager, sửa tiến.
- Bước 4 lỗi: dừng, chưa đụng Vault. Đổi engine Grafana về `v1.13.0` khi engine image cũ còn.
- Vault hỏng dữ liệu: khôi phục snapshot ở bước 2 theo `docs/khoi-phuc-tham-hoa.md`.
