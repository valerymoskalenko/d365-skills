#Requires -Version 7.4
<#
    AdoDeploymentMap - shows what deploys where in one Azure DevOps project: which build feeds which classic release
    pipeline and stage, triggers, schedules, approvals, disabled tasks and the last deployments, and the environments
    of YAML pipelines. For the builds-and-releases skill. Read-only. Import D365Skills.psm1 and AdoRun.psm1 first: every
    request is in the fixed list of AdoRun.psm1 and goes through Invoke-AdoPipelineRead.

    Never asked for or shown: variables, variable groups, and the inputs of tasks. Of a task, only its name and
    whether it is enabled are read.

    A preview, or not in Microsoft's REST documentation, so read with care and said in the skill:
    - The checks of an environment (pipelines/checks/configurations) are a preview API.
    - Of a trigger, the REST documentation has only triggerType. The other values (artifactAlias, triggerConditions,
      schedule, branchFilters, schedules) and defaultVersionType of an artifact are read if they are there.
    - Kinds of triggers and conditions, and the days of a schedule, come as names or as numbers. The numbers are
      those of Microsoft's .NET client library. What isn't known is shown as it is, as "not decoded".
    - The order of the deployment records of an environment: the newest of the 10 records returned is shown.
    The options of "Default version" are on https://learn.microsoft.com/azure/devops/pipelines/release/artifacts
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Days = [ordered]@{ monday = 1; tuesday = 2; wednesday = 4; thursday = 8; friday = 16; saturday = 32; sunday = 64 }
$script:DayPattern = '\A(all|(monday|tuesday|wednesday|thursday|friday|saturday|sunday)(,(monday|tuesday|wednesday|thursday|friday|saturday|sunday))*)\z'

function New-MapRow {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Kind, [string]$Pipeline, [string]$Name, [string]$Trigger, [string]$Schedule, [string]$Approvals,
        [string]$DisabledTasks, [string]$Latest, [string]$LastSucceeded, [string]$Warning)
    return [pscustomobject]@{
        Kind = $Kind; Pipeline = $Pipeline; Name = $Name; Trigger = $Trigger; Schedule = $Schedule; Approvals = $Approvals
        DisabledTasks = $DisabledTasks; Latest = $Latest; LastSucceeded = $LastSucceeded; Warning = $Warning
    }
}

function Get-MapItem {
    # The objects in a list of an answer. Something that isn't a list gives nothing: the caller checks that first.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][object]$Item, [Parameter(Mandatory)][string[]]$Path)
    return @(Get-AdoValue -Item $Item -Path $Path | Where-Object { $_ -is [System.Collections.IDictionary] })
}

function Test-MapList {
    # Is this value of an answer a list? Get-AdoValue can't say: PowerShell turns a list with one item into the item.
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][object]$Item, [Parameter(Mandatory)][string]$Name)
    return $Item -is [System.Collections.IDictionary] -and $Item.Contains($Name) -and $Item[$Name] -is [System.Collections.IList]
}

function ConvertTo-ScheduleText {
    # "Mon, Tue 23:00 Eastern Standard Time": the days, the time and the time zone of the schedule itself.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Schedule, [Parameter(Mandatory)][string]$DaysName)
    $raw = ([string](Get-AdoValue -Item $Schedule -Path $DaysName)).ToLowerInvariant() -replace '\s', ''
    $days = @(if ($raw -match '\A[0-9]{1,3}\z' -and [int]$raw -ge 1 -and [int]$raw -le 127) {
            $script:Days.get_Keys() | Where-Object { [int]$raw -band $script:Days[$_] }
        } elseif ($raw -match $script:DayPattern) { $raw -eq 'all' ? $script:Days.get_Keys() : $raw.Split(',') })
    $dayText = if ($days.Count -eq 7) { 'every day' }
    elseif ($days.Count) { @($script:Days.get_Keys() | Where-Object { $_ -in $days } | ForEach-Object { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1, 2) }) -join ', ' }
    else { "days not decoded: $(Get-AdoText -Value (Get-AdoValue -Item $Schedule -Path $DaysName) -MaxLength 40)" }
    $hours = [string](Get-AdoValue -Item $Schedule -Path 'startHours')
    $minutes = [string](Get-AdoValue -Item $Schedule -Path 'startMinutes')
    $zone = Get-AdoText -Value (Get-AdoValue -Item $Schedule -Path 'timeZoneId') -MaxLength 60
    if (-not $zone) { $zone = 'time zone not in the answer' }
    $text = $hours -match '\A[0-9]{1,2}\z' -and $minutes -match '\A[0-9]{1,2}\z' ?
    ('{0} {1:00}:{2:00} {3}' -f $dayText, [int]$hours, [int]$minutes, $zone) : "$dayText, time not in the answer, $zone"
    if ((Get-AdoValue -Item $Schedule -Path 'scheduleOnlyWithChanges') -eq $true) { $text += ', only when something changed' }
    $branches = @(Get-AdoValue -Item $Schedule -Path 'branchFilters' | Where-Object { $_ } | ForEach-Object { Get-AdoText -Value $_ -MaxLength 100 })
    if ($branches.Count) { $text += ", branches $($branches -join ', ')" }
    return $text
}

