#!/bin/sh
# Cai vault-unseal.sh va vault-unseal.service tu repo len host2 (chay tren host2, hoi sudo):
#   sh ~/talos-gitops/host2/bin/install-vault-unseal.sh
# Cai truoc ngay chuyen seal duoc: seal con la GCP KMS thi script khong lam gi.
# Go: sudo systemctl disable --now vault-unseal.service; sudo rm /etc/systemd/system/vault-unseal.service; rm ~/bin/vault-unseal.sh
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd); u=vault-unseal.service; f=vault-unseal.sh
bash -n "$repo/bin/$f"
[ "$(stat -c %a "$HOME/talos-kvm/vault-init.json")" = 600 ] || { echo "vault-init.json phai co quyen 600"; exit 1; }
[ ! -f "$HOME/bin/$f" ] || cp -p "$HOME/bin/$f" "$HOME/talos-kvm/$f.bak-$(date +%Y%m%d-%H%M)"
install -m 755 "$repo/bin/$f" "$HOME/bin/.$f.new"
mv "$HOME/bin/.$f.new" "$HOME/bin/$f"
"$HOME/bin/$f" once
sudo install -m 644 "$repo/systemd/$u" "/etc/systemd/system/$u"
sudo systemctl daemon-reload
sudo systemctl enable "$u"
sudo systemctl restart "$u"
sleep 5
systemctl is-active "$u"
journalctl -u "$u" -n 3 --no-pager -o cat
