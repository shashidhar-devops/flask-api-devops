provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project   = "flask-api"
      ManagedBy = "terraform"
    }
  }
}
