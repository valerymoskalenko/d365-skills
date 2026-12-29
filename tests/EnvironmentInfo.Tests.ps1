#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $uatId = '00000000-0000-0000-0000-000000000003'
    $api = 'api.powerplatform.com'
    $uat = "$api/environmentmanagement/environments/$uatId"
    $apps = "$api/appmanagement/environments/$uatId/applicationPackages"
    $fno = "$api/dynamics/environments/$uatId"
    $data = 'contoso-uat.crm.dynamics.com/api/data/v9.2'

    function Set-TestService {
        # Answers: "<host><path>" or "<host><path>?<part of the query>" -> an object, or a number for an HTTP status.
        param([hashtable]$Answers, [string[]]$MissingTables = @())
        $global:EnvTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:EnvTestAnswers = $Answers
        $global:EnvTestMissing = $MissingTables
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            if ($Method -ne 'GET' -or $Body) { throw "not a read: $Method $Uri" }
            $global:EnvTestUris.Add($Uri)
            $headers = @{ 'Content-Type' = @('application/json; charset=utf-8') }
            if ($Uri.AbsolutePath -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match([uri]::UnescapeDataString($Uri.Query), "EntitySetName eq '([^']+)'").Groups[1].Value
                $found = $name -in $global:EnvTestMissing ? @() : @(@{ EntitySetName = $name })
                return [pscustomobject]@{ StatusCode = 200; Headers = $headers; Content = (ConvertTo-Json -InputObject @{ value = $found } -Compress) }
            }
            $path = "$($Uri.Host)$($Uri.AbsolutePath)"
            $key = @($global:EnvTestAnswers.Keys | Where-Object { $_.Contains('?') -and $path -eq $_.Split('?')[0] -and $Uri.Query.Contains($_.Split('?')[1]) }) | Select-Object -First 1
            if (-not $key -and $global:EnvTestAnswers.ContainsKey($path)) { $key = $path }
            $answer = $key ? $global:EnvTestAnswers[$key] : 404
            if ($answer -is [int]) { return [pscustomobject]@{ StatusCode = $answer; Headers = $headers; Content = '{"error":{"message":"fake"}}' } }
            return [pscustomobject]@{ StatusCode = 200; Headers = $headers; Content = (ConvertTo-Json -InputObject $answer -Depth 12 -Compress) }
        }
    }
    function New-EnvironmentAnswer {
        param([hashtable]$Change = @{})
        $answer = @{
            id = '00000000-0000-0000-0000-000000000003'; displayName = 'Contoso UAT'; type = 'Sandbox'; state = 'Ready'; protectionLevel = 'Standard'
            geo = 'NA'; azureRegion = 'westus'; adminMode = 'Disabled'; backgroundOperationsState = 'Enabled'; version = '9.2.26121.100'
            securityGroupId = '00000000-0000-0000-0000-0000000000aa'; createdDateTime = '2026-01-10T08:00:00Z'; domainName = 'contoso-uat'
            url = 'https://contoso-uat.crm.dynamics.com/'
            finOpsMetadata = @{ id = '00000000-0000-0000-0000-0000000000bb'; type = 'Internal'; url = 'https://contoso-uat.operations.dynamics.com/' }
        }
        foreach ($key in $Change.Keys) { $answer[$key] = $Change[$key] }
        return $answer
    }
    function New-App {
        param([string]$Package, [string]$Version, [string]$State = 'None', [string]$Name = $Package, [hashtable]$LastError)
        $app = @{ uniqueName = $Package; applicationName = $Name; localizedName = $Name; version = $Version; state = $State; publisherName = 'Microsoft' }
        if ($LastError) { $app.lastError = $LastError }
        return $app
    }
    function Get-FullService {
        # A healthy unified sandbox.
        $label = '@' + 'OData.Community.Display.V1.FormattedValue'
        return @{
            $uat                                    = New-EnvironmentAnswer
            "$apps`?appInstallState=Installed"      = @{ value = @(
                    New-App 'msdyn_FinanceAndOperationsProvisioningAppAnchor' '10.0.49.4' 'Installed' 'Dynamics 365 Finance and Operations Provisioning App'
                    New-App 'HCMCommonAnchor' '2.3.1.0' 'Installed' 'HR Common Tables'
                    New-App 'msdyn_SalesAnchor' '9.0.5.0' 'Installed' 'Sales') }
            $apps                                   = @{ value = @(
                    New-App 'msdyn_FinanceAndOperationsProvisioningAppAnchor' '10.0.49.9' 'Installed'
                    New-App 'HCMCommonAnchor' '2.3.10.0' 'Installed'
                    New-App 'msdyn_SalesAnchor' '9.0.4.0' 'Installed'
                    New-App 'msdyn_NotUsed' '1.0.0.0' 'None') }
            "$fno/finopsproperties"                 = @{ appId = 'x'; deploymentType = 'UnifiedSandbox' }
            "$fno/finopsversions"                   = @{ availableVersions = @(@{ version = '10.0.49.9'; releaseStage = 'GA' }, @{ version = '10.0.50.1'; releaseStage = 'Preview' }) }
            "$fno/operationerrors"                  = @{ environmentId = 'x'; errors = @() }
            "$uat/operations"                       = @{ collection = @(
                    @{ name = 'Copy'; operationId = '00000000-0000-0000-0000-0000000000c1'; status = 'Succeeded'; startTime = '2026-01-12T08:00:00Z'; endTime = '2026-01-12T09:30:00Z'; requestedBy = @{ displayName = 'Contoso Admin' } }) }
            "$data/msprov_getfinopsapplicationdetails" = @{ applicationversion = '10.0.2790.105'; platformversion = '7.0.8199.63' }
            "$data/packagehistories"                = @{ value = @() }
            "$data/msprov_operationhistories"       = @{ value = @() }
            "$data/importjobs"                      = @{ value = @(@{ solutionname = 'msdyn_Test'; progress = 45.2; startedon = '2026-01-12T10:00:00Z'; completedon = $null }) }
            "$data/msprov_fnopackages"              = @{ value = @(
                    @{ msprov_name = 'Contoso extensions'; statuscode = 1; "statuscode$label" = 'Applied'; createdon = '2026-01-15T10:00:00Z'; modifiedon = '2026-01-15T11:00:00Z'; "_createdby_value$label" = 'Contoso Developer'; msprov_buildtype = 1; "msprov_buildtype$label" = 'Full' }) }
            "$data/msprov_fnomodules"               = @{ value = @(@{ msprov_name = 'ContosoCore'; createdon = '2026-01-15T10:00:00Z' }) }
        }
    }
    $label = '@' + 'OData.Community.Display.V1.FormattedValue'
}

