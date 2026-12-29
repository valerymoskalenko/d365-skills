#Requires -Version 7.4
<#
    AdoPullRequest - reads the pull requests of one Azure DevOps project, and what is in one Git branch and not in
    another, for the builds-and-releases skill. Read-only. Import D365Skills.psm1 and AdoRun.psm1 first: every request is in
    the fixed list of AdoRun.psm1 and goes through Invoke-AdoPipelineRead.

    A preview, or not in Microsoft's documentation, so read with care and said in the skill:
    - Policy evaluations (policy/evaluations) are a preview API. The settings and the context of a policy have no
      documented form: only a few values are read from them, and a missing one is left out.
    - Commits - Get Commits documents itemVersion and compareVersion, but not what the pair returns. This module
      asks both directions and checks each answer against the heads of the two branches (git/refs). If they don't
      fit, it stops.
    - Azure DevOps proposes "Merged PR <number>: <title>" as the message of a completed pull request. The number
      is left out when titles are compared.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
# https://learn.microsoft.com/rest/api/azure/devops/git/pull-requests/get-pull-request-by-id (IdentityRefWithVote)
$script:VoteNames = @{ '10' = 'approved'; '5' = 'approved with suggestions'; '0' = 'no vote'; '-5' = 'waiting for author'; '-10' = 'rejected' }

function ConvertTo-BranchName {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name, [Parameter(Mandatory)][string]$Label)
    $branch = $Name.Trim() -replace '\Arefs/heads/', ''
    if ($branch -notmatch '\A(?!/)(?!.*\.\.)(?!.*/\z)[A-Za-z0-9._/-]{1,240}\z') {
        throw (New-D365Error -Status 'config-error' -Message "-$Label '$(Get-SafeText -Text $Name -MaxLength 80)' isn't a branch name that this script accepts. Nothing was sent.")
    }
    return $branch
}

function Get-AdoRepository {
    <#
    .SYNOPSIS
        The Git repository with this name, or the only one of the project. Its ID goes into the requests, so a name
        with dots or spaces works.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Name)
    $items = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read Repositories) -Name 'value' -What 'the Git repositories')
    $names = @($items | ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 80 }) -join ', '
    if ($items.Count -eq 0) {
        throw (New-D365Error -Status 'not-found' -Message "No Git repository was found in this project. It may use TFVC, or this account can't see its repositories.")
    }
    if ($Name) {
        $chosen = @($items | Where-Object { [string](Get-AdoValue -Item $_ -Path 'name') -eq $Name.Trim() })
        if ($chosen.Count -eq 0) {
            throw (New-D365Error -Status 'not-found' -Message "This account can't find a Git repository named '$(Get-SafeText -Text $Name -MaxLength 80)'. It can see: $names.")
        }
    } elseif ($items.Count -gt 1) {
        throw (New-D365Error -Status 'config-error' -Message "This project has several Git repositories: $names. Use -Repository with one of them.")
    } else { $chosen = $items }
    $id = [string](Get-AdoValue -Item $chosen[0] -Path 'id')
    if ($id -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned a repository without a valid ID. Nothing is shown.') }
    return [pscustomobject]@{ Id = $id; Name = Get-AdoText -Value (Get-AdoValue -Item $chosen[0] -Path 'name') -MaxLength 80 }
}

function Get-VoteName {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Vote)
    $text = [string]$Vote
    if (-not $text) { return 'no vote' }
    return $script:VoteNames.ContainsKey($text) ? $script:VoteNames[$text] : "vote $(Get-SafeText -Text $text -MaxLength 10)"
}

