# aws-terraform-foundation

Production-shaped AWS infrastructure in Terraform: a modular VPC, a hardened S3
bucket module meant to hold the state the rest of the tree will use, two
environments from the same network module, remote state with locking, a
once-per-account `bootstrap/` root that describes the state bucket and the
GitHub OIDC deploy role, and a CI pipeline that formats, validates, lints,
security-scans and plans the whole tree against a local AWS endpoint on every
push.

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
| `terraform plan` against LocalStack (CI) | **Runs on every push.** A `plan-localstack` job starts LocalStack, points the AWS provider at it and plans all three roots: dev 17 resources to add, prod 23, `bootstrap/` 10, no destroys in any of them. The job then asserts the shape of each plan: something to create, nothing to destroy, and a NAT gateway in prod but none in dev. |
| `terraform plan` against real AWS | **Not run.** A plan needs credentials for an AWS account; this project has none. A green LocalStack plan proves the graph computes and that the provider reaches an endpoint, not that AWS accepts the arguments. |
| `terraform apply` | **Never run**, on purpose. |
| Remote state bucket and lock | **Described, not created.** `modules/s3-bucket` describes the bucket and `bootstrap/` creates it from that module; both are validated in CI and no bucket exists in any account. Until one does, the backend blocks carry a placeholder name, and the LocalStack job overrides the backend to local state, so the S3 backend and `use_lockfile` are still unexercised. |
| `bootstrap/` state bucket | **Validated, not created.** The root calls `modules/s3-bucket`, so the bucket that holds state is the same hardened bucket described above. It is its own entry in the `validate` matrix, and `tflint` and `checkov` scan it with the rest of the tree. No bucket exists in any account. |
| `bootstrap/` GitHub OIDC provider and deploy role | **Written, never created.** Both are ordinary Terraform resources that validate, lint and scan clean, and neither exists in any account. The trust policy has never been exercised by a real workflow, so "CI can assume this role" is a design, not a fact. |
| Deploy role permissions | **Designed, never exercised.** The policy is written from the resources the environment roots actually manage today, with the two wildcards the EC2 API forces and `PassRole` narrowed to the flow-log service. Whether it is exactly enough, or exactly too much, is what a first real `plan` decides. |

The honest summary: this is code that is structurally sound, lint-clean, and
planned end to end against a mock AWS. It has never touched a real AWS API. A
`plan` against a real account is the first thing to run when credentials exist.

## Layout

```
.
├── bootstrap/              once-per-account root: the state bucket, the GitHub
│                           OIDC provider, the deploy role CI would assume
├── modules/
│   ├── network/            reusable VPC module: subnets, IGW, optional NAT,
│   │                       route tables, flow logs, empty default SG
│   └── s3-bucket/          hardened bucket module: versioning, encryption,
│                           public access block, ACLs off, lifecycle, TLS-only
├── envs/
│   ├── dev/                dev root module: 2 AZs, no NAT (stays free)
│   └── prod/               prod root module: 3 AZs, NAT gateway
├── .github/workflows/      fmt, validate (roots and modules), tflint, checkov,
│                           and a LocalStack plan of all three roots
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
role are described in `bootstrap/`, the root that runs once per account. It is
written and validated, never applied; the section below says exactly what that
means.

**No static credentials.** The provider block has no `access_key`. Locally it
picks up an SSO profile; in CI it would assume the role in `bootstrap/` through
GitHub OIDC. No secret is committed, and `.gitignore` keeps `*.tfstate`, plans
and `secrets.tfvars` out of the repo.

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

## bootstrap/: the once-per-account root

`bootstrap/` is the root that has to exist before any other root can keep
remote state, and the only one meant to be run by a person instead of by CI:

- **The state bucket.** It calls `modules/s3-bucket`, so the bucket that holds
  state is the same hardened bucket the module documents: versioning on,
  encrypted, public access blocked, ACLs off, `force_destroy` false.
- **The GitHub OIDC provider.** One per account. It is what lets a workflow
  exchange a short-lived token signed by GitHub for AWS credentials, so no
  long-lived access key exists anywhere in this repo.
- **The deploy role.** Trusted only for
  `repo:<owner>/<name>:ref:refs/heads/main`, with `aud` pinned to
  `sts.amazonaws.com`, so a pull request and every other GitHub repository are
  refused without a second rule. Its policy covers the state bucket, the VPC
  plumbing `modules/network` creates, the flow-log log group and role that
  module builds, and a `PassRole` that only works for
  `vpc-flow-logs.amazonaws.com`.

```bash
cd bootstrap
terraform init
terraform apply \
  -var="state_bucket_name=platform-tfstate-<account-id>-eu-west-1" \
  -var="github_repository=ahmed-default/aws-terraform-foundation"
