#Requires -Version 7.4
<#
    DualWriteState - the state of dual-write maps, initial sync errors, backups and their comparison, for the dual-write
    skill. Read-only: it starts, stops and changes nothing.

    Two sources, and every result says which one it used:
    1. Tables, always first: the F&O entity DualWriteProjectConfigurations and the Dataverse table
       msdyn_dualwriteruntimeconfigs have the setup of the maps that run. Two requests cover all maps. They don't have the
       state, the version, the integration keys, the Dataverse filter or the maps that are stopped.
    2. The dual-write workspace, for the rest. MICROSOFT DOESN'T DOCUMENT THIS API. All its requests are in
       D365Skills.psm1 (Invoke-D365DualWriteRead). An answer in another form is "not-available", never a guess.

    The answers of both sources have connection strings, links with keys, names of people and tenant IDs. This module
    takes only the fields that it names, and checks everything that it saves for text that looks like a key.
    Import D365Skills, DataRead, DataverseFlow and DualWrite first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# States of a map (detail.state), from the enum MapStatus in DWLibary/DWEnums.cs of Microsoft's tool. In words of Learn:
# 2 is "Initializing" and 3 is "Resuming".
# https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/enable-entity-map
$script:MapStates = @{ '1' = 'Stopped'; '2' = 'Initial sync running'; '3' = 'Catching up'; '4' = 'Running'; '5' = 'Paused'; '6' = 'Not running' }
# Codes in the list of requests, seen in real answers with their error texts. Another code is shown as a code.
$script:RequestActions = @{ '3' = 'Start'; '4' = 'Stop'; '7' = 'Save the map'; '8' = 'Create the map' }
$script:RequestStates = @{ '1' = 'waiting'; '2' = 'completed'; '3' = 'failed' }
# Publishers of Microsoft's own map versions. Any other publisher is a custom version.
$script:MicrosoftPublisher = '(?i)\A(microsoft( ?dynamics( 365)?| corporation)?|dynamics 365|msdyn)\z'

# Never add ServiceBusConnectionString, StorageAccountSASConnectionString, ExternalLookupUrls or PartitionMap, and never
# msdyn_secure: they hold keys. msdyn_unsecure also has alert addresses: only the names and FieldMappings are taken.
$script:FinOpsFields = @('ProjectName', 'InternalEntityName', 'ExternalEntityName', 'Status', 'AsyncMode', 'IsDebugMode', 'QueryFilterExpression', 'FieldMap')
$script:RuntimeFields = @('msdyn_internalentityname', 'msdyn_externalentityname', 'statecode', 'msdyn_unsecure')
# The properties of one field mapping that a backup keeps. A property with another name is reported, not dropped silently.
$script:MappingFields = @('syncDirection', 'sourceField', 'destinationField', 'isSystemGenerated', 'destinationLookupFieldRelatedEntity', 'valueTransforms')
$script:KnownMappingFields = $script:MappingFields + @('$type', '$id', 'sourceFieldType', 'destinationFieldType')
# The other properties of the one leg of a map, as seen in real answers. The service leaves out a filter that isn't set, so
# a missing filter means "no filter". A new name is reported, because it could be a renamed filter.
$script:KnownLegFields = @('$type', '$id', 'id', 'sourceEnvironment', 'sourceSchema', 'sourceEnvironmentType', 'sourceFilter', 'isSourceFilterEditable',
    'destinationEnvironment', 'destinationSchema', 'destinationEnvironmentType', 'reversedSourceFilter', 'fieldMappings', 'entityFileFormat', 'deleteNonMatchingData',
    'sourceSchemaDistinctName', 'destinationSchemaDistinctName', 'owningTeamId', 'owningTeamName')

$script:SecretText = '(?i)([?&;]sig=|SharedAccess(Key|Signature)|AccountKey\s*=|DefaultEndpointsProtocol=|(password|pwd|client_?secret|api_?key)\s*=|eyJ[A-Za-z0-9_-]{15,}\.)'
$script:MapText = '\A[\p{L}\p{N} _().,&/<>-]{1,200}\z'
$script:CatchUpText = 'not read: no address for them is known. In F&O, open the map on the dual-write page and choose the tab Catch-up errors. They are kept for one day only.'
# An empty list of maps isn't "no maps": the real workspace gave one to an account that F&O's own table refused (HTTP 403).
# https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/dual-write-troubleshooting-dual-write-module
$script:NoMapsText = 'That can mean that no map was ever set up for this pair of environments, or that this account can''t see them: Microsoft says ' +
'that a user needs the system administrator role in both F&O and Dataverse. To check: as such a user, open Data management > Dual-write in F&O, ' +
'or give this account both roles and read again.'
$script:ClientDataText = 'The folder has the customer''s setup (tables, fields, filters, companies). Keep it out of shared folders and source control.'
$script:BackupFormat = 1
$script:MaxFailuresInARow = 3
$script:MaxErrorGroups = 25

#region Reading the answers (sends nothing)

function Get-FormNode {
    # A property that must be there. Without it, the answer has another form than this version knows.
    [CmdletBinding()]
    param([AllowNull()][object]$Node, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$What)
    if ($Node -isnot [System.Collections.IDictionary] -or -not $Node.Contains($Name)) { throw (New-DualWriteFormError -What $What) }
    $value = $Node[$Name]
    if ($value -is [array]) { return , $value }
    return $value
}

function Get-FormList {
    # A list that must be there. $null and an empty list are real answers; a text or an object isn't a list.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][object]$Node, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$What)
    $value = Get-FormNode -Node $Node -Name $Name -What $What
    if ($null -eq $value) { return , @() }
    if ($value -isnot [array]) { throw (New-DualWriteFormError -What $What) }
    return , @($value | Where-Object { $null -ne $_ })
}

function Get-DateLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $date = ConvertTo-UtcDate -Value $Value
    # The service sends 0001-01-01 for "not yet".
    if ($null -eq $date -or $date.Year -lt 2000) { return '' }
    return $date.ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) + ' UTC'
}

function Get-VersionLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Version)
    if ($Version -isnot [System.Collections.IDictionary]) { return '' }
    return (@(foreach ($part in 'major', 'minor', 'build', 'revision') { [string](Get-PropertyValue $Version $part '0') }) -join '.')
}

function ConvertFrom-DualWriteMapList {
    <#
    .SYNOPSIS
        The maps in the workspace's list, with their state, version and last requests. Links to error files are left out.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyCollection()][AllowNull()][object[]]$Answer = @())
    $what = 'the list of maps'
    $maps = foreach ($item in $Answer) {
        $left = Get-FormNode -Node $item -Name 'leftEntity' -What $what
        $right = Get-FormNode -Node $item -Name 'rightEntity' -What $what
        $detail = Get-FormNode -Node $item -Name 'detail' -What $what
        $name = [string](Get-FormNode -Node $detail -Name 'tName' -What $what)
        $finOps = [string](Get-FormNode -Node $left -Name 'name' -What $what)
        $dataverse = [string](Get-FormNode -Node $right -Name 'name' -What $what)
        $code = [string](Get-FormNode -Node $detail -Name 'state' -What $what)
        # The left side is F&O. If that ever changes, every direction and filter would be wrong.
        if (-not $name -or -not $finOps -or -not $dataverse -or [string](Get-PropertyValue $left 'targetType' '') -ne 'AX') {
            throw (New-DualWriteFormError -What $what)
        }
        $template = Get-PropertyValue $detail 'template'
        $publisher = Get-SafeText -Text ([string](Get-PropertyValue $template 'author' '')) -MaxLength 80
        $offered = @(foreach ($other in @(Get-PropertyValue $detail 'templates' @())) {
                "$(Get-VersionLabel -Version (Get-PropertyValue $other 'version')) $(Get-SafeText -Text ([string](Get-PropertyValue $other 'author' '')) -MaxLength 80)"
            }) | Sort-Object -Unique
        $requests = @(foreach ($request in @(Get-PropertyValue $detail 'lastRequests' @())) {
                $action = [string](Get-PropertyValue $request 'action' '')
                $state = [string](Get-PropertyValue $request 'state' '')
                [pscustomobject]@{
                    Action = $script:RequestActions.ContainsKey($action) ? $script:RequestActions[$action] : "Action code $(Get-SafeText -Text $action -MaxLength 10)"
                    State = $script:RequestStates.ContainsKey($state) ? $script:RequestStates[$state] : "state code $(Get-SafeText -Text $state -MaxLength 10)"
                    Date = ConvertTo-UtcDate -Value (Get-PropertyValue $request 'createdOn')
                    Message = Get-MaskedText -Value ([string](Get-PropertyValue $request 'errorMessage' '')) -MaxLength 600
                }
            }) | Sort-Object -Property @{ Expression = { $_.Date ?? [DateTimeOffset]::MinValue } } -Descending
        # A map whose project was deleted has an ID, but nothing to read behind it.
        $isDeleted = (Get-PropertyValue $detail 'isProjectDeleted' $false) -eq $true
        $stateName = $script:MapStates.ContainsKey($code) ? $script:MapStates[$code] : "code $(Get-SafeText -Text $code -MaxLength 10) (not known)"
        [pscustomobject]@{
            Name = Get-SafeText -Text $name -MaxLength 200
            FinanceOperations = Get-SafeText -Text $finOps -MaxLength 150
            Dataverse = Get-SafeText -Text $dataverse -MaxLength 150
            StateCode = $code
            State = $isDeleted ? "$stateName (its project was deleted)" : $stateName
            Publisher = $publisher
            Version = Get-VersionLabel -Version (Get-PropertyValue $template 'version')
            IsCustom = [bool]$publisher -and $publisher -notmatch $script:MicrosoftPublisher
            Offered = @($offered)
            MapId = $isDeleted ? '' : [string](Get-PropertyValue $detail 'pid' '')
            Requests = @($requests)
        }
    }
    return , @($maps)
}

