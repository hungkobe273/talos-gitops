#!/bin/bash
# Restore drill: loads the newest dump from ~/talos-kvm/mysql-backups into a throw-away MySQL pod
# (namespace mysql-restore, emptyDir, no Service), compares lab.t with the live primary,
# then deletes the namespace. Run on host2: bash restore-drill.sh [dump.sql.gz] (not sh: pipefail)
# The live side only counts rows up to the highest restored id, so rows written after the dump are
# not a mismatch. Prints PASS (exit 0) or FAIL (exit 1).
# RAM: one pod, request 320Mi / limit 640Mi, on whichever worker has room. About 2-3 min.
# The temp server has an empty root password but only listens inside its own pod (exec only).
set -euo pipefail
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
ns=mysql-restore
img=$(kubectl -n mysql get sts mysql -o jsonpath='{.spec.template.spec.containers[0].image}')
dump=${1:-$(ls -t "$HOME"/talos-kvm/mysql-backups/mysql-*.sql.gz | head -1)}
echo "$(date +%T) dump $dump ($(du -h "$dump" | cut -f1)), image $img"
if kubectl get ns "$ns" >/dev/null 2>&1; then
  echo "$(date +%T) old namespace $ns still there, waiting up to 120 s"
  kubectl wait --for=delete "ns/$ns" --timeout=120s || { echo "FAIL: namespace $ns not gone, delete it first"; exit 1; }
fi
trap 'exit 130' INT TERM
trap 'echo "$(date +%T) delete namespace $ns"; kubectl delete ns $ns --wait=false >/dev/null' EXIT

kubectl apply -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $ns
  labels:
    pod-security.kubernetes.io/enforce: restricted
---
apiVersion: v1
kind: Pod
metadata:
  name: restore
  namespace: $ns
spec:
  enableServiceLinks: false
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 999
    runAsGroup: 999
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: mysql
      image: $img
      args: [--gtid-mode=ON, --enforce-gtid-consistency=ON, --skip-log-bin, --innodb-buffer-pool-size=128M, --performance-schema=OFF]
      env:
        - {name: MYSQL_ALLOW_EMPTY_PASSWORD, value: "yes"}
      resources:
        requests: {cpu: 100m, memory: 320Mi}
        limits: {memory: 640Mi}
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: [ALL]}
      volumeMounts:
        - {name: data, mountPath: /var/lib/mysql}
  volumes:
    - name: data
      emptyDir: {sizeLimit: 1Gi}
EOF

kubectl -n $ns wait pod/restore --for=condition=Ready --timeout=180s
echo "$(date +%T) waiting for mysqld (entrypoint init runs first)"
# 10/12: first run gave up after 180 s; datadir init + timezone load on the host2 HDD is slow.
i=0
# grep without -q: with pipefail an early grep exit would turn a match into a failure (SIGPIPE).
until kubectl -n $ns logs restore 2>/dev/null | grep 'ready for connections.*port: 3306' >/dev/null; do
  i=$((i + 1))
  if [ $i -gt 300 ]; then
    echo "mysqld not ready after 600 s, last log lines:"; kubectl -n $ns get pod restore --no-headers
    kubectl -n $ns logs restore --tail=15 2>&1 | cut -c1-200; exit 1
  fi
  [ $((i % 15)) -eq 0 ] && echo "$(date +%T) still waiting: $(kubectl -n $ns logs restore --tail=1 2>&1 | cut -c1-150)"
  sleep 2
done
echo "$(date +%T) mysqld ready after $((i * 2)) s"

t0=$(date +%s)
echo "$(date +%T) load dump"
# GTID_PURGED in the dump needs an empty gtid_executed: clear what the entrypoint init wrote first.
# The dump also restores mysql.user (root gets the real password once privileges reload), so the
# check query runs in the same session as the load.
cols="COUNT(*), MIN(id), MAX(id), MAX(ts), BIT_XOR(CRC32(CONCAT_WS('#', id, ts, src)))"
if ! out=$({ echo "RESET BINARY LOGS AND GTIDS;"; zcat "$dump"; echo "SELECT $cols FROM lab.t; SELECT @@gtid_executed;"; } \
  | kubectl -n $ns exec -i restore -- mysql -uroot -N); then
  echo "FAIL: loading the dump returned an error (see above)"; exit 1
fi
res=$(sed -n 1p <<<"$out"); max=$(cut -f3 <<<"$res")
echo "$(date +%T) loaded in $(( $(date +%s) - t0 )) s"
[[ $max =~ ^[0-9]+$ ]] || { echo "FAIL: no rows in the restored lab.t: '$res'"; exit 1; }

primary=$(kubectl -n mysql get pod -l app=mysql,db-role=primary -o jsonpath='{.items[0].metadata.name}')
live=$(kubectl -n mysql exec "$primary" -c mysql -- sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -N -e \"SELECT $cols FROM lab.t WHERE id <= $max; SELECT COUNT(*) FROM lab.t; SELECT @@gtid_executed\" 2>/dev/null")
echo "         rows, min id, max id, max ts, checksum"
echo "restored: $res"
echo "live    : $(sed -n 1p <<<"$live")   ($primary, id <= $max; $(sed -n 2p <<<"$live") rows in total)"
echo "gtid restored: $(sed -n 2p <<<"$out")"
echo "gtid live    : $(sed -n 3p <<<"$live")"
if [ "$res" = "$(sed -n 1p <<<"$live")" ]; then echo "PASS"; else echo "FAIL: restored and live rows differ"; exit 1; fi
