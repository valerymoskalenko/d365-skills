#Requires -Version 7.4
<#
.SYNOPSIS
    Compares two environments of the project: settings, F&O version, Dynamics 365 apps, solutions and F&O packages. Read-only.
.DESCRIPTION
    The first row is a summary with the full names of both environments. Then comes one row for each difference. The two
    columns with the values are First and Second, as in the summary. A part that could not be read completely in both
    environments is in NotCompared, and nothing is said about its differences. F&O packages have no version in Dataverse, so
    only their names are compared. It sends only GET requests and never signs in.
.PARAMETER Environment
    The name of the first environment in d365-project.json.
.PARAMETER With
    The name of the second environment in d365-project.json.
.PARAMETER Part
    Only one part. It reads less, and is faster.
.PARAMETER IncludeSame
    Also shows what is the same.
.EXAMPLE
    .\Compare-D365Environment.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -With PROD -Part Apps
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][string]$With,
    [ValidateSet('All', 'Settings', 'Fno', 'Apps', 'Solutions', 'Packages')][string]$Part = 'All',
    [switch]$IncludeSame,
    [ValidateRange(1, 2000)][int]$Top = 100,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'PowerPlatform', 'EnvironmentInfo', 'TenantLicense', 'EnvironmentCheck') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = Get-D365EnvironmentComparison -Config $config -Environment $Environment -With $With -Part $Part -IncludeSame:$IncludeSame
$rows = @($result.Rows | Select-Object -First $Top)
[pscustomobject][ordered]@{
    Project = $config.Name; First = $result.First; Second = $result.Second; ReadAs = $result.ReadAs
    ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = $result.Note
    Differences = $result.Differences; Same = $result.Same; NotCompared = $result.NotCompared -join ', '
    NotRead = $result.NotRead -join "`n"; Shown = "$($rows.Count) of $(@($result.Rows).Count) rows"
}
$rows
Save-D365Usage -Result $result
