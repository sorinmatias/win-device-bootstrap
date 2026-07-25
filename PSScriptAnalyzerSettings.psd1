@{
    # PSScriptAnalyzer configuration for CI and for the VS Code PowerShell
    # extension, which picks this file up automatically from the workspace root.
    Severity = @('Error', 'Warning')

    ExcludeRules = @(
        # These scripts are an interactive console tool. Write-Host is the correct
        # way to produce coloured status output that is not part of the pipeline;
        # Write-Output here would pollute return values.
        'PSAvoidUsingWriteHost',

        # The phase scripts run top-level statements rather than exporting
        # functions, so plural nouns in local helper names are not a concern.
        'PSUseSingularNouns',

        # Every phase reads $ConfigPath/$NonInteractive from its param block even
        # when it only forwards them. Flagging those would mean giving up the
        # uniform phase signature that 00_bootstrap.ps1 relies on, and that the
        # Pester suite asserts.
        'PSReviewUnusedParameter',

        # The state-changing helpers here (Set-ManagedBlock, Set-RegistryValue,
        # Set-PolicyList, Set-RebootRequired, Update-SessionPath) are internal to
        # the scripts, not exported cmdlets. -WhatIf is implemented once, at phase
        # granularity, in 00_bootstrap.ps1 - which is the level a user actually
        # wants to dry-run at.
        'PSUseShouldProcessForStateChangingFunctions',

        # Formatting rules, deliberately not enforced. They are designed to drive
        # Invoke-Formatter, and as CI gates they object to idiomatic PowerShell
        # that is more readable than what they would produce: `} else {` on one
        # line, and continuation lines aligned to their opening construct.
        # Style is handled by .editorconfig instead.
        'PSPlaceOpenBrace',
        'PSPlaceCloseBrace',
        'PSUseConsistentIndentation',
        'PSUseConsistentWhitespace',
        'PSAlignAssignmentStatement'
    )

    Rules = @{
        # Aliases in a committed script are a readability problem, unlike in an
        # interactive session. This one stays on.
        PSAvoidUsingCmdletAliases = @{
            Enable = $true
        }
    }
}
