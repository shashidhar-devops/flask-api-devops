terraform {
  backend "s3" {
    bucket       = "flask-api-tfstate-253264393553"
    key          = "flask-api/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    encrypt      = true
  }
}
