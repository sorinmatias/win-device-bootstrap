#Requires -Version 5.1
<#
    Shared helpers for every bootstrap phase.

    Dot-source at the top of each phase script:
        . (Join-Path $PSScriptRoot 'lib\Common.ps1')

    Design constraints worth knowing before you edit this file:

    1. Windows PowerShell 5.1 compatible. A freshly imaged machine has no pwsh
       until phase 01 installs it, so the entry point and early phases must run
       under 5.1. That rules out -AsHashtable, Test-Json, ternaries, ?? and
       Join-String.
    2. Status output is ASCII only. 5.1 reads BOM-less UTF-8 as ANSI, so box
       drawing and check marks turn into mojibake on exactly the run where the
       log matters most.
    3. Nothing here probes a property with bare dot notation on data that came
       from JSON. Under Set-StrictMode -Version Latest that throws
       PropertyNotFoundException. Use Get-PropertyOrDefault / Get-ConfigValue.
#>

Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# Shared run state
# ---------------------------------------------------------------------------

# Phases are invoked with & in a child scope, so cross-phase accumulation has
# to live in a global. Each phase can also run standalone, in which case it
# initializes the state itself.
function Initialize-BootstrapState {
    # A global is required here, not merely convenient: phases are invoked with &
    # in a child scope, so warnings, notes and the reboot flag have no other way
    # to reach the summary that 00_bootstrap.ps1 prints at the end.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '',
        Justification = 'Cross-phase run state must outlive each phase child scope.')]
    [CmdletBinding()]
    param([switch]$Force)

    # Under StrictMode, reading $LASTEXITCODE before any native command has run
    # in the session throws. Several helpers check it immediately after calling
    # winget/git/az, so seed it once.
    if (-not (Test-Path 'variable:global:LASTEXITCODE')) { $global:LASTEXITCODE = 0 }

    if ($Force -or -not (Test-Path 'variable:global:BootstrapState')) {
        $global:BootstrapState = [ordered]@{
            Warnings       = New-Object System.Collections.ArrayList
            Failures       = New-Object System.Collections.ArrayList
            Notes          = New-Object System.Collections.ArrayList
            Backups        = New-Object System.Collections.ArrayList
            PhaseResults   = New-Object System.Collections.ArrayList
            RebootRequired = $false
        }
    }
    return $global:BootstrapState
}

function Get-BootstrapState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '',
        Justification = 'Cross-phase run state must outlive each phase child scope.')]
    [CmdletBinding()]
    param()
    return Initialize-BootstrapState
}

function Set-RebootRequired {
    param([string]$Reason = '')
    $state = Get-BootstrapState
    $state.RebootRequired = $true
    if ($Reason) { Add-BootstrapNote -Message "Reboot required: $Reason" }
}

# Post-run manual follow-ups (add an SSH key to a portal, restart Brave, ...).
# Collected here so they are printed once at the end instead of scrolling past.
function Add-BootstrapNote {
    param([Parameter(Mandatory)][string]$Message)
    $state = Get-BootstrapState
    [void]$state.Notes.Add($Message)
}

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

function Write-Step {
    param([Parameter(Mandatory)][string]$Message)
    Write-Host ''
    Write-Host "=== $Message " -ForegroundColor Cyan -NoNewline
    Write-Host ('=' * [Math]::Max(0, 68 - $Message.Length)) -ForegroundColor DarkCyan
}

function Write-Ok {
    param([Parameter(Mandatory)][string]$Message)
    Write-Host '  [ OK ] ' -ForegroundColor Green -NoNewline
    Write-Host $Message
}

function Write-Skip {
    param([Parameter(Mandatory)][string]$Message)
    Write-Host '  [SKIP] ' -ForegroundColor DarkGray -NoNewline
    Write-Host $Message -ForegroundColor DarkGray
}

function Write-Info {
    param([Parameter(Mandatory)][string]$Message)
    Write-Host '  [INFO] ' -ForegroundColor DarkCyan -NoNewline
    Write-Host $Message
}