AfterAll {
    Remove-Variable -Name EnvTestUris, EnvTestAnswers, EnvTestMissing -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Invoke-D365AdminRead' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'reads with GET, the account for environmentAdmin and one token for the session' {
        Set-TestService (Get-FullService)
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        $session.ReadAs | Should -Be 'service (d365-service@contoso.com)'
        ($session | ConvertTo-Json) | Should -Not -Match 'test-token'
        $null = Invoke-D365AdminRead -Session $session -Read Environment -EnvironmentId $uatId
        $null = Invoke-D365AdminRead -Session $session -Read InstalledApps -EnvironmentId $uatId
        $global:EnvTestUris[0].AbsoluteUri | Should -BeExactly "https://$uat`?api-version=2024-10-01"
        $global:EnvTestUris[1].AbsoluteUri | Should -BeExactly "https://$apps`?appInstallState=Installed&api-version=2024-10-01"
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly -ParameterFilter { $Resource -ceq 'https://api.powerplatform.com' -and $SignIn.Alias -eq 'service' }
    }

    It 'sends nothing for <Case>' -ForEach @(
        @{ Case = 'an environment ID with a path'; Arguments = @{ Read = 'Environment'; EnvironmentId = '00000000-0000-0000-0000-000000000003/copy' } }
        @{ Case = 'no environment ID'; Arguments = @{ Read = 'Operations' } }
        @{ Case = 'an operation ID that is not a GUID'; Arguments = @{ Read = 'Operation'; EnvironmentId = '00000000-0000-0000-0000-000000000003'; OperationId = '../x' } }
        @{ Case = 'a location with other characters'; Arguments = @{ Read = 'Templates'; Location = 'unitedstates/x' } }
        @{ Case = 'an unknown read'; Arguments = @{ Read = 'DeleteAll' } }
        @{ Case = 'a read of the other service'; Arguments = @{ Read = 'BusinessCentralQuota' } }
    ) {
        Set-TestService @{}
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        { Invoke-D365AdminRead -Session $session @Arguments } | Should -Throw -ExpectedMessage '*Nothing was sent.'
        $global:EnvTestUris.Count | Should -Be 0
    }

    It 'accepts the ID of a default environment' {
        Set-TestService @{}
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        { Invoke-D365AdminRead -Session $session -Read Environment -EnvironmentId "Default-$uatId" } | Should -Throw -ExpectedMessage '*HTTP 404*'
    }

    It 'gives the status <Status> for HTTP <Code>, and never an empty list' -ForEach @(
        @{ Code = 401; Status = 'sign-in-required' }, @{ Code = 403; Status = 'access-denied' }, @{ Code = 404; Status = 'not-found' }
        @{ Code = 429; Status = 'failed' }, @{ Code = 500; Status = 'failed' }
    ) {
        Set-TestService @{ "$uat/operations" = $Code }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        $failure = { Invoke-D365AdminRead -Session $session -Read Operations -EnvironmentId $uatId } | Should -Throw -PassThru
        Get-D365ErrorStatus -ErrorRecord $failure | Should -Be $Status
        if ($Code -in 403, 404) { $failure.Exception.Message | Should -BeLike '*Another account sees only some environments.' }
    }

    It 'knows an empty list from an answer without a list: <Case>' -ForEach @(
        @{ Case = 'missing'; Answer = @{ other = 1 } }, @{ Case = 'null'; Answer = @{ collection = $null } }, @{ Case = 'an object'; Answer = @{ collection = @{ a = 1 } } }
    ) {
        Set-TestService @{ "$uat/operations" = $Answer }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        { Invoke-D365AdminRead -Session $session -Read Operations -EnvironmentId $uatId } | Should -Throw -ExpectedMessage '*unexpected answer for the operations*'
        Set-TestService @{ "$uat/operations" = @{ collection = @() } }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        $read = Invoke-D365AdminRead -Session $session -Read Operations -EnvironmentId $uatId
        $read.Items.Count | Should -Be 0
        $read.Complete | Should -BeTrue
    }

    It 'reads the next page with the token in the documented parameter' {
        Set-TestService @{
            "$uat/operations"                                = @{ collection = @(@{ name = 'one' }); continuationToken = 'a b/c&x=1' }
            "$uat/operations`?continuationToken=a%20b%2Fc%26x%3D1" = @{ collection = @(@{ name = 'two' }) }
        }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        $read = Invoke-D365AdminRead -Session $session -Read Operations -EnvironmentId $uatId
        $read.Items.name | Should -Be @('one', 'two')
        $read.Complete | Should -BeTrue
    }

    It 'follows <Key> on the same address' -ForEach @(@{ Key = '@odata.nextLink' }, @{ Key = '@odata.nextlink' }) {
        Set-TestService @{
            $apps                  = @{ value = @(@{ uniqueName = 'one' }); $Key = "https://$apps`?api-version=2024-10-01&skip=x" }
            "$apps`?skip=x"        = @{ value = @(@{ uniqueName = 'two' }) }
        }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        (Invoke-D365AdminRead -Session $session -Read Apps -EnvironmentId $uatId).Items.uniqueName | Should -Be @('one', 'two')
    }

    It 'is incomplete, with the rows that it has, when <Case>' -ForEach @(
        @{ Case = 'the next page fails'; Link = 'https://api.powerplatform.com/appmanagement/environments/00000000-0000-0000-0000-000000000003/applicationPackages?skip=x'; Note = '*Page 2*was not read*' }
        @{ Case = 'the link goes to another host'; Link = 'https://evil.example.com/x'; Note = '*was not followed*' }
    ) {
        Set-TestService @{ "$apps`?api-version" = @{ value = @(@{ uniqueName = 'one' }); '@odata.nextLink' = $Link }; "$apps`?skip=x" = 403 }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        $read = Invoke-D365AdminRead -Session $session -Read Apps -EnvironmentId $uatId
        $read.Items.Count | Should -Be 1
        $read.Complete | Should -BeFalse
        $read.Note | Should -BeLike $Note
        @($global:EnvTestUris | Where-Object Host -NE 'api.powerplatform.com').Count | Should -Be 0
    }

    It 'says that there are more pages when Microsoft documents no way to read them' {
        Set-TestService @{ "$uat/copyCandidates" = @{ collection = @(@{ environmentId = 'x' }); continuationToken = 'abc' } }
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        $read = Invoke-D365AdminRead -Session $session -Read CopyTargets -EnvironmentId $uatId
        $read.Complete | Should -BeFalse
        $global:EnvTestUris.Count | Should -Be 1
    }

    It 'removes the telemetry key of Business Central environments' {
        $answer = @{ value = @(@{ name = 'UAT'; type = 'Sandbox'; appInsightsKey = 'InstrumentationKey=fake' }) }
        Set-TestService @{ 'api.businesscentral.dynamics.com/admin/v2.29/applications/BusinessCentral/environments' = $answer }
        $session = New-D365AdminSession -Config $config -Service BusinessCentral
        $read = Invoke-D365AdminRead -Session $session -Read BusinessCentral
        ($read | ConvertTo-Json -Depth 8) | Should -Not -Match 'fake|appInsightsKey'
        $read.Items[0].name | Should -Be 'UAT'
        $global:EnvTestUris[0].Query | Should -BeNullOrEmpty
    }

    It 'reads nothing after the session was closed' {
        Set-TestService (Get-FullService)
        $session = New-D365AdminSession -Config $config -Service PowerPlatform
        Remove-D365AdminSession -Session $session
        { Invoke-D365AdminRead -Session $session -Read Environments } | Should -Throw -ExpectedMessage '*session is closed*'
    }

    It 'stops without a request when access.environmentAdmin is missing, and uses no other account' {
        Set-TestService (Get-FullService)
        $config.Access.Remove('environmentAdmin')
        { New-D365AdminSession -Config $config -Service PowerPlatform } | Should -Throw -ExpectedMessage '*access.environmentAdmin*'
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 0 -Exactly
    }
}

