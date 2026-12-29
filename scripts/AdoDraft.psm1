#Requires -Version 7.4
<#
    AdoDraft - drafts for Azure DevOps work item writes: create one work item, add one comment, or change the
    state of one work item.
    Import D365Skills.psm1 and AdoWorkItem.psm1 first. The only write request is sent by Invoke-AdoWorkItemWrite
    in D365Skills.psm1.

    1. Claude writes a draft file (JSON). Read-AdoDraftInput checks it.
    2. New-AdoWorkItemDraft (the preview) only reads. It checks the type, the parent or work item and the
       duplicates, and saves the draft with its target (organization, project, account) with Save-AdoDraft.
       The file name is the SHA-256 hash of its content.
    3. The execute command names only the hash. Complete-AdoWorkItemWrite reads the file once, checks the hash and
       the content, checks the target again, and sends one request.
    4. Lock-AdoDraft renames the file before the request is sent, so the same draft is never sent twice.

    JSON is read with System.Text.Json: ConvertFrom-Json would turn a title such as "2026-12-03T10:00:00" into a
    date, and it would silently keep only one of two properties with the same name.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:DraftSchema = 2
$script:Operations = @('create', 'comment', 'state')
$script:InputKeys = @{
    create = @('operation', 'adoProject', 'type', 'title', 'description', 'parent', 'tags')
    comment = @('operation', 'adoProject', 'workItem', 'text')
    state = @('operation', 'adoProject', 'workItem', 'state')
}
$script:StoredKeys = @(
    'schema', 'operation', 'organization', 'project', 'account', 'projectFolder', 'type', 'title', 'description',
    'tags', 'parent', 'parentTitle', 'workItem', 'workItemTitle', 'text', 'duplicates', 'state', 'fromState'
)
$script:StatePattern = '\A[\p{L}\p{N}][\p{L}\p{N} ._-]{0,127}\z'
$script:MaxTitle = 255
$script:MaxDescription = 20000
$script:MaxComment = 10000
$script:MaxTags = 10

function Get-AdoDraftFolder {
    <#
    .SYNOPSIS
        The folder for saved drafts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return Get-D365DataFolder -Name 'ado-drafts'
}

function ConvertFrom-JsonElement {
    # Strings stay strings. Numbers must be whole numbers. A property name used twice is an error.
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Text.Json.JsonElement]$Element)
    switch ($Element.ValueKind) {
        'Object' {
            $result = [ordered]@{}
            foreach ($property in $Element.EnumerateObject()) {
                if ($result.Contains($property.Name)) { throw "The property '$($property.Name)' is there twice." }
                $result[$property.Name] = ConvertFrom-JsonElement -Element $property.Value
            }
            return $result
        }
        'Array' { return , @(foreach ($item in $Element.EnumerateArray()) { ConvertFrom-JsonElement -Element $item }) }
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

function ConvertFrom-DraftJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Json)
    try {
        $document = [System.Text.Json.JsonDocument]::Parse($Json)
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message 'The draft is not valid JSON. Nothing was sent.')
    }
    try {
        if ($document.RootElement.ValueKind -ne 'Object') { throw 'The draft must be one JSON object.' }
        return ConvertFrom-JsonElement -Element $document.RootElement
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "$($_.Exception.Message) Nothing was sent.")
    } finally {
        $document.Dispose()
    }
}

function Test-DraftText {
    # Checks one text value and returns it with Windows line ends replaced.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][object]$Value,
        [Parameter(Mandatory)][int]$MaxLength,
        [switch]$Required,
        [switch]$SingleLine,
        [switch]$IsShownOnly   # a title that was read from Azure DevOps and is never written
    )
    if ($null -eq $Value) { $Value = '' }
    if ($Value -isnot [string]) { throw "'$Name' must be text." }
    $text = $Value.Replace("`r`n", "`n")
    if ($SingleLine) { $text = $text.Trim() }
    if ($Required -and -not $text.Trim()) { throw "'$Name' is empty." }
    if ($text.Length -gt $MaxLength) { throw "'$Name' has $($text.Length) characters. The limit is $MaxLength." }
    if ($SingleLine -and $text.Contains("`n")) { throw "'$Name' must be one line." }
    # Control characters, and characters that hide or reorder text, could make the preview show something else.
    if ($text -match '[\p{Cc}-[\n\t]]|[\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]') {
        throw "'$Name' has control or invisible characters. Remove them."
    }
    # Mentions notify people. Version 1 of the plugin never writes them. A title that is only shown can have this
    # text: otherwise nothing could ever be written to that work item.
    if (-not $IsShownOnly -and $text -match '(?i)@<|data-vss-mention') {
        throw "'$Name' has a mention (@<...>). The plugin doesn't write mentions. Write the name as plain text."
    }
    return $text
}

