#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service. Where Microsoft Learn shows an answer
# (choices of a column, a count by group), the fake has that form.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseColumn', 'DataverseTable') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $script:Label = '@' + 'OData.Community.Display.V1.FormattedValue'
    $script:Api = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/'
    $script:AccountId = '00000000-0000-0000-0000-0000000000a1'
    $script:FormId = '00000000-0000-0000-0000-0000000000f1'
    $script:ViewId = '00000000-0000-0000-0000-0000000000b1'
    $script:AppId = '00000000-0000-0000-0000-0000000000c1'

    function Set-TestService {
        param([hashtable]$Answers)
        $global:TableTestUris = [System.Collections.Generic.List[string]]::new()
        $global:TableTestAnswers = $Answers
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $text = [uri]::UnescapeDataString($Uri.AbsoluteUri)
            $global:TableTestUris.Add($text)
            $path = [uri]::UnescapeDataString($Uri.AbsolutePath)
            $json = @{ 'Content-Type' = @('application/json') }
            $ok = { param($Body) [pscustomobject]@{ StatusCode = 200; Headers = $json; Content = ($Body | ConvertTo-Json -Depth 12 -Compress) } }
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match($text, "EntitySetName eq '([^']+)'").Groups[1].Value
                if ($name -eq 'nosuchtable') { return & $ok @{ value = @() } }
                return & $ok @{ value = @(@{ EntitySetName = $name }) }
            }
            foreach ($key in $global:TableTestAnswers.Keys) {
                if ($path.EndsWith($key, [StringComparison]::Ordinal)) {
                    $answer = $global:TableTestAnswers[$key]
                    if ($answer -is [scriptblock]) { $answer = & $answer $text }
                    if ($answer -is [int]) { return [pscustomobject]@{ StatusCode = $answer; Headers = $json; Content = '{"error":{"message":"Contoso says no"}}' } }
                    if ($answer -is [string]) { return [pscustomobject]@{ StatusCode = 400; Headers = $json; Content = (@{ error = @{ message = $answer } } | ConvertTo-Json -Compress) } }
                    return & $ok $answer
                }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = $json; Content = '{"error":{"message":"no"}}' }
        }
    }

    function New-TestOption {
        param([int]$Value, [string]$Text, [int]$State = -1)
        $option = @{ Value = $Value; Label = @{ LocalizedLabels = @(@{ Label = $Text; LanguageCode = 1033 }); UserLocalizedLabel = @{ Label = $Text; LanguageCode = 1033 } } }
        if ($State -ge 0) { $option.State = $State }
        return $option
    }

    function New-TestColumn {
        param([string]$Name, [string]$Type, [string]$Text, [string]$Level = 'None', [string]$Of, [string]$Kind = 'Type', [bool]$Audit = $true)
        return @{
            LogicalName = $Name; SchemaName = $Name; AttributeType = $Type; AttributeTypeName = @{ Value = ($Kind -eq 'Type' ? "${Type}Type" : $Kind) }
            AttributeOf = ($Of ? $Of : $null); RequiredLevel = @{ Value = $Level }; IsAuditEnabled = @{ Value = $Audit }
            IsCustomAttribute = $Name.StartsWith('contoso_'); DisplayName = @{ UserLocalizedLabel = ($Text ? @{ Label = $Text } : $null) }
            MetadataId = '00000000-0000-0000-0000-0000000000d1'
        }
    }

    function Get-TestAnswers {
        $label = $script:Label
        $account = "EntityDefinitions(LogicalName='account')"
        $form = '<form><tabs><tab name="general"><labels><label description="Summary" languagecode="1033" /></labels><columns><column><sections><section name="s1"><labels><label description="Details" languagecode="1033" /></labels><rows><row><cell><control id="accountnumber" datafieldname="accountnumber" /></cell></row></rows></section></sections></column></columns></tab></tabs></form>'
        return @{
            $account = @{
                LogicalName = 'account'; SchemaName = 'Account'; EntitySetName = 'accounts'; PrimaryIdAttribute = 'accountid'; PrimaryNameAttribute = 'name'
                DisplayName = @{ UserLocalizedLabel = @{ Label = 'Account' } }; IsAuditEnabled = @{ Value = $true }; OwnershipType = 'UserOwned'
                IsCustomEntity = $false; IsManaged = $true; MetadataId = $script:AccountId
            }
            "$account/Attributes" = @{ value = @(
                    New-TestColumn -Name 'name' -Type 'String' -Text 'Account Name' -Level 'ApplicationRequired'
                    New-TestColumn -Name 'accountnumber' -Type 'String' -Text 'Account Number'
                    New-TestColumn -Name 'description' -Type 'Memo' -Text 'Description' -Audit $false
                    New-TestColumn -Name 'contoso_tier' -Type 'Picklist' -Text 'Tier'
                    New-TestColumn -Name 'contoso_tags' -Type 'Virtual' -Text 'Tags' -Kind 'MultiSelectPicklistType'
                    New-TestColumn -Name 'statecode' -Type 'State' -Text 'Status' -Level 'SystemRequired'
                    New-TestColumn -Name 'statuscode' -Type 'Status' -Text 'Status Reason'
                    New-TestColumn -Name 'donotphone' -Type 'Boolean' -Text 'Do not allow Phone Calls'
                    New-TestColumn -Name 'primarycontactid' -Type 'Lookup' -Text 'Primary Contact'
                    New-TestColumn -Name 'primarycontactidname' -Type 'String' -Text '' -Of 'primarycontactid'
                    New-TestColumn -Name 'parentaccountid' -Type 'Lookup' -Text 'Parent Account'
                    New-TestColumn -Name 'accountid' -Type 'Uniqueidentifier' -Text 'Account'
                ) }
            "EntityDefinitions(LogicalName='contact')/Attributes" = @{ value = @(
                    New-TestColumn -Name 'fullname' -Type 'String' -Text 'Full Name'
                    New-TestColumn -Name 'emailaddress1' -Type 'String' -Text 'Email'
                    New-TestColumn -Name 'birthdate' -Type 'DateTime' -Text 'Birthday'
                ) }
            "$account/Attributes/Microsoft.Dynamics.CRM.StringAttributeMetadata" = @{ value = @(@{ LogicalName = 'name'; MaxLength = 160 }, @{ LogicalName = 'accountnumber'; MaxLength = 20 }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.MemoAttributeMetadata" = @{ value = @(@{ LogicalName = 'description'; MaxLength = 2000 }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.LookupAttributeMetadata" = @{ value = @(@{ LogicalName = 'primarycontactid'; Targets = @('contact') }, @{ LogicalName = 'parentaccountid'; Targets = @('account') }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.PicklistAttributeMetadata" = @{ value = @(@{
                        LogicalName = 'contoso_tier'
                        OptionSet = @{ Name = 'contoso_tier'; IsGlobal = $true; Options = @((New-TestOption 100000000 'Gold'), (New-TestOption 100000001 'Silver')) }
                        GlobalOptionSet = @{ Name = 'contoso_tier'; Options = @((New-TestOption 100000000 'Gold'), (New-TestOption 100000001 'Silver')) }
                    }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.MultiSelectPicklistAttributeMetadata" = @{ value = @(@{
                        LogicalName = 'contoso_tags'; GlobalOptionSet = $null
                        OptionSet = @{ Name = 'account_contoso_tags'; IsGlobal = $false; Options = @((New-TestOption 1 'Key account'), (New-TestOption 2 'Partner')) }
                    }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.StateAttributeMetadata" = @{ value = @(@{ LogicalName = 'statecode'; OptionSet = @{ Options = @((New-TestOption 0 'Active'), (New-TestOption 1 'Inactive')) } }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.StatusAttributeMetadata" = @{ value = @(@{ LogicalName = 'statuscode'; OptionSet = @{ Options = @((New-TestOption 1 'Active' 0), (New-TestOption 2 'Inactive' 1)) } }) }
            "$account/Attributes/Microsoft.Dynamics.CRM.BooleanAttributeMetadata" = @{ value = @(@{ LogicalName = 'donotphone'; OptionSet = @{ TrueOption = (New-TestOption 1 'Do Not Allow'); FalseOption = (New-TestOption 0 'Allow') } }) }
            "$account/Keys" = @{ value = @(@{ LogicalName = 'contoso_numberkey'; KeyAttributes = @('accountnumber'); EntityKeyIndexStatus = 'Active' }) }
            "$account/ManyToOneRelationships" = @{ value = @(
                    @{ SchemaName = 'account_primary_contact'; ReferencingAttribute = 'primarycontactid'; ReferencedEntity = 'contact'; ReferencingEntity = 'account'; ReferencingEntityNavigationPropertyName = 'primarycontactid'; IsCustomRelationship = $false }
                    @{ SchemaName = 'account_parent_account'; ReferencingAttribute = 'parentaccountid'; ReferencedEntity = 'account'; ReferencingEntity = 'account'; ReferencingEntityNavigationPropertyName = 'parentaccountid'; IsCustomRelationship = $false }
                ) }
            "$account/OneToManyRelationships" = @{ value = @(
                    @{ SchemaName = 'contact_customer_accounts'; ReferencingAttribute = 'parentcustomerid'; ReferencedEntity = 'account'; ReferencingEntity = 'contact'; ReferencedEntityNavigationPropertyName = 'contact_customer_accounts'; IsCustomRelationship = $false }
                ) }
            "$account/ManyToManyRelationships" = @{ value = @(
                    @{ SchemaName = 'contoso_account_product'; Entity1LogicalName = 'account'; Entity2LogicalName = 'product'; IntersectEntityName = 'contoso_account_product'; Entity1NavigationPropertyName = 'contoso_account_product'; Entity2NavigationPropertyName = 'contoso_product_account'; IsCustomRelationship = $true }
                ) }
            '/organizations' = @{ value = @(@{ isauditenabled = $true }) }
            '/systemforms' = @{ value = @(
                    @{ name = 'Contoso Account'; type = 2; "type$label" = 'Main'; formactivationstate = 1; "formactivationstate$label" = 'Active'; isdefault = $true; ismanaged = $false; formid = $script:FormId; publishedon = '2026-01-15T10:00:00Z'; formxml = $form }
                    @{ name = 'Contoso Quick'; type = 7; "type$label" = 'Quick Create'; formactivationstate = 1; "formactivationstate$label" = 'Active'; isdefault = $false; ismanaged = $true; formid = '00000000-0000-0000-0000-0000000000f2'; publishedon = '2026-01-10T10:00:00Z'; formxml = '<form><tabs /></form>' }
                ) }
            '/savedqueries' = @{ value = @(
                    @{ name = 'Active Accounts'; querytype = 0; isdefault = $true; statecode = 0; "statecode$label" = 'Active'; ismanaged = $true; savedqueryid = $script:ViewId
                        layoutxml = '<grid><row><cell name="name" /><cell name="accountnumber" /></row></grid>'
                        fetchxml = '<fetch><entity name="account"><attribute name="name" /><attribute name="accountnumber" /><order attribute="name" /><filter><condition attribute="statecode" operator="eq" value="0" /></filter></entity></fetch>' }
                    @{ name = 'Quick Find Accounts'; querytype = 4; isdefault = $true; statecode = 0; "statecode$label" = 'Active'; ismanaged = $true; savedqueryid = '00000000-0000-0000-0000-0000000000b2'
                        layoutxml = '<grid><row><cell name="fullname" /></row></grid>'; fetchxml = '<fetch><entity name="account"><attribute name="name" /><filter><condition attribute="accountnumber" operator="like" value="{0}" /></filter></entity></fetch>' }
                ) }
            '/Microsoft.Dynamics.CRM.RetrieveUnpublished()' = { param($Text)
                if ($Text -like "*systemforms($($script:FormId))*") { return @{ formxml = '<form><tabs><tab name="new" /></tabs></form>' } }
                if ($Text -like '*systemforms(*') { return @{ formxml = '<form><tabs /></form>' } }
                if ($Text -like "*savedqueries($($script:ViewId))*") { return @{ layoutxml = '<grid><row><cell name="name" /><cell name="accountnumber" /></row></grid>'
                        fetchxml = '<fetch><entity name="account"><attribute name="name" /><attribute name="accountnumber" /><order attribute="name" /><filter><condition attribute="statecode" operator="eq" value="0" /></filter></entity></fetch>' }
                }
                return 403
            }
            '/appmodulecomponents' = @{ value = @(@{ _appmoduleidunique_value = '00000000-0000-0000-0000-0000000000c9' }) }
            '/appmodules' = @{ value = @(
                    @{ name = 'Contoso Sales'; uniquename = 'contoso_sales'; appmoduleid = $script:AppId; appmoduleidunique = '00000000-0000-0000-0000-0000000000c9'; statecode = 0; "statecode$label" = 'Active'; ismanaged = $false }
                    @{ name = 'Other app'; uniquename = 'contoso_other'; appmoduleid = '00000000-0000-0000-0000-0000000000c2'; appmoduleidunique = '00000000-0000-0000-0000-0000000000c8'; statecode = 0; ismanaged = $true }
                ) }
        }
    }
}

AfterAll {
    Remove-Variable -Name TableTestUris, TableTestAnswers, TableTestRules, TableTestFlows -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Design reads from the fixed list' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a read that is not in the list'; Read = 'WhoAmI'; Arguments = @{}; System = 'Dataverse' }
        @{ Case = 'a solution name with a quote'; Read = 'MissingDependencies'; Arguments = @{ Solution = "contoso')/x" }; System = 'Dataverse' }
        @{ Case = 'a solution name with a space'; Read = 'DependenciesForUninstall'; Arguments = @{ Solution = 'Contoso core' }; System = 'Dataverse' }
        @{ Case = 'a table in upper case'; Read = 'Choices'; Arguments = @{ Table = 'Account' }; System = 'Dataverse' }
        @{ Case = 'an ID that is not a GUID'; Read = 'UnpublishedForm'; Arguments = @{ Id = '1)/x' }; System = 'Dataverse' }
        @{ Case = 'a component without its type'; Read = 'DependentComponents'; Arguments = @{ Id = '00000000-0000-0000-0000-0000000000a1' }; System = 'Dataverse' }
        @{ Case = 'an F&O session'; Read = 'Choices'; Arguments = @{ Table = 'account' }; System = 'FinanceOperations' }
    ) {
        Set-TestService @{}
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System $System
        try { { Invoke-D365DesignRead -Session $session -Read $Read @Arguments } | Should -Throw '*Nothing was sent*' }
        finally { Remove-D365DataSession -Session $session }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'sends one GET to the documented address of <Read>' -ForEach @(
        @{ Read = 'MissingDependencies'; Arguments = @{ Solution = 'contoso_core' }; Expected = "RetrieveMissingDependencies(SolutionUniqueName=@p1)?@p1='contoso_core'" }
        @{ Read = 'DependenciesForUninstall'; Arguments = @{ Solution = 'contoso_core' }; Expected = "RetrieveDependenciesForUninstall(SolutionUniqueName=@p1)?@p1='contoso_core'" }
        @{ Read = 'DependentComponents'; Arguments = @{ Id = '00000000-0000-0000-0000-0000000000A1'; ComponentType = 2 }; Expected = 'RetrieveDependentComponents(ObjectId=@p1,ComponentType=@p2)?@p1=00000000-0000-0000-0000-0000000000a1&@p2=2' }
        @{ Read = 'UnpublishedForm'; Arguments = @{ Id = '00000000-0000-0000-0000-0000000000f1' }; Expected = 'systemforms(00000000-0000-0000-0000-0000000000f1)/Microsoft.Dynamics.CRM.RetrieveUnpublished()?$select=formxml' }
        @{ Read = 'Choices'; Arguments = @{ Table = 'account' }; Expected = "EntityDefinitions(LogicalName='account')/Attributes/Microsoft.Dynamics.CRM.PicklistAttributeMetadata?`$select=LogicalName&`$expand=OptionSet(`$select=Name,IsGlobal,Options),GlobalOptionSet(`$select=Name,Options)" }
        @{ Read = 'TextLengths'; Arguments = @{ Table = 'account' }; Expected = "EntityDefinitions(LogicalName='account')/Attributes/Microsoft.Dynamics.CRM.StringAttributeMetadata?`$select=LogicalName,MaxLength" }
    ) {
        Set-TestService @{}
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
        try { { Invoke-D365DesignRead -Session $session -Read $Read @Arguments } | Should -Throw '*HTTP 404*' }
        finally { Remove-D365DataSession -Session $session }
        @($global:TableTestUris) | Should -Be @($script:Api + $Expected)
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' -and -not $Body }
    }

    It 'reads the relationships of a table through the table definition read' {
        Set-TestService (Get-TestAnswers)
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
        try { $answer = Invoke-D365MetadataRead -Session $session -Table 'account' -Part ManyToOneRelationships -Select 'SchemaName', 'ReferencedEntity' }
        finally { Remove-D365DataSession -Session $session }
        @($answer['value']).Count | Should -Be 2
        @($global:TableTestUris) | Should -Be @("$($script:Api)EntityDefinitions(LogicalName='account')/ManyToOneRelationships?`$select=SchemaName,ReferencedEntity")
    }
}

