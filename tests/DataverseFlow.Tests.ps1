#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'DataRead', 'DataverseFlow') {
        Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force
    }

    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$Content = '{"value":[]}')
        return [pscustomobject]@{
            StatusCode = $StatusCode; Content = $Content
            Headers = @{ 'Content-Type' = @('application/json; odata.metadata=minimal') }
        }
    }

    # A made-up flow: Dataverse trigger on account, steps in a scope and a condition, a child flow, an HTTP step
    # with a secret header and a link with a secret query, and names that try to add lines.
    function New-TestClientData {
        param([string]$TriggerName = 'When an account is changed')
        $definition = [ordered]@{
            '$schema' = 'https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
            parameters = [ordered]@{ '$connections' = @{ type = 'Object' }; '$authentication' = @{ type = 'SecureObject' } }
            triggers = [ordered]@{
                $TriggerName = [ordered]@{
                    type = 'OpenApiConnectionWebhook'
                    inputs = [ordered]@{
                        host = [ordered]@{
                            apiId = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps'
                            connectionName = 'shared_commondataserviceforapps'; operationId = 'SubscribeWebhookTrigger'
                        }
                        parameters = [ordered]@{
                            'subscriptionRequest/message' = 3; 'subscriptionRequest/entityname' = 'account'
                            'subscriptionRequest/scope' = 4; 'subscriptionRequest/filteringattributes' = 'name,creditlimit'
                            'subscriptionRequest/filterexpression' = "statecode eq 0`nStatus: ok"
                            'subscriptionRequest/runas' = 3
                        }
                    }
                }
            }
            actions = [ordered]@{
                'Get the owner' = [ordered]@{
                    type = 'OpenApiConnection'; runAfter = @{}
                    inputs = [ordered]@{
                        host = [ordered]@{
                            apiId = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps'
                            connectionName = 'shared_commondataserviceforapps'; operationId = 'GetItem'
                        }
                        parameters = [ordered]@{ entityName = 'systemusers'; recordId = "@triggerOutputs()?['body/_ownerid_value']" }
                    }
                }
                "Check`nStatus: ok" = [ordered]@{
                    type = 'If'; expression = @{ equals = @(1, 1) }
                    actions = [ordered]@{
                        'Update the account' = [ordered]@{
                            type = 'OpenApiConnection'
                            inputs = [ordered]@{
                                host = [ordered]@{
                                    apiId = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps'
                                    connectionName = 'shared_commondataserviceforapps'; operationId = 'UpdateOnlyRecord'
                                }
                                parameters = [ordered]@{ entityName = 'accounts'; recordId = '@{triggerOutputs()}'; 'item/name' = 'Fabrikam' }
                            }
                        }
                    }
                    else = [ordered]@{
                        actions = [ordered]@{
                            'Call the child flow' = [ordered]@{
                                type = 'Workflow'
                                inputs = [ordered]@{ host = @{ workflowReferenceName = '00000000-0000-0000-0000-000000000042' } }
                            }
                        }
                    }
                }
                'Send to the service' = [ordered]@{
                    type = 'Http'
                    inputs = [ordered]@{
                        method = 'POST'
                        uri = "https://api.contoso.com/orders/v1?code=SECRET-QUERY&x=1"
                        headers = @{ Authorization = 'Bearer SECRET-HEADER' }
                        body = @{ site = "@{parameters('Contoso Site (contoso_site)')}"; file = 'https://contoso.sharepoint.com/sites/Sales/Shared%20Documents?sig=SECRET-SIG' }
                    }
                }
            }
        }
        $clientData = [ordered]@{
            properties = [ordered]@{
                connectionReferences = [ordered]@{
                    shared_commondataserviceforapps = [ordered]@{
                        runtimeSource = 'embedded'
                        connection = @{ connectionReferenceLogicalName = 'contoso_sharedcommondataserviceforapps_1a2b3' }
                        api = @{ name = 'shared_commondataserviceforapps' }
                    }
                    shared_office365 = [ordered]@{
                        runtimeSource = 'invoker'; connection = @{}; api = @{ name = 'shared_office365' }
                    }
                }
                definition = $definition
            }
            schemaVersion = '1.0.0.0'
        }
        return $clientData | ConvertTo-Json -Depth 30 -Compress
    }

    # One row of the workflow table, as the Web API sends it.
    function New-TestFlowRow {
        param(
            [string]$Name = 'Contoso account sync', [string]$Id = '00000000-0000-0000-0000-000000000011',
            [int]$State = 1, [AllowNull()][string]$ClientData = (New-TestClientData), [object]$Compressed = $null
        )
        $stateLabel = @{ 0 = 'Draft'; 1 = 'Activated'; 2 = 'Suspended' }[$State]
        $label = '@' + 'OData.Community.Display.V1.FormattedValue'
        return [ordered]@{
            name = $Name; workflowid = $Id; statecode = $State; "statecode$label" = $stateLabel
            ismanaged = $false; modifiedon = '2026-11-30T10:00:00Z'; _ownerid_value = '00000000-0000-0000-0000-000000000099'
            "_ownerid_value$label" = 'Contoso Admin'; modernflowtype = 0
            clientdata = $ClientData; clientdataiscompressed = $Compressed
        }
    }

    function ConvertTo-TestAnswer {
        param([object[]]$Rows = @(), [switch]$NextPage, [string]$Count)
        $answer = [ordered]@{ value = @($Rows) }
        if ($NextPage) { $answer['@odata.nextLink'] = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/next' }
        if ($Count) { $answer['@odata.count'] = [int]$Count }
        return New-TestResponse -Content ($answer | ConvertTo-Json -Depth 40 -Compress)
    }

    # Answers by table. Every table name in the checks is a real table here.
    function Set-TestService {
        param([hashtable]$Tables)
        $global:FlowTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:FlowTestTables = $Tables
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:FlowTestUris.Add($Uri)
            $path = $Uri.AbsolutePath
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match([uri]::UnescapeDataString($Uri.Query), "EntitySetName eq '([^']+)'").Groups[1].Value
                return [pscustomobject]@{
                    StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }
                    Content = (@{ value = @(@{ EntitySetName = $name }) } | ConvertTo-Json -Compress)
                }
            }
            $table = $path.Substring('/api/data/v9.2/'.Length)
            if ($global:FlowTestTables.ContainsKey($table)) { return $global:FlowTestTables[$table] }
            return [pscustomobject]@{
                StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"error":{"message":"not here"}}'
            }
        }
    }

    function Get-SentQuery {
        # The queries of all requests to this table, decoded and joined with ' || '.
        param([string]$Table)
        $sent = @($global:FlowTestUris | Where-Object { $_.AbsolutePath -eq "/api/data/v9.2/$Table" })
        return (@($sent | ForEach-Object { [uri]::UnescapeDataString($_.Query) }) -join ' || ')
    }

    function Get-AllText {
        param([object]$Value)
        return ($Value | ConvertTo-Json -Depth 20)
    }
}

