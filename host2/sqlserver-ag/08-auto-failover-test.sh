#!/usr/bin/env bash
# Step 5c (CHANGE, run on host2): hard-kill the primary and measure how long the listener is down.
#   ./08-auto-failover-test.sh [seconds]   default 150 s of probing
# A probe loop on sql3 (never primary) writes through the listener every 0.5 s; gap is measured on
# sql3's own clock. Then the old primary is started again and must come back as SECONDARY.
source "$(dirname "$0")/env.sh"
load_secrets
DUR=${1:-150}
P=$(primary_of); [[ -n $P ]] || { echo "no PRIMARY" >&2; exit 1; }
SEC=$([[ $P == sql1 ]] && echo sql2 || echo sql1)
LOG=$WORK_DIR/failover-$(date +%m%d-%H%M%S).log
log "primary $P; probe log $LOG"

{
  printf 'export SQLCMDPASSWORD=%q VIP=%q DUR=%q SQLCMD=%q\n' "$SA_PASSWORD" "$LISTENER_IP" "$DUR" "$SQLCMD"
  cat <<'REMOTE'
end=$(( $(date +%s) + DUR ))
while (( $(date +%s) < end )); do
  t=$(date +%s.%N)
  out=$(timeout 4 "$SQLCMD" -S "$VIP" -U sa -C -b -l 2 -t 2 -h -1 -W \
          -Q "SET NOCOUNT ON; INSERT labdb.dbo.probe (src) VALUES (@@SERVERNAME); SELECT @@SERVERNAME;" 2>&1 | tr -d '\r' | tail -1)
  if [[ $out == sql[12] ]]; then echo "$t ok $out"; else echo "$t fail ${out:0:60}"; fi
  sleep 0.5
done
REMOTE
} | vssh sql3 'bash -s' > "$LOG" &
probe=$!

sleep 15
log "virsh destroy $P"; virsh destroy "$P" >/dev/null
td=$(date +%T)
wait "$probe"

awk -v p="$P" '
  $2=="ok" && $3==p { last_old=$1 }
  $2=="fail" && last_old && !first_fail { first_fail=$1 }
  $2=="ok" && $3!=p && last_old && !first_new { first_new=$1; new=$3 }
  $2=="fail" { fails++ }
  END {
    if (!first_new) { print "listener never came back on another replica"; exit 1 }
    printf "last write on %s, first write on %s after %.1f s (%d failed probes)\n", p, new, first_new-last_old, fails
  }' "$LOG" || true   # keep going: the old primary must be started again either way
log "destroy issued at $td (host2 clock)"

log "start $P again; it must rejoin as SECONDARY"
t0=$(date +%s); virsh start "$P" >/dev/null
for _ in $(seq 60); do vssh "$P" true 2>/dev/null && break; sleep 5; done
for _ in $(seq 60); do
  r=$(run_sql "$P" /dev/stdin <<<"SET NOCOUNT ON; SELECT rs.role_desc + ' ' + d.synchronization_state_desc FROM sys.dm_hadr_availability_replica_states rs JOIN sys.dm_hadr_database_replica_states d ON d.replica_id = rs.replica_id AND d.is_local = 1 WHERE rs.is_local = 1;" 2>/dev/null | tr -d '\r' | tail -1 || true)
  [[ $r == 'SECONDARY SYNCHRONIZED' ]] && break
  sleep 5
done
log "$P: '${r:-no answer}' $(( $(date +%s) - t0 )) s after virsh start"
vssh "$SEC" 'sudo pcs status' || true
"$SCRIPT_DIR/check.sh"
