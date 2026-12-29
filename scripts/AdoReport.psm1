#Requires -Version 7.4
<#
    AdoReport - open and recently changed Azure DevOps work items for one or more projects.

    Rules that keep the report honest:
      - a project that could not be read gets a status, never zero items;
      - a truncated or partly read project is marked 'incomplete';
      - "open" comes from state categories per work item type, not from state names;
      - the date of a change is System.ChangedDate of that update. revisedDate is NOT the change date:
        it is when the next revision replaced this one, and 9999-01-01 for the newest revision.
    All reads go through D365Skills.psm1. Import that module first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:BatchSize = 200
$script:WiqlLimit = 19999   # Azure DevOps stops at 20,000 results

# Test and review artifacts are not project work.
$script:ExcludedTypes = @(
    'Test Case', 'Test Plan', 'Test Suite', 'Shared Steps', 'Shared Parameter',
    'Code Review Request', 'Code Review Response', 'Feedback Request', 'Feedback Response'
)

$script:DetailFields = @(
    'System.Id', 'System.TeamProject', 'System.WorkItemType', 'System.Title', 'System.State', 'System.AssignedTo',
    'System.ChangedDate', 'System.CreatedDate', 'System.IterationPath', 'System.Tags',
    'Microsoft.VSTS.Common.Priority', 'System.Parent'
)

# Fields that change automatically, or that the report already shows in another way.
$script:NoiseFieldPattern = '^(System\.(Id|Rev|RevisedDate|AuthorizedDate|AuthorizedAs|ChangedDate|ChangedBy|' +
'CreatedDate|CreatedBy|PersonId|Watermark|CommentCount|History|Reason|AreaId|IterationId|NodeName|IsDeleted|' +
'AreaLevel\d+|IterationLevel\d+|BoardColumn|BoardColumnDone|BoardLane|State|AssignedTo|Title)|' +
'Microsoft\.VSTS\.Common\.(StateChangeDate|Activated(Date|By)|Closed(Date|By)|Resolved(Date|By)|Priority|' +
'StackRank|BacklogPriority)|WEF_.+)$'

function Get-ReportWindow {
    <#
    .SYNOPSIS
        Calculates the exact reporting period. Start is included, End is not.
    .DESCRIPTION
        Days: the last N x 24 hours. ThisWeek: from the first day of this week at 00:00 until now.
        Since/Until: whole calendar days in the time zone; Until is included.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [int]$Days = 7,
        [switch]$ThisWeek,
        [string]$Since,
        [string]$Until,
        [DayOfWeek]$WeekStart = 'Monday',
        [TimeZoneInfo]$TimeZone = [TimeZoneInfo]::Local,
        [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow
    )
    $Now = $Now.ToUniversalTime()
    $toUtc = {
        param([datetime]$LocalDate)
        $date = [datetime]::SpecifyKind($LocalDate.Date, 'Unspecified')
        # Some time zones change their clocks at midnight, so 00:00 may not exist that day.
        while ($TimeZone.IsInvalidTime($date)) { $date = $date.AddMinutes(30) }
        [DateTimeOffset]::new([TimeZoneInfo]::ConvertTimeToUtc($date, $TimeZone))
    }
    $readDate = {
        param([string]$Text, [string]$Name)
        $date = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($Text, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, 'None', [ref]$date)) {
            throw "$Name must be a date like 2026-01-31."
        }
        $date
    }

    $end = $Now
    if ($Since) {
        $start = & $toUtc (& $readDate $Since 'Since')
        if ($Until) {
            $untilEnd = & $toUtc (& $readDate $Until 'Until').AddDays(1)
            if ($untilEnd -lt $end) { $end = $untilEnd }
        }
        $label = if ($Until) { "$Since to $Until" } else { "since $Since" }
    } elseif ($Until) {
        throw 'Until needs Since.'
    } elseif ($ThisWeek) {
        $today = [TimeZoneInfo]::ConvertTime($Now, $TimeZone).Date
        $start = & $toUtc $today.AddDays( - ((7 + [int]$today.DayOfWeek - [int]$WeekStart) % 7))
        $label = "this week (starts on $WeekStart)"
    } else {
        if ($Days -lt 1 -or $Days -gt 366) { throw 'Days must be from 1 to 366.' }
        $start = $Now.AddDays(-$Days)
        $label = "last $Days days"
    }
    if ($start -ge $end) { throw 'The period is empty: its start is not before its end.' }
    return [pscustomobject]@{ Start = $start; End = $end; TimeZone = $TimeZone; Label = $label }
}

function Format-LocalTime {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value, [Parameter(Mandatory)][TimeZoneInfo]$TimeZone)
    if ($null -eq $Value) { return '' }
    return [TimeZoneInfo]::ConvertTime([DateTimeOffset]$Value, $TimeZone).ToString(
        'yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture)
}

