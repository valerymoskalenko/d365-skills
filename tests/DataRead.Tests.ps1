#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'DataRead') {
        Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force
    }
    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$ContentType = 'application/json; odata.metadata=minimal', [string]$Content = '{"value":[]}')
        return [pscustomobject]@{
            StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @($ContentType) }
        }
    }
    function Get-ErrorFrom {
        param([Parameter(Mandatory)][scriptblock]$Action)
        try { $null = & $Action } catch { return $_ }
        throw 'An error was expected.'
    }
}

Describe 'Conditions' {
    It 'converts "<Condition>" for <System>' -ForEach @(
        @{ System = 'FinanceOperations'; Condition = 'Name eq text:Pump'; Expected = "Name eq 'Pump'" }
        @{ System = 'FinanceOperations'; Condition = 'Name contains text:Pump'; Expected = "Name eq '*Pump*'" }
        @{ System = 'FinanceOperations'; Condition = 'Name startswith text:Pump'; Expected = "Name eq 'Pump*'" }
        @{ System = 'Dataverse'; Condition = 'name contains text:a*b'; Expected = "contains(name,'a*b')" }
        @{ System = 'Dataverse'; Condition = 'name startswith text:Pump'; Expected = "startswith(name,'Pump')" }
        @{ System = 'Dataverse'; Condition = "name eq text:O'Brien' or 1 eq 1"; Expected = "name eq 'O''Brien'' or 1 eq 1'" }
        @{ System = 'Dataverse'; Condition = '_parentid_value eq guid:00000000-0000-0000-0000-000000000001'
            Expected = '_parentid_value eq 00000000-0000-0000-0000-000000000001' }
        @{ System = 'FinanceOperations'; Condition = 'Qty lt number:-10.5'; Expected = 'Qty lt -10.5' }
        @{ System = 'Dataverse'; Condition = 'isok eq bool:true'; Expected = 'isok eq true' }
        @{ System = 'Dataverse'; Condition = 'name ne null'; Expected = 'name ne null' }
        @{ System = 'FinanceOperations'; Condition = 'Name eq text:'; Expected = "Name eq ''" }
        @{ System = 'Dataverse'; Condition = 'name ne text:'; Expected = "name ne ''" }
        @{ System = 'BusinessCentral'; Condition = 'displayName eq text:'; Expected = "displayName eq ''" }
        @{ System = 'FinanceOperations'; Condition = 'Blocked eq enum:NoYes.Yes'
            Expected = "Blocked eq Microsoft.Dynamics.DataEntities.NoYes'Yes'" }
        @{ System = 'FinanceOperations'; Condition = 'Day eq date:2026-01-31'
            Expected = '(Day ge 2026-01-31T00:00:00Z and Day lt 2026-02-01T00:00:00Z)' }
        @{ System = 'FinanceOperations'; Condition = 'Day gt date:2026-01-31'; Expected = 'Day ge 2026-02-01T00:00:00Z' }
        @{ System = 'Dataverse'; Condition = 'createdon le date:2026-01-31'; Expected = 'createdon lt 2026-02-01' }
        @{ System = 'Dataverse'; Condition = 'createdon ge datetime:2026-01-31T10:00:00Z'
            Expected = 'createdon ge 2026-01-31T10:00:00Z' }
    ) {
        ConvertTo-ODataCondition -Condition $Condition -System $System | Should -BeExactly $Expected
    }

    It 'refuses "<Condition>" for <System>' -ForEach @(
        @{ System = 'FinanceOperations'; Condition = "Name eq 'Pump'" }
        @{ System = 'FinanceOperations'; Condition = 'Name contains text:' }
        @{ System = 'Dataverse'; Condition = 'name startswith text:' }
        @{ System = 'Dataverse'; Condition = 'name gt text:' }
        @{ System = 'FinanceOperations'; Condition = 'Qty eq number:' }
        @{ System = 'FinanceOperations'; Condition = 'Blocked eq enum:' }
        @{ System = 'Dataverse'; Condition = 'id eq guid:' }
        @{ System = 'FinanceOperations'; Condition = 'Name eq text:Pu*' }
        @{ System = 'FinanceOperations'; Condition = 'Qty eq number:1 or 1 eq 1' }
        @{ System = 'FinanceOperations'; Condition = 'Qty contains number:1' }
        @{ System = 'FinanceOperations'; Condition = "Blocked eq enum:NoYes.Yes' or 1 eq 1" }
        @{ System = 'FinanceOperations'; Condition = 'Blocked gt enum:NoYes.Yes' }
        @{ System = 'Dataverse'; Condition = 'Blocked eq enum:NoYes.Yes' }
        @{ System = 'Dataverse'; Condition = 'id eq guid:1' }
        @{ System = 'Dataverse'; Condition = 'isok eq bool:True or true' }
        @{ System = 'Dataverse'; Condition = 'day eq date:2026-02-30' }
        @{ System = 'Dataverse'; Condition = 'day ne date:2026-02-01' }
        @{ System = 'Dataverse'; Condition = 'a/b eq number:1' }
        @{ System = 'Dataverse'; Condition = 'name gt null' }
        @{ System = 'Dataverse'; Condition = "name eq text:a`nb" }
    ) {
        $errorRecord = Get-ErrorFrom { ConvertTo-ODataCondition -Condition $Condition -System $System }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'config-error'
        $errorRecord.Exception.Message | Should -BeLike '*Nothing was sent.'
    }

    It 'says how to find an empty value when it refuses one' {
        $errorRecord = Get-ErrorFrom { ConvertTo-ODataCondition -Condition 'Name contains text:' -System FinanceOperations }
        $errorRecord.Exception.Message | Should -BeLike "*An empty value works only as text with eq or ne*eq null*"
    }
}

