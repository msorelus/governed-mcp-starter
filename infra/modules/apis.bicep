// The two routes that make this a governed MCP gateway.
//
//   /learnmcp   Microsoft Learn's MCP server. A THIRD-PARTY server the
//               enterprise does not own and cannot modify. It has no
//               authentication of its own, so the gateway publishes RFC 9728
//               metadata on its behalf, challenges anonymous callers,
//               validates the Entra token, attributes and rate limits the call,
//               and strips the token before forwarding. Governance added purely
//               by configuration, with zero cooperation from the server's owner.
//
//   /gallery    An MCP registry feed. Answers "which MCP servers am I allowed
//               to use?" for clients that read a gallery URL. Anonymous by
//               design and served entirely from policy — there is no backend.
//
// ADDING YOUR OWN MCP SERVER
// --------------------------
// Copy the `learnApi` block below, change `name`, `path` and `serviceUrl`, and
// attach the same policy file. If your server publishes its own RFC 9728
// metadata and validates its own tokens, drop the metadata and challenge
// sections from the policy and let the server answer — the gateway then acts as
// a second line of defence rather than the sole one. Then add the entry to
// policies/gallery-feed.xml and to modules/api-center.bicep.
//
// Ordering note: these policies reference {{named values}}, and APIM rejects a
// policy whose named values do not yet exist. Nothing here declares that
// dependency explicitly because it does not need to — main.bicep passes
// gateway.outputs.name into apimName, and a module's outputs are only readable
// once every resource inside it has deployed. The named values are in that
// module, so they are guaranteed to exist before this one starts.

param apimName string

@description('Upstream MCP endpoint being governed. Microsoft Learn by default.')
param learnMcpServiceUrl string = 'https://learn.microsoft.com/api/mcp'

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

// ---------------------------------------------------------------------------
// 1. Microsoft Learn MCP (third-party, unmodifiable)
// ---------------------------------------------------------------------------

resource learnApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apim
  name: 'learn-mcp'
  properties: {
    displayName: 'Microsoft Learn MCP (governed)'
    description: 'Microsoft Learn documentation MCP server, fronted by the enterprise gateway: Entra authenticated, attributed per user, rate limited, and with the caller token stripped before forwarding.'
    path: 'learnmcp'
    protocols: [
      'https'
    ]
    serviceUrl: learnMcpServiceUrl
    // The MCP client authenticates with an Entra token, not an APIM
    // subscription key. Requiring one as well would break the standard client
    // flow for no security benefit.
    subscriptionRequired: false
  }
}

resource learnPostRoot 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: learnApi
  name: 'post-root'
  properties: {
    displayName: 'MCP endpoint (POST)'
    method: 'POST'
    urlTemplate: '/'
  }
}

resource learnGetRoot 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: learnApi
  name: 'get-root'
  properties: {
    displayName: 'MCP endpoint (GET, SSE stream)'
    method: 'GET'
    urlTemplate: '/'
  }
}

resource learnDeleteRoot 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: learnApi
  name: 'delete-root'
  properties: {
    displayName: 'MCP session teardown'
    method: 'DELETE'
    urlTemplate: '/'
  }
}

// The policy keys off this operation id to serve metadata for a backend that
// publishes none. Renaming it silently breaks OAuth discovery.
resource learnGetPrm 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: learnApi
  name: 'get-prm'
  properties: {
    displayName: 'Protected resource metadata (RFC 9728)'
    method: 'GET'
    urlTemplate: '/.well-known/oauth-protected-resource'
  }
}

resource learnPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: learnApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../policies/learn-mcp-inbound.xml')
  }
  dependsOn: [
    learnPostRoot
    learnGetRoot
    learnDeleteRoot
    learnGetPrm
  ]
}

// ---------------------------------------------------------------------------
// 2. The gallery feed
//
// Anonymous by design: MCP clients fetch the catalog with no Authorization
// header, before any sign-in has happened. There is no backend — the policy
// answers every request itself, which is why serviceUrl is absent.
// ---------------------------------------------------------------------------

resource galleryApi 'Microsoft.ApiManagement/service/apis@2024-05-01' = {
  parent: apim
  name: 'mcp-gallery'
  properties: {
    displayName: 'Governed MCP Gallery'
    description: 'MCP registry v0.1 feed listing every MCP server this enterprise has approved.'
    path: 'gallery'
    protocols: [
      'https'
    ]
    subscriptionRequired: false
  }
}

// A note on the two url templates below. `/*` does not match an empty suffix,
// so it covers /gallery/v0.1/servers but NOT the bare /gallery. Without the
// root operation a request to the base path matches nothing, and because this
// API deliberately has no backend to fall through to, the gateway answers 500
// rather than 404 — which reads like a broken service. Clients configured with
// the base URL as their gallery address hit exactly that. Both templates are
// therefore registered, and the policy answers both.

resource galleryGet 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: galleryApi
  name: 'get-servers'
  properties: {
    displayName: 'Registry (any path)'
    method: 'GET'
    urlTemplate: '/*'
  }
}

resource galleryGetRoot 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: galleryApi
  name: 'get-root'
  properties: {
    displayName: 'Registry (base path)'
    method: 'GET'
    urlTemplate: '/'
  }
}

resource galleryOptions 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: galleryApi
  name: 'options-any'
  properties: {
    displayName: 'CORS preflight'
    method: 'OPTIONS'
    urlTemplate: '/*'
  }
}

resource galleryOptionsRoot 'Microsoft.ApiManagement/service/apis/operations@2024-05-01' = {
  parent: galleryApi
  name: 'options-root'
  properties: {
    displayName: 'CORS preflight (base path)'
    method: 'OPTIONS'
    urlTemplate: '/'
  }
}

resource galleryPolicy 'Microsoft.ApiManagement/service/apis/policies@2024-05-01' = {
  parent: galleryApi
  name: 'policy'
  properties: {
    format: 'rawxml'
    value: loadTextContent('../policies/gallery-feed.xml')
  }
  dependsOn: [
    galleryGet
    galleryGetRoot
    galleryOptions
    galleryOptionsRoot
  ]
}

output learnApiPath string = learnApi.properties.path
output galleryApiPath string = galleryApi.properties.path
