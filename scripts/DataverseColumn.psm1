#Requires -Version 7.4
<#
    DataverseColumn - why a Dataverse column is required, for the data-read and issue-triage skills. Read-only.

    Reads the column's required level and the table's alternate keys (Invoke-D365MetadataRead), the active business
    rules of the table (workflows, category 2), the plug-in steps on Create and Update, and the JavaScript libraries of
    the table's active main and quick create forms. Only the names of rules, steps, forms, libraries and columns are
    shown. Rule definitions (xaml) and library code are read inside this module to find the columns, and never shown.
    Plug-in step configuration is never requested. Import D365Skills, DataRead and DataverseFlow first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:LogicalName = '\A[a-z][a-z0-9_]{0,63}\z'
$script:LevelMeaning = @{
    SystemRequired = 'Required everywhere: forms, the API, imports, flows and integrations can''t save the row without it.'
    ApplicationRequired = 'Business required: forms don''t save the row without it. The API, imports, flows and integrations can.'
    Recommended = 'Business recommended: forms only show a blue mark. Nothing stops a save.'
    None = 'Optional in the table definition.'
}
$script:NotChecked = @(
    'Scripts that run in other ways: ribbon commands, scripts loaded by other code, custom and canvas pages'
    'A form script that names the column through a variable or a shared helper: then the name isn''t next to the call'
    'The code of plug-ins and custom APIs: a step on Create or Update can refuse a row for any reason'
    'Plug-in steps on CreateMultiple and UpdateMultiple, which also run when one row is saved, and steps for all tables'
    'Real-time workflows and flows that fail on save'
    'Dual-write: an F&O rule can refuse a row that came from Dataverse'
)
$script:MaxStepsRead = 50   # for each message of the table
$script:MaxLibraries = 30   # JavaScript libraries read for one table, with their dependencies
$script:MaxScriptLength = 4000000   # characters of one library in base64; a larger one isn't read
$script:FormTypes = @{ '2' = 'Main'; '7' = 'Quick Create' }
# Dependencies can be other files, such as translations (.resx). They are skipped without a request.
$script:NotScript = '(?i)\.(resx|css|html?|png|gif|jpe?g|svg|ico|xml|xslt?)\z'

function Get-LabelText {
    # The user's label of a definition's DisplayName, or ''.
    [CmdletBinding()]
    [OutputType([string])]
    param($Label)
    if ($Label -isnot [System.Collections.IDictionary]) { return '' }
    $local = $Label['UserLocalizedLabel']
    if ($local -is [System.Collections.IDictionary] -and $local['Label']) { return Get-SafeText -Text ([string]$local['Label']) -MaxLength 100 }
    return ''
}

function ConvertTo-SafeXml {
    # An XML document from text, without a DTD or external references. $null if it can't be read. Sends nothing.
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

function ConvertFrom-FormXml {
    <#
    .SYNOPSIS
        The JavaScript libraries of one form, and the libraries whose handlers run when -Column changes. Sends nothing.
    .DESCRIPTION
        A form names a library as <Library name="..."> and sometimes with a "$webresource:" prefix, which is removed.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$FormXml, [string]$Column)
    $document = ConvertTo-SafeXml -Text $FormXml
    if ($null -eq $document) { return [pscustomobject]@{ Readable = $false; Libraries = @(); OnChange = @() } }
    $clean = { param([string]$Name) ($Name -replace '\A\$webresource:', '').Trim() }
    $libraries = @(foreach ($node in $document.SelectNodes("//*[local-name()='Library']")) { & $clean $node.GetAttribute('name') }) |
        Where-Object { $_ } | Sort-Object -Unique
    $onChange = @()
    if ($Column) {
        $onChange = @(foreach ($formEvent in $document.SelectNodes("//*[local-name()='event']")) {
                if ($formEvent.GetAttribute('attribute') -cne $Column) { continue }
                foreach ($handler in $formEvent.SelectNodes(".//*[local-name()='Handler']")) { & $clean $handler.GetAttribute('libraryName') }
            }) | Where-Object { $_ } | Sort-Object -Unique
    }
    return [pscustomobject]@{ Readable = $true; Libraries = @($libraries); OnChange = @($onChange) }
}