Describe 'Linked reads' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        Set-TestService @{ '/accounts' = @{ value = @() } }
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
    }
    AfterEach { Remove-D365DataSession -Session $session }

    It 'checks that the name is a table, then sends columns, linked columns and "any of" groups in one GET' {
        $null = Invoke-D365LinkedRead -Session $session -Entity accounts -Select 'name', '_primarycontactid_value' -Top 5 -OrderBy 'name desc' -Count `
            -Expand ([ordered]@{ primarycontactid = @('fullname', 'emailaddress1'); parentaccountid = @('name') }) -Where 'statecode eq number:0' `
            -AnyOf @(@('name contains text:pump', 'name contains text:valve'), @('primarycontactid/fullname startswith text:Al'))
        $sent = @($global:TableTestUris)
        $sent.Count | Should -Be 2
        $sent[0] | Should -BeLike "*EntityDefinitions?`$select=EntitySetName&`$filter=EntitySetName eq 'accounts'"
        $sent[1] | Should -Be ($script:Api + 'accounts?$select=name,_primarycontactid_value&$expand=primarycontactid($select=fullname,emailaddress1),parentaccountid($select=name)' +
            "&`$filter=statecode eq 0 and (contains(name,'pump') or contains(name,'valve')) and (startswith(primarycontactid/fullname,'Al'))&`$orderby=name desc&`$count=true")
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter { $Prefer -like 'odata.maxpagesize=6,*FormattedValue*' -and $Method -eq 'GET' }
    }

    It 'writes a day in a linked column as a range on that column' {
        $null = Invoke-D365LinkedRead -Session $session -Entity accounts -Select name -AnyOf @(, @('primarycontactid/birthdate eq date:2026-01-31'))
        $global:TableTestUris[1] | Should -BeLike '*$filter=((primarycontactid/birthdate ge 2026-01-31 and primarycontactid/birthdate lt 2026-02-01))'
    }

    It 'keeps a value with a quote, "or" and a slash inside the text' {
        $null = Invoke-D365LinkedRead -Session $session -Entity accounts -Select name -AnyOf @(, @("primarycontactid/fullname eq text:a' or b/c eq 'd", 'name eq text:x'))
        $global:TableTestUris[1] | Should -BeLike "*`$filter=(primarycontactid/fullname eq 'a'' or b/c eq ''d' or name eq 'x')"
    }

    It 'counts the matching rows for each value of one column' {
        $null = Invoke-D365LinkedRead -Session $session -Entity accounts -CountBy statuscode -Where 'createdon ge date:2026-01-01'
        $global:TableTestUris[1] | Should -Be ($script:Api + 'accounts?$apply=filter(createdon ge 2026-01-01)/groupby((statuscode),aggregate($count as count))')
        $null = Invoke-D365LinkedRead -Session $session -Entity accounts -CountBy statuscode
        $global:TableTestUris[3] | Should -Be ($script:Api + 'accounts?$apply=groupby((statuscode),aggregate($count as count))')
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'no columns'; Arguments = @{ Entity = 'accounts' } }
        @{ Case = 'a linked table without columns'; Arguments = @{ Entity = 'accounts'; Select = 'name'; Expand = @{ primarycontactid = @() } } }
        @{ Case = 'a navigation property with a bracket'; Arguments = @{ Entity = 'accounts'; Select = 'name'; Expand = @{ 'primarycontactid($expand=x)' = @('fullname') } } }
        @{ Case = 'a linked column with an option'; Arguments = @{ Entity = 'accounts'; Select = 'name'; Expand = @{ primarycontactid = @('fullname;$top=1') } } }
        @{ Case = 'a column with a comma'; Arguments = @{ Entity = 'accounts'; Select = 'name,x&$top=1' } }
        @{ Case = 'six linked tables'; Arguments = @{ Entity = 'accounts'; Select = 'name'; Expand = @{ a = 'x'; b = 'x'; c = 'x'; d = 'x'; e = 'x'; f = 'x' } } }
        @{ Case = 'a condition that is not valid'; Arguments = @{ Entity = 'accounts'; Select = 'name'; AnyOf = @(, @("name eq 'x' or 1 eq 1")) } }
        @{ Case = 'a linked condition two levels deep'; Arguments = @{ Entity = 'accounts'; Select = 'name'; AnyOf = @(, @('primarycontactid/createdby/fullname eq text:x')) } }
        @{ Case = 'an empty group'; Arguments = @{ Entity = 'accounts'; Select = 'name'; AnyOf = @(, @()) } }
        @{ Case = 'conditions that are not in groups'; Arguments = @{ Entity = 'accounts'; Select = 'name'; AnyOf = @('name eq text:a', 'name eq text:b') } }
        @{ Case = 'a group of 26 conditions'; Arguments = @{ Entity = 'accounts'; Select = 'name'; AnyOf = @(, @(1..26 | ForEach-Object { "name eq text:a$_" })) } }
        @{ Case = 'a count by group with columns'; Arguments = @{ Entity = 'accounts'; Select = 'name'; CountBy = 'statuscode' } }
        @{ Case = 'a count by a linked column'; Arguments = @{ Entity = 'accounts'; CountBy = 'primarycontactid/fullname' } }
        @{ Case = 'a sort order with a function'; Arguments = @{ Entity = 'accounts'; Select = 'name'; OrderBy = 'name desc,WhoAmI()' } }
    ) {
        { Invoke-D365LinkedRead -Session $session @Arguments } | Should -Throw '*Nothing was sent*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'stops when the name is not a table, so that no function is called' {
        { Invoke-D365LinkedRead -Session $session -Entity nosuchtable -Select name } | Should -Throw "*isn't a Dataverse table name*"
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
    }

    It 'works only in Dataverse' {
        $other = New-D365DataSession -Config $config -Environment 'UAT' -System FinanceOperations
        try { { Invoke-D365LinkedRead -Session $other -Entity CustomersV3 -Select CustomerAccount } | Should -Throw '*only in Dataverse*Nothing was sent*' }
        finally { Remove-D365DataSession -Session $other }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Describe a table' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'shows the table, and its columns with label, type, length, required level, audit and lookup targets' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Columns', 'Keys') }
        $result.Status | Should -Be 'ok'
        $result.Table.EntitySetName, $result.Table.PrimaryName, $result.Table.Audit, $result.Table.Label | Should -Be @('accounts', 'name', 'on', 'Account')
        $result.AuditEnvironment | Should -Be 'on'
        $columns = @($result.Columns)
        # Columns that only hold the name of a lookup are left out.
        $columns.Column | Should -Be @('accountid', 'accountnumber', 'contoso_tags', 'contoso_tier', 'description', 'donotphone', 'name', 'parentaccountid', 'primarycontactid', 'statecode', 'statuscode')
        $name = $columns | Where-Object Column -EQ 'name'
        $name.Label, $name.Type, $name.MaxLength, $name.Required, $name.Audit | Should -Be @('Account Name', 'String', '160', 'ApplicationRequired', 'on')
        ($columns | Where-Object Column -EQ 'description').MaxLength, ($columns | Where-Object Column -EQ 'description').Audit | Should -Be @('2000', 'off')
        ($columns | Where-Object Column -EQ 'contoso_tags').Type | Should -Be 'MultiSelectPicklist'
        ($columns | Where-Object Column -EQ 'primarycontactid').Targets | Should -Be 'contact'
        ($columns | Where-Object Column -EQ 'primarycontactid').ReadAs | Should -Be '_primarycontactid_value'
        @($result.Keys) | Should -Be @('contoso_numberkey: accountnumber (Active)')
        $result.Choices, $result.Forms, $result.Apps | Should -Be @('not asked', 'not asked', 'not asked')
        @($global:TableTestUris | Where-Object { $_ -like '*systemforms*' -or $_ -like '*PicklistAttributeMetadata*' }).Count | Should -Be 0
    }

    It 'shows every choice value with its label, also for status, status reason, yes/no and several choices' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Choices') }
        $result.Status | Should -Be 'ok'
        $choices = @($result.Choices)
        $choices.Column | Should -Be @('contoso_tags', 'contoso_tier', 'donotphone', 'statecode', 'statuscode')
        ($choices | Where-Object Column -EQ 'contoso_tier').Values | Should -Be '100000000 = Gold; 100000001 = Silver'
        ($choices | Where-Object Column -EQ 'contoso_tier').Global | Should -Be 'yes: contoso_tier'
        ($choices | Where-Object Column -EQ 'contoso_tags').Kind, ($choices | Where-Object Column -EQ 'contoso_tags').Global | Should -Be @('Choices (several values)', 'no')
        ($choices | Where-Object Column -EQ 'statuscode').Values | Should -Be '1 = Active (status 0); 2 = Inactive (status 1)'
        ($choices | Where-Object Column -EQ 'donotphone').Values | Should -Be 'false = Allow; true = Do Not Allow'
    }

    It 'reads only the kinds of choices that the chosen column has, and says "not read" for a kind that fails' {
        $answers = Get-TestAnswers
        $answers["EntityDefinitions(LogicalName='account')/Attributes/Microsoft.Dynamics.CRM.StatusAttributeMetadata"] = 403
        Set-TestService $answers
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'statuscode'; Show = @('Columns', 'Choices') }
        @($result.Columns).Column | Should -Be @('statuscode')
        $choices = @($result.Choices)
        $choices.Count | Should -Be 1
        $choices[0].Values | Should -BeLike 'not read: *'
        @($global:TableTestUris | Where-Object { $_ -like '*AttributeMetadata?*' }).Count | Should -Be 1
    }

    It 'lists lookups, child tables and many-to-many relationships with the navigation property of each' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Relationships') }
        $rows = @($result.Relationships)
        $rows.Count | Should -Be 4
        $lookup = $rows | Where-Object Name -EQ 'account_primary_contact'
        $lookup.Kind, $lookup.Column, $lookup.OtherTable, $lookup.NavigationProperty | Should -Be @('Lookup (many-to-one)', 'primarycontactid', 'contact', 'primarycontactid')
        ($rows | Where-Object Name -EQ 'contact_customer_accounts').Kind | Should -Be 'Child rows (one-to-many)'
        ($rows | Where-Object Name -EQ 'contoso_account_product').OtherTable, ($rows | Where-Object Name -EQ 'contoso_account_product').NavigationProperty | Should -Be @('product', 'contoso_account_product')
    }

    It 'shows forms, views and apps with links, and which forms have changes that are not published' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Forms', 'Views', 'Apps') }
        $result.Status | Should -Be 'ok'
        $apps = @($result.Apps)
        $apps.App | Should -Be @('Contoso Sales')
        $apps[0].Link | Should -Be "https://contoso-uat.crm.dynamics.com/main.aspx?appid=$($script:AppId)"
        $forms = @($result.Forms)
        $forms.Form | Should -Be @('Contoso Account', 'Contoso Quick')
        $forms[0].Type, $forms[0].State, $forms[0].Default, $forms[0].Unpublished | Should -Be @('Main', 'Active', 'yes', 'yes: the saved form differs from the published one')
        $forms[1].Unpublished | Should -Be 'no'
        $forms[0].Link | Should -Be "https://contoso-uat.crm.dynamics.com/main.aspx?appid=$($script:AppId)&pagetype=entityrecord&etn=account&extraqs=formid%3D$($script:FormId)"
        $views = @($result.Views)
        $views.View | Should -Be @('Active Accounts', 'Quick Find Accounts')
        $views[0].Kind, $views[0].Unpublished | Should -Be @('Public view', 'no')
        $views[1].Kind | Should -Be 'Quick find'
        $views[1].Unpublished | Should -BeLike 'not checked: *'
        $views[0].Link | Should -Be "https://contoso-uat.crm.dynamics.com/main.aspx?appid=$($script:AppId)&pagetype=entitylist&etn=account&viewid=$($script:ViewId)&viewtype=1039"
        $result.Note | Should -BeLike '*published version*'
        # Definitions are compared inside the module and never returned.
        ($result | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*<form*'
    }

    It 'says "not read" for one part that fails, and keeps the other parts' {
        $answers = Get-TestAnswers
        $answers['/savedqueries'] = 403
        $answers['/systemforms'] = @{ value = @() }
        Set-TestService $answers
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Forms', 'Views', 'Apps') }
        $result.Status | Should -Be 'incomplete'
        $result.Views | Should -BeLike 'not read: *403*'
        # A table without forms gives an empty list, which is not the same as "not read".
        $null -eq $result.Forms | Should -BeFalse
        @($result.Forms).Count | Should -Be 0
        @($result.Apps).Count | Should -Be 1
    }

    It 'checks only the first forms for unpublished changes, and says so for the others' {
        $answers = Get-TestAnswers
        $label = $script:Label
        $answers['/systemforms'] = @{ value = @(1..22 | ForEach-Object {
                    @{ name = "Contoso form $('{0:d2}' -f $_)"; type = 2; "type$label" = 'Main'; formactivationstate = 1; isdefault = $false; ismanaged = $false
                        formid = "00000000-0000-0000-0000-0000000001$('{0:d2}' -f $_)"; formxml = '<form><tabs /></form>' }
                }) }
        Set-TestService $answers
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Forms') }
        @($result.Forms | Where-Object Unpublished -EQ 'no').Count | Should -Be 20
        @($result.Forms | Where-Object Unpublished -Like 'not checked: only the first 20*').Count | Should -Be 2
    }

    It 'fails when the columns come back in another form, and shows no columns' {
        $answers = Get-TestAnswers
        $answers["EntityDefinitions(LogicalName='account')/Attributes"] = @{ items = @() }
        Set-TestService $answers
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Columns') }
        $result.Status | Should -Be 'failed'
        $result.Note | Should -BeLike '*unexpected form*'
        $result.Columns | Should -Be 'not read'
    }

    It 'returns <Status> for <Case>' -ForEach @(
        @{ Case = 'a table that the account can not see'; Status = 'not-found'; Change = { param($a) $a.Remove("EntityDefinitions(LogicalName='account')") } }
        @{ Case = 'a refused read of the table'; Status = 'access-denied'; Change = { param($a) $a["EntityDefinitions(LogicalName='account')"] = 403 } }
        @{ Case = 'a sign-in that is not accepted'; Status = 'sign-in-required'; Change = { param($a) $a["EntityDefinitions(LogicalName='account')"] = 401 } }
        @{ Case = 'a service that stays busy'; Status = 'failed'; Change = { param($a) $a["EntityDefinitions(LogicalName='account')"] = 429 } }
    ) {
        $answers = Get-TestAnswers
        & $Change $answers
        Set-TestService $answers
        $result = Get-D365TableDesign -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Show = @('Columns') }
        $result.Status | Should -Be $Status
        $result.Columns | Should -Be 'not read'
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a display name'; Query = @{ Table = 'Account Name' } }
        @{ Case = 'a part that does not exist'; Query = @{ Table = 'account'; Show = @('Rows') } }
        @{ Case = 'a column with a quote'; Query = @{ Table = 'account'; Column = "name'" } }
    ) {
        Set-TestService @{}
        (Get-D365TableDesign -Config $config -Environment 'UAT' -Query $Query).Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Where a column is used' {
    BeforeAll {
        function Get-TestUsageAnswers {
            $answers = Get-TestAnswers
            $label = $script:Label
            $rule = '<Activity xmlns="http://schemas.microsoft.com/netfx/2009/xaml/activities" xmlns:mcwc="clr-namespace:Microsoft.Crm.Workflow.ClientActivities;assembly=Microsoft.Crm.Workflow" xmlns:mxswa="clr-namespace:Microsoft.Xrm.Sdk.Workflow.Activities;assembly=Microsoft.Xrm.Sdk.Workflow">' +
            '<mxswa:GetEntityProperty Attribute="{0}" EntityName="account" /><mcwc:SetFieldRequiredLevel ControlId="{1}" EntityName="account" RequiredLevel="Required" /></Activity>'
            $flow = { param($Table, $Columns, $Step)
                @{ properties = @{ definition = @{
                            triggers = @{ When_changed = @{ type = 'OpenApiConnectionWebhook'; inputs = @{ host = @{ apiId = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps'; operationId = 'SubscribeWebhookTrigger' }
                                        parameters = @{ 'subscriptionRequest/entityname' = $Table; 'subscriptionRequest/message' = 3; 'subscriptionRequest/filteringattributes' = $Columns } } } }
                            actions = @{ Update_row = @{ type = 'OpenApiConnection'; inputs = @{ host = @{ apiId = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps'; operationId = 'UpdateRecord' }
                                        parameters = @{ entityName = 'accounts'; 'item/description' = $Step } } } }
                        } } } | ConvertTo-Json -Depth 12 -Compress
            }
            # The mock does not keep the variables of this function, so the two answers are built here.
            $global:TableTestRules = @{ value = @(
                    @{ name = 'Contoso number rule'; processtriggerscope = 2; xaml = ($rule -f 'accountnumber', 'name') }
                    @{ name = 'Contoso other rule'; processtriggerscope = 1; xaml = ($rule -f 'name', 'telephone1') }
                    @{ name = 'Contoso broken rule'; processtriggerscope = 1; xaml = '<not xml' }
                ) }
            $global:TableTestFlows = @{ value = @(
                        @{ name = 'Contoso number changed'; workflowid = '00000000-0000-0000-0000-0000000000e1'; statecode = 1; "statecode$label" = 'Activated'; clientdata = (& $flow 'account' 'accountnumber,name' 'x') }
                        @{ name = 'Contoso copies the number'; workflowid = '00000000-0000-0000-0000-0000000000e2'; statecode = 0; "statecode$label" = 'Draft'; clientdata = (& $flow 'account' 'name' "@{triggerOutputs()?['body/accountnumber']} Contoso-secret") }
                        @{ name = 'Contoso contact flow'; workflowid = '00000000-0000-0000-0000-0000000000e3'; statecode = 1; clientdata = ((& $flow 'contact' 'accountnumber' 'x') -replace '"accounts"', '"contacts"') }
                        @{ name = 'Contoso name flow'; workflowid = '00000000-0000-0000-0000-0000000000e4'; statecode = 1; clientdata = (& $flow 'account' 'name' 'x') }
                        @{ name = 'Contoso packed flow'; workflowid = '00000000-0000-0000-0000-0000000000e5'; statecode = 1; clientdataiscompressed = $true; clientdata = 'H4sI' }
                    ) }
            $answers['/workflows'] = { param($Text) if ($Text -like '*category eq 2*') { $global:TableTestRules } else { $global:TableTestFlows } }
            $answers['/sdkmessages'] = @{ value = @(@{ sdkmessageid = '00000000-0000-0000-0000-000000000062' }) }
            $answers['/sdkmessagefilters'] = @{ value = @(@{ sdkmessagefilterid = '00000000-0000-0000-0000-000000000072' }) }
            $answers['/sdkmessageprocessingsteps'] = @{ value = @(
                    @{ name = 'Contoso.Plugins.NumberCheck'; filteringattributes = 'accountnumber,name'; "stage$label" = 'Pre-validation' }
                    @{ name = 'Contoso.Plugins.PhoneSync'; filteringattributes = 'telephone1' }
                    @{ name = 'Contoso.Plugins.Everything'; filteringattributes = $null }
                ) }
            $answers['/solutioncomponents'] = @{ value = @(@{ _solutionid_value = '00000000-0000-0000-0000-000000000091' }, @{ _solutionid_value = '00000000-0000-0000-0000-000000000092' }) }
            $answers['/solutions'] = @{ value = @(
                    @{ solutionid = '00000000-0000-0000-0000-000000000091'; uniquename = 'contoso_core'; friendlyname = 'Contoso Core'; ismanaged = $true; version = '1.2.0.0' }
                    @{ solutionid = '00000000-0000-0000-0000-000000000092'; uniquename = 'Active'; friendlyname = 'Active Solution'; ismanaged = $false; version = '1.0' }
                    @{ solutionid = '00000000-0000-0000-0000-000000000093'; uniquename = 'contoso_other'; friendlyname = 'Other'; ismanaged = $true; version = '1.0' }
                ) }
            $answers['/RetrieveDependentComponents(ObjectId=@p1,ComponentType=@p2)'] = @{ value = @(
                    @{ dependentcomponenttype = 60; "dependentcomponenttype$label" = 'System Form'; dependentcomponentobjectid = $script:FormId; requiredcomponenttype = 2; requiredcomponentobjectid = '00000000-0000-0000-0000-0000000000d1' }
                    @{ dependentcomponenttype = 26; "dependentcomponenttype$label" = 'Saved Query'; dependentcomponentobjectid = $script:ViewId; requiredcomponenttype = 2; requiredcomponentobjectid = '00000000-0000-0000-0000-0000000000d1' }
                    @{ dependentcomponenttype = 26; "dependentcomponenttype$label" = 'Saved Query'; dependentcomponentobjectid = '00000000-0000-0000-0000-0000000000b2'; requiredcomponenttype = 2; requiredcomponentobjectid = '00000000-0000-0000-0000-0000000000d1' }
                ) }
            return $answers
        }
    }
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'lists the forms, views, rules, flows, plug-in steps and solutions that use the column' {
        Set-TestService (Get-TestUsageAnswers)
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'ok' -Because "$($result.Note) $($result.Forms) $($result.Views) $($result.BusinessRules) $($result.Flows) $($result.PluginSteps) $($result.Solutions) $($result.Dependencies)"
        $result.Label | Should -Be 'Account Number'
        $forms = @($result.Forms)
        $forms.Form | Should -Be @('Contoso Account')
        $forms[0].Where | Should -Be 'Summary > Details'
        $views = @($result.Views)
        $views.View | Should -Be @('Active Accounts', 'Quick Find Accounts')
        $views[0].Use, $views[1].Use | Should -Be @('column', 'filter')
        $rules = @($result.BusinessRules)
        $rules.Rule | Should -Be @('Contoso number rule', 'Contoso broken rule')
        $rules[0].Use, $rules[1].Use | Should -Be @('condition', 'definition not readable')
        $flows = @($result.Flows)
        $flows.Flow | Should -Be @('Contoso number changed', 'Contoso copies the number', 'Contoso packed flow')
        $flows[0].Use | Should -Be 'starts when the column changes'
        $flows[1].Use, $flows[1].State | Should -Be @('names the column in a step or an expression', 'Draft')
        $flows[2].Use | Should -BeLike 'not read: *compressed*'
        $steps = @($result.PluginSteps)
        $steps.Step | Should -Be @('Contoso.Plugins.NumberCheck', 'Contoso.Plugins.Everything')
        $steps[0].Use, $steps[1].Use | Should -Be @('runs when the column changes', 'runs on every update of the table')
        @($result.Solutions) | Should -Be @('Contoso Core (contoso_core, managed, 1.2.0.0)', 'Active Solution (Active, unmanaged, 1.0)')
        $result.Dependencies | Should -Be 'Saved Query: 2; System Form: 1'
        @($result.NotChecked) -join ' ' | Should -BeLike '*web resources*'
        ($result | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*secret*'
        @($global:TableTestUris) -join ' ' | Should -BeLike "*RetrieveDependentComponents(ObjectId=@p1,ComponentType=@p2)?@p1=00000000-0000-0000-0000-0000000000d1&@p2=2*"
    }

    It 'keeps the type of the environment apart from the type of the column' {
        Set-TestService (Get-TestUsageAnswers)
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Type | Should -Be 'non-production'
        $result.ColumnType | Should -Be 'String'
    }

    It 'shows a plug-in step without a name with its ID' {
        $answers = Get-TestUsageAnswers
        $answers['/sdkmessageprocessingsteps'] = @{ value = @(@{ name = $null; sdkmessageprocessingstepid = '00000000-0000-0000-0000-000000000082'; filteringattributes = $null }) }
        Set-TestService $answers
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        @($result.PluginSteps)[0].Step | Should -Be '(no name) 00000000-0000-0000-0000-000000000082'
    }

    It 'says that forms, views and rules are missing when a list is cut, and reads solutions by their ID' {
        $answers = Get-TestUsageAnswers
        $next = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/x?$skiptoken=1'
        foreach ($key in '/systemforms', '/savedqueries') { $answers[$key]['@odata.nextLink'] = $next }
        $global:TableTestRules['@odata.nextLink'] = $next
        $global:TableTestSolutions = $answers['/solutions']
        $answers['/solutions'] = { param($Text) $Text -like '*solutionid eq *' ? $global:TableTestSolutions : @{ value = @() } }
        Set-TestService $answers
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        Remove-Variable -Name TableTestSolutions -Scope Global
        $result.Status | Should -Be 'incomplete'
        $result.Note | Should -BeLike '*forms after the first 100*views after the first 200*business rules after the first 200*'
        @($result.Solutions)[0] | Should -BeLike 'Contoso Core*'
    }

    It 'does not take a column for another one whose name contains it' {
        Set-TestService (Get-TestUsageAnswers)
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'name' }
        # The quick find view shows fullname, not name, in its layout: it uses name only in the query.
        (@($result.Views) | Where-Object View -EQ 'Quick Find Accounts').Use | Should -Be 'query column'
        (@($result.Views) | Where-Object View -EQ 'Active Accounts').Use | Should -Be 'column, sort'
        @($result.Forms).Count | Should -Be 0
    }

    It 'says "not read" for the parts that fail, and "incomplete" for the whole answer' {
        $answers = Get-TestUsageAnswers
        $answers['/workflows'] = 403
        $answers['/RetrieveDependentComponents(ObjectId=@p1,ComponentType=@p2)'] = @{ rows = @() }
        Set-TestService $answers
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'incomplete'
        $result.BusinessRules | Should -BeLike 'not read: *'
        $result.Flows | Should -BeLike 'not read: *'
        $result.Dependencies | Should -BeLike 'not read: *unexpected form*'
        @($result.Forms).Count | Should -Be 1
    }

    It 'returns not-found for a column that the table does not have, and names similar columns' {
        Set-TestService (Get-TestUsageAnswers)
        $result = Get-D365ColumnUsage -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'number' }
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*accountnumber*'
        $result.Forms | Should -Be 'not read'
    }
}

Describe 'Rows with linked tables and "any of" groups' {
    BeforeEach {
        $config = Get-D365ProjectConfig -Path $templatePath
        $answers = Get-TestAnswers
        $label = $script:Label
        $answers['/accounts'] = { param($Text)
            if ($Text -like '*$apply=*') {
                # The form that Microsoft Learn shows for a count by group.
                return @{ value = @(@{ "statuscode$label" = 'Active'; statuscode = 1; "count$label" = '8'; count = 8 }, @{ "statuscode$label" = 'Inactive'; statuscode = 2; "count$label" = '1'; count = 1 }) }
            }
            return @{ value = @(
                    @{ '@odata.etag' = 'W/"1"'; name = 'Contoso Pumps'; accountid = '00000000-0000-0000-0000-000000000011'; statuscode = 1; "statuscode$label" = 'Active'; revenue = 12345678901234567.10
                        primarycontactid = @{ '@odata.etag' = 'W/"2"'; fullname = 'Alex Contoso'; contactid = '00000000-0000-0000-0000-000000000021' } }
                    @{ name = 'Fabrikam Valves'; accountid = '00000000-0000-0000-0000-000000000012'; statuscode = 2; "statuscode$label" = 'Inactive'; revenue = $null; primarycontactid = $null }
                    @{ name = 'Contoso Third'; accountid = '00000000-0000-0000-0000-000000000013'; statuscode = 1; revenue = 1; primarycontactid = $null }
                ) }
        }
        Set-TestService $answers
    }

    It 'reads rows with the columns of a linked table, with labels, and says that there are more' {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{
            Table = 'account'; Select = @('name', 'statuscode'); Expand = [ordered]@{ primarycontactid = @('fullname') }; Top = 2
            AnyOf = @(, @('name contains text:pump', 'name contains text:valve'))
        }
        $result.Status | Should -Be 'ok'
        $result.EntitySet | Should -Be 'accounts'
        $result.HasMore | Should -BeTrue
        @($result.Rows).Count | Should -Be 2
        $first = $result.Rows[0] | ConvertFrom-Json -AsHashtable
        $first['name'], $first['statuscode'], $first['statuscode@label'], $first['primarycontactid.fullname'] | Should -Be @('Contoso Pumps', 1, 'Active', 'Alex Contoso')
        $first.Keys | Should -Not -Contain '@odata.etag'
        $first.Keys | Should -Not -Contain 'primarycontactid'
        ($result.Rows[1] | ConvertFrom-Json -AsHashtable)['primarycontactid'] | Should -BeNullOrEmpty
        $result.Rows[1] | Should -BeLike '*"primarycontactid":null*'
        @($global:TableTestUris | Where-Object { $_ -like '*/accounts?*' })[0] | Should -BeLike "*`$expand=primarycontactid(`$select=fullname)&`$filter=(contains(name,'pump') or contains(name,'valve'))"
    }

    It 'names similar columns for a column that the table does not have, and reads no rows' {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name', 'number') }
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike "*no column 'number'*accountnumber*"
        @($global:TableTestUris | Where-Object { $_ -like '*/accounts*' }).Count | Should -Be 0
    }

    It 'explains how to read a lookup when its logical name is used as a column' {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name', 'primarycontactid') }
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike '*primarycontactid is a lookup*_primarycontactid_value*-Expand*primarycontactid*'
    }

    It 'lists the navigation properties for one that the table does not have' {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name'); Expand = [ordered]@{ PrimaryContactId = @('fullname') } }
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike "*no lookup with the navigation property 'PrimaryContactId'*primarycontactid (to contact)*parentaccountid (to account)*"
        @($global:TableTestUris | Where-Object { $_ -like '*/accounts*' }).Count | Should -Be 0
    }

    It 'checks the columns of the linked table too, in -Expand and in a condition' {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name'); Expand = [ordered]@{ primarycontactid = @('fullname', 'email') } }
        $result.Status | Should -Be 'config-error'
        $result.Note | Should -BeLike "*contact has no column 'email'*emailaddress1*"
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name'); AnyOf = @(, @('primarycontactid/name eq text:x')) }
        $result.Note | Should -BeLike "*contact has no column 'name'*fullname*"
    }

    It 'counts rows by the values of one column, with the label of each value' {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; CountBy = 'statuscode'; Where = @('createdon ge date:2026-01-01') }
        $result.Status | Should -Be 'config-error'   # createdon is not in the fake table
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; CountBy = 'statuscode'; Where = @('name startswith text:C') }
        $result.Status | Should -Be 'ok'
        $groups = @($result.Groups)
        $groups.Value | Should -Be @('1', '2')
        $groups.Label | Should -Be @('Active', 'Inactive')
        @($groups | ForEach-Object Count) | Should -Be @(8, 1)
        $result.Total | Should -Be '9'
    }

    It 'says that groups are missing when the service sends only a part of a count' {
        $answers = Get-TestAnswers
        $label = $script:Label
        $answers['/accounts'] = @{ value = @(@{ "statuscode$label" = 'Active'; statuscode = 1; count = 8 }); '@odata.nextLink' = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/accounts?$skiptoken=2' }
        Set-TestService $answers
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; CountBy = 'statuscode' }
        $result.Status | Should -Be 'incomplete'
        $result.Total | Should -Be '8 or more'
        $result.HasMore | Should -BeTrue
    }

    It 'refuses <Case> before anything is sent' -ForEach @(
        @{ Case = 'no columns and no count'; Query = @{ Table = 'account' } }
        @{ Case = 'conditions that are not in groups'; Query = @{ Table = 'account'; Select = @('name'); AnyOf = @('name eq text:a', 'name eq text:b') } }
        @{ Case = 'more than 50 rows'; Query = @{ Table = 'account'; Select = @('name'); Top = 51 } }
    ) {
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query $Query
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'shows the limit of the service for a count as a failed read, never as no rows' {
        $answers = Get-TestAnswers
        $answers['/accounts'] = 'AggregateQueryRecordLimit exceeded. Cannot perform this operation.'
        Set-TestService $answers
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; CountBy = 'statuscode' }
        $result.Status | Should -Be 'failed'
        $result.Note | Should -BeLike '*AggregateQueryRecordLimit*50,000*'
        $result.Groups | Should -Be 'not read'
    }

    It 'returns <Status> when the rows <Case>' -ForEach @(
        @{ Case = 'are refused'; Status = 'access-denied'; Answer = 403 }
        @{ Case = 'come back in another form'; Status = 'failed'; Answer = @{ rows = @() } }
    ) {
        $answers = Get-TestAnswers
        $answers['/accounts'] = $Answer
        Set-TestService $answers
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name') }
        $result.Status | Should -Be $Status
        $result.Rows | Should -Be 'not read'
    }

    It 'returns 0 rows with status ok for an empty answer' {
        $answers = Get-TestAnswers
        $answers['/accounts'] = @{ value = @() }
        Set-TestService $answers
        $result = Get-D365LinkedRow -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Select = @('name') }
        $result.Status | Should -Be 'ok'
        @($result.Rows).Count | Should -Be 0
        $result.HasMore | Should -BeFalse
    }
}

