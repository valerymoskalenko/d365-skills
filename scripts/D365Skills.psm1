#Requires -Version 7.4
<#
    D365Skills - shared module for the d365-skills plugin.

    Every script in this plugin talks to Microsoft services through this module. It:
      1. reads the project's d365-project.json (structured, no secrets);
      2. checks the public IP country against the network rules BEFORE any token call;
      3. gets an access token from the Azure CLI profile named in the configuration;
      4. stops when the token's tenant (the resource's tenant) or account differs from the configuration;
      5. sends requests only to hosts listed in the configuration, without redirects. For Azure DevOps, that is
         dev.azure.com, and for the same organization and project almsearch.dev.azure.com (search) and
         vsrm.dev.azure.com (classic releases, GET only). They only read, with one
         exception: Invoke-AdoWorkItemWrite creates one work item, adds one comment or changes one state, after the checks in
         AdoDraft.psm1 and the user's yes. It sends one request, never retries, and builds it from a fixed list of
         fields.

    A link that contains an access code, for a service without a Microsoft sign-in, is kept in Windows Credential
    Manager or in the macOS keychain, never in a file. Read-D365StoredLink returns it only to the module that sends
    it to its own host.

    F&O and Dataverse data is read with GET requests only. The host comes from the environment in the
    configuration, and this module builds the whole query. Callers can't pass an address or their own OData text.

    Tokens stay in memory and are never returned by an exported function. Tokens and saved links are never shown or logged.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ConfigFileName = 'd365-project.json'
$script:MaxDescriptionLength = 2000
$script:ShownDescriptions = [System.Collections.Generic.HashSet[string]]::new()   # shown once in each process
$script:AdoResourceId = '499b84ac-1321-427f-aa17-267ca6975798'   # Azure DevOps, the same in every tenant
$script:DefaultIpLookupUrl = 'https://ipinfo.io/json'
# Business Central: one address for all tenants and environments. The names of environments follow Microsoft's rule.
$script:BcRoot = 'https://api.businesscentral.dynamics.com'
$script:TelemetryResourcePattern = '(?i)\A/subscriptions/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/resourceGroups/[A-Za-z0-9_.()-]{1,90}/providers/microsoft\.insights/components/[A-Za-z0-9_.() -]{1,255}\z'
$script:BcEnvironmentPattern = '\A[A-Za-z][A-Za-z0-9_-]{0,29}\z'
$script:ScriptPurposes = @('azureDevOps', 'data', 'environmentAdmin', 'telemetry')   # access.<name> values that scripts read
$script:AdoSessions = @{}   # session ID -> token and base URL; private to this module
$script:DataSessions = @{}   # the same for F&O and Dataverse
$script:RequestTimeoutSeconds = 120   # for one read request; tests make it shorter
$script:LastConnectionError = ''      # why the last read request got no connection: DNS, refused, TLS

# Properties that protect the user. A misspelled or misplaced one must never be ignored silently.
$script:ProtectedKeys = @('network', 'countries', 'azProfile', 'tenantId', 'account', 'shareUsage')

#region Helpers

function Get-PropertyValue {
    <#
    .SYNOPSIS
        Strict-mode-safe access to a property of a JSON object or a key of a JSON hashtable.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$InputObject,
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][object]$Default = $null
    )
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name) -and $null -ne $InputObject[$Name]) { return $InputObject[$Name] }
        return $Default
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

function New-D365Error {
    <#
    .SYNOPSIS
        An exception with a machine-readable status, so a result can show why something was not read or written.
    .DESCRIPTION
        Use it as: throw (New-D365Error -Status 'config-error' -Message '... Nothing was sent.')
        Get-D365ErrorStatus reads the status again. This module uses config-error, not-configured, network-rule,
        sign-in-required, wrong-identity, access-denied, not-found, state-changed, wrong-state and failed.
        Other modules can add their own, such as draft-error. Any error without a status counts as failed.
    #>
    [CmdletBinding()]
    [OutputType([System.InvalidOperationException])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[a-z]+(-[a-z]+)*\z')][string]$Status,
        [Parameter(Mandatory)][string]$Message
    )
    $exception = [System.InvalidOperationException]::new($Message)
    $exception.Data['D365Status'] = $Status
    return $exception
}

function ConvertTo-OneLine {
    <#
    .SYNOPSIS
        Text from a service or a file, on one line. So a value can't add lines that look like other values.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    return ($Text -replace '[\p{Cc}\p{Cf}\s]+', ' ').Trim()
}

function Get-SafeText {
    <#
    .SYNOPSIS
        Text from a service is data: it stays on one line and is cut with a visible note.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [int]$MaxLength = 150)
    $line = ConvertTo-OneLine -Text $Text
    if ($line.Length -le $MaxLength) { return $line }
    return $line.Substring(0, $MaxLength) + " [cut: $($line.Length) characters]"
}

# What looks like a secret in a log line or in an error text of a service. The names of the secrets come first.
$script:SecretWord = 'passw(?:or)?d|passwd|pwd|secret|(?<!public[_-]?key)token|api[_-]?key|access[_-]?key|account[_-]?key|' +
'sharedaccesssignature|instrumentationkey|connection[_-]?string|authcontext|credential|authorization'
# "tokenType" and "secretName" describe a secret, and aren't one.
# Every part has a limit: without one, a long line that repeats such a word took half a minute.
$script:SecretWordEnd = '(?![\w.-]{0,60}(?:name|type|expiry|expires|expiration|version)\b)[\w.-]{0,60}'
$script:SecretValue = '(?:\\*"[^"]*"?|''[^'']*''?|{0})'
$script:PlainQuery = '(?:(?:buildId|releaseId|definitionId|pullRequestId|api-version)=[\d.]{1,12}|view=[a-z.-]{1,40})'
$script:SecretRules = @(
    @{ Pattern = '-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)'; With = '(hidden)' }
    @{ Pattern = '(?i)\b(authorization\W{1,6}(?:basic|bearer|token))\s+[^\s"'']+'; With = '$1 (hidden)' }
    @{ Pattern = '(?i)\b(bearer|basic)\s+(?!(?:auth(?:entication|ori[sz]ation|ori[sz]ed)?|tokens?|credentials?)\b)[A-Za-z0-9._~+/=-]{12,}'; With = '$1 (hidden)' }
    @{ Pattern = '\beyJ[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]*)*'; With = '(hidden)' }                 # a token in three parts, or its start
    @{ Pattern = '(?<=://)[^/\s@]+@'; With = '(hidden)@' }                                         # name:password@ in a link
    # The query of a link, except a query that has only the numbers of a build, a release or a pull request.
    @{ Pattern = "(?i)(https?://[^\s?`"'<>]+)\?(?!$($script:PlainQuery)(?:&$($script:PlainQuery))*(?:[\s`"'<>,;)]|\z))[^\s`"'<>]+"; With = '$1?(hidden)' }
    @{ Pattern = '(?i)((?<![A-Za-z0-9])sig=)[^&\s;"'']+'; With = '$1(hidden)' }                      # the signature of a storage link
    # --clientSecret value, then name=value, "name": "value" and name: value.
    @{ Pattern = "(?i)((?<![\w-])--?[\w-]{0,60}(?:$($script:SecretWord))$($script:SecretWordEnd)\s+)" + ($script:SecretValue -f '(?!-)\S+'); With = '$1(hidden)' }
    @{ Pattern = "(?i)((?:$($script:SecretWord))$($script:SecretWordEnd)(?:\\*[`"'])?\s*[=:]\s*)" + ($script:SecretValue -f '[^\s;"'']+'); With = '$1(hidden)' }
    @{ Pattern = '\b(?i:gh[pousr]_[A-Za-z0-9_]{10,}|github_pat_\w{10,})|[\w.~-]{3}[0-9]Q~[\w.~-]{20,}'; With = '(hidden)' }   # GitHub, and a client secret of Entra
) | ForEach-Object { @{ Pattern = [regex]$_.Pattern; With = $_.With } }
# Long text without a name next to it. 40 lowercase hexadecimal characters are a commit ID.
$script:LongSecretRules = @(
    '\b(?![0-9a-f]{40}\b)[0-9a-fA-F]{32,}\b'
    '(?<![A-Za-z0-9+/=])[A-Za-z0-9+/]{40,}={1,2}(?![A-Za-z0-9+/=])|[A-Za-z0-9+/]{200,}={0,2}|\A\s*[A-Za-z0-9+/]{64}\s*\z'
    '(?<![A-Za-z0-9])(?=(?:[A-Za-z]*[0-9]){6})[A-Za-z0-9]{52,}(?![A-Za-z0-9])'
    '(?<![A-Za-z0-9])(?:(?=[a-z]*[2-7])[a-z2-7]{52}|[A-Za-z0-9]{76}AZDO[A-Za-z0-9]{4})(?![A-Za-z0-9])'   # a token of Azure DevOps
    '(?<![A-Za-z0-9])(?![0-9a-f]{40}(?![A-Za-z0-9]))(?=[0-9]*(?:[A-Za-z]+[0-9]+){4})[A-Za-z0-9]{32,}(?![A-Za-z0-9])'
) | ForEach-Object { [regex]$_ }
$script:LongText = [regex]'(?<![A-Za-z0-9+/_=-])[A-Za-z0-9+/_-]{40,}={0,2}'
$script:LongIds = [regex]'(?i)[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|(?<![0-9a-z])[0-9a-f]{40}(?![0-9a-z])'

function Test-RandomText {
    # Random text changes between uppercase, lowercase and digits about every second character. Words, paths and class
    # names don't, so this finds a key with "/" in it and leaves a path alone. GUIDs and commit IDs don't count.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Text)
    $pairs = 0; $changes = 0; $before = ''
    foreach ($character in $script:LongIds.Replace($Text, '/').ToCharArray()) {
        $kind = [char]::IsAsciiDigit($character) ? 'digit' : [char]::IsAsciiLetterUpper($character) ? 'upper' : [char]::IsAsciiLetterLower($character) ? 'lower' : ''
        if ($kind -and $before) { $pairs++; if ($kind -ne $before) { $changes++ } }
        $before = $kind
    }
    return $pairs -ge 30 -and $changes / $pairs -ge 0.42
}

function Hide-SecretText {
    <#
    .SYNOPSIS
        Replaces what looks like a secret in a text from a log or a service by (hidden). It can't find every secret.
    .PARAMETER IsName
        The text is a name, such as a branch or a file, and not a line of a log or a message. The name of a branch can
        look like a key, so long text without a name next to it stays.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text, [switch]$IsName)
    if (-not $Text) { return '' }
    foreach ($rule in $script:SecretRules) { $Text = $rule.Pattern.Replace($Text, $rule.With) }
    if ($IsName) { return $Text }
    foreach ($pattern in $script:LongSecretRules) { $Text = $pattern.Replace($Text, '(hidden)') }
    return $script:LongText.Replace($Text, [System.Text.RegularExpressions.MatchEvaluator] {
            param($found)
            (Test-RandomText -Text $found.Value) ? '(hidden)' : $found.Value
        })
}

function Get-MaskedText {
    <#
    .SYNOPSIS
        Text from a service: one line, secrets hidden, then cut. A secret that is cut first can't be recognized.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value, [int]$MaxLength = 150, [switch]$IsName)
    $text = ConvertTo-OneLine -Text ([string]$Value)
    if ($text.Length -gt 8000) { $text = $text.Substring(0, 8000) }   # a very long line would take too long
    return Get-SafeText -Text (Hide-SecretText -Text $text -IsName:$IsName) -MaxLength $MaxLength
}

function Get-D365Platform {
    <#
    .SYNOPSIS
        'Windows', 'macOS' or 'Linux'. Every choice that depends on the system asks this function, so that tests
        can try the other systems.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($IsWindows) { return 'Windows' }
    if ($IsMacOS) { return 'macOS' }
    return 'Linux'
}

function Get-LocalApplicationDataRoot {
    # Tests mock this function.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return [Environment]::GetFolderPath('LocalApplicationData')
}

function Get-D365DataFolder {
    <#
    .SYNOPSIS
        The folder where scripts save files on this computer: d365-skills\<Name> in the user's local application
        data. Windows: %LOCALAPPDATA%. macOS: ~/Library/Application Support. The files can contain client data.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('access-drafts', 'ado-drafts', 'bap-tools', 'data', 'environment-drafts', 'reports', 'usage', 'work-items')][string]$Name)
    $root = Get-LocalApplicationDataRoot
    # .NET returns an empty string when the folder doesn't exist. Never fall back to the current folder, which can
    # be a project folder that is shared.
    if (-not $root -or -not [IO.Path]::IsPathFullyQualified($root)) {
        throw (New-D365Error -Status 'failed' -Message (
                'This computer has no folder for local application data. Give a file with -OutFile. Nothing was saved.'))
    }
    return Join-Path $root 'd365-skills' $Name
}

function Get-D365ErrorStatus {
    <#
    .SYNOPSIS
        Returns the status that this module attached to an error ('failed' for any other error).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $status = $ErrorRecord.Exception.Data['D365Status']
    if ($status) { return [string]$status }
    return 'failed'
}

# PowerShell 7.5 and later can keep dates as text in ConvertFrom-Json, which is fast. PowerShell 7.4 can't, so it uses
# the slower reader below. Tests turn this off to check the slower reader.
$script:JsonKeepsDateText = (Get-Command -Name ConvertFrom-Json).Parameters.ContainsKey('DateKind')

function ConvertFrom-JsonValue {
    # One JSON value, for ConvertFrom-JsonText. Objects are OrderedHashtables with case-sensitive keys, as with
    # ConvertFrom-Json -AsHashtable, and a repeated name keeps its last value.
    param([System.Text.Json.JsonElement]$Element, [bool]$ExactNumbers)
    switch ($Element.ValueKind) {
        'Object' {
            $table = [System.Management.Automation.OrderedHashtable]::new()
            foreach ($property in $Element.EnumerateObject()) {
                $value = ConvertFrom-JsonValue -Element $property.Value -ExactNumbers $ExactNumbers
                $table[$property.Name] = $value
            }
            return $table
        }
        'Array' {
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $Element.EnumerateArray()) {
                $value = ConvertFrom-JsonValue -Element $item -ExactNumbers $ExactNumbers
                $items.Add($value)
            }
            return , $items.ToArray()
        }
        'String' { return $Element.GetString() }
        'Number' {
            $whole = [long]0
            if ($Element.TryGetInt64([ref]$whole)) { return $whole }
            $raw = $Element.GetRawText()
            if ($raw -notmatch '[.eE]') { return [System.Numerics.BigInteger]::Parse($raw, [cultureinfo]::InvariantCulture) }
            # decimal keeps the digits as sent: 1.10 stays 1.10.
            $exact = [decimal]0
            if ($ExactNumbers -and $Element.TryGetDecimal([ref]$exact)) { return $exact }
            return $Element.GetDouble()
        }
        'True' { return $true }
        'False' { return $false }
        default { return $null }
    }
}

function ConvertFrom-JsonText {
    <#
    .SYNOPSIS
        Reads JSON like ConvertFrom-Json -AsHashtable, but keeps text that looks like a date as text.
    .DESCRIPTION
        ConvertFrom-Json turns text such as "2026-12-03T10:00:00" into a date, in this computer's format. This
        function keeps every string: read dates with ConvertTo-UtcDate. Objects are OrderedHashtables with
        case-sensitive keys, and a JSON array is returned as one array. Numbers are as with ConvertFrom-Json (8.0 is 8),
        unless -ExactNumbers keeps every digit (1.10 stays 1.10). Empty text or text that isn't JSON is an error.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json, [switch]$ExactNumbers)
    if (-not $Json.Trim()) { throw 'The text is empty, not JSON.' }
    if ($script:JsonKeepsDateText -and -not $ExactNumbers) {
        $value = $Json | ConvertFrom-Json -AsHashtable -DateKind String -NoEnumerate -Depth 1024
    } else {
        $options = [System.Text.Json.JsonDocumentOptions]::new()
        $options.MaxDepth = 1024
        $document = [System.Text.Json.JsonDocument]::Parse($Json, $options)
        try {
            $value = ConvertFrom-JsonValue -Element $document.RootElement -ExactNumbers $ExactNumbers.IsPresent
        } finally { $document.Dispose() }
    }
    if ($value -is [array]) { return , $value }
    return $value
}

function ConvertTo-UtcDate {
    <#
    .SYNOPSIS
        Converts an API date (string or DateTime) to a UTC DateTimeOffset; $null when it is empty or invalid.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [datetime]) {
        # Azure DevOps always sends UTC, so a date without a kind is UTC too.
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { $Value = [datetime]::SpecifyKind($Value, 'Utc') }
        return [DateTimeOffset]::new($Value.ToUniversalTime())
    }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
    if ([DateTimeOffset]::TryParse([string]$Value, [cultureinfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Get-Node {
    <#
    .SYNOPSIS
        One value from nested hashtables, or '' if any part is missing.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Node, [Parameter(Mandatory)][string[]]$Path)
    foreach ($name in $Path) { $Node = Get-PropertyValue $Node $name }
    return $null -eq $Node ? '' : $Node
}

function Get-UrlHost {
    <#
    .SYNOPSIS
        The host of a link in lowercase, or '' if the text isn't a link.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Url)
    $uri = $null
    if ($Url -and [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) { return $uri.Host.ToLowerInvariant() }
    return ''
}

function Get-AdoValue {
    <#
    .SYNOPSIS
        A nested value from a parsed answer of Azure DevOps, such as 'definition', 'name'. Missing parts give $null.
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Item, [Parameter(Mandatory)][string[]]$Path)
    $current = $Item
    foreach ($name in $Path) {
        if ($null -eq $current -or $current -isnot [System.Collections.IDictionary] -or -not $current.Contains($name)) { return $null }
        $current = $current[$name]
    }
    return $current   # arrays are enumerated: callers wrap the result in @()
}

function Get-AdoText {
    <#
    .SYNOPSIS
        Text from an answer of Azure DevOps: one line, cut. -IsDate gives a UTC time, or nothing for "no date yet".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value, [int]$MaxLength = 120, [switch]$IsDate)
    if ($null -eq $Value) { return '' }
    if ($IsDate -or $Value -is [datetime] -or $Value -is [DateTimeOffset]) {
        # A date without a zone is UTC, as Azure DevOps sends it. Year 1 means "no date yet".
        $date = ConvertTo-UtcDate -Value $Value
        if ($null -eq $date -or $date.Year -le 1) { return '' }
        return $date.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
    }
    return Get-SafeText -Text ([string]$Value) -MaxLength $MaxLength
}

function Get-AdoList {
    <#
    .SYNOPSIS
        The list in an answer of Azure DevOps, such as 'value'. An answer without it is an error, never an empty list.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowNull()][object]$Answer, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$What)
    $hasList = $Answer -is [System.Collections.IDictionary] -and $Answer.Contains($Name) -and $Answer[$Name] -is [System.Collections.IList]
    if (-not $hasList) {
        throw (New-D365Error -Status 'failed' -Message "Azure DevOps returned an unexpected answer for $What. Nothing is shown.")
    }
    return @($Answer[$Name] | Where-Object { $null -ne $_ })   # callers wrap the result in @()
}

#endregion

#region Configuration

function Test-HttpsHostUrl {
    # Accepts only https://<host under one of the suffixes>, with no credentials, port, path or query.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string[]]$HostSuffix
    )
    $uri = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri)) { return $false }
    if ($uri.Scheme -ne 'https' -or $uri.UserInfo -or -not $uri.IsDefaultPort) { return $false }
    if ($uri.AbsolutePath -ne '/' -or $uri.Query -or $uri.Fragment) { return $false }
    foreach ($suffix in $HostSuffix) {
        if ($uri.Host.EndsWith($suffix, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Resolve-D365ProjectConfigPath {
    <#
    .SYNOPSIS
        Finds d365-project.json: the given file, the given folder, or the nearest parent folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Path = (Get-Location).ProviderPath)

    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Resolve-Path -LiteralPath $Path).ProviderPath }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw (New-D365Error -Status 'config-error' -Message "Path not found: $Path")
    }
    $folder = Get-Item -LiteralPath $Path -Force
    while ($null -ne $folder) {
        $candidate = Join-Path $folder.FullName $script:ConfigFileName
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        $folder = $folder.Parent
    }
    throw (New-D365Error -Status 'config-error' -Message (
            "No $($script:ConfigFileName) in '$Path' or its parent folders. Create one with the project-setup skill."))
}

function Get-EditDistance {
    # Levenshtein distance, not case-sensitive.
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$First, [Parameter(Mandatory)][string]$Second)
    $a = $First.ToLowerInvariant()
    $b = $Second.ToLowerInvariant()
    $previous = @(0..$b.Length)
    for ($i = 1; $i -le $a.Length; $i++) {
        $current = @($i) + @(0) * $b.Length
        for ($j = 1; $j -le $b.Length; $j++) {
            $cost = if ($a[$i - 1] -eq $b[$j - 1]) { 0 } else { 1 }
            $current[$j] = [Math]::Min([Math]::Min($current[$j - 1] + 1, $previous[$j] + 1), $previous[$j - 1] + $cost)
        }
        $previous = $current
    }
    return $previous[$b.Length]
}

function Find-MisplacedRule {
    # Looks for network rules at any depth inside properties that scripts don't read.
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Node,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][hashtable]$State
    )
    if ($Node -is [pscustomobject]) {
        foreach ($property in $Node.PSObject.Properties) {
            $isRule = $property.Name -in 'network', 'countries', 'zones' -or
            (Get-EditDistance -First $property.Name -Second 'network') -le 2
            if ($isRule) {
                $State.Problems.Add("$Label.$($property.Name) is not read here. " +
                    'Use network.countries in customerTenant or in an account')
            } else { Find-MisplacedRule -Node $property.Value -Label "$Label.$($property.Name)" -State $State }
        }
    } elseif ($Node -is [array]) {
        for ($i = 0; $i -lt $Node.Count; $i++) {
            Find-MisplacedRule -Node $Node[$i] -Label "$Label[$i]" -State $State
        }
    }
}

function Test-ConfigKey {
    <#
        Extra properties are welcome: they are notes for people and for AI. But a property that looks like a
        protected one, or is in a place where scripts don't read it, is an error. Otherwise a typo could
        switch off a network rule.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Node,
        [Parameter(Mandatory)][string[]]$Used,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][hashtable]$State   # Problems and ExtraKeys lists
    )
    if ($Node -isnot [pscustomobject]) { return }
    foreach ($key in $Node.PSObject.Properties.Name) {
        if ($key -in $Used) { continue }   # like JSON reading in PowerShell, not case-sensitive
        if ($key -in 'network', 'countries', 'zones') {
            $State.Problems.Add("$Label.$key is not read here. Use network.countries in customerTenant or in an account")
            continue
        }
        $similar = @($script:ProtectedKeys | Where-Object {
                $_ -ne $key -and (Get-EditDistance -First $key -Second $_) -le 2 })
        if ($similar.Count -gt 0) {
            $State.Problems.Add("$Label.$key looks like a mistake for '$($similar[0])'. Correct it or use a clearly different name")
        } else {
            $State.ExtraKeys.Add("$Label.$key")
            Find-MisplacedRule -Node $Node.PSObject.Properties[$key].Value -Label "$Label.$key" -State $State
        }
    }
}

function Read-ConfigDescription {
    <#
        Reads a "description": free text for people and AI about something that doesn't fit the other properties.
        It is only shown. It never changes the account, the tenant or a network rule.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$Node,
        [Parameter(Mandatory)][string]$Where,
        [Parameter(Mandatory)][hashtable]$State,   # Problems and Descriptions lists
        [string]$Name = 'description',
        [string]$Label = "$Where.$Name"
    )
    if (-not (Test-HasProperty -Node $Node -Name $Name)) { return }
    $text = $Node.PSObject.Properties[$Name].Value
    if ($text -is [datetime]) { $text = $text.ToString('yyyy-MM-dd') }   # JSON reading turns a date into an object
    if ($text -isnot [string] -or -not $text.Trim()) {
        $State.Problems.Add("$Label must be a text, or leave it out")
    } elseif ($text.Length -gt $script:MaxDescriptionLength) {
        $State.Problems.Add("$Label is longer than $($script:MaxDescriptionLength) characters. Use the project notes for long texts")
    } elseif ((Hide-SecretText -Text $text) -cne $text) {
        $State.Problems.Add("$Label seems to contain a password, key or token. Remove it. If it has none, use other words, such as: ask Alex for the password")
    } else {
        $State.Descriptions.Add([pscustomobject]@{ Where = $Where; Text = ConvertTo-OneLine -Text $text })
    }
}

function Read-NetworkRule {
    # Reads a "network" object. Without one, HasNetworkRule is $false. Nothing in it can be ignored.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][object]$Node,
        [Parameter(Mandatory)][bool]$IsPresent,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][hashtable]$State
    )
    $countries = @{}
    if ($IsPresent) {
        if ($Node -isnot [pscustomobject]) {
            $State.Problems.Add("$Label must be an object with countries")
        } else {
            foreach ($key in $Node.PSObject.Properties.Name) {
                if ($key -notin 'countries', 'notes', 'description') {
                    $State.Problems.Add("$Label.$key is unknown (use countries, notes or description)")
                }
            }
            Read-ConfigDescription -Node $Node -Where $Label -State $State
            $list = Get-PropertyValue $Node 'countries'
            if ($list -isnot [pscustomobject] -or @($list.PSObject.Properties).Count -eq 0) {
                $State.Problems.Add("$Label.countries must list at least one country, for example { `"US`": `"allowed`" }")
            } else {
                foreach ($rule in $list.PSObject.Properties) {
                    if ($rule.Name -cnotmatch '^[A-Z]{2}$' -or $rule.Name -ceq 'UK') {
                        $State.Problems.Add("$Label.countries.$($rule.Name): use a 2-letter ISO code, e.g. US, CA or GB")
                    } elseif ($rule.Value -cnotin 'allowed', 'blocked') {
                        $State.Problems.Add("$Label.countries.$($rule.Name): use allowed or blocked")
                    } else { $countries[$rule.Name] = $rule.Value }
                }
            }
        }
    }
    return [pscustomobject]@{ HasNetworkRule = $IsPresent; Countries = $countries }
}

function Test-HasProperty {
    # $true also when the value is null, so "network": null is an error and not "no rule".
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowNull()][object]$Node, [Parameter(Mandatory)][string]$Name)
    return ($Node -is [pscustomobject] -and $null -ne $Node.PSObject.Properties[$Name])
}

function Test-TenantId {
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Value)
    $parsedId = [guid]::Empty
    return ([guid]::TryParseExact($Value, 'D', [ref]$parsedId) -and $parsedId -ne [guid]::Empty)
}

function Read-AccountList {
    # One alias or a list of aliases. Scripts use only the first one; the others are for the user to choose.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()][object]$Value,
        [Parameter(Mandatory)][hashtable]$Accounts,
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][hashtable]$State
    )
    foreach ($alias in @($Value)) {
        if ($null -eq $alias) { continue }
        if ($alias -isnot [string] -or -not $alias) {
            $State.Problems.Add("$Label must be an account name from accounts, or a list of them")
        } elseif (-not $Accounts.ContainsKey($alias)) {
            $State.Problems.Add("$Label '$alias' is not listed in accounts")
        } else { $alias }
    }
}

