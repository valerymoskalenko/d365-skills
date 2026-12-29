#Requires -Version 7.4
<#
    AdoPipeline - reads builds and classic releases of one Azure DevOps project, for the builds-and-releases skill. Read-only.

    Builds are read with Invoke-AdoRead, classic releases with Invoke-AdoReleaseRead (vsrm.dev.azure.com), both in
    D365Skills.psm1. Variables, variable groups, task inputs, logs and links from the answers are never shown: they
    can hold secrets or connection details. Error messages are data: one line, cut. Import D365Skills.psm1 first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-PipelineError {
    # The error messages of a timeline record or a release task. Warnings are left out.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Item, [int]$Max = 3)
    $issues = @(Get-AdoValue -Item $Item -Path 'issues' | Where-Object { $null -ne $_ })
    $errors = @($issues | Where-Object { (Get-AdoValue -Item $_ -Path 'type') -eq 'error' -or (Get-AdoValue -Item $_ -Path 'issueType') -eq 'Error' })
    $texts = @($errors | Select-Object -First $Max | ForEach-Object { Get-MaskedText -Value (Get-AdoValue -Item $_ -Path 'message') -MaxLength 300 })
    if ($errors.Count -gt $Max) { $texts += "... and $($errors.Count - $Max) more errors" }
    return ($texts -join ' | ')
}

function Assert-PipelineNumber {
    [CmdletBinding()]
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][string]$Name)
    if ([string]$Value -notmatch '\A[1-9][0-9]{0,9}\z') {
        throw (New-D365Error -Status 'config-error' -Message "$Name must be a number. Nothing was sent.")
    }
}

function Get-AdoBuildDefinitionList {
    <#
    .SYNOPSIS
        Build pipelines with their last completed build. Read-only.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Name)
    $answer = Invoke-AdoRead -Session $Session -RelativeUrl 'build/definitions?includeLatestBuilds=true&$top=1001&api-version=7.1'
    $items = @(Get-AdoList -Answer $answer -Name 'value' -What 'the build pipelines')
    $rows = foreach ($item in $items) {
        $itemName = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'name')
        if ($Name -and -not $itemName.Contains($Name, [StringComparison]::OrdinalIgnoreCase)) { continue }   # not -like: a name can have [ ]
        $last = Get-AdoValue -Item $item -Path 'latestCompletedBuild'
        [pscustomobject]@{
            Name = $itemName; Id = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'id')
            Folder = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'path')
            Queue = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'queueStatus')
            LastBuild = Get-AdoText -Value (Get-AdoValue -Item $last -Path 'buildNumber')
            LastResult = $(if ($last) { Get-AdoText -Value (Get-AdoValue -Item $last -Path 'result') } else { 'no completed build' })
            LastFinished = Get-AdoText -Value (Get-AdoValue -Item $last -Path 'finishTime') -IsDate
            LastBranch = Get-AdoText -Value (Get-AdoValue -Item $last -Path 'sourceBranch')
        }
    }
    return [pscustomobject]@{ Rows = @($rows); HasMore = $items.Count -gt 1000 }
}

function ConvertTo-BuildRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Item)
    $version = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'sourceVersion')
    return [pscustomobject]@{
        Id = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'id')
        Build = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'buildNumber')
        Pipeline = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'definition', 'name')
        Status = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'status')
        Result = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'result')
        Reason = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'reason')
        Branch = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'sourceBranch')
        Version = $version -match '\A[0-9a-f]{40}\z' ? $version.Substring(0, 8) : $version
        RequestedFor = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'requestedFor', 'displayName')
        Started = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'startTime') -IsDate
        Finished = Get-AdoText -Value (Get-AdoValue -Item $Item -Path 'finishTime') -IsDate
    }
}

# With -Name, builds are read for at most this many pipelines in one request.
$script:MaxNamedPipelines = 20

