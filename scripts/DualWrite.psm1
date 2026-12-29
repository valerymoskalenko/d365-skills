#Requires -Version 7.4
<#
    DualWrite - reads the dual-write setup of one environment, for the dual-write and issue-triage skills. Read-only.

    F&O side: the entity DualWriteProjectConfigurations has two rows per map that F&O runs: one for writes and one
    (named <id>_del) for deletes, both from F&O to Dataverse. The Dataverse to F&O side isn't in this entity.
    It also has connection strings (Service Bus, storage SAS), the field map and other setup. Only the fields in
    $script:MapFields and, for the field mapping, $script:FieldMapFields are ever requested. Dataverse side: the map
    templates in msdyn_dualwriteentitymaps, and the runtime setups in msdyn_dualwriteruntimeconfigs, which have the
    fields from Dataverse to F&O ($script:RuntimeFields, never msdyn_secure). The state of a map in the dual-write
    workspace, its activity log and initial sync errors come from a Microsoft API that
    isn't documented, so this module doesn't read them (DualWriteState reads the state and the initial sync). Import D365Skills, DataRead and DataverseFlow first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Never add ServiceBusConnectionString, StorageAccountSASConnectionString, ExternalLookupUrls or PartitionMap to
# either list. FieldMap is read only by Get-D365DualWriteField, and its values only for one named field.
$script:MapFields = @(
    'ProjectName', 'InternalEntityName', 'ExternalEntityName', 'Status', 'IsDebugMode', 'AsyncMode', 'IsDelete',
    'QueryFilterExpression'
)
$script:FieldMapFields = @('ProjectName', 'InternalEntityName', 'ExternalEntityName', 'FieldMap')
# The Dataverse side of a running map. Never add msdyn_secure: it holds secret settings. msdyn_unsecure also has
# alert email addresses and tenant IDs: only ProjectId, the entity names and FieldMappings are used.
$script:RuntimeFields = @('msdyn_name', 'msdyn_internalentityname', 'msdyn_externalentityname', 'statecode', 'msdyn_unsecure')
# Checked against Microsoft templates whose map types Learn lists: 1 is ">" (one way), 3 is "=" or "><". Code 2 isn't
# in F&O field maps: the fields with code 2 in a template are missing from the F&O field map.
$script:Direction = @{ '1' = 'F&O to Dataverse'; '2' = 'Dataverse to F&O (code 2)'; '3' = 'both ways' }
# Fields from Dataverse to F&O are in the Dataverse runtime setup (msdyn_dualwriteruntimeconfigs), whose ProjectId is
# the ProjectName of the F&O write row. Fields "both ways" are normally in both.
$script:TemplateFields = @('msdyn_name', 'msdyn_version', 'ismanaged', 'modifiedon', 'statecode')
$script:TableText = '\A[\p{L}\p{N} _().-]{1,100}\z'

function Open-DualWriteSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][ValidateSet('FinanceOperations', 'Dataverse')][string]$System,
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result
    )
    $session = New-D365DataSession -Config $Config -Environment $Environment -System $System
    $Result.Environment = $session.Environment
    $Result.Type = $session.Type
    $Result["${System}Host"] = $session.Host
    $Result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
    return $session
}

function New-DualWriteResult {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Environment)
    return [ordered]@{
        Environment = $Environment; Type = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Rows = @(); HasMore = $false
    }
}

function Assert-TableText {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Table)
    if ($Table -and $Table -notmatch $script:TableText) {
        throw (New-D365Error -Status 'config-error' -Message 'Give a part of a table or entity name, with letters, numbers, spaces and _ ( ) . - only. Nothing was sent.')
    }
}