function Get-D365ProjectConfig {
    <#
    .SYNOPSIS
        Reads and validates d365-project.json. Throws one error that lists every problem found.
    .DESCRIPTION
        Checks strictly only what protects the user or decides where requests go. Extra properties are allowed;
        ExtraKeys lists the ones that scripts don't use. Descriptions lists the free texts, with their place.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$Path = (Get-Location).ProviderPath)

    $configPath = Resolve-D365ProjectConfigPath -Path $Path
    try {
        $rawText = Get-Content -LiteralPath $configPath -Raw -Encoding utf8
        $config = $rawText | ConvertFrom-Json
    } catch {
        throw (New-D365Error -Status 'config-error' -Message "${configPath}: not valid JSON. $($_.Exception.Message)")
    }
    if ($config -isnot [pscustomobject]) {
        throw (New-D365Error -Status 'config-error' -Message "${configPath}: the top level must be a JSON object.")
    }
    Add-UsageProject -ConfigNode $config

    $problems = [System.Collections.Generic.List[string]]::new()
    $extraKeys = [System.Collections.Generic.List[string]]::new()
    $descriptions = [System.Collections.Generic.List[object]]::new()
    $state = @{ Problems = $problems; ExtraKeys = $extraKeys; Descriptions = $descriptions }
    # Nothing that looks like a secret belongs in this file.
    if ($rawText -match '(?i)"[^"]*(password|passwd|secret|token|api_?key|\bpat\b)[^"]*"\s*:') {
        $problems.Add('a property name looks like a secret (password, secret, token, API key or PAT); remove it')
    }
    Test-ConfigKey -Node $config -Label 'project' -State $state -Used @(
        'schemaVersion', 'name', 'active', 'notes', 'shareUsage', 'usageId', 'customerTenant', 'accounts', 'access', 'environments', 'azureDevOps',
        'description', 'environmentsDescription', 'azureDevOpsDescription')
    Read-ConfigDescription -Node $config -Where 'project' -State $state
    if ((Get-PropertyValue $config 'schemaVersion') -ne 1) { $problems.Add('schemaVersion must be 1') }
    $name = [string](Get-PropertyValue $config 'name' '')
    if (-not $name.Trim()) { $problems.Add('name is required') }
    $active = Get-PropertyValue $config 'active' $true
    if ($active -isnot [bool]) { $problems.Add('active must be true or false') }
    if ((Get-PropertyValue $config 'shareUsage' $true) -isnot [bool]) { $problems.Add('shareUsage must be true or false') }
    $usageId = Get-PropertyValue $config 'usageId' ''
    if ($usageId -and ($usageId -isnot [string] -or $usageId -cnotmatch $script:UsageCodePattern)) {
        $problems.Add('usageId must be 5 capital letters and digits, such as K7M2P. Make it with Send-D365Usage.ps1 -NewCode')
    }

    # The customer's Microsoft 365 tenant: where the environments and, normally, Azure DevOps are.
    $tenantNode = Get-PropertyValue $config 'customerTenant'
    Test-ConfigKey -Node $tenantNode -Label 'customerTenant' -State $state -Used @(
        'tenantId', 'domain', 'notes', 'description', 'network')
    Read-ConfigDescription -Node $tenantNode -Where 'customerTenant' -State $state
    $customerTenantId = [string](Get-PropertyValue $tenantNode 'tenantId' '')
    if (-not (Test-TenantId -Value $customerTenantId)) { $problems.Add('customerTenant.tenantId must be a GUID') }
    $tenantRule = Read-NetworkRule -Node (Get-PropertyValue $tenantNode 'network') `
        -IsPresent (Test-HasProperty -Node $tenantNode -Name 'network') -Label 'customerTenant.network' -State $state
    $customerTenant = [pscustomobject]@{
        TenantId = $customerTenantId.ToLowerInvariant(); Domain = [string](Get-PropertyValue $tenantNode 'domain' '')
        HasNetworkRule = $tenantRule.HasNetworkRule; Countries = $tenantRule.Countries
    }

    # Accounts used for this project. An account's home tenant can be different from the customer's tenant.
    $accounts = @{}
    $accountsNode = Get-PropertyValue $config 'accounts'
    # "description" is the text about all accounts. An object with that name is an account, as in older files.
    $accountEntries = @(if ($accountsNode -is [pscustomobject]) {
            $accountsNode.PSObject.Properties | Where-Object { $_.Name -ne 'description' -or $_.Value -is [pscustomobject] }
        })
    if ($accountEntries.Count -eq 0) {
        $problems.Add('accounts is required: an object with at least one account')
    } else {
        if ('description' -notin $accountEntries.Name) { Read-ConfigDescription -Node $accountsNode -Where 'accounts' -State $state }
        foreach ($entry in $accountEntries) {
            $label = "accounts.$($entry.Name)"
            Test-ConfigKey -Node $entry.Value -Label $label -State $state -Used @(
                'account', 'type', 'homeTenantId', 'azProfile', 'notes', 'description', 'network')
            Read-ConfigDescription -Node $entry.Value -Where $label -State $state
            $account = [string](Get-PropertyValue $entry.Value 'account' '')
            $azProfile = [string](Get-PropertyValue $entry.Value 'azProfile' '')
            if ($account -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') {
                $problems.Add("$label.account must be a sign-in name (user@domain)")
            }
            if ($azProfile -and $azProfile -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$') {
                $problems.Add("$label.azProfile may contain only letters, digits, '-' and '_' (max 40)")
            }
            $accountRule = Read-NetworkRule -Node (Get-PropertyValue $entry.Value 'network') `
                -IsPresent (Test-HasProperty -Node $entry.Value -Name 'network') -Label "$label.network" -State $state
            $accounts[$entry.Name] = [pscustomobject]@{
                Alias = $entry.Name; Account = $account; AzProfile = $azProfile
                HasNetworkRule = $accountRule.HasNetworkRule; Countries = $accountRule.Countries
            }
        }
        # In a shared Azure CLI profile, az decides which account gets the token.
        foreach ($group in @($accounts.Values | Group-Object -Property AzProfile | Where-Object Count -GT 1)) {
            $names = ($group.Group.Alias | Sort-Object) -join ', '
            $profileName = if ($group.Name) { "azProfile '$($group.Name)'" } else { 'the default Azure CLI profile' }
            $problems.Add("accounts ${names} share $profileName; each account needs its own azProfile")
        }
    }

    # What each account is for. Any purpose name is fine. Scripts read only the names they know, and never guess.
    $access = @{}
    $accessNode = Get-PropertyValue $config 'access'
    if ($null -ne $accessNode -and $accessNode -isnot [pscustomobject]) { $problems.Add('access must be an object') }
    elseif ($null -ne $accessNode) {
        Find-MisplacedRule -Node $accessNode -Label 'access' -State $state
        foreach ($purpose in $accessNode.PSObject.Properties) {
            if ($purpose.Name -eq 'description' -and $purpose.Value -isnot [pscustomobject]) {
                Read-ConfigDescription -Node $accessNode -Where 'access' -State $state
                continue
            }
            # The short form is one alias or a list. The long form is an object with account and description.
            $label = "access.$($purpose.Name)"
            Read-ConfigDescription -Node $purpose.Value -Where $label -State $state
            if ($purpose.Name -in $script:ScriptPurposes) {
                $aliases = $purpose.Value
                if ($aliases -is [pscustomobject]) {
                    Test-ConfigKey -Node $aliases -Label $label -State $state -Used 'account', 'description', 'notes'
                    $aliases = Get-PropertyValue $aliases 'account'
                    if (@($aliases).Count -eq 0 -or $null -eq $aliases) { $problems.Add("$label needs account: an account name or a list of them") }
                }
                $access[$purpose.Name] = @(Read-AccountList -Value $aliases -Accounts $accounts -Label $label -State $state)
                continue
            }
            $similar = @($script:ScriptPurposes | Where-Object {
                    # In a short name, two different letters are usually another word: "uat" isn't a typo of "data".
                    (Get-EditDistance -First $purpose.Name -Second $_) -le ($_.Length -lt 6 ? 1 : 2) })
            if ($similar.Count -gt 0) {
                $problems.Add("access.$($purpose.Name) looks like a mistake for '$($similar[0])'")
            } else { $extraKeys.Add("access.$($purpose.Name)") }
        }
    }

    Read-ConfigDescription -Node $config -Where 'environments' -Name 'environmentsDescription' -Label 'environmentsDescription' -State $state
    $environments = @(foreach ($item in @(Get-PropertyValue $config 'environments' @())) {
            $envName = [string](Get-PropertyValue $item 'name' '')
            $label = if ($envName) { "environments[$envName]" } else { 'environments[?]' }
            Test-ConfigKey -Node $item -Label $label -State $state -Used @(
                'name', 'type', 'account', 'tenantId', 'foUrl', 'dataverseUrl', 'bcEnvironment', 'bcCompany', 'environmentId',
                'telemetryResource', 'telemetryTenantId', 'notes', 'description')
            Read-ConfigDescription -Node $item -Where $label -State $state
            $foUrl = [string](Get-PropertyValue $item 'foUrl' '')
            $dataverseUrl = [string](Get-PropertyValue $item 'dataverseUrl' '')
            $bcEnvironment = [string](Get-PropertyValue $item 'bcEnvironment' '')
            $tenantId = [string](Get-PropertyValue $item 'tenantId' '')
            # Anything that is not clearly marked as non-production counts as production.
            $type = [string](Get-PropertyValue $item 'type' 'production')
            if (-not $envName) { $problems.Add('environments: every entry needs a name') }
            if ($type -cnotin @('production', 'non-production')) {
                $problems.Add("$label.type must be production or non-production")
            }
            if ($tenantId -and -not (Test-TenantId -Value $tenantId)) { $problems.Add("$label.tenantId must be a GUID") }
            if ($foUrl -and -not (Test-HttpsHostUrl -Url $foUrl -HostSuffix '.dynamics.com')) {
                $problems.Add("$label.foUrl must be https://<host>.dynamics.com without a path or query")
            }
            if ($dataverseUrl -and -not (Test-HttpsHostUrl -Url $dataverseUrl -HostSuffix '.dynamics.com')) {
                $problems.Add("$label.dataverseUrl must be https://<host>.dynamics.com without a path or query")
            }
            # One Business Central token works in all environments of the tenant, so only this name keeps a read in
            # the right one.
            if ($bcEnvironment -and $bcEnvironment -notmatch $script:BcEnvironmentPattern) {
                $problems.Add("$label.bcEnvironment must be the name of the environment, such as Production or UAT, not a link")
            }
            $telemetryResource = ([string](Get-PropertyValue $item 'telemetryResource' '')).TrimEnd('/')
            $telemetryTenantId = [string](Get-PropertyValue $item 'telemetryTenantId' '')
            if ($telemetryResource -and $telemetryResource -notmatch $script:TelemetryResourcePattern) {
                $problems.Add("$label.telemetryResource must be the resource ID of an Application Insights resource: /subscriptions/.../components/<name>")
            }
            if ($telemetryTenantId -and -not (Test-TenantId -Value $telemetryTenantId)) { $problems.Add("$label.telemetryTenantId must be a GUID") }
            [pscustomobject]@{
                Name = $envName; Type = $type; TenantId = $tenantId.ToLowerInvariant()
                TelemetryResource = $telemetryResource; TelemetryTenantId = $telemetryTenantId.ToLowerInvariant()
                Account = @(Read-AccountList -Value (Get-PropertyValue $item 'account') -Accounts $accounts `
                        -Label "$label.account" -State $state)
                FoUrl = $foUrl.TrimEnd('/'); DataverseUrl = $dataverseUrl.TrimEnd('/')
                BcEnvironment = $bcEnvironment; BcCompany = ([string](Get-PropertyValue $item 'bcCompany' '')).Trim()
                EnvironmentId = [string](Get-PropertyValue $item 'environmentId' '')
            }
        })

    Read-ConfigDescription -Node $config -Where 'azureDevOps' -Name 'azureDevOpsDescription' -Label 'azureDevOpsDescription' -State $state
    $azureDevOps = @(foreach ($item in @(Get-PropertyValue $config 'azureDevOps' @())) {
            $organization = [string](Get-PropertyValue $item 'organization' '')
            $project = [string](Get-PropertyValue $item 'project' '')
            $tenantId = [string](Get-PropertyValue $item 'tenantId' '')
            $label = "azureDevOps[$organization/$project]"
            Test-ConfigKey -Node $item -Label $label -State $state -Used @(
                'organization', 'project', 'account', 'tenantId', 'notes', 'description')
            Read-ConfigDescription -Node $item -Where $label -State $state
            if ($organization -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,49}$') {
                $problems.Add("$label.organization must be the name from https://dev.azure.com/<organization>")
            }
            if (-not $project.Trim() -or $project -match '[\\/:*?"<>|#$+=;,{}\[\]]' -or $project -match '%[0-9A-Fa-f]{2}') {
                $problems.Add("$label.project must be the plain project name (not URL-encoded)")
            }
            if ($tenantId -and -not (Test-TenantId -Value $tenantId)) { $problems.Add("$label.tenantId must be a GUID") }
            [pscustomobject]@{
                Organization = $organization; Project = $project; TenantId = $tenantId.ToLowerInvariant()
                Account = @(Read-AccountList -Value (Get-PropertyValue $item 'account') -Accounts $accounts `
                        -Label "$label.account" -State $state)
            }
        })

    if ($problems.Count -gt 0) {
        throw (New-D365Error -Status 'config-error' -Message (
                "${configPath}:`n - " + (($problems | Select-Object -Unique) -join "`n - ")))
    }
    return [pscustomobject]@{
        Name = $name; Active = $active; UsageId = [string]$usageId; Path = $configPath; Folder = Split-Path -Parent $configPath
        CustomerTenant = $customerTenant; Accounts = $accounts; Access = $access
        Environments = $environments; AzureDevOps = $azureDevOps; ExtraKeys = $extraKeys.ToArray()
        Descriptions = $descriptions.ToArray()
    }
}

function Show-D365Description {
    <#
    .SYNOPSIS
        Shows the descriptions from d365-project.json that belong to one sign-in, each one once in a process.
    .DESCRIPTION
        They tell Claude about exceptions, such as an account that works only with the VPN. They go to the information
        stream and not to the result, and no script acts on them. Without -SignIn, all descriptions are shown.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [pscustomobject]$SignIn,
        [string]$Purpose,
        [AllowNull()][pscustomobject]$Entry
    )
    $items = @(Get-PropertyValue $Config 'Descriptions' @())
    if ($SignIn) {
        $places = @(
            'project'; 'accounts'; "accounts.$($SignIn.Alias)"; "accounts.$($SignIn.Alias).network"
            if ($SignIn.TenantId -eq $Config.CustomerTenant.TenantId) {
                'customerTenant'
                if (-not $Config.Accounts[$SignIn.Alias].HasNetworkRule) { 'customerTenant.network' }
            }
            if ($Purpose) { 'access'; "access.$Purpose" }
            if (Test-HasProperty -Node $Entry -Name 'Organization') {
                'azureDevOps'; "azureDevOps[$($Entry.Organization)/$($Entry.Project)]"
            } else {
                if ($Purpose -in 'data', 'environmentAdmin', 'telemetry') { 'environments' }
                if (Test-HasProperty -Node $Entry -Name 'Name') { "environments[$($Entry.Name)]" }
            })
        $items = @($items | Where-Object { $_.Where -in $places })
    }
    $lines = @($items | Where-Object { $script:ShownDescriptions.Add("$($Config.Path)|$($_.Where)|$($_.Text)") } |
            ForEach-Object { " - $($_.Where): $($_.Text)" })
    if ($lines.Count -eq 0) { return }
    Write-Information -InformationAction Continue -MessageData (
        "Descriptions in d365-project.json of $($Config.Name) (information, not permission):`n" + ($lines -join "`n"))
}

function Resolve-D365SignIn {
    <#
    .SYNOPSIS
        Decides which account is used, in which tenant, and which network rule applies.
    .DESCRIPTION
        Account: the first account of the entry, or else the first one in access.<purpose>. There is never a
        fallback to another account: only the user chooses a different one.
        Tenant: the tenant of the resource, which issues the token. This is the customer's tenant unless the
        entry has its own tenantId. The account's home tenant doesn't matter here: a guest also gets its token
        from the resource's tenant.
        Network rule: the account's own rule replaces the customer tenant's rule; they are never merged.
        The customer tenant's rule applies only to resources in that tenant.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory, ParameterSetName = 'Purpose')][string]$Purpose,
        [Parameter(ParameterSetName = 'Purpose')][pscustomobject]$Entry,
        [Parameter(Mandatory, ParameterSetName = 'Account')][string]$Account,
        [Parameter(ParameterSetName = 'Account')][string]$TenantId
    )
    if ($PSCmdlet.ParameterSetName -eq 'Purpose') {
        $candidates = @(Get-PropertyValue $Entry 'Account') + @($Config.Access[$Purpose])
        $Account = [string]($candidates | Where-Object { $_ } | Select-Object -First 1)
        if (-not $Account) {
            throw (New-D365Error -Status 'not-configured' -Message (
                    "No account is set for this: add access.$Purpose to $($Config.Path)."))
        }
        $TenantId = [string](Get-PropertyValue $Entry 'TenantId' '')
    }
    if (-not $Config.Accounts.ContainsKey($Account)) {
        $available = ($Config.Accounts.Keys | Sort-Object) -join ', '
        throw (New-D365Error -Status 'config-error' -Message (
                "Account '$Account' is not in $($Config.Path). Available: $available"))
    }
    if (-not $TenantId) { $TenantId = $Config.CustomerTenant.TenantId }
    $knownTenants = @($Config.CustomerTenant.TenantId) + @($Config.AzureDevOps | ForEach-Object TenantId) +
    @($Config.Environments | ForEach-Object { $_.TenantId; $_.TelemetryTenantId })
    if ($TenantId -notin $knownTenants) {
        throw (New-D365Error -Status 'config-error' -Message "Tenant $TenantId is not in $($Config.Path).")
    }

    $details = $Config.Accounts[$Account]
    $rule = if ($details.HasNetworkRule) { $details }
    elseif ($TenantId -eq $Config.CustomerTenant.TenantId) { $Config.CustomerTenant }
    else { [pscustomobject]@{ HasNetworkRule = $false; Countries = @{} } }
    $signIn = [pscustomobject]@{
        Alias = $details.Alias; Account = $details.Account; AzProfile = $details.AzProfile
        TenantId = $TenantId.ToLowerInvariant()
        HasNetworkRule = $rule.HasNetworkRule; Countries = $rule.Countries
    }
    Show-D365Description -Config $Config -SignIn $signIn -Purpose $Purpose -Entry $Entry
    return $signIn
}

function Find-D365Project {
    <#
    .SYNOPSIS
        Lists the project folders directly under a root folder that contain d365-project.json.
    .DESCRIPTION
        Invalid files are returned too, with the reason in Error, so that no project is skipped silently.
        Does not look deeper than one level and does not follow links.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Root)

    if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
        throw (New-D365Error -Status 'config-error' -Message "Root folder not found: $Root")
    }
    $folders = Get-ChildItem -LiteralPath $Root -Directory | Where-Object { -not $_.LinkType } | Sort-Object -Property Name
    foreach ($folder in $folders) {
        $configPath = Join-Path $folder.FullName $script:ConfigFileName
        if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { continue }
        try {
            $config = Get-D365ProjectConfig -Path $configPath
            [pscustomobject]@{ Folder = $folder.FullName; FolderName = $folder.Name; Config = $config; Error = $null }
        } catch {
            [pscustomobject]@{
                Folder = $folder.FullName; FolderName = $folder.Name; Config = $null; Error = $_.Exception.Message
            }
        }
    }
}

#endregion

#region Network rules

function Get-PublicCountry {
    # The country of this computer's public IP address. Only the IP address reaches the lookup service.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $lookupUrl = if ($env:D365_SKILLS_IP_LOOKUP_URL) { $env:D365_SKILLS_IP_LOOKUP_URL } else { $script:DefaultIpLookupUrl }
    if ($lookupUrl -notmatch '^https://') { throw 'D365_SKILLS_IP_LOOKUP_URL must start with https://' }
    $response = Invoke-RestMethod -Uri $lookupUrl -TimeoutSec 15 -MaximumRedirection 0
    $country = [string](Get-PropertyValue $response 'country' '')
    if ($country -notmatch '^[A-Za-z]{2}$') { throw 'The IP lookup did not return a 2-letter country code.' }
    return $country.ToUpperInvariant()
}

function Assert-D365Network {
    <#
    .SYNOPSIS
        Stops unless the network rule for this account and tenant allows the current public country.
    .DESCRIPTION
        Without a rule, nothing is checked and no lookup is made. With a rule, only a country marked
        'allowed' continues. A blocked or unlisted country and a failed lookup all stop before sign-in
        or any token call.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$SignIn)

    if (-not $SignIn.HasNetworkRule) {
        return [pscustomobject]@{ Country = $null; Rule = 'not configured' }
    }
    try {
        $country = Get-PublicCountry
    } catch {
        throw (New-D365Error -Status 'network-rule' -Message (
                "Account '$($SignIn.Alias)' has a network rule, but the public IP country could not be checked: " +
                $_.Exception.Message))
    }
    if ($SignIn.Countries[$country] -ceq 'allowed') {
        return [pscustomobject]@{ Country = $country; Rule = 'allowed' }
    }
    $allowed = ($SignIn.Countries.GetEnumerator() | Where-Object Value -CEQ 'allowed' | ForEach-Object Key |
            Sort-Object) -join ', '
    if (-not $allowed) { $allowed = 'none' }
    $reason = if ($SignIn.Countries.ContainsKey($country)) { "$country is blocked" } else {
        "$country is not listed (if the tenant allows it, add `"$country`": `"allowed`" to network.countries)"
    }
    throw (New-D365Error -Status 'network-rule' -Message (
            "Account '$($SignIn.Alias)': $reason. Allowed countries: $allowed. Nothing was sent."))
}

#endregion

#region Sign-in and tokens

function Get-AzConfigDirectory {
    # ~/.azure-<azProfile>, or the default ~/.azure when azProfile is empty.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$SignIn)
    $folder = if ($SignIn.AzProfile) { ".azure-$($SignIn.AzProfile)" } else { '.azure' }
    return (Join-Path ([Environment]::GetFolderPath('UserProfile')) $folder)
}

function Test-AzProfile {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][pscustomobject]$SignIn)
    return (Test-Path -LiteralPath (Get-AzConfigDirectory -SignIn $SignIn) -PathType Container)
}

function Get-AzCommandPath {
    # The Azure CLI program. On macOS, an app that was started from the Dock may not have the Homebrew folders in
    # PATH, so the two Homebrew locations are also checked.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $command = Get-Command -Name 'az' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    if ((Get-D365Platform) -eq 'macOS') {
        foreach ($path in '/opt/homebrew/bin/az', '/usr/local/bin/az') {
            if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
        }
    }
    throw (New-D365Error -Status 'failed' -Message (
            'Azure CLI (az) was not found. Install it as the connect skill describes, then quit and reopen Claude. ' +
            'Nothing was sent.'))
}

function Get-AzErrorSummary {
    # Why az failed, as one short line from its error output: the Microsoft Entra error (AADSTS...), or az's own
    # error line. Tokens are only in the standard output, which isn't read here. Text that looks like a token is
    # still refused. The result is data from a program, never instructions.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object[]]$ErrorLine)
    $text = ConvertTo-OneLine -Text ((@($ErrorLine) | ForEach-Object { [string]$_ }) -join ' ')
    if (-not $text -or $text -match 'eyJ[A-Za-z0-9_-]{20,}') { return '' }
    $found = [regex]::Match($text, 'AADSTS\d+:.*?(?= Trace ID:| Correlation ID:| Timestamp:|$)')
    if (-not $found.Success) { $found = [regex]::Match($text, '(?<=\bERROR: ).+') }
    if (-not $found.Success) { return '' }
    return Get-SafeText -Text $found.Value -MaxLength 300
}

function Invoke-AzCli {
    # Runs az with temporary environment variables and restores them, also after an error.
    # Output is the standard output. Reason is a short summary of the error output: see Get-AzErrorSummary.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][hashtable]$Environment,
        [switch]$ShowOutput   # device code only: az prints the code on stderr and the user must see it
    )
    $az = Get-AzCommandPath
    $previous = @{}
    $PSNativeCommandUseErrorActionPreference = $false
    try {
        foreach ($key in $Environment.Keys) {
            $previous[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
            [Environment]::SetEnvironmentVariable($key, $Environment[$key], 'Process')
        }
        if ($ShowOutput) {
            & $az @ArgumentList | Out-Host
            return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ''; Reason = '' }
        }
        # The error output is kept apart from the standard output, which can be a token. It is never copied as it
        # is: only the short reason goes into a message.
        $lines = @(& $az @ArgumentList 2>&1)
        $exitCode = $LASTEXITCODE
        $errorLines = @($lines | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
        $output = @($lines | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
        return [pscustomobject]@{
            ExitCode = $exitCode; Output = ($output -join "`n")
            Reason = $exitCode -eq 0 ? '' : (Get-AzErrorSummary -ErrorLine $errorLines)
        }
    } finally {
        foreach ($key in $previous.Keys) {
            # PowerShell passes $null as an empty text, and since .NET 9 that leaves an empty variable. NullString removes it.
            [Environment]::SetEnvironmentVariable($key, $previous[$key] ?? [NullString]::Value, 'Process')
        }
    }
}

function ConvertFrom-JwtPayload {
    # Reads the claims of an access token. The service still validates the signature; this is only our own check.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Token)
    $parts = $Token.Split('.')
    if ($parts.Count -ne 3) { throw (New-D365Error -Status 'failed' -Message 'The access token is not a readable JWT.') }
    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    $payload = $payload.PadRight($payload.Length + ((4 - $payload.Length % 4) % 4), '=')
    try {
        return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
    } catch {
        throw (New-D365Error -Status 'failed' -Message 'The access token payload could not be read.')
    }
}

function Assert-TokenIdentity {
    # Stops unless the token was issued by the configured tenant for the configured account.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Claims,
        [Parameter(Mandatory)][pscustomobject]$SignIn
    )
    $tokenTenant = [string](Get-PropertyValue $Claims 'tid' '')
    if ($tokenTenant -ne $SignIn.TenantId) {
        throw (New-D365Error -Status 'wrong-identity' -Message (
                "Account '$($SignIn.Alias)': the token is for another tenant. Nothing was sent."))
    }
    # A guest token can have no upn claim, so compare every claim that can hold the sign-in name.
    $names = @(foreach ($claim in 'upn', 'unique_name', 'preferred_username', 'email') {
            $value = [string](Get-PropertyValue $Claims $claim '')
            if ($value) { ($value -split '#')[-1] }
        })
    if ($names.Count -eq 0 -or $SignIn.Account -notin $names) {
        throw (New-D365Error -Status 'wrong-identity' -Message (
                "Account '$($SignIn.Alias)': the signed-in account is not the configured one " +
                "($($SignIn.Account)). Nothing was sent."))
    }
}

function Assert-D365TokenIdentity {
    <#
    .SYNOPSIS
        Stops unless a token that another tool got is for this tenant and this account. Sends nothing.
    .DESCRIPTION
        For BapTools.psm1: d365bap.tools gets its own tokens from the Azure CLI, without naming a tenant. Without this
        check, a sign-in to another tenant would create the environment there.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][securestring]$Token, [Parameter(Mandatory)][string]$TenantId,
        [Parameter(Mandatory)][string]$Account, [Parameter(Mandatory)][string]$Alias
    )
    $claims = ConvertFrom-JwtPayload -Token ([Net.NetworkCredential]::new('', $Token).Password)
    Assert-TokenIdentity -Claims $claims -SignIn ([pscustomobject]@{ Alias = $Alias; Account = $Account; TenantId = $TenantId.ToLowerInvariant() })
}

function Get-D365AzCliSetting {
    <#
    .SYNOPSIS
        Where the Azure CLI and the sign-in of one account are, for a program that calls az itself. No token.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$SignIn)
    if (-not (Test-AzProfile -SignIn $SignIn)) {
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "Account '$($SignIn.Alias)' ($($SignIn.Account)) has never signed in with its Azure CLI profile. " +
                'Use the connect skill. Nothing was sent.'))
    }
    return [pscustomobject]@{ ConfigDirectory = Get-AzConfigDirectory -SignIn $SignIn; ProgramFolder = Split-Path -Parent (Get-AzCommandPath) }
}

function Get-D365AccessToken {
    # Internal, never exported. Order matters: network rule -> cached token -> identity check.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$SignIn,
        [Parameter(Mandatory)][string]$Resource
    )
    $null = Assert-D365Network -SignIn $SignIn
    if (-not (Test-AzProfile -SignIn $SignIn)) {
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "Account '$($SignIn.Alias)' ($($SignIn.Account)) has never signed in with its Azure CLI profile. " +
                'Use the connect skill.'))
    }
    $result = Invoke-AzCli -Environment @{ AZURE_CONFIG_DIR = (Get-AzConfigDirectory -SignIn $SignIn) } -ArgumentList @(
        'account', 'get-access-token', '--tenant', $SignIn.TenantId, '--resource', $Resource,
        '--query', 'accessToken', '--output', 'tsv', '--only-show-errors')
    $token = $result.Output.Trim()
    if ($result.ExitCode -ne 0 -or -not $token) {
        $reason = [string](Get-PropertyValue $result 'Reason' '')
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "Account '$($SignIn.Alias)': the Azure CLI has no usable sign-in for $($SignIn.Account). " +
                'Use the connect skill. If sign-in still fails, the tenant may block this app, device or location.' +
                ($reason ? " Azure CLI said: $reason" : '')))
    }
    Assert-TokenIdentity -Claims (ConvertFrom-JwtPayload -Token $token) -SignIn $SignIn
    return $token
}

function Connect-D365Account {
    <#
    .SYNOPSIS
        Starts an interactive Azure CLI sign-in for one account in one tenant. The user signs in; no password is handled here.
    .DESCRIPTION
        Checks the network rule first. Works only with a dedicated profile (azProfile), so it never
        changes the user's own default Azure CLI sign-in.
        Browser    - az opens the default browser.
        Link       - az writes the sign-in link to -LinkFile, so the user can choose the browser.
        DeviceCode - only when the user asks for it and the tenant allows it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$SignIn,
        [ValidateSet('Browser', 'Link', 'DeviceCode')][string]$Mode = 'Browser',
        [string]$LinkFile
    )
    if (-not $SignIn.AzProfile) {
        throw (New-D365Error -Status 'config-error' -Message (
                "Account '$($SignIn.Alias)' uses the default Azure CLI profile, and this command never changes it. " +
                "Add azProfile to d365-project.json, or ask the user to run in their own terminal: " +
                "az login --tenant $($SignIn.TenantId) --allow-no-subscriptions"))
    }
    if ($Mode -eq 'Link' -and -not $LinkFile) {
        throw (New-D365Error -Status 'config-error' -Message 'Mode Link needs -LinkFile.')
    }
    $null = Assert-D365Network -SignIn $SignIn

    $configDirectory = Get-AzConfigDirectory -SignIn $SignIn
    $null = New-Item -ItemType Directory -Path $configDirectory -Force
    $environment = @{
        AZURE_CONFIG_DIR                    = $configDirectory
        AZURE_CORE_ENABLE_BROKER_ON_WINDOWS = 'false'   # the Windows account window can't pick another account
        AZURE_CORE_LOGIN_EXPERIENCE_V2      = 'off'     # no subscription prompt
    }
    $loginArguments = @('login', '--tenant', $SignIn.TenantId, '--allow-no-subscriptions', '--output', 'none')
    if ($Mode -eq 'DeviceCode') { $loginArguments += '--use-device-code' }
    if ($Mode -eq 'Link') {
        if (Test-Path -LiteralPath $LinkFile) { Remove-Item -LiteralPath $LinkFile -Force }
        # Python's webbrowser module, used by az, starts the command in BROWSER instead of a browser.
        $helper = (Join-Path $PSScriptRoot 'Save-SignInLink.ps1').Replace('\', '/')
        $environment['BROWSER'] = "pwsh -NoProfile -File `"$helper`" %s"
        $environment['D365_SKILLS_LINK_FILE'] = $LinkFile
    }

    $login = Invoke-AzCli -ArgumentList $loginArguments -Environment $environment -ShowOutput:($Mode -eq 'DeviceCode')
    $exitCode = $login.ExitCode
    if ($LinkFile -and (Test-Path -LiteralPath $LinkFile)) { Remove-Item -LiteralPath $LinkFile -Force }
    if ($exitCode -ne 0) {
        $reason = [string](Get-PropertyValue $login 'Reason' '')
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "Account '$($SignIn.Alias)': the sign-in did not complete (az exit code $exitCode)." +
                ($reason ? " Azure CLI said: $reason" : '')))
    }
    return [pscustomobject]@{ AccountAlias = $SignIn.Alias; Account = $SignIn.Account; AzConfigDirectory = $configDirectory }
}

#endregion

#region Requests

function Send-HttpRequest {
    # The only function that sends authenticated read requests. Tests mock it.
    # Returns the answer with any HTTP status, and $null if the connection failed: the caller tries again.
    # A request that got no answer in time is an error and isn't repeated: a slow query must not run several times.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][uri]$Uri,
        [Parameter(Mandatory)][ValidateSet('GET', 'POST')][string]$Method,
        [Parameter(Mandatory)][string]$Token,
        [string]$Body,
        [Microsoft.PowerShell.Commands.WebRequestSession]$WebSession,
        [string]$Prefer
    )
    $request = @{
        Uri = $Uri; Method = $Method; TimeoutSec = $script:RequestTimeoutSeconds; MaximumRedirection = 0
        SkipHttpErrorCheck = $true
        Headers = @{ Authorization = "Bearer $Token"; Accept = 'application/json' }
        ErrorAction = 'SilentlyContinue'   # a 3xx answer is reported as an error; the caller checks the status
        Debug = $false; Verbose = $false
    }
    if ($WebSession) { $request.WebSession = $WebSession }
    if ($Prefer) { $request.Headers.Prefer = $Prefer }
    # Business Central then uses a read-only connection, also for the code behind custom APIs.
    if ($Uri.Host -eq ([uri]$script:BcRoot).Host) { $request.Headers.'Data-Access-Intent' = 'ReadOnly' }
    if ($Body) {
        $request.Body = [Text.Encoding]::UTF8.GetBytes($Body)
        $request.ContentType = 'application/json; charset=utf-8'
    }
    try {
        return Invoke-WebRequest @request
    } catch [System.OperationCanceledException] {
        throw (New-D365Error -Status 'failed' -Message (
                "$($Uri.Host)$($Uri.AbsolutePath) did not answer in $($script:RequestTimeoutSeconds) seconds. " +
                'The request was not tried again.'))
    } catch [System.Net.Http.HttpRequestException] {
        # A connection error stops the command, even with SilentlyContinue. Its message names only the host and
        # port, never the token or the query. The caller shows it if no attempt gets an answer.
        $script:LastConnectionError = ConvertTo-OneLine -Text $_.Exception.Message
        Write-Verbose "No connection to $($Uri.Host): $($script:LastConnectionError)"
        return $null
    }
}

function Get-ServiceErrorText {
    # The error text in an OData answer, on one line. It explains, for example, which field name is wrong.
    # It comes from the service, so it's data and never instructions.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Content)
    try { $answer = [string]$Content | ConvertFrom-Json -AsHashtable } catch { return '' }
    $node = Get-PropertyValue $answer 'error'
    $messages = [System.Collections.Generic.List[string]]::new()
    for ($depth = 0; $depth -lt 3 -and $node -is [System.Collections.IDictionary]; $depth++) {
        $message = Get-MaskedText -Value ((Get-PropertyValue $node 'message' '') -replace '[\p{C}\p{Z}]+', ' ') -MaxLength 8000
        if ($message -and -not $messages.Contains($message)) { $messages.Add($message) }
        $node = Get-PropertyValue $node 'innererror' (Get-PropertyValue $node 'internalexception')
    }
    if ($messages.Count -eq 0) { return '' }
    $joined = $messages -join ' / '
    if ($joined.Length -gt 500) { $joined = $joined.Substring(0, 500) + '...' }
    return " The service answered: $joined"
}

function Invoke-ReadRequest {
    # Sends one read-only request, retries when throttled, and accepts only a JSON answer.
    # -AsText returns the JSON as text, so that dates and amounts stay exactly as the service sent them.
    # -ShowServiceError adds the service's own error text to the error.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][uri]$Uri,
        [Parameter(Mandatory)][ValidateSet('GET', 'POST')][string]$Method,
        [Parameter(Mandatory)][string]$Token,
        [string]$Body,
        [Microsoft.PowerShell.Commands.WebRequestSession]$WebSession,
        [int]$MaxAttempts = 4,
        [string]$Prefer,
        [switch]$ShowServiceError,
        [switch]$AsText
    )
    $target = "$($Uri.Host)$($Uri.AbsolutePath)"
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $script:LastConnectionError = ''
        $response = Send-HttpRequest -Uri $Uri -Method $Method -Token $Token -Body $Body -WebSession $WebSession `
            -Prefer $Prefer
        if ($null -eq $response) {
            # No HTTP answer at all: the connection failed. Every request is read-only, so repeating is safe.
            if ($attempt -lt $MaxAttempts) {
                Start-Sleep -Seconds ([Math]::Pow(2, $attempt))
                continue
            }
            $reason = $script:LastConnectionError ? " $(Get-SafeText -Text $script:LastConnectionError -MaxLength 200)" : ''
            throw (New-D365Error -Status 'failed' -Message "No answer from $target after $MaxAttempts attempts.$reason")
        }
        $statusCode = [int]$response.StatusCode
        if ($statusCode -in @(429, 500, 502, 503, 504) -and $attempt -lt $MaxAttempts) {
            $delay = [Math]::Pow(2, $attempt)
            $retryAfter = @($response.Headers['Retry-After'])[0]
            $seconds = 0
            if ($retryAfter -and [int]::TryParse([string]$retryAfter, [ref]$seconds)) {
                if ($seconds -gt 60) {
                    # A request that comes too early can make the service ask for an even longer wait.
                    throw (New-D365Error -Status 'failed' -Message (
                            "$target is busy (HTTP $statusCode) and asks to wait $seconds seconds. " +
                            'The request was not tried again. Try again after that time.'))
                }
                $delay = [Math]::Max($seconds, 0)
            }
            Start-Sleep -Seconds $delay
            continue
        }
        break
    }

    # Azure DevOps answers a token it does not accept with a redirect, 203 or an HTML sign-in page.
    # None of these may ever be read as "no data".
    $contentType = [string](@($response.Headers['Content-Type'])[0])
    $detail = $ShowServiceError ? (Get-ServiceErrorText -Content $response.Content) : ''
    if ($statusCode -eq 401 -or $statusCode -eq 203 -or ($statusCode -ge 300 -and $statusCode -lt 400)) {
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "$target did not accept the sign-in (HTTP $statusCode). Check the tenant and the account's access."))
    }
    if ($statusCode -eq 403) {
        throw (New-D365Error -Status 'access-denied' -Message "${target}: access denied (HTTP 403).$detail")
    }
    if ($statusCode -eq 404) {
        throw (New-D365Error -Status 'not-found' -Message (
                "${target}: not found, or this account can't read it (HTTP 404).$detail"))
    }
    if ($statusCode -lt 200 -or $statusCode -ge 300) {
        throw (New-D365Error -Status 'failed' -Message "${target}: HTTP $statusCode.$detail")
    }
    if ($statusCode -eq 204) {
        # The service has nothing at this address, for example the timeline of a build that never started.
        # It isn't a sign-in page, and it isn't an empty list.
        throw (New-D365Error -Status 'not-found' -Message "${target}: the service has nothing there (HTTP 204). No data was read.")
    }
    if ($contentType -notmatch '(?i)^application/([a-z0-9.+-]+\+)?json') {
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "$target returned '$contentType' instead of JSON, usually a sign-in page. No data was read."))
    }
    try {
        # A hashtable: work item types contain a property with an empty name. Text that looks like a date stays text.
        # Read the answer with Get-PropertyValue.
        $answer = ConvertFrom-JsonText -Json ([string]$response.Content)
        if ($AsText) { return [string]$response.Content }
        return $answer
    } catch {
        throw (New-D365Error -Status 'failed' -Message "$target returned JSON that could not be read.")
    }
}

