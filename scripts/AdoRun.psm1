#Requires -Version 7.4
<#
    AdoRun - reads one run of an Azure DevOps pipeline (a YAML run or a classic build) and finds the real error in the
    log of a failed task, for the builds-and-releases skill. Read-only. Import D365Skills.psm1 first.

    Every request of this module, AdoPullRequest.psm1 and AdoDeploymentMap.psm1 is in the fixed list below and goes
    through Invoke-AdoPipelineRead: GET only, checked values, no free address. It sends with Invoke-AdoRead and
    Invoke-AdoReleaseRead of D365Skills.psm1.

    Never shown: variables, variable groups, task inputs and links from the answers. Shown, with values that look
    like secrets replaced by (hidden): the parameters of a run, messages, and the lines of a log that matter.

    Not in Microsoft's documentation, so read with care, and said in the skill:
    - The record types 'Checkpoint', 'Checkpoint.Approval' and so on in a timeline, and that the ID of a
      'Checkpoint.Approval' record is the ID of the approval.
    - The form of a log that is asked for as JSON: the documentation names only the media type. This module accepts
      only an object with a 'value' list of lines.
    - Whether startLine and endLine count from 0 or from 1, so a line number can be one off.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region The fixed list of reads

$script:AdoGuid = '[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}'
# What a value may look like. Every value is checked with its pattern, and then escaped.
$script:AdoValueKinds = @{
    Number   = '\A[1-9][0-9]{0,9}\z'
    Guid     = "\A$($script:AdoGuid)\z"
    GuidList = "\A$($script:AdoGuid)(,$($script:AdoGuid)){0,19}\z"
    Date     = '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z'
    Status   = '\A(active|completed|abandoned|all)\z'
    Ref      = '\A(?!/)(?!.*\.\.)(?!.*/\z)[A-Za-z0-9._/-]{1,250}\z'   # a branch or another Git ref
    Text     = '\A[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]{1,400}\z'                # text from an earlier answer
    Artifact = "\Avstfs:///CodeReview/CodeReviewId/$($script:AdoGuid)/[1-9][0-9]{0,9}\z"
}
$script:AdoValueNames = @{
    BuildId = 'Number'; LogId = 'Number'; StartLine = 'Number'; EndLine = 'Number'; DefinitionId = 'Number'; Top = 'Number'
    FromBuildId = 'Number'; ToBuildId = 'Number'; EnvironmentId = 'Number'; PullRequestId = 'Number'
    RepositoryId = 'Guid'; ApprovalIds = 'GuidList'; MaxTime = 'Date'; Status = 'Status'; Branch = 'Text'
    Ref = 'Ref'; TargetRef = 'Ref'; In = 'Ref'; Without = 'Ref'; ArtifactId = 'Artifact'
}
# Path and query of each read. A query part that starts with ? is left out when its value isn't given.
# Release = the classic release service (vsrm.dev.azure.com). The pages are below
# https://learn.microsoft.com/rest/api/azure/devops/
$script:AdoReads = @{
    Build                = @{ Path = 'build/builds/{BuildId}' }                    # build/builds/get
    Timeline             = @{ Path = 'build/builds/{BuildId}/timeline' }           # build/timeline/get
    LogList              = @{ Path = 'build/builds/{BuildId}/logs' }               # build/builds/get-build-logs
    LogLines             = @{ Path = 'build/builds/{BuildId}/logs/{LogId}'; Query = 'startLine={StartLine}', 'endLine={EndLine}' }   # build/builds/get-build-log
    BuildsBefore         = @{ Path = 'build/builds'; Query = 'definitions={DefinitionId}', 'branchName={Branch}', 'statusFilter=completed',
        'queryOrder=finishTimeDescending', '?maxTime={MaxTime}', '$top={Top}'
    }                                                                              # build/builds/list
    RecentBuilds         = @{ Path = 'build/builds'; Query = 'definitions={DefinitionId}', 'queryOrder=queueTimeDescending', '$top={Top}' }
    ChangesBetween       = @{ Path = 'build/changes'; Query = 'fromBuildId={FromBuildId}', 'toBuildId={ToBuildId}', '$top={Top}' }   # build/builds/get-changes-between-builds
    BuildDefinition      = @{ Path = 'build/definitions/{DefinitionId}' }          # build/definitions/get
    Approvals            = @{ Path = 'pipelines/approvals'; Query = 'approvalIds={ApprovalIds}', '$expand=steps' }   # approvalsandchecks/approvals/query
    # A preview API: approvalsandchecks/check-configurations/list
    EnvironmentChecks    = @{ Path = 'pipelines/checks/configurations'; Query = 'resourceType=environment', 'resourceId={EnvironmentId}'; Version = '7.1-preview.1' }
    Environments         = @{ Path = 'distributedtask/environments'; Query = , '$top={Top}' }   # distributedtask/environments/list
    EnvironmentRecords   = @{ Path = 'distributedtask/environments/{EnvironmentId}/environmentdeploymentrecords'; Query = , 'top={Top}' }   # distributedtask/environmentdeployment-records/list
    Repositories         = @{ Path = 'git/repositories' }                          # git/repositories/list
    Refs                 = @{ Path = 'git/repositories/{RepositoryId}/refs'; Query = 'filter={Ref}', '$top=100' }   # git/refs/list
    Commits              = @{ Path = 'git/repositories/{RepositoryId}/commits'; Query = 'searchCriteria.itemVersion.version={Without}',
        'searchCriteria.itemVersion.versionType=branch', 'searchCriteria.compareVersion.version={In}',
        'searchCriteria.compareVersion.versionType=branch', 'searchCriteria.$top={Top}'
    }                                                                              # git/commits/get-commits
    PullRequests         = @{ Path = 'git/pullrequests'; Query = 'searchCriteria.status={Status}', '?searchCriteria.targetRefName={TargetRef}',
        '?searchCriteria.repositoryId={RepositoryId}', '$top={Top}'
    }                                                                              # git/pull-requests/get-pull-requests-by-project
    PullRequest          = @{ Path = 'git/pullrequests/{PullRequestId}' }          # git/pull-requests/get-pull-request-by-id
    PullRequestWorkItems = @{ Path = 'git/repositories/{RepositoryId}/pullRequests/{PullRequestId}/workitems' }   # git/pull-request-work-items/list
    # A preview API: policy/evaluations/list
    PolicyEvaluations    = @{ Path = 'policy/evaluations'; Query = 'artifactId={ArtifactId}', '$top=101'; Version = '7.1-preview.1' }
    ReleaseDefinitions   = @{ Release = $true; Path = 'definitions'; Query = '$expand=artifacts,environments,triggers', '$top={Top}' }   # release/definitions/list
    ReleaseDefinition    = @{ Release = $true; Path = 'definitions/{DefinitionId}' }   # release/definitions/get
    Deployments          = @{ Release = $true; Path = 'deployments'; Query = 'definitionId={DefinitionId}', 'latestAttemptsOnly=true',
        'queryOrder=descending', '$top={Top}'
    }                                                                              # release/deployments/list
    Releases             = @{ Release = $true; Path = 'releases'; Query = 'definitionId={DefinitionId}', '$expand=artifacts',
        'queryOrder=descending', '$top={Top}'
    }                                                                              # release/releases/list
}

