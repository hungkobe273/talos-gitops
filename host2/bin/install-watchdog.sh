#!/bin/sh
# Cai talos-watchdog.sh va unit talos-watchdog-mysql.service tu repo len host2 (chay tren host2, hoi sudo):
#   sh ~/talos-gitops/host2/bin/install-watchdog.sh
# Chat id khong nam trong repo public: lay tu talos-watchdog.service dang cai. Khong dung toi unit/timer 3 phut.
# Go: sudo systemctl disable --now talos-watchdog-mysql.service; cp -p ban .bak ve ~/bin/talos-watchdog.sh
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd); u=talos-watchdog-mysql.service
bash -n "$repo/bin/talos-watchdog.sh"
chat=$(sed -n 's/^Environment=TG_CHAT_ID=//p' /etc/systemd/system/talos-watchdog.service)
case $chat in ''|*[!0-9-]*) echo "khong doc duoc TG_CHAT_ID tu talos-watchdog.service"; exit 1 ;; esac
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sed "s/^Environment=TG_CHAT_ID=.*/Environment=TG_CHAT_ID=$chat/" "$repo/systemd/$u" > "$tmp/$u"
if ! cmp -s "$repo/bin/talos-watchdog.sh" "$HOME/bin/talos-watchdog.sh"; then
  cp -p "$HOME/bin/talos-watchdog.sh" "$HOME/talos-kvm/talos-watchdog.sh.bak-$(date +%Y%m%d-%H%M)"
  # ghi file moi roi doi ten: ban dang chay (bash doc dan) khong bi sua giua chung
  install -m 755 "$repo/bin/talos-watchdog.sh" "$HOME/bin/.talos-watchdog.sh.new"
  mv "$HOME/bin/.talos-watchdog.sh.new" "$HOME/bin/talos-watchdog.sh"
fi
sudo install -m 644 "$tmp/$u" "/etc/systemd/system/$u"
sudo systemctl daemon-reload
sudo systemctl enable "$u"
sudo systemctl restart "$u"
sleep 3
systemctl is-active "$u"
journalctl -u "$u" -n 3 --no-pager -o cat
