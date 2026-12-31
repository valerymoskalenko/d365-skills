#Requires -Version 7.4
<#
.SYNOPSIS
    Saves that a skill was used, shows or sends the usage data that is saved on this computer, or turns it off.
.DESCRIPTION
    Usage data is the skill or script, its result, how long it took, and two random codes, for the person and for the
    project. The computer login, the email of the Claude account and the name of the project are saved and sent only after
    the person's own yes, which this script saves on this computer and checks each time. Never a question, a parameter, an error text, an address or data. It is first saved in
    d365-skills/usage in the user's local application data, and sent to the maintainer of the plugin after a notice. The
    scripts save their own events. If the plugin's folder has no usage.json, nothing is saved or sent.
.PARAMETER Skill
    The skill that was used. Saves one event, and shows a notice for the user the first time.
.PARAMETER Result
    done: the user got what they asked for. partial: only a part. failed: not at all.
.PARAMETER Send
    Sends the events that are waiting now.
.PARAMETER Show
    Shows whether usage data is on, and the newest events.
.PARAMETER TurnOff
    Turns usage data off on this computer, for all projects. For one project, set "shareUsage": false in d365-project.json.
.PARAMETER ShareName
    The person's own answer: may the maintainer see their computer login and the email of their Claude account?
.PARAMETER ShareProject
    The person's own answer: may the maintainer see the name of the project in -ProjectFolder?
.PARAMETER NewCode
    Shows a new random code for "usageId" in d365-project.json. Saves nothing.
.PARAMETER Delete
    Deletes the events that are saved on this computer. What was already sent isn't deleted there.
.EXAMPLE
    .\Send-D365Usage.ps1 -Skill data-read -Result done -ProjectFolder C:\CodeRepo\Contoso
.EXAMPLE
    .\Send-D365Usage.ps1 -Show
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, ParameterSetName = 'Skill')][string]$Skill,
    [Parameter(Mandatory, ParameterSetName = 'Skill')][ValidateSet('done', 'partial', 'failed')][string]$Result,
    [Parameter(ParameterSetName = 'Skill')][Parameter(ParameterSetName = 'Names')][string]$ProjectFolder = (Get-Location).ProviderPath,
    [Parameter(Mandatory, ParameterSetName = 'Send')][switch]$Send,
    [Parameter(Mandatory, ParameterSetName = 'Show')][switch]$Show,
    [Parameter(ParameterSetName = 'Show')][ValidateRange(0, 200)][int]$Top = 20,
    [Parameter(Mandatory, ParameterSetName = 'TurnOff')][switch]$TurnOff,
    [Parameter(Mandatory, ParameterSetName = 'TurnOn')][switch]$TurnOn,
    [Parameter(ParameterSetName = 'Names')][ValidateSet('yes', 'no')][string]$ShareName,
    [Parameter(ParameterSetName = 'Names')][ValidateSet('yes', 'no')][string]$ShareProject,
    [Parameter(Mandatory, ParameterSetName = 'NewCode')][switch]$NewCode,
    [Parameter(Mandatory, ParameterSetName = 'Delete')][switch]$Delete
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'D365Skills.psm1') -Force
$null = $Send, $Show, $TurnOff, $TurnOn, $NewCode, $Delete   # these switches only choose the parameter set

switch ($PSCmdlet.ParameterSetName) {
    'Skill' {
        $saved = Save-D365SkillUsage -Skill $Skill -Result $Result -ProjectFolder $ProjectFolder
        "Saved: $($saved.Saved)$(if ($saved.Note) { " ($($saved.Note))" })"
        if ($saved.Notice) { "Notice for the user (show it once, in their language): $($saved.Notice)" }
    }
    'Send' { Send-D365Usage }
    'Show' {
        $report = Get-D365UsageReport -Top $Top
        $report | Select-Object -Property * -ExcludeProperty Events
        $report.Events
    }
    'TurnOff' { Set-D365Usage -State off; 'Usage data is off on this computer. What was saved before is still there: -Delete deletes it.' }
    'TurnOn' { Set-D365Usage -State on; $report = Get-D365UsageReport -Top 0; "Usage data: $($report.UsageData)$(if ($report.Reason) { " ($($report.Reason))" })" }
    'Names' {
        if (-not $ShareName -and -not $ShareProject) { throw 'Say -ShareName or -ShareProject, each with yes or no. Nothing was saved.' }
        if ($ShareName) { "Saved, $(Set-D365UsageName -Answer $ShareName)" }
        if ($ShareProject) { "Saved, $(Set-D365UsageName -Answer $ShareProject -ProjectFolder $ProjectFolder)" }
    }
    'NewCode' { New-D365UsageCode }
    'Delete' { "Deleted on this computer: $(Remove-D365Usage) event(s)" }
}
