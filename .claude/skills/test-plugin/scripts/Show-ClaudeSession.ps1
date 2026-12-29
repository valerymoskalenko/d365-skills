#Requires -Version 7.4
<#
.SYNOPSIS
    Shows the steps of the newest Claude Code session in a project folder that started after a given time. Read-only.
.DESCRIPTION
    Reads the transcript, also while the session is running. If there's no transcript, it stops with an error. That
    doesn't show what the session is doing or waiting for.
.PARAMETER StartedAfter
    Only sessions created after this time. Use StartedAt from Start-ClaudeWindow.ps1, so that another session
    in the same folder isn't shown by mistake.
.PARAMETER Last
    Show only the last steps.
.EXAMPLE
    .\Show-ClaudeSession.ps1 -Folder C:\CodeRepo\Contoso -StartedAfter $window.StartedAt -Last 10 | Format-List
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][datetime]$StartedAfter,
    [ValidateRange(1, 1000)][int]$Last = 30,
    [ValidateRange(50, 10000)][int]$MaxLength = 500
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeTest.psm1') -Force

$transcriptFolder = Get-TranscriptFolder -Folder $Folder
$file = Get-ChildItem -Path (Join-Path $transcriptFolder '*.jsonl') -File -ErrorAction Ignore |
    Where-Object { $_.CreationTime -gt $StartedAfter } | Sort-Object -Property CreationTime | Select-Object -Last 1
if (-not $file) {
    throw ("No transcript was created after $StartedAfter. This doesn't show what the session is doing. " +
        'Check the window itself, or ask the user what it shows.')
}
# The session can still be writing, so open the file without blocking it.
$stream = [IO.FileStream]::new($file.FullName, 'Open', 'Read', 'ReadWrite, Delete')
$reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
try { $lines = $reader.ReadToEnd() -split '\r?\n' } finally { $reader.Dispose() }
$lines | ForEach-Object { ConvertFrom-ClaudeEvent -Line $_ -MaxLength $MaxLength } | Select-Object -Last $Last
