#!/usr/bin/env bash
#
# The assertions the plan job makes about a plan.
#
# `terraform plan` exiting 0 only says Terraform could build a graph. This
# script says the graph is the one this repository claims: how many resources,
# whether the expensive switch is off where it should be, and whether the
# security defaults the README lists are actually in the plan.
#
# Every check counts offending resources rather than asserting a shape, so a
# failure names the resource type that is wrong instead of "assertion failed".
#
#   terraform show -json tfplan > plan.json
#   scripts/assert-plan.sh envs/dev --plan plan.json --resources 17 --nat 0
#
set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
usage: scripts/assert-plan.sh <root> --plan <plan.json> --resources <n> --nat <n>

  <root>        label for the messages, e.g. envs/dev
  --plan        JSON from `terraform show -json tfplan`
  --resources   exact number of resources the plan must create
  --nat         exact number of NAT gateways the plan must create
USAGE
  exit 2
}

root=""
plan=""
want_resources=""
want_nat=""

while [ $# -gt 0 ]; do
  case "$1" in
    --plan) plan="${2:-}"; shift 2 ;;
    --resources) want_resources="${2:-}"; shift 2 ;;
    --nat) want_nat="${2:-}"; shift 2 ;;
    -h | --help) usage ;;
    -*) echo "unknown flag: $1" >&2; usage ;;
    *)
      root="$1"
      shift
      ;;
  esac
done

[ -n "$root" ] && [ -n "$plan" ] && [ -n "$want_resources" ] && [ -n "$want_nat" ] || usage
[ -f "$plan" ] || { echo "no plan file at $plan" >&2; exit 2; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }

failures=0
checks=0

fail() {
  printf 'FAIL  %s\n' "$1" >&2
  failures=$((failures + 1))
  checks=$((checks + 1))
}

ok() {
  printf 'ok    %s\n' "$1"
  checks=$((checks + 1))
}

# Only resources Terraform manages: data sources are read, not created.
managed='.resource_changes[] | select(.mode=="managed")'

count() { jq -r "[${managed} | $1] | length" "$plan"; }

# check <label> <jq filter> — the filter selects resources that must not exist.
check() {
  local label="$1" filter="$2" offenders
  offenders=$(count "$filter")
  if [ "$offenders" -eq 0 ]; then
    ok "$label"
  else
    fail "$label: $offenders resource(s)"
  fi
}

# A plan that errored or stopped early is not a plan.
if [ "$(jq -r '.errored == false and .complete == true' "$plan")" = "true" ]; then
  ok "the plan is complete and error-free"
else
  fail "the plan is incomplete or errored"
fi

creates=$(count 'select(true)')
nat=$(count 'select(.type == "aws_nat_gateway")')

if [ "$creates" -eq "$want_resources" ]; then
  ok "creates exactly $want_resources resources"
else
  fail "creates $creates resources, expected $want_resources"
fi

if [ "$nat" -eq "$want_nat" ]; then
  ok "creates $want_nat NAT gateway(s)"
else
  fail "creates $nat NAT gateway(s), expected $want_nat"
fi

# The plan is built from nothing, so every change is a create. An update, a
# destroy or a replace here means the plan is not describing this tree.
check "nothing is updated, destroyed or replaced" \
  'select(.change.actions != ["create"])'

# The state bucket, and anything else the module builds, has to be
# undestroyable-with-its-contents, versioned, private and encrypted.
check "no bucket can be deleted together with its objects" \
  'select(.type == "aws_s3_bucket") | select(.change.after.force_destroy == true)'

check "every bucket blocks public access on all four switches" \
  'select(.type == "aws_s3_bucket_public_access_block")
   | select([(.change.after.block_public_acls == true),
             (.change.after.block_public_policy == true),
             (.change.after.ignore_public_acls == true),
             (.change.after.restrict_public_buckets == true)] | all | not)'

check "every bucket has versioning on" \
  'select(.type == "aws_s3_bucket_versioning")
   | select([.change.after.versioning_configuration[]?.status] | any(. == "Enabled") | not)'

check "every bucket enforces bucket ownership, so ACLs are off" \
  'select(.type == "aws_s3_bucket_ownership_controls")
   | select([.change.after.rule[]?.object_ownership] | any(. == "BucketOwnerEnforced") | not)'

check "every bucket encrypts by default with SSE-S3 or SSE-KMS" \
  'select(.type == "aws_s3_bucket_server_side_encryption_configuration")
   | select([.change.after.rule[]?.apply_server_side_encryption_by_default[]?.sse_algorithm]
            | any(. == "AES256" or . == "aws:kms") | not)'

check "every bucket keeps noncurrent versions for a while" \
  'select(.type == "aws_s3_bucket_lifecycle_configuration")
   | select([.change.after.rule[]? | select(.status == "Enabled") | .noncurrent_version_expiration[]?] | length == 0)'

check "no bucket carries an ACL resource" \
  'select(.type == "aws_s3_bucket_acl")'

# Network: public subnets that do not hand out public IPs, and a default
# security group with nothing in it.
check "no subnet hands out public IPs on launch" \
  'select(.type == "aws_subnet") | select(.change.after.map_public_ip_on_launch == true)'

check "the default security group has no ingress or egress rules" \
  'select(.type == "aws_default_security_group")
   | select(([.change.after.ingress[]?] | length) > 0 or ([.change.after.egress[]?] | length) > 0)'

check "flow logs cover all traffic and go to CloudWatch" \
  'select(.type == "aws_flow_log")
   | select(.change.after.traffic_type != "ALL" or .change.after.log_destination_type != "cloud-watch-logs")'

check "every log group has a retention set" \
  'select(.type == "aws_cloudwatch_log_group")
   | select((.change.after.retention_in_days // 0) < 1)'

# The OIDC provider is what turns a GitHub token into AWS credentials, so the
# values it is created with matter: GitHub's URL, AWS STS as the audience, and
# no thumbprint pinned from a blog post.
check "the OIDC provider is GitHub's, for AWS STS, with no pinned thumbprint" \
  'select(.type == "aws_iam_openid_connect_provider")
   | select(.change.after.url != "https://token.actions.githubusercontent.com"
            or ([.change.after.client_id_list[]?] | index("sts.amazonaws.com") | not)
            or ([.change.after.thumbprint_list[]?] | length) > 0)'

check "no IAM user or access key exists anywhere in the plan" \
  'select(.type == "aws_iam_user" or .type == "aws_iam_access_key")'

failed_checks=$(jq -r '[.checks[]? | select(.status == "fail")] | length' "$plan")
if [ "$failed_checks" -eq 0 ]; then
  ok "no check block failed"
else
  fail "$failed_checks check block(s) failed"
fi

inventory=$(jq -r '[.resource_changes[] | select(.mode=="managed") | .type]
                   | group_by(.) | map("\(.[0])=\(length)") | join(" ")' "$plan")

echo
echo "--- $root: $creates resources, $nat NAT gateway(s) ---"
echo "$inventory"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### $root"
    echo
    echo "| | |"
    echo "| --- | --- |"
    echo "| resources to add | $creates |"
    echo "| NAT gateways | $nat |"
    echo "| assertions | $((checks - failures)) of $checks passed |"
    echo
    echo '```'
    echo "$inventory"
    echo '```'
  } >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$failures" -ne 0 ]; then
  echo
  echo "$root: $failures of $checks assertions failed" >&2
  exit 1
fi

echo
echo "$root: all $checks assertions passed"
