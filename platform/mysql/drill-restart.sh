#!/bin/sh
# Drills M1 and M2 (ke-hoach-db-ha.md): delete one MySQL pod cleanly and let the StatefulSet recreate it on
# the same node and PV, while writer.sh inserts once per second through Service mysql-primary.
#   sh drill-restart.sh check     read-only: is the pair fit for a drill?
#   sh drill-restart.sh replica   M1: writes must not stop; how long until the replica has caught up
#   sh drill-restart.sh primary   M2: how long writes stop. The new pod has no db-role label; talos-watchdog on
#                                 host2 (every 3 min) must put it back, the drill does not do it.
# Run on host2, takes 1 to 6 minutes (gives up after 8). No promote: the primary stays the same pod.
set -eu
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
mode=${1:?check, replica or primary}
ns=mysql; dir=$(cd "$(dirname "$0")" && pwd); wpid=""; wpod=""
say() { echo "$(date +%T) $*"; }
die() { say "STOP: $*"; exit 1; }
sql() { printf '%s\n' "$2" | kubectl -n $ns exec -i "$1" -c mysql -- sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot --connect-timeout=3 '"${3--N}" 2>/dev/null; }
gtid() { sql "$1" "SELECT REPLACE(@@gtid_executed, '\n', '');"; }
repl_ok() { [ "$(sql "$rep" 'SHOW REPLICA STATUS\G' '' | grep -cE 'Replica_(IO|SQL)_Running: Yes')" = 2 ]; }
# (-N also hides the names in \G output, hence the empty third argument)
# replica has every transaction the primary had a moment ago
caught_up() { g=$(gtid "$pri") && [ -n "$g" ] && repl_ok && [ "$(sql "$rep" "SELECT GTID_SUBTRACT('$g', @@gtid_executed) = '';")" = 1 ]; }
# "<uid> <Ready True|False> <db-role>" of a pod
state() { kubectl -n $ns get pod "$1" -o jsonpath='{.metadata.uid} {.status.conditions[?(@.type=="Ready")].status} {.metadata.labels.db-role}' 2>/dev/null || true; }
# The loop in the pod survives the broken pipe (10/12): kill it by its marker.
stop_writer() {
  [ -n "$wpid" ] || return 0
  pkill -P "$wpid" 2>/dev/null || true; kill "$wpid" 2>/dev/null || true; wait "$wpid" 2>/dev/null || true
  kubectl -n $ns exec "$wpod" -c mysql -- sh -c 'for d in /proc/[0-9]*; do
    [ "${d#/proc/}" = "$$" ] && continue
    case "$(tr "\0" " " < $d/cmdline 2>/dev/null)" in *": mysql-writer-loop"*) kill ${d#/proc/} ;; esac; done' 2>/dev/null || true
  wpid=""
}
# longest time between two successful inserts, from the writer log
longest_gap() { awk '$2 == "ok" { split($1, a, ":"); t = a[1]*3600 + a[2]*60 + a[3]
    if (seen && t - p > m) { m = t - p; f = q; g = $1 } p = t; q = $1; seen = 1 }
  END { if (m) printf "%.1f s (%s -> %s)\n", m, f, g; else print "no data" }' "$1"; }

pri=$(kubectl -n $ns get pod -l app=mysql,db-role=primary -o jsonpath='{.items[*].metadata.name}')
case $pri in mysql-0) rep=mysql-1 ;; mysql-1) rep=mysql-0 ;; *) die "need exactly one db-role=primary, got '$pri'" ;; esac
[ "$(cut -d. -f1 /proc/uptime)" -gt 1200 ] || die "host2 booted less than 20 min ago (watchdog and alerts still in grace)"
for p in $pri $rep; do case "$(state $p)" in *" True "*) ;; *) die "$p is not Ready" ;; esac; done
[ "$(sql "$pri" 'SELECT @@super_read_only;')" = 0 ] || die "$pri is read-only"
[ "$(sql "$rep" 'SELECT @@super_read_only;')" = 1 ] || die "$rep is not read-only"
caught_up || die "$rep is not replicating or is behind"
[ "$(sql "$rep" "SELECT GTID_SUBTRACT(@@gtid_executed, '$(gtid "$pri")') = '';")" = 1 ] || die "$rep has errant GTIDs"
[ "$(sql "$pri" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='lab' AND table_name='t';")" = 1 ] || die "table lab.t is missing"
[ "$(systemctl is-active talos-watchdog.timer)" = active ] || die "talos-watchdog.timer is not active"
[ ! -f "/var/lib/talos-watchdog/pause-until" ] || die "watchdog is paused"
say "primary $pri, replica $rep: ready for a drill"

