#Requires -Version 5.1
<#
    Phase 99 - Verify.

    Checks that the machine actually ended up in the intended state, instead of
    leaving you to infer it from a wall of install output. Every check is
    read-only. Failures are reported through Write-Fail, so the entry point exits
    non-zero and a task sequence or CI step can detect a partial provision.

    Run on its own at any time:
        .\bootstrap\00_bootstrap.ps1 -Phase 99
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

$checks = New-Object System.Collections.ArrayList

function Add-Check {
    param(
        [Parameter(Mandatory)][string]$Area,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('pass', 'fail', 'warn', 'skip')][string]$Result,
        [string]$Detail = ''
    )
    [void]$checks.Add([ordered]@{ Area = $Area; Name = $Name; Result = $Result; Detail = $Detail })
}

# Report a tool as present plus its version, or missing/broken.
#
# "On PATH" is not the same as "working", and conflating the two made this check
# useless in three separate ways on a real machine:
#   * python resolved to the Windows Store app-execution stub, which prints
#     "Python was not found" and exits 9009.
#   * dotnet was present with no SDK installed, exiting -2147450735.
#   * az and kubectl print a WARNING line before their version, so naively taking
#     the first line of output reported the warning as the version.
# So: check the exit code, and skip warning/error lines when picking the version.
function Test-Tool {
    param(
        [Parameter(Mandatory)][string]$Area,
        [Parameter(Mandatory)][string]$Command,
        [string[]]$VersionArgs = @('--version'),
        [string]$VersionPattern = '',
        [switch]$Required
    )

    $failResult = 'warn'
    if ($Required) { $failResult = 'fail' }

    if (-not (Test-CommandExists $Command)) {
        Add-Check -Area $Area -Name $Command -Result $failResult -Detail 'not on PATH'
        return
    }

    $raw = $null
    $exit = 0
    try {
        $raw = & $Command @VersionArgs 2>&1
        $exit = $LASTEXITCODE
    } catch {
        Add-Check -Area $Area -Name $Command -Result $failResult -Detail "could not be run: $($_.Exception.Message)"
        return
    }

    $text = (@($raw) | ForEach-Object { "$_" }) -join "`n"

    if ($exit -ne 0) {
        $hint = ''
        if ($Command -eq 'python' -and $text -match 'was not found') {
            $hint = ' (this is the Microsoft Store app-execution alias, not a real Python)'
        }
        $detail = "present but exited $exit$hint"
        Add-Check -Area $Area -Name $Command -Result $failResult -Detail $detail
        return
    }

    $version = ''
    if ($VersionPattern -and $text -match $VersionPattern) {
        $version = $Matches[1]
    } else {
        $usable = @($raw) |
            ForEach-Object { "$_".Trim() } |
            Where-Object { $_ } |
            Where-Object { $_ -notmatch '^(WARNING|ERROR|Error|warning|Warning)\b' } |
            Select-Object -First 1
        $version = "$usable".Trim()
    }
    if (-not $version) { $version = '(no version reported)' }
    if ($version.Length -gt 58) { $version = $version.Substring(0, 58) + '...' }

    Add-Check -Area $Area -Name $Command -Result 'pass' -Detail $version
}

# ---------------------------------------------------------------------------

Write-Step 'Verifying core tooling'

# These four are what phase 01 installs, so they are the ones that must work.
Test-Tool -Area 'core'      -Command 'code'   -Required
Test-Tool -Area 'core'      -Command 'claude' -Required
Test-Tool -Area 'core'      -Command 'git'    -Required
Test-Tool -Area 'core'      -Command 'pwsh'   -Required
Test-Tool -Area 'core'      -Command 'winget' -Required

# Passing a nested-quoted JMESPath through the native argument boundary does not
# survive ("invalid jmespath_type value"), so read the plain banner instead.
Test-Tool -Area 'azure'     -Command 'az'     -VersionArgs @('--version') -VersionPattern 'azure-cli\s+([\d\.]+)' -Required
Test-Tool -Area 'azure'     -Command 'azd'
Test-Tool -Area 'azure'     -Command 'bicep'
Test-Tool -Area 'azure'     -Command 'func'
Test-Tool -Area 'azure'     -Command 'azcopy'
Test-Tool -Area 'azure'     -Command 'kubelogin'

