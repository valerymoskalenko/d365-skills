#Requires -Version 7.4
<#
.SYNOPSIS
    Saves the setup of all dual-write maps of one environment in a new local folder. Changes nothing in the environment.
.DESCRIPTION
    The folder has backup.json (the maps with state, version, publisher and integration keys, and the companies), tables.json
    (the running setup from the tables of F&O and Dataverse) and one file in maps\ for each started map, with its fields,
    transforms and both filters. Connection strings, keys and names of people are never saved.
    The field mappings come from the API of the dual-write page, WHICH MICROSOFT DOESN'T DOCUMENT, in one request of several
    megabytes per started map. Earlier real backups took about 5 seconds per map. After -MaxMinutes, no new map is read, and the
    status is "incomplete". backup.json says for each map whether it was saved.
.PARAMETER Quick
    Without the field mappings of the API. Running maps are still saved from the tables, without their Dataverse filter.
    Ends within about a minute.
.PARAMETER OutFolder
    The folder in which the new folder is created. Default: d365-skills/data/dual-write in the user's local application data.
.PARAMETER MaxMinutes
    8 by default, so that the command ends within 10 minutes. For all maps of a large environment, run it in the background
    with a higher value.
.EXAMPLE
    .\Save-D365DualWriteBackup.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -MaxMinutes 60
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [switch]$Quick,
    [string]$OutFolder,
    [ValidateRange(1, 180)][int]$MaxMinutes = 8,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DualWrite', 'DualWriteState') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$query = @{ Quick = [bool]$Quick; MaxMinutes = $MaxMinutes }
if ($OutFolder) { $query.Folder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutFolder) }
$result = Save-D365DualWriteBackup -Config $config -Environment $Environment -Query $query
[pscustomobject][ordered]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; ReadAs = $result.ReadAs
    ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = $result.Note
    Folder = $result.Folder ? $result.Folder : 'nothing was saved'; Maps = $result.Maps; MappingsSaved = $result.MappingsSaved
    NotSaved = $result.NotSaved; Companies = $result.Companies; FinOpsTable = $result.FinOpsTable; DataverseTable = $result.DataverseTable
}
# The maps whose field mappings are missing.
$result.Rows
Save-D365Usage -Result $result
