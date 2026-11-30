# Design decisions

Why the comolechuga PoC is built the way it is. Each entry gives the context,
the options considered, the choice and its consequences. The resulting rules
are in [contracts.md](contracts.md), and the evidence that they work is in
[verification.md](verification.md).

## 1. Each API validates its own tokens

**Context.** A common starting point has APIs that trust the internal network.
A backend-for-frontend (BFF) authenticates the user, resolves an internal
identity (often through a lookup service), and calls the APIs with that
identity in a header. The APIs have no scopes and do not read access tokens.
Adding a new channel such as an MCP server to that design means copying
whatever authorization logic lives in the BFF.

**Options.**
- Keep network trust and identity headers. The MCP becomes a second BFF and
  must re-implement every check.
- Make every API an OAuth resource server that validates tokens and owns its
  authorization.

**Choice.** Every API is an Auth0 resource server. It validates signature,
issuer, audience, expiry and scope, and treats the token's `sub` as the user.
Ownership checks (a user only sees their own orders) live in the API. There
is no BFF, no identity header and no user lookup service.

**Consequences.**
- Every channel (web, MCP, any future client) gets exactly the same rules, and
  no client is trusted to filter data.
- APIs can sit behind a public load balancer; network placement is not a
  security control.
- Each API publishes scopes, which become the vocabulary for consent screens
  and agent permissions.

## 2. The MCP calls the API with Auth0 On-Behalf-Of token exchange

**Context.** ChatGPT obtains a token for the MCP server
(`aud=https://mcp.comolechuga.cl/mcp`). The MCP then needs to call the API as
the same user.

**Options.**
- **Token passthrough:** forward the ChatGPT token to the API. The MCP
  specification forbids it (confused deputy). The audience would also be
  wrong, and the API would have to accept tokens issued for another resource.
- **Machine-to-machine credentials:** the MCP authenticates as itself and
  tells the API which user it acts for. The API must trust the MCP's claim, so
  user identity is no longer cryptographically bound, and a compromised MCP
  can act as any user.
- **MCP inside the API:** expose `/mcp` from the API process so that no second
  hop exists. It is clean for one API but does not scale when one MCP fronts
  several APIs.
- **Auth0 Custom Token Exchange:** RFC 8693 with an Action that validates the
  subject token. It is meant for external token formats and needs a paid plan.
- **Auth0 On-Behalf-Of (OBO) token exchange:** RFC 8693 for exactly this case,
  an MCP server calling first-party APIs on the user's behalf.

**Choice.** OBO. Before committing to it, a manual test on this tenant (free
plan) confirmed that:
- a token issued to a dynamic third-party client can be exchanged;
- the result has `aud` = the API, the same `sub`, `client_id` = the MCP's OBO
  client, and `act: { sub: <MCP>, act: { sub: <original client> } }`.

**Consequences.**
- The API sees which channel acted (`created_by.client_id` / `created_by.actor`)
  without any custom header.
- Each MCP resource server needs a Custom API client (`app_type =
  resource_server`) with a client secret, stored in Secret Manager, and a
  user-delegated grant to the API.
- Exchanged tokens are cached per `(sub, scope)`. OBO returns no refresh token
  and is rate limited (30 RPS without the AI Agents add-on).
- Failures are classified: a refused subject token means the user must sign
  in again, while bad OBO client credentials or a 5xx are server errors
  (contract §9).

## 3. Consumers request access to APIs

**Context.** Several clients need grants to the same API.

**Choice.** A client's grant to an API lives in the client's repository: the
SPA grant in `web`, and the OBO grant in `mcp`. The API repository only
defines the resource server and its scopes.

**Consequences.** Adding a channel never touches the API repository. The API
resource server uses `require_client_grant` for user tokens, so a client
without a declared grant gets no token for the API.

## 4. Two challenge mechanisms for sign-in and step-up

