# Windows Azure Device Bootstrap

PowerShell provisioning for a fresh Windows workstation, aimed at an Azure platform / DevOps engineer whose day is mostly Terraform, Azure and Azure DevOps pipelines.

Phases are numbered, idempotent and independently runnable. One phase failing does not abandon the machine half-configured — failures are recorded and the run continues, then everything is summarized at the end and checked by a verification phase.

## Prerequisites

- Windows 10 or 11, **elevated** PowerShell
- Internet access
- `winget` — phase 00 installs App Installer if missing

Works under Windows PowerShell 5.1 (which is all a freshly imaged machine has) as well as PowerShell 7.

## Quickstart

```powershell
git clone https://github.com/sorinmatias/win-device-bootstrap.git
cd win-device-bootstrap

# 1. Fill in your settings (one file, gitignored)
Copy-Item bootstrap\config\bootstrap.settings.example.json bootstrap\config\bootstrap.settings.json
notepad bootstrap\config\bootstrap.settings.json

# 2. See what would happen
.\bootstrap\00_bootstrap.ps1 -WhatIf

# 3. Run it
.\bootstrap\00_bootstrap.ps1
```

Anything you leave blank in the settings file is prompted for at runtime, or skipped entirely with `-NonInteractive`.

## Configuration

Everything machine-specific lives in **one** file: `bootstrap/config/bootstrap.settings.json`. It is gitignored, so your tenant IDs, subscription names, Azure DevOps org and git identity never get committed. `bootstrap.settings.example.json` is committed and doubles as the schema and the default values — your file is layered on top, so you only list what you want to change.

| Section | What it controls |
|---|---|
| `identity` | git user name and email |
| `azure` | tenant, subscription, default location and resource group, DevOps org/project, device-code login |
| `git` | SSH key type and path, 1Password agent, `autocrlf`, delta pager, GitHub key upload |
| `windows` | WSL, Hyper-V, containers, long paths, developer mode, Defender exclusions |
| `packages` | whether to include entries flagged `optional` |
| `shell` | Az module, predictors, Graph submodules, profile scope |
| `vscode` | extension install, optional extensions, font, theme |
| `runtimes` | Node version, .NET SDKs, npm globals, Python CLI tools, dotnet tools |
| `cloudSync` | OneDrive, Known Folder Move, Google Drive |
| `brave` | which extensions are force-installed vs merely installed |

The four data files next to it are the catalogs: `winget_packages.json`, `vscode_extensions.json`, `vscode_settings.json` and `brave_extensions.json`. All are editable without touching any PowerShell.

## Usage

```powershell
.\bootstrap\00_bootstrap.ps1                      # everything
.\bootstrap\00_bootstrap.ps1 -ListPhases          # show the phase table, change nothing
.\bootstrap\00_bootstrap.ps1 -WhatIf              # dry run, including preflight
.\bootstrap\00_bootstrap.ps1 -Phase 07,08         # only VS Code and runtimes
.\bootstrap\00_bootstrap.ps1 -Phase vscode        # match by name as well as number
.\bootstrap\00_bootstrap.ps1 -Skip 09,10          # everything except cloud sync and Brave
.\bootstrap\00_bootstrap.ps1 -NonInteractive      # never prompt; for Intune or a task sequence
.\bootstrap\00_bootstrap.ps1 -Phase 99            # just re-verify
```

Any phase also runs standalone: `.\bootstrap\07_vscode.ps1`.

## Phases