function Invoke-AdoPipelineRead {
    <#
    .SYNOPSIS
        Sends one read of the fixed list above to the session's Azure DevOps project. GET only.
    .DESCRIPTION
        The caller gives the name of the read and its values, never an address. A read that isn't in the list, a
        value that is missing, has another form or isn't used by the read stops before anything is sent.
    .EXAMPLE
        Invoke-AdoPipelineRead -Session $session -Read Timeline -Value @{ BuildId = 42 }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Read,
        [hashtable]$Value = @{}
    )
    if (-not $script:AdoReads.ContainsKey($Read)) {
        throw (New-D365Error -Status 'config-error' -Message "'$(Get-SafeText -Text $Read -MaxLength 60)' isn't in this plugin's list of reads. Nothing was sent.")
    }
    $definition = $script:AdoReads[$Read]
    $used = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $fill = {
        param([string]$Template)
        $text = $Template
        foreach ($found in [regex]::Matches($Template, '\{(\w+)\}')) {
            $name = $found.Groups[1].Value
            $given = [string]$Value[$name]
            $pattern = [string]$script:AdoValueKinds[[string]$script:AdoValueNames[$name]]
            if (-not $pattern -or -not $Value.ContainsKey($name) -or $given -notmatch $pattern) {
                throw (New-D365Error -Status 'config-error' -Message "$name is missing or isn't valid for the read $Read. Nothing was sent.")
            }
            $null = $used.Add($name)
            $text = $text.Replace($found.Value, [uri]::EscapeDataString($given))
        }
        return $text
    }
    $path = & $fill $definition.Path
    $query = foreach ($part in @($definition['Query'] | Where-Object { $_ })) {
        if (-not $part.StartsWith('?')) { & $fill $part; continue }
        $name = [regex]::Match($part, '\{(\w+)\}').Groups[1].Value
        if ($Value.ContainsKey($name) -and [string]$Value[$name]) { & $fill $part.Substring(1) } else { $null = $used.Add($name) }
    }
    $extra = @($Value.Keys | Where-Object { -not $used.Contains([string]$_) })
    if ($extra.Count) {
        throw (New-D365Error -Status 'config-error' -Message "The read $Read has no value named $(Get-SafeText -Text ($extra -join ', ') -MaxLength 80). Nothing was sent.")
    }
    $version = $definition['Version'] ? $definition['Version'] : '7.1'
    $url = "${path}?$((@($query) + "api-version=$version") -join '&')"
    if ($definition['Release']) { return Invoke-AdoReleaseRead -Session $Session -RelativeUrl $url }
    return Invoke-AdoRead -Session $Session -RelativeUrl $url
}

#endregion

#region Shared helpers for the three modules

function ConvertTo-AdoShortId {
    <#
    .SYNOPSIS
        A commit ID is shown with its first 8 characters. A changeset number stays as it is.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Id)
    $text = Get-AdoText -Value $Id -MaxLength 60
    return $text -match '\A[0-9a-f]{40}\z' ? $text.Substring(0, 8) : $text
}

#endregion

#region One run

function Get-RunParameterText {
    # The parameters of a run as "name=value; ...". templateParameters are the parameters of a YAML pipeline;
    # 'parameters' is JSON text with the variables that were given when a classic build was started.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Build)
    $pairs = [System.Collections.Generic.List[string]]::new()
    $sources = @(Get-AdoValue -Item $Build -Path 'templateParameters')
    $classic = [string](Get-AdoValue -Item $Build -Path 'parameters')
    if ($classic.Trim()) {
        try { $sources += ConvertFrom-JsonText -Json $classic } catch { $pairs.Add('parameters=not readable') }
    }
    foreach ($source in $sources) {
        if ($source -isnot [System.Collections.IDictionary]) { continue }
        foreach ($key in $source.get_Keys()) {
            $name = Get-AdoText -Value $key -MaxLength 60
            $value = $source[$key]
            $text = if ($name -match '(?i)passw|pwd|secret|token|credential|connectionstring|key\z|\bpat\z|\bsas') { '(hidden)' }
            elseif ($value -is [System.Collections.IDictionary] -or $value -is [System.Collections.IList]) { '(a list or an object)' }
            else { Get-MaskedText -Value $value -MaxLength 100 }
            if ($pairs.Count -lt 30) { $pairs.Add("$name=$text") }
        }
    }
    return ($pairs -join '; ')
}

