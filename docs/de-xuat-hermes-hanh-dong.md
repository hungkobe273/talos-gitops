# Đề xuất: Hermes được làm một số việc, có người duyệt (04/12/2026)

Trạng thái: **bước 1 xong 04/12** (namespace `demo`; chiều 04/12 mở thêm `traefik`, `keycloak` chỉ restart và xoá pod lỗi, `audit.log` xoay vòng bằng logrotate; thử restart demo-app qua group 13:36 đạt). Người duyệt: mọi thành viên group (Hưng chọn 04/12, `APPROVERS=*`); chỉ nhận bấm từ đúng group. 08/12: group nâng lên supergroup và Talos Action làm admin (không quyền) để tin duyệt trả lời vào tin người hỏi; yêu cầu trùng (cùng hành động, đối tượng trong 30 phút) bị `k8s-action.sh` từ chối (`REPEAT`) cho tới khi người dùng đồng ý, khi đó Hermes chạy lại với `--again`. Bối cảnh: [de-xuat-hermes-agent.md](de-xuat-hermes-agent.md).

## 1. Yêu cầu

Anh 04/12 10:28–10:30: chỉ xem được thì không khác xem dashboard; agent nên làm được việc, nhưng mỗi hành động phải hỏi và có người xác nhận rồi mới chạy.

## 2. Hiện trạng

- Hermes chạy bằng service account `hermes-readonly` (`platform/hermes/rbac.yaml`): chỉ `get/list/watch`, không Secret, không exec.
- Hook `block-installs.sh` chặn `kubectl delete/apply/scale/...`, `sudo`, cài gói.
- Hermes có sẵn cơ chế duyệt trong Telegram: khi lệnh bị coi là nguy hiểm, bot hỏi và người trong group trả lời `/approve` hoặc `/deny` (timeout 300 s). Đọc mã Hermes v0.23.2 trên host2 thì thấy hai hạn chế:
  - danh sách lệnh nguy hiểm có sẵn không có `kubectl`, và config không cho thêm mẫu "phải duyệt" (chỉ có `deny`). Nên `kubectl delete` sẽ không bị hỏi;
  - `approvals.approvers` đang là `*`: ai trong group cũng duyệt được. Có thể giới hạn bằng danh sách ID.

Vì vậy không nên dựa vào cơ chế duyệt của Hermes cho lệnh ghi lên cụm.

## 3. Cách làm đề xuất

Tách người yêu cầu và người thực thi: Hermes chỉ được **gửi yêu cầu**, không có quyền ghi.

```
Hermes (chỉ đọc)
  -> skill k8s-action: ghi yêu cầu vào /var/lib/k8s-action/inbox/ (hành động, đối tượng, lý do)
       trùng yêu cầu trong 30 phút: từ chối, hỏi người dùng trước (--again)
  -> dịch vụ k8s-action-approver trên host2 (user riêng, không phải hermes)
       gửi tin vào group kèm nút Duyệt / Từ chối, trả lời vào tin người hỏi
       nhận bấm từ mọi thành viên của group (APPROVERS=*), có thể đổi về danh sách ID
       quá 10 phút không ai bấm thì huỷ
  -> chạy bằng service account hermes-actor (quyền đúng các hành động dưới)
  -> báo kết quả vào group, ghi log
```

Danh sách hành động cho phép (bắt đầu nhỏ):

| Hành động | Lệnh thực tế | Phạm vi |
|---|---|---|
| Khởi động lại Deployment | `kubectl rollout restart deploy/<tên>` | namespace trong danh sách, không có `kube-system`, `vault`, `argocd`, `longhorn-system` |
| Xoá một pod lỗi | `kubectl delete pod <tên>` | như trên; chỉ pod `Failed`, `Succeeded` hoặc CrashLoopBackOff |
| Chạy lại CronJob ngay | `kubectl create job --from=cronjob/<tên>` | `demo` (image-scan) |

Không đưa `scale`, `apply`, `edit`: Argo CD bật selfHeal ở 26/26 app nên thay đổi ngoài Git sẽ bị trả lại; muốn đổi cấu hình thì sửa Git.

## 4. Kiểm soát

- RBAC `hermes-actor`: Role theo từng namespace, chỉ `patch deployments` (restart), `delete pods`, `create jobs`; không Secret, không exec.
- Hermes không giữ token của `hermes-actor`; token chỉ dịch vụ approver đọc được.
- Mỗi yêu cầu chạy đúng một lệnh, script dựng lệnh từ danh sách cố định, không nhận lệnh tự do từ model.
- Log mỗi yêu cầu: giờ, ai yêu cầu, lý do bot đưa, ai duyệt hoặc từ chối, lệnh, kết quả. Lưu trên host2 và đẩy sang VictoriaLogs.
- Tắt nhanh: `systemctl stop k8s-action-approver`, hoặc xoá RoleBinding.
- Song song: đặt `approvals.approvers` của Hermes về ID của Hưng và anh (hiện là `*`).

## 5. Các bước

1. Viết dịch vụ approver và skill `k8s-action`, RBAC `hermes-actor` chỉ cho namespace `demo`. Khoảng nửa ngày.
2. Thử trên demo-app: restart, xoá pod, chạy lại image-scan; thử từ chối, quá giờ, người ngoài danh sách bấm.
3. Nếu ổn thì mở thêm namespace theo danh sách.

## 6. Đã cân nhắc

| Cách | Vì sao không chọn |
|---|---|
| Cho `hermes-readonly` thêm quyền ghi, dựa vào `/approve` của Hermes | Hermes không coi `kubectl` là lệnh nguy hiểm nên không hỏi; model chạy trên cloud mà giữ quyền ghi |
| Đặt tên lệnh trùng một mẫu nguy hiểm để Hermes tự hỏi | Là mẹo, dễ hỏng khi nâng cấp Hermes |
| Giữ chỉ đọc | An toàn nhưng không đáp ứng yêu cầu |
