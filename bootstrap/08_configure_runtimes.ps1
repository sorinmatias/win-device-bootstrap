#Requires -Version 5.1
<#
    Phase 08 - Node.js, Python and .NET.

    Substantive changes from the original:

    * No pip.ini with trusted-host. That setting told pip to accept pypi.org
      "even though it does not have valid or any HTTPS" - it disables certificate
      validation and permits plain HTTP, which opens every future pip install on
      the machine to package substitution. It was doing nothing useful, since the
      index-url alongside it was already the default.
    * Python CLI tools go through pipx, into isolated virtual environments,
      instead of being pip-installed into the system interpreter as administrator.
      Libraries are not installed globally at all - those belong in per-project
      virtual environments.
    * No azure-cli from pip. It was installed twice, once by winget and once here,
      leaving two az executables resolving unpredictably on PATH.
    * No global.json in the user profile. Because global.json resolution walks up
      the directory tree, one in %USERPROFILE% pinned every project anywhere under
      the profile to SDK 8 - silently cancelling out the newer SDK install.
    * .NET 10 is the default LTS. Note that 8 and 9 both reach end of support on
      2026-11-10, so 9 buys nothing over 8.
    * Azure Functions Core Tools is not installed here. winget owns it; it used to
      be installed three separate ways.
    * The aspire workload is gone - it no longer exists. Aspire ships as a NuGet
      referenced SDK plus a standalone CLI.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
