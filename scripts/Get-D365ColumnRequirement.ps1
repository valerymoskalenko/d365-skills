#Requires -Version 7.4
<#
.SYNOPSIS
    Shows why a Dataverse column is required, or which columns of a table are required. Read-only.
.DESCRIPTION
    Reads the column's required level from the table definition, the alternate keys, the active business rules of
    the table that make columns required or show an error, the active plug-in steps on Create and Update, and the
    JavaScript libraries of the active main and quick create forms that set required levels.
    Only names are shown: never rule definitions, library code, step configuration or rows of data. It never signs in, and it
    sends only GET requests.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Table
    The logical name of the table, such as account.
.PARAMETER Column
    The logical name of the column, such as accountnumber. Without it, the script lists all required columns.
.EXAMPLE
    .\Get-D365ColumnRequirement.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table account -Column accountnumber
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][string]$Table,
    [string]$Column,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseColumn') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$query = @{ Table = $Table }
if ($Column) { $query.Column = $Column }
$result = Get-D365ColumnRequirement -Config $config -Environment $Environment -Query $query
$isRead = $result.Status -eq 'ok'
$listText = {
    param($Value, [scriptblock]$Format)
    if ($Value -is [string]) { return $Value }
    $items = @($Value | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) { return 'none found' }
    return (@($items | ForEach-Object $Format) -join "`n")
}
[pscustomobject][ordered]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; Host = $result.Host
    ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = $result.Note
    Table = $result.Table; Column = $result.Column
    Keys = $isRead ? (& $listText $result.Keys { $_ }) : 'not read'
    BusinessRules = $isRead ? (& $listText $result.BusinessRules { "$($_.Rule) | $($_.Scope) | $($_.Effect)$(if ($_.Condition) { " | condition: $($_.Condition)" })" }) : 'not read'
    RulesCut = $isRead ? $result.RulesCut : 'not read'
    PluginSteps = $isRead ? (& $listText $result.PluginSteps { "$($_.Message) | $($_.Step) | $($_.Stage) | $($_.Mode) | columns: $($_.Columns)" }) : 'not read'
    StepsCut = $isRead ? $result.StepsCut : 'not read'
    FormScripts = $isRead ? (& $listText $result.FormScripts { "$($_.Library) | $($_.Forms) | $($_.Finding)" }) : 'not read'
    FormScriptsRead = $isRead ? $result.FormScriptsRead : 'not read'
    NotChecked = @($result.NotChecked) -join "`n"
}
if ($isRead) {
    foreach ($row in $result.Columns) { $row | Select-Object -Property Column, Name, Type, Level, Meaning }
}
Save-D365Usage -Result $result
