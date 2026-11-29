# platform

Shared infrastructure for the comolechuga proof of concept. The PoC shows how
an organization with existing APIs and a web frontend can expose the same
capabilities to agentic surfaces (ChatGPT) through an MCP server, using Auth0
for every channel.

Start with [docs/contracts.md](docs/contracts.md). It covers the architecture,
who owns what, the shared constants, the API contract and the CI model.

| Repository | Role |
|---|---|
| **platform** (this) | GCP base, Workload Identity Federation, CI/runtime identities, load balancer, DNS records, Auth0 tenant |
| [api](https://github.com/comolechuga/api) | Lettuce prices and orders API |
| [web](https://github.com/comolechuga/web) | SPA at https://comolechuga.cl |
| [mcp](https://github.com/comolechuga/mcp) | MCP server for ChatGPT, calls the API with Auth0 On-Behalf-Of tokens |

## What this repository manages

`infra/` contains the following:

- **Project policy:** org policy overrides that allow `allUsers`
  (`iam.allowedPolicyMemberDomains`) and public buckets
  (`storage.publicAccessPrevention`). The load balancer → Cloud Run path and the
  public web bucket need them. Also the Artifact Registry repository `services`.
- **Identity:** the Workload Identity pool `github` and provider `github`. Only
  workflow runs from the `comolechuga` organization started by `gchaperon` get
  credentials, and each repository can impersonate only its `ci-<repo>`
  service account.
- **Service accounts:** the runtime service accounts `run-api` and `run-mcp`,
  with their roles.
- **Edge:** a shared global external Application Load Balancer for the web
  bucket (with CDN) and `api`, with HTTP→HTTPS and `www`→apex redirects. A
  dedicated MCP edge (`mcp_edge.tf`) uses mutual TLS against OpenAI's client
  CA, so only ChatGPT can reach the MCP. See contract section 4.1.
- **DNS:** `A` records for `comolechuga.cl`, `www`, `api` and `mcp` in the
  existing Cloud DNS zone.
- **Auth0 tenant:** the tenant flags (CIMD, DCR, RFC 8707 `resource`), the
  `google-oauth2` and password connections, and the `terraform-ci`
  machine-to-machine client.

Kept out of Terraform on purpose:

- **The state bucket** `lettuce-mcp-tfstate`, which every repository uses with
  its own prefix.
- **The DNS zone** `comolechuga-cl` and its Google Workspace records (`MX`,
  apex `TXT`, `_dmarc`, `google._domainkey`). A full destroy must leave email
  working.
- **The GitHub organization and repositories.**
- **Enabled GCP APIs.**

## CI

Every push to `main` runs `.github/workflows/deploy.yml`: `fmt`, `validate`,
then `terraform apply -auto-approve`. There are no pull requests or approvals.
Applies run only in CI. Locally, run only plans:

```sh
cd infra
terraform init
terraform plan -var auth0_cli_login=true   # needs `auth0 login` and ADC
```

## Bootstrap (done once, 2026-11-29)

The CI needs the identity pool and its service account, so the first apply ran
from a laptop with the owner's credentials:

1. Enable the APIs by hand:

   ```sh
   gcloud services enable compute.googleapis.com sts.googleapis.com \
     secretmanager.googleapis.com iamcredentials.googleapis.com \
     certificatemanager.googleapis.com networksecurity.googleapis.com --project lettuce-mcp
   ```

2. Move the org policy, the Auth0 tenant and the Auth0 connections out of the
   archived `public-chatgpt-app` state (`terraform state rm`), then destroy the
   rest of that state.

3. Run `terraform apply -var auth0_cli_login=true` in `infra/`. `imports.tf`
   adopts the moved resources.

4. Grant the bindings that live outside this project. Terraform does not
   manage them, so CI does not need IAM read access there:

   ```sh
   gcloud projects add-iam-policy-binding public-dns-257375 \
     --member serviceAccount:ci-platform@lettuce-mcp.iam.gserviceaccount.com --role roles/dns.admin
   gcloud organizations add-iam-policy-binding 802695778170 \
     --member serviceAccount:ci-platform@lettuce-mcp.iam.gserviceaccount.com --role roles/orgpolicy.policyAdmin
   ```

5. Store the Auth0 CI credentials in every repository:

   ```sh
   for repo in platform api web mcp; do
     terraform output -raw terraform_ci_client_id | gh secret set AUTH0_CLIENT_ID -R comolechuga/$repo
     terraform output -raw terraform_ci_client_secret | gh secret set AUTH0_CLIENT_SECRET -R comolechuga/$repo
   done
   ```

Workload Identity pools and providers stay reserved for 30 days after deletion.
To re-apply after a destroy within that window, undelete them first.
