# aws-terraform-foundation

Production-shaped AWS infrastructure in Terraform: a modular VPC, a hardened S3
bucket module meant to hold the state the rest of the tree will use, two
environments from the same network module, remote state with locking, and a CI
pipeline that formats, validates, lints and security-scans every push.

**Nothing here has ever been applied to a real AWS account, and there are no AWS
credentials anywhere in the repo.** That is deliberate: the code is written and
validated locally, and the README says exactly which parts are proven and which
are not.

## What is verified and what is not

| Part | Status |
| --- | --- |
| `terraform fmt`, `terraform validate` on both environments | **Verified locally** with Terraform 1.17.3. |
| `tflint` with the AWS ruleset | **Verified locally**, zero findings. |
| `checkov` security scan | **Runs in CI** on every push (see the badge/run below). |
| Module wiring, variable validation, outputs | **Verified** by `validate` on the two environment roots and on each module directory. |
| `modules/s3-bucket` | **Validated, not applied.** It is its own entry in the `validate` matrix, so `terraform validate` checks it on every push, and `tflint` and `checkov` scan it with the rest of the tree. Two checkov checks are skipped on purpose (replication, event notifications) and the reasons are in the module. No bucket exists in any account. |
| `terraform plan` against AWS | **Not run.** A plan needs credentials or a local AWS endpoint; this project has neither. `validate` proves the configuration is coherent, not that AWS will accept it. |
| `terraform apply` | **Never run**, on purpose. |
| Remote state bucket and lock | **Designed, not created.** `modules/s3-bucket` describes the bucket and is validated in CI; `bootstrap/` (next session) will create it. Until then the backend block carries a placeholder name. |

The honest summary: this is code that is structurally sound and lint-clean, and
it has never touched an AWS API. A `plan` against a real account is the first
thing to run when credentials exist.

## Layout

```
.
├── modules/
│   ├── network/            reusable VPC module: subnets, IGW, optional NAT,
│   │                       route tables, flow logs, empty default SG
│   └── s3-bucket/          hardened bucket module: versioning, encryption,
│                           public access block, ACLs off, lifecycle, TLS-only
├── envs/
│   ├── dev/                dev root module: 2 AZs, no NAT (stays free)
│   └── prod/               prod root module: 3 AZs, NAT gateway
├── .github/workflows/      fmt, validate (roots and modules), tflint, checkov
├── .tflint.hcl             tflint config (terraform + aws rulesets)
└── .gitignore
```

Each environment is its own root module with its own state, its own variable
file and its own backend key. Nothing is shared by `-var-file` tricks, and prod
cannot be changed by a command aimed at dev.

## Design decisions

**One module, two environments.** `modules/network` knows nothing about
environments. The roots decide the availability zone list, the CIDRs and
whether to pay for NAT. That is what makes the module reusable instead of a copy
of the dev config.

**Availability zones are passed in, not looked up.** The module takes an
explicit `availability_zones` list instead of reading
`aws_availability_zones`, so adding a zone to the region cannot silently change
what a plan wants to build. A `check` block asserts one CIDR per zone, which
turns a mismatched list into a clear error instead of an index-out-of-range
failure deep in the module.

**NAT is a variable, not a default.** A NAT gateway bills hourly. Dev runs
without one, so its private subnets have no egress at all; prod pays for a
single NAT instead of one per AZ. That is a real trade-off: one NAT is a single
point of failure for prod egress, and the README says so instead of hiding it.

**The default security group is emptied, not ignored.** AWS creates a default SG
in every VPC that allows all traffic between its members. It cannot be deleted,
so the module manages it with no rules and labels it `default-sg-unused`.

**Public subnets do not auto-assign public IPs.** Instances that need one get an
EIP or an ALB explicitly. It is the difference between "public subnet" and
"everything in it is on the internet".

