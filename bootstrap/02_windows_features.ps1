#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
    Phase 02 - Windows platform prerequisites.

    Runs first because everything after it depends on this groundwork:

      * WSL2 + VirtualMachinePlatform     Docker Desktop's backend, and the only
                                          supported way to run Ansible as a
                                          control node on a Windows box.
      * Long path support                 Without it, .terraform provider
                                          directories and node_modules trees
                                          routinely exceed the legacy 260
                                          character MAX_PATH limit and fail with
                                          confusing IO errors.
      * Hyper-V / Containers              Local container and VM work.
      * Developer mode, file extensions   Quality of life.
      * Defender exclusions               Build and restore performance.

    Feature changes are staged with -NoRestart and reported at the end of the run
    rather than rebooting out from under the rest of the bootstrap.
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
Confirm-Admin -Context 'Phase 02 (Windows features)'

$config = Get-BootstrapConfig -ConfigPath $ConfigPath -Root $PSScriptRoot

# ---------------------------------------------------------------------------
# Optional Windows features
# ---------------------------------------------------------------------------

function Enable-OptionalFeatureIfNeeded {
    param(
        [Parameter(Mandatory)][string]$FeatureName,
        [Parameter(Mandatory)][string]$Label
    )

    $feature = Get-WindowsOptionalFeature -Online -FeatureName $FeatureName -ErrorAction SilentlyContinue
    if (-not $feature) {
        Write-Skip "$Label - not available on this Windows edition"
        return
    }
    if ($feature.State -eq 'Enabled') {
        Write-Skip "$Label (already enabled)"
        return
    }

    try {
        $result = Enable-WindowsOptionalFeature -Online -FeatureName $FeatureName -All -NoRestart -WarningAction SilentlyContinue
        Write-Ok "$Label enabled"
        if ($result -and $result.RestartNeeded) {
            Set-RebootRequired -Reason $Label
        }
    } catch {
        Write-Warn "$Label could not be enabled: $($_.Exception.Message)"
    }
}

Write-Step 'Windows optional features'

$edition = (Get-CimInstance Win32_OperatingSystem).Caption
Write-Info "Edition: $edition"

if (Get-ConfigValue $config 'windows.enableWsl' $true) {
    Enable-OptionalFeatureIfNeeded -FeatureName 'Microsoft-Windows-Subsystem-Linux' -Label 'WSL'
    Enable-OptionalFeatureIfNeeded -FeatureName 'VirtualMachinePlatform' -Label 'Virtual Machine Platform (WSL2)'
} else {
    Write-Skip 'WSL (disabled in settings)'
}

if (Get-ConfigValue $config 'windows.enableHyperV' $true) {
    # Hyper-V simply does not exist on Home editions; the helper reports that
    # rather than failing the phase.
    if ($edition -match 'Home') {
        Write-Skip 'Hyper-V - not available on Windows Home'
    } else {
        Enable-OptionalFeatureIfNeeded -FeatureName 'Microsoft-Hyper-V-All' -Label 'Hyper-V'
    }
} else {
    Write-Skip 'Hyper-V (disabled in settings)'
}

if (Get-ConfigValue $config 'windows.enableContainers' $true) {
    Enable-OptionalFeatureIfNeeded -FeatureName 'Containers' -Label 'Containers'
}

if (Get-ConfigValue $config 'windows.enableSandbox' $false) {
    Enable-OptionalFeatureIfNeeded -FeatureName 'Containers-DisposableClientVM' -Label 'Windows Sandbox'
}

# WSL2 default version. The wsl.exe shim exists even before the feature is on,
# so only attempt this once no feature change is pending.
if ((Get-ConfigValue $config 'windows.enableWsl' $true) -and -not (Get-BootstrapState).RebootRequired) {
    if (Test-CommandExists 'wsl') {
        & wsl --set-default-version 2 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Write-Ok 'WSL default version set to 2'
        } else {
            Write-Info 'Could not set the WSL default version yet - it applies after the next restart.'
        }
        $distros = & wsl --list --quiet 2>&1
        if ($LASTEXITCODE -ne 0 -or -not ($distros | Where-Object { $_ -and $_.Trim() })) {
            Add-BootstrapNote 'No WSL distribution installed yet. Run: wsl --install -d Ubuntu'
        }
    }
} elseif (Get-ConfigValue $config 'windows.enableWsl' $true) {
    Add-BootstrapNote 'After restarting, run: wsl --set-default-version 2 && wsl --install -d Ubuntu'
}

# ---------------------------------------------------------------------------
# Registry-level developer settings
# ---------------------------------------------------------------------------

function Set-RegistryValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Value,
        [string]$Type = 'DWord',
        [string]$Label
    )

    if (-not $Label) { $Label = "$Name = $Value" }
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }

    $current = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
    if ($current -and $current.$Name -eq $Value) {
        Write-Skip "$Label (already set)"
        return
    }
    Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type $Type
    Write-Ok $Label
}

