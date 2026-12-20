#!/usr/bin/env bash
set -euo pipefail

# Run from the repo root, after `terraform apply` in terraform/infra/:
#   ./scripts/cluster_bootstrap.sh

REGION="us-east-1"
CLUSTER="flask-api-cluster"
ARGOCD_VERSION="v3.5.3"
SEALING_KEY_SECRET="flask-api/sealed-secrets-key"

export AWS_PAGER=""

# ============================================================
# 0. Pre-flight
# ============================================================
for cmd in aws kubectl terraform jq git; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: '$cmd' is not installed."
    exit 1
  fi
done

cd "$(git rev-parse --show-toplevel)"

git fetch origin master
if [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/master)" ]; then
  echo "ERROR: local HEAD and origin/master differ. ArgoCD deploys from GitHub - push or pull first."
  exit 1
fi

# ============================================================
# 1. Point kubectl at the cluster
# ============================================================
aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION"

# ============================================================
# 2. Restore the Sealed Secrets key (before the controller exists)
# ============================================================
if KEY_YAML=$(aws secretsmanager get-secret-value \
      --secret-id "$SEALING_KEY_SECRET" \
      --region "$REGION" \
      --query SecretString --output text 2>&1); then
  printf '%s\n' "$KEY_YAML" | kubectl apply -f -
elif grep -q "ResourceNotFoundException" <<< "$KEY_YAML"; then
  echo "No sealing key stored yet (first run): the controller will generate a new one."
  echo "Back it up after the controller starts (handover Section 5)."
else
  echo "ERROR reading $SEALING_KEY_SECRET:"
  echo "$KEY_YAML"
  exit 1
fi
unset KEY_YAML

# ============================================================
# 3. RDS credentials -> Kubernetes Secret for the Flask pods
# ============================================================
RDS_SECRET_ARN=$(terraform -chdir=terraform/infra output -raw rds_master_secret_arn)

DB_CREDS=$(aws secretsmanager get-secret-value \
  --secret-id "$RDS_SECRET_ARN" \
  --region "$REGION" \
  --query SecretString --output text)

kubectl create namespace flask-app --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic postgres-db-secret \
  --namespace flask-app \
  --from-literal=POSTGRES_USER="$(jq -r .username <<< "$DB_CREDS")" \
  --from-literal=POSTGRES_PASSWORD="$(jq -r .password <<< "$DB_CREDS")" \
  --dry-run=client -o yaml | kubectl apply -f -

unset DB_CREDS

# ============================================================
# 4. Install ArgoCD (pinned)
# ============================================================
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"

kubectl wait --for=condition=Established --timeout=60s \
  crd/applications.argoproj.io crd/appprojects.argoproj.io

kubectl -n argocd rollout status deployment/argocd-server --timeout=180s
kubectl -n argocd rollout status deployment/argocd-repo-server --timeout=180s
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=180s

# ============================================================
# 5. AppProjects, ArgoCD NetworkPolicy, root Application
#    Applied here, never by ArgoCD (no Application reads argocd/).
# ============================================================
kubectl apply -f argocd/appproject-flask-api.yaml
kubectl apply -f argocd/appproject-platform.yaml
kubectl apply -f argocd/network-policy-argocd.yaml
kubectl apply -f argocd/root-app.yaml

# ============================================================
# 6. Quick checks (diagnostic only)
# ============================================================
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key || true
kubectl get secret postgres-db-secret -n flask-app || true
kubectl get appprojects -n argocd || true
kubectl get applications -n argocd || true

echo "Bootstrap done. ArgoCD is now syncing argocd/apps/ from GitHub."
