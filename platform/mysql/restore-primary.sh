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
#   bash restore-primary.sh cleanup                         delete the spare pod (saved copies stay); opens writes again
#                                                           if a failed run left them blocked before overwriting
# The mysql image has no mysqlbinlog (24/12), hence the spare replica. Run on host2 with bash.
# Writes are blocked with super_read_only=ON on the primary. It stays ON after a failure on purpose: users keep a
# read-only database instead of a half-loaded one, and talos-watchdog never labels a read-only pod as primary.
# Clients that use root (writer.sh) are not blocked during the load: stop them before apply/rollback.
# State in $W: ready = prepare finished; blocked = this script blocked writes on that pod; safety = lab is being
# overwritten ("<copy> <pod> <source file>"). A lost ssh connection does not stop apply/rollback: see $W/log.
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
ns=mysql; rns=mysql-restore; db=lab
W=${WORK_DIR:-$HOME/talos-kvm/mysql-restore-work}; umask 077; mkdir -p "$W"
trap '' PIPE HUP; exec 3>&1   # fd 3: say must reach the terminal also from a function whose output goes to a file
out() { { cat "$1" >> "$W/log"; } 2>/dev/null || true; { cat "$1" >&3; } 2>/dev/null || true; }
say() { local m; m="$(date +%T) $*"; { echo "$m" >> "$W/log"; } 2>/dev/null || true; { echo "$m" >&3; } 2>/dev/null || true; }
told=0
die() { told=1; say "STOP: $*"; exit 1; }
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
caught_up() {  # pod seconds: has it everything the primary has? An unreadable GTID set counts as no.
  local g; g=$(gtid "$pri") || return 1
  [[ $g == *:* ]] || return 1
  [[ $(q "$1" "SELECT WAIT_FOR_EXECUTED_GTID_SET('$g', $2);") == 0 ]]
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
put() { echo "$2" > "$W/$1.new"; sync "$W/$1.new"; mv "$W/$1.new" "$W/$1"; sync "$W"; }  # state file, never half written
find_pair() {
  local known src
  pri=$(kubectl -n $ns get pod -l app=mysql,db-role=primary -o jsonpath='{.items[*].metadata.name}')
  case $pri in mysql-0) rep=mysql-1; return 0 ;; mysql-1) rep=mysql-0; return 0 ;; ?*) die "need exactly one db-role=primary, got '$pri'" ;; esac
  # A pod recreated while its writes are blocked has no label, and talos-watchdog only labels a writable pod.
  for known in $(cat "$W/blocked" 2>/dev/null) $(cut -d' ' -f2 "$W/safety" 2>/dev/null); do
    case $known in mysql-0) rep=mysql-1 ;; mysql-1) rep=mysql-0 ;; *) continue ;; esac
    src=$(my "$rep" <<<'SHOW REPLICA STATUS\G' | awk '$1 == "Source_Host:" {print $2}')
    if [[ $src == "$known".* ]]; then pri=$known; say "$pri has no db-role label; using it, $rep replicates from it"; return 0; fi
  done
  die "no pod has db-role=primary. Label the right one, then run this again: kubectl -n $ns label pod <pod> db-role=primary"
}
list_events() {
  local f
  for f in $(q "$pri" "SHOW BINARY LOGS;" | cut -f1); do
    q "$pri" "SHOW BINLOG EVENTS IN '$f';" | awk -F'\t' -v f="$f" '
      $3 == "Gtid" { if (match($6, /[0-9a-f-]+:[0-9]+/)) g = substr($6, RSTART, RLENGTH); next }
      $3 == "Query" && $6 != "BEGIN" { sub(/IDENTIFIED.*/, "IDENTIFIED ...", $6); print f, g, substr($6, 1, 110); next }
      $3 == "Table_map" { split($6, m, /[ ()]+/); name[m[2]] = m[3]; next }   # "table_id: 92 (lab.t)"
      $3 ~ /_rows/ { split($6, m, " "); print f, g, $3, name[m[2]] }'
  done
}
save() {  # pod file: dump of lab plus its fingerprint; only complete files get the final name
  if [[ $1 == "$pri" && $(has_db) == 0 ]]; then
    say "$pri has no database $db, the copy is an empty one"
    printf 'CREATE DATABASE %s;\nUSE %s;\n-- Dump completed\n' "$db" "$db" | gzip > "$2.part"
  elif ! dump_lab "$1" 2>"$W/dump.err" | gzip > "$2.part"; then
    # A view on a dropped table (error 1356) stops mysqldump (24/12). Only for the copy of the damaged state: skip such
    # views. Any other error, e.g. a lost connection, must not produce a copy: --force would leave out tables.
    only1356 || { out "$W/dump.err"; die "dump of $1 failed"; }
    [[ $1 != spare ]] || { out "$W/dump.err"; die "the spare has a view on a missing table: sql \"DROP VIEW $db.<name>\", then run apply again"; }
    say "dump of $1 has a view on a missing table, again with --force; the copy leaves out such views"
    dump_lab "$1" --force 2>"$W/dump.err" | gzip > "$2.part" || true
    only1356 || { out "$W/dump.err"; die "dump of $1 failed"; }
    touch "$2.forced"
  fi
  [[ $(zcat "$2.part" | tail -1) == *"Dump completed"* ]] || die "dump of $1 is incomplete"
  sums "$1" > "$2.sum"; mv "$2.part" "$2"; sync "$2" "$2.sum" "$W"   # on disk before anything is dropped
}
has_db() { q "$pri" "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='$db';"; }
only1356() { grep 1356 "$W/dump.err" >/dev/null && ! grep -v -e 1356 -e '^command terminated' -e '^Defaulted' "$W/dump.err" | grep . >/dev/null; }
ro() { q "$1" "SELECT @@read_only OR @@super_read_only;"; }  # stays 1 during the load, when super_read_only is 0
block() { put blocked "$pri"; q "$pri" "SET PERSIST read_only=ON; SET PERSIST super_read_only=ON;"; say "writes on $pri are blocked (super_read_only=ON)"; }
unblock() {
  local i
  for i in 1 2 3; do
    if q "$pri" "SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF;"; then
      rm -f "${W:?}/blocked"; say "writes on $pri are open again"; return 0
    fi
    sleep 5
  done
  say "FAIL: could not open writes on $pri, it is still READ-ONLY. When it answers again run: cleanup"; return 1
}
overwrite() {  # file with .sum; $safety = copy to go back to
  local note="" off
  [[ -s $1.sum ]] && gzip -t "$1" || die "cannot use $1, nothing dropped"
  say "overwrite database $db on $pri from $1"
  trap 'q "$pri" "SET GLOBAL super_read_only=ON;" || true
    say "FAIL: $pri stays read-only. Fix the cause, then run the same command again, or: rollback $safety"' EXIT
  put safety "$safety $pri $1"
  # read_only stays ON, so only root can write while this runs; a pod restart brings back super_read_only=ON.
  { echo "SET GLOBAL super_read_only=OFF; DROP DATABASE IF EXISTS $db;"; zcat "$1"; } | my "$pri"
  q "$pri" "SET GLOBAL super_read_only=ON;"
  sums "$pri" > "$W/after.sum"
  diff <(cmpsum "$1" < "$1.sum") <(cmpsum "$1" < "$W/after.sum") || die "$pri differs from the source (above: < expected, > found)"
  say "$pri has the expected content"
  # Compare the replica while writes are still blocked: a client write in between would look like a difference.
  if ! caught_up "$rep" 60; then note="has not caught up"
  elif ! diff <(sums "$rep") "$W/after.sum" >/dev/null; then note="differs"; fi
  # From here on the content is final. Forget the overwrite BEFORE opening writes, so nothing can repeat it over new rows.
  rm -f "${W:?}/safety" "${W:?}/ready"
  trap 'say "FAIL: $pri has the restored content but may still be read-only. Run: cleanup"' EXIT
  unblock
  trap - EXIT
  off=$(q "$pri" "SELECT GROUP_CONCAT(event_name) FROM information_schema.events WHERE event_schema='$db' AND status LIKE '%SIDE_DISABLED';" || true)
  [[ -z $off || $off == NULL ]] || say "NOTE: the dump came from a replica, these events are disabled: $off (ALTER EVENT ... ENABLE)"
  if [[ -z $note ]]; then say "PASS: $pri and $rep both have the restored content"
  else say "CHECK: $pri is restored and open, but replica $rep $note. Fix the replica (SHOW REPLICA STATUS), do not restore again"; exit 1; fi
}
unfinished() {  # apply|rollback, and safety exists: may the interrupted overwrite be repeated?
  local was from keep r
  state
  if [[ $1 == apply ]]; then
    [[ $from == */new-* ]] || die "a rollback is unfinished: rollback $from"
    [[ $pri == "$was" ]] || die "primary was $was, now $pri. To put the restored content there: rollback $from"
    new=$from
  fi
  if [[ $pri == "$was" ]]; then
    r=$(ro "$pri")
    [[ $r == 1 ]] || die "writes on $pri were opened by hand: overwriting now would lose new rows. To keep the current content: cleanup"
  else trap 'unblock || true; say "FAIL: nothing was overwritten on $pri"' EXIT; fi   # promoted since, clients use it
  block
  # Never drop anything without a copy: rows of a promoted pod, or of a root client during the first load.
  keep=$W/before-retry-$(date +%Y%m%d-%H%M%S).sql.gz
  save "$pri" "$keep"; say "copy of $db as it is now: $keep"; show "$keep.sum"
  [[ $pri == "$was" ]] || safety=$keep
}
state() {  # reads $W/safety into safety, was, from
  read -r safety was from < "$W/safety" || true
  [[ -n $safety && -n $was && -n $from ]] && return 0
  say "copies (rows, checksum):"; for f in "$W"/before-*.sql.gz "$W"/new-*.sql.gz; do [[ ! -f $f.sum ]] || say "$f: $(head -4 "$f.sum" | tr '\n\t' '  ')"; done
  die "$W/safety is damaged and $db may be half loaded. Delete that file, then rollback one of these copies (before-retry-* may be half loaded)"
}
# fingerprint on stdin; a --force copy may lack views, so do not compare them
cmpsum() { if [[ -f $1.forced ]]; then grep -v '^views'; else cat; fi; }
show() { sed 's/^/    /' "$1" > "$W/show"; out "$W/show"; rm -f "${W:?}/show"; }
trap 'exit 130' INT TERM