Describe 'Get-D365EnvironmentDetail' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'shows the settings, and the F&O version that people know with its builds' {
        Set-TestService (Get-FullService)
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.NotRead | Should -BeNullOrEmpty
        $result.Status | Should -Be 'ok'
        $result.ReadAs | Should -Be 'service (d365-service@contoso.com) for the Power Platform, personal (consultant@contoso.com) for Dataverse'
        $result.Fact.FullName | Should -Be 'Contoso UAT (contoso-uat.crm.dynamics.com)'
        $result.Fact.Type | Should -Be 'Sandbox'
        $result.Fact.Managed | Should -Be 'yes'
        $result.Fact.AdminMode | Should -Be 'off'
        $result.Fact.SecurityGroupId | Should -Be '00000000-0000-0000-0000-0000000000aa'
        $result.Fno.Kind | Should -Be 'unified sandbox (USE)'
        $result.Fno.Version | Should -Be '10.0.49.4'
        $result.Fno.AppBuild | Should -Be '10.0.2790.105'
        $result.Fno.PlatformBuild | Should -Be '7.0.8199.63'
        $result.Fno.NewerVersions | Should -Be '10.0.50.1 (Preview), 10.0.49.9 (GA)'
        $result.Running | Should -Be 'none'
        $result.LastOperation | Should -Be 'Copy: Succeeded, 2026-01-12 08:00 UTC, Contoso Admin'
    }

    It 'calls only a higher version an update' {
        Set-TestService (Get-FullService)
        $rows = (Get-D365EnvironmentDetail -Config $config -Environment 'UAT').Apps.Rows
        $rows.Count | Should -Be 3
        ($rows | Where-Object Package -eq 'HCMCommonAnchor').NewerVersion | Should -Be '2.3.10.0'
        ($rows | Where-Object Package -eq 'msdyn_SalesAnchor').NewerVersion | Should -BeNullOrEmpty
        ($rows | Where-Object Package -eq 'msdyn_SalesAnchor').Version | Should -Be '9.0.5.0'
    }

    It 'shows an installation that runs or failed, also when the app looks installed' {
        $service = Get-FullService
        $service[$apps].value += @(
            New-App 'msdyn_NewAnchor' '1.2.0.0' 'InstallFailed' 'New app' @{ message = "Import`nblocked"; errorName = 'X' }
            New-App 'HCMCommonAnchor' '2.3.10.0' 'Installing')
        Set-TestService $service
        $rows = (Get-D365EnvironmentDetail -Config $config -Environment 'UAT').Apps.Rows
        $failed = $rows | Where-Object Package -eq 'msdyn_NewAnchor'
        $failed.State | Should -Be 'InstallFailed'
        $failed.Version | Should -Be 'not installed yet'
        $failed.Error | Should -Be 'Import blocked'
        ($rows | Where-Object Package -eq 'HCMCommonAnchor').State | Should -Be 'Installing'
    }

    It 'finds the environment by its address, and says who sees only a part of the list' {
        $service = Get-FullService
        $prod = New-EnvironmentAnswer @{ id = $uatId; displayName = 'Contoso PROD'; type = 'Production'; url = 'https://contoso.crm.dynamics.com/'; finOpsMetadata = $null }
        $service["$api/environmentmanagement/environments"] = @{ value = @($prod) }
        Set-TestService $service
        (Get-D365EnvironmentDetail -Config $config -Environment 'PROD').Fact.FullName | Should -Be 'Contoso PROD (contoso.crm.dynamics.com)'

        Set-TestService @{ "$api/environmentmanagement/environments" = @{ value = @() } }
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'PROD'
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike "*doesn't mean that it doesn't exist*"
    }

    It 'stops when the ID and the address belong to two environments' {
        $service = Get-FullService
        $service[$uat] = New-EnvironmentAnswer @{ url = 'https://contoso-dev.crm.dynamics.com/' }
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike '*contoso-uat.crm.dynamics.com*contoso-dev.crm.dynamics.com*'
        $result.Fact | Should -BeNullOrEmpty
    }

    It 'never shows the build as the version, when the list of apps can not be read' {
        $service = Get-FullService
        $service["$apps`?appInstallState=Installed"] = 403
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.Fno.Version | Should -Be '10.0.49 (from the application build)'
        $result.Fno.AppBuild | Should -Be '10.0.2790.105'
        $result.Apps | Should -BeNullOrEmpty
        ($result.NotRead -join "`n") | Should -BeLike '*Apps:*403*'
    }

    It 'shows the release of a developer environment from its build, with the source, and never sends the user to Lifecycle Services' {
        $service = Get-FullService
        $service["$apps`?appInstallState=Installed"] = @{ value = @(New-App 'msdyn_SalesAnchor' '9.0.5.0' 'Installed' 'Sales') }
        $service["$fno/finopsproperties"] = @{ deploymentType = 'UnifiedDeveloper' }
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Fno.Kind | Should -Be 'unified developer environment (UDE)'
        $result.Fno.Version | Should -Be '10.0.49 (from the application build)'
        $result.Fno.VersionSource | Should -BeLike '*10.0.2790.105*quality update*was not read*About*learn.microsoft.com/dynamics365/finance/get-started/whats-new-home-page*'
        $result.Fno.AppBuild | Should -Be '10.0.2790.105'
        $result.Fno.PlatformBuild | Should -Be '7.0.8199.63'
        ($result.NotRead -join "`n") | Should -Not -BeLike '*Lifecycle Services*'

        # A build that Microsoft's list doesn't have: nothing is guessed.
        $service["$data/msprov_getfinopsapplicationdetails"] = @{ applicationversion = '10.0.9999.1'; platformversion = '7.0.9999.1' }
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Fno.Version | Should -Be 'not read'
        $result.Status | Should -Be 'incomplete'
        $text = $result.NotRead -join "`n"
        $text | Should -BeLike '*F&O version:*10.0.9999.1*7.0.9999.1*About*whats-new-home-page*'
        $text | Should -Not -BeLike '*Lifecycle Services*'
    }

    It 'hides a secret in the error text of a failed app installation' {
        $service = Get-FullService
        $service[$apps].value += New-App 'msdyn_Broken' '1.0.0.0' 'InstallFailed' 'Broken' @{ message = 'Import failed: client_secret=Contoso8Q~abcdefghijklmnopqrstuvwxyz012345' }
        Set-TestService $service
        $row = (Get-D365EnvironmentDetail -Config $config -Environment 'UAT').Apps.Rows | Where-Object Package -EQ 'msdyn_Broken'
        $row.Error | Should -Be 'Import failed: client_secret=(hidden)'
    }

    It 'says "no F&O" only after a complete list of installed apps' {
        $service = Get-FullService
        $service[$uat] = New-EnvironmentAnswer @{ finOpsMetadata = $null }
        $service["$apps`?appInstallState=Installed"] = @{ value = @(New-App 'msdyn_SalesAnchor' '9.0.5.0' 'Installed') }
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Fno.Version | Should -Be 'no F&O'
        $result.Status | Should -Be 'ok'

        $service["$apps`?appInstallState=Installed"] = 500
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Fno.Version | Should -Be 'not read'
        $result.Status | Should -Be 'incomplete'
    }

    It 'sends the user to Lifecycle Services for an environment that is managed there' {
        $service = Get-FullService
        $service["$apps`?appInstallState=Installed"] = @{ value = @() }
        $service["$fno/finopsproperties"] = @{ deploymentType = 'LCSProduction' }
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Fno.Kind | Should -Be 'production in Lifecycle Services'
        $result.Fno.Version | Should -Be 'see Lifecycle Services'
    }

    It 'still shows the rest when the undocumented build function is <Case>' -ForEach @(
        @{ Case = 'missing'; Answer = 404 }, @{ Case = 'different'; Answer = @{ version = 'x' } }, @{ Case = 'denied'; Answer = 403 }
    ) {
        $service = Get-FullService
        $service["$data/msprov_getfinopsapplicationdetails"] = $Answer
        Set-TestService $service
        $result = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.Fno.Version | Should -Be '10.0.49.4'
        $result.Fno.AppBuild | Should -Be 'not read'
        ($result.NotRead -join "`n") | Should -BeLike '*not documented by Microsoft*'
    }

    It 'shows a running operation with its time' {
        $service = Get-FullService
        $service["$uat/operations"].collection += @{ name = 'Restore'; status = 'InProgress'; startTime = [DateTimeOffset]::UtcNow.AddMinutes(-185).ToString('o') }
        Set-TestService $service
        (Get-D365EnvironmentDetail -Config $config -Environment 'UAT').Running | Should -Be 'Restore for 3 h 5 min'

        # An app installation is only in the state of the app.
        $service["$uat/operations"].collection = @()
        $service[$apps].value += @(New-App 'HCMCommonAnchor' '2.3.10.0' 'Installing')
        Set-TestService $service
        (Get-D365EnvironmentDetail -Config $config -Environment 'UAT').Running | Should -Be 'HR Common Tables: Installing'
        $service["$apps`?appInstallState=Installed"] = 403
        Set-TestService $service
        (Get-D365EnvironmentDetail -Config $config -Environment 'UAT').Running | Should -BeLike '*App installations were not read'
    }

    It 'gives a status and nothing else for <Case>' -ForEach @(
        @{ Case = 'an unknown name'; Name = 'QA'; Status = 'config-error' }, @{ Case = 'an environment of Business Central'; Name = 'BC UAT'; Status = 'not-configured' }
    ) {
        Set-TestService (Get-FullService)
        $result = Get-D365EnvironmentDetail -Config $config -Environment $Name
        $result.Status | Should -Be $Status
        $global:EnvTestUris.Count | Should -Be 0
    }
}

