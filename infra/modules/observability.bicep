// Telemetry substrate.
//
// Application Insights is not decoration here. The whole governance claim is
// "you can tell who called which tool", and that claim is only true because the
// gateway policies write validated Entra claims into custom dimensions. Without
// this module the policies still run, but the audit trail has no destination.

param location string
param tags object
param workspaceName string
param appInsightsName string

@description('Log retention. 30 days is the free-tier ceiling and plenty for a proof.')
param retentionInDays int = 30

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: workspaceName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    // Required for the trace policy to surface user claims as custom dimensions.
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

output workspaceId string = workspace.id
output workspaceName string = workspace.name
output appInsightsId string = appInsights.id
output appInsightsName string = appInsights.name
output connectionString string = appInsights.properties.ConnectionString
output instrumentationKey string = appInsights.properties.InstrumentationKey
