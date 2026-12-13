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

.PHONY: help require-context preflight render install verify admin-password smoke smoke-check smoke-drift smoke-remove uninstall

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
	  'make uninstall CONTEXT=default    Remove Argo CD and the smoke app; retain CRDs'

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
