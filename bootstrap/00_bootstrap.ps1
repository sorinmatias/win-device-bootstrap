#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Bootstrap a fresh Windows workstation for Azure platform / DevOps engineering.

.DESCRIPTION
    Runs the numbered phase scripts in order. Each phase is isolated: a failure is
    recorded and the run continues, so one bad package cannot abandon the machine
    half-configured. A transcript is written for every run and a summary of
    warnings, failures and required follow-up actions is printed at the end.

    Settings live in one place - bootstrap/config/bootstrap.settings.json. Copy
    bootstrap.settings.example.json to that name and fill it in before the first run.

.PARAMETER Phase
    Run only these phases, by id or name fragment. Accepts '02', '2', 'vscode'.

.PARAMETER Skip
    Skip these phases. Same matching rules as -Phase.

.PARAMETER ConfigPath
    Alternate settings file. Defaults to bootstrap/config/bootstrap.settings.json.

.PARAMETER NonInteractive
    Never prompt. Anything not answered by the settings file is skipped with a
    warning rather than blocking. Use this for Intune, a task sequence or CI.

.PARAMETER NoRestart
    Do not offer to restart at the end, even if a phase requested one.

.PARAMETER ListPhases
    Print the phase table and exit without changing anything.

.EXAMPLE
    .\bootstrap\00_bootstrap.ps1
    Full run, prompting for anything missing from the settings file.

.EXAMPLE
    .\bootstrap\00_bootstrap.ps1 -Phase 07,08
    Re-run just the VS Code and runtimes phases.

.EXAMPLE
    .\bootstrap\00_bootstrap.ps1 -Skip 09,10 -NonInteractive
    Everything except cloud sync and Brave, no prompts.

.EXAMPLE
    .\bootstrap\00_bootstrap.ps1 -WhatIf
    Show which phases would run without executing any of them.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]]$Phase,
    [string[]]$Skip,
    [string]$ConfigPath,
    [switch]$NonInteractive,
    [switch]$NoRestart,
    [switch]$ListPhases,
    [string]$LogDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# $ErrorActionPreference only governs PowerShell errors. Whether a native
# command's non-zero exit code becomes a terminating error is controlled
# separately, and the default has moved around across 7.x. Pin it off: every
# phase checks $LASTEXITCODE deliberately, and we do not want az/git/winget
# writing to stderr to abort a run.
if (Test-Path 'variable:PSNativeCommandUseErrorActionPreference') {
    $PSNativeCommandUseErrorActionPreference = $false
}

# TLS 1.2 for PSGallery and aka.ms on a stock Windows PowerShell 5.1 image,
# where the default protocol list can still exclude it.
try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    Write-Verbose "Could not raise TLS version: $($_.Exception.Message)"
}

$root = $PSScriptRoot
if (-not $root) { $root = Split-Path -Parent $MyInvocation.MyCommand.Path }

. (Join-Path $root 'lib\Common.ps1')
Initialize-BootstrapState -Force | Out-Null

# ---------------------------------------------------------------------------
# Phase registry
#
# Ordering rationale, since it differs from the original numbering:
#   01 first: an editor and an assistant, so that if a later phase misbehaves on
#      this particular machine you already have the tools to diagnose and fix it.
#      Installing VS Code in the middle of the run means the one moment you need
#      an editor is the one moment you do not have one.
#   02 next because WSL / Hyper-V / long paths are prerequisites for Docker
#      Desktop and for the Terraform and node_modules paths later phases create.
#   03 then the bulk of the tooling, so every later phase can assume it exists.
#   04/05 shell and git before Azure, because git identity and SSH are what you
#      need to actually clone something the moment the run finishes.
#   09 cloud sync late: it is the slowest, least critical phase and it used to
#      run first, installing Google Drive before the package phase did.
# ---------------------------------------------------------------------------
$phases = @(
    [ordered]@{ Id = '01'; Script = '01_essentials.ps1';         Label = 'Essentials (VS Code, Claude Code, Git, PowerShell 7)' }
    [ordered]@{ Id = '02'; Script = '02_windows_features.ps1';   Label = 'Windows features (WSL2, Hyper-V, long paths, Defender)' }
    [ordered]@{ Id = '03'; Script = '03_install_tools.ps1';      Label = 'Install tools via winget' }
    [ordered]@{ Id = '04'; Script = '04_configure_shell.ps1';    Label = 'PowerShell 7, modules, prompt, profile' }
    [ordered]@{ Id = '05'; Script = '05_configure_git.ps1';      Label = 'Git identity, SSH, global config' }
    [ordered]@{ Id = '06'; Script = '06_configure_azure.ps1';    Label = 'Azure CLI login, extensions, defaults' }
    [ordered]@{ Id = '07'; Script = '07_vscode.ps1';             Label = 'VS Code extensions and settings' }
    [ordered]@{ Id = '08'; Script = '08_configure_runtimes.ps1'; Label = 'Node.js, Python, .NET' }
    [ordered]@{ Id = '09'; Script = '09_cloud_sync.ps1';         Label = 'OneDrive and Google Drive' }
    [ordered]@{ Id = '10'; Script = '10_brave_extensions.ps1';   Label = 'Brave extension policy' }
    [ordered]@{ Id = '99'; Script = '99_verify.ps1';             Label = 'Verify the result' }
)

