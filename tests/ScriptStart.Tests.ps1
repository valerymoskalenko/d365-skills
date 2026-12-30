#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Starts each script the way a skill does, with "pwsh -NoProfile -File" in a new process, for a made-up project whose
# account has never signed in. Each script must stop with the expected status, before it sends anything.
# Only modes that read: never -Execute, -SignIn, -Send, -TurnOn, -TurnOff or -Delete.
# -PluginRoot tests another copy, for example the installed plugin. A new script needs a line in $starts.
param([string]$PluginRoot = (Join-Path $PSScriptRoot '..'))

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeDiscovery {
    $signIn = 'sign-in-required'
    # The options of each script, and a pattern for its output. {work} is a temporary folder. PROJECT adds -ProjectFolder.
    $starts = [ordered]@{
        'Compare-D365DualWriteBackup' = @('-Backup', '{work}/none1', '-CompareWith', '{work}/none2'), 'config-error'
        'Compare-D365Environment'     = @('-Environment', 'UAT', '-With', 'PROD', 'PROJECT'), $signIn
        'Connect-D365Project'         = @('PROJECT'), $signIn
        'Find-AdoWorkItem'            = @('-Text', 'test', '-OutFile', '{work}/search.md', 'PROJECT'), $signIn
        'Find-D365Entity'             = @('-Environment', 'UAT', '-System', 'Dataverse', '-Text', 'account', 'PROJECT'), $signIn
        'Get-AdoBranchDifference'     = @('-Source', 'dev', '-Target', 'main', 'PROJECT'), $signIn
        'Get-AdoCommit'               = @('PROJECT'), $signIn
        'Get-AdoDeploymentMap'        = @('PROJECT'), $signIn
        'Get-AdoPipeline'             = @('PROJECT'), $signIn
        'Get-AdoPullRequest'          = @('PROJECT'), $signIn
        'Get-AdoReport'               = @('-OutFile', '{work}/report.md', 'PROJECT'), $signIn
        'Get-AdoRun'                  = @('-BuildId', '1', 'PROJECT'), $signIn
        'Get-AdoWorkItem'             = @('-Id', '1', 'PROJECT'), $signIn
        'Get-AlGoReport'              = @('-Show', 'Runs', 'PROJECT'), 'not-configured'
        'Get-BcDiagnostic'            = @('-Environment', 'BC', '-Show', 'Errors', 'PROJECT'), $signIn
        'Get-BcEnvironment'           = @('PROJECT'), $signIn
        'Get-D365BapTools'            = @('PROJECT'), 'not-installed|sign-in-required'   # it looks for d365bap.tools first
        'Get-D365ColumnRequirement'   = @('-Environment', 'UAT', '-Table', 'account', 'PROJECT'), $signIn
        'Get-D365Data'                = @('-Environment', 'UAT', '-System', 'Dataverse', '-Entity', 'account', 'PROJECT'), $signIn
        'Get-D365DualWrite'           = @('-Environment', 'UAT', 'PROJECT'), $signIn
        'Get-D365DualWriteState'      = @('-Environment', 'UAT', 'PROJECT'), $signIn
        'Get-D365Environment'         = @('PROJECT'), $signIn
        'Get-D365EnvironmentDetail'   = @('-Environment', 'UAT', 'PROJECT'), $signIn
        'Get-D365Flow'                = @('-Environment', 'UAT', 'PROJECT'), $signIn
        'Get-D365License'             = @('PROJECT'), $signIn
        'Get-D365LinkedData'          = @('-Environment', 'UAT', '-Table', 'account', '-Select', 'name', 'PROJECT'), $signIn
        'Get-D365OnboardingInfo'      = @('-Link', 'https://contoso.example/'), 'This link is not supported'
        'Get-D365RecordHistory'       = @('-Environment', 'UAT', '-Table', 'account', '-Id', '00000000-0000-0000-0000-000000000005', 'PROJECT'), $signIn
        'Get-D365Solution'            = @('-Environment', 'UAT', 'PROJECT'), $signIn
        'Get-D365Table'               = @('-Environment', 'UAT', '-Table', 'account', 'PROJECT'), $signIn
        'Get-D365Telemetry'           = @('-Environment', 'BC', '-Show', 'Errors', 'PROJECT'), 'not-configured'
        'Get-D365UserAccess'          = @('-Person', 'alex@contoso.com', '-Environment', 'UAT', 'PROJECT'), $signIn
        'Get-ProjectInstructions'     = @(), 'Status: ok'
        'Get-ProjectNotes'            = @('PROJECT'), 'Status : new'
        'Get-TfvcCode'                = @('PROJECT'), $signIn
        'Invoke-AdoChange'            = @('-DraftFile', '{work}/draft.json', 'PROJECT'), 'draft-error'
        'Invoke-AdoWorkItemWrite'     = @('-DraftFile', '{work}/draft.json', 'PROJECT'), 'draft-error'
        'Invoke-D365AccessChange'     = @('-DraftFile', '{work}/draft.json', 'PROJECT'), 'draft-error'
        'New-D365Environment'         = @('-DraftFile', '{work}/draft.json', 'PROJECT'), 'draft-error'
        'New-IssueReport'             = @('-ReportFile', '{work}/draft.json', 'PROJECT'), 'draft-error'
        'Save-D365DualWriteBackup'    = @('-Environment', 'UAT', '-OutFolder', '{work}/backup', 'PROJECT'), $signIn
        'Save-SignInLink'             = @('-Url', 'https://login.microsoftonline.com/test'), ''
        'Save-TfvcCode'               = @('-Path', 'Trunk/A.xml', '-Destination', '{work}/tfvc', 'PROJECT'), $signIn
        'Send-D365Usage'              = @('-Show'), 'UsageData : off'
        'Test-D365EnvironmentPlan'    = @('-Source', 'PROD', '-Target', 'UAT', 'PROJECT'), $signIn
    }
    $cases = @($starts.Keys | ForEach-Object { @{ Name = $_; Options = $starts[$_][0]; Expected = $starts[$_][1] } })
}