Test-Tool -Area 'terraform' -Command 'terraform' -Required
Test-Tool -Area 'terraform' -Command 'tflint'
Test-Tool -Area 'terraform' -Command 'terraform-docs'
Test-Tool -Area 'terraform' -Command 'infracost'
Test-Tool -Area 'terraform' -Command 'opa'
Test-Tool -Area 'terraform' -Command 'packer'

Test-Tool -Area 'k8s'       -Command 'kubectl' -VersionArgs @('version', '--client=true', '-o', 'yaml') -VersionPattern 'gitVersion:\s*(\S+)'
# helm has no --version flag; it is a subcommand.
Test-Tool -Area 'k8s'       -Command 'helm'    -VersionArgs @('version', '--short')
Test-Tool -Area 'k8s'       -Command 'k9s'
Test-Tool -Area 'k8s'       -Command 'flux'
Test-Tool -Area 'k8s'       -Command 'stern'
Test-Tool -Area 'k8s'       -Command 'kind'

Test-Tool -Area 'security'  -Command 'trivy'
Test-Tool -Area 'security'  -Command 'gitleaks'
Test-Tool -Area 'security'  -Command 'sops'
Test-Tool -Area 'security'  -Command 'cosign'
Test-Tool -Area 'security'  -Command 'op'

Test-Tool -Area 'runtimes'  -Command 'node'
Test-Tool -Area 'runtimes'  -Command 'npm'
Test-Tool -Area 'runtimes'  -Command 'python'
Test-Tool -Area 'runtimes'  -Command 'dotnet' -VersionArgs @('--version')
Test-Tool -Area 'runtimes'  -Command 'pipx'

Test-Tool -Area 'shell'     -Command 'oh-my-posh'
Test-Tool -Area 'shell'     -Command 'jq'
Test-Tool -Area 'shell'     -Command 'yq'
Test-Tool -Area 'shell'     -Command 'rg'
Test-Tool -Area 'shell'     -Command 'fzf'
Test-Tool -Area 'shell'     -Command 'delta'
Test-Tool -Area 'shell'     -Command 'gh'

# ---------------------------------------------------------------------------

Write-Step 'Verifying configuration'

# --- Windows ---
$longPaths = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' `
    -Name 'LongPathsEnabled' -ErrorAction SilentlyContinue
