#!/usr/bin/env bash
# Step 2 (CHANGE, run on host2): install SQL Server 2022 (Developer on sql1/sql2, Express on sql3) + mssql-tools18,
# enable HADR, set memory limit. Run one VM at a time (single HDD).
source "$(dirname "$0")/env.sh"
load_secrets

for vm in "${@:-${VMS[@]}}"; do
  log "install on $vm"
  {
    printf 'export SA_PASSWORD=%q MEMLIMIT=%q PID=%q\n' "$SA_PASSWORD" "${SQL_MEM[$vm]}" "${SQL_PID[$vm]}"
    cat <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
if ! dpkg -s mssql-server >/dev/null 2>&1; then
  curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | sudo gpg --dearmor --yes -o /usr/share/keyrings/microsoft-prod.gpg
  rel=24.04
  curl -fsI "https://packages.microsoft.com/config/ubuntu/$rel/mssql-server-2022.list" >/dev/null || rel=22.04
  curl -fsSL "https://packages.microsoft.com/config/ubuntu/$rel/mssql-server-2022.list" | sudo tee /etc/apt/sources.list.d/mssql-server-2022.list >/dev/null
  curl -fsSL "https://packages.microsoft.com/config/ubuntu/$rel/prod.list" | sudo tee /etc/apt/sources.list.d/mssql-release.list >/dev/null
  sudo sed -i 's#^deb \[#deb [signed-by=/usr/share/keyrings/microsoft-prod.gpg #; s#^deb http#deb [signed-by=/usr/share/keyrings/microsoft-prod.gpg] http#' /etc/apt/sources.list.d/mssql-*.list
  sudo apt-get update -q
  sudo apt-get install -y -q mssql-server
  echo "repo ubuntu/$rel"
fi
# SQL Server 2022 has no noble repo yet; the jammy build needs liblber-2.5 / libldap-2.5,
# which noble does not ship. Pull only that package from jammy-updates (pinned).
if ! ldconfig -p | grep -q 'liblber-2.5.so.0'; then
  echo 'deb http://archive.ubuntu.com/ubuntu jammy-updates main' | sudo tee /etc/apt/sources.list.d/jammy-ldap.list >/dev/null
  printf 'Package: *\nPin: release n=jammy-updates\nPin-Priority: 1\n\nPackage: libldap-2.5-0\nPin: release n=jammy-updates\nPin-Priority: 500\n' \
    | sudo tee /etc/apt/preferences.d/jammy-ldap >/dev/null
  sudo apt-get update -q
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q libldap-2.5-0
fi
if ! dpkg -s mssql-tools18 >/dev/null 2>&1; then
  sudo ACCEPT_EULA=Y apt-get install -y -q mssql-tools18 unixodbc-dev
fi
if ! sudo test -f /var/opt/mssql/data/master.mdf; then
  sudo MSSQL_SA_PASSWORD="$SA_PASSWORD" MSSQL_PID="$PID" ACCEPT_EULA=Y /opt/mssql/bin/mssql-conf -n setup
fi
sudo /opt/mssql/bin/mssql-conf set hadr.hadrenabled 1
sudo /opt/mssql/bin/mssql-conf set memory.memorylimitmb "$MEMLIMIT"
# First stop after setup can hang (unit TimeoutStopSec is 30 min): give it 90 s, then kill.
sudo timeout 90 systemctl stop mssql-server || sudo systemctl kill --signal=SIGKILL mssql-server || true
sleep 2
sudo systemctl start mssql-server
systemctl is-active mssql-server
REMOTE
  } | vssh "$vm" 'bash -s'
  for _ in $(seq 30); do
    run_sql "$vm" /dev/stdin <<<"SELECT @@SERVERNAME AS name, SERVERPROPERTY('IsHadrEnabled') AS hadr, SERVERPROPERTY('Edition') AS edition;" && break
    sleep 5
  done
done
log "step 2 done"
