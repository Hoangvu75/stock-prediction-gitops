# Stock Prediction GitOps

Desired state of the Kubernetes cluster that runs
[stock-prediction](https://github.com/Hoangvu75/stock-prediction). Argo CD syncs this repository;
nobody applies manifests by hand.

> **Status:** all phases of the [plan](https://github.com/Hoangvu75/stock-prediction/blob/main/docs/PLAN.md)
> (Vietnamese) are done. 19 Argo CD applications run the platform (Cilium, Vault, PostgreSQL, MLflow, monitoring,
> Kyverno, Argo Workflows, KServe), four scheduled pipelines, the model in staging and production, and the API.
> The [introduction](https://github.com/Hoangvu75/stock-prediction#architecture) shows how they fit together.

## Create the cluster

Requires Docker with 8 GB of memory, [kind](https://kind.sigs.k8s.io/) 0.33, [Helm](https://helm.sh/) 3 and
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

After a reboot, start Docker. Vault is sealed every time it starts, and a service of your Linux user opens it
within a minute. `up.sh` installs that service. It uses the key file below, so the key never enters the cluster:

```sh
journalctl --user -u stock-prediction-vault-unseal --since today
```

Running `./bootstrap/up.sh` again does the same by hand.

To start over, delete the cluster, declare the [restore](#restore) of the database and run the script
again. Everything else inside the cluster is lost; the script loads the secrets from your files again.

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

   The script never overwrites a secret that is in Vault already. To change one, open
   <https://vault.localhost> and log in with the method **Token** and the root token:

   ```sh
   sed -n 's/^Initial Root Token: //p' ~/.config/stock-prediction/vault-stock-prediction.txt
   ```

   The browser warns, because it does not know the cluster's own certificate authority.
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

## Backup

The database of MLflow is copied to the R2 bucket `stock-prediction-postgres`: every change within five
minutes, and a full copy each day at 20:00 Vietnam time, or at the next start if the machine was off. Any
moment of the last 30 days can be restored. Without `secret/mlflow/backup`, the database does not start.
Create a second R2 token, for this bucket only, and put it in
`~/.config/stock-prediction/vault/mlflow/backup.json`:

```json
{
  "AWS_ACCESS_KEY_ID": "",
  "AWS_SECRET_ACCESS_KEY": "",
  "AWS_ENDPOINT_URL_S3": "https://<account id>.r2.cloudflarestorage.com"
}
```

`ContinuousArchiving=True` means that changes reach R2 right now. When they do not, Argo CD stays green and
[Grafana](#monitoring) shows an alert.

```sh
kubectl --context kind-stock-prediction -n mlflow get backup
kubectl --context kind-stock-prediction -n mlflow get cluster mlflow-db \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

### Restore

The backup of a lost database is loaded into a new one with a new name, `mlflow-db-2`, then `mlflow-db-3`,
and so on. Each writes its own backup into its own folder, so an old backup is never overwritten. In a pull
request:

1. In all files of `platform/mlflow/`, replace the old name by the new one:

   ```sh
   sed -i 's/\bmlflow-db\b/mlflow-db-2/' platform/mlflow/*.yaml
   ```
2. In `platform/mlflow/database.yaml`, replace `bootstrap` with this. `serverName` is the old name.

   ```yaml
   bootstrap:
     recovery:
       source: backup
       database: mlflow
       owner: mlflow
   externalClusters:
     - name: backup
       plugin:
         name: barman-cloud.cloudnative-pg.io
         parameters:
           barmanObjectName: backup
           serverName: mlflow-db
   ```

   To go back to an earlier moment, for example before a mistake, also add
   `recoveryTarget: {targetTime: "2026-12-25 13:00:00+00"}` under `recovery`.

If the Kubernetes cluster is gone too, merge first and then run `./bootstrap/up.sh`. If it still exists,
MLflow moves to the new database by itself. The old one stays, and Argo CD shows `OutOfSync` until you
delete it:

```sh
kubectl --context kind-stock-prediction -n mlflow delete cluster mlflow-db
```

A new Kubernetes cluster without this change starts with an empty MLflow and saves nothing new. The old
backup is safe.

## Pipelines

Open <http://workflows.localhost>. Pipelines are defined in `apps/pipeline/` and run in the namespace
`pipeline`.

The page has no login. It can submit, resubmit, stop and terminate a pipeline, but not delete or change one. It
refuses **Retry**, which has to delete pods: use **Resubmit**. The controller runs only what is a WorkflowTemplate in
Git, so nobody can start a pod of their own there.

`daily` runs at 19:00 Vietnam time from Monday to Friday. If the machine was off, it runs once the machine is back,
until 23:30. That does not work before the first run on schedule, nor right after a change of the schedule.

| Step | Does | Fails when |
|---|---|---|
| `trading-day` | Asks DNSE whether the stock exchange is open today. If not, the run ends here, successfully | DNSE does not answer |
| `ingest` | Downloads the prices, and tries again every 10 minutes for an hour and a half | A symbol has no price for today |
| `validate`, `features` | Checks the prices and computes the features | A rule is broken. The log names the symbol and the day |
| `predict` | Predicts with the champion from MLflow | The champion [is not the version of prod](#the-champion-is-not-the-version-of-prod), or MLflow does not answer |
| `publish` | Copies prices, features and predictions to `stock-prediction-daily/<session>/` in R2 | R2 refuses the token |
| `materialize` | Copies features and predictions from R2 to the online store: this session and every one missing there | R2 refuses the token, or the database does not answer |
| `published` | Lists the sessions that have predictions in R2 | R2 refuses the token |
| `backfill` | Predicts the sessions without them, each with the version that was the champion that evening | No version was the champion then, see the tag `champion_since` in MLflow |
| `publish-backfill` | Copies those to R2 as well | R2 refuses the token |
| `materialize-backfill` | Copies those to the online store | As for `materialize` |
| `score` | Compares the predictions of 5 sessions ago and earlier with the real prices, for <http://grafana.localhost/d/model> | The database or MLflow does not answer |
| `save-answers` | Copies what the prediction API answered from the database to `stock-prediction-daily/prediction-log/` in R2, one file per day | The database does not answer, or R2 refuses the token |
| `save-foreign` | Copies what foreign investors bought and sold from DNSE to `stock-prediction-daily/foreign/` in R2, one file per session, also the sessions missed so far. No feature uses it yet | DNSE does not answer or has too few symbols, or R2 refuses the token |
| `check-answers` | Computes every new answer again from the features in R2. A difference shows on the same page and does not fail the step | R2 refuses the token, or the database or MLflow does not answer |
| `check-drift` | Compares the features of each session with the data that its version learned from, which `train` keeps in MLflow. An unusual feature shows on the same page and does not fail the step | R2 refuses the token, the database or MLflow does not answer, or the run of the version has no `reference.parquet` (versions before 9 got theirs by hand) |
| `draw-drift` | Draws the same comparison with [Evidently](https://www.evidentlyai.com/), one report per session on <http://evidently.localhost> | The page does not answer |

So after days with the machine off, there is nothing to do: the next run fills the gap, however long it is.

To run it by hand, for example after a failure, use the [`argo`](https://github.com/argoproj/argo-workflows/releases)
command. Running a session again replaces its files.

```sh
argo --context kind-stock-prediction -n pipeline submit --from workflowtemplate/daily -p session=$(date +%F) --watch
```

### The champion is not the version of prod

The log of `predict` says `predicted nothing: the champion is version 3, but the approved version is 8`. The approved
version is the one in `apps/model/environments/prod.yaml`. The champion is an alias in MLflow that the job `promote`
moves after a merge, so somebody moved it by hand, or the last `promote` failed. Nothing wrong was published, and the
API still answers for the session before.

1. Press Sync on `model-prod` in Argo CD. `promote` runs again and moves the alias back.
2. Run `daily` again for that session, with the command above.

### The training pipeline

`weekly` runs on Saturday at 9:00, or later in the weekend if the machine was off, until Sunday 21:00:

| Step | Does | Fails when |
|---|---|---|
| `checkout` | Fetches the code that the image was built from | GitHub does not answer |
| `ingest` | Downloads the prices | DNSE does not answer |
| `prepare` | `dvc repro`: checks the prices, computes the features, scores the models | A rule is broken. The log names the symbol and the day |
| `snapshot` | Copies the data to the R2 bucket `stock-prediction-dvc`, and pushes a Git tag such as `data-20261225-5b86ad6` that says which data it was | R2 refuses the token, or the GitHub App is not installed on stock-prediction |
| `train` | Trains a model on it and registers a new version in MLflow | MLflow does not answer |
| `gate` | Checks the new version | The version is not good enough. The champion stays, so nothing is urgent |
| `propose` | Opens a pull request here that deploys the new version to staging and prod, and closes the one of an older version | GitHub does not answer, or refuses the key of the App |

Nothing changes for the predictions until a person merges that pull request. Its text compares the new version with
the champion. See [Serving](#serving) for what happens after the merge. To run `weekly` by hand:

```sh
argo --context kind-stock-prediction -n pipeline submit --from workflowtemplate/weekly --watch
```

### The news

`news` runs at minute 20 of every hour while the cluster is up:

| Step | Does | Fails when |
|---|---|---|
| `save-news` | Adds the new items of public RSS feeds to `stock-prediction-daily/news/` in R2, one file per day. No feature uses them yet | The feeds do not answer, or R2 refuses the token. The next run makes up for it |

### The explanations

`explain` runs at 21:05 Vietnam time from Monday to Friday, or later if the machine was off, until 23:30. It asks a
language model why each stock that moved 2 % or more did so, for <http://grafana.localhost/d/moves>:

| Step | Does | Fails when |
|---|---|---|
| `trading-day` | Asks DNSE whether the stock exchange is open today. If not, the run ends here, successfully | DNSE does not answer |
| `save-news` | Collects the news of the evening, as `news` does | As for `news` |
| `nightly` | Asks the model about each stock, writes the answers to the table `explanations` of the online store and a trace of each question to MLflow (experiment `explain-moves`) | There is no news from after the close yet, R2 refuses the token, or Ollama or the database does not answer |

The model runs in [Ollama](https://ollama.com/), in a container next to the cluster that `bootstrap/ollama.sh` creates
on a machine with an NVIDIA GPU. No other run fills in a session that was missed. To run it by hand for a session of
the past, start after `trading-day`, because DNSE has a calendar only for today. Running a session again replaces its
answers.

```sh
argo --context kind-stock-prediction -n pipeline submit --from workflowtemplate/explain \
  --entrypoint explain-session -p session=2026-12-28 --watch
```

### The secrets of the pipelines

The pipelines need five secrets, see [Secrets](#secrets). `~/.config/stock-prediction/vault/pipeline/dnse.json`
holds the key for the prices:

```json
{"DNSE_API_KEY": "", "DNSE_API_SECRET": ""}
```

`~/.config/stock-prediction/vault/pipeline/r2.json` holds an R2 token with **Object Read & Write** for the
buckets `stock-prediction-daily` and `stock-prediction-dvc` only:

```json
{
  "AWS_ACCESS_KEY_ID": "",
  "AWS_SECRET_ACCESS_KEY": "",
  "AWS_ENDPOINT_URL_S3": "https://<account id>.r2.cloudflarestorage.com"
}
```

`~/.config/stock-prediction/vault/pipeline/github-app.json` holds the key of the GitHub App that opens the pull
requests here and pushes the tags of the data to stock-prediction. An App rather than a token of a person: it sees
these two repositories only, its pull requests carry its own name, and it cannot approve them as that person. Each
step gets a token that lives one hour and is for one of the two. To make one:

1. Open [this form](https://github.com/settings/apps/new?name=my-model-pipeline&url=https%3A%2F%2Fgithub.com%2FHoangvu75%2Fstock-prediction-gitops&webhook_active=false&public=false&contents=write&pull_requests=write),
   which is filled in already, choose a name that nobody has, and press **Create GitHub App**.
2. Note the **App ID** and press **Generate a private key**. The browser downloads a `.pem` file.
3. Press **Install App** and choose **Only select repositories**: this one and stock-prediction.
4. Store the key, and delete the download:

```sh
(umask 077; jq -n --arg id <App ID> --rawfile key <file>.private-key.pem \
  '{GITHUB_APP_ID: $id, GITHUB_APP_PRIVATE_KEY: $key}' \
  >~/.config/stock-prediction/vault/pipeline/github-app.json) && rm <file>.private-key.pem
```

The App may write to both, so a rule keeps it away from `main`: changes come only through a pull request with an
approval, and nobody can approve their own. Admins of the repository are exempt. This creates the rule here, and
with the other name in stock-prediction:

```sh
gh api repos/Hoangvu75/stock-prediction-gitops/rulesets --input - <<'EOF'
{
  "name": "main: only a person decides",
  "target": "branch",
  "enforcement": "active",
  "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
  "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "exempt"}],
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {
      "required_approving_review_count": 1,
      "dismiss_stale_reviews_on_push": true,
      "require_code_owner_review": false,
      "require_last_push_approval": false,
      "required_review_thread_resolution": false
    }}
  ]
}
EOF
```

`~/.config/stock-prediction/vault/pipeline/online-store.json` holds the password with which `daily` writes to the
online store. The same password, as `username` and `password`, is in
`~/.config/stock-prediction/vault/prod/online-store-owner.json`, because a namespace can read only its own
secrets. `~/.config/stock-prediction/vault/prod/online-store-api.json` holds the password with which the
prediction API reads the store: `{"username": "api", "password": ...}`. Grafana has one as well, which reads only
predictions and their scores: `vault/prod/online-store-grafana.json` for the database and
`vault/monitoring/online-store.json` for Grafana. This makes the files that are missing,
with random passwords that appear neither in the output nor as an argument of a process. A file that is there
already stays as it is, so each password stays what it was:

```sh
(
umask 077
mkdir -p ~/.config/stock-prediction/vault/{prod,pipeline,monitoring}
python3 -c '
import json, pathlib, secrets
vault = pathlib.Path.home() / ".config/stock-prediction/vault"
owner = vault / "prod/online-store-owner.json"
pipeline = vault / "pipeline/online-store.json"
api = vault / "prod/online-store-api.json"
reader = vault / "prod/online-store-grafana.json"
grafana = vault / "monitoring/online-store.json"
if owner.exists():
    password = json.loads(owner.read_text())["password"]
elif pipeline.exists():
    password = json.loads(pipeline.read_text())["PGPASSWORD"]
else:
    password = secrets.token_urlsafe(32)
if not owner.exists():
    owner.write_text(json.dumps({"username": "pipeline", "password": password}) + "\n")
if not pipeline.exists():
    pipeline.write_text(json.dumps({"PGUSER": "pipeline", "PGPASSWORD": password}) + "\n")
if not api.exists():
    api.write_text(json.dumps({"username": "api", "password": secrets.token_urlsafe(32)}) + "\n")
if not reader.exists():
    reader.write_text(json.dumps({"username": "grafana", "password": secrets.token_urlsafe(32)}) + "\n")
password = json.loads(reader.read_text())["password"]
if not grafana.exists():
    grafana.write_text(json.dumps({"ONLINE_STORE_PASSWORD": password}) + "\n")
'
)
```

A new version of the code reaches the pipelines by changing the images in `apps/pipeline/`: `daily.yaml`,
`news.yaml` and `explain.yaml` have the one of the commit, `weekly.yaml` the one that ends in `-training`, and the page of Evidently
(`reports.yaml`, and `draw-drift` in `daily.yaml`) the one that ends in `-reports`. Their digests are in the summary of the CI run
on `main` of [stock-prediction](https://github.com/Hoangvu75/stock-prediction/actions/workflows/ci.yaml). The
server in `apps/serving/`, `storage.yaml` and `api.yaml`, and the runtime and jobs in `apps/model/`, use the
image of `daily.yaml`. Use the same commit everywhere: a model has to predict with the features it was
trained on.

## Serving

The model is served in `staging` and in `prod`. The version of each is one line in Git.

| File | Does |
|---|---|
| `apps/model/environments/staging.yaml` | The version that staging serves |
| `apps/model/environments/prod.yaml` | The version that prod serves, and the [canary](#try-a-version-on-a-part-of-the-calls) if there is one |
| `apps/model/templates/runtime.yaml` | The server. It uses the image that trained the model, because another version of LightGBM or other features could change the predictions without an error |
| `apps/model/templates/model.yaml` | The InferenceService. It loads `mlflow://vn30-return-5d/<version>` |
| `apps/model/templates/jobs.yaml` | smoke-test, check-staging and promote, as hooks of Argo CD |
| `apps/model/templates/approved.yaml` | Tells `daily` which version prod serves |
| `apps/serving/storage.yaml` | Teaches KServe the prefix `mlflow://`: a container that downloads the version from MLflow before the server starts |
| `apps/serving/credentials.yaml` | The passwords of the online store, from Vault |
| `apps/serving/database.yaml` | PostgreSQL `online-store`, a copy of what `daily` writes to R2, and the schema of the prediction API |
| `apps/serving/api.yaml` | The prediction API. It reads the online store and asks the model through the Gateway |

`weekly` opens a pull request that changes both versions at once. Prod waits by itself until staging has passed, up to
half an hour. To bring any other version to production, change one line and merge, twice:

1. `version` in `staging.yaml`. The job `smoke-test` then sends the features of the latest session to the server in
   staging and compares each answer with the model run directly. It writes the verdict to MLflow as the tag `staging`,
   and records that the image passed as well.
2. `version` in `prod.yaml`. The job `check-staging` runs before anything changes: without a passed gate and a passed
   `staging`, Argo CD stops and the running version stays. Then the old pods answer until the new ones are ready,
   and the job `promote` moves the alias `champion`, with which `daily` predicts.

Prod answers with at least two pods of the model and two of the prediction API, so one may be lost, for example
on a drained node, while the other answers. KServe adds pods of the model at 80 % CPU, up to four. Staging has one.

A new image of the model server needs no second pull request. Staging and prod get it together, and `check-staging`
holds prod back until `smoke-test` has passed with it.

To roll back, revert the last pull request for `prod.yaml`. The older version has its tags already, so nothing has to
be tested again.

When a version does not arrive, the old one still answers, and one of these logs says why. The first is for a server
that does not start, for example because the version has not passed the gate:

```sh
kubectl --context kind-stock-prediction -n staging logs -c storage-initializer \
  -l serving.kserve.io/inferenceservice=vn30-return-5d
kubectl --context kind-stock-prediction -n pipeline logs job/smoke-test
kubectl --context kind-stock-prediction -n prod logs -l job-name=check-staging --prefix
kubectl --context kind-stock-prediction -n prod logs job/promote
```

Argo CD tries again for about half an hour, each time with the newest commit. So prod goes on by itself when staging
passes in the meantime. After that, press **Sync** on <http://argocd.localhost>.

This says which version answers:

```sh
curl http://vn30-return-5d-prod.localhost/v1/models/vn30-return-5d
```

A request with wrong or missing features gets no prediction. This one answers 422 and lists what is missing:

```sh
curl -d '{"instances": [{}]}' -H 'Content-Type: application/json' http://vn30-return-5d-prod.localhost/v1/models/vn30-return-5d:predict
```

### Try a version on a part of the calls

A version that passed in staging can first answer a few calls in prod, next to the current one. Add this to
`prod.yaml`; `traffic` is a percentage, and `version` answers the rest:

```yaml
version: 5
canary:
  version: 7
  traffic: 10
```

<http://grafana.localhost/d/canary> shows the two versions next to each other: calls, errors, time and what they
predict. `model-prod` in Argo CD has a button that opens it. Then one more pull request ends the trial:

- **All calls:** set `version` to the version of the canary and remove the block. The old pods answer until the new
  ones are ready, as always.
- **Stop:** remove the block, or revert the pull request that added it.

During the trial the alias `champion` stays on `version`, so `daily` does not notice the canary. Two things to know:

- When the pod of the canary dies, its share of the calls fails until it is back, because the Gateway does not send
  them to the other version. The prediction API asks once more, which hides most of these. So start with a small share.
- Reverting the pull request that gave a version all calls brings its canary back. Revert that one as well, or remove
  the block.

### Ask for a prediction

```sh
curl http://api.localhost/predictions/BSR
```

```json
{"symbol":"BSR","session":"2026-12-25","prediction":0.04707,"horizon":5,"model_version":5}
```

404 means the symbol is not among those of the latest session. 502 means the model server refused the features,
usually because the model and the features do not fit together. 503 means the database or the model server does
not answer, or there are no features yet. <http://api.localhost/docs> lists the rest.

The online store is the PostgreSQL cluster `online-store` in `prod`, database `store`. It holds a copy of the
features and predictions that `daily` writes to R2, because one row takes seconds to read from there, and the
table `prediction_log`, the answers of the prediction API. There is no backup. The next run of `daily` on a trading
day fills an empty database again with features and predictions. The answers are in R2 too, copied every evening, so
deleting the database loses only those given since then, and the copy in R2 is not loaded back. The database starts
once Vault has `secret/prod/online-store-owner` and `secret/prod/online-store-api`. To look into it:

```sh
kubectl --context kind-stock-prediction -n prod exec -it online-store-1 -c postgres -- psql store
```

## Monitoring

Open <http://grafana.localhost>. The first page shows what is wrong right now: the state of each part, the
firing alerts and the memory in use. There is no login, because only this machine can reach the page.

Alerts are not sent anywhere, so look at the page once in a while. To get messages, add a receiver to
`alertmanager.config` in [platform/monitoring/values.yaml](platform/monitoring/values.yaml).

| Alert | Fires after | What to do |
|---|---|---|
| `VaultSealed` | 5 minutes | The service that opens it did not. Run `./bootstrap/up.sh` |
| `PipelineFailed` | At once, until a later run succeeds. Not for `news`. Critical, but only a warning for `explain` | Read the log of the red step on <http://workflows.localhost> |
| `NewsNotCollected` | 24 hours in which the cluster was up, with or without breaks, and no run of `news` succeeded | Read the log of the last run on <http://workflows.localhost> |
| `PipelineDidNotRun` | After the last moment at which it could still start, until the next run | `daily`: nothing, the next run fills the gap. `weekly`: start it by hand, or wait a week |
| `DatabaseBackupStopped` | 10 minutes | Read `kubectl -n mlflow logs mlflow-db-1 -c plugin-barman-cloud` |
| `DatabaseBackupTooOld` | 30 hours without a full backup | See [Backup](#backup) |
| `ApplicationNotAsInGit` | 15 minutes | Open the application in Argo CD |
| `CertificateNotRenewed` | 7 days before it expires | `kubectl describe certificate` |
| `FeaturesTooOld` | A session is over and its features are not there at 3:00 the night after | Open <http://workflows.localhost>, read the red step of `daily`, fix its cause before 19:00. That run also fills in the missed session |
| `StoreTablesDiffer` | At once | Compare the sessions of both tables. Delete the session that the pipeline never predicted, or load the real one again |
| `FeatureOutOfRange` | At once | Find the fault, run `daily` again. Do not train |
| `FeatureStuck` | At once | Find the fault, run `daily` again. Do not train |
| `MarketChanged` | At once, 3 of the last 5 sessions | Check the news and trust the predictions less. No need to train before Saturday |
| `ApiFails` | At once, 3 errors and more than 5% in 10 minutes | Read the log of the API |
| `ApiSlow` | 5 minutes | Compare with <http://grafana.localhost/d/canary> |
| `ApiWithoutDatabase` | 2 minutes, after one answer without the online store in the last 5 | Look at the pod `online-store-1` in `prod` |
| `ModelNotMeasured` | 30 minutes | Check that the online store and the prediction API export their metrics |

The last nine are about the model and its data. [alerts.md](https://github.com/Hoangvu75/stock-prediction/blob/main/docs/notes/alerts.md) in stock-prediction explains each of them, in Vietnamese.

The chart adds more than a hundred alerts for Kubernetes and the machine, each with a link to its explanation.

- **Add an alert:** add it to `platform/monitoring/rules/platform.yaml`, and a test to
  `platform/monitoring/tests/platform.yaml`. CI runs the tests.
- **Compare two versions of the model:** <http://grafana.localhost/d/canary>. See
  [Serving](#try-a-version-on-a-part-of-the-calls).
- **See why a stock moved:** <http://grafana.localhost/d/moves>. See [The explanations](#the-explanations).
- **Add a dashboard:** build it in Grafana, export it as JSON to `platform/monitoring/dashboards/`. What is
  only saved in Grafana is lost when it restarts.
- **Read the metrics of a new component:** add a PodMonitor or ServiceMonitor in
  `platform/monitoring/templates/monitors.yaml`.

## Signed images

The CI of [stock-prediction](https://github.com/Hoangvu75/stock-prediction) signs every image that it builds from
`main`, with [cosign](https://github.com/sigstore/cosign) and without a key: the certificate names the workflow and
the branch. In `pipeline`, `prod` and `staging`, [Kyverno](https://kyverno.io/) starts an image of this project only
with that signature. An image from a laptop or from a pull request gets this answer:

```
denied the request: Policy signed-images failed: This image was not signed by the CI of stock-prediction on main
```

- **It checks only new pods.** A pod that runs already is never stopped, and other images are not checked.
- **While Kyverno is down**, no new pod of this project starts. The pods that run, the database and everything else
  go on. `ApplicationNotAsInGit` fires for `kyverno`.
- **Images from before 2026-12-28 have no signature.** To go back to such code, revert to it on `main` of
  stock-prediction, and the CI builds and signs a new image.

Check an image by hand:

```sh
cosign verify ghcr.io/hoangvu75/stock-prediction:<commit> \
  --certificate-identity https://github.com/Hoangvu75/stock-prediction/.github/workflows/ci.yaml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## Network

The pods below accept connections only from the callers listed here. The rules are in a `network.yaml` next to each
component. Other pods, and connections going out, have no limit. The browser and every call through the Gateway count
as "Gateway". Kubernetes itself, for probes and `kubectl exec`, always gets through. Prometheus may also read the
metrics of each of these pods, and the operator of CloudNativePG may reach its databases. A connection from a caller
that is not listed gets no answer and ends in a timeout, so add the new caller to `network.yaml` first.

| Pods | Port | Callers |
|---|---|---|
| MLflow | 5000 | Gateway; every pod in `pipeline`, `prod` and `staging` |
| Database of MLflow | 5432 | MLflow |
| Online store | 5432 | Prediction API; every pod in `pipeline`; Grafana |
| Prediction API | 8080 | Gateway |
| Model server | 8080 | Gateway; in prod also `promote` |
| Evidently | 8000 | Gateway; every pod in `pipeline` |
| Vault | 8200 | Gateway; Vault Secrets Operator |

This shows the connections that were refused:

```sh
kubectl -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --verdict DROPPED --drop-reason-desc POLICY_DENIED --last 50
```

## Layout

| Path | Contents |
|---|---|
| `bootstrap/up.sh`, `bootstrap/kind.yaml` | Creates the cluster and hands it over to Argo CD |
| `bootstrap/vault-unseal.sh` | Opens Vault after every restart, as a service of your Linux user |
| `bootstrap/vault.sh` | Opens Vault, sets it up and loads missing secrets. `up.sh` runs it; `vault-configure.sh` is its part inside the pod |
| `bootstrap/ollama.sh` | Creates the container of the language model for `explain` and pulls its models. `up.sh` runs it when there is an NVIDIA GPU |
| `bootstrap/root.yaml` | The one Application applied by hand. It installs the others |
| `bootstrap/applications/` | One Application per component, with its sync wave |
| `platform/<component>/` | What that Application installs: a Helm chart with its values, or plain manifests |
| `render.sh` | Prints every manifest Argo CD would apply. CI checks its output |
| `apps/pipeline/` | The pipelines of the project, with their credentials and permissions |
| `apps/model/` | The served model in staging and in prod. The version of each is one line |
| `apps/serving/` | The way the model is fetched from MLflow, the online store, and the prediction API |

| Wave | Component | Why then |
|---|---|---|
| 0 | Gateway API definitions | Cilium and every route need them |
| 1 | Cilium: network, kube-proxy replacement, Gateway controller | Everything else talks over it |
| 2 | Gateway `public` | Routes are healthy only once a Gateway accepts them |
| 3 | Argo CD | It manages itself, so an upgrade is a commit |
| 4 | cert-manager, with a certificate authority for the cluster | Vault needs a certificate to start |
| 4 | metrics-server | `kubectl top` and autoscaling |
| 5 | CloudNativePG, the operator for PostgreSQL, with its backup plugin | The plugin needs a certificate |
| 5 | Vault | Healthy once it is open |
| 6 | Vault Secrets Operator | Copies secrets from Vault into Kubernetes Secrets |
| 6 | Kyverno, with the policy for [signed images](#signed-images) | Before the first pod that it checks |
| 7 | MLflow and its database | Needs both operators |
| 7 | Monitoring: Prometheus, Alertmanager, Grafana | Nothing waits for it |
| 7 | Argo Workflows | Nothing before the pipelines needs it |
| 7 | KServe | Needs the Gateway; the model comes after it |
| 8 | The pipelines | Need Argo Workflows and MLflow |
| 9 | Serving: fetching the model, the online store, the prediction API | Needs KServe, MLflow and CloudNativePG |
| 10 | The model in staging | Needs serving |
| 11 | The model in prod | After staging, because check-staging needs its verdict |

## Change something

- **Upgrade a chart:** change the version in `platform/<component>/Chart.yaml`, then run
`helm dependency update platform/<component>`. Commit `Chart.lock` too.
- **Add a component:** add `platform/<component>/`, and an Application in `bootstrap/applications/`.
- **Reach a service from the browser:** add an HTTPRoute to the Gateway `public` in the namespace
`gateway`, with a hostname that ends in `.localhost`. A service with a certificate of its own gets a TLSRoute,
like [Vault](platform/vault/templates/route.yaml).

Changes made with `kubectl` are undone by Argo CD within seconds.

Object storage is not in the cluster: it is Cloudflare R2, managed in
[stock-prediction-terraform](https://github.com/Hoangvu75/stock-prediction-terraform).

## Rules

- **No secrets here**, not even encrypted ones. They live in Vault and reach the cluster through the
Vault Secrets Operator.
- **Models are released by pull request.** First staging, then prod. Reverting the last pull request
rolls the model back. A pipeline may open such a pull request, but only a person merges it.
