#!/bin/bash
# Puts database "lab" on the live primary back after a wrong DROP/DELETE/UPDATE (docs/khoi-phuc-mysql.md).
# A spare MySQL pod (namespace mysql-restore, emptyDir) is loaded from the dump and, with --skip, replicates everything
# after the dump from the primary except the bad transaction. The primary is only touched by "apply"/"rollback",
# after the result can be inspected on the spare. The new content is written as normal transactions, so GTID
# replication carries it to the replica; users and passwords are not changed.
#   bash restore-primary.sh events                          list transactions in the primary's binlogs (GTID, tables)
#   bash restore-primary.sh prepare <dump> --skip <gtid[,gtid]>   dump + everything later, minus these transactions
#   bash restore-primary.sh prepare <dump> --to-dump        state at the dump only, later rows are LOST
#   bash restore-primary.sh sql "<query>"                   query the spare
#   bash restore-primary.sh apply                           overwrite lab on the primary (writes blocked meanwhile)
#   bash restore-primary.sh rollback <safety.sql.gz>        put back the copy "apply" saved before overwriting
#   bash restore-primary.sh cleanup                         delete the spare pod (saved copies stay)
# The mysql image has no mysqlbinlog (24/12), hence the spare replica. Run on host2 with bash.
# Writes are blocked with super_read_only=ON on the primary. It stays ON after a failure on purpose: users keep a
# read-only database instead of a half-loaded one, and talos-watchdog never labels a read-only pod as primary.
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
ns=mysql; rns=mysql-restore; db=lab
W=${WORK_DIR:-$HOME/talos-kvm/mysql-restore-work}; umask 077; mkdir -p "$W"
say() { echo "$(date +%T) $*"; }
die() { say "STOP: $*"; exit 1; }
# SQL on stdin; $1 = pod or "spare", the rest = mysql options
my() {
  local p=$1; shift
  if [[ $p == spare ]]; then kubectl -n $rns exec -i restore -c mysql -- mysql -uroot "$@"
  else kubectl -n $ns exec -i "$p" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot "$@"' sh "$@"; fi
}
q() { my "$1" -N <<<"$2"; }
gtid() { q "$1" "SELECT REPLACE(@@gtid_executed, '\n', '');"; }
dump_lab() {  # pod or spare, [--force] -> SQL on stdout, without GTID_PURGED so it loads as new transactions
  local o="${2:-} --single-transaction --set-gtid-purged=OFF --triggers --routines --events --databases $db"
  if [[ $1 == spare ]]; then kubectl -n $rns exec restore -c mysql -- mysqldump -uroot $o
  else kubectl -n $ns exec "$1" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot "$@"' sh $o; fi
}
# Fingerprint of lab: rows and checksum of every table, number of views, triggers, routines, events
sums() {
  local t list
  list=$(q "$1" "SELECT table_name FROM information_schema.tables WHERE table_schema='$db' AND table_type='BASE TABLE' ORDER BY 1;")
  for t in $list; do q "$1" "SELECT '$t', COUNT(*) FROM $db.\`$t\`; CHECKSUM TABLE $db.\`$t\`;"; done
  q "$1" "SELECT 'views', COUNT(*) FROM information_schema.views WHERE table_schema='$db';
    SELECT 'triggers', COUNT(*) FROM information_schema.triggers WHERE trigger_schema='$db';
    SELECT 'routines', COUNT(*) FROM information_schema.routines WHERE routine_schema='$db';
    SELECT 'events', COUNT(*) FROM information_schema.events WHERE event_schema='$db';"
}
find_pair() {
  pri=$(kubectl -n $ns get pod -l app=mysql,db-role=primary -o jsonpath='{.items[*].metadata.name}')
  case $pri in mysql-0) rep=mysql-1 ;; mysql-1) rep=mysql-0 ;; *) die "need exactly one db-role=primary, got '$pri'" ;; esac
}
save() {  # pod file: dump of lab plus its fingerprint; only complete files get the final name
  if ! dump_lab "$1" | gzip > "$2.part"; then
    # A view on a dropped table stops mysqldump (24/12). Only for the copy of the damaged state: skip such views.
    [[ $1 == "$pri" ]] || die "dump of $1 failed"
    say "dump of $1 has errors (view on a missing table?), again with --force; the copy leaves out what is broken"
    dump_lab "$1" --force 2>/dev/null | gzip > "$2.part" || true
    touch "$2.forced"
  fi
  [[ $(zcat "$2.part" | tail -1) == *"Dump completed"* ]] || die "dump of $1 is incomplete"
  sums "$1" > "$2.sum"; mv "$2.part" "$2"
}
block() { q "$pri" "SET PERSIST super_read_only=ON;"; say "writes on $pri are blocked (super_read_only=ON)"; }
unblock() { q "$pri" "SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF;"; say "writes on $pri are open again"; }
overwrite() {  # file with .sum
  say "overwrite database $db on $pri from $1"
  trap 'q "$pri" "SET GLOBAL super_read_only=ON;" || true
    say "FAIL: $pri stays read-only. Fix the cause, then run apply again, or: rollback $safety"' EXIT
  # read_only stays ON, so only root can write while this runs; a pod restart brings back super_read_only=ON.
  { echo "SET GLOBAL super_read_only=OFF; DROP DATABASE IF EXISTS $db;"; zcat "$1"; } | my "$pri"
  q "$pri" "SET GLOBAL super_read_only=ON;"
  sums "$pri" > "$W/after.sum"
  diff <(cmpsum "$1" < "$1.sum") <(cmpsum "$1" < "$W/after.sum") || die "$pri differs from the source (above: < expected, > found)"
  say "$pri has the expected content"
  trap - EXIT; trap 'exit 130' INT TERM
  unblock
  local g; g=$(gtid "$pri")
  if [[ $(q "$rep" "SELECT WAIT_FOR_EXECUTED_GTID_SET('$g', 120);" || echo error) == 0 ]] && diff <(sums "$rep") "$W/after.sum" >/dev/null; then
    say "PASS: $pri and $rep both have the restored content"
  else say "CHECK: $pri is fine and open, but replica $rep has not caught up or differs (SHOW REPLICA STATUS)"; exit 1; fi
}
# fingerprint on stdin; a --force copy may lack views, so do not compare them
cmpsum() { if [[ -f $1.forced ]]; then grep -v '^views'; else cat; fi; }
show() { sed 's/^/    /' "$1"; }
trap 'exit 130' INT TERM