| # | Script | What it does |
|---|---|---|
| 00 | [`00_bootstrap.ps1`](bootstrap/00_bootstrap.ps1) | Entry point. Preflight, phase selection, per-phase error isolation, transcript, summary. |
| 01 | [`01_essentials.ps1`](bootstrap/01_essentials.ps1) | **VS Code, Claude Code CLI + extension, Git, PowerShell 7, Windows Terminal.** An editor and an assistant, before anything else. |
| 02 | [`02_windows_features.ps1`](bootstrap/02_windows_features.ps1) | WSL2, Hyper-V, Containers, **long path support**, developer mode, power plan, Defender exclusions. |
| 03 | [`03_install_tools.ps1`](bootstrap/03_install_tools.ps1) | The remaining winget packages from the catalog. |
| 04 | [`04_configure_shell.ps1`](bootstrap/04_configure_shell.ps1) | PowerShell modules, Oh My Posh prompt, Windows Terminal default, generated profile with Terraform/Azure/kubectl shortcuts. |
| 05 | [`05_configure_git.ps1`](bootstrap/05_configure_git.ps1) | Identity, global config, aliases, delta pager, SSH key and agent, global gitignore. |
| 06 | [`06_configure_azure.ps1`](bootstrap/06_configure_azure.ps1) | `az login`, subscription and location defaults, 17 CLI extensions, Bicep, Azure DevOps defaults. |
| 07 | [`07_vscode.ps1`](bootstrap/07_vscode.ps1) | The full extension set (batched) and **merged** settings.json. |
| 08 | [`08_configure_runtimes.ps1`](bootstrap/08_configure_runtimes.ps1) | Node via nvm, Python + pipx CLI tools, .NET SDKs, Aspire CLI. |
| 09 | [`09_cloud_sync.ps1`](bootstrap/09_cloud_sync.ps1) | OneDrive (optional Known Folder Move), Google Drive. |
| 10 | [`10_brave_extensions.ps1`](bootstrap/10_brave_extensions.ps1) | Brave extension policy. |
| 99 | [`99_verify.ps1`](bootstrap/99_verify.ps1) | Read-only check of the resulting machine. Exits non-zero on failure. |

### Why this order

**Phase 01 installs an editor and an assistant first.** A provisioning run is exactly when you discover that some package ID has gone stale or some step does not suit your machine — and installing VS Code somewhere in the middle means the one moment you need an editor is the one moment you do not have one. So VS Code, the Claude Code CLI and extension, Git and PowerShell 7 land before anything else, and from then on you can open the repo and fix a phase while the run is still in progress:

```powershell
cd <this repo>
claude          # then describe what failed
```

Phase 01 does not maintain its own list. It installs the entries flagged `"priority": true` in the same two catalogs everything else uses, so there is no second list to drift out of sync. Phase 03 installs the rest and skips whatever phase 01 already did.

Phase 02 comes next because WSL, Hyper-V and long paths are prerequisites for Docker Desktop and for the deep `.terraform` and `node_modules` paths later phases create. Shell and git precede Azure, because git identity and SSH are what you need to clone something the moment the run finishes. Cloud sync is late: slowest, least critical.

## What you get for Terraform and Azure DevOps

**CLI tools.** Terraform, tflint, terraform-docs, Infracost, OPA, Packer, Trivy, Gitleaks, SOPS, cosign, kubectl, Helm, k9s, kubectx, stern, Flux, kind, kubelogin, Azure CLI, azd, Bicep, AzCopy, Functions Core Tools, Kusto CLI, and the Claude Code CLI. Optional: Terragrunt, tenv, Pulumi.

**VS Code.** The HashiCorp Terraform LSP plus the HCL extension (the Terraform extension deliberately claims only specific `.hcl` suffixes, not bare `.hcl`, so the second one is what handles `terragrunt.hcl` and `.terraform.lock.hcl`), Microsoft Terraform for `azurerm`/`azapi`, Bicep, Infracost inline cost deltas, Trivy IaC scanning, Rego authoring, the Azure Pipelines schema extension **plus** a template-expansion extension, Azure DevOps pull requests in-editor, Kusto/KQL, Azure Policy, the Azure resource explorers, Kubernetes and AKS tools, and Copilot and Claude Code.

Settings wire up a formatter and 2-space indent per language for Terraform, HCL, Bicep, YAML and Azure Pipelines, map pipeline YAML files to the `azure-pipelines` language so they get schema validation, add schema mappings for GitHub Actions, Helm charts and Kustomize, and exclude `.terraform` from search, file watching and the explorer.

**Shell shortcuts** (phase 04): `tfi tfp tfa tfv tff tfo tfw tfsl tfpj` for Terraform, `azl azls azs azctx azrg` for Azure, `adopr adobuild adorun adowi` for Azure DevOps, `k kctx kns kgp kgn kgs klog kex kd` for Kubernetes, plus git shortcuts. `tfpj` runs a plan and emits JSON ready for OPA, conftest or Infracost.

Note that `tfa` and `tfd` are plain `terraform apply` and `terraform destroy` — they intentionally do **not** pass `-auto-approve`.

