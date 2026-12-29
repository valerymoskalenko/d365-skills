#Requires -Version 7.4
<#
    AlGo - reads one GitHub repository that uses AL-Go for GitHub (Microsoft), for the builds-and-releases skill. Read-only.

    Requests go through the GitHub CLI (gh) with the sign-in that the user already has. This module never asks gh for the
    token and never starts a sign-in. Invoke-GitHubRead builds every address from the fixed list $script:GitHubReads,
    for the one repository of the session, and always sends GET. gh runs as a process with a list of arguments, never as a
    command text. Tests replace Invoke-GhProcess, the only function that starts gh.

    GitHub gives only the names of secrets, never their values. Variables have values: only the variables with AL-Go settings
    are kept. Log lines, titles and names are data: secrets are masked, and the text is one line and cut.

    How AL-Go works comes from Microsoft's documentation and scripts, https://github.com/microsoft/AL-Go:
      Scenarios/settings.md (settings and their order), Scenarios/secrets.md (names of secrets), DEPRECATIONS.md,
      Actions/Deploy/Deploy.ps1 and Actions/DetermineDeploymentEnvironments (what a deployment job does and prints).
    The texts that AL-Go prints in a log aren't a documented interface. An unknown text gives "not known", never "published".

    Import D365Skills.psm1 first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The only addresses, all documented at https://docs.github.com/rest. {repo} is the repository of the session.
$script:GitHubReads = @{
    User           = 'user'                                                            # /users/users
    Repository     = 'repos/{repo}'                                                    # /repos/repos
    Tree           = 'repos/{repo}/git/trees/{branch}'                                 # /git/trees
    File           = 'repos/{repo}/contents/{path}'                                    # /repos/contents
    Runs           = 'repos/{repo}/actions/runs'                                       # /actions/workflow-runs
    WorkflowRuns   = 'repos/{repo}/actions/workflows/{workflow}/runs'
    Run            = 'repos/{repo}/actions/runs/{run}'
    Jobs           = 'repos/{repo}/actions/runs/{run}/jobs'                            # /actions/workflow-jobs
    JobLog         = 'repos/{repo}/actions/jobs/{job}/logs'
    Annotations    = 'repos/{repo}/check-runs/{job}/annotations'                       # /checks/runs
    RepoSecrets    = 'repos/{repo}/actions/secrets'                                    # /actions/secrets: names only
    OrgSecrets     = 'repos/{repo}/actions/organization-secrets'
    EnvSecrets     = 'repos/{repo}/environments/{environment}/secrets'
    RepoVariables  = 'repos/{repo}/actions/variables'                                  # /actions/variables
    OrgVariables   = 'repos/{repo}/actions/organization-variables'
    Environments   = 'repos/{repo}/environments'                                       # /deployments/environments
    BranchPolicies = 'repos/{repo}/environments/{environment}/deployment-branch-policies'
    Releases       = 'repos/{repo}/releases'                                           # /releases/releases
    NewestAlGo     = 'repos/microsoft/AL-Go/releases/latest'                           # Microsoft's public repository
}
$script:GitHubValues = @{
    branch      = '\A(?!\.{1,2}\z)[^\p{Cc}\s~^:?*\[\\]{1,250}\z'      # "." and ".." would change the address
    path        = '\A(?!.*(\A|/)\.{1,2}(/|\z))[^\p{Cc}\\?#%]{1,400}\z'
    workflow    = '\A[A-Za-z0-9_.-]{1,100}\.ya?ml\z'
    run         = '\A[1-9][0-9]{0,18}\z'
    job         = '\A[1-9][0-9]{0,18}\z'
    environment = '\A(?!\.{1,2}\z)[^\p{Cc}]{1,255}\z'
}
$script:GitHubQueries = @{
    per_page = '\A[1-9][0-9]{0,2}\z'; page = '\A[1-9][0-9]{0,2}\z'; recursive = '\A1\z'
    status = '\Afailure\z'; branch = $script:GitHubValues.branch; ref = $script:GitHubValues.branch
}
$script:GhTimeoutSeconds = 120
$script:MaxAnswerLength = 30000000    # characters of one answer; a longer log is cut
$script:MaxPages = 10
$script:MaxSettingFiles = 40
$script:MaxWorkflowFiles = 60
$script:MaxEnvironments = 30
$script:EnvironmentSettingsNote = "The variable ALGoEnvironmentSettings of an environment isn't read. It can change the deployment to that environment."
$script:GeneralEnvironments = 'github-pages', 'copilot'   # AL-Go never deploys to these

#region Text

function Get-GitHubText {
    # Text from GitHub for the user: secrets masked first, so that a cut can't break the pattern; then one line, cut.
    # IsMessage: a line of a log, an error or a title. Everything else here is a name.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value, [int]$MaxLength = 150, [switch]$IsMessage)
    if ($null -eq $Value) { return '' }
    return Get-MaskedText -Value $Value -IsName:(-not $IsMessage) -MaxLength $MaxLength
}

function Get-GitHubTime {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $time = ConvertTo-UtcDate -Value $Value
    if ($null -eq $time) { return '' }
    return $time.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
}

#endregion

#region GitHub CLI

function Get-GhCommandPath {
    # The gh program. On macOS, an app that was started from the Dock may not have the Homebrew folders in PATH.
    # On Windows only gh.exe: a .cmd file would read the arguments again as a command text.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $platform = Get-D365Platform
    $found = @(Get-Command -Name 'gh' -CommandType Application -All -ErrorAction Ignore | ForEach-Object Source)
    if ($platform -eq 'Windows') { $found = @($found | Where-Object { $_ -like '*.exe' }) }
    if ($platform -eq 'macOS') { $found += @('/opt/homebrew/bin/gh', '/usr/local/bin/gh' | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) }
    if ($found.Count -gt 0) { return $found[0] }
    throw (New-D365Error -Status 'not-installed' -Message (
            'The GitHub CLI (gh) was not found. Install it as "Install the tools" in the connect skill describes, then quit and reopen Claude. Nothing was sent.'))
}

function Start-CliProcess {
    # Runs a program with a list of arguments and without a window or input. Output longer than MaxLength is cut, and
    # the program that this function started is stopped, as after the time limit.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [hashtable]$Environment = @{},     # a $null value removes the variable
        [int]$TimeoutSeconds = 120,
        [int]$MaxLength = 1000000
    )
    $info = [System.Diagnostics.ProcessStartInfo]::new($FilePath)
    foreach ($argument in $ArgumentList) { $info.ArgumentList.Add($argument) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    foreach ($name in $Environment.Keys) {
        if ($null -eq $Environment[$name]) { $null = $info.Environment.Remove($name) } else { $info.Environment[$name] = [string]$Environment[$name] }
    }
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $limit = $TimeoutSeconds * 1000
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $text = [System.Text.StringBuilder]::new()
        $buffer = [char[]]::new(65536)
        $timedOut = $false
        $isCut = $false
        while ($true) {
            $task = $process.StandardOutput.ReadAsync($buffer, 0, $buffer.Length)
            if (-not $task.Wait([int][Math]::Max(1, $limit - $watch.ElapsedMilliseconds))) { $timedOut = $true; break }
            if ($task.Result -eq 0) { break }
            $null = $text.Append($buffer, 0, $task.Result)
            if ($text.Length -ge $MaxLength) { $isCut = $true; break }
        }
        if (-not $timedOut -and -not $isCut) {
            $timedOut = -not $process.WaitForExit([int][Math]::Max(1, $limit - $watch.ElapsedMilliseconds))
        }
        if ($timedOut -or $isCut) {
            if (-not $process.HasExited) { $process.Kill($true) }
            $null = $process.WaitForExit(5000)
        }
        return [pscustomobject]@{
            ExitCode = $process.HasExited ? $process.ExitCode : -1; Output = $text.ToString()
            ErrorText = $errorTask.Wait(5000) ? $errorTask.Result : ''; TimedOut = $timedOut; IsCut = $isCut
        }
    } finally { $process.Dispose() }
}

function Invoke-GhProcess {
    # Starts gh. Tests replace this function, so nothing is sent.
    # https://cli.github.com/manual/gh_help_environment - no questions, no colors, no debug output, no other host or repository.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string[]]$ArgumentList)
    return Start-CliProcess -FilePath (Get-GhCommandPath) -ArgumentList $ArgumentList -TimeoutSeconds $script:GhTimeoutSeconds -MaxLength $script:MaxAnswerLength -Environment @{
        GH_PROMPT_DISABLED = '1'; GH_NO_UPDATE_NOTIFIER = '1'; GH_NO_EXTENSION_UPDATE_NOTIFIER = '1'; GH_SPINNER_DISABLED = '1'; NO_COLOR = '1'
        CLICOLOR_FORCE = $null; GH_FORCE_TTY = $null; GH_DEBUG = $null; DEBUG = $null; GH_HOST = $null; GH_REPO = $null
    }
}

function ConvertFrom-GhAnswer {
    # The output of "gh api --include": a status line, the headers, an empty line and the body.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Text)
    if ($Text -notmatch '\AHTTP/\S+ (?<code>\d{3})\b') { return $null }
    $code = [int]$Matches.code
    $end = [regex]::Match($Text, '\r?\n\r?\n')
    $head = $end.Success ? $Text.Substring(0, $end.Index) : $Text
    $headers = @{}
    foreach ($line in ($head -split '\r?\n' | Select-Object -Skip 1)) {
        $name, $value = $line -split ':', 2
        if ($value) { $headers[$name.Trim()] = $value.Trim() }
    }
    return [pscustomobject]@{ StatusCode = $code; Headers = $headers; Body = $end.Success ? $Text.Substring($end.Index + $end.Length) : '' }
}