case ${1:-} in
events)
  find_pair
  for f in $(q "$pri" "SHOW BINARY LOGS;" | cut -f1); do
    q "$pri" "SHOW BINLOG EVENTS IN '$f';" | awk -F'\t' -v f="$f" '
      $3 == "Gtid" { if (match($6, /[0-9a-f-]+:[0-9]+/)) g = substr($6, RSTART, RLENGTH); next }
      $3 == "Query" && $6 != "BEGIN" { sub(/IDENTIFIED.*/, "IDENTIFIED ...", $6); print f, g, substr($6, 1, 110); next }
      $3 == "Table_map" { split($6, m, /[ ()]+/); name[m[2]] = m[3]; next }   # "table_id: 92 (lab.t)"
      $3 ~ /_rows/ { split($6, m, " "); print f, g, $3, name[m[2]] }'
  done ;;
prepare)
  dump=${2:?dump file}; mode=${3:?--skip <gtid> or --to-dump}; skip=${4:-}
  [[ $mode == --to-dump || ( $mode == --skip && $skip =~ ^[0-9a-f-]{36}:[0-9]+(,[0-9a-f-]{36}:[0-9]+)*$ ) ]] || die "use --skip <uuid:n>[,<uuid:n>] or --to-dump"
  [[ -r $dump ]] || die "cannot read $dump"
  tail1=$(zcat "$dump" | tail -1); [[ $tail1 == *"Dump completed"* ]] || die "$dump is not a complete dump"
  [[ ! -f $W/safety ]] || die "an apply is unfinished: apply again or rollback $(<"$W/safety")"
  find_pair
  ! kubectl get ns $rns >/dev/null 2>&1 || die "namespace $rns exists: run cleanup first"
  rm -f "${W:?}/ready"
  img=$(kubectl -n $ns get sts mysql -o jsonpath='{.spec.template.spec.containers[0].image}')
  say "primary $pri, replica $rep, dump $dump, $mode $skip"
  kubectl apply -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $rns
  labels:
    pod-security.kubernetes.io/enforce: restricted
---
apiVersion: v1
kind: Pod
metadata:
  name: restore
  namespace: $rns
spec:
  enableServiceLinks: false
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 999
    runAsGroup: 999
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: mysql
      image: $img
      args: [--server-id=199, --gtid-mode=ON, --enforce-gtid-consistency=ON, --skip-log-bin, --relay-log=relay, --skip-name-resolve, --innodb-buffer-pool-size=128M, --performance-schema=OFF]
      env:
        - {name: MYSQL_ALLOW_EMPTY_PASSWORD, value: "yes"}
      resources:
        requests: {cpu: 100m, memory: 320Mi}
        limits: {memory: 640Mi}
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: [ALL]}
      volumeMounts:
        - {name: data, mountPath: /var/lib/mysql}
  volumes:
    - name: data
      emptyDir: {sizeLimit: 1Gi}
