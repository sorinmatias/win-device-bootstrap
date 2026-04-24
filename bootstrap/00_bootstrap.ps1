#Requires -RunAsAdministrator
<#
    Azure/DevOps Engineer — Windows Environment Bootstrap
    Entry point: run this script as Administrator.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$logDir  = "C:\Logs"
$logFile = "$logDir\bootstrap_$(Get-Date -f 'yyyyMMdd_HHmmss').log"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
Start-Transcript -Path $logFile -Append

function Write-Step { param($msg) Write-Host "`n━━━ $msg ━━━" -ForegroundColor Cyan }
function Write-Ok   { param($msg) Write-Host "  ✔  $msg" -ForegroundColor Green }
function Write-Warn { param($msg) Write-Host "  ⚠  $msg" -ForegroundColor Yellow }
function Write-Fail { param($msg) Write-Host "  ✖  $msg" -ForegroundColor Red }

$root = $PSScriptRoot
if (-not $root) { $root = Split-Path $MyInvocation.MyCommand.Path }

Write-Step "Setting execution policy"
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope LocalMachine -Force
Write-Ok "ExecutionPolicy = RemoteSigned"

Write-Step "Checking winget"
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Warn "winget not found — installing App Installer..."
    $uri = "https://aka.ms/getwinget"
    $pkg = "$env:TEMP\AppInstaller.msixbundle"
    Invoke-WebRequest -Uri $uri -OutFile $pkg -UseBasicParsing
    Add-AppxPackage -Path $pkg
    Write-Ok "winget installed"
} else {
    Write-Ok "winget $(winget --version) found"
}

Write-Step "Configuring PSGallery"
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers | Out-Null
Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
Write-Ok "PSGallery trusted"

function Invoke-Phase {
    param([string]$script, [string]$label)
    Write-Step "Phase: $label"
    $path = Join-Path $root $script
    if (Test-Path $path) {
        & $path
        Write-Ok "$label — done"
    } else {
        Write-Fail "$path not found — skipping"
    }
}

Invoke-Phase "01_cloud_sync.ps1"          "OneDrive + Google Drive sync"
Invoke-Phase "02_install_tools.ps1"       "Install tools"
Invoke-Phase "03_configure_shell.ps1"     "Configure shell"
Invoke-Phase "04_configure_azure.ps1"     "Configure Azure CLI"
Invoke-Phase "05_configure_git.ps1"       "Configure Git & SSH"
Invoke-Phase "06_vscode_extensions.ps1"   "VS Code extensions"
Invoke-Phase "07_configure_runtimes.ps1"  "Node.js, Python & .NET runtimes"
Invoke-Phase "08_brave_extensions.ps1"    "Brave browser extensions"

Write-Host "`n"
Write-Host "╔══════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "║   Bootstrap complete!  Restart advised.  ║" -ForegroundColor Cyan
Write-Host "╚══════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host "  Log saved to: $logFile`n"
Stop-Transcript
$restart = Read-Host "Restart now? (y/n)"
if ($restart -eq 'y') { Restart-Computer -Force }
