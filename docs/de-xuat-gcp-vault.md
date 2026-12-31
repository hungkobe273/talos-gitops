# Đề xuất: Google Cloud sau trial và cách mở khoá Vault

Soạn 25/12/2026. Trạng thái: **đề xuất**. Chưa đổi gì ở GCP. **Phần Vault đã làm xong 28/12/2026** (mục 3). Phần GCP chốt trong tuần 04/01/2027; số đo RAM và đĩa cập nhật 28/12 (mục 5).

**Cập nhật 31/12/2026: nghiêng về rời GCP (hướng D).** Ngày 30/12 mentor cho biết công ty đã dựng một cụm Talos test mới, có thể bỏ phần GCP và chuyển sang đó.

- **Tạm hoãn mua thanh RAM 16 GB** cho host2: nếu workload sang cụm mới thì không cần dồn pod của w3 về w1, w2 nữa.
- **Chưa xoá gì trên GCP.** Còn chờ phạm vi, quyền, tài nguyên và những gì đã cài sẵn ở cụm mới.
- Bảng app và thứ tự chuyển: [ke-hoach-chuyen-cum.md](ke-hoach-chuyen-cum.md).
- **Phương án lùi:** tới 15/01 chưa có quyền vào cụm mới thì dump rồi bỏ ba database lab, để pod của w3 vừa hai worker (dư 177 MiB theo phép xếp thử 28/12, rất sát).
- Dù theo hướng nào, **phải gỡ drop-in `35-gcs.conf` trên host2 trước khi GCS dừng** (hết trial 22/01), nếu không backup 16:45 lỗi và cụm không tự tắt.

## 1. Kết luận

Đây là hai quyết định riêng, nên tách ra:

1. **Vault: đã chuyển từ khoá GCP KMS sang Shamir 28/12, host2 tự mở khoá.** Vault không còn phụ thuộc GCP hay Internet để mở khoá; bật lạnh 29/12 đã tự mở khoá đạt.
2. **GCP: mặc định là rời, không Upgrade**, đúng như kế hoạch w3 ban đầu. Muốn giữ thì nên giữ bản cắt bớt (hướng B, khoảng 42 USD/tháng), và cần chủ thẻ thanh toán đồng ý.

Khó nhất khi rời là RAM: mất w3 thì hai worker còn lại không đủ chỗ nếu giữ nguyên mọi thứ (mục 5).

## 2. Điều gì xảy ra ngày 22/01/2027

Trial hết khi tiêu hết 300 USD hoặc sau 90 ngày [1]. Ngày giờ chính xác xem ở Billing trong Console.

| Mốc | Việc xảy ra |
|---|---|
| Hết trial, không Upgrade | Billing tắt, mọi tài nguyên tạo trong trial bị dừng; dữ liệu Compute Engine bị đánh dấu xoá [1] |
| 30 ngày sau đó (tới khoảng 21/02) | Upgrade trong thời gian này thì **có thể** lấy lại được, Google không cam kết [1] |
| Sau 30 ngày | Tài nguyên bị xoá hẳn [1] |

- Không Upgrade thì không bị trừ tiền [2]. Upgrade rồi thì phần vượt credit và mức miễn phí là tiền thật.
- Upgrade sớm không mất credit còn lại, nhưng credit vẫn hết hạn theo mốc 90 ngày ban đầu [1].
- Tài liệu trial không nói riêng về khoá KMS. Phải coi như khoá ngừng dùng được ngay khi billing tắt.

**Ảnh hưởng tới Vault:** cụm tắt mỗi tối, sáng bật lại Vault phải gọi KMS. 22/01 là thứ Sáu, nên lần hỏng đầu tiên là sáng thứ Hai 25/01. HashiCorp nói rõ: recovery keys không mở khoá được khi KMS hỏng, và nếu khoá seal bị xoá hẳn thì không khôi phục được Vault, kể cả từ backup [3].

## 3. Vault: chọn cách mở khoá

