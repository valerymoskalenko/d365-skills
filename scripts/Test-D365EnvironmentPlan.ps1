#Requires -Version 7.4
<#
.SYNOPSIS
    Checks the rules before somebody copies or creates an environment. Creates, copies and changes nothing. Read-only.
.DESCRIPTION
    The first row is a summary: the plan with the full names, and the number of problems, warnings and parts that were not
    read. Then comes one row for each check, problems first, with what was found, Microsoft's rule and its page.
    With -Source and -Target: what the copy overwrites, types, region, managed environments, F&O kinds and versions,
    operations that run now, storage, and the kind of copy. With -Name: length and use of the name and address,
    location or macro region, template, license, role and storage.
    It sends only GET requests and never signs in. "0 problems" is not a promise: Microsoft checks again.
.PARAMETER Source
    The environment to copy from: its name in d365-project.json.
.PARAMETER Target
    The environment that the copy overwrites: its name in d365-project.json.
.PARAMETER Name
    The display name of the new environment.
.PARAMETER Domain
    The first part of its address, such as contoso-uat2.
.PARAMETER Location
    The code of the location, such as unitedstates or europe.
.PARAMETER MacroRegion
    Instead of the location, only in a tenant that must choose one, such as north-america. The check says so and lists them.
.PARAMETER Template
    The ID of the template, such as D365_FinOps_Finance. Without it: an environment without F&O.
.EXAMPLE
    .\Test-D365EnvironmentPlan.ps1 -ProjectFolder C:\CodeRepo\Contoso -Source PROD -Target UAT
.EXAMPLE
    .\Test-D365EnvironmentPlan.ps1 -ProjectFolder C:\CodeRepo\Contoso -Name 'Contoso UAT2' -Domain contoso-uat2 -Location unitedstates -Template D365_FinOps_Finance
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, ParameterSetName = 'Copy')][string]$Source,
    [Parameter(Mandatory, ParameterSetName = 'Copy')][string]$Target,
    [Parameter(Mandatory, ParameterSetName = 'Create')][string]$Name,
    [Parameter(ParameterSetName = 'Create')][string]$Domain,
    [Parameter(ParameterSetName = 'Create')][string]$Location,
    [Parameter(ParameterSetName = 'Create')][string]$MacroRegion,
    [Parameter(ParameterSetName = 'Create')][string]$Template,
    [Parameter(ParameterSetName = 'Create')][ValidateSet('Sandbox', 'Production', 'Developer', 'Trial')][string]$Type = 'Sandbox',
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'PowerPlatform', 'EnvironmentInfo', 'TenantLicense', 'EnvironmentCheck') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = $PSCmdlet.ParameterSetName -eq 'Copy' ? (Get-D365CopyCheck -Config $config -Source $Source -Target $Target) :
(Get-D365CreateCheck -Config $config -Name $Name -Domain $Domain -Location $Location -MacroRegion $MacroRegion -Template $Template -Type $Type)
[pscustomobject][ordered]@{
    Project = $config.Name; Plan = $result.Plan; ReadAs = $result.ReadAs; ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz')
    Status = $result.Status; Note = $result.Note; Problems = $result.Problems; Warnings = $result.Warnings; NotRead = $result.NotRead
}
$result.Rows
Save-D365Usage -Result $result
