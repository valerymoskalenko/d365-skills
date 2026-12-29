#Requires -Version 7.4
<#
    EnvironmentInfo - one Power Platform environment for the environments skill: its settings, F&O version, Dynamics 365
    apps, F&O packages and operations. Read-only.

    The environment, its apps, F&O versions and operations come from the documented Power Platform API, through
    Invoke-D365AdminRead with the account in access.environmentAdmin. App installations (packagehistories) and solution
    imports (importjobs) are documented Dataverse tables, read with the account in access.data.
    Microsoft documents the app "Finance and Operation Package Manager", but not its tables msprov_fnopackages,
    msprov_fnomodules and msprov_operationhistories, and not the function that returns the F&O build. If one is missing or
    different, that part is "not read".

    Every part is read on its own. A part that can't be read is in NotRead with the reason, never an empty value.
    Import D365Skills, DataRead and DataverseFlow first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The app whose version is the F&O version that people know, such as 10.0.49.4.
# https://learn.microsoft.com/power-platform/admin/unified-experience/tutorial-update-finance-operations-provisioning-app
$script:ProvisioningApp = 'msdyn_FinanceAndOperationsProvisioningAppAnchor'
# The application build of each release, from Microsoft's list. A build that isn't here gets no release: nothing is guessed.
$script:ReleasePage = 'https://learn.microsoft.com/dynamics365/finance/get-started/whats-new-home-page#releases-of-dynamics-365-finance'
$script:FnoReleases = @{
    2919 = '10.0.50'; 2790 = '10.0.49'; 2645 = '10.0.48'; 2527 = '10.0.47'; 2428 = '10.0.46'; 2345 = '10.0.45'; 2263 = '10.0.44'
    2177 = '10.0.43'; 2095 = '10.0.42'; 2015 = '10.0.41'; 1935 = '10.0.40'; 1860 = '10.0.39'
}
$script:FnoKinds = @{
    UnifiedDeveloper = 'unified developer environment (UDE)'; UnifiedSandbox = 'unified sandbox (USE)'
    UnifiedProduction = 'unified production'; LCSSandbox = 'sandbox in Lifecycle Services'
    LCSProduction = 'production in Lifecycle Services'; Trial = 'trial'
}
$script:BusyAppStates = @('Installing', 'InstallRequested', 'InstallScheduled', 'InstallRetrying', 'Uninstalling', 'UninstallRequested')
$script:FailedAppStates = @('InstallFailed', 'UninstallFailed')
# packagehistory.statuscode. The labels come in the language of the account, so only the numbers are safe.
$script:PackageStates = @{ 526430000 = 'Requested'; 526430001 = 'Scheduled'; 526430002 = 'In Process'; 526430003 = 'Completed'; 526430004 = 'Failed'; 526430005 = 'Uninstalled' }

#region Small helpers

function Get-ShortText {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Node, [Parameter(Mandatory)][string[]]$Path, [int]$MaxLength = 100)
    return Get-SafeText -Text ([string](Get-Node -Node $Node -Path $Path)) -MaxLength $MaxLength
}

function Get-ErrorText {
    # An error text of a service: without what looks like a secret, on one line, cut.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Node, [Parameter(Mandatory)][string[]]$Path, [int]$MaxLength = 600)
    return Get-MaskedText -Value (Get-Node -Node $Node -Path $Path) -MaxLength $MaxLength
}

function Get-FnoRelease {
    # 10.0.49 for the application build 10.0.2790.105, or '' if Microsoft's list doesn't have the build.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Build)
    if ($Build -match '\A10\.0\.(\d{1,5})\.\d+\z' -and $script:FnoReleases.ContainsKey([int]$Matches[1])) { return $script:FnoReleases[[int]$Matches[1]] }
    return ''
}

function Format-UtcMinute {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $date = ConvertTo-UtcDate -Value $Value
    return $date ? $date.ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) : ''
}

function Format-Period {
    # 3 h 5 min. Empty if one of the times is missing.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Start, [AllowNull()][object]$End)
    $from = ConvertTo-UtcDate -Value $Start
    $to = ConvertTo-UtcDate -Value $End
    if (-not $from -or -not $to -or $to -lt $from) { return '' }
    $time = $to - $from
    if ($time.TotalHours -ge 1) { return "$([Math]::Floor($time.TotalHours)) h $($time.Minutes) min" }
    return "$([Math]::Floor($time.TotalMinutes)) min"
}

function Compare-VersionText {
    <#
    .SYNOPSIS
        1 if the first version is newer, -1 if it is older, 0 if they are the same, and $null if one can't be compared.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowNull()][AllowEmptyString()][string]$First, [AllowNull()][AllowEmptyString()][string]$Second)
    $one = $null
    $two = $null
    if (-not [version]::TryParse($First, [ref]$one) -or -not [version]::TryParse($Second, [ref]$two)) { return $null }
    return [Math]::Sign($one.CompareTo($two))
}

function Read-Part {
    # Runs one read. If it fails, the reason goes to NotRead, and the caller gets $null. An incomplete list is noted too.
    # First gets the status of the first failure, for a result where nothing could be read.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Read,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$NotRead,
        [hashtable]$First = @{}
    )
    try {
        $answer = & $Read
    } catch {
        if ($NotRead.Count -eq 0) { $First.Status = Get-D365ErrorStatus -ErrorRecord $_ }
        $NotRead.Add("${Name}: $(ConvertTo-OneLine -Text (Hide-SecretText -Text $_.Exception.Message))")
        return $null
    }
    if ((Get-PropertyValue $answer 'Complete' $true) -eq $false) { $NotRead.Add("$Name (a part): $($answer.Note)") }
    return $answer
}

#endregion

#region One environment