function Test-DraftNumber {
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][string]$Name, [AllowNull()][object]$Value, [switch]$Required)
    if ($null -eq $Value) {
        if ($Required) { throw "'$Name' is missing." }
        return [long]0
    }
    if ($Value -isnot [long] -or $Value -lt 1 -or $Value -gt 999999999) {
        throw "'$Name' must be one work item number, such as 123."
    }
    return [long]$Value
}

function Test-AdoDraftContent {
    <#
    .SYNOPSIS
        Checks the fields of a draft and returns them in a fixed form. Sends nothing.
    .DESCRIPTION
        Used for the file that Claude writes and again for the saved draft before the request.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Draft)
    $operation = $Draft['operation']
    if ($operation -cnotin $script:Operations) { throw "'operation' must be 'create', 'comment' or 'state'." }
    $result = [ordered]@{
        Operation = $operation; Type = ''; Title = ''; Description = ''; Tags = [string[]]@(); Parent = [long]0
        WorkItem = [long]0; Text = ''; State = ''
    }
    if ($operation -eq 'create') {
        $type = $Draft['type']
        if ($type -isnot [string] -or $type -notmatch '\A[A-Za-z][A-Za-z0-9 ]{0,49}\z') {
            throw "'type' must be a work item type name, such as Task or 'User Story'."
        }
        $result.Type = $type
        $result.Title = Test-DraftText -Name 'title' -Value $Draft['title'] -MaxLength $script:MaxTitle -Required -SingleLine
        $result.Description = Test-DraftText -Name 'description' -Value $Draft['description'] -MaxLength $script:MaxDescription
        $result.Parent = Test-DraftNumber -Name 'parent' -Value $Draft['parent']
        $tags = $Draft['tags']
        if ($null -eq $tags) { $tags = @() }
        if ($tags -isnot [array]) { throw "'tags' must be a list, such as [""Finance"", ""Release 2""]." }
        $clean = [System.Collections.Generic.List[string]]::new()
        foreach ($tag in $tags) {
            $text = Test-DraftText -Name 'tags' -Value $tag -MaxLength 100 -Required -SingleLine
            if ($text -match '[;,]') { throw "The tag '$text' has ';' or ','. Use separate tags." }
            if (-not ($clean | Where-Object { $_ -eq $text })) { $clean.Add($text) }
        }
        if ($clean.Count -gt $script:MaxTags) { throw "Use up to $($script:MaxTags) tags, not $($clean.Count)." }
        $result.Tags = [string[]]$clean.ToArray()
    } elseif ($operation -eq 'comment') {
        $result.WorkItem = Test-DraftNumber -Name 'workItem' -Value $Draft['workItem'] -Required
        $result.Text = Test-DraftText -Name 'text' -Value $Draft['text'] -MaxLength $script:MaxComment -Required
    } else {
        $result.WorkItem = Test-DraftNumber -Name 'workItem' -Value $Draft['workItem'] -Required
        $result.State = Test-DraftText -Name 'state' -Value $Draft['state'] -MaxLength 128 -Required -SingleLine
        if ($result.State -notmatch $script:StatePattern) {
            throw "'state' must be the name of a state, such as Closed, Done or 'In Progress'."
        }
    }
    return [pscustomobject]$result
}

function Read-AdoDraftInput {
    <#
    .SYNOPSIS
        Reads and checks a draft file that Claude wrote. Sends nothing.
    .EXAMPLE
        Read-AdoDraftInput -Path 'C:\Temp\draft.json'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw (New-D365Error -Status 'draft-error' -Message "The draft file was not found: $Path. Nothing was sent.")
    }
    $draft = ConvertFrom-DraftJson -Json (Get-Content -LiteralPath $Path -Raw -Encoding utf8)
    if ($draft['operation'] -cnotin $script:Operations) {
        throw (New-D365Error -Status 'draft-error' -Message "'operation' must be 'create', 'comment' or 'state'. Nothing was sent.")
    }
    $allowed = $script:InputKeys[[string]$draft['operation']]
    $unknown = @($draft.Keys | Where-Object { $_ -cnotin $allowed })
    if ($unknown.Count -gt 0) {
        throw (New-D365Error -Status 'draft-error' -Message (
                "The draft has properties that the plugin doesn't write: $($unknown -join ', '). " +
                "Allowed: $($allowed -join ', '). Nothing was sent."))
    }
    try {
        $content = Test-AdoDraftContent -Draft $draft
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "$($_.Exception.Message) Nothing was sent.")
    }
    $adoProject = $draft['adoProject']
    if ($null -ne $adoProject -and ($adoProject -isnot [string] -or $adoProject -notmatch '\A[^/\s]+(/[^/]+)?\z')) {
        throw (New-D365Error -Status 'draft-error' -Message "'adoProject' must be 'organization/project'. Nothing was sent.")
    }
    $content | Add-Member -NotePropertyName AdoProject -NotePropertyValue ([string]$adoProject)
    return $content
}

