#Requires -Version 7.4
<#
.SYNOPSIS
    Shows the licenses, the storage or the Business Central quota of the customer's tenant. Read-only.
.DESCRIPTION
    Licenses (the default): the Dynamics 365 and Power Platform licenses - active, expired, suspended, used, free, and the
    next date of each subscription. It never reads who has a license.
    Storage: the Dataverse and F&O storage of the tenant, and the environments that use the most.
    BusinessCentral: how many production and sandbox environments and how much storage are allowed and used.
    The first row is a summary. Then come the rows. NotRead names each part that could not be read, with the reason.
    Uses the account in access.environmentAdmin. It sends only GET requests and never signs in.
.PARAMETER All
    Licenses: also those of other products, such as Microsoft 365.
.EXAMPLE
    .\Get-D365License.ps1 -ProjectFolder C:\CodeRepo\Contoso
.EXAMPLE
    .\Get-D365License.ps1 -ProjectFolder C:\CodeRepo\Contoso -Show BusinessCentral
#>
[CmdletBinding()]
param(
    [ValidateSet('Licenses', 'Storage', 'BusinessCentral')][string]$Show = 'Licenses',
    [switch]$All,
    [ValidateRange(1, 500)][int]$Top = 20,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo', 'TenantLicense') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

if ($All -and $Show -ne 'Licenses') { throw '-All is only for -Show Licenses. Nothing was sent.' }
$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = switch ($Show) {
    'Licenses' { Get-D365TenantLicense -Config $config -All:$All }
    'Storage' { Get-D365TenantCapacity -Config $config }
    'BusinessCentral' { Get-D365BcQuota -Config $config }
}
ConvertTo-LicenseRow -Result $result -Show $Show -Project $config.Name -Top $Top
Save-D365Usage -Result $result
