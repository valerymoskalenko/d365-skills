#Requires -Version 7.4
<#
    DataverseTable - describes one Dataverse table for the data-read skill: its columns, choices, keys,
    relationships, forms, views and apps, where one column is used, and rows with columns of linked tables. Read-only.

    Table definitions come from Invoke-D365MetadataRead and Invoke-D365DesignRead, rows of design tables (forms, views,
    apps, rules, flows, plug-in steps) from Read-D365Table, and linked rows from Invoke-D365LinkedRead. All of them are
    in D365Skills.psm1 and send only GET requests to addresses that Microsoft documents:
    https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query-metadata-web-api
    https://learn.microsoft.com/power-apps/developer/model-driven-apps/open-forms-views-dialogs-reports-url (links)

    Definitions of forms, views, rules and flows are read inside this module to find names. They are never returned.
    Import D365Skills, DataRead, DataverseFlow and DataverseColumn first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:LogicalName = '\A[a-z][a-z0-9_]{0,63}\z'
$script:ODataName = '\A[A-Za-z_][A-Za-z0-9_]{0,127}\z'
$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
$script:LabelSuffix = '@OData.Community.Display.V1.FormattedValue'
$script:Parts = @('Columns', 'Choices', 'Keys', 'Relationships', 'Forms', 'Views', 'Apps')
$script:LookupTypes = @('Lookup', 'Customer', 'Owner')
$script:MaxCompared = 20   # forms, and views, that are compared with their unpublished copy: one request each
$script:MaxOptions = 200   # values of one choice that are shown
$script:MaxGroups = 200    # groups of a count that are shown
$script:ChoiceKinds = [ordered]@{
    Picklist = @{ Read = 'Choices'; Kind = 'Choice' }
    MultiSelectPicklist = @{ Read = 'MultiChoices'; Kind = 'Choices (several values)' }
    State = @{ Read = 'States'; Kind = 'Status' }
    Status = @{ Read = 'Statuses'; Kind = 'Status reason' }
    Boolean = @{ Read = 'YesNo'; Kind = 'Yes/No' }
}
# https://learn.microsoft.com/dotnet/api/microsoft.crm.sdk.savedqueryquerytype
$script:ViewKinds = @{ '0' = 'Public view'; '1' = 'Advanced find'; '2' = 'Associated'; '4' = 'Quick find'; '64' = 'Lookup' }
$script:PublishedNote = 'Forms and views are the published version: what users see. A change that was saved but not ' +
'published is not in it. "Unpublished: yes" means that the saved definition differs from the published one.'
$script:UsageNotChecked = @(
    'Scripts in web resources, ribbon commands and custom pages: their code is not searched here'
    'Canvas apps, Power BI, reports, charts, dashboards and code that reads the column through the API'
    'Classic workflows, actions and business process flows; flows outside solutions; flows that name the column only through a variable'
    'Plug-in code, plug-in steps on other messages than Update or for all tables, and step images'
    'Other columns that use it: calculated, rollup and formula columns, and column mappings'
    'A solution that holds the whole table with all its columns does not list the column itself'
)

function Get-DesignLabel {
    # The user's label of a definition, or ''.
    [CmdletBinding()]
    [OutputType([string])]
    param($Label, [int]$MaxLength = 100)
    if ($Label -isnot [System.Collections.IDictionary]) { return '' }
    $local = $Label['UserLocalizedLabel']
    if ($local -is [System.Collections.IDictionary] -and $local['Label']) { return Get-SafeText -Text ([string]$local['Label']) -MaxLength $MaxLength }
    foreach ($other in @($Label['LocalizedLabels'])) {
        if ($other -is [System.Collections.IDictionary] -and $other['Label']) { return Get-SafeText -Text ([string]$other['Label']) -MaxLength $MaxLength }
    }
    return ''
}

function ConvertTo-DesignXml {
    # An XML document from text, without a DTD or external references. $null if it can't be read. Sends nothing.
    # The same as ConvertTo-SafeXml in DataverseColumn.psm1, which that module doesn't export.
    [CmdletBinding()]
    [OutputType([System.Xml.XmlDocument])]
    param([AllowEmptyString()][string]$Text)
    if (-not $Text) { return $null }
    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $document = [System.Xml.XmlDocument]::new()
    $document.XmlResolver = $null
    try {
        $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($Text), $settings)
        try { $document.Load($reader) } finally { $reader.Dispose() }
    } catch { return $null }
    return $document
}

function Get-AnswerList {
    # The list of an answer. A missing list is an error, never an empty list. Assign the result to a variable.
    [CmdletBinding()]
    param($Answer, [Parameter(Mandatory)][string]$What)
    if ($Answer -isnot [System.Collections.IDictionary] -or -not $Answer.Contains('value') -or $Answer['value'] -isnot [System.Collections.IList]) {
        throw (New-D365Error -Status 'failed' -Message "$What came back in an unexpected form. Nothing of it is shown.")
    }
    return , @($Answer['value'] | Where-Object { $_ -is [System.Collections.IDictionary] })
}

function Get-RowValue {
    # A value of a row from Read-D365Table as safe text: its label if the service sent one.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Row, [Parameter(Mandatory)][string]$Name, [int]$MaxLength = 150, [switch]$NoLabel)
    $value = if (-not $NoLabel -and $Row["$Name@label"]) { $Row["$Name@label"] } else { $Row[$Name] }
    if ($null -eq $value) { return '' }
    return Get-SafeText -Text ([string]$value) -MaxLength $MaxLength
}

function Get-ColumnType {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Column)
    $name = $Column['AttributeTypeName'] -is [System.Collections.IDictionary] ? [string]$Column['AttributeTypeName']['Value'] : ''
    $found = [regex]::Match($name, '\A([A-Za-z]{1,40})Type\z')
    if ($found.Success) { return $found.Groups[1].Value }
    return Get-SafeText -Text ([string]$Column['AttributeType']) -MaxLength 40
}

function Get-TableBase {
    # The definition of the table, and its columns when asked. Throws with a status.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [switch]$WithColumns)
    $definition = Invoke-D365MetadataRead -Session $Session -Table $Table -Part Table -Select 'LogicalName', 'SchemaName', 'DisplayName', 'EntitySetName',
    'PrimaryIdAttribute', 'PrimaryNameAttribute', 'IsAuditEnabled', 'OwnershipType', 'IsCustomEntity', 'IsManaged', 'MetadataId'
    if ($definition -isnot [System.Collections.IDictionary] -or [string]$definition['LogicalName'] -cne $Table -or
        [string]$definition['EntitySetName'] -notmatch $script:ODataName) {
        throw (New-D365Error -Status 'failed' -Message "The definition of the table $Table came back in an unexpected form. Nothing is shown.")
    }
    $columns = @()
    if ($WithColumns) { $columns = Get-TableColumn -Session $Session -Table $Table }
    return [pscustomobject]@{ Definition = $definition; Columns = $columns }
}

function Get-TableColumn {
    # The column definitions of a table. Assign the result to a variable.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table)
    $answer = Invoke-D365MetadataRead -Session $Session -Table $Table -Part Attributes -Select 'LogicalName', 'AttributeType', 'AttributeTypeName',
    'AttributeOf', 'RequiredLevel', 'IsAuditEnabled', 'IsCustomAttribute', 'DisplayName', 'MetadataId'
    return Get-AnswerList -Answer $answer -What "The columns of the table $Table"
}

