# Thử K8sGPT trên cụm talos-kvm (02/12/2026)

Anh mentor gợi ý 01/12: thử K8sGPT (https://k8sgpt.ai/) để tương tác với cụm. 02/12 09:19 anh làm rõ: K8sGPT chỉ là ví dụ; mục đích là AI agent quản lý và tương tác với cụm, tích hợp vào Hermes hoặc qua MCP server. Phương án chọn theo nghiên cứu của Phúc; phần lệnh CLI dưới đây chỉ dùng nếu phương án cần k8sgpt. Phần "Rủi ro dữ liệu" áp dụng cho mọi cách gửi dữ liệu cụm lên LLM.

## Phạm vi

- Chỉ CLI trên host2, bản phát hành chính thức v0.4.41 (21/10/2026), kiểm sha256 theo `checksums.txt`.
- Chạy bằng user `hermes`, dùng kubeconfig chỉ đọc của SA `hermes-readonly` (không dùng kubeconfig admin).
- Chưa cài k8sgpt-operator vào cụm.

## Rủi ro dữ liệu khi dùng LLM (đọc mã v0.4.41)

- `--anonymize` chỉ che **tên tài nguyên**: các đoạn của `Result.Name` (namespace, tên, container, tên node) và trường `Sensitive` mà analyzer khai báo (`pkg/analysis/analysis.go`, `resourceSensitive`). Nó **không** che IP, hostname, URL, đường dẫn registry trong nội dung event hay điều kiện trạng thái.
- Vì vậy trước khi gửi lên LLM: chạy `analyze -o json` không AI, rà văn bản lỗi; chỉ gửi các `--filter` có văn bản sạch.
- `auth add` không truyền `-p` thì hỏi key ẩn (không vào lịch sử shell); key lưu dạng rõ trong `~hermes/.config/k8sgpt/k8sgpt.yaml` (quyền 600).
- Backend: `openai` với `--baseurl https://openrouter.ai/api/v1` và một model free.

## Rà RBAC `hermes-readonly` (02/12 09:40)

SA `hermes/hermes-readonly`, một ClusterRoleBinding cùng tên; ngoài ra chỉ các binding mặc định cho mọi SA (`system:basic-user`, `system:discovery`...) và RoleBinding `sealed-secrets-controller-service-proxier` (proxy tới dịch vụ sealed-secrets để lấy chứng chỉ công khai).

- `kubectl auth can-i` đều **no**: secrets (get/list/watch), configmaps, pods/exec, pods/attach, pods/portforward, pods/eviction, tạo/xoá pod, patch deployment, impersonate, serviceaccounts/token, nodes/proxy, services/proxy ngoài VictoriaLogs.
- **yes**: get/list/watch tài nguyên trong ClusterRole (pod, pods/log, event, node, workload, Argo CD app, Longhorn, ExternalSecret...), metrics, `services/proxy` chỉ tới VictoriaLogs.
- Lưu ý: `can-i get nodes/proxy` hay `services/proxy/<tên>` viết liền trả yes giả; phải dùng `--subresource=proxy` và `services/<tên>`.
- Kết luận: đủ chỉ đọc cho MCP server/agent, không cần sửa. Rủi ro còn lại là **dữ liệu**, không phải quyền: `pods/log`, event, node, ExternalSecret (đường dẫn khoá Vault, không có giá trị) có thể chứa IP, hostname, tên nội bộ; tool nào gửi chúng lên LLM ngoài thì cần lọc hoặc tắt tool đó.

## Lệnh (Hưng chạy, CHANGE)

Cài vào `/usr/local/bin` (user hermes dùng được):

```bash
ssh kvm-host2 'date +%T; set -e; d=$(mktemp -d); cd $d; v=v0.4.41; u=https://github.com/k8sgpt-ai/k8sgpt/releases/download/$v; curl -fsSLO $u/k8sgpt_Linux_x86_64.tar.gz; curl -fsSLO $u/checksums.txt; grep " k8sgpt_Linux_x86_64.tar.gz$" checksums.txt | sha256sum -c -; tar xzf k8sgpt_Linux_x86_64.tar.gz k8sgpt; sudo install -m 755 k8sgpt /usr/local/bin/k8sgpt; k8sgpt version; rm -rf $d'
```

Chạy không AI (READ):

```bash
ssh kvm-host2 'date +%T; sudo -u hermes -i k8sgpt analyze --explain=false 2>&1 | head -80'
```

Thêm backend (hỏi key ẩn, cần `-t` để có terminal):

```bash
ssh -t kvm-host2 'date +%T; sudo -u hermes -i k8sgpt auth add --backend openai --baseurl https://openrouter.ai/api/v1 --model <model-free>'
```

## Kết quả

(điền sau khi chạy)

## So với skill Hermes

(điền sau khi chạy)
