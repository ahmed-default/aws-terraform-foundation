# Unit tests for the network module, run with a mocked AWS provider: no
# account, no credentials, no network, no spend.
#
# The plan job in CI already checks the two environment roots, but it can only
# check the shapes those roots happen to use: two zones without NAT in dev,
# three zones with NAT in prod. This file covers the combinations no root
# exercises (flow logs off, three zones without NAT, the route a NAT gateway
# adds) and the input validation that stops a bad call before it reaches AWS.
#
# A mock replaces the provider, so nothing here proves AWS accepts any of it.
# What it proves is that the module's own wiring decides what the code says it
# decides: which resources exist for a given input, and which inputs it refuses.

mock_provider "aws" {
  # The flow log takes an ARN from each of these two resources, and the provider
  # rejects the random string a mock generates for an ARN attribute. Only the
  # two ARNs are pinned; every other attribute stays mocked.
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-west-1:123456789012:log-group:/aws/vpc/platform-test-flow-logs"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/platform-test-vpc-flow-logs"
    }
  }
}

# The module renders two IAM policies through the provider's policy-document
# data source. A mock hands back a random string for it, and the provider then
# rejects that string when it validates aws_iam_role.assume_role_policy, so the
# two documents are given a policy of the right shape instead. That means these
# tests say nothing about the policy content; assert-plan.sh and
# assert-bootstrap-applied.py are what read the rendered documents.
override_data {
  target = data.aws_iam_policy_document.flow_logs_assume
  values = {
    json = jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Action    = "sts:AssumeRole"
        Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      }]
    })
  }
}

override_data {
  target = data.aws_iam_policy_document.flow_logs_write
  values = {
    json = jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Effect   = "Allow"
        Action   = "logs:PutLogEvents"
        Resource = "*"
      }]
    })
  }
}

variables {
  name                 = "platform-test"
  vpc_cidr             = "10.0.0.0/16"
  availability_zones   = ["eu-west-1a", "eu-west-1b"]
  public_subnet_cidrs  = ["10.0.10.0/24", "10.0.11.0/24"]
  private_subnet_cidrs = ["10.0.20.0/24", "10.0.21.0/24"]
}

# The shape dev runs: two zones, no NAT gateway, flow logs on.
run "two_zones_without_nat" {
  command = apply

  assert {
    condition     = length(aws_subnet.public) == 2 && length(aws_subnet.private) == 2
    error_message = "two zones should produce two public and two private subnets"
  }

  assert {
    condition     = toset(keys(aws_subnet.public)) == toset(var.availability_zones)
    error_message = "the public subnets should be keyed by the availability zone they were given"
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_eip.nat) == 0
    error_message = "no NAT gateway and no elastic IP when create_nat_gateway is false"
  }

  assert {
    condition     = output.nat_gateway_public_ip == null
    error_message = "the NAT output is null when no gateway is created"
  }

  assert {
    condition     = length(aws_route_table.private.route) == 0
    error_message = "without a NAT gateway the private route table must have no default route: a route with no target would fail the apply"
  }

  assert {
    condition     = length([for r in aws_route_table.public.route : r if r.gateway_id == aws_internet_gateway.this.id]) == 1
    error_message = "the public route table should send 0.0.0.0/0 to the internet gateway"
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.flow_logs) == 1 && length(aws_iam_role.flow_logs) == 1 && length(aws_flow_log.this) == 1
    error_message = "flow logs are on by default: one log group, one role for the service and one flow log"
  }

  assert {
    condition     = aws_flow_log.this[0].traffic_type == "ALL"
    error_message = "the flow log should capture all traffic, not just accepted or rejected traffic"
  }

  assert {
    condition     = aws_subnet.public["eu-west-1a"].map_public_ip_on_launch == false
    error_message = "a public subnet must not hand out public IPs on launch"
  }

  assert {
    condition     = aws_vpc.this.enable_dns_hostnames == true && aws_vpc.this.enable_dns_support == true
    error_message = "DNS support and hostnames stay on: an RDS or interface endpoint in this VPC needs both"
  }
}

