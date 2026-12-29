#Requires -Version 7.4
<#
    DataRead - reads F&O (OData), Dataverse (Web API) and Business Central (API) data for the data-read skill.
    Read-only.

    All requests go through D365Skills.psm1, which builds the whole query. This module checks and shows the answers.
    It keeps values exactly as the service sent them. PowerShell's own JSON conversion would change dates and
    could round large amounts. Import D365Skills.psm1 first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:LabelSuffix = '@OData.Community.Display.V1.FormattedValue'

function New-UnreadableAnswerError {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Reason)
    $exception = [System.InvalidOperationException]::new("$Reason No data is shown.")
    $exception.Data['D365Status'] = 'failed'
    return $exception
}

function ConvertFrom-DataAnswer {
    <#
    .SYNOPSIS
        Splits a JSON answer into rows, and checks whether there are more rows and whether the company is right.
    .DESCRIPTION
        Every row is one line of JSON. Values keep their original text. Labels from Dataverse become "<field>@label",
        and other technical properties with @ are left out. An unexpected answer is an error, never an empty list.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Json,
        [Parameter(Mandatory)][int]$Top,
        [string]$Company,
        [int]$MaxValueLength = 0   # 0: don't cut
    )
    $document = [System.Text.Json.JsonDocument]::Parse($Json)
    try {
        $list = [System.Text.Json.JsonElement]::new()
        if ($document.RootElement.ValueKind -ne 'Object' -or
            -not $document.RootElement.TryGetProperty('value', [ref]$list) -or $list.ValueKind -ne 'Array') {
            throw (New-UnreadableAnswerError -Reason 'The service returned an unexpected answer.')
        }
        $total = $null
        $hasNextPage = $false
        $nextLink = ''
        foreach ($property in $document.RootElement.EnumerateObject()) {
            if ($property.Name -ceq '@odata.nextLink') {
                $hasNextPage = $true
                if ($property.Value.ValueKind -eq 'String') { $nextLink = $property.Value.GetString() }
            }
            if ($property.Name -ceq '@odata.count') { $total = $property.Value.GetRawText().Trim('"') }
        }
        $fields = [System.Collections.Generic.List[string]]::new()
        $rows = [System.Collections.Generic.List[string]]::new()
        $received = $list.GetArrayLength()
        foreach ($item in $list.EnumerateArray()) {
            if ($item.ValueKind -ne 'Object') {
                throw (New-UnreadableAnswerError -Reason 'The service returned a row that could not be read.')
            }
            $rowCompany = $null
            $parts = [System.Collections.Generic.List[string]]::new()
            foreach ($property in $item.EnumerateObject()) {
                $name = $property.Name
                if ($name -ceq 'dataAreaId' -and $property.Value.ValueKind -eq 'String') {
                    $rowCompany = $property.Value.GetString()
                }
                if ($name.EndsWith($script:LabelSuffix, [StringComparison]::Ordinal)) {
                    $name = $name.Substring(0, $name.Length - $script:LabelSuffix.Length) + '@label'
                } elseif ($name.Contains('@')) { continue }
                elseif (-not $fields.Contains($name)) { $fields.Add($name) }
                # Outside text values, JSON can have line breaks. Each row must stay on one line.
                $value = $property.Value.GetRawText().ReplaceLineEndings(' ')
                if ($MaxValueLength -gt 0 -and $value.Length -gt $MaxValueLength) {
                    $value = '"[Cut here: ' + $value.Length + ' characters]"'
                }
                $parts.Add((ConvertTo-Json -InputObject $name -Compress) + ':' + $value)
            }
            # The query asks for one company. If any row is from another one, nothing is shown.
            if ($Company -and $rowCompany -ne $Company) {
                throw (New-UnreadableAnswerError -Reason "The service returned a row that isn't from company $Company.")
            }
            if ($rows.Count -lt $Top) { $rows.Add('{' + ($parts -join ',') + '}') }
        }
        return [pscustomobject]@{
            Rows = $rows.ToArray(); Fields = $fields.ToArray(); Total = $total
            HasMore = $hasNextPage -or $received -gt $Top
            Received = $received; NextLink = $nextLink
        }
    } finally { $document.Dispose() }
}

