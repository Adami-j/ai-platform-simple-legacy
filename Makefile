SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

CONTEXT ?=
KUBE_VERSION ?= 1.37.3
CA_CERT ?= $(HOME)/.local/share/ai-workstation/pki/rootCA.pem

kubectl = kubectl --context "$(CONTEXT)"
helm = helm --kube-context "$(CONTEXT)"
chart = argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.9
values = --namespace argocd --values bootstrap/argocd/values.yaml
crds = crd/applications.argoproj.io crd/appprojects.argoproj.io crd/applicationsets.argoproj.io
seed = bootstrap/gitops.yaml
ollama_chart = ollama --repo https://helm.otwld.com --version 1.97.0
ollama_values = --namespace ollama --values services/ollama/values.yaml
webui_chart = open-webui --repo https://helm.openwebui.com --version 19.0.0
webui_values = --namespace open-webui --values services/open-webui/values.yaml

.PHONY: help require-context preflight render install verify admin-password smoke smoke-check smoke-drift smoke-remove uninstall
.PHONY: ollama-render ollama-install ollama-status ollama-start ollama-stop ollama-remove
.PHONY: webui-render webui-install webui-verify webui-remove

help:
	@printf '%s\n' \
	  'make render                      Render the pinned chart locally' \
	  'make preflight CONTEXT=default    Inspect the target cluster and CRD ownership' \
	  'make install CONTEXT=default      Install or upgrade Argo CD' \
	  'make verify CONTEXT=default       Check the release, workloads and HTTPS' \
	  'make admin-password CONTEXT=default  Print the initial password in a private terminal' \
	  'make smoke CONTEXT=default        Apply the smoke app after checking its Git source' \
	  'make smoke-check CONTEXT=default  Wait for synchronization and read the ConfigMap' \
	  'make smoke-drift CONTEXT=default  Change the test ConfigMap and verify self-healing' \
	  'make smoke-remove CONTEXT=default Remove the smoke app and its namespace' \
	  'make uninstall CONTEXT=default    Remove Argo CD and the smoke app; retain CRDs' \
	  'make ollama-render                Render the optional Ollama chart' \
	  'make ollama-install CONTEXT=default Install or upgrade the GPU service' \
	  'make ollama-status CONTEXT=default  Inspect Ollama, its disk and its API when running' \
	  'make ollama-start CONTEXT=default   Start Ollama and claim the GPU' \
	  'make ollama-stop CONTEXT=default    Stop Ollama and keep downloaded models' \
	  'make ollama-remove CONTEXT=default  Uninstall Ollama and delete downloaded models' \
	  'make webui-render                  Render the optional Open WebUI chart' \
	  'make webui-install CONTEXT=default  Install or upgrade Open WebUI' \
	  'make webui-verify CONTEXT=default   Check Open WebUI over local HTTPS' \
	  'make webui-remove CONTEXT=default   Uninstall only Open WebUI'

require-context:
	@test -n "$(CONTEXT)" || { echo 'Set CONTEXT to the intended Kubernetes context.' >&2; exit 1; }

preflight: require-context
	$(kubectl) get nodes
	$(helm) list --all-namespaces
	@for crd in $(crds); do \
	  owner=$$($(kubectl) get "$$crd" --ignore-not-found \
	    -o 'jsonpath={.metadata.name}{" "}{.metadata.annotations.meta\.helm\.sh/release-namespace}{"/"}{.metadata.annotations.meta\.helm\.sh/release-name}'); \
	  if [[ -n "$$owner" && "$$owner" != "$${crd#crd/} argocd/argocd" ]]; then \
	    printf 'Unexpected Helm owner for %s: %s\n' "$$crd" "$$owner" >&2; exit 1; \
	  fi; \
	done

render:
	@helm template argocd $(chart) $(values) --kube-version "$(KUBE_VERSION)"

install: preflight
	$(helm) upgrade --install argocd $(chart) $(values) --create-namespace --wait --timeout 5m
	$(kubectl) wait --for=condition=Established --timeout=60s $(crds)
	$(kubectl) apply --filename bootstrap/default-project.yaml

verify: require-context
	$(helm) status argocd --namespace argocd
	$(kubectl) -n argocd rollout status --timeout=60s \
	  deployment/argocd-server deployment/argocd-repo-server deployment/argocd-redis \
	  statefulset/argocd-application-controller
	curl --fail --silent --show-error --noproxy '*' --max-time 10 --cacert "$(CA_CERT)" \
	  --resolve argocd.dev.localhost:443:127.0.0.1 --output /dev/null \
	  --write-out 'Argo CD HTTPS %{http_code}\n' https://argocd.dev.localhost/