function Get-DisplayName {
    # Identity fields arrive as an object or, in some answers, as plain text.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [string]) { return ($Value -replace '\s*<[^>]*>$', '') }
    return [string](Get-PropertyValue $Value 'displayName' '')
}

function Get-StateMap {
    # Maps "type|state" to its category, and lists the state names that are closed in every type that uses them,
    # and the names that are closed in at least one type.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session)

    $answer = Invoke-AdoRead -Session $Session -RelativeUrl 'wit/workitemtypes?api-version=7.1'
    $categories = @{}
    $typeNames = [System.Collections.Generic.List[string]]::new()
    $stateNames = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $openNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $closedNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($type in @(Get-PropertyValue $answer 'value' @())) {
        $typeNames.Add([string](Get-PropertyValue $type 'name' ''))
        foreach ($state in @(Get-PropertyValue $type 'states' @())) {
            $name = [string](Get-PropertyValue $state 'name' '')
            $category = [string](Get-PropertyValue $state 'category' '')
            if (-not $name -or -not $category) { continue }
            $null = $stateNames.Add($name)
            $categories["$(Get-PropertyValue $type 'name')|$name"] = $category
            if ($category -in @('Completed', 'Removed')) { $null = $closedNames.Add($name) }
            else { $null = $openNames.Add($name) }
        }
    }
    if ($categories.Count -eq 0) { throw 'Azure DevOps returned no work item states, so open items cannot be found.' }
    # ClosedNames: closed in at least one type. AlwaysClosedNames: closed in every type that has the name.
    $closedInSomeType = @($closedNames | Sort-Object)
    $closedNames.ExceptWith($openNames)
    return [pscustomobject]@{
        Categories = $categories; AlwaysClosedNames = @($closedNames); ClosedNames = $closedInSomeType
        TypeNames = $typeNames.ToArray(); StateNames = @($stateNames)
    }
}

function Test-IsClosed {
    # An unknown type or state counts as open, so nothing disappears from the report.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][pscustomobject]$StateMap,
        [AllowEmptyString()][string]$Type,
        [AllowEmptyString()][string]$State
    )
    return ($StateMap.Categories["$Type|$State"] -in @('Completed', 'Removed'))
}

function ConvertTo-WiqlList {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string[]]$Value)
    return (($Value | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', ')
}

