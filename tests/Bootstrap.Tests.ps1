#Requires -Version 5.1
<#
    Pester tests for the bootstrap scripts.

    These are deliberately all static or pure-function checks - nothing here
    installs anything or touches machine state, so they are safe to run in CI on
    a throwaway runner.

    Run locally:
        Invoke-Pester .\tests -Output Detailed
#>

BeforeAll {
    $script:RepoRoot     = Split-Path -Parent $PSScriptRoot
    $script:BootstrapDir = Join-Path $script:RepoRoot 'bootstrap'
    $script:ConfigDir    = Join-Path $script:BootstrapDir 'config'
    $script:CommonPath   = Join-Path $script:BootstrapDir 'lib\Common.ps1'

    . $script:CommonPath
    Initialize-BootstrapState -Force | Out-Null

    function Get-PhaseScripts {
        Get-ChildItem -Path $script:BootstrapDir -Filter '*.ps1' -File |
            Where-Object { $_.Name -match '^\d\d_' } |
            Sort-Object Name
    }

    # Search executable code only. These scripts document the mistakes they
    # replaced ("the aspire workload no longer exists", "az extension add --name
    # bicep is gone"), so a plain whole-file regex would match the explanation and
    # flag the very thing it is verifying is absent.
    #
    # Uses the PowerShell tokenizer rather than line heuristics, because the
    # explanations live in <# #> block comments whose continuation lines do not
    # begin with a '#'.
    function Find-CodeMatch {
        param([Parameter(Mandatory)][string]$Pattern)

        $hits = New-Object System.Collections.ArrayList
        foreach ($file in Get-ChildItem -Path $script:BootstrapDir -Filter '*.ps1' -Recurse -File) {
            $tokens = $null
            $errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile(
                $file.FullName, [ref]$tokens, [ref]$errors)

            # Blank out every comment region, preserving offsets so line numbers
            # stay accurate.
            $text = [System.Text.StringBuilder]::new((Get-Content -LiteralPath $file.FullName -Raw))
            foreach ($token in $tokens) {
                if ($token.Kind -ne [System.Management.Automation.Language.TokenKind]::Comment) { continue }
                $start = $token.Extent.StartOffset
                $end = $token.Extent.EndOffset
                for ($i = $start; $i -lt $end -and $i -lt $text.Length; $i++) {
                    if ($text[$i] -ne "`n" -and $text[$i] -ne "`r") { $text[$i] = ' ' }
                }
            }

            $lines = $text.ToString() -split "`r?`n"
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match $Pattern) {
                    [void]$hits.Add("$($file.Name):$($i + 1): $($lines[$i].Trim())")
                }
            }
        }
        return $hits
    }
}

