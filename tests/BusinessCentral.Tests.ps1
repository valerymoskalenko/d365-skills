#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
    $tenantId = '00000000-0000-0000-0000-000000000001'
    $firstId = '00000000-0000-0000-0000-0000000000a1'
    $secondId = '00000000-0000-0000-0000-0000000000a2'
    $base = "https://api.businesscentral.dynamics.com/v2.0/$tenantId/UAT"

    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$Content = '{"value":[]}')
        return [pscustomobject]@{ StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @('application/json') } }
    }
    function Get-ErrorFrom {
        param([Parameter(Mandatory)][scriptblock]$Action)
        try { $null = & $Action } catch { return $_ }
        throw 'An error was expected.'
    }
    $companies = @{ value = @(
            @{ id = $firstId; name = 'CRONUS USA, Inc.'; displayName = 'Demo' }
            @{ id = $secondId; name = "Contoso's Shop"; displayName = 'Demo' }
            @{ id = '00000000-0000-0000-0000-0000000000a3'; name = 'Fabrikam'; displayName = 'Fabrikam Ltd' }
        ) } | ConvertTo-Json -Depth 4
}

AfterAll { Remove-Variable -Name BcTest -Scope Global -ErrorAction Ignore }

Describe 'Business Central in the configuration' {
    It 'reads the environment name and the usual company' {
        $environment = (Get-D365ProjectConfig -Path $templatePath).Environments | Where-Object Name -EQ 'BC UAT'
        $environment.BcEnvironment | Should -BeExactly 'UAT'
        $environment.BcCompany | Should -BeExactly 'CRONUS USA, Inc.'
        (Get-D365ProjectConfig -Path $templatePath).ExtraKeys | Should -Not -Contain 'environments[BC UAT].bcEnvironment'
    }

    It 'refuses "<Value>" as an environment name' -ForEach @(
        @{ Value = 'https://businesscentral.dynamics.com/contoso.com/UAT' }, @{ Value = 'UAT/../Production' }, @{ Value = '1UAT' }
        @{ Value = 'UAT?x=1' }, @{ Value = 'A name' }, @{ Value = 'A' * 31 }
    ) {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $config = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $config.environments[2].bcEnvironment = $Value
        $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
        { Get-D365ProjectConfig -Path $folder } | Should -Throw '*bcEnvironment must be the name of the environment*'
    }
}

Describe 'Conditions for Business Central' {
    It 'converts "<Condition>"' -ForEach @(
        @{ Condition = 'displayName contains text:a*b'; Expected = "contains(displayName,'a*b')" }
        @{ Condition = "displayName eq text:O'Brien"; Expected = "displayName eq 'O''Brien'" }
        @{ Condition = 'status eq text:Open'; Expected = "status eq 'Open'" }
        # A field with a date refuses a time, and a field with a time refuses a date.
        @{ Condition = 'postingDate eq date:2026-01-31'; Expected = '(postingDate ge 2026-01-31 and postingDate lt 2026-02-01)' }
        @{ Condition = 'lastModifiedDateTime ge date:2026-01-31'; Expected = 'lastModifiedDateTime ge 2026-01-31T00:00:00Z' }
        @{ Condition = 'lastDateTimeModified lt date:2026-01-31'; Expected = 'lastDateTimeModified lt 2026-01-31T00:00:00Z' }
        @{ Condition = 'systemModifiedAt gt date:2026-01-31'; Expected = 'systemModifiedAt ge 2026-02-01T00:00:00Z' }
        @{ Condition = 'sentDate ge datetime:2026-01-31T10:00:00Z'; Expected = 'sentDate ge 2026-01-31T10:00:00Z' }
        @{ Condition = 'Flat ge date:2026-01-31'; Expected = 'Flat ge 2026-01-31' }
    ) {
        ConvertTo-ODataCondition -Condition $Condition -System BusinessCentral | Should -BeExactly $Expected
    }

    It 'keeps time fields as they were in the other systems' {
        ConvertTo-ODataCondition -Condition 'lastDateTime ge date:2026-01-31' -System Dataverse | Should -BeExactly 'lastDateTime ge 2026-01-31'
        { ConvertTo-ODataCondition -Condition 'status eq enum:Status.Open' -System BusinessCentral } | Should -Throw "*isn't a valid enum*"
    }
}