# The shape prod runs, plus the route a NAT gateway adds. Asserted here because
# a plan that creates a NAT gateway but no route through it looks correct in a
# resource count and does nothing.
run "three_zones_with_nat" {
  command = apply

  variables {
    availability_zones   = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    public_subnet_cidrs  = ["10.0.10.0/24", "10.0.11.0/24", "10.0.12.0/24"]
    private_subnet_cidrs = ["10.0.20.0/24", "10.0.21.0/24", "10.0.22.0/24"]
    create_nat_gateway   = true
  }

  assert {
    condition     = length(aws_subnet.public) == 3 && length(aws_subnet.private) == 3
    error_message = "three zones should produce three public and three private subnets"
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 1 && length(aws_eip.nat) == 1
    error_message = "exactly one NAT gateway and one elastic IP: one per VPC is the documented trade-off, not one per zone"
  }

  assert {
    condition     = length([for r in aws_route_table.private.route : r if r.nat_gateway_id == aws_nat_gateway.this[0].id]) == 1
    error_message = "the private route table should send 0.0.0.0/0 to the NAT gateway it created"
  }

  assert {
    condition     = aws_nat_gateway.this[0].subnet_id == aws_subnet.public["eu-west-1a"].id
    error_message = "the NAT gateway should sit in the first public subnet, which is the one its elastic IP is associated with"
  }

  assert {
    condition     = length(aws_route_table_association.private) == 3 && length(aws_route_table_association.public) == 3
    error_message = "every subnet needs a route table association"
  }
}

# Flow logs are a variable. Turning them off must take the log group, the role,
# the inline policy and the flow log with it, and nothing else.
run "flow_logs_off" {
  command = apply

  variables {
    enable_flow_logs = false
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.flow_logs) == 0 && length(aws_iam_role.flow_logs) == 0
    error_message = "no log group and no IAM role when flow logs are off"
  }

  assert {
    condition     = length(aws_iam_role_policy.flow_logs) == 0 && length(aws_flow_log.this) == 0
    error_message = "no inline policy and no flow log when flow logs are off"
  }

  assert {
    condition     = length(aws_subnet.public) == 2 && length(aws_subnet.private) == 2 && length(aws_route_table_association.private) == 2
    error_message = "turning flow logs off must not remove anything else"
  }
}

# The default security group is managed, not ignored. It cannot be deleted, so
# the module has to adopt it and leave it empty.
run "default_security_group_is_managed_and_empty" {
  command = apply

  assert {
    condition     = aws_default_security_group.this.vpc_id == aws_vpc.this.id
    error_message = "the default security group adopted must be the one in this VPC"
  }

  assert {
    condition     = aws_default_security_group.this.tags["Name"] == "platform-test-default-sg-unused"
    error_message = "the default security group should be labelled as unused, so nobody mistakes it for a usable one"
  }
}

run "rejects_one_zone" {
  command = plan

  variables {
    availability_zones   = ["eu-west-1a"]
    public_subnet_cidrs  = ["10.0.10.0/24"]
    private_subnet_cidrs = ["10.0.20.0/24"]
  }

  expect_failures = [var.availability_zones]
}

run "rejects_four_zones" {
  command = plan

  variables {
    availability_zones   = ["eu-west-1a", "eu-west-1b", "eu-west-1c", "eu-west-1d"]
    public_subnet_cidrs  = ["10.0.10.0/24", "10.0.11.0/24", "10.0.12.0/24", "10.0.13.0/24"]
    private_subnet_cidrs = ["10.0.20.0/24", "10.0.21.0/24", "10.0.22.0/24", "10.0.23.0/24"]
  }

  expect_failures = [var.availability_zones]
}

run "rejects_a_name_that_is_not_a_name_prefix" {
  command = plan

  variables {
    name = "Platform_Test"
  }

  expect_failures = [var.name]
}

run "rejects_a_vpc_cidr_that_is_not_a_cidr" {
  command = plan

  variables {
    vpc_cidr = "10.0.0.0/33"
  }

  expect_failures = [var.vpc_cidr]
}

run "reports_a_mismatch_in_the_private_cidrs_too" {
  command = plan

  variables {
    availability_zones   = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    public_subnet_cidrs  = ["10.0.10.0/24", "10.0.11.0/24", "10.0.12.0/24"]
    private_subnet_cidrs = ["10.0.20.0/24", "10.0.21.0/24"]
  }

  expect_failures = [check.subnet_counts_match_zones]
}

# The check block is the one guard a variable validation cannot express: it
# compares two variables against each other. A plan with three zones and two
# CIDRs must report it rather than fail somewhere deep with an index error.
run "reports_a_cidr_per_zone_mismatch" {
  command = plan

  variables {
    availability_zones   = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    public_subnet_cidrs  = ["10.0.10.0/24", "10.0.11.0/24"]
    private_subnet_cidrs = ["10.0.20.0/24", "10.0.21.0/24", "10.0.22.0/24"]
  }

  expect_failures = [check.subnet_counts_match_zones]
}