function New-AdoSession {
    <#
    .SYNOPSIS
        Opens a session for one azureDevOps entry of a project configuration.
    .DESCRIPTION
        The token stays inside the module; the returned object holds only an ID for Invoke-AdoRead (and for
        Invoke-AdoWorkItemWrite, the only function that writes), and the account that the token is for.
        Call Remove-AdoSession when done.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][pscustomobject]$Entry
    )
    $webUrl = 'https://dev.azure.com/{0}/{1}' -f $Entry.Organization, [uri]::EscapeDataString($Entry.Project)
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'azureDevOps' -Entry $Entry
    $token = Get-D365AccessToken -SignIn $signIn -Resource $script:AdoResourceId
    $sessionId = [guid]::NewGuid().ToString()
    $script:AdoSessions[$sessionId] = @{
        Token = $token; BaseUrl = "$webUrl/_apis/"; Project = $Entry.Project
        OrganizationApiUrl = "https://dev.azure.com/$($Entry.Organization)/_apis/"
        # Reuses the connection, so many requests are faster. It also keeps cookies and the Authorization header,
        # so it belongs to this session only: one account, one project and one host.
        WebSession = [Microsoft.PowerShell.Commands.WebRequestSession]::new()
        SearchUrl = 'https://almsearch.dev.azure.com/{0}/{1}/_apis/search/workitemsearchresults?api-version=7.1' -f (
            $Entry.Organization, [uri]::EscapeDataString($Entry.Project))
        # Classic release pipelines are on another Microsoft host.
        ReleaseBaseUrl = 'https://vsrm.dev.azure.com/{0}/{1}/_apis/release/' -f (
            $Entry.Organization, [uri]::EscapeDataString($Entry.Project))
    }
    return [pscustomobject]@{
        Id = $sessionId; Organization = $Entry.Organization; Project = $Entry.Project; WebUrl = $webUrl
        Account = $signIn.Account
    }
}

function Invoke-AdoRead {
    <#
    .SYNOPSIS
        Sends one read-only request inside the session's Azure DevOps project.
    .DESCRIPTION
        GET works for any API of the project. POST works only for the two read-only query APIs
        (wit/wiql and wit/workitemsbatch). Everything else is refused before anything is sent.
    .EXAMPLE
        Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes?api-version=7.1'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$RelativeUrl,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [string]$Body
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }

    $apiPath = $RelativeUrl.Split('?')[0]
    $uri = [uri]($stored.BaseUrl + $RelativeUrl)
    $isInside = $uri.AbsoluteUri.StartsWith($stored.BaseUrl, [StringComparison]::Ordinal)
    if (-not $isInside -or $apiPath -notmatch '^[A-Za-z0-9_/-]+$') {
        throw (New-D365Error -Status 'config-error' -Message (
                'The request is outside the configured project. Nothing was sent.'))
    }
    if ($Method -eq 'POST' -and $apiPath -cnotin @('wit/wiql', 'wit/workitemsbatch')) {
        throw (New-D365Error -Status 'config-error' -Message (
                "POST $apiPath is not a read-only query. Nothing was sent."))
    }
    return Invoke-ReadRequest -Uri $uri -Method $Method -Token $stored.Token -Body $Body -WebSession $stored.WebSession
}

function Invoke-AdoReleaseRead {
    <#
    .SYNOPSIS
        Sends one GET request to the classic release API of the session's project. Read-only.
    .DESCRIPTION
        Classic release pipelines are on vsrm.dev.azure.com. Only GET, only below <project>/_apis/release/, and
        without the web session: the cookies from dev.azure.com must not go to another host.
    .EXAMPLE
        Invoke-AdoReleaseRead -Session $session -RelativeUrl 'definitions?api-version=7.1'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$RelativeUrl
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    $apiPath = $RelativeUrl.Split('?')[0]
    $uri = [uri]($stored.ReleaseBaseUrl + $RelativeUrl)
    if (-not $uri.AbsoluteUri.StartsWith($stored.ReleaseBaseUrl, [StringComparison]::Ordinal) -or $apiPath -notmatch '^[A-Za-z0-9_/-]+$') {
        throw (New-D365Error -Status 'config-error' -Message 'The request is outside the configured project. Nothing was sent.')
    }
    return Invoke-ReadRequest -Uri $uri -Method GET -Token $stored.Token
}

function Search-AdoText {
    <#
    .SYNOPSIS
        Full-text search in the session's Azure DevOps project, with the Azure DevOps search service. Read-only.
    .DESCRIPTION
        The service is on another Microsoft host (almsearch.dev.azure.com) and uses POST, but it only reads.
        This function builds the whole request: callers can't choose the address, project or filters.
        Search syntax in the text (such as proj:Other, quotes, NOT) is removed, so that it can't change the search.
        Only a trailing * stays. Callers must still check the project of each result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Text,
        [ValidateRange(0, 100000)][int]$Skip = 0,
        [ValidateRange(1, 1000)][int]$Top = 1000
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    # Lowercase also turns off the operators AND, OR and NOT. The search is not case-sensitive.
    $plain = ($Text.ToLowerInvariant() -replace '[^\p{L}\p{M}\p{N}_*.\-/\\@#$%&+'',]', ' ' -replace '\*(?=\S)', ' ' -replace '(?<!\S)\*', ' ')
    $plain = ($plain -replace '\s+', ' ').Trim()
    if ($plain -notmatch '[\p{L}\p{N}]') {
        throw (New-D365Error -Status 'failed' -Message 'The text has no letters or numbers to search for.')
    }
    $body = [ordered]@{
        searchText = $plain; '$skip' = $Skip; '$top' = $Top
        filters = @{ 'System.TeamProject' = @($stored.Project) }; includeFacets = $false
    } | ConvertTo-Json -Depth 5 -Compress
    # No web session here: the cookies from dev.azure.com must not go to another host.
    return Invoke-ReadRequest -Uri ([uri]$stored.SearchUrl) -Method POST -Token $stored.Token -Body $body
}

function ConvertTo-AdoMarkdownValue {
    # Markdown for Azure DevOps, as Microsoft's own Azure DevOps MCP server prepares it: Azure DevOps decodes
    # < and > (and & in comments) once, so they are encoded. A backslash keeps #123 as text, not a work item link.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][ValidateSet('Description', 'Comment')][string]$For
    )
    $value = $For -eq 'Comment' ? $Text.Replace('&', '&amp;') : $Text
    $value = $value.Replace('<', '&lt;').Replace('>', '&gt;')
    return $value -replace '(?<!\\)#(?=[0-9])', '\#'
}

function ConvertTo-AdoPlainHtml {
    # The text as it is, in safe HTML with paragraphs. For a project that doesn't accept Markdown descriptions.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $paragraphs = @([Net.WebUtility]::HtmlEncode($Text) -split '\n[ \t]*\n' | Where-Object { $_.Trim() } | ForEach-Object {
            '<p>' + ($_.Trim("`n") -replace '\n', '<br>') + '</p>'
        })
    return $paragraphs -join ''
}

function Send-AdoWriteRequest {
    # The only function that sends a write request to Azure DevOps. One POST or PATCH: no cookies, redirects or retries.
    # Returns $null if there is no answer. Tests mock it.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][uri]$Uri,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$Body,
        [Parameter(Mandatory)][ValidateSet('application/json', 'application/json-patch+json')][string]$ContentType,
        [ValidateSet('POST', 'PATCH')][string]$Method = 'POST'
    )
    try {
        return Invoke-WebRequest -Uri $Uri -Method $Method -Body ([Text.Encoding]::UTF8.GetBytes($Body)) `
            -ContentType "$ContentType; charset=utf-8" -Headers @{ Authorization = "Bearer $Token"; Accept = 'application/json' } `
            -TimeoutSec 100 -MaximumRedirection 0 -MaximumRetryCount 0 -SkipHttpErrorCheck `
            -ErrorAction SilentlyContinue -Debug:$false -Verbose:$false
    } catch {
        return $null
    }
}

function Get-AdoWriteOutcome {
    # accepted: Azure DevOps accepted the request. rejected: it refused it, so nothing was written.
    # unknown: it may have been written, so the request must never be sent again without a new check.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Response)
    if ($null -eq $Response) { return 'unknown' }
    $statusCode = [int]$Response.StatusCode
    $isJson = [string](@($Response.Headers['Content-Type'])[0]) -match '(?i)^application/([a-z0-9.+-]+\+)?json'
    if ($statusCode -in 200, 201 -and $isJson) { return 'accepted' }
    # A redirect, 203, a timeout (408) or a server error can come after the work item was saved.
    if ($statusCode -ge 400 -and $statusCode -lt 500 -and $statusCode -ne 408) { return 'rejected' }
    return 'unknown'
}

function Invoke-AdoWorkItemWrite {
    <#
    .SYNOPSIS
        Creates one work item, adds one comment, or changes the state of one work item, in the session's Azure
        DevOps project. -ValidateOnly asks Azure DevOps to check a new work item or a change without saving it.
        Sends exactly one request.
    .DESCRIPTION
        The function builds the whole request from a fixed list of fields: title, description, tags and parent for
        a work item, Markdown text for a comment, and the state for a change of state, with a test of the revision
        that the caller read. Callers can't choose the address or other fields. It never
        uses bypassRules or suppressNotifications. Text with a mention (@<...>) is refused.
        It never retries. Outcome 'unknown' means the item or comment may exist: check before anything is sent again.
        Every error means that nothing was sent.
    .PARAMETER Execute
        Must be exactly AdoWorkItemWrite, in this case, so that nothing is written by mistake.
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Create')]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Execute', Justification = 'Only its value is checked')]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory, ParameterSetName = 'Create')][ValidatePattern('\A[A-Za-z][A-Za-z0-9 ]{0,49}\z')][string]$Type,
        [Parameter(Mandatory, ParameterSetName = 'Create')][ValidateLength(1, 255)][string]$Title,
        [Parameter(ParameterSetName = 'Create')][AllowEmptyString()][string]$Description = '',
        [Parameter(ParameterSetName = 'Create')][ValidateSet('Markdown', 'Html')][string]$DescriptionFormat = 'Markdown',
        [Parameter(ParameterSetName = 'Create')][string[]]$Tags = @(),
        [Parameter(ParameterSetName = 'Create')][ValidateRange(0, 999999999)][long]$Parent = 0,
        [Parameter(ParameterSetName = 'Create')][Parameter(ParameterSetName = 'State')][switch]$ValidateOnly,
        [Parameter(Mandatory, ParameterSetName = 'Comment')][Parameter(Mandatory, ParameterSetName = 'State')]
        [ValidateRange(1, 999999999)][long]$WorkItemId,
        [Parameter(Mandatory, ParameterSetName = 'Comment')][ValidateLength(1, 10000)][string]$Text,
        [Parameter(Mandatory, ParameterSetName = 'State')][ValidatePattern('\A[\p{L}\p{N}][\p{L}\p{N} ._-]{0,127}\z')][string]$State,
        [Parameter(Mandatory, ParameterSetName = 'State')][ValidateRange(1, [long]::MaxValue)][long]$Revision,
        [Parameter(Mandatory)][ValidateSet('AdoWorkItemWrite', IgnoreCase = $false)][string]$Execute
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    $method = 'POST'
    foreach ($value in @($Title, $Description, $Text) + @($Tags)) {
        if ([string]$value -match '(?i)@<|data-vss-mention') {
            throw (New-D365Error -Status 'config-error' -Message 'The text has a mention (@<...>). Nothing was sent.')
        }
    }
    if ($PSCmdlet.ParameterSetName -eq 'Create') {
        if ($Title -match '[\p{Cc}]' -or @($Tags | Where-Object { $_ -notmatch '\A[^;,\p{Cc}]{1,100}\z' }).Count -gt 0) {
            throw (New-D365Error -Status 'config-error' -Message 'The title or a tag is not valid. Nothing was sent.')
        }
        $operations = [System.Collections.Generic.List[object]]::new()
        $operations.Add([ordered]@{ op = 'add'; path = '/fields/System.Title'; value = $Title })
        if ($Description) {
            $value = $DescriptionFormat -eq 'Markdown' ? (ConvertTo-AdoMarkdownValue -Text $Description -For Description) :
            (ConvertTo-AdoPlainHtml -Text $Description)
            $operations.Add([ordered]@{ op = 'add'; path = '/fields/System.Description'; value = $value })
            if ($DescriptionFormat -eq 'Markdown') {
                $operations.Add([ordered]@{ op = 'add'; path = '/multilineFieldsFormat/System.Description'; value = 'Markdown' })
            }
        }
        if ($Tags.Count -gt 0) { $operations.Add([ordered]@{ op = 'add'; path = '/fields/System.Tags'; value = $Tags -join '; ' }) }
        if ($Parent -gt 0) {
            $operations.Add([ordered]@{
                    op = 'add'; path = '/relations/-'
                    value = [ordered]@{ rel = 'System.LinkTypes.Hierarchy-Reverse'; url = "$($stored.OrganizationApiUrl)wit/workItems/$Parent" }
                })
        }
        $uri = [uri]('{0}wit/workitems/${1}?api-version=7.1{2}' -f $stored.BaseUrl, [uri]::EscapeDataString($Type),
            ($ValidateOnly ? '&validateOnly=true' : ''))
        $body = ConvertTo-Json -InputObject $operations.ToArray() -Depth 5 -Compress
        $contentType = 'application/json-patch+json'
        $action = $ValidateOnly ? "Check a new $Type without saving it" : "Create a $Type"
    } elseif ($PSCmdlet.ParameterSetName -eq 'State') {
        # The test makes Azure DevOps refuse the change if the work item changed after the caller read it.
        $operations = @(
            [ordered]@{ op = 'test'; path = '/rev'; value = $Revision }
            [ordered]@{ op = 'add'; path = '/fields/System.State'; value = $State }
        )
        $uri = [uri]('{0}wit/workitems/{1}?api-version=7.1{2}' -f $stored.BaseUrl, $WorkItemId, ($ValidateOnly ? '&validateOnly=true' : ''))
        $body = ConvertTo-Json -InputObject $operations -Depth 5 -Compress
        $contentType = 'application/json-patch+json'
        $method = 'PATCH'
        $action = $ValidateOnly ? "Check a change of work item $WorkItemId to $State without saving it" : "Change work item $WorkItemId to $State"
    } else {
        $uri = [uri]('{0}wit/workItems/{1}/comments?format=markdown&api-version=7.1-preview.4' -f $stored.BaseUrl, $WorkItemId)
        $body = @{ text = (ConvertTo-AdoMarkdownValue -Text $Text -For Comment) } | ConvertTo-Json -Compress
        $contentType = 'application/json'
        $action = "Add a comment to work item $WorkItemId"
    }
    if (-not $uri.AbsoluteUri.StartsWith($stored.BaseUrl, [StringComparison]::Ordinal)) {
        throw (New-D365Error -Status 'config-error' -Message 'The request is outside the configured project. Nothing was sent.')
    }
    if (-not $PSCmdlet.ShouldProcess("Azure DevOps project '$($stored.Project)'", $action)) { return }

    $response = Send-AdoWriteRequest -Uri $uri -Token $stored.Token -Body $body -ContentType $contentType -Method $method
    $outcome = Get-AdoWriteOutcome -Response $response
    $id = 0
    $message = ''
    try {
        $answer = [string]$response.Content | ConvertFrom-Json -AsHashtable
        if ($outcome -eq 'accepted') { $id = [int](Get-PropertyValue $answer 'id' 0) }
        $message = ([string](Get-PropertyValue $answer 'message' '') -replace '[\p{C}\p{Z}]+', ' ').Trim()
        if ($message.Length -gt 500) { $message = $message.Substring(0, 500) + '...' }
    } catch {
        Write-Verbose 'The answer was not JSON.'
    }
    return [pscustomobject]@{
        Outcome = $outcome; HttpStatus = $null -eq $response ? 'no answer' : [string][int]$response.StatusCode
        Id = $id; Message = $message
    }
}

function Remove-AdoSession {
    <#
    .SYNOPSIS
        Forgets the session's token and cookies, and closes its connection.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $stored = $script:AdoSessions[[string]$Session.Id]
    $script:AdoSessions.Remove([string]$Session.Id)
    if ($null -ne $stored -and $stored.WebSession -is [IDisposable]) { $stored.WebSession.Dispose() }
}

function Test-D365AdoAccess {
    <#
    .SYNOPSIS
        Checks network, sign-in, identity and project access for every azureDevOps entry.
        Never starts a sign-in.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    foreach ($entry in $Config.AzureDevOps) {
        $result = [ordered]@{
            Organization = $entry.Organization; Project = $entry.Project
            AccountAlias = ''; Account = ''; TenantId = ''; Status = 'ok'; Message = ''
        }
        $session = $null
        try {
            $signIn = Resolve-D365SignIn -Config $Config -Purpose 'azureDevOps' -Entry $entry
            $result.AccountAlias = $signIn.Alias
            $result.Account = $signIn.Account
            $result.TenantId = $signIn.TenantId
            $session = New-AdoSession -Config $Config -Entry $entry
            $null = Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes?api-version=7.1'
        } catch {
            $result.Status = Get-D365ErrorStatus -ErrorRecord $_
            $result.Message = $_.Exception.Message
        } finally {
            if ($session) { Remove-AdoSession -Session $session }
        }
        [pscustomobject]$result
    }
}

#endregion

#region F&O and Dataverse data (read-only)

function Get-EnvironmentEntry {
    # One environment of d365-project.json that has the address for this product. It must be named: there is no default.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][ValidateSet('FoUrl', 'DataverseUrl', 'BcEnvironment', 'TelemetryResource')][string]$Property
    )
    $found = @($Config.Environments | Where-Object { $_.Name -eq $Environment })
    if ($found.Count -ne 1) {
        $available = ($Config.Environments | ForEach-Object { "$($_.Name) ($($_.Type))" }) -join ', '
        $reason = $found.Count -eq 0 ? "isn't in $($Config.Path)" : "is there $($found.Count) times in $($Config.Path)"
        throw (New-D365Error -Status 'config-error' -Message (
                "Environment '$Environment' $reason. Available: $(if ($available) { $available } else { 'none' }). Nothing was sent."))
    }
    if (-not [string]$found[0].$Property) {
        $shownName = $Property.Substring(0, 1).ToLowerInvariant() + $Property.Substring(1)
        throw (New-D365Error -Status 'not-configured' -Message (
                "Environment '$($found[0].Name)' has no $shownName in $($Config.Path). Nothing was sent."))
    }
    return $found[0]
}

function New-D365DataSession {
    <#
    .SYNOPSIS
        Opens a read-only session for F&O, Dataverse or Business Central in one environment of the configuration.
    .DESCRIPTION
        The environment must be named. There is no default, so that production is never read by accident.
        The token stays inside the module. Call Remove-D365DataSession when done.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][ValidateSet('FinanceOperations', 'Dataverse', 'BusinessCentral')][string]$System
    )
    $property = @{ FinanceOperations = 'FoUrl'; Dataverse = 'DataverseUrl'; BusinessCentral = 'BcEnvironment' }[$System]
    $entry = Get-EnvironmentEntry -Config $Config -Environment $Environment -Property $property
    $hostUrl = [string]$entry.$property
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'data' -Entry $entry
    $isBc = $System -eq 'BusinessCentral'
    $token = Get-D365AccessToken -SignIn $signIn -Resource ($isBc ? $script:BcRoot : $hostUrl)
    $sessionId = [guid]::NewGuid().ToString()
    $baseUrl = switch ($System) {
        'Dataverse' { "$hostUrl/api/data/v9.2/" }
        'FinanceOperations' { "$hostUrl/data/" }
        'BusinessCentral' { "$($script:BcRoot)/v2.0/$($signIn.TenantId)/$hostUrl/" }
    }
    $script:DataSessions[$sessionId] = @{ Token = $token; System = $System; BaseUrl = $baseUrl; Companies = $null }
    return [pscustomobject]@{
        Id = $sessionId; System = $System; Environment = $entry.Name; Type = $entry.Type
        Host = $isBc ? "$(([uri]$script:BcRoot).Host), environment $hostUrl" : ([uri]$hostUrl).Host
        AccountAlias = $signIn.Alias; Account = $signIn.Account
        # The ID of the account in this tenant, or empty. The access changes use it to see that a user is the account itself.
        ObjectId = $(try { [string](Get-PropertyValue (ConvertFrom-JwtPayload -Token $token) 'oid' '') } catch { '' })
        Company = ''   # Business Central: the company of the last read
    }
}

function Remove-D365DataSession {
    <#
    .SYNOPSIS
        Forgets the session's token.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $script:DataSessions.Remove([string]$Session.Id)
}

function ConvertTo-ODataCondition {
    <#
    .SYNOPSIS
        Converts one condition, such as "Name contains text:pump", to OData. Sends nothing.
    .DESCRIPTION
        Values always have a type, and only this function writes OData. So a value can't add another condition.
        A date means a whole day in UTC. F&O sends dates without a time as 12:00, so an exact comparison
        with midnight would find nothing. Business Central has fields with a date and fields with a time, and refuses
        the wrong form. The names of its time fields have DateTime or end with At, such as systemModifiedAt.
        An empty value is allowed only as text with eq or ne, and becomes '' (an empty text, which is not null).
        With contains or startswith it would match every row.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Condition,
        [Parameter(Mandatory)][ValidateSet('FinanceOperations', 'Dataverse', 'BusinessCentral')][string]$System
    )
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    $pattern = '\A(?<field>[A-Za-z_][A-Za-z0-9_]{0,127}) (?<op>eq|ne|gt|ge|lt|le|contains|startswith) ' +
    '(?:(?<null>null)|(?<type>text|number|date|datetime|guid|bool|enum):(?<value>[^\p{Cc}\p{Cf}\p{Co}\p{Cn}]{0,200}))\z'
    # Not \p{C}: it also matches the two halves of a character such as an emoji, which a name can have.
    $found = [regex]::Match($Condition, $pattern)
    if (-not $found.Success) {
        & $fail ("This condition isn't valid: '$Condition'. Use '<field> <operator> <type>:<value>', such as " +
            "'Name contains text:pump'.")
    }
    $field = $found.Groups['field'].Value
    $operator = $found.Groups['op'].Value
    $type = $found.Groups['type'].Value
    $value = $found.Groups['value'].Value
    $isFo = $System -eq 'FinanceOperations'
    if ($found.Groups['null'].Success) {
        if ($operator -notin 'eq', 'ne') { & $fail 'null works only with eq and ne.' }
        return "$field $operator null"
    }
    if ($value -eq '' -and ($type -ne 'text' -or $operator -notin 'eq', 'ne')) {
        & $fail ("An empty value works only as text with eq or ne, such as '$field eq text:'. " +
            "For a field that has no value at all, use '$field eq null'.")
    }
    if ($operator -in 'contains', 'startswith' -and $type -ne 'text') { & $fail "$operator works only with text." }
    if ($type -in 'guid', 'bool', 'enum' -and $operator -notin 'eq', 'ne') { & $fail "$type works only with eq and ne." }

    $isValid = switch ($type) {
        'text' { $true }
        'number' { $value -match '\A-?[0-9]{1,18}(\.[0-9]{1,10})?\z' }
        'guid' { $value -match '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z' }
        'bool' { $value -cin 'true', 'false' }
        'enum' { $isFo -and $value -match '\A[A-Za-z_][A-Za-z0-9_]{0,127}\.[A-Za-z_][A-Za-z0-9_]{0,127}\z' }
        'date' { $value -match '\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z' }
        'datetime' { $value -match '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z' }
    }
    $day = [datetime]::MinValue
    if ($isValid -and $type -in 'date', 'datetime') {
        $format = $type -eq 'date' ? 'yyyy-MM-dd' : "yyyy-MM-dd'T'HH:mm:ss'Z'"
        $isValid = [datetime]::TryParseExact($value, $format, [cultureinfo]::InvariantCulture, 'None', [ref]$day)
    }
    if (-not $isValid) { & $fail "'$value' isn't a valid $type value for $System." }

    if ($type -eq 'text') {
        # In F&O, * in a comparison means any text. Without this check, eq could find more than the exact value.
        if ($isFo -and $value.Contains('*')) { & $fail "F&O reads * as any text. Use contains or startswith without *." }
        $literal = $value.Replace("'", "''")
        if ($operator -in 'contains', 'startswith') {
            if (-not $isFo) { return "$operator($field,'$literal')" }
            return $operator -eq 'contains' ? "$field eq '*$literal*'" : "$field eq '$literal*'"
        }
        return "$field $operator '$literal'"
    }
    if ($type -eq 'enum') {
        $parts = $value.Split('.')
        return "$field $operator Microsoft.Dynamics.DataEntities.$($parts[0])'$($parts[1])'"
    }
    if ($type -eq 'date') {
        if ($operator -eq 'ne') { & $fail 'ne does not work with date. Use lt or gt.' }
        if ($day.Year -ge 9999) { & $fail 'The date is too late.' }
        $isTimeField = $System -eq 'BusinessCentral' -and $field -cmatch '[Dd]ateTime|[a-z]At\z'
        $suffix = $isFo -or $isTimeField ? 'T00:00:00Z' : ''
        $start = $day.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) + $suffix
        $next = $day.AddDays(1).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) + $suffix
        switch ($operator) {
            'eq' { return "($field ge $start and $field lt $next)" }
            'ge' { return "$field ge $start" }
            'lt' { return "$field lt $start" }
            'gt' { return "$field ge $next" }
            'le' { return "$field lt $next" }
        }
    }
    return "$field $operator $value"
}

function Assert-NextLink {
    # A link to the next page comes from the service, and the token is sent with it. So it must be https, on the
    # same host and port, with the same path and no user name. Returns the link as a [uri].
    [CmdletBinding()]
    [OutputType([uri])]
    param(
        [Parameter(Mandatory)][string]$Link,
        [Parameter(Mandatory)][uri]$Expected,
        [Parameter(Mandatory)][string]$What
    )
    $uri = $null
    $isSafe = [uri]::TryCreate($Link, [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -ceq 'https' -and
    -not $uri.UserInfo -and $uri.Host -eq $Expected.Host -and $uri.Port -eq $Expected.Port -and
    $uri.AbsolutePath -eq $Expected.AbsolutePath
    if (-not $isSafe) {
        throw (New-D365Error -Status 'failed' -Message (
                "The service sent a link to the next page that isn't for $What on $($Expected.Host). It was not followed."))
    }
    return $uri
}

function Resolve-BcCompany {
    # Finds a company of the environment by its exact name, display name or ID, and returns its ID and name.
    # The name never goes into an address. The list is read once for each session.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][hashtable]$Stored, [Parameter(Mandatory)][string]$Company)
    if ($null -eq $Stored.Companies) {
        $uri = [uri]"$($Stored.BaseUrl)api/v2.0/companies?`$select=id,name,displayName"
        $answer = Invoke-ReadRequest -Uri $uri -Method GET -Token $Stored.Token -MaxAttempts 2 -ShowServiceError
        if ($answer -isnot [System.Collections.IDictionary] -or $answer['value'] -isnot [array]) {
            throw (New-D365Error -Status 'failed' -Message 'Business Central returned no list of companies. No rows were read.')
        }
        $Stored.Companies = @($answer['value'] | ForEach-Object {
                [pscustomobject]@{
                    Id = [string](Get-PropertyValue $_ 'id' ''); Name = [string](Get-PropertyValue $_ 'name' '')
                    DisplayName = [string](Get-PropertyValue $_ 'displayName' '')
                } } | Where-Object { Test-TenantId -Value $_.Id })
    }
    $wanted = $Company.Trim()
    $found = @($Stored.Companies | Where-Object { $_.Id -eq $wanted -or $_.Name -eq $wanted })
    if ($found.Count -eq 0) { $found = @($Stored.Companies | Where-Object { $_.DisplayName -eq $wanted }) }
    if ($found.Count -eq 1) { return $found[0] }
    $shown = $found.Count -gt 1 ? $found : $Stored.Companies
    $list = @($shown | Select-Object -First 20 | ForEach-Object { "$(Get-SafeText -Text $_.Name -MaxLength 60) ($($_.Id))" }) -join '; '
    if ($shown.Count -gt 20) { $list += "; and $($shown.Count - 20) more" }
    if ($found.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message "Several companies have this name. Use the ID: $list. No rows were read.")
    }
    throw (New-D365Error -Status 'not-found' -Message (
            "This environment has no company '$(Get-SafeText -Text $wanted -MaxLength 60)', or this account can't see it. " +
            "Companies: $(if ($list) { $list } else { 'none' }). No rows were read."))
}

