#!/bin/sh
# Restore drill: loads the newest dump from ~/talos-kvm/mysql-backups into a throw-away MySQL pod
# (namespace mysql-restore, emptyDir, no Service), compares row counts of lab.t with the live
# primary, then deletes the namespace. Run on host2: sh restore-drill.sh [dump.sql.gz]
# RAM: one pod, request 320Mi / limit 640Mi, on whichever worker has room. About 2-3 min.
# The temp server has an empty root password but only listens inside its own pod (exec only).
set -eu
export KUBECONFIG="$HOME/talos-kvm/kubeconfig"
ns=mysql-restore
img=$(kubectl -n mysql get sts mysql -o jsonpath='{.spec.template.spec.containers[0].image}')
dump=${1:-$(ls -t "$HOME"/talos-kvm/mysql-backups/*.sql.gz | head -1)}
echo "$(date +%T) dump $dump ($(du -h "$dump" | cut -f1)), image $img"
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
until kubectl -n $ns logs restore 2>/dev/null | grep -q 'ready for connections.*port: 3306'; do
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
q='SELECT COUNT(*), MIN(id), MAX(id), MAX(ts) FROM lab.t'
res=$({ echo "RESET BINARY LOGS AND GTIDS;"; zcat "$dump"; echo "$q; SELECT @@gtid_executed;"; } \
  | kubectl -n $ns exec -i restore -- mysql -uroot -N | tr '\n\t' '  ')
echo "$(date +%T) loaded in $(( $(date +%s) - t0 )) s"
echo "restored: $res"
echo "live    : $(kubectl -n mysql exec mysql-0 -c mysql -- sh -c "mysql -uroot -p\"\$MYSQL_ROOT_PASSWORD\" -N -e '$q' 2>/dev/null" | tr '\t' ' ')"
