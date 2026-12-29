#Requires -Version 7.4
<#
    TenantLicense - licenses, storage and quota of the customer's tenant for the environments skill. Read-only.

    Licenses and their dates come from Microsoft Graph (subscribedSkus and directory/subscriptions). The storage of the tenant
    comes from the Power Platform API, and that of each environment from the admin list of environments, which Microsoft
    documents as preview. The Business Central quota comes from its admin center API. All requests go through
    D365Skills.psm1, with the account in access.environmentAdmin. Never which person has a license.

    A part that can't be read is in NotRead with the reason, never 0. Import D365Skills, DataRead,
    DataverseFlow and EnvironmentInfo first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Names from https://learn.microsoft.com/entra/identity/users/licensing-service-plan-reference (December 2026), without
# trials and government plans. Microsoft's page has only the most common products. Any other license is shown with its
# part number, which is never guessed into a product name.
$script:LicenseNames = @{}
foreach ($line in (@"
CDS_DB_CAPACITY=Common Data Service Database Capacity
CDS_FILE_CAPACITY=Common Data Service for Apps File Capacity
CDS_LOG_CAPACITY=Common Data Service Log Capacity
CRM_AUTO_ROUTING_ADDON=Dynamics 365 Field Service, Enterprise Edition - Resource Scheduling Optimization
CRMINSTANCE=Dynamics 365 - Additional Production Instance (Qualified Offer)
CRMPLAN2=Microsoft Dynamics CRM Online Basic
CRMSTANDARD=Microsoft Dynamics CRM Online
CRMSTORAGE=Dynamics 365 - Additional Database Storage (Qualified Offer)
D365_CUSTOMER_SERVICE_ENT_ATTACH=Dynamics 365 for Customer Service Enterprise Attach to Qualifying Dynamics 365 Base Offer A
D365_CUSTOMER_SERVICE_PRO_ATTACH=Dynamics 365 for Customer Service Professional Attach to Qualifying Dynamics 365 Base Offer
D365_FIELD_SERVICE_ATTACH=Dynamics 365 for Field Service Attach to Qualifying Dynamics 365 Base Offer
D365_FIELD_SERVICE_CONTRACTOR=Dynamics 365 Field Service Contractor
D365_MARKETING_USER=Dynamics 365 for Marketing USL
D365_SALES_ENT_ATTACH=Dynamics 365 Sales Enterprise Attach to Qualifying Dynamics 365 Base Offer
D365_SALES_PRO=Dynamics 365 for Sales Professional
D365_SALES_PRO_ATTACH=Dynamics 365 for Sales Professional Attach to Qualifying Dynamics 365 Base Offer
DYN365_ASSETMANAGEMENT=Dynamics 365 Asset Management Addl Assets
DYN365_BUSCENTRAL_ADD_ENV_ADDON=Dynamics 365 Business Central Additional Environment Addon
DYN365_BUSCENTRAL_DB_CAPACITY=Dynamics 365 Business Central Database Capacity
DYN365_BUSCENTRAL_ESSENTIAL=Dynamics 365 Business Central Essentials
DYN365_BUSCENTRAL_PREMIUM=Dynamics 365 Business Central Premium
DYN365_BUSCENTRAL_TEAM_MEMBER=Dynamics 365 Business Central Team Members
DYN365_BUSINESS_MARKETING=Dynamics 365 for Marketing Business Edition
DYN365_CS_CHAT=Dynamics 365 for Customer Service Chat
DYN365_CS_VOICE=Dynamics 365 Customer Service Voice Channel Add-in
DYN365_CUSTOMER_INSIGHTS_ATTACH=Dynamics 365 Customer Insights Attach
DYN365_CUSTOMER_INSIGHTS_BASE=Dynamics 365 Customer Insights Standalone
DYN365_CUSTOMER_SERVICE_PRO=Dynamics 365 Customer Service Professional
DYN365_ENTERPRISE_CASE_MANAGEMENT=Dynamics 365 for Case Management Enterprise Edition
DYN365_ENTERPRISE_CUSTOMER_SERVICE=Dynamics 365 for Customer Service Enterprise Edition
DYN365_ENTERPRISE_FIELD_SERVICE=Dynamics 365 for Field Service Enterprise Edition
DYN365_ENTERPRISE_PLAN1=Dynamics 365 Plan 1 Enterprise Edition
DYN365_ENTERPRISE_SALES=Dynamics 365 for Sales Enterprise Edition
DYN365_ENTERPRISE_SALES_CUSTOMERSERVICE=Dynamics 365 for Sales and Customer Service Enterprise Edition
DYN365_ENTERPRISE_TEAM_MEMBERS=Dynamics 365 for Team Members Enterprise Edition
DYN365_FINANCE=Dynamics 365 Finance
DYN365_FINANCE_ATTACH=Dynamics 365 for Finance Attach to Qualifying Dynamics 365 Base Offer
DYN365_FINANCE_ATTACH_ISVEMB_PROJOPS=Dynamics 365 Finance Attach to Qualifying Base Offer Embedded with Project Management & Accounting
DYN365_FINANCIALS_ACCOUNTANT_SKU=Dynamics 365 Business Central External Accountant
DYN365_FINANCIALS_BUSINESS_SKU=Dynamics 365 for Financials Business Edition
DYN365_HUMAN_RESOURCES_ATTACH=Dynamics 365 Human Resources Attach to Qualifying Dynamics 365 Base Offer
DYN365_MARKETING_APP=Dynamics 365 Marketing App
DYN365_MARKETING_APP_ATTACH=Dynamics 365 for Marketing Attach
DYN365_MARKETING_APPLICATION_ADDON=Dynamics 365 for Marketing Additional Application
DYN365_MARKETING_SANDBOX_APPLICATION_ADDON=Dynamics 365 for Marketing Additional Non-Prod Application
Dyn365_Operations_Activity=Dynamics 365 Operations - Activity
DYN365_PROJECT_OPERATIONS=Dynamics 365 Project Operations
DYN365_PROJECT_OPERATIONS_ATTACH=Dynamics 365 Project Operations Attach
DYN365_RETAIL=Dynamics 365 Commerce
DYN365_SALES_PREMIUM=Dynamics 365 Sales Premium
DYN365_SCM=Dynamics 365 for Supply Chain Management
DYN365_SCM_ATTACH=Dynamics 365 for Supply Chain Management Attach to Qualifying Dynamics 365 Base Offer
DYN365_TEAM_MEMBERS=Dynamics 365 Team Members
Dynamics_365_for_Operations=Dynamics 365 UNF OPS Plan ENT Edition
Dynamics_365_for_Operations_Devices=Dynamics 365 Operations - Device
FLOW_BUSINESS_PROCESS=Power Automate per flow plan
FLOW_FREE=Microsoft Power Automate Free
FLOW_P2=Microsoft Power Automate Plan 2
FLOW_PER_USER=Power Automate per user plan
FLOW_PER_USER_DEPT=Power Automate per user plan dept
Power_Automate_per_process=Power Automate Process
Power_Virtual_Agents=Microsoft Copilot Studio
POWERAPPS_DEV=Microsoft PowerApps for Developer
POWERAPPS_INDIVIDUAL_USER=Power Apps and Logic Flows
POWERAPPS_PER_APP=Power Apps per app Plan
POWERAPPS_PER_APP_IW=Power Apps per app baseline access
POWERAPPS_PER_APP_NEW=Power Apps per app Plan (1 app or portal)
POWERAPPS_PER_USER=Power Apps Premium
POWERAPPS_PER_USER_BD_ONLY=Power Apps Per User BD Only
POWERAPPS_PER_USER_ISVEMB=Power Apps Premium embedded
POWERAUTOMATE_ATTENDED_RPA=Power Automate Premium
POWERAUTOMATE_UNATTENDED_RPA=Power Automate unattended RPA add-on
POWERFLOW_P2=Microsoft Power Apps Plan 2 (Qualified Offer)
VIRTUAL_AGENT_USL=Microsoft Copilot Studio User License
"@ -split '\r?\n')) {
    $pair = $line.Split('=', 2)
    $script:LicenseNames[$pair[0]] = $pair[1]
}
$script:BusinessLicensePattern = '(?i)dyn365|d365|dynamics|\Acrm|\Acds_|powerapps|power_|powerauto|powerflow|\Aflow_|virtual_agent|ccibots|madeira|ax7|dataverse|buscentral'
$script:SoonDays = 60
function Format-Day {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $date = ConvertTo-UtcDate -Value $Value
    return $date ? $date.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) : ''
}

