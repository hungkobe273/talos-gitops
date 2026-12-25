#!/usr/bin/env bash
# Tu mo khoa Vault bang khoa Shamir (docs/de-xuat-gcp-vault.md, muc 3). Chay lap trong vault-unseal.service.
# Chi hanh dong khi ca bon dieu kien dung: vault-0 Running nhung chua Ready, seal la shamir, da init, dang sealed.
# Seal con la GCP KMS, hoac dang giua luc chuyen seal (migration = true): khong lam gi. Vi vay cai truoc ngay chuyen duoc.
# Khoa doc tu ~/talos-kvm/vault-init.json (600), chi di qua stdin: khong vao argv, log hay file trong pod.
#   vault-unseal.sh loop    lap moi INTERVAL giay (service)
#   vault-unseal.sh once    mot lan, noi ro ket qua (chay tay)
# Ma thoat cua once: 0 = da mo hoac khong co gi phai lam, 1 = loi
# Tam dung (vi du khi bao tri): touch ~/talos-kvm/.vault-unseal-off      Bat lai: rm file do
# Khong bao gio dung `set -x`.
set -uo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
INIT=${INIT_FILE:-$HOME/talos-kvm/vault-init.json}
OFF=${OFF_FILE:-$HOME/talos-kvm/.vault-unseal-off}
INTERVAL=${INTERVAL:-15}
BACKOFF=${BACKOFF:-300}   # 3 lan lien tiep mo that bai: doi 5 phut, khong thu don dap
KC="kubectl --request-timeout=10s"
say() { echo "$*"; }
vexec() { timeout 30 $KC -n vault exec -i vault-0 -c vault -- "$@"; }

# "<type> <initialized> <sealed> <migration> <t>", hoac "down" khi khong hoi duoc
state() {
  { vexec vault status -format=json </dev/null 2>/dev/null || true; } | python3 -c 'import json,sys
try: d = json.load(sys.stdin)
except ValueError: print("down"); sys.exit()
print(" ".join(str(d.get(k)).lower() for k in ("type", "initialized", "sealed", "migration", "t")))' | tr -d '\r'
}
# JSON cho sys/unseal voi khoa thu $1. Vault chuyen tu KMS: khoa mo chinh la recovery keys cu
key() {
  python3 -c 'import json,sys
d = json.load(open(sys.argv[1])); k = d.get("unseal_keys_b64") or d["recovery_keys_b64"]
print(json.dumps({"key": k[int(sys.argv[2])]}))' "$INIT" "$1"
}

# 0 = xong hoac khong co gi phai lam; 1 = da thu mo ma khong duoc; 2 = chua hoi duoc trang thai
run_once() {
  local pod type init sealed mig t i
  [[ ! -e $OFF ]] || { MSG="tam dung: co file $OFF"; return 0; }
  pod=$($KC -n vault get pod vault-0 -o jsonpath='{.status.phase} {.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) \
    || { MSG="khong doc duoc pod vault-0"; return 2; }
  [[ $pod != "Running True" ]] || { MSG="vault-0 Ready, khong phai lam gi"; return 0; }
  [[ $pod == Running* ]] || { MSG="vault-0 chua Running ($pod)"; return 2; }
  read -r type init sealed mig t <<<"$(state)"
  [[ $type != down ]] || { MSG="vault-0 chua tra loi"; return 2; }
  [[ $type == shamir ]] || { MSG="seal la $type, khong phai shamir: khong lam gi"; return 0; }
  [[ $mig != true ]] || { MSG="dang chuyen seal: phai mo tay voi -migrate, khong lam gi"; return 0; }
  [[ $init == true ]] || { MSG="Vault chua init: khong lam gi"; return 0; }
  [[ $sealed == true ]] || { MSG="Vault da mo"; return 0; }
  [[ $t =~ ^[1-9]$ ]] || { MSG="nguong la: $t"; return 1; }
  # Bo cac khoa nhap do dang (nguoi khac hoac lan truoc), roi nhap du nguong
  echo '{"reset": true}' | vexec vault write sys/unseal - >/dev/null 2>&1
  for ((i = 0; i < t; i++)); do
    # khong in loi goc cua Vault: chi can biet khoa thu may khong duoc nhan
    key "$i" 2>/dev/null | vexec vault write sys/unseal - >/dev/null 2>&1 || { MSG="LOI: khoa thu $((i + 1))/$t khong duoc nhan"; return 1; }
  done
  for ((i = 0; i < 10; i++)); do
    read -r type init sealed mig t <<<"$(state)"
    [[ ${sealed:-} != false ]] || { MSG="da mo khoa Vault"; return 0; }
    sleep 1
  done
  MSG="LOI: nhap du khoa ma Vault van sealed"; return 1
}

[[ -r $INIT ]] || { say "LOI: khong doc duoc $INIT"; exit 1; }
case ${1:-} in
  once) run_once; rc=$?; say "$MSG"; ((rc == 0)) ;;
  loop)
    last=""; fails=0; say "bat dau, moi ${INTERVAL}s"
    while :; do
      run_once; rc=$?
      # chi ghi log khi noi dung doi, de journal khong day
      [[ $MSG == "$last" ]] || say "$MSG"
      last=$MSG
      # loi thoang qua (pod restart giua chung) thi thu lai ngay lan sau; khoa sai that thi gian ra
      if ((rc == 1)); then fails=$((fails + 1)); elif ((rc == 0)); then fails=0; fi
      if ((fails >= 3)); then sleep "$BACKOFF"; last=""; fails=0; else sleep "$INTERVAL"; fi
    done ;;
  *) echo "dung: $0 loop|once" >&2; exit 2 ;;
esac
