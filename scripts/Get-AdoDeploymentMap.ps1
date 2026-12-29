#Requires -Version 7.4
<#
.SYNOPSIS
    Shows what deploys where in the project's Azure DevOps project: which build feeds which release pipeline and
    stage, triggers, schedules with their time zone, approvals, disabled tasks and the last deployments. Read-only.
.DESCRIPTION
    The rows have a Kind:
    - Release: a classic release pipeline, what creates a release, and its schedule.
    - Source: a build or other source that feeds it, with its default version. Warning names the trap of the latest
      build of any branch.
    - Stage: when the stage starts, its schedule, who approves, the tasks that are disabled, the newest deployment
      and the newest one that succeeded, with the build and its branch.
    - Build: a build pipeline that feeds a release, with its triggers, schedules and why its last runs started.
    - Environment: an environment of YAML pipelines, with its checks and its newest deployment record.
    Without -ReleaseDefinitionId, the details of the first 5 release pipelines are read and the others are listed.
    A value that could not be read is "not read" or "not in the answer", never "none". The status is incomplete
    when a part was not read: NotRead names it.
    Variables and the inputs of tasks are never read or shown. It never signs in, and never creates a release or
    starts, approves or changes a deployment.
.PARAMETER ReleaseDefinitionId
    The ID of one classic release pipeline. Only this one is read, with all details.
.PARAMETER Name
    A part of the name of the release pipelines and environments to show.
.PARAMETER MaxDetails
    How many release pipelines to read with details, 1 to 20.
.PARAMETER MaxEnvironments
    How many environments of YAML pipelines to read, 1 to 50.
.PARAMETER AdoProject
    Needed if d365-project.json has several Azure DevOps projects: name or organization/project.
.EXAMPLE
    .\Get-AdoDeploymentMap.ps1 -ProjectFolder C:\CodeRepo\Contoso
.EXAMPLE
    .\Get-AdoDeploymentMap.ps1 -ProjectFolder C:\CodeRepo\Contoso -ReleaseDefinitionId 5
#>
[CmdletBinding(DefaultParameterSetName = 'All')]
param(
    [Parameter(Mandatory, ParameterSetName = 'One')][string]$ReleaseDefinitionId,
    [Parameter(ParameterSetName = 'All')][string]$Name,
    [Parameter(ParameterSetName = 'All')][ValidateRange(1, 20)][int]$MaxDetails = 5,
    [Parameter(ParameterSetName = 'All')][ValidateRange(1, 50)][int]$MaxEnvironments = 10,
    [string]$AdoProject,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoRun', 'AdoDeploymentMap') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$entries = @(Select-AdoEntry -Config $config -Name $AdoProject)
if ($entries.Count -gt 1) {
    $names = ($entries | ForEach-Object { "$($_.Organization)/$($_.Project)" }) -join ', '
    throw "Several Azure DevOps projects match: $names. Use -AdoProject 'organization/project'. Nothing was sent."
}
$entry = $entries[0]
$summary = [ordered]@{
    Project = $config.Name; AzureDevOps = "$($entry.Organization)/$($entry.Project)"; ReadAs = ''
    ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = 'ok'; Note = ''
}
$rows = @()
$session = $null
try {
    $session = New-AdoSession -Config $config -Entry $entry
    $summary.ReadAs = $session.Account
    $result = $ReleaseDefinitionId ? (Get-AdoDeploymentMap -Session $session -ReleaseDefinitionId $ReleaseDefinitionId) :
    (Get-AdoDeploymentMap -Session $session -Name $Name -MaxDetails $MaxDetails -MaxEnvironments $MaxEnvironments)
    $summary.ReleasePipelines = $result.Releases
    $summary.Environments = $result.Environments
    $caveat = 'A deployment that succeeded says only that the tasks of the stage succeeded. A task that sends a package to LCS or to the ' +
    'Power Platform can succeed when the package was only accepted: check in the environment that the update is finished. ' +
    'Times of a schedule are in the time zone of that schedule; all other times are UTC.'
    $summary.Note = (@($result.Notes) + $caveat) -join ' '
    $rows = $result.Rows
    if (@($result.Incomplete).Count) {
        $summary.Status = 'incomplete'
        $summary.NotRead = @($result.Incomplete) -join "`n"
    }
} catch {
    $summary.Status = Get-D365ErrorStatus -ErrorRecord $_
    $summary.Note = ConvertTo-OneLine -Text $_.Exception.Message
    $rows = @()
} finally {
    if ($session) { Remove-AdoSession -Session $session }
}
$summary.Rows = $summary.Status -in 'ok', 'incomplete' ? @($rows).Count : 'not read'
[pscustomobject]$summary
$rows
Save-D365Usage -Result $summary