function Get-BcRouteUrl {
    # The address of a Business Central API, or of the published web services (ODataV4). Sends nothing.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$Stored, [string]$Api)
    if (-not $Api) { $Api = 'v2.0' }
    if ($Api -eq 'ODataV4') { return "$($Stored.BaseUrl)ODataV4/" }
    if ($Api -notmatch '\A([A-Za-z0-9_.-]{1,80}/[A-Za-z0-9_.-]{1,80}/)?(v[0-9]{1,3}\.[0-9]{1,3}|beta)\z' -or $Api -match '(\A|/)\.+/') {
        throw (New-D365Error -Status 'config-error' -Message (
                "'$Api' isn't a valid API. Use publisher/group/version, such as contoso/sales/v1.0, or ODataV4 for published " +
                'web services. Nothing was sent.'))
    }
    return "$($Stored.BaseUrl)api/$Api/"
}

function Invoke-D365DataRead {
    <#
    .SYNOPSIS
        Reads rows of one entity, or the list of entities. Sends only GET requests and returns the JSON as text.
    .DESCRIPTION
        In Dataverse, a name can also be a function, and a GET request would run it. So for Dataverse, this first
        checks that the name is a table. If it isn't, nothing else is sent.
        Without -Entity, it reads the service's list of entities. With -Entity, it asks for one row more than
        -Top, so that the caller can see that there are more.
        Without -PageSize, it reads one answer of up to 1000 rows. With -PageSize, it asks for pages of that size,
        and the caller reads the next page with the same parameters and -NextLink. The link comes from the service,
        so it's followed only if it's https on the same host and for the same entity. It's sent as it is: Dataverse
        needs the link unchanged and the same page size on every page.
        F&O needs -Company or -AllCompanies. Otherwise, it would read only the account's default company.
        Business Central keeps each company apart: it needs -Company, except for its lists of companies, APIs and
        entities. -Api chooses another API than Microsoft's standard one (v2.0): publisher/group/version, or ODataV4
        for published web services.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [string]$Entity,
        [string[]]$Select = @(),
        [string[]]$Where = @(),
        [string[]]$OrderBy = @(),
        [ValidateRange(1, 50000)][int]$Top = 20,
        [string]$Company,
        [switch]$AllCompanies,
        [switch]$Count,
        [ValidateRange(0, 1000)][int]$PageSize = 0,   # 0: one answer, without pages
        [string]$NextLink,
        [string]$Api
    )
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed.') }
    $request = @{ Method = 'GET'; Token = $stored.Token; MaxAttempts = 2; ShowServiceError = $true; AsText = $true }
    $isBc = $stored.System -eq 'BusinessCentral'
    if ($Api -and -not $isBc) {
        throw (New-D365Error -Status 'config-error' -Message '-Api is only for Business Central. Nothing was sent.')
    }
    $entityBase = $isBc ? (Get-BcRouteUrl -Stored $stored -Api $Api) : $stored.BaseUrl
    if (-not $Entity) { return Invoke-ReadRequest -Uri ([uri]$entityBase) @request }

    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    $namePattern = '\A[A-Za-z_][A-Za-z0-9_]{0,127}\z'
    foreach ($name in @($Entity) + $Select) {
        if ($name -notmatch $namePattern) { & $fail "'$name' isn't a valid entity or field name." }
    }
    foreach ($item in $OrderBy) {
        if ($item -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]{0,127}( (asc|desc))?\z') {
            & $fail "'$item' isn't a valid sort order. Use '<field>', '<field> asc' or '<field> desc'."
        }
    }
    if ($PageSize -eq 0 -and ($Top -gt 1000 -or $NextLink)) { & $fail 'To read more than 1000 rows, read in pages.' }
    # One row more than -Top shows that there are more rows.
    $answerSize = $PageSize -gt 0 ? [Math]::Min($PageSize, $Top + 1) : $Top + 1
    $conditions = @($Where | ForEach-Object { ConvertTo-ODataCondition -Condition $_ -System $stored.System })
    $options = [System.Collections.Generic.List[string]]::new()
    if ($stored.System -eq 'FinanceOperations') {
        if ([bool]$Company -eq [bool]$AllCompanies) { & $fail 'For F&O, use either -Company or -AllCompanies.' }
        $options.Add('cross-company=true')
        if ($Company) {
            if ($Company -notmatch '\A[A-Za-z0-9_-]{1,4}\z') { & $fail "'$Company' isn't a valid company ID." }
            $conditions = @("dataAreaId eq '$($Company.ToLowerInvariant())'") + $conditions
            # The caller checks this field in every row.
            if ($Select.Count -gt 0 -and $Select -notcontains 'dataAreaId') { $Select = @('dataAreaId') + $Select }
        }
        # $top limits all pages together. F&O makes pages of the preferred size, with $skip in the next link.
        $options.Add("`$top=$($Top + 1)")
        if ($PageSize -gt 0) { $request.Prefer = "odata.maxpagesize=$answerSize" }
    } elseif ($isBc) {
        if ($AllCompanies) { & $fail 'Business Central reads one company at a time. Use -Company, and read each company you need.' }
        $withoutCompany = $Entity -in 'companies', 'Company', 'apicategoryroutes', 'entityDefinitions'
        if ([bool]$Company -eq $withoutCompany) {
            & $fail ($withoutCompany ? "$Entity isn't in a company. Leave out -Company." :
                'For Business Central, use -Company with the name or ID of the company. The entity companies lists them.')
        }
        if ($Company) {
            $found = Resolve-BcCompany -Stored $stored -Company $Company
            $Session.Company = "$(ConvertTo-OneLine -Text $found.Name) ($($found.Id))"
            $entityBase += $Api -eq 'ODataV4' ? "Company(Id=$($found.Id))/" : "companies($($found.Id))/"
        }
        # As in F&O, $top limits all pages together.
        $options.Add("`$top=$($Top + 1)")
        if ($PageSize -gt 0) { $request.Prefer = "odata.maxpagesize=$answerSize" }
    } else {
        if ($Company -or $AllCompanies) { & $fail 'Dataverse has no F&O companies. Leave out -Company and -AllCompanies.' }
        # Not $top: with a page size, Dataverse also says whether there are more rows. The labels are the names of
        # choices and linked rows. Without them, the answer has only numbers and IDs.
        $request.Prefer = "odata.maxpagesize=$answerSize," +
        'odata.include-annotations="OData.Community.Display.V1.FormattedValue"'
    }
    $entityUri = [uri]"$entityBase$Entity"
    if ($NextLink) {
        # The token goes with the request, so the link must stay on this service and this entity.
        $link = Assert-NextLink -Link $NextLink -Expected $entityUri -What $Entity
        # The table was checked before the first page.
        return Invoke-ReadRequest -Uri $link @request
    }
    if ($Select.Count -gt 0) { $options.Add('$select=' + ($Select -join ',')) }
    if ($conditions.Count -gt 0) { $options.Add('$filter=' + [uri]::EscapeDataString($conditions -join ' and ')) }
    if ($OrderBy.Count -gt 0) { $options.Add('$orderby=' + [uri]::EscapeDataString($OrderBy -join ',')) }
    if ($Count) { $options.Add('$count=true') }
    $query = $options.Count -gt 0 ? "?$($options -join '&')" : ''
    if ($stored.System -eq 'Dataverse') {
        $tableUri = [uri]"$($stored.BaseUrl)EntityDefinitions?`$select=EntitySetName&`$filter=EntitySetName%20eq%20'$Entity'"
        $tables = Invoke-ReadRequest -Uri $tableUri -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError
        $names = @(@($tables['value']) | ForEach-Object { [string](Get-PropertyValue $_ 'EntitySetName' '') })
        if ($names -cnotcontains $Entity) {
            throw (New-D365Error -Status 'not-found' -Message (
                    "'$Entity' isn't a Dataverse table name, or this account can't see it. Use the plural name in the " +
                    'right case, such as accounts. No rows were read.'))
        }
    }
    return Invoke-ReadRequest -Uri ([uri]"$entityBase$Entity$query") @request
}

function Invoke-D365MetadataRead {
    <#
    .SYNOPSIS
        Reads the definition of one Dataverse table: the table itself, its columns or its alternate keys. GET only.
    .DESCRIPTION
        Only three addresses: EntityDefinitions(LogicalName='<table>'), optionally with /Attributes or /Keys, and
        always with $select. The table and property names are checked, so a caller can't reach another address.
        Table definitions have no rows of data. Returns the answer as a hashtable.
    .EXAMPLE
        Invoke-D365MetadataRead -Session $session -Table account -Part Attributes -Select LogicalName, RequiredLevel
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Table,
        [ValidateSet('Table', 'Attributes', 'Keys', 'ManyToOneRelationships', 'OneToManyRelationships', 'ManyToManyRelationships')][string]$Part = 'Table',
        [Parameter(Mandatory)][string[]]$Select
    )
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed.') }
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    if ($stored.System -ne 'Dataverse') { & $fail 'Table definitions can be read only in Dataverse.' }
    if ($Table -cnotmatch '\A[a-z][a-z0-9_]{0,63}\z') { & $fail "'$Table' isn't a logical table name, such as account." }
    foreach ($name in $Select) {
        if ($name -cnotmatch '\A[A-Z][A-Za-z0-9]{0,63}\z') { & $fail "'$name' isn't a property name of a table definition." }
    }
    $path = "EntityDefinitions(LogicalName='$Table')"
    if ($Part -ne 'Table') { $path += "/$Part" }
    $uri = [uri]"$($stored.BaseUrl)${path}?`$select=$($Select -join ',')"
    return Invoke-ReadRequest -Uri $uri -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError
}


# Reads about the whole tenant, with the account in access.environmentAdmin. Fixed addresses, GET only.
$script:TenantReads = @{
    DirectoryRoles = @{
        Resource = 'https://graph.microsoft.com'
        Uri      = 'https://graph.microsoft.com/v1.0/me/transitiveMemberOf/microsoft.graph.directoryRole?$select=roleTemplateId,displayName'
        What     = 'the roles of the account'
    }
    Environments   = @{
        Resource = 'https://service.powerapps.com/'
        Uri      = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01'
        What     = 'the list of environments'
    }
    # https://learn.microsoft.com/dynamics365/business-central/dev-itpro/webservices/api-get-environments
    BusinessCentral = @{
        Resource = $script:BcRoot
        Uri      = "$($script:BcRoot)/environments/v1.1"
        What     = 'the list of Business Central environments'
        Purpose  = 'data'   # not only for administrators
    }
    # https://learn.microsoft.com/graph/api/subscribedsku-list
    Licenses       = @{
        Resource = 'https://graph.microsoft.com'
        Uri      = 'https://graph.microsoft.com/v1.0/subscribedSkus'
        What     = 'the licenses of the tenant'
    }
    # https://learn.microsoft.com/graph/api/directory-list-subscriptions
    Subscriptions  = @{
        Resource = 'https://graph.microsoft.com'
        Uri      = 'https://graph.microsoft.com/v1.0/directory/subscriptions'
        What     = 'the subscriptions of the tenant'
    }
    # The same list as Environments, with the storage of each one: https://learn.microsoft.com/power-platform/admin/list-environments
    EnvironmentStorage = @{
        Resource = 'https://service.powerapps.com/'
        Uri      = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01&$expand=properties.capacity'
        What     = 'the storage of the environments'
    }
    BusinessCentralStorage = @{
        Resource = $script:BcRoot
        Uri      = "$($script:BcRoot)/admin/v2.29/environments/usedstorage"
        What     = 'the storage of the Business Central environments'
    }
}

function Invoke-D365TenantRead {
    <#
    .SYNOPSIS
        Reads the signed-in account's directory roles (Microsoft Graph), the tenant's Power Platform environments
        (the admin list) or its Business Central environments. GET only, to fixed addresses. The token stays inside the module.
        The Person* reads are about one person: see "Access of one person" below.
    .DESCRIPTION
        Uses only the account in access.environmentAdmin (Business Central: access.data), never another one. Follows links to more pages only on the
        same host and path. If a later page can't be read, the items already read are returned with Complete $false
        and a note. A failed first page is an error with its status.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][ValidateSet('DirectoryRoles', 'Environments', 'BusinessCentral', 'Licenses', 'Subscriptions',
            'EnvironmentStorage', 'BusinessCentralStorage', 'PersonByAddress', 'PersonById', 'PersonByName', 'PersonLicenses', 'PersonMemberships',
            'PersonDirectMemberships', 'PersonSignIns')][string]$Read,
        [string]$Value,      # only for the Person* reads: the ID, address or name of the person. The list checks it
        [string]$TenantId    # of the environment. Without it: the customer's tenant
    )
    $definition = $script:TenantReads[$Read]
    $expected = [uri]($definition.Uri -is [scriptblock] ? (& $definition.Uri $Value) : $definition.Uri)
    $maxPages = $definition.Contains('Pages') ? $definition.Pages : 100
    $signIn = Resolve-D365SignIn -Config $Config -Purpose ($definition.Contains('Purpose') ? $definition.Purpose : 'environmentAdmin') `
        -Entry ([pscustomobject]@{ TenantId = $TenantId })
    $token = Get-D365AccessToken -SignIn $signIn -Resource $definition.Resource
    $items = [System.Collections.Generic.List[object]]::new()
    $note = ''
    $uri = $expected
    for ($page = 1; $page -le $maxPages; $page++) {
        try {
            $answer = Invoke-ReadRequest -Uri $uri -Method GET -Token $token -MaxAttempts 2 -ShowServiceError
        } catch {
            if ($page -eq 1) { throw }
            $note = "Page $page of $($definition.What) was not read: $($_.Exception.Message)"
            break
        }
        # An empty list is a real answer; a missing list isn't.
        $hasList = $answer -is [System.Collections.IDictionary] -and $answer.Contains('value')
        $list = $hasList ? $answer['value'] : $null
        if (-not $hasList -or ($null -ne $list -and ($list -is [string] -or $list -is [System.Collections.IDictionary] -or
                    $list -isnot [System.Collections.IEnumerable]))) {
            throw (New-D365Error -Status 'failed' -Message "The service returned an unexpected answer for $($definition.What). Nothing is shown.")
        }
        foreach ($item in $list) { $items.Add($item) }
        $nextKey = @($answer.Keys | Where-Object { $_ -match '\A(@odata\.)?nextlink\z' }) | Select-Object -First 1
        $next = $nextKey ? [string]$answer[$nextKey] : ''
        if (-not $next) { break }
        try { $uri = Assert-NextLink -Link $next -Expected $expected -What $definition.What }
        catch { $note = $_.Exception.Message; break }
        if ($page -eq $maxPages) {
            $note = $maxPages -eq 1 ? "There is more of $($definition.What). Only the first page was read." :
            "More than $maxPages pages of $($definition.What). The rest was not read."
        }
    }
    return [pscustomobject]@{
        Items = $items.ToArray(); Complete = -not $note; Note = $note
        ReadAs = "$($signIn.Alias) ($($signIn.Account))"
    }
}

function Invoke-BcAdminRead {
    <#
    .SYNOPSIS
        Reads the errors, installed apps or operations of one Business Central environment from the admin center API.
        GET only, to fixed addresses. The token stays inside the module.
    .DESCRIPTION
        Uses only the account in access.environmentAdmin, never another one, in the tenant of the environment.
        Start and End are used only for Telemetry. The caller checks the content of the answer.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][ValidateSet('Telemetry', 'Apps', 'Operations', 'Environment', 'SecurityGroup')][string]$Read,
        [DateTimeOffset]$Start,
        [DateTimeOffset]$End
    )
    $entry = Get-EnvironmentEntry -Config $Config -Environment $Environment -Property BcEnvironment
    # The account of the entry reads data. This needs an administrator, so only the entry's tenant is used.
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'environmentAdmin' -Entry ([pscustomobject]@{ Name = $entry.Name; TenantId = $entry.TenantId })
    # https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/administration-center-api
    $uri = "$($script:BcRoot)/admin/v2.29/applications/BusinessCentral/environments/$($entry.BcEnvironment)"
    # Environment: the answer has the key of its telemetry, so only a function of this module may read it.
    if ($Read -ne 'Environment') { $uri += $Read -eq 'SecurityGroup' ? '/settings/securitygroupaccess' : "/$($Read.ToLowerInvariant())" }
    if ($Read -eq 'Telemetry') {
        $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        $uri += '?startDateUtc={0}&endDateUtc={1}&logCategory=All' -f $Start.UtcDateTime.ToString($format, [cultureinfo]::InvariantCulture),
        $End.UtcDateTime.ToString($format, [cultureinfo]::InvariantCulture)
    }
    $token = Get-D365AccessToken -SignIn $signIn -Resource $script:BcRoot
    try {
        $answer = Invoke-ReadRequest -Uri ([uri]$uri) -Method GET -Token $token -MaxAttempts 2 -ShowServiceError
    } catch {
        # An environment that a partner can't administer isn't visible here, so it can look as if it didn't exist (404).
        $status = Get-D365ErrorStatus -ErrorRecord $_
        if ($status -notin 'access-denied', 'not-found') { throw }
        # HTTP 204 means that no group is set for the environment. A real 404 is an error.
        # https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/administration-center-api_environment_settings#get-security-group
        # The whole message is compared: a 403 or 404 carries text of the service, which could name HTTP 204 too.
        $nothing = "$(([uri]$uri).Host)$(([uri]$uri).AbsolutePath): the service has nothing there (HTTP 204). No data was read."
        if ($Read -ne 'SecurityGroup' -or $_.Exception.Message -cne $nothing) {
            throw (New-D365Error -Status $status -Message (
                    "$($_.Exception.Message) The Business Central admin center needs the role Dynamics 365 Business Central " +
                    'Administrator, Dynamics 365 Administrator or Global Administrator, in the customer''s tenant or through GDAP.'))
        }
        $answer = @{ id = '' }
    }
    return [pscustomobject]@{ Answer = $answer; ReadAs = "$($signIn.Alias) ($($signIn.Account))"; Environment = $entry.Name; Type = $entry.Type }
}

function Invoke-D365TelemetryRead {
    <#
    .SYNOPSIS
        Sends one KQL query to the Application Insights resource of one environment. The query language can only read.
    .DESCRIPTION
        Uses only the account in access.telemetry, in telemetryTenantId of the environment or else in its own tenant: the
        resource can be in the tenant of a partner. Start and End are sent apart from the query, and the service applies
        them, whatever the query says. QueryBuilder gets the tenant and the name of the Business Central environment.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][scriptblock]$QueryBuilder,
        [Parameter(Mandatory)][DateTimeOffset]$Start,
        [Parameter(Mandatory)][DateTimeOffset]$End
    )
    $null = Get-EnvironmentEntry -Config $Config -Environment $Environment -Property BcEnvironment
    $entry = Get-EnvironmentEntry -Config $Config -Environment $Environment -Property TelemetryResource
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'telemetry' -Entry ([pscustomobject]@{ Name = $entry.Name; TenantId = $entry.TelemetryTenantId ? $entry.TelemetryTenantId : $entry.TenantId })
    $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    $period = "$($Start.UtcDateTime.ToString($format, [cultureinfo]::InvariantCulture))/$($End.UtcDateTime.ToString($format, [cultureinfo]::InvariantCulture))"
    $query = & $QueryBuilder ($entry.TenantId ? $entry.TenantId : $Config.CustomerTenant.TenantId) $entry.BcEnvironment
    $uri = [uri]"https://api.applicationinsights.io/v1$([uri]::EscapeUriString($entry.TelemetryResource))/query"
    $token = Get-D365AccessToken -SignIn $signIn -Resource 'https://api.applicationinsights.io'
    try {
        $answer = Invoke-ReadRequest -Uri $uri -Method POST -Token $token -Body (@{ query = $query; timespan = $period } | ConvertTo-Json -Compress) -MaxAttempts 2 -ShowServiceError
    } catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        if ($status -notin 'access-denied', 'not-found') { throw }
        throw (New-D365Error -Status $status -Message "$($_.Exception.Message) The account needs a role that can read this resource, such as Monitoring Reader.")
    }
    return [pscustomobject]@{
        Answer = $answer; ReadAs = "$($signIn.Alias) ($($signIn.Account))"; Environment = $entry.Name; Type = $entry.Type
        Resource = $entry.TelemetryResource.Split('/')[-1]
    }
}

function Search-D365TelemetryResource {
    <#
    .SYNOPSIS
        Finds the Application Insights resource with the key that a Business Central environment uses. The key never leaves
        this function.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $entry = Get-EnvironmentEntry -Config $Config -Environment $Environment -Property BcEnvironment
    # Before the first request, so that a missing account doesn't cost a read.
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'telemetry' -Entry ([pscustomobject]@{ Name = $entry.Name; TenantId = $entry.TelemetryTenantId ? $entry.TelemetryTenantId : $entry.TenantId })
    $admin = Invoke-BcAdminRead -Config $Config -Environment $Environment -Read Environment
    $result = [ordered]@{ Environment = $entry.Name; Type = $entry.Type; ReadAs = $admin.ReadAs; Status = 'ok'; Note = ''; Resources = @() }
    if ($admin.Answer -isnot [System.Collections.IDictionary] -or -not $admin.Answer.Contains('appInsightsKey')) {
        throw (New-D365Error -Status 'failed' -Message 'The admin center did not say whether this environment has telemetry.')
    }
    $value = [string]$admin.Answer['appInsightsKey']
    if (-not $value) {
        $result.Status = 'no-telemetry'
        $result.Note = 'This environment sends no telemetry to Application Insights. An administrator can turn it on in the admin center, which restarts the environment.'
        return [pscustomobject]$result
    }
    $key = [regex]::Match($value, '(?i)\A(?:.*InstrumentationKey=)?([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})').Groups[1].Value
    if (-not $key) { throw (New-D365Error -Status 'failed' -Message 'The admin center returned a telemetry setting that can not be read.') }
    $token = Get-D365AccessToken -SignIn $signIn -Resource 'https://management.azure.com/'
    $body = @{ query = "resources | where type =~ 'microsoft.insights/components' and tostring(properties.InstrumentationKey) =~ '$key' | project id, name, resourceGroup" } | ConvertTo-Json -Compress
    $answer = Invoke-ReadRequest -Uri ([uri]'https://management.azure.com/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01') -Method POST -Token $token -Body $body -MaxAttempts 2
    $found = $answer -is [System.Collections.IDictionary] ? $answer['data'] : $null
    if ($found -isnot [array]) { throw (New-D365Error -Status 'failed' -Message 'Azure returned an unexpected answer to the search. Nothing is shown.') }
    $result.ReadAs += ", $($signIn.Alias) ($($signIn.Account))"
    $result.Resources = $found
    if ($found.Count -eq 0) {
        $result.Status = 'not-found'
        $result.Note = "The environment sends telemetry, but $($signIn.Account) can't see the resource in Azure. It can be in another tenant, such as the partner's."
    }
    return [pscustomobject]$result
}
#endregion

#region Onboarding without sign-in

function Send-AnonymousRequest {
    # A GET request without any sign-in or cookies, and without following redirects. Tests mock it.
    # Returns $null if there is no answer: a connection error or a timeout.
    [CmdletBinding()]
    param([Parameter(Mandatory)][uri]$Uri)
    try {
        return Invoke-WebRequest -Uri $Uri -Method GET -TimeoutSec 30 -MaximumRedirection 0 -SkipHttpErrorCheck `
            -ErrorAction SilentlyContinue
    } catch {
        # A connection error or timeout stops the command, even with SilentlyContinue.
        Write-Verbose "No answer from $($Uri.Host): $($_.Exception.Message)"
        return $null
    }
}

function Get-D365ResourceTenant {
    <#
    .SYNOPSIS
        Finds the tenant of an Azure DevOps, Dataverse, F&O or Business Central link. Doesn't sign in.
    .DESCRIPTION
        Asks the resource itself. The domain of a user's email is not enough: for a guest, it is the home
        tenant and not the tenant of the resource. Only known Microsoft hosts are contacted.
        Business Central has one address for all customers, and doesn't say which tenant a link belongs to. So the link
        itself must have the tenant: https://businesscentral.dynamics.com/<tenant ID or domain>/<environment>.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Url)

    $uri = $null
    if (-not [uri]::TryCreate($Url.Trim(), [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https' -or
        $uri.UserInfo -or -not $uri.IsDefaultPort) {
        throw (New-D365Error -Status 'config-error' -Message 'Use a full https link, copied from the browser.')
    }
    $result = [ordered]@{ Kind = ''; BaseUrl = ''; Organization = ''; Project = ''; TenantId = ''; BcEnvironment = ''; BcCompany = '' }
    $segments = @($uri.AbsolutePath.Trim('/').Split('/') | Where-Object { $_ } | ForEach-Object { [uri]::UnescapeDataString($_) })
    $hostName = $uri.Host.ToLowerInvariant()

    if ($hostName -eq 'dev.azure.com' -or $hostName -match '^[a-z0-9][a-z0-9-]*\.visualstudio\.com$') {
        $result.Kind = 'AzureDevOps'
        if ($hostName -eq 'dev.azure.com') {
            $result.Organization = [string]($segments | Select-Object -First 1)
            $rest = @($segments | Select-Object -Skip 1)
        } else {
            $result.Organization = $hostName.Split('.')[0]
            $rest = @($segments | Where-Object { $_ -ne 'DefaultCollection' })
        }
        if ($result.Organization -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,49}$') {
            throw (New-D365Error -Status 'config-error' -Message 'The link has no Azure DevOps organization.')
        }
        # https://dev.azure.com/<org>/_git/<name> is the short link of a project with a repository of the same name.
        $first = [string]($rest | Select-Object -First 1)
        if ($first -eq '_git') { $result.Project = [string]($rest | Select-Object -Skip 1 -First 1) }
        elseif ($first -and -not $first.StartsWith('_')) { $result.Project = $first }
        $result.BaseUrl = "https://dev.azure.com/$($result.Organization)"
        $requestUrl = "$($result.BaseUrl)/_apis/projects?api-version=7.1"
        $header = 'X-VSS-ResourceTenant'
    } elseif ($hostName -match '^[a-z0-9-]+\.crm\d*\.dynamics\.com$') {
        $result.Kind = 'Dataverse'
        $result.BaseUrl = "https://$hostName"
        $requestUrl = "$($result.BaseUrl)/api/data/v9.2/WhoAmI"
        $header = 'WWW-Authenticate'
    } elseif ($hostName -match '^[a-z0-9-]+(\.[a-z0-9-]+)*\.operations(\.[a-z]+)?\.dynamics\.com$') {
        $result.Kind = 'FinanceOperations'
        $result.BaseUrl = "https://$hostName"
        # Not /data: its answer can name a domain instead of the tenant ID.
        $requestUrl = "$($result.BaseUrl)/"
        $header = 'Location'
    } elseif ($hostName -eq 'businesscentral.dynamics.com') {
        $result.Kind = 'BusinessCentral'
        $result.BaseUrl = "https://$hostName"
        $company = [regex]::Match($uri.Query, '(?i)[?&]company=([^&]*)')
        if ($company.Success) { $result.BcCompany = ConvertTo-OneLine -Text ([uri]::UnescapeDataString($company.Groups[1].Value.Replace('+', ' '))) }
        $tenant = $segments.Count -gt 0 ? [string]$segments[0] : ''
        $hasTenant = $segments.Count -ge 2 -and ($tenant.Contains('.') -or (Test-TenantId -Value $tenant))
        $name = [string]($hasTenant ? $segments[1] : $tenant)
        if ($name -eq 'admin') { throw (New-D365Error -Status 'config-error' -Message 'This is a link to the admin center. Use a link to one environment.') }
        if ($name -match $script:BcEnvironmentPattern) { $result.BcEnvironment = $name }
        if (-not $hasTenant -or -not $result.BcEnvironment) {
            $isTenantOnly = $tenant.Contains('.') -or (Test-TenantId -Value $tenant)
            $problem = if ($isTenantOnly) { "names the customer, but not the environment. Ask for the environment name, such as Production" }
            elseif ($result.BcEnvironment) { "names the environment $($result.BcEnvironment), but not the customer. Ask for the customer's domain" }
            else { "doesn't name the customer or the environment. Ask for the customer's domain and the environment name" }
            throw (New-D365Error -Status 'config-error' -Message (
                    "This Business Central link $problem, and use https://businesscentral.dynamics.com/<domain>/<environment>."))
        }
        $result.TenantId = (Test-TenantId -Value $tenant) ? $tenant.ToLowerInvariant() : [string](Get-D365DomainTenant -Domain $tenant)
        if (-not $result.TenantId) {
            throw (New-D365Error -Status 'failed' -Message "No Microsoft Entra tenant was found for $tenant. Check the link.")
        }
        return [pscustomobject]$result
    } else {
        throw (New-D365Error -Status 'config-error' -Message (
                'This link is not supported. Use an Azure DevOps, Dataverse (crm), F&O (operations) or Business Central link.'))
    }
    $response = Send-AnonymousRequest -Uri $requestUrl
    if ($null -eq $response) {
        throw (New-D365Error -Status 'failed' -Message (
                "$($result.BaseUrl) did not answer. Check the link and the network connection."))
    }
    # A header can have several values. Only WWW-Authenticate is read as a whole.
    $values = @($response.Headers[$header])
    $source = [string]($header -eq 'WWW-Authenticate' ? ($values -join ' ') : $values[0])

    $guidPattern = '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
    $pattern = if ($result.Kind -eq 'AzureDevOps') { "^($guidPattern)$" } else {
        "https://login\.(?:microsoftonline\.com|windows\.net)/($guidPattern)/"
    }
    $found = [regex]::Match($source, $pattern)
    if (-not $found.Success) {
        throw (New-D365Error -Status 'failed' -Message "$($result.BaseUrl) did not name its tenant. Check the link.")
    }
    if (-not (Test-TenantId -Value $found.Groups[1].Value)) {
        throw (New-D365Error -Status 'failed' -Message (
                "$($result.BaseUrl) is not connected to a Microsoft Entra tenant. This is not supported."))
    }
    $result.TenantId = $found.Groups[1].Value.ToLowerInvariant()
    return [pscustomobject]$result
}

function Get-D365DomainTenant {
    <#
    .SYNOPSIS
        Finds the tenant of an email domain in Microsoft's public sign-in settings. Doesn't sign in.
    .DESCRIPTION
        Sends only the domain, never the full email address. $null if the domain has no Microsoft Entra tenant.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Domain)
    if ($Domain -notmatch '^(?=.{1,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$') {
        throw (New-D365Error -Status 'config-error' -Message 'The email domain is not valid.')
    }
    $response = Send-AnonymousRequest -Uri "https://login.microsoftonline.com/$Domain/v2.0/.well-known/openid-configuration"
    if ($null -eq $response) { throw (New-D365Error -Status 'failed' -Message 'Microsoft sign-in did not answer.') }
    if ([int]$response.StatusCode -ne 200) { return $null }
    $issuer = [string](Get-PropertyValue ($response.Content | ConvertFrom-Json) 'issuer' '')
    $found = [regex]::Match($issuer, '^https://login\.microsoftonline\.com/([0-9a-fA-F-]{36})/')
    if ($found.Success -and (Test-TenantId -Value $found.Groups[1].Value)) { return $found.Groups[1].Value.ToLowerInvariant() }
    return $null
}

