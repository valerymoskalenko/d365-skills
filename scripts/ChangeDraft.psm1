#Requires -Version 7.4
<#
    ChangeDraft - the shared base for the writes of this plugin. It knows no service: the module of each write gives
    it the functions that read and send. Import D365Skills.psm1 first.

    1. Claude writes a draft file (JSON). Read-ChangeDraftInput reads it and refuses properties that the write
       doesn't have.
    2. The preview of the write only reads. It saves the draft with Save-ChangeDraft: the target (where and as whom),
       the content (what is sent) and the state (what the preview read and showed). The file name is the SHA-256
       hash of the file.
    3. The execute command names only the hash and the exact word of that operation. Complete-ChangeDraft reads the
       file once, checks the hash, reads the state again and compares it with the state of the preview, marks the
       draft as sent, sends one request, and reads the result back.
    4. A draft is sent once: Lock-ChangeDraft renames the file before the request, and only one process can do that.

    Status of Complete-ChangeDraft: done, rejected (the service refused it: nothing was written) or unknown (no
    clear answer: it may have been written, never send it again). Before the request it throws, and nothing was
    sent: draft-error, state-changed, duplicate, or the status of a failed read.

    The work item writes (AdoDraft.psm1) were built first and have the same steps in their own code.
    JSON is read with System.Text.Json: ConvertFrom-Json would turn text such as "2026-12-03T10:00:00" into a date,
    and it would silently keep only one of two properties with the same name.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Schema = 1
$script:StoredKeys = @('schema', 'kind', 'operation', 'projectFolder', 'target', 'content', 'state')
$script:NamePattern = '\A[A-Za-z][A-Za-z0-9]{0,39}\z'

function ConvertFrom-ChangeJsonElement {
    # Strings stay strings. Numbers must be whole numbers. A property name used twice is an error.
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Text.Json.JsonElement]$Element)
    switch ($Element.ValueKind) {
        'Object' {
            $result = [ordered]@{}
            foreach ($property in $Element.EnumerateObject()) {
                if ($result.Contains($property.Name)) { throw "The property '$($property.Name)' is there twice." }
                $result[$property.Name] = ConvertFrom-ChangeJsonElement -Element $property.Value
            }
            return $result
        }
        'Array' { return , @(foreach ($item in $Element.EnumerateArray()) { ConvertFrom-ChangeJsonElement -Element $item }) }
        'String' { return $Element.GetString() }
        'Number' {
            $number = [long]0
            if (-not $Element.TryGetInt64([ref]$number)) { throw "'$($Element.GetRawText())' isn't a whole number." }
            return $number
        }
        'True' { return $true }
        'False' { return $false }
        'Null' { return $null }
        default { throw "Unexpected JSON value: $($Element.ValueKind)." }
    }
}

function ConvertFrom-ChangeJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)
    try {
        $document = [System.Text.Json.JsonDocument]::Parse($Json)
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message 'The draft is not valid JSON. Nothing was sent.')
    }
    try {
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'The draft must be one JSON object.' }
        return ConvertFrom-ChangeJsonElement -Element $document.RootElement
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "$($_.Exception.Message) Nothing was sent.")
    } finally {
        $document.Dispose()
    }
}

function Test-ChangeDraftText {
    <#
    .SYNOPSIS
        Checks one text value of a draft and returns it with Windows line ends replaced. Sends nothing.
    .DESCRIPTION
        Refuses control characters and characters that hide or reorder text: they could make the preview show
        something else than what is sent. Refuses a mention (@<...>), which notifies a person.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][object]$Value,
        [Parameter(Mandatory)][int]$MaxLength,
        [switch]$Required,
        [switch]$SingleLine
    )
    if ($null -eq $Value) { $Value = '' }
    if ($Value -isnot [string]) { throw "'$Name' must be text." }
    $text = $Value.Replace("`r`n", "`n")
    if ($SingleLine) { $text = $text.Trim() }
    if ($Required -and -not $text.Trim()) { throw "'$Name' is empty." }
    if ($text.Length -gt $MaxLength) { throw "'$Name' has $($text.Length) characters. The limit is $MaxLength." }
    if ($SingleLine -and $text -match '[\n\t]') { throw "'$Name' must be one line, without a tab." }
    # \uDB40 starts the invisible tag characters and variation selectors above U+E0000.
    if ($text -match '[\p{Cc}-[\n\t]]|[\p{Cf}\p{Zl}\p{Zp}]|\uDB40') {
        throw "'$Name' has control or invisible characters. Remove them."
    }
    if ($text -match '(?i)@<|data-vss-mention') {
        throw "'$Name' has a mention (@<...>). The plugin doesn't write mentions. Write the name as plain text."
    }
    return $text
}

