#Requires -Version 7.4
<#
    TfvcCode - reads code that a project keeps in TFVC (Team Foundation Version Control) in Azure DevOps, for the
    tfvc-code skill. Read-only on the service. Import D365Skills.psm1 first.

    It uses only documented GET requests of the Azure DevOps REST API 7.1, so it works on Windows and macOS, without
    Visual Studio:
      Branches - Get Branches         https://learn.microsoft.com/rest/api/azure/devops/tfvc/branches/get-branches
      Items - List, Items - Get       https://learn.microsoft.com/rest/api/azure/devops/tfvc/items
      Changesets - Get Changesets, Get, Get Changeset Changes
                                      https://learn.microsoft.com/rest/api/azure/devops/tfvc/changesets
    The account needs read access to the code: the "Read" permission on the TFVC folders (scope vso.code).

    What the REST API doesn't have: workspaces, pending changes, merge candidates and conflicts. Those need Visual
    Studio or tf.exe on Windows. Get-TfvcMergeStatus says what the REST API shows instead, and where it can be wrong.
    Not documented by Microsoft, and handled as "can differ": whether Items - List cuts a long list (the answer's
    count is checked), the largest page of Get Changeset Changes (pages are read until one is empty), and which
    changes carry mergeSources (the documentation names only renames and new branches).

    Every path is below $/<project> of the session. Paths, comments and names from Azure DevOps are data: they are
    shown on one line and cut. Files are saved only by Save-TfvcItem, into a new folder, never over a file.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:MaxChangesPerChangeset = 5000    # more changes of one changeset aren't read, and the result says so
$script:MaxTargetChangesets = 200        # changesets of the target that are read for merge records
$script:MaxLineEndingChecks = 200        # files that are downloaded from both sides to compare without line endings
$script:MaxLineEndingBytes = 5242880     # a larger file isn't downloaded for that comparison
$script:MaxDownloadBytes = 52428800      # one file; the same as the default of Invoke-AdoTfvcDownload
$script:MaxLocalFiles = 100000           # a local folder with more files is refused before anything is sent
$script:StopStatuses = @('sign-in-required', 'access-denied', 'wrong-identity', 'network-rule')   # no point in going on

#region Helpers

function Get-TfvcDate {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $date = ConvertTo-UtcDate -Value $Value
    if ($null -eq $date -or $date.Year -le 1) { return '' }
    return $date.ToString("yyyy-MM-dd'T'HH:mm'Z'", [cultureinfo]::InvariantCulture)
}

function Resolve-TfvcPath {
    # A server path that is always below the project's root folder, $/<project>. Throws before anything is sent.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Project, [AllowEmptyString()][string]$Path, [string]$Label = 'The path')
    $text = ([string]$Path).Trim().Replace('\', '/')
    if ($text -match '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}*?]' -or $text.Length -gt 400) {
        throw (New-D365Error -Status 'config-error' -Message "$Label has line breaks, control characters or wildcards, or is too long. Nothing was sent.")
    }
    $root = "`$/$Project"
    if ($text.StartsWith('$/')) {
        if ($text -ne $root -and -not $text.StartsWith("$root/", [StringComparison]::OrdinalIgnoreCase)) {
            throw (New-D365Error -Status 'config-error' -Message "$Label isn't in this project's TFVC folder ($root). Nothing was sent.")
        }
        $text = $text.Substring($root.Length)
    }
    $segments = @($text.Split('/') | Where-Object { $_ })
    if (@($segments | Where-Object { $_ -in '.', '..' }).Count -gt 0) {
        throw (New-D365Error -Status 'config-error' -Message "$Label can't contain . or .. as a folder name. Nothing was sent.")
    }
    return (@($root) + $segments) -join '/'
}

function ConvertTo-TfvcVersion {
    # A changeset number from C123 or 123. 0 means the latest version. Throws before anything is sent.
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowEmptyString()][string]$Version, [string]$Label = 'The version')
    $text = ([string]$Version).Trim()
    if (-not $text -or $text -eq 'latest') { return 0 }
    if ($text -match '\A[Cc]?([1-9][0-9]{0,8})\z') { return [int]$Matches[1] }
    throw (New-D365Error -Status 'config-error' -Message "$Label must be a changeset number, such as C123. Leave it out for the latest version. Nothing was sent.")
}

function Get-TfvcLatestChangeset {
    # The number of the newest changeset. Every read of one command uses this number, so that two lists show the
    # same moment.
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $answer = Invoke-AdoRead -Session $Session -RelativeUrl 'tfvc/changesets?$top=1&api-version=7.1'
    $list = @(Get-AdoList -Answer $answer -Name value -What 'the newest changeset')
    $id = if ($list.Count -gt 0) { [string](Get-PropertyValue $list[0] 'changesetId' '') } else { '' }
    if ($id -notmatch '\A[1-9][0-9]{0,8}\z') {
        throw (New-D365Error -Status 'not-found' -Message "No TFVC changeset was found in this project, or this account can't read the code. Nothing was read.")
    }
    return [int]$id
}

function Read-TfvcItemList {
    # The items of one folder at one changeset: the folder itself and everything below it (Full), or only its direct
    # children (OneLevel). ChangesetId 0 reads the latest version. Deleted items are left out.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Path,
        [int]$ChangesetId,
        [ValidateSet('Full', 'OneLevel')][string]$Recursion = 'Full'
    )
    $query = "scopePath=$([uri]::EscapeDataString($Path))&recursionLevel=$Recursion"
    $where = $Path
    if ($ChangesetId -gt 0) {
        $query += "&versionDescriptor.versionType=changeset&versionDescriptor.version=$ChangesetId"
        $where = "$Path at changeset C$ChangesetId"
    }
    try {
        $answer = Invoke-AdoRead -Session $Session -RelativeUrl "tfvc/items?$query&api-version=7.1"
    } catch {
        if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
        # Azure DevOps answers 404 for a path that doesn't exist. Name the path, so that it doesn't look like "no files".
        throw (New-D365Error -Status 'not-found' -Message "Azure DevOps didn't find $where, or this account can't read it. Check the path. Nothing was read from it.")
    }
    $list = @(Get-AdoList -Answer $answer -Name value -What "the items of $Path")
    $count = [string](Get-PropertyValue $answer 'count' '')
    if ($count -match '\A[0-9]+\z' -and [long]$count -ne $answer['value'].Count) {
        throw (New-D365Error -Status 'failed' -Message "Azure DevOps returned $($answer['value'].Count) of $count items of $Path. The list isn't complete, so nothing is shown.")
    }
    foreach ($item in $list) {
        $itemPath = [string](Get-PropertyValue $item 'path' '')
        $isBelow = $itemPath.StartsWith("$Path/", [StringComparison]::OrdinalIgnoreCase)
        if ($itemPath -ne $Path -and -not $isBelow) {
            throw (New-D365Error -Status 'failed' -Message "Azure DevOps returned an item that isn't in $Path. Nothing is shown.")
        }
        if ([string](Get-PropertyValue $item 'deletionId' '0') -notin '', '0') { continue }
        $size = [string](Get-PropertyValue $item 'size' '')
        $encoding = [string](Get-PropertyValue $item 'encoding' '')
        [pscustomobject]@{
            Path = $itemPath
            Relative = $isBelow ? $itemPath.Substring($Path.Length + 1) : ''
            IsFolder = (Get-PropertyValue $item 'isFolder' $false) -eq $true
            IsBranch = (Get-PropertyValue $item 'isBranch' $false) -eq $true
            Hash = [string](Get-PropertyValue $item 'hashValue' '')          # MD5, base64
            Size = $size -match '\A[0-9]{1,18}\z' ? [long]$size : -1L        # -1: not in the answer
            Encoding = $encoding -match '\A-?[0-9]{1,6}\z' ? [int]$encoding : $null   # a code page; -1 is binary
            Changeset = [string](Get-PropertyValue $item 'version' '')
            Changed = Get-TfvcDate -Value (Get-PropertyValue $item 'changeDate')
        }
    }
}

