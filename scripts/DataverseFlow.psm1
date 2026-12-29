#Requires -Version 7.4
<#
    DataverseFlow - reads Power Automate cloud flows that are stored in Dataverse, for the data-read skill. Read-only.

    Flows are rows of the workflow table (category 5). Their definition is the JSON text in clientdata. Runs of
    solution flows are in the flowrun table. All requests go through Invoke-D365DataRead in D365Skills.psm1, so they
    are GET requests to tables only. Import D365Skills.psm1 and DataRead.psm1 first.

    A definition can contain secrets: keys in addresses, HTTP headers and bodies, and record values. So the summary
    shows only names, types, operations, table names, connection reference names, environment variable names and
    link addresses without their query. Never show the clientdata text itself.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Numbers of the "When a row is added, modified or deleted" trigger. The trigger creates a row in the Callback
# Registration table, and Microsoft documents these choices for that table (message, scope and runas columns).
$script:ChangeTypes = @{
    1 = 'Added'; 2 = 'Deleted'; 3 = 'Modified'; 4 = 'Added or Modified'; 5 = 'Added or Deleted'
    6 = 'Modified or Deleted'; 7 = 'Added or Modified or Deleted'
}
$script:Scopes = @{ 1 = 'User'; 2 = 'BusinessUnit'; 3 = 'ParentChildBusinessUnit'; 4 = 'Organization' }
$script:RunAsUsers = @{ 1 = 'Modifying user'; 2 = 'Row owner'; 3 = 'Flow owner' }
$script:FlowStates = @{ Off = 0; On = 1; Suspended = 2 }
$script:PlainName = '\A[A-Za-z0-9_]{1,128}\z'
$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
$script:LabelSuffix = '@OData.Community.Display.V1.FormattedValue'
$script:FlowFields = @(
    'name', 'workflowid', 'statecode', 'ismanaged', 'modifiedon', '_ownerid_value', 'modernflowtype', 'clientdata',
    'clientdataiscompressed'
)
$script:MaxFlowsRead = 1000
$script:RunNote = 'Only flows in a solution save their runs in Dataverse. Runs are kept only for a limited time, ' +
'and Microsoft says that this history can miss some runs. Each run belongs to the flow owner, so this account may ' +
"not see all of them. So no runs here doesn't mean that the flow didn't run: check the run history in Power Automate."

function ConvertTo-SafeLink {
    <#
    .SYNOPSIS
        An address from a flow definition without the parts that can be a key. Sends nothing.
    .DESCRIPTION
        The caller has already cut the query. Some addresses, such as incoming webhooks, have their key in the path.
        So a part of the path that is 16 characters or longer, has a digit and has no space is replaced by (...).
        That also hides IDs, which nobody needs here. It is a pattern, not proof that no key is left.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Link)
    $found = [regex]::Match($Link, '\A(?<start>https?://[^/]+)(?<path>/.*)?\z')
    if (-not $found.Success) { return '(address not shown)' }
    $segments = foreach ($segment in $found.Groups['path'].Value.Split('/')) {
        $plain = $segment -replace '%[0-9A-Fa-f]{2}', ' '
        if ($plain.Length -ge 16 -and $plain -match '[0-9]' -and $plain -notmatch ' ') { '(...)' } else { $segment }
    }
    return Get-SafeText -Text ($found.Groups['start'].Value + ($segments -join '/')) -MaxLength 200
}

function Get-JsonChild {
    [CmdletBinding()]
    [OutputType([System.Text.Json.JsonElement])]
    param([AllowNull()][object]$Element, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Element -or $Element.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return $null }
    $child = [System.Text.Json.JsonElement]::new()
    if ($Element.TryGetProperty($Name, [ref]$child)) { return $child }
    return $null
}

function Get-JsonText {
    # A string or a number as text. Anything else is empty.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Element)
    if ($null -eq $Element) { return '' }
    switch ($Element.ValueKind) {
        'String' { return $Element.GetString() }
        'Number' { return $Element.GetRawText() }
        default { return '' }
    }
}

function Get-PlainName {
    # A table, connector or action name, but only if it is a plain name. An expression could contain data.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Element)
    $text = Get-JsonText -Element $Element
    if (-not $text) { return '' }
    if ($text -match $script:PlainName) { return $text }
    return '(expression)'
}

