#Requires -Version 7.4
<#
    AdoChange - the Azure DevOps changes of the builds-and-releases skill: create or update one pull request, start one run
    of a build or YAML pipeline, create one classic release from one exact build. Approved by the maintainer on
    2026-12-28. Import D365Skills, AdoWorkItem, AdoRun, AdoPullRequest, AdoDeploymentMap and ChangeDraft first.

    The steps are those of ChangeDraft.psm1: draft file -> preview that only reads (New-AdoChangeDraft) -> saved draft
    named by its hash -> Complete-AdoChange with the hash and the exact word of the operation -> everything is read
    again and must be as in the preview -> one request (Invoke-AdoChangeWrite in D365Skills.psm1) -> read back.

    What it can never do, because no operation and no value exists for it: approve, vote, complete, abandon, set
    auto-complete, bypass a policy, approve a stage, set variables, or change a pipeline.

    Read with care, and said in the skill:
    - A stage or an environment counts as production by its name only (prod, production, prd, live, or the name of a
      production environment in d365-project.json). Inputs of tasks are never read, so a name is not proof.
    - The stages and parameters of a YAML pipeline come from its newest runs, because the YAML file isn't read. So
      whether a stage has a condition or a manual trigger isn't known.
    - Pipelines that start after another pipeline, and triggers in YAML files, aren't read.
    - A reviewer is found only among the people of the newest 100 pull requests of the project.
    - Runs are started only for a pipeline whose code is in an Azure Repos Git repository: only there the branch
      and the exact commit can be read first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Kind = 'AdoChange'
$script:ExecuteWord = @{
    pullRequestCreate = 'AdoPullRequestCreate'; pullRequestUpdate = 'AdoPullRequestUpdate'; pipelineRun = 'AdoPipelineRun'
    releaseCreate = 'AdoReleaseCreate'
}
$script:InputKeys = @{
    pullRequestCreate = 'operation', 'adoProject', 'repository', 'source', 'target', 'title', 'description', 'draft', 'workItems', 'reviewers'
    pullRequestUpdate = 'operation', 'adoProject', 'pullRequest', 'title', 'description', 'target', 'draft'
    pipelineRun       = 'operation', 'adoProject', 'pipeline', 'branch', 'parameters', 'stagesToSkip'
    releaseCreate     = 'operation', 'adoProject', 'releaseDefinition', 'build', 'description'
}
$script:BranchPattern = '\A(?!/)(?!.*\.\.)(?!.*/\z)[A-Za-z0-9._/-]{1,240}\z'
$script:NamePattern = '\A[A-Za-z_][A-Za-z0-9_]{0,99}\z'
$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
# Also DeployProd, ProdDeploy and GoLive: names of YAML stages have no spaces. Better one warning too many. Not "product".
$script:ProductionName = '(?i:prod(?!uct(?!ion)))|(?<![A-Za-z])(?i:prd|live)(?![A-Za-z])|(?-i:(?<=[a-z0-9])(Prd|PRD|Live|LIVE)(?![a-z]))'

function Get-AdoChangeDraftFolder {
    <#
    .SYNOPSIS
        The folder for saved drafts. Tests replace it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return Get-D365DataFolder -Name 'ado-drafts'
}

#region The draft

function Test-AdoChangeContent {
    <#
    .SYNOPSIS
        Checks the fields of a draft and returns them in a fixed form. Sends nothing.
    .DESCRIPTION
        Used for the file that Claude writes and again for the saved draft before the request.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Draft)
    $number = {
        param([string]$Name)
        $value = $Draft[$Name]
        if ($value -isnot [long] -or $value -lt 1 -or $value -gt 999999999) { throw "'$Name' must be one number, such as 123." }
        return [long]$value
    }
    $branch = {
        param([string]$Name, [switch]$Required)
        $value = $Draft[$Name]
        # A run without a branch is saved with an empty one: the preview then shows the default branch of the pipeline.
        if (($null -eq $value -or $value -eq '') -and -not $Required) { return $null }
        if ($value -isnot [string] -or ($value -replace '\Arefs/heads/', '') -notmatch $script:BranchPattern) {
            throw "'$Name' must be the name of a branch, such as main or release/2026.1."
        }
        return $value -replace '\Arefs/heads/', ''
    }
    $flag = {
        param([string]$Name)
        $value = $Draft[$Name]
        if ($null -ne $value -and $value -isnot [bool]) { throw "'$Name' must be true or false." }
        return $value
    }
    $list = {
        param([string]$Name, [int]$Max)
        $value = $Draft[$Name]
        if ($null -eq $value) { return , @() }
        if ($value -isnot [array]) { throw "'$Name' must be a list." }
        if ($value.Count -gt $Max) { throw "'$Name' has $($value.Count) entries. The limit is $Max." }
        return , $value
    }
    $operation = [string]$Draft['operation']
    if ($operation -ceq 'pullRequestCreate') {
        $workItems = [System.Collections.Generic.List[long]]::new()
        foreach ($item in (& $list 'workItems' 20)) {
            if ($item -isnot [long] -or $item -lt 1 -or $item -gt 999999999) { throw "'workItems' must be work item numbers, such as [123, 124]." }
            if (-not $workItems.Contains($item)) { $workItems.Add($item) }
        }
        $reviewers = [System.Collections.Generic.List[string]]::new()
        foreach ($item in (& $list 'reviewers' 10)) {
            $text = Test-ChangeDraftText -Name 'reviewers' -Value $item -MaxLength 200 -Required -SingleLine
            if (-not ($reviewers | Where-Object { $_ -eq $text })) { $reviewers.Add($text) }
        }
        $content = [ordered]@{
            operation = $operation
            repository = Test-ChangeDraftText -Name 'repository' -Value $Draft['repository'] -MaxLength 100 -SingleLine
            source = & $branch 'source' -Required
            target = & $branch 'target' -Required
            title = Test-ChangeDraftText -Name 'title' -Value $Draft['title'] -MaxLength 400 -Required -SingleLine
            description = Test-ChangeDraftText -Name 'description' -Value $Draft['description'] -MaxLength 4000
            draft = [bool](& $flag 'draft')
            workItems = $workItems.ToArray()
            reviewers = $reviewers.ToArray()
        }
        if ($content.source -eq $content.target) { throw "'source' and 'target' are the same branch." }
        return $content
    }
    if ($operation -ceq 'pullRequestUpdate') {
        $content = [ordered]@{
            operation = $operation
            pullRequest = & $number 'pullRequest'
            title = $null -eq $Draft['title'] ? $null : (Test-ChangeDraftText -Name 'title' -Value $Draft['title'] -MaxLength 400 -Required -SingleLine)
            description = $null -eq $Draft['description'] ? $null : (Test-ChangeDraftText -Name 'description' -Value $Draft['description'] -MaxLength 4000)
            target = & $branch 'target'
            draft = & $flag 'draft'
        }
        if ($null -eq $content.title -and $null -eq $content.description -and $null -eq $content.target -and $null -eq $content.draft) {
            throw "The draft changes nothing. Give 'title', 'description', 'target' or 'draft'."
        }
        return $content
    }
    if ($operation -ceq 'pipelineRun') {
        $parameters = [ordered]@{}
        $given = $Draft['parameters']
        if ($null -ne $given) {
            if ($given -isnot [System.Collections.IDictionary]) { throw "'parameters' must be an object, such as {""deployToUat"": ""true""}." }
            # get_Keys(): a parameter can be named "count" or "keys", and .Count or .Keys would be its value.
            $names = @($given.get_Keys())
            if ($names.Count -gt 50) { throw "'parameters' has $($names.Count) entries. The limit is 50." }
            foreach ($key in $names) {
                if ([string]$key -notmatch $script:NamePattern) { throw "The parameter name '$(Get-SafeText -Text ([string]$key) -MaxLength 60)' isn't valid." }
                $value = $given[$key]
                if ($value -is [bool]) { $value = $value ? 'true' : 'false' } elseif ($value -is [long]) { $value = [string]$value }
                $value = Test-ChangeDraftText -Name "parameters.$key" -Value $value -MaxLength 1000 -SingleLine
                # Everyone who can open the run can read its parameters, and the preview and the saved draft show them.
                if ($value -notin 'true', 'false' -and (Hide-SecretText -Text "$key=$value") -cne "$key=$value") {
                    throw "The parameter '$key' looks like a secret, and the plugin doesn't show or send one. The user can start this run in Azure DevOps."
                }
                $parameters[[string]$key] = $value
            }
        }
        $stages = [System.Collections.Generic.List[string]]::new()
        foreach ($item in (& $list 'stagesToSkip' 50)) {
            if ($item -isnot [string] -or $item -notmatch $script:NamePattern) { throw "'stagesToSkip' must be names of stages, such as [""Deploy_PROD""]." }
            if (-not ($stages | Where-Object { $_ -eq $item })) { $stages.Add($item) }
        }
        return [ordered]@{
            operation = $operation; pipeline = & $number 'pipeline'; branch = [string](& $branch 'branch'); parameters = $parameters
            stagesToSkip = $stages.ToArray()
        }
    }
    if ($operation -ceq 'releaseCreate') {
        return [ordered]@{
            operation = $operation; releaseDefinition = & $number 'releaseDefinition'; build = & $number 'build'
            description = Test-ChangeDraftText -Name 'description' -Value $Draft['description'] -MaxLength 1000
        }
    }
    throw "'operation' must be one of: $(($script:InputKeys.Keys | Sort-Object) -join ', ')."
}