function ConvertTo-TfvcFileMap {
    # Relative path -> file. TFVC paths aren't case-sensitive.
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Dictionary[string, object]])]
    param([AllowNull()][AllowEmptyCollection()][object[]]$Item)
    $single = @($Item | Where-Object { $null -ne $_ -and -not $_.IsFolder -and -not $_.Relative })
    if ($single.Count -gt 0) {
        throw (New-D365Error -Status 'config-error' -Message "$(Get-SafeText -Text $single[0].Path -MaxLength 300) is a file. Give the folder that it is in. Nothing was compared.")
    }
    $map = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in @($Item | Where-Object { $null -ne $_ -and -not $_.IsFolder -and $_.Relative })) { $map[$entry.Relative] = $entry }
    return , $map
}

function Get-TfvcGroup {
    <#
    .SYNOPSIS
        The package and model of an F&O file: the two folders below "Metadata" in its server path, such as
        ContosoExt/ContosoExt. Without a Metadata folder: the first folder below the compared folder, or (root).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Root)
    $segments = @($Path.Split('/'))
    $folders = @($segments | Select-Object -Skip 2 | Select-Object -SkipLast 1)   # below $/<project>, without the file name
    $index = [array]::FindIndex([string[]]$folders, [Predicate[string]] { param($name) $name -eq 'Metadata' })
    if ($index -ge 0) {
        $below = @($folders | Select-Object -Skip ($index + 1) | Select-Object -First 2)
        return $below.Count -gt 0 ? (ConvertTo-OneLine -Text ($below -join '/')) : 'Metadata'
    }
    $first = @($segments | Select-Object -Skip @($Root.Split('/')).Count | Select-Object -SkipLast 1 | Select-Object -First 1)
    return $first.Count -gt 0 ? (ConvertTo-OneLine -Text $first[0]) : '(root)'
}

function Get-TfvcTally {
    # Counts the rows by state, in total and for each group. Every number is counted, none is estimated.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Row,
        [Parameter(Mandatory)][System.Collections.Specialized.OrderedDictionary]$Column   # state -> column name
    )
    $totals = [ordered]@{}
    foreach ($state in $Column.get_Keys()) { $totals[$Column[$state]] = 0 }
    $groups = [System.Collections.Generic.SortedDictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in @($Row | Where-Object { $null -ne $_ })) {
        $name = $Column[$entry.State]
        $totals[$name]++
        if (-not $groups.ContainsKey($entry.Group)) {
            $counts = [ordered]@{ Group = $entry.Group }
            foreach ($state in $Column.get_Keys()) { $counts[$Column[$state]] = 0 }
            $groups[$entry.Group] = $counts
        }
        $groups[$entry.Group][$name]++
    }
    return [pscustomobject]@{ Totals = $totals; Groups = @($groups.Values | ForEach-Object { [pscustomobject]$_ }) }
}

function Get-TfvcMd5 {
    # The MD5 of bytes or of a local file, as base64: the form of hashValue in the answers of Azure DevOps.
    # MD5 only finds files that differ. It protects nothing here.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingBrokenHashAlgorithms', '', Justification = 'Azure DevOps gives an MD5 for each TFVC file. It is used to compare content, not for security.')]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyCollection()][byte[]]$Bytes, [string]$File)
    if ($File) {
        $stream = [IO.File]::Open($File, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { return [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData($stream)) } finally { $stream.Dispose() }
    }
    if ($null -eq $Bytes) { $Bytes = [byte[]]::new(0) }
    return [Convert]::ToBase64String([Security.Cryptography.MD5]::HashData($Bytes))
}

function Test-TfvcSameText {
    # True if two files have the same text when CR LF, CR and LF count as the same line ending. Nothing else is
    # ignored: a byte order mark or another encoding of the same text is still a difference in the decoded text.
    [CmdletBinding()]
    [OutputType([bool])]
    param([AllowEmptyCollection()][byte[]]$Left, [int]$LeftEncoding, [AllowEmptyCollection()][byte[]]$Right, [int]$RightEncoding)
    if ($null -eq $Left) { $Left = [byte[]]::new(0) }
    if ($null -eq $Right) { $Right = [byte[]]::new(0) }
    $leftText = [Text.Encoding]::GetEncoding($LeftEncoding).GetString($Left) -replace "`r`n?", "`n"
    $rightText = [Text.Encoding]::GetEncoding($RightEncoding).GetString($Right) -replace "`r`n?", "`n"
    return [string]::Equals($leftText, $rightText, [StringComparison]::Ordinal)
}

function Get-TfvcChangeKind {
    # One kind for each changed item, so that the counts add up. Azure DevOps sends flags such as "edit, merge".
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$ChangeType)
    $flags = @($ChangeType.ToLowerInvariant() -split '[^a-z]+' | Where-Object { $_ })
    if ($flags -contains 'sourcerename') { return 'renamed' }   # the old path of a renamed item; it also has "delete"
    if ($flags -contains 'delete') { return 'deleted' }
    if ($flags -contains 'rename' -or $flags -contains 'targetrename') { return 'renamed' }
    if (@($flags | Where-Object { $_ -in 'add', 'branch', 'undelete' }).Count -gt 0) { return 'added' }
    if (@($flags | Where-Object { $_ -in 'edit', 'encoding', 'rollback', 'property' }).Count -gt 0) { return 'edited' }
    if ($flags -contains 'merge') { return 'merge only' }       # merged, and the content didn't change
    return 'other'
}

function ConvertTo-TfvcChange {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Change)
    $item = Get-PropertyValue $Change 'item'
    $changeType = ConvertTo-OneLine -Text ([string](Get-PropertyValue $Change 'changeType' ''))
    $sources = @(Get-PropertyValue $Change 'mergeSources' @() | Where-Object { $null -ne $_ } | ForEach-Object {
            $from = [string](Get-PropertyValue $_ 'versionFrom' ''); $to = [string](Get-PropertyValue $_ 'versionTo' '')
            if ($from -match '\A[0-9]{1,9}\z' -and $to -match '\A[0-9]{1,9}\z') {
                [pscustomobject]@{
                    Path = [string](Get-PropertyValue $_ 'serverItem' ''); From = [int]$from; To = [int]$to
                    IsRename = (Get-PropertyValue $_ 'isRename' $false) -eq $true
                }
            } })
    return [pscustomobject]@{
        Path = [string](Get-PropertyValue $item 'path' '')
        IsFolder = (Get-PropertyValue $item 'isFolder' $false) -eq $true
        ChangeType = $changeType.ToLowerInvariant()
        Kind = Get-TfvcChangeKind -ChangeType $changeType
        IsMerge = $changeType -match '(?i)\b(merge|branch)\b'
        MergeSources = $sources
    }
}

