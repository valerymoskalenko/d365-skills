#Requires -Version 7.4
<#
.SYNOPSIS
    Lists the customer's Power Platform environments, and finds unmanaged developer environments. Read-only.
.DESCRIPTION
    Uses the account in access.environmentAdmin in d365-project.json, and never another one. First reads the account's
    directory roles from Microsoft Graph, because only an administrator sees every environment. Then reads the admin
    list of environments. It sends only GET requests and never signs in.
    The first row is a summary. Then comes one row for each environment, with Finding for an unmanaged developer
    environment (suspended by Microsoft from 2026-12-15) or a type that differs from d365-project.json.
.EXAMPLE
    .\Get-D365Environment.ps1 -ProjectFolder C:\CodeRepo\Contoso
#>
[CmdletBinding()]
param([string]$ProjectFolder = (Get-Location).ProviderPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'PowerPlatform') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = Get-D365EnvironmentList -Config $config
# An incomplete list still has the environments that were read.
$isRead = $result.Status -in 'ok', 'incomplete'
[pscustomobject][ordered]@{
    Project = $config.Name; ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
    Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note; Roles = $result.Roles
    Environments = $isRead ? @($result.Environments).Count : 'not read'
    UnmanagedDeveloper = $result.UnmanagedDeveloper; TypeDifferences = $result.TypeDifferences
}
if ($isRead) { $result.Environments }
Save-D365Usage -Result $result