function ConvertTo-PullRequestRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Item)
    $reviewers = @(Get-AdoValue -Item $Item -Path 'reviewers' | Where-Object { $_ -is [System.Collections.IDictionary] })
    $votes = foreach ($name in 'approved', 'approved with suggestions', 'waiting for author', 'rejected', 'no vote') {
        $count = @($reviewers | Where-Object { (Get-VoteName -Vote (Get-AdoValue -Item $_ -Path 'vote')) -eq $name }).Count
        if ($count) { "$name $count" }
    }
    $setBy = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'autoCompleteSetBy', 'displayName') -MaxLength 80
    return [pscustomobject]@{
        Id           = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'pullRequestId')
        Title        = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'title') -MaxLength 150
        Status       = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'status') -MaxLength 30
        Draft        = (Get-AdoValue -Item $Item -Path 'isDraft') -eq $true ? 'yes' : 'no'
        Repository   = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'repository', 'name') -MaxLength 80
        Source       = (Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'sourceRefName') -MaxLength 250) -replace '\Arefs/heads/', ''
        Target       = (Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'targetRefName') -MaxLength 250) -replace '\Arefs/heads/', ''
        CreatedBy    = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'createdBy', 'displayName') -MaxLength 80
        Created      = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'creationDate') -IsDate
        Closed       = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'closedDate') -IsDate
        MergeStatus  = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'mergeStatus') -MaxLength 30
        Votes        = @($votes) -join ', '
        AutoComplete = $setBy ? "set by $setBy" : 'no'
    }
}

function Get-AdoPullRequestList {
    <#
    .SYNOPSIS
        Pull requests of the project, with the votes of their reviewers. Read-only.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [ValidateSet('active', 'completed', 'abandoned', 'all')][string]$Status = 'active',
        [string]$TargetBranch,
        [string]$Repository,
        [ValidateRange(1, 100)][int]$Top = 20
    )
    $values = @{ Status = $Status; Top = $Top + 1 }
    if ($TargetBranch) { $values.TargetRef = "refs/heads/$(ConvertTo-BranchName -Name $TargetBranch -Label 'TargetBranch')" }
    if ($Repository) { $values.RepositoryId = (Get-AdoRepository -Session $Session -Name $Repository).Id }
    $items = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read PullRequests -Value $values) -Name 'value' -What 'the pull requests')
    return [pscustomobject]@{ Rows = @($items | Select-Object -First $Top | ForEach-Object { ConvertTo-PullRequestRow -Item $_ }); HasMore = $items.Count -gt $Top }
}

