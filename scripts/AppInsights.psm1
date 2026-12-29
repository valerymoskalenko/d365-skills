#Requires -Version 7.4
<#
    AppInsights - reads the telemetry that an environment sends to Azure Application Insights, with KQL. Read-only.
    Today: Business Central. All requests go through D365Skills.psm1, which the calling script loads first.
    One resource can have the telemetry of several environments and customers. So every query gets its tables already
    limited to one tenant and environment, and the service itself limits the time. Text from the service is data.
#>
Set-StrictMode -Version Latest

$script:MaxPeriodDays = 90
$script:Tables = @('traces', 'pageViews', 'exceptions', 'requests', 'dependencies', 'customEvents', 'customMetrics',
    'availabilityResults', 'performanceCounters', 'browserTimings')

function ConvertTo-KqlText {
    # A value as a KQL string, so that it can't end the string and add to the query.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return "'" + (ConvertTo-OneLine -Text $Text).Replace('\', '\\').Replace("'", "\'") + "'"
}

function Assert-KqlQuery {
    # Refuses what could leave the tables that Get-KqlScope limits (tested with a real resource): search, find, a union
    # with *, and other resources. Also comments and a second result, which could hide something from this check.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Query)
    $fail = { param($Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    if ($Query.Length -gt 5000) { & $fail 'The query can have up to 5,000 characters.' }
    # Text in quotes is replaced first, so that a word in it isn't taken for an operator. A comment outside it is refused.
    $plain = [regex]::Replace($Query, '(?<comment>//)|@"[^"]*"|@''[^'']*''|"(?:\\.|[^"\\\r\n])*"|''(?:\\.|[^''\\\r\n])*''', {
            param($found) $found.Groups['comment'].Success ? '//' : '""' })
    if ($plain.Contains('//')) { & $fail 'Leave out comments (//).' }
    if ($plain -match '[''`]|(?<!")"(?!")') { & $fail 'A text in the query has no closing quote.' }
    if ($plain -match '(?im)^\s*\.') { & $fail 'Commands that start with a dot are not allowed.' }
    if ($plain -match '(?i)(^|[|;({=,]|\bin\b)\s*(search|find)\b') { & $fail 'search and find can read other environments. Use a table, such as traces, and where.' }
    if ($plain -match '(?i)\bunion\b[^|;)]*\*') { & $fail 'A union with * can read other environments. Name the tables, such as union traces, pageViews.' }
    if ($plain -match '(?i)\b(app|workspace|resource|cluster|database|table|arg|adx|externaldata|external_table|materialized_view|stored_query_result)\s*\(') {
        & $fail "$($Matches[1])() can read other resources. Use the tables of this resource."
    }
    if ($plain -match '(?i)\bevaluate\s+(?!(bag_unpack|pivot|autocluster|basket|diffpatterns)\b)') { & $fail 'This plugin of evaluate is not allowed.' }
    if ($plain -match '(?i)\|\s*render\b') { & $fail 'Leave out render: the result is a table.' }
    $clean = $Query.Trim().TrimEnd(';').Trim()
    if (-not $clean) { & $fail 'The query is empty.' }
    return $clean
}

function Get-KqlScope {
    # Every table again, limited to one Business Central environment. A query can't define them a second time: the service
    # refuses that. Both conditions are needed, because two customers can have an environment with the same name.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$TenantId, [Parameter(Mandatory)][string]$BcEnvironment)
    $condition = "tostring(customDimensions.aadTenantId) =~ $(ConvertTo-KqlText -Text $TenantId) and " +
    "tostring(customDimensions.environmentName) =~ $(ConvertTo-KqlText -Text $BcEnvironment)"
    return (($script:Tables | ForEach-Object { "let $_ = $_ | where $condition;" }) -join "`n") + "`n"
}

function Get-NamedQuery {
    # The queries for the usual questions. Each result is grouped, newest or slowest first.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Overview', 'Errors', 'Jobs', 'Slow')][string]$Show, [AllowEmptyString()][string]$Text)
    $value = { param($Name) "tostring(customDimensions.$Name)" }
    $words = $Text.Trim()
    $filter = $words ? " | where message has $(ConvertTo-KqlText -Text $words) or tostring(customDimensions) has $(ConvertTo-KqlText -Text $words)" : ''
    switch ($Show) {
        'Overview' {
            return "union traces, pageViews, exceptions$filter | summarize Count=count(), LastUtc=max(timestamp), Example=take_any(substring(message, 0, 120)) " +
            "by Table=itemType, EventId=$(& $value 'eventId') | order by Count desc"
        }
        'Errors' {
            return "traces | where customDimensions.eventId in ('RT0030', 'RT0031')$filter | summarize Count=count(), Users=dcount(user_Id), FirstUtc=min(timestamp), LastUtc=max(timestamp), " +
            "CallStack=take_any($(& $value 'alStackTrace')) by Message=iff(isempty($(& $value 'alErrorMessage')), message, $(& $value 'alErrorMessage')), Company=$(& $value 'companyName'), " +
            "Client=$(& $value 'clientType'), Object=strcat($(& $value 'alObjectType'), ' ', $(& $value 'alObjectId'), ' ', $(& $value 'alObjectName')), " +
            "Extension=strcat($(& $value 'extensionName'), ' ', $(& $value 'extensionVersion')) | order by LastUtc desc"
        }
        'Jobs' {
            return "traces | where customDimensions.eventId in ('AL0000HE7', 'AL0000JRG')$filter | summarize Failed=countif(customDimensions.eventId == 'AL0000HE7'), Stopped=countif(customDimensions.eventId == 'AL0000JRG'), " +
            "FirstUtc=min(timestamp), LastUtc=max(timestamp), CallStack=take_any($(& $value 'alJobQueueStacktrace')) by Job=strcat($(& $value 'alJobQueueObjectType'), ' ', $(& $value 'alJobQueueObjectId'), ' ', " +
            "$(& $value 'alJobQueueObjectName')), Description=$(& $value 'alJobQueueObjectDescription'), Company=$(& $value 'alJobQueueCompanyName') | order by LastUtc desc"
        }
        'Slow' {
            return "traces | where customDimensions.eventId in ('RT0005', 'RT0018', 'RT0006')$filter | extend Seconds=round(coalesce(totimespan(customDimensions.executionTime), totimespan(customDimensions.totalTime)) / 1s, 1) " +
            "| where Seconds >= 1 | summarize Count=count(), SlowestSeconds=max(Seconds), AverageSeconds=round(avg(Seconds), 1), LastUtc=max(timestamp) by Kind=case(customDimensions.eventId == 'RT0005', 'SQL query', " +
            "customDimensions.eventId == 'RT0006', 'Report', 'AL method'), What=iff(customDimensions.eventId == 'RT0005', substring($(& $value 'sqlStatement'), 0, 200), strcat($(& $value 'alObjectType'), ' ', " +
            "$(& $value 'alObjectId'), ' ', $(& $value 'alObjectName'), ' ', $(& $value 'alMethod'))), Extension=$(& $value 'extensionName'), Company=$(& $value 'companyName') | order by SlowestSeconds desc"
        }
    }
}

function ConvertTo-TelemetryTime {
    # A time in UTC that the user or Claude typed.
    [CmdletBinding()]
    [OutputType([DateTimeOffset])]
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Name)
    $formats = [string[]]@('yyyy-MM-dd', 'yyyy-MM-dd HH:mm', 'yyyy-MM-dd HH:mm:ss', "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss")
    $time = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParseExact(($Text.Trim() -creplace 'Z\z', ''), $formats, [cultureinfo]::InvariantCulture,
            [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$time)) {
        throw (New-D365Error -Status 'config-error' -Message "$Name must be a time in UTC, such as '2026-01-31 14:30'. Nothing was sent.")
    }
    return $time
}

function Get-D365TelemetryRow {
    <#
    .SYNOPSIS
        Runs one KQL query on the telemetry of one Business Central environment: a named one (Show) or your own (Kql).
    .DESCRIPTION
        Reads only the resource in telemetryResource of the environment, with the account in access.telemetry. The tables
        have only this tenant and environment, and the service applies the period. Without Since, reads the last 24 hours.
        Up to Top rows. HasMore says that there are more. No rows never means that nothing happened: the telemetry can be
        late, off or only partly turned on.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [string]$Show, [string]$Kql, [string]$Text, [string]$Since, [string]$Until,
        [ValidateRange(1, 50)][int]$Top = 20
    )
    $result = [ordered]@{
        Environment = $Environment; Type = ''; Resource = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        SinceUtc = $null; UntilUtc = $null; Rows = @(); HasMore = $false
    }
    try {
        $end = $Until ? (ConvertTo-TelemetryTime -Text $Until -Name Until) : [DateTimeOffset]::UtcNow
        $start = $Since ? (ConvertTo-TelemetryTime -Text $Since -Name Since) : $end.AddDays(-1)
        if ($end -le $start) { throw (New-D365Error -Status 'config-error' -Message 'Until must be later than Since. Nothing was sent.') }
        if (($end - $start).TotalDays -gt $script:MaxPeriodDays) {
            throw (New-D365Error -Status 'config-error' -Message "The period can have up to $($script:MaxPeriodDays) days. Nothing was sent.")
        }
        $result.SinceUtc = $start
        $result.UntilUtc = $end
        $query = $Kql ? (Assert-KqlQuery -Query $Kql) : (Get-NamedQuery -Show $Show -Text $Text)
        # The scope needs the tenant and the name of the environment, which only the configuration has.
        $body = { param($TenantId, $BcEnvironment) (Get-KqlScope -TenantId $TenantId -BcEnvironment $BcEnvironment) + $query + "`n| take $($Top + 1)" }
        $answer = Invoke-D365TelemetryRead -Config $Config -Environment $Environment -QueryBuilder $body -Start $start -End $end
        $result.Environment = $answer.Environment
        $result.Type = $answer.Type
        $result.Resource = $answer.Resource
        $result.ReadAs = $answer.ReadAs
        $content = $answer.Answer
        $tables = $content -is [System.Collections.IDictionary] ? $content['tables'] : $null
        $table = $tables -is [array] -and $tables.Count -gt 0 -and $tables[0] -is [System.Collections.IDictionary] ? $tables[0] : @{}
        $columns = $table['columns']
        $rows = $table['rows']
        if ($columns -isnot [array] -or $rows -isnot [array]) {
            throw (New-D365Error -Status 'failed' -Message 'Application Insights returned an unexpected answer. Nothing is shown.')
        }
        if ($content['error']) {
            # The service can send a part of the rows together with an error.
            $result.Status = 'incomplete'
            $result.Note = "Only a part of the result was read: $(Get-SafeText -Text ([string](Get-PropertyValue $content['error'] 'message' '')) -MaxLength 200)"
        }
        $names = @($columns | ForEach-Object { Get-SafeText -Text ([string](Get-PropertyValue $_ 'name' '')) -MaxLength 80 })
        $result.HasMore = $rows.Count -gt $Top
        $result.Rows = @(foreach ($row in $rows | Select-Object -First $Top) {
                $item = [ordered]@{}
                for ($i = 0; $i -lt $names.Count; $i++) {
                    $value = $row[$i]
                    $item[$names[$i]] = if ($names[$i] -match '(?i)stack' -and $value) {
                        @("$value" -split '\r?\n|\\(?="|\z)' | ForEach-Object { Get-SafeText -Text $_ -MaxLength 250 } | Where-Object { $_ } | Select-Object -First 12) -join "`n"
                    } elseif ($value -is [string]) { Get-SafeText -Text ($value -replace '\A(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)\.\d+Z\z', '$1Z') -MaxLength 600 }
                    elseif ($null -eq $value -or $value -is [ValueType]) { $value }
                    else { Get-SafeText -Text ($value | ConvertTo-Json -Depth 5 -Compress) -MaxLength 600 }
                }
                [pscustomobject]$item
            })
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Rows = @()
    }
    return [pscustomobject]$result
}

