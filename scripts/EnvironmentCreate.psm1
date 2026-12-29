#Requires -Version 7.4
<#
    EnvironmentCreate - creates one new F&O sandbox: a developer environment (UDE) or a normal sandbox (USE). Approved by
    the maintainer on 2026-12-29. Import D365Skills, DataRead, DataverseFlow, PowerPlatform, EnvironmentInfo, TenantLicense,
    EnvironmentCheck, ChangeDraft and BapTools first.

    The steps are those of ChangeDraft.psm1: draft file -> preview that only reads -> saved draft named by its hash ->
    Complete-EnvironmentCreate with the hash and the word -> everything is read again -> one start -> read back.

    Two ways, and the tenant decides which one is possible:
    - BapTools, the normal way: New-UnifiedEnvironmentV2 of d365bap.tools, in its own process (BapTools.psm1). It is not
      one request: it creates the environment, installs the platform app (up to 3 tries) and starts the installation of
      F&O with an action that Microsoft doesn't document. It waits between them, so the process works for an hour or more.
    - Microsoft, the second way: one documented request, and Microsoft does the rest. It is the only way in a tenant that
      must choose a macro region: d365bap.tools 0.5.45 knows only locations.

    What it can never do: production, trial or default environments, a copy, a change or deletion of an environment, or
    an installation into an environment that somebody else created.

    If the process of BapTools stops halfway, there is an environment without F&O. environmentContinue starts the same
    command again for exactly that environment, as a change of its own with its own preview and yes.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Kind = 'environment'
$script:ExecuteWord = @{ environmentCreate = 'EnvironmentCreate'; environmentContinue = 'EnvironmentContinue' }
$script:DraftKeys = @{
    environmentCreate   = 'operation', 'name', 'domain', 'kind', 'location', 'macroRegion', 'template', 'language', 'currency', 'demoData', 'version', 'securityGroupId', 'method'
    environmentContinue = 'operation', 'run'
}
$script:DeveloperTemplate = 'D365_DeveloperEdition'
$script:FnoApp = 'msdyn_FinanceAndOperationsProvisioningAppAnchor'
$script:StartChecks = 30       # how often the start is checked, every 10 seconds
$script:WhatIsSent = @{
    BapTools  = 'd365bap.tools (New-UnifiedEnvironmentV2) works with several requests: it creates the environment, installs "Dynamics 365 Finance and Operations Platform Tools" (up to 3 tries), and starts the F&O installation with an action that Microsoft doesn''t document. This computer must stay on, awake and connected until F&O is being installed, which can take more than an hour.'
    Microsoft = 'One documented request of Microsoft. Microsoft does all steps, also when this computer is off.'
}

function Get-EnvironmentDraftFolder {
    <#
    .SYNOPSIS
        The folder for saved drafts. Tests replace it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return Get-D365DataFolder -Name 'environment-drafts'
}

function Test-EnvironmentContent {
    # The values of a new environment, checked. Called for the draft file, and again for the saved draft.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Draft)
    $patterns = [ordered]@{
        name            = '\A[A-Za-z0-9](?:[A-Za-z0-9 _-]{0,17}[A-Za-z0-9])?\z', '1 to 19 letters, digits, spaces, hyphens or underscores'
        domain          = '\A[a-z0-9](?:[a-z0-9-]{0,17}[a-z0-9])?\z', '1 to 19 small letters, digits or hyphens: the first part of the address, which can''t be changed later'
        kind            = '\A(?:UDE|USE)\z', '"UDE" (developer environment) or "USE" (normal sandbox)'
        location        = '\A[a-z]{2,40}\z', 'the code of a location, such as unitedstates'
        macroRegion     = '\A[a-z]{2,30}(?:-[a-z]{2,30}){0,4}\z', 'the ID of a macro region, such as north-america'
        template        = '\A(?:D365_FinOps_[A-Za-z]{2,30}|D365_DeveloperEdition)\z', 'the ID of an F&O template, such as D365_FinOps_Finance'
        currency        = '\A[A-Z]{3}\z', 'a currency code, such as USD'
        version         = '\A10\.0\.[0-9]{2}\z', 'an F&O version, such as 10.0.49'
        securityGroupId = '\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z', 'the object ID of a group in Microsoft Entra, in small letters'
        method          = '\A(?:BapTools|Microsoft)\z', '"BapTools" or "Microsoft", or nothing: then the plugin chooses'
    }
    $content = [ordered]@{}
    foreach ($name in $patterns.Keys) {
        $value = $Draft[$name]
        if ($null -eq $value -or $value -eq '') { $content[$name] = ''; continue }
        if ($value -isnot [string] -or $value -cnotmatch $patterns[$name][0]) { throw "'$name' must be $($patterns[$name][1])." }
        $content[$name] = $value
    }
    foreach ($name in 'name', 'domain', 'kind') { if (-not $content[$name]) { throw "'$name' is missing: $($patterns[$name][1])." } }
    if ([bool]$content.location -eq [bool]$content.macroRegion) { throw "Give 'location', or 'macroRegion' if the tenant must choose one. Not both." }
    if ($Draft['demoData'] -isnot [bool]) { throw "'demoData' must be true (Microsoft's demo data) or false (empty). Ask the user." }
    $content.demoData = $Draft['demoData']
    $language = $Draft['language']
    if ($null -ne $language -and ($language -isnot [long] -or $language -lt 1000 -or $language -gt 99999)) { throw "'language' must be a language number, such as 1033 for English (United States)." }
    $content.language = $null -eq $language ? [long]0 : $language
    return $content
}