Describe 'Reading Business Central' {
    BeforeEach {
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $global:BcTest = @{ Companies = New-TestResponse -Content $companies; Answer = New-TestResponse; Sent = [Collections.Generic.List[object]]::new() }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:BcTest.Sent.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Method = $Method; Prefer = $Prefer })
            if ($Uri.AbsolutePath.EndsWith('/api/v2.0/companies') -and $Uri.Query.Contains('displayName')) { $global:BcTest.Companies } else { $global:BcTest.Answer }
        }
        $config = Get-D365ProjectConfig -Path $templatePath
        $session = New-D365DataSession -Config $config -Environment 'BC UAT' -System BusinessCentral
    }

    It 'gets a token for Business Central, and shows the environment instead of only the shared host' {
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly -ParameterFilter {
            $Resource -ceq 'https://api.businesscentral.dynamics.com' -and $SignIn.TenantId -eq '00000000-0000-0000-0000-000000000001'
        }
        $session.Host | Should -Be 'api.businesscentral.dynamics.com, environment UAT'
        ($session | ConvertTo-Json) | Should -Not -BeLike '*test-token*'
    }

    It 'says which property is missing, before the token request' {
        $errorRecord = Get-ErrorFrom { New-D365DataSession -Config $config -Environment 'UAT' -System BusinessCentral }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'not-configured'
        $errorRecord.Exception.Message | Should -BeLike "*has no bcEnvironment in*"
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly   # only the one from BeforeEach
    }

    It 'reads one company by its ID in the address, with GET and pages' {
        $null = Invoke-D365DataRead -Session $session -Entity 'customers' -Company 'cronus usa, inc.' -Select 'number' -Top 5 -PageSize 3 `
            -Where 'displayName eq text:A&$top=999' -OrderBy 'number desc' -Count
        $global:BcTest.Sent.Count | Should -Be 2
        $global:BcTest.Sent.Method | Sort-Object -Unique | Should -Be 'GET'
        $global:BcTest.Sent[1].Uri | Should -BeExactly ("$base/api/v2.0/companies($firstId)/customers?`$top=6&`$select=number&`$filter=" +
            [uri]::EscapeDataString("displayName eq 'A&`$top=999'") + '&$orderby=number%20desc&$count=true')
        $global:BcTest.Sent[1].Prefer | Should -Be 'odata.maxpagesize=3'
        $session.Company | Should -Be "CRONUS USA, Inc. ($firstId)"
    }

    It 'reads the list of companies once, and finds a company by <Case>' -ForEach @(
        @{ Case = 'its ID'; Company = '00000000-0000-0000-0000-0000000000A2'; Id = '00000000-0000-0000-0000-0000000000a2' }
        @{ Case = 'a name with an apostrophe'; Company = "Contoso's Shop"; Id = '00000000-0000-0000-0000-0000000000a2' }
        @{ Case = 'its display name'; Company = 'Fabrikam Ltd'; Id = '00000000-0000-0000-0000-0000000000a3' }
    ) {
        foreach ($entity in 'customers', 'items') { $null = Invoke-D365DataRead -Session $session -Entity $entity -Company $Company -Top 1 }
        @($global:BcTest.Sent | Where-Object Uri -Like '*displayName*').Count | Should -Be 1
        $global:BcTest.Sent[-1].Uri | Should -BeExactly "$base/api/v2.0/companies($Id)/items?`$top=2"
    }

    It 'reads no rows when the company is <Case>' -ForEach @(
        @{ Case = 'unknown'; Company = 'Nobody'; Status = 'not-found'; Text = "*no company 'Nobody'*CRONUS USA, Inc. (*" }
        @{ Case = 'not clear'; Company = 'Demo'; Status = 'several-found'; Text = '*Several companies*CRONUS USA, Inc. (*Contoso*' }
    ) {
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $session -Entity 'customers' -Company $Company }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be $Status
        $errorRecord.Exception.Message | Should -BeLike $Text
        $global:BcTest.Sent.Count | Should -Be 1
    }

    It 'never takes an unreadable list of companies for "no such company": <Content>' -ForEach @(@{ Content = '{}' }, @{ Content = '{"value":"x"}' }) {
        $global:BcTest.Companies = New-TestResponse -Content $Content
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $session -Entity 'customers' -Company 'Fabrikam' }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'failed'
    }

    It 'reads <Case>' -ForEach @(
        @{ Case = 'a custom API'; Api = 'contoso/sales/v1.0'; Entity = 'orders'; Company = 'Fabrikam'
            Path = 'api/contoso/sales/v1.0/companies(00000000-0000-0000-0000-0000000000a3)/orders' }
        @{ Case = 'a published web service'; Api = 'ODataV4'; Entity = 'Chart_of_Accounts'; Company = 'Fabrikam'
            Path = 'ODataV4/Company(Id=00000000-0000-0000-0000-0000000000a3)/Chart_of_Accounts' }
        @{ Case = 'the list of APIs'; Api = 'microsoft/runtime/v1.0'; Entity = 'apicategoryroutes'; Company = ''; Path = 'api/microsoft/runtime/v1.0/apicategoryroutes' }
        @{ Case = 'the list of companies'; Api = ''; Entity = 'companies'; Company = ''; Path = 'api/v2.0/companies' }
    ) {
        $query = @{ Session = $session; Entity = $Entity; Api = $Api; Top = 1 }
        if ($Company) { $query.Company = $Company }
        $null = Invoke-D365DataRead @query
        $global:BcTest.Sent[-1].Uri | Should -BeExactly "$base/$Path`?`$top=2"
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'no company'; Query = @{ Entity = 'customers' }; Text = '*use -Company*' }
        @{ Case = 'all companies'; Query = @{ Entity = 'customers'; AllCompanies = $true }; Text = '*one company at a time*' }
        @{ Case = 'a company for the list of companies'; Query = @{ Entity = 'companies'; Company = 'Fabrikam' }; Text = '*Leave out -Company*' }
        @{ Case = 'an address as the entity'; Query = @{ Entity = 'companies(1)/customers'; Company = 'Fabrikam' }; Text = "*isn't a valid entity*" }
        @{ Case = 'an API that leaves the environment'; Query = @{ Entity = 'companies'; Api = '../../Production/api/v2.0' }; Text = "*isn't a valid API*" }
        @{ Case = 'dots in an API'; Query = @{ Entity = 'companies'; Api = '../../v2.0' }; Text = "*isn't a valid API*" }
        @{ Case = 'dots as the group'; Query = @{ Entity = 'companies'; Api = 'contoso/../v2.0' }; Text = "*isn't a valid API*" }
        @{ Case = 'an address as the API'; Query = @{ Entity = 'companies'; Api = 'https://example.com/a/v1.0' }; Text = "*isn't a valid API*" }
        @{ Case = 'an encoded API'; Query = @{ Entity = 'companies'; Api = 'a%2F..%2F/b/v1.0' }; Text = "*isn't a valid API*" }
    ) {
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $session @Query }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'config-error'
        $errorRecord.Exception.Message | Should -BeLike $Text
        $errorRecord.Exception.Message | Should -BeLike '*Nothing was sent.'
        $global:BcTest.Sent.Count | Should -Be 0
    }

    It 'refuses -Api for F&O and Dataverse' {
        $dataverse = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
        { Invoke-D365DataRead -Session $dataverse -Entity 'accounts' -Api 'v2.0' } | Should -Throw '*only for Business Central*'
        $global:BcTest.Sent.Count | Should -Be 0
    }

    It 'follows a link to the next page of the same company and entity' {
        $link = "$base/api/v2.0/companies($firstId)/items?`$top=1&aid=FIN&`$skiptoken=x"
        $null = Invoke-D365DataRead -Session $session -Entity 'items' -Company $firstId -Top 5 -PageSize 3 -NextLink $link
        $global:BcTest.Sent[-1].Uri | Should -BeExactly $link
    }

    It 'never sends the token to a link to <Case>' -ForEach @(
        @{ Case = 'another environment'; Find = '/UAT/'; Replace = '/Production/' }
        @{ Case = 'another company'; Find = '0000000000a1'; Replace = '0000000000a2' }
        @{ Case = 'another tenant'; Find = '/v2.0/00000000-0000-0000-0000-000000000001/'; Replace = '/v2.0/00000000-0000-0000-0000-000000000009/' }
        @{ Case = 'another host'; Find = 'api.businesscentral.dynamics.com'; Replace = 'example.com' }
    ) {
        $link = "$base/api/v2.0/companies($firstId)/items?`$skiptoken=x".Replace($Find, $Replace)
        { Invoke-D365DataRead -Session $session -Entity 'items' -Company $firstId -Top 5 -PageSize 3 -NextLink $link } | Should -Throw '*not followed*'
        @($global:BcTest.Sent | Where-Object Uri -Like '*skiptoken*').Count | Should -Be 0
    }

    It 'shows the rows and the company that was read' {
        $global:BcTest.Answer = New-TestResponse -Content '{"value":[{"@odata.etag":"x","number":"10000","balanceDue":10.50}]}'
        $result = Get-D365DataRow -Config $config -Environment 'BC UAT' -System BusinessCentral -Query @{ Entity = 'customers'; Company = 'Fabrikam'; Top = 5 }
        $result.Status | Should -Be 'ok'
        $result.Rows | Should -Be '{"number":"10000","balanceDue":10.50}'
        $result.Company | Should -BeLike 'Fabrikam (*a3)'
    }

    It 'finds entity names in the chosen API' {
        $global:BcTest.Answer = New-TestResponse -Content '{"value":[{"name":"salesInvoices"},{"name":"salesInvoiceLines"},{"name":"items"}]}'
        $result = Find-D365EntityName -Config $config -Environment 'BC UAT' -System BusinessCentral -Text 'sales invoice' -Api 'contoso/sales/v1.0'
        $result.Names | Should -Be @('salesInvoices', 'salesInvoiceLines')
        $global:BcTest.Sent[-1].Uri | Should -BeExactly "$base/api/contoso/sales/v1.0/"
    }
}

