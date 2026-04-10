// Requires Azure CLI 2.47+ with Bicep support. If deploy fails with "unrecognized template parameter 'using...'",
// use parameters.dev.json instead (ARM JSON — works with all supported CLIs).
using './main.bicep'

param namePrefix = 'nakama-dev'
param postgresAdminLogin = 'nakamaadmin'
// postgresAdminPassword must be supplied at deploy time (CLI or deploy.ps1).
param guessItAcrTag = 'v2'
// When deployContainerRegistry=false, Guess It uses this full image ref (external ACR).
// When deployContainerRegistry=true, nakamaGuessItImage is ignored; image is {deployed ACR}/guessItAcrRepository:guessItAcrTag.
param nakamaGuessItImage = 'nakamadevnhohuplm2htzk.azurecr.io/guessit-nakama:v2'
// Optional: enableGuessItNakama=false for relay-only (one app, one DB).
// Optional: deployContainerRegistry=true to create ACR in the RG instead of using nakamaGuessItImage.
