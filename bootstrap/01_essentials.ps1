#Requires -Version 5.1
<#
    Phase 01 - Essentials: an editor and an assistant, first.

    Why this runs before everything else, including the Windows features phase:
    if a later phase misbehaves on your particular machine, you want the tools to
    diagnose and fix it already installed. Waiting until phase 03 to get VS Code
    means the one moment you need an editor is the one moment you do not have one.

    So this phase installs the short list of things that make the rest of the run
    debuggable:

        VS Code             an editor
        Claude Code CLI     an assistant that can read and edit these scripts
        Git                 so a fix can be committed, or the repo re-cloned
        PowerShell 7        a better host than the 5.1 that shipped with Windows
        Windows Terminal    somewhere decent to run it

    It also installs the AI-assistant VS Code extensions, so the in-editor path
    works too and not just the CLI.

    Membership is not hardcoded here: it is the entries flagged "priority": true
    in config/winget_packages.json and config/vscode_extensions.json. That keeps a
    single catalog rather than a second list that drifts out of sync. Phase 03
    installs everything else and skips whatever this phase already did.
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
    Write-Fail 'winget is not available. Install App Installer from the Microsoft Store, then re-run.'
    return
}

# ---------------------------------------------------------------------------
# Priority packages
# ---------------------------------------------------------------------------

Write-Step 'Essential tools'

$catalogPath = Join-Path $PSScriptRoot 'config\winget_packages.json'
if (-not (Test-Path -LiteralPath $catalogPath)) {
    Write-Fail "Package catalog not found at $catalogPath"
    return
}

$catalog = Read-JsonFile -Path $catalogPath
$allPackages = @(Get-PropertyOrDefault -InputObject $catalog -Name 'packages' -Default @())

$priority = New-Object System.Collections.ArrayList
foreach ($pkg in $allPackages) {
    $id = [string](Get-PropertyOrDefault -InputObject $pkg -Name 'id' -Default '')
    if (-not $id) { continue }
    if (-not (Get-PropertyOrDefault -InputObject $pkg -Name 'priority' -Default $false)) { continue }
    # A package disabled in the catalog stays disabled even if flagged priority -
    # the enabled flag is the user's decision and this phase does not override it.
    if (-not (Get-PropertyOrDefault -InputObject $pkg -Name 'enabled' -Default $true)) {
        Write-Skip "$(Get-PropertyOrDefault -InputObject $pkg -Name 'name' -Default $id) (disabled in the catalog)"
        continue
    }
    [void]$priority.Add([ordered]@{
        Id   = $id
        Name = [string](Get-PropertyOrDefault -InputObject $pkg -Name 'name' -Default $id)
    })
}

if ($priority.Count -eq 0) {
    Write-Warn 'No packages are flagged "priority" in winget_packages.json - nothing to do.'
} else {
    Write-Info "$($priority.Count) essential package(s) to check."

    $failed = New-Object System.Collections.ArrayList
    foreach ($pkg in $priority) {
        if (-not (Install-WingetPackage -Id $pkg.Id -Name $pkg.Name)) {
            [void]$failed.Add($pkg.Name)
        }
    }

    # Pick up the PATH entries the installers just wrote, so `code`, `git` and
    # `claude` are callable for the rest of this run.
    Update-SessionPath

    if ($failed.Count -gt 0) {
        Write-Warn "Essential packages that failed: $($failed -join ', ')"
        Write-Info 'The run continues, but later phases that need these will report problems.'
    }
}

# ---------------------------------------------------------------------------
# AI assistant VS Code extensions
# ---------------------------------------------------------------------------

Write-Step 'Assistant extensions'

