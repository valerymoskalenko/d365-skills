#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo', 'TenantLicense') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $skus = 'graph.microsoft.com/v1.0/subscribedSkus'
    $subscriptions = 'graph.microsoft.com/v1.0/directory/subscriptions'
    $capacity = 'api.powerplatform.com/licensing/tenantCapacity'
    $storage = 'api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments'
    $bc = 'api.businesscentral.dynamics.com/admin/v2.29'

    function Set-TestService {
        param([hashtable]$Answers)
        $global:LicenseTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:LicenseTestAnswers = $Answers
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            if ($Method -ne 'GET' -or $Body) { throw "not a read: $Method $Uri" }
            $global:LicenseTestUris.Add($Uri)
            $headers = @{ 'Content-Type' = @('application/json') }
            $path = "$($Uri.Host)$($Uri.AbsolutePath)"
            $answer = $global:LicenseTestAnswers.ContainsKey($path) ? $global:LicenseTestAnswers[$path] : 404
            if ($answer -is [int]) { return [pscustomobject]@{ StatusCode = $answer; Headers = $headers; Content = '{"error":{"message":"fake"}}' } }
            return [pscustomobject]@{ StatusCode = 200; Headers = $headers; Content = (ConvertTo-Json -InputObject $answer -Depth 12 -Compress) }
        }
    }
    function New-License {
        param([string]$Part, [int]$Enabled, [int]$Used, [int]$Warning = 0, [int]$Suspended = 0, [string]$Id = $Part, [string]$AppliesTo = 'User')
        return @{ skuPartNumber = $Part; skuId = $Id; consumedUnits = $Used; appliesTo = $AppliesTo; prepaidUnits = @{ enabled = $Enabled; warning = $Warning; suspended = $Suspended; lockedOut = 0 } }
    }
}

AfterAll { Remove-Variable -Name LicenseTestUris, LicenseTestAnswers -Scope Global -ErrorAction SilentlyContinue }

