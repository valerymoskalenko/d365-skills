#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DualWrite', 'DualWriteState') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }

    $gateway = 'projectmanagementservice.test-1.gateway.contoso.island.powerapps.com'
    $management = "$gateway/api/DualWriteManagement/1.0"
    $environmentList = 'api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments'
    $foMaps = 'contoso-uat.operations.dynamics.com/data/DualWriteProjectConfigurations'
    $runtime = 'contoso-uat.crm.dynamics.com/api/data/v9.2/msdyn_dualwriteruntimeconfigs'
    $connectionSet = "$gateway/api/ConnectionSet/00000000-0000-0000-0000-0000000000c2"
    $customers = '00000000-0000-0000-0000-0000000000a1'
    $vendors = '00000000-0000-0000-0000-0000000000a2'
    # A link to an error file, as the service sends it. Neither the host nor the key may ever be shown or saved.
    $errorLink = 'https://contosofake.blob.core.windows.net/errors/file.txt?sv=1&sig=notarealkey'

    function New-Answer {
        param([object]$Body, [int]$Code = 200, [string]$Type = 'application/json; charset=utf-8', [string]$Raw)
        return [pscustomobject]@{
            StatusCode = $Code; Headers = @{ 'Content-Type' = @($Type) }
            Content = $PSBoundParameters.ContainsKey('Raw') ? $Raw : (ConvertTo-Json -InputObject $Body -Depth 30 -Compress)
        }
    }
    function Set-TestService {
        # Answers by "host/path". Anything else is HTTP 404.
        param([hashtable]$Answers)
        $global:DwTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:DwTestTokens = [System.Collections.Generic.List[string]]::new()
        $global:DwTestAnswers = $Answers
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { $global:DwTestTokens.Add("$Resource as $($SignIn.Alias)"); "token for $Resource" }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:DwTestUris.Add($Uri)
            if ($Method -ne 'GET' -or $Body) { throw "not a read: $Method $Uri" }
            $path = $Uri.AbsolutePath
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match([uri]::UnescapeDataString($Uri.Query), "EntitySetName eq '([^']+)'").Groups[1].Value
                return [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }; Content = "{`"value`":[{`"EntitySetName`":`"$name`"}]}" }
            }
            $answer = $global:DwTestAnswers["$($Uri.Host)$path"]
            if ($answer) { return $answer }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"error":{"message":"no"}}' }
        }
    }

    function New-Map {
        param([string]$Name, [string]$FinanceOperations, [string]$Dataverse, [string]$State = '4', [string]$Id, [string]$Author = 'Microsoft Dynamics 365',
            [int[]]$Version = @(1, 0, 0, 1), [object[]]$Requests = @(), [switch]$Deleted)
        $template = @{ id = '00000000-0000-0000-0000-0000000000f1'; author = $Author; version = @{ major = $Version[0]; minor = $Version[1]; build = $Version[2]; revision = $Version[3] } }
        $detail = @{ tid = $template.id; tName = $Name; template = $template; templates = @($template); state = $State; actions = @('4', '5'); lastRequests = $Requests; isProjectDeleted = [bool]$Deleted }
        if ($Id) { $detail.pid = $Id }
        return @{ leftEntity = @{ targetType = 'AX'; name = $FinanceOperations }; rightEntity = @{ targetType = 'CRM'; name = $Dataverse }; detail = $detail }
    }
    function New-Request {
        param([string]$Action = '3', [string]$State = '2', [string]$Date = '2026-01-10T08:00:00.123Z', [string]$Message, [string]$Link)
        return @{ requestId = '00000000-0000-0000-0000-0000000000e1'; action = $Action; state = $State; createdOn = $Date; errorMessage = $Message; errorUri = $Link }
    }
    function New-MapList {
        return @(
            New-Map -Name 'accounts - Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers -Requests @(
                New-Request -Action '4' -Date '2026-01-09T08:00:00Z'
                New-Request -Action '3' -State '3' -Message "Copying pre-existing data completed with Errors.`nSee $errorLink" -Link $errorLink)
            New-Map -Name 'msdyn_vendors - Vendors V2' -FinanceOperations 'Vendors V2' -Dataverse 'msdyn_vendors' -State '1' -Id $vendors -Author 'Contoso' -Version 7, 0, 0, 2 -Requests @(New-Request -Action '4')
            New-Map -Name 'msdyn_sites - Sites' -FinanceOperations 'Sites' -Dataverse 'msdyn_sites' -State '6'
        )
    }
    function New-Schema {
        param([string]$Name, [string[]]$Fields, [string[]]$Key, [string]$PrimaryKey)
        $keys = @(@{ name = 'userKeys'; fields = $Key; isIntegrationKey = $true; isPrimaryKey = $false })
        if ($PrimaryKey) { $keys = @(@{ name = 'Primary'; fields = @($PrimaryKey); isIntegrationKey = $false; isPrimaryKey = $true }) + $keys }
        return @{
            name = $Name; refreshState = 'Full'; keys = $keys; owner = 'owner@contoso.com'; authorizedUsers = @(@{ user = 'owner@contoso.com' })
            fields = @($Fields | ForEach-Object { @{ name = $_; typeDetails = @{ type = 'String' } } })
        }
    }
    function New-SchemaSet {
        return @(
            @{ targetType = 'AX'; name = 'contoso-uat.operations.dynamics.com'; environmentInfo = 'https://contoso-uat.operations.dynamics.com'; schemas = @(
                    New-Schema -Name 'Customers V3' -Fields 'CUSTOMERACCOUNT', 'NAMEALIAS' -Key 'CustomerAccount'
                    New-Schema -Name 'Vendors V2' -Fields 'VENDORACCOUNTNUMBER' -Key 'VendorAccountNumber') }
            @{ targetType = 'CRM'; name = 'contoso-uat.crm.dynamics.com'; schemas = @(
                    New-Schema -Name 'accounts' -Fields 'accountnumber', 'name', 'msdyn_company.cdm_companycode' -Key 'accountnumber', 'msdyn_company.cdm_companycode' -PrimaryKey 'accountid'
                    New-Schema -Name 'msdyn_vendors' -Fields 'msdyn_vendoraccountnumber' -Key 'msdyn_vendoraccountnumber' -PrimaryKey 'msdyn_vendorid') }
        )
    }
    function New-ConnectionSet {
        param([string[]]$Companies = @('usmf', 'gbsi'))
        $schemas = New-SchemaSet
        return @{
            name = '00000000-0000-0000-0000-0000000000c2'; owner = 'owner@contoso.com'; tenant = '00000000-0000-0000-0000-000000000001'
            environments = @{ 'contoso-uat.operations.dynamics.com' = $schemas[0]; 'contoso-uat.crm.dynamics.com' = $schemas[1] }
            dualWriteDetail = @{
                alertSettings = @(@{ action = 'alerts@contoso.com' })
                legalEntityMappings = @{ mappings = @($Companies | ForEach-Object { @{ left = @{ name = $_; id = $_ }; right = @{ name = $_; id = $_ } } }) }
            }
        }
    }
    function New-Field {
        param([string]$Source, [string]$Destination, [string]$Direction = '3', [object[]]$Transforms = @())
        return @{ syncDirection = $Direction; sourceField = $Source; destinationField = $Destination; valueTransforms = $Transforms; isSystemGenerated = $false }
    }
    function New-MappingAnswer {
        param([string]$FinanceOperations = 'Customers V3', [string]$Dataverse = 'accounts', [object[]]$Fields, [string]$Filter = '', [string]$DataverseFilter = '')
        if (-not $Fields) { $Fields = @(New-Field 'CUSTOMERACCOUNT' 'accountnumber') }
        return @{
            name = 'DWM-1'; owner = 'owner@contoso.com'; environments = @(New-SchemaSet)
            entityMappingTasks = @(@{ legs = @(@{ sourceSchema = $FinanceOperations; destinationSchema = $Dataverse; sourceFilter = $Filter; reversedSourceFilter = $DataverseFilter; fieldMappings = $Fields }) })
        }
    }
    function New-Workspace {
        # A complete environment with two started maps and one that was never started.
        $list = New-MapList
        return @{
            $environmentList = New-Answer @{ value = @(
                    @{ name = '00000000-0000-0000-0000-000000000009'; properties = @{ displayName = 'Other'; linkedAppMetadata = @{ url = 'https://fabrikam.operations.dynamics.com' }; cluster = @{ uriSuffix = 'wrong.gateway.contoso.island' } } }
                    @{ name = '00000000-0000-0000-0000-000000000003'; properties = @{ displayName = 'UAT'; linkedAppMetadata = @{ url = 'https://contoso-uat.operations.dynamics.com/' }; cluster = @{ uriSuffix = 'test-1.gateway.contoso.island' } } }
                ) }
            "$management/Environments" = New-Answer @(, @{ cid = '00000000-0000-0000-0000-0000000000c1'; cname = '00000000-0000-0000-0000-0000000000c2'; targetType = 'CRM' })
            "$management/Entities" = New-Answer $list
            $connectionSet = New-Answer (New-ConnectionSet)
            "$management/$customers/FieldMappings" = New-Answer (New-MappingAnswer -Filter 'AccountType == 1' -DataverseFilter 'accounttype eq 3')
            "$management/$vendors/FieldMappings" = New-Answer (New-MappingAnswer -FinanceOperations 'Vendors V2' -Dataverse 'msdyn_vendors' -Fields @(New-Field 'VENDORACCOUNTNUMBER' 'msdyn_vendoraccountnumber'))
            $foMaps = New-Answer @{ value = @(
                    @{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Enabled'; AsyncMode = 'RequiredSync'; QueryFilterExpression = 'AccountType == 1'; FieldMap = (ConvertTo-Json -Compress -Depth 10 -InputObject @(New-Field 'CUSTOMERACCOUNT' 'accountnumber')) }
                    @{ ProjectName = 'p1_del'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Enabled'; FieldMap = '' }
                ) }
            $runtime = New-Answer @{ value = @(@{ msdyn_internalentityname = 'account'; msdyn_externalentityname = 'Customers V3'; statecode = 0
                        msdyn_unsecure = (ConvertTo-Json -Compress -Depth 10 -InputObject @{ ProjectId = 'p1'; TenantId = '00000000-0000-0000-0000-000000000001'; DiCallbackUri = $errorLink; SourceEntityName = 'accounts'; DestinationEntityName = 'Customers V3'
                                DualWriteAlertSettings = @(@{ emailids = 'alerts@contoso.com' }); FieldMappings = @(@{ sourceField = 'accountnumber'; destinationField = 'CUSTOMERACCOUNT'; valueTransforms = @() }) }) }) }
        }
    }
    function Get-TestConfig {
        param([scriptblock]$Change)
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        if ($Change) { & $Change $content }
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
        return Get-D365ProjectConfig -Path $folder
    }
    function Get-AllText {
        param([object]$Value)
        return ConvertTo-Json -InputObject $Value -Depth 20 -Compress
    }
    $noSecret = 'sig=|blob\.core|notarealkey|owner@contoso|alerts@contoso|DiCallbackUri'
}

AfterAll {
    Remove-Variable -Name DwTestUris, DwTestTokens, DwTestAnswers, DwTestMinutes -Scope Global -ErrorAction SilentlyContinue
}

Describe 'The requests to the dual-write workspace' {
    BeforeEach { $config = Get-TestConfig }

    It 'finds the host from the cluster of this environment, and sends the data account''s token only there' {
        Set-TestService (New-Workspace)
        $session = New-D365DualWriteSession -Config $config -Environment 'UAT'
        $session.Host | Should -Be 'contoso-uat.operations.dynamics.com'
        $session.Account | Should -Be 'consultant@contoso.com'
        ($session | ConvertTo-Json) | Should -Not -Match 'token'
        $global:DwTestUris[-1].AbsoluteUri | Should -BeExactly "https://$management/Environments?targetType=AX&identifier=contoso-uat.operations.dynamics.com"
        $global:DwTestTokens | Should -Be @('https://service.powerapps.com/ as service', 'https://IntegratorApp.com as personal')
        $null = Invoke-D365DualWriteRead -Session $session -Read Maps
        $global:DwTestUris[-1].AbsoluteUri | Should -BeExactly "https://$management/Entities?targetType=AX&cid=00000000-0000-0000-0000-0000000000c1"
        Remove-D365DualWriteSession -Session $session
        { Invoke-D365DualWriteRead -Session $session -Read Maps } | Should -Throw '*session is closed*'
    }

    It 'never sends the token to a host from a cluster name such as <Suffix>' -ForEach @(
        @{ Suffix = 'evil.example.com/' }, @{ Suffix = 'evil.example.com/x?y=' }, @{ Suffix = 'a@evil.example.com:443/' }, @{ Suffix = 'one' }, @{ Suffix = '' }, @{ Suffix = "a.b`n" }
    ) {
        $answers = New-Workspace
        $answers[$environmentList] = New-Answer @{ value = @(@{ name = 'x'; properties = @{ linkedAppMetadata = @{ url = 'https://contoso-uat.operations.dynamics.com' }; cluster = @{ uriSuffix = $Suffix } } }) }
        Set-TestService $answers
        $problem = { New-D365DualWriteSession -Config $config -Environment 'UAT' } | Should -Throw -PassThru
        Get-D365ErrorStatus -ErrorRecord $problem | Should -Be 'not-available'
        $global:DwTestUris.Count | Should -Be 1
        $global:DwTestTokens | Should -Not -Contain 'https://IntegratorApp.com as personal'
    }

    It 'says that the environment isn''t in the list, which is not the same as "not linked"' {
        $answers = New-Workspace
        $answers[$environmentList] = New-Answer @{ value = @() }
        Set-TestService $answers
        $problem = { New-D365DualWriteSession -Config $config -Environment 'UAT' } | Should -Throw -PassThru
        Get-D365ErrorStatus -ErrorRecord $problem | Should -Be 'not-found'
        $problem.Exception.Message | Should -BeLike '*administrator role*only some environments*'
    }

    It 'says that the environment has no link when the workspace has none' {
        $answers = New-Workspace
        $answers["$management/Environments"] = New-Answer -Raw '[]'
        Set-TestService $answers
        $problem = { New-D365DualWriteSession -Config $config -Environment 'UAT' } | Should -Throw -PassThru
        Get-D365ErrorStatus -ErrorRecord $problem | Should -Be 'not-linked'
    }

    It 'stops with not-available for a link in another form: <Raw>' -ForEach @(
        @{ Raw = '{"value":[]}' }, @{ Raw = '[{"cid":"1/../Start","cname":"x"}]' }, @{ Raw = 'null' }, @{ Raw = '"text"' }
    ) {
        $answers = New-Workspace
        $answers["$management/Environments"] = New-Answer -Raw $Raw
        Set-TestService $answers
        $problem = { New-D365DualWriteSession -Config $config -Environment 'UAT' } | Should -Throw -PassThru
        Get-D365ErrorStatus -ErrorRecord $problem | Should -Be 'not-available'
    }

    It 'refuses a map ID that isn''t a GUID, a missing one, and one that isn''t needed, before sending' {
        Set-TestService (New-Workspace)
        $session = New-D365DualWriteSession -Config $config -Environment 'UAT'
        $count = $global:DwTestUris.Count
        { Invoke-D365DualWriteRead -Session $session -Read FieldMappings -MapId '../Start' } | Should -Throw '*Nothing was sent*'
        { Invoke-D365DualWriteRead -Session $session -Read InitialSync } | Should -Throw '*Nothing was sent*'
        { Invoke-D365DualWriteRead -Session $session -Read Maps -MapId $customers } | Should -Throw '*Nothing was sent*'
        $global:DwTestUris.Count | Should -Be $count
    }

    It 'reads field mappings that come as JSON inside a JSON text' {
        $answers = New-Workspace
        $answers["$management/$customers/FieldMappings"] = New-Answer (ConvertTo-Json -InputObject (New-MappingAnswer) -Depth 20 -Compress)
        Set-TestService $answers
        $session = New-D365DualWriteSession -Config $config -Environment 'UAT'
        (Invoke-D365DualWriteRead -Session $session -Read FieldMappings -MapId $customers)['name'] | Should -Be 'DWM-1'
    }

    It 'reads a list that comes as JSON inside a JSON text, with every map' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer (ConvertTo-Json -InputObject (New-MapList) -Depth 20 -Compress)
        Set-TestService $answers
        (Get-D365DualWriteState -Config $config -Environment 'UAT').Maps | Should -Be 3
    }

    It 'finds the environment by its Dataverse address when the list has no F&O address' {
        $answers = New-Workspace
        $answers[$environmentList] = New-Answer @{ value = @(@{ name = 'x'; properties = @{ linkedEnvironmentMetadata = @{ instanceUrl = 'https://contoso-uat.crm.dynamics.com/' }; cluster = @{ uriSuffix = 'test-1.gateway.contoso.island' } } }) }
        Set-TestService $answers
        (New-D365DualWriteSession -Config $config -Environment 'UAT').Environment | Should -Be 'UAT'
    }

    It 'gets a new token when the old one ends in less than 5 minutes, and not before' {
        Set-TestService (New-Workspace)
        $global:DwTestMinutes = 60
        Mock -ModuleName D365Skills Get-D365AccessToken {
            $global:DwTestTokens.Add($Resource)
            $end = [DateTimeOffset]::UtcNow.AddMinutes($global:DwTestMinutes).ToUnixTimeSeconds()
            $claims = [Text.Encoding]::UTF8.GetBytes((@{ exp = $end } | ConvertTo-Json -Compress))
            'a.' + [Convert]::ToBase64String($claims).TrimEnd('=') + '.b'
        }
        $session = New-D365DualWriteSession -Config $config -Environment 'UAT'
        $null = Invoke-D365DualWriteRead -Session $session -Read Maps
        @($global:DwTestTokens | Where-Object { $_ -like '*IntegratorApp*' }).Count | Should -Be 1
        $global:DwTestMinutes = 3
        $session = New-D365DualWriteSession -Config $config -Environment 'UAT'
        $global:DwTestMinutes = 60
        1..2 | ForEach-Object { $null = Invoke-D365DualWriteRead -Session $session -Read Maps }
        @($global:DwTestTokens | Where-Object { $_ -like '*IntegratorApp*' }).Count | Should -Be 3
    }

    It 'names the role that is needed when access is denied' {
        $answers = New-Workspace
        $answers["$management/Environments"] = New-Answer -Raw '{}' -Code 403
        Set-TestService $answers
        $problem = { New-D365DualWriteSession -Config $config -Environment 'UAT' } | Should -Throw -PassThru
        Get-D365ErrorStatus -ErrorRecord $problem | Should -Be 'access-denied'
        $problem.Exception.Message | Should -BeLike '*system administrator role in both F&O and Dataverse*'
    }
}

