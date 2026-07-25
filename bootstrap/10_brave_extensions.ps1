#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
    Phase 10 - Brave extension policy.

    The lists live in config/brave_extensions.json.

    The change from the original: only security-relevant extensions get
    force-installed. ExtensionInstallForcelist is machine-wide policy - a
    force-installed extension cannot be disabled or removed by any user on the
    device until the policy is withdrawn. The original applied it to everything,
    including a YouTube tweak, a focus timer and a text-to-speech tool, making
    them permanent fixtures for every account on the machine.

    Personal extensions now use ExtensionSettings with installation_mode
    normal_installed instead: they still install automatically, but you keep the
    ability to disable or remove them.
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
Confirm-Admin -Context 'Phase 10 (Brave policy)'

$config = Get-BootstrapConfig -ConfigPath $ConfigPath -Root $PSScriptRoot

if (-not (Get-ConfigValue $config 'brave.applyPolicy' $true)) {
    Write-Skip 'Brave policy disabled in settings (brave.applyPolicy)'
    return
}

$catalogPath = Join-Path $PSScriptRoot 'config\brave_extensions.json'
if (-not (Test-Path -LiteralPath $catalogPath)) {
    Write-Fail "Brave extension catalog not found at $catalogPath"
    return
}
$catalog = Read-JsonFile -Path $catalogPath

$updateUrl  = [string](Get-PropertyOrDefault -InputObject $catalog -Name 'updateUrl' -Default 'https://clients2.google.com/service/update2/crx')
$forceList  = @(Get-PropertyOrDefault -InputObject $catalog -Name 'force'     -Default @())
$recommend  = @(Get-PropertyOrDefault -InputObject $catalog -Name 'recommend' -Default @())
$blocked    = @(Get-PropertyOrDefault -InputObject $catalog -Name 'blocked'   -Default @())

$policyRoot = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'
$forceKey   = "$policyRoot\ExtensionInstallForcelist"
$blockKey   = "$policyRoot\ExtensionInstallBlocklist"

foreach ($key in @($policyRoot, $forceKey, $blockKey)) {
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
}

# Record what is there now, so an unexpected entry someone else added is visible
# in the log before we replace the list.
function Get-ExistingPolicyValues {
    param([Parameter(Mandatory)][string]$Key)
    $values = New-Object System.Collections.ArrayList
    $item = Get-Item -Path $Key -ErrorAction SilentlyContinue
    if ($item) {
        foreach ($name in $item.Property) {
            $v = (Get-ItemProperty -Path $Key -Name $name -ErrorAction SilentlyContinue).$name
            if ($v) { [void]$values.Add([string]$v) }
        }
    }
    return $values
}

function Set-PolicyList {
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Values
    )
    # Numbered REG_SZ values starting at 1, per the Chromium policy format. The
    # list is rewritten wholesale so it reflects exactly what the catalog says.
    $item = Get-Item -Path $Key -ErrorAction SilentlyContinue
    if ($item) {
        foreach ($name in $item.Property) {
            Remove-ItemProperty -Path $Key -Name $name -ErrorAction SilentlyContinue
        }
    }
    $i = 1
    foreach ($v in $Values) {
        New-ItemProperty -Path $Key -Name "$i" -Value $v -PropertyType String -Force | Out-Null
        $i++
    }
}

# ---------------------------------------------------------------------------
# Force-installed (security only)
# ---------------------------------------------------------------------------

Write-Step 'Force-installed extensions (machine-wide policy)'

$existingForce = Get-ExistingPolicyValues -Key $forceKey
if ($existingForce.Count -gt 0) {
    Write-Info "Replacing $($existingForce.Count) existing forcelist entry/entries."
    foreach ($e in $existingForce) {
        $id = ($e -split ';')[0]
        $known = $forceList | Where-Object { (Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') -eq $id }
        if (-not $known) {
            Write-Warn "Forcelist entry '$id' is not in the catalog and will be removed."
        }
    }
}

$forceValues = New-Object System.Collections.ArrayList
if (Get-ConfigValue $config 'brave.forceInstallSecurityExtensions' $true) {
    foreach ($ext in $forceList) {
        $id = [string](Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default '')
        if (-not $id) { continue }
        [void]$forceValues.Add("$id;$updateUrl")
        $name = Get-PropertyOrDefault -InputObject $ext -Name 'name' -Default $id
        $why  = Get-PropertyOrDefault -InputObject $ext -Name 'why'  -Default ''
        Write-Ok "$name (not user-removable)"
        if ($why) { Write-Info "  $why" }
    }
} else {
    Write-Skip 'Force-install disabled in settings - the forcelist will be emptied.'
}
Set-PolicyList -Key $forceKey -Values $forceValues.ToArray()

# ---------------------------------------------------------------------------
# Recommended (installed, but user-removable)
# ---------------------------------------------------------------------------

Write-Step 'Recommended extensions (installed, user-removable)'

$extensionSettings = [ordered]@{}

if (Get-ConfigValue $config 'brave.recommendPersonalExtensions' $true) {
    foreach ($ext in $recommend) {
        $id = [string](Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default '')
        if (-not $id) { continue }
        $extensionSettings[$id] = [ordered]@{
            installation_mode = 'normal_installed'
            update_url        = $updateUrl
        }
        $name = Get-PropertyOrDefault -InputObject $ext -Name 'name' -Default $id
        $why  = Get-PropertyOrDefault -InputObject $ext -Name 'why'  -Default ''
        Write-Ok $name
        if ($why) { Write-Info "  $why" }
    }
} else {
    Write-Skip 'Recommended extensions disabled in settings'
}

# Blocked extensions are expressed in both places: ExtensionSettings so the
# intent is explicit, and ExtensionInstallBlocklist because it is the mechanism
# with the longest-standing support.
foreach ($ext in $blocked) {
    $id = [string](Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default '')
    if (-not $id) { continue }
    $extensionSettings[$id] = [ordered]@{ installation_mode = 'blocked' }
}

if ($extensionSettings.Count -gt 0) {
    # Chromium reads ExtensionSettings as a single REG_SZ holding a JSON object.
    $json = $extensionSettings | ConvertTo-Json -Depth 6 -Compress
    Set-ItemProperty -Path $policyRoot -Name 'ExtensionSettings' -Value $json -Type String
    Write-Ok "ExtensionSettings policy written ($($extensionSettings.Count) entries)"
} else {
    Remove-ItemProperty -Path $policyRoot -Name 'ExtensionSettings' -ErrorAction SilentlyContinue
    Write-Skip 'No ExtensionSettings policy needed'
}

# ---------------------------------------------------------------------------
# Blocklist
# ---------------------------------------------------------------------------

Write-Step 'Blocked extensions'

$blockValues = New-Object System.Collections.ArrayList
foreach ($ext in $blocked) {
    $id = [string](Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default '')
    if (-not $id) { continue }
    [void]$blockValues.Add($id)
    $name = Get-PropertyOrDefault -InputObject $ext -Name 'name' -Default $id
    $why  = Get-PropertyOrDefault -InputObject $ext -Name 'why'  -Default ''
    if ($why) { Write-Info "$name - $why" }
    else { Write-Info $name }
}
Set-PolicyList -Key $blockKey -Values $blockValues.ToArray()
Write-Ok "$($blockValues.Count) extension(s) blocked"

Write-Step 'Phase 10 complete'
Add-BootstrapNote 'Fully quit Brave (including the background process in the tray) for the extension policy to take effect. Check the result at brave://policy.'