Describe 'Get-D365TenantLicense' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $soon = [DateTimeOffset]::UtcNow.AddDays(20)
        $service = @{
            $skus          = @{ value = @(
                    New-License 'DYN365_FINANCE' 25 14
                    New-License 'DYN365_BUSCENTRAL_ESSENTIAL' 0 5 -Warning 5
                    New-License 'Dynamics_365_Contoso_Partner_Sandbox' 5 7
                    New-License 'CDS_DB_CAPACITY' 10 0 -AppliesTo 'Company'
                    New-License 'ENTERPRISEPACK' 100 90) }
            $subscriptions = @{ value = @(
                    @{ skuId = 'DYN365_FINANCE'; status = 'Enabled'; totalLicenses = 20; nextLifecycleDateTime = '2099-03-01T00:00:00Z'; isTrial = $false }
                    @{ skuId = 'DYN365_FINANCE'; status = 'Enabled'; totalLicenses = 5; nextLifecycleDateTime = $soon.ToString('o'); isTrial = $true }
                    @{ skuId = 'DYN365_BUSCENTRAL_ESSENTIAL'; status = 'Warning'; totalLicenses = 5; nextLifecycleDateTime = '2099-01-30T00:00:00Z' }) }
        }
    }

    It 'shows names that people know, bought, used and the next date of each subscription' {
        Set-TestService $service
        $result = Get-D365TenantLicense -Config $config
        $result.Status | Should -Be 'ok'
        $result.ReadAs | Should -Be 'service (d365-service@contoso.com)'
        $finance = $result.Rows | Where-Object PartNumber -eq 'DYN365_FINANCE'
        $finance.License | Should -Be 'Dynamics 365 Finance'
        $finance.Active | Should -Be 25
        $finance.Free | Should -Be 11
        $finance.Subscriptions | Should -Be "5 Enabled (trial), next date $($soon.ToString('yyyy-MM-dd')); 20 Enabled, next date 2099-03-01"
        $finance.Finding | Should -BeLike "5 licenses reach the end of their term on $($soon.ToString('yyyy-MM-dd')). The service doesn't say whether they renew."
        $result.OtherLicenses | Should -Be 1
        $result.Rows.PartNumber | Should -Not -Contain 'ENTERPRISEPACK'
        (Get-D365TenantLicense -Config $config -All).Rows.PartNumber | Should -Contain 'ENTERPRISEPACK'
    }

    It 'knows expired, too many assigned and company licenses, and never invents a name' {
        Set-TestService $service
        $rows = (Get-D365TenantLicense -Config $config).Rows
        $essential = $rows | Where-Object PartNumber -eq 'DYN365_BUSCENTRAL_ESSENTIAL'
        $essential.Expired | Should -Be 5
        $essential.Free | Should -Be 0
        $essential.Finding | Should -BeLike '5 licenses expired. They still work*'
        $sandbox = $rows | Where-Object PartNumber -eq 'Dynamics_365_Contoso_Partner_Sandbox'
        $sandbox.License | Should -Be 'Dynamics 365 Contoso Partner Sandbox'
        $sandbox.Finding | Should -Be '2 more licenses are assigned than are active.'
        $sandbox.Subscriptions | Should -Be 'no subscription in the list'
        ($rows | Where-Object PartNumber -eq 'CDS_DB_CAPACITY').Used | Should -Be 'not assigned to people'
    }

    It 'still shows the licenses when the dates can not be read' {
        $service[$subscriptions] = 403
        Set-TestService $service
        $result = Get-D365TenantLicense -Config $config
        $result.Status | Should -Be 'incomplete'
        ($result.Rows | Where-Object PartNumber -eq 'DYN365_FINANCE').Subscriptions | Should -Be 'not read'
        $result.NotRead[0] | Should -BeLike 'Dates of the subscriptions:*403*'
    }

    It 'gives <Status> for HTTP <Code>, without rows' -ForEach @(@{ Code = 403; Status = 'access-denied' }, @{ Code = 401; Status = 'sign-in-required' }, @{ Code = 429; Status = 'failed' }) {
        Set-TestService @{ $skus = $Code }
        $result = Get-D365TenantLicense -Config $config
        $result.Status | Should -Be $Status
        $result.Rows.Count | Should -Be 0
        $result.OtherLicenses | Should -BeNullOrEmpty
    }

    It 'says ok for a tenant without Dynamics 365 licenses' {
        Set-TestService @{ $skus = @{ value = @() }; $subscriptions = @{ value = @() } }
        $result = Get-D365TenantLicense -Config $config
        $result.Status | Should -Be 'ok'
        $result.Rows.Count | Should -Be 0
        $result.OtherLicenses | Should -Be 0
    }

    It 'reads only these two addresses' {
        Set-TestService $service
        $null = Get-D365TenantLicense -Config $config
        $global:LicenseTestUris.AbsoluteUri | Should -Be @("https://$skus", "https://$subscriptions")
    }
}