if ($longPaths -and $longPaths.LongPathsEnabled -eq 1) {
    Add-Check -Area 'windows' -Name 'LongPathsEnabled' -Result 'pass' -Detail '1'
} else {
    Add-Check -Area 'windows' -Name 'LongPathsEnabled' -Result 'fail' `
        -Detail 'not enabled - long .terraform and node_modules paths will fail'
}

foreach ($feature in @(
    @{ Name = 'Microsoft-Windows-Subsystem-Linux'; Label = 'WSL' },
    @{ Name = 'VirtualMachinePlatform';            Label = 'VirtualMachinePlatform' }
)) {
    $f = Get-WindowsOptionalFeature -Online -FeatureName $feature.Name -ErrorAction SilentlyContinue
    if (-not $f) {
        Add-Check -Area 'windows' -Name $feature.Label -Result 'skip' -Detail 'not available on this edition'
    } elseif ($f.State -eq 'Enabled') {
        Add-Check -Area 'windows' -Name $feature.Label -Result 'pass' -Detail 'Enabled'
    } else {
        Add-Check -Area 'windows' -Name $feature.Label -Result 'warn' -Detail "$($f.State) - restart may be pending"
    }
}

# --- git ---
if (Test-CommandExists 'git') {
    $expectedGit = [ordered]@{
        'user.name'                                    = ''
        'user.email'                                   = ''
        'core.longpaths'                               = 'true'
        'core.excludesfile'                            = ''
        'credential.https://dev.azure.com.usehttppath' = 'true'
        'merge.conflictstyle'                          = 'zdiff3'
        'push.autosetupremote'                         = 'true'
    }
    foreach ($key in $expectedGit.Keys) {
        $actual = (& git config --global --get $key 2>$null)
        if (-not $actual) {
            Add-Check -Area 'git' -Name $key -Result 'fail' -Detail 'not set'
        } elseif ($expectedGit[$key] -and $actual -ne $expectedGit[$key]) {
            Add-Check -Area 'git' -Name $key -Result 'warn' -Detail "is '$actual', expected '$($expectedGit[$key])'"
        } else {
            Add-Check -Area 'git' -Name $key -Result 'pass' -Detail $actual
        }
    }

    $keyType = [string](Get-ConfigValue $config 'git.sshKeyType' 'ed25519')
    $keyPath = [string](Get-ConfigValue $config 'git.sshKeyPath' '')
    if (-not $keyPath) { $keyPath = Join-Path $env:USERPROFILE ".ssh\id_$keyType" }
    if (Get-ConfigValue $config 'git.useOnePasswordAgent' $false) {
        Add-Check -Area 'git' -Name 'ssh key' -Result 'skip' -Detail 'using the 1Password SSH agent'
    } elseif (Test-Path -LiteralPath $keyPath) {
        Add-Check -Area 'git' -Name 'ssh key' -Result 'pass' -Detail $keyPath
    } else {
        Add-Check -Area 'git' -Name 'ssh key' -Result 'warn' -Detail "missing at $keyPath"
    }
}

# --- Azure CLI ---
if (Test-CommandExists 'az') {
    & az account show --only-show-errors 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $sub = & az account show --query 'name' --output tsv 2>$null
        Add-Check -Area 'azure' -Name 'signed in' -Result 'pass' -Detail $sub
    } else {
        Add-Check -Area 'azure' -Name 'signed in' -Result 'warn' -Detail 'not signed in - run: az login'
    }

    $installedExt = @()
    $extOut = & az extension list --query '[].name' --output tsv 2>$null
    if ($extOut) { $installedExt = @($extOut -split '\r?\n' | Where-Object { $_ }) }

    foreach ($needed in 'azure-devops', 'aks-preview', 'resource-graph', 'ssh') {
        if ($installedExt -contains $needed) {
            Add-Check -Area 'azure' -Name "ext:$needed" -Result 'pass'
        } else {
            Add-Check -Area 'azure' -Name "ext:$needed" -Result 'warn' -Detail 'not installed'
        }
    }

    $location = & az configure --list-defaults --query "[?name=='location'].value" --output tsv 2>$null
    if ($location) {
        Add-Check -Area 'azure' -Name 'default location' -Result 'pass' -Detail $location
    } else {
        Add-Check -Area 'azure' -Name 'default location' -Result 'warn' -Detail 'not configured'
    }
}

# --- VS Code ---
if (Test-CommandExists 'code') {
    $catalogPath = Join-Path $PSScriptRoot 'config\vscode_extensions.json'
    if (Test-Path -LiteralPath $catalogPath) {
        $catalog = Read-JsonFile -Path $catalogPath
        $installOptional = Get-ConfigValue $config 'vscode.installOptional' $false

        $installedSet = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
        foreach ($line in @(& code --list-extensions 2>$null)) {
            $t = "$line".Trim()
            if ($t) { [void]$installedSet.Add($t) }
        }

        $missing = New-Object System.Collections.ArrayList
        $missingPriority = New-Object System.Collections.ArrayList
        $wantedCount = 0
        foreach ($ext in @(Get-PropertyOrDefault -InputObject $catalog -Name 'extensions' -Default @())) {
            $id = [string](Get-PropertyOrDefault -InputObject $ext -Name 'id' -Default '')
            if (-not $id) { continue }
            if (-not (Get-PropertyOrDefault -InputObject $ext -Name 'enabled' -Default $true)) { continue }
            $optional = Get-PropertyOrDefault -InputObject $ext -Name 'optional' -Default $false
            if ($optional -and -not $installOptional) { continue }
            $wantedCount++
            if (-not $installedSet.Contains($id)) {
                [void]$missing.Add($id)
                # A missing priority extension matters more: phase 01 exists so
                # the assistant is available before anything else runs.
                if (Get-PropertyOrDefault -InputObject $ext -Name 'priority' -Default $false) {
                    [void]$missingPriority.Add($id)
                }
            }
        }

        if ($missing.Count -eq 0) {
            Add-Check -Area 'vscode' -Name 'extensions' -Result 'pass' -Detail "$wantedCount/$wantedCount present"
        } else {
            Add-Check -Area 'vscode' -Name 'extensions' -Result 'warn' `
                -Detail ("$($missing.Count) missing: " + (($missing | Select-Object -First 5) -join ', '))
        }

        if ($missingPriority.Count -gt 0) {
            Add-Check -Area 'vscode' -Name 'assistant extensions' -Result 'fail' `
                -Detail ("phase 01 should have installed: " + ($missingPriority -join ', '))
        } else {
            Add-Check -Area 'vscode' -Name 'assistant extensions' -Result 'pass'
        }

        # A deprecated extension still installed means phase 07 did not clean up.
        $stillDeprecated = New-Object System.Collections.ArrayList
        foreach ($dep in @(Get-PropertyOrDefault -InputObject $catalog -Name 'deprecated' -Default @())) {
            $id = [string](Get-PropertyOrDefault -InputObject $dep -Name 'id' -Default '')
            if ($id -and $installedSet.Contains($id)) { [void]$stillDeprecated.Add($id) }
        }
        if ($stillDeprecated.Count -eq 0) {
            Add-Check -Area 'vscode' -Name 'no deprecated extensions' -Result 'pass'
        } else {
            Add-Check -Area 'vscode' -Name 'no deprecated extensions' -Result 'warn' -Detail ($stillDeprecated -join ', ')
        }
    }

    $settingsPath = Join-Path $env:APPDATA 'Code\User\settings.json'
    if (Test-Path -LiteralPath $settingsPath) {
        try {
            $s = Read-JsonFile -Path $settingsPath -StripComments
            $tfBlock = Get-PropertyOrDefault -InputObject $s -Name '[terraform]' -Default $null
            if ($tfBlock) {
                Add-Check -Area 'vscode' -Name 'terraform formatter' -Result 'pass' `
                    -Detail ([string](Get-PropertyOrDefault -InputObject $tfBlock -Name 'editor.defaultFormatter' -Default '?'))
            } else {
                Add-Check -Area 'vscode' -Name 'terraform formatter' -Result 'warn' -Detail 'no [terraform] block in settings.json'
            }
        } catch {
            Add-Check -Area 'vscode' -Name 'settings.json' -Result 'warn' -Detail 'could not be parsed'
        }
    } else {
        Add-Check -Area 'vscode' -Name 'settings.json' -Result 'warn' -Detail 'not found'
    }
}