Describe 'Get-D365FnoPackage' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'lists the packages and modules' {
        Set-TestService (Get-FullService)
        $result = Get-D365FnoPackage -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Rows.Count | Should -Be 2
        $result.Rows[0].Name | Should -Be 'Contoso extensions'
        $result.Rows[0].By | Should -Be 'Contoso Developer'
        $result.Rows[0].Details | Should -Be 'Full'
        $result.Rows[1].Kind | Should -Be 'Module'
    }

    It 'never shows a missing table as "no packages"' {
        Set-TestService (Get-FullService) -MissingTables 'msprov_fnopackages'
        $result = Get-D365FnoPackage -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.HasPackages | Should -BeFalse
        ($result.NotRead -join "`n") | Should -BeLike '*msprov_fnopackages is not documented*'

        Set-TestService (Get-FullService) -MissingTables 'msprov_fnopackages', 'msprov_fnomodules'
        $result = Get-D365FnoPackage -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*Only a unified environment has these tables*'
    }
}

Describe 'Get-D365EnvironmentOperation' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'puts what runs first, and says when a long copy is normal: <Hours> hours' -ForEach @(
        @{ Hours = 3; Hint = 'Normal: Microsoft gives up to 8 hours*' }, @{ Hours = 12; Hint = 'Longer than 8 hours. *24 hours*' }, @{ Hours = 30; Hint = '*Open a Microsoft support request*' }
    ) {
        $service = Get-FullService
        $service["$uat/operations"].collection += @{
            name = 'Copy'; status = 'InProgress'; operationId = '00000000-0000-0000-0000-0000000000c2'; startTime = [DateTimeOffset]::UtcNow.AddHours(-$Hours).ToString('o')
            stageStatuses = @(@{ name = 'Validate'; status = 'Succeeded'; startTime = '2026-01-12T08:00:00Z'; endTime = '2026-01-12T08:05:00Z' }, @{ name = 'Run'; status = 'InProgress'; startTime = '2026-01-12T08:06:00Z' })
        }
        Set-TestService $service
        $result = Get-D365EnvironmentOperation -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Rows[0].OperationId | Should -Be '00000000-0000-0000-0000-0000000000c2'
        $result.Rows[0].Duration | Should -Be "$Hours h 0 min"
        $result.Rows[0].Stage | Should -Be 'Validate=Succeeded, Run=InProgress'
        $result.Rows[0].LastActivityUtc | Should -Be '2026-01-12 08:06'
        $result.Rows[0].Hint | Should -BeLike $Hint
        $result.LastImport | Should -Be 'msdyn_Test 45%, started 2026-01-12 10:00 UTC, not ended'
    }

    It 'shows the real error text of a failed operation' {
        $service = Get-FullService
        $service["$uat/operations"].collection = @(@{ name = 'Create'; status = 'Failed'; startTime = '2026-01-12T08:00:00Z'; endTime = '2026-01-12T10:30:00Z'
                stageStatuses = @(@{ name = 'Run'; status = 'Failed'; errorDetail = @{ code = 'DomainNameTaken'; fieldErrors = @{ domainName = @{ errorMessages = @('The name is used.') } } } }) })
        Set-TestService $service
        $row = (Get-D365EnvironmentOperation -Config $config -Environment 'UAT').Rows[0]
        $row.Error | Should -Be 'DomainNameTaken; domainName: The name is used.'
        $row.Duration | Should -Be '2 h 30 min'
    }

    It 'hides what looks like a key, a token or a password in the error texts of the service' {
        $service = Get-FullService
        # Made up here, so that no file has text that looks like a real key.
        $key = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('foobar1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ')) + '+/=='
        $parts = @('{"alg":"RS256"}', '{"sub":"contoso"}', 'made up' | ForEach-Object { [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($_)).TrimEnd('=') })
        $service["$uat/operations"].collection = @(@{ name = 'Copy'; status = 'Failed'; startTime = '2026-01-12T08:00:00Z'; endTime = '2026-01-12T10:30:00Z'
                errorDetail = @{ code = 'CopyFailed'; fieldErrors = @{ source = @{ errorMessages = @(
                            "Could not read https://contoso.blob.core.windows.net/backup/file.bak?sv=2024&sig=AbCd1234EfGh5678 with Password=Contoso!Secret1; AccountKey=$key") } } } })
        $service["$fno/operationerrors"] = @{ errors = @(@{ operationType = 'PackageDeployment'; failedActionName = 'DbSync'; errorCode = 'E1'; failedAt = '2026-01-12T09:00:00Z'
                    correlationId = '00000000-0000-0000-0000-0000000000d1'; errorMessage = "Login failed. Authorization: Bearer $($parts -join '.') was sent" }) }
        Set-TestService $service
        $text = (Get-D365EnvironmentOperation -Config $config -Environment 'UAT').Rows.Error -join "`n"
        foreach ($madeUp in 'AbCd1234EfGh5678', 'Contoso!Secret1', $key, $parts[0], $parts[1]) { $text | Should -Not -Match ([regex]::Escape($madeUp)) }
        $text | Should -BeLike '*CopyFailed*contoso.blob.core.windows.net/backup/file.bak?(hidden)*'
        $text | Should -BeLike '*Login failed.*(hidden)*(E1)*'
    }

    It 'asks the service about an app installation that the table shows as running' {
        $id = '00000000-0000-0000-0000-0000000000d1'
        $service = Get-FullService
        $service["$data/packagehistories"].value = @(
            @{ applicationname = 'HR Common Tables'; version = '2.3.10.0'; "statuscode$label" = 'Wird verarbeitet'; statuscode = 526430002; operationid = $id; createdon = '2026-01-12T08:00:00Z'; modifiedon = '2026-01-12T08:10:00Z'; "_createdby_value$label" = 'Contoso Admin' })
        $service["$api/appmanagement/environments/$uatId/operations/$id"] = @{ status = 'Failed'; operationId = $id; createdDateTime = '2026-01-12T08:00:00Z'; lastActionDateTime = '2026-01-12T18:00:00Z'; error = @{ message = 'Solution operation failed due to another import blocking the operation' } }
        Set-TestService $service
        $row = (Get-D365EnvironmentOperation -Config $config -Environment 'UAT').Rows | Where-Object Source -eq 'App installation'
        $row.Operation | Should -Be 'HR Common Tables 2.3.10.0'
        $row.Status | Should -Be 'Failed'
        $row.IsRunning | Should -BeFalse
        $row.Duration | Should -Be '10 h 0 min'
        $row.Error | Should -BeLike 'Solution operation failed*'
        $row.By | Should -Be 'Contoso Admin'
    }

    It 'reads the state from its number, in every language, and says when the service did not confirm it' {
        $service = Get-FullService
        $service["$data/packagehistories"].value = @(
            @{ applicationname = 'A'; "statuscode$label" = 'Wird verarbeitet'; statuscode = 526430002; operationid = '00000000-0000-0000-0000-0000000000d2'; createdon = '2026-01-12T08:00:00Z' }
            @{ applicationname = 'B'; "statuscode$label" = 'Abgeschlossen'; statuscode = 526430003; createdon = '2026-01-11T08:00:00Z' }
            @{ applicationname = 'C'; "statuscode$label" = 'Neu'; statuscode = 7; createdon = '2026-01-10T08:00:00Z' })
        $service["$data/msprov_operationhistories"].value = @(@{ msprov_name = 'Package'; "statuscode$label" = 'Wird ausgef'; statuscode = 2; createdon = '2026-01-09T08:00:00Z' })
        Set-TestService $service
        $rows = (Get-D365EnvironmentOperation -Config $config -Environment 'UAT').Rows
        $rows[0].Operation | Should -Be 'A'
        $rows[0].IsRunning | Should -BeTrue
        $rows[0].Hint | Should -BeLike '*did not confirm that it still runs*'
        ($rows | Where-Object Operation -eq 'B').Status | Should -Be 'Completed'
        ($rows | Where-Object Operation -eq 'C').Status | Should -Be 'unknown (Neu)'
        ($rows | Where-Object Operation -eq 'Package').Hint | Should -BeLike "The plugin doesn't know this status*"
    }

    It 'says that F&O operations were not read when the environment shows no F&O address' {
        $service = Get-FullService
        $service[$uat] = New-EnvironmentAnswer @{ finOpsMetadata = $null }
        Set-TestService $service
        $result = Get-D365EnvironmentOperation -Config $config -Environment 'UAT'
        $result.Note | Should -BeLike '*F&O operations were not read.'
        @($global:EnvTestUris | Where-Object { $_.AbsolutePath -like '*msprov*' -or $_.AbsolutePath -like '*operationerrors' }).Count | Should -Be 0
    }

    It 'takes only the release and build from the F&O history, and adds the error to the same operation' {
        $service = Get-FullService
        $service["$data/msprov_operationhistories"].value = @(
            @{ msprov_name = 'Service Update'; "statuscode$label" = 'Failed'; statuscode = 3; msprov_startedon = '2026-01-12T08:00:00Z'; createdon = '2026-01-12T08:00:00Z'; modifiedon = '2026-01-12T09:00:00Z'; msprov_correlationid = 'c-1'
                msprov_operationproperties = '{"applicationRelease":"10.0.49","applicationVersion":"10.0.2790.105","Payload":"Password=fake"}' }
            @{ msprov_name = 'UpdateImage'; "statuscode$label" = 'Completed'; statuscode = 2; createdon = '2026-01-11T08:00:00Z'; modifiedon = '2026-01-11T09:00:00Z'; msprov_operationproperties = 'Failed to update.' })
        $service["$fno/operationerrors"].errors = @(
            @{ correlationId = 'c-1'; errorMessage = 'Database synchronization failed.'; errorCode = 'DbSync'; failedAt = '2026-01-12T09:00:00Z'; operationType = 'ServiceUpdate' }
            @{ correlationId = 'c-9'; errorMessage = 'Other.'; failedAt = '2026-01-01T09:00:00Z'; operationType = 'Package'; failedActionName = 'Deploy' })
        Set-TestService $service
        $result = Get-D365EnvironmentOperation -Config $config -Environment 'UAT'
        $update = $result.Rows | Where-Object Operation -like 'Service Update*'
        $update.Operation | Should -Be 'Service Update 10.0.49 (build 10.0.2790.105)'
        $update.Error | Should -Be 'Database synchronization failed. (DbSync)'
        @($result.Rows | Where-Object Source -eq 'F&O error').Operation | Should -Be 'Package Deploy'
        ($result | ConvertTo-Json -Depth 6) | Should -Not -Match 'Password'
    }

    It 'names each part that was not read, and never says that nothing runs then' {
        $service = Get-FullService
        $service["$uat/operations"] = 403
        Set-TestService $service -MissingTables 'msprov_operationhistories', 'packagehistories'
        $result = Get-D365EnvironmentOperation -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.NotRead.Count | Should -Be 3
        $result.Rows.Count | Should -Be 0
        $result.Note | Should -BeLike 'No operation was found in the parts that were read.*'
    }

    It 'still shows the Power Platform operations without a Dataverse address in the configuration' {
        Set-TestService (Get-FullService)
        ($config.Environments | Where-Object Name -eq 'UAT').DataverseUrl = ''
        $result = Get-D365EnvironmentOperation -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Count | Should -Be 1
        ($result.NotRead -join "`n") | Should -BeLike '*no dataverseUrl*'
    }

    It 'reads one operation by its ID, also an app installation' {
        $id = '00000000-0000-0000-0000-0000000000d1'
        $service = Get-FullService
        $service["$uat/operations/$id"] = @{ name = 'Copy'; operationId = $id; status = 'Succeeded'; startTime = '2026-01-12T08:00:00Z'; endTime = '2026-01-12T09:00:00Z' }
        Set-TestService $service
        (Get-D365EnvironmentOperation -Config $config -Environment 'UAT' -OperationId $id).Rows[0].Operation | Should -Be 'Copy'

        $service.Remove("$uat/operations/$id")
        $service["$api/appmanagement/environments/$uatId/operations/$id"] = @{ status = 'Running'; createdDateTime = [DateTimeOffset]::UtcNow.AddMinutes(-20).ToString('o') }
        Set-TestService $service
        $result = Get-D365EnvironmentOperation -Config $config -Environment 'UAT' -OperationId $id
        $result.Rows[0].Source | Should -Be 'App installation'
        $result.Rows[0].IsRunning | Should -BeTrue
        $result.Rows[0].Duration | Should -Be '20 min'

        Set-TestService (Get-FullService)
        (Get-D365EnvironmentOperation -Config $config -Environment 'UAT' -OperationId $id).Status | Should -Be 'not-found'
    }
}

