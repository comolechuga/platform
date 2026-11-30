---
marp: true
theme: comolechuga
paginate: true
title: "comolechuga: exposing an existing app to an AI assistant, safely"
description: Architecture of the comolechuga proof of concept.
footer: comolechuga · architecture
---

<!-- _class: title -->
<!-- _paginate: false -->
<!-- _footer: "" -->

![comolechuga](logo.png)

# Exposing an existing app to an AI assistant, safely

The architecture of the comolechuga proof of concept

<!--
Speaker notes: About 20 minutes. A technical walk through one small but complete
system: a shop with an API and a website that now also works inside ChatGPT.
The focus is on concepts: who trusts whom, where each decision is made, and why.
-->

---

## The problem

An application already has an **API** and a **website**. Now it should work
inside an **AI assistant** too.

- Without building a second backend for the assistant
- Without copying authorization rules into a new place
- Without giving the assistant more power than the user has
- And knowing, afterwards, **who did what through which channel**

> The example is a small lettuce shop. All data is invented.

<!--
The shop is deliberately boring, so the architecture is the interesting part.
Every question here also applies to a real product: the assistant is a new
client, and it must not become a new security hole.
-->

---

## What a user can do

| Capability | Website | ChatGPT | API docs |
|---|---|---|---|
| Search prices by city | public | signed in | public |
| List my orders | signed in | signed in | signed in |
| Create an order | signed in | signed in | signed in |

- **One account** for every channel, with the **same orders** everywhere
- An order placed in ChatGPT shows up on the website, labelled by channel

<!--
Three channels: the website (comolechuga.cl), the ChatGPT app, and the API's
interactive documentation, which can sign in and call the real API. Signed in
means two permissions: orders:read and orders:write.
-->

---

## Overview

<div class="diagram">

![Overview: clients, Google Cloud and Auth0](diagrams/overview.svg)

</div>

<!--
The reference slide; come back to it when needed.
- Clients: the website (a static single-page app), the API docs, ChatGPT.
- Google Cloud: two load balancers, the API, the MCP server, the database.
- Auth0: the identity provider. It signs users in, defines permissions (scopes)
  and exchanges tokens.
The MCP server is the adapter for AI assistants. It has no data of its own.
-->

---

## Principle: each API checks its own tokens

<div class="columns">
<div>

**A common starting point**

- An auth service inside the internal network logs the user in
- It forwards requests to internal APIs with "user = X" in a header
- APIs trust anything that comes from inside the network
- A new channel must go through that service, or copy its logic

</div>
<div>

**Here**

- Every request carries a **signed access token**
- The API verifies it: who issued it, for whom, until when, with which permissions
- The user **is** the token's subject
- Ownership ("only your orders") lives **in the API**

</div>
</div>

<!--
This is the decision everything else rests on. If the APIs trust the network
and a header set by an internal auth service, every new client (an MCP server,
a partner, a script) must be wired through that service or re-implement its
checks, and anything that gets inside the network can claim to be any user. If the API checks tokens itself, every client gets the same rules for
free, and network placement stops being a security control.
-->

---

## One backend for every channel

- The website and the MCP server are **just clients** of the same API
- No client is trusted to filter data: the API decides
- Adding a channel does not touch the API
  - each client declares its own access to the API in its own repository
- The MCP server holds **no data and no business rules**: it translates tool calls into API calls

> A new channel is a new client, not a new backend.

<!--
In Auth0 terms, each client has a "grant" to the API, which is defined next to
the client. The API only defines what permissions exist. That is why adding the
API docs console later took a client and a grant, and zero API code.
-->

---

## Scopes: one vocabulary for permissions

- `orders:read` and `orders:write` mean the same thing **everywhere**:
  - on the consent screen the user sees
  - inside the token
  - in the check the API runs on each route
- Two different refusals:
  - **401**: "I don't know who you are" → sign in (again)
  - **403**: "I know who you are, but this token can't do that" → more permissions

<div class="ref">Bearer tokens and these status codes: RFC 6750.</div>

<!--
Scopes are what makes "the assistant can't do more than the user allowed"
concrete. The 401/403 distinction matters for clients: one means re-login,
the other means ask for more permissions. The API docs demo showed a real 403:
a token with read only, trying to create an order.
-->

---

## How ChatGPT signs in

1. ChatGPT calls the MCP server without a token → **401**, plus *where to sign in*
2. ChatGPT **registers itself** with Auth0 (no manual setup per client)
3. The user logs in once and consents
4. ChatGPT receives a token **only valid for the MCP server**

- The MCP server requires sign-in for **everything**: one flow, every MCP client
- The same flow works with any standard MCP client, for local testing

<div class="ref">Discovery: protected resource metadata (RFC 9728). Self-registration: client ID metadata documents.</div>

<!--
An earlier version had a public price tool and asked for login only when a
tool needed it. That needed two different challenge mechanisms and saved
little, because ChatGPT asks for every permission at the first login anyway.
Requiring sign-in for everything made the server much simpler, and lets the
MCP Inspector exercise exactly the production flow locally.
-->