if (Test-Path 'variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}

. (Join-Path $PSScriptRoot 'lib\Common.ps1')
Initialize-BootstrapState | Out-Null

$config = Get-BootstrapConfig -ConfigPath $ConfigPath -Root $PSScriptRoot
Update-SessionPath

# ===========================================================================
# Node.js
# ===========================================================================

# Turns 'azure-functions-core-tools@4' into 'azure-functions-core-tools' and
# leaves '@azure/static-web-apps-cli' intact. The original used the regex
# '@d.*' - missing the backslash before d - so it matched a literal "@d" and
# stripped nothing, and every scoped package looked uninstalled on every run.
function Get-NpmPackageName {
    param([Parameter(Mandatory)][string]$Spec)

    if ($Spec.StartsWith('@')) {
        $slash = $Spec.IndexOf('/')
        if ($slash -lt 0) { return $Spec }
        $scope = $Spec.Substring(0, $slash)
        $rest  = $Spec.Substring($slash + 1)
        $at    = $rest.IndexOf('@')
        if ($at -ge 0) { $rest = $rest.Substring(0, $at) }
        return "$scope/$rest"
    }
    $at = $Spec.IndexOf('@')
    if ($at -gt 0) { return $Spec.Substring(0, $at) }
    return $Spec
}

function Get-NpmGlobalPackages {
    $set = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    $json = & npm ls -g --depth=0 --json 2>$null
    if (-not $json) { return $set }
    try {
        $parsed = ($json | Out-String) | ConvertFrom-Json
        $deps = Get-PropertyOrDefault -InputObject $parsed -Name 'dependencies' -Default $null
        if ($deps) {
            foreach ($prop in $deps.PSObject.Properties) { [void]$set.Add($prop.Name) }
        }
    } catch {
        Write-Verbose "Could not parse npm global list: $($_.Exception.Message)"
    }
    return $set
}

if (Get-ConfigValue $config 'runtimes.installNode' $true) {
    Write-Step 'Node.js'

    if (-not (Test-CommandExists 'nvm')) {
        Write-Info 'nvm-windows not found - installing.'
        [void](Install-WingetPackage -Id 'CoreyButler.NVMforWindows' -Name 'nvm-windows')
        Update-SessionPath
    }

    if (-not (Test-CommandExists 'nvm')) {
        Write-Warn 'nvm is still not on PATH. Open a new shell and re-run phase 08.'
    } else {
        $nodeVersion = [string](Get-ConfigValue $config 'runtimes.nodeVersion' 'lts')

        # nvm install is idempotent; it reports an existing version rather than
        # reinstalling. The original guarded this with `$nvmList -notmatch "lts"`,
        # but `nvm list` only ever prints bare version numbers, never the string
        # "lts", so the check was always true and did nothing.
        & nvm install $nodeVersion 2>&1 | Out-Null
        & nvm use $nodeVersion 2>&1 | Out-Null
        Update-SessionPath

        if (Test-CommandExists 'node') {
            Write-Ok "Node $(& node --version 2>$null), npm $(& npm --version 2>$null)"
        } else {
            Write-Warn 'Node is installed but not yet on PATH for this session.'
        }

        if (Test-CommandExists 'npm') {
            $globals = @(Get-ConfigValue $config 'runtimes.npmGlobals' @())
            if ($globals.Count -gt 0) {
                $present = Get-NpmGlobalPackages
                $toInstall = New-Object System.Collections.ArrayList
                foreach ($spec in $globals) {
                    if (-not $spec) { continue }
                    $name = Get-NpmPackageName -Spec $spec
                    if ($present.Contains($name)) { Write-Skip $name }
                    else { [void]$toInstall.Add($spec) }
                }

                if ($toInstall.Count -gt 0) {
                    # One npm invocation for all of them: npm resolves the tree
                    # once instead of once per package.
                    Write-Info "Installing $($toInstall.Count) global package(s)..."
                    & npm install -g @($toInstall) --no-fund --no-audit 2>&1 | Out-Null
                    $present = Get-NpmGlobalPackages
                    foreach ($spec in $toInstall) {
                        $name = Get-NpmPackageName -Spec $spec
                        if ($present.Contains($name)) { Write-Ok $name }
                        else { Write-Warn "$name did not install" }
                    }
                } else {
                    Write-Skip 'All npm globals already present'
                }
            }
        }
    }
}

# ===========================================================================
# Python
# ===========================================================================

if (Get-ConfigValue $config 'runtimes.installPython' $true) {
    Write-Step 'Python'

    if (-not (Test-CommandExists 'python')) {
        $pythonPackage = [string](Get-ConfigValue $config 'runtimes.pythonPackage' 'Python.Python.3.13')
        [void](Install-WingetPackage -Id $pythonPackage -Name "Python ($pythonPackage)")
        Update-SessionPath
    }

    if (-not (Test-CommandExists 'python')) {
        Write-Warn 'Python is not on PATH yet. Open a new shell and re-run phase 08.'
    } else {
        $pyVersion = & python --version 2>&1
        Write-Ok "$pyVersion"

        & python -m pip install --upgrade pip --quiet --disable-pip-version-check 2>&1 | Out-Null
        Write-Ok 'pip upgraded'

        # pipx gives every CLI tool its own virtual environment, so ansible-lint
        # and checkov cannot fight over a shared dependency, and the system
        # interpreter stays clean. This is also what PEP 668 pushes you toward.
        if (-not (Test-CommandExists 'pipx')) {
            Write-Info 'Installing pipx...'
            & python -m pip install --user pipx --quiet --disable-pip-version-check 2>&1 | Out-Null
            & python -m pipx ensurepath 2>&1 | Out-Null
            Update-SessionPath
        }

        $pipxAvailable = Test-CommandExists 'pipx'
        if (-not $pipxAvailable) {
            # ensurepath edits the user PATH but this process may not see it yet;
            # fall back to invoking pipx through the interpreter.
            & python -m pipx --version 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $pipxAvailable = $true
                Write-Info 'Using "python -m pipx" - pipx.exe is not on PATH for this session yet.'
            }
        }

        if (-not $pipxAvailable) {
            Write-Warn 'pipx unavailable - skipping Python CLI tools. Re-run phase 08 from a new shell.'
        } else {
            $installedPipx = @()
            $pipxJson = if (Test-CommandExists 'pipx') { & pipx list --json 2>$null } else { & python -m pipx list --json 2>$null }
            if ($pipxJson) {
                try {
                    $parsed = ($pipxJson | Out-String) | ConvertFrom-Json
                    $venvs = Get-PropertyOrDefault -InputObject $parsed -Name 'venvs' -Default $null
                    if ($venvs) { $installedPipx = @($venvs.PSObject.Properties.Name) }
                } catch {
                    Write-Verbose "Could not parse pipx list: $($_.Exception.Message)"
                }
            }

            $tools = @(Get-ConfigValue $config 'runtimes.pythonCliTools' @())
            $i = 0
            foreach ($tool in $tools) {
                if (-not $tool) { continue }
                $i++
                Write-Progress -Activity 'Python CLI tools (pipx)' -Status $tool `
                    -PercentComplete ([int](($i / [double]$tools.Count) * 100))

                if ($installedPipx -contains $tool) { Write-Skip $tool; continue }

                if (Test-CommandExists 'pipx') { & pipx install $tool 2>&1 | Out-Null }
                else { & python -m pipx install $tool 2>&1 | Out-Null }

                if ($LASTEXITCODE -eq 0) { Write-Ok $tool }
                else { Write-Warn "$tool failed to install via pipx" }
            }
            Write-Progress -Activity 'Python CLI tools (pipx)' -Completed

            Write-Info 'Libraries (azure-identity, requests and so on) are intentionally not installed globally - create a venv per project.'
            Add-BootstrapNote 'Ansible runs from pipx (ansible-core) but cannot target Windows as a control node. For real playbook work, use WSL.'
        }
    }
}

# ===========================================================================
# .NET
# ===========================================================================

if (Get-ConfigValue $config 'runtimes.installDotnet' $true) {
    Write-Step '.NET'

    $sdks = @(Get-ConfigValue $config 'runtimes.dotnetSdks' @('10', '8'))

    function Get-InstalledSdkMajors {
        $majors = New-Object System.Collections.Generic.HashSet[string]
        if (-not (Test-CommandExists 'dotnet')) { return $majors }
        $listed = & dotnet --list-sdks 2>$null
        foreach ($line in @($listed)) {
            if ("$line" -match '^(\d+)\.') { [void]$majors.Add($Matches[1]) }
        }
        return $majors
    }

    $present = Get-InstalledSdkMajors
    foreach ($major in $sdks) {
        if (-not $major) { continue }
        if ($present.Contains([string]$major)) {
            Write-Skip ".NET SDK $major (already installed)"
            continue
        }
        [void](Install-WingetPackage -Id "Microsoft.DotNet.SDK.$major" -Name ".NET SDK $major")
        Update-SessionPath
    }

    if (-not (Test-CommandExists 'dotnet')) {
        Write-Warn 'dotnet is not on PATH yet. Open a new shell and re-run phase 08.'
    } else {
        Write-Ok 'Installed SDKs:'
        foreach ($line in @(& dotnet --list-sdks 2>$null)) {
            Write-Host "         $line" -ForegroundColor DarkGray
        }

        # Opt out of the first-run banner and telemetry for scripted use.
        [Environment]::SetEnvironmentVariable('DOTNET_CLI_TELEMETRY_OPTOUT', '1', 'Machine')
        [Environment]::SetEnvironmentVariable('DOTNET_NOLOGO', '1', 'Machine')
        Write-Ok 'DOTNET_CLI_TELEMETRY_OPTOUT and DOTNET_NOLOGO set machine-wide'

        # --- global tools ---
        $installedTools = @()
        $toolList = & dotnet tool list -g 2>$null
        foreach ($line in @($toolList)) {
            if ("$line" -match '^(\S+)\s+\d') { $installedTools += $Matches[1] }
        }

        $tools = @(Get-ConfigValue $config 'runtimes.dotnetTools' @())
        foreach ($tool in $tools) {
            if (-not $tool) { continue }
            if ($installedTools -contains $tool) {
                & dotnet tool update -g $tool 2>&1 | Out-Null
                Write-Skip "$tool (updated)"
            } else {
                & dotnet tool install -g $tool 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { Write-Ok $tool }
                else { Write-Warn "$tool failed to install" }
            }
        }

        # --- Aspire ---
        # The 'aspire' workload was removed. Aspire is now a NuGet-referenced SDK
        # plus a standalone CLI, so `dotnet workload install aspire` cannot work.
        if (-not (Test-CommandExists 'aspire')) {
            Write-Info 'Installing the Aspire CLI (the old aspire workload no longer exists)...'
            [void](Install-WingetPackage -Id 'Microsoft.Aspire' -Name 'Aspire CLI' -Optional)
            Update-SessionPath
        }
        if (Test-CommandExists 'aspire') {
            Write-Ok "Aspire CLI: $(& aspire --version 2>$null)"
            Write-Info 'Add Aspire to a project with: dotnet new install Aspire.ProjectTemplates'
        }

        Add-BootstrapNote 'No global.json was written to your profile - pin the SDK per repository instead, with "dotnet new globaljson" inside the repo.'
    }
}

Write-Step 'Phase 08 complete'
Write-Info 'Open a new terminal to pick up PATH changes from nvm, pipx and dotnet.'
