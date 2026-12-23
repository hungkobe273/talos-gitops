#!/bin/sh
# Creates (or updates the password of) MySQL user "exporter" on the primary; GTID replication copies it to the replica.
# Run on host2: sh platform/mysql/exporter-user.sh mysql-0
# The password comes from Secret mysql-secrets (key exporter) and is sent over stdin only.
set -eu
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
pod=${1:?primary pod}; ns=mysql
pw=$(kubectl -n $ns get secret mysql-secrets -o go-template='{{with index .data "exporter"}}{{base64decode .}}{{end}}')
[ -n "$pw" ] || { echo "Secret mysql-secrets has no key exporter yet (ESO refresh is 5m)" >&2; exit 1; }
# On the replica super_read_only rejects CREATE USER, so a wrong pod fails without a stray GTID.
kubectl -n $ns exec -i "$pod" -c mysql -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" 2>&1 | { grep -v "Using a password" || true; }' <<SQL
CREATE USER IF NOT EXISTS 'exporter'@'%' IDENTIFIED BY '$pw' WITH MAX_USER_CONNECTIONS 6;
ALTER USER 'exporter'@'%' IDENTIFIED BY '$pw';
GRANT PROCESS, REPLICATION CLIENT ON *.* TO 'exporter'@'%';
SELECT user, host, max_user_connections FROM mysql.user WHERE user = 'exporter';
SQL
echo "$(date +%T) user exporter ready on $pod"
