#Requires -Version 7.4
<#
.SYNOPSIS
    Reads the dual-write setup of one environment: the maps that F&O runs, the map templates in Dataverse, and the
    error logs that can be read. Read-only.
.DESCRIPTION
    -Maps (the default) reads the F&O entity DualWriteProjectConfigurations: one row per map, with its status, the
    status of its delete direction, mode, debug mode and filter. Connection strings are never read.
    -Fields shows the field mapping of one map in both directions: each field pair, its direction and the type of
    its transforms. The fields from F&O come from F&O's field map, and the fields from Dataverse to F&O from the
    Dataverse runtime setup of the same map (DataverseSide says whether it was read). Transform values (default values and value maps) are shown only for the field in -Field. With
    -CompareWith, lists only the fields that differ from another environment.
    -Templates reads the map templates in Dataverse and their versions, and with -CompareWith, lists the templates
    that differ from another environment. -Errors counts the F&O dual-write logs and shows the newest dual-write
    plug-in exceptions in Dataverse. The workspace state, activity log and initial sync errors aren't read: they
    come from an API that Microsoft doesn't document. It never starts, stops or changes a map.
.PARAMETER Table
    A part of the F&O entity, Dataverse table or map name. For -Fields, if one name matches several maps, give both
    names as the result shows them, such as 'Customers V3 <-> contacts'.
.PARAMETER CompareWith
    Another environment in d365-project.json, for -Templates or -Fields.
.PARAMETER Field
    For -Fields: the F&O field or Dataverse column whose transform values are shown.
.EXAMPLE
    .\Get-D365DualWrite.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table customer
.EXAMPLE
    .\Get-D365DualWrite.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Templates -CompareWith PROD
.EXAMPLE
    .\Get-D365DualWrite.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Fields -Table 'Customers V3' -CompareWith PROD
#>
[CmdletBinding(DefaultParameterSetName = 'Maps')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(ParameterSetName = 'Maps')][switch]$Maps,
    [Parameter(Mandatory, ParameterSetName = 'Templates')][switch]$Templates,
    [Parameter(Mandatory, ParameterSetName = 'Fields')][switch]$Fields,
    [Parameter(ParameterSetName = 'Fields')][string]$Field,
    [Parameter(ParameterSetName = 'Templates')][Parameter(ParameterSetName = 'Fields')][string]$CompareWith,
    [Parameter(Mandatory, ParameterSetName = 'Errors')][switch]$Errors,
    [Parameter(ParameterSetName = 'Maps')][Parameter(ParameterSetName = 'Templates')]
    [Parameter(Mandatory, ParameterSetName = 'Fields')][string]$Table,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DualWrite') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }
$null = $Maps, $Templates, $Errors, $Fields   # these switches only choose the parameter set

$config = Get-D365ProjectConfig -Path $ProjectFolder
$query = @{}
if ($Table) { $query.Table = $Table }
switch ($PSCmdlet.ParameterSetName) {
    'Maps' { $result = Get-D365DualWriteMap -Config $config -Environment $Environment -Query $query }
    'Templates' {
        if ($CompareWith) { $query.CompareWith = $CompareWith }
        $result = Get-D365DualWriteTemplate -Config $config -Environment $Environment -Query $query
    }
    'Errors' { $result = Get-D365DualWriteError -Config $config -Environment $Environment }
    'Fields' {
        if ($CompareWith) { $query.CompareWith = $CompareWith }
        if ($Field) { $query.Field = $Field }
        $result = Get-D365DualWriteField -Config $config -Environment $Environment -Query $query
    }
}
$isRead = $result.Status -eq 'ok'
$summary = [ordered]@{ Project = $config.Name }
foreach ($property in $result.PSObject.Properties) {
    if ($property.Name -in 'Rows', 'HasMore') { continue }
    $value = $property.Value
    if ($value -is [DateTimeOffset]) { $value = $value.ToString('yyyy-MM-dd HH:mm:ss zzz') }
    elseif ($value -is [array]) { $value = $value -join "`n" }
    $summary[$property.Name] = $value
}
$summary.Rows = $isRead ? @($result.Rows).Count : 'not read'
$summary.MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
[pscustomobject]$summary
if ($isRead) {
    foreach ($row in $result.Rows) {
        if ($row.PSObject.Properties['Values']) {
            $row | Select-Object -Property * -ExcludeProperty Values |
                Add-Member -NotePropertyName Values -NotePropertyValue (@($row.Values) -join "`n") -PassThru
        } else { $row }
    }
}
Save-D365Usage -Result $result
