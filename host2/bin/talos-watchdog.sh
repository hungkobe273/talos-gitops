#!/usr/bin/env bash
# talos-watchdog.sh - "nguoi canh" ngoai cum talos-kvm, chay tren host2 bang systemd timer.
# Viet 23/10 (Phuc), chay tren host2 tu 23/10; dua vao Git 05/11 khi them kiem tra NFS.
#
# 06/11: them taint out-of-service cho worker da tat han (oos_reconcile), de StatefulSet chuyen node.
# 09/11: bo kiem tra NFS (go NFS cung Harbor); srv_disk nay do dia chua VM.
# 10/11: eso_kick (moi 120 s) - annotate ClusterSecretStore khi Vault da len ma store van loi (ESO backoff toi ~16 phut),
#        roi annotate force-sync cho ExternalSecret chua Ready khi store da Ready.
# 23/12: mysql_label - gan lai nhan db-role=primary khi ca hai pod MySQL mat nhan.
# 23/12: tham so mysql-label-loop - chi lap mysql_label moi 15 giay (talos-watchdog-mysql.service). Sau khi cai ban moi cua
#        file nay phai restart service do; lan chay 3 phut van goi mysql_label de du phong.
# 23/12: disk_health - SMART cua o chua VM, doc tu udisks2 (audit #15).
# 24/12: mysql_backup - bao khi ban dump MySQL hang ngay loi (mysql-lab-backup.sh khong lam hong unit backup).
# 24/12: planned_stop - khong bao vms/api khi cum tat boi talos-cluster-stop.sh (dau $STATE/planned-stop).
#
# Kiem tra moi lan chay: Internet cua host2, PSI io, 3 VM running, dung luong dia chua VM
# (/var/lib/libvirt/images), kube-apiserver /readyz, so node Ready,
# Prometheus /-/ready, Alertmanager /-/ready, Watchdog co dang firing trong Alertmanager
# (= duong Prometheus -> Alertmanager con song).
# Chi bao Telegram khi doi trang thai (OK->LOI sau FAIL_AFTER lan lien tiep, LOI->OK),
# nhac lai khi loi keo dai REMIND_SEC. Khong gui duoc (mat Internet) -> giu trong pending.txt,
# gui bu khi co mang lai.
#
# Bien moi truong (dat trong unit):
#   STATE_DIRECTORY        tu StateDirectory= (bat buoc)
#   CREDENTIALS_DIRECTORY  tu LoadCredential= (chua file telegram-bot-token, tuy chon hc-ping-url)
#   TG_CHAT_ID             chat id Telegram
#   KUBECONFIG             kubeconfig tren host2
#   WATCHDOG_DRY_RUN=1     chi ghi log, khong gui Telegram (dung khi thu tay)
#
# File dieu khien trong $STATE_DIRECTORY (user ngochung tu tao/xoa, khong can sudo):
#   pause-until     so epoch; truoc thoi diem do script bo qua moi kiem tra
#   planned-stop    "<stopping|stopped> <epoch> <boot_id>", do talos-cluster-stop.sh ghi; xem planned_stop_active
#   force-test      co file -> gui 1 tin thu roi xoa file
#   simulate-fail   moi dong 1 ten kiem tra (internet, psi_io, vms, srv_disk, disk_health, backup_age, mysql_backup, api, nodes, paused,
#                   prometheus, grafana_dash, alertmanager, pipeline, w3_tunnel) -> coi nhu loi, de thu ma khong dong vao cum
#
# Khong bao gio dung `set -x`: token Telegram nam trong bien cuc bo cua tg_send.
set -euo pipefail

: "${STATE_DIRECTORY:?can chay qua systemd (StateDirectory=) hoac dat STATE_DIRECTORY khi thu tay}"
STATE="${STATE_DIRECTORY%%:*}"            # StateDirectory co the co nhieu thu muc, lay cai dau
TG_CHAT_ID="${TG_CHAT_ID:-}"
DRY_RUN="${WATCHDOG_DRY_RUN:-0}"

VMS="${WATCHDOG_VMS:-cp1 w1 w2}"
EXPECTED_NODES="${WATCHDOG_EXPECTED_NODES:-3}"
FAIL_AFTER="${WATCHDOG_FAIL_AFTER:-2}"      # so lan loi lien tiep truoc khi bao (chong bao nham khi PSI vot)
REMIND_SEC="${WATCHDOG_REMIND_SEC:-21600}"  # nhac lai moi 6 gio neu van loi
BOOT_GRACE="${WATCHDOG_BOOT_GRACE:-900}"    # 15 phut dau sau boot: khoi dong lanh ~10 phut, bo qua
PSI_HIGH=40                                 # vao LOI khi full avg60 >= 40 (runbook 3.8)
PSI_LOW=25                                  # ra LOI khi < 25 (tre de khong nhap nhay)
PSI_FILE="${WATCHDOG_PSI_FILE:-/proc/pressure/io}"  # doi duoc khi thu tren may khac
DISK_DIR="${WATCHDOG_DISK_DIR:-/var/lib/libvirt/images}"
SRV_DISK_MAX="${WATCHDOG_SRV_DISK_MAX:-85}" # % dung cua filesystem chua DISK_DIR (dia qcow2 cua VM)
# Worker VM -> ten node, cho taint out-of-service (06/11, xem oos_reconcile)
OOS_MAP="${WATCHDOG_OOS_MAP:-w1=talos-hdl-7jo w2=talos-iv6-z5m}"
OOS_TAINT=node.kubernetes.io/out-of-service
# Tuoi backup (12/11, audit obs0): mtime dau do drop-in 40-stamp.conf cham khi talos-etcd-backup.service thanh cong
BACKUP_STAMP="${WATCHDOG_BACKUP_STAMP:-/home/ngochung/talos-kvm/.backup-last-ok}"
BACKUP_MAX_H="${WATCHDOG_BACKUP_MAX_H:-26}"         # T3-T7: hom qua phai co backup (tat cum ~16:50 hoac 10:30)
BACKUP_MAX_H_MON="${WATCHDOG_BACKUP_MAX_H_MON:-74}" # T2: ban thu 6 van hop le

