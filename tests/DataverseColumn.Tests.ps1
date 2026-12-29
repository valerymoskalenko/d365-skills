#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'DataRead', 'DataverseFlow', 'DataverseColumn') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $script:Label = '@' + 'OData.Community.Display.V1.FormattedValue'

    function New-TestRule {
        param([string]$Column = 'accountnumber', [string]$Level = 'Required', [string]$Condition = 'customertypecode')
        return @"
<Activity xmlns="http://schemas.microsoft.com/netfx/2009/xaml/activities" xmlns:mcwc="clr-namespace:Microsoft.Crm.Workflow.ClientActivities;assembly=Microsoft.Crm.Workflow" xmlns:mxswa="clr-namespace:Microsoft.Xrm.Sdk.Workflow.Activities;assembly=Microsoft.Xrm.Sdk.Workflow">
  <mxswa:GetEntityProperty Attribute="$Condition" Entity="[InputEntities(&quot;primaryEntity&quot;)]" EntityName="account" Value="[x]" />
  <mcwc:SetFieldRequiredLevel ControlId="$Column" ControlType="standard" DisplayName="SetFieldRequiredLevelStep1: Contoso secret text" Entity="[x]" EntityName="account" RequiredLevel="$Level" />
  <mcwc:SetFieldRequiredLevel ControlId="fullname" ControlType="standard" DisplayName="x" Entity="[x]" EntityName="contact" RequiredLevel="Required" />
  <mcwc:SetMessage ControlId="name" Entity="[x]" EntityName="account" Level="1" />
</Activity>
"@
    }

    function Set-TestService {
        param([hashtable]$Answers)
        $global:ColumnTestUris = [System.Collections.Generic.List[string]]::new()
        $global:ColumnTestAnswers = $Answers
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $text = [uri]::UnescapeDataString($Uri.AbsoluteUri)
            $global:ColumnTestUris.Add($text)
            $path = [uri]::UnescapeDataString($Uri.AbsolutePath)
            $ok = { param($Body) [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }; Content = ($Body | ConvertTo-Json -Depth 10 -Compress) } }
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                $name = [regex]::Match($text, "EntitySetName eq '([^']+)'").Groups[1].Value
                return & $ok @{ value = @(@{ EntitySetName = $name }) }
            }
            foreach ($key in $global:ColumnTestAnswers.Keys) {
                if ($path.EndsWith($key, [StringComparison]::Ordinal)) {
                    $answer = $global:ColumnTestAnswers[$key]
                    if ($answer -is [int]) { return [pscustomobject]@{ StatusCode = $answer; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"error":{"message":"no"}}' } }
                    if ($answer -is [scriptblock]) { $answer = & $answer $text }
                    return & $ok $answer
                }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"error":{"message":"no"}}' }
        }
    }

    function Get-TestAnswers {
        $label = $script:Label
        return @{
            "EntityDefinitions(LogicalName='account')/Attributes" = @{ value = @(
                    @{ LogicalName = 'accountnumber'; AttributeType = 'String'; AttributeOf = $null; RequiredLevel = @{ Value = 'ApplicationRequired' }; DisplayName = @{ UserLocalizedLabel = @{ Label = 'Account Number' } } }
                    @{ LogicalName = 'name'; AttributeType = 'String'; AttributeOf = $null; RequiredLevel = @{ Value = 'SystemRequired' }; DisplayName = @{ UserLocalizedLabel = @{ Label = 'Account Name' } } }
                    @{ LogicalName = 'telephone1'; AttributeType = 'String'; AttributeOf = $null; RequiredLevel = @{ Value = 'None' }; DisplayName = @{ UserLocalizedLabel = @{ Label = 'Phone' } } }
                    @{ LogicalName = 'owneridname'; AttributeType = 'String'; AttributeOf = 'ownerid'; RequiredLevel = @{ Value = 'SystemRequired' }; DisplayName = @{} }
                ) }
            "EntityDefinitions(LogicalName='account')/Keys" = @{ value = @(
                    @{ LogicalName = 'contoso_accountnumberkey'; KeyAttributes = @('accountnumber'); EntityKeyIndexStatus = 'Active' }
                    @{ LogicalName = 'contoso_namekey'; KeyAttributes = @('name'); EntityKeyIndexStatus = 'Active' }
                ) }
            '/workflows' = @{ value = @(
                    @{ name = 'Contoso account number for customers'; processtriggerscope = 2; processtriggerformid = $null; xaml = (New-TestRule) }
                    @{ name = 'Contoso phone on main form'; processtriggerscope = 1; processtriggerformid = '00000000-0000-0000-0000-000000000051'; xaml = (New-TestRule -Column 'telephone1' -Condition 'name') }
                    @{ name = 'Contoso broken rule'; processtriggerscope = $null; processtriggerformid = $null; xaml = '<not xml' }
                ) }
            '/sdkmessages' = { param($Text)
                if ($Text -match "name eq 'Create'") { @{ value = @(@{ sdkmessageid = '00000000-0000-0000-0000-000000000061' }) } }
                else { @{ value = @(@{ sdkmessageid = '00000000-0000-0000-0000-000000000062' }) } }
            }
            '/sdkmessagefilters' = { param($Text)
                $id = if ($Text -match '000000000061') { '00000000-0000-0000-0000-000000000071' } else { '00000000-0000-0000-0000-000000000072' }
                @{ value = @(@{ sdkmessagefilterid = $id }) }
            }
            '/sdkmessageprocessingsteps' = { param($Text)
                if ($Text -match '000000000071') {
                    @{ value = @(@{ name = 'Contoso.Plugins.AccountCreate'; stage = 20; "stage$label" = 'Pre-operation'; mode = 0; "mode$label" = 'Synchronous'; filteringattributes = $null; ishidden = @{ Value = $false } }) }
                } else {
                    @{ value = @(
                            @{ name = 'Contoso.Plugins.AccountNumberCheck'; stage = 10; "stage$label" = 'Pre-validation'; mode = 0; "mode$label" = 'Synchronous'; filteringattributes = 'accountnumber,name'; ishidden = @{ Value = $false } }
                            @{ name = 'Contoso.Plugins.PhoneSync'; stage = 40; "stage$label" = 'Post-operation'; mode = 1; "mode$label" = 'Asynchronous'; filteringattributes = 'telephone1'; ishidden = @{ Value = $false } }
                            @{ name = 'Microsoft hidden step'; stage = 40; mode = 0; filteringattributes = $null; ishidden = @{ Value = $true } }
                        ) }
                }
            }
        }
    }
}