| Cách | Tiền/tháng | Được | Mất | Đánh giá |
|---|---|---|---|---|
| Giữ GCP KMS (phải Upgrade) | dưới 1 USD cho riêng KMS | Không phải làm gì | Phụ thuộc GCP, thẻ thanh toán và Internet: sáng nào vướng captive portal thì Vault sealed | Chỉ hợp nếu giữ GCP |
| **Shamir, script trên host2 tự mở** | 0 | Không cần Internet, không thêm dịch vụ, có sẵn trong bản Community | Khoá mở nằm trên host2; phải viết và thử script | **Đề xuất** |
| Shamir, mở tay mỗi sáng | 0 | Khoá không nằm trên máy chủ | Ngày nào cũng phải làm; pod Vault restart giữa ngày thì đứng tới khi có người mở | Dự phòng cho cách trên |
| Transit (Vault nhỏ trên host2) | 0 | Tự mở khoá đúng kiểu HashiCorp hỗ trợ | Thêm một Vault phải nâng cấp, backup, và chính nó cũng cần mở khoá mỗi sáng | Không nên: chỉ dời bài toán đi chỗ khác |
| KMS của hãng khác | chưa tra giá | Gần như đổi tương đương | Lại cần tài khoản, thẻ, Internet | Không nên cho lab |

Về bảo mật, đề xuất này gần như không đổi mức hiện tại: `vault-init.json` vốn đã nằm trên host2 (quyền 600) và trong gói backup mã hoá GPG. Điểm khác là sau khi chuyển, chính file đó mở được khoá, nên ai có quyền trên host2 là mở được Vault. Với production nên dùng KMS hoặc HSM.

**Đã chuyển Vault thật 28/12/2026** bằng `platform/vault/seal-migrate.sh`: 09:14:32 xoá pod, 09:15:08 Vault mở với seal Shamir (36 giây); 09:25:15 bỏ khối KMS và xoá pod lần nữa, `vault-unseal.service` tự mở, Ready 09:25:53 (38 giây). `kv/` không đổi. Snapshot đầu tiên sau khi chuyển: 09:40, đã vào gói offsite B2 và GCS. Nạp thử snapshot đó vào Vault trống, không KMS: PASS 09:50 (`restore-drill.sh`). Bước 7: bật lạnh 29/12 đạt, tự mở 08:44:53, không nhập khoá tay. Khoá KMS, service account và SealedSecret `vault-kms` còn giữ.

**Các bước chuyển** (Vault 2.2.2, 1 pod, Raft; recovery keys 3 phần, cần 2)

Theo tài liệu [3], phải dừng Vault, cả seal cũ và mới đều phải dùng được trong lúc chuyển, và phải backup trước.

1. Snapshot Vault mới, đưa vào gói offsite.
2. Trong `platform/vault/values.yaml`, thêm `disabled = "true"` vào khối `seal "gcpckms"` (giữ nguyên các dòng khác), push, chờ Argo CD đồng bộ.
3. Xoá pod `vault-0` (StatefulSet là `OnDelete` nên pod không tự khởi động lại). Vault lên ở trạng thái sealed.
4. Chạy `vault operator unseal -migrate` hai lần, mỗi lần nhập một **recovery key**. Recovery keys trở thành khoá mở Shamir [3]. Xem log Vault tới khi báo chuyển xong rồi mới đi tiếp (`migration` phải là false).
5. Kiểm: `vault status` báo `Seal Type shamir`, `Sealed false`; store ESO Valid; đọc được một secret.
6. Xoá hẳn khối `seal "gcpckms"`, push, xoá pod lần nữa. `vault-unseal.service` tự mở khoá, không nhập khoá tay: script xoá các khoá đang nhập dở.
7. Thử một lần bật lạnh.
8. **Snapshot mới ngay sau khi chuyển**, và nạp thử vào một Vault trống dùng Shamir.
9. Sửa những chỗ còn nói tới KMS: nội dung cảnh báo `VaultSealed` (`platform/vault/values.yaml`) và `VaultNotReady` (`platform/vault/secrets/prometheusrule.yaml`), `docs/khoi-phuc-tham-hoa.md` mục 7.1. Chỉ gỡ volume và SealedSecret `vault-kms` khi chắc không cần lùi nữa.

Trong lúc chuyển, Vault ngừng vài phút. Secret đã đồng bộ vào Kubernetes vẫn còn nên ứng dụng đang chạy không ảnh hưởng.

**Backup cũ:** snapshot chụp trước khi chuyển vẫn gắn với khoá KMS. Khi KMS mất thì coi như bỏ. Tài liệu lệnh `raft snapshot` không nói rõ trường hợp này [4], nên bước 8 là bắt buộc.