function Get-ChoiceText {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Element, [Parameter(Mandatory)][hashtable]$Labels)
    $text = Get-JsonText -Element $Element
    if ($text -notmatch '\A[0-9]{1,3}\z') { return $text ? '(expression)' : '' }
    $number = [int]$text
    return $Labels.ContainsKey($number) ? "$number ($($Labels[$number]))" : "$number"
}

function Get-FlowHost {
    # Connector and operation of a trigger or step.
    [CmdletBinding()]
    param([AllowNull()][object]$Inputs)
    $hostElement = Get-JsonChild -Element $Inputs -Name 'host'
    $apiId = Get-JsonText -Element (Get-JsonChild -Element $hostElement -Name 'apiId')
    $connector = if ($apiId) { ($apiId -split '/')[-1] } else { '' }
    return [pscustomobject]@{
        Connector = $connector -match $script:PlainName ? $connector : ($connector ? '(expression)' : '')
        Operation = Get-PlainName -Element (Get-JsonChild -Element $hostElement -Name 'operationId')
        ChildFlow = Get-JsonText -Element (Get-JsonChild -Element $hostElement -Name 'workflowReferenceName')
    }
}

function Get-JsonStringValue {
    # All string values in a JSON element, without recursion limits on the call stack.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Element)
    $stack = [System.Collections.Generic.Stack[System.Text.Json.JsonElement]]::new()
    $stack.Push($Element)
    while ($stack.Count -gt 0) {
        $item = $stack.Pop()
        switch ($item.ValueKind) {
            'String' { $item.GetString() }
            'Object' { foreach ($property in $item.EnumerateObject()) { $stack.Push($property.Value) } }
            'Array' { foreach ($value in $item.EnumerateArray()) { $stack.Push($value) } }
        }
    }
}

function Add-FlowStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Actions,
        [AllowEmptyString()][string]$Parent,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$List,
        [int]$Depth = 0
    )
    if ($Depth -gt 40 -or $Actions.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return }
    foreach ($action in $Actions.EnumerateObject()) {
        $name = Get-SafeText -Text $action.Name -MaxLength 120
        $path = $Parent ? "$Parent > $name" : $name
        $value = $action.Value
        $inputs = Get-JsonChild -Element $value -Name 'inputs'
        $stepHost = Get-FlowHost -Inputs $inputs
        $parameters = Get-JsonChild -Element $inputs -Name 'parameters'
        $childFlow = $stepHost.ChildFlow -match $script:GuidPattern ? $stepHost.ChildFlow : ''
        $List.Add([pscustomobject]@{
                Name = $name; Path = $path; Type = Get-PlainName -Element (Get-JsonChild -Element $value -Name 'type')
                Connector = $stepHost.Connector; Operation = $stepHost.Operation
                Table = Get-PlainName -Element (Get-JsonChild -Element $parameters -Name 'entityName')
                ChildFlow = $childFlow
            })
        $nested = Get-JsonChild -Element $value -Name 'actions'
        if ($null -ne $nested) { Add-FlowStep -Actions $nested -Parent $path -List $List -Depth ($Depth + 1) }
        $otherwise = Get-JsonChild -Element (Get-JsonChild -Element $value -Name 'else') -Name 'actions'
        if ($null -ne $otherwise) { Add-FlowStep -Actions $otherwise -Parent "$path > else" -List $List -Depth ($Depth + 1) }
        $default = Get-JsonChild -Element (Get-JsonChild -Element $value -Name 'default') -Name 'actions'
        if ($null -ne $default) { Add-FlowStep -Actions $default -Parent "$path > default" -List $List -Depth ($Depth + 1) }
        $cases = Get-JsonChild -Element $value -Name 'cases'
        if ($null -ne $cases -and $cases.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
            foreach ($case in $cases.EnumerateObject()) {
                $caseActions = Get-JsonChild -Element $case.Value -Name 'actions'
                $caseName = Get-SafeText -Text $case.Name -MaxLength 60
                if ($null -ne $caseActions) {
                    Add-FlowStep -Actions $caseActions -Parent "$path > $caseName" -List $List -Depth ($Depth + 1)
                }
            }
        }
    }
}

