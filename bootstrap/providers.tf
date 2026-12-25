provider "aws" {
  region = var.aws_region

  # Same rule as the environment roots: no access keys in the file. This root
  # is run by a human once per account, with an SSO profile or an existing
  # administrator session, and never by CI. CI assumes the role this root
  # creates; it does not get the credentials that create it.
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Component = "bootstrap"
    }
  }
}