function Read-AdoChangeInput {
    <#
    .SYNOPSIS
        Reads and checks a draft file that Claude wrote. Sends nothing.
    .EXAMPLE
        Read-AdoChangeInput -Path 'C:\Temp\draft.json'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Path)
    $draft = Read-ChangeDraftInput -Path $Path -Keys $script:InputKeys
    try {
        $content = Test-AdoChangeContent -Draft $draft
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "$($_.Exception.Message) Nothing was sent.")
    }
    $adoProject = $draft['adoProject']
    if ($null -ne $adoProject -and ($adoProject -isnot [string] -or $adoProject -notmatch '\A[^/\s]+(/[^/]+)?\z')) {
        throw (New-D365Error -Status 'draft-error' -Message "'adoProject' must be 'organization/project'. Nothing was sent.")
    }
    return [pscustomobject]@{ Content = $content; AdoProject = [string]$adoProject }
}

#endregion

#region What the preview reads

function Get-BranchHead {
    # The newest commit of a branch. A branch that isn't found is an error: nothing is created for a branch that wasn't read.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$RepositoryId, [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$Label)
    $answer = Invoke-AdoPipelineRead -Session $Session -Read Refs -Value @{ RepositoryId = $RepositoryId; Ref = "heads/$Branch" }
    $found = @(Get-AdoList -Answer $answer -Name 'value' -What "the branch $Branch" |
            Where-Object { [string](Get-AdoValue -Item $_ -Path 'name') -ceq "refs/heads/$Branch" })
    $id = $found.Count ? [string](Get-AdoValue -Item $found[0] -Path 'objectId') : ''
    if ($id -cnotmatch '\A[0-9a-f]{40}\z') {
        throw (New-D365Error -Status 'not-found' -Message "The $Label branch '$Branch' was not found in the repository, or this account can't see it. Nothing was sent.")
    }
    return $id
}

function Get-ActivePullRequest {
    # The active pull requests from one branch into another. Azure DevOps allows only one.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$RepositoryId, [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target)
    $items = @(Get-AdoList -What 'the active pull requests' -Name 'value' -Answer (Invoke-AdoPipelineRead -Session $Session -Read PullRequests -Value @{
                Status = 'active'; TargetRef = "refs/heads/$Target"; RepositoryId = $RepositoryId; Top = 101 }))
    $same = @($items | Where-Object { [string](Get-AdoValue -Item $_ -Path 'sourceRefName') -ceq "refs/heads/$Source" })
    $ids = @($same | ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'pullRequestId') } | Sort-Object)
    return [pscustomobject]@{
        Ids = $ids
        Lines = @($same | ForEach-Object { "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'pullRequestId')) '$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'title') -MaxLength 150)'" })
        Text = $ids.Count ? ($ids -join ', ') : ($items.Count -gt 100 ? "none among the first 100 active pull requests into $Target" : 'none')
    }
}

function Get-LinkedItemLine {
    # One work item that a new pull request links to. It must be in the same project.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][long]$Id)
    $answer = Invoke-AdoRead -Session $Session -RelativeUrl "wit/workitems/${Id}?fields=System.TeamProject,System.Title,System.WorkItemType,System.State&api-version=7.1"
    $fields = Get-PropertyValue $answer 'fields' @{}
    if ([string](Get-PropertyValue $fields 'System.TeamProject' '') -ne $Session.Project) {
        throw (New-D365Error -Status 'config-error' -Message "The work item $Id is not in the Azure DevOps project $($Session.Project). Nothing was sent.")
    }
    return '{0} {1}: {2} ({3})' -f (Get-AdoText -Value (Get-PropertyValue $fields 'System.WorkItemType' '') -MaxLength 50), $Id,
    (Get-AdoText -Value (Get-PropertyValue $fields 'System.Title' '') -MaxLength 150), (Get-AdoText -Value (Get-PropertyValue $fields 'System.State' '') -MaxLength 50)
}

function Get-MentionLine {
    # Azure DevOps links a work item that the text of a pull request mentions, and "Fixes #12" can change its state:
    # https://learn.microsoft.com/azure/devops/boards/work-items/auto-complete-work-items-pull-requests
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text)
    $ids = @([regex]::Matches($Text, '(?<![\w&#/])#[1-9][0-9]{0,8}(?!\w)') | ForEach-Object Value | Select-Object -Unique)
    if ($ids.Count) { "Work items mentioned in the text: $($ids -join ', '). Azure DevOps can link them, and words such as 'Fixes' before the number can change their state when the pull request is completed" }
}

function Resolve-Reviewer {
    # Finds each reviewer that the user named among the people of the newest 100 pull requests: the request needs an ID.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [AllowEmptyCollection()][string[]]$Name = @())
    if (-not $Name.Count) { return }
    $items = @(Get-AdoList -What 'the pull requests' -Name 'value' -Answer (Invoke-AdoPipelineRead -Session $Session -Read PullRequests -Value @{ Status = 'all'; Top = 100 }))
    $people = @{}
    foreach ($item in $items) {
        foreach ($person in @(Get-AdoValue -Item $item -Path 'createdBy') + @(Get-AdoValue -Item $item -Path 'reviewers')) {
            $id = [string](Get-AdoValue -Item $person -Path 'id')
            if ($id -notmatch $script:GuidPattern) { continue }
            $people[$id.ToLowerInvariant()] = [pscustomobject]@{
                Id = $id; Name = [string](Get-AdoValue -Item $person -Path 'displayName'); Account = [string](Get-AdoValue -Item $person -Path 'uniqueName')
            }
        }
    }
    foreach ($wanted in $Name) {
        $found = @($people.Values | Where-Object { $_.Account -eq $wanted -or $_.Name -eq $wanted })
        if ($found.Count -ne 1) {
            throw (New-D365Error -Status 'config-error' -Message (
                    "The reviewer '$(Get-SafeText -Text $wanted -MaxLength 80)' fits $($found.Count) of the people in the newest $($items.Count) pull requests of this project. " +
                    'Use the sign-in name of the person, or leave the reviewer out and add them in Azure DevOps. Nothing was sent.'))
        }
        [pscustomobject]@{ Id = $found[0].Id; Line = "$(Get-AdoText -Value $found[0].Name -MaxLength 80) <$(Get-AdoText -Value $found[0].Account -MaxLength 100)> $($found[0].Id)" }
    }
}