function Write-Warn {
    param([Parameter(Mandatory)][string]$Message)
    $state = Get-BootstrapState
    [void]$state.Warnings.Add($Message)
    Write-Host '  [WARN] ' -ForegroundColor Yellow -NoNewline
    Write-Host $Message -ForegroundColor Yellow
}

function Write-Fail {
    param([Parameter(Mandatory)][string]$Message)
    $state = Get-BootstrapState
    [void]$state.Failures.Add($Message)
    Write-Host '  [FAIL] ' -ForegroundColor Red -NoNewline
    Write-Host $Message -ForegroundColor Red
}

# ---------------------------------------------------------------------------
# Environment
# ---------------------------------------------------------------------------

function Test-IsAdmin {
    $identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Named Confirm-* rather than Assert-*: Assert is not an approved PowerShell verb,
# and PSScriptAnalyzer flags it. This throws rather than returning a bool.
function Confirm-Admin {
    param([string]$Context = 'This phase')
    if (-not (Test-IsAdmin)) {
        throw "$Context requires an elevated PowerShell session."
    }
}

# Installers update the machine/user PATH in the registry, but the current
# process keeps its inherited copy. Re-read both so freshly installed tools are
# callable without restarting the shell.
function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts   = @()
    foreach ($chunk in @($machine, $user)) {
        if ($chunk) { $parts += $chunk.Split(';') }
    }
    $seen  = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    $clean = New-Object System.Collections.ArrayList
    foreach ($p in $parts) {
        if ($p -and $seen.Add($p)) { [void]$clean.Add($p) }
    }
    $env:Path = ($clean -join ';')
}

function Test-CommandExists {
    param([Parameter(Mandatory)][string]$Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Test-PendingReboot {
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    )
    foreach ($k in $keys) {
        if (Test-Path $k) { return $true }
    }
    $pfro = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
    $prop = Get-ItemProperty -Path $pfro -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
    if ($prop) { return $true }
    return $false
}

# ---------------------------------------------------------------------------
# StrictMode-safe data access
#
# The original scripts crashed here: reading $pkg.optional on a JSON-derived
# object that lacks the key throws PropertyNotFoundException under StrictMode,
# and it did so from inside a catch block, so a single winget failure aborted
# the whole run.
# ---------------------------------------------------------------------------

function Get-PropertyOrDefault {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()]$InputObject,
        [Parameter(Mandatory)][string]$Name,
        $Default = $null
    )

    if ($null -eq $InputObject) { return $Default }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) {
            $value = $InputObject[$Name]
            if ($null -eq $value) { return $Default }
            return $value
        }
        return $Default
    }

    $member = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $member) { return $Default }
    if ($null -eq $member.Value) { return $Default }
    return $member.Value
}

# Dot-path lookup: Get-ConfigValue $cfg 'azure.tenantId' ''
function Get-ConfigValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()]$Config,
        [Parameter(Mandatory)][string]$Path,
        $Default = $null
    )

    $node = $Config
    foreach ($segment in $Path.Split('.')) {
        $node = Get-PropertyOrDefault -InputObject $node -Name $segment -Default $null
        if ($null -eq $node) { return $Default }
    }
    if ($node -is [string] -and $node -eq '') { return $Default }
    return $node
}

# ---------------------------------------------------------------------------
# Files: always back up before overwriting
# ---------------------------------------------------------------------------

function Backup-File {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }

    $stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'
    $backup = "$Path.bak-$stamp"
    Copy-Item -LiteralPath $Path -Destination $backup -Force
    $state = Get-BootstrapState
    [void]$state.Backups.Add($backup)
    Write-Info "Backed up $(Split-Path $Path -Leaf) -> $(Split-Path $backup -Leaf)"
    return $backup
}

# Set-Content -Encoding UTF8 means BOM on 5.1 and no BOM on 7+. Be explicit so
# generated files are byte-identical regardless of which host wrote them.
function Write-TextFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [switch]$NoBom
    )

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $encoding = New-Object System.Text.UTF8Encoding($(-not $NoBom))
    $text = $Content
    if (-not $text.EndsWith("`n")) { $text = $text + "`r`n" }
    [System.IO.File]::WriteAllText($Path, $text, $encoding)
}

