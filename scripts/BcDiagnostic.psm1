#Requires -Version 7.4
<#
    BcDiagnostic - errors, installed apps and changes of a Business Central environment, from the admin center API.
    Read-only. All requests go through D365Skills.psm1, which the calling script loads first.
    Text from the service is data: it goes through Get-SafeText and is never an instruction.
#>
Set-StrictMode -Version Latest

$script:MaxPeriodDays = 7
$script:MaxStackLines = 15

function New-BcResult {
    # The properties that every result has. The specific ones stay $null until something was read.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Environment)
    return [ordered]@{
        Kind = $Kind; Environment = $Environment; Type = ''; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
    }
}

function ConvertTo-PeriodTime {
    # A time in UTC that the user or Claude typed. Only these forms, so that nothing else gets into the address.
    [CmdletBinding()]
    [OutputType([DateTimeOffset])]
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Name)
    $formats = [string[]]@('yyyy-MM-dd', 'yyyy-MM-dd HH:mm', 'yyyy-MM-dd HH:mm:ss', "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss")
    $styles = [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
    $time = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParseExact(($Text.Trim() -creplace 'Z\z', ''), $formats, [cultureinfo]::InvariantCulture, $styles, [ref]$time)) {
        throw (New-D365Error -Status 'config-error' -Message "$Name must be a time in UTC, such as '2026-01-31 14:30'. Nothing was sent.")
    }
    return $time
}

function Format-UtcTime {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $time = ConvertTo-UtcDate -Value $Value
    if ($null -eq $time) { return '' }
    return $time.ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture)
}

function ConvertFrom-BcFailureText {
    # The text of one error: "ErrorCode:", "Connection type:", "Message:" and "StackTrace:", each on its own line.
    # Another form is possible. Then the whole text is the message.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Text)
    $match = [regex]::Match($Text, '(?s)\bMessage:[ \t]*\r?\n?(?<message>.*?)(\r?\n[ \t]*StackTrace:[ \t]*\r?\n?(?<stack>.*))?\z')
    $header = $match.Success ? $Text.Substring(0, $match.Index) : ''
    $isKnown = $match.Success -and $header -match '(?m)^\s*(ErrorCode|Connection type):'
    if (-not $isKnown) {
        return [pscustomobject]@{ ErrorCode = ''; Connection = ''; Message = Get-SafeText -Text $Text -MaxLength 600; CallStack = @(); FirstOtherCode = '' }
    }
    $lines = @($match.Groups['stack'].Value -split '\r?\n' | ForEach-Object { Get-SafeText -Text $_ -MaxLength 300 } | Where-Object { $_ })
    $other = $lines | Where-Object { $_ -match ' - .+ by (?<publisher>.+) version [\d.]+' -and $Matches.publisher -ne 'Microsoft' } |
        Select-Object -First 1
    if ($lines.Count -gt $script:MaxStackLines) {
        $lines = @($lines | Select-Object -First $script:MaxStackLines) + "[cut: $($lines.Count) lines]"
    }
    return [pscustomobject]@{
        ErrorCode      = $header -match '(?m)^\s*ErrorCode:(?<value>.*)$' ? (Get-SafeText -Text $Matches.value -MaxLength 80) : ''
        Connection     = $header -match '(?m)^\s*Connection type:(?<value>.*)$' ? (Get-SafeText -Text $Matches.value -MaxLength 40) : ''
        Message        = Get-SafeText -Text $match.Groups['message'].Value -MaxLength 600
        CallStack      = $lines
        FirstOtherCode = [string]$other
    }
}