function Get-D365DualWriteMap {
    <#
    .SYNOPSIS
        The dual-write maps that F&O knows in one environment, with their status. One row per map. Read-only.
    .DESCRIPTION
        Query keys: Table (a part of the F&O entity or Dataverse table name). Connection strings and field maps are
        never requested.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = New-DualWriteResult -Environment $Environment
    $session = $null
    try {
        $table = [string]$Query['Table']
        Assert-TableText -Table $table
        $session = Open-DualWriteSession -Config $Config -Environment $Environment -System FinanceOperations -Result $result
        $read = Read-D365Table -Session $session -Entity 'DualWriteProjectConfigurations' -Select $script:MapFields -Top 1000 `
            -OrderBy 'InternalEntityName' -AllCompanies
        $rows = @($read.Rows)
        $deletes = @{}
        foreach ($row in $rows | Where-Object { [string]$_['ProjectName'] -like '*_del' }) {
            $deletes[([string]$row['ProjectName']).Substring(0, ([string]$row['ProjectName']).Length - 4)] = [string]$row['Status']
        }
        $maps = foreach ($row in $rows | Where-Object { [string]$_['ProjectName'] -notlike '*_del' }) {
            $internal = Get-SafeText -Text ([string]$row['InternalEntityName']) -MaxLength 120
            $external = Get-SafeText -Text ([string]$row['ExternalEntityName']) -MaxLength 120
            if ($table -and $internal -notlike "*$table*" -and $external -notlike "*$table*") { continue }
            $project = [string]$row['ProjectName']
            [pscustomobject]@{
                FinanceOperations = $internal; Dataverse = $external
                Status = Get-SafeText -Text ([string]$row['Status']) -MaxLength 40
                DeleteStatus = $(if ($deletes.ContainsKey($project)) { Get-SafeText -Text $deletes[$project] -MaxLength 40 } else { 'no delete row' })
                Mode = Get-SafeText -Text ([string]$row['AsyncMode']) -MaxLength 40
                DebugMode = Get-SafeText -Text ([string]$row['IsDebugMode']) -MaxLength 10
                Filter = Get-SafeText -Text ([string]$row['QueryFilterExpression']) -MaxLength 200
            }
        }
        $result.Rows = @($maps)
        $result.HasMore = $read.HasMore
        $result.Note = 'This is the setup that F&O uses. The state shown in the dual-write workspace, the activity log and ' +
        'initial sync errors weren''t read: they need the workspace in Power Platform admin center or F&O.'
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Read-DualWriteTemplate {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [AllowEmptyString()][string]$Table)
    $where = @()
    if ($Table) { $where += "msdyn_name contains text:$Table" }
    return Read-D365Table -Session $Session -Entity 'msdyn_dualwriteentitymaps' -Select $script:TemplateFields -Where $where `
        -OrderBy 'msdyn_name' -Top 1000
}

function Group-DualWriteTemplate {
    # Template rows by name: the sorted versions, managed, and the newest change.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowEmptyCollection()][object[]]$Rows = @())
    $groups = @{}
    foreach ($group in @($Rows | Group-Object -Property { [string]$_['msdyn_name'] })) {
        $items = @($group.Group)
        $groups[$group.Name] = [pscustomobject]@{
            Versions = (@($items | ForEach-Object { [string]$_['msdyn_version'] } | Sort-Object -Unique) -join ', ')
            Managed = (@($items | ForEach-Object { if ($_['ismanaged'] -eq $true) { 'yes' } else { 'no' } } | Sort-Object -Unique) -join ', ')
            Modified = Get-SafeText -Text (@($items | ForEach-Object { [string]$_['modifiedon'] } | Sort-Object)[-1]) -MaxLength 30
        }
    }
    return $groups
}

function Get-D365DualWriteTemplate {
    <#
    .SYNOPSIS
        The dual-write map templates in Dataverse, with their versions, and the differences to another environment.
    .DESCRIPTION
        Query keys: Table (a part of the map name), CompareWith (another environment of the project). Templates
        aren't the running maps: a template can exist without a running map, and the other way round.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = New-DualWriteResult -Environment $Environment
    $result.CompareWith = ''
    $session = $null
    $other = $null
    try {
        $table = [string]$Query['Table']
        Assert-TableText -Table $table
        $session = Open-DualWriteSession -Config $Config -Environment $Environment -System Dataverse -Result $result
        $read = Read-DualWriteTemplate -Session $session -Table $table
        $result.HasMore = $read.HasMore
        # A name can have several template rows with different versions, so versions are compared as sets.
        $templates = Group-DualWriteTemplate -Rows @($read.Rows)
        $otherTemplates = $null
        if ($Query['CompareWith']) {
            $other = New-D365DataSession -Config $Config -Environment ([string]$Query['CompareWith']) -System Dataverse
            $result.CompareWith = "$($other.Environment) ($($other.Type))"
            $otherRead = Read-DualWriteTemplate -Session $other -Table $table
            $result.HasMore = $result.HasMore -or $otherRead.HasMore
            $otherTemplates = Group-DualWriteTemplate -Rows @($otherRead.Rows)
        }
        $names = @(@($templates.Keys) + @(if ($otherTemplates) { $otherTemplates.Keys }) | Sort-Object -Unique)
        $rows = foreach ($name in $names) {
            $here = $templates[$name]
            $there = if ($otherTemplates) { $otherTemplates[$name] } else { $null }
            $version = if ($here) { $here.Versions } else { 'missing' }
            $otherVersion = if ($null -eq $otherTemplates) { '' } elseif ($there) { $there.Versions } else { 'missing' }
            if ($otherTemplates -and $version -eq $otherVersion) { continue }
            [pscustomobject]@{
                Map = Get-SafeText -Text $name -MaxLength 150
                Versions = Get-SafeText -Text $version -MaxLength 100
                OtherVersions = Get-SafeText -Text $otherVersion -MaxLength 100
                Managed = $(if ($here) { $here.Managed } else { '' })
                Modified = $(if ($here) { $here.Modified } else { '' })
            }
        }
        $result.Rows = @($rows)
        $result.Note = if ($otherTemplates) {
            "Only maps whose template versions differ, or that exist in one environment only, are listed. A name can have several template versions. A version number doesn't show which fields differ."
        } else { 'These are templates, not running maps. A name can have several template versions. Use -Maps for what F&O runs.' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
        if ($other) { Remove-D365DataSession -Session $other }
    }
    return [pscustomobject]$result
}

function Get-D365DualWriteError {
    <#
    .SYNOPSIS
        Counts of the dual-write error logs that can be read, and the newest dual-write plug-in exceptions. Read-only.
    .DESCRIPTION
        F&O: DualWriteAsyncLogs and DualWriteAsyncRefErrorLogs (counts only). Dataverse: plugintracelogs whose type
        name contains DualWrite. The trace log has rows only if plug-in tracing is turned on.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $result = New-DualWriteResult -Environment $Environment
    $result.Logs = @()
    $notes = [System.Collections.Generic.List[string]]::new()
    $statuses = [System.Collections.Generic.List[string]]::new()
    $session = $null
    try {
        $session = Open-DualWriteSession -Config $Config -Environment $Environment -System FinanceOperations -Result $result
        $result.Logs = @(foreach ($entity in 'DualWriteAsyncLogs', 'DualWriteAsyncRefErrorLogs') {
                try {
                    $read = Read-D365Table -Session $session -Entity $entity -Select @() -Top 1 -Count -AllCompanies
                    "F&O ${entity}: $($read.Total) rows"
                } catch { "F&O ${entity}: not read ($(Get-D365ErrorStatus -ErrorRecord $_))" }
            })
    } catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        $statuses.Add($status)
        $notes.Add("F&O wasn't read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 300)")
        # So that the list of logs never looks complete without the F&O logs.
        $result.Logs = @("F&O logs: not read ($status)")
    } finally {
        if ($session) { Remove-D365DataSession -Session $session; $session = $null }
    }
    $dataverseStatus = ''
    try {
        $session = Open-DualWriteSession -Config $Config -Environment $Environment -System Dataverse -Result $result
        $read = Read-D365Table -Session $session -Entity 'plugintracelogs' -Top 10 -Count -OrderBy 'createdon desc' `
            -Select 'typename', 'messagename', 'primaryentity', 'createdon', 'exceptiondetails' -Where @('typename contains text:DualWrite')
        $result.Logs += "Dataverse plug-in trace log, dual-write rows: $($read.Total)"
        $result.HasMore = $read.HasMore
        $result.Rows = @(foreach ($row in @($read.Rows)) {
                [pscustomobject]@{
                    Date = Get-SafeText -Text ([string]$row['createdon']) -MaxLength 30
                    Table = Get-SafeText -Text ([string]$row['primaryentity']) -MaxLength 60
                    Message = Get-SafeText -Text ([string]$row['messagename']) -MaxLength 60
                    Plugin = Get-SafeText -Text ([string]$row['typename']) -MaxLength 150
                    Exception = Get-SafeText -Text ([string]$row['exceptiondetails']) -MaxLength 400
                }
            })
        if ($read.Total -eq '0') { $notes.Add('No dual-write rows in the plug-in trace log: tracing may be off. This doesn''t prove that there were no errors.') }
    } catch {
        $dataverseStatus = Get-D365ErrorStatus -ErrorRecord $_
        $statuses.Add($dataverseStatus)
        $notes.Add("Dataverse wasn't read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 300)")
        $result.Logs += "Dataverse plug-in trace log: not read ($dataverseStatus)"
        $result.Rows = @()
        $result.HasMore = $false
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    # Nothing read at all: the status of the first failure, such as sign-in-required. The rows come from Dataverse,
    # so without Dataverse the status is its failure: 0 rows must not look like "no exceptions". Logs still has
    # what F&O answered.
    if ($statuses.Count -eq 2) { $result.Status = $statuses[0] }
    elseif ($dataverseStatus) { $result.Status = $dataverseStatus }
    $notes.Add('The activity log and initial sync errors of the dual-write workspace weren''t read.')
    $result.Note = $notes -join ' '
    return [pscustomobject]$result
}

function ConvertTo-DualWriteField {
    # One field pair of a map, named as "<F&O field> -> <Dataverse column>". The signature ignores the order of
    # value map entries. Transform values only when the field is named in -ShowValuesFor. Sends nothing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Item,
        [AllowEmptyString()][string]$FinanceOperations,
        [AllowEmptyString()][string]$Dataverse,
        [Parameter(Mandatory)][string]$Direction,
        [Parameter(Mandatory)][string]$Code,
        [string]$ShowValuesFor
    )
    $fo = Get-SafeText -Text $FinanceOperations -MaxLength 150
    $dataverseName = Get-SafeText -Text $Dataverse -MaxLength 150
    $types = [System.Collections.Generic.List[string]]::new()
    $values = [System.Collections.Generic.List[string]]::new()
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($transform in @($Item['valueTransforms'] | Where-Object { $_ -is [System.Collections.IDictionary] })) {
        $type = Get-SafeText -Text ([string]$transform['transformType']) -MaxLength 40
        $entries = @()
        foreach ($key in @($transform.Keys | Sort-Object)) {
            if ($key -eq 'transformType') { continue }
            if ($transform[$key] -is [System.Collections.IDictionary]) {
                $entries += @($transform[$key].Keys | Sort-Object | ForEach-Object { "${key}: $_ = $($transform[$key][$_])" })
            } else { $entries += "${key}: $($transform[$key] | ConvertTo-Json -Compress -Depth 5)" }
        }
        $map = @($entries | Where-Object { $_ -like 'valueMap:*' })
        $types.Add($(if ($map.Count) { "$type ($($map.Count) values)" } else { $type }))
        $parts.Add("$type[$($entries -join '|')]")
        foreach ($entry in $entries) { $values.Add((Get-SafeText -Text $entry -MaxLength 200)) }
    }
    $named = $ShowValuesFor -and ($fo -ieq $ShowValuesFor -or $dataverseName -ieq $ShowValuesFor -or
        $dataverseName -ilike "$ShowValuesFor.*" -or $dataverseName -ilike "$ShowValuesFor@*")
    return [pscustomobject]@{
        Key = "$(if ($fo) { $fo } else { '(none)' }) -> $(if ($dataverseName) { $dataverseName } else { '(none)' })"
        Direction = $Direction
        Transform = $types.Count ? ($types -join ', ') : ''
        Values = $named ? @($values | Select-Object -First 60) : @()
        Signature = "$Code|$(@($parts | Sort-Object) -join ';')"
    }
}

function ConvertFrom-DualWriteFieldMap {
    <#
    .SYNOPSIS
        The fields of one F&O field map (the FieldMap text of DualWriteProjectConfigurations). Sends nothing.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyString()][string]$FieldMap, [string]$ShowValuesFor)
    # -ExactNumbers: ConvertFrom-Json would show a value map entry such as 1.10 as 1.1, and a date in this computer's format.
    try { $parsed = ConvertFrom-JsonText -Json $FieldMap -ExactNumbers; $items = @($parsed) } catch { $items = $null }
    if (-not $FieldMap -or $null -eq $items -or @($items | Where-Object { $_ -isnot [System.Collections.IDictionary] }).Count) {
        throw (New-D365Error -Status 'failed' -Message 'A field map could not be read. No fields are shown for it.')
    }
    $fields = foreach ($item in $items) {
        $code = [string]$item['syncDirection']
        $direction = $script:Direction.ContainsKey($code) ? $script:Direction[$code] : "code $(Get-SafeText -Text $code -MaxLength 10) (not documented)"
        ConvertTo-DualWriteField -Item $item -FinanceOperations ([string]$item['sourceField']) -Dataverse ([string]$item['destinationField']) `
            -Direction $direction -Code $code -ShowValuesFor $ShowValuesFor
    }
    return @($fields)
}

function ConvertFrom-DualWriteRuntime {
    <#
    .SYNOPSIS
        The map ID and the fields from Dataverse to F&O of one runtime setup (msdyn_unsecure of
        msdyn_dualwriteruntimeconfigs). Only ProjectId, the entity names and FieldMappings are used. Sends nothing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Setup, [string]$ShowValuesFor)
    try { $json = ConvertFrom-JsonText -Json $Setup -ExactNumbers } catch { $json = $null }
    $valid = $json -is [System.Collections.IDictionary] -and $json.Contains('ProjectId') -and $json.Contains('FieldMappings') -and
    $json['FieldMappings'] -is [System.Collections.IList] -and @($json['FieldMappings'] | Where-Object { $_ -isnot [System.Collections.IDictionary] }).Count -eq 0
    if (-not $valid) { throw (New-D365Error -Status 'failed' -Message 'A Dataverse dual-write setup could not be read.') }
    $fields = foreach ($item in @($json['FieldMappings'])) {
        # In this setup, the source is the Dataverse column and the destination is the F&O field.
        ConvertTo-DualWriteField -Item $item -FinanceOperations ([string]$item['destinationField']) -Dataverse ([string]$item['sourceField']) `
            -Direction 'Dataverse to F&O' -Code 'dataverse' -ShowValuesFor $ShowValuesFor
    }
    return [pscustomobject]@{
        ProjectId = [string]$json['ProjectId']
        Dataverse = Get-SafeText -Text ([string]$json['SourceEntityName']) -MaxLength 120
        FinanceOperations = Get-SafeText -Text ([string]$json['DestinationEntityName']) -MaxLength 120
        Fields = @($fields)
    }
}

function Merge-DualWriteField {
    # The fields of both directions, one row per field pair. A pair in both lists keeps the F&O direction, and its
    # signature includes the Dataverse side, so a comparison sees changes on either side.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyCollection()][object[]]$FinanceOperations = @(), [AllowEmptyCollection()][object[]]$Dataverse = @())
    $byKey = [ordered]@{}
    foreach ($field in $FinanceOperations) { $byKey[$field.Key] = $field }
    foreach ($field in $Dataverse) {
        if (-not $byKey.Contains($field.Key)) { $byKey[$field.Key] = $field; continue }
        $known = $byKey[$field.Key]
        $direction = $known.Direction -eq 'both ways' ? 'both ways' : "$($known.Direction); also Dataverse to F&O"
        $byKey[$field.Key] = [pscustomobject]@{
            Key = $known.Key; Direction = $direction; Transform = $known.Transform
            Values = @($known.Values); Signature = "$($known.Signature)||$($field.Signature)"
        }
    }
    return @($byKey.Values)
}

function Read-DualWriteRuntime {
    # The runtime setups of the Dataverse side, by map ID. Never requests msdyn_secure.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$ShowValuesFor)
    $read = Read-D365Table -Session $Session -Entity 'msdyn_dualwriteruntimeconfigs' -Select $script:RuntimeFields -Top 500
    $byProject = @{}
    $duplicates = @{}
    $unreadable = 0
    foreach ($row in @($read.Rows)) {
        try { $setup = ConvertFrom-DualWriteRuntime -Setup ([string]$row['msdyn_unsecure']) -ShowValuesFor $ShowValuesFor }
        catch { $unreadable++; continue }
        $setup | Add-Member -NotePropertyName FinanceOperationsLabel -NotePropertyValue (Get-SafeText -Text ([string]$row['msdyn_externalentityname']) -MaxLength 120)
        $setup | Add-Member -NotePropertyName DataverseTable -NotePropertyValue (Get-SafeText -Text ([string]$row['msdyn_internalentityname']) -MaxLength 120)
        # statecode 0 is Active. An inactive setup doesn't run, so its fields are never merged.
        $setup | Add-Member -NotePropertyName Active -NotePropertyValue ([string]$row['statecode'] -eq '0')
        # Two setups for one map are never merged or chosen between.
        if ($byProject.ContainsKey($setup.ProjectId)) { $duplicates[$setup.ProjectId] = $true }
        $byProject[$setup.ProjectId] = $setup
    }
    return [pscustomobject]@{ ByProject = $byProject; Duplicates = $duplicates; HasMore = $read.HasMore; Unreadable = $unreadable }
}

function Split-DualWriteMapName {
    # 'Customers V3 <-> contacts', as the results name a map, gives both names. Any other text gives nothing.
    # An F&O entity can have several maps, and so can a Dataverse table, so one name isn't always enough.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Table)
    $found = [regex]::Match($Table, '\A(?<fo>.+?) <-> (?<dataverse>.+)\z')
    if (-not $found.Success) { return $null }
    return [pscustomobject]@{ FinanceOperations = $found.Groups['fo'].Value.Trim(); Dataverse = $found.Groups['dataverse'].Value.Trim() }
}

function Read-DualWriteFieldMap {
    # The write and delete rows of the one map that matches -Table, from one environment.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table)
    $read = Read-D365Table -Session $Session -Entity 'DualWriteProjectConfigurations' -Select $script:FieldMapFields -Top 1000 `
        -OrderBy 'InternalEntityName' -AllCompanies
    $pair = Split-DualWriteMapName -Table $Table
    if ($pair) {
        $rows = @($read.Rows | Where-Object {
                "$($_['InternalEntityName'])" -ieq $pair.FinanceOperations -and "$($_['ExternalEntityName'])" -ieq $pair.Dataverse })
    } else {
        $rows = @($read.Rows | Where-Object { "$($_['InternalEntityName'])" -like "*$Table*" -or "$($_['ExternalEntityName'])" -like "*$Table*" })
        $exact = @($rows | Where-Object { "$($_['InternalEntityName'])" -ieq $Table -or "$($_['ExternalEntityName'])" -ieq $Table })
        if ($exact.Count) { $rows = $exact }
    }
    $names = @($rows | ForEach-Object { "$(Get-SafeText -Text ([string]$_['InternalEntityName']) -MaxLength 120) <-> $(Get-SafeText -Text ([string]$_['ExternalEntityName']) -MaxLength 120)" } | Sort-Object -Unique)
    if ($names.Count -eq 0) {
        $more = $read.HasMore ? ' The list of maps was cut at 1,000 rows.' : ''
        throw (New-D365Error -Status 'not-found' -Message "No dual-write map in F&O matches '$Table'.$more")
    }
    if ($names.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message "Several maps match '$Table': $($names -join '; '). Give one of them as it is shown here, with both names.")
    }
    $writes = @($rows | Where-Object { "$($_['ProjectName'])" -notlike '*_del' })
    $deletes = @($rows | Where-Object { "$($_['ProjectName'])" -like '*_del' })
    if ($writes.Count -ne 1 -or $deletes.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message "F&O has $($writes.Count) write rows and $($deletes.Count) delete rows for $($names[0]). They aren't compared or guessed.")
    }
    return [pscustomobject]@{ Name = $names[0]; Write = $writes[0]; Delete = $(if ($deletes.Count) { $deletes[0] } else { $null }) }
}