function Get-LicenseName {
    <#
    .SYNOPSIS
        The product name of a license, or its part number if Microsoft's table has no name for it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$PartNumber)
    if ($script:LicenseNames.ContainsKey($PartNumber)) { return $script:LicenseNames[$PartNumber] }
    return $PartNumber.Replace('_', ' ').Trim()
}

function Get-D365TenantLicense {
    <#
    .SYNOPSIS
        The Dynamics 365 and Power Platform licenses of the tenant: bought, used, expired and the next date of each subscription.
    .DESCRIPTION
        https://learn.microsoft.com/graph/api/resources/licenseunitsdetail and
        https://learn.microsoft.com/graph/api/resources/companysubscription
        NextDate is when a subscription goes to its next state if it isn't renewed. The service doesn't say whether it renews
        by itself. With All, also shows the licenses of other products, such as Microsoft 365.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [switch]$All)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; Rows = @(); OtherLicenses = $null; Findings = $null; NotRead = $notRead }
    try {
        $licenses = Invoke-D365TenantRead -Config $Config -Read Licenses
        $result.ReadAs = $licenses.ReadAs
        if (-not $licenses.Complete) { $notRead.Add("Licenses (a part): $($licenses.Note)") }
        $subscriptions = Read-Part -Name 'Dates of the subscriptions' -NotRead $notRead -Read { Invoke-D365TenantRead -Config $Config -Read Subscriptions }
        $soon = [DateTimeOffset]::UtcNow.AddDays($script:SoonDays)
        $rows = @(foreach ($item in $licenses.Items) {
                $part = Get-SafeText -Text ([string](Get-PropertyValue $item 'skuPartNumber' ''))
                $units = Get-PropertyValue $item 'prepaidUnits'
                if (-not $part -or $units -isnot [System.Collections.IDictionary]) {
                    $notRead.Add('A license without a part number or without numbers was left out.')
                    continue
                }
                $active = [long](Get-PropertyValue $units 'enabled' 0)
                $grace = [long](Get-PropertyValue $units 'warning' 0)
                $suspended = [long](Get-PropertyValue $units 'suspended' 0)
                $locked = [long](Get-PropertyValue $units 'lockedOut' 0)
                $used = [long](Get-PropertyValue $item 'consumedUnits' 0)
                $isPerUser = [string](Get-PropertyValue $item 'appliesTo' '') -ne 'Company'
                $findings = [System.Collections.Generic.List[string]]::new()
                $dates = 'not read'
                if ($subscriptions) {
                    $id = [string](Get-PropertyValue $item 'skuId' '')
                    $own = @($subscriptions.Items | Where-Object { [string](Get-PropertyValue $_ 'skuId' '') -eq $id } | Sort-Object -Property { Format-Day (Get-PropertyValue $_ 'nextLifecycleDateTime') })
                    $dates = $own.Count -eq 0 ? 'no subscription in the list' : (@($own | ForEach-Object {
                                $day = Format-Day (Get-PropertyValue $_ 'nextLifecycleDateTime')
                                "$(Get-PropertyValue $_ 'totalLicenses' '?') $(Get-SafeText -Text ([string](Get-PropertyValue $_ 'status' '')) -MaxLength 20)" +
                                ((Get-PropertyValue $_ 'isTrial' $false) -eq $true ? ' (trial)' : '') + ($day ? ", next date $day" : ', no date') }) -join '; ')
                    foreach ($subscription in $own) {
                        $next = ConvertTo-UtcDate -Value (Get-PropertyValue $subscription 'nextLifecycleDateTime')
                        if ([string](Get-PropertyValue $subscription 'status' '') -eq 'Enabled' -and $next -and $next -le $soon) {
                            $findings.Add("$(Get-PropertyValue $subscription 'totalLicenses' '?') licenses reach the end of their term on $(Format-Day $next). The service doesn't say whether they renew.")
                        }
                    }
                }
                if ($grace -gt 0) { $findings.Add("$grace licenses expired. They still work for a limited time.") }
                if ($suspended -gt 0) { $findings.Add("$suspended licenses are suspended and can't be used.") }
                if ($locked -gt 0) { $findings.Add("$locked licenses are canceled.") }
                if ($isPerUser -and $used -gt $active + $grace) { $findings.Add("$($used - $active - $grace) more licenses are assigned than are active.") }
                [pscustomobject][ordered]@{
                    License = Get-LicenseName -PartNumber $part; PartNumber = $part
                    Active = $active; Expired = $grace; Suspended = $suspended; Canceled = $locked
                    Used = $isPerUser ? $used : 'not assigned to people'; Free = $isPerUser ? $active + $grace - $used : 'not assigned to people'
                    Subscriptions = $dates; Finding = $findings -join ' '
                    IsBusiness = $script:LicenseNames.ContainsKey($part) -or $part -match $script:BusinessLicensePattern
                }
            })
        $shown = @($rows | Where-Object { $All -or $_.IsBusiness })
        $result.OtherLicenses = $rows.Count - $shown.Count
        $result.Findings = @($shown | Where-Object Finding).Count
        $result.Rows = @($shown | Sort-Object -Property License | Select-Object -ExcludeProperty IsBusiness -Property *)
        if ($notRead.Count -gt 0) { $result.Status = 'incomplete' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    }
    return [pscustomobject]$result
}

