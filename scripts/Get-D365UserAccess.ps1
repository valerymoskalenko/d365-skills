#Requires -Version 7.4
<#
.SYNOPSIS
    Shows why one person can't open an environment, an app or Azure DevOps: the first layer that is missing. Read-only.
.DESCRIPTION
    Checks one person layer by layer: account, invitation, sign-in, license, group of the environment, user, roles, app.
    It sends only GET requests, never signs in and never changes access.
    Microsoft Graph, the list of environments and the Business Central admin center use the account in
    access.environmentAdmin. Users and roles use access.data, and Azure DevOps uses access.azureDevOps.
    The first row is a summary. Then come one Conclusion for each product, one row for each layer, the newest failed
    sign-ins, and with -CompareWith the differences. If several people match, only they are listed.
.PARAMETER Person
    The email, sign-in name or name of one person. Without it, -App shows who can open the app.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER System
    Only these products of the environment: Dataverse, FinanceOperations or BusinessCentral. Default: all it has.
.PARAMETER App
    The name or unique name of a model-driven app.
.PARAMETER CompareWith
    A second person: shows what only one of the two has.
.PARAMETER AzureDevOps
    Checks the access level and the project in Azure DevOps, instead of an environment.
.EXAMPLE
    .\Get-D365UserAccess.ps1 -ProjectFolder C:\CodeRepo\Contoso -Person 'alex@contoso.com' -Environment 'UAT'
.EXAMPLE
    .\Get-D365UserAccess.ps1 -ProjectFolder C:\CodeRepo\Contoso -Person 'alex@contoso.com' -Environment 'UAT' -System Dataverse -App 'Sales Hub' -CompareWith 'megan@contoso.com'
.EXAMPLE
    .\Get-D365UserAccess.ps1 -ProjectFolder C:\CodeRepo\Contoso -Person 'alex@contoso.com' -AzureDevOps
#>
[CmdletBinding()]
param(
    [string]$Person,
    [string]$Environment,
    [string]$System,
    [string]$App,
    [string]$CompareWith,
    [switch]$AzureDevOps,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo', 'UserAccess') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$systems = @($System -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($name in $systems) {
    if ($name -notin 'Dataverse', 'FinanceOperations', 'BusinessCentral') { throw "-System '$name' isn't Dataverse, FinanceOperations or BusinessCentral. Nothing was sent." }
}
if (-not $Person -and (-not $App -or -not $Environment -or $CompareWith -or $AzureDevOps)) {
    throw 'Name one person with -Person. Only "who can open this app" works without: -App and -Environment. Nothing was sent.'
}
$config = Get-D365ProjectConfig -Path $ProjectFolder
if (-not $Person) {
    $result = Get-D365AppAccess -Config $config -Environment $Environment -App $App
    [pscustomobject][ordered]@{
        Project = $config.Name; Environment = $result.Environment; Type = $result.Type; App = $result.App; ReadAs = $result.ReadAs
        ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
    }
    $result.Roles
    Save-D365Usage -Result $result
    return
}
$result = Get-D365UserAccess -Config $config -Person $Person -Environment $Environment -System $systems -App $App -CompareWith $CompareWith -AzureDevOps:$AzureDevOps
[pscustomobject][ordered]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; Person = $result.Person; ComparedWith = $result.ComparedWith
    ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
}
foreach ($match in $result.People) {
    [pscustomobject][ordered]@{ Kind = 'Match'; Name = $match.Name; SignInName = $match.SignInName; Type = $match.Type; Enabled = $match.Enabled }
}
$result.Conclusions | Select-Object -Property @{ Name = 'Kind'; Expression = { 'Conclusion' } }, *
$result.Layers | Select-Object -Property @{ Name = 'Kind'; Expression = { 'Layer' } }, Layer, System, Status, Detail, Action, Link, ReadAs
$result.Failures
$result.Differences
Save-D365Usage -Result $result