NS=monitoring
PROM_SVC=kps-kube-prometheus-stack-prometheus:9090
GRAFANA_SVC=kps-grafana:80
GRAFANA_SETTLE="${WATCHDOG_GRAFANA_SETTLE:-600}"  # Grafana Ready chua du 10 phut thi chua so (dang provisioning)
AM_SVC=kps-kube-prometheus-stack-alertmanager:9093

now=$(date +%s)
HOST=$(hostname -s)

log() { echo "$*"; }   # stdout -> journald (journalctl -u talos-watchdog)

kk() { kubectl --request-timeout=10s --cache-dir "$STATE/kube-cache" "$@"; }

one_line() { tr '\n\r' '  ' | sed 's/ *$//' | cut -c1-200; }

# --- Telegram -----------------------------------------------------------------------------
# Token khong xuat hien tren dong lenh (ps, /proc/*/cmdline): URL dua cho curl qua stdin (-K -),
# printf la lenh noi bo cua bash nen khong tao tien trinh mang token.
tg_send() {
  local text=$1 token resp
  if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN, khong gui: $text"; return 0; fi
  [[ -n ${CREDENTIALS_DIRECTORY:-} && -r $CREDENTIALS_DIRECTORY/telegram-bot-token ]] || { log "thieu credential telegram-bot-token"; return 1; }
  [[ -n $TG_CHAT_ID ]] || { log "thieu TG_CHAT_ID"; return 1; }
  token=$(tr -d '[:space:]' < "$CREDENTIALS_DIRECTORY/telegram-bot-token")
  resp=$(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$token" \
    | curl -sS --max-time 15 -K - \
        --data-urlencode "chat_id=$TG_CHAT_ID" \
        --data-urlencode "text=$text" 2>/dev/null) || return 1
  [[ $resp == *'"ok":true'* ]]
}

NET_OK=0
PENDING="$STATE/pending.txt"

flush_pending() {
  [[ -s $PENDING ]] || return 0
  local body
  body=$(tail -n 30 "$PENDING" | cut -c1-3300)
  if tg_send "[watchdog $HOST] Tin giu lai luc khong gui duoc:"$'\n'"$body"; then
    : > "$PENDING"; log "da gui bu pending"
  else
    return 1
  fi
}

notify() {
  local msg=$1
  log "BAO: $msg"
  if [[ $NET_OK == 1 ]] && flush_pending && tg_send "[watchdog $HOST] $msg"; then
    return 0
  fi
  printf '%s %s\n' "$(date '+%d/%m %H:%M')" "$msg" >> "$PENDING"
  log "khong gui duoc, da giu trong pending.txt"
}

# --- Trang thai tung kiem tra -------------------------------------------------------------
# $STATE/<ten>.state: "<OK|FAIL> <since_epoch> <so_lan_loi_lien_tiep> <lan_bao_cuoi_epoch>"
record() {
  local name=$1 res=$2 detail=$3 f="$STATE/$1.state"
  local st=OK since=$now cnt=0 last=0
  if [[ -f $f ]]; then read -r st since cnt last < "$f" || true; fi

  if [[ $res == ok ]]; then
    if [[ $st == FAIL ]]; then
      notify "DA ON: $name - $detail (loi keo dai $(( (now - since) / 60 )) phut, tu $(date -d "@$since" '+%H:%M %d/%m'))"
      since=$now
    fi
    st=OK; cnt=0
  else
    cnt=$((cnt + 1))
    if [[ $st == OK && $cnt -ge $FAIL_AFTER ]]; then
      st=FAIL; since=$now; last=$now
      notify "LOI: $name - $detail"
    elif [[ $st == FAIL && $(( now - last )) -ge $REMIND_SEC ]]; then
      last=$now
      notify "VAN LOI: $name - $detail (tu $(date -d "@$since" '+%H:%M %d/%m'))"
    fi
  fi
  log "$name: res=$res state=$st cnt=$cnt detail=$detail"
  printf '%s %s %s %s\n' "$st" "$since" "$cnt" "$last" > "$f"
}

simulated() { [[ -f $STATE/simulate-fail ]] && grep -qx "$1" "$STATE/simulate-fail"; }

# run_check <ten> <ham kiem tra>: ham in 1 dong mo ta, tra 0 = OK, khac 0 = loi
run_check() {
  local name=$1 fn=$2 detail
  if simulated "$name"; then record "$name" fail "GIA LAP (simulate-fail)"; return 1; fi
  if detail=$("$fn" 2>&1); then
    record "$name" ok "$(one_line <<<"${detail:-ok}")"; return 0
  else
    record "$name" fail "$(one_line <<<"${detail:-loi}")"; return 1
  fi
}

# --- Cac ham kiem tra ---------------------------------------------------------------------
chk_internet() {
  local code
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 https://api.telegram.org/ 2>/dev/null) || true
  if [[ -n $code && $code != 000 ]]; then echo "HTTP $code"; return 0; fi
  echo "khong toi duoc api.telegram.org (portal het han?)"; return 1
}

chk_psi_io() {
  local v prev=OK lim=$PSI_HIGH
  v=$(awk '/^full/ { for (i = 2; i <= NF; i++) if ($i ~ /^avg60=/) { sub("avg60=", "", $i); print $i } }' "$PSI_FILE")
  if [[ -f $STATE/psi_io.state ]]; then read -r prev _ < "$STATE/psi_io.state" || true; fi
  [[ $prev == FAIL ]] && lim=$PSI_LOW
  if awk -v v="$v" -v l="$lim" 'BEGIN { exit !(v < l) }'; then echo "PSI io full avg60=${v}%"; return 0; fi
  echo "PSI io full avg60=${v}% (nguong ${lim}%, xem runbook 3.8)"; return 1
}

chk_vms() {
  local v s bad=()
  for v in $VMS; do
    s=$(virsh -c qemu:///system domstate "$v" 2>&1) || s="loi virsh"
    s=$(one_line <<<"$s")
    [[ $s == running ]] || bad+=("$v=$s")
  done
  if (( ${#bad[@]} == 0 )); then echo "VM running: $VMS"; return 0; fi
  echo "VM khong chay: ${bad[*]}"; return 1
}

# 24/12: tat cum co ke hoach thi vms va api loi la dung, khong bao. talos-cluster-stop.sh ghi dau $STATE/planned-stop.
# Dau chi con hieu luc khi moi dieu sau dung, sai mot dieu la kiem tra va bao binh thuong:
#   - cung boot_id: host2 khoi dong lai la dau het hieu luc (VM khong tu len thi van bao)
#   - stopping: chua qua STOPPING_MAX (script tat bi dut giua chung thi van bao)
#   - stopped: chua qua STOPPED_MAX va moi VM dang "shut off" (bat lai VM nao la het hieu luc; talos-cluster-resume.sh
#     cung xoa dau)
# In ly do; tra 0 = dang tat co ke hoach. Dau het hieu luc thi xoa, tru khi DRY_RUN.
PLANNED="$STATE/planned-stop"
PLANNED_STOPPING_MAX="${WATCHDOG_PLANNED_STOPPING_MAX:-1200}"   # tat het khoang 3-6 phut, xau nhat khoang 13 phut
PLANNED_UNTIL="${WATCHDOG_PLANNED_UNTIL:-08:50}"   # "stopped" het han gio nay cua ngay lam viec ke tiep (cum bat lai thu 2 toi thu 6)
BOOT_ID_FILE="${WATCHDOG_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
planned_stop_active() {
  local phase="" at="" boot="" age v s why="" until days=1 off=1
  [[ -f $PLANNED ]] || return 1
  read -r phase at boot < "$PLANNED" || true
  if [[ ! $phase =~ ^(stopping|stopped)$ || ! $at =~ ^[0-9]+$ ]]; then why="noi dung sai"
  elif [[ $boot != "$(cat "$BOOT_ID_FILE")" ]]; then why="host2 da khoi dong lai"
  else
    age=$(( now - at ))
    case $(date -d "@$at" +%u) in 5) days=3 ;; 6) days=2 ;; esac
    until=$(date -d "$(date -d "@$at" +%F) +$days days $PLANNED_UNTIL" +%s)
    if (( age < -60 )); then why="gio trong dau o tuong lai"
    elif [[ $phase == stopping ]]; then
      if (( age > PLANNED_STOPPING_MAX )); then why="dang tat qua $(( PLANNED_STOPPING_MAX / 60 )) phut chua xong"
      else
        # VM tat xong sau khi stop script da thoat (tat cham, script bi ngat): ghi not "stopped"
        for v in $VMS; do [[ $(virsh -c qemu:///system domstate "$v" 2>/dev/null | one_line) == "shut off" ]] || off=0; done
        if (( off )) && [[ $DRY_RUN != 1 ]]; then echo "stopped $at $boot" > "$PLANNED.new" && mv "$PLANNED.new" "$PLANNED"; fi
      fi
    elif (( now > until )); then why="qua $(date -d "@$until" '+%H:%M %d/%m')"
    else
      for v in $VMS; do
        # virsh loi: khong tin dau lan nay (de vms bao), nhung giu dau
        s=$(virsh -c qemu:///system domstate "$v" 2>/dev/null) || { echo "khong hoi duoc virsh ve $v, kiem tra binh thuong"; return 1; }
        s=$(one_line <<<"$s")
        [[ $s == "shut off" ]] || { why="VM $v $s"; break; }
      done
    fi
  fi
  if [[ -z $why ]]; then echo "cum tat co ke hoach ($phase tu $(date -d "@$at" '+%H:%M %d/%m')), bo qua vms, api va cac muc trong cum"; return 0; fi
  [[ $DRY_RUN == 1 ]] || rm -f "$PLANNED"
  echo "dau planned-stop het hieu luc: $why"; return 1
}

chk_srv_disk() {
  local p
  p=$(df --output=pcent "$DISK_DIR" 2>/dev/null | tail -1 | tr -cd '0-9')
  [[ -n $p ]] || { echo "khong doc duoc df $DISK_DIR"; return 1; }
  if (( p < SRV_DISK_MAX )); then echo "$DISK_DIR dung ${p}%"; return 0; fi
  echo "$DISK_DIR dung ${p}% (nguong ${SRV_DISK_MAX}%): dia qcow2 cua VM sap day"; return 1
}

# 23/12: SMART cua o chua DISK_DIR (HDD duy nhat, da chay ~59.700 gio). udisks2 tu doc SMART ~10 phut/lan va giu san, o day
# chi hoi qua D-Bus: khong can sudo, khong cham dia. Bao khi: SMART/thuoc tinh loi, self-test loi, bad sector (5, 197, 198)
# hoac loi cap (199) TANG so voi moc, hoac so lieu qua cu. Moc: $STATE/disk-smart-<o>, tao lan dau (5/197/198 = 0, 199 =
# so hien tai); thay o thi tu co moc moi. Da xem va chap nhan so moi thi sua file moc, vd: 5=8 197=0 198=0 199=2
DISK_SMART_STALE="${WATCHDOG_DISK_SMART_STALE:-7200}"
chk_disk_health() {
  local ud=org.freedesktop.UDisks2 root=/org/freedesktop/UDisks2 src drv props attrs
  src=$(findmnt -nro SOURCE -T "$DISK_DIR" 2>/dev/null) || { echo "khong ro o chua $DISK_DIR"; return 1; }
  drv=$(busctl --timeout=15 --json=short get-property $ud "$root/block_devices/${src##*/}" $ud.Block Drive 2>/dev/null | jq -r .data)
  [[ $drv == "$root"/drives/* ]] || { echo "udisks2 khong cho biet o cua $src (systemctl status udisks2)"; return 1; }
  props=$(busctl --timeout=15 --json=short call $ud "$drv" org.freedesktop.DBus.Properties GetAll s $ud.Drive.Ata 2>&1) \
    || { echo "khong doc duoc SMART cua ${drv##*/}: $(one_line <<<"$props")"; return 1; }
  attrs=$(busctl --timeout=15 --json=short call $ud "$drv" $ud.Drive.Ata SmartGetAttributes 'a{sv}' 0 2>&1) \
    || { echo "khong doc duoc thuoc tinh SMART cua ${drv##*/}: $(one_line <<<"$attrs")"; return 1; }
  PROPS=$props ATTRS=$attrs python3 - "$STATE/disk-smart-${drv##*/}" "$now" "$DISK_SMART_STALE" <<'PY'
import json, os, sys
base_file, now, stale = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
p = {k: v["data"] for k, v in json.loads(os.environ["PROPS"])["data"][0].items()}
raw = {a[0]: a[6] for a in json.loads(os.environ["ATTRS"])["data"][0]}
names = {5: "reallocated", 197: "pending", 198: "uncorrectable", 199: "crc-cap"}
if not (p["SmartSupported"] and p["SmartEnabled"]):
    print("SMART dang tat hoac o khong ho tro"); sys.exit(1)
cur = {i: raw[i] for i in names if i in raw}
if os.path.exists(base_file):
    base = {int(k): int(v) for k, v in (x.split("=") for x in open(base_file).read().split())}
else:
    base = {i: (v if i == 199 else 0) for i, v in cur.items()}
    with open(base_file, "w") as f:
        f.write(" ".join("%d=%d" % x for x in base.items()) + "\n")
bad = []
if p["SmartFailing"]:
    bad.append("SMART bao O SAP HONG")
if p["SmartNumAttributesFailing"] > 0:
    bad.append("%d thuoc tinh duoi nguong" % p["SmartNumAttributesFailing"])
if p["SmartSelftestStatus"].startswith("error") or p["SmartSelftestStatus"] == "fatal":
    bad.append("self-test: " + p["SmartSelftestStatus"])
bad += ["%s %d (moc %d)" % (names[i], v, base.get(i, 0)) for i, v in cur.items() if v > base.get(i, 0)]
if bad:
    bad.append("kiem backup ngoai may, chuan bi thay o (chi crc-cap tang: kiem cap SATA)")
age = now - p["SmartUpdated"]
if age > stale:
    bad.append("so lieu SMART cu %d phut, kiem systemctl status udisks2" % (age // 60))
if bad:
    print("; ".join(bad)); sys.exit(1)
print("SMART tot, %d gio, %.0f do C, " % (p["SmartPowerOnSeconds"] // 3600, p["SmartTemperature"] - 273.15)
      + " ".join("%s=%d" % (names[i], v) for i, v in cur.items()))
PY
}

# Chi kiem khi cp1 dang chay (cum tat thi khong co gi moi de backup). Sau ngay nghi (cum khong bat) se bao 1 lan
# luc sang, dung y: lan backup cuoi da cu; muon im thi cham tay: touch <BACKUP_STAMP>.
chk_backup_age() {
  [[ $(virsh -c qemu:///system domstate cp1 2>/dev/null) == running ]] || { echo "cp1 khong chay, bo qua"; return 0; }
  [[ -f $BACKUP_STAMP ]] || { echo "chua co dau $BACKUP_STAMP (cho lan backup thanh cong dau tien)"; return 0; }
  local mt max age_h
  mt=$(stat -c %Y "$BACKUP_STAMP")
  max=$BACKUP_MAX_H; [[ $(date +%u) == 1 ]] && max=$BACKUP_MAX_H_MON
  age_h=$(( (now - mt) / 3600 ))
  if (( age_h >= max )); then
    echo "backup thanh cong cuoi luc $(date -d "@$mt" '+%H:%M %d/%m') (${age_h} gio truoc, nguong ${max} gio). Chay backup tay (runbook 2.1) hoac kiem journalctl -u talos-etcd-backup"
    return 1
  fi
  echo "backup cuoi $(date -d "@$mt" '+%H:%M %d/%m') (${age_h} gio)"
}

# 24/12: mysql-lab-backup.sh loi van thoat 0, truoc day chi co dong WARN trong journal. Doc file ket qua cua no; chi doc file
# nen kiem ca khi cum da tat (backup 16:45, tat 16:50). Het loi: chay lai ~/bin/mysql-lab-backup.sh khi cum dang chay.
MYSQL_BACKUP_STATUS="${WATCHDOG_MYSQL_BACKUP_STATUS:-/home/ngochung/talos-kvm/.mysql-backup-status}"
chk_mysql_backup() {
  local res="" at="" text="" stamp=0 when
  [[ -f $MYSQL_BACKUP_STATUS ]] || { echo "chua co $MYSQL_BACKUP_STATUS (cho lan backup dau tien)"; return 0; }
  read -r res at text < "$MYSQL_BACKUP_STATUS" || true
  [[ $at =~ ^[0-9]+$ ]] || { echo "$MYSQL_BACKUP_STATUS sai noi dung"; return 1; }
  when=$(date -d "@$at" '+%H:%M %d/%m')
  # Buoc MySQL chay truoc khi unit backup cham BACKUP_STAMP vai phut; lech nhieu hon = unit chay ma khong goi buoc nay
  [[ -f $BACKUP_STAMP ]] && stamp=$(stat -c %Y "$BACKUP_STAMP")
  if (( stamp - at > 1800 )); then echo "lan backup $(date -d "@$stamp" '+%H:%M %d/%m') khong co ban dump MySQL (lan cuoi $when)"; return 1; fi
  case $res in
    ok|skip) echo "MySQL $res $when: $text" ;;
    running) (( now - at < 900 )) && { echo "dang dump MySQL tu $when"; return 0; }; echo "dump MySQL bat dau $when nhung khong xong"; return 1 ;;
    partial) echo "dump MySQL $when thieu mot phan: $text. Sua xong chay ~/bin/mysql-lab-backup.sh"; return 1 ;;
    *) echo "dump MySQL $when loi: $text. Sua xong chay ~/bin/mysql-lab-backup.sh"; return 1 ;;
  esac
}

chk_api() {
  local out
  out=$(kk get --raw /readyz 2>&1) || { echo "apiserver khong tra loi: $out"; return 1; }
  echo "/readyz $out"
}

# 01/12: KubeSpan toi w3 di qua wstunnel (host2 -> jenkins-1:443 -> w3), xem docs/bao-cao-su-co-w3.md.
# Chi kiem trong gio w3 bat (lich GCP 08:15-17:15 T2-T6, chua 15 phut dau/cuoi).
W3_HOURS="${WATCHDOG_W3_HOURS:-0830-1700}"
chk_w3_tunnel() {
  local hm dow st out
  hm=$(date +%H%M); dow=$(date +%u)
  if (( dow > 5 || 10#$hm < 10#${W3_HOURS%-*} || 10#$hm >= 10#${W3_HOURS#*-} )); then echo "ngoai gio w3"; return 0; fi
  st=$(systemctl is-active kubespan-wstunnel 2>&1 || true)
  [[ $st == active ]] || { echo "unit kubespan-wstunnel $st (w3 mat KubeSpan)"; return 1; }
  out=$(kk get node w3 --no-headers 2>&1) || { echo "khong doc duoc node w3: $out"; return 1; }
  [[ $(awk '{print $2}' <<<"$out") == Ready* ]] || { echo "w3 $(awk '{print $2}' <<<"$out"): tunnel qua jenkins-1 rot? (journalctl -u kubespan-wstunnel, jenkins-1 co bat?)"; return 1; }
  echo "w3 Ready qua tunnel"
}

chk_nodes() {
  local out ready total notready
  out=$(kk get nodes --no-headers 2>&1) || { echo "kubectl get nodes loi: $out"; return 1; }
  total=$(grep -c . <<<"$out" || true)
  ready=$(awk '$2 ~ /^Ready/' <<<"$out" | grep -c . || true)
  notready=$(awk '$2 !~ /^Ready/ { printf "%s(%s) ", $1, $2 }' <<<"$out")
  if (( ready >= EXPECTED_NODES )); then echo "$ready/$total node Ready"; return 0; fi
  echo "$ready/$EXPECTED_NODES node Ready; chua Ready: ${notready:-thieu node}"; return 1
}

chk_prometheus() {
  local out
  out=$(kk get --raw "/api/v1/namespaces/$NS/services/$PROM_SVC/proxy/-/ready" 2>&1) \
    || { echo "Prometheus chua ready: $out"; return 1; }
  echo "$out"
}

# 12/11: Grafana khoi dong lai co the bo do provisioning ("Could not set default permissions ... context canceled",
# 06/11 va 12/11): dashboard van co nhung Viewer/anonymous bi 403. So so dashboard anonymous thay voi so muc trong
# ConfigMap nhan grafana_dashboard. Lech thi bao, kem ten dashboard thieu; sua: UI dashboard > Settings > Permissions,
# them Role Viewer=View, Editor=Edit (URL ...?editview=permissions).
chk_grafana_dash() {
  local ready_since cms seen
  ready_since=$(kk -n "$NS" get pod -l app.kubernetes.io/name=grafana     -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].lastTransitionTime}' 2>/dev/null)
  [[ -n $ready_since ]] || { echo "chua co pod Grafana Ready, bo qua"; return 0; }
  if (( now - $(date -d "$ready_since" +%s) < GRAFANA_SETTLE )); then echo "Grafana moi Ready luc $ready_since, cho provisioning xong"; return 0; fi
  cms=$(kk get cm -A -l grafana_dashboard -o json 2>&1) || { echo "khong doc duoc ConfigMap dashboard: $(one_line <<<"$cms")"; return 1; }
  seen=$(kk get --raw "/api/v1/namespaces/$NS/services/$GRAFANA_SVC/proxy/api/search?type=dash-db&limit=5000" 2>&1)     || { echo "khong goi duoc Grafana /api/search: $(one_line <<<"$seen")"; return 1; }
  # ConfigMap dashboard co the vai MB (qua gioi han 128 KB cua 1 bien moi truong) -> dua qua stdin
  SEEN=$seen python3 -c '
import json, os, sys
seen = {d.get("uid") for d in json.loads(os.environ["SEEN"])}
want = {}
for cm in json.load(sys.stdin)["items"]:
    for v in (cm.get("data") or {}).values():
        try:
            j = json.loads(v)
        except ValueError:
            continue
        want[j.get("uid")] = j.get("title", "?")
miss = sorted(t for u, t in want.items() if u not in seen)
if miss:
    print("anonymous thay %d/%d dashboard, thieu quyen Viewer: %s" % (len(want) - len(miss), len(want), "; ".join(miss)))
    sys.exit(1)
print("anonymous thay du %d dashboard" % len(want))
' <<<"$cms"
}

chk_alertmanager() {
  local out
  out=$(kk get --raw "/api/v1/namespaces/$NS/services/$AM_SVC/proxy/-/ready" 2>&1) \
    || { echo "Alertmanager chua ready: $out"; return 1; }
  echo "Alertmanager $out"
}

# Watchdog luon firing; mat khoi Alertmanager = Prometheus khong danh gia rule hoac khong gui duoc
chk_pipeline() {
  local out
  out=$(kk get --raw "/api/v1/namespaces/$NS/services/$AM_SVC/proxy/api/v2/alerts?active=true" 2>&1) \
    || { echo "khong doc duoc /api/v2/alerts: $out"; return 1; }
  if grep -q '"alertname":"Watchdog"' <<<"$out"; then echo "Watchdog dang firing trong Alertmanager"; return 0; fi
  echo "Watchdog KHONG co trong Alertmanager (Prometheus -> Alertmanager dut?)"; return 1
}

# 10/11: talos-cluster-stop.sh tam dung app co volume Longhorn (Vault, Grafana ve 0); talos-cluster-resume.sh tra lai
# luc boot. Quen resume (bat VM bang tay ma khong chay service) thi Vault nam o 0 pod -> bao.
chk_paused() {
  local apps
  apps=$(kk -n argocd get application -o jsonpath='{range .items[*]}{.metadata.name}={.metadata.annotations.talos-stop}{" "}{end}' 2>&1) \
    || { echo "khong doc duoc Application: $apps"; return 1; }
  apps=$(tr ' ' '\n' <<<"$apps" | grep -v -e '=$' -e '^$' | cut -d= -f1 | tr '\n' ' ')
  [[ -z $apps ]] && { echo "khong co app tam dung"; return 0; }
  echo "app van tam dung boi talos-cluster-stop.sh: $apps(Vault/Grafana o 0 pod). Chay: sudo systemctl start talos-cluster-resume.service"
  return 1
}

# --- Taint out-of-service (06/11) ---------------------------------------------------------
# Test N-1 06/11: rut dien w1 thi keycloak-0 (StatefulSet) ket tren node chet, Kubernetes khong tu tao
# ban moi (tranh 2 ban cung chay) nen SSO mat 20 phut. Cach chuan: gan taint
# node.kubernetes.io/out-of-service=nodeshutdown:NoExecute len node DA TAT HAN -> Kubernetes xoa cuong buc
# pod va thao volume, StatefulSet tao lai o worker con lai. Chi host2 biet chac VM da tat (virsh domstate),
# nen chi gan khi VM "shut off"/"crashed" VA node khong Ready. VM chay lai -> go taint ngay (ca luc
# boot grace va pause, de taint khong o lai lam hong cold start).
#   oos_reconcile remove : chi go taint khi VM da running
#   oos_reconcile apply  : gan taint khi VM tat va node khong Ready
oos_reconcile() {
  local mode=$1 pair vm node vs ready tainted
  for pair in $OOS_MAP; do
    vm=${pair%%=*}; node=${pair#*=}
    vs=$(virsh -c qemu:///system domstate "$vm" 2>/dev/null | one_line) || continue
    tainted=$(kk get node "$node" -o jsonpath="{.spec.taints[?(@.key==\"$OOS_TAINT\")].effect}" 2>/dev/null) || continue
    if [[ $mode == remove ]]; then
      [[ -n $tainted && $vs == running ]] || continue
      if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: se go taint $OOS_TAINT khoi $node"; continue; fi
      kk taint nodes "$node" "$OOS_TAINT-" >/dev/null \
        && notify "DA GO taint out-of-service khoi $node: VM $vm da chay lai"
      continue
    fi
    [[ -z $tainted ]] || continue
    case $vs in "shut off"|crashed) ;; *) continue ;; esac
    ready=$(kk get node "$node" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || continue
    [[ $ready != True ]] || continue
    if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: se gan taint $OOS_TAINT len $node (VM $vm $vs, Ready=$ready)"; continue; fi
    kk taint nodes "$node" "$OOS_TAINT=nodeshutdown:NoExecute" --overwrite >/dev/null \
      && notify "GAN taint out-of-service len $node: VM $vm $vs, node Ready=$ready. Pod tren node (ca StatefulSet nhu Keycloak) bi xoa cuong buc de chay lai o worker con lai. VM chay lai thi watchdog tu go taint"
  done
}

# --- Taint out-of-service cho w3 (16/12) ---------------------------------------------------
# Su co 15/12: host2 chua qua captive portal toi 09:28 -> tunnel toi w3 khong noi, w3 NotReady, 24 pod cu cua 14/12
# ket Terminating tren w3 nen keycloak-0, prometheus-0, alertmanager-0, argocd-application-controller-0 khong chay.
# host2 khong hoi duoc GCP (virsh khong ap dung, khong co gcloud) nen dung bang chung khac:
# talos-cluster-stop.sh ghi W3_STAMP khi Talos API w3 da im sau lenh tat. Neu lease kubelet w3 (kube-node-lease)
# gia han lan cuoi TRUOC dau do thi tu luc tat may kubelet chua noi duoc voi API lan nao -> sau reboot khong co
# container nao (Talos khong luu pod, kubelet can API de lay danh sach pod) -> xoa cuong buc pod la an toan.
# Lease moi hon dau (w3 tung song lai roi moi mat) -> KHONG tu gan: co the w3 van chay pod nhung mat mang
# (chia doi), 2 ban StatefulSet cung ghi -> chi bao, nguoi quyet. Lich GCP tu tat 17:15 khong co dau -> cung khong gan.
#   w3_oos_decide lease stamp ready tainted -> in apply | remove | keep (ham thuan, de thu bang tay)
W3_NODE="${WATCHDOG_W3_NODE:-w3}"
W3_STAMP="${WATCHDOG_W3_STAMP:-/home/ngochung/talos-kvm/.w3-stopped-at}"
w3_oos_decide() {
  local lease=$1 stamp=$2 ready=$3 tainted=$4
  if [[ -n $tainted ]]; then
    # kubelet w3 da gia han lease sau dau (dang song) hoac Ready -> go ngay de pod quay ve
    if [[ $ready == True ]] || (( lease > stamp )); then echo remove; else echo keep; fi
    return
  fi
  [[ $ready != True && $stamp -gt 0 && $lease -gt 0 ]] && (( lease < stamp )) && { echo apply; return; }
  echo keep
}
w3_oos_reconcile() {
  local mode=$1 stamp=0 lease_s lease ready tainted act
  [[ -r $W3_STAMP ]] && stamp=$(tr -cd '0-9' < "$W3_STAMP")
  lease_s=$(kk -n kube-node-lease get lease "$W3_NODE" -o jsonpath='{.spec.renewTime}' 2>/dev/null) || return 0
  lease=$(date -d "$lease_s" +%s 2>/dev/null || echo 0)
  ready=$(kk get node "$W3_NODE" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || return 0
  tainted=$(kk get node "$W3_NODE" -o jsonpath="{.spec.taints[?(@.key==\"$OOS_TAINT\")].effect}" 2>/dev/null) || return 0
  act=$(w3_oos_decide "$lease" "${stamp:-0}" "$ready" "$tainted")
  [[ $act == apply && $mode != apply ]] && return 0
  [[ $act == keep ]] && return 0
  if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: w3 out-of-service $act (lease $lease_s, dau $stamp, Ready=$ready)"; return 0; fi
  if [[ $act == remove ]]; then
    kk taint nodes "$W3_NODE" "$OOS_TAINT-" >/dev/null \
      && notify "DA GO taint out-of-service khoi w3: kubelet w3 song lai (Ready=$ready). descheduler-w3 (:55) dua pod uu tien w3 ve"
  else
    kk taint nodes "$W3_NODE" "$OOS_TAINT=nodeshutdown:NoExecute" --overwrite >/dev/null \
      && notify "GAN taint out-of-service len w3: Ready=$ready, lease kubelet cuoi $lease_s truoc luc tat w3 ($(date -d "@$stamp" '+%H:%M %d/%m')). Pod Terminating tren w3 bi xoa, StatefulSet chay lai o w1/w2. Kiem Internet/portal host2 va kubespan-wstunnel"
  fi
}

# 04/12: tat cum de lai pod Succeeded cua ReplicaSet (traefik 03/12; argocd-server, applicationset,
# argo-rollouts, longhorn-global-manager 04/12). Deployment da tao pod moi, pod cu khong bao gio chay lai,
# chi lam nhieu "kubectl get pods" va cau tra loi cua Hermes. Xoa sau boot grace (kubelet da cap nhat phase).
# 23/12: truoc do jsonpath bi xuong dong giua chuoi nen luon loi, ham chua tung xoa pod nao.
# Chi pod Succeeded co owner ReplicaSet; pod cua Job de Job tu don (history limit). Chi ghi log.
stale_rs_pods() {
  local list ns name n=0
  list=$(kk get pods -A --field-selector=status.phase=Succeeded     -o jsonpath='{range .items[?(@.metadata.ownerReferences[0].kind=="ReplicaSet")]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' 2>/dev/null) || { log "stale_rs_pods: khong doc duoc danh sach pod"; return 0; }
  while read -r ns name; do
    [[ -n $name ]] || continue
    if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: se xoa pod Succeeded $ns/$name"; continue; fi
    kk -n "$ns" delete pod "$name" --wait=false >/dev/null 2>&1 && { log "da xoa pod Succeeded $ns/$name"; n=$((n+1)); }
  done <<<"$list"
  (( n == 0 )) || log "stale_rs_pods: da xoa $n pod"
}

# 10/11: Vault dung vai phut (chuyen Longhorn) thi ClusterSecretStore loi InvalidProviderConfig. ESO v2.14 thu lai
# theo cap so nhan cua controller-runtime (toi ~16 phut), refreshInterval khong ap khi dang loi, khong co flag de
# chinh. Annotate store thi ESO reconcile ngay. Chi annotate khi vault-0 da Ready (unsealed) ma store van khong Ready,
# toi da 1 lan moi ESO_KICK_SEC cho moi store. Chi ghi log, khong bao Telegram (tu sua duoc, cold start cung gap).
# Cold start 10/11 11:06: lan kick 11:15:02 (vault-0 Ready tu 11:13:48) van "connection refused" toi vault-active
# (ESO chay tren w3, kube-proxy w3 chua cap nhat endpoint sau khi API chap chon), 300 s sau moi kick lai -> store
# Valid 11:21. Ha xuong 120 s = moi lan watchdog chay (3 phut); moi lan kick chi la 1 lan login Vault.
ESO_KICK_SEC="${WATCHDOG_ESO_KICK_SEC:-120}"
eso_kick() {
  local vready stores s last
  vready=$(kk -n vault get pod vault-0 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || return 0
  [[ $vready == True ]] || return 0
  stores=$(kk get clustersecretstore -o jsonpath='{range .items[?(@.status.conditions[0].status!="True")]}{.metadata.name}{"\n"}{end}' 2>/dev/null) || return 0
  for s in $stores; do
    last=$(cat "$STATE/eso-kick-$s" 2>/dev/null || echo 0)
    (( now - last >= ESO_KICK_SEC )) || continue
    if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: se annotate clustersecretstore $s"; continue; fi
    kk annotate clustersecretstore "$s" "watchdog.talos/force-sync=$now" --overwrite >/dev/null \
      && echo "$now" > "$STATE/eso-kick-$s" \
      && log "vault-0 Ready nhung clustersecretstore $s chua Ready: da annotate de ESO reconcile ngay"
  done
  # Cold start 10/11 09:51: store tu Valid lai nhung ExternalSecret demo-app-env van SecretSyncedError (lan thu cuoi
  # truoc khi store Valid 6 s, sau do cung lui theo cap so nhan). Store da Ready het thi annotate ExternalSecret chua Ready
  # (force-sync la cach ESO huong dan de lam moi ngay).
  [[ -z $stores ]] || return 0
  local es ns name key
  es=$(kk get externalsecret -A -o jsonpath='{range .items[?(@.status.conditions[0].status!="True")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}' 2>/dev/null) || return 0
  for s in $es; do
    ns=${s%%/*}; name=${s#*/}; key="eso-kick-es-$ns-$name"
    last=$(cat "$STATE/$key" 2>/dev/null || echo 0)
    (( now - last >= ESO_KICK_SEC )) || continue
    if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: se annotate externalsecret $s"; continue; fi
    kk -n "$ns" annotate externalsecret "$name" "force-sync=$now" --overwrite >/dev/null \
      && echo "$now" > "$STATE/$key" \
      && log "clustersecretstore Ready nhung externalsecret $s chua Ready: da annotate force-sync"
  done
}

# 23/12: nhan db-role=primary (Service mysql-primary) nam tren pod nen mat khi pod tao lai (22/12 sync mysql, ca hai pod
# mat nhan, khong ghi duoc qua Service toi sang 23/12). Khi KHONG pod nao co nhan thi gan lai cho primary.
# Chi gan khi chac chan: ca 2 pod tra loi, dung 1 pod cho ghi va khong phai replica, pod kia read-only va la replica.
# Con lai (thieu pod, 2 pod cung cho ghi sau failover) thi khong doan, de alert MySQLNoPrimary/MySQLMultiplePrimaries bao.
#   mysql_label_decide "<pod> <super_read_only> <co replica status 0|1>" ... -> in ten primary, tra 1 neu khong chac
mysql_label_decide() {
  local row pod ro rep pri="" npri=0 nrep=0
  for row in "$@"; do
    read -r pod ro rep <<<"$row"
    if [[ $ro == 0 && $rep == 0 ]]; then pri=$pod; npri=$((npri+1)); fi
    if [[ $ro == 1 && $rep == 1 ]]; then nrep=$((nrep+1)); fi
  done
  (( $# == 2 && npri == 1 && nrep == 1 )) && { echo "$pri"; return 0; }
  return 1
}
# Khoa de vong lap 15 giay va lan chay 3 phut khong cung gan va bao hai tin.
mysql_label() { ( flock -n 9 || exit 0; mysql_label_locked ) 9>"$STATE/mysql-label.lock"; }
mysql_label_locked() {
  local want have p out rows=() pri
  want=$(kk -n mysql get sts mysql -o jsonpath='{.spec.replicas}' 2>/dev/null) || return 0
  [[ $want == 2 ]] || return 0
  have=$(kk -n mysql get pod -l app=mysql,db-role=primary -o name 2>/dev/null) || return 0
  [[ -z $have ]] || return 0
  for p in mysql-0 mysql-1; do
    out=$(timeout 15 kubectl --cache-dir "$STATE/kube-cache" -n mysql exec "$p" -c mysql -- sh -c \
      'export MYSQL_PWD="$MYSQL_ROOT_PASSWORD"; ro=$(mysql -uroot -Nse "SELECT @@super_read_only") || exit 1
       st=$(mysql -uroot -e "SHOW REPLICA STATUS\G") || exit 1
       case $st in *Source_Host:*) echo "$ro 1" ;; *) echo "$ro 0" ;; esac' 2>/dev/null) \
      || { log "mysql_label: $p khong tra loi, chua gan nhan"; return 0; }
    rows+=("$p $out")
  done
  pri=$(mysql_label_decide "${rows[@]}") || { log "mysql_label: khong ro primary (${rows[*]}), khong gan nhan"; return 0; }
  if [[ $DRY_RUN == 1 ]]; then log "DRY_RUN: se gan db-role=primary cho $pri"; return 0; fi
  kk -n mysql label pod "$pri" db-role=primary >/dev/null \
    && notify "Da gan lai nhan db-role=primary cho mysql/$pri (pod tao lai nen mat nhan); Service mysql-primary ghi duoc lai"
}

# Vong lap cho talos-watchdog-mysql.service. M2 23/12: pod primary tao lai sau 36 s nhung nhan phai cho toi nhip 3 phut.
# Khong bo qua 15 phut dau sau boot (mysql_label_decide chi gan khi chac chan); van ton trong pause-until.
# Chi ghi log khi noi dung doi. Khong gui bu pending.txt (viec cua lan chay 3 phut), chi them vao khi gui loi.
mysql_label_loop() {
  local out prev="" until_ts
  flush_pending() { :; }
  NET_OK=1
  log "mysql-label-loop: moi ${MYSQL_LABEL_INTERVAL:-15} giay"
  while :; do
    until_ts=$(tr -cd '0-9' 2>/dev/null < "$STATE/pause-until" || true)
    if (( $(date +%s) >= ${until_ts:-0} )); then
      out=$(mysql_label 2>&1) || true
      if [[ -n $out && $out != "$prev" ]]; then log "$out"; fi
      prev=$out
    fi
    sleep "${MYSQL_LABEL_INTERVAL:-15}"
  done
}

# --- Chay ---------------------------------------------------------------------------------
mkdir -p "$STATE/kube-cache"
if [[ ${1:-} == mysql-label-loop ]]; then mysql_label_loop; exit 0; fi

# Go taint truoc moi dieu kien bo qua (boot grace, pause): VM da chay lai thi node phai nhan pod binh thuong.
oos_reconcile remove || true
w3_oos_reconcile remove || true
# Cung chay truoc boot grace/pause: chi annotate, khong hai, giup cold start va luc Vault restart.
eso_kick || true

uptime_s=$(cut -d. -f1 /proc/uptime)
if (( uptime_s < BOOT_GRACE )); then
  log "host2 moi boot ${uptime_s}s (< ${BOOT_GRACE}s), bo qua lan nay"; exit 0
fi

if [[ -f $STATE/pause-until ]]; then
  until_ts=$(tr -cd '0-9' < "$STATE/pause-until")
  if [[ -n $until_ts ]] && (( now < until_ts )); then
    log "dang tam dung den $(date -d "@$until_ts" '+%H:%M %d/%m'), bo qua"; exit 0
  fi
  rm -f "$STATE/pause-until"; log "het tam dung, kiem tra lai binh thuong"
fi

# Internet truoc: quyet dinh co gui tin ngay duoc khong
if simulated internet; then
  NET_OK=0
  record internet fail "GIA LAP (simulate-fail)"
elif net_detail=$(chk_internet); then
  NET_OK=1
  record internet ok "$net_detail"
else
  NET_OK=0
  record internet fail "$net_detail"
fi

# Co mang ma con tin cu chua gui (vd lan truoc Telegram loi tam thoi) -> gui bu ngay
if [[ $NET_OK == 1 ]]; then flush_pending || log "gui bu pending loi, thu lai lan sau"; fi

if [[ -f $STATE/force-test ]]; then
  rm -f "$STATE/force-test"
  notify "Tin thu: watchdog chay binh thuong ($(date '+%H:%M %d/%m'))"
fi

run_check psi_io chk_psi_io || true
planned=0
if planned_msg=$(planned_stop_active); then planned=1; fi
[[ -z $planned_msg ]] || log "$planned_msg"
(( planned )) || run_check vms chk_vms || true
run_check srv_disk chk_srv_disk || true
run_check disk_health chk_disk_health || true
run_check backup_age chk_backup_age || true
run_check mysql_backup chk_mysql_backup || true

# Moi kiem tra Kubernetes phu thuoc apiserver: API chet thi chi bao 1 tin, cac muc sau giu nguyen trang thai
if (( planned )); then
  :   # trang thai cu cua cac muc trong cum giu nguyen
elif run_check api chk_api; then
  run_check nodes chk_nodes || true
  run_check w3_tunnel chk_w3_tunnel || true
  oos_reconcile apply || true
  w3_oos_reconcile apply || true
  stale_rs_pods || true
  mysql_label || true
  run_check paused chk_paused || true
  run_check prometheus chk_prometheus || true
  run_check grafana_dash chk_grafana_dash || true
  if run_check alertmanager chk_alertmanager; then
    run_check pipeline chk_pipeline || true
  fi
fi

# Tuy chon (giai doan 2): ping healthchecks.io = "host2 con song va co Internet".
# Chi chay khi unit co LoadCredential=hc-ping-url:... (drop-in 10-healthchecks.conf).
if [[ $NET_OK == 1 && $DRY_RUN != 1 && -n ${CREDENTIALS_DIRECTORY:-} && -r $CREDENTIALS_DIRECTORY/hc-ping-url ]]; then
  printf 'url = "%s"\n' "$(tr -d '[:space:]' < "$CREDENTIALS_DIRECTORY/hc-ping-url")" \
    | curl -sS -o /dev/null --max-time 10 --retry 2 -K - 2>/dev/null || log "ping healthchecks loi"
fi

exit 0