function ConvertTo-RunSummary {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Build)
    $started = ConvertTo-UtcDate -Value (Get-AdoValue -Item $Build -Path 'startTime')
    $finished = ConvertTo-UtcDate -Value (Get-AdoValue -Item $Build -Path 'finishTime')
    $hasBoth = $null -ne $started -and $null -ne $finished -and $started.Year -gt 1 -and $finished.Year -gt 1
    $repositoryType = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'repository', 'type') -MaxLength 30
    return [pscustomobject]@{
        Id           = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'id')
        Number       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'buildNumber')
        Pipeline     = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'definition', 'name')
        PipelineId   = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'definition', 'id')
        Status       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'status')
        Result       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'result')
        Reason       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'reason')
        Branch       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'sourceBranch')
        Commit       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'sourceVersion')
        Repository   = "$(Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'repository', 'name'))$($repositoryType ? " ($repositoryType)" : '')"
        RequestedFor = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'requestedFor', 'displayName')
        Queued       = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'queueTime') -IsDate
        Started      = Get-AdoText -Value $started -IsDate
        Finished     = Get-AdoText -Value $finished -IsDate
        Minutes      = $hasBoth ? [Math]::Round(($finished - $started).TotalMinutes, 1) : ''
        Parameters   = Get-RunParameterText -Build $Build
    }
}

function Read-RunRecord {
    # The run and the records of its timeline, in the order of the run, each with the names of the stage and job
    # above it. A run without a timeline gives a note, never an empty list that looks like "no steps".
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$BuildId)
    $build = Invoke-AdoPipelineRead -Session $Session -Read Build -Value @{ BuildId = $BuildId }
    if ($build -isnot [System.Collections.IDictionary] -or -not $build.Contains('id')) {
        throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned an unexpected answer for the run. Nothing is shown.')
    }
    $records = @()
    $note = ''
    try {
        $timeline = Invoke-AdoPipelineRead -Session $Session -Read Timeline -Value @{ BuildId = $BuildId }
        $records = @(Get-AdoList -Answer $timeline -Name 'records' -What 'the timeline of the run')
    } catch {
        # The run itself was read. Only "nothing there" is accepted here: any other problem stops the read.
        if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
        $note = 'This run has no timeline, so its stages, jobs and steps were not read. It may not have started, or it failed before it started.'
    }
    $byId = @{}
    $children = @{}
    foreach ($record in $records) { $id = [string](Get-AdoValue -Item $record -Path 'id'); if ($id) { $byId[$id] = $record } }
    foreach ($record in $records) {
        $parent = [string](Get-AdoValue -Item $record -Path 'parentId')
        $key = $parent -and $byId.ContainsKey($parent) ? $parent : ''
        if (-not $children.ContainsKey($key)) { $children[$key] = [System.Collections.Generic.List[object]]::new() }
        $children[$key].Add($record)
    }
    $ordered = [System.Collections.Generic.List[object]]::new()
    $stack = [System.Collections.Generic.Stack[object]]::new()
    $push = {
        # The records below one record, so that the first one is read first. Checks come before the jobs of their
        # stage, and an approval before the other checks.
        param([string]$Key)
        if (-not $children.ContainsKey($Key)) { return }
        $below = @($children[$Key] | Sort-Object -Property @{ Expression = { [string](Get-AdoValue -Item $_ -Path 'type') -notlike 'Checkpoint*' } },
            @{ Expression = { [string](Get-AdoValue -Item $_ -Path 'type') -ne 'Checkpoint.Approval' } },
            @{ Expression = { $order = Get-AdoValue -Item $_ -Path 'order'; $null -eq $order ? [double]::MaxValue : [double]$order } },
            @{ Expression = { [string](Get-AdoValue -Item $_ -Path 'name') } })
        for ($index = $below.Count - 1; $index -ge 0; $index--) { $stack.Push($below[$index]) }
    }
    & $push ''
    while ($stack.Count -gt 0 -and $ordered.Count -lt 20000) {
        $record = $stack.Pop()
        $ordered.Add($record)
        $id = [string](Get-AdoValue -Item $record -Path 'id')
        if ($id) { & $push $id }
    }
    $items = foreach ($record in $ordered) {
        $names = [System.Collections.Generic.List[string]]::new()
        $stage = ''
        $current = $record
        for ($depth = 0; $null -ne $current -and $depth -lt 8; $depth++) {
            $type = [string](Get-AdoValue -Item $current -Path 'type')
            $name = Get-AdoText -Value (Get-AdoValue -Item $current -Path 'name') -MaxLength 80
            if ($type -eq 'Stage' -and -not $stage) { $stage = $name }
            # A phase repeats the name of its job, and a run without stages has one stage named __default.
            if ($type -ne 'Phase' -and $type -notlike 'Checkpoint*' -and $name -ne '__default') { if ($name) { $names.Insert(0, $name) } }
            $parent = [string](Get-AdoValue -Item $current -Path 'parentId')
            $current = $parent -and $byId.ContainsKey($parent) ? $byId[$parent] : $null
        }
        [pscustomobject]@{
            Record = $record; Path = ($names -join ' > ') ? ($names -join ' > ') : 'The run'; Stage = $stage -and $stage -ne '__default' ? $stage : 'The run'
            Type = [string](Get-AdoValue -Item $record -Path 'type'); State = [string](Get-AdoValue -Item $record -Path 'state')
            Result = [string](Get-AdoValue -Item $record -Path 'result')
        }
    }
    return [pscustomobject]@{ Build = $build; Items = @($items); Note = $note }
}

function Hide-ToolPath {
    # Leaves out the folder of a build tool, so that the error is near the start of the line.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $part = $Text.Length -gt 8000 ? $Text.Substring(0, 8000) : $Text   # a very long line would take too long
    return $script:ToolPath.Replace($part, '')
}

