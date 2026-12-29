#Requires -Version 7.4
<#
.SYNOPSIS
    Compares all dual-write maps of two backups: two environments, or one environment at two times. Reads only local files.
.DESCRIPTION
    Both folders come from Save-D365DualWriteBackup.ps1. The differences come first: maps in one backup only, states, versions,
    integration keys, filters and fields. Then come the maps that couldn't be compared, and the custom versions that are the
    same in both. Values of transforms are only in the saved files. Status "incomplete" means that there can be more
    differences. Nothing is sent, and no sign-in is needed.
.PARAMETER Table
    Only maps whose name or tables have this text. Then all fields that differ are listed.
.EXAMPLE
    .\Compare-D365DualWriteBackup.ps1 -Backup C:\Backups\Contoso-UAT-20260110-080000 -CompareWith C:\Backups\Contoso-PROD-20260110-081500
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Backup,
    [Parameter(Mandatory)][string]$CompareWith,
    [string]$Table
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DualWrite', 'DualWriteState') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$result = Compare-D365DualWriteBackup -Backup $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Backup) `
    -CompareWith $PSCmdlet.GetUnresolvedProviderPathFromPSPath($CompareWith) -Query @{ Table = $Table }
$result | Select-Object -Property * -ExcludeProperty Rows
$result.Rows
Save-D365Usage -Result $result
