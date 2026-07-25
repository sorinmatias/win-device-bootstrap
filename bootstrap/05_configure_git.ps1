#Requires -Version 5.1
<#
    Phase 05 - Git identity, global config, SSH.

    Notable corrections versus the original:

    * ~/.ssh/config is no longer overwritten. It gets a delimited managed block,
      so hand-added hosts survive.
    * The empty-passphrase argument is version-aware. `-N '""'` does not mean
      "no passphrase" under PowerShell 7 - it sets the passphrase to two literal
      quote characters, producing a key that looks fine until ssh-agent asks for
      a passphrase nobody knows.
    * core.excludesfile is set unconditionally. It used to sit inside the branch
      that creates .gitignore_global, so if the file already existed then git was
      never actually told about it.
    * .gitignore_global no longer ignores .terraform.lock.hcl or *.tfvars. Lock
      files pin provider versions and belong in the repo; ignoring them globally
      quietly undermines reproducible builds across a team.
    * Azure DevOps specifics: credential.useHttpPath, plus the host key algorithm
      settings ADO over SSH needs.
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

if (-not (Test-CommandExists 'git')) {
    Write-Fail 'git is not on PATH. Run phase 01 first, or open a new shell and re-run this phase.'
    return
}
Write-Ok (git --version)

# ---------------------------------------------------------------------------
# Identity
# ---------------------------------------------------------------------------

Write-Step 'Git identity'

$gitName = Resolve-ConfigValue -Config $config -Path 'identity.gitUserName' `
    -Prompt 'Git user name (e.g. Jane Doe)' -NonInteractive:$NonInteractive
$gitEmail = Resolve-ConfigValue -Config $config -Path 'identity.gitUserEmail' `
    -Prompt 'Git email' -NonInteractive:$NonInteractive

if ($gitName) {
    git config --global user.name $gitName
    Write-Ok "user.name = $gitName"
} else {
    Write-Warn 'user.name not set - add identity.gitUserName to bootstrap.settings.json.'
}
if ($gitEmail) {
    git config --global user.email $gitEmail
    Write-Ok "user.email = $gitEmail"
} else {
    Write-Warn 'user.email not set - add identity.gitUserEmail to bootstrap.settings.json.'
}

# ---------------------------------------------------------------------------
# Global config
# ---------------------------------------------------------------------------

Write-Step 'Git global configuration'

$autocrlf = [string](Get-ConfigValue $config 'git.autocrlf' 'false')

$gitSettings = [ordered]@{
    'init.defaultBranch'   = 'main'
    'core.editor'          = 'code --wait'

    # 'false' leaves line endings as they are on disk and defers the decision to
    # a per-repo .gitattributes, the only place that can get it right for a mixed
    # Windows/Linux pipeline. The old value 'input' forces LF into the working
    # tree on Windows, which trips some tooling.
    'core.autocrlf'        = $autocrlf

    # Pairs with the LongPathsEnabled registry switch from phase 02. Without it,
    # .terraform provider paths and node_modules trees break checkout outright.
    'core.longpaths'       = 'true'

    # Built-in filesystem monitor plus untracked cache: on a large repo this
    # takes `git status` from seconds to milliseconds. Needs git 2.37+.
    'core.fsmonitor'       = 'true'
    'core.untrackedCache'  = 'true'

    'pull.rebase'          = 'false'
    'push.autoSetupRemote' = 'true'
    'push.followTags'      = 'true'
    'fetch.prune'          = 'true'
    'fetch.pruneTags'      = 'true'
    'rebase.autoStash'     = 'true'
    'rebase.autosquash'    = 'true'

    # zdiff3 includes the common ancestor in conflict markers, which makes
    # three-way Terraform and YAML conflicts much easier to reason about. 2.35+.
    'merge.conflictstyle'  = 'zdiff3'
    'diff.colorMoved'      = 'zebra'
    'diff.algorithm'       = 'histogram'
    'rerere.enabled'       = 'true'

    'log.date'             = 'iso'
    'branch.sort'          = '-committerdate'
    'tag.sort'             = 'version:refname'

    'credential.helper'    = 'manager'
}

