#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoPipeline') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }

    # Answers by the start of the address after the host. The first match wins.
    function Set-TestService {
        param([object[]]$Routes)
        $global:PipelineTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:PipelineTestRoutes = $Routes
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:PipelineTestUris.Add($Uri)
            $address = "$($Uri.Host)$([uri]::UnescapeDataString($Uri.AbsolutePath))"
            foreach ($route in $global:PipelineTestRoutes) {
                if ($address -like $route.Match) {
                    return [pscustomobject]@{
                        StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }
                        Content = ($route.Answer | ConvertTo-Json -Depth 30 -Compress)
                    }
                }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"message":"no"}' }
        }
    }
}

AfterAll {
    Remove-Variable -Name PipelineTestUris, PipelineTestRoutes -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Release requests' {
    BeforeEach {
        Set-TestService @(@{ Match = 'vsrm.dev.azure.com/contoso/D365 Implementation/_apis/release/definitions'; Answer = @{ value = @() } })
        $config = Get-D365ProjectConfig -Path $templatePath
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
    }
    AfterEach { Remove-AdoSession -Session $session }

    It 'sends only GET to the release API of the same project, without the web session' {
        $null = Invoke-AdoReleaseRead -Session $session -RelativeUrl 'definitions?api-version=7.1'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and -not $WebSession -and -not $Body -and
            $Uri.AbsoluteUri -eq 'https://vsrm.dev.azure.com/contoso/D365%20Implementation/_apis/release/definitions?api-version=7.1'
        }
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'leaving the release API'; Url = '../../other/_apis/release/definitions' }
        @{ Case = 'an encoded way out'; Url = '%2e%2e/%2e%2e/other' }
        @{ Case = 'another host'; Url = '\\evil.example\share' }
        @{ Case = 'a dot in the path'; Url = 'definitions/1.json' }
    ) {
        { Invoke-AdoReleaseRead -Session $session -RelativeUrl $Url } | Should -Throw -ExpectedMessage '*Nothing was sent*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Builds and releases' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $build = @{
            id = 42; buildNumber = '20260101.1'; status = 'completed'; result = 'failed'; reason = 'manual'
            sourceBranch = 'refs/heads/main'; sourceVersion = '0123456789abcdef0123456789abcdef01234567'
            definition = @{ id = 7; name = 'Contoso build' }; requestedFor = @{ displayName = 'Contoso Builder' }
            startTime = '2026-01-01T10:00:00Z'; finishTime = '2026-01-01T10:30:00Z'
            parameters = '{"secret":"SECRET-PARAMETER"}'
        }
        $timeline = @{ records = @(
                @{ id = 'a'; parentId = $null; name = 'Build'; type = 'Stage'; result = 'failed' }
                @{ id = 'b'; parentId = 'a'; name = 'Compile'; type = 'Task'; result = 'failed'; workerName = 'Contoso agent'
                    log = @{ url = 'https://dev.azure.com/contoso/log/1' }
                    issues = @(
                        @{ type = 'error'; message = "Compile failed`nStatus: succeeded password=Hunter2" }
                        @{ type = 'warning'; message = 'Only a warning' }
                    ) }
                @{ id = 'c'; parentId = 'a'; name = 'Restore'; type = 'Task'; result = 'succeeded' }
            ) }
        $releaseDefinitions = @{ value = @(@{
                    id = 5; name = 'Contoso release'; path = '\'; isDisabled = $false
                    variables = @{ password = @{ value = 'SECRET-VARIABLE'; isSecret = $true } }
                    artifacts = @(@{ type = 'Build'; definitionReference = @{ definition = @{ name = 'Contoso build' } } })
                    environments = @(@{ id = 11; name = 'UAT' }, @{ id = 12; name = 'PROD' })
                }) }
        $release = @{
            name = 'Release-9'; releaseDefinition = @{ name = 'Contoso release' }
            environments = @(@{
                    name = 'UAT'; status = 'rejected'
                    deploySteps = @(@{ attempt = 1; releaseDeployPhases = @(@{ deploymentJobs = @(@{ tasks = @(
                                            @{ name = 'Deploy package'; status = 'failed'; issues = @(@{ issueType = 'Error'; message = 'Package rejected' }) }
                                            @{ name = 'Download'; status = 'succeeded' }
                                        ) }) }) })
                })
        }
    }

    It 'shows the failed steps of a build with errors only, and never its parameters or log links' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds/42/timeline'; Answer = $timeline }
            @{ Match = '*/_apis/build/builds/42'; Answer = $build }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoBuildFailure -Session $session -BuildId '42' } finally { Remove-AdoSession -Session $session }
        $result.Build.Result | Should -Be 'failed'
        $result.Build.Version | Should -Be '01234567'
        $steps = @($result.Steps)
        $steps.Step | Should -Be @('Build', 'Build > Compile')
        ($steps | Where-Object Step -EQ 'Build > Compile').Errors | Should -Be 'Compile failed Status: succeeded password=(hidden)'
        $text = $result | ConvertTo-Json -Depth 8
        foreach ($secret in 'SECRET-PARAMETER', 'Only a warning', 'dev.azure.com/contoso/log') { $text | Should -Not -BeLike "*$secret*" }
    }

    It 'lists release pipelines with their builds and stages, and never their variables' {
        Set-TestService @(@{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions'; Answer = $releaseDefinitions })
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoReleaseDefinitionList -Session $session } finally { Remove-AdoSession -Session $session }
        $row = @($result.Rows)[0]
        $row.Artifacts | Should -Be 'Build Contoso build'
        $row.Stages | Should -Be 'UAT (11); PROD (12)'
        ($result | ConvertTo-Json -Depth 8) | Should -Not -BeLike '*SECRET-VARIABLE*'
        $global:PipelineTestUris[-1].Query | Should -Not -BeLike '*variables*'
    }

    It 'shows the failed tasks of a release' {
        Set-TestService @(@{ Match = 'vsrm.dev.azure.com/*/_apis/release/releases/9'; Answer = $release })
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoReleaseFailure -Session $session -ReleaseId '9' } finally { Remove-AdoSession -Session $session }
        @($result.Stages)[0].Status | Should -Be 'rejected'
        $task = @($result.Tasks)[0]
        $task.Task | Should -Be 'Deploy package'
        $task.Errors | Should -Be 'Package rejected'
        @($result.Tasks).Count | Should -Be 1
    }

    It 'shows a rejected approval, a failed job and a stage that failed without a failed task' {
        $release.environments = @(
            @{ name = 'UAT'; status = 'rejected'
                preDeployApprovals = @(@{ status = 'rejected'; attempt = 1; approvedBy = @{ displayName = 'Contoso Approver' } }, @{ status = 'approved' })
                deploySteps = @() }
            @{ name = 'PROD'; status = 'rejected'
                deploySteps = @(@{ attempt = 2; releaseDeployPhases = @(@{ deploymentJobs = @(@{
                                        job = @{ name = 'Agent job'; status = 'failure'; issues = @(@{ issueType = 'Error'; message = 'No agent found' }) }
                                        tasks = @()
                                    }) }) }) }
            @{ name = 'DR'; status = 'canceled'; deploySteps = @() }
            @{ name = 'Later'; status = 'notStarted'; deploySteps = @() }
        )
        Set-TestService @(@{ Match = 'vsrm.dev.azure.com/*/_apis/release/releases/9'; Answer = $release })
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoReleaseFailure -Session $session -ReleaseId '9' } finally { Remove-AdoSession -Session $session }
        $tasks = @($result.Tasks)
        $tasks.Stage | Should -Be @('UAT', 'PROD', 'DR')
        $tasks[0].Task, $tasks[0].Errors | Should -Be @('Approval before the deployment', 'Rejected by Contoso Approver')
        $tasks[1].Task, $tasks[1].Status, $tasks[1].Errors | Should -Be @('Job: Agent job', 'failure', 'No agent found')
        $tasks[2].Task | Should -Be '(no failed task in the answer)'
    }

    It 'says that a build has no timeline, and shows the errors from the check before the build' {
        $build.validationResults = @(@{ result = 'error'; message = "The YAML file is not valid`nStatus: ok" }, @{ result = 'warning'; message = 'Only a warning' })
        Set-TestService @(@{ Match = '*/_apis/build/builds/42'; Answer = $build })
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoBuildFailure -Session $session -BuildId '42' } finally { Remove-AdoSession -Session $session }
        $result.TimelineNote | Should -BeLike '*no timeline*'
        @($result.Steps).Errors | Should -Be @('The YAML file is not valid Status: ok')
    }

    It 'shows a date without a time zone as UTC, and nothing for a deployment that has not finished' {
        $deployments = @{ value = @(@{
                    releaseEnvironment = @{ name = 'UAT' }; deploymentStatus = 'inProgress'; release = @{ name = 'Release-9'; id = 9 }
                    startedOn = '2026-12-03T10:00:00'; completedOn = '0001-01-01T00:00:00'
                }) }
        Set-TestService @(@{ Match = 'vsrm.dev.azure.com/*/_apis/release/deployments'; Answer = $deployments })
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoDeploymentList -Session $session -DefinitionId '5' } finally { Remove-AdoSession -Session $session }
        $row = @($result.Rows)[0]
        $row.Started | Should -Be '2026-12-03T10:00:00Z'
        $row.Completed | Should -Be ''
    }

    It 'never reads an answer without a list as an empty list' {
        Set-TestService @(
            @{ Match = '*/_apis/build/builds'; Answer = @{ message = 'something else' } }
            @{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions'; Answer = @{ count = 0 } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try {
            { Get-AdoBuildList -Session $session } | Should -Throw -ExpectedMessage '*unexpected answer for the builds*'
            { Get-AdoReleaseDefinitionList -Session $session } | Should -Throw -ExpectedMessage '*unexpected answer*'
        } finally { Remove-AdoSession -Session $session }
    }

    It 'says that more builds exist, and filters failed builds of one pipeline' {
        Set-TestService @(@{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build, $build, $build) } })
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoBuildList -Session $session -DefinitionId '7' -Failed -Top 2 } finally { Remove-AdoSession -Session $session }
        @($result.Rows).Count | Should -Be 2
        $result.HasMore | Should -BeTrue
        $global:PipelineTestUris[-1].Query | Should -BeLike '*$top=3*definitions=7&resultFilter=failed*'
    }

    It 'accepts -Name together with -Builds in Get-AdoPipeline.ps1' {
        # The fault was in the parameter sets of the script, so the script itself is checked. Nothing runs.
        $command = Get-Command (Join-Path -Path $scriptsFolder -ChildPath 'Get-AdoPipeline.ps1')
        $set = $command.ParameterSets | Where-Object Name -EQ 'Builds'
        @($set.Parameters | ForEach-Object Name) | Should -Contain 'Name'
        foreach ($name in 'Definitions', 'Releases') {
            @(($command.ParameterSets | Where-Object Name -EQ $name).Parameters | ForEach-Object Name) | Should -Contain 'Name'
        }
    }

    It 'lists the builds of the one pipeline whose name has the text' {
        $definitions = @{ value = @(@{ id = 7; name = 'Contoso build' }, @{ id = 8; name = 'Fabrikam nightly' }) }
        Set-TestService @(
            @{ Match = '*/_apis/build/definitions'; Answer = $definitions }
            @{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build) } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoBuildList -Session $session -Name 'contoso' -Failed } finally { Remove-AdoSession -Session $session }
        @($result.Rows).Count | Should -Be 1
        $result.Note | Should -Be 'Builds of the pipeline Contoso build (7).'
        $global:PipelineTestUris[-1].Query | Should -BeLike '*&definitions=7&resultFilter=failed*'
    }

    It 'says that several pipelines match, and reads the builds of all of them' {
        $definitions = @{ value = @(@{ id = 7; name = 'Contoso build' }, @{ id = 8; name = "Contoso`nnightly" }, @{ id = 9; name = 'Fabrikam' }) }
        Set-TestService @(
            @{ Match = '*/_apis/build/definitions'; Answer = $definitions }
            @{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build, $build) } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoBuildList -Session $session -Name 'Contoso' -Top 5 } finally { Remove-AdoSession -Session $session }
        @($result.Rows).Count | Should -Be 2
        $result.Note | Should -BeLike "2 build pipelines have 'Contoso' in their names: Contoso build (7); Contoso nightly (8).*"
        $result.Note | Should -BeLike '*-Top counts the builds of all of them together*-DefinitionId*'
        $global:PipelineTestUris[-1].Query | Should -BeLike '*$top=6*&definitions=7,8&*'
    }

    It 'never shows "no pipeline with this name" as zero builds' {
        Set-TestService @(
            @{ Match = '*/_apis/build/definitions'; Answer = @{ value = @(@{ id = 7; name = 'Contoso build' }) } }
            @{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build) } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try {
            $errorRecord = $null
            try { $null = Get-AdoBuildList -Session $session -Name 'Fabrikam' } catch { $errorRecord = $_ }
        } finally { Remove-AdoSession -Session $session }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'not-found'
        $errorRecord.Exception.Message | Should -BeLike "No build pipeline has 'Fabrikam' in its name.*No builds were read."
        @($global:PipelineTestUris | Where-Object AbsolutePath -Like '*/build/builds').Count | Should -Be 0
    }

    It 'asks for a longer name when too many pipelines match, and reads no builds' {
        $definitions = @{ value = @(1..21 | ForEach-Object { @{ id = $_; name = "Contoso build $_" } }) }
        Set-TestService @(
            @{ Match = '*/_apis/build/definitions'; Answer = $definitions }
            @{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build) } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try {
            $errorRecord = $null
            try { $null = Get-AdoBuildList -Session $session -Name 'Contoso' } catch { $errorRecord = $_ }
        } finally { Remove-AdoSession -Session $session }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'several-found'
        $errorRecord.Exception.Message | Should -BeLike "21 build pipelines have 'Contoso' in their names: Contoso build 1 (1); *and 11 more.*No builds were read."
        @($global:PipelineTestUris | Where-Object AbsolutePath -Like '*/build/builds').Count | Should -Be 0
    }

    It 'says that more pipelines may match when the project has more than 1000' {
        $definitions = @{ value = @(1..1001 | ForEach-Object { @{ id = $_; name = "Fabrikam $_" } }) + @(@{ id = 2000; name = 'Contoso build' }) }
        Set-TestService @(
            @{ Match = '*/_apis/build/definitions'; Answer = $definitions }
            @{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build) } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { $result = Get-AdoBuildList -Session $session -Name 'Contoso' } finally { Remove-AdoSession -Session $session }
        $result.Note | Should -BeLike '*more than 1000 pipelines*more may match*'
    }

    It 'reads -Name <Name> as text, not as a pattern, in every list' -ForEach @(
        @{ Name = '[DEV]'; Found = 'Contoso [DEV] a*b?' }
        @{ Name = '[dev'; Found = 'Contoso [DEV] a*b?' }
        @{ Name = 'a*b?'; Found = 'Contoso [DEV] a*b?' }
        @{ Name = 'ZZ`'; Found = 'zz` nightly' }
    ) {
        $items = @(@{ id = 7; name = 'Contoso [DEV] a*b?' }, @{ id = 8; name = 'Fabrikam dev a1bc' }, @{ id = 9; name = 'zz` nightly' })
        Set-TestService @(
            @{ Match = '*/_apis/build/definitions'; Answer = @{ value = $items } }
            @{ Match = '*/_apis/build/builds'; Answer = @{ value = @($build) } }
            @{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions'; Answer = @{ value = $items } }
        )
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try {
            $definitions = Get-AdoBuildDefinitionList -Session $session -Name $Name
            $releases = Get-AdoReleaseDefinitionList -Session $session -Name $Name
            $builds = Get-AdoBuildList -Session $session -Name $Name
        } finally { Remove-AdoSession -Session $session }
        @($definitions.Rows | ForEach-Object Name) | Should -Be @($Found)
        @($releases.Rows | ForEach-Object Name) | Should -Be @($Found)
        $builds.Note | Should -BeLike 'Builds of the pipeline *'
    }

    It 'refuses -Name together with -DefinitionId before sending anything' {
        Set-TestService @()
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try {
            { Get-AdoBuildList -Session $session -Name 'Contoso' -DefinitionId '7' } | Should -Throw -ExpectedMessage '*not both*Nothing was sent.'
        } finally { Remove-AdoSession -Session $session }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'refuses an ID that is not a number before sending anything' -ForEach @(
        @{ Action = { param($s) Get-AdoBuildFailure -Session $s -BuildId '1/../2' } }
        @{ Action = { param($s) Get-AdoReleaseFailure -Session $s -ReleaseId 'x' } }
        @{ Action = { param($s) Get-AdoDeploymentList -Session $s -DefinitionId '0' } }
    ) {
        Set-TestService @()
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { { & $Action $session } | Should -Throw -ExpectedMessage '*Nothing was sent*' } finally { Remove-AdoSession -Session $session }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}