function Read-EnvironmentInput {
    <#
    .SYNOPSIS
        Reads and checks a draft file for a new environment. Sends nothing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Path)
    $draft = Read-ChangeDraftInput -Path $Path -Keys $script:DraftKeys
    try {
        if ($draft['operation'] -ceq 'environmentContinue') {
            if ($draft['run'] -isnot [string] -or $draft['run'] -cnotmatch '\A[0-9a-f]{64}\z') { throw "'run' must be the 64 characters of the draft that created the environment." }
            return [pscustomobject]@{ Operation = 'environmentContinue'; Content = [ordered]@{ run = $draft['run'] } }
        }
        return [pscustomobject]@{ Operation = 'environmentCreate'; Content = Test-EnvironmentContent -Draft $draft }
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "$($_.Exception.Message) Nothing was sent.")
    }
}

#region Reads

function Get-SentRecord {
    # The changes that were sent from this computer, newest first. A draft that was refused doesn't count.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Folder, [string]$Hash)
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return }
    foreach ($file in Get-ChildItem -LiteralPath $Folder -Filter "$($Hash ? $Hash : '*').*.sent" -File | Sort-Object { $_.Name.Split('.')[1] } -Descending) {
        try {
            $stored = ConvertFrom-JsonText -Json ([IO.File]::ReadAllText($file.FullName))
            $time = [datetime]::ParseExact($file.Name.Split('.')[1], 'yyyyMMddHHmmssfff', [cultureinfo]::InvariantCulture)
            [pscustomobject]@{ Hash = $file.Name.Split('.')[0]; SentAt = $time; Operation = [string]$stored['operation']; Target = $stored['target']; Content = $stored['content']; ProjectFolder = [string]$stored['projectFolder'] }
        } catch { Write-Verbose "The file $($file.Name) was not read: $($_.Exception.Message)" }
    }
}

function Get-NamedEnvironment {
    # The environments with exactly this display name, as facts.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Name)
    $list = Invoke-D365AdminRead -Session $Session -Read Environments
    if (-not $list.Complete) { throw (New-D365Error -Status 'failed' -Message "The list of environments was not read completely. $($list.Note)") }
    foreach ($item in $list.Items) { if ((Get-ShortText $item 'displayName') -eq $Name) { ConvertTo-EnvironmentFact -Answer $item } }
}

