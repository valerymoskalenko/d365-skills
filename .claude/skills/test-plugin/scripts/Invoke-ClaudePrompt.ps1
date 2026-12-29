#Requires -Version 7.4
<#
.SYNOPSIS
    Sends one prompt to a new Claude Code session and shows the tools it used, what was denied, and its answer.
.DESCRIPTION
    Uses "claude -p", which can't show a permission question. A command that needs one is stopped. By default, the
    session can only read files and use skills. It has no MCP servers, and its transcript isn't saved.
.PARAMETER Tools
    The only built-in tools that the session can use. Add PowerShell only for read-only tests.
.PARAMETER InstructionsFile
    Text to add to the session's instructions, for example the project instructions that
    scripts\Get-ProjectInstructions.ps1 shows, saved to a temporary file. Changes no files.
.PARAMETER PluginDir
    Loads the plugin from this folder instead of the installed one, for this session only. Use it for a copy
    with a script that sends nothing.
.PARAMETER AllowedTools
    Permission rules that allow these commands without a question, for this session only. Use them only with
    -PluginDir and a copy with a script that sends nothing.
.PARAMETER ShowAllDescriptions
    Gives the list of skills more space in this session, so that no descriptions are left out. Without it, the
    test shows what happens with the normal settings on this computer.
.EXAMPLE
    .\Invoke-ClaudePrompt.ps1 -Folder C:\Temp\Contoso -Prompt "What's wrong here? See error.png."
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$Prompt,
    [string[]]$Tools = @('Read', 'Grep', 'Glob', 'Skill'),
    [ValidateSet('default', 'auto')][string]$PermissionMode = 'default',
    [string]$Model = 'sonnet',
    [ValidateRange(0.1, 10)][double]$MaxBudgetUsd = 2,
    [string]$InstructionsFile,
    [string]$PluginDir,
    [string[]]$AllowedTools,
    [switch]$ShowAllDescriptions,
    [ValidateRange(30, 1800)][int]$TimeoutSeconds = 500
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeTest.psm1') -Force

$fullFolder = (Resolve-Path -LiteralPath $Folder).ProviderPath
if ($fullFolder -match '~[0-9]') {
    # Claude Code treats a short Windows name as another folder, and then denies access to the project's files.
    throw "Use the full folder name, without a short name such as NAME~1: $fullFolder"
}
$startInfo = [System.Diagnostics.ProcessStartInfo]::new((Get-ClaudePath))
$startInfo.WorkingDirectory = $fullFolder
$startInfo.UseShellExecute = $false
$startInfo.RedirectStandardInput = $true
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$utf8 = [Text.UTF8Encoding]::new($false)
$startInfo.StandardInputEncoding = $utf8
$startInfo.StandardOutputEncoding = $utf8
$startInfo.StandardErrorEncoding = $utf8
$arguments = @(
    '-p', '--output-format', 'stream-json', '--verbose', '--no-session-persistence', '--strict-mcp-config'
    '--model', $Model, '--max-budget-usd', $MaxBudgetUsd.ToString([cultureinfo]::InvariantCulture)
    '--permission-mode', $PermissionMode, '--tools', ($Tools -join ',')
)
if ($InstructionsFile) {
    $arguments += '--append-system-prompt', (Get-Content -LiteralPath $InstructionsFile -Raw -Encoding utf8)
}
if ($PluginDir) {
    $pluginFolder = (Resolve-Path -LiteralPath $PluginDir).ProviderPath
    $arguments += '--plugin-dir', $pluginFolder
    # For this session only, turn off the installed plugin, so that the copy is the only one. An installed plugin
    # is "<name>@<marketplace>", and the marketplace has the plugin's name.
    $manifest = Get-Content -LiteralPath (Join-Path -Path $pluginFolder -ChildPath '.claude-plugin' -AdditionalChildPath 'plugin.json') -Raw | ConvertFrom-Json
    $enabledPlugins = [ordered]@{ 'd365-skills@d365-skills' = $false }
    $enabledPlugins["$($manifest.name)@$($manifest.name)"] = $false
    $arguments += '--settings', (@{ enabledPlugins = $enabledPlugins } | ConvertTo-Json -Compress)
}
if ($AllowedTools) {
    if (-not $PluginDir) { throw 'Use -AllowedTools only with -PluginDir and a copy with a script that sends nothing.' }
    $arguments += '--allowedTools', ($AllowedTools -join ',')
}
foreach ($argument in $arguments) { $startInfo.ArgumentList.Add($argument) }
foreach ($name in Get-SessionVariableName) { $null = $startInfo.Environment.Remove($name) }
$startInfo.Environment['D365_SKILLS_USAGE'] = 'off'   # a test isn't real use
if ($ShowAllDescriptions) { $startInfo.Environment['SLASH_COMMAND_TOOL_CHAR_BUDGET'] = '200000' }

$watch = [System.Diagnostics.Stopwatch]::StartNew()
$process = [System.Diagnostics.Process]::Start($startInfo)
try {
    $outputTask = $process.StandardOutput.ReadToEndAsync()
    $errorTask = $process.StandardError.ReadToEndAsync()
    # From standard input, so that the prompt isn't part of the command line.
    $process.StandardInput.Write($Prompt)
    $process.StandardInput.Close()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
        $process.Kill($true)
        throw "Claude Code did not finish in $TimeoutSeconds seconds, so it was stopped."
    }
    $lines = $outputTask.GetAwaiter().GetResult() -split '\r?\n'
    $errorText = $errorTask.GetAwaiter().GetResult().Trim()
    $exitCode = $process.ExitCode
} finally { $process.Dispose() }

$final = $lines | Where-Object { $_ -like '*"type":"result"*' } | ForEach-Object {
    try { $_ | ConvertFrom-Json -AsHashtable } catch { Write-Verbose 'A result line could not be read.' }
} | Where-Object { $_['type'] -eq 'result' } | Select-Object -Last 1
if (-not $final) { throw "Claude Code returned no result (exit code $exitCode). $errorText" }
$steps = @($lines | ForEach-Object { ConvertFrom-ClaudeEvent -Line $_ })
[pscustomobject]@{
    Seconds = [Math]::Round($watch.Elapsed.TotalSeconds)
    IsError = [bool]$final['is_error']
    Calls   = @($steps | Where-Object Kind -Like 'call *' | ForEach-Object { "$($_.Kind.Substring(5)): $($_.Text)" })
    Denied  = @(@($final['permission_denials']) | Where-Object { $_ } | ForEach-Object { $_ | ConvertTo-Json -Depth 5 -Compress })
    Answer  = [string]$final['result']
}