# --- PowerShell profile ---
$profileTargets = @()
if (Test-CommandExists 'pwsh') {
    $p = & pwsh -NoProfile -NoLogo -Command '$PROFILE.CurrentUserAllHosts' 2>$null | Select-Object -First 1
    if ($p) { $profileTargets += $p }
    $p2 = & pwsh -NoProfile -NoLogo -Command '$PROFILE.AllUsersAllHosts' 2>$null | Select-Object -First 1
    if ($p2) { $profileTargets += $p2 }
}

$linked = $false
foreach ($p in $profileTargets) {
    if ((Test-Path -LiteralPath $p) -and
        (Get-Content -LiteralPath $p -Raw -ErrorAction SilentlyContinue) -match 'win-device-bootstrap') {
        Add-Check -Area 'shell' -Name 'profile linked' -Result 'pass' -Detail $p
        $linked = $true
        break
    }
}
if (-not $linked) {
    Add-Check -Area 'shell' -Name 'profile linked' -Result 'warn' -Detail 'no PowerShell profile dot-sources the generated profile'
}

# The reason the alias names in the generated profile were changed: a built-in
# alias always beats a function of the same name, so a git shortcut called gcm or
# gps could never actually run. Guard against that regressing.
$profileFile = $profileTargets |
    ForEach-Object { Join-Path (Split-Path -Parent $_) 'win-device-bootstrap.profile.ps1' } |
    Where-Object { Test-Path -LiteralPath $_ } |
    Select-Object -First 1

