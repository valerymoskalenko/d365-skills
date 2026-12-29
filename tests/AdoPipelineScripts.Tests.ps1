#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# The four scripts of the builds-and-releases skill. Synthetic data only: nothing signs in, and nothing is sent.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scripts = Join-Path $PSScriptRoot '..' 'scripts'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoRun', 'AdoPullRequest', 'AdoDeploymentMap') {
        Import-Module (Join-Path $scripts "$module.psm1") -Force
    }
    # An Azure CLI profile that doesn't exist: the scripts stop with sign-in-required before anything is sent.
    $folder = Join-Path $TestDrive 'project'
    $null = New-Item -ItemType Directory -Path $folder
    $data = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json') -Raw | ConvertFrom-Json -AsHashtable
    $data.customerTenant.Remove('network')
    $data.accounts.guest.azProfile = 'd365-test-no-such-profile'
    $data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json')

    function Set-TestSession {
        # The scripts get a session without a token, and each test replaces the module function.
        Mock New-AdoSession { [pscustomobject]@{ Id = 'test'; Organization = 'contoso'; Project = 'D365 Implementation'; Account = 'consultant@partner.example' } }
        Mock Remove-AdoSession { }
    }
    $run = [pscustomobject]@{ Id = '42'; Number = '20260101.42'; Pipeline = 'Contoso build'; Status = 'inProgress'; Result = '' }
}

Describe 'Without a sign-in, <Name>' -ForEach @(
    @{ Name = 'Get-AdoRun.ps1'; Options = @{ BuildId = '42' } }
    @{ Name = 'Get-AdoRun.ps1 -Errors'; Options = @{ BuildId = '42'; Errors = $true } }
    @{ Name = 'Get-AdoPullRequest.ps1'; Options = @{} }
    @{ Name = 'Get-AdoPullRequest.ps1 -PullRequestId'; Options = @{ PullRequestId = '35' } }
    @{ Name = 'Get-AdoBranchDifference.ps1'; Options = @{ Source = 'main'; Target = 'release' } }
    @{ Name = 'Get-AdoDeploymentMap.ps1'; Options = @{} }
) {
    It 'shows one summary with the reason, and "not read" instead of 0 rows' {
        $output = @(& (Join-Path $scripts $Name.Split(' ')[0]) -ProjectFolder $folder @Options)
        $output.Count | Should -Be 1
        $output[0].Project, $output[0].AzureDevOps | Should -Be @('Contoso', 'contoso/D365 Implementation')
        $output[0].Status | Should -Be 'sign-in-required'
        $output[0].Rows | Should -Be 'not read'
    }
}