function ConvertTo-ApprovalText {
    # Who approves before or after a stage: names, or "automatic".
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Approvals)
    if (-not (Test-MapList -Item $Approvals -Name 'approvals')) { return 'not in the answer' }
    $people = @(Get-MapItem -Item $Approvals -Path 'approvals' | Where-Object { (Get-AdoValue -Item $_ -Path 'isAutomated') -ne $true } | ForEach-Object {
            $name = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'approver', 'displayName') -MaxLength 80
            $name ? $name : 'an approver without a name in the answer'
        })
    if (-not $people.Count) { return 'automatic' }
    # 0 means that all of them must approve.
    $needed = [string](Get-AdoValue -Item $Approvals -Path 'approvalOptions', 'requiredApproverCount')
    return "$($people -join ', ') ($($needed -match '\A[1-9][0-9]?\z' ? "$needed needed" : 'all needed'))"
}

function Get-ReleaseTrigger {
    # The triggers of a release pipeline: what creates a release, and its schedules.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Definition)
    if (-not (Test-MapList -Item $Definition -Name 'triggers')) {
        return [pscustomobject]@{ Trigger = 'not in the answer'; Schedule = 'not in the answer'; AnyBranch = $false }
    }
    $triggers = [System.Collections.Generic.List[string]]::new()
    $schedules = [System.Collections.Generic.List[string]]::new()
    $anyBranch = $false
    foreach ($trigger in @(Get-MapItem -Item $Definition -Path 'triggers')) {
        $type = [string](Get-AdoValue -Item $trigger -Path 'triggerType')
        if ($type -in 'artifactSource', '1') {
            $conditions = @(Get-MapItem -Item $trigger -Path 'triggerConditions')
            $branches = @($conditions | ForEach-Object {
                    $branch = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'sourceBranch') -MaxLength 100
                    if ((Get-AdoValue -Item $_ -Path 'useBuildDefinitionBranch') -eq $true) { 'the default branch of the build pipeline' } elseif ($branch) { $branch } else { 'any branch' }
                } | Select-Object -Unique)
            if (-not $branches.Count) { $branches = @('any branch') }
            if ($branches -contains 'any branch') { $anyBranch = $true }
            $triggers.Add("new build of $(Get-AdoText -Value (Get-AdoValue -Item $trigger -Path 'artifactAlias') -MaxLength 80) ($($branches -join ', '))")
        } elseif ($type -in 'schedule', '2') { $schedules.Add((ConvertTo-ScheduleText -Schedule (Get-AdoValue -Item $trigger -Path 'schedule') -DaysName 'daysToRelease')) }
        else { $triggers.Add("trigger not decoded: $(Get-SafeText -Text $type -MaxLength 40)") }
    }
    return [pscustomobject]@{
        Trigger = $triggers.Count ? ($triggers -join '; ') : 'none'; Schedule = $schedules.Count ? ($schedules -join '; ') : 'none'; AnyBranch = $anyBranch
    }
}

