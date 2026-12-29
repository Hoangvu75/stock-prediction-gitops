#!/usr/bin/env bash
# Creates the cluster and hands it over to Argo CD. Safe to run again: it starts a cluster that is
# stopped and opens Vault.
#
# Only what Argo CD itself needs is installed here: a network, and Argo CD. It is rendered from the
# same files that Argo CD syncs afterwards, so every version is written down once.
set -euo pipefail
cd "$(dirname "$0")/.."

cluster=stock-prediction
for tool in docker kind kubectl helm; do
  command -v "$tool" >/dev/null || { echo "missing: $tool (see README.md)" >&2; exit 1; }
done

# Always this cluster, whatever the current context is
kubectl() { command kubectl --context "kind-$cluster" "$@"; }

apply() {
  # The server side keeps no copy of large manifests in an annotation, which has a size limit
  kubectl apply --server-side --force-conflicts "$@" >/dev/null
}

install_chart() {
  local name=$1 namespace=$2
  helm dependency build "platform/$name" >/dev/null
  # Rendered, not installed: a Helm release would be a second owner next to Argo CD
  helm template "$name" "platform/$name" --namespace "$namespace" --include-crds \
    --kube-version "$(kubectl get nodes -o 'jsonpath={.items[0].status.nodeInfo.kubeletVersion}')" |
    apply -f -
}

step() { printf '\n==> %s\n' "$*"; }

step "Cluster"
if grep -qx "$cluster" <<<"$(kind get clusters 2>/dev/null)"; then
  echo "exists already"
  docker start "$cluster-control-plane" >/dev/null
  # Without an answer from the API server, the next step would take the cluster for a new one
  for _ in {1..60}; do
    kubectl get --raw /readyz >/dev/null 2>&1 && break
    sleep 2
  done
  kubectl get --raw /readyz >/dev/null
else
  kind create cluster --config bootstrap/kind.yaml
fi

if kubectl get application root --namespace argocd >/dev/null 2>&1; then
  echo "Argo CD manages this cluster already: change it through Git"
else
  step "Gateway API definitions"
  apply -k platform/gateway-api

  step "Cilium: without a network no other pod can start"
  install_chart cilium kube-system
  kubectl rollout status daemonset/cilium --namespace kube-system --timeout 10m
  kubectl wait node --all --for condition=Ready --timeout 5m

  step "Argo CD"
  kubectl create namespace argocd --dry-run=client -o yaml | apply -f -
  # Its custom resources have to be known before anything can use them
  install_chart argocd argocd
  kubectl wait crd/applications.argoproj.io --for condition=Established --timeout 1m
  kubectl rollout status deployment/argocd-server deployment/argocd-repo-server \
    --namespace argocd --timeout 10m

  step "Hand over to Argo CD"
  apply -f bootstrap/root.yaml
  echo "Argo CD now installs the rest from Git. Open http://argocd.localhost"
fi

step "Vault: Argo CD waits here until it is open"
bootstrap/vault.sh

step "Vault: open it by itself after a restart"
if systemctl --user show-environment >/dev/null 2>&1; then
  bootstrap/vault-unseal.sh install
else
  echo "skipped, because this machine has no systemd. Run this script again after every reboot"
fi

step "Ollama: the language model that explains why a stock moved"
if nvidia-smi --list-gpus >/dev/null 2>&1; then
  bootstrap/ollama.sh
else
  echo "skipped, because this machine has no NVIDIA GPU. Everything but the pipeline explain works without it"
fi
