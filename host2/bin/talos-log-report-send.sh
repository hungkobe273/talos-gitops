#!/usr/bin/env bash
# Send the daily VictoriaLogs report (skill talos-log-report) to the Telegram group, no LLM (30/11).
# Runs as user hermes from talos-log-report.service: kubeconfig is hermes-readonly, the bot token and
# group id come from hermes' own .env (same bot as hermes-gateway). The report script is redacted.
set -uo pipefail
ENV=/home/hermes/.hermes/.env
SKILL=/opt/talos-gitops/tools/hermes-skills/devops/talos-log-report/scripts/log-report.sh
token=$(sed -n 's/^TELEGRAM_BOT_TOKEN=//p' "$ENV" | tail -1)
chat=$(sed -n 's/^TELEGRAM_GROUP_ALLOWED_CHATS=//p' "$ENV" | tail -1 | cut -d, -f1)
[ -n "$token" ] && [ -n "$chat" ] || { echo "missing TELEGRAM_BOT_TOKEN or TELEGRAM_GROUP_ALLOWED_CHATS in $ENV" >&2; exit 2; }
report=$(KUBECONFIG=/home/hermes/.kube/config bash "$SKILL" 2>&1); rc=$?
text="Bao cao log $(date +%d/%m) 16:30 (talos-log-report, khong qua AI)
$report"
# Telegram limit is 4096 characters.
text=${text:0:3900}
# Token only in the URL of a local curl call; the response is not printed (it echoes the message).
curl -sS -o /dev/null -w 'telegram http %{http_code}\n' --max-time 20 \
  "https://api.telegram.org/bot${token}/sendMessage" \
  --data-urlencode "chat_id=${chat}" --data-urlencode "text=${text}"
echo "report rc=$rc, $(printf '%s\n' "$report" | wc -l) lines"
