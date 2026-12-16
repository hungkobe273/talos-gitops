# shellcheck shell=bash
# Common settings for the SQL Server AG lab on host2. Sourced by the other scripts.
set -euo pipefail

LIBVIRT_URI=qemu:///system
NET_NAME=sql-net
NET_PREFIX=10.20.0
GATEWAY=${NET_PREFIX}.1
VMS=(sql1 sql2 sql3)
DATA_VMS=(sql1 sql2)          # replicas holding labdb; sql3 is configuration-only (step 5)
declare -A VM_IP=([sql1]=${NET_PREFIX}.11 [sql2]=${NET_PREFIX}.12 [sql3]=${NET_PREFIX}.13)
# sql3: SQL Server refuses to start under ~2000 MB physical RAM; a 2048 MiB VM shows less, so 2304.
declare -A VM_RAM=([sql1]=2560 [sql2]=2560 [sql3]=2304)
declare -A SQL_PID=([sql1]=Developer [sql2]=Developer [sql3]=Express)
declare -A SQL_MEM=([sql1]=1536 [sql2]=1536 [sql3]=1024)
LISTENER_IP=${NET_PREFIX}.20
CLUSTER_NAME=sqlag
VCPUS=2
DISK_GB=25
POOL_DIR=/var/lib/libvirt/images
BASE_IMG_URL=https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
BASE_IMG=${POOL_DIR}/sqlag-noble-base.qcow2
WORK_DIR=${HOME}/sqlserver-ag
SECRETS=${WORK_DIR}/secrets.env
HOST_KEY=${WORK_DIR}/id_ed25519
SQLCMD=/opt/mssql-tools18/bin/sqlcmd
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

export LIBVIRT_DEFAULT_URI=$LIBVIRT_URI

log() { printf '%s %s\n' "$(date +%T)" "$*"; }

vssh() { # vssh <vm> [cmd...]  (ssh from host2 into a lab VM)
  local vm=$1; shift
  ssh -i "$HOST_KEY" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
      -o UserKnownHostsFile="$WORK_DIR/known_hosts" "ubuntu@${VM_IP[$vm]}" "$@"
}

load_secrets() {
  [[ -f $SECRETS ]] || { echo "missing $SECRETS (copy secrets.env.example, chmod 600)" >&2; exit 1; }
  [[ $(stat -c %a "$SECRETS") == 600 ]] || { echo "$SECRETS must be mode 600" >&2; exit 1; }
  # shellcheck disable=SC1090
  source "$SECRETS"
  : "${SA_PASSWORD:?}" "${CERT_PASSWORD:?}" "${MASTER_KEY_PASSWORD:?}"
}

need_step5_secrets() { # step 5: SQL login for the Pacemaker agent + hacluster OS user
  : "${PACEMAKER_PASSWORD:?add PACEMAKER_PASSWORD to $SECRETS}" "${HACLUSTER_PASSWORD:?add HACLUSTER_PASSWORD to $SECRETS}"
}

# primary_of: prints the data replica whose local AG role is PRIMARY (empty if none reachable).
primary_of() {
  local vm
  for vm in "${DATA_VMS[@]}"; do
    vssh "$vm" true 2>/dev/null || continue
    run_sql "$vm" /dev/stdin <<<"SET NOCOUNT ON; SELECT role_desc FROM sys.dm_hadr_availability_replica_states WHERE is_local=1;" 2>/dev/null \
      | grep -q '^PRIMARY' && { echo "$vm"; return 0; }
  done
  return 0
}

# run_sql <vm> <file.sql>: runs T-SQL as sa. Passwords travel on stdin, never argv.
run_sql() {
  local vm=$1 file=$2
  {
    printf 'export SQLCMDPASSWORD=%q\n' "$SA_PASSWORD"
    printf '%s -S localhost -U sa -C -b -W <<'"'"'EOSQL'"'"'\n' "$SQLCMD"
    printf ':setvar CERT_PASSWORD "%s"\n' "$CERT_PASSWORD"
    printf ':setvar MASTER_KEY_PASSWORD "%s"\n' "$MASTER_KEY_PASSWORD"
    printf ':setvar PACEMAKER_PASSWORD "%s"\n' "${PACEMAKER_PASSWORD:-unset}"
    cat "$file"
    printf '\nEOSQL\n'
  } | vssh "$vm" 'bash -s'
}
