output "state_bucket_name" {
  description = "Name of the state bucket. Pass it to terraform init as -backend-config=\"bucket=<this>\"."
  value       = module.state_bucket.bucket_id
}

output "state_bucket_arn" {
  description = "ARN of the state bucket."
  value       = module.state_bucket.bucket_arn
}

output "state_bucket_encryption" {
  description = "Server-side encryption algorithm on the state bucket: AES256 unless a customer-managed key was supplied."
  value       = module.state_bucket.encryption_algorithm
}

output "deploy_role_arn" {
  description = "ARN of the role a GitHub Actions run assumes through OIDC. Put it in the workflow's role-to-assume input; it is not a secret."
  value       = aws_iam_role.deploy.arn
}

output "github_oidc_provider_arn" {
  description = "ARN of the GitHub OIDC provider. One per account: a second bootstrap in the same account has to import this rather than create it again."
  value       = aws_iam_openid_connect_provider.github.arn
}

output "backend_config" {
  description = "The two -backend-config values every environment root needs, ready to paste."
  value       = "-backend-config=bucket=${module.state_bucket.bucket_id} -backend-config=region=${var.aws_region}"
}
