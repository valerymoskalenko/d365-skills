#Requires -Version 7.4
<#
    ProjectNotes - chooses the notes file of a project folder and looks for secrets in it.

    Nothing here connects to a service, and nothing here creates or changes a file. Secrets are reported only as
    a line number and a kind, never as text.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:NotesFileName = 'PROJECT-NOTES.md'
$script:NotesMarker = '<!-- d365-skills: project notes -->'
$script:PatternTimeout = [timespan]::FromSeconds(2)

$script:SecretPatterns = [ordered]@{
    'access token (JWT)'             = 'eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{15,}\.'
    'private key'                    = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
    'possible Azure DevOps PAT'      = '(?<![A-Za-z0-9])([a-z2-7]{52}|[A-Za-z0-9]{76}AZDO[A-Za-z0-9]{4})(?![A-Za-z0-9])'
    'storage or service key'         = '(?i)\b(AccountKey|SharedAccessKey)\s*=\s*[A-Za-z0-9+/]{8,}'
    'sign-in details in a link'      = '(?i)\bhttps?://[^\s/@:]+:[^\s/@]+@'
    'link with an access code'       = '(?i)\bhttps?://[^\s?#<>]+\?[^\s#<>]*?(?<=[?&])(access_?code|access_?token|code|token|' +
    '(api|access|subscription|function)?[_-]?key|sig|signature|secret|password|pwd)=[^\s&#<>)]{4,}'
    # For example, a page that uses everything after "?" as its access code.
    'link with a possible access code' = '(?i)\bhttps?://[^\s?#<>]+\?[^\s=&#<>)]{8,}=*(?=$|[\s#<>)])'
    # "Password: abc", "**Password:** abc" and "| Password | abc |", but not "Password: not saved here".
    'password or code'               = '(?i)\b(password|passwd|pwd|passcode|client[ _-]?secret|api[ _-]?key|' +
    'access[ _-]?(code|token|key))\b["''*`_ ]*[:=|][ "''*`_]*' +
    '(?!(not|no|none|never|unknown|ask|see|stored|saved|kept|in|is|the|it|who|where|same|change|changed|expired?|expires|reset)\b)' +
    '[^\s|"''*`_<]{4,}'
}

function Find-NotesSecret {
    <#
    .SYNOPSIS
        Finds text that looks like a password, code, key or token. Returns line numbers and kinds, never the text.
    .DESCRIPTION
        It finds only common patterns, so an empty result doesn't prove that there are no secrets.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Line = @())
    for ($i = 0; $i -lt $Line.Count; $i++) {
        foreach ($rule in $script:SecretPatterns.GetEnumerator()) {
            try {
                $isMatch = [regex]::IsMatch($Line[$i], $rule.Value, 'None', $script:PatternTimeout)
            } catch [Text.RegularExpressions.RegexMatchTimeoutException] {
                # A line that can't be checked must not look safe.
                [pscustomobject]@{ Line = $i + 1; Kind = 'not checked: the line is too complex' }
                break
            }
            if ($isMatch) { [pscustomobject]@{ Line = $i + 1; Kind = $rule.Key } }
        }
    }
}

function Invoke-GitRead {
    # One read-only Git command in a folder. Tests mock it.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string[]]$Argument
    )
    if (-not (Get-Command -Name 'git' -CommandType Application -ErrorAction Ignore)) {
        return [pscustomobject]@{ ExitCode = -1; Output = 'Git is not installed' }
    }
    # The exit code is checked by the caller. It can be different from 0 without being an error.
    $PSNativeCommandUseErrorActionPreference = $false
    $output = & git -C $Folder @Argument 2>&1
    $exitCode = $LASTEXITCODE
    # Otherwise, a normal answer such as "not ignored" (1) looks like a failed command to the caller.
    $global:LASTEXITCODE = 0
    return [pscustomobject]@{ ExitCode = $exitCode; Output = (@($output) | ForEach-Object { "$_" }) -join "`n" }
}

function Find-ParentItem {
    # The nearest folder, from this one up, that contains an item with this name. $null if there is none.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$Name)
    $current = Get-Item -LiteralPath $Folder -Force
    while ($null -ne $current) {
        if (Test-Path -LiteralPath (Join-Path $current.FullName $Name)) { return $current.FullName }
        $current = $current.Parent
    }
    return $null
}