if ($profileFile) {
    $body = Get-Content -LiteralPath $profileFile -Raw
    $declared = [regex]::Matches($body, '(?m)^\s*function\s+([A-Za-z0-9\-_]+)') |
        ForEach-Object { $_.Groups[1].Value }
    $collisions = New-Object System.Collections.ArrayList
    foreach ($name in $declared) {
        $alias = Get-Alias -Name $name -ErrorAction SilentlyContinue
        if ($alias) { [void]$collisions.Add("$name -> $($alias.Definition)") }
    }
    if ($collisions.Count -eq 0) {
        Add-Check -Area 'shell' -Name 'no alias collisions' -Result 'pass' -Detail "$($declared.Count) functions checked"
    } else {
        Add-Check -Area 'shell' -Name 'no alias collisions' -Result 'fail' -Detail ($collisions -join '; ')
    }
}

# --- Things that should NOT be there ---
$profileGlobalJson = Join-Path $env:USERPROFILE 'global.json'
if (Test-Path -LiteralPath $profileGlobalJson) {
    Add-Check -Area 'runtimes' -Name 'no global.json in profile' -Result 'warn' `
        -Detail "$profileGlobalJson pins every project under your profile to one SDK - consider deleting it"
} else {
    Add-Check -Area 'runtimes' -Name 'no global.json in profile' -Result 'pass'
}

$pipIni = Join-Path $env:APPDATA 'pip\pip.ini'
if (Test-Path -LiteralPath $pipIni) {
    $pipBody = Get-Content -LiteralPath $pipIni -Raw -ErrorAction SilentlyContinue
    if ($pipBody -match 'trusted-host') {
        Add-Check -Area 'runtimes' -Name 'pip TLS verification' -Result 'fail' `
            -Detail "$pipIni sets trusted-host, which disables certificate validation for PyPI"
    } else {
        Add-Check -Area 'runtimes' -Name 'pip TLS verification' -Result 'pass'
    }
} else {
    Add-Check -Area 'runtimes' -Name 'pip TLS verification' -Result 'pass' -Detail 'no pip.ini'
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

Write-Step 'Verification report'

$pass = @($checks | Where-Object { $_.Result -eq 'pass' }).Count
$warn = @($checks | Where-Object { $_.Result -eq 'warn' }).Count
$fail = @($checks | Where-Object { $_.Result -eq 'fail' }).Count
$skip = @($checks | Where-Object { $_.Result -eq 'skip' }).Count

$lastArea = ''
foreach ($c in $checks) {
    if ($c.Area -ne $lastArea) {
        Write-Host ''
        Write-Host "  -- $($c.Area) --" -ForegroundColor DarkCyan
        $lastArea = $c.Area
    }
    $marker = '[ OK ]'; $colour = 'Green'
    if ($c.Result -eq 'warn') { $marker = '[WARN]'; $colour = 'Yellow' }
    if ($c.Result -eq 'fail') { $marker = '[FAIL]'; $colour = 'Red' }
    if ($c.Result -eq 'skip') { $marker = '[SKIP]'; $colour = 'DarkGray' }

    $line = '  {0} {1,-32} {2}' -f $marker, $c.Name, $c.Detail
    Write-Host $line -ForegroundColor $colour
}

Write-Host ''
Write-Host ("  {0} passed, {1} warning(s), {2} failure(s), {3} skipped" -f $pass, $warn, $fail, $skip) -ForegroundColor Cyan

# Route through the shared helpers so the entry point's summary and exit code
# reflect the verification result.
if ($fail -gt 0) {
    foreach ($c in @($checks | Where-Object { $_.Result -eq 'fail' })) {
        Write-Fail "verify/$($c.Area): $($c.Name) - $($c.Detail)"
    }
} elseif ($warn -gt 0) {
    Write-Info "$warn check(s) came back with warnings - see above. Most are 'not signed in yet' or 'restart pending'."
} else {
    Write-Ok 'Everything verified.'
}
