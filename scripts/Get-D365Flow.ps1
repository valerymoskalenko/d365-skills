#Requires -Version 7.4
<#
.SYNOPSIS
    Reads Power Automate cloud flows that are stored in Dataverse: the list, one flow, or its runs. Read-only.
.DESCRIPTION
    Without -Flow, lists cloud flows with their triggers. With -Flow, shows one flow: its triggers, steps, connection
    references and whether they have a connection. With -Flow and -Runs, shows the runs that Dataverse saved, newest
    first. It never shows the definition text itself, values of parameters, headers or bodies, or the query of an
    address. It never signs in, and it sends only GET requests to tables. Only flows in a solution are stored in
    Dataverse; flows under My flows aren't.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Name
    List: a part of the flow name.
.PARAMETER Table
    List: table names, separated by commas. A flow is listed if its trigger uses one of them (logical name, such as
    account) or one of its steps does (the plural name in the Web API, such as accounts). Give both.
.PARAMETER Solution
    List: the unique name of a solution, such as contoso_automation.
.PARAMETER Flow
    The exact name of one flow, or its ID.
.PARAMETER Since
    Runs: only runs that started on this day (UTC) or later, such as 2026-01-31.
.EXAMPLE
    .\Get-D365Flow.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Table 'account,accounts'
.EXAMPLE
    .\Get-D365Flow.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Flow 'Contoso account sync'
.EXAMPLE
    .\Get-D365Flow.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Flow 'Contoso account sync' -Runs -Failed -Since 2026-01-31
#>
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(ParameterSetName = 'List')][string]$Name,
    [Parameter(ParameterSetName = 'List')][ValidateSet('On', 'Off', 'Suspended')][string]$State,
    [Parameter(ParameterSetName = 'List')][string[]]$Table = @(),
    [Parameter(ParameterSetName = 'List')][string]$Solution,
    [Parameter(Mandatory, ParameterSetName = 'Flow')][Parameter(Mandatory, ParameterSetName = 'Runs')][string]$Flow,
    [Parameter(Mandatory, ParameterSetName = 'Runs')][switch]$Runs,
    [Parameter(ParameterSetName = 'Runs')][switch]$Failed,
    [Parameter(ParameterSetName = 'Runs')][string]$Since,
    [Parameter(ParameterSetName = 'List')][Parameter(ParameterSetName = 'Runs')][ValidateRange(1, 200)][int]$Top = 20,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$null = $Runs   # -Runs only chooses the parameter set
$common = { param($Result) [ordered]@{
        Project = $config.Name; Environment = $Result.Environment; Type = $Result.Type; Host = $Result.Host
        ReadAs = $Result.ReadAs; ReadAt = $Result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
        Status = $Result.Status; Note = $Result.Note
    }
}
$join = { param([object[]]$Lines) if (@($Lines).Count -eq 0) { 'none' } else { @($Lines) -join "`n" } }

switch ($PSCmdlet.ParameterSetName) {
    'List' {
        # With "pwsh -File", a list is one value with commas.
        $tables = @($Table | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ })
        $query = @{ Top = $Top; Table = $tables }
        if ($Name) { $query.Name = $Name }
        if ($State) { $query.State = $State }
        if ($Solution) { $query.Solution = $Solution }
        $result = Get-D365FlowList -Config $config -Environment $Environment -Query $query
        $isRead = $result.Status -eq 'ok'
        $summary = & $common $result
        $summary.Matching = $isRead ? $result.Matching : 'not read'
        $summary.Shown = $isRead ? @($result.Rows).Count : 'not read'
        $summary.MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
        [pscustomobject]$summary
        if ($isRead) { $result.Rows }
    }
    'Flow' {
        $result = Get-D365FlowDetail -Config $config -Environment $Environment -Flow $Flow
        $summary = & $common $result
        $definition = $result.Definition
        $isRead = $null -ne $definition -and $definition.Status -eq 'ok'
        if ($result.Flow) {
            foreach ($property in 'Name', 'Id', 'State', 'Managed', 'Modified', 'Owner') { $summary["Flow$property"] = $result.Flow.$property }
        }
        if ($isRead) {
            $summary.Triggers = & $join @(foreach ($trigger in $definition.Triggers) {
                    $parts = foreach ($field in 'Type', 'Kind', 'Connector', 'Operation', 'Table', 'ChangeType', 'Scope', 'RunAs',
                        'SelectColumns', 'FilterRows', 'ActionName', 'Schedule') {
                        if ($trigger.$field) { "$field=$($trigger.$field)" }
                    }
                    "$($trigger.Name): $($parts -join '; ')"
                })
            $summary.ConnectionReferences = & $join @($result.ConnectionReferences | ForEach-Object {
                    "$(if ($_.LogicalName) { $_.LogicalName } else { '(none)' }) ($($_.Connector)): connected $($_.Connected)"
                })
            $summary.EnvironmentVariables = & $join $definition.EnvironmentVariables
            $summary.Links = & $join $definition.Links
            $summary.ChildFlows = & $join @($result.ChildFlows | ForEach-Object { "$($_.Id): $($_.Name)" })
            $summary.Steps = "$(@($definition.Actions).Count) shown of $($definition.ActionCount)"
        }
        if ($result.Status -eq 'several-found') { $summary.Matches = @($result.Matches).Count }
        [pscustomobject]$summary
        if ($result.Status -eq 'several-found') { $result.Matches }
        if ($isRead) {
            foreach ($step in $definition.Actions) {
                $parts = @($step.Type, "$($step.Connector) $($step.Operation)".Trim(), $step.Table, $(if ($step.ChildFlow) { "child flow $($step.ChildFlow)" })) |
                    Where-Object { $_ }
                "$($step.Path) | $($parts -join ' | ')"
            }
        }
    }
    'Runs' {
        if ($Top -gt 50) { throw 'For runs, -Top can be up to 50. Nothing was sent.' }
        $query = @{ Top = $Top; Failed = [bool]$Failed }
        if ($Since) { $query.Since = $Since }
        $result = Get-D365FlowRun -Config $config -Environment $Environment -Flow $Flow -Query $query
        $isRead = $result.Status -eq 'ok'
        $summary = & $common $result
        if ($result.Flow) { $summary.FlowName = $result.Flow.Name; $summary.FlowId = $result.Flow.Id; $summary.FlowState = $result.Flow.State }
        $summary.RunHistory = $result.RunHistory
        $summary.Rows = $isRead ? @($result.Rows).Count : 'not read'
        $summary.MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
        $summary.Total = $isRead ? $result.Total : 'not read'
        [pscustomobject]$summary
        if ($result.Status -eq 'several-found') { $result.Matches }
        if ($isRead) { $result.Rows }
    }
}
Save-D365Usage -Result $result
