#Requires -Version 7.4
<#
    ClaudeTest - shared functions for testing the plugin's skills in new Claude Code sessions.
    Nothing here answers a permission question or changes settings.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Variables that belong to the session that starts a test. A new session must not inherit them. For example, with
# CLAUDE_CODE_CHILD_SESSION, Claude Code doesn't save a transcript. User settings, such as CLAUDE_CONFIG_DIR, stay.
$script:SessionVariables = @(
    'CLAUDECODE', 'CLAUDE_PID', 'CLAUDE_AGENT_SDK_VERSION', 'CLAUDE_CODE_CHILD_NOTES_DIR', 'CLAUDE_CODE_CHILD_SESSION',
    'CLAUDE_CODE_EMIT_STARTUP_TIMING', 'CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING', 'CLAUDE_CODE_ENABLE_TASKS',
    'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_MESSAGING_SOCKET', 'CLAUDE_CODE_MESSAGING_TOKEN',
    'CLAUDE_CODE_QUESTION_PREVIEW_FORMAT', 'CLAUDE_CODE_SESSION_ATTENDED', 'CLAUDE_CODE_SESSION_ID',
    'CLAUDE_CODE_SSE_PORT', 'CLAUDE_CODE_STARTUP_FAILURE_RESULTS'
)

function Get-SessionVariableName {
    <#
    .SYNOPSIS
        Names of the variables that a new session must not inherit.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return $script:SessionVariables
}

function Get-ClaudePath {
    <#
    .SYNOPSIS
        Finds Claude Code: the command "claude", or else the newest copy in the VS Code extension.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $command = Get-Command -Name 'claude' -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if ($command) { return $command.Source }
    $pattern = Join-Path -Path $HOME -ChildPath '.vscode' -AdditionalChildPath 'extensions',
    'anthropic.claude-code-*', 'resources', 'native-binary', 'claude.exe'
    $file = Get-ChildItem -Path $pattern -ErrorAction Ignore | Sort-Object -Property LastWriteTime | Select-Object -Last 1
    if (-not $file) { throw 'Claude Code was not found.' }
    return $file.FullName
}

function Get-TranscriptFolder {
    <#
    .SYNOPSIS
        The folder where Claude Code saves the transcripts of a project folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Folder)
    $root = $env:CLAUDE_CONFIG_DIR ? $env:CLAUDE_CONFIG_DIR : (Join-Path -Path $HOME -ChildPath '.claude')
    $name = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Folder)) -replace '[^A-Za-z0-9]', '-'
    return (Join-Path -Path $root -ChildPath 'projects' -AdditionalChildPath $name)
}

function ConvertFrom-ClaudeEvent {
    <#
    .SYNOPSIS
        Converts one JSON line of a session to steps: text, tool calls and results.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Line,
        [int]$MaxLength = 500
    )
    if (-not $Line.Trim()) { return }
    # The last line can be incomplete while the session is still writing.
    try { $entry = $Line | ConvertFrom-Json -AsHashtable } catch { return }
    if ($entry -isnot [System.Collections.IDictionary] -or $entry['type'] -notin 'user', 'assistant') { return }
    $message = $entry['message']
    if ($message -isnot [System.Collections.IDictionary]) { return }
    # PowerShell turns the time into a date, so it's shown as local time here.
    $time = $entry['timestamp'] -is [datetime] ? $entry['timestamp'].ToLocalTime().ToString('HH:mm:ss') : [string]$entry['timestamp']
    $parts = $message['content'] -is [string] ? @(@{ type = 'text'; text = $message['content'] }) : @($message['content'])
    foreach ($part in $parts) {
        if ($part -isnot [System.Collections.IDictionary]) { continue }
        $kind = $entry['type']
        $text = switch ($part['type']) {
            'text' { $part['text'] }
            'tool_use' {
                $kind = "call $($part['name'])"
                $values = $part['input']
                $first = foreach ($key in 'command', 'skill', 'pattern', 'file_path') {
                    if ($values -is [System.Collections.IDictionary] -and $values[$key]) { $values[$key]; break }
                }
                $first ? $first : ($values | ConvertTo-Json -Depth 6 -Compress)
            }
            'tool_result' {
                $kind = $part['is_error'] ? 'result: error' : 'result'
                $part['content'] -is [string] ? $part['content'] : (
                    @($part['content'] | Where-Object { $_ -is [System.Collections.IDictionary] } | ForEach-Object { $_['text'] }) -join ' ')
            }
        }
        $text = ([string]$text -replace '\s+', ' ').Trim()
        if (-not $text) { continue }
        if ($text.Length -gt $MaxLength) { $text = $text.Substring(0, $MaxLength) + '...' }
        [pscustomobject]@{ Time = $time; Kind = $kind; Text = $text }
    }
}

Export-ModuleMember -Function 'ConvertFrom-ClaudeEvent', 'Get-ClaudePath', 'Get-SessionVariableName', 'Get-TranscriptFolder'