function Get-QueryId {
    # Runs a WIQL query and returns at most -Top IDs. A missing result list is an error, not "no items".
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Where,
        [Parameter(Mandatory)][int]$Top
    )
    $query = 'SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND ' +
    "[System.WorkItemType] NOT IN ($(ConvertTo-WiqlList -Value $script:ExcludedTypes)) AND $Where " +
    'ORDER BY [System.ChangedDate] DESC, [System.Id] DESC'
    $answer = Invoke-AdoRead -Session $Session -Method POST -RelativeUrl "wit/wiql?api-version=7.1&`$top=$Top" `
        -Body (@{ query = $query } | ConvertTo-Json -Compress)
    if ($answer -isnot [System.Collections.IDictionary] -or -not $answer.Contains('workItems')) {
        throw 'The work item query returned no result list.'
    }
    foreach ($item in $answer['workItems']) { [int]$item['id'] }
}

function Get-WorkItemDetail {
    # Returns the items that could be read and how many could not (deleted or no permission in the meantime).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [AllowEmptyCollection()][int[]]$Id
    )
    $items = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $Id.Count; $i += $script:BatchSize) {
        $batch = @($Id[$i..([Math]::Min($i + $script:BatchSize, $Id.Count) - 1)])
        $body = @{ ids = $batch; fields = $script:DetailFields; errorPolicy = 'Omit' } | ConvertTo-Json -Compress
        $answer = Invoke-AdoRead -Session $Session -Method POST -RelativeUrl 'wit/workitemsbatch?api-version=7.1' -Body $body
        foreach ($item in @(Get-PropertyValue $answer 'value' @())) {
            if ($null -eq $item) { continue }
            $fields = Get-PropertyValue $item 'fields' @{}
            $itemId = [int](Get-PropertyValue $item 'id')
            $items.Add([pscustomobject]@{
                    Id          = $itemId
                    TeamProject = [string](Get-PropertyValue $fields 'System.TeamProject' '')
                    Type        = [string](Get-PropertyValue $fields 'System.WorkItemType' '')
                    Title       = [string](Get-PropertyValue $fields 'System.Title' '')
                    State       = [string](Get-PropertyValue $fields 'System.State' '')
                    AssignedTo  = Get-DisplayName -Value (Get-PropertyValue $fields 'System.AssignedTo')
                    Priority    = [string](Get-PropertyValue $fields 'Microsoft.VSTS.Common.Priority' '')
                    Iteration   = [string](Get-PropertyValue $fields 'System.IterationPath' '')
                    Tags        = [string](Get-PropertyValue $fields 'System.Tags' '')
                    Parent      = [int](Get-PropertyValue $fields 'System.Parent' 0)
                    ChangedDate = ConvertTo-UtcDate -Value (Get-PropertyValue $fields 'System.ChangedDate')
                    CreatedDate = ConvertTo-UtcDate -Value (Get-PropertyValue $fields 'System.CreatedDate')
                    Url         = "$($Session.WebUrl)/_workitems/edit/$itemId"
                })
        }
    }
    return [pscustomobject]@{ Items = $items.ToArray(); MissingCount = $Id.Count - $items.Count }
}

function Get-WorkItemUpdate {
    # Reads all updates of one work item, page by page.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][int]$Id
    )
    $skip = 0
    do {
        $answer = Invoke-AdoRead -Session $Session -RelativeUrl (
            "wit/workItems/$Id/updates?api-version=7.1&`$top=$($script:BatchSize)&`$skip=$skip")
        if ($answer -isnot [System.Collections.IDictionary] -or -not $answer.Contains('value')) {
            throw "The history of work item $Id has no result list."
        }
        $page = @($answer['value'])
        $page
        $skip += $page.Count
    } while ($page.Count -eq $script:BatchSize)
}

function ConvertTo-ChangeSummary {
    <#
    .SYNOPSIS
        Describes what changed in one work item during the period. $null when nothing changed in it.
    .DESCRIPTION
        An update without System.ChangedDate that only adds or removes links is ignored.
        If such an update changes fields, it is counted in UndatedFieldChanges and the project becomes 'incomplete'.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Item,
        [AllowEmptyCollection()][object[]]$Update,
        [Parameter(Mandatory)][pscustomobject]$Window,
        [Parameter(Mandatory)][pscustomobject]$StateMap,
        [switch]$IncludeCommentText
    )
    $undated = 0
    $dated = foreach ($entry in $Update) {
        $fields = Get-PropertyValue $entry 'fields' @{}
        $changedDate = ConvertTo-UtcDate -Value (
            Get-PropertyValue (Get-PropertyValue $fields 'System.ChangedDate') 'newValue')
        if ($null -eq $changedDate) {
            if (@($fields.Keys | Where-Object { $_ -notmatch $script:NoiseFieldPattern -or
                        $_ -in @('System.State', 'System.AssignedTo', 'System.Title', 'System.History',
                            'Microsoft.VSTS.Common.Priority') }).Count -gt 0) { $undated++ }
            continue
        }
        if ($changedDate -ge $Window.Start -and $changedDate -lt $Window.End) {
            [pscustomobject]@{ Date = $changedDate; Fields = $fields; Entry = $entry }
        }
    }
    $inPeriod = @($dated | Sort-Object -Property Date, { [int](Get-PropertyValue $_.Entry 'id' 0) })
    if ($inPeriod.Count -eq 0) {
        if ($undated -eq 0) { return $null }
        return [pscustomobject]@{ Item = $Item; UndatedFieldChanges = $undated; UpdateCount = 0 }
    }

    $states = [System.Collections.Generic.List[string]]::new()
    $people = [System.Collections.Generic.List[string]]::new()
    $comments = [System.Collections.Generic.List[string]]::new()
    $otherFields = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $edges = @{}   # field -> first old value and last new value in the period
    $commentCount = 0
    $isNew = $false
    foreach ($step in $inPeriod) {
        $isFirstRevision = ([int](Get-PropertyValue $step.Entry 'rev' 0) -eq 1)
        if ($isFirstRevision) { $isNew = $true }
        $person = Get-DisplayName -Value (Get-PropertyValue $step.Entry 'revisedBy')
        if ($person -and -not $people.Contains($person)) { $people.Add($person) }

        $history = [string](Get-PropertyValue (Get-PropertyValue $step.Fields 'System.History') 'newValue' '')
        if ($history) {
            $commentCount++
            if ($IncludeCommentText) { $comments.Add($history) }
        }
        $stateChange = Get-PropertyValue $step.Fields 'System.State'
        if ($null -ne $stateChange) {
            $oldState = [string](Get-PropertyValue $stateChange 'oldValue' '')
            if ($states.Count -eq 0 -and $oldState) { $states.Add($oldState) }
            $states.Add([string](Get-PropertyValue $stateChange 'newValue' ''))
        }
        foreach ($name in 'System.AssignedTo', 'System.Title', 'Microsoft.VSTS.Common.Priority') {
            $change = Get-PropertyValue $step.Fields $name
            if ($null -eq $change) { continue }
            $oldValue = Get-DisplayOrText -Name $name -Value (Get-PropertyValue $change 'oldValue')
            $newValue = Get-DisplayOrText -Name $name -Value (Get-PropertyValue $change 'newValue')
            if (-not $edges.ContainsKey($name)) { $edges[$name] = @{ Old = $oldValue; New = $newValue } }
            else { $edges[$name].New = $newValue }
        }
        if (-not $isFirstRevision) {
            foreach ($name in $step.Fields.Keys) {
                if ($name -notmatch $script:NoiseFieldPattern) { $null = $otherFields.Add(($name -split '\.')[-1]) }
            }
        }
    }

    $wasClosed = -not $isNew -and $states.Count -gt 0 -and
    (Test-IsClosed -StateMap $StateMap -Type $Item.Type -State $states[0])
    $isClosed = $states.Count -gt 0 -and (Test-IsClosed -StateMap $StateMap -Type $Item.Type -State $states[-1])
    $details = [System.Collections.Generic.List[string]]::new()
    if ($states.Count -gt 1) { $details.Add("State: $($states -join ' -> ')") }
    if (-not $isNew) {
        foreach ($name in 'System.AssignedTo', 'Microsoft.VSTS.Common.Priority', 'System.Title') {
            if (-not $edges.ContainsKey($name) -or $edges[$name].Old -ceq $edges[$name].New) { continue }
            $label = @{
                'System.AssignedTo' = 'Assigned to'; 'Microsoft.VSTS.Common.Priority' = 'Priority'; 'System.Title' = 'Title'
            }[$name]
            $old = if ($edges[$name].Old) { $edges[$name].Old } else { '(empty)' }
            $new = if ($edges[$name].New) { $edges[$name].New } else { '(empty)' }
            $details.Add("${label}: $old -> $new")
        }
    }
    if ($commentCount -gt 0) { $details.Add("Comments: $commentCount") }
    if ($otherFields.Count -gt 0) { $details.Add("Also changed: $($otherFields -join ', ')") }
    if ($details.Count -eq 0 -and -not $isNew) { $details.Add('Minor update (for example, backlog order)') }

    return [pscustomobject]@{
        Item = $Item; IsNew = $isNew
        IsClosed = ($isClosed -and -not $wasClosed); IsReopened = ($wasClosed -and -not $isClosed)
        Details = $details.ToArray(); CommentCount = $commentCount; CommentText = $comments.ToArray()
        People = $people.ToArray(); LastChange = $inPeriod[-1].Date
        UpdateCount = $inPeriod.Count; UndatedFieldChanges = $undated
    }
}

function Get-DisplayOrText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name, [AllowNull()][object]$Value)
    if ($Name -eq 'System.AssignedTo') { return (Get-DisplayName -Value $Value) }
    return [string]$Value
}

function Get-AdoProjectReport {
    <#
    .SYNOPSIS
        Reads open and changed work items of one Azure DevOps project. Never throws: check Status.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][pscustomobject]$Entry,
        [Parameter(Mandatory)][pscustomobject]$Window,
        [int]$MaxOpen = 2000,
        [int]$MaxChanged = 500,
        [switch]$IncludeCommentText
    )
    $report = New-ReportRow -Name $Config.Name -Folder $Config.Folder -Status 'ok' `
        -AdoProject "$($Entry.Organization)/$($Entry.Project)"
    $notes = [System.Collections.Generic.List[string]]::new()
    $session = $null
    try {
        $report.Account = (Resolve-D365SignIn -Config $Config -Purpose 'azureDevOps' -Entry $Entry).Account
        $session = New-AdoSession -Config $Config -Entry $Entry
        $stateMap = Get-StateMap -Session $session

        # Open items: the query removes names that are always closed; the type-specific check does the rest.
        $openWhere = if ($stateMap.AlwaysClosedNames.Count -gt 0) {
            "[System.State] NOT IN ($(ConvertTo-WiqlList -Value $stateMap.AlwaysClosedNames))"
        } else { "[System.State] <> ''" }
        $openIds = @(Get-QueryId -Session $session -Where $openWhere -Top ([Math]::Min($MaxOpen + 1, $script:WiqlLimit)))
        if ($openIds.Count -gt $MaxOpen -or $openIds.Count -ge $script:WiqlLimit) {
            $notes.Add("More than $MaxOpen open candidates; only the $MaxOpen most recently changed were read.")
            $openIds = @($openIds | Select-Object -First $MaxOpen)
        }
        $open = Get-WorkItemDetail -Session $session -Id $openIds
        if ($open.MissingCount -gt 0) { $notes.Add("$($open.MissingCount) open candidates could not be read.") }
        $openItems = @($open.Items | Where-Object {
                -not (Test-IsClosed -StateMap $stateMap -Type $_.Type -State $_.State) })

        # Changed items: without time precision WIQL compares dates, in the user's time zone. Ask for one day
        # more and filter by exact time here. No upper limit: an item changed later can also have changed
        # in the period.
        $sinceDate = $Window.Start.UtcDateTime.AddDays(-1).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
        $top = [Math]::Min($MaxChanged + 1000, $script:WiqlLimit)
        $changedIds = @(Get-QueryId -Session $session -Where "[System.ChangedDate] >= '$sinceDate'" -Top $top)
        $changed = Get-WorkItemDetail -Session $session -Id $changedIds
        if ($changed.MissingCount -gt 0) { $notes.Add("$($changed.MissingCount) changed items could not be read.") }
        $noDate = @($changed.Items | Where-Object { $null -eq $_.ChangedDate }).Count
        if ($noDate -gt 0) { $notes.Add("$noDate changed items have no change date.") }
        $candidates = @($changed.Items | Where-Object { $_.ChangedDate -and $_.ChangedDate -ge $Window.Start })
        if ($candidates.Count -gt $MaxChanged) {
            $notes.Add("More than $MaxChanged items to check for changes; only the $MaxChanged newest were checked.")
            $candidates = @($candidates | Sort-Object -Property ChangedDate -Descending | Select-Object -First $MaxChanged)
        } elseif ($changedIds.Count -ge $top) {
            $notes.Add("The query for changed items reached its limit ($top).")
        }

        $undated = 0
        $withoutHistory = [System.Collections.Generic.List[int]]::new()
        $changes = foreach ($item in $candidates) {
            try {
                $updates = @(Get-WorkItemUpdate -Session $session -Id $item.Id)
            } catch {
                # The item was deleted or moved after the list was read, or this account can't read its history.
                # One item must not turn the whole project into "not found". Any other problem stops the read.
                if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
                $withoutHistory.Add($item.Id)
                continue
            }
            $summary = ConvertTo-ChangeSummary -Item $item -Update $updates -Window $Window -StateMap $stateMap `
                -IncludeCommentText:$IncludeCommentText
            if ($null -ne $summary) { $undated += $summary.UndatedFieldChanges }
            if ($null -eq $summary -or $summary.UpdateCount -eq 0) {
                if ($item.ChangedDate -lt $Window.End) {
                    $notes.Add("Work item $($item.Id) changed in the period, but its history does not show how.")
                }
                continue
            }
            $summary
        }
        if ($undated -gt 0) { $notes.Add("$undated field changes have no date and are not in the report.") }
        if ($withoutHistory.Count -gt 0) {
            $notes.Add("The history of $($withoutHistory.Count) changed item(s) was not found, so their changes are not in the report: " +
                "$(($withoutHistory | Select-Object -First 20) -join ', ').")
        }

        $report.Open = @($openItems)
        $report.Changed = @($changes | Sort-Object -Property LastChange -Descending)
        if ($notes.Count -gt 0) { $report.Status = 'incomplete' }
        $report.Message = $notes -join ' '
    } catch {
        # Partial results are dropped, so they can't be mistaken for complete ones.
        $report.Open = $null
        $report.Changed = $null
        $report.Status = Get-D365ErrorStatus -ErrorRecord $_
        $report.Message = $_.Exception.Message
    } finally {
        if ($session) { Remove-AdoSession -Session $session }
    }
    return $report
}

function New-ReportRow {
    # Open and Changed stay $null until the project has been read, so "not read" never looks like zero.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string]$Folder,
        [string]$AdoProject,
        [Parameter(Mandatory)][string]$Status,
        [string]$Message,
        [string]$Account   # the configured account; shown as "Read as" only when the project was read
    )
    return [pscustomobject]@{
        Name = $Name; Folder = $Folder; AdoProject = $AdoProject; Status = $Status; Message = $Message
        Account = $Account; Open = $null; Changed = $null
    }
}

function ConvertTo-MarkdownText {
    # Work item text is untrusted: keep it on one line and prevent it from adding Markdown, links or HTML.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [int]$MaxLength = 300)
    if (-not $Text) { return '' }
    $clean = ($Text -replace '[\p{Cc}\p{Cf}\s]+', ' ').Trim()   # not \p{C}: that would also remove emoji
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength) + '...' }
    $clean = $clean.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;')
    $clean = $clean -replace '([\\`*_{}\[\]()#!|~])', '\$1'
    # No automatic links
    return ($clean -replace '(?i)\b(https?|ftp|mailto|xmpp|file):', '$1&#58;' -replace '(?i)\b(www)\.', '$1&#46;')
}

# Only these tags are removed from HTML. Everything else between < and >, such as <CustTable>, is text and stays.
$script:HtmlToken = [regex]::new(
    '<!--.*?-->|<(?<close>/?)(?<name>a|abbr|article|audio|b|big|blockquote|br|caption|center|cite|code|col|colgroup|dd|del|' +
    'div|dl|dt|em|embed|font|footer|h[1-6]|header|hr|i|iframe|img|ins|kbd|li|mark|ol|p|pre|q|s|samp|section|small|span|' +
    'strike|strong|sub|sup|table|tbody|td|tfoot|th|thead|tr|tt|u|ul|video|wbr|(?:o|w|v|m|st1):[a-z0-9]+)(?=[\s/>])' +
    '(?<attributes>(?>(?:[^>"'']+|"[^"]*"|''[^'']*'')*))>',
    [Text.RegularExpressions.RegexOptions]'IgnoreCase, Singleline, CultureInvariant', [timespan]::FromSeconds(5))

function Get-HtmlAttribute {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Attributes, [Parameter(Mandatory)][string]$Name)
    if ($Attributes -match "(?i)(?:^|[\s/""'])$Name\s*=\s*(?:""([^""]*)""|'([^']*)'|([^\s""'>]+))") {
        $value = @(foreach ($group in 1, 2, 3) { if ($Matches.ContainsKey($group)) { $Matches[$group] } })
        if ($value.Count -gt 0) { return [Net.WebUtility]::HtmlDecode($value[0]).Trim() }
    }
    return ''
}