foreach ($key in $gitSettings.Keys) {
    git config --global $key $gitSettings[$key]
}
Write-Ok "$($gitSettings.Count) global setting(s) applied"

# Azure DevOps issues per-repository credentials, and Git Credential Manager
# needs the path in its lookup key to tell them apart. Without this, the
# credential for one ADO repo gets offered for another and auth fails.
git config --global 'credential.https://dev.azure.com.useHttpPath' true
Write-Ok 'Azure DevOps: credential.useHttpPath enabled'

# ---------------------------------------------------------------------------
# Aliases
# ---------------------------------------------------------------------------

$gitAliases = [ordered]@{
    'st'      = 'status --short --branch'
    'co'      = 'checkout'
    'sw'      = 'switch'
    'br'      = 'branch'
    'lg'      = 'log --oneline --graph --decorate --all -30'
    'last'    = 'log -1 --stat'
    'unstage' = 'restore --staged'
    'undo'    = 'reset HEAD~1 --mixed'
    'amend'   = 'commit --amend --no-edit'
    # --force-with-lease refuses to clobber commits you have not seen, which
    # plain --force will happily do.
    'pushf'   = 'push --force-with-lease'
    'aliases' = 'config --get-regexp ^alias\.'
}
foreach ($name in $gitAliases.Keys) {
    git config --global "alias.$name" $gitAliases[$name]
}
Write-Ok "$($gitAliases.Count) alias(es) configured"

# ---------------------------------------------------------------------------
# delta as the pager
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'git.configureDeltaPager' $true) {
    if (Test-CommandExists 'delta') {
        git config --global core.pager 'delta'
        git config --global interactive.diffFilter 'delta --color-only'
        git config --global delta.navigate true
        git config --global delta.line-numbers true
        git config --global delta.syntax-theme 'Monokai Extended'
        Write-Ok 'delta configured as git pager'
    } else {
        Write-Skip 'delta not installed - skipping pager config'
    }
}

# ---------------------------------------------------------------------------
# Global ignore file
# ---------------------------------------------------------------------------

Write-Step 'Global gitignore'

$ignorePath = Join-Path $env:USERPROFILE '.gitignore_global'
$ignoreBody = @'
# Managed by win-device-bootstrap.
#
# Three things are deliberately absent, because a global ignore is the wrong
# place to decide them:
#   .terraform.lock.hcl    - pins provider versions and SHOULD be committed
#   *.tfvars               - example and non-secret tfvars are routinely committed
#   .vscode/settings.json  - teams often commit shared editor settings
# Ignore those per repository instead, where the decision has context.

# --- OS ---
.DS_Store
Thumbs.db
desktop.ini

# --- Editors / IDEs ---
*.suo
*.user
*.userosscache
*.sln.docstates
.idea/
*.swp
*~

# --- Secrets: never commit these ---
*.pem
*.key
*.pfx
*.p12
id_rsa
id_ecdsa
id_ed25519
.env
.env.local
.env.*.local
*.publishsettings

# --- Build output ---
[Bb]in/
[Oo]bj/
dist/
build/
node_modules/
__pycache__/
*.pyc
.pytest_cache/
.mypy_cache/
.ruff_cache/

# --- Terraform: local state and scratch only ---
.terraform/
*.tfstate
*.tfstate.*
*.tfstate.backup
crash.log
crash.*.log
tfplan
tfplan.binary
override.tf
override.tf.json
*_override.tf
*_override.tf.json
.terraform.tfstate.lock.info
'@

