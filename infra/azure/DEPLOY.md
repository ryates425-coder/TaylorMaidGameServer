# Nakama on Azure — plan and deployment

This folder implements a **production-style** baseline: **Azure Database for PostgreSQL Flexible Server**, **Azure Key Vault** for runtime secrets, and **Azure Container Apps** running **Heroic Labs Nakama**.

By default the template deploys **two** Nakama Container Apps on a **shared** Log Analytics workspace and environment:

| App | Image (default) | Database | URL outputs | Purpose |
|-----|-----------------|----------|-------------|---------|
| **Relay** | `nakamaImage` → stock `heroiclabs/nakama:3.37.0` | `nakama` on the flexible server | `nakamaApiUrl`, `nakamaAppFqdn` | LocXX, Look Out Below, and other **relay-only** clients (no custom Go/Lua runtime). |
| **Guess It** | `nakamaGuessItImage` (defaults to same as relay until you set your ACR image) | `nakama_guessit` | `nakamaGuessItApiUrl`, `nakamaGuessItAppFqdn` | **Authoritative** Guess It module: image must include `backend.so` under `/nakama/data/modules`; container starts Nakama with `--runtime.path /nakama/data/modules`. |

Set **`enableGuessItNakama=false`** to deploy only the relay app and a single `nakama` database (previous one-app behavior).

## Architecture

| Layer | Choice | Notes |
|--------|--------|--------|
| Secrets | Azure Key Vault (RBAC) | `nakama-database-address` (relay DB URL), optional `nakama-guessit-database-address`, optional `nakama-console-password`. |
| Identity | User-assigned managed identity | Granted **Key Vault Secrets User** on the vault; Container Apps use it for `keyVaultUrl` secret refs. |
| Compute | Azure Container Apps | Two apps when Guess It is enabled; each has its own HTTPS FQDN. Ingress targets port **7350** (HTTP API / WebSocket). |
| Database | PostgreSQL Flexible Server (PG 16) | Databases `nakama` and, when enabled, `nakama_guessit`; same admin user; TLS required (`sslmode=require`). |
| Networking | Public PostgreSQL + “Azure services” firewall rule | Simplest path for Container Apps egress. Tighten later with **Private Link** + VNet integration. |
| Registry | `registry.heroiclabs.com` or ACR | Optional **deployed ACR** (`deployContainerRegistry=true`) with **AcrPull** for the Container Apps identity; or use an external registry and set `nakamaGuessItImage`. |

### How secrets flow

1. **Deploy time**: You still pass `postgresAdminPassword` (and optional console password) as **secure deployment parameters** so Bicep can create the PostgreSQL server and populate Key Vault secret values. These values are **not** kept in the Container App configuration as plain text; the app reads them from Key Vault at runtime.
2. **Runtime**: Each Container App’s user-assigned identity resolves Key Vault references and injects values as container secrets (`NAKAMA_DB`, etc.).
3. **Rotation**: Update the secret value in Key Vault (and PostgreSQL password if you rotate DB creds), then restart the Container App revision or let it pick up new versions depending on your process.

### Limitations to know

- **Single ingress port per app**: Each template exposes **7350** through Container Apps ingress. **gRPC (7349)** and the **dev console (7351)** are not fronted by this ingress. If you need gRPC from clients on the public internet, plan **Application Gateway**, **self-hosted Nakama on VMs/AKS with multiple ports**, or **client use of HTTP/WebSocket** where possible.
- **Password characters**: Avoid `@`, `:`, `/`, `?`, `&`, `%`, `$` in the PostgreSQL password, or ensure URL-encoding in the stored connection string when you set secrets manually.
- **Deployment permissions**: Creating the Key Vault **role assignment** for the managed identity requires rights such as **Owner** or **User Access Administrator** on the subscription or resource group (in addition to deploying resources).
- **Costs**: Key Vault, Flexible Server, Container Apps, and Log Analytics incur monthly charges; delete the resource group when not needed.

## Prerequisites