Describe 'The state of the maps' {
    BeforeEach { $config = Get-TestConfig }

    It 'shows state, version, companies and the real error text, and no links or people' {
        Set-TestService (New-Workspace)
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Companies | Should -Be 'gbsi, usmf'
        $result.Maps | Should -Be 3
        $result.NeverStarted | Should -Be 1
        $result.States | Should -BeLike '*Stopped: 1*'
        $result.Rows.Map | Should -Be @('msdyn_vendors - Vendors V2', 'accounts - Customers V3')
        $customer = $result.Rows | Where-Object Map -Like 'accounts*'
        $customer.State | Should -Be 'Running'
        $customer.Version | Should -Be '1.0.0.1'
        $customer.Custom | Should -Be 'no'
        $customer.FinOpsStatus | Should -Be 'Enabled, deletes: Enabled'
        $customer.LastRequest | Should -Be 'Start, 2026-01-10 08:00 UTC: failed'
        $customer.Problem | Should -BeLike 'Copying pre-existing data completed with Errors. See https://contosofake.blob.core.windows.net/errors/file.txt?(hidden)'
        $vendor = $result.Rows | Where-Object Map -Like 'msdyn_vendors*'
        $vendor.State | Should -Be 'Stopped'
        $vendor.Custom | Should -Be 'yes'
        $vendor.Version | Should -Be '7.0.0.2'
        $vendor.FinOpsStatus | Should -Be 'no row'
        $vendor.Problem | Should -Be ''
        Get-AllText $result | Should -Not -Match 'sig=|notarealkey|owner@contoso|alerts@contoso'
        $result.Note | Should -BeLike '*Microsoft doesn''t document*'
    }

    It 'reads the F&O table before the workspace, and never asks for connection strings' {
        Set-TestService (New-Workspace)
        $null = Get-D365DualWriteState -Config $config -Environment 'UAT'
        "$($global:DwTestUris[0].Host)$($global:DwTestUris[0].AbsolutePath)" | Should -Be $foMaps
        ($global:DwTestUris | ForEach-Object { [uri]::UnescapeDataString($_.Query) }) -join ' ' | Should -Not -Match 'ConnectionString|msdyn_secure|PartitionMap|ExternalLookupUrls'
    }

    It 'lists maps that were never started only with All or Table' {
        Set-TestService (New-Workspace)
        (Get-D365DualWriteState -Config $config -Environment 'UAT' -Query @{ All = $true }).Rows.Count | Should -Be 3
        $one = Get-D365DualWriteState -Config $config -Environment 'UAT' -Query @{ Table = 'sites' }
        $one.Rows.Map | Should -Be 'msdyn_sites - Sites'
        $one.Rows[0].State | Should -Be 'Not running'
    }

    It 'names every known state, and shows a new code as a code' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @('1', '2', '3', '4', '5', '6', '9' | ForEach-Object { New-Map -Name "map $_" -FinanceOperations "E$_" -Dataverse "t$_" -State $_ -Id "00000000-0000-0000-0000-00000000000$_" })
        Set-TestService $answers
        $states = @{}
        (Get-D365DualWriteState -Config $config -Environment 'UAT').Rows | ForEach-Object { $states[$_.Map] = $_.State }
        $states['map 1'] | Should -Be 'Stopped'
        $states['map 2'] | Should -Be 'Initial sync running'
        $states['map 3'] | Should -Be 'Catching up'
        $states['map 4'] | Should -Be 'Running'
        $states['map 5'] | Should -Be 'Paused'
        $states['map 6'] | Should -Be 'Not running'
        $states['map 9'] | Should -Be 'code 9 (not known)'
    }

    It 'shows a new request code as a code, and doesn''t join F&O rows when two maps have the same tables' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @(
            New-Map -Name 'one' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers -Requests @(New-Request -Action '11')
            New-Map -Name 'two' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $vendors)
        Set-TestService $answers
        $rows = (Get-D365DualWriteState -Config $config -Environment 'UAT').Rows
        $rows[0].LastRequest | Should -BeLike 'Action code 11,*'
        $rows.FinOpsStatus | Should -Be @('several maps have these tables', 'several maps have these tables')
        $rows[1].LastRequest | Should -Be 'none'
    }

    It 'shows only F&O''s table, with the state "not read", when the workspace fails: <Case>' -ForEach @(
        @{ Case = 'another form'; Code = 200; Raw = '[{"maps":[]}]'; Expected = 'not-available' }
        @{ Case = 'an object instead of a list'; Code = 200; Raw = '{"value":[]}'; Expected = 'not-available' }
        @{ Case = '401'; Code = 401; Raw = '{}'; Expected = 'sign-in-required' }
        @{ Case = '403'; Code = 403; Raw = '{}'; Expected = 'access-denied' }
        @{ Case = '404'; Code = 404; Raw = '{}'; Expected = 'not-found' }
        @{ Case = '429 until the end'; Code = 429; Raw = '{}'; Expected = 'failed' }
    ) {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw $Raw -Code $Code
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be $Expected
        $result.Maps | Should -Be 'not read'
        $result.Companies | Should -Be 'not read'
        $result.Rows.Count | Should -Be 1
        $result.Rows[0].State | Should -Be 'not read'
        $result.Rows[0].FinOpsStatus | Should -Be 'Enabled, deletes: Enabled'
        $result.Note | Should -BeLike '*The state wasn''t read*'
    }

    It 'is a real empty list only when the workspace and F&O''s own table both have no maps' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '[]'
        $answers[$foMaps] = New-Answer @{ value = @() }
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Maps | Should -Be 0
        $result.Rows.Count | Should -Be 0
        $result.Note | Should -BeLike '*F&O''s own table has none either*'
    }

    It 'never shows 0 maps as a fact when F&O''s own table couldn''t be read: <Code>' -ForEach @(@{ Code = 403 }, @{ Code = 401 }) {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '[]'
        $answers[$foMaps] = New-Answer -Raw '{}' -Code $Code
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT' -Query @{ All = $true }
        $result.Status | Should -Be 'incomplete'
        $result.Maps | Should -BeLike 'not known:*'
        $result.States | Should -Be 'not known'
        $result.NeverStarted | Should -Be 'not known'
        $result.Companies | Should -Be 'gbsi, usmf'
        $result.FinOpsTable | Should -BeLike 'not read:*'
        $result.Note | Should -BeLike '*no map was ever set up*'
        $result.Note | Should -BeLike '*system administrator*F&O*Dataverse*'
        $result.Note | Should -BeLike '*Data management > Dual-write*'
    }

    It 'says that the sources disagree when the workspace lists no maps and F&O''s own table has some' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '[]'
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.Maps | Should -Be 'not read'
        $result.Rows.Count | Should -Be 1
        $result.Rows[0].Map | Should -Be 'Customers V3 <-> accounts'
        $result.Rows[0].State | Should -Be 'not read'
        $result.Note | Should -BeLike '*listed no maps, but F&O''s own table has 1*'
        $result.Note | Should -BeLike '*system administrator*'
    }

    It 'says so when a map runs without a row in F&O''s own table, and when F&O has a row without a started map' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @(
            New-Map -Name 'accounts - Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers
            New-Map -Name 'msdyn_vendors - Vendors V2' -FinanceOperations 'Vendors V2' -Dataverse 'msdyn_vendors' -Id $vendors
            New-Map -Name 'msdyn_sites - Sites' -FinanceOperations 'Sites' -Dataverse 'msdyn_sites' -State '6')
        $answers[$foMaps] = New-Answer @{ value = @(
                @{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Enabled'; FieldMap = '[]' }
                @{ ProjectName = 'p3'; InternalEntityName = 'Sites'; ExternalEntityName = 'msdyn_sites'; Status = 'Enabled'; FieldMap = '[]' }) }
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Note | Should -BeLike '*The two sources disagree*'
        $result.Note | Should -BeLike '*run, but F&O''s own table has no row for them: msdyn_vendors - Vendors V2.*'
        $result.Note | Should -BeLike '*without a started map in the workspace: Sites <-> msdyn_sites.*'
        $result.Note | Should -Not -BeLike '*accounts - Customers V3*'
        Set-TestService (New-Workspace)
        (Get-D365DualWriteState -Config $config -Environment 'UAT').Note | Should -Not -BeLike '*disagree*'
    }

    It 'is incomplete when only the companies can''t be read, and still shows the state' {
        $answers = New-Workspace
        $answers[$connectionSet] = New-Answer -Raw '{"environments":{}}'
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.Companies | Should -Be 'not read: not-available'
        $result.Rows.Count | Should -Be 2
    }

    It 'is incomplete when only F&O''s table can''t be read, and says so in every row' {
        $answers = New-Workspace
        $answers[$foMaps] = New-Answer -Raw '{}' -Code 403
        Set-TestService $answers
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'incomplete'
        $result.FinOpsTable | Should -BeLike 'not read: access-denied*'
        $result.Rows.FinOpsStatus | Should -Be @('not read', 'not read')
    }

    It 'refuses a map name with quotes before sending anything' {
        Set-TestService (New-Workspace)
        (Get-D365DualWriteState -Config $config -Environment 'UAT' -Query @{ Table = "a' or 1" }).Status | Should -Be 'config-error'
        $global:DwTestUris.Count | Should -Be 0
    }

    It 'says which account is missing, and doesn''t use another one' {
        $config = Get-TestConfig -Change { param($Content) $Content.access.Remove('environmentAdmin') }
        Set-TestService (New-Workspace)
        $result = Get-D365DualWriteState -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'not-configured'
        $result.Note | Should -BeLike '*access.environmentAdmin*'
        $result.Note | Should -BeLike '*same account as access.data*Power Platform admin center*'
        $result.Note | Should -BeLike '*access.dualWrite isn''t read*'
        $global:DwTestTokens | Should -Be @('https://contoso-uat.operations.dynamics.com as personal')
    }
}

