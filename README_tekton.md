# Tekton + Helm — Java CI/CD Pipeline

End-to-end pipeline: GitHub push → test → build JAR → Docker image → Helm deploy to Kubernetes.

```
GitHub push
    │
    ▼
EventListener (Tekton Triggers)
    │
    ▼
PipelineRun: java-ci-cd
    │
    ├─ Task 1: git-clone          (alpine/git)
    ├─ Task 2: maven-test-build   (maven:3.9.6-eclipse-temurin-21)
    ├─ Task 3: kaniko-build-push  (gcr.io/kaniko-project/executor)
    └─ Task 4: helm-deploy        (alpine/helm:3.14.4)
```

---

## File Structure

```
.
├── Dockerfile                              # Multi-stage Java image
├── helm/
│   ├── Chart.yaml
│   ├── values.yaml                         # Default values (override per env)
│   └── templates/
│       ├── _helpers.tpl
│       ├── deployment.yaml
│       └── service-sa-hpa.yaml
├── secrets/
│   └── secrets.yaml                        # ⚠ NEVER commit with real values
└── tekton/
    ├── rbac/
    │   └── rbac.yaml
    ├── tasks/
    │   ├── 01-task-git-clone.yaml
    │   ├── 02-task-maven-test-build.yaml
    │   ├── 03-task-kaniko-build-push.yaml
    │   └── 04-task-helm-deploy.yaml
    ├── pipeline/
    │   ├── pvc.yaml
    │   ├── pipeline.yaml
    │   └── manual-pipelinerun.yaml
    └── triggers/
        └── triggers.yaml
```

---

## Prerequisites

- Kubernetes cluster (1.25+)
- `kubectl` configured against your cluster
- Tekton Pipelines installed:  `kubectl apply -f https://storage.googleapis.com/tekton-releases/pipeline/latest/release.yaml`
- Tekton Triggers installed:   `kubectl apply -f https://storage.googleapis.com/tekton-releases/triggers/latest/release.yaml`
- Tekton CLI (optional):       https://tekton.dev/docs/cli/

---

## Deployment Steps

### Step 1 — Customise (find & replace these placeholders)

| Placeholder | Replace with |
|---|---|
| `aaa` | Your Docker Hub / registry username |
| `bbb` | Your password / token |
| `docker.io/aaa/hello` | Your full image name |
| `https://github.com/kanonmicke/hello` | Your GitHub repo URL |
| `https://your-k8s-api-server:6443` | Your cluster API endpoint |

### Step 2 — Create the namespace

```bash
kubectl create namespace tekton-pipelines
```

### Step 3 — Apply secrets (see Secrets Guide below)

```bash
kubectl apply -f secrets/secrets.yaml
```

### Step 4 — Apply RBAC

```bash
kubectl apply -f tekton/rbac/rbac.yaml
```

### Step 5 — Apply Tasks and Pipeline

```bash
kubectl apply -f tekton/tasks/
kubectl apply -f tekton/pipeline/pvc.yaml
kubectl apply -f tekton/pipeline/pipeline.yaml
```

### Step 6 — Apply Triggers (for automatic webhook-based runs)

```bash
kubectl apply -f tekton/triggers/triggers.yaml
```

### Step 7 — Register GitHub Webhook

```bash
# Get the EventListener external IP
kubectl get svc el-github-event-listener -n tekton-pipelines

# Then in GitHub: Settings → Webhooks → Add webhook
#   Payload URL:  http://<EXTERNAL-IP>:8080
#   Content type: application/json
#   Secret:       bbb  (your github-webhook-secret value)
#   Events:       Just the push event
```

### Step 8 — Test with a manual run

```bash
kubectl apply -f tekton/pipeline/manual-pipelinerun.yaml

# Watch logs
tkn pipelinerun logs --last -f -n tekton-pipelines

# Or with kubectl
kubectl get pipelineruns -n tekton-pipelines -w
```

---

## Secure Secrets Guide

### The Problem with secrets.yaml

The `secrets/secrets.yaml` file in this repo contains **placeholder** credentials.
You must **never commit real credentials** in plain YAML to Git.

Below are the recommended approaches, from simplest to most robust.

---

### Option A — kubectl with env vars (simplest, no extra tools)

Never write passwords to disk. Pull them from environment variables at apply time:

