cluster_name       = "flask-api-cluster"
kubernetes_version = "1.35"

node_instance_type = "t3.medium"
node_min_size      = 1
node_desired_size  = 2
node_max_size      = 3

addon_versions = {
  vpc-cni            = "v1.22.4-eksbuild.14"
  kube-proxy         = "v1.35.3-eksbuild.69"
  coredns            = "v1.13.2-eksbuild.75"
  aws-ebs-csi-driver = "v1.69.0-eksbuild.1"
  metrics-server     = "v0.9.1-eksbuild.2"
}