AfterAll {
    Remove-Variable -Name FlowTestUris, FlowTestTables -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Flow definition summary' {
    BeforeAll {
        $summary = ConvertFrom-FlowDefinition -ClientData (New-TestClientData)
        $allText = Get-AllText $summary
    }

    It 'reads the Dataverse trigger with labels from the Callback Registration table' {
        $summary.Status | Should -Be 'ok'
        $trigger = @($summary.Triggers)[0]
        $trigger.Operation | Should -Be 'SubscribeWebhookTrigger'
        $trigger.Connector | Should -Be 'shared_commondataserviceforapps'
        $trigger.Table | Should -Be 'account'
        $trigger.ChangeType | Should -Be '3 (Modified)'
        $trigger.Scope | Should -Be '4 (Organization)'
        $trigger.RunAs | Should -Be '3 (Flow owner)'
        $trigger.SelectColumns | Should -Be 'name,creditlimit'
    }

    It 'lists steps inside conditions with their path, connector, operation and table' {
        $steps = @($summary.Actions)
        $steps.Count | Should -Be 5
        $summary.ActionCount | Should -Be 5
        $update = $steps | Where-Object Name -EQ 'Update the account'
        $update.Path | Should -Be 'Check Status: ok > Update the account'
        $update.Operation | Should -Be 'UpdateOnlyRecord'
        $update.Table | Should -Be 'accounts'
        ($steps | Where-Object Name -EQ 'Call the child flow').ChildFlow | Should -Be '00000000-0000-0000-0000-000000000042'
        ($steps | Where-Object Name -EQ 'Get the owner').Table | Should -Be 'systemusers'
    }

    It 'lists connection references, environment variables and link addresses' {
        $references = @($summary.ConnectionReferences)
        $references.Count | Should -Be 2
        ($references | Where-Object Connector -EQ 'shared_commondataserviceforapps').LogicalName |
            Should -Be 'contoso_sharedcommondataserviceforapps_1a2b3'
        ($references | Where-Object Connector -EQ 'shared_office365').Source | Should -Be 'invoker'
        $summary.EnvironmentVariables | Should -Be @('Contoso Site (contoso_site)')
        $summary.Links | Should -Contain 'https://api.contoso.com/orders/v1'
        $summary.Links | Should -Contain 'https://contoso.sharepoint.com/sites/Sales/Shared%20Documents'
    }

    It 'hides the part of an address that looks like a key: <Link>' -ForEach @(
        @{ Link = 'https://contoso.webhook.office.com/webhookb2/00000000-0000-0000-0000-000000000001/IncomingWebhook/0123456789abcdef0123456789abcdef/x'
            Expected = 'https://contoso.webhook.office.com/webhookb2/(...)/IncomingWebhook/(...)/x' }
        @{ Link = 'https://hooks.example.com/services/T0000/B0000/MadeUp0123456789MadeUp01'; Expected = 'https://hooks.example.com/services/T0000/B0000/(...)' }
        @{ Link = 'https://contoso.sharepoint.com/sites/Sales/Shared%20Documents%202026'; Expected = 'https://contoso.sharepoint.com/sites/Sales/Shared%20Documents%202026' }
        @{ Link = 'https://api.contoso.com'; Expected = 'https://api.contoso.com' }
    ) {
        ConvertTo-SafeLink -Link $Link | Should -BeExactly $Expected
    }

    It 'reads a definition that is deeper than 64 levels' {
        $deep = ('{"a":' * 70) + '1' + ('}' * 70)
        $data = (New-TestClientData).Replace('"method":"POST"', '"method":"POST","deep":' + $deep)
        $data | Should -BeLike '*"deep":*'
        (ConvertFrom-FlowDefinition -ClientData $data).Status | Should -Be 'ok'
    }

    It 'never shows query strings, headers, bodies or record values' {
        foreach ($secret in 'SECRET-QUERY', 'SECRET-HEADER', 'SECRET-SIG', 'Fabrikam', 'Bearer', 'code=', 'sig=') {
            $allText | Should -Not -BeLike "*$secret*"
        }
    }

    It 'keeps text from the definition on one line' {
        foreach ($value in @($summary.Actions.Path) + @($summary.Triggers.FilterRows)) {
            $value | Should -Not -Match '[\r\n]'
        }
        @($summary.Triggers)[0].FilterRows | Should -Be 'statecode eq 0 Status: ok'
    }

    It 'shows an unknown number without a label' {
        $data = (New-TestClientData).Replace('"subscriptionRequest/message":3', '"subscriptionRequest/message":9')
        @((ConvertFrom-FlowDefinition -ClientData $data).Triggers)[0].ChangeType | Should -Be '9'
    }

    It 'shows a value that is not a plain name as hidden' {
        $data = (New-TestClientData).Replace('"entityName":"accounts"', '"entityName":"@{variables(''t'')}"')
        $step = @((ConvertFrom-FlowDefinition -ClientData $data).Actions) | Where-Object Name -EQ 'Update the account'
        $step.Table | Should -Be '(expression)'
    }

    It 'returns <Status> for <Case>, never an empty summary' -ForEach @(
        @{ Case = 'text that is not JSON'; Data = 'not json'; Status = 'unreadable' }
        @{ Case = 'JSON without a definition'; Data = '{"properties":{}}'; Status = 'unreadable' }
        @{ Case = 'an empty value'; Data = ''; Status = 'unreadable' }
    ) {
        $result = ConvertFrom-FlowDefinition -ClientData $Data
        $result.Status | Should -Be $Status
        $result.Note | Should -Not -BeNullOrEmpty
    }

    It 'shows at most <Max> steps and says how many there are' -ForEach @(@{ Max = 2 }) {
        $result = ConvertFrom-FlowDefinition -ClientData (New-TestClientData) -MaxActions $Max
        @($result.Actions).Count | Should -Be $Max
        $result.ActionCount | Should -Be 5
    }
}