function Find-DualWriteRuntimeMap {
    # A map that only the Dataverse side knows: the runtime setups whose names match -Table.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][pscustomobject]$Runtime, [Parameter(Mandatory)][string]$Table)
    $pair = Split-DualWriteMapName -Table $Table
    $found = foreach ($setup in $Runtime.ByProject.Values) {
        $names = @($setup.FinanceOperationsLabel, $setup.FinanceOperations, $setup.Dataverse, $setup.DataverseTable)
        if ($pair) {
            if (($setup.FinanceOperationsLabel -ieq $pair.FinanceOperations -or $setup.FinanceOperations -ieq $pair.FinanceOperations) -and
                ($setup.Dataverse -ieq $pair.Dataverse -or $setup.DataverseTable -ieq $pair.Dataverse)) { $setup }
        } elseif (@($names | Where-Object { $_ -and $_ -like "*$Table*" }).Count) { $setup }
    }
    return @($found)
}

function Get-DualWriteFieldSet {
    # The fields of one map in one environment: F&O's field map, merged with the Dataverse runtime setup.
    # The Dataverse side is a part: if it can't be read, the F&O fields are still shown, with "not read".
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][string]$Table, [string]$Field,
        [System.Collections.Specialized.OrderedDictionary]$Result
    )
    $set = [ordered]@{
        Name = ''; Environment = ''; Fields = @(); DeleteFields = ''; DataverseSide = 'not read'
        Notes = [System.Collections.Generic.List[string]]::new()
    }
    $map = $null
    $foError = $null
    $session = if ($Result) { Open-DualWriteSession -Config $Config -Environment $Environment -System FinanceOperations -Result $Result }
    else { New-D365DataSession -Config $Config -Environment $Environment -System FinanceOperations }
    $set.Environment = "$($session.Environment) ($($session.Type))"
    try {
        try { $map = Read-DualWriteFieldMap -Session $session -Table $Table }
        catch { if ((Get-D365ErrorStatus -ErrorRecord $_) -eq 'not-found') { $foError = $_ } else { throw } }
    } finally { Remove-D365DataSession -Session $session }

    $runtime = $null
    $dataverse = $null
    try {
        $dataverse = if ($Result) { Open-DualWriteSession -Config $Config -Environment $Environment -System Dataverse -Result $Result }
        else { New-D365DataSession -Config $Config -Environment $Environment -System Dataverse }
        $runtime = Read-DualWriteRuntime -Session $dataverse -ShowValuesFor $Field
    } catch {
        $set.DataverseSide = "not read: $(Get-D365ErrorStatus -ErrorRecord $_), $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)"
    } finally {
        if ($dataverse) { Remove-D365DataSession -Session $dataverse }
    }
    $runtimeNote = if ($runtime -and ($runtime.HasMore -or $runtime.Unreadable)) {
        " $(if ($runtime.HasMore) { 'Only the first 500 Dataverse setups were read.' }) $(if ($runtime.Unreadable) { "$($runtime.Unreadable) Dataverse setups couldn't be read." })".TrimEnd()
    } else { '' }

    if ($map) {
        $set.Name = $map.Name
        $foFields = ConvertFrom-DualWriteFieldMap -FieldMap ([string]$map.Write['FieldMap']) -ShowValuesFor $Field
        $set.DeleteFields = if ($map.Delete) { "$(@(ConvertFrom-DualWriteFieldMap -FieldMap ([string]$map.Delete['FieldMap'])).Count) fields" } else { 'no delete row' }
        $dataverseFields = @()
        if ($runtime) {
            $projectId = [string]$map.Write['ProjectName']
            $setup = $runtime.ByProject[$projectId]
            if ($runtime.Duplicates.ContainsKey($projectId)) {
                $set.DataverseSide = 'not read: Dataverse has several setups for this map. They aren''t merged or chosen between.'
            } elseif ($setup -and -not $setup.Active) {
                $set.DataverseSide = "not used: the Dataverse setup of this map is inactive, so its $(@($setup.Fields).Count) fields from Dataverse to F&O aren't shown."
            } elseif ($setup) {
                $dataverseFields = @($setup.Fields)
                $set.DataverseSide = "read: $($dataverseFields.Count) fields from Dataverse to F&O"
            } else {
                $set.DataverseSide = "no Dataverse to F&O setup found for this map: it may run only from F&O.$runtimeNote"
            }
        }
        $set.Fields = Merge-DualWriteField -FinanceOperations @($foFields) -Dataverse $dataverseFields
        return [pscustomobject]$set
    }

    # F&O has no row for this text. A map that runs only from Dataverse to F&O is only on the Dataverse side.
    if (-not $runtime) {
        throw (New-D365Error -Status 'not-found' -Message "$($foError.Exception.Message) The Dataverse side wasn't read: $($set.DataverseSide)")
    }
    $found = @(Find-DualWriteRuntimeMap -Runtime $runtime -Table $Table)
    if ($found.Count -eq 0) { throw (New-D365Error -Status 'not-found' -Message "$($foError.Exception.Message) Dataverse has no setup that matches either.$runtimeNote") }
    if ($found.Count -gt 1) {
        $names = @($found | ForEach-Object { "$($_.FinanceOperations) <-> $($_.Dataverse)" } | Sort-Object -Unique)
        throw (New-D365Error -Status 'several-found' -Message "F&O has no map for '$Table', and several Dataverse setups match: $($names -join '; '). Give one of them with both names.")
    }
    $set.Name = "$($found[0].FinanceOperations) <-> $($found[0].Dataverse)"
    $set.DeleteFields = 'no F&O row'
    if ($runtime.Duplicates.ContainsKey($found[0].ProjectId)) {
        throw (New-D365Error -Status 'several-found' -Message "F&O has no map for '$Table', and Dataverse has several setups for $($set.Name). They aren't chosen between.")
    }
    $set.Fields = @($found[0].Fields)
    $set.DataverseSide = "read: $(@($found[0].Fields).Count) fields from Dataverse to F&O" + $(if (-not $found[0].Active) { ' (this Dataverse setup is inactive)' } else { '' })
    $set.Notes.Add('F&O has no row for this map, so only the Dataverse to F&O side is shown. The map may run only in that direction, or it may be stopped in F&O.')
    return [pscustomobject]$set
}

