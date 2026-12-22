provider "aws" {
  region = var.aws_region

  # No access keys here on purpose. Locally the provider uses an SSO profile;
  # in CI it uses the OIDC role in bootstrap/. Nothing is committed.
  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