function Get-TextHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][byte[]]$Bytes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Save-AdoDraft {
    <#
    .SYNOPSIS
        Saves a checked draft with its target, and returns the SHA-256 hash that names the file.
    .DESCRIPTION
        The hash covers everything that will be sent and where: operation, organization, project, account,
        project folder, type, title, text, tags, parent or work item, and the duplicates that the preview showed.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Content,
        [Parameter(Mandatory)][string]$Organization,
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [string]$ParentTitle = '',
        [string]$WorkItemTitle = '',
        [long[]]$Duplicates = @(),
        [string]$FromState = '',
        [Parameter(Mandatory)][string]$Folder
    )
    $state = $Content.PSObject.Properties['State'] ? [string]$Content.State : ''
    $stored = [ordered]@{
        schema = $script:DraftSchema; operation = $Content.Operation; organization = $Organization; project = $Project
        account = $Account; projectFolder = [IO.Path]::GetFullPath($ProjectFolder); type = $Content.Type
        title = $Content.Title; description = $Content.Description; tags = @($Content.Tags)
        parent = $Content.Parent -gt 0 ? $Content.Parent : $null
        parentTitle = $ParentTitle; workItem = $Content.WorkItem -gt 0 ? $Content.WorkItem : $null
        workItemTitle = $WorkItemTitle; text = $Content.Text
        duplicates = @($Duplicates | Sort-Object); state = $state; fromState = $FromState
    }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($stored | ConvertTo-Json -Depth 5).Replace("`r`n", "`n"))
    $hash = Get-TextHash -Bytes $bytes
    if ($PSCmdlet.ShouldProcess($Folder, "Save draft $hash")) {
        $null = New-Item -ItemType Directory -Path $Folder -Force
        [IO.File]::WriteAllBytes((Join-Path $Folder "$hash.json"), $bytes)
    }
    return $hash
}

function Read-AdoDraft {
    <#
    .SYNOPSIS
        Reads a saved draft once, checks its hash and its content, and returns it. Sends nothing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder
    )
    $path = Join-Path $Folder "$Hash.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw (New-D365Error -Status 'draft-error' -Message (
                "No saved draft $Hash. It was already sent, or there was no preview. Nothing was sent."))
    }
    $bytes = [IO.File]::ReadAllBytes($path)
    if ((Get-TextHash -Bytes $bytes) -cne $Hash) {
        throw (New-D365Error -Status 'draft-error' -Message (
                'The saved draft was changed after the preview. Make a new preview. Nothing was sent.'))
    }
    $stored = ConvertFrom-DraftJson -Json ([Text.UTF8Encoding]::new($false, $true).GetString($bytes))
    $keys = @($stored.Keys)
    if ($stored['schema'] -ne $script:DraftSchema -or $keys.Count -ne $script:StoredKeys.Count -or
        @($keys | Where-Object { $_ -cnotin $script:StoredKeys }).Count -gt 0) {
        throw (New-D365Error -Status 'draft-error' -Message 'The saved draft has an unknown form. Nothing was sent.')
    }
    try {
        $content = Test-AdoDraftContent -Draft $stored
        foreach ($name in 'organization', 'project', 'account', 'projectFolder') {
            if ($stored[$name] -isnot [string] -or -not $stored[$name]) { throw "'$name' is missing." }
        }
        foreach ($name in 'parentTitle', 'workItemTitle') {
            $null = Test-DraftText -Name $name -Value $stored[$name] -MaxLength 1000 -SingleLine -IsShownOnly
        }
        $duplicates = @($stored['duplicates'] | ForEach-Object { Test-DraftNumber -Name 'duplicates' -Value $_ -Required })
        $fromState = Test-DraftText -Name 'fromState' -Value $stored['fromState'] -MaxLength 128 -SingleLine
        if ($content.Operation -eq 'state' -and $fromState -notmatch $script:StatePattern) {
            throw "the current state of the work item is missing, or its name has characters that the plugin doesn't accept."
        }
        # A field of another operation must be empty: the preview shows only the fields of this operation.
        $forItem = @([bool]$stored['type'], [bool]$stored['title'], [bool]$stored['description'], (@($stored['tags']).Count -gt 0),
            ($null -ne $stored['parent']), [bool]$stored['parentTitle'], ($duplicates.Count -gt 0))
        $unused = switch ($content.Operation) {
            'create' { @(($null -ne $stored['workItem']), [bool]$stored['text'], [bool]$stored['workItemTitle'], [bool]$stored['state'], [bool]$fromState) }
            'comment' { $forItem + @([bool]$stored['state'], [bool]$fromState) }
            'state' { $forItem + @([bool]$stored['text']) }
        }
        if ($unused -contains $true) { throw "it has fields that a $($content.Operation) doesn't use." }
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "The saved draft is not valid: $($_.Exception.Message) Nothing was sent.")
    }
    foreach ($name in 'organization', 'project', 'account', 'projectFolder', 'parentTitle', 'workItemTitle') {
        $content | Add-Member -NotePropertyName ($name.Substring(0, 1).ToUpperInvariant() + $name.Substring(1)) -NotePropertyValue $stored[$name]
    }
    $content | Add-Member -NotePropertyName Duplicates -NotePropertyValue ([long[]]$duplicates)
    $content | Add-Member -NotePropertyName FromState -NotePropertyValue $fromState
    $content | Add-Member -NotePropertyName Hash -NotePropertyValue $Hash
    return $content
}

