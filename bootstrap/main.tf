locals {
  github_oidc_host = "token.actions.githubusercontent.com"
}

data "aws_caller_identity" "current" {}

# The bucket every environment root points its backend at, built from the same
# module those roots document. One definition of "a state bucket" in the repo,
# so bootstrap cannot drift away from what modules/s3-bucket guarantees.
module "state_bucket" {
  source = "../modules/s3-bucket"

  bucket_name = var.state_bucket_name
  kms_key_arn = var.state_bucket_kms_key_arn

  # Never true here. Destroying this bucket destroys every environment's state
  # with it, and force_destroy exists for buckets you mean to throw away.
  force_destroy = false

  tags = merge(var.tags, { Purpose = "terraform-state" })
}

# GitHub's OIDC identity provider, once per account. This is the piece that
# lets a workflow trade a short-lived token signed by GitHub for AWS
# credentials, so there is no long-lived access key to leak or rotate.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.github_oidc_host}"
  client_id_list = ["sts.amazonaws.com"]

  # No thumbprint_list, on purpose. AWS derives the thumbprint for GitHub's
  # well-known provider itself. A thumbprint copied from a blog post or from
  # memory is a value nothing in this repository can check, and it silently
  # goes stale when GitHub rotates its certificate chain.
  tags = merge(var.tags, { Name = "${var.project}-github-oidc" })
}
