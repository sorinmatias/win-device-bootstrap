#Requires -RunAsAdministrator
<#
    Phase 8 — Brave Browser extensions
    Curated for an Azure platform engineer.

    Auto-installs via the Chromium enterprise policy
    `ExtensionInstallForcelist` at HKLM:\SOFTWARE\Policies\BraveSoftware\Brave\
    Force-installed extensions cannot be disabled by the user until the
    policy is removed — adjust the lists below if that matters.
#>

function Write-Ok   { param($m) Write-Host "  ✔  $m" -ForegroundColor Green }
function Write-Warn { param($m) Write-Host "  ⚠  $m" -ForegroundColor Yellow }
function Write-Info { param($m) Write-Host "  ℹ  $m" -ForegroundColor DarkCyan }

# Curated keep + add list. Format: "<extensionId>;<updateUrl>"
$webstoreUpdate = "https://clients2.google.com/service/update2/crx"

$braveExtensions = @(
    # --- Kept from prior profile ---
    @{ id = "fcoeoabgfenejglbffodgkkbkcdhcgfn"; name = "Claude (Anthropic)" }
    @{ id = "nngceckbapebfimnlniiiahkandclblb"; name = "Bitwarden" }
    @{ id = "ldgfbffkinooeloadekpmfoklnobpien"; name = "Raindrop.io" }
    @{ id = "ckkdlimhmcjmikdlpkmbgfkaikojcbjk"; name = "Markdown Viewer" }
    @{ id = "oejgccbfbmkkpaidnkphaiaecficdnfn"; name = "Toggl Track" }
    @{ id = "ponfpcnoihfmfllpaingbgckeeldkhle"; name = "Enhancer for YouTube" }
    @{ id = "khncfooichmfjbepaaaebmommgaepoid"; name = "Unhook (YouTube)" }
    @{ id = "okfkdaglfjjjfefdcppliegebpoegaii"; name = "Scribe" }
    @{ id = "ljflmlehinmoeknoonhibbjpldiijjmm"; name = "Speechify" }
    @{ id = "laankejkbhbdhmipfmgcngdelahlfoji"; name = "StayFocusd" }

    # --- Added for Azure platform engineering ---
    @{ id = "cjpalhdlnbpafiamejdnhcphjbkeiagm"; name = "uBlock Origin" }
    @{ id = "bcjindcccaagfpapjjmafapmmgkkhgoa"; name = "JSON Formatter" }
    @{ id = "bkhaagjahfmjljalopjnoealnfndnagc"; name = "Octotree (GitHub)" }
    @{ id = "idgpnmonknjnojddfkpgkljpfnnfcklj"; name = "ModHeader" }
    @{ id = "eimadpbcbfnmbkopoojfekhnkhdbieeh"; name = "Dark Reader" }
    @{ id = "gppongmhjkpfnbhagpmjfkannfbllamg"; name = "Wappalyzer" }
)

# Extensions to blocklist — already-installed copies are disabled on next launch.
$braveBlocklist = @(
    @{ id = "hdokiejnpimakedhajhdlcegeplioahd"; name = "LastPass (superseded by Bitwarden; 2022 breach)" }
    @{ id = "agplbamogoflhammoccnkehefjgkcncl"; name = "Gener8 (monetizes browsing data)" }
    @{ id = "eiimnmioipafcokbfikbljfdeojpcgbh"; name = "BlockSite (duplicate of StayFocusd)" }
    @{ id = "kohfgcgbkjodfcfkcackpagifgbcmimk"; name = "NaturalReader (duplicate of Speechify)" }
    @{ id = "lmjegmlicamnimmfhcmpkclmigmmcbeh"; name = "Application Launcher For Drive (deprecated)" }
    @{ id = "efaidnbmnnnibpcajpcglclefindmkaj"; name = "Adobe Acrobat (Brave has native PDF)" }
    # Uncomment if you don't actively use these — both request broad page access:
    # @{ id = "imbddededgmcgfhfpcjmijokokekbkal"; name = "Nanobrowser (AI web agent — review)" }
    # @{ id = "hjdegeipeelddlekgbjpjpbhocnaonmg"; name = "Scripe (niche LinkedIn tool — review)" }
)

$policyRoot = "HKLM:\SOFTWARE\Policies\BraveSoftware\Brave"
$forceKey   = "$policyRoot\ExtensionInstallForcelist"
$blockKey   = "$policyRoot\ExtensionInstallBlocklist"

New-Item -Path $policyRoot -Force | Out-Null
New-Item -Path $forceKey   -Force | Out-Null
New-Item -Path $blockKey   -Force | Out-Null

# Clear and rewrite the forcelist so the policy reflects exactly what's above.
Get-Item $forceKey | Select-Object -ExpandProperty Property |
    ForEach-Object { Remove-ItemProperty -Path $forceKey -Name $_ -ErrorAction SilentlyContinue }

$i = 1
foreach ($ext in $braveExtensions) {
    $value = "$($ext.id);$webstoreUpdate"
    New-ItemProperty -Path $forceKey -Name "$i" -Value $value -PropertyType String -Force | Out-Null
    Write-Ok ("Forcelist [{0,2}] {1}" -f $i, $ext.name)
    $i++
}

Get-Item $blockKey | Select-Object -ExpandProperty Property |
    ForEach-Object { Remove-ItemProperty -Path $blockKey -Name $_ -ErrorAction SilentlyContinue }

$i = 1
foreach ($ext in $braveBlocklist) {
    New-ItemProperty -Path $blockKey -Name "$i" -Value $ext.id -PropertyType String -Force | Out-Null
    Write-Info ("Blocklist [{0,2}] {1}" -f $i, $ext.name)
    $i++
}

Write-Ok "Brave extension policy written — restart Brave to apply."