function ConvertFrom-Html {
    # Reads the text once, from start to end. So encoded text such as &lt;b&gt; is decoded, but never treated as a tag.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Html)
    try { $tokens = @($script:HtmlToken.Matches($Html)) }
    catch [Text.RegularExpressions.RegexMatchTimeoutException] { return $Html }   # not pretty, but complete

    $builder = [Text.StringBuilder]::new()
    $openLinks = [System.Collections.Generic.Stack[object]]::new()
    $openLists = [System.Collections.Generic.Stack[int]]::new()   # next number, or -1 for a list without numbers
    $startLine = { if ($builder.Length -gt 0 -and $builder[$builder.Length - 1] -ne [char]10) { $null = $builder.Append("`n") } }
    $endLink = {
        $link = $openLinks.Pop()
        $label = $builder.ToString($link.Start, $builder.Length - $link.Start).Trim()
        if ($link.Address -and $label -ne $link.Address -and "mailto:$label" -ne $link.Address) {
            $null = $builder.Append(" ($($link.Address))")
        }
    }
    $position = 0
    foreach ($token in $tokens) {
        $null = $builder.Append([Net.WebUtility]::HtmlDecode($Html.Substring($position, $token.Index - $position)))
        $position = $token.Index + $token.Length
        $name = $token.Groups['name'].Value.ToLowerInvariant()
        $isClose = $token.Groups['close'].Value -eq '/'
        $attributes = $token.Groups['attributes'].Value
        if (-not $name) { continue }   # <!-- comment -->, which Azure DevOps doesn't show either
        if ($name -eq 'a') {
            if ($isClose) { if ($openLinks.Count -gt 0) { & $endLink } }
            else {
                # A mention already shows the name. # is a link inside the same page.
                $address = if ($attributes -match '(?i)\bdata-vss-mention\b') { '' } else { Get-HtmlAttribute -Attributes $attributes -Name 'href' }
                $openLinks.Push([pscustomobject]@{ Start = $builder.Length; Address = $(if ($address.StartsWith('#')) { '' } else { $address }) })
            }
        } elseif ($name -eq 'img') {
            $alt = Get-HtmlAttribute -Attributes $attributes -Name 'alt'
            $null = $builder.Append($(if ($alt -and $alt -ne 'image') { " [image: $alt] " } else { ' [image] ' }))
        } elseif ($name -in 'video', 'audio', 'iframe', 'embed') {
            if (-not $isClose) { $null = $builder.Append(' [embedded content] ') }
        } elseif ($name -eq 'br') { $null = $builder.Append("`n") }
        elseif ($name -in 'ol', 'ul') {
            & $startLine
            if ($isClose) { if ($openLists.Count -gt 0) { $null = $openLists.Pop() } }
            elseif ($name -eq 'ul') { $openLists.Push(-1) }
            else {
                $first = 1
                if (-not [int]::TryParse((Get-HtmlAttribute -Attributes $attributes -Name 'start'), [ref]$first) -or $first -lt 0) { $first = 1 }
                $openLists.Push($first)
            }
        } elseif ($name -eq 'li') {
            & $startLine
            if (-not $isClose) {
                $number = if ($openLists.Count -gt 0) { $openLists.Pop() } else { -1 }
                $null = $builder.Append($(if ($number -ge 0) { "$number. " } else { '- ' }))
                $openLists.Push($(if ($number -ge 0) { $number + 1 } else { -1 }))
            }
        } elseif ($name -match '^(article|blockquote|caption|center|dd|div|dl|dt|footer|h\d|header|hr|p|pre|section|table|tr)$') { & $startLine }
        elseif ($name -in 'td', 'th') { if ($isClose) { $null = $builder.Append('  ') } }
        elseif ($name -in 's', 'strike', 'del') { $null = $builder.Append('~~') }   # crossed out: it can change the meaning
        elseif ($name -eq 'sup') { if (-not $isClose) { $null = $builder.Append('^') } }   # 10^2, not 102
    }
    $null = $builder.Append([Net.WebUtility]::HtmlDecode($Html.Substring($position)))
    while ($openLinks.Count -gt 0) { & $endLink }
    return $builder.ToString()
}

