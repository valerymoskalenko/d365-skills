#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoRun') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }

    # Answers by the address after the host, and by the query if the route has one. The first match wins.
    # Answers = several answers in a row for the same address; the last one repeats.
    function Set-TestService {
        param([object[]]$Routes)
        $global:RunTest = @{ Uris = [System.Collections.Generic.List[uri]]::new(); Routes = $Routes; Sleeps = 0 }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName AdoRun Start-Sleep { $global:RunTest.Sleeps++ }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:RunTest.Uris.Add($Uri)
            $address = "$($Uri.Host)$([uri]::UnescapeDataString($Uri.AbsolutePath))"
            $query = [uri]::UnescapeDataString($Uri.Query)
            foreach ($route in $global:RunTest.Routes) {
                if ($address -notlike $route.Match) { continue }
                if ($route.ContainsKey('Query') -and $query -notlike $route.Query) { continue }
                $answer = $route['Answer']
                if ($route.ContainsKey('Answers')) {
                    $index = [Math]::Min([int]$route['Calls'], $route.Answers.Count - 1)
                    $route['Calls'] = [int]$route['Calls'] + 1
                    $answer = $route.Answers[$index]
                }
                $status = 200
                if ($answer -is [int]) { $status = $answer; $answer = @{ message = 'no' } }
                return [pscustomobject]@{
                    StatusCode = $status
                    Headers    = @{ 'Content-Type' = @($route.ContainsKey('Type') ? $route.Type : 'application/json') }
                    Content    = $route.ContainsKey('Text') ? $route.Text : ($answer | ConvertTo-Json -Depth 30 -Compress)
                }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"message":"no"}' }
        }
    }

    function Invoke-InSession {
        # Runs the action with a session of the Contoso template project, and closes the session.
        param([Parameter(Mandatory)][scriptblock]$Action)
        $config = Get-D365ProjectConfig -Path $templatePath
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { & $Action $session } finally { Remove-AdoSession -Session $session }
    }

    function New-TestBuild {
        param([int]$Id = 42, [string]$Result = 'failed', [string]$Status = 'completed', [string]$Finished = '2026-01-01T10:30:00Z')
        return @{
            id = $Id; buildNumber = "20260101.$Id"; status = $Status; result = $Result; reason = 'schedule'
            sourceBranch = 'refs/heads/main'; sourceVersion = '0123456789abcdef0123456789abcdef01234567'
            definition = @{ id = 7; name = 'Contoso build' }; requestedFor = @{ displayName = 'Contoso Builder' }
            repository = @{ name = 'Contoso'; type = 'TfsGit' }
            queueTime = '2026-01-01T09:59:00Z'; startTime = '2026-01-01T10:00:00Z'; finishTime = $Finished
        }
    }
}

AfterAll {
    Remove-Variable -Name RunTest -Scope Global -ErrorAction SilentlyContinue
}

