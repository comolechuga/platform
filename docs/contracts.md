# comolechuga PoC: contracts

This document is the agreement between the four repositories of the
[comolechuga](https://github.com/comolechuga) organization. Each repository can
be built independently as long as it honours these contracts. Change this file
first, then the code.

The PoC shows an application with an existing API and web frontend exposing
the same capabilities to an agentic surface (ChatGPT) through an MCP server,
with three access levels:

| Capability | Website and API | ChatGPT (MCP) |
|---|---|---|
| Search prices by city | Public | Signed in (the MCP requires sign-in for everything) |
| List my orders | Signed in (`orders:read`) | Signed in |
| Create an order | Signed in (`orders:write`) | Signed in |

Design rationale: [decisions.md](decisions.md). Verified behaviour:
[verification.md](verification.md).

## 1. Architecture

```
                              Auth0 tenant comolechuga-dev
                ┌────────────────────┴─────────────────────────────┐
   login + PKCE │                 login (CIMD)       OBO token exchange
                │                       │                  (RFC 8693)
Browser ─▶ web: SPA at comolechuga.cl   │                          │
                │  Bearer aud=https://api.comolechuga.cl           │
                ▼                       │                          │
          ┌──────────────────────────┐  │                          │
          │ api: api.comolechuga.cl  │◀─┼── Bearer aud=api ────────┤
          │  prices (public)         │  │                          │
          │  orders (orders:*)       │  │                          │
          └──────────────────────────┘  │                          │
                ▲                                                  │
ChatGPT ─▶ Bearer aud=https://mcp.comolechuga.cl/mcp ─▶ mcp ───────┘
```

All public traffic enters through global external Application Load Balancers
owned by `platform`: a shared edge for the web and the API, and a dedicated
edge with mutual TLS for the MCP (section 4.1). Cloud Run services accept
traffic only from the load balancer.

Principles:

- **Each API validates tokens itself.** There is no network trust, no identity
  headers and no user lookup service. The user is the token's `sub`.
- **The API owns authorization.** That covers scopes and resource ownership:
  a user only ever sees their own orders. Clients (web, mcp) are not trusted to
  filter.
- **No token passthrough.** The MCP never forwards the ChatGPT token. It
  exchanges it for an API token through Auth0 On-Behalf-Of (OBO) token
  exchange, which was verified on this tenant on 2026-11-29.
- **Consumers request access.** A client's grant to an API lives in the
  client's repository, not in the API's repository.
- **Dependencies point one way.** Services depend on `platform`, never the
  reverse. Services read platform data from its Terraform remote state.

## 2. Repositories and ownership

| Repo | Owns |
|---|---|
| `platform` | Org policy override; Workload Identity Federation; CI and runtime service accounts and their IAM; Artifact Registry; Auth0 tenant settings, connections and the CI machine-to-machine client; load balancer, certificate, static IP, web bucket, serverless NEGs; DNS records for the PoC hosts |
| `api` | Cloud Run service `api`; Firestore database; Auth0 resource server `https://api.comolechuga.cl` and its scopes; the Auth0 client of its Swagger UI (`comolechuga-api-docs`) and that client's grant |
| `web` | SPA build and upload to the web bucket; Auth0 SPA client and its grant to the API |
| `mcp` | Cloud Run service `mcp`; Auth0 resource server `https://mcp.comolechuga.cl/mcp`, its default third-party grant, the OBO Custom API client, its grant to the API, and its secret in Secret Manager |

Not managed by Terraform:

- The GitHub organization and repositories (managed by hand with `gh`).
- The Terraform state bucket `lettuce-mcp-tfstate`. It is the single bootstrap
  resource.
- The Cloud DNS zone `comolechuga-cl` (project `public-dns-257375`), its
  `NS`/`SOA`, and the Google Workspace records: `MX`, apex `TXT` (SPF and site
  verification), `_dmarc`, `google._domainkey`. A full `terraform destroy` of
  every repository must leave email working.
- Enabled GCP APIs. They are enabled by hand with `gcloud services enable`.

## 3. Shared constants

| Name | Value |
|---|---|
| GCP project | `lettuce-mcp` (number `1087378544843`) |
| Region | `us-central1` (single region for everything regional) |
| GCP organization | `802695778170` |
| DNS project / zone | `public-dns-257375` / `comolechuga-cl` |
| Terraform state bucket | `lettuce-mcp-tfstate`, prefix = repository name (`platform`, `api`, `web`, `mcp`) |
| Auth0 tenant domain | `comolechuga-dev.us.auth0.com` |
| Auth0 issuer | `https://comolechuga-dev.us.auth0.com/` (trailing slash) |
| Auth0 Management API audience | `https://comolechuga-dev.us.auth0.com/api/v2/` |
| GitHub org | `comolechuga` (id `362752032`) |
| Only CI actor | `gchaperon` (id `21991723`) |
| Terraform | `>= 1.9` (CI pins 1.15.x); providers `hashicorp/google ~> 7.0`, `auth0/auth0 ~> 1.63` |
| Runtime | `api`: Python 3.14, FastAPI. `mcp`: Python 3.14, FastMCP. `web`: Node.js 24, TypeScript, Svelte 5 + SvelteKit 3 (SPA mode) |

## 4. Hosts and routing

`comolechuga.cl`, `www` and `api` resolve to the shared edge IP, with one
Google-managed certificate. `mcp` resolves to the MCP edge IP, with a
Certificate Manager certificate (DNS authorization). HTTP redirects to HTTPS.

| Host | Backend | Owner of backend |
|---|---|---|
| `comolechuga.cl` | Backend bucket (web bucket, Cloud CDN) | `web` uploads content |
| `www.comolechuga.cl` | Redirect 301 to `https://comolechuga.cl` | — |
| `api.comolechuga.cl` | Serverless NEG → Cloud Run `api` | `api` |
| `mcp.comolechuga.cl` | **Dedicated MCP edge** (own IP, mTLS) → serverless NEG → Cloud Run `mcp` | `mcp` |

Cloud Run services must use:

- `ingress = "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"`. The run.app URL is
  not reachable from the internet.
- `roles/run.invoker` for `allUsers`. The load balancer sends no Google
  identity; protection is OAuth. The org policy override in `platform` allows
  this.
- The exact service names `api` and `mcp`, in `us-central1`. The NEGs refer to
  them by name and return 503 until the service exists.
- `deletion_protection = false`, `min_instance_count = 1` (one warm instance),
  `max_instance_count = 2`, cpu `1`, memory `512Mi`, `cpu_idle = true` (CPU
  only during requests, so the idle instance is billed at the lower rate).

### 4.1 MCP edge: only ChatGPT may connect

ChatGPT presents an OpenAI-managed client certificate
([docs](https://developers.openai.com/plugins/build/auth)). The production MCP
accepts nothing else:

- The MCP edge's server TLS policy requests a client certificate and validates
  the chain against the trust config `openai-connectors`, which holds OpenAI's
  root and connectors intermediate CA (`platform/infra/mtls/*.pem`). The mode
  is `ALLOW_INVALID_OR_MISSING_CLIENT_CERT`, because the load balancer cannot
  check the leaf SAN and the discovery paths must stay public.
- The `mcp` backend service adds `X-Client-Cert-Present`,
  `X-Client-Cert-Chain-Verified`, `X-Client-Cert-Error` and
  `X-Client-Cert-Dnsname-Sans`. The load balancer overwrites client-sent
  headers with these names (verified: forged headers arrive as
  `present=false`).
- The MCP enforces `chain verified` **and** a SAN dnsName
  `mtls.prod.connectors.openai.com` (`MTLS_MODE=enforce`). Anything else gets
  `403`. Two paths are exempt: `/.well-known/openai-apps-challenge`, because
  OpenAI's domain verification does not present a certificate, and the
  protected resource metadata.
- Consequence: the production MCP cannot be debugged with other clients
  (MCP Inspector, curl). Use logs. A development environment would instead
  rely on a separate Auth0 tenant restricted to internal identities.
- If OpenAI rotates its CAs, update the PEM files. The load balancer does not
  check revocation.

The web bucket serves `index.html` as the main page and as the not-found page,
so SPA routes work (they return status 404 with the app shell; acceptable for
the PoC).

## 5. Platform outputs

Services read these with:

```hcl
data "terraform_remote_state" "platform" {
  backend = "gcs"
  config = {
    bucket = "lettuce-mcp-tfstate"
    prefix = "platform"
  }
}
```

| Output | Example | Used by |
|---|---|---|
| `project_id` | `lettuce-mcp` | all |
| `region` | `us-central1` | all |
| `auth0_domain` | `comolechuga-dev.us.auth0.com` | all |
| `auth0_issuer` | `https://comolechuga-dev.us.auth0.com/` | api, mcp, web |
| `artifact_registry` | `us-central1-docker.pkg.dev/lettuce-mcp/services` | api, mcp |
| `runtime_service_accounts` | `{ api = "run-api@…", mcp = "run-mcp@…" }` | api, mcp |
| `web_bucket` | `comolechuga-web-xxxxxx` | web |
| `hosts` | `{ web = "comolechuga.cl", api = "api.comolechuga.cl", mcp = "mcp.comolechuga.cl" }` | all |
| `load_balancer_ip` | `34.x.x.x` | info |

Runtime service accounts are created by `platform`, which also grants their
project roles. `run-api` gets `roles/datastore.user`, and
`run-mcp` gets `roles/secretmanager.secretAccessor`. Services only reference
them, so service CI never needs IAM admin rights.

## 6. CI and deployment

- Every repository commits straight to `main`. There are no pull requests and
  no approvals.
- The `deploy` workflows of `platform`, `api`, `web` and `mcp` are currently
  disabled in GitHub, so a push does not deploy. The next item describes what
  happens when they are enabled.
- `.github/workflows/deploy.yml` runs on every push to `main` (plus
  `workflow_dispatch`). It runs tests, then builds and pushes the image
  (api, mcp), then runs `terraform apply -auto-approve` in `infra/`. While
  the workflows are enabled, the latest commit on `main` is what runs in
  production.
- Authentication uses Workload Identity Federation, with no keys. These values
  are not secrets and are hardcoded in the workflows:

| Value | |
|---|---|
| Workload identity provider | `projects/1087378544843/locations/global/workloadIdentityPools/github/providers/github` |
| CI service account | `ci-<repo>@lettuce-mcp.iam.gserviceaccount.com` (`ci-platform`, `ci-api`, `ci-web`, `ci-mcp`) |

- The provider only accepts tokens where
  `repository_owner_id == "362752032"` (org comolechuga) **and**
  `actor_id == "21991723"` (gchaperon). Each CI service account can only be
  impersonated by its own repository
  (`attribute.repository == "comolechuga/<repo>"`).
- Auth0 credentials for Terraform come from GitHub Actions secrets
  `AUTH0_CLIENT_ID` and `AUTH0_CLIENT_SECRET` (client `terraform-ci`). Pass them
  as the provider's environment variables, together with
  `AUTH0_DOMAIN=comolechuga-dev.us.auth0.com`. Locally, the provider uses the
  Auth0 CLI session. Declare it like this:

  ```hcl
  provider "auth0" {
    domain    = "comolechuga-dev.us.auth0.com"
    cli_login = var.auth0_cli_login # default false; true for local plans
  }
  ```
- The google provider uses `billing_project = "lettuce-mcp"` and
  `user_project_override = true`.
- **Applies happen only in CI.** Locally, run only `terraform plan` (with
  `-var auth0_cli_login=true` and the current image) and read-only commands.
- Images: `us-central1-docker.pkg.dev/lettuce-mcp/services/<service>:<git sha>`.
  Terraform receives `-var image=<repo>@sha256:<digest>`.

CI service account permissions:

| SA | Roles |
|---|---|
| `ci-platform` | `roles/owner` on `lettuce-mcp` (Terraform); `roles/dns.admin` on `public-dns-257375` and `roles/orgpolicy.policyAdmin` on the organization (granted by hand at bootstrap) |
| `ci-api`, `ci-mcp` | `roles/run.admin`, `roles/artifactregistry.writer`, `roles/serviceusage.serviceUsageConsumer`; `roles/iam.serviceAccountUser` on its runtime SA. `ci-api` also gets `roles/datastore.owner`. `ci-mcp` also gets `roles/secretmanager.admin` |
| `ci-web` | `roles/storage.objectAdmin` on the web bucket; `roles/serviceusage.serviceUsageConsumer` |
| all service CIs | `roles/storage.objectViewer` on the state bucket (reads platform outputs); `roles/storage.objectAdmin` on their own state prefix only (IAM condition) |

Note: every CI can read every state, and state holds secrets such as Auth0
client secrets. This is acceptable because only gchaperon can trigger CI.

## 7. Auth0 model

| Auth0 object | Owner | Notes |
|---|---|---|
| Tenant flags: CIMD + dynamic CIMD registration, DCR, `resource_parameter_profile = compatibility` | platform | Needed by ChatGPT and MCP Inspector |
| Connections `google-oauth2`, `Username-Password-Authentication` (domain connections) | platform | Third-party clients can only use domain connections |
| Client `terraform-ci` (M2M to Management API) | platform | Secret goes into GitHub Actions secrets of all four repos |
| Resource server `https://api.comolechuga.cl` | api | Scopes `orders:read`, `orders:write`. RS256, `token_dialect = rfc9068_profile`, `token_lifetime = 900`, `allow_offline_access = true` (the SPA uses rotating refresh tokens), `skip_consent_for_verifiable_first_party_clients = true`, `subject_type_authorization { user = require_client_grant, client = deny_all }` |
| SPA client `comolechuga-web` + user grant to the API (`orders:read orders:write`) | web | First-party, `app_type = spa`, PKCE, callbacks/logout/web origins `https://comolechuga.cl` and `http://localhost:5173`, refresh token rotation |
| SPA client `comolechuga-api-docs` (Swagger UI at `/docs`) + user grant to the API (`orders:read orders:write`) | api | First-party, `app_type = spa`, PKCE, no secret, `grant_types = ["authorization_code"]` (no refresh token), callbacks `https://api.comolechuga.cl/docs/oauth2-redirect` and `http://localhost:8081/docs/oauth2-redirect`, web origins the same two origins. The web app reads its client id from the api state to label orders |
| Resource server `https://mcp.comolechuga.cl/mcp` (+ `http://localhost:8080/mcp` for local dev) | mcp | Same scopes, `token_lifetime = 3600`, `allow_offline_access = true`, consent shown to third parties, default grant `default_for = third_party_clients` |
| Custom API client `comolechuga-mcp-obo` (`app_type = resource_server`, `resource_server_identifier = https://mcp.comolechuga.cl/mcp`, `token_exchange.allow_any_profile_of_type = ["on_behalf_of_token_exchange"]`, `token_endpoint_auth_method = client_secret_post`) + user grant to the API (`orders:read orders:write`) | mcp | Secret stored in Secret Manager secret `mcp-obo-client-secret` |

Scopes are the same strings on the API and the MCP. The MCP requests only the
scope a tool needs in each exchange.

## 8. API contract (`https://api.comolechuga.cl`)

JSON over HTTPS. The API is a FastAPI application and keeps FastAPI's
defaults, so its documentation reads like the FastAPI docs
([decision 13](decisions.md#13-the-api-follows-fastapis-defaults)):

- Fields are snake_case, and responses are the resource itself, without
  envelopes.
- Errors are `{"detail": "<human text>"}`. Invalid input (body, query or
  path) is `422` with FastAPI's list form:
  `{"detail": [{"type", "loc", "msg", "input", ...}]}`.
- Clients branch on the HTTP status, never on the text of `detail`.
- The generated OpenAPI 3.1 document is at `GET /openapi.json`, with
  Swagger UI at `/docs` and ReDoc at `/redoc` (all public). Their assets are
  served from the API, not from a CDN.
- The OpenAPI security scheme is Auth0's authorization code flow with the
  two scopes. Swagger UI signs in with it as the first-party public client
  `comolechuga-api-docs`: PKCE, no secret, no refresh token, callback
  `https://api.comolechuga.cl/docs/oauth2-redirect`
  ([decision 14](decisions.md#14-swagger-ui-can-sign-in-and-call-the-api)).

Authentication: `Authorization: Bearer <JWT>`. The API verifies:

- signature, with JWKS from `${issuer}.well-known/jwks.json` and RS256 only;
- `iss` is the Auth0 issuer;
- `aud` contains `https://api.comolechuga.cl`;
- `exp` and `sub` are present, and `exp` has not passed;
- the route's scopes, read from the space-separated `scope` claim.

Responses:

- **Missing, malformed or invalid token on a protected route:** `401` with
  `WWW-Authenticate: Bearer`. The body is `{"detail": "Not authenticated"}`
  without a token, or `{"detail": "Could not validate credentials"}` when the
  token is invalid.
- **Missing scope:** `403` with
  `WWW-Authenticate: Bearer error="insufficient_scope", scope="<needed>"`.
  This is the one deliberate difference from the FastAPI tutorial, which
  uses 401. RFC 6750 reserves 401 for a missing or invalid token.
- **Token on a public route:** `GET /v1/cities` ignores it. `GET
  /v1/prices` verifies it when present (an invalid one is `401`, and no
  scope is needed), so the request log records who searched.

CORS: allow origins `https://comolechuga.cl` and `http://localhost:5173`,
headers `authorization, content-type`, methods `GET, POST`; expose
`WWW-Authenticate`.

| Method and path | Auth | Request | Response |
|---|---|---|---|
| `GET /healthz` | public | — | `200 {"status": "ok"}` |
| `GET /v1/cities` | public | — | `200 ["Santiago", ...]` |
| `GET /v1/prices?city=<name>` | public, optional token | `city` (required) resolves ignoring case, accents and extra spaces | `200 Prices`. An unknown city returns `404`, and `detail` lists the supported cities. Without `city`: `422` |
| `GET /v1/orders?status=<status>` | `orders:read` | optional `status` ∈ `pending,shipped,delivered` | `200 [Order, ...]`, newest first, only the caller's orders (at most 50). An invalid `status` returns `422` |
| `GET /v1/orders/{order_id}` | `orders:read` | — | `200 Order`. Another user's or a missing order returns `404` |
| `POST /v1/orders` | `orders:write` | `{"city": string 1..100, "variety": Variety, "quantity": int 1..50, "address": string 5..200}` | `201 Order`. Invalid input returns `422`, and an unknown city returns `404` (the only `404` of this route) |

Types:

```ts
type Variety = "escarola" | "costina" | "hidroponica" | "morada";
type OrderStatus = "pending" | "shipped" | "delivered";

interface Prices {
  city: string;               // canonical city name
  currency: "CLP";
  prices: { variety: Variety; unit_price: number }[]; // unit price in CLP
}

interface Order {
  id: string;
  city: string;               // canonical city name
  variety: Variety;
  quantity: number;
  address: string;
  unit_price: number;
  shipping_fee: number;       // 2990 CLP
  total: number;              // unit_price * quantity + shipping_fee
  currency: "CLP";
  status: OrderStatus;        // derived from age: pending → shipped (5 min) → delivered (30 min)
  created_at: string;         // ISO 8601, UTC
  created_by: {
    client_id: string;        // token client_id (azp): the SPA or the MCP OBO client
    actor: string | null;     // act.act.sub when present: the original client (e.g. ChatGPT)
  };
}
```

Prices, cities and the order lifecycle are deterministic mocks.
`api/tests/reference_prices.json` pins every price. Orders are stored in
Firestore at `users/{sub}/orders/{id}`, with the same snake_case fields.

## 9. MCP contract (`https://mcp.comolechuga.cl/mcp`)

A FastMCP server
([decision 15](decisions.md#15-the-mcp-server-requires-sign-in-for-everything)).
It holds no data: every tool calls the API as the signed-in user.

Sign-in is required for the whole endpoint, the same way for every client:

- Every request needs an Auth0 token with `aud =
  https://mcp.comolechuga.cl/mcp` and both scopes, `orders:read` and
  `orders:write`.
- No token is `401` with `WWW-Authenticate: Bearer resource_metadata=...`;
  an invalid token is `401 invalid_token`; missing scopes are `403
  insufficient_scope`.
- RFC 9728 metadata at `/.well-known/oauth-protected-resource/mcp`, with
  `scopes_supported = [orders:read, orders:write]`.
- No per-tool `securitySchemes` and no client-specific challenges. In
  ChatGPT the app uses the auth method "OAuth".
- Transport: stateless Streamable HTTP, `POST /mcp` with JSON responses.

| Tool | API call | OBO scope | Result |
|---|---|---|---|
| `get_lettuce_prices(city)` | `GET /v1/prices?city=` | `orders:read` | `Prices` |
| `list_lettuce_orders(status?)` | `GET /v1/orders?status=` | `orders:read` | `{"result": [Order, ...]}` |
| `create_lettuce_order(city, variety, quantity 1..50, address 5..200)` | `POST /v1/orders` | `orders:write` | `Order` |
| `whoami()` | none | — | `{"id": <sub>}` |

Tools return the API's types (§8) as they are, as structured content.

On-Behalf-Of exchange, never token passthrough:

- `POST https://comolechuga-dev.us.auth0.com/oauth/token` (JSON) with:
  - `grant_type=urn:ietf:params:oauth:grant-type:token-exchange`
  - `subject_token_type=urn:ietf:params:oauth:token-type:access_token`
  - `requested_token_type=urn:ietf:params:oauth:token-type:access_token`
  - `audience=https://api.comolechuga.cl`
  - `scope=<tool scope>`
  - `client_id` and `client_secret` (from Secret Manager, through the
    Cloud Run env)
- Exchanged tokens are cached in memory per `(sub, scope)` until 60 s before
  `exp`. The price tool shares the read token, so the API can record who
  searched.

Failures are tool errors (`isError: true`):

| Cause | Message |
|---|---|
| Exchange refused with a 4xx other than 401, or API `401`/`403` (the cached token is dropped) | Sign in again |
| Token endpoint `401` (wrong OBO client credentials), `5xx`, network error, OBO not configured | Unavailable |
| API `404` from `GET /v1/prices` or `POST /v1/orders` | Unknown city, with the supported cities |
| API `422` from `POST /v1/orders` | The order was not accepted, with the validation `detail` |

## 10. Repository conventions

- `README.md`, `infra/` (Terraform, backend prefix = repo name),
  `.github/workflows/deploy.yml`, and `.claude/CLAUDE.md`. That file says all
  code, comments, docs and commits are in English.
- Commits end with the `Co-Authored-By` trailer used in this project.
- Every service has unit tests that run in CI before deploy, and a local
  development setup (`docker compose`, `npm run dev`, `fastapi dev` or
  `uvicorn --reload`) documented in its README.

## 11. Rollout order

1. `platform`: bootstrap apply from a laptop (the only local apply), then its
   CI takes over. At this point the old `public-chatgpt-app` infrastructure is
   destroyed. The org policy, Auth0 tenant settings and connections move into
   `platform`.
2. `api`, `web` and `mcp` run in parallel. `mcp` and `web` need the API
   resource server `https://api.comolechuga.cl` to exist before their grants
   can apply. `api` publishes it in its first deploy.
3. End-to-end checks: web → api, mcp → OBO → api, and the MCP Inspector
   against a local MCP server, which signs in exactly as ChatGPT does. Then a
   person registers the app in ChatGPT (auth method "OAuth").