function Find-D365TelemetryResource {
    <#
    .SYNOPSIS
        Finds the Application Insights resource that a Business Central environment sends its telemetry to.
    .DESCRIPTION
        Asks the Business Central admin center for the environment (access.environmentAdmin), and then Azure for the resource
        with the same key (access.telemetry). The key stays inside D365Skills.psm1. Statuses: ok, no-telemetry (the
        environment sends none), not-found (it sends, but this account can't see the resource in Azure).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $result = [ordered]@{ Environment = $Environment; Type = ''; ReadAs = ''; Status = 'ok'; Note = ''; Resources = @() }
    try {
        $answer = Search-D365TelemetryResource -Config $Config -Environment $Environment
        foreach ($name in 'Environment', 'Type', 'ReadAs', 'Status', 'Note') { $result[$name] = $answer.$name }
        $result.Resources = @($answer.Resources | ForEach-Object {
                [pscustomobject][ordered]@{
                    Name = Get-SafeText -Text ([string](Get-PropertyValue $_ 'name' '')); ResourceGroup = Get-SafeText -Text ([string](Get-PropertyValue $_ 'resourceGroup' ''))
                    telemetryResource = Get-SafeText -Text ([string](Get-PropertyValue $_ 'id' '')) -MaxLength 500
                }
            })
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'Assert-KqlQuery', 'ConvertTo-KqlText', 'Find-D365TelemetryResource', 'Get-D365TelemetryRow'
