#Requires -Version 5.1
<#
.SYNOPSIS
    Choose which winget packages phase 03 installs.

.DESCRIPTION
    Toggles the 'enabled' flag on entries in config/winget_packages.json. The
    catalog itself is never shrunk.

    That is the point of the rewrite. The previous version wrote back only the
    packages you selected, so everything you deselected was deleted from the
    catalog permanently - there was no way to ever re-enable it, and the file
    drifted further from the full list on every run.

    Works in PowerShell 7 as well as 5.1. Out-GridView only exists on 5.1 (or via
    Microsoft.PowerShell.GraphicalTools), so this falls back to
    Out-ConsoleGridView from Microsoft.PowerShell.ConsoleGuiTools, and then to a
    plain text picker that needs nothing installed at all.

.PARAMETER Category
    Only show packages in these categories.

.PARAMETER EnableAll
    Enable every package without showing a UI.

.PARAMETER List
    Print the current catalog and exit.

.EXAMPLE
    .\bootstrap\select_packages.ps1
    Pick interactively with whichever UI is available.

.EXAMPLE
    .\bootstrap\select_packages.ps1 -Category terraform,kubernetes
    Only revisit the IaC and Kubernetes entries.

.EXAMPLE
    .\bootstrap\select_packages.ps1 -List
    Show what is currently enabled.
#>
[CmdletBinding()]
param(
    [string[]]$Category,
    [switch]$EnableAll,
    [switch]$List
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\Common.ps1')
Initialize-BootstrapState | Out-Null

$catalogPath = Join-Path $PSScriptRoot 'config\winget_packages.json'
if (-not (Test-Path -LiteralPath $catalogPath)) {
    throw "Package catalog not found at $catalogPath"
}

$catalog = Read-JsonFile -Path $catalogPath
$packages = @(Get-PropertyOrDefault -InputObject $catalog -Name 'packages' -Default @())
if ($packages.Count -eq 0) {
    throw "No packages found in $catalogPath"
}

Write-Info "$($packages.Count) package(s) in $catalogPath"

# ---------------------------------------------------------------------------
# -List
# ---------------------------------------------------------------------------

if ($List) {
    $rows = foreach ($p in $packages) {
        [PSCustomObject]@{
            Enabled  = if (Get-PropertyOrDefault -InputObject $p -Name 'enabled' -Default $true) { 'yes' } else { '' }
            Optional = if (Get-PropertyOrDefault -InputObject $p -Name 'optional' -Default $false) { 'yes' } else { '' }
            Category = Get-PropertyOrDefault -InputObject $p -Name 'category' -Default 'other'
            Name     = Get-PropertyOrDefault -InputObject $p -Name 'name' -Default ''
            Id       = Get-PropertyOrDefault -InputObject $p -Name 'id' -Default ''
        }
    }
    $rows | Sort-Object Category, Name | Format-Table -AutoSize
    $on = @($rows | Where-Object { $_.Enabled -eq 'yes' }).Count
    Write-Host ''
    Write-Info "$on of $($packages.Count) enabled."
    return
}

# Work out which entries are in scope for editing. Anything out of scope keeps
# its current flag untouched.
$inScope = New-Object System.Collections.ArrayList
foreach ($p in $packages) {
    $cat = [string](Get-PropertyOrDefault -InputObject $p -Name 'category' -Default 'other')
    if ($Category -and ($Category -notcontains $cat)) { continue }
    [void]$inScope.Add($p)
}

if ($inScope.Count -eq 0) {
    Write-Warn "No packages matched category: $($Category -join ', ')"
    $allCats = ($packages | ForEach-Object { Get-PropertyOrDefault -InputObject $_ -Name 'category' -Default 'other' } |
        Sort-Object -Unique) -join ', '
    Write-Info "Available categories: $allCats"
    return
}

# ---------------------------------------------------------------------------
# Save
# ---------------------------------------------------------------------------

function Save-Selection {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$EnabledIds)

    $enabledSet = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $EnabledIds) { [void]$enabledSet.Add($id) }

    $scopeIds = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $inScope) {
        [void]$scopeIds.Add([string](Get-PropertyOrDefault -InputObject $p -Name 'id' -Default ''))
    }

    $changed = 0
    foreach ($p in $packages) {
        $id = [string](Get-PropertyOrDefault -InputObject $p -Name 'id' -Default '')
        if (-not $id -or -not $scopeIds.Contains($id)) { continue }

        $was = [bool](Get-PropertyOrDefault -InputObject $p -Name 'enabled' -Default $true)
        $now = $enabledSet.Contains($id)
        if ($was -ne $now) { $changed++ }
        # Every entry keeps its place in the catalog; only the flag moves.
        $p['enabled'] = $now
    }

    [void](Backup-File -Path $catalogPath)
    Write-JsonFile -Path $catalogPath -Object $catalog

    $total = @($packages | Where-Object { Get-PropertyOrDefault -InputObject $_ -Name 'enabled' -Default $true }).Count
    Write-Ok "$changed flag(s) changed; $total of $($packages.Count) package(s) now enabled."
    Write-Info 'Apply with:  .\bootstrap\00_bootstrap.ps1 -Phase 03'
}