function ConvertTo-CapacityRow {
    <#
    .SYNOPSIS
        The storage of the tenant in GB: one row for each kind, from an answer of licensing/tenantCapacity.
    .DESCRIPTION
        https://learn.microsoft.com/rest/api/power-platform/licensing/tenant-capacity-details/get-tenant-capacity-details
        Free is the total minus the actual use of this kind alone. Microsoft checks a new environment or a copy in this way,
        without the storage that one kind borrows from another.
        The report can have no total for F&O, and Microsoft counts F&O and Dataverse storage as one pool:
        https://learn.microsoft.com/power-platform/admin/capacity-storage#dataverse-page-in-licenses
        Then free isn't known, which is no shortage, and the status of the row says nothing: the message of the service does.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items)
    $names = @{ Database = 'Dataverse database'; File = 'Dataverse files'; Log = 'Dataverse log'; FinOpsDatabase = 'F&O database'; FinOpsFile = 'F&O files' }
    foreach ($item in $Items) {
        $kind = [string](Get-PropertyValue $item 'capacityType' '')
        if ([string](Get-PropertyValue $item 'capacityUnits' '') -ne 'MB' -or -not $names.ContainsKey($kind)) { continue }
        $total = Get-PropertyValue $item 'totalCapacity'
        $used = Get-PropertyValue (Get-PropertyValue $item 'consumption') 'actual'
        $isKnown = $null -ne $total -and $null -ne $used
        $hasNoTotal = $kind -like 'FinOps*' -and $null -ne $total -and [double]$total -le 0
        $status = Get-SafeText -Text ([string](Get-PropertyValue $item 'status' '')) -MaxLength 40
        [pscustomobject][ordered]@{
            Kind = $names[$kind]; CapacityType = $kind
            TotalGB = $hasNoTotal ? 'none in the report' : ($null -ne $total ? [Math]::Round([double]$total / 1024, 2) : 'not in the answer')
            UsedGB = $null -ne $used ? [Math]::Round([double]$used / 1024, 2) : 'not in the answer'
            FreeGB = $hasNoTotal ? 'not known' : ($isKnown ? [Math]::Round(([double]$total - [double]$used) / 1024, 2) : 'unknown')
            ServiceStatus = $hasNoTotal ? "$status (says nothing without a total: see the message of the service)" : $status
            UpdatedOn = Format-Day (Get-PropertyValue (Get-PropertyValue $item 'consumption') 'actualUpdatedOn')
        }
    }
}

