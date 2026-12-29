#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'PowerPlatform', 'EnvironmentInfo', 'TenantLicense', 'EnvironmentCheck') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $prodId = '00000000-0000-0000-0000-000000000004'
    $uatId = '00000000-0000-0000-0000-000000000003'
    $api = 'api.powerplatform.com'
    $management = "$api/environmentmanagement"
    $label = '@' + 'OData.Community.Display.V1.FormattedValue'
    $bap = 'api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments'
    $anchor = 'msdyn_FinanceAndOperationsProvisioningAppAnchor'

    function Set-TestService {
        param([hashtable]$Answers, [string[]]$MissingTables = @())
        $global:CheckTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:CheckTestAnswers = $Answers
        $global:CheckTestMissing = $MissingTables
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            if ($Method -ne 'GET' -or $Body) { throw "not a read: $Method $Uri" }
            $global:CheckTestUris.Add($Uri)
            $headers = @{ 'Content-Type' = @('application/json') }
            if ($Uri.AbsolutePath -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match([uri]::UnescapeDataString($Uri.Query), "EntitySetName eq '([^']+)'").Groups[1].Value
                $found = "$($Uri.Host)/$name" -in $global:CheckTestMissing ? @() : @(@{ EntitySetName = $name })
                return [pscustomobject]@{ StatusCode = 200; Headers = $headers; Content = (ConvertTo-Json -InputObject @{ value = $found } -Compress) }
            }
            $path = "$($Uri.Host)$($Uri.AbsolutePath)"
            $key = @($global:CheckTestAnswers.Keys | Where-Object { $_.Contains('?') -and $path -eq $_.Split('?')[0] -and $Uri.Query.Contains($_.Split('?')[1]) }) | Select-Object -First 1
            if (-not $key -and $global:CheckTestAnswers.ContainsKey($path)) { $key = $path }
            $answer = $key ? $global:CheckTestAnswers[$key] : 404
            if ($answer -is [int]) { return [pscustomobject]@{ StatusCode = $answer; Headers = $headers; Content = '{"error":{"message":"fake"}}' } }
            return [pscustomobject]@{ StatusCode = 200; Headers = $headers; Content = (ConvertTo-Json -InputObject $answer -Depth 12 -Compress) }
        }
    }
    function New-Environment {
        param([string]$Id, [string]$Name, [string]$Type, [string]$Address, [hashtable]$Change = @{})
        $answer = @{
            id = $Id; displayName = $Name; type = $Type; state = 'Ready'; protectionLevel = 'Standard'; geo = 'NA'; azureRegion = 'westus'
            adminMode = 'Disabled'; backgroundOperationsState = 'Enabled'; version = '9.2.26121.100'; url = "$Address/"; createdDateTime = '2026-01-10T08:00:00Z'
            finOpsMetadata = @{ id = 'x'; type = 'Internal'; url = $Address.Replace('.crm.', '.operations.') }
        }
        foreach ($key in $Change.Keys) { $answer[$key] = $Change[$key] }
        return $answer
    }
    function Get-PairService {
        # PROD (found by its address) and UAT (found by its ID), both unified.
        $service = @{
            "$management/environments"        = @{ value = @((New-Environment $prodId 'Contoso PROD' 'Production' 'https://contoso.crm.dynamics.com'), (New-Environment $uatId 'Contoso UAT' 'Sandbox' 'https://contoso-uat.crm.dynamics.com')) }
            "$management/environments/$uatId" = New-Environment $uatId 'Contoso UAT' 'Sandbox' 'https://contoso-uat.crm.dynamics.com'
            "$management/environments/$prodId/copyCandidates" = @{ collection = @(@{ environmentId = $uatId }) }
            "$api/licensing/tenantCapacity"   = @{ licenseModelType = 'StorageDriven'; tenantCapacities = @(
                    foreach ($kind in 'Database', 'File', 'Log', 'FinOpsDatabase') { @{ capacityType = $kind; capacityUnits = 'MB'; totalCapacity = 102400; status = 'Available'; consumption = @{ actual = 51200 } } }) }
            $bap                              = @{ value = @(
                    @{ name = $prodId; properties = @{ displayName = 'Contoso PROD'; environmentSku = 'Production'; linkedEnvironmentMetadata = @{ instanceUrl = 'https://contoso.crm.dynamics.com/' }; capacity = @(@{ capacityType = 'Database'; actualConsumption = 30720 }) } }
                    @{ name = $uatId; properties = @{ displayName = 'Contoso UAT'; environmentSku = 'Sandbox'; linkedEnvironmentMetadata = @{ instanceUrl = 'https://contoso-uat.crm.dynamics.com/' }; capacity = @(@{ capacityType = 'Database'; actualConsumption = 5120 }) } }) }
            'graph.microsoft.com/v1.0/me/transitiveMemberOf/microsoft.graph.directoryRole' = @{ value = @(@{ roleTemplateId = '11648597-926c-4cf3-9c36-bcebb0ba8dcc' }) }
            'graph.microsoft.com/v1.0/subscribedSkus' = @{ value = @(@{ skuPartNumber = 'DYN365_FINANCE'; skuId = 'f'; consumedUnits = 4; appliesTo = 'User'; prepaidUnits = @{ enabled = 25 } }) }
            'graph.microsoft.com/v1.0/directory/subscriptions' = @{ value = @() }
            "$management/provisioning/locations" = @{ locationSelectionMode = 'Region'; collection = @(@{ name = 'unitedstates'; canProvisionDatabase = $true }, @{ name = 'europe'; canProvisionDatabase = $true }, @{ name = 'china'; isDisabled = $true }) }
            "$management/provisioning/locations/unitedstates/templates" = @{ collection = @(
                    @{ name = 'D365_FinOps_Finance'; availability = @(@{ environmentSku = 'Sandbox'; isDisabled = $false }, @{ environmentSku = 'Production'; isDisabled = $true; disabledReason = @{ message = 'No license.' } }) }
                    @{ name = 'D365_Sales'; availability = @() }) }
        }
        foreach ($side in @{ Id = $prodId; Host = 'contoso'; Version = '10.0.49.4'; Kind = 'UnifiedProduction'; Sales = '9.0.5.0'; Solution = '1.0.0.5' }, @{ Id = $uatId; Host = 'contoso-uat'; Version = '10.0.49.9'; Kind = 'UnifiedSandbox'; Sales = '9.0.5.0'; Solution = '1.0.0.7' }) {
            $service["$management/environments/$($side.Id)/operations"] = @{ collection = @() }
            $service["$api/appmanagement/environments/$($side.Id)/applicationPackages"] = @{ value = @(
                    @{ uniqueName = $anchor; localizedName = 'F&O Provisioning App'; version = $side.Version; state = 'Installed' }
                    @{ uniqueName = 'msdyn_SalesAnchor'; localizedName = 'Sales'; version = $side.Sales; state = 'Installed' }) }
            $service["$api/dynamics/environments/$($side.Id)/finopsproperties"] = @{ deploymentType = $side.Kind }
            $service["$api/dynamics/environments/$($side.Id)/finopsversions"] = @{ availableVersions = @() }
            $dataverse = "$($side.Host).crm.dynamics.com/api/data/v9.2"
            $service["$dataverse/msprov_getfinopsapplicationdetails"] = @{ applicationversion = '10.0.2790.105'; platformversion = '7.0.8199.63' }
            $service["$dataverse/solutions"] = @{ value = @(
                    @{ uniquename = 'ContosoCore'; friendlyname = 'Contoso Core'; version = $side.Solution; ismanaged = $true; "_publisherid_value$label" = 'Contoso' }
                    @{ uniquename = 'msdyn_x'; friendlyname = 'X'; version = $side.Solution; ismanaged = $true; "_publisherid_value$label" = 'Microsoft Dynamics 365' }) }
            $service["$dataverse/msprov_fnopackages"] = @{ value = @(@{ msprov_name = 'Contoso package'; createdon = "2026-01-1$($side.Host.Length)T10:00:00Z" }) }
            $service["$dataverse/msprov_fnomodules"] = @{ value = @(@{ msprov_name = 'ContosoCore' }) }
        }
        return $service
    }
    function Get-Row { param($Result, [string]$Check) return $Result.Rows | Where-Object Check -EQ $Check }
}

