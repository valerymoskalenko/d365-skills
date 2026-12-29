#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'BcDiagnostic') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
    $adminBase = 'https://api.businesscentral.dynamics.com/admin/v2.29/applications/BusinessCentral/environments/UAT'
    $columnNames = 'Timestamp', 'Level', 'Opcode Name', 'Object Type', 'Object Id', 'Object Extension Id',
    'Object Extension Info', 'Function Name', 'Failure Message'

    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$Content = '{"value":[]}')
        return [pscustomobject]@{ StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @('application/json') } }
    }
    function New-TestEvent {
        param([string]$Time, [string]$Message = '', [int]$Level = 2, [string]$Connection = 'WebClient', [string]$Stack = '')
        $text = $Message ? "AL`nErrorCode:Dialog`nConnection type:$Connection`nMessage:`n$Message`nStackTrace:`n$Stack`n" : ''
        return @{
            Timestamp = $Time; Level = $Level; 'Opcode Name' = ''; 'Object Type' = 'Page'; 'Object Id' = 50100
            'Object Extension Id' = ''; 'Object Extension Info' = 'Contoso Sales by Contoso 1.2.0.0'
            'Function Name' = 'Page 50100 - Contoso Order'; 'Failure Message' = $text
        }
    }
    function New-TelemetryContent {
        param([object[]]$EventItem = @(), [string[]]$Column = $columnNames)
        # The order in "ordinal" is the order of the values. The list of columns itself can have another order.
        $columns = for ($i = $Column.Count - 1; $i -ge 0; $i--) { @{ name = $Column[$i]; ordinal = $i; dataType = 'String' } }
        $rows = @($EventItem | ForEach-Object { $row = $_; , @($Column | ForEach-Object { $row[$_] }) })
        return ConvertTo-Json -Depth 6 -Compress -InputObject @{ queryColumns = @($columns); queryResults = $rows }
    }
    $stack = @(
        '"Sales-Post"(CodeUnit 80).CheckDim line 7 - Base Application by Microsoft version 29.0.1.2'
        '"Contoso Order Check"(CodeUnit 50101).Check line 12 - Contoso Sales by Contoso version 1.2.0.0'
        '"Contoso Order"(Page 50100)."Post - OnAction"(Trigger) line 3 - Contoso Sales by Contoso version 1.2.0.0'
    ) -join "`n"
}

AfterAll { Remove-Variable -Name BcTest -Scope Global -ErrorAction Ignore }

