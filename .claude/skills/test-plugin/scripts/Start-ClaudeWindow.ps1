#Requires -Version 7.4
<#
.SYNOPSIS
    Opens a normal interactive Claude Code session in a new window, with the first prompt already sent.
.DESCRIPTION
    Use this when a person must answer a question or a permission prompt. The session uses that person's normal
    settings and saves a transcript, which Show-ClaudeSession.ps1 can read. This script never answers for the person.
.PARAMETER ReportTo
    The name of the Claude Code session that runs the test, as ListAgents shows it. The prompt then ends with a
    request to send a short report to that session with SendMessage when the work is done or stops. The report is
    the test session's own account, so check the result in another place.
.PARAMETER ClaudePath
    Default: found automatically. Tests use a script that only shows its input.
.EXAMPLE
    .\Start-ClaudeWindow.ps1 -Folder C:\CodeRepo\Contoso -Prompt 'What changed in this project this week?' -Title 'Contoso test'
.EXAMPLE
    .\Start-ClaudeWindow.ps1 -Folder C:\CodeRepo\Contoso -Prompt 'Close task 123.' -ReportTo 'd365-skills-a1'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$Prompt,
    [string]$Title = 'Claude test - please answer the questions here',
    [ValidatePattern('\A[A-Za-z0-9._-]{1,64}\z')][string]$ReportTo,
    [string]$ClaudePath,
    [ValidateSet('Normal', 'Hidden')][string]$WindowStyle = 'Normal'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeTest.psm1') -Force

if ($ReportTo) {
    $Prompt += "`n`n(Test note: when this is done, or if you stop, send a short report to the Claude Code session " +
    "named '$ReportTo' with the SendMessage tool: each command you ran, its status, the result, and anything " +
    "unexpected. Never include passwords, tokens or links with access codes. Don't wait for an answer from that session.)"
}

$fullFolder = (Resolve-Path -LiteralPath $Folder).ProviderPath
if ($fullFolder -match '~[0-9]') {
    # Claude Code treats a short Windows name as another folder, and then denies access to the project's files.
    throw "Use the full folder name, without a short name such as NAME~1: $fullFolder"
}
if (-not $ClaudePath) { $ClaudePath = Get-ClaudePath }
# NO_COLOR comes from the VS Code extension. A window for a person should show colors, as a normal session does.
$remove = @(Get-SessionVariableName) + 'NO_COLOR'
$values = @{ Folder = $fullFolder; Prompt = $Prompt; Title = $Title; Claude = $ClaudePath; Remove = $remove } |
    ConvertTo-Json -Compress
# Base64, so that quotes and other characters in the values can't become part of the command.
$encodedValues = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($values))
$command = @"
`$values = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$encodedValues')) | ConvertFrom-Json
foreach (`$name in `$values.Remove) { [Environment]::SetEnvironmentVariable(`$name, [NullString]::Value, 'Process') }
`$env:D365_SKILLS_USAGE = 'off'   # a test isn't real use
`$Host.UI.RawUI.WindowTitle = `$values.Title
Set-Location -LiteralPath `$values.Folder
& `$values.Claude `$values.Prompt
"@
$encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
if ($PSCmdlet.ShouldProcess($fullFolder, 'Open a Claude Code window')) {
    $noExit = $WindowStyle -eq 'Normal' ? @('-NoExit') : @()
    $process = Start-Process -FilePath 'pwsh' -WorkingDirectory $fullFolder -WindowStyle $WindowStyle -PassThru `
        -ArgumentList (@('-NoProfile') + $noExit + @('-EncodedCommand', $encodedCommand))
    [pscustomobject]@{ ProcessId = $process.Id; StartedAt = $process.StartTime; Title = $Title }
}