function Get-GitHubAddress {
    # The address of one read: a fixed template, checked values and a checked query.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Read, [string]$Repository, [hashtable]$Value = @{}, [hashtable]$Query = @{})
    $address = $script:GitHubReads[$Read]
    if (-not $address) { throw (New-D365Error -Status 'config-error' -Message "Unknown GitHub read '$Read'. Nothing was sent.") }
    if ($address.Contains('{repo}')) {
        $address = $address.Replace('{repo}', (Assert-GitHubRepository -Name $Repository))
    }
    foreach ($name in [regex]::Matches($address, '\{(\w+)\}').ForEach({ $_.Groups[1].Value })) {
        $text = [string]$Value[$name]
        if ($text -notmatch $script:GitHubValues[$name]) {
            throw (New-D365Error -Status 'config-error' -Message "The $name '$(Get-GitHubText $text 80)' can't be used in a GitHub address. Nothing was sent.")
        }
        # The path of a file keeps its slashes. In every other value, a slash is escaped.
        $escaped = $name -eq 'path' ? (($text -split '/' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/') : [uri]::EscapeDataString($text)
        $address = $address.Replace("{$name}", $escaped)
    }
    $parts = foreach ($name in ($Query.Keys | Sort-Object)) {
        $text = [string]$Query[$name]
        if (-not $script:GitHubQueries.ContainsKey($name) -or $text -notmatch $script:GitHubQueries[$name]) {
            throw (New-D365Error -Status 'config-error' -Message "The option $name '$(Get-GitHubText $text 80)' can't be used in a GitHub address. Nothing was sent.")
        }
        "$name=$([uri]::EscapeDataString($text))"
    }
    if ($parts) { $address += '?' + (@($parts) -join '&') }
    return $address
}

function New-GitHubAnswerError {
    # The error for an HTTP status that isn't a success. https://docs.github.com/rest/using-the-rest-api/troubleshooting-the-rest-api
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][pscustomobject]$Answer, [Parameter(Mandatory)][string]$Read)
    $message = ''
    try { $message = Get-GitHubText (Get-PropertyValue (ConvertFrom-JsonText -Json $Answer.Body) 'message' '') 200 -IsMessage } catch { $message = '' }
    $code = $Answer.StatusCode
    $detail = "$Read, HTTP $code$($message ? ": $message" : '')"
    # GitHub also uses 403 for its limits. That isn't a missing permission.
    $isLimit = $code -eq 429 -or ($code -eq 403 -and ($Answer.Headers['x-ratelimit-remaining'] -eq '0' -or $Answer.Headers['retry-after'] -or $message -match 'rate limit'))
    if ($isLimit) {
        $reset = [long]0
        $until = [long]::TryParse([string]$Answer.Headers['x-ratelimit-reset'], [ref]$reset) ? " until $([DateTimeOffset]::FromUnixTimeSeconds($reset).ToString('HH:mm')) UTC" : ' for at least a minute'
        return New-D365Error -Status 'failed' -Message "GitHub's limit for requests is reached. Wait$until ($detail)."
    }
    if ($code -eq 401) { return New-D365Error -Status 'sign-in-required' -Message "GitHub didn't accept the sign-in of the GitHub CLI ($detail). The user runs: gh auth login" }
    if ($code -eq 403 -and $Answer.Headers['x-github-sso']) {
        return New-D365Error -Status 'access-denied' -Message "The organization needs single sign-on for this GitHub sign-in ($detail). The user authorizes it on GitHub."
    }
    if ($code -eq 403) { return New-D365Error -Status 'access-denied' -Message "This GitHub account isn't allowed to read this ($detail)." }
    if ($code -eq 404) { return New-D365Error -Status 'not-found' -Message "Not found, or this GitHub account can't read it ($detail)." }
    if ($code -eq 410) { return New-D365Error -Status 'not-found' -Message "GitHub doesn't keep this any more ($detail)." }
    return New-D365Error -Status 'failed' -Message "GitHub answered with an error ($detail)."
}

function Invoke-GitHubRead {
    <#
    .SYNOPSIS
        One GET request to GitHub with the GitHub CLI. Returns the parsed answer, or its text with -AsText.
    .DESCRIPTION
        A failed connection or a server error is tried once more. A limit, a timeout and everything else isn't.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Read, [string]$Repository, [hashtable]$Value = @{}, [hashtable]$Query = @{}, [switch]$AsText)
    $address = Get-GitHubAddress -Read $Read -Repository $Repository -Value $Value -Query $Query
    $accept = $Read -eq 'File' ? 'application/vnd.github.raw+json' : 'application/vnd.github+json'
    # https://cli.github.com/manual/gh_api
    $arguments = [string[]]@('api', '--method', 'GET', '--include', '--hostname', 'github.com',
        '--header', "Accept: $accept", '--header', 'X-GitHub-Api-Version: 2022-11-28', $address)
    for ($try = 1; $true; $try++) {
        $run = Invoke-GhProcess -ArgumentList $arguments
        if ($run.TimedOut) { throw (New-D365Error -Status 'failed' -Message "No answer from GitHub in $($script:GhTimeoutSeconds) seconds ($Read). It isn't repeated.") }
        # Newer versions refuse to show an answer with escape sequences of a terminal, such as the colors in a log, unless
        # this option is given (seen with 2.106). Older versions don't know the option, so it is used only when gh asks.
        if ($run.ErrorText -match '--allow-escape-sequences' -and $arguments -notcontains '--allow-escape-sequences') {
            $arguments = [string[]]@($arguments[0], '--allow-escape-sequences') + $arguments[1..($arguments.Count - 1)]
            $try--
            continue
        }
        $answer = ConvertFrom-GhAnswer -Text $run.Output
        if ($null -eq $answer) {
            # https://cli.github.com/manual/gh_help_exit-codes - 4: the command needs a sign-in.
            if ($run.ExitCode -eq 4 -or $run.ErrorText -match 'gh auth login') {
                throw (New-D365Error -Status 'sign-in-required' -Message 'The GitHub CLI has no sign-in for github.com. The user runs: gh auth login')
            }
            if ($run.ExitCode -eq 0) { throw (New-D365Error -Status 'failed' -Message "The GitHub CLI returned an unexpected answer ($Read). Nothing is shown.") }
        }
        $isTemporary = $null -eq $answer -or $answer.StatusCode -in 500, 502, 503, 504
        if ($isTemporary -and $try -lt 2) { Start-Sleep -Seconds 2; continue }
        break
    }
    if ($null -eq $answer) { throw (New-D365Error -Status 'failed' -Message "No connection to GitHub ($Read): $(Get-GitHubText $run.ErrorText 200 -IsMessage)") }
    if ($answer.StatusCode -ne 200) { throw (New-GitHubAnswerError -Answer $answer -Read $Read) }
    # HTTP 200 without the content isn't a read: an empty log must never look like a log that says nothing.
    if (($run.ExitCode -ne 0 -and -not $run.IsCut) -or ($Read -eq 'JobLog' -and -not $answer.Body.Trim())) {
        throw (New-D365Error -Status 'failed' -Message "The GitHub CLI didn't show the answer ($Read): $(Get-GitHubText $run.ErrorText 200 -IsMessage)")
    }
    # A part of a JSON answer can't be read. A part of a log can, and the caller says so.
    if ($run.IsCut -and -not $AsText) { throw (New-D365Error -Status 'failed' -Message "The answer of GitHub is too long ($Read). Nothing is shown.") }
    $data = $answer.Body
    if (-not $AsText) {
        try { $data = ConvertFrom-JsonText -Json $answer.Body } catch {
            throw (New-D365Error -Status 'failed' -Message "GitHub returned an answer that isn't JSON ($Read). Nothing is shown.")
        }
    }
    return [pscustomobject]@{ Data = $data; IsCut = $run.IsCut; HasNext = [string]$answer.Headers['link'] -match 'rel="next"' }
}

function Get-GitHubList {
    # All items of a list, page after page. ListName is the name of the list in the answer, or '' if the answer is the list.
    # An answer without the list is an error, never an empty list.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Read, [Parameter(Mandatory)][string]$Repository, [AllowEmptyString()][string]$ListName, [hashtable]$Value = @{}, [hashtable]$Query = @{},
        [int]$PageSize = 100, [int]$MaxPages = $script:MaxPages)
    $items = [System.Collections.Generic.List[object]]::new()
    for ($page = 1; $true; $page++) {
        $answer = Invoke-GitHubRead -Read $Read -Repository $Repository -Value $Value -Query ($Query + @{ per_page = $PageSize; page = $page })
        $list = $answer.Data
        if ($ListName) { $list = $answer.Data -is [System.Collections.IDictionary] ? $answer.Data[$ListName] : $null }
        if ($list -isnot [array]) { throw (New-D365Error -Status 'failed' -Message "GitHub returned an unexpected answer ($Read). Nothing is shown.") }
        foreach ($item in $list) { $items.Add($item) }
        if (-not $answer.HasNext -or $page -ge $MaxPages) { break }
    }
    return [pscustomobject]@{ Items = $items.ToArray(); HasMore = $answer.HasNext }
}

function Read-GitHubPart {
    # A part of a report that may fail alone. Status and Note say why it wasn't read; Value is then $null.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][scriptblock]$Script)
    try { return [pscustomobject]@{ Status = 'ok'; Note = ''; Value = & $Script } }
    catch { return [pscustomobject]@{ Status = Get-D365ErrorStatus -ErrorRecord $_; Note = Get-GitHubText $_.Exception.Message 300 -IsMessage; Value = $null } }
}

#endregion

#region Repository and session

function Assert-GitHubRepository {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Name)
    if ($Name -notmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,99}/(?!\.{1,2}\z)[A-Za-z0-9._-]{1,100}\z') {
        throw (New-D365Error -Status 'config-error' -Message "The repository must be owner/name, such as contoso/bc-sales. Nothing was sent.")
    }
    return $Name
}

function ConvertFrom-GitRemote {
    # owner/name from the address of a Git remote. The address can have a password, so it is never shown.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Url)
    # Everything before the last @ of an https address is the user and the password: it must never become the host or the name.
    $pattern = '\A(?:https://(?:[^/\s]*@)?(?<host>[A-Za-z0-9.-]+)(?::\d+)?/|ssh://git@(?<host>[A-Za-z0-9.-]+)(?::\d+)?/|git@(?<host>[A-Za-z0-9.-]+):)(?<name>[^/\s]+/[^/\s]+?)(?:\.git)?/?\z'
    if ($Url.Trim() -notmatch $pattern) {
        throw (New-D365Error -Status 'not-configured' -Message "The Git remote 'origin' isn't a GitHub address. Use -Repository owner/name. Nothing was sent.")
    }
    $hostName, $name = $Matches['host'], $Matches['name']
    if ($hostName -notin 'github.com', 'www.github.com', 'ssh.github.com') {
        throw (New-D365Error -Status 'not-configured' -Message "The Git remote 'origin' is at $(Get-GitHubText $hostName 80), not github.com. Only github.com can be read. Nothing was sent.")
    }
    return Assert-GitHubRepository -Name $name
}

function Get-GitRemoteUrl {
    # The address of the remote "origin" of the Git repository in a folder, or ''. Reads only local files.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Folder)
    $git = @(Get-Command -Name 'git' -CommandType Application -All -ErrorAction Ignore | ForEach-Object Source | Where-Object { $_ -notmatch '\.(cmd|bat)\z' })
    if ($git.Count -eq 0) { return '' }
    $run = Start-CliProcess -FilePath $git[0] -ArgumentList '-C', $Folder, 'remote', 'get-url', 'origin' -TimeoutSeconds 30
    return $run.ExitCode -eq 0 -and -not $run.TimedOut ? $run.Output.Trim() : ''
}

function New-GitHubSession {
    <#
    .SYNOPSIS
        Finds the repository, and reads who is signed in to the GitHub CLI.
    .DESCRIPTION
        d365-project.json isn't needed. If there is one, it must be valid, and it gives the name of the project.
        The country rule of the customer's tenant applies only to resources in that tenant, so it isn't checked for GitHub.
        d365-project.json has no field for a GitHub account, so ReadAs shows the account, and nothing compares it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][string]$ProjectFolder, [string]$Repository)
    if (-not (Test-Path -LiteralPath $ProjectFolder -PathType Container)) {
        throw (New-D365Error -Status 'config-error' -Message "Folder not found: $ProjectFolder. Nothing was sent.")
    }
    $session = [pscustomobject]@{ Project = ''; Repository = ''; ReadAs = ''; DefaultBranch = '' }
    $configPath = ''
    try { $configPath = Resolve-D365ProjectConfigPath -Path $ProjectFolder } catch { Write-Verbose 'No d365-project.json.' }
    $config = $configPath ? (Get-D365ProjectConfig -Path $configPath) : $null
    if ($config) { $session.Project = $config.Name }

    if ($Repository) { $session.Repository = Assert-GitHubRepository -Name $Repository }
    else {
        $url = Get-GitRemoteUrl -Folder $ProjectFolder
        if (-not $url) {
            throw (New-D365Error -Status 'not-configured' -Message "This folder has no Git remote 'origin'. Give the folder of the clone as -ProjectFolder, or use -Repository owner/name. Nothing was sent.")
        }
        $session.Repository = ConvertFrom-GitRemote -Url $url
    }
    $user = Read-GitHubPart { (Invoke-GitHubRead -Read User).Data }
    # A token of an app has no user (403). Then the next read shows whether it can read the repository.
    if ($user.Status -notin 'ok', 'access-denied') { throw (New-D365Error -Status $user.Status -Message $user.Note) }
    $session.ReadAs = $user.Status -eq 'ok' ? (Get-GitHubText (Get-PropertyValue $user.Value 'login' 'not read') 80) : 'not read'
    $data = (Invoke-GitHubRead -Read Repository -Repository $session.Repository).Data
    $session.DefaultBranch = [string](Get-PropertyValue $data 'default_branch' '')
    if (-not $session.DefaultBranch) { throw (New-D365Error -Status 'failed' -Message 'GitHub returned an unexpected answer (Repository). Nothing is shown.') }
    return $session
}