Describe 'The initial sync of one map' {
    BeforeAll {
        function New-Leg {
            param([switch]$FromDataverse, [int]$Failed, [object[]]$Errors = @(), [hashtable]$More = @{})
            $leg = @{
                displayName = $FromDataverse ? 'From Dynamics 365 for Sales accounts to Dynamics 365 for Finance and Operations Customers V3 - usmf' : 'From Dynamics 365 for Finance and Operations Customers V3 to Dynamics 365 for Sales accounts - usmf'
                status = $Failed ? 'Warning' : 'Complete'; exportRecordCount = 100; exportRecordErrorCount = 0; importRecordsInsertedCount = 0
                importRecordsUpdatedCount = 100 - $Failed; importRecordsErrorCount = $Failed; importErrors = $Errors
                exportStarted = '2026-01-10T08:00:00Z'; importFinished = '2026-01-10T08:05:00Z'; exportUri = $errorLink; importErrorUri = $errorLink
            }
            foreach ($key in $More.Keys) { $leg[$key] = $More[$key] }
            return $leg
        }
        function New-Response {
            param([string]$Company = 'usmf', [string]$Run = '00000000-0000-0000-0000-0000000000b2', [string]$Date = '2026-01-10T08:00:00Z', [string]$Status = 'Completed', [object[]]$Legs = @(), [string]$TaskStatus = 'done')
            return @{
                initialSyncRequestId = $Run; legalEntityName = $Company; submittedOn = $Date; executionStatus = $Status; owner = 'owner@contoso.com'
                mappingExecutionJobDetails = @{ payloadBlobUrl = $errorLink }
                taskExecutionStatuses = @(@{ status = $TaskStatus; isRunning = $false; legs = $Legs })
            }
        }
        $syncPath = "$gateway/api/ProjectExecutionWithCompanies/$customers"
    }
    BeforeEach { $config = Get-TestConfig }

    It 'shows the counts per company and direction of the newest run only, and groups the error texts' {
        $failures = @(
            @{ recordId = 'C-001'; errorMessage = "`n The value 'CON-1' in field 'Primary contact' is not found in the related table 'Contacts'.`n" }
            @{ recordId = 'C-002'; errorMessage = "`n The value 'CON-2' in field 'Primary contact' is not found in the related table 'Contacts'.`n" }
            @{ recordId = 'C-003'; errorMessage = "Failed, see $errorLink" })
        $answers = New-Workspace
        $answers[$syncPath] = New-Answer @{ projectExecutionResponses = @(
                New-Response -Run '00000000-0000-0000-0000-0000000000b1' -Date '2026-01-02T08:00:00Z' -Status 'Error' -Legs @(New-Leg -Failed 50)
                New-Response -Company 'usmf' -Status 'Warning' -Legs @((New-Leg), (New-Leg -FromDataverse -Failed 30 -Errors $failures))
                New-Response -Company 'gbsi' -Legs @(New-Leg -More @{ importDetails = 'Import was skipped. There were zero entity exported' })
            ) }
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'ok'
        $result.Map | Should -Be 'accounts - Customers V3'
        $result.RunStatus | Should -Be 'Completed, Warning'
        $result.EarlierRuns | Should -Be 1
        $result.FailedRows | Should -Be 30
        $result.ListedErrors | Should -Be 3
        $result.Note | Should -BeLike '*lists only some failed rows*'
        $result.Rows.Count | Should -Be 3
        $result.Rows[1].Direction | Should -Be 'Dataverse to F&O'
        $result.Rows[1].Updated | Should -Be '70'
        $result.Rows[1].Failed | Should -Be '30'
        $result.Rows[2].Details | Should -BeLike 'Import was skipped*'
        $result.Errors.Count | Should -Be 2
        $result.Errors[0].Listed | Should -Be 2
        $result.Errors[0].Error | Should -Be "The value 'CON-1' in field 'Primary contact' is not found in the related table 'Contacts'."
        $result.Errors[0].Records | Should -Be 'C-001, C-002'
        $result.LastProblem | Should -BeLike 'Start, 2026-01-10 08:00 UTC: Copying*'
        Get-AllText $result | Should -Not -Match 'sig=|notarealkey|owner@contoso'
    }

    It 'shows a waiting run as waiting, never as "no errors"' {
        $answers = New-Workspace
        $answers[$syncPath] = New-Answer @{ projectExecutionResponses = @(New-Response -Status 'Running' -TaskStatus 'Pending') }
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'accounts - Customers V3' }
        $result.RunStatus | Should -Be 'Running'
        $result.Rows[0].Direction | Should -Be 'none started yet'
        $result.Rows[0].Failed | Should -Be 'not given'
        $result.Rows[0].Details | Should -Be 'The run is waiting. Pending'
    }

    It 'shows errors of the export, and a missing count as "not given"' {
        $answers = New-Workspace
        $answers[$syncPath] = New-Answer @{ projectExecutionResponses = @(New-Response -Status 'Warning' -Legs @(
                    New-Leg -FromDataverse -More @{ exportRecordCount = $null; exportErrors = @(@{ errorMessage = 'Warning:[DWCE0001] Export was skipped. Max lookup count supported in Initial Sync stage is 10. Current lookup count 17.' }) })) }
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Rows[0].Read | Should -Be 'not given'
        $result.FailedRows | Should -Be 0
        $result.ListedErrors | Should -Be 1
        $result.Errors[0].Error | Should -BeLike '*lookup count 17.'
    }

    It 'puts the same error for different records into one group, and says how many kinds aren''t shown' {
        $same = 1..5 | ForEach-Object { @{ recordId = "R$_"; errorMessage = "The project category TCN-$_-G0R0H does not exist." } }
        $different = 'a'..'z' | ForEach-Object { @{ recordId = $_; errorMessage = "Reason $_" } }
        $answers = New-Workspace
        $answers[$syncPath] = New-Answer @{ projectExecutionResponses = @(New-Response -Status 'Error' -Legs @(New-Leg -Failed 31 -Errors (@($same) + @($different)))) }
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Errors.Count | Should -Be 25
        $result.Errors[0].Listed | Should -Be 5
        $result.Errors[0].Records | Should -Be 'R1, R2, R3, R4, R5'
        $result.Note | Should -BeLike '*The errors have 27 kinds. Only the 25 most common are shown.*'
    }

    It 'says that no initial sync is recorded, with an empty list' {
        $answers = New-Workspace
        $answers[$syncPath] = New-Answer @{ projectExecutionResponses = @() }
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'ok'
        $result.RunStatus | Should -Be 'no initial sync is recorded'
        $result.EarlierRuns | Should -Be 0
    }

    It 'stops with not-available when the answer has another form: <Raw>' -ForEach @(
        @{ Raw = '{"runs":[]}' }, @{ Raw = '{"projectExecutionResponses":"none"}' }, @{ Raw = '{"projectExecutionResponses":[{"executionStatus":"Error"}]}' }, @{ Raw = '[]' }
    ) {
        $answers = New-Workspace
        $answers[$syncPath] = New-Answer -Raw $Raw
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'not-available'
        $result.FailedRows | Should -Be 'not read'
        $result.Rows.Count | Should -Be 0
    }

    It 'sends no request for a map that was never started, and always says that catch-up errors aren''t read' {
        Set-TestService (New-Workspace)
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'sites' }
        $result.RunStatus | Should -Be 'none: this map was never started'
        $result.CatchUpErrors | Should -BeLike 'not read*'
        @($global:DwTestUris | Where-Object AbsolutePath -Like '*ProjectExecution*').Count | Should -Be 0
    }

    It 'asks which map when several fit, and doesn''t choose' {
        Set-TestService (New-Workspace)
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'V' }
        $result.Status | Should -Be 'several-found'
        $result.Note | Should -BeLike '*accounts - Customers V3 (Running)*'
        (Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'nothing like it' }).Status | Should -Be 'not-found'
        (Get-D365DualWriteInitialSync -Config $config -Environment 'UAT').Status | Should -Be 'config-error'
    }

    It 'shows the tables when two maps have the same name, so that one can be chosen' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @(
            New-Map -Name 'Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers
            New-Map -Name 'Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'contacts' -Id $vendors)
        $answers["$gateway/api/ProjectExecutionWithCompanies/$vendors"] = New-Answer @{ projectExecutionResponses = @() }
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'several-found'
        $result.Note | Should -BeLike '*Customers V3 <-> accounts*Customers V3 <-> contacts*'
        $one = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3 <-> contacts' }
        $one.Status | Should -Be 'ok'
        @($global:DwTestUris | Where-Object AbsolutePath -Like "*ProjectExecutionWithCompanies/$vendors").Count | Should -Be 1
    }

    It 'doesn''t say "no map fits" when the workspace listed no maps at all' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '[]'
        Set-TestService $answers
        $result = Get-D365DualWriteInitialSync -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*listed no maps*system administrator*'
    }
}

