#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'DataRead', 'DataverseFlow', 'DataverseAudit') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $script:Label = '@' + 'OData.Community.Display.V1.FormattedValue'

    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$Content = '{"value":[]}')
        return [pscustomobject]@{ StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @('application/json') } }
    }

    function New-TestAuditRow {
        param(
            [string]$Date = '2026-12-01T16:39:46Z', [int]$Operation = 2, [string]$OperationLabel = 'Update',
            [int]$Action = 2, [string]$ActionLabel = 'Update', [string]$User = 'Contoso Admin', [AllowNull()][string]$CallingUser,
            [string]$Table = 'account', [string]$Record = '00000000-0000-0000-0000-000000000021'
        )
        $change = @{ changedAttributes = @(
                @{ logicalName = 'name'; oldValue = 'Fabrikam Old'; newValue = "Fabrikam New`nStatus: ok" }
                @{ logicalName = 'statuscode'; oldValue = '1'; newValue = '2'; oldName = 'Active'; newName = 'On hold' }
            ) } | ConvertTo-Json -Depth 5 -Compress
        $row = [ordered]@{
            createdon = $Date; operation = $Operation; "operation$($script:Label)" = $OperationLabel
            action = $Action; "action$($script:Label)" = $ActionLabel
            _userid_value = '00000000-0000-0000-0000-000000000031'; "_userid_value$($script:Label)" = $User
            _callinguserid_value = $null; objecttypecode = $Table; _objectid_value = $Record; changedata = $change
        }
        if ($CallingUser) {
            $row._callinguserid_value = '00000000-0000-0000-0000-000000000032'
            $row["_callinguserid_value$($script:Label)"] = $CallingUser
        }
        return $row
    }

    function ConvertTo-TestAnswer {
        param([object[]]$Rows = @(), [switch]$NextPage, [string]$Count)
        $answer = [ordered]@{ value = @($Rows) }
        if ($NextPage) { $answer['@odata.nextLink'] = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/next' }
        if ($Count) { $answer['@odata.count'] = [int]$Count }
        return New-TestResponse -Content ($answer | ConvertTo-Json -Depth 20 -Compress)
    }

    function Set-TestService {
        param([hashtable]$Tables)
        $global:AuditTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:AuditTestTables = $Tables
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:AuditTestUris.Add($Uri)
            $path = $Uri.AbsolutePath
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match([uri]::UnescapeDataString($Uri.Query), "EntitySetName eq '([^']+)'").Groups[1].Value
                return [pscustomobject]@{
                    StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }
                    Content = (@{ value = @(@{ EntitySetName = $name }) } | ConvertTo-Json -Compress)
                }
            }
            $table = $path.Substring('/api/data/v9.2/'.Length)
            if ($global:AuditTestTables.ContainsKey($table)) { return $global:AuditTestTables[$table] }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"error":{"message":"no"}}' }
        }
    }

    function Get-SentQuery {
        param([string]$Table)
        $sent = @($global:AuditTestUris | Where-Object { $_.AbsolutePath -eq "/api/data/v9.2/$Table" })
        return (@($sent | ForEach-Object { [uri]::UnescapeDataString($_.Query) }) -join ' || ')
    }
}

AfterAll {
    Remove-Variable -Name AuditTestUris, AuditTestTables -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Changes in one audit row' {
    It 'names the changed columns without their values' {
        $change = ConvertFrom-AuditChange -ChangeData ((New-TestAuditRow).changedata)
        $change.Changed | Should -Be 'name, statuscode'
        @($change.Values).Count | Should -Be 0
    }

    It 'shows old and new values only for the asked columns, on one line, with labels' {
        $change = ConvertFrom-AuditChange -ChangeData ((New-TestAuditRow).changedata) -Column 'statuscode', 'name'
        $values = @($change.Values)
        $values | Should -Contain 'statuscode: Active (1) -> On hold (2)'
        $values | Should -Contain 'name: Fabrikam Old -> Fabrikam New Status: ok'
    }

    It 'shows a value that was cleared or set for the first time as (empty)' {
        $data = '{"changedAttributes":[{"logicalName":"telephone1","oldValue":"555-0100","newValue":null},{"logicalName":"fax","oldValue":null,"newValue":"555-0101"}]}'
        @((ConvertFrom-AuditChange -ChangeData $data -Column 'telephone1', 'fax').Values) |
            Should -Be @('telephone1: 555-0100 -> (empty)', 'fax: (empty) -> 555-0101')
    }

    It 'says when the change data is missing or unreadable' -ForEach @(@{ Data = '' }, @{ Data = 'not json' }) {
        (ConvertFrom-AuditChange -ChangeData $Data).Changed | Should -BeLike 'not shown*'
    }
}