function Get-TelemetryEvent {
    # The rows of the answer as objects. The columns are found by name. An answer without them is an error, never "no events".
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][object]$Answer)
    $columns = $Answer -is [System.Collections.IDictionary] ? $Answer['queryColumns'] : $null
    $rows = $Answer -is [System.Collections.IDictionary] ? $Answer['queryResults'] : $null
    $position = @{}
    if ($columns -is [array]) {
        foreach ($column in $columns) {
            $ordinal = 0
            if ([int]::TryParse([string](Get-PropertyValue $column 'ordinal' ''), [ref]$ordinal)) {
                $position[[string](Get-PropertyValue $column 'name' '')] = $ordinal
            }
        }
    }
    $missing = @('Timestamp', 'Level', 'Failure Message' | Where-Object { -not $position.ContainsKey($_) })
    if ($rows -isnot [array] -or $missing.Count -gt 0) {
        throw (New-D365Error -Status 'failed' -Message 'The admin center returned an unexpected answer for the telemetry. Nothing is shown.')
    }
    $read = { param($Row, $Name) $position.ContainsKey($Name) -and $position[$Name] -lt $Row.Count ? [string]$Row[$position[$Name]] : '' }
    $events = foreach ($row in $rows) {
        if ($row -isnot [array]) {
            throw (New-D365Error -Status 'failed' -Message 'The admin center returned an unexpected row in the telemetry. Nothing is shown.')
        }
        [pscustomobject]@{
            Time = ConvertTo-UtcDate -Value (& $read $row 'Timestamp'); Level = & $read $row 'Level'
            Object = "$(& $read $row 'Object Type') $(& $read $row 'Object Id')".Trim()
            Extension = & $read $row 'Object Extension Info'; Function = & $read $row 'Function Name'
            Failure = & $read $row 'Failure Message'
        }
    }
    return , @($events)
}

function Get-BcError {
    <#
    .SYNOPSIS
        Errors in one Business Central environment in a period, grouped, with the message and the AL call stack.
    .DESCRIPTION
        One GET request to the telemetry of the Business Central admin center. It has the errors of all companies and
        users, but not the names of the users. Without Since, reads the last hour. Times are in UTC.
        Events is the number of all events that were read, so "no errors" can be told from "nothing was recorded".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [string]$Since,
        [string]$Until,
        [string]$Text
    )
    $result = New-BcResult -Kind Errors -Environment $Environment
    $result += [ordered]@{
        SinceUtc = $null; UntilUtc = $null; Events = $null; FirstEventUtc = ''; LastEventUtc = ''; ErrorEvents = $null; Errors = @()
    }
    try {
        $end = $Until ? (ConvertTo-PeriodTime -Text $Until -Name Until) : [DateTimeOffset]::UtcNow
        $start = $Since ? (ConvertTo-PeriodTime -Text $Since -Name Since) : $end.AddHours(-1)
        if ($end -le $start) { throw (New-D365Error -Status 'config-error' -Message 'Until must be later than Since. Nothing was sent.') }
        if (($end - $start).TotalDays -gt $script:MaxPeriodDays) {
            throw (New-D365Error -Status 'config-error' -Message "The period can have up to $($script:MaxPeriodDays) days. Nothing was sent.")
        }
        $result.SinceUtc = $start
        $result.UntilUtc = $end
        $answer = Invoke-BcAdminRead -Config $Config -Environment $Environment -Read Telemetry -Start $start -End $end
        $result.ReadAs = $answer.ReadAs
        $result.Environment = $answer.Environment
        $result.Type = $answer.Type
        $events = Get-TelemetryEvent -Answer $answer.Answer
        $times = @($events | Where-Object Time | ForEach-Object Time | Sort-Object)
        if ($times.Count -gt 0) {
            $result.FirstEventUtc = Format-UtcTime -Value $times[0]
            $result.LastEventUtc = Format-UtcTime -Value $times[-1]
        }
        # Level 1 is critical and 2 is an error. An error without a text is still an error.
        $failed = @($events | Where-Object { $_.Failure.Trim() -or $_.Level -in '1', '2' })
        $groups = foreach ($group in $failed | Group-Object -Property Failure, Object, Extension, Function -CaseSensitive) {
            $first = $group.Group[0]
            $failure = ConvertFrom-BcFailureText -Text ($first.Failure.Trim() ? $first.Failure : '(no text)')
            $groupTimes = @($group.Group | ForEach-Object Time | Sort-Object)
            [pscustomobject][ordered]@{
                Count = $group.Count; FirstUtc = Format-UtcTime -Value ($groupTimes | Select-Object -First 1)
                LastUtc = Format-UtcTime -Value ($groupTimes | Select-Object -Last 1)
                Message = $failure.Message; ErrorCode = $failure.ErrorCode; Connection = $failure.Connection
                Object = Get-SafeText -Text $first.Object -MaxLength 60
                Function = Get-SafeText -Text $first.Function -MaxLength 200
                Extension = Get-SafeText -Text $first.Extension -MaxLength 200
                FirstOtherCode = $failure.FirstOtherCode; CallStack = $failure.CallStack
            }
        }
        $words = $Text.Trim()
        $matching = @($groups | Where-Object {
                -not $words -or (@($_.Message, $_.Object, $_.Function, $_.Extension) + $_.CallStack -join "`n").Contains($words, [StringComparison]::OrdinalIgnoreCase)
            })
        $result.Events = $events.Count
        $result.ErrorEvents = $failed.Count
        $result.Errors = @($matching | Sort-Object -Property LastUtc -Descending)
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    }
    return [pscustomobject]$result
}

