#Requires -Version 5.1
<#
    Phase 09 - OneDrive and Google Drive.

    Runs late rather than first. In the original layout it ran first, which meant it installed
    Google Drive before the package phase got a chance to, and it is the slowest,
    least critical part of the run.

    The important fix is the OneDrive Known Folder Move policy. The original wrote
    the literal string "<YOUR_TENANT_ID>" into HKLM as the KFMSilentOptIn value -
    a real machine-wide policy with a placeholder for a value - and then printed a
    message asking you to go and fix it. Now the tenant id is validated as a GUID
    and the policy is only written when it is genuinely configured.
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

# Every per-user setting below (the Google Drive Run key, the sync clients
# themselves) applies to whichever profile is running this script. If you elevate
# with a separate administrator account, that is not your day-to-day profile.
$runningAs = "$env:USERDOMAIN\$env:USERNAME"
Write-Info "Per-user settings in this phase apply to: $runningAs"

# ---------------------------------------------------------------------------
# OneDrive
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'cloudSync.setupOneDrive' $true) {
    Write-Step 'OneDrive'

    $oneDrivePaths = @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\OneDrive.exe')
        (Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDrive.exe')
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft OneDrive\OneDrive.exe')
    )

    $oneDriveExe = $oneDrivePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1

    if (-not $oneDriveExe) {
        [void](Install-WingetPackage -Id 'Microsoft.OneDrive' -Name 'OneDrive')
        # Poll rather than sleeping a fixed number of seconds, which was both
        # flaky on a slow machine and needlessly slow on a fast one.
        [void](Wait-Until -Description 'the OneDrive executable to appear' -TimeoutSeconds 60 -Condition {
            $script:foundOneDrive = $oneDrivePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
            [bool]$script:foundOneDrive
        })
        $oneDriveExe = $oneDrivePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    }

    if (-not $oneDriveExe) {
        Write-Warn 'OneDrive was not found after installation.'
    } else {
        Write-Ok "OneDrive: $oneDriveExe"

        if (Get-Process -Name OneDrive -ErrorAction SilentlyContinue) {
            Write-Skip 'OneDrive already running'
        } else {
            Start-Process -FilePath $oneDriveExe
            [void](Wait-Until -Description 'OneDrive to start' -TimeoutSeconds 30 -Condition {
                [bool](Get-Process -Name OneDrive -ErrorAction SilentlyContinue)
            })
            Write-Ok 'OneDrive started'
        }

        # --- Known Folder Move ---
        if (Get-ConfigValue $config 'cloudSync.configureOneDriveKfm' $false) {
            $kfmTenant = [string](Get-ConfigValue $config 'cloudSync.oneDriveTenantId' '')
            if (-not $kfmTenant) {
                $kfmTenant = [string](Get-ConfigValue $config 'azure.tenantId' '')
            }

            $parsedGuid = [guid]::Empty
            if (-not [guid]::TryParse($kfmTenant, [ref]$parsedGuid)) {
                Write-Warn "Known Folder Move is enabled but cloudSync.oneDriveTenantId is not a valid GUID ('$kfmTenant'). No policy written."
                Add-BootstrapNote 'Set cloudSync.oneDriveTenantId to your Entra tenant GUID to enable OneDrive Known Folder Move.'
            } else {
                $kfmKey = 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive'
                if (-not (Test-Path $kfmKey)) { New-Item -Path $kfmKey -Force | Out-Null }

                Set-ItemProperty -Path $kfmKey -Name 'KFMSilentOptIn' -Value $parsedGuid.ToString() -Type String
                Set-ItemProperty -Path $kfmKey -Name 'KFMSilentOptInWithNotification' -Value 1 -Type DWord
                Set-ItemProperty -Path $kfmKey -Name 'KFMBlockOptOut' -Value 1 -Type DWord
                # Silent account configuration is the setting that actually signs
                # the user in without prompting; KFM alone does not.
                Set-ItemProperty -Path $kfmKey -Name 'SilentAccountConfig' -Value 1 -Type DWord
                Set-ItemProperty -Path $kfmKey -Name 'FilesOnDemandEnabled' -Value 1 -Type DWord

                Write-Ok "Known Folder Move policy applied for tenant $parsedGuid"
                Write-Info 'Desktop, Documents and Pictures will redirect into OneDrive after the next sign-in.'
            }
        } else {
            Write-Skip 'Known Folder Move not enabled (cloudSync.configureOneDriveKfm)'
        }
    }
}

# ---------------------------------------------------------------------------
# Google Drive
# ---------------------------------------------------------------------------

if (Get-ConfigValue $config 'cloudSync.setupGoogleDrive' $true) {
    Write-Step 'Google Drive'

    $drivePaths = @(
        (Join-Path $env:ProgramFiles 'Google\Drive File Stream\googledrivefs.exe')
        (Join-Path $env:LOCALAPPDATA 'Google\DriveFS\googledrivefs.exe')
    )
    $driveExe = $drivePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1

    if (-not $driveExe) {
        [void](Install-WingetPackage -Id 'Google.GoogleDrive' -Name 'Google Drive')
        Update-SessionPath
        [void](Wait-Until -Description 'the Google Drive executable to appear' -TimeoutSeconds 90 -Condition {
            [bool]($drivePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
        })
        $driveExe = $drivePaths | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    }

    if (-not $driveExe) {
        Write-Warn 'Google Drive was not found after installation.'
    } else {
        Write-Ok "Google Drive: $driveExe"

        if (Get-Process -Name 'GoogleDriveFS' -ErrorAction SilentlyContinue) {
            Write-Skip 'Google Drive already running'
        } else {
            Start-Process -FilePath $driveExe
            [void](Wait-Until -Description 'Google Drive to start' -TimeoutSeconds 45 -Condition {
                [bool](Get-Process -Name 'GoogleDriveFS' -ErrorAction SilentlyContinue)
            })
            Write-Ok 'Google Drive started'
        }

        # The installer normally registers its own startup entry. Only add ours if
        # nothing is there, rather than overwriting whatever Google configured.
        $runKey = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
        $existing = Get-ItemProperty -Path $runKey -Name 'GoogleDriveFS' -ErrorAction SilentlyContinue
        if ($existing) {
            Write-Skip 'Google Drive already set to start at sign-in'
        } else {
            Set-ItemProperty -Path $runKey -Name 'GoogleDriveFS' -Value "`"$driveExe`" --startup_mode" -Type String
            Write-Ok "Google Drive set to start at sign-in (for $runningAs)"
        }
    }

    Add-BootstrapNote 'Sign in to OneDrive and Google Drive to begin syncing - neither can be authenticated unattended.'
}

Write-Step 'Phase 09 complete'