function ConvertFrom-DualWriteConnectionSet {
    <#
    .SYNOPSIS
        The connected companies and the integration keys of the tables. Users, owners and addresses are left out.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Answer)
    $what = 'the companies and keys'
    $detail = Get-FormNode -Node $Answer -Name 'dualWriteDetail' -What $what
    $mappings = Get-FormList -Node (Get-FormNode -Node $detail -Name 'legalEntityMappings' -What $what) -Name 'mappings' -What $what
    $companies = foreach ($mapping in $mappings) {
        $finOps = [string](Get-FormNode -Node (Get-FormNode -Node $mapping -Name 'left' -What $what) -Name 'name' -What $what)
        $dataverse = [string](Get-FormNode -Node (Get-FormNode -Node $mapping -Name 'right' -What $what) -Name 'name' -What $what)
        Get-SafeText -Text ($finOps -eq $dataverse ? $finOps : "$finOps (F&O) = $dataverse (Dataverse)") -MaxLength 80
    }
    $keys = @{ AX = @{}; CRM = @{} }
    $environments = Get-FormNode -Node $Answer -Name 'environments' -What $what
    if ($environments -isnot [System.Collections.IDictionary]) { throw (New-DualWriteFormError -What $what) }
    foreach ($environment in $environments.get_Values()) {
        $side = [string](Get-FormNode -Node $environment -Name 'targetType' -What $what) -eq 'AX' ? 'AX' : 'CRM'
        foreach ($schema in (Get-FormList -Node $environment -Name 'schemas' -What $what)) {
            $key = @(@(Get-PropertyValue $schema 'keys' @()) | Where-Object { (Get-PropertyValue $_ 'isIntegrationKey' $false) -eq $true }) | Select-Object -First 1
            $fields = @(@(Get-PropertyValue $key 'fields' @()) | ForEach-Object { Get-SafeText -Text ([string]$_) -MaxLength 200 })
            $keys[$side][[string](Get-PropertyValue $schema 'name' '')] = $fields -join ', '
        }
    }
    return [pscustomobject]@{ Companies = @($companies | Sort-Object -Unique); FinOpsKeys = $keys.AX; DataverseKeys = $keys.CRM }
}

function ConvertTo-MappingCopy {
    # The field mappings of one map with the names of the service, so that a person can compare or put them back.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyCollection()][object[]]$Items = @(), [Parameter(Mandatory)][string]$What, [System.Collections.Generic.SortedSet[string]]$Unknown)
    $copies = foreach ($item in $Items) {
        # A default value has a field on one side only.
        if ($item -isnot [System.Collections.IDictionary] -or -not ($item.Contains('sourceField') -or $item.Contains('destinationField'))) {
            throw (New-DualWriteFormError -What $What)
        }
        $copy = [ordered]@{}
        foreach ($name in $script:MappingFields) { if ($item.Contains($name)) { $copy[$name] = $item[$name] } }
        if ($null -ne $Unknown) {
            foreach ($name in $item.get_Keys()) { if ($name -notin $script:KnownMappingFields) { $null = $Unknown.Add((Get-SafeText -Text $name -MaxLength 60)) } }
        }
        $copy
    }
    return , @($copies)
}

function Get-DualWriteLeg {
    # The one part of the field mappings answer that has the filters and fields, checked against the map in the list.
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param([Parameter(Mandatory)][object]$Answer, [Parameter(Mandatory)][pscustomobject]$Map)
    $what = "the field mappings of $($Map.Name)"
    $tasks = Get-FormList -Node $Answer -Name 'entityMappingTasks' -What $what
    if ($tasks.Count -ne 1) { throw (New-DualWriteFormError -What $what) }
    $legs = Get-FormList -Node $tasks[0] -Name 'legs' -What $what
    if ($legs.Count -ne 1) { throw (New-DualWriteFormError -What $what) }
    $isSameMap = [string](Get-FormNode -Node $legs[0] -Name 'sourceSchema' -What $what) -eq $Map.FinanceOperations -and
    [string](Get-FormNode -Node $legs[0] -Name 'destinationSchema' -What $what) -eq $Map.Dataverse
    if (-not $isSameMap) { throw (New-DualWriteFormError -What "$what are for other tables") }
    return $legs[0]
}

function ConvertFrom-DualWriteInitialSync {
    <#
    .SYNOPSIS
        The newest initial sync of one map: the row counts per company and direction, and the errors, grouped by their text.
    .DESCRIPTION
        One run has one answer per company, with the same request ID. The service lists only some of the failed rows, and a
        row can have several errors, so the count of rows and the number of listed errors differ. Both are shown.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Answer)
    $what = 'the initial sync of the map'
    $responses = Get-FormList -Node $Answer -Name 'projectExecutionResponses' -What $what
    $runs = @($responses | Group-Object -Property {
            $id = [string](Get-PropertyValue $_ 'initialSyncRequestId' '')
            $id ? $id : "alone $(Get-PropertyValue $_ 'responseId' '')"
        } | ForEach-Object {
            $dates = @($_.Group | ForEach-Object { ConvertTo-UtcDate -Value (Get-PropertyValue $_ 'submittedOn') } | Where-Object { $_ })
            [pscustomobject]@{ Date = $dates.Count ? ($dates | Sort-Object -Descending | Select-Object -First 1) : [DateTimeOffset]::MinValue; Items = @($_.Group) }
        } | Sort-Object -Property Date -Descending)
    $result = [ordered]@{ Runs = $runs.Count; Submitted = ''; RunStatus = 'no initial sync is recorded'; Rows = @(); Errors = @(); FailedRows = 0; ListedErrors = 0; ErrorGroups = 0 }
    if ($runs.Count -eq 0) { return [pscustomobject]$result }

    $number = { param($Leg, [string]$Name) $value = Get-PropertyValue $Leg $Name; $null -eq $value ? 'not given' : [string]$value }
    $listed = [System.Collections.Generic.List[object]]::new()
    $statuses = [System.Collections.Generic.List[string]]::new()
    $result.Submitted = Get-DateLabel -Value $runs[0].Date
    $rows = foreach ($response in $runs[0].Items) {
        $company = Get-SafeText -Text ([string](Get-PropertyValue $response 'legalEntityName' '')) -MaxLength 40
        $status = Get-SafeText -Text ([string](Get-FormNode -Node $response -Name 'executionStatus' -What $what)) -MaxLength 40
        $statuses.Add($status)
        $tasks = Get-FormList -Node $response -Name 'taskExecutionStatuses' -What $what
        $legs = @(foreach ($task in $tasks) { foreach ($leg in (Get-FormList -Node $task -Name 'legs' -What $what)) { $leg } })
        if ($legs.Count -eq 0) {
            $taskText = @($tasks | ForEach-Object { [string](Get-PropertyValue $_ 'status' '') } | Where-Object { $_ }) -join ', '
            [pscustomobject]@{
                Company = $company; Direction = 'none started yet'; Status = $status; Read = 'not given'; ReadErrors = 'not given'; Inserted = 'not given'
                Updated = 'not given'; Failed = 'not given'; Started = ''; Finished = ''; Details = "The run is waiting. $(Get-SafeText -Text $taskText -MaxLength 200)".Trim()
            }
            continue
        }
        foreach ($leg in $legs) {
            # "From Dynamics 365 for Finance and Operations <entity> to Dynamics 365 for Sales <table> - <company>"
            $label = [string](Get-PropertyValue $leg 'displayName' '')
            $direction = if ($label -like 'From Dynamics 365 for Finance*') { 'F&O to Dataverse' }
            elseif ($label -like 'From Dynamics 365 for Sales*') { 'Dataverse to F&O' }
            else { Get-SafeText -Text $label -MaxLength 200 }
            $details = @(foreach ($name in 'details', 'exportDetails', 'importDetails') {
                    $text = [string](Get-PropertyValue $leg $name '')
                    if ($text) { Get-MaskedText -Value $text -MaxLength 400 }
                })
            foreach ($list in 'exportErrors', 'importErrors') {
                foreach ($failure in @(Get-PropertyValue $leg $list @())) {
                    if ($failure -isnot [System.Collections.IDictionary]) { throw (New-DualWriteFormError -What $what) }
                    $listed.Add([pscustomobject]@{
                            Company = $company; Direction = $direction
                            Record = Get-SafeText -Text ([string](Get-PropertyValue $failure 'recordId' '')) -MaxLength 80
                            Message = Get-MaskedText -Value ([string](Get-PropertyValue $failure 'errorMessage' '')) -MaxLength 600
                        })
                }
            }
            foreach ($name in 'exportRecordErrorCount', 'importRecordsErrorCount') { $result.FailedRows += [long](Get-PropertyValue $leg $name 0) }
            [pscustomobject]@{
                Company = $company; Direction = $direction
                Status = Get-SafeText -Text ([string](Get-PropertyValue $leg 'status' '')) -MaxLength 40
                Read = & $number $leg 'exportRecordCount'; ReadErrors = & $number $leg 'exportRecordErrorCount'
                Inserted = & $number $leg 'importRecordsInsertedCount'; Updated = & $number $leg 'importRecordsUpdatedCount'
                Failed = & $number $leg 'importRecordsErrorCount'
                Started = Get-DateLabel -Value (Get-PropertyValue $leg 'exportStarted'); Finished = Get-DateLabel -Value (Get-PropertyValue $leg 'importFinished')
                Details = $details -join ' '
            }
        }
    }
    $result.RunStatus = @($statuses | Sort-Object -Unique) -join ', '
    $result.Rows = @($rows)
    $result.ListedErrors = $listed.Count
    # The same reason with another value in quotes, or another number or code, is one group.
    $groups = @($listed | Group-Object -Property { "$($_.Direction)|$(($_.Message -replace "'[^']*'", "'...'") -replace '\S*\d\S*', '#')" } | Sort-Object -Property Count -Descending)
    $result.ErrorGroups = $groups.Count
    $result.Errors = @($groups | Select-Object -First $script:MaxErrorGroups | ForEach-Object {
                [pscustomobject]@{
                    Listed = $_.Count; Direction = $_.Group[0].Direction
                    Companies = @($_.Group | ForEach-Object Company | Sort-Object -Unique) -join ', '
                    Error = $_.Group[0].Message
                    Records = @($_.Group | ForEach-Object Record | Where-Object { $_ } | Select-Object -Unique -First 5) -join ', '
                }
            })
    return [pscustomobject]$result
}

