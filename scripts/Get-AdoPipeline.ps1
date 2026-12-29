#Requires -Version 7.4
<#
.SYNOPSIS
    Reads builds and classic releases of the project's Azure DevOps project: what was built and deployed, and why it
    failed. Read-only.
.DESCRIPTION
    Without options, lists the build pipelines with their last completed build. -Builds lists recent builds, of all
    pipelines, of one (-DefinitionId) or of those with a text in their name (-Name). -BuildId shows the failed steps of one build with their error messages, -Releases lists the classic release
    pipelines with the builds that feed them and their stages, -ReleaseDefinitionId shows the latest deployments, and
    -ReleaseId shows the failed tasks of one release. Variables, task inputs and logs are never read or shown. It
    never signs in, never queues a build or creates a release.
.PARAMETER Name
    A part of the pipeline name. With -Builds: the recent builds of the pipelines whose name has this text. If
    several match, Note names them, and -Top counts the builds of all of them together.
.PARAMETER DefinitionId
    The ID of a build pipeline, for -Builds.
.EXAMPLE
    .\Get-AdoPipeline.ps1 -ProjectFolder C:\CodeRepo\Contoso -Builds -Failed
.EXAMPLE
    .\Get-AdoPipeline.ps1 -ProjectFolder C:\CodeRepo\Contoso -Builds -Name 'nightly'
.EXAMPLE
    .\Get-AdoPipeline.ps1 -ProjectFolder C:\CodeRepo\Contoso -BuildId 1234
.EXAMPLE
    .\Get-AdoPipeline.ps1 -ProjectFolder C:\CodeRepo\Contoso -ReleaseDefinitionId 5
#>
[CmdletBinding(DefaultParameterSetName = 'Definitions')]
param(
    [Parameter(ParameterSetName = 'Definitions')][Parameter(ParameterSetName = 'Builds')][Parameter(ParameterSetName = 'Releases')][string]$Name,
    [Parameter(Mandatory, ParameterSetName = 'Builds')][switch]$Builds,
    [Parameter(ParameterSetName = 'Builds')][string]$DefinitionId,
    [Parameter(ParameterSetName = 'Builds')][switch]$Failed,
    [Parameter(Mandatory, ParameterSetName = 'Build')][string]$BuildId,
    [Parameter(Mandatory, ParameterSetName = 'Releases')][switch]$Releases,
    [Parameter(Mandatory, ParameterSetName = 'Deployments')][string]$ReleaseDefinitionId,
    [Parameter(Mandatory, ParameterSetName = 'Release')][string]$ReleaseId,
    [Parameter(ParameterSetName = 'Builds')][Parameter(ParameterSetName = 'Deployments')][ValidateRange(1, 50)][int]$Top = 10,
    [string]$AdoProject,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoPipeline') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }
$null = $Builds, $Releases   # these switches only choose the parameter set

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
    switch ($PSCmdlet.ParameterSetName) {
        'Definitions' {
            $result = Get-AdoBuildDefinitionList -Session $session -Name $Name
            $rows = $result.Rows
            $summary.MoreRows = $result.HasMore ? 'yes' : 'no'
        }
        'Builds' {
            $result = Get-AdoBuildList -Session $session -DefinitionId $DefinitionId -Name $Name -Failed:$Failed -Top $Top
            $rows = $result.Rows
            $summary.MoreRows = $result.HasMore ? 'yes' : 'no'
            $summary.Note = $result.Note
        }
        'Build' {
            $result = Get-AdoBuildFailure -Session $session -BuildId $BuildId
            foreach ($property in $result.Build.PSObject.Properties) { $summary["Build$($property.Name)"] = $property.Value }
            $rows = $result.Steps
            # Without a timeline, the steps weren't read. That must not look like "0 failed steps".
            $summary.FailedSteps = $result.TimelineNote ? 'not read' : @($rows).Count
            $summary.Note = $result.TimelineNote ? $result.TimelineNote :
            'Error messages come from the build timeline. The logs weren''t read: open the build in Azure DevOps for the full log.'
        }
        'Releases' {
            $result = Get-AdoReleaseDefinitionList -Session $session -Name $Name
            $rows = $result.Rows
            $summary.MoreRows = $result.HasMore ? 'yes' : 'no'
        }
        'Deployments' {
            $result = Get-AdoDeploymentList -Session $session -DefinitionId $ReleaseDefinitionId -Top $Top
            $rows = $result.Rows
            $summary.MoreRows = $result.HasMore ? 'yes' : 'no'
            $summary.Note = 'The latest attempt of each deployment, newest first. A stage that isn''t listed may have older deployments.'
        }
        'Release' {
            $result = Get-AdoReleaseFailure -Session $session -ReleaseId $ReleaseId
            $summary.Release = $result.Release
            $summary.ReleasePipeline = $result.Pipeline
            $summary.Stages = (@($result.Stages | ForEach-Object { "$($_.Stage): $($_.Status)" }) -join "`n")
            $rows = $result.Tasks
            $summary.FailedTasks = @($rows).Count
        }
    }
} catch {
    $summary.Status = Get-D365ErrorStatus -ErrorRecord $_
    $summary.Note = ConvertTo-OneLine -Text $_.Exception.Message
    $rows = @()
} finally {
    if ($session) { Remove-AdoSession -Session $session }
}
$summary.Rows = $summary.Status -eq 'ok' ? @($rows).Count : 'not read'
[pscustomobject]$summary
$rows
Save-D365Usage -Result $summary
