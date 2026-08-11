# Azure API Center — the MCP catalog

## Why it is here

Without a catalog, onboarding a developer to an MCP server means someone pasting
a URL into a chat thread. That does not scale past a handful of servers, and it
leaves no answer to the two questions a platform team must be able to answer:
*which MCP servers are approved?* and *who owns this one?*

Azure API Center treats `mcp` as a first-class API kind, so MCP servers are
inventoried the same way REST APIs are — with owners, lifecycle stage,
documentation links, and the governed endpoint developers actually need.

Everything described here is deployed by
[`infra/modules/api-center.bicep`](../infra/modules/api-center.bicep) as part of
`azd up`. There are **no required manual steps**. One *optional* extra — the
human-browsable portal in [Enabling the developer
portal](#enabling-the-developer-portal) — needs a portal click, but no part of
the working demo depends on it.

## What gets registered

| Item | Value |
|---|---|
| API | `microsoft-learn-mcp`, kind `mcp` |
| Version | `v1-0`, lifecycle stage `production` |
| Definition | `mcp` — required before a deployment can reference it |
| Environment | `apim-gateway`, kind `production`, server type Azure API Management |
| Deployment | Binds version + environment to the governed runtime URI |

The environment carries `onboarding.instructions`, which is what makes the
catalog entry self-service: it tells a developer exactly how to connect without
anyone having to be asked.

Inspect the live catalog:

```bash
SUB=$(az account show --query id -o tsv)
RG=$(azd env get-values | sed -n 's/^AZURE_RESOURCE_GROUP="\(.*\)"$/\1/p')
APIC=$(azd env get-values | sed -n 's/^API_CENTER_NAME="\(.*\)"$/\1/p')
BASE="https://management.azure.com/subscriptions/$SUB/resourceGroups/$RG/providers/Microsoft.ApiCenter/services/$APIC/workspaces/default"

az rest --method get --url "$BASE/apis?api-version=2024-03-01" \
  | jq -r '.value[] | "\(.name)  kind=\(.properties.kind)"'
```

## Resource model

API Center's hierarchy is stricter than it first appears, and getting it wrong
produces errors that point at the wrong thing:

```
service
└── workspaces/default
    ├── environments/{env}            ← where an API is deployed
    └── apis/{api}                    ← the catalog entry (kind: mcp)
        ├── versions/{version}        ← lifecycleStage lives HERE, not on the api
        │   └── definitions/{def}     ← required before a deployment can reference it
        └── deployments/{dep}         ← binds version + environment + runtime URL
```

## Schema notes

Six findings, each of which cost time and each of which is now encoded in the
Bicep module. They are recorded because the published documentation does not
state them, and in two cases contradicts them.

| # | Finding | Consequence |
|---|---|---|
| 1 | `sku` is **required** by the resource provider but is **absent from the published Bicep type** for every api-version | Omitting it fails with *"The Sku property on the given model is null. A valid Sku is required to create or update an API Catalog."* Bicep needs `#disable-next-line BCP187` to accept it |
| 2 | `kind: 'mcp'` is accepted by the resource provider but is **not in the published enum** (`rest`, `graphql`, `grpc`, `soap`, `webhook`, `websocket`) | The underlying type is an open string union, so it deploys correctly. Do not "correct" it to `rest` |
| 3 | `lifecycleStage` belongs on the **version**, not the API | Set on the API it is silently coerced to `design`. No error — it just does not take |
| 4 | A deployment requires a **definition to exist first**, and `environmentId` / `definitionId` are **API Center-relative paths**, not ARM resource ids | Passing `.id` yields a format error that reads like a syntax problem rather than a missing dependency |
| 5 | `server.managementPortalUri` must be a **URL**, not an ARM resource id | Fails validation with *"The field ManagementPortalUri must be a valid URL starting with http:// or https://"* |
| 6 | Resource names must match `[a-zA-Z0-9-]{3,90}` | A version named `v1` is rejected for being two characters. This module uses `v1-0` with the title `v1.0` |

Also note the `state` field on deployments is silently dropped on api-version
`2024-03-01` — reading the deployment back returns `state: null`. Harmless, since
the runtime URI is what matters, but do not rely on it.

### Regional availability

API Center is offered in fewer regions than API Management — notably **not in
East US 2**. As of writing the supported set is East US, West Europe, UK South,
Central India, Australia East, France Central, Sweden Central and Canada Central.

`infra/main.bicep` handles this rather than making you discover it through a
failed deployment: if the deployment region carries API Center it is used,
otherwise the catalog falls back to East US. Override explicitly if you need to:

```bash
azd env set API_CENTER_LOCATION swedencentral
```

Confirm the current list for your subscription:

```bash
az provider show --namespace Microsoft.ApiCenter \
  --query "resourceTypes[?resourceType=='services'].locations" -o json
```

## The sample entry

A new API Center ships with a `swagger-petstore` sample API. It cannot be
suppressed at creation time, and left in place it sits in the inventory as noise
— which matters when the whole point of the catalog is that everything listed in
it is approved for use. `hooks/postprovision.sh` removes it.

## Enabling the developer portal

**This is optional, and it is the only click-through in the entire deployment.**

Skip it unless you want the web UI. Clients discover servers through the APIM
gallery feed, which is fully automated — see [Two routes to
discovery](#two-routes-to-discovery-and-which-one-to-use-today).

The catalog *data* is fully automated. The portal that renders it for humans is
not:

> Azure portal → your API Center → **Consumption** → **Portal settings** →
> **Access control** → **Enable Microsoft Entra ID** → **Save + publish**

That button auto-creates its own app registration and wires it up; Azure manages
its lifecycle. Until it is pressed, the portal hostname returns **404** — that is
the expected state of a fresh deployment, not a failure.

This was verified rather than assumed. No `portalConfiguration` property exists
on the service resource across api-versions `2024-03-01`, `2024-03-15-preview`
or `2024-06-01-preview` — it is accepted in a PATCH body and silently discarded.
No `portalConfigurations`, `portalSettings` or `identityProviders` child resource
exists either. The published guidance describes the flow only as an Azure portal
sequence.

State this plainly when handing the pattern to a platform team: "configure and
go" should not quietly mean "and also click through a blade nobody documented."

## Two routes to discovery, and which one to use today

There are two machine-readable ways for a client to learn which MCP servers are
approved. This repository ships **both**, because they are at different levels of
maturity.

| | API Management `/gallery` feed | API Center MCP registry |
|---|---|---|
| URL | `https://<gateway>/gallery/v0.1/servers` | `https://<name>.data.<region>.azure-apicenter.ms/workspaces/default/v0.1/servers` |
| Source of truth | `infra/policies/gallery-feed.xml` | The API Center catalog itself |
| Authentication | Anonymous | Entra, via the client-side OAuth flow |
| Works with the Visual Studio Code gallery setting today | **Yes** | Not reliably |
| Effort to add a server | Edit the policy and redeploy | Register in the catalog; the feed follows automatically |

**Use the gallery feed today.** Visual Studio Code's gallery client issues a
plain unauthenticated `GET` with no `Authorization` header; on a `401` it logs
and silently returns zero servers. The anonymous API Management feed is therefore
the route that actually works in a client right now.

**Expect the API Center registry to win.** It removes the duplication — the
catalog becomes the single source of truth and the feed is generated rather than
maintained. Microsoft is clearly building toward this; Visual Studio Code's
gallery client already contains API Center-specific parsing. Re-test it at each
Visual Studio Code release, and when it authenticates cleanly, retire the
policy-hosted feed and point clients at the registry instead.

Until then, keeping both costs one entry in one XML file per server.

## What this gives a platform team

- **Discovery** — one place that answers "which MCP servers am I allowed to
  use?", browsable by humans and consumable by tools.
- **Ownership** — every entry names a responsible team and contact.
- **Lifecycle** — `testing` versus `production` versus `deprecated` is explicit,
  so retiring a server is a catalog change rather than a rumour.
- **Self-service onboarding** — the environment record carries the exact client
  configuration, so a developer does not need to ask anyone.
- **A sanctioning point** — being in the catalog is what "approved" means, which
  is the natural home for a review gate as the inventory grows.

## Next steps

1. Register a second MCP server and confirm it appears in both the catalog and
   the gallery feed.
2. Decide who owns approval into the catalog, and whether that gate should be a
   pull request against this repository.
3. Optionally press the portal button described above, if your platform team
   wants a browsable UI on top of the catalog.