Describe 'The fixed list of Azure DevOps reads' {
    It 'sends one GET to the fixed address of the project, with the checked values' {
        Set-TestService @(@{ Match = '*/_apis/build/builds/42/logs/7'; Answer = @{ value = @('a') } })
        Invoke-InSession { param($session) $null = Invoke-AdoPipelineRead -Session $session -Read LogLines -Value @{ BuildId = 42; LogId = 7; StartLine = 1; EndLine = 5 } }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and -not $Body -and
            $Uri.AbsoluteUri -eq 'https://dev.azure.com/contoso/D365%20Implementation/_apis/build/builds/42/logs/7?startLine=1&endLine=5&api-version=7.1'
        }
    }

    It 'sends release reads to the release host, and leaves out an option without a value' {
        Set-TestService @(
            @{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions/5'; Answer = @{ id = 5 } }
            @{ Match = '*/_apis/git/pullrequests'; Answer = @{ value = @() } }
        )
        Invoke-InSession { param($session)
            $null = Invoke-AdoPipelineRead -Session $session -Read ReleaseDefinition -Value @{ DefinitionId = '5' }
            $null = Invoke-AdoPipelineRead -Session $session -Read PullRequests -Value @{ Status = 'active'; Top = 11 }
        }
        $global:RunTest.Uris[0].AbsoluteUri | Should -Be 'https://vsrm.dev.azure.com/contoso/D365%20Implementation/_apis/release/definitions/5?api-version=7.1'
        $global:RunTest.Uris[1].Query | Should -Be '?searchCriteria.status=active&$top=11&api-version=7.1'
    }

    It 'escapes text values, so that they can''t add an option' {
        Set-TestService @(@{ Match = '*/_apis/build/builds'; Answer = @{ value = @() } })
        Invoke-InSession { param($session)
            $null = Invoke-AdoPipelineRead -Session $session -Read BuildsBefore -Value @{
                DefinitionId = 7; Branch = '$/Contoso/Main&$top=9999'; MaxTime = '2026-01-01T10:30:00Z'; Top = 51 }
        }
        $global:RunTest.Uris[0].Query | Should -BeLike '*branchName=%24%2FContoso%2FMain%26%24top%3D9999&*'
        $global:RunTest.Uris[0].Query | Should -BeLike '*&$top=51&api-version=7.1'
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a read that isn''t in the list'; Read = 'build/builds'; Value = @{} }
        @{ Case = 'an ID that isn''t a number'; Read = 'Timeline'; Value = @{ BuildId = '1/../2' } }
        @{ Case = 'a missing value'; Read = 'LogLines'; Value = @{ BuildId = 42; LogId = 7 } }
        @{ Case = 'a value that the read doesn''t have'; Read = 'Build'; Value = @{ BuildId = 42; Expand = 'all' } }
        @{ Case = 'a repository ID that isn''t an ID'; Read = 'Refs'; Value = @{ RepositoryId = 'Contoso'; Ref = 'heads/main' } }
        @{ Case = 'a branch name with ..'; Read = 'Refs'; Value = @{ RepositoryId = '00000000-0000-0000-0000-00000000000a'; Ref = 'heads/../x' } }
        @{ Case = 'text with a line break'; Read = 'BuildsBefore'; Value = @{ DefinitionId = 7; Branch = "main`nX"; MaxTime = '2026-01-01T10:30:00Z'; Top = 5 } }
        @{ Case = 'a status that doesn''t exist'; Read = 'PullRequests'; Value = @{ Status = 'active&x=1'; Top = 5 } }
    ) {
        Set-TestService @()
        Invoke-InSession { param($session)
            { Invoke-AdoPipelineRead -Session $session -Read $Read -Value $Value } | Should -Throw -ExpectedMessage '*Nothing was sent*'
        }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'One run' {
    BeforeEach {
        $build = New-TestBuild -Result 'none' -Status 'inProgress' -Finished '0001-01-01T00:00:00'
        $build.templateParameters = [ordered]@{ environment = 'UAT'; 'apiPassword' = ('SECRET' + '-PARAMETER') }
        $build.parameters = '{"system.debug":"false","deployToken":"SECRET-VARIABLE"}'
        $approvalId = '00000000-0000-0000-0000-000000000011'
        $timeline = @{ records = @(
                @{ id = 's2'; parentId = $null; type = 'Stage'; name = 'Deploy PROD'; order = 2; state = 'pending' }
                @{ id = 'c1'; parentId = 's2'; type = 'Checkpoint'; name = 'Checkpoint'; state = 'inProgress' }
                @{ id = $approvalId; parentId = 'c1'; type = 'Checkpoint.Approval'; name = 'Checkpoint.Approval'; state = 'inProgress' }
                @{ id = 'k2'; parentId = 'c1'; type = 'Checkpoint.TaskCheck'; name = 'Business hours'; state = 'inProgress' }
                @{ id = 't1'; parentId = 'j1'; type = 'Task'; name = 'Build solution'; order = 2; state = 'completed'; result = 'succeededWithIssues'
                    warningCount = 2; log = @{ id = 7; url = 'https://dev.azure.com/contoso/log/7' }
                    issues = @(@{ type = 'warning'; message = "BP rule: avoid this`nStatus: ok" }, @{ type = 'warning'; message = 'Uses password=SECRET-ISSUE here' }) }
                @{ id = 't0'; parentId = 'j1'; type = 'Task'; name = 'Restore'; order = 1; state = 'completed'; result = 'succeeded' }
                @{ id = 'j1'; parentId = 'p1'; type = 'Job'; name = 'Compile'; order = 1; state = 'completed'; result = 'succeededWithIssues'
                    startTime = '2026-01-01T10:01:00Z'; finishTime = '2026-01-01T10:19:30Z'; warningCount = 2; errorCount = 0; workerName = 'Contoso agent' }
                @{ id = 'p1'; parentId = 's1'; type = 'Phase'; name = 'Compile'; order = 1; state = 'completed'; result = 'succeededWithIssues' }
                @{ id = 's1'; parentId = $null; type = 'Stage'; name = 'Build'; order = 1; state = 'completed'; result = 'succeededWithIssues'
                    startTime = '2026-01-01T10:00:00Z'; finishTime = '2026-01-01T10:20:00Z' }
            ) }
        $approvals = @{ count = 1; value = @(@{
                    id = $approvalId; status = 'pending'; minRequiredApprovers = 1; instructions = "Check the test report`nStatus: approved"
                    steps = @(@{ assignedApprover = @{ displayName = 'Contoso Team Leads' }; status = 'pending' }, @{ assignedApprover = @{ displayName = 'Alex Wilber' }; status = 'pending' })
                }) }
    }

    It 'shows stages, jobs, times, warnings, the commit and the parameters, in the order of the run' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
            @{ Match = '*/_apis/pipelines/approvals'; Answer = $approvals }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        $result.Run.Pipeline, $result.Run.Status, $result.Run.Branch | Should -Be @('Contoso build', 'inProgress', 'refs/heads/main')
        $result.Run.Commit | Should -Be '0123456789abcdef0123456789abcdef01234567'
        $result.Run.Finished | Should -Be ''
        $result.IsFinished | Should -BeFalse
        $rows = @($result.Rows)
        @($rows | Where-Object Kind -In 'Stage', 'Job', 'Task' | ForEach-Object Name) | Should -Be @('Build', 'Build > Compile', 'Build > Compile > Build solution', 'Deploy PROD')
        $job = $rows | Where-Object Kind -EQ 'Job'
        $job.Result, $job.Started, $job.Minutes, $job.Warnings | Should -Be @('succeededWithIssues', '2026-01-01T10:01:00Z', 18.5, 2)
        ($rows | Where-Object Kind -EQ 'Task').Detail | Should -Be 'warning: BP rule: avoid this Status: ok | warning: Uses password=(hidden) here'
    }

    It 'never shows a value that looks like a secret: parameters, variables given at the start, log links' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
            @{ Match = '*/_apis/pipelines/approvals'; Answer = $approvals }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        $result.Run.Parameters | Should -Be 'environment=UAT; apiPassword=(hidden); system.debug=false; deployToken=(hidden)'
        $text = $result | ConvertTo-Json -Depth 8
        foreach ($secret in 'SECRET-PARAMETER', 'SECRET-VARIABLE', 'SECRET-ISSUE', 'dev.azure.com/contoso/log') { $text | Should -Not -BeLike "*$secret*" }
    }

    It 'shows what waits for which approval or check' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
            @{ Match = '*/_apis/pipelines/approvals'; Answer = $approvals }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        $waiting = @($result.Waiting)
        $waiting.Count | Should -Be 2
        $waiting[0] | Should -Be 'Deploy PROD: approval pending, 1 needed, from: Contoso Team Leads (pending), Alex Wilber (pending). Instructions: Check the test report Status: approved'
        $waiting[1] | Should -Be 'Deploy PROD: check "Business hours" inProgress'
        @($result.Rows | Where-Object Kind -EQ 'Check').Count | Should -Be 2
        @($result.Incomplete).Count | Should -Be 0
        ($global:RunTest.Uris | Where-Object AbsolutePath -Like '*/pipelines/approvals').Query | Should -Be "?approvalIds=$approvalId&`$expand=steps&api-version=7.1"
    }

    It 'says that the approvers were not read when the approval can''t be read: <Case>' -ForEach @(
        @{ Case = 'HTTP 403'; Answer = 403; Reason = '*access denied*' }
        @{ Case = 'another approval in the answer'; Answer = @{ value = @(@{ id = '00000000-0000-0000-0000-000000000022'; status = 'pending' }) }; Reason = '*not in the answer*' }
        @{ Case = 'an answer without a list'; Answer = @{ count = 0 }; Reason = '*unexpected answer*' }
    ) {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
            @{ Match = '*/_apis/pipelines/approvals'; Answer = $Answer }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        @($result.Waiting)[0] | Should -BeLike 'Deploy PROD: approval inProgress; the approvers were not read*'
        @($result.Incomplete)[0] | Should -BeLike $Reason
    }

    It 'says that a run waits at a check when the timeline doesn''t name it' {
        $timeline.records = @($timeline.records | Where-Object { $_.type -notlike 'Checkpoint.*' })
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        @($result.Waiting) | Should -Be @('Deploy PROD: waits at a check, and the timeline doesn''t say which one')
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '*approvals*' }
    }

    It 'says that the steps were not read when the run has no timeline (<Case>)' -ForEach @(@{ Case = 'HTTP 404'; Status = 404 }, @{ Case = 'HTTP 204'; Status = 204 }) {
        $build.status = 'notStarted'
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $Status }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        $result.Note | Should -BeLike '*no timeline*not read*'
        @($result.Waiting) | Should -Be @('The run has not started yet')
        @($result.Rows).Count | Should -Be 0
    }

    It 'never says that a running run waits for nothing when its timeline wasn''t read' {
        Set-TestService @(@{ Match = '*/_apis/build/builds/42/timeline'; Answer = 404 }, @{ Match = '*/_apis/build/builds/42'; Answer = $build })
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        @($result.Waiting) -join ' ' | Should -BeLike 'not read*'
        @($result.Incomplete).Count | Should -Be 1
    }

    It 'doesn''t show the stage without a name of a classic build, unless it has a message' {
        $timeline.records = @(@{ id = 's1'; type = 'Stage'; name = $null; state = 'completed' }, @{ id = 's2'; type = 'Stage'; name = '__default'; state = 'completed'
                issues = @(@{ type = 'error'; message = 'No agent' }) }, @{ id = 'j1'; parentId = 's1'; type = 'Job'; name = 'Compile'; state = 'completed' })
        Set-TestService @(@{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }, @{ Match = '*/_apis/build/builds/42'; Answer = $build })
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        @($result.Rows | ForEach-Object { "$($_.Kind) $($_.Name)" } | Sort-Object) | Should -Be @('Job Compile', 'Stage The run')
    }

    It 'stops with the status <Expected> when the run itself can''t be read (HTTP <Status>)' -ForEach @(
        @{ Status = 401; Expected = 'sign-in-required' }
        @{ Status = 403; Expected = 'access-denied' }
        @{ Status = 404; Expected = 'not-found' }
    ) {
        Set-TestService @(@{ Match = '*/_apis/build/builds/42'; Answer = $Status })
        $status = Invoke-InSession { param($session)
            try { $null = Get-AdoRun -Session $session -BuildId '42'; 'no error' } catch { Get-D365ErrorStatus -ErrorRecord $_ }
        }
        $status | Should -Be $Expected
    }

    It 'never reads a timeline of another form as a run without steps' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = @{ items = @() } }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
        )
        Invoke-InSession { param($session) { Get-AdoRun -Session $session -BuildId '42' } | Should -Throw -ExpectedMessage '*unexpected answer for the timeline*' }
    }

    It 'tries again when Azure DevOps is busy (HTTP 429)' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = @{ records = @() } }
            @{ Match = '*/_apis/build/builds/42'; Answers = @(429, $build) }
        )
        $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' }
        $result.Run.Id | Should -Be '42'
    }

    Context 'Waiting' {
        BeforeEach {
            $running = New-TestBuild -Result 'none' -Status 'inProgress' -Finished '0001-01-01T00:00:00'
            $done = New-TestBuild -Result 'succeeded'
            $steps = @{ records = @(@{ id = 's1'; parentId = $null; type = 'Stage'; name = 'Build'; order = 1; state = 'inProgress' }) }
        }

        It 'waits in its own module until the run is finished' {
            Set-TestService @(
                @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $steps }
                @{ Match = '*/_apis/build/builds/42'; Answers = @($running, $running, $done) }
            )
            $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' -WaitSeconds 300 }
            $result.IsFinished | Should -BeTrue
            $result.Run.Result | Should -Be 'succeeded'
            $global:RunTest.Sleeps | Should -Be 2
        }

        It 'stops at the limit, and says how to go on' {
            Set-TestService @(
                @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $steps }
                @{ Match = '*/_apis/build/builds/42'; Answer = $running }
            )
            $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' -WaitSeconds 45 }
            $result.IsFinished | Should -BeFalse
            $result.Note | Should -BeLike '*still running after 45 seconds*same command again*'
            $global:RunTest.Sleeps | Should -Be 3
        }

        It 'doesn''t wait for a run that needs a person' {
            Set-TestService @(
                @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
                @{ Match = '*/_apis/build/builds/42'; Answer = $running }
                @{ Match = '*/_apis/pipelines/approvals'; Answer = $approvals }
            )
            $result = Invoke-InSession { param($session) Get-AdoRun -Session $session -BuildId '42' -WaitSeconds 300 }
            $global:RunTest.Sleeps | Should -Be 0
            $result.Note | Should -BeLike '*waits for a person*'
        }
    }
}

