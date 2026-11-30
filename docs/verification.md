# Verification

This page records what was verified in production on 2026-11-29 and 30 and
what was not. Sections 1 and 2 describe the first version (TypeScript, tag
`poc-v1-typescript`); section 3 describes the current one. The evidence comes from Cloud Run logs (`api`, `mcp`), Auth0 tenant logs
and Firestore. All times are UTC.

## 1. Two channels, one API, one user

A person signed in on the web app, created an order, then used the ChatGPT
app (auth method "OAuth + No auth") to list and create orders.

| Time | Event | Source |
|---|---|---|
| 19:03:09 | Login on the SPA (`comolechuga-web`, Google) | Auth0 |
| 19:03:10 | Code exchange; token for `aud=https://api.comolechuga.cl` | Auth0 |
| 19:03:27 | `POST /v1/orders` 201: `client_id` = SPA, no `act` | API |
| 19:07:27 | ChatGPT connects to the MCP; public tool works without sign-in | MCP |
| 19:08:10 | Login by ChatGPT (`requested_client_id` = `https://chatgpt.com/oauth/client.json`) | Auth0 |
| 19:08:13 | Code exchange; token for `aud=https://mcp.comolechuga.cl/mcp` | Auth0 |
| 19:08:21 | OBO exchange by `comolechuga-mcp-obo` for the API | Auth0 |
| 19:08:22 | `GET /v1/orders` 200: `client_id` = MCP OBO client, `act` chain ends at `https://chatgpt.com/oauth/client.json` | API |
| 19:08:55 | OBO exchange (write scope) and `POST /v1/orders` 201 from ChatGPT | Auth0, API |
| 19:09:03 | The web app lists both orders | API |
| 19:09:31 | ChatGPT lists orders again; no new exchange (cached token) | API, Auth0 |

