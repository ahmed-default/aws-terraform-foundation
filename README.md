# aws-terraform-foundation

Production-shaped AWS infrastructure in Terraform: a modular VPC, a hardened S3
bucket module meant to hold the state the rest of the tree will use, two
environments from the same network module, remote state with locking, a
once-per-account `bootstrap/` root that describes the state bucket and the
GitHub OIDC deploy role, and a CI pipeline that formats, validates, lints,
security-scans, plans the whole tree against a local AWS endpoint, tests each
module against a mocked provider on every push, and then checks what those
plans and one mock apply actually say.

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
| Module behaviour (`terraform test`, mocked provider) | **Verified locally and in CI.** Each module carries a `tests/` suite that runs against a mocked AWS provider: 10 runs and 20 assertions on `modules/network`, 7 runs and 14 on `modules/s3-bucket`. No account, no credentials, no endpoint, no spend. They cover what the two roots never exercise (flow logs off, three zones with a NAT gateway and the private route it adds, a customer-managed KMS key, an access-log bucket) and the validation that has to refuse a bad call (one zone, four zones, a malformed CIDR, a name AWS would reject, a CIDR count that does not match the zone count). What that proves is that the module's own wiring does what the code says for a given input; a mock replaces the provider, so no assertion here says AWS accepts the arguments, and the policy documents the tests feed in are stand-ins, not the rendered ones. |
| `modules/s3-bucket` | **Validated, and created in a mock.** It is its own entry in the `validate` matrix, so `terraform validate` checks it on every push, and `tflint` and `checkov` scan it with the rest of the tree. Two checkov checks are skipped on purpose (replication, event notifications) and the reasons are in the module. The `bootstrap-mock-apply` job then creates the bucket in the local mock and reads the settings back: versioning on, all four public-access switches on, `BucketOwnerEnforced`, default encryption, noncurrent versions kept, and a bucket policy whose only statements are Denys. No bucket exists in any account. |
| `terraform plan` against a local AWS mock (CI) | **Runs on every push.** A `plan` job starts moto, points the AWS provider at it and plans all three roots: dev 17 resources to add, prod 23, `bootstrap/` 10, no destroys in any of them. The counts are pinned in the job matrix, and `scripts/assert-plan.sh` makes 18 assertions about each plan: every change is a create, the resource and NAT counts are exact, no bucket can be deleted with its objects, every bucket is versioned, public-access-blocked, ACL-free and encrypted, no subnet hands out public IPs, the default security group is empty, flow logs cover all traffic, the OIDC provider is GitHub's for AWS STS with no pinned thumbprint, and the plan contains no IAM user or access key. |
| `terraform plan` against real AWS | **Not run.** A plan needs credentials for an AWS account; this project has none. A green plan against the mock proves the graph computes and that the provider reaches an endpoint, not that AWS accepts the arguments. |
| `terraform apply` | **Never run**, on purpose. |
| Remote state bucket and lock | **Described, not created.** `modules/s3-bucket` describes the bucket and `bootstrap/` creates it from that module; both are validated in CI and no bucket exists in any account. Until one does, the backend blocks carry a placeholder name, and the mock jobs override the backend to local state, so the S3 backend and `use_lockfile` are still unexercised. |
| `bootstrap/` state bucket | **Created in the mock, never in AWS.** The root calls `modules/s3-bucket`, so the bucket that holds state is the same hardened bucket described above, and the mock apply reads its settings back the same way. No bucket exists in any account. |
| `bootstrap/` GitHub OIDC provider and deploy role | **Created in the mock; the rendered documents are checked.** A plan cannot show these: a trust policy is computed during apply, so the plan carries it as "known after apply". The `bootstrap-mock-apply` job applies `bootstrap/` to the mock and reads the result back over the AWS API. `scripts/assert-bootstrap-applied.py` then checks 30 things about what the endpoint received, including the trust policy character for character: one statement, `sts:AssumeRoleWithWebIdentity` only, the provider as the sole principal, `aud` pinned to `sts.amazonaws.com`, and `sub` pinned to `repo:ahmed-default/aws-terraform-foundation:ref:refs/heads/main` with no wildcard. Whether AWS accepts the apply, and whether a real workflow can assume the role, is still unproven: no AWS account has ever seen this code. |
| Deploy role permissions | **Shape checked, sufficiency not.** The rendered inline policy is checked for what it must not contain: no wildcard action, no `ec2:*`, a `resource "*"` only on statements whose actions are all EC2 calls, every S3 permission inside the state bucket's ARN, and a single `PassRole` carrying `iam:PassedToService = vpc-flow-logs.amazonaws.com`. That is what the document says. Whether the set is exactly enough, or exactly too much, is what a first real `plan` in an account decides. |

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
│   │                       route tables, flow logs, empty default SG, with
│   │                       tests/ for the input combinations no root uses
│   └── s3-bucket/          hardened bucket module: versioning, encryption,
│                           public access block, ACLs off, lifecycle, TLS-only,
│                           with tests/ for the key and logging branches
├── envs/
│   ├── dev/                dev root module: 2 AZs, no NAT (stays free)
│   └── prod/               prod root module: 3 AZs, NAT gateway
├── scripts/                what CI checks once Terraform has run:
│                           assert-plan.sh (18 assertions about a plan),
│                           assert-bootstrap-applied.py (30 about what the mock
│                           received), plus the mock and override helpers both
│                           jobs share
├── .github/workflows/      fmt, validate (roots and modules), tflint, checkov,
│                           a plan of all three roots against a mock, and the
│                           bootstrap apply whose documents are read back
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

