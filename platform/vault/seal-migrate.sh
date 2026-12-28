#!/bin/bash
# Moves the REAL Vault from the GCP KMS seal to Shamir keys (docs/de-xuat-gcp-vault.md, section 3). Run on host2, in this order:
#   bash seal-migrate.sh check      read only: backup fresh and in the bundle, keys readable, remembers a hash of kv/
#   (Git: disabled = "true" in the seal block, push, wait for Argo CD)
#   bash seal-migrate.sh migrate    deletes vault-0, gives 2 recovery keys with migrate=true, compares kv/
#   (Git: remove the seal block, push, wait for Argo CD)
#   bash seal-migrate.sh finish     deletes vault-0 again; vault-unseal.service must open it, no key is given here
#   bash seal-migrate.sh rollback   back to KMS after "migrate": first put the seal block back in Git without "disabled"
# Each step refuses to delete the pod unless the synced config and the current seal are the expected ones.
# Keys and the token go over stdin only: never argv, output or a file.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
B=$HOME/talos-kvm; INIT=$B/vault-init.json; WANT=$B/.vault-seal-kv-hash
K="kubectl --request-timeout=15s -n vault"
t0=$(date +%s)
say() { echo "$(date +%T) +$(($(date +%s) - t0))s $*"; }
die() { say "STOP: $*"; exit 1; }
x() { timeout 60 kubectl -n vault exec -i vault-0 -c vault -- "$@"; }
st() { { x vault status -format=json </dev/null 2>/dev/null || true; } | python3 -c 'import json,sys
try: d = json.load(sys.stdin)
except ValueError: print("down"); sys.exit()
print(" ".join(str(d.get(k)).lower() for k in sys.argv[1:]))' "$@" | tr -d '\r'; }
wait_for() {  # "<fields>" "<wanted values>" seconds
  local now="" end=$(($(date +%s) + $3))
  while (($(date +%s) < end)); do now=$(st $1); [[ $now == "$2" ]] && return 0; sleep 2; done
  die "wanted '$1' = '$2', got '$now'"
}
# none | active | disabled: the seal block in the config that Argo CD has synced
conf() { $K get cm vault-config -o json | python3 -c 'import json,re,sys
c = "\n".join(json.load(sys.stdin)["data"].values())
m = re.search(r"^[ \t]*seal \"[^\"]+\" \{.*?^[ \t]*\}", c, re.S | re.M)
print("none" if not m else "disabled" if re.search(r"^\s*disabled\s*=\s*\"true\"", m.group(0), re.M) else "active")' | tr -d '\r'; }
unseal() {  # key number. The answer is dropped, it has no key in it
  python3 -c 'import json,sys
print(json.dumps({"key": json.load(open(sys.argv[1]))["recovery_keys_b64"][int(sys.argv[2])], "migrate": True}))' \
    "$INIT" "$1" | x vault write -format=json sys/unseal - >/dev/null || die "key $(($1 + 1)) was not accepted"
}
# Number of secrets in kv/ and one hash over all of them, same method as seal-migration-drill.sh
FP='
walk() { vault kv list "$1" </dev/null | tail -n +3 | while read -r k; do case $k in */) walk "$1$k" ;; *) echo "$1$k" ;; esac; done; }
walk kv/ | sort > /tmp/fp.paths
rm -f /tmp/fp.err
h=$(while read -r p; do echo "$p"; vault kv get -format=json -field=data "$p" </dev/null || touch /tmp/fp.err; done < /tmp/fp.paths | sha256sum | cut -c1-16)
if [ -e /tmp/fp.err ] || [ ! -s /tmp/fp.paths ]; then echo unreadable; else echo "$(wc -l < /tmp/fp.paths) $h"; fi
rm -f /tmp/fp.paths /tmp/fp.err'
fp() { { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["root_token"])' "$INIT"; echo "$FP"; } \
  | x sh -c 'umask 077; read -r VAULT_TOKEN; export VAULT_TOKEN; sh -s' 2>/dev/null | tr -d '\r'; }
same() {
  local i got=""
  for ((i = 0; i < 15; i++)); do got=$(fp || true); [[ $got == "$(<"$WANT")" ]] && { say "OK   kv/ is unchanged ($got)"; return 0; }; sleep 2; done
  die "kv/ is '$got', before the migration '$(<"$WANT")'"
}
fresh() {  # a vault snapshot and a bundle made after it, both less than 90 minutes old, backup unit successful
  local s b
  s=$(ls -1t "$B"/vault-backups/vault-*.snap | head -1); b=$(ls -1t "$B"/offsite/talos-offsite-*.gpg | head -1)
  [[ -n $(find "$s" -mmin -90) && -n $(find "$B/.backup-last-ok" -mmin -90) && $b -nt $s && ! $B/.backup-last-ok -ot $b ]] \
    || die "no complete backup in the last 90 minutes: sudo systemctl start talos-etcd-backup.service"
  say "OK   backup: $(basename "$s") is in $(basename "$b")"
}
newpod() {  # delete vault-0 and wait until the new container answers
  local old now=""
  old=$($K get pod vault-0 -o jsonpath='{.metadata.uid}')
  say "delete pod vault-0"; $K delete pod vault-0 --wait=false >/dev/null
  for ((i = 0; i < 150; i++)); do
    now=$($K get pod vault-0 -o jsonpath='{.metadata.uid} {.status.phase}' 2>/dev/null || true)
    [[ $now == *" Running" && $now != "$old "* && $(st initialized) == true ]] && { say "new vault-0 answers"; return 0; }
    sleep 2
  done
  die "new vault-0 did not answer in 5+ minutes ($now)"
}
ready() { $K wait --for=condition=Ready pod/vault-0 --timeout=120s --request-timeout=0 >/dev/null || die "vault-0 not Ready"; }
is() { local s c; s=$(st type sealed); c=$(conf); [[ "$s $c" == "$1" ]] || die "expected '<seal> <sealed> <seal block in config>' = '$1', got '$s $c'"; }

case ${1:-} in
  check)
    python3 -c 'import json,sys
