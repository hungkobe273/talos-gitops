# Creates kv/mysql/mysql (root, repl, app) with random values, inside vault-0.
# Run on host2: sh platform/vault/run-configure.sh mysql-secrets.sh
# Does nothing if the path already exists (the root password is fixed at first init).
set -eu
if vault kv get kv/mysql/mysql >/dev/null 2>&1; then
  echo "kv/mysql/mysql already exists, unchanged"; exit 0
fi
r() { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
vault kv put kv/mysql/mysql root="$(r)" repl="$(r)" app="$(r)" >/dev/null
echo "kv/mysql/mysql created (keys: $(vault kv get -format=json kv/mysql/mysql | grep -o '"[a-z]*": "' | cut -d'"' -f2 | tr '\n' ' '))"
