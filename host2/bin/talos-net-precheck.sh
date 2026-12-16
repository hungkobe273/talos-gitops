#!/usr/bin/env bash
# talos-net-precheck.sh - kiem Internet / captive portal luc host2 boot (16/12, sau su co khoi dong lanh 15/12).
# Chay boi talos-net-precheck.service (oneshot, chay nen, khong chan boot hay VM).
#
# Vi sao khong chan VM: cum on-prem (cp1, w1, w2) khong can Internet de len; w3 do lich GCP bat 08:15, host2 khong
# chan duoc. Thu that su hong khi thieu Internet la tunnel toi w3 (kubespan-wstunnel), Vault unseal (KMS), Keycloak
# (DB Supabase), Argo CD (Git). Nen script nay CANH BAO to va som, va noi lai tunnel ngay khi co mang;
# pod Terminating tren w3 do watchdog xu ly (w3_oos_reconcile).
#
# Phan loai bang http://connectivitycheck.gstatic.com/generate_204:
#   204          -> OK
#   30x / 200    -> PORTAL (portal chan va tra trang dang nhap)
#   000 / khac   -> NONE (khong co mang / DNS)
# Ghi trang thai vao /run/talos-net/state (doc boi /etc/profile.d/talos-net-warning.sh khi ssh vao host2) va journal.
set -uo pipefail
STATE_DIR=/run/talos-net
STATE=$STATE_DIR/state
TIMEOUT="${NET_PRECHECK_TIMEOUT:-5400}"   # 90 phut, sau do de watchdog lo
URL=http://connectivitycheck.gstatic.com/generate_204
say() { echo "$(date +%T) $*"; }
mkdir -p "$STATE_DIR"; chmod 755 "$STATE_DIR"

probe() {
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "$URL" 2>/dev/null) || true
  case $code in
    204) echo OK ;;
    30[1278]|200) echo PORTAL ;;
    *) echo "NONE" ;;
  esac
}

end=$(( $(date +%s) + TIMEOUT )); first=""; last=""
while :; do
  st=$(probe)
  if [[ $st != "$last" ]]; then
    case $st in
      OK)     say "Internet OK" ;;
      PORTAL) say "CANH BAO: host2 dang bi captive portal chan. Dang nhap portal tren host2. Chua dang nhap thi w3 NotReady, Vault sealed, Keycloak/Argo CD loi" ;;
      NONE)   say "CANH BAO: host2 chua co mang (khong toi duoc $URL). Kiem cap mang / DHCP / portal" ;;
    esac
    echo "$st $(date +%s)" > "$STATE"
    last=$st; first=${first:-$st}
  fi
  [[ $st == OK ]] && break
  (( $(date +%s) >= end )) && { say "het ${TIMEOUT}s van chua co Internet, thoat (watchdog tiep tuc bao)"; exit 1; }
  sleep 15
done

# Mang vua co sau mot luc bi chan: noi lai tunnel ngay thay vi cho backoff (wstunnel toi 1 phut, gcp-tunnel lau hon)
if [[ $first != OK ]]; then
  for u in kubespan-wstunnel gcp-tunnel-jenkins gcp-tunnel-gitlab; do
    systemctl try-restart "$u" && say "da khoi dong lai $u"
  done
fi
exit 0