```bash
# Set your real values in shell env (not in any file)
export GITHUB_USER="myuser"
export GITHUB_PASS="ghp_xxxxxxxxxxxxx"   # GitHub Personal Access Token
export REGISTRY_USER="myuser"
export REGISTRY_PASS="dckr_pat_xxxxxxxxx"

# Create GitHub secret
kubectl create secret generic github-credentials \
  --namespace tekton-pipelines \
  --from-literal=username="${GITHUB_USER}" \
  --from-literal=password="${GITHUB_PASS}" \
  --dry-run=client -o yaml | kubectl apply -f -

# Create Docker config secret
kubectl create secret docker-registry docker-config \
  --namespace tekton-pipelines \
  --docker-server=https://index.docker.io/v1/ \
  --docker-username="${REGISTRY_USER}" \
  --docker-password="${REGISTRY_PASS}" \
  --dry-run=client -o yaml | kubectl apply -f -

# Create kubeconfig secret
kubectl create secret generic kubeconfig-secret \
  --namespace tekton-pipelines \
  --from-file=kubeconfig="${HOME}/.kube/config" \
  --dry-run=client -o yaml | kubectl apply -f -
```

Nothing is written to disk. Nothing goes in Git.

---

### Option B — Sealed Secrets (GitOps-safe, recommended for teams)

[Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets) encrypts secrets
with a cluster-specific key. The encrypted `SealedSecret` is safe to commit to Git.

```bash
# Install controller once
kubectl apply -f https://github.com/bitnami-labs/sealed-secrets/releases/latest/download/controller.yaml

# Install kubeseal CLI
brew install kubeseal   # or download from releases

# Encrypt a secret (produces a SealedSecret safe for Git)
kubectl create secret generic github-credentials \
  --namespace tekton-pipelines \
  --from-literal=username="myuser" \
  --from-literal=password="ghp_xxxx" \
  --dry-run=client -o yaml \
  | kubeseal --format yaml > sealed-github-credentials.yaml

# Commit sealed-github-credentials.yaml to Git — this is safe.
# The controller in the cluster decrypts it automatically.
git add sealed-github-credentials.yaml
git commit -m "chore: add sealed github credentials"
```

---

### Option C — External Secrets Operator (enterprise, vault-backed)

[External Secrets Operator](https://external-secrets.io) syncs secrets from
HashiCorp Vault, AWS Secrets Manager, Azure Key Vault, GCP Secret Manager, etc.
into Kubernetes Secrets automatically.

```bash
# Install ESO
helm repo add external-secrets https://charts.external-secrets.io
helm install external-secrets external-secrets/external-secrets \
  --namespace external-secrets --create-namespace

# Example: reference a secret stored in HashiCorp Vault
cat <<EOF | kubectl apply -f -
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: github-credentials
  namespace: tekton-pipelines
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: vault-backend
    kind: ClusterSecretStore
  target:
    name: github-credentials          # Name of the K8s Secret to create
    creationPolicy: Owner
  data:
    - secretKey: username
      remoteRef:
        key: secret/tekton/github     # Path in Vault
        property: username
    - secretKey: password
      remoteRef:
        key: secret/tekton/github
        property: password
EOF
```

---

### Option D — .env file + envsubst (quick local dev)

```bash
# .env  ← add to .gitignore!
GITHUB_USER=myuser
GITHUB_PASS=ghp_xxxx
REGISTRY_USER=myuser
REGISTRY_PASS=dckr_pat_xxxx
KUBE_TOKEN=eyJhbGci...

# Generate and apply in one step
set -a && source .env && set +a
envsubst < secrets/secrets.yaml.tpl | kubectl apply -f -
```

---

### Secret Rotation

When rotating credentials:

```bash
# Patch a single secret value without touching others
kubectl patch secret github-credentials \
  --namespace tekton-pipelines \
  --type=json \
  -p='[{"op":"replace","path":"/data/password","value":"'"$(echo -n 'newpassword' | base64)"'"}]'
```

Running PipelineRuns automatically pick up the new value on next task execution
since secrets are mounted as volumes, not baked into the pipeline definition.

---

### .gitignore

Add this to your repo root to prevent accidental commits of raw secrets:

```gitignore
# Secrets — never commit real values
secrets/secrets.yaml
*.env
.env
kubeconfig
*-kubeconfig.yaml
```
