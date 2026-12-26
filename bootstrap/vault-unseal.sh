#!/usr/bin/env bash
# Opens Vault by itself. Vault is sealed every time its pod starts, so after every reboot.
#
#   bootstrap/vault-unseal.sh install   run as a service of this Linux user, from every start of the machine
#   bootstrap/vault-unseal.sh watch     what that service does
#
# It runs here and not in the cluster, because the unseal key would then lie next to the data it protects.
# It only opens a Vault that exists. Creating one is the job of vault.sh.
set -euo pipefail

cluster=stock-prediction
service=$cluster-vault-unseal
keys=${XDG_CONFIG_HOME:-$HOME/.config}/stock-prediction/vault-$cluster.txt

# A cluster that is just starting may accept a connection and never answer
in_cluster() { timeout 20 kubectl --context "kind-$cluster" --namespace vault "$@"; }
in_vault() { in_cluster exec --stdin vault-0 --container vault -- "$@"; }

is_sealed() {
  local ready
  # Cheaper than asking Vault, which happens only when its pod is not ready
  ready=$(in_cluster get pod vault-0 -o 'jsonpath={.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || return 1
  [ "$ready" != True ] || return 1
  [ "$(in_vault vault read -field=initialized sys/seal-status </dev/null 2>/dev/null)" = true ] || return 1
  [ "$(in_vault vault read -field=sealed sys/seal-status </dev/null 2>/dev/null)" = true ]
}

unseal() {
  # Through stdin, never as an argument, because every user can list those
  sed -n 's/^Unseal Key 1: //p' "$keys" | in_vault vault write sys/unseal key=- >/dev/null
}

watch() {
  echo "watching Vault of the cluster $cluster"
  while true; do
    if is_sealed; then
      if unseal; then
        echo "unsealed"
      else
        echo "could not unseal Vault with the key in $keys" >&2
        sleep 60
      fi
    fi
    sleep 10
  done
}

install_service() {
  local script=$HOME/.local/share/stock-prediction/vault-unseal.sh
  local units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
  mkdir -p "$(dirname "$script")" "$units"
  # A copy, so the service does not depend on where this repository is or which branch it is on
  install -m 700 "$0" "$script"
  cat >"$units/$service.service" <<UNIT
[Unit]
Description=Opens Vault of the cluster $cluster when it is sealed

[Service]
ExecStart=$script watch
Environment=PATH=$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin
Restart=always
RestartSec=30

[Install]
WantedBy=default.target
UNIT
  systemctl --user daemon-reload
  systemctl --user enable --quiet "$service"
  systemctl --user restart "$service"
  # Without this, the service would wait until somebody opens a terminal
  loginctl enable-linger 2>/dev/null || sudo loginctl enable-linger "$USER"
  echo "installed: journalctl --user -u $service shows what it did"
}

case "${1:-}" in
  install) install_service ;;
  watch) watch ;;
  *) echo "usage: $0 install | watch" >&2; exit 2 ;;
esac