function Get-EnvironmentStorage {
    # Storage of each environment in GB, the largest first. https://learn.microsoft.com/power-platform/admin/list-environments
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    $read = Invoke-D365TenantRead -Config $Config -Read EnvironmentStorage
    $rows = foreach ($item in $read.Items) {
        $properties = Get-PropertyValue $item 'properties'
        $capacity = Get-PropertyValue $properties 'capacity'
        $values = @{}
        foreach ($entry in @($capacity | Where-Object { $_ })) { $values[[string](Get-PropertyValue $entry 'capacityType' '')] = Get-PropertyValue $entry 'actualConsumption' }
        $size = { param($Kind) $null -eq $capacity ? 'not in the answer' : ($null -eq $values[$Kind] ? 0 : [Math]::Round([double]$values[$Kind] / 1024, 2)) }
        [pscustomobject][ordered]@{
            Environment = Get-SafeText -Text ([string](Get-PropertyValue $properties 'displayName' '')); Type = Get-SafeText -Text ([string](Get-PropertyValue $properties 'environmentSku' '')) -MaxLength 40
            DatabaseGB = & $size 'Database'; FilesGB = & $size 'File'; LogGB = & $size 'Log'; FnoDatabaseGB = & $size 'FinOpsDatabase'; FnoFilesGB = & $size 'FinOpsFile'
            Id = Get-SafeText -Text ([string](Get-PropertyValue $item 'name' ''))
        }
    }
    return [pscustomobject]@{
        Complete = $read.Complete; Note = $read.Note; ReadAs = $read.ReadAs
        Rows = @($rows | Sort-Object -Descending -Property { $sum = 0; foreach ($name in 'DatabaseGB', 'FilesGB', 'LogGB', 'FnoDatabaseGB', 'FnoFilesGB') { if ($_.$name -is [ValueType]) { $sum += $_.$name } }; $sum })
    }
}

