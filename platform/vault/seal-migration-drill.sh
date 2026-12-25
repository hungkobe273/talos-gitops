#!/bin/bash
# Drill for docs/de-xuat-gcp-vault.md, section 3: migrate Vault from the GCP KMS seal to Shamir keys.
# Works on a COPY: the newest raft snapshot is restored into a temporary Vault (namespace vault-seal-drill, emptyDir,
# listens on 127.0.0.1 only). The real Vault is only read (its seal config and a hash of kv/), never changed.
#   1  restore the snapshot, unsealed by KMS          4  drop the KMS block, unseal with the same keys
#   2  restart with the KMS seal disabled             5  snapshot of the Shamir Vault restored into an empty one, no KMS
#   3  unseal -migrate with 2 recovery keys           6  (information) can a pre-migration snapshot be opened without KMS?
# After every step the content of kv/ is compared with the real Vault. PASS = steps 1-5 all match.
# Run on host2: bash ~/talos-gitops/platform/vault/seal-migration-drill.sh      about 3-5 minutes
# The temporary Vault holds real secrets: it is deleted at the end, also after a failure (KEEP=1 keeps it; then run
# "... seal-migration-drill.sh cleanup"). Keys and tokens go over stdin only, never argv, output or a file in the pod.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
ns=vault-seal-drill; pod=drill
INIT=${INIT_FILE:-$HOME/talos-kvm/vault-init.json}
SNAPS=${SNAP_DIR:-$HOME/talos-kvm/vault-backups}
W=${WORK_DIR:-$HOME/talos-kvm/vault-seal-drill}
t0=$(date +%s)
say() { echo "$(date +%T) +$(($(date +%s) - t0))s $*"; }
die() { say "STOP: $*"; exit 1; }
cleanup() {
  kubectl delete ns $ns --ignore-not-found --wait=true --timeout=180s
  if [[ -d $W ]]; then find "$W" -maxdepth 1 -type f \( -name '*.snap' -o -name '*.json' \) -exec shred -u {} +; fi
}
if [[ ${1:-} == cleanup ]]; then cleanup; exit 0; fi

x() { kubectl -n $ns exec -i $pod -- "$@"; }                    # in the temporary Vault, stdin passed on
field() { python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."): d = d[int(k)] if k.isdigit() else d[k]
print(d)' "$1" "$2" | tr -d '\r'; }
status() { x vault status -format=json </dev/null 2>/dev/null || true; }   # exit code 2 = sealed
st() { status | python3 -c 'import json,sys
try: d = json.load(sys.stdin)
except ValueError: print("down"); sys.exit()
print(" ".join(str(d.get(k)).lower() for k in sys.argv[1:]))' "$@" | tr -d '\r'; }
wait_for() {  # "<fields>" "<wanted values>" seconds
  local i now
  for ((i = 0; i < $3; i += 2)); do now=$(st $1); [[ $now == "$2" ]] && return 0; sleep 2; done
  die "wanted '$1' = '$2', got '$now'"
}
conf() {  # data directory, seal block ("" = Shamir)
  x sh -c 'mkdir -p "$1"; cat > /tmp/config.hcl' sh "$1" <<EOF
ui            = false
disable_mlock = true
api_addr      = "http://127.0.0.1:8200"
cluster_addr  = "http://127.0.0.1:8201"
listener "tcp" {
  tls_disable     = 1
  address         = "127.0.0.1:8200"
  cluster_address = "127.0.0.1:8201"
}
storage "raft" {
  path    = "$1"
  node_id = "drill-0"
}
$2
EOF
}
restart() {  # the container loops: it starts vault whenever /tmp/run exists
  x sh -c 'rm -f /tmp/run; pkill -x vault; i=0; while pidof vault >/dev/null && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
    ! pidof vault >/dev/null && touch /tmp/run' </dev/null || die "vault did not stop"
}
unseal() {  # key number, true|false = migrate. Key as JSON on stdin, the answer has no key in it
  python3 -c 'import json,sys
print(json.dumps({"key": json.load(open(sys.argv[1]))["recovery_keys_b64"][int(sys.argv[2])], "migrate": sys.argv[3] == "true"}))' \
    "$INIT" "$1" "$2" | x vault write -format=json sys/unseal - >/dev/null
}
# Number of secrets in kv/ and one hash over all of them (paths and values); values never touch a file. $1 = real|drill
FP='
walk() { vault kv list "$1" </dev/null | tail -n +3 | while read -r k; do case $k in */) walk "$1$k" ;; *) echo "$1$k" ;; esac; done; }
walk kv/ | sort > /tmp/fp.paths
rm -f /tmp/fp.err
h=$(while read -r p; do echo "$p"; vault kv get -format=json -field=data "$p" </dev/null || touch /tmp/fp.err; done < /tmp/fp.paths | sha256sum | cut -c1-16)
if [ -e /tmp/fp.err ] || [ ! -s /tmp/fp.paths ]; then echo unreadable; else echo "$(wc -l < /tmp/fp.paths) $h"; fi
rm -f /tmp/fp.paths /tmp/fp.err'
fp() {
  local target
  if [[ $1 == real ]]; then target="-n vault exec -i vault-0 -c vault"; else target="-n $ns exec -i $pod"; fi
  { field "$INIT" root_token; echo "$FP"; } | kubectl $target -- sh -c 'umask 077; read -r VAULT_TOKEN; export VAULT_TOKEN; sh -s' 2>/dev/null | tr -d '\r'
}
check() {  # step name: same content as the real Vault?
  local i got=""
  for ((i = 0; i < 20; i++)); do got=$(fp drill || true); [[ $got == "$want" ]] && { say "OK   $1: kv/ matches ($got)"; return 0; }; sleep 2; done
  die "$1: kv/ is '$got', real Vault '$want'"
}
new_shamir() {  # data directory: empty Vault with its own throwaway key, unsealed
  conf "$1" ""; restart; wait_for "initialized sealed" "false true" 60
  x vault operator init -key-shares=1 -key-threshold=1 -format=json </dev/null > "$W/tmp-init.json"
  python3 -c 'import json,sys; print(json.dumps({"key": json.load(open(sys.argv[1]))["unseal_keys_b64"][0]}))' "$W/tmp-init.json" \
    | x vault write -format=json sys/unseal - >/dev/null
  wait_for "type sealed" "shamir false" 60
}
restore() {  # init file of the temporary Vault, snapshot
  local i
  for ((i = 0; i < 15; i++)); do   # right after init/unseal the node may not be active yet
    { field "$1" root_token; cat "$2"; } | x sh -c 'umask 077; read -r VAULT_TOKEN; export VAULT_TOKEN; cat > /tmp/r.snap
      vault operator raft snapshot restore -force /tmp/r.snap; rc=$?; rm -f /tmp/r.snap; exit $rc' > "$W/restore.out" 2>&1 && return 0
    sleep 2
  done
  tail -5 "$W/restore.out"; die "restore of $(basename "$2") failed"
}

