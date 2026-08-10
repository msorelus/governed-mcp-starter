// The gateway itself, plus the four named values every policy depends on.
//
// TIER: MCP features are not available on Consumption. Basicv2 provisions in
// roughly 10-20 minutes; Developer is cheaper but takes 30-45. Neither is
// production-grade — pick a Standard v2 or Premium tier with availability zones
// before this carries production traffic.
//
// The named values below are what make the policies portable. Nothing
// tenant-specific is written into the policy XML: the tenant GUID, the audience
// GUID and the gateway hostname all arrive as named values, which is what lets
// this configuration be handed to someone else and simply work.

param location string
param tags object
param apimName string
param publisherEmail string
param publisherName string

@allowed([
  'Developer'
  'Basicv2'
  'Standardv2'
])
param apimSku string

param appInsightsId string
param appInsightsInstrumentationKey string

@description('Entra tenant that issues caller tokens.')
param tenantId string

@description('API app registration CLIENT ID GUID. This is never the api:// URI — v2.0 tokens carry the resource app appId in `aud`.')
param audience string

@description('Scope required on inbound tokens.')
param requiredScope string

@description('This gateway hostname, e.g. apim-abc123.azure-api.net.')
param gatewayHost string

@description('Publisher namespace prefixing every entry in the gallery feed, e.g. "contoso" produces "contoso/microsoft-learn".')
param publisherNamespace string

resource apim 'Microsoft.ApiManagement/service@2024-05-01' = {
  name: apimName
  location: location
  tags: tags
  sku: {
    name: apimSku
    capacity: 1
  }
  identity: {
    // How the gateway reaches protected backends with no developer-held secret.
    type: 'SystemAssigned'
  }
  properties: {
    publisherEmail: publisherEmail
    publisherName: publisherName
  }
}

resource apimLogger 'Microsoft.ApiManagement/service/loggers@2024-05-01' = {
  parent: apim
  name: 'appinsights'
  properties: {
    loggerType: 'applicationInsights'
    resourceId: appInsightsId
    credentials: {
      instrumentationKey: appInsightsInstrumentationKey
    }
  }
}

// Verbose is deliberate: every call must carry user, client, server, tool,
// result and latency.
resource apimDiagnostics 'Microsoft.ApiManagement/service/diagnostics@2024-05-01' = {
  parent: apim
  name: 'applicationinsights'
  properties: {
    loggerId: apimLogger.id
    alwaysLog: 'allErrors'
    verbosity: 'information'
    sampling: {
      samplingType: 'fixed'
      percentage: 100
    }
    // Response body logging is intentionally NOT enabled. Buffering the response
    // breaks MCP Streamable HTTP.
    frontend: {
      request: {
        headers: [
          'Mcp-Session-Id'
          'User-Agent'
        ]
      }
    }
  }
}

resource nvTenantId 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'tenant-id'
  properties: {
    displayName: 'tenant-id'
    value: tenantId
    secret: false
  }
}

resource nvAudience 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'audience'
  properties: {
    displayName: 'audience'
    value: audience
    secret: false
  }
}

resource nvScope 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'required-scope'
  properties: {
    displayName: 'required-scope'
    value: requiredScope
    secret: false
  }
}

// Lets the registry feed advertise its own gateway and lets the Learn policy
// publish RFC 9728 metadata pointing at itself.
resource nvGatewayHost 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'gateway-host'
  properties: {
    displayName: 'gateway-host'
    value: gatewayHost
    secret: false
  }
}

// The organisation name that prefixes every server in the gallery feed. Kept as
// a named value so adopting this repo is a parameter change, not an XML edit.
resource nvPublisherNamespace 'Microsoft.ApiManagement/service/namedValues@2024-05-01' = {
  parent: apim
  name: 'publisher-namespace'
  properties: {
    displayName: 'publisher-namespace'
    value: publisherNamespace
    secret: false
  }
}

output name string = apim.name
output id string = apim.id
output gatewayUrl string = apim.properties.gatewayUrl
output principalId string = apim.identity.principalId