Describe 'Starting each script in a new process' -ForEach @(@{ Cases = $cases }) {
    BeforeAll {
        $scriptFolder = Join-Path (Resolve-Path -LiteralPath $PluginRoot).ProviderPath 'scripts'
        $work = Join-Path ([IO.Path]::GetTempPath()) "d365-start-$([guid]::NewGuid().ToString('N'))"
        $project = (New-Item -ItemType Directory -Path (Join-Path $work 'Contoso project') -Force).FullName   # a space in the path
        $environment = @{ NO_COLOR = '1'; D365_SKILLS_LINK_FILE = (Join-Path $work 'link.txt') }
        $previous = @{}
        foreach ($key in $environment.Keys) { $previous[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $environment[$key]) }

        # A new profile name for each run, so that no sign-in on this computer is ever used. No network rule: no IP lookup.
        @{
            schemaVersion = 1; name = 'Contoso'; active = $true
            customerTenant = @{ tenantId = '00000000-0000-0000-0000-000000000001'; domain = 'contoso.com' }
            accounts = @{ test = @{ account = 'consultant@contoso.com'; azProfile = "start-test-$([guid]::NewGuid().ToString('N').Substring(0, 12))" } }
            access = @{ azureDevOps = 'test'; data = 'test'; environmentAdmin = 'test' }
            environments = @(
                @{ name = 'UAT'; type = 'non-production'; foUrl = 'https://contoso-uat.operations.dynamics.com'; dataverseUrl = 'https://contoso-uat.crm.dynamics.com'; environmentId = '00000000-0000-0000-0000-000000000003' }
                @{ name = 'PROD'; type = 'production'; dataverseUrl = 'https://contoso.crm.dynamics.com'; environmentId = '00000000-0000-0000-0000-000000000004' }
                @{ name = 'BC'; type = 'non-production'; bcEnvironment = 'UAT'; bcCompany = 'CRONUS USA, Inc.' })
            azureDevOps = @(@{ organization = 'contoso'; project = 'D365' })
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $project 'd365-project.json')
        Set-Content -LiteralPath (Join-Path $work 'draft.json') -Value '{}'

        # A few at the same time: one after the other takes more than a minute.
        $answers = @{}
        $Cases | ForEach-Object {
            $options = @(foreach ($option in $_.Options) { if ($option -ceq 'PROJECT') { '-ProjectFolder'; $project } else { $option.Replace('{work}', $work) } })
            @{ Name = $_.Name; Path = (Join-Path $scriptFolder "$($_.Name).ps1"); Options = $options }
        } | ForEach-Object -ThrottleLimit 4 -Parallel {
            $options = $_.Options
            $output = & pwsh -NoProfile -NonInteractive -File $_.Path @options 2>&1 | Out-String -Width 4000
            [pscustomobject]@{ Name = $_.Name; ExitCode = $LASTEXITCODE; Text = ($output -replace '\s+', ' ') }
        } | ForEach-Object { $answers[$_.Name] = $_ }
    }

    AfterAll {
        foreach ($key in $previous.Keys) { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore
    }

    It '<Name> stops with: <Expected>' -ForEach $cases {
        $answers[$Name].Text | Should -Match $Expected
        $answers[$Name].ExitCode | Should -Be 0 -Because $answers[$Name].Text
    }
    It 'saves the sign-in link in the file' {
        Get-Content -LiteralPath (Join-Path $work 'link.txt') | Should -BeExactly 'https://login.microsoftonline.com/test'
    }
    It 'has a line for every script' {
        $names = @(Get-ChildItem -Path (Join-Path $scriptFolder '*.ps1') | ForEach-Object BaseName | Sort-Object)
        $names | Should -Be @($answers.Keys | Sort-Object)
    }
}