function Get-CreatePlan {
    # Everything that the preview shows and the second check compares. Reads only.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content, [Parameter(Mandatory)][string]$Folder)
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'environmentAdmin'
    $session = New-D365AdminSession -Config $Config -Service PowerPlatform
    try { $locations = Invoke-D365AdminRead -Session $session -Read Locations } finally { Remove-D365AdminSession -Session $session }
    $needsMacro = [string](Get-PropertyValue $locations.Answer 'locationSelectionMode' '') -eq 'MacroRegion'
    $regions = @(Get-PropertyValue $locations.Answer 'macroRegions' @() | ForEach-Object { Get-ShortText $_ 'macroRegionId' })
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'draft-error' -Message "$Reason Nothing was sent.") }
    if ($needsMacro -and -not $Content.macroRegion) { & $fail "This tenant must choose a macro region, not a location. Possible: $($regions -join ', '). Write it as 'macroRegion'." }
    if (-not $needsMacro -and $Content.macroRegion) { & $fail "This tenant chooses a location, not a macro region. Write it as 'location'." }
    if ($Content.macroRegion -and $Content.macroRegion -cnotin $regions) { & $fail "The macro region '$($Content.macroRegion)' isn't open for this tenant. Possible: $($regions -join ', ')." }

    $method = $Content.method ? $Content.method : ($needsMacro ? 'Microsoft' : 'BapTools')
    $reason = $needsMacro ? 'the tenant must choose a macro region, and d365bap.tools knows only locations' : ($Content.method ? 'chosen in the draft' : 'the normal way of the plugin')
    if ($method -eq 'BapTools') {
        if ($needsMacro) { & $fail "d365bap.tools can't create an environment here: $reason. Leave 'method' out." }
        if ($Content.kind -ceq 'UDE' -and $Content.template -notin '', $script:DeveloperTemplate) { & $fail "d365bap.tools creates a UDE only with the template $($script:DeveloperTemplate). Leave 'template' out." }
        if ($Content.kind -ceq 'USE' -and $Content.template -in '', $script:DeveloperTemplate) { & $fail "A USE needs an F&O template, such as D365_FinOps_Finance or D365_FinOps_SCM. It depends on the licenses of the customer: ask the user." }
    } else {
        if ($Content.template -in '', $script:DeveloperTemplate) { & $fail "Microsoft's request needs an F&O template, such as D365_FinOps_Finance, also for a UDE. It depends on the licenses of the customer: ask the user." }
        if (-not $Content.language -or -not $Content.currency) { & $fail "Microsoft's request needs 'language' and 'currency', such as 1033 and USD. Ask the user, or take those of a similar environment." }
        if ($Content.version) { & $fail "Microsoft's request can't choose the F&O version: it installs the newest. Leave 'version' out." }
    }
    $template = $method -eq 'BapTools' -and $Content.kind -ceq 'UDE' ? $script:DeveloperTemplate : $Content.template
    $check = Get-D365CreateCheck -Config $Config -Name $Content.name -Domain $Content.domain -Location $Content.location -MacroRegion $Content.macroRegion -Template $template -Type 'Sandbox'
    if ($check.Status -notin 'ok', 'incomplete') { throw (New-D365Error -Status $check.Status -Message "The rules were not checked: $($check.Note) Nothing was sent.") }
    $nameRow = @($check.Rows | Where-Object Check -EQ 'Name and address are free') | Select-Object -First 1
    $before = @(Get-SentRecord -Folder $Folder | Where-Object { $_.Operation -eq 'environmentCreate' -and $_.Content['name'] -eq $Content.name -and $_.Target['tenantId'] -eq $signIn.TenantId }) | Select-Object -First 1
    return [pscustomobject]@{
        SignIn = $signIn; Method = $method; Reason = $reason; Template = $template; Check = $check
        NameResult = $nameRow ? $nameRow.Result : 'not read'; NameFound = $nameRow ? $nameRow.Found : ''
        Problems = @($check.Rows | Where-Object Result -EQ 'problem'); SentBefore = $before ? $before.SentAt.ToString('yyyy-MM-dd HH:mm') : 'no'
        LocationMode = $needsMacro ? 'MacroRegion' : 'Location'
    }
}

function Get-CreateState {
    # The state that must be the same in the preview and just before the start.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Plan)
    return [ordered]@{
        duplicates = $Plan.NameResult -eq 'problem' ? $Plan.NameFound : 'none'; nameCheck = $Plan.NameResult; account = $Plan.SignIn.Account
        tenantId = $Plan.SignIn.TenantId; locationMode = $Plan.LocationMode; sentBefore = $Plan.SentBefore
        problems = $Plan.Problems.Count ? (@($Plan.Problems | ForEach-Object Check | Sort-Object) -join ', ') : 'none'
    }
}