function Read-ChangeDraftInput {
    <#
    .SYNOPSIS
        Reads a draft file that Claude wrote, and refuses an operation or a property that isn't in -Keys. Sends nothing.
    .PARAMETER Keys
        The properties of each operation, for example @{ start = 'operation', 'map' }.
    .EXAMPLE
        Read-ChangeDraftInput -Path 'C:\Temp\draft.json' -Keys @{ start = 'operation', 'map' }
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][System.Collections.IDictionary]$Keys)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw (New-D365Error -Status 'draft-error' -Message "The draft file was not found: $Path. Nothing was sent.")
    }
    $draft = ConvertFrom-ChangeJson -Json ([string](Get-Content -LiteralPath $Path -Raw -Encoding utf8))
    $operation = $draft['operation']
    $names = @($Keys.Keys | Sort-Object)
    if ($operation -isnot [string] -or $operation -cnotin $names) {
        throw (New-D365Error -Status 'draft-error' -Message "'operation' must be one of: $($names -join ', '). Nothing was sent.")
    }
    $allowed = @($Keys[$operation])
    # get_Keys(): with a property named "Keys" in the draft, .Keys would be the value of that property.
    $unknown = @($draft.get_Keys() | Where-Object { $_ -cnotin $allowed })
    if ($unknown.Count -gt 0) {
        throw (New-D365Error -Status 'draft-error' -Message (
                "The draft has properties that the plugin doesn't write: $(Get-SafeText -Text ($unknown -join ', ') -MaxLength 200). " +
                "Allowed for '$operation': $($allowed -join ', '). Nothing was sent."))
    }
    return $draft
}

function Get-ChangeHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-ChangeTextHash {
    <#
    .SYNOPSIS
        The SHA-256 hash of a text, for a state value that is too long to save and show, such as a description.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return Get-ChangeHash -Bytes ([Text.UTF8Encoding]::new($false).GetBytes($Text))
}

function Save-ChangeDraft {
    <#
    .SYNOPSIS
        Saves a checked draft, and returns the SHA-256 hash that names the file.
    .DESCRIPTION
        The hash covers the kind of write, the operation, the project folder, the target (where and as whom), the
        content (what is sent) and the state (what the preview read and showed, as text).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z][A-Za-z0-9]{0,39}\z')][string]$Kind,
        [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z][A-Za-z0-9]{0,39}\z')][string]$Operation,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Target,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Content,
        [Parameter(Mandatory)][System.Collections.IDictionary]$State,
        [Parameter(Mandatory)][string]$Folder
    )
    $stored = [ordered]@{
        schema = $script:Schema; kind = $Kind; operation = $Operation; projectFolder = [IO.Path]::GetFullPath($ProjectFolder)
        target = [ordered]@{}; content = $Content; state = [ordered]@{}
    }
    foreach ($name in $Target.Keys) { $stored.target[[string]$name] = [string]$Target[$name] }
    foreach ($name in $State.Keys) { $stored.state[[string]$name] = [string]$State[$name] }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($stored | ConvertTo-Json -Depth 6).Replace("`r`n", "`n"))
    $hash = Get-ChangeHash -Bytes $bytes
    if ($PSCmdlet.ShouldProcess($Folder, "Save draft $hash")) {
        $null = New-Item -ItemType Directory -Path $Folder -Force
        [IO.File]::WriteAllBytes((Join-Path $Folder "$hash.json"), $bytes)
    }
    return $hash
}

