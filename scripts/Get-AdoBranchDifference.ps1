#Requires -Version 7.4
<#
.SYNOPSIS
    Lists the commits and completed pull requests of one Git branch whose commit ID is not in another branch.
    Read-only.
.DESCRIPTION
    A commit ID that is not in the target doesn't prove that the change is not there: after a squash merge or a
    cherry-pick, the same change has another commit ID. So each row has a Finding: "commit ID not in <target>", and
    whether a commit that is only in the target has the same title. The script never decides that a change is in the
    target or not.
    The summary has the newest commit of both branches, how many commits are only in each of them, and the open pull
    requests from the source into the target. The script stops when the answers of Azure DevOps don't fit the two
    branches, because then it isn't proven which branch a commit is in. It never signs in and changes nothing.
.PARAMETER Source
    The branch that has the changes, such as main.
.PARAMETER Target
    The branch that may not have them yet, such as release/2026.1.
.PARAMETER Repository
    The Git repository. Needed only if the project has several.
.PARAMETER Top
    How many commits to show, newest first, up to 200.
.PARAMETER AdoProject
    Needed if d365-project.json has several Azure DevOps projects: name or organization/project.
.EXAMPLE
    .\Get-AdoBranchDifference.ps1 -ProjectFolder C:\CodeRepo\Contoso -Source main -Target release/2026.1
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$Target,
    [string]$Repository,
    [ValidateRange(1, 200)][int]$Top = 50,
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
    $result = Get-AdoBranchDifference -Session $session -Source $Source -Target $Target -Repository $Repository -Top $Top
    foreach ($name in 'Repository', 'Source', 'Target', 'SourceHead', 'TargetHead', 'OnlyInSource', 'OnlyInTarget', 'OpenPullRequests', 'Note') { $summary[$name] = $result.$name }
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