AfterAll {
    Remove-Variable -Name ColumnTestUris, ColumnTestAnswers -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Business rule definitions' {
    It 'finds the columns that a rule makes required, shows an error on or checks, only for its own table' {
        $rule = ConvertFrom-BusinessRule -Xaml (New-TestRule) -Table 'account'
        $rule.Readable | Should -BeTrue
        $rule.Required | Should -Be @('accountnumber')
        $rule.Message | Should -Be @('name')
        $rule.Condition | Should -Be @('customertypecode')
        "$($rule.Required) $($rule.Message) $($rule.Condition)" | Should -Not -BeLike '*fullname*'
        ($rule | ConvertTo-Json -Depth 5) | Should -Not -BeLike '*secret*'
    }

    It 'marks a definition that is not XML, or that has a DTD, as not readable' {
        (ConvertFrom-BusinessRule -Xaml '<not xml' -Table 'account').Readable | Should -BeFalse
        $withDtd = '<!DOCTYPE a [<!ENTITY x SYSTEM "file:///c:/windows/win.ini">]><a>&x;</a>'
        (ConvertFrom-BusinessRule -Xaml $withDtd -Table 'account').Readable | Should -BeFalse
    }
}

Describe 'Reading table definitions' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a table name with a quote'; Table = "account') or 1"; Select = @('LogicalName'); System = 'Dataverse' }
        @{ Case = 'a table name in upper case'; Table = 'Account'; Select = @('LogicalName'); System = 'Dataverse' }
        @{ Case = 'a property that starts in lower case'; Table = 'account'; Select = @('logicalName'); System = 'Dataverse' }
        @{ Case = 'a property with a query option'; Table = 'account'; Select = @('LogicalName&$expand=Attributes'); System = 'Dataverse' }
        @{ Case = 'an F&O session'; Table = 'account'; Select = @('LogicalName'); System = 'FinanceOperations' }
    ) {
        Set-TestService @{}
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System $System
        try {
            { Invoke-D365MetadataRead -Session $session -Table $Table -Select $Select -Part Attributes } | Should -Throw '*Nothing was sent*'
        } finally { Remove-D365DataSession -Session $session }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'sends one GET to the fixed address, always with $select' {
        Set-TestService (Get-TestAnswers)
        $session = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
        try { $null = Invoke-D365MetadataRead -Session $session -Table 'account' -Part Keys -Select 'LogicalName', 'KeyAttributes' }
        finally { Remove-D365DataSession -Session $session }
        @($global:ColumnTestUris) | Should -Be @("https://contoso-uat.crm.dynamics.com/api/data/v9.2/EntityDefinitions(LogicalName='account')/Keys?`$select=LogicalName,KeyAttributes")
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' }
    }
}