function Get-ReleaseRow {
    # The row of a release pipeline itself, from the list or from its own answer.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Definition, [string]$DetailNote)
    $id = Get-AdoText -Value (Get-AdoValue -Item $Definition -Path 'id')
    $trigger = Get-ReleaseTrigger -Definition $Definition
    $stages = @(Get-MapItem -Item $Definition -Path 'environments' | ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 80 })
    $warnings = @(
        if ((Get-AdoValue -Item $Definition -Path 'isDisabled') -eq $true) { 'this release pipeline is disabled' }
        if ($trigger.AnyBranch) { 'a build of any branch creates a release' }
        if ($DetailNote) { $DetailNote }
    )
    return New-MapRow -Kind Release -Pipeline "$(Get-AdoText -Value (Get-AdoValue -Item $Definition -Path 'name') -MaxLength 100) (ID $id)" `
        -Name "stages: $($stages -join ', ')" -Trigger $trigger.Trigger -Schedule $trigger.Schedule -DisabledTasks ($DetailNote ? 'not read' : '') `
        -Latest ($DetailNote ? 'not read' : '') -Warning ($warnings -join '; ')
}

function Get-BuildFeedRow {
    # One build pipeline that feeds a release: classic or YAML, its triggers and schedules, and why its last runs started.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Id, [string]$Name,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Incomplete)
    $label = "$Name (ID $Id)"
    try {
        $definition = Invoke-AdoPipelineRead -Session $Session -Read BuildDefinition -Value @{ DefinitionId = $Id }
        if ($definition -isnot [System.Collections.IDictionary] -or -not $definition.Contains('id')) {
            throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned an unexpected answer for the build pipeline.')
        }
    } catch {
        $Incomplete.Add("The build pipeline $label was not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
        return New-MapRow -Kind Build -Pipeline $label -Name 'not read' -Trigger 'not read' -Schedule 'not read' -Latest 'not read'
    }
    # process.type 2 is a YAML pipeline. Its triggers and schedules are in the YAML file, unless the pipeline settings replace them.
    $isYaml = [string](Get-AdoValue -Item $definition -Path 'process', 'type') -eq '2'
    $triggers = [System.Collections.Generic.List[string]]::new()
    $schedules = [System.Collections.Generic.List[string]]::new()
    foreach ($trigger in @(Get-MapItem -Item $definition -Path 'triggers')) {
        $type = [string](Get-AdoValue -Item $trigger -Path 'triggerType')
        $branches = @(Get-AdoValue -Item $trigger -Path 'branchFilters' | Where-Object { $_ } | ForEach-Object { Get-AdoText -Value $_ -MaxLength 100 })
        if ($type -in 'continuousIntegration', '2', 'batchedContinuousIntegration', '4') {
            if ($branches.Count) { $triggers.Add("CI on $($branches -join ', ')") } elseif (-not $isYaml) { $triggers.Add('CI on any branch') }
        } elseif ($type -in 'schedule', '8') {
            foreach ($schedule in @(Get-MapItem -Item $trigger -Path 'schedules')) { $schedules.Add((ConvertTo-ScheduleText -Schedule $schedule -DaysName 'daysToBuild')) }
        } elseif ($type -in 'gatedCheckIn', '16', 'batchedGatedCheckIn', '32') { $triggers.Add('gated check-in') }
        elseif ($type -in 'pullRequest', '64') { $triggers.Add('pull request') }
        elseif ($type -in 'buildCompletion', '128') { $triggers.Add("after the build pipeline $(Get-AdoText -Value (Get-AdoValue -Item $trigger -Path 'definition', 'name') -MaxLength 80)") }
        elseif ($type -notin 'none', '1') { $triggers.Add("trigger not decoded: $(Get-SafeText -Text $type -MaxLength 40)") }
    }
    $fromSettings = $isYaml ? ' (set in the pipeline settings)' : ''
    $triggerText = $triggers.Count ? "$($triggers -join '; ')$fromSettings" : ($isYaml ? 'in the YAML file, not read' : 'none: started by hand')
    $scheduleText = $schedules.Count ? "$($schedules -join '; ')$fromSettings" : ($isYaml ? 'in the YAML file, not read' : 'none')

    $latest = 'not read'
    try {
        $runs = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read RecentBuilds -Value @{ DefinitionId = $Id; Top = 20 }) -Name 'value' -What 'the last runs')
        if (-not $runs.Count) { $latest = 'no runs' }
        else {
            $reasons = @($runs | Group-Object -Property { Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'reason') -MaxLength 30 } | Sort-Object -Property Count -Descending -Stable |
                    ForEach-Object { "$($_.Name) $($_.Count)" })
            $latest = "last $($runs.Count) runs: $($reasons -join ', '); newest $(Get-AdoText -Value (Get-AdoValue -Item $runs[0] -Path 'buildNumber') -MaxLength 80) " +
            "$(Get-AdoText -Value (Get-AdoValue -Item $runs[0] -Path 'result') -MaxLength 30) $(Get-AdoText -Value (Get-AdoValue -Item $runs[0] -Path 'finishTime') -IsDate)".Trim()
        }
    } catch { $Incomplete.Add("The last runs of the build pipeline $label were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }

    $file = Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'process', 'yamlFilename') -MaxLength 150
    $repository = "repository $(Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'repository', 'name') -MaxLength 80) " +
    "($(Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'repository', 'type') -MaxLength 30))"
    $queue = [string](Get-AdoValue -Item $definition -Path 'queueStatus')
    return New-MapRow -Kind Build -Pipeline $label -Name ($isYaml ? "YAML pipeline $file, $repository" : "classic pipeline, $repository") -Trigger $triggerText `
        -Schedule $scheduleText -Latest $latest -Warning ($queue -in 'disabled', 'paused' ? "this build pipeline is $queue" : '')
}

function Get-ReleaseDetailRow {
    # All rows of one release pipeline: the pipeline, its sources, its stages, and the build pipelines that feed it.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][object]$Definition, [Parameter(Mandatory)][hashtable]$SeenBuild,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Incomplete)
    $stages = @(Get-AdoList -Answer $Definition -Name 'environments' -What 'the stages of the release pipeline')
    $id = Get-AdoText -Value (Get-AdoValue -Item $Definition -Path 'id')
    $label = "$(Get-AdoText -Value (Get-AdoValue -Item $Definition -Path 'name') -MaxLength 100) (ID $id)"
    Get-ReleaseRow -Definition $Definition

    $feeds = [System.Collections.Generic.List[object]]::new()
    foreach ($artifact in @(Get-MapItem -Item $Definition -Path 'artifacts')) {
        $reference = Get-AdoValue -Item $artifact -Path 'definitionReference'
        $type = Get-AdoText -Value (Get-AdoValue -Item $artifact -Path 'type') -MaxLength 40
        $sourceId = [string](Get-AdoValue -Item $reference -Path 'definition', 'id')
        $sourceName = Get-AdoText -Value (Get-AdoValue -Item $reference -Path 'definition', 'name') -MaxLength 100
        $project = Get-AdoText -Value (Get-AdoValue -Item $reference -Path 'project', 'name') -MaxLength 80
        $isHere = -not $project -or $project -eq $Session.Project
        $versionId = [string](Get-AdoValue -Item $reference -Path 'defaultVersionType', 'id')
        $versionName = Get-AdoText -Value (Get-AdoValue -Item $reference -Path 'defaultVersionType', 'name') -MaxLength 80
        $branch = Get-AdoText -Value (Get-AdoValue -Item $reference -Path 'defaultVersionBranch', 'name') -MaxLength 100
        $version = $versionName ? "default version: $versionName$($branch ? " ($branch)" : '')" : 'default version: not in the answer'
        $isLatest = $versionId -eq 'latestType' -or $versionName -eq 'Latest'
        New-MapRow -Kind Source -Pipeline $label -Trigger $version `
            -Name "$(Get-AdoText -Value (Get-AdoValue -Item $artifact -Path 'alias') -MaxLength 80): $type $sourceName (ID $(Get-SafeText -Text $sourceId -MaxLength 40))$($isHere ? '' : ", project $project")" `
            -Warning ($isLatest ? 'a release takes the latest build of any branch: if a build of another branch is the newest one, that build is deployed' : '')
        if ($type -eq 'Build' -and $isHere -and $sourceId -match '\A[1-9][0-9]{0,9}\z' -and -not $SeenBuild.ContainsKey($sourceId)) {
            $SeenBuild[$sourceId] = $true
            $feeds.Add(@{ Id = $sourceId; Name = $sourceName })
        }
    }

    # The newest attempts of the deployments, newest first. One read for all stages.
    $byStage = $null
    $isCut = $false
    try {
        $answer = Invoke-AdoPipelineRead -Session $Session -Read Deployments -Value @{ DefinitionId = $id; Top = 101 }
        $deployments = @(Get-AdoList -Answer $answer -Name 'value' -What 'the deployments')
        $isCut = $deployments.Count -gt 100
        $byStage = @{}
        foreach ($deployment in ($deployments | Select-Object -First 100)) {
            $key = [string](Get-AdoValue -Item $deployment -Path 'definitionEnvironmentId')
            if (-not $byStage.ContainsKey($key)) { $byStage[$key] = [System.Collections.Generic.List[object]]::new() }
            $byStage[$key].Add($deployment)
        }
    } catch { $Incomplete.Add("The deployments of $label were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }
    $describe = {
        param($Deployment)
        $builds = @(Get-MapItem -Item $Deployment -Path 'release', 'artifacts' | ForEach-Object {
                $number = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'definitionReference', 'version', 'name') -MaxLength 80
                $from = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'definitionReference', 'branch', 'name') -MaxLength 100
                if ($number) { "$number$($from ? " ($from)" : '')" }
            })
        $time = @('completedOn', 'startedOn', 'queuedOn' | ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $Deployment -Path $_) -IsDate } | Where-Object { $_ })
        "$(Get-AdoText -Value (Get-AdoValue -Item $Deployment -Path 'release', 'name') -MaxLength 80) (ID $(Get-AdoText -Value (Get-AdoValue -Item $Deployment -Path 'release', 'id'))): " +
        "$(Get-AdoText -Value (Get-AdoValue -Item $Deployment -Path 'deploymentStatus') -MaxLength 30), $($time.Count ? $time[0] : 'no time in the answer'), " +
        "build $($builds.Count ? ($builds -join ', ') : 'not in the answer')"
    }

    foreach ($stage in $stages) {
        $stageId = Get-AdoText -Value (Get-AdoValue -Item $stage -Path 'id')
        $trigger = if (-not (Test-MapList -Item $stage -Name 'conditions')) { 'not in the answer' }
        elseif ($stage['conditions'].Count -eq 0) { 'manual only' }
        else {
            @(Get-MapItem -Item $stage -Path 'conditions' | ForEach-Object {
                    $type = [string](Get-AdoValue -Item $_ -Path 'conditionType')
                    $name = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 80
                    $value = Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'value') -MaxLength 40
                    if ($type -in 'event', '1') { $name -eq 'ReleaseStarted' ? 'after the release is created' : "event $name" }
                    elseif ($type -in 'environmentState', '2') { $value -in '4', 'succeeded' ? "after stage $name succeeded" : "after stage $name, state value $value" }
                    elseif ($type -in 'artifact', '4') { "artifact filter on $name" }
                    else { "condition not decoded: $(Get-SafeText -Text $type -MaxLength 20) $name" }
                }) -join '; '
        }
        $schedule = if (-not (Test-MapList -Item $stage -Name 'schedules')) { 'not in the answer' }
        elseif ($stage['schedules'].Count -eq 0) { 'none' }
        else { @(Get-MapItem -Item $stage -Path 'schedules' | ForEach-Object { ConvertTo-ScheduleText -Schedule $_ -DaysName 'daysToRelease' }) -join '; ' }
        $disabled = 'not in the answer'
        if (Test-MapList -Item $stage -Name 'deployPhases') {
            $tasks = foreach ($phase in @(Get-MapItem -Item $stage -Path 'deployPhases')) {
                $phaseName = Get-AdoText -Value (Get-AdoValue -Item $phase -Path 'name') -MaxLength 60
                foreach ($task in @(Get-MapItem -Item $phase -Path 'workflowTasks')) {
                    [pscustomobject]@{ Name = "$phaseName > $(Get-AdoText -Value (Get-AdoValue -Item $task -Path 'name') -MaxLength 80)"; IsOff = (Get-AdoValue -Item $task -Path 'enabled') -eq $false }
                }
            }
            $off = @($tasks | Where-Object IsOff | ForEach-Object Name)
            $disabled = $off.Count ? ($off -join '; ') : (@($tasks).Count ? 'none' : 'no tasks in the answer')
        }
        $latest = 'not read'
        $lastSucceeded = 'not read'
        if ($null -ne $byStage) {
            $own = @($byStage.ContainsKey($stageId) ? $byStage[$stageId] : @())
            $good = @($own | Where-Object { [string](Get-AdoValue -Item $_ -Path 'deploymentStatus') -eq 'succeeded' })
            $none = $isCut ? 'none in the newest 100 deployments' : 'no deployment'
            $latest = $own.Count ? (& $describe $own[0]) : $none
            $lastSucceeded = $good.Count ? (& $describe $good[0]) : $none
        }
        New-MapRow -Kind Stage -Pipeline $label -Name "$(Get-AdoText -Value (Get-AdoValue -Item $stage -Path 'name') -MaxLength 256) (ID $stageId)" -Trigger $trigger -Schedule $schedule `
            -Approvals "before: $(ConvertTo-ApprovalText -Approvals (Get-AdoValue -Item $stage -Path 'preDeployApprovals')); after: $(ConvertTo-ApprovalText -Approvals (Get-AdoValue -Item $stage -Path 'postDeployApprovals'))" `
            -DisabledTasks $disabled -Latest $latest -LastSucceeded $lastSucceeded
    }
    foreach ($feed in $feeds) { Get-BuildFeedRow -Session $Session -Id $feed.Id -Name $feed.Name -Incomplete $Incomplete }
}

function Get-EnvironmentRow {
    # One environment of YAML pipelines: its checks (a preview API) and its newest deployment record.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][object]$Environment,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Incomplete)
    $id = [string](Get-AdoValue -Item $Environment -Path 'id')
    $label = "$(Get-AdoText -Value (Get-AdoValue -Item $Environment -Path 'name') -MaxLength 256) (ID $(Get-SafeText -Text $id -MaxLength 12))"
    $checks = 'not read'
    try {
        $items = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read EnvironmentChecks -Value @{ EnvironmentId = $id }) -Name 'value' -What 'the checks of the environment')
        $names = foreach ($item in $items) {
            $name = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'type', 'name') -MaxLength 60
            if (-not $name) { throw (New-D365Error -Status 'failed' -Message 'A check has another form than the documentation describes.') }
            "$name$((Get-AdoValue -Item $item -Path 'isDisabled') -eq $true ? ' (disabled)' : '')"
        }
        $checks = "checks: $(@($names).Count ? (@($names) -join '; ') : 'none')"
    } catch { $Incomplete.Add("The checks of the environment $label were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }
    $latest = 'not read'
    $pipeline = ''
    try {
        $records = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read EnvironmentRecords -Value @{ EnvironmentId = $id; Top = 10 }) -Name 'value' -What 'the deployment records of the environment')
        $newest = $records | Sort-Object -Descending { ConvertTo-UtcDate -Value (Get-AdoValue -Item $_ -Path 'queueTime') } | Select-Object -First 1
        if ($null -eq $newest) { $latest = 'no deployment record' }
        else {
            $pipeline = Get-AdoText -Value (Get-AdoValue -Item $newest -Path 'definition', 'name') -MaxLength 100
            $time = @('finishTime', 'startTime', 'queueTime' | ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $newest -Path $_) -IsDate } | Where-Object { $_ })
            $latest = "$pipeline, run $(Get-AdoText -Value (Get-AdoValue -Item $newest -Path 'owner', 'name') -MaxLength 80) (ID $(Get-AdoText -Value (Get-AdoValue -Item $newest -Path 'owner', 'id'))), " +
            "stage $(Get-AdoText -Value (Get-AdoValue -Item $newest -Path 'stageName') -MaxLength 80), job $(Get-AdoText -Value (Get-AdoValue -Item $newest -Path 'jobName') -MaxLength 80): " +
            "$(Get-AdoText -Value (Get-AdoValue -Item $newest -Path 'result') -MaxLength 30), $($time.Count ? $time[0] : 'no time in the answer')"
        }
    } catch { $Incomplete.Add("The deployment records of the environment $label were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }
    return New-MapRow -Kind Environment -Pipeline $pipeline -Name $label -Approvals $checks -Latest $latest
}

function Get-AdoDeploymentMap {
    <#
    .SYNOPSIS
        What deploys where in the project: classic release pipelines with their sources, triggers, schedules, stages,
        approvals, disabled tasks and last deployments, the build pipelines that feed them, and the environments of
        YAML pipelines with their checks and newest deployment. Read-only.
    .DESCRIPTION
        Rows have a Kind: Release, Source, Stage, Build or Environment. With -ReleaseDefinitionId, only that release
        pipeline is read. Without it, the details of the first -MaxDetails release pipelines are read, the others
        are listed, and at most -MaxEnvironments environments are read. -Name filters release pipelines and
        environments by a part of their name. Notes says what was left out, and Incomplete what could not be read.
        A value that could not be read is 'not read' or 'not in the answer', never 'none'.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [string]$ReleaseDefinitionId,
        [string]$Name,
        [ValidateRange(1, 20)][int]$MaxDetails = 5,
        [ValidateRange(1, 50)][int]$MaxEnvironments = 10
    )
    $rows = [System.Collections.Generic.List[object]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $incomplete = [System.Collections.Generic.List[string]]::new()
    $seenBuild = @{}
    if ($ReleaseDefinitionId) {
        $definition = Invoke-AdoPipelineRead -Session $Session -Read ReleaseDefinition -Value @{ DefinitionId = $ReleaseDefinitionId }
        foreach ($row in @(Get-ReleaseDetailRow -Session $Session -Definition $definition -SeenBuild $seenBuild -Incomplete $incomplete)) { $rows.Add($row) }
        return [pscustomobject]@{ Rows = $rows.ToArray(); Releases = 1; Environments = 'not asked'; Notes = $notes.ToArray(); Incomplete = $incomplete.ToArray() }
    }

    $failures = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
    $releases = 'not read'
    try {
        $all = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read ReleaseDefinitions -Value @{ Top = 201 }) -Name 'value' -What 'the release pipelines')
        $items = @($all | Where-Object { -not $Name -or (Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 200) -like "*$([WildcardPattern]::Escape($Name))*" })
        $releases = $all.Count -gt 200 -and -not $Name ? '200 or more' : $items.Count
        if (-not $all.Count) { $notes.Add('This project has no classic release pipeline.') }
        if ($all.Count -gt 200) { $notes.Add('The project has more than 200 release pipelines: only the first 200 were read.') }
        $position = 0
        foreach ($item in $items) {
            $position++
            $id = [string](Get-AdoValue -Item $item -Path 'id')
            if ($position -gt $MaxDetails) { $rows.Add((Get-ReleaseRow -Definition $item -DetailNote "details were not read: use -ReleaseDefinitionId $id")); continue }
            try {
                $definition = Invoke-AdoPipelineRead -Session $Session -Read ReleaseDefinition -Value @{ DefinitionId = $id }
                foreach ($row in @(Get-ReleaseDetailRow -Session $Session -Definition $definition -SeenBuild $seenBuild -Incomplete $incomplete)) { $rows.Add($row) }
            } catch {
                $incomplete.Add("The release pipeline with ID $(Get-SafeText -Text $id -MaxLength 12) was not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
                $rows.Add((Get-ReleaseRow -Definition $item -DetailNote 'details were not read'))
            }
        }
        if ($items.Count -gt $MaxDetails) { $notes.Add("Only the details of the first $MaxDetails of $($items.Count) release pipelines were read. For another one, use -ReleaseDefinitionId.") }
    } catch {
        $failures.Add($_)
        $incomplete.Add("The classic release pipelines were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
    }

    $environments = 'not read'
    try {
        $all = @(Get-AdoList -Answer (Invoke-AdoPipelineRead -Session $Session -Read Environments -Value @{ Top = $MaxEnvironments + 1 }) -Name 'value' -What 'the environments')
        $items = @($all | Select-Object -First $MaxEnvironments | Where-Object {
                -not $Name -or (Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 200) -like "*$([WildcardPattern]::Escape($Name))*" })
        $environments = $all.Count -gt $MaxEnvironments ? "$($items.Count) or more" : $items.Count
        if ($all.Count -gt $MaxEnvironments) { $notes.Add("The project has more than $MaxEnvironments environments: only the first $MaxEnvironments were read. Use -MaxEnvironments or -Name.") }
        foreach ($item in $items) { $rows.Add((Get-EnvironmentRow -Session $Session -Environment $item -Incomplete $incomplete)) }
    } catch {
        $failures.Add($_)
        $incomplete.Add("The environments of YAML pipelines were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
    }
    if ($failures.Count -eq 2) { throw $failures[0] }   # nothing was read
    return [pscustomobject]@{ Rows = $rows.ToArray(); Releases = $releases; Environments = $environments; Notes = $notes.ToArray(); Incomplete = $incomplete.ToArray() }
}

Export-ModuleMember -Function 'Get-AdoDeploymentMap'
