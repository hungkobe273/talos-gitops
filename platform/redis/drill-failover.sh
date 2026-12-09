#!/bin/sh
# Drill R1 + R2 (ke-hoach-db-ha.md 4.6): a client in sentinel-1 asks Sentinel for the master and
# INCRs a counter twice per second; the current master pod is deleted; prints when the master
# changed, how many writes failed, and the old master's role after it comes back.
# Run on host2: sh platform/redis/drill-failover.sh     (about 60 s)
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
ns=redis; log=$HOME/redis-drill.log
m0=$(kubectl -n $ns exec sentinel-1 -c sentinel -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1)
old=${m0%%.*}
echo "$(date +%T) master before: $old"
kubectl -n $ns exec sentinel-1 -c sentinel -- sh -c '
for i in $(seq 100); do
  m=$(redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1)
  r=$(timeout 2 redis-cli -h "$m" incr drill 2>&1 | tr -d "\n")
  echo "$(date +%T) ${m%%.*} $r"; sleep 0.5
done' > "$log" 2>&1 &
sleep 5
echo "$(date +%T) delete pod $old"
kubectl -n $ns delete pod "$old" --wait=false
wait
echo "--- client log: master changes and failed writes"
awk '{print $2}' "$log" | uniq -c
grep -cvE " [0-9]+$" "$log" | sed 's/^/failed writes: /'
grep -vE " [0-9]+$" "$log" | sed -n '1p;$p'
echo "--- after"
kubectl -n $ns get pod -o wide | grep ^redis
for p in redis-0 redis-1; do echo "$p: $(kubectl -n $ns exec $p -c redis -- redis-cli info replication | grep -E '^role|master_link_status' | tr -d '\r' | tr '\n' ' ')"; done
