param location string
param environmentName string
param relayAppName string
param logAnalyticsName string
param nakamaRelayImage string
param userAssignedIdentityId string
param databaseKeyVaultUrl string
param consoleKeyVaultUrl string
param useConsoleSecret bool
param minReplicas int
param maxReplicas int

@description('Second Nakama app (Guess It runtime module). When false, only relay/stock Nakama is deployed.')
param enableGuessItNakama bool = false
param guessitAppName string = ''
param nakamaGuessItImage string = ''
param guessitDatabaseKeyVaultUrl string = ''

@description('ACR login server (hostname only, e.g. myregistry.azurecr.io) for Guess It image pulls using the user-assigned identity. Required for private ACR; leave empty for public images.')
param guessItAcrPullServer string = ''

resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: logAnalyticsName
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource env 'Microsoft.App/managedEnvironments@2023-05-01' = {
  name: environmentName
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalytics.properties.customerId
        sharedKey: logAnalytics.listKeys().primarySharedKey
      }
    }
  }
}

var secretsRelayDb = [
  {
    name: 'nakama-db'
    keyVaultUrl: databaseKeyVaultUrl
    identity: userAssignedIdentityId
  }
]

var secretsRelayWithConsole = concat(
  secretsRelayDb,
  [
    {
      name: 'nakama-console'
      keyVaultUrl: consoleKeyVaultUrl
      identity: userAssignedIdentityId
    }
  ]
)

var secretsGuessitDb = [
  {
    name: 'nakama-db'
    keyVaultUrl: guessitDatabaseKeyVaultUrl
    identity: userAssignedIdentityId
  }
]

var secretsGuessitWithConsole = concat(
  secretsGuessitDb,
  [
    {
      name: 'nakama-console'
      keyVaultUrl: consoleKeyVaultUrl
      identity: userAssignedIdentityId
    }
  ]
)

// Nakama 3.37 defaults socket.max_message_size_bytes to 4096; authoritative match payloads exceed that.
var nakamaSocketOpts = ' --socket.max_message_size_bytes 262144 --socket.read_buffer_size_bytes 65536 --socket.write_buffer_size_bytes 65536'
var relayArgsNoConsole = '/nakama/nakama migrate up --database.address "$NAKAMA_DB" && exec /nakama/nakama --name nakama1 --database.address "$NAKAMA_DB" --logger.level INFO --session.token_expiry_sec 7200${nakamaSocketOpts}'
var relayArgsConsole = '/nakama/nakama migrate up --database.address "$NAKAMA_DB" && exec /nakama/nakama --name nakama1 --database.address "$NAKAMA_DB" --logger.level INFO --console.username admin --console.password "$NAKAMA_CONSOLE_PW" --session.token_expiry_sec 7200${nakamaSocketOpts}'
var guessitArgsNoConsole = '/nakama/nakama migrate up --database.address "$NAKAMA_DB" && exec /nakama/nakama --name guessit1 --database.address "$NAKAMA_DB" --logger.level INFO --session.token_expiry_sec 7200 --runtime.path /nakama/data/modules${nakamaSocketOpts}'
var guessitArgsConsole = '/nakama/nakama migrate up --database.address "$NAKAMA_DB" && exec /nakama/nakama --name guessit1 --database.address "$NAKAMA_DB" --logger.level INFO --console.username admin --console.password "$NAKAMA_CONSOLE_PW" --session.token_expiry_sec 7200 --runtime.path /nakama/data/modules${nakamaSocketOpts}'

// Container Apps needs an explicit registry binding to use the UAMI for ACR pulls (AcrPull RBAC alone is not enough).
var guessItRegistries = length(guessItAcrPullServer) > 0 ? [
  {
    server: guessItAcrPullServer
    identity: userAssignedIdentityId
  }
] : []