function Get-AdoDraftSentTime {
    <#
    .SYNOPSIS
        Returns when a draft with this hash was sent before, or nothing. Reads only local files.
    .DESCRIPTION
        The time is in the file name. The file's own time is when the preview saved it: a rename doesn't change it.
        A draft that Azure DevOps refused has the ending .rejected, and doesn't count: nothing was written.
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

function Lock-AdoDraft {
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

function Set-AdoDraftRejected {
    <#
    .SYNOPSIS
        Marks a sent draft as refused by Azure DevOps: nothing was written, so it must not count as sent before.
    .DESCRIPTION
        Only renames a file that Lock-AdoDraft made. The draft can't be sent again: that needs a new preview.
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

function Get-DraftTarget {
    # Reads what the draft points to: the type, the parent or the work item, and work items with the same title.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][pscustomobject]$Content
    )
    $target = [ordered]@{
        Type = ''; ParentTitle = ''; WorkItemTitle = ''; Duplicates = [long[]]@(); State = ''; FromState = ''; Revision = [long]0
        Reason = ''
    }
    $readItem = {
        param([long]$Id, [string]$Role)
        $answer = Invoke-AdoRead -Session $Session -RelativeUrl (
            "wit/workitems/${Id}?fields=System.TeamProject,System.Title,System.WorkItemType,System.State,System.Reason&api-version=7.1")
        $fields = Get-PropertyValue $answer 'fields' @{}
        if ([string](Get-PropertyValue $fields 'System.TeamProject' '') -ne $Session.Project) {
            throw (New-D365Error -Status 'config-error' -Message (
                    "The $Role $Id is not in the Azure DevOps project $($Session.Project). Nothing was sent."))
        }
        $title = ConvertTo-OneLine -Text ([string](Get-PropertyValue $fields 'System.Title' ''))
        if ($title.Length -gt 200) { $title = $title.Substring(0, 200) + '...' }
        $type = [string](Get-PropertyValue $fields 'System.WorkItemType' '')
        return [pscustomobject]@{
            Title = '{0} {1}: {2}' -f (ConvertTo-OneLine -Text $type), $Id, $title
            Type = $type; State = [string](Get-PropertyValue $fields 'System.State' '')
            Reason = ConvertTo-OneLine -Text ([string](Get-PropertyValue $fields 'System.Reason' ''))
            Revision = [long](Get-PropertyValue $answer 'rev' 0)
        }
    }
    if ($Content.Operation -eq 'comment') {
        $target.WorkItemTitle = (& $readItem $Content.WorkItem 'work item').Title
        return [pscustomobject]$target
    }
    # Types and their states come from one list. A type name can have spaces, so no per-type address is used.
    $typeList = @(Get-PropertyValue (Invoke-AdoRead -Session $Session -RelativeUrl 'wit/workitemtypes?api-version=7.1') 'value' @())
    if ($Content.Operation -eq 'state') {
        $item = & $readItem $Content.WorkItem 'work item'
        $target.WorkItemTitle = $item.Title
        $target.FromState = $item.State
        $target.Revision = $item.Revision
        $target.Reason = $item.Reason
        $typeEntry = @($typeList | Where-Object { [string](Get-PropertyValue $_ 'name' '') -ceq $item.Type })
        $states = @(if ($typeEntry.Count -eq 1) { Get-PropertyValue $typeEntry[0] 'states' @() })
        $names = @($states | ForEach-Object { [string](Get-PropertyValue $_ 'name' '') } | Where-Object { $_ })
        if ($names.Count -eq 0) {
            throw (New-D365Error -Status 'failed' -Message "Azure DevOps returned no states for the type $($item.Type). Nothing was sent.")
        }
        $wanted = @($states | Where-Object { [string](Get-PropertyValue $_ 'name' '') -eq $Content.State })
        if ($wanted.Count -ne 1) {
            throw (New-D365Error -Status 'config-error' -Message (
                    "A $($item.Type) has no state '$($Content.State)'. It has: $($names -join ', '). Nothing was sent."))
        }
        if ([string](Get-PropertyValue $wanted[0] 'category' '') -eq 'Removed') {
            throw (New-D365Error -Status 'config-error' -Message (
                    "'$(Get-PropertyValue $wanted[0] 'name')' removes the work item from boards and queries. " +
                    'This version of the plugin does not do that. Nothing was sent.'))
        }
        $target.State = [string](Get-PropertyValue $wanted[0] 'name' '')
        if ($target.State -eq $item.State) {
            throw (New-D365Error -Status 'config-error' -Message (
                    "Work item $($Content.WorkItem) is already in the state $($item.State). Nothing was sent."))
        }
        return [pscustomobject]$target
    }
    $types = @($typeList | Where-Object { -not (Get-PropertyValue $_ 'isDisabled' $false) } |
            ForEach-Object { [string](Get-PropertyValue $_ 'name' '') })
    $type = @($types | Where-Object { $_ -eq $Content.Type })
    if ($type.Count -ne 1) {
        throw (New-D365Error -Status 'config-error' -Message (
                "This Azure DevOps project has no work item type '$($Content.Type)'. It has: $(($types | Sort-Object) -join ', '). Nothing was sent."))
    }
    $target.Type = $type[0]
    if ($Content.Parent -gt 0) { $target.ParentTitle = (& $readItem $Content.Parent 'parent').Title }
    # Newest first: with more than 20 items of this title, the preview and the send must get the same ones, and an
    # item that was created after the preview must be among them.
    $query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.Title] = '{0}' ORDER BY [System.Id] DESC" -f (
        $Content.Title.Replace("'", "''"))
    $answer = Invoke-AdoRead -Session $Session -RelativeUrl 'wit/wiql?api-version=7.1&$top=20' -Method POST -Body (
        @{ query = $query } | ConvertTo-Json -Compress)
    if ($answer -isnot [System.Collections.IDictionary] -or -not $answer.Contains('workItems')) {
        # Never "no work items with the same title" without a result list.
        throw (New-D365Error -Status 'failed' -Message 'The search for work items with the same title returned no result list. Nothing was sent.')
    }
    $target.Duplicates = [long[]]@($answer['workItems'] | ForEach-Object { [long](Get-PropertyValue $_ 'id' 0) } |
            Where-Object { $_ -gt 0 } | Sort-Object)
    return [pscustomobject]$target
}