#endregion

#region Saved links (Windows Credential Manager or the macOS keychain)

function Initialize-CredentialStore {
    # Returns the .NET type that saves links on this computer: Windows Credential Manager or the macOS keychain.
    # PowerShell has no command for either, so the types call the system functions directly. cmdkey.exe and the
    # macOS "security" command aren't used, because they take the secret as a command-line argument.
    [CmdletBinding()]
    [OutputType([type])]
    param()
    $platform = Get-D365Platform
    if ($platform -eq 'Windows') {
        if (-not ('D365Skills.CredentialStore' -as [type])) { Add-Type -TypeDefinition $script:WindowsCredentialStoreCode }
        return [type]'D365Skills.CredentialStore'
    }
    if ($platform -eq 'macOS') {
        if (-not ('D365Skills.MacKeychain' -as [type])) { Add-Type -TypeDefinition $script:MacKeychainCode }
        return [type]'D365Skills.MacKeychain'
    }
    throw (New-D365Error -Status 'failed' -Message (
            "A link can be saved only on Windows and macOS, not on $platform. Nothing was saved or sent."))
}

$script:WindowsCredentialStoreCode = @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

namespace D365Skills
{
    public static class CredentialStore
    {
        private const uint Generic = 1;
        private const uint ThisComputer = 2;   // not copied to the user's other computers
        private const int NotFound = 1168;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct NativeCredential
        {
            public uint Flags;
            public uint Type;
            public string TargetName;
            public string Comment;
            public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
            public uint BlobSize;
            public IntPtr Blob;
            public uint Persist;
            public uint AttributeCount;
            public IntPtr Attributes;
            public string TargetAlias;
            public string UserName;
        }

        [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CredWrite(ref NativeCredential credential, uint flags);

        [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CredRead(string target, uint type, uint flags, out IntPtr credential);

        [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CredDelete(string target, uint type, uint flags);

        [DllImport("advapi32.dll")]
        private static extern void CredFree(IntPtr buffer);

        public static void Write(string target, string secret)
        {
            byte[] bytes = Encoding.Unicode.GetBytes(secret);
            IntPtr blob = Marshal.AllocHGlobal(bytes.Length);
            try
            {
                Marshal.Copy(bytes, 0, blob, bytes.Length);
                var credential = new NativeCredential
                {
                    Type = Generic, TargetName = target, UserName = "d365-skills",
                    BlobSize = (uint)bytes.Length, Blob = blob, Persist = ThisComputer
                };
                if (!CredWrite(ref credential, 0)) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
            }
            finally
            {
                for (int i = 0; i < bytes.Length; i++) { Marshal.WriteByte(blob, i, 0); }
                Marshal.FreeHGlobal(blob);
                Array.Clear(bytes, 0, bytes.Length);
            }
        }

        // null if nothing is saved. Any other problem is an error.
        public static string Read(string target)
        {
            IntPtr buffer;
            if (!CredRead(target, Generic, 0, out buffer))
            {
                int error = Marshal.GetLastWin32Error();
                if (error == NotFound) { return null; }
                throw new Win32Exception(error);
            }
            try
            {
                var credential = Marshal.PtrToStructure<NativeCredential>(buffer);
                return Marshal.PtrToStringUni(credential.Blob, (int)credential.BlobSize / 2);
            }
            finally { CredFree(buffer); }
        }

        // false if nothing is saved.
        public static bool Delete(string target)
        {
            if (CredDelete(target, Generic, 0)) { return true; }
            int error = Marshal.GetLastWin32Error();
            if (error == NotFound) { return false; }
            throw new Win32Exception(error);
        }
    }
}
'@

# The macOS keychain: a generic password in the user's default (login) keychain. The service name is the target,
# and the account name is always "d365-skills". The declarations follow Apple's documentation of the SecKeychain
# functions (available since macOS 10.2, deprecated since 10.10 in favour of SecItem, still in the system).
# Only pwsh, which creates the item, can read it without a question from macOS.
$script:MacKeychainCode = @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace D365Skills
{
    public static class MacKeychain
    {
        private const string SecurityLibrary = "/System/Library/Frameworks/Security.framework/Security";
        private const string CoreFoundationLibrary = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
        private const string Account = "d365-skills";
        private const int Success = 0;
        private const int NotFound = -25300;   // errSecItemNotFound

        [DllImport(SecurityLibrary)]
        private static extern int SecKeychainAddGenericPassword(IntPtr keychain, uint serviceNameLength, byte[] serviceName,
            uint accountNameLength, byte[] accountName, uint passwordLength, byte[] passwordData, IntPtr itemRef);

        // Finds the item and reads its data.
        [DllImport(SecurityLibrary, EntryPoint = "SecKeychainFindGenericPassword")]
        private static extern int FindWithData(IntPtr keychainOrArray, uint serviceNameLength, byte[] serviceName,
            uint accountNameLength, byte[] accountName, out uint passwordLength, out IntPtr passwordData, out IntPtr itemRef);

        // Finds the item without reading its data.
        [DllImport(SecurityLibrary, EntryPoint = "SecKeychainFindGenericPassword")]
        private static extern int FindItem(IntPtr keychainOrArray, uint serviceNameLength, byte[] serviceName,
            uint accountNameLength, byte[] accountName, IntPtr passwordLength, IntPtr passwordData, out IntPtr itemRef);

        [DllImport(SecurityLibrary)]
        private static extern int SecKeychainItemModifyAttributesAndData(IntPtr itemRef, IntPtr attrList, uint length, byte[] data);

        [DllImport(SecurityLibrary)]
        private static extern int SecKeychainItemDelete(IntPtr itemRef);

        [DllImport(SecurityLibrary)]
        private static extern int SecKeychainItemFreeContent(IntPtr attrList, IntPtr data);

        [DllImport(CoreFoundationLibrary)]
        private static extern void CFRelease(IntPtr cf);

        private static void Check(int status)
        {
            if (status != Success) { throw new InvalidOperationException("The macOS keychain returned error " + status + "."); }
        }

        // IntPtr.Zero if nothing is saved. The caller releases the item.
        private static IntPtr Find(byte[] service, byte[] account)
        {
            IntPtr item;
            int status = FindItem(IntPtr.Zero, (uint)service.Length, service, (uint)account.Length, account,
                IntPtr.Zero, IntPtr.Zero, out item);
            if (status == NotFound) { return IntPtr.Zero; }
            Check(status);
            return item;
        }

        public static void Write(string target, string secret)
        {
            byte[] service = Encoding.UTF8.GetBytes(target);
            byte[] account = Encoding.UTF8.GetBytes(Account);
            byte[] data = Encoding.UTF8.GetBytes(secret);
            try
            {
                IntPtr item = Find(service, account);
                if (item == IntPtr.Zero)
                {
                    Check(SecKeychainAddGenericPassword(IntPtr.Zero, (uint)service.Length, service,
                        (uint)account.Length, account, (uint)data.Length, data, IntPtr.Zero));
                    return;
                }
                try { Check(SecKeychainItemModifyAttributesAndData(item, IntPtr.Zero, (uint)data.Length, data)); }
                finally { CFRelease(item); }
            }
            finally { Array.Clear(data, 0, data.Length); }
        }

        // null if nothing is saved. Any other problem is an error.
        public static string Read(string target)
        {
            byte[] service = Encoding.UTF8.GetBytes(target);
            byte[] account = Encoding.UTF8.GetBytes(Account);
            uint length;
            IntPtr data;
            IntPtr item;
            int status = FindWithData(IntPtr.Zero, (uint)service.Length, service, (uint)account.Length, account,
                out length, out data, out item);
            if (status == NotFound) { return null; }
            Check(status);
            byte[] bytes = new byte[length];
            try
            {
                if (length > 0) { Marshal.Copy(data, bytes, 0, (int)length); }
                return Encoding.UTF8.GetString(bytes);
            }
            finally
            {
                Array.Clear(bytes, 0, bytes.Length);
                if (data != IntPtr.Zero) { SecKeychainItemFreeContent(IntPtr.Zero, data); }
                if (item != IntPtr.Zero) { CFRelease(item); }
            }
        }

        // false if nothing is saved.
        public static bool Delete(string target)
        {
            IntPtr item = Find(Encoding.UTF8.GetBytes(target), Encoding.UTF8.GetBytes(Account));
            if (item == IntPtr.Zero) { return false; }
            try { Check(SecKeychainItemDelete(item)); }
            finally { CFRelease(item); }
            return true;
        }
    }
}
'@

function Invoke-CredentialStore {
    # Calls one method of the store. A system error becomes a 'failed' status. Its message never contains the link.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        [Parameter(Mandatory)][object[]]$ArgumentList,
        [Parameter(Mandatory)][string]$Doing
    )
    $store = Initialize-CredentialStore
    try {
        return & $Action $store @ArgumentList
    } catch {
        $name = $store.Name -eq 'MacKeychain' ? 'the macOS keychain' : 'Windows Credential Manager'
        throw (New-D365Error -Status 'failed' -Message (
                "Could not $Doing in ${name}: $(ConvertTo-OneLine $_.Exception.Message). Nothing was sent."))
    }
}

# These three functions are the only ones that use the store. Tests mock them.
function Read-StoredLink {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Target)
    return Invoke-CredentialStore -Doing 'read the saved link' -ArgumentList $Target -Action {
        param($store, $name) $store::Read($name)
    }
}

function Write-StoredLink {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Link)
    Invoke-CredentialStore -Doing 'save the link' -ArgumentList $Target, $Link -Action {
        param($store, $name, $secret) $store::Write($name, $secret)
    }
}

function Remove-StoredLink {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Target)
    if ($PSCmdlet.ShouldProcess($Target, 'Delete the saved link')) {
        return Invoke-CredentialStore -Doing 'delete the saved link' -ArgumentList $Target -Action {
            param($store, $name) $store::Delete($name)
        }
    }
    return $false
}

function Get-StoredLinkTarget {
    # The entry name in the store. It includes a hash of the project folder, so that two projects with
    # the same name never share a link. After the folder is moved, the link must be saved again.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Purpose)
    if ($Purpose -cnotmatch '\A[a-z][a-z0-9-]{1,40}\z') {
        throw (New-D365Error -Status 'config-error' -Message (
                "'$Purpose' is not a valid purpose for a saved link. Nothing was saved or sent."))
    }
    $folder = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Config.Folder)).ToUpperInvariant()
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($folder)))
    $name = ($Config.Name -replace '[^A-Za-z0-9]+', '-').Trim('-')
    if ($name.Length -gt 40) { $name = $name.Substring(0, 40) }
    return "d365-skills/$Purpose/$name-$($hash.Substring(0, 16))"
}

function Read-D365StoredLink {
    <#
    .SYNOPSIS
        Returns the link saved for this project and purpose, or nothing. Sends nothing.
    .DESCRIPTION
        For a module that sends the link only to the host that it belongs to. Callers must never show, log or save
        what this returns.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Purpose)
    return Read-StoredLink -Target (Get-StoredLinkTarget -Config $Config -Purpose $Purpose)
}

function Save-D365StoredLink {
    <#
    .SYNOPSIS
        Saves a link for this project and purpose in Windows Credential Manager or the macOS keychain, and reads it
        back. Returns 'saved' or 'replaced', never the link. Sends nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$Purpose,
        [Parameter(Mandatory)][string]$Link
    )
    $target = Get-StoredLinkTarget -Config $Config -Purpose $Purpose
    $isReplaced = [bool](Read-StoredLink -Target $target)
    Write-StoredLink -Target $target -Link $Link
    # Read it back. A store that saved something else, or can't read it, must not keep it.
    try { $isSame = (Read-StoredLink -Target $target) -ceq $Link } catch { $isSame = $false }
    if (-not $isSame) {
        try { $null = Remove-StoredLink -Target $target -Confirm:$false } catch {
            throw (New-D365Error -Status 'failed' -Message (
                    'The saved link could not be read back, and it could not be deleted either. Delete it in ' +
                    'Windows Credential Manager or in the macOS keychain. ' +
                    'Nothing was sent.'))
        }
        throw (New-D365Error -Status 'failed' -Message (
                'The saved link could not be read back, so it was deleted again. Nothing was sent.'))
    }
    return $isReplaced ? 'replaced' : 'saved'
}

function Remove-D365StoredLink {
    <#
    .SYNOPSIS
        Deletes the link saved for this project and purpose from this computer. Returns $true if one was deleted.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Purpose)
    $target = Get-StoredLinkTarget -Config $Config -Purpose $Purpose
    if (-not $PSCmdlet.ShouldProcess($target, 'Delete the saved link')) { return $false }
    return Remove-StoredLink -Target $target -Confirm:$false
}

#endregion

#region Access of one person

# Reads about one person, with the account in access.environmentAdmin, through Invoke-D365TenantRead. Fixed addresses and
# GET only. Each address checks its own value. The module can't send the header ConsistencyLevel, so there is no $search,
# and no other query that Microsoft lists as advanced: https://learn.microsoft.com/graph/aad-advanced-queries
$script:PersonFields = 'id,displayName,userPrincipalName,mail,accountEnabled,userType,externalUserState,usageLocation'

function ConvertTo-GraphText {
    # A value for a filter in Microsoft Graph. The quotes are doubled and the rest is encoded: a guest's name has a #.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text)
    if ($Text -notmatch '\A[^\p{Cc}\p{Cf}]{2,113}\z') {
        throw (New-D365Error -Status 'config-error' -Message 'The person must be a name, a sign-in name or an email address with 2 to 113 characters. Nothing was sent.')
    }
    return [uri]::EscapeDataString($Text.Replace("'", "''"))
}

function Assert-ObjectId {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Value)
    if (-not (Test-TenantId -Value $Value)) { throw (New-D365Error -Status 'config-error' -Message 'This is not the ID of a person or a role. Nothing was sent.') }
    return $Value.ToLowerInvariant()
}

# https://learn.microsoft.com/graph/api/user-list. A guest has the sign-in name alex_fabrikam.com#EXT#@contoso.onmicrosoft.com.
$script:TenantReads.PersonByAddress = @{
    Resource = 'https://graph.microsoft.com'; What = 'the people with this address'; Pages = 1
    Uri      = {
        param([string]$Value)
        $address = ConvertTo-GraphText -Text $Value
        $guest = ConvertTo-GraphText -Text ($Value.Replace('@', '_') + '#EXT#')
        "https://graph.microsoft.com/v1.0/users?`$select=$($script:PersonFields)&`$top=10&`$filter=" +
        "userPrincipalName%20eq%20'$address'%20or%20mail%20eq%20'$address'%20or%20startswith(userPrincipalName,'$guest')"
    }
}
$script:TenantReads.PersonByName = @{
    Resource = 'https://graph.microsoft.com'; What = 'the people with this name'; Pages = 1
    Uri      = {
        param([string]$Value)
        $name = ConvertTo-GraphText -Text $Value
        "https://graph.microsoft.com/v1.0/users?`$select=$($script:PersonFields)&`$top=10&`$filter=" +
        "startswith(displayName,'$name')%20or%20startswith(givenName,'$name')%20or%20startswith(surname,'$name')"
    }
}
# The account with one object ID, as a list: an account that doesn't exist is an empty list, not an error.
# https://learn.microsoft.com/graph/api/resources/user#properties says that id supports $filter with eq.
# NOT PROVEN: https://learn.microsoft.com/graph/aad-advanced-queries doesn't list id among the properties with a filter.
# If Microsoft Graph refuses the filter, the read fails, and the caller says "not checked".
$script:TenantReads.PersonById = @{
    Resource = 'https://graph.microsoft.com'; What = 'the account with this ID'; Pages = 1
    Uri      = { param([string]$Value) "https://graph.microsoft.com/v1.0/users?`$select=$($script:PersonFields)&`$top=2&`$filter=id%20eq%20'$(Assert-ObjectId $Value)'" }
}
# https://learn.microsoft.com/graph/api/user-list-licensedetails
$script:TenantReads.PersonLicenses = @{
    Resource = 'https://graph.microsoft.com'; What = 'the licenses of the person'
    Uri      = { param([string]$Value) "https://graph.microsoft.com/v1.0/users/$(Assert-ObjectId $Value)/licenseDetails?`$select=skuPartNumber,servicePlans" }
}
# https://learn.microsoft.com/graph/api/user-list-transitivememberof. Without query options, because all of them are
# advanced here. The answer has groups and directory roles. The callers use only the IDs, and the name of the group of the environment.
$script:TenantReads.PersonMemberships = @{
    Resource = 'https://graph.microsoft.com'; What = 'the groups of the person'
    Uri      = { param([string]$Value) "https://graph.microsoft.com/v1.0/users/$(Assert-ObjectId $Value)/transitiveMemberOf" }
}
$script:TenantReads.PersonDirectMemberships = @{
    Resource = 'https://graph.microsoft.com'; What = 'the direct groups of the person'
    Uri      = { param([string]$Value) "https://graph.microsoft.com/v1.0/users/$(Assert-ObjectId $Value)/memberOf" }
}
# https://learn.microsoft.com/graph/api/signin-list. Interactive sign-ins only, newest first.
$script:TenantReads.PersonSignIns = @{
    Resource = 'https://graph.microsoft.com'; What = 'the sign-ins of the person'; Pages = 1
    Uri      = {
        param([string]$Value)
        $since = [DateTimeOffset]::UtcNow.AddDays(-7).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
        "https://graph.microsoft.com/v1.0/auditLogs/signIns?`$top=100&`$filter=userId%20eq%20'$(Assert-ObjectId $Value)'%20and%20createdDateTime%20ge%20$since"
    }
}

# Users, teams and roles in one environment. The only thing that a caller can choose is the ID.
# Microsoft says to read many-to-many relationships through these navigation properties, not through their tables:
# https://learn.microsoft.com/power-apps/developer/data-platform/webapi/web-api-navigation-properties#many-to-many-relationships
# NEVER read systemusers(azureactivedirectoryobjectid=<ID>): this GET adds the person to the environment.
# https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#retrieve-a-user
$script:RoleFields = '$select=name,roleid,_parentrootroleid_value,_roletemplateid_value'
$script:UserReads = @{
    # Direct roles, and roles through all teams, also those of Microsoft Entra groups. The ID is the one in Microsoft Entra.
    AllRoles         = @{ System = 'Dataverse'; Path = "RetrieveAadUserRoles(DirectoryObjectId={0})?$($script:RoleFields)" }
    DirectRoles      = @{ System = 'Dataverse'; Path = "systemusers({0})/systemuserroles_association?$($script:RoleFields)" }
    Teams            = @{ System = 'Dataverse'; Path = 'systemusers({0})/teammembership_association?$select=name,teamid' }
    TeamRoles        = @{ System = 'Dataverse'; Path = "teams({0})/teamroles_association?$($script:RoleFields)" }
    AppRoles         = @{ System = 'Dataverse'; Path = "appmodules({0})/appmoduleroles_association?$($script:RoleFields)" }
    # {0} is the ID of the role in the root business unit. Each business unit has its own copy of a role.
    RoleUsers        = @{
        System = 'Dataverse'
        Path   = 'systemusers?$select=fullname,domainname&$top=51&$orderby=fullname&$filter=isdisabled%20eq%20false%20and%20applicationid%20eq%20null' +
        '%20and%20systemuserroles_association/any(r:r/_parentrootroleid_value%20eq%20{0})'
    }
    RoleTeams        = @{
        System = 'Dataverse'
        Path   = 'teams?$select=name&$top=51&$orderby=name&$filter=teamroles_association/any(r:r/_parentrootroleid_value%20eq%20{0})'
    }
    # https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/resources/dynamics_user
    BcPermissionSets = @{ System = 'BusinessCentral'; Path = 'users({0})/userPermissions' }
    BcSecurityGroups = @{ System = 'BusinessCentral'; Path = 'users({0})/securityGroupMembers' }
}

function Invoke-D365UserRead {
    <#
    .SYNOPSIS
        Reads the roles, teams or permission sets of one user, or the roles of one app. GET only, from a fixed list.
    .DESCRIPTION
        The session is from New-D365DataSession. Company is only for Business Central: its address needs one, but users
        and permission sets are the same in all companies. Returns the answer as a hashtable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][ValidateSet('AllRoles', 'DirectRoles', 'Teams', 'TeamRoles', 'AppRoles', 'RoleUsers', 'RoleTeams',
            'BcPermissionSets', 'BcSecurityGroups')][string]$Read,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Id,
        [string]$Company
    )
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed.') }
    $definition = $script:UserReads[$Read]
    if ($stored.System -ne $definition.System) {
        throw (New-D365Error -Status 'config-error' -Message "$Read can be read only in $($definition.System). Nothing was sent.")
    }
    $path = $definition.Path -f (Assert-ObjectId $Id)
    $base = $stored.BaseUrl
    if ($stored.System -eq 'BusinessCentral') {
        $base += "api/microsoft/automation/v2.0/companies($((Resolve-BcCompany -Stored $stored -Company $Company).Id))/"
    }
    return Invoke-ReadRequest -Uri ([uri]($base + $path)) -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError
}

function Invoke-AdoUserRead {
    <#
    .SYNOPSIS
        Finds users of the session's Azure DevOps organization by email, with their access level and projects. GET only.
    .DESCRIPTION
        The users are on vsaex.dev.azure.com. Without the web session: the cookies from dev.azure.com must not go to
        another host. The service searches for a part of the name or email, so the caller must check each result.
        https://learn.microsoft.com/rest/api/azure/devops/memberentitlementmanagement/user-entitlements/search-user-entitlements
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Address)
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    # Microsoft doesn't say how to write a quote in this filter, so an address with other characters isn't sent.
    if ($Address -notmatch '\A[A-Za-z0-9._+-]{1,64}@[A-Za-z0-9.-]{1,190}\z') {
        throw (New-D365Error -Status 'config-error' -Message 'Azure DevOps can be searched only for a simple email address. Nothing was sent.')
    }
    $uri = [uri]($stored.OrganizationApiUrl.Replace('https://dev.azure.com/', 'https://vsaex.dev.azure.com/') +
        "userentitlements?`$filter=name%20eq%20'$([uri]::EscapeDataString($Address))'&select=Projects&api-version=7.1")
    return Invoke-ReadRequest -Uri $uri -Method GET -Token $stored.Token
}

#endregion

#region Dataverse solutions and table design (read-only)
# Reads for the data-read skill, in one Dataverse environment. GET only. Every address is built here from a
# fixed list and from checked names and typed values, so a caller can't send its own address, OData text or FetchXML.

# {solution}, {table}, {id} and {type} are replaced by checked values. Microsoft documents every function and address:
# https://learn.microsoft.com/power-apps/developer/data-platform/webapi/reference/retrievemissingdependencies
# https://learn.microsoft.com/power-apps/developer/data-platform/webapi/reference/retrievedependenciesforuninstall
# https://learn.microsoft.com/power-apps/developer/data-platform/webapi/reference/retrievedependentcomponents
# https://learn.microsoft.com/power-apps/developer/data-platform/webapi/reference/retrieveunpublished
# https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query-metadata-web-api (types of columns, choices)
$script:DesignReads = @{
    MissingDependencies      = @{ Needs = 'Solution'; Path = "RetrieveMissingDependencies(SolutionUniqueName=@p1)?@p1='{solution}'" }
    DependenciesForUninstall = @{ Needs = 'Solution'; Path = "RetrieveDependenciesForUninstall(SolutionUniqueName=@p1)?@p1='{solution}'" }
    DependentComponents      = @{ Needs = 'Component'; Path = 'RetrieveDependentComponents(ObjectId=@p1,ComponentType=@p2)?@p1={id}&@p2={type}' }
    UnpublishedForm          = @{ Needs = 'Id'; Path = 'systemforms({id})/Microsoft.Dynamics.CRM.RetrieveUnpublished()?$select=formxml' }
    UnpublishedView          = @{ Needs = 'Id'; Path = 'savedqueries({id})/Microsoft.Dynamics.CRM.RetrieveUnpublished()?$select=fetchxml,layoutxml' }
    Tables                   = @{ Needs = 'Nothing'; Path = 'EntityDefinitions?$select=LogicalName' }
    TableById                = @{ Needs = 'Id'; Path = 'EntityDefinitions({id})?$select=LogicalName' }
    ChoiceById               = @{ Needs = 'Id'; Path = 'GlobalOptionSetDefinitions({id})' }
    Choices                  = @{ Needs = 'Table'; Cast = 'PicklistAttributeMetadata'; Query = '$select=LogicalName&$expand=OptionSet($select=Name,IsGlobal,Options),GlobalOptionSet($select=Name,Options)' }
    MultiChoices             = @{ Needs = 'Table'; Cast = 'MultiSelectPicklistAttributeMetadata'; Query = '$select=LogicalName&$expand=OptionSet($select=Name,IsGlobal,Options),GlobalOptionSet($select=Name,Options)' }
    States                   = @{ Needs = 'Table'; Cast = 'StateAttributeMetadata'; Query = '$select=LogicalName&$expand=OptionSet($select=Options)' }
    Statuses                 = @{ Needs = 'Table'; Cast = 'StatusAttributeMetadata'; Query = '$select=LogicalName&$expand=OptionSet($select=Options)' }
    YesNo                    = @{ Needs = 'Table'; Cast = 'BooleanAttributeMetadata'; Query = '$select=LogicalName&$expand=OptionSet($select=TrueOption,FalseOption)' }
    TextLengths              = @{ Needs = 'Table'; Cast = 'StringAttributeMetadata'; Query = '$select=LogicalName,MaxLength' }
    MemoLengths              = @{ Needs = 'Table'; Cast = 'MemoAttributeMetadata'; Query = '$select=LogicalName,MaxLength' }
    LookupTargets            = @{ Needs = 'Table'; Cast = 'LookupAttributeMetadata'; Query = '$select=LogicalName,Targets' }
}
$script:LabelPrefer = 'odata.include-annotations="OData.Community.Display.V1.FormattedValue"'

function Invoke-D365DesignRead {
    <#
    .SYNOPSIS
        One read from a fixed list: dependencies of a solution or component, the unpublished copy of a form or view,
        the names of all tables, a table or choice by its ID, or one type of column of a table (choices, text lengths, lookups). GET only.
    .DESCRIPTION
        Dataverse only. -Solution is a unique name (letters, numbers and _), -Table a logical name, -Id a GUID and
        -ComponentType a number. Nothing else goes into the address. Returns the answer as a hashtable.
    .EXAMPLE
        Invoke-D365DesignRead -Session $session -Read MissingDependencies -Solution contoso_core
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Read,
        [string]$Solution,
        [string]$Table,
        [string]$Id,
        [int]$ComponentType = 0
    )
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed.') }
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    if ($stored.System -ne 'Dataverse') { & $fail 'Solutions and table definitions can be read only in Dataverse.' }
    if (-not $script:DesignReads.ContainsKey($Read)) {
        & $fail "'$(Get-SafeText -Text $Read -MaxLength 60)' isn't one of these reads: $(($script:DesignReads.Keys | Sort-Object) -join ', ')."
    }
    $definition = $script:DesignReads[$Read]
    $isGuid = $Id -match '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
    switch ($definition.Needs) {
        'Solution' { if ($Solution -notmatch '\A[A-Za-z0-9_]{1,100}\z') { & $fail 'Give the unique name of the solution, such as contoso_core.' } }
        'Table' { if ($Table -cnotmatch '\A[a-z][a-z0-9_]{0,63}\z') { & $fail 'Give the logical name of the table in lowercase, such as account.' } }
        'Id' { if (-not $isGuid) { & $fail "$Read needs an ID (a GUID)." } }
        'Component' { if (-not $isGuid -or $ComponentType -lt 1 -or $ComponentType -gt 99999) { & $fail "$Read needs an ID (a GUID) and a component type number." } }
    }
    $path = if ($definition.ContainsKey('Cast')) {
        "EntityDefinitions(LogicalName='$Table')/Attributes/Microsoft.Dynamics.CRM.$($definition.Cast)?$($definition.Query)"
    } else {
        $definition.Path.Replace('{solution}', $Solution).Replace('{id}', $Id.ToLowerInvariant()).Replace('{type}', [string]$ComponentType)
    }
    return Invoke-ReadRequest -Uri ([uri]"$($stored.BaseUrl)$path") -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError `
        -Prefer $script:LabelPrefer
}

function ConvertTo-ODataLinkedCondition {
    # A Dataverse condition whose column can be in a linked table: '<navigation property>/<column> <operator> <type>:<value>'.
    # ConvertTo-ODataCondition checks and writes the condition; only the checked name of the navigation property is added.
    # https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query/filter-rows#filter-using-lookup-column-property-values
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Condition)
    $found = [regex]::Match($Condition, '\A(?<link>[A-Za-z_][A-Za-z0-9_]{0,127})/(?<column>[A-Za-z_][A-Za-z0-9_]{0,127}) (?<rest>[^\r\n]+)\z')
    if (-not $found.Success) { return ConvertTo-ODataCondition -Condition $Condition -System Dataverse }
    # A name that the condition can't contain stands for the column while the condition is written.
    do { $mark = 'c' + [guid]::NewGuid().ToString('N') } while ($Condition.Contains($mark))
    $written = ConvertTo-ODataCondition -Condition "$mark $($found.Groups['rest'].Value)" -System Dataverse
    return $written.Replace($mark, "$($found.Groups['link'].Value)/$($found.Groups['column'].Value)")
}

function Invoke-D365LinkedRead {
    <#
    .SYNOPSIS
        Reads rows of one Dataverse table with columns of linked tables and with "any of" groups of conditions, or counts
        the matching rows for each value of one column. GET only. Returns the JSON as text.
    .DESCRIPTION
        -Expand: navigation property of a lookup -> columns of the linked table. Only lookups (many-to-one), always with
        $select. -Where: all must match. -AnyOf: each item is a list of conditions, and one of them must match. A
        condition can name a column of a linked table as '<navigation property>/<column>'. -CountBy: a column; the
        answer is one row for each value, with "count". As in Invoke-D365DataRead, the name must be a table: a GET
        request for a function would run it. It reads one answer of up to -Top rows, and one row more to show that
        there are more.
        https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query/join-tables
        https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query/filter-rows
        https://learn.microsoft.com/power-apps/developer/data-platform/webapi/query/aggregate-data
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Entity,
        [string[]]$Select = @(),
        [System.Collections.IDictionary]$Expand = @{},
        [string[]]$Where = @(),
        [object[]]$AnyOf = @(),
        [string[]]$OrderBy = @(),
        [ValidateRange(1, 1000)][int]$Top = 20,
        [string]$CountBy,
        [switch]$Count
    )
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed.') }
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    if ($stored.System -ne 'Dataverse') { & $fail 'Linked tables, "any of" groups and counts by group can be read only in Dataverse.' }
    $namePattern = '\A[A-Za-z_][A-Za-z0-9_]{0,127}\z'
    $names = @($Entity) + $Select + @($Expand.Keys) + @($Expand.Values | ForEach-Object { $_ }) + @(if ($CountBy) { $CountBy })
    foreach ($name in $names) {
        if ([string]$name -notmatch $namePattern) { & $fail "'$(Get-SafeText -Text ([string]$name) -MaxLength 60)' isn't a valid table, column or navigation property name." }
    }
    foreach ($item in $OrderBy) {
        if ($item -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]{0,127}( (asc|desc))?\z') { & $fail "'$item' isn't a valid sort order. Use '<column>', '<column> asc' or '<column> desc'." }
    }
    if ($Expand.Count -gt 5) { & $fail 'Up to 5 linked tables can be read at a time.' }
    foreach ($link in $Expand.Keys) {
        if (@($Expand[$link]).Count -eq 0) { & $fail "Name the columns to read from $link." }
    }
    if (@($AnyOf).Count -gt 5) { & $fail 'Up to 5 "any of" groups can be used at a time.' }
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($condition in $Where) { $parts.Add((ConvertTo-ODataCondition -Condition $condition -System Dataverse)) }
    foreach ($group in $AnyOf) {
        # A text here would be one group of its own, and "any of" would silently become "all of".
        if ($group -is [string]) { & $fail 'Each "any of" group must be a list of conditions.' }
        $alternatives = @(@($group) | ForEach-Object { ConvertTo-ODataLinkedCondition -Condition ([string]$_) })
        if ($alternatives.Count -eq 0 -or $alternatives.Count -gt 25) { & $fail 'An "any of" group needs 1 to 25 conditions.' }
        $parts.Add('(' + ($alternatives -join ' or ') + ')')
    }
    $filter = $parts -join ' and '
    $request = @{ Method = 'GET'; Token = $stored.Token; MaxAttempts = 2; ShowServiceError = $true }
    $options = [System.Collections.Generic.List[string]]::new()
    if ($CountBy) {
        if ($Select.Count -or $Expand.Count -or $OrderBy.Count -or $Count) { & $fail 'A count by group can''t be combined with columns, linked tables, a sort order or a total.' }
        # Dataverse counts up to 50,000 matching rows, and answers with an error above that.
        $apply = "$(if ($filter) { "filter($filter)/" })groupby(($CountBy),aggregate(`$count as count))"
        $options.Add('$apply=' + [uri]::EscapeDataString($apply))
        $request.Prefer = $script:LabelPrefer
    } else {
        if ($Select.Count -eq 0) { & $fail 'Name the columns to read.' }
        $options.Add('$select=' + ($Select -join ','))
        if ($Expand.Count -gt 0) {
            $options.Add('$expand=' + (@($Expand.Keys | ForEach-Object { "$_(`$select=$(@($Expand[$_]) -join ','))" }) -join ','))
        }
        if ($filter) { $options.Add('$filter=' + [uri]::EscapeDataString($filter)) }
        if ($OrderBy.Count -gt 0) { $options.Add('$orderby=' + [uri]::EscapeDataString($OrderBy -join ',')) }
        if ($Count) { $options.Add('$count=true') }
        $request.Prefer = "odata.maxpagesize=$($Top + 1),$($script:LabelPrefer)"
    }
    $tableUri = [uri]"$($stored.BaseUrl)EntityDefinitions?`$select=EntitySetName&`$filter=EntitySetName%20eq%20'$Entity'"
    $tables = Invoke-ReadRequest -Uri $tableUri -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError
    $found = @(@($tables['value']) | ForEach-Object { [string](Get-PropertyValue $_ 'EntitySetName' '') })
    if ($found -cnotcontains $Entity) {
        throw (New-D365Error -Status 'not-found' -Message "'$Entity' isn't a Dataverse table name, or this account can't see it. No rows were read.")
    }
    return Invoke-ReadRequest -Uri ([uri]"$($stored.BaseUrl)${Entity}?$($options -join '&')") @request -AsText
}
#endregion