function Test-PhaseMatch {
    param(
        [Parameter(Mandatory)]$PhaseEntry,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Patterns
    )
    foreach ($pattern in $Patterns) {
        if (-not $pattern) { continue }
        $p = $pattern.Trim()
        if ($p -eq $PhaseEntry.Id) { return $true }
        if ($p.PadLeft(2, '0') -eq $PhaseEntry.Id) { return $true }
        if ($PhaseEntry.Script -like "*$p*") { return $true }
        if ($PhaseEntry.Label -like "*$p*") { return $true }
    }
    return $false
}

if ($ListPhases) {
    Write-Step 'Available phases'
    foreach ($p in $phases) {
        Write-Host ('  {0}  {1,-30} {2}' -f $p.Id, $p.Script, $p.Label)
    }
    Write-Host ''
    return
}

$selected = New-Object System.Collections.ArrayList
foreach ($p in $phases) {
    if ($Phase -and -not (Test-PhaseMatch -PhaseEntry $p -Patterns $Phase)) { continue }
    if ($Skip  -and (Test-PhaseMatch -PhaseEntry $p -Patterns $Skip))       { continue }
    [void]$selected.Add($p)
}

if ($selected.Count -eq 0) {
    Write-Fail 'No phases matched. Run with -ListPhases to see the available ids.'
    return
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
if (-not $LogDirectory) { $LogDirectory = Join-Path $env:ProgramData 'win-device-bootstrap\logs' }
New-Item -ItemType Directory -Force -Path $LogDirectory | Out-Null
$logFile = Join-Path $LogDirectory ("bootstrap_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

$transcriptStarted = $false
try {
    Start-Transcript -Path $logFile -Append | Out-Null
    $transcriptStarted = $true
} catch {
    Write-Warn "Could not start a transcript ($($_.Exception.Message)). Continuing without one."
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
try {
    Write-Step 'Preflight'

    # Load the settings here as well as in each phase, so a malformed or missing
    # settings file is reported once at the start rather than surfacing as a
    # confusing failure three phases in.
    $config = Get-BootstrapConfig -ConfigPath $ConfigPath -Root $root
    $settingsPath = $ConfigPath
    if (-not $settingsPath) { $settingsPath = Get-BootstrapConfigPath -Root $root }
    if (Test-Path -LiteralPath $settingsPath) {
        Write-Ok "Settings: $settingsPath"
    } else {
        Write-Warn "No settings file at $settingsPath - using defaults from bootstrap.settings.example.json."
        Add-BootstrapNote "Create $settingsPath (copy bootstrap.settings.example.json) so re-runs are unattended."
    }

    # Tell the user up front which prompts to expect, instead of surprising them
    # 20 minutes into an install.
    $needed = New-Object System.Collections.ArrayList
    foreach ($item in @(
        @{ Path = 'identity.gitUserName';  Label = 'git user name' },
        @{ Path = 'identity.gitUserEmail'; Label = 'git email' },
        @{ Path = 'azure.tenantId';        Label = 'Azure tenant id' },
        @{ Path = 'azure.subscription';    Label = 'Azure subscription' },
        @{ Path = 'azure.devopsOrg';       Label = 'Azure DevOps organization' }
    )) {
        if (-not (Get-ConfigValue $config $item.Path '')) { [void]$needed.Add($item.Label) }
    }
    if ($needed.Count -eq 0) {
        Write-Ok 'All identity and Azure settings are configured - this run needs no input.'
    } elseif ($NonInteractive) {
        Write-Warn "Not configured, and will be skipped: $($needed -join ', ')"
    } else {
        Write-Info "Not configured, so you will be prompted for: $($needed -join ', ')"
    }

    Write-Info ("Host: PowerShell {0} on {1}" -f $PSVersionTable.PSVersion, (Get-CimInstance Win32_OperatingSystem).Caption)
    if ($NonInteractive) { Write-Info 'Running non-interactively: missing settings are skipped, not prompted for.' }

    # Preflight changes machine state too, so it has to respect -WhatIf. Without
    # this guard a dry run would still alter the execution policy and the
    # PSGallery trust setting.
    $applyPreflight = $PSCmdlet.ShouldProcess('this machine', 'Apply preflight configuration')
    if (-not $applyPreflight) {
        Write-Info 'Dry run: skipping execution policy, App Installer and PSGallery setup.'
    }

    # Execution policy. A GPO-managed policy cannot be changed here, so fall back
    # to the current process instead of failing the whole run.
    if ($applyPreflight) {
        try {
            Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope LocalMachine -Force
            Write-Ok 'ExecutionPolicy (LocalMachine) = RemoteSigned'
        } catch {
            try {
                Set-ExecutionPolicy -ExecutionPolicy Bypass -Scope Process -Force
                Write-Warn "LocalMachine execution policy is managed; set Bypass for this process only."
            } catch {
                Write-Warn "Could not set an execution policy: $($_.Exception.Message)"
            }
        }
    }

    # winget
    if (-not $applyPreflight -and -not (Test-CommandExists 'winget')) {
        Write-Warn 'winget is not installed. A real run would install App Installer first.'
    } elseif (-not (Test-CommandExists 'winget')) {
        Write-Warn 'winget not found - installing App Installer.'
        try {
            $pkg = Join-Path $env:TEMP 'AppInstaller.msixbundle'
            Invoke-WebRequest -Uri 'https://aka.ms/getwinget' -OutFile $pkg -UseBasicParsing
            Add-AppxPackage -Path $pkg
            Update-SessionPath
            if (Test-CommandExists 'winget') {
                Write-Ok 'winget installed'
            } else {
                Write-Fail 'winget still unavailable. Install App Installer from the Microsoft Store, then re-run.'
            }
        } catch {
            Write-Fail "App Installer install failed: $($_.Exception.Message)"
        }
    } else {
        Write-Ok "winget $(winget --version)"
    }

    # PSGallery. Needed by phase 04; do it once here so a re-run of 04 is fast.
    if ($applyPreflight) {
        try {
            if (-not (Get-PackageProvider -Name NuGet -ErrorAction SilentlyContinue)) {
                Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null
            }
            if ((Get-PSRepository -Name PSGallery -ErrorAction SilentlyContinue).InstallationPolicy -ne 'Trusted') {
                Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
            }
            Write-Ok 'PSGallery trusted'
        } catch {
            Write-Warn "Could not configure PSGallery: $($_.Exception.Message). Phase 04 may prompt."
        }
    }

    if (Test-PendingReboot) {
        Write-Warn 'A reboot is already pending from earlier updates. Some installs may fail until you restart.'
    }

    # -----------------------------------------------------------------------
    # Phases
    # -----------------------------------------------------------------------
    $state = Get-BootstrapState
    foreach ($p in $selected) {
        $path = Join-Path $root $p.Script

        if (-not (Test-Path -LiteralPath $path)) {
            Write-Step ("Phase {0}: {1}" -f $p.Id, $p.Label)
            Write-Fail "$($p.Script) not found - skipping."
            [void]$state.PhaseResults.Add([ordered]@{ Id = $p.Id; Label = $p.Label; Status = 'MISSING'; Detail = $path })
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($p.Label, "Run phase $($p.Id)")) {
            [void]$state.PhaseResults.Add([ordered]@{ Id = $p.Id; Label = $p.Label; Status = 'SKIPPED'; Detail = '-WhatIf' })
            continue
        }

        Write-Step ("Phase {0}: {1}" -f $p.Id, $p.Label)
        $started            = Get-Date
        $warningsBefore     = $state.Warnings.Count
        $failuresBefore     = $state.Failures.Count

        try {
            & $path -ConfigPath $ConfigPath -NonInteractive:$NonInteractive
            $elapsed     = (Get-Date) - $started
            $newWarnings = $state.Warnings.Count - $warningsBefore
            $newFailures = $state.Failures.Count - $failuresBefore

            if ($newFailures -gt 0) {
                $status = 'FAILED'
            } elseif ($newWarnings -gt 0) {
                $status = 'WARNED'
            } else {
                $status = 'OK'
            }
            [void]$state.PhaseResults.Add([ordered]@{
                Id     = $p.Id
                Label  = $p.Label
                Status = $status
                Detail = ('{0:mm\:ss}, {1} warning(s), {2} failure(s)' -f $elapsed, $newWarnings, $newFailures)
            })
            Write-Host ''
            Write-Info ("Phase {0} finished in {1:mm\:ss} - {2}" -f $p.Id, $elapsed, $status)
        } catch {
            # This is the fix for the original design: a phase that throws is
            # recorded and the run carries on to the next one.
            $elapsed = (Get-Date) - $started
            Write-Fail "Phase $($p.Id) threw: $($_.Exception.Message)"
            if ($_.ScriptStackTrace) {
                Write-Info ("  at " + (($_.ScriptStackTrace -split "`n") | Select-Object -First 1))
            }
            [void]$state.PhaseResults.Add([ordered]@{
                Id     = $p.Id
                Label  = $p.Label
                Status = 'THREW'
                Detail = $_.Exception.Message
            })
        }
    }
}
finally {
    # Summary is written inside the finally block so it lands in the transcript
    # even if something above aborted unexpectedly.
    $state = Get-BootstrapState

    Write-Step 'Summary'
    foreach ($r in $state.PhaseResults) {
        $colour = 'Green'
        if ($r.Status -eq 'WARNED')  { $colour = 'Yellow' }
        if ($r.Status -eq 'SKIPPED') { $colour = 'DarkGray' }
        if ($r.Status -eq 'FAILED' -or $r.Status -eq 'THREW' -or $r.Status -eq 'MISSING') { $colour = 'Red' }
        Write-Host ('  {0}  {1,-8} {2}' -f $r.Id, $r.Status, $r.Label) -ForegroundColor $colour
        if ($r.Detail -and $r.Status -ne 'OK') {
            Write-Host ('        {0}' -f $r.Detail) -ForegroundColor DarkGray
        }
    }

    if ($state.Failures.Count -gt 0) {
        Write-Host ''
        Write-Host "  Failures ($($state.Failures.Count)):" -ForegroundColor Red
        foreach ($f in $state.Failures) { Write-Host "    - $f" -ForegroundColor Red }
    }
    if ($state.Warnings.Count -gt 0) {
        Write-Host ''
        Write-Host "  Warnings ($($state.Warnings.Count)):" -ForegroundColor Yellow
        foreach ($w in $state.Warnings) { Write-Host "    - $w" -ForegroundColor Yellow }
    }
    if ($state.Notes.Count -gt 0) {
        Write-Host ''
        Write-Host '  Follow up manually:' -ForegroundColor Cyan
        foreach ($n in $state.Notes) { Write-Host "    - $n" -ForegroundColor Cyan }
    }
    if ($state.Backups.Count -gt 0) {
        Write-Host ''
        Write-Host "  Files backed up before being modified ($($state.Backups.Count)):" -ForegroundColor DarkGray
        foreach ($b in $state.Backups) { Write-Host "    - $b" -ForegroundColor DarkGray }
    }

    Write-Host ''
    if ($transcriptStarted) {
        Write-Host "  Log: $logFile"
        try { Stop-Transcript | Out-Null } catch { Write-Verbose 'Transcript already stopped.' }
    }
}

# ---------------------------------------------------------------------------
# Restart
# ---------------------------------------------------------------------------
$state = Get-BootstrapState
if ($state.RebootRequired -and -not $NoRestart) {
    Write-Host ''
    Write-Host '  A restart is needed to finish (Windows features and/or pending installs).' -ForegroundColor Yellow
    if ($NonInteractive) {
        Write-Host '  Running non-interactively - not restarting. Restart when convenient.' -ForegroundColor Yellow
    } else {
        $answer = Read-Host '  Restart now? (y/N)'
        if ($answer -eq 'y' -or $answer -eq 'Y') { Restart-Computer -Force }
    }
} elseif (-not $NoRestart) {
    Write-Host '  No restart required.' -ForegroundColor Green
}

# Non-zero exit so a task sequence or CI step can detect a partial run.
if ($state.Failures.Count -gt 0) { exit 1 }