function Select-DualWriteMap {
    # The one map that -Table names: the map's name, both table names, or a part that fits only one map.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Maps = @(), [Parameter(Mandatory)][string]$Table)
    $found = @($Maps | Where-Object { $_.Name -eq $Table })
    if ($found.Count -eq 0) { $found = @($Maps | Where-Object { "$($_.FinanceOperations) <-> $($_.Dataverse)" -eq $Table }) }
    if ($found.Count -eq 0) { $found = @(Find-DualWriteMap -Maps $Maps -Table $Table) }
    # Most maps in the list were never started. If a text fits one map that was, that's the one.
    $started = @($found | Where-Object { $_.MapId })
    if ($found.Count -gt 1 -and $started.Count -eq 1) { $found = $started }
    if ($found.Count -eq 1) { return $found[0] }
    if (@($Maps).Count -eq 0) { throw (New-D365Error -Status 'not-found' -Message "The workspace listed no maps, so '$Table' wasn't looked for. $script:NoMapsText") }
    if ($found.Count -eq 0) { throw (New-D365Error -Status 'not-found' -Message "No map in the dual-write workspace fits '$Table'.") }
    # Two maps can have the same name. Then only their tables tell them apart.
    $repeated = @($found | Group-Object -Property Name | Where-Object Count -GT 1 | ForEach-Object Name)
    $names = @($found | Select-Object -First 15 | ForEach-Object { "$($_.Name)$($_.Name -in $repeated ? " [$($_.FinanceOperations) <-> $($_.Dataverse)]" : '') ($($_.State))" }) -join '; '
    if ($found.Count -gt 15) { $names += "; and $($found.Count - 15) more" }
    $how = $repeated.Count ? "Give the tables of one of them, as '<F&O entity> <-> <Dataverse table>'." : 'Give the full name of one of them.'
    throw (New-D365Error -Status 'several-found' -Message "Several maps fit '$Table': $names. $how")
}