Describe 'Business Central errors from the admin center' {
    BeforeEach {
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:BcTest.Requests.Add([string]$Uri.AbsoluteUri); $global:BcTest.Answer }
        $global:BcTest = @{ Requests = [System.Collections.Generic.List[string]]::new(); Answer = New-TestResponse -Content (New-TelemetryContent) }
        $config = Get-D365ProjectConfig -Path $templatePath
        $period = @{ Since = '2026-01-15 10:00'; Until = '2026-01-15 11:30' }
    }

    It 'reads one period of one environment with GET, with the administrator account' {
        $result = Get-BcError -Config $config -Environment 'BC UAT' @period
        $result.Status | Should -Be 'ok'
        $result.ReadAs | Should -BeLike 'service (*'
        $global:BcTest.Requests | Should -Be @("$adminBase/telemetry?startDateUtc=2026-01-15T10:00:00Z&endDateUtc=2026-01-15T11:30:00Z&logCategory=All")
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' }
    }

    It 'groups the same error, and shows the message, the connection and the call stack' {
        $global:BcTest.Answer = New-TestResponse -Content (New-TelemetryContent -EventItem @(
                (New-TestEvent -Time '2026-01-15T10:20:00.5Z' -Message 'Select a Dimension Value Code.' -Stack $stack)
                (New-TestEvent -Time '2026-01-15T10:05:00Z' -Message 'Select a Dimension Value Code.' -Stack $stack)
                (New-TestEvent -Time '2026-01-15T10:30:00Z' -Message 'Select a Dimension Value Code.' -Stack $stack -Connection 'WebServiceClient')
                (New-TestEvent -Time '2026-01-15T10:31:00Z' -Level 4)
            ))
        $result = Get-BcError -Config $config -Environment 'BC UAT' @period
        $result.Events | Should -Be 4
        $result.ErrorEvents | Should -Be 3
        $result.Errors.Count | Should -Be 2
        $web = $result.Errors | Where-Object Connection -EQ 'WebClient'
        $web.Count | Should -Be 2
        $web.FirstUtc, $web.LastUtc | Should -Be @('2026-01-15 10:05:00', '2026-01-15 10:20:00')
        $web.Message | Should -Be 'Select a Dimension Value Code.'
        $web.ErrorCode | Should -Be 'Dialog'
        $web.Object | Should -Be 'Page 50100'
        $web.Extension | Should -Be 'Contoso Sales by Contoso 1.2.0.0'
        $web.FirstOtherCode | Should -BeLike '"Contoso Order Check"(CodeUnit 50101).Check line 12*'
        @($web.CallStack).Count | Should -Be 3
    }

    It 'finds the columns by name, not by position' {
        $global:BcTest.Answer = New-TestResponse -Content (New-TelemetryContent -Column ($columnNames | Sort-Object) -EventItem @(
                (New-TestEvent -Time '2026-01-15T10:05:00Z' -Message 'Moved columns.')))
        (Get-BcError -Config $config -Environment 'BC UAT' @period).Errors[0].Message | Should -Be 'Moved columns.'
    }

    It 'keeps an error whose text has another form, on one line' {
        $odd = New-TestEvent -Time '2026-01-15T10:05:00Z'
        $odd['Failure Message'] = "The connection was lost.`nStatus: ok"
        $global:BcTest.Answer = New-TestResponse -Content (New-TelemetryContent -EventItem @($odd))
        $found = (Get-BcError -Config $config -Environment 'BC UAT' @period).Errors[0]
        $found.Message | Should -Be 'The connection was lost. Status: ok'
        $found.Connection | Should -Be ''
    }

    It 'searches the message and the call stack for <Text>' -ForEach @(
        @{ Text = 'dimension VALUE'; Count = 1 }, @{ Text = 'Contoso Order Check'; Count = 1 }, @{ Text = 'nothing like it'; Count = 0 }
    ) {
        $global:BcTest.Answer = New-TestResponse -Content (New-TelemetryContent -EventItem @(
                (New-TestEvent -Time '2026-01-15T10:05:00Z' -Message 'Select a Dimension Value Code.' -Stack $stack)
                (New-TestEvent -Time '2026-01-15T10:06:00Z' -Message 'Something else.')))
        $result = Get-BcError -Config $config -Environment 'BC UAT' @period -Text $Text
        $result.Errors.Count | Should -Be $Count
        $result.ErrorEvents | Should -Be 2
    }

    It 'never takes an unreadable answer for "no errors": <Case>' -ForEach @(
        @{ Case = 'no rows property'; Content = '{"queryColumns":[{"name":"Timestamp","ordinal":0}]}' }
        @{ Case = 'rows that are text'; Content = '{"queryColumns":[{"name":"Timestamp","ordinal":0}],"queryResults":"x"}' }
        @{ Case = 'no column for the message'; Content = '{"queryColumns":[{"name":"Timestamp","ordinal":0}],"queryResults":[["2026-01-15T10:05:00Z"]]}' }
        @{ Case = 'a list'; Content = '[]' }
    ) {
        $global:BcTest.Answer = New-TestResponse -Content $Content
        $result = Get-BcError -Config $config -Environment 'BC UAT' @period
        $result.Status | Should -Be 'failed'
        $result.Events | Should -BeNullOrEmpty
    }

    It 'names the roles after HTTP <Code>, and never tries another account' -ForEach @(
        @{ Code = 403; Status = 'access-denied' }
        # An environment that this partner can't administer looks as if it didn't exist.
        @{ Code = 404; Status = 'not-found' }
    ) {
        $global:BcTest.Answer = New-TestResponse -StatusCode $Code
        $result = Get-BcError -Config $config -Environment 'BC UAT' @period
        $result.Status | Should -Be $Status
        $result.Note | Should -BeLike '*Business Central Administrator*'
        $global:BcTest.Requests.Count | Should -Be 1
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'more than 7 days'; Since = '2026-01-01'; Until = '2026-01-09' }
        @{ Case = 'an end before the start'; Since = '2026-01-15 11:00'; Until = '2026-01-15 10:00' }
        @{ Case = 'a time that is not a time'; Since = '2026-01-15&logCategory=x'; Until = '2026-01-15 10:00' }
    ) {
        $result = Get-BcError -Config $config -Environment 'BC UAT' -Since $Since -Until $Until
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike '*Nothing was sent*'
        $global:BcTest.Requests.Count | Should -Be 0
    }

    It 'reads the last hour by default' {
        $result = Get-BcError -Config $config -Environment 'BC UAT'
        ($result.UntilUtc - $result.SinceUtc).TotalMinutes | Should -Be 60
        [Math]::Abs(([DateTimeOffset]::UtcNow - $result.UntilUtc).TotalMinutes) | Should -BeLessThan 2
    }

    It 'needs an environment with bcEnvironment, and an administrator account' {
        (Get-BcError -Config $config -Environment 'UAT').Status | Should -Be 'not-configured'
        (Get-BcError -Config $config -Environment 'No such').Status | Should -Be 'config-error'
        $config.Access.Remove('environmentAdmin')
        $result = Get-BcError -Config $config -Environment 'BC UAT'
        $result.Status | Should -Be 'not-configured'
        $result.Note | Should -BeLike '*access.environmentAdmin*'
        $global:BcTest.Requests.Count | Should -Be 0
    }
}