function Get-FnoProgress {
    # How far one environment is: its state, running operations and the F&O installation. A part can be missing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Fact)
    $opened = [pscustomobject]@{ Session = $Session; Entry = $null; Fact = $Fact }
    $notRead = [System.Collections.Generic.List[string]]::new()
    $operations = Read-Part -Name 'Operations' -NotRead $notRead -Read { Read-LifecycleOperation -Opened $opened }
    $apps = Read-Part -Name 'Apps' -NotRead $notRead -Read { Get-EnvironmentApp -Opened $opened }
    $app = @($apps ? $apps.Rows : @()) | Where-Object Package -EQ $script:FnoApp | Select-Object -First 1
    $running = @($operations ? $operations.Rows : @()) | Where-Object IsRunning
    $last = @($operations ? $operations.Rows : @()) | Select-Object -First 1
    return [pscustomobject]@{
        Running = $operations ? (@($running | ForEach-Object { "$($_.Operation) for $($_.Duration) ($($_.Stage))" }) -join '; ') : 'not read'
        Last = $last ? "$($last.Operation): $($last.Status)$($last.Error ? ". $($last.Error)" : '')" : ($operations ? 'none' : 'not read')
        LastFailed = [bool]($last -and $last.Status -in 'Failed', 'ValidationFailed')
        Fno = $app ? "$($app.State)$($app.Version -match '\d' ? ", $($app.Version)" : '')$($app.Error ? ". $($app.Error)" : '')" : ($apps -and $apps.Complete ? 'none' : 'not read')
        IsDone = [bool]($app -and $app.State -eq 'Installed' -and $app.Version -match '\d' -and $operations -and -not $running -and $Fact.State -eq 'Ready')
        IsFailed = [bool]($app -and $app.Error); NotRead = $notRead
    }
}

function Get-ContinuePlan {
    # A creation of this computer that stopped halfway: the environment exists, and nobody installs F&O.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Run, [Parameter(Mandatory)][string]$Folder)
    $fail = { param([string]$Reason) throw (New-D365Error -Status 'refused' -Message "$Reason Nothing was sent.") }
    $record = Get-SentRecord -Folder $Folder -Hash $Run | Select-Object -First 1
    if (-not $record -or $record.Operation -ne 'environmentCreate') { & $fail 'This computer has no record of such a creation. The user goes on in the Power Platform admin center.' }
    $signIn = Resolve-D365SignIn -Config $Config -Purpose 'environmentAdmin'
    if ($record.Target['tenantId'] -ne $signIn.TenantId -or $record.Target['account'] -ne $signIn.Account) { & $fail 'The environment was created in another tenant or with another account.' }
    if ($record.Content['method'] -ne 'BapTools') { & $fail 'Microsoft does all steps of that creation. Look at its progress, and wait.' }
    $newer = @(Get-SentRecord -Folder $Folder | Where-Object { $_.Operation -eq 'environmentContinue' -and $_.Content['run'] -eq $Run }) | Select-Object -First 1
    $worker = (Read-BapRunResult -RunFolder (Get-BapRunFolder -Id ($newer ? $newer.Hash : $Run))).Worker
    if ($worker -eq 'running') { & $fail 'The process of d365bap.tools still works on it. Wait.' }
    $session = New-D365AdminSession -Config $Config -Service PowerPlatform
    try {
        $found = @(Get-NamedEnvironment -Session $session -Name $record.Content['name'])
        if ($found.Count -ne 1) { & $fail "There are $($found.Count) environments with the name '$($record.Content['name'])', and there must be exactly one." }
        $fact = $found[0]
        $created = ConvertTo-UtcDate -Value "$($fact.CreatedUtc.Replace(' ', 'T'))Z"
        if (-not $created -or $created -lt $record.SentAt.ToUniversalTime().AddMinutes(-10)) { & $fail "$($fact.FullName) is older than that creation, so it isn't its result." }
        if ($fact.Type -ne 'Sandbox') { & $fail "$($fact.FullName) has the type $($fact.Type)." }
        $progress = Get-FnoProgress -Session $session -Fact $fact
    } finally { Remove-D365AdminSession -Session $session }
    if ($progress.NotRead.Count -gt 0) { & $fail "It isn't known if something still runs: $($progress.NotRead -join ' ')" }
    if ($progress.Running) { & $fail "An operation still runs in $($fact.FullName): $($progress.Running)." }
    if ($progress.Fno -ne 'none' -or $fact.HasFnoLink) { & $fail "The F&O installation of $($fact.FullName) was already started ($($progress.Fno)). A second one makes both fail." }
    return [pscustomobject]@{ SignIn = $signIn; Record = $record; Fact = $fact; Worker = $worker; Progress = $progress }
}

function Get-ContinueState {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Plan)
    return [ordered]@{ environmentId = $Plan.Fact.Id; environment = $Plan.Fact.FullName; account = $Plan.SignIn.Account; tenantId = $Plan.SignIn.TenantId; fno = $Plan.Progress.Fno }
}

#endregion

#region Preview and start