# ---------------------------------------------------------------------------
# JSON: read, deep-merge, write. Merging is what makes re-runs non-destructive
# instead of clobbering settings the user added by hand.
# ---------------------------------------------------------------------------

function ConvertTo-OrderedHashtable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()]$InputObject)

    if ($null -eq $InputObject) { return $null }

    # Order matters. PSCustomObject first, because ConvertFrom-Json emits those
    # for every JSON object and they must not fall through to the scalar path.
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $out = [ordered]@{}
        foreach ($prop in $InputObject.PSObject.Properties) {
            $out[$prop.Name] = ConvertTo-OrderedHashtable $prop.Value
        }
        return $out
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        $out = [ordered]@{}
        foreach ($key in $InputObject.Keys) {
            $out[[string]$key] = ConvertTo-OrderedHashtable $InputObject[$key]
        }
        return $out
    }

    # Arrays and other enumerables (but not strings) map element-wise.
    # The leading comma is required: without it PowerShell unrolls the returned
    # array, so a single-element list would come back as a bare scalar and any
    # caller reading .Count on it would fail under StrictMode.
    if ($InputObject -is [System.Collections.IEnumerable] -and $InputObject -isnot [string]) {
        $items = New-Object System.Collections.ArrayList
        foreach ($item in $InputObject) {
            [void]$items.Add((ConvertTo-OrderedHashtable $item))
        }
        return , $items.ToArray()
    }

    return $InputObject
}

function Read-JsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$StripComments
    )

    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if (-not $raw -or $raw.Trim() -eq '') { return $null }

    if ($StripComments) {
        # Windows Terminal and VS Code both ship JSONC. Strip // and /* */ that
        # are not inside a string literal, and trailing commas.
        $raw = [regex]::Replace(
            $raw,
            '("(?:\\.|[^"\\])*")|/\*[\s\S]*?\*/|//[^\r\n]*',
            { param($m) if ($m.Groups[1].Success) { $m.Groups[1].Value } else { '' } })
        $raw = [regex]::Replace($raw, ',(\s*[}\]])', '$1')
    }

    try {
        # -AsHashtable (PowerShell 6+) is not just a convenience here. Plain
        # ConvertFrom-Json THROWS on an object containing keys that differ only in
        # case - "Cannot convert the JSON string because it contains keys with
        # different casing" - and real VS Code settings.json files do contain such
        # pairs (an extension writing both Foo.apiKey and foo.apiKey, say).
        # Without this, phase 07 could not read an existing settings file at all.
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            return ConvertTo-OrderedHashtable ($raw | ConvertFrom-Json -AsHashtable)
        }
        return ConvertTo-OrderedHashtable ($raw | ConvertFrom-Json)
    } catch {
        throw "Failed to parse JSON at ${Path}: $($_.Exception.Message)"
    }
}

function Write-JsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowNull()]$Object,
        [int]$Depth = 32
    )
    $json = $Object | ConvertTo-Json -Depth $Depth
    Write-TextFile -Path $Path -Content $json -NoBom
}

# Deep merge: values from Override win. Arrays are replaced wholesale rather
# than concatenated, which is what you want for a settings list.
function Merge-Hashtable {
    [CmdletBinding()]
    param(
        [AllowNull()]$Base,
        [AllowNull()]$Override
    )

    # Each early return guards against array unrolling: `return $someArray`
    # would emit the elements individually, collapsing a one-element list into
    # a scalar. The leading comma emits the array itself as a single object.
    if ($null -eq $Override) {
        if ($Base -is [Array]) { return , $Base }
        return $Base
    }
    if ($null -eq $Base) {
        if ($Override -is [Array]) { return , $Override }
        return $Override
    }

    if (-not ($Base -is [System.Collections.IDictionary]) -or
        -not ($Override -is [System.Collections.IDictionary])) {
        if ($Override -is [Array]) { return , $Override }
        return $Override
    }

    $out = [ordered]@{}
    foreach ($key in $Base.Keys) { $out[[string]$key] = $Base[$key] }
    foreach ($key in $Override.Keys) {
        $name = [string]$key
        if ($out.Contains($name)) {
            $out[$name] = Merge-Hashtable -Base $out[$name] -Override $Override[$name]
        } else {
            $out[$name] = $Override[$name]
        }
    }
    return $out
}