function Get-D365TenantCapacity {
    <#
    .SYNOPSIS
        The Dataverse and F&O storage of the tenant, and which environments use it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $first = @{ Status = 'failed' }
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; Model = ''; Message = ''; Rows = @(); Environments = @(); NotRead = $notRead }
    $session = $null
    try {
        $session = New-D365AdminSession -Config $Config -Service PowerPlatform
        $result.ReadAs = $session.ReadAs
        $capacity = Read-Part -Name 'Storage of the tenant' -NotRead $notRead -First $first -Read { Invoke-D365AdminRead -Session $session -Read Capacity }
        if ($capacity) {
            $result.Model = Get-SafeText -Text ([string](Get-PropertyValue $capacity.Answer 'licenseModelType' '')) -MaxLength 40
            $summary = Get-PropertyValue $capacity.Answer 'capacitySummary'
            $result.Message = Get-SafeText -Text (@('statusMessage', 'finOpsStatusMessage' | ForEach-Object { [string](Get-PropertyValue $summary $_ '') } | Where-Object { $_ }) -join ' ') -MaxLength 400
            $result.Rows = @(ConvertTo-CapacityRow -Items $capacity.Items)
            $legacy = Get-PropertyValue $capacity.Answer 'legacyModelCapacity'
            if ($result.Model -eq 'Legacy' -and $legacy) {
                $total = [double](Get-PropertyValue $legacy 'totalCapacity' 0)
                $used = [double](Get-PropertyValue $legacy 'totalConsumption' 0)
                $result.Rows = @([pscustomobject][ordered]@{
                        Kind = 'Dataverse (older model, all kinds together)'; CapacityType = 'Legacy'; TotalGB = [Math]::Round($total / 1024, 2); UsedGB = [Math]::Round($used / 1024, 2)
                        FreeGB = [Math]::Round(($total - $used) / 1024, 2); ServiceStatus = ''; UpdatedOn = '' }) + $result.Rows
            }
            if ($result.Rows.Count -eq 0) { $notRead.Add('Storage of the tenant: the answer has no storage in MB.') }
        }
        $environments = Read-Part -Name 'Storage of each environment' -NotRead $notRead -First $first -Read { Get-EnvironmentStorage -Config $Config }
        if ($environments) { $result.Environments = $environments.Rows }
        if ($notRead.Count -gt 0) { $result.Status = $capacity -or $environments ? 'incomplete' : $first.Status }
        if ($result.Status -notin 'ok', 'incomplete') { $result.Note = 'Nothing was read. The reasons are in NotRead.' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    } finally { if ($session) { Remove-D365AdminSession -Session $session } }
    return [pscustomobject]$result
}

