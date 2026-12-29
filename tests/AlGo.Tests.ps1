#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Made-up data only. gh is never started: Invoke-GhProcess is replaced in every test that would send something.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'AlGo') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
    $repo = 'repos/contoso/bc-sales'

    function Set-Answer {
        # The answer for one address. Body is an object (sent as JSON) or a text.
        param([string]$Address, [object]$Body, [int]$Code = 200, [hashtable]$Header = @{})
        $text = $Body -is [string] ? $Body : (ConvertTo-Json -InputObject $Body -Depth 12 -Compress)
        $lines = @($Header.GetEnumerator() | ForEach-Object { "$($_.Key): $($_.Value)`r`n" }) -join ''
        $global:AlGoTest.Answers[$Address] = "HTTP/2.0 $code Status`nContent-Type: application/json`r`n$lines`r`n$text"
    }
    function Set-File { param([string]$Path, [object]$Body) Set-Answer "$repo/contents/$(($Path -split '/' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/')?ref=main" $Body }
    function Set-Tree {
        param([string[]]$Path, [bool]$Truncated = $false)
        Set-Answer "$repo/git/trees/main?recursive=1" @{ truncated = $Truncated; tree = @($Path | ForEach-Object { @{ type = 'blob'; path = $_ } }) }
    }
    function Set-SecretList {
        param([string[]]$Repository = @(), [string[]]$Organization = @(), [hashtable]$Environment = @{})
        $make = { param($Names) @{ total_count = @($Names).Count; secrets = @(@($Names) | Where-Object { $_ } | ForEach-Object { @{ name = $_ } }) } }
        Set-Answer "$repo/actions/secrets?page=1&per_page=100" (& $make $Repository)
        Set-Answer "$repo/actions/organization-secrets?page=1&per_page=100" (& $make $Organization)
        foreach ($name in $Environment.Keys) { Set-Answer "$repo/environments/$([uri]::EscapeDataString($name))/secrets?page=1&per_page=100" (& $make $Environment[$name]) }
    }
    function Set-EnvironmentList {
        param([object[]]$Item = @())
        Set-Answer "$repo/environments?page=1&per_page=100" @{ total_count = $Item.Count; environments = @($Item) }
        foreach ($entry in $Item) { Set-Answer "$repo/environments/$([uri]::EscapeDataString($entry.name))/secrets?page=1&per_page=100" @{ secrets = @() } }
    }
    function New-Run {
        param([long]$Id, [string]$Path = 'CICD.yaml', [string]$Conclusion = 'success', [string]$Name = ' CI/CD', [string]$Status = 'completed')
        return @{
            id = $Id; name = $Name; path = ".github/workflows/$Path"; display_title = 'Merge order check'; status = $Status; conclusion = $Conclusion ? $Conclusion : $null
            head_branch = 'main'; event = 'push'; run_attempt = 1; actor = @{ login = 'first-person' }; triggering_actor = @{ login = 'alex-contoso' }
            run_started_at = '2026-01-15T10:00:00Z'; updated_at = '2026-01-15T10:20:00Z'
        }
    }
    function New-Job {
        param([long]$Id, [string]$Name, [string]$Conclusion = 'success', [object[]]$Steps = @(), [string]$Status = 'completed', [string]$Runner = 'GitHub Actions 1')
        return @{
            id = $Id; name = $Name; status = $Status; conclusion = $Conclusion ? $Conclusion : $null; steps = $Steps; runner_name = $Runner ? $Runner : $null
            labels = @('windows-latest'); completed_at = $Conclusion ? '2026-01-15T10:15:00Z' : $null
        }
    }
    function Set-JobList { param([long]$RunId, [object[]]$Job) Set-Answer "$repo/actions/runs/$RunId/jobs?page=1&per_page=100" @{ total_count = $Job.Count; jobs = @($Job) } }
    function Set-Log { param([long]$JobId, [string[]]$Line) Set-Answer "$repo/actions/jobs/$JobId/logs" ([char]0xFEFF + (@($Line | ForEach-Object { "2026-01-15T10:01:02.1234567Z $_" }) -join "`n")) }
    function Set-RunList {
        param([string]$File, [object[]]$Run = @(), [int]$Top = 5)
        Set-Answer "$repo/actions/workflows/$File/runs?page=1&per_page=$Top" @{ total_count = $Run.Count; workflow_runs = @($Run) }
    }
    function Get-Report {
        param([string]$Show, [hashtable]$Option = @{})
        return Get-AlGoReport -ProjectFolder $global:AlGoTest.Folder -Repository 'contoso/bc-sales' -Show $Show @Option
    }
    $workflowText = @'
name: ' CI/CD'

on:
  workflow_dispatch:
  push:
    paths-ignore:
      - '**.md'
    branches: [ 'main', 'release/*' ]

jobs:
  Initialization:
    steps:
      - uses: microsoft/AL-Go-Actions/ReadSettings@v10.0
      # uses: microsoft/AL-Go-Actions/ReadSettings@v1.0
      - uses: microsoft/AL-Go-Actions/ReadSecrets@v10.0
        with:
          gitHubSecrets: ${{ toJson(secrets) }}
          getSecrets: 'ghTokenWorkflow'
      - with:
          getSecrets: '${{ steps.envName.outputs.envName }}-AuthContext,${{ steps.envName.outputs.envName }}_AuthContext,AuthContext'
          secrets: 'licenseFileUrl,*codeSignCertificatePassword'
'@
    $deployed = 'Apps to deploy', '- Contoso_Contoso Sales_1.4.27.0.app', 'Dependencies to install', '- None', 'EnvironmentUrl: https://businesscentral.dynamics.com/x', 'Publishing Per Tenant Extensions', 'Contoso_Contoso Sales_1.4.27.0.app - publishing and installing', 'InProgress', 'Completed'
    $noSecret = '##[notice]No Authentication Context found for environment (QA). You must create an environment secret called AUTHCONTEXT or a repository secret called QA_AUTHCONTEXT.'
}

AfterAll { Remove-Variable -Name AlGoTest -Scope Global -ErrorAction Ignore }

