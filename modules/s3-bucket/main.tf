locals {
  # SSE-KMS only when a customer-managed key is passed in. Everything else uses
  # SSE-S3, which is encrypted at rest and free.
  use_kms = var.kms_key_arn != null
}

# A hardened bucket, sized for Terraform state: versioned, encrypted, private,
# and with the ownership controls that turn off ACLs entirely.
resource "aws_s3_bucket" "this" {
  #checkov:skip=CKV_AWS_144:Cross-region replication needs a second bucket in another region plus storage and request cost on every write. That is a per-account DR decision, not a module default, and this project is zero-cost; versioning plus a Deny-only bucket policy is the recovery story here.
  #checkov:skip=CKV2_AWS_62:Event notifications need a consumer (SQS, SNS or Lambda) that bills. A state bucket has none, so wiring one would be decoration; bootstrap adds one when it has something to notify.
  bucket        = var.bucket_name
  force_destroy = var.force_destroy

  tags = merge(var.tags, { Name = var.bucket_name })
}

# State is only recoverable if old versions exist: `use_lockfile` and a bad
# apply are both undoable by reading a previous version, but only when
# versioning is on from the first write.
resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = local.use_kms ? "aws:kms" : "AES256"
      kms_master_key_id = var.kms_key_arn
    }

    # Only meaningful for KMS: it cuts the number of KMS calls (and their cost)
    # by using a per-bucket data key.
    bucket_key_enabled = local.use_kms ? true : null
  }
}

# All four switches on. The bucket policy below is the only thing that could
# make it public, and a Deny statement cannot.
resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ACLs off. Object ownership belongs to the bucket owner, so a cross-account
# writer cannot end up owning the object it wrote, and every policy decision
# goes through IAM or the bucket policy.
resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "state-history"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_expiration_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = var.abort_incomplete_multipart_upload_days
    }
  }
}

# Optional, because it needs a second bucket to write into.
resource "aws_s3_bucket_logging" "this" {
  count = var.access_log_bucket == null ? 0 : 1

  bucket        = aws_s3_bucket.this.id
  target_bucket = var.access_log_bucket
  target_prefix = "${var.bucket_name}/"
}

data "aws_iam_policy_document" "deny_insecure_transport" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.this.arn,
      "${aws_s3_bucket.this.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

# The bucket policy is a Deny only. It cannot grant access, so it is safe to
# attach next to the public access block; it only closes plain HTTP.
resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id
  policy = data.aws_iam_policy_document.deny_insecure_transport.json

  depends_on = [aws_s3_bucket_public_access_block.this]
}
