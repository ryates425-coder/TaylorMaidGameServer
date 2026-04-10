param location string
param serverName string
param adminLogin string
@secure()
param adminPassword string
param skuName string
param storageGB int
@description('Logical database names on this server (e.g. nakama for relay-only; add nakama_guessit for Guess It).')
param databaseNames array

// Allow connections from Azure-hosted services (including Container Apps egress).
// For stricter production setups, replace with private networking + private endpoint.
resource server 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = {
  name: serverName
  location: location
  sku: {
    name: skuName
    tier: 'Burstable'
  }
  properties: {
    version: '16'
    administratorLogin: adminLogin
    administratorLoginPassword: adminPassword
    storage: {
      storageSizeGB: storageGB
    }
    backup: {
      backupRetentionDays: 7
      geoRedundantBackup: 'Disabled'
    }
    highAvailability: {
      mode: 'Disabled'
    }
    authConfig: {
      activeDirectoryAuth: 'Disabled'
      passwordAuth: 'Enabled'
    }
  }
}

resource firewallAzure 'Microsoft.DBforPostgreSQL/flexibleServers/firewallRules@2024-08-01' = {
  parent: server
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

resource db 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2024-08-01' = [for dbName in databaseNames: {
  parent: server
  name: dbName
  properties: {}
}]

output serverId string = server.id
output serverFqdn string = server.properties.fullyQualifiedDomainName
output serverName string = server.name
