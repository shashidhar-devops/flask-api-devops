resource "aws_secretsmanager_secret" "slack_webhook" {
  name        = "flask-api/slack-webhook"
  description = "Slack incoming webhook URL for Alertmanager. Value is set manually with the AWS CLI, never by Terraform."

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_secretsmanager_secret" "grafana_admin" {
  name        = "flask-api/grafana-admin"
  description = "Grafana admin username and password. Value is set manually with the AWS CLI, never by Terraform."

  lifecycle {
    prevent_destroy = true
  }
}