Describe 'Get-D365TenantCapacity' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $service = @{
            $capacity = @{ licenseModelType = 'StorageDriven'; capacitySummary = @{ statusMessage = 'Database is nearly full.' }; tenantCapacities = @(
                    @{ capacityType = 'Database'; capacityUnits = 'MB'; totalCapacity = 20480; status = 'Available'; consumption = @{ actual = 15360; actualUpdatedOn = '2026-01-12T00:00:00Z' } }
                    @{ capacityType = 'FinOpsDatabase'; capacityUnits = 'MB'; totalCapacity = 0; status = 'NotAvailable'; consumption = @{ actual = 2048 } }
                    @{ capacityType = 'ApiCallCount'; capacityUnits = 'Unit'; totalCapacity = 5 }) }
            $storage  = @{ value = @(
                    @{ name = 'a'; properties = @{ displayName = 'Contoso DEV'; environmentSku = 'Sandbox'; capacity = @(@{ capacityType = 'Database'; actualConsumption = 1024 }) } }
                    @{ name = 'b'; properties = @{ displayName = 'Contoso PROD'; environmentSku = 'Production'; capacity = @(@{ capacityType = 'Database'; actualConsumption = 10240 }, @{ capacityType = 'File'; actualConsumption = 512 }) } }
                    @{ name = 'c'; properties = @{ displayName = 'Old'; environmentSku = 'Trial' } }) }
        }
    }

    It 'shows total, used and free in GB, and the largest environments first' {
        Set-TestService $service
        $result = Get-D365TenantCapacity -Config $config
        $result.Status | Should -Be 'ok'
        $result.Rows.Kind | Should -Be @('Dataverse database', 'F&O database')
        $result.Rows[0].FreeGB | Should -Be 5
        # The report has no total for F&O: that is no shortage, and the status of the row says nothing.
        $result.Rows[1].UsedGB | Should -Be 2
        $result.Rows[1].TotalGB | Should -Be 'none in the report'
        $result.Rows[1].FreeGB | Should -Be 'not known'
        $result.Rows[1].ServiceStatus | Should -BeLike 'NotAvailable (*says nothing*'
        $result.Message | Should -Be 'Database is nearly full.'
        $result.Environments[0].Environment | Should -Be 'Contoso PROD'
        $result.Environments[0].DatabaseGB | Should -Be 10
        $result.Environments[0].LogGB | Should -Be 0
        $result.Environments[2].DatabaseGB | Should -Be 'not in the answer'
        ($global:LicenseTestUris | Where-Object Host -eq 'api.bap.microsoft.com').Query | Should -Be '?api-version=2020-10-01&$expand=properties.capacity'
    }

    It 'shows one total in the older model' {
        $service[$capacity].licenseModelType = 'Legacy'
        $service[$capacity].legacyModelCapacity = @{ capacityUnits = 'MB'; totalCapacity = 10240; totalConsumption = 4096 }
        Set-TestService $service
        $result = Get-D365TenantCapacity -Config $config
        $result.Rows[0].CapacityType | Should -Be 'Legacy'
        $result.Rows[0].FreeGB | Should -Be 6
    }

    It 'keeps the part that was read, and shows why the other is missing' {
        $service[$capacity] = 403
        Set-TestService $service
        $result = Get-D365TenantCapacity -Config $config
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Count | Should -Be 0
        $result.Environments.Count | Should -Be 3
        $result.NotRead[0] | Should -BeLike 'Storage of the tenant:*403*'
    }

    It 'shows the real status when nothing was read' {
        Set-TestService @{ $capacity = 403; $storage = 403 }
        $result = Get-D365TenantCapacity -Config $config
        $result.Status | Should -Be 'access-denied'
        $result.NotRead.Count | Should -Be 2
    }
}