function Test-ProductionName {
    # Does this name of a stage or an environment look like production? A name is not proof.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name, [Parameter(Mandatory)][pscustomobject]$Config)
    if ($Name -match $script:ProductionName) { return $true }
    foreach ($environment in @($Config.Environments)) {
        # An environment without a type counts as production.
        if ([string]$environment.Type -eq 'non-production' -or -not [string]$environment.Name) { continue }
        if ($Name -match "(?i)(?<![a-z0-9])$([regex]::Escape([string]$environment.Name))(?![a-z0-9])") { return $true }
    }
    return $false
}

function ConvertTo-DeploymentPicture {
    <#
    .SYNOPSIS
        Turns rows of Get-AdoDeploymentMap into the text of a preview: what deploys where, with which approvals and
        schedules, whether a production stage or environment is among them, and what starts by itself.
    .PARAMETER ForRelease
        The rows are of the release pipeline that gets a new release. Without it, they are of the release pipelines
        and environments that a run of a build pipeline can reach.
    .PARAMETER OwnStage
        The stages of the YAML pipeline itself that this run doesn't skip.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Row = @(), [AllowEmptyCollection()][string[]]$NotRead = @(), [Parameter(Mandatory)][pscustomobject]$Config,
        [switch]$ForRelease, [AllowEmptyCollection()][string[]]$OwnStage = @())
    $lines = [System.Collections.Generic.List[string]]::new()
    $print = [System.Collections.Generic.List[string]]::new()
    $production = [System.Collections.Generic.List[string]]::new()
    $automatic = [System.Collections.Generic.List[string]]::new()
    $also = [System.Collections.Generic.List[string]]::new()
    $startsAlone = [System.Collections.Generic.List[string]]::new()
    $covered = [System.Collections.Generic.List[string]]::new()
    $createdAlone = @{}
    foreach ($item in @($Row | Where-Object Kind -EQ 'Release')) {
        $createdAlone[$item.Pipeline] = $item.Trigger -ne 'none' -or $item.Schedule -ne 'none'
        if (-not $ForRelease -and $item.Schedule -ne 'none') { $also.Add("The release pipeline $($item.Pipeline) creates releases on a schedule ($($item.Schedule)). They can deploy this run.") }
        if (-not $ForRelease -and $item.Trigger -ne 'none') { $also.Add("The release pipeline $($item.Pipeline) can create a release from this run by itself: $($item.Trigger).") }
    }
    foreach ($item in $Row) {
        $print.Add((@($item.Kind, $item.Pipeline, $item.Name, $item.Trigger, $item.Schedule, $item.Approvals, $item.DisabledTasks, $item.Warning) -join '|'))
        $warning = $item.Warning ? " Warning: $($item.Warning)." : ''
        $name = $item.Name -replace ' \(ID [^)]*\)\z', ''
        if ($item.Kind -eq 'Release') {
            $lines.Add("Release pipeline $($item.Pipeline): a release is created by: $($item.Trigger); schedule: $($item.Schedule); $($item.Name).$warning")
        } elseif ($item.Kind -eq 'Source') {
            if ($ForRelease) { continue }   # Details has the exact build of this release, and the other artifacts
            $lines.Add("Source of $($item.Pipeline): $($item.Name); $($item.Trigger).$warning")
        } elseif ($item.Kind -eq 'Build') {
            $lines.Add("Build pipeline $($item.Pipeline): $($item.Name); triggers: $($item.Trigger); schedule: $($item.Schedule).$warning")
        } elseif ($item.Kind -eq 'Stage') {
            $lines.Add("Stage $($item.Name) of $($item.Pipeline): starts: $($item.Trigger); schedule: $($item.Schedule); approvals $($item.Approvals); disabled tasks: $($item.DisabledTasks).$warning")
            $isProduction = Test-ProductionName -Name $name -Config $Config
            $isManual = $item.Trigger -eq 'manual only' -and $item.Schedule -eq 'none'
            $starts = $item.Trigger + ($item.Schedule -eq 'none' ? '' : "; schedule: $($item.Schedule)")
            if ($isProduction) { $production.Add("stage $name of $($item.Pipeline)") }
            if (-not $isManual -and $ForRelease) { $startsAlone.Add($name) }
            $isReached = $ForRelease -or ($createdAlone.ContainsKey($item.Pipeline) -and $createdAlone[$item.Pipeline])
            if ($isProduction -and -not $isManual -and $isReached) {
                $automatic.Add("stage $name of $($item.Pipeline) starts by itself ($starts; approvals $($item.Approvals))")
            }
        } elseif ($item.Kind -eq 'Environment') {
            $lines.Add("Environment $($item.Name): $($item.Approvals); newest deployment: $($item.Latest).$warning")
            # Only an approval waits for a person: a lock or a branch check doesn't, and a disabled check doesn't run.
            $hasApproval = $item.Approvals -like 'checks: *' -and ($item.Approvals -replace '\Achecks: ', '') -split '; ' -ccontains 'Approval'
            $isProduction = Test-ProductionName -Name $name -Config $Config
            if ($isProduction) {
                $production.Add("environment $name")
                if ($item.Approvals -notlike 'checks: *') { $automatic.Add("environment ${name}: its checks were not read, so a stage may deploy to it without an approval") }
                elseif ($item.Approvals -eq 'checks: none') { $automatic.Add("environment $name has no checks: a stage that deploys to it starts by itself") }
                elseif (-not $hasApproval) { $automatic.Add("environment $name has no approval that is on ($($item.Approvals)): a stage that deploys to it can start by itself") }
            }
            # The environment says already whether this stage waits: don't warn twice.
            if ($hasApproval -or $isProduction) { foreach ($stage in $OwnStage) { if ($item.Latest -clike "*, stage $stage, job *") { $covered.Add($stage) } } }
        }
    }
    foreach ($stage in $OwnStage) {
        if (-not (Test-ProductionName -Name $stage -Config $Config)) { continue }
        $production.Add("stage $stage of this pipeline")
        if (-not $covered.Contains($stage)) { $automatic.Add("stage $stage of this pipeline isn't skipped. It starts by itself, unless something that wasn't read stops it, such as a condition or an approval") }
    }
    if ($ForRelease -and $startsAlone.Count) { $also.Add("Stages that start by themselves when the release is created or when another stage succeeds: $($startsAlone -join ', ').") }
    $first = @(
        if ($automatic.Count) { "PRODUCTION: $($automatic -join '; ')." }
        if ($NotRead.Count) { 'What deploys was not read in full: see NotRead before you ask.' }
    ) -join ' '
    return [pscustomobject]@{
        Warning = $first
        Deploys = $lines.Count ? ($lines -join "`n") : 'nothing found: no release pipeline or environment that was read takes this'
        Production = $production.Count ? "yes, by name: $($production -join '; ')" : "none found by name. A name isn't proof: the inputs of tasks are never read"
        AlsoStarts = $also.Count ? ($also -join "`n") : 'nothing found'
        NotRead = $NotRead -join "`n"
        Print = Get-ChangeTextHash -Text (($print + $NotRead) -join "`n")
    }
}

