#!/bin/sh
# Manual failover: turns replica <pod> into the primary and moves label db-role=primary to it.
# Run on host2 only when the old primary is down (or fenced): sh platform/mysql/promote.sh mysql-1
# Afterwards the old primary must come back as a replica (replicate.sh <new> <old>), never as a
# second primary: when its pod is recreated it has no db-role label, so Service mysql-primary
# does not send writes to it.
set -eu
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
pod=${1:?pod to promote}; ns=mysql
echo "$(date +%T.%3N) promote $pod"
kubectl -n $ns exec -i "$pod" -c mysql -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" 2>&1 | { grep -v "Using a password" || true; }' <<'SQL'
STOP REPLICA;
SELECT @@gtid_executed AS gtid_after_stop\G
RESET REPLICA ALL;
SET PERSIST super_read_only = OFF;
SET PERSIST read_only = OFF;
SQL
for p in $(kubectl -n $ns get pod -l db-role=primary -o name); do kubectl -n $ns label "$p" db-role-; done
kubectl -n $ns label pod "$pod" db-role=primary --overwrite
echo "$(date +%T.%3N) $pod is primary"