Describe 'Data sessions' {
    BeforeEach {
        Mock -ModuleName D365Skills Send-HttpRequest { throw 'must not be called' }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'gets the token only for the address of the chosen environment (<System>)' -ForEach @(
        @{ System = 'FinanceOperations'; Url = 'https://contoso-uat.operations.dynamics.com' }
        @{ System = 'Dataverse'; Url = 'https://contoso-uat.crm.dynamics.com' }
    ) {
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System $System
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly -ParameterFilter {
            $Resource -ceq $Url -and $SignIn.Alias -eq 'personal'
        }
        $session.Type | Should -Be 'non-production'
        ($session | ConvertTo-Json) | Should -Not -BeLike '*test-token*'
        Remove-D365DataSession -Session $session
        { Invoke-D365DataRead -Session $session -Entity 'accounts' } | Should -Throw -ExpectedMessage '*closed*'
    }

    It 'uses the account of the environment first' {
        $config.Environments[0].Account = @('service')
        $null = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly -ParameterFilter { $SignIn.Alias -eq 'service' }
    }

    It 'stops before the token request: <Case>' -ForEach @(
        @{ Case = 'an unknown environment'; Name = 'DEV'; Status = 'config-error'; Change = { } }
        @{ Case = 'two environments with the same name'; Name = 'UAT'; Status = 'config-error'
            Change = { param($c) $c.Environments[1].Name = 'uat' } }
        @{ Case = 'no Dataverse link'; Name = 'UAT'; Status = 'not-configured'
            Change = { param($c) $c.Environments[0].DataverseUrl = '' } }
        @{ Case = 'no account for data'; Name = 'UAT'; Status = 'not-configured'
            Change = { param($c) $c.Access.Remove('data') } }
    ) {
        & $Change $config
        $errorRecord = Get-ErrorFrom { New-D365DataSession -Config $config -Environment $Name -System Dataverse }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be $Status
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 0 -Exactly
    }
}

Describe 'The "data" purpose in the configuration' {
    BeforeAll {
        function Save-AccessConfig {
            param([Parameter(Mandatory)][hashtable]$Access)
            $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
            $content.access = $Access
            $path = Join-Path $TestDrive 'd365-project.json'
            $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
            return $path
        }
    }
    It 'must use a known account' {
        { Get-D365ProjectConfig -Path (Save-AccessConfig @{ data = 'nobody' }) } |
            Should -Throw -ExpectedMessage "*access.data 'nobody' is not listed*"
    }
    It 'finds a typo, but allows other short names' {
        { Get-D365ProjectConfig -Path (Save-AccessConfig @{ dta = 'personal' }) } |
            Should -Throw -ExpectedMessage "*looks like a mistake for 'data'*"
        (Get-D365ProjectConfig -Path (Save-AccessConfig @{ uat = 'personal'; tfvc = 'personal' })).ExtraKeys |
            Should -Contain 'access.uat'
    }
}

Describe 'Requests for data' {
    BeforeEach {
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $answer = New-TestResponse
        $table = New-TestResponse -Content '{"value":[{"EntitySetName":"accounts"}]}'
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        Mock -ModuleName D365Skills Send-HttpRequest { $table }.GetNewClosure() -ParameterFilter {
            $Uri.AbsolutePath -eq '/api/data/v9.2/EntityDefinitions'
        }
        $config = Get-D365ProjectConfig -Path $templatePath
        $fo = New-D365DataSession -Config $config -Environment 'UAT' -System FinanceOperations
        $dataverse = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
    }

    It 'reads one F&O company and always asks for dataAreaId' {
        $null = Invoke-D365DataRead -Session $fo -Entity 'CustomersV3' -Select 'CustomerAccount' -Company 'USMF' -Top 5 `
            -Where 'CustomerAccount eq text:A&$top=999' -OrderBy 'CustomerAccount desc' -Count
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and -not $Body -and -not $Prefer -and $Uri.AbsoluteUri -ceq (
                'https://contoso-uat.operations.dynamics.com/data/CustomersV3?cross-company=true&$top=6' +
                '&$select=dataAreaId,CustomerAccount&$filter=' +
                [uri]::EscapeDataString("dataAreaId eq 'usmf' and CustomerAccount eq 'A&`$top=999'") +
                '&$orderby=CustomerAccount%20desc&$count=true')
        }
    }

    It 'reads Dataverse with a page size and labels, without $top' {
        $null = Invoke-D365DataRead -Session $dataverse -Entity 'accounts' -Top 10
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Uri.AbsoluteUri -ceq 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/accounts' -and
            $Prefer -ceq 'odata.maxpagesize=11,odata.include-annotations="OData.Community.Display.V1.FormattedValue"'
        }
    }

    It 'asks F&O for pages, with $top as the limit for all pages' {
        $null = Invoke-D365DataRead -Session $fo -Entity 'CustomersV3' -AllCompanies -Top 2500 -PageSize 1000
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Prefer -ceq 'odata.maxpagesize=1000' -and $Uri.AbsoluteUri -ceq (
                'https://contoso-uat.operations.dynamics.com/data/CustomersV3?cross-company=true&$top=2501')
        }
    }

    It 'asks for no more than one row over the limit, also in pages (<System>)' -ForEach @(
        @{ System = 'fo'; Expected = 'odata.maxpagesize=6' }
        @{ System = 'dataverse'; Expected = 'odata.maxpagesize=6,odata.include-annotations="OData.Community.Display.V1.FormattedValue"' }
    ) {
        $session = $System -eq 'fo' ? $fo : $dataverse
        $null = Invoke-D365DataRead -Session $session -Entity 'accounts' -AllCompanies:($System -eq 'fo') -Top 5 -PageSize 1000
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Prefer -ceq $Expected -and $Uri.AbsolutePath -like '*/accounts'
        }
    }

    It 'needs pages for more than 1000 rows' {
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $fo -Entity 'CustomersV3' -AllCompanies -Top 1001 }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'follows a link to the next page as it is, with the same page size (<System>)' -ForEach @(
        @{ System = 'fo'; Link = 'https://contoso-uat.operations.dynamics.com/data/CustomersV3?cross-company=true&$top=2&$skip=2'
            Expected = 'odata.maxpagesize=2' }
        @{ System = 'dataverse'; Link = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/CustomersV3?$skiptoken=%3Ccookie%20pagenumber=%222%22%20/%3E'
            Expected = 'odata.maxpagesize=2,odata.include-annotations="OData.Community.Display.V1.FormattedValue"' }
    ) {
        $session = $System -eq 'fo' ? $fo : $dataverse
        $null = Invoke-D365DataRead -Session $session -Entity 'CustomersV3' -AllCompanies:($System -eq 'fo') -Top 3 -PageSize 2 `
            -NextLink $Link
        # Only the page: the Dataverse table was checked before the first page.
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Uri.AbsoluteUri -ceq ([uri]$Link).AbsoluteUri -and $Prefer -ceq $Expected
        }
    }

    It 'never sends the token to a link to <Case>' -ForEach @(
        @{ Case = 'another host'; Link = 'https://contoso-uat.operations.dynamics.com.example.com/data/CustomersV3?$skip=2' }
        @{ Case = 'another host with the same start'; Link = 'https://evil.example.com/data/CustomersV3?$skip=2' }
        @{ Case = 'http'; Link = 'http://contoso-uat.operations.dynamics.com/data/CustomersV3?$skip=2' }
        @{ Case = 'another entity'; Link = 'https://contoso-uat.operations.dynamics.com/data/VendorsV2?$skip=2' }
        @{ Case = 'another path'; Link = 'https://contoso-uat.operations.dynamics.com/data/CustomersV3/../VendorsV2?$skip=2' }
        @{ Case = 'another port'; Link = 'https://contoso-uat.operations.dynamics.com:8443/data/CustomersV3?$skip=2' }
        # In two parts, because together they look like an email address to the leak check.
        @{ Case = 'a user name'; Link = 'https://user' + '@contoso-uat.operations.dynamics.com/data/CustomersV3?$skip=2' }
        @{ Case = 'a relative link'; Link = '/data/CustomersV3?$skip=2' }
    ) {
        $errorRecord = Get-ErrorFrom {
            Invoke-D365DataRead -Session $fo -Entity 'CustomersV3' -AllCompanies -Top 5 -PageSize 2 -NextLink $Link
        }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'failed'
        $errorRecord.Exception.Message | Should -BeLike '*was not followed*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'checks that the name is a table, and never calls <Name>' -ForEach @(
        @{ Name = 'WhoAmI' }
        @{ Name = 'Accounts' }
        @{ Name = 'EntityDefinitions' }
    ) {
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $dataverse -Entity $Name }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'not-found'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'GET' -and $Uri.AbsoluteUri -ceq ('https://contoso-uat.crm.dynamics.com/api/data/v9.2/' +
                "EntityDefinitions?`$select=EntitySetName&`$filter=EntitySetName%20eq%20'$Name'")
        }
    }

    It 'sends no second request if the table check returns <Case>' -ForEach @(
        @{ Case = 'nothing'; Content = '{"value":[]}' }
        @{ Case = 'an unexpected answer'; Content = '{"UserId":"1"}' }
    ) {
        $table = New-TestResponse -Content $Content
        Mock -ModuleName D365Skills Send-HttpRequest { $table }.GetNewClosure() -ParameterFilter {
            $Uri.AbsolutePath -eq '/api/data/v9.2/EntityDefinitions'
        }
        { Invoke-D365DataRead -Session $dataverse -Entity 'accounts' } | Should -Throw -ExpectedMessage '*No rows were read.'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'F&O without a company'; System = 'fo'; Query = @{ Entity = 'CustomersV3' } }
        @{ Case = 'one company and all companies'; System = 'fo'
            Query = @{ Entity = 'CustomersV3'; Company = 'usmf'; AllCompanies = $true } }
        @{ Case = 'a company with a quote'; System = 'fo'; Query = @{ Entity = 'CustomersV3'; Company = "a'b" } }
        @{ Case = 'a company in Dataverse'; System = 'dataverse'; Query = @{ Entity = 'accounts'; Company = 'usmf' } }
        @{ Case = 'another path'; System = 'dataverse'; Query = @{ Entity = '../../other' } }
        @{ Case = 'a function call'; System = 'dataverse'; Query = @{ Entity = 'WhoAmI()' } }
        @{ Case = 'options in the entity name'; System = 'dataverse'; Query = @{ Entity = 'accounts?$top=9' } }
        @{ Case = 'options in a field name'; System = 'dataverse'; Query = @{ Entity = 'accounts'; Select = 'name&$expand=x' } }
        @{ Case = 'options in the sort order'; System = 'dataverse'; Query = @{ Entity = 'accounts'; OrderBy = 'name desc,x' } }
        @{ Case = 'OData text as a condition'; System = 'dataverse'; Query = @{ Entity = 'accounts'; Where = "name eq 'a'" } }
    ) {
        $session = $System -eq 'fo' ? $fo : $dataverse
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $session @Query }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'shows the error text from the service on one line, and tries a busy service only twice' {
        $answer = New-TestResponse -StatusCode 503 -Content (
            '{"error":{"message":"An error\r\nhas occurred.","innererror":{"message":"No property named X."}}}')
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $dataverse -Entity 'accounts' }
        $errorRecord.Exception.Message |
            Should -BeLike '*HTTP 503. The service answered: An error has occurred. / No property named X.'
        # The check that it's a table, and then two tries.
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 3 -Exactly
    }

    It 'survives an error answer that is <Case>' -ForEach @(
        @{ Case = 'empty'; Content = '' }
        @{ Case = 'a web page'; Content = '<html>secret</html>' }
        @{ Case = 'another kind of JSON'; Content = '["secret"]' }
    ) {
        $answer = New-TestResponse -StatusCode 400 -Content $Content
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $errorRecord = Get-ErrorFrom { Invoke-D365DataRead -Session $fo -Entity 'Customers' -AllCompanies }
        $errorRecord.Exception.Message | Should -BeLike '*HTTP 400.'
    }
}

Describe 'Answers' {
    It 'keeps dates and amounts exactly as they were sent' {
        $json = '{"value":[{"@odata.etag":"x","Amount":12345678901234567.10,"Day":"2026-01-31T12:00:00Z","Text":"a\nb"}]}'
        $result = ConvertFrom-DataAnswer -Json $json -Top 5
        $result.Rows | Should -BeExactly '{"Amount":12345678901234567.10,"Day":"2026-01-31T12:00:00Z","Text":"a\nb"}'
        $result.Fields | Should -Be @('Amount', 'Day', 'Text')
        $result.HasMore | Should -BeFalse
    }

    It 'keeps Dataverse labels and leaves out other technical properties' {
        # In two parts, because together they look like an email address to the leak check.
        $json = '{"value":[{"code":1,"code' + '@OData.Community.Display.V1.FormattedValue":"Active","x@other":"y"}]}'
        (ConvertFrom-DataAnswer -Json $json -Top 5).Rows | Should -BeExactly '{"code":1,"code@label":"Active"}'
    }

    It 'says that there are more rows: <Case>' -ForEach @(
        @{ Case = 'one row more than the limit'; Json = '{"value":[{"a":1},{"a":2},{"a":3}]}' }
        @{ Case = 'a link to another page'; Json = '{"@odata.nextLink":"https://example.com/","value":[{"a":1},{"a":2}]}' }
    ) {
        $result = ConvertFrom-DataAnswer -Json $Json -Top 2
        $result.HasMore | Should -BeTrue
        $result.Rows.Count | Should -Be 2
    }

    It 'cuts long values with a note' {
        $json = '{"value":[{"a":"' + ('x' * 50) + '"}]}'
        (ConvertFrom-DataAnswer -Json $json -Top 1 -MaxValueLength 20).Rows | Should -BeExactly '{"a":"[Cut here: 52 characters]"}'
    }

    It 'never shows <Case>' -ForEach @(
        @{ Case = 'an answer without a list'; Json = '{"UserId":"1"}' }
        @{ Case = 'a list at the top level'; Json = '[]' }
        @{ Case = 'a row that is not an object'; Json = '{"value":[1]}' }
        @{ Case = 'a row from another company'; Json = '{"value":[{"dataAreaId":"usmf"},{"dataAreaId":"demf"}]}' }
        @{ Case = 'a row without a company'; Json = '{"value":[{"a":1}]}' }
    ) {
        $errorRecord = Get-ErrorFrom { ConvertFrom-DataAnswer -Json $Json -Top 1 -Company 'usmf' }
        Get-D365ErrorStatus -ErrorRecord $errorRecord | Should -Be 'failed'
        $errorRecord.Exception.Message | Should -BeLike '*No data is shown.'
    }

    It 'accepts the company in capital letters' {
        (ConvertFrom-DataAnswer -Json '{"value":[{"dataAreaId":"USMF"}]}' -Top 1 -Company 'usmf').Rows.Count | Should -Be 1
    }

    It 'shows the total "<Total>" of <System> as "<Expected>"' -ForEach @(
        @{ System = 'FinanceOperations'; Total = '5000'; Expected = '5000' }
        @{ System = 'Dataverse'; Total = '5000'; Expected = '5000 or more' }
        @{ System = 'Dataverse'; Total = '500'; Expected = '500 or more' }
        @{ System = 'Dataverse'; Total = '12'; Expected = '12' }
        @{ System = 'Dataverse'; Total = '0'; Expected = '0' }
        @{ System = 'Dataverse'; Total = '-1'; Expected = 'unknown' }
        @{ System = 'Dataverse'; Total = $null; Expected = 'not counted' }
    ) {
        ConvertTo-TotalText -Total $Total -System $System | Should -Be $Expected
    }
}

Describe 'Reading rows and finding names' {
    BeforeEach {
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'never shows <Case> as zero rows' -ForEach @(
        @{ Case = 'a sign-in page'; Code = 200; Type = 'text/html'; Status = 'sign-in-required' }
        @{ Case = 'HTTP 401'; Code = 401; Type = 'application/json'; Status = 'sign-in-required' }
        @{ Case = 'HTTP 403'; Code = 403; Type = 'application/json'; Status = 'access-denied' }
        @{ Case = 'HTTP 404'; Code = 404; Type = 'application/json'; Status = 'not-found' }
        @{ Case = 'HTTP 400'; Code = 400; Type = 'application/json'; Status = 'failed' }
    ) {
        $answer = New-TestResponse -StatusCode $Code -ContentType $Type
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System Dataverse -Query @{ Entity = 'accounts'; Top = 5 }
        $result.Status | Should -Be $Status
        $result.Note | Should -Not -BeNullOrEmpty
        $result.ReadAs | Should -Be 'personal (consultant@contoso.com)'
        $result.Rows.Count | Should -Be 0
    }

    It 'says where the valid enum members are, when F&O refuses a condition with an enum' {
        $answer = New-TestResponse -StatusCode 400 -Content '{}'
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $query = @{ Entity = 'BatchJobs'; Top = 5; AllCompanies = $true; Where = @('Status eq enum:BatchStatus.Executed') }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'failed'
        $result.Rows.Count | Should -Be 0
        $result.Note | Should -BeLike '*HTTP 400.*'
        $result.Note | Should -BeLike '*BatchStatus.Executed*may not exist*'
        $result.Note.Contains('/data/$metadata') | Should -BeTrue
        $result.Note | Should -BeLike '*EnumType*'
    }

    It 'adds no enum hint to <Case>' -ForEach @(
        @{ Case = 'HTTP 400 without an enum condition'; Code = 400; Where = @('Name eq text:Pump') }
        @{ Case = 'HTTP 403 with an enum condition'; Code = 403; Where = @('Blocked eq enum:NoYes.Yes') }
    ) {
        $answer = New-TestResponse -StatusCode $Code -Content '{}'
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $query = @{ Entity = 'CustomersV3'; Top = 5; AllCompanies = $true; Where = $Where }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Not -Be 'ok'
        $result.Note | Should -Not -BeLike '*EnumType*'
    }

    It 'has status ok only for a real empty list' {
        $answer = New-TestResponse
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations `
            -Query @{ Entity = 'CustomersV3'; Top = 5; Company = 'usmf' }
        $result.Status | Should -Be 'ok'
        $result.Rows.Count | Should -Be 0
    }

    It 'finds names with all the words, shortest first' {
        $answer = New-TestResponse -Content (
            '{"value":[{"name":"SalesOrderHeadersV2"},{"name":"SalesOrderLines"},{"name":"Customers"},{"name":"a/b sales order"}]}')
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $result = Find-D365EntityName -Config $config -Environment 'UAT' -System FinanceOperations -Text 'sales order'
        $result.Names | Should -Be @('SalesOrderLines', 'SalesOrderHeadersV2')
        $result.Searched | Should -Be 3
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter {
            $Uri.AbsoluteUri -ceq 'https://contoso-uat.operations.dynamics.com/data/'
        }
    }

    It 'never shows an empty list of entities as "nothing found"' {
        $answer = New-TestResponse
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        (Find-D365EntityName -Config $config -Environment 'UAT' -System Dataverse -Text 'account').Status | Should -Be 'failed'
    }
}