function ConvertFrom-RichText {
    <#
    .SYNOPSIS
        Turns a text field or comment into plain text without losing words. Marks images, so that people know that
        something is missing.
    .PARAMETER Format
        The format that Azure DevOps reports. Only html is converted. markdown and every other value keep the text
        as it is, because guessing the format can remove text such as <CustTable> or "qty < 10".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [AllowEmptyString()][string]$Format = '')
    if (-not $Text) { return '' }
    $plain = $Text
    if ($Format -eq 'html') { $plain = ConvertFrom-Html -Html $Text }
    elseif ($Format -eq 'markdown') {
        $plain = $Text -replace '(!\[[^\]]{0,500}\](?=[(\[]))', '[image] $1' -replace '(?i)(<img\s)', '[image] $1'
    }
    $plain = $plain -replace "`r", '' -replace '[ \t\u00A0]+', ' ' -replace ' ?\n ?', "`n" -replace '\n{3,}', "`n`n"
    return $plain.Trim()
}

function Get-OpenSummary {
    <#
    .SYNOPSIS
        Counts open items by type and state, for example "Bug: Active 12, New 3; Task: New 7".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyCollection()][object[]]$Item)
    $types = foreach ($type in @($Item | Group-Object -Property Type | Sort-Object -Property Name)) {
        $states = foreach ($state in @($type.Group | Group-Object -Property State | Sort-Object -Property Count -Descending)) {
            "$($state.Name) $($state.Count)"
        }
        "$($type.Name): $($states -join ', ')"
    }
    return ($types -join '; ')
}

