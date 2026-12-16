#!/usr/bin/env bash
# Step 5b (CHANGE, run on host2): Pacemaker + Corosync on sql1, sql2, sql3; resources
#   ag_cluster  ocf:mssql:ag, promotable clone (agent from mssql-server-ha)
#   virtualip   ocf:heartbeat:IPaddr2 = listener 10.20.0.20, always on the promoted replica
# Fencing: stonith-enabled=false (lab, see docs/ke-hoach-db-ha.md 7.9). Quorum comes from 3 nodes,
# split-brain at AG level is blocked by the configuration-only replica sql3.
source "$(dirname "$0")/env.sh"
load_secrets
need_step5_secrets

# One node at a time (single HDD on host2).
for vm in "${VMS[@]}"; do
  log "$vm: packages, hacluster, pcsd, agent credentials"
  {
    printf 'export HAPW=%q PMPW=%q CLUSTER=%q\n' "$HACLUSTER_PASSWORD" "$PACEMAKER_PASSWORD" "$CLUSTER_NAME"
    cat <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
# 16/12: mssql-server-ha (jammy build) depends on "resource-agents", which noble split into
# resource-agents-base/-extra and no longer ships. Install a local empty package with that name
# that depends on resource-agents-base (where IPaddr2 lives).
# (apt-cache show exits 0 for a name with no versions, so check the candidate instead)
if ! dpkg -s resource-agents >/dev/null 2>&1 && [[ $(apt-cache policy resource-agents) != *"Candidate: 1:"* ]]; then
  d=$(mktemp -d); mkdir -p "$d/pkg/DEBIAN"
  printf 'Package: resource-agents\nVersion: 1:4.13.0-0lab1\nArchitecture: all\nMaintainer: lab <root@localhost>\nDepends: resource-agents-base\nDescription: lab shim for mssql-server-ha on noble\n' > "$d/pkg/DEBIAN/control"
  dpkg-deb -b "$d/pkg" "$d/resource-agents-shim.deb" >/dev/null
  sudo apt-get install -y -q "$d/resource-agents-shim.deb"
  rm -rf "$d"
fi
pk=(pacemaker corosync pcs resource-agents-base mssql-server-ha)
dpkg -s "${pk[@]}" >/dev/null 2>&1 || { sudo apt-get update -q; sudo apt-get install -y -q "${pk[@]}"; }
test -f /usr/lib/ocf/resource.d/mssql/ag && test -f /usr/lib/ocf/resource.d/heartbeat/IPaddr2
printf 'hacluster:%s\n' "$HAPW" | sudo chpasswd
sudo systemctl enable --now pcsd >/dev/null 2>&1
sudo mkdir -p /var/opt/mssql/secrets
printf 'pacemakerLogin\n%s\n' "$PMPW" | sudo tee /var/opt/mssql/secrets/passwd >/dev/null
sudo chown root:root /var/opt/mssql/secrets/passwd; sudo chmod 400 /var/opt/mssql/secrets/passwd
# Ubuntu starts corosync with a default one-node config on install: wipe it unless it is ours.
if ! sudo grep -q "cluster_name: $CLUSTER" /etc/corosync/corosync.conf 2>/dev/null; then
  sudo pcs cluster destroy >/dev/null 2>&1 || true
fi
echo "$(hostname): $(dpkg-query -W -f='${Version}' pacemaker) pcs $(dpkg-query -W -f='${Version}' pcs) mssql-server-ha $(dpkg-query -W -f='${Version}' mssql-server-ha)"
REMOTE
  } | vssh "$vm" 'bash -s'
done

log "sql1: auth, cluster setup, properties, resources"
{
  printf 'export HAPW=%q CLUSTER=%q IP1=%q IP2=%q IP3=%q VIP=%q\n' "$HACLUSTER_PASSWORD" "$CLUSTER_NAME" \
    "${VM_IP[sql1]}" "${VM_IP[sql2]}" "${VM_IP[sql3]}" "$LISTENER_IP"
  cat <<'REMOTE'
set -euo pipefail
nodes=(sql1 addr=$IP1 sql2 addr=$IP2 sql3 addr=$IP3)
# Password on stdin (pcs reads it when there is no tty); falls back to -p only if that fails.
printf '%s\n' "$HAPW" | sudo pcs host auth "${nodes[@]}" -u hacluster \
  || sudo pcs host auth "${nodes[@]}" -u hacluster -p "$HAPW"
if ! sudo grep -q "cluster_name: $CLUSTER" /etc/corosync/corosync.conf 2>/dev/null; then
  sudo pcs cluster setup "$CLUSTER" "${nodes[@]}" --start --enable --wait=120
fi
sudo pcs cluster start --all --wait=120 >/dev/null
sudo pcs property set stonith-enabled=false
sudo pcs property set cluster-recheck-interval=2min
sudo pcs resource config ag_cluster >/dev/null 2>&1 || \
  sudo pcs resource create ag_cluster ocf:mssql:ag ag_name=ag1 meta failure-timeout=60s promotable notify=true
sudo pcs resource config virtualip >/dev/null 2>&1 || \
  sudo pcs resource create virtualip ocf:heartbeat:IPaddr2 ip="$VIP" cidr_netmask=24 op monitor interval=10s
if ! sudo pcs constraint config 2>/dev/null | grep -q 'virtualip with ag_cluster-clone'; then
  sudo pcs constraint colocation add virtualip with Promoted ag_cluster-clone INFINITY
  sudo pcs constraint order promote ag_cluster-clone then start virtualip
fi
for _ in $(seq 60); do sudo crm_mon -1 | grep -q 'Promoted:' && sudo crm_mon -1 | grep -q 'virtualip.*Started' && break; sleep 5; done
sudo pcs status
REMOTE
} | vssh sql1 'bash -s'
ping -c2 -W2 "$LISTENER_IP" >/dev/null && log "listener $LISTENER_IP answers ping from host2"
"$SCRIPT_DIR/check.sh"
log "step 5b done; next ./08-auto-failover-test.sh"
