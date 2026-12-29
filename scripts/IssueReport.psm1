#Requires -Version 7.4
<#
    IssueReport - a draft for an issue about this plugin: a problem or an idea.
    Import D365Skills.psm1 first.

    Nothing here connects to a service or saves a file. The result is a text and a link to the issue form on GitHub
    with this text already in it. The user reads it, opens the link and submits the form.

    An issue can be public, so private details are removed first: paths, email addresses, links, IDs, IP addresses,
    keys, and the values from d365-project.json (client, domains, accounts, environments, Azure DevOps projects).
    Patterns can't find every name, so the user must still read the text.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:PatternTimeout = [timespan]::FromSeconds(2)
# Browsers and proxies can refuse links near 8,000 characters.
$script:MaxLinkLength = 7500
$script:MaxOutputLines = 60
# The field names are the ids in the issue forms (.github/ISSUE_TEMPLATE). A test compares them.
$script:Kinds = @{
    problem = @{
        Template = 'problem.yml'
        Fields = [ordered]@{
            skill = 'Skill'; what = 'What happened'; expected = 'What you expected'; steps = 'How to repeat it'
            output = 'Message or output'; environment = 'Environment'
        }
        Required = @('title', 'what')
    }
    idea = @{
        Template = 'idea.yml'
        Fields = [ordered]@{ skill = 'Skill'; need = 'What you want to do'; idea = 'What would help'; environment = 'Environment' }
        Required = @('title', 'need')
    }
}
# Words that are in many project files, but don't say who the client is.
$script:CommonWords = @(
    'account', 'administrator', 'azure', 'business', 'canada', 'central', 'client', 'cloud', 'common', 'company', 'config', 'configuration',
    'contact', 'corporation', 'customer', 'data', 'dataverse', 'default', 'demo', 'deployment', 'dev', 'development', 'devops',
    'dynamics', 'd365', 'd365fo', 'environment', 'erp', 'europe', 'external', 'finance', 'global', 'gmail', 'gold', 'golden', 'group', 'guest',
    'hotmail', 'implementation', 'inc', 'integration', 'internal', 'international', 'limited', 'live', 'llc', 'ltd', 'main',
    'member', 'microsoft', 'none', 'onmicrosoft', 'operations', 'outlook', 'partner', 'personal', 'platform', 'power', 'prod',
    'production', 'project', 'sandbox', 'service', 'services', 'sit', 'solutions', 'support', 'team', 'test', 'testing',
    'training', 'trial', 'uat', 'usa', 'unified', 'user', 'with', 'work'
)

function Get-ProjectText {
    # Every short text value in a configuration, with the name of its property. Notes are free text, so they're skipped.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Value, [string]$Name = '')
    if ($Value -is [string]) {
        if ($Name -notin 'notes', 'type', 'purpose', '$schema' -and $Value.Length -le 200) { [pscustomobject]@{ Name = $Name; Text = $Value.Trim() } }
    } elseif ($Value -is [System.Collections.IDictionary]) {
        foreach ($key in $Value.Keys) { if ($key -notin 'countries', 'access') { Get-ProjectText -Value $Value[$key] -Name $key } }
    } elseif ($Value -is [array]) {
        foreach ($item in $Value) { Get-ProjectText -Value $item -Name $Name }
    }
}

