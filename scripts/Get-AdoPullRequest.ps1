#Requires -Version 7.4
<#
.SYNOPSIS
    Reads the pull requests of the project's Azure DevOps project, or one pull request with its reviewers, votes,
    policies, linked work items and what blocks its completion. Read-only.
.DESCRIPTION
    Without -PullRequestId: the pull requests, newest first, with the votes of their reviewers. MoreRows says if
    there are more.
    With -PullRequestId: Blockers has each thing that blocks completion or can block it: a draft, merge conflicts, a
    required reviewer who hasn't approved, a vote against it, and each required policy that isn't fulfilled. The
    rows are the reviewers and the policies. The policies come from a preview API of Azure DevOps. If they were not
    read, PoliciesRead and the last blocker say so, and the status is incomplete.
    It never signs in, and never creates, changes, approves or completes a pull request.
.PARAMETER PullRequestId
    The number of the pull request.
.PARAMETER State
    For the list: active (default), completed, abandoned or all.
.PARAMETER TargetBranch
    For the list: only pull requests into this branch, such as main.
.PARAMETER Repository
    For the list: only pull requests of this Git repository.
.PARAMETER AdoProject
    Needed if d365-project.json has several Azure DevOps projects: name or organization/project.
.EXAMPLE
    .\Get-AdoPullRequest.ps1 -ProjectFolder C:\CodeRepo\Contoso
.EXAMPLE
    .\Get-AdoPullRequest.ps1 -ProjectFolder C:\CodeRepo\Contoso -State completed -TargetBranch main -Top 10
.EXAMPLE
    .\Get-AdoPullRequest.ps1 -ProjectFolder C:\CodeRepo\Contoso -PullRequestId 35
#>
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(Mandatory, ParameterSetName = 'One')][string]$PullRequestId,
    [Parameter(ParameterSetName = 'List')][ValidateSet('active', 'completed', 'abandoned', 'all')][string]$State = 'active',
    [Parameter(ParameterSetName = 'List')][string]$TargetBranch,
    [Parameter(ParameterSetName = 'List')][string]$Repository,
    [Parameter(ParameterSetName = 'List')][ValidateRange(1, 100)][int]$Top = 20,
    [string]$AdoProject,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoRun', 'AdoPullRequest') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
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
    if ($PSCmdlet.ParameterSetName -eq 'One') {
        $result = Get-AdoPullRequest -Session $session -PullRequestId $PullRequestId
        foreach ($property in $result.PullRequest.PSObject.Properties) { $summary["PullRequest$($property.Name)"] = $property.Value }
        $summary.Conclusion = $result.Conclusion
        $summary.Blockers = @($result.Blockers).Count ? (@($result.Blockers) -join "`n") : 'none found'
        $summary.PoliciesRead = $result.PoliciesRead
        $summary.WorkItems = $result.WorkItems
        $summary.Note = 'The policies come from a preview API of Azure DevOps.'
        $rows = $result.Rows
        if (@($result.Incomplete).Count) {
            $summary.Status = 'incomplete'
            $summary.NotRead = @($result.Incomplete) -join "`n"
        }
    } else {
        $result = Get-AdoPullRequestList -Session $session -Status $State -TargetBranch $TargetBranch -Repository $Repository -Top $Top
        $rows = $result.Rows
        $summary.MoreRows = $result.HasMore ? 'yes' : 'no'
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