function Get-ConfiguredEnvironment {
    # The entry of d365-project.json. It must be named: there is no default.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $found = @($Config.Environments | Where-Object { $_.Name -eq $Environment })
    if ($found.Count -ne 1) {
        $names = @($Config.Environments | ForEach-Object { "$($_.Name) ($($_.Type))" }) -join ', '
        throw (New-D365Error -Status 'config-error' -Message (
                "Environment '$(Get-SafeText -Text $Environment -MaxLength 60)' is $($found.Count) times in $($Config.Path). " +
                "Available: $($names ? $names : 'none'). Nothing was sent."))
    }
    if (-not $found[0].EnvironmentId -and -not $found[0].DataverseUrl -and -not $found[0].FoUrl) {
        throw (New-D365Error -Status 'not-configured' -Message (
                "Environment '$($found[0].Name)' has no environmentId, dataverseUrl or foUrl in $($Config.Path), so it can't be " +
                'found in the Power Platform. Nothing was sent.'))
    }
    return $found[0]
}

function ConvertTo-EnvironmentFact {
    <#
    .SYNOPSIS
        The settings of one environment, from an answer of the Power Platform API.
    .DESCRIPTION
        https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environments/get-environment-by-id-for-user
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Answer, [string]$ConfigName = '')
    $isOn = { param($Text) switch ($Text) { 'Enabled' { 'on' } 'Disabled' { 'off' } '' { 'unknown' } default { $Text } } }
    $level = Get-ShortText $Answer 'protectionLevel'
    $group = Get-ShortText $Answer 'securityGroupId'
    $name = Get-ShortText $Answer 'displayName'
    $dataverseHost = Get-UrlHost -Url ([string](Get-Node $Answer 'url'))
    $id = Get-ShortText $Answer 'id'
    return [pscustomobject][ordered]@{
        # People have several "PROD" environments, so the name always comes with the address.
        FullName = "$name ($($dataverseHost ? $dataverseHost : $id))"
        Name = $name; ConfigName = $ConfigName; Id = $id
        Type = Get-ShortText $Answer 'type'; State = Get-ShortText $Answer 'state'
        # Standard is a managed environment, Basic isn't: https://learn.microsoft.com/power-platform/admin/managed-environment-enable
        Managed = switch ($level) { 'Standard' { 'yes' } 'Basic' { 'no' } '' { 'unknown' } default { "unknown ($level)" } }
        Geo = Get-ShortText $Answer 'geo'; AzureRegion = Get-ShortText $Answer 'azureRegion'
        AdminMode = & $isOn (Get-ShortText $Answer 'adminMode')
        BackgroundOperations = & $isOn (Get-ShortText $Answer 'backgroundOperationsState')
        SecurityGroupId = $group -in '', '00000000-0000-0000-0000-000000000000' ? 'none' : $group
        CreatedUtc = Format-UtcMinute -Value (Get-Node $Answer 'createdDateTime')
        Dataverse = $dataverseHost; DataverseVersion = Get-ShortText $Answer 'version'
        Domain = Get-ShortText $Answer 'domainName'
        Fno = Get-UrlHost -Url ([string](Get-Node $Answer 'finOpsMetadata', 'url'))
        HasFnoLink = [bool](Get-Node $Answer 'finOpsMetadata', 'id') -or [bool](Get-Node $Answer 'finOpsMetadata', 'url')
        NetworkPolicyId = Get-ShortText $Answer 'enterprisePolicies', 'networkInjection', 'id'
    }
}

function Open-D365Environment {
    <#
    .SYNOPSIS
        Finds one environment of the configuration in the Power Platform, and opens an administrator session for it.
    .DESCRIPTION
        Uses environmentId, or else looks for the addresses in the list of environments. If environmentId and an address
        belong to different environments, it stops: the parts would come from two environments. The caller must call
        Remove-D365AdminSession with the Session of the result.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $entry = Get-ConfiguredEnvironment -Config $Config -Environment $Environment
    $dataverseHost = Get-UrlHost -Url $entry.DataverseUrl
    $fnoHost = Get-UrlHost -Url $entry.FoUrl
    $session = New-D365AdminSession -Config $Config -Service PowerPlatform -TenantId $entry.TenantId
    try {
        if ($entry.EnvironmentId) {
            $answer = (Invoke-D365AdminRead -Session $session -Read Environment -EnvironmentId $entry.EnvironmentId).Answer
        } else {
            $list = Invoke-D365AdminRead -Session $session -Read Environments
            $answer = @($list.Items | Where-Object {
                    ($dataverseHost -and (Get-UrlHost -Url ([string](Get-Node $_ 'url'))) -eq $dataverseHost) -or
                    ($fnoHost -and (Get-UrlHost -Url ([string](Get-Node $_ 'finOpsMetadata', 'url'))) -eq $fnoHost) }) | Select-Object -First 1
            if (-not $answer) {
                throw (New-D365Error -Status 'not-found' -Message (
                        "None of the $(@($list.Items).Count) environments that $($session.ReadAs) can see has the address " +
                        "$($dataverseHost ? $dataverseHost : $fnoHost). This doesn't mean that it doesn't exist: an account that isn't an " +
                        "administrator sees only some environments. $($list.Note)").TrimEnd())
            }
        }
        $fact = ConvertTo-EnvironmentFact -Answer $answer -ConfigName $entry.Name
        foreach ($pair in @(, @($dataverseHost, $fact.Dataverse, 'dataverseUrl')) + @(, @($fnoHost, $fact.Fno, 'foUrl'))) {
            if ($pair[0] -and $pair[1] -and $pair[0] -ne $pair[1]) {
                throw (New-D365Error -Status 'config-error' -Message (
                        "In $($Config.Path), $($pair[2]) of '$($entry.Name)' is $($pair[0]), but the environment with its ID has $($pair[1]). " +
                        'Correct the entry first: the parts would come from two environments. Nothing is shown.'))
            }
        }
    } catch {
        Remove-D365AdminSession -Session $session
        throw
    }
    return [pscustomobject]@{ Session = $session; Entry = $entry; Fact = $fact }
}