function Read-ChangeDraft {
    <#
    .SYNOPSIS
        Reads a saved draft once, checks its hash and its form, and returns it. Sends nothing.
    .DESCRIPTION
        The module of the write checks the content again: this function knows only the form.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Kind
    )
    $path = Join-Path $Folder "$Hash.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw (New-D365Error -Status 'draft-error' -Message (
                "No saved draft $Hash. It was already sent, or there was no preview. Nothing was sent."))
    }
    $bytes = [IO.File]::ReadAllBytes($path)
    if ((Get-ChangeHash -Bytes $bytes) -cne $Hash) {
        throw (New-D365Error -Status 'draft-error' -Message (
                'The saved draft was changed after the preview. Make a new preview. Nothing was sent.'))
    }
    try {
        $stored = ConvertFrom-ChangeJson -Json ([Text.UTF8Encoding]::new($false, $true).GetString($bytes))
        $keys = @($stored.get_Keys())
        if ($stored['schema'] -ne $script:Schema -or $keys.Count -ne $script:StoredKeys.Count -or
            @($keys | Where-Object { $_ -cnotin $script:StoredKeys }).Count -gt 0) { throw 'it has an unknown form.' }
        if ($stored['kind'] -cne $Kind) { throw 'it is a draft for another kind of change.' }
        if ($stored['operation'] -isnot [string] -or $stored['operation'] -notmatch $script:NamePattern) { throw "'operation' is missing." }
        if ($stored['projectFolder'] -isnot [string] -or -not $stored['projectFolder']) { throw "'projectFolder' is missing." }
        foreach ($name in 'target', 'content', 'state') {
            if ($stored[$name] -isnot [System.Collections.IDictionary]) { throw "'$name' is missing." }
        }
        foreach ($name in 'target', 'state') {
            if ($stored[$name].Count -eq 0) { throw "'$name' is empty." }
            foreach ($key in $stored[$name].Keys) {
                if ($stored[$name][$key] -isnot [string]) { throw "'$name' has a value that isn't text." }
            }
        }
    } catch {
        if ((Get-D365ErrorStatus -ErrorRecord $_) -eq 'draft-error') { throw }
        throw (New-D365Error -Status 'draft-error' -Message "The saved draft is not valid: $($_.Exception.Message) Nothing was sent.")
    }
    return [pscustomobject]@{
        Hash = $Hash; Kind = $stored['kind']; Operation = $stored['operation']; ProjectFolder = $stored['projectFolder']
        Target = $stored['target']; Content = $stored['content']; State = $stored['state']
    }
}

function Get-ChangeDraftSentTime {
    <#
    .SYNOPSIS
        Returns when a draft with this hash was sent before, or nothing. Reads only local files.
    .DESCRIPTION
        The time is in the file name. A draft that the service refused has the ending .rejected, and doesn't count:
        nothing was written.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder
    )
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return }
    $times = foreach ($file in Get-ChildItem -LiteralPath $Folder -Filter "$Hash.*.sent" -File) {
        $sent = [datetime]::MinValue
        $stamp = $file.Name.Split('.')[1]
        if ([datetime]::TryParseExact($stamp, 'yyyyMMddHHmmssfff', [cultureinfo]::InvariantCulture, 'None', [ref]$sent)) { $sent }
        else { $file.LastWriteTime }
    }
    $times | Sort-Object | Select-Object -Last 1
}

function Lock-ChangeDraft {
    <#
    .SYNOPSIS
        Marks a draft as sent, just before the request. If this fails, nothing may be sent.
        Returns the new path of the file.
    .DESCRIPTION
        Only one process can do it. A rename alone isn't enough: on Windows, several processes that open the file in
        the same moment can all rename it. Creating a file that must not exist yet works only for one.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder
    )
    $path = Join-Path $Folder "$Hash.json"
    $target = Join-Path $Folder ('{0}.{1}.sent' -f $Hash, (Get-Date -Format 'yyyyMMddHHmmssfff'))
    if ($PSCmdlet.ShouldProcess($path, 'Mark the draft as sent')) {
        $marker = $null
        try {
            $marker = [IO.FileStream]::new((Join-Path $Folder "$Hash.lock"), 'CreateNew', 'Write', 'None', 1, [IO.FileOptions]::DeleteOnClose)
            Move-Item -LiteralPath $path -Destination $target -ErrorAction Stop
        } catch {
            throw (New-D365Error -Status 'draft-error' -Message (
                    "The draft could not be marked as sent: $($_.Exception.Message) Nothing was sent."))
        } finally {
            if ($marker) { $marker.Dispose() }
        }
        return $target
    }
}

