// Azure API Center — the enterprise catalog of approved MCP servers.
//
// This is the "which MCP servers am I allowed to use?" answer. The gateway
// enforces governance; API Center is where a human or a tool looks the servers
// up in the first place. It treats `mcp` as a first-class API kind, so an MCP
// server is inventoried the same way a REST API is: with an owner, a lifecycle
// stage, documentation links, and the governed endpoint a developer copies.
//
// SCHEMA NOTES — each of these cost time to establish, so they are recorded:
//
//  1. `sku` IS REQUIRED but is NOT in the published Bicep type for any
//     api-version. Omitting it fails with "The Sku property on the given model
//     is null. A valid Sku is required to create or update an API Catalog."
//     Bicep therefore needs BCP187 suppressed on that line. Verified against a
//     live service, which stores `sku: { name: 'Free' }`.
//
//  2. `kind: 'mcp'` is accepted by the resource provider but is NOT in the
//     published enum (`rest|graphql|grpc|soap|webhook|websocket`). The underlying
//     type is an open string union, so it deploys correctly. Verified against a
//     live service — do not "fix" it back to 'rest'.
//
//  3. `lifecycleStage` belongs on the VERSION, not the API. Set on the API it is
//     silently coerced to `design` — no error, it just does not take.
//
//  4. A deployment needs a DEFINITION to exist first, and `environmentId` /
//     `definitionId` are API Center-RELATIVE paths, not full ARM resource IDs.
//     Passing `.id` yields a format error that reads like a syntax problem
//     rather than a missing dependency.

@description('API Center name. Must be 3-90 chars, alphanumeric and hyphens.')
param apiCenterName string

@description('''
Region for API Center. NOT every Azure region carries it — as of writing the
supported set is East US, West Europe, UK South, Central India, Australia East,
France Central, Sweden Central and Canada Central. main.bicep falls back to
East US when the deployment region is not on that list.
''')
param location string

param tags object

@description('The governed MCP endpoint developers actually call, e.g. https://apim-xxx.azure-api.net/learnmcp')
param governedMcpEndpoint string

@description('''
Azure portal deep link to the APIM instance this catalog fronts. Must be a real
http(s) URL — passing an ARM resource id here fails validation with
"The field ManagementPortalUri must be a valid URL starting with http:// or https://".
''')
param apimManagementPortalUri string

@description('Owning team recorded against every catalog entry.')
param ownerName string

@description('Contact address recorded against every catalog entry.')
param ownerEmail string

@description('Lifecycle stage for the registered version.')
@allowed([
  'design'
  'development'
  'testing'
  'preview'
  'production'
  'deprecated'
  'retired'
])
param lifecycleStage string = 'production'

@description('API Center plan. Free is the only tier a standalone catalog needs; linking a Standard or Premium APIM instance confers Standard benefits automatically.')
@allowed([
  'Free'
])
param skuName string = 'Free'

resource apiCenter 'Microsoft.ApiCenter/services@2024-03-01' = {
  name: apiCenterName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  // Undeclared in the Bicep type but required by the resource provider. See
  // schema note 1 at the top of this file before deleting this line.
  #disable-next-line BCP187
  sku: {
    name: skuName
  }
  properties: {}
}

// Declared explicitly rather than assumed. The service does pre-create a
// `default` workspace, but declaring it makes the dependency graph correct and
// the operation is idempotent.
resource workspace 'Microsoft.ApiCenter/services/workspaces@2024-03-01' = {
  parent: apiCenter
  name: 'default'
  properties: {
    title: 'Default workspace'
    description: 'Enterprise MCP catalog.'
  }
}

// The environment models WHERE an API is reachable. Its onboarding instructions
// are the point: the catalog entry answers "how do I use this?" without anyone
// having to be asked.
resource gatewayEnvironment 'Microsoft.ApiCenter/services/workspaces/environments@2024-03-01' = {
  parent: workspace
  name: 'apim-gateway'
  properties: {
    title: 'Enterprise API Management gateway'
    kind: 'production'
    description: 'Azure API Management. Every approved MCP server is reached through this gateway, which enforces Entra authentication, per-user attribution and rate limiting.'
    server: {
      type: 'Azure API Management'
      managementPortalUri: [
        apimManagementPortalUri
      ]
    }
    onboarding: {
      instructions: 'Add the governed endpoint to your MCP client as type "http" together with the public OAuth client id published by the platform team, then sign in with your corporate account in the browser. No secret is required and none should ever be placed in a client config file.'
    }
  }
}