function Get-RecordIssue {
    # The messages of a timeline record, as "type: message | ...", with secrets hidden.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Record, [string]$Type, [int]$Max = 3)
    $issues = @(Get-AdoValue -Item $Record -Path 'issues' | Where-Object { $_ -is [System.Collections.IDictionary] })
    if ($Type) { $issues = @($issues | Where-Object { [string]$_['type'] -eq $Type }) }
    $texts = @($issues | Select-Object -First $Max | ForEach-Object {
            $message = Get-MaskedText -Value (Hide-ToolPath -Text (Get-AdoValue -Item $_ -Path 'message')) -MaxLength 300
            $Type ? $message : "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'type') -MaxLength 20): $message"
        })
    if ($issues.Count -gt $Max) { $texts += "... and $($issues.Count - $Max) more" }
    return ($texts -join ' | ')
}

function Read-RunOnce {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$BuildId)
    $read = Read-RunRecord -Session $Session -BuildId $BuildId
    $run = ConvertTo-RunSummary -Build $read.Build
    $waiting = [System.Collections.Generic.List[string]]::new()
    $incomplete = [System.Collections.Generic.List[string]]::new()
    $needsPerson = $false
    if ($run.Status -in 'notStarted', 'postponed') { $waiting.Add('The run has not started yet') }
    elseif ($read.Note -and $run.Status -ne 'completed') {
        $waiting.Add('not read: the run has no timeline, so an approval or a check is not known')
        $incomplete.Add('The stages, approvals and checks were not read: the run has no timeline.')
    }

    # Approvals: the IDs come from the timeline, and the approvers from the approvals API.
    $open = @($read.Items | Where-Object { $_.Type -like 'Checkpoint.*' -and $_.State -ne 'completed' })
    $approvalIds = @($open | Where-Object Type -EQ 'Checkpoint.Approval' | ForEach-Object { [string](Get-AdoValue -Item $_.Record -Path 'id') } |
            Where-Object { $_ -match $script:AdoValueKinds.Guid } | Select-Object -First 20)
    $approvals = @{}
    if ($approvalIds.Count) {
        try {
            $answer = Invoke-AdoPipelineRead -Session $Session -Read Approvals -Value @{ ApprovalIds = $approvalIds -join ',' }
            foreach ($item in @(Get-AdoList -Answer $answer -Name 'value' -What 'the approvals')) {
                $approvals[[string](Get-AdoValue -Item $item -Path 'id')] = $item
            }
        } catch { $incomplete.Add("The approvals were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }
    }

    $rows = foreach ($item in $read.Items) {
        $record = $item.Record
        $kind = ''
        $detail = ''
        if ($item.Type -in 'Stage', 'Job') {
            $detail = Get-RecordIssue -Record $record
            # The one stage of a classic build has no name and says nothing more than the run itself.
            if ($detail -or $item.Path -ne 'The run') { $kind = $item.Type }
        }
        elseif ($item.Type -eq 'Task') {
            $detail = Get-RecordIssue -Record $record
            if ($detail -or $item.State -eq 'inProgress' -or $item.Result -in 'failed', 'canceled', 'abandoned', 'succeededWithIssues') { $kind = 'Task' }
        } elseif ($item.Type -eq 'Checkpoint.Approval' -and $item.State -ne 'completed') {
            $kind = 'Check'
            $needsPerson = $true
            $approval = $approvals[[string](Get-AdoValue -Item $record -Path 'id')]
            if ($approval) {
                $steps = @(Get-AdoValue -Item $approval -Path 'steps' | Where-Object { $null -ne $_ } | ForEach-Object {
                        "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'assignedApprover', 'displayName') -MaxLength 80) ($(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'status') -MaxLength 20))" })
                $detail = "approval $(Get-AdoText -Value (Get-AdoValue -Item $approval -Path 'status') -MaxLength 20)"
                $needed = Get-AdoText -Value (Get-AdoValue -Item $approval -Path 'minRequiredApprovers') -MaxLength 5
                if ($needed) { $detail += ", $needed needed" }
                $detail += $steps.Count ? ", from: $($steps -join ', ')" : ', and the answer names no approver'
                $instructions = Get-MaskedText -Value (Get-AdoValue -Item $approval -Path 'instructions') -MaxLength 200
                if ($instructions) { $detail += ". Instructions: $instructions" }
            } else {
                $detail = "approval $($item.State); the approvers were not read"
                if ($approvalIds.Count -and $incomplete.Count -eq 0) { $incomplete.Add("The approval of '$($item.Stage)' is not in the answer of Azure DevOps.") }
            }
            $waiting.Add("$($item.Stage): $detail")
        } elseif ($item.Type -like 'Checkpoint.*' -and ($item.State -ne 'completed' -or $item.Result -in 'failed', 'canceled')) {
            $kind = 'Check'
            $name = Get-AdoText -Value (Get-AdoValue -Item $record -Path 'name') -MaxLength 80
            $detail = "check `"$name`" $($item.State -ne 'completed' ? $item.State : $item.Result)"
            if ($item.State -ne 'completed') { $waiting.Add("$($item.Stage): $detail") }
        } elseif ($item.Type -eq 'Checkpoint' -and $item.State -ne 'completed' -and
            -not @($open | Where-Object { [string](Get-AdoValue -Item $_.Record -Path 'parentId') -eq [string](Get-AdoValue -Item $record -Path 'id') }).Count) {
            $kind = 'Check'
            $detail = 'waits at a check, and the timeline doesn''t say which one'
            $waiting.Add("$($item.Stage): $detail")
        }
        if (-not $kind) { continue }
        $started = ConvertTo-UtcDate -Value (Get-AdoValue -Item $record -Path 'startTime')
        $finished = ConvertTo-UtcDate -Value (Get-AdoValue -Item $record -Path 'finishTime')
        $hasBoth = $null -ne $started -and $null -ne $finished -and $started.Year -gt 1 -and $finished.Year -gt 1
        $errorCount = Get-AdoValue -Item $record -Path 'errorCount'
        $warningCount = Get-AdoValue -Item $record -Path 'warningCount'
        [pscustomobject]@{
            Kind = $kind; Name = $kind -eq 'Check' ? $item.Stage : $item.Path; State = $item.State; Result = $item.Result
            Started = Get-AdoText -Value $started -IsDate; Finished = Get-AdoText -Value $finished -IsDate
            Minutes = $hasBoth ? [Math]::Round(($finished - $started).TotalMinutes, 1) : ''
            Errors = $null -ne $errorCount ? [int]$errorCount : ''; Warnings = $null -ne $warningCount ? [int]$warningCount : ''
            Detail = $detail
        }
    }
    return [pscustomobject]@{
        Run = $run; Rows = @($rows); Waiting = $waiting.ToArray(); Note = $read.Note; Incomplete = $incomplete.ToArray()
        IsFinished = $run.Status -eq 'completed'; NeedsPerson = $needsPerson
    }
}

function Get-AdoRun {
    <#
    .SYNOPSIS
        One run of a pipeline (a YAML run or a classic build): stages, jobs, times, results, warnings, what it waits
        for, its parameters and its commit. Read-only.
    .DESCRIPTION
        Rows has a row for each stage and job, for each task that failed, runs now or has a message, and for each
        check that isn't finished. Waiting names each approval or check that the run waits for. Incomplete names
        what could not be read.
        -WaitSeconds reads the run again every 15 seconds until it is finished or the time is over, and stops at
        once when the run waits for an approval, because only a person can end that. It never starts, cancels or
        approves anything.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$BuildId,
        [ValidateRange(0, 540)][int]$WaitSeconds = 0
    )
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $waited = 0
    while ($true) {
        $result = Read-RunOnce -Session $Session -BuildId $BuildId
        if ($result.IsFinished -or $WaitSeconds -le 0) { break }
        $more = ''
        if ($result.NeedsPerson) { $more = 'The run waits for a person, so waiting longer doesn''t help.' }
        elseif ($waited -ge $WaitSeconds -or $watch.Elapsed.TotalSeconds -ge $WaitSeconds) {
            $more = "The run is still running after $WaitSeconds seconds. Run the same command again to keep waiting."
        }
        if ($more) { $result.Note = "$($result.Note) $more".Trim(); break }
        $pause = [Math]::Min(15, $WaitSeconds - $waited)
        Start-Sleep -Seconds $pause
        $waited += $pause
    }
    return $result
}

#endregion

#region The real error in a log

# A line that is an error for the tools that Dynamics 365 projects use: the Azure DevOps agent, MSBuild and the
# compilers that write "error <code>:" (X++ best practices, C#, AL, AppSource checks, TypeScript, NuGet), the X++
# compiler, npm and Git.
$script:ErrorLine = [regex]('##\[error\]|(?i:\berror\s+[A-Z]{1,8}-?[0-9]{1,6}\s*:)|(?i:\bCompile (Fatal )?Error\b)|' +
    '(?i:(^|[\s\]:)])(fatal )?error\s*:)|(?i:^\s*npm (ERR!|error\b))|(?i:^\s*fatal:)|(?i:\bunhandled exception\b)')
$script:NotErrorLine = [regex]'(?i)\A\s*##\[(warning|debug|command|section|group|endgroup)\]|\bwarning\s*([A-Z]{1,8}-?[0-9]{1,6})?\s*:'
$script:MentionLine = [regex]'(?i)\b(errors?|failed|failure|exception)\b'
$script:NotMentionLine = [regex]'(?i)\b0 (errors?|failed|failures)\b|\berror\(s\)|errorcount|continueonerror|-erroraction|errorlevel|\bno errors?\b|\berrors?: 0\b|Error\.xml|ErrorLabel'
# The most useful errors come first: 0 = an error of a compiler, 1 = another error, such as "exited with code 1".
$script:CompilerLine = [regex]'(?i)\berror\s+(?!MSB)[A-Z]{1,8}-?[0-9]{1,6}\s*:|\bCompile (Fatal )?Error\b'
# The folder of a build tool before its file name. The path of a source file stays complete.
$script:ToolPath = [regex]'(?i)(?<![\w:/\\])([a-z]:)?[\\/][^:*?"<>|\r\n]*[\\/](?=[^\\/:*?"<>|\r\n]+\.(targets|props|exe)\b)'
$script:LineTime = [regex]'\A\uFEFF?[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z '

function Select-AdoLogError {
    <#
    .SYNOPSIS
        The lines of a log that are errors: the same error once, with how often it came, its line number and a few
        lines around its first place. Errors of a compiler come first, then the others, each in the order of the log. What looks like a secret is hidden before lines are compared or returned.
    .DESCRIPTION
        Kind says how sure the result is: 'error line' is a line in the form of an error. If there is none,
        'mentions an error' has the lines with a word such as error or failed. If there is none either, one row
        'last lines' has the end of the log. A row 'more' says how many different errors aren't shown.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Line,
        [int]$FirstLine = 1,
        [ValidateRange(1, 100)][int]$MaxErrors = 20
    )
    $clean = [string[]]::new($Line.Count)
    for ($index = 0; $index -lt $Line.Count; $index++) { $clean[$index] = $script:LineTime.Replace([string]$Line[$index], '') }
    $show = { param([int]$Index) Get-MaskedText -Value (Hide-ToolPath -Text $clean[$Index]) -MaxLength 300 }
    $around = {
        param([int]$Index, [int]$Before, [int]$After)
        $from = [Math]::Max(0, $Index - $Before)
        $to = [Math]::Min($clean.Count - 1, $Index + $After)
        @($from..$to | ForEach-Object { $mark = ($_ -eq $Index) ? '> ' : '  '; "$mark$(& $show $_)" }) -join "`n"
    }
    foreach ($pass in @(
            @{ Kind = 'error line'; Find = $script:ErrorLine; Skip = $script:NotErrorLine }
            @{ Kind = 'mentions an error'; Find = $script:MentionLine; Skip = [regex]"$($script:NotErrorLine)|$($script:NotMentionLine)" }
        )) {
        $groups = [ordered]@{}
        for ($index = 0; $index -lt $clean.Count; $index++) {
            $text = $clean[$index]
            if (-not $pass.Find.IsMatch($text)) { continue }
            if ($pass.Skip.IsMatch($text) -and -not $text.Contains('##[error]')) { continue }
            # The same error comes again in the summary of MSBuild, with the project in brackets at the end.
            $key = Get-MaskedText -MaxLength 400 -Value (Hide-ToolPath -Text ($text -replace '##\[error\]', '' -replace '\s\[[^\[\]]*proj\]\s*\z', ''))
            if ($groups.Contains($key)) { $groups[$key].Count++ } else { $groups[$key] = @{ Index = $index; Count = 1 } }
        }
        if ($groups.Count -eq 0) { continue }
        $shown = 0
        foreach ($key in @($groups.get_Keys() | Sort-Object -Stable { $script:CompilerLine.IsMatch($_) ? 0 : 1 })) {
            if ($shown -ge $MaxErrors) { break }
            $shown++
            [pscustomobject]@{
                Kind = $pass.Kind; Line = $FirstLine + $groups[$key].Index; Count = $groups[$key].Count; Text = $key
                Context = & $around $groups[$key].Index 2 1
            }
        }
        if ($groups.Count -gt $MaxErrors) {
            [pscustomobject]@{ Kind = 'more'; Line = ''; Count = ''; Text = "$($groups.Count - $MaxErrors) more different error lines are not shown"; Context = '' }
        }
        return
    }
    if ($clean.Count -eq 0) { return }
    $first = [Math]::Max(0, $clean.Count - 20)
    [pscustomobject]@{
        Kind = 'last lines'; Line = $FirstLine + $first; Count = ''
        Text = 'No line in the form of an error was found in the part that was read. Context has its last lines.'
        Context = @($first..($clean.Count - 1) | ForEach-Object { "  $(& $show $_)" }) -join "`n"
    }
}

function Get-LogVersion {
    # Versions that a log names. The package names of F&O builds are on
    # https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/dev-tools/hosted-build-automation
    # The other two forms were seen in logs and aren't documented. Only the name and the number are returned.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Line)
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($text in $Line) {
        if ($text -notmatch 'Microsoft\.Dynamics\.AX\.|bcartifacts|AL Compiler') { continue }
        foreach ($hit in [regex]::Matches($text, 'Microsoft\.Dynamics\.AX\.((?:[A-Za-z][A-Za-z0-9]*\.)*[A-Za-z][A-Za-z0-9]*)[.\\/ ]v?([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)')) {
            $found.Add("Microsoft.Dynamics.AX.$($hit.Groups[1].Value) $($hit.Groups[2].Value)")
        }
        foreach ($hit in [regex]::Matches($text, '(?i)bcartifacts[^\s"'']*?/(sandbox|onprem|insider)/([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/([a-z0-9]{2,10})')) {
            $found.Add("Business Central artifact $($hit.Groups[1].Value) $($hit.Groups[2].Value) $($hit.Groups[3].Value)")
        }
        foreach ($hit in [regex]::Matches($text, '(?i)Microsoft \(R\) AL Compiler version ([0-9]+(?:\.[0-9]+){1,3})')) {
            $found.Add("AL compiler $($hit.Groups[1].Value)")
        }
    }
    return [string[]]@($found | Select-Object -Unique | Select-Object -First 10)
}

function Read-TaskLog {
    # The last lines of one log, read in parts of 5,000 lines, never more than -MaxLines and never without a range.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$BuildId,
        [Parameter(Mandatory)][string]$LogId, [Parameter(Mandatory)][long]$LineCount, [Parameter(Mandatory)][int]$MaxLines
    )
    $firstLine = [Math]::Max(1, $LineCount - $MaxLines + 1)
    $parts = [System.Collections.Generic.List[object]]::new()
    for ($end = $LineCount; $end -ge $firstLine; $end = $start - 1) {
        $start = [Math]::Max($firstLine, $end - 4999)
        $answer = Invoke-AdoPipelineRead -Session $Session -Read LogLines -Value @{ BuildId = $BuildId; LogId = $LogId; StartLine = $start; EndLine = $end }
        $part = @(Get-AdoList -Answer $answer -Name 'value' -What 'the log')
        # One line more or less is possible: Microsoft doesn't say whether the range counts from 0 or from 1.
        if ($part.Count -gt $end - $start + 2) { throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned more lines than the part of the log that was asked for.') }
        $parts.Insert(0, $part)
    }
    return [pscustomobject]@{ FirstLine = $firstLine; Lines = [string[]]@($parts | ForEach-Object { $_ } | ForEach-Object { [string]$_ }) }
}

function Test-RunGap {
    # Can runs be missing between two runs that follow each other in the answer? Yes, if there are more than 3 days
    # between them, or if their numbers, such as 20260101.4, leave some out.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Older, [Parameter(Mandatory)][object]$Newer)
    $from = ConvertTo-UtcDate -Value (Get-AdoValue -Item $Older -Path 'finishTime')
    $to = ConvertTo-UtcDate -Value (Get-AdoValue -Item $Newer -Path 'finishTime')
    if ($null -ne $from -and $null -ne $to -and ($to - $from).TotalDays -gt 3) { return $true }
    $first = [regex]::Match([string](Get-AdoValue -Item $Older -Path 'buildNumber'), '\A(.*\.)([0-9]{1,6})\z')
    $second = [regex]::Match([string](Get-AdoValue -Item $Newer -Path 'buildNumber'), '\A(.*\.)([0-9]{1,6})\z')
    if (-not $first.Success -or -not $second.Success) { return $false }
    $number = [int]$second.Groups[2].Value
    if ($first.Groups[1].Value -ceq $second.Groups[1].Value) { return $number - [int]$first.Groups[2].Value -gt 1 }
    return $second.Groups[1].Value -match '\A[^.]*[0-9]{8}\.\z' -and $number -gt 1   # the first run of a day has .1
}

function Get-RunSeries {
    # How many runs of the same pipeline and branch failed in a row up to this run, the first of them, the last good
    # run before them, and the changes between those two. Canceled runs are neither good nor failed.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][object]$Build,
        [Parameter(Mandatory)][int]$SeriesRuns, [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Incomplete
    )
    $series = [pscustomobject]@{ FailedRuns = 0; FirstFailed = ''; LastGood = ''; Note = ''; Changes = @(); ChangesRead = 'no' }
    $name = {
        param($Item, [switch]$WithResult)
        $result = $WithResult ? "$(Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'result') -MaxLength 30), " : ''
        "$(Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'buildNumber') -MaxLength 80) (ID $(Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'id')), " +
        "${result}finished $(Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'finishTime') -IsDate))"
    }
    $thisResult = [string](Get-AdoValue -Item $Build -Path 'result')
    if ($thisResult -in 'succeeded', 'partiallySucceeded') { $series.Note = 'This run did not fail.'; return $series }
    $first = $null
    $lastGood = $null
    try {
        $values = @{
            DefinitionId = [string](Get-AdoValue -Item $Build -Path 'definition', 'id'); Branch = [string](Get-AdoValue -Item $Build -Path 'sourceBranch')
            Top = $SeriesRuns + 1; MaxTime = Get-AdoText -Value (Get-AdoValue -Item $Build -Path 'finishTime') -IsDate
        }
        $items = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read BuildsBefore -Value $values) -Name 'value' -What 'the earlier runs')
        $thisId = [long](Get-AdoValue -Item $Build -Path 'id')
        $before = @($items | Where-Object { [string](Get-AdoValue -Item $_ -Path 'id') -match '\A[0-9]{1,15}\z' -and [long](Get-AdoValue -Item $_ -Path 'id') -lt $thisId } |
                Sort-Object -Descending { [long](Get-AdoValue -Item $_ -Path 'id') })
        $failed = 0
        if ($thisResult -eq 'failed') { $failed = 1; $first = $Build }
        $newer = $Build
        $gaps = [System.Collections.Generic.List[string]]::new()
        foreach ($item in $before) {
            if (Test-RunGap -Older $item -Newer $newer) { $gaps.Add("$(& $name $item) and $(& $name $newer)") }
            $newer = $item
            $result = [string](Get-AdoValue -Item $item -Path 'result')
            if ($result -eq 'failed') { $failed++; $first = $item }
            elseif ($result -in 'succeeded', 'partiallySucceeded') { $lastGood = $item; break }
        }
        $series.FailedRuns = $failed
        if ($first) { $series.FirstFailed = & $name $first }
        if ($lastGood) { $series.LastGood = & $name $lastGood -WithResult }
        elseif ($items.Count -gt $SeriesRuns) {
            $series.FailedRuns = "$failed or more"
            $series.LastGood = "none in the $($before.Count) runs before this one that were read"
        } else { $series.LastGood = 'none among the runs of this pipeline and branch that Azure DevOps still has' }
        if ($gaps.Count) {
            $series.Note = "Runs may be missing between $(@($gaps | Select-Object -Last 3) -join '; between ')$($gaps.Count -gt 3 ? "; and in $($gaps.Count - 3) newer places" : ''). " +
            'They can be deleted by retention, or they ran on another branch. So the number of failed runs, the first failed run and the last good run are only those of the runs that are left.'
        }
    } catch {
        $series.FailedRuns = 'not read'
        $series.Note = 'The earlier runs of this pipeline were not read.'
        $Incomplete.Add("The earlier runs of this pipeline were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
        return $series
    }
    if (-not $first -or -not $lastGood) {
        $series.Note = "$($series.Note) The changes were not read, because they are those between the last good run and the first failed run.".Trim()
        return $series
    }
    try {
        $values = @{ FromBuildId = [string](Get-AdoValue -Item $lastGood -Path 'id'); ToBuildId = [string](Get-AdoValue -Item $first -Path 'id'); Top = 21 }
        $items = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read ChangesBetween -Value $values) -Name 'value' -What 'the changes between two runs')
        $series.Changes = @($items | Select-Object -First 20 | ForEach-Object {
                $message = Get-MaskedText -Value (Get-AdoValue -Item $_ -Path 'message') -MaxLength 200
                [pscustomobject]@{
                    Id = ConvertTo-AdoShortId -Id (Get-AdoValue -Item $_ -Path 'id'); Type = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'type') -MaxLength 30
                    Author = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'author', 'displayName') -MaxLength 80
                    Date = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'timestamp') -IsDate
                    Message = (Get-AdoValue -Item $_ -Path 'messageTruncated') -eq $true ? "$message [cut]" : $message
                }
            })
        $series.ChangesRead = 'yes'
        if ($items.Count -gt 20) { $series.Note = "$($series.Note) More than 20 changes: only the first 20 are shown.".Trim() }
    } catch {
        $series.Note = "$($series.Note) The changes between the last good run and the first failed run were not read.".Trim()
        $Incomplete.Add("The changes between the last good run and the first failed run were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
    }
    return $series
}

