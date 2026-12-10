#!/bin/sh
# Test client for failover drills: one INSERT per second through Service mysql-primary,
# printing ok/fail with a timestamp. Runs inside <pod> (default mysql-1), which keeps running
# during the drill. Run on host2:  nohup sh platform/mysql/writer.sh > ~/mysql-writer.log 2>&1 &
# Stop: kill the kubectl on host2 AND the loop inside the pod (it survives the broken pipe), see
# stop_loop in drill-crash.sh.
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
pod=${1:-mysql-1}
kubectl -n mysql exec "$pod" -c mysql -- sh -c '
: mysql-writer-loop
while true; do
  t=$(date +%T.%3N)
  if mysql -h mysql-primary --connect-timeout=2 -uroot -p"$MYSQL_ROOT_PASSWORD" lab \
       -e "INSERT INTO t (ts,src) VALUES (NOW(3), @@hostname)" 2>/dev/null; then
    echo "$t ok"; else echo "$t fail"; fi
  sleep 1
done'