# Respect the same switch phase 07 uses: if you have turned extension installs
# off, this phase should not quietly install some anyway.
if (-not (Get-ConfigValue $config 'vscode.installExtensions' $true)) {
    Write-Skip 'Extension install disabled in settings (vscode.installExtensions)'
} elseif (-not (Test-CommandExists 'code')) {
    # A user-scope VS Code install writes its bin directory to the user PATH, but
    # a brand new install occasionally is not visible until a new process starts.
    Write-Warn 'The "code" command is not on PATH yet, so extensions were skipped.'
    Write-Info 'Phase 07 installs the full extension set; run it from a new shell if this persists.'
    Add-BootstrapNote 'VS Code CLI was unavailable in phase 01. Run: .\bootstrap\00_bootstrap.ps1 -Phase 07'
} else {
    $extCatalogPath = Join-Path $PSScriptRoot 'config\vscode_extensions.json'
    $priorityExtensions = New-Object System.Collections.ArrayList

    if (Test-Path -LiteralPath $extCatalogPath) {
        $extCatalog = Read-JsonFile -Path $extCatalogPath
        foreach ($ext in @(Get-PropertyOrDefault -InputObject $extCatalog -Name 'extensions' -Default @())) {
            $id = [string](Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default '')
            if (-not $id) { continue }
            if (-not (Get-PropertyOrDefault -InputObject $ext -Name 'priority' -Default $false)) { continue }
            if (-not (Get-PropertyOrDefault -InputObject $ext -Name 'enabled' -Default $true)) { continue }
            [void]$priorityExtensions.Add([ordered]@{
                Id   = $id
                Name = [string](Get-PropertyOrDefault -InputObject $ext -Name 'name' -Default $id)
            })
        }
    }

    if ($priorityExtensions.Count -eq 0) {
        Write-Skip 'No extensions are flagged "priority" in vscode_extensions.json'
    } else {
        # code --list-extensions reports ids in the publisher's own casing, which
        # often differs from the catalog, so compare case-insensitively.
        $installed = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
        foreach ($line in @(& code --list-extensions 2>$null)) {
            $trimmed = "$line".Trim()
            if ($trimmed) { [void]$installed.Add($trimmed) }
        }

        $missing = @($priorityExtensions | Where-Object { -not $installed.Contains($_.Id) })
        if ($missing.Count -eq 0) {
            Write-Skip "All $($priorityExtensions.Count) assistant extension(s) already installed"
        } else {
            # One invocation for the whole (short) list. Phase 07 batches because
            # it handles ~60 extensions; here there are two or three, so a single
            # call is both simpler and sufficient.
            $codeArgs = New-Object System.Collections.ArrayList
            foreach ($e in $missing) {
                [void]$codeArgs.Add('--install-extension')
                [void]$codeArgs.Add($e.Id)
            }
            [void]$codeArgs.Add('--force')

            & code @codeArgs 2>&1 | Out-Null

            # Trust the resulting state rather than the exit code, which is
            # non-zero if any single id failed without saying which.
            $installed.Clear()
            foreach ($line in @(& code --list-extensions 2>$null)) {
                $trimmed = "$line".Trim()
                if ($trimmed) { [void]$installed.Add($trimmed) }
            }
            foreach ($e in $priorityExtensions) {
                if ($installed.Contains($e.Id)) { Write-Ok $e.Name }
                else { Write-Warn "$($e.Name) ($($e.Id)) did not install" }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Report what is now available
# ---------------------------------------------------------------------------

Write-Step 'Ready to assist'

foreach ($tool in @(
    @{ Command = 'code';   Label = 'VS Code' },
    @{ Command = 'claude'; Label = 'Claude Code CLI' },
    @{ Command = 'git';    Label = 'Git' },
    @{ Command = 'pwsh';   Label = 'PowerShell 7' }
)) {
    if (Test-CommandExists $tool.Command) {
        Write-Ok "$($tool.Label) is available as '$($tool.Command)'"
    } else {
        Write-Warn "$($tool.Label) is not callable yet ('$($tool.Command)' not on PATH)."
    }
}

if (Test-CommandExists 'claude') {
    Write-Info "If a later phase misbehaves, you can open this repo and ask for help:"
    Write-Info "  cd $(Split-Path -Parent $PSScriptRoot)"
    Write-Info '  claude'
    Add-BootstrapNote 'Claude Code needs a one-time sign-in: run "claude" in a terminal and follow the prompt.'
}

Write-Step 'Phase 01 complete'