**Lùi:** trước bước 4 thì bỏ `disabled`, push, xoá pod. Sau bước 4, khi KMS còn sống: trả khối seal cũ (bỏ `disabled`), push, xoá pod, chạy `vault operator unseal -migrate` hai lần với cùng khoá; không cần khôi phục snapshot. Đã thử chiều lùi này trên laptop 25/12 (transit thay KMS), chưa thử với KMS thật. Hết trial thì không lùi được nữa.

**Bài thử:** `platform/vault/seal-migration-drill.sh` nạp snapshot mới nhất vào một Vault tạm rồi làm đúng các bước trên; Vault thật chỉ bị đọc.

- Đã chạy 25/12 trên laptop bằng Docker (Vault 2.2.2, seal cũ là transit thay cho GCP KMS): đạt. Ngưỡng 2 trên 3 giữ nguyên; snapshot chụp sau khi chuyển mở được mà không cần seal cũ; snapshot chụp trước khi chuyển thì không mở được.
- Nạp snapshot vào một Vault Shamir trống xong phải **khởi động lại Vault** rồi mới mở bằng khoá cũ. Không khởi động lại thì Vault vẫn đòi khoá tạm và báo `invalid key size`.
- **Đã chạy trên cụm 25/12 12:18, PASS**, với khoá KMS và snapshot thật: 92 giây tới PASS, riêng đoạn chuyển mất 7 giây; `kv/` khớp Vault thật sau mọi bước; snapshot cũ không mở được khi không có KMS. Namespace tạm đã xoá, Vault thật không restart.
- Script tự mở khoá: `host2/bin/vault-unseal.sh`, chạy bằng `vault-unseal.service`, cài bằng `host2/bin/install-vault-unseal.sh`. Chỉ mở khi seal là Shamir và Vault đang khoá; seal còn là KMS hoặc đang giữa lúc chuyển thì không làm gì, nên cài trước ngày chuyển được. Đã thử trên laptop bằng Docker; **đã cài trên host2 25/12 12:26**, đang tự mở khoá từ 28/12. Tạm dừng: `touch ~/talos-kvm/.vault-unseal-off`.

```bash
ssh kvm-host2 'date +%T; cd ~/talos-gitops && git pull -q --rebase && bash platform/vault/seal-migration-drill.sh; date +%T'
```

## 4. GCP: các hướng

Chi phí tính theo lịch hiện tại (196 giờ/tháng mỗi VM) và bảng giá đã dùng ngày 10/11 ([de-xuat-giam-chi-phi-gcp.md](luu-tru/de-xuat-giam-chi-phi-gcp.md)). Lần này không đọc lại được giá VM ở Singapore từ trang Google, nên **đối chiếu với Billing → Reports trước khi chốt**.

| Hướng | USD/tháng | Giữ được | Mất |
|---|---|---|---|
| A. Upgrade, giữ nguyên | khoảng 73 | Tất cả | – |
| B. Upgrade, bỏ `gitlab-1` và Cloud SQL thử nghiệm | khoảng 42 | w3, Jenkins (kiêm đường hầm tới w3), Velero, backup GCS | GitLab (hiện chỉ build để so sánh, không deploy) |
| C. Upgrade, chỉ giữ KMS và bucket | khoảng 1–2 | Vault như cũ, Velero, backup GCS | w3, Jenkins, GitLab, SonarQube |
| **D. Rời hẳn** | 0 | Backup ngoài máy ở Backblaze B2 vẫn chạy | w3, Jenkins, GitLab, SonarQube, bucket Velero, bản backup GCS |

- B không tách được Jenkins khỏi w3: KubeSpan tới w3 đi qua `jenkins-1`.
- C chỉ có ích khi không muốn đụng Vault. Đã chuyển seal thì C gần như không hơn D.
- A, B, C đều cần chủ thẻ thanh toán đồng ý. Tài liệu Google không nói rõ có quay lại trial được sau khi Upgrade hay không.

**Thay thế khi rời (hướng D)**