terraform output backend_config
```

Three things are deliberately not done here:

- **No hardcoded OIDC thumbprint.** AWS derives it for GitHub's well-known
  provider. A thumbprint copied from a blog post or from memory is a value
  nothing in this repository can check, and it goes stale when GitHub rotates
  its certificate chain.
- **No remote backend for `bootstrap/` itself.** It creates the bucket the other
  roots use, so it cannot keep its state there on the first run. Its state is
  local and git-ignored, and should be copied somewhere safe after the first
  apply; losing it means importing two resources, not rebuilding anything.
- **No OIDC step in the workflow yet.** A workflow that assumed the deploy role
  would fail today, because the role does not exist: there is no AWS account
  behind this repo. Adding the step before the role exists would turn a green
  pipeline red to demonstrate something that has never run.

## Run it locally

```bash
terraform fmt -recursive -check
cd envs/dev && terraform init -backend=false && terraform validate && cd ../..
cd envs/prod && terraform init -backend=false && terraform validate && cd ../..
cd bootstrap && terraform init -backend=false && terraform validate && cd ..
for m in modules/*/; do (cd "$m" && terraform init -backend=false && terraform validate); done
tflint --init && tflint --recursive
```

That is the whole local loop without an endpoint: it needs no AWS account, and
`terraform plan` fails without credentials, by design. To plan for real, point
the provider at LocalStack, which is what CI does:

```bash
docker run -d --name localstack -p 4566:4566 localstack/localstack:2026.12.2
# in the root you want to plan, write the zz_localstack_override.tf that the
# plan-localstack job writes (copy it out of the workflow), then:
cd envs/dev && terraform init && terraform plan
```

## CI

Every push runs five jobs: `fmt` (`terraform fmt -check`), `validate` (one
matrix entry per root and per module: `envs/dev`, `envs/prod`, `bootstrap`,
`modules/network`, `modules/s3-bucket`, each with `init -backend=false` then
`validate`), `tflint`
(with the terraform and aws rulesets from `.tflint.hcl`), `checkov`, and
`plan-localstack`. None of them need an AWS credential, so the pipeline is
honest about what it can prove.

`plan-localstack` is the one that builds a graph instead of reading the code. It
starts `localstack/localstack:2026.12.2` as a service container, waits for its
health endpoint, and then in each of the three roots writes a git-ignored
`zz_localstack_override.tf` that points the AWS provider at
`http://localhost:4566` with throwaway credentials and swaps the S3 backend for
local state. `terraform init` and `terraform plan` run for real after that: the
module counts, the `for_each` maps, the `check` block, the conditional NAT
gateway and every attribute reference get evaluated, which `validate` alone does
not do. The plan is then inspected: it has to create something, destroy
nothing, and have a NAT gateway in prod and none in dev.

What it still does not prove: that AWS accepts any of it. LocalStack is a mock,
the credentials are the string `test`, and the state never leaves the runner.
The `bootstrap/` plan is the only one that calls a real API (STS
`GetCallerIdentity`, for the `aws_caller_identity` data source), so the endpoint
wiring is exercised; the dev and prod plans compute locally. And because this
job overrides the backend, remote state and `use_lockfile` remain described,
not run.

The `tflint` job passes the workflow's own `GITHUB_TOKEN` to the tflint steps,
because `tflint --init` downloads the ruleset plugins from the GitHub API and the
anonymous rate limit is easy to hit on a shared runner.

## Roadmap

1. Run `bootstrap/` against a real account, then wire CI to it: `id-token: write`,
   a `role-to-assume` step, and a `terraform plan` that proves the deploy role's
   permissions are right. Needs an account this project does not have yet.
2. `terraform test` with mocked providers, so apply logic is exercised without
   an account (the LocalStack job covers the plan).
3. An application tier module (ALB + ASG or ECS) consuming the network outputs,
   plus least-privilege IAM for it.