Describe 'Why a column is required' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'shows the level, its meaning, the keys, the rules and the plug-in steps for one column' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'ok'
        $row = @($result.Columns)
        $row.Count | Should -Be 1
        $row[0].Level | Should -Be 'ApplicationRequired'
        $row[0].Meaning | Should -BeLike '*API*can*'
        @($result.Keys) | Should -Be @('contoso_accountnumberkey: accountnumber (Active)')
        $rules = @($result.BusinessRules)
        # A rule that can't be read is always listed: it might be the cause.
        $rules.Rule | Should -Be @('Contoso account number for customers', 'Contoso broken rule')
        $rules[0].Scope | Should -Be 'Entity (forms and server)'
        $rules[0].Effect | Should -BeLike 'makes required: accountnumber*'
        $result.RulesCut | Should -Be 'no'
        $steps = @($result.PluginSteps)
        $steps.Step | Should -Be @('Contoso.Plugins.AccountCreate', 'Contoso.Plugins.AccountNumberCheck', 'Contoso.Plugins.PhoneSync')
        ($steps | Where-Object Step -EQ 'Contoso.Plugins.AccountNumberCheck').Columns | Should -Be 'yes'
        ($steps | Where-Object Step -EQ 'Contoso.Plugins.PhoneSync').Columns | Should -Be 'no'
        ($steps | Where-Object Step -EQ 'Contoso.Plugins.AccountCreate').Columns | Should -Be 'all columns'
        $result.Note | Should -BeLike '*only on forms*'
        @($result.NotChecked) -join ' ' | Should -BeLike '*ribbon commands*'
        $sent = @($global:ColumnTestUris) -join ' || '
        $sent | Should -Not -BeLike '*configuration*'
        $sent | Should -BeLike '*category eq 2*'
        # Only definitions: a rule with scope Entity also has an activation copy, which would be listed twice.
        $sent | Should -BeLike '*type eq 1*'
        ($result | ConvertTo-Json -Depth 6) | Should -Not -BeLike '*secret*'
    }

    It 'lists all required columns of the table without a column, and keeps rules that only check a column out' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account' }
        $result.Status | Should -Be 'ok'
        @($result.Columns).Column | Should -Be @('accountnumber', 'name')
        @($result.BusinessRules).Rule | Should -Be @('Contoso account number for customers', 'Contoso phone on main form', 'Contoso broken rule')
        (@($result.BusinessRules) | Where-Object Rule -EQ 'Contoso broken rule').Effect | Should -Be 'definition not readable'
        (@($result.BusinessRules) | Where-Object Rule -EQ 'Contoso phone on main form').Scope | Should -Be 'One form'
    }

    It 'says "not read" for a part that fails, never "none found"' {
        $answers = Get-TestAnswers
        $answers['/sdkmessages'] = 403
        Set-TestService $answers
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'ok'
        $result.PluginSteps | Should -BeLike 'not read: *'
        @($result.Columns).Count | Should -Be 1
    }

    It 'returns an empty list, not nothing, for a table without plug-in steps' {
        $answers = Get-TestAnswers
        $answers['/sdkmessageprocessingsteps'] = @{ value = @() }
        Set-TestService $answers
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'ok'
        # $null here made the script fail, and the parts that were read were lost.
        $null -eq $result.PluginSteps | Should -BeFalse
        @($result.PluginSteps).Count | Should -Be 0
        $result.StepsCut | Should -Be 'no'
    }

    It 'says that the list of plug-in steps was cut' {
        $answers = Get-TestAnswers
        $label = $script:Label
        $answers['/sdkmessageprocessingsteps'] = @{ value = @(1..51 | ForEach-Object {
                    @{ name = "Contoso.Plugins.Step$_"; stage = 40; "stage$label" = 'Post-operation'; mode = 0; "mode$label" = 'Synchronous'; filteringattributes = $null; ishidden = @{ Value = $false } }
                }) }
        Set-TestService $answers
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account' }
        $result.StepsCut | Should -BeLike 'yes*'
        @($result.PluginSteps).Count | Should -Be 100
    }

    It 'lists a rule whose definition has nothing that the script knows, with or without a column' {
        $answers = Get-TestAnswers
        $answers['/workflows'] = @{ value = @(
                @{ name = 'Contoso rule in another form'; processtriggerscope = 2; processtriggerformid = $null
                    xaml = '<Activity xmlns="http://schemas.microsoft.com/netfx/2009/xaml/activities"><Sequence /></Activity>' }
            ) }
        Set-TestService $answers
        foreach ($query in @{ Table = 'account' }, @{ Table = 'account'; Column = 'accountnumber' }) {
            $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query $query
            @($result.BusinessRules).Rule | Should -Be @('Contoso rule in another form')
            @($result.BusinessRules)[0].Effect | Should -Be 'definition not understood'
        }
    }

    It 'names the plug-in steps that it does not read' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account' }
        @($result.NotChecked) -join ' ' | Should -BeLike '*CreateMultiple*all tables*'
    }

    It 'returns not-found for a column that the table does not have' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'contoso_missing' }
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*logical name*'
        $result.BusinessRules | Should -Be 'not read'
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a display name'; Query = @{ Table = 'account'; Column = 'Account Number' } }
        @{ Case = 'a table with a quote'; Query = @{ Table = "account'" } }
        @{ Case = 'no table'; Query = @{} }
    ) {
        Set-TestService @{}
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query $Query
        $result.Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'returns the sign-in status without sending anything' {
        Set-TestService @{}
        Mock -ModuleName D365Skills Get-D365AccessToken {
            $exception = [System.InvalidOperationException]::new('Sign in first.')
            $exception.Data['D365Status'] = 'sign-in-required'
            throw $exception
        }
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account' }
        $result.Status | Should -Be 'sign-in-required'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'Form scripts' {
    BeforeAll {
        function Get-TestFormAnswers {
            param([switch]$WithoutColumn)
            $answers = Get-TestAnswers
            $main = '<form><formLibraries><Library name="contoso_/account.js" libraryUniqueId="{1}" /><Library name="$webresource:contoso_/prefixed.js" libraryUniqueId="{2}" /><Library name="contoso_/missing.js" libraryUniqueId="{3}" /></formLibraries>' +
            '<events><event name="onchange" application="false" active="false" attribute="accountnumber"><Handlers><Handler functionName="Contoso.onNumber" libraryName="contoso_/onchange.js" handlerUniqueId="{4}" enabled="true" /></Handlers></event></events></form>'
            $quick = '<form><formLibraries><Library name="contoso_/onchange.js" libraryUniqueId="{5}" /><Library name="contoso_/helper.js" libraryUniqueId="{6}" /></formLibraries></form>'
            $inactive = '<form><formLibraries><Library name="contoso_/inactive.js" libraryUniqueId="{7}" /></formLibraries></form>'
            $answers['/systemforms'] = @{ value = @(
                    @{ name = 'Contoso Account Main'; type = 2; formactivationstate = 1; formxml = $main }
                    @{ name = 'Contoso Quick Create'; type = 7; formactivationstate = 1; formxml = $quick }
                    @{ name = 'Contoso Old Main'; type = 2; formactivationstate = 0; formxml = $inactive }
                    @{ name = 'Contoso Card'; type = 11; formactivationstate = 1; formxml = $inactive }
                ) }
            $scripts = @{
                'contoso_/account.js' = 'var key = "Contoso-secret-key"; function onLoad(c) { c.getFormContext().getAttribute("accountnumber").setRequiredLevel("required"); c.getFormContext().getAttribute("telephone1").setRequiredLevel("none"); }'
                'contoso_/prefixed.js' = 'function a(c) { var name = "accountnumber"; c.getFormContext().getAttribute(name).setRequiredLevel("required"); }'
                'contoso_/onchange.js' = 'function onNumber(c) { console.log("changed"); }'
                'contoso_/helper.js' = 'function nothing() { }'
                'contoso_/dependency.js' = 'function d(f) { f.getAttribute("accountnumber").setRequiredLevel("recommended"); }'
                'contoso_/inactive.js' = 'function x(f) { f.getAttribute("accountnumber").setRequiredLevel("required"); }'
            }
            $global:ColumnTestScripts = $scripts
            $answers['/webresourceset'] = { param($Text)
                $name = [regex]::Match($Text, "name eq '([^']+)'").Groups[1].Value
                if (-not $global:ColumnTestScripts.ContainsKey($name)) { return @{ value = @() } }
                $dependency = if ($name -eq 'contoso_/helper.js') { '<Dependencies><Dependency componentType="WebResourceDependency"><Library name="contoso_/dependency.js" displayName="d" languagecode="" description="" libraryUniqueId="{8}" /><Library name="contoso_/strings.1033.resx" displayName="r" languagecode="1033" description="" libraryUniqueId="{9}" /></Dependency></Dependencies>' } else { $null }
                @{ value = @(@{ name = $name; content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($global:ColumnTestScripts[$name])); dependencyxml = $dependency }) }
            }
            return $answers
        }
    }
    AfterAll { Remove-Variable -Name ColumnTestScripts -Scope Global -ErrorAction SilentlyContinue }
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'finds the libraries that set the column, with a prefix or as a dependency, and never shows their code' {
        Set-TestService (Get-TestFormAnswers)
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'ok'
        $rows = @($result.FormScripts)
        $rows.Library | Should -Be @('contoso_/account.js', 'contoso_/prefixed.js', 'contoso_/onchange.js', 'contoso_/dependency.js')
        ($rows | Where-Object Library -EQ 'contoso_/account.js').Finding | Should -Be 'sets the required level of accountnumber (required)'
        ($rows | Where-Object Library -EQ 'contoso_/account.js').Forms | Should -Be 'Contoso Account Main'
        ($rows | Where-Object Library -EQ 'contoso_/prefixed.js').Finding | Should -BeLike '*may set it*'
        ($rows | Where-Object Library -EQ 'contoso_/onchange.js').Finding | Should -Be 'runs when accountnumber changes'
        ($rows | Where-Object Library -EQ 'contoso_/dependency.js').Forms | Should -Be 'dependency of contoso_/helper.js'
        ($rows | Where-Object Library -EQ 'contoso_/dependency.js').Finding | Should -BeLike '*(recommended)'
        $result.FormScriptsRead | Should -Be '2 active main and quick create forms, 6 script libraries: 5 read, 1 not read; 1 other files skipped. Not read: contoso_/missing.js (0 web resources have this name)'
        @($global:ColumnTestUris | Where-Object { $_ -like '*strings.1033.resx*' }).Count | Should -Be 0
        $text = $result | ConvertTo-Json -Depth 6
        foreach ($code in 'secret', 'getFormContext', 'inactive.js', 'console') { $text | Should -Not -BeLike "*$code*" }
        @($global:ColumnTestUris | Where-Object { $_ -like '*webresourceset*' -and $_ -like '*webresource:*' }).Count | Should -Be 0
    }

    It 'lists the columns that scripts set, without a column' {
        Set-TestService (Get-TestFormAnswers)
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account' }
        ($result.FormScripts | Where-Object Library -EQ 'contoso_/account.js').Finding | Should -Be 'sets required levels: accountnumber: required, telephone1: none'
        ($result.FormScripts | Where-Object Library -EQ 'contoso_/prefixed.js').Finding | Should -Be 'calls setRequiredLevel 1 times without a column name in the same statement'
    }

    It 'says "not read" when the forms can''t be read' {
        $answers = Get-TestAnswers
        $answers['/systemforms'] = 403
        Set-TestService $answers
        $result = Get-D365ColumnRequirement -Config $config -Environment 'UAT' -Query @{ Table = 'account'; Column = 'accountnumber' }
        $result.Status | Should -Be 'ok'
        $result.FormScripts | Should -BeLike 'not read: *'
        $result.FormScriptsRead | Should -Be 'not read'
    }

    It 'reads the libraries and the change handlers of a form definition, and refuses a DTD' {
        $parsed = ConvertFrom-FormXml -FormXml '<form><formLibraries><Library name="$webresource:a.js" /><Library name="b.js" /></formLibraries><events><event attribute="name"><Handlers><Handler libraryName="b.js" /></Handlers></event></events></form>' -Column 'name'
        $parsed.Libraries | Should -Be @('a.js', 'b.js')
        $parsed.OnChange | Should -Be @('b.js')
        (ConvertFrom-FormXml -FormXml '<!DOCTYPE a [<!ENTITY x SYSTEM "file:///c:/windows/win.ini">]><a>&x;</a>').Readable | Should -BeFalse
    }

    It 'finds a direct call with Xrm.Page and with single quotes, and counts other calls' {
        $found = Find-RequiredLevelCall -Script "Xrm.Page.getAttribute('name').setRequiredLevel('required'); x.setRequiredLevel(level);" -Column 'name'
        $found.Direct | Should -Be @('name: required')
        $found.Calls | Should -Be 2
        $found.Mentions | Should -BeTrue
    }
}
