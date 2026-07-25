#Requires -Version 5.1
<#
    Phase 04 - PowerShell 7 environment: modules, prompt, profile.

    Three things changed from the original approach.

    1. The profile is no longer overwritten. The old version wrote
       $PROFILE.AllUsersAllHosts with Set-Content, destroying whatever was there.
       Now all generated content lives in its own file and the real profile gets a
       single dot-source line inside a delimited managed block, so anything you
       add by hand survives every re-run.

    2. No Azure CLI call at shell startup. The old profile ran `az account show`
       on every new shell, adding seconds of latency to each prompt. The Oh My
       Posh theme already shows the subscription via its azure segment, which
       reads the cached CLI profile from disk instead of calling the API.

    3. Alias names no longer collide with built-ins. `gcm` and `gps` were defined
       as git shortcuts, but both are built-in PowerShell aliases (Get-Command,
       Get-Process) and aliases outrank functions during command resolution - so
       those two functions could never actually run.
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

# ---------------------------------------------------------------------------
# PowerShell modules
# ---------------------------------------------------------------------------

Write-Step 'PowerShell modules'

$modules = New-Object System.Collections.ArrayList
foreach ($m in 'posh-git', 'PSReadLine', 'Terminal-Icons', 'Pester', 'PSScriptAnalyzer', 'powershell-yaml', 'PSFzf') {
    [void]$modules.Add($m)
}

# Az is large and slow to install; make it opt-out rather than unconditional.
# It used to be installed twice - once here and once in the Azure phase.
if (Get-ConfigValue $config 'shell.installAzModule' $true) {
    [void]$modules.Add('Az')
}

# PSReadLine is set to HistoryAndPlugin below, but the "Plugin" half does nothing
# without a predictor installed. These are the two that matter for Azure work.
if (Get-ConfigValue $config 'shell.installAzPredictor' $true) {
    [void]$modules.Add('Az.Tools.Predictor')
    [void]$modules.Add('CompletionPredictor')
}

# The full Microsoft.Graph meta-module is about a gigabyte and takes a very long
# time. Install only the submodules actually used.
foreach ($g in @(Get-ConfigValue $config 'shell.graphModules' @())) {
    if ($g) { [void]$modules.Add($g) }
}

$scope = 'AllUsers'
if (-not (Test-IsAdmin)) {
    $scope = 'CurrentUser'
    Write-Info 'Not elevated - installing modules to CurrentUser scope.'
}