function Get-PrivateWord {
    <#
    .SYNOPSIS
        The words that must not be in an issue: from the project files on this computer, and the name of this user.
    .DESCRIPTION
        Reads d365-project.json of the given folder or its nearest parent, and of the project folders next to it or in
        it, because an error can also name another client. A file that can't be read is counted in Unread.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([string]$ProjectFolder)
    $words = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $files = [System.Collections.Generic.List[string]]::new()
    if ($ProjectFolder -and (Test-Path -LiteralPath $ProjectFolder -PathType Container)) {
        $roots = @((Resolve-Path -LiteralPath $ProjectFolder).ProviderPath)
        try {
            $own = Resolve-D365ProjectConfigPath -Path $ProjectFolder
            $files.Add($own)
            $parent = Split-Path -Parent (Split-Path -Parent $own)
            if ($parent) { $roots += $parent }
        } catch { Write-Verbose 'This folder has no project file of its own.' }
        foreach ($root in $roots) {
            foreach ($folder in Get-ChildItem -LiteralPath $root -Directory -ErrorAction Ignore) {
                $file = Join-Path $folder.FullName 'd365-project.json'
                if ((Test-Path -LiteralPath $file -PathType Leaf) -and $file -notin $files) { $files.Add($file) }
            }
        }
    }
    $unread = 0
    foreach ($file in $files) {
        $values = @([pscustomobject]@{ Name = 'name'; Text = Split-Path -Leaf (Split-Path -Parent $file) })
        try { $values += @(Get-ProjectText -Value (ConvertFrom-JsonText -Json (Get-Content -LiteralPath $file -Raw -Encoding utf8))) }
        catch { $unread++ }
        foreach ($value in $values) {
            $parts = @($value.Text)
            if ($value.Text -match '\Ahttps?://(?<host>[^/:?#]+)(?<path>[^?#]*)') {
                $parts = @($Matches['host'], $Matches['host'].Split('.')[0], ($Matches['host'].Split('.')[0] -split '-')[0]) +
                    @($Matches['path'].Split('/') | ForEach-Object { [uri]::UnescapeDataString($_) })
            } elseif ($value.Text -match '\A[^@\s]+@(?<domain>[^@\s]+)\z') {
                $parts += @($Matches['domain'], $Matches['domain'].Split('.')[0])
            } elseif ($value.Text -match '\A[\w-]+(\.[\w-]+)+\z') {
                $parts += $value.Text.Split('.')[0]
            } elseif ($value.Name -in 'name', 'organization', 'project', 'bcCompany') {
                $parts += @([regex]::Matches($value.Text, '[\p{L}\p{N}]+') | ForEach-Object Value)
            }
            foreach ($part in $parts) { $null = $words.Add($part) }
        }
    }
    foreach ($name in [Environment]::UserName, [Environment]::MachineName) { if ($name) { $null = $words.Add($name) } }
    $useful = @($words | Where-Object {
            $tokens = @([regex]::Matches($_, '[\p{L}\p{N}]+') | ForEach-Object Value)
            # Two or three letters are a client's short name only in capitals, such as ABC.
            ($_.Length -ge 4 -or $_ -cmatch '\A[A-Z][A-Z0-9]{1,2}\z') -and
            @($tokens | Where-Object { $_ -notin $script:CommonWords -and $_ -notmatch '\A\d{1,3}\z' }).Count -gt 0 } | Sort-Object Length -Descending)
    return [pscustomobject]@{ Word = [string[]]$useful; Files = $files.Count; Unread = $unread }
}