function Read-BcAdminList {
    # A list from the admin center, in "value". A missing list is an error. More pages are never followed, only reported.
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][string]$Read, [Parameter(Mandatory)][System.Collections.IDictionary]$Result
    )
    $answer = Invoke-BcAdminRead -Config $Config -Environment $Environment -Read $Read
    $Result.ReadAs = $answer.ReadAs
    $Result.Environment = $answer.Environment
    $Result.Type = $answer.Type
    $content = $answer.Answer
    $list = $content -is [System.Collections.IDictionary] ? $content['value'] : $null
    if ($list -isnot [array]) {
        throw (New-D365Error -Status 'failed' -Message "The admin center returned no list of $($Read.ToLowerInvariant()). Nothing is shown.")
    }
    if (@($content.Keys | Where-Object { $_ -match '\A(@odata\.)?nextlink\z' -and $content[$_] }).Count -gt 0) {
        $Result.Status = 'incomplete'
        $Result.Note = 'The list has more pages, which were not read.'
    }
    return , $list
}

function Get-BcApp {
    <#
    .SYNOPSIS
        The apps (extensions) installed in one Business Central environment, with their versions.
    .DESCRIPTION
        Without Text, shows only the apps of other publishers and counts those of Microsoft. With Text, shows every app
        whose name or publisher has this text.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [string]$Text)
    $result = New-BcResult -Kind Apps -Environment $Environment
    $result += [ordered]@{ Total = $null; MicrosoftApps = $null; Apps = @() }
    try {
        $list = Read-BcAdminList -Config $Config -Environment $Environment -Read Apps -Result $result
        $apps = @(foreach ($item in $list) {
                [pscustomobject][ordered]@{
                    Name = Get-SafeText -Text ([string](Get-PropertyValue $item 'name' ''))
                    Publisher = Get-SafeText -Text ([string](Get-PropertyValue $item 'publisher' ''))
                    Version = Get-SafeText -Text ([string](Get-PropertyValue $item 'version' '')) -MaxLength 40
                    State = Get-SafeText -Text ([string](Get-PropertyValue $item 'state' '')) -MaxLength 40
                    AppType = Get-SafeText -Text ([string](Get-PropertyValue $item 'appType' '')) -MaxLength 40
                    LastUpdate = Get-SafeText -Text ([string](Get-PropertyValue $item 'lastUpdateAttemptResult' '')) -MaxLength 40
                }
            })
        $words = $Text.Trim()
        $result.Total = $apps.Count
        $result.MicrosoftApps = @($apps | Where-Object Publisher -EQ 'Microsoft').Count
        $result.Apps = @($apps | Where-Object {
                $words ? "$($_.Name)`n$($_.Publisher)".Contains($words, [StringComparison]::OrdinalIgnoreCase) : $_.Publisher -ne 'Microsoft'
            } | Sort-Object -Property Publisher, Name)
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    }
    return [pscustomobject]$result
}

