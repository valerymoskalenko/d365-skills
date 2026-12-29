#Requires -Version 7.4
<#
.SYNOPSIS
    Shows the errors, the installed apps or the changes of one Business Central environment, from its admin center. Read-only.
.DESCRIPTION
    Uses the account in access.environmentAdmin in d365-project.json, and never another one. It must be an administrator
    of Business Central. Sends one GET request and never signs in. The first row is a summary. Then come the rows.
    Errors: the errors of all companies in a period, grouped, with the message and the AL call stack, newest first.
    The service doesn't say which user had the error. Apps: extensions and versions. Changes: updates, app installs,
    copies, restores, restarts and settings.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Since
    Errors: the start of the period in UTC, such as '2026-01-31 14:30'. Default: one hour before the end.
.PARAMETER Until
    Errors: the end of the period in UTC. Default: now. A period can have up to 7 days.
.PARAMETER Text
    Errors: only errors with this text in the message, object, extension or call stack. Apps: a part of the name or
    publisher. Without it, apps of Microsoft are only counted.
.EXAMPLE
    .\Get-BcDiagnostic.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment 'BC UAT' -Show Errors -Since '2026-01-31 14:00' -Until '2026-01-31 15:00'
.EXAMPLE
    .\Get-BcDiagnostic.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment 'BC UAT' -Show Apps
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][ValidateSet('Errors', 'Apps', 'Changes')][string]$Show,
    [string]$Since,
    [string]$Until,
    [string]$Text,
    [ValidateRange(1, 100)][int]$Top = 10,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'BcDiagnostic') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

if ($Show -ne 'Errors' -and ($Since -or $Until)) { throw '-Since and -Until are only for -Show Errors. Nothing was sent.' }
if ($Show -eq 'Changes' -and $Text) { throw '-Text is only for -Show Errors and -Show Apps. Nothing was sent.' }
$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = switch ($Show) {
    'Errors' { Get-BcError -Config $config -Environment $Environment -Since $Since -Until $Until -Text $Text }
    'Apps' { Get-BcApp -Config $config -Environment $Environment -Text $Text }
    'Changes' { Get-BcChange -Config $config -Environment $Environment }
}
ConvertTo-BcDiagnosticRow -Result $result -Project $config.Name -Top $Top
Save-D365Usage -Result $result