# Read a JSON settings file, layer our keys on top, write it back with a backup.
# Used for VS Code settings.json and Windows Terminal settings.json.
function Merge-JsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Values,
        [switch]$StripComments
    )

    $existing = $null
    if (Test-Path -LiteralPath $Path) {
        try {
            $existing = Read-JsonFile -Path $Path -StripComments:$StripComments
        } catch {
            # Refuse to touch a file we could not read. Writing a fresh one here
            # would silently discard every setting the user has - which is the
            # exact failure mode this whole merge path exists to avoid. A backup
            # is not good enough: they would not know to go looking for it.
            Write-Fail "Cannot parse $Path - leaving it completely untouched."
            Write-Info "  Reason: $($_.Exception.Message)"
            Add-BootstrapNote "Fix the JSON syntax in $Path, then re-run this phase to apply the intended settings."
            return $null
        }
        [void](Backup-File -Path $Path)
    }

    $merged = Merge-Hashtable -Base $existing -Override $Values
    Write-JsonFile -Path $Path -Object $merged
    return $merged
}

# ---------------------------------------------------------------------------
# Managed blocks in plain-text config (ssh config, PowerShell profile)
#
# Rewriting these files whole destroys hand-added entries, so instead we own a
# delimited region and leave everything outside it untouched.
# ---------------------------------------------------------------------------

function Set-ManagedBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content,
        [string]$Marker = 'win-device-bootstrap',
        [string]$CommentPrefix = '#'
    )

    $begin = "$CommentPrefix >>> $Marker >>>"
    $end   = "$CommentPrefix <<< $Marker <<<"
    $block = @($begin, $Content.TrimEnd(), $end) -join "`r`n"

    if (Test-Path -LiteralPath $Path) {
        $existing = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if ($null -eq $existing) { $existing = '' }

        $pattern = '(?ms)' + [regex]::Escape($begin) + '.*?' + [regex]::Escape($end)
        if ($existing -match $pattern) {
            $current = [regex]::Match($existing, $pattern).Value
            if ($current.Replace("`r`n", "`n") -eq $block.Replace("`r`n", "`n")) {
                return $false   # already current, nothing written
            }
            [void](Backup-File -Path $Path)
            $updated = [regex]::Replace($existing, $pattern, { $block })
            Write-TextFile -Path $Path -Content $updated
            return $true
        }

        [void](Backup-File -Path $Path)
        $updated = $existing.TrimEnd() + "`r`n`r`n" + $block
        Write-TextFile -Path $Path -Content $updated
        return $true
    }

    Write-TextFile -Path $Path -Content $block
    return $true
}

# ---------------------------------------------------------------------------
# winget
# ---------------------------------------------------------------------------

# Documented winget exit codes we treat as "nothing went wrong".
# Anything not listed is a real failure.
$script:WingetOk = @{
    0            = 'Success'
    -1978335189  = 'No applicable upgrade (0x8A15002B)'
    -1978335135  = 'Package already installed (0x8A150061)'
}
$script:WingetRebootCodes = @{
    -1978335216 = 'Reboot required to finish install (0x8A150010)'
    -1978335215 = 'Reboot required to complete update (0x8A150011)'
}
$script:WingetNotFoundCodes = @(-1978335212, -1978335217)

function Get-WingetExitMeaning {
    param([int]$ExitCode)
    if ($script:WingetOk.ContainsKey($ExitCode))          { return $script:WingetOk[$ExitCode] }
    if ($script:WingetRebootCodes.ContainsKey($ExitCode)) { return $script:WingetRebootCodes[$ExitCode] }
    return ('0x{0:X8}' -f $ExitCode)
}

# The original code matched package IDs as substrings against the raw text of
# `winget list`, which produced false positives: AgileBits.1Password matched
# the row for AgileBits.1Password.CLI, so the desktop app was never installed.
# Query per package with --exact instead and trust the exit code.
function Test-WingetPackageInstalled {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    $null = winget list --exact --id $Id --accept-source-agreements 2>&1
    return ($LASTEXITCODE -eq 0)
}

