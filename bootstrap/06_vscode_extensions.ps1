<#
    Phase 6 — VS Code Extensions + settings.json
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
if (-not (Get-Command code -ErrorAction SilentlyContinue)) { Write-Warn "VS Code 'code' not found — launch VS Code once first."; return }

$extensions = @(
    # AI assistants (Copilot + Claude; IntelliCode dropped — Copilot supersedes it)
    "GitHub.copilot","GitHub.copilot-chat",
    "anthropic.claude-code",

    # Azure core (ms-vscode.azure-account is deprecated — sign-in lives in azureresourcegroups now)
    "ms-azuretools.vscode-azureresourcegroups",
    "ms-azuretools.vscode-azurefunctions","ms-azuretools.vscode-bicep",
    "ms-azuretools.vscode-azurecontainerapps","ms-azuretools.vscode-cosmosdb",
    "ms-azuretools.vscode-azurestorage","ms-azuretools.vscode-azureappservice",
    "ms-azuretools.vscode-azurevirtualmachines",
    "ms-azuretools.vscode-azurestaticwebapps",
    "ms-azuretools.vscode-apimanagement",
    "ms-azuretools.vscode-azurelogicapps",
    "ms-azuretools.azure-dev","azapi-vscode.azapi",
    "ms-azure-devops.azure-pipelines","damienaicheh.azure-devops-snippets",

    # CI/CD & Kubernetes
    "GitHub.vscode-github-actions",
    "ms-kubernetes-tools.vscode-kubernetes-tools",
    "ms-kubernetes-tools.vscode-aks-tools",

    # Containers (ms-azuretools.vscode-docker retired — split into docker.docker + vscode-containers)
    "docker.docker","ms-azuretools.vscode-containers",

    # Terraform / IaC (HashiCorp.terraform is the official LSP — 4ops.terraform removed as legacy duplicate)
    "HashiCorp.terraform","ms-azuretools.vscode-azureterraform",
    "redhat.ansible",

    # Languages & runtimes
    "ms-python.python","ms-python.vscode-pylance",
    "ms-dotnettools.csharp","ms-dotnettools.vscode-dotnet-runtime",
    "ms-vscode.powershell","redhat.vscode-yaml",
    "tamasfe.even-better-toml","EditorConfig.EditorConfig",
    "timonwong.shellcheck","foxundermoon.shell-format",

    # Remote dev
    "ms-vscode-remote.remote-ssh",
    "ms-vscode-remote.remote-wsl","ms-vscode-remote.remote-containers",

    # Git
    "eamodio.gitlens","mhutchie.git-graph",
    "GitHub.vscode-pull-request-github",

    # Code quality / formatting
    "esbenp.prettier-vscode","dbaeumer.vscode-eslint",
    "streetsidesoftware.code-spell-checker",
    "SonarSource.sonarlint-vscode","christian-kohler.path-intellisense",
    "Gruntfuggly.todo-tree","ms-vsliveshare.vsliveshare",
    "usernamehw.errorlens",

    # Theming
    "PKief.material-icon-theme","zhuangtongfa.material-theme",

    # API / data / misc utilities (mathematic.vscode-pdf dropped — duplicate of tomoki1207.pdf)
    "humao.rest-client","42Crunch.vscode-openapi",
    "signageos.signageos-vscode-sops","snyk-security.snyk-vulnerability-scanner",
    "ms-playwright.playwright","ms-ossdata.vscode-postgresql","mtxr.sqltools",
    "hediet.vscode-drawio","grafana.vscode-jsonnet",
    "yzhang.markdown-all-in-one","bierner.markdown-mermaid",
    "richie5um2.vscode-sort-json","muhammad-ahmad.xlsx-viewer",
    "tomoki1207.pdf",

    # Accessibility
    "ms-vscode.vscode-speech"
)

# Extensions to uninstall if they're lingering from a previous profile.
# Reasons: deprecated, retired, or redundant with a kept extension above.
$deprecatedExtensions = @(
    "ms-vscode.azure-account",                         # deprecated; sign-in moved into azureresourcegroups
    "ms-azuretools.vscode-docker",                     # retired; split into docker.docker + vscode-containers
    "4ops.terraform",                                  # legacy; superseded by HashiCorp.terraform LSP
    "saoudrizwan.claude-dev",                          # redundant with anthropic.claude-code
    "visualstudioexptteam.vscodeintellicode",          # IntelliCode superseded by Copilot
    "visualstudioexptteam.vscodeintellicode-completions",
    "visualstudioexptteam.vscodeintellicode-insiders",
    "visualstudioexptteam.intellicode-api-usage-examples",
    "mathematic.vscode-pdf"                            # duplicate PDF viewer; keep tomoki1207.pdf
)

$installed = code --list-extensions 2>$null

foreach ($ext in $deprecatedExtensions) {
    if ($installed -contains $ext) {
        $out = code --uninstall-extension $ext 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Info "Uninstalled deprecated: $ext" }
        else { Write-Warn "Uninstall failed: $ext" }
    }
}

$installed = code --list-extensions 2>$null
$total = $extensions.Count; $i = 0
foreach ($ext in $extensions) {
    $i++
    Write-Progress -Activity "VS Code extensions" -Status "$ext ($i/$total)" -PercentComplete ([int]($i/$total*100))
    if ($installed -contains $ext) { Write-Ok "[SKIP] $ext"; continue }
    $out = code --install-extension $ext --force 2>&1
    if ($LASTEXITCODE -eq 0) { Write-Ok $ext } else { Write-Warn "$ext failed" }
}
Write-Progress -Activity "VS Code extensions" -Completed

$vsSettings = @{
    "editor.fontFamily" = "'JetBrainsMono Nerd Font', Consolas, monospace"
    "editor.fontSize" = 14; "editor.fontLigatures" = $true
    "editor.formatOnSave" = $true; "editor.minimap.enabled" = $false
    "terminal.integrated.defaultProfile.windows" = "PowerShell"
    "terminal.integrated.fontFamily" = "'JetBrainsMono Nerd Font'"
    "workbench.colorTheme" = "Material Theme Darker High Contrast"
    "workbench.iconTheme" = "material-icon-theme"
    "files.autoSave" = "onFocusChange"; "files.trimTrailingWhitespace" = $true
    "git.autofetch" = $true; "git.confirmSync" = $false
    "[terraform]" = @{ "editor.defaultFormatter" = "hashicorp.terraform" }
    "[yaml]" = @{ "editor.defaultFormatter" = "esbenp.prettier-vscode" }
    "[powershell]" = @{ "editor.defaultFormatter" = "ms-vscode.powershell" }
}
$vsDir = "$env:APPDATA\Code\User"
New-Item -ItemType Directory -Force -Path $vsDir | Out-Null
$vsSettings | ConvertTo-Json -Depth 10 | Set-Content "$vsDir\settings.json" -Encoding UTF8
Write-Ok "VS Code settings.json written"