function Set-ChangeDraftRejected {
    <#
    .SYNOPSIS
        Marks a sent draft as refused by the service: nothing was written, so it must not count as sent before.
    .DESCRIPTION
        Only renames a file that Lock-ChangeDraft made. The draft can't be sent again: that needs a new preview.
        Never throws, because it runs after the request and an error must not hide the result.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([bool])]
    param([AllowNull()][AllowEmptyString()][string]$SentPath)
    if (-not $SentPath -or $SentPath -notmatch '\.sent\z') { return $false }
    try {
        if ($PSCmdlet.ShouldProcess($SentPath, 'Mark the draft as refused')) {
            Move-Item -LiteralPath $SentPath -Destination ($SentPath -replace '\.sent\z', '.rejected') -ErrorAction Stop
            return $true
        }
    } catch {
        Write-Verbose "The draft was not marked as refused: $($_.Exception.Message)"
    }
    return $false
}

function Compare-ChangeDraftState {
    <#
    .SYNOPSIS
        The names of the state values that are not the same in the preview and now. Text is compared exactly.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Expected,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Actual
    )
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $Expected.Keys) {
        if (-not $Actual.Contains($name) -or [string]$Actual[$name] -cne [string]$Expected[$name]) { $names.Add([string]$name) }
    }
    foreach ($name in $Actual.Keys) {
        if (-not $Expected.Contains($name) -and -not $names.Contains([string]$name)) { $names.Add([string]$name) }
    }
    return $names.ToArray()
}

