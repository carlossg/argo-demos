#!/bin/bash
# Shared functions for the rollouts-demo demo environment.
# Source this file (`source demo-functions.sh`) to use the functions below
# from demo.sh or directly from an interactive shell.

: "${CLUSTER_NAME:=autopilot-cluster-1}"
: "${DEMO_LABEL:=demo=argo-rollouts}"

# Capture the directory containing this file at source time so functions still
# resolve relative manifests after the caller changes directories.
if [ -n "${BASH_SOURCE[0]:-}" ]; then
	_DEMO_FUNCTIONS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
elif [ -n "${ZSH_VERSION:-}" ]; then
	# shellcheck disable=SC2016
	eval '_DEMO_FUNCTIONS_DIR="$(cd "$(dirname "${(%):-%x}")" && pwd)"'
else
	_DEMO_FUNCTIONS_DIR="${script_dir:-$(pwd)}"
fi

# Finds a sibling repo checkout (e.g. kubernetes-agents-antigravity) next to this
# directory or next to its parent; override the search root with REPOS_DIR.
function find_sibling_repo() {
	local repo="$1" dir
	local here="${_DEMO_FUNCTIONS_DIR}"
	for dir in "${REPOS_DIR:-}" "$(dirname "${here}")" "$(dirname "$(dirname "${here}")")"; do
		if [ -n "${dir}" ] && [ -d "${dir}/${repo}" ]; then
			echo "${dir}/${repo}"
			return 0
		fi
	done
	return 1
}

starship_toggle() {
	cat <<-EOF | while read -r module; do starship toggle "$module"; done
		gcloud
		azure
		aws
		docker_context
		java
		package
		nodejs
		golang
		git_branch
		git_status
		directory
		python
		kubernetes
	EOF
}

function create_cluster() {
	# create cluster if it doesn't exist
	if ! gcloud container clusters get-credentials "${CLUSTER_NAME}" --region us-central1; then
		echo "Creating Autopilot cluster"

		# Create Autopilot cluster (supports GPU workloads automatically)
		# See: https://cloud.google.com/kubernetes-engine/docs/how-to/autopilot-gpus
		gcloud container \
			--project "${PROJECT}" \
			clusters create-auto "${CLUSTER_NAME}" \
			--region "us-central1" \
			--labels="${DEMO_LABEL}" \
			--enable-agent-sandbox
	else
		echo "Cluster exists"
	fi
}

function setup_permissions() {
	local project="${1:?}"

	echo "Setting up IAM permissions for Cloud Build service account..."
	echo ""

	# Get the Cloud Build service account (using project number)
	local project_number=$(gcloud projects describe "${project}" --format="value(projectNumber)")
	local cb_sa="${project_number}@cloudbuild.gserviceaccount.com"

	echo "Cloud Build service account: ${cb_sa}"
	echo ""

	# Grant necessary roles
	local roles=(
		"roles/clouddeploy.releaser"
		"roles/container.developer"
		"roles/iam.serviceAccountUser"
	)

	for role in "${roles[@]}"; do
		echo "Granting ${role}..."
		if gcloud projects add-iam-policy-binding "${project}" \
			--member="serviceAccount:${cb_sa}" \
			--role="${role}" \
			--condition=None \
			--quiet 2>&1 | grep -q "bindings:"; then
			echo "  ✓ ${role} granted"
		else
			echo "  ℹ ${role} (already exists or failed)"
		fi
	done

	echo ""
	echo "✓ Permissions setup complete"
	echo ""
}