Describe 'The read-only connection' {
    It 'is asked for in Business Central (<Expected>), and only there' -ForEach @(
        @{ Uri = 'https://api.businesscentral.dynamics.com/v2.0/x/UAT/api/v2.0/companies'; Expected = 'ReadOnly' }
        @{ Uri = 'https://contoso.crm.dynamics.com/api/data/v9.2/accounts'; Expected = $null }
    ) {
        Mock -ModuleName D365Skills Invoke-WebRequest { [pscustomobject]@{ Header = $Headers.'Data-Access-Intent' } }
        InModuleScope D365Skills -Parameters @{ Address = $Uri } { (Send-HttpRequest -Uri $Address -Method GET -Token 'test-token').Header } | Should -Be $Expected
    }
}

Describe 'The list of Business Central environments' {
    BeforeEach {
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'uses the data account, and marks a production environment that the configuration calls non-production' {
        $global:BcTest = @{ Answer = New-TestResponse -Content '{"value":[{"name":"UAT","type":"production","countryCode":"US"},{"name":"Test","type":"sandbox"}]}' }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:BcTest.Answer }
        $result = Get-BcEnvironmentList -Config $config
        $result.Status | Should -Be 'ok'
        $result.ReadAs | Should -BeLike 'personal (*'
        $result.Environments.Environment | Should -Be @('UAT', 'Test')
        $result.Environments[0].InConfig | Should -Be 'BC UAT'
        $result.Environments[0].Finding | Should -BeLike 'Production in Business Central*'
        $result.Environments[1].Finding | Should -BeNullOrEmpty
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Uri.AbsoluteUri -ceq 'https://api.businesscentral.dynamics.com/environments/v1.1' }
    }

    It 'never shows a failed read as an empty list' {
        $global:BcTest = @{ Answer = New-TestResponse -StatusCode 403 }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:BcTest.Answer }
        (Get-BcEnvironmentList -Config $config).Status | Should -Be 'access-denied'
        $rows = @(& (Join-Path $scriptsFolder 'Get-BcEnvironment.ps1') -ProjectFolder $templatePath 6>$null)
        $rows.Count | Should -Be 1
        $rows[0].Environments | Should -Be 'not read'
    }
}

