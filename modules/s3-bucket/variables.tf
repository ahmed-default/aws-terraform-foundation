variable "bucket_name" {
  description = "Globally unique bucket name. For a Terraform state bucket the convention is <project>-tfstate-<account-id>-<region>."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be 3-63 chars of lowercase letters, digits, dots and hyphens, starting and ending with a letter or digit."
  }
}

variable "force_destroy" {
  description = "Delete the bucket together with its objects when the bucket resource is destroyed. Left false on purpose: a state bucket that disappears takes the only copy of the state with it."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "Customer-managed KMS key for default encryption. When null the bucket uses SSE-S3 (AES256), which is free; a CMK adds a monthly key charge plus per-request cost, so it is opt-in."
  type        = string
  default     = null

  validation {
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/.+$", var.kms_key_arn))
    error_message = "kms_key_arn must be null or a KMS key ARN (arn:aws:kms:<region>:<account-id>:key/<key-id>)."
  }
}

variable "access_log_bucket" {
  description = "Name of an existing bucket that receives S3 server access logs. Null disables access logging: it needs a second bucket, and a state bucket's access pattern is already visible in CloudTrail data events when those are enabled."
  type        = string
  default     = null

  validation {
    condition     = var.access_log_bucket == null || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.access_log_bucket))
    error_message = "access_log_bucket must be null or a valid bucket name."
  }
}

variable "noncurrent_version_expiration_days" {
  description = "How long noncurrent object versions are kept before they expire. Old state versions are the cheap undo button for a bad apply, so they are kept for a quarter by default."
  type        = number
  default     = 90

  validation {
    condition     = var.noncurrent_version_expiration_days >= 1 && var.noncurrent_version_expiration_days <= 3650
    error_message = "noncurrent_version_expiration_days must be between 1 and 3650."
  }
}

variable "abort_incomplete_multipart_upload_days" {
  description = "Days after which an incomplete multipart upload is aborted and its parts are deleted. Terraform state writes are small, but a stuck upload still bills for the parts it left behind."
  type        = number
  default     = 7

  validation {
    condition     = var.abort_incomplete_multipart_upload_days >= 1 && var.abort_incomplete_multipart_upload_days <= 365
    error_message = "abort_incomplete_multipart_upload_days must be between 1 and 365."
  }
}

variable "tags" {
  description = "Extra tags applied to every resource."
  type        = map(string)
  default     = {}
}
