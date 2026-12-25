variable "project" {
  description = "Project name used in tags and resource names."
  type        = string
  default     = "platform"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 characters of lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "aws_region" {
  description = "Region the state bucket and the OIDC provider live in."
  type        = string
  default     = "eu-west-1"

  validation {
    condition     = can(regex("^[a-z]{2}(-gov|-iso[a-z]?)?-[a-z]+-[0-9]$", var.aws_region))
    error_message = "aws_region must look like an AWS region id, for example eu-west-1."
  }
}

variable "state_bucket_name" {
  description = "Globally unique name for the Terraform state bucket. The convention is <project>-tfstate-<account-id>-<region>. No default: a name that collides with another account's bucket fails the apply, and that is better than a name baked into the code."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.state_bucket_name))
    error_message = "state_bucket_name must be 3-63 characters of lowercase letters, digits, dots and hyphens, starting and ending with a letter or digit."
  }
}

variable "state_bucket_kms_key_arn" {
  description = "Optional customer-managed KMS key for the state bucket. Null keeps SSE-S3, which is encrypted at rest and free; a CMK bills monthly plus per request, so it stays opt-in."
  type        = string
  default     = null

  validation {
    condition     = var.state_bucket_kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/.+$", var.state_bucket_kms_key_arn))
    error_message = "state_bucket_kms_key_arn must be null or a KMS key ARN (arn:aws:kms:<region>:<account-id>:key/<key-id>)."
  }
}

variable "github_repository" {
  description = "GitHub repository allowed to assume the deploy role, as owner/name. The trust policy pins this exact value, so another repository in the same organization cannot assume it."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be owner/name, for example ahmed-default/aws-terraform-foundation."
  }
}

variable "github_branch" {
  description = "Branch the trust policy pins the deploy role to. Pull requests get no credentials: their subject claim is a different value and this condition rejects it."
  type        = string
  default     = "main"

  validation {
    condition     = can(regex("^[A-Za-z0-9._/-]+$", var.github_branch))
    error_message = "github_branch must be a plain branch name, without spaces or wildcards."
  }
}

variable "deploy_role_max_session_duration_seconds" {
  description = "Longest session a GitHub Actions run can hold the deploy role for. One hour is enough for this tree; a long apply that needs more has to raise this, and the trust policy still limits who can assume it."
  type        = number
  default     = 3600

  validation {
    condition     = var.deploy_role_max_session_duration_seconds >= 3600 && var.deploy_role_max_session_duration_seconds <= 43200
    error_message = "deploy_role_max_session_duration_seconds must be between 3600 (1 hour) and 43200 (12 hours), which is the range AWS accepts for a role."
  }
}

variable "tags" {
  description = "Extra tags applied to every resource."
  type        = map(string)
  default     = {}
}
