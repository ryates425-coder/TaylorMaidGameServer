param location string
param vaultName string
@secure()
param databaseAddress string
@secure()
param consolePassword string
param storeConsoleSecret bool
param managedIdentityPrincipalId string

@description('When true, store a second Postgres URL for the Guess It Nakama Container App.')
param enableGuessItNakama bool = false

@secure()
@description('Full Nakama database.address for the Guess It database (ignored when enableGuessItNakama is false).')
param guessitDatabaseAddress string = ''

var roleKeyVaultSecretsUser = '4633458b-17de-408a-b874-0445c86b69e6'

resource kv 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: vaultName
  location: location
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enableSoftDelete: true
  }
}

resource secretDb 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: kv
  name: 'nakama-database-address'
  properties: {
    value: databaseAddress
  }
}

resource secretConsole 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (storeConsoleSecret) {
  parent: kv
  name: 'nakama-console-password'
  properties: {
    value: consolePassword
  }
}

resource secretGuessitDb 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = if (enableGuessItNakama) {
  parent: kv
  name: 'nakama-guessit-database-address'
  properties: {
    value: guessitDatabaseAddress
  }
}

// Container Apps uses this identity to read secrets at runtime (after deploy).
resource rbacSecretsUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kv.id, managedIdentityPrincipalId, roleKeyVaultSecretsUser)
  scope: kv
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleKeyVaultSecretsUser)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// Reference URLs (latest secret version) for Container Apps. vaultUri includes trailing slash from Azure.
output databaseKeyVaultUrl string = '${kv.properties.vaultUri}secrets/nakama-database-address'
output guessitDatabaseKeyVaultUrl string = enableGuessItNakama ? '${kv.properties.vaultUri}secrets/nakama-guessit-database-address' : ''
output consoleKeyVaultUrl string = storeConsoleSecret ? '${kv.properties.vaultUri}secrets/nakama-console-password' : ''
output vaultName string = kv.name
output vaultUri string = kv.properties.vaultUri
