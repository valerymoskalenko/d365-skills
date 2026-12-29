#Requires -Version 7.4
<#
.SYNOPSIS
    Reads rows of one Dataverse table with columns of linked tables and with "any of these conditions" groups, or
    counts the matching rows by the values of one column. Read-only.
.DESCRIPTION
    Shows a summary and then one line of JSON for each row. A column of a linked table is "<navigation property>.<column>".
    Before any row is read, every table, column and navigation property name is checked against the table
    definition. A wrong name gives a message with the right names.
    The script builds the query from checked names and typed values. It takes no OData or FetchXML text.
    Dataverse only. It never signs in, and it sends only GET requests.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Table
    The logical name of the table, such as account.
.PARAMETER Select
    Columns of the table, separated by commas. A lookup is read as _<column>_value.
.PARAMETER Expand
    Linked tables: '<navigation property>:<columns>', separated by semicolons, such as
    'primarycontactid:fullname,emailaddress1; parentaccountid:name'. Only lookups (many-to-one), up to 5.
.PARAMETER Where
    Conditions, separated by semicolons. All of them must match. The same form as in Get-D365Data.ps1.
.PARAMETER AnyOf
    Groups of conditions. In a group, the conditions are separated by | and one of them must match. Groups are
    separated by semicolons, and every group must match. A condition can name a column of a linked table as
    '<navigation property>/<column>'.
.PARAMETER CountBy
    A column. The answer is the number of matching rows for each of its values, up to 50,000 rows.
.EXAMPLE
    .\Get-D365LinkedData.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table account -Select 'name,accountnumber' -Expand 'primarycontactid:fullname,emailaddress1' -AnyOf 'name contains text:pump | name contains text:valve'
.EXAMPLE
    .\Get-D365LinkedData.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table account -CountBy statuscode -Where 'createdon ge date:2026-01-01'
#>
[CmdletBinding(DefaultParameterSetName = 'Rows')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][string]$Table,
    [Parameter(ParameterSetName = 'Rows')][string[]]$Select = @(),
    [Parameter(ParameterSetName = 'Rows')][string]$Expand,
    [string]$Where,
    [string]$AnyOf,
    [Parameter(ParameterSetName = 'Rows')][string[]]$OrderBy = @(),
    [Parameter(ParameterSetName = 'Rows')][ValidateRange(1, 50)][int]$Top = 20,
    [Parameter(ParameterSetName = 'Rows')][switch]$Count,
    [Parameter(Mandatory, ParameterSetName = 'Count')][string]$CountBy,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseColumn', 'DataverseTable') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
# With "pwsh -File", a list is one value with commas.
$split = { param($Value, [string]$By) @($Value | ForEach-Object { $_ -split $By } | ForEach-Object Trim | Where-Object { $_ }) }
$links = [ordered]@{}
foreach ($item in (& $split $Expand ';')) {
    $found = [regex]::Match($item, '\A(?<link>[^:\s]+)\s*:\s*(?<columns>.+)\z')
    if (-not $found.Success) { throw "-Expand needs '<navigation property>:<columns>', such as 'primarycontactid:fullname,emailaddress1'. Nothing was sent." }
    $links[$found.Groups['link'].Value] = @(& $split $found.Groups['columns'].Value ',')
}
$query = @{
    Table = $Table; Where = @(& $split $Where ';')
    # @(, ...) keeps each group as one item, also when it has one condition.
    AnyOf = @(foreach ($group in (& $split $AnyOf ';')) { , @(& $split $group '\|') })
}
if ($CountBy) { $query.CountBy = $CountBy }
else {
    $query.Select = @(& $split $Select ',')
    $query.OrderBy = @(& $split $OrderBy ',')
    $query.Expand = $links
    $query.Top = $Top
    $query.Count = [bool]$Count
}
$result = Get-D365LinkedRow -Config $config -Environment $Environment -Query $query

$isRead = $result.Status -eq 'ok'
$summary = [ordered]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; Host = $result.Host
    Table = ConvertTo-OneLine -Text $result.Table; EntitySet = $result.EntitySet
    ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
    Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
}
if ($CountBy) {
    $summary.CountBy = ConvertTo-OneLine -Text $CountBy
    $summary.Groups = $isRead ? @($result.Groups).Count : 'not read'
    $summary.Total = $isRead ? $result.Total : 'not read'
    [pscustomobject]$summary
    if ($isRead) { $result.Groups }
} else {
    $summary.Rows = $isRead ? @($result.Rows).Count : 'not read'
    $summary.MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
    $summary.Total = $isRead ? $result.Total : 'not read'
    $summary.Fields = $isRead ? ($result.Fields -join ', ') : ''
    [pscustomobject]$summary
    if ($isRead) { $result.Rows }
}
Save-D365Usage -Result $result