Describe 'Get-D365BcQuota' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $service = @{
            "$bc/environments/quotas"                       = @{ environmentsCount = @{ production = 1; sandbox = 3 }; storageInKilobytes = @{ default = 83886080; total = 104857600 } }
            "$bc/environments/usedstorage"                  = @{ value = @(@{ environmentName = 'Production'; databaseStorageInKilobytes = 20971520 }, @{ environmentName = 'UAT'; databaseStorageInKilobytes = 1048576 }) }
            "$bc/applications/BusinessCentral/environments" = @{ value = @(
                    @{ name = 'Production'; type = 'Production'; status = 'Active'; countryCode = 'US'; versionDetails = @{ version = '27.2' }; appInsightsKey = 'InstrumentationKey=fake' }
                    @{ name = 'UAT'; type = 'Sandbox'; status = 'Active'; versionDetails = @{ version = '27.2' } }
                    @{ name = 'OLD'; type = 'Sandbox'; status = 'SoftDeleted'; HardDeletePendingOn = '2026-02-01T00:00:00Z' }) }
        }
    }

    It 'shows used and allowed environments and storage, and deleted ones apart' {
        Set-TestService $service
        $result = Get-D365BcQuota -Config $config
        $result.NotRead | Should -Be @()
        $result.Production | Should -Be '1 of 1 used'
        $result.Sandbox | Should -Be '1 of 3 used'
        $result.Deleted | Should -Be 1
        $result.StorageAllowedGB | Should -Be 100
        $result.StorageUsedGB | Should -Be 21
        $result.Finding | Should -Be 'No free production environment.'
        ($result.Rows | Where-Object Environment -eq 'UAT').InConfig | Should -Be 'BC UAT'
        ($result.Rows | Where-Object Environment -eq 'OLD').DeletedForeverOn | Should -Be '2026-02-01'
        ($result.Rows | Where-Object Environment -eq 'OLD').StorageGB | Should -Be 'not read'
        ($result | ConvertTo-Json -Depth 6) | Should -Not -Match 'fake'
    }

    It 'never counts a storage error as 0' {
        $service["$bc/environments/usedstorage"].value[1].databaseStorageInKilobytes = -1
        Set-TestService $service
        $result = Get-D365BcQuota -Config $config
        $result.StorageUsedGB | Should -Be 'at least 20'
        ($result.Rows | Where-Object Environment -eq 'UAT').StorageGB | Should -Be 'not read'
    }

    It 'says what was not read: <Case>' -ForEach @(
        @{ Case = 'the quota'; Path = 'environments/quotas'; Sandbox = '1 used, the limit was not read' }
        @{ Case = 'the environments'; Path = 'applications/BusinessCentral/environments'; Sandbox = '3 allowed, the used ones were not read' }
    ) {
        $service["$bc/$Path"] = 403
        Set-TestService $service
        $result = Get-D365BcQuota -Config $config
        $result.Status | Should -Be 'incomplete'
        $result.Sandbox | Should -Be $Sandbox
        $result.Finding | Should -BeNullOrEmpty
        $result.NotRead[0] | Should -BeLike '*Business Central Administrator*'
    }

    It 'shows access-denied when nothing could be read' {
        Set-TestService @{ "$bc/environments/quotas" = 403; "$bc/applications/BusinessCentral/environments" = 403; "$bc/environments/usedstorage" = 403 }
        $result = Get-D365BcQuota -Config $config
        $result.Status | Should -Be 'access-denied'
        $result.Sandbox | Should -Be 'not read'
    }

    It 'says ok for a tenant without environments' {
        $service["$bc/applications/BusinessCentral/environments"] = @{ value = @() }
        $service["$bc/environments/usedstorage"] = @{ value = @() }
        Set-TestService $service
        $result = Get-D365BcQuota -Config $config
        $result.Status | Should -Be 'ok'
        $result.Sandbox | Should -Be '0 of 3 used'
        $result.StorageUsedGB | Should -Be 0
    }
}

Describe 'ConvertTo-LicenseRow' {
    It 'shows a summary and the rows, and "not read" instead of 0 after an error' {
        $config = Get-D365ProjectConfig -Path $templatePath
        Set-TestService @{ $skus = @{ value = @(New-License 'DYN365_FINANCE' 25 14) }; $subscriptions = @{ value = @() } }
        $rows = @(ConvertTo-LicenseRow -Result (Get-D365TenantLicense -Config $config) -Show Licenses -Project 'Contoso' -Top 20)
        $rows[0].Licenses | Should -Be 1
        $rows[1].License | Should -Be 'Dynamics 365 Finance'
        Set-TestService @{ $skus = 403 }
        $rows = @(ConvertTo-LicenseRow -Result (Get-D365TenantLicense -Config $config) -Show Licenses -Project 'Contoso' -Top 20)
        $rows.Count | Should -Be 1
        $rows[0].Licenses | Should -Be 'not read'
        $rows[0].OtherLicensesNotShown | Should -Be 'not read'
    }

    It 'shows the storage of the tenant and then the largest environments' {
        $config = Get-D365ProjectConfig -Path $templatePath
        Set-TestService @{
            $capacity = @{ tenantCapacities = @(@{ capacityType = 'Database'; capacityUnits = 'MB'; totalCapacity = 20480; consumption = @{ actual = 15360 } }) }
            $storage  = @{ value = @(foreach ($name in 'one', 'two', 'three') { @{ name = $name; properties = @{ displayName = $name; capacity = @(@{ capacityType = 'Database'; actualConsumption = 1024 * $name.Length }) } } }) }
        }
        $rows = @(ConvertTo-LicenseRow -Result (Get-D365TenantCapacity -Config $config) -Show Storage -Project 'Contoso' -Top 1)
        $rows[0].Environments | Should -Be '1 of 3, the largest first'
        $rows[1].FreeGB | Should -Be 5
        $rows[2].Environment | Should -Be 'three'
        $rows.Count | Should -Be 3
    }
}
