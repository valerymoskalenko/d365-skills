#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'DataRead', 'DataverseFlow', 'DualWrite') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }

    function Set-TestService {
        param([hashtable]$Answers)
        $global:DualWriteTestUris = [System.Collections.Generic.List[uri]]::new()
        $global:DualWriteTestAnswers = $Answers
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:DualWriteTestUris.Add($Uri)
            $path = $Uri.AbsolutePath
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match([uri]::UnescapeDataString($Uri.Query), "EntitySetName eq '([^']+)'").Groups[1].Value
                $content = @{ value = @(@{ EntitySetName = $name }) } | ConvertTo-Json -Compress
                return [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }; Content = $content }
            }
            $key = "$($Uri.Host)$path"
            if ($global:DualWriteTestAnswers.ContainsKey($key)) {
                $answer = $global:DualWriteTestAnswers[$key]
                return [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }; Content = ($answer | ConvertTo-Json -Depth 10 -Compress) }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"error":{"message":"no"}}' }
        }
    }

    $script:FoMaps = 'contoso-uat.operations.dynamics.com/data/DualWriteProjectConfigurations'
    $script:UatTemplates = 'contoso-uat.crm.dynamics.com/api/data/v9.2/msdyn_dualwriteentitymaps'
    $script:ProdTemplates = 'contoso.crm.dynamics.com/api/data/v9.2/msdyn_dualwriteentitymaps'
}

AfterAll {
    Remove-Variable -Name DualWriteTestUris, DualWriteTestAnswers -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Dual-write maps in F&O' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'shows one row per map with the status of writes and deletes, and never asks for connection strings' {
        Set-TestService @{ $script:FoMaps = @{ value = @(
                    @{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Enabled'; AsyncMode = 'RequiredSync'; IsDebugMode = 'No'; QueryFilterExpression = "a`nb" }
                    @{ ProjectName = 'p1_del'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; Status = 'Disabled' }
                    @{ ProjectName = 'p2'; InternalEntityName = 'Vendors V2'; ExternalEntityName = 'msdyn_vendors'; Status = 'Enabled' }
                ) } }
        $result = Get-D365DualWriteMap -Config $config -Environment 'UAT' -Query @{ Table = 'customer' }
        $result.Status | Should -Be 'ok'
        $row = @($result.Rows)
        $row.Count | Should -Be 1
        $row[0].Status | Should -Be 'Enabled'
        $row[0].DeleteStatus | Should -Be 'Disabled'
        $row[0].Filter | Should -Be 'a b'
        $query = [uri]::UnescapeDataString(@($global:DualWriteTestUris)[-1].Query)
        $query | Should -BeLike '*cross-company=true*'
        foreach ($secret in 'ServiceBusConnectionString', 'StorageAccountSASConnectionString', 'FieldMap', 'ExternalLookupUrls', 'PartitionMap') {
            $query | Should -Not -BeLike "*$secret*"
        }
        $query | Should -BeLike '*$select=*'
    }

    It 'refuses a table text with quotes before sending anything' {
        Set-TestService @{}
        $result = Get-D365DualWriteMap -Config $config -Environment 'UAT' -Query @{ Table = "a' or 1 eq 1" }
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Dual-write templates' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'lists only the templates that differ from the other environment' {
        Set-TestService @{
            $script:UatTemplates = @{ value = @(
                    @{ msdyn_name = 'Contoso accounts'; msdyn_version = '1.0.0.2'; ismanaged = $false; modifiedon = '2026-01-01T00:00:00Z' }
                    @{ msdyn_name = 'Contoso vendors'; msdyn_version = '1.0.0.1'; ismanaged = $true; modifiedon = '2026-01-01T00:00:00Z' }
                    @{ msdyn_name = 'Contoso vendors'; msdyn_version = '1.0.0.0'; ismanaged = $true; modifiedon = '2025-01-01T00:00:00Z' }
                    @{ msdyn_name = 'Contoso only here'; msdyn_version = '1.0.0.0'; ismanaged = $false; modifiedon = '2026-01-01T00:00:00Z' }
                ) }
            $script:ProdTemplates = @{ value = @(
                    @{ msdyn_name = 'Contoso accounts'; msdyn_version = '1.0.0.1'; ismanaged = $false }
                    @{ msdyn_name = 'Contoso vendors'; msdyn_version = '1.0.0.1'; ismanaged = $true }
                    @{ msdyn_name = 'Contoso only there'; msdyn_version = '1.0.0.0'; ismanaged = $false }
                ) }
        }
        $result = Get-D365DualWriteTemplate -Config $config -Environment 'UAT' -Query @{ CompareWith = 'PROD' }
        $result.Status | Should -Be 'ok'
        $rows = @($result.Rows)
        $rows.Map | Should -Be @('Contoso accounts', 'Contoso only here', 'Contoso only there', 'Contoso vendors')
        ($rows | Where-Object Map -EQ 'Contoso accounts').OtherVersions | Should -Be '1.0.0.1'
        ($rows | Where-Object Map -EQ 'Contoso only there').Versions | Should -Be 'missing'
        ($rows | Where-Object Map -EQ 'Contoso vendors').Versions | Should -Be '1.0.0.0, 1.0.0.1'
        $result.CompareWith | Should -Be 'PROD (production)'
    }
}

