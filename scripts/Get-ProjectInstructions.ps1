#Requires -Version 7.4
<#
.SYNOPSIS
    Shows the text that project-setup adds to CLAUDE.local.md, so that Claude chooses this plugin's skills.
.DESCRIPTION
    Reads only the plugin's own files: plugin.json, the template and one line from each skill folder. It doesn't
    connect to any service, and doesn't create or change files. The skill prefix is this plugin's name. The text is
    shown as plain lines after "Text", without line wrapping.
.EXAMPLE
    .\Get-ProjectInstructions.ps1
#>
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'ProjectNotes') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$result = try {
    Get-D365ProjectInstructionText -PluginRoot (Join-Path $PSScriptRoot '..')
} catch {
    [pscustomobject]@{
        Status = Get-D365ErrorStatus -ErrorRecord $_; Plugin = $null; Skills = 0; Text = $null
        Note = ConvertTo-OneLine -Text $_.Exception.Message
    }
}
# Plain lines, not a list: a formatted list would wrap the long lines and indent them.
"Status: $($result.Status)"
"Plugin: $($result.Plugin)"
"Skills: $($result.Skills)"
if ($result.Status -eq 'ok') { 'Text (everything below this line):'; $result.Text.TrimEnd() } else { "Note: $($result.Note)" }
Save-D365Usage -Result $result
