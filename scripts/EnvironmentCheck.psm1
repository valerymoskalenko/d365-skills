#Requires -Version 7.4
<#
    EnvironmentCheck - compares two environments of the project, and checks what Microsoft requires before a copy or a new
    environment, for the environments skill. Read-only: nothing is created, copied or validated in the service.

    The API that copies has the option ValidateOnly. It isn't used, not even for a check: it belongs to the request that
    overwrites the target. Every rule here has its page on Microsoft Learn, and each row says what was found. What can't be
    read is "not read", never "ok".

    Import D365Skills, DataRead, DataverseFlow, PowerPlatform, EnvironmentInfo and TenantLicense first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Learn = 'https://learn.microsoft.com/power-platform/admin/'
$script:CopyPage = "$($script:Learn)copy-environment"
$script:FnoCopyPage = "$($script:Learn)unified-experience/tutorial-copy-lifecycle-services-environment-unified-environment"
$script:TransactionPage = "$($script:Learn)unified-experience/tutorial-perform-transactionless-copy"
$script:TemplatePage = "$($script:Learn)unified-experience/tutorial-deploy-new-environment-with-erp-template"
$script:RegionPage = "$($script:Learn)unified-experience/unified-environment-types-and-templates#regional-availability-for-finance-and-operations-apps"
$script:LimitPage = "$($script:Learn)unified-experience/tutorial-install-finance-operations-provisioning-app#known-limitations"
$script:NamePage = "$($script:Learn)unified-experience/finance-operations-apps-overview#known-limitations"
$script:StoragePage = "$($script:Learn)capacity-storage#changes-for-exceeding-storage-capacity-entitlements"

# The license that each F&O template needs, as a pattern for part numbers. Commerce is only for trials.
$script:TemplateLicenses = @{
    D365_FinOps_Finance = @{ Name = 'Dynamics 365 Finance'; Pattern = '(?i)dyn365_finance(_|\z)|365_finance' }
    D365_FinOps_SCM     = @{ Name = 'Dynamics 365 Supply Chain Management'; Pattern = '(?i)dyn365_scm|supply_chain_management' }
    D365_FinOps_ProjOps = @{ Name = 'Dynamics 365 Project Operations, or Operations Application Partner Sandbox'; Pattern = '(?i)project_operations|operations_application_partner_sandbox' }
}

#region Comparison

function Read-SolutionVersion {
    # The visible solutions of one environment, for the comparison only.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Data)
    $read = Read-D365Table -Session $Data -Entity 'solutions' -Where 'isvisible eq bool:true' -OrderBy 'uniquename' -Top 1000 -Select @(
        'uniquename', 'friendlyname', 'version', 'ismanaged', '_publisherid_value')
    return [pscustomobject]@{ Rows = $read.Rows; Complete = -not $read.HasMore; Note = 'There are more than 1000 solutions.' }
}

function New-ComparisonItem {
    # Value is shown. Key decides whether two values are the same.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$Name, [AllowEmptyString()][string]$Value, [AllowEmptyString()][string]$Key = $Value, [string]$Version = '', [bool]$IsMicrosoft = $false)
    return @{ Name = $Name; Value = $Value; Key = $Key; Version = $Version; IsMicrosoft = $IsMicrosoft }
}

