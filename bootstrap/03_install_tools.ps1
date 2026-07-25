#Requires -Version 5.1
<#
    Phase 03 - Install tools with winget.

    Reads config/winget_packages.json and installs everything flagged enabled.
    Install detection is per-package via `winget list --exact --id`, replacing the
    old approach of substring-matching ids against the raw text of `winget list`.
    That was wrong in both directions: it produced false positives (the id
    AgileBits.1Password matched the row for AgileBits.1Password.CLI, so the
    desktop app was silently never installed) and it broke whenever the console
    was narrow enough for winget to truncate the ID column.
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

if (-not (Test-CommandExists 'winget')) {
    Write-Fail 'winget is not available. Install App Installer from the Microsoft Store, then re-run this phase.'
    return
}

# ---------------------------------------------------------------------------
# Load the catalog
# ---------------------------------------------------------------------------

$catalogPath = Join-Path $PSScriptRoot 'config\winget_packages.json'
if (-not (Test-Path -LiteralPath $catalogPath)) {
    Write-Fail "Package catalog not found at $catalogPath"
    return
}

$catalog = Read-JsonFile -Path $catalogPath

# Accept the current { "packages": [...] } shape and the older bare-array shape,
# so an existing checkout with a hand-edited file still works.
$allPackages = $null
if ($catalog -is [System.Collections.IDictionary]) {
    $allPackages = Get-PropertyOrDefault -InputObject $catalog -Name 'packages' -Default @()
} else {
    $allPackages = $catalog
}
$allPackages = @($allPackages)

if ($allPackages.Count -eq 0) {
    Write-Fail "No packages found in $catalogPath"
    return
}

$installOptional = Get-ConfigValue $config 'packages.installOptional' $false

$queue = New-Object System.Collections.ArrayList
$skippedDisabled = 0
$skippedOptional = 0

foreach ($pkg in $allPackages) {
    $id = Get-PropertyOrDefault -InputObject $pkg -Name 'id' -Default ''
    if (-not $id) { continue }

    # These property reads are the reason Get-PropertyOrDefault exists. Reading
    # $pkg.enabled directly on a JSON-derived object that lacks the key throws
    # PropertyNotFoundException under StrictMode - and the original script did
    # exactly that from inside a catch block, so the first failed install ended
    # the entire bootstrap with a misleading error.
    $enabled  = Get-PropertyOrDefault -InputObject $pkg -Name 'enabled'  -Default $true
    $optional = Get-PropertyOrDefault -InputObject $pkg -Name 'optional' -Default $false

    if (-not $enabled) { $skippedDisabled++; continue }
    if ($optional -and -not $installOptional) { $skippedOptional++; continue }

    [void]$queue.Add([ordered]@{
        Id       = $id
        Name     = Get-PropertyOrDefault -InputObject $pkg -Name 'name'     -Default $id
        Category = Get-PropertyOrDefault -InputObject $pkg -Name 'category' -Default 'other'
        Scope    = Get-PropertyOrDefault -InputObject $pkg -Name 'scope'    -Default ''
        Version  = Get-PropertyOrDefault -InputObject $pkg -Name 'version'  -Default ''
        Optional = $optional
    })
}

Write-Info ("{0} package(s) queued; {1} disabled, {2} optional and not requested." -f `
    $queue.Count, $skippedDisabled, $skippedOptional)
if (-not $installOptional -and $skippedOptional -gt 0) {
    Write-Info 'Set packages.installOptional = true in bootstrap.settings.json to include the optional ones.'
}

# Refresh the winget source once up front. A stale source is the usual cause of
# "no package found" (0x8A150014) on an id that really does exist.
try {
    & winget source update --accept-source-agreements 2>&1 | Out-Null
    Write-Ok 'winget sources refreshed'
} catch {
    Write-Warn "Could not refresh winget sources: $($_.Exception.Message)"
}

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------

$installed = 0
$failed    = New-Object System.Collections.ArrayList
$index     = 0
$lastCategory = ''

foreach ($pkg in $queue) {
    $index++

    if ($pkg.Category -ne $lastCategory) {
        Write-Host ''
        Write-Host "  -- $($pkg.Category) --" -ForegroundColor DarkCyan
        $lastCategory = $pkg.Category
    }

    Write-Progress -Activity 'Installing tools' `
        -Status ("{0} ({1}/{2})" -f $pkg.Name, $index, $queue.Count) `
        -PercentComplete ([int](($index / $queue.Count) * 100))

    $splat = @{
        Id       = $pkg.Id
        Name     = $pkg.Name
        Optional = [bool]$pkg.Optional
    }
    if ($pkg.Scope)   { $splat['Scope']   = $pkg.Scope }
    if ($pkg.Version) { $splat['Version'] = $pkg.Version }

    $ok = Install-WingetPackage @splat
    if ($ok) {
        $installed++
    } elseif (-not $pkg.Optional) {
        [void]$failed.Add($pkg.Name)
    }
}

Write-Progress -Activity 'Installing tools' -Completed

# Freshly installed tools are on the machine PATH in the registry but not in this
# process yet. Refresh so later phases can call git, az, code and friends.
Update-SessionPath

Write-Step 'Phase 03 summary'
Write-Ok "$installed of $($queue.Count) package(s) present or installed"

if ($failed.Count -gt 0) {
    Write-Warn "Failed: $($failed -join ', ')"
    Write-Info 'Re-run just this phase with:  .\bootstrap\00_bootstrap.ps1 -Phase 03'
    Add-BootstrapNote "Packages that failed to install: $($failed -join ', ')"
}
