terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # Remote state lives in the S3 bucket created by ../../bootstrap, locked with
  # S3's own conditional writes (use_lockfile) so there is no DynamoDB table to
  # pay for or forget. The bucket name is per-account, so it is supplied at init
  # time with -backend-config instead of being hardcoded here.
  backend "s3" {
    key          = "prod/network.tfstate"
    encrypt      = true
    use_lockfile = true
    region       = "eu-west-1"
    bucket       = "REPLACE_WITH_STATE_BUCKET"
  }
    }