function Read-ComparisonSide {
    <#
    .SYNOPSIS
        The parts of one environment for the comparison. A part that wasn't read completely is $null.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [Parameter(Mandatory)][string]$Part)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $needs = { param($Name) $Part -in 'All', $Name }
    $parts = @{ Settings = $null; Fno = $null; Apps = $null; Solutions = $null; Packages = $null; Modules = $null }
    $opened = Open-D365Environment -Config $Config -Environment $Environment
    $data = $null
    try {
        $fact = $opened.Fact
        $readAs = $opened.Session.ReadAs
        if (& $needs 'Settings') {
            $parts.Settings = @{}
            foreach ($name in 'Type', 'State', 'Managed', 'Geo', 'AzureRegion', 'AdminMode', 'BackgroundOperations', 'SecurityGroupId', 'DataverseVersion') {
                $parts.Settings[$name] = New-ComparisonItem -Name $name -Value $fact.$name
            }
        }
        $apps = $null
        if ((& $needs 'Apps') -or (& $needs 'Fno') -or (& $needs 'Packages')) {
            $apps = Read-Part -Name 'Apps' -NotRead $notRead -Read { Get-EnvironmentApp -Opened $opened }
        }
        if ($Part -ne 'Settings') {
            $data = Read-Part -Name 'Dataverse' -NotRead $notRead -Read { Open-EnvironmentData -Config $Config -Entry $opened.Entry }
            if ($data) { $readAs += ", $($data.AccountAlias) ($($data.Account)) for Dataverse" }
        }
        if ((& $needs 'Apps') -and $apps -and $apps.HasAllInstalled) {
            $parts.Apps = @{}
            foreach ($row in $apps.Rows) {
                if ($row.Version -eq 'not installed yet') { continue }
                $parts.Apps[$row.Package] = New-ComparisonItem -Name "$($row.App) ($($row.Package))" -Value $row.Version -Version $row.Version
            }
        }
        $state = $null
        if ((& $needs 'Fno') -or (& $needs 'Packages')) {
            $state = Get-FnoState -Opened $opened -Apps $apps -Data $data -NotRead $notRead
        }
        if (& $needs 'Fno') {
            $parts.Fno = @{}
            foreach ($name in 'Kind', 'Version', 'AppBuild', 'PlatformBuild') { $parts.Fno[$name] = New-ComparisonItem -Name "F&O $name" -Value $state.$name -Version $state.$name }
        }
        if ((& $needs 'Solutions') -and $data) {
            $solutions = Read-Part -Name 'Solutions' -NotRead $notRead -Read { Read-SolutionVersion -Data $data }
            if ($solutions -and $solutions.Complete) {
                $parts.Solutions = @{}
                foreach ($row in $solutions.Rows) {
                    $unique = Get-ShortText $row 'uniquename'
                    $version = Get-ShortText $row 'version'
                    $kind = $row['ismanaged'] -eq $true ? 'managed' : 'unmanaged'
                    $parts.Solutions[$unique] = New-ComparisonItem -Name "$(Get-ShortText $row 'friendlyname') ($unique)" -Value "$version $kind" -Version $version `
                        -IsMicrosoft ((Get-ShortText $row '_publisherid_value@label') -match '(?i)microsoft|dynamics 365')
                }
            }
        }
        if ((& $needs 'Packages') -and $state) {
            if ($state.Kind -eq 'no F&O') { $parts.Packages = @{}; $parts.Modules = @{} }
            elseif ($data) {
                $packages = Read-FnoPackage -Data $data -NotRead $notRead
                foreach ($kind in 'Package', 'Module') {
                    if (-not ($kind -eq 'Package' ? $packages.HasPackages : $packages.HasModules)) { continue }
                    $map = @{}
                    foreach ($row in $packages.Rows | Where-Object Kind -EQ $kind) {
                        # The newest one comes first. The tables have no version, so only "is there" is compared.
                        if (-not $map.ContainsKey($row.Name)) { $map[$row.Name] = New-ComparisonItem -Name $row.Name -Value "there since $($row.CreatedUtc) UTC $($row.Status)".Trim() -Key 'there' }
                    }
                    $parts["${kind}s"] = $map
                }
            }
        }
    } finally {
        Remove-D365AdminSession -Session $opened.Session
        if ($data) { Remove-D365DataSession -Session $data }
    }
    return [pscustomobject]@{ Name = $fact.FullName; ConfigName = $fact.ConfigName; Type = $fact.Type; ReadAs = $readAs; NotRead = $notRead; Parts = $parts }
}

function Get-D365EnvironmentComparison {
    <#
    .SYNOPSIS
        The differences between two environments of the configuration: settings, F&O version, apps, solutions, F&O packages.
    .DESCRIPTION
        The columns with the values are First and Second. The summary and the text of Difference have the full names of the
        environments. A part that wasn't read completely in both environments isn't compared: otherwise "only in" would be
        wrong. When an F&O version wasn't read exactly, the builds are shown, also when they are the same.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [Parameter(Mandatory)][string]$With,
        [ValidateSet('All', 'Settings', 'Fno', 'Apps', 'Solutions', 'Packages')][string]$Part = 'All', [switch]$IncludeSame
    )
    $result = [ordered]@{ Status = 'ok'; Note = ''; First = $Environment; Second = $With; ReadAs = ''; Differences = 'not read'; Same = 'not read'; NotCompared = @(); NotRead = @(); Rows = @() }
    try {
        if ($Environment -eq $With) { throw (New-D365Error -Status 'config-error' -Message 'Give two different environments. Nothing was sent.') }
        $one = Read-ComparisonSide -Config $Config -Environment $Environment -Part $Part
        $two = Read-ComparisonSide -Config $Config -Environment $With -Part $Part
        $result.First = "$($one.Name), $($one.Type), '$($one.ConfigName)' in the project"
        $result.Second = "$($two.Name), $($two.Type), '$($two.ConfigName)' in the project"
        $result.ReadAs = @($one.ReadAs, $two.ReadAs | Select-Object -Unique) -join '; '
        $result.NotRead = @($one, $two | ForEach-Object { $side = $_; $side.NotRead | ForEach-Object { "$($side.Name): $_" } })
        if ($one.Name -eq $two.Name) { throw (New-D365Error -Status 'config-error' -Message "Both entries of the project are the same environment: $($one.Name).") }
        $names = [ordered]@{ Settings = 'Settings'; Fno = 'F&O'; Apps = 'Dynamics 365 apps'; Solutions = 'Solutions'; Packages = 'F&O packages'; Modules = 'F&O modules' }
        $wanted = switch ($Part) { 'All' { @($names.get_Keys()) } 'Packages' { 'Packages', 'Modules' } default { $Part } }
        $same = 0
        $notCompared = [System.Collections.Generic.List[string]]::new()
        $rows = foreach ($key in $wanted) {
            $left = $one.Parts[$key]
            $right = $two.Parts[$key]
            if ($null -eq $left -or $null -eq $right) {
                $notCompared.Add($names[$key])
                continue
            }
            $isOpen = { param($Item) $Item.Value -in 'not read', 'see Lifecycle Services' -or $Item.Value -like '*(from the application build)' }
            $showBuilds = $key -eq 'Fno' -and ((& $isOpen $left['Version']) -or (& $isOpen $right['Version']))
            foreach ($id in @($left.get_Keys()) + @($right.get_Keys()) | Sort-Object -Unique) {
                $a = $left[$id]
                $b = $right[$id]
                $difference = if (-not $b) { "only in $($one.Name)" }
                elseif (-not $a) { "only in $($two.Name)" }
                elseif ((& $isOpen $a) -or (& $isOpen $b)) { 'not compared' }
                elseif ($a.Key -eq $b.Key) { '' }
                else {
                    switch (Compare-VersionText -First $a.Version -Second $b.Version) {
                        1 { "newer in $($one.Name)" }
                        -1 { "newer in $($two.Name)" }
                        default { 'different' }
                    }
                }
                if ($difference -eq 'not compared') { $notCompared.Add(($a ? $a : $b).Name) }
                if (-not $difference) { $same++; if (-not $IncludeSame -and -not ($showBuilds -and $id -like '*Build')) { continue } }
                [pscustomobject][ordered]@{
                    Part = $names[$key]; Name = ($a ? $a : $b).Name
                    First = $a ? $a.Value : '-'; Second = $b ? $b.Value : '-'
                    Difference = $difference ? $difference : 'same'
                    Order = ($difference -eq '' ? 2 : 0) + (($a ? $a : $b).IsMicrosoft ? 1 : 0); Group = @($names.get_Keys()).IndexOf($key)
                }
            }
        }
        $all = @($rows)
        $result.Differences = @($all | Where-Object { $_.Difference -notin 'same', 'not compared' }).Count
        $result.Same = $same
        $result.NotCompared = $notCompared.ToArray()
        $result.Rows = @($all | Sort-Object -Property Group, Order, Name | Select-Object -ExcludeProperty Order, Group -Property *)
        if ($notCompared.Count -gt 0 -or $result.NotRead.Count -gt 0) { $result.Status = 'incomplete' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    }
    return [pscustomobject]$result
}

#endregion

#region Before a copy or a new environment

function New-CheckRow {
    # Result: ok, problem (Microsoft's rule isn't met), warning, info or not read.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Check, [Parameter(Mandatory)][ValidateSet('ok', 'problem', 'warning', 'info', 'not read')][string]$Result,
        [AllowEmptyString()][string]$Found, [string]$Rule, [string]$Source
    )
    return [pscustomobject][ordered]@{ Check = $Check; Result = $Result; Found = $Found; Rule = $Rule; Source = $Source }
}

function Get-StorageCheck {
    # 1 GB free in each kind of Dataverse storage, and in the F&O database for an environment with F&O.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][bool]$HasFno)
    try {
        $read = Invoke-D365AdminRead -Session $Session -Read Capacity
        $rows = @(ConvertTo-CapacityRow -Items $read.Items)
    } catch {
        return New-CheckRow -Check 'Storage' -Result 'not read' -Found (ConvertTo-OneLine -Text $_.Exception.Message) -Rule 'At least 1 GB must be free.' -Source $script:StoragePage
    }
    $isLegacy = [string](Get-PropertyValue $read.Answer 'licenseModelType' '') -eq 'Legacy'
    $legacy = Get-PropertyValue $read.Answer 'legacyModelCapacity'
    if ($isLegacy -and $legacy) {
        $free = [Math]::Round(([double](Get-PropertyValue $legacy 'totalCapacity' 0) - [double](Get-PropertyValue $legacy 'totalConsumption' 0)) / 1024, 2)
        New-CheckRow -Check 'Dataverse storage' -Result ($free -ge 1 ? 'ok' : 'problem') -Found "$free GB free (older storage model)" -Rule 'At least 1 GB must be free.' -Source "$($script:Learn)legacy-capacity-storage"
    } else {
        foreach ($kind in 'Database', 'File', 'Log') {
            $row = $rows | Where-Object CapacityType -EQ $kind | Select-Object -First 1
            $known = $row -and $row.FreeGB -is [ValueType]
            # Microsoft describes one pool of database storage for Dataverse and F&O, but the report counts F&O in its own row.
            $fno = $kind -eq 'Database' ? ($rows | Where-Object { $_.CapacityType -eq 'FinOpsDatabase' -and $_.TotalGB -eq 'none in the report' } | Select-Object -First 1) : $null
            $fnoUsed = $fno -and $fno.UsedGB -is [ValueType] ? [double]$fno.UsedGB : 0
            $result = -not $known ? 'not read' : ($row.FreeGB -lt 1 ? 'problem' : ($row.FreeGB - $fnoUsed -lt 1 ? 'warning' : 'ok'))
            New-CheckRow -Check "Dataverse storage: $($kind.ToLowerInvariant())" -Result $result `
                -Found (($known ? "$($row.FreeGB) GB free of $($row.TotalGB) GB" : 'not in the answer') + ($known -and $fnoUsed -gt 0 ? ". F&O uses $fnoUsed GB more, which this row does not count" : '')) `
                -Rule 'At least 1 GB must be free. Storage that is borrowed from another kind does not count here, also when the admin center shows no deficit.' -Source $script:StoragePage
        }
    }
    if (-not $HasFno) { return }
    $row = $rows | Where-Object CapacityType -EQ 'FinOpsDatabase' | Select-Object -First 1
    $known = $row -and $row.FreeGB -is [ValueType]
    # A report without a total for F&O is no shortage and no "ok": free isn't known, and the message of the service is shown.
    $hasNoTotal = $row -and $row.TotalGB -eq 'none in the report'
    $said = Get-ErrorText (Get-PropertyValue $read.Answer 'capacitySummary') 'finOpsStatusMessage' -MaxLength 300
    # The report can lack the licenses: Microsoft names some that it doesn't count. So a shortage here is no proof.
    New-CheckRow -Check 'F&O database storage' -Result ($hasNoTotal ? 'info' : (-not $known ? 'not read' : ($row.FreeGB -ge 1 ? 'ok' : 'warning'))) `
        -Found ($hasNoTotal ? "The report has no total for F&O, so the free storage is not known. Used: $($row.UsedGB) GB.$($said ? " The service says: $said" : '')" :
        ($known ? "$($row.FreeGB) GB free of $($row.TotalGB) GB, status $($row.ServiceStatus)" : 'not in the answer')) `
        -Rule 'Microsoft asks for at least 1 GB of free Operations database storage. The report does not count every license, so ask an administrator if it shows too little.' `
        -Source "$($script:Learn)finance-operations-storage-capacity"
}

function Get-FnoCopyCheck {
    # Which F&O environments can be copied to which: Microsoft's table of copy scenarios.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Source, [Parameter(Mandatory)][pscustomobject]$Target)
    $row = @{ Check = 'F&O from this kind to that kind'; Source = "$($script:FnoCopyPage)#different-copy-or-restore-scenarios"; Found = "from $($Source.Kind) to $($Target.Kind)" }
    if ('not read' -in $Source.Kind, $Target.Kind -or "$($Source.Kind)$($Target.Kind)" -like '*unknown*') {
        return New-CheckRow @row -Result 'not read' -Rule 'The kind of F&O decides whether the copy is supported.'
    }
    if ($Source.Kind -eq 'no F&O' -and $Target.Kind -eq 'no F&O') { return New-CheckRow @row -Result 'ok' -Rule 'No F&O in both environments.' }
    if ($Source.Kind -eq 'no F&O' -or $Target.Kind -eq 'no F&O') {
        return New-CheckRow @row -Result 'warning' -Rule 'Only one of the two has F&O. Microsoft''s table has only copies between environments that both have F&O.'
    }
    if ($Target.Kind -like '*Lifecycle Services') {
        return New-CheckRow @row -Result 'problem' -Rule 'F&O of the target is managed in Lifecycle Services: the copy has only Dataverse data, no F&O data.'
    }
    $short = { param($Kind) switch -Wildcard ($Kind) { '*(UDE)' { 'UDE' } '*(USE)' { 'USE' } 'unified production' { 'UPE' } '*Lifecycle Services' { "LCS $($Kind.Split(' ')[0])" } default { $Kind } } }
    $pair = "$(& $short $Source.Kind) to $(& $short $Target.Kind)"
    if ($pair -in 'UDE to USE', 'UDE to UPE', 'USE to UPE') {
        return New-CheckRow @row -Result 'problem' -Rule 'Microsoft''s table says that this copy isn''t supported. A unified developer environment can''t be copied to a unified sandbox or production environment, and a sandbox can''t be copied to production.'
    }
    if ($pair -in 'LCS sandbox to UDE', 'LCS production to UDE', 'LCS sandbox to USE', 'USE to UDE', 'UPE to UDE', 'UPE to USE') {
        return New-CheckRow @row -Result 'ok' -Rule 'Supported, by Microsoft''s table.'
    }
    return New-CheckRow @row -Result 'info' -Rule 'Microsoft''s table has no row for this pair, so the plugin can''t say whether it is supported.'
}

function Read-CheckedEnvironment {
    # What the check of a copy needs from one side. Each part can fail alone.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Opened)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $apps = Read-Part -Name 'Apps' -NotRead $notRead -Read { Get-EnvironmentApp -Opened $Opened }
    $fno = Get-FnoState -Opened $Opened -Apps $apps -Data $null -NotRead $notRead
    $operations = Read-Part -Name 'Operations' -NotRead $notRead -Read { Read-LifecycleOperation -Opened $Opened }
    return [pscustomobject]@{ Fact = $Opened.Fact; Fno = $fno; Apps = $apps; Operations = $operations; NotRead = $notRead }
}

function New-CheckResult {
    # The summary of a check: how many rows of each kind. It never says "you can start".
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$Plan, [Parameter(Mandatory)][string]$ReadAs, [Parameter(Mandatory)][object[]]$Rows)
    $order = @{ problem = 0; 'not read' = 1; warning = 2; info = 3; ok = 4 }
    $count = { param($Name) @($Rows | Where-Object Result -EQ $Name).Count }
    return [pscustomobject][ordered]@{
        Status = (& $count 'not read') -gt 0 ? 'incomplete' : 'ok'; Plan = $Plan; ReadAs = $ReadAs
        Problems = & $count 'problem'; Warnings = & $count 'warning'; NotRead = & $count 'not read'
        Note = 'Only a check: nothing was created or copied. Microsoft checks again when the operation starts.'
        Rows = @($Rows | Sort-Object -Stable -Property { $order[$_.Result] })
    }
}

function Get-D365CopyCheck {
    <#
    .SYNOPSIS
        Checks the rules for a copy from one environment of the configuration to another one. Copies nothing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Target)
    $from = $null
    $to = $null
    try {
        if ($Source -eq $Target) { throw (New-D365Error -Status 'config-error' -Message 'The source and the target must be different. Nothing was sent.') }
        $from = Open-D365Environment -Config $Config -Environment $Source
        $to = Open-D365Environment -Config $Config -Environment $Target
        if ($from.Fact.Id -eq $to.Fact.Id) { throw (New-D365Error -Status 'config-error' -Message "Both entries of the project are the same environment: $($from.Fact.FullName).") }
        $tenants = @($from, $to | ForEach-Object { $_.Entry.TenantId ? $_.Entry.TenantId : $Config.CustomerTenant.TenantId })
        if ($tenants[0] -ne $tenants[1]) { throw (New-D365Error -Status 'config-error' -Message "$Source and $Target are in different tenants in $($Config.Path). Microsoft copies only inside one tenant.") }
        $one = Read-CheckedEnvironment -Opened $from
        $two = Read-CheckedEnvironment -Opened $to
        $s = $from.Fact
        $t = $to.Fact
        $rows = [System.Collections.Generic.List[object]]::new()
        $rows.Add((New-CheckRow -Check 'The target is overwritten' -Result 'warning' -Found "$($t.FullName), $($t.Type), created $($t.CreatedUtc) UTC" `
                    -Rule 'All data, customizations and components of the target are deleted and replaced. They can''t be recovered. The F&O operation history of the target is replaced too: save its logs first.' -Source $script:CopyPage))
        $rows.Add((New-CheckRow -Check 'Type of the target' -Result ($t.Type -eq 'Sandbox' ? 'ok' : ($t.Type -in 'Production', 'Default', 'Trial' ? 'problem' : 'warning')) -Found $t.Type `
                    -Rule 'The target must be a sandbox. A production, default or trial environment can''t be overwritten.' -Source $script:CopyPage))
        if ($to.Entry.Type -eq 'production' -and $t.Type -notin 'Production', 'Default', 'Trial') {
            $rows.Add((New-CheckRow -Check 'Type of the target in the project' -Result 'problem' -Found "production in $($Config.Path), but $($t.Type) in the service" `
                        -Rule 'The project says that people work in the target. First find out which one is right.'))
        }
        $rows.Add((New-CheckRow -Check 'Type of the source' -Result ($s.Type -in 'Default', 'Trial' ? 'problem' : ($s.Type ? 'ok' : 'not read')) -Found $s.Type `
                    -Rule 'A default or trial environment can''t be copied.' -Source $script:CopyPage))
        $rows.Add((New-CheckRow -Check 'Region' -Result (-not $s.Geo -or -not $t.Geo ? 'not read' : ($s.Geo -eq $t.Geo ? 'ok' : 'problem')) `
                    -Found "source $($s.Geo) ($($s.AzureRegion)), target $($t.Geo) ($($t.AzureRegion))" -Rule 'Both must be in the same tenant and region.' -Source $script:CopyPage))
        $isManagedKnown = $s.Managed -in 'yes', 'no' -and $t.Managed -in 'yes', 'no'
        $rows.Add((New-CheckRow -Check 'Managed environments' -Result (-not $isManagedKnown ? 'not read' : ($s.Managed -eq $t.Managed ? 'ok' : 'problem')) `
                    -Found "source $($s.Managed), target $($t.Managed)" -Rule 'Both must be managed environments, or none of them.' -Source $script:CopyPage))
        if ($s.NetworkPolicyId -or $t.NetworkPolicyId) {
            $rows.Add((New-CheckRow -Check 'Virtual network' -Result ($s.NetworkPolicyId -eq $t.NetworkPolicyId ? 'ok' : 'problem') -Found ($s.NetworkPolicyId -eq $t.NetworkPolicyId ? 'the same policy' : 'different policies, or only one has a policy') `
                        -Rule 'An environment with virtual network support can only be copied to one with the same enterprise policy.' -Source $script:CopyPage))
        }
        try {
            $targets = Invoke-D365AdminRead -Session $from.Session -Read CopyTargets -EnvironmentId $s.Id
            $isListed = @($targets.Items | Where-Object { [string](Get-PropertyValue $_ 'environmentId' '') -eq $t.Id }).Count -gt 0
            $rows.Add((New-CheckRow -Check 'Possible targets in the service' -Result ($isListed ? 'ok' : ($targets.Complete ? 'problem' : 'not read')) `
                        -Found ($isListed ? 'the target is in the list' : "the target isn't among the $($targets.Items.Count) targets that were read") `
                        -Rule 'The service lists the environments that this account can overwrite with this source.' -Source 'https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environment-copy/get-environment-copy-candidates'))
        } catch {
            $rows.Add((New-CheckRow -Check 'Possible targets in the service' -Result 'not read' -Found (ConvertTo-OneLine -Text $_.Exception.Message)))
        }
        $rows.Add((Get-FnoCopyCheck -Source $one.Fno -Target $two.Fno))
        $hasFno = $one.Fno.Kind -ne 'no F&O'
        if ($hasFno) {
            $rows.Add((New-CheckRow -Check 'F&O version after the copy' -Result ('not read' -in $one.Fno.Version, $two.Fno.Version ? 'not read' : 'info') -Found "source $($one.Fno.Version), target now $($two.Fno.Version)" `
                        -Rule 'The code is always copied with the data, so the target gets the F&O version and the customizations of the source.' -Source "$($script:Learn)unified-experience/finance-operations-apps-overview#terminology-differences-between-lifecycle-services-and-the-power-platform-admin-center"))
        }
        foreach ($side in $one, $two) {
            $reasons = @($side.NotRead | Where-Object { $_ -notlike 'Newer F&O versions*' -and $_ -notlike 'Operations*' })
            if ($reasons.Count -gt 0) { $rows.Add((New-CheckRow -Check "Not read in $($side.Fact.FullName)" -Result 'not read' -Found ($reasons -join ' '))) }
            # "Nothing runs" needs the whole list of operations and the states of the apps: an app installation is only there.
            $running = @(@($side.Operations ? $side.Operations.Rows : @()) | Where-Object IsRunning | ForEach-Object { "$($_.Operation) for $($_.Duration)" }) +
            @(@($side.Apps ? $side.Apps.Rows : @()) | Where-Object State -Match '(?i)(ing|Requested|Scheduled)\z' | ForEach-Object { "$($_.App): $($_.State)" })
            $isWhole = $side.Operations -and $side.Operations.Complete -and $side.Apps -and $side.Apps.Complete
            $rows.Add((New-CheckRow -Check "Operations in $($side.Fact.FullName)" -Result ($running ? 'problem' : ($isWhole ? 'ok' : 'not read')) `
                        -Found ($running ? $running -join '; ' : ($isWhole ? 'nothing runs' : 'The operations or the app installations were not read completely.')) -Rule 'Wait until no other operation runs.'))
        }
        foreach ($row in @(Get-StorageCheck -Session $from.Session -HasFno $hasFno)) { $rows.Add($row) }
        try {
            $sizes = Get-EnvironmentStorage -Config $Config
            $sourceSize = $sizes.Rows | Where-Object Id -EQ $s.Id | Select-Object -First 1
            $targetSize = $sizes.Rows | Where-Object Id -EQ $t.Id | Select-Object -First 1
            if (-not $sourceSize -or -not $targetSize) { throw 'One of the environments is not in the list with the storage.' }
            $text = foreach ($name in 'DatabaseGB', 'FilesGB', 'LogGB', 'FnoDatabaseGB', 'FnoFilesGB') { "$($name -replace 'GB\z') $($sourceSize.$name) instead of $($targetSize.$name)" }
            $rows.Add((New-CheckRow -Check 'Size after a full copy' -Result 'info' -Found "GB in the target: $($text -join ', ')" `
                        -Rule 'After a full copy, the target needs about as much storage as the source. Audit logs are left out by default. Compare the growth with the free storage.' -Source "$($script:Learn)list-environments"))
        } catch {
            $rows.Add((New-CheckRow -Check 'Size after a full copy' -Result 'not read' -Found (ConvertTo-OneLine -Text $_.Exception.Message)))
        }
        if ($hasFno) {
            $rows.Add((New-CheckRow -Check 'Kind of copy' -Result 'info' -Found 'Recommended: Everything, with transactions (a full copy)' `
                        -Rule 'In the Power Platform admin center, "Transactionless Copy" is already set to Yes for a copy of Everything. Set it to No for a full copy. With Yes, the F&O transactions are emptied in the target, which saves storage.' -Source $script:TransactionPage))
        } else {
            $rows.Add((New-CheckRow -Check 'Kind of copy' -Result 'info' -Found 'Recommended: Everything' -Rule '"Customizations and schemas only" copies no application data.' -Source $script:CopyPage))
        }
        $rows.Add((New-CheckRow -Check 'After the copy' -Result 'info' -Found "administration mode of the target now: $($t.AdminMode)" `
                    -Rule 'The target is in administration mode, and background operations are off: only administrators can sign in. Flows are off, connections must be made again, and the users are those of the source.' -Source $script:CopyPage))
        return New-CheckResult -Plan "Copy $($s.FullName) to $($t.FullName)" -ReadAs $from.Session.ReadAs -Rows $rows.ToArray()
    } catch {
        return [pscustomobject][ordered]@{
            Status = Get-D365ErrorStatus -ErrorRecord $_; Plan = "Copy '$Source' to '$Target'"; ReadAs = ''; Problems = 'not read'; Warnings = 'not read'; NotRead = 'everything'
            Note = ConvertTo-OneLine -Text $_.Exception.Message; Rows = @()
        }
    } finally { foreach ($opened in $from, $to) { if ($opened) { Remove-D365AdminSession -Session $opened.Session } } }
}

function Get-NameCheck {
    # Length and use of the name and the address. Only the environments that the account sees can be compared.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Name, [string]$Domain, [Parameter(Mandatory)][bool]$HasFno)
    if ($HasFno) {
        New-CheckRow -Check 'Length of the name' -Result ($Name.Length -gt 20 ? 'problem' : ($Name.Length -eq 20 ? 'warning' : 'ok')) -Found "$($Name.Length) characters" `
            -Rule 'With F&O, at most 20 characters. One page of Microsoft says "under 20", so use 19 or less.' -Source $script:NamePage
    }
    if (-not $Domain) {
        New-CheckRow -Check 'Address' -Result 'warning' -Found 'not given' -Rule 'Choose the address (domain) with care: with F&O, it can''t be changed later. The display name can.' `
            -Source 'https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/power-platform/environment-lifecycle-edit-properties-dv'
    } else {
        $isValid = $Domain -match '\A[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\z'
        $isLong = $HasFno -and $Domain.Length -gt 19
        New-CheckRow -Check 'Form of the address' -Result ($isValid -and -not $isLong ? 'ok' : 'problem') -Found "$Domain, $($Domain.Length) characters" `
            -Rule "Only letters, digits and hyphens.$($HasFno ? ' With F&O, at most 19 characters, and it can''t be changed later.' : '')" -Source $script:LimitPage
    }
    $list = Get-D365EnvironmentList -Config $Config
    if ($list.Status -notin 'ok', 'incomplete') {
        New-CheckRow -Check 'Name and address are free' -Result 'not read' -Found (ConvertTo-OneLine -Text $list.Note)
        return
    }
    $used = @($list.Environments | Where-Object { $_.Name -eq $Name -or ($Domain -and $_.Dataverse -and $_.Dataverse.Split('.')[0] -eq $Domain) })
    $seen = "$(@($list.Environments).Count) environments$($list.Status -eq 'ok' ? '' : ', only a part of the tenant')"
    New-CheckRow -Check 'Name and address are free' -Result ($used.Count -gt 0 ? 'problem' : ($list.Status -eq 'ok' ? 'info' : 'not read')) `
        -Found ($used.Count -gt 0 ? "used by $(@($used | ForEach-Object { "$($_.Name) ($($_.Dataverse))" }) -join ', ')" : "not used in the $seen") `
        -Rule 'The address must be unique for all customers, and only Microsoft knows that. The address of a deleted environment is blocked for up to 7 days.' -Source $script:LimitPage
    $isAdmin = @($list.Roles -split ', ' | Where-Object { $_ -in 'Power Platform Administrator', 'Dynamics 365 Administrator' }).Count -gt 0
    New-CheckRow -Check 'Who creates it' -Result ($isAdmin ? 'ok' : 'not read') -Found "$($list.ReadAs): $($list.Roles)" `
        -Rule 'The account needs a license for the template itself, or the role Power Platform Administrator or Dynamics 365 Administrator. The licenses of the account were not read.' -Source "$($script:TemplatePage)#knowing-which-template-to-provision"
}

function Get-TemplateCheck {
    # The location or macro region, and the template, as the service offers them to this tenant.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [string]$Location, [string]$MacroRegion, [string]$Template, [Parameter(Mandatory)][string]$Type)
    $isMacro = $false
    $locationSource = 'https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environment-provisioning/get-supported-locations'
    try {
        $locations = Invoke-D365AdminRead -Session $Session -Read Locations
        $names = @($locations.Items | Where-Object { (Get-PropertyValue $_ 'isDisabled' $false) -ne $true } | ForEach-Object { Get-ShortText $_ 'name' } | Sort-Object)
        $isMacro = [string](Get-PropertyValue $locations.Answer 'locationSelectionMode' '') -eq 'MacroRegion'
        if ($isMacro) {
            $regions = @(Get-PropertyValue $locations.Answer 'macroRegions' @() | ForEach-Object { Get-ShortText $_ 'macroRegionId' })
            $possible = $regions -join ', '
            $isOpen = $MacroRegion -and $MacroRegion -in $regions
            New-CheckRow -Check 'Macro region' -Result ($isOpen -or -not $MacroRegion ? 'warning' : 'problem') `
                -Found ($isOpen ? $MacroRegion : ($MacroRegion ? "'$MacroRegion' can't be used. Possible: $possible" : "this tenant chooses a macro region: $possible")) `
                -Rule 'Microsoft then chooses the Azure region, which can be one without F&O sandboxes. Check the Azure region after the creation.' -Source "$($script:Learn)macro-regions"
            if ($Location) {
                New-CheckRow -Check 'Location' -Result 'problem' -Found ($Location -in $regions ? "'$Location' is a macro region, not a location. Give it as the macro region (-MacroRegion)" :
                    "'$Location' can't be used: this tenant must choose a macro region (-MacroRegion). Possible: $possible") `
                    -Rule 'A tenant chooses either a location or a macro region. Microsoft decides which one.' -Source "$($script:Learn)macro-regions"
            }
        } else {
            if ($MacroRegion) {
                New-CheckRow -Check 'Macro region' -Result 'problem' -Found 'this tenant chooses a location, not a macro region' `
                    -Rule 'A tenant chooses either a location or a macro region. Microsoft decides which one.' -Source "$($script:Learn)macro-regions"
            }
            $found = $locations.Items | Where-Object { $Location -and (Get-ShortText $_ 'name') -eq $Location } | Select-Object -First 1
            $isUsable = $found -and (Get-PropertyValue $found 'isDisabled' $false) -ne $true -and (Get-PropertyValue $found 'canProvisionDatabase' $true) -ne $false
            New-CheckRow -Check 'Location' -Result ($isUsable ? 'ok' : 'problem') -Found ($isUsable ? $Location : "$($Location ? "'$Location' can't be used" : 'not given'). Possible: $($names -join ', ')") `
                -Rule 'The location must be open for this tenant. It can''t be changed later, and a copy works only in the same region.' -Source $locationSource
        }
    } catch {
        New-CheckRow -Check 'Location' -Result 'not read' -Found (ConvertTo-OneLine -Text $_.Exception.Message) -Source $locationSource
    }
    if (-not $Template) { return }
    $source = 'https://learn.microsoft.com/rest/api/power-platform/environmentmanagement/environment-provisioning/get-provisioning-templates'
    if ($isMacro) {
        # The list exists only for a location. In a tenant with macro regions, the service answered HTTP 400 for each location.
        New-CheckRow -Check 'Template' -Result 'not read' -Found 'The service lists the templates of a location, and this tenant chooses a macro region.' `
            -Rule 'The service must offer the template for this place and type. Here, only the creation shows it.' -Source $source
    } elseif (-not $Location) { New-CheckRow -Check 'Template' -Result 'not read' -Found 'The templates depend on the location, and none was given.' -Source $source }
    else {
        try {
            $templates = Invoke-D365AdminRead -Session $Session -Read Templates -Location $Location
            $found = $templates.Items | Where-Object { (Get-ShortText $_ 'name') -eq $Template } | Select-Object -First 1
            $offer = @(Get-PropertyValue $found 'availability' @()) | Where-Object { (Get-ShortText $_ 'environmentSku') -eq $Type } | Select-Object -First 1
            $rule = @{ Check = 'Template'; Source = $source; Rule = 'The service must offer the template for this location and type.' }
            if (-not $found) {
                $similar = @($templates.Items | ForEach-Object { Get-ShortText $_ 'name' } | Where-Object { $_ -like 'D365_FinOps*' -or $Template -notlike 'D365_FinOps*' } | Select-Object -First 15)
                New-CheckRow @rule -Result 'problem' -Found "'$Template' isn't offered in $Location. Offered: $($similar -join ', ')"
            } elseif (-not $offer) { New-CheckRow @rule -Result 'not read' -Found "the answer has nothing about the type $Type" }
            elseif ((Get-PropertyValue $offer 'isDisabled' $false) -eq $true) {
                New-CheckRow @rule -Result 'problem' -Found "not available for ${Type}: $(Get-ErrorText $offer 'disabledReason', 'message' -MaxLength 400)"
            } else { New-CheckRow @rule -Result 'ok' -Found "$Template for $Type in $Location" }
        } catch { New-CheckRow -Check 'Template' -Result 'not read' -Found (ConvertTo-OneLine -Text $_.Exception.Message) -Source $source }
    }
    if ($Template -like 'D365_FinOps*') {
        New-CheckRow -Check 'Azure region for F&O' -Result 'info' -Found 'look in Microsoft''s table' `
            -Rule 'Some Azure regions of a location have F&O only for developer environments (UDE), not for a sandbox or production. The service doesn''t show this before the creation.' -Source $script:RegionPage
    }
}

function Get-TemplateLicenseCheck {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Template)
    $needed = $script:TemplateLicenses[$Template]
    if (-not $needed) { return }
    $row = @{ Check = 'License for the template'; Source = "$($script:TemplatePage)#knowing-which-template-to-provision"; Rule = "The tenant must have bought $($needed.Name)." }
    $licenses = Get-D365TenantLicense -Config $Config -All
    if ($licenses.Rows.Count -eq 0 -and $licenses.Status -ne 'ok') { return New-CheckRow @row -Result 'not read' -Found $licenses.Note }
    $own = @($licenses.Rows | Where-Object { $_.PartNumber -match $needed.Pattern -and ($_.Active + $_.Expired) -gt 0 })
    # A plan can include the product under another name, so a missing name is no proof. Only expired units are no "ok".
    return New-CheckRow @row -Result (@($own | Where-Object Active -GT 0).Count -gt 0 ? 'ok' : 'warning') -Found ($own.Count -gt 0 ? (@($own | ForEach-Object { "$($_.License): $($_.Active) active, $($_.Used) used$($_.Expired ? ", $($_.Expired) expired" : '')" }) -join '; ') :
        'no license with this name. A plan under another name can include it')
}

function Get-D365CreateCheck {
    <#
    .SYNOPSIS
        Checks the rules for a new environment: name, address, location or macro region, template, license and storage. Creates nothing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Name, [string]$Domain, [string]$Location,
        [string]$MacroRegion, [string]$Template, [ValidateSet('Sandbox', 'Production', 'Developer', 'Trial')][string]$Type = 'Sandbox'
    )
    $plan = "Create $(Get-SafeText -Text $Name -MaxLength 60) ($Type$($Template ? ", $(Get-SafeText -Text $Template -MaxLength 60)" : ''))"
    $session = $null
    try {
        # D365_DeveloperEdition is the template of d365bap.tools for a developer environment: F&O is installed after it.
        $hasFno = $Template -like 'D365_FinOps*' -or $Template -eq 'D365_DeveloperEdition'
        $Location = $Location.Trim().ToLowerInvariant()
        $MacroRegion = $MacroRegion.Trim().ToLowerInvariant()
        $session = New-D365AdminSession -Config $Config -Service PowerPlatform
        $rows = [System.Collections.Generic.List[object]]::new()
        foreach ($row in @(Get-NameCheck -Config $Config -Name $Name -Domain $Domain -HasFno $hasFno)) { $rows.Add($row) }
        foreach ($row in @(Get-TemplateCheck -Session $session -Location $Location -MacroRegion $MacroRegion -Template $Template -Type $Type)) { $rows.Add($row) }
        if ($Template) { foreach ($row in @(Get-TemplateLicenseCheck -Config $Config -Template $Template)) { $rows.Add($row) } }
        if ($Type -in 'Developer', 'Trial') {
            $rows.Add((New-CheckRow -Check 'Storage' -Result 'info' -Found $Type -Rule 'Trial and developer environments do not count against the storage of the tenant.' -Source "$($script:Learn)capacity-storage#capacity-page-details"))
        } else { foreach ($row in @(Get-StorageCheck -Session $session -HasFno $hasFno)) { $rows.Add($row) } }
        if ($Type -eq 'Developer' -and $hasFno) {
            $rows.Add((New-CheckRow -Check 'Type' -Result 'problem' -Found $Type -Rule 'The type Developer of the Power Platform has no Dynamics 365 apps. An F&O developer environment (UDE) has the type Sandbox, with DevToolsEnabled=true.' `
                        -Source "$($script:Learn)unified-experience/unified-environment-types-and-templates#unified-developer-environment-ude"))
        }
        return New-CheckResult -Plan $plan -ReadAs $session.ReadAs -Rows $rows.ToArray()
    } catch {
        return [pscustomobject][ordered]@{
            Status = Get-D365ErrorStatus -ErrorRecord $_; Plan = $plan; ReadAs = ''; Problems = 'not read'; Warnings = 'not read'; NotRead = 'everything'
            Note = ConvertTo-OneLine -Text $_.Exception.Message; Rows = @()
        }
    } finally { if ($session) { Remove-D365AdminSession -Session $session } }
}

#endregion

Export-ModuleMember -Function 'Get-D365CopyCheck', 'Get-D365CreateCheck', 'Get-D365EnvironmentComparison'
