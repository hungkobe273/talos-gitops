#!/usr/bin/env bash
# talos-cluster-autostop.sh - tat cum dung gio moi ngay lam viec (16/12: them anh Thang dung cum, can gio co dinh).
#   notice : 16:35 (talos-cluster-autostop-notice.timer) bao truoc 15 phut qua Telegram va wall
#   stop   : 16:50 (talos-cluster-autostop.timer) chay talos-cluster-stop.sh --no-poweroff, bao ket qua
# 16:50 sau backup 16:45: stop script thay backup < 30 phut thi khong chay lai, backup dang chay thi cho no xong.
# 24/12: tat cum xong thi tat luon host2 sau 10 phut (huy: ssh kvm-host2 'sudo shutdown -c'). 5 phut cuoi systemd tao
# /run/nologin, khong SSH vao duoc nua, nen chi huy duoc trong 5 phut dau (25/12: truoc hen +5 = khong huy duoc).
# Giu host2 chay khi: tat cum
# loi, con VM nao dang bat (vd sql1-3), hoac hom nay co file ~/talos-kvm/.keep-host2. Sang hom sau bat host2 bang tay.
# Hoan trong ngay:  touch ~/talos-kvm/.skip-autostop   (chi co hieu luc ngay tao file; tat tay sau thi dung stop script)
# Cum da tat san (cp1, w1, w2 shut off): bo qua, khong bao.
set -uo pipefail
MODE=${1:?usage: talos-cluster-autostop.sh notice|stop}
SKIP="$HOME/talos-kvm/.skip-autostop"
HOST=$(hostname -s)
V="virsh -c qemu:///system"
say() { echo "$(date +%T) $*"; }

tg_send() {  # token qua stdin cho curl (-K -), khong len dong lenh
  local token resp
  [[ -n ${CREDENTIALS_DIRECTORY:-} && -r $CREDENTIALS_DIRECTORY/telegram-bot-token && -n ${TG_CHAT_ID:-} ]] \
    || { say "khong gui Telegram (thieu credential hoac TG_CHAT_ID): $1"; return 1; }
  token=$(tr -d '[:space:]' < "$CREDENTIALS_DIRECTORY/telegram-bot-token")
  resp=$(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$token" \
    | curl -sS --max-time 15 -K - --data-urlencode "chat_id=$TG_CHAT_ID" --data-urlencode "text=[autostop $HOST] $1" 2>/dev/null) || return 1
  [[ $resp == *'"ok":true'* ]] || { say "Telegram loi"; return 1; }
}
tell() { say "$1"; tg_send "$1" || true; }

running=0
for vm in cp1 w1 w2; do [[ $($V domstate "$vm" 2>/dev/null) == running ]] && running=1; done
(( running )) || { say "cum da tat san, bo qua ($MODE)"; exit 0; }

today() { [[ -f $1 && $(date -r "$1" +%F) == $(date +%F) ]]; }   # file tao hom nay
KEEP_HOST="$HOME/talos-kvm/.keep-host2"
skipped=0
today "$SKIP" && skipped=1

poweroff_host() {  # in mot dong ket qua; chi hen tat khi chac chan khong con VM nao dang bat
  local active
  if today "$KEEP_HOST"; then echo "Giu host2 chay (co file .keep-host2)."; return; fi
  active=$($V list --name 2>/dev/null) || { echo "KHONG tat host2: khong doc duoc danh sach VM."; return; }
  active=$(grep -v '^$' <<<"$active" | tr '\n' ' ')
  [[ -z $active ]] || { echo "KHONG tat host2: VM con chay: $active"; return; }
  if sudo -n shutdown -h +10 "talos-cluster-autostop: tat host2" >/dev/null 2>&1; then
    echo "host2 tu tat luc $(date -d '+10 min' +%H:%M). Huy truoc $(date -d '+5 min' +%H:%M) (sau do khong SSH vao duoc): ssh kvm-host2 'sudo shutdown -c'"
  else echo "LOI: khong hen tat duoc host2, tat tay."; fi
}

case $MODE in
  notice)
    if (( skipped )); then tell "Hom nay HOAN tu tat cum 16:50 (co file .skip-autostop)"; exit 0; fi
    msg="Cum talos-kvm se tu tat luc 16:50 (backup 16:45 truoc). Sau do host2 cung tat. Luu viec dang lam. Hoan hom nay: ssh kvm-host2 'touch ~/talos-kvm/.skip-autostop'. Chi giu host2: touch ~/talos-kvm/.keep-host2"
    tell "$msg"
    wall "$msg" 2>/dev/null || true
    ;;
  stop)
    if (( skipped )); then tell "Bo qua tu tat cum 16:50 (co file .skip-autostop). Nho tat tay: ~/bin/talos-cluster-stop.sh --no-poweroff"; exit 0; fi
    wall "talos-cluster-autostop: dang tat cum talos-kvm" 2>/dev/null || true
    out=$("$HOME/bin/talos-cluster-stop.sh" --no-poweroff 2>&1); rc=$?
    printf '%s\n' "$out"
    tail_txt=$(grep -E 'LOI|CANH BAO|backup|w3|tat cp1' <<<"$out" | tail -6)
    if (( rc == 0 )); then tell "Da tat cum 16:50 (rc=0). $(poweroff_host)"$'\n'"$tail_txt"
    else tell "LOI tu tat cum (rc=$rc), cum co the van chay. Xem: journalctl -u talos-cluster-autostop --since today"$'\n'"$tail_txt"; exit "$rc"; fi
    ;;
  *) say "MODE la: $MODE"; exit 2 ;;
esac
