#Requires -Version 7.4
<#
    DataverseSolution - reads the solutions of a Dataverse environment for the data-read skill: the list, one
    solution with its components, what blocks an import or a removal, and the same solution in two environments.
    Read-only.

    Everything comes from tables and functions that Microsoft documents, through D365Skills.psm1 (GET only):
    solution, solutioncomponent, dependency (RetrieveMissingDependencies, RetrieveDependenciesForUninstall),
    connectionreference, environmentvariabledefinition and environmentvariablevalue:
    https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/solution
    https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/solutioncomponent
    https://learn.microsoft.com/power-platform/alm/check-solution-dependencies

    The table solutioncomponent has only IDs and type numbers. Names are read from the table of each type (forms,
    views, processes and so on), as Microsoft's own sample does. The list of components with names that the maker
    portal shows (msdyn_solutioncomponentsummaries) isn't documented on Microsoft Learn, so it isn't used here.
    Values of environment variables are never requested: they can hold a key.
    Import D365Skills, DataRead and DataverseFlow first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:UniqueName = '\A[A-Za-z0-9_]{1,100}\z'
$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
$script:LabelSuffix = '@OData.Community.Display.V1.FormattedValue'
$script:SolutionFields = @(
    'solutionid', 'uniquename', 'friendlyname', 'version', 'ismanaged', 'installedon', 'modifiedon', '_publisherid_value',
    '_createdby_value', '_modifiedby_value', '_parentsolutionid_value'
)
# Component type -> the table that has its name. The type numbers are the documented choices of solutioncomponent.
$script:NamedTypes = @{
    20 = @{ Entity = 'roles'; Id = 'roleid'; Name = 'name' }
    26 = @{ Entity = 'savedqueries'; Id = 'savedqueryid'; Name = 'name' }
    29 = @{ Entity = 'workflows'; Id = 'workflowid'; Name = 'name'; Detail = @('category', 'statecode') }
    60 = @{ Entity = 'systemforms'; Id = 'formid'; Name = 'name' }
    61 = @{ Entity = 'webresourceset'; Id = 'webresourceid'; Name = 'name' }
    91 = @{ Entity = 'pluginassemblies'; Id = 'pluginassemblyid'; Name = 'name' }
    92 = @{ Entity = 'sdkmessageprocessingsteps'; Id = 'sdkmessageprocessingstepid'; Name = 'name' }
    300 = @{ Entity = 'canvasapps'; Id = 'canvasappid'; Name = 'displayname' }
    380 = @{ Entity = 'environmentvariabledefinitions'; Id = 'environmentvariabledefinitionid'; Name = 'schemaname' }
}
$script:TypeOrder = @(29, 1, 60, 26, 380, 61, 300, 9, 20, 92, 91)   # the types that are named first
$script:MaxNamed = 200       # components that get a name in one read
$script:MaxById = 30         # tables, and choices, that are named: one request each
$script:MaxShared = 300      # components that are checked for other solutions
$script:MaxListed = 200      # rows of a difference between two environments
# Types whose name in $script:NamedTypes, or in the table definition, is unique and stays the same in each environment.
# The other types have a display name: two forms can have the same one.
$script:StableNames = @(1, 9, 61, 91, 380)
# From this number up, a component type has another number in each environment. Microsoft documents no list of them.
$script:FirstLocalType = 10000
$script:NoNameNote = 'Columns, relationships and other parts of a table have a name only through their table: ' +
'describe the table to see them. A type without a table of names here is shown with its ID.'

function Get-MaxComponent {
    # Components of one solution that are read. Tests mock this function.
    [CmdletBinding()]
    [OutputType([int])]
    param()
    return 5000
}

function Get-ValueList {
    # The list of an answer. A missing list is an error, never an empty list. Assign the result to a variable.
    [CmdletBinding()]
    param($Answer, [Parameter(Mandatory)][string]$What)
    if ($Answer -isnot [System.Collections.IDictionary] -or -not $Answer.Contains('value') -or $Answer['value'] -isnot [System.Collections.IList]) {
        throw (New-D365Error -Status 'failed' -Message "$What came back in an unexpected form. Nothing of it is shown.")
    }
    if (@($Answer.Keys | Where-Object { $_ -match '\A@odata\.nextLink\z' }).Count -gt 0) {
        throw (New-D365Error -Status 'failed' -Message "$What has more rows than one read takes, so the list would be a part.")
    }
    return , @($Answer['value'] | Where-Object { $_ -is [System.Collections.IDictionary] })
}

function Get-RowText {
    # A value of a row as safe text: its label if the service sent one. Rows come from Read-D365Table ("@label")
    # or from an answer that was read as it is (the full name of the label).
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Row, [Parameter(Mandatory)][string]$Name, [int]$MaxLength = 150, [switch]$NoLabel)
    $value = $null
    if (-not $NoLabel) { foreach ($key in "$Name@label", "$Name$($script:LabelSuffix)") { if ($Row.Contains($key) -and $Row[$key]) { $value = $Row[$key]; break } } }
    if ($null -eq $value -and $Row.Contains($Name)) { $value = $Row[$Name] }
    if ($null -eq $value) { return '' }
    return Get-SafeText -Text ([string]$value) -MaxLength $MaxLength
}

