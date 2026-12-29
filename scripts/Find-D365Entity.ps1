#Requires -Version 7.4
<#
.SYNOPSIS
    Finds the names of F&O or Business Central entities, or Dataverse tables, that can be read with Get-D365Data.ps1. Read-only.
.DESCRIPTION
    Reads the list of names from the service (one request, or two if the service is busy) and searches it on this
    computer. It finds names, not labels. All the words must be in the name. It never signs in.
.PARAMETER Text
    One or more words, such as 'sales order'.
.PARAMETER Api
    Business Central only. Default: Microsoft's standard API, v2.0. See Get-D365Data.ps1.
.EXAMPLE
    .\Find-D365Entity.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -System FinanceOperations -Text 'sales order'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][ValidateSet('FinanceOperations', 'Dataverse', 'BusinessCentral')][string]$System,
    [Parameter(Mandatory)][string]$Text,
    [ValidateRange(1, 500)][int]$First = 40,
    [string]$Api,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$result = Find-D365EntityName -Config $config -Environment $Environment -System $System -Text $Text -Api $Api
$isRead = $result.Status -eq 'ok'
[pscustomobject]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; System = $System
    Host = $result.Host; ReadAs = $result.ReadAs
    Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
    Searched = $isRead ? $result.Searched : 'not read'
    Found = $isRead ? $result.Names.Count : 'not read'
    Shown = $isRead ? [Math]::Min($result.Names.Count, $First) : 'not read'
    Names = @($result.Names | Select-Object -First $First) -join ', '
}
Save-D365Usage -Result $result