Describe 'ConvertTo-EnvironmentRow' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'shows one summary, and only the apps that need attention' {
        Set-TestService (Get-FullService)
        $rows = @(ConvertTo-EnvironmentRow -Result (Get-D365EnvironmentDetail -Config $config -Environment 'UAT') -Show Overview -Project 'Contoso' -Environment 'UAT' -Top 200)
        $rows[0].Environment | Should -Be 'Contoso UAT (contoso-uat.crm.dynamics.com)'
        $rows[0].FnoVersion | Should -Be '10.0.49.4'
        $rows[0].Fno | Should -Be 'contoso-uat.operations.dynamics.com'
        $rows[0].InstalledApps | Should -Be 3
        $rows[0].AppsWithNewerVersion | Should -Be 2
        $rows.Count | Should -Be 3
    }

    It 'shows "not read" instead of a number for apps that were not read' {
        $service = Get-FullService
        $service["$apps`?appInstallState=Installed"] = 403
        Set-TestService $service
        $detail = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        (ConvertTo-EnvironmentRow -Result $detail -Show Overview -Project 'Contoso' -Environment 'UAT' -Top 200).InstalledApps | Should -Be 'not read'
        (ConvertTo-EnvironmentRow -Result $detail -Show Apps -Project 'Contoso' -Environment 'UAT' -Top 200).Apps | Should -Be 'not read'
    }

    It 'filters apps and packages by name, and says how many rows are shown' {
        Set-TestService (Get-FullService)
        $detail = Get-D365EnvironmentDetail -Config $config -Environment 'UAT'
        @(ConvertTo-EnvironmentRow -Result $detail -Show Apps -Project 'Contoso' -Environment 'UAT' -Text 'hr common' -Top 200)[1].Package | Should -Be 'HCMCommonAnchor'
        $rows = @(ConvertTo-EnvironmentRow -Result $detail -Show Apps -Project 'Contoso' -Environment 'UAT' -Top 1)
        $rows.Count | Should -Be 2
        $rows[0].Shown | Should -Be '1 of 3 rows'
        $packages = Get-D365FnoPackage -Config $config -Environment 'UAT'
        $rows = @(ConvertTo-EnvironmentRow -Result $packages -Show Packages -Project 'Contoso' -Environment 'UAT' -Text 'core' -Top 200)
        $rows[0].Environment | Should -Be 'UAT (contoso-uat.crm.dynamics.com)'
        $rows[0].Modules | Should -Be 1
        $rows[0].Packages | Should -Be 0
    }

    It 'never shows "0 running" when a part was not read' {
        $service = Get-FullService
        $service["$uat/operations"] = 403
        Set-TestService $service
        $operations = Get-D365EnvironmentOperation -Config $config -Environment 'UAT'
        @(ConvertTo-EnvironmentRow -Result $operations -Show Operations -Project 'Contoso' -Environment 'UAT' -Top 15)[0].RunningNow | Should -Be '0 in the parts that were read'
    }
}

