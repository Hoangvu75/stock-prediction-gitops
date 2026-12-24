#!/usr/bin/env bash
# Opens Vault, which is sealed every time its pod starts. Safe to run again.
#
# On a new cluster it initialises Vault first. The unseal key and the root token stay on this machine,
# in the file below. Whoever has the file can read every secret; without it, all of them are lost.
set -euo pipefail
cd "$(dirname "$0")/.."

cluster=stock-prediction
config=${XDG_CONFIG_HOME:-$HOME/.config}/stock-prediction
keys=$config/vault-$cluster.txt

kubectl() { command kubectl --context "kind-$cluster" --namespace vault "$@"; }
# Secrets go in through stdin, never as an argument, because every user can list those
in_vault() { kubectl exec --stdin vault-0 --container vault -- "$@"; }
seal_status() { in_vault vault read -field="$1" sys/seal-status </dev/null; }
from_keys() { sed -n "s/^$1: //p" "$keys"; }

kubectl wait pod/vault-0 --for create --timeout 10m >/dev/null
kubectl wait pod/vault-0 --for 'jsonpath={.status.phase}=Running' --timeout 5m >/dev/null
for _ in {1..30}; do
  initialized=$(seal_status initialized 2>/dev/null) && break
  sleep 2
done
[ -n "$initialized" ] || { echo "Vault does not answer: kubectl -n vault logs vault-0" >&2; exit 1; }

if [ "$initialized" = false ]; then
  mkdir -p "$(dirname "$keys")"
  # From an earlier cluster, whose Vault is gone. Moved, in case it is not.
  [ ! -e "$keys" ] || mv "$keys" "$keys.$(date +%Y%m%d-%H%M%S)"
  # One key instead of several that different people would hold
  (umask 077 && in_vault vault operator init -key-shares=1 -key-threshold=1 </dev/null >"$keys")
  echo "initialised; the unseal key and the root token are in $keys"
fi
[ -s "$keys" ] || { echo "missing: $keys, which holds the unseal key of this Vault" >&2; exit 1; }

if [ "$(seal_status sealed)" = true ]; then
  from_keys "Unseal Key 1" | in_vault vault write sys/unseal key=- >/dev/null
fi
kubectl wait pod/vault-0 --for condition=Ready --timeout 2m >/dev/null
echo "unsealed"

from_keys "Initial Root Token" | in_vault sh -euc "$(<bootstrap/vault-configure.sh)"
echo "configured"

# Secrets for a new cluster: vault/<namespace>/<name>.json becomes secret/<namespace>/<name>. One that
# is in Vault already stays, because it may be newer than the file.
for file in "$config"/vault/*/*.json; do
  [ -e "$file" ] || continue
  path=${file#"$config/vault/"}
  # shellcheck disable=SC2016 # expanded inside the pod
  { from_keys "Initial Root Token"; cat "$file"; } | in_vault sh -euc '
    read -r VAULT_TOKEN
    export VAULT_TOKEN
    if vault kv metadata get "secret/$0" >/dev/null 2>&1 </dev/null; then
      echo "kept: secret/$0"
    else
      vault kv put -cas=0 "secret/$0" - >/dev/null
      echo "written: secret/$0"
    fi' "${path%.json}"
done
