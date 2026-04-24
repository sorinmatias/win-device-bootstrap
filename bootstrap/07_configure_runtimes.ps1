<#
    Phase 7 — Node.js (nvm), Python 3.12, .NET 8+9
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }
function Write-Step { param($m) Write-Host "`n  ── $m ──" -ForegroundColor Cyan }
function Update-Env { $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User") }

Update-Env

# ── NODE.JS ──────────────────────────────────────────────────────────────────
Write-Step "Node.js"
if (-not (Get-Command nvm -ErrorAction SilentlyContinue)) {
    winget install --id CoreyButler.NVMforWindows --silent --accept-package-agreements --accept-source-agreements
    Update-Env; Start-Sleep 5
}
if (Get-Command nvm -ErrorAction SilentlyContinue) {
    $nvmList = nvm list 2>$null
    if ($nvmList -notmatch "lts") { nvm install lts }
    nvm use lts; Update-Env
    Write-Ok "Node: $(node --version 2>$null)  npm: $(npm --version 2>$null)"
    $globals = @("yarn","pnpm","typescript","ts-node","azure-functions-core-tools@4","azurite",
        "@azure/static-web-apps-cli","@angular/cli","nx","nodemon","prettier","eslint","jest","http-server")
    $installed = npm list -g --depth=0 2>$null
    foreach ($pkg in $globals) {
        $n = $pkg -replace "@d.*","" 
        if ($installed -match $n.TrimStart("@").Split("/")[-1]) { Write-Ok "[SKIP] $n" }
        else { npm install -g $pkg --silent 2>$null; if ($LASTEXITCODE -eq 0) { Write-Ok $n } else { Write-Warn "$n failed" } }
    }
} else { Write-Warn "nvm not in PATH — restart terminal and re-run." }

# ── PYTHON ───────────────────────────────────────────────────────────────────
Write-Step "Python"
if (-not (Get-Command python -ErrorAction SilentlyContinue)) {
    winget install --id Python.Python.3.12 --silent --accept-package-agreements --accept-source-agreements
    Update-Env; Start-Sleep 5
}
$py = Get-Command python -ErrorAction SilentlyContinue
if ($py) {
    Write-Ok "Python: $(&$py.Name --version 2>&1)"
    &$py.Name -m pip install --upgrade pip --quiet
    $pkgs = @("azure-cli","azure-identity","azure-mgmt-resource","azure-storage-blob",
        "azure-keyvault-secrets","azure-servicebus","azure-functions",
        "ansible","ansible-lint","checkov","pre-commit",
        "black","pylint","flake8","mypy","isort","pytest","pytest-cov",
        "virtualenv","pipenv","poetry","httpie","rich","pyyaml","jinja2","requests","boto3")
    &$py.Name -m pip install $pkgs --quiet --upgrade 2>$null
    Write-Ok "Python packages installed"
    $pipDir = "$env:APPDATA\pip"
    New-Item -ItemType Directory -Force -Path $pipDir | Out-Null
    Set-Content "$pipDir\pip.ini" "[global]`ntrusted-host = pypi.org`n               files.pythonhosted.org`nindex-url = https://pypi.org/simple"
    Write-Ok "pip.ini configured"
} else { Write-Warn "Python not found — restart terminal and re-run." }

# ── .NET ─────────────────────────────────────────────────────────────────────
Write-Step ".NET"
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    winget install --id Microsoft.DotNet.SDK.8 --silent --accept-package-agreements --accept-source-agreements
    Update-Env; Start-Sleep 5
}
if (-not (dotnet --list-sdks 2>$null | Where-Object { $_ -match "^9\." })) {
    winget install --id Microsoft.DotNet.SDK.9 --silent --accept-package-agreements --accept-source-agreements
    Update-Env
}
if (Get-Command dotnet -ErrorAction SilentlyContinue) {
    Write-Ok ".NET SDKs:"; dotnet --list-sdks | ForEach-Object { Write-Host "       $_" -ForegroundColor DarkGray }
    $tools = @(
        @{id="dotnet-ef";name="EF Core CLI"}
        @{id="dotnet-aspnet-codegenerator";name="ASP.NET Codegen"}
        @{id="Microsoft.Azure.Functions.CoreTools";name="Azure Functions (.NET)"}
        @{id="dotnet-script";name="dotnet-script"}
        @{id="coverlet.console";name="Coverlet"}
    )
    $installedTools = dotnet tool list -g 2>$null
    foreach ($t in $tools) {
        if ($installedTools -match $t.id) { dotnet tool update -g $t.id 2>$null; Write-Ok "[UPDATED] $($t.name)" }
        else { dotnet tool install -g $t.id 2>$null; if ($LASTEXITCODE -eq 0) { Write-Ok $t.name } else { Write-Warn "$($t.name) failed" } }
    }
    foreach ($wl in @("aspire","wasm-tools")) {
        dotnet workload install $wl --skip-sign-check 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Ok "Workload: $wl" } else { Write-Warn "Workload $wl skipped" }
    }
    $sdkVer = dotnet --list-sdks 2>$null | Where-Object { $_ -match "^8\." } | Select-Object -Last 1 | ForEach-Object { ($_ -split " ")[0] }
    if ($sdkVer -and -not (Test-Path "$env:USERPROFILE\global.json")) {
        @{ sdk=@{version=$sdkVer;rollForward="latestMinor"} } | ConvertTo-Json | Set-Content "$env:USERPROFILE\global.json"
        Write-Ok "global.json: SDK $sdkVer"
    }
    Write-Ok ".NET configuration complete"
} else { Write-Warn ".NET not found — restart terminal and re-run." }

Write-Host ""
Write-Ok "Runtime configuration complete. Restart your terminal to pick up all PATH changes."