function Get-ColumnNameMap {
    # The names that a query can use for the columns of a table. A lookup is read as _<name>_value.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][object[]]$Columns = @())
    $names = [System.Collections.Generic.List[string]]::new()
    $lookups = [System.Collections.Generic.List[string]]::new()
    foreach ($column in $Columns) {
        $name = [string]$column['LogicalName']
        if ($name -cnotmatch $script:LogicalName -or $column['AttributeOf']) { continue }
        if ((Get-ColumnType -Column $column) -in $script:LookupTypes) { $lookups.Add($name); $names.Add("_${name}_value") } else { $names.Add($name) }
    }
    return [pscustomobject]@{ Names = $names; Lookups = $lookups }
}

function Get-SimilarName {
    # Up to 8 names that contain the text, as a sentence. '' if there are none.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][string[]]$Names = @(), [Parameter(Mandatory)][string]$Text)
    $found = @($Names | Where-Object { $_.Contains($Text, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 8)
    if ($found.Count -eq 0) { return '' }
    return " Similar names: $($found -join ', ')."
}

function Assert-ColumnName {
    # Stops with a clear message when a query names a column that the table doesn't have. Sends nothing.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][pscustomobject]$Map, [Parameter(Mandatory)][string]$Table,
        [AllowEmptyCollection()][object[]]$Links = @(), [switch]$Linked
    )
    if ($Map.Names -ccontains $Name) { return }
    $where = $Linked ? "The linked table $Table" : "The table $Table"
    $shown = Get-SafeText -Text $Name -MaxLength 80
    if ($Map.Lookups -ccontains $Name) {
        $link = @($Links | Where-Object { $_.Column -ceq $Name } | ForEach-Object Name) | Select-Object -First 1
        $expand = $link ? ", or read columns of the table that it points to with -Expand '${link}:<columns>'" : ''
        throw (New-D365Error -Status 'config-error' -Message "$shown is a lookup. Read its ID as _${shown}_value$expand. No rows were read.")
    }
    throw (New-D365Error -Status 'config-error' -Message (
            "$where has no column '$shown'. Use logical names in lowercase.$(Get-SimilarName -Names $Map.Names -Text $Name) No rows were read."))
}

function Get-LookupLink {
    # The lookups of a table: the navigation property that -Expand and a linked condition use, its column and its table.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table)
    $answer = Invoke-D365MetadataRead -Session $Session -Table $Table -Part ManyToOneRelationships -Select 'SchemaName', 'ReferencingAttribute',
    'ReferencedEntity', 'ReferencingEntityNavigationPropertyName', 'IsCustomRelationship'
    $list = Get-AnswerList -Answer $answer -What "The lookups of the table $Table"
    $links = foreach ($item in $list) {
        [pscustomobject]@{
            Name = [string]$item['ReferencingEntityNavigationPropertyName']; Column = [string]$item['ReferencingAttribute']
            Table = [string]$item['ReferencedEntity']; Relationship = [string]$item['SchemaName']; Custom = $item['IsCustomRelationship'] -eq $true
        }
    }
    return , @($links | Where-Object { $_.Name -match $script:ODataName -and $_.Table -cmatch $script:LogicalName })
}

function New-DesignResult {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Environment)
    return [ordered]@{ Environment = $Environment; Type = ''; Host = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = '' }
}

function Set-DesignSession {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result, [Parameter(Mandatory)][pscustomobject]$Session)
    $Result.Environment = $Session.Environment
    $Result.Type = $Session.Type
    $Result.Host = $Session.Host
    $Result.ReadAs = "$($Session.AccountAlias) ($($Session.Account))"
}

function Invoke-DesignPart {
    # Runs each part on its own. A part that fails becomes "not read: <reason>", never an empty list.
    # Returns the names of the parts that weren't read.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result,
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Parts
    )
    $failed = foreach ($name in @($Parts.get_Keys())) {
        try { $Result[$name] = & $Parts[$name] }
        catch { $Result[$name] = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 300)"; $name }
    }
    return @($failed)
}

function Get-OptionText {
    # "1 = Active; 2 = Inactive" from the options of a choice.
    [CmdletBinding()]
    [OutputType([string])]
    param($Options)
    $list = @(@($Options) | Where-Object { $_ -is [System.Collections.IDictionary] -and $null -ne $_['Value'] })
    $texts = @($list | Select-Object -First $script:MaxOptions | ForEach-Object {
            $state = $_.Contains('State') -and $null -ne $_['State'] ? " (status $($_['State']))" : ''
            "$($_['Value']) = $(Get-DesignLabel -Label $_['Label'])$state"
        })
    if ($list.Count -gt $script:MaxOptions) { $texts += "and $($list.Count - $script:MaxOptions) more" }
    return $texts -join '; '
}

function Get-ChoiceList {
    # One row for each choice column, with all its values and labels. One read for each kind of choice that the
    # columns have. A kind that can't be read gives "not read" in its rows.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [AllowEmptyCollection()][object[]]$Columns = @())
    $rows = foreach ($type in $script:ChoiceKinds.get_Keys()) {
        $ofType = @($Columns | Where-Object { -not $_['AttributeOf'] -and (Get-ColumnType -Column $_) -eq $type })
        if ($ofType.Count -eq 0) { continue }
        $kind = $script:ChoiceKinds[$type]
        $definitions = @{}
        $problem = ''
        try {
            $list = Get-AnswerList -Answer (Invoke-D365DesignRead -Session $Session -Read $kind.Read -Table $Table) -What "The $($kind.Kind) columns of $Table"
            foreach ($item in $list) { $definitions[[string]$item['LogicalName']] = $item }
        } catch { $problem = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)" }
        foreach ($column in $ofType) {
            $name = [string]$column['LogicalName']
            $row = [ordered]@{ Column = $name; Label = Get-DesignLabel -Label $column['DisplayName']; Kind = $kind.Kind; Global = ''; Values = $problem }
            if (-not $problem) {
                $definition = $definitions[$name]
                $set = $definition -is [System.Collections.IDictionary] ? $definition['OptionSet'] : $null
                $global = $definition -is [System.Collections.IDictionary] ? $definition['GlobalOptionSet'] : $null
                if ($set -isnot [System.Collections.IDictionary]) { $set = $global }
                if ($set -isnot [System.Collections.IDictionary]) { $row.Values = 'not read: the service sent no values for this column' }
                elseif ($type -eq 'Boolean') {
                    $row.Global = 'no'
                    $row.Values = "false = $(Get-DesignLabel -Label ($set['FalseOption'] -is [System.Collections.IDictionary] ? $set['FalseOption']['Label'] : $null)); " +
                    "true = $(Get-DesignLabel -Label ($set['TrueOption'] -is [System.Collections.IDictionary] ? $set['TrueOption']['Label'] : $null))"
                } else {
                    $options = @($set['Options']).Count -gt 0 -or $global -isnot [System.Collections.IDictionary] ? $set['Options'] : $global['Options']
                    $row.Global = $set['IsGlobal'] -eq $true ? "yes: $(Get-SafeText -Text ([string]$set['Name']) -MaxLength 100)" : 'no'
                    $row.Values = Get-OptionText -Options $options
                }
            }
            [pscustomobject]$row
        }
    }
    return , @($rows | Sort-Object Column)
}