function New-EnvironmentDraft {
    <#
    .SYNOPSIS
        The preview: checks the rules, chooses the way, and saves the draft. Creates nothing.
    .DESCRIPTION
        Returns the row for the user and Checks, the rows of the check. With a problem, no draft is saved, and Status is
        duplicate (the name is used) or refused.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Request, [Parameter(Mandatory)][string]$ProjectFolder, [Parameter(Mandatory)][string]$Folder)
    $row = [ordered]@{ Project = $Config.Name; Status = 'preview'; Operation = $Request.Operation }
    if ($Request.Operation -ceq 'environmentContinue') {
        $plan = Get-ContinuePlan -Config $Config -Run $Request.Content.run -Folder $Folder
        $row.TenantId = $plan.SignIn.TenantId; $row.Account = "$($plan.SignIn.Alias) ($($plan.SignIn.Account))"
        $row.Environment = $plan.Fact.FullName; $row.EnvironmentId = $plan.Fact.Id; $row.CreatedUtc = $plan.Fact.CreatedUtc
        $row.Change = "Install F&O in this environment ($($plan.Record.Content['kind'])), which was created on $($plan.Record.SentAt.ToString('yyyy-MM-dd HH:mm')) and has no F&O yet."
        $first = $plan.Record.Content
        $row.DemoData = $first['demoData'] ? 'yes, Microsoft''s demo data' : 'no, empty'
        $row.FnoVersion = $first['version'] ? [string]$first['version'] : 'the newest that Microsoft offers'
        $row.WhatIsSent = "$($script:WhatIsSent.BapTools) The environment exists already, so the first step is left out."
        $state = Get-ContinueState -Plan $plan
        $content = $Request.Content
        $checks = @()
    } else {
        $content = $Request.Content
        $plan = Get-CreatePlan -Config $Config -Content $content -Folder $Folder
        $checks = $plan.Check.Rows
        $row.TenantId = $plan.SignIn.TenantId; $row.Account = "$($plan.SignIn.Alias) ($($plan.SignIn.Account))"
        $row.Name = $content.name; $row.Address = "$($content.domain).crm... and $($content.domain).operations... (can't be changed later)"
        $row.Kind = $content.kind -ceq 'UDE' ? 'UDE: developer environment, for X++ from Visual Studio. It can''t become a normal sandbox later' : 'USE: normal sandbox, without developer tools'
        $row.Place = $content.macroRegion ? "macro region $($content.macroRegion): Microsoft chooses the Azure region, and it can be one without F&O sandboxes" : "location $($content.location)"
        $blocked = $plan.NameResult -eq 'problem' ? 'duplicate' : ($plan.Problems.Count -gt 0 -or $plan.NameResult -ne 'info' ? 'refused' : '')
        if ($blocked) {
            $row.Status = $blocked
            $row.Note = $blocked -eq 'duplicate' ? "The name or the address is used: $($plan.NameFound). Nothing was created, and no draft was saved." :
            ($plan.Problems.Count -gt 0 ? "Microsoft's rules aren't met: $(@($plan.Problems | ForEach-Object { "$($_.Check): $($_.Found)" }) -join '; '). Nothing was created, and no draft was saved." :
            "It isn't known if the name is free: $($plan.NameFound) An administrator account must see all environments. Nothing was created, and no draft was saved.")
            return [pscustomobject]@{ Row = [pscustomobject]$row; Checks = $checks }
        }
        # A copy of the content with the values that will be sent, so that nothing is decided after the yes.
        $final = [ordered]@{}
        foreach ($name in $content.get_Keys()) { $final[$name] = $content[$name] }
        $final.method = $plan.Method; $final.template = $plan.Template
        if ($plan.Method -eq 'BapTools') {
            $values = @(Invoke-BapToolsRead -SignIn $plan.SignIn -Command 'Preview' -Value $final)[0]
            if ($values['Template'] -cne $final.template -or $values['Location'] -cne $final.location) {
                throw (New-D365Error -Status 'draft-error' -Message "d365bap.tools would use the template $($values['Template']) in $($values['Location']), and not the values of the draft. Nothing was sent.")
            }
            $final.language = [long]$values['Language']; $final.currency = [string]$values['Currency']
        }
        $content = Test-EnvironmentContent -Draft $final
        $row.Template = $content.template; $row.Language = $content.language; $row.Currency = $content.currency
        $row.DemoData = $content.demoData ? 'yes, Microsoft''s demo data' : 'no, empty'
        $row.FnoVersion = $content.version ? "$($content.version). d365bap.tools checks it only after the environment exists" : 'the newest that Microsoft offers'
        $row.SecurityGroup = $content.securityGroupId ? "$($content.securityGroupId): only its members can get in" : 'none: every licensed user of the tenant can be added'
        $row.Method = "$($plan.Method): $($plan.Reason)"
        $row.WhatIsSent = $script:WhatIsSent[$plan.Method]
        $row.Documented = $plan.Method -eq 'BapTools' ? "no: the template $($script:DeveloperTemplate) and the action that installs F&O aren't on Microsoft Learn" : 'yes'
        if ($plan.Method -eq 'BapTools' -and $content.kind -ceq 'USE') { $row.Documented = 'partly: the action that installs F&O isn''t on Microsoft Learn' }
        $row.SentBefore = $plan.SentBefore -eq 'no' ? 'no' : "An environment with this name was started on $($plan.SentBefore) from this computer, and it isn't in the list. Ask the user before you start another one."
        $state = Get-CreateState -Plan $plan
    }
    $row.Undo = 'The plugin can''t delete an environment. An administrator deletes it in the Power Platform admin center, and its address is then blocked for up to 7 days.'
    $row.Duration = 'About 2 to 3 hours until F&O can be used, in the maintainer''s projects. Microsoft gives no time.'
    $target = [ordered]@{ tenantId = $plan.SignIn.TenantId; account = $plan.SignIn.Account }
    if (-not $PSCmdlet.ShouldProcess($Folder, 'Save the draft')) { return }
    $row.Draft = Save-ChangeDraft -Kind $script:Kind -Operation $Request.Operation -ProjectFolder $ProjectFolder -Target $target -Content $content -State $state -Folder $Folder
    $row.ExecuteWord = $script:ExecuteWord[$Request.Operation]
    $row.Note = 'Nothing was created. This is only a preview.'
    return [pscustomobject]@{ Row = [pscustomobject]$row; Checks = $checks }
}