Describe 'Business Central links' {
    BeforeEach { Mock -ModuleName D365Skills Send-AnonymousRequest { throw 'must not be called' } }

    It 'reads the tenant, environment and company from <Url>, without asking a service' -ForEach @(
        @{ Url = 'https://businesscentral.dynamics.com/00000000-0000-0000-0000-000000000001/UAT?company=CRONUS%20USA%2C%20Inc.&page=9305'; Company = 'CRONUS USA, Inc.' }
        @{ Url = 'https://businesscentral.dynamics.com/00000000-0000-0000-0000-000000000001/UAT/?page=22&company=Fabrikam+Ltd'; Company = 'Fabrikam Ltd' }
        @{ Url = 'https://businesscentral.dynamics.com/00000000-0000-0000-0000-000000000001/UAT'; Company = '' }
    ) {
        $result = Get-D365ResourceTenant -Url $Url
        $result.Kind, $result.TenantId, $result.BcEnvironment, $result.BcCompany | Should -Be @('BusinessCentral', $tenantId, 'UAT', $Company)
    }

    It 'finds the tenant of a domain in the link' {
        Mock -ModuleName D365Skills Get-D365DomainTenant { '00000000-0000-0000-0000-000000000001' } -ParameterFilter { $Domain -eq 'contoso.com' }
        (Get-D365ResourceTenant -Url 'https://businesscentral.dynamics.com/contoso.com/Production').TenantId | Should -Be $tenantId
    }

    It 'asks for what is missing, and never guesses the tenant, for <Url>' -ForEach @(
        @{ Url = 'https://businesscentral.dynamics.com/?company=Fabrikam'; Text = "*Ask for the customer's domain and the environment name*" }
        @{ Url = 'https://businesscentral.dynamics.com/Production?company=Fabrikam'; Text = "*names the environment Production*Ask for the customer's domain*" }
        @{ Url = 'https://businesscentral.dynamics.com/contoso.com'; Text = '*not the environment. Ask for the environment name*' }
    ) {
        { Get-D365ResourceTenant -Url $Url } | Should -Throw $Text
    }

    It 'refuses <Url>' -ForEach @(
        @{ Url = 'https://businesscentral.dynamics.com/contoso.com/admin'; Text = '*admin center*' }
        @{ Url = 'https://businesscentral.dynamics.com.evil.example/contoso.com/UAT'; Text = '*not supported*' }
    ) {
        { Get-D365ResourceTenant -Url $Url } | Should -Throw $Text
    }
}

Describe 'Product names' {
    It 'are in the data-read skill and in the list for people: <Name>' -ForEach @(
        foreach ($name in 'F&O', 'FnO', 'FSC', 'FSCM', 'AX', 'Axapta', 'SCM', 'BC', 'NAV', 'CRM', 'CDS', 'Project Operations') { @{ Name = $name } }
    ) {
        $pattern = "(?<![A-Za-z&])$([regex]::Escape($Name))(?![A-Za-z])"
        Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'skills' 'data-read' 'SKILL.md') -Raw | Should -MatchExactly $pattern
        Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'docs' 'product-names.md') -Raw | Should -MatchExactly $pattern
    }
}
