#!/usr/bin/env bash
# READ (except one probe row): AG state on both replicas, write on primary, read on both.
source "$(dirname "$0")/env.sh"
load_secrets
S=$SCRIPT_DIR/sql
primary=$(run_sql sql1 /dev/stdin <<<"SET NOCOUNT ON; SELECT role_desc FROM sys.dm_hadr_availability_replica_states WHERE is_local=1;" | grep -q PRIMARY && echo sql1 || echo sql2)
for vm in sql1 sql2; do log "$vm status"; run_sql "$vm" "$S/20-status.sql"; done
[[ ${1:-} == --no-write ]] && exit 0
log "write on $primary"; run_sql "$primary" "$S/21-write-probe.sql"
sleep 1
for vm in sql1 sql2; do log "read on $vm"; run_sql "$vm" "$S/22-read-probe.sql"; done