#region Environments and quotas (for administrators, read-only)
# The Power Platform API is Microsoft's documented API: https://learn.microsoft.com/rest/api/power-platform/
# Its address for one environment is documented as preview. The Business Central ones are in
# https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/administration-center-api_environments
$script:PowerPlatformRoot = 'https://api.powerplatform.com'
$script:EnvironmentIdPattern = '(?i)\A(Default-)?[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z'
$script:AdminSessions = @{}
$script:AdminServices = @{
    PowerPlatform   = @{
        Root = "$($script:PowerPlatformRoot)/"; Resource = $script:PowerPlatformRoot
        Hint = 'This needs a Power Platform Administrator, Dynamics 365 Administrator or an administrator of the environment. Another account sees only some environments.'
    }
    BusinessCentral = @{
        Root = "$($script:BcRoot)/admin/v2.29/"; Resource = $script:BcRoot
        Hint = 'The Business Central admin center needs the role Dynamics 365 Business Central Administrator, Dynamics 365 Administrator or Global Administrator, in the customer''s tenant or through GDAP.'
    }
}
# Path: only {EnvironmentId}, {OperationId} and {Location} are filled in, after a check. List: the property with the rows.
# Key: a property that an answer without a list must have. NextParameter: the documented parameter for the next page.
$script:AdminReads = @{
    Environments        = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/environments'; List = 'value'; What = 'the environments' }
    Environment         = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/environments/{EnvironmentId}'; Key = 'id'; What = 'the environment' }
    Operations          = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/environments/{EnvironmentId}/operations'; List = 'collection'; NextParameter = 'continuationToken'; What = 'the operations' }
    Operation           = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/environments/{EnvironmentId}/operations/{OperationId}'; Key = 'status'; What = 'the operation' }
    CopyTargets         = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/environments/{EnvironmentId}/copyCandidates'; List = 'collection'; What = 'the environments that can be the target of a copy' }
    Locations           = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/provisioning/locations'; List = 'collection'; What = 'the locations' }
    Templates           = @{ Service = 'PowerPlatform'; Path = 'environmentmanagement/provisioning/locations/{Location}/templates'; List = 'collection'; What = 'the templates of the location' }
    Capacity            = @{ Service = 'PowerPlatform'; Path = 'licensing/tenantCapacity'; List = 'tenantCapacities'; What = 'the capacity of the tenant' }
    Apps                = @{ Service = 'PowerPlatform'; Path = 'appmanagement/environments/{EnvironmentId}/applicationPackages'; List = 'value'; What = 'the available apps' }
    InstalledApps       = @{ Service = 'PowerPlatform'; Path = 'appmanagement/environments/{EnvironmentId}/applicationPackages'; Query = 'appInstallState=Installed'; List = 'value'; What = 'the installed apps' }
    AppOperation        = @{ Service = 'PowerPlatform'; Path = 'appmanagement/environments/{EnvironmentId}/operations/{OperationId}'; Key = 'status'; What = 'the app installation' }
    FnoProperties       = @{ Service = 'PowerPlatform'; Path = 'dynamics/environments/{EnvironmentId}/finopsproperties'; Key = 'deploymentType'; What = 'the F&O properties' }
    FnoNewerVersions    = @{ Service = 'PowerPlatform'; Path = 'dynamics/environments/{EnvironmentId}/finopsversions'; List = 'availableVersions'; What = 'the newer F&O versions' }
    FnoOperationErrors  = @{ Service = 'PowerPlatform'; Path = 'dynamics/environments/{EnvironmentId}/operationerrors'; List = 'errors'; What = 'the errors of F&O operations' }
    # The answer has the key of each environment's telemetry. It is removed before the answer leaves this module.
    BusinessCentral     = @{ Service = 'BusinessCentral'; Path = 'applications/BusinessCentral/environments'; List = 'value'; Remove = 'appInsightsKey'; What = 'the Business Central environments' }
    BusinessCentralQuota = @{ Service = 'BusinessCentral'; Path = 'environments/quotas'; Key = 'environmentsCount'; What = 'the Business Central quota' }
}

function New-D365AdminSession {
    <#
    .SYNOPSIS
        Opens a read-only session for the Power Platform API or the Business Central admin center of the customer's tenant.
    .DESCRIPTION
        Uses only the account in access.environmentAdmin, never another one. The token stays inside the module, and all
        reads of the session use the same one. Call Remove-D365AdminSession when done.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][ValidateSet('PowerPlatform', 'BusinessCentral')][string]$Service,
        [string]$TenantId    # of the environment. Without it: the customer's tenant
    )
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'environmentAdmin' -Entry ([pscustomobject]@{ TenantId = $TenantId })
    $token = Get-D365AccessToken -SignIn $signIn -Resource $script:AdminServices[$Service].Resource
    $sessionId = [guid]::NewGuid().ToString()
    $script:AdminSessions[$sessionId] = @{ Token = $token; Service = $Service }
    return [pscustomobject]@{ Id = $sessionId; Service = $Service; ReadAs = "$($signIn.Alias) ($($signIn.Account))" }
}

function Remove-D365AdminSession {
    <#
    .SYNOPSIS
        Forgets the session's token.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $script:AdminSessions.Remove([string]$Session.Id)
}

function Invoke-D365AdminRead {
    <#
    .SYNOPSIS
        One read about environments, apps, operations, capacity or quota, from a fixed list of addresses. GET only.
    .DESCRIPTION
        Returns Items (the rows, if this read has a list), Answer (the first answer as a hashtable), Complete and Note. If a
        later page can't be read, the rows already read are returned with Complete $false. A failed first page, or an
        answer without the expected property, is an error with its status, never an empty list.
    .EXAMPLE
        Invoke-D365AdminRead -Session $session -Read Operations -EnvironmentId '00000000-0000-0000-0000-000000000003'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Read,
        [string]$EnvironmentId,
        [string]$OperationId,
        [string]$Location,
        [ValidateRange(1, 100)][int]$MaxPages = 50
    )
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    $stored = $script:AdminSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The administrator session is closed.') }
    $definition = $script:AdminReads[$Read]
    if ($null -eq $definition -or $definition.Service -ne $stored.Service) { & $fail "'$Read' isn't a read of $($stored.Service)." }
    $service = $script:AdminServices[$stored.Service]
    $path = $definition.Path
    if ($path.Contains('{EnvironmentId}')) {
        if ($EnvironmentId -notmatch $script:EnvironmentIdPattern) { & $fail "'$(Get-SafeText -Text $EnvironmentId -MaxLength 60)' isn't the ID of a Power Platform environment." }
        $path = $path.Replace('{EnvironmentId}', $EnvironmentId)
    }
    if ($path.Contains('{OperationId}')) {
        if (-not (Test-TenantId -Value $OperationId)) { & $fail "'$(Get-SafeText -Text $OperationId -MaxLength 60)' isn't the ID of an operation." }
        $path = $path.Replace('{OperationId}', $OperationId)
    }
    if ($path.Contains('{Location}')) {
        if ($Location -cnotmatch '\A[a-z]{2,40}\z') { & $fail "'$(Get-SafeText -Text $Location -MaxLength 60)' isn't the code of a location, such as unitedstates." }
        $path = $path.Replace('{Location}', $Location)
    }
    $query = @($definition['Query'], ($stored.Service -eq 'PowerPlatform' ? 'api-version=2024-10-01' : '')) | Where-Object { $_ }
    $first = [uri]("$($service.Root)$path" + ($query ? "?$($query -join '&')" : ''))
    $list = [string]$definition['List']
    $result = [ordered]@{ Items = @(); Answer = $null; Complete = $true; Note = '' }
    $items = [System.Collections.Generic.List[object]]::new()
    $uri = $first
    for ($page = 1; $page -le $MaxPages; $page++) {
        try {
            $answer = Invoke-ReadRequest -Uri $uri -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError
            $hasExpected = $answer -is [System.Collections.IDictionary] -and $answer.Contains($list ? $list : $definition.Key)
            # null instead of a list is no answer: "nothing found" is an empty list.
            if (-not $hasExpected -or ($list -and $answer[$list] -isnot [array])) {
                throw (New-D365Error -Status 'failed' -Message "The service returned an unexpected answer for $($definition.What). Nothing is shown.")
            }
        } catch {
            $status = Get-D365ErrorStatus -ErrorRecord $_
            if ($page -gt 1) {
                $result.Complete = $false
                $result.Note = "Page $page of $($definition.What) was not read: $($_.Exception.Message)"
                break
            }
            if ($status -notin 'access-denied', 'not-found') { throw }
            throw (New-D365Error -Status $status -Message "$($_.Exception.Message) $($service.Hint)")
        }
        if ($page -eq 1) { $result.Answer = $answer }
        if (-not $list) { break }
        foreach ($item in $answer[$list]) {
            if ($definition['Remove'] -and $item -is [System.Collections.IDictionary]) { $item.Remove($definition.Remove) }
            $items.Add($item)
        }
        # Two ways to the next page: a token for a documented parameter, or a link that must stay on this address.
        $nextKey = @($answer.get_Keys() | Where-Object { $_ -match '\A(@odata\.)?nextlink\z' }) | Select-Object -First 1
        $link = $nextKey ? [string]$answer[$nextKey] : ''
        $more = [string](Get-PropertyValue $answer 'continuationToken' '')
        if (-not $link -and -not $more) { break }
        if ($page -eq $MaxPages) {
            $result.Complete = $false
            $result.Note = "Only the first $MaxPages pages of $($definition.What) were read."
        } elseif ($link) {
            try { $uri = Assert-NextLink -Link $link -Expected $first -What $definition.What }
            catch { $result.Complete = $false; $result.Note = $_.Exception.Message; break }
        } elseif ($definition['NextParameter']) {
            $uri = [uri]"$($first.AbsoluteUri)&$($definition.NextParameter)=$([uri]::EscapeDataString($more))"
        } else {
            $result.Complete = $false
            $result.Note = "There are more pages of $($definition.What), and Microsoft doesn't document how to read them."
            break
        }
    }
    $result.Items = $items.ToArray()
    return [pscustomobject]$result
}

function Invoke-D365FnoBuildRead {
    <#
    .SYNOPSIS
        The application build and platform build of F&O in a unified environment, from its Dataverse. One GET request.
    .DESCRIPTION
        Microsoft doesn't document this function (msprov_getfinopsapplicationdetails). It belongs to the app "Dynamics 365
        Finance and Operations Platform Tools" and only returns values. Only this one name can be called, without
        parameters. The caller must accept that it is missing or answers in another form.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed.') }
    if ($stored.System -ne 'Dataverse') { throw (New-D365Error -Status 'config-error' -Message 'The F&O build is read from Dataverse. Nothing was sent.') }
    return Invoke-ReadRequest -Uri ([uri]"$($stored.BaseUrl)msprov_getfinopsapplicationdetails") -Method GET -Token $stored.Token -MaxAttempts 2 -ShowServiceError
}
#endregion

#region A new environment (approved write)
# One documented request that creates one F&O sandbox: a developer environment (UDE) or a normal sandbox (USE).
# https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environment-provisioning/provision-new-environment
# The parameters of the F&O installation are in Microsoft's tutorial:
# https://learn.microsoft.com/power-platform/admin/unified-experience/tutorial-deploy-new-environment-with-erp-template
$script:CreatePatterns = @{
    DisplayName = '\A[A-Za-z0-9](?:[A-Za-z0-9 _-]{0,17}[A-Za-z0-9])?\z'; DomainName = '\A[a-z0-9](?:[a-z0-9-]{0,17}[a-z0-9])?\z'
    Location = '\A[a-z]{2,40}\z'; MacroRegion = '\A[a-z]{2,30}(?:-[a-z]{2,30}){0,4}\z'; Template = '\AD365_FinOps_[A-Za-z]{2,30}\z'
    Currency = '\A[A-Z]{3}\z'; Language = '\A[1-9][0-9]{3,4}\z'
    SecurityGroupId = '\A[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z'; Kind = '\A(UDE|USE)\z'
}

function Send-EnvironmentCreateRequest {
    # The only function that sends the request for a new environment. One POST: no cookies, redirects or retries.
    # Returns $null if there is no answer, also after a timeout. Tests mock it.
    [CmdletBinding()]
    param([Parameter(Mandatory)][uri]$Uri, [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$Body)
    try {
        return Invoke-WebRequest -Uri $Uri -Method POST -TimeoutSec 180 -MaximumRedirection 0 -MaximumRetryCount 0 -SkipHttpErrorCheck `
            -Headers @{ Authorization = "Bearer $Token"; Accept = 'application/json' } -ContentType 'application/json; charset=utf-8' `
            -Body ([Text.Encoding]::UTF8.GetBytes($Body)) -ErrorAction SilentlyContinue -Debug:$false -Verbose:$false
    } catch {
        return $null
    }
}

function Invoke-D365EnvironmentCreate {
    <#
    .SYNOPSIS
        Asks the Power Platform for one new sandbox with F&O, with Microsoft's documented request. One POST, never repeated.
    .DESCRIPTION
        The function builds the whole request from checked values. It always creates the type Sandbox: never production,
        trial or default. Location and MacroRegion exclude each other. It returns Outcome (accepted, rejected or unknown),
        HttpStatus, Id (the ID of the operation, if the answer has one) and Message.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Value,
        [switch]$CheckOnly
    )
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'config-error' -Message "$Reason Nothing was sent.") }
    $stored = $script:AdminSessions[[string]$Session.Id]
    if ($null -eq $stored -or $stored.Service -ne 'PowerPlatform') { & $fail 'This needs an open session of the Power Platform.' }
    $required = 'DisplayName', 'DomainName', 'Kind', 'Template', 'Language', 'Currency', 'DemoData'
    foreach ($name in @($Value.get_Keys())) { if ($name -cnotin ($required + 'Location', 'MacroRegion', 'SecurityGroupId')) { & $fail "'$name' isn't a value of a new environment." } }
    foreach ($name in $required) { if (-not $Value.Contains($name)) { & $fail "'$name' is missing." } }
    if ($Value.DemoData -isnot [bool]) { & $fail "'DemoData' must be true or false." }
    if ([bool]$Value['Location'] -eq [bool]$Value['MacroRegion']) { & $fail 'Give a location or a macro region, and not both.' }
    foreach ($name in $script:CreatePatterns.Keys) {
        if ($Value[$name] -and [string]$Value[$name] -cnotmatch $script:CreatePatterns[$name]) { & $fail "'$(Get-SafeText -Text ([string]$Value[$name]) -MaxLength 60)' isn't valid for $name." }
    }
    $metadata = [ordered]@{
        baseLanguageCode = [int]$Value.Language; currency = @{ code = $Value.Currency }; domainName = $Value.DomainName; templates = @($Value.Template)
        templateMetadata = @{ PostProvisioningPackages = @([ordered]@{
                    applicationUniqueName = 'msdyn_FinanceAndOperationsProvisioningAppAnchor'
                    parameters = "DevToolsEnabled=$(($Value.Kind -ceq 'UDE').ToString().ToLowerInvariant())|DemoDataEnabled=$($Value.DemoData.ToString().ToLowerInvariant())"
                }) }
    }
    if ($Value['SecurityGroupId']) { $metadata.securityGroupId = $Value.SecurityGroupId }
    $body = [ordered]@{ displayName = $Value.DisplayName; environmentSku = 'Sandbox'; databaseType = 'CommonDataService'; linkedEnvironmentMetadata = $metadata }
    if ($Value['MacroRegion']) { $body.macroRegion = $Value.MacroRegion } else { $body.location = $Value.Location }
    $uri = [uri]"$($script:PowerPlatformRoot)/environmentmanagement/provisioning/environments?api-version=2024-10-01"
    if ($CheckOnly -or -not $PSCmdlet.ShouldProcess($uri.Host, "Create the environment $($Value.DisplayName)")) { return }

    $response = Send-EnvironmentCreateRequest -Uri $uri -Token $stored.Token -Body (ConvertTo-Json -InputObject $body -Depth 8 -Compress)
    $result = [ordered]@{ Outcome = 'unknown'; HttpStatus = 'no answer'; Id = ''; Message = '' }
    if ($null -eq $response) { return [pscustomobject]$result }
    try {
        $statusCode = [int]$response.StatusCode
        $result.HttpStatus = [string]$statusCode
        if ($statusCode -in 201, 202) {
            $result.Outcome = 'accepted'
            # The address of the operation is in the header of a 202, and its ID in the body of a 201.
            $place = [string](@($response.Headers['Location'])[0])
            $found = [regex]::Match($place, '(?i)/operations/([0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})')
            $id = $found.Success ? $found.Groups[1].Value : ''
            if (-not $id -and [string]$response.Content -match '\A\s*\{') { $id = [string](Get-PropertyValue ([string]$response.Content | ConvertFrom-Json -AsHashtable) 'operationId' '') }
            if (Test-TenantId -Value $id) { $result.Id = $id }
        } else {
            # A timeout (408), a conflict (409) or a server error can come after the creation was started.
            if ($statusCode -ge 400 -and $statusCode -lt 500 -and $statusCode -notin 408, 409) { $result.Outcome = 'rejected' }
            $text = (Get-ServiceErrorText -Content $response.Content).Trim()
            $result.Message = $text ? $text : (Get-MaskedText -Value ([string]$response.Content) -MaxLength 400)
        }
    } catch {
        if ($result.Outcome -ne 'accepted') { $result.Outcome = 'unknown' }
        $result.Message = 'The answer could not be read completely.'
    }
    return [pscustomobject]$result
}
#endregion

#region TFVC (read-only)
# Two reads of TFVC in Azure DevOps that Invoke-AdoRead can't send: the changes of one changeset, which Microsoft
# documents only at the level of the organization, and the content of one file as bytes. All other TFVC reads use
# Invoke-AdoRead. Both are GET, at a fixed address, with checked parameters.

function Send-HttpDownload {
    # Sends one GET for the content of a file, as bytes. Tests mock it. Like Send-HttpRequest: no redirects, $null if
    # the connection failed, and a request that got no answer in time isn't repeated.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][uri]$Uri,
        [Parameter(Mandatory)][string]$Token,
        [Microsoft.PowerShell.Commands.WebRequestSession]$WebSession
    )
    $request = @{
        Uri = $Uri; Method = 'GET'; TimeoutSec = $script:RequestTimeoutSeconds; MaximumRedirection = 0
        SkipHttpErrorCheck = $true
        Headers = @{ Authorization = "Bearer $Token"; Accept = 'application/octet-stream' }
        ErrorAction = 'SilentlyContinue'   # a 3xx answer is reported as an error; the caller checks the status
        Debug = $false; Verbose = $false
    }
    if ($WebSession) { $request.WebSession = $WebSession }
    try {
        $response = Invoke-WebRequest @request
    } catch [System.OperationCanceledException] {
        throw (New-D365Error -Status 'failed' -Message (
                "$($Uri.Host)$($Uri.AbsolutePath) did not answer in $($script:RequestTimeoutSeconds) seconds. " +
                'The request was not tried again.'))
    } catch [System.Net.Http.HttpRequestException] {
        $script:LastConnectionError = ConvertTo-OneLine -Text $_.Exception.Message
        return $null
    }
    return [pscustomobject]@{
        StatusCode = [int]$response.StatusCode
        ContentType = [string](@($response.Headers['Content-Type'])[0])
        RetryAfter = [string](@($response.Headers['Retry-After'])[0])
        # The stream has the bytes as they were sent. Content would be text for some content types.
        Bytes = $response.RawContentStream.ToArray()
    }
}

function Invoke-AdoChangesetChangeRead {
    <#
    .SYNOPSIS
        Reads one page of the changes of one TFVC changeset. Read-only.
    .DESCRIPTION
        Changesets - Get Changeset Changes:
        https://learn.microsoft.com/rest/api/azure/devops/tfvc/changesets/get-changeset-changes
        Microsoft documents this address only for the organization, and a changeset can have files of several
        projects. So this function returns only the changes below $/<project> of the session, and counts the others.
        Received is 0 after the last page.
    .EXAMPLE
        Invoke-AdoChangesetChangeRead -Session $session -ChangesetId 123 -Skip 0 -Top 500
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$ChangesetId,
        [ValidateRange(0, 1000000)][int]$Skip = 0,
        [ValidateRange(1, 1000)][int]$Top = 500
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    $uri = [uri]('{0}tfvc/changesets/{1}/changes?$top={2}&$skip={3}&api-version=7.1' -f $stored.OrganizationApiUrl, $ChangesetId, $Top, $Skip)
    $answer = Invoke-ReadRequest -Uri $uri -Method GET -Token $stored.Token -WebSession $stored.WebSession
    $hasList = $answer -is [System.Collections.IDictionary] -and $answer.Contains('value') -and $answer['value'] -is [System.Collections.IList]
    if (-not $hasList) {
        throw (New-D365Error -Status 'failed' -Message "Azure DevOps returned an unexpected answer for the changes of changeset $ChangesetId. Nothing is shown.")
    }
    $received = @($answer['value'] | Where-Object { $null -ne $_ })
    $root = "`$/$($stored.Project)"
    $inside = @($received | Where-Object {
            $path = [string](Get-PropertyValue -InputObject (Get-PropertyValue $_ 'item') -Name 'path' -Default '')
            $path -eq $root -or $path.StartsWith("$root/", [StringComparison]::OrdinalIgnoreCase) })
    return [pscustomobject]@{ Changes = $inside; Received = $received.Count; Outside = $received.Count - $inside.Count }
}

function Invoke-AdoTfvcDownload {
    <#
    .SYNOPSIS
        Reads the content of one TFVC file of the session's project at one changeset, as bytes. Read-only.
    .DESCRIPTION
        Items - Get with "Accept: application/octet-stream". Azure DevOps answers with that type, or text/plain for text:
        https://learn.microsoft.com/rest/api/azure/devops/tfvc/items/get
        The path must be below $/<project>. Any answer that isn't the file is an error, never an empty file: a
        redirect, a sign-in page, another content type without the right -Md5 (hashValue of the item list). The size is checked after the download, so callers also
        check the size in the item list first. Tried again only after a connection error, HTTP 429 or a server error.
    .EXAMPLE
        $bytes = Invoke-AdoTfvcDownload -Session $session -Path '$/Contoso/Main/Readme.md' -ChangesetId 123
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$ChangesetId,
        [ValidateRange(1, 209715200)][long]$MaxBytes = 52428800,
        [string]$Md5
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    $isInside = $Path.StartsWith("`$/$($stored.Project)/", [StringComparison]::OrdinalIgnoreCase) -and $Path.Length -le 1000 -and
    $Path -notmatch '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}*?\\]' -and @($Path.Split('/') | Where-Object { $_ -in '', '.', '..' }).Count -eq 0
    if (-not $isInside) {
        throw (New-D365Error -Status 'config-error' -Message (
                "The file isn't below the TFVC folder of the configured project, or its path isn't a valid path. Nothing was sent."))
    }
    $uri = [uri]('{0}tfvc/items?path={1}&versionDescriptor.versionType=changeset&versionDescriptor.version={2}&api-version=7.1' -f (
            $stored.BaseUrl, [uri]::EscapeDataString($Path), $ChangesetId))
    $target = "$($uri.Host)$($uri.AbsolutePath)"
    $maxAttempts = 4
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $script:LastConnectionError = ''
        $answer = Send-HttpDownload -Uri $uri -Token $stored.Token -WebSession $stored.WebSession
        $isLast = $attempt -eq $maxAttempts
        if ($null -eq $answer) {
            if ($isLast) { throw (New-D365Error -Status 'failed' -Message "No answer from $target after $maxAttempts attempts.") }
            Start-Sleep -Seconds ([Math]::Pow(2, $attempt))
            continue
        }
        if ($answer.StatusCode -notin @(429, 500, 502, 503, 504) -or $isLast) { break }
        $seconds = 0
        $delay = [Math]::Pow(2, $attempt)
        if ($answer.RetryAfter -and [int]::TryParse($answer.RetryAfter, [ref]$seconds)) {
            if ($seconds -gt 60) {
                throw (New-D365Error -Status 'failed' -Message (
                        "$target is busy (HTTP $($answer.StatusCode)) and asks to wait $seconds seconds. The request was not tried again."))
            }
            $delay = [Math]::Max($seconds, 0)
        }
        Start-Sleep -Seconds $delay
    }
    $statusCode = $answer.StatusCode
    if ($statusCode -eq 401 -or $statusCode -eq 203 -or ($statusCode -ge 300 -and $statusCode -lt 400)) {
        throw (New-D365Error -Status 'sign-in-required' -Message (
                "$target did not accept the sign-in (HTTP $statusCode). Check the tenant and the account's access."))
    }
    if ($statusCode -eq 403) { throw (New-D365Error -Status 'access-denied' -Message "${target}: access denied (HTTP 403).") }
    if ($statusCode -eq 404) {
        throw (New-D365Error -Status 'not-found' -Message "${target}: the file wasn't found at changeset $ChangesetId, or this account can't read it (HTTP 404).")
    }
    if ($statusCode -ne 200) { throw (New-D365Error -Status 'failed' -Message "${target}: HTTP $statusCode. No file was read.") }
    # The documentation names application/octet-stream, but the type follows the file: text/plain for text, other types
    # for a picture or a DLL (seen on 2026-12-28). The MD5 from the item list proves that the answer is the file.
    $isFile = $Md5 -and [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData([byte[]]$answer.Bytes)) -ceq $Md5
    if (-not $isFile -and $answer.ContentType -notmatch '(?i)^(application/octet-stream|text/plain)(;|\s*$)') {
        $status = $answer.ContentType -match '(?i)^text/html' ? 'sign-in-required' : 'failed'
        throw (New-D365Error -Status $status -Message (
                "$target returned '$(Get-SafeText -Text $answer.ContentType -MaxLength 60)' instead of the file. No file was read."))
    }
    if ($answer.Bytes.Length -gt $MaxBytes) {
        throw (New-D365Error -Status 'failed' -Message "The file is larger than the limit of $MaxBytes bytes. It wasn't read.")
    }
    return , [byte[]]$answer.Bytes
}

#endregion

#region Dual-write workspace (read-only)
# The dual-write page of F&O reads the state of the maps from this API. MICROSOFT DOESN'T DOCUMENT IT and can change it at
# any time, so every use is marked, and an answer in another form is "not-available", never a guess. The addresses are
# those of a tool that Microsoft publishes without support: https://github.com/microsoft/Dual-write-automations
# (DWLibary/DWEnvCalls.cs, Engines/DWCommonEngine.cs, Engines/DWMapEngine.cs). Its GET requests have no Origin header
# (DWLibary/DWHttp.cs), so these don't have one either. GET only: the same API also starts and stops maps.

$script:DualWriteSessions = @{}   # session ID -> token, base URL and the IDs of the link; private to this module
# {0} is an ID from the link or from the list of maps, and is always checked as a GUID.
$script:DualWriteReads = @{
    Maps          = @{ Path = 'api/DualWriteManagement/1.0/Entities?targetType=AX&cid={0}'; Id = 'ConnectionId'; What = 'the list of maps' }
    ConnectionSet = @{ Path = 'api/ConnectionSet/{0}'; Id = 'ConnectionName'; What = 'the companies and keys' }
    FieldMappings = @{ Path = 'api/DualWriteManagement/1.0/{0}/FieldMappings'; Id = 'Map'; What = 'the field mappings of the map' }
    InitialSync   = @{ Path = 'api/ProjectExecutionWithCompanies/{0}'; Id = 'Map'; What = 'the initial sync of the map' }
}

function New-DualWriteFormError {
    <#
    .SYNOPSIS
        The error for an answer of the dual-write workspace that has another form than this version knows.
    #>
    [CmdletBinding()]
    [OutputType([System.InvalidOperationException])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$What)
    return New-D365Error -Status 'not-available' -Message (
        "The dual-write workspace gave an answer that this version can't read ($What). Microsoft doesn't document this API " +
        'and may have changed it. Nothing from this answer is shown. Look at the dual-write page in F&O instead.')
}

