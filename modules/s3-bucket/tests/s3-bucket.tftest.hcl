# Unit tests for the s3-bucket module, run with a mocked AWS provider: no
# account, no credentials, no network, no spend.
#
# The plan job checks the bucket that bootstrap/ creates, but it can only check
# the shape bootstrap/ uses: the default SSE-S3 bucket with no access logging.
# This file covers the branches no root exercises (a customer-managed key, an
# access-log bucket) and the input validation in front of them.
#
# A mock replaces the provider, so nothing here proves AWS accepts any of it.
# The bootstrap-mock-apply job reads the real settings back from the mock; this
# file proves the module picks the right settings for a given input.

mock_provider "aws" {}

# The bucket policy is rendered through the provider's policy-document data
# source, which a mock answers with a random string. That string is replaced
# here so the provider's policy validation accepts it. The content is not what
# this file tests: assert-bootstrap-applied.py reads the rendered policy.
override_data {
  target = data.aws_iam_policy_document.deny_insecure_transport
  values = {
    json = jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = "*"
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }]
    })
  }
}

variables {
  bucket_name = "platform-tfstate-test-eu-west-1"
}

# The default bucket, which is the one bootstrap/ builds for state.
run "defaults_are_the_hardened_state_bucket" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.this.versioning_configuration[0].status == "Enabled"
    error_message = "versioning is the undo button for a bad apply and cannot be added for versions never written: it must be on by default"
  }

  assert {
    condition = (
      aws_s3_bucket_public_access_block.this.block_public_acls &&
      aws_s3_bucket_public_access_block.this.block_public_policy &&
      aws_s3_bucket_public_access_block.this.ignore_public_acls &&
      aws_s3_bucket_public_access_block.this.restrict_public_buckets
    )
    error_message = "all four public-access switches must be on"
  }

  assert {
    condition = length([
      for r in aws_s3_bucket_ownership_controls.this.rule :
      r if r.object_ownership == "BucketOwnerEnforced"
    ]) == 1
    error_message = "ACLs must be off, so the bucket owner always owns what is written to it"
  }

  assert {
    condition = length([
      for r in aws_s3_bucket_server_side_encryption_configuration.this.rule :
      r if r.apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    ]) == 1
    error_message = "the default encryption is SSE-S3: encrypted at rest and free"
  }

  assert {
    condition     = aws_s3_bucket.this.force_destroy == false
    error_message = "force_destroy must stay false: a state bucket that vanishes takes the only copy of the state with it"
  }

  assert {
    condition = length([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule :
      r
      if r.noncurrent_version_expiration[0].noncurrent_days == 90 && r.abort_incomplete_multipart_upload[0].days_after_initiation == 7 && r.status == "Enabled"
    ]) == 1
    error_message = "old versions are kept for a quarter and stuck uploads are aborted after a week"
  }

  assert {
    condition     = length(aws_s3_bucket_logging.this) == 0
    error_message = "access logging needs a second bucket, so it stays off until one is named"
  }
}

# A customer-managed key changes three things and nothing else. This branch is
# not exercised by any root: bootstrap/ leaves the key null unless one is
# passed in, and nothing in the repo passes one.
run "a_kms_key_switches_encryption_and_enables_the_bucket_key" {
  command = plan

  variables {
    kms_key_arn = "arn:aws:kms:eu-west-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  }

  assert {
    condition = length([
      for r in aws_s3_bucket_server_side_encryption_configuration.this.rule :
      r if r.apply_server_side_encryption_by_default[0].sse_algorithm == "aws:kms"
    ]) == 1
    error_message = "supplying a key should switch the default encryption to SSE-KMS"
  }

  assert {
    condition = length([
      for r in aws_s3_bucket_server_side_encryption_configuration.this.rule :
      r if r.apply_server_side_encryption_by_default[0].kms_master_key_id == var.kms_key_arn
    ]) == 1
    error_message = "the key that was passed in should be the key the bucket uses"
  }

  assert {
    condition = length([
      for r in aws_s3_bucket_server_side_encryption_configuration.this.rule :
      r if r.bucket_key_enabled == true
    ]) == 1
    error_message = "with a customer-managed key, the bucket key cuts KMS calls and their cost, so it should be on"
  }

  assert {
    condition     = aws_s3_bucket.this.force_destroy == false && aws_s3_bucket_versioning.this.versioning_configuration[0].status == "Enabled"
    error_message = "a key must not change versioning or force_destroy"
  }
}

run "an_access_log_bucket_turns_logging_on" {
  command = plan

  variables {
    access_log_bucket = "platform-access-logs"
  }

  assert {
    condition     = length(aws_s3_bucket_logging.this) == 1
    error_message = "naming an access-log bucket should create the logging configuration"
  }

  assert {
    condition     = aws_s3_bucket_logging.this[0].target_bucket == "platform-access-logs"
    error_message = "logs should go to the bucket that was named"
  }

  assert {
    condition     = aws_s3_bucket_logging.this[0].target_prefix == "platform-tfstate-test-eu-west-1/"
    error_message = "the prefix should be the bucket's own name, so one log bucket can serve several source buckets"
  }
}

run "rejects_a_bucket_name_that_aws_would_refuse" {
  command = plan

  variables {
    bucket_name = "Platform_TFState"
  }

  expect_failures = [var.bucket_name]
}

run "rejects_a_noncurrent_retention_longer_than_ten_years" {
  command = plan

  variables {
    noncurrent_version_expiration_days = 3651
  }

  expect_failures = [var.noncurrent_version_expiration_days]
}

run "rejects_a_key_that_is_not_a_key_arn" {
  command = plan

  variables {
    kms_key_arn = "11111111-2222-3333-4444-555555555555"
  }

  expect_failures = [var.kms_key_arn]
}

run "rejects_an_access_log_bucket_name_that_aws_would_refuse" {
  command = plan

  variables {
    access_log_bucket = "Platform Access Logs"
  }

  expect_failures = [var.access_log_bucket]
}