## Customizing

**Packages** — edit `enabled` in [`config/winget_packages.json`](bootstrap/config/winget_packages.json), or use the picker:

```powershell
.\bootstrap\select_packages.ps1                          # interactive
.\bootstrap\select_packages.ps1 -List                    # show what is enabled
.\bootstrap\select_packages.ps1 -Category iac,kubernetes # narrow the scope
```

The picker toggles flags; it never removes entries from the catalog, so anything you disable can be re-enabled later. It uses `Out-GridView` on 5.1, `Out-ConsoleGridView` if you have `Microsoft.PowerShell.ConsoleGuiTools`, and falls back to a plain numbered text picker that needs nothing installed.

**VS Code extensions** — edit `enabled` in [`config/vscode_extensions.json`](bootstrap/config/vscode_extensions.json). The `deprecated` array lists extensions that are uninstalled if found, each with a reason.

**VS Code settings** — edit [`config/vscode_settings.json`](bootstrap/config/vscode_settings.json). These are *merged* into your existing `settings.json`, not written over it.

**Brave extensions** — edit [`config/brave_extensions.json`](bootstrap/config/brave_extensions.json). Three groups: `force` (machine-wide policy, not user-removable — reserve for security), `recommend` (installed but still removable), `blocked`.

## Safety

Nothing is overwritten without a timestamped `.bak-<stamp>` copy alongside it, and every backup taken during a run is listed in the summary.

Files that get a **delimited managed block** rather than a rewrite, so your own edits survive: the PowerShell profile and `~/.ssh/config`. Files that are **merged** key-by-key: VS Code `settings.json` and Windows Terminal `settings.json`.

Two caveats worth knowing:

- Rewriting `settings.json` for VS Code or Windows Terminal **drops any comments** in those files. They are JSONC and there is no way to round-trip comments through a JSON parser. Hence the backup.
- Phases 05, 07, 08 and 09 write per-user state (`$env:USERPROFILE`, `$env:APPDATA`, `HKCU`). Those land in whichever profile runs the script. If you elevate with a *separate* administrator account, your day-to-day profile will not get the SSH key, git config or VS Code settings. Phase 09 prints which account it is acting as.

`bootstrap.settings.json`, `*.local.ps1`, `config/*.local.*` and `*.bak-*` are gitignored.

## Logs and troubleshooting

Transcript: `%ProgramData%\win-device-bootstrap\logs\bootstrap_<timestamp>.log` (override with `-LogDirectory`). From a configured shell, `bootstrap-log` opens the most recent one.

Start with `.\bootstrap\00_bootstrap.ps1 -Phase 99` — the verification phase tells you what is actually missing rather than making you re-read install output.

| Symptom | Fix |
|---|---|
| winget `0x8A150014` "no package found" | Stale source. `winget source update`, then re-run phase 03. The catalog id may also have gone stale upstream. |
| `code` not found in phase 07 | Launch VS Code once so it registers `code.cmd`, then `-Phase 07`. |
| Node, Python or dotnet "not on PATH" mid-run | Installer PATH changes need a new shell. Open one and re-run that phase. |
| Brave policy not applied | Fully quit Brave, including the tray process. Check `brave://policy`. |
| Docker Desktop will not start | Needs WSL2 or Hyper-V from phase 02 plus a restart. |
| Azure DevOps CLI auth fails | `az devops login --organization https://dev.azure.com/yourorg` with a PAT. |
| Windows Terminal settings not updated | Launch it once so the file exists, then `-Phase 04`. |

## Development

```powershell
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
Invoke-Pester ./tests -Output Detailed
```

72 tests, all static or pure-function — nothing installs anything, so they are safe in CI. They check that every script parses, that every phase honours the `-ConfigPath`/`-NonInteractive` contract and is registered in the entry point, that the catalogs have no duplicate or malformed IDs, that no extension appears in both the wanted and deprecated lists, that every formatter named in the settings is actually installed, that no profile function name is shadowed by a built-in alias, and that the specific defects listed below stay fixed.

CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs the analyzer, the tests, a JSON parse check, and a syntax parse under the **Windows PowerShell 5.1 engine** — because the entry point has to run there on a fresh machine, and that is the only way to catch 7-only syntax before a real first run.

## Notable fixes from the original version

Kept as a record, since several were silent.

