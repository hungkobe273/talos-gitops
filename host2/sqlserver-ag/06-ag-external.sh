#!/usr/bin/env bash
# Step 5a (CHANGE, run on host2): prepare sql3 as configuration-only replica and recreate ag1
# as CLUSTER_TYPE = EXTERNAL. Needs: sql1, sql2, sql3 running; sql3 built with
# ./01-net-vm.sh sql3 && ./02-install-sql.sh sql3. Pacemaker is added by 07-pacemaker.sh.
# Idempotent: if ag1 is already EXTERNAL it only re-checks.
source "$(dirname "$0")/env.sh"
load_secrets
need_step5_secrets
S=$SCRIPT_DIR/sql

for vm in "${VMS[@]}"; do vssh "$vm" true || { echo "$vm unreachable" >&2; exit 1; }; done

log "/etc/hosts + stop timeout on all nodes"
for vm in "${VMS[@]}"; do
  vssh "$vm" "grep -q ' sql3\$' /etc/hosts || echo '${VM_IP[sql3]} sql3' | sudo tee -a /etc/hosts >/dev/null"
  vssh "$vm" 'sudo mkdir -p /etc/systemd/system/mssql-server.service.d && printf "[Service]\nTimeoutStopSec=90\n" | sudo tee /etc/systemd/system/mssql-server.service.d/10-stop-timeout.conf >/dev/null && sudo systemctl daemon-reload'
done

log "sql3: certificate (copied from sql1 via pipe) + endpoint"
for f in dbm_certificate.cer dbm_certificate.pvk; do
  vssh sql1 "sudo cat /var/opt/mssql/data/$f" \
    | vssh sql3 "sudo tee /var/opt/mssql/data/$f >/dev/null && sudo chown mssql:mssql /var/opt/mssql/data/$f && sudo chmod 600 /var/opt/mssql/data/$f"
done
run_sql sql3 "$S/11-cert-secondary.sql"
run_sql sql3 "$S/15-endpoint-config-only.sql"

for vm in "${VMS[@]}"; do log "$vm: pacemakerLogin"; run_sql "$vm" "$S/42-pacemaker-login.sql"; done

P=$(primary_of)
[[ -n $P ]] || { echo "no PRIMARY among ${DATA_VMS[*]}; fix ag1 first (./check.sh --no-write)" >&2; exit 1; }
SEC=$([[ $P == sql1 ]] && echo sql2 || echo sql1)
log "current primary $P, secondary $SEC"

ctype=$(run_sql "$P" /dev/stdin <<<"SET NOCOUNT ON; SELECT cluster_type_desc FROM sys.availability_groups WHERE name='ag1';" | tr -d '\r' | tail -1)
# 16/12: cluster_type_desc comes back lowercase ('none', 'external').
if [[ ${ctype^^} != EXTERNAL ]]; then
  log "drop ag1 ($ctype) on $SEC then $P; labdb stays online on $P"
  run_sql "$SEC" "$S/40-drop-ag.sql"
  run_sql "$P"   "$S/40-drop-ag.sql"
  run_sql "$SEC" "$S/41-drop-restoring-db.sql"
  log "$P: create ag1 EXTERNAL (sql1, sql2 synchronous; sql3 configuration-only)"
  run_sql "$P"    "$S/43-ag-external.sql"
  run_sql "$SEC"  "$S/44-ag-join-external.sql"
  run_sql sql3    "$S/45-ag-join-config-only.sql"
else
  log "ag1 already EXTERNAL, skip recreate"
fi
for vm in "${VMS[@]}"; do run_sql "$vm" "$S/46-grant-pacemaker.sql"; done

log "wait $SEC SYNCHRONIZED"
for _ in $(seq 60); do
  run_sql "$SEC" /dev/stdin <<<"SET NOCOUNT ON; SELECT synchronization_state_desc FROM sys.dm_hadr_database_replica_states WHERE is_local=1;" \
    | grep -q '^SYNCHRONIZED' && break
  sleep 5
done
run_sql "$P" "$S/47-ag-config.sql"
"$SCRIPT_DIR/check.sh"
log "step 5a done; next ./07-pacemaker.sh"
