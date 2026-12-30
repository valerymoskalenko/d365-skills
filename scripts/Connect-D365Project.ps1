#Requires -Version 7.4
<#
.SYNOPSIS
    Checks Azure DevOps access for a project folder, or signs in with one of its accounts.
.DESCRIPTION
    Without -SignIn: checks every azureDevOps entry (network rule, sign-in, tenant, account, project access).
    It only reads and never starts a sign-in.
    With -SignIn: starts an interactive Azure CLI sign-in for one account from "accounts", then checks again.
    The user signs in. This script never handles passwords, codes or personal access tokens.
.PARAMETER SignIn
    Account alias from "accounts" in d365-project.json.
.PARAMETER TenantId
    The tenant of the resource, not the account's home tenant. Default: the customer's tenant. Needed only when
    an azureDevOps entry or an environment has its own tenantId.
.EXAMPLE
    .\Connect-D365Project.ps1 -ProjectFolder C:\CodeRepo\Contoso
.EXAMPLE
    .\Connect-D365Project.ps1 -ProjectFolder C:\CodeRepo\Contoso -SignIn personal -Mode Link -LinkFile C:\Temp\link.txt
    Run it in the background: it waits until the user finishes signing in.
#>
[CmdletBinding()]
param(
    [string]$ProjectFolder = (Get-Location).ProviderPath,
    [string]$SignIn,
    [string]$TenantId,
    [ValidateSet('Browser', 'Link', 'DeviceCode')][string]$Mode = 'Browser',
    [string]$LinkFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'D365Skills.psm1') -Force
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
Show-D365Description -Config $config
if ($SignIn) {
    $resolved = Resolve-D365SignIn -Config $config -Account $SignIn -TenantId $TenantId
    $null = Connect-D365Account -SignIn $resolved -Mode $Mode -LinkFile $LinkFile
}
if ($config.ExtraKeys.Count -gt 0) {
    Write-Information -InformationAction Continue -MessageData (
        "Scripts don't use these properties (they are for people and AI): $($config.ExtraKeys -join ', ')")
}
if ($config.AzureDevOps.Count -eq 0) {
    Write-Warning "$($config.Name): no azureDevOps entries, so no access was checked."
}
$access = @(Test-D365AdoAccess -Config $config)
$access
Save-D365Usage -Result $access
