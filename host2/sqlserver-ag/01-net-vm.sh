#!/usr/bin/env bash
# Step 1 (CHANGE, run on host2 as ngochung): create sql-net and VMs sql1, sql2 (sql3 for step 5).
#   ./01-net-vm.sh [vm...]   default: all VMs in env.sh
# Only run while the Talos cluster is stopped (RAM). Idempotent: skips what exists.
source "$(dirname "$0")/env.sh"

mkdir -p "$WORK_DIR"; chmod 700 "$WORK_DIR"
[[ -f $HOST_KEY ]] || ssh-keygen -q -t ed25519 -N '' -C sqlag-host2 -f "$HOST_KEY"

if ! virsh net-info "$NET_NAME" >/dev/null 2>&1; then
  log "define network $NET_NAME"
  xml=$(mktemp)
  cat > "$xml" <<XML
<network>
  <name>$NET_NAME</name>
  <forward mode='nat'/>
  <bridge name='virbr-sql' stp='on' delay='0'/>
  <ip address='$GATEWAY' netmask='255.255.255.0'>
    <dhcp><range start='${NET_PREFIX}.100' end='${NET_PREFIX}.200'/></dhcp>
  </ip>
</network>
XML
  virsh net-define "$xml"; rm -f "$xml"
  virsh net-autostart "$NET_NAME" --disable
fi
# 16/12: no "virsh ... | grep -q" under pipefail (grep exits early, virsh gets SIGPIPE, test fails).
[[ $(virsh net-info "$NET_NAME") == *Active:*yes* ]] || virsh net-start "$NET_NAME"

if ! sudo test -f "$BASE_IMG"; then
  log "download Ubuntu 24.04 cloud image"
  curl -fL --retry 3 -o "$WORK_DIR/noble.img" "$BASE_IMG_URL"
  sudo mv "$WORK_DIR/noble.img" "$BASE_IMG"
fi

pubkeys=$(cat "$HOST_KEY.pub" ~/.ssh/authorized_keys | grep -E '^(ssh|ecdsa)-' | sed 's/^/      - /')

osinfo=ubuntu24.04
virt-install --osinfo list 2>/dev/null | grep -qx 'ubuntu24.04' || osinfo=ubuntu22.04

targets=("${@:-${VMS[@]}}")
for vm in "${targets[@]}"; do
  if virsh dominfo "$vm" >/dev/null 2>&1; then log "$vm exists, skip"; continue; fi
  ip=${VM_IP[$vm]}
  disk=$POOL_DIR/$vm.qcow2
  log "create disk $disk"
  sudo qemu-img create -q -f qcow2 -b "$BASE_IMG" -F qcow2 "$disk" "${DISK_GB}G"

  ud=$(mktemp); nc=$(mktemp)
  cat > "$ud" <<UD
#cloud-config
hostname: $vm
fqdn: $vm
manage_etc_hosts: false
users:
  - name: ubuntu
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
$pubkeys
ssh_pwauth: false
write_files:
  - path: /etc/hosts
    content: |
      127.0.0.1 localhost
      ${VM_IP[sql1]} sql1
      ${VM_IP[sql2]} sql2
      ${VM_IP[sql3]} sql3
timezone: Asia/Ho_Chi_Minh
package_update: false
UD
  cat > "$nc" <<NC
version: 2
ethernets:
  lan:
    match: {name: "en*"}
    addresses: [$ip/24]
    routes: [{to: default, via: $GATEWAY}]
    nameservers: {addresses: [$GATEWAY]}
NC
  log "virt-install $vm ($ip)"
  virt-install --name "$vm" --memory "${VM_RAM[$vm]}" --vcpus "$VCPUS" \
    --osinfo "$osinfo" --import --disk "path=$disk,format=qcow2,bus=virtio" \
    --network "network=$NET_NAME,model=virtio" --graphics none \
    --cloud-init "user-data=$ud,network-config=$nc" \
    --noautoconsole
  rm -f "$ud" "$nc"
  virsh autostart "$vm" --disable >/dev/null
done

for vm in "${targets[@]}"; do
  log "wait ssh $vm"
  for _ in $(seq 60); do vssh "$vm" true 2>/dev/null && break; sleep 5; done
  vssh "$vm" 'hostname; cloud-init status --wait >/dev/null; ip -4 -br a | grep -v lo'
done
vssh sql1 "ping -c2 -W2 sql2 >/dev/null && echo sql1-to-sql2 ok"
log "step 1 done"