function Get-AdoPullRequest {
    <#
    .SYNOPSIS
        One pull request: reviewers and votes, policies, linked work items, and what blocks its completion. Read-only.
    .DESCRIPTION
        Blockers has, for an active pull request: a draft, a merge that has conflicts or failed, a required reviewer
        who hasn't approved, a vote against it, and each required policy that isn't fulfilled. The policies come from
        a preview API. PoliciesRead is 'yes', 'in part', '0 evaluations' or 'not read'. If they were not read, the
        last blocker says so, and Conclusion never says that nothing blocks.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$PullRequestId)
    $item = Invoke-AdoPipelineRead -Session $Session -Read PullRequest -Value @{ PullRequestId = $PullRequestId }
    if ($item -isnot [System.Collections.IDictionary] -or -not $item.Contains('pullRequestId')) {
        throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned an unexpected answer for the pull request. Nothing is shown.')
    }
    $row = ConvertTo-PullRequestRow -Item $item
    $isOpen = $row.Status -eq 'active'
    $rows = [System.Collections.Generic.List[object]]::new()
    $blockers = [System.Collections.Generic.List[string]]::new()
    $incomplete = [System.Collections.Generic.List[string]]::new()

    if ($row.Draft -eq 'yes') { $blockers.Add('It is a draft') }
    $mergeFailure = Get-MaskedText -Value (Get-AdoValue -Item $item -Path 'mergeFailureMessage') -MaxLength 200
    if (-not $mergeFailure) { $mergeFailure = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'mergeFailureType') -MaxLength 30 }
    switch ($row.MergeStatus) {
        'conflicts' { $blockers.Add("Merge conflicts with $($row.Target): the conflicts must be resolved in the source branch") }
        'failure' { $blockers.Add("The merge with $($row.Target) failed: $mergeFailure") }
        'rejectedByPolicy' { $blockers.Add("The merge with $($row.Target) was rejected by a policy") }
        'queued' { $blockers.Add("The merge with $($row.Target) is still being checked") }
        'succeeded' { }
        default { $blockers.Add("The result of the merge check with $($row.Target) is not known ($($row.MergeStatus ? $row.MergeStatus : 'not in the answer')), so there can be conflicts") }
    }
    if (-not $item.Contains('reviewers')) { $blockers.Add('The reviewers are not in the answer, so a required vote can be missing') }
    foreach ($reviewer in @(Get-AdoValue -Item $item -Path 'reviewers' | Where-Object { $_ -is [System.Collections.IDictionary] })) {
        $name = Get-AdoText -Value (Get-AdoValue -Item $reviewer -Path 'displayName') -MaxLength 80
        $vote = Get-VoteName -Vote (Get-AdoValue -Item $reviewer -Path 'vote')
        $isRequired = (Get-AdoValue -Item $reviewer -Path 'isRequired') -eq $true
        $declined = (Get-AdoValue -Item $reviewer -Path 'hasDeclined') -eq $true ? 'declined' : ''
        $rows.Add([pscustomobject]@{ Kind = 'Reviewer'; Name = $name; State = $vote; Required = $isRequired ? 'yes' : 'no'; Detail = $declined })
        if ($isRequired -and $vote -notin 'approved', 'approved with suggestions') {
            $blockers.Add("Required reviewer ${name}: $(@($vote, $declined).Where({ $_ }) -join ', ')")
        } elseif ($vote -in 'waiting for author', 'rejected') {
            $blockers.Add("$name voted `"$vote`": this blocks if the branch has a policy for reviewers")
        }
    }

    # Policies: https://learn.microsoft.com/rest/api/azure/devops/policy/evaluations/list (a preview API)
    $policiesRead = 'not read'
    $projectId = [string](Get-AdoValue -Item $item -Path 'repository', 'project', 'id')
    if ($projectId -notmatch $script:GuidPattern) { $incomplete.Add('The policies were not read: the answer has no project ID.') }
    else {
        try {
            $answer = Invoke-AdoPipelineRead -Session $Session -Read PolicyEvaluations -Value @{ ArtifactId = "vstfs:///CodeReview/CodeReviewId/$projectId/$PullRequestId" }
            $evaluations = @(Get-AdoList -Answer $answer -Name 'value' -What 'the policies of the pull request')
            $policies = foreach ($evaluation in ($evaluations | Select-Object -First 100)) {
                $status = [string](Get-AdoValue -Item $evaluation -Path 'status')
                $configuration = Get-AdoValue -Item $evaluation -Path 'configuration'
                if ($status -cnotin 'queued', 'running', 'approved', 'rejected', 'notApplicable', 'broken' -or
                    (Get-AdoValue -Item $configuration -Path 'isBlocking') -isnot [bool]) {
                    throw (New-D365Error -Status 'failed' -Message 'A policy evaluation has another form than the documentation describes.')
                }
                $name = Get-AdoText -Value (Get-AdoValue -Item $configuration -Path 'type', 'displayName') -MaxLength 80
                $own = Get-AdoText -Value (Get-AdoValue -Item $configuration -Path 'settings', 'displayName') -MaxLength 80
                $needed = Get-AdoText -Value (Get-AdoValue -Item $configuration -Path 'settings', 'minimumApproverCount') -MaxLength 5
                $buildId = Get-AdoText -Value (Get-AdoValue -Item $evaluation -Path 'context', 'buildId') -MaxLength 12
                [pscustomobject]@{
                    Kind = 'Policy'; Name = $own ? "${name}: $own" : $name; State = $status
                    Required = (Get-AdoValue -Item $configuration -Path 'isBlocking') -eq $true ? 'yes' : 'no'
                    Detail = @($(if ($needed) { "approvals needed: $needed" }), $(if ($buildId -match '\A[0-9]+\z') { "build ID $buildId" })).Where({ $_ }) -join ', '
                }
            }
            foreach ($policy in @($policies)) {
                $rows.Add($policy)
                if ($policy.Required -eq 'yes' -and $policy.State -in 'queued', 'running', 'rejected', 'broken') {
                    $blockers.Add("Policy `"$($policy.Name)`" is $($policy.State)$($policy.Detail ? " ($($policy.Detail))" : '')")
                }
            }
            $policiesRead = $evaluations.Count -eq 0 ? '0 evaluations' : ($evaluations.Count -gt 100 ? 'in part' : 'yes')
            if ($policiesRead -eq 'in part') { $incomplete.Add('The pull request has more than 100 policy evaluations: only the first 100 were read.') }
        } catch { $incomplete.Add("The policies were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }
    }
    if ($policiesRead -in 'not read', 'in part') {
        $blockers.Add("The policies were not read$($policiesRead -eq 'in part' ? ' completely' : ''), so more can block this pull request")
    }

    $workItems = 'not read'
    $repositoryId = [string](Get-AdoValue -Item $item -Path 'repository', 'id')
    try {
        if ($repositoryId -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'failed' -Message 'The answer has no repository ID.') }
        $answer = Invoke-AdoPipelineRead -Session $Session -Read PullRequestWorkItems -Value @{ RepositoryId = $repositoryId; PullRequestId = $PullRequestId }
        $ids = @(Get-AdoList -Answer $answer -Name 'value' -What 'the work items of the pull request' |
                ForEach-Object { [string](Get-AdoValue -Item $_ -Path 'id') } | Where-Object { $_ -match '\A[0-9]{1,10}\z' })
        $workItems = $ids.Count ? ($ids -join ', ') : 'none'
    } catch { $incomplete.Add("The linked work items were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }

    if (-not $isOpen) { $blockers.Clear() }
    $conclusion = if (-not $isOpen) { "This pull request is $($row.Status), so nothing waits for completion." }
    elseif ($blockers.Count) { 'See Blockers: each line blocks completion, or can block it.' }
    elseif ($policiesRead -eq 'yes') { 'Nothing blocks completion in what Azure DevOps returned: no conflict, no missing required vote, and every required policy is fulfilled.' }
    else { 'No blocker was found in the pull request itself. Azure DevOps returned 0 policy evaluations: either no branch policy applies to it, or the preview API returned nothing.' }
    $details = [ordered]@{}
    foreach ($property in $row.PSObject.Properties) { $details[$property.Name] = $property.Value }
    $details.MergeStrategy = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'completionOptions', 'mergeStrategy') -MaxLength 30
    $details.Description = Get-MaskedText -Value (Get-AdoValue -Item $item -Path 'description') -MaxLength 300
    return [pscustomobject]@{
        PullRequest = [pscustomobject]$details; Rows = $rows.ToArray(); Blockers = $blockers.ToArray(); Conclusion = $conclusion
        PoliciesRead = $policiesRead; WorkItems = $workItems; Incomplete = $incomplete.ToArray()
    }
}

