#!/usr/bin/env bash
# CHANGE: graceful shutdown of the SQL VMs (before host2 powers off). Does not delete.
source "$(dirname "$0")/env.sh"
for vm in "${VMS[@]}"; do virsh domstate "$vm" 2>/dev/null | grep -q running && virsh shutdown "$vm"; done
for _ in $(seq 24); do
  virsh list --name | grep -qE '^sql[12]$' || { log "sql VMs off"; exit 0; }
  sleep 5
done
virsh list --all | grep -E 'sql[12]'