function Get-EnvironmentApp {
    <#
    .SYNOPSIS
        The Dynamics 365 apps installed in one environment, with the newer version that is available.
    .DESCRIPTION
        https://learn.microsoft.com/rest/api/power-platform/appmanagement/applications/get-environment-application-package
        Two lists: with appInstallState=Installed, version is the installed one. Without it, version is the newest one that
        can be installed, and state shows an installation that runs or failed. The newest one can be lower than the
        installed one, so only a higher version is an update.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Opened)
    $installed = Invoke-D365AdminRead -Session $Opened.Session -Read InstalledApps -EnvironmentId $Opened.Fact.Id
    $catalog = $null
    $notes = [System.Collections.Generic.List[string]]::new()
    if ($installed.Note) { $notes.Add($installed.Note) }
    try {
        $catalog = Invoke-D365AdminRead -Session $Opened.Session -Read Apps -EnvironmentId $Opened.Fact.Id
        if ($catalog.Note) { $notes.Add($catalog.Note) }
    } catch { $notes.Add("The newer versions and running installations were not read: $($_.Exception.Message)") }

    $available = @{}
    foreach ($item in $catalog ? $catalog.Items : @()) {
        $package = Get-ShortText $item 'uniqueName'
        if (-not $available.ContainsKey($package)) { $available[$package] = [System.Collections.Generic.List[object]]::new() }
        $available[$package].Add($item)
    }
    $seen = @{}
    foreach ($item in $installed.Items) {
        $package = Get-ShortText $item 'uniqueName'
        $hasHigher = $seen.ContainsKey($package) -and (Compare-VersionText -First (Get-ShortText $item 'version') -Second (Get-ShortText $seen[$package] 'version')) -ne 1
        if (-not $hasHigher) { $seen[$package] = $item }
    }
    $busy = $script:BusyAppStates + $script:FailedAppStates
    $packages = @($seen.get_Keys()) + @($available.get_Keys() | Where-Object {
            -not $seen.ContainsKey($_) -and @($available[$_] | Where-Object { (Get-ShortText $_ 'state') -in $busy }).Count -gt 0 })
    $rows = foreach ($package in $packages) {
        $item = $seen[$package]
        $offers = @($available[$package] | Where-Object { $_ })
        $version = $item ? (Get-ShortText $item 'version') : ''
        $newer = ''
        foreach ($offer in $offers) {
            $offered = Get-ShortText $offer 'version'
            if ($version -and (Compare-VersionText -First $offered -Second $version) -eq 1 -and
                (-not $newer -or (Compare-VersionText -First $offered -Second $newer) -eq 1)) { $newer = $offered }
        }
        $working = @($offers | Where-Object { (Get-ShortText $_ 'state') -in $busy }) | Select-Object -First 1
        $state = $working ? (Get-ShortText $working 'state') : 'Installed'
        $shown = $item ? $item : $offers[0]
        $name = Get-ShortText $shown 'localizedName'
        $problem = ''
        if ($state -in $script:FailedAppStates) {
            $problem = Get-ErrorText $working 'lastError', 'message'
            if (-not $problem) { $problem = 'The service gives no error text.' }
        }
        [pscustomobject][ordered]@{
            App = $name ? $name : (Get-ShortText $shown 'applicationName'); Package = $package
            Version = $version ? $version : 'not installed yet'
            NewerVersion = $catalog ? ($offers.Count -eq 0 ? 'unknown' : $newer) : 'not read'
            State = $catalog ? $state : 'Installed, running changes not read'
            Publisher = Get-ShortText $shown 'publisherName'; Error = $problem
        }
    }
    return [pscustomobject]@{
        Rows = @($rows | Sort-Object -Property App, Package)
        Complete = $null -ne $catalog -and $installed.Complete -and $catalog.Complete; Note = $notes -join ' '
        # Without a complete list of installed apps, "isn't installed" can't be said.
        HasAllInstalled = $installed.Complete
        FnoVersion = $seen.ContainsKey($script:ProvisioningApp) ? (Get-ShortText $seen[$script:ProvisioningApp] 'version') : ''
    }
}

function Open-EnvironmentData {
    # A Dataverse session for the environment, or an error that says what is missing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Entry)
    if (-not $Entry.DataverseUrl) {
        throw (New-D365Error -Status 'not-configured' -Message "'$($Entry.Name)' has no dataverseUrl in $($Config.Path).")
    }
    return New-D365DataSession -Config $Config -Environment $Entry.Name -System Dataverse
}