function Read-TfvcChangesetNumber {
    # The numbers of the changesets that changed something in a folder, newest first: up to Max + 1 of them, so that
    # the caller sees when there are more. The pages are read until one is empty, because Microsoft doesn't
    # document the largest page.
    [CmdletBinding()]
    [OutputType([int[]])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Path,
        [int]$After,
        [Parameter(Mandatory)][int]$Max
    )
    $numbers = [System.Collections.Generic.SortedSet[int]]::new()
    $query = "searchCriteria.itemPath=$([uri]::EscapeDataString($Path))"
    if ($After -gt 0) { $query += "&searchCriteria.fromId=$After" }
    $skip = 0
    while ($numbers.Count -le $Max) {
        try {
            $answer = Invoke-AdoRead -Session $Session -RelativeUrl "tfvc/changesets?$query&`$top=100&`$skip=$skip&api-version=7.1"
        } catch {
            if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
            throw (New-D365Error -Status 'not-found' -Message "Azure DevOps didn't find $Path, or this account can't read it. Check the path. Nothing was read.")
        }
        $page = @(Get-AdoList -Answer $answer -Name value -What "the changesets of $Path")
        if ($page.Count -eq 0) { break }
        foreach ($entry in $page) {
            $number = [string](Get-PropertyValue $entry 'changesetId' '')
            # The service's filter may include the number itself, so it is checked here again.
            if ($number -match '\A[1-9][0-9]{0,8}\z' -and [int]$number -gt $After) { $null = $numbers.Add([int]$number) }
        }
        $skip += $page.Count
    }
    return @($numbers | Sort-Object -Descending | Select-Object -First ($Max + 1))   # callers wrap the result in @()
}

function Read-TfvcChangesetDetail {
    <#
    .SYNOPSIS
        One changeset with its comment, work items and all its changes in this project.
    .DESCRIPTION
        The first request gives up to 100 changes. If there are more, the pages of Get Changeset Changes are read
        until one is empty, because Microsoft doesn't document the largest page. Complete is false if the changes
        couldn't all be read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][int]$Id)
    try {
        $answer = Invoke-AdoRead -Session $Session -RelativeUrl "tfvc/changesets/$($Id)?includeWorkItems=true&maxChangeCount=100&maxCommentLength=2000&api-version=7.1"
    } catch {
        if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
        throw (New-D365Error -Status 'not-found' -Message "Changeset C$Id wasn't found in this project, or this account can't read it. Nothing was read.")
    }
    if ($answer -isnot [System.Collections.IDictionary] -or [string](Get-PropertyValue $answer 'changesetId' '') -ne [string]$Id) {
        throw (New-D365Error -Status 'failed' -Message "Azure DevOps returned an unexpected answer for changeset C$Id. Nothing is shown.")
    }
    $root = "`$/$($Session.Project)"
    $first = @(Get-PropertyValue $answer 'changes' @() | Where-Object { $null -ne $_ })
    $changes = @($first | Where-Object {
            $path = [string](Get-PropertyValue (Get-PropertyValue $_ 'item') 'path' '')
            $path -eq $root -or $path.StartsWith("$root/", [StringComparison]::OrdinalIgnoreCase) })
    $outside = $first.Count - $changes.Count
    $complete = $true
    $note = ''
    if ((Get-PropertyValue $answer 'hasMoreChanges' $false) -eq $true -or $first.Count -ge 100) {
        try {
            $all = [System.Collections.Generic.List[object]]::new()
            $allOutside = 0
            $skip = 0
            while ($true) {
                $page = Invoke-AdoChangesetChangeRead -Session $Session -ChangesetId $Id -Skip $skip -Top 500
                if ($page.Received -eq 0) { break }
                $all.AddRange([object[]]@($page.Changes))
                $allOutside += $page.Outside
                $skip += $page.Received
                if ($skip -ge $script:MaxChangesPerChangeset) {
                    $complete = $false
                    $note = "C$Id has more than $($script:MaxChangesPerChangeset) changes. Only the first $skip were read."
                    break
                }
            }
            $changes = $all.ToArray()
            $outside = $allOutside
        } catch {
            # The changeset itself was read, so this isn't a problem of the sign-in. Show what there is.
            $complete = $false
            $note = "C$Id has more than 100 changes, and the others couldn't be read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)"
        }
    }
    $comment = Get-SafeText -Text ([string](Get-PropertyValue $answer 'comment' '')) -MaxLength 500
    if ((Get-PropertyValue $answer 'commentTruncated' $false) -eq $true) { $comment += ' [cut]' }
    return [pscustomobject]@{
        Id = $Id
        Date = Get-TfvcDate -Value (Get-PropertyValue $answer 'createdDate')
        Author = Get-SafeText -Text ([string](Get-PropertyValue (Get-PropertyValue $answer 'author') 'displayName' '')) -MaxLength 80
        Comment = $comment
        WorkItems = @(Get-PropertyValue $answer 'workItems' @() | Where-Object { $null -ne $_ } | ForEach-Object {
                $workItemId = [string](Get-PropertyValue $_ 'id' '')
                if ($workItemId -match '\A[0-9]{1,9}\z') {
                    [pscustomobject]@{
                        Id = [int]$workItemId
                        Type = Get-SafeText -Text ([string](Get-PropertyValue $_ 'workItemType' '')) -MaxLength 40
                        State = Get-SafeText -Text ([string](Get-PropertyValue $_ 'state' '')) -MaxLength 40
                        Title = Get-SafeText -Text ([string](Get-PropertyValue $_ 'title' '')) -MaxLength 150
                    }
                } })
        Changes = @($changes | ForEach-Object { ConvertTo-TfvcChange -Change $_ })
        Outside = $outside; Complete = $complete; Note = $note
    }
}

#endregion

#region Branches and changesets