function ConvertTo-TotalText {
    # Dataverse stops counting at 5,000 rows, or at 500 in elastic tables. These numbers can be too low.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][string]$Total, [Parameter(Mandatory)][string]$System)
    if (-not $Total) { return 'not counted' }
    if ($Total -notmatch '\A[0-9]{1,18}\z') { return 'unknown' }
    if ($System -eq 'Dataverse' -and ([long]$Total -ge 5000 -or [long]$Total -eq 500)) { return "$Total or more" }
    return $Total
}

# Tables whose answers can hold secrets or values that the plugin shows only through its own scripts.
$script:OwnScript = @{
    audits = 'Read audits with Get-D365RecordHistory.ps1: the audit table always sends old and new values.'
    DualWriteProjectConfigurations = 'Read DualWriteProjectConfigurations with Get-D365DualWrite.ps1: this entity has connection strings.'
    sdkmessageprocessingstepsecureconfigs = 'The plugin doesn''t read sdkmessageprocessingstepsecureconfigs: it holds secret plug-in settings.'
    msdyn_dualwriteruntimeconfigs = 'Read the dual-write fields with Get-D365DualWrite.ps1 -Fields: this table has secret settings.'
    msdyn_dualwriteorganizationconfigs = 'The plugin doesn''t read msdyn_dualwriteorganizationconfigs: its values can be secret settings.'
}
$script:HiddenFields = @{
    workflows = @{
        Fields = @('clientdata', 'xaml', 'inputs', 'outputs', 'definition', 'clientdataiscompressed')
        Message = 'For workflows, read the flow definitions with Get-D365Flow.ps1, and choose fields without clientdata, xaml, inputs, outputs, definition, clientdataiscompressed.'
    }
    webresourceset = @{
        Fields = @('content', 'contentjson', 'contentfileref')
        Message = 'For webresourceset, choose fields without content: scripts can hold keys or addresses. Get-D365ColumnRequirement.ps1 reads form scripts without showing them.'
    }
    sdkmessageprocessingsteps = @{
        Fields = @('configuration')
        Message = 'For sdkmessageprocessingsteps, choose fields without configuration: it can hold keys or passwords. Get-D365ColumnRequirement.ps1 lists the plug-in steps of a table.'
    }
}

function Assert-D365DataQuery {
    # Refuses reads that the plugin does only through its own scripts. Sends nothing.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Query, [switch]$Save)
    $entity = [string]$Query['Entity']
    foreach ($name in $script:OwnScript.Keys) {
        if ($entity -eq $name) {
            $exception = [System.InvalidOperationException]::new("$($script:OwnScript[$name]) Nothing was sent.")
            $exception.Data['D365Status'] = 'config-error'
            throw $exception
        }
    }
    foreach ($name in $script:HiddenFields.Keys) {
        if ($entity -ne $name) { continue }
        $fields = @($Query['Select'] | ForEach-Object { [string]$_ })
        $hidden = @($fields | Where-Object { $script:HiddenFields[$name].Fields -contains $_ })
        if ($hidden.Count -gt 0 -or ($Save -and $fields.Count -eq 0)) {
            $exception = [System.InvalidOperationException]::new("$($script:HiddenFields[$name].Message) Nothing was sent.")
            $exception.Data['D365Status'] = 'config-error'
            throw $exception
        }
    }
}

$script:DefaultPageSize = 1000
# A new page starts only within this time. Then a command usually ends within the 10 minutes that a tool allows:
# the last page takes 2 minutes at most, or longer only if it's tried again after HTTP 429 or a server error.
$script:PageTimeLimitSeconds = 360

