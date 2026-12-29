#Requires -Version 7.4
<#
.SYNOPSIS
    Saves the Azure CLI sign-in link to a file instead of opening a browser.
.DESCRIPTION
    Connect-D365Account -Mode Link points the BROWSER variable to this script. The link is valid once
    and only while that az login is waiting. Only Microsoft sign-in links are saved.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Url)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $env:D365_SKILLS_LINK_FILE) { throw 'D365_SKILLS_LINK_FILE is not set.' }
$uri = [uri]$Url
if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'login.microsoftonline.com') {
    throw "Unexpected sign-in host: $($uri.Host)"
}
Set-Content -LiteralPath $env:D365_SKILLS_LINK_FILE -Value $Url -Encoding utf8