function cloud_build_setup() {
	local project="${1:?}"
	local repo="rollouts-demo"
	local owner="carlossg"
	local trigger_region="us-central1"
	local deploy_region="us-central1"
	local trigger_name="${repo}"

	echo "========================================="
	echo "Cloud Build & Cloud Deploy Setup"
	echo "========================================="
	echo ""
	echo "Project: ${project}"
	echo "Repository: ${owner}/${repo}"
	echo "Region: ${trigger_region}"
	echo ""

	# Setup permissions first
	setup_permissions "${project}"

	# Check if trigger already exists
	echo "Checking for existing Cloud Build trigger..."
	local trigger_id=""

	# Try to find trigger by name in us-central1
	if trigger_id=$(gcloud builds triggers describe "${trigger_name}" \
		--project="${project}" \
		--region="${trigger_region}" \
		--format="value(id)" 2>/dev/null); then

		echo "✓ Found trigger '${trigger_name}' (ID: ${trigger_id})"
		echo "  Updating to use cloudbuild.yaml..."

		gcloud builds triggers update github "${trigger_id}" \
			--project="${project}" \
			--region="${trigger_region}" \
			--build-config="cloudbuild.yaml"

		echo "✓ Trigger updated successfully"
	else
		echo "⚠️  Trigger '${trigger_name}' not found"
		echo "  Attempting to create new trigger..."
		echo ""

		# Try to create trigger using existing connection
		local connection="github1"
		local repo_resource="projects/${project}/locations/${trigger_region}/connections/${connection}/repositories/${owner}-${repo}"

		echo "Using Cloud Build connection: ${connection}"
		echo "Repository resource: ${repo_resource}"
		echo ""

		# Create trigger using connection
		if gcloud builds triggers create github \
			--name="${trigger_name}" \
			--repository="${repo_resource}" \
			--branch-pattern="^main$" \
			--build-config="cloudbuild.yaml" \
			--region="${trigger_region}" \
			--project="${project}" \
			--labels="${DEMO_LABEL}" 2>&1; then

			echo "✓ Trigger created successfully!"
			trigger_id=$(gcloud builds triggers describe "${trigger_name}" \
				--project="${project}" \
				--region="${trigger_region}" \
				--format="value(id)" 2>/dev/null)
		else
			echo ""
			echo "❌ Failed to create trigger automatically"
			echo ""
			echo "This likely means the repository needs to be linked to the connection."
			echo ""
			echo "📝 Manual Setup Required:"
			echo ""
			echo "1. Visit Cloud Build Triggers page:"
			echo "   https://console.cloud.google.com/cloud-build/triggers;region=${trigger_region}?project=${project}"
			echo ""
			echo "2. Click 'CREATE TRIGGER'"
			echo ""
			echo "3. Configure the trigger:"
			echo "   - Name: ${trigger_name}"
			echo "   - Region: ${trigger_region}"
			echo "   - Event: Push to a branch"
			echo "   - Source: 2nd gen (if available)"
			echo "   - Repository: ${owner}/${repo} (you may need to link it first)"
			echo "   - Branch: ^main\$ (regex)"
			echo "   - Configuration: Cloud Build configuration file"
			echo "   - Location: cloudbuild.yaml"
			echo ""
			echo "4. Click 'CREATE'"
			echo ""
		fi
	fi
	echo ""

	# Apply Cloud Deploy pipeline
	echo "Setting up Cloud Deploy pipeline..."
	if gcloud deploy delivery-pipelines describe rollouts-demo-pipeline \
		--project="${project}" \
		--region="${deploy_region}" &>/dev/null; then
		echo "✓ Cloud Deploy pipeline already exists"
	else
		echo "Creating Cloud Deploy pipeline..."
		gcloud deploy apply \
			--project="${project}" \
			--file=clouddeploy.yaml \
			--region="${deploy_region}"
		echo "✓ Cloud Deploy pipeline created"
	fi
	echo ""

	# Summary
	echo "========================================="
	echo "Setup Status"
	echo "========================================="
	echo ""
	if [ -n "${trigger_id}" ]; then
		echo "✅ Cloud Build Trigger: CONFIGURED"
		echo "   Name: ${trigger_name}"
		echo "   Region: ${trigger_region}"
		echo "   Config: cloudbuild.yaml"
	else
		echo "⏳ Cloud Build Trigger: NEEDS MANUAL SETUP"
		echo "   (See instructions above)"
	fi
	echo ""
	echo "✅ Cloud Deploy Pipeline: CONFIGURED"
	echo "   Name: rollouts-demo-pipeline"
	echo "   Region: ${deploy_region}"
	echo "   Target: production (GKE)"
	echo ""
	echo "✅ Image Registry: READY"
	echo "   us-central1-docker.pkg.dev/${project}/github/rollouts-demo"
	echo ""

	if [ -n "${trigger_id}" ]; then
		echo "🚀 Next Steps:"
		echo "  1. Push a commit to trigger the pipeline:"
		echo "     git add . && git commit -m 'feat: setup complete' && git push"
		echo ""
		echo "  2. Monitor builds:"
		echo "     gcloud builds list --project=${project} --region=${trigger_region}"
		echo ""
		echo "  3. Monitor releases:"
		echo "     gcloud deploy releases list --delivery-pipeline=rollouts-demo-pipeline --region=${deploy_region}"
		echo ""
		echo "  4. Watch rollout:"
		echo "     kubectl argo rollouts get rollout canary-demo --watch"
	fi
	echo ""
}

