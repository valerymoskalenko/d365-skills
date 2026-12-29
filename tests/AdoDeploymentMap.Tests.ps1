#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoRun', 'AdoDeploymentMap') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }

    # Answers by the address after the host. The first match wins. A number as the answer is an HTTP status.
    function Set-TestService {
        param([object[]]$Routes)
        $global:MapTest = @{ Uris = [System.Collections.Generic.List[uri]]::new(); Routes = $Routes }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:MapTest.Uris.Add($Uri)
            $address = "$($Uri.Host)$([uri]::UnescapeDataString($Uri.AbsolutePath))"
            foreach ($route in $global:MapTest.Routes) {
                if ($address -notlike $route.Match) { continue }
                $answer = $route.Answer
                $status = 200
                if ($answer -is [int]) { $status = $answer; $answer = @{ message = 'no' } }
                return [pscustomobject]@{
                    StatusCode = $status; Headers = @{ 'Content-Type' = @('application/json') }
                    Content = ($answer | ConvertTo-Json -Depth 30 -Compress)
                }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"message":"no"}' }
        }
    }

    function Invoke-InSession {
        param([Parameter(Mandatory)][scriptblock]$Action)
        $config = Get-D365ProjectConfig -Path $templatePath
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        try { & $Action $session } finally { Remove-AdoSession -Session $session }
    }
}

AfterAll {
    Remove-Variable -Name MapTest -Scope Global -ErrorAction SilentlyContinue
}