mkdir -p "$W"
for f in "$INIT"; do [[ -r $f ]] || die "cannot read $f"; done
! kubectl get ns $ns >/dev/null 2>&1 || die "namespace $ns exists: run cleanup first"
snap=$(ls -1t "$SNAPS"/vault-*.snap | head -1)
[[ $(field "$INIT" recovery_keys_threshold) == 2 ]] || die "this drill expects a recovery threshold of 2"
# The seal block exactly as the real Vault uses it
seal=$(kubectl -n vault get cm vault-config -o json | python3 -c 'import json,re,sys
c = "\n".join(json.load(sys.stdin)["data"].values())
print(re.search(r"^[ \t]*seal \"[^\"]+\" \{.*?^[ \t]*\}", c, re.S | re.M).group(0))' | tr -d '\r')
[[ $seal == *seal* && $seal != *disabled* ]] || die "no active seal block in the config of the real Vault"
kind=$(sed -n 's/.*seal "\([^"]*\)".*/\1/p' <<<"$seal")
off=$(awk '{print} /seal "/{print "  disabled = \"true\""}' <<<"$seal")
want=$(fp real)
[[ $want == [0-9]* ]] || die "cannot read kv/ of the real Vault"
image=$(kubectl -n vault get sts vault -o jsonpath='{.spec.template.spec.containers[0].image}')
say "real Vault: $image, seal $kind, kv/ $want. Snapshot $(basename "$snap")"

fin() {
  local rc=$?
  trap - EXIT
  kubectl -n $ns logs $pod > "$W/vault.log" 2>/dev/null || true
  if ((rc != 0)); then say "FAIL (rc $rc). Vault log: $W/vault.log"; fi
  if [[ ${KEEP:-0} == 1 ]]; then say "KEEP=1: $ns still runs and holds real secrets. Remove it: seal-migration-drill.sh cleanup"
  else cleanup || say "cleanup failed, run it again: seal-migration-drill.sh cleanup"; fi
  exit $rc
}
trap fin EXIT
trap 'exit 130' INT TERM HUP
kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $ns
  labels: {pod-security.kubernetes.io/enforce: restricted}
EOF
kubectl -n vault get secret vault-kms -o json | python3 -c 'import json,sys
s = json.load(sys.stdin)
print(json.dumps({"apiVersion": "v1", "kind": "Secret", "type": s["type"], "data": s["data"], "metadata": {"name": "vault-kms", "namespace": sys.argv[1]}}))' $ns \
  | kubectl apply -f - >/dev/null
kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $pod
  namespace: $ns
spec:
  automountServiceAccountToken: false
  enableServiceLinks: false
  restartPolicy: Never
  terminationGracePeriodSeconds: 5
  securityContext:
    runAsNonRoot: true
    runAsUser: 100
    runAsGroup: 1000
    fsGroup: 1000
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: vault
      image: $image
      command: [sh, -c, 'while :; do if [ -f /tmp/run ]; then vault server -config=/tmp/config.hcl; echo "--- vault stopped"; fi; sleep 1; done']
      env:
        - {name: VAULT_ADDR, value: "http://127.0.0.1:8200"}
        - {name: HOME, value: /tmp}
      resources:
        requests: {cpu: 50m, memory: 256Mi}
        limits: {memory: 512Mi}
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities: {drop: [ALL]}
      volumeMounts:
        - {name: data, mountPath: /vault/data}
        - {name: audit, mountPath: /vault/audit}
        - {name: tmp, mountPath: /tmp}
        - {name: kms, mountPath: /vault/userconfig/vault-kms, readOnly: true}
  volumes:
    - {name: data, emptyDir: {sizeLimit: 1Gi}}
    - {name: audit, emptyDir: {sizeLimit: 100Mi}}
    - {name: tmp, emptyDir: {medium: Memory, sizeLimit: 32Mi}}
    - {name: kms, secret: {secretName: vault-kms}}
EOF
kubectl -n $ns wait --for=condition=Ready pod/$pod --timeout=300s >/dev/null

# 1. Copy of the real Vault, still on the KMS seal
conf /vault/data/a "$seal"; restart; wait_for "initialized" "false" 60
x vault operator init -recovery-shares=1 -recovery-threshold=1 -format=json </dev/null > "$W/tmp-init.json"
wait_for "sealed" "false" 60
restore "$W/tmp-init.json" "$snap"
wait_for "type sealed" "$kind false" 90
check "1 copy restored, seal $kind"

# 2 + 3. Migration
m0=$(date +%s)
conf /vault/data/a "$off"; restart; wait_for "initialized sealed" "true true" 60
say "2 restarted with the $kind seal disabled: type, migration, threshold, shares = $(st type migration t n)"
unseal 0 true; say "  one key given: sealed, progress = $(st sealed progress)"
unseal 1 true; wait_for "type sealed" "shamir false" 90
say "3 migrated in $(($(date +%s) - m0))s: type, threshold, shares = $(st type t n)"
check "3 after the migration"

# 4. KMS block gone: a plain Shamir Vault, no KMS involved
conf /vault/data/a ""; restart; wait_for "initialized sealed" "true true" 60
unseal 0 false
[[ $(st sealed) == true ]] || die "one key was enough to unseal"
unseal 1 false; wait_for "type sealed" "shamir false" 60
check "4 restarted without the KMS block, 2 keys"

# 5. Backup taken after the migration, into an empty Vault
field "$INIT" root_token | x sh -c 'umask 077; read -r VAULT_TOKEN; export VAULT_TOKEN
  vault operator raft snapshot save /tmp/s.snap >/dev/null && cat /tmp/s.snap; rm -f /tmp/s.snap' > "$W/after.snap"
[[ $(head -c 2 "$W/after.snap" | od -An -tx1 | tr -d ' ') == 1f8b ]] || die "snapshot after the migration is not valid"
new_shamir /vault/data/b
restore "$W/tmp-init.json" "$W/after.snap"
# The running process still expects the throwaway key (1 share); only after a restart does it ask for the restored 2 of 3
restart; wait_for "initialized sealed t" "true true 2" 60
unseal 0 false; unseal 1 false; wait_for "type sealed" "shamir false" 60
check "5 snapshot after the migration, restored without KMS"

# Did a key reach a log? Patterns over stdin
keys() { python3 -c 'import json,sys
d = json.load(open(sys.argv[1])); print("\n".join(d["recovery_keys_b64"] + d["recovery_keys_hex"] + [d["root_token"]]))' "$INIT" | tr -d '\r'; }
n=$(keys | x sh -c 'cat /vault/audit/* 2>/dev/null > /tmp/a; if [ -s /tmp/a ]; then grep -c -F -f - /tmp/a; else echo empty; fi; rm -f /tmp/a' | tr -d '\r' || true)
kubectl -n $ns logs $pod > "$W/vault.log"
l=$(grep -c -F -f <(keys) "$W/vault.log" || true)
[[ $n == 0 && $l == 0 ]] || die "key search failed, or a key or token appears: audit log (${n:-no answer}), server log ($l)"
say "OK   no key or token in the server log or audit log"
say "PASS: migration to Shamir works, and a backup taken after it opens without KMS"

# 6. Information only: what is a pre-migration snapshot worth once KMS is gone?
six() {
  new_shamir /vault/data/c
  restore "$W/tmp-init.json" "$snap"; restart; sleep 5
  unseal 0 false; unseal 1 false; sleep 5
  [[ $(st sealed) == false && $(fp drill) == "$want" ]]
}
if (trap - EXIT; six) >"$W/six.out" 2>&1; then say "6 a pre-migration snapshot DID open without KMS"
elif kubectl -n $ns logs $pod 2>/dev/null | grep -q "cannot seal migrate from"; then
  say "6 as expected, a pre-migration snapshot does not open without KMS: old backups end with the KMS key"
else say "6 not proven: the pre-migration snapshot did not open, but not for the expected reason. See $W/six.out"; fi
