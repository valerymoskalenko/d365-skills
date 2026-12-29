#Requires -Version 7.4
<#
.SYNOPSIS
    Lists the commands that a script uses but can't find with only the modules that it loads itself.
.DESCRIPTION
    Used by the Commands tests. Run it in a new PowerShell process: other tests load more modules, and that can
    hide a missing one. The script under test isn't run, so nothing is sent. The last line is always
    "checked with: <modules>".
.PARAMETER Path
    The script to check.
.PARAMETER ModuleFolder
    More folders where the script's modules can be, besides the script's own folder. For example, a script in a
    subfolder of the plugin that loads the plugin's shared modules.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [string[]]$ModuleFolder = @()
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-UsedCommand {
    # Names of the commands in a file, without the functions that it defines itself.
    param([string]$File)
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$null)
    $own = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
            ForEach-Object Name)
    $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) |
        ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -and $_ -notin $own } | Sort-Object -Unique
}

# The modules that the script loads: all names in its text that match a module file in the folders.
$text = Get-Content -LiteralPath $Path -Raw
$loadLines = @($text -split '\r?\n' | Where-Object { $_ -match 'Import-Module' }) -join "`n"
# pwsh -File passes a list as one value with commas.
$folders = @(Split-Path -Parent $Path) + @($ModuleFolder | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$modules = @($folders | ForEach-Object { Get-ChildItem -Path (Join-Path $_ '*.psm1') } | Where-Object {
        $loadLines -match "['\\/]$([regex]::Escape($_.BaseName))(\.psm1)?'" })
foreach ($module in $modules) { Import-Module $module.FullName -Force }

foreach ($name in Get-UsedCommand -File $Path) {
    if (-not (Get-Command -Name $name -ErrorAction Ignore)) { "$(Split-Path -Leaf $Path): $name" }
}
foreach ($module in $modules) {
    $loaded = Get-Module -Name $module.BaseName
    foreach ($name in Get-UsedCommand -File $module.FullName) {
        $found = & $loaded { param($Command) Get-Command -Name $Command -ErrorAction Ignore } $name
        if (-not $found) { "$($module.Name): $name" }
    }
}
"checked with: $(($modules | ForEach-Object BaseName) -join ', ')"