function ConvertFrom-FlowDefinition {
    <#
    .SYNOPSIS
        Summarizes the clientdata text of one cloud flow. Sends nothing.
    .DESCRIPTION
        Shows triggers, steps, connection references, environment variable names and link addresses. Values of
        parameters, headers and bodies are never shown, and addresses lose their query. A definition that can't be
        read has the status 'unreadable', never an empty summary.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyString()][string]$ClientData,
        [ValidateRange(1, 5000)][int]$MaxActions = 200
    )
    $result = [ordered]@{
        Status = 'ok'; Note = ''; Triggers = @(); Actions = @(); ActionCount = 0; ConnectionReferences = @()
        EnvironmentVariables = @(); Links = @()
    }
    $unreadable = {
        param([string]$Reason)
        $result.Status = 'unreadable'
        $result.Note = "$Reason Nothing in it was read."
        return [pscustomobject]$result
    }
    if (-not $ClientData) { return & $unreadable 'The flow has no definition text.' }
    $document = $null
    # The default limit is 64 levels. A definition with many nested steps can be deeper.
    $options = [System.Text.Json.JsonDocumentOptions]::new()
    $options.MaxDepth = 256
    try { $document = [System.Text.Json.JsonDocument]::Parse($ClientData, $options) }
    catch { return & $unreadable "The definition isn't valid JSON." }
    try {
        $properties = Get-JsonChild -Element $document.RootElement -Name 'properties'
        $definition = Get-JsonChild -Element $properties -Name 'definition'
        $triggers = Get-JsonChild -Element $definition -Name 'triggers'
        if ($null -eq $triggers -or $triggers.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
            return & $unreadable 'The definition has no triggers.'
        }

        $result.Triggers = @(foreach ($trigger in $triggers.EnumerateObject()) {
                $value = $trigger.Value
                $inputs = Get-JsonChild -Element $value -Name 'inputs'
                $triggerHost = Get-FlowHost -Inputs $inputs
                $parameters = Get-JsonChild -Element $inputs -Name 'parameters'
                $parameter = { param([string]$Name) Get-JsonChild -Element $parameters -Name "subscriptionRequest/$Name" }
                $table = Get-PlainName -Element (& $parameter 'entityname')
                $columns = Get-JsonText -Element (& $parameter 'filteringattributes')
                $columns = if (-not $columns) { '' }
                elseif ($columns -match '\A[A-Za-z0-9_, ]{1,2000}\z') { (($columns -split ',') | ForEach-Object Trim | Where-Object { $_ }) -join ',' }
                else { '(expression)' }
                $recurrence = Get-JsonChild -Element $value -Name 'recurrence'
                $schedule = ''
                if ($null -ne $recurrence) {
                    $interval = Get-JsonText -Element (Get-JsonChild -Element $recurrence -Name 'interval')
                    $frequency = Get-PlainName -Element (Get-JsonChild -Element $recurrence -Name 'frequency')
                    $schedule = Get-SafeText -Text "every $interval $frequency" -MaxLength 60
                }
                [pscustomobject]@{
                    Name = Get-SafeText -Text $trigger.Name -MaxLength 120
                    Type = Get-PlainName -Element (Get-JsonChild -Element $value -Name 'type')
                    Kind = Get-PlainName -Element (Get-JsonChild -Element $value -Name 'kind')
                    Connector = $triggerHost.Connector; Operation = $triggerHost.Operation
                    Table = $table -eq 'none' ? '' : $table
                    ChangeType = Get-ChoiceText -Element (& $parameter 'message') -Labels $script:ChangeTypes
                    Scope = Get-ChoiceText -Element (& $parameter 'scope') -Labels $script:Scopes
                    RunAs = Get-ChoiceText -Element (& $parameter 'runas') -Labels $script:RunAsUsers
                    SelectColumns = $columns
                    FilterRows = Get-SafeText -Text (Get-JsonText -Element (& $parameter 'filterexpression')) -MaxLength 300
                    ActionName = Get-PlainName -Element (& $parameter 'sdkmessagename')
                    Schedule = $schedule
                }
            })

        $steps = [System.Collections.Generic.List[object]]::new()
        $actions = Get-JsonChild -Element $definition -Name 'actions'
        if ($null -ne $actions) { Add-FlowStep -Actions $actions -Parent '' -List $steps }
        $result.ActionCount = $steps.Count
        $result.Actions = @($steps | Select-Object -First $MaxActions)

        $references = Get-JsonChild -Element $properties -Name 'connectionReferences'
        if ($null -ne $references -and $references.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
            $result.ConnectionReferences = @(foreach ($reference in $references.EnumerateObject()) {
                    $connection = Get-JsonChild -Element $reference.Value -Name 'connection'
                    [pscustomobject]@{
                        Key = Get-SafeText -Text $reference.Name -MaxLength 128
                        Connector = Get-PlainName -Element (Get-JsonChild -Element (Get-JsonChild -Element $reference.Value -Name 'api') -Name 'name')
                        Source = Get-PlainName -Element (Get-JsonChild -Element $reference.Value -Name 'runtimeSource')
                        LogicalName = Get-PlainName -Element (Get-JsonChild -Element $connection -Name 'connectionReferenceLogicalName')
                    }
                })
        }

        # Names of environment variables and addresses, from all text in the definition. Only the scheme, host and
        # path of an address are kept: the query can hold a key, such as sig= or code=. ConvertTo-SafeLink also
        # hides the parts of the path that look like a key.
        $variables = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        $links = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
        foreach ($text in Get-JsonStringValue -Element $definition) {
            foreach ($match in [regex]::Matches($text, "parameters\('([^'\p{C}]{1,200})'\)")) {
                $name = $match.Groups[1].Value
                if (-not $name.StartsWith('$')) { $null = $variables.Add((Get-SafeText -Text $name -MaxLength 200)) }
            }
            foreach ($match in [regex]::Matches($text, 'https?://[A-Za-z0-9.-]{1,253}(?::[0-9]{1,5})?(?:/[^\s"''?#<>{}|\\^`\[\]]*)?')) {
                $link = $match.Value.TrimEnd('.', ',', ')', ';')
                if ($link -notmatch '\Ahttps?://schema\.management\.azure\.com/') {
                    $null = $links.Add((ConvertTo-SafeLink -Link $link))
                }
            }
        }
        $result.EnvironmentVariables = @($variables)
        $result.Links = @($links | Select-Object -First 30)
        if ($links.Count -gt 30) { $result.Note = "The definition has $($links.Count) different addresses. Only 30 are shown." }
        return [pscustomobject]$result
    } finally { if ($document) { $document.Dispose() } }
}

