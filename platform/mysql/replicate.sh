#!/bin/sh
# Makes <replica> a GTID replica of <source> and labels <source> as primary for Service mysql-primary.
# Run on host2: sh platform/mysql/replicate.sh mysql-0 mysql-1
# Also used after a failover to turn the old primary into a replica (ke-hoach-db-ha.md test M4).
# Passwords stay inside the cluster: read from Secret mysql-secrets and sent over stdin only.
# 10/12: retry 200 x 30 s (100 min) instead of the default 10 x 60 s, so a replica keeps trying
# after a cold start where the primary comes up late.
set -eu
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
src=${1:?source pod}; rep=${2:?replica pod}
ns=mysql
sec() { kubectl -n $ns get secret mysql-secrets -o go-template="{{index .data \"$1\" | base64decode}}"; }
sql() { kubectl -n $ns exec -i "$1" -c mysql -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" 2>&1 | { grep -v "Using a password" || true; }'; }
repl=$(sec repl); app=$(sec app)

echo "$(date +%T) $src: users repl, app; database lab"
sql "$src" <<SQL
CREATE USER IF NOT EXISTS 'repl'@'%' IDENTIFIED BY '$repl';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';
CREATE DATABASE IF NOT EXISTS lab;
CREATE USER IF NOT EXISTS 'app'@'%' IDENTIFIED BY '$app';
GRANT ALL ON lab.* TO 'app'@'%';
SQL

echo "$(date +%T) $rep: replica of $src"
sql "$rep" <<SQL
STOP REPLICA;
CHANGE REPLICATION SOURCE TO
  SOURCE_HOST='$src.mysql-headless.$ns.svc.cluster.local',
  SOURCE_USER='repl', SOURCE_PASSWORD='$repl',
  SOURCE_AUTO_POSITION=1, SOURCE_SSL=1, GET_SOURCE_PUBLIC_KEY=1,
  SOURCE_CONNECT_RETRY=30, SOURCE_RETRY_COUNT=200;
START REPLICA;
SET PERSIST super_read_only = ON;
SQL

kubectl -n $ns label pod "$rep" db-role- >/dev/null 2>&1 || true
kubectl -n $ns label pod "$src" db-role=primary --overwrite
sleep 3
sql "$rep" <<'SQL'
SHOW REPLICA STATUS\G
SQL
