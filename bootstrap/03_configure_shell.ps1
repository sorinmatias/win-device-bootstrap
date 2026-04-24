<#
    Phase 3 — Shell: PowerShell 7, Oh My Posh, Modules, Profile
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

$modules = @("posh-git","PSReadLine","Terminal-Icons","Az","Microsoft.Graph","Pester","PSScriptAnalyzer")
foreach ($mod in $modules) {
    if (Get-Module -ListAvailable -Name $mod) { Write-Ok "[SKIP] $mod" }
    else {
        try { Install-Module -Name $mod -Scope AllUsers -Force -AllowClobber -SkipPublisherCheck; Write-Ok $mod }
        catch { Write-Warn "$mod failed: $_" }
    }
}

$themeDir  = if ($env:POSH_THEMES_PATH) { $env:POSH_THEMES_PATH } else { "$env:LOCALAPPDATA\Programs\oh-my-posh\themes" }
$themeFile = Join-Path $PSScriptRoot "config\ohmyposh_theme.json"
$themeDest = "$themeDir\azure-devops.omp.json"
if (Test-Path $themeFile) { Copy-Item $themeFile $themeDest -Force; $poshThemePath = $themeDest; Write-Ok "Custom theme installed" }
else { $poshThemePath = "$themeDir\negligible.omp.json"; Write-Warn "Using built-in theme" }

$wtSettingsPath = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
if (Test-Path $wtSettingsPath) {
    $wts = Get-Content $wtSettingsPath | ConvertFrom-Json
    $ps7p = $wts.profiles.list | Where-Object { $_.name -match "PowerShell" -and $_.name -notmatch "5" } | Select-Object -First 1
    if ($ps7p) { $wts.defaultProfile = $ps7p.guid; $wts | ConvertTo-Json -Depth 20 | Set-Content $wtSettingsPath -Encoding UTF8; Write-Ok "WT: PS7 default" }
}

$ps7 = Get-Command pwsh -ErrorAction SilentlyContinue
$profilePath = if ($ps7) { & pwsh -NoProfile -Command '$PROFILE.AllUsersAllHosts' } else { $PROFILE.AllUsersAllHosts }
$profileDir  = Split-Path $profilePath
if (-not (Test-Path $profileDir)) { New-Item -ItemType Directory -Force -Path $profileDir | Out-Null }

Set-Content -Path $profilePath -Encoding UTF8 -Value @"
if (Get-Command oh-my-posh -ErrorAction SilentlyContinue) { oh-my-posh init pwsh --config '$poshThemePath' | Invoke-Expression }
Import-Module posh-git       -ErrorAction SilentlyContinue
Import-Module Terminal-Icons -ErrorAction SilentlyContinue
Import-Module PSReadLine     -ErrorAction SilentlyContinue
Set-PSReadLineOption -PredictionSource HistoryAndPlugin
Set-PSReadLineOption -PredictionViewStyle ListView
Set-PSReadLineOption -EditMode Windows
Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete

function azl   { az login --use-device-code }
function azs   { param(`$sub) az account set --subscription `$sub }
function azls  { az account list --output table }
function azctx { az account show --query "name" -o tsv }
Set-Alias -Name k  -Value kubectl
function kctx  { kubectl config use-context `$args }
function kns   { kubectl config set-context --current --namespace=`$args }
function kgp   { kubectl get pods `$args }
function klog  { kubectl logs -f `$args }
Set-Alias -Name tf -Value terraform
function tfi   { terraform init }
function tfp   { terraform plan }
function tfa   { terraform apply -auto-approve }
function tfd   { terraform destroy -auto-approve }
Set-Alias -Name d  -Value docker
function gst   { git status }
function glo   { git log --oneline --graph --decorate -20 }
function gpl   { git pull }
function gps   { git push }
function gcm   { param(`$msg) git commit -m `$msg }
function which { param(`$cmd) (Get-Command `$cmd -ErrorAction SilentlyContinue).Source }
function reload { . `$PROFILE }

`$azCtx = (az account show --query "name" -o tsv 2>`$null)
if (`$azCtx) { Write-Host "☁  Azure: " -NoNewline -ForegroundColor DarkCyan; Write-Host `$azCtx -ForegroundColor Cyan }
"@
Write-Ok "PS profile written to $profilePath"
