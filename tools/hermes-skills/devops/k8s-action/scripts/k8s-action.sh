#!/bin/bash
# k8s-action.sh (04/12/2026): ask a human to approve one cluster action. Writes a request file for
# k8s-action-approver on host2, which posts it to the Telegram group with Approve / Deny buttons and
# runs it with its own ServiceAccount. This script has no cluster rights itself.
# Usage:
#   k8s-action.sh request [--again] <restart|delete-pod|run-cronjob> <namespace> <name> <reason...>
#   (08/12) The same action and target within 30 min is refused with REPEAT unless --again, which the
#   model may add only after the user said yes to "Tạo yêu cầu mới không?". SOUL.md alone did not hold.
#   k8s-action.sh status <id>
set -u
BASE=/var/lib/k8s-action
usage() { echo "usage: k8s-action.sh request <restart|delete-pod|run-cronjob> <namespace> <name> <reason...> | status <id>"; exit 2; }

show_status() {  # prints STATUS <state> <detail> or STATUS unknown
  local f="$BASE/status/$1.json"
  if [ -r "$f" ]; then
    /usr/bin/python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); print("STATUS", d["state"], "|", d.get("detail",""))' "$f"
  else
    echo "STATUS unknown | no status yet for $1"
  fi
}

case "${1:-}" in
  status)
    [[ "${2:-}" =~ ^[a-f0-9]{8,32}$ ]] || usage
    show_status "$2"; exit 0 ;;
  request) ;;
  *) usage ;;
esac
shift
again=0; [ "${1:-}" = "--again" ] && { again=1; shift; }
[ $# -ge 4 ] || usage
action=$1; ns=$2; name=$3; shift 3; reason="$*"
case "$action" in restart|delete-pod|run-cronjob) ;; *) echo "REFUSED unknown action: $action"; exit 2 ;; esac
[[ "$ns" =~ ^[a-z0-9-]{1,63}$ && "$name" =~ ^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$ ]] || { echo "REFUSED bad namespace or name"; exit 2; }
[ -d "$BASE/inbox" ] || { echo "REFUSED approver not installed on this host"; exit 2; }

# Recent requests of this user (hermes): "<epoch> <id> <action> <ns> <name>", last 30 min checked.
RECENT="${HOME:-/tmp}/.cache/k8s-action-recent"
now=$(date +%s)
if [ "$again" = 0 ] && [ -r "$RECENT" ]; then
  prev=$(awk -v n="$now" -v a="$action" -v s="$ns" -v m="$name" '$1>n-1800 && $3==a && $4==s && $5==m {id=$2} END{print id}' "$RECENT")
  if [ -n "$prev" ]; then
    echo "REPEAT $prev $action $ns/$name was already requested in the last 30 min. $(show_status "$prev")"
    echo "Tell the user that state in one line, ask \"Tạo yêu cầu mới không?\" and stop. Only after the user answers yes, run again with --again."
    exit 3
  fi
fi

id=$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
tmp="$BASE/inbox/.$id"
/usr/bin/python3 -I -c 'import json,sys; json.dump({"action":sys.argv[2],"ns":sys.argv[3],"name":sys.argv[4],"reason":sys.argv[5][:300],"src_chat":sys.argv[6],"src_msg":sys.argv[7]}, open(sys.argv[1],"w",encoding="utf-8"),ensure_ascii=False)' \
  "$tmp" "$action" "$ns" "$name" "$reason" "${HERMES_SESSION_CHAT_ID:-}" "${HERMES_SESSION_MESSAGE_ID:-}" || { echo "REFUSED could not write request"; exit 1; }
chmod 644 "$tmp"; mv "$tmp" "$BASE/inbox/$id.json"
echo "REQUEST $id $action $ns/$name"
mkdir -p "${RECENT%/*}" && { [ -r "$RECENT" ] && tail -n 50 "$RECENT"; echo "$now $id $action $ns $name"; } > "$RECENT.tmp" && mv "$RECENT.tmp" "$RECENT"

# Wait up to 30 s for the approver to check and post it (or refuse it).
for _ in $(seq 1 15); do
  sleep 2
  if [ -r "$BASE/status/$id.json" ]; then show_status "$id"; exit 0; fi
done
echo "STATUS unknown | approver did not pick it up within 30 s (service down?)"
