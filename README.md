# AI Platform Simple

A local Kubernetes platform for AI applications. The v0.1.0 foundation installs
Argo CD and uses a ConfigMap to demonstrate GitOps without deploying an AI
runtime or claiming GPU resources.

## Prerequisites

- [AI Workstation Simple v1.3.0](https://github.com/Adami-j/ai-workstation-simple/tree/v1.3.0)
  or an equivalent local cluster: K3s 1.37, Helm 4, and Traefik with a
  trusted default certificate covering `*.dev.localhost`.
- Kubernetes administrator access for the initial Helm release and its CRDs.
  Run the workstation's `make doctor` from its own checkout if needed.
- Access to GitHub, the Argo Helm repository and the image registries.
  A public Git source requires no credentials.

**Git source compatibility:** this project repository currently uses SHA-256
Git objects. Argo CD 3.6.6 cannot fetch it directly
([upstream issue #19462](https://github.com/argoproj/argo-cd/issues/19462)).
You can install Argo CD and validate HTTPS independently. To run the smoke
application, publish [the smoke manifest](apps/smoke/configmap.yaml) at the
same path in a Git repository using SHA-1, and set both repository URLs in
[the GitOps seed](bootstrap/gitops.yaml) to that source. This does not require
rewriting or converting the project repository.

## Bootstrap

Run from the repository root in Bash. Set `context` to the intended K3s
context; verify the node before installing.

```bash
set -euo pipefail
context=default
kubectl --context "$context" get nodes
helm list --kube-context "$context" --all-namespaces
kubectl --context "$context" get crd \
  applications.argoproj.io appprojects.argoproj.io applicationsets.argoproj.io \
  --ignore-not-found
```

For a fresh install, stop if another Argo CD release or its CRDs already
exist. On a rerun, use the same release and namespace. After a previous
uninstall, the Helm-owned CRDs may still exist; inspect their
`meta.helm.sh/release-name` and `meta.helm.sh/release-namespace` annotations
before reusing them.

```bash
helm upgrade --install argocd argo-cd \
  --repo https://argoproj.github.io/argo-helm --version 10.20.9 \
  --kube-context "$context" --namespace argocd --create-namespace \
  --values bootstrap/argocd/values.yaml --wait --timeout 5m

kubectl --context "$context" wait --for=condition=Established --timeout=60s \
  crd/applications.argoproj.io crd/appprojects.argoproj.io crd/applicationsets.argoproj.io
kubectl --context "$context" apply --filename bootstrap/default-project.yaml
```

Apply the GitOps seed only once its source is compatible and contains
`apps/smoke/configmap.yaml` on `main`. Check the configured source using
`git ls-remote <repository-url> refs/heads/main`: expect a 40-character
object ID for SHA-1. A 64-character ID indicates SHA-256 and is not supported
by the pinned version.

```bash
kubectl --context "$context" apply --filename bootstrap/gitops.yaml
```

Helm owns Argo CD; Argo CD owns the ConfigMap in `platform-smoke`. Argo CD
does not manage its own release. The smoke project's scope is its configured
Git source and the ConfigMap kind in its dedicated namespace. The default
project cannot deploy anything. These project rules constrain syncs; the Helm
installation still grants cluster-wide privileges to Argo CD service accounts.

## Verify

After applying the GitOps seed, check the Application. The release, pod and
HTTPS checks can also be run without the seed.

```bash
helm status argocd --kube-context "$context" --namespace argocd
kubectl --context "$context" -n argocd get pods
kubectl --context "$context" -n argocd wait application/platform-smoke \
  --for=jsonpath='{.status.sync.status}'=Synced \
  --for=jsonpath='{.status.health.status}'=Healthy --timeout=5m
kubectl --context "$context" -n platform-smoke get configmap platform-smoke \
  -o jsonpath='{.data.message}{"\n"}'
kubectl --context "$context" -n argocd top pods
```

Expect a deployed release, four running pods (API, application controller,
repo-server and Redis), and `GitOps is working.` The initial requests sum to
325m CPU and 576 MiB RAM. Metrics can take a minute to appear after startup.
No PVC or GPU is requested.

```bash
curl --fail --silent --show-error --noproxy '*' \
  --cacert "$HOME/.local/share/ai-workstation/pki/rootCA.pem" \
  --resolve argocd.dev.localhost:443:127.0.0.1 \
  --output /dev/null --write-out 'Argo CD HTTPS %{http_code}\n' \
  https://argocd.dev.localhost/
```

Expect HTTP 200 without bypassing certificate verification. Open
[Argo CD](https://argocd.dev.localhost) in your browser. Traefik terminates TLS
using the workstation's default TLSStore; the Argo CD backend uses HTTP on an
internal ClusterIP. Keep the workstation's loopback-only exposure.

Retrieve the bootstrap password in a private terminal:

```bash
kubectl --context "$context" -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 --decode
printf '\n'
```

Sign in as `admin`, change the password, then delete
`argocd-initial-admin-secret`. Do not copy the password into Git or logs.

To confirm self-healing, change only the disposable ConfigMap:

```bash
kubectl --context "$context" -n platform-smoke patch configmap platform-smoke \
  --type json -p '[{"op":"replace","path":"/data/message","value":"temporary drift"}]'
kubectl --context "$context" -n platform-smoke wait configmap/platform-smoke \
  --for=jsonpath='{.data.message}'='GitOps is working.' --timeout=2m
```

For a Git-based test, publish a harmless change to the message on the tracked
branch, verify the live value and synced Git revision in Argo CD, then revert
the commit and verify the original value comes back. An Argo CD hard refresh
can shorten the wait for Git polling. Prefer a Git revert to a UI rollback
because auto-sync tracks the branch. Automated pruning is disabled.

## Secrets

Copy [the SOPS example](.sops.yaml.example) to `.sops.yaml` and replace the
placeholder with your public age recipient. Keep the private key and its
backup outside this repository. For a disposable test, first configure SOPS
with that recipient, then run:

```bash
mkdir -p secrets
encrypted=secrets/platform-secret-smoke.enc.yaml
kubectl --context "$context" -n platform-smoke create secret generic platform-secret-smoke \
  --from-literal=example=demo --dry-run=client -o yaml |
  sops encrypt --filename-override "$encrypted" /dev/stdin > "$encrypted"

sops decrypt "$encrypted" |
  kubectl --context "$context" -n platform-smoke apply --server-side -f -
kubectl --context "$context" -n platform-smoke get secret platform-secret-smoke
kubectl --context "$context" -n platform-smoke delete secret platform-secret-smoke
rm -- "$encrypted"
```

Only commit verified encrypted manifests. Keep them outside application paths
watched by Argo CD. Apply and rotate secrets explicitly on the workstation:
SOPS protects files in Git, not decrypted Secrets in the Kubernetes datastore.
The age key is never needed by Argo CD. For a private Git repository, provision
a separate read-only Argo CD repository credential before applying the seed.

## Upgrade, recover or remove

- **Upgrade Argo CD:** review the [chart](https://github.com/argoproj/argo-helm/tree/argo-cd-10.20.9/charts/argo-cd)
  and [Kubernetes compatibility matrix](https://github.com/argoproj/argo-cd/blob/v3.6.6/docs/operator-manual/tested-kubernetes-versions.md),
  update the pinned chart version, inspect `helm template` output and review
  CRD changes before rerunning Helm. This does not require Argo CD to be up.
  If a release upgrade fails, inspect `helm history`. Use `helm rollback`
  only after checking whether the previous version can use the current CRDs.
- **Remove the smoke app:** delete its Application first, then its dedicated
  namespace. The Application deliberately has no cascading deletion finalizer.
- **Uninstall Argo CD:** run the commands below only after confirming the
  namespaces belong to this platform. The chart keeps its CRDs; deleting a
  CRD is separate and also deletes custom resources of that kind cluster-wide.

```bash
kubectl --context "$context" -n argocd delete application platform-smoke --ignore-not-found
kubectl --context "$context" -n argocd delete appproject platform-smoke default --ignore-not-found
kubectl --context "$context" delete namespace platform-smoke --ignore-not-found
helm uninstall argocd --kube-context "$context" --namespace argocd --wait --timeout 5m
```

This leaves Traefik, its TLS Secret, Headlamp, the GPU plugin and storage
classes untouched. Helm may leave the `argocd` namespace; remove it only
after inspecting what remains. Rerun the bootstrap to recover the release.