function Get-RunDeploymentRow {
    # The rows of the release pipelines that take builds of this pipeline, and of the environments that it deployed to last.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][long]$DefinitionId, [Parameter(Mandatory)][string]$PipelineName,
        [Parameter(Mandatory)][bool]$IsYaml, [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$NotRead)
    try {
        $all = @(Get-AdoList -What 'the release pipelines' -Name 'value' -Answer (Invoke-AdoPipelineRead -Session $Session -Read ReleaseDefinitions -Value @{ Top = 201 }))
        if ($all.Count -gt 200) { $NotRead.Add('The project has more than 200 release pipelines: only the first 200 were checked.') }
        $fed = @($all | Where-Object {
                @(Get-AdoValue -Item $_ -Path 'artifacts' | Where-Object {
                        $project = [string](Get-AdoValue -Item $_ -Path 'definitionReference', 'project', 'name')
                        [string](Get-AdoValue -Item $_ -Path 'type') -eq 'Build' -and (-not $project -or $project -eq $Session.Project) -and
                        [string](Get-AdoValue -Item $_ -Path 'definitionReference', 'definition', 'id') -eq "$DefinitionId"
                    }).Count -gt 0
            })
        if ($fed.Count -gt 5) { $NotRead.Add("$($fed.Count) release pipelines take builds of this pipeline: only the first 5 were read.") }
        foreach ($item in ($fed | Select-Object -First 5)) {
            $id = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'id') -MaxLength 12
            try {
                $map = Get-AdoDeploymentMap -Session $Session -ReleaseDefinitionId $id
                $map.Rows
                foreach ($text in @($map.Incomplete)) { $NotRead.Add($text) }
            } catch {
                $NotRead.Add("The release pipeline with ID $id, which takes builds of this pipeline, was not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
            }
        }
    } catch {
        $NotRead.Add("The classic release pipelines were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
    }
    if (-not $IsYaml) { return }
    try {
        $map = Get-AdoDeploymentMap -Session $Session -MaxDetails 1 -MaxEnvironments 20
        $map.Rows | Where-Object { $_.Kind -eq 'Environment' -and $_.Pipeline -eq $PipelineName }
        foreach ($text in @($map.Incomplete) + @($map.Notes) | Where-Object { $_ -match '(?i)environment' }) { $NotRead.Add($text) }
    } catch {
        $NotRead.Add("The environments of YAML pipelines were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)")
    }
}

#endregion

#region The plan of each operation: what is sent, what the user must see, and the state that must not change

function Get-PullRequestCreatePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $repository = Get-AdoRepository -Session $Session -Name ([string]$Content['repository'])
    $source = [string]$Content['source']
    $target = [string]$Content['target']
    $head = Get-BranchHead -Session $Session -RepositoryId $repository.Id -Branch $source -Label 'source'
    $null = Get-BranchHead -Session $Session -RepositoryId $repository.Id -Branch $target -Label 'target'
    $active = Get-ActivePullRequest -Session $Session -RepositoryId $repository.Id -Source $source -Target $target
    $items = @($Content['workItems'] | ForEach-Object { Get-LinkedItemLine -Session $Session -Id $_ })
    $reviewers = @(Resolve-Reviewer -Session $Session -Name @($Content['reviewers']))
    $value = @{ RepositoryId = $repository.Id; Source = $source; Target = $target; Title = [string]$Content['title']; IsDraft = [bool]$Content['draft'] }
    if ($Content['description']) { $value.Description = [string]$Content['description'] }
    if ($items.Count) { $value.WorkItems = [long[]]@($Content['workItems']) }
    if ($reviewers.Count) { $value.Reviewers = [string[]]@($reviewers.Id) }
    $details = @(
        "Source: $source at commit $head"
        "Target: $target"
        "Title: $($Content['title'])"
        "Draft: $($Content['draft'] ? 'yes' : 'no. The policies of the target branch start, for example a build')"
        "Work items to link: $($items.Count ? ($items -join '; ') : 'none')"
        "Reviewers: $($reviewers.Count ? (($reviewers.Line -join '; ') + '. Each of them gets a notification') : 'none added by this change. Policies of the branch can add reviewers')"
        Get-MentionLine -Text "$($Content['title'])`n$($Content['description'])"
    )
    return [pscustomobject]@{
        Operation = 'PullRequestCreate'; Value = $value; RepositoryName = $repository.Name
        Existing = $active.Ids.Count ? "An active pull request from $source into $target exists already: $($active.Lines -join '; '). Azure DevOps allows only one. " +
        "Propose to update that one: a draft with ""operation"": ""pullRequestUpdate"" and ""pullRequest"": $($active.Ids[0])." : ''
        State = [ordered]@{
            repository = "$($repository.Name) $($repository.Id)"; source = "$source at $head"; target = $target; workItems = $items -join "`n"
            reviewers = @($reviewers | ForEach-Object Line) -join "`n"; duplicates = $active.Text
        }
        Show = [ordered]@{ Target = "A new pull request in the repository $($repository.Name)"; Details = $details -join "`n"; Text = [string]$Content['description'] }
        Picture = $null
    }
}

function Get-PullRequestUpdatePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $id = [long]$Content['pullRequest']
    $item = Invoke-AdoPipelineRead -Session $Session -Read PullRequest -Value @{ PullRequestId = $id }
    $repositoryId = [string](Get-AdoValue -Item $item -Path 'repository', 'id')
    if ($item -isnot [System.Collections.IDictionary] -or -not $item.Contains('pullRequestId') -or $repositoryId -notmatch $script:GuidPattern) {
        throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned an unexpected answer for the pull request. Nothing was sent.')
    }
    if ([string](Get-AdoValue -Item $item -Path 'repository', 'project', 'name') -ne $Session.Project) {
        throw (New-D365Error -Status 'config-error' -Message "Pull request $id is not in the Azure DevOps project $($Session.Project). Nothing was sent.")
    }
    $status = [string](Get-AdoValue -Item $item -Path 'status')
    if ($status -ne 'active') {
        throw (New-D365Error -Status 'config-error' -Message "Pull request $id is $(Get-SafeText -Text $status -MaxLength 30). Only an active pull request can be updated. Nothing was sent.")
    }
    $title = [string](Get-AdoValue -Item $item -Path 'title')
    $description = ([string](Get-AdoValue -Item $item -Path 'description')).Replace("`r`n", "`n")
    $source = [string](Get-AdoValue -Item $item -Path 'sourceRefName') -replace '\Arefs/heads/', ''
    $target = [string](Get-AdoValue -Item $item -Path 'targetRefName') -replace '\Arefs/heads/', ''
    $isDraft = (Get-AdoValue -Item $item -Path 'isDraft') -eq $true
    # Text from the service: the name of a branch can have characters that hide or reorder text.
    $sourceText = Get-SafeText -Text $source -MaxLength 250
    $targetText = Get-SafeText -Text $target -MaxLength 250
    $setBy = Get-AdoValue -Item $item -Path 'autoCompleteSetBy'
    $autoComplete = $null -eq $setBy ? 'off' : "on, set by $(Get-AdoText -Value (Get-AdoValue -Item $setBy -Path 'displayName') -MaxLength 80)"
    $repositoryName = Get-AdoText -Value (Get-AdoValue -Item $item -Path 'repository', 'name') -MaxLength 80
    $value = @{ RepositoryId = $repositoryId; PullRequestId = $id }
    $changes = [System.Collections.Generic.List[string]]::new()
    $text = ''
    if ($null -ne $Content['title'] -and $Content['title'] -cne $title) {
        $value.Title = [string]$Content['title']
        $changes.Add("Title: '$(Get-SafeText -Text $title -MaxLength 400)' -> '$($Content['title'])'")
    }
    if ($null -ne $Content['description'] -and $Content['description'] -cne $description) {
        $value.Description = [string]$Content['description']
        $text = [string]$Content['description']
        $changes.Add("Description: replaced. It had $($description.Length) characters, the new one has $($text.Length): see Text")
    }
    if ($null -ne $Content['target'] -and $Content['target'] -cne $target) {
        $newTarget = [string]$Content['target']
        if ($newTarget -eq $source) { throw (New-D365Error -Status 'config-error' -Message 'The new target is the source branch. Nothing was sent.') }
        $null = Get-BranchHead -Session $Session -RepositoryId $repositoryId -Branch $newTarget -Label 'new target'
        $active = Get-ActivePullRequest -Session $Session -RepositoryId $repositoryId -Source $source -Target $newTarget
        if ($active.Ids.Count) {
            throw (New-D365Error -Status 'duplicate' -Message "An active pull request from $source into $newTarget exists already: $($active.Lines -join '; '). Nothing was sent.")
        }
        $value.Target = $newTarget
        $changes.Add("Target branch: $targetText -> $newTarget. Policies and required reviewers of the new branch apply")
    }
    if ($null -ne $Content['draft'] -and [bool]$Content['draft'] -ne $isDraft) {
        $value.IsDraft = [bool]$Content['draft']
        $changes.Add($isDraft ? 'Draft: yes -> no. The pull request is published: its reviewers get a notification, and policies start' : 'Draft: no -> yes')
    }
    if (-not $changes.Count) {
        throw (New-D365Error -Status 'config-error' -Message "Pull request $id has these values already. Nothing was sent.")
    }
    $mentions = Get-MentionLine -Text "$($value['Title'])`n$($value['Description'])"
    if ($mentions) { $changes.Add($mentions) }
    # The plugin never completes a pull request. With auto-complete on, Azure DevOps does, as soon as nothing blocks it.
    $warning = $autoComplete -ne 'off' -and ($value.ContainsKey('Target') -or ($value.ContainsKey('IsDraft') -and -not $value.IsDraft)) ?
    "AUTO-COMPLETE is $($autoComplete): after this change, Azure DevOps can complete the pull request into $($value.ContainsKey('Target') ? $value.Target : $targetText) by itself, as soon as no policy blocks it." : ''
    return [pscustomobject]@{
        Operation = 'PullRequestUpdate'; Value = $value; RepositoryName = $repositoryName; Existing = ''
        State = [ordered]@{
            pullRequest = "$id in $repositoryName $repositoryId"; status = $status; title = $title; description = Get-ChangeTextHash -Text $description
            source = $source; target = $target; draft = "$isDraft"; autoComplete = $autoComplete; changes = $changes -join "`n"; duplicates = 'none'
        }
        Show = [ordered]@{
            Target = "Pull request ${id}: $(Get-SafeText -Text $title -MaxLength 150) (repository $repositoryName, $sourceText into $targetText, $($isDraft ? 'draft' : 'published'))"
            Details = $changes -join "`n"; Text = $text; Warning = $warning
        }
        Picture = $null
    }
}

