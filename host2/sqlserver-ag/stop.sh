#!/usr/bin/env bash
# CHANGE: graceful shutdown of the SQL VMs (before host2 powers off). Does not delete.
source "$(dirname "$0")/env.sh"
# Step 5: stop Pacemaker on all nodes first, so it does not fail the AG over while VMs go down.
for vm in sql3 sql1 sql2; do
  vssh "$vm" 'test -f /etc/corosync/corosync.conf && sudo pcs cluster stop --all' 2>/dev/null && break
done
for vm in "${VMS[@]}"; do virsh domstate "$vm" 2>/dev/null | grep -q running && virsh shutdown "$vm"; done
for _ in $(seq 24); do
  virsh list --name | grep -qE '^sql[123]$' || { log "sql VMs off"; exit 0; }
  sleep 5
done
virsh list --all | grep -E 'sql[123]'