#endregion

#region Runs and logs

function ConvertTo-RunRow {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object]$Run)
    $path = [string](Get-PropertyValue $Run 'path' '')
    $status = [string](Get-PropertyValue $Run 'status' '')
    $result = [string](Get-PropertyValue $Run 'conclusion' '')
    $starter = Get-PropertyValue $Run 'triggering_actor' (Get-PropertyValue $Run 'actor')
    # "success" of a workflow that can deploy says nothing about an installed app.
    $canDeploy = $path -match '/(CICD|PublishToEnvironment)\.ya?ml'
    return [pscustomobject][ordered]@{
        Kind = 'Run'; RunId = Get-GitHubText (Get-PropertyValue $Run 'id'); Workflow = Get-GitHubText (Get-PropertyValue $Run 'name'); Title = Get-GitHubText (Get-PropertyValue $Run 'display_title') 100 -IsMessage
        Result = $result ? (Get-GitHubText $result) : "not finished ($(Get-GitHubText $status))"
        Deployed = $canDeploy -and $result -eq 'success' ? 'not checked: use -Show Deployments or -RunId' : ''
        Branch = Get-GitHubText (Get-PropertyValue $Run 'head_branch'); Event = Get-GitHubText (Get-PropertyValue $Run 'event')
        StartedBy = Get-GitHubText (Get-PropertyValue $starter 'login'); Attempt = Get-GitHubText (Get-PropertyValue $Run 'run_attempt')
        Started = Get-GitHubTime (Get-PropertyValue $Run 'run_started_at' (Get-PropertyValue $Run 'created_at')); Updated = Get-GitHubTime (Get-PropertyValue $Run 'updated_at')
    }
}

function Get-AlGoRunList {
    <#
    .SYNOPSIS
        The newest workflow runs of the repository, newest first.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Branch, [switch]$Failed, [ValidateRange(1, 50)][int]$Top = 10)
    $query = @{}
    if ($Branch) { $query.branch = $Branch }
    if ($Failed) { $query.status = 'failure' }
    $list = Get-GitHubList -Read Runs -Repository $Session.Repository -ListName 'workflow_runs' -Query $query -PageSize $Top -MaxPages 1
    return [pscustomobject]@{
        Status = 'ok'; Note = $list.HasMore ? "Only the newest $Top runs are shown." : ''
        Rows = @($list.Items | ForEach-Object { ConvertTo-RunRow -Run $_ })
    }
}

function Get-LogLine {
    # The lines of a job log without the time stamp and color codes.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][string]$Text)
    foreach ($line in $Text.TrimStart([char]0xFEFF).Split("`n")) {
        ($line.TrimEnd("`r") -replace '\A\uFEFF?\d{4}-\d\d-\d\dT[\d:.]+Z ?', '') -replace '\x1b\[[0-9;]*[A-Za-z]', ''
    }
}

function Get-ErrorKind {
    # What kind of error a line is, from its text. '' if it isn't one of the known kinds.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Message, [string]$Code)
    if ($Code -like 'AL*') { return 'AL compiler' }
    if ($Code) { return 'code analyzer' }
    if ($Message -match '(?i)No Authentication Context found|\bsecrets?\b.*\b(not found|was not|missing|not defined|does ?n.t exist)|(missing|no) secret') { return 'missing secret' }
    if ($Message -match '(?i)AADSTS\d+|invalid_grant|Authentication failed|unable to acquire an ID_TOKEN') { return 'sign-in to Business Central or Azure' }
    if ($Message -match '(?i)\brunners?\b|docker.*(not recognized|not running|not yet ready|daemon)|incompatible with .*(host|operating system)|no space left|not enough space') { return 'runner' }
    return ''
}

function Get-LogProblem {
    <#
    .SYNOPSIS
        The error lines of a job log: AL compiler and analyzer errors, and the lines that GitHub marks as errors.
    .DESCRIPTION
        With "failOn" set to a kind of warning, the build fails without an error line. Then the warnings with a code are returned.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyString()][string]$Text, [string]$Job = '')
    $errors = [ordered]@{}
    $warnings = [ordered]@{}
    foreach ($line in Get-LogLine -Text $Text) {
        if ($line -notmatch 'error|warning') { continue }
        $isError = $line -match '##\[error\]|(?<![A-Za-z])error (AL|AA|AS|AW|LC|PTE)\d{4}\b'
        $isWarning = -not $isError -and $line -match '##\[warning\]|(?<![A-Za-z])warning (AL|AA|AS|AW|LC|PTE)\d{4}\b'
        if (-not $isError -and -not $isWarning) { continue }
        $code = $line -cmatch '\b(?<code>(AL|AA|AS|AW|LC|PTE)\d{4})\b' ? $Matches.code : ''
        if ($isWarning -and -not $code) { continue }
        $file, $number = '', ''
        if ($line -match '(?<file>[^\s\\/:()"'']+\.al)\((?<line>\d+)\b') { $file, $number = $Matches['file'], $Matches['line'] }
        $message = Get-GitHubText (($line -replace '##\[(error|warning)\]', '') -replace '\A.*?\.al\(\d+(,\d+)?\):\s*', '') 400 -IsMessage
        $item = [pscustomobject][ordered]@{
            Kind = $isError ? 'Error' : 'Warning'; Job = $Job; Code = $code; Type = Get-ErrorKind -Message $message -Code $code
            File = Get-GitHubText $file; Line = $number; Message = $message; Source = 'log'
        }
        # The same error is often printed twice: by the compiler, and as an error of GitHub without the file.
        $key = $code ? "$code|$(($message -replace '\A(error|warning)\s+', '') -replace "\A$code\s*:?\s*", '')" : $message
        $target = $isError ? $errors : $warnings
        if (-not $target.Contains($key)) { $target[$key] = $item } elseif ($file -and -not $target[$key].File) { $target[$key].File = $item.File; $target[$key].Line = $number }
    }
    $all = @($errors.get_Values())
    $useful = @($all | Where-Object { $_.Message -notmatch '\AProcess completed with exit code' })
    if ($useful.Count -gt 0) { return , $useful }
    return , (@($warnings.get_Values()) + $all)
}

function Get-JobAnnotation {
    # The errors that GitHub shows for a job. A job that never got a runner has no log, only this.
    [CmdletBinding()]
    [OutputType([object[]])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in a script block')]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$JobId, [string]$Job = '')
    $list = Get-GitHubList -Read Annotations -Repository $Session.Repository -ListName '' -Value @{ job = $JobId } -MaxPages 1
    $rows = foreach ($item in $list.Items) {
        if ([string](Get-PropertyValue $item 'annotation_level' '') -ne 'failure') { continue }
        $message = Get-GitHubText (Get-PropertyValue $item 'message' '') 400 -IsMessage
        $code = $message -cmatch '\b(?<code>(AL|AA|AS|AW|LC|PTE)\d{4})\b' ? $Matches.code : ''
        $path = [string](Get-PropertyValue $item 'path' '')
        $isFile = $path -and $path -ne '.github'
        [pscustomobject][ordered]@{
            Kind = 'Error'; Job = $Job; Code = $code; Type = Get-ErrorKind -Message $message -Code $code; File = $isFile ? (Get-GitHubText $path) : ''
            Line = $isFile ? (Get-GitHubText (Get-PropertyValue $item 'start_line' '')) : ''; Message = $message; Source = 'annotation'
        }
    }
    return , @($rows)
}

function Get-PublishedApp {
    # The apps in the log of a deployment job, and what the log says about each one: published, already installed, or no result.
    # Three ways of publishing, each with its own texts. None of them is a documented interface:
    #   development endpoint: "App <file> successfully published" (BcContainerHelper, Publish-NavContainerApp.ps1). An app
    #     that is already installed in this or a newer version is left out without a message.
    #   Automation API: "<file> - ", then "already installed", or "publishing and installing" and at the end "Completed"
    #     (BcContainerHelper, Publish-PerTenantExtensionApps.ps1).
    #   Admin Center API: "Successfully installed <name> v<version>" or "Skipping <name> v<version>: ... is already installed"
    #     (AL-Go, Actions/.Modules/AdminCenterApi.psm1).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Line)
    $states = [ordered]@{}   # the text of the app -> its state
    $start = ''
    $inList = $false
    $current = ''
    foreach ($text in $Line) {
        if ($inList -and $text -match '\A\s*- (?<file>.+?)\s*\z') { if ($Matches['file'] -like '*.app') { $states[($Matches['file'] -split '[\\/]')[-1]] = 'no result' }; continue }
        $inList = $text -match '\A\s*Apps to deploy'
        if ($text -match '\A\s*(Publishing apps using development endpoint|Publishing Per Tenant Extensions|Executing custom deployment script)') { $start = Get-GitHubText $text -IsMessage; $current = ''; continue }
        # Before this point, the job can install dependencies. They aren't the apps of this project.
        if (-not $start) { continue }
        if ($text -match '\AApp (?<file>.+\.app) successfully published') { $states[($Matches['file'] -split '[\\/]')[-1]] = 'published'; continue }
        if ($text -match '\ASuccessfully installed (?<name>.+ v[\d.]+\d)') { $states[$Matches['name']] = 'published'; continue }
        if ($text -match '\ASkipping (?<name>.+ v[\d.]+\d): .*already installed') { $states[$Matches['name']] = 'already installed'; continue }
        if ($text -match '\A(?<file>[^\\/]+\.app) - ?(?<rest>.*)') { $current = $Matches['file']; $text = $Matches['rest'] }
        if ($current) {
            if ($text -match 'already installed') { $states[$current] = 'already installed'; $current = '' }
            elseif ($text -match '\bCompleted\b') { $states[$current] = 'published'; $current = '' }
        }
    }
    # The Admin Center API names the app, not the file. Then the file has no result of its own: "Name v1.0" is enough.
    $results = @($states.get_Keys() | Where-Object { $states[$_] -ne 'no result' })
    foreach ($file in @($states.get_Keys() | Where-Object { $states[$_] -eq 'no result' })) {
        foreach ($name in $results) {
            if ($name -match '\A(?<app>.+) v(?<version>[\d.]+)\z' -and $file -like "*_$([WildcardPattern]::Escape($Matches['app']))_$($Matches['version']).app") { $states.Remove($file); break }
        }
    }
    return [pscustomobject]@{ Start = $start; Apps = $states }
}

function Get-DeploymentOutcome {
    <#
    .SYNOPSIS
        What one job "Deploy to <environment>" really did. The result "success" alone never counts as a deployment.
    .DESCRIPTION
        Deploy.ps1 of AL-Go ends without an error when it finds no authentication secret in a CI/CD run, when CI/CD would deploy to
        a production environment without the setting for it. When the version is already installed, the job is also green. So the lines in the log decide.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Conclusion, [AllowEmptyString()][string]$JobStatus, [AllowNull()][string]$LogText, [bool]$IsLogRead = $true)
    $outcome = [pscustomobject]@{ Outcome = ''; Evidence = ''; Apps = '' }
    if ($Conclusion -eq 'skipped') { $outcome.Outcome = 'skipped'; $outcome.Evidence = 'The deployment job did not run.'; return $outcome }
    if (-not $Conclusion) {
        $outcome.Outcome = 'not finished'
        $outcome.Evidence = $JobStatus -eq 'waiting' ? 'The job waits, for example for an approval of the environment.' : "The job is $(Get-GitHubText $JobStatus)."
        return $outcome
    }
    $lines = $IsLogRead ? @(Get-LogLine -Text $LogText) : @()
    $stopped = $lines | Where-Object { $_ -match '\A\s*(##\[\w+\]|::\w+::)?\s*(No Authentication Context found for environment|Ignoring environment .+ production environment)' } | Select-Object -First 1
    $stopped = Get-GitHubText ($stopped -replace '##\[\w+\]|::\w+::', '') 300 -IsMessage
    $log = Get-PublishedApp -Line $lines
    $names = @($log.Apps.get_Keys())
    $published = @($names | Where-Object { $log.Apps[$_] -eq 'published' })
    $present = @($names | Where-Object { $log.Apps[$_] -eq 'already installed' })
    $outcome.Apps = @($names | ForEach-Object { "$(Get-GitHubText $_ 160) ($($log.Apps[$_]))" }) -join '; '
    if ($Conclusion -ne 'success') {
        $outcome.Outcome = $Conclusion -eq 'failure' ? 'failed' : (Get-GitHubText $Conclusion)
        $outcome.Evidence = $stopped ? $stopped : "The job ended with '$(Get-GitHubText $Conclusion)'."
    } elseif (-not $IsLogRead) {
        $outcome.Outcome = 'not read'; $outcome.Evidence = 'The job is green, but its log was not read. A green job can end without installing anything.'
    } elseif ($stopped -and -not $log.Start) {
        $outcome.Outcome = 'green, but nothing was deployed'; $outcome.Evidence = $stopped
    } elseif ($log.Start -like 'Executing custom*') {
        $outcome.Outcome = 'not known'; $outcome.Evidence = "$($log.Start). This project has its own deployment script; read what it does."
    } elseif ($published.Count) {
        $outcome.Outcome = 'published'; $outcome.Evidence = "$($log.Start): $($published.Count) of $($names.Count) apps."
    } elseif ($present.Count -and $present.Count -eq $names.Count) {
        $outcome.Outcome = 'already installed'; $outcome.Evidence = 'Nothing new was deployed: every app is already there in this or a newer version.'
    } else {
        $outcome.Outcome = 'not known'
        $outcome.Evidence = 'The job is green, but its log doesn''t say that an app was published.' +
        ($log.Start -like '*development endpoint*' ? ' An app that is already installed in this or a newer version is left out without a message.' : '')
    }
    return $outcome
}