Describe 'Reading in pages' {
    BeforeAll {
        $foData = 'https://contoso-uat.operations.dynamics.com/data/CustomersV3'
        function New-PageAnswer {
            # A page of F&O rows from company usmf, with a link to the next page if there is one.
            param([int]$First, [int]$Last, [string]$Next, [string]$Count)
            $rows = @(foreach ($number in $First..$Last) { '{"dataAreaId":"usmf","CustomerAccount":"C' + $number + '"}' })
            $extra = ($Count ? ",`"@odata.count`":$Count" : '') + ($Next ? ",`"@odata.nextLink`":`"$Next`"" : '')
            return New-TestResponse -Content ('{"value":[' + ($rows -join ',') + ']' + $extra + '}')
        }
    }
    BeforeEach {
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Get-D365ProjectConfig -Path $templatePath
        $query = @{ Entity = 'CustomersV3'; Top = 5; Company = 'usmf'; PageSize = 2 }
        $page1 = New-PageAnswer -First 1 -Last 2 -Next "$foData`?`$skip=2"
        $page2 = New-PageAnswer -First 3 -Last 4 -Next "$foData`?`$skip=4"
        $page3 = New-PageAnswer -First 5 -Last 6
        Mock -ModuleName D365Skills Send-HttpRequest { $page1 }.GetNewClosure()
        Mock -ModuleName D365Skills Send-HttpRequest { $page2 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=2' }
        Mock -ModuleName D365Skills Send-HttpRequest { $page3 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=4' }
    }

    It 'reads the pages until it has the rows, and says that there are more' {
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'ok'
        $result.Rows.Count | Should -Be 5
        $result.Rows[4] | Should -BeExactly '{"dataAreaId":"usmf","CustomerAccount":"C5"}'
        $result.HasMore | Should -BeTrue
        $result.Pages | Should -Be 3
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 3 -Exactly
    }

    It 'says that there are no more rows after the last page' {
        $page3 = New-PageAnswer -First 5 -Last 5
        Mock -ModuleName D365Skills Send-HttpRequest { $page3 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=4' }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Rows.Count | Should -Be 5
        $result.HasMore | Should -BeFalse
    }

    It 'reads no further page when a page already has one row more than the limit' {
        $query.Top = 1
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Rows.Count | Should -Be 1
        $result.HasMore | Should -BeTrue
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
    }

    It 'reads the next page to see whether there are more rows, when the last page ends at the limit (<Case>)' -ForEach @(
        @{ Case = 'more rows'; Next = 'C3'; Expected = $true }
        @{ Case = 'an empty page, as F&O sends when $top was one row more'; Next = ''; Expected = $false }
    ) {
        $query.Top = 2
        $page2 = New-TestResponse -Content ($Next ? "{`"value`":[{`"dataAreaId`":`"usmf`",`"CustomerAccount`":`"$Next`"}]}" : '{"value":[]}')
        Mock -ModuleName D365Skills Send-HttpRequest { $page2 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=2' }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'ok'
        $result.Rows.Count | Should -Be 2
        $result.HasMore | Should -Be $Expected
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 2 -Exactly
    }

    It 'reads in pages of 1000 by default' {
        $query.Remove('PageSize')
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        # Five rows and one more fit in one page of 1000. The fake service still sends smaller pages, which a
        # service may do, so all three are read.
        $result.Rows.Count | Should -Be 5
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 3 -Exactly
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly -ParameterFilter { $Prefer -cne 'odata.maxpagesize=6' }
    }

    It 'stops at a page without rows that links to another page' {
        $page2 = New-TestResponse -Content "{`"value`":[],`"@odata.nextLink`":`"$foData`?`$skip=4`"}"
        Mock -ModuleName D365Skills Send-HttpRequest { $page2 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=2' }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Count | Should -Be 2
        $result.Note | Should -BeLike '*Page 2 had no rows*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 2 -Exactly
    }

    It 'shows the rows already read as incomplete when <Case>' -ForEach @(
        @{ Case = 'a later page fails'; Code = 403; Next = '' }
        @{ Case = 'the next link is for another host'; Code = 200; Next = 'https://evil.example.com/data/CustomersV3?$skip=2' }
    ) {
        if ($Next) { $page1 = New-PageAnswer -First 1 -Last 2 -Next $Next }
        $failed = New-TestResponse -StatusCode $Code -Content '{}'
        Mock -ModuleName D365Skills Send-HttpRequest { $page1 }.GetNewClosure()
        Mock -ModuleName D365Skills Send-HttpRequest { $failed }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=2' }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Count | Should -Be 2
        $result.HasMore | Should -BeTrue
        $result.Note | Should -BeLike 'Read 2 rows in 1 page. Page 2 was not read:*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly -ParameterFilter { $Uri.Host -eq 'evil.example.com' }
    }

    It 'shows nothing when a later page has a row from another company' {
        $page2 = New-TestResponse -Content '{"value":[{"dataAreaId":"demf"}],"@odata.nextLink":"x"}'
        Mock -ModuleName D365Skills Send-HttpRequest { $page2 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=2' }
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'failed'
        $result.Rows.Count | Should -Be 0
    }

    It 'stops after the time for pages, with the rows already read' {
        InModuleScope DataRead { $script:PageTimeLimitSeconds = 0 }
        try {
            $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        } finally { InModuleScope DataRead { $script:PageTimeLimitSeconds = 360 } }
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Count | Should -Be 2
        $result.Note | Should -BeLike '*stopped after * minutes*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
    }

    It 'says when the count differs from the rows read in pages' {
        $page1 = New-PageAnswer -First 1 -Last 2 -Next "$foData`?`$skip=2" -Count 6
        $page3 = New-PageAnswer -First 5 -Last 5
        Mock -ModuleName D365Skills Send-HttpRequest { $page1 }.GetNewClosure()
        Mock -ModuleName D365Skills Send-HttpRequest { $page3 }.GetNewClosure() -ParameterFilter { $Uri.Query -eq '?$skip=4' }
        $query.Count = $true
        $query.Top = 10
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System FinanceOperations -Query $query
        $result.Status | Should -Be 'incomplete'
        $result.Rows.Count | Should -Be 5
        $result.Note | Should -BeLike '*counted 6 rows, but 5 were read*-OrderBy*'
    }
}

Describe 'Get-D365Data.ps1' {
    It 'reads up to 50000 rows, in pages of up to 1000' {
        $command = Get-Command (Join-Path $scriptsFolder 'Get-D365Data.ps1')
        $command.Parameters['Top'].Attributes.Where({ $_ -is [ValidateRange] }).MaxRange | Should -Be 50000
        $command.Parameters['PageSize'].Attributes.Where({ $_ -is [ValidateRange] }).MaxRange | Should -Be 1000
    }

    It 'needs -Save for more than 50 rows' {
        { & (Join-Path $scriptsFolder 'Get-D365Data.ps1') -ProjectFolder (Split-Path $templatePath) -Environment UAT `
                -System Dataverse -Entity accounts -Top 51 } | Should -Throw -ExpectedMessage '*use -Save. Nothing was sent.'
    }

    It 'shows why nothing was read, without sending anything' {
        $folder = Join-Path $TestDrive 'project'
        $null = New-Item -ItemType Directory -Path $folder
        Copy-Item -LiteralPath $templatePath -Destination $folder
        $output = @(& (Join-Path $scriptsFolder 'Get-D365Data.ps1') -ProjectFolder $folder -Environment 'missing' `
                -System Dataverse -Entity accounts -Select 'name')
        $output.Count | Should -Be 1
        $output[0].Status | Should -Be 'config-error'
        $output[0].Rows | Should -Be 'not read'
        $output[0].MoreRows | Should -Be 'not read'
    }
}

Describe 'Reads that need their own script' {
    BeforeEach {
        Mock -ModuleName D365Skills Send-HttpRequest { throw 'must not be called' }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'the audit table'; System = 'Dataverse'; Query = @{ Entity = 'audits'; Top = 5 }; Save = $false; Expected = '*Get-D365RecordHistory.ps1*' }
        @{ Case = 'the dual-write setup'; System = 'FinanceOperations'; Query = @{ Entity = 'DualWriteProjectConfigurations'; Top = 5; AllCompanies = $true }; Save = $false; Expected = '*Get-D365DualWrite.ps1*' }
        @{ Case = 'flow definitions'; System = 'Dataverse'; Query = @{ Entity = 'workflows'; Top = 5; Select = @('name', 'clientdata') }; Save = $false; Expected = '*Get-D365Flow.ps1*' }
        @{ Case = 'all flow fields in a file'; System = 'Dataverse'; Query = @{ Entity = 'workflows'; Top = 5; Select = @() }; Save = $true; Expected = '*Get-D365Flow.ps1*' }
        @{ Case = 'the configuration of plug-in steps'; System = 'Dataverse'; Query = @{ Entity = 'sdkmessageprocessingsteps'; Top = 5; Select = @('name', 'configuration') }; Save = $false; Expected = '*without configuration*' }
        @{ Case = 'all plug-in step fields in a file'; System = 'Dataverse'; Query = @{ Entity = 'sdkmessageprocessingsteps'; Top = 5; Select = @() }; Save = $true; Expected = '*without configuration*' }
        @{ Case = 'the secure configuration of plug-in steps'; System = 'Dataverse'; Query = @{ Entity = 'sdkmessageprocessingstepsecureconfigs'; Top = 5 }; Save = $false; Expected = '*secret plug-in settings*' }
        @{ Case = 'the dual-write runtime setup'; System = 'Dataverse'; Query = @{ Entity = 'msdyn_dualwriteruntimeconfigs'; Top = 5 }; Save = $false; Expected = '*Get-D365DualWrite.ps1 -Fields*' }
        @{ Case = 'the dual-write organization setup'; System = 'Dataverse'; Query = @{ Entity = 'msdyn_dualwriteorganizationconfigs'; Top = 5 }; Save = $false; Expected = '*secret settings*' }
        @{ Case = 'the code of web resources'; System = 'Dataverse'; Query = @{ Entity = 'webresourceset'; Top = 5; Select = @('name', 'content') }; Save = $false; Expected = '*without content*' }
        @{ Case = 'all web resource fields in a file'; System = 'Dataverse'; Query = @{ Entity = 'webresourceset'; Top = 5; Select = @() }; Save = $true; Expected = '*without content*' }
    ) {
        $result = Get-D365DataRow -Config $config -Environment 'UAT' -System $System -Query $Query -Save:$Save
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike $Expected
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}
