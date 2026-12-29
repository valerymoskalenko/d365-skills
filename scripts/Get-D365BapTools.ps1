#Requires -Version 7.4
<#
.SYNOPSIS
    Shows what the module d365bap.tools sees with the sign-in of the project: its account and tenant, the environments, or
    the locations. Read-only.
.DESCRIPTION
    The first row is a summary with the account, the tenant and the status. The module runs in its own process with the
    Azure CLI profile of the account in access.environmentAdmin. The tenant and the account of its own token are checked
    first: with another sign-in, nothing is read (wrong-identity). It never signs in, and never changes the user's own
    sign-ins or the settings of the module. It takes about a minute.
    not-installed: the module is missing or has another version. "Install the tools" in the connect skill has the steps.
.PARAMETER Show
    SignIn (default), Environments or Locations.
.EXAMPLE
    .\Get-D365BapTools.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Show Environments
#>
[CmdletBinding()]
param(
    [string]$ProjectFolder = (Get-Location).ProviderPath,
    [ValidateSet('SignIn', 'Environments', 'Locations')][string]$Show = 'SignIn'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'BapTools') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = Get-D365BapInformation -Config $config -Show $Show
[pscustomobject][ordered]@{
    Project = $config.Name; Shown = $Show; ReadAs = $result.ReadAs; TenantId = $result.TenantId; ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz')
    Status = $result.Status; Note = $result.Note; Rows = $result.Status -eq 'ok' ? $result.Rows.Count : 'not read'
}
$result.Rows
Save-D365Usage -Result $result