admin-password: require-context
	@$(kubectl) -n argocd get secret argocd-initial-admin-secret \
	  -o jsonpath='{.data.password}' | base64 --decode
	@printf '\n'

smoke: require-context
	@repo=$$(awk '$$1 == "repoURL:" { print $$2 }' $(seed)); \
	branch=$$(awk '$$1 == "targetRevision:" { print $$2 }' $(seed)); \
	test -n "$$repo" && test -n "$$branch"; \
	read -r revision _ <<< "$$(git ls-remote --exit-code "$$repo" "refs/heads/$$branch")"; \
	if [[ ! "$$revision" =~ ^[0-9a-f]{40}$$ ]]; then \
	  echo 'The smoke app requires a SHA-1 Git source with this Argo CD version.' >&2; exit 1; \
	fi
	$(kubectl) apply --filename $(seed)

smoke-check: require-context
	$(kubectl) -n argocd wait application/platform-smoke --timeout=5m \
	  --for=jsonpath='{.status.sync.status}'=Synced --for=jsonpath='{.status.health.status}'=Healthy
	$(kubectl) -n platform-smoke get configmap platform-smoke -o jsonpath='{.data.message}{"\n"}'

smoke-drift: smoke-check
	@expected=$$($(kubectl) -n platform-smoke get configmap platform-smoke -o jsonpath='{.data.message}'); \
	$(kubectl) -n platform-smoke patch configmap platform-smoke --type=json \
	  -p '[{"op":"replace","path":"/data/message","value":"temporary drift"}]'; \
	$(kubectl) -n platform-smoke wait configmap/platform-smoke \
	  --for="jsonpath={.data.message}=$$expected" --timeout=2m

smoke-remove: require-context
	$(kubectl) -n argocd delete application platform-smoke --ignore-not-found
	$(kubectl) -n argocd delete appproject platform-smoke --ignore-not-found
	$(kubectl) delete namespace platform-smoke --ignore-not-found

uninstall: smoke-remove
	$(kubectl) -n argocd delete appproject default --ignore-not-found
	$(helm) uninstall argocd --namespace argocd --wait --timeout 5m

ollama-render:
	@helm template ollama $(ollama_chart) $(ollama_values) --kube-version "$(KUBE_VERSION)"

ollama-install: require-context
	$(kubectl) get runtimeclass nvidia
	$(helm) upgrade --install ollama $(ollama_chart) $(ollama_values) --create-namespace --wait --timeout 8m

ollama-status: require-context
	$(kubectl) -n ollama get deployment/ollama service/ollama pvc/ollama
	@if [[ "$$($(kubectl) -n ollama get deployment/ollama -o jsonpath='{.spec.replicas}')" == 0 ]]; then \
	  echo 'Ollama is stopped.'; \
	else \
	  $(kubectl) get --raw /api/v1/namespaces/ollama/services/http:ollama:http/proxy/api/version; \
	  printf '\n'; \
	  $(kubectl) get --raw /api/v1/namespaces/ollama/services/http:ollama:http/proxy/api/tags; \
	  printf '\n'; \
	fi

ollama-start: require-context
	$(kubectl) -n ollama scale deployment/ollama --replicas=1
	$(kubectl) -n ollama rollout status deployment/ollama --timeout=8m

ollama-stop: require-context
	$(kubectl) -n ollama scale deployment/ollama --replicas=0
	$(kubectl) -n ollama rollout status deployment/ollama --timeout=3m
	$(kubectl) -n ollama wait --for=delete pod --selector=app.kubernetes.io/instance=ollama --timeout=3m

ollama-remove: require-context
	$(helm) uninstall ollama --namespace ollama --wait --timeout 5m

webui-render:
	@helm template open-webui $(webui_chart) $(webui_values) --kube-version "$(KUBE_VERSION)"

webui-install: require-context
	$(helm) upgrade --install open-webui $(webui_chart) $(webui_values) --create-namespace --wait --timeout 8m

webui-verify: require-context
	$(kubectl) -n open-webui rollout status statefulset/open-webui --timeout=90s
	curl --fail --silent --show-error --noproxy '*' --max-time 10 --cacert "$(CA_CERT)" \
	  --resolve ollama.dev.localhost:443:127.0.0.1 --output /dev/null \
	  --write-out 'Open WebUI HTTPS %{http_code}\n' https://ollama.dev.localhost/health/db

webui-remove: require-context
	$(helm) uninstall open-webui --namespace open-webui --wait --timeout 5m
