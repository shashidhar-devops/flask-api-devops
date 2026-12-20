#!/usr/bin/env bash
set -euo pipefail

REGION="us-east-1"
CLUSTER="flask-api-cluster"
CLUSTER_CONFIG="eks/cluster-config.yaml"
KMS_ALIAS="alias/flask-api-eks-secrets"   # intentionally kept across rebuilds
PROTECTED_NS="default kube-system kube-public kube-node-lease"
WAIT_TIMEOUT=900   # max seconds per wait step
POLL=15            # seconds between checks

log() { printf '\n==> %s\n' "$*"; }

# ------------------------------------------------------------
# wait_for_empty <description> <function>
#   Re-runs <function> until it prints nothing.
#   A failing command never counts as "empty".
#   Returns 1 after WAIT_TIMEOUT so the script stops before
#   deleting the cluster on top of leftover AWS resources.
# ------------------------------------------------------------
wait_for_empty() {
  local desc="$1" fn="$2" waited=0 out
  while true; do
    if out="$("$fn" 2>&1)"; then
      out="$(echo "$out" | tr -s '[:space:]' ' ' | sed 's/^ *//;s/ *$//')"
      if [[ -z "$out" || "$out" == "None" ]]; then
        echo "    OK: $desc"
        return 0
      fi
    else
      out="(check failed: $out)"
    fi
    if (( waited >= WAIT_TIMEOUT )); then
      echo "    TIMEOUT: $desc -> $out" >&2
      return 1
    fi
    echo "    waiting ${waited}s: $desc -> $out"
    sleep "$POLL"
    waited=$((waited + POLL))
  done
}

# ------------------------------------------------------------
# Queries. Each prints the resources that still exist.
# ------------------------------------------------------------
k8s_lb_services() {
  kubectl get svc -A --field-selector spec.type=LoadBalancer \
    -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'
}
k8s_pvcs() {
  kubectl get pvc -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'
}
k8s_pvs() {
  kubectl get pv -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'
}
aws_pvc_volumes() {
  aws ec2 describe-volumes --region "$REGION" \
    --filters Name=tag-key,Values=kubernetes.io/created-for/pvc/name \
    --query 'Volumes[].VolumeId' --output text
}
aws_available_volumes() {
  aws ec2 describe-volumes --region "$REGION" \
    --filters Name=status,Values=available \
    --query 'Volumes[].VolumeId' --output text
}
aws_vpc_classic_lbs() {
  aws elb describe-load-balancers --region "$REGION" \
    --query "LoadBalancerDescriptions[?VPCId=='${VPC_ID}'].LoadBalancerName" --output text
}
aws_vpc_v2_lbs() {
  aws elbv2 describe-load-balancers --region "$REGION" \
    --query "LoadBalancers[?VpcId=='${VPC_ID}'].LoadBalancerName" --output text
}
aws_all_classic_lbs() {
  aws elb describe-load-balancers --region "$REGION" \
    --query 'LoadBalancerDescriptions[].LoadBalancerName' --output text
}
aws_all_v2_lbs() {
  aws elbv2 describe-load-balancers --region "$REGION" \
    --query 'LoadBalancers[].LoadBalancerName' --output text
}
aws_k8s_elb_sgs() {
  aws ec2 describe-security-groups --region "$REGION" \
    --filters "Name=group-name,Values=k8s-elb-*" \
    --query 'SecurityGroups[].GroupId' --output text
}
aws_cluster() {
  aws eks list-clusters --region "$REGION" \
    --query "clusters[?@=='${CLUSTER}']" --output text
}
aws_cluster_stacks() {
  aws cloudformation list-stacks --region "$REGION" \
    --query "StackSummaries[?starts_with(StackName,'eksctl-${CLUSTER}-') && StackStatus!='DELETE_COMPLETE'].[StackName,StackStatus]" \
    --output text
}
aws_failed_stacks() {
  aws cloudformation list-stacks --region "$REGION" \
    --stack-status-filter DELETE_FAILED \
    --query 'StackSummaries[].StackName' --output text
}
aws_cluster_vpc() {
  aws ec2 describe-vpcs --region "$REGION" \
    --filters "Name=vpc-id,Values=${VPC_ID}" \
    --query 'Vpcs[].VpcId' --output text
}

# ============================================================
# 0. Pre-flight
# ============================================================
log "0. Pre-flight"
for tool in aws kubectl eksctl; do
  command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
[[ -f "$CLUSTER_CONFIG" ]] || { echo "Run this from the repo root ($CLUSTER_CONFIG not found)" >&2; exit 1; }

echo "    AWS identity: $(aws sts get-caller-identity --query Arn --output text)"