function Wait-BapStart {
    # After the start of the process: waits until the environment is in the list, or the process stopped. Up to 5 minutes.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$RunFolder, [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Name, [string]$EnvironmentId)
    $answer = [ordered]@{ Outcome = 'unknown'; HttpStatus = 'started'; Id = ''; Message = 'The process of d365bap.tools was started, and the environment isn''t in the list yet.' }
    for ($try = 1; $try -le $script:StartChecks; $try++) {
        Start-Sleep -Seconds 10
        $run = Read-BapRunResult -RunFolder $RunFolder
        $hasStopped = $run.Worker -in 'ended', 'stopped'
        if ($hasStopped -and -not $run.Sent) {
            $answer.Outcome = 'rejected'; $answer.HttpStatus = 'not sent'
            $answer.Message = "d365bap.tools stopped before it created anything ($($run.Status ? $run.Status : 'no reason')): $($run.Message)"
            break
        }
        if ($run.Sent) {
            if ($EnvironmentId) {
                # The environment is there already. The process checks its ID before "sent".
                if (-not $hasStopped -or $run.Stage -eq 'finished') { $answer.Outcome = 'accepted'; $answer.Id = $EnvironmentId; $answer.Message = '' }
                else { $answer.Message = "The process of d365bap.tools stopped: $($run.Message)" }
                break
            }
            try { $found = @(Get-NamedEnvironment -Session $Session -Name $Name) } catch { $found = @(); $answer.Message = "The list of environments was not read: $($_.Exception.Message)" }
            if ($found.Count -eq 1) { $answer.Outcome = 'accepted'; $answer.Id = $found[0].Id; $answer.Message = ''; break }
            if ($hasStopped) { $answer.Message = "The process of d365bap.tools stopped, and the environment isn't in the list: $($run.Message)"; break }
        }
    }
    return [pscustomobject]$answer
}