function Get-PipelineRunPlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $id = [long]$Content['pipeline']
    $definition = Invoke-AdoPipelineRead -Session $Session -Read BuildDefinition -Value @{ DefinitionId = $id }
    if ($definition -isnot [System.Collections.IDictionary] -or [string](Get-AdoValue -Item $definition -Path 'id') -ne "$id") {
        throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned an unexpected answer for the pipeline. Nothing was sent.')
    }
    $name = Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'name') -MaxLength 100
    $isYaml = [string](Get-AdoValue -Item $definition -Path 'process', 'type') -eq '2'
    $queue = [string](Get-AdoValue -Item $definition -Path 'queueStatus')
    if ($queue -eq 'disabled') { throw (New-D365Error -Status 'config-error' -Message "The pipeline $name (ID $id) is disabled. Nothing was sent.") }
    $repositoryType = [string](Get-AdoValue -Item $definition -Path 'repository', 'type')
    $repositoryId = [string](Get-AdoValue -Item $definition -Path 'repository', 'id')
    if ($repositoryType -ne 'TfsGit' -or $repositoryId -notmatch $script:GuidPattern) {
        throw (New-D365Error -Status 'config-error' -Message (
                "The pipeline $name (ID $id) builds from a repository of the type '$(Get-SafeText -Text $repositoryType -MaxLength 30)'. This version starts a run only " +
                'for an Azure Repos Git repository, where it can read the branch and the exact commit first. Nothing was sent.'))
    }
    $branch = [string]$Content['branch']
    if (-not $branch) { $branch = [string](Get-AdoValue -Item $definition -Path 'repository', 'defaultBranch') -replace '\Arefs/heads/', '' }
    if ($branch -notmatch $script:BranchPattern) { throw (New-D365Error -Status 'config-error' -Message "The pipeline has no default branch that this script accepts. Add ""branch"" to the draft. Nothing was sent.") }
    $commit = Get-BranchHead -Session $Session -RepositoryId $repositoryId -Branch $branch -Label 'run'
    $stagesToSkip = @($Content['stagesToSkip'])
    $wanted = $Content['parameters']
    $wantedNames = @($wanted.get_Keys())   # not .Count or .Keys: a parameter can have such a name
    if (-not $isYaml -and ($stagesToSkip.Count -or $wantedNames.Count)) {
        throw (New-D365Error -Status 'config-error' -Message "The pipeline $name (ID $id) is a classic build pipeline: it has no parameters or stages to skip. Nothing was sent.")
    }

    # The parameters and the stages of a YAML pipeline are in its YAML file, which isn't read. The newest runs show them.
    $runs = @(Get-AdoList -What 'the newest runs' -Name 'value' -Answer (Invoke-AdoPipelineRead -Session $Session -Read RecentBuilds -Value @{ DefinitionId = $id; Top = 20 }))
    $waiting = @($runs | Where-Object {
            [string](Get-AdoValue -Item $_ -Path 'status') -in 'notStarted', 'inProgress', 'postponed' -and [string](Get-AdoValue -Item $_ -Path 'sourceBranch') -ceq "refs/heads/$branch"
        } | ForEach-Object { Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'id') } | Sort-Object)
    $parameters = [ordered]@{}
    $defaults = @()
    if ($wantedNames.Count) {
        $withList = @($runs | Where-Object { (Get-AdoValue -Item $_ -Path 'templateParameters') -is [System.Collections.IDictionary] -and @($_['templateParameters'].get_Keys()).Count })
        if (-not $withList.Count) {
            throw (New-D365Error -Status 'config-error' -Message (
                    "The newest $($runs.Count) runs of the pipeline $name (ID $id) show no parameters, so the names can't be checked. Start the run without parameters, or in Azure DevOps. Nothing was sent."))
        }
        $known = @($withList[0]['templateParameters'].get_Keys() | ForEach-Object { [string]$_ })
        foreach ($key in $wantedNames) {
            $match = @($known | Where-Object { $_ -eq $key })
            if ($match.Count -ne 1 -or $match[0] -notmatch $script:NamePattern) {
                throw (New-D365Error -Status 'config-error' -Message (
                        "The pipeline $name (ID $id) has no parameter '$key'. Its newest run has: $(Get-SafeText -Text (($known | Sort-Object) -join ', ') -MaxLength 400). Nothing was sent."))
            }
            $parameters[$match[0]] = [string]$wanted[$key]
        }
        $defaults = @($known | Where-Object { $_ -notin $wantedNames } | Sort-Object)
    }
    $stageText = 'not asked for a classic build pipeline'
    $stageNames = @()
    if ($isYaml) {
        $sameBranch = @($runs | Where-Object { [string](Get-AdoValue -Item $_ -Path 'sourceBranch') -ceq "refs/heads/$branch" })
        $model = $sameBranch.Count ? $sameBranch[0] : ($runs.Count ? $runs[0] : $null)
        if ($null -eq $model) { $stageText = 'not known: the pipeline has no run yet' }
        else {
            $modelId = Get-AdoText -Value (Get-AdoValue -Item $model -Path 'id')
            try {
                $records = @(Get-AdoList -What 'the timeline' -Name 'records' -Answer (Invoke-AdoPipelineRead -Session $Session -Read Timeline -Value @{ BuildId = $modelId }))
                $stageNames = @($records | Where-Object { [string](Get-AdoValue -Item $_ -Path 'type') -eq 'Stage' } |
                        Sort-Object { [int](Get-AdoValue -Item $_ -Path 'order') } | ForEach-Object { [string](Get-AdoValue -Item $_ -Path 'identifier') } | Where-Object { $_ -match $script:NamePattern })
                $from = "the run $modelId on $((Get-AdoText -Value (Get-AdoValue -Item $model -Path 'sourceBranch') -MaxLength 100) -replace '\Arefs/heads/', '')"
                $stageText = $stageNames.Count ? "$($stageNames -join ', ') (from $from; the YAML file of this branch can differ)" : "none in $from"
            } catch { $stageText = "not read: $(ConvertTo-OneLine -Text $_.Exception.Message)" }
        }
        $unknown = @($stagesToSkip | Where-Object { $_ -cnotin $stageNames })
        if ($unknown.Count) {
            throw (New-D365Error -Status 'config-error' -Message (
                    "The stage '$($unknown -join "', '")' isn't a stage of the newest run of the pipeline $name (ID $id). Stages: $stageText. Nothing was sent."))
        }
    }

    $notRead = [System.Collections.Generic.List[string]]::new()
    if ($isYaml -and -not $stageNames.Count) { $notRead.Add("The stages of this pipeline: $stageText") }
    $rows = @(Get-RunDeploymentRow -Session $Session -DefinitionId $id -PipelineName $name -IsYaml $isYaml -NotRead $notRead)
    $picture = ConvertTo-DeploymentPicture -Row $rows -NotRead $notRead.ToArray() -Config $Config -OwnStage @($stageNames | Where-Object { $_ -cnotin $stagesToSkip })
    $skippedProduction = @($stagesToSkip | Where-Object { Test-ProductionName -Name $_ -Config $Config })
    $kind = $isYaml ? 'YAML pipeline' : 'classic build pipeline'
    # One line for each parameter: a value can have any text, but no line break.
    $parameterText = $wantedNames.Count ? (@($parameters.GetEnumerator() | ForEach-Object { "$($_.Key) = $($_.Value)" }) -join "`n  ") : 'none: the pipeline uses its default values'
    $details = @(
        "Branch: $branch"
        "Commit: $commit (the newest commit of the branch now; the run uses exactly this one)"
        "Parameters: $parameterText"
        if ($defaults.Count) { "Parameters that aren't given keep their default value, which isn't read: $(Get-SafeText -Text ($defaults -join ', ') -MaxLength 400)" }
        "Stages to skip: $($stagesToSkip.Count ? ($stagesToSkip -join ', ') : 'none')$($skippedProduction.Count ? '' : '. No stage with a production name is skipped')"
        "Stages of the pipeline: $stageText"
        "Runs of this pipeline on this branch that wait or run now: $($waiting.Count ? ($waiting -join ', ') : 'none')"
        if ($queue -eq 'paused') { 'The pipeline is paused: the run waits in the queue until someone resumes the pipeline.' }
        "Not read: pipelines that start after this one, release pipelines of other projects, and what is only in YAML files: triggers, conditions, environments and other repositories, of which the run can take the newest code."
    )
    $value = $isYaml ? @{ PipelineId = $id; Branch = $branch; Commit = $commit } : @{ DefinitionId = $id; Branch = $branch; Commit = $commit }
    if ($wantedNames.Count) { $value.Parameters = $parameters }
    if ($stagesToSkip.Count) { $value.StagesToSkip = [string[]]$stagesToSkip }
    return [pscustomobject]@{
        Operation = $isYaml ? 'PipelineRun' : 'BuildQueue'; Value = $value; RepositoryName = ''; Existing = ''
        State = [ordered]@{
            pipeline = "$name (ID $id), $kind, revision $(Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'revision')), queue $(Get-SafeText -Text $queue -MaxLength 20)"
            branch = "$branch at $commit"; parameters = $parameterText; stagesToSkip = $stagesToSkip -join ', '; stages = $stageNames -join ', '; deployment = $picture.Print
            duplicates = $waiting.Count ? ($waiting -join ', ') : 'none'
        }
        Show = [ordered]@{
            Target = "$name (ID $id), $kind, repository $(Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'repository', 'name') -MaxLength 80)"
            Details = @($details) -join "`n"; Text = ''
        }
        Picture = $picture
    }
}