function Find-RequiredLevelCall {
    <#
    .SYNOPSIS
        How a script changes required levels. Returns only column names, levels and counts. Sends nothing.
    .DESCRIPTION
        Direct: getAttribute("<column>") and setRequiredLevel("<level>") in the same statement. Calls: all
        setRequiredLevel calls. Mentions: whether the column's name is in the script as a quoted text.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Script, [string]$Column)
    $pattern = 'getAttribute\(\s*[''"](?<column>[a-z][a-z0-9_]{0,63})[''"]\s*\)[^;{}]{0,120}?setRequiredLevel\(\s*[''"]?(?<level>[A-Za-z]*)'
    $direct = @(foreach ($match in [regex]::Matches($Script, $pattern)) {
            "$($match.Groups['column'].Value): $($match.Groups['level'].Value.ToLowerInvariant())"
        }) | Sort-Object -Unique
    return [pscustomobject]@{
        Calls = [regex]::Matches($Script, 'setRequiredLevel\s*\(').Count
        Direct = @($direct)
        Mentions = [bool]($Column -and [regex]::IsMatch($Script, "['""]$([regex]::Escape($Column))['""]"))
    }
}

function Get-FormScriptList {
    # The JavaScript libraries of the table's active main and quick create forms, with what they do to required
    # levels. Library code is never returned. Rows are only libraries with a finding; NotRead names the others.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [string]$Column)
    $forms = Read-D365Table -Session $Session -Entity 'systemforms' -Top 100 -Select 'name', 'type', 'formactivationstate', 'formxml' `
        -Where "objecttypecode eq text:$Table"
    $active = @($forms.Rows | Where-Object { $script:FormTypes.ContainsKey([string]$_['type']) -and [string]$_['formactivationstate'] -eq '1' })
    $usedBy = [ordered]@{}
    $onChange = @{}
    $notRead = [System.Collections.Generic.List[string]]::new()
    foreach ($form in $active) {
        $formName = Get-SafeText -Text ([string]$form['name']) -MaxLength 80
        $parsed = ConvertFrom-FormXml -FormXml ([string]$form['formxml']) -Column $Column
        if (-not $parsed.Readable) { $notRead.Add("form $formName (its definition couldn't be read)"); continue }
        foreach ($library in $parsed.Libraries) {
            if (-not $usedBy.Contains($library)) { $usedBy[$library] = [System.Collections.Generic.List[string]]::new() }
            $usedBy[$library].Add($formName)
        }
        foreach ($library in $parsed.OnChange) { $onChange[$library] = $true }
    }
    $queue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($library in $usedBy.Keys) { $queue.Enqueue($library) }
    $seen = @{}
    $read = 0
    $requested = 0
    $skipped = 0
    $rows = [System.Collections.Generic.List[object]]::new()
    while ($queue.Count) {
        $library = $queue.Dequeue()
        if ($seen.ContainsKey($library)) { continue }
        $seen[$library] = $true
        if ($library -match $script:NotScript) { $skipped++; continue }
        $shown = Get-SafeText -Text $library -MaxLength 150
        if ($requested -ge $script:MaxLibraries) { $notRead.Add("$shown (more than $($script:MaxLibraries) libraries)"); continue }
        $requested++
        try {
            $found = @((Read-D365Table -Session $Session -Entity 'webresourceset' -Top 2 -Select 'name', 'webresourcetype', 'content', 'dependencyxml' `
                        -Where "name eq text:$library").Rows)
        } catch { $notRead.Add("$shown (not read: $(Get-D365ErrorStatus -ErrorRecord $_))"); continue }
        if ($found.Count -ne 1) { $notRead.Add("$shown ($($found.Count) web resources have this name)"); continue }
        # Type 3 is a script. A missing type is read as a script, so that nothing is skipped by mistake.
        if ($found[0].ContainsKey('webresourcetype') -and $null -ne $found[0]['webresourcetype'] -and [string]$found[0]['webresourcetype'] -ne '3') { $skipped++; continue }
        $content = [string]$found[0]['content']
        if ($content.Length -gt $script:MaxScriptLength) { $notRead.Add("$shown (too large: $($content.Length) characters)"); continue }
        try { $text = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($content)) }
        catch { $notRead.Add("$shown (its content couldn't be decoded)"); continue }
        $read++
        $dependencies = ConvertTo-SafeXml -Text ([string]$found[0]['dependencyxml'])
        if ($dependencies) {
            foreach ($node in $dependencies.SelectNodes("//*[local-name()='Library']")) {
                $name = $node.GetAttribute('name')
                if ($name -and -not $seen.ContainsKey($name)) {
                    if (-not $usedBy.Contains($name)) { $usedBy[$name] = [System.Collections.Generic.List[string]]::new() }
                    $usedBy[$name].Add("dependency of $shown")
                    $queue.Enqueue($name)
                }
            }
        }
        $calls = Find-RequiredLevelCall -Script $text -Column $Column
        $finding = if ($Column) {
            $direct = @($calls.Direct | Where-Object { $_ -like "${Column}:*" })
            if ($direct.Count) { "sets the required level of $Column ($(@($direct | ForEach-Object { $_.Split(': ')[-1] }) -join ', '))" }
            elseif ($calls.Calls -and $calls.Mentions) { "calls setRequiredLevel $($calls.Calls) times and names $Column, but not in the same statement: it may set it" }
            elseif ($calls.Calls) { '' }
            else { '' }
        } elseif ($calls.Direct.Count) { "sets required levels: $($calls.Direct -join ', ')" }
        elseif ($calls.Calls) { "calls setRequiredLevel $($calls.Calls) times without a column name in the same statement" }
        else { '' }
        if ($Column -and $onChange.ContainsKey($library)) {
            $finding = (@($finding, "runs when $Column changes") | Where-Object { $_ }) -join '; '
        }
        if (-not $finding) { continue }
        $usingForms = @($usedBy[$library])
        $rows.Add([pscustomobject]@{
                Library = $shown
                Forms = (@($usingForms | Select-Object -First 3) -join ', ') + $(if ($usingForms.Count -gt 3) { " and $($usingForms.Count - 3) more" } else { '' })
                Finding = $finding
            })
    }
    $summary = "$($active.Count) active main and quick create forms, $($usedBy.Count - $skipped) script libraries: $read read, $($notRead.Count) not read" +
    $(if ($skipped) { "; $skipped other files skipped" } else { '' })
    return [pscustomobject]@{ Rows = @($rows); Summary = $summary; NotRead = @($notRead); HasMore = $forms.HasMore }
}