function Get-RepositoryState {
    <#
    .SYNOPSIS
        Shows whether a file name in this folder could get into a client's repository. The file doesn't have to exist.
    .DESCRIPTION
        State: none, tracked, not-excluded, excluded, mapped (TFVC) or unknown. "unknown" must never be used as "none".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$FileName)

    if (Find-ParentItem -Folder $Folder -Name '$tf') { return [pscustomobject]@{ Kind = 'TFVC'; State = 'mapped' } }
    if (-not (Find-ParentItem -Folder $Folder -Name '.git')) {
        return [pscustomobject]@{ Kind = 'none'; State = 'none' }
    }
    $unknown = [pscustomobject]@{ Kind = 'Git'; State = 'unknown' }
    if ((Invoke-GitRead -Folder $Folder -Argument 'rev-parse', '--show-toplevel').ExitCode -ne 0) { return $unknown }
    # ":(icase)": on Windows, Readme.md and README.md are the same file.
    $tracked = Invoke-GitRead -Folder $Folder -Argument 'ls-files', '--', ":(icase)$FileName"
    if ($tracked.ExitCode -ne 0) { return $unknown }
    if ($tracked.Output.Trim()) { return [pscustomobject]@{ Kind = 'Git'; State = 'tracked' } }
    switch ((Invoke-GitRead -Folder $Folder -Argument 'check-ignore', '--quiet', '--', $FileName).ExitCode) {
        0 { return [pscustomobject]@{ Kind = 'Git'; State = 'excluded' } }
        1 { return [pscustomobject]@{ Kind = 'Git'; State = 'not-excluded' } }
        default { return $unknown }
    }
}

function Get-ProjectNotesInfo {
    <#
    .SYNOPSIS
        Chooses the notes file of a project folder. Doesn't create or change anything.
    .DESCRIPTION
        Status:
          ready    the notes file exists
          new      create File from the template
          choose   the README might be the notes file, or there are two notes files: the user decides
          exclude  first exclude File from the client's Git repository
          blocked  don't write here; Note says why
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Folder)

    $projectFolder = (Resolve-Path -LiteralPath $Folder).ProviderPath
    if (-not (Test-Path -LiteralPath $projectFolder -PathType Container)) { throw "Not a folder: $projectFolder" }
    # A subfolder, such as a mapped code folder, belongs to the project folder above it.
    $configFolder = Find-ParentItem -Folder $projectFolder -Name 'd365-project.json'
    if ($configFolder) { $projectFolder = $configFolder }
    $newResult = {
        param([string]$Status, [string]$Name, [string]$Repository, [string]$Note)
        [pscustomobject]@{
            Status = $Status; File = $(if ($Name) { Join-Path $projectFolder $Name } else { '' })
            Repository = $Repository; Note = $Note
        }
    }

    if (-not $configFolder) {
        $subprojects = @(Get-ChildItem -LiteralPath $projectFolder -Directory -Force | Where-Object {
                Test-Path -LiteralPath (Join-Path $_.FullName 'd365-project.json') -PathType Leaf
            })
        if ($subprojects.Count -gt 0) {
            return & $newResult 'blocked' '' 'not checked' (
                'This folder contains several projects. Open one project folder, so that clients are not mixed.')
        }
    }

    $notesPath = Join-Path $projectFolder $script:NotesFileName
    $readmePath = Join-Path $projectFolder 'README.md'
    $hasNotes = Test-Path -LiteralPath $notesPath
    $hasReadme = Test-Path -LiteralPath $readmePath
    foreach ($path in $notesPath, $readmePath) {
        if ((Test-Path -LiteralPath $path) -and
            ((Test-Path -LiteralPath $path -PathType Container) -or (Get-Item -LiteralPath $path -Force).LinkType)) {
            return & $newResult 'blocked' '' 'not checked' "$path is a folder or a link to another file."
        }
    }
    $readmeIsNotes = $hasReadme -and
    (@(Get-Content -LiteralPath $readmePath -Encoding utf8 -TotalCount 10) -ccontains $script:NotesMarker)
    $readmeState = Get-RepositoryState -Folder $projectFolder -FileName 'README.md'

    if ($hasNotes -and $readmeIsNotes) {
        return & $newResult 'choose' '' $readmeState.Kind (
            "Both README.md and $($script:NotesFileName) are notes files. Ask the user which one to keep using.")
    }
    $name = $script:NotesFileName
    $status = if ($hasNotes) { 'ready' } else { 'new' }
    if (-not $hasNotes) {
        if ($readmeIsNotes) {
            $name = 'README.md'
            $status = 'ready'
        } elseif ($hasReadme -and $readmeState.State -eq 'none') {
            return & $newResult 'choose' 'README.md' 'none' (
                "README.md exists, but isn't marked as the notes file. Ask the user: use it, or create $($script:NotesFileName)?")
        } elseif (-not $hasReadme -and $readmeState.State -eq 'none') {
            $name = 'README.md'
        }
        # In a repository, README.md belongs to the client, even if it doesn't exist yet.
    }

    $state = Get-RepositoryState -Folder $projectFolder -FileName $name
    switch ($state.State) {
        'tracked' {
            return & $newResult 'blocked' $name $state.Kind (
                "$name is already in the client's repository. Don't add notes to it. Tell the user.")
        }
        'mapped' {
            return & $newResult 'blocked' $name $state.Kind (
                'This folder is mapped to TFVC. Keep the notes in a folder outside the mapped folders.')
        }
        'unknown' {
            return & $newResult 'blocked' $name $state.Kind (
                "The Git repository couldn't be checked, so it isn't known whether $name could be committed.")
        }
        'not-excluded' {
            return & $newResult 'exclude' $name $state.Kind (
                "Git could add $name to the client's repository. Exclude it first, then run this check again.")
        }
    }
    return & $newResult $status $name $state.Kind ''
}

