#Requires -Version 5.1
<#
    Phase 07 - VS Code extensions and settings.

    Extension list lives in config/vscode_extensions.json and the settings in
    config/vscode_settings.json, so both are data you can edit without touching
    PowerShell.

    Two behavioural changes from the original:

    * settings.json is merged, not replaced. The old version serialized a
      hashtable straight over the top of the file, discarding every setting the
      user had ever changed by hand. Now existing settings are read, ours are
      layered on, and the original is backed up first.
    * Extensions install in batches. `code` spawns a Node process per invocation,
      so installing ~60 extensions one at a time took minutes of pure process
      startup. One call with many --install-extension flags is dramatically
      faster.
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

if (-not (Test-CommandExists 'code')) {
    Write-Fail 'The "code" command is not on PATH. Launch VS Code once so it registers code.cmd, then re-run phase 07.'
    Add-BootstrapNote 'VS Code CLI missing: launch VS Code once, then run .\bootstrap\00_bootstrap.ps1 -Phase 07'
    return
}

$codeVersion = (& code --version 2>$null | Select-Object -First 1)
Write-Ok "VS Code $codeVersion"

# ---------------------------------------------------------------------------
# Load the extension catalog
# ---------------------------------------------------------------------------

$catalogPath = Join-Path $PSScriptRoot 'config\vscode_extensions.json'
if (-not (Test-Path -LiteralPath $catalogPath)) {
    Write-Fail "Extension catalog not found at $catalogPath"
    return
}
$catalog = Read-JsonFile -Path $catalogPath

$wanted     = New-Object System.Collections.ArrayList
$optionalOff = 0
$disabledOff = 0
$installOptional = Get-ConfigValue $config 'vscode.installOptional' $false

foreach ($ext in @(Get-PropertyOrDefault -InputObject $catalog -Name 'extensions' -Default @())) {
    $id = Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default ''
    if (-not $id) { continue }

    $enabled  = Get-PropertyOrDefault -InputObject $ext -Name 'enabled'  -Default $true
    $optional = Get-PropertyOrDefault -InputObject $ext -Name 'optional' -Default $false

    if (-not $enabled) { $disabledOff++; continue }
    if ($optional -and -not $installOptional) { $optionalOff++; continue }

    [void]$wanted.Add([ordered]@{
        Id       = $id
        Name     = Get-PropertyOrDefault -InputObject $ext -Name 'name'     -Default $id
        Category = Get-PropertyOrDefault -InputObject $ext -Name 'category' -Default 'other'
    })
}

$deprecated = @(Get-PropertyOrDefault -InputObject $catalog -Name 'deprecated' -Default @())

# code --list-extensions returns publisher.name in the publisher's canonical
# casing, which frequently differs from the catalog (HashiCorp.terraform vs
# hashicorp.terraform). Compare case-insensitively via a HashSet.
function Get-InstalledExtensionSet {
    $set = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    $listed = & code --list-extensions 2>$null
    if ($listed) {
        foreach ($line in $listed) {
            $trimmed = "$line".Trim()
            if ($trimmed) { [void]$set.Add($trimmed) }
        }
    }
    return $set
}

$installedSet = Get-InstalledExtensionSet
Write-Info "$($installedSet.Count) extension(s) currently installed."
Write-Info ("{0} wanted; {1} disabled, {2} optional and not requested." -f $wanted.Count, $disabledOff, $optionalOff)

# ---------------------------------------------------------------------------
# Remove deprecated extensions
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'vscode.removeDeprecatedExtensions' $true) {
    Write-Step 'Removing deprecated extensions'

    $removed = 0
    foreach ($dep in $deprecated) {
        $id = Get-PropertyOrDefault -InputObject $dep -Name 'id' -Default ''
        if (-not $id) { continue }

        # Guard against a catalog mistake taking out something we want. The
        # Marketplace is case-insensitive, so 'hashicorp.hcl' and 'HashiCorp.HCL'
        # are the same extension - listing one for removal while wanting the
        # other would uninstall it on every run.
        $conflict = $wanted | Where-Object { $_.Id -ieq $id }
        if ($conflict) {
            Write-Warn "Catalog conflict: '$id' is in both the wanted and deprecated lists. Not removing it."
            continue
        }

        if (-not $installedSet.Contains($id)) { continue }

        & code --uninstall-extension $id 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $reason = Get-PropertyOrDefault -InputObject $dep -Name 'reason' -Default ''
            Write-Ok "Removed $id"
            if ($reason) { Write-Info "  $reason" }
            $removed++
        } else {
            Write-Warn "Could not uninstall $id"
        }
    }
    if ($removed -eq 0) { Write-Skip 'No deprecated extensions present' }
}