**Run-stopping**

- Reading `$pkg.optional` on a JSON-derived object that lacks the key throws `PropertyNotFoundException` under `Set-StrictMode -Version Latest`, and it happened inside a `catch` block — so the **first failed package install aborted the whole bootstrap** with a misleading error. All such reads now go through `Get-PropertyOrDefault`.
- `Invoke-Phase` had no error handling under `$ErrorActionPreference = 'Stop'`, so any phase error killed the run and `Stop-Transcript` never ran, truncating the log exactly where it mattered.
- The literal string `<YOUR_TENANT_ID>` was written into `HKLM` as the OneDrive `KFMSilentOptIn` policy value. Now the tenant is validated as a GUID and the policy is only written when configured.
- A `global.json` in `%USERPROFILE%` pinned every project anywhere under the profile to SDK 8, cancelling out the newer SDK install.

**Security**

- `pip.ini` set `trusted-host` for pypi.org, which disables TLS certificate validation and permits plain HTTP — opening every future `pip install` to package substitution. Removed; phase 99 fails if it reappears.
- `ssh-keygen -N '""'` does not mean "no passphrase" under PowerShell 7. It sets the passphrase to two literal quote characters, producing a key that looks fine until ssh-agent asks for a passphrase nobody knows. (Verified both ways.) The fix is version-aware, because 5.1 and 7 genuinely differ here.

**Silently did nothing**

- `gcm` and `gps` were defined as git shortcuts, but both are built-in aliases (`Get-Command`, `Get-Process`) and an alias always beats a function — so neither could ever run. Renamed to `gcmt`/`gpsh`, and a test now guards against a repeat.
- Install detection matched package IDs as substrings of raw `winget list` text, so `AgileBits.1Password` matched the row for `AgileBits.1Password.CLI` and the desktop app was never installed. Now `winget list --exact --id` per package.
- `-replace "@d.*"` was missing a backslash, so it matched a literal `@d` and stripped nothing — every npm global looked uninstalled on every run.
- `$nvmList -notmatch "lts"` was always true: `nvm list` only ever prints bare version numbers.
- `core.excludesfile` was set inside the branch that *creates* `.gitignore_global`, so if the file already existed git was never told about it.

**Did not exist**

- `az extension add --name bicep` — there is no such extension; `az bicep` is a core command group.
- `dotnet workload install aspire` — the workload was removed; Aspire is now a NuGet SDK plus a standalone CLI.
- `RedHat.Ansible` — not a valid winget id, and Ansible cannot use Windows as a control node anyway.
- `Microsoft.AzureDataStudio` — retired and gone from the winget source.
- `ms-ossdata.vscode-postgresql` and `azapi-vscode.azapi` — unpublished and deprecated respectively.

**Destructive**

The PowerShell profile, `~/.ssh/config`, VS Code `settings.json` and Windows Terminal `settings.json` were each overwritten wholesale, with no backup. All four are now merged or managed-block edited, after a backup.

**Duplicated**

Azure Functions Core Tools was installed three ways (winget, npm, dotnet tool); Azure CLI twice (winget and pip, leaving two `az` on PATH); the `Az` PowerShell module twice; Ansible twice.

**Counterproductive defaults**

- `.gitignore_global` ignored `.terraform.lock.hcl`, which pins provider versions and belongs in the repo, plus `*.tfvars` and `.vscode/settings.json` — all repo-policy decisions that a global ignore file cannot make correctly.
- `tfa`/`tfd` were aliased to `terraform apply -auto-approve` and `terraform destroy -auto-approve`.
- `az account show` ran on every shell startup, adding a network round trip to every new terminal. The Oh My Posh `azure` segment reads the cached CLI profile from disk instead.
- `PredictionSource HistoryAndPlugin` was set without installing any predictor, so the plugin half was inert. `Az.Tools.Predictor` and `CompletionPredictor` are now installed.
- Personal extensions (a YouTube tweak, a focus timer) were force-installed via machine-wide Brave policy, making them unremovable for every account on the device.
- All ten scripts were UTF-8 **without** BOM while containing box-drawing and check-mark glyphs. Windows PowerShell 5.1 reads BOM-less UTF-8 as ANSI, so output would have been mojibake on a fresh machine — the one run where the log matters most. Status output is now ASCII.
