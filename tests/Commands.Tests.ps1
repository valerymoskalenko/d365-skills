#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Checks that each script can find every command that it uses, with only the modules that it loads itself.
# Each check runs in a new PowerShell process. Other tests load more modules, and that can hide a missing one.
# The scripts aren't run, so nothing is sent.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeDiscovery {
    $root = Join-Path $PSScriptRoot '..'
    $patterns = @((Join-Path $root 'scripts' '*.ps1'), (Join-Path $root '.claude' 'skills' '*' 'scripts' '*.ps1'))
    # A folder that isn't there is skipped.
    $scriptFiles = @(Get-ChildItem -Path $patterns -ErrorAction Ignore |
            ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
}

BeforeAll {
    $checkerPath = Join-Path $PSScriptRoot 'Find-MissingCommand.ps1'
}

Describe 'Commands in <Name>' -ForEach $scriptFiles {
    It 'are all available in a new PowerShell process' {
        # Azure CLI and Git might not be installed on the computer that runs the tests.
        $output = @(& pwsh -NoProfile -NonInteractive -File $checkerPath -Path $Path)
        $LASTEXITCODE | Should -Be 0
        $output[-1] | Should -BeLike 'checked with:*'
        $missing = @($output | Select-Object -SkipLast 1 | Where-Object { $_ -notmatch ': (az|git)$' })
        $missing | Should -BeNullOrEmpty
    }
}
