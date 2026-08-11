# Governed MCP Starter

Publish and govern Model Context Protocol (MCP) servers for your enterprise
through **configuration**, not a bespoke proxy service.

This repository deploys a working example in one command. It puts the
**Microsoft Learn MCP server** behind **Azure API Management**, so a server that
has no authentication of its own now requires a corporate **Microsoft Entra ID**
sign-in, attributes every call to a named person, and applies a per-user rate
limit. It also registers that server in an **Azure API Center** catalog, so
developers can discover what they are approved to use instead of being handed a
URL in a chat thread.

One MCP server ships here on purpose. It is the smallest thing that proves the
whole pattern, and adding your own is a copy-paste away — see
[Adding your own MCP server](#adding-your-own-mcp-server).

## Executive summary

Enterprises adopting AI agents face a governance gap. MCP servers are the way
agents reach tools and data, but most of them — including third-party servers
your teams already want — ship with no enterprise authentication, no audit
trail, and no rate limiting. Blocking them stalls the business. Allowing them
creates ungoverned egress from developer workstations and agent runtimes.

This starter demonstrates the third option: put an enterprise gateway in front,
and add the missing controls by configuration. Microsoft Learn's MCP server is
world-readable and cannot be modified by you. Reached through this gateway it
requires an Entra token from your tenant, records who called it, throttles
runaway agents, and never sees the caller's credential.

**No custom proxy code was written to achieve this.** The entire governance
surface is Azure API Management policy plus Entra app registration, both
declared as infrastructure-as-code. That matters commercially: the pattern is
supportable by a platform team, reviewable by a security team, and extends to
the next MCP server without another software project.

## What gets deployed

| Resource | Purpose | Notes |
|---|---|---|
| Azure API Management | The gateway. Publishes discovery metadata, challenges anonymous callers, validates tokens, attributes and rate limits every call | `Basicv2` by default |
| Azure API Center | The catalog of approved MCP servers, with owner, lifecycle stage and the governed endpoint | Free plan |
| Application Insights + Log Analytics | Where per-user call attribution lands | 30-day retention |
| Two Entra app registrations | The API the token is audienced to, and a public client for MCP clients | Created by hooks, not Bicep |

There is no container, no application code and no build step. That is the point.

## Architecture

![Deployed architecture](diagrams/png/architecture.png)

Traffic never reaches Microsoft Learn without passing enterprise policy first:

```
   Developer / AI agent
          │
          │  1. connect with no token
          ▼
   ┌──────────────────────────────────────────────┐
   │  Azure API Management                        │
   │                                              │
   │   /learnmcp                                  │
   │     • publishes RFC 9728 metadata for Learn  │
   │     • 401 + WWW-Authenticate → browser SSO   │
   │     • validates the Entra token              │
   │     • attributes the call to a named user    │
   │     • rate limits per user (120 / 60s)       │
   │     • STRIPS Authorization before forwarding │
   │                                              │
   │   /gallery                                   │
   │     • anonymous feed of approved servers     │
   └────────────────┬─────────────────────────────┘
                    │  reverse proxy, not a redirect
                    ▼
        https://learn.microsoft.com/api/mcp

   Azure API Center — the same server, inventoried with
   owner, lifecycle stage and onboarding instructions
```

The distinction between a proxy and a redirect is the whole argument. A redirect
would hand the client off to Microsoft Learn and your governance would evaporate.
Because API Management opens its own outbound connection, calls to a third-party
MCP server remain subject to enterprise policy and land in enterprise telemetry.
This is verified on every deployment: the smoke test confirms `200` with zero
redirects, and the client's connection terminating at the gateway address.

## Prerequisites

| Requirement | Why |
|---|---|
| Azure subscription with Contributor rights | Creates a resource group and its contents |
| Permission to create Entra app registrations | The identity model is app registrations; a tenant that blocks self-service registration needs an administrator to run `azd up` |
| [Azure Developer CLI](https://aka.ms/azd) (`azd`) | Orchestrates the deployment |
| [Azure CLI](https://aka.ms/azcli) (`az`) and `jq` | Used by the identity hooks |

## Deploy

```bash
azd auth login
azd up
```

Choose a region when prompted. Provisioning is dominated by API Management and
typically takes 5–20 minutes on the default `Basicv2` tier — a clean run from a
fresh clone was measured at 4 minutes 46 seconds in East US 2, but treat the
upper end as normal. Teardown takes about 10 minutes.

Optionally set your organisation's details first, otherwise they default to the
signed-in user:

```bash
azd env set PUBLISHER_NAMESPACE   yourcompany
azd env set APIM_PUBLISHER_EMAIL  platform-eng@yourcompany.com
azd env set CATALOG_OWNER_NAME    "Platform Engineering"
```

`PUBLISHER_NAMESPACE` is the prefix on every entry in the gallery feed —
`yourcompany/microsoft-learn` rather than the `contoso/...` default. Set it
before developers start connecting; renaming a published server later means
every client that pinned the old name has to be updated.

`azd up` finishes by running a smoke test and printing the endpoints. Every
check must pass before you consider the deployment good:

```
✓ gallery            200   (1 approved server(s))
✓ learnmcp (anon)    401   auth enforced on a backend that has none
✓ protected metadata 200   resource matches the endpoint exactly (RFC 9728)
✓ authenticated call 200   reached upstream: Microsoft Learn MCP Server
```

### What each phase does

| Phase | Does |
|---|---|
| `preprovision` | Creates the API and client app registrations, exposes the `Mcp.Access` scope, pre-authorises Visual Studio Code and the Azure CLI |
| `provision` | Bicep: gateway, named values, routes, policies, telemetry, API Center catalog |
| `postprovision` | Registers the gateway URL as an Application ID URI, removes the sample catalog entry, smoke-tests the deployment, prints the client configuration |

Identity is split across two hooks because it is circular. A client discovers the
MCP endpoint, then asks Entra for a token whose resource indicator is that exact
URL — so the URL has to be a registered Application ID URI. But the URL is not
known until the gateway exists. `preprovision` therefore registers only
`api://<appId>`, and `postprovision` adds the gateway URL once it exists.
Skipping the second pass produces `AADSTS9010010`, an error that names no cause.

App registrations are Microsoft Graph objects rather than ARM resources, which
is why they live in shell hooks instead of Bicep.

## Connect a client

`azd up` prints a ready-to-paste block. To retrieve it later:

```bash
azd env get-values | grep -E 'LEARN_MCP_ENDPOINT|MCP_CLIENT_APP_ID'
```

Add to `.vscode/mcp.json` in any workspace:

```json
{
  "servers": {
    "ms-learn": {
      "type": "http",
      "url": "https://<your-gateway>.azure-api.net/learnmcp",
      "oauth": { "clientId": "<mcp-client-app-id>" }
    }
  }
}
```

Run **MCP: List Servers**, start the server, and sign in when the browser opens.
No secret is copied at any point. The client id is a public identifier and is
safe to distribute in a template — it is required because neither Entra ID nor
GitHub supports OAuth Dynamic Client Registration, so a client cannot register
itself. Omit it and Visual Studio Code fails silently, never opening a browser.

A fuller annotated version, including the traps below, is in
[`clients/vscode/mcp.json`](clients/vscode/mcp.json).

### Discovery instead of copy-paste

Rather than hand-editing that file for every server, point the client at the
organisation gallery so it lists every approved server automatically. In Visual
Studio Code user settings:

```json
"mcp.gallery.serviceUrl": "https://<your-gateway>.azure-api.net/gallery"
```

Then **fully quit** Visual Studio Code — <kbd>Cmd</kbd>+<kbd>Q</kbd> or
<kbd>Alt</kbd>+<kbd>F4</kbd>, not a window reload. The gallery URL is read once
at launch, so a reload silently keeps the public registry. Reopen and run
**MCP: Browse Servers**.

## How the governance works

All of it lives in [`infra/policies/learn-mcp-inbound.xml`](infra/policies/learn-mcp-inbound.xml).

1. **Publish discovery metadata.** Microsoft Learn advertises nothing, so the
   gateway serves RFC 9728 protected-resource metadata on its behalf. RFC 9728
   requires the `resource` field to match the endpoint URL exactly, and Visual
   Studio Code enforces that match — a mismatch means the client refuses the
   server outright.
2. **Challenge anonymous callers.** A `401` with `WWW-Authenticate` and a
   `resource_metadata` pointer is what drives a client into browser sign-in. The
   backend would happily answer `200` to anyone, so the challenge must originate
   at the gateway.
3. **Validate and attribute.** `validate-azure-ad-token` checks the tenant,
   audience and scope. A trace policy copies the validated `preferred_username`
   and `oid` claims into Application Insights custom dimensions — native API
   Management telemetry carries tool, client, session and latency, but not the
   end user.
4. **Rate limit per user.** 120 calls per 60 seconds, keyed on the Entra object
   id, so one runaway agent throttles only that developer. The threat model is
   not a person at a keyboard; it is an agent looping on tool calls.
5. **Strip the credential.** The `Authorization` header is deleted before
   forwarding. The caller's token is a credential for *your* tenant and the
   backend is a third party — it authorizes the caller at the gateway and goes
   no further.

### Verifying it yourself

```bash
GW=$(azd env get-values | sed -n 's/^GATEWAY_HOST="\(.*\)"$/\1/p')

# Anonymous request is refused, and told where to authenticate
curl -i -X POST "https://$GW/learnmcp" -d '{}'

# The metadata document a client discovers
curl -s "https://$GW/learnmcp/.well-known/oauth-protected-resource" | jq

# A real, authenticated call
TOKEN=$(az account get-access-token \
  --scope "https://$GW/learnmcp/Mcp.Access" --query accessToken -o tsv)
curl -s -X POST "https://$GW/learnmcp" \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"1"}}}'
```

Who called what, over the last day:

```kql
traces
| where customDimensions.["mcp.server"] == "learn-mcp"
| project timestamp,
          user  = tostring(customDimensions.["user.upn"]),
          oid   = tostring(customDimensions.["user.oid"]),
          session = tostring(customDimensions.["mcp.session"])
| order by timestamp desc
```

## Adding your own MCP server

Three files, then `azd up`:

1. **[`infra/modules/apis.bicep`](infra/modules/apis.bicep)** — copy the
   `learnApi` block, change `name`, `path` and `serviceUrl`, and attach a policy.
2. **[`infra/policies/`](infra/policies/)** — reuse
   `learn-mcp-inbound.xml` as-is for a third-party server. For a server you own
   that already publishes its own RFC 9728 metadata and issues its own `401`,
   delete sections 1 and 2 of the policy and let anonymous requests through, so
   the server can answer with its own spec-correct challenge. The gateway then
   acts as a second line of defence rather than the sole one.
3. **[`infra/modules/api-center.bicep`](infra/modules/api-center.bicep)** — copy
   the four `learn*` resources so the server appears in the catalog.

Optionally add an entry to
[`infra/policies/gallery-feed.xml`](infra/policies/gallery-feed.xml) so it shows
up in clients pointed at the gallery. Consumers change nothing — that is the
value of publishing a feed rather than distributing endpoints.

Nothing tenant-specific or organisation-specific is written into the policy XML.
Five API Management named values carry it all, and Bicep supplies each one:

| Named value | Is |
|---|---|
| `tenant-id` | The Entra tenant issuing caller tokens |
| `audience` | The API app's **client id GUID** — never the `api://` URI |
| `required-scope` | The scope required on inbound tokens |
| `gateway-host` | This gateway's own hostname |
| `publisher-namespace` | Your organisation's prefix in the gallery feed |

## Traps worth knowing before you debug

These cost real time to find. They are recorded so they cost you none.

| Symptom | Cause | Fix |
|---|---|---|
| `AADSTS9010010` on sign-in | MSAL enforces RFC 8707 resource indicators for MCP. Entra requires the resource indicator to be a registered Application ID URI, and it must share a prefix with the advertised scope | `postprovision` adds the gateway URL as an Application ID URI. Re-run `azd hooks run postprovision` if it was skipped |
| `platform_broker_error` on a corporate-managed Mac | Visual Studio Code's MSAL calls the macOS Platform SSO extension before any browser flow. If the workstation is Entra-joined to a different tenant than the deployment, token acquisition fails, no `Authorization` header is sent, and the gateway's `401` looks like a server fault | Set `"microsoft-authentication.implementation": "msal-no-broker"` in user settings. This is a Visual Studio Code preference only; it does not modify the SSO extension |
| Client fails with no browser prompt | `oauth.clientId` missing from the client config | Add it. It is required and is not a secret |
| Gallery still shows public servers after changing the setting | The gallery URL is read once at launch | Fully quit and reopen, do not reload the window |
| `401` with a token that looks correct | The `audience` named value was set to the `api://` URI | It must be the app's client id GUID. Entra v2.0 tokens always carry the resource app's `appId` in `aud` |
| Bicep deployment fails on API Center | `sku` is required by the resource provider but absent from the published Bicep type, and API Center is not offered in every region | Both are handled in `infra/modules/api-center.bicep`; see the schema notes at the top of that file |

Rate limiting is **approximate**. API Management's counters are distributed, and
throttling is routinely observed somewhat past the nominal limit. That is
documented product behaviour — 150 calls at concurrency 6, against the default
limit of 120, was measured returning 140 × `200` and 10 × `429`. If a hard
ceiling is ever required, the correct policy is `quota-by-key`, not
`rate-limit-by-key`.

**Keep the concurrency low when you test this.** Microsoft Learn is a shared
public service with its own throttling, and it will break before the gateway
does. The same 150 calls fired at concurrency 25 produced upstream `500`s and
upstream `429`s instead — none of which came from this policy. Bursting
`learn.microsoft.com` directly, with the gateway removed from the path entirely,
reproduces the identical failures, which is how that was confirmed.

Tell the two apart by the response body:

| Body | Origin | Meaning |
|---|---|---|
| `Rate limit is exceeded. Try again in N seconds.` | This gateway | `rate-limit-by-key` did its job |
| HTML containing `Your IP: <address>` | Upstream | Learn throttled the gateway's outbound IP |
| `500` under load | Upstream | Learn shedding concurrent connections |

Only the first is your policy. The other two are a property of governing a
server you do not own, and they resolve on their own within a minute or two.

### If a tool returns no results

It will look like the gateway broke something. It probably has not. Microsoft
Learn is an external service this repository does not control, and
`microsoft_docs_search` has been observed returning `{"results":[]}` for every
query for a period, while document fetching continued to work normally. It later
recovered with no change on the gateway side.

Prove where the fault lies by asking the upstream directly, with the gateway
entirely out of the path:

```bash
curl -s -X POST https://learn.microsoft.com/api/mcp \
  -H 'content-type: application/json' \
  -H 'accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call",
       "params":{"name":"microsoft_docs_search",
                 "arguments":{"question":"What is Azure API Center?"}}}'
```

If that is also empty, the gateway is behaving correctly and the upstream is at
fault. This is a property of governing a server you do not own, and it is worth
demonstrating deliberately: the gateway is a transparent reverse proxy, so it
faithfully returns upstream failures rather than masking them. The same
comparison run while Learn was healthy returned **byte-identical** payloads
through the gateway and directly — 22,250 characters either way — which is the
result you should expect normally.

## Cost

| Resource | Default | Rough monthly |
|---|---|---|
| API Management | `Basicv2`, 1 unit | ~$150 |
| API Center | Free plan | $0 |
| Log Analytics + Application Insights | Pay-as-you-go, 30-day retention | Low single digits at this volume |

Set `azd env set APIM_SKU Developer` for a cheaper non-production tier, at the
cost of a 30–45 minute provision instead of 10–20. **Consumption is not an
option** — MCP features are unavailable there.

> *Cost estimates are provided for planning purposes based on publicly available
> Azure pricing. Actual costs vary by usage, region and applicable discounts (EA,
> CSP, reservations). Validate with the
> [Azure Pricing Calculator](https://azure.microsoft.com/pricing/calculator/).*

## Scope and production gaps

This is a capability starter, not a production deployment. Before it carries
production traffic, address:

- **Tier and resilience.** `Basicv2` has no availability zones. Use Standard v2
  or Premium with zone redundancy.
- **Network isolation.** The gateway is internet-facing. Consider private
  endpoints, a VNet-integrated tier, and Azure Front Door or Web Application
  Firewall in front.
- **Authorization depth.** Every holder of the `Mcp.Access` scope reaches every
  tool on the server. API Management policies apply uniformly across the tools
  in an MCP server, so per-tool authorization belongs in a server you own, not
  at the gateway — parsing JSON-RPC bodies at the gateway risks interfering with
  streaming.
- **Secrets and certificates.** Add a custom domain and managed certificate.
- **Lifecycle.** Decide who approves entry into the catalog. Being in the
  catalog is what "approved" means, which makes it the natural home for a
  review gate as the inventory grows.

> *This architecture represents a recommended starting approach. Final design
> should be validated through a proof-of-concept and adjusted based on detailed
> performance testing and operational requirements.*

## Repository layout

```
azure.yaml    the azd project — no services, only infrastructure and hooks
infra/        Bicep: gateway, routes, policies, telemetry, catalog
  policies/   the API Management policy XML that does the governing
  modules/    apim, apis, api-center, observability
hooks/        Entra app registrations — Graph objects, not expressible in Bicep
clients/      client configuration, annotated
diagrams/     architecture and auth-flow visuals with their sources
docs/         API Center notes, including what is not yet automatable
SECURITY.md   what to harden before this carries production traffic
```

## Teardown

```bash
azd down --purge
```

App registrations are not ARM resources, so they survive. Remove them with:

```bash
az ad app delete --id "$(azd env get-values | sed -n 's/^MCP_API_APP_ID="\(.*\)"$/\1/p')"
az ad app delete --id "$(azd env get-values | sed -n 's/^MCP_CLIENT_APP_ID="\(.*\)"$/\1/p')"
```

## Next steps

1. **Deploy it** — `azd up`, then connect Visual Studio Code and confirm the
   four smoke-test checks pass.
2. **Point a client at the gallery** rather than a hand-pasted URL, and confirm
   the approved server appears.
3. **Optionally enable the API Center portal** — one button in the Azure portal,
   described in [`docs/api-center.md`](docs/api-center.md). Nothing in the demo
   depends on it; it only adds a web UI for humans to browse the catalog.
4. **Onboard a second MCP server**, ideally one of your own, to measure what
   steady-state onboarding actually costs your platform team.
5. **Review the production gaps above** with your security and platform teams
   and decide which apply before wider rollout.

## Contributing and support

This is a sample published as-is to demonstrate a pattern. It is **not a
supported Microsoft product** and carries no SLA. Issues and pull requests are
welcome, but there is no guaranteed response time.

Before deploying anything derived from this into production, read
[`SECURITY.md`](SECURITY.md).

## License

[MIT](LICENSE).

Microsoft Learn's MCP server is a Microsoft-operated service governed by its own
terms; this repository only routes traffic to it and does not redistribute it.
