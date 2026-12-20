output "cluster_name" {
  description = "Name of the EKS cluster"
  value       = aws_eks_cluster.main.name
}

output "cluster_autoscaler_role_arn" {
  description = "IRSA role ARN for the Cluster Autoscaler service account"
  value       = aws_iam_role.cluster_autoscaler.arn
}

output "loki_role_arn" {
  description = "IRSA role ARN for the Loki service account"
  value       = aws_iam_role.loki.arn
}

output "update_kubeconfig_command" {
  description = "Command to point kubectl at this cluster"
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.main.name} --region us-east-1"
}

output "rds_address" {                                      # output named rds_address
  description = "RDS PostgreSQL hostname, without the port" # shown in `terraform output` docs
  value       = aws_db_instance.main.address                # host only, so the app adds :5432 itself
}

output "rds_master_secret_arn" { # output named rds_master_secret_arn
  description = "ARN of the Secrets Manager secret that stores the RDS master username and password"
  value       = aws_db_instance.main.master_user_secret[0].secret_arn # [0] = the only item in the list
}

output "lb_controller_role_arn" {
  description = "IAM role ARN for the AWS Load Balancer Controller service account"
  value       = aws_iam_role.lb_controller.arn
}
