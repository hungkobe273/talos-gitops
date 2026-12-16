#!/usr/bin/env bash
# READ (except one probe row): AG state on both replicas, write on primary, read on both.
source "$(dirname "$0")/env.sh"
load_secrets
S=$SCRIPT_DIR/sql
up=()
for vm in "${DATA_VMS[@]}"; do vssh "$vm" true 2>/dev/null && up+=("$vm") || log "$vm unreachable, skipped"; done
primary=
for vm in "${up[@]}"; do
  run_sql "$vm" /dev/stdin <<<"SET NOCOUNT ON; SELECT role_desc FROM sys.dm_hadr_availability_replica_states WHERE is_local=1;" \
    | grep -q '^PRIMARY' && { primary=$vm; break; }
done
[[ -n $primary || ${1:-} == --no-write ]] || { echo "no PRIMARY seen" >&2; exit 1; }
for vm in "${up[@]}"; do log "$vm status"; run_sql "$vm" "$S/20-status.sql"; done
[[ ${1:-} == --no-write ]] && exit 0
log "write on $primary"; run_sql "$primary" "$S/21-write-probe.sql"
sleep 1
for vm in "${up[@]}"; do log "read on $vm"; run_sql "$vm" "$S/22-read-probe.sql"; done
for vm in sql3 sql1 sql2; do  # step 5: Pacemaker view, if the cluster exists
  vssh "$vm" 'test -f /etc/corosync/corosync.conf && sudo pcs status' 2>/dev/null && break
done
exit 0