---

## No token passthrough: On-Behalf-Of

<div class="diagram">

![Sequence: sign-in and token exchange](diagrams/obo.svg)

</div>

<div class="ref">Token exchange: RFC 8693 (Auth0 "On-Behalf-Of").</div>

<!--
The key step is 8: the MCP server exchanges the user's token for a new one,
meant for the API, for the same user, with only the scope this tool needs.
Why not forward ChatGPT's token? It was issued for the MCP server; if the API
accepted it, any service holding such a token could replay it elsewhere (the
"confused deputy" problem). The MCP specification forbids it.
Why not let the MCP server log in as itself and say "on behalf of user X"?
Then a compromised MCP server could act as any user. With the exchange, it can
only act for users who actually signed in, within their permissions.
-->

---

## Knowing who acted, and through what

- The exchanged token records the **chain of actors**:
  "the MCP server, on behalf of ChatGPT, for this user"
- The API reads it from the token alone, with no extra headers
  - every request log line has the user and the chain
  - every order stores the client and the original actor
- The website shows each order's channel:
  **Website** · **ChatGPT via MCP** · **API docs**

> Demo: place an order in ChatGPT, then open "Mis pedidos" on the website.

<!--
This is the audit story. Nobody has to trust a header or a log line written by
the MCP server; the chain is inside a token signed by Auth0.
Good moment for the live demo.
-->

---

## Only ChatGPT can reach the MCP server

<div class="diagram">

![Two network edges: regular HTTPS and mutual TLS](diagrams/edges.svg)

</div>

<!--
Sign-in protects data, but anyone could still register a client and talk to
the MCP server. Mutual TLS restricts who can connect at all: ChatGPT presents a
certificate issued by OpenAI.
- The MCP server has its own load balancer, so browsers visiting the website are
  never asked for a client certificate.
- The load balancer validates the certificate chain and forwards its verdict in
  headers it overwrites, so a client cannot fake them.
- The server checks the certificate's name, which the load balancer cannot.
An IP allowlist was considered and rejected: it identifies OpenAI's network,
not ChatGPT, and the list changes.
Cost: debugging tools cannot reach production; local runs are used instead.
-->

---

## The browser side

- Login with **authorization code + PKCE**: no secret in the browser
- **Short access tokens** (15 min) and **rotating refresh tokens**: reusing an old one revokes the whole session
- **Content Security Policy**: scripts only from our own origin, requests only to the API and Auth0
- Documentation UIs are **served by the API itself**, not from a CDN
- The alternative, kept on file: a server-rendered site where tokens never reach the browser

<!--
Tokens live in localStorage, which is readable by script. That is the trade-off
of a pure static site on Auth0's own domain: hidden-iframe renewal is blocked
by browsers' third-party cookie rules. The mitigations are the bullets above.
The server-rendered option (htmx + FastAPI) would remove tokens from the
browser at the cost of one more service.
-->

---

## Everything as code, deployed by CI

<div class="diagram">

![CI: GitHub Actions to Google Cloud through Workload Identity Federation](diagrams/ci.svg)

</div>

<!--
- One platform repository (shared infrastructure, identity provider settings,
  network edges, DNS) and one repository per service, each with its own
  Terraform.
- Each push to main tests and deploys. No long-lived cloud keys exist: GitHub
  proves its identity with a short-lived token, and Google trusts it only for
  this organization and one specific person.
- Each repository can only act as its own service account, with only the
  permissions it needs.
-->

---

## The stack, and why

| Part | Technology | Hosting |
|---|---|---|
| API | Python, **FastAPI** | Cloud Run + Firestore |
| MCP server | Python, **FastMCP** | Cloud Run |
| Website | TypeScript, **Svelte** + SvelteKit | Bucket + CDN |
| Identity | **Auth0** | managed |
| Infrastructure | **Terraform**, GitHub Actions | Google Cloud |

- Each framework is used the way **its own documentation** shows, so anyone who knows it can read the code
- Deliberate deviations are few and written down

<!--
Example of a deliberate deviation: the FastAPI tutorial answers 401 for a
missing scope; this API answers 403, as the standard says.
Small detail that matters for a demo: services keep one warm instance, so the
first request after a quiet period is not slow.
-->

---

## What we learned, and what is left

- **Verified in production**: website, API docs and ChatGPT share one API and one account; the token exchange; the actor chain; mutual TLS; a real 403
- **By design, not built**: a development environment (a separate identity tenant restricted to internal accounts)
- **Limits**: one environment; the identity provider's free plan; the ChatGPT app is not published
- **Read more**: `comolechuga/platform` → contracts, design decisions, verification

**Try it:** https://comolechuga.cl · https://api.comolechuga.cl/docs

<!--
The design documents record each decision with the options considered, and the
verification document lists what was tested with evidence, and what was not.
Questions.
-->
