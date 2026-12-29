#Requires -Version 7.4
<#
.SYNOPSIS
    Shows one environment: settings, F&O version, Dynamics 365 apps, F&O packages, or the operations that run now and ran
    last. Read-only.
.DESCRIPTION
    The first row is a summary. Then come the rows. NotRead names each part that could not be read, with the reason.
    Overview (the default): type, region, managed or not, security group, administration mode, the F&O version that people
    know (10.0.49.4) and its builds, newer versions, and the apps with an update or a failed installation.
    Apps: all installed Dynamics 365 apps with their version and the newer one.
    Packages: the F&O packages and modules of a unified environment.
    Operations: create, copy, restore, app installation, F&O package or update - who, when, how long, and the error text.
    What runs now comes first. It doesn't depend on the session that started it, so the same command shows it later.
    Uses the account in access.environmentAdmin for the Power Platform and the one in access.data for Dataverse. It sends
    only GET requests, never signs in, and never starts, repeats or stops an operation.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Text
    Apps and Packages: only rows with this text in the name.
.PARAMETER OperationId
    Operations: only this operation.
.PARAMETER Top
    The number of rows. Default: 200, and 15 for Operations.
.EXAMPLE
    .\Get-D365EnvironmentDetail.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT
.EXAMPLE
    .\Get-D365EnvironmentDetail.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Show Operations
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [ValidateSet('Overview', 'Apps', 'Packages', 'Operations')][string]$Show = 'Overview',
    [string]$Text,
    [string]$OperationId,
    [ValidateRange(1, 1000)][int]$Top = 200,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

if ($Text -and $Show -notin 'Apps', 'Packages') { throw '-Text is only for -Show Apps and -Show Packages. Nothing was sent.' }
if ($OperationId -and $Show -ne 'Operations') { throw '-OperationId is only for -Show Operations. Nothing was sent.' }
if ($Show -eq 'Operations') { $Top = $PSBoundParameters.ContainsKey('Top') ? [Math]::Min($Top, 100) : 15 }
$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = switch ($Show) {
    'Packages' { Get-D365FnoPackage -Config $config -Environment $Environment }
    'Operations' { Get-D365EnvironmentOperation -Config $config -Environment $Environment -OperationId $OperationId -Top $Top }
    default { Get-D365EnvironmentDetail -Config $config -Environment $Environment }
}
ConvertTo-EnvironmentRow -Result $result -Show $Show -Project $config.Name -Environment $Environment -Text $Text -Top $Top
Save-D365Usage -Result $result