EOF
  kubectl -n $rns wait pod/restore --for=condition=Ready --timeout=180s
  say "waiting for mysqld on the spare (1-3 min on the HDD)"
  for ((i = 0; ; i++)); do
    # no grep -q: with pipefail an early exit would look like a failure
    kubectl -n $rns logs restore 2>/dev/null | grep 'ready for connections.*port: 3306' >/dev/null && break
    ((i < 300)) || die "spare not ready after 600 s"
    sleep 2
  done
  say "load the dump into the spare"
  # The dump also replaces mysql.user; give root its empty password back in the same session (exec only, no Service).
  { echo "RESET BINARY LOGS AND GTIDS;"; zcat "$dump"; echo "FLUSH PRIVILEGES; ALTER USER 'root'@'localhost' IDENTIFIED BY '';"; } | my spare
  if [[ $mode == --skip ]]; then
    d=$(gtid spare)
    [[ $(q "$pri" "SELECT GTID_SUBSET(@@gtid_purged, '$d');") == 1 ]] || die "$pri no longer has the binlogs since this dump (kept 3 days): use a newer dump, or --to-dump"
    for g in ${skip//,/ }; do
      [[ $(q "$pri" "SELECT GTID_SUBSET('$g', @@gtid_executed);") == 1 ]] || die "$g was never executed on $pri"
      [[ $(q spare "SELECT GTID_SUBSET('$g', @@gtid_executed);") == 0 ]] || die "$g is already inside the dump: use an older dump"
      q spare "SET GTID_NEXT='$g'; BEGIN; COMMIT; SET GTID_NEXT='AUTOMATIC';"
    done
    pw=$(kubectl -n $ns get secret mysql-secrets -o go-template='{{index .data "repl" | base64decode}}')
    my spare <<SQL
CHANGE REPLICATION SOURCE TO SOURCE_HOST='$pri.mysql-headless.$ns.svc.cluster.local', SOURCE_USER='repl', SOURCE_PASSWORD='$pw',
  SOURCE_AUTO_POSITION=1, SOURCE_SSL=1, GET_SOURCE_PUBLIC_KEY=1, SOURCE_CONNECT_RETRY=5;
START REPLICA;
SQL
    [[ $(q spare "SELECT WAIT_FOR_EXECUTED_GTID_SET('$(gtid "$pri")', 180);") == 0 ]] || { my spare <<<'SHOW REPLICA STATUS\G' | grep -E 'Running:|Last_.*Error:'; die "spare did not catch up with $pri"; }
  fi
  echo "$pri $mode" > "$W/ready"
  sums "$pri" > "$W/now.sum"; sums spare > "$W/spare.sum"
  say "now on $pri:"; show "$W/now.sum"; say "on the spare:"; show "$W/spare.sum"
  say "check the spare with: sql \"SELECT ...\". Nothing changed on $pri yet. Then: apply" ;;
sql) my spare -t <<<"${2:?query}" ;;
apply)
  [[ -f $W/ready ]] || die "run prepare first"
  read -r was mode < "$W/ready"; find_pair
  [[ $pri == "$was" ]] || die "primary was $was at prepare, now $pri: cleanup and prepare again"
  if [[ -f $W/safety ]]; then safety=$(<"$W/safety"); say "second attempt, copy from before the first one: $safety"
  else
    [[ $(q "$pri" "SELECT @@super_read_only;") == 0 ]] || die "$pri is read-only, not the state apply expects"
    trap 'unblock; say "FAIL: nothing was overwritten"' EXIT
    block
    if [[ $mode == --skip ]]; then
      [[ $(q spare "SELECT WAIT_FOR_EXECUTED_GTID_SET('$(gtid "$pri")', 120);") == 0 ]] || die "spare did not catch up"
      q spare "STOP REPLICA;"
    fi
    safety=$W/before-$(date +%Y%m%d-%H%M%S).sql.gz
    save "$pri" "$safety"; say "copy of the current $db: $safety"
    save spare "$W/new.sql.gz"
    echo "$safety" > "$W/safety"
  fi
  overwrite "$W/new.sql.gz"
  rm -f "${W:?}/safety" "${W:?}/ready"
  say "done. Undo: rollback $safety   Spare pod: cleanup" ;;
rollback)
  safety=${2:?file saved by apply}; [[ -r $safety && -r $safety.sum ]] || die "need $safety and $safety.sum"
  find_pair; block; overwrite "$safety"; rm -f "${W:?}/safety" ;;
cleanup)
  [[ ! -f $W/safety ]] || die "an apply is unfinished: apply again or rollback $(<"$W/safety")"
  kubectl delete ns $rns --wait=true --timeout=120s
  rm -f "${W:?}/ready" "${W:?}/new.sql.gz" "${W:?}/new.sql.gz.sum" "${W:?}/now.sum" "${W:?}/spare.sum" "${W:?}/after.sum"
  ls -la "$W" ;;
*) sed -n '2,16p' "$0"; exit 2 ;;
esac