function Find-DualWriteMap {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyCollection()][object[]]$Maps = @(), [AllowEmptyString()][string]$Table)
    if (-not $Table) { return $Maps }
    return $Maps | Where-Object {
        $map = $_
        @($map.Name, $map.FinanceOperations, $map.Dataverse | Where-Object { $_.Contains($Table, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
    }
}

function Assert-MapText {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Table, [switch]$Required)
    if ($Required -and -not $Table) { throw (New-D365Error -Status 'config-error' -Message 'Give the map with -Table: its name, or a part that fits one map. Nothing was sent.') }
    if ($Table -and $Table -notmatch $script:MapText) {
        throw (New-D365Error -Status 'config-error' -Message 'Give the map as the list shows it, or a part of its name. Quotes and other special characters are not allowed. Nothing was sent.')
    }
}

#endregion

#region State and initial sync

function Read-DualWriteConnection {
    # The companies and keys, or why they weren't read. The state of the maps is still useful without them.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    try { return [pscustomobject]@{ Status = 'ok'; Note = ''; Value = ConvertFrom-DualWriteConnectionSet -Answer (Invoke-D365DualWriteRead -Session $Session -Read ConnectionSet) } }
    catch { return [pscustomobject]@{ Status = Get-D365ErrorStatus -ErrorRecord $_; Note = $_.Exception.Message; Value = $null } }
}

function Get-D365DualWriteState {
    <#
    .SYNOPSIS
        The state, version and last problem of the maps of one environment, and the connected companies. Read-only.
    .DESCRIPTION
        Query keys: Table (a part of a map or table name), All (also the maps that were never started). First reads the
        status in F&O's own table, then the state in the dual-write workspace, an API that Microsoft doesn't document. If the
        workspace can't be read, the status is its failure, and the rows of F&O are shown with the state "not read".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = [ordered]@{
        Environment = $Environment; Type = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Companies = 'not read'; Maps = 'not read'; States = 'not read'; NeverStarted = 'not read'; FinOpsTable = 'not read'; Rows = @()
    }
    $notes = [System.Collections.Generic.List[string]]::new()
    $session = $null
    try {
        $table = [string]$Query['Table']
        Assert-MapText -Table $table
        $finOps = Get-D365DualWriteMap -Config $Config -Environment $Environment
        $result.Type = $finOps.Type
        $result.ReadAs = $finOps.ReadAs
        $finOpsRead = $finOps.Status -eq 'ok'
        $finOpsRows = @($finOpsRead ? $finOps.Rows : @())
        $result.FinOpsTable = $finOpsRead ? "read: $($finOpsRows.Count) maps$($finOps.HasMore ? ', and there are more' : '')" : "not read: $($finOps.Status), $(Get-SafeText -Text $finOps.Note -MaxLength 300)"
        $byPair = @{}
        foreach ($row in $finOpsRows) { $byPair["$($row.FinanceOperations)|$($row.Dataverse)"] = @($byPair["$($row.FinanceOperations)|$($row.Dataverse)"] | Where-Object { $_ }) + $row }
        try {
            $session = New-D365DualWriteSession -Config $Config -Environment $Environment
            $result.Environment = $session.Environment
            $result.Type = $session.Type
            $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
            $maps = ConvertFrom-DualWriteMapList -Answer (Invoke-D365DualWriteRead -Session $session -Read Maps)
            if ($maps.Count -eq 0 -and $finOpsRows.Count) {
                throw (New-D365Error -Status 'incomplete' -Message (
                        "The two sources disagree: the workspace listed no maps, but F&O's own table has $($finOpsRows.Count). So there are maps, and this account " +
                        'can''t see them in the workspace, or Microsoft changed this API. Microsoft says that a user needs the system administrator role in both F&O ' +
                        'and Dataverse. Look at Data management > Dual-write in F&O.'))
            }
        } catch {
            # Only F&O's own table is left. It has no state, so it must never look like one.
            $result.Status = Get-D365ErrorStatus -ErrorRecord $_
            $notes.Add("The state wasn't read: $($_.Exception.Message)")
            if ($finOpsRead) { $notes.Add('The rows show only what F&O''s own table says (FinOpsStatus), not the state of the maps. Stopped maps can be missing.') }
            $result.Rows = @($finOpsRows | Where-Object { -not $table -or "$($_.FinanceOperations)|$($_.Dataverse)".Contains($table, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object {
                    [pscustomobject]@{
                        Map = "$($_.FinanceOperations) <-> $($_.Dataverse)"; State = 'not read'; Version = 'not read'; Publisher = 'not read'; Custom = 'not read'
                        FinOpsStatus = "$($_.Status), deletes: $($_.DeleteStatus)"; LastRequest = 'not read'; Problem = 'not read'
                    }
                })
            $result.Note = $notes -join ' '
            return [pscustomobject]$result
        }
        $connection = Read-DualWriteConnection -Session $session
        if ($connection.Value) { $result.Companies = @($connection.Value.Companies).Count ? (@($connection.Value.Companies) -join ', ') : 'none' }
        else {
            $result.Companies = "not read: $($connection.Status)"
            $result.Status = 'incomplete'
            $notes.Add("The companies weren't read: $($connection.Note)")
        }
        if (-not $finOpsRead) { $result.Status = 'incomplete'; $notes.Add('F&O''s own table wasn''t read: see FinOpsTable.') }
        $result.Maps = $maps.Count
        $result.States = @($maps | Group-Object -Property State | Sort-Object -Property Count -Descending | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
        $neverStarted = @($maps | Where-Object { -not $_.MapId })
        $result.NeverStarted = $neverStarted.Count
        if ($maps.Count -eq 0 -and $finOpsRead) { $notes.Add("The workspace listed no maps, and F&O's own table has none either$($finOps.HasMore ? ' in the part that was read' : '').") }
        elseif ($maps.Count -eq 0) {
            # 0 would look like a fact, and nothing confirms it.
            $result.Maps = 'not known: the workspace listed none, and F&O''s own table wasn''t read'
            $result.States = 'not known'; $result.NeverStarted = 'not known'
            $notes.Add("The workspace listed no maps, and F&O's own table wasn't read, so this doesn't show that there are none. $script:NoMapsText")
        }
        $shown = @(Find-DualWriteMap -Maps $maps -Table $table)
        if (-not $table -and -not $Query['All']) { $shown = @($shown | Where-Object { $_.MapId }) }
        $pairs = @{}
        foreach ($map in $maps | Where-Object { $_.MapId }) { $pairs["$($map.FinanceOperations)|$($map.Dataverse)"] = 1 + [int]$pairs["$($map.FinanceOperations)|$($map.Dataverse)"] }
        $result.Rows = @($shown | Sort-Object -Property @{ Expression = { $_.StateCode -eq '4' } }, Name | ForEach-Object {
                $pair = "$($_.FinanceOperations)|$($_.Dataverse)"
                $rows = @($byPair[$pair] | Where-Object { $_ })
                $finOpsStatus = if (-not $finOpsRead) { 'not read' }
                elseif ($rows.Count -eq 0) { $finOps.HasMore ? 'not read: the list was cut' : 'no row' }
                elseif ($rows.Count -gt 1 -or [int]$pairs[$pair] -gt 1) { 'several maps have these tables' }
                else { "$($rows[0].Status), deletes: $($rows[0].DeleteStatus)" }
                $last = $_.Requests | Select-Object -First 1
                [pscustomobject]@{
                    Map = $_.Name; State = $_.State; Version = $_.Version; Publisher = $_.Publisher; Custom = $_.IsCustom ? 'yes' : 'no'
                    FinOpsStatus = $finOpsStatus
                    LastRequest = $last ? "$($last.Action), $(Get-DateLabel -Value $last.Date): $($last.State)" : 'none'
                    Problem = $last -and $last.State -eq 'failed' ? ($last.Message ? $last.Message : 'The last request failed without a message.') : ''
                }
            })
        if ($finOpsRead -and $maps.Count) {
            # Both sources were read, and they should agree. A difference is a finding for a person, not an error of the read.
            $list = { param([object[]]$Names) "$(@($Names | Select-Object -First 5 | ForEach-Object { Get-SafeText -Text $_ -MaxLength 120 }) -join '; ')$($Names.Count -gt 5 ? "; and $($Names.Count - 5) more" : '')" }
            $noRow = @(if (-not $finOps.HasMore) { $maps | Where-Object { $_.StateCode -eq '4' -and $_.MapId -and -not $byPair.ContainsKey("$($_.FinanceOperations)|$($_.Dataverse)") } | ForEach-Object Name })
            $noMap = @($byPair.get_Keys() | Where-Object { -not $pairs.ContainsKey($_) } | Sort-Object | ForEach-Object { $_.Replace('|', ' <-> ') })
            if ($noRow.Count + $noMap.Count) {
                $notes.Add('The two sources disagree.' +
                    ($noRow.Count ? " The workspace says that $($noRow.Count) maps run, but F&O's own table has no row for them: $(& $list $noRow)." : '') +
                    ($noMap.Count ? " F&O's own table has rows for $($noMap.Count) pairs of tables without a started map in the workspace: $(& $list $noMap)." : '') +
                    ' Check them in F&O, in Data management > Dual-write, as a system administrator of F&O and Dataverse.')
            }
        }
        $notes.Add('The state comes from the dual-write workspace, an API that Microsoft doesn''t document.')
        if (-not $table -and -not $Query['All'] -and $neverStarted.Count) { $notes.Add("$($neverStarted.Count) maps that were never started aren't listed.") }
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DualWriteSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-D365DualWriteInitialSync {
    <#
    .SYNOPSIS
        The newest initial sync of one map: row counts per company and direction, and the error texts. Read-only.
    .DESCRIPTION
        Query keys: Table (the map). Uses the dual-write workspace, an API that Microsoft doesn't document. Catch-up errors
        aren't read: no address for them is known.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = [ordered]@{
        Environment = $Environment; Type = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Map = ''; State = 'not read'; LastProblem = 'not read'; Submitted = ''; RunStatus = 'not read'; EarlierRuns = 'not read'
        FailedRows = 'not read'; ListedErrors = 'not read'; CatchUpErrors = $script:CatchUpText; Rows = @(); Errors = @()
    }
    $session = $null
    try {
        $table = [string]$Query['Table']
        Assert-MapText -Table $table -Required
        $session = New-D365DualWriteSession -Config $Config -Environment $Environment
        $result.Environment = $session.Environment
        $result.Type = $session.Type
        $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
        $map = Select-DualWriteMap -Maps (ConvertFrom-DualWriteMapList -Answer (Invoke-D365DualWriteRead -Session $session -Read Maps)) -Table $table
        $result.Map = $map.Name
        $result.State = $map.State
        $last = $map.Requests | Select-Object -First 1
        $result.LastProblem = $last -and $last.State -eq 'failed' ? "$($last.Action), $(Get-DateLabel -Value $last.Date): $($last.Message)" : 'none: the last request did not fail'
        $notes = [System.Collections.Generic.List[string]]::new()
        if (-not $map.MapId) {
            $result.RunStatus = 'none: this map was never started'
            $result.EarlierRuns = 0; $result.FailedRows = 0; $result.ListedErrors = 0
        } else {
            $sync = ConvertFrom-DualWriteInitialSync -Answer (Invoke-D365DualWriteRead -Session $session -Read InitialSync -MapId $map.MapId)
            $result.Submitted = $sync.Submitted
            $result.RunStatus = $sync.RunStatus
            $result.EarlierRuns = [Math]::Max($sync.Runs - 1, 0)
            $result.FailedRows = $sync.FailedRows
            $result.ListedErrors = $sync.ListedErrors
            $result.Rows = $sync.Rows
            $result.Errors = $sync.Errors
            if ($sync.FailedRows -gt 0 -or $sync.ListedErrors -gt 0) {
                $notes.Add('FailedRows is the count of the service, and ListedErrors is what it lists. It lists only some failed rows, and one row can have several errors, so these numbers differ.')
            }
            if ($sync.ErrorGroups -gt $sync.Errors.Count) { $notes.Add("The errors have $($sync.ErrorGroups) kinds. Only the $($sync.Errors.Count) most common are shown.") }
            if ($sync.Runs -eq 0) { $notes.Add('The map may have been started without initial sync, or the record is no longer kept.') }
        }
        $notes.Add('This comes from the dual-write workspace, an API that Microsoft doesn''t document.')
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
        $result.Errors = @()
    } finally {
        if ($session) { Remove-D365DualWriteSession -Session $session }
    }
    return [pscustomobject]$result
}

#endregion

#region Field check before a change

function Get-ProductField {
    # Is the field in the product itself, apart from dual-write's own copy of the table? Returns yes, no or "not read: ...".
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][ValidateSet('FinanceOperations', 'Dataverse')][string]$System,
        [Parameter(Mandatory)][string]$Field, [Parameter(Mandatory)][string]$Entity, [string]$LogicalName
    )
    $answer = [ordered]@{ Exists = 'not read'; Checked = '' }
    $session = $null
    try {
        $session = New-D365DataSession -Config $Config -Environment $Environment -System $System
        if ($System -eq 'FinanceOperations') {
            $answer.Checked = "public entity $Entity"
            # OData names differ from dual-write's names only in upper and lower case. One row gives all names; its values are dropped.
            $read = Read-D365Table -Session $session -Entity $Entity -Top 1 -AllCompanies
            $row = @($read.Rows) | Select-Object -First 1
            if ($null -eq $row) { $answer.Exists = "not read: the entity $Entity has no rows, so its field names aren't known" }
            else { $answer.Exists = @($row.get_Keys() | Where-Object { $_ -eq $Field }).Count ? 'yes' : 'no' }
        } else {
            # A lookup is written as <column>.<column of the other table>. Only the first part is a column of this table.
            $column = $Field.Split('.')[0].ToLowerInvariant()
            $answer.Checked = "column $column of table $LogicalName"
            $definition = $LogicalName ? (Invoke-D365MetadataRead -Session $session -Table $LogicalName -Select LogicalName, EntitySetName) : $null
            if ([string](Get-PropertyValue $definition 'EntitySetName' '') -ne $Entity) {
                $answer.Checked = ''
                $answer.Exists = "not read: the logical name of the table $Entity isn't known"
            } else {
                $columns = (Invoke-D365MetadataRead -Session $session -Table $LogicalName -Part Attributes -Select LogicalName)['value']
                if ($columns -isnot [array] -or $columns.Count -eq 0) { throw (New-D365Error -Status 'failed' -Message 'Dataverse returned no list of columns.') }
                $answer.Exists = @($columns | Where-Object { [string](Get-PropertyValue $_ 'LogicalName' '') -eq $column }).Count ? 'yes' : 'no'
            }
        }
    } catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        $answer.Exists = "not read: $status, $(Get-SafeText -Text $_.Exception.Message -MaxLength 250)"
        if ($System -eq 'FinanceOperations' -and $status -eq 'not-found') { $answer.Exists += ' Give the public name of the entity with -PublicEntity (Find-D365Entity.ps1 finds it).' }
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$answer
}

function Test-D365DualWriteField {
    <#
    .SYNOPSIS
        Before a field is added to a map: does dual-write already know it on both sides, or is a refresh needed first? Read-only.
    .DESCRIPTION
        Dual-write keeps its own copy of the tables. A field that is missing there can't be mapped, even if it's in the product.
        Query keys: Table (the map), FoField, DataverseField, PublicEntity (the OData name of the F&O entity, if it isn't the
        entity name without spaces). The copy comes from an API that Microsoft doesn't document; the product is checked with
        OData and the Dataverse table definitions, and only if the copy doesn't have the field.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = [ordered]@{
        Environment = $Environment; Type = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Map = ''; State = 'not read'; CanBeMapped = 'not known'; AlreadyMapped = 'not read'; Rows = @()
    }
    $session = $null
    try {
        $table = [string]$Query['Table']
        Assert-MapText -Table $table -Required
        $foField = [string]$Query['FoField']
        $dataverseField = [string]$Query['DataverseField']
        $publicEntity = [string]$Query['PublicEntity']
        if (-not $foField -and -not $dataverseField) { throw (New-D365Error -Status 'config-error' -Message 'Give -FoField, -DataverseField or both. Nothing was sent.') }
        foreach ($name in @($foField, $dataverseField, $publicEntity | Where-Object { $_ })) {
            if ($name -notmatch '\A[A-Za-z_][A-Za-z0-9_.]{0,199}\z') { throw (New-D365Error -Status 'config-error' -Message "'$(Get-SafeText -Text $name -MaxLength 60)' isn't a field or entity name. Nothing was sent.") }
        }
        $session = New-D365DualWriteSession -Config $Config -Environment $Environment
        $result.Environment = $session.Environment
        $result.Type = $session.Type
        $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
        $map = Select-DualWriteMap -Maps (ConvertFrom-DualWriteMapList -Answer (Invoke-D365DualWriteRead -Session $session -Read Maps)) -Table $table
        $result.Map = $map.Name
        $result.State = $map.State
        if (-not $map.MapId) { throw (New-D365Error -Status 'wrong-state' -Message "$($map.Name) was never started, so it has no field mappings to check yet.") }
        $what = "the field mappings of $($map.Name)"
        $answer = Invoke-D365DualWriteRead -Session $session -Read FieldMappings -MapId $map.MapId
        $leg = Get-DualWriteLeg -Answer $answer -Map $map
        $mappings = ConvertTo-MappingCopy -Items (Get-FormList -Node $leg -Name 'fieldMappings' -What $what) -What $what
        $mapped = @($mappings | Where-Object { ($foField -and $_['sourceField'] -eq $foField) -or ($dataverseField -and $_['destinationField'] -eq $dataverseField) } |
                ForEach-Object { "$($_['sourceField'] ? $_['sourceField'] : '(none)') -> $($_['destinationField'] ? $_['destinationField'] : '(none)')" })
        $result.AlreadyMapped = $mapped.Count ? (Get-SafeText -Text ($mapped -join '; ') -MaxLength 500) : 'no'

        $sides = @(
            if ($foField) { @{ System = 'FinanceOperations'; Label = 'F&O'; Type = 'AX'; Field = $foField; Entity = $map.FinanceOperations } }
            if ($dataverseField) { @{ System = 'Dataverse'; Label = 'Dataverse'; Type = 'CRM'; Field = $dataverseField; Entity = $map.Dataverse } }
        )
        $result.Rows = @(foreach ($side in $sides) {
                $schema = @(foreach ($item in (Get-FormList -Node $answer -Name 'environments' -What $what)) {
                        if ((([string](Get-PropertyValue $item 'targetType' '')) -eq 'AX') -ne ($side.Type -eq 'AX')) { continue }
                        foreach ($candidate in (Get-FormList -Node $item -Name 'schemas' -What $what)) { if ([string](Get-PropertyValue $candidate 'name' '') -eq $side.Entity) { $candidate } }
                    }) | Select-Object -First 1
                $fields = @(@(Get-PropertyValue $schema 'fields' @()) | Where-Object { $null -ne $_ })
                $field = @($fields | Where-Object { [string](Get-PropertyValue $_ 'name' '') -eq $side.Field }) | Select-Object -First 1
                $inDualWrite = $field ? 'yes' : ($fields.Count ? 'no' : 'no: dual-write has no copy of this table')
                $row = [ordered]@{
                    Side = $side.Label; Table = $side.Entity; Field = $side.Field; InDualWrite = $inDualWrite
                    FieldType = Get-SafeText -Text ([string](Get-PropertyValue (Get-PropertyValue $field 'typeDetails') 'type' '')) -MaxLength 40
                    InProduct = 'not checked: dual-write knows the field'; ProductChecked = ''; Next = 'Nothing: the field can be mapped on this side.'
                }
                if (-not $field) {
                    if ($side.System -eq 'FinanceOperations') { $check = @{ Entity = $publicEntity ? $publicEntity : ($side.Entity -replace '[^A-Za-z0-9_]', '') } }
                    else {
                        # The primary key of a Dataverse table is its logical name with "id". The table definition proves it.
                        $primary = @(@(Get-PropertyValue $schema 'keys' @()) | Where-Object { (Get-PropertyValue $_ 'isPrimaryKey' $false) -eq $true }) | Select-Object -First 1
                        $keyField = [string](@(Get-PropertyValue $primary 'fields' @()) | Select-Object -First 1)
                        $check = @{ Entity = $side.Entity; LogicalName = $keyField -match '\A[a-z][a-z0-9_]{0,63}id\z' ? $keyField.Substring(0, $keyField.Length - 2) : '' }
                    }
                    $product = Get-ProductField -Config $Config -Environment $Environment -System $side.System -Field $side.Field @check
                    $row.InProduct = $product.Exists
                    $row.ProductChecked = $product.Checked
                    $row.Next = if ($product.Exists -eq 'no') { "The field isn't in $($side.Label) in this environment, so a refresh doesn't help. Deploy it first, and check the spelling." }
                    elseif ($side.System -eq 'FinanceOperations') {
                        ($product.Exists -eq 'yes' ? '' : 'Check first that the field is deployed. ') + 'While the map still runs: in F&O, Data management > Framework parameters > Entity settings > Refresh entity list, and wait until its batch job ends (30 minutes or more). Only then stop the map, Refresh tables in it, and run this check again. Until Refresh tables, this check still says no, also when the entity list is already refreshed.'
                    } else { ($product.Exists -eq 'yes' ? '' : 'Check first that the column is there. ') + 'Stop the map, Refresh tables in it, and run this check again. Until then, this check still says no.' }
                }
                [pscustomobject]$row
            })
        $missing = @($result.Rows | Where-Object { $_.InDualWrite -ne 'yes' })
        $result.CanBeMapped = $missing.Count -eq 0 ? 'yes: dual-write knows the field on every side that was checked' : 'not yet: see Next'
        if (@($result.Rows | Where-Object { $_.InProduct -like 'not read*' }).Count) { $result.Status = 'incomplete' }
        $result.Note = 'Dual-write''s own copy of the tables comes from an API that Microsoft doesn''t document. Nothing was refreshed or changed. ' +
        ($sides.Count -eq 1 ? 'Only one side was checked: the field on the other side must exist too.' : '')
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DualWriteSession -Session $session }
    }
    $result.Note = $result.Note.Trim()
    return [pscustomobject]$result
}