Describe 'The check before a field is added' {
    BeforeAll {
        $customersEntity = 'contoso-uat.operations.dynamics.com/data/CustomersV3'
        $accountDefinition = "contoso-uat.crm.dynamics.com/api/data/v9.2/EntityDefinitions(LogicalName='account')"
    }
    BeforeEach { $config = Get-TestConfig }

    It 'says that the field can be mapped when dual-write knows it on both sides, and asks the products nothing' {
        Set-TestService (New-Workspace)
        $result = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'NameAlias'; DataverseField = 'name' }
        $result.Status | Should -Be 'ok'
        $result.CanBeMapped | Should -BeLike 'yes*'
        $result.AlreadyMapped | Should -Be 'no'
        $result.Rows.InDualWrite | Should -Be @('yes', 'yes')
        $result.Rows[0].FieldType | Should -Be 'String'
        @($global:DwTestUris | Where-Object Host -Like 'contoso-uat*').Count | Should -Be 0
    }

    It 'asks for a refresh of the entity list before the map is stopped, when the field is only in F&O' {
        $answers = New-Workspace
        $answers[$customersEntity] = New-Answer @{ value = @(@{ CustomerAccount = 'C-001'; ContosoInstructions = 'secret text' }) }
        Set-TestService $answers
        $result = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'CONTOSOINSTRUCTIONS' }
        $result.Status | Should -Be 'ok'
        $result.CanBeMapped | Should -Be 'not yet: see Next'
        $result.Rows[0].InDualWrite | Should -Be 'no'
        $result.Rows[0].InProduct | Should -Be 'yes'
        $result.Rows[0].ProductChecked | Should -Be 'public entity CustomersV3'
        $result.Rows[0].Next | Should -BeLike 'While the map still runs:*Refresh entity list*Refresh tables*'
        $result.Note | Should -BeLike '*Only one side was checked*'
        Get-AllText $result | Should -Not -Match 'secret text|C-001'
    }

    It 'says that a refresh doesn''t help when the field is in neither place' {
        $answers = New-Workspace
        $answers[$customersEntity] = New-Answer @{ value = @(@{ CustomerAccount = 'C-001' }) }
        $answers[$accountDefinition] = New-Answer @{ LogicalName = 'account'; EntitySetName = 'accounts' }
        $answers["$accountDefinition/Attributes"] = New-Answer @{ value = @(@{ LogicalName = 'accountnumber' }) }
        Set-TestService $answers
        $result = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'NOSUCHFIELD'; DataverseField = 'contoso_nosuchfield' }
        $result.Rows.InProduct | Should -Be @('no', 'no')
        $result.Rows.Next | Should -BeLike '*a refresh doesn''t help*'
    }

    It 'asks for Refresh tables when the column is only in Dataverse, and checks the first part of a lookup' {
        $answers = New-Workspace
        $answers[$accountDefinition] = New-Answer @{ LogicalName = 'account'; EntitySetName = 'accounts' }
        $answers["$accountDefinition/Attributes"] = New-Answer @{ value = @(@{ LogicalName = 'contoso_regionid' }) }
        Set-TestService $answers
        $result = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; DataverseField = 'contoso_regionid.contoso_code' }
        $result.Rows[0].InProduct | Should -Be 'yes'
        $result.Rows[0].ProductChecked | Should -Be 'column contoso_regionid of table account'
        $result.Rows[0].Next | Should -BeLike 'Stop the map, Refresh tables*still says no*'
    }

    It 'is incomplete, and never says "no", when the product can''t be read' {
        $answers = New-Workspace
        $answers[$accountDefinition] = New-Answer -Raw '{}' -Code 403
        Set-TestService $answers
        $result = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'NEWFIELD'; DataverseField = 'contoso_new' }
        $result.Status | Should -Be 'incomplete'
        $result.Rows[0].InProduct | Should -BeLike 'not read: not-found*-PublicEntity*'
        $result.Rows[1].InProduct | Should -BeLike 'not read: access-denied*'
        $result.Rows[0].Next | Should -BeLike 'Check first*'
    }

    It 'says "not read" for an F&O entity without rows, because then its field names aren''t known' {
        $answers = New-Workspace
        $answers['contoso-uat.operations.dynamics.com/data/MyCustomers'] = New-Answer @{ value = @() }
        Set-TestService $answers
        $result = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'NEWFIELD'; PublicEntity = 'MyCustomers' }
        $result.Rows[0].InProduct | Should -BeLike 'not read: the entity MyCustomers has no rows*'
    }

    It 'shows a field that is already mapped' {
        Set-TestService (New-Workspace)
        (Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'customeraccount' }).AlreadyMapped | Should -Be 'CUSTOMERACCOUNT -> accountnumber'
    }

    It 'stops for a map that was never started, for mappings of other tables, and for a wrong field name' {
        $answers = New-Workspace
        $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -FinanceOperations 'Other entity')
        Set-TestService $answers
        (Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'sites'; FoField = 'SITEID' }).Status | Should -Be 'wrong-state'
        $other = Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'NAMEALIAS' }
        $other.Status | Should -Be 'not-available'
        $other.CanBeMapped | Should -Be 'not known'
        (Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; FoField = 'A;B' }).Status | Should -Be 'config-error'
        (Test-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }).Status | Should -Be 'config-error'
    }
}