// ---------------------------------------------------------------------------
// Microsoft Learn MCP — the single catalog entry this starter ships with.
//
// To add a second server, copy the four resources below and change the names.
// ---------------------------------------------------------------------------

resource learnApi 'Microsoft.ApiCenter/services/workspaces/apis@2024-03-01' = {
  parent: workspace
  name: 'microsoft-learn-mcp'
  properties: {
    title: 'Microsoft Learn MCP'
    kind: 'mcp'
    summary: 'Official Microsoft and Azure documentation, governed by the enterprise gateway.'
    description: 'The Microsoft Learn MCP server exposes tools for searching and fetching official Microsoft documentation and code samples. It is a third-party hosted server with no authentication of its own; reached through the enterprise gateway it requires a corporate Entra token, attributes every call to a named user, and applies a per-user rate limit. The caller token is stripped at the gateway and never forwarded to Microsoft.'
    contacts: [
      {
        name: ownerName
        email: ownerEmail
      }
    ]
    externalDocumentation: [
      {
        title: 'Microsoft Learn MCP server'
        description: 'Upstream documentation for the tools this server exposes.'
        url: 'https://learn.microsoft.com/training/support/mcp'
      }
    ]
    customProperties: {}
  }
}

// Note the name: API Center requires 3-90 characters matching [a-zA-Z0-9-], so
// a bare `v1` is rejected. The title carries the human-readable version.
resource learnVersion 'Microsoft.ApiCenter/services/workspaces/apis/versions@2024-03-01' = {
  parent: learnApi
  name: 'v1-0'
  properties: {
    title: 'v1.0'
    // Belongs here. Setting it on the API above is silently ignored.
    lifecycleStage: lifecycleStage
  }
}

// Required before a deployment may reference it, even though the specification
// content itself is uploaded through a separate data-plane import action rather
// than declared here.
resource learnDefinition 'Microsoft.ApiCenter/services/workspaces/apis/versions/definitions@2024-03-01' = {
  parent: learnVersion
  name: 'mcp'
  properties: {
    title: 'MCP tool surface'
    description: 'Streamable HTTP MCP endpoint exposed through the enterprise gateway.'
  }
}

// Binds version + environment + the runtime URL. This is the row a developer
// reads the endpoint out of.
resource learnDeployment 'Microsoft.ApiCenter/services/workspaces/apis/deployments@2024-03-01' = {
  parent: learnApi
  name: 'apim-gateway'
  properties: {
    title: 'Governed endpoint'
    description: 'Reached through Azure API Management. Requires a corporate Entra token.'
    // API Center-relative paths. NOT ARM resource ids — passing .id here fails.
    environmentId: '/workspaces/${workspace.name}/environments/${gatewayEnvironment.name}'
    definitionId: '/workspaces/${workspace.name}/apis/${learnApi.name}/versions/${learnVersion.name}/definitions/${learnDefinition.name}'
    // Accepted but silently dropped on api-version 2024-03-01 — reading the
    // deployment back returns state: null. Kept because it states the intent and
    // costs nothing; the runtime URI is what actually matters.
    state: 'active'
    server: {
      runtimeUri: [
        governedMcpEndpoint
      ]
    }
  }
}

output name string = apiCenter.name
output apiCenterId string = apiCenter.id
output location string = location
output portalUrl string = 'https://${apiCenter.name}.portal.${location}.azure-apicenter.ms'
// The machine-readable catalog. See docs/api-center.md for what does and does
// not consume this today.
output mcpRegistryUrl string = 'https://${apiCenter.name}.data.${location}.azure-apicenter.ms/workspaces/default/v0.1/servers'