function Get-AdoBuildList {
    <#
    .SYNOPSIS
        Recent builds, newest first, of one pipeline, of the pipelines with a text in their name, or of all. Read-only.
    .DESCRIPTION
        -Name first reads the build pipelines, and then the builds of those whose name has the text. Note names
        them. No pipeline with this name is an error, never an empty list.
        https://learn.microsoft.com/rest/api/azure/devops/build/builds/list ("definitions": a comma-delimited list of IDs)
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [string]$DefinitionId, [string]$Name, [switch]$Failed,
        [ValidateRange(1, 50)][int]$Top = 10
    )
    $filter = ''
    $note = ''
    if ($Name -and $DefinitionId) {
        throw (New-D365Error -Status 'config-error' -Message 'Use -Name or -DefinitionId, not both. Nothing was sent.')
    }
    if ($DefinitionId) { Assert-PipelineNumber -Value $DefinitionId -Name 'The pipeline ID'; $filter += "&definitions=$DefinitionId" }
    if ($Name) {
        $found = Get-AdoBuildDefinitionList -Session $Session -Name $Name
        $pipelines = @($found.Rows)
        $shownName = Get-SafeText -Text $Name -MaxLength 60
        $partial = $found.HasMore ? ' The project has more than 1000 pipelines, so more may match.' : ''
        if ($pipelines.Count -eq 0) {
            throw (New-D365Error -Status 'not-found' -Message "No build pipeline has '$shownName' in its name.$partial No builds were read.")
        }
        $names = @($pipelines | Select-Object -First 10 | ForEach-Object { "$($_.Name) ($($_.Id))" }) -join '; '
        if ($pipelines.Count -gt $script:MaxNamedPipelines) {
            throw (New-D365Error -Status 'several-found' -Message (
                    "$($pipelines.Count) build pipelines have '$shownName' in their names: $names; and $($pipelines.Count - 10) more.$partial " +
                    'Use a longer part of the name, or -DefinitionId. No builds were read.'))
        }
        foreach ($pipeline in $pipelines) { Assert-PipelineNumber -Value $pipeline.Id -Name 'The pipeline ID' }
        $filter += "&definitions=$(@($pipelines | ForEach-Object Id) -join ',')"
        if ($pipelines.Count -gt 10) { $names += "; and $($pipelines.Count - 10) more" }
        $note = $pipelines.Count -eq 1 ? "Builds of the pipeline $names.$partial" :
        "$($pipelines.Count) build pipelines have '$shownName' in their names: $names. -Top counts the builds of all of them together. " +
        "Use -DefinitionId for one pipeline.$partial"
    }
    if ($Failed) { $filter += '&resultFilter=failed' }
    $answer = Invoke-AdoRead -Session $Session -RelativeUrl "build/builds?`$top=$($Top + 1)&queryOrder=finishTimeDescending$filter&api-version=7.1"
    $items = @(Get-AdoList -Answer $answer -Name 'value' -What 'the builds')
    return [pscustomobject]@{
        Rows = @($items | Select-Object -First $Top | ForEach-Object { ConvertTo-BuildRow -Item $_ }); HasMore = $items.Count -gt $Top
        Note = $note
    }
}

function Get-AdoBuildFailure {
    <#
    .SYNOPSIS
        One build and the steps that failed, with their error messages, from the build timeline. Logs aren't read.
    .DESCRIPTION
        A build that failed before it started, for example because of a mistake in its YAML file, has no timeline.
        Then TimelineNote says so, and Steps has only the errors that Azure DevOps found when it checked the build.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$BuildId)
    Assert-PipelineNumber -Value $BuildId -Name 'The build ID'
    $build = Invoke-AdoRead -Session $Session -RelativeUrl "build/builds/$BuildId`?api-version=7.1"
    $validation = foreach ($item in @(Get-AdoValue -Item $build -Path 'validationResults' | Where-Object { $null -ne $_ })) {
        if ([string](Get-AdoValue -Item $item -Path 'result') -ne 'error') { continue }
        [pscustomobject]@{
            Step = 'Check before the build started'; Type = 'Validation'; Result = 'error'
            Errors = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'message') -MaxLength 300; Agent = ''
        }
    }
    $records = @()
    $timelineNote = ''
    try {
        $timeline = Invoke-AdoRead -Session $Session -RelativeUrl "build/builds/$BuildId/timeline?api-version=7.1"
        $records = @(Get-AdoList -Answer $timeline -Name 'records' -What 'the timeline of the build')
    } catch {
        # The build itself was read. Only "nothing there" is accepted here: any other problem stops the read.
        if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
        $timelineNote = 'This build has no timeline, so its steps were not read. It may have failed before it started.'
    }
    $byId = @{}
    foreach ($record in $records) { $id = [string](Get-AdoValue -Item $record -Path 'id'); if ($id) { $byId[$id] = $record } }
    $steps = foreach ($record in $records) {
        $result = [string](Get-AdoValue -Item $record -Path 'result')
        $errorText = Get-PipelineError -Item $record
        if ($result -notin 'failed', 'canceled' -and -not $errorText) { continue }
        $names = [System.Collections.Generic.List[string]]::new()
        $current = $record
        for ($depth = 0; $null -ne $current -and $depth -lt 6; $depth++) {
            $names.Insert(0, (Get-AdoText -Value (Get-AdoValue -Item $current -Path 'name') -MaxLength 80))
            $parent = [string](Get-AdoValue -Item $current -Path 'parentId')
            $current = $parent -and $byId.ContainsKey($parent) ? $byId[$parent] : $null
        }
        [pscustomobject]@{
            Step = $names -join ' > '; Type = Get-AdoText -Value (Get-AdoValue -Item $record -Path 'type')
            Result = $result; Errors = $errorText; Agent = Get-AdoText -Value (Get-AdoValue -Item $record -Path 'workerName')
        }
    }
    return [pscustomobject]@{ Build = ConvertTo-BuildRow -Item $build; Steps = @($validation) + @($steps); TimelineNote = $timelineNote }
}

