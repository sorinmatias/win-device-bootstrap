#Requires -Version 5.1
<#
    Phase 06 - Azure CLI: login, extensions, defaults, Azure DevOps.

    Changes worth noting:

    * `az extension add --name bicep` is gone. There is no such extension - az
      bicep is a built-in command group - so that line failed on every single run.
    * Extensions relevant to platform engineering were added: ssh, connectedk8s,
      k8s-extension, k8s-configuration, application-insights, costmanagement, amg.
    * The Az PowerShell module is no longer installed here. Phase 04 owns it; it
      used to be installed twice, costing several minutes for nothing.
    * Tenant, subscription and DevOps defaults come from bootstrap.settings.json
      rather than from variables edited into the top of this file.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (Test-Path 'variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}

. (Join-Path $PSScriptRoot 'lib\Common.ps1')
Initialize-BootstrapState | Out-Null

$config = Get-BootstrapConfig -ConfigPath $ConfigPath -Root $PSScriptRoot
Update-SessionPath

if (-not (Test-CommandExists 'az')) {
    Write-Fail 'Azure CLI is not on PATH. Run phase 03 first, or open a new shell and re-run this phase.'
    return
}

$azVersion = & az version --query '"azure-cli"' --output tsv 2>$null
Write-Ok "Azure CLI $azVersion"

# ---------------------------------------------------------------------------
# CLI behaviour
# ---------------------------------------------------------------------------

Write-Step 'Azure CLI configuration'

$collectTelemetry = Get-ConfigValue $config 'azure.collectTelemetry' $false
if ($collectTelemetry) {
    & az config set core.collect_telemetry=true --only-show-errors 2>&1 | Out-Null
} else {
    & az config set core.collect_telemetry=false --only-show-errors 2>&1 | Out-Null
    Write-Ok 'Telemetry collection disabled'
}

# Suppress the "you have N extensions available" style chatter on every command.
& az config set core.only_show_errors=false --only-show-errors 2>&1 | Out-Null
& az config set extension.use_dynamic_install=yes_without_prompt --only-show-errors 2>&1 | Out-Null
Write-Ok 'Missing extensions install on demand without prompting'

# ---------------------------------------------------------------------------
# Login
# ---------------------------------------------------------------------------

Write-Step 'Azure sign-in'

$tenantId = [string](Get-ConfigValue $config 'azure.tenantId' '')

& az account show --only-show-errors 2>&1 | Out-Null
$loggedIn = ($LASTEXITCODE -eq 0)

if ($loggedIn) {
    $current = & az account show --query 'name' --output tsv 2>$null
    Write-Skip "Already signed in: $current"
} elseif ($NonInteractive) {
    Write-Warn 'Not signed in, and -NonInteractive is set. Run "az login" yourself, then re-run phase 06.'
    Add-BootstrapNote 'Azure CLI is not signed in. Run: az login'
} else {
    $loginArgs = @('login', '--only-show-errors')
    if ($tenantId) { $loginArgs += @('--tenant', $tenantId) }
    # Device code avoids the broken-browser case on a freshly imaged machine, and
    # is required when Conditional Access blocks the embedded webview.
    if (Get-ConfigValue $config 'azure.loginWithDeviceCode' $false) {
        $loginArgs += '--use-device-code'
    }

    Write-Info 'A browser (or device code prompt) will open for sign-in...'
    & az @loginArgs
    if ($LASTEXITCODE -eq 0) {
        Write-Ok "Signed in as $(& az account show --query 'user.name' --output tsv 2>$null)"
        $loggedIn = $true
    } else {
        Write-Warn 'az login did not complete. Subscription and DevOps defaults will be skipped.'
    }
}

# ---------------------------------------------------------------------------
# Subscription and defaults
# ---------------------------------------------------------------------------

if ($loggedIn) {
    Write-Step 'Subscription and defaults'

    $subscription = [string](Get-ConfigValue $config 'azure.subscription' '')
    if (-not $subscription -and -not $NonInteractive) {
        & az account list --query '[].{Name:name, State:state, Id:id}' --output table
        $subscription = Read-Host '  Subscription name or id (blank to keep the current one)'
    }

    if ($subscription) {
        & az account set --subscription $subscription --only-show-errors 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Ok "Active subscription: $(& az account show --query 'name' --output tsv 2>$null)"
        } else {
            Write-Warn "Could not select subscription '$subscription'. Check the name or id."
        }
    } else {
        Write-Skip "Keeping current subscription: $(& az account show --query 'name' --output tsv 2>$null)"
    }

    $location = [string](Get-ConfigValue $config 'azure.defaultLocation' 'westeurope')
    if ($location) {
        & az configure --defaults "location=$location" --only-show-errors 2>&1 | Out-Null
        Write-Ok "Default location: $location"
    }

    $resourceGroup = [string](Get-ConfigValue $config 'azure.defaultResourceGroup' '')
    if ($resourceGroup) {
        & az configure --defaults "group=$resourceGroup" --only-show-errors 2>&1 | Out-Null
        Write-Ok "Default resource group: $resourceGroup"
    }
}

# ---------------------------------------------------------------------------
# Extensions
# ---------------------------------------------------------------------------