Describe 'The backup' {
    BeforeEach {
        $config = Get-TestConfig
        $target = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        function Get-BackupText { param([string]$Folder) (Get-ChildItem -LiteralPath $Folder -Recurse -File | Get-Content -Raw) -join "`n" }
    }

    It 'saves maps, fields, transforms, both filters, keys and versions in a new folder, without keys, links or people' {
        $answers = New-Workspace
        $transform = @{ transformType = 'ValueMap'; valueMap = [ordered]@{ '0' = $null; '1.10' = 'One' }; createValuesOnDestination = $true }
        $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -Filter 'AccountType == 1' -DataverseFilter 'accounttype eq 3' -Fields @((New-Field 'CUSTOMERACCOUNT' 'accountnumber'), (New-Field 'GROUP' 'group' '1' @($transform))))
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.Status | Should -Be 'ok'
        $result.MappingsSaved | Should -Be 2
        $result.NotSaved | Should -Be 0
        Split-Path $result.Folder -Leaf | Should -Match '\AContoso-UAT-\d{8}-\d{6}\z'
        $manifest = Get-Content -LiteralPath (Join-Path $result.Folder 'backup.json') -Raw | ConvertFrom-Json -AsHashtable
        $manifest.complete | Should -BeTrue
        $manifest.companies | Should -Be @('gbsi', 'usmf')
        $manifest.maps.Count | Should -Be 3
        $entry = $manifest.maps | Where-Object { $_.name -like 'accounts*' }
        $entry.dataverseKey | Should -Be 'accountnumber, msdyn_company.cdm_companycode'
        $entry.financeOperationsKey | Should -Be 'CustomerAccount'
        $entry.version | Should -Be '1.0.0.1'
        $entry.mapping | Should -Be 'saved'
        ($manifest.maps | Where-Object { $_.name -like '*Sites' }).mapping | Should -BeLike 'none:*'
        $entry.Keys | Should -Not -Contain 'source'
        $file = Get-Content -LiteralPath (Join-Path $result.Folder 'maps' $entry.file) -Raw | ConvertFrom-Json -AsHashtable
        $file.sourceFilter | Should -Be 'AccountType == 1'
        $file.reversedSourceFilter | Should -Be 'accounttype eq 3'
        $file.fieldMappings.Count | Should -Be 2
        $file.fieldMappings[1].valueTransforms[0].valueMap.Keys | Should -Be @('0', '1.10')
        $file.fieldMappings[1].valueTransforms[0].valueMap['0'] | Should -BeNullOrEmpty
        $tables = Get-Content -LiteralPath (Join-Path $result.Folder 'tables.json') -Raw | ConvertFrom-Json -AsHashtable
        $tables.FinanceOperations.maps.Count | Should -Be 2
        $tables.Dataverse.maps[0].fieldMappings[0].destinationField | Should -Be 'CUSTOMERACCOUNT'
        Get-BackupText $result.Folder | Should -Not -Match $noSecret
        Get-AllText $result | Should -Not -Match $noSecret
    }

    It 'never asks for a field with connection strings' {
        Set-TestService (New-Workspace)
        $null = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        ($global:DwTestUris | ForEach-Object { [uri]::UnescapeDataString($_.Query) }) -join ' ' | Should -Not -Match 'ConnectionString|msdyn_secure|PartitionMap|ExternalLookupUrls'
        foreach ($uri in $global:DwTestUris | Where-Object AbsolutePath -Match 'DualWriteProjectConfigurations|runtimeconfigs') { $uri.Query | Should -Match '\$select=' }
    }

    It 'doesn''t save a map with text that looks like a key, and names it' {
        $answers = New-Workspace
        $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -Fields @(New-Field 'X' 'y' '1' @(@{ transformType = 'Default'; defaultValue = 'Endpoint=sb://contoso;SharedAccessKey=notarealkey' })))
        $answers[$foMaps] = New-Answer @{ value = @(@{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Enabled'; QueryFilterExpression = 'AccountKey=notarealkey'; FieldMap = '[]' }) }
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Map | Should -Be 'accounts - Customers V3'
        $result.Rows[0].Mapping | Should -BeLike 'not saved: it has text that looks like a key*'
        $result.FinOpsTable | Should -BeLike 'incomplete*1 rows*'
        Get-BackupText $result.Folder | Should -Not -Match 'notarealkey'
    }

    It 'says for each map that wasn''t read why, and isn''t complete' {
        $answers = New-Workspace
        $answers["$management/$vendors/FieldMappings"] = New-Answer -Raw '{"fields":[]}'
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.Status | Should -Be 'incomplete'
        $result.MappingsSaved | Should -Be 1
        $result.Rows.Map | Should -Be 'msdyn_vendors - Vendors V2'
        $result.Rows[0].Mapping | Should -BeLike 'not read: not-available*'
        (Get-Content -LiteralPath (Join-Path $result.Folder 'backup.json') -Raw | ConvertFrom-Json).complete | Should -BeFalse
    }

    It 'stops after the first refused sign-in, and marks the rest as not read' {
        $answers = New-Workspace
        foreach ($map in $customers, $vendors) { $answers["$management/$map/FieldMappings"] = New-Answer -Raw '{}' -Code 401 }
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        @($global:DwTestUris | Where-Object AbsolutePath -Like '*FieldMappings').Count | Should -Be 1
        $result.NotSaved | Should -Be 2
        $result.Rows.Mapping | Should -Contain 'not read: stopped after sign-in-required'
    }

    It 'starts no new map after the time limit, and marks the rest as not read' {
        Set-TestService (New-Workspace)
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target; MaxMinutes = 0.00001 }
        $result.Status | Should -Be 'incomplete'
        $result.MappingsSaved | Should -Be 0
        $result.Rows.Count | Should -Be 2
        $result.Rows[0].Mapping | Should -BeLike 'not read: the time limit*'
        @($global:DwTestUris | Where-Object AbsolutePath -Like '*FieldMappings').Count | Should -Be 0
    }

    It 'reads running maps before stopped ones' {
        $answers = New-Workspace
        $list = New-MapList
        $answers["$management/Entities"] = New-Answer @($list[1], $list[2], $list[0])
        Set-TestService $answers
        $null = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        @($global:DwTestUris | Where-Object AbsolutePath -Like '*FieldMappings')[0].AbsolutePath | Should -BeLike "*$customers*"
    }

    It 'never writes into a folder that is already there' {
        Set-TestService (New-Workspace)
        InModuleScope DualWriteState -Parameters @{ Config = $config; Target = $target } {
            param($Config, $Target)
            Mock Test-Path { $true }
            $result = Save-D365DualWriteBackup -Config $Config -Environment 'UAT' -Query @{ Folder = $Target }
            $result.Status | Should -Be 'config-error'
            $result.Note | Should -BeLike '*already there*Nothing was sent*'
        }
        $global:DwTestUris.Count | Should -Be 0
    }

    It 'saves only the tables when the workspace can''t be read, and says what is missing' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '{"maps":[]}'
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.Status | Should -Be 'incomplete'
        $result.Maps | Should -Be 'not read'
        $result.FinOpsTable | Should -BeLike 'ok: 2 rows*'
        $result.Note | Should -BeLike '*not-available*only the tables*no states, versions, keys, Dataverse filters or stopped maps*'
    }

    It 'says in the answer and in the folder that the backup has the customer''s setup' {
        Set-TestService (New-Workspace)
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target; Quick = $true }
        $result.Note | Should -BeLike '*customer''s setup*source control*'
        (Get-Content -LiteralPath (Join-Path $result.Folder 'backup.json') -Raw | ConvertFrom-Json -AsHashtable).notice | Should -BeLike '*customer''s setup*source control*'
        (Get-Content -LiteralPath (Join-Path $result.Folder 'backup.json') -Raw) | Should -Not -Match 'readAs|@(?!OData)[a-z]+\.'   # nobody's address is saved
    }

    It 'doesn''t save "0 maps" as the workspace''s answer when the tables have maps or F&O''s table wasn''t read: <Case>' -ForEach @(
        @{ Case = 'the tables have maps'; Code = 200 }
        @{ Case = 'F&O 403'; Code = 403 }
    ) {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '[]'
        if ($Code -ne 200) { $answers[$foMaps] = New-Answer -Raw '{}' -Code $Code }
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.Status | Should -Be 'incomplete'
        $result.Maps | Should -BeLike 'not known:*'
        $result.Note | Should -BeLike '*listed no maps*system administrator*'
        $manifest = Get-Content -LiteralPath (Join-Path $result.Folder 'backup.json') -Raw | ConvertFrom-Json -AsHashtable
        $manifest.complete | Should -BeFalse
        $manifest.workspace.status | Should -Be 'incomplete'
    }

    It 'creates no folder when nothing could be read' {
        Set-TestService @{}
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike 'Nothing was read*'
        $result.FinOpsTable | Should -BeLike 'not read: not-found*'
        $result.MappingsSaved | Should -Be 'not read'
        Test-Path -LiteralPath $target | Should -BeFalse
    }

    It 'reads no field mappings in a quick backup, and says so' {
        Set-TestService (New-Workspace)
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target; Quick = $true }
        $result.Status | Should -Be 'ok'
        $result.MappingsSaved | Should -Be 0
        @($global:DwTestUris | Where-Object AbsolutePath -Like '*FieldMappings').Count | Should -Be 0
        $result.Note | Should -BeLike '*Quick:*not saved*'
    }

    It 'reads a missing filter as "no filter", and reports a new name that could be a renamed filter' {
        $answers = New-Workspace
        $mappings = New-MappingAnswer
        $leg = $mappings.entityMappingTasks[0].legs[0]
        $leg.Remove('sourceFilter')
        $leg.Remove('reversedSourceFilter')
        $leg.targetFilter = 'x'
        $answers["$management/$customers/FieldMappings"] = New-Answer $mappings
        Set-TestService $answers
        $result = Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }
        $result.MappingsSaved | Should -Be 2
        $result.Note | Should -BeLike '*didn''t save: targetFilter*a filter could be missing*'
    }

    It 'saves a default value that has a field on one side only' {
        $answers = New-Workspace
        $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -Fields @(@{ syncDirection = '1'; destinationField = 'statecode'; valueTransforms = @(@{ transformType = 'Default'; defaultValue = '0' }) }))
        Set-TestService $answers
        (Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }).MappingsSaved | Should -Be 2
    }

    It 'reports a new property of the field mappings instead of dropping it silently' {
        $answers = New-Workspace
        $field = New-Field 'CUSTOMERACCOUNT' 'accountnumber'
        $field.newRule = 'x'
        $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -Fields @($field))
        Set-TestService $answers
        (Save-D365DualWriteBackup -Config $config -Environment 'UAT' -Query @{ Folder = $target }).Note | Should -BeLike '*didn''t save: newRule*'
    }
}