function Get-ReleaseCreatePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $id = [long]$Content['releaseDefinition']
    $buildId = [long]$Content['build']
    $definition = Invoke-AdoPipelineRead -Session $Session -Read ReleaseDefinition -Value @{ DefinitionId = $id }
    $build = Invoke-AdoPipelineRead -Session $Session -Read Build -Value @{ BuildId = $buildId }
    if ($definition -isnot [System.Collections.IDictionary] -or [string](Get-AdoValue -Item $definition -Path 'id') -ne "$id" -or
        $build -isnot [System.Collections.IDictionary] -or [string](Get-AdoValue -Item $build -Path 'id') -ne "$buildId") {
        throw (New-D365Error -Status 'failed' -Message 'Azure DevOps returned an unexpected answer for the release pipeline or the build. Nothing was sent.')
    }
    $name = Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'name') -MaxLength 100
    $number = [string](Get-AdoValue -Item $build -Path 'buildNumber')
    $result = [string](Get-AdoValue -Item $build -Path 'result')
    $buildPipeline = "$(Get-AdoText -Value (Get-AdoValue -Item $build -Path 'definition', 'name') -MaxLength 100) (ID $(Get-AdoText -Value (Get-AdoValue -Item $build -Path 'definition', 'id')))"
    if ([string](Get-AdoValue -Item $build -Path 'status') -ne 'completed' -or $result -notin 'succeeded', 'partiallySucceeded' -or (Get-AdoValue -Item $build -Path 'deleted') -eq $true) {
        throw (New-D365Error -Status 'config-error' -Message (
                "Build $buildId of $buildPipeline is $(Get-SafeText -Text ([string](Get-AdoValue -Item $build -Path 'status')) -MaxLength 30) with the result " +
                "'$(Get-SafeText -Text $result -MaxLength 30)', or it was deleted. A release is created only from a finished build that succeeded. Nothing was sent."))
    }
    $artifacts = @(Get-AdoValue -Item $definition -Path 'artifacts' | Where-Object { $_ -is [System.Collections.IDictionary] })
    $describe = {
        param($Artifact)
        "$(Get-AdoText -Value (Get-AdoValue -Item $Artifact -Path 'alias') -MaxLength 80): $(Get-AdoText -Value (Get-AdoValue -Item $Artifact -Path 'type') -MaxLength 40) " +
        "$(Get-AdoText -Value (Get-AdoValue -Item $Artifact -Path 'definitionReference', 'definition', 'name') -MaxLength 100), default version " +
        "$(Get-AdoText -Value (Get-AdoValue -Item $Artifact -Path 'definitionReference', 'defaultVersionType', 'name') -MaxLength 80)"
    }
    $own = @($artifacts | Where-Object {
            $project = [string](Get-AdoValue -Item $_ -Path 'definitionReference', 'project', 'name')
            [string](Get-AdoValue -Item $_ -Path 'type') -eq 'Build' -and (-not $project -or $project -eq $Session.Project) -and
            [string](Get-AdoValue -Item $_ -Path 'definitionReference', 'definition', 'id') -eq [string](Get-AdoValue -Item $build -Path 'definition', 'id')
        })
    $alias = $own.Count -eq 1 ? [string](Get-AdoValue -Item $own[0] -Path 'alias') : ''
    $line = '\A[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]{1,400}\z'
    if ($own.Count -ne 1 -or $alias -notmatch $line -or $number -notmatch $line) {
        throw (New-D365Error -Status 'config-error' -Message (
                "The release pipeline $name (ID $id) doesn't take builds of $buildPipeline exactly once. It takes: $(@($artifacts | ForEach-Object { & $describe $_ }) -join '; '). Nothing was sent."))
    }
    $others = @($artifacts | Where-Object { -not [object]::ReferenceEquals($_, $own[0]) } | ForEach-Object { & $describe $_ })

    $notRead = [System.Collections.Generic.List[string]]::new()
    $map = Get-AdoDeploymentMap -Session $Session -ReleaseDefinitionId "$id"
    foreach ($text in @($map.Incomplete)) { $notRead.Add($text) }
    # Releases of this build: one of them may come from an earlier attempt. Not the deployments: a release whose stages
    # are manual has none.
    $earlier = 'not read'
    try {
        $releases = @(Get-AdoList -What 'the releases' -Name 'value' -Answer (Invoke-AdoPipelineRead -Session $Session -Read Releases -Value @{ DefinitionId = $id; Top = 101 }))
        $found = @($releases | Where-Object {
                @(Get-AdoValue -Item $_ -Path 'artifacts' | Where-Object { [string](Get-AdoValue -Item $_ -Path 'definitionReference', 'version', 'id') -eq "$buildId" }).Count -gt 0
            } | ForEach-Object { "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 80) (ID $(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'id')))" } | Sort-Object -Unique)
        $earlier = $found.Count ? ($found -join ', ') : ($releases.Count -gt 100 ? 'none among the newest 100 releases' : 'none')
    } catch { $notRead.Add("The earlier releases of this build were not read: $(ConvertTo-OneLine -Text $_.Exception.Message)") }
    $picture = ConvertTo-DeploymentPicture -Row @($map.Rows) -NotRead $notRead.ToArray() -Config $Config -ForRelease
    $branch = Get-AdoText -Value (Get-AdoValue -Item $build -Path 'sourceBranch') -MaxLength 250
    $version = Get-AdoText -Value (Get-AdoValue -Item $build -Path 'sourceVersion') -MaxLength 60
    $details = @(
        "Build: $(Get-SafeText -Text $number -MaxLength 100) (ID $buildId) of $buildPipeline, result $result, finished $(Get-AdoText -Value (Get-AdoValue -Item $build -Path 'finishTime') -IsDate)"
        "Branch and commit of the build: $branch at $version"
        "Artifact of the release pipeline that gets this build: $(Get-SafeText -Text $alias -MaxLength 80)"
        "Other artifacts, which take their default version: $($others.Count ? ($others -join '; ') : 'none')"
        "Releases of this build: $earlier"
    )
    $value = @{ DefinitionId = $id; Alias = $alias; BuildId = $buildId; BuildNumber = $number }
    if ($Content['description']) { $value.Description = [string]$Content['description'] }
    return [pscustomobject]@{
        Operation = 'ReleaseCreate'; Value = $value; RepositoryName = ''; Existing = ''
        State = [ordered]@{
            releaseDefinition = "$name (ID $id), revision $(Get-AdoText -Value (Get-AdoValue -Item $definition -Path 'revision'))"
            build = "$number (ID $buildId) of $buildPipeline, $result, $branch at $version"; alias = $alias; others = $others -join "`n"
            deployment = $picture.Print; duplicates = $earlier
        }
        Show = [ordered]@{ Target = "A new release of the release pipeline $name (ID $id)"; Details = $details -join "`n"; Text = [string]$Content['description'] }
        Picture = $picture
    }
}