if (Test-Path -LiteralPath $ignorePath) {
    $current = Get-Content -LiteralPath $ignorePath -Raw -Encoding UTF8
    if ($current -and $current.Contains('Managed by win-device-bootstrap')) {
        Write-TextFile -Path $ignorePath -Content $ignoreBody
        Write-Ok 'Refreshed .gitignore_global'
    } else {
        Write-Warn "$ignorePath exists and was not written by this bootstrap - leaving it alone."
        Add-BootstrapNote "Review $ignorePath by hand; the bootstrap did not modify your pre-existing file."
    }
} else {
    Write-TextFile -Path $ignorePath -Content $ignoreBody
    Write-Ok "Created $ignorePath"
}

# Set unconditionally. This used to live inside the "file does not exist" branch,
# so an existing ignore file meant git was never pointed at it.
git config --global core.excludesfile $ignorePath
Write-Ok "core.excludesfile = $ignorePath"

# ---------------------------------------------------------------------------
# SSH key
# ---------------------------------------------------------------------------

Write-Step 'SSH'

$sshDir = Join-Path $env:USERPROFILE '.ssh'
if (-not (Test-Path -LiteralPath $sshDir)) {
    New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
}

$keyType = [string](Get-ConfigValue $config 'git.sshKeyType' 'ed25519')
$keyPath = [string](Get-ConfigValue $config 'git.sshKeyPath' '')
if (-not $keyPath) { $keyPath = Join-Path $sshDir "id_$keyType" }

$useOnePassword = Get-ConfigValue $config 'git.useOnePasswordAgent' $false