Describe 'Script syntax' {
    It 'parses <_> without errors' -ForEach @(
        (Get-ChildItem -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'bootstrap') -Filter '*.ps1' -Recurse -File |
            ForEach-Object { $_.FullName })
    ) {
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($_, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
}

Describe 'Phase contract' {
    It 'every phase accepts -ConfigPath and -NonInteractive' {
        foreach ($phase in Get-PhaseScripts) {
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($phase.FullName, [ref]$null, [ref]$errors)
            $paramBlock = $ast.ParamBlock
            $paramBlock | Should -Not -BeNullOrEmpty -Because "$($phase.Name) needs a param block"

            $names = $paramBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }
            $names | Should -Contain 'ConfigPath'     -Because "$($phase.Name) is invoked with -ConfigPath"
            $names | Should -Contain 'NonInteractive' -Because "$($phase.Name) is invoked with -NonInteractive"
        }
    }

    It 'every phase dot-sources the shared library' {
        foreach ($phase in Get-PhaseScripts) {
            $body = Get-Content -LiteralPath $phase.FullName -Raw
            $body | Should -Match 'lib\\Common\.ps1' -Because "$($phase.Name) should reuse the shared helpers"
        }
    }

    It 'runs the essentials phase first' {
        # The whole point of phase 01 is that an editor and an assistant exist
        # before any phase that could fail. If it stops being first, that is gone.
        $body = Get-Content -LiteralPath (Join-Path $script:BootstrapDir '00_bootstrap.ps1') -Raw
        $order = [regex]::Matches($body, "Script\s*=\s*'([^']+\.ps1)'") |
            ForEach-Object { $_.Groups[1].Value }
        $order[0] | Should -Be '01_essentials.ps1'
    }

    It 'has balanced brackets in every config file' {
        # Guards a specific self-inflicted wound: a bulk find-and-replace whose
        # pattern array flattened performed a single-CHARACTER substitution,
        # turning every '(' in a catalog into 'p'. The JSON still parsed, so only
        # a delimiter count caught it.
        foreach ($file in Get-ChildItem -Path $script:ConfigDir -Filter '*.json' -File) {
            $text = Get-Content -LiteralPath $file.FullName -Raw
            foreach ($pair in @(@('(', ')'), @('[', ']'), @('{', '}'))) {
                $open  = ([regex]::Matches($text, [regex]::Escape($pair[0]))).Count
                $close = ([regex]::Matches($text, [regex]::Escape($pair[1]))).Count
                $open | Should -Be $close -Because "$($file.Name) has unbalanced $($pair[0])$($pair[1])"
            }
        }
    }

    It 'every phase in the entry point registry exists on disk' {
        $body = Get-Content -LiteralPath (Join-Path $script:BootstrapDir '00_bootstrap.ps1') -Raw
        $referenced = [regex]::Matches($body, "Script\s*=\s*'([^']+\.ps1)'") |
            ForEach-Object { $_.Groups[1].Value }

        $referenced.Count | Should -BeGreaterThan 0
        foreach ($name in $referenced) {
            Test-Path -LiteralPath (Join-Path $script:BootstrapDir $name) |
                Should -BeTrue -Because "00_bootstrap.ps1 references $name"
        }
    }

    It 'every numbered phase on disk is registered in the entry point' {
        $body = Get-Content -LiteralPath (Join-Path $script:BootstrapDir '00_bootstrap.ps1') -Raw
        foreach ($phase in Get-PhaseScripts) {
            if ($phase.Name -eq '00_bootstrap.ps1') { continue }
            $body | Should -Match ([regex]::Escape($phase.Name)) -Because "$($phase.Name) exists but is never run"
        }
    }
}