Describe 'The comparison of two backups' {
    BeforeAll {
        function New-Backup {
            param([hashtable]$Answers, [hashtable]$Query = @{})
            Set-TestService $Answers
            $Query.Folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            return (Save-D365DualWriteBackup -Config (Get-TestConfig) -Environment 'UAT' -Query $Query).Folder
        }
    }

    It 'finds nothing between two backups of the same setup, and sends nothing' {
        $first = New-Backup (New-Workspace)
        $second = New-Backup (New-Workspace)
        $global:DwTestUris.Clear()
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $result.Status | Should -Be 'ok'
        $result.MapsCompared | Should -Be 2
        $result.MapsThatDiffer | Should -Be 0
        $result.NeverStarted | Should -Be 1
        $result.Companies | Should -Be 'the same: gbsi, usmf'
        $result.DataverseFilters | Should -Be 'compared'
        $result.Rows.Kind | Should -Be 'custom version'
        $global:DwTestUris.Count | Should -Be 0
    }

    It 'lists the differences first: maps, states, versions, keys, filters and fields' {
        $first = New-Backup (New-Workspace)
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @(
            New-Map -Name 'accounts - Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -State '5' -Id $customers -Version 1, 0, 0, 5 -Author 'Contoso'
            New-Map -Name 'extra' -FinanceOperations 'Extra' -Dataverse 'contoso_extras' -Id $vendors)
        $set = New-ConnectionSet -Companies 'usmf'
        $set.environments['contoso-uat.crm.dynamics.com'].schemas[0].keys[1].fields = @('accountnumber')
        $answers[$connectionSet] = New-Answer $set
        $transform = @{ transformType = 'ValueMap'; valueMap = @{ a = '1' } }
        $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -Filter 'AccountType == 1' -DataverseFilter 'accounttype eq 4' -Fields @((New-Field 'CUSTOMERACCOUNT' 'accountnumber' '1'), (New-Field 'NEW' 'new' '3' @($transform))))
        $answers["$management/$vendors/FieldMappings"] = New-Answer (New-MappingAnswer -FinanceOperations 'Extra' -Dataverse 'contoso_extras')
        $second = New-Backup $answers
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $result.Companies | Should -Be 'different: gbsi, usmf here, usmf there'
        $result.Rows.Kind[0..1] | Should -Be @('map', 'map')
        ($result.Rows | Where-Object Map -EQ 'extra').Difference | Should -Be 'only there'
        ($result.Rows | Where-Object Map -EQ 'msdyn_vendors - Vendors V2').Here | Should -Be 'Stopped, 7.0.0.2 by Contoso'
        $mine = @{}
        $result.Rows | Where-Object Map -Like 'accounts*' | ForEach-Object { $mine[$_.Kind] = $_ }
        $mine['state'].There | Should -Be 'Paused'
        $mine['version'].There | Should -Be '1.0.0.5 by Contoso (custom)'
        $mine['integration key'].Difference | Should -Be 'integration key in Dataverse'
        $mine['filter'].Here | Should -Be 'accounttype eq 3'
        $mine['fields'].Difference | Should -Be '1 only there: NEW -> new (both ways). 1 other direction: CUSTOMERACCOUNT -> accountnumber (both ways here, F&O to Dataverse there)'
        $mine['fields'].Source | Should -Be 'workspace'
        $result.MapsThatDiffer | Should -Be 3
    }

    It 'ignores the order of value map entries, and never shows transform values' {
        $one = @{ transformType = 'ValueMap'; valueMap = [ordered]@{ a = 'value-one'; b = '2' } }
        $two = @{ transformType = 'ValueMap'; valueMap = [ordered]@{ b = '2'; a = 'value-one' } }
        $three = @{ transformType = 'ValueMap'; valueMap = [ordered]@{ b = '3'; a = 'value-one' } }
        $folders = foreach ($transform in $one, $two, $three) {
            $answers = New-Workspace
            $answers["$management/$customers/FieldMappings"] = New-Answer (New-MappingAnswer -Filter 'AccountType == 1' -DataverseFilter 'accounttype eq 3' -Fields @(New-Field 'GROUP' 'group' '3' @($transform)))
            New-Backup $answers
        }
        (Compare-D365DualWriteBackup -Backup $folders[0] -CompareWith $folders[1]).MapsThatDiffer | Should -Be 0
        $result = Compare-D365DualWriteBackup -Backup $folders[0] -CompareWith $folders[2]
        ($result.Rows | Where-Object Kind -EQ 'fields').Difference | Should -Be '1 other transform: GROUP -> group'
        Get-AllText $result | Should -Not -Match 'value-one'
    }

    It 'compares running maps from the tables when the mappings weren''t saved, and says so' {
        $first = New-Backup (New-Workspace) -Query @{ Quick = $true }
        $answers = New-Workspace
        $answers[$foMaps] = New-Answer @{ value = @(@{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Enabled'; QueryFilterExpression = ''; FieldMap = (ConvertTo-Json -Compress -Depth 10 -InputObject @((New-Field 'CUSTOMERACCOUNT' 'accountnumber'), (New-Field 'NEW' 'new'))) }) }
        $second = New-Backup $answers
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $mine = @($result.Rows | Where-Object Map -Like 'accounts*')
        $mine.Kind | Should -Be @('filter', 'fields')
        $mine.Source | Should -Be @('tables', 'tables')
        $mine[1].Difference | Should -Be 'F&O to Dataverse and both ways: 1 only there: NEW -> new (both ways)'
        $result.DataverseFilters | Should -Be 'not compared for 2 maps'
        # The stopped vendor map isn't in the tables, so it must never look the same.
        ($result.Rows | Where-Object Map -Like 'msdyn_vendors*' | Where-Object Kind -EQ 'not compared').Difference | Should -BeLike '*A stopped map can be missing there*'
        $result.NotCompared | Should -Be 1
        $result.Status | Should -Be 'incomplete'
    }

    It 'never compares two maps with the same two tables by the tables' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @(
            New-Map -Name 'one' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers
            New-Map -Name 'two' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -State '1' -Id $vendors)
        $first = New-Backup $answers -Query @{ Quick = $true }
        $second = New-Backup $answers -Query @{ Quick = $true }
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $result.Rows.Kind | Should -Be @('not compared', 'not compared')
        $result.Rows[0].Difference | Should -BeLike '*several maps have the same two tables*'
    }

    It 'keeps two maps with the same name apart by their tables, and compares each of them' {
        $build = {
            param([string]$ContactFilter)
            $answers = New-Workspace
            $answers["$management/Entities"] = New-Answer @(
                New-Map -Name 'Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers
                New-Map -Name 'Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'contacts' -Id $vendors)
            $answers["$management/$vendors/FieldMappings"] = New-Answer (New-MappingAnswer -Dataverse 'contacts' -Filter $ContactFilter)
            $answers
        }
        $first = New-Backup (& $build 'A == 1')
        $second = New-Backup (& $build 'A == 2')
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $result.MapsCompared | Should -Be 2
        $result.MapsThatDiffer | Should -Be 1
        $difference = $result.Rows | Where-Object Kind -EQ 'filter'
        $difference.Map | Should -Be 'Customers V3 (Customers V3 <-> contacts)'
        $difference.Here | Should -Be 'A == 1'
        $same = Compare-D365DualWriteBackup -Backup $first -CompareWith $first
        $same.MapsCompared | Should -Be 2
        $same.MapsThatDiffer | Should -Be 0
    }

    It 'doesn''t compare two maps with the same name and the same tables, and says so' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer @(
            New-Map -Name 'Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -Id $customers
            New-Map -Name 'Customers V3' -FinanceOperations 'Customers V3' -Dataverse 'accounts' -State '1' -Id $vendors)
        $answers["$management/$vendors/FieldMappings"] = New-Answer (New-MappingAnswer -Filter 'A == 2')
        $first = New-Backup $answers
        $second = New-Backup $answers
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $result.Status | Should -Be 'incomplete'
        $result.NotCompared | Should -Be 1
        $result.Rows[0].Kind | Should -Be 'not compared'
        $result.Rows[0].Difference | Should -BeLike '*same name and the same tables*'
    }

    It 'compares only the tables when a backup has no workspace' {
        $answers = New-Workspace
        $answers["$management/Entities"] = New-Answer -Raw '{}'
        $first = New-Backup $answers
        $answers[$foMaps] = New-Answer @{ value = @() }
        $answers[$runtime] = New-Answer @{ value = @() }
        $second = New-Backup $answers
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $second
        $result.Status | Should -Be 'incomplete'
        $result.Rows[0].Map | Should -Be 'Customers V3 <-> accounts'
        $result.Rows[0].Difference | Should -Be 'only here'
        $result.Note | Should -BeLike '*wasn''t read in the first backup and the second backup*states, versions*weren''t compared*'
    }

    It 'can narrow the comparison to one map, and refuses a folder that isn''t a backup' {
        $first = New-Backup (New-Workspace)
        $result = Compare-D365DualWriteBackup -Backup $first -CompareWith $first -Query @{ Table = 'vendors' }
        $result.MapsCompared | Should -Be 1
        (Compare-D365DualWriteBackup -Backup $first -CompareWith $first -Query @{ Table = 'nothing' }).Status | Should -Be 'not-found'
        (Compare-D365DualWriteBackup -Backup $first -CompareWith $TestDrive).Status | Should -Be 'config-error'
    }
}

Describe 'The scripts' {
    It 'show a summary first, and "not read" instead of an empty list' {
        $folder = Join-Path $TestDrive 'project'
        $null = New-Item -ItemType Directory -Path $folder -Force
        Copy-Item -LiteralPath $templatePath -Destination (Join-Path $folder 'd365-project.json')
        # "BC UAT" has no foUrl, so nothing is sent.
        $state = @(& (Join-Path $scriptsFolder 'Get-D365DualWriteState.ps1') -ProjectFolder $folder -Environment 'BC UAT')
        $state.Count | Should -Be 1
        $state[0].Project | Should -Be 'Contoso'
        $state[0].Status | Should -Be 'not-configured'
        $state[0].Maps | Should -Be 'not read'
        $backup = @(& (Join-Path $scriptsFolder 'Save-D365DualWriteBackup.ps1') -ProjectFolder $folder -Environment 'BC UAT' -OutFolder (Join-Path $TestDrive 'none'))
        $backup[0].Status | Should -Be 'not-configured'
        $compare = @(& (Join-Path $scriptsFolder 'Compare-D365DualWriteBackup.ps1') -Backup $folder -CompareWith $folder)
        $compare[0].Status | Should -Be 'config-error'
    }
}