function Get-DeploymentRow {
    # One row for each deployment job of a run. Reads the log of every finished job.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in a script block')]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Run, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Jobs, [string]$Environment)
    $deployJobs = @($Jobs | Where-Object { [string](Get-PropertyValue $_ 'name' '') -match '\ADeploy to ' })
    $isPublish = $Run.Workflow -match 'Publish To Environment'
    foreach ($job in $deployJobs) {
        $name = Get-GitHubText ([string](Get-PropertyValue $job 'name') -replace '\ADeploy to ', '')
        # GitHub shows a skipped matrix job with its unread expression: Deploy to ${{ matrix.environment }}
        if ($name.Contains('${{')) { $name = '(none)' }
        if ($Environment -and $name -ne '(none)' -and ($name -split ' ')[0] -ne ($Environment -split ' ')[0]) { continue }
        $conclusion = [string](Get-PropertyValue $job 'conclusion' '')
        $log = $null
        if ($conclusion -and $conclusion -ne 'skipped') {
            $jobId = [string](Get-PropertyValue $job 'id')
            $log = Read-GitHubPart { Invoke-GitHubRead -Read JobLog -Repository $Session.Repository -Value @{ job = $jobId } -AsText }
        }
        $isRead = $null -ne $log -and $log.Status -eq 'ok' -and -not $log.Value.IsCut
        $outcome = Get-DeploymentOutcome -Conclusion $conclusion -JobStatus ([string](Get-PropertyValue $job 'status' '')) -LogText ($isRead ? $log.Value.Data : '') -IsLogRead $isRead
        if ($name -eq '(none)' -and $conclusion -eq 'skipped') {
            if ($Run.Result -eq 'success') {
                if ($isPublish) { $outcome.Outcome = 'green, but nothing was deployed' }
                $outcome.Evidence = 'The deployment job did not run: no environment accepts this branch, or continuous deployment is off.'
            } else { $outcome.Evidence = "The deployment job did not run, because the run ended with '$($Run.Result)'." }
        }
        if ($null -ne $log -and -not $isRead) { $outcome.Evidence += " Log: $($log.Status -eq 'ok' ? 'too long' : $log.Note)" }
        [pscustomobject][ordered]@{
            Kind = 'Deployment'; Environment = $name; Outcome = $outcome.Outcome; Apps = $outcome.Apps; Evidence = $outcome.Evidence
            Finished = Get-GitHubTime (Get-PropertyValue $job 'completed_at'); Workflow = $Run.Workflow; RunId = $Run.RunId; Branch = $Run.Branch; StartedBy = $Run.StartedBy; LogRead = $null -eq $log ? 'not needed' : ($isRead ? 'yes' : 'no')
        }
    }
    if ($deployJobs.Count -eq 0 -and $isPublish -and $Run.Result -notlike 'not finished*') {
        [pscustomobject][ordered]@{
            Kind = 'Deployment'; Environment = '(none)'; Outcome = $Run.Result -eq 'success' ? 'green, but nothing was deployed' : 'failed'; Apps = ''; Evidence = 'The run has no deployment job.'
            Finished = $Run.Updated; Workflow = $Run.Workflow; RunId = $Run.RunId; Branch = $Run.Branch; StartedBy = $Run.StartedBy; LogRead = 'not needed'
        }
    }
}

function Get-AlGoRun {
    <#
    .SYNOPSIS
        One workflow run: the jobs that failed with their step and the real errors, and what its deployment jobs did.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$RunId, [ValidateRange(1, 50)][int]$Top = 10)
    $run = ConvertTo-RunRow -Run (Invoke-GitHubRead -Read Run -Repository $Session.Repository -Value @{ run = $RunId }).Data
    $run.Deployed = ''
    $list = Get-GitHubList -Read Jobs -Repository $Session.Repository -ListName 'jobs' -Value @{ run = $RunId }
    $rows = [System.Collections.Generic.List[object]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $status = 'ok'
    if ($list.HasMore) { $status = 'incomplete'; $notes.Add('Not all jobs of this run were read.') }
    $rows.Add($run)
    foreach ($job in $list.Items) {
        $conclusion = [string](Get-PropertyValue $job 'conclusion' '')
        if ($conclusion -in 'success', 'skipped', 'neutral') { continue }
        $name = Get-GitHubText (Get-PropertyValue $job 'name')
        $steps = @(Get-PropertyValue $job 'steps' @() | Where-Object { $null -ne $_ -and [string](Get-PropertyValue $_ 'conclusion' '') -in 'failure', 'cancelled', 'timed_out' })
        $row = [pscustomobject][ordered]@{
            Kind = 'Job'; Job = $name; Result = $conclusion ? (Get-GitHubText $conclusion) : "not finished ($(Get-GitHubText (Get-PropertyValue $job 'status')))"
            FailedStep = @($steps | ForEach-Object { Get-GitHubText (Get-PropertyValue $_ 'name') }) -join '; '
            Runner = Get-GitHubText (Get-PropertyValue $job 'runner_name' 'no runner'); RunnerLabels = Get-GitHubText (@(Get-PropertyValue $job 'labels' @()) -join ', ')
            Errors = ''; Finished = Get-GitHubTime (Get-PropertyValue $job 'completed_at'); JobId = Get-GitHubText (Get-PropertyValue $job 'id')
        }
        $rows.Add($row)
        if ($conclusion -notin 'failure', 'timed_out', 'startup_failure', 'action_required') { continue }
        $jobId = [string](Get-PropertyValue $job 'id')
        $log = Read-GitHubPart { Invoke-GitHubRead -Read JobLog -Repository $Session.Repository -Value @{ job = $jobId } -AsText }
        $found = @()
        if ($log.Status -eq 'ok') {
            $found = Get-LogProblem -Text $log.Value.Data -Job $name
            if ($log.Value.IsCut) { $status = 'incomplete'; $notes.Add("The log of '$name' is too long: its end was not read.") }
        }
        $hasReason = @($found | Where-Object { $_.Message -notmatch '\AProcess completed with exit code' }).Count -gt 0
        $annotation = $null
        if (-not $hasReason) {
            $annotation = Read-GitHubPart { Get-JobAnnotation -Session $Session -JobId $jobId -Job $name }
            if ($annotation.Status -eq 'ok') {
                $found = @($annotation.Value | Where-Object { $_.Message -notmatch '\AProcess completed with exit code' }) + @($found)
            }
        }
        $isUnread = $log.Status -ne 'ok' -and ($null -eq $annotation -or $annotation.Status -ne 'ok' -or $found.Count -eq 0)
        if ($isUnread) { $status = 'incomplete'; $notes.Add("The log of '$name' was not read: $($log.Note)") }
        if ($annotation -and $annotation.Status -ne 'ok') { $status = 'incomplete'; $notes.Add("The annotations of '$name' were not read: $($annotation.Note)") }
        $row.Errors = $isUnread ? 'not read' : ($found.Count -gt $Top ? "$($found.Count), the first $Top are shown" : [string]$found.Count)
        foreach ($item in ($found | Select-Object -First $Top)) { $rows.Add($item) }
    }
    foreach ($row in Get-DeploymentRow -Session $Session -Run $run -Jobs $list.Items) {
        $rows.Add($row)
        if ($row.LogRead -eq 'no') { $status = 'incomplete'; $notes.Add("The log of the deployment to $($row.Environment) was not read.") }
        if ($row.Outcome -eq 'green, but nothing was deployed') { $notes.Add("Green, but nothing was deployed to $($row.Environment).") }
    }
    if ($run.Result -eq 'success' -and $rows.Count -eq 1) { $notes.Add('All jobs of this run succeeded, and it has no deployment job.') }
    return [pscustomobject]@{ Status = $status; Note = $notes -join ' '; Rows = $rows.ToArray() }
}