Describe 'Business Central apps and changes from the admin center' {
    BeforeEach {
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:BcTest.Requests.Add([string]$Uri.AbsoluteUri); $global:BcTest.Answer }
        $global:BcTest = @{ Requests = [System.Collections.Generic.List[string]]::new(); Answer = $null }
        $config = Get-D365ProjectConfig -Path $templatePath
        $apps = '{"value":[{"id":"1","name":"Base Application","publisher":"Microsoft","version":"29.0.1.2","state":"installed","appType":"global"},' +
        '{"id":"2","name":"Contoso Sales","publisher":"Contoso","version":"1.2.0.0","state":"installed","appType":"pte"},' +
        '{"id":"3","name":"Fabrikam Tax","publisher":"Fabrikam","version":"3.0.0.0","state":"updateFailed","appType":"global","lastUpdateAttemptResult":"failed"}]}'
    }

    It 'shows the apps of other publishers, and only counts those of Microsoft' {
        $global:BcTest.Answer = New-TestResponse -Content $apps
        $result = Get-BcApp -Config $config -Environment 'BC UAT'
        $global:BcTest.Requests | Should -Be @("$adminBase/apps")
        $result.Status | Should -Be 'ok'
        $result.Total, $result.MicrosoftApps | Should -Be @(3, 1)
        $result.Apps.Name | Should -Be @('Contoso Sales', 'Fabrikam Tax')
        $result.Apps[0].Version, $result.Apps[0].AppType | Should -Be @('1.2.0.0', 'pte')
        $result.Apps[1].State | Should -Be 'updateFailed'
    }

    It 'finds a Microsoft app by its name' {
        $global:BcTest.Answer = New-TestResponse -Content $apps
        (Get-BcApp -Config $config -Environment 'BC UAT' -Text 'base app').Apps.Version | Should -Be '29.0.1.2'
    }

    It 'shows the changes, newest first, without people or keys' {
        $global:BcTest.Answer = New-TestResponse -Content ('{"value":[' +
            '{"type":"create","status":"succeeded","createdOn":"2026-01-02T08:00:00Z","completedOn":"2026-01-02T08:20:00Z","createdBy":"alex@contoso.com","parameters":{"applicationVersion":"28.5"}},' +
            '{"type":"update","status":"failed","createdOn":"2026-01-10T01:00:00Z","startedOn":"2026-01-10T01:05:00Z","completedOn":"2026-01-10T02:00:00Z","errorMessage":"The app is not compatible.","parameters":{"sourceVersion":"28.5","targetVersion":"29.0"}},' +
            '{"type":"modify","status":"succeeded","createdOn":"2026-01-05T08:00:00Z","parameters":{"applicationInsightsKey":"made-up-key"}}]}')
        $result = Get-BcChange -Config $config -Environment 'BC UAT'
        $global:BcTest.Requests | Should -Be @("$adminBase/operations")
        $result.Changes.Type | Should -Be @('update', 'modify', 'create')
        $result.Changes[0].StartedUtc, $result.Changes[0].CompletedUtc | Should -Be @('2026-01-10 01:05:00', '2026-01-10 02:00:00')
        $result.Changes[0].Details | Should -Be 'sourceVersion=28.5; targetVersion=29.0'
        $result.Changes[0].Error | Should -Be 'The app is not compatible.'
        ($result | ConvertTo-Json -Depth 6) | Should -Not -Match 'alex@|made-up-key'
        $result.Changes[1].Details | Should -Be 'also changed: applicationInsightsKey (value not shown)'
    }

    It 'never shows a failed or unreadable read as an empty list: <Case>' -ForEach @(
        @{ Case = 'HTTP 500'; Code = 500; Content = '{}'; Status = 'failed' }
        @{ Case = 'no list'; Code = 200; Content = '{}'; Status = 'failed' }
        @{ Case = 'HTTP 403'; Code = 403; Content = '{}'; Status = 'access-denied' }
    ) {
        Mock -ModuleName D365Skills Start-Sleep { }
        $global:BcTest.Answer = New-TestResponse -StatusCode $Code -Content $Content
        $app = Get-BcApp -Config $config -Environment 'BC UAT'
        $app.Status, $app.Total | Should -Be @($Status, $null)
        (Get-BcChange -Config $config -Environment 'BC UAT').Status | Should -Be $Status
    }

    It 'says when the list has more pages that were not read' {
        $global:BcTest.Answer = New-TestResponse -Content '{"value":[],"@odata.nextLink":"https://api.businesscentral.dynamics.com/next"}'
        $result = Get-BcChange -Config $config -Environment 'BC UAT'
        $result.Status | Should -Be 'incomplete'
        $global:BcTest.Requests.Count | Should -Be 1
    }
}