#endregion

#region Backup

function Save-BackupFile {
    # Saves one part as JSON. Returns why it wasn't saved, or ''. Text that looks like a key is never saved.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Value, [Parameter(Mandatory)][string]$Path)
    $json = ConvertTo-Json -InputObject $Value -Depth 30
    if ($json -match $script:SecretText) { return 'not saved: it has text that looks like a key or a password' }
    [IO.File]::WriteAllText($Path, $json, [Text.UTF8Encoding]::new($false))
    return ''
}

function Read-DualWriteTable {
    # The setup of all running maps from the tables of F&O and Dataverse. Each side has its own status.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $sides = [ordered]@{}
    foreach ($system in 'FinanceOperations', 'Dataverse') {
        $side = [ordered]@{ status = 'ok'; note = ''; host = ''; readAs = ''; maps = @() }
        $session = $null
        try {
            $session = New-D365DataSession -Config $Config -Environment $Environment -System $system
            $side.host = $session.Host
            $side.readAs = "$($session.AccountAlias) ($($session.Account))"
            $skipped = 0
            if ($system -eq 'FinanceOperations') {
                $read = Read-D365Table -Session $session -Entity 'DualWriteProjectConfigurations' -Select $script:FinOpsFields -Top 1000 -OrderBy 'InternalEntityName' -AllCompanies
                $side.maps = @(foreach ($row in $read.Rows) {
                        $isDelete = [string]$row['ProjectName'] -like '*_del'
                        # A row for deletes needs only the key fields, and may have none.
                        $fields = @()
                        if (-not $isDelete -or [string]$row['FieldMap']) {
                            # Not @(ConvertFrom-JsonText ...): it returns the list as one item.
                            try {
                                $items = ConvertFrom-JsonText -Json ([string]$row['FieldMap']) -ExactNumbers
                                $fields = ConvertTo-MappingCopy -Items @($items) -What 'a field map of F&O'
                            } catch { $skipped++; continue }
                        }
                        $map = [ordered]@{
                            financeOperations = [string]$row['InternalEntityName']; dataverse = [string]$row['ExternalEntityName']
                            kind = $isDelete ? 'deletes' : 'writes'; status = [string]$row['Status']
                            mode = [string]$row['AsyncMode']; debugMode = [string]$row['IsDebugMode']; filter = [string]$row['QueryFilterExpression']
                            fieldMappings = $fields
                        }
                        if ((ConvertTo-Json -InputObject $map -Depth 30) -match $script:SecretText) { $skipped++; continue }
                        $map
                    })
            } else {
                $read = Read-D365Table -Session $session -Entity 'msdyn_dualwriteruntimeconfigs' -Select $script:RuntimeFields -Top 1000
                $side.maps = @(foreach ($row in $read.Rows) {
                        try {
                            $setup = ConvertFrom-JsonText -Json ([string]$row['msdyn_unsecure']) -ExactNumbers
                            $fields = ConvertTo-MappingCopy -Items (Get-FormList -Node $setup -Name 'FieldMappings' -What 'a setup in Dataverse') -What 'a setup in Dataverse'
                        } catch { $skipped++; continue }
                        # The source is the Dataverse column here, and the destination is the F&O field.
                        $map = [ordered]@{
                            financeOperations = [string]$setup['DestinationEntityName']; dataverse = [string]$setup['SourceEntityName']
                            active = [string]$row['statecode'] -eq '0'
                            fieldMappings = $fields
                        }
                        if ((ConvertTo-Json -InputObject $map -Depth 30) -match $script:SecretText) { $skipped++; continue }
                        $map
                    })
            }
            if ($read.HasMore -or $skipped) {
                $side.status = 'incomplete'
                $side.note = "$($read.HasMore ? 'There are more than 1,000 rows. ' : '')$($skipped ? "$skipped rows could not be read, or have text that looks like a key." : '')".Trim()
            }
        } catch {
            $side.status = Get-D365ErrorStatus -ErrorRecord $_
            $side.note = Get-MaskedText -Value $_.Exception.Message -MaxLength 600
            $side.maps = @()
        } finally {
            if ($session) { Remove-D365DataSession -Session $session }
        }
        $sides[$system] = $side
    }
    return $sides
}

function Get-BackupFileName {
    # A name that works on Windows and macOS. The number keeps two similar names apart.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][int]$Number, [Parameter(Mandatory)][string]$Name)
    $plain = ($Name -replace '[^\p{L}\p{N} _()-]+', '-').Trim(' ', '-')
    if ($plain.Length -gt 80) { $plain = $plain.Substring(0, 80).Trim() }
    return '{0:000} {1}.json' -f $Number, $plain
}