function install_argo_rollouts() {
	local operator_kustomize_url
	operator_kustomize_url="$(find_sibling_repo argo-rollouts-manager || echo "${_DEMO_FUNCTIONS_DIR}/../argo-rollouts-manager")/config/default"
	local operator_ns="argo-rollouts-manager-system"
	local operator_deployment="argo-rollouts-manager-controller-manager"

	kubectl create namespace argo-rollouts --dry-run=client -o yaml | kubectl apply -f -

	if ! kubectl get deployment/argo-rollouts -n argo-rollouts &>/dev/null; then
		echo "Installing argo-rollouts-manager operator"
		kubectl apply --server-side --force-conflicts -k "${operator_kustomize_url}"

		echo "Patching operator image to use public registry"
		kubectl set image -n "${operator_ns}" "deployment/${operator_deployment}" \
			manager=csanchez/argo-rollouts-manager:latest@sha256:ead150e30c6529572d33c7437810758b3576227b71d5a12e533a7619c0751b80
		kubectl set env -n "${operator_ns}" "deployment/${operator_deployment}" \
			CLUSTER_SCOPED_ARGO_ROLLOUTS_NAMESPACES=argo-rollouts

		echo "Applying operator RBAC patches"
		kubectl apply -f "${_DEMO_FUNCTIONS_DIR}/operator-rbac-patch.yaml"

		echo "Waiting for argo-rollouts-manager operator to be ready"
		kubectl wait "deployment/${operator_deployment}" \
			--for=condition=Available -n "${operator_ns}" --timeout=3m

		echo "Applying RolloutManager CR (upstream image + plugin binary download)"
		kubectl apply -f "${_DEMO_FUNCTIONS_DIR}/rolloutmanager.yaml"

		echo "Waiting for argo-rollouts deployment to be created"
		local timeout=150
		local elapsed=0
		until kubectl get deployment/argo-rollouts -n argo-rollouts &>/dev/null; do
			if [ "$elapsed" -ge "$timeout" ]; then
				echo "❌ Timeout waiting for argo-rollouts deployment to be created"
				return 1
			fi
			sleep 2
			elapsed=$((elapsed + 2))
		done

		echo "Waiting for argo-rollouts deployment to be ready"
		kubectl wait deployment/argo-rollouts \
			--for=condition=Available -n argo-rollouts --timeout=5m
	else
		echo "Argo Rollouts already installed"
	fi
}

