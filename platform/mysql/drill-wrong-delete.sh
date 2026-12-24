#!/bin/bash
# Drill for restore-primary.sh (docs/khoi-phuc-mysql.md, section 3). LAB DATA: really deletes rows of lab.t on the
# primary. Takes a fresh dump, inserts 2 rows, deletes the 50 oldest rows, prints the next command.
# Run on host2: bash drill-wrong-delete.sh   Expected after the restore: rows at the dump + 2.
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
dir=$(cd "$(dirname "$0")" && pwd); B=$HOME/talos-kvm/mysql-backups
say() { echo "$(date +%T) $*"; }
die() { say "STOP: $*"; exit 1; }
q() { kubectl -n mysql exec -i "$1" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -N lab' <<<"$2"; }
pri=$(kubectl -n mysql get pod -l app=mysql,db-role=primary -o jsonpath='{.items[*].metadata.name}')
case $pri in mysql-0) rep=mysql-1 ;; mysql-1) rep=mysql-0 ;; *) die "need exactly one primary, got '$pri'" ;; esac
! kubectl get ns mysql-restore >/dev/null 2>&1 || die "namespace mysql-restore exists"
[[ $(q "$pri" "SELECT @@super_read_only;") == 0 ]] || die "$pri is read-only"
g=$(q "$pri" "SELECT REPLACE(@@gtid_executed, '\n', '');")
[[ $(q "$rep" "SELECT WAIT_FOR_EXECUTED_GTID_SET('$g', 20);") == 0 ]] || die "$rep is behind"
before=$(ls -t "$B"/mysql-*.sql.gz | head -1)
"$HOME/bin/mysql-lab-backup.sh"
dump=$(ls -t "$B"/mysql-*.sql.gz | head -1)
[[ $dump != "$before" ]] || die "no new dump, nothing deleted"
n=$(q "$pri" "SELECT COUNT(*) FROM t;")
q "$pri" "INSERT INTO t(ts,src) VALUES(NOW(3),'after-dump'); INSERT INTO t(ts,src) VALUES(NOW(3),'after-dump');"
q "$pri" "DELETE FROM t ORDER BY id LIMIT 50;"
gtid=$(bash "$dir/restore-primary.sh" events | grep 'Delete_rows lab.t' | tail -1 | awk '{print $2}')
say "$pri: $n rows at the dump, +2, -50, now $(q "$pri" "SELECT COUNT(*) FROM t;"). Expected after the restore: $((n + 2))"
say "wrong transaction: $gtid. Next:"
echo "bash ~/talos-gitops/platform/mysql/restore-primary.sh prepare $dump --skip $gtid"