Firestore (database `api-…`) held two orders under the same `google-oauth2|…`
user. The field names are those of the first, Express API; the FastAPI
rewrite ([decision 13](decisions.md#13-the-api-follows-fastapis-defaults))
uses `created_by.client_id` and `created_by.actor`.

| Order | Total (CLP) | `createdBy.clientId` | `createdBy.actor` |
|---|---|---|---|
| Santiago, costina × 3 | 6,590 = 1,200 × 3 + 2,990 | SPA | — |
| Santiago, morada × 3 | 7,010 = 1,340 × 3 + 2,990 | MCP OBO client | `https://chatgpt.com/oauth/client.json` |

This confirms that:
- The same API serves both channels with the same rules.
- The ChatGPT token never reaches the API.
- The API knows which channel acted from the token alone.
- ChatGPT links the account only when a protected tool is first used.

## 2. Mutual TLS on the MCP

| Time | Check | Result |
|---|---|---|
| 19:50:24 | Request through the new MCP edge with forged `X-Client-Cert-Present: true`, `…-Chain-Verified: true` and the expected SAN header | The MCP saw `no_certificate`: the load balancer overwrote the forged headers |
| 19:54:47, 19:55:12 | ChatGPT tool calls in `observe` mode | `allowed: true, reason: chatgpt` (chain verified, SAN `mtls.prod.connectors.openai.com`) |
| after the switch to `enforce` | `curl` and MCP Inspector `tools/list` / `tools/call` | HTTP 403 "This MCP server only accepts connections from ChatGPT" |
| after the switch to `enforce` | `GET /.well-known/oauth-protected-resource/mcp` without a certificate | 200 (exempt) |
| 20:00:37 to 20:02:51 | ChatGPT: prices, then the user's orders, in `enforce` mode | Every request `allowed: true, reason: chatgpt`; API `GET /v1/prices` and `GET /v1/orders` 200 through OBO |
| 20:01:00 | Browser request to `/favicon.ico` on the MCP host | 403 `no_certificate` |

The DNS cutover to the dedicated edge happened after both new certificates
were ACTIVE. The web, the API and the `www` redirect kept serving throughout.

## 3. FastAPI API and Swagger UI sign-in

After the FastAPI rewrite
([decision 13](decisions.md#13-the-api-follows-fastapis-defaults)) and the
Swagger UI sign-in ([decision 14](decisions.md#14-swagger-ui-can-sign-in-and-call-the-api)):

| Time | Event | Source |
|---|---|---|
| 21:45:37 | Login on the SPA; `GET /v1/orders` 200 and `POST /v1/orders` 201 with the SPA `client_id` | Auth0, API |
| 21:46:00 | The order is stored with snake_case fields; unit price and total match the reference table | Firestore |
| 22:06:08 | Login from `/docs` (`comolechuga-api-docs`, authorization code + PKCE) with only `orders:read` selected | Auth0 |
| 22:06:24 | `GET /v1/orders` 200 from Swagger UI, `client_id` = docs client | API |
| 22:06:43 | `POST /v1/orders` 403 with the same token: a valid token without `orders:write` | API |

The last row is the first production check of a missing scope (`403
insufficient_scope`) with a real token. Before, only unit tests covered it.

### MCP server in FastMCP (local, against the production API)

On 2026-11-29 at 22:35, the FastMCP server ran locally and the MCP Inspector
CLI called it, with no client-specific setup:

- The first call got `401` with `resource_metadata`. The Inspector read the
  metadata, registered itself in Auth0 (dynamic client `tpc_…`), signed in and
  received a token with `orders:read orders:write`.
- `get_lettuce_prices`, `list_lettuce_orders` and `whoami` succeeded. An unknown
  city returned the tool error with the city list.
- The API logged `GET /v1/prices` and `GET /v1/orders` with `client_id` = the
  local OBO client and `actor_chain` ending at the Inspector's client. This
  shows that searches are now attributed to the user.

After the deploy, the production endpoint returns the metadata, and a request
without ChatGPT's client certificate gets `403`.

### ChatGPT against the FastMCP server

The ChatGPT app was switched to the auth method "OAuth".

| Time | Event | Result |
|---|---|---|
| 22:52:52 | OpenAI's setup check (`aiohttp`, no client certificate): `POST /mcp`, then the metadata | `403` from the mTLS check, metadata `200`; the setup continued |
| 22:53:13 | Login by ChatGPT when connecting the app | Auth0 `s`, then the code exchange |
| 22:53:18 | ChatGPT's MCP requests (`openai-mcp/1.0.0`) | `allowed: true, reason: chatgpt` |
| 22:54:09 | `list_lettuce_orders`: OBO exchange succeeded, then `GET /v1/orders` | Tool error "unavailable": the API was cold and took ~10 s, the MCP's timeout |
| 22:56:43 | `list_lettuce_orders` again, after the fix | API `200` in 107 ms, `actor_chain` ends at `https://chatgpt.com/oauth/client.json` |

The fix: the MCP waits up to 30 s for the API, the API's startup probe runs
every second instead of every 10 s, both services get startup CPU boost, and
both keep one warm instance (`min_instance_count = 1`, CPU only during
requests).

### Website in Svelte

After the Svelte rewrite (decision 16):

- A headless Chromium against production loaded prices from the API, used the
  city chips and navigation, showed the sign-in gate on a deep link to
  `/pedidos/nuevo`, and redirected to Auth0's login, with no console errors
  (including Content Security Policy violations).
- A signed-in session listed orders (`GET /v1/orders` 200 with the SPA's
  `client_id`, 2026-11-30 00:28–00:29).

## 4. Other checks

- **Web:**
  - Cache headers: `index.html` is `no-cache`, and hashed assets are
    `immutable`.
  - SPA deep links load the app.
  - `www` redirects to the apex.
  - The Auth0 authorize URL is well formed, and a foreign `redirect_uri` is
    rejected.
- **API:**
  - Public routes work.
  - A missing or invalid token gets 401 with `WWW-Authenticate`.
  - A CORS preflight from the web origin succeeds.
  - The Cloud Run `run.app` URL is not reachable from the internet.
- **MCP:** `tools/list` shows the four tools with the expected
  `securitySchemes`. `/` and `/mcp/` return 404, and `GET /mcp` returns 405.
- **CI:** the identity pool rejects any other organization or actor by design.
  Every apply after the bootstrap ran in GitHub Actions.

## 5. Not verified

- **Scope narrowing in OBO.** It is unknown whether Auth0 refuses an exchange
  for `orders:write` when the subject token carries only `orders:read`.
  ChatGPT requests all advertised scopes at sign-in, so the case did not
  occur, and Auth0 logs do not record exchanged scopes.
- **Step-up in ChatGPT.** It never triggered in the first version, and it no
  longer applies: the FastMCP server requires both scopes at sign-in
  (decision 15). The API's own 403 for a missing scope was verified from
  Swagger UI (section 3).
- **Creating orders with the current versions.** After the FastMCP and Svelte
  rewrites, orders were only listed from ChatGPT and the website. Creating
  one is covered by tests, and it worked from the website at 22:21 with the
  React version and the FastAPI API.
- **Long web sessions with refresh token rotation.** Only the first 15 minutes
  of a session were exercised.
- **OpenAI domain verification** (`/.well-known/openai-apps-challenge`). The
  path is exempt from mTLS but serves nothing, because the app was not
  submitted to the directory.
