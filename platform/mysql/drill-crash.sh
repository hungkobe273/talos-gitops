#!/bin/sh
# Drill M3b: the primary dies abruptly (pod force-deleted with --grace-period=0, no clean shutdown),
# then manual promote of the replica. Measures write outage and RPO (rows acknowledged "ok" to the
# client but missing on the new primary). Run on host2 from the directory holding writer.sh and
# promote.sh:  sh drill-crash.sh   (about 1.5 min). Primary/replica are read from label db-role.
# Leaves the old primary's node cordoned; afterwards: uncordon, then replicate.sh <new> <old>
# and check errant GTIDs (see ke-hoach-db-ha.md M4).
set -eu
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
ns=mysql
dir=$(cd "$(dirname "$0")" && pwd)
old=$(kubectl -n $ns get pod -l db-role=primary -o jsonpath='{.items[0].metadata.name}')
case $old in mysql-0) new=mysql-1 ;; mysql-1) new=mysql-0 ;; *) echo "no primary label"; exit 1 ;; esac
node=$(kubectl -n $ns get pod "$old" -o jsonpath='{.spec.nodeName}')
q() { kubectl -n $ns exec "$1" -c mysql -- sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -N -e \"$2\" 2>/dev/null"; }
log=$HOME/mysql-writer-crash.log
start=$(q "$new" "SELECT NOW(3)")
echo "$(date +%T.%3N) primary $old on $node, replica $new; writer starts (log $log)"
sh "$dir/writer.sh" "$new" > "$log" 2>&1 &
wpid=$!
sleep 10

echo "$(date +%T.%3N) cordon $node, force-delete $old (grace 0)"
kubectl cordon "$node" >/dev/null
kubectl -n $ns delete pod "$old" --grace-period=0 --force 2>/dev/null
t_kill=$(date +%s)
sleep 5   # time an operator would need to notice
sh "$dir/promote.sh" "$new"
t_prom=$(date +%s)
sleep 15
# writer.sh is a shell running kubectl exec: stop the kubectl child first (by parent pid, not pkill -f,
# which on 09/12 also matched the ssh shell), the loop in the pod dies on the broken pipe.
pkill -P "$wpid" 2>/dev/null || true; kill "$wpid" 2>/dev/null || true; wait "$wpid" 2>/dev/null || true
# 10/12: the loop inside the pod does NOT die on the broken pipe (echo errors are ignored), it kept
# inserting for minutes. Kill it in the pod by its marker in /proc/<pid>/cmdline.
stop_loop() {
  kubectl -n $ns exec "$1" -c mysql -- sh -c 'for d in /proc/[0-9]*; do
    [ "${d#/proc/}" = "$$" ] && continue   # this shell also has the marker in its cmdline
    case "$(tr "\0" " " < $d/cmdline 2>/dev/null)" in *": mysql-writer-loop"*) kill ${d#/proc/} ;; esac; done' 2>/dev/null || true
}
stop_loop "$new"
sleep 2

ok=$(grep -c ' ok$' "$log" || true); fail=$(grep -c ' fail$' "$log" || true)
rows=$(q "$new" "SELECT COUNT(*) FROM lab.t WHERE ts >= '$start'")
echo "kill -> promote done: $((t_prom - t_kill)) s"
echo "first/last fail: $(grep ' fail$' "$log" | head -1 | cut -d' ' -f1) / $(grep ' fail$' "$log" | tail -1 | cut -d' ' -f1), fails $fail"
echo "client ok: $ok, rows on $new since start: $rows, RPO (lost acknowledged writes): $((ok - rows))"
q "$new" "SELECT @@hostname, @@read_only, @@gtid_executed" | tr '\n\t' '  '; echo
kubectl -n $ns get pod -o wide --show-labels --no-headers | awk '{print $1, $2, $3, $7, $NF}'