function Get-AlGoDeployment {
    <#
    .SYNOPSIS
        Released app versions, and what the newest CI/CD and Publish To Environment runs deployed to which environment.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Environment, [ValidateRange(1, 50)][int]$Top = 5)
    $rows = [System.Collections.Generic.List[object]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $state = @{ Status = 'ok'; Read = 0 }
    $deployments = foreach ($file in 'PublishToEnvironment.yaml', 'CICD.yaml') {
        $list = Read-GitHubPart { Get-GitHubList -Read WorkflowRuns -Repository $Session.Repository -ListName 'workflow_runs' -Value @{ workflow = $file } -PageSize $Top -MaxPages 1 }
        if ($list.Status -ne 'ok') { $state.Status = 'incomplete'; $notes.Add("The runs of $file were not read: $($list.Note)"); continue }
        $state.Read++
        if ($list.Value.HasMore) { $notes.Add("Only the newest $Top runs of $file were checked.") }
        foreach ($item in $list.Value.Items) {
            $run = ConvertTo-RunRow -Run $item
            $jobs = Read-GitHubPart { Get-GitHubList -Read Jobs -Repository $Session.Repository -ListName 'jobs' -Value @{ run = $run.RunId } }
            if ($jobs.Status -ne 'ok') { $state.Status = 'incomplete'; $notes.Add("The jobs of run $($run.RunId) were not read: $($jobs.Note)"); continue }
            Get-DeploymentRow -Session $Session -Run $run -Jobs $jobs.Value.Items -Environment $Environment
        }
    }
    $deployments = @($deployments | Sort-Object -Property Finished -Descending)
    foreach ($row in $deployments) { $rows.Add($row) }
    if (@($deployments | Where-Object LogRead -EQ 'no').Count -gt 0) { $state.Status = 'incomplete'; $notes.Add('Some logs were not read, so it is not known what these jobs did.') }
    $silent = @($deployments | Where-Object Outcome -EQ 'green, but nothing was deployed' | ForEach-Object Environment | Select-Object -Unique)
    if ($silent.Count -gt 0) { $notes.Add("Green, but nothing was deployed: $($silent -join ', ').") }
    $releases = Read-GitHubPart { Get-GitHubList -Read Releases -Repository $Session.Repository -ListName '' -PageSize $Top -MaxPages 1 }
    if ($releases.Status -ne 'ok') { $state.Status = 'incomplete'; $notes.Add("The releases were not read: $($releases.Note)") }
    else {
        $state.Read++
        if ($releases.Value.HasMore) { $notes.Add("Only the newest $Top releases are shown.") }
        foreach ($item in $releases.Value.Items) {
            $type = (Get-PropertyValue $item 'draft' $false) -eq $true ? 'draft' : ((Get-PropertyValue $item 'prerelease' $false) -eq $true ? 'prerelease' : 'release')
            $assets = @(Get-PropertyValue $item 'assets' @() | Where-Object { $null -ne $_ } | ForEach-Object { Get-GitHubText (Get-PropertyValue $_ 'name') })
            $rows.Add([pscustomobject][ordered]@{
                    Kind = 'Release'; Tag = Get-GitHubText (Get-PropertyValue $item 'tag_name'); Name = Get-GitHubText (Get-PropertyValue $item 'name'); Type = $type
                    Published = Get-GitHubTime (Get-PropertyValue $item 'published_at'); Branch = Get-GitHubText (Get-PropertyValue $item 'target_commitish')
                    Files = ($assets | Select-Object -First 10) -join '; '; PublishedBy = Get-GitHubText (Get-PropertyValue (Get-PropertyValue $item 'author') 'login')
                })
        }
    }
    if ($state.Read -eq 0) { $state.Status = 'failed' }
    $notes.Add('This is what GitHub shows. The version that is really installed comes from Get-BcDiagnostic.ps1 -Show Apps.')
    return [pscustomobject]@{ Status = $state.Status; Note = $notes -join ' '; Rows = $rows.ToArray() }
}

#endregion

#region Settings

function Get-SettingValue {
    # One value of a settings object. AL-Go doesn't look at capital letters in names. A list comes item by item: use @( ).
    [CmdletBinding()]
    param([AllowNull()][object]$Settings, [Parameter(Mandatory)][string]$Name, [AllowNull()][object]$Default = $null)
    if ($Settings -is [System.Collections.IDictionary]) {
        foreach ($key in @($Settings.get_Keys())) { if ($key -ieq $Name -and $null -ne $Settings[$key]) { return $Settings[$key] } }
    }
    if ($null -ne $Default) { return $Default }
}

function Join-SettingValue {
    # A later value over an earlier one, as in Scenarios/settings.md: lists and objects are merged, other values are replaced.
    [CmdletBinding()]
    [OutputType([object[]], [System.Collections.Specialized.OrderedDictionary])]
    param([AllowNull()][object]$Old, [AllowNull()][object]$New)
    if ($Old -is [array] -and $New -is [array]) {
        # Select-Object -Unique would also merge different objects.
        $all = @($Old) + @($New)
        return , @(@($all | Where-Object { $_ -is [string] } | Select-Object -Unique) + @($all | Where-Object { $_ -isnot [string] }))
    }
    if ($Old -is [System.Collections.IDictionary] -and $New -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in @($Old.get_Keys())) { $result[$key] = $Old[$key] }
        foreach ($key in @($New.get_Keys())) {
            $value = $result.Contains($key) ? (Join-SettingValue -Old $result[$key] -New $New[$key]) : $New[$key]
            $result[$key] = $value
        }
        return $result
    }
    if ($New -is [array]) { return , $New }
    return $New
}

function Merge-AlGoSetting {
    # The settings that apply, from the first source to the last. ConditionalSettings and protectedSettings aren't evaluated:
    # Get-SettingFinding says so.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([AllowEmptyCollection()][object[]]$Settings)
    $result = [ordered]@{}   # a PowerShell literal: its keys ignore capital letters
    foreach ($layer in $Settings) {
        if ($layer -isnot [System.Collections.IDictionary]) { continue }
        $replace = @(Get-SettingValue $layer 'overwriteSettings' -Default @())
        foreach ($key in @($layer.get_Keys())) {
            $value = $result.Contains($key) -and $key -notin $replace ? (Join-SettingValue -Old $result[$key] -New $layer[$key]) : $layer[$key]
            $result[$key] = $value
        }
    }
    return $result
}

function ConvertFrom-WorkflowText {
    # What this report needs from a workflow file. The files come from a template, so lines are enough; this isn't a YAML reader.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowEmptyString()][string]$Text, [Parameter(Mandatory)][string]$Path)
    $lines = @($Text -split '\r?\n' | Where-Object { $_ -notmatch '\A\s*#' })
    $clean = $lines -join "`n"
    $push = [regex]::Match($clean, '(?m)^  push:[ \t]*\n(?<body>(?:    .*\n?|[ \t]*\n)*)')
    $branches = $push.Success ? [regex]::Match($push.Groups['body'].Value, '(?m)^\s+branches:\s*\[(?<list>[^\]]*)\]') : $null
    return [pscustomobject]@{
        Path = $Path; File = ($Path -split '/')[-1]
        Name = $clean -match '(?m)^name:\s*(?<name>.+?)\s*$' ? $Matches.name.Trim().Trim("'", '"').Trim() : ''
        Versions = @([regex]::Matches($clean, '(?m)\buses:\s*["'']?(?<owner>[\w.-]+)/AL-Go(-Actions|/Actions)/[\w-]+@(?<version>[^\s"''#]+)') |
                ForEach-Object { $_.Groups['owner'].Value -eq 'microsoft' ? $_.Groups['version'].Value : "$($_.Groups['owner'].Value)@$($_.Groups['version'].Value)" } | Select-Object -Unique)
        Crons = @([regex]::Matches($clean, '(?m)^\s*-\s*cron:\s*["'']?(?<cron>[^"''#\n]+)') | ForEach-Object { $_.Groups['cron'].Value.Trim() })
        PushBranches = $null -ne $branches -and $branches.Success ? @($branches.Groups['list'].Value -split ',' | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ }) : $null
        # ${{ secrets.NAME }}: a secret that this file uses by name.
        Secrets = @([regex]::Matches($clean, '\bsecrets\.(?<name>[A-Za-z_][A-Za-z0-9_]*)') | ForEach-Object { $_.Groups['name'].Value } | Where-Object { $_ -ne 'GITHUB_TOKEN' } | Sort-Object -Unique)
        # getSecrets of AL-Go: a list of names that AL-Go looks for. Most are optional.
        Lookups = @([regex]::Matches($clean, '(?m)^\s*(getSecrets|secrets):\s*["''](?<list>[^"''{}]+)["'']') | ForEach-Object { $_.Groups['list'].Value -split ',' } |
                ForEach-Object { $_.Trim().TrimStart('*', '-') } | Where-Object { $_ -match '\A[A-Za-z]\w*\z' -and $_ -ne 'TokenForPush' } | Sort-Object -Unique)
    }
}