1. **Azure subscription** and [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (`az login`).
2. **Bicep** (installed with current Azure CLI: `az bicep install` if `az bicep build` fails).
3. A **strong** PostgreSQL admin password (store in a password manager).
4. Permission to assign RBAC roles (see above) if your subscription enforces custom RBAC policies.

### Optional: Azure Container Registry in this deployment

Set **`deployContainerRegistry=true`** to create an **Azure Container Registry** in the same resource group, grant the Container Apps **user-assigned identity** **AcrPull**, and point the Guess It app at **`{acrLoginServer}/{guessItAcrRepository}:{guessItAcrTag}`** (defaults: `guessit-nakama`, `v2`). Parameters: `acrSku` (`Basic` / `Standard` / `Premium`), `guessItAcrRepository`, `guessItAcrTag`.

1. Deploy with **`deployContainerRegistry=true`** (Guess It may fail until an image exists — expected).
2. Push your image, e.g.  
   `az acr login --name <acrName from output acrName>`  
   `docker tag guessit-nakama:local <acrLoginServer>/guessit-nakama:v2`  
   `docker push <acrLoginServer>/guessit-nakama:v2`  
   (Or set `guessItAcrTag` in Bicep / `parameters.dev.bicepparam` to match the tag you pushed.)
3. Restart the Guess It Container App or **re-run the deployment** so the revision pulls successfully.

Outputs: **`acrLoginServer`**, **`acrName`**, **`acrGuessItImage`** (full reference when Guess It is enabled).

When **`deployContainerRegistry` is true**, **`nakamaGuessItImage`** is **not** used; the image URL is derived from the new registry and `guessItAcrRepository` / `guessItAcrTag`.

For any **private** ACR image (`*.azurecr.io`), the template also sets **`configuration.registries`** on the Guess It Container App so it uses the **same user-assigned managed identity** to pull (**AcrPull** on the registry is still required). Without that binding, pulls fail with **`UNAUTHORIZED: authentication required`** even when RBAC looks correct.

### Pulling from an existing Azure Container Registry (external ACR)

If `nakamaGuessItImage` points at **your** ACR and you did **not** deploy ACR in this template, Container Apps must be allowed to pull it. Otherwise provisioning fails with **`UNAUTHORIZED: authentication required`**.

1. Build and push the image to your registry.
2. Grant the deployment’s **user-assigned managed identity** the **AcrPull** role on that registry (use `managedIdentityId` from outputs):

   ```powershell
   $identityId = "<paste managedIdentityId from outputs / Azure Portal>"
   $principalId = az identity show --ids $identityId --query principalId -o tsv
   $acrId = az acr show --name <acrName> --resource-group <acrResourceGroup> --query id -o tsv
   az role assignment create --assignee $principalId --role AcrPull --scope $acrId
   ```

3. Create a **new revision** of the Guess It Container App (re-run deployment or **Restart / Revision** in the portal).

For a one-off test without ACR RBAC, you can temporarily omit a custom image so Guess It uses the same public **relay** image as `nakamaImage` (no custom module until the image and AcrPull are ready).

## Deploy

### Option A — PowerShell helper

From `infra/azure`:

```powershell
.\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword (Read-Host -AsSecureString "Postgres admin password")
```

Optional Nakama console basic auth (creates `nakama-console-password` in Key Vault):

```powershell
$pg = Read-Host -AsSecureString "Postgres password"
$nc = Read-Host -AsSecureString "Nakama console password"
.\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword $pg -NakamaConsolePassword $nc
```

Guess It image on ACR (relay stays stock):

```powershell
.\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword $pg -NakamaGuessItImage "myregistry.azurecr.io/guessit-nakama:v2"
```

Use **`parameters.dev.json`** (edit `nakamaGuessItImage` / `guessItAcrTag` there if needed), then:

```powershell
.\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword $pg -ParametersFile "parameters.dev.json"
```

Relay only (one app, one database):

```powershell
.\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "eastus" -PostgresAdminPassword $pg -EnableGuessItNakama $false
```

Deploy **in-resource-group ACR** (Guess It uses `{loginServer}/guessit-nakama:v2` after you push that tag):

```powershell
.\deploy.ps1 -ResourceGroupName "rg-nakama-dev" -Location "southcentralus" -PostgresAdminPassword $pg -DeployContainerRegistry $true
```

### Option B — Azure CLI only

```powershell
az group create --name rg-nakama-dev --location eastus

az deployment group create `
  --resource-group rg-nakama-dev `
  --template-file main.bicep `
  --parameters namePrefix=nakama-dev postgresAdminPassword='YOUR_STRONG_PASSWORD'
```

Guess It custom image:

```powershell
az deployment group create `
  --resource-group rg-nakama-dev `
  --template-file main.bicep `
  --parameters namePrefix=nakama-dev postgresAdminPassword='YOUR_STRONG_PASSWORD' nakamaGuessItImage='myregistry.azurecr.io/guessit-nakama:v2'
```

With a **parameter file** (supply the password on the command line; do not store it in the file):

```powershell
az deployment group create `
  --resource-group rg-nakama-dev `
  --template-file main.bicep `
  --parameters @parameters.dev.json postgresAdminPassword='YOUR_STRONG_PASSWORD'
```

## After deployment

1. Read outputs: **`nakamaApiUrl`** (relay), **`nakamaGuessItApiUrl`** (Guess It, empty if disabled), **`acrLoginServer`** / **`acrName`** (when `deployContainerRegistry` is true), `keyVaultUri`, `managedIdentityId`, `keyVaultName`.
2. Smoke test: `curl -sS https://<nakamaAppFqdn>/` — expect HTTP **200** when Nakama is healthy; repeat for the Guess It FQDN if deployed.
3. Point **relay** clients at `nakamaApiUrl`. Point the **Guess It** native clients (**Android** / **iOS** in this repo) at **`nakamaGuessItApiUrl`**: use the **hostname only** from that URL, **port `443`**, and **TLS on** (parity with single-port HTTPS ingress).

### Key Vault secrets (reference)

| Secret name | Purpose |
|-------------|---------|
| `nakama-database-address` | Relay Nakama `database.address` (`.../nakama?sslmode=require`). |
| `nakama-guessit-database-address` | Guess It Nakama `database.address` (`.../nakama_guessit?sslmode=require`). Only when `enableGuessItNakama` is true. |
| `nakama-console-password` | Only if you passed a console password at deploy time. |

## Next steps (typical)

- **CI/CD**: Prefer **Azure Key Vault** + `az keyvault secret set` for rotations, or **deployment secrets** in your pipeline; avoid logging parameter values.
- **Custom domain + TLS**: Map a CNAME to each Container App FQDN; add managed certificates in Container Apps.
- **Hardening**: Private endpoints for PostgreSQL and Key Vault, Container Apps environment with internal-only ingress, and **CORS / API keys** as required by your client.
- **Monitoring**: Alerts on Container App restarts, Key Vault access anomalies, and PostgreSQL CPU/storage in Azure Monitor.

## Files

| File | Role |
|------|------|
| `main.bicep` | Entry template; wires modules and outputs. |
| `modules/identity.bicep` | User-assigned managed identity for Key Vault access. |
| `modules/keyvault.bicep` | Key Vault, secret values, RBAC for the identity (**Key Vault Secrets User**). |
| `modules/postgres.bicep` | PostgreSQL Flexible Server, firewall, `nakama` / `nakama_guessit` databases. |
| `modules/acr.bicep` | Optional ACR + **AcrPull** for the Container Apps managed identity. |
| `modules/container-apps.bicep` | Log Analytics, Container Apps env, relay + optional Guess It Nakama apps. |
| `parameters.dev.json` | **Recommended** non-secret defaults for `deploy.ps1 -ParametersFile` / `az deployment` (ARM JSON). |
| `parameters.dev.bicepparam` | Same defaults in Bicep form; needs a CLI that understands `.bicepparam` (use `.json` if you see `unrecognized template parameter 'using'`). |
| `deploy.ps1` | Creates resource group and runs deployment with secure password handling (uses `Start-Process` so `--parameters @*.bicepparam` works in Windows PowerShell 5.1). |

### Troubleshooting

- **`unrecognized template parameter 'using './main.bicep''`**: Azure CLI treated your file as **ARM JSON** instead of **`.bicepparam`** (wrong extension, old CLI, or bad argument passing). Use **`parameters.dev.json`** with `--parameters @parameters.dev.json` (see table above) — no Bicep parameter-file parser required for that file.

- **`ContainerAppOperationError` / `unable to pull image using Managed identity ... for registry *.azurecr.io`**: The Guess It app is configured to pull your private image with the deployment **user-assigned identity**, but that identity does not have **`AcrPull`** on that registry (or the assignment is on the wrong subscription/registry). Fix:

  ```powershell
  $rg = "rg-nakama-dev"   # resource group where the Nakama *stack* lives (identity is here)
  $identityName = "nakama-dev-nakama-id-nhohuplm2htzk"   # from error / Portal: Managed identities
  $acrName = "nakamadevnhohuplm2htzk"   # registry name only (no .azurecr.io)
  $acrRg = "<resource-group-that-owns-the-ACR>"   # often same as $rg, but may differ

  $identityId = az identity show --resource-group $rg --name $identityName --query id -o tsv
  $principalId = az identity show --ids $identityId --query principalId -o tsv
  $acrId = az acr show --name $acrName --resource-group $acrRg --query id -o tsv

  az role assignment create --assignee $principalId --role AcrPull --scope $acrId
  ```

  Wait a minute for RBAC to propagate, then start a new revision: **Container Apps → Guess It app → Revision management → Create new revision** (or re-run `deploy.ps1`). Confirm the image tag **`v2`** exists in the registry (`az acr repository show-tags --name $acrName --repository guessit-nakama`).