function Get-AdoReleaseDefinitionList {
    <#
    .SYNOPSIS
        Classic release pipelines: which builds feed them and their stages. Variables are never read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Name)
    $answer = Invoke-AdoReleaseRead -Session $Session -RelativeUrl 'definitions?$expand=artifacts,environments&$top=1001&api-version=7.1'
    $items = @(Get-AdoList -Answer $answer -Name 'value' -What 'the release pipelines')
    $rows = foreach ($item in $items) {
        $itemName = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'name')
        if ($Name -and -not $itemName.Contains($Name, [StringComparison]::OrdinalIgnoreCase)) { continue }   # not -like: a name can have [ ]
        $artifacts = @(Get-AdoValue -Item $item -Path 'artifacts' | Where-Object { $null -ne $_ } | ForEach-Object {
                $source = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'definitionReference', 'definition', 'name')
                "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'type')) $source".Trim()
            })
        $stages = @(Get-AdoValue -Item $item -Path 'environments' | Where-Object { $null -ne $_ } | ForEach-Object {
                "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name')) ($(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'id')))"
            })
        [pscustomobject]@{
            Name = $itemName; Id = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'id')
            Folder = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'path')
            Disabled = $(if ((Get-AdoValue -Item $item -Path 'isDisabled') -eq $true) { 'yes' } else { 'no' })
            Artifacts = $artifacts -join '; '; Stages = $stages -join '; '
        }
    }
    return [pscustomobject]@{ Rows = @($rows); HasMore = $items.Count -gt 1000 }
}

function Get-AdoDeploymentList {
    <#
    .SYNOPSIS
        The latest deployments of one classic release pipeline, newest first, with the build version. Read-only.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$DefinitionId, [ValidateRange(1, 50)][int]$Top = 10)
    Assert-PipelineNumber -Value $DefinitionId -Name 'The release pipeline ID'
    $answer = Invoke-AdoReleaseRead -Session $Session -RelativeUrl (
        "deployments?definitionId=$DefinitionId&latestAttemptsOnly=true&queryOrder=descending&`$top=$($Top + 1)&api-version=7.1")
    $items = @(Get-AdoList -Answer $answer -Name 'value' -What 'the deployments')
    $rows = foreach ($item in ($items | Select-Object -First $Top)) {
        $versions = @(Get-AdoValue -Item $item -Path 'release', 'artifacts' | Where-Object { $null -ne $_ } | ForEach-Object {
                Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'definitionReference', 'version', 'name')
            } | Where-Object { $_ })
        [pscustomobject]@{
            Stage = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'releaseEnvironment', 'name')
            Status = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'deploymentStatus')
            Release = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'release', 'name')
            ReleaseId = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'release', 'id')
            BuildVersion = $(if ($versions.Count) { $versions -join ', ' } else { 'not in the answer' })
            Reason = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'reason')
            RequestedFor = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'requestedFor', 'displayName')
            Started = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'startedOn') -IsDate
            Completed = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'completedOn') -IsDate
        }
    }
    return [pscustomobject]@{ Rows = @($rows); HasMore = $items.Count -gt $Top }
}