Describe 'The scripts of the environments skill' {
    BeforeAll {
        $folder = Join-Path $TestDrive 'project'
        $null = New-Item -ItemType Directory -Path $folder -Force
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $content.access.Remove('environmentAdmin')
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
    }

    It 'show why nothing was read, without sending anything: <Name> <Case>' -ForEach @(
        @{ Name = 'Get-D365EnvironmentDetail.ps1'; Case = 'Overview'; Arguments = @{ Environment = 'UAT' } }
        @{ Name = 'Get-D365EnvironmentDetail.ps1'; Case = 'Operations'; Arguments = @{ Environment = 'UAT'; Show = 'Operations' } }
        @{ Name = 'Compare-D365Environment.ps1'; Case = ''; Arguments = @{ Environment = 'UAT'; With = 'PROD' } }
        @{ Name = 'Test-D365EnvironmentPlan.ps1'; Case = 'copy'; Arguments = @{ Source = 'PROD'; Target = 'UAT' } }
        @{ Name = 'Test-D365EnvironmentPlan.ps1'; Case = 'create'; Arguments = @{ Name = 'Contoso UAT2' } }
        @{ Name = 'Get-D365License.ps1'; Case = 'Licenses'; Arguments = @{} }
        @{ Name = 'Get-D365License.ps1'; Case = 'Storage'; Arguments = @{ Show = 'Storage' } }
        @{ Name = 'Get-D365License.ps1'; Case = 'BusinessCentral'; Arguments = @{ Show = 'BusinessCentral' } }
    ) {
        $output = @(& (Join-Path $scriptsFolder $Name) -ProjectFolder $folder @Arguments)
        $output.Count | Should -Be 1
        $output[0].Status | Should -Be 'not-configured'
        $output[0].Note | Should -BeLike '*access.environmentAdmin*'
    }

    It 'refuse options that belong to another view' {
        { & (Join-Path $scriptsFolder 'Get-D365EnvironmentDetail.ps1') -ProjectFolder $folder -Environment UAT -Text 'x' } | Should -Throw -ExpectedMessage '*Nothing was sent.'
        { & (Join-Path $scriptsFolder 'Get-D365License.ps1') -ProjectFolder $folder -Show Storage -All } | Should -Throw -ExpectedMessage '*Nothing was sent.'
    }
}

Describe 'Compare-VersionText' {
    It 'compares <First> with <Second>' -ForEach @(
        @{ First = '10.0.49.10'; Second = '10.0.49.9'; Expected = 1 }, @{ First = '1.0.0.0'; Second = '1.0.0.0'; Expected = 0 }
        @{ First = '2.3.4'; Second = '2.10.0'; Expected = -1 }, @{ First = 'preview'; Second = '1.0'; Expected = $null }
    ) { Compare-VersionText -First $First -Second $Second | Should -Be $Expected }
}