function Save-D365DualWriteBackup {
    <#
    .SYNOPSIS
        Saves the setup of all maps of one environment in a new local folder. Changes nothing in the environment.
    .DESCRIPTION
        Query keys: Folder (where the new folder is created; default: d365-skills/data/dual-write in the user's local
        application data), Quick (without the field mappings of the workspace), MaxMinutes (default 8).
        First saves the tables of F&O and Dataverse (tables.json): all running maps, in two requests. Then the list of maps with
        states, versions, keys and companies (backup.json), and one file per started map with its fields, transforms and
        both filters (maps\). The last two come from an API that Microsoft doesn't document, with one slow request per map.
        backup.json says for each map whether it was saved. It says "complete": false until the end.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = [ordered]@{
        Environment = $Environment; Type = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Folder = ''; Maps = 'not read'; MappingsSaved = 'not read'; NotSaved = 'not read'; Companies = 'not read'; FinOpsTable = 'not read'; DataverseTable = 'not read'; Rows = @()
    }
    $notes = [System.Collections.Generic.List[string]]::new()
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $maxMinutes = $Query['MaxMinutes'] ? [double]$Query['MaxMinutes'] : 8
    $isQuick = [bool]$Query['Quick']
    $session = $null
    $folder = ''
    try {
        $entry = @($Config.Environments | Where-Object { $_.Name -eq $Environment })
        if ($entry.Count -eq 1) { $result.Environment = $entry[0].Name; $result.Type = $entry[0].Type }
        $parent = $Query['Folder'] ? [string]$Query['Folder'] : (Join-Path (Get-D365DataFolder -Name data) 'dual-write')
        $name = ("$($Config.Name)-$($result.Environment)" -replace '[^\p{L}\p{N}_-]+', '-').Trim('-') + "-$($result.ReadAt.ToString('yyyyMMdd-HHmmss', [cultureinfo]::InvariantCulture))"
        $folder = Join-Path $parent $name
        if (Test-Path -LiteralPath $folder) { throw (New-D365Error -Status 'config-error' -Message "$folder is already there. A backup is always a new folder. Nothing was sent.") }

        $tables = Read-DualWriteTable -Config $Config -Environment $Environment
        $describe = { param($Side) ($Side.status -in 'ok', 'incomplete' ? "$($Side.status): $(@($Side.maps).Count) rows. $($Side.note)" : "not read: $($Side.status), $($Side.note)").Trim() }
        $result.FinOpsTable = & $describe $tables.FinanceOperations
        $result.DataverseTable = & $describe $tables.Dataverse
        $result.ReadAs = $tables.FinanceOperations.readAs ? $tables.FinanceOperations.readAs : $tables.Dataverse.readAs

        $maps = @()
        $connection = $null
        $workspace = [ordered]@{ status = 'ok'; note = '' }
        try {
            $session = New-D365DualWriteSession -Config $Config -Environment $Environment
            $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
            $maps = ConvertFrom-DualWriteMapList -Answer (Invoke-D365DualWriteRead -Session $session -Read Maps)
            $result.Maps = $maps.Count
            $connection = Read-DualWriteConnection -Session $session
            if ($connection.Value) { $result.Companies = @($connection.Value.Companies) -join ', ' }
            else { $workspace.note = "Companies and keys: $($connection.Note)"; $result.Companies = "not read: $($connection.Status)" }
            # 0 maps in the workspace is a fact only if the tables were read and have none.
            $inTables = @($tables.Values | ForEach-Object { $_.maps }).Count
            if ($maps.Count -eq 0 -and ($inTables -or $tables.FinanceOperations.status -ne 'ok')) {
                $result.Maps = "not known: the workspace listed none, and $($inTables ? "the tables have $inTables rows" : 'F&O''s own table wasn''t read')"
                $workspace.status = 'incomplete'
                $workspace.note = "It listed no maps. $script:NoMapsText $($workspace.note)".Trim()
            }
        } catch {
            $workspace.status = Get-D365ErrorStatus -ErrorRecord $_
            $workspace.note = $_.Exception.Message
        }
        $workspace.note = Get-MaskedText -Value $workspace.note -MaxLength 600
        $isAnythingRead = $workspace.status -eq 'ok' -or @($tables.Values | Where-Object { $_.status -in 'ok', 'incomplete' }).Count -gt 0
        if (-not $isAnythingRead) {
            throw (New-D365Error -Status $workspace.status -Message "Nothing was read, so no backup was saved. Workspace: $($workspace.note) F&O: $($tables.FinanceOperations.note) Dataverse: $($tables.Dataverse.note)")
        }

        $null = New-Item -ItemType Directory -Path (Join-Path $folder 'maps') -Force
        $result.Folder = $folder
        $tablesProblem = Save-BackupFile -Value $tables -Path (Join-Path $folder 'tables.json')
        if ($tablesProblem) { $notes.Add("tables.json: $tablesProblem.") }
        $number = 0
        $entries = @(foreach ($map in $maps) {
                $number++
                $keyOf = { param([string]$Side, [string]$Table) $connection.Value -and $connection.Value.$Side.ContainsKey($Table) ? $connection.Value.$Side[$Table] : $null }
                [ordered]@{
                    name = $map.Name; financeOperations = $map.FinanceOperations; dataverse = $map.Dataverse; state = $map.State
                    publisher = $map.Publisher; version = $map.Version; custom = $map.IsCustom; offered = $map.Offered
                    financeOperationsKey = & $keyOf 'FinOpsKeys' $map.FinanceOperations; dataverseKey = & $keyOf 'DataverseKeys' $map.Dataverse
                    mapping = -not $map.MapId ? 'none: no fields of its own' : ($isQuick ? 'not read: quick backup' : 'not read yet'); file = ''; fields = $null
                    # Not saved: only for this run.
                    source = $map; number = $number
                }
            })
        $manifest = [ordered]@{
            format = $script:BackupFormat; complete = $false; quick = $isQuick; project = $Config.Name; environment = $result.Environment; type = $result.Type
            financeOperationsHost = $tables.FinanceOperations.host; dataverseHost = $tables.Dataverse.host
            notice = $script:ClientDataText
            readAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz', [cultureinfo]::InvariantCulture)
            workspace = $workspace; companies = $connection -and $connection.Value ? @($connection.Value.Companies) : $null; maps = @()
        }
        $saveManifest = {
            $manifest.maps = @($entries | ForEach-Object { $copy = [ordered]@{}; foreach ($key in $_.get_Keys()) { if ($key -notin 'source', 'number') { $copy[$key] = $_[$key] } }; $copy })
            $why = Save-BackupFile -Value $manifest -Path (Join-Path $folder 'backup.json')
            if ($why) { throw (New-D365Error -Status 'failed' -Message "backup.json was $why. The folder isn't a usable backup.") }
        }
        & $saveManifest

        $unknown = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        $stop = ''
        $failures = 0
        # Maps that run come first, so that a backup that is cut has the important ones.
        $toRead = $isQuick ? @() : @($entries | Where-Object { $_.source.MapId } | Sort-Object -Property { $_.source.StateCode -eq '1' })
        foreach ($item in $toRead) {
            if (-not $stop -and $watch.Elapsed.TotalMinutes -ge $maxMinutes) { $stop = "not read: the time limit of $maxMinutes minutes was over" }
            if ($stop) { $item.mapping = $stop; continue }
            try {
                $what = "the field mappings of $($item.name)"
                $leg = Get-DualWriteLeg -Answer (Invoke-D365DualWriteRead -Session $session -Read FieldMappings -MapId $item.source.MapId) -Map $item.source
                $fields = ConvertTo-MappingCopy -Items (Get-FormList -Node $leg -Name 'fieldMappings' -What $what) -What $what -Unknown $unknown
                $content = [ordered]@{
                    name = $item.name; financeOperations = $item.financeOperations; dataverse = $item.dataverse; state = $item.state
                    publisher = $item.publisher; version = $item.version
                    sourceFilter = [string](Get-PropertyValue $leg 'sourceFilter' ''); reversedSourceFilter = [string](Get-PropertyValue $leg 'reversedSourceFilter' '')
                    owningTeam = Get-PropertyValue $leg 'owningTeamName' ''; owningTeamId = Get-PropertyValue $leg 'owningTeamId' ''
                    fieldMappings = $fields
                }
                foreach ($key in $leg.get_Keys()) { if ($key -notin $script:KnownLegFields) { $null = $unknown.Add((Get-SafeText -Text $key -MaxLength 60)) } }
                $file = Get-BackupFileName -Number $item.number -Name $item.name
                $problem = Save-BackupFile -Value $content -Path (Join-Path $folder 'maps' $file)
                if ($problem) { $item.mapping = $problem } else { $item.mapping = 'saved'; $item.file = $file; $item.fields = $fields.Count }
                $failures = 0
            } catch {
                $status = Get-D365ErrorStatus -ErrorRecord $_
                $item.mapping = "not read: $status, $(Get-MaskedText -Value $_.Exception.Message -MaxLength 300)"
                $failures++
                # The next maps would fail for the same reason.
                if ($status -in 'sign-in-required', 'wrong-identity', 'network-rule' -or $failures -ge $script:MaxFailuresInARow) { $stop = "not read: stopped after $status" }
            }
        }
        $notSaved = @($toRead | Where-Object { $_.mapping -ne 'saved' })
        $isComplete = $workspace.status -eq 'ok' -and $null -ne $connection -and $null -ne $connection.Value -and $notSaved.Count -eq 0 -and
        @($tables.Values | Where-Object { $_.status -ne 'ok' }).Count -eq 0 -and -not $tablesProblem
        $manifest.complete = $isComplete
        if ($unknown.Count) { $manifest['unknownProperties'] = @($unknown); $notes.Add("The maps have properties that this version doesn't know and didn't save: $($unknown -join ', '). Microsoft may have changed the API, so a filter could be missing: check one map on the dual-write page.") }
        & $saveManifest
        $result.MappingsSaved = @($entries | Where-Object { $_.mapping -eq 'saved' }).Count
        $result.NotSaved = $notSaved.Count
        $result.Rows = @($notSaved | ForEach-Object { [pscustomobject]@{ Map = $_.name; State = $_.state; Mapping = $_.mapping } })
        if (-not $isComplete) { $result.Status = 'incomplete' }
        if ($workspace.status -ne 'ok') { $notes.Add("The dual-write workspace wasn't read ($($workspace.status)): $($workspace.note) The backup has only the tables of F&O and Dataverse: no states, versions, keys, Dataverse filters or stopped maps.") }
        elseif ($workspace.note) { $notes.Add($workspace.note) }
        if ($isQuick) { $notes.Add('Quick: the fields of running maps are saved from the tables. Dataverse filters and the fields of stopped maps are not saved.') }
        if ($notSaved.Count) { $notes.Add('The rows list the maps whose field mappings are missing.') }
        $notes.Add('The workspace is an API that Microsoft doesn''t document.')
        $notes.Add($script:ClientDataText)
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message + ($result.Folder ? " The folder $folder has only a part." : '')
    } finally {
        if ($session) { Remove-D365DualWriteSession -Session $session }
    }
    return [pscustomobject]$result
}