function Get-AdoReleaseFailure {
    <#
    .SYNOPSIS
        One classic release: the status of each stage, and the tasks that failed with their error messages.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$ReleaseId)
    Assert-PipelineNumber -Value $ReleaseId -Name 'The release ID'
    $release = Invoke-AdoReleaseRead -Session $Session -RelativeUrl "releases/$ReleaseId`?api-version=7.1"
    $stages = [System.Collections.Generic.List[object]]::new()
    $tasks = [System.Collections.Generic.List[object]]::new()
    foreach ($environment in @(Get-AdoList -Answer $release -Name 'environments' -What 'the stages of the release')) {
        $stageName = Get-AdoText -Value (Get-AdoValue -Item $environment -Path 'name')
        $stageStatus = Get-AdoText -Value (Get-AdoValue -Item $environment -Path 'status')
        $stages.Add([pscustomobject]@{ Stage = $stageName; Status = $stageStatus })
        $before = $tasks.Count
        # A stage can fail without a failed task: an approval was rejected, or the job itself failed.
        foreach ($kind in 'preDeployApprovals', 'postDeployApprovals') {
            foreach ($approval in @(Get-AdoValue -Item $environment -Path $kind | Where-Object { $null -ne $_ })) {
                if ([string](Get-AdoValue -Item $approval -Path 'status') -ne 'rejected') { continue }
                $tasks.Add([pscustomobject]@{
                        Stage = $stageName; Attempt = Get-AdoText -Value (Get-AdoValue -Item $approval -Path 'attempt')
                        Task = $kind -eq 'preDeployApprovals' ? 'Approval before the deployment' : 'Approval after the deployment'
                        Status = 'rejected'
                        Errors = "Rejected by $(Get-AdoText -Value (Get-AdoValue -Item $approval -Path 'approvedBy', 'displayName') -MaxLength 80)"
                    })
            }
        }
        foreach ($step in @(Get-AdoValue -Item $environment -Path 'deploySteps' | Where-Object { $null -ne $_ })) {
            foreach ($phase in @(Get-AdoValue -Item $step -Path 'releaseDeployPhases' | Where-Object { $null -ne $_ })) {
                foreach ($job in @(Get-AdoValue -Item $phase -Path 'deploymentJobs' | Where-Object { $null -ne $_ })) {
                    $jobItem = Get-AdoValue -Item $job -Path 'job'
                    $items = @($(if ($jobItem -is [System.Collections.IDictionary]) { $jobItem })) +
                    @(Get-AdoValue -Item $job -Path 'tasks' | Where-Object { $null -ne $_ })
                    foreach ($task in $items) {
                        $status = [string](Get-AdoValue -Item $task -Path 'status')
                        $errorText = Get-PipelineError -Item $task
                        if ($status -notin 'failed', 'failure', 'canceled' -and -not $errorText) { continue }
                        $name = Get-AdoText -Value (Get-AdoValue -Item $task -Path 'name') -MaxLength 100
                        $tasks.Add([pscustomobject]@{
                                Stage = $stageName; Attempt = Get-AdoText -Value (Get-AdoValue -Item $step -Path 'attempt')
                                Task = [object]::ReferenceEquals($task, $jobItem) ? "Job: $name" : $name
                                Status = $status; Errors = $errorText
                            })
                    }
                }
            }
        }
        if ($stageStatus -in 'rejected', 'canceled', 'partiallySucceeded' -and $tasks.Count -eq $before) {
            # Never "0 failed tasks" for a stage that failed.
            $tasks.Add([pscustomobject]@{
                    Stage = $stageName; Attempt = ''; Task = '(no failed task in the answer)'; Status = $stageStatus
                    Errors = 'The answer names no failed task, job or approval for this stage. Open the release in Azure DevOps to see the cause.'
                })
        }
    }
    return [pscustomobject]@{
        Release = Get-AdoText -Value (Get-AdoValue -Item $release -Path 'name')
        Pipeline = Get-AdoText -Value (Get-AdoValue -Item $release -Path 'releaseDefinition', 'name')
        Stages = $stages.ToArray(); Tasks = $tasks.ToArray()
    }
}

Export-ModuleMember -Function 'Get-AdoBuildDefinitionList', 'Get-AdoBuildList', 'Get-AdoBuildFailure', 'Get-AdoReleaseDefinitionList',
'Get-AdoDeploymentList', 'Get-AdoReleaseFailure'
