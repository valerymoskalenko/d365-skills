#Requires -Version 7.4
<#
.SYNOPSIS
    Prepares an issue about this plugin: a text without private details, and a link to the filled-in GitHub form.
.DESCRIPTION
    Connects to nothing, sends nothing and saves nothing. The user reads the text, opens the link and submits the form.

    The report file is JSON. A problem: {"kind":"problem","title":"...","skill":"data-read","what":"...",
    "expected":"...","steps":"...","output":"..."}. An idea: {"kind":"idea","title":"...","skill":"...",
    "need":"...","idea":"..."}. Only title and what (or need) are required.

    Paths, email addresses, links, IDs, IP addresses, keys and the values from d365-project.json are removed. This
    can't find every name, so a person must read the text before it is submitted.
.PARAMETER ProjectFolder
    The current project folder, or the folder that contains the projects. Its d365-project.json files say which names
    to remove.
.EXAMPLE
    .\New-IssueReport.ps1 -ReportFile 'C:\Temp\report.json' -ProjectFolder 'C:\CodeRepo\Contoso'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReportFile,
    [string]$ProjectFolder
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'IssueReport') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

try {
    $result = New-IssueReport -ReportFile $ReportFile -ProjectFolder $ProjectFolder -PluginRoot (Join-Path $PSScriptRoot '..')
} catch {
    "Status: $(Get-D365ErrorStatus -ErrorRecord $_)"
    "Note: $(ConvertTo-OneLine -Text $_.Exception.Message)"
    Save-D365Usage -ErrorRecord $_
    return
}
# Plain lines, not a list: a formatted list would wrap the link and break it.
"Status: $($result.Status) (nothing was sent)"
"Repository: $($result.Repository)"
"Removed: $($result.Removed)"
"Project files checked for names: $($result.ProjectFiles)"
if ($result.Note) { "Note: $($result.Note)" }
"Link: $($result.Link)"
"Title: $($result.Title)"
'Text (everything below this line):'
$result.Text
Save-D365Usage -Result $result