| Đang ở GCP | Thay bằng | Công sức |
|---|---|---|
| w3 | Dồn về w1, w2, bỏ bớt workload (mục 5) | Lớn |
| Jenkins, SonarQube | GitHub Actions: đang build sẵn cùng app, phải thêm quét, ký image và bước sửa tag. Kyverno đổi sang khoá ký mới. Quyết định 27/10 (Jenkins là nơi deploy duy nhất) phải đổi theo | Vừa |
| GitLab | Bỏ | Nhỏ |
| Velero | Bucket B2 qua API S3 (cần đổi plugin) | Nhỏ |
| Backup GCS | Bỏ, còn B2. Giảm từ hai nơi ngoài máy xuống một. **Phải gỡ drop-in `35-gcs.conf` trên host2 trước khi GCS dừng**: không gỡ thì backup 16:45 báo lỗi, script tắt cụm từ chối tắt, host2 cũng không tự tắt | Nhỏ |
| Kịch bản mất host2 (`khoi-phuc-tham-hoa.md` mục 5.1: dựng cụm tạm trên GCP) | Viết lại cho máy khác hoặc nhà cung cấp khác | Vừa |
| Phần phụ của w3: `kubespan-wstunnel`, `gcp-tunnel-*`, `gcp-tools`, `descheduler-w3`, mục `w3_tunnel` của watchdog | Gỡ, nếu không sẽ báo động giả | Nhỏ |
| Terraform state, `infra/gcp` | Lưu bản cuối về máy, chuyển thư mục sang lưu trữ | Nhỏ |

## 5. RAM khi không còn w3

Đo 25/12 11:09, theo request:

| | MiB |
|---|---|
| Còn trống trên w1 và w2 | khoảng 3.340 |
| Pod trên w3 phải dồn về (không tính DaemonSet) | khoảng 5.060 |
| **Thiếu** | **khoảng 1.720** |
| Bỏ SQL Server (`mssql`) | bớt 1.024 |
| Bỏ thêm MySQL và Redis lab trên w1, w2 | bớt khoảng 780 |
| Còn dư sau khi bỏ cả ba | khoảng 80 |

Dư 80 MiB là quá sát: không đủ cho Job image-scan hay bản preview của demo-app, và mất một worker thì nhiều pod Pending. Muốn rời GCP cho ổn cần thêm một trong các cách:

- **Thêm RAM cho host2** (đang có 16 GB, chỉ còn trống khoảng 1,6 GB): sạch nhất, giữ được cả database lab. Đã kiểm 25/12: main có 4 khe DIMM DDR4, mới dùng 1 (một thanh 16 GB), còn 3 khe trống, tối đa 64 GB. Thêm một thanh DDR4 16 GB là đủ bù phần thiếu.
- **Đưa vài pod nhẹ sang cp1** (request mới dùng 34 %): không tốn tiền, nhưng cp1 chạy etcd trên ổ HDD chung nên chỉ nên đưa pod ít ghi đĩa.
- **Bỏ thêm dịch vụ** ngoài database lab: ít giá trị nhất.

Prometheus và SQL Server lưu dữ liệu trên đĩa của w3 (local-path). Rời GCP là mất lịch sử metric; SQL Server phải dump trước nếu muốn giữ. Cả hai còn bị ghim cứng vào w3 (`requiredDuringScheduling`), nên phải bỏ ràng buộc và tạo PVC mới ở w1 hoặc w2 trước khi tắt w3; không làm thì hai pod đứng Pending.

**Đo lại 28/12 15:31 và xếp thử từng pod của w3 vào w1, w2** (theo request RAM và CPU, chưa tính affinity, PV ghim node; đây là phép tính, chưa phải lần tắt w3 thật):

| Trường hợp | Dư (MiB) | Pod không có chỗ |
|---|---|---|
| Giữ hết, RAM như hiện tại | -1.623 | 18 |
| Bỏ `mssql` | -599 | 9 |
| Bỏ `mssql`, `mysql`, `redis` | 177 | 0, nhưng mỗi worker chỉ còn 76–100 |
| Bỏ thêm Velero | 305 | 0, mỗi worker còn 140–164 |
| Giữ hết, mỗi worker thêm 2 GiB | 2.473 | 0, mỗi worker còn khoảng 1.200 |
| Giữ hết, mỗi worker thêm 4 GiB | 6.569 | 0, mỗi worker còn khoảng 3.300 |