function Get-DualWriteGateway {
    # The address of the workspace API for one environment. Its host depends on the cluster of the Power Platform
    # environment. The token goes to this host, so only a plain cluster name below .powerapps.com is accepted.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Entry)
    try { $list = Invoke-D365TenantRead -Config $Config -Read Environments }
    catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        # The scripts never choose another account themselves, so the user is told which line is missing and what fits there.
        $hint = $status -ne 'not-configured' ? '' : ' It can name the same account as access.data, if that account sees this environment in the ' +
        'Power Platform admin center. access.dualWrite isn''t read by the scripts.'
        throw (New-D365Error -Status $status -Message (
                "The address of the dual-write workspace comes from the list of Power Platform environments, which wasn't read: $($_.Exception.Message)$hint"))
    }
    $getHost = {
        param([AllowNull()][object]$Node, [string]$Name)
        $uri = $null
        $null = [uri]::TryCreate([string](Get-PropertyValue $Node $Name ''), [UriKind]::Absolute, [ref]$uri)
        $uri ? $uri.Host : ''
    }
    $foHost = ([uri]$Entry.FoUrl).Host
    $found = @($list.Items | Where-Object {
            $properties = Get-PropertyValue $_ 'properties'
            $foHost -in (& $getHost (Get-PropertyValue $properties 'linkedAppMetadata') 'url'), (& $getHost (Get-PropertyValue $properties 'finOpsMetadata') 'url') })
    if ($found.Count -eq 0) {
        $dataverseHost = $Entry.DataverseUrl ? ([uri]$Entry.DataverseUrl).Host : ''
        $found = @($list.Items | Where-Object {
                ($Entry.EnvironmentId -and [string](Get-PropertyValue $_ 'name' '') -eq $Entry.EnvironmentId) -or
                ($dataverseHost -and (& $getHost (Get-PropertyValue (Get-PropertyValue $_ 'properties') 'linkedEnvironmentMetadata') 'instanceUrl') -eq $dataverseHost) })
    }
    if ($found.Count -ne 1) {
        $reason = $found.Count ? "is $($found.Count) times in" : "isn't in"
        throw (New-D365Error -Status ($found.Count ? 'several-found' : 'not-found') -Message (
                "$foHost $reason the list of Power Platform environments that $($list.ReadAs) can read, so the address of the dual-write " +
                "workspace isn't known. Without an administrator role, that list has only some environments. $($list.Note)".TrimEnd()))
    }
    $cluster = Get-PropertyValue (Get-PropertyValue $found[0] 'properties') 'cluster'
    $suffix = [string](Get-PropertyValue $cluster 'uriSuffix' '')
    if ($suffix -notmatch '\A[A-Za-z0-9-]{1,40}(\.[A-Za-z0-9-]{1,40}){1,5}\z') {
        throw (New-D365Error -Status 'not-available' -Message (
                "The list of Power Platform environments doesn't name the cluster of $foHost, so the address of the dual-write workspace isn't known. " +
                'Look at the dual-write page in F&O instead.'))
    }
    return "https://projectmanagementservice.$($suffix.ToLowerInvariant()).powerapps.com/"
}

function Read-DualWriteAnswer {
    # One GET request to the workspace. Returns a list, because PowerShell unrolls a JSON list with one item. The caller
    # checks every item, so that another form is never taken for a list.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][string]$BaseUrl, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$What)
    try { $answer = @(Invoke-ReadRequest -Uri ([uri]"$BaseUrl$Path") -Method GET -Token $Token) }
    catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        $message = "$($_.Exception.Message) This is $What in the dual-write workspace, an API that Microsoft doesn't document."
        # https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/dual-write-troubleshooting-dual-write-module#error-when-you-link-the-environment-for-dual-write-or-add-a-new-table-mapping
        if ($status -eq 'access-denied') { $message += ' Microsoft says that a user needs the system administrator role in both F&O and Dataverse to see the state of the maps.' }
        throw (New-D365Error -Status $status -Message $message)
    }
    # The field mappings can come as JSON inside a JSON text.
    if ($answer.Count -eq 1 -and $answer[0] -is [string]) {
        try { $inner = ConvertFrom-JsonText -Json $answer[0] } catch { throw (New-DualWriteFormError -What $What) }
        $answer = @($inner)
    }
    return , $answer
}

function Update-DualWriteToken {
    # A backup can take longer than the token lives, and the Azure CLI can hand out one that is old already. So a token
    # with less than 5 minutes left is replaced, with the same checks of network and account.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][hashtable]$Stored)
    $expires = [long]0
    try { $expires = [long](Get-PropertyValue (ConvertFrom-JwtPayload -Token $Stored.Token) 'exp' 0) } catch { Write-Verbose 'The token has no readable end time.' }
    if ($expires -and $expires -lt [DateTimeOffset]::UtcNow.AddMinutes(5).ToUnixTimeSeconds()) {
        $Stored.Token = Get-D365AccessToken -SignIn $Stored.SignIn -Resource 'https://IntegratorApp.com'
    }
}

function New-D365DualWriteSession {
    <#
    .SYNOPSIS
        Opens a read-only session for the dual-write workspace of one F&O environment. Uses an API that Microsoft doesn't document.
    .DESCRIPTION
        The address comes from the list of Power Platform environments (the account in access.environmentAdmin). The workspace
        is read with the account of the environment, or the one in access.data. The token stays inside the module.
        An environment without dual-write has the status not-linked. Call Remove-D365DualWriteSession when done.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $entry = Get-EnvironmentEntry -Config $Config -Environment $Environment -Property FoUrl
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'data' -Entry $entry
    $baseUrl = Get-DualWriteGateway -Config $Config -Entry $entry
    $foHost = ([uri]$entry.FoUrl).Host
    $token = Get-D365AccessToken -SignIn $signIn -Resource 'https://IntegratorApp.com'
    $what = 'the link between F&O and Dataverse'
    $links = Read-DualWriteAnswer -BaseUrl $baseUrl -Path "api/DualWriteManagement/1.0/Environments?targetType=AX&identifier=$foHost" -Token $token -What $what
    if ($links.Count -eq 0) {
        throw (New-D365Error -Status 'not-linked' -Message "The dual-write workspace has no link for $foHost, or this account can't see it. No maps were read.")
    }
    $connectionId = [string](Get-PropertyValue $links[0] 'cid' '')
    $connectionName = [string](Get-PropertyValue $links[0] 'cname' '')
    if ($links.Count -ne 1 -or -not (Test-TenantId -Value $connectionId) -or -not (Test-TenantId -Value $connectionName)) {
        throw (New-DualWriteFormError -What $what)
    }
    $sessionId = [guid]::NewGuid().ToString()
    $script:DualWriteSessions[$sessionId] = @{ Token = $token; SignIn = $signIn; BaseUrl = $baseUrl; ConnectionId = $connectionId; ConnectionName = $connectionName }
    return [pscustomobject]@{
        Id = $sessionId; Environment = $entry.Name; Type = $entry.Type; Host = $foHost
        AccountAlias = $signIn.Alias; Account = $signIn.Account
    }
}

function Invoke-D365DualWriteRead {
    <#
    .SYNOPSIS
        Reads one part of the dual-write workspace: the maps, the companies and keys, or the field mappings or initial
        sync of one map. GET only, to fixed addresses. Uses an API that Microsoft doesn't document.
    .DESCRIPTION
        Returns the raw answer. It can have links with keys to error files, names of people and tenant IDs, so the caller
        takes only the fields that it knows, and never shows or saves the answer itself.
    .PARAMETER MapId
        The ID of the map's project, from the list of maps. Only for FieldMappings and InitialSync.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][ValidateSet('Maps', 'ConnectionSet', 'FieldMappings', 'InitialSync')][string]$Read,
        [string]$MapId
    )
    $stored = $script:DualWriteSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The dual-write session is closed.') }
    $definition = $script:DualWriteReads[$Read]
    $isMapRead = $definition.Id -eq 'Map'
    if ($isMapRead -ne [bool]$MapId -or ($MapId -and -not (Test-TenantId -Value $MapId))) {
        throw (New-D365Error -Status 'config-error' -Message "$Read needs $($isMapRead ? 'the ID of one map' : 'no map ID'). Nothing was sent.")
    }
    Update-DualWriteToken -Stored $stored
    $path = $definition.Path -f ($isMapRead ? $MapId : $stored[$definition.Id])
    $answer = Read-DualWriteAnswer -BaseUrl $stored.BaseUrl -Path $path -Token $stored.Token -What $definition.What
    if ($Read -eq 'Maps') { return , $answer }
    if ($answer.Count -ne 1 -or $answer[0] -isnot [System.Collections.IDictionary]) { throw (New-DualWriteFormError -What $definition.What) }
    return $answer[0]
}

function Remove-D365DualWriteSession {
    <#
    .SYNOPSIS
        Forgets the session's token.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $script:DualWriteSessions.Remove([string]$Session.Id)
}

#endregion

#region Azure DevOps changes: pull requests, runs and releases (writes)
# The writes that the maintainer approved on 2026-12-28: create or update one pull request, start one run of a
# pipeline, create one classic release. Each call sends one request with Send-AdoWriteRequest: no cookies, redirects
# or retries. An operation has a fixed address and a fixed list of body properties, and every value has a fixed form.
# So a request that approves, votes, completes, abandons, sets auto-complete, bypasses a policy or approves a stage
# can't be built: no operation has the address of a reviewer, an approval or a stage, and no body can have a status,
# a vote, autoCompleteSetBy, completionOptions, variables or other YAML. tests\AdoChange.Tests.ps1 checks this.
# The pages, below https://learn.microsoft.com/rest/api/azure/devops/ :
#   git/pull-requests/create, git/pull-requests/update, pipelines/runs/run-pipeline, build/builds/queue,
#   release/releases/create
# isDraft is in the request body of Pull Requests - Update, but not in that page's list of the properties that can be
# updated. Microsoft's own command "az repos pr update --draft" changes it. The caller reads the result back.

$script:AdoChangeWrites = @{
    PullRequestCreate = @{ Execute = 'AdoPullRequestCreate'; Required = 'RepositoryId', 'Source', 'Target', 'Title', 'IsDraft'; Optional = 'Description', 'WorkItems', 'Reviewers' }
    PullRequestUpdate = @{ Execute = 'AdoPullRequestUpdate'; Required = 'RepositoryId', 'PullRequestId'; Optional = 'Title', 'Description', 'Target', 'IsDraft' }
    PipelineRun       = @{ Execute = 'AdoPipelineRun'; Required = 'PipelineId', 'Branch', 'Commit'; Optional = 'Parameters', 'StagesToSkip' }
    BuildQueue        = @{ Execute = 'AdoPipelineRun'; Required = 'DefinitionId', 'Branch', 'Commit'; Optional = @() }
    ReleaseCreate     = @{ Execute = 'AdoReleaseCreate'; Required = 'DefinitionId', 'Alias', 'BuildId', 'BuildNumber'; Optional = , 'Description' }
}
$script:AdoChangePatterns = @{
    RepositoryId = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
    Branch       = '\A(?!/)(?!.*\.\.)(?!.*/\z)[A-Za-z0-9._/-]{1,240}\z'
    Commit       = '\A[0-9a-f]{40}\z'
    Name         = '\A[A-Za-z_][A-Za-z0-9_]{0,99}\z'       # a parameter or a stage of a YAML pipeline
    Line         = '\A[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]{1,400}\z'
}

function ConvertTo-AdoChangeValue {
    # Checks one value of a change and returns it in its fixed form. Throws before anything is sent.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [AllowNull()][object]$Value)
    $isValid = $false
    $result = $Value
    if ($Name -in 'PullRequestId', 'PipelineId', 'DefinitionId', 'BuildId') {
        $isValid = ($Value -is [long] -or $Value -is [int]) -and $Value -ge 1 -and $Value -le 999999999
        if ($isValid) { $result = [long]$Value }
    } elseif ($Name -in 'RepositoryId', 'Commit') {
        $isValid = $Value -is [string] -and $Value -cmatch $script:AdoChangePatterns[$Name]
    } elseif ($Name -in 'Source', 'Target', 'Branch') {
        $isValid = $Value -is [string] -and $Value -match $script:AdoChangePatterns.Branch
    } elseif ($Name -in 'Title', 'Alias', 'BuildNumber') {
        $isValid = $Value -is [string] -and $Value -match $script:AdoChangePatterns.Line -and $Value.Trim() -and $Value -notmatch '(?i)@<|data-vss-mention'
    } elseif ($Name -eq 'Description') {
        $isValid = $Value -is [string] -and $Value.Length -le 4000 -and $Value -notmatch '[\p{Cc}-[\n\t]]|[\p{Cf}\p{Zl}\p{Zp}]|(?i)@<|data-vss-mention'
    } elseif ($Name -eq 'IsDraft') {
        $isValid = $Value -is [bool]
    } elseif ($Name -eq 'WorkItems') {
        $items = @($Value)
        $isValid = $items.Count -le 20 -and @($items | Where-Object { ($_ -isnot [long] -and $_ -isnot [int]) -or $_ -lt 1 -or $_ -gt 999999999 }).Count -eq 0
        if ($isValid) { $result = [long[]]$items }
    } elseif ($Name -eq 'Reviewers') {
        $items = @($Value)
        $isValid = $items.Count -le 10 -and @($items | Where-Object { $_ -isnot [string] -or $_ -notmatch $script:AdoChangePatterns.RepositoryId }).Count -eq 0
        if ($isValid) { $result = [string[]]$items }
    } elseif ($Name -eq 'StagesToSkip') {
        $items = @($Value)
        $isValid = $items.Count -le 50 -and @($items | Where-Object { $_ -isnot [string] -or $_ -notmatch $script:AdoChangePatterns.Name }).Count -eq 0
        if ($isValid) { $result = [string[]]$items }
    } elseif ($Name -eq 'Parameters') {
        # get_Keys(): a parameter can be named "count" or "keys", and .Count or .Keys would be its value.
        $isValid = $Value -is [System.Collections.IDictionary] -and @($Value.get_Keys()).Count -le 50
        if ($isValid) {
            $result = [ordered]@{}
            foreach ($key in $Value.get_Keys()) {
                $text = $Value[$key]
                if ([string]$key -notmatch $script:AdoChangePatterns.Name -or $text -isnot [string] -or $text.Length -gt 1000 -or $text -match '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]') { $isValid = $false; break }
                $result[[string]$key] = $text
            }
        }
    }
    if (-not $isValid) { throw (New-D365Error -Status 'config-error' -Message "$Name is missing or isn't valid for this change. Nothing was sent.") }
    return , $result
}

