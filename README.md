# Stock Prediction GitOps

Desired state of the Kubernetes cluster that runs
[stock-prediction](https://github.com/Hoangvu75/stock-prediction). Argo CD syncs this repository;
nobody applies manifests by hand.

> **Status:** Phase 2 of the [plan](https://github.com/Hoangvu75/stock-prediction/blob/main/docs/PLAN.md)
> (Vietnamese) has started. The cluster has a network, a Gateway, Argo CD, Vault, PostgreSQL and MLflow.

## Create the cluster

Requires Docker with 6 GB of memory, [kind](https://kind.sigs.k8s.io/) 0.33, [Helm](https://helm.sh/) 3 and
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

After a reboot, start Docker and run the script again: Vault is sealed every time it starts, and the
script opens it.

To start over, delete the cluster and run the script again. Everything inside the cluster is lost,
the secrets in Vault too.

```sh
kind delete cluster --name stock-prediction
```

## Secrets

The script writes the unseal key and the root token of Vault to
`~/.config/stock-prediction/vault-stock-prediction.txt`. Keep that file: without it, no secret can be
read again after a restart.

A namespace can read `secret/<namespace>/*` in Vault, and nothing else. To give an application a
secret:

1. Write its keys as JSON to `~/.config/stock-prediction/vault/<namespace>/<name>.json`, readable only by
   you, and run `./bootstrap/vault.sh`. Keep the file: a new cluster gets its secrets from there.

   The script never overwrites a secret that is in Vault already. To change one, use the web page of
   Vault: forward the port, open <https://localhost:8200> and log in with the root token. The browser
   warns, because it does not know the cluster's own certificate authority.

   ```sh
   kubectl --context kind-stock-prediction -n vault port-forward svc/vault 8200
   ```
2. In the namespace of the application, add a service account named `vault` and a VaultStaticSecret, as in
   [platform/mlflow/credentials.yaml](platform/mlflow/credentials.yaml). The operator keeps a Kubernetes
   Secret equal to the one in Vault, and restarts the application when it changes.

## MLflow

Open <http://mlflow.localhost>. Scores and the model registry are in PostgreSQL, files in the R2 bucket
`stock-prediction-mlflow`. MLflow starts once Vault has `secret/mlflow/r2`. In the Cloudflare dashboard,
create an R2 token with **Object Read & Write** for that bucket only, and put it in
`~/.config/stock-prediction/vault/mlflow/r2.json`:

```json
{
  "AWS_ACCESS_KEY_ID": "",
  "AWS_SECRET_ACCESS_KEY": "",
  "MLFLOW_S3_ENDPOINT_URL": "https://<account id>.r2.cloudflarestorage.com"
}
```

The database has no backup yet: deleting the cluster deletes the runs and the registry.

## Layout

| Path | Contents |
|---|---|
| `bootstrap/up.sh`, `bootstrap/kind.yaml` | Creates the cluster and hands it over to Argo CD |
| `bootstrap/vault.sh` | Opens Vault, sets it up and loads missing secrets. `up.sh` runs it; `vault-configure.sh` is its part inside the pod |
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
| 4 | cert-manager, with a certificate authority for the cluster | Vault needs a certificate to start |
| 4 | CloudNativePG, the operator for PostgreSQL | Before the databases it runs |
| 5 | Vault | Healthy once it is open |
| 6 | Vault Secrets Operator | Copies secrets from Vault into Kubernetes Secrets |
| 7 | MLflow and its database | Needs both operators |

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