AfterAll { Remove-Variable -Name CheckTestUris, CheckTestAnswers, CheckTestMissing -Scope Global -ErrorAction SilentlyContinue }

Describe 'Get-D365EnvironmentComparison' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $service = Get-PairService
        $prod = 'Contoso PROD (contoso.crm.dynamics.com)'
        $uat = 'Contoso UAT (contoso-uat.crm.dynamics.com)'
    }

    It 'shows only differences, in the columns First and Second, with the full names in the summary and in the difference' {
        Set-TestService $service
        $result = Get-D365EnvironmentComparison -Config $config -Environment 'PROD' -With 'UAT'
        $result.NotRead | Should -Be @()
        $result.Status | Should -Be 'ok'
        $result.First | Should -Be "$prod, Production, 'PROD' in the project"
        $version = $result.Rows | Where-Object Name -eq 'F&O Version'
        $version.First | Should -Be '10.0.49.4'
        $version.Second | Should -Be '10.0.49.9'
        $version.PSObject.Properties.Name | Should -Be @('Part', 'Name', 'First', 'Second', 'Difference')
        $version.Difference | Should -Be "newer in $uat"
        $result.Rows.Name | Should -Not -Contain 'Sales (msdyn_SalesAnchor)'
        ($result.Rows | Where-Object Part -eq 'Solutions').Name | Should -Be @('Contoso Core (ContosoCore)', 'X (msdyn_x)')
        $result.Rows | Where-Object Part -eq 'F&O packages' | Should -BeNullOrEmpty
        $result.Differences | Should -Be $result.Rows.Count
        $result.Same | Should -BeGreaterThan 8
    }

    It 'shows what is only in one environment, and the same values when asked' {
        $service['contoso-uat.crm.dynamics.com/api/data/v9.2/msprov_fnomodules'].value += @{ msprov_name = 'ContosoTest' }
        $service["$api/appmanagement/environments/$uatId/applicationPackages"].value = @(
            @{ uniqueName = $anchor; localizedName = 'F&O Provisioning App'; version = '10.0.49.9'; state = 'Installed' })
        Set-TestService $service
        $result = Get-D365EnvironmentComparison -Config $config -Environment 'PROD' -With 'UAT' -IncludeSame
        ($result.Rows | Where-Object Name -eq 'ContosoTest').Difference | Should -Be "only in $uat"
        $sales = $result.Rows | Where-Object Name -eq 'Sales (msdyn_SalesAnchor)'
        $sales.Difference | Should -Be "only in $prod"
        $sales.Second | Should -Be '-'
        @($result.Rows | Where-Object Difference -eq 'same').Count | Should -Be $result.Same
    }

    It 'never says "only in" for a part that was not read in both environments' {
        $service["$api/appmanagement/environments/$uatId/applicationPackages"] = 403
        $service['contoso.crm.dynamics.com/api/data/v9.2/solutions'].'@odata.nextLink' = 'https://contoso.crm.dynamics.com/api/data/v9.2/solutions?more'
        Set-TestService $service -MissingTables 'contoso-uat.crm.dynamics.com/msprov_fnopackages'
        $result = Get-D365EnvironmentComparison -Config $config -Environment 'PROD' -With 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.NotCompared | Should -Be @('F&O Version', 'Dynamics 365 apps', 'Solutions', 'F&O packages')
        @($result.Rows | Where-Object Difference -like 'only in*').Count | Should -Be 0
        ($result.Rows | Where-Object Name -eq 'F&O Version').Difference | Should -Be 'not compared'
        ($result.NotRead -join "`n") | Should -BeLike "*${uat}: Apps:*"
    }

    It 'shows the builds when the version of a developer environment is known only from its build' {
        $service["$api/appmanagement/environments/$uatId/applicationPackages"].value = @(@{ uniqueName = 'msdyn_SalesAnchor'; localizedName = 'Sales'; version = '9.0.5.0'; state = 'Installed' })
        $service["$api/dynamics/environments/$uatId/finopsproperties"].deploymentType = 'UnifiedDeveloper'
        Set-TestService $service
        $result = Get-D365EnvironmentComparison -Config $config -Environment 'PROD' -With 'UAT' -Part Fno
        $version = $result.Rows | Where-Object Name -EQ 'F&O Version'
        $version.Second | Should -Be '10.0.49 (from the application build)'
        $version.Difference | Should -Be 'not compared'
        $build = $result.Rows | Where-Object Name -EQ 'F&O AppBuild'
        $build.First | Should -Be '10.0.2790.105'
        $build.Second | Should -Be '10.0.2790.105'
        $build.Difference | Should -Be 'same'
        ($result.Rows | Where-Object Name -EQ 'F&O PlatformBuild').Difference | Should -Be 'same'
        ($result.NotRead -join "`n") | Should -Not -BeLike '*Lifecycle Services*'
    }

    It 'reads only what one part needs' {
        Set-TestService $service
        $result = Get-D365EnvironmentComparison -Config $config -Environment 'PROD' -With 'UAT' -Part Settings
        $result.Rows.Name | Should -Be @('Type')
        @($global:CheckTestUris | Where-Object Host -like '*.crm.dynamics.com').Count | Should -Be 0
    }

    It 'gives an error for <Case>' -ForEach @(@{ Case = 'the same name'; With = 'UAT' }, @{ Case = 'a name that is not there'; With = 'QA' }) {
        Set-TestService $service
        $result = Get-D365EnvironmentComparison -Config $config -Environment 'UAT' -With $With
        $result.Status | Should -Be 'config-error'
        $result.Differences | Should -Be 'not read'
        $result.Rows.Count | Should -Be 0
    }
}

