// Governed MCP starter — azd entry point.
//
//   azd auth login
//   azd up
//
// What this deploys, and why each piece is here:
//
//   API Management  the gateway that adds enterprise authentication to an MCP
//                   server that has none of its own
//   API Center      the catalog of approved MCP servers
//   App Insights    where per-user call attribution lands
//
// There is no application code and no container. The entire governance surface
// is product configuration, which is the point being demonstrated.
//
// THE ORDERING PROBLEM THIS FILE SOLVES
// -------------------------------------
// Identity and gateway are circularly dependent. An MCP client discovers the
// endpoint from RFC 9728 metadata, then asks Entra for a token whose resource
// indicator is that exact URL (RFC 8707) — so the URL has to be a registered
// Application ID URI. But the URL is not known until APIM exists, and APIM's
// name carries a uniqueness suffix.
//
// The break is to notice that the APIM *name* is deterministic here, derived
// from resourceToken, so the hostname is computable before the resource exists.
// That lets the hooks run either side of provisioning:
//
//   preprovision   creates the Entra apps with api://<appId> only
//   provision      this file
//   postprovision  adds the https://<host>/learnmcp Application ID URI

targetScope = 'subscription'

@minLength(1)
@maxLength(64)
@description('azd environment name. Drives resource naming and the resource group.')
param environmentName string

@minLength(1)
@description('Azure region for the gateway and telemetry.')
param location string

@description('''
Region for API Center only. Leave empty to inherit `location` when that region
carries API Center, and fall back to East US when it does not. API Center is
available in fewer regions than API Management — notably NOT in East US 2 — and
a bad region fails the whole deployment rather than just this resource.
''')
param apiCenterLocation string = ''

@description('APIM publisher email. Required by the service; used for service notifications only.')
param publisherEmail string

@description('APIM publisher organisation name.')
param publisherName string = 'Governed MCP Starter'

@description('''
Namespace prefixing every server in the gallery feed, e.g. "contoso" publishes
"contoso/microsoft-learn". Set this to your own organisation before handing the
feed to developers: azd env set PUBLISHER_NAMESPACE yourcompany
''')
param publisherNamespace string = 'contoso'

@description('APIM SKU. Consumption is unsupported — MCP features are unavailable there.')
@allowed([
  'Developer'
  'Basicv2'
  'Standardv2'
])
param apimSku string = 'Basicv2'

@description('CLIENT ID GUID of the MCP API app registration, created by hooks/preprovision.sh. Never the api:// URI.')
param mcpApiAppId string

@description('Scope required on inbound tokens. Case-sensitive — must match the scope exposed on the app registration.')
param requiredScope string = 'Mcp.Access'

@description('Team recorded as the owner of every catalog entry.')
param catalogOwnerName string = 'Platform Engineering'

@description('Contact address recorded against every catalog entry. Defaults to the publisher email.')
param catalogOwnerEmail string = ''

var resourceToken = toLower(uniqueString(subscription().id, environmentName, location))

// API Center is not offered everywhere. Rather than make the operator discover
// this through a failed deployment, degrade to a region that carries it.
var apiCenterRegions = [
  'eastus'
  'westeurope'
  'uksouth'
  'centralindia'
  'australiaeast'
  'francecentral'
  'swedencentral'
  'canadacentral'
]
var normalisedLocation = toLower(replace(location, ' ', ''))
var resolvedApiCenterLocation = !empty(apiCenterLocation)
  ? apiCenterLocation
  : (contains(apiCenterRegions, normalisedLocation) ? normalisedLocation : 'eastus')

var tags = {
  'azd-env-name': environmentName
  project: 'governed-mcp-starter'
}

// Deterministic, so the gateway hostname is knowable before APIM is created.
var apimName = 'apim-${resourceToken}'
var gatewayHost = '${apimName}.azure-api.net'
var learnMcpEndpoint = 'https://${gatewayHost}/learnmcp'

resource rg 'Microsoft.Resources/resourceGroups@2021-04-01' = {
  name: 'rg-${environmentName}'
  location: location
  tags: tags
}

module observability 'modules/observability.bicep' = {
  name: 'observability'
  scope: rg
  params: {
    location: location
    tags: tags
    workspaceName: 'law-${resourceToken}'
    appInsightsName: 'appi-${resourceToken}'
  }
}

module gateway 'modules/apim.bicep' = {
  name: 'gateway'
  scope: rg
  params: {
    location: location
    tags: tags
    apimName: apimName
    publisherEmail: publisherEmail
    publisherName: publisherName
    apimSku: apimSku
    appInsightsId: observability.outputs.appInsightsId
    appInsightsInstrumentationKey: observability.outputs.instrumentationKey
    tenantId: subscription().tenantId
    audience: mcpApiAppId
    requiredScope: requiredScope
    gatewayHost: gatewayHost
    publisherNamespace: publisherNamespace
  }
}

module apis 'modules/apis.bicep' = {
  name: 'apis'
  scope: rg
  params: {
    apimName: gateway.outputs.name
  }
}

module catalog 'modules/api-center.bicep' = {
  name: 'catalog'
  scope: rg
  params: {
    apiCenterName: 'apic-${resourceToken}'
    location: resolvedApiCenterLocation
    tags: tags
    governedMcpEndpoint: learnMcpEndpoint
    // A portal deep link, not the ARM id: API Center validates this field as a
    // URL and rejects a resource id outright.
    apimManagementPortalUri: 'https://portal.azure.com/#@${subscription().tenantId}/resource${gateway.outputs.id}/overview'
    ownerName: catalogOwnerName
    ownerEmail: empty(catalogOwnerEmail) ? publisherEmail : catalogOwnerEmail
  }
}

// ── azd contract ────────────────────────────────────────────────
output AZURE_LOCATION string = location
output AZURE_TENANT_ID string = subscription().tenantId
output AZURE_RESOURCE_GROUP string = rg.name

// ── consumed by hooks/postprovision.sh and by humans ────────────
output APIM_NAME string = gateway.outputs.name
output APIM_GATEWAY_URL string = gateway.outputs.gatewayUrl
output GATEWAY_HOST string = gatewayHost
output LEARN_MCP_ENDPOINT string = learnMcpEndpoint
output MCP_GALLERY_URL string = 'https://${gatewayHost}/gallery'
output API_CENTER_NAME string = catalog.outputs.name
output API_CENTER_LOCATION string = catalog.outputs.location
output API_CENTER_PORTAL_URL string = catalog.outputs.portalUrl
output API_CENTER_MCP_REGISTRY_URL string = catalog.outputs.mcpRegistryUrl
output MCP_API_APP_ID string = mcpApiAppId
output REQUIRED_SCOPE string = requiredScope
