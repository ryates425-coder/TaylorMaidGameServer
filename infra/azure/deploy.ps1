#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Nakama (Container Apps + PostgreSQL Flexible Server) to a resource group.

.EXAMPLE
  .\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword (Read-Host -AsSecureString)

.EXAMPLE
  $pg = ConvertTo-SecureString "YourStrongPassword123!" -AsPlainText -Force
  .\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword $pg -NakamaConsolePassword $pg

.EXAMPLE
  # Option B: use parameters.dev.json (recommended). postgresAdminPassword still from -PostgresAdminPassword only.
  $pg = Read-Host -AsSecureString "Postgres password"
  .\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword $pg `
    -ParametersFile "parameters.dev.json"

.EXAMPLE
  .\deploy.ps1 ... -GuessItAcrTag "v2" -NakamaGuessItImage "myregistry.azurecr.io/guessit-nakama:v2"
#>
param(
    [Parameter(Mandatory = $true)]
    [string] $ResourceGroupName,

    [Parameter(Mandatory = $true)]
    [string] $Location,

    [Parameter(Mandatory = $true)]
    [SecureString] $PostgresAdminPassword,

    [string] $NamePrefix = "nakama-dev",

    [SecureString] $NakamaConsolePassword,

    [string] $NakamaGuessItImage = "",

    [string] $GuessItAcrTag = "",

    [bool] $EnableGuessItNakama = $true,

    [bool] $DeployContainerRegistry = $false,

    [string] $TemplateFile = (Join-Path $PSScriptRoot "main.bicep"),

    [string] $ParametersFile = ""
)

$ErrorActionPreference = "Stop"

$BSTR = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($PostgresAdminPassword)
$plainPg = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($BSTR)

$deploymentName = "nakama-deploy-{0:yyyyMMddHHmmss}" -f (Get-Date)

$azArgs = @(
    "deployment", "group", "create"
    "--name", $deploymentName
    "--resource-group", $ResourceGroupName
    "--template-file", $TemplateFile
)

if ($ParametersFile) {
    $paramPath = if ([System.IO.Path]::IsPathRooted($ParametersFile)) { $ParametersFile } else { Join-Path $PSScriptRoot $ParametersFile }
    if (-not (Test-Path -LiteralPath $paramPath)) {
        throw "Parameters file not found: $paramPath"
    }
    $azArgs += "--parameters"
    $azArgs += "@$paramPath"
    $azArgs += "postgresAdminPassword=$plainPg"
    if ($NakamaConsolePassword) {
        $BSTR2 = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($NakamaConsolePassword)
        $plainConsole = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($BSTR2)
        $azArgs += "nakamaConsolePassword=$plainConsole"
    }
    Write-Host "Using parameters file: $paramPath"
} else {
    $paramArgs = @(
        "namePrefix=$NamePrefix"
        "postgresAdminPassword=$plainPg"
    )
    if ($NakamaConsolePassword) {
        $BSTR2 = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($NakamaConsolePassword)
        $plainConsole = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($BSTR2)
        $paramArgs += "nakamaConsolePassword=$plainConsole"
    }
    $paramArgs += "enableGuessItNakama=$($EnableGuessItNakama.ToString().ToLowerInvariant())"
    $paramArgs += "deployContainerRegistry=$($DeployContainerRegistry.ToString().ToLowerInvariant())"
    if ($NakamaGuessItImage) {
        $paramArgs += "nakamaGuessItImage=$NakamaGuessItImage"
    }
    if ($GuessItAcrTag) {
        $paramArgs += "guessItAcrTag=$GuessItAcrTag"
    }
    $azArgs += "--parameters"
    $azArgs += $paramArgs
}

Write-Host "Ensuring resource group $ResourceGroupName in $Location..."
az group create --name $ResourceGroupName --location $Location | Out-Null

Write-Host "Deploying Bicep as $deploymentName (this may take several minutes)..."
# Windows PowerShell 5.1: `& az $array` does not reliably pass every element to native az.exe,
# which breaks `.bicepparam` (`--parameters @file`). Use Start-Process so each entry is one argv.
$azCmd = (Get-Command az -ErrorAction Stop).Source
$deployProc = Start-Process -FilePath $azCmd -ArgumentList $azArgs -Wait -NoNewWindow -PassThru
if ($deployProc.ExitCode -ne 0) {
    exit $deployProc.ExitCode
}

Write-Host "`nOutputs:"
az deployment group show --resource-group $ResourceGroupName --name $deploymentName --query properties.outputs -o json
