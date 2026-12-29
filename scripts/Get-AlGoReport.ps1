#Requires -Version 7.4
<#
.SYNOPSIS
    Reads one GitHub repository of a Business Central project that uses AL-Go for GitHub. Read-only.
.DESCRIPTION
    Uses the GitHub CLI (gh) with the sign-in that the user already has, sends only GET requests, and never signs in.
    The repository is the Git remote "origin" of the project folder, or -Repository. The first row is a summary with the
    status and the GitHub account. Then come the rows. A part that wasn't read is named in the note.
.PARAMETER Show
    Runs: the newest workflow runs. Settings: AL-Go version, type, countries, environments, schedules, and settings that
    don't fit together. Secrets: which secrets are needed, and which are missing or named differently (names only).
    Deployments: what the newest CI/CD and Publish To Environment runs really deployed, and the releases.
.PARAMETER RunId
    One run: the failed jobs and steps with the errors from the log, and what its deployment jobs did.
.PARAMETER Repository
    owner/name on github.com. Only needed if the project folder isn't a clone of the repository.
.PARAMETER Environment
    Deployments: only this environment, with its name in GitHub.
.PARAMETER Top
    Runs: how many runs (default 10). RunId: how many errors for each job (10). Deployments: how many runs of each workflow (5).
.EXAMPLE
    .\Get-AlGoReport.ps1 -ProjectFolder C:\CodeRepo\Contoso\src\bc-sales -Show Runs -Failed
.EXAMPLE
    .\Get-AlGoReport.ps1 -Repository contoso/bc-sales -RunId 1234567890
#>
[CmdletBinding(DefaultParameterSetName = 'Report')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Report')][ValidateSet('Runs', 'Settings', 'Secrets', 'Deployments')][string]$Show,
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$RunId,
    [string]$Repository,
    [Parameter(ParameterSetName = 'Report')][string]$Branch,
    [Parameter(ParameterSetName = 'Report')][string]$Environment,
    [Parameter(ParameterSetName = 'Report')][switch]$Failed,
    [ValidateRange(1, 50)][int]$Top,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AlGo') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

if (($Branch -or $Failed) -and $Show -ne 'Runs') { throw '-Branch and -Failed are only for -Show Runs. Nothing was sent.' }
if ($Environment -and $Show -ne 'Deployments') { throw '-Environment is only for -Show Deployments. Nothing was sent.' }
$options = @{ ProjectFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ProjectFolder); Repository = $Repository; Show = $RunId ? 'Run' : $Show }
if (-not $Top) { $Top = $Show -eq 'Deployments' ? 5 : 10 }
$result = Get-AlGoReport @options -RunId $RunId -Branch $Branch -Environment $Environment -Failed:$Failed -Top $Top
[pscustomobject][ordered]@{
    Project = $result.Project; Repository = $result.Repository; ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
    Status = $result.Status; Note = $result.Note; Rows = $result.Status -in 'ok', 'incomplete' ? @($result.Rows).Count : 'not read'
}
$result.Rows
Save-D365Usage -Result $result