function Install-WingetPackage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$Name,
        [string]$Scope,
        [string]$Version,
        [switch]$Optional,
        [int]$Retries = 1
    )

    if (-not $Name) { $Name = $Id }

    if (Test-WingetPackageInstalled -Id $Id) {
        Write-Skip "$Name (already installed)"
        return $true
    }

    $arguments = @(
        'install', '--id', $Id, '--exact',
        '--silent', '--disable-interactivity',
        '--accept-package-agreements', '--accept-source-agreements',
        '--no-upgrade'
    )
    if ($Scope)   { $arguments += @('--scope', $Scope) }
    if ($Version) { $arguments += @('--version', $Version) }

    for ($attempt = 1; $attempt -le ($Retries + 1); $attempt++) {
        $output = & winget @arguments 2>&1
        $code   = $LASTEXITCODE

        if ($script:WingetOk.ContainsKey($code)) {
            Write-Ok $Name
            return $true
        }

        if ($script:WingetRebootCodes.ContainsKey($code)) {
            Write-Ok "$Name (reboot required to finish)"
            Set-RebootRequired -Reason $Name
            return $true
        }

        if ($script:WingetNotFoundCodes -contains $code) {
            Write-Warn "$Name - package id '$Id' not found in any winget source. Catalog entry is stale."
            return $false
        }

        if ($attempt -le $Retries) {
            Write-Info "$Name failed ($(Get-WingetExitMeaning $code)) - retrying once..."
            Start-Sleep -Seconds 5
            continue
        }

        $detail = Get-WingetExitMeaning $code
        if ($Optional) {
            Write-Skip "$Name - optional, install failed ($detail)"
            return $false
        }
        Write-Warn "$Name - install failed ($detail)"
        if ($output) {
            $tail = ($output | Select-Object -Last 3) -join ' | '
            Write-Info "  winget said: $tail"
        }
        return $false
    }
    return $false
}

# ---------------------------------------------------------------------------
# Polling helper - replaces the fixed Start-Sleep calls that made cloud sync
# setup flaky on slow machines and needlessly slow on fast ones.
# ---------------------------------------------------------------------------

function Wait-Until {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$Condition,
        [int]$TimeoutSeconds = 60,
        [int]$PollSeconds = 2,
        [string]$Description = 'condition'
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (& $Condition) { return $true }
        Start-Sleep -Seconds $PollSeconds
    }
    Write-Warn "Timed out after ${TimeoutSeconds}s waiting for $Description."
    return $false
}

# ---------------------------------------------------------------------------
# Config loading
# ---------------------------------------------------------------------------

function Get-BootstrapConfigPath {
    param([string]$Root)
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    return (Join-Path $Root 'config\bootstrap.settings.json')
}

# The example file doubles as the schema and the default values, so a partial
# user file is always safe: missing keys fall back instead of throwing.
function Get-BootstrapConfig {
    [CmdletBinding()]
    param(
        [string]$ConfigPath,
        [string]$Root
    )

    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    $examplePath = Join-Path $Root 'config\bootstrap.settings.example.json'
    if (-not $ConfigPath) { $ConfigPath = Get-BootstrapConfigPath -Root $Root }

    $defaults = $null
    if (Test-Path -LiteralPath $examplePath) {
        $defaults = Read-JsonFile -Path $examplePath
    }

    $user = $null
    if (Test-Path -LiteralPath $ConfigPath) {
        $user = Read-JsonFile -Path $ConfigPath
    }

    if ($null -eq $user) {
        return $defaults
    }
    return (Merge-Hashtable -Base $defaults -Override $user)
}

# Resolve a value from config, prompting only when we are allowed to.
function Resolve-ConfigValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()]$Config,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Prompt,
        [switch]$NonInteractive,
        [string]$Default = ''
    )

    $value = Get-ConfigValue -Config $Config -Path $Path -Default $Default
    if ($value) { return $value }

    if ($NonInteractive) {
        Write-Warn "'$Path' is not set in bootstrap.settings.json and -NonInteractive is on - skipping."
        return ''
    }
    return (Read-Host "  $Prompt")
}
