#!/bin/bash
# mysqldump of the lab MySQL (namespace mysql) from the REPLICA, so the primary is not loaded.
# Runs at 16:45 after the etcd snapshot and Keycloak dump (drop-in 18-mysql-lab.conf); the newest
# dump goes into the encrypted offsite bundle. Lab data only: any failure prints a warning and
# exits 0, so it never fails the backup unit (that would also block talos-cluster-stop.sh).
# The result goes to $STATUS as "<running|ok|partial|fail|skip> <epoch> <text>"; talos-watchdog.sh (mysql_backup) reports
# partial, fail, or no run at all to Telegram (24/12). After fixing the cause run this script again to clear it.
# partial = the file is saved as partial-mysql-*, so the offsite bundle and the runbook keep using the last good dump:
# a view on a dropped table (dumped with --force, without that view), no table in lab at all (e.g. an empty pod that
# lost its volume), or a restore-primary.sh run that is not finished.
# Restore: docs/khoi-phuc-mysql.md. Do not pipe this dump into a live primary: it sets GTID_PURGED and SQL_LOG_BIN=0.
set -uo pipefail
umask 077
B=$HOME/talos-kvm; OUT=$B/mysql-backups; KEEP=14; KEEP_PARTIAL=3; STATUS=$B/.mysql-backup-status
export KUBECONFIG="${KUBECONFIG:-$B/kubeconfig}"
KC="kubectl --request-timeout=20s -n mysql"
status() { echo "$1 $(date +%s) ${*:2}" > "$STATUS.new" && mv "$STATUS.new" "$STATUS"; }
warn() { echo "WARN mysql-lab-backup: $*" >&2; status fail "$*"; exit 0; }
skip() { echo "mysql-lab-backup: $*, skip"; status skip "$*"; exit 0; }
status running "started"
want=$($KC get statefulset mysql --ignore-not-found -o jsonpath='{.spec.replicas}' 2>/dev/null) || warn "cannot read StatefulSet mysql"
[ -n "$want" ] || skip "no StatefulSet mysql"
[ "$want" != 0 ] || skip "mysql is scaled to 0"
# Replica = a Ready mysql pod without db-role=primary; fall back to the primary if none.
POD=$($KC get pod -l 'app=mysql,db-role!=primary' -o jsonpath='{range .items[?(@.status.containerStatuses[0].ready==true)]}{.metadata.name}{"\n"}{end}' | head -1)
[ -n "$POD" ] || POD=$($KC get pod -l app=mysql,db-role=primary -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
[ -n "$POD" ] || warn "no Ready mysql pod"
mkdir -p "$OUT"
F="$OUT/mysql-$(date +%Y%m%d-%H%M)-$POD.sql.gz"
ERR=$(mktemp); trap 'rm -f "$ERR"' EXIT
dump() {  # [--force]; password from the environment, so stderr holds only real errors
  $KC exec "$POD" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot "$@"' sh "$@" --single-transaction --all-databases --triggers --routines --events --source-data=2 2>"$ERR" | gzip > "$F.part"
}
complete() { [[ $(zcat "$F.part" 2>/dev/null | tail -1) == *"Dump completed"* ]]; }
errors() { grep -v -e '^command terminated' -e '^Defaulted' "$ERR"; }
why() { errors | head -1 | cut -c1-150; }
lab_tables() { zcat "$F.part" | awk '/^-- Current Database: /{lab = /`lab`/} lab && /^CREATE TABLE /{n++} END{print n + 0}'; }
restoring() {  # checked before and after the dump: a restore may end while the dump runs
  if [ -f "$B/mysql-restore-work/safety" ]; then echo "restore-primary.sh was not finished, lab may be half loaded"
  elif grep -qs "^loading" "$B/mysql-restore-work/empty-$POD"; then echo "restore-empty.sh was not finished, $POD is half loaded"; fi
}
busy=$(restoring)
result=ok; note=""
if ! dump || ! complete; then
  note=$(why)
  # Second try. Fine without errors (the first one was e.g. a lost connection). With errors keep it only if every one is
  # 1356, a broken view: after a lost connection --force may write "Dump completed" with tables missing.
  if dump --force; then note=""
  else
    result=partial; note=$(why)
    { [ -n "$note" ] && ! errors | grep -v 1356 | grep . >/dev/null; } || { rm -f "$F.part"; warn "mysqldump from $POD failed: ${note:-no error text}"; }
  fi
  complete || { rm -f "$F.part"; warn "mysqldump from $POD is incomplete: ${note:-no error text}"; }
fi
if [ "$(lab_tables)" = 0 ]; then result=partial; note="no table in database lab on $POD"; fi
busy=${busy:-$(restoring)}; if [ -n "$busy" ]; then result=partial; note=$busy; fi
if [ $result = ok ]; then
  mv "$F.part" "$F"
  ls -1t "$OUT"/mysql-*.sql.gz | tail -n +$((KEEP+1)) | xargs -r rm -f
else
  P="$OUT/partial-$(basename "$F")"; mv "$F.part" "$P"; F=$P
  ls -1t "$OUT"/partial-mysql-*.sql.gz | tail -n +$((KEEP_PARTIAL+1)) | xargs -r rm -f
fi
if [ $result = ok ]; then echo "mysql-lab-backup: $F $(du -h "$F" | cut -f1)"
else echo "WARN mysql-lab-backup: $F is partial: $note" >&2; fi
status $result "$(basename "$F") $note"
