#Requires -Version 7.4
<#
.SYNOPSIS
    Collects the technical details for a new project from links and an email address. Doesn't sign in or save anything.
.DESCRIPTION
    Finds the tenant of each link by asking the resource itself. The email domain only shows whether the account
    belongs to the same tenant or is a guest. Only its domain is sent to Microsoft, never the full address.
.PARAMETER Link
    Azure DevOps, Dataverse, F&O or Business Central links, copied from the browser.
.PARAMETER Email
    The email address used to open these links.
.EXAMPLE
    .\Get-D365OnboardingInfo.ps1 -Link 'https://dev.azure.com/contoso/D365', 'https://contoso-uat.operations.dynamics.com' -Email me@contoso.com
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Link,
    [string]$Email
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'D365Skills.psm1') -Force
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$homeTenantId = ''
$emailNote = ''
if ($Email) {
    if ($Email -notmatch '^[^@\s]+@([^@\s]+)$') { throw 'Email must look like user@domain.' }
    $domain = $Matches[1]
    try { $homeTenantId = [string](Get-D365DomainTenant -Domain $domain) } catch { $emailNote = $_.Exception.Message }
    if (-not $homeTenantId -and -not $emailNote) { $emailNote = "No Microsoft Entra tenant was found for $domain." }
}

# With "pwsh -File", a list is one value with commas.
$Link = @($Link | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ })
foreach ($item in $Link) {
    $row = [ordered]@{
        Kind = ''; BaseUrl = ''; Organization = ''; Project = ''; BcEnvironment = ''; BcCompany = ''; TenantId = ''
        EmailTenantId = $homeTenantId; AccountType = 'unknown'; Note = $emailNote
    }
    try {
        $resource = Get-D365ResourceTenant -Url $item
        foreach ($name in 'Kind', 'BaseUrl', 'Organization', 'Project', 'BcEnvironment', 'BcCompany', 'TenantId') { $row[$name] = $resource.$name }
        # "member" also covers service accounts: their domain alone can't tell them apart.
        if ($homeTenantId) { $row.AccountType = if ($homeTenantId -eq $resource.TenantId) { 'member' } else { 'guest' } }
    } catch {
        $row.Note = (@($_.Exception.Message, $emailNote) | Where-Object { $_ }) -join ' '
    }
    [pscustomobject]$row
}
Save-D365Usage -Result 'ok'