function Read-AllRow {
    # All matching rows of one Dataverse table, page by page, up to -Max. Rows are hashtables; a label is "<column>@label".
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Entity, [Parameter(Mandatory)][string[]]$Select,
        [string[]]$Where = @(), [Parameter(Mandatory)][int]$Max
    )
    $query = @{ Session = $Session; Entity = $Entity; Select = $Select; Where = $Where; Top = $Max; PageSize = 1000 }
    $rows = [System.Collections.Generic.List[object]]::new()
    $received = 0
    $next = ''
    do {
        $json = $next ? (Invoke-D365DataRead @query -NextLink $next) : (Invoke-D365DataRead @query)
        $answer = ConvertFrom-DataAnswer -Json $json -Top ($Max - $rows.Count)
        foreach ($line in $answer.Rows) { $rows.Add((ConvertFrom-JsonText -Json $line)) }
        $received += $answer.Received
        $next = $answer.NextLink
        # Each page must have rows, so that the pages end.
    } while ($next -and $answer.Received -gt 0 -and $received -le $Max)
    return [pscustomobject]@{ Rows = $rows.ToArray(); HasMore = [bool]$next -or $received -gt $Max }
}

function Read-RowById {
    # The rows of one table for a list of IDs, 25 IDs in one request. Assign the result to a variable.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Entity, [Parameter(Mandatory)][string]$IdColumn,
        [Parameter(Mandatory)][string[]]$Select, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ids
    )
    $rows = [System.Collections.Generic.List[object]]::new()
    for ($start = 0; $start -lt $Ids.Count; $start += 25) {
        $chunk = @($Ids | Select-Object -Skip $start -First 25 | ForEach-Object { "$IdColumn eq guid:$_" })
        $json = Invoke-D365LinkedRead -Session $Session -Entity $Entity -Select $Select -Top 1000 -AnyOf @(, $chunk)
        $list = Get-ValueList -Answer (ConvertFrom-JsonText -Json $json) -What "The rows of $Entity"
        foreach ($row in $list) { $rows.Add($row) }
    }
    return , $rows.ToArray()
}

function Get-TypeLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][int]$Type, [string]$Label)
    if ($Label) { return Get-SafeText -Text $Label -MaxLength 60 }
    return "type $Type"
}

function Get-ComponentName {
    <#
    .SYNOPSIS
        Names for solution components, from the documented table of each type. Returns "<type>:<id>" -> Name and Detail,
        and the types whose names couldn't be read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [AllowEmptyCollection()][object[]]$Components = @(), [int]$Max = $script:MaxNamed)
    $names = @{}
    $failed = [System.Collections.Generic.List[string]]::new()
    $left = $Max
    $types = @($script:TypeOrder) + @($Components | ForEach-Object { $_.Type } | Where-Object { $_ -notin $script:TypeOrder } | Sort-Object -Unique)
    foreach ($type in $types) {
        $ids = @($Components | Where-Object { $_.Type -eq $type } | ForEach-Object { $_.Id.ToLowerInvariant() } | Select-Object -Unique)
        if ($ids.Count -eq 0 -or $left -le 0) { continue }
        try {
            if ($script:NamedTypes.ContainsKey($type)) {
                $source = $script:NamedTypes[$type]
                $ids = @($ids | Select-Object -First $left)
                $left -= $ids.Count
                $details = @($source.ContainsKey('Detail') ? $source.Detail : @())
                $rows = Read-RowById -Session $Session -Entity $source.Entity -IdColumn $source.Id -Select (@($source.Id, $source.Name) + $details) -Ids $ids
                foreach ($row in $rows) {
                    $names["${type}:$(([string]$row[$source.Id]).ToLowerInvariant())"] = [pscustomobject]@{
                        # Some plug-in steps have no name: then the ID says which one it is.
                        Name = (Get-RowText -Row $row -Name $source.Name) ? (Get-RowText -Row $row -Name $source.Name) : "(no name) $(([string]$row[$source.Id]).ToLowerInvariant())"
                        Detail = @($details | ForEach-Object { Get-RowText -Row $row -Name $_ -MaxLength 40 } | Where-Object { $_ }) -join ', '
                    }
                }
            } elseif ($type -eq 1 -and $ids.Count -gt $script:MaxById) {
                # Many tables: one read of the names of all tables.
                $list = Get-ValueList -Answer (Invoke-D365DesignRead -Session $Session -Read Tables) -What 'The list of tables'
                foreach ($item in $list) {
                    $id = ([string]$item['MetadataId']).ToLowerInvariant()
                    if ($item['LogicalName'] -and $ids -contains $id) { $names["1:$id"] = [pscustomobject]@{ Name = Get-SafeText -Text ([string]$item['LogicalName']) -MaxLength 150; Detail = '' } }
                }
            } elseif ($type -in 1, 9) {
                # One request for each table or choice: Microsoft documents no read of several by ID.
                foreach ($id in @($ids | Select-Object -First ([Math]::Min($script:MaxById, $left)))) {
                    $left--
                    $answer = Invoke-D365DesignRead -Session $Session -Read ($type -eq 1 ? 'TableById' : 'ChoiceById') -Id $id
                    $name = $answer -is [System.Collections.IDictionary] ? [string]$answer[($type -eq 1 ? 'LogicalName' : 'Name')] : ''
                    if ($name) { $names["${type}:$id"] = [pscustomobject]@{ Name = Get-SafeText -Text $name -MaxLength 150; Detail = '' } }
                }
            }
        } catch { $failed.Add("type $type ($(Get-D365ErrorStatus -ErrorRecord $_))") }
    }
    return [pscustomobject]@{ Names = $names; Failed = $failed.ToArray() }
}

