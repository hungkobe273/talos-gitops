#!/bin/bash
# Puts label db-role=primary back on the MySQL primary when no pod has it (a recreated pod loses it and Service
# mysql-primary then has no endpoint). Same rule as mysql_label in host2/bin/talos-watchdog.sh, but runs in the cluster.
# Labels only when certain: both pods answer, exactly one is writable and not a replica, the other is read-only and
# a replica. Anything else (one pod down, two writable pods after a failover) is left to a human and to the alerts
# MySQLNoPrimary, MySQLMultiplePrimaries. It never promotes and never removes a label.
set -uo pipefail
NS="${NAMESPACE:-mysql}"
API="${API:-https://kubernetes.default.svc}"
SA="${SA_DIR:-/var/run/secrets/kubernetes.io/serviceaccount}"
INTERVAL="${INTERVAL:-15}"
ALIVE="${ALIVE_FILE:-/tmp/alive}"
say() { echo "$(date +%T) $*"; }

api() {  # method, path, extra curl arguments; the token goes in on stdin, not in the process list
  local m=$1 p=$2; shift 2
  printf 'header = "Authorization: Bearer %s"\n' "$(cat "$SA/token")" \
    | curl -sS --fail --max-time 10 --cacert "$SA/ca.crt" -K - -X "$m" "$@" "$API/api/v1/namespaces/$NS/$p"
}

role() {  # pod -> "rw source" | "ro replica" | other mixes; fails when the pod does not answer completely
  local out ro
  out=$(timeout 10 mysql -h "$1.mysql-headless.$NS.svc.cluster.local" -u "$MYSQL_USER" --connect-timeout=3 \
    -e 'SELECT "done" AS marker, @@super_read_only AS ro\G SHOW REPLICA STATUS\G' 2>/dev/null) || return 1
  ro=$(sed -n 's/^ *ro: \([01]\)$/\1/p' <<<"$out")
  case $ro in 0) ro=rw ;; 1) ro=ro ;; *) return 1 ;; esac
  if grep -q '^ *Source_Host: ' <<<"$out"; then echo "$ro replica"; else echo "$ro source"; fi
}

check() {
  local list a b pri
  list=$(api GET 'pods?labelSelector=app%3Dmysql,db-role%3Dprimary' -H 'Accept: application/json;as=PartialObjectMetadataList;g=meta.k8s.io;v=v1' 2>&1) \
    || { echo "API: $list"; return; }
  # Only an explicitly empty list means "no label". The API server writes it as null for PartialObjectMetadataList
  # (drill 31/12: only [] was accepted, so nothing was labelled). Any other answer must not lead to a label.
  case $(tr -d ' \n' <<<"$list") in
    *'"items":[{'*) return ;;
    *'"items":null'*|*'"items":[]'*) ;;
    *) echo "API: unexpected answer: ${list:0:200}"; return ;;
  esac
  a=$(role mysql-0) || { echo "no label, mysql-0 does not answer: waiting"; return; }
  b=$(role mysql-1) || { echo "no label, mysql-1 does not answer: waiting"; return; }
  case "$a|$b" in
    "rw source|ro replica") pri=mysql-0 ;;
    "ro replica|rw source") pri=mysql-1 ;;
    *) echo "no label and no clear primary (mysql-0: $a, mysql-1: $b): not labelling"; return ;;
  esac
  if list=$(api PATCH "pods/$pri" -H 'Content-Type: application/merge-patch+json' -o /dev/null \
      -d '{"metadata":{"labels":{"db-role":"primary"}}}' 2>&1); then
    echo "labelled $pri db-role=primary"
  else echo "cannot label $pri: $list"; fi
}

[[ ${1:-} == once ]] && { check; exit 0; }
trap 'exit 0' TERM INT
say "start, every ${INTERVAL}s"
prev=""
while :; do
  msg=$(check)
  [[ -z $msg || $msg == "$prev" ]] || say "$msg"
  prev=$msg
  touch "$ALIVE"
  sleep "$INTERVAL" & wait $!
done