function Get-AlGoConfiguration {
    # The settings files, the workflow files and the AL-Go variables of the default branch. Unread names every part that is missing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $repository, $branch = $Session.Repository, $Session.DefaultBranch
    $unread = [System.Collections.Generic.List[string]]::new()
    $tree = (Invoke-GitHubRead -Read Tree -Repository $repository -Value @{ branch = $branch } -Query @{ recursive = 1 }).Data
    if ($tree -isnot [System.Collections.IDictionary] -or $tree['tree'] -isnot [array]) { throw (New-D365Error -Status 'failed' -Message 'GitHub returned an unexpected answer (Tree). Nothing is shown.') }
    if ((Get-PropertyValue $tree 'truncated' $false) -eq $true) { $unread.Add('some files (the repository is too large for one list)') }
    $paths = @($tree['tree'] | Where-Object { [string](Get-PropertyValue $_ 'type' '') -eq 'blob' } | ForEach-Object { [string](Get-PropertyValue $_ 'path' '') })
    $settingPaths = @($paths | Where-Object { $_ -match '\A\.github/[^/]+\.settings\.json\z|\A\.github/AL-Go[\w-]*(\.doNotEdit)?\.json\z|\A([^/]+/){0,4}\.AL-Go/([^/]+\.)?settings\.json\z' })
    $workflowPaths = @($paths | Where-Object { $_ -match '\A\.github/workflows/[^/]+\.ya?ml\z' })
    if ($settingPaths.Count -gt $script:MaxSettingFiles) { $unread.Add("$($settingPaths.Count - $script:MaxSettingFiles) settings files (too many)") }
    if ($workflowPaths.Count -gt $script:MaxWorkflowFiles) { $unread.Add("$($workflowPaths.Count - $script:MaxWorkflowFiles) workflow files (too many)") }

    $files = foreach ($path in ($settingPaths | Select-Object -First $script:MaxSettingFiles)) {
        $part = Read-GitHubPart {
            $text = (Invoke-GitHubRead -Read File -Repository $repository -Value @{ path = $path } -Query @{ ref = $branch } -AsText).Data
            $parsed = try { ConvertFrom-JsonText -Json $text.TrimStart([char]0xFEFF) } catch { throw 'not valid JSON' }
            if ($parsed -isnot [System.Collections.IDictionary]) { throw 'not a JSON object' }
            $parsed
        }
        if ($part.Status -ne 'ok') { $unread.Add("$(Get-GitHubText $path) ($($part.Note))"); continue }
        $folder, $leaf = $path.Contains('/') ? ($path.Substring(0, $path.LastIndexOf('/'))), ($path -split '/')[-1] : ('', $path)
        $isProject = $folder -match '(\A|/)\.AL-Go\z'
        [pscustomobject]@{
            Path = $path; Settings = $part.Value; IsProject = $isProject
            Project = $isProject ? ($folder -eq '.AL-Go' ? '.' : ($folder -replace '/\.AL-Go\z', '')) : ''
            Workflow = $leaf -match '\A(?<name>.+)\.settings\.json\z' ? $Matches.name : ''
            Kind = $leaf -match 'TemplateRepoSettings' ? 'TemplateRepo' : ($leaf -match 'TemplateProjectSettings' ? 'TemplateProject' : ($isProject ? 'Project' : 'Repo'))
        }
    }
    $workflows = foreach ($path in ($workflowPaths | Select-Object -First $script:MaxWorkflowFiles)) {
        $part = Read-GitHubPart { (Invoke-GitHubRead -Read File -Repository $repository -Value @{ path = $path } -Query @{ ref = $branch } -AsText).Data }
        if ($part.Status -ne 'ok') { $unread.Add("$(Get-GitHubText $path) ($($part.Note))"); continue }
        ConvertFrom-WorkflowText -Text $part.Value -Path $path
    }
    $files, $workflows = @($files), @($workflows)
    $isAlGo = @($settingPaths | Where-Object { $_ -match 'AL-Go' }).Count -gt 0 -or @($workflows | Where-Object { $_.Versions.Count -gt 0 }).Count -gt 0
    if (-not $isAlGo) {
        if ($unread.Count -gt 0) { throw (New-D365Error -Status 'failed' -Message "It isn't known whether this repository uses AL-Go. Not read: $($unread -join '; ').") }
        throw (New-D365Error -Status 'not-found' -Message "The default branch '$(Get-GitHubText $branch)' has no AL-Go settings and no AL-Go workflows.")
    }

    # Settings can also be in variables. Only these are kept; the values of other variables are dropped at once.
    $variables = @{}
    foreach ($source in @{ Read = 'OrgVariables'; Name = 'ALGoOrgSettings' }, @{ Read = 'RepoVariables'; Name = 'ALGoRepoSettings' }) {
        $part = Read-GitHubPart {
            $item = (Get-GitHubList -Read $source.Read -Repository $repository -ListName 'variables' -PageSize 30).Items | Where-Object { [string](Get-PropertyValue $_ 'name' '') -ieq $source.Name } | Select-Object -First 1
            if ($item) { try { ConvertFrom-JsonText -Json ([string](Get-PropertyValue $item 'value' '')) } catch { throw 'not valid JSON' } }
        }
        if ($part.Status -ne 'ok') { $unread.Add("the variable $($source.Name) ($($part.Note))") }
        $variables[$source.Name] = $part.Value
    }
    $plain = @($files | Where-Object { -not $_.Workflow })
    $repoLayers = @($variables.ALGoOrgSettings) + @($plain | Where-Object Kind -EQ 'TemplateRepo' | ForEach-Object Settings) + @($plain | Where-Object Kind -EQ 'Repo' | ForEach-Object Settings) + @($variables.ALGoRepoSettings)
    $repoLayers = @($repoLayers | Where-Object { $null -ne $_ })
    $templateProject = @($plain | Where-Object Kind -EQ 'TemplateProject' | ForEach-Object Settings)
    $projects = @(foreach ($file in ($plain | Where-Object Kind -EQ 'Project')) {
            [pscustomobject]@{ Project = $file.Project; Settings = Merge-AlGoSetting -Settings ($repoLayers + $templateProject + @($file.Settings)) }
        })
    # The workflows read the settings of the root project ('.') together with those of the repository.
    $root = $projects | Where-Object Project -EQ '.' | Select-Object -First 1
    return [pscustomobject]@{
        Files = $files; Workflows = $workflows; Projects = $projects; Unread = $unread.ToArray(); Variables = $variables
        Settings = $root ? $root.Settings : (Merge-AlGoSetting -Settings ($repoLayers + $templateProject))
    }
}

function Get-AlGoEnvironment {
    # The environments that AL-Go knows: those of GitHub and those in the settings, by the first word of the name.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in a script block')]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][object]$Settings, [switch]$WithBranchPolicy)
    $notes = [System.Collections.Generic.List[string]]::new()
    $part = Read-GitHubPart { Get-GitHubList -Read Environments -Repository $Session.Repository -ListName 'environments' }
    if ($part.Status -ne 'ok') { $notes.Add("the environments of GitHub ($($part.Note))") }
    $fromGitHub = @{}
    if ($part.Status -eq 'ok') { foreach ($item in $part.Value.Items) { $fromGitHub[[string](Get-PropertyValue $item 'name' '')] = $item } }
    $excluded = @($script:GeneralEnvironments) + @(Get-SettingValue $Settings 'excludeEnvironments' -Default @())
    $inSettings = @(Get-SettingValue $Settings 'environments' -Default @() | ForEach-Object { [string]$_ } | Where-Object { $_ })
    $names = @(@($fromGitHub.Keys | Sort-Object) + $inSettings | Where-Object { $_ -notin $excluded } | Select-Object -Unique)
    if ($names.Count -gt $script:MaxEnvironments) { $notes.Add("$($names.Count - $script:MaxEnvironments) environments (too many)") }
    $rows = foreach ($name in ($names | Select-Object -First $script:MaxEnvironments)) {
        $short = ($name -split ' ')[0]
        $deployTo = Get-SettingValue $Settings "DeployTo$short"
        $item = $fromGitHub[$name]
        $policy = $null -eq $item ? $null : (Get-PropertyValue $item 'deployment_branch_policy')
        $gitHubBranches = $part.Status -ne 'ok' ? 'not read' : ($null -eq $item ? 'no environment in GitHub' : 'all')
        $policyNames = $null
        if ($policy -and (Get-PropertyValue $policy 'protected_branches' $false) -eq $true) { $gitHubBranches = 'protected branches' }
        elseif ($policy -and $WithBranchPolicy) {
            $policies = Read-GitHubPart { Get-GitHubList -Read BranchPolicies -Repository $Session.Repository -ListName 'branch_policies' -Value @{ environment = $name } }
            if ($policies.Status -eq 'ok') {
                $policyNames = @($policies.Value.Items | ForEach-Object { [string](Get-PropertyValue $_ 'name' '') })
                $gitHubBranches = $policyNames.Count ? (Get-GitHubText ($policyNames -join ', ') 300) : 'none'
            } else { $gitHubBranches = 'not read'; $notes.Add("the branches of the environment $(Get-GitHubText $name) ($($policies.Note))") }
        } elseif ($policy) { $gitHubBranches = 'selected branches' }
        $rules = $null -eq $item ? @() : @(Get-PropertyValue $item 'protection_rules' @() | Where-Object { [string](Get-PropertyValue $_ 'type' '') -eq 'required_reviewers' })
        $continuous = Get-SettingValue $deployTo 'ContinuousDeployment'
        [pscustomobject]@{
            Name = $name; Short = $short; IsInGitHub = $null -ne $item; IsInSettings = $name -in $inSettings; HasDeployTo = $deployTo -is [System.Collections.IDictionary]
            BcEnvironment = [string](Get-SettingValue $deployTo 'EnvironmentName' -Default $short)
            Branches = @(Get-SettingValue $deployTo 'Branches'); GitHubBranches = $gitHubBranches; PolicyNames = $policyNames; HasPolicy = $null -ne $policy
            Continuous = $continuous -is [bool] ? $continuous : $null
            IsProductionName = $name -match '\((PROD|Production|FAT|Final Acceptance Test)\)\z'
            Scope = [string](Get-SettingValue $deployTo 'Scope' -Default ''); NeedsApproval = $rules.Count -gt 0
        }
    }
    return [pscustomobject]@{ Rows = @($rows); Unread = $notes.ToArray(); IsGitHubRead = $part.Status -eq 'ok' }
}

function Test-BranchPattern {
    # Can a branch pattern and one of the others mean the same branch? Only simple cases with *; when in doubt, yes.
    [CmdletBinding()]
    [OutputType([bool])]
    param([string]$Pattern, [AllowEmptyCollection()][string[]]$Others)
    foreach ($other in $Others) { if ($Pattern -like $other -or $other -like $Pattern) { return $true } }
    return $false
}

function Get-SettingFinding {
    # Settings that don't fit together. Every text says what is set and what follows, not who is wrong.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Configuration, [Parameter(Mandatory)][pscustomobject]$Environments,
        [AllowEmptyCollection()][string[]]$Versions, [AllowEmptyCollection()][object[]]$Schedules)
    $settings = $Configuration.Settings
    if ($Versions.Count -gt 1) { "The workflow files use different AL-Go versions: $($Versions -join ', '). A full 'Update AL-Go System Files' brings them to one version." }
    $type = [string](Get-SettingValue $settings 'type' -Default 'PTE')
    $template = [string](Get-SettingValue $settings 'templateUrl' -Default '')
    if ($type -notin 'PTE', 'AppSource App') { "type is '$(Get-GitHubText $type)'. AL-Go knows only 'PTE' and 'AppSource App'." }
    if (($type -eq 'PTE' -and $template -match '/AL-Go-AppSource\b') -or ($type -eq 'AppSource App' -and $template -match '/AL-Go-PTE\b')) {
        "type is '$type', but templateUrl is the template for the other type: $(Get-GitHubText $template)."
    }
    $names = @($Environments.Rows | ForEach-Object Short)
    $deployKeys = @($settings.get_Keys() | Where-Object { $_ -match '\ADeployTo.' -and $settings[$_] -is [System.Collections.IDictionary] })
    foreach ($key in $deployKeys) {
        $name = $key.Substring(8)
        if ($name -notin $names) {
            $end = $Environments.IsGitHubRead ? "there is no environment '$(Get-GitHubText $name)' in GitHub or in 'environments', so AL-Go doesn't use these settings." : "'environments' doesn't have it, and the environments of GitHub were not read."
            "The settings have $(Get-GitHubText $key), but $end"
        }
    }
    $pushSetting = @(Get-SettingValue $settings 'CICDPushBranches' | ForEach-Object { [string]$_ })
    $cicd = $Configuration.Workflows | Where-Object File -Match '\ACICD\.ya?ml\z' | Select-Object -First 1
    if ($pushSetting.Count -gt 0 -and $cicd -and $null -ne $cicd.PushBranches -and (Compare-Object $pushSetting @($cicd.PushBranches))) {
        "CICDPushBranches is [$(Get-GitHubText ($pushSetting -join ', '))], but the CI/CD workflow file runs for [$(Get-GitHubText ($cicd.PushBranches -join ', '))]. The file counts. 'Update AL-Go System Files' applies the setting."
    }
    foreach ($item in $Environments.Rows) {
        $label = "Environment '$(Get-GitHubText $item.Name)'"
        $branches = @($item.Branches | ForEach-Object { [string]$_ })
        if ($branches.Count -eq 0 -and -not $item.HasPolicy -and $Session.DefaultBranch -ne 'main' -and ($Environments.IsGitHubRead -or $item.IsInGitHub)) {
            "${label}: no branches are set, so AL-Go allows only 'main', but the default branch is '$(Get-GitHubText $Session.DefaultBranch)'."
        }
        if ($branches.Count -gt 0 -and $null -ne $item.PolicyNames -and @($branches | Where-Object { Test-BranchPattern -Pattern $_ -Others $item.PolicyNames }).Count -eq 0) {
            "${label}: a branch must be allowed by GitHub [$($item.GitHubBranches)] and by the settings [$(Get-GitHubText ($branches -join ', '))], and no branch is in both."
        }
        if ($item.Continuous -eq $true -and $branches.Count -gt 0 -and $cicd -and $cicd.PushBranches) {
            $never = @($branches | Where-Object { -not (Test-BranchPattern -Pattern $_ -Others $cicd.PushBranches) })
            if ($never.Count -gt 0) { "${label}: continuous deployment is on for [$(Get-GitHubText ($never -join ', '))], but CI/CD doesn't start by itself for a push to these branches." }
        }
    }
    foreach ($item in $Schedules) {
        if ($item.InSettings -and $item.InWorkflow -ne $item.InSettings) {
            "The schedule of '$($item.Workflow)' is '$($item.InSettings)' in the settings, but '$($item.InWorkflow)' in the workflow file. The file counts. 'Update AL-Go System Files' applies the setting."
        }
    }
    $runner, $shell = [string](Get-SettingValue $settings 'runs-on' -Default ''), [string](Get-SettingValue $settings 'shell' -Default '')
    if ($runner -match 'ubuntu|linux' -and $shell -eq 'powershell') { "runs-on is '$(Get-GitHubText $runner)', but shell is 'powershell' (Windows PowerShell), which Linux doesn't have. Use 'pwsh'." }
    # https://github.com/microsoft/AL-Go/blob/main/DEPRECATIONS.md
    $all = @($Configuration.Files | ForEach-Object { @($_.Settings.get_Keys()) }) + @($Configuration.Variables.Values | Where-Object { $_ -is [System.Collections.IDictionary] } | ForEach-Object { @($_.get_Keys()) })
    foreach ($old in $all | Where-Object { $_ -in 'unusedALGoSystemFiles', 'alwaysBuildAllProjects', 'cleanModePreprocessorSymbols' -or ($_ -match '.Schedule\z' -and $_ -ne 'workflowSchedule') } | Sort-Object -Unique) {
        "$(Get-GitHubText $old) is an old setting that Microsoft has replaced or removed: see https://aka.ms/algodeprecations."
    }
    foreach ($special in 'ConditionalSettings', 'protectedSettings') {
        if ($special -in $all) { "There are $special. This report doesn't evaluate them, so a different value can apply to some branches, workflows or projects." }
    }
}