*Superseded by [decision 15](#15-the-mcp-server-requires-sign-in-for-everything). Kept
for the record; the code is at the `poc-v1-typescript` tag.*

**Context.** ChatGPT's per-tool account linking is triggered by a tool error
carrying `_meta["mcp/www_authenticate"]` (HTTP 200). The MCP specification
uses HTTP 401/403 with a `WWW-Authenticate` header. One response cannot carry
both.

**Choice.** `AUTH_CHALLENGE_MODE` is `chatgpt` in production and `mcp-spec`
for local development with spec clients such as the MCP Inspector. Both modes
publish per-tool `securitySchemes`. Details are in
[mcp/docs/authentication.md](https://github.com/comolechuga/mcp/blob/main/docs/authentication.md).

**Consequences.** In ChatGPT, the app must be created with the authentication
method "OAuth + No auth". With plain "OAuth", the account is linked when the
app is created instead of on the first protected tool.

## 5. Only ChatGPT can reach the production MCP: mutual TLS

**Context.** The MCP endpoint is public, and Auth0 lets any client register
itself (CIMD/DCR), so any client could obtain production tokens once a user
signs in.

**Options.**
- **IP allowlist** of OpenAI's published egress ranges (Cloud Armor). It
  identifies an OpenAI network, not ChatGPT specifically, and the list must be
  refreshed automatically.
- **mTLS:** ChatGPT presents an OpenAI-managed client certificate. Its chain
  ends at OpenAI's published root and connectors intermediate CA, and its SAN
  is `mtls.prod.connectors.openai.com`.
- Both.

**Choice.** mTLS only. The implementation:
- A dedicated load balancer front end for the MCP host, so the web and the API
  never request client certificates from browsers.
- The load balancer validates the chain in `ALLOW_INVALID_OR_MISSING_CLIENT_CERT`
  mode and forwards its verdict in `X-Client-Cert-*` headers, which it
  overwrites if a client sends them.
- The MCP requires a verified chain **and** the expected SAN, because the load
  balancer cannot check the SAN. Two paths stay public: the domain
  verification challenge, which OpenAI fetches without a certificate, and the
  protected resource metadata.
- Rollout went `observe` (log only), then `enforce`.

**Consequences.**
- No other client can reach production, including debugging tools. Production
  is debugged from logs.
- If OpenAI rotates its CAs, the PEM files must be updated. Revocation is not
  checked.

## 6. Development flow (designed, not implemented)

**Context.** With mTLS, a development environment that mirrors production
would require every developer to present a certificate.

**Options.**
- **mTLS in development too**, with an extra development CA whose
  certificates are given to developers. Clients cannot attach a certificate
  per domain at the operating-system level, so each developer would run a
  local proxy. `/etc/hosts` sends the development MCP host to the proxy, which
  re-originates TLS with the developer's certificate, and the client keeps
  using the real URL so OAuth `resource` values still match.
- **Protect development at the identity layer**: a separate Auth0 tenant
  whose only identities are internal (a single Workspace connection plus a
  Post-Login Action that rejects other domains). The development MCP stays
  open at the transport level.

**Choice (proposed).** A separate development tenant restricted to internal
identities, with mTLS in production only.

**Consequences.**
- Any client can be used against development without local setup.
- Development tokens are useless in production, because issuer and audiences
  differ.
- The mTLS path is exercised only in production. The MCP side is covered by
  unit tests.

## 7. One GCP project

**Choice.** All services share the project `lettuce-mcp`. Isolation between
services relies on IAM: each repository has its own CI service account and
each service its own runtime service account.

**Consequences.** It is simple and cheap, and CI permissions stay small. A
production setup would likely use one project per environment, or per
service, plus a platform project.

## 8. Terraform state bootstrap

**Context.** If a platform repository creates the state buckets for
services, it still needs a bucket for its own state.

**Choice.** One bucket created by hand (`lettuce-mcp-tfstate`, versioned, with
soft delete) is the single bootstrap resource. Every repository uses it with
its own prefix. Service CI accounts can read every state, to use the
platform's outputs, but can write only to their own prefix (IAM condition).

**Consequences.** State holds secrets, and every CI can read every state.
That is acceptable because only one person can trigger CI.

## 9. A full destroy must keep email working

**Choice.** The Cloud DNS zone and the Google Workspace records (MX, SPF and
site verification TXT, DMARC, DKIM) are managed by hand. Terraform only reads
the zone and owns the PoC host records.

**Consequences.** Terraform cannot add values to the apex TXT record, because
it would take ownership of the SPF and the site verification with it.

## 10. CI: push to main, deploy, restricted identity

**Choice.**
- Every repository commits straight to `main`, and every push runs tests and
  deploys.
- GitHub Actions authenticate with Workload Identity Federation. The provider
  accepts only tokens from the `comolechuga` organization (numeric id) whose
  run was started by one user (numeric `actor_id`).
- Each repository can impersonate only its own CI service account.
- After the one-time bootstrap, nobody applies Terraform from a laptop;
  locally, only `plan` runs.

**Consequences.**
- There is no review step: the latest `main` is production.
- A re-run by another member keeps the original actor and is accepted.
- Deleted identity pools stay reserved for 30 days.

## 11. Scope requests at sign-in

**Observation.** ChatGPT and the MCP Inspector both requested every scope in
`scopes_supported` at the first sign-in, not only the scope of the tool that
triggered it. As a result, incremental authorization defers *when* the user
links the account, but not *which* scopes are requested.

**Open.** Advertising only a minimal scope in `scopes_supported` and
requesting the rest through step-up might change this. It was not tested.

## 12. Web session storage

**Choice.** The SPA keeps tokens in `localStorage`, with rotating refresh
tokens (reuse detection, 15-minute access tokens) and a strict Content
Security Policy.

**Why.** Silent authentication with an iframe needs third-party cookies on
the Auth0 domain, which browsers block, and an in-memory cache would force a
sign-in on every reload. A custom Auth0 domain would allow the iframe path.

## 13. The API follows FastAPI's defaults

**Context.** The first API was written in Express. Its error format
(`{"error": "<code>", "message": ...}`), camelCase fields, response
envelopes and hand-written OpenAPI were all custom conventions, and every
reader had to learn them.

**Choice.** The API was rewritten in FastAPI, and it keeps FastAPI's
documented defaults even where that changed the contract:
- Errors are `{"detail": ...}`, and invalid input is `422` with Pydantic's
  error list. Clients branch on the status code, not on an error code.
- Fields are snake_case, and responses carry no envelopes.
- OpenAPI, `/docs` and `/redoc` are generated.
- Scopes are declared with `Security(get_current_user, scopes=[...])`, and
  tests replace dependencies with `app.dependency_overrides`.
- Endpoints are plain `def`. FastAPI runs them in its threadpool, so the
  synchronous Firestore client and PyJWT's JWKS fetch never block the event
  loop.

There are two deliberate deviations:
- A missing scope is **403** `insufficient_scope`, as RFC 6750 requires. The
  FastAPI tutorial answers 401 there.
- A small middleware writes one JSON log line per request with `sub`,
  `client_id` and the `act` chain ([verification](verification.md) relies on
  it).

**Consequences.**
- Anyone who knows the FastAPI documentation can read the API without
  learning local conventions.
- The web app and the MCP had to change at the same time, and the existing
  orders were deleted (the data is invented).
- At first the MCP's tools kept their camelCase schemas by mapping the API's
  fields. The FastMCP rewrite (decision 15) dropped the mapping, and the tools
  now return the API's types as they are.

## 14. Swagger UI can sign in and call the API

**Context.** FastAPI generates an interactive console at `/docs`. With a
real OAuth flow, a developer can sign in and call the API as themselves
without copying tokens by hand.

**Choice.**
- The OpenAPI security scheme is Auth0's authorization code flow
  (`OAuth2AuthorizationCodeBearer`), with the two scopes.
- Swagger UI signs in as its own first-party public client,
  `comolechuga-api-docs`: PKCE, no secret, no refresh token. It has an
  explicit grant to the API, like every other client. Self-registered
  clients (CIMD/DCR) still cannot get API tokens.
- The client and its grant live in the `api` repository, because the API
  serves the page (decision 3: a client's grant lives with the client).
- Swagger UI and ReDoc are served from the API with pinned versions, not
  from FastAPI's default CDN. The page holds the user's access token, so a
  compromised third-party script on `api.comolechuga.cl` could read it. The
  validator badge and Google Fonts are turned off for the same reason.

**Consequences.**
- It is not a new trust path. The API applies the same checks to these
  tokens, and a user can only do what they could already do with their own
  token.
- "Try it out" acts on production data. That is acceptable here because the
  data is invented. A real system would enable sign-in on `/docs` only
  outside production.
- Orders placed from `/docs` carry the docs client id, and the web app
  labels them **Documentación de la API**.
- Upgrading Swagger UI or ReDoc means downloading the files again and checking
  their npm integrity (`api/app/static/README.md`).

## 15. The MCP server requires sign-in for everything

**Context.** The first MCP server (TypeScript, decision 4) had a public price
tool and linked the account only on the first protected tool. That needed two
challenge mechanisms, ChatGPT's tool-result challenge and the MCP
specification's HTTP 401, a mode switch between them, and per-tool
`securitySchemes`. Decision 11 showed that it bought little: ChatGPT requests
every scope at the first sign-in anyway.

FastMCP authorizes the whole server. Its per-component rules hide a component
when a check fails instead of answering with a challenge, so it has no simple
way to keep public tools next to protected ones.

**Choice.**
- The MCP server is rewritten in FastMCP (Python), with `RemoteAuthProvider`
  and a `JWTVerifier` for Auth0.
- Every request needs a token with both scopes. FastMCP answers with the
  specification's 401 and 403 and serves the RFC 9728 metadata.
- There is no client-specific code. ChatGPT (auth method "OAuth") and the MCP
  Inspector sign in exactly the same way, so local testing with the Inspector
  exercises the production flow.
- Tools return the API's types as they are, without a second schema.
- The price search is still public in the API. The MCP calls it with the
  user's exchanged token, so the API records who searched from ChatGPT.

**Consequences.**
- About half of the MCP code is gone: the challenge modes, the tool-result
  challenge and the per-tool access table.
- A ChatGPT user links the account when connecting the app, before the first
  tool call. Prices cannot be tried anonymously in ChatGPT, although they still
  can on the website.
- A downstream refusal (exchange or API) cannot become an HTTP challenge once
  the MCP message is being handled, so it is a tool error asking to sign in
  again. With both scopes required up front, it should not occur.
- Step-up (decision 11's open question) no longer applies to the MCP.

## 16. The website is a Svelte single-page app

**Context.** The website was a React SPA. For three pages that call the API
and show loading, a result or an error, most of the code was state plumbing.

**Options.**
- **htmx with a server that renders HTML** (FastAPI + Jinja2). Tokens would
  stay on the server, but it adds a Cloud Run service and moves the website
  off the bucket.
- **Vue 3.** It has an official Auth0 SDK and router, but loading states are
  still written by hand in the script.
- **Svelte 5 with SvelteKit 3 in SPA mode.** `{#await}` shows a promise's
  loading, result and error directly in the template.

**Choice.** Svelte 5 and SvelteKit 3 (`ssr = false`, `adapter-static` with an
`index.html` fallback), following SvelteKit's current conventions. Hosting,
the Auth0 SPA client and token storage (decision 12) are unchanged.

**Consequences.**
- There is no official Auth0 SDK for Svelte. `src/lib/session.svelte.ts`
  wraps Auth0's official SPA library (`@auth0/auth0-spa-js`).
- SvelteKit's `csp` option writes the policy `<meta>` tag with the hash of
  its inline bootstrap script. Its route announcer needs one allowed style
  attribute hash.
- TypeScript stays at 6.x until SvelteKit and svelte-check support 7.
- The code is about 20% smaller (about 900 lines instead of about 1,120,
  without tests).