function ConvertFrom-BusinessRule {
    <#
    .SYNOPSIS
        The columns that one business rule makes required or optional, shows an error on, or checks. Sends nothing.
    .DESCRIPTION
        Reads only the element and attribute names of the rule definition (xaml): SetFieldRequiredLevel and SetMessage
        with ControlId, and GetEntityProperty with Attribute. Values in the rule are never returned.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Table', Justification = 'Used in the $columns script block')]
    param([AllowEmptyString()][string]$Xaml, [Parameter(Mandatory)][string]$Table)
    $empty = [pscustomobject]@{ Readable = $false; Required = @(); Optional = @(); Recommended = @(); Message = @(); Condition = @() }
    $document = ConvertTo-SafeXml -Text $Xaml
    if ($null -eq $document) { return $empty }
    $columns = { param([string]$Element, [string]$Attribute, [string]$Level)
        $found = foreach ($node in $document.SelectNodes("//*[local-name()='$Element']")) {
            if ($Level -and $node.GetAttribute('RequiredLevel') -ne $Level) { continue }
            $entity = $node.GetAttribute('EntityName')
            if ($entity -and $entity -ne $Table) { continue }
            $name = $node.GetAttribute($Attribute)
            if ($name -cmatch $script:LogicalName) { $name }
        }
        return @($found | Sort-Object -Unique)
    }
    return [pscustomobject]@{
        Readable = $true
        Required = @(& $columns 'SetFieldRequiredLevel' 'ControlId' 'Required')
        Optional = @(& $columns 'SetFieldRequiredLevel' 'ControlId' 'None')
        Recommended = @(& $columns 'SetFieldRequiredLevel' 'ControlId' 'Recommended')
        Message = @(& $columns 'SetMessage' 'ControlId' '')
        Condition = @(& $columns 'GetEntityProperty' 'Attribute' '')
    }
}

