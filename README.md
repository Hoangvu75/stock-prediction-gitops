# Stock Prediction GitOps

Desired state of the Kubernetes cluster that runs
[stock-prediction](https://github.com/Hoangvu75/stock-prediction). Argo CD syncs this repository;
nobody applies manifests by hand.

> **Status:** Phase 2 of the [plan](https://github.com/Hoangvu75/stock-prediction/blob/main/docs/PLAN.md)
> (Vietnamese) has started. The cluster has a network, a Gateway and Argo CD.

## Create the cluster

Requires Docker with 4 GB of memory, [kind](https://kind.sigs.k8s.io/) 0.33, [Helm](https://helm.sh/) 3 and
kubectl. Ports 80 and 443 of localhost must be free.

```sh
./bootstrap/up.sh
```

This takes a few minutes. The script installs only what Argo CD itself needs, then Argo CD takes over
and installs everything in `bootstrap/applications/`, wave by wave.

Open <http://argocd.localhost> and log in as `admin` with this password:

```sh
kubectl --context kind-stock-prediction -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

To start over, delete the cluster and run the script again. Everything inside the cluster is lost.

```sh
kind delete cluster --name stock-prediction
```

## Layout

| Path | Contents |
|---|---|
| `bootstrap/up.sh`, `bootstrap/kind.yaml` | Creates the cluster and hands it over to Argo CD |
| `bootstrap/root.yaml` | The one Application applied by hand. It installs the others |
| `bootstrap/applications/` | One Application per component, with its sync wave |
| `platform/<component>/` | What that Application installs: a Helm chart with its values, or plain manifests |
| `render.sh` | Prints every manifest Argo CD would apply. CI checks its output |
| `apps/` (planned) | The application and its models, with `staging` and `prod` overlays |

| Wave | Component | Why then |
|---|---|---|
| 0 | Gateway API definitions | Cilium and every route need them |
| 1 | Cilium: network, kube-proxy replacement, Gateway controller | Everything else talks over it |
| 2 | Gateway `public` | Routes are healthy only once a Gateway accepts them |
| 3 | Argo CD | It manages itself, so an upgrade is a commit |

## Change something

- **Upgrade a chart:** change the version in `platform/<component>/Chart.yaml`, then run
  `helm dependency update platform/<component>`. Commit `Chart.lock` too.
- **Add a component:** add `platform/<component>/`, and an Application in `bootstrap/applications/`.
- **Reach a service from the browser:** add an HTTPRoute to the Gateway `public` in the namespace
  `gateway`, with a hostname that ends in `.localhost`.

Changes made with `kubectl` are undone by Argo CD within seconds.

Object storage is not in the cluster: it is Cloudflare R2, managed in
[stock-prediction-terraform](https://github.com/Hoangvu75/stock-prediction-terraform).

## Rules

- **No secrets here**, not even encrypted ones. They live in Vault and reach the cluster through the
  Vault Secrets Operator.
- **Models are released by pull request.** The training pipeline opens a PR that changes the model
  version; reverting that commit rolls the model back.