function Get-TfvcBranchList {
    <#
    .SYNOPSIS
        The TFVC branches of the project, and the folders and files directly in one folder. Read-only.
    .DESCRIPTION
        Many F&O projects use plain folders as branches. So the result has both: the branches that Azure DevOps
        knows, with their parent, and what is in -Path (default: the project's root folder).
        If only the branch list fails, the folders are still shown and the status is incomplete.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Path)
    $scope = Resolve-TfvcPath -Project $Session.Project -Path $Path
    $items = @(Read-TfvcItemList -Session $Session -Path $scope -Recursion OneLevel)
    $root = "`$/$($Session.Project)"
    $rows = [System.Collections.Generic.List[object]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $notes = [System.Collections.Generic.List[string]]::new()
    $status = 'ok'
    try {
        $answer = Invoke-AdoRead -Session $Session -RelativeUrl 'tfvc/branches?includeChildren=true&includeParent=true&api-version=7.1'
        $pending = [System.Collections.Generic.Stack[object]]::new()
        foreach ($branch in @(Get-AdoList -Answer $answer -Name value -What 'the branches')) { $pending.Push(@($branch, '')) }
        while ($pending.Count -gt 0 -and $rows.Count -lt 1000) {
            $branch, $parent = $pending.Pop()
            $branchPath = [string](Get-PropertyValue $branch 'path' '')
            foreach ($child in @(Get-PropertyValue $branch 'children' @() | Where-Object { $null -ne $_ })) { $pending.Push(@($child, $branchPath)) }
            if (-not $branchPath.StartsWith("$root/", [StringComparison]::OrdinalIgnoreCase) -or -not $seen.Add($branchPath)) { continue }
            $parentPath = [string](Get-PropertyValue (Get-PropertyValue $branch 'parent') 'path' $parent)
            $rows.Add([pscustomobject]@{
                    Kind = 'branch'; Path = Get-SafeText -Text $branchPath -MaxLength 300
                    Parent = Get-SafeText -Text $parentPath -MaxLength 300
                    Created = Get-TfvcDate -Value (Get-PropertyValue $branch 'createdDate'); LastChangeset = ''; LastChanged = ''
                })
        }
    } catch {
        if ((Get-D365ErrorStatus -ErrorRecord $_) -in $script:StopStatuses) { throw }
        $status = 'incomplete'
        $notes.Add("The branches weren't read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200) Only the folders are shown, and a folder can still be a branch.")
    }
    $branchCount = $rows.Count
    foreach ($item in $items) {
        if ($item.Path -eq $scope -or $seen.Contains($item.Path)) { continue }
        $rows.Add([pscustomobject]@{
                Kind = $item.IsBranch ? 'branch' : ($item.IsFolder ? 'folder' : 'file')
                Path = Get-SafeText -Text $item.Path -MaxLength 300; Parent = ''; Created = ''
                LastChangeset = $item.Changeset ? "C$($item.Changeset)" : ''; LastChanged = $item.Changed
            })
    }
    if ($status -eq 'ok' -and $branchCount -eq 0) { $notes.Add('Azure DevOps knows no branches in this project: the code is in plain folders.') }
    return [pscustomobject]@{
        Folder = $scope; Rows = @($rows | Sort-Object Path); Branches = $status -eq 'ok' ? $branchCount : 'not read'
        Status = $status; Note = $notes -join ' '
    }
}

function Get-TfvcChangeset {
    <#
    .SYNOPSIS
        One changeset: comment, author, linked work items, and its changed files with counts by kind. Read-only.
    .DESCRIPTION
        Every item has one kind (added, edited, deleted, renamed, merge only, other), so the counts add up to the
        number of items. Files of other projects in the same changeset are counted, never shown.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Id,
        [ValidateRange(1, 5000)][int]$First = 200
    )
    $number = ConvertTo-TfvcVersion -Version $Id -Label 'The changeset'
    if ($number -eq 0) { throw (New-D365Error -Status 'config-error' -Message 'Give the changeset number, such as C123. Nothing was sent.') }
    $detail = Read-TfvcChangesetDetail -Session $Session -Id $number
    $root = "`$/$($Session.Project)"
    $rows = @($detail.Changes | ForEach-Object {
            [pscustomobject]@{
                State = $_.Kind; Change = Get-SafeText -Text $_.ChangeType -MaxLength 60; Item = $_.IsFolder ? 'folder' : 'file'
                Group = Get-TfvcGroup -Path $_.Path -Root $root; Path = Get-SafeText -Text $_.Path -MaxLength 300
            } } | Sort-Object Path)
    $column = [ordered]@{ added = 'Added'; edited = 'Edited'; deleted = 'Deleted'; renamed = 'Renamed'; 'merge only' = 'MergeOnly'; other = 'Other' }
    $tally = Get-TfvcTally -Row $rows -Column $column
    $notes = [System.Collections.Generic.List[string]]::new()
    if ($detail.Note) { $notes.Add($detail.Note) }
    if ($detail.Outside -gt 0) { $notes.Add("$($detail.Outside) changed items are in other projects and aren't shown.") }
    if ($rows.Count -gt $First) { $notes.Add("Only the first $First of $($rows.Count) items are listed. The counts are for all of them. Use a larger -First.") }
    return [pscustomobject]@{
        Changeset = "C$number"; Date = $detail.Date; Author = $detail.Author; Comment = $detail.Comment
        WorkItems = $detail.WorkItems; Items = $rows.Count; FromMerge = @($detail.Changes | Where-Object IsMerge).Count
        Totals = $tally.Totals; Groups = $tally.Groups; Rows = @($rows | Select-Object -First $First)
        Url = "$($Session.WebUrl)/_versionControl/changeset/$number"
        Status = $detail.Complete ? 'ok' : 'incomplete'; Note = $notes -join ' '
    }
}

#endregion

#region Comparing

function Compare-TfvcFolder {
    <#
    .SYNOPSIS
        The files that differ between two folders or branches on the server, by package and model. Read-only.
    .DESCRIPTION
        Both lists are read at one changeset, and files are matched by their path below each folder. Content is
        compared with the MD5 that Azure DevOps keeps for each file, so nothing is downloaded. The same folder at
        two changesets works too.
        -IgnoreLineEndings downloads the files whose MD5 differs, up to a limit, and compares their text with all
        line endings as LF. Files that couldn't be checked that way are counted apart, never as "different" or "same".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target,
        [string]$SourceVersion,
        [string]$TargetVersion,
        [switch]$IgnoreLineEndings,
        [ValidateRange(1, 5000)][int]$First = 200
    )
    $sourcePath = Resolve-TfvcPath -Project $Session.Project -Path $Source -Label 'The first folder'
    $targetPath = Resolve-TfvcPath -Project $Session.Project -Path $Target -Label 'The second folder'
    $sourceChangeset = ConvertTo-TfvcVersion -Version $SourceVersion -Label 'The version of the first folder'
    $targetChangeset = ConvertTo-TfvcVersion -Version $TargetVersion -Label 'The version of the second folder'
    if ($sourcePath -eq $targetPath -and $sourceChangeset -eq $targetChangeset) {
        throw (New-D365Error -Status 'config-error' -Message 'Both sides are the same folder at the same version. Nothing was sent.')
    }
    if ($sourceChangeset -eq 0 -or $targetChangeset -eq 0) {
        $latest = Get-TfvcLatestChangeset -Session $Session
        if ($sourceChangeset -eq 0) { $sourceChangeset = $latest }
        if ($targetChangeset -eq 0) { $targetChangeset = $latest }
    }
    $sourceFiles = ConvertTo-TfvcFileMap -Item @(Read-TfvcItemList -Session $Session -Path $sourcePath -ChangesetId $sourceChangeset)
    $targetFiles = ConvertTo-TfvcFileMap -Item @(Read-TfvcItemList -Session $Session -Path $targetPath -ChangesetId $targetChangeset)

    $names = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $sourceFiles.Keys) { $null = $names.Add($name) }
    foreach ($name in $targetFiles.Keys) { $null = $names.Add($name) }
    $notes = [System.Collections.Generic.List[string]]::new()
    $checked = 0
    $firstError = ''
    $rows = foreach ($name in $names) {
        $left = $null; $right = $null
        $null = $sourceFiles.TryGetValue($name, [ref]$left)
        $null = $targetFiles.TryGetValue($name, [ref]$right)
        $state = if ($null -eq $right) { 'only in the first' }
        elseif ($null -eq $left) { 'only in the second' }
        elseif ($left.Hash -and $right.Hash) { $left.Hash -ceq $right.Hash ? 'same' : 'different' }
        elseif ($left.Size -ge 0 -and $right.Size -ge 0 -and $left.Size -ne $right.Size) { 'different' }
        else { 'not compared' }
        $isText = $null -ne $left -and $null -ne $right -and $null -ne $left.Encoding -and $null -ne $right.Encoding -and
        $left.Encoding -ge 0 -and $right.Encoding -ge 0
        if ($IgnoreLineEndings -and $state -eq 'different' -and $isText) {
            # A file without a known size counts as too large: it is never downloaded without a limit.
            $fits = $left.Size -ge 0 -and $right.Size -ge 0 -and $left.Size -le $script:MaxLineEndingBytes -and $right.Size -le $script:MaxLineEndingBytes
            $state = 'different, line endings not checked'
            if ($fits -and $checked -lt $script:MaxLineEndingChecks -and -not $firstError) {
                $checked++
                try {
                    $leftBytes = Invoke-AdoTfvcDownload -Session $Session -Path $left.Path -ChangesetId $sourceChangeset -MaxBytes $script:MaxLineEndingBytes -Md5 $left.Hash
                    $rightBytes = Invoke-AdoTfvcDownload -Session $Session -Path $right.Path -ChangesetId $targetChangeset -MaxBytes $script:MaxLineEndingBytes -Md5 $right.Hash
                    $isSame = Test-TfvcSameText -Left $leftBytes -LeftEncoding $left.Encoding -Right $rightBytes -RightEncoding $right.Encoding
                    $state = $isSame ? 'only line endings differ' : 'different'
                } catch {
                    # After the first failed download, no more files are downloaded: the same error would repeat.
                    $firstError = Get-SafeText -Text $_.Exception.Message -MaxLength 200
                }
            }
        }
        $anySide = $null -ne $left ? $left : $right
        [pscustomobject]@{
            State = $state; Group = Get-TfvcGroup -Path $anySide.Path -Root ($null -ne $left ? $sourcePath : $targetPath)
            Path = Get-SafeText -Text $name -MaxLength 300
            FirstChangeset = $null -ne $left -and $left.Changeset ? "C$($left.Changeset)" : ''
            SecondChangeset = $null -ne $right -and $right.Changeset ? "C$($right.Changeset)" : ''
        }
    }
    $rows = @($rows)
    $column = [ordered]@{
        'only in the first' = 'OnlyInFirst'; 'only in the second' = 'OnlyInSecond'; 'different' = 'Different'
        'only line endings differ' = 'OnlyLineEndings'; 'different, line endings not checked' = 'LineEndingsNotChecked'
        'not compared' = 'NotCompared'; 'same' = 'Same'
    }
    $tally = Get-TfvcTally -Row $rows -Column $column
    $differing = @($rows | Where-Object State -NE 'same')
    $status = 'ok'
    if ($tally.Totals.NotCompared -gt 0) {
        $status = 'incomplete'
        $notes.Add("$($tally.Totals.NotCompared) files have the same size or no size, and Azure DevOps gave no MD5 for them: they weren't compared.")
    }
    if ($tally.Totals.LineEndingsNotChecked -gt 0) {
        $status = 'incomplete'
        $notes.Add("$($tally.Totals.LineEndingsNotChecked) files differ, but weren't checked for line endings: only $($script:MaxLineEndingChecks) files of up to $($script:MaxLineEndingBytes / 1MB) MB are downloaded$(if ($firstError) { ", and a download failed: $firstError" }).")
    }
    if ($IgnoreLineEndings) { $notes.Add('Binary files are compared as they are.') }
    if ($rows.Count -eq 0) { $notes.Add('Both folders have no files.') }
    if ($differing.Count -gt $First) { $notes.Add("Only the first $First of $($differing.Count) files are listed. The counts are for all files. Use a larger -First.") }
    return [pscustomobject]@{
        First = $sourcePath; FirstVersion = "C$sourceChangeset"; FirstFiles = $sourceFiles.Count
        Second = $targetPath; SecondVersion = "C$targetChangeset"; SecondFiles = $targetFiles.Count
        Totals = $tally.Totals
        Groups = @($tally.Groups | Where-Object { $group = $_; @($column.Values | Where-Object { $_ -ne 'Same' -and $group.$_ -gt 0 }).Count -gt 0 })
        GroupsWithoutDifference = @($tally.Groups | Where-Object { $group = $_; @($column.Values | Where-Object { $_ -ne 'Same' -and $group.$_ -gt 0 }).Count -eq 0 }).Count
        Rows = @($differing | Select-Object -First $First)
        Status = $status; Note = $notes -join ' '
    }
}