cmd=${1:-}
case ${1:-} in prepare|apply|rollback|cleanup) exec 9>"$W/lock"; flock -n 9 || die "another run is still working, see $W/log"
  trap 'rc=$?; ((rc == 0 || told)) || say "FAIL: $cmd stopped (rc $rc). Fix the cause and run the same command again"' EXIT ;; esac
case ${1:-} in
events) find_pair; list_events ;;
prepare)
  dump=${2:?dump file}; mode=${3:?--skip <gtid> or --to-dump}; skip=${4:-}
  [[ $mode == --to-dump || ( $mode == --skip && $skip =~ ^[0-9a-f-]{36}:[0-9]+(,[0-9a-f-]{36}:[0-9]+)*$ ) ]] || die "use --skip <uuid:n>[,<uuid:n>] or --to-dump"
  [[ -r $dump ]] || die "cannot read $dump"
  tail1=$(zcat "$dump" | tail -1); [[ $tail1 == *"Dump completed"* ]] || die "$dump is not a complete dump"
  [[ ! -f $W/safety && ! -f $W/blocked ]] || die "an earlier run is unfinished: apply again, rollback, or cleanup"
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
    caught_up spare 180 || { my spare <<<'SHOW REPLICA STATUS\G' | grep -E 'Running:|Last_.*Error:'; die "spare did not catch up with $pri"; }
  fi
  # Replaying an earlier restore is fine when its result was right, and brings back wrong data when it was not.
  if [[ $mode == --skip ]]; then
    for g in $(list_events | grep -i "DROP DATABASE.*$db" | awk '{print $2}' || true); do
      [[ ,$skip, == *",$g,"* || $(q "$pri" "SELECT GTID_SUBSET('$g', '$d');") == 1 ]] || say "NOTE: $db was dropped after this dump by $g (an earlier apply/rollback?), and that is replayed too: check the rows on the spare"
    done
  fi
  put ready "$pri $mode"
  sums "$pri" > "$W/now.sum"; sums spare > "$W/spare.sum"
  say "now on $pri:"; show "$W/now.sum"; say "on the spare:"; show "$W/spare.sum"
  say "check the spare with: sql \"SELECT ...\". Nothing changed on $pri yet. Then: apply" ;;