function Get-AdoRunError {
    <#
    .SYNOPSIS
        Why a run failed: the error lines from the logs of its failed tasks, the first failed run of the series, and
        what changed since the last good run. Read-only.
    .DESCRIPTION
        Errors has the messages from the timeline (Source 'timeline') and the error lines of the logs (Source 'log',
        see Select-AdoLogError). Only the logs of the first 3 failed tasks are read, and of each log at most the last
        -MaxLogLines lines, in parts. Tasks says for each failed task whether its log was read: 'all', 'in part' or
        'not read', with the reason. A log that was read in part or not read is named in Incomplete, and is never
        the same as "no errors". Series counts the failed runs in a row of the same pipeline and branch.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$BuildId,
        [ValidateRange(1000, 200000)][int]$MaxLogLines = 20000,
        [ValidateRange(1, 100)][int]$MaxErrors = 20,
        [ValidateRange(5, 200)][int]$SeriesRuns = 100
    )
    $read = Read-RunRecord -Session $Session -BuildId $BuildId
    $run = ConvertTo-RunSummary -Build $read.Build
    $incomplete = [System.Collections.Generic.List[string]]::new()
    $errors = [System.Collections.Generic.List[object]]::new()
    $tasks = [System.Collections.Generic.List[object]]::new()
    $versions = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $read.Items) {
        $message = Get-RecordIssue -Record $item.Record -Type 'error' -Max 5
        if (-not $message -or $errors.Count -ge 20) { continue }
        $errors.Add([pscustomobject]@{ Source = 'timeline'; Task = $item.Path; Kind = 'message'; Line = ''; Count = ''; Text = $message; Context = '' })
    }

    if ($errors.Count -ge 20) { $incomplete.Add('Only the messages of the first 20 steps with an error in the timeline were read.') }

    $failed = @($read.Items | Where-Object { $_.Type -eq 'Task' -and $_.Result -eq 'failed' })
    $sizes = $null
    $sizeNote = ''
    if ($failed.Count) {
        try {
            $sizes = @{}
            foreach ($log in @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read LogList -Value @{ BuildId = $BuildId }) -Name 'value' -What 'the list of logs')) {
                $count = [string](Get-AdoValue -Item $log -Path 'lineCount')
                if ($count -match '\A[0-9]{1,12}\z') { $sizes[[string](Get-AdoValue -Item $log -Path 'id')] = [long]$count }
            }
        } catch { $sizes = $null; $sizeNote = "The list of logs was not read: $(ConvertTo-OneLine -Text $_.Exception.Message)" }
    }
    $position = 0
    foreach ($item in $failed) {
        $position++
        $logId = [string](Get-AdoValue -Item $item.Record -Path 'log', 'id')
        $task = [pscustomobject]@{ Task = $item.Path; Result = $item.Result; LogId = $logId; LogLines = 'not read'; LinesRead = 0; LogRead = 'not read'; Note = '' }
        $tasks.Add($task)
        if ($logId -notmatch $script:AdoValueKinds.Number) { $task.Note = 'This task has no log.' }
        elseif ($position -gt 3) { $task.Note = 'Only the logs of the first 3 failed tasks are read.' }
        elseif ($null -eq $sizes) { $task.Note = $sizeNote }
        elseif (-not $sizes.ContainsKey($logId)) { $task.Note = 'The size of this log is not known, so it was not read.' }
        else {
            $task.LogLines = $sizes[$logId]
            try {
                $log = Read-TaskLog -Session $Session -BuildId $BuildId -LogId $logId -LineCount $sizes[$logId] -MaxLines $MaxLogLines
                $task.LinesRead = $log.Lines.Count
                $task.LogRead = $log.FirstLine -gt 1 ? 'in part' : 'all'
                if ($task.LogRead -eq 'in part') {
                    $task.Note = "Only the last $MaxLogLines of $($sizes[$logId]) lines were read. An error can be in the part before: use a larger -MaxLogLines."
                }
                $asked = $sizes[$logId] - $log.FirstLine + 1
                if ($log.Lines.Count -lt $asked - [Math]::Ceiling($asked / 5000)) {
                    $task.LogRead = 'in part'
                    $task.Note = "$($task.Note) Azure DevOps returned fewer lines than the log has.".Trim()
                }
                foreach ($found in @(Select-AdoLogError -Line $log.Lines -FirstLine $log.FirstLine -MaxErrors $MaxErrors)) {
                    $errors.Add([pscustomobject]@{ Source = 'log'; Task = $item.Path; Kind = $found.Kind; Line = $found.Line; Count = $found.Count; Text = $found.Text; Context = $found.Context })
                }
                foreach ($version in @(Get-LogVersion -Line $log.Lines)) { if (-not $versions.Contains($version)) { $versions.Add($version) } }
            } catch {
                # Azure DevOps can answer with plain text. That isn't a sign-in problem: the run itself was read.
                $isText = (Get-D365ErrorStatus -ErrorRecord $_) -eq 'sign-in-required' -and $_.Exception.Message -like '*instead of JSON*'
                $task.LogRead = 'not read'
                $task.LinesRead = 0
                $task.Note = $isText ? 'Azure DevOps did not return the log as lines in JSON, so it was not read. Open the log in Azure DevOps.' :
                "The log was not read: $(ConvertTo-OneLine -Text $_.Exception.Message)"
            }
        }
        if ($task.LogRead -ne 'all') { $incomplete.Add("The log of '$($item.Path)' was $($task.LogRead -eq 'in part' ? 'read in part' : 'not read').") }
    }
    # Compiler errors, other error lines, weaker lines of a log, and then the messages of the timeline.
    $sorted = @($errors | Sort-Object -Stable {
            if ($_.Kind -ne 'more' -and $script:CompilerLine.IsMatch($_.Text)) { 0 } elseif ($_.Kind -in 'error line', 'more') { 1 } elseif ($_.Source -eq 'log') { 2 } else { 3 }
        })
    $note = $read.Note
    if (-not $failed.Count) {
        $note = "$note The result of this run is $($run.Result ? $run.Result : 'not known yet'), and it has no failed task, so no log was read.".Trim()
    }
    $series = Get-RunSeries -Session $Session -Build $read.Build -SeriesRuns $SeriesRuns -Incomplete $incomplete
    return [pscustomobject]@{
        Run = $run; Tasks = $tasks.ToArray(); Errors = $sorted; Series = $series; Changes = @($series.Changes)
        Versions = $versions.ToArray(); Note = $note; Incomplete = $incomplete.ToArray()
    }
}

#endregion

Export-ModuleMember -Function 'Invoke-AdoPipelineRead', 'ConvertTo-AdoShortId',
'Get-AdoRun', 'Select-AdoLogError', 'Get-AdoRunError'