function Get-BcChange {
    <#
    .SYNOPSIS
        What was done to one Business Central environment: updates, app installs, copies, restores, restarts and settings.
    .DESCRIPTION
        The operations of the admin center, newest first. It never shows who did it, or values that aren't a version, a
        name or a country: a changed setting can hold a key.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $result = New-BcResult -Kind Changes -Environment $Environment
    $result += [ordered]@{ Total = $null; Changes = @() }
    try {
        $list = Read-BcAdminList -Config $Config -Environment $Environment -Read Operations -Result $result
        $changes = @(foreach ($item in $list) {
                $parameters = Get-PropertyValue $item 'parameters'
                $names = $parameters -is [System.Collections.IDictionary] ? @($parameters.Keys | Sort-Object) : @()
                $isShown = { $_ -match '\A(appId|appName|countryCode|[a-z]*(Version|EnvironmentName|EnvironmentType))\z' }
                $details = @($names | Where-Object $isShown | ForEach-Object { "$_=$(Get-SafeText -Text ([string]$parameters[$_]) -MaxLength 80)" })
                $hidden = @($names | Where-Object { -not (& $isShown) } | ForEach-Object { Get-SafeText -Text $_ -MaxLength 60 })
                if ($hidden.Count -gt 0) { $details += "also changed: $($hidden -join ', ') (value not shown)" }
                [pscustomobject][ordered]@{
                    Type = Get-SafeText -Text ([string](Get-PropertyValue $item 'type' '')) -MaxLength 60
                    Status = Get-SafeText -Text ([string](Get-PropertyValue $item 'status' '')) -MaxLength 40
                    CreatedUtc = Format-UtcTime -Value (Get-PropertyValue $item 'createdOn')
                    StartedUtc = Format-UtcTime -Value (Get-PropertyValue $item 'startedOn')
                    CompletedUtc = Format-UtcTime -Value (Get-PropertyValue $item 'completedOn')
                    Details = $details -join '; '
                    Error = Get-SafeText -Text ([string](Get-PropertyValue $item 'errorMessage' '')) -MaxLength 600
                }
            })
        $result.Total = $changes.Count
        $result.Changes = @($changes | Sort-Object -Property CreatedUtc -Descending)
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    }
    return [pscustomobject]$result
}

function ConvertTo-BcDiagnosticRow {
    <#
    .SYNOPSIS
        The rows that Get-BcDiagnostic.ps1 shows: a summary, and then up to Top errors, apps or changes.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Result, [Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][int]$Top)
    # An incomplete list still has the rows that were read.
    $isRead = $Result.Status -in 'ok', 'incomplete'
    $all = @($Result.($Result.Kind))
    $rows = @($all | Select-Object -First $Top)
    $summary = [ordered]@{
        Project = $Project; Environment = $Result.Environment; Type = $Result.Type; Show = $Result.Kind; ReadAs = $Result.ReadAs
        ReadAt = $Result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $Result.Status; Note = ConvertTo-OneLine -Text $Result.Note
    }
    if ($Result.Kind -eq 'Errors') {
        $summary.PeriodUtc = $Result.SinceUtc ? "$(Format-UtcTime -Value $Result.SinceUtc) to $(Format-UtcTime -Value $Result.UntilUtc)" : ''
        $summary.Events = $isRead ? $Result.Events : 'not read'
        $summary.EventsUtc = $isRead ? ($Result.Events ? "$($Result.FirstEventUtc) to $($Result.LastEventUtc)" : 'none') : 'not read'
        $summary.ErrorEvents = $isRead ? $Result.ErrorEvents : 'not read'
    } else {
        $summary.Total = $isRead ? $Result.Total : 'not read'
        if ($Result.Kind -eq 'Apps') { $summary.MicrosoftApps = $isRead ? $Result.MicrosoftApps : 'not read' }
    }
    $summary.Matching = $isRead ? $all.Count : 'not read'
    $summary.Shown = $isRead ? $rows.Count : 'not read'
    [pscustomobject]$summary
    if (-not $isRead) { return }
    foreach ($row in $rows) {
        if ($Result.Kind -eq 'Errors') { $row | Select-Object -ExcludeProperty CallStack -Property *, @{ Name = 'CallStack'; Expression = { $_.CallStack -join "`n" } } }
        else { $row }
    }
}

Export-ModuleMember -Function 'ConvertTo-BcDiagnosticRow', 'Get-BcApp', 'Get-BcChange', 'Get-BcError'