function Compare-TfvcLocalFolder {
    <#
    .SYNOPSIS
        Compares a folder on this computer with a server folder at one version: changed, missing and extra files.
        Read-only: no local file and nothing on the server is changed.
    .DESCRIPTION
        The local files are read first, so a wrong folder sends nothing. Content is compared with the MD5 that Azure
        DevOps keeps for each file. TFVC's own $tf folders are left out.
        "Changed" means: different from the server at that version. It can be a local edit, or a local copy that is
        older or newer than that version. Only Visual Studio or tf.exe knows the pending changes of a workspace.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$LocalFolder,
        [Parameter(Mandatory)][string]$Path,
        [string]$Version,
        [ValidateRange(1, 5000)][int]$First = 200
    )
    $serverPath = Resolve-TfvcPath -Project $Session.Project -Path $Path -Label 'The server folder'
    $changeset = ConvertTo-TfvcVersion -Version $Version
    if (-not [IO.Path]::IsPathFullyQualified($LocalFolder) -or -not (Test-Path -LiteralPath $LocalFolder -PathType Container)) {
        throw (New-D365Error -Status 'config-error' -Message "The local folder wasn't found. Give its full path. Nothing was sent.")
    }
    $localRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($LocalFolder))
    $localFiles = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $options = [IO.EnumerationOptions]::new()
    $options.RecurseSubdirectories = $true
    $options.AttributesToSkip = [IO.FileAttributes]::ReparsePoint   # hidden files count; links aren't followed
    $options.IgnoreInaccessible = $false
    try {
        foreach ($file in [IO.Directory]::EnumerateFiles($localRoot, '*', $options)) {
            $relative = $file.Substring($localRoot.Length + 1).Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
            if (@($relative.Split('/') | Where-Object { $_ -eq '$tf' }).Count -gt 0) { continue }
            $localFiles[$relative] = $file
            if ($localFiles.Count -gt $script:MaxLocalFiles) {
                throw (New-D365Error -Status 'limit-reached' -Message "The local folder has more than $($script:MaxLocalFiles) files. Give a smaller folder. Nothing was sent.")
            }
        }
    } catch {
        if ($_.Exception.Data['D365Status']) { throw }
        throw (New-D365Error -Status 'failed' -Message "The local folder couldn't be read completely: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200) Nothing was sent.")
    }

    if ($changeset -eq 0) { $changeset = Get-TfvcLatestChangeset -Session $Session }
    $serverItems = @(Read-TfvcItemList -Session $Session -Path $serverPath -ChangesetId $changeset)
    if (@($serverItems | Where-Object { $_.Path -eq $serverPath -and -not $_.IsFolder }).Count -gt 0) {
        throw (New-D365Error -Status 'config-error' -Message "$serverPath is a file. Give the server folder that the local folder is a copy of.")
    }
    $serverFiles = ConvertTo-TfvcFileMap -Item $serverItems
    $names = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $serverFiles.Keys) { $null = $names.Add($name) }
    foreach ($name in $localFiles.Keys) { $null = $names.Add($name) }
    $rows = @(foreach ($name in $names) {
            $server = $null; $local = $null
            $null = $serverFiles.TryGetValue($name, [ref]$server)
            $null = $localFiles.TryGetValue($name, [ref]$local)
            $localChanged = ''
            $state = if ($null -eq $local) { 'missing' } elseif ($null -eq $server) { 'extra' } else {
                try {
                    $info = [IO.FileInfo]::new($local)
                    $localChanged = $info.LastWriteTimeUtc.ToString("yyyy-MM-dd'T'HH:mm'Z'", [cultureinfo]::InvariantCulture)
                    if ($server.Size -ge 0 -and $info.Length -ne $server.Size) { 'changed' }
                    elseif (-not $server.Hash) { 'not compared' }
                    elseif ((Get-TfvcMd5 -File $local) -ceq $server.Hash) { 'same' } else { 'changed' }
                } catch { 'not compared' }   # the file is locked or can't be read
            }
            [pscustomobject]@{
                State = $state; Group = Get-TfvcGroup -Path "$serverPath/$name" -Root $serverPath
                Path = Get-SafeText -Text $name -MaxLength 300
                ServerChangeset = $null -ne $server -and $server.Changeset ? "C$($server.Changeset)" : ''
                ServerChanged = $null -ne $server ? $server.Changed : ''; LocalChanged = $localChanged
            }
        })
    $column = [ordered]@{ changed = 'Changed'; missing = 'Missing'; extra = 'Extra'; 'not compared' = 'NotCompared'; same = 'Same' }
    $tally = Get-TfvcTally -Row $rows -Column $column
    $differing = @($rows | Where-Object State -NE 'same')
    $notes = [System.Collections.Generic.List[string]]::new()
    $notes.Add("Changed means different from the server at C${changeset}: a local edit, or a local copy of another version. Missing: on the server, not here. Extra: here, not on the server.")
    $status = 'ok'
    if ($tally.Totals.NotCompared -gt 0) {
        $status = 'incomplete'
        $notes.Add("$($tally.Totals.NotCompared) files weren't compared: the local file couldn't be read, or Azure DevOps gave no MD5.")
    }
    if ($differing.Count -gt $First) { $notes.Add("Only the first $First of $($differing.Count) files are listed. The counts are for all files. Use a larger -First.") }
    return [pscustomobject]@{
        LocalFolder = $localRoot; LocalFiles = $localFiles.Count; Server = $serverPath; ServerVersion = "C$changeset"; ServerFiles = $serverFiles.Count
        Totals = $tally.Totals
        Groups = @($tally.Groups | Where-Object { $_.Changed + $_.Missing + $_.Extra + $_.NotCompared -gt 0 })
        Rows = @($differing | Select-Object -First $First)
        Status = $status; Note = $notes -join ' '
    }
}