Describe 'Dual-write field mapping' {
    BeforeAll {
        # Built from parts: the leak check reads a column name followed by this suffix as an email address.
        $script:Bind = '@' + 'odata.bind'
        function New-TestFieldMap {
            param([string]$Company = 'cdm_companies(USMF)', [switch]$Reversed, [switch]$NoPhone, [string]$Group = '3')
            $valueMap = $Reversed ? [ordered]@{ Organization = '2'; Person = '1' } : [ordered]@{ Person = '1'; Organization = '2' }
            $fields = @(
                @{ syncDirection = 3; sourceField = 'CUSTOMERACCOUNT'; destinationField = 'accountnumber'; valueTransforms = @(); isSystemGenerated = $false }
                @{ syncDirection = 1; sourceField = 'PARTYTYPE'; destinationField = 'msdyn_partytype'; valueTransforms = @(@{ transformType = 'ValueMap'; valueMap = $valueMap; createValuesOnDestination = $false }); isSystemGenerated = $false }
                @{ syncDirection = 1; sourceField = 'DataAreaId'; destinationField = "msdyn_company$($script:Bind)"; valueTransforms = @(@{ transformType = 'ValueMap'; valueMap = @{ '10' = $Company }; createValuesOnDestination = $false }); isSystemGenerated = $false }
                @{ syncDirection = [int]$Group; sourceField = 'CUSTOMERGROUPID'; destinationField = 'msdyn_customergroupid.msdyn_groupid'; valueTransforms = @(@{ transformType = 'Default'; defaultValue = 'Contoso secret default' }); isSystemGenerated = $false }
            )
            if (-not $NoPhone) { $fields += @{ syncDirection = 3; sourceField = 'PRIMARYCONTACTPHONE'; destinationField = 'telephone1'; valueTransforms = @(); isSystemGenerated = $false } }
            return ($fields | ConvertTo-Json -Depth 10 -Compress -AsArray)
        }
        function New-TestMapAnswer {
            param([string]$FieldMap, [switch]$TwoMaps, [string]$Broken)
            $rows = @(
                @{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; FieldMap = $(if ($Broken) { $Broken } else { $FieldMap }) }
                @{ ProjectName = 'p1_del'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; FieldMap = '[{"syncDirection":1,"sourceField":"CUSTOMERACCOUNT","destinationField":"accountnumber","valueTransforms":[]}]' }
                @{ ProjectName = 'p2'; InternalEntityName = 'Vendors V2'; ExternalEntityName = 'msdyn_vendors'; FieldMap = '[]' }
            )
            if ($TwoMaps) { $rows += @{ ProjectName = 'p3'; InternalEntityName = 'Customer groups'; ExternalEntityName = 'msdyn_customergroups'; FieldMap = '[]' } }
            return @{ value = $rows }
        }
        $script:ProdMaps = 'contoso.operations.dynamics.com/data/DualWriteProjectConfigurations'
        $script:UatRuntime = 'contoso-uat.crm.dynamics.com/api/data/v9.2/msdyn_dualwriteruntimeconfigs'
        $script:ProdRuntime = 'contoso.crm.dynamics.com/api/data/v9.2/msdyn_dualwriteruntimeconfigs'
        function New-TestRuntimeAnswer {
            # The Dataverse side: source is the Dataverse column, destination the F&O field. Alert emails and the
            # tenant ID are in the same text and must never be shown.
            param([string]$Language = 'en-us', [switch]$Broken, [switch]$Twice, [int]$State = 0)
            $customer = @{
                ProjectId = 'p1'; TenantId = '00000000-0000-0000-0000-000000000091'; SourceEntityName = 'accounts'; DestinationEntityName = 'Customers V3'
                DualWriteAlertSettings = @(@{ emailids = 'admin@contoso.com' }); DiCallbackUri = 'https://contoso-secret.example.com/callback'
                FieldMappings = @(
                    @{ sourceField = 'accountnumber'; destinationField = 'CUSTOMERACCOUNT'; sourceFieldType = 'String'; destinationFieldType = 'String' }
                    @{ sourceField = 'contoso_isconsolidated'; destinationField = 'CONSOLIDATEDINVOICING'; valueTransforms = @(@{ transformType = 'ValueMap'; valueMap = [ordered]@{ 'false' = 'No'; 'true' = 'Yes' } }) }
                    @{ sourceField = ''; destinationField = 'LANGUAGEID'; valueTransforms = @(@{ transformType = 'Default'; defaultValue = $Language }) }
                )
            }
            $workOrder = @{
                ProjectId = 'p9'; SourceEntityName = 'msdyn_workordertypes'; DestinationEntityName = 'Workorder type'
                FieldMappings = @(@{ sourceField = 'msdyn_name'; destinationField = 'NAME' })
            }
            $rows = @(
                @{ msdyn_name = 'DWM-1'; msdyn_internalentityname = 'account'; msdyn_externalentityname = 'Customers V3'; statecode = $State; msdyn_unsecure = $(if ($Broken) { 'not json' } else { $customer | ConvertTo-Json -Depth 10 -Compress }) }
                @{ msdyn_name = 'DWM-9'; msdyn_internalentityname = 'msdyn_workordertype'; msdyn_externalentityname = 'Workorder type'; statecode = 0; msdyn_unsecure = ($workOrder | ConvertTo-Json -Depth 10 -Compress) }
            )
            if ($Twice) { $rows += @{ msdyn_name = 'DWM-1b'; msdyn_internalentityname = 'account'; msdyn_externalentityname = 'Customers V3'; statecode = 0; msdyn_unsecure = ($customer | ConvertTo-Json -Depth 10 -Compress) } }
            return @{ value = $rows }
        }
    }
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'lists the fields with their direction and transform type, without values and connection strings' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'ok'
        $result.Map | Should -Be 'Customers V3 <-> accounts'
        $result.DeleteFields | Should -Be '1 fields'
        $rows = @($result.Rows)
        $rows.Count | Should -Be 5
        ($rows | Where-Object Field -EQ 'CUSTOMERACCOUNT -> accountnumber').Direction | Should -Be 'both ways'
        ($rows | Where-Object Field -EQ 'PARTYTYPE -> msdyn_partytype').Direction | Should -Be 'F&O to Dataverse'
        ($rows | Where-Object Field -EQ 'PARTYTYPE -> msdyn_partytype').Transform | Should -Be 'ValueMap (2 values)'
        @($rows.Values | Where-Object { $_ }).Count | Should -Be 0
        ($result | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*secret*'
        $foUri = @($global:DualWriteTestUris | Where-Object { $_.AbsolutePath -like '*/DualWriteProjectConfigurations' })[-1]
        $query = [uri]::UnescapeDataString($foUri.Query)
        foreach ($secret in 'ServiceBusConnectionString', 'StorageAccountSASConnectionString', 'ExternalLookupUrls', 'PartitionMap') {
            $query | Should -Not -BeLike "*$secret*"
        }
        $query | Should -BeLike '*$select=ProjectName,InternalEntityName,ExternalEntityName,FieldMap*'
    }

    It 'adds the fields from Dataverse to F&O, and never asks for or shows the secret settings' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:UatRuntime = (New-TestRuntimeAnswer) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'ok'
        $result.DataverseSide | Should -Be 'read: 3 fields from Dataverse to F&O'
        $rows = @($result.Rows)
        $rows.Count | Should -Be 7
        ($rows | Where-Object Field -EQ 'CUSTOMERACCOUNT -> accountnumber').Direction | Should -Be 'both ways'
        ($rows | Where-Object Field -EQ 'CONSOLIDATEDINVOICING -> contoso_isconsolidated').Direction | Should -Be 'Dataverse to F&O'
        ($rows | Where-Object Field -EQ 'CONSOLIDATEDINVOICING -> contoso_isconsolidated').Transform | Should -Be 'ValueMap (2 values)'
        ($rows | Where-Object Field -EQ 'LANGUAGEID -> (none)').Transform | Should -Be 'Default'
        $text = $result | ConvertTo-Json -Depth 6
        foreach ($secret in 'admin@', 'secret', '000000000091', 'en-us') { $text | Should -Not -BeLike "*$secret*" }
        $runtimeUri = @($global:DualWriteTestUris | Where-Object { $_.AbsolutePath -like '*/msdyn_dualwriteruntimeconfigs' })[-1]
        [uri]::UnescapeDataString($runtimeUri.Query) | Should -Not -BeLike '*msdyn_secure*'
        [uri]::UnescapeDataString($runtimeUri.Query) | Should -BeLike '*$select=*msdyn_unsecure*'
    }

    It 'still shows the F&O fields when the Dataverse side can''t be read, and says so' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'ok'
        @($result.Rows).Count | Should -Be 5
        $result.DataverseSide | Should -BeLike 'not read: not-found*'
    }

    It 'says when a Dataverse setup can''t be read, instead of "no setup"' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:UatRuntime = (New-TestRuntimeAnswer -Broken) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.Status | Should -Be 'ok'
        $result.DataverseSide | Should -BeLike "*1 Dataverse setups couldn't be read*"
    }

    It 'never chooses between two Dataverse setups of one map, and never merges an inactive one' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:UatRuntime = (New-TestRuntimeAnswer -Twice) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.DataverseSide | Should -BeLike 'not read: Dataverse has several setups*'
        @($result.Rows).Count | Should -Be 5
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:UatRuntime = (New-TestRuntimeAnswer -State 1) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3' }
        $result.DataverseSide | Should -BeLike 'not used: the Dataverse setup of this map is inactive*'
        @($result.Rows).Count | Should -Be 5
    }

    It 'shows a map that only the Dataverse side has, and says that F&O has no row for it' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:UatRuntime = (New-TestRuntimeAnswer) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Workorder type' }
        $result.Status | Should -Be 'ok'
        $result.Map | Should -Be 'Workorder type <-> msdyn_workordertypes'
        $result.DeleteFields | Should -Be 'no F&O row'
        @($result.Rows).Field | Should -Be @('NAME -> msdyn_name')
        $result.Note | Should -BeLike '*F&O has no row for this map*'
    }

    It 'compares the fields from Dataverse to F&O too' {
        Set-TestService @{
            $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:UatRuntime = (New-TestRuntimeAnswer)
            $script:ProdMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)); $script:ProdRuntime = (New-TestRuntimeAnswer -Language 'fr-fr')
        }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'ok'
        @($result.Rows).Field | Should -Be @('LANGUAGEID -> (none)')
        @($result.Rows)[0].Difference | Should -Be 'transform values differ'
        $result.OtherDataverseSide | Should -BeLike 'read:*'
    }

    It 'shows transform values only for the named field' {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap)) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'accounts'; Field = 'msdyn_customergroupid' }
        $rows = @($result.Rows)
        @(($rows | Where-Object Field -Like 'CUSTOMERGROUPID*').Values) | Should -Be @('defaultValue: "Contoso secret default"')
        @(($rows | Where-Object Field -Like 'PARTYTYPE*').Values).Count | Should -Be 0
    }

    It 'ignores the order of value map entries, and lists real differences with the other environment' {
        Set-TestService @{
            $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap))
            $script:ProdMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap -Reversed -Company 'cdm_companies(FRRT)' -NoPhone -Group '1'))
        }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'ok'
        $result.CompareWith | Should -Be 'PROD (production)'
        $rows = @($result.Rows)
        $rows.Field | Should -Be @('CUSTOMERGROUPID -> msdyn_customergroupid.msdyn_groupid', "DataAreaId -> msdyn_company$($script:Bind)", 'PRIMARYCONTACTPHONE -> telephone1')
        ($rows | Where-Object Field -Like 'DataAreaId*').Difference | Should -Be 'transform values differ'
        @(($rows | Where-Object Field -Like 'DataAreaId*').Values).Count | Should -Be 0
        ($rows | Where-Object Field -Like 'CUSTOMERGROUPID*').Difference | Should -Be 'direction: both ways here, F&O to Dataverse there'
        ($rows | Where-Object Field -Like 'PRIMARYCONTACTPHONE*').Difference | Should -Be 'only here'
        $result.Note | Should -BeLike '*order of value map entries is ignored*'
    }

    It 'shows both values of a named field that differs' {
        Set-TestService @{
            $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap))
            $script:ProdMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap -Company 'cdm_companies(FRRT)'))
        }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; CompareWith = 'PROD'; Field = 'DataAreaId' }
        @(@($result.Rows)[0].Values) | Should -Be @(
            'here: createValuesOnDestination: false', 'here: valueMap: 10 = cdm_companies(USMF)'
            'there: createValuesOnDestination: false', 'there: valueMap: 10 = cdm_companies(FRRT)'
        )
    }

    It 'returns <Status> for <Case>' -ForEach @(
        @{ Case = 'a text that matches two maps'; Table = 'Customer'; TwoMaps = $true; Broken = ''; Status = 'several-found' }
        @{ Case = 'a map that does not exist on either side'; Table = 'Projects'; TwoMaps = $false; Broken = ''; Status = 'not-found' }
        @{ Case = 'a field map that is not JSON'; Table = 'Customers V3'; TwoMaps = $false; Broken = 'not json'; Status = 'failed' }
    ) {
        Set-TestService @{ $script:FoMaps = (New-TestMapAnswer -FieldMap (New-TestFieldMap) -TwoMaps:$TwoMaps -Broken $Broken) }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = $Table }
        $result.Status | Should -Be $Status
        @($result.Rows).Count | Should -Be 0
    }

    It 'reads a map by both names when each name alone matches several maps' {
        $fieldMap = '[{"syncDirection":3,"sourceField":"CONTACTPERSONID","destinationField":"msdyn_contactpersonid","valueTransforms":[]}]'
        Set-TestService @{ $script:FoMaps = @{ value = @(
                    @{ ProjectName = 'p1'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'accounts'; FieldMap = '[]' }
                    @{ ProjectName = 'p2'; InternalEntityName = 'Customers V3'; ExternalEntityName = 'contacts'; FieldMap = $fieldMap }
                    @{ ProjectName = 'p3'; InternalEntityName = 'CDS Contacts V2'; ExternalEntityName = 'contacts'; FieldMap = '[]' }
                ) } }
        foreach ($name in 'Customers V3', 'contacts') {
            $several = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = $name }
            $several.Status | Should -Be 'several-found'
            $several.Note | Should -BeLike '*Customers V3 <-> contacts*with both names*'
        }
        $result = Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'customers v3 <-> Contacts' }
        $result.Status | Should -Be 'ok'
        $result.Map | Should -Be 'Customers V3 <-> contacts'
        @($result.Rows).Field | Should -Be @('CONTACTPERSONID -> msdyn_contactpersonid')
        (Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Vendors V2 <-> contacts' }).Status | Should -Be 'not-found'
        (Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = "Customers V3 <-> a' or 1 eq 1" }).Status | Should -Be 'config-error'
    }

    It 'refuses a missing map name or a field with other characters before sending anything' {
        Set-TestService @{}
        (Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{}).Status | Should -Be 'config-error'
        (Get-D365DualWriteField -Config $config -Environment 'UAT' -Query @{ Table = 'Customers V3'; Field = "a' b" }).Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Dual-write errors' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'counts the F&O logs and never says that there were no errors when tracing shows nothing' {
        Set-TestService @{
            'contoso-uat.operations.dynamics.com/data/DualWriteAsyncLogs' = @{ value = @(); '@odata.count' = 0 }
            'contoso-uat.operations.dynamics.com/data/DualWriteAsyncRefErrorLogs' = @{ value = @(); '@odata.count' = 3 }
            'contoso-uat.crm.dynamics.com/api/data/v9.2/plugintracelogs' = @{ value = @(); '@odata.count' = 0 }
        }
        $result = Get-D365DualWriteError -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Logs | Should -Contain 'F&O DualWriteAsyncRefErrorLogs: 3 rows'
        $result.Note | Should -BeLike "*doesn't prove*"
    }

    It 'shows an F&O count as it is: the "or more" limits belong to Dataverse' {
        Set-TestService @{
            'contoso-uat.operations.dynamics.com/data/DualWriteAsyncLogs' = @{ value = @(); '@odata.count' = 5000 }
            'contoso-uat.operations.dynamics.com/data/DualWriteAsyncRefErrorLogs' = @{ value = @(); '@odata.count' = 500 }
            'contoso-uat.crm.dynamics.com/api/data/v9.2/plugintracelogs' = @{ value = @(); '@odata.count' = 5000 }
        }
        $result = Get-D365DualWriteError -Config $config -Environment 'UAT'
        $result.Logs | Should -Contain 'F&O DualWriteAsyncLogs: 5000 rows'
        $result.Logs | Should -Contain 'F&O DualWriteAsyncRefErrorLogs: 500 rows'
        @($result.Logs | Where-Object { $_ -like 'Dataverse*' }) | Should -BeLike '*or more*'
    }

    It 'never shows 0 exceptions when only Dataverse could not be read, and keeps the F&O counts' {
        Set-TestService @{
            'contoso-uat.operations.dynamics.com/data/DualWriteAsyncLogs' = @{ value = @(); '@odata.count' = 0 }
            'contoso-uat.operations.dynamics.com/data/DualWriteAsyncRefErrorLogs' = @{ value = @(); '@odata.count' = 3 }
        }
        $result = Get-D365DualWriteError -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'not-found'
        $result.Logs | Should -Contain 'F&O DualWriteAsyncRefErrorLogs: 3 rows'
        $result.Logs | Should -Contain 'Dataverse plug-in trace log: not read (not-found)'
        $result.Note | Should -BeLike "*Dataverse wasn't read*"
    }

    It 'says that the F&O logs were not read when only F&O could not be read' {
        Set-TestService @{ 'contoso-uat.crm.dynamics.com/api/data/v9.2/plugintracelogs' = @{ value = @(); '@odata.count' = 0 } }
        Mock -ModuleName D365Skills Get-D365AccessToken {
            if ($Resource -like '*operations*') {
                $exception = [System.InvalidOperationException]::new('Sign in first.')
                $exception.Data['D365Status'] = 'sign-in-required'
                throw $exception
            }
            'test-token'
        }
        $result = Get-D365DualWriteError -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'ok'
        $result.Logs | Should -Contain 'F&O logs: not read (sign-in-required)'
        $result.Logs | Should -Contain 'Dataverse plug-in trace log, dual-write rows: 0'
        $result.Note | Should -BeLike "*F&O wasn't read*"
    }

    It 'returns the sign-in status when neither system can be read' {
        Set-TestService @{}
        Mock -ModuleName D365Skills Get-D365AccessToken {
            $exception = [System.InvalidOperationException]::new('Sign in first.')
            $exception.Data['D365Status'] = 'sign-in-required'
            throw $exception
        }
        $result = Get-D365DualWriteError -Config $config -Environment 'UAT'
        $result.Status | Should -Be 'sign-in-required'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Values in a field map' {
    It 'shows a value map entry exactly as it was sent' {
        $fieldMap = '[{"syncDirection":1,"sourceField":"QTYCODE","destinationField":"contoso_qtycode","valueTransforms":[{"transformType":"ValueMap","valueMap":{"A":1.10,"B":"2026-12-03T10:00:00"}}]}]'
        $fields = @(ConvertFrom-DualWriteFieldMap -FieldMap $fieldMap -ShowValuesFor 'QTYCODE')
        $fields.Count | Should -Be 1
        $fields[0].Values | Should -Contain 'valueMap: A = 1.10'
        $fields[0].Values | Should -Contain 'valueMap: B = 2026-12-03T10:00:00'
    }
}