Describe 'List of flows' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'reads only cloud flow definitions and shows the trigger of each' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow)) }
        $result = Get-D365FlowList -Config $config -Environment 'UAT' -Query @{}
        $result.Status | Should -Be 'ok'
        $query = Get-SentQuery -Table 'workflows'
        $query | Should -BeLike '*category eq 5 and type eq 1*'
        $query | Should -BeLike '*clientdata*'
        $row = @($result.Rows)[0]
        $row.Name | Should -Be 'Contoso account sync'
        $row.State | Should -Be 'Activated'
        $row.Trigger | Should -Be 'Dataverse account: 3 (Modified)'
        $result.HasMore | Should -BeFalse
    }

    It 'filters by state and by a part of the name' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow)) }
        $null = Get-D365FlowList -Config $config -Environment 'UAT' -Query @{ State = 'On'; Name = 'sync' }
        Get-SentQuery -Table 'workflows' | Should -BeLike "*category eq 5 and type eq 1 and contains(name,'sync') and statecode eq 1*"
    }

    It 'keeps only flows that start on or use the table' {
        $other = New-TestFlowRow -Name 'Contoso other' -Id '00000000-0000-0000-0000-000000000012' -ClientData (
            (New-TestClientData).Replace('"account"', '"contact"').Replace('"accounts"', '"contacts"'))
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow), $other) }
        $result = Get-D365FlowList -Config $config -Environment 'UAT' -Query @{ Table = @('account', 'accounts') }
        @($result.Rows).Name | Should -Be @('Contoso account sync')
        @($result.Rows)[0].TableUse | Should -Be 'trigger, steps'
    }

    It 'says that the list is a part when the service has more rows' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow)) -NextPage }
        (Get-D365FlowList -Config $config -Environment 'UAT' -Query @{}).HasMore | Should -BeTrue
    }

    It 'keeps only the members of a solution' {
        $member = New-TestFlowRow
        $other = New-TestFlowRow -Name 'Contoso other' -Id '00000000-0000-0000-0000-000000000012'
        Set-TestService @{
            workflows = ConvertTo-TestAnswer -Rows @($member, $other)
            solutions = ConvertTo-TestAnswer -Rows @(@{ solutionid = '00000000-0000-0000-0000-000000000077'; friendlyname = 'Contoso automation' })
            solutioncomponents = ConvertTo-TestAnswer -Rows @(@{ objectid = '00000000-0000-0000-0000-000000000011' })
        }
        $result = Get-D365FlowList -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_automation' }
        @($result.Rows).Name | Should -Be @('Contoso account sync')
        Get-SentQuery -Table 'solutioncomponents' | Should -BeLike '*_solutionid_value eq 00000000-0000-0000-0000-000000000077 and componenttype eq 29*'
    }

    It 'returns not-found for an unknown solution, never an empty list' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow)); solutions = ConvertTo-TestAnswer }
        $result = Get-D365FlowList -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_missing' }
        $result.Status | Should -Be 'not-found'
        @($result.Rows).Count | Should -Be 0
    }

    It 'counts the flows that a table search could not read, and says that more rows match than it shows' {
        $second = New-TestFlowRow -Name 'Contoso account copy' -Id '00000000-0000-0000-0000-000000000012'
        $compressed = New-TestFlowRow -Name 'Contoso compressed' -Id '00000000-0000-0000-0000-000000000013' -ClientData $null -Compressed $true
        $broken = New-TestFlowRow -Name 'Contoso broken' -Id '00000000-0000-0000-0000-000000000014' -ClientData 'not json'
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow), $second, $compressed, $broken) }
        $result = Get-D365FlowList -Config $config -Environment 'UAT' -Query @{ Table = @('account'); Top = 1 }
        $result.Matching | Should -Be 2
        @($result.Rows).Count | Should -Be 1
        $result.HasMore | Should -BeTrue
        $result.Note | Should -BeLike '2 flow(s) have a definition that could not be read*'
    }

    It 'shows a compressed definition as not read' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow -ClientData $null -Compressed $true)) }
        @((Get-D365FlowList -Config $config -Environment 'UAT' -Query @{}).Rows)[0].Trigger | Should -BeLike 'not read*'
    }

    It 'refuses a wrong state or table name before sending anything' -ForEach @(
        @{ Query = @{ State = 'Running' } }
        @{ Query = @{ Table = @("account' or 1 eq 1") } }
        @{ Query = @{ Solution = 'a b' } }
    ) {
        Set-TestService @{}
        $result = Get-D365FlowList -Config $config -Environment 'UAT' -Query $Query
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'One flow' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
    }

    It 'finds the flow by its exact name and checks its connection references' {
        Set-TestService @{
            workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow))
            connectionreferences = ConvertTo-TestAnswer -Rows @(@{
                    connectionreferencelogicalname = 'contoso_sharedcommondataserviceforapps_1a2b3'; connectionid = $null
                    connectorid = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps'; statecode = 0
                })
        }
        $result = Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow 'Contoso account sync'
        $result.Status | Should -Be 'ok'
        Get-SentQuery -Table 'workflows' | Should -BeLike "*name eq 'Contoso account sync'*"
        $reference = @($result.ConnectionReferences) | Where-Object LogicalName -EQ 'contoso_sharedcommondataserviceforapps_1a2b3'
        $reference.Connected | Should -Be 'no'
        (@($result.ConnectionReferences) | Where-Object Connector -EQ 'shared_office365').Connected | Should -Be 'no connection reference (connection source: invoker)'
        $result.Definition.Status | Should -Be 'ok'
        $child = @($result.ChildFlows)[0]
        $child.Id | Should -Be '00000000-0000-0000-0000-000000000042'
        $child.Name | Should -Be 'Contoso account sync (Activated)'
        Get-SentQuery -Table 'workflows' | Should -BeLike '*workflowid eq 00000000-0000-0000-0000-000000000042*'
    }

    It 'finds the flow by its ID' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow)); connectionreferences = ConvertTo-TestAnswer }
        $null = Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow '00000000-0000-0000-0000-000000000011'
        Get-SentQuery -Table 'workflows' | Should -BeLike '*workflowid eq 00000000-0000-0000-0000-000000000011*'
    }

    It 'never guesses between flows with the same name' {
        $second = New-TestFlowRow -Id '00000000-0000-0000-0000-000000000012' -State 0
        Set-TestService @{ workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow), $second) }
        $result = Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow 'Contoso account sync'
        $result.Status | Should -Be 'several-found'
        @($result.Matches).Count | Should -Be 2
        $result.Definition | Should -BeNullOrEmpty
    }

    It 'returns not-found when no flow is visible, and says that the account may not see it' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer }
        $result = Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow 'Contoso missing'
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*this account*'
    }

    It 'searches for a name with an emoji or a semicolon, and refuses one with a line break' {
        Set-TestService @{ workflows = ConvertTo-TestAnswer }
        $rocket = [char]::ConvertFromUtf32(0x1F680)
        $result = Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow "Contoso sync $rocket; daily"
        $result.Status | Should -Be 'not-found'
        Get-SentQuery -Table 'workflows' | Should -BeLike "*name eq 'Contoso sync $rocket; daily'*"
        (Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow "Contoso`nsync").Status | Should -Be 'config-error'
    }

    It 'returns the status of a failed read: <Code>' -ForEach @(
        @{ Code = 403; Status = 'access-denied' }
        @{ Code = 401; Status = 'sign-in-required' }
    ) {
        Set-TestService @{ workflows = New-TestResponse -StatusCode $Code -Content '{"error":{"message":"no"}}' }
        $result = Get-D365FlowDetail -Config $config -Environment 'UAT' -Flow 'Contoso account sync'
        $result.Status | Should -Be $Status
        $result.Definition | Should -BeNullOrEmpty
    }
}

