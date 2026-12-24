#!/bin/sh
# Runs inside the Vault pod, started by vault.sh, with the root token on stdin.
set -eu
read -r VAULT_TOKEN
export VAULT_TOKEN

# Every request, with its secrets hashed, in the log of the pod
vault audit list 2>/dev/null | grep -q '^stdout/' ||
  vault audit enable -path=stdout file file_path=stdout >/dev/null

vault read sys/mounts/secret >/dev/null 2>&1 ||
  vault secrets enable -path=secret -version=2 kv >/dev/null

vault read sys/auth/kubernetes >/dev/null 2>&1 || vault auth enable kubernetes >/dev/null
vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc >/dev/null

# One policy for all applications: a namespace reads secret/<namespace>/*, and nothing else
accessor=$(vault read -field=accessor sys/auth/kubernetes)
vault policy write namespace - >/dev/null <<EOF
path "secret/data/{{identity.entity.aliases.$accessor.metadata.service_account_namespace}}/*" {
  capabilities = ["read"]
}
EOF
vault write auth/kubernetes/role/namespace \
  bound_service_account_names=vault bound_service_account_namespaces='*' audience=vault \
  token_policies=namespace token_ttl=1h >/dev/null