function ConvertTo-AdoReportMarkdown {
    <#
    .SYNOPSIS
        Builds the Markdown report: coverage, then changes, then the long lists of open items in an appendix.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][object[]]$Report,
        [Parameter(Mandatory)][pscustomobject]$Window
    )
    $zone = $Window.TimeZone
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Azure DevOps work items')
    $lines.Add('')
    $lines.Add(("**Period:** {0}, from {1} to {2} ({3})" -f $Window.Label,
            (Format-LocalTime -Value $Window.Start -TimeZone $zone),
            (Format-LocalTime -Value $Window.End -TimeZone $zone), $zone.Id))
    $lines.Add('')
    if (@($Report | Select-Object -ExpandProperty Name -Unique).Count -gt 1) {
        $lines.Add('> **Internal.** This report covers several projects. Do not send it to a client.')
        $lines.Add('')
    }
    $notRead = @($Report | Where-Object { $null -eq $_.Open -and $_.Status -ne 'duplicate' })
    $incomplete = @($Report | Where-Object { $_.Status -eq 'incomplete' })
    if ($notRead.Count -gt 0) {
        $names = ($notRead | ForEach-Object { ConvertTo-MarkdownText -Text $_.Name }) -join ', '
        $lines.Add("> **Not read: $names.** This does not mean that nothing changed there.")
        $lines.Add('')
    }
    if ($incomplete.Count -gt 0) {
        $names = ($incomplete | ForEach-Object { ConvertTo-MarkdownText -Text $_.Name }) -join ', '
        $lines.Add("> **Incomplete: $names.** Some items are missing.")
        $lines.Add('')
    }
    $lines.Add('## Coverage')
    $lines.Add('')
    $lines.Add('| Project | Azure DevOps | Read as | Status | Open | New | Closed | All changed | Note |')
    $lines.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- |')
    foreach ($row in $Report) {
        $counts = if ($null -eq $row.Open) { @('not read', 'not read', 'not read', 'not read') } else {
            @($row.Open.Count, @($row.Changed | Where-Object IsNew).Count,
                @($row.Changed | Where-Object IsClosed).Count, $row.Changed.Count)
        }
        $readAs = if ($null -eq $row.Open) { '' } else { ConvertTo-MarkdownText -Text $row.Account }
        $cells = @((ConvertTo-MarkdownText -Text $row.Name), (ConvertTo-MarkdownText -Text $row.AdoProject),
            $readAs, $row.Status) +
        $counts + @((ConvertTo-MarkdownText -Text $row.Message -MaxLength 600))
        $lines.Add("| $($cells -join ' | ') |")
    }

    foreach ($row in @($Report | Where-Object { $null -ne $_.Open })) {
        $lines.Add('')
        $lines.Add("## $(ConvertTo-MarkdownText -Text $row.Name): $(ConvertTo-MarkdownText -Text $row.AdoProject)")
        $groups = [ordered]@{
            'New'           = @($row.Changed | Where-Object IsNew)
            'Closed'        = @($row.Changed | Where-Object { $_.IsClosed -and -not $_.IsNew })
            'Reopened'      = @($row.Changed | Where-Object IsReopened)
            'Other changes' = @($row.Changed | Where-Object { -not ($_.IsNew -or $_.IsClosed -or $_.IsReopened) })
        }
        foreach ($group in $groups.GetEnumerator()) {
            if ($group.Value.Count -eq 0) { continue }
            $lines.Add('')
            $lines.Add("### $($group.Key) ($($group.Value.Count))")
            $lines.Add('')
            $lines.Add('| ID | Type | Title | State now | What changed | Who | Last change in period |')
            $lines.Add('| --- | --- | --- | --- | --- | --- | --- |')
            foreach ($change in $group.Value) {
                $item = $change.Item
                $details = @($change.Details)
                $details += foreach ($comment in $change.CommentText) {
                    # The history doesn't give the format. The HTML conversion removes only known tags, so words stay.
                    'Comment: ' + (ConvertFrom-RichText -Text $comment -Format 'html')
                }
                if ($change.IsNew -and $change.IsClosed) { $details = @('Created and closed in this period') + $details }
                $cells = @(
                    "[$($item.Id)]($($item.Url))", (ConvertTo-MarkdownText -Text $item.Type),
                    (ConvertTo-MarkdownText -Text $item.Title), (ConvertTo-MarkdownText -Text $item.State),
                    (($details | ForEach-Object { ConvertTo-MarkdownText -Text $_ }) -join '<br>'),
                    (ConvertTo-MarkdownText -Text ($change.People -join ', ')),
                    (Format-LocalTime -Value $change.LastChange -TimeZone $zone))
                $lines.Add("| $($cells -join ' | ') |")
            }
        }
        $lines.Add('')
        $lines.Add("### Open now: $($row.Open.Count)")
        $lines.Add('')
        $summary = if ($row.Open.Count -gt 0) { Get-OpenSummary -Item $row.Open } else { 'No open work items.' }
        $lines.Add((ConvertTo-MarkdownText -Text $summary -MaxLength 2000))
    }

    $lines.Add('')
    $lines.Add('# Appendix: open work items')
    foreach ($row in @($Report | Where-Object { $null -ne $_.Open -and $_.Open.Count -gt 0 })) {
        $lines.Add('')
        $lines.Add("## Open: $(ConvertTo-MarkdownText -Text $row.Name): $(ConvertTo-MarkdownText -Text $row.AdoProject)")
        $lines.Add('')
        $lines.Add('| ID | Type | Title | State | Priority | Assigned to | Iteration | Tags | Created | Changed |')
        $lines.Add('| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |')
        foreach ($item in $row.Open) {
            $cells = @(
                "[$($item.Id)]($($item.Url))", (ConvertTo-MarkdownText -Text $item.Type),
                (ConvertTo-MarkdownText -Text $item.Title), (ConvertTo-MarkdownText -Text $item.State),
                (ConvertTo-MarkdownText -Text $item.Priority), (ConvertTo-MarkdownText -Text $item.AssignedTo),
                (ConvertTo-MarkdownText -Text $item.Iteration), (ConvertTo-MarkdownText -Text $item.Tags),
                (Format-LocalTime -Value $item.CreatedDate -TimeZone $zone),
                (Format-LocalTime -Value $item.ChangedDate -TimeZone $zone))
            $lines.Add("| $($cells -join ' | ') |")
        }
    }
    $lines.Add('')
    $lines.Add('---')
    $lines.Add('')
    $lines.Add('Open = every state whose category is not Completed or Removed, so items in the Resolved category count as open. ' +
        '"Open now" is the state when the report was made. ' +
        "Not included: $($script:ExcludedTypes -join ', '); deleted items; items moved to another project; " +
        'link-only changes without a date.')
    return ($lines -join "`n") + "`n"
}

Export-ModuleMember -Function @(
    'ConvertTo-AdoReportMarkdown', 'Get-AdoProjectReport', 'Get-OpenSummary', 'Get-ReportWindow', 'New-ReportRow',
    # Also used by AdoWorkItem.psm1
    'ConvertFrom-RichText', 'ConvertTo-MarkdownText', 'Format-LocalTime', 'Get-DisplayName', 'Get-StateMap', 'Get-WorkItemDetail',
    'Get-WorkItemUpdate', 'Test-IsClosed'
)