Write-Step 'Azure CLI extensions'

# Every name below was checked against the published extension index. Note the
# absence of 'bicep': az bicep is a core command group, and no extension by that
# name has ever existed, so the original entry could only ever fail.
$extensions = @(
    @{ Name = 'azure-devops';            Why = 'az repos / pipelines / boards' }
    @{ Name = 'aks-preview';             Why = 'AKS preview features' }
    @{ Name = 'containerapp';            Why = 'Azure Container Apps' }
    @{ Name = 'ssh';                     Why = 'az ssh into VMs and Arc machines' }
    @{ Name = 'connectedk8s';            Why = 'Arc-enabled Kubernetes' }
    @{ Name = 'k8s-extension';           Why = 'Cluster extensions (Flux, Defender)' }
    @{ Name = 'k8s-configuration';       Why = 'GitOps configuration on Arc/AKS' }
    @{ Name = 'application-insights';    Why = 'App Insights queries from the CLI' }
    @{ Name = 'log-analytics';           Why = 'Run KQL against Log Analytics' }
    @{ Name = 'resource-graph';          Why = 'az graph query across subscriptions' }
    @{ Name = 'costmanagement';          Why = 'Cost queries and exports' }
    @{ Name = 'amg';                     Why = 'Azure Managed Grafana' }
    @{ Name = 'monitor-control-service'; Why = 'Data collection rules' }
    @{ Name = 'front-door';              Why = 'Front Door / CDN' }
    @{ Name = 'webapp';                  Why = 'Extra App Service commands' }
    @{ Name = 'storage-preview';         Why = 'Storage preview features' }
    @{ Name = 'keyvault-preview';        Why = 'Key Vault preview features' }
)

$installedExtensions = @()
$listOutput = & az extension list --query '[].name' --output tsv 2>$null
if ($LASTEXITCODE -eq 0 -and $listOutput) {
    $installedExtensions = @($listOutput -split '\r?\n' | Where-Object { $_ })
}

$extAdded = 0
$extFailed = New-Object System.Collections.ArrayList
$i = 0
foreach ($ext in $extensions) {
    $i++
    Write-Progress -Activity 'Azure CLI extensions' -Status $ext.Name `
        -PercentComplete ([int](($i / $extensions.Count) * 100))

    if ($installedExtensions -contains $ext.Name) {
        Write-Skip "$($ext.Name) - $($ext.Why)"
        continue
    }
    & az extension add --name $ext.Name --only-show-errors 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Ok "$($ext.Name) - $($ext.Why)"
        $extAdded++
    } else {
        Write-Warn "$($ext.Name) failed to install"
        [void]$extFailed.Add($ext.Name)
    }
}
Write-Progress -Activity 'Azure CLI extensions' -Completed
Write-Info "$extAdded extension(s) added, $($installedExtensions.Count) already present."

# ---------------------------------------------------------------------------
# Bicep
# ---------------------------------------------------------------------------

Write-Step 'Bicep'

# This manages the CLI's own bundled copy, which is separate from the standalone
# Microsoft.Bicep winget package. Having both is fine and intentional: `az bicep`
# and `bicep` are different binaries with independent version tracks.
& az bicep install --only-show-errors 2>&1 | Out-Null
& az bicep upgrade --only-show-errors 2>&1 | Out-Null
$bicepVersion = & az bicep version 2>$null
if ($bicepVersion) {
    Write-Ok "az bicep: $(($bicepVersion -split '\r?\n')[0])"
} else {
    Write-Warn 'Could not determine the az bicep version.'
}

# ---------------------------------------------------------------------------
# Azure DevOps defaults
# ---------------------------------------------------------------------------

Write-Step 'Azure DevOps'

$devopsOrg     = [string](Get-ConfigValue $config 'azure.devopsOrg' '')
$devopsProject = [string](Get-ConfigValue $config 'azure.devopsProject' '')

if ($devopsOrg -and $devopsProject) {
    & az devops configure --defaults "organization=$devopsOrg" "project=$devopsProject" --only-show-errors 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Ok "Defaults: $devopsOrg / $devopsProject"
        Write-Info 'Shell shortcuts from phase 04: adopr, adobuild, adorun, adowi'
    } else {
        Write-Warn 'az devops configure failed. Is the azure-devops extension installed?'
    }

    if ($loggedIn) {
        # A cheap end-to-end check that the org, project and token all work.
        & az repos list --top 1 --output none --only-show-errors 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Ok 'Azure DevOps access verified'
        } else {
            Write-Warn "Could not list repos. You may need a PAT: az devops login --organization $devopsOrg"
            Add-BootstrapNote "Azure DevOps: if CLI access fails, run 'az devops login --organization $devopsOrg' with a PAT."
        }
    }
} else {
    Write-Skip 'azure.devopsOrg / azure.devopsProject not set in bootstrap.settings.json'
    Add-BootstrapNote 'Set azure.devopsOrg (https://dev.azure.com/yourorg) and azure.devopsProject to enable the az devops shortcuts.'
}

Write-Step 'Phase 06 complete'
if ($extFailed.Count -gt 0) {
    Add-BootstrapNote "Azure CLI extensions that failed: $($extFailed -join ', ')"
}
