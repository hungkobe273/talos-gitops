# Creates kv/redis/redis (password) with a random value, inside vault-0.
# Run on host2: sh platform/vault/run-configure.sh redis-secrets.sh
# Used by platform/redis (Sentinel) and platform/redis-cluster. Does nothing if it already exists.
set -eu
if vault kv get kv/redis/redis >/dev/null 2>&1; then
  echo "kv/redis/redis already exists, unchanged"; exit 0
fi
# Hex only on purpose: the value is written unquoted into redis.conf/sentinel.conf and used in sed.
r() { head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
vault kv put kv/redis/redis password="$(r)" >/dev/null
echo "kv/redis/redis created (key: password)"