Write-Step 'Developer settings'

if (Get-ConfigValue $config 'windows.enableLongPaths' $true) {
    Set-RegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' `
        -Name 'LongPathsEnabled' -Value 1 -Label 'Long path support (>260 chars) enabled'
    # git has its own switch for this; phase 05 sets core.longpaths to match.
}

if (Get-ConfigValue $config 'windows.enableDeveloperMode' $true) {
    Set-RegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' `
        -Name 'AllowDevelopmentWithoutDevLicense' -Value 1 -Label 'Developer mode enabled'
}

# HKCU writes land in whichever profile is running the script. When you elevate
# with a separate admin account, that is not your day-to-day profile.
$explorerAdvanced = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
if (Get-ConfigValue $config 'windows.showFileExtensions' $true) {
    Set-RegistryValue -Path $explorerAdvanced -Name 'HideFileExt' -Value 0 -Label 'Explorer: show file extensions'
}
if (Get-ConfigValue $config 'windows.showHiddenFiles' $false) {
    Set-RegistryValue -Path $explorerAdvanced -Name 'Hidden' -Value 1 -Label 'Explorer: show hidden files'
}

if (Get-ConfigValue $config 'windows.disableSleepWhenPluggedIn' $true) {
    try {
        & powercfg /change standby-timeout-ac 0   | Out-Null
        & powercfg /change hibernate-timeout-ac 0 | Out-Null
        Write-Ok 'Power: no sleep or hibernate while on AC'
    } catch {
        Write-Warn "Could not adjust the power plan: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# Defender exclusions
#
# This trades a measure of security for build throughput. It is deliberately
# narrow: package-manager caches that contain thousands of small files, plus the
# toolchain processes themselves. Source directories are only excluded when you
# name them explicitly in the settings file.
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'windows.configureDefenderExclusions' $true) {
    Write-Step 'Microsoft Defender exclusions'

    $defenderAvailable = $false
    try {
        $mp = Get-MpPreference -ErrorAction Stop
        $defenderAvailable = $true
    } catch {
        Write-Skip 'Microsoft Defender is not the active antivirus - no exclusions applied.'
    }

    if ($defenderAvailable) {
        Write-Info 'Excluding build caches and toolchain processes trades some scanning coverage for speed.'

        # High-churn caches: thousands of small files, all content that is
        # re-downloadable and hash-verified by its package manager.
        $cachePaths = @(
            (Join-Path $env:USERPROFILE '.nuget\packages')
            (Join-Path $env:LOCALAPPDATA 'npm-cache')
            (Join-Path $env:APPDATA 'npm-cache')
            (Join-Path $env:LOCALAPPDATA 'pip\Cache')
            (Join-Path $env:LOCALAPPDATA 'Yarn\Cache')
            (Join-Path $env:USERPROFILE '.terraform.d\plugin-cache')
            (Join-Path $env:LOCALAPPDATA 'Temp\dotnet')
        )
        $configuredPaths = @(Get-ConfigValue $config 'windows.defenderExclusionPaths' @())
        $allPaths = @($cachePaths + $configuredPaths) | Where-Object { $_ } | Select-Object -Unique

        $existingPaths = @()
        if ($mp.ExclusionPath) { $existingPaths = @($mp.ExclusionPath) }

        $addedPaths = 0
        foreach ($p in $allPaths) {
            if ($existingPaths -contains $p) { continue }
            try {
                Add-MpPreference -ExclusionPath $p -ErrorAction Stop
                $addedPaths++
            } catch {
                Write-Warn "Could not exclude path ${p}: $($_.Exception.Message)"
            }
        }
        if ($addedPaths -gt 0) {
            Write-Ok "$addedPaths path exclusion(s) added"
        } else {
            Write-Skip 'Path exclusions already present'
        }

        $processes = @(Get-ConfigValue $config 'windows.defenderExclusionProcesses' @())
        $existingProcs = @()
        if ($mp.ExclusionProcess) { $existingProcs = @($mp.ExclusionProcess) }

        $addedProcs = 0
        foreach ($proc in $processes) {
            if (-not $proc -or ($existingProcs -contains $proc)) { continue }
            try {
                Add-MpPreference -ExclusionProcess $proc -ErrorAction Stop
                $addedProcs++
            } catch {
                Write-Warn "Could not exclude process ${proc}: $($_.Exception.Message)"
            }
        }
        if ($addedProcs -gt 0) {
            Write-Ok "$addedProcs process exclusion(s) added"
        } else {
            Write-Skip 'Process exclusions already present'
        }

        Add-BootstrapNote 'Review Defender exclusions with: Get-MpPreference | Select-Object ExclusionPath, ExclusionProcess'
    }
}

Write-Step 'Phase 02 complete'
if ((Get-BootstrapState).RebootRequired) {
    Write-Info 'Windows features were staged. They finish applying after the restart offered at the end of the run.'
}