function Get-AdoBranchDifference {
    <#
    .SYNOPSIS
        The commits and completed pull requests of -Source whose commit ID is not in -Target. Read-only.
    .DESCRIPTION
        A commit ID that is not in the target doesn't prove that the change is not there: after a squash merge or a
        cherry-pick, the same change has another commit ID. So each row has a Finding: "commit ID not in <target>",
        and whether a commit that is only in the target has the same title. The function never decides that a
        change is in the target or not.
        It stops when the answers don't fit the heads of the two branches, because then the direction of the
        comparison is not proven. Titles are compared with the 200 newest commits that are only in the target, and
        pull requests are found among the 200 newest completed ones into the source.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target,
        [string]$Repository,
        [ValidateRange(1, 200)][int]$Top = 50
    )
    $sourceName = ConvertTo-BranchName -Name $Source -Label 'Source'
    $targetName = ConvertTo-BranchName -Name $Target -Label 'Target'
    if ($sourceName -ceq $targetName) { throw (New-D365Error -Status 'config-error' -Message 'Source and target are the same branch. Nothing was sent.') }
    $repo = Get-AdoRepository -Session $Session -Name $Repository
    $incomplete = [System.Collections.Generic.List[string]]::new()
    $head = {
        param([string]$Branch)
        $answer = Invoke-AdoPipelineRead -Session $Session -Read Refs -Value @{ RepositoryId = $repo.Id; Ref = "heads/$Branch" }
        $found = @(Get-AdoList -Answer $answer -Name 'value' -What 'the branches' | Where-Object { [string](Get-AdoValue -Item $_ -Path 'name') -ceq "refs/heads/$Branch" })
        $id = $found.Count ? [string](Get-AdoValue -Item $found[0] -Path 'objectId') : ''
        if ($id -notmatch '\A[0-9a-f]{40}\z') {
            throw (New-D365Error -Status 'not-found' -Message "The branch '$Branch' was not found in the repository $($repo.Name). Branch names are case-sensitive.")
        }
        return $id
    }
    $sourceHead = & $head $sourceName
    $targetHead = & $head $targetName
    $read = {
        param([string]$In, [string]$Without, [int]$Count)
        $answer = Invoke-AdoPipelineRead -Session $Session -Read Commits -Value @{ RepositoryId = $repo.Id; In = $In; Without = $Without; Top = $Count }
        Get-AdoList -Answer $answer -Name 'value' -What 'the commits'
    }
    $onlySource = @(& $read $sourceName $targetName ($Top + 1))
    $onlyTarget = @(& $read $targetName $sourceName 201)
    $sourceIds = @($onlySource | ForEach-Object { [string](Get-AdoValue -Item $_ -Path 'commitId') })
    $targetIds = @($onlyTarget | ForEach-Object { [string](Get-AdoValue -Item $_ -Path 'commitId') })
    $sourceCut = $onlySource.Count -gt $Top
    $targetCut = $onlyTarget.Count -gt 200
    # A list that isn't empty has the head of its own branch, and never the head of the other one.
    $proven = $sourceIds -cnotcontains $targetHead -and $targetIds -cnotcontains $sourceHead -and
    ($sourceIds.Count -eq 0 -or $sourceCut -or $sourceIds -ccontains $sourceHead) -and
    ($targetIds.Count -eq 0 -or $targetCut -or $targetIds -ccontains $targetHead) -and
    ($sourceIds.Count + $targetIds.Count -gt 0 -or $sourceHead -eq $targetHead)
    if (-not $proven) {
        throw (New-D365Error -Status 'failed' -Message (
                'The commits that Azure DevOps returned don''t fit the heads of the two branches, so the direction of the comparison is not confirmed. Nothing is shown.'))
    }

    $titleOf = { param($Item) Get-SafeText -MaxLength 150 -Text (([string](Get-AdoValue -Item $Item -Path 'comment') -split '\r?\n')[0]) }
    $targetTitles = @{}
    foreach ($item in ($onlyTarget | Select-Object -First 200)) {
        $key = (& $titleOf $item) -replace '\AMerged PR [0-9]+: ', ''
        if ($key -and -not $targetTitles.ContainsKey($key)) { $targetTitles[$key] = ConvertTo-AdoShortId -Id (Get-AdoValue -Item $item -Path 'commitId') }
    }
    $findingOf = {
        param([string]$Title)
        $key = $Title -replace '\AMerged PR [0-9]+: ', ''
        if ($key -and $targetTitles.ContainsKey($key)) { return "commit ID not in $targetName; same title found there ($($targetTitles[$key]))" }
        if ($targetCut) { return "commit ID not in $targetName; same title not found in the 200 newest commits that are only there" }
        return "commit ID not in $targetName; same title not found there"
    }

    $pullRequestOf = @{}
    $pullRequestsRead = $true
    $open = 'not read'
    try {
        $filter = @{ Status = 'completed'; TargetRef = "refs/heads/$sourceName"; RepositoryId = $repo.Id; Top = 201 }
        $completed = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read PullRequests -Value $filter) -Name 'value' -What 'the completed pull requests')
        foreach ($pullRequest in $completed) {
            $merge = [string](Get-AdoValue -Item $pullRequest -Path 'lastMergeCommit', 'commitId')
            if ($merge -and $sourceIds -ccontains $merge) { $pullRequestOf[$merge] = $pullRequest }
        }
        if ($completed.Count -gt 200) { $incomplete.Add("Only the 200 newest completed pull requests into $sourceName were compared with the commits.") }
        $filter = @{ Status = 'active'; TargetRef = "refs/heads/$targetName"; RepositoryId = $repo.Id; Top = 101 }
        $active = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read PullRequests -Value $filter) -Name 'value' -What 'the active pull requests')
        $ids = @($active | Where-Object { [string](Get-AdoValue -Item $_ -Path 'sourceRefName') -ceq "refs/heads/$sourceName" } |
                ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'pullRequestId') })
        $open = $ids.Count ? ($ids -join ', ') : 'none'
    } catch {
        $pullRequestsRead = $false
        $open = 'not read'
        $incomplete.Add("The pull requests were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
    }

    $shown = @($onlySource | Select-Object -First $Top)
    $commitRows = foreach ($item in $shown) {
        $id = [string](Get-AdoValue -Item $item -Path 'commitId')
        $title = & $titleOf $item
        [pscustomobject]@{
            Kind = 'Commit'; Id = ConvertTo-AdoShortId -Id $id; Date = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'author', 'date') -IsDate
            Author = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'author', 'name') -MaxLength 80; Title = $title
            PullRequest = -not $pullRequestsRead ? 'not read' : ($pullRequestOf.ContainsKey($id) ? (Get-AdoText -Value (Get-AdoValue -Item $pullRequestOf[$id] -Path 'pullRequestId')) : '')
            Finding = & $findingOf $title
        }
    }
    $pullRequestRows = foreach ($item in $shown) {
        $id = [string](Get-AdoValue -Item $item -Path 'commitId')
        if (-not $pullRequestOf.ContainsKey($id)) { continue }
        $pullRequest = $pullRequestOf[$id]
        [pscustomobject]@{
            Kind = 'PullRequest'; Id = Get-AdoText -Value (Get-AdoValue -Item $pullRequest -Path 'pullRequestId')
            Date = Get-AdoText -Value (Get-AdoValue -Item $pullRequest -Path 'closedDate') -IsDate
            Author = Get-AdoText -Value (Get-AdoValue -Item $pullRequest -Path 'createdBy', 'displayName') -MaxLength 80
            Title = Get-AdoText -Value (Get-AdoValue -Item $pullRequest -Path 'title') -MaxLength 150; PullRequest = ''
            Finding = & $findingOf (& $titleOf $item)
        }
    }
    $note = if ($sourceIds.Count + $targetIds.Count -eq 0) { "$sourceName and $targetName are at the same commit." }
    elseif ($sourceIds.Count -eq 0) { "Every commit of $sourceName is in $targetName." }
    else {
        "A commit ID that is not in $targetName doesn't prove that its change isn't there: after a squash merge or a cherry-pick, the same change has " +
        "another commit ID. 'same title found there' names a commit that is only in $targetName and has the same title. Compare the two before you answer."
    }
    return [pscustomobject]@{
        Repository = $repo.Name; Source = $sourceName; Target = $targetName
        SourceHead = ConvertTo-AdoShortId -Id $sourceHead; TargetHead = ConvertTo-AdoShortId -Id $targetHead
        OnlyInSource = $sourceCut ? "$Top or more" : $onlySource.Count; OnlyInTarget = $targetCut ? '200 or more' : $onlyTarget.Count
        OpenPullRequests = $open; Rows = @($commitRows) + @($pullRequestRows); Note = $note; Incomplete = $incomplete.ToArray()
    }
}

Export-ModuleMember -Function 'Get-AdoRepository', 'Get-AdoPullRequestList', 'Get-AdoPullRequest', 'Get-AdoBranchDifference'