VPC_ID=""
if aws eks describe-cluster --name "$CLUSTER" --region "$REGION" >/dev/null 2>&1; then
  CLUSTER_EXISTS=1
  VPC_ID="$(aws eks describe-cluster --name "$CLUSTER" --region "$REGION" \
    --query cluster.resourcesVpcConfig.vpcId --output text)"
  # Point kubectl at THIS cluster so nothing is deleted in the wrong one.
  aws eks update-kubeconfig --name "$CLUSTER" --region "$REGION" >/dev/null
  echo "    Cluster $CLUSTER found (VPC $VPC_ID), kubectl context: $(kubectl config current-context)"
else
  CLUSTER_EXISTS=0
  echo "    Cluster $CLUSTER not found, skipping to final verification"
fi

if (( CLUSTER_EXISTS )); then

  # ==========================================================
  # 1. Stop ArgoCD from recreating anything (selfHeal is on)
  # ==========================================================
  log "1. Delete ArgoCD Applications"
  if kubectl get crd applications.argoproj.io >/dev/null 2>&1; then
    kubectl delete applications.argoproj.io --all -n argocd \
      --ignore-not-found --timeout=300s
  else
    echo "    ArgoCD not installed, skipping"
  fi

  # ==========================================================
  # 2. Delete every namespace that owns AWS resources
  #    (LoadBalancer Services -> ELB + security group,
  #     PVCs -> EBS volumes), while the cluster can still
  #     clean them up in AWS.
  # ==========================================================
  log "2. Delete namespaces that own load balancers or volumes"
  NAMESPACES="$( { k8s_lb_services; k8s_pvcs; } | cut -d/ -f1 | sort -u )"
  for ns in $NAMESPACES; do
    if [[ " $PROTECTED_NS " == *" $ns "* ]]; then
      echo "    WARNING: $ns is a system namespace, not deleting it (its LB/PVC will block the next step)"
      continue
    fi
    echo "    deleting namespace $ns"
    kubectl delete namespace "$ns" --timeout="${WAIT_TIMEOUT}s"
  done
  [[ -z "$NAMESPACES" ]] && echo "    none found"

  # ==========================================================
  # 3. Wait until Kubernetes has really removed them in AWS.
  #    PVC gone != EBS gone: the PV and the volume are deleted
  #    afterwards, asynchronously, after the volume detaches.
  # ==========================================================
  log "3. Wait for AWS resources to be released"
  wait_for_empty "LoadBalancer Services"            k8s_lb_services
  wait_for_empty "PersistentVolumeClaims"           k8s_pvcs
  wait_for_empty "PersistentVolumes"                k8s_pvs
  wait_for_empty "EBS volumes created for PVCs"     aws_pvc_volumes
  wait_for_empty "Classic LBs in cluster VPC"       aws_vpc_classic_lbs
  wait_for_empty "NLB/ALBs in cluster VPC"          aws_vpc_v2_lbs
  wait_for_empty "k8s-elb-* security groups"        aws_k8s_elb_sgs

  # ==========================================================
  # 4. Delete the cluster (waits for CloudFormation)
  # ==========================================================
  log "4. Delete cluster"
  eksctl delete cluster -f "$CLUSTER_CONFIG" --wait
fi

# ============================================================
# 5. Final verification: report only, never auto-delete.
#    Anything listed here must be inspected before removal.
# ============================================================
log "5. Final verification"
FAILED=0
check() {
  local desc="$1" fn="$2" out
  if out="$("$fn" 2>&1)"; then
    out="$(echo "$out" | tr -s '[:space:]' ' ' | sed 's/^ *//;s/ *$//')"
    if [[ -z "$out" || "$out" == "None" ]]; then
      printf '    PASS  %s\n' "$desc"
      return
    fi
  else
    out="(check failed: $out)"
  fi
  printf '    FAIL  %s -> %s\n' "$desc" "$out"
  FAILED=1
}

check "EKS cluster deleted"                    aws_cluster
check "No eksctl stacks left for $CLUSTER"     aws_cluster_stacks
check "No DELETE_FAILED stacks"                aws_failed_stacks
[[ -n "$VPC_ID" ]] && check "Cluster VPC $VPC_ID deleted" aws_cluster_vpc
check "No unattached EBS volumes"              aws_available_volumes
check "No PVC-created EBS volumes"             aws_pvc_volumes
check "No Classic load balancers"              aws_all_classic_lbs
check "No NLB/ALB load balancers"              aws_all_v2_lbs
check "No k8s-elb-* security groups"           aws_k8s_elb_sgs

# The kept KMS key must still exist (inverse check).
if [[ -n "$(aws kms list-aliases --region "$REGION" \
      --query "Aliases[?AliasName=='${KMS_ALIAS}'].AliasName" --output text)" ]]; then
  printf '    PASS  Kept KMS key %s still exists\n' "$KMS_ALIAS"
else
  printf '    FAIL  Kept KMS key %s is missing\n' "$KMS_ALIAS"
  FAILED=1
fi

if (( FAILED )); then
  log "Teardown INCOMPLETE: inspect the FAIL lines above before deleting anything by hand"
  exit 1
fi
log "Teardown complete: nothing left behind"