function New-WriteRow {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    return [ordered]@{
        Project = $Config.Name; AdoProject = ''; Account = ''; Operation = ''; Status = ''; Type = ''; Title = ''
        Parent = ''; Tags = ''; WorkItem = ''; State = ''; Duplicates = ''; SentBefore = ''; Text = ''; Draft = ''; Id = ''
        Url = ''; Format = ''; Verified = ''; Note = ''
    }
}

function New-AdoWorkItemDraft {
    <#
    .SYNOPSIS
        The preview: checks a draft against the project, saves it, and shows everything that would be written.
        Sends no write request.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][pscustomobject]$Entry,
        [Parameter(Mandatory)][pscustomobject]$Content,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][string]$Folder
    )
    $row = New-WriteRow -Config $Config
    $row.AdoProject = "$($Entry.Organization)/$($Entry.Project)"
    $row.Operation = $Content.Operation
    $session = New-AdoSession -Config $Config -Entry $Entry
    try {
        $row.Account = $session.Account
        $target = Get-DraftTarget -Session $session -Content $Content
    } finally {
        Remove-AdoSession -Session $session
    }
    $fixed = [pscustomobject]@{
        Operation = $Content.Operation; Type = $target.Type; Title = $Content.Title; Description = $Content.Description
        Tags = $Content.Tags; Parent = $Content.Parent; WorkItem = $Content.WorkItem; Text = $Content.Text
        State = $target.State
    }
    $hash = Save-AdoDraft -Content $fixed -Organization $Entry.Organization -Project $Entry.Project -Account $session.Account `
        -ProjectFolder $ProjectFolder -ParentTitle $target.ParentTitle -WorkItemTitle $target.WorkItemTitle `
        -Duplicates $target.Duplicates -FromState $target.FromState -Folder $Folder -WhatIf:$WhatIfPreference
    if (-not $WhatIfPreference) {
        # The send reads the saved draft with these checks. A draft that it would refuse must fail here, before
        # the user is asked: for example, a current state whose name has characters that the plugin doesn't accept.
        try {
            $null = Read-AdoDraft -Hash $hash -Folder $Folder
        } catch {
            Remove-Item -LiteralPath (Join-Path $Folder "$hash.json") -Force -ErrorAction SilentlyContinue
            throw (New-D365Error -Status 'draft-error' -Message (
                    ($_.Exception.Message -replace ' Nothing was sent\.\z', '') + ' No draft was saved. Nothing was sent.'))
        }
    }
    $row.Status = 'preview'
    $row.Type = $target.Type
    $row.Title = $Content.Title
    $row.Parent = $target.ParentTitle
    $row.Tags = $Content.Tags -join '; '
    $row.WorkItem = $target.WorkItemTitle
    if ($Content.Operation -eq 'state') { $row.State = "$($target.FromState) -> $($target.State)" }
    $row.Duplicates = $Content.Operation -eq 'create' ? ($target.Duplicates.Count -gt 0 ? ($target.Duplicates -join ', ') : 'none') : ''
    $sent = Get-AdoDraftSentTime -Hash $hash -Folder $Folder
    $row.SentBefore = $sent ? "Yes, on $($sent.ToString('yyyy-MM-dd HH:mm')). Don't send it again unless the user asks." : 'no'
    $row.Text = $Content.Operation -eq 'create' ? $Content.Description : $Content.Text
    $row.Draft = $hash
    $row.Note = 'Nothing was written. ' + ($target.Duplicates.Count -gt 0 ?
        'Work items with the same title already exist. Check them before you ask the user. ' : '')
    return [pscustomobject]$row
}