if ($useOnePassword) {
    Write-Skip 'Key generation skipped - configured to use the 1Password SSH agent.'
    Add-BootstrapNote 'Turn on the 1Password SSH agent (Settings > Developer > Use the SSH agent) and add your key there. It is served over the standard \\.\pipe\openssh-ssh-agent pipe, so git and ssh find it with no extra config.'
} elseif (-not (Get-ConfigValue $config 'git.generateSshKey' $true)) {
    Write-Skip 'Key generation disabled in settings.'
} elseif (Test-Path -LiteralPath $keyPath) {
    Write-Skip "SSH key already exists: $keyPath"
} else {
    # PowerShell 5.1 and 7 disagree about how an empty string argument reaches a
    # native command. Under 7, -N '' correctly means "no passphrase"; under 5.1
    # the empty argument is dropped and ssh-keygen prompts, so 5.1 needs the
    # quoted form. Passing '""' under 7 sets the passphrase to two literal quote
    # characters - verified, and the bug this replaces.
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $emptyPassphrase = ''
    } else {
        $emptyPassphrase = '""'
    }

    $comment = $gitEmail
    if (-not $comment) { $comment = "$env:USERNAME@$env:COMPUTERNAME" }

    try {
        & ssh-keygen -t $keyType -C $comment -f $keyPath -N $emptyPassphrase -q
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $keyPath)) {
            Write-Ok "SSH key generated: $keyPath"
            Write-Info 'This key has no passphrase. On a work machine consider the 1Password SSH agent instead (git.useOnePasswordAgent).'
        } else {
            Write-Warn "ssh-keygen exited with $LASTEXITCODE - no key was created."
        }
    } catch {
        Write-Warn "ssh-keygen failed: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# ssh-agent
# ---------------------------------------------------------------------------

try {
    $agent = Get-Service -Name ssh-agent -ErrorAction Stop
    if ($agent.StartType -ne 'Automatic') {
        if (Test-IsAdmin) {
            Set-Service -Name ssh-agent -StartupType Automatic
            Write-Ok 'ssh-agent set to start automatically'
        } else {
            Write-Warn 'ssh-agent is not set to auto-start and this session is not elevated.'
        }
    }
    if ($agent.Status -ne 'Running') {
        Start-Service ssh-agent
        Write-Ok 'ssh-agent started'
    } else {
        Write-Skip 'ssh-agent already running'
    }

    if ((Test-Path -LiteralPath $keyPath) -and -not $useOnePassword) {
        $loaded = (& ssh-add -l 2>&1) -join "`n"
        $fingerprint = & ssh-keygen -lf $keyPath 2>&1
        $alreadyLoaded = $false
        if ($LASTEXITCODE -eq 0 -and $fingerprint) {
            $hash = ($fingerprint -split '\s+') | Where-Object { $_ -like 'SHA256:*' } | Select-Object -First 1
            if ($hash -and $loaded -match [regex]::Escape($hash)) { $alreadyLoaded = $true }
        }
        if ($alreadyLoaded) {
            Write-Skip 'Key already loaded in ssh-agent'
        } else {
            & ssh-add $keyPath 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { Write-Ok 'Key added to ssh-agent' }
            else { Write-Warn 'Could not add the key to ssh-agent.' }
        }
    }
} catch {
    Write-Warn "ssh-agent service unavailable: $($_.Exception.Message)"
}

# ---------------------------------------------------------------------------
# ~/.ssh/config
# ---------------------------------------------------------------------------

$sshConfigPath = Join-Path $sshDir 'config'
$sshKeyForConfig = $keyPath.Replace($env:USERPROFILE, '~').Replace('\', '/')

$sshBlock = @"
Host github.com
    HostName github.com
    User git
    IdentityFile $sshKeyForConfig
    IdentitiesOnly yes
    AddKeysToAgent yes

Host ssh.dev.azure.com vs-ssh.visualstudio.com
    HostName ssh.dev.azure.com
    User git
    IdentityFile $sshKeyForConfig
    IdentitiesOnly yes
    AddKeysToAgent yes
    # Azure DevOps presents an RSA host key. OpenSSH 8.8+ disabled the SHA-1
    # rsa signature algorithm by default, which makes verification fail against
    # older ADO endpoints. '+' appends rather than replaces, and this is scoped
    # to this Host block, so no other host is affected.
    HostkeyAlgorithms +ssh-rsa
    PubkeyAcceptedAlgorithms +ssh-rsa
"@

$changed = Set-ManagedBlock -Path $sshConfigPath -Content $sshBlock
if ($changed) { Write-Ok "SSH config updated: $sshConfigPath" }
else { Write-Skip 'SSH config already current' }

# ---------------------------------------------------------------------------
# Publish the public key
# ---------------------------------------------------------------------------

$pubKeyPath = "$keyPath.pub"
if ((Test-Path -LiteralPath $pubKeyPath) -and -not $useOnePassword) {
    $pubKey = (Get-Content -LiteralPath $pubKeyPath -Raw).Trim()

    try {
        Set-Clipboard -Value $pubKey
        Write-Ok 'Public key copied to the clipboard'
    } catch {
        Write-Info 'Could not reach the clipboard (headless session?).'
    }

    Write-Host ''
    Write-Host '  Public key:' -ForegroundColor Cyan
    Write-Host "  $pubKey" -ForegroundColor White
    Write-Host ''

    $uploaded = $false
    if (Get-ConfigValue $config 'git.uploadSshKeyToGitHub' $false) {
        if (Test-CommandExists 'gh') {
            & gh auth status 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                & gh ssh-key add $pubKeyPath --title "$env:COMPUTERNAME (win-device-bootstrap)" 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    Write-Ok 'Public key uploaded to GitHub via gh'
                    $uploaded = $true
                } else {
                    Write-Warn 'gh ssh-key add failed - add the key by hand.'
                }
            } else {
                Write-Info 'gh is installed but not authenticated. Run: gh auth login'
            }
        } else {
            Write-Info 'GitHub CLI not installed - cannot upload automatically.'
        }
    }

    if (-not $uploaded) {
        Add-BootstrapNote "Add your SSH public key to GitHub (github.com/settings/keys) and Azure DevOps (User settings > SSH public keys). It is on your clipboard, and saved at $pubKeyPath"
    }
    Add-BootstrapNote 'Verify SSH afterwards:  ssh -T git@github.com  and  ssh -T git@ssh.dev.azure.com'
}

Write-Step 'Phase 05 complete'