function Get-ColumnList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [AllowEmptyCollection()][object[]]$Columns = @(),
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Gaps
    )
    $shown = @($Columns | Where-Object { -not $_['AttributeOf'] -and [string]$_['LogicalName'] -cmatch $script:LogicalName })
    $types = @($shown | ForEach-Object { Get-ColumnType -Column $_ })
    $extra = @{}
    $reads = [ordered]@{ TextLengths = 'String'; MemoLengths = 'Memo'; LookupTargets = $script:LookupTypes }
    foreach ($read in $reads.GetEnumerator()) {
        if (@($types | Where-Object { $_ -in $read.Value }).Count -eq 0) { continue }
        try {
            $list = Get-AnswerList -Answer (Invoke-D365DesignRead -Session $Session -Read $read.Key -Table $Table) -What "The $($read.Key) of $Table"
            foreach ($item in $list) { $extra["$($read.Key):$($item['LogicalName'])"] = $item }
            $extra[$read.Key] = 'read'
        } catch { $Gaps.Add("$($read.Key) ($(Get-D365ErrorStatus -ErrorRecord $_))") }
    }
    $rows = foreach ($column in $shown) {
        $name = [string]$column['LogicalName']
        $type = Get-ColumnType -Column $column
        $lengthRead = $type -eq 'String' ? 'TextLengths' : ($type -eq 'Memo' ? 'MemoLengths' : '')
        $isLookup = $type -in $script:LookupTypes
        $level = $column['RequiredLevel'] -is [System.Collections.IDictionary] ? [string]$column['RequiredLevel']['Value'] : ''
        $audit = $column['IsAuditEnabled'] -is [System.Collections.IDictionary] ? $column['IsAuditEnabled']['Value'] : $null
        [pscustomobject]@{
            Column = $name; Label = Get-DesignLabel -Label $column['DisplayName']; Type = $type
            MaxLength = if (-not $lengthRead) { '' } elseif (-not $extra.ContainsKey($lengthRead)) { 'not read' } else { [string]$extra["${lengthRead}:$name"]?['MaxLength'] }
            Required = $level -match '\A[A-Za-z]{1,40}\z' ? $level : 'unknown'
            Audit = $audit -eq $true ? 'on' : ($audit -eq $false ? 'off' : 'unknown')
            Custom = $column['IsCustomAttribute'] -eq $true ? 'yes' : 'no'
            Targets = if (-not $isLookup) { '' } elseif (-not $extra.ContainsKey('LookupTargets')) { 'not read' }
            else { @(@($extra["LookupTargets:$name"]?['Targets']) | Where-Object { [string]$_ -cmatch $script:LogicalName }) -join ', ' }
            ReadAs = $isLookup ? "_${name}_value" : $name
        }
    }
    return , @($rows | Sort-Object Column)
}

function Get-RelationshipList {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [string]$Column)
    $custom = { param($Item) $Item['IsCustomRelationship'] -eq $true ? 'yes' : 'no' }
    $text = { param($Item, [string]$Name) Get-SafeText -Text ([string]$Item[$Name]) -MaxLength 128 }
    $rows = @(
        foreach ($link in (Get-LookupLink -Session $Session -Table $Table)) {
            [pscustomobject]@{ Kind = 'Lookup (many-to-one)'; Name = $link.Relationship; Column = $link.Column; OtherTable = $link.Table; NavigationProperty = $link.Name; Custom = $link.Custom ? 'yes' : 'no' }
        }
        $answer = Invoke-D365MetadataRead -Session $Session -Table $Table -Part OneToManyRelationships -Select 'SchemaName', 'ReferencingAttribute',
        'ReferencingEntity', 'ReferencedEntityNavigationPropertyName', 'IsCustomRelationship'
        foreach ($item in (Get-AnswerList -Answer $answer -What "The child tables of $Table")) {
            [pscustomobject]@{
                Kind = 'Child rows (one-to-many)'; Name = & $text $item 'SchemaName'; Column = & $text $item 'ReferencingAttribute'
                OtherTable = & $text $item 'ReferencingEntity'; NavigationProperty = & $text $item 'ReferencedEntityNavigationPropertyName'; Custom = & $custom $item
            }
        }
        $answer = Invoke-D365MetadataRead -Session $Session -Table $Table -Part ManyToManyRelationships -Select 'SchemaName', 'Entity1LogicalName',
        'Entity2LogicalName', 'IntersectEntityName', 'Entity1NavigationPropertyName', 'Entity2NavigationPropertyName', 'IsCustomRelationship'
        foreach ($item in (Get-AnswerList -Answer $answer -What "The many-to-many relationships of $Table")) {
            $isFirst = [string]$item['Entity1LogicalName'] -ceq $Table
            [pscustomobject]@{
                Kind = 'Many-to-many'; Name = & $text $item 'SchemaName'; Column = ''
                OtherTable = & $text $item ($isFirst ? 'Entity2LogicalName' : 'Entity1LogicalName')
                NavigationProperty = & $text $item ($isFirst ? 'Entity1NavigationPropertyName' : 'Entity2NavigationPropertyName'); Custom = & $custom $item
            }
        }
    )
    if ($Column) { $rows = @($rows | Where-Object { $_.Kind -eq 'Lookup (many-to-one)' -and $_.Column -ceq $Column }) }
    return , @($rows)
}

function Read-TableForm {
    # The published forms of a table, with their definitions. Rows are hashtables.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table)
    return Read-D365Table -Session $Session -Entity 'systemforms' -Top 100 -OrderBy 'name' -Where "objecttypecode eq text:$Table" `
        -Select 'name', 'type', 'formactivationstate', 'isdefault', 'ismanaged', 'formid', 'publishedon', 'formxml'
}

function Read-TableView {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table)
    return Read-D365Table -Session $Session -Entity 'savedqueries' -Top 200 -OrderBy 'name' -Where "returnedtypecode eq text:$Table" `
        -Select 'name', 'querytype', 'isdefault', 'statecode', 'ismanaged', 'savedqueryid', 'fetchxml', 'layoutxml'
}

function Compare-Unpublished {
    # Whether the saved (unpublished) copy of a form or view differs from the published one. One request.
    # https://learn.microsoft.com/power-apps/developer/data-platform/webapi/reference/retrieveunpublished
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][hashtable]$Row, [Parameter(Mandatory)][ValidateSet('form', 'view')][string]$What,
        [Parameter(Mandatory)][int]$Index
    )
    if ($Index -ge $script:MaxCompared) { return "not checked: only the first $($script:MaxCompared) ${What}s are compared" }
    $id = [string]$Row[($What -eq 'form' ? 'formid' : 'savedqueryid')]
    $fields = $What -eq 'form' ? @('formxml') : @('fetchxml', 'layoutxml')
    try {
        $saved = Invoke-D365DesignRead -Session $Session -Read ($What -eq 'form' ? 'UnpublishedForm' : 'UnpublishedView') -Id $id
        if ($saved -isnot [System.Collections.IDictionary] -or @($fields | Where-Object { -not $saved.Contains($_) }).Count -gt 0) {
            return 'not checked: the saved copy came back in an unexpected form'
        }
        foreach ($field in $fields) {
            if ([string]$saved[$field] -cne [string]$Row[$field]) { return "yes: the saved $What differs from the published one" }
        }
        return 'no'
    } catch { return "not checked: $(Get-D365ErrorStatus -ErrorRecord $_)" }
}