function Get-AdoChangePlan {
    # Reads everything that one change needs. Used by the preview and again just before the request. Only reads.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $plan = switch -CaseSensitive ([string]$Content['operation']) {
        'pullRequestCreate' { Get-PullRequestCreatePlan -Session $Session -Content $Content }
        'pullRequestUpdate' { Get-PullRequestUpdatePlan -Session $Session -Content $Content }
        'pipelineRun' { Get-PipelineRunPlan -Session $Session -Config $Config -Content $Content }
        'releaseCreate' { Get-ReleaseCreatePlan -Session $Session -Config $Config -Content $Content }
        default { throw (New-D365Error -Status 'draft-error' -Message 'The draft has an operation that this plugin does not have. Nothing was sent.') }
    }
    # A value that the write refuses must stop here. After the draft is marked as sent, the result would be "unknown".
    Invoke-AdoChangeWrite -Session $Session -Operation $plan.Operation -Value $plan.Value -Execute $script:ExecuteWord[[string]$Content['operation']] -CheckOnly
    return $plan
}

#endregion

#region Preview and send

function New-ChangeRow {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    # Warning is first: a production stage that starts by itself must be the first line of the preview.
    return [ordered]@{
        Warning = ''; Project = $Config.Name; AdoProject = ''; Account = ''; Operation = ''; Status = ''; Target = ''; Details = ''; Deploys = ''
        Production = ''; AlsoStarts = ''; NotRead = ''; Text = ''; Duplicates = ''; SentBefore = ''; Draft = ''; ExecuteWord = ''; Id = ''; Url = ''
        Verified = ''; Note = ''
    }
}

function Set-ChangeRowPlan {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Row, [Parameter(Mandatory)][pscustomobject]$Plan)
    foreach ($name in 'Target', 'Details', 'Text') { $Row[$name] = $Plan.Show[$name] }
    $Row.Duplicates = [string]$Plan.State['duplicates']
    if ($Plan.Show['Warning']) { $Row.Warning = $Plan.Show['Warning'] }
    if ($Plan.Picture) { foreach ($name in 'Warning', 'Deploys', 'Production', 'AlsoStarts', 'NotRead') { $Row[$name] = $Plan.Picture.$name } }
}

