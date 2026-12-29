#Requires -Version 7.4
<#
.SYNOPSIS
    Reads the Dataverse audit history: who changed one record and when, or what one user changed in a time window.
    Read-only.
.DESCRIPTION
    With -Id, shows the audit rows of one record, newest first: the date, operation, user, the identity that acted
    for them, and the names of the changed columns. Old and new values are shown only for the columns in -Column.
    With -User, -From and -To, counts the changes of one user by table in a window of up to one day, without values.
    It never signs in, and it sends only GET requests to tables.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Id
    The ID of the record.
.PARAMETER Table
    The logical name of the record's table, such as account. Rows of other tables are left out.
.PARAMETER Column
    Columns whose old and new values are shown, separated by commas. Only the ones the question needs.
.PARAMETER User
    The systemuserid of the user.
.PARAMETER From
    The start of the window, in UTC, such as 2026-01-31T10:00:00Z.
.EXAMPLE
    .\Get-D365RecordHistory.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Id 00000000-0000-0000-0000-000000000021 -Table account -Column 'name,statuscode'
.EXAMPLE
    .\Get-D365RecordHistory.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -User 00000000-0000-0000-0000-000000000031 -From 2026-01-31T10:00:00Z -To 2026-01-31T10:15:00Z
#>
[CmdletBinding(DefaultParameterSetName = 'Record')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory, ParameterSetName = 'Record')][string]$Id,
    [Parameter(ParameterSetName = 'Record')][string]$Table,
    [Parameter(ParameterSetName = 'Record')][string[]]$Column = @(),
    [Parameter(Mandatory, ParameterSetName = 'User')][string]$User,
    [Parameter(Mandatory, ParameterSetName = 'User')][string]$From,
    [Parameter(Mandatory, ParameterSetName = 'User')][string]$To,
    [ValidateRange(1, 50)][int]$Top = 20,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseAudit') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
if ($PSCmdlet.ParameterSetName -eq 'Record') {
    # With "pwsh -File", a list is one value with commas.
    $columns = @($Column | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ })
    $query = @{ Id = $Id; Column = $columns; Top = $Top }
    if ($Table) { $query.Table = $Table }
    $result = Get-D365RecordHistory -Config $config -Environment $Environment -Query $query
} else {
    $result = Get-D365UserChange -Config $config -Environment $Environment -Query @{ User = $User; From = $From; To = $To; Top = $Top }
}
$isRead = $result.Status -eq 'ok'
$summary = [ordered]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; Host = $result.Host
    ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = $result.Note
}
if ($result.PSObject.Properties['Auditing']) { $summary.Auditing = $result.Auditing }
if ($result.PSObject.Properties['ByTable']) { $summary.ByTable = $isRead ? (@($result.ByTable) -join "`n") : 'not read' }
$summary.Rows = $isRead ? @($result.Rows).Count : 'not read'
$summary.MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
$summary.Total = $isRead ? $result.Total : 'not read'
[pscustomobject]$summary
if ($isRead) {
    foreach ($row in $result.Rows) {
        $row | Select-Object -Property Date, Operation, Action, By, OnBehalfOf, Table, Record, Changed,
        @{ Name = 'Values'; Expression = { if (@($_.Values).Count) { @($_.Values) -join "`n" } else { '' } } }
    }
}
Save-D365Usage -Result $result
