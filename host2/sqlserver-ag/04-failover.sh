#!/usr/bin/env bash
# Step 4 (CHANGE, run on host2): manual failover for CLUSTER_TYPE = NONE.
#   ./04-failover.sh sql2          planned: demote current primary, force on sql2, resume old primary
#   ./04-failover.sh sql2 --down   old primary unreachable: only force on sql2 (may lose data);
#                                  later run ./04-failover.sh rejoin sql1
source "$(dirname "$0")/env.sh"
load_secrets
S=$SCRIPT_DIR/sql

if [[ ${1:-} == rejoin ]]; then
  old=${2:?vm}
  # 10/12: after a crash the old primary comes back as PRIMARY too (split-brain, CLUSTER_TYPE = NONE);
  # SET ROLE = SECONDARY on an online primary gives Msg 41104, so take it OFFLINE first.
  log "$old: offline + demote + resume"
  run_sql "$old" "$S/35-offline.sql"
  # Right after OFFLINE, SET ROLE = SECONDARY still gives 41104; it worked ~40 s later on 10/12. Retry.
  for i in $(seq 12); do run_sql "$old" "$S/31-demote.sql" && break; [[ $i == 12 ]] && exit 1; sleep 5; done
  run_sql "$old" "$S/33-resume.sql"
  new=$([[ $old == sql1 ]] && echo sql2 || echo sql1)
  run_sql "$new" "$S/30-require-sync.sql"
  "$SCRIPT_DIR/check.sh"; exit 0
fi

new=${1:?target vm (sql1|sql2)}
old=$([[ $new == sql1 ]] && echo sql2 || echo sql1)
t0=$(date +%s.%N)
log "failover $old -> $new ${2:-planned}"
if [[ ${2:-} != --down ]]; then
  run_sql "$old" "$S/30-require-sync.sql"
  run_sql "$new" /dev/stdin <<<"SET NOCOUNT ON; SELECT synchronization_state_desc FROM sys.dm_hadr_database_replica_states WHERE is_local=1;"
  run_sql "$old" "$S/35-offline.sql"   # 10/12: SET ROLE = SECONDARY before force gives Msg 41104
fi
run_sql "$new" "$S/32-force-failover.sql"
t1=$(date +%s.%N)
if [[ ${2:-} == --down ]]; then
  # Commit would block waiting for the dead replica if REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 1.
  run_sql "$new" "$S/34-no-require-sync.sql"
else
  run_sql "$old" "$S/31-demote.sql"
  run_sql "$old" "$S/33-resume.sql"
  run_sql "$new" "$S/30-require-sync.sql"
fi
t2=$(date +%s.%N)
if [[ ${2:-} != --down ]]; then
  # 10/12: right after resume the old primary is NOT SYNCHRONIZING ~1 s; with REQUIRED_... = 1
  # writes fail with Msg 988 until it catches up, so wait before check.sh writes.
  for _ in $(seq 30); do
    run_sql "$new" /dev/stdin <<<"SET NOCOUNT ON; SELECT COUNT(*) FROM sys.dm_hadr_database_replica_states WHERE synchronization_state_desc <> 'SYNCHRONIZED';" \
      | grep -qx '0' && break
    sleep 1
  done
  t2=$(date +%s.%N)
fi
log "writable again after $(awk "BEGIN{printf \"%.1f\", $t2-$t0}")s"
log "role switch took $(awk "BEGIN{printf \"%.1f\", $t1-$t0}")s"
"$SCRIPT_DIR/check.sh"
