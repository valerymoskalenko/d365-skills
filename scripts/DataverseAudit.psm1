#Requires -Version 7.4
<#
    DataverseAudit - reads the Dataverse audit history for the data-read skill. Read-only.

    The audit table always sends changedata, the old and new values of every changed column, even when it isn't in
    $select. Values can be personal data. So this module shows only the names of changed columns, and old and new
    values only for the columns that the caller names. All requests go through Read-D365Table
    (DataverseFlow.psm1) and Invoke-D365DataRead (D365Skills.psm1). Import D365Skills, DataRead and DataverseFlow first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:PlainName = '\A[A-Za-z0-9_]{1,128}\z'
$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
$script:AuditFields = @(
    'createdon', 'operation', 'action', '_userid_value', '_callinguserid_value', 'objecttypecode', '_objectid_value', 'changedata'
)
$script:EmptyNote = 'No audit rows are visible here. Auditing may be off for the environment, the table or the column, ' +
'old rows may have been deleted, or this account may not be able to read them. This doesn''t prove that nobody ' +
'changed it.'

function ConvertFrom-AuditChange {
    <#
    .SYNOPSIS
        The changed columns of one audit row, and old and new values only for the named columns. Sends nothing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][AllowEmptyString()][string]$ChangeData, [string[]]$Column = @())
    $unreadable = [pscustomobject]@{ Changed = 'not shown: the audit row has no readable change list'; Values = @() }
    if (-not $ChangeData) { return $unreadable }
    try { $document = [System.Text.Json.JsonDocument]::Parse($ChangeData) } catch { return $unreadable }
    try {
        $list = [System.Text.Json.JsonElement]::new()
        if ($document.RootElement.ValueKind -ne 'Object' -or
            -not $document.RootElement.TryGetProperty('changedAttributes', [ref]$list) -or $list.ValueKind -ne 'Array') {
            return $unreadable
        }
        $text = {
            param($Item, [string]$Name)
            $value = [System.Text.Json.JsonElement]::new()
            if (-not $Item.TryGetProperty($Name, [ref]$value)) { return $null }
            switch ($value.ValueKind) {
                'String' { return $value.GetString() }
                'Null' { return $null }
                default { return $value.GetRawText() }
            }
        }
        $names = [System.Collections.Generic.List[string]]::new()
        $values = [System.Collections.Generic.List[string]]::new()
        foreach ($item in $list.EnumerateArray()) {
            if ($item.ValueKind -ne 'Object') { continue }
            $name = & $text $item 'logicalName'
            if ($name -notmatch $script:PlainName) { continue }
            $names.Add($name)
            if ($Column -notcontains $name) { continue }
            $show = {
                # $Value has no type: [string] would turn "no value" into an empty text.
                param($Value, [string]$Label)
                if ($null -eq $Value -and -not $Label) { return '(empty)' }
                if ($Label) { return "$Label ($Value)" }
                return $Value
            }
            $old = & $show (& $text $item 'oldValue') (& $text $item 'oldName')
            $new = & $show (& $text $item 'newValue') (& $text $item 'newName')
            $values.Add((Get-SafeText -Text "${name}: $old -> $new" -MaxLength 300))
        }
        return [pscustomobject]@{ Changed = $(if ($names.Count) { $names -join ', ' } else { '(none listed)' }); Values = $values.ToArray() }
    } finally { $document.Dispose() }
}

function Get-RowValue {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Row, [Parameter(Mandatory)][string]$Name, [int]$MaxLength = 120)
    if (-not $Row.ContainsKey($Name) -or $null -eq $Row[$Name]) { return '' }
    return Get-SafeText -Text ([string]$Row[$Name]) -MaxLength $MaxLength
}

function ConvertTo-AuditRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Row, [string[]]$Column = @())
    $change = ConvertFrom-AuditChange -ChangeData ([string]$Row['changedata']) -Column $Column
    $label = { param([string]$Name) $text = Get-RowValue -Row $Row -Name "$Name@label"; if ($text) { $text } else { Get-RowValue -Row $Row -Name $Name } }
    $record = Get-RowValue -Row $Row -Name '_objectid_value'
    return [pscustomobject]@{
        Date = Get-RowValue -Row $Row -Name 'createdon'
        Operation = & $label 'operation'
        Action = & $label 'action'
        By = & $label '_userid_value'
        OnBehalfOf = Get-RowValue -Row $Row -Name '_callinguserid_value@label'
        Table = Get-RowValue -Row $Row -Name 'objecttypecode' -MaxLength 128
        Record = $record -match $script:GuidPattern ? $record : ''
        Changed = $change.Changed
        Values = $change.Values
    }
}

function New-AuditResult {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Environment)
    return [ordered]@{
        Environment = $Environment; Type = ''; Host = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Rows = @(); HasMore = $false; Total = 'not counted'
    }
}

function Open-AuditSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result
    )
    $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
    $Result.Environment = $session.Environment
    $Result.Type = $session.Type
    $Result.Host = $session.Host
    $Result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
    return $session
}

function Get-AuditSetting {
    # Whether auditing is on for the environment, and how long rows are kept. Never fails the whole read.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    try {
        $read = Read-D365Table -Session $Session -Entity 'organizations' -Select 'isauditenabled', 'auditretentionperiodv2' -Top 1
        if (@($read.Rows).Count -ne 1) { return 'unknown' }
        $row = @($read.Rows)[0]
        $state = $row['isauditenabled'] -eq $true ? 'on for the environment' : 'off for the environment'
        $days = [string]$row['auditretentionperiodv2']
        $kept = if ($days -match '\A[1-9][0-9]{0,5}\z') { ", kept for $days days" } elseif ($days -eq '-1') { ', kept without a time limit' } else { '' }
        return "$state$kept. Tables and columns have their own audit setting"
    } catch {
        return "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)"
    }
}