function wait_for_ingress_ip() {
	local ingress="${1:?}"
	local namespace="${2:-default}"

	echo "Getting ingress ip for ${ingress} (namespace ${namespace})"
	local ip=$(kubectl get ingress "${ingress}" -n "${namespace}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}{"\n"}')
	while [ -z "$ip" ]; do
		echo "Waiting for ingress to have an ip"
		sleep 10
		ip=$(kubectl get ingress "${ingress}" -n "${namespace}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}{"\n"}')
	done
	echo "Ingress ip: $ip"
}

# Point every host of an ingress at its load balancer IP in Cloudflare.
# Needs CLOUDFLARE_API_TOKEN or CF_API_TOKEN (env or .env; Zone:Read + DNS:Edit).
function update_cloudflare_dns() {
	local ingress="${1:?}"
	local namespace="${2:-default}"

	local ip hosts
	ip=$(kubectl get ingress "${ingress}" -n "${namespace}" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
	hosts=$(kubectl get ingress "${ingress}" -n "${namespace}" -o jsonpath='{.spec.rules[*].host}')
	if [ -z "${ip}" ] || [ -z "${hosts}" ]; then
		echo "⚠️  WARNING: ingress ${ingress} has no ip or hosts yet, skipping DNS update"
		return 0
	fi

	echo "Updating Cloudflare DNS: ${hosts} -> ${ip}"
	# shellcheck disable=SC2086
	python3 "${_DEMO_FUNCTIONS_DIR}/cloudflare-dns.py" "${ip}" $(echo "${hosts}") || echo "⚠️  WARNING: Cloudflare DNS update failed for ingress ${ingress}"
}

function create_ingress() {
	local ingress=canary-csanchez

	echo "Creating ingress"
	kubectl apply -f "${_DEMO_FUNCTIONS_DIR}/ingress-csanchez.yaml"

	wait_for_ingress_ip "${ingress}" default
}

function install_kubernetes_agent() {
	local agent_type="${AGENT_TYPE:-antigravity}"
	case "${agent_type}" in
		antigravity) install_kubernetes_agent_antigravity ;;
		kdubois) install_kubernetes_agent_kdubois || return $?; uninstall_kubernetes_agent_antigravity ;;
		*)
			echo "❌ Unknown AGENT_TYPE '${agent_type}' (expected 'antigravity' or 'kdubois')"
			return 1
			;;
	esac
}

# Resolves the GitHub token the agents use to open remediation PRs: $GITHUB_TOKEN,
# else GITHUB_TOKEN from ./.env or ../.env.
function resolve_github_token() {
	local token="${GITHUB_TOKEN:-}"
	local env_file
	for env_file in "${_DEMO_FUNCTIONS_DIR}/.env" "${_DEMO_FUNCTIONS_DIR}/../.env"; do
		[ -n "${token}" ] && break
		if [ -f "${env_file}" ]; then
			token="$(grep -m1 '^GITHUB_TOKEN=' "${env_file}" | cut -d= -f2-)"
		fi
	done
	printf '%s' "${token}"
}

function install_kubernetes_agent_antigravity() {
	local repo=kubernetes-agents-antigravity
	echo "Installing Kubernetes Agents: $repo"
	local local_path
	local_path="$(find_sibling_repo "$repo" || echo "$(dirname "${_DEMO_FUNCTIONS_DIR}")/$repo")/"

	echo "Creating secret 'argo-rollouts-secret'..."
	if [ -z "${GEMINI_API_KEY:-}" ]; then
		echo "⚠️  WARNING: GEMINI_API_KEY is not set. The Kubernetes Agent may fail to function."
	fi
	local github_token
	github_token="$(resolve_github_token)"
	if [ -z "${github_token}" ]; then
		echo "⚠️  WARNING: GITHUB_TOKEN is not set (and not in ./.env or ../.env). The agents will not open remediation PRs."
	fi
	kubectl create secret generic argo-rollouts-secret \
		--namespace=argo-rollouts \
		--from-literal=GEMINI_API_KEY="${GEMINI_API_KEY:-}" \
		--from-literal=GITHUB_TOKEN="${github_token}" \
		--dry-run=client -o yaml | kubectl apply -f -

	local existing_remediation_secret
	existing_remediation_secret="$(kubectl get secret remediation-agent-secret -n argo-rollouts --ignore-not-found -o name)" || return $?
	if [ -z "${existing_remediation_secret}" ]; then
		local remediation_token
		remediation_token="$(openssl rand -hex 32)"
		kubectl create secret generic remediation-agent-secret \
			--namespace=argo-rollouts \
			--from-literal=REMEDIATION_AGENT_TOKEN="${remediation_token}" \
			--dry-run=client -o yaml | kubectl apply -f -
	fi

	if [ -d "${local_path}" ]; then
		echo "Installing Kubernetes Agents from local path"
		kubectl apply -n argo-rollouts -k "${local_path}/k8s"
	else
		echo "Installing Kubernetes Agents from github because ${local_path} doesn't exist"
		pushd "$TMPDIR" >/dev/null
		git clone https://github.com/carlossg/$repo.git
		kubectl apply -n argo-rollouts -k $repo/k8s
		popd >/dev/null
	fi
}

