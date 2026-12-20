resource "aws_secretsmanager_secret" "sealed_secrets_key" {
  name        = "flask-api/sealed-secrets-key"
  description = "Backup of the Sealed Secrets controller key pair from kube-system. Value is set manually with the AWS CLI, never by Terraform."

  lifecycle {
    prevent_destroy = true
  }
}