function Complete-AdoWorkItemWrite {
    <#
    .SYNOPSIS
        Sends a saved draft: one new work item, one comment or one change of state. Checks everything again first.
    .DESCRIPTION
        Errors mean that nothing was written. After the request, problems are in the result, never in an error.
        For a new work item, Azure DevOps first checks it without saving it (validateOnly). If it doesn't accept
        a Markdown description, the check is repeated with the text as plain HTML. The write itself is sent once.
    .PARAMETER Execute
        Must be exactly AdoWorkItemWrite, in this case, so that nothing is written by mistake.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Execute', Justification = 'Only its value is checked')]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][ValidateSet('AdoWorkItemWrite', IgnoreCase = $false)][string]$Execute
    )
    # These functions show the result. If one is missing, stop now: after the request, that error would hide it.
    $null = Get-Command -Name 'ConvertTo-OneLine', 'Get-D365ErrorStatus', 'Get-PropertyValue', 'Invoke-AdoWorkItemWrite',
    'Set-AdoDraftRejected' -CommandType Function -ErrorAction Stop
    $draft = Read-AdoDraft -Hash $Hash -Folder $Folder
    $row = New-WriteRow -Config $Config
    $row.AdoProject = "$($draft.Organization)/$($draft.Project)"
    $row.Account = $draft.Account
    $row.Operation = $draft.Operation
    $row.Draft = $Hash
    if ([IO.Path]::GetFullPath($ProjectFolder).TrimEnd('\', '/') -ne $draft.ProjectFolder.TrimEnd('\', '/')) {
        throw (New-D365Error -Status 'config-error' -Message (
                "This draft was made for the project folder $($draft.ProjectFolder). Nothing was sent."))
    }
    $entries = @(Select-AdoEntry -Config $Config -Organization $draft.Organization -Project $draft.Project)
    if ($entries.Count -ne 1) {
        throw (New-D365Error -Status 'config-error' -Message "$($row.AdoProject) matches $($entries.Count) entries. Nothing was sent.")
    }
    $session = New-AdoSession -Config $Config -Entry $entries[0]
    try {
        if ($session.Account -ne $draft.Account) {
            throw (New-D365Error -Status 'wrong-identity' -Message (
                    "The draft is for $($draft.Account), but the project now uses $($session.Account). Nothing was sent."))
        }
        $target = Get-DraftTarget -Session $session -Content $draft
        # The preview showed these titles, so the target must still be the item that the user saw.
        if ($target.ParentTitle -cne $draft.ParentTitle -or $target.WorkItemTitle -cne $draft.WorkItemTitle) {
            throw (New-D365Error -Status 'state-changed' -Message (
                    'The parent or work item is not the one in the preview any more (its type or title changed). ' +
                    'Make a new preview. Nothing was sent.'))
        }
        $write = @{ Session = $session; Execute = $Execute; WhatIf = $WhatIfPreference }
        if ($draft.Operation -eq 'create') {
            if ($target.Type -cne $draft.Type) {
                throw (New-D365Error -Status 'state-changed' -Message "The type $($draft.Type) has changed in the project. Nothing was sent.")
            }
            $new = @($target.Duplicates | Where-Object { $_ -notin $draft.Duplicates })
            if ($new.Count -gt 0) {
                throw (New-D365Error -Status 'duplicate' -Message (
                        "Since the preview, work items with the same title appeared: $($new -join ', '). " +
                        'One of them may come from an earlier attempt. Nothing was sent.'))
            }
            $write += @{ Type = $draft.Type; Title = $draft.Title; Description = $draft.Description; Tags = $draft.Tags; Parent = $draft.Parent }
            $format = 'Markdown'
            $check = Invoke-AdoWorkItemWrite @write -DescriptionFormat $format -ValidateOnly
            if ($check -and $check.Outcome -eq 'rejected' -and $draft.Description) {
                $markdownMessage = $check.Message
                $format = 'Html'
                $check = Invoke-AdoWorkItemWrite @write -DescriptionFormat $format -ValidateOnly
                if ($check -and $check.Outcome -eq 'accepted') { $row.Note = "Markdown was not accepted ($markdownMessage), so the text was sent as plain HTML. " }
            }
            if (-not $check) { return }   # -WhatIf
            if ($check.Outcome -ne 'accepted') {
                $status = $check.Outcome -eq 'rejected' ? 'rejected' : 'failed'
                throw (New-D365Error -Status $status -Message (
                        "Azure DevOps didn't accept the work item in its check (HTTP $($check.HttpStatus)). $($check.Message) " +
                        'The check never saves anything, so nothing was written.'))
            }
            $write += @{ DescriptionFormat = $format }
            $row.Format = $draft.Description ? $format : ''
        } elseif ($draft.Operation -eq 'state') {
            # The question showed "from -> to", so the work item must still be in the state from the preview.
            if ($target.FromState -cne $draft.FromState -or $target.State -cne $draft.State) {
                throw (New-D365Error -Status 'state-changed' -Message (
                        "Work item $($draft.WorkItem) is now in the state $($target.FromState), not $($draft.FromState) as in the " +
                        'preview. Make a new preview. Nothing was sent.'))
            }
            # The revision test makes Azure DevOps refuse the change if anyone changed the item after this read.
            $write += @{ WorkItemId = $draft.WorkItem; State = $draft.State; Revision = $target.Revision }
            $check = Invoke-AdoWorkItemWrite @write -ValidateOnly
            if (-not $check) { return }   # -WhatIf
            if ($check.Outcome -ne 'accepted') {
                $status = $check.Outcome -eq 'rejected' ? 'rejected' : 'failed'
                throw (New-D365Error -Status $status -Message (
                        "Azure DevOps didn't accept the change in its check (HTTP $($check.HttpStatus)). $($check.Message) " +
                        'The check never saves anything, so nothing was written.'))
            }
        } else {
            $write = @{ Session = $session; Execute = $Execute; WhatIf = $WhatIfPreference; WorkItemId = $draft.WorkItem; Text = $draft.Text }
        }
        if (-not $PSCmdlet.ShouldProcess($row.AdoProject, "Send draft $Hash")) { return }
        $sentPath = Lock-AdoDraft -Hash $Hash -Folder $Folder

        # From here on, errors go into the result and never out of this function: the request may have been written.
        try {
            $result = Invoke-AdoWorkItemWrite @write
        } catch {
            $result = [pscustomobject]@{
                Outcome = 'unknown'; HttpStatus = 'error'; Id = 0
                Message = "An error came after the draft was marked as sent: $(ConvertTo-OneLine -Text $_.Exception.Message)"
            }
        }
        # Azure DevOps refused it, so nothing was written: a later preview of the same text must not say "sent before".
        # After 'unknown', the draft stays marked as sent.
        if ($result.Outcome -eq 'rejected') { $null = Set-AdoDraftRejected -SentPath $sentPath }
        $done = @{ create = 'created'; comment = 'commented'; state = 'changed' }[$draft.Operation]
        $row.Status = $result.Outcome -eq 'accepted' ? $done : $result.Outcome
        $row.Note += switch ($result.Outcome) {
            'accepted' { 'Written. ' }
            'rejected' { "Azure DevOps refused it (HTTP $($result.HttpStatus)). $($result.Message) Nothing was written. " }
            default {
                "No clear answer ($($result.HttpStatus)). $($result.Message) It may have been written. Don't send it again: " +
                'search for the title or read the work item first. '
            }
        }
        try {
            $row.Id = $result.Id ? [string]$result.Id : ''
            $itemId = $draft.Operation -eq 'create' ? $result.Id : $draft.WorkItem
            if ($itemId) { $row.Url = "$($session.WebUrl)/_workitems/edit/$itemId" }
            if ($result.Outcome -eq 'accepted') { $row.Verified = 'no: Azure DevOps returned no ID' }
            if ($result.Outcome -eq 'accepted' -and $result.Id) {
                if ($draft.Operation -eq 'create') {
                    $answer = Invoke-AdoRead -Session $session -RelativeUrl "wit/workitems/$($result.Id)?api-version=7.1"
                    $fields = Get-PropertyValue $answer 'fields' @{}
                    $isSame = (Get-PropertyValue $fields 'System.Title' '') -ceq $draft.Title -and
                    (Get-PropertyValue $fields 'System.WorkItemType' '') -ceq $draft.Type -and
                    (Get-PropertyValue $fields 'System.TeamProject' '') -eq $draft.Project -and
                    [long](Get-PropertyValue $fields 'System.Parent' 0) -eq $draft.Parent
                    $row.Verified = $isSame ? 'yes' : 'no: the work item differs from the draft'
                    if ($draft.Description) {
                        $stored = Get-PropertyValue (Get-PropertyValue $answer 'multilineFieldsFormat' @{}) 'System.Description' ''
                        $row.Format = $stored ? "$format (Azure DevOps shows: $(ConvertTo-OneLine -Text $stored))" : "$format (Azure DevOps shows no format)"
                    }
                } elseif ($draft.Operation -eq 'state') {
                    $answer = Invoke-AdoRead -Session $session -RelativeUrl "wit/workitems/$($draft.WorkItem)?fields=System.State,System.Reason&api-version=7.1"
                    $fields = Get-PropertyValue $answer 'fields' @{}
                    $now = [string](Get-PropertyValue $fields 'System.State' '')
                    $row.Verified = $now -ceq $draft.State ? 'yes' : "no: the state is $(ConvertTo-OneLine -Text $now)"
                    $reason = ConvertTo-OneLine -Text ([string](Get-PropertyValue $fields 'System.Reason' ''))
                    if ($reason) { $row.Note += "Azure DevOps set the reason: $reason. " }
                } else {
                    $answer = Invoke-AdoRead -Session $session -RelativeUrl "wit/workItems/$($draft.WorkItem)/comments/$($result.Id)?api-version=7.1-preview.4"
                    $row.Verified = [long](Get-PropertyValue $answer 'workItemId' 0) -eq $draft.WorkItem ? 'yes' : 'no: the comment differs'
                    $stored = ConvertTo-OneLine -Text ([string](Get-PropertyValue $answer 'format' ''))
                    $row.Format = $stored ? "Markdown (Azure DevOps shows: $stored)" : 'Markdown (Azure DevOps shows no format)'
                }
            }
        } catch {
            $row.Verified = "not read: $(ConvertTo-OneLine -Text $_.Exception.Message)"
        }
        $row.Note = $row.Note.Trim()
    } finally {
        try {
            Remove-AdoSession -Session $session
        } catch {
            Write-Verbose "The session was not closed: $($_.Exception.Message)"
        }
    }
    try {
        foreach ($name in 'Type', 'Title', 'Text') { $row[$name] = $name -eq 'Text' ? ($draft.Operation -eq 'create' ? $draft.Description : $draft.Text) : $draft.$name }
        $row.Parent = $draft.ParentTitle
        $row.WorkItem = $draft.WorkItemTitle
        $row.Tags = $draft.Tags -join '; '
        if ($draft.Operation -eq 'state') { $row.State = "$($draft.FromState) -> $($draft.State)" }
    } catch {
        Write-Verbose "A detail of the draft was not shown: $($_.Exception.Message)"
    }
    return [pscustomobject]$row
}

Export-ModuleMember -Function @(
    'Complete-AdoWorkItemWrite', 'New-AdoWorkItemDraft', 'Get-AdoDraftFolder', 'Get-AdoDraftSentTime', 'Lock-AdoDraft',
    'Read-AdoDraft', 'Read-AdoDraftInput', 'Save-AdoDraft', 'Test-AdoDraftContent'
)