case $mode in
  check) exit 0 ;;
  replica) t=$rep; wpod=$pri ;;
  primary) t=$pri; wpod=$rep ;;
  *) die "unknown mode $mode" ;;
esac
log=$HOME/mysql-writer-restart-$mode.log
trap stop_writer EXIT; trap 'exit 130' INT TERM HUP
start=$(sql "$pri" 'SELECT NOW(3);')
sh "$dir/writer.sh" "$wpod" > "$log" 2>&1 & wpid=$!
sleep 10
[ "$(grep -c ' ok$' "$log" || true)" -ge 3 ] || die "writer does not work, nothing deleted; see $log"

uid=$(state "$t" | cut -d' ' -f1)
say "delete $t ($mode)"
kubectl -n $ns delete pod "$t" --wait=false >/dev/null
t0=$(date +%s); ready=""; label=""; synced=""
while :; do
  el=$(($(date +%s) - t0))
  [ $el -lt 480 ] || { say "gave up after 8 min"; break; }
  s=$(state "$t")
  if [ -n "$s" ] && [ "${s%% *}" != "$uid" ]; then
    case $s in *" True"*) [ -n "$ready" ] || { ready=$el; say "$t recreated and Ready after $el s"; } ;; esac
    case $s in *" primary") [ -n "$label" ] || { label=$el; say "$t labelled primary after $el s"; } ;; esac
  fi
  [ -z "$ready" ] || [ -n "$synced" ] || { caught_up && { synced=$el; say "$rep caught up after $el s"; }; } || true
  if [ -n "$ready" ] && [ -n "$synced" ]; then [ "$mode" = replica ] || [ -n "$label" ] && break; fi
  sleep 1
done
sleep 8
stop_writer; sleep 3

ok=$(grep -c ' ok$' "$log" || true); fail=$(grep -c ' fail$' "$log" || true)
rp=$(sql "$pri" "SELECT COUNT(*) FROM lab.t WHERE ts >= '$start';" || echo '?')
rr=$(sql "$rep" "SELECT COUNT(*) FROM lab.t WHERE ts >= '$start';" || echo '?')
echo "--- result ($mode)"
echo "pod Ready: ${ready:-never} s, replica caught up: ${synced:-never} s, label back: $([ "$mode" = primary ] && echo "${label:-never} s" || echo n/a)"
echo "inserts ok $ok, fail $fail, longest gap between ok: $(longest_gap "$log")"
echo "rows since start: $pri $rp, $rep $rr (must both be >= ok; less = lost writes)"
for p in $pri $rep; do echo "$p super_read_only=$(sql "$p" 'SELECT @@super_read_only;')"; done
[ "$(sql "$rep" "SELECT GTID_SUBTRACT(@@gtid_executed, '$(gtid "$pri")') = '';")" = 1 ] && echo "no errant GTID" || echo "CHECK: errant GTID on $rep"
kubectl -n $ns get pod -l app=mysql -L db-role -o wide --no-headers | awk '{print $1, $2, $3, $4, $NF}'
[ "$mode" != primary ] || [ -n "$label" ] || echo "no label: kubectl -n $ns label pod $pri db-role=primary (after checking super_read_only=0)"