d = json.load(open(sys.argv[1])); assert len(d["recovery_keys_b64"]) == 3 and d["recovery_keys_threshold"] == 2' "$INIT" 2>/dev/null \
      || die "vault-init.json does not have 3 recovery keys with threshold 2"
    [[ $(st type sealed) == "gcpckms false" ]] || die "Vault is '$(st type sealed)', expected 'gcpckms false'"
    systemctl is-active -q vault-unseal.service || die "vault-unseal.service is not active"
    [[ ! -e $B/.vault-unseal-off ]] || die "vault-unseal is paused by $B/.vault-unseal-off"
    fresh
    h=$(fp); [[ $h == [0-9]* ]] || die "cannot read kv/"
    echo "$h" > "$WANT"; say "OK   ready to migrate, kv/ now: $h, seal block in config: $(conf)" ;;
  migrate)
    fresh; [[ -s $WANT ]] || die "run check first"
    is "gcpckms false disabled"; same
    newpod; wait_for "sealed migration" "true true" 60
    unseal 0; unseal 1
    wait_for "type sealed migration" "shamir false false" 90; ready
    say "migrated to Shamir"; same ;;
  finish)
    is "shamir false none"; [[ -s $WANT ]] || die "run check first"
    systemctl is-active -q vault-unseal.service || die "vault-unseal.service is not active"
    newpod; wait_for "type sealed" "shamir false" 120; ready
    say "vault-unseal.service opened Vault"; same ;;
  rollback)
    is "shamir false active"; [[ -s $WANT ]] || die "run check first"
    newpod; wait_for "sealed migration" "true true" 60
    unseal 0; unseal 1
    wait_for "type sealed migration" "gcpckms false false" 90; ready
    say "back on the KMS seal"; same ;;
  *) sed -n '2,11p' "$0"; exit 2 ;;
esac
