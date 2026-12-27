#!/usr/bin/env bash
set -euo pipefail

# Run from the repo root at the end of a live session:
#   ./scripts/cluster_teardown.sh

REGION="us-east-1"
CLUSTER="flask-api-cluster"
APP_NAMESPACES=(flask-app monitoring logging)

export AWS_PAGER=""

cd "$(git rev-parse --show-toplevel)"

aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION"

VPC_ID=$(aws eks describe-cluster --name "$CLUSTER" --region "$REGION" \
  --query cluster.resourcesVpcConfig.vpcId --output text)

# ============================================================
# 1. Stop ArgoCD so it can't recreate what we delete
# ============================================================
if kubectl -n argocd get statefulset argocd-application-controller >/dev/null 2>&1; then
  kubectl -n argocd scale statefulset argocd-application-controller --replicas=0
  kubectl -n argocd wait --for=delete pod \
    -l app.kubernetes.io/name=argocd-application-controller --timeout=120s
else
  echo "ArgoCD is not installed (already removed): skipping."
fi

# ============================================================
# 2. Delete app namespaces -> controllers remove load balancers + EBS disks
# ============================================================
kubectl delete namespace "${APP_NAMESPACES[@]}" --ignore-not-found --timeout=10m

kubectl wait --for=delete pv --all --timeout=5m || true

# ============================================================
# 3. Confirm in AWS that nothing Kubernetes-made is left
# ============================================================
ALBS="unknown"
CLBS="unknown"
for i in $(seq 1 30); do
  ALBS=$(aws elbv2 describe-load-balancers --region "$REGION" \
    --query "length(LoadBalancers[?VpcId=='$VPC_ID'])" --output text)
  CLBS=$(aws elb describe-load-balancers --region "$REGION" \
    --query "length(LoadBalancerDescriptions[?VPCId=='$VPC_ID'])" --output text)
  if [ "$ALBS" = "0" ] && [ "$CLBS" = "0" ]; then
    echo "No load balancers left in $VPC_ID."
    break
  fi
  echo "Waiting for load balancers to be deleted (ALB/NLB: $ALBS, Classic: $CLBS)..."
  sleep 10
done

if [ "$ALBS" != "0" ] || [ "$CLBS" != "0" ]; then
  echo "ERROR: load balancers still exist in $VPC_ID. Check the EC2 console before destroying."
  exit 1
fi

LEFT_VOLUMES=$(aws ec2 describe-volumes --region "$REGION" \
  --filters "Name=tag-key,Values=kubernetes.io/created-for/pvc/name" \
  --query "Volumes[].VolumeId" --output text)

if [ -n "$LEFT_VOLUMES" ]; then
  echo "ERROR: EBS volumes created by Kubernetes still exist: $LEFT_VOLUMES"
  exit 1
fi

# ============================================================
# 4. Destroy everything Terraform built (asks you to type 'yes' twice)
#    platform first: it needs the cluster and the database to still exist
# ============================================================
terraform -chdir=terraform/platform destroy
terraform -chdir=terraform/infra destroy