#endregion

#region Merges

function Get-TfvcMergeStatus {
    <#
    .SYNOPSIS
        For the newest changesets of one branch or folder: is there a record that they were merged into another one,
        and do their files differ between the two now? Read-only.
    .DESCRIPTION
        The REST API has no list of merge candidates. This function reads two other things:
        1. Merge records. Each change of a merge in the target can name its source file and a range of source
           versions (mergeSources). A source changeset is "merged" if every one of its items in the source folder is
           in such a range, "partly merged" if some are, and has "no merge record" if none is. If the target has
           merge changes that name no source, the answer is "unknown" instead: Microsoft documents mergeSources only
           for renames and new branches.
        2. Content now. For each file of the changeset: is its content now the same in both folders (the MD5 that
           Azure DevOps keeps)? "0 of 5" with "no merge record" means the content arrived in another way, or was
           changed back.
        It can be wrong where only "tf merge /candidate" (Visual Studio, Windows) is right: items that were renamed
        after the changeset, changesets older than the ones checked, and merges that were recorded in a way that
        the changes don't show.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target,
        [ValidateRange(1, 100)][int]$First = 25
    )
    $sourcePath = Resolve-TfvcPath -Project $Session.Project -Path $Source -Label 'The source'
    $targetPath = Resolve-TfvcPath -Project $Session.Project -Path $Target -Label 'The target'
    if ($sourcePath -eq $targetPath) { throw (New-D365Error -Status 'config-error' -Message 'The source and the target are the same folder. Nothing was sent.') }
    $isBelow = { param([string]$Item, [string]$Folder) $Item -eq $Folder -or $Item.StartsWith("$Folder/", [StringComparison]::OrdinalIgnoreCase) }
    $notes = [System.Collections.Generic.List[string]]::new()
    $status = 'ok'

    # 1. The newest changesets of the source.
    $sourceIds = @(Read-TfvcChangesetNumber -Session $Session -Path $sourcePath -Max $First)
    if ($sourceIds.Count -eq 0) {
        throw (New-D365Error -Status 'not-found' -Message "No changesets were found under $sourcePath, or this account can't read them.")
    }
    $hasMore = $sourceIds.Count -gt $First
    $sourceIds = @($sourceIds | Select-Object -First $First)
    $oldest = $sourceIds[-1]

    # 2. The changesets of the target since then, and the merge records in them.
    $targetIds = @(Read-TfvcChangesetNumber -Session $Session -Path $targetPath -After $oldest -Max $script:MaxTargetChangesets)
    $readFrom = 0   # source changesets below this number can have merges that weren't read
    if ($targetIds.Count -gt $script:MaxTargetChangesets) {
        $targetIds = @($targetIds | Select-Object -First $script:MaxTargetChangesets)
        $readFrom = $targetIds[-1]
        $status = 'incomplete'
        $notes.Add("The target has more than $($script:MaxTargetChangesets) changesets since C$oldest. Merge records were read only from C$readFrom on.")
    }
    $ranges = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $rollbacks = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase)   # target path -> newest rollback
    $rolledBackIds = [System.Collections.Generic.List[string]]::new()
    $mergeChanges = 0
    $withoutSource = 0
    $targetNotRead = [System.Collections.Generic.List[string]]::new()
    foreach ($id in $targetIds) {
        try {
            $detail = Read-TfvcChangesetDetail -Session $Session -Id $id
        } catch {
            if ((Get-D365ErrorStatus -ErrorRecord $_) -in $script:StopStatuses) { throw }
            $targetNotRead.Add("C$id")
            continue
        }
        if (-not $detail.Complete) { $targetNotRead.Add("C$id (partly)") }
        foreach ($change in @($detail.Changes | Where-Object { $_.ChangeType -match '\brollback\b' -and -not $_.IsMerge })) {
            if (-not $rollbacks.ContainsKey($change.Path) -or $rollbacks[$change.Path] -lt $id) { $rollbacks[$change.Path] = $id }
        }
        foreach ($change in @($detail.Changes | Where-Object { $_.IsMerge -and (& $isBelow $_.Path $targetPath) })) {
            $mergeChanges++
            $sources = @($change.MergeSources | Where-Object { -not $_.IsRename })
            if ($sources.Count -eq 0) { $withoutSource++ }
            foreach ($mergeSource in @($sources | Where-Object { & $isBelow $_.Path $sourcePath })) {
                if (-not $ranges.ContainsKey($mergeSource.Path)) { $ranges[$mergeSource.Path] = [System.Collections.Generic.List[object]]::new() }
                $ranges[$mergeSource.Path].Add([pscustomobject]@{ From = $mergeSource.From; To = $mergeSource.To; In = $id; Target = $change.Path })
            }
        }
    }
    if ($targetNotRead.Count -gt 0) {
        $status = 'incomplete'
        $notes.Add("$($targetNotRead.Count) changesets of the target couldn't be read completely: $(@($targetNotRead | Select-Object -First 10) -join ', ').")
    }
    if ($withoutSource -gt 0) {
        $status = 'incomplete'
        $notes.Add("$withoutSource of $mergeChanges merge changes in the target don't name their source, so a changeset without a merge record is shown as unknown.")
    }

    # 3. The files of both folders now, for the content.
    $sourceFiles = $null; $targetFiles = $null
    try {
        $latest = Get-TfvcLatestChangeset -Session $Session
        $sourceFiles = ConvertTo-TfvcFileMap -Item @(Read-TfvcItemList -Session $Session -Path $sourcePath -ChangesetId $latest)
        $targetFiles = ConvertTo-TfvcFileMap -Item @(Read-TfvcItemList -Session $Session -Path $targetPath -ChangesetId $latest)
    } catch {
        if ((Get-D365ErrorStatus -ErrorRecord $_) -in @($script:StopStatuses + 'config-error')) { throw }
        $sourceFiles = $null
        $status = 'incomplete'
        $notes.Add("The files of the two folders weren't read, so DifferentNow is not read: $(Get-SafeText -Text $_.Exception.Message -MaxLength 200)")
    }

    # 4. Each changeset of the source.
    $rows = @(foreach ($id in $sourceIds) {
            try {
                $detail = Read-TfvcChangesetDetail -Session $Session -Id $id
            } catch {
                if ((Get-D365ErrorStatus -ErrorRecord $_) -in $script:StopStatuses) { throw }
                [pscustomobject]@{
                    Changeset = "C$id"; Date = ''; Author = ''; Comment = 'not read'; WorkItems = 'not read'; Items = 'not read'
                    MergeRecord = 'not read'; MergedIn = ''; DifferentNow = 'not read'
                }
                continue
            }
            $items = @($detail.Changes | Where-Object { & $isBelow $_.Path $sourcePath })
            # A rename is two items: the merge record is at the new path, so the old path doesn't need its own.
            $needed = @($items | Where-Object { $_.ChangeType -notmatch 'sourcerename' })
            if ($needed.Count -eq 0) { $needed = $items }
            $covered = 0
            $rolledBack = 0
            $mergedIn = [System.Collections.Generic.SortedSet[int]]::new()
            foreach ($item in $needed) {
                $found = $null
                if (-not $ranges.TryGetValue($item.Path, [ref]$found)) { continue }
                $hits = @($found | Where-Object { $_.From -le $id -and $id -le $_.To })
                # "tf rollback" of a merge makes the changeset a candidate again, except with /keepmergehistory:
                # https://learn.microsoft.com/azure/devops/repos/tfvc/rollback-command-team-foundation-version-control
                $standing = @($hits | Where-Object { -not $rollbacks.ContainsKey($_.Target) -or $rollbacks[$_.Target] -le $_.In })
                if ($hits.Count -gt 0 -and $standing.Count -eq 0) { $rolledBack++ }
                if ($hits.Count -gt 0) { $covered++; foreach ($hit in $hits) { $null = $mergedIn.Add($hit.In) } }
            }
            $record = if ($rolledBack -gt 0) { 'unknown' }
            elseif ($needed.Count -gt 0 -and $covered -eq $needed.Count) { $detail.Complete ? 'merged' : 'not read' }
            elseif ($covered -gt 0) { 'partly merged' }
            elseif ($id -lt $readFrom -or $targetNotRead.Count -gt 0) { 'not read' }
            elseif ($withoutSource -gt 0) { 'unknown' }
            else { 'no merge record' }
            if ($rolledBack -gt 0) { $rolledBackIds.Add("C$id") }
            if (-not $detail.Complete) {
                $status = 'incomplete'
                $notes.Add($detail.Note)
                if ($record -eq 'no merge record') { $record = 'not read' }
            }

            $differentNow = 'not read'
            if ($null -ne $sourceFiles) {
                $files = @($items | Where-Object { -not $_.IsFolder -and $_.Path.Length -gt $sourcePath.Length })
                $different = 0
                $unknown = 0
                foreach ($file in $files) {
                    $relative = $file.Path.Substring($sourcePath.Length + 1)
                    $left = $null; $right = $null
                    $null = $sourceFiles.TryGetValue($relative, [ref]$left)
                    $null = $targetFiles.TryGetValue($relative, [ref]$right)
                    if ($null -eq $left -and $null -eq $right) { continue }   # deleted in both
                    if ($null -eq $left -or $null -eq $right) { $different++ }
                    elseif ($left.Hash -and $right.Hash) { if ($left.Hash -cne $right.Hash) { $different++ } }
                    elseif ($left.Size -ge 0 -and $right.Size -ge 0 -and $left.Size -ne $right.Size) { $different++ }
                    else { $unknown++ }
                }
                $differentNow = "$different of $($files.Count)$(if ($unknown) { ", $unknown not compared" })"
            }
            [pscustomobject]@{
                Changeset = "C$id"; Date = $detail.Date; Author = $detail.Author; Comment = Get-SafeText -Text $detail.Comment -MaxLength 120
                WorkItems = @($detail.WorkItems | ForEach-Object Id) -join ', '; Items = $items.Count
                MergeRecord = $record; MergedIn = @($mergedIn | ForEach-Object { "C$_" }) -join ', '; DifferentNow = $differentNow
            }
        })
    $totals = [ordered]@{ Merged = 0; PartlyMerged = 0; NoMergeRecord = 0; Unknown = 0; NotRead = 0 }
    foreach ($row in $rows) {
        $key = switch -Wildcard ($row.MergeRecord) { 'merged*' { 'Merged' } 'partly*' { 'PartlyMerged' } 'no merge*' { 'NoMergeRecord' } 'unknown*' { 'Unknown' } default { 'NotRead' } }
        $totals[$key]++
    }
    if ($totals.NotRead -gt 0) { $status = 'incomplete' }
    if ($rolledBackIds.Count -gt 0) {
        $status = 'incomplete'
        $notes.Add("Files of these changesets were rolled back in the target after the merge: $($rolledBackIds -join ', '). They are unknown, because the REST API doesn't show whether they have to be merged again.")
    }
    $notes.Insert(0, "Checked: the newest $($sourceIds.Count) changesets of the source, C$oldest to C$($sourceIds[0])$(if ($hasMore) { '. Older changesets weren''t checked: use a larger -First (up to 100)' }). " +
        "Merge records come from $($targetIds.Count) changesets of the target with $mergeChanges merge changes. " +
        'The REST API has no list of merge candidates: only "tf merge /candidate" (Visual Studio, Windows) is exact, also for renamed items and older changesets.')
    return [pscustomobject]@{
        Source = $sourcePath; Target = $targetPath; Checked = $sourceIds.Count; MoreChangesets = $hasMore
        TargetChangesetsRead = $targetIds.Count; MergeChanges = $mergeChanges; MergeChangesWithoutSource = $withoutSource
        Totals = $totals; Rows = $rows; Status = $status; Note = $notes -join ' '
    }
}