function Get-FnoState {
    <#
    .SYNOPSIS
        The F&O version of one environment in the form that people know (10.0.49.4), its builds and its newer versions.
    .DESCRIPTION
        Version is the version of the Finance and Operations Provisioning app. The number that developers see, such as
        10.0.2790.105, is the application build, and it is never shown as the version. If the app isn't in the list, as in a
        developer environment, the release (10.0.49) comes from the build and Microsoft's list of releases, and
        VersionSource says so. A build that the list doesn't have gives no version.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Opened, [AllowNull()][pscustomobject]$Apps, [AllowNull()][pscustomobject]$Data,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$NotRead
    )
    $result = [ordered]@{ Kind = 'not read'; Version = 'not read'; VersionSource = ''; AppBuild = 'not read'; PlatformBuild = 'not read'; NewerVersions = 'not read' }
    $version = $Apps ? $Apps.FnoVersion : ''
    if (-not $Opened.Fact.HasFnoLink -and -not $version) {
        # The address of F&O can be missing in the environment after an installation, so the list of apps decides.
        if ($Apps -and $Apps.HasAllInstalled) { foreach ($key in @($result.get_Keys() | Where-Object { $_ -ne 'VersionSource' })) { $result[$key] = 'no F&O' } }
        else { $NotRead.Add('F&O: the environment shows no F&O address, and the list of installed apps was not read completely.') }
        return [pscustomobject]$result
    }
    $id = $Opened.Fact.Id
    $kind = Read-Part -Name 'F&O type' -NotRead $NotRead -Read { Invoke-D365AdminRead -Session $Opened.Session -Read FnoProperties -EnvironmentId $id }
    if ($kind) {
        $value = Get-ShortText $kind.Answer 'deploymentType'
        $result.Kind = $script:FnoKinds.ContainsKey($value) ? $script:FnoKinds[$value] : "unknown ($value)"
        if ($value -like 'LCS*') {
            $where = 'see Lifecycle Services'
            $result.Version = $where; $result.AppBuild = $where; $result.PlatformBuild = $where; $result.NewerVersions = $where
            return [pscustomobject]$result
        }
    }
    if ($version) { $result.Version = $version }
    $newer = Read-Part -Name 'Newer F&O versions' -NotRead $NotRead -Read { Invoke-D365AdminRead -Session $Opened.Session -Read FnoNewerVersions -EnvironmentId $id }
    if ($newer) {
        $list = @($newer.Items | ForEach-Object {
                $stage = Get-ShortText $_ 'releaseStage'
                [pscustomobject]@{ Version = Get-ShortText $_ 'version'; Text = (Get-ShortText $_ 'version') + ($stage ? " ($stage)" : '') }
            } | Sort-Object -Property { $parsed = $null; [version]::TryParse($_.Version, [ref]$parsed) ? $parsed : [version]'0.0' } -Descending)
        $result.NewerVersions = $list.Count -eq 0 ? 'none' : (@($list | Select-Object -First 5 | ForEach-Object Text) -join ', ') + ($list.Count -gt 5 ? " and $($list.Count - 5) older" : '')
    }
    if ($Data) {
        $build = Read-Part -Name 'F&O build (not documented by Microsoft)' -NotRead $NotRead -Read {
            $answer = Invoke-D365FnoBuildRead -Session $Data
            if (-not (Get-Node $answer 'applicationversion')) { throw 'the answer has another form than expected.' }
            $answer
        }
        if ($build) {
            $result.AppBuild = Get-ShortText $build 'applicationversion'
            $platform = Get-ShortText $build 'platformversion'
            $result.PlatformBuild = $platform ? $platform : 'not in the answer'
        }
    }
    if (-not $version) {
        $where = "In F&O, Settings > About shows the installed product version. Microsoft lists the application build of each release: $($script:ReleasePage)"
        $release = Get-FnoRelease -Build $result.AppBuild
        if ($release) {
            $result.Version = "$release (from the application build)"
            $result.VersionSource = "Microsoft's list of releases has $release for the application build $($result.AppBuild). The number of the quality update, as in $release.4, was not read. $where"
        } elseif ($Apps -and $Apps.HasAllInstalled) {
            $NotRead.Add("F&O version: the F&O Provisioning app is not in the list of installed apps, so the release (10.0.x) was not read. Application build: $($result.AppBuild). Platform build: $($result.PlatformBuild). $where")
        }
    }
    return [pscustomobject]$result
}

function Get-D365EnvironmentDetail {
    <#
    .SYNOPSIS
        One environment: settings, F&O version, installed Dynamics 365 apps and operations that run now.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; Fact = $null; Fno = $null; Apps = $null; Running = 'not read'; LastOperation = 'not read'; NotRead = $notRead }
    $opened = $null
    $data = $null
    try {
        $opened = Open-D365Environment -Config $Config -Environment $Environment
        $result.ReadAs = "$($opened.Session.ReadAs) for the Power Platform"
        $result.Fact = $opened.Fact
        $result.Apps = Read-Part -Name 'Apps' -NotRead $notRead -Read { Get-EnvironmentApp -Opened $opened }
        $data = Read-Part -Name 'Dataverse' -NotRead $notRead -Read { Open-EnvironmentData -Config $Config -Entry $opened.Entry }
        if ($data) { $result.ReadAs += ", $($data.AccountAlias) ($($data.Account)) for Dataverse" }
        $result.Fno = Get-FnoState -Opened $opened -Apps $result.Apps -Data $data -NotRead $notRead
        $operations = Read-Part -Name 'Operations' -NotRead $notRead -Read { Read-LifecycleOperation -Opened $opened }
        if ($operations) {
            $running = @($operations.Rows | Where-Object IsRunning)
            # An app installation isn't in this list. It shows in the state of the app.
            $installing = @($result.Apps ? $result.Apps.Rows : @()) | Where-Object State -In $script:BusyAppStates
            $texts = @($running | ForEach-Object { "$($_.Operation) for $($_.Duration)" }) + @($installing | ForEach-Object { "$($_.App): $($_.State)" })
            $result.Running = $texts.Count -gt 0 ? $texts -join '; ' : ($result.Apps -and $result.Apps.Complete ? 'none' : 'no copy, restore or other operation. App installations were not read')
            $last = @($operations.Rows | Where-Object { -not $_.IsRunning }) | Select-Object -First 1
            $result.LastOperation = $last ? "$($last.Operation): $($last.Status), $($last.StartedUtc) UTC, $($last.By)" : 'none in the list'
        }
        if ($notRead.Count -gt 0) { $result.Status = 'incomplete' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    } finally {
        if ($opened) { Remove-D365AdminSession -Session $opened.Session }
        if ($data) { Remove-D365DataSession -Session $data }
    }
    return [pscustomobject]$result
}

