#!/usr/bin/env python3
"""Check what the mock AWS endpoint actually received from bootstrap/.

A plan cannot show these documents. The trust policy, the inline deploy policy
and the bucket policy are all computed during apply, so the plan carries them
as "known after apply" and there is nothing to inspect: the plan job can prove
the role is created, not who is allowed to assume it.

So this runs `bootstrap/` against the local mock and then reads the result back
over the AWS API, which turns "the trust policy pins this repository and this
branch" from a claim about a .tf file into a check of the rendered document.

It refuses to point anywhere but localhost, because the same checks against a
real account would create real resources.

    python3 scripts/assert-bootstrap-applied.py \
        --endpoint http://localhost:4566 \
        --bucket platform-tfstate-000000000000-eu-west-1 \
        --repository ahmed-default/aws-terraform-foundation \
        --branch main
"""

import argparse
import json
import sys
import urllib.parse

import boto3

OIDC_HOST = "token.actions.githubusercontent.com"
FLOW_LOG_SERVICE = "vpc-flow-logs.amazonaws.com"

failures = []
checks = 0


def check(label, condition, detail=""):
    global checks
    checks += 1
    if condition:
        print(f"ok    {label}")
    else:
        print(f"FAIL  {label}" + (f": {detail}" if detail else ""))
        failures.append(label)


def as_document(value):
    """Policy documents come back as a dict, or as a URL-encoded JSON string."""
    if isinstance(value, dict):
        return value
    if isinstance(value, str):
        text = urllib.parse.unquote(value)
        try:
            return json.loads(text)
        except json.JSONDecodeError:
            return json.loads(value)
    return {}


def actions_of(statement):
    action = statement.get("Action", [])
    return [action] if isinstance(action, str) else list(action)


