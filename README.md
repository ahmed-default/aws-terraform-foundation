# aws-terraform-foundation

Production-shaped AWS infrastructure in Terraform: a modular VPC, two
environments from the same module, remote state with locking, and a CI pipeline
that formats, validates, lints and security-scans every push.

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
| Module wiring, variable validation, outputs | **Verified** by `validate` on the `dev` and `prod` roots. |

Production-shaped AWS infrastructure in Terraform: a modular VPC, two
environments from the same module, remote state with locking, and a CI pipeline
that formats, validates, lints and security-scans every push.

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
| Module wiring, variable validation, outputs | **Verified** by `validate` on the `dev` and `prod` roots. |
| `terraform plan` against AWS | **Not run.** A plan needs credentials or a local AWS endpoint; this project has neither. `validate` proves the configuration is coherent, not that AWS will accept it. |
| `terraform apply` | **Never run**, on purpose. |
| Remote state bucket and lock | **Designed, not created.** `bootstrap/` (next session) will create the bucket; until then the backend block carries a placeholder name. |

The honest summary: this is code that is structurally sound and lint-clean, and
it has never touched an AWS API. A `plan` against a real account is the first
thing to run when credentials exist.

## Layout

```
.
├── modules/
│   └── network/            reusable VPC module: subnets, IGW, optional NAT,
│                           route tables, flow logs, empty default SG
├── envs/
│   ├── dev/                dev root module: 2 AZs, no NAT (stays free)
│   └── prod/               prod root module: 3 AZs, NAT gateway
├── .github/workflows/      fmt, validate, tflint, checkov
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

## Run it locally

```bash
terraform fmt -recursive -check
cd envs/dev && terraform init -backend=false && terraform validate
tflint --init && tflint --recursive
```

That is the whole local loop today: it needs no AWS account. `terraform plan`
will fail without credentials, by design, and the README does not pretend
otherwise.

## CI

Every push runs four jobs: `fmt` (`terraform fmt -check`), `validate` (matrix over
dev and prod, `init -backend=false` then `validate`), `tflint` (with the
terraform and aws rulesets from `.tflint.hcl`) and `checkov`. None of them need
an AWS credential, so the pipeline is honest about what it can prove.

## Roadmap

1. `bootstrap/`: state bucket, versioning, public-access block, OIDC provider and
   a deploy role trusted only for this repository and branch.
2. `terraform test` with mocked providers, so plan/apply logic is exercised
   without an account.
3. An application tier module (ALB + ASG or ECS) consuming the network outputs,
   plus least-privilege IAM for it.