function Get-D365RecordHistory {
    <#
    .SYNOPSIS
        The audit history of one Dataverse record, newest first. Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Id (the record's ID), Table (logical name, to check the rows), Column (columns whose old and new
        values are shown), Top (1 to 50). Without Column, only the names of changed columns are shown.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-AuditResult -Environment $Environment
    $result.Auditing = 'not read'
    $session = $null
    try {
        $id = [string]$Query['Id']
        if ($id -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'config-error' -Message 'Give the record ID (a GUID). Nothing was sent.') }
        $table = [string]$Query['Table']
        if ($table -and $table -notmatch $script:PlainName) {
            throw (New-D365Error -Status 'config-error' -Message 'Give the table as its logical name, such as account. Nothing was sent.')
        }
        $columns = @($Query['Column'] | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
        foreach ($column in $columns) {
            if ($column -notmatch $script:PlainName) {
                throw (New-D365Error -Status 'config-error' -Message "'$(Get-SafeText -Text $column)' isn't a column name. Nothing was sent.")
            }
        }
        $top = $Query.ContainsKey('Top') ? [int]$Query['Top'] : 20
        if ($top -lt 1 -or $top -gt 50) { throw (New-D365Error -Status 'config-error' -Message 'Top must be 1 to 50. Nothing was sent.') }

        $session = Open-AuditSession -Config $Config -Environment $Environment -Result $result
        $read = Read-D365Table -Session $session -Entity 'audits' -Select $script:AuditFields -Top $top -Count `
            -Where @("_objectid_value eq guid:$id") -OrderBy 'createdon desc'
        $rows = @($read.Rows | Where-Object { -not $table -or [string]$_['objecttypecode'] -eq $table })
        $result.Rows = @($rows | ForEach-Object { ConvertTo-AuditRow -Row $_ -Column $columns })
        $result.HasMore = $read.HasMore
        $result.Total = $read.Total
        $result.Auditing = Get-AuditSetting -Session $session
        $readCount = @($read.Rows).Count
        if ($result.Rows.Count -eq 0 -and $readCount -gt 0) {
            # The rows exist, but -Table left them all out. That isn't "no audit rows".
            $otherTables = @($read.Rows | ForEach-Object { Get-SafeText -Text ([string]$_['objecttypecode']) -MaxLength 128 } |
                    Sort-Object -Unique | Select-Object -First 5) -join ', '
            $result.Note = "$readCount audit rows were read for this ID, but none is for the table '$table': they are for $otherTables. " +
            'Give the logical name of the table, such as account, or leave the table out.'
        } elseif ($result.Rows.Count -eq 0) { $result.Note = $script:EmptyNote }
        else {
            $result.Note = 'A row under a person''s name can be a form edit, an import, a flow, a plug-in or an integration. ' +
            'OnBehalfOf shows another identity that acted for them. Check the mechanism before you name a person.'
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-D365UserChange {
    <#
    .SYNOPSIS
        The changes that one user made in a time window of up to one day, counted by table. Read-only.
    .DESCRIPTION
        Shows whether a change was part of a bulk operation, such as an import. Query keys: User (the systemuserid),
        From and To (UTC, yyyy-MM-ddTHH:mm:ssZ), Top (rows to show, 1 to 50). Values are never shown.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-AuditResult -Environment $Environment
    $result.ByTable = @()
    $session = $null
    try {
        $user = [string]$Query['User']
        if ($user -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'config-error' -Message 'Give the user as a systemuserid (a GUID). Nothing was sent.') }
        $times = foreach ($key in 'From', 'To') {
            $time = [datetime]::MinValue
            if (-not [datetime]::TryParseExact([string]$Query[$key], "yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture,
                    [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$time)) {
                throw (New-D365Error -Status 'config-error' -Message "$key must be a UTC time, such as 2026-01-31T10:00:00Z. Nothing was sent.")
            }
            $time
        }
        if ($times[1] -le $times[0] -or ($times[1] - $times[0]).TotalHours -gt 24) {
            throw (New-D365Error -Status 'config-error' -Message 'To must be after From, and the window can be up to one day. Nothing was sent.')
        }
        $top = $Query.ContainsKey('Top') ? [int]$Query['Top'] : 20
        if ($top -lt 1 -or $top -gt 50) { throw (New-D365Error -Status 'config-error' -Message 'Top must be 1 to 50. Nothing was sent.') }

        $session = Open-AuditSession -Config $Config -Environment $Environment -Result $result
        $read = Read-D365Table -Session $session -Entity 'audits' -Select $script:AuditFields -Top 1000 -Count `
            -Where @("_userid_value eq guid:$user", "createdon ge datetime:$($Query['From'])", "createdon le datetime:$($Query['To'])") `
            -OrderBy 'createdon desc'
        $rows = @($read.Rows | ForEach-Object { ConvertTo-AuditRow -Row $_ })
        $result.ByTable = @($rows | Group-Object -Property { "$($_.Table) $($_.Operation)" } | Sort-Object -Property Name |
                ForEach-Object { "$($_.Name): $($_.Count)" })
        $result.Rows = @($rows | Select-Object -First $top)
        # Also when only the first rows are shown: the counts by table are complete, but the rows aren't.
        $result.HasMore = $read.HasMore -or $rows.Count -gt $top
        $result.Total = $read.Total
        $result.Note = if ($rows.Count -eq 0) { $script:EmptyNote }
        elseif ($read.HasMore) { 'More than 1,000 rows: the counts by table are only for the newest 1,000.' }
        else { 'Many records at the same second usually mean a bulk operation, such as an import or a flow.' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'ConvertFrom-AuditChange', 'Get-D365RecordHistory', 'Get-D365UserChange'