function Read-FnoPackage {
    <#
    .SYNOPSIS
        The F&O packages that were deployed to a unified environment, and its F&O modules, from an open Dataverse session.
    .DESCRIPTION
        The tables of the app "Finance and Operation Package Manager". Microsoft documents the app, but not the tables:
        https://learn.microsoft.com/power-platform/developer/unified-experience/finance-operations-faq#checking-logs-and-history
        If a table isn't there, that part is not read. That doesn't show that the environment has no packages.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Data', Justification = 'Used in a script block')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Data,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$NotRead, [hashtable]$First = @{}
    )
    $isWhole = @{ Package = $false; Module = $false }
    $tables = @(
        @{ Kind = 'Package'; Name = 'F&O packages'; Table = 'msprov_fnopackages'; Extra = @('msprov_packagetype', 'msprov_buildtype', 'msprov_dbsyncoptions') }
        @{ Kind = 'Module'; Name = 'F&O modules'; Table = 'msprov_fnomodules'; Extra = @() }
    )
    $rows = @(foreach ($table in $tables) {
            $read = Read-Part -Name "$($table.Name) (the table $($table.Table) is not documented by Microsoft)" -NotRead $NotRead -First $First -Read {
                $select = @('msprov_name', 'statuscode', 'createdon', 'modifiedon', '_createdby_value') + $table.Extra
                $answer = Read-D365Table -Session $Data -Entity $table.Table -Select $select -OrderBy 'createdon desc' -Top 1000
                [pscustomobject]@{ Rows = $answer.Rows; Complete = -not $answer.HasMore; Note = 'Only the newest 1000 rows were read.' }
            }
            if (-not $read) { continue }
            $isWhole[$table.Kind] = $read.Complete
            foreach ($row in $read.Rows) {
                $labels = @($table.Extra | ForEach-Object { Get-ShortText $row "$_@label" } | Where-Object { $_ })
                [pscustomobject][ordered]@{
                    Kind = $table.Kind; Name = Get-ShortText $row 'msprov_name'; Status = Get-ShortText $row 'statuscode@label'
                    CreatedUtc = Format-UtcMinute -Value $row['createdon']; ChangedUtc = Format-UtcMinute -Value $row['modifiedon']
                    By = Get-ShortText $row '_createdby_value@label'; Details = $labels -join ', '
                }
            }
        })
    return [pscustomobject]@{ Rows = $rows; HasPackages = $isWhole.Package; HasModules = $isWhole.Module }
}

function Get-D365FnoPackage {
    <#
    .SYNOPSIS
        The F&O packages and modules of one environment of the configuration.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $first = @{ Status = 'failed' }
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; Host = ''; Rows = @(); HasPackages = $false; HasModules = $false; NotRead = $notRead }
    $data = $null
    try {
        $entry = Get-ConfiguredEnvironment -Config $Config -Environment $Environment
        $data = Open-EnvironmentData -Config $Config -Entry $entry
        $result.ReadAs = "$($data.AccountAlias) ($($data.Account))"
        $result.Host = $data.Host
        $read = Read-FnoPackage -Data $data -NotRead $notRead -First $first
        $result.Rows = $read.Rows
        $result.HasPackages = $read.HasPackages
        $result.HasModules = $read.HasModules
        if ($notRead.Count -ge 2 -and $read.Rows.Count -eq 0) {
            throw (New-D365Error -Status $first.Status -Message 'Neither the F&O packages nor the modules could be read. Only a unified environment has these tables.')
        }
        if ($notRead.Count -gt 0) { $result.Status = 'incomplete' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    } finally {
        if ($data) { Remove-D365DataSession -Session $data }
    }
    return [pscustomobject]$result
}

#endregion

#region Operations

function Get-OperationHint {
    # What Microsoft says about the time, so that a slow operation isn't called a problem. Without such a text: no claim.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Name, [AllowNull()][object]$Start)
    $from = ConvertTo-UtcDate -Value $Start
    if (-not $from) { return 'It has not started yet, or the service gives no start time.' }
    $hours = ([DateTimeOffset]::UtcNow - $from).TotalHours
    if ($Name -match '(?i)copy|restore') {
        # https://learn.microsoft.com/power-platform/admin/copy-environment
        if ($hours -le 8) { return 'Normal: Microsoft gives up to 8 hours for a copy or a restore, and up to 24 hours with a lot of data.' }
        if ($hours -le 24) { return 'Longer than 8 hours. Microsoft gives up to 24 hours when a lot of data is copied or restored.' }
        return 'Longer than the 24 hours that Microsoft gives. Open a Microsoft support request with the operation ID.'
    }
    return 'Microsoft gives no time for this. A stage can show no change for hours and still work: look at LastImport and read it again later.'
}

function Get-OperationErrorText {
    # errorDetail of an operation or a stage: a code, and messages for single fields.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Detail)
    $parts = [System.Collections.Generic.List[string]]::new()
    $code = [string](Get-Node $Detail 'code')
    if ($code) { $parts.Add($code) }
    $fields = Get-PropertyValue $Detail 'fieldErrors'
    if ($fields -is [System.Collections.IDictionary]) {
        foreach ($key in $fields.get_Keys()) { $parts.Add("${key}: $(@(Get-PropertyValue $fields[$key] 'errorMessages' @()) -join ' ')") }
    }
    return Get-MaskedText -Value ($parts -join '; ') -MaxLength 600
}

function ConvertTo-LifecycleRow {
    # https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/operation/get-operations-for-environment
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Item)
    $status = Get-ShortText $Item 'status'
    $isRunning = $status -in 'Queued', 'InProgress'
    $name = Get-ShortText $Item 'name'
    $stages = @(Get-PropertyValue $Item 'stageStatuses' @())
    $times = @(foreach ($stage in $stages) { foreach ($key in 'startTime', 'endTime') { ConvertTo-UtcDate -Value (Get-PropertyValue $stage $key) } }) | Where-Object { $_ } | Sort-Object
    $errors = @(@(Get-OperationErrorText -Detail (Get-PropertyValue $Item 'errorDetail')) + @($stages | ForEach-Object { Get-OperationErrorText -Detail (Get-PropertyValue $_ 'errorDetail') }) |
            Where-Object { $_ } | Select-Object -Unique)
    return [pscustomobject][ordered]@{
        Source = 'Power Platform'; Operation = $name ? $name : 'operation without a name'; Status = $status ? $status : 'unknown'; IsRunning = $isRunning
        StartedUtc = Format-UtcMinute -Value (Get-PropertyValue $Item 'startTime'); EndedUtc = Format-UtcMinute -Value (Get-PropertyValue $Item 'endTime')
        Duration = Format-Period -Start (Get-PropertyValue $Item 'startTime') -End ($isRunning ? [DateTimeOffset]::UtcNow : (Get-PropertyValue $Item 'endTime'))
        LastActivityUtc = Format-UtcMinute -Value (@($times) | Select-Object -Last 1)
        By = Get-ShortText $Item 'requestedBy', 'displayName'
        Stage = @($stages | ForEach-Object { "$(Get-ShortText $_ 'name')=$(Get-ShortText $_ 'status')" }) -join ', '
        Error = $errors -join ' / '
        Hint = $isRunning ? (Get-OperationHint -Name $name -Start (Get-PropertyValue $Item 'startTime')) : ''
        OperationId = Get-ShortText $Item 'operationId'
    }
}