function Get-D365ProjectInstructionText {
    <#
    .SYNOPSIS
        Builds the text for CLAUDE.local.md: the template with this plugin's name and one line for each of its
        skills. Reads only the plugin's own files.
    .DESCRIPTION
        The skills are in skills\ and in the folders that plugin.json lists under "skills". Each skill folder has a
        project-instructions.md with one line: a number for the order, a space, and when to use the skill. The prefix
        of each skill is the plugin's name from plugin.json, so the text is right for every copy of the plugin.
        Needs D365Skills.psm1.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$PluginRoot)
    $manifestPath = Join-Path -Path $PluginRoot -ChildPath '.claude-plugin' -AdditionalChildPath 'plugin.json'
    $manifest = ConvertFrom-JsonText -Json (Get-Content -LiteralPath $manifestPath -Raw)
    $pluginName = [string](Get-PropertyValue -InputObject $manifest -Name 'name')
    if ($pluginName -cnotmatch '\A[a-z0-9]+(-[a-z0-9]+)*\z') {
        throw (New-D365Error -Status 'failed' -Message 'plugin.json has no valid plugin name. Nothing was changed.')
    }
    $folders = @(Join-Path $PluginRoot 'skills') + @(@(Get-PropertyValue -InputObject $manifest -Name 'skills' -Default @()) |
            ForEach-Object { Join-Path $PluginRoot ($_ -replace '\A\./', '') })
    $skills = foreach ($skill in Get-ChildItem -LiteralPath $folders -Directory -ErrorAction Stop) {
        if (-not (Test-Path -LiteralPath (Join-Path $skill.FullName 'SKILL.md'))) { continue }
        $file = Join-Path $skill.FullName 'project-instructions.md'
        $line = if (Test-Path -LiteralPath $file) { (Get-Content -LiteralPath $file -Encoding utf8 | Where-Object { $_.Trim() } | Select-Object -First 1) }
        $found = [regex]::Match([string]$line, '\A(?<order>\d{1,3}) (?<text>\S.*)\z')
        if (-not $found.Success) {
            throw (New-D365Error -Status 'failed' -Message (
                    "The skill $($skill.Name) has no valid project-instructions.md (a number, a space and the text). Nothing was changed."))
        }
        [pscustomobject]@{ Order = [int]$found.Groups['order'].Value; Name = $skill.Name; Text = $found.Groups['text'].Value.TrimEnd() }
    }
    $list = @($skills | Sort-Object Order, Name | ForEach-Object { "- $($_.Text): ``${pluginName}:$($_.Name)``" })
    $templatePath = Join-Path -Path $PluginRoot -ChildPath 'templates' -AdditionalChildPath 'project-instructions.md'
    $template = Get-Content -LiteralPath $templatePath -Raw -Encoding utf8
    if (-not $template.Contains('{{plugin}}') -or -not $template.Contains('{{skills}}')) {
        throw (New-D365Error -Status 'failed' -Message 'The project instructions template has no {{plugin}} or {{skills}}. Nothing was changed.')
    }
    $text = $template.Replace('{{plugin}}', $pluginName).Replace('{{skills}}', ($list -join "`n")).TrimEnd() + "`n"
    return [pscustomobject]@{ Status = 'ok'; Plugin = $pluginName; Skills = $list.Count; Text = $text }
}

Export-ModuleMember -Function 'Find-NotesSecret', 'Get-D365ProjectInstructionText', 'Get-ProjectNotesInfo'