**Flow logs on by default.** VPC flow logs go to a CloudWatch log group with a
year of retention (the baseline checkov enforces; in a real account retention is
billed per GB stored) and an IAM role scoped to that one log group. The group
takes an optional `kms_key_arn` for a customer-managed key: CloudWatch already
encrypts log data at rest with a service-managed key, and a CMK adds a monthly
key charge, so it is opt-in instead of baked in.

**Remote state.** Each environment uses an S3 backend with `use_lockfile = true`,
so state is encrypted at rest, locked with S3 conditional writes, and versioned
by the bucket itself. No DynamoDB lock table to pay for or forget. The bucket
name is supplied at init time:

```bash
terraform init \
  -backend-config="bucket=my-tfstate-<account-id>-eu-west-1" \
  -backend-config="region=eu-west-1"
```

The bucket, its versioning, its public-access block and the GitHub OIDC deploy
role belong in a `bootstrap/` root that runs once per account. That is the next
piece of work, not something faked here.

**No static credentials.** The provider block has no `access_key`. Locally it
picks up an SSO profile; in CI it would assume a role through GitHub OIDC. No
secret is committed, and `.gitignore` keeps `*.tfstate`, plans and `secrets.tfvars`
out of the repo.

**The state bucket is a module, not a README instruction.** `modules/s3-bucket`
exists so the bucket that will hold state is described in code with defaults that
are safe for state, instead of being clicked together in the console:

- Versioning is always on. It is the undo button for a bad apply, and it cannot
  be added later for versions that were never written.
- Encryption defaults to SSE-S3, which is encrypted at rest and free. A
  customer-managed key is opt-in through `kms_key_arn`, because a CMK bills
  monthly plus per request.
- All four public-access-block switches are on, ACLs are off
  (`BucketOwnerEnforced`), and the only policy attached is a Deny on plain HTTP.
  A Deny cannot grant access, so it is safe next to the public access block.
- `force_destroy` defaults to false. A state bucket that vanishes takes the only
  copy of the state with it.
- Lifecycle keeps noncurrent versions for 90 days and aborts incomplete
  multipart uploads after 7.

Two checkov checks are skipped on the bucket, with the reason written next to the
resource: cross-region replication (`CKV_AWS_144`) needs a second bucket in
another region and costs storage and requests on every write, and event
notifications (`CKV2_AWS_62`) need a consumer that bills. Both are decisions for
the account, not for a zero-cost module. Everything else checkov tests here
passes, including the KMS check, which the module satisfies by construction when
a key is supplied.

## Run it locally

```bash
terraform fmt -recursive -check
cd envs/dev && terraform init -backend=false && terraform validate && cd ../..
cd envs/prod && terraform init -backend=false && terraform validate && cd ../..
for m in modules/*/; do (cd "$m" && terraform init -backend=false && terraform validate); done
tflint --init && tflint --recursive
```

That is the whole local loop today: it needs no AWS account. `terraform plan`
will fail without credentials, by design, and the README does not pretend
otherwise.

## CI

Every push runs four jobs: `fmt` (`terraform fmt -check`), `validate` (one
matrix entry per root and per module: `envs/dev`, `envs/prod`, `modules/network`,
`modules/s3-bucket`, each with `init -backend=false` then `validate`), `tflint`
(with the terraform and aws rulesets from `.tflint.hcl`) and `checkov`. None of
them need an AWS credential, so the pipeline is honest about what it can prove.

The `tflint` job passes the workflow's own `GITHUB_TOKEN` to the tflint steps,
because `tflint --init` downloads the ruleset plugins from the GitHub API and the
anonymous rate limit is easy to hit on a shared runner.

## Roadmap

1. `bootstrap/`: creates the bucket that `modules/s3-bucket` describes, then the
   OIDC provider and a deploy role trusted only for this repository and branch.
2. `terraform test` with mocked providers, so plan/apply logic is exercised
   without an account.
3. An application tier module (ALB + ASG or ECS) consuming the network outputs,
   plus least-privilege IAM for it.