function Read-LifecycleOperation {
    # The operations of the Power Platform admin center, newest first. The page doesn't say in which order they come.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Opened)
    $read = Invoke-D365AdminRead -Session $Opened.Session -Read Operations -EnvironmentId $Opened.Fact.Id -MaxPages 10
    return [pscustomobject]@{
        Rows = @($read.Items | ForEach-Object { ConvertTo-LifecycleRow -Item $_ } | Sort-Object -Property StartedUtc -Descending)
        Complete = $read.Complete; Note = $read.Note
    }
}

function Get-PackageState {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][System.Collections.IDictionary]$Row)
    $number = 0
    if ([int]::TryParse([string](Get-Node $Row 'statuscode'), [ref]$number) -and $script:PackageStates.ContainsKey($number)) { return $script:PackageStates[$number] }
    return "unknown ($(Get-ShortText $Row 'statuscode@label'))"
}

function ConvertTo-AppOperationRow {
    # An app installation, from the documented table packagehistories and, while it runs, its status in the service.
    # https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/packagehistory
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][System.Collections.IDictionary]$Row, [AllowNull()][System.Collections.IDictionary]$Live, [string]$OperationId = '')
    $status = $Live ? (Get-ShortText $Live 'status') : (Get-PackageState -Row $Row)
    $isRunning = $status -in 'NotStarted', 'Running', 'Requested', 'Scheduled', 'In Process'
    $start = $Row ? $Row['createdon'] : (Get-PropertyValue $Live 'createdDateTime')
    $changed = $Row ? $Row['modifiedon'] : $null
    $liveChanged = Get-PropertyValue $Live 'lastActionDateTime'
    if ($liveChanged) { $changed = $liveChanged }
    $problem = Get-ErrorText $Live 'error', 'message'
    if (-not $problem -and $status -match '(?i)fail|cancel') {
        $problem = Get-ErrorText $Live 'statusMessage'
        if (-not $problem) { $problem = Get-ErrorText $Row 'statusmessage' }
        if (-not $problem) { $problem = 'The service gives no error text.' }
    }
    $name = Get-ShortText $Row 'applicationname'
    if (-not $name) { $name = Get-ShortText $Row 'uniquename' }
    return [pscustomobject][ordered]@{
        Source = 'App installation'; Operation = "$($name ? $name : 'App installation') $(Get-ShortText $Row 'version')".Trim(); Status = $status; IsRunning = $isRunning
        StartedUtc = Format-UtcMinute -Value $start; EndedUtc = $isRunning ? '' : (Format-UtcMinute -Value $changed)
        Duration = Format-Period -Start $start -End ($isRunning ? [DateTimeOffset]::UtcNow : $changed)
        LastActivityUtc = Format-UtcMinute -Value $changed; By = Get-ShortText $Row '_createdby_value@label'
        Stage = Get-ShortText $Row 'stagevalue@label'; Error = $problem
        Hint = $isRunning ? ((Get-OperationHint -Name 'app' -Start $start) + ($Live ? '' : ' The service did not confirm that it still runs: this is the last state in Dataverse.')) : ''
        OperationId = $OperationId ? $OperationId : (Get-ShortText $Row 'operationid')
    }
}

function Read-AppOperation {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Opened, [Parameter(Mandatory)][pscustomobject]$Data, [Parameter(Mandatory)][int]$Top)
    $read = Read-D365Table -Session $Data -Entity 'packagehistories' -OrderBy 'createdon desc' -Top $Top -Select @(
        'applicationname', 'uniquename', 'version', 'statuscode', 'statusmessage', 'stagevalue', 'operationid', 'createdon', 'modifiedon', '_createdby_value')
    $asked = 0
    $rows = foreach ($row in $read.Rows) {
        $live = $null
        $id = Get-ShortText $row 'operationid'
        # The table keeps the last state that was written. Only the service knows whether the installation still runs.
        if ($id -and (Get-PackageState -Row $row) -in 'Requested', 'Scheduled', 'In Process' -and $asked -lt 3) {
            $asked++
            try { $live = (Invoke-D365AdminRead -Session $Opened.Session -Read AppOperation -EnvironmentId $Opened.Fact.Id -OperationId $id).Answer }
            catch { Write-Verbose $_.Exception.Message }
        }
        ConvertTo-AppOperationRow -Row $row -Live $live
    }
    return [pscustomobject]@{ Rows = @($rows); Complete = $true; Note = '' }
}

