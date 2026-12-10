#!/usr/bin/env bash
# Upload the newest encrypted off-host bundle to Backblaze B2 (native API).
# Runs as an ExecStart of talos-etcd-backup.service (drop-in 20-offsite.conf).
# Credentials come from systemd LoadCredential (b2-key-id, b2-app-key); they are never printed.
#
# 10/12/2026: retries. B2 answered 503 at 10:31, curl -f gave an empty body and python3 died with a
# JSON traceback, so the unit failed and talos-cluster-stop.sh refused to stop the cluster (the retry
# at 10:45 worked). B2 docs: on 5xx/408/429 or a network error, get a NEW upload URL and try again with
# backoff. Now: up to 5 attempts (wait 10, 20, 40, 60 s), each one authorize + get_upload_url + upload;
# every failure prints the step and the HTTP code (000 = network/timeout); 4xx other than 408/429 is
# a real error (key, bucket) and stops at once.
set -euo pipefail
C=${CREDENTIALS_DIRECTORY:?run via talos-etcd-backup.service}
F=$(ls -1t "$HOME"/talos-kvm/offsite/talos-offsite-*.tar.gz.gpg | head -n1)
SHA=$(sha1sum "$F" | cut -d' ' -f1)
BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT

# call <step> <curl args...>: response body in $BODY, returns 0 on 2xx, 1 if worth retrying, 2 if not.
call() {
  local step=$1; shift
  local code
  code=$(curl -sS -o "$BODY" -w '%{http_code}' "$@" 2>/dev/null) || code=${code:-000}
  case $code in
    2??) return 0 ;;
    000|408|429|5??) echo "WARN: B2 $step HTTP $code, retry"; return 1 ;;
    *) echo "ERROR: B2 $step HTTP $code $(head -c 200 "$BODY" | tr -d '\n')"; return 2 ;;
  esac
}
json() { python3 -c "import sys,json;d=json.load(open(sys.argv[1]));print($1)" "$BODY"; }

attempt() {
  call authorize --max-time 30 -u "$(cat "$C/b2-key-id"):$(cat "$C/b2-app-key")" \
    https://api.backblazeb2.com/b2api/v3/b2_authorize_account || return
  local api tok bid uurl utok
  read -r api tok bid < <(json 'd["apiInfo"]["storageApi"]["apiUrl"],d["authorizationToken"],d["apiInfo"]["storageApi"]["bucketId"]')
  call get_upload_url --max-time 30 -H @<(printf 'Authorization: %s' "$tok") \
    -d "{\"bucketId\":\"$bid\"}" "$api/b2api/v3/b2_get_upload_url" || return
  read -r uurl utok < <(json 'd["uploadUrl"],d["authorizationToken"]')
  call upload --max-time 600 -H @<(printf 'Authorization: %s' "$utok") \
    -H "X-Bz-File-Name: bundles/$(basename "$F")" -H "Content-Type: application/octet-stream" \
    -H "X-Bz-Content-Sha1: $SHA" --data-binary "@$F" "$uurl" || return
  json '"B2 uploaded",d["fileName"],d["contentLength"],"bytes"'
}

n=1
for wait in 10 20 40 60 0; do
  rc=0; attempt || rc=$?
  [ $rc -eq 0 ] && { [ $n -gt 1 ] && echo "WARN: B2 ok after $n attempts"; exit 0; }
  [ $rc -eq 2 ] && exit 1
  [ $wait -eq 0 ] && break
  sleep $wait; n=$((n + 1))
done
echo "ERROR: B2 upload failed after $n attempts"; exit 1