sql) my spare -t <<<"${2:?query}" ;;
apply)
  if [[ ! -f $W/ready ]]; then
    [[ ! -f $W/blocked ]] || die "nothing to apply, but writes may still be blocked by an earlier run: cleanup"
    die "run prepare first"
  fi
  read -r was mode < "$W/ready" || true
  [[ -n $was && -n $mode ]] || die "$W/ready is damaged: cleanup and prepare again"
  find_pair
  if [[ -f $W/safety ]]; then unfinished apply; say "second attempt, copy from before the first one: $safety"
  else
    [[ $pri == "$was" ]] || die "primary was $was at prepare, now $pri: cleanup and prepare again"
    r=$(ro "$pri"); [[ $r == 0 || -f $W/blocked ]] || die "$pri is read-only, not the state apply expects"
    trap 'unblock || true; say "FAIL: nothing was overwritten"' EXIT
    block
    if [[ $mode == --skip ]]; then
      q spare "START REPLICA;" 2>/dev/null || true   # stopped by an earlier failed apply
      caught_up spare 120 || die "spare did not catch up"
      q spare "STOP REPLICA;"
    fi
    ts=$(date +%Y%m%d-%H%M%S); safety=$W/before-$ts.sql.gz; new=$W/new-$ts.sql.gz
    save "$pri" "$safety"; say "copy of the current $db: $safety"
    save spare "$new"
  fi
  overwrite "$new"
  say "done. Undo: rollback $safety   Spare pod: cleanup" ;;