def resources_of(statement):
    resource = statement.get("Resource", [])
    return [resource] if isinstance(resource, str) else list(resource)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--endpoint", required=True, help="mock endpoint, localhost only")
    parser.add_argument("--region", default="eu-west-1")
    parser.add_argument("--bucket", required=True, help="state bucket name bootstrap created")
    parser.add_argument("--repository", required=True, help="owner/name the role must be pinned to")
    parser.add_argument("--branch", default="main")
    parser.add_argument("--role", default="", help="deploy role name; discovered when empty")
    parser.add_argument("--max-session-duration", type=int, default=3600)
    args = parser.parse_args()

    host = urllib.parse.urlparse(args.endpoint).hostname
    if host not in {"localhost", "127.0.0.1", "::1"}:
        print(f"refusing to run against {args.endpoint}: this script only reads a local mock", file=sys.stderr)
        return 2

    client_kwargs = dict(
        endpoint_url=args.endpoint,
        region_name=args.region,
        aws_access_key_id="test",
        aws_secret_access_key="test",
    )
    iam = boto3.client("iam", **client_kwargs)
    s3 = boto3.client("s3", **client_kwargs)

    # ---- the deploy role -------------------------------------------------
    roles = [r for r in iam.list_roles()["Roles"] if r["RoleName"].endswith("-github-deploy")]
    check("bootstrap created exactly one deploy role", len(roles) == 1, f"found {len(roles)}")
    if not roles:
        return 1

    role = roles[0]
    role_name = args.role or role["RoleName"]
    role = iam.get_role(RoleName=role_name)["Role"]

    check(
        f"the deploy role's session is capped at {args.max_session_duration}s",
        role["MaxSessionDuration"] == args.max_session_duration,
        str(role["MaxSessionDuration"]),
    )

    trust = as_document(role["AssumeRolePolicyDocument"])
    statements = trust.get("Statement", [])
    check("the trust policy has exactly one statement", len(statements) == 1, f"found {len(statements)}")

    if statements:
        statement = statements[0]
        expected_sub = f"repo:{args.repository}:ref:refs/heads/{args.branch}"
        conditions = statement.get("Condition", {}).get("StringEquals", {})

        check(
            "it allows only sts:AssumeRoleWithWebIdentity",
            actions_of(statement) == ["sts:AssumeRoleWithWebIdentity"],
            str(actions_of(statement)),
        )
        check("it is an Allow", statement.get("Effect") == "Allow", str(statement.get("Effect")))

        federated = statement.get("Principal", {}).get("Federated", [])
        federated = [federated] if isinstance(federated, str) else federated
        providers = iam.list_open_id_connect_providers()["OpenIDConnectProviderList"]
        provider_arns = [p["Arn"] for p in providers]
        check(
            "it trusts the GitHub OIDC provider and nothing else",
            len(federated) == 1 and federated[0] in provider_arns,
            f"{federated} vs {provider_arns}",
        )

        check(
            "the audience is pinned to AWS STS",
            conditions.get(f"{OIDC_HOST}:aud") == "sts.amazonaws.com",
            str(conditions.get(f"{OIDC_HOST}:aud")),
        )
        check(
            f"the subject is pinned to {expected_sub}",
            conditions.get(f"{OIDC_HOST}:sub") == expected_sub,
            str(conditions.get(f"{OIDC_HOST}:sub")),
        )
        check(
            "the subject has no wildcard, so no other repository or branch matches",
            "*" not in str(conditions.get(f"{OIDC_HOST}:sub", "*")),
            str(conditions.get(f"{OIDC_HOST}:sub")),
        )

    # ---- the inline deploy policy ----------------------------------------
    policy_names = iam.list_role_policies(RoleName=role_name)["PolicyNames"]
    check("the deploy role has exactly one inline policy", len(policy_names) == 1, str(policy_names))
    check(
        "no managed policy is attached to it",
        iam.list_attached_role_policies(RoleName=role_name)["AttachedPolicies"] == [],
    )

    if policy_names:
        document = as_document(
            iam.get_role_policy(RoleName=role_name, PolicyName=policy_names[0])["PolicyDocument"]
        )
        deploy = document.get("Statement", [])
        all_actions = [action for statement in deploy for action in actions_of(statement)]
        star_resources = [s for s in deploy if "*" in resources_of(s)]
        pass_role = [s for s in deploy if "iam:PassRole" in actions_of(s)]

        check("every statement is an Allow", all(s.get("Effect") == "Allow" for s in deploy))
        check("no statement grants the wildcard action", "*" not in all_actions)
        check(
            "no action is a wildcard, so nothing is granted by prefix",
            not any("*" in action for action in all_actions),
            str([a for a in all_actions if "*" in a]),
        )
        check(
            "resource * is used only by the EC2 calls that force it",
            all(all(a.startswith("ec2:") for a in actions_of(s)) for s in star_resources),
            str([[a for a in actions_of(s)] for s in star_resources]),
        )
        check("exactly one statement grants iam:PassRole", len(pass_role) == 1, f"found {len(pass_role)}")

        if len(pass_role) == 1:
            statement = pass_role[0]
            condition = statement.get("Condition", {}).get("StringEquals", {})
            check(
                f"PassRole only hands the role to {FLOW_LOG_SERVICE}",
                condition.get("iam:PassedToService") == FLOW_LOG_SERVICE,
                str(condition),
            )
            check(
                "PassRole names a role pattern, not the whole account",
                all(r != "*" and ":role/" in r for r in resources_of(statement)),
                str(resources_of(statement)),
            )

        state_resources = [
            resource
            for statement in deploy
            for resource in resources_of(statement)
            if actions_of(statement)[0].startswith("s3:")
        ]
        check(
            "every S3 permission is scoped to the state bucket",
            all(resource.startswith(f"arn:aws:s3:::{args.bucket}") for resource in state_resources),
            str(state_resources),
        )

    # ---- the OIDC provider ----------------------------------------------
    providers = iam.list_open_id_connect_providers()["OpenIDConnectProviderList"]
    check("bootstrap created exactly one OIDC provider", len(providers) == 1, f"found {len(providers)}")

    if providers:
        provider = iam.get_open_id_connect_provider(OpenIDConnectProviderArn=providers[0]["Arn"])
        check("its URL is GitHub's", provider["Url"] == OIDC_HOST, provider["Url"])
        check(
            "its only audience is AWS STS",
            provider["ClientIDList"] == ["sts.amazonaws.com"],
            str(provider["ClientIDList"]),
        )
        check(
            "it pins no thumbprint, so AWS derives one",
            provider.get("ThumbprintList", []) == [],
            str(provider.get("ThumbprintList")),
        )

    # ---- the state bucket, read back from the mock -----------------------
    check(
        "the state bucket has versioning on",
        s3.get_bucket_versioning(Bucket=args.bucket).get("Status") == "Enabled",
    )

    access_block = s3.get_public_access_block(Bucket=args.bucket)["PublicAccessBlockConfiguration"]
    check(
        "the state bucket blocks public access on all four switches",
        all(
            access_block.get(key) is True
            for key in (
                "BlockPublicAcls",
                "IgnorePublicAcls",
                "BlockPublicPolicy",
                "RestrictPublicBuckets",
            )
        ),
        str(access_block),
    )

    ownership = s3.get_bucket_ownership_controls(Bucket=args.bucket)["OwnershipControls"]["Rules"]
    check(
        "the state bucket enforces bucket ownership, so ACLs are off",
        any(rule.get("ObjectOwnership") == "BucketOwnerEnforced" for rule in ownership),
        str(ownership),
    )

    encryption = s3.get_bucket_encryption(Bucket=args.bucket)["ServerSideEncryptionConfiguration"]["Rules"]
    algorithms = [
        rule.get("ApplyServerSideEncryptionByDefault", {}).get("SSEAlgorithm") for rule in encryption
    ]
    check(
        "the state bucket encrypts by default",
        any(algorithm in {"AES256", "aws:kms"} for algorithm in algorithms),
        str(algorithms),
    )

    lifecycle = s3.get_bucket_lifecycle_configuration(Bucket=args.bucket)["Rules"]
    check(
        "the state bucket keeps noncurrent versions",
        any(rule.get("NoncurrentVersionExpiration", {}).get("NoncurrentDays", 0) > 0 for rule in lifecycle),
        str(lifecycle),
    )

    bucket_policy = as_document(json.loads(s3.get_bucket_policy(Bucket=args.bucket)["Policy"]))
    bucket_statements = bucket_policy.get("Statement", [])
    check(
        "the bucket policy only denies: it cannot grant access",
        bool(bucket_statements) and all(s.get("Effect") == "Deny" for s in bucket_statements),
        str([s.get("Effect") for s in bucket_statements]),
    )

    # ---- no long-lived credentials ---------------------------------------
    check("no IAM user was created", iam.list_users()["Users"] == [])

    print()
    if failures:
        print(f"{failures.__len__()} of {checks} assertions failed: {failures}", file=sys.stderr)
        return 1
    print(f"all {checks} assertions passed against the mock")
    return 0


if __name__ == "__main__":
    sys.exit(main())