function Get-AlGoSetting {
    <#
    .SYNOPSIS
        The AL-Go version, type, countries, environments and schedules, and settings that don't fit together.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $configuration = Get-AlGoConfiguration -Session $Session
    $settings = $configuration.Settings
    $environments = Get-AlGoEnvironment -Session $Session -Settings $settings -WithBranchPolicy
    $unread = [System.Collections.Generic.List[string]]::new([string[]]@(@($configuration.Unread) + @($environments.Unread)))

    $versions = @($configuration.Workflows | ForEach-Object Versions | Select-Object -Unique | Sort-Object)
    $newest = Read-GitHubPart { [string](Get-PropertyValue (Invoke-GitHubRead -Read NewestAlGo).Data 'tag_name' '') }
    if ($newest.Status -ne 'ok') { $unread.Add("the newest AL-Go version ($($newest.Note))") }
    $isUpToDate = 'not known'
    if ($newest.Status -eq 'ok' -and $newest.Value -match '\Av\d+(\.\d+)+\z' -and $versions.Count -gt 0 -and @($versions | Where-Object { $_ -notmatch '\Av\d+(\.\d+)+\z' }).Count -eq 0) {
        $latest = [version]$newest.Value.Substring(1)
        $isUpToDate = @($versions | Where-Object { [version]$_.Substring(1) -lt $latest }).Count -eq 0 ? 'yes' : 'no'
    }
    $template = [string](Get-SettingValue $settings 'templateUrl' -Default '')
    # Each project has its own countries. Without a project file, the settings of the repository count.
    $countrySources = $configuration.Projects.Count ? @($configuration.Projects | ForEach-Object Settings) : @($settings)
    $countries = @($countrySources | ForEach-Object { Get-SettingValue $_ 'country' -Default 'us'; Get-SettingValue $_ 'additionalCountries' } | ForEach-Object { [string]$_ } | Where-Object { $_ } | Select-Object -Unique)
    $schedules = @(foreach ($workflow in $configuration.Workflows) {
            $file = $configuration.Files | Where-Object { $_.Workflow -and -not $_.IsProject -and $_.Workflow -eq $workflow.Name } | Select-Object -First 1
            $planned = $file ? [string](Get-SettingValue (Get-SettingValue $file.Settings 'workflowSchedule') 'cron' -Default '') : ''
            if (-not $planned -and $workflow.Crons.Count -eq 0) { continue }
            [pscustomobject][ordered]@{
                Kind = 'Schedule'; Workflow = Get-GitHubText $workflow.Name; InWorkflow = $workflow.Crons.Count ? (Get-GitHubText ($workflow.Crons -join '; ')) : 'none'
                InSettings = Get-GitHubText $planned; Branch = Get-GitHubText $Session.DefaultBranch; TimeZone = 'UTC, unless the workflow file names another one'
            }
        })
    $rows = [System.Collections.Generic.List[object]]::new()
    $rows.Add([pscustomobject][ordered]@{
            Kind = 'Settings'; AlGoVersion = $versions.Count ? (Get-GitHubText ($versions -join ', ')) : 'not found in the workflow files'
            NewestVersion = $newest.Status -eq 'ok' ? (Get-GitHubText $newest.Value) : 'not read'; UpToDate = $isUpToDate
            Template = Get-GitHubText $template; TemplateIs = $template -match '\Ahttps://github\.com/microsoft/AL-Go-(PTE|AppSource)(@\w+)?/?\z' ? "Microsoft's" : ($template ? 'a custom template (not read): updates come from it' : 'not set')
            Type = Get-GitHubText (Get-SettingValue $settings 'type' -Default 'PTE (default)'); Countries = Get-GitHubText ($countries -join ', '); Projects = Get-GitHubText (@($configuration.Projects | ForEach-Object Project) -join ', ') 300
            CICDPushBranches = Get-GitHubText (@(Get-SettingValue $settings 'CICDPushBranches' -Default @('(default)')) -join ', '); DefaultBranch = Get-GitHubText $Session.DefaultBranch
        })
    foreach ($item in $environments.Rows) {
        $continuous = $item.Continuous -is [bool] ? ($item.Continuous ? 'on' : 'off') : ($item.IsProductionName ? 'not set: off, because of the name' : 'not set: on for a sandbox, but a production environment is skipped')
        $rows.Add([pscustomobject][ordered]@{
                Kind = 'Environment'; Name = Get-GitHubText $item.Name; BcEnvironment = Get-GitHubText $item.BcEnvironment
                DefinedIn = @(@($item.IsInGitHub ? 'GitHub' : $null) + @($item.IsInSettings ? 'settings' : $null) | Where-Object { $_ }) -join ' and '
                Branches = @($item.Branches).Count ? (Get-GitHubText (@($item.Branches) -join ', ') 300) : ($item.HasPolicy ? 'not set: the branches of GitHub' : "not set: only 'main'")
                GitHubBranches = $item.GitHubBranches; ContinuousDeployment = $continuous; Scope = Get-GitHubText $item.Scope; Approval = -not $environments.IsGitHubRead ? 'not read' : ($item.NeedsApproval ? 'needed' : 'no')
            })
    }
    foreach ($item in $schedules) { $rows.Add($item) }
    $findings = @(Get-SettingFinding -Session $Session -Configuration $configuration -Environments $environments -Versions $versions -Schedules $schedules)
    if ($isUpToDate -eq 'no') { $findings = @("AL-Go is $($versions -join ', '); the newest version is $($newest.Value). The workflow 'Update AL-Go System Files' makes the update.") + $findings }
    foreach ($text in $findings) { $rows.Add([pscustomobject][ordered]@{ Kind = 'Finding'; Finding = $text }) }
    $notes = @("Settings of the default branch '$(Get-GitHubText $Session.DefaultBranch)'. Another branch can have other settings.")
    if ($environments.Rows.Count) { $notes += $script:EnvironmentSettingsNote }
    if ($unread.Count -gt 0) { $notes += "Not read: $($unread -join '; ')." }
    return [pscustomobject]@{ Status = $unread.Count ? 'incomplete' : 'ok'; Note = $notes -join ' '; Rows = $rows.ToArray() }
}

#endregion

#region Secrets

function Find-SecretReference {
    # Names of secrets in settings: the values of "...SecretName" and "authTokenSecret", and ${{NAME}} in an address.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Value, [string]$Name = '')
    if ($Value -is [System.Collections.IDictionary]) {
        foreach ($key in @($Value.get_Keys())) { Find-SecretReference -Value $Value[$key] -Name $key }
    } elseif ($Value -is [array]) {
        foreach ($item in $Value) { Find-SecretReference -Value $item -Name $Name }
    } elseif ($Value -is [string]) {
        if ($Name -match '(SecretName|\AauthTokenSecret)\z' -and $Value) {
            # Somebody can put the secret itself here by mistake. Only what can be a name is shown.
            $isName = $Value -match '\A[A-Za-z0-9_-]{1,100}\z' -and -not ($Value.Length -ge 40 -and $Value -match '\d') -and (Hide-SecretText -Text $Value) -ceq $Value
            [pscustomobject]@{ Secret = $isName ? $Value : 'not a name of a secret (not shown)'; Setting = $Name }
        }
        foreach ($match in [regex]::Matches($Value, '\$\{\{\s*(?<name>[A-Za-z_][A-Za-z0-9_]*)\s*\}\}')) { [pscustomobject]@{ Secret = $match.Groups['name'].Value; Setting = $Name } }
    }
}

function Get-SecretNameList {
    # The names in one list of secrets. $null means not read.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in a script block')]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Read, [Parameter(Mandatory)][string]$Place, [string]$Environment)
    $part = Read-GitHubPart {
        $list = Get-GitHubList -Read $Read -Repository $Session.Repository -ListName 'secrets' -Value ($Environment ? @{ environment = $Environment } : @{})
        if ($list.HasMore) { throw 'the list is too long' }
        , @($list.Items | ForEach-Object { ([string](Get-PropertyValue $_ 'name' '')).ToUpperInvariant() })
    }
    return [pscustomobject]@{ Place = $Place; Environment = $Environment; IsRead = $part.Status -eq 'ok'; Note = $part.Note; Names = $part.Status -eq 'ok' ? @($part.Value) : @() }
}

