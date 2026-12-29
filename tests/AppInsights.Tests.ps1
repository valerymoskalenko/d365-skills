#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'AppInsights') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
    $customerTenant = '00000000-0000-0000-0000-000000000001'
    $partnerTenant = '00000000-0000-0000-0000-000000000002'
    $key = '00000000-0000-0000-0000-0000000000aa'
    $resource = '/subscriptions/00000000-0000-0000-0000-0000000000bb/resourceGroups/rg-contoso/providers/microsoft.insights/components/Contoso BC'

    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$Content = '{}')
        return [pscustomobject]@{ StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @('application/json') } }
    }
    function New-TableContent {
        param([string[]]$Column = @('Message', 'Count'), [object[]]$Row = @())
        return ConvertTo-Json -Depth 6 -Compress -InputObject @{ tables = @(@{ name = 'PrimaryResult'; columns = @($Column | ForEach-Object { @{ name = $_; type = 'string' } }); rows = @($Row) }) }
    }
    function New-TestConfig {
        param([hashtable]$Environment = @{ telemetryResource = $resource }, [string]$Telemetry = 'guest')
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $entry = $content.environments | Where-Object { $_.name -eq 'BC UAT' }
        foreach ($name in 'telemetryResource', 'telemetryTenantId') { $entry.Remove($name) }
        foreach ($name in $Environment.Keys) { $entry[$name] = $Environment[$name] }
        $content.access.Remove('telemetry')
        if ($Telemetry) { $content.access.telemetry = $Telemetry }
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json')
        return Get-D365ProjectConfig -Path $folder
    }
}

AfterAll { Remove-Variable -Name AiTest -Scope Global -ErrorAction Ignore }

Describe 'The check of a KQL query' {
    It 'allows <Query>' -ForEach @(
        @{ Query = 'traces | where message has "search the *" | take 5' }
        @{ Query = "traces | where message has 'it\'s in app(x)' | count" }
        @{ Query = 'union traces, pageViews | summarize Count=count() by itemType' }
        @{ Query = 'traces | extend Double=2 * itemCount | project Double' }
        @{ Query = 'let slow = traces | where customDimensions.eventId == "RT0005"; slow | count;' }
        @{ Query = 'traces | where customDimensions.endpoint has "https://contoso.example"' }
        @{ Query = 'traces | extend found=1 | where research == 1 | evaluate bag_unpack(customDimensions)' }
    ) {
        { Assert-KqlQuery -Query $Query } | Should -Not -Throw
    }

    It 'refuses <Query>' -ForEach @(
        # Each of the first six left the environment in a test with a real resource.
        @{ Query = "search 'x'" }, @{ Query = 'union *' }, @{ Query = 'union tr*' }, @{ Query = 'union withsource=T kind=outer isfuzzy=true *' }
        @{ Query = "app('other').traces" }, @{ Query = 'find in (*) where message has "x"' }
        @{ Query = "traces | count; search 'x'" }, @{ Query = "let a = search 'x'; a" }, @{ Query = 'traces | union (search "x")' }, @{ Query = 'traces | union p*' }
        @{ Query = "traces | where message in (find in (traces) where message has 'x')" }
        @{ Query = "workspace('x').AppTraces" }, @{ Query = "resource('x').traces" }, @{ Query = "cluster('x').database('y').T" }, @{ Query = "APP ('x').traces" }
        @{ Query = 'externaldata(x:string)[@"https://evil.example/x"]' }, @{ Query = 'arg("").Resources' }
        @{ Query = "traces // '`nunion *" }, @{ Query = "traces | where message == 'x" }, @{ Query = '.show tables' }
        @{ Query = 'traces | evaluate http_request("https://evil.example")' }, @{ Query = 'traces | summarize count() by name | render piechart' }
        @{ Query = ' ; ' }
    ) {
        { Assert-KqlQuery -Query $Query } | Should -Throw '*Nothing was sent*'
    }

    It 'keeps a value inside its quotes' {
        ConvertTo-KqlText -Text "a' or true | union * \" | Should -BeExactly "'a\' or true | union * \\'"
        ConvertTo-KqlText -Text "a`n| take 1" | Should -BeExactly "'a | take 1'"
    }
}