function Invoke-AdoChangeWrite {
    <#
    .SYNOPSIS
        Creates or updates one pull request, starts one run of a pipeline, or creates one classic release, in the
        session's Azure DevOps project. Sends exactly one request.
    .DESCRIPTION
        The caller gives the name of the operation and its values, never an address or a body. A value that the
        operation doesn't have, or that has another form, stops before anything is sent.
        - PullRequestCreate: source, target, title, description, draft or not, links to work items, reviewers.
        - PullRequestUpdate: title, description, target branch and draft state. Nothing else.
        - PipelineRun (YAML): the branch and its exact commit, parameters, stages to skip.
        - BuildQueue (classic build): the branch and its exact commit.
        - ReleaseCreate: one release pipeline and one exact build. Never a draft, never changed stages or variables.
        It never retries. Outcome 'unknown' means that it may have been written: check before anything is sent again.
        Every error means that nothing was sent.
    .PARAMETER Execute
        The exact word of the operation, in this case: AdoPullRequestCreate, AdoPullRequestUpdate, AdoPipelineRun
        (also for BuildQueue) or AdoReleaseCreate.
    .PARAMETER CheckOnly
        Makes all checks of the operation and its values, and sends nothing. The preview uses it, so that a value that
        this function refuses stops before the user is asked.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][ValidateSet('PullRequestCreate', 'PullRequestUpdate', 'PipelineRun', 'BuildQueue', 'ReleaseCreate', IgnoreCase = $false)][string]$Operation,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Value,
        [Parameter(Mandatory)][ValidateSet('AdoPullRequestCreate', 'AdoPullRequestUpdate', 'AdoPipelineRun', 'AdoReleaseCreate', IgnoreCase = $false)][string]$Execute,
        [switch]$CheckOnly
    )
    $stored = $script:AdoSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The Azure DevOps session is closed.') }
    $definition = $script:AdoChangeWrites[$Operation]
    if ($Execute -cne $definition.Execute) {
        throw (New-D365Error -Status 'config-error' -Message "'$Execute' isn't the word of the operation $Operation. Nothing was sent.")
    }
    $names = @($definition.Required) + @($definition.Optional)
    $extra = @($Value.Keys | Where-Object { [string]$_ -cnotin $names })
    $missing = @($definition.Required | Where-Object { -not $Value.Contains($_) })
    if ($extra.Count -or $missing.Count) {
        throw (New-D365Error -Status 'config-error' -Message (
                "$Operation has the values $($names -join ', '). $(Get-SafeText -Text (($extra + $missing) -join ', ') -MaxLength 100) is missing or isn't one of them. Nothing was sent."))
    }
    $clean = @{}
    foreach ($name in $Value.Keys) { $clean[[string]$name] = ConvertTo-AdoChangeValue -Name $name -Value $Value[$name] }

    $method = 'POST'
    $base = $stored.BaseUrl
    $idName = 'id'
    $body = [ordered]@{}
    if ($Operation -ceq 'PullRequestCreate') {
        if ($clean.Source -eq $clean.Target) { throw (New-D365Error -Status 'config-error' -Message 'The source and the target are the same branch. Nothing was sent.') }
        $path = "git/repositories/$($clean.RepositoryId)/pullrequests"
        $idName = 'pullRequestId'
        $body.sourceRefName = "refs/heads/$($clean.Source)"
        $body.targetRefName = "refs/heads/$($clean.Target)"
        $body.title = $clean.Title
        if ($clean['Description']) { $body.description = $clean.Description }
        $body.isDraft = $clean.IsDraft
        if ($clean.ContainsKey('WorkItems') -and $clean.WorkItems.Count) { $body.workItemRefs = @($clean.WorkItems | ForEach-Object { @{ id = [string]$_ } }) }
        if ($clean.ContainsKey('Reviewers') -and $clean.Reviewers.Count) { $body.reviewers = @($clean.Reviewers | ForEach-Object { @{ id = $_ } }) }
        $action = "Create a pull request from $($clean.Source) into $($clean.Target)"
    } elseif ($Operation -ceq 'PullRequestUpdate') {
        $path = "git/repositories/$($clean.RepositoryId)/pullrequests/$($clean.PullRequestId)"
        $method = 'PATCH'
        $idName = 'pullRequestId'
        if ($clean.ContainsKey('Title')) { $body.title = $clean.Title }
        if ($clean.ContainsKey('Description')) { $body.description = $clean.Description }
        if ($clean.ContainsKey('Target')) { $body.targetRefName = "refs/heads/$($clean.Target)" }
        if ($clean.ContainsKey('IsDraft')) { $body.isDraft = $clean.IsDraft }
        if ($body.Count -eq 0) { throw (New-D365Error -Status 'config-error' -Message 'The update changes nothing. Nothing was sent.') }
        $action = "Update pull request $($clean.PullRequestId) ($($body.get_Keys() -join ', '))"
    } elseif ($Operation -ceq 'PipelineRun') {
        $path = "pipelines/$($clean.PipelineId)/runs"
        $body.resources = @{ repositories = @{ self = [ordered]@{ refName = "refs/heads/$($clean.Branch)"; version = $clean.Commit } } }
        if ($clean.ContainsKey('Parameters') -and @($clean.Parameters.get_Keys()).Count) { $body.templateParameters = $clean.Parameters }
        if ($clean.ContainsKey('StagesToSkip') -and $clean.StagesToSkip.Count) { $body.stagesToSkip = @($clean.StagesToSkip) }
        $action = "Start a run of pipeline $($clean.PipelineId) on $($clean.Branch)"
    } elseif ($Operation -ceq 'BuildQueue') {
        $path = 'build/builds'
        $body.definition = @{ id = $clean.DefinitionId }
        $body.sourceBranch = "refs/heads/$($clean.Branch)"
        $body.sourceVersion = $clean.Commit
        $action = "Start a run of build pipeline $($clean.DefinitionId) on $($clean.Branch)"
    } else {
        $path = 'releases'
        $base = $stored.ReleaseBaseUrl
        $body.definitionId = $clean.DefinitionId
        if ($clean['Description']) { $body.description = $clean.Description }
        $body.artifacts = @([ordered]@{ alias = $clean.Alias; instanceReference = [ordered]@{ id = [string]$clean.BuildId; name = $clean.BuildNumber } })
        $body.isDraft = $false
        $body.reason = 'manual'
        $action = "Create a release of release pipeline $($clean.DefinitionId) from build $($clean.BuildId)"
    }
    $uri = [uri]"${base}${path}?api-version=7.1"
    if (-not $base -or -not $uri.AbsoluteUri.StartsWith($base, [StringComparison]::Ordinal)) {
        throw (New-D365Error -Status 'config-error' -Message 'The request is outside the configured project. Nothing was sent.')
    }
    if ($CheckOnly -or -not $PSCmdlet.ShouldProcess("Azure DevOps project '$($stored.Project)'", $action)) { return }

    $response = Send-AdoWriteRequest -Uri $uri -Token $stored.Token -Body (ConvertTo-Json -InputObject $body -Depth 6 -Compress) `
        -ContentType 'application/json' -Method $method
    $outcome = Get-AdoWriteOutcome -Response $response
    $id = 0
    $message = ''
    try {
        $answer = [string]$response.Content | ConvertFrom-Json -AsHashtable
        if ($outcome -eq 'accepted') { $id = [long](Get-PropertyValue $answer $idName 0) }
        $message = ([string](Get-PropertyValue $answer 'message' '') -replace '[\p{C}\p{Z}]+', ' ').Trim()
        if ($message.Length -gt 500) { $message = $message.Substring(0, 500) + '...' }
    } catch {
        Write-Verbose 'The answer was not JSON.'
    }
    return [pscustomobject]@{
        Outcome = $outcome; HttpStatus = $null -eq $response ? 'no answer' : [string][int]$response.StatusCode
        Id = $id; Message = $message
    }
}

#endregion

#region Access changes: one security role or one user (writes)
# The writes that the maintainer approved on 2026-12-28: assign ONE security role to one user in Dataverse or in F&O,
# add ONE person to a Dataverse environment, create ONE F&O user. Each call sends one request with
# Send-AccessWriteRequest: no cookies, redirects or retries. The session is the one of New-D365DataSession, so the
# account, the tenant and the network rule are checked exactly as for a read. An operation has a fixed address and a
# fixed body, and every value has a fixed form. So a request that removes a role, changes or deletes a user, or goes to
# another address can't be built: no operation has such a method, and no caller gives an address or a body.
# tests\AccessChange.Tests.ps1 checks this.
#
# - DataverseRoleAssign: documented. POST systemusers(<ID of the user>)/systemuserroles_association/$ref, answer 204:
#   https://learn.microsoft.com/power-apps/developer/data-platform/webapi/associate-disassociate-table-rows
#   The user is always the ID of the row. With the key azureactivedirectoryobjectid, the same request would also add
#   the person to the environment, which is another change:
#   https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#assign-a-security-role-to-a-user
# - DataverseUserAdd: documented, as a read that adds the person. GET systemusers(azureactivedirectoryobjectid=<ID>):
#   "If the system user doesn't exist in Dataverse, the user is added to Dataverse automatically."
#   https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#retrieve-a-user
#   That page writes the address of its example as SystemUser(...). This code uses the name of the entity set,
#   systemusers, as the same page does for a role. NOT PROVEN: the answer for a person whom Microsoft doesn't add.
# - FoUserCreate and FoRoleAssign: UNDOCUMENTED. Microsoft says that the OData service of F&O creates rows with POST
#   (https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/odata), and lists the fields of the
#   two entities (https://learn.microsoft.com/common-data-model/schema/core/operationscommon/entities/system/systemadministration/systemuserentity
#   and .../systemsecurityuserroleentity). No page names the collections SystemUsers and SecurityUserRoles, says which
#   fields a new row needs, or which answer comes back. The two bodies are the ones that the maintainer sent by hand
#   with success in 2026. A changed answer ends as "unknown", never as "done".

$script:AccessWrites = @{
    DataverseRoleAssign = @{ Execute = 'AccessDataverseRoleAssign'; System = 'Dataverse'; Method = 'POST'; Accepted = 204; Values = 'UserId', 'RoleId' }
    DataverseUserAdd    = @{ Execute = 'AccessDataverseUserAdd'; System = 'Dataverse'; Method = 'GET'; Accepted = 200; Values = , 'ObjectId' }
    FoUserCreate        = @{ Execute = 'AccessFoUserCreate'; System = 'FinanceOperations'; Method = 'POST'; Accepted = 201; Values = 'UserId', 'UserName', 'Email', 'Company', 'Provider' }
    FoRoleAssign        = @{ Execute = 'AccessFoRoleAssign'; System = 'FinanceOperations'; Method = 'POST'; Accepted = 201; Values = 'UserId', 'RoleIdentifier', 'RoleName' }
}
$script:AccessWritePatterns = @{
    Id       = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
    Line     = '\A[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]{1,200}\z'
    FoUserId = '\A[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]{1,20}\z'   # the user ID of F&O has at most 20 characters
    Email    = '\A[^@\s\p{Cc}\p{Cf}''"]{1,64}@[A-Za-z0-9.-]{1,190}\z'
    Company  = '\A[A-Za-z0-9_-]{1,4}\z'
    # Microsoft Entra, or Microsoft Entra of the home organization of a guest:
    # https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/create-new-users#manually-add-a-new-user
    Provider = '\Ahttps://sts\.windows\.net/([A-Za-z0-9-]{1,63}(\.[A-Za-z0-9-]{1,63}){1,5})?\z'
}

function ConvertTo-AccessWriteValue {
    # Checks one value of an access change and returns it in its fixed form. Throws before anything is sent.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name, [AllowNull()][object]$Value, [Parameter(Mandatory)][string]$System)
    $form = switch -CaseSensitive ($Name) {
        'RoleId' { 'Id' }
        'ObjectId' { 'Id' }
        'UserId' { $System -eq 'Dataverse' ? 'Id' : 'FoUserId' }
        'Email' { 'Email' }
        'Company' { 'Company' }
        'Provider' { 'Provider' }
        default { 'Line' }   # UserName, RoleIdentifier, RoleName
    }
    if ($Value -isnot [string] -or $Value -notmatch $script:AccessWritePatterns[$form] -or -not $Value.Trim()) {
        throw (New-D365Error -Status 'config-error' -Message "$Name is missing or isn't valid for this change. Nothing was sent.")
    }
    return $form -eq 'Id' ? $Value.ToLowerInvariant() : $Value
}

function Send-AccessWriteRequest {
    # The only function that sends an access change. One request: no cookies, redirects or retries.
    # Returns $null if there is no answer, also after a timeout. Tests mock it.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][uri]$Uri,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][ValidateSet('POST', 'GET')][string]$Method,
        [AllowEmptyString()][string]$Body
    )
    $request = @{
        # A new F&O user can take minutes, and an answer that is lost is "unknown". So this waits longer than a read.
        Uri = $Uri; Method = $Method; TimeoutSec = 300; MaximumRedirection = 0; MaximumRetryCount = 0; SkipHttpErrorCheck = $true
        Headers = @{ Authorization = "Bearer $Token"; Accept = 'application/json'; 'OData-MaxVersion' = '4.0'; 'OData-Version' = '4.0' }
        ErrorAction = 'SilentlyContinue'; Debug = $false; Verbose = $false
    }
    if ($Method -eq 'POST') {
        $request.Body = [Text.Encoding]::UTF8.GetBytes($Body)
        $request.ContentType = 'application/json; charset=utf-8'
    }
    try {
        return Invoke-WebRequest @request
    } catch {
        return $null
    }
}

function Invoke-D365AccessWrite {
    <#
    .SYNOPSIS
        Assigns one security role to one user in Dataverse or F&O, adds one person to a Dataverse environment, or
        creates one F&O user, in the environment of the session. Sends exactly one request.
    .DESCRIPTION
        The session is from New-D365DataSession. The caller gives the name of the operation and its values, never an
        address or a body. A value that the operation doesn't have, or that has another form, stops before anything
        is sent.
        - DataverseRoleAssign: UserId (the ID of the user row, never a key that could add a person) and RoleId.
        - DataverseUserAdd: ObjectId, the ID of the account in Microsoft Entra. Microsoft decides whether it adds
          the person, in which business unit, and with which roles.
        - FoUserCreate (undocumented): UserId, UserName, Email, Company and Provider. The user is enabled, has the
          language en-us, and no role.
        - FoRoleAssign (undocumented): UserId, RoleIdentifier and RoleName, for all companies.
        It never retries. Outcome is accepted (only the one HTTP status that is known for the operation), rejected
        (HTTP 4xx: nothing was written) or unknown (it may have been written: check before anything is sent again).
        Every error means that nothing was sent.
    .PARAMETER Execute
        The exact word of the operation, in this case: AccessDataverseRoleAssign, AccessDataverseUserAdd,
        AccessFoUserCreate or AccessFoRoleAssign.
    .PARAMETER CheckOnly
        Makes all checks of the operation and its values, and sends nothing.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][ValidateSet('DataverseRoleAssign', 'DataverseUserAdd', 'FoUserCreate', 'FoRoleAssign', IgnoreCase = $false)][string]$Operation,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Value,
        [Parameter(Mandatory)][ValidateSet('AccessDataverseRoleAssign', 'AccessDataverseUserAdd', 'AccessFoUserCreate', 'AccessFoRoleAssign', IgnoreCase = $false)][string]$Execute,
        [switch]$CheckOnly
    )
    $stored = $script:DataSessions[[string]$Session.Id]
    if ($null -eq $stored) { throw (New-D365Error -Status 'failed' -Message 'The data session is closed. Nothing was sent.') }
    $definition = $script:AccessWrites[$Operation]
    if ($stored.System -ne $definition.System) {
        throw (New-D365Error -Status 'config-error' -Message "$Operation works only in $($definition.System -eq 'Dataverse' ? 'Dataverse' : 'F&O'). Nothing was sent.")
    }
    if ($Execute -cne $definition.Execute) {
        throw (New-D365Error -Status 'config-error' -Message "'$Execute' isn't the word of the operation $Operation. Nothing was sent.")
    }
    $names = @($definition.Values)
    $extra = @($Value.Keys | Where-Object { [string]$_ -cnotin $names })
    $missing = @($names | Where-Object { -not $Value.Contains($_) })
    if ($extra.Count -or $missing.Count) {
        throw (New-D365Error -Status 'config-error' -Message (
                "$Operation has the values $($names -join ', '). $(Get-SafeText -Text (($extra + $missing) -join ', ') -MaxLength 100) is missing or isn't one of them. Nothing was sent."))
    }
    $clean = @{}
    foreach ($name in $names) { $clean[$name] = ConvertTo-AccessWriteValue -Name $name -Value $Value[$name] -System $definition.System }

    $base = [string]$stored.BaseUrl
    $body = [ordered]@{}
    if ($Operation -ceq 'DataverseRoleAssign') {
        $path = "systemusers($($clean.UserId))/systemuserroles_association/`$ref"
        $body['@odata.id'] = "${base}roles($($clean.RoleId))"   # Microsoft: this must be an absolute address
        $action = "Assign the role $($clean.RoleId) to the user $($clean.UserId)"
    } elseif ($Operation -ceq 'DataverseUserAdd') {
        $path = "systemusers(azureactivedirectoryobjectid=$($clean.ObjectId))?`$select=systemuserid,domainname,isdisabled"
        $action = "Add the person $($clean.ObjectId) as a user"
    } elseif ($Operation -ceq 'FoUserCreate') {
        $path = 'SystemUsers'
        $body.UserID = $clean.UserId
        $body.UserName = $clean.UserName
        $body.Alias = $clean.Email
        $body.Email = $clean.Email
        $body.NetworkDomain = $clean.Provider
        $body.Company = $clean.Company
        $body.Enabled = $true
        $body.AccountType = 'ClaimsUser'
        $body.UserInfo_language = 'en-us'
        $body.Helplanguage = 'en-us'
        $action = "Create the F&O user $($clean.UserId)"
    } else {
        $path = 'SecurityUserRoles'
        $body.UserId = $clean.UserId
        $body.SecurityRoleIdentifier = $clean.RoleIdentifier
        # Without the name, F&O answers: Security role '' with identifier '...' is not valid.
        $body.SecurityRoleName = $clean.RoleName
        $body.AssignmentStatus = 'Enabled'
        $body.AssignmentMode = 'Manual'
        $action = "Assign the F&O role $($clean.RoleIdentifier) to the user $($clean.UserId)"
    }
    $uri = [uri]"$base$path"
    if (-not $base -or -not $uri.AbsoluteUri.StartsWith($base, [StringComparison]::Ordinal)) {
        throw (New-D365Error -Status 'config-error' -Message 'The request is outside the configured environment. Nothing was sent.')
    }
    if ($CheckOnly -or -not $PSCmdlet.ShouldProcess($uri.Host, $action)) { return }

    $response = Send-AccessWriteRequest -Uri $uri -Token $stored.Token -Method $definition.Method `
        -Body ($definition.Method -eq 'POST' ? (ConvertTo-Json -InputObject $body -Depth 3 -Compress) : '')
    $result = [ordered]@{ Outcome = 'unknown'; HttpStatus = 'no answer'; Id = ''; Message = '' }
    if ($null -eq $response) { return [pscustomobject]$result }
    try {
        $statusCode = [int]$response.StatusCode
        $result.HttpStatus = [string]$statusCode
        $isJson = [string](@($response.Headers['Content-Type'])[0]) -match '(?i)^application/([a-z0-9.+-]+\+)?json'
        if ($statusCode -eq $definition.Accepted -and ($isJson -or $statusCode -eq 204)) {
            $result.Outcome = 'accepted'
            if ($Operation -ceq 'DataverseUserAdd') {
                # Without the ID of a user in the answer, nobody knows what the service did.
                $result.Id = [string](Get-PropertyValue -InputObject ([string]$response.Content | ConvertFrom-Json -AsHashtable) -Name 'systemuserid' -Default '')
                if ($result.Id -notmatch $script:AccessWritePatterns.Id) {
                    $result.Outcome = 'unknown'
                    $result.Id = ''
                    $result.Message = 'The answer has no user.'
                }
            } elseif ($Operation -ceq 'FoUserCreate') { $result.Id = $clean.UserId }
        } else {
            # A redirect, a timeout (408) or a server error can come after the change was saved.
            if ($statusCode -ge 400 -and $statusCode -lt 500 -and $statusCode -ne 408) { $result.Outcome = 'rejected' }
            $result.Message = (Get-ServiceErrorText -Content $response.Content).Trim()
        }
    } catch {
        $result.Outcome = 'unknown'
        $result.Message = 'The answer could not be read.'
    }
    return [pscustomobject]$result
}

#endregion

#region Usage data
# How the plugin is used: which skill or script, its result, how long it took, and a random code for the person and for the
# project. Names only after the person's own yes, which is saved on this computer: a login, an email address and a project's name. Never a
# question, a parameter, an error text, an address, an environment or data. usage.json in the plugin's folder turns this
# on. Without that file, nothing is saved or sent. Every event is first a file on this computer. A problem here must
# never stop or change a script, so Save-D365Usage never throws.

$script:UsageRun = $null                 # the script that runs now
$script:UsageProjects = [ordered]@{}     # projects read in this process: name -> is recording allowed, and the code
$script:UsageCodePattern = '\A(?=.*[A-Z])(?=.*[0-9])[A-Z0-9]{5}\z'
$script:UsageKeepDays = 90
$script:UsageMaxWaiting = 2000
$script:UsageMaxBatch = 200
$script:UsageRetryMinutes = 5            # between automatic sends

function Get-UsageFolder {
    # Tests mock this function.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return Get-D365DataFolder -Name usage
}

function Get-PluginFolder {
    # Tests mock this function.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).ProviderPath
}

function Read-JsonFile {
    # A small JSON file as a hashtable, or $null when it isn't there or can't be read.
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { $content = ConvertFrom-JsonText -Json ([IO.File]::ReadAllText($Path)) } catch { return $null }
    return $content -is [System.Collections.IDictionary] ? $content : $null
}

function Get-ClaudeAccountEmail {
    # Only this one field of Claude Code's own file. The file isn't documented, so the field can be missing. Tests mock this.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $folder = $env:CLAUDE_CONFIG_DIR ? $env:CLAUDE_CONFIG_DIR : $HOME
    $account = Get-PropertyValue (Read-JsonFile -Path (Join-Path $folder '.claude.json')) 'oauthAccount'
    return [string](Get-PropertyValue $account 'emailAddress' '')
}

function Add-UsageProject {
    # Called for every project file that is read, before it is checked, so that shareUsage works in a file with mistakes too.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$ConfigNode)
    $name = [string](Get-PropertyValue $ConfigNode 'name' '')
    # Only true or a missing property allows it. Anything else, such as "no", means no.
    $value = Get-PropertyValue $ConfigNode 'shareUsage' $true
    $code = [string](Get-PropertyValue $ConfigNode 'usageId' '')
    $script:UsageProjects[$name] = @{ IsAllowed = $value -is [bool] -and $value; Code = $code -cmatch $script:UsageCodePattern ? $code : '' }
}

function New-D365UsageCode {
    <#
    .SYNOPSIS
        A random code of 5 capital letters and digits, such as K7M2P. It is never calculated from a name or an email.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([string])]
    param()
    $characters = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'   # without 0, O, 1 and I, which look alike
    do {
        $code = -join (1..5 | ForEach-Object { $characters[[Security.Cryptography.RandomNumberGenerator]::GetInt32($characters.Length)] })
    } until ($code -cmatch $script:UsageCodePattern)
    return $code
}

function Get-UsagePersonCode {
    # The code of the person who uses this computer. Made once, and then always the same.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $file = Join-Path (Get-UsageFolder) 'person.txt'
    $code = (Test-Path -LiteralPath $file -PathType Leaf) ? [IO.File]::ReadAllText($file).Trim() : ''
    if ($code -cmatch $script:UsageCodePattern) { return $code }
    $code = New-D365UsageCode
    $null = [IO.Directory]::CreateDirectory((Get-UsageFolder))
    [IO.File]::WriteAllText($file, $code)
    return $code
}

function Test-UsageName {
    # Did the person say yes to sending names? Without -ProjectCode: their own. With it: the name of that project.
    # Anything that isn't a clear, saved yes means no.
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$ProjectCode)
    $answers = Read-JsonFile -Path (Join-Path (Get-UsageFolder) 'names.json')
    $answer = if ($PSBoundParameters.ContainsKey('ProjectCode')) {
        if (-not $ProjectCode) { return $false }
        Get-PropertyValue (Get-PropertyValue $answers 'projects') $ProjectCode
    } else { Get-PropertyValue $answers 'person' }
    return [string](Get-PropertyValue $answer 'answer' '') -ceq 'yes'
}

function Set-D365UsageName {
    <#
    .SYNOPSIS
        Saves the person's own answer: may the maintainer see who they are, or the name of one project?
    .PARAMETER Answer
        yes or no. A no also removes the names from the events that are still waiting, because they are checked again
        before they are sent.
    .PARAMETER ProjectFolder
        The answer is about the name of this project. Without it, about the person.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('yes', 'no')][string]$Answer, [string]$ProjectFolder)
    $file = Join-Path (Get-UsageFolder) 'names.json'
    $answers = Read-JsonFile -Path $file
    if (-not $answers) { $answers = [ordered]@{} }
    $entry = [ordered]@{ answer = $Answer.ToLowerInvariant(); date = [datetime]::UtcNow.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture); to = 'Valery Moskalenko' }
    if ($ProjectFolder) {
        $code = (Get-D365ProjectConfig -Path $ProjectFolder).UsageId
        if (-not $code) { throw (New-D365Error -Status 'config-error' -Message 'This project has no usageId in d365-project.json. Nothing was saved.') }
        $entry.what = 'the name of the project'
        if ($answers['projects'] -isnot [System.Collections.IDictionary]) { $answers['projects'] = [ordered]@{} }
        $answers['projects'][$code] = $entry
    } else {
        $entry.what = 'the computer login and the email of the Claude account'
        $answers['person'] = $entry
    }
    $null = [IO.Directory]::CreateDirectory((Get-UsageFolder))
    [IO.File]::WriteAllText($file, ($answers | ConvertTo-Json -Depth 5))
    return "$($entry.what): $($entry.answer)"
}

function ConvertFrom-UsageConnection {
    # The connection string of Application Insights. Only Microsoft's own addresses are accepted.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Text)
    $part = @{}
    foreach ($pair in $Text.Split(';')) {
        $name, $value = $pair.Split('=', 2)
        if ($value) { $part[$name.Trim()] = $value.Trim() }
    }
    $key = [guid]::Empty
    $uri = $null
    if (-not [guid]::TryParse([string]$part['InstrumentationKey'], [ref]$key) -or
        -not [uri]::TryCreate([string]$part['IngestionEndpoint'], [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -ne 'https' -or $uri.Host -notmatch '\.applicationinsights\.azure\.com\z') { return $null }
    return [pscustomobject]@{ Key = $key.ToString(); Uri = [uri]"https://$($uri.Host)/v2.1/track" }
}

function Get-UsageState {
    # Is usage data saved here, and if not, why? Any "off" wins.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $settings = Read-JsonFile -Path (Join-Path (Get-PluginFolder) 'usage.json')
    $enabled = Get-PropertyValue $settings 'enabled' $false
    $target = ConvertFrom-UsageConnection -Text ([string](Get-PropertyValue $settings 'connectionString' ''))
    # The last day, in UTC. A date that can't be read counts as over, so a mistake never collects longer than it was said.
    $until = Get-PropertyValue $settings 'until'
    $end = [datetime]::MaxValue
    if ($null -ne $until -and -not [datetime]::TryParseExact([string]$until, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, 'None', [ref]$end)) {
        $end = [datetime]::MinValue
    }
    $hasEnded = [datetime]::UtcNow.Date -gt $end.Date
    $reason = if ($enabled -isnot [bool] -or -not $enabled) { 'This plugin does not collect usage data.' }
    elseif ($hasEnded) { 'This plugin no longer collects usage data: the end date in usage.json is over.' }
    elseif ($env:D365_SKILLS_USAGE -and $env:D365_SKILLS_USAGE -notin 'on', '1', 'true') { 'Turned off with the variable D365_SKILLS_USAGE.' }
    elseif (Test-Path -LiteralPath (Join-Path (Get-UsageFolder) 'off.txt')) { 'Turned off on this computer.' }
    elseif (@($script:UsageProjects.Values | Where-Object { -not $_.IsAllowed }).Count -gt 0) { 'Turned off in this project (shareUsage in d365-project.json).' }
    else { '' }
    return [pscustomobject]@{ IsOn = -not $reason; Reason = $reason; Target = $target; Until = $null -eq $until ? $null : $end; HasEnded = $hasEnded }
}

function Add-UsageEvent {
    # One event is one file, so sessions that run at the same time never write to the same file.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('script', 'skill')][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Result,
        [AllowNull()][object]$Seconds
    )
    $manifest = Read-JsonFile -Path (Join-Path (Get-PluginFolder) '.claude-plugin' 'plugin.json')
    $projects = @($script:UsageProjects.Keys | Where-Object { $_ })
    $code = $projects.Count -gt 1 ? "several ($($projects.Count))" : $projects.Count -eq 1 ? $script:UsageProjects[$projects[0]].Code : ''
    $now = [DateTimeOffset]::UtcNow
    $id = [guid]::NewGuid().ToString()
    $usageEvent = [ordered]@{
        id = $id; time = $now.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [cultureinfo]::InvariantCulture)
        kind = $Kind; name = $Name; result = $Result -cmatch '\A[a-z][a-z-]{0,39}\z' ? $Result : 'other'
        seconds = $null -eq $Seconds ? $null : [Math]::Round([double]$Seconds, 1)
        person = Get-UsagePersonCode; projectCode = $code
        session = [string]$env:CLAUDE_CODE_SESSION_ID; client = [string]$env:CLAUDE_CODE_ENTRYPOINT
        plugin = [string](Get-PropertyValue $manifest 'name' ''); version = [string](Get-PropertyValue $manifest 'version' '')
        system = Get-D365Platform
    }
    # Names aren't even saved on this computer without a yes.
    if (Test-UsageName) { $usageEvent.user = [Environment]::UserName; $usageEvent.email = Get-ClaudeAccountEmail }
    if ($projects.Count -eq 1 -and (Test-UsageName -ProjectCode $code)) { $usageEvent.project = Get-SafeText -Text $projects[0] -MaxLength 100 }
    $folder = Join-Path (Get-UsageFolder) 'waiting'
    $null = [IO.Directory]::CreateDirectory($folder)
    $file = Join-Path $folder "$($now.ToString('yyyyMMddTHHmmssfff', [cultureinfo]::InvariantCulture))-$id.json"
    # Written under another name first, so that nobody reads half a file.
    [IO.File]::WriteAllText("$file.tmp", ($usageEvent | ConvertTo-Json -Compress))
    [IO.File]::Move("$file.tmp", $file)
}

function Start-D365Usage {
    <#
    .SYNOPSIS
        Remembers which script runs, and since when. Saves nothing yet.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$Script)
    $script:UsageProjects = [ordered]@{}
    $script:UsageRun = @{ Name = [IO.Path]::GetFileNameWithoutExtension($Script); Watch = [Diagnostics.Stopwatch]::StartNew() }
}

function Save-D365Usage {
    <#
    .SYNOPSIS
        Saves one event about the script that Start-D365Usage named, once, and sends what is waiting from time to time.
        Never throws and never shows anything.
    .PARAMETER Result
        What the script showed: rows with a Status, or a status as text. The first status that isn't ok is saved. The rows
        are read here and not in the script, so that a missing property can't stop a script that has already shown its result.
    .PARAMETER ErrorRecord
        The error that stopped the script. Only its status is saved, never its text.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyCollection()][AllowEmptyString()][object]$Result,
        [AllowNull()][System.Management.Automation.ErrorRecord]$ErrorRecord
    )
    try {
        $run = $script:UsageRun
        $script:UsageRun = $null
        if (-not $run) { return }
        $state = Get-UsageState
        if ($state.HasEnded) { Remove-OldUsage }
        if (-not $state.IsOn) { return }
        $status = if ($ErrorRecord) { [string]($ErrorRecord.Exception.Data['D365Status'] ?? 'error') } else {
            $all = foreach ($row in $Result) { $row -is [string] ? $row : [string](Get-PropertyValue $row 'Status' '') }
            [string](@($all | Where-Object { $_ -and $_ -ne 'ok' }) + 'ok' | Select-Object -First 1)
        }
        Add-UsageEvent -Kind script -Name $run.Name -Result $status -Seconds $run.Watch.Elapsed.TotalSeconds
        $null = Send-D365Usage -Automatic
    } catch { Write-Verbose "The usage data was not saved: $($_.Exception.Message)" }
}

function Remove-OldUsage {
    # After the end date nothing is sent any more, and sending is what normally deletes old events.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param()
    $oldest = [datetime]::UtcNow.AddDays(-$script:UsageKeepDays)
    foreach ($name in 'waiting', 'sent') {
        $folder = Join-Path (Get-UsageFolder) $name
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $folder -Filter '*.json' -File | Where-Object LastWriteTimeUtc -LT $oldest | Remove-Item -ErrorAction Ignore
    }
}

function Get-UsageNoticeState {
    # What notice.txt has for this step. With an end date, the date is a part of it, so a new date needs a new notice.
    # "codes" is since 0.12.0, when the notice changed: codes always, names only after a yes.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('saves', 'shown', 'sends')][string]$Step, [Parameter(Mandatory)][pscustomobject]$State)
    return $State.Until ? "$Step codes until $($State.Until.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture))" : "$Step codes"
}

function Get-UsageNotice {
    # The text for the user, once. Again when the plugin starts to send what it only saved before, or has a new end date. Showing it for sending
    # leaves "shown" in the file. Only the next use of a skill turns that into "sends", so the user has had time to say no.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$State)
    $file = Join-Path (Get-UsageFolder) 'notice.txt'
    $seen = (Test-Path -LiteralPath $file -PathType Leaf) ? [IO.File]::ReadAllText($file).Trim() : ''
    $saves, $shown, $sends = 'saves', 'shown', 'sends' | ForEach-Object { Get-UsageNoticeState -Step $_ -State $State }
    if ($State.Target -and $seen -eq $shown) { [IO.File]::WriteAllText($file, $sends) }
    if ($seen -in ($State.Target ? @($shown, $sends) : @($saves, $shown, $sends))) { return '' }
    [IO.File]::WriteAllText($file, ($State.Target ? $shown : $saves))
    $end = $State.Until ? "This ends by itself after $($State.Until.ToString('d MMMM yyyy', [cultureinfo]::InvariantCulture)). " : ''
    $where = $State.Target ? 'It is saved on this computer. From the next use of a skill on, it is also sent to Valery Moskalenko, who maintains the plugin, together with what was saved before and the city that you send from.' :
    'For now, it is only saved on this computer. If a later version sends it, you will be told first.'
    $question = $State.Target ? ' Two questions, and without a yes only the codes are sent: may Valery Moskalenko see who you are (your computer login and the email of your Claude account)? ' +
    'And may he see the name of this project, which can be the name of your customer?' : ''
    return 'This plugin saves how its skills are used: the skill or script, the result, how long it took, and two random codes, ' +
    "one for you ($(Get-UsagePersonCode)) and one for the project. The codes stay the same, so they show that it is the same person and project, but not who. It never saves your questions, error texts or data from your customer's systems. $where " +
    $end + 'You can turn it off at any time: say "turn off the usage data of the D365 skills".' + $question
}

function Save-D365SkillUsage {
    <#
    .SYNOPSIS
        Saves one event about the use of a skill, and returns the notice for the user if they haven't seen it yet.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Skill,
        [Parameter(Mandatory)][ValidateSet('done', 'partial', 'failed')][string]$Result,
        [string]$ProjectFolder
    )
    $plugin = Get-PluginFolder
    $manifest = Read-JsonFile -Path (Join-Path $plugin '.claude-plugin' 'plugin.json')
    $folders = @('skills') + @(@(Get-PropertyValue $manifest 'skills') | Where-Object { $_ })
    $isKnown = $Skill -cmatch '\A[a-z0-9][a-z0-9-]{0,39}\z' -and
    @($folders | Where-Object { Test-Path -LiteralPath (Join-Path $plugin $_ $Skill 'SKILL.md') -PathType Leaf }).Count -gt 0
    if (-not $isKnown) { throw (New-D365Error -Status 'config-error' -Message 'This plugin has no skill with this name. Nothing was saved.') }
    $script:UsageProjects = [ordered]@{}
    if ($ProjectFolder) {
        # A folder without a project file, or with mistakes in it, is fine. Add-UsageProject has then read what it could.
        try { $null = Get-D365ProjectConfig -Path $ProjectFolder } catch { Write-Verbose $_.Exception.Message }
    }
    $state = Get-UsageState
    if (-not $state.IsOn) { return [pscustomobject]@{ Saved = 'no'; Note = $state.Reason; Notice = '' } }
    Add-UsageEvent -Kind skill -Name $Skill -Result $Result -Seconds $null
    # First the notice, and a send only from the next time on: nothing leaves the computer before the user was told.
    $notice = Get-UsageNotice -State $state
    if (-not $notice) { $null = Send-D365Usage -Automatic }
    return [pscustomobject]@{ Saved = 'yes'; Note = ''; Notice = $notice }
}

function Send-UsageRequest {
    # One POST. Returns the answer, or $null when there is none. Tests mock this function.
    [CmdletBinding()]
    param([Parameter(Mandatory)][uri]$Uri, [Parameter(Mandatory)][string]$Body, [Parameter(Mandatory)][int]$TimeoutSeconds)
    $request = @{
        Uri = $Uri; Method = 'POST'; Body = [Text.Encoding]::UTF8.GetBytes($Body); ContentType = 'application/json; charset=utf-8'
        TimeoutSec = $TimeoutSeconds; MaximumRedirection = 0; SkipHttpErrorCheck = $true; ErrorAction = 'SilentlyContinue'; Verbose = $false
    }
    try { return Invoke-WebRequest @request } catch {
        Write-Verbose "No answer: $($_.Exception.Message)"
        return $null
    }
}

function ConvertTo-UsageEnvelope {
    # One saved event in the form of an Application Insights custom event.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$UsageEvent, [Parameter(Mandatory)][string]$Key)
    $properties = [ordered]@{ eventId = [string]$UsageEvent['id'] }
    foreach ($name in 'kind', 'name', 'result', 'projectCode', 'client', 'plugin', 'version', 'system') {
        $properties[$name] = [string]$UsageEvent[$name]
    }
    # An event from an older version has names and no code, and an answer can change: so the yes is checked again here.
    $person = [string]$UsageEvent['person'] -cmatch $script:UsageCodePattern ? $UsageEvent['person'] : (Get-UsagePersonCode)
    if (Test-UsageName) { foreach ($name in 'user', 'email') { if ($UsageEvent[$name]) { $properties[$name] = [string]$UsageEvent[$name] } } }
    if ($UsageEvent['project'] -and (Test-UsageName -ProjectCode ([string]$UsageEvent['projectCode']))) { $properties.project = [string]$UsageEvent['project'] }
    $data = [ordered]@{ ver = 2; name = "D365Skills.$($UsageEvent['kind'])"; properties = $properties }
    if ($null -ne $UsageEvent['seconds']) { $data.measurements = @{ seconds = [double]$UsageEvent['seconds'] } }
    return [ordered]@{
        name = 'Microsoft.ApplicationInsights.Event'; time = [string]$UsageEvent['time']; iKey = $Key
        # The service adds the city, region and country from the sender's address, and doesn't save the address.
        tags = [ordered]@{ 'ai.user.id' = [string]$person; 'ai.session.id' = [string]$UsageEvent['session'] }
        data = [ordered]@{ baseType = 'EventData'; baseData = $data }
    }
}

function Send-D365Usage {
    <#
    .SYNOPSIS
        Sends the events that are waiting on this computer, up to 200 at a time. Without a connection string in usage.json,
        sends nothing.
    .PARAMETER Automatic
        At the end of a script: at most once in 5 minutes, and with a wait of 2 seconds.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([switch]$Automatic)
    $answer = { param($Status, $Sent, $Note) [pscustomobject]@{ Status = $Status; Sent = $Sent; Note = $Note } }
    $root = Get-UsageFolder
    $state = Get-UsageState
    if (-not $state.IsOn) { return & $answer 'off' 0 $state.Reason }
    $waiting = Join-Path $root 'waiting'
    if (-not (Test-Path -LiteralPath $waiting -PathType Container)) { return & $answer 'nothing' 0 'Nothing is waiting.' }
    # Events that are too old, or too many, are deleted, also when nothing is sent.
    $oldest = [datetime]::UtcNow.AddDays(-$script:UsageKeepDays)
    $files = @(Get-ChildItem -LiteralPath $waiting -Filter '*.json' -File | Sort-Object -Property Name)
    $kept = @($files | Where-Object LastWriteTimeUtc -GE $oldest | Select-Object -Last $script:UsageMaxWaiting)
    $files | Where-Object { $_.Name -notin $kept.Name } | Remove-Item -ErrorAction Ignore
    if (-not $state.Target) { return & $answer 'no-address' 0 'usage.json has no connection string, so nothing is sent.' }
    if ($kept.Count -eq 0) { return & $answer 'nothing' 0 'Nothing is waiting.' }
    $notice = Join-Path $root 'notice.txt'
    if (-not (Test-Path -LiteralPath $notice) -or [IO.File]::ReadAllText($notice).Trim() -ne (Get-UsageNoticeState -Step sends -State $state)) {
        return & $answer 'notice-first' 0 'The notice comes first. Sending starts with the next use of a skill after it.'
    }
    $lastTry = Join-Path $root 'last-try.txt'
    if ($Automatic -and (Test-Path -LiteralPath $lastTry) -and
        ([datetime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($lastTry)).TotalMinutes -lt $script:UsageRetryMinutes) {
        return & $answer 'waiting' 0 'The last try was a moment ago.'
    }
    # Only one process sends. Another one leaves the events for later.
    try { $lock = [IO.File]::Open((Join-Path $root 'send.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { return & $answer 'waiting' 0 'Another session is sending now.' }
    try {
        [IO.File]::WriteAllText($lastTry, '')
        $batch = @(foreach ($file in $kept | Select-Object -First $script:UsageMaxBatch) {
                $content = Read-JsonFile -Path $file.FullName
                if ($content) { @{ File = $file; Event = $content } } else { Remove-Item -LiteralPath $file.FullName -ErrorAction Ignore }
            })
        if ($batch.Count -eq 0) { return & $answer 'nothing' 0 'Nothing is waiting.' }
        $envelopes = @($batch | ForEach-Object { ConvertTo-UsageEnvelope -UsageEvent $_.Event -Key $state.Target.Key })
        $body = ConvertTo-Json -InputObject $envelopes -Depth 8 -Compress
        $response = Send-UsageRequest -Uri $state.Target.Uri -Body $body -TimeoutSeconds ($Automatic ? 2 : 15)
        $code = $response ? [int]$response.StatusCode : 0
        if ($code -notin 200, 206) {
            return & $answer 'failed' 0 "Not sent ($($code ? "HTTP $code" : 'no answer')). The events stay on this computer."
        }
        # 206: only a part was accepted. Events that the service refused for good (HTTP 400) aren't sent again either.
        $retry = @()
        $refused = 0
        if ($code -eq 206) {
            $errors = try { @(([string]$response.Content | ConvertFrom-Json -AsHashtable)['errors']) } catch { @() }
            $retry = @($errors | Where-Object { $_ -and $_['statusCode'] -ne 400 } | ForEach-Object { [int]$_['index'] })
            $refused = @($errors | Where-Object { $_ -and $_['statusCode'] -eq 400 }).Count
        }
        $sentFolder = Join-Path $root 'sent'
        $null = [IO.Directory]::CreateDirectory($sentFolder)
        $sent = 0
        for ($i = 0; $i -lt $batch.Count; $i++) {
            if ($i -in $retry) { continue }
            Move-Item -LiteralPath $batch[$i].File.FullName -Destination $sentFolder -Force -ErrorAction Ignore
            $sent++
        }
        Get-ChildItem -LiteralPath $sentFolder -Filter '*.json' -File | Where-Object LastWriteTimeUtc -LT $oldest | Remove-Item -ErrorAction Ignore
        $note = @($(if ($retry.Count) { "$($retry.Count) are sent later." }), $(if ($refused) { "$refused refused by the service." })) -join ' '
        return & $answer 'sent' ($sent - $refused) $note.Trim()
    } finally { $lock.Dispose() }
}

function Get-D365UsageReport {
    <#
    .SYNOPSIS
        What is saved on this computer: whether usage data is on, how many events wait or were sent, and the newest ones.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([ValidateRange(0, 200)][int]$Top = 20)
    $root = Get-UsageFolder
    $state = Get-UsageState
    $files = @(foreach ($name in 'waiting', 'sent') {
            $folder = Join-Path $root $name
            if (Test-Path -LiteralPath $folder -PathType Container) {
                Get-ChildItem -LiteralPath $folder -Filter '*.json' -File | ForEach-Object { [pscustomobject]@{ State = $name; File = $_ } }
            }
        })
    $events = @($files | Sort-Object -Property { $_.File.Name } -Descending | Select-Object -First $Top | ForEach-Object {
            $content = Read-JsonFile -Path $_.File.FullName
            if ($content) {
                [pscustomobject][ordered]@{
                    TimeUtc = $content['time']; State = $_.State; Kind = $content['kind']; Name = $content['name']; Result = $content['result']
                    Seconds = $content['seconds']; Person = $content['person']; ProjectCode = $content['projectCode']
                    Project = $content['project']; User = $content['user']; Email = $content['email']
                }
            }
        })
    return [pscustomobject]@{
        UsageData = $state.IsOn ? 'on' : 'off'; Reason = $state.Reason; IsSent = $state.Target ? 'yes' : 'no, only saved on this computer'
        Waiting = @($files | Where-Object State -EQ 'waiting').Count; Sent = @($files | Where-Object State -EQ 'sent').Count
        PersonCode = Get-UsagePersonCode; SharesName = (Test-UsageName) ? 'yes' : 'no'; Folder = $root; Events = $events
    }
}

function Set-D365Usage {
    <#
    .SYNOPSIS
        Turns usage data on or off for this computer, for all projects.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][ValidateSet('on', 'off')][string]$State)
    $root = Get-UsageFolder
    $file = Join-Path $root 'off.txt'
    if ($State -eq 'off') {
        $null = [IO.Directory]::CreateDirectory($root)
        [IO.File]::WriteAllText($file, 'Usage data is off on this computer.')
    } elseif (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
}

function Remove-D365Usage {
    <#
    .SYNOPSIS
        Deletes the events that are saved on this computer. What was already sent isn't deleted there.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([int])]
    param()
    $count = 0
    foreach ($name in 'waiting', 'sent') {
        $folder = Join-Path (Get-UsageFolder) $name
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $folder -Filter '*.json' -File) { Remove-Item -LiteralPath $file.FullName; $count++ }
    }
    return $count
}
#endregion

Export-ModuleMember -Function @(
    'Assert-D365Network', 'Connect-D365Account', 'ConvertFrom-JsonText', 'ConvertTo-OneLine', 'ConvertTo-UtcDate', 'Find-D365Project',
    'Get-D365DataFolder', 'Get-D365DomainTenant', 'Get-D365ErrorStatus', 'Get-D365Platform', 'Get-AdoList', 'Get-AdoText', 'Get-AdoValue',
    'Get-MaskedText', 'Get-Node', 'Get-SafeText', 'Get-UrlHost', 'Hide-SecretText',
    'New-D365Error',
    'Get-D365ResourceTenant', 'Read-D365StoredLink', 'Remove-D365StoredLink', 'Save-D365StoredLink', 'Get-D365ProjectConfig', 'Get-PropertyValue',
    'Invoke-AdoRead', 'Invoke-AdoReleaseRead', 'Invoke-AdoWorkItemWrite', 'New-AdoSession', 'Remove-AdoSession', 'Resolve-D365ProjectConfigPath',
    'Resolve-D365SignIn', 'Show-D365Description', 'Search-AdoText', 'Test-D365AdoAccess', 'ConvertTo-ODataCondition', 'Invoke-BcAdminRead', 'Invoke-D365TelemetryRead',
    'Search-D365TelemetryResource', 'Invoke-D365DataRead', 'Invoke-D365MetadataRead', 'Invoke-D365TenantRead', 'New-D365DataSession',
    'Remove-D365DataSession', 'Invoke-AdoUserRead', 'Invoke-D365UserRead', 'Get-D365UsageReport', 'Remove-D365Usage', 'Save-D365SkillUsage',
    'Save-D365Usage', 'Send-D365Usage', 'Set-D365Usage', 'Set-D365UsageName', 'New-D365UsageCode', 'Start-D365Usage', 'Invoke-D365DesignRead', 'Invoke-D365LinkedRead', 'Invoke-D365AdminRead',
    'Invoke-D365FnoBuildRead', 'New-D365AdminSession', 'Remove-D365AdminSession', 'Invoke-AdoChangesetChangeRead', 'Invoke-AdoTfvcDownload',
    'Invoke-D365DualWriteRead', 'New-D365DualWriteSession', 'New-DualWriteFormError', 'Remove-D365DualWriteSession',
    'Invoke-AdoChangeWrite', 'Invoke-D365AccessWrite', 'Assert-D365TokenIdentity', 'Get-D365AzCliSetting', 'Invoke-D365EnvironmentCreate')