function Format-Component {
    # "<type>: <name>", or "<type>: <ID> (name not read)".
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][int]$Type, [string]$Label, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][hashtable]$Names)
    $known = $Names["${Type}:$($Id.ToLowerInvariant())"]
    $typeText = Get-TypeLabel -Type $Type -Label $Label
    if ($known) { return "${typeText}: $($known.Name)" }
    return "${typeText}: $($Id.ToLowerInvariant()) (name not read)"
}

function ConvertTo-SolutionRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Row)
    return [pscustomobject]@{
        Solution = Get-RowText -Row $Row -Name 'friendlyname'; UniqueName = Get-RowText -Row $Row -Name 'uniquename'
        Version = Get-RowText -Row $Row -Name 'version' -MaxLength 40; Managed = $Row['ismanaged'] -eq $true ? 'yes' : 'no'
        Publisher = Get-RowText -Row $Row -Name '_publisherid_value' -MaxLength 100
        Installed = Get-RowText -Row $Row -Name 'installedon' -NoLabel -MaxLength 40; CreatedBy = Get-RowText -Row $Row -Name '_createdby_value' -MaxLength 100
        Modified = Get-RowText -Row $Row -Name 'modifiedon' -NoLabel -MaxLength 40; ModifiedBy = Get-RowText -Row $Row -Name '_modifiedby_value' -MaxLength 100
        PatchOf = Get-RowText -Row $Row -Name '_parentsolutionid_value' -MaxLength 100
    }
}

