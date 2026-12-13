# Optional Open WebUI

Open WebUI is a browser interface for the platform's optional Ollama instance.
Applications can keep calling Ollama directly or use a different backend.
This release uses the [upstream Helm chart](https://github.com/open-webui/helm-charts)
19.0.0 and the unmodified Open WebUI 0.14.0 slim image, pinned by digest in
[values.yaml](values.yaml). The app's [upstream license](https://github.com/open-webui/open-webui/blob/v0.14.0/LICENSE)
includes branding restrictions; this deployment keeps the upstream branding.

## Install and use

From the repository root, set the intended Kubernetes context:

```bash
make webui-install CONTEXT=default
make webui-verify CONTEXT=default
make ollama-start CONTEXT=default
```

Open [https://ollama.dev.localhost](https://ollama.dev.localhost). Create
your local administrator account at first launch. There is no default
password, and additional public registrations are disabled. Keep the
workstation's loopback-only forwarding in place.

Traefik terminates HTTPS with the workstation wildcard certificate. Only
the UI is routed: it connects to Ollama via an internal ClusterIP. When
Ollama is stopped the UI is still available, but the model list and chat
require an active backend and a model. Select the model you want after
pulling it as described in the [Ollama guide](../ollama/README.md).

## Resources and removal

The UI uses a single CPU-only pod (requests: 100m CPU, 512 MiB RAM; memory
limit: 2 GiB) with in-memory WebSockets and local SQLite. No Redis, external
database, second Ollama, model download or cloud provider is required
for this chat profile. Document retrieval and vector-backed features are
not configured. The 2 GiB `local-path` PVC stores UI accounts, chats and
the session signing key generated at first startup; it does not store Ollama
models. Protect and back up the volume if you need to preserve those data.

`make webui-remove CONTEXT=default` removes the UI and its route without
touching Ollama. Helm retains the UI PVC for reinstall. Do not remove the
namespace or PVC unless you intend to delete its accounts, chats and signing
key. To release the GPU independently, use `make ollama-stop CONTEXT=default`.
