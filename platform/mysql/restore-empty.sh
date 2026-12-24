#!/bin/bash
# Loads a daily dump into MySQL pods that lost their data (docs/khoi-phuc-mysql.md, section 2). Run on host2 with bash.
#   bash restore-empty.sh both <dump>             both pods are empty: load both, mysql-0 becomes primary
#   bash restore-empty.sh one <dump> <empty pod>  the other pod is the labelled primary and still has the data
# A run that was interrupted can be repeated with the same command.
# Refuses a pod that still has tables in lab or knows transactions of the dump (it is not a new volume), and a dump without lab tables (e.g. taken from an empty server).
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
W=${WORK_DIR:-$HOME/talos-kvm/mysql-restore-work}; mkdir -p "$W"
dir=$(cd "$(dirname "$0")" && pwd)
say() { echo "$(date +%T) $*"; }
die() { say "STOP: $*"; exit 1; }
my() { kubectl -n mysql exec -i "$1" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -N'; }
other() { case $1 in mysql-0) echo mysql-1 ;; mysql-1) echo mysql-0 ;; *) die "unknown pod $1" >&2 ;; esac; }
mode=${1:-}; dump=${2:-}
case $mode in both) pods="mysql-0 mysql-1" ;; one) pods=${3:?empty pod}; src=$(other "$pods") ;; *) sed -n '2,6p' "$0"; exit 2 ;; esac
[[ -r $dump ]] || die "cannot read dump '$dump'"
[[ $(zcat "$dump" | tail -1) == *"Dump completed"* ]] || die "$dump is not a complete dump"
n=$(zcat "$dump" | awk '/^-- Current Database: /{lab = /`lab`/} lab && /^CREATE TABLE /{n++} END{print n + 0}')
((n > 0)) || die "$dump has no table of database lab"
set=$(zcat "$dump" | awk '/^SET @@GLOBAL.GTID_PURGED=/{f=1} f{print} f && /;$/{f=0}' | tr -d '\n' | sed "s/^[^']*'+'[^']*'//; s/'.*//")
[[ $set == *:* ]] || die "$dump has no GTID_PURGED"
gt() { my "$1" <<<"SELECT $2;"; }
todo=""
for p in $pods; do
  t=$(gt "$p" "COUNT(*) FROM information_schema.tables WHERE table_schema='lab' AND table_type='BASE TABLE'")
  mark=""; [[ ! -f $W/empty-$p ]] || mark=$(<"$W/empty-$p")
  # A new volume shares no transaction with the dump.
  fresh=$(gt "$p" "GTID_SUBTRACT('$set', @@gtid_executed) = GTID_SUBTRACT('$set', '')")
  if [[ $mark == "loaded $dump" && $(gt "$p" "GTID_SUBSET('$set', @@gtid_executed)") == 1 ]]; then say "$p was already loaded from this dump"; continue
  elif [[ $mark == "loading $dump" && ( $fresh == 1 || $(gt "$p" "GTID_SUBSET(@@gtid_executed, '$set')") == 1 ) ]]; then say "$p was only partly loaded, load again"
  elif [[ $t != 0 ]]; then die "$p still has $t table(s) in lab, not touched"
  elif [[ $fresh != 1 ]]; then die "$p is not a new volume, it knows transactions of this dump. If lab was dropped by mistake use section 1 (restore-primary.sh)"; fi
  todo="$todo $p"
done
if [[ $mode == one ]]; then
  l=$(kubectl -n mysql get pod -l app=mysql,db-role=primary -o jsonpath='{.items[*].metadata.name}')
  [[ $l == "$src" ]] || die "$src must be the primary first, db-role=primary is on '$l' (promote.sh)"
  [[ $(my "$src" <<<"SELECT GTID_SUBSET(@@gtid_purged, '$set');") == 1 ]] || die "$src no longer has the binlogs since this dump (kept 3 days): use a newer dump"
  [[ $(my "$src" <<<"SELECT GTID_SUBSET('$set', @@gtid_executed);") == 1 ]] || die "the dump has transactions that $src never got: use an older dump"
fi
say "$dump: $n table(s) in lab, load into:${todo:- nothing left}"
for p in $todo; do
  echo "loading $dump" > "$W/empty-$p"
  # LOCAL: a plain FLUSH PRIVILEGES would be written to the binlog and leave an extra GTID on the replica (24/12)
  { echo "DROP DATABASE IF EXISTS lab; RESET BINARY LOGS AND GTIDS;"; zcat "$dump"; echo "FLUSH LOCAL PRIVILEGES;"; } | my "$p"
  echo "loaded $dump" > "$W/empty-$p"; say "$p loaded"
done
if [[ $mode == both ]]; then src=mysql-0; pods=mysql-1; fi
have=$(gt "$src" "REPLACE(@@gtid_executed, '\n', '')")
[[ $(gt "$pods" "GTID_SUBSET(@@gtid_executed, '$have')") == 1 ]] || die "$pods has transactions that $src does not have, not made a replica"
sh "$dir/replicate.sh" "$src" "$pods" | grep -E '^[0-9]|Running:|Last_.*Error: .'
for p in mysql-0 mysql-1; do say "$p: $(my "$p" <<<"SELECT table_name FROM information_schema.tables WHERE table_schema='lab' AND table_type='BASE TABLE';" | while read -r t; do echo "$t $(my "$p" <<<"SELECT COUNT(*) FROM lab.\`$t\`;")"; done | tr '\n' ' ')"; done
rm -f "${W:?}/empty-mysql-0" "${W:?}/empty-mysql-1"
