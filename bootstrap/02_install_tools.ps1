<#
    Phase 2 — Install Tools via Winget
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

$pkgFile = Join-Path $PSScriptRoot "config\winget_packages.json"

$defaultPackages = @(
    @{ id="Brave.Brave";                        name="Brave Browser" }
    @{ id="Google.Chrome";                      name="Google Chrome" }
    @{ id="Mozilla.Firefox";                    name="Firefox" }
    @{ id="Microsoft.AzureCLI";                 name="Azure CLI" }
    @{ id="Microsoft.Bicep";                    name="Bicep CLI" }
    @{ id="Microsoft.AzureFunctionsCoreTools";  name="Azure Functions Core Tools" }
    @{ id="Microsoft.AzCopy10";                 name="AzCopy" }
    @{ id="Microsoft.AzureStorageExplorer";     name="Azure Storage Explorer" }
    @{ id="Microsoft.AzureDataStudio";          name="Azure Data Studio" }
    @{ id="Microsoft.SQLServerManagementStudio";name="SQL Server Management Studio" }
    @{ id="Microsoft.Azure.Kusto.Tools";        name="Azure Data Explorer (Kusto) CLI" }
    @{ id="Microsoft.Azd";                      name="Azure Developer CLI (azd)" }
    @{ id="Microsoft.AzureVPNClient";           name="Azure VPN Client" }
    @{ id="Google.GoogleDrive";                 name="Google Drive" }
    @{ id="Hashicorp.Terraform";                name="Terraform" }
    @{ id="Hashicorp.Packer";                   name="Packer" }
    @{ id="Hashicorp.Vagrant";                  name="Vagrant";             optional=$true }
    @{ id="Pulumi.Pulumi";                      name="Pulumi" }
    @{ id="RedHat.Ansible";                     name="Ansible" }
    @{ id="Kubernetes.kubectl";                 name="kubectl" }
    @{ id="Helm.Helm";                          name="Helm" }
    @{ id="derailed.k9s";                       name="k9s" }
    @{ id="ahmetb.kubectx";                     name="kubectx/kubens" }
    @{ id="fluxcd.flux";                        name="Flux CLI" }
    @{ id="Microsoft.Azure.Kubelogin";          name="kubelogin" }
    @{ id="Docker.DockerDesktop";               name="Docker Desktop" }
    @{ id="Microsoft.VisualStudioCode";         name="VS Code" }
    @{ id="Microsoft.WindowsTerminal";          name="Windows Terminal" }
    @{ id="Microsoft.PowerShell";               name="PowerShell 7" }
    @{ id="JanDeDobbeleer.OhMyPosh";            name="Oh My Posh" }
    @{ id="DEVCOM.JetBrainsMonoNerdFont";        name="JetBrains Mono Nerd Font" }
    @{ id="Git.Git";                            name="Git" }
    @{ id="GitHub.cli";                         name="GitHub CLI" }
    @{ id="GitExtensionsTeam.GitExtensions";    name="Git Extensions" }
    @{ id="CoreyButler.NVMforWindows";          name="nvm-windows" }
    @{ id="AgileBits.1Password";                name="1Password" }
    @{ id="AgileBits.1Password.CLI";            name="1Password CLI" }
    @{ id="Microsoft.PowerToys";                name="PowerToys" }
    @{ id="7zip.7zip";                          name="7-Zip" }
    @{ id="Notepad++.Notepad++";                name="Notepad++" }
    @{ id="Postman.Postman";                    name="Postman" }
    @{ id="Telerik.Fiddler.Everywhere";         name="Fiddler Everywhere" }
    @{ id="SlackTechnologies.Slack";            name="Slack" }
    @{ id="Microsoft.Teams";                    name="Microsoft Teams" }
    @{ id="Greenshot.Greenshot";                name="Greenshot" }
    @{ id="Adobe.Acrobat.Reader.64-bit";        name="Adobe Acrobat Reader" }
    @{ id="mRemoteNG.mRemoteNG";                name="mRemoteNG" }
    @{ id="PuTTY.PuTTY";                        name="PuTTY" }
    @{ id="WinSCP.WinSCP";                      name="WinSCP" }
    @{ id="AquaSecurity.Trivy";                 name="Trivy" }
    @{ id="Microsoft.AzureArtifactsCredentialProvider"; name="Azure Artifacts Credential Provider" }
    @{ id="Grafana.k6";                         name="k6 Load Testing" }
    @{ id="JGraph.Draw";                        name="draw.io Desktop" }
    @{ id="Obsidian.Obsidian";                  name="Obsidian" }
    @{ id="Microsoft.Sysinternals";             name="Sysinternals Suite" }
    @{ id="jqlang.jq";                          name="jq" }
    @{ id="MikeFarah.yq";                       name="yq" }
    @{ id="BurntSushi.ripgrep.MSVC";            name="ripgrep" }
    @{ id="sharkdp.fd";                         name="fd" }
    @{ id="sharkdp.bat";                        name="bat" }
    @{ id="junegunn.fzf";                       name="fzf" }
    @{ id="dandavison.delta";                   name="git-delta" }
    @{ id="voidtools.Everything";               name="Everything" }
    @{ id="WinMerge.WinMerge";                  name="WinMerge" }
    @{ id="WiresharkFoundation.Wireshark";      name="Wireshark";           optional=$true }
    @{ id="JetBrains.Rider";                    name="JetBrains Rider";     optional=$true }
)

if (Test-Path $pkgFile) {
    $packages = Get-Content $pkgFile | ConvertFrom-Json
} else {
    $packages = $defaultPackages
}

$installed = winget list --accept-source-agreements 2>$null | Select-Object -Skip 3
$total = $packages.Count; $current = 0; $failed = @()

foreach ($pkg in $packages) {
    $current++
    $pct = [int](($current / $total) * 100)
    Write-Progress -Activity "Installing tools" -Status "$($pkg.name) ($current/$total)" -PercentComplete $pct
    if ($installed -match [regex]::Escape($pkg.id)) { Write-Ok "[SKIP] $($pkg.name)"; continue }
    try {
        $result = & winget install --id $pkg.id --silent --accept-package-agreements --accept-source-agreements --no-upgrade 2>&1
        if ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq -1978335189) { Write-Ok $pkg.name }
        else { throw "Exit $LASTEXITCODE" }
    } catch {
        if ($pkg.optional) { Write-Warn "$($pkg.name) — optional, skipped" }
        else { Write-Warn "$($pkg.name) — FAILED: $_"; $failed += $pkg.name }
    }
}
Write-Progress -Activity "Installing tools" -Completed
$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
if ($failed.Count -gt 0) { Write-Warn "Failed: $($failed -join ', ')"; } else { Write-Ok "All packages installed." }