Describe 'The rows that Get-BcDiagnostic.ps1 shows' {
    BeforeEach {
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $global:BcTest = @{ Answer = $null }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:BcTest.Answer }
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'are a summary first, and then the errors' {
        $global:BcTest.Answer = New-TestResponse -Content (New-TelemetryContent -EventItem @(
                (New-TestEvent -Time '2026-01-15T10:05:00Z' -Message 'Select a Dimension Value Code.' -Stack $stack)
                (New-TestEvent -Time '2026-01-15T10:06:00Z' -Message 'Something else.')))
        $result = Get-BcError -Config $config -Environment 'BC UAT' -Since '2026-01-15 10:00' -Until '2026-01-15 11:00' -Text 'dimension'
        $rows = @(ConvertTo-BcDiagnosticRow -Result $result -Project 'Contoso' -Top 10)
        $rows[0].Status, $rows[0].Environment, $rows[0].Type | Should -Be @('ok', 'BC UAT', 'non-production')
        $rows[0].PeriodUtc | Should -Be '2026-01-15 10:00:00 to 2026-01-15 11:00:00'
        $rows[0].ErrorEvents, $rows[0].Matching, $rows[0].Shown | Should -Be @(2, 1, 1)
        $rows[1].Message | Should -Be 'Select a Dimension Value Code.'
        $rows[1].CallStack | Should -BeLike '*CheckDim line 7*Contoso Order Check*'
    }

    It 'say how many errors were left out' {
        $global:BcTest.Answer = New-TestResponse -Content (New-TelemetryContent -EventItem @(1..5 | ForEach-Object {
                    New-TestEvent -Time "2026-01-15T10:0${_}:00Z" -Message "Error $_" }))
        $result = Get-BcError -Config $config -Environment 'BC UAT' -Since '2026-01-15 10:00' -Until '2026-01-15 11:00'
        $rows = @(ConvertTo-BcDiagnosticRow -Result $result -Project 'Contoso' -Top 2)
        $rows.Count | Should -Be 3
        $rows[0].Matching, $rows[0].Shown | Should -Be @(5, 2)
        $rows[1].Message | Should -Be 'Error 5'
    }

    It 'say "not read" after a failed read of <Show>' -ForEach @(@{ Show = 'Errors' }, @{ Show = 'Apps' }, @{ Show = 'Changes' }) {
        $global:BcTest.Answer = New-TestResponse -StatusCode 403
        $result = switch ($Show) {
            'Errors' { Get-BcError -Config $config -Environment 'BC UAT' }
            'Apps' { Get-BcApp -Config $config -Environment 'BC UAT' }
            'Changes' { Get-BcChange -Config $config -Environment 'BC UAT' }
        }
        $rows = @(ConvertTo-BcDiagnosticRow -Result $result -Project 'Contoso' -Top 10)
        $rows.Count | Should -Be 1
        $rows[0].Status, $rows[0].Matching, $rows[0].Shown | Should -Be @('access-denied', 'not read', 'not read')
    }
}

Describe 'Get-BcDiagnostic.ps1' {
    It 'shows <Show> as not read, without sending anything, when the environment has no bcEnvironment' -ForEach @(
        @{ Show = 'Errors' }, @{ Show = 'Apps' }, @{ Show = 'Changes' }) {
        $rows = @(& (Join-Path $scriptsFolder 'Get-BcDiagnostic.ps1') -ProjectFolder $templatePath -Environment 'UAT' -Show $Show)
        $rows.Count | Should -Be 1
        $rows[0].Status, $rows[0].Shown | Should -Be @('not-configured', 'not read')
    }

    It 'refuses a period for anything but errors' {
        { & (Join-Path $scriptsFolder 'Get-BcDiagnostic.ps1') -ProjectFolder $templatePath -Environment 'UAT' -Show Apps -Since '2026-01-15' } |
            Should -Throw '*Nothing was sent*'
    }
}
