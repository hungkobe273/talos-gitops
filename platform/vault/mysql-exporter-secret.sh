# Adds key "exporter" (random password) to kv/mysql/mysql inside vault-0, keeping root, repl, app.
# Run on host2: sh platform/vault/run-configure.sh mysql-exporter-secret.sh
# Does nothing if the key already exists.
set -eu
if vault kv get -field=exporter kv/mysql/mysql >/dev/null 2>&1; then
  echo "kv/mysql/mysql already has key exporter, unchanged"; exit 0
fi
r() { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
vault kv patch kv/mysql/mysql exporter="$(r)" >/dev/null
echo "kv/mysql/mysql: key exporter added"