function install_remediation_agent() {
	local gemini_key="${1:-}"
	local github_token="${2:-}"
	echo "Installing kdubois/remediation-agent..."
	kubectl apply -k "https://github.com/kdubois/remediation-agent/deployment?ref=main"

	for ns in remediation-system remediation; do
		kubectl create secret generic remediation-agent \
			--namespace="${ns}" \
			--from-literal=github_token="${github_token}" \
			--from-literal=llm_api_key="${gemini_key}" \
			--dry-run=client -o yaml | kubectl apply -f -
	done

	kubectl patch configmap remediation-agent-config -n remediation-system --type=merge -p '{"data":{"REMEDIATION_ALLOWED_REPOS":"https://github.com/carlossg/argo-rollouts-aiops-dashboard","REMEDIATION_SANDBOX_MODEL":"gemini-4-neon","REMEDIATION_SANDBOX_LLM_BASE_URL":"https://generativelanguage.googleapis.com/v1beta/openai/","REMEDIATION_SANDBOX_RUNTIME_CLASS":"gvisor"}}'
	kubectl set image deployment/remediation-agent agent=ghcr.io/carlossg/remediation-agent:main -n remediation-system
	kubectl rollout status deployment/remediation-agent -n remediation-system --timeout=180s
}

function uninstall_kubernetes_agent_antigravity() {
	echo "Uninstalling Kubernetes Agent (antigravity)"
	kubectl delete -n argo-rollouts deploy/kubernetes-agent-events --ignore-not-found
	kubectl delete -n argo-rollouts deploy/kubernetes-agent-log-proxy --ignore-not-found
	kubectl delete -n argo-rollouts deploy/kubernetes-agent-metrics --ignore-not-found
	kubectl delete -n argo-rollouts deploy/kubernetes-agent-orchestrator --ignore-not-found
	kubectl delete -n argo-rollouts deploy/kubernetes-agent-remediation --ignore-not-found
}

function install_kubernetes_agent_kdubois() {
	echo "Installing Kubernetes Agent: kdubois/kubernetes-aiops-agent"

	if [ -z "${GEMINI_API_KEY:-}" ]; then
		echo "⚠️  WARNING: GEMINI_API_KEY is not set. The Kubernetes Agent may fail to function."
	fi

	local github_token
	github_token="$(resolve_github_token)"

	echo "Creating secret 'kubernetes-agent'..."
	# github_token must be a non-blank string - the agent's github.token config
	# property is bound as a required String, so an absent or empty value crashes
	# it at boot even though the Deployment's secretKeyRef marks it optional at
	# the K8s level.
	kubectl create secret generic kubernetes-agent \
		--namespace=argo-rollouts \
		--from-literal=analysis_api_key="${GEMINI_API_KEY:-}" \
		--from-literal=remediation_api_key="${GEMINI_API_KEY:-}" \
		--from-literal=github_token="${github_token:-unused}" \
		--dry-run=client -o yaml | kubectl apply -f -

	echo "Installing kdubois/kubernetes-aiops-agent"
	kubectl apply -k "${_DEMO_FUNCTIONS_DIR}/k8s-kdubois-agent" || return $?
	# Restart existing pods so ConfigMap model changes (envFrom) take effect
	kubectl rollout restart deployment/kubernetes-agent -n argo-rollouts
}

