# Creates kv/mssql/mssql (sa_password) with a random value, inside vault-0.
# Run on host2: sh platform/vault/run-configure.sh mssql-secrets.sh
# SQL Server needs 3 of 4 character classes: the "Aa1-" prefix adds upper, lower, digit, symbol.
# Does nothing if it already exists (sa password is fixed at first start).
set -eu
if vault kv get kv/mssql/mssql >/dev/null 2>&1; then
  echo "kv/mssql/mssql already exists, unchanged"; exit 0
fi
r() { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
vault kv put kv/mssql/mssql sa_password="Aa1-$(r)" >/dev/null
echo "kv/mssql/mssql created (key: sa_password)"