## Tests that need no account

`terraform test` runs a module's own behaviour, not a root's shape, and a
mocked provider makes it free: the tests need no account, no credentials, no
endpoint and no network. `modules/network` and `modules/s3-bucket` each carry a
`tests/` suite, and CI runs both on every push.

Why they exist next to the plan job: `plan` can only check the shapes the two
roots happen to use. Dev is two zones without NAT, prod is three zones with
NAT, and both use the default bucket. The branches no root exercises are the
ones most likely to rot: `enable_flow_logs = false`, a customer-managed KMS
key, an access-log bucket, the route a NAT gateway adds to the private route
table. A test can also assert that a bad input is refused, which a plan of a
correct root never touches.

Three things worth knowing about how they are written:

- **The policy documents are stand-ins.** Both modules render an IAM policy
  through the provider's policy-document data source, and a mock answers that
  with a random string, which the provider then rejects. The tests override
  those data sources with a policy of the right shape so the resources plan at
  all. That means the suites say nothing about policy content; the plan
  assertions and `assert-bootstrap-applied.py` are what read the rendered
  documents.
- **The shape runs apply, not plan.** A route table's `route` block is a set,
  and a NAT gateway's id is unknown until apply, so an assertion about where
  the default route points cannot be evaluated from a plan. The mocked apply
  makes those values concrete without touching anything.