function ConvertFrom-FlowJsonValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Element)
    switch ($Element.ValueKind) {
        'String' { return $Element.GetString() }
        'Number' { return $Element.GetRawText() }
        'True' { return $true }
        'False' { return $false }
        'Null' { return $null }
        default { return $Element.GetRawText() }
    }
}

function Read-D365Table {
    <#
    .SYNOPSIS
        One read of one Dataverse table or F&O entity, through Invoke-D365DataRead. Rows are hashtables, labels are
        "<field>@label". An unexpected answer is an error, never an empty list.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Entity,
        [string[]]$Select = @(),
        [string[]]$Where = @(),
        [string[]]$OrderBy = @(),
        [Parameter(Mandatory)][int]$Top,
        [switch]$Count,
        [switch]$AllCompanies   # F&O only
    )
    $json = Invoke-D365DataRead -Session $Session -Entity $Entity -Select $Select -Where $Where -OrderBy $OrderBy -Top $Top -Count:$Count `
        -AllCompanies:$AllCompanies
    $document = [System.Text.Json.JsonDocument]::Parse($json)
    try {
        $list = Get-JsonChild -Element $document.RootElement -Name 'value'
        if ($null -eq $list -or $list.ValueKind -ne [System.Text.Json.JsonValueKind]::Array) {
            throw (New-D365Error -Status 'failed' -Message "The service returned an unexpected answer for $Entity. No data is shown.")
        }
        $total = Get-JsonText -Element (Get-JsonChild -Element $document.RootElement -Name '@odata.count')
        $received = $list.GetArrayLength()
        $rows = foreach ($item in $list.EnumerateArray()) {
            if ($item.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
                throw (New-D365Error -Status 'failed' -Message "The service returned a row of $Entity that could not be read.")
            }
            $row = @{}
            foreach ($property in $item.EnumerateObject()) {
                $name = $property.Name
                if ($name.EndsWith($script:LabelSuffix, [StringComparison]::Ordinal)) {
                    $name = $name.Substring(0, $name.Length - $script:LabelSuffix.Length) + '@label'
                } elseif ($name.Contains('@')) { continue }
                $row[$name] = ConvertFrom-FlowJsonValue -Element $property.Value
            }
            $row
        }
        return [pscustomobject]@{
            Rows = @($rows | Select-Object -First $Top)
            HasMore = $null -ne (Get-JsonChild -Element $document.RootElement -Name '@odata.nextLink') -or $received -gt $Top
            # The "or more" limits of a Dataverse count don't apply to F&O.
            Total = ConvertTo-TotalText -Total $total -System $Session.System
        }
    } finally { $document.Dispose() }
}

function Get-RowText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Row, [Parameter(Mandatory)][string]$Name, [int]$MaxLength = 150)
    if (-not $Row.ContainsKey($Name) -or $null -eq $Row[$Name]) { return '' }
    return Get-SafeText -Text ([string]$Row[$Name]) -MaxLength $MaxLength
}

function ConvertTo-FlowRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Row)
    $state = Get-RowText -Row $Row -Name 'statecode@label'
    $id = Get-RowText -Row $Row -Name 'workflowid'
    return [pscustomobject]@{
        Name = Get-RowText -Row $Row -Name 'name'
        Id = $id -match $script:GuidPattern ? $id : ''
        State = $state ? $state : (Get-RowText -Row $Row -Name 'statecode')
        Managed = $Row['ismanaged'] -eq $true ? 'yes' : 'no'
        Modified = Get-RowText -Row $Row -Name 'modifiedon'
        Owner = Get-RowText -Row $Row -Name '_ownerid_value@label' -MaxLength 100
    }
}

function Get-FlowSummary {
    # The definition summary of one row, or $null with a reason when it can't be read.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Row, [int]$MaxActions = 200)
    if ($Row['clientdataiscompressed'] -eq $true) {
        return [pscustomobject]@{ Status = 'unreadable'; Note = 'The definition is stored compressed, and this version reads only plain text.' }
    }
    return ConvertFrom-FlowDefinition -ClientData ([string]$Row['clientdata']) -MaxActions $MaxActions
}

function Format-FlowTrigger {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Summary)
    if ($Summary.Status -ne 'ok') { return "not read: $($Summary.Note)" }
    $texts = foreach ($trigger in @($Summary.Triggers)) {
        if ($trigger.Operation -eq 'SubscribeWebhookTrigger') { "Dataverse $($trigger.Table): $($trigger.ChangeType)" }
        elseif ($trigger.Operation -eq 'BusinessEventsTrigger') { "Dataverse action $($trigger.ActionName)" }
        elseif ($trigger.Type -eq 'Recurrence') { "Schedule $($trigger.Schedule)".Trim() }
        elseif ($trigger.Type -eq 'Request') { "Started by a call ($($trigger.Kind))" }
        elseif ($trigger.Operation) { "$($trigger.Connector) $($trigger.Operation)" }
        else { $trigger.Type }
    }
    return ($texts -join '; ')
}

function New-FlowResult {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Environment)
    return [ordered]@{
        Environment = $Environment; Type = ''; Host = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
    }
}

function Set-FlowSessionInfo {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result, [Parameter(Mandatory)][pscustomobject]$Session)
    $Result.Environment = $Session.Environment
    $Result.Type = $Session.Type
    $Result.Host = $Session.Host
    $Result.ReadAs = "$($Session.AccountAlias) ($($Session.Account))"
}

function Assert-FlowName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Flow)
    # Not \p{C}: it also matches the two halves of a character such as an emoji, and flow names have them.
    if (-not $Flow -or $Flow.Length -gt 200 -or $Flow -match '[\p{Cc}\p{Cf}\p{Co}\p{Cn}]') {
        throw (New-D365Error -Status 'config-error' -Message (
                'Give the exact flow name (up to 200 characters, without line breaks or invisible characters) or its ID. Nothing was sent.'))
    }
}

function Find-FlowRow {
    # The flow definitions with this exact name or ID. Up to 10.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Flow)
    $match = $Flow -match $script:GuidPattern ? "workflowid eq guid:$Flow" : "name eq text:$Flow"
    return Read-D365Table -Session $Session -Entity 'workflows' -Select $script:FlowFields -Top 10 `
        -Where @('category eq number:5', 'type eq number:1', $match)
}