function Get-SolutionContent {
    # One solution by its unique name, with the type and ID of each component. Throws with a status.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Solution)
    $found = Read-D365Table -Session $Session -Entity 'solutions' -Select $script:SolutionFields -Top 2 -Where "uniquename eq text:$Solution"
    $rows = @($found.Rows)
    if ($rows.Count -ne 1 -or [string]$rows[0]['solutionid'] -notmatch $script:GuidPattern) {
        throw (New-D365Error -Status 'not-found' -Message (
                "No solution with the unique name '$Solution' is visible to this account in $($Session.Environment). Use the unique name, not the display " +
                'name: list the solutions to see it.'))
    }
    $id = [string]$rows[0]['solutionid']
    $read = Read-AllRow -Session $Session -Entity 'solutioncomponents' -Select 'componenttype', 'objectid', 'rootcomponentbehavior' `
        -Where "_solutionid_value eq guid:$id" -Max (Get-MaxComponent)
    $components = foreach ($row in $read.Rows) {
        $type = 0
        if (-not [int]::TryParse([string]$row['componenttype'], [ref]$type) -or [string]$row['objectid'] -notmatch $script:GuidPattern) {
            throw (New-D365Error -Status 'failed' -Message 'The components of the solution came back in an unexpected form. Nothing of them is shown.')
        }
        [pscustomobject]@{ Type = $type; Label = [string]$row['componenttype@label']; Id = ([string]$row['objectid']).ToLowerInvariant() }
    }
    return [pscustomobject]@{ Row = $rows[0]; Id = $id; Components = @($components); Cut = $read.HasMore }
}

function New-SolutionResult {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Environment)
    return [ordered]@{ Environment = $Environment; Type = ''; Host = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = '' }
}

function Set-SolutionSession {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result, [Parameter(Mandatory)][pscustomobject]$Session)
    $Result.Environment = $Session.Environment
    $Result.Type = $Session.Type
    $Result.Host = $Session.Host
    $Result.ReadAs = "$($Session.AccountAlias) ($($Session.Account))"
}

function Assert-SolutionName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Solution)
    if ($Solution -notmatch $script:UniqueName) {
        throw (New-D365Error -Status 'config-error' -Message 'Give the unique name of the solution (letters, numbers and _), such as contoso_core, not its display name. Nothing was sent.')
    }
}

function Get-D365SolutionList {
    <#
    .SYNOPSIS
        Lists the visible solutions of one environment: version, publisher, managed or not, when it was installed and
        by whom. Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Name (a part of the display name or of the unique name).
        Installed is when the solution was installed or upgraded, as Microsoft describes the column, and CreatedBy is
        who created it in this environment. Modified and ModifiedBy are the last change of the solution itself, such as an update.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-SolutionResult -Environment $Environment
    $result.Rows = 'not read'; $result.HasMore = $false
    $session = $null
    try {
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-SolutionSession -Result $result -Session $session
        $read = Read-D365Table -Session $session -Entity 'solutions' -Select $script:SolutionFields -Top 1000 -Where 'isvisible eq bool:true'
        $part = [string]$Query['Name']
        $rows = @($read.Rows | ForEach-Object { ConvertTo-SolutionRow -Row $_ } | Where-Object {
                -not $part -or $_.Solution.Contains($part, [StringComparison]::OrdinalIgnoreCase) -or $_.UniqueName.Contains($part, [StringComparison]::OrdinalIgnoreCase)
            } | Sort-Object Solution, UniqueName)
        $result.Rows = $rows
        $result.HasMore = $read.HasMore
        if ($read.HasMore) { $result.Note = 'Only the first 1000 solutions were read.' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = 'not read'
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-D365SolutionDetail {
    <#
    .SYNOPSIS
        Shows one solution: its components by type and by name, its connection references with or without a
        connection, and its environment variables with or without a value. Read-only.
    .DESCRIPTION
        Query keys: Solution (unique name), Type (a component type number: only these components are named).
        Each part is a list or "not read: <reason>". Values of environment variables are never read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-SolutionResult -Environment $Environment
    $partNames = 'Types', 'Components', 'ConnectionReferences', 'EnvironmentVariables'
    $result.Solution = $null; $result.ComponentCount = 'not read'; $result.ComponentsCut = 'not read'
    foreach ($part in $partNames) { $result[$part] = 'not read' }
    $result.NamesNotRead = ''
    $session = $null
    try {
        $solution = [string]$Query['Solution']
        Assert-SolutionName -Solution $solution
        $onlyType = $Query.ContainsKey('Type') ? [int]$Query['Type'] : 0
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-SolutionSession -Result $result -Session $session
        $content = Get-SolutionContent -Session $session -Solution $solution
        $result.Solution = ConvertTo-SolutionRow -Row $content.Row
        $result.ComponentCount = $content.Components.Count
        $result.ComponentsCut = $content.Cut ? "yes: only the first $($content.Components.Count) components were read" : 'no'
        $ids = [System.Collections.Generic.HashSet[string]]::new([string[]]@($content.Components | ForEach-Object Id), [StringComparer]::OrdinalIgnoreCase)
        $gaps = [System.Collections.Generic.List[string]]::new()
        if ($content.Cut) { $gaps.Add('components after the first ' + $content.Components.Count) }

        # A connection reference has a type number of its own in each environment. So it is found by its ID.
        $references = @{}
        try {
            $read = Read-D365Table -Session $session -Entity 'connectionreferences' -Top 1000 -OrderBy 'connectionreferencelogicalname' `
                -Select 'connectionreferenceid', 'connectionreferencelogicalname', 'connectionreferencedisplayname', 'connectionid', 'connectorid'
            if ($read.HasMore) { throw (New-D365Error -Status 'failed' -Message 'The environment has more than 1000 connection references, so the list would be a part.') }
            foreach ($row in @($read.Rows)) { if ($ids.Contains([string]$row['connectionreferenceid'])) { $references[([string]$row['connectionreferenceid']).ToLowerInvariant()] = $row } }
            $result.ConnectionReferences = @($references.Values | ForEach-Object {
                    [pscustomobject]@{
                        Name = Get-RowText -Row $_ -Name 'connectionreferencelogicalname'; DisplayName = Get-RowText -Row $_ -Name 'connectionreferencedisplayname'
                        Connector = Get-SafeText -Text (([string]$_['connectorid']) -split '/')[-1] -MaxLength 100; Connected = $_['connectionid'] ? 'yes' : 'no'
                    }
                } | Sort-Object Name)
        } catch {
            $result.ConnectionReferences = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 300)"
            $gaps.Add('connection references')
        }
        $typeLabel = { param($Component) $references.ContainsKey($Component.Id) ? 'Connection Reference' : (Get-TypeLabel -Type $Component.Type -Label $Component.Label) }
        $result.Types = @($content.Components | Group-Object { & $typeLabel $_ } | ForEach-Object {
                [pscustomobject]@{ Type = $_.Name; Number = @($_.Group | ForEach-Object Type | Sort-Object -Unique) -join ', '; Count = $_.Count }
            } | Sort-Object @{ Expression = 'Count'; Descending = $true }, Type)

        $wanted = @($content.Components | Where-Object { -not $references.ContainsKey($_.Id) -and (-not $onlyType -or $_.Type -eq $onlyType) })
        $named = Get-ComponentName -Session $session -Components $wanted
        foreach ($problem in $named.Failed) { $gaps.Add("names of $problem") }
        $components = foreach ($component in @($content.Components | Where-Object { -not $onlyType -or $_.Type -eq $onlyType })) {
            $reference = $references[$component.Id]
            $known = $named.Names["$($component.Type):$($component.Id)"]
            [pscustomobject]@{
                Type = & $typeLabel $component
                Name = $reference ? (Get-RowText -Row $reference -Name 'connectionreferencelogicalname') : ($known ? $known.Name : 'name not read')
                Detail = $known ? $known.Detail : ''; Id = $component.Id
            }
        }
        # Components with a name come first, so that a caller that shows only the first rows shows these.
        $result.Components = @($components | Sort-Object @{ Expression = { $_.Name -eq 'name not read' } }, Type, Name, Id)
        $unnamed = @($components | Where-Object Name -EQ 'name not read')
        if ($unnamed.Count -gt 0) {
            $byType = @($unnamed | Group-Object Type | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
            $result.NamesNotRead = "$($unnamed.Count) component$(if ($unnamed.Count -ne 1) { 's' }) without a name ($byType). $($script:NoNameNote) " +
            "Up to $($script:MaxNamed) components are named in one read: choose one type to see more."
        }

        try {
            $definitions = Read-D365Table -Session $session -Entity 'environmentvariabledefinitions' -Top 1000 -Select 'environmentvariabledefinitionid', 'schemaname', 'displayname', 'type'
            # Only "is there a value": a value can be a key, so it is never requested.
            $withDefault = Read-D365Table -Session $session -Entity 'environmentvariabledefinitions' -Top 1000 -Select 'environmentvariabledefinitionid' -Where 'defaultvalue ne null'
            $withValue = Read-D365Table -Session $session -Entity 'environmentvariablevalues' -Top 1000 -Select '_environmentvariabledefinitionid_value' -Where 'value ne null'
            if ($definitions.HasMore -or $withDefault.HasMore -or $withValue.HasMore) {
                throw (New-D365Error -Status 'failed' -Message 'The environment has more than 1000 environment variables, so the list would be a part.')
            }
            $defaults = @($withDefault.Rows | ForEach-Object { [string]$_['environmentvariabledefinitionid'] })
            $values = @($withValue.Rows | ForEach-Object { [string]$_['_environmentvariabledefinitionid_value'] })
            $result.EnvironmentVariables = @($definitions.Rows | Where-Object { $ids.Contains([string]$_['environmentvariabledefinitionid']) } | ForEach-Object {
                    $hasDefault = $defaults -contains [string]$_['environmentvariabledefinitionid']
                    $hasValue = $values -contains [string]$_['environmentvariabledefinitionid']
                    [pscustomobject]@{
                        Variable = Get-RowText -Row $_ -Name 'schemaname'; DisplayName = Get-RowText -Row $_ -Name 'displayname'; Type = Get-RowText -Row $_ -Name 'type' -MaxLength 40
                        HasDefault = $hasDefault ? 'yes' : 'no'; HasValue = $hasValue ? 'yes' : 'no'
                        Finding = $hasValue ? '' : ($hasDefault ? 'no value here: the default value is used' : 'no value and no default value')
                    }
                } | Sort-Object Variable)
        } catch {
            $result.EnvironmentVariables = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 300)"
            $gaps.Add('environment variables')
        }
        if ($gaps.Count -gt 0) {
            $result.Status = 'incomplete'
            $result.Note = "Not read: $($gaps -join ', ')."
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        foreach ($part in $partNames) { $result[$part] = 'not read' }
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-DependencyRow {
    # The rows of one dependency function, with the columns that the answer needs. Another form is an error.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Read, [Parameter(Mandatory)][string]$Solution)
    $list = Get-ValueList -Answer (Invoke-D365DesignRead -Session $Session -Read $Read -Solution $Solution) -What "The answer of $Read"
    $rows = foreach ($item in $list) {
        $side = { param([string]$Name)
            $type = 0
            $id = [string]$item["${Name}componentobjectid"]
            if (-not [int]::TryParse([string]$item["${Name}componenttype"], [ref]$type) -or $id -notmatch $script:GuidPattern) {
                throw (New-D365Error -Status 'failed' -Message "The answer of $Read came back in an unexpected form. Nothing of it is shown.")
            }
            [pscustomobject]@{ Type = $type; Label = [string]$item["${Name}componenttype$($script:LabelSuffix)"]; Id = $id.ToLowerInvariant() }
        }
        [pscustomobject]@{
            Required = & $side 'required'; Dependent = & $side 'dependent'; Kind = Get-RowText -Row $item -Name 'dependencytype' -MaxLength 40
            DependentSolution = [string]$item['dependentcomponentbasesolutionid']
        }
    }
    return , @($rows)
}

function Get-D365SolutionBlocker {
    <#
    .SYNOPSIS
        What can block an import or a removal of one solution, as this environment sees it. Read-only.
    .DESCRIPTION
        Query keys: Solution (unique name).
        MissingDependencies: components that the solution needs and doesn't contain (RetrieveMissingDependencies).
        UninstallBlockers: components outside the solution that need it (RetrieveDependenciesForUninstall).
        Shared: components that another solution also holds, and components with an unmanaged layer: they are also
        in the system solution Active, which holds all unmanaged changes of the environment.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-SolutionResult -Environment $Environment
    $partNames = 'MissingDependencies', 'UninstallBlockers', 'Shared'
    $result.Solution = $null
    foreach ($part in $partNames) { $result[$part] = 'not read' }
    $result.SharedChecked = 'not read'
    $session = $null
    try {
        $solution = [string]$Query['Solution']
        Assert-SolutionName -Solution $solution
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-SolutionSession -Result $result -Session $session
        $content = Get-SolutionContent -Session $session -Solution $solution
        $result.Solution = ConvertTo-SolutionRow -Row $content.Row

        # First the facts of each part, then the names of all the components that the parts mention, in few requests.
        $raw = @{}
        $problems = @{}
        $reads = [ordered]@{
            MissingDependencies = { $rows = Get-DependencyRow -Session $session -Read MissingDependencies -Solution $solution; , @($rows) }
            UninstallBlockers = { $rows = Get-DependencyRow -Session $session -Read DependenciesForUninstall -Solution $solution; , @($rows) }
            Shared = {
                $order = { $index = [array]::IndexOf($script:TypeOrder, $_.Type); $index -ge 0 ? $index : 99 }
                $checked = @($content.Components | Sort-Object $order, Id | Select-Object -First $script:MaxShared)
                $result.SharedChecked = "$($checked.Count) of $($content.Components.Count) components$(if ($content.Cut) { ' that were read' })"
                $members = Read-RowById -Session $session -Entity 'solutioncomponents' -IdColumn 'objectid' -Select 'objectid', '_solutionid_value' -Ids @($checked | ForEach-Object Id)
                , @(foreach ($component in $checked) {
                        $others = @($members | Where-Object { [string]$_['objectid'] -eq $component.Id } | ForEach-Object { ([string]$_['_solutionid_value']).ToLowerInvariant() } |
                                Where-Object { $_ -and $_ -ne $content.Id.ToLowerInvariant() } | Select-Object -Unique)
                        if ($others.Count -gt 0) { [pscustomobject]@{ Component = $component; Solutions = $others } }
                    })
            }
        }
        foreach ($part in $partNames) {
            try { $raw[$part] = & $reads[$part] }
            catch { $problems[$part] = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 300)" }
        }
        # Only the solutions that are named here, by their ID: with the hidden ones, an environment can have more
        # solutions than one read takes.
        $solutions = @{}
        $wanted = @(
            if ($raw.ContainsKey('UninstallBlockers')) { $raw['UninstallBlockers'] | ForEach-Object { $_.DependentSolution.ToLowerInvariant() } }
            if ($raw.ContainsKey('Shared')) { $raw['Shared'] | ForEach-Object { $_.Solutions } }
        ) | Where-Object { $_ -match $script:GuidPattern } | Select-Object -Unique
        $wanted = @($wanted)
        try {
            $list = Read-RowById -Session $session -Entity 'solutions' -IdColumn 'solutionid' -Select 'solutionid', 'uniquename', 'friendlyname' -Ids $wanted
            foreach ($row in $list) { $solutions[([string]$row['solutionid']).ToLowerInvariant()] = $row }
        } catch { $solutions = @{} }
        $unknown = @($wanted | Where-Object { -not $solutions.ContainsKey($_) })
        $solutionText = { param([string]$Id)
            $row = $solutions[$Id.ToLowerInvariant()]
            $row ? "$(Get-RowText -Row $row -Name 'friendlyname') ($(Get-RowText -Row $row -Name 'uniquename'))" : "solution $($Id.ToLowerInvariant()) (name not read)"
        }
        $isActive = { param([string]$Id) $solutions.ContainsKey($Id) -and [string]$solutions[$Id]['uniquename'] -ceq 'Active' }
        $mentioned = @(
            foreach ($part in 'MissingDependencies', 'UninstallBlockers') { if ($raw.ContainsKey($part)) { $raw[$part] | ForEach-Object { $_.Required; $_.Dependent } } }
            if ($raw.ContainsKey('Shared')) { $raw['Shared'] | ForEach-Object { $_.Component } }
        )
        $named = Get-ComponentName -Session $session -Components $mentioned
        $text = { param($Component) Format-Component -Type $Component.Type -Label $Component.Label -Id $Component.Id -Names $named.Names }
        foreach ($part in $partNames) {
            if ($problems.ContainsKey($part)) { $result[$part] = $problems[$part]; continue }
            $result[$part] = switch ($part) {
                'MissingDependencies' { , @($raw[$part] | ForEach-Object { [pscustomobject]@{ Needs = & $text $_.Required; NeededBy = & $text $_.Dependent; Kind = $_.Kind } }) }
                'UninstallBlockers' {
                    , @($raw[$part] | ForEach-Object {
                            [pscustomobject]@{
                                Dependent = & $text $_.Dependent; DependentSolution = $_.DependentSolution -match $script:GuidPattern ? (& $solutionText $_.DependentSolution) : ''
                                Requires = & $text $_.Required; Kind = $_.Kind
                            }
                        })
                }
                'Shared' {
                    , @($raw[$part] | ForEach-Object {
                            [pscustomobject]@{
                                Component = & $text $_.Component
                                OtherSolutions = @($_.Solutions | Where-Object { -not (& $isActive $_) } | ForEach-Object { & $solutionText $_ }) -join '; '
                                # A solution that wasn't read can be Active.
                                UnmanagedLayer = @($_.Solutions | Where-Object { & $isActive $_ }).Count -gt 0 ? 'yes' : (@($_.Solutions | Where-Object { $_ -in $unknown }).Count -eq 0 ? 'not listed' : 'not read')
                            }
                        } | Sort-Object Component)
                }
            }
        }
        $notes = @(
            'These are facts of this environment only. A missing dependency blocks an import only if the target environment does not have the component either: ' +
            'check it there. UnmanagedLayer: the component is also in the system solution Active, so an unmanaged change in this environment can hide what an update brings. Not listed there is no proof: "See solution layers" of the component in Power Apps shows its layers.'
            if ($result.Solution.Managed -eq 'no') { 'This solution is unmanaged: deleting it removes only the solution, and its components stay.' }
            if ($content.Cut -or $content.Components.Count -gt $script:MaxShared) { "Shared covers only $($result.SharedChecked)." }
            if ($named.Failed.Count -gt 0) { "Names not read for: $($named.Failed -join ', ')." }
            if ($unknown.Count -gt 0) { "$($unknown.Count) other solution$(if ($unknown.Count -ne 1) { 's' }) could not be read: shown with the ID, and the unmanaged layer of their components is not known." }
        )
        $result.Note = $notes -join ' '
        if ($problems.Count -gt 0 -or $content.Cut -or $unknown.Count -gt 0) { $result.Status = 'incomplete' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        foreach ($part in $partNames) { $result[$part] = 'not read' }
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-CompareItem {
    # Components of one side with a type key and a name for the comparison. Name is '' if it wasn't read.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [AllowEmptyCollection()][object[]]$Components = @())
    $names = (Get-ComponentName -Session $Session -Components $Components).Names
    # Of the types with a local number, only connection references have a documented table of names.
    $local = @($Components | Where-Object { $_.Type -ge $script:FirstLocalType } | ForEach-Object Id)
    $references = @{}
    try {
        $rows = Read-RowById -Session $Session -Entity 'connectionreferences' -IdColumn 'connectionreferenceid' -Select 'connectionreferenceid', 'connectionreferencelogicalname' -Ids $local
        foreach ($row in $rows) { $references[([string]$row['connectionreferenceid']).ToLowerInvariant()] = Get-RowText -Row $row -Name 'connectionreferencelogicalname' }
    } catch { $references = @{} }   # then they have no name, and are counted as not compared
    $items = foreach ($component in $Components) {
        $isLocal = $component.Type -ge $script:FirstLocalType
        $known = $names["$($component.Type):$($component.Id)"]
        $name = $isLocal ? [string]$references[$component.Id] : ($known -and -not $known.Name.StartsWith('(no name)') ? $known.Name : '')
        [pscustomobject]@{
            Key = $isLocal ? 'local' : [string]$component.Type; Name = $name; Id = $component.Id; Stable = $isLocal -or $component.Type -in $script:StableNames
            Type = $isLocal -and $name ? 'Connection Reference' : (Get-TypeLabel -Type $component.Type -Label $component.Label)
        }
    }
    return , @($items)
}

function Compare-D365Solution {
    <#
    .SYNOPSIS
        Compares one solution in two environments of the project: version, managed or not, and components. Read-only.
    .DESCRIPTION
        Query keys: Solution (unique name), CompareWith (the other environment).
        A component with the same ID on both sides is the same one. The others are compared by type and name, because
        generated tables have another ID in each environment, and types from 10000 up another number. A component whose
        name can't be read or isn't sure is counted in NotCompared, and never listed as missing. If one of the two
        lists was cut, nothing is listed as missing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-SolutionResult -Environment $Environment
    $result.CompareWith = [string]$Query['CompareWith']; $result.Sides = @(); $result.SameVersion = 'not compared'
    $result.OnlyInFirst = 'not compared'; $result.OnlyInSecond = 'not compared'; $result.NotCompared = 'not compared'
    $sessions = [System.Collections.Generic.List[object]]::new()
    $sides = [System.Collections.Generic.List[object]]::new()
    try {
        $solution = [string]$Query['Solution']
        Assert-SolutionName -Solution $solution
        if (-not $result.CompareWith -or $result.CompareWith -eq $Environment) {
            throw (New-D365Error -Status 'config-error' -Message 'Give another environment of the project to compare with. Nothing was sent.')
        }
        $contents = foreach ($name in $Environment, $result.CompareWith) {
            $session = New-D365DataSession -Config $Config -Environment $name -System Dataverse
            $sessions.Add($session)
            if ($sessions.Count -eq 1) { Set-SolutionSession -Result $result -Session $session }
            try { $content = Get-SolutionContent -Session $session -Solution $solution }
            catch {
                if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found' -or $sessions.Count -eq 1) { throw }
                throw (New-D365Error -Status 'not-found' -Message "The solution $solution is in $Environment, but not in $($session.Environment), or this account can't see it there.")
            }
            $row = ConvertTo-SolutionRow -Row $content.Row
            $sides.Add([pscustomobject]@{
                    Environment = $session.Environment; Type = $session.Type; Host = $session.Host; ReadAs = "$($session.AccountAlias) ($($session.Account))"
                    Version = $row.Version; Managed = $row.Managed; Installed = $row.Installed; Modified = $row.Modified; Components = $content.Components.Count
                })
            $content
        }
        $contents = @($contents)
        $result.SameVersion = $sides[0].Version -eq $sides[1].Version ? 'yes' : 'no'
        if ($contents[0].Cut -or $contents[1].Cut) {
            $result.Status = 'incomplete'
            $result.Note = "The solution has more than $(Get-MaxComponent) components in one of the environments, so the components were not compared."
        } else {
            # The same ID is the same component. A type from 10000 up can have another number on the other side.
            $key = { param($Item) "$($Item.Type -ge $script:FirstLocalType ? 'local' : $Item.Type):$($Item.Id)" }
            $items = foreach ($index in 0, 1) {
                $other = [System.Collections.Generic.HashSet[string]]::new([string[]]@($contents[1 - $index].Components | ForEach-Object { & $key $_ }))
                $rest = @($contents[$index].Components | Where-Object { -not $other.Contains((& $key $_)) })
                $list = Get-CompareItem -Session $sessions[$index] -Components $rest
                , @($list)
            }
            $counts = [System.Collections.Generic.List[string]]::new()
            $isPart = $false
            $lists = foreach ($index in 0, 1) {
                $others = @($items[1 - $index])
                $unsure = [System.Collections.Generic.List[object]]::new()
                $only = @(foreach ($item in $items[$index]) {
                        $sameType = @($others | Where-Object Key -EQ $item.Key)
                        $sameName = $item.Name -and @($sameType | Where-Object Name -EQ $item.Name).Count -gt 0
                        if ($sameName -and $item.Stable) { continue }
                        # A component of the same type without a name on the other side can be this one.
                        if (-not $item.Name -or $sameName -or @($sameType | Where-Object { -not $_.Name }).Count -gt 0) { $unsure.Add($item); continue }
                        [pscustomobject]@{ Type = $item.Type; Name = $item.Name; Id = $item.Id }
                    })
                $types = @($unsure | Group-Object Type | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
                $counts.Add("$($sides[$index].Environment): $($unsure.Count)$(if ($types) { " ($types)" })")
                if ($unsure.Count -gt 0) { $isPart = $true }
                if ($only.Count -gt $script:MaxListed) { $result.Note += "Only $($script:MaxListed) of $($only.Count) components that only $($sides[$index].Environment) has are listed. " }
                , @($only | Sort-Object Type, Name, Id | Select-Object -First $script:MaxListed)
            }
            $result.OnlyInFirst = $lists[0]
            $result.OnlyInSecond = $lists[1]
            $result.NotCompared = $isPart ? ($counts -join '; ') : 'none'
            if ($isPart) {
                $result.Status = 'incomplete'
                $result.Note += 'Some components were not compared (NotCompared): their ID is only on one side, and no name shows whether the other side has the same one. '
            }
            $result.Note += 'Components are compared by ID, and by type and name. The same component does not prove the same content: a form or a flow can differ inside.'
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.OnlyInFirst = 'not compared'
        $result.OnlyInSecond = 'not compared'
        $result.NotCompared = 'not compared'
    } finally {
        foreach ($session in $sessions) { Remove-D365DataSession -Session $session }
        $result.Sides = $sides.ToArray()
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'Compare-D365Solution', 'Get-D365SolutionBlocker', 'Get-D365SolutionDetail', 'Get-D365SolutionList'
