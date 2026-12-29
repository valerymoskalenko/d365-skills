#Requires -Version 7.4
<#
.SYNOPSIS
    Describes one Dataverse table, or shows where one of its columns is used. Read-only.
.DESCRIPTION
    Shows the table and the parts in -Show: Columns (label, type, length, required level, audit, lookup targets),
    Choices (every value with its label), Keys, Relationships (with the navigation property of each), Forms, Views
    and Apps, with links that open them. Forms and views are the published version, and "Unpublished" says whether
    a saved change isn't published yet.
    With -Column and -Usage, lists the forms, views, business rules, cloud flows, plug-in steps and solutions that
    use the column. Definitions of forms, views, rules and flows are read inside the script and never shown.
    It never signs in, and it sends only GET requests.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Table
    The logical name of the table, such as account.
.PARAMETER Column
    The logical name of one column, such as accountnumber. Then only this column is described.
.PARAMETER Show
    The parts to show, separated by commas: Columns, Choices, Keys, Relationships, Forms, Views, Apps. Default: Columns.
.EXAMPLE
    .\Get-D365Table.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table account -Show 'Columns,Choices'
.EXAMPLE
    .\Get-D365Table.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table account -Column accountnumber -Usage
#>
[CmdletBinding(DefaultParameterSetName = 'Design')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][string]$Table,
    [Parameter(ParameterSetName = 'Design')][Parameter(Mandatory, ParameterSetName = 'Usage')][string]$Column,
    [Parameter(ParameterSetName = 'Design')][string[]]$Show = @(),
    [Parameter(Mandatory, ParameterSetName = 'Usage')][switch]$Usage,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseColumn', 'DataverseTable') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$null = $Usage   # -Usage only chooses the parameter set
$summary = { param($Result) [ordered]@{
        Project = $config.Name; Environment = $Result.Environment; Type = $Result.Type; Host = $Result.Host
        ReadAs = $Result.ReadAs; ReadAt = $Result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
        Status = $Result.Status; Note = $Result.Note
    }
}
# A part is a list, or a text such as "not asked" or "not read: ...". An empty list is "none found".
$listText = { param($Value, [scriptblock]$Format)
    if ($Value -is [string]) { return $Value }
    $items = @($Value | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) { return 'none found' }
    return (@($items | ForEach-Object $Format) -join "`n")
}

if ($PSCmdlet.ParameterSetName -eq 'Usage') {
    $result = Get-D365ColumnUsage -Config $config -Environment $Environment -Query @{ Table = $Table; Column = $Column }
    $shown = & $summary $result
    $shown.Table = $result.Table
    $shown.Column = $result.Column
    $shown.Label = $result.Label
    $shown.ColumnType = $result.ColumnType
    $shown.Forms = & $listText $result.Forms { "$($_.Form) | $($_.Type) | $($_.State) | $($_.Where)" }
    $shown.Views = & $listText $result.Views { "$($_.View) | $($_.Kind) | $($_.State) | $($_.Use)" }
    $shown.BusinessRules = & $listText $result.BusinessRules { "$($_.Rule) | $($_.Scope) | $($_.Use)" }
    $shown.Flows = & $listText $result.Flows { "$($_.Flow) | $($_.State) | $($_.Use)" }
    $shown.PluginSteps = & $listText $result.PluginSteps { "$($_.Step) | $($_.Stage) | $($_.Use)" }
    $shown.Solutions = & $listText $result.Solutions { $_ }
    $shown.Dependencies = $result.Dependencies
    $shown.NotChecked = @($result.NotChecked) -join "`n"
    [pscustomobject]$shown
} else {
    # With "pwsh -File", a list is one value with commas.
    $query = @{ Table = $Table; Show = @($Show | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ }) }
    if ($Column) { $query.Column = $Column }
    $result = Get-D365TableDesign -Config $config -Environment $Environment -Query $query
    $shown = & $summary $result
    if ($result.Table) {
        foreach ($property in 'LogicalName', 'Label', 'SchemaName', 'EntitySetName', 'PrimaryId', 'PrimaryName', 'Ownership', 'Custom', 'Managed') { $shown["Table$property"] = $result.Table.$property }
        $shown.TableAudit = $result.Table.Audit
        $shown.EnvironmentAudit = $result.AuditEnvironment
    }
    $parts = 'Columns', 'Choices', 'Relationships', 'Forms', 'Views', 'Apps'
    foreach ($part in $parts) { $shown[$part] = $result.$part -is [string] ? $result.$part : "$(@($result.$part).Count) rows below" }
    $shown.Keys = & $listText $result.Keys { $_ }
    [pscustomobject]$shown
    foreach ($part in $parts) {
        if ($result.$part -is [string]) { continue }
        foreach ($row in @($result.$part)) { $row | Select-Object -Property @{ Name = 'Part'; Expression = { $part } }, * }
    }
}
Save-D365Usage -Result $result
