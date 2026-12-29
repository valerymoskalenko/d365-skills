#Requires -Version 7.4
<#
.SYNOPSIS
    Shows the state of the dual-write maps of one environment, the initial sync errors of one map, or whether a field can be
    added to a map. Read-only.
.DESCRIPTION
    Without options: the state of each started map (running, stopped, paused, initial sync, catching up), its version, the
    last failed request and the connected companies. -InitialSync shows the newest initial sync of one map: row counts per
    company and direction, and the error texts. -CheckField says whether dual-write already knows a field on both sides, or
    whether the entity list or the tables must be refreshed first.
    The state, the initial sync and dual-write's copy of the tables come from the API of the dual-write page, WHICH MICROSOFT
    DOESN'T DOCUMENT. If it answers in another form, the status is "not-available". It never starts, stops or changes a map.
    It needs foUrl and dataverseUrl for the environment, the accounts in access.data and access.environmentAdmin, and the
    system administrator role in F&O and Dataverse.
.PARAMETER Table
    A map by its name, by both tables ('Customers V3 <-> accounts'), or by a part of a name.
.PARAMETER All
    Also lists the maps that were never started.
.PARAMETER FoField
    For -CheckField: the F&O field, as in the data entity.
.PARAMETER DataverseField
    For -CheckField: the Dataverse column. For a lookup, <column>.<column of the other table>.
.PARAMETER PublicEntity
    For -CheckField: the public (OData) name of the F&O entity, if it isn't the name of the entity without spaces.
.EXAMPLE
    .\Get-D365DualWriteState.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT
.EXAMPLE
    .\Get-D365DualWriteState.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -InitialSync -Table 'accounts - Customers V3'
.EXAMPLE
    .\Get-D365DualWriteState.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -CheckField -Table 'accounts - Customers V3' -FoField NameAlias -DataverseField contoso_alias
#>
[CmdletBinding(DefaultParameterSetName = 'State')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(ParameterSetName = 'State')]
    [Parameter(Mandatory, ParameterSetName = 'InitialSync')]
    [Parameter(Mandatory, ParameterSetName = 'CheckField')][string]$Table,
    [Parameter(ParameterSetName = 'State')][switch]$All,
    [Parameter(Mandatory, ParameterSetName = 'InitialSync')][switch]$InitialSync,
    [Parameter(Mandatory, ParameterSetName = 'CheckField')][switch]$CheckField,
    [Parameter(ParameterSetName = 'CheckField')][string]$FoField,
    [Parameter(ParameterSetName = 'CheckField')][string]$DataverseField,
    [Parameter(ParameterSetName = 'CheckField')][string]$PublicEntity,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DualWrite', 'DualWriteState') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }
$null = $InitialSync, $CheckField   # these switches only choose the parameter set

$config = Get-D365ProjectConfig -Path $ProjectFolder
$query = @{ Table = $Table; All = [bool]$All; FoField = $FoField; DataverseField = $DataverseField; PublicEntity = $PublicEntity }
$result = switch ($PSCmdlet.ParameterSetName) {
    'State' { Get-D365DualWriteState -Config $config -Environment $Environment -Query $query }
    'InitialSync' { Get-D365DualWriteInitialSync -Config $config -Environment $Environment -Query $query }
    'CheckField' { Test-D365DualWriteField -Config $config -Environment $Environment -Query $query }
}
$summary = [ordered]@{ Project = $config.Name }
foreach ($property in $result.PSObject.Properties) {
    if ($property.Name -in 'Rows', 'Errors') { continue }
    $summary[$property.Name] = $property.Value -is [DateTimeOffset] ? $property.Value.ToString('yyyy-MM-dd HH:mm:ss zzz') : $property.Value
}
[pscustomobject]$summary
# Each row says itself when a part of it wasn't read.
$result.Rows
if ($result.PSObject.Properties['Errors']) { $result.Errors }
Save-D365Usage -Result $result