function New-AdoChangeDraft {
    <#
    .SYNOPSIS
        The preview: checks a draft against the project, saves it, and shows everything that would be changed and
        what it would start. Sends no write request.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][pscustomobject]$Entry,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Content,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][string]$Folder
    )
    $row = New-ChangeRow -Config $Config
    $row.AdoProject = "$($Entry.Organization)/$($Entry.Project)"
    $row.Operation = [string]$Content['operation']
    $session = New-AdoSession -Config $Config -Entry $Entry
    try {
        $row.Account = $session.Account
        $plan = Get-AdoChangePlan -Session $session -Config $Config -Content $Content
    } finally {
        Remove-AdoSession -Session $session
    }
    Set-ChangeRowPlan -Row $row -Plan $plan
    if ($plan.Existing) {
        # No draft is saved: Azure DevOps would refuse the request.
        $row.Status = 'duplicate'
        $row.Note = "$($plan.Existing) No draft was saved. Nothing was written."
        return [pscustomobject]$row
    }
    $target = [ordered]@{ organization = $Entry.Organization; project = $Entry.Project; account = $session.Account }
    $hash = Save-ChangeDraft -Kind $script:Kind -Operation $row.Operation -ProjectFolder $ProjectFolder -Target $target -Content $Content `
        -State $plan.State -Folder $Folder -WhatIf:$WhatIfPreference
    if (-not $WhatIfPreference) {
        # The send reads the saved draft with these checks. A draft that it would refuse must fail here, before the user is asked.
        try {
            $null = Test-AdoChangeContent -Draft (Read-ChangeDraft -Hash $hash -Folder $Folder -Kind $script:Kind).Content
        } catch {
            Remove-Item -LiteralPath (Join-Path $Folder "$hash.json") -Force -ErrorAction SilentlyContinue
            throw (New-D365Error -Status 'draft-error' -Message (
                    ($_.Exception.Message -replace ' Nothing was sent\.\z', '') + ' No draft was saved. Nothing was sent.'))
        }
    }
    $row.Status = 'preview'
    $sent = Get-ChangeDraftSentTime -Hash $hash -Folder $Folder
    $row.SentBefore = $sent ? "Yes, on $($sent.ToString('yyyy-MM-dd HH:mm')). Don't send it again unless the user asks." : 'no'
    $row.Draft = $hash
    $row.ExecuteWord = $script:ExecuteWord[$row.Operation]
    $row.Note = 'Nothing was written. ' + ($row.Duplicates -notlike 'none*' ? 'Duplicates is not empty: say it in the question. ' : '') +
    ($row.Warning ? 'Start the question with the Warning. ' : '')
    return [pscustomobject]$row
}

function Complete-AdoChange {
    <#
    .SYNOPSIS
        Sends a saved draft: one pull request, one update of a pull request, one run or one release. Reads
        everything again first, and it must be as in the preview.
    .DESCRIPTION
        Errors mean that nothing was written. After the request, problems are in the result, never in an error.
    .PARAMETER Execute
        The exact word of the draft's operation: AdoPullRequestCreate, AdoPullRequestUpdate, AdoPipelineRun or
        AdoReleaseCreate.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][ValidateSet('AdoPullRequestCreate', 'AdoPullRequestUpdate', 'AdoPipelineRun', 'AdoReleaseCreate', IgnoreCase = $false)][string]$Execute
    )
    $null = Get-Command -Name 'Get-AdoText', 'Get-AdoValue', 'Invoke-AdoChangeWrite', 'Invoke-AdoPipelineRead', 'Invoke-AdoReleaseRead' -CommandType Function -ErrorAction Stop
    $context = @{ Config = $Config; Session = $null; Plan = $null }
    $readState = {
        param($Draft, $Context)
        try {
            $content = Test-AdoChangeContent -Draft $Draft.Content
        } catch {
            throw (New-D365Error -Status 'draft-error' -Message "The saved draft is not valid: $($_.Exception.Message) Nothing was sent.")
        }
        $entries = @(Select-AdoEntry -Config $Context.Config -Organization $Draft.Target['organization'] -Project $Draft.Target['project'])
        if ($entries.Count -ne 1) {
            throw (New-D365Error -Status 'config-error' -Message "$($Draft.Target['organization'])/$($Draft.Target['project']) matches $($entries.Count) entries. Nothing was sent.")
        }
        $Context.Session = New-AdoSession -Config $Context.Config -Entry $entries[0]
        if ($Context.Session.Account -ne $Draft.Target['account']) {
            throw (New-D365Error -Status 'wrong-identity' -Message (
                    "The draft is for $($Draft.Target['account']), but the project now uses $($Context.Session.Account). Nothing was sent."))
        }
        $Context.Plan = Get-AdoChangePlan -Session $Context.Session -Config $Context.Config -Content $content
        return $Context.Plan.State
    }
    $send = {
        param($Draft, $Context)
        Invoke-AdoChangeWrite -Session $Context.Session -Operation $Context.Plan.Operation -Value $Context.Plan.Value -Execute $script:ExecuteWord[$Draft.Operation]
    }
    $readBack = {
        param($Draft, $Context, $Result)
        $session = $Context.Session
        $value = $Context.Plan.Value
        $wrong = [System.Collections.Generic.List[string]]::new()
        $extra = ''
        if (-not [long]$Result.Id) { return 'no: Azure DevOps returned no ID' }
        if ($Draft.Operation -like 'pullRequest*') {
            $item = Invoke-AdoPipelineRead -Session $session -Read PullRequest -Value @{ PullRequestId = [long]$Result.Id }
            if ($value.ContainsKey('Title') -and [string](Get-AdoValue -Item $item -Path 'title') -cne $value.Title) { $wrong.Add('title') }
            if ($value.ContainsKey('Description') -and ([string](Get-AdoValue -Item $item -Path 'description')).Replace("`r`n", "`n") -cne $value.Description) { $wrong.Add('description') }
            if ($value.ContainsKey('Source') -and [string](Get-AdoValue -Item $item -Path 'sourceRefName') -cne "refs/heads/$($value.Source)") { $wrong.Add('source') }
            if ($value.ContainsKey('Target') -and [string](Get-AdoValue -Item $item -Path 'targetRefName') -cne "refs/heads/$($value.Target)") { $wrong.Add('target') }
            if ($value.ContainsKey('IsDraft') -and ((Get-AdoValue -Item $item -Path 'isDraft') -eq $true) -ne $value.IsDraft) { $wrong.Add('draft') }
            if ([string](Get-AdoValue -Item $item -Path 'status') -ne 'active') { $wrong.Add('status') }
        } elseif ($Draft.Operation -eq 'pipelineRun') {
            $item = Invoke-AdoPipelineRead -Session $session -Read Build -Value @{ BuildId = [long]$Result.Id }
            $definitionId = $value.ContainsKey('PipelineId') ? $value.PipelineId : $value.DefinitionId
            if ([string](Get-AdoValue -Item $item -Path 'definition', 'id') -ne "$definitionId") { $wrong.Add('pipeline') }
            if ([string](Get-AdoValue -Item $item -Path 'sourceBranch') -cne "refs/heads/$($value.Branch)") { $wrong.Add('branch') }
            if ([string](Get-AdoValue -Item $item -Path 'sourceVersion') -cne $value.Commit) { $wrong.Add('commit') }
            $extra = "; the run is $(Get-AdoText -Value (Get-AdoValue -Item $item -Path 'status') -MaxLength 30)"
        } else {
            $item = Invoke-AdoReleaseRead -Session $session -RelativeUrl "releases/$([long]$Result.Id)?api-version=7.1"
            if ([string](Get-AdoValue -Item $item -Path 'releaseDefinition', 'id') -ne "$($value.DefinitionId)") { $wrong.Add('release pipeline') }
            $artifact = @(Get-AdoValue -Item $item -Path 'artifacts' | Where-Object { [string](Get-AdoValue -Item $_ -Path 'alias') -ceq $value.Alias })
            if ($artifact.Count -ne 1 -or [string](Get-AdoValue -Item $artifact[0] -Path 'definitionReference', 'version', 'id') -ne "$($value.BuildId)") { $wrong.Add('build') }
            $stages = @(Get-AdoValue -Item $item -Path 'environments' | Where-Object { $_ -is [System.Collections.IDictionary] } | ForEach-Object {
                    "$(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'name') -MaxLength 80) $(Get-AdoText -Value (Get-AdoValue -Item $_ -Path 'status') -MaxLength 30)"
                })
            $extra = "; stages now: $($stages.Count ? ($stages -join ', ') : 'not in the answer')"
        }
        return ($wrong.Count ? "no: it differs from the draft in: $($wrong -join ', ')" : 'yes') + $extra
    }
    try {
        $result = Complete-ChangeDraft -Hash $Hash -Folder $Folder -Kind $script:Kind -ProjectFolder $ProjectFolder -Execute $Execute `
            -ExecuteWord $script:ExecuteWord -ReadState $readState -Send $send -ReadBack $readBack -Context $context -WhatIf:$WhatIfPreference
        if ($null -eq $result) { return }   # -WhatIf
        $row = New-ChangeRow -Config $Config
        $row.Status = $result.Status
        $row.Operation = $result.Operation
        $row.Draft = $Hash
        $row.Id = $result.Id
        $row.Verified = $result.Verified
        $row.Note = $result.Note
        try {
            $draft = $result.DraftData
            $row.AdoProject = "$($draft.Target['organization'])/$($draft.Target['project'])"
            $row.Account = $draft.Target['account']
            Set-ChangeRowPlan -Row $row -Plan $context.Plan
            $row.Warning = ''
            if ($result.Id) {
                $web = $context.Session.WebUrl
                $row.Url = switch -Wildcard ($result.Operation) {
                    'pullRequest*' { "$web/_git/$([uri]::EscapeDataString($context.Plan.RepositoryName))/pullrequest/$($result.Id)" }
                    'pipelineRun' { "$web/_build/results?buildId=$($result.Id)" }
                    'releaseCreate' { "$web/_releaseProgress?releaseId=$($result.Id)" }
                }
            }
            if ($result.Status -eq 'unknown') {
                $row.Note += switch -Wildcard ($result.Operation) {
                    'pullRequest*' { ' Read the pull requests with Get-AdoPullRequest.ps1 first.' }
                    'pipelineRun' { ' Read the newest runs with Get-AdoPipeline.ps1 -Builds first.' }
                    'releaseCreate' { ' To read it, make a new preview of the same draft file first: Duplicates lists every release of this build. It sends nothing.' }
                }
            }
        } catch {
            Write-Verbose "A detail of the result was not shown: $($_.Exception.Message)"
        }
        return [pscustomobject]$row
    } finally {
        if ($context.Session) {
            try { Remove-AdoSession -Session $context.Session } catch { Write-Verbose "The session was not closed: $($_.Exception.Message)" }
        }
    }
}

#endregion

Export-ModuleMember -Function 'Complete-AdoChange', 'Get-AdoChangeDraftFolder', 'New-AdoChangeDraft', 'Read-AdoChangeInput', 'Test-AdoChangeContent'