Describe 'AL-Go report' {
    BeforeEach {
        $global:AlGoTest = @{
            Answers = @{}; Requests = [System.Collections.Generic.List[string]]::new(); Arguments = [System.Collections.Generic.List[object]]::new(); Next = $null
            Folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        }
        $null = New-Item -ItemType Directory -Path $global:AlGoTest.Folder
        Mock -ModuleName AlGo Start-Sleep { }
        Mock -ModuleName AlGo Start-CliProcess { throw 'A test must never start a program.' }
        Mock -ModuleName D365Skills Get-PublicCountry { 'US' }
        Mock -ModuleName AlGo Invoke-GhProcess {
            $address = $ArgumentList[-1]
            $global:AlGoTest.Requests.Add($address)
            $global:AlGoTest.Arguments.Add($ArgumentList)
            if ($global:AlGoTest.Next) { return $global:AlGoTest.Next }
            $text = $global:AlGoTest.Answers[$address]
            if (-not $text) { $text = "HTTP/2.0 404 Not Found`nContent-Type: application/json`r`n`r`n{`"message`":`"Not Found`"}" }
            $isOk = $text -match '\AHTTP/\S+ 2'
            [pscustomobject]@{ ExitCode = $isOk ? 0 : 1; Output = $text; ErrorText = $isOk ? '' : 'gh: error'; TimedOut = $false; IsCut = $false }
        }
        Set-Answer 'user' @{ login = 'alex-contoso' }
        Set-Answer $repo @{ default_branch = 'main'; private = $true }
        Set-Answer 'repos/microsoft/AL-Go/releases/latest' @{ tag_name = 'v10.1' }
        # An AL-Go repository with one environment.
        Set-Tree '.github/AL-Go-Settings.json', '.AL-Go/settings.json', '.github/workflows/CICD.yaml', 'App/app.json'
        Set-File '.github/AL-Go-Settings.json' @{
            type = 'PTE'; templateUrl = 'https://github.com/microsoft/AL-Go-PTE@main'; environments = @('QA'); DeployToQA = @{ EnvironmentName = 'Contoso-QA'; Branches = @('main') }
        }
        Set-File '.AL-Go/settings.json' @{ country = 'us'; additionalCountries = @('ca') }
        Set-File '.github/workflows/CICD.yaml' $workflowText
        Set-Answer "$repo/actions/variables?page=1&per_page=30" @{ variables = @() }
        Set-Answer "$repo/actions/organization-variables?page=1&per_page=30" @{ variables = @() }
        Set-EnvironmentList @(@{ name = 'QA'; protection_rules = @(); deployment_branch_policy = $null })
        Set-SecretList
    }

    Context 'Requests' {
        It 'sends only GET, to github.com, with a list of arguments' {
            Set-Answer "$repo/actions/runs?page=1&per_page=10" @{ workflow_runs = @() }
            (Get-Report Runs).Status | Should -Be 'ok'
            foreach ($list in $global:AlGoTest.Arguments) {
                ($list | Select-Object -First 6) | Should -Be @('api', '--method', 'GET', '--include', '--hostname', 'github.com')
                $list.Count | Should -Be 11
                $list -join ' ' | Should -Not -Match 'POST|--input|--field| -f | -X |auth'
            }
            $global:AlGoTest.Requests | Should -Be @('user', $repo, "$repo/actions/runs?page=1&per_page=10")
        }

        It 'refuses <Case> before it sends anything' -ForEach @(
            @{ Case = 'a repository with a path'; Repository = 'contoso/bc-sales/../x' }, @{ Case = 'a dot name'; Repository = 'contoso/..' }
            @{ Case = 'a query'; Repository = 'contoso/x?y=1' }, @{ Case = 'an option'; Repository = '--hostname/x' }, @{ Case = 'a link'; Repository = 'https://github.com/contoso/x' }
        ) {
            $result = Get-AlGoReport -ProjectFolder $global:AlGoTest.Folder -Repository $Repository -Show Runs
            $result.Status | Should -Be 'config-error'
            $global:AlGoTest.Requests.Count | Should -Be 0
        }

        It 'checks and escapes every value in an address' {
            InModuleScope AlGo {
                Get-GitHubAddress -Read EnvSecrets -Repository 'contoso/x' -Value @{ environment = 'QA/1 (PROD)&a=b' } | Should -Be 'repos/contoso/x/environments/QA%2F1%20%28PROD%29%26a%3Db/secrets'
                Get-GitHubAddress -Read File -Repository 'contoso/x' -Value @{ path = '.github/Test Current.settings.json' } -Query @{ ref = 'release/1&x' } | Should -Be 'repos/contoso/x/contents/.github/Test%20Current.settings.json?ref=release%2F1%26x'
                foreach ($bad in '../x', 'a/../b', 'a?b', '') { { Get-GitHubAddress -Read File -Repository 'contoso/x' -Value @{ path = $bad } } | Should -Throw }
                { Get-GitHubAddress -Read Run -Repository 'contoso/x' -Value @{ run = '1/logs' } } | Should -Throw
                { Get-GitHubAddress -Read Runs -Repository 'contoso/x' -Query @{ other = '1' } } | Should -Throw
                { Get-GitHubAddress -Read 'Anything' -Repository 'contoso/x' } | Should -Throw
                foreach ($bad in '.', '..') {
                    { Get-GitHubAddress -Read EnvSecrets -Repository 'contoso/x' -Value @{ environment = $bad } } | Should -Throw
                    { Get-GitHubAddress -Read Tree -Repository 'contoso/x' -Value @{ branch = $bad } } | Should -Throw
                }
                Get-GitHubAddress -Read EnvSecrets -Repository 'contoso/x' -Value @{ environment = '{owner}' } | Should -Be 'repos/contoso/x/environments/%7Bowner%7D/secrets'
            }
        }

        It 'gives <Status> for HTTP <Code> <Case>' -ForEach @(
            @{ Code = 401; Case = ''; Header = @{}; Status = 'sign-in-required'; Text = '*gh auth login*' }
            @{ Code = 403; Case = 'without rights'; Header = @{ 'X-Ratelimit-Remaining' = '4000' }; Status = 'access-denied'; Text = "*isn't allowed*" }
            @{ Code = 403; Case = 'with single sign-on'; Header = @{ 'X-Github-Sso' = 'required; url=https://github.com/x' }; Status = 'access-denied'; Text = '*single sign-on*' }
            @{ Code = 403; Case = 'at the limit'; Header = @{ 'X-Ratelimit-Remaining' = '0'; 'X-Ratelimit-Reset' = '1768471200' }; Status = 'failed'; Text = '*limit*10:00 UTC*' }
            @{ Code = 429; Case = ''; Header = @{}; Status = 'failed'; Text = '*limit*' }
            @{ Code = 404; Case = ''; Header = @{}; Status = 'not-found'; Text = "*or this GitHub account can't read it*" }
        ) {
            Set-Answer $repo @{ message = 'Some text' } -Code $Code -Header $Header
            $result = Get-Report Runs
            $result.Status | Should -Be $Status
            $result.Note | Should -BeLike $Text
            $result.Rows.Count | Should -Be 0
            @($global:AlGoTest.Requests | Where-Object { $_ -eq $repo }).Count | Should -Be 1
        }

        It 'tries a server error once more, and a timeout never' {
            Set-Answer $repo @{ message = 'x' } -Code 502
            (Get-Report Runs).Status | Should -Be 'failed'
            @($global:AlGoTest.Requests | Where-Object { $_ -eq $repo }).Count | Should -Be 2
            $global:AlGoTest.Requests.Clear()
            $global:AlGoTest.Next = [pscustomobject]@{ ExitCode = -1; Output = ''; ErrorText = ''; TimedOut = $true; IsCut = $false }
            $result = Get-Report Runs
            $result.Status, $global:AlGoTest.Requests.Count | Should -Be @('failed', 1)
        }

        It 'tells no sign-in, no connection and a strange answer apart' {
            $global:AlGoTest.Next = [pscustomobject]@{ ExitCode = 4; Output = ''; ErrorText = 'To get started with GitHub CLI, please run:  gh auth login'; TimedOut = $false; IsCut = $false }
            $result = Get-Report Runs
            $result.Status | Should -Be 'sign-in-required'
            $global:AlGoTest.Requests.Count | Should -Be 1
            $global:AlGoTest.Next = [pscustomobject]@{ ExitCode = 1; Output = ''; ErrorText = 'error connecting to api.github.com'; TimedOut = $false; IsCut = $false }
            $result = Get-Report Runs
            $result.Status | Should -Be 'failed'
            $result.Note | Should -BeLike 'No connection to GitHub*'
            $global:AlGoTest.Next = [pscustomobject]@{ ExitCode = 0; Output = '{}'; ErrorText = ''; TimedOut = $false; IsCut = $false }
            (Get-Report Runs).Note | Should -BeLike '*unexpected answer*'
        }

        It 'asks again for a log with colors, because newer versions of gh refuse to show it' {
            Mock -ModuleName AlGo Invoke-GhProcess {
                $global:AlGoTest.Arguments.Add($ArgumentList)
                $isAllowed = $ArgumentList -contains '--allow-escape-sequences'
                [pscustomobject]@{ ExitCode = $isAllowed ? 0 : 1; TimedOut = $false; IsCut = $false
                    Output = "HTTP/2.0 200 OK`r`n`r`n$($isAllowed ? 'App a.app successfully published' : '')"
                    ErrorText = $isAllowed ? '' : 'the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway' }
            }
            $read = InModuleScope AlGo { Invoke-GitHubRead -Read JobLog -Repository 'contoso/bc-sales' -Value @{ job = '5' } -AsText }
            $read.Data | Should -Be 'App a.app successfully published'
            $global:AlGoTest.Arguments.Count | Should -Be 2
            $global:AlGoTest.Arguments[0] | Should -Not -Contain '--allow-escape-sequences'
            $global:AlGoTest.Arguments[1][-1] | Should -Be 'repos/contoso/bc-sales/actions/jobs/5/logs'
        }

        It 'never takes HTTP 200 without the log for a log that says nothing (exit code <Code>)' -ForEach @(@{ Code = 0 }, @{ Code = 1 }) {
            $global:AlGoTest.Next = [pscustomobject]@{ ExitCode = $Code; Output = "HTTP/2.0 200 OK`r`n`r`n"; ErrorText = 'other problem'; TimedOut = $false; IsCut = $false }
            { InModuleScope AlGo { Invoke-GitHubRead -Read JobLog -Repository 'contoso/bc-sales' -Value @{ job = '5' } -AsText } } | Should -Throw "*didn't show the answer*"
        }

        It 'never shows an answer in another form as an empty list: <Body>' -ForEach @(@{ Body = '{}' }, @{ Body = '{"workflow_runs":null}' }, @{ Body = '<html>' }, @{ Body = '' }) {
            Set-Answer "$repo/actions/runs?page=1&per_page=10" $Body
            $result = Get-Report Runs
            $result.Status | Should -Be 'failed'
            $result.Rows.Count | Should -Be 0
        }

        It 'goes on when the token has no user' {
            Set-Answer 'user' @{ message = 'Resource not accessible by integration' } -Code 403
            Set-Answer "$repo/actions/runs?page=1&per_page=10" @{ workflow_runs = @() }
            $result = Get-Report Runs
            $result.Status, $result.ReadAs | Should -Be @('ok', 'not read')
        }
    }

    Context 'The repository and the project' {
        It 'reads owner/name from <Url>' -ForEach @(
            @{ Url = 'https://github.com/contoso/bc-sales.git' }, @{ Url = 'https://github.com/contoso/bc-sales' }, @{ Url = 'https://alex:secret-1{at}github.com/contoso/bc-sales.git/' }
            @{ Url = 'git{at}github.com:contoso/bc-sales.git' }, @{ Url = 'ssh://git{at}github.com/contoso/bc-sales.git' }, @{ Url = 'ssh://git{at}ssh.github.com:443/contoso/bc-sales.git' }
        ) {
            # {at} is @: the leak check would take these addresses for email addresses.
            InModuleScope AlGo -Parameters @{ Url = $Url.Replace('{at}', '@') } { ConvertFrom-GitRemote -Url $Url | Should -BeExactly 'contoso/bc-sales' }
        }

        It 'refuses <Url>, and never shows a password in it' -ForEach @(
            @{ Url = 'https://dev.azure.com/contoso/x/_git/y' }, @{ Url = 'https://alex:secret-1@git.contoso.com/a/b.git' }, @{ Url = 'https://github.com.contoso.com/a/b' }
            @{ Url = 'https://alex:secret-1{at}github.com{at}evil.example/a/b' }, @{ Url = 'C:\repo' }, @{ Url = 'https://github.com/a' }
            @{ Url = 'https://secret-1:x-oauth-basic{at}git.contoso.com/repo' }, @{ Url = 'https://github.com:secret-1{at}evil.example/a' }
        ) {
            Mock -ModuleName AlGo Get-GitRemoteUrl { $global:AlGoTest.Url }
            $global:AlGoTest.Url = $Url.Replace('{at}', '@')
            $result = Get-AlGoReport -ProjectFolder $global:AlGoTest.Folder -Show Runs
            $result.Status | Should -Be 'not-configured'
            $result.Note | Should -Not -Match 'secret-1'
            $global:AlGoTest.Requests.Count | Should -Be 0
        }

        It 'asks for the repository when the folder has no remote' {
            Mock -ModuleName AlGo Get-GitRemoteUrl { '' }
            $result = Get-AlGoReport -ProjectFolder $global:AlGoTest.Folder -Show Runs
            $result.Status | Should -Be 'not-configured'
            $result.Note | Should -BeLike '*-Repository owner/name*'
        }

        It 'never applies the country rule of the customer tenant to GitHub, and stops at a broken configuration' {
            # The rule of the tenant is only for resources in that tenant (docs\design.md). GitHub isn't one of them.
            Copy-Item -LiteralPath $templatePath -Destination $global:AlGoTest.Folder
            Set-Answer "$repo/actions/runs?page=1&per_page=10" @{ workflow_runs = @() }
            Mock -ModuleName D365Skills Get-PublicCountry { 'CA' }
            $result = Get-Report Runs
            $result.Status, $result.Project | Should -Be @('ok', 'Contoso')
            Should -Invoke -ModuleName D365Skills Get-PublicCountry -Times 0 -Exactly
            $global:AlGoTest.Requests.Clear()
            '{' | Set-Content -LiteralPath (Join-Path $global:AlGoTest.Folder 'd365-project.json')
            (Get-Report Runs).Status | Should -Be 'config-error'
            $global:AlGoTest.Requests.Count | Should -Be 0
        }
    }

    Context 'Runs' {
        It 'shows who started a run, and doesn''t call a green deployment workflow "deployed"' {
            $runs = @((New-Run 101), (New-Run 102 'NextMajor.yaml' 'failure' ' Test Next Major'), (New-Run 103 'CICD.yaml' '' ' CI/CD' 'waiting'))
            Set-Answer "$repo/actions/runs?page=1&per_page=3" @{ workflow_runs = $runs } -Header @{ Link = '<https://api.github.com/x?page=2>; rel="next"' }
            $result = Get-Report Runs @{ Top = 3 }
            $result.Rows.Count | Should -Be 3
            $result.Rows[0].StartedBy, $result.Rows[0].Workflow, $result.Rows[0].Started | Should -Be @('alex-contoso', 'CI/CD', '2026-01-15T10:00:00Z')
            $result.Rows[0].Deployed | Should -BeLike 'not checked*'
            $result.Rows[1].Deployed | Should -BeNullOrEmpty
            $result.Rows[2].Result | Should -Be 'not finished (waiting)'
            $result.Note | Should -BeLike 'Only the newest 3 runs*'
        }

        It 'filters by branch and result on GitHub' {
            Set-Answer "$repo/actions/runs?branch=release%2F1.0&page=1&per_page=10&status=failure" @{ workflow_runs = @() }
            (Get-Report Runs @{ Branch = 'release/1.0'; Failed = $true }).Status | Should -Be 'ok'
        }
    }

    Context 'One run' {
        BeforeEach { Set-Answer "$repo/actions/runs/101" (New-Run 101 'CICD.yaml' 'failure') }

        It 'shows the failed job, its step, and the real errors with secrets hidden' {
            Set-JobList 101 @((New-Job 1 'Initialization'), (New-Job 2 'Build Main (Default)' 'failure' @(@{ name = 'Checkout'; conclusion = 'success' }, @{ name = 'Run pipeline'; conclusion = 'failure' })), (New-Job 3 'Deploy to ${{ matrix.environment }}' 'skipped'))
            Set-Log 2 'Run pipeline', 'no error so far', "`e[31mD:\a\bc-sales\App\src\OrderCheck.al(12,5): error AL0118: The name 'Custmer' does not exist`e[0m",
            "##[error]AL0118 The name 'Custmer' does not exist", '##[warning]AA0137 The variable is not used', '##[error]Upload failed: https://contoso.blob.core.windows.net/x?sv=1&sig=abc123 password=Hunter2',
            '##[error]Process completed with exit code 1.'
            $result = Get-Report Run @{ RunId = '101' }
            $result.Status | Should -Be 'ok'
            $job = $result.Rows | Where-Object Kind -EQ 'Job'
            $job.Job, $job.FailedStep, $job.Errors | Should -Be @('Build Main (Default)', 'Run pipeline', '2')
            $errors = @($result.Rows | Where-Object Kind -EQ 'Error')
            $errors.Count | Should -Be 2
            $errors[0].Code, $errors[0].Type, $errors[0].File, $errors[0].Line | Should -Be @('AL0118', 'AL compiler', 'OrderCheck.al', '12')
            $errors[1].Message | Should -Match 'Upload failed'
            ($result.Rows | ConvertTo-Json -Depth 5) | Should -Not -Match 'abc123|Hunter2'
            ($result.Rows | Where-Object Kind -EQ 'Deployment').Evidence | Should -BeLike "*ended with 'failure'*"
        }

        It 'shows the analyzer warnings when a warning made the build fail' {
            Set-JobList 101 @(, (New-Job 2 'Build' 'failure'))
            Set-Log 2 '##[warning]Node.js 20 is old', 'App\a.al(3,1): warning AA0137: The variable is not used', '##[error]Process completed with exit code 1.'
            Set-Answer "$repo/check-runs/2/annotations?page=1&per_page=100" @()
            $rows = @((Get-Report Run @{ RunId = '101' }).Rows | Where-Object Kind -In 'Error', 'Warning')
            $rows[0].Kind, $rows[0].Code, $rows[0].Type | Should -Be @('Warning', 'AA0137', 'code analyzer')
            $rows[1].Message | Should -BeLike 'Process completed*'
        }

        It 'reads the notes of GitHub for a job that never got a runner' {
            Set-JobList 101 @(, (New-Job 2 'Build' 'failure' @() 'completed' ''))
            Set-Answer "$repo/check-runs/2/annotations?page=1&per_page=100" @(@{ annotation_level = 'failure'; path = '.github'; start_line = 1; message = 'No runner with the requested labels was found.' }, @{ annotation_level = 'notice'; path = ''; message = 'x' })
            $result = Get-Report Run @{ RunId = '101' }
            $result.Status | Should -Be 'ok'
            ($result.Rows | Where-Object Kind -EQ 'Job').Runner | Should -Be 'no runner'
            $found = @($result.Rows | Where-Object Kind -EQ 'Error')
            $found.Count, $found[0].Type, $found[0].File, $found[0].Source | Should -Be @(1, 'runner', '', 'annotation')
        }

        It 'says that a log was not read, never "0 errors"' {
            Set-JobList 101 @(, (New-Job 2 'Build' 'failure'))
            Set-Answer "$repo/actions/jobs/2/logs" @{ message = 'Gone' } -Code 410
            Set-Answer "$repo/check-runs/2/annotations?page=1&per_page=100" @()
            $result = Get-Report Run @{ RunId = '101' }
            $result.Status | Should -Be 'incomplete'
            ($result.Rows | Where-Object Kind -EQ 'Job').Errors | Should -Be 'not read'
            $result.Note | Should -BeLike "*log of 'Build' was not read*doesn't keep*"
        }

        It 'shows only the first errors, and says how many there are' {
            Set-JobList 101 @(, (New-Job 2 'Build' 'failure'))
            Set-Log 2 (1..30 | ForEach-Object { "App\a.al($_,1): error AL0$(100 + $_): Problem $_" })
            $result = Get-Report Run @{ RunId = '101'; Top = 4 }
            @($result.Rows | Where-Object Kind -EQ 'Error').Count | Should -Be 4
            ($result.Rows | Where-Object Kind -EQ 'Job').Errors | Should -Be '30, the first 4 are shown'
        }

        It 'names the kind of <Text>' -ForEach @(
            @{ Text = '##[error]No Authentication Context found for environment (QA).'; Type = 'missing secret' }
            @{ Text = '##[error]Authentication failed. AADSTS700082: The refresh token has expired'; Type = 'sign-in to Business Central or Azure' }
            @{ Text = '##[error]Object reference not set'; Type = '' }
            @{ Text = '##[error]AS0011 An affix is required'; Type = 'code analyzer' }
        ) {
            InModuleScope AlGo -Parameters @{ Text = $Text; Type = $Type } { (Get-LogProblem -Text $Text)[0].Type | Should -Be $Type }
        }

        It 'refuses a run ID that isn''t a number' {
            (Get-Report Run @{ RunId = '101/logs' }).Status | Should -Be 'config-error'
        }
    }

    Context 'Deployments' {
        BeforeEach {
            Set-RunList 'CICD.yaml'
            Set-RunList 'PublishToEnvironment.yaml'
            Set-Answer "$repo/releases?page=1&per_page=5" @()
        }

        It 'shows the version that a job published, and the releases' {
            Set-RunList 'CICD.yaml' @(, (New-Run 101))
            Set-JobList 101 @(, (New-Job 5 'Deploy to QA'))
            Set-Log 5 $deployed
            Set-Answer "$repo/releases?page=1&per_page=5" @(, @{ tag_name = '1.4.0'; name = 'v1.4'; draft = $false; prerelease = $true; published_at = '2026-01-10T08:00:00Z'; assets = @(@{ name = 'bc-sales-main-Apps-1.4.0.0.zip' }); author = @{ login = 'alex-contoso' } })
            $result = Get-Report Deployments @{ Top = 5 }
            $result.Status | Should -Be 'ok'
            $row = $result.Rows | Where-Object Kind -EQ 'Deployment'
            $row.Environment, $row.Outcome, $row.Apps, $row.RunId | Should -Be @('QA', 'published', 'Contoso_Contoso Sales_1.4.27.0.app (published)', '101')
            $release = $result.Rows | Where-Object Kind -EQ 'Release'
            $release.Tag, $release.Type, $release.Files | Should -Be @('1.4.0', 'prerelease', 'bc-sales-main-Apps-1.4.0.0.zip')
            $result.Note | Should -BeLike '*Get-BcDiagnostic.ps1 -Show Apps*'
        }

        It 'catches a green run that found no authentication secret' {
            Set-RunList 'CICD.yaml' @(, (New-Run 101))
            Set-JobList 101 @((New-Job 4 'Build'), (New-Job 5 'Deploy to QA'))
            Set-Log 5 'Read secrets', $noSecret
            $result = Get-Report Deployments @{ Top = 5 }
            $row = $result.Rows | Where-Object Kind -EQ 'Deployment'
            $row.Outcome | Should -Be 'green, but nothing was deployed'
            $row.Evidence | Should -BeLike 'No Authentication Context found*QA_AUTHCONTEXT*'
            $result.Note | Should -BeLike '*Green, but nothing was deployed: QA.*'
            Set-Answer "$repo/actions/runs/101" (New-Run 101)
            (Get-Report Run @{ RunId = '101' }).Note | Should -BeLike '*Green, but nothing was deployed to QA.*'
        }

        It 'catches a green run that <Case>' -ForEach @(
            @{ Case = 'skipped a production environment'; Name = 'Deploy to Production'; Conclusion = 'success'; Line = '##[warning]Ignoring environment Production, which is a production environment'; Outcome = 'green, but nothing was deployed' }
            @{ Case = 'had no environment for the branch'; Name = 'Deploy to ${{ matrix.environment }}'; Conclusion = 'skipped'; Line = ''; Outcome = 'green, but nothing was deployed' }
        ) {
            Set-RunList 'PublishToEnvironment.yaml' @(, (New-Run 102 'PublishToEnvironment.yaml' 'success' ' Publish To Environment'))
            Set-JobList 102 @(, (New-Job 6 $Name $Conclusion))
            Set-Log 6 $Line
            ((Get-Report Deployments @{ Top = 5 }).Rows | Where-Object Kind -EQ 'Deployment').Outcome | Should -Be $Outcome
        }

        It 'never guesses: <Case> is "<Outcome>"' -ForEach @(
            @{ Case = 'a log with other texts'; Lines = @('Installing with the new method'); Outcome = 'not known' }
            @{ Case = 'publishing without an app'; Lines = @('Apps to deploy', 'Publishing Per Tenant Extensions'); Outcome = 'not known' }
            @{ Case = 'an app without a result'; Lines = @('Apps to deploy', '- a_b_1.0.0.0.app', 'Publishing Per Tenant Extensions', 'a_b_1.0.0.0.app - publishing and installing', 'InProgress'); Outcome = 'not known' }
            @{ Case = 'the development endpoint without a word about the app'; Lines = @('Apps to deploy', '- a_b_1.0.0.0.app', 'Publishing apps using development endpoint', 'InstalledApps:'); Outcome = 'not known' }
            @{ Case = 'an installed dependency'; Lines = @('Apps to deploy', '- a_b_1.0.0.0.app', 'Successfully installed Other v1.0.0.0', 'Publishing Per Tenant Extensions'); Outcome = 'not known' }
            @{ Case = 'a custom script'; Lines = @('Apps to deploy', '- a_b_1.0.0.0.app', 'Executing custom deployment script D:\x.ps1'); Outcome = 'not known' }
        ) {
            Set-RunList 'CICD.yaml' @(, (New-Run 101))
            Set-JobList 101 @(, (New-Job 5 'Deploy to QA'))
            Set-Log 5 $Lines
            ((Get-Report Deployments @{ Top = 5 }).Rows | Where-Object Kind -EQ 'Deployment').Outcome | Should -Be $Outcome
        }

        It 'reads what the log says about each app: <Case>' -ForEach @(
            @{ Case = 'development endpoint'; Lines = @('Publishing apps using development endpoint', 'Publishing a_b_1.0.0.0.app to https://x', 'App a_b_1.0.0.0.app successfully published'); Outcome = 'published'; Apps = 'a_b_1.0.0.0.app (published); a_c_2.0.0.0.app (no result)' }
            @{ Case = 'Automation API'; Lines = @('Publishing Per Tenant Extensions', 'a_b_1.0.0.0.app - already installed', 'a_c_2.0.0.0.app - ', 'upgrading', 'InProgress', 'Completed'); Outcome = 'published'; Apps = 'a_b_1.0.0.0.app (already installed); a_c_2.0.0.0.app (published)' }
            @{ Case = 'nothing new'; Lines = @('Publishing Per Tenant Extensions', 'a_b_1.0.0.0.app - already installed', 'a_c_2.0.0.0.app - already installed'); Outcome = 'already installed'; Apps = 'a_b_1.0.0.0.app (already installed); a_c_2.0.0.0.app (already installed)' }
            @{ Case = 'Admin Center API'; Lines = @('Publishing Per Tenant Extensions', 'Skipping b v1.0.0.0: version 1.1.0.0 is already installed.', 'Publishing and installing c v2.0.0.0', 'Successfully installed c v2.0.0.0'); Outcome = 'published'; Apps = 'b v1.0.0.0 (already installed); c v2.0.0.0 (published)' }
        ) {
            Set-RunList 'CICD.yaml' @(, (New-Run 101))
            Set-JobList 101 @(, (New-Job 5 'Deploy to QA'))
            Set-Log 5 (@('Apps to deploy', '- a_b_1.0.0.0.app', '- a_c_2.0.0.0.app', 'Dependencies to install', '- None') + $Lines)
            $row = (Get-Report Deployments @{ Top = 5 }).Rows | Where-Object Kind -EQ 'Deployment'
            $row.Outcome, $row.Apps | Should -Be @($Outcome, $Apps)
            (Get-Report Deployments @{ Top = 5 }).Note | Should -Not -Match 'Green, but'
        }

        It 'says "not read" for a green job without a log' {
            Set-RunList 'CICD.yaml' @(, (New-Run 101))
            Set-JobList 101 @(, (New-Job 5 'Deploy to QA'))
            $result = Get-Report Deployments @{ Top = 5 }
            $result.Status | Should -Be 'incomplete'
            ($result.Rows | Where-Object Kind -EQ 'Deployment').Outcome | Should -Be 'not read'
        }

        It 'shows a waiting job and a failed job as such, and only the environment that was asked for' {
            Set-RunList 'CICD.yaml' @(, (New-Run 101 'CICD.yaml' '' ' CI/CD' 'waiting'))
            Set-JobList 101 @((New-Job 5 'Deploy to QA' '' @() 'waiting'), (New-Job 6 'Deploy to Production (Production)' 'failure'))
            Set-Log 6 $deployed
            $result = Get-Report Deployments @{ Top = 5 }
            ($result.Rows | Where-Object Environment -EQ 'QA').Outcome | Should -Be 'not finished'
            ($result.Rows | Where-Object Environment -Like 'Production*').Outcome | Should -Be 'failed'
            @((Get-Report Deployments @{ Top = 5; Environment = 'production' }).Rows).Environment | Should -Be 'Production (Production)'
        }

        It 'is incomplete when one part can''t be read, and failed when none can' {
            Set-Answer "$repo/actions/workflows/PublishToEnvironment.yaml/runs?page=1&per_page=5" @{ message = 'Not Found' } -Code 404
            $result = Get-Report Deployments @{ Top = 5 }
            $result.Status | Should -Be 'incomplete'
            $result.Note | Should -BeLike '*runs of PublishToEnvironment.yaml were not read*'
            foreach ($address in "$repo/actions/workflows/CICD.yaml/runs?page=1&per_page=5", "$repo/releases?page=1&per_page=5") { Set-Answer $address @{ message = 'x' } -Code 403 }
            (Get-Report Deployments @{ Top = 5 }).Status | Should -Be 'failed'
        }
    }

    Context 'Settings' {
        It 'shows the version, type, countries, environments and schedules' {
            Set-Tree '.github/AL-Go-Settings.json', '.AL-Go/settings.json', '.github/workflows/CICD.yaml', '.github/workflows/NextMajor.yaml', '.github/Test Next Major.settings.json'
            Set-File '.github/workflows/NextMajor.yaml' "name: ' Test Next Major'`non:`n  schedule:`n    - cron: '0 5 * * 2'`njobs:`n  a:`n    uses: microsoft/AL-Go-Actions/ReadSettings@v10.0`n"
            Set-File '.github/Test Next Major.settings.json' @{ workflowSchedule = @{ cron = '0 5 * * 2' } }
            $result = Get-Report Settings
            $result.Status | Should -Be 'ok'
            $result.Note | Should -BeLike "*ALGoEnvironmentSettings*isn't read*"
            $row = $result.Rows | Where-Object Kind -EQ 'Settings'
            $row.AlGoVersion, $row.NewestVersion, $row.UpToDate, $row.Type, $row.Countries, $row.TemplateIs | Should -Be @('v10.0', 'v10.1', 'no', 'PTE', 'us, ca', "Microsoft's")
            $environment = $result.Rows | Where-Object Kind -EQ 'Environment'
            $environment.Name, $environment.BcEnvironment, $environment.Branches, $environment.DefinedIn, $environment.GitHubBranches | Should -Be @('QA', 'Contoso-QA', 'main', 'GitHub and settings', 'all')
            $environment.ContinuousDeployment | Should -BeLike 'not set*'
            $schedule = $result.Rows | Where-Object Kind -EQ 'Schedule'
            $schedule.Workflow, $schedule.InWorkflow, $schedule.InSettings, $schedule.Branch | Should -Be @('Test Next Major', '0 5 * * 2', '0 5 * * 2', 'main')
            @($result.Rows | Where-Object Kind -EQ 'Finding').Count | Should -Be 1   # only the old version
        }

        It 'finds settings that don''t fit together' {
            Set-Answer $repo @{ default_branch = 'main' }
            Set-Tree '.github/AL-Go-Settings.json', '.github/workflows/CICD.yaml', '.github/workflows/Current.yaml', '.github/Test Current.settings.json'
            Set-File '.github/AL-Go-Settings.json' @{
                type = 'AppSource App'; templateUrl = 'https://github.com/microsoft/AL-Go-PTE@main'; environments = @('QA'); CICDPushBranches = @('main'); 'runs-on' = 'ubuntu-latest'; shell = 'powershell'
                DeployToQA = @{ Branches = @('develop'); ContinuousDeployment = $true }; DeployToUAT = @{ Branches = @('main') }; unusedALGoSystemFiles = @('x'); ConditionalSettings = @()
            }
            Set-File '.github/workflows/Current.yaml' "name: ' Test Current'`njobs:`n  a:`n    uses: microsoft/AL-Go-Actions/ReadSettings@v9.2`n"
            Set-File '.github/Test Current.settings.json' @{ workflowSchedule = @{ cron = '0 1 * * 1' } }
            Set-EnvironmentList @(@{ name = 'QA'; protection_rules = @(@{ type = 'required_reviewers' }); deployment_branch_policy = @{ protected_branches = $false; custom_branch_policies = $true } })
            Set-Answer "$repo/environments/QA/deployment-branch-policies?page=1&per_page=100" @{ branch_policies = @(@{ name = 'main' }) }
            $result = Get-Report Settings
            $texts = @($result.Rows | Where-Object Kind -EQ 'Finding' | ForEach-Object Finding)
            foreach ($expected in '*different AL-Go versions: v10.0, v9.2*', '*template for the other type*', "*DeployToUAT*no environment 'UAT'*", 'CICDPushBranches is*release/*', "*QA*no branch is in both*",
                "*QA*[[]develop]*doesn't start by itself*", "The schedule of 'Test Current'*'none' in the workflow file*", "*'powershell'*Linux*", 'unusedALGoSystemFiles is an old setting*', "*ConditionalSettings*doesn't evaluate*") {
                @($texts | Where-Object { $_ -like $expected }).Count | Should -Be 1 -Because $expected
            }
            ($result.Rows | Where-Object Kind -EQ 'Environment').Approval | Should -Be 'needed'
        }

        It 'warns when only main may deploy, but the default branch has another name' {
            Set-Answer $repo @{ default_branch = 'develop' }
            foreach ($key in @($global:AlGoTest.Answers.Keys)) { if ($key -match 'ref=main|trees/main') { $global:AlGoTest.Answers[($key -replace 'ref=main', 'ref=develop' -replace 'trees/main', 'trees/develop')] = $global:AlGoTest.Answers[$key] } }
            $global:AlGoTest.Answers["$repo/contents/.github/AL-Go-Settings.json?ref=develop"] = "HTTP/2.0 200 OK`n`r`n{`"environments`":[`"QA`"]}"
            $result = Get-Report Settings
            @($result.Rows | Where-Object { $_.Kind -eq 'Finding' -and $_.Finding -like "*allows only 'main', but the default branch is 'develop'*" }).Count | Should -Be 1
        }

        It 'merges the sources in the order of AL-Go' {
            InModuleScope AlGo {
                $merged = Merge-AlGoSetting -Settings @(@{ environments = @('A'); country = 'us'; DeployToA = @{ Branches = @('main'); Scope = 'PTE' } }, @{ Environments = @('B'); country = 'ca'; DeployToA = @{ Scope = 'Dev' } })
                $merged['environments'] | Should -Be @('A', 'B')
                $merged['country'], $merged['DeployToA']['Scope'], $merged['DeployToA']['Branches'] | Should -Be @('ca', 'Dev', 'main')
                (Merge-AlGoSetting -Settings @(@{ environments = @('A') }, @{ environments = @('B'); overwriteSettings = @('environments') }))['environments'] | Should -Be 'B'
            }
        }

        It 'reads lists with several environments, branches, countries and projects' {
            Set-Tree '.github/AL-Go-Settings.json', 'Sales/.AL-Go/settings.json', 'Stock/.AL-Go/settings.json', '.github/workflows/CICD.yaml'
            Set-File '.github/AL-Go-Settings.json' @{ environments = @('QA', 'UAT', 'github-pages'); excludeEnvironments = @('Old', 'Older'); DeployToUAT = @{ Branches = @('main', 'release/*') } }
            Set-File 'Sales/.AL-Go/settings.json' @{ country = 'dk'; additionalCountries = @('se', 'no') }
            Set-File 'Stock/.AL-Go/settings.json' @{ country = 'de' }
            Set-EnvironmentList @(@{ name = 'QA' }, @{ name = 'Old' }, @{ name = 'Production (PROD)' }, @{ name = 'copilot' })
            $result = Get-Report Settings
            $row = $result.Rows | Where-Object Kind -EQ 'Settings'
            $row.Countries, $row.Projects | Should -Be @('dk, se, no, de', 'Sales, Stock')
            $environments = @($result.Rows | Where-Object Kind -EQ 'Environment')
            $environments.Name | Should -Be @('Production (PROD)', 'QA', 'UAT')
            $environments[0].ContinuousDeployment | Should -BeLike 'not set: off*'
            $environments[1].Branches | Should -Be "not set: only 'main'"
            $environments[2].Branches, $environments[2].GitHubBranches | Should -Be @('main, release/*', 'no environment in GitHub')
        }

        It 'uses the AL-Go settings in variables, and never shows other variables' {
            Set-Answer "$repo/actions/variables?page=1&per_page=30" @{ variables = @(@{ name = 'OTHER'; value = 'do-not-show' }, @{ name = 'ALGOREPOSETTINGS'; value = '{"type":"AppSource App"}' }) }
            $result = Get-Report Settings
            ($result.Rows | Where-Object Kind -EQ 'Settings').Type | Should -Be 'AppSource App'
            ($result | ConvertTo-Json -Depth 6) | Should -Not -Match 'do-not-show'
        }

        It 'names every part that it could not read' {
            Set-Answer "$repo/actions/variables?page=1&per_page=30" @{ message = 'x' } -Code 403
            Set-Answer "$repo/environments?page=1&per_page=100" @{ message = 'x' } -Code 403
            Set-File '.AL-Go/settings.json' '{ broken'
            Set-Answer 'repos/microsoft/AL-Go/releases/latest' @{ message = 'x' } -Code 404
            $result = Get-Report Settings
            $result.Status | Should -Be 'incomplete'
            foreach ($part in 'ALGoRepoSettings', 'the environments of GitHub', '.AL-Go/settings.json (not valid JSON)', 'the newest AL-Go version') { $result.Note.Contains($part) | Should -BeTrue -Because $part }
            $row = $result.Rows | Where-Object Kind -EQ 'Settings'
            $row.NewestVersion, $row.UpToDate | Should -Be @('not read', 'not known')
            ($result.Rows | Where-Object Kind -EQ 'Environment').GitHubBranches | Should -Be 'not read'
        }

        It 'never compares a custom version, and never reads a custom template' {
            Set-File '.github/workflows/CICD.yaml' ($workflowText -replace 'microsoft/AL-Go-Actions/(\w+)@v10.0', 'fabrikam/AL-Go/Actions/$1@main')
            Set-File '.github/AL-Go-Settings.json' @{ templateUrl = 'https://github.com/fabrikam/template@main' }
            $row = (Get-Report Settings).Rows | Where-Object Kind -EQ 'Settings'
            $row.AlGoVersion, $row.UpToDate | Should -Be @('fabrikam@main', 'not known')
            $row.TemplateIs | Should -BeLike 'a custom template*'
            @($global:AlGoTest.Requests | Where-Object { $_ -match 'fabrikam' }).Count | Should -Be 0
        }

        It 'says when a repository has no AL-Go, but not when that isn''t known' {
            Set-Tree 'README.md', '.github/workflows/build.yaml'
            Set-File '.github/workflows/build.yaml' "name: build`n"
            (Get-Report Settings).Status | Should -Be 'not-found'
            Set-Answer "$repo/contents/.github/workflows/build.yaml?ref=main" @{ message = 'x' } -Code 403
            (Get-Report Settings).Status | Should -Be 'failed'
        }
    }

    Context 'Secrets' {
        BeforeAll {
            function Get-EnvironmentRow { param($Result) $Result.Rows | Where-Object { $_.For -like 'deployment to*' } }
        }

        It 'finds the secret of an environment: <Case>' -ForEach @(
            @{ Case = 'in the repository'; Repository = @('QA_AUTHCONTEXT'); InEnvironment = @(); State = 'found' }
            @{ Case = 'the general name in the environment'; Repository = @(); InEnvironment = @('AUTHCONTEXT'); State = 'found' }
            @{ Case = 'only the general one of the repository'; Repository = @('AUTHCONTEXT'); InEnvironment = @(); State = 'only the general one' }
        ) {
            Set-SecretList -Repository $Repository -Environment @{ QA = $InEnvironment }
            $result = Get-Report Secrets
            $result.Status | Should -Be 'ok'
            (Get-EnvironmentRow $result).State | Should -Be $State
        }

        It 'catches a secret with the Business Central name instead of the GitHub name, and says that CI/CD stays green' {
            Set-SecretList -Repository 'CONTOSO_QA_AUTHCONTEXT', 'OTHER'
            $result = Get-Report Secrets
            $row = Get-EnvironmentRow $result
            $row.State, $row.Similar | Should -Be @('named differently', 'CONTOSO_QA_AUTHCONTEXT in the repository')
            $row.Expected | Should -BeLike 'QA_AUTHCONTEXT*'
            $row.Effect | Should -BeLike 'CI/CD ends green, but nothing is deployed*'
            $result.Note | Should -BeLike '*would be green without deploying: deployment to QA*'
        }

        It 'says what a missing secret does with continuous deployment <Value>' -ForEach @(@{ Value = $true; Text = 'CI/CD fails*' }, @{ Value = $false; Text = "CI/CD doesn't deploy here*" }) {
            Set-File '.github/AL-Go-Settings.json' @{ environments = @('QA'); DeployToQA = @{ ContinuousDeployment = $Value } }
            $row = Get-EnvironmentRow (Get-Report Secrets)
            $row.State | Should -Be 'missing'
            $row.Effect | Should -BeLike $Text
        }

        It 'never says "missing" when a list was not read, or when there is a Key Vault' {
            Set-Answer "$repo/actions/organization-secrets?page=1&per_page=100" @{ message = 'x' } -Code 403
            $result = Get-Report Secrets
            $result.Status | Should -Be 'incomplete'
            $result.Note | Should -BeLike '*secrets of the organization*'
            @($result.Rows | Where-Object State -In 'missing', 'named differently', 'not set (optional)').Count | Should -Be 0
            (Get-EnvironmentRow $result).State | Should -Be 'not read'
            Set-SecretList -Repository 'AZURE_CREDENTIALS'
            (Get-EnvironmentRow (Get-Report Secrets)).State | Should -Be 'not in GitHub'
        }

        It 'reads all pages of a list' {
            Set-Answer "$repo/actions/secrets?page=1&per_page=100" @{ secrets = @(@{ name = 'A' }) } -Header @{ Link = '<https://api.github.com/x?page=2>; rel="next", <https://api.github.com/x?page=2>; rel="last"' }
            Set-Answer "$repo/actions/secrets?page=2&per_page=100" @{ secrets = @(@{ name = 'QA_AUTHCONTEXT' }) }
            (Get-EnvironmentRow (Get-Report Secrets)).State | Should -Be 'found'
        }

        It 'knows that an environment name with "-" can''t be in the name of a secret' {
            Set-File '.github/AL-Go-Settings.json' @{ environments = @('QA-Test') }
            Set-EnvironmentList
            Set-SecretList -Repository 'QA_TEST_AUTHCONTEXT'
            $row = Get-EnvironmentRow (Get-Report Secrets)
            $row.Expected | Should -BeLike 'AUTHCONTEXT in the environment*'
            $row.State | Should -Be 'named differently'
        }

        It 'never shows a value that somebody put where the name of a secret belongs' {
            $value = ('abcdefghij' * 5) + '23'
            Set-File '.AL-Go/settings.json' @{ trustedNuGetFeeds = @(, @{ url = 'https://x'; authTokenSecret = $value }); keySecretName = 'my value!' }
            $result = Get-Report Secrets
            ($result | ConvertTo-Json -Depth 6) | Should -Not -Match 'abcdefghij|my value'
            $row = @($result.Rows | Where-Object { $_.For -like '*authTokenSecret in .AL-Go/settings.json*' })
            $row.Count, $row[0].Expected | Should -Be @(1, 'NOT A NAME OF A SECRET (NOT SHOWN)')
        }

        It 'finds the names in settings and workflows, and the optional ones of AL-Go' {
            Set-File '.AL-Go/settings.json' @{ codeSignCertificateUrlSecretName = 'MySignUrl'; trustedNuGetFeeds = @(, @{ url = 'https://x'; authTokenSecret = 'FeedToken' }); installApps = @('https://x/a.app?${{InstallKey}}') }
            Set-File '.github/workflows/CICD.yaml' ($workflowText + "`n          mail: `${{ secrets.MAIL_KEY }}`n          token: `${{ secrets.GITHUB_TOKEN }}`n")
            Set-SecretList -Repository 'QA_AUTHCONTEXT', 'FEED_TOKEN', 'MAIL_KEY' -Environment @{ QA = 'INSTALLKEY' }
            $result = Get-Report Secrets
            $byName = @{}; $result.Rows | Where-Object { $_.For -notlike 'deployment to*' } | ForEach-Object { $byName[$_.Expected] = $_ }
            $byName['MYSIGNURL'].State, $byName['FEEDTOKEN'].State, $byName['MAIL_KEY'].State, $byName['INSTALLKEY'].State | Should -Be @('missing', 'named differently', 'found', 'only in an environment')
            $byName['MYSIGNURL'].For | Should -Be 'codeSignCertificateUrlSecretName in .AL-Go/settings.json'
            $byName['FEEDTOKEN'].Similar | Should -Be 'FEED_TOKEN in the repository'
            $optional = @($result.Rows | Where-Object State -EQ 'not set (optional)')
            $optional.Count, $optional[0].Expected | Should -Be @(1, 'CODESIGNCERTIFICATEPASSWORD, GHTOKENWORKFLOW, LICENSEFILEURL')
            $byName.ContainsKey('GITHUB_TOKEN') | Should -BeFalse
            $result.Note | Should -BeLike '2 secrets are missing or named differently*'
        }
    }
}

