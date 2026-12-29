#Requires -Version 7.4
<#
.SYNOPSIS
    Reads the telemetry of one Business Central environment in Azure Application Insights, with KQL. Read-only.
.DESCRIPTION
    Reads the resource in telemetryResource of the environment in d365-project.json, with the account in access.telemetry,
    and never another one. It needs a role that can read the resource, such as Monitoring Reader. Every query sees only
    this customer's environment, and only the period. The first row is a summary. Then come the rows.
.PARAMETER Find
    Finds the resource that the environment sends its telemetry to. Also needs an administrator in access.environmentAdmin.
.PARAMETER Show
    Overview: which events there are. Errors: errors that people, jobs and web services got. Jobs: failed jobs of the job
    queue. Slow: SQL queries, AL methods and reports that took a second or longer.
.PARAMETER Kql
    Your own query, on the tables traces, pageViews and exceptions. Not allowed: search, find, a union with *, other
    resources and comments.
.PARAMETER Since
    The start of the period in UTC, such as '2026-01-31 14:30'. Default: 24 hours before the end. Up to 90 days.
.EXAMPLE
    .\Get-D365Telemetry.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment 'BC UAT' -Show Errors -Since 2026-01-31
.EXAMPLE
    .\Get-D365Telemetry.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment 'BC UAT' -Kql "pageViews | summarize Count=count() by name | order by Count desc"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory, ParameterSetName = 'Find')][switch]$Find,
    [Parameter(Mandatory, ParameterSetName = 'Show')][ValidateSet('Overview', 'Errors', 'Jobs', 'Slow')][string]$Show,
    [Parameter(ParameterSetName = 'Show')][string]$Text,
    [Parameter(Mandatory, ParameterSetName = 'Kql')][string]$Kql,
    [Parameter(ParameterSetName = 'Show')][Parameter(ParameterSetName = 'Kql')][string]$Since,
    [Parameter(ParameterSetName = 'Show')][Parameter(ParameterSetName = 'Kql')][string]$Until,
    [Parameter(ParameterSetName = 'Show')][Parameter(ParameterSetName = 'Kql')][ValidateRange(1, 50)][int]$Top = 20,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AppInsights') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
if ($Find) {
    $result = Find-D365TelemetryResource -Config $config -Environment $Environment
    [pscustomobject][ordered]@{
        Project = $config.Name; Environment = $result.Environment; Type = $result.Type; ReadAs = $result.ReadAs
        Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note; Found = @($result.Resources).Count
    }
    $result.Resources
} else {
    $result = Get-D365TelemetryRow -Config $config -Environment $Environment -Show $Show -Kql $Kql -Text $Text -Since $Since -Until $Until -Top $Top
    $isRead = $result.Status -in 'ok', 'incomplete'
    $format = { param($Time) $Time ? $Time.ToString('yyyy-MM-dd HH:mm') : '' }
    [pscustomobject][ordered]@{
        Project = $config.Name; Environment = $result.Environment; Type = $result.Type; Resource = $result.Resource; ReadAs = $result.ReadAs
        ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
        PeriodUtc = "$(& $format $result.SinceUtc) to $(& $format $result.UntilUtc)"
        Rows = $isRead ? @($result.Rows).Count : 'not read'; MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
    }
    $result.Rows
}
Save-D365Usage -Result $result
