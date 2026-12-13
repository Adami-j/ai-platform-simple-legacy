# Optional Ollama service

Ollama provides local inference over HTTP. Applications can opt into this
instance, deploy their own runtime, or use an external provider. The service
does not download, select or load a model at startup.

The [community Helm chart](https://github.com/otwld/ollama-helm) is pinned
to 1.97.0 in the [Makefile](../../Makefile). [The values file](values.yaml)
pins the [official Ollama image 0.40.22](https://github.com/ollama/ollama/releases/tag/v0.40.22)
by digest and uses the workstation's existing NVIDIA RuntimeClass and
device plugin. Helm manages this optional release directly; no change to
the GitOps smoke application is needed.

## Install and inspect

From the repository root, use the intended Kubernetes context:

```bash
make ollama-render
make ollama-install CONTEXT=default
make ollama-status CONTEXT=default
```

Expect one ready pod, a bound model-cache PVC, an API version of
`0.40.22` and an empty model list on a fresh install. The first install
downloads about 3.5 GB of compressed image layers on Linux amd64, in
addition to disk space for the extracted image and any chosen models.

The cluster endpoint is `http://ollama.ollama.svc.cluster.local:11434`.
The Ollama API has no built-in authentication for local requests. This
profile does not expose it through Traefik or a NodePort. Workloads that
can reach the ClusterIP can use the API, including its model-management
routes. Use this profile on a trusted local cluster.

To access it from your workstation, open a loopback-only port-forward:

```bash
kubectl --context default -n ollama port-forward --address 127.0.0.1 service/ollama 11434:11434
```

Use the [Ollama API](https://docs.ollama.com/api) to manage your chosen
models. For a disposable inference check, use a small model such as
`smollm2:135m` (about 271 MB). The example is not an application default.
Run these commands in another terminal while the port-forward is active:

```bash
curl -fsS http://127.0.0.1:11434/api/pull \
  -d '{"model":"smollm2:135m","stream":false}'
curl -fsS http://127.0.0.1:11434/api/generate \
  -d '{"model":"smollm2:135m","prompt":"Reply with one word: hello.","stream":false,"options":{"num_predict":16}}'
curl -fsS http://127.0.0.1:11434/api/ps
```

Expect a completed response and a nonzero `size_vram` for the running model.
Remove the sample with
`kubectl --context default -n ollama exec deployment/ollama -- ollama rm smollm2:135m`
if you do not need it. The optional [Open WebUI](../open-webui/README.md)
provides a browser interface without changing this API or selecting a model.

## Resource use and lifecycle

- The running pod reserves **one GPU**, even without a loaded model. Its
  requests are 250m CPU and 512 MiB RAM, with an 8 GiB host RAM limit.
  VRAM use depends on the model, quantization and context length. The
  profile loads at most one model at a time, with one parallel request;
  models unload after two idle minutes, but the GPU remains reserved.
- The 20 GiB `local-path` PVC is a node-local cache for downloaded models,
  not a backup or a guaranteed filesystem quota. Monitor free disk space.
- Run `make ollama-stop CONTEXT=default` to release the GPU without deleting
  the model cache, then `make ollama-start CONTEXT=default` to resume.
  An install or upgrade applies the configured replica count; check the
  service state after upgrades.
- Run `make ollama-remove CONTEXT=default` to uninstall only Ollama.
  **This also deletes the chart's PVC and its downloaded models** with the
  workstation's default local-path reclaim policy. For release recovery,
  inspect `helm history ollama --kube-context default -n ollama` and roll
  back to a known revision after reviewing model-format compatibility.
