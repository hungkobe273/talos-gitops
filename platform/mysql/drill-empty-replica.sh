#!/bin/bash
# Drill for restore-empty.sh one (docs/khoi-phuc-mysql.md, section 2b): the REPLICA loses its volume and is rebuilt from the
# newest dump plus the binlogs of the primary. The primary is never touched except for 2 marker rows in lab.t.
# The old volume is kept: class local-path-retain leaves its PV as Released (name printed, remove it by hand later).
# Run on host2: bash drill-empty-replica.sh      about 3-5 minutes; until the end only the primary and the dumps hold the data
# Refuses to start unless there is one writable primary, the replica runs without lag, both have the same data and the
# newest dump is less than 1 day old. PASS = same checksums and GTIDs on both pods, marker rows included.
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
dir=$(cd "$(dirname "$0")" && pwd); B=$HOME/talos-kvm/mysql-backups; K="kubectl -n mysql"
say() { echo "$(date +%T) $*"; }
die() { say "STOP: $*"; exit 1; }
q() { $K exec -i "$1" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -N' <<<"$2"; }
gtid() { q "$1" "SELECT REPLACE(@@gtid_executed, '\n', '');"; }
sums() {  # "<table> <checksum>" for every table of lab
  local t; t=$(q "$1" "SELECT GROUP_CONCAT(CONCAT('lab.\`', table_name, '\`') ORDER BY table_name) FROM information_schema.tables WHERE table_schema='lab' AND table_type='BASE TABLE';")
  [[ $t == lab.* ]] || die "$1 has no table in lab"
  q "$1" "CHECKSUM TABLE $t;"
}
same() {  # replica has everything the primary had a moment ago, and the same content
  local g a b; g=$(gtid "$pri")
  [[ $(q "$rep" "SELECT WAIT_FOR_EXECUTED_GTID_SET('$g', 60);") == 0 ]] || die "$rep is behind"
  a=$(sums "$pri"); b=$(sums "$rep"); [[ $a == "$b" ]] || die "checksums differ: $pri '$a', $rep '$b'"
  [[ $(gtid "$rep") == "$(gtid "$pri")" ]] || die "GTIDs differ (is somebody writing?)"
}

pri=$($K get pod -l app=mysql,db-role=primary -o jsonpath='{.items[*].metadata.name}')
case $pri in mysql-0) rep=mysql-1 ;; mysql-1) rep=mysql-0 ;; *) die "need exactly one primary, got '$pri'" ;; esac
[[ $(q "$pri" "SELECT @@super_read_only;") == 0 ]] || die "$pri is read-only"
[[ -z $(q "$pri" "SHOW REPLICA STATUS;") ]] || die "$pri is itself a replica"
[[ $(q "$rep" "SELECT @@super_read_only;") == 1 ]] || die "$rep is not read-only, is it really the replica?"
st=$($K exec -i "$rep" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot' <<<"SHOW REPLICA STATUS\G")   # -N would drop the names
[[ $(grep -cE '^ *Replica_(IO|SQL)_Running: Yes' <<<"$st") == 2 ]] || die "replication on $rep does not run"
same
dump=$(ls -t "$B"/mysql-*.sql.gz | head -1)
[[ -n $(find "$dump" -mmin -1440) ]] || die "newest dump is older than 1 day: $dump"
zcat "$dump" | tail -1 | grep -q 'Dump completed' || die "$dump is not complete"
pv=$($K get pvc "data-$rep" -o jsonpath='{.spec.volumeName}')
[[ $(kubectl get pv "$pv" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}') == Retain ]] || die "PV $pv is not Retain, its data would be deleted"
uid=$($K get pod "$rep" -o jsonpath='{.metadata.uid}')
say "primary $pri, replica $rep, dump $(basename "$dump")"
say "before: $(sums "$pri" | tr '\t\n' '  ')"

q "$pri" "INSERT INTO lab.t(ts,src) VALUES(NOW(3),'after-dump'); INSERT INTO lab.t(ts,src) VALUES(NOW(3),'after-dump');"
say "2 marker rows written to $pri. $rep loses its volume, old data stays in PV $pv"
$K delete pvc "data-$rep" --wait=false; $K delete pod "$rep" --wait=true --timeout=120s
ok=0
for ((i = 0; i < 100; i++)); do
  s=$($K get pod "$rep" -o jsonpath='{.metadata.uid} {.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [[ $s == *" True" && $s != "$uid "* ]] && { ok=1; break; }
  sleep 3
done
((ok)) || die "$rep not Ready after 5 minutes ($s). $pri still has all data. Look at: kubectl -n mysql describe pod $rep"
new=$($K get pvc "data-$rep" -o jsonpath='{.spec.volumeName}')
[[ $new != "$pv" ]] || die "$rep still has its old volume"
say "$rep Ready on the new volume $new"
bash "$dir/restore-empty.sh" one "$dump" "$rep"
same
[[ $(q "$rep" "SELECT @@super_read_only;") == 1 ]] || die "$rep is not read-only"
say "after:  $(sums "$rep" | tr '\t\n' '  ')"
say "PASS: $rep rebuilt, same content and GTIDs as $pri. Old volume: PV $pv ($(kubectl get pv "$pv" -o jsonpath='{.status.phase}'))"