- **The assertions are mutation-tested.** Each one was checked by breaking the
  module on purpose and confirming the suite goes red: a public subnet that
  auto-assigns public IPs, a flow log set to `REJECT`, a NAT gateway with no
  route through it, flow logs created when they are switched off, a `check`
  block that stops comparing the private CIDRs, an availability-zone count that
  accepts one zone, `force_destroy` defaulting to true, a KMS key accepted but
  ignored, one public-access switch off, a retention period that ignores its
  variable, versioning suspended, a VPC with DNS hostnames off. Twelve
  mutations, twelve failures.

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
for m in modules/*/; do (cd "$m" && terraform init -backend=false && terraform test); done
```

That is the whole local loop without an endpoint: it needs no AWS account, and
`terraform plan` fails without credentials, by design. To plan against the mock
CI uses, the scripts the workflow runs do the same thing by hand:

```bash
bash scripts/start-mock.sh                    # moto on localhost:4566
bash scripts/local-override.sh envs/dev       # git-ignored zz_local_override.tf
cd envs/dev && terraform init && terraform plan -out=tfplan
terraform show -json tfplan > /tmp/plan.json
cd ../.. && bash scripts/assert-plan.sh envs/dev \
  --plan /tmp/plan.json --resources 17 --nat 0
```

`bootstrap/` is the same with its two `-var` values, and
`python3 scripts/assert-bootstrap-applied.py --help` lists the read-back checks
that run after the apply. The read-back script refuses to talk to anything but a
localhost endpoint, so it cannot be pointed at an account by accident.

## CI

Every push runs seven jobs: `fmt` (`terraform fmt -check`), `validate` (one
matrix entry per root and per module: `envs/dev`, `envs/prod`, `bootstrap`,
`modules/network`, `modules/s3-bucket`, each with `init -backend=false` then
`validate`), `test` (one matrix entry per module, `terraform test` against a
mocked provider), `tflint` (with the terraform and aws rulesets from
`.tflint.hcl`), `checkov`, `plan` and `bootstrap-mock-apply`. None of them need
an AWS credential, so the pipeline is honest about what it can prove.

`plan` is the first job that builds a graph instead of reading the code. It
starts moto on port 4566, and then in each of the three roots runs
`scripts/local-override.sh` to write a git-ignored `zz_local_override.tf` that
points the AWS provider at `http://localhost:4566` with throwaway credentials
and swaps the S3 backend for local state. `terraform init` and `terraform plan`
run for real after that: the module counts, the `for_each` maps, the `check`
block, the conditional NAT gateway and every attribute reference get evaluated,
which `validate` alone does not do.

Then `scripts/assert-plan.sh` reads the plan JSON and makes 18 assertions about
it, one per claim in the table above. Two are counts, pinned in the job matrix
so that changing the tree means changing the number in the same commit. The rest
are security defaults: every change is a create, no bucket can be deleted with
its objects, every bucket is versioned, public-access-blocked, ACL-free and
encrypted, no subnet hands out public IPs, the default security group is empty,
flow logs cover all traffic, the OIDC provider is GitHub's with no pinned
thumbprint, and no IAM user or access key appears anywhere. Each assertion counts
offending resources, so a failure names what is wrong instead of "assertion
failed".

`bootstrap-mock-apply` covers the part a plan cannot show. A trust policy, an
inline policy and a bucket policy are all computed during apply, so the plan
carries them as "known after apply" and there is nothing to read: the plan job
can prove the role is created, not who may assume it. So this job applies
`bootstrap/` to the same mock and `scripts/assert-bootstrap-applied.py` reads
the documents back over the AWS API, checking 30 things, the trust policy
character for character among them.

`test` is the one job that runs a module instead of reading it: a mocked
provider answers every call, so the module's own wiring and its input
validation are exercised in combinations the roots never use. It costs nothing
and needs no endpoint, and it proves nothing about AWS either, for the same
reason the mock apply does not.

What all of this still does not prove: that AWS accepts any of it. moto is a
mock, the credentials are the string `test`, and the state never leaves the
runner. An apply to moto proves the documents render the way the code says, not
that a real account would accept them, and not that a real workflow can assume
the role. The `bootstrap/` plan is the only one that calls a real API (STS
`GetCallerIdentity`, for the `aws_caller_identity` data source), so the endpoint
wiring is exercised; the dev and prod plans compute locally. And because these
jobs override the backend, remote state and `use_lockfile` remain described,
not run.

The `tflint` job passes the workflow's own `GITHUB_TOKEN` to the tflint steps,
because `tflint --init` downloads the ruleset plugins from the GitHub API and the
anonymous rate limit is easy to hit on a shared runner.

## Roadmap

1. Run `bootstrap/` against a real account, then wire CI to it: `id-token: write`,
   a `role-to-assume` step, and a `terraform plan` that proves the deploy role's
   permissions are right. Needs an account this project does not have yet.
2. `terraform test` with mocked providers: done for the two modules, which now
   run 17 test runs in CI. Still open: the environment roots themselves are
   planned against the mock but never applied, so the module calls at root
   level (both environments' CIDRs and zone lists together) are only covered
   by the plan assertions.
3. An application tier module (ALB + ASG or ECS) consuming the network outputs,
   plus least-privilege IAM for it.