# ---------------------------------------------------------------------------
# -EnableAll
# ---------------------------------------------------------------------------

if ($EnableAll) {
    $ids = foreach ($p in $inScope) { [string](Get-PropertyOrDefault -InputObject $p -Name 'id' -Default '') }
    Save-Selection -EnabledIds @($ids | Where-Object { $_ })
    return
}

# ---------------------------------------------------------------------------
# Interactive
# ---------------------------------------------------------------------------

$rows = foreach ($p in $inScope) {
    [PSCustomObject]@{
        Name     = [string](Get-PropertyOrDefault -InputObject $p -Name 'name' -Default '')
        Category = [string](Get-PropertyOrDefault -InputObject $p -Name 'category' -Default 'other')
        Optional = if (Get-PropertyOrDefault -InputObject $p -Name 'optional' -Default $false) { 'yes' } else { '' }
        Id       = [string](Get-PropertyOrDefault -InputObject $p -Name 'id' -Default '')
        Enabled  = if (Get-PropertyOrDefault -InputObject $p -Name 'enabled' -Default $true) { 'yes' } else { '' }
    }
}
$rows = @($rows | Sort-Object Category, Name)

$title = 'Select the packages to ENABLE - anything left unselected is disabled, not deleted'

$picked = $null
$usedGrid = $false

if (Get-Command Out-GridView -ErrorAction SilentlyContinue) {
    Write-Info 'Out-GridView: Ctrl+A selects all, Ctrl+Click toggles, OK saves.'
    $picked = $rows | Out-GridView -Title $title -OutputMode Multiple
    $usedGrid = $true
} elseif (Get-Command Out-ConsoleGridView -ErrorAction SilentlyContinue) {
    Write-Info 'Out-ConsoleGridView: Space toggles, Enter saves, Ctrl+C cancels.'
    $picked = $rows | Out-ConsoleGridView -Title $title -OutputMode Multiple
    $usedGrid = $true
} else {
    Write-Info 'No grid UI available. Install one for a nicer experience:'
    Write-Info '  Install-Module Microsoft.PowerShell.ConsoleGuiTools -Scope CurrentUser'
    Write-Host ''

    # Text fallback: show the list with numbers, take a toggle expression.
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $mark = if ($rows[$i].Enabled -eq 'yes') { '[x]' } else { '[ ]' }
        Write-Host ('  {0,3}. {1} {2,-42} {3}' -f ($i + 1), $mark, $rows[$i].Name, $rows[$i].Category)
    }
    Write-Host ''
    Write-Host '  Enter numbers to TOGGLE (e.g. "3 7 12" or "3-9"), "all", "none", or blank to keep as-is.'
    $answer = Read-Host '  Toggle'

    $enabled = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rows) { if ($r.Enabled -eq 'yes') { [void]$enabled.Add($r.Id) } }

    if ($answer -and $answer.Trim()) {
        $trimmed = $answer.Trim()
        if ($trimmed -eq 'all') {
            $enabled.Clear()
            foreach ($r in $rows) { [void]$enabled.Add($r.Id) }
        } elseif ($trimmed -eq 'none') {
            $enabled.Clear()
        } else {
            foreach ($token in ($trimmed -split '[,\s]+')) {
                if (-not $token) { continue }
                $indices = @()
                if ($token -match '^(\d+)-(\d+)$') {
                    $indices = [int]$Matches[1]..[int]$Matches[2]
                } elseif ($token -match '^\d+$') {
                    $indices = @([int]$token)
                } else {
                    Write-Warn "Ignoring '$token' - not a number or range."
                    continue
                }
                foreach ($n in $indices) {
                    if ($n -lt 1 -or $n -gt $rows.Count) {
                        Write-Warn "Ignoring $n - out of range."
                        continue
                    }
                    $id = $rows[$n - 1].Id
                    if ($enabled.Contains($id)) { [void]$enabled.Remove($id) } else { [void]$enabled.Add($id) }
                }
            }
        }
    }

    Save-Selection -EnabledIds @($enabled)
    return
}

if ($usedGrid) {
    # Cancel returns nothing. An empty OK is indistinguishable from cancel through
    # Out-GridView, so treat it as "leave things alone" rather than disabling
    # everything, which would be an expensive misunderstanding.
    if (-not $picked) {
        Write-Warn 'Nothing selected (or cancelled) - the catalog was left unchanged.'
        Write-Info 'To genuinely disable everything in scope, edit the JSON directly.'
        return
    }
    Save-Selection -EnabledIds @($picked | ForEach-Object { $_.Id })
}
