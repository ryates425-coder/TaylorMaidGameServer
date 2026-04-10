// Nakama on Azure: PostgreSQL Flexible Server + Key Vault + Container Apps
// See DEPLOY.md for prerequisites and commands.

targetScope = 'resourceGroup'

@description('Azure region for all resources.')
param location string = resourceGroup().location

@description('Prefix for resource names (letters and numbers, no spaces). Keep this short so relay Container App names stay <= 32 characters (relay uses namePrefix + "-nakama-" + 13-char suffix).')
param namePrefix string = 'nakama-dev'

@description('PostgreSQL administrator login (Azure Flexible Server: plain username, not user@server).')
@minLength(1)
param postgresAdminLogin string = 'nakamaadmin'

@secure()
@description('PostgreSQL administrator password. Stored in Key Vault after deploy; avoid characters that break URL encoding in DB addresses (@, :, /) or URL-encode.')
param postgresAdminPassword string

@secure()
@description('Optional Nakama console password (HTTP basic). If empty, no console secret is created in Key Vault.')
param nakamaConsolePassword string = ''

@description('Stock Nakama image for relay clients (LocXX, Look Out Below, etc.).')
param nakamaImage string = 'registry.heroiclabs.com/heroiclabs/nakama:3.37.0'

@description('Guess It Nakama image when deployContainerRegistry is false, or override path when deploying ACR (see guessItAcrRepository / guessItAcrTag).')
param nakamaGuessItImage string = nakamaImage

@description('When true, deploys Azure Container Registry in this resource group and grants the Container Apps identity AcrPull. Guess It image becomes {loginServer}/{guessItAcrRepository}:{guessItAcrTag}.')
param deployContainerRegistry bool = false

@description('ACR SKU when deployContainerRegistry is true.')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param acrSku string = 'Basic'

@description('Repository name for the Guess It image in ACR (no server or tag).')
param guessItAcrRepository string = 'guessit-nakama'

@description('Tag for the Guess It image in ACR.')
param guessItAcrTag string = 'v2'

@description('When true, deploys a second Container App + database + Key Vault URL for Guess It (--runtime.path).')
param enableGuessItNakama bool = true

@description('Minimum Nakama replicas (each app scales independently with the same bounds).')
param nakamaMinReplicas int = 1

@description('Maximum Nakama replicas.')
param nakamaMaxReplicas int = 3

@description('PostgreSQL SKU (Burstable tier for dev/test).')
param postgresSkuName string = 'Standard_B1ms'

@description('PostgreSQL storage size in GB.')
param postgresStorageGB int = 32

var uniqueSuffix = uniqueString(resourceGroup().id, namePrefix)
var postgresServerName = '${namePrefix}-pg-${uniqueSuffix}'
var caeName = '${namePrefix}-cae-${uniqueSuffix}'
var relayAppName = '${namePrefix}-nakama-${uniqueSuffix}'
// Container App names must be <= 32 chars (and meet Azure naming rules). uniqueSuffix is 13 chars.
var guessitAppName = '${take(namePrefix, 10)}-ng-${uniqueSuffix}'
var logName = '${namePrefix}-logs-${uniqueSuffix}'
// Key Vault name: 3-24 chars, alphanumeric globally unique
var keyVaultName = take('kv${uniqueSuffix}', 24)
var identityName = '${namePrefix}-nakama-id-${uniqueSuffix}'

// ACR name: 5-50 alphanumeric, globally unique (hyphens removed from namePrefix).
var acrNameJoined = replace(replace(toLower('${namePrefix}${uniqueSuffix}'), '-', ''), '_', '')
var acrNamePadded = length(acrNameJoined) < 5 ? '${acrNameJoined}registry' : acrNameJoined
// Ensure min length 5 for ACR naming rules even if inputs are degenerate.
var acrRegistryNameCandidate = length(acrNamePadded) < 5 ? 'acr${uniqueSuffix}' : acrNamePadded
var acrRegistryNameTaken = take(acrRegistryNameCandidate, 50)
var acrRegistryName = length(acrRegistryNameTaken) < 5 ? 'acr${uniqueSuffix}' : acrRegistryNameTaken

var hasConsoleSecret = length(nakamaConsolePassword) > 0
var databaseNames = enableGuessItNakama ? [ 'nakama', 'nakama_guessit' ] : [ 'nakama' ]

module identity 'modules/identity.bicep' = {
  name: 'identity'
  params: {
    location: location
    identityName: identityName
  }
}

