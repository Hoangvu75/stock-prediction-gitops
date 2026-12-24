# Stock Prediction GitOps

Desired state of the Kubernetes cluster that runs
[stock-prediction](https://github.com/Hoangvu75/stock-prediction). Argo CD syncs this repository;
nobody applies manifests by hand.

> **Status:** Phase 2 of the [plan](https://github.com/Hoangvu75/stock-prediction/blob/main/docs/PLAN.md)
> (Vietnamese) has started. The cluster has a network, a Gateway, Argo CD, cert-manager and Vault.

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

1. Write it to Vault, for example on its web page: forward the port, open <https://localhost:8200> and
   log in with the root token. The browser warns, because it does not know the cluster's own
   certificate authority.

   ```sh
   kubectl --context kind-stock-prediction -n vault port-forward svc/vault 8200
   ```
2. In the namespace of the application, add a service account named `vault`, and this object. The
   operator then keeps the Kubernetes Secret `r2` equal to `secret/mlflow/r2`:

   ```yaml
   apiVersion: secrets.hashicorp.com/v1beta1
   kind: VaultStaticSecret
   metadata:
     name: r2
     namespace: mlflow
   spec:
     type: kv-v2
     mount: secret
     path: mlflow/r2
     destination: {name: r2, create: true}
     refreshAfter: 1m
     rolloutRestartTargets: # pods read environment variables only when they start
       - {kind: Deployment, name: mlflow}
   ```

## Layout

| Path | Contents |
|---|---|
| `bootstrap/up.sh`, `bootstrap/kind.yaml` | Creates the cluster and hands it over to Argo CD |
| `bootstrap/vault.sh` | Opens Vault and sets it up. `up.sh` runs it; `vault-configure.sh` is its part inside the pod |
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
| 5 | Vault | Healthy once it is open |
| 6 | Vault Secrets Operator | Copies secrets from Vault into Kubernetes Secrets |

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