Describe 'Runs of a flow' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $run = @{
            name = '0858400000000000000000000000CU01'; status = 'Failed'; starttime = '2026-12-02T10:00:00Z'
            endtime = '2026-12-02T10:00:05Z'; duration = 5; triggertype = 'Automated'; errorcode = 'ActionFailed'
            errormessage = "The step failed.`nStatus: ok " + ('x' * 900)
        }
    }

    It 'reads the runs of the flow, newest first, with the history setting' {
        Set-TestService @{
            workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow))
            flowruns = ConvertTo-TestAnswer -Rows @($run) -Count '1'
            organizations = ConvertTo-TestAnswer -Rows @(@{ flowruntimetoliveinseconds = 2419200 })
        }
        $result = Get-D365FlowRun -Config $config -Environment 'UAT' -Flow 'Contoso account sync' -Query @{ Failed = $true; Since = '2026-12-01' }
        $result.Status | Should -Be 'ok'
        $query = Get-SentQuery -Table 'flowruns'
        $query | Should -BeLike "*_workflow_value eq 00000000-0000-0000-0000-000000000011 and status eq 'Failed' and starttime ge 2026-12-01*"
        $query | Should -BeLike '*$orderby=starttime desc*'
        $result.RunHistory | Should -Be 'kept for 28 days'
        $row = @($result.Rows)[0]
        $row.Status | Should -Be 'Failed'
        $row.DurationMs | Should -Be '5'
        $row.ErrorMessage | Should -Not -Match '[\r\n]'
        $row.ErrorMessage.Length | Should -BeLessOrEqual 530
        $row.ErrorMessage | Should -BeLike "*[[]cut: *"
    }

    It 'never says that the flow did not run when no run is visible' {
        Set-TestService @{
            workflows = ConvertTo-TestAnswer -Rows @((New-TestFlowRow))
            flowruns = ConvertTo-TestAnswer -Count '0'
            organizations = ConvertTo-TestAnswer -Rows @(@{ flowruntimetoliveinseconds = 0 })
        }
        $result = Get-D365FlowRun -Config $config -Environment 'UAT' -Flow 'Contoso account sync' -Query @{}
        $result.Status | Should -Be 'ok'
        @($result.Rows).Count | Should -Be 0
        $result.RunHistory | Should -Be 'turned off (not saved in Dataverse)'
        $result.Note | Should -BeLike '*solution*'
        $result.Note | Should -BeLike '*owner*'
    }

    It 'refuses a wrong date before sending anything' {
        Set-TestService @{}
        $result = Get-D365FlowRun -Config $config -Environment 'UAT' -Flow 'Contoso account sync' -Query @{ Since = '2026-02-30' }
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}