function Remove-PrivateText {
    <#
    .SYNOPSIS
        Returns a text without private details, and counts what was removed.
    .EXAMPLE
        Remove-PrivateText -Text 'Contoso: C:\CodeRepo\Contoso\x.json failed' -Word 'Contoso' -Count ([ordered]@{})
    #>
    [CmdletBinding()]
    [OutputType([string])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Count', Justification = 'Used in a script block')]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [AllowEmptyCollection()][string[]]$Word = @(),
        [string]$PluginRoot,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Count
    )
    if (-not $Text) { return '' }
    # Tabs and line ends stay. Other control characters, and characters that hide or reorder text, are removed.
    $result = $Text.Replace("`r`n", "`n") -replace '[\p{Cc}-[\n\t]]|\p{Cf}', ''
    $replace = {
        param([string]$Value, [string]$Kind, [string]$Pattern, [string]$New)
        $found = [regex]::Matches($Value, $Pattern, 'None', $script:PatternTimeout).Count
        if ($found -eq 0) { return $Value }
        $Count[$Kind] = [int]$Count[$Kind] + $found
        [regex]::Replace($Value, $Pattern, $New, 'None', $script:PatternTimeout)
    }
    if ($PluginRoot) {
        # A path in the plugin says where an error is, so only the part before it is removed.
        $root = [regex]::Escape($PluginRoot.TrimEnd('\', '/').Replace('\', '/')).Replace('/', '[\\/]')
        $result = & $replace $result 'path' "(?i)$root(?=[\\/])" '<plugin>'
    }
    $result = & $replace $result 'key' 'eyJ[\w-]{10,}\.[\w-]+(\.[\w-]*)?' '[key removed]'
    $result = & $replace $result 'key' ('(?i)\b((?:[\w-]*(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|authorization)|sig)' +
        '["'']?\s*[:=]\s*["'']?(?:bearer\s+)?|bearer\s+)(?!\[)[^\s"'',;&]{6,}') '$1[key removed]'
    # A sign-in code is in an address, as code=. An error code, as "code":"BadRequest", must stay.
    $result = & $replace $result 'key' '(?i)\b(code=)[^\s"''&]{6,}' '$1[key removed]'
    # Microsoft's public documentation stays, without the part that can have IDs.
    $result = [regex]::Replace($result, '(?i)(https://(?:learn\.microsoft\.com|code\.claude\.com)/[^\s?#<>"''`)\]]*)[^\s<>"''`)\]]*', '$1')
    $result = & $replace $result 'link' '(?i)\bhttps?://(?!(?:learn\.microsoft\.com|code\.claude\.com)/)[^\s<>"''`)\]]+' '[link removed]'
    $result = & $replace $result 'email address' '[\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(\.[\p{L}\p{N}-]+)+' '[email removed]'
    $result = & $replace $result 'address' ('(?i)(?<![\w.-])[\w-]+(\.[\w-]+)*\.(dynamics\.com|visualstudio\.com|onmicrosoft\.com|sharepoint\.com|' +
        'azure\.com|azurewebsites\.net|windows\.net|powerapps\.com|powerplatform\.com)(?![\w-])') '[address removed]'
    # A folder name can have spaces when another separator follows it. The last part ends at a space.
    $segments = '(?:[^\\/\n"''<>|:*?`]+[\\/])*[^\s\\/"''<>|:*?`,;)\]]*'
    $result = & $replace $result 'path' "(?i)(?<![\w/])[A-Z]:[\\/]+$segments" '[path removed]'
    $result = & $replace $result 'path' "(?<![\w\\])\\\\$segments" '[path removed]'
    $result = & $replace $result 'path' "(?<![\w.>\])/-])(?:~|\`$HOME|/(?:Users|home|Volumes|private|tmp|var|opt|mnt|[a-z](?=/)))/$segments" '[path removed]'
    $result = & $replace $result 'ID' '(?i)(?<![0-9a-f])[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![0-9a-f])' '[ID removed]'
    $result = & $replace $result 'IP address' '(?<![\w.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\w.])' '[IP removed]'
    $result = & $replace $result 'key' '(?<!(?:https://|<plugin>)\S*)(?<![\w+/-])(?=[\w+/-]*\d)(?=[\w+/-]*[A-Za-z])[\w+/-]{32,}={0,2}' '[key removed]'
    foreach ($item in $Word) {
        $escaped = [regex]::Escape($item)
        # A longer name is also removed inside a class or file name, such as ContosoExtensions.
        $pattern = if ($item.Length -ge 5) { "(?i)[\p{L}\p{N}_]*$escaped[\p{L}\p{N}_]*" }
        elseif ($item.Length -eq 4) { "(?i)(?<![\p{L}\p{N}])$escaped(?![\p{L}\p{N}])" }
        else { "(?<![\p{L}\p{N}])$escaped(?![\p{L}\p{N}])" }
        $result = & $replace $result 'project name' $pattern '[name removed]'
    }
    return $result.Trim()
}

function Get-PluginInfo {
    # The name, version and repository of the copy of the plugin that is running.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$PluginRoot)
    $path = Join-Path -Path $PluginRoot -ChildPath '.claude-plugin' -AdditionalChildPath 'plugin.json'
    $manifest = ConvertFrom-JsonText -Json (Get-Content -LiteralPath $path -Raw -Encoding utf8)
    $repository = ([string](Get-PropertyValue $manifest 'repository' '')).TrimEnd('/')
    if ($repository -notmatch '\Ahttps://github\.com/[\w.-]+/[\w.-]+\z') {
        throw (New-D365Error -Status 'not-configured' -Message 'This copy of the plugin has no GitHub repository in plugin.json. Nothing was sent.')
    }
    return [pscustomobject]@{
        Name = [string](Get-PropertyValue $manifest 'name' ''); Version = [string](Get-PropertyValue $manifest 'version' ''); Repository = $repository
    }
}

function Read-IssueInput {
    # Reads and checks the file that Claude wrote.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw (New-D365Error -Status 'draft-error' -Message 'The report file was not found. Nothing was sent.')
    }
    try { $value = ConvertFrom-JsonText -Json (Get-Content -LiteralPath $Path -Raw -Encoding utf8) }
    catch { throw (New-D365Error -Status 'draft-error' -Message 'The report file is not valid JSON. Nothing was sent.') }
    if ($value -isnot [System.Collections.IDictionary] -or [string]$value['kind'] -cnotin $script:Kinds.Keys) {
        throw (New-D365Error -Status 'draft-error' -Message "'kind' must be 'problem' or 'idea'. Nothing was sent.")
    }
    $kind = $script:Kinds[[string]$value['kind']]
    $allowed = @('kind', 'title') + @($kind.Fields.Keys | Where-Object { $_ -ne 'environment' })
    $unknown = @($value.Keys | Where-Object { $_ -cnotin $allowed })
    if ($unknown.Count -gt 0) {
        throw (New-D365Error -Status 'draft-error' -Message "Unknown properties: $($unknown -join ', '). Allowed: $($allowed -join ', '). Nothing was sent.")
    }
    foreach ($name in $value.Keys) {
        if ($value[$name] -isnot [string]) { throw (New-D365Error -Status 'draft-error' -Message "'$name' must be text. Nothing was sent.") }
    }
    foreach ($name in $kind.Required) {
        if (-not ([string]$value[$name]).Trim()) { throw (New-D365Error -Status 'draft-error' -Message "'$name' is missing. Nothing was sent.") }
    }
    return $value
}

function New-IssueReport {
    <#
    .SYNOPSIS
        Builds the text of an issue about this plugin, without private details, and a link to the filled-in form.
    .DESCRIPTION
        Sends and saves nothing. The repository comes from the plugin.json of the copy that is running.
    .EXAMPLE
        New-IssueReport -ReportFile 'C:\Temp\report.json' -PluginRoot 'C:\Plugins\d365-skills' -ProjectFolder 'C:\CodeRepo\Contoso'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param(
        [Parameter(Mandatory)][string]$ReportFile,
        [Parameter(Mandatory)][string]$PluginRoot,
        [string]$ProjectFolder
    )
    $PluginRoot = [IO.Path]::GetFullPath($PluginRoot)
    $plugin = Get-PluginInfo -PluginRoot $PluginRoot
    $report = Read-IssueInput -Path $ReportFile
    $kind = $script:Kinds[[string]$report['kind']]
    $private = Get-PrivateWord -ProjectFolder $ProjectFolder
    $count = [ordered]@{}
    $clean = { param([string]$Text) Remove-PrivateText -Text $Text -Word $private.Word -PluginRoot $PluginRoot -Count $count }

    $values = [ordered]@{}
    foreach ($name in $kind.Fields.Keys) {
        if ($name -eq 'environment') { continue }
        $text = [string]$report[$name]
        if ($name -eq 'output') {
            $lines = @($text.Trim("`r", "`n") -split '\r?\n')
            if ($lines.Count -gt $script:MaxOutputLines) { $text = "[first lines cut]`n" + (@($lines | Select-Object -Last $script:MaxOutputLines) -join "`n") }
        }
        $text = & $clean $text
        # On GitHub, @name notifies a person and #123 links an issue of the plugin, not a work item.
        if ($name -ne 'output') { $text = $text -replace '@(?=[\p{L}\p{N}])', '(at)' -replace '#(?=\d)', 'no. ' }
        if ($text) { $values[$name] = $text }
    }
    $title = ConvertTo-OneLine -Text ((& $clean ([string]$report['title'])) -replace '@(?=[\p{L}\p{N}])', '(at)' -replace '#(?=\d)', 'no. ')
    if ($title.Length -gt 120) { $title = $title.Substring(0, 117).TrimEnd() + '...' }
    $values['environment'] = '{0} {1}, {2} {3}, PowerShell {4}' -f $plugin.Name, $plugin.Version, (Get-D365Platform), [Environment]::OSVersion.Version, $PSVersionTable.PSVersion

    $sections = foreach ($name in $values.Keys) {
        $value = $values[$name]
        if ($name -eq 'output') {
            $fence = '```'
            while ($value.Contains($fence)) { $fence += '`' }
            $value = "${fence}text`n$value`n$fence"
        }
        "### $($kind.Fields[$name])`n`n$value"
    }
    $base = "$($plugin.Repository)/issues/new?template=$($kind.Template)&title=$([uri]::EscapeDataString($title))"
    $link = $base + (@($values.Keys | ForEach-Object { "&$_=$([uri]::EscapeDataString($values[$_]))" }) -join '')
    $isWhole = $link.Length -le $script:MaxLinkLength
    $notes = @(
        if (-not $isWhole) { 'The text is too long for a link, so the link has only the title. Copy the text into the form.' }
        if ($private.Files -eq 0) { 'No d365-project.json was found, so client names were not looked for.' }
        if ($private.Unread -gt 0) { "$($private.Unread) project file(s) could not be read, so check the names of those projects yourself." }
    )
    return [pscustomobject]@{
        Status = 'draft'; Repository = $plugin.Repository; Title = $title; Text = $sections -join "`n`n"
        Removed = $count.Count -gt 0 ? (@($count.Keys | ForEach-Object { "$($count[$_]) x $_" }) -join ', ') : 'nothing'
        ProjectFiles = $private.Files; Link = $isWhole ? $link : $base; LinkHasText = $isWhole; Note = $notes -join ' '
    }
}

Export-ModuleMember -Function 'Get-PrivateWord', 'New-IssueReport', 'Remove-PrivateText'
