#Requires -Version 7.4
<#
.SYNOPSIS
    Shows which file holds the notes of a project, whether it is safe to write there, and possible secrets in it.
.DESCRIPTION
    Only reads local files and asks Git about the folder. It doesn't connect to any service, and doesn't create or
    change files. Possible secrets are shown as line numbers and kinds, never as text. Only common patterns are
    found, so "none found" doesn't prove that there are no secrets.
.PARAMETER ProjectFolder
    The project folder. d365-project.json isn't required.
.EXAMPLE
    .\Get-ProjectNotes.ps1 -ProjectFolder C:\CodeRepo\Contoso
#>
[CmdletBinding()]
param([string]$ProjectFolder = (Get-Location).ProviderPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'ProjectNotes') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$info = Get-ProjectNotesInfo -Folder $ProjectFolder
$secrets = 'not checked'
if ($info.File -and (Test-Path -LiteralPath $info.File -PathType Leaf)) {
    $found = @(Find-NotesSecret -Line @(Get-Content -LiteralPath $info.File -Encoding utf8))
    $secrets = if ($found.Count -eq 0) { 'none found' } else {
        ($found | ForEach-Object { "line $($_.Line): $($_.Kind)" }) -join '; '
    }
} elseif ($info.Status -in 'new', 'exclude') {
    $secrets = 'no file yet'
}
[pscustomobject]@{
    Status = $info.Status; File = $info.File; Repository = $info.Repository
    PossibleSecrets = $secrets; Note = $info.Note
}
Save-D365Usage -Result $info
