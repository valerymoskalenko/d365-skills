#Requires -Version 7.4
<#
.SYNOPSIS
    Reads the solutions of one Dataverse environment: the list, one solution with its components, what can block its
    import or removal, or the same solution in two environments. Read-only.
.DESCRIPTION
    Without -Solution, lists the visible solutions with version, publisher, managed or not, when they were installed or
    upgraded, and who created them. With -Solution, shows its components by type and by name, its connection references with or
    without a connection, and its environment variables with or without a value. Values of variables are never read.
    With -Blockers, shows the components that the solution needs and doesn't contain, the components outside it that
    need it, and the components that another solution also holds or that have an unmanaged layer.
    With -CompareWith, compares version and components with another environment of the project.
    It never signs in, and it sends only GET requests to tables and functions that Microsoft documents.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Solution
    The unique name of one solution, such as contoso_core. Not its display name.
.PARAMETER Name
    List: a part of the display name or of the unique name.
.PARAMETER Type
    With -Solution: a component type number, such as 60 for forms. Only these components are shown and named.
.EXAMPLE
    .\Get-D365Solution.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Name contoso
.EXAMPLE
    .\Get-D365Solution.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Solution contoso_core -Blockers
.EXAMPLE
    .\Get-D365Solution.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -Solution contoso_core -CompareWith QA
#>
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(ParameterSetName = 'List')][string]$Name,
    [Parameter(Mandatory, ParameterSetName = 'Detail')][Parameter(Mandatory, ParameterSetName = 'Blockers')][Parameter(Mandatory, ParameterSetName = 'Compare')][string]$Solution,
    [Parameter(ParameterSetName = 'Detail')][ValidateRange(1, 99999)][int]$Type,
    [Parameter(Mandatory, ParameterSetName = 'Blockers')][switch]$Blockers,
    [Parameter(Mandatory, ParameterSetName = 'Compare')][string]$CompareWith,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseSolution') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$null = $Blockers   # -Blockers only chooses the parameter set
$common = { param($Result) [ordered]@{
        Project = $config.Name; Environment = $Result.Environment; Type = $Result.Type; Host = $Result.Host
        ReadAs = $Result.ReadAs; ReadAt = $Result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
        Status = $Result.Status; Note = $Result.Note
    }
}
# A part is a list, or a text such as "not read: ...". An empty list is "none found".
$listText = { param($Value, [scriptblock]$Format)
    if ($Value -is [string]) { return $Value }
    $items = @($Value | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) { return 'none found' }
    return (@($items | ForEach-Object $Format) -join "`n")
}
$addSolution = { param($Summary, $Row)
    if ($null -eq $Row) { return }
    foreach ($property in 'Solution', 'UniqueName', 'Version', 'Managed', 'Publisher', 'Installed', 'CreatedBy', 'Modified', 'ModifiedBy', 'PatchOf') {
        $Summary[($property -eq 'Solution' ? 'SolutionName' : $property)] = $Row.$property
    }
}

switch ($PSCmdlet.ParameterSetName) {
    'List' {
        $query = @{}
        if ($Name) { $query.Name = $Name }
        $result = Get-D365SolutionList -Config $config -Environment $Environment -Query $query
        $isRead = $result.Status -eq 'ok'
        $summary = & $common $result
        $summary.Shown = $isRead ? @($result.Rows).Count : 'not read'
        $summary.MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
        [pscustomobject]$summary
        if ($isRead) { $result.Rows }
    }
    'Detail' {
        $query = @{ Solution = $Solution }
        if ($Type) { $query.Type = $Type }
        $result = Get-D365SolutionDetail -Config $config -Environment $Environment -Query $query
        $summary = & $common $result
        & $addSolution $summary $result.Solution
        $summary.Components = $result.ComponentCount
        $summary.ComponentsCut = $result.ComponentsCut
        $summary.ComponentTypes = & $listText $result.Types { "$($_.Type) ($($_.Number)): $($_.Count)" }
        $summary.NamesNotRead = $result.NamesNotRead
        $summary.ConnectionReferences = & $listText $result.ConnectionReferences { "$($_.Name) | $($_.DisplayName) | $($_.Connector) | connected: $($_.Connected)" }
        $summary.EnvironmentVariables = & $listText $result.EnvironmentVariables {
            "$($_.Variable) | $($_.DisplayName) | $($_.Type) | value: $($_.HasValue) | default value: $($_.HasDefault)$(if ($_.Finding) { " | $($_.Finding)" })"
        }
        # Named components come first. A large solution has thousands of components: -Type shows one type.
        $rows = $result.Components -is [string] ? @() : @($result.Components)
        $summary.ComponentsShown = $result.Components -is [string] ? $result.Components : "$([Math]::Min($rows.Count, 200)) of $($rows.Count)"
        [pscustomobject]$summary
        $rows | Select-Object -First 200
    }
    'Blockers' {
        $result = Get-D365SolutionBlocker -Config $config -Environment $Environment -Query @{ Solution = $Solution }
        $summary = & $common $result
        & $addSolution $summary $result.Solution
        $summary.MissingDependencies = & $listText $result.MissingDependencies { "needs $($_.Needs) | needed by $($_.NeededBy) | $($_.Kind)" }
        $summary.UninstallBlockers = & $listText $result.UninstallBlockers {
            "$($_.Dependent)$(if ($_.DependentSolution) { " in $($_.DependentSolution)" }) | requires $($_.Requires) | $($_.Kind)"
        }
        $summary.Shared = & $listText $result.Shared {
            "$($_.Component) | other solutions: $(if ($_.OtherSolutions) { $_.OtherSolutions } else { 'none' }) | unmanaged layer: $($_.UnmanagedLayer)"
        }
        $summary.SharedChecked = $result.SharedChecked
        [pscustomobject]$summary
    }
    'Compare' {
        $result = Compare-D365Solution -Config $config -Environment $Environment -Query @{ Solution = $Solution; CompareWith = $CompareWith }
        $summary = & $common $result
        $summary.Solution = ConvertTo-OneLine -Text $Solution
        $summary.CompareWith = ConvertTo-OneLine -Text $CompareWith
        $summary.SameVersion = $result.SameVersion
        $summary.Environments = & $listText $result.Sides {
            "$($_.Environment) ($($_.Type), $($_.Host)) | version $($_.Version) | managed: $($_.Managed) | installed $($_.Installed) | modified $($_.Modified) | $($_.Components) components | read as $($_.ReadAs)"
        }
        $summary.OnlyInFirst = $result.OnlyInFirst -is [string] ? $result.OnlyInFirst : @($result.OnlyInFirst).Count
        $summary.OnlyInSecond = $result.OnlyInSecond -is [string] ? $result.OnlyInSecond : @($result.OnlyInSecond).Count
        $summary.NotCompared = $result.NotCompared
        [pscustomobject]$summary
        if ($result.OnlyInFirst -isnot [string]) {
            foreach ($row in $result.OnlyInFirst) { $row | Select-Object -Property @{ Name = 'OnlyIn'; Expression = { $Environment } }, Type, Name, Id }
            foreach ($row in $result.OnlyInSecond) { $row | Select-Object -Property @{ Name = 'OnlyIn'; Expression = { $CompareWith } }, Type, Name, Id }
        }
    }
}
Save-D365Usage -Result $result