function check_huggingface_secret() {
	echo "Checking for huggingface-secret..."

	# Check if secret exists in gemma-system namespace
	if kubectl get secret huggingface-secret -n gemma-system &>/dev/null; then
		echo "✓ huggingface-secret exists"
		return 0
	else
		echo ""
		echo "❌ ERROR: huggingface-secret not found in gemma-system namespace"
		echo ""
		echo "📝 To create the huggingface-secret, follow these steps:"
		echo ""
		echo "1. Get your Hugging Face token:"
		echo "   - Visit: https://huggingface.co/settings/tokens"
		echo "   - Create a new token with 'Read' permissions"
		echo ""
		echo "2. Accept the Gemma model license:"
		echo "   - Visit: https://huggingface.co/google/gemma-2-2b-it"
		echo "   - Accept the license agreement"
		echo ""
		echo "3. Create the secret:"
		echo ""
		echo "   kubectl create secret generic huggingface-secret \\"
		echo "     --from-literal=token=YOUR_HUGGINGFACE_TOKEN_HERE \\"
		echo "     --namespace=gemma-system"
		echo ""
		echo "After creating the secret, re-run this script."
		echo ""
		return 1
	fi
}

function install_gemma() {
	echo "Installing Gemma model server in Kubernetes"

	# Create namespace if it doesn't exist
	kubectl create namespace gemma-system --dry-run=client -o yaml | kubectl apply -f -

	# Check for huggingface-secret before proceeding
	if ! check_huggingface_secret; then
		echo "Aborting Gemma installation due to missing huggingface-secret"
		return 1
	fi

	# Check if deployment manifest exists locally
	local gemma_manifest=""
	set -x
	if [ -d "$(dirname "$(pwd)")/kubernetes-agent/" ]; then
		gemma_manifest="$(dirname "$(pwd)")/kubernetes-agent/k8s/gemma"
	fi

	if [ -n "${gemma_manifest}" ] && [ -d "${gemma_manifest}" ]; then
		echo "Deploying Gemma from local manifests"
		kubectl apply -k "${gemma_manifest}"
	else
		echo "Gemma deployment manifests not found"
		echo "Please ensure the gemma deployment directory exists at kubernetes-agent/k8s/gemma"
		return 1
	fi

	echo "Waiting for Gemma deployment to be ready..."
	kubectl wait --for=condition=available --timeout=600s \
		deployment/gemma-server -n gemma-system || true

	echo "Gemma server deployed successfully"
	echo "Service endpoint: http://gemma-server.gemma-system.svc.cluster.local:8000"
}

function scale_down() {
	echo "========================================="
	echo "Scaling Down Demo Environment"
	echo "========================================="
	echo ""

	echo "Scaling all deployments in argo-rollouts-manager-system namespace to 0..."
	kubectl scale deployment --all -n argo-rollouts-manager-system --replicas=0 || echo "  ⚠️  deployments not found"

	echo "Scaling all rollouts in default namespace to 0..."
	kubectl scale rollout --all -n default --replicas=0 || echo "  ⚠️  rollouts not found"

	echo "Scaling all rollouts in quarkus-demo namespace to 0..."
	kubectl scale rollout --all -n quarkus-demo --replicas=0 || echo "  ⚠️  rollouts not found"
	kubectl delete replicaset --all -n quarkus-demo || echo "  ⚠️  replicasets not found"

	echo "Scaling all deployments in default namespace to 0..."
	kubectl scale deployment --all -n default --replicas=0 || echo "  ⚠️  deployments not found"

	echo "Scaling all deployments in argo-rollouts namespace to 0..."
	kubectl scale deployment --all -n argo-rollouts --replicas=0 || echo "  ⚠️  deployments not found"
	# Sandboxes have no replicas field, so delete them; scale_up recreates them
	kubectl delete sandbox --all -n argo-rollouts --ignore-not-found || echo "  ⚠️  sandboxes not found"

	echo "Scaling all deployments in gemma-system namespace to 0..."
	kubectl scale deployment --all -n gemma-system --replicas=0 || echo "  ⚠️  deployments not found"

	echo "Scaling all deployments in remediation-system namespace to 0..."
	kubectl scale deployment --all -n remediation-system --replicas=0 || echo "  ⚠️  deployments not found"
	kubectl delete sandbox --all -n remediation --ignore-not-found || echo "  ⚠️  sandboxes not found"

	echo ""
	echo "✓ All demo components scaled down to 0"
	echo ""
}

