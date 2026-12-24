# Stock Prediction GitOps

Desired state of the Kubernetes cluster that runs
[stock-prediction](https://github.com/Hoangvu75/stock-prediction). Argo CD syncs this repository;
nobody applies manifests by hand.

> **Status:** empty for now. The platform is added in Phase 2 of the
> [plan](https://github.com/Hoangvu75/stock-prediction/blob/main/docs/PLAN.md) (Vietnamese).

## Planned layout

| Path | Contents |
|---|---|
| `bootstrap/` | Script that creates the kind cluster, installs Cilium, then Argo CD |
| `platform/` | Shared services: cert-manager, Vault, CloudNativePG, MLflow, monitoring |
| `apps/` | The application and its models, with `staging` and `prod` overlays |

Object storage is not in the cluster: it is Cloudflare R2, managed in
[stock-prediction-terraform](https://github.com/Hoangvu75/stock-prediction-terraform).

## Rules

- **No secrets here**, not even encrypted ones. They live in Vault and reach the cluster through the
  Vault Secrets Operator.
- **Models are released by pull request.** The training pipeline opens a PR that changes the model
  version; reverting that commit rolls the model back.
