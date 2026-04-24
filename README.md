# Windows Azure Device Bootstrap

PowerShell-based provisioning scripts for a fresh Windows dev workstation, tailored for an Azure platform engineer. Installs tools, configures the shell, sets up Azure CLI and Git, installs VS Code and Brave extensions, and provisions Node / Python / .NET runtimes.

## Prerequisites

- Windows 10 or 11
- Administrator PowerShell
- Internet connection
- [winget](https://learn.microsoft.com/windows/package-manager/winget/) — phase 00 installs App Installer if missing

## Quickstart

From an **elevated** PowerShell session:

```powershell
git clone https://github.com/sorinmatias/windows-azure-device-bootstrap.git
cd windows-azure-device-bootstrap
.\bootstrap\00_bootstrap.ps1
```

The entry-point script runs each phase in order and writes a transcript to `C:\Logs\bootstrap_<timestamp>.log`. It prompts to restart at the end.

## Before you run — variables to fill in

Two phases have placeholder variables at the top you should set first:

| File | Variables |
|---|---|
| [`bootstrap/04_configure_azure.ps1`](bootstrap/04_configure_azure.ps1) | `$defaultLocation`, `$defaultTenant`, `$defaultSub`, `$devopsOrg`, `$devopsProject` |
| [`bootstrap/05_configure_git.ps1`](bootstrap/05_configure_git.ps1) | `$gitName`, `$gitEmail` |

Leave them blank and the script will prompt at runtime.

## Customizing what gets installed

### Tools (winget packages) — interactive picker

Run the selector to toggle individual tools on/off before bootstrapping:

```powershell
.\bootstrap\select_packages.ps1
```

This opens an Out-GridView grid of every package in [`config/winget_packages.json`](bootstrap/config/winget_packages.json). `Ctrl+A` selects all; `Ctrl+Click` toggles individual rows; `OK` saves your selection back to the JSON. Phase 02 installs exactly what's in that file on next run.

### VS Code extensions

Edit the `$extensions` array in [`bootstrap/06_vscode_extensions.ps1`](bootstrap/06_vscode_extensions.ps1). Deprecated/duplicate extensions are listed in `$deprecatedExtensions` and removed automatically on run.

### Brave extensions

Edit the `$braveExtensions` (force-install) and `$braveBlocklist` arrays in [`bootstrap/08_brave_extensions.ps1`](bootstrap/08_brave_extensions.ps1). Extensions are applied via Chromium enterprise policy (`ExtensionInstallForcelist` / `ExtensionInstallBlocklist`) and take effect on next Brave launch.

### Azure CLI extensions, PowerShell modules, npm/pip/dotnet globals

Each is a short array near the top of its respective phase script — easy to edit directly.

## Phases

| # | Script | What it does |
|---|---|---|
| 00 | [`00_bootstrap.ps1`](bootstrap/00_bootstrap.ps1) | Entry point. Checks winget, trusts PSGallery, invokes phases in order, writes transcript log. |
| 01 | [`01_cloud_sync.ps1`](bootstrap/01_cloud_sync.ps1) | OneDrive + Google Drive sync setup. |
| 02 | [`02_install_tools.ps1`](bootstrap/02_install_tools.ps1) | Installs winget packages from `config/winget_packages.json`. Idempotent — skips already-installed packages. |
| 03 | [`03_configure_shell.ps1`](bootstrap/03_configure_shell.ps1) | PowerShell modules (Az, Microsoft.Graph, posh-git, PSReadLine, Terminal-Icons), Oh My Posh theme, Windows Terminal default profile, PS7 `$PROFILE` with aliases (`k`, `tf`, git/az/kubectl helpers). |
| 04 | [`04_configure_azure.ps1`](bootstrap/04_configure_azure.ps1) | `az login`, subscription + location defaults, useful `az extension` set (aks-preview, containerapp, bicep, front-door, log-analytics, resource-graph, etc.), DevOps defaults, Bicep CLI, `Az` PS module. |
| 05 | [`05_configure_git.ps1`](bootstrap/05_configure_git.ps1) | Git identity, global config, SSH key, `.gitignore_global`. |
| 06 | [`06_vscode_extensions.ps1`](bootstrap/06_vscode_extensions.ps1) | Installs curated VS Code extensions, removes deprecated/duplicate ones, writes `settings.json`. |
| 07 | [`07_configure_runtimes.ps1`](bootstrap/07_configure_runtimes.ps1) | nvm + Node LTS + npm globals; Python 3.12 + azure-* packages + dev tooling; .NET SDK 8/9 + tools + Aspire workload. |
| 08 | [`08_brave_extensions.ps1`](bootstrap/08_brave_extensions.ps1) | Applies Brave extension policy (force-install curated list, block deprecated ones). |

## Repository layout

```
.
├── README.md
├── .gitignore
└── bootstrap/
    ├── 00_bootstrap.ps1            # Entry point
    ├── 01_cloud_sync.ps1
    ├── 02_install_tools.ps1
    ├── 03_configure_shell.ps1
    ├── 04_configure_azure.ps1
    ├── 05_configure_git.ps1
    ├── 06_vscode_extensions.ps1
    ├── 07_configure_runtimes.ps1
    ├── 08_brave_extensions.ps1
    ├── select_packages.ps1         # Interactive tool picker
    └── config/
        ├── winget_packages.json    # Edited by select_packages.ps1
        └── ohmyposh_theme.json
```

## Logs & troubleshooting

- Transcript: `C:\Logs\bootstrap_<yyyyMMdd_HHmmss>.log`
- If winget throws `0x8a15000f` (package not found), the winget source is out of date — run `winget source update` and retry
- If `code --install-extension` fails with "command not found", launch VS Code once so it registers `code.cmd` on PATH, then re-run phase 06
- If the Brave policy doesn't take effect, fully restart Brave (close all windows including the background process)
- Re-run any phase individually: `.\bootstrap\06_vscode_extensions.ps1`

## Local overrides

Files matching `*.local.ps1` or `bootstrap/config/*.local.*` are gitignored — use them for anything tenant- or machine-specific you don't want committed.