Describe 'The table scripts in a new process' {
    It '<Script> shows status <Expected> and ends without an error for <Case>' -ForEach @(
        @{ Script = 'Get-D365Table.ps1'; Case = 'a display name'; Expected = 'config-error'; Arguments = @('-Environment', 'UAT', '-Table', 'Account Name', '-Show', 'Columns,Forms') }
        @{ Script = 'Get-D365Table.ps1'; Case = 'the use of a column with a display name'; Expected = 'config-error'; Arguments = @('-Environment', 'UAT', '-Table', 'account', '-Column', 'Account Number', '-Usage') }
        @{ Script = 'Get-D365LinkedData.ps1'; Case = 'a table in upper case'; Expected = 'config-error'; Arguments = @('-Environment', 'UAT', '-Table', 'Account', '-Select', 'name,accountnumber', '-Expand', 'primarycontactid:fullname', '-AnyOf', 'name eq text:a | name eq text:b') }
        @{ Script = 'Get-D365LinkedData.ps1'; Case = 'a count of a table in upper case'; Expected = 'config-error'; Arguments = @('-Environment', 'UAT', '-Table', 'Account', '-CountBy', 'statuscode') }
    ) {
        $env:NO_COLOR = '1'
        $output = (& pwsh -NoProfile -NonInteractive -File (Join-Path $scriptsFolder $Script) -ProjectFolder $templatePath @Arguments 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0 -Because $output
        $output | Should -Match "Status\s*:\s*$Expected"
        $output | Should -Match 'Project\s*:\s*Contoso'
    }

    It 'stops before anything is sent when -Expand has another form' {
        $env:NO_COLOR = '1'
        $output = (& pwsh -NoProfile -NonInteractive -File (Join-Path $scriptsFolder 'Get-D365LinkedData.ps1') -ProjectFolder $templatePath -Environment UAT -Table account -Select name -Expand 'primarycontactid' 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 1
        # The error view breaks a long message into lines.
        ($output -replace '[\s|]+', ' ') | Should -Match 'Nothing was sent'
    }
}