#endregion

#region Saving a copy for reading

function Test-TfvcIsInside {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Folder)
    $folderPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Folder))
    $fullPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    return $fullPath -eq $folderPath -or $fullPath.StartsWith($folderPath + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
}

function Assert-TfvcDestination {
    # The folder for a download: new or empty, not in the project folder, and not in a TFVC workspace on this
    # computer (a local workspace has a $tf folder at its top). A server workspace can't be seen here: the skill asks.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Destination, [string]$ProjectFolder)
    if (-not [IO.Path]::IsPathFullyQualified($Destination)) {
        throw (New-D365Error -Status 'config-error' -Message 'The destination must be a full path. Nothing was sent or saved.')
    }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Destination))
    if (Test-Path -LiteralPath $full -PathType Leaf) {
        throw (New-D365Error -Status 'config-error' -Message 'The destination is a file. Give a new folder. Nothing was sent or saved.')
    }
    if ((Test-Path -LiteralPath $full) -and @([IO.Directory]::EnumerateFileSystemEntries($full) | Select-Object -First 1).Count -gt 0) {
        throw (New-D365Error -Status 'config-error' -Message "The destination folder isn't empty. Nothing is ever overwritten: give a new folder. Nothing was sent or saved.")
    }
    if ($ProjectFolder -and (Test-TfvcIsInside -Path $full -Folder $ProjectFolder)) {
        throw (New-D365Error -Status 'config-error' -Message 'The destination is in the project folder, where TFVC folders can be mapped. Give a folder outside it, or leave -Destination out. Nothing was sent or saved.')
    }
    for ($current = $full; $current; $current = [IO.Path]::GetDirectoryName($current)) {
        # A link can lead into a workspace or the project folder, so its target is checked too.
        $link = [IO.DirectoryInfo]::new($current).LinkTarget ? [IO.Directory]::ResolveLinkTarget($current, $true) : $null
        if ($link) {
            $null = Assert-TfvcDestination -Destination ($link.FullName + $full.Substring($current.Length)) -ProjectFolder $ProjectFolder
        }
        if (Test-Path -LiteralPath (Join-Path $current '$tf')) {
            throw (New-D365Error -Status 'config-error' -Message "The destination is in a TFVC workspace ($current has a `$tf folder). A download there would look like new files to check in. Nothing was sent or saved.")
        }
    }
    return $full
}

function Get-TfvcLocalPath {
    # The local path for a server file below the download folder, or '' if its name can't be used on this computer
    # or would leave the folder.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Relative)
    $invalid = [IO.Path]::GetInvalidFileNameChars()
    $path = $Root
    foreach ($segment in $Relative.Split('/')) {
        if ($segment -in '', '.', '..' -or $segment.IndexOfAny($invalid) -ge 0 -or $segment -match '[:\\\p{Cc}\p{Cf}]|[ .]\z') { return '' }
        # Windows device names, also with an extension. .NET can create them, but other programs can't open or delete them.
        if ($segment -match '\A(con|prn|aux|nul|conin\$|conout\$|com[0-9\u00B9\u00B2\u00B3]|lpt[0-9\u00B9\u00B2\u00B3])\s*(\.|\z)') { return '' }
        $path = Join-Path $path $segment
    }
    $full = [IO.Path]::GetFullPath($path)
    if (-not $full.StartsWith($Root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal)) { return '' }
    return $full
}