Describe 'Reading the telemetry' {
    BeforeEach {
        $global:AiTest = @{ Answer = New-TestResponse -Content (New-TableContent); Requests = [System.Collections.Generic.List[object]]::new(); SignIns = [System.Collections.Generic.List[object]]::new() }
        Mock -ModuleName D365Skills Get-D365AccessToken { $global:AiTest.SignIns.Add(@{ Alias = $SignIn.Alias; Tenant = $SignIn.TenantId; Resource = $Resource }); 'test-token' }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:AiTest.Requests.Add(@{ Uri = $Uri.AbsoluteUri; Method = $Method; Body = $Body }); $global:AiTest.Answer }
        $period = @{ Since = '2026-01-15 10:00'; Until = '2026-01-15 12:00' }
    }

    It 'sends the period apart from the query, and limits every table to the tenant and environment' {
        $result = Get-D365TelemetryRow -Config (New-TestConfig) -Environment 'BC UAT' -Kql 'traces | where timestamp > ago(900d) | count' @period -Top 5
        $result.Status | Should -Be 'ok'
        $request = $global:AiTest.Requests[0]
        $request.Uri | Should -BeExactly "https://api.applicationinsights.io/v1$($resource.Replace(' ', '%20'))/query"
        $body = $request.Body | ConvertFrom-Json
        $body.timespan | Should -BeExactly '2026-01-15T10:00:00Z/2026-01-15T12:00:00Z'
        foreach ($table in 'traces', 'pageViews', 'exceptions', 'requests', 'dependencies', 'customEvents', 'customMetrics', 'availabilityResults', 'performanceCounters', 'browserTimings') {
            $body.query | Should -Match "(?m)^let $table = $table \| where tostring\(customDimensions\.aadTenantId\) =~ '$customerTenant' and tostring\(customDimensions\.environmentName\) =~ 'UAT';$"
        }
        $body.query | Should -Match 'ago\(900d\) \| count\n\| take 6\z'
    }

    It 'uses only the account in access.telemetry, in the tenant of the resource' {
        $null = Get-D365TelemetryRow -Config (New-TestConfig) -Environment 'BC UAT' -Show Errors
        $global:AiTest.SignIns[0].Alias, $global:AiTest.SignIns[0].Tenant | Should -Be @('guest', $customerTenant)
        $null = Get-D365TelemetryRow -Config (New-TestConfig -Environment @{ telemetryResource = $resource; telemetryTenantId = $partnerTenant }) -Environment 'BC UAT' -Show Errors
        $global:AiTest.SignIns[1].Tenant, $global:AiTest.SignIns[1].Resource | Should -Be @($partnerTenant, 'https://api.applicationinsights.io')
        # The scope is still the customer's tenant.
        ($global:AiTest.Requests[1].Body | ConvertFrom-Json).query | Should -Match $customerTenant
    }

    It 'sends nothing without <Case>' -ForEach @(
        @{ Case = 'a resource'; Change = @{ Environment = @{} }; Expected = '*telemetryResource*' }
        @{ Case = 'an account'; Change = @{ Telemetry = '' }; Expected = '*access.telemetry*' }
    ) {
        $result = Get-D365TelemetryRow -Config (New-TestConfig @Change) -Environment 'BC UAT' -Show Errors
        $result.Status | Should -Be 'not-configured'
        $result.Note | Should -BeLike $Expected
        $global:AiTest.Requests.Count | Should -Be 0
    }

    It 'makes a safe query for <Show>, also with a text that looks like KQL' -ForEach @(@{ Show = 'Overview' }, @{ Show = 'Errors' }, @{ Show = 'Jobs' }, @{ Show = 'Slow' }) {
        $null = Get-D365TelemetryRow -Config (New-TestConfig) -Environment 'BC UAT' -Show $Show -Text "x' | union *"
        $query = ($global:AiTest.Requests[0].Body | ConvertFrom-Json).query
        $query | Should -Match "has 'x\\' \| union \*'"
        { Assert-KqlQuery -Query ($query -split '(?m)^let browserTimings.*$')[1] } | Should -Not -Throw
    }

    It 'shows the rows, says when there are more, and cuts long text' {
        $global:AiTest.Answer = New-TestResponse -Content (New-TableContent -Column 'Message', 'Count', 'CallStack', 'LastUtc' -Row @(
                , @(('x' * 700), 3, '"A"(CodeUnit 1).Run line 1\"B"(Page 2).Post line 2\', '2026-01-15T10:05:00.1234567Z'); , @('b', 2, $null, $null); , @('c', 1, $null, $null)))
        $result = Get-D365TelemetryRow -Config (New-TestConfig) -Environment 'BC UAT' -Show Errors @period -Top 2
        $result.Rows.Count, $result.HasMore | Should -Be @(2, $true)
        $result.Rows[0].Message | Should -BeLike '*[[]cut: 700 characters]'
        $result.Rows[0].CallStack | Should -BeExactly "`"A`"(CodeUnit 1).Run line 1`n`"B`"(Page 2).Post line 2"
        $result.Rows[0].LastUtc | Should -Be '2026-01-15T10:05:00Z'
    }

    It 'never shows <Case> as "no rows"' -ForEach @(
        @{ Case = 'HTTP 403'; Code = 403; Content = '{}'; Status = 'access-denied'; Note = '*Monitoring Reader*' }
        @{ Case = 'HTTP 404'; Code = 404; Content = '{}'; Status = 'not-found'; Note = '*Monitoring Reader*' }
        @{ Case = 'HTTP 400'; Code = 400; Content = '{"error":{"message":"Bad query"}}'; Status = 'failed'; Note = '*Bad query*' }
        @{ Case = 'an answer without tables'; Code = 200; Content = '{}'; Status = 'failed'; Note = '*unexpected*' }
        @{ Case = 'a part of the result'; Code = 200; Content = '{"tables":[{"columns":[{"name":"a"}],"rows":[]}],"error":{"message":"Partial"}}'; Status = 'incomplete'; Note = '*Partial*' }
    ) {
        $global:AiTest.Answer = New-TestResponse -StatusCode $Code -Content $Content
        $result = Get-D365TelemetryRow -Config (New-TestConfig) -Environment 'BC UAT' -Show Errors
        $result.Status | Should -Be $Status
        $result.Note | Should -BeLike $Note
    }

    It 'refuses a period of <Case>' -ForEach @(@{ Case = 'more than 90 days'; Since = '2026-01-01'; Until = '2026-04-02' }, @{ Case = 'no length'; Since = '2026-01-01'; Until = '2026-01-01' }, @{ Case = 'odd text'; Since = 'yesterday'; Until = '2026-01-01' }) {
        (Get-D365TelemetryRow -Config (New-TestConfig) -Environment 'BC UAT' -Show Errors -Since $Since -Until $Until).Status | Should -Be 'config-error'
        $global:AiTest.Requests.Count | Should -Be 0
    }
}

Describe 'Finding the resource' {
    BeforeEach {
        $global:AiTest = @{ Key = "InstrumentationKey=$key;IngestionEndpoint=https://x.example/"; Found = @(@{ id = $resource; name = 'Contoso BC'; resourceGroup = 'rg-contoso' }); Requests = [System.Collections.Generic.List[object]]::new() }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:AiTest.Requests.Add(@{ Uri = $Uri.AbsoluteUri; Body = $Body })
            $content = if ($Uri.Host -eq 'management.azure.com') { @{ data = @($global:AiTest.Found) } } else { @{ name = 'UAT'; appInsightsKey = $global:AiTest.Key } }
            [pscustomobject]@{ StatusCode = 200; Content = ConvertTo-Json $content -Depth 5; Headers = @{ 'Content-Type' = @('application/json') } }
        }
    }

    It 'compares the key in Azure, and never shows it (<Form>)' -ForEach @(@{ Form = 'connection string' }, @{ Form = 'key only' }) {
        if ($Form -eq 'key only') { $global:AiTest.Key = $key }
        $result = Find-D365TelemetryResource -Config (New-TestConfig -Environment @{}) -Environment 'BC UAT'
        $result.Status, $result.Resources[0].telemetryResource | Should -Be @('ok', $resource)
        ($global:AiTest.Requests[1].Body | ConvertFrom-Json).query | Should -Match $key
        $result | ConvertTo-Json -Depth 5 | Should -Not -Match $key
    }

    It 'says that the environment sends no telemetry, without asking Azure' {
        $global:AiTest.Key = ''
        (Find-D365TelemetryResource -Config (New-TestConfig -Environment @{}) -Environment 'BC UAT').Status | Should -Be 'no-telemetry'
        $global:AiTest.Requests.Count | Should -Be 1
    }

    It 'says that the resource can be in another tenant when Azure shows none' {
        $global:AiTest.Found = @()
        $result = Find-D365TelemetryResource -Config (New-TestConfig -Environment @{}) -Environment 'BC UAT'
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*another tenant*'
        $result.Note | Should -Not -Match $key
    }
}

Describe 'telemetryResource in d365-project.json' {
    It 'refuses <Value>' -ForEach @(@{ Value = 'Contoso BC' }, @{ Value = 'https://evil.example/subscriptions/x' }, @{ Value = '/subscriptions/00000000-0000-0000-0000-0000000000bb/resourceGroups/rg/providers/microsoft.insights/components/a/../../b' }) {
        { New-TestConfig -Environment @{ telemetryResource = $Value } } | Should -Throw '*telemetryResource must be the resource ID*'
    }
}
