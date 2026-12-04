#!/bin/bash
# k8s-action-setup.sh (04/12/2026, docs/de-xuat-hermes-hanh-dong.md): installs k8s-action-approver on host2.
# Usage on host2: sudo bash /opt/talos-gitops/host2/bin/k8s-action-setup.sh [--token]
#   --token  ask for the Telegram bot token (input hidden, not in argv or history). Needed the first time.
# Re-running updates the script, unit, env and kubeconfig; the token is kept unless --token is given.
# Needs: Argo CD app hermes synced (ServiceAccount hermes/hermes-actor + token Secret).
# Remove: sudo systemctl disable --now k8s-action-approver
set -eu
SRC=/opt/talos-gitops
U=k8s-action
ETC=/etc/k8s-action
VAR=/var/lib/k8s-action
LIB=/usr/local/lib/k8s-action
ADMIN=/home/ngochung/talos-kvm/kubeconfig
HERMES_ENV=/home/hermes/.hermes/.env
APPROVERS="${APPROVERS:-*}"   # "*" = any group member (04/12); or comma-separated Telegram user ids
ALLOWED_NS="${ALLOWED_NS:-demo,traefik,keycloak}"

id "$U" >/dev/null 2>&1 || useradd --system --no-create-home --home-dir "$VAR" --shell /usr/sbin/nologin "$U"
# 711: hermes must pass through to inbox/ and status/ but not list it; audit.log stays 640.
install -d -m 711 -o "$U" -g "$U" "$VAR"
# inbox: hermes (group) may create files but not list or read others'; sticky bit.
install -d -m 1730 -o "$U" -g hermes "$VAR/inbox"
# status: written by the service, readable by hermes (setgid keeps group hermes on new files).
install -d -m 2750 -o "$U" -g hermes "$VAR/status"
install -d -m 750 -o root -g "$U" "$ETC"
install -d -m 755 -o root -g root "$LIB"
install -m 755 -o root -g root "$SRC/host2/bin/k8s-action-approver.py" "$LIB/k8s-action-approver.py"
install -m 644 -o root -g root "$SRC/host2/systemd/k8s-action-approver.service" /etc/systemd/system/k8s-action-approver.service
# audit.log: weekly, keep 8 compressed (about 2 months); copytruncate since the service keeps it open.
cat > /etc/logrotate.d/k8s-action <<'LR'
/var/lib/k8s-action/audit.log {
    su k8s-action k8s-action
    weekly
    maxsize 5M
    rotate 8
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
LR
chmod 644 /etc/logrotate.d/k8s-action

# Chat = the Hermes group (first id of TELEGRAM_GROUP_ALLOWED_CHATS); not printed.
chat=$(sed -n 's/^TELEGRAM_GROUP_ALLOWED_CHATS=//p' "$HERMES_ENV" | tail -1 | cut -d, -f1)
[ -n "$chat" ] || { echo "no TELEGRAM_GROUP_ALLOWED_CHATS in $HERMES_ENV" >&2; exit 1; }
umask 027
printf 'TG_CHAT_ID=%s\nAPPROVERS=%s\nALLOWED_NS=%s\n' "$chat" "$APPROVERS" "$ALLOWED_NS" > "$ETC/env"
chown root:"$U" "$ETC/env"; chmod 640 "$ETC/env"

if [ "${1:-}" = "--token" ] || [ ! -s "$ETC/telegram-bot-token" ]; then
  read -rsp "Telegram bot token for the approver bot: " t </dev/tty; echo
  case "$t" in *:*) ;; *) echo "does not look like a bot token, nothing written" >&2; exit 1 ;; esac
  printf '%s\n' "$t" > "$ETC/telegram-bot-token"; unset t
  chown root:root "$ETC/telegram-bot-token"; chmod 600 "$ETC/telegram-bot-token"
fi

# kubeconfig for hermes-actor (token and CA written with printf; nothing printed). Root-only file,
# handed to the service by LoadCredential.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
KUBECONFIG=$ADMIN kubectl -n hermes get secret hermes-actor-token -o jsonpath='{.data.ca\.crt}' | base64 -d > "$tmp/ca.crt"
token=$(KUBECONFIG=$ADMIN kubectl -n hermes get secret hermes-actor-token -o jsonpath='{.data.token}' | base64 -d)
[ -n "$token" ] || { echo "empty token in hermes/hermes-actor-token (is the Argo CD app hermes synced?)" >&2; exit 1; }
ca=$(base64 -w0 < "$tmp/ca.crt")
printf 'apiVersion: v1\nkind: Config\nclusters:\n- name: talos-kvm\n  cluster:\n    server: https://10.10.10.100:6443\n    certificate-authority-data: %s\nusers:\n- name: hermes-actor\n  user:\n    token: %s\ncontexts:\n- name: actor\n  context:\n    cluster: talos-kvm\n    user: hermes-actor\ncurrent-context: actor\n' "$ca" "$token" > "$ETC/kubeconfig"
unset token
chown root:root "$ETC/kubeconfig"; chmod 600 "$ETC/kubeconfig"

systemctl daemon-reload
systemctl enable -q k8s-action-approver
systemctl restart k8s-action-approver
sleep 3

# Checks (as hermes-actor)
KA="kubectl --kubeconfig $ETC/kubeconfig"
for ns in $(echo "$ALLOWED_NS" | tr ',' ' '); do
  case "$ns" in
    demo)     r=rollouts.argoproj.io ;;
    keycloak) r=statefulsets.apps ;;
    *)        r=deployments.apps ;;
  esac
  echo "$ns patch $r (expect yes): $($KA auth can-i patch "$r" -n "$ns" || true)"
  echo "$ns delete pods (expect yes):      $($KA auth can-i delete pods -n "$ns" || true)"
  echo "$ns get secrets (expect no):       $($KA auth can-i get secrets -n "$ns" || true)"
  echo "$ns create pods/exec (expect no):  $($KA auth can-i create pods/exec -n "$ns" || true)"
done
echo "kube-system delete pods (expect no): $($KA auth can-i delete pods -n kube-system || true)"
echo "hermes can write inbox (expect yes): $(sudo -u hermes test -w "$VAR/inbox" && echo yes || echo no)"
echo "hermes can read token (expect no):   $(sudo -u hermes test -r "$ETC/telegram-bot-token" && echo yes || echo no)"
echo "logrotate config ok:                 $(logrotate -d /etc/logrotate.d/k8s-action >/dev/null 2>&1 && echo yes || echo no)"
echo "service: $(systemctl is-active k8s-action-approver)"
journalctl -u k8s-action-approver -n 3 --no-pager -o cat | grep -E '"event": "start"|Error|error' | sed -E 's/"chat": -?[0-9]+/"chat": <id>/'