function scale_up() {
	echo "========================================="
	echo "Scaling Up Demo Environment"
	echo "========================================="
	echo ""

	# Read saved replica counts (default to 1 if files don't exist)

	echo "Scaling all rollouts in default namespace to 1..."
	kubectl scale rollout --all -n default --replicas=1 || echo "  ⚠️  rollouts not found"

	echo "Scaling all deployments in default namespace to 1..."
	kubectl scale deployment --all -n default --replicas=1 || echo "  ⚠️  deployments not found"

	echo "Scaling all rollouts in quarkus-demo namespace to 1..."
	kubectl scale rollout --all -n quarkus-demo --replicas=10 || echo "  ⚠️  rollouts not found"

	echo "Scaling all deployments in argo-rollouts namespace to 1..."
	kubectl scale deployment --all -n argo-rollouts --replicas=1 || echo "  ⚠️  deployments not found"

	if [ "${AGENT_TYPE:-antigravity}" = "antigravity" ]; then
		local sandbox_manifest
		sandbox_manifest="$(find_sibling_repo kubernetes-agents-antigravity || echo /nonexistent)/k8s/log-analyst-sandbox.yaml"
		if [ -f "${sandbox_manifest}" ]; then
			echo "Recreating the log analyst sandbox..."
			kubectl apply -n argo-rollouts -f "${sandbox_manifest}" || echo "  ⚠️  could not recreate the sandbox"
		else
			echo "  ℹ  ${sandbox_manifest} not found; re-run 'create' to recreate the log analyst sandbox"
		fi
	fi

	echo "Scaling all deployments in gemma-system namespace to 1..."
	kubectl scale deployment --all -n gemma-system --replicas=1 || echo "  ⚠️  deployments not found"

	echo "Scaling all deployments in remediation-system namespace to 1..."
	kubectl scale deployment --all -n remediation-system --replicas=1 || echo "  ⚠️  deployments not found"

	echo "Scaling all deployments in argo-rollouts-manager-system namespace to 1..."
	kubectl scale deployment --all -n argo-rollouts-manager-system --replicas=1 || echo "  ⚠️  deployments not found"

	echo ""
	echo "✓ All demo components scaled back up"
	echo ""
	echo "Waiting for pods to be ready..."
	kubectl wait --for=condition=ready pod -l app=canary-demo --timeout=120s 2>/dev/null || echo "  ⚠️  canary-demo pods not ready yet"
	kubectl wait --for=condition=ready pod -l app=kubernetes-agent -n argo-rollouts --timeout=120s 2>/dev/null || echo "  ⚠️  kubernetes-agent pod not ready yet"
	kubectl wait --for=condition=ready pod -l app=gemma-server -n gemma-system --timeout=300s 2>/dev/null || echo "  ℹ  gemma-server pod not ready yet (or not deployed)"
	echo ""
}

function tear_down() {
	# confirm (portable across bash and zsh; zsh's `read` has no -p/-n flags)
	if [ "${ASSUME_YES:-false}" != "true" ]; then
		printf "Are you sure you want to tear down the cluster? (y/N) "
		read -r REPLY
		echo
		if [[ ! $REPLY =~ ^[Yy]$ ]]; then
			echo "Aborted."
			return 1
		fi
	fi

	echo "========================================="
	echo "Tearing Down Cluster"
	echo "========================================="
	echo ""

	# Delete ingresses first and wait for it to finish - GKE's ingress-gce
	# controller uses a finalizer, so this blocks until the GCE load balancer
	# resources (forwarding rules, backend services, NEGs) are cleaned up.
	# Deleting the cluster first leaves those orphaned since the controller
	# that would clean them up disappears with it, which eventually exhausts
	# the project's NEG quota.
	echo "Deleting ingresses..."
	kubectl delete ingress --all --all-namespaces --ignore-not-found --timeout=15m

	echo "Deleting cluster ${CLUSTER_NAME}..."
	gcloud container \
		clusters delete "${CLUSTER_NAME}" \
		--region "us-central1" \
		$([ "${ASSUME_YES:-false}" = "true" ] && echo --quiet)

}
