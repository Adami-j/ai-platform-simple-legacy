# AI Platform Simple

A local Kubernetes platform for AI applications. The v0.1.0 foundation installs
Argo CD and uses a ConfigMap to demonstrate GitOps without deploying an AI
runtime or claiming GPU resources.

## What the platform owns

The workstation provisions Kubernetes, local HTTPS and GPU support. This
repository reuses that infrastructure and provides GitOps deployment
conventions and optional shared services. It does not choose an application's
database, vector store, inference engine, model or provider.

Each application declares and configures its dependencies in its own
repository. It may deploy its own service, connect to an external provider,
or opt into a shared service. For example, a future local Ollama instance and
its UI would be optional, not part of the baseline or a required inference
endpoint.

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

Run from the repository root with GNU Make. Replace `default` with the
intended Kubernetes context. Run `make help` for the available targets.

```bash
make preflight CONTEXT=default
make install CONTEXT=default
make verify CONTEXT=default
```

Check the node and Helm releases in the preflight output before installing.
Do not install over another Argo CD deployment. The install target checks CRD
ownership, installs or upgrades the pinned chart, and locks the default
Argo CD project. Helm owns the release; Argo CD does not manage itself.

Expect a deployed release, four ready workloads and HTTP 200 on
[Argo CD](https://argocd.dev.localhost) with certificate verification enabled.
Traefik terminates TLS using the workstation's default TLSStore. No PVC or
GPU is requested. The initial requests sum to 325m CPU and 576 MiB RAM. For
live metrics, run `kubectl --context default -n argocd top pods` after startup.

Run `make admin-password CONTEXT=default` only in a private terminal. Sign in
as `admin`, change the password, then delete `argocd-initial-admin-secret`.
Do not copy the password into Git or logs.

## GitOps smoke test

After configuring a compatible Git source as described above, run:

```bash
make smoke CONTEXT=default
make smoke-check CONTEXT=default
make smoke-drift CONTEXT=default
```

The smoke target checks the branch configured in the seed before applying it
and rejects SHA-256. The project allows only ConfigMaps in its dedicated
namespace. These project rules constrain syncs; the Helm release still grants
cluster-wide privileges to Argo CD service accounts.

Expect `Synced`, `Healthy`, and the message `GitOps is working.` The drift
test edits only the disposable ConfigMap and waits for Argo CD to restore it.

For a Git-based test, publish a harmless change to the message on the tracked
branch, verify the live value and synced Git revision in Argo CD, then revert
the commit and verify the original value comes back. An Argo CD hard refresh
can shorten the wait for Git polling. Prefer a Git revert to a UI rollback
because auto-sync tracks the branch. Automated pruning is disabled.

## Onboard an independent application

1. In the application repository, publish the Kubernetes manifests on a
   branch Argo CD can read. A small HTTP app can start with a Deployment and
   a ClusterIP Service in a `deploy/` directory. Add dependencies, secret
   references and GPU requests only if the application needs them.
2. Use [the smoke seed](bootstrap/gitops.yaml) as a structural example, not
   as a manifest to overwrite. Declare a dedicated namespace, an AppProject
   limited to the application's repository and namespace, and an Application
   pointing to its deployment path. Allow only the resource kinds the
   application deploys. The smoke target in the Makefile remains separate.
3. Apply the onboarding manifests to the intended cluster. Confirm the
   Application is `Synced` and `Healthy`, that its synced revision matches
   the Git commit, and that its endpoint responds. For removal, delete the
   Application first; remove its namespace only when its workloads and data
   are no longer needed.

Argo CD needs a reachable Git source even when the application is developed
locally. A temporary SHA-1 repository can validate onboarding without a
GitHub publication; it is not a permanent source or a reason to run a Git
server as part of the platform.

## Optional services

- [Ollama](services/ollama/README.md): local inference with the workstation's
  NVIDIA GPU. Separate Helm release, no default model and no dependency for
  applications that use a different inference provider.
- [Open WebUI](services/open-webui/README.md): optional browser interface to
  Ollama at `https://ollama.dev.localhost`, installed and removed separately.

## Secrets

Copy [the SOPS example](.sops.yaml.example) to `.sops.yaml` and replace the
placeholder with your public age recipient. Keep the private key and its
backup outside this repository. For a disposable test, first configure SOPS
with that recipient, then run from Bash (set the intended context):

```bash
set -euo pipefail
context=default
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
  update the chart version in the [Makefile](Makefile), inspect `make render`
  output and review CRD changes before rerunning `make install`. This does not require Argo CD to be up.
  If a release upgrade fails, inspect `helm history`. Use `helm rollback`
  only after checking whether the previous version can use the current CRDs.
- **Remove only the smoke app:** `make smoke-remove CONTEXT=default` deletes
  its Application, AppProject and dedicated namespace.
- **Uninstall the foundation:** `make uninstall CONTEXT=default` also removes
  Argo CD. Confirm the namespaces belong to this platform before running it.
  The chart retains CRDs; deleting a CRD also deletes its resources cluster-wide.

This leaves Traefik, its TLS Secret, Headlamp, the GPU plugin and storage
classes untouched. Helm may leave the `argocd` namespace; remove it only
after inspecting what remains. Rerun the bootstrap to recover the release.