#endregion

#region Comparison of two backups (sends nothing)

function Read-DualWriteBackup {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Folder)
    $read = {
        param([string]$Path)
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
        try { return ConvertFrom-JsonText -Json ([IO.File]::ReadAllText($Path)) -ExactNumbers }
        catch { throw (New-D365Error -Status 'failed' -Message "$Path can't be read as JSON.") }
    }
    $manifest = & $read (Join-Path $Folder 'backup.json')
    if ($manifest -isnot [System.Collections.IDictionary] -or $manifest['format'] -ne $script:BackupFormat -or $manifest['maps'] -isnot [array]) {
        throw (New-D365Error -Status 'config-error' -Message "$Folder isn't a dual-write backup of this version: it has no usable backup.json. Nothing was compared.")
    }
    # Two maps can have the same name. Then the name of both has their tables, in this backup and in the one it's compared with.
    $entries = @($manifest['maps'] | Where-Object { $_ -is [System.Collections.IDictionary] })
    $repeated = @($entries | Group-Object -Property { [string]$_['name'] } | Where-Object Count -GT 1 | ForEach-Object Name)
    $tables = & $read (Join-Path $Folder 'tables.json')
    return [pscustomobject]@{
        Folder = $Folder; Manifest = $manifest; Entries = $entries; Repeated = $repeated; Maps = @{}; Tables = $tables; HasWorkspace = [string]$manifest['workspace']['status'] -eq 'ok'
        Label = "$($manifest['project']) $($manifest['environment']) ($($manifest['type'])), $($manifest['readAt'])$($manifest['complete'] ? '' : ', NOT COMPLETE')"
    }
}

function Read-MappingFile {
    # The saved fields and filters of one map, or $null if the backup doesn't have them.
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Backup, [AllowNull()][object]$Entry)
    if ($null -eq $Entry -or $Entry['mapping'] -ne 'saved') { return $null }
    $file = [string]$Entry['file']
    $path = Join-Path $Backup.Folder 'maps' $file
    if (-not $file -or $file -match '[\\/]' -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { $content = ConvertFrom-JsonText -Json ([IO.File]::ReadAllText($path)) -ExactNumbers } catch { return $null }
    if ($content -isnot [System.Collections.IDictionary] -or $content['fieldMappings'] -isnot [array]) { return $null }
    return $content
}

function Get-TableMap {
    # The table rows of one backup by "<F&O entity> <-> <Dataverse table>". Two maps with the same tables can't be told apart.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Backup)
    $sides = @{}
    foreach ($system in 'FinanceOperations', 'Dataverse') {
        $side = $Backup.Tables -is [System.Collections.IDictionary] ? $Backup.Tables[$system] : $null
        $rows = @{}
        if ($side -is [System.Collections.IDictionary]) {
            foreach ($map in @($side['maps'])) {
                if ($null -eq $map -or $map['kind'] -eq 'deletes' -or $map['active'] -eq $false) { continue }
                $pair = "$($map['financeOperations']) <-> $($map['dataverse'])"
                $rows[$pair] = @($rows[$pair] | Where-Object { $_ }) + $map
            }
        }
        $sides[$system] = [pscustomobject]@{ IsRead = $side -is [System.Collections.IDictionary] -and $side['status'] -eq 'ok'; Rows = $rows }
    }
    return [pscustomobject]$sides
}

function Compare-MappingList {
    # The differences between two lists of field mappings, by field pair. The order of value map entries is ignored.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Here = @(), [AllowEmptyCollection()][object[]]$There = @(), [int]$MaxNames = 12)
    $index = {
        param([object[]]$Items)
        $byKey = @{}
        if (@($Items).Count) {
            foreach ($field in (ConvertFrom-DualWriteFieldMap -FieldMap (ConvertTo-Json -InputObject @($Items) -Depth 30 -Compress))) {
                # The same pair twice in one map: both count.
                $byKey[$field.Key] = $byKey.ContainsKey($field.Key) ?
                [pscustomobject]@{ Direction = "$($byKey[$field.Key].Direction) + $($field.Direction)"; Signature = "$($byKey[$field.Key].Signature)||$($field.Signature)" } :
                [pscustomobject]@{ Direction = $field.Direction; Signature = $field.Signature }
            }
        }
        $byKey
    }
    $a = & $index $Here
    $b = & $index $There
    $parts = [ordered]@{ 'only here' = @(); 'only there' = @(); 'other direction' = @(); 'other transform' = @() }
    foreach ($key in @(@($a.get_Keys()) + @($b.get_Keys()) | Sort-Object -Unique)) {
        if (-not $b.ContainsKey($key)) { $parts['only here'] += "$key ($($a[$key].Direction))" }
        elseif (-not $a.ContainsKey($key)) { $parts['only there'] += "$key ($($b[$key].Direction))" }
        elseif ($a[$key].Direction -ne $b[$key].Direction) { $parts['other direction'] += "$key ($($a[$key].Direction) here, $($b[$key].Direction) there)" }
        elseif ($a[$key].Signature -cne $b[$key].Signature) { $parts['other transform'] += $key }
    }
    $text = @(foreach ($name in $parts.get_Keys()) {
            $items = @($parts[$name])
            if ($items.Count -eq 0) { continue }
            $more = $items.Count -gt $MaxNames ? "; and $($items.Count - $MaxNames) more" : ''
            "$($items.Count) ${name}: $(@($items | Select-Object -First $MaxNames) -join '; ')$more"
        }) -join '. '
    return [pscustomobject]@{ Here = $a.Count; There = $b.Count; Text = $text }
}

