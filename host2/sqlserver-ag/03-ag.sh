#!/usr/bin/env bash
# Step 3 (CHANGE, run on host2): certificate, endpoints, AG ag1, join sql2, then verify.
source "$(dirname "$0")/env.sh"
load_secrets
S=$SCRIPT_DIR/sql

# 09/12: first mssql-server stop hung (unit TimeoutStopSec 30 min); cap it so virsh shutdown stays short.
for vm in sql1 sql2; do
  vssh "$vm" 'sudo mkdir -p /etc/systemd/system/mssql-server.service.d && printf "[Service]\nTimeoutStopSec=90\n" | sudo tee /etc/systemd/system/mssql-server.service.d/10-stop-timeout.conf >/dev/null && sudo systemctl daemon-reload'
done

log "sql1: certificate"; run_sql sql1 "$S/10-cert-primary.sql"
log "copy certificate sql1 -> sql2 (via host2, not stored)"
for f in dbm_certificate.cer dbm_certificate.pvk; do
  vssh sql1 "sudo cat /var/opt/mssql/data/$f" \
    | vssh sql2 "sudo tee /var/opt/mssql/data/$f >/dev/null && sudo chown mssql:mssql /var/opt/mssql/data/$f && sudo chmod 600 /var/opt/mssql/data/$f"
done
log "sql2: certificate"; run_sql sql2 "$S/11-cert-secondary.sql"
for vm in sql1 sql2; do log "$vm: endpoint"; run_sql "$vm" "$S/12-endpoint.sql"; done
log "sql1: create ag1"; run_sql sql1 "$S/13-ag-primary.sql"
log "sql2: join";       run_sql sql2 "$S/14-ag-join.sql"

log "wait SYNCHRONIZED"
for _ in $(seq 60); do
  run_sql sql2 /dev/stdin <<<"SET NOCOUNT ON; SELECT synchronization_state_desc FROM sys.dm_hadr_database_replica_states WHERE is_local=1;" \
    | grep -q '^SYNCHRONIZED' && break
  sleep 5
done
"$SCRIPT_DIR/check.sh"
log "step 3 done"
