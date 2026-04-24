<#
    Phase 1 — Cloud Storage Sync (OneDrive + Google Drive)
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }
function Write-Step { param($m) Write-Host "`n  ── $m" -ForegroundColor Cyan }

# ── ONEDRIVE ────────────────────────────────────────────────────────────────
Write-Step "OneDrive"
$odPaths = @(
    "$env:LOCALAPPDATA\Microsoft\OneDrive\OneDrive.exe",
    "$env:ProgramFiles\Microsoft OneDrive\OneDrive.exe"
)
$odExe = $odPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $odExe) {
    winget install --id Microsoft.OneDrive --silent --accept-package-agreements --accept-source-agreements
    Start-Sleep -Seconds 10
    $odExe = $odPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if ($odExe) {
    if (-not (Get-Process -Name OneDrive -ErrorAction SilentlyContinue)) { Start-Process $odExe; Start-Sleep 8 }
    $kfmKey = "HKLM:\SOFTWARE\Policies\Microsoft\OneDrive"
    if (-not (Test-Path $kfmKey)) { New-Item -Path $kfmKey -Force | Out-Null }
    Set-ItemProperty -Path $kfmKey -Name "KFMSilentOptIn" -Value "<YOUR_TENANT_ID>" -Type String
    Set-ItemProperty -Path $kfmKey -Name "KFMSilentOptInWithNotification" -Value 1 -Type DWord
    Set-ItemProperty -Path $kfmKey -Name "KFMBlockOptOut" -Value 1 -Type DWord
    Write-Ok "OneDrive started. KFM keys set. Replace <YOUR_TENANT_ID> with your AAD Tenant ID."
} else { Write-Warn "OneDrive not found after install." }

# ── GOOGLE DRIVE ─────────────────────────────────────────────────────────────
Write-Step "Google Drive"
$gdPaths = @(
    "$env:ProgramFiles\Google\Drive File Stream\googledrivefs.exe",
    "$env:LOCALAPPDATA\Google\DriveFS\googledrivefs.exe"
)
$gdExe = $gdPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $gdExe) {
    winget install --id Google.GoogleDrive --silent --accept-package-agreements --accept-source-agreements
    Start-Sleep -Seconds 15
    $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
    $gdExe = $gdPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if ($gdExe) {
    if (-not (Get-Process -Name "googledrivefs" -ErrorAction SilentlyContinue)) { Start-Process $gdExe; Start-Sleep 12 }
    $gdRunKey = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
    Set-ItemProperty -Path $gdRunKey -Name "GoogleDriveFS" -Value "`"$gdExe`" --startup_mode" -Type String
    Write-Ok "Google Drive started and set to auto-start."
} else { Write-Warn "Google Drive not found after install." }

Write-Ok "Cloud sync phase complete."