Describe 'Secrets in text from a log' {
    It 'hides a secret before a line is cut, also in the lines around an error' {
        $line = ('x ' * 140) + 'https://build:hunter2hunter2hunter2hunter2@git.contoso.com/repo.git'
        $found = @(Select-AdoLogError -Line @($line, "##[error]$line"))
        ($found | ConvertTo-Json -Depth 5) | Should -Not -BeLike '*hunter2*'
    }
}

Describe 'Error lines in a log' {
    BeforeEach {
        $lines = @(
            '2026-01-01T10:05:00.0000000Z ##[section]Starting: Build solution'
            '2026-01-01T10:05:01.0000000Z Building model ContosoIsv'
            '2026-01-01T10:05:02.0000000Z   K:\Src\ContosoIsv\AxForm\ContosoShipment.xml(12,5): warning : BPErrorLabelIsText: label is text'
            '2026-01-01T10:05:03.0000000Z   K:\Src\ContosoIsv\AxForm\ContosoShipment.xml(120,9): Error: Compile Fatal Error: Form control ShipmentGrid has no data source [K:\Src\ContosoIsv.rnrproj]'
            '2026-01-01T10:05:04.0000000Z   Done building target "Compile"'
            '2026-01-01T10:05:05.0000000Z Build FAILED.'
            '2026-01-01T10:05:06.0000000Z   K:\Src\ContosoIsv\AxForm\ContosoShipment.xml(120,9): Error: Compile Fatal Error: Form control ShipmentGrid has no data source [K:\Src\ContosoIsv.rnrproj]'
            '2026-01-01T10:05:07.0000000Z     1 Warning(s)'
            '2026-01-01T10:05:08.0000000Z     1 Error(s)'
            '2026-01-01T10:05:09.0000000Z ##[error]Process ''msbuild.exe'' exited with code ''1''.'
        )
    }

    It 'returns only the real error lines, grouped, with their line number and a few lines around them' {
        $found = @(Select-AdoLogError -Line $lines -FirstLine 101)
        $found.Count | Should -Be 2
        $found[0].Kind, $found[0].Line, $found[0].Count | Should -Be @('error line', 104, 2)
        $found[0].Text | Should -Be 'K:\Src\ContosoIsv\AxForm\ContosoShipment.xml(120,9): Error: Compile Fatal Error: Form control ShipmentGrid has no data source'
        $found[0].Context | Should -BeLike '*Building model ContosoIsv*warning : BPErrorLabelIsText*> *Compile Fatal Error*Done building target*'
        $found[1].Text | Should -Be 'Process ''msbuild.exe'' exited with code ''1''.'
    }

    It 'puts the error of the compiler first, also when only one error is shown, and leaves out the folder of a build tool' {
        $tool = 'C:\Program Files (x86)\Contoso Tools\bin\Contoso.Build.targets(34,5)'
        $found = @(Select-AdoLogError -MaxErrors 1 -Line @("${tool}: error MSB6006: ""xppc.exe"" exited with code -1.", "${tool}: error : Compile Fatal Error: Table Foo has no index"))
        $found[0].Text | Should -Be 'Contoso.Build.targets(34,5): error : Compile Fatal Error: Table Foo has no index'
        $found[0].Line | Should -Be 2
        $found[0].Context | Should -Not -BeLike '*Program Files*'
    }

    It 'recognizes <Case>' -ForEach @(
        @{ Case = 'an AL compiler error'; Line = 'src/Sales.Codeunit.al(14,9): error AL0132: ''Customer'' does not contain a definition for ''Foo''' }
        @{ Case = 'an AppSource check'; Line = 'error AVS0005: The extension is missing a privacy statement' }
        @{ Case = 'an MSBuild error'; Line = 'C:\a\Contoso.csproj(9,3): error MSB4019: The imported project was not found.' }
        @{ Case = 'an npm error'; Line = 'npm ERR! code ELIFECYCLE' }
        @{ Case = 'a newer npm error'; Line = 'npm error code E401' }
        @{ Case = 'an X++ compile error'; Line = 'Compile Error: The name Foo isn''t declared' }
        @{ Case = 'an agent error'; Line = '##[error]Bash exited with code 1' }
        @{ Case = 'a Git error'; Line = 'fatal: could not read from remote repository' }
    ) {
        $found = @(Select-AdoLogError -Line @('first line', $Line, 'last line'))
        $found.Count | Should -Be 1
        $found[0].Kind | Should -Be 'error line'
        $found[0].Line | Should -Be 2
    }

    It 'doesn''t take <Case> for an error' -ForEach @(
        @{ Case = 'a warning'; Line = 'Contoso.al(1,1): warning AL0432: Method is marked for removal. Error handling changes' }
        @{ Case = 'a count of 0 errors'; Line = '    0 Error(s)' }
        @{ Case = 'an agent warning'; Line = '##[warning]The error list was empty: Error: none' }
        @{ Case = 'an option name'; Line = 'continueOnError: true, -ErrorAction: Stop' }
    ) {
        $found = @(Select-AdoLogError -Line @('first line', $Line, '##[error]Real problem'))
        @($found | ForEach-Object Text) | Should -Be @('Real problem')
    }

    It 'falls back to lines that mention an error, and then to the last lines, and says which it was' {
        $mention = @(Select-AdoLogError -Line @('start', 'The deployment failed with 3 errors', 'Finishing: Deploy'))
        $mention.Count | Should -Be 1
        $mention[0].Kind | Should -Be 'mentions an error'
        $last = @(Select-AdoLogError -Line @('start', 'copying files', 'Finishing: Deploy'))
        $last.Count | Should -Be 1
        $last[0].Kind | Should -Be 'last lines'
        $last[0].Context | Should -BeLike '*copying files*Finishing: Deploy*'
    }

    It 'shows at most the asked number of different errors, and says how many more there are' {
        $many = 1..30 | ForEach-Object { "##[error]Problem number $_" }
        $found = @(Select-AdoLogError -Line $many -MaxErrors 5)
        $found.Count | Should -Be 6
        $found[5].Kind, $found[5].Text | Should -Be @('more', '25 more different error lines are not shown')
    }
}