function Read-FnoOperation {
    # The operation history of the F&O package manager. The table isn't documented. Its properties can hold more than a
    # version, so only the release and the build are taken from them.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Data, [Parameter(Mandatory)][int]$Top)
    $read = Read-D365Table -Session $Data -Entity 'msprov_operationhistories' -OrderBy 'createdon desc' -Top $Top -Select @(
        'msprov_name', 'msprov_startedon', 'msprov_correlationid', 'msprov_operationproperties', 'statuscode', 'createdon', 'modifiedon', '_createdby_value')
    $rows = foreach ($row in $read.Rows) {
        $release = ''
        try {
            $properties = ConvertFrom-JsonText -Json ([string]$row['msprov_operationproperties'])
            $release = Get-ShortText $properties 'applicationRelease'
            $build = Get-ShortText $properties 'applicationVersion'
            if ($build) { $release = "$release (build $build)".Trim() }
        } catch { $release = '' }   # plain text in some rows
        $status = Get-ShortText $row 'statuscode@label'
        # The numbers of this table aren't documented, and the labels can be in another language.
        $isRunning = $status -match '(?i)progress|process|running|queued|started|pending|requested|scheduled'
        $isKnown = $isRunning -or $status -match '(?i)complet|succe|fail|cancel|applied'
        $start = $row['msprov_startedon'] ? $row['msprov_startedon'] : $row['createdon']
        [pscustomobject][ordered]@{
            Source = 'F&O package manager'; Operation = "$(Get-ShortText $row 'msprov_name') $release".Trim(); Status = $status; IsRunning = $isRunning
            StartedUtc = Format-UtcMinute -Value $start; EndedUtc = $isRunning ? '' : (Format-UtcMinute -Value $row['modifiedon'])
            Duration = Format-Period -Start $start -End ($isRunning ? [DateTimeOffset]::UtcNow : $row['modifiedon'])
            LastActivityUtc = Format-UtcMinute -Value $row['modifiedon']; By = Get-ShortText $row '_createdby_value@label'; Stage = ''; Error = ''
            Hint = $isRunning ? (Get-OperationHint -Name 'F&O' -Start $start) : ($isKnown ? '' : "The plugin doesn't know this status, so it can't say whether this still runs.")
            OperationId = Get-ShortText $row 'msprov_correlationid'
        }
    }
    return [pscustomobject]@{ Rows = @($rows); Complete = $true; Note = '' }
}

function ConvertTo-FnoErrorRow {
    # https://learn.microsoft.com/rest/api/power-platform/dynamics/finance-and-operations-operation-errors/get-fin-ops-operation-errors
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Item)
    $code = Get-ShortText $Item 'errorCode'
    return [pscustomobject][ordered]@{
        Source = 'F&O error'; Operation = "$(Get-ShortText $Item 'operationType') $(Get-ShortText $Item 'failedActionName')".Trim(); Status = 'Failed'; IsRunning = $false
        StartedUtc = ''; EndedUtc = Format-UtcMinute -Value (Get-PropertyValue $Item 'failedAt'); Duration = ''
        LastActivityUtc = Format-UtcMinute -Value (Get-PropertyValue $Item 'failedAt'); By = ''; Stage = ''
        Error = "$(Get-ErrorText $Item 'errorMessage')$($code ? " ($code)" : '')"; Hint = ''; OperationId = Get-ShortText $Item 'correlationId'
    }
}

function Get-D365EnvironmentOperation {
    <#
    .SYNOPSIS
        What runs in one environment now, and what ran last: create, copy, restore, app installation, F&O package or update.
    .DESCRIPTION
        Three sources and the errors of F&O operations, each read on its own. Nothing depends on the session that started an
        operation: the same command shows it again later. With OperationId, reads only this one.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Top', Justification = 'Used in a script block')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [string]$OperationId, [ValidateRange(1, 100)][int]$Top = 15
    )
    $notRead = [System.Collections.Generic.List[string]]::new()
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; Fact = $null; Rows = @(); LastImport = 'not read'; NotRead = $notRead }
    $opened = $null
    $data = $null
    try {
        $opened = Open-D365Environment -Config $Config -Environment $Environment
        $result.ReadAs = $opened.Session.ReadAs
        $result.Fact = $opened.Fact
        $rows = [System.Collections.Generic.List[object]]::new()
        if ($OperationId) {
            try {
                $rows.Add((ConvertTo-LifecycleRow -Item (Invoke-D365AdminRead -Session $opened.Session -Read Operation -EnvironmentId $opened.Fact.Id -OperationId $OperationId).Answer))
            } catch {
                if ((Get-D365ErrorStatus -ErrorRecord $_) -ne 'not-found') { throw }
                $live = (Invoke-D365AdminRead -Session $opened.Session -Read AppOperation -EnvironmentId $opened.Fact.Id -OperationId $OperationId).Answer
                $rows.Add((ConvertTo-AppOperationRow -Row $null -Live $live -OperationId $OperationId))
            }
        } else {
            $read = Read-Part -Name 'Power Platform operations' -NotRead $notRead -Read { Read-LifecycleOperation -Opened $opened }
            if ($read) { $rows.AddRange([object[]]$read.Rows) }
        }
        $data = Read-Part -Name 'App installations, F&O package manager and solution imports' -NotRead $notRead -Read { Open-EnvironmentData -Config $Config -Entry $opened.Entry }
        if ($data) { $result.ReadAs += ", $($data.AccountAlias) ($($data.Account)) for Dataverse" }
        if (-not $OperationId) {
            if ($data) {
                $read = Read-Part -Name 'App installations' -NotRead $notRead -Read { Read-AppOperation -Opened $opened -Data $data -Top $Top }
                if ($read) { $rows.AddRange([object[]]$read.Rows) }
            }
            if ($opened.Fact.HasFnoLink) {
                $history = $null
                if ($data) {
                    $history = Read-Part -Name 'F&O package manager (the table is not documented by Microsoft)' -NotRead $notRead -Read { Read-FnoOperation -Data $data -Top $Top }
                    if ($history) { $rows.AddRange([object[]]$history.Rows) }
                }
                $errors = Read-Part -Name 'Errors of F&O operations' -NotRead $notRead -Read { Invoke-D365AdminRead -Session $opened.Session -Read FnoOperationErrors -EnvironmentId $opened.Fact.Id }
                foreach ($item in $errors ? $errors.Items : @()) {
                    $row = ConvertTo-FnoErrorRow -Item $item
                    # The same operation in the history: the text belongs there.
                    $same = @($history ? $history.Rows : @()) | Where-Object { $row.OperationId -and $_.OperationId -eq $row.OperationId } | Select-Object -First 1
                    if ($same) { $same.Error = $row.Error } else { $rows.Add($row) }
                }
            }
        }
        if ($data -and @($rows | Where-Object IsRunning).Count -gt 0) {
            # https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/importjob
            $import = Read-Part -Name 'Newest solution import' -NotRead $notRead -Read {
                Read-D365Table -Session $data -Entity 'importjobs' -Select 'solutionname', 'progress', 'startedon', 'completedon' -OrderBy 'createdon desc' -Top 1 }
            if ($import) {
                $job = @($import.Rows) | Select-Object -First 1
                $result.LastImport = $job ? "$(Get-ShortText $job 'solutionname') $([Math]::Round([double](Get-PropertyValue $job 'progress' 0)))%, started $(Format-UtcMinute -Value $job['startedon']) UTC" +
                ($job['completedon'] ? ", ended $(Format-UtcMinute -Value $job['completedon']) UTC" : ', not ended') : 'none'
            }
        } elseif ($data) { $result.LastImport = 'not needed: nothing runs' }
        if (-not $OperationId -and -not $opened.Fact.HasFnoLink) { $result.Note = 'The environment shows no F&O address, so F&O operations were not read.' }
        # Running first, then the newest.
        $result.Rows = @($rows | Sort-Object -Property @{ Expression = 'IsRunning'; Descending = $true }, @{ Expression = { $_.StartedUtc ? $_.StartedUtc : $_.EndedUtc }; Descending = $true })
        if ($notRead.Count -gt 0) { $result.Status = 'incomplete' }
        if ($rows.Count -eq 0 -and $notRead.Count -gt 0) { $result.Note = "$($result.Note) No operation was found in the parts that were read. The other parts are in NotRead.".Trim() }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
        $result.Rows = @()
    } finally {
        if ($opened) { Remove-D365AdminSession -Session $opened.Session }
        if ($data) { Remove-D365DataSession -Session $data }
    }
    return [pscustomobject]$result
}

