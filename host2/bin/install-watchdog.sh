#!/bin/sh
# Cai talos-watchdog.sh, talos-cluster-stop.sh, talos-cluster-resume.sh (dung chung dau planned-stop, 24/12),
# talos-cluster-autostop.sh, mysql-lab-backup.sh (ghi ket qua cho muc mysql_backup) va unit
# talos-watchdog-mysql.service tu repo len host2 (chay tren host2, hoi sudo):
#   sh ~/talos-gitops/host2/bin/install-watchdog.sh
# Chat id khong nam trong repo public: lay tu talos-watchdog.service dang cai. Khong dung toi unit/timer 3 phut.
# Go: sudo systemctl disable --now talos-watchdog-mysql.service; cp -p ban .bak trong ~/talos-kvm ve ~/bin
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd); u=talos-watchdog-mysql.service
files="talos-watchdog.sh talos-cluster-stop.sh talos-cluster-resume.sh talos-cluster-autostop.sh mysql-lab-backup.sh"
for f in $files; do bash -n "$repo/bin/$f"; done
chat=$(sed -n 's/^Environment=TG_CHAT_ID=//p' /etc/systemd/system/talos-watchdog.service)
case $chat in ''|*[!0-9-]*) echo "khong doc duoc TG_CHAT_ID tu talos-watchdog.service"; exit 1 ;; esac
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sed "s/^Environment=TG_CHAT_ID=.*/Environment=TG_CHAT_ID=$chat/" "$repo/systemd/$u" > "$tmp/$u"
for f in $files; do
  if cmp -s "$repo/bin/$f" "$HOME/bin/$f"; then echo "$f: khong doi"; continue; fi
  [ ! -f "$HOME/bin/$f" ] || cp -p "$HOME/bin/$f" "$HOME/talos-kvm/$f.bak-$(date +%Y%m%d-%H%M)"
  # ghi file moi roi doi ten: ban dang chay (bash doc dan) khong bi sua giua chung
  install -m 755 "$repo/bin/$f" "$HOME/bin/.$f.new"
  mv "$HOME/bin/.$f.new" "$HOME/bin/$f"
  echo "$f: da cai"
done
sudo install -m 644 "$tmp/$u" "/etc/systemd/system/$u"
sudo systemctl daemon-reload
sudo systemctl enable "$u"
sudo systemctl restart "$u"
sleep 3
systemctl is-active "$u"
journalctl -u "$u" -n 3 --no-pager -o cat