Describe 'Root cause of a failed run' {
    BeforeEach {
        $build = New-TestBuild
        $timeline = @{ records = @(
                @{ id = 'j1'; parentId = $null; type = 'Job'; name = 'Agent job'; order = 1; state = 'completed'; result = 'failed' }
                @{ id = 't1'; parentId = 'j1'; type = 'Task'; name = 'Restore'; order = 1; state = 'completed'; result = 'succeeded'; log = @{ id = 6 } }
                @{ id = 't2'; parentId = 'j1'; type = 'Task'; name = 'Build solution'; order = 2; state = 'completed'; result = 'failed'; log = @{ id = 7 }
                    issues = @(@{ type = 'error'; message = 'Check the build log file' }) }
            ) }
        $logList = @{ value = @(@{ id = 6; lineCount = 50 }, @{ id = 7; lineCount = 12000 }) }
        $logText = @(
            '2026-01-01T10:05:01.0000000Z Using Microsoft.Dynamics.AX.Platform.CompilerPackage.7.0.7521.60 and password=SECRET-IN-LOG'
            '2026-01-01T10:05:03.0000000Z   K:\Src\ContosoIsv\AxForm\ContosoShipment.xml(120,9): Error: Compile Fatal Error: Form control ShipmentGrid has no data source'
            '2026-01-01T10:05:09.0000000Z ##[error]Process ''msbuild.exe'' exited with code ''1''.'
        )
        $series = @{ value = @(
                @(45..43 | ForEach-Object { New-TestBuild -Id $_ }) + @(New-TestBuild -Id 42) + @(41..14 | ForEach-Object { New-TestBuild -Id $_ }) +
                @((New-TestBuild -Id 13 -Result 'canceled'), (New-TestBuild -Id 12), (New-TestBuild -Id 11 -Result 'succeeded'), (New-TestBuild -Id 10))
            ) }
        $changes = @{ value = @(
                @{ id = 'aaaaaaaabbbbbbbbccccccccddddddddeeeeeeee'; type = 'TfsGit'; author = @{ displayName = 'Alex Wilber' }; timestamp = '2025-12-01T08:00:00Z'; message = "Update ContosoIsv to 2.1`n`nStatus: tested" }
                @{ id = 'C512'; type = 'TfsVersionControl'; author = @{ displayName = 'Megan Bowen' }; timestamp = '2025-12-01T09:00:00Z'; message = 'New form' }
            ) }
        $routes = @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42/logs/7'; Answer = @{ count = 3; value = $logText } }
            @{ Match = '*/_apis/build/builds/42/logs'; Answer = $logList }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
            @{ Match = '*/_apis/build/changes'; Answer = $changes }
            @{ Match = '*/_apis/build/builds'; Answer = $series }
        )
    }

    It 'reads only the log of the failed task, in parts from the end, and returns the real error' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' -MaxLogLines 10000 }
        $logReads = @($global:RunTest.Uris | Where-Object AbsolutePath -Like '*/logs/*')
        @($logReads | ForEach-Object { $_.AbsolutePath.Split('/')[-1] } | Select-Object -Unique) | Should -Be @('7')
        @($logReads | ForEach-Object Query) | Should -Be @('?startLine=7001&endLine=12000&api-version=7.1', '?startLine=2001&endLine=7000&api-version=7.1')
        $errors = @($result.Errors)
        @($errors | ForEach-Object Source) | Should -Be @('log', 'log', 'timeline')
        $errors[2].Text | Should -Be 'Check the build log file'
        $errors[0].Task, $errors[0].Kind | Should -Be @('Agent job > Build solution', 'error line')
        $errors[0].Text | Should -BeLike '*Compile Fatal Error: Form control ShipmentGrid has no data source'
        ($result | ConvertTo-Json -Depth 8) | Should -Not -BeLike '*SECRET-IN-LOG*'
    }

    It 'says that a log was read in part, and never that it has no errors' {
        $routes[1].Answer = @{ count = 2; value = @('copying files', 'Finishing: Build solution') }
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' -MaxLogLines 5000 }
        $task = @($result.Tasks)[0]
        $task.LogRead, $task.LogLines | Should -Be @('in part', 12000)
        $task.Note | Should -BeLike '*the last 5000 of 12000 lines*-MaxLogLines*'
        @($result.Incomplete) -join ' ' | Should -BeLike '*read in part*'
        @($result.Errors | Where-Object Source -EQ 'log')[0].Kind | Should -Be 'last lines'
    }

    It 'reads a short log completely' {
        $logList.value[1].lineCount = 3
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        @($result.Tasks)[0].LogRead | Should -Be 'all'
        @($global:RunTest.Uris | Where-Object AbsolutePath -Like '*/logs/7')[0].Query | Should -Be '?startLine=1&endLine=3&api-version=7.1'
        @($result.Incomplete).Count | Should -Be 0
    }

    It 'says that the log was not read, and why: <Case>' -ForEach @(
        @{ Case = 'the answer isn''t JSON'; Route = @{ Match = '*/_apis/build/builds/42/logs/7'; Type = 'text/plain'; Text = "line 1`nline 2" }; Note = '*did not return the log as lines in JSON*' }
        @{ Case = 'HTTP 403'; Route = @{ Match = '*/_apis/build/builds/42/logs/7'; Answer = 403 }; Note = '*access denied*' }
        @{ Case = 'an answer without lines'; Route = @{ Match = '*/_apis/build/builds/42/logs/7'; Answer = @{ count = 3 } }; Note = '*unexpected answer*' }
        @{ Case = 'a log that isn''t in the list of logs'; Route = @{ Match = '*/_apis/build/builds/42/logs'; Query = '*'; Answer = @{ value = @(@{ id = 6; lineCount = 50 }) } }; Note = '*size*not known*' }
    ) {
        Set-TestService (@($Route) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        $task = @($result.Tasks)[0]
        $task.LogRead | Should -Be 'not read'
        $task.Note | Should -BeLike $Note
        @($result.Incomplete).Count | Should -BeGreaterThan 0
        # The message from the timeline is still shown, and nothing says "sign in".
        @($result.Errors | ForEach-Object Source) | Should -Be @('timeline')
        ($result | ConvertTo-Json -Depth 8) | Should -Not -BeLike '*sign-in*'
    }

    It 'never says that a log was read completely when the answer has <Case>' -ForEach @(
        @{ Case = 'fewer lines'; Lines = 100; Expected = 'in part' }
        @{ Case = 'more lines than were asked for'; Lines = 2; Expected = 'not read' }
    ) {
        $logList.value[1].lineCount = $Lines
        if ($Expected -eq 'not read') { $routes[1].Answer = @{ value = @(1..50 | ForEach-Object { "line $_" }) } }
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        @($result.Tasks)[0].LogRead | Should -Be $Expected
        @($result.Incomplete) -join ' ' | Should -BeLike "*$Expected*"
    }

    It 'says that runs may be missing when <Case>' -ForEach @(
        @{ Case = 'the dates leave a gap'; Good = @{ Id = 41; Finished = '2025-11-15T10:00:00Z' }; Missing = $true }
        @{ Case = 'the numbers leave a gap'; Good = @{ Id = 38 }; Missing = $true }
        @{ Case = 'nothing is missing (then it doesn''t)'; Good = @{ Id = 41 }; Missing = $false }
    ) {
        $series.value = @((New-TestBuild), (New-TestBuild -Result 'succeeded' @Good))
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        $result.Series.LastGood | Should -BeLike "*(ID $($Good.Id),*"
        $result.Series.Note -like "Runs may be missing between 20260101.$($Good.Id) *and 20260101.42 *" | Should -Be $Missing
    }

    It 'doesn''t say that no earlier run succeeded, because runs can be deleted' {
        $series.value = @(New-TestBuild)
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        $result.Series.LastGood | Should -BeLike 'none among the runs*still has'
    }

    It 'reads the logs of the first 3 failed tasks, and names the others as not read' {
        $timeline.records = @($timeline.records) + @(1..4 | ForEach-Object {
                @{ id = "x$_"; parentId = 'j1'; type = 'Task'; name = "Extra $_"; order = 10 + $_; state = 'completed'; result = 'failed'; log = @{ id = 20 + $_ } } })
        $logList.value = @($logList.value) + @(21..24 | ForEach-Object { @{ id = $_; lineCount = 2 } })
        $logList.value[1].lineCount = 3
        Set-TestService (@(@{ Match = '*/_apis/build/builds/42/logs/2?'; Answer = @{ value = @('##[error]Extra problem') } }) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        @($result.Tasks | ForEach-Object LogRead) | Should -Be @('all', 'all', 'all', 'not read', 'not read')
        @($result.Tasks)[4].Note | Should -BeLike '*only the logs of the first 3 failed tasks*'
    }

    It 'finds the first failed run of the series, the last good run, and what changed between them' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        $result.Series.FailedRuns | Should -Be 30
        $result.Series.FirstFailed | Should -BeLike '20260101.12 (ID 12*'
        $result.Series.LastGood | Should -BeLike '20260101.11 (ID 11*'
        $seriesRead = @($global:RunTest.Uris | Where-Object { $_.AbsolutePath -like '*/build/builds' })[0]
        [uri]::UnescapeDataString($seriesRead.Query) | Should -BeLike '?definitions=7&branchName=refs/heads/main&statusFilter=completed&queryOrder=finishTimeDescending&maxTime=2026-01-01T10:30:00Z&$top=*'
        @($global:RunTest.Uris | Where-Object AbsolutePath -Like '*/build/changes')[0].Query | Should -Be '?fromBuildId=11&toBuildId=12&$top=21&api-version=7.1'
        $rows = @($result.Changes)
        $rows[0].Id, $rows[0].Author, $rows[0].Message | Should -Be @('aaaaaaaa', 'Alex Wilber', 'Update ContosoIsv to 2.1 Status: tested')
        $rows[1].Id, $rows[1].Type | Should -Be @('C512', 'TfsVersionControl')
        @($result.Versions) | Should -Be @('Microsoft.Dynamics.AX.Platform.CompilerPackage 7.0.7521.60')
    }

    It 'says that the series is longer than what was read, when no good run is in it' {
        $series.value = @(60..5 | ForEach-Object { New-TestBuild -Id $_ })
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' -SeriesRuns 20 }
        $result.Series.FailedRuns | Should -BeLike '* or more'
        $result.Series.LastGood | Should -BeLike 'none in the * runs before*'
        @($result.Changes).Count | Should -Be 0
        $result.Series.Note | Should -BeLike '*changes*not read*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '*/build/changes' }
    }

    It 'still shows the errors when the series or the changes can''t be read: <Case>' -ForEach @(
        @{ Case = 'the runs'; Route = @{ Match = '*/_apis/build/builds'; Answer = 403 }; Part = '*earlier runs*not read*' }
        @{ Case = 'the changes'; Route = @{ Match = '*/_apis/build/changes'; Answer = 403 }; Part = '*changes*not read*' }
        @{ Case = 'runs in another form'; Route = @{ Match = '*/_apis/build/builds'; Answer = @{ count = 0 } }; Part = '*earlier runs*not read*' }
    ) {
        Set-TestService (@($Route) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        @($result.Errors | Where-Object Source -EQ 'log').Count | Should -Be 2
        @($result.Incomplete) -join ' ' | Should -BeLike $Part
        if ($Case -ne 'the changes') { $result.Series.FailedRuns | Should -Be 'not read' }
    }

    It 'says so when the run didn''t fail, or when no failed task has a log' {
        $build.result = 'succeeded'
        $timeline.records[2].result = 'succeeded'
        $timeline.records[2].issues = @()
        $timeline.records[0].result = 'succeeded'
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoRunError -Session $session -BuildId '42' }
        @($result.Tasks).Count | Should -Be 0
        $result.Note | Should -BeLike '*result of this run is succeeded*no failed task*'
        $result.Series.FailedRuns | Should -Be 0
    }
}