function Get-D365DataRow {
    <#
    .SYNOPSIS
        Reads rows of one F&O or Business Central entity, or Dataverse table. A failed read has a status and no rows. Never signs in.
    .DESCRIPTION
        Reads in pages (Query.PageSize, 1000 by default) until it has Query.Top rows. If a later page can't be read,
        or the time for pages is over, the rows already read are kept and the status is "incomplete".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][string]$System,
        [Parameter(Mandatory)][hashtable]$Query,
        [int]$MaxValueLength = 0,
        [switch]$Save
    )
    $result = [ordered]@{
        Environment = $Environment; Type = ''; System = $System; Host = ''; Entity = $Query.Entity; ReadAs = ''
        ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        Rows = @(); Fields = @(); HasMore = $false; Total = 'not counted'; Pages = 0; Company = ''
    }
    $session = $null
    try {
        Assert-D365DataQuery -Query $Query -Save:$Save
        $session = New-D365DataSession -Config $Config -Environment $Environment -System $System
        $result.Environment = $session.Environment
        $result.Type = $session.Type
        $result.Host = $session.Host
        $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
        $request = $Query.Clone()
        if (-not $request.ContainsKey('PageSize')) { $request.PageSize = $script:DefaultPageSize }
        $top = [int]$Query.Top
        # F&O rows name their company, so each row is checked. In Business Central, the company is in the address.
        $company = $Query.ContainsKey('Company') -and $System -eq 'FinanceOperations' ? [string]$Query.Company : ''
        $read = @{ Company = $company; MaxValueLength = $MaxValueLength }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $answer = ConvertFrom-DataAnswer -Json (Invoke-D365DataRead -Session $session @request) -Top $top @read
        $result.Company = [string](Get-PropertyValue $session 'Company' '')
        $rows = [System.Collections.Generic.List[string]]::new([string[]]$answer.Rows)
        $fields = [System.Collections.Generic.List[string]]::new([string[]]$answer.Fields)
        $total = $answer.Total
        $received = $answer.Received
        $nextLink = $answer.NextLink
        $pages = 1
        $stopped = ''
        $emptyPage = $answer.Received -eq 0
        # A service may send smaller pages than asked. But each page must have rows, so the pages end.
        # The pages go on until one row more than the limit has come: when a page ends exactly at the limit, F&O
        # still sends a link, and only the next page shows whether there are more rows.
        while ($nextLink -and $received -le $top) {
            if ($emptyPage) { $stopped = "Page $pages had no rows, but a link to another page."; break }
            if ($watch.Elapsed.TotalSeconds -ge $script:PageTimeLimitSeconds) {
                $stopped = "Reading stopped after $([int]($script:PageTimeLimitSeconds / 60)) minutes, so that the command ends in time."
                break
            }
            try {
                $json = Invoke-D365DataRead -Session $session @request -NextLink $nextLink
            } catch {
                $stopped = "Page $($pages + 1) was not read: $($_.Exception.Message)"
                break
            }
            # A row from another company or an unreadable page is an error for the whole read.
            $answer = ConvertFrom-DataAnswer -Json $json -Top ($top - $rows.Count) @read
            $pages++
            $received += $answer.Received
            $emptyPage = $answer.Received -eq 0
            $nextLink = $answer.NextLink
            $rows.AddRange([string[]]$answer.Rows)
            foreach ($field in $answer.Fields) { if (-not $fields.Contains($field)) { $fields.Add($field) } }
        }
        $result.Rows = $rows.ToArray()
        $result.Fields = $fields.ToArray()
        $result.Pages = $pages
        $result.HasMore = [bool]$stopped -or [bool]$nextLink -or $received -gt $top
        $result.Total = ConvertTo-TotalText -Total $total -System $System
        $pageText = $pages -eq 1 ? '1 page' : "$pages pages"
        if ($stopped) {
            $result.Status = 'incomplete'
            $result.Note = "Read $($rows.Count) rows in $pageText. $stopped"
        } elseif ($pages -gt 1 -and -not $result.HasMore -and $result.Total -match '\A[0-9]+\z' -and
            [long]$result.Total -ne $rows.Count) {
            # Pages are read one after another. Rows that change in between can be missed or read twice.
            $result.Status = 'incomplete'
            $result.Note = "The service counted $($result.Total) rows, but $($rows.Count) were read in $pageText. " +
            'Rows may have changed while the pages were read. Read again, with -OrderBy on a key field.'
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message + (Get-EnumHint -System $System -Query $Query -Message $_.Exception.Message)
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-EnumHint {
    # F&O answers HTTP 400 to an enum member or type that doesn't exist, often without a text that says so.
    # Microsoft documents one place for the valid members: EnumType in /data/$metadata.
    # https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/odata#metadata-annotations
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$System, [Parameter(Mandatory)][hashtable]$Query, [AllowEmptyString()][string]$Message)
    if ($System -ne 'FinanceOperations' -or $Message -notmatch 'HTTP 400\.') { return '' }
    $enums = @(@($Query['Where']) | ForEach-Object { [regex]::Match([string]$_, ' enum:(?<value>[A-Za-z0-9_.]{1,257})\z').Groups['value'].Value } |
            Where-Object { $_ } | Sort-Object -Unique)
    if ($enums.Count -eq 0) { return '' }
    return " The enum type or member in $($enums -join ', ') may not exist: F&O answers HTTP 400 to one that it doesn't know. " +
    'Write <enum type>.<member> with the names, not the labels, in the right case. The valid members are in EnumType in ' +
    '/data/$metadata of the environment, a large file that this script doesn''t read. Or read a few rows of this field ' +
    'without the condition: the rows usually show the member names.'
}

function Find-D365EntityName {
    <#
    .SYNOPSIS
        Finds names in the list of entities that the service returns. All the words must be in the name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][string]$System,
        [Parameter(Mandatory)][string]$Text,
        [string]$Api   # Business Central only
    )
    $result = [ordered]@{
        Environment = $Environment; Type = ''; System = $System; Host = ''; ReadAs = ''
        Status = 'ok'; Note = ''; Searched = 0; Names = @()
    }
    $session = $null
    try {
        $words = @($Text -split '[^A-Za-z0-9_]+' | Where-Object { $_ })
        if ($words.Count -eq 0) { throw 'The text has no letters or numbers to search for. Nothing was sent.' }
        $session = New-D365DataSession -Config $Config -Environment $Environment -System $System
        $result.Environment = $session.Environment
        $result.Type = $session.Type
        $result.Host = $session.Host
        $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
        $answer = ConvertFrom-JsonText -Json (Invoke-D365DataRead -Session $session -Api $Api)
        # Not Get-PropertyValue: PowerShell would return an empty list as $null.
        $items = $answer -is [System.Collections.IDictionary] ? $answer['value'] : $null
        if ($items -isnot [array] -or $items.Count -eq 0) {
            throw (New-UnreadableAnswerError -Reason 'The service returned no list of entities.')
        }
        $names = @($items | ForEach-Object { [string](Get-PropertyValue $_ 'name' '') } |
                Where-Object { $_ -match '\A[A-Za-z_][A-Za-z0-9_]{0,127}\z' })
        $result.Searched = $names.Count
        $result.Names = @($names | Where-Object {
                $name = $_
                @($words | Where-Object { -not $name.Contains($_, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0
            } | Sort-Object -Property Length, { $_ })
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

function Get-BcEnvironmentList {
    <#
    .SYNOPSIS
        Lists the Business Central environments of the customer's tenant, and compares them with the configuration.
    .DESCRIPTION
        One GET request with the account in access.data. Type comes from Business Central: Production or Sandbox.
        InConfig is the name of the environment in d365-project.json. Finding is set when a production environment is
        marked as non-production there.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; Environments = @() }
    try {
        $answer = Invoke-D365TenantRead -Config $Config -Read BusinessCentral
        $result.ReadAs = $answer.ReadAs
        if (-not $answer.Complete) { $result.Status = 'incomplete'; $result.Note = $answer.Note }
        $tenantId = $Config.CustomerTenant.TenantId
        $result.Environments = @($answer.Items | ForEach-Object {
                $name = Get-SafeText -Text ([string](Get-PropertyValue $_ 'name' '')) -MaxLength 40
                $type = [string](Get-PropertyValue $_ 'type' '')
                $known = @($Config.Environments | Where-Object { $_.BcEnvironment -eq $name -and $_.TenantId -in '', $tenantId })
                $isWrong = $type -eq 'production' -and @($known | Where-Object Type -NE 'production').Count -gt 0
                [pscustomobject][ordered]@{
                    Environment = $name; Type = Get-SafeText -Text $type -MaxLength 20
                    Country = Get-SafeText -Text ([string](Get-PropertyValue $_ 'countryCode' '')) -MaxLength 10
                    InConfig = @($known | ForEach-Object Name) -join ', '
                    Finding = $isWrong ? 'Production in Business Central, but non-production in d365-project.json' : ''
                }
            } | Sort-Object Type, Environment)
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'ConvertFrom-DataAnswer', 'ConvertTo-TotalText', 'Find-D365EntityName', 'Get-BcEnvironmentList', 'Get-D365DataRow'
