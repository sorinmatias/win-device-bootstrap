<#
    Phase 4 — Azure CLI: login, extensions, defaults, DevOps config
    EDIT the variables below before running.
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

# ── CONFIGURE THESE ──────────────────────────────────────────────────────────
$defaultLocation = "westeurope"
$defaultTenant   = ""    # Your AAD Tenant ID
$defaultSub      = ""    # Subscription name or ID
$devopsOrg       = ""    # e.g. https://dev.azure.com/myorg
$devopsProject   = ""    # e.g. MyProject
# ─────────────────────────────────────────────────────────────────────────────

$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { Write-Warn "az CLI not found — skipping."; return }
Write-Ok "Azure CLI: $(az version --query '"azure-cli"' -o tsv)"

$loggedIn = az account show 2>$null
if (-not $loggedIn) {
    if ($defaultTenant) { az login --tenant $defaultTenant } else { az login }
} else { Write-Ok "Already logged in: $(az account show --query 'name' -o tsv)" }

if ($defaultSub) {
    az account set --subscription $defaultSub; Write-Ok "Subscription: $defaultSub"
} else {
    az account list --query "[].{Name:name,State:state,ID:id}" --output table
    $s = Read-Host "Enter subscription name/ID (blank to skip)"
    if ($s) { az account set --subscription $s; Write-Ok "Subscription: $s" }
}

az configure --defaults location=$defaultLocation
Write-Ok "Default location: $defaultLocation"

$extensions = @("azure-devops","aks-preview","containerapp","bicep","front-door",
    "log-analytics","monitor-control-service","resource-graph","storage-preview","webapp","keyvault-preview")
$installed = az extension list --query "[].name" -o tsv 2>$null
foreach ($ext in $extensions) {
    if ($installed -contains $ext) { Write-Ok "[SKIP] $ext" }
    else { az extension add --name $ext --yes 2>$null; if ($LASTEXITCODE -eq 0) { Write-Ok $ext } else { Write-Warn "$ext failed" } }
}

az bicep install 2>$null; az bicep upgrade 2>$null; Write-Ok "Bicep: $(az bicep version 2>$null)"

if ($devopsOrg -and $devopsProject) {
    az devops configure --defaults organization=$devopsOrg project=$devopsProject
    Write-Ok "DevOps: $devopsOrg / $devopsProject"
} else { Write-Warn "Set `$devopsOrg and `$devopsProject to configure DevOps defaults." }

if (-not (Get-Module Az -ListAvailable)) {
    Install-Module -Name Az -Scope AllUsers -Force -AllowClobber; Write-Ok "Az PS module installed"
} else { Write-Ok "Az PS module already installed" }