resource appRelay 'Microsoft.App/containerApps@2023-05-01' = {
  name: relayAppName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${userAssignedIdentityId}': {}
    }
  }
  properties: {
    managedEnvironmentId: env.id
    configuration: {
      ingress: {
        external: true
        targetPort: 7350
        transport: 'Auto'
        allowInsecure: false
      }
      secrets: useConsoleSecret ? secretsRelayWithConsole : secretsRelayDb
    }
    template: {
      scale: {
        minReplicas: minReplicas
        maxReplicas: maxReplicas
      }
      containers: [
        {
          name: 'nakama'
          image: nakamaRelayImage
          command: [
            '/bin/sh'
            '-ecx'
          ]
          args: useConsoleSecret
            ? [relayArgsConsole]
            : [relayArgsNoConsole]
          env: useConsoleSecret
            ? [
                {
                  name: 'NAKAMA_DB'
                  secretRef: 'nakama-db'
                }
                {
                  name: 'NAKAMA_CONSOLE_PW'
                  secretRef: 'nakama-console'
                }
              ]
            : [
                {
                  name: 'NAKAMA_DB'
                  secretRef: 'nakama-db'
                }
              ]
          probes: [
            {
              type: 'Liveness'
              httpGet: {
                path: '/'
                port: 7350
                scheme: 'HTTP'
              }
              initialDelaySeconds: 45
              periodSeconds: 15
              failureThreshold: 6
            }
            {
              type: 'Readiness'
              httpGet: {
                path: '/'
                port: 7350
                scheme: 'HTTP'
              }
              initialDelaySeconds: 15
              periodSeconds: 10
              failureThreshold: 6
            }
          ]
          resources: {
            cpu: 1
            memory: '2Gi'
          }
        }
      ]
    }
  }
}

resource appGuessIt 'Microsoft.App/containerApps@2023-05-01' = if (enableGuessItNakama) {
  name: guessitAppName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${userAssignedIdentityId}': {}
    }
  }
  properties: {
    managedEnvironmentId: env.id
    configuration: {
      ingress: {
        external: true
        targetPort: 7350
        transport: 'Auto'
        allowInsecure: false
      }
      secrets: useConsoleSecret ? secretsGuessitWithConsole : secretsGuessitDb
      registries: guessItRegistries
    }
    template: {
      scale: {
        minReplicas: minReplicas
        maxReplicas: maxReplicas
      }
      containers: [
        {
          name: 'nakama'
          image: nakamaGuessItImage
          command: [
            '/bin/sh'
            '-ecx'
          ]
          args: useConsoleSecret
            ? [guessitArgsConsole]
            : [guessitArgsNoConsole]
          env: useConsoleSecret
            ? [
                {
                  name: 'NAKAMA_DB'
                  secretRef: 'nakama-db'
                }
                {
                  name: 'NAKAMA_CONSOLE_PW'
                  secretRef: 'nakama-console'
                }
              ]
            : [
                {
                  name: 'NAKAMA_DB'
                  secretRef: 'nakama-db'
                }
              ]
          probes: [
            {
              type: 'Liveness'
              httpGet: {
                path: '/'
                port: 7350
                scheme: 'HTTP'
              }
              initialDelaySeconds: 45
              periodSeconds: 15
              failureThreshold: 6
            }
            {
              type: 'Readiness'
              httpGet: {
                path: '/'
                port: 7350
                scheme: 'HTTP'
              }
              initialDelaySeconds: 15
              periodSeconds: 10
              failureThreshold: 6
            }
          ]
          resources: {
            cpu: 1
            memory: '2Gi'
          }
        }
      ]
    }
  }
}

output appFqdn string = appRelay.properties.configuration.ingress.fqdn
// When enableGuessItNakama is true, appGuessIt is always deployed; Bicep cannot prove that for the conditional symbol.
#disable-next-line BCP318
output guessitAppFqdn string = enableGuessItNakama ? appGuessIt.properties.configuration.ingress.fqdn : ''