function Complete-ChangeDraft {
    <#
    .SYNOPSIS
        Sends a saved draft once: checks the hash and the word, reads the state again, sends one request, and reads
        the result back.
    .DESCRIPTION
        Every error means that nothing was sent. After the request, problems are in the result, never in an error.
        The three script blocks get the draft and -Context. They run in the module that made them.
    .PARAMETER Execute
        The word that the caller gave. It must be exactly the word of the draft's operation in -ExecuteWord.
    .PARAMETER ReadState
        Reads the state again and returns it as names and text, like the preview did. It only reads. A state value
        named 'duplicates' that changed gives the status duplicate, unless it starts with 'none' now; any other
        change gives state-changed.
    .PARAMETER Send
        Sends the one request and returns Outcome (accepted, rejected or unknown), HttpStatus, Id and Message. It
        must never retry.
    .PARAMETER ReadBack
        Reads the result and returns the text for Verified: 'yes', or 'no: ...'. It also gets the result of -Send.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][string]$Execute,
        [Parameter(Mandatory)][System.Collections.IDictionary]$ExecuteWord,
        [Parameter(Mandatory)][scriptblock]$ReadState,
        [Parameter(Mandatory)][scriptblock]$Send,
        [scriptblock]$ReadBack,
        [hashtable]$Context = @{}
    )
    # These functions show the result. If one is missing, stop now: after the request, that error would hide it.
    $null = Get-Command -Name 'ConvertTo-OneLine', 'Get-SafeText', 'Set-ChangeDraftRejected' -CommandType Function -ErrorAction Stop
    $draft = Read-ChangeDraft -Hash $Hash -Folder $Folder -Kind $Kind
    $word = $ExecuteWord[$draft.Operation]
    if ($word -isnot [string] -or $word.Length -lt 8) {
        throw (New-D365Error -Status 'draft-error' -Message "The saved draft has the operation '$($draft.Operation)', which can't be sent. Nothing was sent.")
    }
    if ($Execute -cne $word) {
        throw (New-D365Error -Status 'config-error' -Message (
                "This draft is a '$($draft.Operation)'. The word '$(Get-SafeText -Text $Execute -MaxLength 40)' isn't the word of that operation. Nothing was sent."))
    }
    if ([IO.Path]::GetFullPath($ProjectFolder).TrimEnd('\', '/') -ne $draft.ProjectFolder.TrimEnd('\', '/')) {
        throw (New-D365Error -Status 'config-error' -Message (
                "This draft was made for the project folder $($draft.ProjectFolder). Nothing was sent."))
    }
    $actual = & $ReadState $draft $Context | Select-Object -Last 1
    if ($actual -isnot [System.Collections.IDictionary] -or $actual.Count -eq 0) {
        throw (New-D365Error -Status 'failed' -Message 'The state could not be read again. Nothing was sent.')
    }
    $changed = @(Compare-ChangeDraftState -Expected $draft.State -Actual $actual)
    if ($changed.Count -gt 0) {
        $lines = foreach ($name in $changed) {
            "${name}: '$(Get-SafeText -Text ([string]$draft.State[$name]) -MaxLength 120)' -> '$(Get-SafeText -Text ([string]$actual[$name]) -MaxLength 120)'"
        }
        $status = $changed -contains 'duplicates' -and [string]$actual['duplicates'] -notlike 'none*' ? 'duplicate' : 'state-changed'
        $lead = $status -eq 'duplicate' ? 'Since the preview, the same change may have been made already, maybe by an earlier attempt' :
        'It is not as in the preview any more'
        throw (New-D365Error -Status $status -Message "$lead ($($lines -join '; ')). Make a new preview. Nothing was sent.")
    }
    if (-not $PSCmdlet.ShouldProcess("$Kind $($draft.Operation)", "Send draft $Hash")) { return }
    $sentPath = Lock-ChangeDraft -Hash $Hash -Folder $Folder

    # From here on, errors go into the result and never out of this function: the request may have been written.
    $result = $null
    try {
        $result = & $Send $draft $Context | Select-Object -Last 1
        if ($null -eq $result -or [string]$result.Outcome -cnotin 'accepted', 'rejected', 'unknown') {
            $result = [pscustomobject]@{ Outcome = 'unknown'; HttpStatus = 'no result'; Id = ''; Message = 'The request returned no clear result.' }
        }
    } catch {
        $result = [pscustomobject]@{
            Outcome = 'unknown'; HttpStatus = 'error'; Id = ''
            Message = "An error came after the draft was marked as sent: $(ConvertTo-OneLine -Text $_.Exception.Message)"
        }
    }
    # The service refused it, so nothing was written: a later preview of the same change must not say "sent before".
    # After 'unknown', the draft stays marked as sent.
    if ($result.Outcome -eq 'rejected') { $null = Set-ChangeDraftRejected -SentPath $sentPath }
    $row = [ordered]@{
        Status = $result.Outcome -eq 'accepted' ? 'done' : $result.Outcome; Operation = $draft.Operation; Draft = $Hash
        HttpStatus = ''; Id = ''; Verified = ''; Note = ''; DraftData = $draft
    }
    try {
        $row.HttpStatus = [string]$result.HttpStatus
        $row.Id = [string]$result.Id -in '', '0' ? '' : [string]$result.Id
        $message = Get-SafeText -Text ([string]$result.Message) -MaxLength 500
        $row.Note = switch ($result.Outcome) {
            'accepted' { 'Written.' }
            'rejected' { "The service refused it (HTTP $($row.HttpStatus)). $message Nothing was written." }
            default { "No clear answer ($($row.HttpStatus)). $message It may have been written. Don't send it again: read the result first." }
        }
    } catch {
        Write-Verbose "A detail of the result was not shown: $($_.Exception.Message)"
    }
    if ($result.Outcome -eq 'accepted') {
        $row.Verified = 'not read'
        if ($ReadBack) {
            try {
                $row.Verified = [string](& $ReadBack $draft $Context $result | Select-Object -Last 1)
            } catch {
                $row.Verified = "not read: $(ConvertTo-OneLine -Text $_.Exception.Message)"
            }
        }
    }
    return [pscustomobject]$row
}

Export-ModuleMember -Function @(
    'Compare-ChangeDraftState', 'Complete-ChangeDraft', 'Get-ChangeDraftSentTime', 'Get-ChangeTextHash', 'Lock-ChangeDraft',
    'Read-ChangeDraft', 'Read-ChangeDraftInput', 'Save-ChangeDraft', 'Set-ChangeDraftRejected', 'Test-ChangeDraftText'
)