rollback)
  file=${2:?file saved by apply}; [[ -r $file && -r $file.sum ]] || die "need $file and $file.sum"
  file=$(realpath "$file")
  find_pair
  if [[ -f $W/safety ]]; then unfinished rollback
  else
    r=$(ro "$pri"); [[ $r == 0 || -f $W/blocked ]] || die "$pri is read-only, not the state rollback expects"
    trap 'unblock || true; say "FAIL: nothing was overwritten"' EXIT
    block
    safety=$W/before-rollback-$(date +%Y%m%d-%H%M%S).sql.gz
    save "$pri" "$safety"; say "rows written since then leave $db; copy of the current state: $safety"
    say "now on $pri:"; show "$safety.sum"; say "after the rollback:"; show "$file.sum"
  fi
  overwrite "$file"
  say "done. Undo: rollback $safety" ;;
cleanup)
  if [[ -f $W/safety ]]; then
    find_pair; state
    r=$(ro "$pri"); [[ $pri == "$was" && $r == 0 ]] || die "an apply or rollback is unfinished: run it again, or rollback $safety"
    say "writes on $pri were opened by hand: keep its current content. Copy from before: $safety"
    rm -f "${W:?}/safety" "${W:?}/blocked"
  elif [[ -f $W/blocked ]]; then
    find_pair
    r=$(ro "$pri"); if [[ $r == 0 ]]; then rm -f "${W:?}/blocked"; else unblock; fi
  fi
  kubectl delete ns $rns --ignore-not-found --wait=true --timeout=120s
  rm -f "${W:?}/ready" "${W:?}/now.sum" "${W:?}/spare.sum" "${W:?}/after.sum" "${W:?}/dump.err"
  ls -la "$W" ;;
*) sed -n '2,21p' "$0"; exit 2 ;;
esac
