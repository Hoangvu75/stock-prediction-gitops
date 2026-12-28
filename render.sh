#!/usr/bin/env bash
# Prints every manifest that Argo CD would apply, to check or read before a merge.
set -euo pipefail
cd "$(dirname "$0")"

# Helm builds from an HTTPS repository only if it is on this list. Not on the list of the user.
HELM_REPOSITORY_CONFIG=$(mktemp)
export HELM_REPOSITORY_CONFIG
trap 'rm -f "$HELM_REPOSITORY_CONFIG"' EXIT
helm repo add hashicorp https://helm.releases.hashicorp.com >&2
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ >&2
helm repo add kyverno https://kyverno.github.io/kyverno/ >&2

for directory in bootstrap/applications platform/*/ apps/*/; do
  directory=${directory%/}
  echo "---"
  if [ -d "$directory/environments" ]; then
    # One Application per file: model-staging in staging, model-prod in prod
    for values in "$directory"/environments/*.yaml; do
      environment=$(basename "$values" .yaml)
      echo "---"
      helm template "model-$environment" "$directory" --namespace "$environment" \
        --values "$values" --include-crds
    done
  elif [ -f "$directory/Chart.yaml" ]; then
    helm dependency build "$directory" >&2
    helm template "$(basename "$directory")" "$directory" --include-crds
  elif [ -f "$directory/kustomization.yaml" ]; then
    kubectl kustomize "$directory"
  else
    for file in "$directory"/*.yaml; do echo "---"; cat "$file"; done
  fi
done
