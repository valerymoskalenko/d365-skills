#Requires -Version 7.4
<#
.SYNOPSIS
    Reads one run of an Azure DevOps pipeline (a YAML run or a classic build): its stages and jobs, what it waits
    for, and with -Errors the real error from the log of the failed task. Read-only.
.DESCRIPTION
    Without -Errors: a summary of the run with its parameters and commit, then a row for each stage and job, for each
    task that failed, runs now or has a message, and for each approval or check that isn't finished. WaitsFor names
    what the run waits for.
    With -Errors: the messages from the timeline and the error lines from the logs of the failed tasks (the same
    error once, with its count, line number and a few lines around it), how many runs failed in a row, the first of
    them, the last good run, and the changes between those two. A log is read in parts, at most -MaxLogLines lines
    from its end, and only for the first 3 failed tasks. What looks like a secret is shown as (hidden).
    The status is incomplete when a part was not read: NotRead names it. It never signs in, and never starts, cancels
    or approves anything.
.PARAMETER BuildId
    The ID of the run: the number after buildId= in its link. A run of a YAML pipeline has such an ID too.
.PARAMETER WaitSeconds
    Read the run again every 15 seconds until it is finished, for at most this time (up to 540). It stops at once
    when the run waits for an approval. If the run isn't finished, run the same command again.
.PARAMETER MaxLogLines
    With -Errors: how many lines to read from the end of each log, 1,000 to 200,000.
.PARAMETER AdoProject
    Needed if d365-project.json has several Azure DevOps projects: name or organization/project.
.EXAMPLE
    .\Get-AdoRun.ps1 -ProjectFolder C:\CodeRepo\Contoso -BuildId 1234
.EXAMPLE
    .\Get-AdoRun.ps1 -ProjectFolder C:\CodeRepo\Contoso -BuildId 1234 -WaitSeconds 480
.EXAMPLE
    .\Get-AdoRun.ps1 -ProjectFolder C:\CodeRepo\Contoso -BuildId 1234 -Errors
#>
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Mandatory)][string]$BuildId,
    [Parameter(Mandatory, ParameterSetName = 'Errors')][switch]$Errors,
    [Parameter(ParameterSetName = 'Run')][ValidateRange(0, 540)][int]$WaitSeconds = 0,
    [Parameter(ParameterSetName = 'Errors')][ValidateRange(1000, 200000)][int]$MaxLogLines = 20000,
    [string]$AdoProject,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoRun') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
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
    $result = $Errors ? (Get-AdoRunError -Session $session -BuildId $BuildId -MaxLogLines $MaxLogLines) :
    (Get-AdoRun -Session $session -BuildId $BuildId -WaitSeconds $WaitSeconds)
    foreach ($property in $result.Run.PSObject.Properties) { $summary["Run$($property.Name)"] = $property.Value }
    $summary.Note = $result.Note
    if ($Errors) {
        $summary.FailedRunsInARow = $result.Series.FailedRuns
        $summary.FirstFailedRun = $result.Series.FirstFailed
        $summary.LastGoodRun = $result.Series.LastGood
        $summary.Changes = $result.Series.ChangesRead -eq 'yes' ? @($result.Changes).Count : 'not read'
        $summary.SeriesNote = $result.Series.Note
        $logsRead = @($result.Tasks | Where-Object LogRead -NE 'not read').Count
        $summary.VersionsInLog = @($result.Versions).Count ? (@($result.Versions) -join '; ') : ($logsRead ? 'none in the lines that were read' : 'no log was read')
        $rows = @(
            foreach ($task in $result.Tasks) {
                [pscustomobject]@{
                    Kind = 'Log'; Type = $task.LogRead; Where = $task.Task; Line = ''; Count = ''
                    Text = "$($task.LinesRead) of $($task.LogLines) lines were read. $($task.Note)".Trim(); Context = ''
                }
            }
            foreach ($found in $result.Errors) {
                [pscustomobject]@{
                    Kind = 'Error'; Type = $found.Source -eq 'timeline' ? 'timeline message' : $found.Kind; Where = $found.Task
                    Line = $found.Line; Count = $found.Count; Text = $found.Text; Context = $found.Context
                }
            }
            foreach ($change in $result.Changes) {
                [pscustomobject]@{
                    Kind = 'Change'; Type = $change.Type; Where = $change.Author; Line = ''; Count = ''
                    Text = "$($change.Id) $($change.Date) $($change.Message)"; Context = ''
                }
            }
        )
    } else {
        $summary.Finished = $result.IsFinished ? 'yes' : 'no'
        $summary.WaitsFor = @($result.Waiting).Count ? (@($result.Waiting) -join "`n") : ($result.IsFinished ? 'nothing: the run is finished' : 'no approval or check in the timeline')
        $rows = $result.Rows
    }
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