# ---------------------------------------------------------------------------
# Install extensions
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'vscode.installExtensions' $true) {
    Write-Step 'Installing extensions'

    $installedSet = Get-InstalledExtensionSet
    $missing = @($wanted | Where-Object { -not $installedSet.Contains($_.Id) })

    if ($missing.Count -eq 0) {
        Write-Skip "All $($wanted.Count) wanted extension(s) already installed"
    } else {
        Write-Info "$($missing.Count) to install; $($wanted.Count - $missing.Count) already present."

        # Batched rather than one process per extension. Batches are kept modest
        # so a single bad id only forces a small retry, and so progress is visible.
        $batchSize = 10
        $batches = [Math]::Ceiling($missing.Count / [double]$batchSize)

        for ($b = 0; $b -lt $batches; $b++) {
            $batch = @($missing | Select-Object -Skip ($b * $batchSize) -First $batchSize)

            Write-Progress -Activity 'Installing VS Code extensions' `
                -Status ("batch {0}/{1}" -f ($b + 1), $batches) `
                -PercentComplete ([int]((($b + 1) / [double]$batches) * 100))

            # Not named $args: that is an automatic variable and shadowing it
            # inside a script is a subtle way to break argument handling.
            $codeArgs = New-Object System.Collections.ArrayList
            foreach ($e in $batch) {
                [void]$codeArgs.Add('--install-extension')
                [void]$codeArgs.Add($e.Id)
            }
            [void]$codeArgs.Add('--force')

            & code @codeArgs 2>&1 | Out-Null
            $batchExit = $LASTEXITCODE

            # Trust the resulting state rather than the exit code: `code` returns
            # non-zero if any single id in the batch failed, without saying which.
            $installedSet = Get-InstalledExtensionSet
            foreach ($e in $batch) {
                if ($installedSet.Contains($e.Id)) {
                    Write-Ok "$($e.Name) [$($e.Category)]"
                } else {
                    Write-Warn "$($e.Name) ($($e.Id)) did not install"
                }
            }
            if ($batchExit -ne 0) {
                Write-Verbose "Batch $($b + 1) exited with $batchExit"
            }
        }
        Write-Progress -Activity 'Installing VS Code extensions' -Completed

        $installedSet = Get-InstalledExtensionSet
        $stillMissing = @($wanted | Where-Object { -not $installedSet.Contains($_.Id) })
        if ($stillMissing.Count -gt 0) {
            Add-BootstrapNote ("VS Code extensions that failed to install: " +
                (($stillMissing | ForEach-Object { $_.Id }) -join ', '))
        } else {
            Write-Ok "All $($wanted.Count) wanted extension(s) present"
        }
    }
} else {
    Write-Skip 'Extension install disabled in settings'
}

# ---------------------------------------------------------------------------
# settings.json
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'vscode.writeSettings' $true) {
    Write-Step 'VS Code settings'

    $settingsSource = Join-Path $PSScriptRoot 'config\vscode_settings.json'
    if (-not (Test-Path -LiteralPath $settingsSource)) {
        Write-Warn "Settings template not found at $settingsSource"
    } else {
        $ourSettings = Read-JsonFile -Path $settingsSource -StripComments

        # Values that come from bootstrap.settings.json rather than the template,
        # so font and theme can be changed without editing the template.
        $fontFamily = [string](Get-ConfigValue $config 'vscode.fontFamily' "'JetBrainsMono Nerd Font', Consolas, monospace")
        $colorTheme = [string](Get-ConfigValue $config 'vscode.colorTheme' 'One Dark Pro Darker')
        $ourSettings['editor.fontFamily'] = $fontFamily
        $ourSettings['terminal.integrated.fontFamily'] = $fontFamily
        $ourSettings['workbench.colorTheme'] = $colorTheme

        $userDir = Join-Path $env:APPDATA 'Code\User'
        if (-not (Test-Path -LiteralPath $userDir)) {
            New-Item -ItemType Directory -Force -Path $userDir | Out-Null
        }
        $settingsPath = Join-Path $userDir 'settings.json'

        $existed = Test-Path -LiteralPath $settingsPath
        # VS Code writes settings.json as JSONC, so comments must be stripped
        # before parsing. They are lost on write - which is why a backup is taken.
        # A null result means the existing file could not be parsed and was
        # deliberately left alone rather than replaced.
        $merged = Merge-JsonFile -Path $settingsPath -Values $ourSettings -StripComments

        if ($null -eq $merged) {
            Write-Warn 'VS Code settings were not applied. Your existing settings.json is unchanged.'
        } elseif ($existed) {
            Write-Ok "Merged $($ourSettings.Count) setting(s) into $settingsPath"
            Write-Info 'Your existing settings were preserved; only the keys above were overwritten.'
            Write-Info 'Terraform, Bicep and Azure Pipelines each get a formatter, tab size and schema mapping.'
        } else {
            Write-Ok "Wrote $settingsPath"
            Write-Info 'Terraform, Bicep and Azure Pipelines each get a formatter, tab size and schema mapping.'
        }
    }
}

Write-Step 'Phase 07 complete'
Add-BootstrapNote 'Sign in to GitHub Copilot in VS Code (Command Palette > "GitHub Copilot: Sign In") to activate Copilot and Copilot Chat.'
Add-BootstrapNote 'Infracost needs a free API key once: run "infracost auth login" in a terminal.'