function Get-EnvironmentSecretRow {
    # Which authentication secret the deployment to one environment finds. The order is the one of Deploy.ps1:
    # <first word>-AuthContext, <first word>_AuthContext, AuthContext. GitHub has no names with "-": only an Azure Key Vault has.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Environment, [Parameter(Mandatory)][object[]]$Lists, [bool]$HasKeyVault, [AllowEmptyCollection()][string[]]$OtherEnvironments = @())
    $own = "$($Environment.Short)_AUTHCONTEXT".ToUpperInvariant()
    $usable = @($Lists | Where-Object { -not $_.Environment -or $_.Environment -eq $Environment.Name })
    $canExist = $Environment.Short -match '\A[A-Za-z_][A-Za-z0-9_]*\z'
    $row = [pscustomobject][ordered]@{
        Kind = 'Secret'; For = "deployment to $(Get-GitHubText $Environment.Name)"; Expected = $canExist ? "$own, or AUTHCONTEXT in the environment" : 'AUTHCONTEXT in the environment (the name of the environment has characters that a secret name can''t have)'
        State = ''; Where = ''; Similar = ''; Effect = ''
    }
    $unread = @($usable | Where-Object { -not $_.IsRead } | ForEach-Object Place)
    $specific = @($usable | Where-Object { $own -in $_.Names })
    $inEnvironment = @($usable | Where-Object { $_.Environment -and 'AUTHCONTEXT' -in $_.Names })
    $shared = @($usable | Where-Object { -not $_.Environment -and 'AUTHCONTEXT' -in $_.Names })
    if ($specific.Count) { $row.State = 'found'; $row.Where = "$own in the $($specific[0].Place)"; return $row }
    if ($inEnvironment.Count) { $row.State = 'found'; $row.Where = "AUTHCONTEXT in the $($inEnvironment[0].Place)"; return $row }

    # Names that somebody probably made for this environment: with the name in Business Central, or with other signs.
    $normal = { param($Text) ($Text -replace '[^A-Za-z0-9]', '').ToUpperInvariant() }
    $others = @($OtherEnvironments | ForEach-Object { "$($_)_AUTHCONTEXT".ToUpperInvariant() })
    $candidates = @(foreach ($list in $Lists) {
            foreach ($name in $list.Names) {
                if ($name -notmatch 'AUTH_?CONTEXT' -or $name -eq 'AUTHCONTEXT' -or ($name -in $others -and -not $list.Environment)) { continue }
                $base = & $normal ($name -replace '_?AUTH_?CONTEXT', '')
                [pscustomobject]@{ Text = "$name in the $($list.Place)"; IsClose = $base -and $base -in (& $normal $Environment.Short), (& $normal $Environment.BcEnvironment), (& $normal $Environment.Name) }
            }
        })
    $close = @($candidates | Where-Object IsClose)
    $row.Similar = Get-GitHubText (@($close.Count ? $close : $candidates | ForEach-Object Text | Select-Object -First 5) -join '; ') 400
    if ($shared.Count) {
        $row.State = 'only the general one'; $row.Where = "AUTHCONTEXT in the $($shared[0].Place)"
        $row.Effect = 'Every environment without its own secret uses this one sign-in, without a warning in the log.'
        if ($unread.Count) { $row.Effect += " Not read: $($unread -join ', ')." }
        return $row
    }
    if ($unread.Count) { $row.State = 'not read'; $row.Effect = "Not found in the lists that were read. Not read: $($unread -join ', '). So it isn't known whether it is missing."; return $row }
    if ($HasKeyVault) { $row.State = 'not in GitHub'; $row.Effect = 'It can be in the Azure Key Vault of the project, which this report doesn''t read. Its name there has "-", such as {0}-AuthContext.' -f (Get-GitHubText $Environment.Short); return $row }
    $row.State = $close.Count ? 'named differently' : 'missing'
    $row.Effect = switch ($Environment) {
        { $_.Continuous -eq $true } { 'CI/CD fails for this environment.'; break }
        { $_.Continuous -eq $false -or $_.IsProductionName } { 'CI/CD doesn''t deploy here.'; break }
        default { 'CI/CD ends green, but nothing is deployed: it only writes a notice in the log.' }
    }
    $row.Effect += ' "Publish To Environment" fails.'
    return $row
}

function Get-AlGoSecret {
    <#
    .SYNOPSIS
        Which secrets the settings and workflows need, and which are missing or have another name. Names only, never values.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $configuration = Get-AlGoConfiguration -Session $Session
    $settings = $configuration.Settings
    $environments = Get-AlGoEnvironment -Session $Session -Settings $settings
    $unread = [System.Collections.Generic.List[string]]::new([string[]]@(@($configuration.Unread) + @($environments.Unread)))
    $lists = @(
        Get-SecretNameList -Session $Session -Read RepoSecrets -Place 'repository'
        Get-SecretNameList -Session $Session -Read OrgSecrets -Place 'organization'
        foreach ($item in ($environments.Rows | Where-Object IsInGitHub)) { Get-SecretNameList -Session $Session -Read EnvSecrets -Place "environment $(Get-GitHubText $item.Name)" -Environment $item.Name }
    )
    foreach ($list in ($lists | Where-Object { -not $_.IsRead })) { $unread.Add("secrets of the $($list.Place) ($($list.Note))") }
    # Build jobs and most others don't run in an environment, so they can't use its secrets.
    $general = @($lists | Where-Object { -not $_.Environment })
    $hasKeyVault = 'AZURE_CREDENTIALS' -in @($lists | ForEach-Object Names) -or [bool](Get-SettingValue $settings 'keyVaultName' -Default '')
    $rows = [System.Collections.Generic.List[object]]::new()
    $shorts = @($environments.Rows | ForEach-Object Short)
    foreach ($item in $environments.Rows) {
        $rows.Add((Get-EnvironmentSecretRow -Environment $item -Lists $lists -HasKeyVault $hasKeyVault -OtherEnvironments @($shorts | Where-Object { $_ -ne $item.Short })))
    }

    # Named in the settings, or used by name in a workflow file: needed. Only in a lookup list of AL-Go: optional.
    $needed = [ordered]@{}
    $sources = @($configuration.Files | ForEach-Object { [pscustomobject]@{ Name = $_.Path; Settings = $_.Settings } }) +
    @($configuration.Variables.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Name = "variable $_"; Settings = $configuration.Variables[$_] } })
    foreach ($source in $sources) {
        foreach ($found in Find-SecretReference -Value $source.Settings) {
            $needed[$found.Secret.ToUpperInvariant()] = @($needed[$found.Secret.ToUpperInvariant()] | Where-Object { $_ }) + "$($found.Setting) in $($source.Name)"
        }
    }
    foreach ($workflow in $configuration.Workflows) {
        foreach ($name in $workflow.Secrets) { $needed[$name.ToUpperInvariant()] = @($needed[$name.ToUpperInvariant()] | Where-Object { $_ }) + $workflow.Path }
    }
    $delivery = Get-SettingValue $settings 'deliverToAppSource'
    if ((Get-SettingValue $delivery 'continuousDelivery' -Default $false) -eq $true) { $needed['APPSOURCECONTEXT'] = @($needed['APPSOURCECONTEXT'] | Where-Object { $_ }) + 'deliverToAppSource.continuousDelivery' }
    $optional = @($configuration.Workflows | ForEach-Object Lookups | ForEach-Object { $_.ToUpperInvariant() } | Where-Object { $_ -notlike '*AUTHCONTEXT' } | Sort-Object -Unique)
    $isGeneralRead = @($general | Where-Object { -not $_.IsRead }).Count -eq 0
    $unused = [ordered]@{}   # state -> optional names that aren't set: one row for all of them
    foreach ($name in @($needed.get_Keys()) + @($optional | Where-Object { -not $needed.Contains($_) })) {
        $isNeeded = $needed.Contains($name)
        $place = $general | Where-Object { $name -in $_.Names } | Select-Object -First 1
        $elsewhere = @($lists | Where-Object { $_.Environment -and $name -in $_.Names } | ForEach-Object Place)
        $plain = $name -replace '_', ''
        $similar = @(foreach ($list in $lists) { foreach ($other in $list.Names) { if ($other -ne $name -and ($other -replace '_', '') -eq $plain) { "$other in the $($list.Place)" } } })
        $state = $place ? 'found' : ($elsewhere.Count ? 'only in an environment' : (-not $isGeneralRead ? 'not read' : ($hasKeyVault ? 'not in GitHub' : ($similar.Count ? 'named differently' : ($isNeeded ? 'missing' : 'not set (optional)')))))
        if (-not $isNeeded -and $state -in 'not set (optional)', 'not in GitHub', 'not read' -and -not $similar.Count) { $unused[$state] = @($unused[$state] | Where-Object { $_ }) + $name; continue }
        $rows.Add([pscustomobject][ordered]@{
                Kind = 'Secret'; For = $isNeeded ? (Get-GitHubText (@($needed[$name] | Select-Object -Unique) -join '; ') 300) : 'AL-Go looks for it; most projects don''t need it'
                Expected = Get-GitHubText $name; State = $state; Where = $place ? $place.Place : ($elsewhere -join '; '); Similar = $similar -join '; '
                Effect = $state -eq 'only in an environment' ? 'Only a job that runs in this environment can use it.' : ($state -eq 'not in GitHub' ? 'It can be in the Azure Key Vault of the project, which this report doesn''t read.' : '')
            })
    }
    foreach ($state in @($unused.get_Keys())) {
        $rows.Add([pscustomobject][ordered]@{
                Kind = 'Secret'; For = 'AL-Go looks for them; most projects don''t need all of these'; Expected = Get-GitHubText ($unused[$state] -join ', ') 600; State = $state; Where = ''; Similar = ''; Effect = ''
            })
    }
    $problems = @($rows | Where-Object State -In 'missing', 'named differently')
    $notes = [System.Collections.Generic.List[string]]::new()
    $notes.Add("$($problems.Count) secrets are missing or named differently. GitHub shows only names: a secret with the right name can still have a wrong or expired value.")
    $silent = @($rows | Where-Object Effect -Like '*ends green, but nothing is deployed*' | ForEach-Object { $_.For })
    if ($environments.Rows.Count) { $notes.Add($script:EnvironmentSettingsNote) }
    if ($silent.Count) { $notes.Add("CI/CD would be green without deploying: $($silent -join ', ').") }
    if ($unread.Count) { $notes.Add("Not read: $($unread -join '; ').") }
    return [pscustomobject]@{ Status = $unread.Count ? 'incomplete' : 'ok'; Note = $notes -join ' '; Rows = $rows.ToArray() }
}

#endregion

function Get-AlGoReport {
    <#
    .SYNOPSIS
        One report about an AL-Go repository. A problem becomes a result with its status and a note.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$ProjectFolder, [string]$Repository, [Parameter(Mandatory)][ValidateSet('Runs', 'Run', 'Settings', 'Secrets', 'Deployments')][string]$Show,
        [string]$RunId, [string]$Branch, [string]$Environment, [switch]$Failed, [ValidateRange(1, 50)][int]$Top = 10
    )
    $result = [ordered]@{ Project = ''; Repository = ''; ReadAs = 'not read'; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''; Rows = @() }
    try {
        $session = New-GitHubSession -ProjectFolder $ProjectFolder -Repository $Repository
        $result.Project, $result.Repository, $result.ReadAs = $session.Project, $session.Repository, $session.ReadAs
        $report = switch ($Show) {
            'Runs' { Get-AlGoRunList -Session $session -Branch $Branch -Failed:$Failed -Top $Top }
            'Run' { Get-AlGoRun -Session $session -RunId $RunId -Top $Top }
            'Settings' { Get-AlGoSetting -Session $session }
            'Secrets' { Get-AlGoSecret -Session $session }
            'Deployments' { Get-AlGoDeployment -Session $session -Environment $Environment -Top $Top }
        }
        $result.Status, $result.Note, $result.Rows = $report.Status, $report.Note, $report.Rows
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = Hide-SecretText -Text (ConvertTo-OneLine -Text $_.Exception.Message)
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'Get-AlGoReport'