function Get-RuleScope {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Row)
    if ([string]$Row['processtriggerscope'] -eq '2') { return 'Entity (forms and server)' }
    if ($Row['processtriggerformid']) { return 'One form' }
    return 'All forms'
}

function Get-BusinessRuleList {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [string]$Column)
    $read = Read-D365Table -Session $Session -Entity 'workflows' -Top 200 `
        -Select 'name', 'processtriggerscope', 'processtriggerformid', 'xaml' `
        -Where @('category eq number:2', 'statecode eq number:1', 'type eq number:1', "primaryentity eq text:$Table") -OrderBy 'name'
    # type 1 is the rule's definition. An active rule with scope Entity also has a copy with type 2 (activation).
    $rules = foreach ($row in @($read.Rows)) {
        $parsed = ConvertFrom-BusinessRule -Xaml ([string]$row['xaml']) -Table $Table
        $name = Get-SafeText -Text ([string]$row['name']) -MaxLength 120
        if (-not $parsed.Readable) {
            [pscustomobject]@{ Rule = $name; Scope = Get-RuleScope -Row $row; Effect = 'definition not readable'; Condition = '' }
            continue
        }
        $mentions = @($parsed.Required + $parsed.Optional + $parsed.Recommended + $parsed.Message + $parsed.Condition)
        if ($mentions.Count -eq 0) {
            # Every rule has a condition. So the definition is in a form that this module doesn't know, and the
            # rule might still be the cause.
            [pscustomobject]@{ Rule = $name; Scope = Get-RuleScope -Row $row; Effect = 'definition not understood'; Condition = '' }
            continue
        }
        if ($Column) { if ($mentions -notcontains $Column) { continue } }
        elseif (@($parsed.Required + $parsed.Message).Count -eq 0) { continue }
        $effects = @(
            if ($parsed.Required) { "makes required: $($parsed.Required -join ', ')" }
            if ($parsed.Recommended) { "makes recommended: $($parsed.Recommended -join ', ')" }
            if ($parsed.Optional) { "makes optional: $($parsed.Optional -join ', ')" }
            if ($parsed.Message) { "shows an error on: $($parsed.Message -join ', ')" }
        )
        [pscustomobject]@{
            Rule = $name; Scope = Get-RuleScope -Row $row
            Effect = $effects.Count ? ($effects -join '; ') : 'only checks the column in its condition'
            Condition = $parsed.Condition -join ', '
        }
    }
    return [pscustomobject]@{ Rows = @($rules); HasMore = $read.HasMore }
}