Describe 'History of one record' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'reads the audit rows of the record, newest first, and never shows values that were not asked for' {
        Set-TestService @{
            audits = ConvertTo-TestAnswer -Rows @((New-TestAuditRow -CallingUser '# Contoso integration')) -Count '1'
            organizations = ConvertTo-TestAnswer -Rows @(@{ isauditenabled = $true; auditretentionperiodv2 = 30 })
        }
        $result = Get-D365RecordHistory -Config $config -Environment 'UAT' -Query @{ Id = '00000000-0000-0000-0000-000000000021' }
        $result.Status | Should -Be 'ok'
        $query = Get-SentQuery -Table 'audits'
        $query | Should -BeLike '*_objectid_value eq 00000000-0000-0000-0000-000000000021*'
        $query | Should -BeLike '*$orderby=createdon desc*'
        $row = @($result.Rows)[0]
        $row.By | Should -Be 'Contoso Admin'
        $row.OnBehalfOf | Should -Be '# Contoso integration'
        $row.Operation | Should -Be 'Update'
        $row.Changed | Should -Be 'name, statuscode'
        ($result | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*Fabrikam*'
        $result.Auditing | Should -BeLike 'on for the environment, kept for 30 days.*'
    }

    It 'leaves out rows of another table when a table is given' {
        Set-TestService @{
            audits = ConvertTo-TestAnswer -Rows @((New-TestAuditRow), (New-TestAuditRow -Table 'contact'))
            organizations = ConvertTo-TestAnswer -Rows @(@{ isauditenabled = $true; auditretentionperiodv2 = -1 })
        }
        $result = Get-D365RecordHistory -Config $config -Environment 'UAT' -Query @{ Id = '00000000-0000-0000-0000-000000000021'; Table = 'account' }
        @($result.Rows).Count | Should -Be 1
    }

    It 'says that the rows are for another table when the given table leaves them all out' {
        Set-TestService @{
            audits = ConvertTo-TestAnswer -Rows @((New-TestAuditRow), (New-TestAuditRow)) -Count '2'
            organizations = ConvertTo-TestAnswer -Rows @(@{ isauditenabled = $true; auditretentionperiodv2 = 30 })
        }
        # The plural name is what the other data commands use, so it's an easy mistake.
        $result = Get-D365RecordHistory -Config $config -Environment 'UAT' -Query @{ Id = '00000000-0000-0000-0000-000000000021'; Table = 'accounts' }
        $result.Status | Should -Be 'ok'
        @($result.Rows).Count | Should -Be 0
        $result.Note | Should -BeLike "2 audit rows were read*none is for the table 'accounts'*for account.*"
        $result.Note | Should -Not -BeLike '*Auditing may be off*'
    }

    It 'never says that nobody changed the record when no rows are visible' {
        Set-TestService @{
            audits = ConvertTo-TestAnswer -Count '0'
            organizations = ConvertTo-TestAnswer -Rows @(@{ isauditenabled = $false; auditretentionperiodv2 = 30 })
        }
        $result = Get-D365RecordHistory -Config $config -Environment 'UAT' -Query @{ Id = '00000000-0000-0000-0000-000000000021' }
        $result.Status | Should -Be 'ok'
        $result.Auditing | Should -BeLike 'off for the environment*'
        $result.Note | Should -BeLike "*doesn't prove*"
    }

    It 'returns access-denied when the account cannot read the audit' {
        Set-TestService @{ audits = New-TestResponse -StatusCode 403 -Content '{"error":{"message":"no privilege"}}' }
        $result = Get-D365RecordHistory -Config $config -Environment 'UAT' -Query @{ Id = '00000000-0000-0000-0000-000000000021' }
        $result.Status | Should -Be 'access-denied'
        @($result.Rows).Count | Should -Be 0
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a wrong ID'; Query = @{ Id = '42' } }
        @{ Case = 'a wrong column'; Query = @{ Id = '00000000-0000-0000-0000-000000000021'; Column = @("name' or 1 eq 1") } }
        @{ Case = 'a wrong table'; Query = @{ Id = '00000000-0000-0000-0000-000000000021'; Table = 'a b' } }
    ) {
        Set-TestService @{}
        $result = Get-D365RecordHistory -Config $config -Environment 'UAT' -Query $Query
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Changes by one user in a time window' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'counts the changes by table and shows the first rows' {
        Set-TestService @{
            audits = ConvertTo-TestAnswer -Rows @(
                (New-TestAuditRow), (New-TestAuditRow -Record '00000000-0000-0000-0000-000000000022'), (New-TestAuditRow -Table 'contact')
            ) -Count '3'
        }
        $result = Get-D365UserChange -Config $config -Environment 'UAT' -Query @{
            User = '00000000-0000-0000-0000-000000000031'; From = '2026-12-01T16:30:00Z'; To = '2026-12-01T16:45:00Z'
        }
        $result.Status | Should -Be 'ok'
        Get-SentQuery -Table 'audits' |
            Should -BeLike '*_userid_value eq 00000000-0000-0000-0000-000000000031 and createdon ge 2026-12-01T16:30:00Z and createdon le 2026-12-01T16:45:00Z*'
        $result.ByTable | Should -Be @('account Update: 2', 'contact Update: 1')
        ($result | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*Fabrikam*'
        $result.HasMore | Should -BeFalse
    }

    It 'says that there are more rows when it shows only the first ones' {
        Set-TestService @{
            audits = ConvertTo-TestAnswer -Rows @(
                (New-TestAuditRow), (New-TestAuditRow -Record '00000000-0000-0000-0000-000000000022'), (New-TestAuditRow -Table 'contact')
            ) -Count '3'
        }
        $result = Get-D365UserChange -Config $config -Environment 'UAT' -Query @{
            User = '00000000-0000-0000-0000-000000000031'; From = '2026-12-01T16:30:00Z'; To = '2026-12-01T16:45:00Z'; Top = 2
        }
        @($result.Rows).Count | Should -Be 2
        $result.HasMore | Should -BeTrue
        $result.ByTable | Should -Be @('account Update: 2', 'contact Update: 1')
    }

    It 'refuses a window of more than one day, or an end before the start' -ForEach @(
        @{ From = '2026-12-01T00:00:00Z'; To = '2026-12-03T00:00:00Z' }
        @{ From = '2026-12-02T00:00:00Z'; To = '2026-12-01T00:00:00Z' }
        @{ From = '2026-12-01'; To = '2026-12-01T10:00:00Z' }
    ) {
        Set-TestService @{}
        $result = Get-D365UserChange -Config $config -Environment 'UAT' -Query @{ User = '00000000-0000-0000-0000-000000000031'; From = $From; To = $To }
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}