module acr 'modules/acr.bicep' = if (deployContainerRegistry) {
  name: 'acr'
  params: {
    location: location
    registryName: acrRegistryName
    skuName: acrSku
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

// Resolved Guess It image: ACR path when registry is deployed; otherwise nakamaGuessItImage param.
#disable-next-line BCP318
var effectiveGuessItImage = deployContainerRegistry ? '${acr.outputs.loginServer}/${guessItAcrRepository}:${guessItAcrTag}' : nakamaGuessItImage

// Hostname of ACR from image ref so Container Apps can bind the UAMI for pulls (configuration.registries).
var guessItAcrPullServer = (enableGuessItNakama && contains(effectiveGuessItImage, '.azurecr.io'))
  ? split(effectiveGuessItImage, '/')[0]
  : ''

module postgres 'modules/postgres.bicep' = {
  name: 'postgres'
  params: {
    location: location
    serverName: postgresServerName
    adminLogin: postgresAdminLogin
    adminPassword: postgresAdminPassword
    skuName: postgresSkuName
    storageGB: postgresStorageGB
    databaseNames: databaseNames
  }
}

var nakamaDatabaseAddress = '${postgresAdminLogin}:${postgresAdminPassword}@${postgres.outputs.serverFqdn}:5432/nakama?sslmode=require'
var guessitDatabaseAddress = '${postgresAdminLogin}:${postgresAdminPassword}@${postgres.outputs.serverFqdn}:5432/nakama_guessit?sslmode=require'

module keyvault 'modules/keyvault.bicep' = {
  name: 'keyvault'
  params: {
    location: location
    vaultName: keyVaultName
    databaseAddress: nakamaDatabaseAddress
    consolePassword: nakamaConsolePassword
    storeConsoleSecret: hasConsoleSecret
    managedIdentityPrincipalId: identity.outputs.principalId
    enableGuessItNakama: enableGuessItNakama
    guessitDatabaseAddress: enableGuessItNakama ? guessitDatabaseAddress : ''
  }
}

module containerApps 'modules/container-apps.bicep' = {
  name: 'containerApps'
  dependsOn: deployContainerRegistry ? [acr] : []
  params: {
    location: location
    environmentName: caeName
    relayAppName: relayAppName
    logAnalyticsName: logName
    nakamaRelayImage: nakamaImage
    userAssignedIdentityId: identity.outputs.id
    databaseKeyVaultUrl: keyvault.outputs.databaseKeyVaultUrl
    consoleKeyVaultUrl: keyvault.outputs.consoleKeyVaultUrl
    useConsoleSecret: hasConsoleSecret
    minReplicas: nakamaMinReplicas
    maxReplicas: nakamaMaxReplicas
    enableGuessItNakama: enableGuessItNakama
    guessitAppName: guessitAppName
    nakamaGuessItImage: effectiveGuessItImage
    guessitDatabaseKeyVaultUrl: keyvault.outputs.guessitDatabaseKeyVaultUrl
    guessItAcrPullServer: guessItAcrPullServer
  }
}

output postgresServerName string = postgres.outputs.serverName
output keyVaultName string = keyvault.outputs.vaultName
output keyVaultUri string = keyvault.outputs.vaultUri
output managedIdentityName string = identityName
output managedIdentityId string = identity.outputs.id
// Relay (stock Nakama)
output nakamaAppFqdn string = containerApps.outputs.appFqdn
output nakamaApiUrl string = 'https://${containerApps.outputs.appFqdn}'
output nakamaGrpcHost string = containerApps.outputs.appFqdn
// Guess It (runtime module)
output nakamaGuessItAppFqdn string = enableGuessItNakama ? containerApps.outputs.guessitAppFqdn : ''
output nakamaGuessItApiUrl string = enableGuessItNakama ? 'https://${containerApps.outputs.guessitAppFqdn}' : ''
output nakamaGuessItGrpcHost string = enableGuessItNakama ? containerApps.outputs.guessitAppFqdn : ''
#disable-next-line BCP318
output acrLoginServer string = deployContainerRegistry ? acr.outputs.loginServer : ''
#disable-next-line BCP318
output acrName string = deployContainerRegistry ? acr.outputs.registryNameOut : ''
#disable-next-line BCP318
output acrGuessItImage string = (deployContainerRegistry && enableGuessItNakama) ? effectiveGuessItImage : ''