function Complete-EnvironmentCreate {
    <#
    .SYNOPSIS
        Starts a saved draft once, after the user's yes, and reads the result back.
    .DESCRIPTION
        Every error means that nothing was sent. "done" means that the environment exists or the request was accepted, not
        that F&O is ready: Get-EnvironmentProgress shows that.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$ProjectFolder, [Parameter(Mandatory)][string]$Hash, [Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$Execute)
    $context = @{ Config = $Config; Folder = $Folder; Hash = $Hash; Plan = $null; Session = $null; Content = $null }
    $readState = {
        param($Draft, $Context)
        if ($Draft.Operation -ceq 'environmentContinue') {
            $Context.Plan = Get-ContinuePlan -Config $Context.Config -Run ([string]$Draft.Content['run']) -Folder $Context.Folder
            $Context.Content = $Context.Plan.Record.Content
            $state = Get-ContinueState -Plan $Context.Plan
        } else {
            try { $Context.Content = Test-EnvironmentContent -Draft $Draft.Content } catch { throw (New-D365Error -Status 'draft-error' -Message "The saved draft isn't valid: $($_.Exception.Message) Nothing was sent.") }
            $Context.Plan = Get-CreatePlan -Config $Context.Config -Content $Context.Content -Folder $Context.Folder
            $state = Get-CreateState -Plan $Context.Plan
        }
        # Opened before the draft is marked as sent: a problem with the sign-in must stop it here.
        $Context.Session = New-D365AdminSession -Config $Context.Config -Service PowerPlatform
        if ($Context.Content['method'] -eq 'BapTools') { Assert-BapTool } else { $null = Invoke-D365EnvironmentCreate -Session $Context.Session -Value (ConvertTo-CreateValue -Content $Context.Content) -CheckOnly }
        $state
    }
    $send = {
        param($Draft, $Context)
        if ($Context.Content['method'] -ne 'BapTools') { return Invoke-D365EnvironmentCreate -Session $Context.Session -Value (ConvertTo-CreateValue -Content $Context.Content) -Confirm:$false }
        $value = [ordered]@{}
        foreach ($name in @($Context.Content.get_Keys())) { $value[$name] = $Context.Content[$name] }
        $value.environmentId = $Draft.Operation -ceq 'environmentContinue' ? $Context.Plan.Fact.Id : ''
        $run = Start-BapToolsRun -SignIn $Context.Plan.SignIn -Command 'Create' -Value $value -Id $Context.Hash
        Wait-BapStart -RunFolder $run -Session $Context.Session -Name ([string]$Context.Content['name']) -EnvironmentId $value.environmentId
    }
    $readBack = {
        param($Draft, $Context, $Result)
        $null = $Draft, $Result
        $found = @(Get-NamedEnvironment -Session $Context.Session -Name ([string]$Context.Content['name']))
        $found.Count -eq 1 ? "the environment exists: $($found[0].FullName), ID $($found[0].Id), state $($found[0].State). F&O isn't ready yet" : 'no: the environment isn''t in the list yet. Read the progress in a few minutes'
    }
    try {
        $result = Complete-ChangeDraft -Hash $Hash -Folder $Folder -Kind $script:Kind -ProjectFolder $ProjectFolder -Execute $Execute -ExecuteWord $script:ExecuteWord `
            -ReadState $readState -Send $send -ReadBack $readBack -Context $context -WhatIf:$WhatIfPreference
        if ($null -eq $result) { return }   # -WhatIf
        $row = [ordered]@{
            Project = $Config.Name; Status = $result.Status; Operation = $result.Operation; Draft = $Hash; Name = [string]$context.Content['name']; Method = [string]$context.Content['method']
            HttpStatus = $result.HttpStatus; Id = $result.Id; Verified = $result.Verified; Note = $result.Note
        }
        if ($result.Status -eq 'done') { $row.Note = 'Started, not finished.' }
        if ($result.Status -in 'done', 'unknown') { $row.Next = "Read the progress with -Run $Hash. Never start it again before that." }
        return [pscustomobject]$row
    } finally {
        if ($context.Session) { Remove-D365AdminSession -Session $context.Session }
    }
}

function ConvertTo-CreateValue {
    # The values of a draft in the form of Invoke-D365EnvironmentCreate.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    return [ordered]@{
        DisplayName = $Content['name']; DomainName = $Content['domain']; Kind = $Content['kind']; Location = $Content['location']; MacroRegion = $Content['macroRegion']; Template = $Content['template']
        Language = $Content['language']; Currency = $Content['currency']; DemoData = $Content['demoData']; SecurityGroupId = $Content['securityGroupId']
    }
}

#endregion

function Get-EnvironmentProgress {
    <#
    .SYNOPSIS
        How far a creation is that was started from this computer. Reads only.
    .DESCRIPTION
        State: ready, working, stopped (the process of d365bap.tools is gone and F&O isn't being installed), failed, not-visible or
        not-known (a part was not read).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Run, [Parameter(Mandatory)][string]$Folder)
    $row = [ordered]@{ Project = $Config.Name; Status = 'ok'; State = 'not-known'; Name = ''; Environment = ''; EnvironmentId = ''; Dataverse = ''; Fno = ''; Method = ''; StartedAt = ''; Process = ''; RunningNow = ''; LastOperation = ''; FnoInstallation = ''; NotRead = ''; Note = '' }
    $session = $null
    try {
        $record = Get-SentRecord -Folder $Folder -Hash $Run | Select-Object -First 1
        if (-not $record) { throw (New-D365Error -Status 'not-found' -Message 'This computer has no record of such a start. Look at the environment with Get-D365EnvironmentDetail.ps1.') }
        if ($record.Operation -eq 'environmentContinue') {
            $first = Get-SentRecord -Folder $Folder -Hash ([string]$record.Content['run']) | Select-Object -First 1
            if (-not $first) { throw (New-D365Error -Status 'not-found' -Message 'The record of the creation is missing.') }
            $content = $first.Content
        } else { $content = $record.Content }
        $signIn = Resolve-D365SignIn -Config $Config -Purpose 'environmentAdmin'
        if ($record.Target['tenantId'] -ne $signIn.TenantId) { throw (New-D365Error -Status 'config-error' -Message 'This environment was created in another tenant than that of the project folder.') }
        $row.Name = [string]$content['name']; $row.Method = [string]$content['method']; $row.StartedAt = $record.SentAt.ToString('yyyy-MM-dd HH:mm')
        $process = $null
        if ($row.Method -eq 'BapTools') {
            $process = Read-BapRunResult -RunFolder (Get-BapRunFolder -Id $Run)
            $row.Process = "d365bap.tools: $($process.Worker), last step '$($process.Stage)' at $($process.UpdatedUtc) UTC$($process.Message ? ". $($process.Message)" : '')"
        }
        $session = New-D365AdminSession -Config $Config -Service PowerPlatform
        $found = @(Get-NamedEnvironment -Session $session -Name $row.Name)
        if ($found.Count -ne 1) {
            $row.State = $process -and $process.Worker -eq 'ended' -and $process.Stage -eq 'failed' ? 'failed' : 'not-visible'
            $row.Note = "There are $($found.Count) environments with this name. After a failed creation, Microsoft removes the environment, and the name can be blocked for about an hour."
            return [pscustomobject]$row
        }
        $fact = $found[0]
        $row.Environment = $fact.FullName; $row.EnvironmentId = $fact.Id; $row.Dataverse = $fact.Dataverse; $row.Fno = $fact.Fno
        $progress = Get-FnoProgress -Session $session -Fact $fact
        $row.RunningNow = $progress.Running ? $progress.Running : 'none'; $row.LastOperation = $progress.Last; $row.FnoInstallation = $progress.Fno
        $row.NotRead = $progress.NotRead -join "`n"
        if ($progress.NotRead.Count -gt 0) { $row.Status = 'incomplete' }
        $isWorking = $progress.Running -or ($process -and $process.Worker -eq 'running') -or $progress.Fno -match '\A(?!Installed|none|not read)'
        $row.State = $progress.IsDone ? 'ready' : ($progress.IsFailed -or $progress.LastFailed ? 'failed' : ($progress.NotRead.Count -gt 0 -and -not $isWorking ? 'not-known' : ($isWorking ? 'working' :
                    ($process -and $progress.Fno -eq 'none' ? 'stopped' : 'working'))))
        $row.Note = switch ($row.State) {
            'ready' { 'F&O is installed. Add the environment to d365-project.json with project-setup, and check who has access.' }
            'stopped' { "The process of d365bap.tools is gone, and F&O isn't being installed. Make a new draft file: {""operation"":""environmentContinue"",""run"":""$($record.Operation -eq 'environmentContinue' ? $record.Content['run'] : $Run)""}. It has its own preview and needs its own yes." }
            'failed' { 'Read the error, and tell the user. Don''t start it again by yourself.' }
            'working' { 'Still being created. Read it again in 15 to 30 minutes.' }
            default { 'A part was not read, so nobody knows if it is ready.' }
        }
    } catch {
        $row.Status = Get-D365ErrorStatus -ErrorRecord $_
        $row.Note = ConvertTo-OneLine -Text $_.Exception.Message
    } finally {
        if ($session) { Remove-D365AdminSession -Session $session }
    }
    return [pscustomobject]$row
}

Export-ModuleMember -Function 'Complete-EnvironmentCreate', 'Get-EnvironmentDraftFolder', 'Get-EnvironmentProgress', 'New-EnvironmentDraft', 'Read-EnvironmentInput'