#endregion

function ConvertTo-EnvironmentRow {
    <#
    .SYNOPSIS
        The rows that Get-D365EnvironmentDetail.ps1 shows: a summary, and then the apps, packages or operations.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Text', Justification = 'Used in a script block')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Result, [Parameter(Mandatory)][string]$Show, [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$Environment, [string]$Text, [Parameter(Mandatory)][int]$Top
    )
    # An incomplete result still has the parts that were read.
    $isRead = $Result.Status -in 'ok', 'incomplete'
    $fact = Get-PropertyValue $Result 'Fact'
    $summary = [ordered]@{
        Project = $Project; Environment = $fact ? $fact.FullName : ($Show -eq 'Packages' -and $Result.Host ? "$Environment ($($Result.Host))" : $Environment)
        ConfigName = $Environment; ReadAs = $Result.ReadAs; ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz')
        Status = $Result.Status; Note = $Result.Note; NotRead = $Result.NotRead -join "`n"
    }
    $isMatch = { param($Name) -not $Text.Trim() -or $Name.Contains($Text.Trim(), [StringComparison]::OrdinalIgnoreCase) }
    $rows = @()
    if ($isRead) {
        switch ($Show) {
            'Overview' {
                foreach ($property in $fact.PSObject.Properties) { if ($property.Name -notin 'FullName', 'Name', 'ConfigName', 'HasFnoLink', 'NetworkPolicyId') { $summary[$property.Name] = $property.Value } }
                foreach ($property in $Result.Fno.PSObject.Properties) { $summary["Fno$($property.Name)"] = $property.Value }
                $summary.RunningNow = $Result.Running
                $summary.LastOperation = $Result.LastOperation
                $apps = $Result.Apps ? $Result.Apps.Rows : @()
                $rows = @($apps | Where-Object { $_.NewerVersion -match '\d' -or $_.State -ne 'Installed' })
                $summary.InstalledApps = $Result.Apps ? @($apps | Where-Object Version -NE 'not installed yet').Count : 'not read'
                $summary.AppsWithNewerVersion = $Result.Apps ? @($apps | Where-Object NewerVersion -Match '\d').Count : 'not read'
            }
            'Apps' {
                $rows = @($Result.Apps ? $Result.Apps.Rows : @() | Where-Object { & $isMatch "$($_.App) $($_.Package)" })
                $summary.Apps = $Result.Apps ? $rows.Count : 'not read'
            }
            'Packages' {
                $rows = @($Result.Rows | Where-Object { & $isMatch $_.Name })
                $summary.Packages = $Result.HasPackages ? @($rows | Where-Object Kind -EQ 'Package').Count : 'not read completely'
                $summary.Modules = $Result.HasModules ? @($rows | Where-Object Kind -EQ 'Module').Count : 'not read completely'
            }
            'Operations' {
                $rows = @($Result.Rows)
                $running = @($rows | Where-Object IsRunning).Count
                $summary.RunningNow = $Result.Status -eq 'ok' ? $running : "$running in the parts that were read"
                $summary.LastImport = $Result.LastImport
            }
        }
    }
    $summary.Shown = $isRead ? "$([Math]::Min($rows.Count, $Top)) of $($rows.Count) rows" : 'not read'
    [pscustomobject]$summary
    $rows | Select-Object -First $Top
}

Export-ModuleMember -Function @(
    'Compare-VersionText', 'ConvertTo-EnvironmentFact', 'ConvertTo-EnvironmentRow', 'Get-D365EnvironmentDetail', 'Get-D365EnvironmentOperation', 'Get-D365FnoPackage'
    'Get-EnvironmentApp', 'Get-ErrorText', 'Get-FnoState', 'Get-ShortText', 'Open-D365Environment', 'Open-EnvironmentData', 'Read-FnoPackage', 'Read-LifecycleOperation', 'Read-Part'
)