Describe 'Names' {
    It 'never hides the name <Text>' -ForEach @(
        @{ Text = 'feature/ABC-1234-add-customer-credit-limit-check-sales-order' }, @{ Text = 'FabrikamSolutions_FabrikamWarehouseIntegration_1.4.27.0.app' }
        @{ Text = 'Fabrikam-Warehouse-Integration-BC-main-Apps-1.4.27.0.zip' }, @{ Text = '0123456789abcdef0123456789abcdef' }
    ) {
        InModuleScope AlGo -Parameters @{ Text = $Text } { Get-GitHubText $Text | Should -BeExactly $Text }
    }
    It 'still hides a token in a name' {
        InModuleScope AlGo { Get-GitHubText 'ghp_abcdefghijklmnopqrstuvwxyz0123456789' | Should -Be '(hidden)' }
    }
}

Describe 'Programs' {
    # These run real local programs: PowerShell as a stand-in for gh, and Git on a new folder. Nothing is sent.
    BeforeAll {
        $pwshPath = (Get-Process -Id $PID).Path
        $echo = Join-Path $TestDrive 'echo.ps1'
        'param() $args | ForEach-Object { "[$_]" }; "host=$env:GH_HOST prompt=$env:GH_PROMPT_DISABLED"; [Console]::Error.WriteLine("problem"); exit 3' | Set-Content -LiteralPath $echo
    }

    It 'gives each argument unchanged, and keeps the output and the error apart' {
        InModuleScope AlGo -Parameters @{ Pwsh = $pwshPath; File = $echo } {
            $env:GH_HOST = 'other.example'
            try { $run = Start-CliProcess -FilePath $Pwsh -ArgumentList '-NoProfile', '-File', $File, 'a b', 'x&y=1?$z', '"quoted"' -Environment @{ GH_HOST = $null; GH_PROMPT_DISABLED = '1' } }
            finally { $env:GH_HOST = $null }
            $run.ExitCode, $run.TimedOut, $run.IsCut | Should -Be @(3, $false, $false)
            ($run.Output -split '\r?\n')[0..2] | Should -Be @('[a b]', '[x&y=1?$z]', '["quoted"]')
            $run.Output | Should -Match 'host= prompt=1'
            $run.ErrorText.Trim() | Should -Be 'problem'
        }
    }

    It 'stops a program that is too slow or writes too much' {
        InModuleScope AlGo -Parameters @{ Pwsh = $pwshPath } {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            (Start-CliProcess -FilePath $Pwsh -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 60' -TimeoutSeconds 2).TimedOut | Should -BeTrue
            $run = Start-CliProcess -FilePath $Pwsh -ArgumentList '-NoProfile', '-Command', 'while ($true) { "x" * 1000 }' -MaxLength 100000
            $run.IsCut | Should -BeTrue
            $run.Output.Length | Should -BeLessThan 300000
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 40
        }
    }

    It 'sends the options that keep gh quiet and on github.com' {
        Mock -ModuleName AlGo Get-GhCommandPath { 'gh-test' }
        Mock -ModuleName AlGo Start-CliProcess { [pscustomobject]@{ File = $FilePath; Environment = $Environment } }
        InModuleScope AlGo {
            $call = Invoke-GhProcess -ArgumentList 'api', 'user'
            $call.File, $call.Environment['GH_PROMPT_DISABLED'] | Should -Be @('gh-test', '1')
            foreach ($name in 'GH_HOST', 'GH_REPO', 'GH_DEBUG') { $call.Environment.ContainsKey($name) | Should -BeTrue; $call.Environment[$name] | Should -BeNullOrEmpty }
        }
    }

    It 'says that gh isn''t installed, on <Platform>' -ForEach @(@{ Platform = 'Windows' }, @{ Platform = 'macOS' }) {
        $global:AlGoTest = @{ Platform = $Platform }
        Mock -ModuleName AlGo Get-D365Platform { $global:AlGoTest.Platform }
        # A .cmd file on Windows is never used, because cmd.exe reads its arguments again.
        Mock -ModuleName AlGo Get-Command { if ($global:AlGoTest.Platform -eq 'Windows') { [pscustomobject]@{ Source = 'C:\tools\gh.cmd' } } } -ParameterFilter { $Name -eq 'gh' }
        Mock -ModuleName AlGo Test-Path { $false }
        InModuleScope AlGo { { Get-GhCommandPath } | Should -Throw '*was not found*' }
    }

    It 'finds gh in the Homebrew folder on macOS' {
        Mock -ModuleName AlGo Get-D365Platform { 'macOS' }
        Mock -ModuleName AlGo Get-Command { } -ParameterFilter { $Name -eq 'gh' }
        Mock -ModuleName AlGo Test-Path { "$LiteralPath" -eq '/opt/homebrew/bin/gh' }
        InModuleScope AlGo { Get-GhCommandPath | Should -Be '/opt/homebrew/bin/gh' }
    }

    It 'reads the remote of a clone from Git' -Skip:(-not (Get-Command -Name git -CommandType Application -ErrorAction Ignore)) {
        $folder = Join-Path $TestDrive 'clone'
        $null = & git init --quiet $folder
        InModuleScope AlGo -Parameters @{ Folder = $folder } { Get-GitRemoteUrl -Folder $Folder | Should -Be '' }
        $null = & git -C $folder remote add origin 'https://github.com/contoso/bc-sales.git'
        InModuleScope AlGo -Parameters @{ Folder = $folder } { Get-GitRemoteUrl -Folder $Folder | Should -Be 'https://github.com/contoso/bc-sales.git' }
    }
}

Describe 'Get-AlGoReport.ps1' {
    # The folder has no Git remote, so the script stops before it starts gh. Git must not look in the folders above it.
    BeforeAll {
        $env:GIT_CEILING_DIRECTORIES = [IO.Path]::GetTempPath().TrimEnd('\', '/')
        $scriptPath = Join-Path $scriptsFolder 'Get-AlGoReport.ps1'
        $empty = Join-Path ([IO.Path]::GetTempPath()) "algo-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $empty
    }
    AfterAll { Remove-Item -LiteralPath $empty -Recurse -Force; $env:GIT_CEILING_DIRECTORIES = $null }

    It 'shows a summary with the status for <Name>' -ForEach @(
        @{ Name = '-Show Runs'; Options = @('-Show', 'Runs') }, @{ Name = '-Show Deployments'; Options = @('-Show', 'Deployments', '-Environment', 'QA') }, @{ Name = '-RunId'; Options = @('-RunId', '101') }
    ) {
        $env:NO_COLOR = '1'
        $output = @(& pwsh -NoProfile -NonInteractive -File $scriptPath -ProjectFolder $empty @Options 2>&1) -join "`n"
        $LASTEXITCODE | Should -Be 0 -Because $output
        $output | Should -Match 'Status\s*:\s*not-configured'
        $output | Should -Match 'Rows\s*:\s*not read'
    }

    It 'refuses options that don''t belong together' {
        $output = @(& pwsh -NoProfile -NonInteractive -File $scriptPath -ProjectFolder $empty -Show Settings -Branch main 2>&1) -join ' '
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'only for -Show Runs'
    }
}