Describe 'JSON configuration' {
    It 'parses <_>' -ForEach @(
        (Get-ChildItem -Path (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'bootstrap') 'config') -Filter '*.json' -File |
            ForEach-Object { $_.FullName })
    ) {
        { Read-JsonFile -Path $_ } | Should -Not -Throw
        (Read-JsonFile -Path $_) | Should -Not -BeNullOrEmpty
    }

    Context 'winget_packages.json' {
        BeforeAll {
            $script:Winget = Read-JsonFile -Path (Join-Path $script:ConfigDir 'winget_packages.json')
            $script:WingetPackages = @(Get-PropertyOrDefault -InputObject $script:Winget -Name 'packages' -Default @())
        }

        It 'has packages' {
            $script:WingetPackages.Count | Should -BeGreaterThan 20
        }

        It 'has no duplicate ids' {
            $ids = $script:WingetPackages | ForEach-Object { Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '' }
            $dupes = $ids | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name }
            $dupes | Should -BeNullOrEmpty
        }

        It 'gives every package an id, name and category' {
            foreach ($p in $script:WingetPackages) {
                (Get-PropertyOrDefault -InputObject $p -Name 'id'       -Default '') | Should -Not -BeNullOrEmpty
                (Get-PropertyOrDefault -InputObject $p -Name 'name'     -Default '') | Should -Not -BeNullOrEmpty
                (Get-PropertyOrDefault -InputObject $p -Name 'category' -Default '') | Should -Not -BeNullOrEmpty
            }
        }

        It 'uses Publisher.Package style ids' {
            foreach ($p in $script:WingetPackages) {
                $id = [string](Get-PropertyOrDefault -InputObject $p -Name 'id' -Default '')
                # '+' is legal in both halves: Notepad++.Notepad++ is a real id.
                $id | Should -Match '^[A-Za-z0-9_\-\+]+(\.[A-Za-z0-9_\-\+]+)+$' -Because "'$id' does not look like a winget id"
            }
        }

        It 'does not reintroduce ids that were removed for being invalid' {
            $ids = $script:WingetPackages | ForEach-Object { Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '' }
            foreach ($gone in @('RedHat.Ansible', 'Microsoft.AzureDataStudio')) {
                $ids | Should -Not -Contain $gone -Because "$gone does not resolve against the winget source"
            }
        }

        It 'includes the tools the user explicitly asked for' {
            $ids = $script:WingetPackages | ForEach-Object { Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '' }
            $ids | Should -Contain 'Microsoft.Teams'
            $ids | Should -Contain 'Anthropic.ClaudeCode'
            $ids | Should -Contain 'Microsoft.VisualStudioCode'
        }

        It 'flags the editor and assistant as priority, so phase 01 installs them first' {
            $priority = @($script:WingetPackages |
                Where-Object { Get-PropertyOrDefault -InputObject $_ -Name 'priority' -Default $false } |
                ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') })

            foreach ($required in @(
                'Microsoft.VisualStudioCode',
                'Anthropic.ClaudeCode',
                'Git.Git',
                'Microsoft.PowerShell'
            )) {
                $priority | Should -Contain $required
            }
        }

        It 'keeps the priority set small, since it runs before the features phase' {
            $priority = @($script:WingetPackages |
                Where-Object { Get-PropertyOrDefault -InputObject $_ -Name 'priority' -Default $false })
            $priority.Count | Should -BeLessOrEqual 8
        }

        It 'never marks a priority package optional' {
            # Phase 01 exists so these are always present; gating them behind
            # packages.installOptional would defeat the point.
            foreach ($p in $script:WingetPackages) {
                if (-not (Get-PropertyOrDefault -InputObject $p -Name 'priority' -Default $false)) { continue }
                (Get-PropertyOrDefault -InputObject $p -Name 'optional' -Default $false) |
                    Should -BeFalse -Because "$(Get-PropertyOrDefault -InputObject $p -Name 'id' -Default '?') is priority"
            }
        }
    }

    Context 'vscode_extensions.json' {
        BeforeAll {
            $script:Code = Read-JsonFile -Path (Join-Path $script:ConfigDir 'vscode_extensions.json')
            $script:CodeExts = @(Get-PropertyOrDefault -InputObject $script:Code -Name 'extensions' -Default @())
            $script:CodeDeprecated = @(Get-PropertyOrDefault -InputObject $script:Code -Name 'deprecated' -Default @())
        }

        It 'has no duplicate ids' {
            $ids = $script:CodeExts | ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') }
            $dupes = $ids | Group-Object -CaseSensitive:$false | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name }
            $dupes | Should -BeNullOrEmpty
        }

        It 'uses publisher.name style ids' {
            foreach ($e in $script:CodeExts) {
                $id = [string](Get-PropertyOrDefault -InputObject $e -Name 'id' -Default '')
                $id | Should -Match '^[A-Za-z0-9][A-Za-z0-9_\-]*\.[A-Za-z0-9][A-Za-z0-9_\-\.]*$' -Because "'$id' is not a valid extension id"
            }
        }

        It 'never lists the same extension as both wanted and deprecated' {
            # The Marketplace is case-insensitive, so HashiCorp.HCL and
            # hashicorp.hcl are the same extension. An overlap here would mean
            # phase 07 uninstalling something it just installed, every run.
            $wanted = @($script:CodeExts | ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') })
            foreach ($dep in $script:CodeDeprecated) {
                $depId = [string](Get-PropertyOrDefault -InputObject $dep -Name 'id' -Default '')
                $clash = $wanted | Where-Object { $_ -ieq $depId }
                $clash | Should -BeNullOrEmpty -Because "'$depId' is in both lists"
            }
        }

        It 'gives every deprecated entry a reason' {
            foreach ($dep in $script:CodeDeprecated) {
                (Get-PropertyOrDefault -InputObject $dep -Name 'reason' -Default '') |
                    Should -Not -BeNullOrEmpty -Because 'a removal should say why'
            }
        }

        It 'includes the Terraform and Azure DevOps essentials, enabled' {
            $enabled = @($script:CodeExts |
                Where-Object { Get-PropertyOrDefault -InputObject $_ -Name 'enabled' -Default $true } |
                Where-Object { -not (Get-PropertyOrDefault -InputObject $_ -Name 'optional' -Default $false) } |
                ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') })

            foreach ($required in @(
                'HashiCorp.terraform',
                'HashiCorp.HCL',
                'ms-azuretools.vscode-azureterraform',
                'ms-azuretools.vscode-bicep',
                'ms-azure-devops.azure-pipelines',
                'ms-azuretools.vscode-azureresourcegroups',
                'anthropic.claude-code'
            )) {
                $enabled | Should -Contain $required
            }
        }

        It 'flags the AI assistant extensions as priority' {
            $priority = @($script:CodeExts |
                Where-Object { Get-PropertyOrDefault -InputObject $_ -Name 'priority' -Default $false } |
                ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') })

            $priority | Should -Contain 'anthropic.claude-code'
            $priority | Should -Contain 'GitHub.copilot-chat'
        }

        It 'does not list GitHub.copilot, which is only a pack pointing at copilot-chat' {
            # Installing it exits 0 but leaves only github.copilot-chat present,
            # so listing it made every run report a phantom failure.
            $ids = @($script:CodeExts | ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') })
            $ids | Should -Not -Contain 'GitHub.copilot'
        }

        It 'never marks a priority extension optional' {
            foreach ($e in $script:CodeExts) {
                if (-not (Get-PropertyOrDefault -InputObject $e -Name 'priority' -Default $false)) { continue }
                (Get-PropertyOrDefault -InputObject $e -Name 'optional' -Default $false) | Should -BeFalse
                (Get-PropertyOrDefault -InputObject $e -Name 'enabled'  -Default $true)  | Should -BeTrue
            }
        }

        It 'excludes extensions that are deprecated upstream' {
            $ids = @($script:CodeExts | ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') })
            foreach ($bad in @('azapi-vscode.azapi', 'ms-ossdata.vscode-postgresql', 'ms-vscode.azure-account', '4ops.terraform')) {
                $ids | Should -Not -Contain $bad
            }
        }
    }

    Context 'vscode_settings.json' {
        BeforeAll {
            $script:CodeSettings = Read-JsonFile -Path (Join-Path $script:ConfigDir 'vscode_settings.json') -StripComments
        }

        It 'sets a Terraform formatter and tab size' {
            $tf = Get-PropertyOrDefault -InputObject $script:CodeSettings -Name '[terraform]' -Default $null
            $tf | Should -Not -BeNullOrEmpty
            (Get-PropertyOrDefault -InputObject $tf -Name 'editor.defaultFormatter' -Default '') | Should -Be 'hashicorp.terraform'
            (Get-PropertyOrDefault -InputObject $tf -Name 'editor.tabSize' -Default 0) | Should -Be 2
        }

        It 'maps Azure Pipelines files to the azure-pipelines language' {
            $assoc = Get-PropertyOrDefault -InputObject $script:CodeSettings -Name 'files.associations' -Default $null
            $assoc | Should -Not -BeNullOrEmpty
            (Get-PropertyOrDefault -InputObject $assoc -Name 'azure-pipelines.yml' -Default '') | Should -Be 'azure-pipelines'
        }

        It 'names only formatters that are actually installed' {
            $installedIds = @(
                (Read-JsonFile -Path (Join-Path $script:ConfigDir 'vscode_extensions.json'))['extensions'] |
                    ForEach-Object { [string](Get-PropertyOrDefault -InputObject $_ -Name 'id' -Default '') }
            )
            foreach ($key in $script:CodeSettings.Keys) {
                if ($key -notmatch '^\[.+\]$') { continue }
                $block = $script:CodeSettings[$key]
                $formatter = [string](Get-PropertyOrDefault -InputObject $block -Name 'editor.defaultFormatter' -Default '')
                if (-not $formatter) { continue }
                $match = $installedIds | Where-Object { $_ -ieq $formatter }
                $match | Should -Not -BeNullOrEmpty -Because "$key names formatter '$formatter', which is not in the extension catalog"
            }
        }
    }

    Context 'bootstrap.settings.example.json' {
        It 'exists, since it supplies the defaults for every Get-ConfigValue lookup' {
            Test-Path -LiteralPath (Join-Path $script:ConfigDir 'bootstrap.settings.example.json') | Should -BeTrue
        }

        It 'ships with no real tenant or identity values committed' {
            $cfg = Read-JsonFile -Path (Join-Path $script:ConfigDir 'bootstrap.settings.example.json')
            (Get-ConfigValue $cfg 'azure.tenantId'        '') | Should -BeNullOrEmpty
            (Get-ConfigValue $cfg 'azure.subscription'    '') | Should -BeNullOrEmpty
            (Get-ConfigValue $cfg 'identity.gitUserName'  '') | Should -BeNullOrEmpty
            (Get-ConfigValue $cfg 'identity.gitUserEmail' '') | Should -BeNullOrEmpty
        }

        It 'defaults Known Folder Move off, so no placeholder policy is ever written' {
            $cfg = Read-JsonFile -Path (Join-Path $script:ConfigDir 'bootstrap.settings.example.json')
            (Get-ConfigValue $cfg 'cloudSync.configureOneDriveKfm' $true) | Should -BeFalse
        }

        It 'targets .NET 10 as the current LTS' {
            $cfg = Read-JsonFile -Path (Join-Path $script:ConfigDir 'bootstrap.settings.example.json')
            @(Get-ConfigValue $cfg 'runtimes.dotnetSdks' @()) | Should -Contain '10'
        }

        It 'does not install azure-cli through pip, which would duplicate the winget install' {
            $cfg = Read-JsonFile -Path (Join-Path $script:ConfigDir 'bootstrap.settings.example.json')
            @(Get-ConfigValue $cfg 'runtimes.pythonCliTools' @()) | Should -Not -Contain 'azure-cli'
        }

        It 'does not install Azure Functions Core Tools through npm, which winget already owns' {
            $cfg = Read-JsonFile -Path (Join-Path $script:ConfigDir 'bootstrap.settings.example.json')
            $npm = @(Get-ConfigValue $cfg 'runtimes.npmGlobals' @())
            ($npm | Where-Object { $_ -like 'azure-functions-core-tools*' }) | Should -BeNullOrEmpty
        }
    }
}

Describe 'Generated PowerShell profile' {
    BeforeAll {
        # The profile body is a here-string inside phase 04. Pull the function
        # names straight out of the source so this test tracks the real thing.
        $script:ShellPhase = Get-Content -LiteralPath (Join-Path $script:BootstrapDir '04_configure_shell.ps1') -Raw
        $script:ProfileFunctions = [regex]::Matches($script:ShellPhase, '(?m)^function\s+([A-Za-z0-9\-_]+)') |
            ForEach-Object { $_.Groups[1].Value }
    }

    It 'defines shell shortcuts' {
        $script:ProfileFunctions.Count | Should -BeGreaterThan 10
    }

    It 'defines no function whose name is shadowed by a built-in alias' {
        # An alias always beats a function during command resolution, so a
        # function named gcm or gps can never run. The original profile defined
        # both: gcm (Get-Command) and gps (Get-Process).
        $collisions = @()
        foreach ($name in $script:ProfileFunctions) {
            $alias = Get-Alias -Name $name -ErrorAction SilentlyContinue
            if ($alias) { $collisions += "$name is already an alias for $($alias.Definition)" }
        }
        $collisions | Should -BeNullOrEmpty
    }

    It 'does not call the Azure CLI at shell startup' {
        # `az account show` in a profile costs a network round trip on every new
        # shell. The Oh My Posh azure segment reads the cached profile instead.
        $body = $script:ShellPhase
        $profileStart = $body.IndexOf("`$profileBody = @'")
        $profileStart | Should -BeGreaterThan 0
        $profileEnd = $body.IndexOf("'@", $profileStart)
        $generated = $body.Substring($profileStart, $profileEnd - $profileStart)

        # az is fine inside a function body (azctx); it must not run at load time.
        $topLevel = ($generated -split "`n") | Where-Object { $_ -match '^\s*az\s' }
        $topLevel | Should -BeNullOrEmpty
    }

    It 'does not auto-approve terraform apply or destroy' {
        $script:ShellPhase | Should -Not -Match 'terraform\s+apply\s+-auto-approve'
        $script:ShellPhase | Should -Not -Match 'terraform\s+destroy\s+-auto-approve'
    }
}

Describe 'Common.ps1 helpers' {
    Context 'Get-PropertyOrDefault' {
        It 'returns the default for a missing property instead of throwing' {
            # This is the exact failure the original scripts hit: reading
            # $pkg.optional under StrictMode threw PropertyNotFoundException from
            # inside a catch block, ending the whole run on the first failure.
            $obj = '{"id":"X"}' | ConvertFrom-Json
            Get-PropertyOrDefault -InputObject $obj -Name 'optional' -Default 'fallback' | Should -Be 'fallback'
        }

        It 'returns the default for a missing hashtable key' {
            Get-PropertyOrDefault -InputObject @{ a = 1 } -Name 'b' -Default 'fallback' | Should -Be 'fallback'
        }

        It 'returns the real value when present' {
            Get-PropertyOrDefault -InputObject @{ a = 1 } -Name 'a' -Default 99 | Should -Be 1
        }

        It 'returns the default for a null input' {
            Get-PropertyOrDefault -InputObject $null -Name 'a' -Default 'fallback' | Should -Be 'fallback'
        }
    }

    Context 'Get-ConfigValue' {
        BeforeAll {
            $script:Cfg = ConvertTo-OrderedHashtable (
                '{"azure":{"tenantId":"abc","nested":{"deep":"yes"}},"blank":"","flag":false}' | ConvertFrom-Json)
        }

        It 'reads a nested dot path' { Get-ConfigValue $script:Cfg 'azure.nested.deep' 'no' | Should -Be 'yes' }
        It 'falls back on a missing path' { Get-ConfigValue $script:Cfg 'azure.nope.deeper' 'fb' | Should -Be 'fb' }
        It 'treats an empty string as unset' { Get-ConfigValue $script:Cfg 'blank' 'fb' | Should -Be 'fb' }
        It 'preserves a literal false' { Get-ConfigValue $script:Cfg 'flag' $true | Should -BeFalse }
    }

    Context 'ConvertTo-OrderedHashtable' {
        It 'keeps a single-element array an array' {
            # Without the leading-comma return, PowerShell unrolls the array and a
            # one-element list comes back as a bare scalar.
            $r = ConvertTo-OrderedHashtable ('{"one":["solo"]}' | ConvertFrom-Json)
            $r['one'] -is [Array] | Should -BeTrue
            $r['one'].Count | Should -Be 1
        }

        It 'keeps an empty array an array' {
            $r = ConvertTo-OrderedHashtable ('{"none":[]}' | ConvertFrom-Json)
            $r['none'] -is [Array] | Should -BeTrue
            $r['none'].Count | Should -Be 0
        }

        It 'preserves scalar types' {
            $r = ConvertTo-OrderedHashtable ('{"b":true,"n":3,"s":"x"}' | ConvertFrom-Json)
            $r['b'] | Should -BeOfType [bool]
            $r['s'] | Should -BeOfType [string]
        }
    }

    Context 'Merge-Hashtable' {
        It 'layers a partial override over defaults' {
            $base = ConvertTo-OrderedHashtable ('{"a":1,"nest":{"x":1,"y":2}}' | ConvertFrom-Json)
            $over = ConvertTo-OrderedHashtable ('{"nest":{"y":99,"z":3}}'      | ConvertFrom-Json)
            $m = Merge-Hashtable -Base $base -Override $over
            $m['a'] | Should -Be 1
            $m['nest']['x'] | Should -Be 1
            $m['nest']['y'] | Should -Be 99
            $m['nest']['z'] | Should -Be 3
        }

        It 'replaces arrays rather than concatenating, and keeps them arrays' {
            $base = ConvertTo-OrderedHashtable ('{"arr":[1,2,3]}' | ConvertFrom-Json)
            $over = ConvertTo-OrderedHashtable ('{"arr":[9]}'     | ConvertFrom-Json)
            $m = Merge-Hashtable -Base $base -Override $over
            $m['arr'] -is [Array] | Should -BeTrue
            $m['arr'].Count | Should -Be 1
            $m['arr'][0] | Should -Be 9
        }

        It 'returns the base when the override is null' {
            (Merge-Hashtable -Base @{ a = 1 } -Override $null)['a'] | Should -Be 1
        }
    }

    Context 'Read-JsonFile -StripComments' {
        It 'parses JSONC with comments and trailing commas' {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("jsonc_{0}.json" -f [guid]::NewGuid())
            $content = @'
{
  // comment containing a } brace and a "quote"
  "a": 1,
  /* block */
  "url": "https://x//y",
  "b": 2,
}
'@
            Set-Content -LiteralPath $tmp -Value $content -Encoding UTF8
            try {
                $parsed = Read-JsonFile -Path $tmp -StripComments
                $parsed['a'] | Should -Be 1
                $parsed['b'] | Should -Be 2
                # A // inside a string literal must survive.
                $parsed['url'] | Should -Be 'https://x//y'
            } finally {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Read-JsonFile with keys differing only in case' {
        It 'parses a file that plain ConvertFrom-Json rejects' {
            # Real VS Code settings.json files contain pairs like CodeGPT.apiKey
            # and codegpt.apiKey. Plain ConvertFrom-Json throws on those ("keys
            # with different casing"), which meant phase 07 could not read an
            # existing settings file at all.
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("case_{0}.json" -f [guid]::NewGuid())
            Set-Content -LiteralPath $tmp -Encoding UTF8 -Value '{"Foo.key":"a","foo.key":"b","other":1}'
            try {
                if ($PSVersionTable.PSVersion.Major -ge 6) {
                    { $null = (Get-Content -LiteralPath $tmp -Raw) | ConvertFrom-Json } |
                        Should -Throw -Because 'this is the failure being worked around'
                }
                { Read-JsonFile -Path $tmp } | Should -Not -Throw
                # Assign outside the scriptblock: a scriptblock runs in a child
                # scope, so an assignment inside it would not be visible here.
                (Read-JsonFile -Path $tmp)['other'] | Should -Be 1
            } finally {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Merge-JsonFile' {
        It 'leaves an unparseable file completely untouched' {
            # Overwriting here would discard every setting the user has. A backup
            # is not sufficient, because they would never know to look for it.
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("bad_{0}.json" -f [guid]::NewGuid())
            $broken = '{ "a": 1, this is not json'
            Set-Content -LiteralPath $tmp -Encoding UTF8 -Value $broken
            try {
                $result = Merge-JsonFile -Path $tmp -Values ([ordered]@{ b = 2 })
                $result | Should -BeNullOrEmpty
                (Get-Content -LiteralPath $tmp -Raw).Trim() | Should -Be $broken
            } finally {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            }
        }

        It 'merges into a valid file, preserving keys it does not manage' {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ok_{0}.json" -f [guid]::NewGuid())
            Set-Content -LiteralPath $tmp -Encoding UTF8 -Value '{"keepMe":"yes","editor.fontSize":11}'
            try {
                $result = Merge-JsonFile -Path $tmp -Values ([ordered]@{ 'editor.fontSize' = 14 })
                $result['keepMe'] | Should -Be 'yes'
                $result['editor.fontSize'] | Should -Be 14
            } finally {
                Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter ((Split-Path $tmp -Leaf) + '*') -ErrorAction SilentlyContinue |
                    Remove-Item -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Set-ManagedBlock' {
        It 'is idempotent and preserves surrounding content' {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("mb_{0}.ps1" -f [guid]::NewGuid())
            Set-Content -LiteralPath $tmp -Value '# user content' -Encoding UTF8
            try {
                Set-ManagedBlock -Path $tmp -Content ". 'a.ps1'" | Should -BeTrue
                Set-ManagedBlock -Path $tmp -Content ". 'a.ps1'" | Should -BeFalse
                Set-ManagedBlock -Path $tmp -Content ". 'b.ps1'" | Should -BeTrue

                $body = Get-Content -LiteralPath $tmp -Raw
                $body | Should -Match '# user content'
                $body | Should -Match "b\.ps1"
                $body | Should -Not -Match "a\.ps1"
                # Exactly one managed block, not one appended per run.
                ([regex]::Matches($body, '>>> win-device-bootstrap >>>')).Count | Should -Be 1
            } finally {
                Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter (Split-Path $tmp -Leaf).Replace('.ps1', '*') -ErrorAction SilentlyContinue |
                    Remove-Item -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Get-WingetExitMeaning' {
        It 'recognises the already-installed code' {
            Get-WingetExitMeaning -1978335135 | Should -Match 'already installed'
        }
        It 'recognises the reboot-required code' {
            Get-WingetExitMeaning -1978335216 | Should -Match 'Reboot'
        }
        It 'renders an unknown code as hex' {
            Get-WingetExitMeaning -12345 | Should -Match '^0x'
        }
    }
}

Describe 'Repository hygiene' {
    It 'gitignores the real settings file so tenant ids are never committed' {
        $gitignore = Get-Content -LiteralPath (Join-Path $script:RepoRoot '.gitignore') -Raw
        $gitignore | Should -Match 'bootstrap\.settings\.json'
    }

    It 'has no committed settings file' {
        Test-Path -LiteralPath (Join-Path $script:ConfigDir 'bootstrap.settings.json') |
            Should -BeFalse -Because 'that file is machine-specific and gitignored'
    }

    It 'does not write a pip trusted-host setting anywhere' {
        # trusted-host disables TLS certificate validation for PyPI.
        Find-CodeMatch -Pattern 'trusted-host\s*=' | Should -BeNullOrEmpty
    }

    It 'does not install the removed dotnet aspire workload' {
        Find-CodeMatch -Pattern 'workload\s+install\s+aspire' | Should -BeNullOrEmpty
    }

    It 'does not try to add a bicep Azure CLI extension, which does not exist' {
        Find-CodeMatch -Pattern 'extension add --name bicep' | Should -BeNullOrEmpty
    }
}
