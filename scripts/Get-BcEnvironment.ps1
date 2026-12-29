#Requires -Version 7.4
<#
.SYNOPSIS
    Lists the Business Central environments of the customer's tenant, with their type. Read-only.
.DESCRIPTION
    Uses the account in access.data in d365-project.json, and never another one. Sends one GET request and never signs in.
    The first row is a summary. Then comes one row for each environment. InConfig is its name in d365-project.json.
.EXAMPLE
    .\Get-BcEnvironment.ps1 -ProjectFolder C:\CodeRepo\Contoso
#>
[CmdletBinding()]
param([string]$ProjectFolder = (Get-Location).ProviderPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = Get-BcEnvironmentList -Config $config
$isRead = $result.Status -in 'ok', 'incomplete'
[pscustomobject][ordered]@{
    Project = $config.Name; ReadAs = $result.ReadAs; Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
    Environments = $isRead ? @($result.Environments).Count : 'not read'
}
if ($isRead) { $result.Environments }
Save-D365Usage -Result $result
