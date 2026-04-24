<#
    Phase 5 — Git identity, SSH key, global config, .gitignore_global
    EDIT gitName and gitEmail below, or leave blank to be prompted.
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

$gitName  = ""   # e.g. "John Doe"
$gitEmail = ""   # e.g. "john.doe@company.com"

$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Write-Warn "git not found — skipping."; return }
Write-Ok "Git: $(git --version)"

if (-not $gitName)  { $gitName  = Read-Host "Git user name" }
if (-not $gitEmail) { $gitEmail = Read-Host "Git email" }

git config --global user.name           $gitName
git config --global user.email          $gitEmail
git config --global core.autocrlf       input
git config --global core.editor         "code --wait"
git config --global init.defaultBranch  main
git config --global pull.rebase         false
git config --global push.autoSetupRemote true
git config --global fetch.prune         true
git config --global credential.helper   manager
git config --global alias.st    "status"
git config --global alias.co    "checkout"
git config --global alias.lg    "log --oneline --graph --decorate --all"
git config --global alias.undo  "reset HEAD~1 --mixed"
Write-Ok "Git global config applied"

$sshDir  = "$env:USERPROFILE\.ssh"
$keyPath = "$sshDir\id_ed25519"
if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Force -Path $sshDir | Out-Null }
if (-not (Test-Path $keyPath)) {
    ssh-keygen -t ed25519 -C $gitEmail -f $keyPath -N '""'
    Write-Ok "SSH key generated: $keyPath"
} else { Write-Ok "SSH key already exists: $keyPath" }

Set-Content "$sshDir\config" @"
Host github.com
    HostName github.com
    User git
    IdentityFile ~/.ssh/id_ed25519
    AddKeysToAgent yes

Host ssh.dev.azure.com
    HostName ssh.dev.azure.com
    User git
    IdentityFile ~/.ssh/id_ed25519
    AddKeysToAgent yes
"@
Write-Ok "SSH config written"

$svc = Get-Service -Name ssh-agent -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -ne "Running") { Set-Service -Name ssh-agent -StartupType Automatic; Start-Service ssh-agent }
ssh-add $keyPath 2>$null
Write-Ok "SSH key added to agent"

$pubKey = Get-Content "$keyPath.pub" -Raw
$pubKey | Set-Clipboard
Write-Host "`n  ┌─ Your SSH Public Key (copied to clipboard) ───────────┐" -ForegroundColor Cyan
Write-Host "  │ $pubKey" -ForegroundColor White
Write-Host "  └── Add to GitHub / Azure DevOps / GitLab ────────────┘`n" -ForegroundColor Cyan

$giPath = "$env:USERPROFILE\.gitignore_global"
if (-not (Test-Path $giPath)) {
    Set-Content $giPath @"
.DS_Store
Thumbs.db
desktop.ini
.vscode/settings.json
*.suo
*.user
.idea/
*.env
.env.*
*.tfvars
terraform.tfvars
*.pem
*.key
*.pfx
*_rsa
*_ed25519
bin/
obj/
dist/
node_modules/
__pycache__/
*.pyc
.terraform/
.terraform.lock.hcl
"@
    git config --global core.excludesfile $giPath
    Write-Ok ".gitignore_global created"
}
Write-Ok "Git & SSH configuration complete."
