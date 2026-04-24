<#
    Interactive picker for winget packages.

    Loads `config/winget_packages.json`, shows an Out-GridView grid so you can
    select exactly what you want phase 02 to install, and rewrites the JSON
    with your selection.

    Re-run any time to change the list. Run this BEFORE `00_bootstrap.ps1`.

    Usage:
        .\bootstrap\select_packages.ps1
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

$pkgFile = Join-Path $PSScriptRoot "config\winget_packages.json"
if (-not (Test-Path $pkgFile)) { throw "Package list not found at $pkgFile" }

$all = Get-Content $pkgFile -Raw | ConvertFrom-Json
Write-Info "Loaded $($all.Count) package(s) from $pkgFile"

if (-not (Get-Command Out-GridView -ErrorAction SilentlyContinue)) {
    Write-Warn "Out-GridView is not available in this shell."
    Write-Warn "Run this script from Windows PowerShell 5.1, or install the"
    Write-Warn "Microsoft.PowerShell.GraphicalTools module for PowerShell 7."
    return
}

$view = $all | ForEach-Object {
    [PSCustomObject]@{
        Name     = $_.name
        Id       = $_.id
        Optional = if ($_.optional) { 'yes' } else { '' }
    }
}

$title = "Select packages to install — OK keeps selected, Cancel aborts (Ctrl+A = all)"
$picked = $view | Out-GridView -Title $title -OutputMode Multiple

if (-not $picked) {
    Write-Warn "No selection made — package list unchanged."
    return
}

$byId = @{}
foreach ($p in $all) { $byId[$p.id] = $p }
$result = foreach ($row in $picked) { $byId[$row.Id] }

$result | ConvertTo-Json -Depth 4 | Set-Content $pkgFile -Encoding UTF8
Write-Ok "Saved $($result.Count) package(s) to $pkgFile"
Write-Info "Phase 02 (02_install_tools.ps1) will install exactly this set on next run."