Describe 'Get-D365CopyCheck' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $service = Get-PairService
    }

    It 'names the target that is overwritten, and recommends a full copy' {
        Set-TestService $service
        $result = Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Problems | Should -Be 0
        $result.Plan | Should -Be 'Copy Contoso PROD (contoso.crm.dynamics.com) to Contoso UAT (contoso-uat.crm.dynamics.com)'
        (Get-Row $result 'The target is overwritten').Result | Should -Be 'warning'
        (Get-Row $result 'The target is overwritten').Found | Should -BeLike 'Contoso UAT (contoso-uat.crm.dynamics.com), Sandbox*'
        (Get-Row $result 'Kind of copy').Found | Should -Be 'Recommended: Everything, with transactions (a full copy)'
        (Get-Row $result 'Kind of copy').Rule | Should -BeLike '*already set to Yes*Set it to No*'
        (Get-Row $result 'F&O version after the copy').Found | Should -Be 'source 10.0.49.4, target now 10.0.49.9'
        (Get-Row $result 'Size after a full copy').Found | Should -BeLike '*Database 30 instead of 5*'
        (Get-Row $result 'After the copy').Rule | Should -BeLike '*administration mode*'
        $result.Note | Should -BeLike 'Only a check: nothing was created or copied.*'
    }

    It 'finds every rule that is not met when production is the target' {
        $service["$management/environments/$uatId/copyCandidates"] = @{ collection = @() }
        $service["$management/environments/$uatId"].geo = 'EMEA'
        $service["$management/environments/$uatId"].protectionLevel = 'Basic'
        $service["$management/environments/$uatId"].enterprisePolicies = @{ networkInjection = @{ id = 'policy-1' } }
        $service["$api/dynamics/environments/$uatId/finopsproperties"].deploymentType = 'UnifiedDeveloper'
        $service["$management/environments/$prodId/operations"].collection = @(@{ name = 'Backup'; status = 'InProgress'; startTime = [DateTimeOffset]::UtcNow.AddMinutes(-5).ToString('o') })
        Set-TestService $service
        $result = Get-D365CopyCheck -Config $config -Source 'UAT' -Target 'PROD'
        @($result.Rows | Where-Object Result -eq 'problem').Check | Should -Be @('Type of the target', 'Region', 'Managed environments', 'Virtual network'
            'Possible targets in the service', 'F&O from this kind to that kind', 'Operations in Contoso PROD (contoso.crm.dynamics.com)')
        $result.Problems | Should -Be 7
        $result.Rows[0].Result | Should -Be 'problem'
    }

    It 'stops at a target that is production in the project, also when the service calls it a sandbox' {
        Set-TestService $service
        ($config.Environments | Where-Object Name -EQ 'UAT').Type = 'production'
        $row = Get-Row (Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT') 'Type of the target in the project'
        $row.Result | Should -Be 'problem'
        $row.Found | Should -BeLike 'production in *Sandbox in the service'
    }

    It 'refuses two environments whose entries have different tenants' {
        Set-TestService $service
        ($config.Environments | Where-Object Name -EQ 'UAT').TenantId = '00000000-0000-0000-0000-0000000000aa'
        $result = Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT'
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike '*different tenants*'
    }

    It 'knows that a target in Lifecycle Services gets no F&O data' {
        $service["$api/dynamics/environments/$uatId/finopsproperties"].deploymentType = 'LCSSandbox'
        Set-TestService $service
        $row = Get-Row (Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT') 'F&O from this kind to that kind'
        $row.Result | Should -Be 'problem'
        $row.Rule | Should -BeLike '*only Dataverse data*'
    }

    It 'never says ok for what it could not read' {
        $service["$api/licensing/tenantCapacity"] = 403
        $service["$management/environments/$prodId/copyCandidates"] = 500
        $service["$management/environments/$uatId/operations"] = 403
        $service["$api/dynamics/environments/$uatId/finopsproperties"] = 403
        $service[$bap] = 403
        Set-TestService $service
        $result = Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT'
        $result.Status | Should -Be 'incomplete'
        @($result.Rows | Where-Object Result -eq 'not read').Check | Should -Be @('Possible targets in the service', 'F&O from this kind to that kind', 'Not read in Contoso UAT (contoso-uat.crm.dynamics.com)'
            'Operations in Contoso UAT (contoso-uat.crm.dynamics.com)', 'Storage', 'Size after a full copy')
        (Get-Row $result 'Not read in Contoso UAT (contoso-uat.crm.dynamics.com)').Found | Should -BeLike 'F&O type:*403*'
    }

    It 'finds too little storage: <Case>' -ForEach @(
        @{ Case = 'Dataverse log'; Kind = 'Log'; Check = 'Dataverse storage: log'; Result = 'problem' }
        @{ Case = 'F&O, which is only a warning'; Kind = 'FinOpsDatabase'; Check = 'F&O database storage'; Result = 'warning' }
    ) {
        ($service["$api/licensing/tenantCapacity"].tenantCapacities | Where-Object { $_.capacityType -eq $Kind }).totalCapacity = 51300
        Set-TestService $service
        (Get-Row (Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT') $Check).Result | Should -Be $Result
    }

    It 'does not call F&O storage a problem when the report has no total for F&O' {
        $fnoStorage = $service["$api/licensing/tenantCapacity"].tenantCapacities | Where-Object { $_.capacityType -eq 'FinOpsDatabase' }
        $fnoStorage.totalCapacity = 0
        $fnoStorage.status = 'NotAvailable'
        $fnoStorage.consumption.actual = 80486.4
        $service["$api/licensing/tenantCapacity"].capacitySummary = @{ finOpsStatusMessage = 'Capacity is available. The report for finance and operations is a preview.' }
        Set-TestService $service
        $result = Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT'
        $row = Get-Row $result 'F&O database storage'
        $row.Result | Should -Be 'info'
        $row.Found | Should -BeLike '*no total*78.6 GB*Capacity is available.*'
        $row.Found | Should -Not -BeLike '*-78.6*'
        $row.Found | Should -Not -BeLike '*NotAvailable*'
        $result.Problems | Should -Be 0
        $result.Status | Should -Be 'ok'
    }

    It 'never says that nothing runs when <Case>' -ForEach @(
        @{ Case = 'a page of the operations was not read'; Result = 'not read' }
        @{ Case = 'an app is being installed'; Result = 'problem' }
    ) {
        if ($Result -eq 'not read') {
            $service["$management/environments/$uatId/operations"] = @{ collection = @(); continuationToken = 'next' }
            $service["$management/environments/$uatId/operations?continuationToken"] = 500
        } else {
            $service["$api/appmanagement/environments/$uatId/applicationPackages"].value += @{ uniqueName = 'msdyn_New'; localizedName = 'New app'; version = '1.0.0.0'; state = 'Installing' }
        }
        Set-TestService $service
        $row = Get-Row (Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT') 'Operations in Contoso UAT (contoso-uat.crm.dynamics.com)'
        $row.Result | Should -Be $Result
        $row.Found | Should -Not -Be 'nothing runs'
    }

    It 'says ok for F&O only for a pair that Microsoft lists as supported: <From> to <To>' -ForEach @(
        @{ From = 'UnifiedSandbox'; To = 'UnifiedDeveloper'; Result = 'ok' }
        @{ From = 'UnifiedSandbox'; To = 'UnifiedProduction'; Result = 'problem' }
        @{ From = 'UnifiedSandbox'; To = 'UnifiedSandbox'; Result = 'info' }
        @{ From = 'LCSProduction'; To = 'UnifiedSandbox'; Result = 'info' }
        @{ From = 'Trial'; To = 'UnifiedSandbox'; Result = 'info' }
    ) {
        $service["$api/dynamics/environments/$prodId/finopsproperties"].deploymentType = $From
        $service["$api/dynamics/environments/$uatId/finopsproperties"].deploymentType = $To
        Set-TestService $service
        (Get-Row (Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT') 'F&O from this kind to that kind').Result | Should -Be $Result
    }

    It 'gives a status and no rows when an environment can not be read' {
        $service["$management/environments/$uatId"] = 403
        Set-TestService $service
        $result = Get-D365CopyCheck -Config $config -Source 'PROD' -Target 'UAT'
        $result.Status | Should -Be 'access-denied'
        $result.Problems | Should -Be 'not read'
        $result.Rows.Count | Should -Be 0
    }
}

Describe 'Get-D365CreateCheck' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $service = Get-PairService
        $plan = @{ Name = 'Contoso UAT2'; Domain = 'contoso-uat2'; Location = 'unitedstates'; Template = 'D365_FinOps_Finance' }
    }

    It 'finds no problem in a good plan, and says what only Microsoft knows' {
        Set-TestService $service
        $result = Get-D365CreateCheck -Config $config @plan
        $result.Status | Should -Be 'ok'
        $result.Problems | Should -Be 0
        (Get-Row $result 'Name and address are free').Result | Should -Be 'info'
        (Get-Row $result 'Name and address are free').Rule | Should -BeLike '*only Microsoft knows that*'
        (Get-Row $result 'License for the template').Found | Should -Be 'Dynamics 365 Finance: 25 active, 4 used'
        (Get-Row $result 'Template').Found | Should -Be 'D365_FinOps_Finance for Sandbox in unitedstates'
        (Get-Row $result 'Who creates it').Result | Should -Be 'ok'
        (Get-Row $result 'F&O database storage').Result | Should -Be 'ok'
    }

    It 'finds a problem with <Case>' -ForEach @(
        @{ Case = 'a long name'; Change = @{ Name = 'Contoso UAT for testing' }; Check = 'Length of the name'; Found = '23 characters' }
        @{ Case = 'a long address'; Change = @{ Domain = 'contoso-uat-for-tests' }; Check = 'Form of the address'; Found = '*21 characters' }
        @{ Case = 'a wrong address'; Change = @{ Domain = 'contoso uat' }; Check = 'Form of the address'; Found = 'contoso uat*' }
        @{ Case = 'a used address'; Change = @{ Domain = 'contoso-uat' }; Check = 'Name and address are free'; Found = 'used by Contoso UAT (contoso-uat.crm.dynamics.com)' }
        @{ Case = 'a used name'; Change = @{ Name = 'Contoso UAT' }; Check = 'Name and address are free'; Found = 'used by Contoso UAT*' }
        @{ Case = 'a closed location'; Change = @{ Location = 'china' }; Check = 'Location'; Found = "'china' can't be used. Possible: europe, unitedstates" }
        @{ Case = 'no location'; Change = @{ Location = '' }; Check = 'Location'; Found = 'not given. Possible: europe, unitedstates' }
        @{ Case = 'an unknown template'; Change = @{ Template = 'D365_FinOps_Other' }; Check = 'Template'; Found = "'D365_FinOps_Other' isn't offered in unitedstates. Offered: D365_FinOps_Finance" }
        @{ Case = 'a template that is closed for the type'; Change = @{ Type = 'Production' }; Check = 'Template'; Found = 'not available for Production: No license.' }
        @{ Case = 'the type Developer with F&O'; Change = @{ Type = 'Developer' }; Check = 'Type'; Found = 'Developer' }
    ) {
        foreach ($key in $Change.Keys) { $plan[$key] = $Change[$key] }
        Set-TestService $service
        $row = Get-Row (Get-D365CreateCheck -Config $config @plan) $Check
        $row.Result | Should -Be 'problem'
        $row.Found | Should -BeLike $Found
    }

    It 'warns about 20 characters, where the pages of Microsoft differ' {
        Set-TestService $service
        $plan.Name = 'Contoso UAT 12345678'
        (Get-Row (Get-D365CreateCheck -Config $config @plan) 'Length of the name').Result | Should -Be 'warning'
    }

    It 'does not say ok for a license that has only expired units' {
        $service['graph.microsoft.com/v1.0/subscribedSkus'].value[0].prepaidUnits = @{ enabled = 0; warning = 25 }
        Set-TestService $service
        (Get-Row (Get-D365CreateCheck -Config $config @plan) 'License for the template').Result | Should -Be 'warning'
    }

    It 'warns when no license has the name of the product, because a plan can include it' {
        $service['graph.microsoft.com/v1.0/subscribedSkus'] = @{ value = @() }
        Set-TestService $service
        (Get-Row (Get-D365CreateCheck -Config $config @plan) 'License for the template').Result | Should -Be 'warning'
    }

    It 'never says that a name is free when the account sees only a part of the environments' {
        $service['graph.microsoft.com/v1.0/me/transitiveMemberOf/microsoft.graph.directoryRole'] = @{ value = @() }
        Set-TestService $service
        $result = Get-D365CreateCheck -Config $config @plan
        (Get-Row $result 'Name and address are free').Result | Should -Be 'not read'
        (Get-Row $result 'Who creates it').Result | Should -Be 'not read'
        $result.Status | Should -Be 'incomplete'
    }

    It 'explains a tenant that chooses a macro region' {
        $service["$management/provisioning/locations"].locationSelectionMode = 'MacroRegion'
        $service["$management/provisioning/locations"].macroRegions = @(@{ macroRegionId = 'north-america' }, @{ macroRegionId = 'eu-efta' })
        Set-TestService $service
        (Get-Row (Get-D365CreateCheck -Config $config @plan) 'Macro region').Found | Should -Be 'this tenant chooses a macro region: north-america, eu-efta'
        $plan.Location = ''
        $result = Get-D365CreateCheck -Config $config @plan
        $result.Problems | Should -Be 0
        (Get-Row $result 'Template').Result | Should -Be 'not read'
    }

    It 'checks the macro region: <Case>' -ForEach @(
        @{ Case = 'an open one'; Mode = 'MacroRegion'; Change = @{ Location = ''; MacroRegion = 'EU-EFTA' }; Check = 'Macro region'; Result = 'warning'; Found = 'eu-efta' }
        @{ Case = 'one that is not open'; Mode = 'MacroRegion'; Change = @{ Location = ''; MacroRegion = 'moon' }; Check = 'Macro region'; Result = 'problem'; Found = "'moon' can't be used. Possible: north-america, eu-efta" }
        @{ Case = 'given as a location'; Mode = 'MacroRegion'; Change = @{ Location = 'eu-efta' }; Check = 'Location'; Result = 'problem'; Found = "'eu-efta' is a macro region, not a location. Give it as the macro region (-MacroRegion)" }
        @{ Case = 'a location, although it is open'; Mode = 'MacroRegion'; Change = @{ Location = 'europe' }; Check = 'Location'; Result = 'problem'; Found = "'europe' can't be used: this tenant must choose a macro region (-MacroRegion). Possible: north-america, eu-efta" }
        @{ Case = 'in a tenant that chooses a location'; Mode = 'Region'; Change = @{ MacroRegion = 'eu-efta' }; Check = 'Macro region'; Result = 'problem'; Found = 'this tenant chooses a location, not a macro region' }
    ) {
        $service["$management/provisioning/locations"].locationSelectionMode = $Mode
        $service["$management/provisioning/locations"].macroRegions = @(@{ macroRegionId = 'north-america' }, @{ macroRegionId = 'eu-efta' })
        foreach ($key in $Change.Keys) { $plan[$key] = $Change[$key] }
        Set-TestService $service
        $all = Get-D365CreateCheck -Config $config @plan
        $row = Get-Row $all $Check
        $row.Result | Should -Be $Result
        $row.Found | Should -Be $Found
        $all.Problems | Should -Be ($Result -eq 'problem' ? 1 : 0)
    }

    It 'never says that a template is fine in a tenant with macro regions, and says why it was not read' {
        $service["$management/provisioning/locations"].locationSelectionMode = 'MacroRegion'
        $service["$management/provisioning/locations"].macroRegions = @(@{ macroRegionId = 'eu-efta' })
        $service["$management/provisioning/locations/europe/templates"] = 400
        foreach ($change in @{ Location = ''; MacroRegion = 'eu-efta' }, @{ Location = 'europe'; MacroRegion = '' }) {
            foreach ($key in $change.Keys) { $plan[$key] = $change[$key] }
            Set-TestService $service
            $result = Get-D365CreateCheck -Config $config @plan
            (Get-Row $result 'Template').Result | Should -Be 'not read'
            (Get-Row $result 'Template').Found | Should -BeLike '*macro region*'
            (Get-Row $result 'Template').Found | Should -Not -BeLike '*400*'
            $result.Status | Should -Be 'incomplete'
        }
    }

    It 'asks for no storage for a type that does not count, and accepts a location in any case' {
        $service["$api/licensing/tenantCapacity"].tenantCapacities[0].totalCapacity = 0
        Set-TestService $service
        $result = Get-D365CreateCheck -Config $config -Name 'Test' -Domain 'contoso-test' -Location 'UnitedStates' -Type Trial
        $result.Problems | Should -Be 0
        (Get-Row $result 'Storage').Result | Should -Be 'info'
        (Get-D365CreateCheck -Config $config -Name 'Test' -Domain 'contoso-test' -Location 'unitedstates').Problems | Should -Be 1
    }

    It 'has no F&O rules for an environment without F&O' {
        Set-TestService $service
        $result = Get-D365CreateCheck -Config $config -Name 'Contoso Sales for all the teams' -Domain 'contoso-sales-for-all-teams' -Location 'unitedstates'
        $result.Problems | Should -Be 0
        $result.Rows.Check | Should -Not -Contain 'F&O database storage'
        $result.Rows.Check | Should -Not -Contain 'Length of the name'
    }

    It 'shows the rest when the locations, templates, licenses and storage can not be read' {
        foreach ($key in "$management/provisioning/locations", "$management/provisioning/locations/unitedstates/templates", 'graph.microsoft.com/v1.0/subscribedSkus', "$api/licensing/tenantCapacity") { $service[$key] = 403 }
        Set-TestService $service
        $result = Get-D365CreateCheck -Config $config @plan
        @($result.Rows | Where-Object Result -eq 'not read').Check | Should -Be @('Location', 'Template', 'License for the template', 'Storage')
        $result.Status | Should -Be 'incomplete'
    }
}
