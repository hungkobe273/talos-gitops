#!/usr/bin/env bash
# CHANGE: delete the lab (VMs + disks + sql-net). Never touches talos-net or cluster VMs.
source "$(dirname "$0")/env.sh"
[[ ${1:-} == --yes ]] || { echo "usage: $0 --yes   (deletes sql1, sql2, their disks and $NET_NAME)"; exit 1; }
for vm in "${VMS[@]}"; do
  virsh dominfo "$vm" >/dev/null 2>&1 || continue
  virsh destroy "$vm" 2>/dev/null || true
  virsh undefine "$vm" --remove-all-storage
done
virsh net-destroy "$NET_NAME" 2>/dev/null || true
virsh net-undefine "$NET_NAME" 2>/dev/null || true
log "removed; base image $BASE_IMG and $WORK_DIR kept"