- Không thêm RAM thì chỉ vừa khi bỏ cả ba database lab, và không còn chỗ cho Job image-scan (Trivy dùng tới khoảng 480 MiB) hay một worker chết.
- Hạ request không giúp nhiều: đỉnh 7 ngày của Argo CD controller là 703 trên request 768, Prometheus 634 trên 600, SQL Server 908 trên 1.024. Các request này đang sát thực tế.
- host2 còn 3,7 GB khả dụng lúc đo, nhưng số này dao động (25/12 là 1,6 GB), nên không nâng RAM cho VM khi chưa lắp thêm thanh.
- **Thêm một thanh 16 GB là phương án sạch**: đủ để mỗi worker thêm 4 GiB và host2 vẫn dư. Mất một worker thì vẫn có thể có pod Pending.

Đĩa, trung bình 6 giờ: w3 ghi 377 KB/s nhưng chỉ 2,3 lần ghi mỗi giây; ba VM trên host2 cộng lại khoảng 65 lần ghi mỗi giây. Vậy lúc chạy bình thường phần dồn về không nhiều. Rủi ro nằm ở **lúc bật lạnh**: Prometheus, Keycloak và Argo CD controller sẽ cùng đọc và kéo image trên một HDD, giống sự cố sáng 28/12. Phải đo bật lạnh trong ngày thử tắt w3.

RAM không phải giới hạn duy nhất: Prometheus dồn về là ghi thêm lên ổ HDD duy nhất của host2, vốn đã là điểm nghẽn. Phải đo I/O trong ngày thử tắt w3. Lắp thêm RAM xong còn phải tăng RAM cho VM w1 và w2.

## 6. Lịch đề xuất

| Ngày | Việc | Xong khi |
|---|---|---|
| 25/12 | Viết và cài script tự mở khoá; thử chuyển seal ở namespace tạm, từ snapshot thật | **Xong** |
| 04–06/01 | Lấy thông tin và quyền vào cụm Talos mới; chốt hướng GCP. Chưa mua RAM (31/12) | Có quyết định ghi vào nhật ký |
| 28/12 | **Chuyển seal thật**, snapshot mới | **Xong**; bật lạnh 29/12 đạt |
| 11–13/01 | Đổi token `ghcr-pull` (hạn 13/01). Hướng D: Velero sang B2, ký image bằng GitHub Actions | Một bản demo-app deploy được không cần Jenkins |
| 14–15/01 | Hướng D: chuyển Prometheus và SQL Server khỏi w3, rồi tắt w3 thử trọn một ngày | Mọi app Healthy, không pod nào Pending |
| 18–21/01 | Gỡ drop-in backup GCS trên host2; dump và tải về những gì còn trên GCP | Không còn gì phụ thuộc GCP |
| 22/01 | Hết trial | – |
| 25/01 | Bật lạnh đầu tiên không có GCP | Cụm lên bình thường |

**Ngày chặn: 15/01** cho hướng D: tới lúc đó chưa có quyền vào cụm mới thì dump rồi bỏ ba database lab. Chọn B tạm một tháng chỉ khi có người trả tiền.

## 7. Khi nào đổi ý

- **Chọn B** nếu còn cần trình diễn pipeline Jenkins đầy đủ hoặc w3 sau 22/01, và có người trả khoảng 42 USD/tháng.
- **Chọn B tạm một tháng** nếu tới 15/01 chưa vào được cụm mới mà vẫn muốn giữ database lab.
- **Mua lại RAM cho host2** nếu cụm mới không nhận được phần này và cụm cũ phải chạy tiếp lâu dài.

## 8. Cần quyết

1. Rời GCP (D) hay giữ bản cắt bớt (B)? Đang nghiêng về D (31/12). Nếu B, ai trả tiền?
2. Cụm Talos mới: phạm vi, quyền, tài nguyên, phần đã cài sẵn ([ke-hoach-chuyen-cum.md](ke-hoach-chuyen-cum.md) mục 2).

## Nguồn

1. [Free Google Cloud features and trial offer](https://docs.cloud.google.com/free/docs/free-cloud-features)
2. [Google Cloud Free Trial FAQs](https://cloud.google.com/signup-faqs)
3. [Vault: Seal/Unseal](https://developer.hashicorp.com/vault/docs/concepts/seal), [gcpckms](https://developer.hashicorp.com/vault/docs/configuration/seal/gcpckms), [transit](https://developer.hashicorp.com/vault/docs/configuration/seal/transit)
4. [Vault: operator raft](https://developer.hashicorp.com/vault/docs/commands/operator/raft)
