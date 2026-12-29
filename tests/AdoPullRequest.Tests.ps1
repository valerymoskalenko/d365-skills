#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoRun', 'AdoPullRequest') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }

    # Answers by the address after the host, and by the query if the route has one. The first match wins.
    # A number as the answer is an HTTP status.
    function Set-TestService {
        param([object[]]$Routes)
        $global:PrTest = @{ Uris = [System.Collections.Generic.List[uri]]::new(); Routes = $Routes }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:PrTest.Uris.Add($Uri)
            $address = "$($Uri.Host)$([uri]::UnescapeDataString($Uri.AbsolutePath))"
            $query = [uri]::UnescapeDataString($Uri.Query)
            foreach ($route in $global:PrTest.Routes) {
                if ($address -notlike $route.Match) { continue }
                if ($route.ContainsKey('Query') -and $query -notlike $route.Query) { continue }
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

    $repositoryId = '00000000-0000-0000-0000-00000000000a'
    $projectId = '00000000-0000-0000-0000-0000000000b1'
    $repositories = @{ value = @(@{ id = $repositoryId; name = 'Contoso'; defaultBranch = 'refs/heads/main' }) }
}

AfterAll {
    Remove-Variable -Name PrTest -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Pull requests' {
    BeforeEach {
        $pullRequest = @{
            pullRequestId = 35; title = "Add shipment form`nStatus: completed"; status = 'active'; isDraft = $false
            description = 'Adds the form. password=SECRET-DESCRIPTION'
            repository = @{ id = $repositoryId; name = 'Contoso'; project = @{ id = $projectId; name = 'D365 Implementation' } }
            sourceRefName = 'refs/heads/dev/35-shipment'; targetRefName = 'refs/heads/main'
            createdBy = @{ displayName = 'Alex Wilber' }; creationDate = '2026-01-02T08:00:00Z'
            mergeStatus = 'conflicts'
            reviewers = @(
                @{ displayName = 'Contoso Team Leads'; vote = 0; isRequired = $true; isContainer = $true }
                @{ displayName = 'Megan Bowen'; vote = -5 }
                @{ displayName = 'Lee Gu'; vote = 10 }
            )
            autoCompleteSetBy = @{ displayName = 'Alex Wilber' }
            completionOptions = @{ mergeStrategy = 'squash'; deleteSourceBranch = $true }
        }
        $evaluations = @{ value = @(
                @{ status = 'queued'; configuration = @{ isBlocking = $true; type = @{ displayName = 'Minimum number of reviewers' }; settings = @{ minimumApproverCount = 1 } } }
                @{ status = 'rejected'; configuration = @{ isBlocking = $true; type = @{ displayName = 'Build' }; settings = @{ displayName = 'PR validation'; buildDefinitionId = 4 } }; context = @{ buildId = 512 } }
                @{ status = 'approved'; configuration = @{ isBlocking = $true; type = @{ displayName = 'Work item linking' } } }
                @{ status = 'rejected'; configuration = @{ isBlocking = $false; type = @{ displayName = 'Comment requirements' } } }
                @{ status = 'notApplicable'; configuration = @{ isBlocking = $true; type = @{ displayName = 'Required reviewers' } } }
            ) }
        $workItems = @{ value = @(@{ id = '625'; url = 'https://dev.azure.com/contoso/_apis/wit/workItems/625' }) }
        $routes = @(
            @{ Match = '*/_apis/git/repositories/*/pullRequests/35/workitems'; Answer = $workItems }
            @{ Match = '*/_apis/git/pullrequests/35'; Answer = $pullRequest }
            @{ Match = '*/_apis/policy/evaluations'; Answer = $evaluations }
            @{ Match = '*/_apis/git/repositories'; Answer = $repositories }
            @{ Match = '*/_apis/git/pullrequests'; Answer = @{ value = @($pullRequest, $pullRequest, $pullRequest) } }
        )
    }

    It 'lists pull requests with their votes, and says that there are more' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoPullRequestList -Session $session -Top 2 }
        @($result.Rows).Count | Should -Be 2
        $result.HasMore | Should -BeTrue
        $row = @($result.Rows)[0]
        $row.Id, $row.Title, $row.Source, $row.Target | Should -Be @('35', 'Add shipment form Status: completed', 'dev/35-shipment', 'main')
        $row.Votes | Should -Be 'approved 1, waiting for author 1, no vote 1'
        $row.MergeStatus, $row.AutoComplete, $row.Draft | Should -Be @('conflicts', 'set by Alex Wilber', 'no')
        $global:PrTest.Uris[-1].Query | Should -Be '?searchCriteria.status=active&$top=3&api-version=7.1'
    }

    It 'filters by status, target branch and repository' {
        Set-TestService $routes
        $null = Invoke-InSession { param($session) Get-AdoPullRequestList -Session $session -Status completed -TargetBranch 'refs/heads/release/2026.1' -Repository 'Contoso' }
        [uri]::UnescapeDataString($global:PrTest.Uris[-1].Query) | Should -Be "?searchCriteria.status=completed&searchCriteria.targetRefName=refs/heads/release/2026.1&searchCriteria.repositoryId=$repositoryId&`$top=21&api-version=7.1"
    }

    It 'shows 0 pull requests only when the list was read: <Case>' -ForEach @(
        @{ Case = 'an empty list'; Answer = @{ value = @() }; Expected = 'ok' }
        @{ Case = 'HTTP 401'; Answer = 401; Expected = 'sign-in-required' }
        @{ Case = 'HTTP 403'; Answer = 403; Expected = 'access-denied' }
        @{ Case = 'HTTP 404'; Answer = 404; Expected = 'not-found' }
        @{ Case = 'an answer without a list'; Answer = @{ count = 0 }; Expected = 'failed' }
    ) {
        Set-TestService @(@{ Match = '*/_apis/git/pullrequests'; Answer = $Answer })
        $status = Invoke-InSession { param($session)
            try { $result = Get-AdoPullRequestList -Session $session; @($result.Rows).Count | Should -Be 0; 'ok' } catch { Get-D365ErrorStatus -ErrorRecord $_ }
        }
        $status | Should -Be $Expected
    }

    It 'shows one pull request with its reviewers, policies and linked work items, and what exactly blocks it' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $result.PullRequest.Title, $result.PullRequest.MergeStrategy, $result.PullRequest.AutoComplete | Should -Be @('Add shipment form Status: completed', 'squash', 'set by Alex Wilber')
        $result.PullRequest.Description | Should -Be 'Adds the form. password=(hidden)'
        $result.PoliciesRead, $result.WorkItems | Should -Be @('yes', '625')
        $blockers = @($result.Blockers)
        $blockers.Count | Should -Be 5
        $blockers[0] | Should -BeLike 'Merge conflicts with main*'
        $blockers[1] | Should -Be 'Required reviewer Contoso Team Leads: no vote'
        $blockers[2] | Should -BeLike 'Megan Bowen voted "waiting for author"*'
        $blockers[3] | Should -Be 'Policy "Minimum number of reviewers" is queued (approvals needed: 1)'
        $blockers[4] | Should -Be 'Policy "Build: PR validation" is rejected (build ID 512)'
        $rows = @($result.Rows)
        @($rows | Where-Object Kind -EQ 'Reviewer' | ForEach-Object { "$($_.Name)=$($_.State)/$($_.Required)" }) | Should -Be @('Contoso Team Leads=no vote/yes', 'Megan Bowen=waiting for author/no', 'Lee Gu=approved/no')
        @($rows | Where-Object Kind -EQ 'Policy' | ForEach-Object { "$($_.Name)=$($_.State)/$($_.Required)" }) | Should -Be @(
            'Minimum number of reviewers=queued/yes', 'Build: PR validation=rejected/yes', 'Work item linking=approved/yes',
            'Comment requirements=rejected/no', 'Required reviewers=notApplicable/yes')
        @($result.Incomplete).Count | Should -Be 0
        ($result | ConvertTo-Json -Depth 8) | Should -Not -BeLike '*SECRET-DESCRIPTION*'
    }

    It 'never says that nothing blocks when <Case>' -ForEach @(
        @{ Case = 'the merge check has no result'; Change = { $pullRequest.mergeStatus = 'notSet' }; Blocker = '*merge check*not known*' }
        @{ Case = 'the reviewers are not in the answer'; Change = { $pullRequest.Remove('reviewers') }; Blocker = '*reviewers are not in the answer*' }
        @{ Case = 'a policy doesn''t say whether it is required'; Change = { $evaluations.value[0].configuration.Remove('isBlocking') }; Blocker = '*policies were not read*' }
    ) {
        $pullRequest.mergeStatus = 'succeeded'
        $pullRequest.reviewers = @()
        $evaluations.value = @($evaluations.value[2])
        . $Change
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        @($result.Blockers) -join ' ' | Should -BeLike $Blocker
        $result.Conclusion | Should -Not -BeLike 'Nothing blocks*'
    }

    It 'asks for the policies of this pull request with the project ID of its repository (a preview API)' {
        Set-TestService $routes
        $null = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $read = @($global:PrTest.Uris | Where-Object AbsolutePath -Like '*/policy/evaluations')[0]
        [uri]::UnescapeDataString($read.Query) | Should -Be "?artifactId=vstfs:///CodeReview/CodeReviewId/$projectId/35&`$top=101&api-version=7.1-preview.1"
        $read.Query | Should -BeLike '?artifactId=vstfs%3A%2F%2F%2FCodeReview*'
    }

    It 'says that nothing blocks only when the policies were read and all of them are fulfilled' {
        $pullRequest.mergeStatus = 'succeeded'
        $pullRequest.reviewers = @(@{ displayName = 'Contoso Team Leads'; vote = 10; isRequired = $true })
        $evaluations.value = @($evaluations.value | Where-Object { $_.status -in 'approved', 'notApplicable' })
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        @($result.Blockers).Count | Should -Be 0
        $result.PoliciesRead | Should -Be 'yes'
        $result.Conclusion | Should -BeLike 'Nothing blocks*'
    }

    It 'never says that nothing blocks when the policies were not read: <Case>' -ForEach @(
        @{ Case = 'HTTP 403'; Answer = 403; Reason = '*access denied*' }
        @{ Case = 'an answer without a list'; Answer = @{ count = 2 }; Reason = '*unexpected answer*' }
        @{ Case = 'an evaluation of another form'; Answer = @{ value = @(@{ evaluationId = 'x'; state = 'done' }) }; Reason = '*another form*' }
        @{ Case = 'more evaluations than one read returns'; Answer = @{ value = @(1..101 | ForEach-Object { @{ status = 'approved'; configuration = @{ isBlocking = $true; type = @{ displayName = "Policy $_" } } } }) }; Reason = '*more than 100*' }
    ) {
        $pullRequest.mergeStatus = 'succeeded'
        $pullRequest.reviewers = @()
        Set-TestService (@(@{ Match = '*/_apis/policy/evaluations'; Answer = $Answer }) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $result.PoliciesRead | Should -Be ($Case -like 'more*' ? 'in part' : 'not read')
        @($result.Blockers)[-1] | Should -BeLike 'The policies were not read*'
        @($result.Incomplete) -join ' ' | Should -BeLike $Reason
        $result.Conclusion | Should -Not -BeLike 'Nothing blocks*'
    }

    It 'reports 0 policy evaluations as a fact, and not as "nothing blocks"' {
        $pullRequest.mergeStatus = 'succeeded'
        $pullRequest.reviewers = @()
        Set-TestService (@(@{ Match = '*/_apis/policy/evaluations'; Answer = @{ value = @(); count = 0 } }) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $result.PoliciesRead | Should -Be '0 evaluations'
        @($result.Blockers).Count | Should -Be 0
        $result.Conclusion | Should -BeLike '*0 policy evaluations*'
        $result.Conclusion | Should -Not -BeLike 'Nothing blocks*'
    }

    It 'says that the policies were not read when the answer has no project ID' {
        $pullRequest.repository.Remove('project')
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $result.PoliciesRead | Should -Be 'not read'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '*policy*' }
    }

    It 'says that the work items were not read, and still shows the rest' {
        Set-TestService (@(@{ Match = '*/_apis/git/repositories/*/pullRequests/35/workitems'; Answer = 403 }) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $result.WorkItems | Should -Be 'not read'
        @($result.Blockers).Count | Should -Be 5
        @($result.Incomplete) -join ' ' | Should -BeLike '*work items*not read*'
    }

    It 'names a draft, a failed merge and a rejection, and says when the pull request is closed' {
        $pullRequest.isDraft = $true
        $pullRequest.mergeStatus = 'failure'
        $pullRequest.mergeFailureMessage = "Object too large`nStatus: ok"
        $pullRequest.reviewers = @(@{ displayName = 'Megan Bowen'; vote = -10; isRequired = $true }, @{ displayName = 'Lee Gu'; vote = 0; isRequired = $true; hasDeclined = $true })
        $evaluations.value = @()
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        @($result.Blockers) | Should -Be @(
            'It is a draft', 'The merge with main failed: Object too large Status: ok', 'Required reviewer Megan Bowen: rejected',
            'Required reviewer Lee Gu: no vote, declined')
        $pullRequest.status = 'completed'
        $pullRequest.closedDate = '2026-01-03T09:00:00Z'
        Set-TestService $routes
        $closed = Invoke-InSession { param($session) Get-AdoPullRequest -Session $session -PullRequestId '35' }
        $closed.Conclusion | Should -BeLike 'This pull request is completed*'
        @($closed.Blockers).Count | Should -Be 0
    }

    It 'refuses an ID that isn''t a number before sending anything' {
        Set-TestService @()
        Invoke-InSession { param($session) { Get-AdoPullRequest -Session $session -PullRequestId '35/../1' } | Should -Throw -ExpectedMessage '*Nothing was sent*' }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'What is in one branch and not in another' {
    BeforeEach {
        $mainHead = 'a' * 40
        $releaseHead = 'b' * 40
        $commit = { param($Id, $Comment, $Author = 'Alex Wilber') @{ commitId = $Id; comment = $Comment; author = @{ name = $Author; date = '2026-01-05T10:00:00Z' } } }
        $onlyMain = @(
            (& $commit $mainHead 'Merged PR 36: Fix rounding')
            (& $commit ('c' * 40) "Merged PR 35: Add shipment form`n`nStatus: tested")
            (& $commit ('d' * 40) 'Update pipeline')
        )
        $onlyRelease = @((& $commit $releaseHead 'Merged PR 40: Add shipment form' 'Megan Bowen'))
        $completed = @{ value = @(
                @{ pullRequestId = 36; title = 'Fix rounding'; closedDate = '2026-01-05T10:00:00Z'; createdBy = @{ displayName = 'Alex Wilber' }; lastMergeCommit = @{ commitId = $mainHead } }
                @{ pullRequestId = 35; title = 'Add shipment form'; closedDate = '2026-01-04T10:00:00Z'; createdBy = @{ displayName = 'Alex Wilber' }; lastMergeCommit = @{ commitId = 'c' * 40 } }
                @{ pullRequestId = 30; title = 'Old change'; closedDate = '2025-12-01T10:00:00Z'; createdBy = @{ displayName = 'Lee Gu' }; lastMergeCommit = @{ commitId = 'e' * 40 } }
            ) }
        $routes = @(
            @{ Match = '*/_apis/git/repositories/*/refs'; Query = '*filter=heads/main&*'; Answer = @{ value = @(@{ name = 'refs/heads/main-old'; objectId = 'f' * 40 }, @{ name = 'refs/heads/main'; objectId = $mainHead }) } }
            @{ Match = '*/_apis/git/repositories/*/refs'; Query = '*filter=heads/release&*'; Answer = @{ value = @(@{ name = 'refs/heads/release'; objectId = $releaseHead }) } }
            @{ Match = '*/_apis/git/repositories/*/commits'; Query = '*itemVersion.version=release&*compareVersion.version=main&*'; Answer = @{ value = $onlyMain } }
            @{ Match = '*/_apis/git/repositories/*/commits'; Query = '*itemVersion.version=main&*compareVersion.version=release&*'; Answer = @{ value = $onlyRelease } }
            @{ Match = '*/_apis/git/pullrequests'; Query = '*status=completed*'; Answer = $completed }
            @{ Match = '*/_apis/git/pullrequests'; Query = '*status=active*'; Answer = @{ value = @(
                        @{ pullRequestId = 41; sourceRefName = 'refs/heads/main'; targetRefName = 'refs/heads/release' }
                        @{ pullRequestId = 42; sourceRefName = 'refs/heads/promote/36'; targetRefName = 'refs/heads/release' }) } }
            @{ Match = '*/_apis/git/repositories/*/refs'; Answer = @{ value = @() } }
            @{ Match = '*/_apis/git/repositories'; Answer = $repositories }
        )
    }

    It 'lists the commits and pull requests whose commit ID is not in the target, and says if the same title is there' {
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoBranchDifference -Session $session -Source main -Target 'refs/heads/release' }
        $result.Repository, $result.Source, $result.Target | Should -Be @('Contoso', 'main', 'release')
        $result.SourceHead, $result.TargetHead | Should -Be @('aaaaaaaa', 'bbbbbbbb')
        $result.OnlyInSource, $result.OnlyInTarget, $result.OpenPullRequests | Should -Be @(3, 1, '41')
        $commits = @($result.Rows | Where-Object Kind -EQ 'Commit')
        @($commits | ForEach-Object { "$($_.Id) PR $($_.PullRequest): $($_.Title)" }) | Should -Be @(
            'aaaaaaaa PR 36: Merged PR 36: Fix rounding', 'cccccccc PR 35: Merged PR 35: Add shipment form', 'dddddddd PR : Update pipeline')
        $commits[0].Finding | Should -Be 'commit ID not in release; same title not found there'
        $commits[1].Finding | Should -Be 'commit ID not in release; same title found there (bbbbbbbb)'
        $commits[2].Finding | Should -Be 'commit ID not in release; same title not found there'
        $pulls = @($result.Rows | Where-Object Kind -EQ 'PullRequest')
        @($pulls | ForEach-Object { "$($_.Id): $($_.Title) / $($_.Finding)" }) | Should -Be @(
            '36: Fix rounding / commit ID not in release; same title not found there', '35: Add shipment form / commit ID not in release; same title found there (bbbbbbbb)')
        $result.Note | Should -BeLike '*squash*cherry-pick*'
        ($result | ConvertTo-Json -Depth 8) | Should -Not -Match '(?i)not (yet )?merged|is missing'
        @($result.Incomplete).Count | Should -Be 0
    }

    It 'stops when the answers don''t prove which branch a commit is in: <Case>' -ForEach @(
        @{ Case = 'the head of the target is in the list for the source'; Change = { $onlyMain[1].commitId = $releaseHead } }
        @{ Case = 'the head of the source is in the list for the target'; Change = { $onlyRelease[0].commitId = $mainHead } }
        @{ Case = 'the head of the source isn''t in its own list'; Change = { $onlyMain[0].commitId = '9' * 40 } }
        @{ Case = 'no commits on either side, but the heads differ'; Change = { $routes[2].Answer = @{ value = @() }; $routes[3].Answer = @{ value = @() } } }
    ) {
        & $Change
        Set-TestService $routes
        Invoke-InSession { param($session)
            { Get-AdoBranchDifference -Session $session -Source main -Target release } | Should -Throw -ExpectedMessage '*direction*not*confirmed*Nothing is shown*'
        }
    }

    It 'says when the source has no commit of its own, and when both branches are at the same commit' {
        $routes[2].Answer = @{ value = @() }
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoBranchDifference -Session $session -Source main -Target release }
        $result.OnlyInSource, $result.OnlyInTarget | Should -Be @(0, 1)
        @($result.Rows).Count | Should -Be 0
        $result.Note | Should -BeLike 'Every commit of main is in release*'
        $routes[3].Answer = @{ value = @() }
        $routes[1].Answer.value[0].objectId = $mainHead
        Set-TestService $routes
        $same = Invoke-InSession { param($session) Get-AdoBranchDifference -Session $session -Source main -Target release }
        $same.Note | Should -BeLike 'main and release are at the same commit*'
    }

    It 'says that there are more commits than it shows, and that not every title was compared' {
        $routes[2].Answer = @{ value = @($onlyMain) }
        $routes[3].Answer = @{ value = @($onlyRelease) + @(1..200 | ForEach-Object { & $commit ('{0:x40}' -f $_) "Change $_" }) }
        Set-TestService $routes
        $result = Invoke-InSession { param($session) Get-AdoBranchDifference -Session $session -Source main -Target release -Top 2 }
        $result.OnlyInSource, $result.OnlyInTarget | Should -Be @('2 or more', '200 or more')
        @($result.Rows | Where-Object Kind -EQ 'Commit').Count | Should -Be 2
        @($result.Rows)[0].Finding | Should -Be 'commit ID not in release; same title not found in the 200 newest commits that are only there'
        [uri]::UnescapeDataString(@($global:PrTest.Uris | Where-Object AbsolutePath -Like '*/commits')[0].Query) | Should -BeLike '*searchCriteria.$top=3&*'
    }

    It 'still shows the commits when the pull requests can''t be read' {
        Set-TestService (@(@{ Match = '*/_apis/git/pullrequests'; Answer = 403 }) + $routes)
        $result = Invoke-InSession { param($session) Get-AdoBranchDifference -Session $session -Source main -Target release }
        @($result.Rows | Where-Object Kind -EQ 'Commit').Count | Should -Be 3
        @($result.Rows | Where-Object Kind -EQ 'Commit')[0].PullRequest | Should -Be 'not read'
        $result.OpenPullRequests | Should -Be 'not read'
        @($result.Incomplete) -join ' ' | Should -BeLike '*pull requests*not read*'
    }

    It 'stops with <Expected> when <Case>' -ForEach @(
        @{ Case = 'a branch doesn''t exist'; Source = 'main'; Target = 'release/none'; Repository = ''; Expected = 'not-found'; Message = '*release/none*not found*' }
        @{ Case = 'the repository doesn''t exist'; Source = 'main'; Target = 'release'; Repository = 'Fabrikam'; Expected = 'not-found'; Message = '*Fabrikam*Contoso*' }
        @{ Case = 'both branches are the same'; Source = 'main'; Target = 'refs/heads/main'; Repository = ''; Expected = 'config-error'; Message = '*same branch*' }
        @{ Case = 'a branch name has other characters'; Source = 'main'; Target = 'release&x=1'; Repository = ''; Expected = 'config-error'; Message = '*Nothing was sent*' }
    ) {
        Set-TestService $routes
        $failure = Invoke-InSession { param($session)
            try { $null = Get-AdoBranchDifference -Session $session -Source $Source -Target $Target -Repository $Repository; $null } catch { $_ }
        }
        Get-D365ErrorStatus -ErrorRecord $failure | Should -Be $Expected
        $failure.Exception.Message | Should -BeLike $Message
    }

    It 'asks for the repository when the project has several' {
        $routes[-1].Answer = @{ value = @($repositories.value[0], @{ id = '00000000-0000-0000-0000-00000000000c'; name = 'Fabrikam' }) }
        Set-TestService $routes
        Invoke-InSession { param($session)
            { Get-AdoBranchDifference -Session $session -Source main -Target release } | Should -Throw -ExpectedMessage '*several Git repositories: Contoso, Fabrikam*'
        }
    }
}