function Resolve-FlowMatch {
    # Sets the status when there isn't exactly one flow. Returns the row, or $null.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Result,
        [Parameter(Mandatory)][pscustomobject]$Read,
        [Parameter(Mandatory)][string]$Flow
    )
    $rows = @($Read.Rows)
    if ($rows.Count -eq 1 -and -not $Read.HasMore) { return $rows[0] }
    if ($rows.Count -eq 0) {
        $Result.Status = 'not-found'
        $Result.Note = "No cloud flow with the exact name or ID '$(Get-SafeText -Text $Flow)' is visible to this account " +
        "in $($Result.Environment). It may not exist, or it isn't shared with this account. Search for a part of the name."
        return $null
    }
    $Result.Status = 'several-found'
    $Result.Note = 'Several flows have this name. Choose one by its ID. Nothing else was read.'
    $Result.Matches = @($rows | ForEach-Object { ConvertTo-FlowRow -Row $_ })
    return $null
}

function Get-D365FlowList {
    <#
    .SYNOPSIS
        Lists the cloud flows of one environment with their triggers. Read-only. Never signs in.
    .DESCRIPTION
        Query keys: Name (part of the name), State (On, Off, Suspended), Table (table names: a flow is listed if its
        trigger or a step uses one of them), Solution (unique name of a solution), Top (rows to show, 1 to 200).
        It reads up to 1000 flows. HasMore means that the rows are only a part: more flows match than are shown
        (see Matching), or the list was cut at 1000 (see Note).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-FlowResult -Environment $Environment
    $result.Rows = @(); $result.Matching = 0; $result.HasMore = $false
    $session = $null
    try {
        $top = $Query.ContainsKey('Top') ? [int]$Query['Top'] : 50
        if ($top -lt 1 -or $top -gt 200) { throw (New-D365Error -Status 'config-error' -Message 'Top must be 1 to 200. Nothing was sent.') }
        $where = [System.Collections.Generic.List[string]]::new()
        $where.Add('category eq number:5'); $where.Add('type eq number:1')
        if ($Query['Name']) { $where.Add("name contains text:$($Query['Name'])") }
        if ($Query['State']) {
            if (-not $script:FlowStates.ContainsKey([string]$Query['State'])) {
                throw (New-D365Error -Status 'config-error' -Message "State must be On, Off or Suspended. Nothing was sent.")
            }
            $where.Add("statecode eq number:$($script:FlowStates[[string]$Query['State']])")
        }
        $tables = @($Query['Table'] | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
        foreach ($table in $tables) {
            if ($table -notmatch $script:PlainName) {
                throw (New-D365Error -Status 'config-error' -Message "'$(Get-SafeText -Text $table)' isn't a table name. Nothing was sent.")
            }
        }
        if ($Query['Solution'] -and $Query['Solution'] -notmatch '\A[A-Za-z0-9_]{1,100}\z') {
            throw (New-D365Error -Status 'config-error' -Message 'Use the unique name of the solution, such as contoso_automation. Nothing was sent.')
        }

        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-FlowSessionInfo -Result $result -Session $session
        $members = $null
        if ($Query['Solution']) {
            $solutions = Read-D365Table -Session $session -Entity 'solutions' -Select 'solutionid', 'friendlyname' -Top 2 `
                -Where @("uniquename eq text:$($Query['Solution'])")
            if (@($solutions.Rows).Count -ne 1) {
                $result.Status = 'not-found'
                $result.Note = "No solution with the unique name '$($Query['Solution'])' is visible to this account. Check the unique name, not the display name."
                return [pscustomobject]$result
            }
            $components = Read-D365Table -Session $session -Entity 'solutioncomponents' -Select 'objectid' -Top $script:MaxFlowsRead `
                -Where @("_solutionid_value eq guid:$(@($solutions.Rows)[0]['solutionid'])", 'componenttype eq number:29')
            $members = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($component in @($components.Rows)) { $null = $members.Add([string]$component['objectid']) }
            $result.HasMore = $components.HasMore
        }
        $read = Read-D365Table -Session $session -Entity 'workflows' -Select $script:FlowFields -Where $where -OrderBy 'name' -Top $script:MaxFlowsRead
        $result.HasMore = $result.HasMore -or $read.HasMore
        $isCut = $result.HasMore
        $notSearched = 0
        $rows = foreach ($row in @($read.Rows)) {
            if ($null -ne $members -and -not $members.Contains([string]$row['workflowid'])) { continue }
            $summary = Get-FlowSummary -Row $row -MaxActions 5000
            $flow = ConvertTo-FlowRow -Row $row
            $flow | Add-Member -NotePropertyName Trigger -NotePropertyValue (Format-FlowTrigger -Summary $summary)
            if ($tables.Count -gt 0) {
                if ($summary.Status -ne 'ok') { $notSearched++; continue }
                $use = @()
                if (@($summary.Triggers | Where-Object { $_.Table -and $tables -contains $_.Table }).Count -gt 0) { $use += 'trigger' }
                if (@($summary.Actions | Where-Object { $_.Table -and $tables -contains $_.Table }).Count -gt 0) { $use += 'steps' }
                if ($use.Count -eq 0) { continue }
                $flow | Add-Member -NotePropertyName TableUse -NotePropertyValue ($use -join ', ')
            }
            $flow
        }
        $rows = @($rows)
        $result.Matching = $rows.Count
        $result.Rows = @($rows | Select-Object -First $top)
        # Also when only the first rows are shown.
        $result.HasMore = $isCut -or $rows.Count -gt $top
        $notes = @(
            if ($isCut) { "Only the first $($script:MaxFlowsRead) flows or solution components were read, so more flows can match." }
            if ($notSearched -gt 0) {
                "$notSearched flow(s) have a definition that could not be read. They were left out, so they can still use the table: " +
                'list the flows without a table to see them.'
            }
            if ($tables.Count -gt 0) {
                'Flows are only one kind of automation: classic workflows, business rules, plug-ins and dual-write weren''t checked.'
            }
        )
        $result.Note = $notes -join ' '
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-D365FlowDetail {
    <#
    .SYNOPSIS
        Shows one cloud flow: its triggers, steps, connection references and whether they have a connection.
        Read-only. Never guesses between flows with the same name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Flow
    )
    $result = New-FlowResult -Environment $Environment
    $result.Flow = $null; $result.Definition = $null; $result.ConnectionReferences = @(); $result.ChildFlows = @()
    $result.Matches = @()
    $session = $null
    try {
        Assert-FlowName -Flow $Flow
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-FlowSessionInfo -Result $result -Session $session
        $row = Resolve-FlowMatch -Result $result -Read (Find-FlowRow -Session $session -Flow $Flow) -Flow $Flow
        if ($null -eq $row) { return [pscustomobject]$result }
        $result.Flow = ConvertTo-FlowRow -Row $row
        $summary = Get-FlowSummary -Row $row
        $result.Definition = $summary
        if ($summary.Status -ne 'ok') {
            $result.Note = "The definition wasn't read: $($summary.Note)"
            return [pscustomobject]$result
        }
        $names = @($summary.ConnectionReferences | Where-Object { $_.LogicalName -match $script:PlainName } | ForEach-Object LogicalName)
        $known = @{}
        $isPartial = $false
        if ($names.Count -gt 0) {
            $references = Read-D365Table -Session $session -Entity 'connectionreferences' -Top $script:MaxFlowsRead `
                -Select 'connectionreferencelogicalname', 'connectionreferencedisplayname', 'connectionid', 'statecode'
            foreach ($reference in @($references.Rows)) { $known[[string]$reference['connectionreferencelogicalname']] = $reference }
            $isPartial = $references.HasMore
        }
        $result.ConnectionReferences = @(foreach ($reference in @($summary.ConnectionReferences)) {
                $connected = if ($reference.LogicalName -notmatch $script:PlainName) {
                    "no connection reference (connection source: $(if ($reference.Source) { $reference.Source } else { 'not given' }))"
                } elseif ($known.ContainsKey($reference.LogicalName)) {
                    $known[$reference.LogicalName]['connectionid'] ? 'yes' : 'no'
                } elseif ($isPartial) { 'not checked: too many connection references' }
                else { 'not found: this account may not see it' }
                [pscustomobject]@{
                    LogicalName = $reference.LogicalName; Connector = $reference.Connector; Connected = $connected
                }
            })
        # Names of child flows: one read each, for the first few.
        $childIds = @($summary.Actions | Where-Object ChildFlow | ForEach-Object ChildFlow | Sort-Object -Unique)
        $result.ChildFlows = @(foreach ($childId in $childIds) {
                $childName = 'not read: only the first 5 child flows are looked up'
                if ([array]::IndexOf($childIds, $childId) -lt 5) {
                    $child = Read-D365Table -Session $session -Entity 'workflows' -Select 'name', 'statecode' -Top 1 `
                        -Where @("workflowid eq guid:$childId")
                    $childName = if (@($child.Rows).Count -eq 1) {
                        "$(Get-RowText -Row @($child.Rows)[0] -Name 'name') ($(Get-RowText -Row @($child.Rows)[0] -Name 'statecode@label'))"
                    } else { 'not found: this account may not see it' }
                }
                [pscustomobject]@{ Id = $childId; Name = $childName }
            })
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Definition = $null
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-D365FlowRun {
    <#
    .SYNOPSIS
        Shows the runs of one cloud flow that Dataverse saved, newest first. Read-only.
    .DESCRIPTION
        Query keys: Failed (only failed runs), Since (a day, yyyy-MM-dd, in UTC), Top (1 to 50). No runs never means
        that the flow didn't run: see the note in the result.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Flow,
        [Parameter(Mandatory)][hashtable]$Query
    )
    $result = New-FlowResult -Environment $Environment
    $result.Flow = $null; $result.Rows = @(); $result.HasMore = $false; $result.Total = 'not counted'
    $result.RunHistory = 'not read'; $result.Matches = @()
    $session = $null
    try {
        Assert-FlowName -Flow $Flow
        $top = $Query.ContainsKey('Top') ? [int]$Query['Top'] : 20
        if ($top -lt 1 -or $top -gt 50) { throw (New-D365Error -Status 'config-error' -Message 'Top must be 1 to 50. Nothing was sent.') }
        $day = [datetime]::MinValue
        if ($Query['Since'] -and -not [datetime]::TryParseExact([string]$Query['Since'], 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, 'None', [ref]$day)) {
            throw (New-D365Error -Status 'config-error' -Message 'Since must be a day, such as 2026-01-31. Nothing was sent.')
        }
        $session = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        Set-FlowSessionInfo -Result $result -Session $session
        $row = Resolve-FlowMatch -Result $result -Read (Find-FlowRow -Session $session -Flow $Flow) -Flow $Flow
        if ($null -eq $row) { return [pscustomobject]$result }
        $result.Flow = ConvertTo-FlowRow -Row $row
        $where = @("_workflow_value eq guid:$($result.Flow.Id)")
        if ($Query['Failed']) { $where += 'status eq text:Failed' }
        if ($Query['Since']) { $where += "starttime ge date:$($Query['Since'])" }
        $runs = Read-D365Table -Session $session -Entity 'flowruns' -Where $where -OrderBy 'starttime desc' -Top $top -Count `
            -Select 'name', 'status', 'starttime', 'endtime', 'duration', 'triggertype', 'errorcode', 'errormessage'
        $result.HasMore = $runs.HasMore
        $result.Total = $runs.Total
        $result.Rows = @(foreach ($run in @($runs.Rows)) {
                [pscustomobject]@{
                    Run = Get-RowText -Row $run -Name 'name' -MaxLength 80
                    Status = Get-RowText -Row $run -Name 'status' -MaxLength 40
                    Start = Get-RowText -Row $run -Name 'starttime'
                    End = Get-RowText -Row $run -Name 'endtime'
                    DurationMs = Get-RowText -Row $run -Name 'duration'
                    Trigger = Get-RowText -Row $run -Name 'triggertype' -MaxLength 40
                    ErrorCode = Get-RowText -Row $run -Name 'errorcode' -MaxLength 100
                    ErrorMessage = Get-RowText -Row $run -Name 'errormessage' -MaxLength 500
                }
            })
        try {
            $organization = Read-D365Table -Session $session -Entity 'organizations' -Select 'flowruntimetoliveinseconds' -Top 1
            $seconds = @($organization.Rows).Count -eq 1 ? [string]@($organization.Rows)[0]['flowruntimetoliveinseconds'] : ''
            $result.RunHistory = if ($seconds -notmatch '\A[0-9]{1,10}\z') { 'unknown' }
            elseif ([long]$seconds -eq 0) { 'turned off (not saved in Dataverse)' }
            elseif ([long]$seconds % 86400 -eq 0) { "kept for $([long]$seconds / 86400) days" }
            else { "kept for $seconds seconds" }
        } catch {
            $result.RunHistory = "not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)"
        }
        $result.Note = $script:RunNote
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'ConvertFrom-FlowDefinition', 'Get-D365FlowList', 'Get-D365FlowDetail', 'Get-D365FlowRun',
    'Read-D365Table', 'ConvertTo-SafeLink'