function Get-PluginStepList {
    # Active plug-in steps on Create and Update of the table. Never requests the step configuration.
    # Rows can be empty. HasMore means that some steps weren't read.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Table, [string]$Column)
    $hasMore = $false
    $steps = foreach ($message in 'Create', 'Update') {
        $messages = @((Read-D365Table -Session $Session -Entity 'sdkmessages' -Select 'sdkmessageid' -Where "name eq text:$message" -Top 2).Rows)
        if ($messages.Count -ne 1) { throw (New-D365Error -Status 'failed' -Message "The $message message wasn't found once. Plug-in steps weren't read.") }
        $filterRead = Read-D365Table -Session $Session -Entity 'sdkmessagefilters' -Select 'sdkmessagefilterid' -Top 5 `
            -Where @("primaryobjecttypecode eq text:$Table", "_sdkmessageid_value eq guid:$($messages[0]['sdkmessageid'])")
        if ($filterRead.HasMore) { $hasMore = $true }
        foreach ($filter in @($filterRead.Rows)) {
            $read = Read-D365Table -Session $Session -Entity 'sdkmessageprocessingsteps' -Top $script:MaxStepsRead `
                -Select 'name', 'stage', 'mode', 'filteringattributes', 'ishidden', 'rank', '_plugintypeid_value' `
                -Where @("_sdkmessagefilterid_value eq guid:$($filter['sdkmessagefilterid'])", 'statecode eq number:0') -OrderBy 'stage', 'rank'
            if ($read.HasMore) { $hasMore = $true }
            foreach ($row in @($read.Rows)) {
                if ([string]$row['ishidden'] -match '"Value"\s*:\s*true' -or $row['ishidden'] -eq $true) { continue }
                $filtering = [string]$row['filteringattributes']
                $watches = if ($message -eq 'Create' -or -not $filtering) { 'all columns' }
                elseif ($Column -and ($filtering -split ',' | ForEach-Object Trim) -contains $Column) { 'yes' }
                elseif ($Column) { 'no' } else { Get-SafeText -Text $filtering -MaxLength 200 }
                [pscustomobject]@{
                    Message = $message
                    Step = Get-SafeText -Text ([string]$row['name']) -MaxLength 150
                    Stage = Get-SafeText -Text ([string]$(if ($row['stage@label']) { $row['stage@label'] } else { $row['stage'] })) -MaxLength 40
                    Mode = Get-SafeText -Text ([string]$(if ($row['mode@label']) { $row['mode@label'] } else { $row['mode'] })) -MaxLength 40
                    Columns = $watches
                }
            }
        }
    }
    return [pscustomobject]@{ Rows = @($steps); HasMore = $hasMore }
}

function Get-D365ColumnRequirement {
    <#
    .SYNOPSIS
        Why a Dataverse column is required, or which columns of a table are required. Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Table (logical name, such as account), Column (logical name; without it, all required columns).
        Each part has its own status, so a part that can't be read is never shown as "nothing found".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = [ordered]@{
        Environment = $Environment; Type = ''; Host = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Table = ''; Column = ''; Columns = @(); Keys = 'not read'; BusinessRules = 'not read'; RulesCut = 'not read'; PluginSteps = 'not read'
        StepsCut = 'not read'; FormScripts = 'not read'; FormScriptsRead = 'not read'; NotChecked = $script:NotChecked
    }
    $session = $null
    try {
        $table = [string]$Query['Table']
        $column = [string]$Query['Column']
        if ($table -cnotmatch $script:LogicalName) {
            throw (New-D365Error -Status 'config-error' -Message 'Give the table as its logical name in lowercase, such as account. Nothing was sent.')
        }
        if ($column -and $column -cnotmatch $script:LogicalName) {
            throw (New-D365Error -Status 'config-error' -Message 'Give the column as its logical name in lowercase, such as accountnumber. Nothing was sent.')
        }
        $result.Table = $table
        $result.Column = $column
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        $result.Environment = $session.Environment
        $result.Type = $session.Type
        $result.Host = $session.Host
        $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"

        $answer = Invoke-D365MetadataRead -Session $session -Table $table -Part Attributes `
            -Select 'LogicalName', 'AttributeType', 'RequiredLevel', 'AttributeOf', 'DisplayName'
        if ($answer -isnot [System.Collections.IDictionary] -or $answer['value'] -isnot [System.Collections.IList]) {
            throw (New-D365Error -Status 'failed' -Message 'The table definition came back in an unexpected form. Nothing is shown.')
        }
        $definitions = @($answer['value'] | Where-Object { $_ -is [System.Collections.IDictionary] })
        if ($column) {
            $definitions = @($definitions | Where-Object { [string]$_['LogicalName'] -ceq $column })
            if ($definitions.Count -eq 0) {
                throw (New-D365Error -Status 'not-found' -Message "The table $table has no column '$column'. Use the logical name, not the display name.")
            }
        } else {
            $definitions = @($definitions | Where-Object {
                    -not $_['AttributeOf'] -and $_['RequiredLevel'] -is [System.Collections.IDictionary] -and [string]$_['RequiredLevel']['Value'] -ne 'None'
                })
        }
        $result.Columns = @($definitions | Sort-Object { [string]$_['LogicalName'] } | ForEach-Object {
                $level = $_['RequiredLevel'] -is [System.Collections.IDictionary] ? [string]$_['RequiredLevel']['Value'] : ''
                [pscustomobject]@{
                    Column = [string]$_['LogicalName']; Name = Get-LabelText -Label $_['DisplayName']
                    Type = Get-SafeText -Text ([string]$_['AttributeType']) -MaxLength 40
                    Level = $script:LevelMeaning.ContainsKey($level) ? $level : 'unknown'
                    Meaning = $script:LevelMeaning.ContainsKey($level) ? $script:LevelMeaning[$level] : 'The required level could not be read.'
                }
            })

        $parts = [ordered]@{
            Keys = {
                $keys = Invoke-D365MetadataRead -Session $session -Table $table -Part Keys -Select 'LogicalName', 'KeyAttributes', 'EntityKeyIndexStatus'
                $list = @(@($keys['value']) | Where-Object { $_ -is [System.Collections.IDictionary] } | ForEach-Object {
                        $keyColumns = @($_['KeyAttributes'] | ForEach-Object { [string]$_ } | Where-Object { $_ -cmatch $script:LogicalName })
                        if (-not $column -or $keyColumns -contains $column) {
                            "$(Get-SafeText -Text ([string]$_['LogicalName']) -MaxLength 100): $($keyColumns -join ', ') ($(Get-SafeText -Text ([string]$_['EntityKeyIndexStatus']) -MaxLength 30))"
                        }
                    })
                , $list
            }
            BusinessRules = {
                $list = Get-BusinessRuleList -Session $session -Table $table -Column $column
                $result.RulesCut = $list.HasMore ? 'yes: only the first 200 active rules were read' : 'no'
                , @($list.Rows)
            }
            PluginSteps = {
                $list = Get-PluginStepList -Session $session -Table $table -Column $column
                $result.StepsCut = $list.HasMore ? "yes: only the first $($script:MaxStepsRead) active steps of a message were read" : 'no'
                # @(): a table without steps must give an empty list, not nothing.
                , @($list.Rows)
            }
            FormScripts = {
                $list = Get-FormScriptList -Session $session -Table $table -Column $column
                $shownNotRead = @($list.NotRead | Select-Object -First 5) + @(if ($list.NotRead.Count -gt 5) { "and $($list.NotRead.Count - 5) more" })
                $result.FormScriptsRead = $list.Summary + $(if ($list.NotRead.Count) { ". Not read: $($shownNotRead -join '; ')" } else { '' }) +
                $(if ($list.HasMore) { '. Only the first 100 forms of the table were read' } else { '' })
                , @($list.Rows)
            }
        }
        # get_Keys(): one part is named Keys, and $parts.Keys would return that part.
        foreach ($name in @($parts.get_Keys())) {
            try { $result[$name] = & $parts[$name] }
            catch { $result[$name] = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)" }
        }
        $result.Note = 'Business rules set Business Required only on forms: on the server, that action is ignored. A rule ' +
        'with scope Entity can still refuse a save through the API with an error message. Nothing found in a part doesn''t ' +
        'prove that nothing else requires the column: see NotChecked.'
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Columns = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'ConvertFrom-BusinessRule', 'ConvertFrom-FormXml', 'Find-RequiredLevelCall', 'Get-D365ColumnRequirement'