function Compare-D365DualWriteBackup {
    <#
    .SYNOPSIS
        Compares all maps of two saved backups: two environments, or one environment at two times. Sends nothing.
    .DESCRIPTION
        Query keys: Table (a part of a map or table name; then all field names are listed). Rows, in this order: maps in one
        backup only, states, versions, integration keys, filters, fields, what couldn't be compared, and then the custom
        versions that are the same in both. Fields are compared only with fields from the same source: the workspace, or else
        the tables of F&O and Dataverse. A map that wasn't read in one backup is "not compared", never "the same".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Backup, [Parameter(Mandatory)][string]$CompareWith, [hashtable]$Query = @{})
    $result = [ordered]@{
        Here = $Backup; There = $CompareWith; Status = 'ok'; Note = ''; Companies = 'not compared'
        DataverseFilters = 'not compared'; MapsCompared = 0; MapsThatDiffer = 0; NotCompared = 0; NeverStarted = 0; Rows = @()
    }
    try {
        $table = [string]$Query['Table']
        Assert-MapText -Table $table
        $here = Read-DualWriteBackup -Folder $Backup
        $there = Read-DualWriteBackup -Folder $CompareWith
        $result.Here = $here.Label
        $result.There = $there.Label
        $notes = [System.Collections.Generic.List[string]]::new()
        if ([string]$here.Manifest['project'] -ne [string]$there.Manifest['project']) { $notes.Add('THE BACKUPS ARE FROM TWO DIFFERENT PROJECTS.') }
        $rows = [System.Collections.Generic.List[object]]::new()
        $order = @{ map = 1; state = 2; version = 3; 'integration key' = 4; filter = 5; fields = 6; 'not compared' = 7; 'custom version' = 8 }
        $add = {
            param([string]$Map, [string]$Kind, [string]$HereText, [string]$ThereText, [string]$Difference, [string]$Source)
            $rows.Add([pscustomobject]@{
                    Map = $Map; Kind = $Kind; Here = Get-SafeText -Text $HereText -MaxLength 400; There = Get-SafeText -Text $ThereText -MaxLength 400
                    Difference = Get-SafeText -Text $Difference -MaxLength ($table ? 20000 : 1500); Source = $Source
                })
        }
        $maxNames = $table ? 1000 : 12
        $fits = { param([string[]]$Names) -not $table -or @($Names | Where-Object { $_.Contains($table, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0 }
        $compared = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $openPairs = @{}
        $sameMaps = @{}
        foreach ($side in $here, $there) {
            foreach ($entry in $side.Entries) {
                $name = [string]$entry['name']
                if ($name -in $here.Repeated -or $name -in $there.Repeated) { $name = "$name ($($entry['financeOperations']) <-> $($entry['dataverse']))" }
                if ($side.Maps.ContainsKey($name)) { $sameMaps[$name] = $true }
                $side.Maps[$name] = $entry
            }
        }
        # Started maps per pair of tables, in the backup that has more of them. The tables can't tell such maps apart.
        $mapsPerPair = @{}
        foreach ($side in $here, $there) {
            foreach ($group in @($side.Entries | Where-Object { $_['mapping'] -notlike 'none:*' } | Group-Object -Property { "$($_['financeOperations']) <-> $($_['dataverse'])" })) {
                $mapsPerPair[$group.Name] = [Math]::Max([int]$mapsPerPair[$group.Name], $group.Count)
            }
        }

        if ($here.HasWorkspace -and $there.HasWorkspace) {
            $hereCompanies = $here.Manifest['companies']; $thereCompanies = $there.Manifest['companies']
            if ($null -ne $hereCompanies -and $null -ne $thereCompanies) {
                $hereText = @($hereCompanies) -join ', '; $thereText = @($thereCompanies) -join ', '
                $result.Companies = $hereText -eq $thereText ? "the same: $hereText" : "different: $hereText here, $thereText there"
            }
            foreach ($name in @(@($here.Maps.get_Keys()) + @($there.Maps.get_Keys()) | Sort-Object -Unique)) {
                $a = $here.Maps[$name]; $b = $there.Maps[$name]
                $any = $a ?? $b
                if (-not (& $fits @($name, [string]$any['financeOperations'], [string]$any['dataverse']))) { continue }
                $started = @($a, $b | Where-Object { $_ -and $_['mapping'] -notlike 'none:*' }).Count
                # A map that nobody ever started has no effect, so it isn't a difference.
                if ($started -eq 0) { $result.NeverStarted++; continue }
                $null = $compared.Add($name)
                if ($sameMaps.ContainsKey($name)) {
                    & $add $name 'not compared' '' '' 'several maps have the same name and the same tables, so they can''t be told apart: compare them on the dual-write page' 'workspace'
                    continue
                }
                $describe = { param($Item) "$($Item['state']), $($Item['version']) by $($Item['publisher'])" }
                if (-not $a -or -not $b) {
                    & $add $name 'map' ($a ? (& $describe $a) : 'missing') ($b ? (& $describe $b) : 'missing') ($a ? 'only here' : 'only there') 'workspace'
                    continue
                }
                if ($a['state'] -ne $b['state']) { & $add $name 'state' $a['state'] $b['state'] 'another state' 'workspace' }
                $hereVersion = "$($a['version']) by $($a['publisher'])$($a['custom'] ? ' (custom)' : '')"
                $thereVersion = "$($b['version']) by $($b['publisher'])$($b['custom'] ? ' (custom)' : '')"
                if ($hereVersion -ne $thereVersion) { & $add $name 'version' $hereVersion $thereVersion 'another version or publisher' 'workspace' }
                elseif ($a['custom']) { & $add $name 'custom version' $hereVersion $thereVersion 'the same custom version in both' 'workspace' }
                foreach ($side in @(@('financeOperationsKey', 'F&O'), @('dataverseKey', 'Dataverse'))) {
                    $hereKey = $a[$side[0]]; $thereKey = $b[$side[0]]
                    if ($null -eq $hereKey -or $null -eq $thereKey) { & $add $name 'not compared' ($hereKey ?? 'not known') ($thereKey ?? 'not known') "integration key in $($side[1])" 'workspace' }
                    elseif ($hereKey -ne $thereKey) { & $add $name 'integration key' ($hereKey ? $hereKey : 'none') ($thereKey ? $thereKey : 'none') "integration key in $($side[1])" 'workspace' }
                }
                $hereFile = Read-MappingFile -Backup $here -Entry $a
                $thereFile = Read-MappingFile -Backup $there -Entry $b
                $pair = "$($a['financeOperations']) <-> $($a['dataverse'])"
                if ($hereFile -and $thereFile) {
                    foreach ($side in @(@('sourceFilter', 'F&O'), @('reversedSourceFilter', 'Dataverse'))) {
                        if ([string]$hereFile[$side[0]] -cne [string]$thereFile[$side[0]]) {
                            & $add $name 'filter' ($hereFile[$side[0]] ? $hereFile[$side[0]] : 'none') ($thereFile[$side[0]] ? $thereFile[$side[0]] : 'none') "filter in $($side[1])" 'workspace'
                        }
                    }
                    $fields = Compare-MappingList -Here $hereFile['fieldMappings'] -There $thereFile['fieldMappings'] -MaxNames $maxNames
                    if ($fields.Text) { & $add $name 'fields' "$($fields.Here) fields" "$($fields.There) fields" $fields.Text 'workspace' }
                } else { $openPairs[$name] = @{ Pair = $pair; Here = [string]$a['mapping']; There = [string]$b['mapping'] } }
            }
        } else {
            $notes.Add("The workspace wasn't read in $(@(if (-not $here.HasWorkspace) { 'the first backup' }; if (-not $there.HasWorkspace) { 'the second backup' }) -join ' and '), so states, versions, integration keys, Dataverse filters and stopped maps weren't compared.")
        }

        # The rest from the tables: maps whose mappings aren't in both backups, or all maps without the workspace.
        $hereTables = Get-TableMap -Backup $here
        $thereTables = Get-TableMap -Backup $there
        $finOpsRead = $hereTables.FinanceOperations.IsRead -and $thereTables.FinanceOperations.IsRead
        $dataverseRead = $hereTables.Dataverse.IsRead -and $thereTables.Dataverse.IsRead
        $hasWorkspace = $here.HasWorkspace -and $there.HasWorkspace
        $work = [ordered]@{}
        if ($hasWorkspace) { foreach ($name in @($openPairs.get_Keys() | Sort-Object)) { $work[$name] = $openPairs[$name].Pair } }
        else {
            foreach ($pair in @(foreach ($source in $hereTables, $thereTables) { $source.FinanceOperations.Rows.get_Keys(); $source.Dataverse.Rows.get_Keys() }) | Sort-Object -Unique) {
                if (& $fits @($pair)) { $work[$pair] = $pair }
            }
        }
        foreach ($name in @($work.get_Keys())) {
            $pair = $work[$name]
            $null = $compared.Add($name)
            $sharesPair = [int]$mapsPerPair[$pair] -gt 1
            $found = @{}
            foreach ($part in @(@('hereFo', $hereTables.FinanceOperations), @('thereFo', $thereTables.FinanceOperations), @('hereDv', $hereTables.Dataverse), @('thereDv', $thereTables.Dataverse))) {
                $found[$part[0]] = @($part[1].Rows[$pair] | Where-Object { $_ })
            }
            $reason = if (-not $finOpsRead -or -not $dataverseRead) { 'the tables of F&O and Dataverse weren''t read completely in both backups' }
            elseif ($sharesPair -or @($found.Values | Where-Object { $_.Count -gt 1 }).Count) { 'several maps have the same two tables, so the tables of F&O and Dataverse can''t tell them apart' }
            elseif ($hasWorkspace -and ($found.hereFo.Count + $found.hereDv.Count -eq 0 -or $found.thereFo.Count + $found.thereDv.Count -eq 0)) { 'the tables of F&O and Dataverse don''t have it in both backups. A stopped map can be missing there' }
            else { '' }
            if ($reason) {
                $open = $openPairs[$name]
                & $add $name 'not compared' ($open ? $open.Here : '') ($open ? $open.There : '') "fields and filters: $reason" 'tables'
                continue
            }
            $isHere = $found.hereFo.Count + $found.hereDv.Count; $isThere = $found.thereFo.Count + $found.thereDv.Count
            if ($isHere -eq 0 -or $isThere -eq 0) {
                & $add $name 'map' ($isHere ? 'in the tables' : 'missing') ($isThere ? 'in the tables' : 'missing') ($isHere ? 'only here' : 'only there') 'tables'
                continue
            }
            $first = { param([object[]]$Items, [string]$Key) $Items.Count ? $Items[0][$Key] : $null }
            $hereStatus = [string](& $first $found.hereFo 'status'); $thereStatus = [string](& $first $found.thereFo 'status')
            if (-not $hasWorkspace -and $hereStatus -ne $thereStatus) { & $add $name 'state' $hereStatus $thereStatus 'another status in the F&O table' 'tables' }
            $hereFilter = [string](& $first $found.hereFo 'filter'); $thereFilter = [string](& $first $found.thereFo 'filter')
            if ($hereFilter -cne $thereFilter) { & $add $name 'filter' ($hereFilter ? $hereFilter : 'none') ($thereFilter ? $thereFilter : 'none') 'filter in F&O' 'tables' }
            foreach ($side in @(@('hereFo', 'thereFo', 'F&O to Dataverse and both ways'), @('hereDv', 'thereDv', 'Dataverse to F&O'))) {
                $lists = @(foreach ($key in $side[0], $side[1]) {
                        $items = @(& $first $found[$key] 'fieldMappings' | Where-Object { $_ })
                        # In the Dataverse setup, the source is the Dataverse column: turn it around, as code 2.
                        if ($key -like '*Dv') { $items = @($items | ForEach-Object { [ordered]@{ syncDirection = '2'; sourceField = $_['destinationField']; destinationField = $_['sourceField']; valueTransforms = $_['valueTransforms'] } }) }
                        , $items
                    })
                $fields = Compare-MappingList -Here $lists[0] -There $lists[1] -MaxNames $maxNames
                if ($fields.Text) { & $add $name 'fields' "$($fields.Here) fields" "$($fields.There) fields" "$($side[2]): $($fields.Text)" 'tables' }
            }
        }
        if ($hasWorkspace) { $result.DataverseFilters = $openPairs.Count ? "not compared for $($openPairs.Count) maps" : 'compared' }
        if ($openPairs.Count) {
            $notes.Add("$($openPairs.Count) maps don't have saved field mappings in both backups. Their fields and F&O filters come from the tables of F&O and Dataverse, which have no Dataverse filter.")
        }

        if ($table -and $compared.Count -eq 0) { throw (New-D365Error -Status 'not-found' -Message "No started map in either backup fits '$table'.") }
        $result.Rows = @($rows | Sort-Object -Property @{ Expression = { $order[$_.Kind] } }, Map)
        $result.MapsCompared = $compared.Count
        $result.MapsThatDiffer = @($rows | Where-Object { $_.Kind -notin 'not compared', 'custom version' } | ForEach-Object Map | Sort-Object -Unique).Count
        $result.NotCompared = @($rows | Where-Object Kind -EQ 'not compared' | ForEach-Object Map | Sort-Object -Unique).Count
        if ($result.NotCompared -or -not $hasWorkspace -or $result.Companies -eq 'not compared' -or -not $here.Manifest['complete'] -or -not $there.Manifest['complete']) {
            $result.Status = 'incomplete'
            $notes.Add('Not everything could be compared, so there can be more differences.')
        }
        $notes.Add('Values of transforms aren''t shown: they are in the files under maps.')
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    }
    return [pscustomobject]$result
}

#endregion

Export-ModuleMember -Function 'Compare-D365DualWriteBackup', 'ConvertFrom-DualWriteConnectionSet', 'ConvertFrom-DualWriteInitialSync',
'ConvertFrom-DualWriteMapList', 'Get-D365DualWriteInitialSync', 'Get-D365DualWriteState', 'Save-D365DualWriteBackup', 'Test-D365DualWriteField'
