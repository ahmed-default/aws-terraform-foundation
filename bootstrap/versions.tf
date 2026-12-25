terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # No backend block, on purpose. This root creates the bucket that the
  # environment roots keep their state in, so it cannot keep its own state
  # there: the first run would need the bucket to exist before it exists.
  # Its state is small and lives on the operator's machine, kept out of git by
  # the *.tfstate rules in ../.gitignore. Copy it somewhere safe after the
  # first apply; losing it means re-importing two resources, not rebuilding an
  # environment.
}