function Get-D365BcQuota {
    <#
    .SYNOPSIS
        Business Central: how many production and sandbox environments and how much storage are allowed and used.
    .DESCRIPTION
        https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/administration-center-api_environments#get-allowed-quotas
        Over the quota, Business Central doesn't create, copy or restore an environment. Existing ones keep working. Deleted
        environments that can still be recovered are counted apart: Microsoft doesn't say whether they use the quota.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    $notRead = [System.Collections.Generic.List[string]]::new()
    $first = @{ Status = 'failed' }
    $result = [ordered]@{
        Status = 'ok'; Note = ''; ReadAs = ''; Production = 'not read'; Sandbox = 'not read'; Deleted = 'not read'
        StorageAllowedGB = 'not read'; StorageUsedGB = 'not read'; Finding = ''; Rows = @(); NotRead = $notRead
    }
    $session = $null
    try {
        $session = New-D365AdminSession -Config $Config -Service BusinessCentral
        $result.ReadAs = $session.ReadAs
        $quota = Read-Part -Name 'Quota' -NotRead $notRead -First $first -Read { Invoke-D365AdminRead -Session $session -Read BusinessCentralQuota }
        $list = Read-Part -Name 'Environments' -NotRead $notRead -First $first -Read { Invoke-D365AdminRead -Session $session -Read BusinessCentral }
        $storage = Read-Part -Name 'Storage' -NotRead $notRead -First $first -Read { Invoke-D365TenantRead -Config $Config -Read BusinessCentralStorage }
        $toGB = { param($Kilobytes) [Math]::Round([double]$Kilobytes / 1048576, 2) }
        $sizes = @{}
        if ($storage) {
            foreach ($item in $storage.Items) { $sizes[[string](Get-PropertyValue $item 'environmentName' '')] = [double](Get-PropertyValue $item 'databaseStorageInKilobytes' -1) }
            # -1 is an error of the service, not a size.
            $known = @($sizes.get_Values() | Where-Object { $_ -ge 0 })
            $sum = & $toGB (($known | Measure-Object -Sum).Sum ?? 0)
            $result.StorageUsedGB = $known.Count -eq $sizes.Count -and $storage.Complete ? $sum : "at least $sum"
        }
        $findings = [System.Collections.Generic.List[string]]::new()
        $allowed = $quota ? (Get-PropertyValue $quota.Answer 'environmentsCount') : $null
        $total = $quota ? (Get-PropertyValue (Get-PropertyValue $quota.Answer 'storageInKilobytes') 'total') : $null
        if ($null -ne $total) {
            $result.StorageAllowedGB = & $toGB $total
            if ($result.StorageUsedGB -is [ValueType] -and $result.StorageUsedGB -gt $result.StorageAllowedGB) { $findings.Add('More storage is used than allowed: no environment can be created, copied or restored.') }
        }
        if ($list) {
            $result.Rows = @($list.Items | ForEach-Object {
                    $name = Get-SafeText -Text ([string](Get-PropertyValue $_ 'name' '')) -MaxLength 40
                    $version = Get-PropertyValue $_ 'versionDetails'
                    [pscustomobject][ordered]@{
                        Environment = $name; Type = Get-SafeText -Text ([string](Get-PropertyValue $_ 'type' '')) -MaxLength 20
                        State = Get-SafeText -Text ([string](Get-PropertyValue $_ 'status' '')) -MaxLength 40
                        Version = Get-SafeText -Text ([string](Get-PropertyValue $version 'version' (Get-PropertyValue $_ 'applicationVersion' ''))) -MaxLength 40
                        Country = Get-SafeText -Text ([string](Get-PropertyValue $_ 'countryCode' '')) -MaxLength 10
                        StorageGB = -not $storage -or -not $sizes.ContainsKey($name) -or $sizes[$name] -lt 0 ? 'not read' : (& $toGB $sizes[$name])
                        InConfig = @($Config.Environments | Where-Object BcEnvironment -EQ $name | ForEach-Object Name) -join ', '
                        DeletedForeverOn = Format-Day (Get-PropertyValue $_ 'HardDeletePendingOn' (Get-PropertyValue $_ 'hardDeletePendingOn'))
                    }
                } | Sort-Object -Property Type, Environment)
            $isDeleted = { $_.State -like 'SoftDelet*' }
            $result.Deleted = @($result.Rows | Where-Object $isDeleted).Count
            foreach ($type in 'Production', 'Sandbox') {
                $used = @($result.Rows | Where-Object { $_.Type -eq $type -and -not (& $isDeleted) }).Count
                $limit = Get-PropertyValue $allowed $type.ToLowerInvariant()
                $result[$type] = $null -eq $limit ? "$used used, the limit was not read" : "$used of $limit used"
                if ($null -ne $limit -and $list.Complete -and $used -ge [long]$limit) { $findings.Add("No free $($type.ToLowerInvariant()) environment.") }
            }
        } elseif ($allowed) {
            foreach ($type in 'Production', 'Sandbox') { $result[$type] = "$(Get-PropertyValue $allowed $type.ToLowerInvariant() '?') allowed, the used ones were not read" }
        }
        $result.Finding = $findings -join ' '
        if ($notRead.Count -gt 0) { $result.Status = $quota -or $list ? 'incomplete' : $first.Status }
        if ($result.Status -notin 'ok', 'incomplete') { $result.Note = 'Nothing was read. The reasons are in NotRead.' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    } finally { if ($session) { Remove-D365AdminSession -Session $session } }
    return [pscustomobject]$result
}

function ConvertTo-LicenseRow {
    <#
    .SYNOPSIS
        The rows that Get-D365License.ps1 shows: a summary, and then the licenses, the storage or the environments.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Result, [Parameter(Mandatory)][string]$Show, [Parameter(Mandatory)][string]$Project, [Parameter(Mandatory)][int]$Top)
    $isRead = $Result.Status -in 'ok', 'incomplete'
    $summary = [ordered]@{
        Project = $Project; Show = $Show; ReadAs = $Result.ReadAs; ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz')
        Status = $Result.Status; Note = $Result.Note; NotRead = $Result.NotRead -join "`n"
    }
    $rows = @($Result.Rows)
    switch ($Show) {
        'Licenses' {
            $summary.Licenses = $isRead ? $rows.Count : 'not read'
            $summary.WithFinding = $isRead ? $Result.Findings : 'not read'
            $summary.OtherLicensesNotShown = $isRead ? $Result.OtherLicenses : 'not read'
        }
        'Storage' {
            $summary.StorageModel = $Result.Model
            $summary.Message = $Result.Message
            $summary.Environments = @($Result.Environments).Count -gt 0 ? "$([Math]::Min(@($Result.Environments).Count, $Top)) of $(@($Result.Environments).Count), the largest first" : 'none or not read'
            $rows += @($Result.Environments | Select-Object -First $Top)
        }
        'BusinessCentral' {
            foreach ($name in 'Production', 'Sandbox', 'Deleted', 'StorageUsedGB', 'StorageAllowedGB', 'Finding') { $summary[$name] = $Result.$name }
        }
    }
    [pscustomobject]$summary
    if ($isRead) { $rows }
}

Export-ModuleMember -Function 'ConvertTo-CapacityRow', 'ConvertTo-LicenseRow', 'Get-D365BcQuota', 'Get-D365TenantCapacity', 'Get-D365TenantLicense', 'Get-EnvironmentStorage', 'Get-LicenseName'