function Save-TfvcItem {
    <#
    .SYNOPSIS
        Saves one file, or a folder with everything below it, at one version into a new folder on this computer,
        for reading. Nothing on the server changes.
    .DESCRIPTION
        It isn't "get latest": the copy belongs to no workspace, and Visual Studio doesn't know it.
        The destination is a new or empty folder, never in the project folder and never in a TFVC workspace. No file
        is ever overwritten. Without -Destination, the folder is d365-skills/data/tfvc/<name>-C<changeset>-<time> in
        the user's local application data. The files contain client code.
        The number of files and their total size are checked against the limits before the first download, and the
        size again while downloading. Each file is checked against the MD5 from Azure DevOps. A file that can't be
        saved is listed, and the status is incomplete.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'It only creates new files in a new folder.')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Session,
        [Parameter(Mandatory)][string]$Path,
        [string]$Version,
        [string]$Destination,
        [string]$ProjectFolder,
        [ValidateRange(1, 20000)][int]$MaxFiles = 2000,
        [ValidateRange(1, 2000)][int]$MaxMegabytes = 200
    )
    $serverPath = Resolve-TfvcPath -Project $Session.Project -Path $Path
    $changeset = ConvertTo-TfvcVersion -Version $Version
    if ($Destination) { $folder = Assert-TfvcDestination -Destination $Destination -ProjectFolder $ProjectFolder }
    if ($changeset -eq 0) { $changeset = Get-TfvcLatestChangeset -Session $Session }
    if (-not $Destination) {
        $leaf = ($serverPath.Split('/')[-1] -replace '[^A-Za-z0-9_.-]', '_').Trim('.')
        $name = '{0}-C{1}-{2}' -f ($leaf.Length -gt 40 ? $leaf.Substring(0, 40) : $leaf), $changeset, (Get-Date).ToString('yyyyMMdd-HHmmss', [cultureinfo]::InvariantCulture)
        $folder = Assert-TfvcDestination -Destination (Join-Path -Path (Get-D365DataFolder -Name 'data') -ChildPath 'tfvc' -AdditionalChildPath $name) -ProjectFolder $ProjectFolder
    }

    $files = @(Read-TfvcItemList -Session $Session -Path $serverPath -ChangesetId $changeset | Where-Object { -not $_.IsFolder } | Sort-Object Path)
    if ($files.Count -eq 0) {
        throw (New-D365Error -Status 'not-found' -Message "$serverPath has no files at changeset C$changeset. Nothing was saved.")
    }
    $limit = [long]$MaxMegabytes * 1MB
    $listed = [long]0
    foreach ($file in $files) { if ($file.Size -gt 0) { $listed += $file.Size } }
    if ($files.Count -gt $MaxFiles) {
        throw (New-D365Error -Status 'limit-reached' -Message "$serverPath has $($files.Count) files at C$changeset. The limit is $MaxFiles (-MaxFiles). Give a smaller folder or a larger limit. Nothing was saved.")
    }
    if ($listed -gt $limit) {
        throw (New-D365Error -Status 'limit-reached' -Message "$serverPath has $([Math]::Ceiling($listed / 1MB)) MB in $($files.Count) files at C$changeset. The limit is $MaxMegabytes MB (-MaxMegabytes). Give a smaller folder or a larger limit. Nothing was saved.")
    }

    $isNewFolder = -not (Test-Path -LiteralPath $folder)
    $null = New-Item -ItemType Directory -Path $folder -Force
    $notSaved = [System.Collections.Generic.List[string]]::new()
    $saved = 0; $written = [long]0; $verified = 0; $stopReason = ''; $lastFile = ''
    foreach ($file in $files) {
        $relative = $file.Relative ? $file.Relative : $file.Path.Split('/')[-1]
        $shown = Get-SafeText -Text $relative -MaxLength 200
        if ($stopReason) { $notSaved.Add("${shown}: $stopReason"); continue }
        $localPath = Get-TfvcLocalPath -Root $folder -Relative $relative
        if (-not $localPath) { $notSaved.Add("${shown}: its name can't be used on this computer"); continue }
        if ($file.Size -gt $script:MaxDownloadBytes) { $notSaved.Add("${shown}: larger than $($script:MaxDownloadBytes / 1MB) MB"); continue }
        try {
            $bytes = Invoke-AdoTfvcDownload -Session $Session -Path $file.Path -ChangesetId $changeset -MaxBytes $script:MaxDownloadBytes -Md5 $file.Hash
            if ($null -eq $bytes) { $bytes = [byte[]]::new(0) }
        } catch {
            $reason = Get-D365ErrorStatus -ErrorRecord $_
            if ($reason -in $script:StopStatuses) { $stopReason = "not read ($reason)" }
            $notSaved.Add("${shown}: not read ($reason)")
            continue
        }
        if ($written + $bytes.Length -gt $limit) {
            $stopReason = "the limit of $MaxMegabytes MB was reached"
            $notSaved.Add("${shown}: $stopReason")
            continue
        }
        if ($file.Hash) {
            if ((Get-TfvcMd5 -Bytes $bytes) -cne $file.Hash) { $notSaved.Add("${shown}: the downloaded content didn't match the MD5 from Azure DevOps"); continue }
            $verified++
        }
        try {
            $null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($localPath)) -Force
            $stream = [IO.FileStream]::new($localPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)   # CreateNew never overwrites
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        } catch {
            $notSaved.Add("${shown}: couldn't be written on this computer")
            continue
        }
        $saved++; $written += $bytes.Length; $lastFile = $localPath
    }
    if ($saved -eq 0) {
        # Only a folder that this function created, and that has no file, is removed.
        if ($isNewFolder -and @([IO.Directory]::EnumerateFiles($folder, '*', [IO.SearchOption]::AllDirectories) | Select-Object -First 1).Count -eq 0) {
            Remove-Item -LiteralPath $folder -Recurse -Force -Confirm:$false
        }
        $status = $stopReason -match '\((?<status>[a-z-]+)\)' ? $Matches['status'] : 'failed'
        throw (New-D365Error -Status $status -Message "No file of $serverPath could be saved: $($notSaved[0]). Nothing was saved in $folder.")
    }
    $notes = [System.Collections.Generic.List[string]]::new()
    $notes.Add("A copy for reading: it belongs to no TFVC workspace. It contains client code, so delete it when it isn't needed any more.")
    if ($verified -lt $saved) { $notes.Add("$($saved - $verified) files couldn't be checked: Azure DevOps gave no MD5 for them.") }
    if ($notSaved.Count -gt 0) {
        $notes.Add("$($notSaved.Count) of $($files.Count) files weren't saved: $(@($notSaved | Select-Object -First 10) -join '; ')$(if ($notSaved.Count -gt 10) { '; ...' }).")
    }
    return [pscustomobject]@{
        Server = $serverPath; Version = "C$changeset"; Destination = $folder; File = $files.Count -eq 1 ? $lastFile : ''
        Files = $files.Count; Saved = $saved; NotSaved = $notSaved.Count; Bytes = $written; Verified = $verified
        Status = $notSaved.Count -gt 0 ? 'incomplete' : 'ok'; Note = $notes -join ' '
    }
}

#endregion

Export-ModuleMember -Function @(
    'Compare-TfvcFolder', 'Compare-TfvcLocalFolder', 'Get-TfvcBranchList', 'Get-TfvcChangeset', 'Get-TfvcMergeStatus', 'Save-TfvcItem'
)
