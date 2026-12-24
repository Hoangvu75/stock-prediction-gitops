#!/usr/bin/env bash
# Prints every manifest that Argo CD would apply, to check or read before a merge.
set -euo pipefail
cd "$(dirname "$0")"

for directory in bootstrap/applications platform/*/; do
  directory=${directory%/}
  echo "---"
  if [ -f "$directory/Chart.yaml" ]; then
    helm dependency build "$directory" >&2
    helm template "$(basename "$directory")" "$directory" --include-crds
  elif [ -f "$directory/kustomization.yaml" ]; then
    kubectl kustomize "$directory"
  else
    for file in "$directory"/*.yaml; do echo "---"; cat "$file"; done
  fi
done