function Get-TableApp {
    # The model-driven apps that have the table as a component.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$TableId)
    if ($TableId -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'failed' -Message 'The table definition has no ID, so its apps can not be found.') }
    $components = Read-D365Table -Session $Session -Entity 'appmodulecomponents' -Top 200 -Select '_appmoduleidunique_value' `
        -Where @('componenttype eq number:1', "objectid eq guid:$TableId")
    $wanted = @($components.Rows | ForEach-Object { [string]$_['_appmoduleidunique_value'] } | Where-Object { $_ })
    if ($wanted.Count -eq 0) { return , @() }
    $apps = Read-D365Table -Session $Session -Entity 'appmodules' -Top 500 -OrderBy 'name' -Select 'name', 'uniquename', 'appmoduleid', 'appmoduleidunique', 'statecode', 'ismanaged'
    $rows = foreach ($app in @($apps.Rows)) {
        if ($wanted -notcontains [string]$app['appmoduleidunique']) { continue }
        $id = [string]$app['appmoduleid']
        [pscustomobject]@{
            App = Get-RowValue -Row $app -Name 'name'; UniqueName = Get-RowValue -Row $app -Name 'uniquename'; State = Get-RowValue -Row $app -Name 'statecode'
            Managed = $app['ismanaged'] -eq $true ? 'yes' : 'no'; Id = $id -match $script:GuidPattern ? $id : ''
            Link = $id -match $script:GuidPattern ? "https://$($Session.Host)/main.aspx?appid=$id" : ''
        }
    }
    if ($apps.HasMore -or $components.HasMore) { throw (New-D365Error -Status 'failed' -Message 'The environment has more apps than this read takes, so the list would be a part.') }
    return , @($rows)
}

function Get-D365TableDesign {
    <#
    .SYNOPSIS
        Describes one Dataverse table: columns, choices with labels, keys, relationships, forms, views and apps.
        Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Table (logical name, such as account), Column (logical name: only this column), Show (Columns,
        Choices, Keys, Relationships, Forms, Views, Apps; Columns by default). Each part is a list, "not asked" or
        "not read: <reason>". Status is "incomplete" when a part that was asked for wasn't read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-DesignResult -Environment $Environment
    $result.Table = $null; $result.AuditEnvironment = 'not read'
    foreach ($part in $script:Parts) { $result[$part] = 'not asked' }
    $show = @($Query['Show'] | Where-Object { $_ } | ForEach-Object { [string]$_ })
    if ($show.Count -eq 0) { $show = @('Columns') }
    $session = $null
    try {
        $table = [string]$Query['Table']
        $column = [string]$Query['Column']
        $unknown = @($show | Where-Object { $_ -notin $script:Parts })
        if ($table -cnotmatch $script:LogicalName -or ($column -and $column -cnotmatch $script:LogicalName) -or $unknown.Count -gt 0) {
            $show = @($show | Where-Object { $_ -in $script:Parts })
            throw (New-D365Error -Status 'config-error' -Message (
                    "Give the table and the column as logical names in lowercase, such as account and accountnumber, and show only $($script:Parts -join ', '). Nothing was sent."))
        }
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-DesignSession -Result $result -Session $session
        $needsColumns = $column -or $show -contains 'Columns' -or $show -contains 'Choices'
        $base = Get-TableBase -Session $session -Table $table -WithColumns:$needsColumns
        $definition = $base.Definition
        $columns = @($base.Columns)
        if ($column) {
            $names = @($columns | ForEach-Object { [string]$_['LogicalName'] })
            $columns = @($columns | Where-Object { [string]$_['LogicalName'] -ceq $column })
            if ($columns.Count -eq 0) {
                throw (New-D365Error -Status 'not-found' -Message "The table $table has no column '$column'. Use the logical name, not the display name.$(Get-SimilarName -Names $names -Text $column)")
            }
        }
        $tableAudit = $definition['IsAuditEnabled'] -is [System.Collections.IDictionary] ? $definition['IsAuditEnabled']['Value'] : $null
        $tableId = [string]$definition['MetadataId']
        $result.Table = [pscustomobject]@{
            LogicalName = $table; Label = Get-DesignLabel -Label $definition['DisplayName']; SchemaName = Get-SafeText -Text ([string]$definition['SchemaName']) -MaxLength 128
            EntitySetName = [string]$definition['EntitySetName']
            PrimaryId = Get-SafeText -Text ([string]$definition['PrimaryIdAttribute']) -MaxLength 128; PrimaryName = Get-SafeText -Text ([string]$definition['PrimaryNameAttribute']) -MaxLength 128
            Ownership = Get-SafeText -Text ([string]$definition['OwnershipType']) -MaxLength 40
            Custom = $definition['IsCustomEntity'] -eq $true ? 'yes' : 'no'; Managed = $definition['IsManaged'] -eq $true ? 'yes' : 'no'
            Audit = $tableAudit -eq $true ? 'on' : ($tableAudit -eq $false ? 'off' : 'unknown'); MetadataId = $tableId -match $script:GuidPattern ? $tableId : ''
        }
        $gaps = [System.Collections.Generic.List[string]]::new()
        # Links to forms and views open in an app. So the apps are read for them too.
        $apps = $null
        $appProblem = ''
        if (@($show | Where-Object { $_ -in 'Forms', 'Views', 'Apps' }).Count -gt 0) {
            try { $apps = Get-TableApp -Session $session -TableId $tableId } catch { $appProblem = $_.Exception.Message }
        }
        $firstApp = @(@($apps) | Where-Object { $_ -and $_.Id }) | Select-Object -First 1
        $linkStart = "https://$($session.Host)/main.aspx?$(if ($firstApp) { "appid=$($firstApp.Id)&" })"
        $parts = [ordered]@{
            AuditEnvironment = {
                $organization = Read-D365Table -Session $session -Entity 'organizations' -Select 'isauditenabled' -Top 1
                if (@($organization.Rows).Count -ne 1) { throw (New-D365Error -Status 'failed' -Message 'The environment setting was not found.') }
                @($organization.Rows)[0]['isauditenabled'] -eq $true ? 'on' : 'off'
            }
        }
        $available = [ordered]@{
            Columns = { $list = Get-ColumnList -Session $session -Table $table -Columns $columns -Gaps $gaps; , @($list) }
            Choices = {
                $list = Get-ChoiceList -Session $session -Table $table -Columns $columns
                foreach ($row in @($list | Where-Object { $_.Values -like 'not read:*' })) { $gaps.Add("the values of $($row.Column)") }
                , @($list)
            }
            Keys = {
                $answer = Invoke-D365MetadataRead -Session $session -Table $table -Part Keys -Select 'LogicalName', 'KeyAttributes', 'EntityKeyIndexStatus'
                $list = Get-AnswerList -Answer $answer -What "The keys of $table"
                , @($list | ForEach-Object {
                        $keyColumns = @($_['KeyAttributes'] | ForEach-Object { [string]$_ } | Where-Object { $_ -cmatch $script:LogicalName })
                        if (-not $column -or $keyColumns -ccontains $column) {
                            "$(Get-SafeText -Text ([string]$_['LogicalName']) -MaxLength 100): $($keyColumns -join ', ') ($(Get-SafeText -Text ([string]$_['EntityKeyIndexStatus']) -MaxLength 30))"
                        }
                    })
            }
            Relationships = { $list = Get-RelationshipList -Session $session -Table $table -Column $column; , @($list) }
            Forms = {
                $read = Read-TableForm -Session $session -Table $table
                if ($read.HasMore) { $gaps.Add('forms after the first 100') }
                $index = 0
                , @(foreach ($row in @($read.Rows)) {
                        $id = [string]$row['formid']
                        [pscustomobject]@{
                            Form = Get-RowValue -Row $row -Name 'name'; Type = Get-RowValue -Row $row -Name 'type'; State = Get-RowValue -Row $row -Name 'formactivationstate'
                            Default = $row['isdefault'] -eq $true ? 'yes' : 'no'; Managed = $row['ismanaged'] -eq $true ? 'yes' : 'no'
                            Id = $id -match $script:GuidPattern ? $id : ''; PublishedOn = Get-RowValue -Row $row -Name 'publishedon' -NoLabel
                            Unpublished = $id -match $script:GuidPattern ? (Compare-Unpublished -Session $session -Row $row -What form -Index ($index++)) : 'not checked: the form has no ID'
                            # Microsoft documents this link for a main form: it opens a new row with that form.
                            Link = [string]$row['type'] -eq '2' -and $id -match $script:GuidPattern ? "${linkStart}pagetype=entityrecord&etn=$table&extraqs=formid%3D$id" : ''
                        }
                    })
            }
            Views = {
                $read = Read-TableView -Session $session -Table $table
                if ($read.HasMore) { $gaps.Add('views after the first 200') }
                $index = 0
                , @(foreach ($row in @($read.Rows)) {
                        $id = [string]$row['savedqueryid']
                        $kind = [string]$row['querytype']
                        [pscustomobject]@{
                            View = Get-RowValue -Row $row -Name 'name'; Kind = $script:ViewKinds.ContainsKey($kind) ? $script:ViewKinds[$kind] : "type $(Get-SafeText -Text $kind -MaxLength 10)"
                            Default = $row['isdefault'] -eq $true ? 'yes' : 'no'; State = Get-RowValue -Row $row -Name 'statecode'
                            Managed = $row['ismanaged'] -eq $true ? 'yes' : 'no'; Id = $id -match $script:GuidPattern ? $id : ''
                            Unpublished = $id -match $script:GuidPattern ? (Compare-Unpublished -Session $session -Row $row -What view -Index ($index++)) : 'not checked: the view has no ID'
                            Link = $kind -eq '0' -and $id -match $script:GuidPattern ? "${linkStart}pagetype=entitylist&etn=$table&viewid=$id&viewtype=1039" : ''
                        }
                    })
            }
            Apps = {
                if ($appProblem) { throw (New-D365Error -Status 'failed' -Message $appProblem) }
                , @($apps)
            }
        }
        foreach ($part in $script:Parts) { if ($show -contains $part) { $parts[$part] = $available[$part] } }
        $failed = @(Invoke-DesignPart -Result $result -Parts $parts)
        $missing = @($failed | Where-Object { $_ -ne 'AuditEnvironment' }) + @($gaps)
        $notes = @(
            if ($show -contains 'Forms' -or $show -contains 'Views') { $script:PublishedNote }
            if ($show -contains 'Apps') { 'Apps: only apps that have the table as a component. An app can also show it in a subgrid, a dashboard or a custom page.' }
            if ($missing.Count -gt 0) { "Not read: $($missing -join ', ')." }
        )
        if ($missing.Count -gt 0) { $result.Status = 'incomplete' }
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        foreach ($part in $show) { $result[$part] = 'not read' }
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-FormPlace {
    # Where a form shows a column: "tab > section" for each control that is bound to it. Sends nothing.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$FormXml, [Parameter(Mandatory)][string]$Column)
    $document = ConvertTo-DesignXml -Text $FormXml
    if ($null -eq $document) { return 'definition not readable' }
    $label = { param($Node)
        if ($null -eq $Node) { return '' }
        $found = $Node.SelectSingleNode("*[local-name()='labels']/*[local-name()='label']/@description")
        Get-SafeText -Text ($found ? $found.Value : $Node.GetAttribute('name')) -MaxLength 60
    }
    $places = foreach ($control in $document.SelectNodes("//*[local-name()='control']")) {
        if ($control.GetAttribute('datafieldname') -cne $Column) { continue }
        $tab = $control.SelectSingleNode("ancestor::*[local-name()='tab'][1]")
        if ($null -eq $tab) { 'header or footer'; continue }
        "$(& $label $tab) > $(& $label $control.SelectSingleNode("ancestor::*[local-name()='section'][1]"))"
    }
    $places = @($places | Select-Object -Unique)
    return (@($places | Select-Object -First 3) -join '; ') + $(if ($places.Count -gt 3) { " and $($places.Count - 3) more" } else { '' })
}

function Get-ViewUse {
    # How a view uses a column of its own table: column, query column, filter, sort. '' if it doesn't. Sends nothing.
    [CmdletBinding()]
    [OutputType([string])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Table', Justification = 'Used in the $has script block')]
    param([AllowEmptyString()][string]$LayoutXml, [AllowEmptyString()][string]$FetchXml, [Parameter(Mandatory)][string]$Table, [Parameter(Mandatory)][string]$Column)
    $layout = ConvertTo-DesignXml -Text $LayoutXml
    $fetch = ConvertTo-DesignXml -Text $FetchXml
    if ($null -eq $layout -or $null -eq $fetch) { return 'definition not readable' }
    # A column of a linked table has its own name there, so only the names of this table count.
    $has = { param([string]$Element, [string]$Attribute)
        foreach ($node in $fetch.SelectNodes("//*[local-name()='$Element']")) {
            if ($node.GetAttribute($Attribute) -cne $Column) { continue }
            $other = $node.SelectSingleNode("ancestor::*[local-name()='link-entity'][1]")
            if ($null -eq $other -or $other.GetAttribute('name') -ceq $Table) { return $true }
        }
        return $false
    }
    $inLayout = @($layout.SelectNodes("//*[local-name()='cell']") | Where-Object { $_.GetAttribute('name') -ceq $Column }).Count -gt 0
    $uses = @(
        if ($inLayout) { 'column' } elseif (& $has 'attribute' 'name') { 'query column' }
        if (& $has 'condition' 'attribute') { 'filter' }
        if (& $has 'order' 'attribute') { 'sort' }
    )
    return $uses -join ', '
}

function Get-D365ColumnUsage {
    <#
    .SYNOPSIS
        Which forms, views, business rules, cloud flows, plug-in steps and solutions use one column of a Dataverse
        table. Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Table and Column (logical names). Each part is a list or "not read: <reason>". NotChecked lists
        what this read can't see, so an empty part never proves that nothing uses the column.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-DesignResult -Environment $Environment
    $result.Table = ''; $result.Column = ''; $result.Label = ''; $result.ColumnType = ''
    $partNames = 'Forms', 'Views', 'BusinessRules', 'Flows', 'PluginSteps', 'Solutions', 'Dependencies'
    foreach ($part in $partNames) { $result[$part] = 'not read' }
    $result.NotChecked = $script:UsageNotChecked
    $session = $null
    try {
        $table = [string]$Query['Table']
        $column = [string]$Query['Column']
        if ($table -cnotmatch $script:LogicalName -or $column -cnotmatch $script:LogicalName) {
            throw (New-D365Error -Status 'config-error' -Message 'Give the table and the column as logical names in lowercase, such as account and accountnumber. Nothing was sent.')
        }
        $result.Table = $table
        $result.Column = $column
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-DesignSession -Result $result -Session $session
        $base = Get-TableBase -Session $session -Table $table -WithColumns
        $entitySet = [string]$base.Definition['EntitySetName']
        $definition = @($base.Columns | Where-Object { [string]$_['LogicalName'] -ceq $column }) | Select-Object -First 1
        if ($null -eq $definition) {
            $names = @($base.Columns | ForEach-Object { [string]$_['LogicalName'] })
            throw (New-D365Error -Status 'not-found' -Message "The table $table has no column '$column'. Use the logical name, not the display name.$(Get-SimilarName -Names $names -Text $column)")
        }
        $result.Label = Get-DesignLabel -Label $definition['DisplayName']
        $result.ColumnType = Get-ColumnType -Column $definition
        $columnId = [string]$definition['MetadataId']
        $word = "(?<![A-Za-z0-9_])$([regex]::Escape($column))(?![A-Za-z0-9_])"
        $cut = [System.Collections.Generic.List[string]]::new()
        $parts = [ordered]@{
            Forms = {
                $read = Read-TableForm -Session $session -Table $table
                if ($read.HasMore) { $cut.Add('forms after the first 100') }
                , @(foreach ($row in @($read.Rows)) {
                        $place = Get-FormPlace -FormXml ([string]$row['formxml']) -Column $column
                        if ($place) { [pscustomobject]@{ Form = Get-RowValue -Row $row -Name 'name'; Type = Get-RowValue -Row $row -Name 'type'; State = Get-RowValue -Row $row -Name 'formactivationstate'; Where = $place } }
                    })
            }
            Views = {
                $read = Read-TableView -Session $session -Table $table
                if ($read.HasMore) { $cut.Add('views after the first 200') }
                , @(foreach ($row in @($read.Rows)) {
                        $use = Get-ViewUse -LayoutXml ([string]$row['layoutxml']) -FetchXml ([string]$row['fetchxml']) -Table $table -Column $column
                        if ($use) {
                            $kind = [string]$row['querytype']
                            [pscustomobject]@{
                                View = Get-RowValue -Row $row -Name 'name'; Kind = $script:ViewKinds.ContainsKey($kind) ? $script:ViewKinds[$kind] : "type $(Get-SafeText -Text $kind -MaxLength 10)"
                                State = Get-RowValue -Row $row -Name 'statecode'; Use = $use
                            }
                        }
                    })
            }
            BusinessRules = {
                # type 1 is the definition of a rule; an active rule with scope Entity also has a copy with type 2.
                $read = Read-D365Table -Session $session -Entity 'workflows' -Top 200 -OrderBy 'name' -Select 'name', 'processtriggerscope', 'xaml' `
                    -Where @('category eq number:2', 'statecode eq number:1', 'type eq number:1', "primaryentity eq text:$table")
                if ($read.HasMore) { $cut.Add('business rules after the first 200') }
                , @(foreach ($row in @($read.Rows)) {
                        $xaml = [string]$row['xaml']
                        $rule = ConvertFrom-BusinessRule -Xaml $xaml -Table $table
                        $use = if (-not $rule.Readable) { 'definition not readable' }
                        else {
                            $uses = @(
                                if ($rule.Condition -ccontains $column) { 'condition' }
                                if ($rule.Required -ccontains $column) { 'makes it required' }
                                if ($rule.Recommended -ccontains $column) { 'makes it recommended' }
                                if ($rule.Optional -ccontains $column) { 'makes it optional' }
                                if ($rule.Message -ccontains $column) { 'shows an error on it' }
                            )
                            if ($uses.Count -eq 0 -and $xaml.Contains("`"$column`"", [StringComparison]::Ordinal)) { $uses = @('names the column in another action') }
                            $uses -join ', '
                        }
                        if ($use) {
                            [pscustomobject]@{
                                Rule = Get-RowValue -Row $row -Name 'name'; Scope = [string]$row['processtriggerscope'] -eq '2' ? 'Entity (forms and server)' : 'Forms'; Use = $use
                            }
                        }
                    })
            }
            Flows = {
                $read = Read-D365Table -Session $session -Entity 'workflows' -Top 1000 -OrderBy 'name' -Where @('category eq number:5', 'type eq number:1') `
                    -Select 'name', 'workflowid', 'statecode', 'clientdata', 'clientdataiscompressed'
                if ($read.HasMore) { throw (New-D365Error -Status 'failed' -Message 'The environment has more than 1000 cloud flows, so the list would be a part.') }
                , @(foreach ($row in @($read.Rows)) {
                        $text = [string]$row['clientdata']
                        $use = if ($row['clientdataiscompressed'] -eq $true) { 'not read: the definition is stored compressed' }
                        else {
                            $summary = ConvertFrom-FlowDefinition -ClientData $text -MaxActions 5000
                            if ($summary.Status -ne 'ok') { "not read: $($summary.Note)" }
                            else {
                                $triggers = @($summary.Triggers | Where-Object { $_.Table -ceq $table })
                                $usesTable = $triggers.Count -gt 0 -or @($summary.Actions | Where-Object { $_.Table -ceq $entitySet }).Count -gt 0
                                if (@($triggers | Where-Object { ($_.SelectColumns -split ',') -ccontains $column }).Count -gt 0) { 'starts when the column changes' }
                                elseif ($usesTable -and $text -cmatch $word) { 'names the column in a step or an expression' }
                                else { '' }
                            }
                        }
                        if ($use) { [pscustomobject]@{ Flow = Get-RowValue -Row $row -Name 'name'; State = Get-RowValue -Row $row -Name 'statecode'; Use = $use } }
                    })
            }
            PluginSteps = {
                $messages = @((Read-D365Table -Session $session -Entity 'sdkmessages' -Select 'sdkmessageid' -Where 'name eq text:Update' -Top 2).Rows)
                if ($messages.Count -ne 1) { throw (New-D365Error -Status 'failed' -Message 'The Update message was not found once.') }
                $filters = Read-D365Table -Session $session -Entity 'sdkmessagefilters' -Select 'sdkmessagefilterid' -Top 5 `
                    -Where @("primaryobjecttypecode eq text:$table", "_sdkmessageid_value eq guid:$($messages[0]['sdkmessageid'])")
                , @(foreach ($filter in @($filters.Rows)) {
                        $read = Read-D365Table -Session $session -Entity 'sdkmessageprocessingsteps' -Top 50 -Select 'sdkmessageprocessingstepid', 'name', 'stage', 'filteringattributes' `
                            -Where @("_sdkmessagefilterid_value eq guid:$($filter['sdkmessagefilterid'])", 'statecode eq number:0') -OrderBy 'stage', 'rank'
                        if ($read.HasMore) { throw (New-D365Error -Status 'failed' -Message 'The table has more than 50 active steps on Update, so the list would be a part.') }
                        foreach ($row in @($read.Rows)) {
                            $watched = [string]$row['filteringattributes']
                            $use = if (-not $watched) { 'runs on every update of the table' }
                            elseif (($watched -split ',' | ForEach-Object Trim) -ccontains $column) { 'runs when the column changes' } else { '' }
                            $step = Get-RowValue -Row $row -Name 'name'
                            if (-not $step) { $step = "(no name) $(Get-RowValue -Row $row -Name 'sdkmessageprocessingstepid')" }
                            if ($use) { [pscustomobject]@{ Step = $step; Stage = Get-RowValue -Row $row -Name 'stage' -MaxLength 40; Use = $use } }
                        }
                    })
            }
            Solutions = {
                if ($columnId -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'failed' -Message 'The column definition has no ID.') }
                $members = Read-D365Table -Session $session -Entity 'solutioncomponents' -Top 200 -Select '_solutionid_value' -Where "objectid eq guid:$columnId"
                if (@($members.Rows).Count -eq 0) { return , @() }
                if ($members.HasMore) { throw (New-D365Error -Status 'failed' -Message 'More than 200 solutions hold the column, so the list would be a part.') }
                # By ID: with the hidden ones, an environment can have more solutions than one read takes.
                $solutions = @(for ($start = 0; $start -lt @($members.Rows).Count; $start += 25) {
                        $group = @($members.Rows | Select-Object -Skip $start -First 25 | ForEach-Object { "solutionid eq guid:$($_['_solutionid_value'])" })
                        $json = Invoke-D365LinkedRead -Session $session -Entity 'solutions' -Select 'solutionid', 'uniquename', 'friendlyname', 'ismanaged', 'version' -Top 100 -AnyOf @(, $group)
                        (ConvertFrom-LinkedAnswer -Json $json -Top 100).Rows | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable }
                    })
                , @(foreach ($member in @($members.Rows)) {
                        $found = @($solutions | Where-Object { [string]$_['solutionid'] -eq [string]$member['_solutionid_value'] }) | Select-Object -First 1
                        if ($found) { "$(Get-RowValue -Row $found -Name 'friendlyname') ($(Get-RowValue -Row $found -Name 'uniquename'), $($found['ismanaged'] -eq $true ? 'managed' : 'unmanaged'), $(Get-RowValue -Row $found -Name 'version' -MaxLength 40))" }
                        else { 'a solution that this account can not see' }
                    })
            }
            Dependencies = {
                # Dataverse's own list of what depends on the column. Only the types are counted here.
                if ($columnId -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'failed' -Message 'The column definition has no ID.') }
                $list = Get-AnswerList -Answer (Invoke-D365DesignRead -Session $session -Read DependentComponents -Id $columnId -ComponentType 2) -What 'The dependencies of the column'
                $types = foreach ($item in $list) {
                    if (-not $item.Contains('dependentcomponenttype')) { throw (New-D365Error -Status 'failed' -Message 'The dependencies of the column came back in an unexpected form.') }
                    $label = [string]$item["dependentcomponenttype$($script:LabelSuffix)"]
                    $label ? (Get-SafeText -Text $label -MaxLength 60) : "type $($item['dependentcomponenttype'])"
                }
                $counts = @($types | Group-Object | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Count)" })
                $counts.Count -gt 0 ? ($counts -join '; ') : 'none'
            }
        }
        $failed = @(Invoke-DesignPart -Result $result -Parts $parts)
        $result.Note = 'Forms and views are the published version. A part with nothing found does not prove that nothing uses the column: see NotChecked.'
        $missing = @($failed) + @($cut)
        if ($missing.Count -gt 0) {
            $result.Status = 'incomplete'
            $result.Note += " Not read: $($missing -join ', ')."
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

function ConvertFrom-LinkedAnswer {
    <#
    .SYNOPSIS
        Splits the answer of a linked read into rows of one line of JSON each. Sends nothing.
    .DESCRIPTION
        A column of a linked table becomes "<navigation property>.<column>". Labels become "<column>@label". Values
        keep their original text. An unexpected answer is an error, never an empty list.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Links', Justification = 'Used in the $add script block')]
    param([Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][int]$Top, [AllowEmptyCollection()][string[]]$Links = @())
    $unexpected = { throw (New-D365Error -Status 'failed' -Message 'The service returned an unexpected answer. No data is shown.') }
    $document = [System.Text.Json.JsonDocument]::Parse($Json)
    try {
        $list = [System.Text.Json.JsonElement]::new()
        if ($document.RootElement.ValueKind -ne 'Object' -or -not $document.RootElement.TryGetProperty('value', [ref]$list) -or $list.ValueKind -ne 'Array') { & $unexpected }
        $total = $null
        $hasNext = $false
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if ($property.Name -ceq '@odata.nextLink') { $hasNext = $true }
            if ($property.Name -ceq '@odata.count') { $total = $property.Value.GetRawText().Trim('"') }
        }
        $fields = [System.Collections.Generic.List[string]]::new()
        $rows = [System.Collections.Generic.List[string]]::new()
        $add = { param([System.Collections.Generic.List[string]]$Parts, [string]$Prefix, $Item)
            foreach ($property in $Item.EnumerateObject()) {
                $name = $property.Name
                if ($name.EndsWith($script:LabelSuffix, [StringComparison]::Ordinal)) { $name = $name.Substring(0, $name.Length - $script:LabelSuffix.Length) + '@label' }
                elseif ($name.Contains('@')) { continue }
                elseif (-not $Prefix -and $Links -ccontains $name -and $property.Value.ValueKind -eq 'Object') { & $add $Parts "$name." $property.Value; continue }
                $name = "$Prefix$name"
                if (-not $name.EndsWith('@label') -and -not $fields.Contains($name)) { $fields.Add($name) }
                $Parts.Add((ConvertTo-Json -InputObject $name -Compress) + ':' + $property.Value.GetRawText().ReplaceLineEndings(' '))
            }
        }
        foreach ($item in $list.EnumerateArray()) {
            if ($item.ValueKind -ne 'Object') { & $unexpected }
            $parts = [System.Collections.Generic.List[string]]::new()
            & $add $parts '' $item
            if ($rows.Count -lt $Top) { $rows.Add('{' + ($parts -join ',') + '}') }
        }
        return [pscustomobject]@{ Rows = $rows.ToArray(); Fields = $fields.ToArray(); Total = $total; HasMore = $hasNext -or $list.GetArrayLength() -gt $Top }
    } finally { $document.Dispose() }
}

