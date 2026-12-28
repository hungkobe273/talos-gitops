#!/bin/bash
# Restore drill for the daily Vault backup (docs/khoi-phuc-tham-hoa.md, section 7.1), Shamir seal, no KMS and no Internet needed.
# Restores a raft snapshot taken after 28/12/2026 09:15 into an empty temporary Vault (namespace vault-restore-drill,
# emptyDir, listens on 127.0.0.1 only), opens it with 2 of the 3 keys and compares kv/ with the real Vault, which is only read.
#   bash ~/talos-gitops/platform/vault/restore-drill.sh [snapshot]     newest snapshot by default, about 1 minute
# A secret changed after the snapshot gives a difference: take a new backup first.
# The temporary Vault holds real secrets: it is deleted at the end, also after a failure (KEEP=1 keeps it; then run
# "... restore-drill.sh cleanup"). Keys and tokens go over stdin only, never argv or output. Functions as in seal-migration-drill.sh.
set -euo pipefail
umask 077
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
ns=vault-restore-drill; pod=drill
INIT=${INIT_FILE:-$HOME/talos-kvm/vault-init.json}
SNAPS=${SNAP_DIR:-$HOME/talos-kvm/vault-backups}
W=${WORK_DIR:-$HOME/talos-kvm/vault-restore-drill}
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
[[ -r $INIT ]] || die "cannot read $INIT"
! kubectl get ns $ns >/dev/null 2>&1 || die "namespace $ns exists: run cleanup first"
snap=${1:-$(ls -1t "$SNAPS"/vault-*.snap | head -1)}
[[ -r $snap ]] || die "cannot read snapshot '$snap'"
want=$(fp real)
[[ $want == [0-9]* ]] || die "cannot read kv/ of the real Vault"
image=$(kubectl -n vault get sts vault -o jsonpath='{.spec.template.spec.containers[0].image}')
say "real Vault: $image, kv/ $want. Snapshot $(basename "$snap")"

fin() {
  local rc=$?
  trap - EXIT
  kubectl -n $ns logs $pod > "$W/vault.log" 2>/dev/null || true
  if ((rc != 0)); then say "FAIL (rc $rc). Vault log: $W/vault.log"; fi
  if [[ ${KEEP:-0} == 1 ]]; then say "KEEP=1: $ns still runs and holds real secrets. Remove it: restore-drill.sh cleanup"
  else cleanup || say "cleanup failed, run it again: restore-drill.sh cleanup"; fi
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
  volumes:
    - {name: data, emptyDir: {sizeLimit: 1Gi}}
    - {name: audit, emptyDir: {sizeLimit: 100Mi}}
    - {name: tmp, emptyDir: {medium: Memory, sizeLimit: 32Mi}}
EOF
kubectl -n $ns wait --for=condition=Ready pod/$pod --timeout=300s >/dev/null

new_shamir /vault/data/r
restore "$W/tmp-init.json" "$snap"
# The running process still expects the throwaway key; only after a restart does it ask for 2 of the 3 real keys
restart; wait_for "initialized sealed t" "true true 2" 60
unseal 0 false
[[ $(st sealed) == true ]] || die "one key was enough to unseal"
unseal 1 false; wait_for "type sealed" "shamir false" 60
check "$(basename "$snap") restored, 2 of 3 keys, no KMS"
say "PASS"