Describe 'What the scripts show' {
    BeforeEach { Set-TestSession }

    It 'Get-AdoRun.ps1 shows the run, what it waits for, and what was not read' {
        Mock Get-AdoRun {
            [pscustomobject]@{
                Run = $run; Rows = @([pscustomobject]@{ Kind = 'Stage'; Name = 'Build' }); Waiting = @('Deploy PROD: approval pending', 'Deploy PROD: check "Business hours" inProgress')
                Note = 'The run waits for a person.'; Incomplete = @('The approvals were not read: access denied'); IsFinished = $false
            }
        }
        $output = @(& (Join-Path $scripts 'Get-AdoRun.ps1') -ProjectFolder $folder -BuildId 42 -WaitSeconds 60)
        $output.Count | Should -Be 2
        $output[0].Status, $output[0].ReadAs, $output[0].RunPipeline, $output[0].Finished, $output[0].Rows | Should -Be @('incomplete', 'consultant@partner.example', 'Contoso build', 'no', 1)
        $output[0].WaitsFor | Should -Be "Deploy PROD: approval pending`nDeploy PROD: check `"Business hours`" inProgress"
        $output[0].NotRead | Should -BeLike '*approvals were not read*'
        Should -Invoke Get-AdoRun -Times 1 -Exactly -ParameterFilter { $BuildId -eq '42' -and $WaitSeconds -eq 60 }
        Should -Invoke Remove-AdoSession -Times 1 -Exactly
    }

    It 'Get-AdoRun.ps1 -Errors shows logs, errors and changes as rows with the same columns, and "not read" for what was not read' {
        Mock Get-AdoRunError {
            [pscustomobject]@{
                Run = $run; Note = ''; Incomplete = @('The log of ''Job > Test'' was not read.'); Versions = @()
                Tasks = @(
                    [pscustomobject]@{ Task = 'Job > Build solution'; LogRead = 'all'; LinesRead = 3; LogLines = 3; Note = '' }
                    [pscustomobject]@{ Task = 'Job > Test'; LogRead = 'not read'; LinesRead = 0; LogLines = 'not read'; Note = 'This task has no log.' }
                )
                Errors = @(
                    [pscustomobject]@{ Source = 'timeline'; Task = 'Job > Build solution'; Kind = 'message'; Line = ''; Count = ''; Text = 'Check the build log file'; Context = '' }
                    [pscustomobject]@{ Source = 'log'; Task = 'Job > Build solution'; Kind = 'error line'; Line = 2; Count = 4; Text = 'Compile Fatal Error: x'; Context = '> Compile Fatal Error: x' }
                )
                Series = [pscustomobject]@{ FailedRuns = 30; FirstFailed = '20251201.1 (ID 12)'; LastGood = '20251130.1 (ID 11)'; Note = 'The changes were not read.'; ChangesRead = 'no' }
                Changes = @()
            }
        }
        $output = @(& (Join-Path $scripts 'Get-AdoRun.ps1') -ProjectFolder $folder -BuildId 42 -Errors -MaxLogLines 5000)
        $output[0].Status, $output[0].FailedRunsInARow, $output[0].Changes, $output[0].VersionsInLog | Should -Be @('incomplete', 30, 'not read', 'none in the lines that were read')
        @($output | Select-Object -Skip 1 | ForEach-Object { "$($_.Kind)/$($_.Type)" }) | Should -Be @('Log/all', 'Log/not read', 'Error/timeline message', 'Error/error line')
        $output[1].Text, $output[2].Text | Should -Be @('3 of 3 lines were read.', '0 of not read lines were read. This task has no log.')
        @($output | Select-Object -Skip 1 | ForEach-Object { $_.PSObject.Properties.Name -join ',' } | Select-Object -Unique).Count | Should -Be 1
        Should -Invoke Get-AdoRunError -Times 1 -Exactly -ParameterFilter { $MaxLogLines -eq 5000 }
    }

    It 'Get-AdoPullRequest.ps1 shows the blockers of one pull request, and lists pull requests' {
        Mock Get-AdoPullRequest {
            [pscustomobject]@{
                PullRequest = [pscustomobject]@{ Id = '35'; Title = 'Add shipment form'; Status = 'active' }; Rows = @([pscustomobject]@{ Kind = 'Reviewer'; Name = 'Lee Gu' })
                Blockers = @('It is a draft', 'The policies were not read, so more can block this pull request'); Conclusion = 'See Blockers.'
                PoliciesRead = 'not read'; WorkItems = '625'; Incomplete = @('The policies were not read: access denied')
            }
        }
        $output = @(& (Join-Path $scripts 'Get-AdoPullRequest.ps1') -ProjectFolder $folder -PullRequestId 35)
        $output[0].Status, $output[0].PullRequestStatus, $output[0].PoliciesRead, $output[0].WorkItems | Should -Be @('incomplete', 'active', 'not read', '625')
        $output[0].Blockers | Should -Be "It is a draft`nThe policies were not read, so more can block this pull request"
        $output[0].Note | Should -BeLike '*preview*'
        Mock Get-AdoPullRequestList { [pscustomobject]@{ Rows = @([pscustomobject]@{ Id = '35' }, [pscustomobject]@{ Id = '36' }); HasMore = $true } }
        $list = @(& (Join-Path $scripts 'Get-AdoPullRequest.ps1') -ProjectFolder $folder -State completed -TargetBranch main -Top 2)
        $list[0].Status, $list[0].MoreRows, $list[0].Rows | Should -Be @('ok', 'yes', 2)
        Should -Invoke Get-AdoPullRequestList -Times 1 -Exactly -ParameterFilter { $Status -eq 'completed' -and $TargetBranch -eq 'main' -and $Top -eq 2 }
    }

    It 'Get-AdoBranchDifference.ps1 shows both branches and the note about commit IDs' {
        Mock Get-AdoBranchDifference {
            [pscustomobject]@{
                Repository = 'Contoso'; Source = 'main'; Target = 'release'; SourceHead = 'aaaaaaaa'; TargetHead = 'bbbbbbbb'; OnlyInSource = '50 or more'; OnlyInTarget = 1
                OpenPullRequests = 'none'; Rows = @([pscustomobject]@{ Kind = 'Commit'; Finding = 'commit ID not in release; same title not found there' })
                Note = 'A commit ID that is not in release doesn''t prove that its change isn''t there.'; Incomplete = @()
            }
        }
        $output = @(& (Join-Path $scripts 'Get-AdoBranchDifference.ps1') -ProjectFolder $folder -Source main -Target release)
        $output[0].Status, $output[0].OnlyInSource, $output[0].OnlyInTarget, $output[0].SourceHead | Should -Be @('ok', '50 or more', 1, 'aaaaaaaa')
        $output[0].Note | Should -BeLike '*doesn''t prove*'
        $output[1].Finding | Should -BeLike 'commit ID not in release*'
    }

    It 'Get-AdoDeploymentMap.ps1 always says that a green deployment can mean only that the package was accepted' {
        Mock Get-AdoDeploymentMap {
            [pscustomobject]@{ Rows = @([pscustomobject]@{ Kind = 'Stage'; Name = 'UAT' }); Releases = 1; Environments = 'not asked'; Notes = @('First note.'); Incomplete = @('The deployments were not read.') }
        }
        $output = @(& (Join-Path $scripts 'Get-AdoDeploymentMap.ps1') -ProjectFolder $folder -ReleaseDefinitionId 5)
        $output[0].Status, $output[0].ReleasePipelines, $output[0].Rows | Should -Be @('incomplete', 1, 1)
        $output[0].Note | Should -BeLike 'First note. A deployment that succeeded says only*LCS or to the Power Platform*only accepted*time zone of that schedule*'
        $output[0].Note | Should -Not -Match '\s{2}'
        Mock Get-AdoDeploymentMap { throw (New-D365Error -Status 'access-denied' -Message "No access.`nStatus: ok") }
        $failed = @(& (Join-Path $scripts 'Get-AdoDeploymentMap.ps1') -ProjectFolder $folder)
        $failed.Count | Should -Be 1
        $failed[0].Status, $failed[0].Note, $failed[0].Rows | Should -Be @('access-denied', 'No access. Status: ok', 'not read')
    }
}
