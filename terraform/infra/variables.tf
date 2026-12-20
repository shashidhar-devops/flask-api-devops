variable "cluster_name" {
  description = "Name of the EKS cluster"
  type        = string
}

variable "kubernetes_version" {
  description = "Kubernetes version for the control plane and nodes"
  type        = string
}

variable "node_instance_type" {
  description = "EC2 instance type for the worker nodes"
  type        = string
}

variable "node_min_size" {
  description = "Minimum number of worker nodes"
  type        = number
}

variable "node_desired_size" {
  description = "Number of worker nodes at creation (Cluster Autoscaler owns it afterwards)"
  type        = number
}

variable "node_max_size" {
  description = "Maximum number of worker nodes"
  type        = number
}

variable "addon_versions" {
  description = "Pinned version of each EKS managed add-on"
  type        = map(string)
}
