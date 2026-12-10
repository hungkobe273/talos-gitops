#!/bin/sh
# Drill R3: with only 1 of 3 sentinels left (quorum 2) a dead master must NOT be failed over.
# Scales StatefulSet sentinel (sentinel-0/1 on the workers) to 0 so only sentinel-cp-0 on cp1 stays,
# deletes the master pod, shows the state after 40 s, then scales sentinel back to 2 and shows the
# state again. Run on host2 (about 2 min). sentinel-0/1 keep sentinel.conf on their PVC (10/12).
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
ns=redis
st() {
  echo "$(date +%T) sentinel-cp-0 master: $(kubectl -n $ns exec sentinel-cp-0 -c sentinel -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1 | cut -d. -f1)"
  echo "  ckquorum: $(kubectl -n $ns exec sentinel-cp-0 -c sentinel -- redis-cli -p 26379 sentinel ckquorum mymaster 2>&1)"
  kubectl -n $ns get pod --no-headers | awk '{print "  "$1, $2, $3}'
}
m=$(kubectl -n $ns exec sentinel-cp-0 -c sentinel -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster | head -1 | cut -d. -f1)
echo "$(date +%T) master: $m; scale sentinel to 0"
kubectl -n $ns scale sts sentinel --replicas=0; sleep 15
echo "$(date +%T) delete pod $m"; kubectl -n $ns delete pod "$m" --wait=false; sleep 40
st
echo "$(date +%T) scale sentinel back to 2"; kubectl -n $ns scale sts sentinel --replicas=2; sleep 60
st
for p in redis-0 redis-1; do echo "$p: $(kubectl -n $ns exec $p -c redis -- redis-cli info replication 2>&1 | grep -E '^role|master_link_status' | tr -d '\r' | tr '\n' ' ')"; done
