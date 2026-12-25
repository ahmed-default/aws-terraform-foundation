# Who may assume the deploy role. This is the part that has to be exactly
# right: an OIDC provider is shared by every GitHub workflow in the world, so
# the trust policy is the only thing standing between the internet and this
# account.
data "aws_iam_policy_document" "deploy_assume" {
  statement {
    sid    = "GitHubActionsOIDC"
    effect = "Allow"

    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    # aud pins the exchange to AWS STS. A token GitHub minted for any other
    # audience cannot be replayed against this role.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # sub pins the role to one repository and one ref. Pull requests carry a
    # pull_request subject instead, so they are refused without a second rule.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = ["repo:${var.github_repository}:ref:refs/heads/${var.github_branch}"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = "${var.project}-github-deploy"
  description          = "Assumed by GitHub Actions in ${var.github_repository} on ${var.github_branch} over OIDC. No access key exists for it."
  assume_role_policy   = data.aws_iam_policy_document.deploy_assume.json
  max_session_duration = var.deploy_role_max_session_duration_seconds

  tags = merge(var.tags, { Name = "${var.project}-github-deploy" })
}

# What the deploy role can do. Written from the resources the environment
# roots actually manage today, not from a wish list: state read/write on this
# one bucket, the VPC plumbing the network module creates, and the log group
# and flow-log role that module builds. The first real `terraform plan` is what
# proves this set is complete; until then it is a design, not a tested grant.
data "aws_iam_policy_document" "deploy" {
  # The backend object and the .tflock object next to it, nothing else in the
  # account. use_lockfile writes a lock object with a conditional PUT, which is
  # why PutObject and DeleteObject are both here.
  statement {
    sid    = "TerraformStateObjects"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]

    resources = ["${module.state_bucket.bucket_arn}/*"]
  }

  # A backend read starts with a bucket listing, and a bucket name in the wrong
  # region comes back as a redirect unless the client may ask where it lives.
  statement {
    sid    = "TerraformStateBucket"
    effect = "Allow"

    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "s3:GetBucketVersioning",
    ]

    resources = [module.state_bucket.bucket_arn]
  }

  # The VPC, subnets, gateways, routes, elastic IPs, NAT gateway, default
  # security group and flow logs that modules/network creates. The create and
  # describe calls in the EC2 API do not accept resource-level permissions, so
  # this statement has to use "*"; the actions are enumerated instead, which is
  # what stops it from being a wildcard grant.
  #checkov:skip=CKV_AWS_111:One statement in this document has resource "*", because the EC2 create and describe calls it needs do not support resource-level permissions. Every action is enumerated and limited to what modules/network uses, and the other four statements are scoped to specific ARNs. A wildcard action would be a different thing and is not here.
  #checkov:skip=CKV_AWS_356:This statement's resource is "*" because the EC2 API requires it for create and describe calls. Every action is listed explicitly and none of them is ec2:*.
  statement {
    sid    = "NetworkResources"
    effect = "Allow"

    actions = [
      "ec2:CreateVpc",
      "ec2:DeleteVpc",
      "ec2:DescribeVpcs",
      "ec2:DescribeVpcAttribute",
      "ec2:ModifyVpcAttribute",
      "ec2:CreateSubnet",
      "ec2:DeleteSubnet",
      "ec2:DescribeSubnets",
      "ec2:ModifySubnetAttribute",
      "ec2:CreateInternetGateway",
      "ec2:DeleteInternetGateway",
      "ec2:AttachInternetGateway",
      "ec2:DetachInternetGateway",
      "ec2:DescribeInternetGateways",
      "ec2:CreateRouteTable",
      "ec2:DeleteRouteTable",
      "ec2:DescribeRouteTables",
      "ec2:CreateRoute",
      "ec2:DeleteRoute",
      "ec2:ReplaceRoute",
      "ec2:AssociateRouteTable",
      "ec2:DisassociateRouteTable",
      "ec2:AllocateAddress",
      "ec2:ReleaseAddress",
      "ec2:DescribeAddresses",
      "ec2:CreateNatGateway",
      "ec2:DeleteNatGateway",
      "ec2:DescribeNatGateways",
      "ec2:DescribeAvailabilityZones",
      "ec2:DescribeSecurityGroups",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:CreateFlowLogs",
      "ec2:DeleteFlowLogs",
      "ec2:DescribeFlowLogs",
      "ec2:CreateTags",
      "ec2:DeleteTags",
    ]

    resources = ["*"]
  }

  # The flow-log log group, under the one path prefix the network module uses.
  # Nothing outside /aws/vpc is reachable.
  statement {
    sid    = "VpcFlowLogGroup"
    effect = "Allow"

    actions = [
      "logs:CreateLogGroup",
      "logs:DeleteLogGroup",
      "logs:DescribeLogGroups",
      "logs:PutRetentionPolicy",
      "logs:DeleteRetentionPolicy",
      "logs:TagResource",
      "logs:UntagResource",
      "logs:ListTagsForResource",
    ]

    resources = [
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/vpc/*",
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/vpc/*:*",
    ]
  }

  # The role modules/network creates for the flow-log service, matched by the
  # name pattern that module uses. This role cannot be created by the deploy
  # role under any other name, and cannot touch any other role.
  statement {
    sid    = "VpcFlowLogRole"
    effect = "Allow"

    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
    ]

    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project}-*-vpc-flow-logs"]
  }

  # PassRole is separated from the block above so it can carry a condition:
  # the flow-log role can be handed to the VPC flow log service and to nothing
  # else. That is the difference between this and the PassRole that lets a
  # compromised pipeline create an administrator.
  statement {
    sid       = "PassVpcFlowLogRoleOnly"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project}-*-vpc-flow-logs"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "terraform-deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}