foreach ($mod in $modules) {
    if (Get-Module -ListAvailable -Name $mod) {
        Write-Skip $mod
        continue
    }
    try {
        Write-Info "Installing $mod (this can take a while for Az)..."
        Install-Module -Name $mod -Scope $scope -Force -AllowClobber -SkipPublisherCheck -ErrorAction Stop
        Write-Ok $mod
    } catch {
        Write-Warn "$mod failed to install: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# Oh My Posh theme
# ---------------------------------------------------------------------------

Write-Step 'Prompt theme'

$themeSource = Join-Path $PSScriptRoot 'config\ohmyposh_theme.json'
$themeDir    = $env:POSH_THEMES_PATH
if (-not $themeDir) { $themeDir = Join-Path $env:LOCALAPPDATA 'Programs\oh-my-posh\themes' }

$poshThemePath = ''
if (Test-Path -LiteralPath $themeSource) {
    try {
        if (-not (Test-Path -LiteralPath $themeDir)) {
            New-Item -ItemType Directory -Force -Path $themeDir | Out-Null
        }
        $poshThemePath = Join-Path $themeDir 'azure-devops.omp.json'
        Copy-Item -LiteralPath $themeSource -Destination $poshThemePath -Force
        Write-Ok "Theme installed to $poshThemePath"
        Write-Info 'The theme shows Azure subscription, kubectl context and Terraform workspace in the prompt.'
    } catch {
        Write-Warn "Could not install the custom theme: $($_.Exception.Message)"
        $poshThemePath = ''
    }
} else {
    Write-Warn "Theme file not found at $themeSource"
}

if (-not (Test-CommandExists 'oh-my-posh')) {
    Write-Warn 'oh-my-posh is not on PATH yet. The profile checks for it at runtime, so it will start working once it is.'
}

# ---------------------------------------------------------------------------
# Generated profile
# ---------------------------------------------------------------------------

Write-Step 'PowerShell profile'

# Resolve the pwsh profile path by asking pwsh, so we configure PowerShell 7
# rather than whichever host is running this script.
$profileScope = Get-ConfigValue $config 'shell.profileScope' 'CurrentUser'
$profileProperty = 'CurrentUserAllHosts'
if ($profileScope -eq 'AllUsers') { $profileProperty = 'AllUsersAllHosts' }

$targetProfile = ''
if (Test-CommandExists 'pwsh') {
    try {
        $targetProfile = (& pwsh -NoProfile -NoLogo -Command "`$PROFILE.$profileProperty" 2>$null | Select-Object -First 1)
    } catch {
        Write-Verbose "Could not query pwsh for its profile path: $($_.Exception.Message)"
    }
}
if (-not $targetProfile) {
    $targetProfile = $PROFILE.$profileProperty
    Write-Warn 'pwsh not found - configuring the profile for the current PowerShell host instead.'
}

$profileDir = Split-Path -Parent $targetProfile
if (-not (Test-Path -LiteralPath $profileDir)) {
    New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
}

$generatedProfile = Join-Path $profileDir 'win-device-bootstrap.profile.ps1'

# A single-quoted here-string keeps the body literal, so nothing inside needs
# backtick escaping. Placeholders are substituted afterwards.
$profileBody = @'
# ---------------------------------------------------------------------------
# Generated by win-device-bootstrap (phase 04). Regenerated on every run.
#
# Do not edit this file - put your own customizations in the profile that
# dot-sources it, outside the managed block.
# ---------------------------------------------------------------------------

# --- Prompt ----------------------------------------------------------------
# The azure segment reads the cached CLI profile from disk. It does not call the
# Azure API, so it costs nothing at startup.
if (Get-Command oh-my-posh -ErrorAction SilentlyContinue) {
    $poshTheme = '__POSH_THEME__'
    if ($poshTheme -and (Test-Path -LiteralPath $poshTheme)) {
        oh-my-posh init pwsh --config $poshTheme | Invoke-Expression
    } else {
        oh-my-posh init pwsh | Invoke-Expression
    }
}

# --- Modules ---------------------------------------------------------------
foreach ($_mod in 'posh-git', 'Terminal-Icons') {
    if (Get-Module -ListAvailable -Name $_mod -ErrorAction SilentlyContinue) {
        Import-Module $_mod -ErrorAction SilentlyContinue
    }
}

# --- PSReadLine ------------------------------------------------------------
# Every option is version-guarded. PredictionSource/PredictionViewStyle need
# PSReadLine 2.2+, and the old profile called them unconditionally, which threw
# an error at every prompt on an older build.
if (Get-Module -ListAvailable -Name PSReadLine -ErrorAction SilentlyContinue) {
    Import-Module PSReadLine -ErrorAction SilentlyContinue
    $_psrlVersion = (Get-Module PSReadLine).Version

    Set-PSReadLineOption -EditMode Windows
    Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
    Set-PSReadLineKeyHandler -Key UpArrow   -Function HistorySearchBackward
    Set-PSReadLineKeyHandler -Key DownArrow -Function HistorySearchForward

    if ($_psrlVersion -ge [version]'2.2.0') {
        # Predictor plugins (Az.Tools.Predictor, CompletionPredictor) supply the
        # "Plugin" half of HistoryAndPlugin. Importing Az.Tools.Predictor pulls in
        # Az.Accounts, which costs a few hundred milliseconds at startup - drop it
        # from the list below if you want the fastest possible shell.
        foreach ($_pred in 'Az.Tools.Predictor', 'CompletionPredictor') {
            if (Get-Module -ListAvailable -Name $_pred -ErrorAction SilentlyContinue) {
                Import-Module $_pred -ErrorAction SilentlyContinue
            }
        }
        try {
            Set-PSReadLineOption -PredictionSource HistoryAndPlugin
            Set-PSReadLineOption -PredictionViewStyle ListView
        } catch {
            Set-PSReadLineOption -PredictionSource History
        }
    }
}

# --- fzf -------------------------------------------------------------------
if ((Get-Command fzf -ErrorAction SilentlyContinue) -and
    (Get-Module -ListAvailable -Name PSFzf -ErrorAction SilentlyContinue)) {
    Import-Module PSFzf -ErrorAction SilentlyContinue
    Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' -PSReadlineChordReverseHistory 'Ctrl+r'
}

# --- Azure CLI -------------------------------------------------------------
function azl   { az login --use-device-code @args }
function azls  { az account list --output table }
function azs   { param([Parameter(Mandatory)][string]$Subscription) az account set --subscription $Subscription }
function azctx { az account show --query '{Subscription:name, Tenant:tenantId, User:user.name}' --output table }
function azrg  { az group list --output table }
function azloc { az account list-locations --query '[].name' --output tsv }

# --- Azure DevOps ----------------------------------------------------------
function adopr    { az repos pr list --output table @args }
function adoprc   { az repos pr create --output table @args }
function adobuild { az pipelines build list --top 15 --output table @args }
function adorun   { az pipelines run --output table @args }
function adowi    { az boards work-item show --output table @args }

# --- Terraform -------------------------------------------------------------
# Deliberately no -auto-approve on apply or destroy. The previous version had
# `tfa` and `tfd` aliased to auto-approved apply and destroy, which is a very
# short path to an unrecoverable mistake against a real subscription.
Set-Alias -Name tf -Value terraform -Force
function tfi { terraform init @args }
function tfp { terraform plan @args }
function tfa { terraform apply @args }
function tfd { terraform destroy @args }
function tfv { terraform validate @args }
function tff { terraform fmt -recursive @args }
function tfo { terraform output @args }
function tfw { terraform workspace list @args }
function tfsl { terraform state list @args }
function tfpj {
    # Plan, then emit machine-readable JSON for OPA / conftest / Infracost.
    terraform plan -out tfplan.binary @args
    if ($LASTEXITCODE -eq 0) { terraform show -json tfplan.binary }
}

# --- Kubernetes ------------------------------------------------------------
Set-Alias -Name k -Value kubectl -Force
function kctx { kubectl config use-context @args }
function kctxl { kubectl config get-contexts }
# Takes a named parameter rather than @args: --namespace=@args does not splat,
# it passes the literal token, which silently sets the namespace to "@args".
function kns { param([Parameter(Mandatory)][string]$Namespace) kubectl config set-context --current --namespace=$Namespace }
function kgp  { kubectl get pods @args }
function kgn  { kubectl get nodes @args }
function kgs  { kubectl get svc @args }
function klog { kubectl logs -f @args }
function kex  { kubectl exec -it @args -- /bin/sh }
function kd   { kubectl describe @args }

# --- Docker ----------------------------------------------------------------
Set-Alias -Name d -Value docker -Force
function dps { docker ps @args }
function dim { docker images @args }

# --- Git -------------------------------------------------------------------
# Names chosen to avoid built-in aliases. `gcm` (Get-Command) and `gps`
# (Get-Process) are already taken, and an alias always wins over a function of
# the same name, so shortcuts using those names would silently never run.
function gst  { git status @args }
function gd   { git diff @args }
function gds  { git diff --staged @args }
function glo  { git log --oneline --graph --decorate -20 @args }
function gpl  { git pull @args }
function gpsh { git push @args }
function gcmt { param([Parameter(Mandatory)][string]$Message) git commit -m $Message }
function gco  { git checkout @args }
function gsw  { git switch @args }
function gb   { git branch @args }
function gaa  { git add --all }

# --- Misc ------------------------------------------------------------------
function which { param([Parameter(Mandatory)][string]$Name) (Get-Command $Name -ErrorAction SilentlyContinue).Source }
function reload { . $PROFILE }
function bootstrap-log {
    $dir = Join-Path $env:ProgramData 'win-device-bootstrap\logs'
    if (Test-Path $dir) { Get-ChildItem $dir -Filter '*.log' | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }
}
'@

$profileBody = $profileBody.Replace('__POSH_THEME__', $poshThemePath)

Write-TextFile -Path $generatedProfile -Content $profileBody
Write-Ok "Generated profile: $generatedProfile"

# Link it in without disturbing anything the user already had.
$dotSource = @"
# Loads the win-device-bootstrap generated profile. Add your own customizations
# outside this block - it is rewritten on every bootstrap run.
`$_bootstrapProfile = '$generatedProfile'
if (Test-Path -LiteralPath `$_bootstrapProfile) { . `$_bootstrapProfile }
"@

$changed = Set-ManagedBlock -Path $targetProfile -Content $dotSource
if ($changed) {
    Write-Ok "Linked from $targetProfile"
} else {
    Write-Skip "$targetProfile already links the generated profile"
}

# ---------------------------------------------------------------------------
# Windows Terminal
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'shell.setWindowsTerminalDefault' $true) {
    Write-Step 'Windows Terminal'

    $wtSettings = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json'
    if (-not (Test-Path -LiteralPath $wtSettings)) {
        Write-Skip 'Windows Terminal settings not found - launch it once, then re-run this phase.'
    } else {
        try {
            # Windows Terminal ships JSONC. Parse with comments stripped, and note
            # that writing the file back does drop those comments - hence the
            # backup that Merge/Backup-File takes first.
            $wt = Read-JsonFile -Path $wtSettings -StripComments

            $profiles = $null
            if ($wt) {
                $profilesNode = Get-PropertyOrDefault -InputObject $wt -Name 'profiles' -Default $null
                if ($profilesNode) {
                    $profiles = Get-PropertyOrDefault -InputObject $profilesNode -Name 'list' -Default $null
                }
            }

            if (-not $profiles) {
                Write-Warn 'Could not read the Windows Terminal profile list - leaving it alone.'
            } else {
                $ps7 = $null
                foreach ($p in @($profiles)) {
                    $name = Get-PropertyOrDefault -InputObject $p -Name 'name' -Default ''
                    $source = Get-PropertyOrDefault -InputObject $p -Name 'source' -Default ''
                    if ($name -match 'PowerShell' -and $name -notmatch 'Windows PowerShell' -and -not $source) {
                        $ps7 = $p
                        break
                    }
                }
                if (-not $ps7) {
                    foreach ($p in @($profiles)) {
                        $name = Get-PropertyOrDefault -InputObject $p -Name 'name' -Default ''
                        if ($name -match 'PowerShell' -and $name -notmatch '5') { $ps7 = $p; break }
                    }
                }

                if (-not $ps7) {
                    Write-Warn 'No PowerShell 7 profile found in Windows Terminal yet.'
                } else {
                    $guid = Get-PropertyOrDefault -InputObject $ps7 -Name 'guid' -Default ''
                    $currentDefault = Get-PropertyOrDefault -InputObject $wt -Name 'defaultProfile' -Default ''
                    if ($guid -and $currentDefault -eq $guid) {
                        Write-Skip 'PowerShell 7 is already the default profile'
                    } elseif ($guid) {
                        Write-Info 'Rewriting settings.json drops any comments it contains; a backup is taken first.'
                        $values = [ordered]@{
                            defaultProfile = $guid
                            profiles = [ordered]@{
                                defaults = [ordered]@{
                                    font = [ordered]@{ face = 'JetBrainsMono Nerd Font' }
                                }
                            }
                        }
                        $merged = Merge-JsonFile -Path $wtSettings -Values $values -StripComments
                        if ($null -eq $merged) {
                            Write-Warn 'Windows Terminal settings were left untouched because they could not be parsed.'
                        } else {
                            $ps7Name = Get-PropertyOrDefault -InputObject $ps7 -Name 'name' -Default 'PowerShell'
                            Write-Ok "Default profile set to PowerShell 7 ($ps7Name)"
                        }
                    }
                }
            }
        } catch {
            Write-Warn "Could not update Windows Terminal settings: $($_.Exception.Message)"
        }
    }
}

Write-Step 'Phase 04 complete'
Add-BootstrapNote 'Open a new PowerShell 7 session to pick up the prompt and aliases.'