Describe 'The deployment map' {
    BeforeEach {
        $version = { param($Name, $Branch = 'refs/heads/main') @(@{ alias = '_Contoso build'; definitionReference = @{ version = @{ id = '1'; name = $Name }; branch = @{ name = $Branch } } }) }
        $definition = @{
            id = 5; name = 'Contoso release'; path = '\'; isDisabled = $false
            variables = @{ FSCVersion = @{ value = 'SECRET-VARIABLE' } }
            artifacts = @(
                @{ alias = '_Contoso build'; type = 'Build'; isPrimary = $true; definitionReference = @{
                        definition = @{ id = '7'; name = 'Contoso build' }; project = @{ id = 'p1'; name = 'D365 Implementation' }
                        defaultVersionType = @{ id = 'latestType'; name = 'Latest' }
                    }
                }
                @{ alias = '_Fabrikam'; type = 'Build'; definitionReference = @{
                        definition = @{ id = '9'; name = 'Fabrikam build' }; project = @{ id = 'p2'; name = 'Other project' }
                        defaultVersionType = @{ id = 'latestWithBranchAndTagsType'; name = 'Latest from a specific branch with tags' }
                        defaultVersionBranch = @{ id = 'main'; name = 'main' }
                    }
                }
            )
            triggers = @(
                @{ triggerType = 1; artifactAlias = '_Contoso build'; triggerConditions = @() }
                @{ triggerType = 'schedule'; schedule = @{ daysToRelease = 31; startHours = 23; startMinutes = 0; timeZoneId = 'Eastern Standard Time'; scheduleOnlyWithChanges = $true } }
            )
            environments = @(
                @{ id = 11; name = 'UAT'; rank = 1
                    conditions = @(@{ conditionType = 1; name = 'ReleaseStarted'; value = '' })
                    schedules = @()
                    preDeployApprovals = @{ approvals = @(@{ isAutomated = $true }) }
                    postDeployApprovals = @{ approvals = @(@{ isAutomated = $true }) }
                    variables = @{ password = @{ value = 'SECRET-STAGE-VARIABLE' } }
                    deployPhases = @(@{ name = 'Agent job'; workflowTasks = @(
                                @{ name = 'Upload to LCS'; enabled = $true; inputs = @{ serviceConnection = 'SECRET-INPUT' } }
                                @{ name = 'Deploy to TRN'; enabled = $false }
                                @{ name = 'Deploy to UAT'; enabled = $true }
                            )
                        })
                }
                @{ id = 12; name = 'PROD'; rank = 2
                    conditions = @(@{ conditionType = 'environmentState'; name = 'UAT'; value = '4' })
                    schedules = @(@{ daysToRelease = 'saturday, sunday'; startHours = 2; startMinutes = 30; timeZoneId = 'UTC'; scheduleOnlyWithChanges = $false })
                    preDeployApprovals = @{
                        approvals = @(@{ isAutomated = $false; approver = @{ displayName = 'Megan Bowen' } }, @{ isAutomated = $false; approver = @{ displayName = 'Contoso Team Leads' } })
                        approvalOptions = @{ requiredApproverCount = 1 }
                    }
                    postDeployApprovals = @{ approvals = @(@{ isAutomated = $true }) }
                    deployPhases = @(@{ name = 'Agent job'; workflowTasks = @(@{ name = 'Deploy to PROD'; enabled = $true }) })
                }
                @{ id = 13; name = 'DR'; rank = 3; conditions = @(); deployPhases = @() }
            )
        }
        $deployments = @{ value = @(
                @{ id = 301; definitionEnvironmentId = 11; releaseEnvironment = @{ name = 'UAT' }; deploymentStatus = 'failed'
                    release = @{ id = 91; name = 'Release-91'; artifacts = (& $version '20260105.2' 'refs/heads/feature/x') }
                    startedOn = '2026-01-05T23:00:00Z'; completedOn = '2026-01-05T23:20:00Z'
                }
                @{ id = 300; definitionEnvironmentId = 11; releaseEnvironment = @{ name = 'UAT' }; deploymentStatus = 'succeeded'
                    release = @{ id = 90; name = 'Release-90'; artifacts = (& $version '20260104.1') }; completedOn = '2026-01-04T23:20:00Z'
                }
                @{ id = 290; definitionEnvironmentId = 12; releaseEnvironment = @{ name = 'PROD' }; deploymentStatus = 'succeeded'
                    release = @{ id = 80; name = 'Release-80'; artifacts = (& $version '20251220.1') }; completedOn = '2025-12-21T02:45:00Z'
                }
            )
        }
        $buildDefinition = @{
            id = 7; name = 'Contoso build'; queueStatus = 'enabled'; process = @{ type = 1 }
            repository = @{ name = 'Contoso'; type = 'TfsGit'; defaultBranch = 'refs/heads/main' }
            variables = @{ token = @{ value = 'SECRET-BUILD-VARIABLE' } }
            triggers = @(
                @{ triggerType = 'continuousIntegration'; branchFilters = @('+refs/heads/main', '+refs/heads/release/*') }
                @{ triggerType = 8; schedules = @(@{ daysToBuild = 127; startHours = 3; startMinutes = 0; timeZoneId = 'UTC'; scheduleOnlyWithChanges = $true; branchFilters = @('+refs/heads/main') }) }
            )
        }
        $run = { param($Reason, $Number) @{ id = 1; buildNumber = $Number; reason = $Reason; result = 'succeeded'; finishTime = '2026-01-05T03:40:00Z' } }
        $recent = @{ value = @((& $run 'schedule' '20260105.1'), (& $run 'schedule' '20260104.1'), (& $run 'manual' '20260103.2'), (& $run 'schedule' '20260103.1')) }
        $environments = @{ value = @(@{ id = 3; name = 'PROD' }, @{ id = 4; name = 'UAT' }) }
        $records = @{ value = @(
                @{ id = 76; definition = @{ id = 8; name = 'Contoso deploy' }; owner = @{ id = 630; name = '20260104.3' }; stageName = 'Deploy'; jobName = 'Deploy'
                    result = 'failed'; queueTime = '2026-01-04T03:00:00Z'; finishTime = '2026-01-04T03:20:00Z'
                }
                @{ id = 77; definition = @{ id = 8; name = 'Contoso deploy' }; owner = @{ id = 640; name = '20260105.3' }; stageName = 'Deploy'; jobName = 'Deploy'
                    result = 'succeeded'; queueTime = '2026-01-05T03:00:00Z'; finishTime = '2026-01-05T04:10:00Z'
                }
            )
        }
        $checks = @{ count = 2; value = @(@{ id = 22; type = @{ name = 'Approval' }; settings = @{ approvers = @(@{ displayName = 'SECRET-SETTING' }) } }, @{ id = 23; type = @{ name = 'Task Check' }; isDisabled = $true }) }
        $routes = @(
            @{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions/*'; Answer = $definition }
            @{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions'; Answer = @{ value = @($definition) } }
            @{ Match = 'vsrm.dev.azure.com/*/_apis/release/deployments'; Answer = $deployments }
            @{ Match = '*/_apis/build/definitions/7'; Answer = $buildDefinition }
            @{ Match = '*/_apis/build/builds'; Answer = $recent }
            @{ Match = '*/_apis/distributedtask/environments/*/environmentdeploymentrecords'; Answer = $records }
            @{ Match = '*/_apis/distributedtask/environments'; Answer = $environments }
            @{ Match = '*/_apis/pipelines/checks/configurations'; Answer = $checks }
        )
    }

    It 'shows which build feeds a release pipeline, and the trap of the latest build of any branch' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        $sources = @($result.Rows | Where-Object Kind -EQ 'Source')
        $sources[0].Pipeline, $sources[0].Name, $sources[0].Trigger | Should -Be @('Contoso release (ID 5)', '_Contoso build: Build Contoso build (ID 7)', 'default version: Latest')
        $sources[0].Warning | Should -BeLike '*latest build of any branch*'
        $sources[1].Name, $sources[1].Trigger, $sources[1].Warning | Should -Be @('_Fabrikam: Build Fabrikam build (ID 9), project Other project', 'default version: Latest from a specific branch with tags (main)', '')
        $release = @($result.Rows | Where-Object Kind -EQ 'Release')[0]
        $release.Name | Should -Be 'stages: UAT, PROD, DR'
        $release.Trigger | Should -Be 'new build of _Contoso build (any branch)'
        $release.Schedule | Should -Be 'Mon, Tue, Wed, Thu, Fri 23:00 Eastern Standard Time, only when something changed'
        $release.Warning | Should -BeLike '*build of any branch creates a release*'
        $result.Releases | Should -Be 1
    }

    It 'shows for each stage its trigger, schedule, approvals, disabled tasks and deployments' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        $stages = @($result.Rows | Where-Object Kind -EQ 'Stage')
        @($stages | ForEach-Object Name) | Should -Be @('UAT (ID 11)', 'PROD (ID 12)', 'DR (ID 13)')
        $stages[0].Trigger, $stages[0].Schedule, $stages[0].Approvals | Should -Be @('after the release is created', 'none', 'before: automatic; after: automatic')
        $stages[0].DisabledTasks | Should -Be 'Agent job > Deploy to TRN'
        $stages[0].Latest | Should -Be 'Release-91 (ID 91): failed, 2026-01-05T23:20:00Z, build 20260105.2 (refs/heads/feature/x)'
        $stages[0].LastSucceeded | Should -Be 'Release-90 (ID 90): succeeded, 2026-01-04T23:20:00Z, build 20260104.1 (refs/heads/main)'
        $stages[1].Trigger, $stages[1].Schedule | Should -Be @('after stage UAT succeeded', 'Sat, Sun 02:30 UTC')
        $stages[1].Approvals | Should -Be 'before: Megan Bowen, Contoso Team Leads (1 needed); after: automatic'
        $stages[1].DisabledTasks | Should -Be 'none'
        $stages[1].Latest | Should -Be $stages[1].LastSucceeded
        $stages[2].Trigger, $stages[2].DisabledTasks, $stages[2].Latest, $stages[2].LastSucceeded | Should -Be @('manual only', 'no tasks in the answer', 'no deployment', 'no deployment')
        $stages[2].Approvals | Should -Be 'before: not in the answer; after: not in the answer'
        @($result.Incomplete).Count | Should -Be 0
    }

    It 'shows the triggers and schedules of the build pipeline that feeds the release, and never a variable or a task input' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        $builds = @($result.Rows | Where-Object Kind -EQ 'Build')
        $builds.Count | Should -Be 1
        $builds[0].Pipeline, $builds[0].Name | Should -Be @('Contoso build (ID 7)', 'classic pipeline, repository Contoso (TfsGit)')
        $builds[0].Trigger | Should -Be 'CI on +refs/heads/main, +refs/heads/release/*'
        $builds[0].Schedule | Should -Be 'every day 03:00 UTC, only when something changed, branches +refs/heads/main'
        $builds[0].Latest | Should -Be 'last 4 runs: schedule 3, manual 1; newest 20260105.1 succeeded 2026-01-05T03:40:00Z'
        $text = $result | ConvertTo-Json -Depth 8
        foreach ($secret in 'SECRET-VARIABLE', 'SECRET-STAGE-VARIABLE', 'SECRET-INPUT', 'SECRET-BUILD-VARIABLE') { $text | Should -Not -BeLike "*$secret*" }
        # The build pipeline of another project isn't read.
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '*/build/definitions/9' }
    }

    It 'says that the triggers of a YAML pipeline are in its file, and gives the reasons of the last runs as evidence' {
        $buildDefinition.process = @{ type = 2; yamlFilename = '/Pipelines/build.yml' }
        $buildDefinition.triggers = @(@{ triggerType = 'continuousIntegration'; branchFilters = @(); settingsSourceType = 2 })
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        $build = @($result.Rows | Where-Object Kind -EQ 'Build')[0]
        $build.Name | Should -Be 'YAML pipeline /Pipelines/build.yml, repository Contoso (TfsGit)'
        $build.Trigger | Should -Be 'in the YAML file, not read'
        $build.Schedule | Should -Be 'in the YAML file, not read'
        $build.Latest | Should -BeLike 'last 4 runs: schedule 3, manual 1*'
        # Schedules in the pipeline settings replace those of the file.
        $buildDefinition.triggers = @(@{ triggerType = 'schedule'; schedules = @(@{ daysToBuild = 'monday'; startHours = 4; startMinutes = 5; timeZoneId = 'UTC' }) })
        Set-TestService $routes
        $again = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        @($again.Rows | Where-Object Kind -EQ 'Build')[0].Schedule | Should -Be 'Mon 04:05 UTC (set in the pipeline settings)'
    }

    It 'shows what it can''t decode as it is, and never as "none": <Case>' -ForEach @(
        @{ Case = 'days'; Change = { $definition.triggers[1].schedule.daysToRelease = 'weekdays' }; Row = 'Release'; Column = 'Schedule'; Expected = 'days not decoded: weekdays 23:00 Eastern Standard Time, only when something changed' }
        @{ Case = 'a number of days that isn''t a set of days'; Change = { $definition.triggers[1].schedule.daysToRelease = 500 }; Row = 'Release'; Column = 'Schedule'; Expected = 'days not decoded: 500 23:00 Eastern Standard Time, only when something changed' }
        @{ Case = 'a kind of trigger'; Change = { $definition.triggers[0].triggerType = 'containerImage' }; Row = 'Release'; Column = 'Trigger'; Expected = 'trigger not decoded: containerImage' }
        @{ Case = 'a kind of condition'; Change = { $definition.environments[0].conditions[0].conditionType = 9 }; Row = 'Stage'; Column = 'Trigger'; Expected = 'condition not decoded: 9 ReleaseStarted' }
        @{ Case = 'a state of a stage'; Change = { $definition.environments[1].conditions[0].value = '4,128' }; Row = 'Stage'; Column = 'Trigger'; Expected = 'after stage UAT, state value 4,128' }
        @{ Case = 'a schedule without a time'; Change = { $definition.triggers[1].schedule.Remove('startHours') }; Row = 'Release'; Column = 'Schedule'; Expected = 'Mon, Tue, Wed, Thu, Fri, time not in the answer, Eastern Standard Time, only when something changed' }
        @{ Case = 'triggers that aren''t in the answer'; Change = { $definition.Remove('triggers') }; Row = 'Release'; Column = 'Trigger'; Expected = 'not in the answer' }
        @{ Case = 'tasks that aren''t in the answer'; Change = { $definition.environments[0].Remove('deployPhases') }; Row = 'Stage'; Column = 'DisabledTasks'; Expected = 'not in the answer' }
    ) {
        & $Change
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        $rows = @($result.Rows | Where-Object Kind -EQ $Row)
        @($rows | ForEach-Object { $_.$Column }) | Should -Contain $Expected
    }

    It 'says that a part was not read, and still shows the rest: <Case>' -ForEach @(
        @{ Case = 'the deployments'; Route = @{ Match = 'vsrm.dev.azure.com/*/_apis/release/deployments'; Answer = 403 }; Kind = 'Stage'; Column = 'Latest'; Part = '*deployments*not read*access denied*' }
        @{ Case = 'deployments of another form'; Route = @{ Match = 'vsrm.dev.azure.com/*/_apis/release/deployments'; Answer = @{ count = 0 } }; Kind = 'Stage'; Column = 'Latest'; Part = '*deployments*not read*unexpected answer*' }
        @{ Case = 'the build pipeline'; Route = @{ Match = '*/_apis/build/definitions/7'; Answer = 404 }; Kind = 'Build'; Column = 'Trigger'; Part = '*build pipeline Contoso build*not read*' }
        @{ Case = 'the last runs'; Route = @{ Match = '*/_apis/build/builds'; Answer = 403 }; Kind = 'Build'; Column = 'Latest'; Part = '*last runs*not read*' }
    ) {
        Set-TestService (@($Route) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        @($result.Rows | Where-Object Kind -EQ $Kind)[0].$Column | Should -Be 'not read'
        @($result.Incomplete) -join ' ' | Should -BeLike $Part
        @($result.Rows | Where-Object Kind -EQ 'Stage').Count | Should -Be 3
    }

    It 'says that a stage has no deployment among the newest ones, when there are more deployments than it reads' {
        $deployments.value = @(1..101 | ForEach-Object { $deployments.value[0] })
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5' }
        $stages = @($result.Rows | Where-Object Kind -EQ 'Stage')
        $stages[0].LastSucceeded, $stages[1].Latest | Should -Be @('none in the newest 100 deployments', 'none in the newest 100 deployments')
        @($global:MapTest.Uris | Where-Object AbsolutePath -Like '*/deployments')[0].Query | Should -Be '?definitionId=5&latestAttemptsOnly=true&queryOrder=descending&$top=101&api-version=7.1'
    }

    It 'stops with <Expected> when the release pipeline can''t be read: <Case>' -ForEach @(
        @{ Case = 'HTTP 401'; Answer = 401; Expected = 'sign-in-required' }
        @{ Case = 'HTTP 404'; Answer = 404; Expected = 'not-found' }
        @{ Case = 'an answer without stages'; Answer = @{ id = 5; name = 'Contoso release' }; Expected = 'failed' }
    ) {
        Set-TestService @(@{ Match = 'vsrm.dev.azure.com/*/_apis/release/definitions/*'; Answer = $Answer })
        $status = Invoke-InSession { param($session)
            try { $null = Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5'; 'no error' } catch { Get-D365ErrorStatus -ErrorRecord $_ }
        }
        $status | Should -Be $Expected
    }

    It 'refuses an ID that isn''t a number before sending anything' {
        Set-TestService @()
        Invoke-InSession { param($session) { Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId '5/../6' } | Should -Throw -ExpectedMessage '*Nothing was sent*' }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    Context 'The whole project' {
        It 'reads the details of a few release pipelines, lists the others, and never asks for variables' {
            $list = @(1..7 | ForEach-Object { $copy = $definition.Clone(); $copy.id = $_; $copy.name = "Release $_"; $copy })
            $routes[1].Answer = @{ value = $list }
            Set-TestService $routes
            $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -MaxDetails 2 }
            $result.Releases | Should -Be 7
            @($global:MapTest.Uris | Where-Object { $_.AbsolutePath -match '/release/definitions/[0-9]+\z' }).Count | Should -Be 2
            $releases = @($result.Rows | Where-Object Kind -EQ 'Release')
            $releases.Count | Should -Be 7
            $releases[2].Pipeline, $releases[2].Name, $releases[2].DisabledTasks | Should -Be @('Release 3 (ID 3)', 'stages: UAT, PROD, DR', 'not read')
            $releases[2].Warning | Should -BeLike '*details*not read*-ReleaseDefinitionId 3*'
            @($result.Notes) -join ' ' | Should -BeLike '*details of the first 2 of 7 release pipelines*'
            @($result.Rows | Where-Object Kind -EQ 'Stage').Count | Should -Be 6
            # The same build pipeline feeds all of them: it is read once.
            @($global:MapTest.Uris | Where-Object AbsolutePath -Like '*/build/definitions/7').Count | Should -Be 1
            $global:MapTest.Uris[0].Query | Should -Be '?$expand=artifacts,environments,triggers&$top=201&api-version=7.1'
            $global:MapTest.Uris | ForEach-Object { $_.Query | Should -Not -BeLike '*variables*' }
        }

        It 'filters by a part of the name' {
            $list = @(1..3 | ForEach-Object { $copy = $definition.Clone(); $copy.id = $_; $copy.name = "Release $_"; $copy })
            $routes[1].Answer = @{ value = $list }
            Set-TestService $routes
            $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -Name 'release 2' }
            $result.Releases | Should -Be 1
            @($result.Rows | Where-Object Kind -EQ 'Release').Count | Should -Be 1
            @($global:MapTest.Uris | Where-Object { $_.AbsolutePath -match '/release/definitions/[0-9]+\z' } | ForEach-Object { $_.AbsolutePath.Split('/')[-1] }) | Should -Be @('2')
            # The name filters the environments too.
            $result.Environments | Should -Be 0
            @($result.Rows | Where-Object Kind -EQ 'Environment').Count | Should -Be 0
        }

        It 'shows the environments of YAML pipelines with their checks and newest deployment record' {
            $routes[1].Answer = @{ value = @() }
            Set-TestService $routes
            $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session }
            $result.Releases, $result.Environments | Should -Be @(0, 2)
            @($result.Notes) -join ' ' | Should -BeLike '*no classic release pipeline*'
            $rows = @($result.Rows)
            @($rows | ForEach-Object Kind | Select-Object -Unique) | Should -Be @('Environment')
            $rows[0].Name, $rows[0].Approvals | Should -Be @('PROD (ID 3)', 'checks: Approval; Task Check (disabled)')
            $rows[0].Latest | Should -Be 'Contoso deploy, run 20260105.3 (ID 640), stage Deploy, job Deploy: succeeded, 2026-01-05T04:10:00Z'
            ($result | ConvertTo-Json -Depth 8) | Should -Not -BeLike '*SECRET-SETTING*'
            @($global:MapTest.Uris | Where-Object AbsolutePath -Like '*/checks/configurations')[0].Query | Should -Be '?resourceType=environment&resourceId=3&api-version=7.1-preview.1'
        }

        It 'never shows checks or deployments that it couldn''t read as "none": <Case>' -ForEach @(
            @{ Case = 'checks, HTTP 403'; Match = '*/_apis/pipelines/checks/configurations'; Answer = 403; Column = 'Approvals'; Expected = 'not read' }
            @{ Case = 'checks of another form'; Match = '*/_apis/pipelines/checks/configurations'; Answer = @{ value = @(@{ id = 22; kind = 'Approval' }) }; Column = 'Approvals'; Expected = 'not read' }
            @{ Case = 'no checks'; Match = '*/_apis/pipelines/checks/configurations'; Answer = @{ count = 0; value = @() }; Column = 'Approvals'; Expected = 'checks: none' }
            @{ Case = 'records, HTTP 403'; Match = '*/_apis/distributedtask/environments/*/environmentdeploymentrecords'; Answer = 403; Column = 'Latest'; Expected = 'not read' }
            @{ Case = 'no records'; Match = '*/_apis/distributedtask/environments/*/environmentdeploymentrecords'; Answer = @{ value = @() }; Column = 'Latest'; Expected = 'no deployment record' }
        ) {
            $routes[1].Answer = @{ value = @() }
            Set-TestService (@(@{ Match = $Match; Answer = $Answer }) + $routes)
            $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session }
            @($result.Rows)[0].$Column | Should -Be $Expected
            @($result.Incomplete).Count | Should -Be ($Expected -eq 'not read' ? 2 : 0)
        }

        It 'reads at most the asked number of environments, and says that there are more' {
            $routes[1].Answer = @{ value = @() }
            $environments.value = @(1..5 | ForEach-Object { @{ id = $_; name = "Environment $_" } })
            Set-TestService $routes
            $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session -MaxEnvironments 3 }
            $result.Environments | Should -Be '3 or more'
            @($result.Rows).Count | Should -Be 3
            @($result.Notes) -join ' ' | Should -BeLike '*more than 3 environments*'
        }

        It 'shows one part when the other can''t be read, and stops when none can' {
            Set-TestService (@(@{ Match = 'vsrm.dev.azure.com/*'; Answer = 403 }) + $routes)
            $result = Invoke-InSession { param($session) Get-AdoDeploymentMap -Session $session }
            $result.Releases, $result.Environments | Should -Be @('not read', 2)
            @($result.Incomplete) -join ' ' | Should -BeLike '*classic release pipelines were not read*access denied*'
            Set-TestService @(@{ Match = '*'; Answer = 403 })
            $status = Invoke-InSession { param($session) try { $null = Get-AdoDeploymentMap -Session $session; 'no error' } catch { Get-D365ErrorStatus -ErrorRecord $_ } }
            $status | Should -Be 'access-denied'
        }
    }
}