function Get-D365DualWriteField {
    <#
    .SYNOPSIS
        The field mapping of one dual-write map in both directions, or its differences to another environment.
        Read-only.
    .DESCRIPTION
        Query keys: Table (the F&O entity or Dataverse table, a part of the name that matches one map, or both
        names as the results show them, such as Customers V3 <-> accounts), Field (a field whose transform values
        are shown), CompareWith (another environment of the project). F&O's field map has the fields from F&O to
        Dataverse and both ways. The Dataverse runtime setup has the fields from Dataverse to F&O. Without Field,
        only transform types and counts are shown, because default values and value maps are client setup.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [hashtable]$Query = @{})
    $result = New-DualWriteResult -Environment $Environment
    $result.Map = ''
    $result.CompareWith = ''
    $result.DeleteFields = ''
    $result.DataverseSide = 'not read'
    try {
        $table = [string]$Query['Table']
        if (-not $table) { throw (New-D365Error -Status 'config-error' -Message 'Give the map: the F&O entity or Dataverse table name. Nothing was sent.') }
        $pair = Split-DualWriteMapName -Table $table
        foreach ($text in $(if ($pair) { $pair.FinanceOperations, $pair.Dataverse } else { $table })) {
            if (-not $text) { throw (New-D365Error -Status 'config-error' -Message 'Give both names of the map, as in Customers V3 <-> accounts. Nothing was sent.') }
            Assert-TableText -Table $text
        }
        $field = [string]$Query['Field']
        if ($field -and $field -notmatch '\A[A-Za-z0-9_.@]{1,150}\z') {
            throw (New-D365Error -Status 'config-error' -Message 'Give the field as its F&O or Dataverse name. Nothing was sent.')
        }
        $here = Get-DualWriteFieldSet -Config $Config -Environment $Environment -Table $table -Field $field -Result $result
        $result.Map = $here.Name
        $result.DeleteFields = $here.DeleteFields
        $result.DataverseSide = $here.DataverseSide
        $notes = [System.Collections.Generic.List[string]]::new()
        foreach ($note in $here.Notes) { $notes.Add($note) }
        if (-not $Query['CompareWith']) {
            $result.Rows = @($here.Fields | ForEach-Object { [pscustomobject]@{ Field = $_.Key; Direction = $_.Direction; Transform = $_.Transform; Values = $_.Values } })
            $notes.Add('F&O has the fields from F&O to Dataverse and both ways; Dataverse has the fields from Dataverse to F&O. (none) means that a value is set without a field on that side, such as a default value. Transform values are shown only for -Field.')
        } else {
            $otherName = [string]$Query['CompareWith']
            $there = Get-DualWriteFieldSet -Config $Config -Environment $otherName -Table $table -Field $field
            $result.CompareWith = $there.Environment
            $result.OtherDataverseSide = $there.DataverseSide
            if ($there.Name -ne $here.Name) {
                throw (New-D365Error -Status 'several-found' -Message "'$table' matches $($here.Name) here and $($there.Name) there. Give the exact name.")
            }
            $hereByKey = @{}; foreach ($item in $here.Fields) { $hereByKey[$item.Key] = $item }
            $thereByKey = @{}; foreach ($item in $there.Fields) { $thereByKey[$item.Key] = $item }
            $rows = foreach ($key in @(@($hereByKey.Keys) + @($thereByKey.Keys) | Sort-Object -Unique)) {
                $a = $hereByKey[$key]; $b = $thereByKey[$key]
                if ($a -and $b -and $a.Signature -ceq $b.Signature) { continue }
                $difference = if (-not $a) { 'only in the other environment' } elseif (-not $b) { 'only here' }
                elseif ($a.Direction -ne $b.Direction) { "direction: $($a.Direction) here, $($b.Direction) there" }
                else { 'transform values differ' }
                [pscustomobject]@{
                    Field = $key; Difference = $difference
                    Here = $(if ($a) { "$($a.Direction); $($a.Transform)" } else { 'missing' })
                    There = $(if ($b) { "$($b.Direction); $($b.Transform)" } else { 'missing' })
                    Values = @(if ($a -and $a.Values.Count) { $a.Values | ForEach-Object { "here: $_" } }) + @(if ($b -and $b.Values.Count) { $b.Values | ForEach-Object { "there: $_" } })
                }
            }
            $result.Rows = @($rows)
            $notes.Add("Only fields that differ are listed: $(@($here.Fields).Count) fields here, $(@($there.Fields).Count) there. The order of value map entries is ignored. Transform values are shown only for -Field. The delete rows weren't compared.")
            if ($here.DataverseSide -notlike 'read:*' -or $there.DataverseSide -notlike 'read:*') {
                $notes.Add('The fields from Dataverse to F&O were read on only one side or neither, so differences there can be missing or wrong: see DataverseSide and OtherDataverseSide.')
            }
        }
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'Get-D365DualWriteMap', 'Get-D365DualWriteTemplate', 'Get-D365DualWriteError', 'Get-D365DualWriteField',
'ConvertFrom-DualWriteFieldMap', 'ConvertFrom-DualWriteRuntime'
