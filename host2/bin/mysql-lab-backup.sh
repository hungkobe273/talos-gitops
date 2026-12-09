#!/bin/bash
# mysqldump of the lab MySQL (namespace mysql) from the REPLICA, so the primary is not loaded.
# Runs at 16:45 after the etcd snapshot and Keycloak dump (drop-in 18-mysql-lab.conf); the newest
# dump goes into the encrypted offsite bundle. Lab data only: any failure prints a warning and
# exits 0, so it never fails the backup unit (that would also block talos-cluster-stop.sh).
# Restore: gunzip -c mysql-*.sql.gz | kubectl -n mysql exec -i <primary> -c mysql -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD"'
set -uo pipefail
umask 077
B=$HOME/talos-kvm; OUT=$B/mysql-backups; KEEP=7
export KUBECONFIG="${KUBECONFIG:-$B/kubeconfig}"
KC="kubectl --request-timeout=20s -n mysql"
warn() { echo "WARN mysql-lab-backup: $*" >&2; exit 0; }
$KC get statefulset mysql >/dev/null 2>&1 || { echo "mysql-lab-backup: no StatefulSet mysql, skip"; exit 0; }
# Replica = a Ready mysql pod without db-role=primary; fall back to the primary if none.
POD=$($KC get pod -l 'app=mysql,db-role!=primary' -o jsonpath='{range .items[?(@.status.containerStatuses[0].ready==true)]}{.metadata.name}{"\n"}{end}' | head -1)
[ -n "$POD" ] || POD=$($KC get pod -l app=mysql,db-role=primary -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
[ -n "$POD" ] || warn "no Ready mysql pod"
mkdir -p "$OUT"
F="$OUT/mysql-$(date +%Y%m%d-%H%M)-$POD.sql.gz"
$KC exec "$POD" -c mysql -- sh -c 'mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction --all-databases --triggers --routines --events --source-data=2 2>/dev/null' \
  | gzip > "$F.part" || { rm -f "$F.part"; warn "mysqldump from $POD failed"; }
zcat "$F.part" | tail -1 | grep -q "Dump completed" || { rm -f "$F.part"; warn "dump from $POD incomplete"; }
mv "$F.part" "$F"
ls -1t "$OUT"/mysql-*.sql.gz | tail -n +$((KEEP+1)) | xargs -r rm -f
echo "mysql-lab-backup: $F $(du -h "$F" | cut -f1)"