function Get-D365LinkedRow {
    <#
    .SYNOPSIS
        Reads rows of one Dataverse table with columns of linked tables and "any of" groups of conditions, or counts
        the matching rows by the values of one column. Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Table (logical name), Select, Expand (navigation property of a lookup -> columns), Where (all must
        match), AnyOf (a list of groups; one condition of each group must match; a condition can name
        '<navigation property>/<column>'), OrderBy, Top (1 to 50), Count, CountBy (a column).
        Before anything is read from the table, every name is checked against the table definition, so a wrong name
        gives a message with the right names and not an error of the service.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-DesignResult -Environment $Environment
    $result.Table = [string]$Query['Table']; $result.EntitySet = ''
    $result.Rows = 'not read'; $result.Fields = @(); $result.HasMore = $false; $result.Total = 'not counted'; $result.Groups = 'not read'
    $session = $null
    try {
        $table = [string]$Query['Table']
        $top = $Query.ContainsKey('Top') ? [int]$Query['Top'] : 20
        $countBy = [string]$Query['CountBy']
        $select = @($Query['Select'] | Where-Object { $_ } | ForEach-Object { [string]$_ })
        $where = @($Query['Where'] | Where-Object { $_ } | ForEach-Object { [string]$_ })
        $orderBy = @($Query['OrderBy'] | Where-Object { $_ } | ForEach-Object { [string]$_ })
        $groups = @($Query['AnyOf'] | Where-Object { $null -ne $_ } | ForEach-Object { , @($_ | ForEach-Object { [string]$_ }) })
        $expand = $Query['Expand'] -is [System.Collections.IDictionary] ? $Query['Expand'] : [ordered]@{}
        if ($table -cnotmatch $script:LogicalName) {
            throw (New-D365Error -Status 'config-error' -Message 'Give the table as its logical name in lowercase, such as account. Nothing was sent.')
        }
        if ($top -lt 1 -or $top -gt 50) { throw (New-D365Error -Status 'config-error' -Message 'Top must be 1 to 50. Nothing was sent.') }
        if (-not $countBy -and $select.Count -eq 0) { throw (New-D365Error -Status 'config-error' -Message 'Name the columns to read, or a column to count by. Nothing was sent.') }
        if (@($Query['AnyOf'] | Where-Object { $_ -is [string] }).Count -gt 0) {
            throw (New-D365Error -Status 'config-error' -Message 'AnyOf must be a list of groups, and each group a list of conditions. Nothing was sent.')
        }
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-DesignSession -Result $result -Session $session
        $base = Get-TableBase -Session $session -Table $table -WithColumns
        $result.EntitySet = [string]$base.Definition['EntitySetName']
        $map = Get-ColumnNameMap -Columns $base.Columns

        # Every name is checked here, before the table is read: the service's own errors for a wrong name are hard to read.
        $conditions = @($where) + @($groups | ForEach-Object { $_ })
        $linked = @($conditions | Where-Object { $_ -match '\A[A-Za-z_][A-Za-z0-9_]*/' } | ForEach-Object { $_.Split('/')[0] }) + @($expand.Keys | ForEach-Object { [string]$_ })
        $plain = @($select) + @($orderBy | ForEach-Object { $_.Split(' ')[0] }) + @($conditions | Where-Object { $_ -notmatch '\A[A-Za-z_][A-Za-z0-9_]*/' } | ForEach-Object { $_.Split(' ')[0] }) +
        @(if ($countBy) { $countBy })
        $needsLinks = $linked.Count -gt 0 -or @($plain | Where-Object { $map.Lookups -ccontains $_ }).Count -gt 0
        $links = @()
        if ($needsLinks) { $links = Get-LookupLink -Session $session -Table $table }
        foreach ($name in $plain) { Assert-ColumnName -Name $name -Map $map -Table $table -Links $links }
        $linkedMaps = @{}
        foreach ($name in ($linked | Select-Object -Unique)) {
            $link = @($links | Where-Object { $_.Name -ceq $name }) | Select-Object -First 1
            if ($null -eq $link) {
                $first = @($links | Where-Object { $_.Name -eq $name -or $_.Column -eq $name }) + @($links | Where-Object { $_.Name -ne $name -and $_.Column -ne $name })
                $shown = @($first | Select-Object -First 30 | ForEach-Object { "$($_.Name) (to $($_.Table))" }) -join ', '
                throw (New-D365Error -Status 'config-error' -Message (
                        "The table $table has no lookup with the navigation property '$(Get-SafeText -Text $name -MaxLength 80)'. These names are case-sensitive, and can " +
                        "differ from the name of the lookup column. Lookups of ${table}: $(if ($shown) { $shown } else { 'none' }). No rows were read."))
            }
            $otherColumns = Get-TableColumn -Session $session -Table $link.Table
            $linkedMaps[$name] = [pscustomobject]@{ Table = $link.Table; Map = Get-ColumnNameMap -Columns $otherColumns }
        }
        foreach ($name in @($expand.Keys)) {
            foreach ($column in @($expand[$name])) { Assert-ColumnName -Name ([string]$column) -Map $linkedMaps[[string]$name].Map -Table $linkedMaps[[string]$name].Table -Linked }
        }
        foreach ($condition in @($conditions | Where-Object { $_ -match '\A[A-Za-z_][A-Za-z0-9_]*/' })) {
            $name = $condition.Split('/')[0]
            Assert-ColumnName -Name ($condition.Substring($name.Length + 1).Split(' ')[0]) -Map $linkedMaps[$name].Map -Table $linkedMaps[$name].Table -Linked
        }

        $request = @{ Session = $session; Entity = $result.EntitySet; Where = $where; AnyOf = $groups }
        if ($countBy) {
            $json = Invoke-D365LinkedRead @request -CountBy $countBy
            $counted = ConvertFrom-JsonText -Json $json
            $list = Get-AnswerList -Answer $counted -What 'The count by group'
            $isCut = @($counted.Keys | Where-Object { $_ -ceq '@odata.nextLink' }).Count -gt 0
            $rows = foreach ($item in $list) {
                if (-not $item.Contains('count') -or -not $item.Contains($countBy)) { throw (New-D365Error -Status 'failed' -Message 'The count by group came back in an unexpected form. Nothing is shown.') }
                [pscustomobject]@{
                    Value = $null -eq $item[$countBy] ? '' : (Get-SafeText -Text ([string]$item[$countBy]) -MaxLength 100)
                    Label = Get-SafeText -Text ([string]$item["$countBy$($script:LabelSuffix)"]) -MaxLength 100; Count = [long]$item['count']
                }
            }
            $rows = @($rows | Sort-Object @{ Expression = 'Count'; Descending = $true }, Value)
            $result.Groups = @($rows | Select-Object -First $script:MaxGroups)
            $result.HasMore = $isCut -or $rows.Count -gt $script:MaxGroups
            $result.Total = [string](@($rows | ForEach-Object Count) | Measure-Object -Sum).Sum
            $result.Rows = 'not asked'
            $result.Note = 'A count by group covers up to 50,000 matching rows: above that, Dataverse answers with an error. Rows that this account can not read are not counted.'
            if ($rows.Count -gt $script:MaxGroups) { $result.Note += " Only the $($script:MaxGroups) largest of $($rows.Count) groups are shown; the total covers all of them." }
            if ($isCut) {
                $result.Status = 'incomplete'
                $result.Total += ' or more'
                $result.Note += ' The service sent only a part of the groups, so groups are missing and the total is too low. Add a condition.'
            }
        } else {
            $json = Invoke-D365LinkedRead @request -Select $select -Expand $expand -OrderBy $orderBy -Top $top -Count:([bool]$Query['Count'])
            $answer = ConvertFrom-LinkedAnswer -Json $json -Top $top -Links @($expand.Keys | ForEach-Object { [string]$_ })
            $result.Rows = $answer.Rows
            $result.Fields = $answer.Fields
            $result.HasMore = $answer.HasMore
            $result.Total = ConvertTo-TotalText -Total $answer.Total -System Dataverse
            $result.Groups = 'not asked'
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        if ($result.Note -match 'AggregateQueryRecordLimit') { $result.Note += ' Dataverse counts at most 50,000 matching rows: add a condition, and count each part.' }
        $result.Rows = 'not read'
        $result.Groups = 'not read'
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'ConvertFrom-LinkedAnswer', 'Get-D365ColumnUsage', 'Get-D365LinkedRow', 'Get-D365TableDesign'
