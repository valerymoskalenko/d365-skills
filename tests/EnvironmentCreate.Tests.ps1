#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# New environments: the process of d365bap.tools, Microsoft's request, the draft and the progress. Made-up data only.
# d365bap.tools isn't needed: every command of it, every process and every request ends in a mock.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks, which do not keep a closure')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Made-up tokens')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'PowerPlatform', 'EnvironmentInfo', 'TenantLicense', 'EnvironmentCheck', 'ChangeDraft', 'BapTools', 'EnvironmentCreate') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $tenant = '00000000-0000-0000-0000-000000000001'
    $newId = '00000000-0000-0000-0000-000000000099'
    $account = 'd365-service@contoso.com'

    function New-TestConfig {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $content.customerTenant = @{ tenantId = $tenant }
        $content.accounts = @{ service = @{ account = $account; type = 'service'; azProfile = 'contoso' } }
        $content.access = @{ environmentAdmin = 'service' }
        $content.environments = @(); $content.azureDevOps = @()
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json')
        return Get-D365ProjectConfig -Path $folder
    }
    function New-TestToken {
        param([string]$TenantId = $tenant, [string]$Name = $account)
        $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{ tid = $TenantId; upn = $Name } | ConvertTo-Json -Compress))).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        return ConvertTo-SecureString -String "x.$payload.x" -AsPlainText -Force
    }
}

AfterAll { Remove-Variable -Name BapTest, CreateTest -Scope Global -ErrorAction Ignore }

Describe 'The process of d365bap.tools' {
    BeforeEach {
        $run = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $run
        $global:BapTest = @{
            Token = New-TestToken; Calls = [System.Collections.Generic.List[object]]::new(); Error = ''; App = [pscustomobject]@{ PpacD365AppName = 'F&O'; Status = 'Installing' }
            Environments = @([pscustomobject]@{ PpacEnvId = '00000000-0000-0000-0000-000000000003'; PpacEnvName = 'Contoso UAT'; LinkedAppLcsEnvId = ''; TenantId = $tenant; PpacEnvSku = 'Sandbox'; EnvType = 'Unified'
                    State = 'Ready'; PpacRegion = 'unitedstates'; AzureRegion = 'westus'; PpacEnvUri = 'https://contoso-uat.crm.dynamics.com'; FinOpsEnvUri = '' })
        }
        Mock -ModuleName BapTools Import-BapTool { }
        Mock -ModuleName BapTools Get-BapToolToken { $global:BapTest.Token }
        Mock -ModuleName BapTools Get-BapToolError { $global:BapTest.Error }
        Mock -ModuleName BapTools Invoke-BapToolCommand {
            $global:BapTest.Calls.Add(@{ Name = $Name; Options = $Options })
            switch ($Name) {
                'Get-BapEnvironment' { $global:BapTest.Environments }
                'Get-PpacDeployLocation' { [pscustomobject]@{ Id = 'unitedstates'; Name = 'United States'; AzureRegionsList = 'westus'; IsDisabled = $false } }
                default { $Options['WhatIf'] ? [pscustomobject]@{ Template = $Options.Template; Location = $Options.Location; BaseLanguage = 1033; LanguageName = 'English'; CurrencyCode = 'USD' } : $global:BapTest.App }
            }
        }
        $value = @{ name = 'Contoso-DEV2'; domain = 'contoso-dev2'; kind = 'UDE'; location = 'unitedstates'; template = 'D365_DeveloperEdition'; demoData = $false; language = 1033; currency = 'USD'; version = ''; securityGroupId = ''; environmentId = '' }
        function Start-TestHost {
            param([string]$Command, [hashtable]$Change = @{})
            $all = $value.Clone(); foreach ($key in $Change.Keys) { $all[$key] = $Change[$key] }
            @{ command = $Command; tenantId = $tenant; account = $account; alias = 'service'; value = $all } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $run 'request.json')
            Invoke-BapToolsHost -RunFolder $run
            return Read-BapRunResult -RunFolder $run
        }
    }

    It 'shows the account and the tenant of its own token' {
        $result = Start-TestHost -Command 'SignIn'
        $result.Stage | Should -Be 'finished'
        $result.Data[0]['TenantId'] | Should -Be $tenant
        $global:BapTest.Calls.Count | Should -Be 0
    }

    It 'runs no command at all with the token of <Case>: <Command>' -ForEach @(
        @{ Case = 'another tenant'; Command = 'Create'; TenantId = '00000000-0000-0000-0000-000000000002'; Name = 'd365-service@contoso.com' }
        @{ Case = 'another account'; Command = 'Create'; TenantId = '00000000-0000-0000-0000-000000000001'; Name = 'alex@fabrikam.com' }
        @{ Case = 'another tenant'; Command = 'Environments'; TenantId = '00000000-0000-0000-0000-000000000002'; Name = 'd365-service@contoso.com' }
    ) {
        $global:BapTest.Token = New-TestToken -TenantId $TenantId -Name $Name
        $result = Start-TestHost -Command $Command
        $result.Stage | Should -Be 'failed'
        $result.Status | Should -Be 'wrong-identity'
        $result.Sent | Should -BeFalse
        $global:BapTest.Calls.Count | Should -Be 0
    }

    It 'creates with exactly the values of the preview, and without a question of the module' {
        $result = Start-TestHost -Command 'Create'
        $result.Stage | Should -Be 'finished'
        $result.Sent | Should -BeTrue
        $create = @($global:BapTest.Calls | Where-Object { $_.Name -eq 'New-UnifiedEnvironmentV2' })
        $create.Count | Should -Be 1
        $options = $create[0].Options
        $options.Type | Should -Be 'UDE'; $options.Name | Should -Be 'Contoso-DEV2'; $options.CustomDomainName | Should -Be 'contoso-dev2'
        $options.Template | Should -Be 'D365_DeveloperEdition'; $options.Language | Should -Be '1033'; $options.Currency | Should -Be 'USD'
        $options.NoDemoDb | Should -BeTrue
        $options.Confirm | Should -BeFalse
        $options.Keys | Should -Not -Contain 'WhatIf'
        $options.Keys | Should -Not -Contain 'Version'
    }

    It 'uses -WhatIf for a preview, and never sends' {
        $result = Start-TestHost -Command 'Preview'
        $result.Stage | Should -Be 'finished'
        $result.Sent | Should -BeFalse
        $global:BapTest.Calls.Count | Should -Be 1
        $global:BapTest.Calls[0].Options.WhatIf | Should -BeTrue
    }

    It 'creates nothing when <Case>' -ForEach @(
        @{ Case = 'the name is used'; Status = 'duplicate'; Change = { $global:BapTest.Environments[0].PpacEnvName = 'contoso-dev2' } }
        @{ Case = 'the name is the Lifecycle Services ID of an environment'; Status = 'duplicate'; Change = { $global:BapTest.Environments[0].LinkedAppLcsEnvId = 'Contoso-DEV2' } }
        @{ Case = 'the list is empty'; Status = 'failed'; Change = { $global:BapTest.Environments = @() } }
        @{ Case = 'the list has another tenant'; Status = 'wrong-identity'; Change = { $global:BapTest.Environments[0].TenantId = '00000000-0000-0000-0000-000000000002' } }
    ) {
        & $Change
        $result = Start-TestHost -Command 'Create'
        $result.Stage | Should -Be 'failed'
        $result.Status | Should -Be $Status
        $result.Sent | Should -BeFalse
        @($global:BapTest.Calls | Where-Object { $_.Name -eq 'New-UnifiedEnvironmentV2' }).Count | Should -Be 0
    }

    It 'goes on only with the environment that has the expected ID: <Found>' -ForEach @(
        @{ Found = 'the same'; Id = '00000000-0000-0000-0000-000000000099'; Stage = 'finished'; Calls = 1 }
        @{ Found = 'another'; Id = '00000000-0000-0000-0000-000000000098'; Stage = 'failed'; Calls = 0 }
    ) {
        $global:BapTest.Environments[0].PpacEnvName = 'Contoso-DEV2'; $global:BapTest.Environments[0].PpacEnvId = $Id
        (Start-TestHost -Command 'Create' -Change @{ environmentId = $newId }).Stage | Should -Be $Stage
        @($global:BapTest.Calls | Where-Object { $_.Name -eq 'New-UnifiedEnvironmentV2' }).Count | Should -Be $Calls
    }

    It 'says that something was sent when the module returns nothing, and shows its message' {
        $global:BapTest.App = $null
        $global:BapTest.Error = 'Stopping because environment readiness timed out.'
        $result = Start-TestHost -Command 'Create'
        $result.Stage | Should -Be 'failed'
        $result.Sent | Should -BeTrue
        $result.Message | Should -BeLike '*readiness timed out*'
    }

    It 'knows when the process is gone: <Expected>' -ForEach @(
        @{ Expected = 'running'; Same = $true }
        @{ Expected = 'stopped'; Same = $false }
    ) {
        $start = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('yyyyMMddHHmmss')
        @{ stage = 'creating'; sent = $true; status = ''; message = ''; updatedUtc = 'x'; processId = $PID; processStart = $Same ? $start : '20200101000000'; data = @() } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $run 'result.json')
        (Read-BapRunResult -RunFolder $run).Worker | Should -Be $Expected
    }

    It 'never names a command that changes the sign-in or the settings of the user' {
        $text = (Get-Content -LiteralPath (Join-Path $scriptsFolder 'BapTools.psm1')) -notmatch '^\s*#' -join "`n"
        $text | Should -Not -Match "'(Switch-BapTenant|Set-BapToolsAuthProvider|Set-BapTenantDetail|Register-PSFConfig|Connect-AzAccount|Install-Module)'"
        $text | Should -Not -Match '(?m)^\s*(Switch-BapTenant|Install-Module|Connect-AzAccount)\b'
    }
}

Describe 'Start-BapToolsRun' {
    BeforeEach {
        $global:BapTest = @{ Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); Started = [System.Collections.Generic.List[object]]::new() }
        Mock -ModuleName BapTools Get-BapToolsFolder { $global:BapTest.Root }
        Mock -ModuleName BapTools Get-BapToolsProblem { '' }
        Mock -ModuleName BapTools Get-D365AzCliSetting { [pscustomobject]@{ ConfigDirectory = '/home/x/.azure-contoso'; ProgramFolder = '/opt/az' } }
        Mock -ModuleName BapTools Start-BapHostProcess { $global:BapTest.Started.Add(@{ Folder = $RunFolder; Environment = $Environment; Timeout = $TimeoutSeconds }); $true }
        $config = New-TestConfig
        $signIn = Resolve-D365SignIn -Config $config -Purpose 'environmentAdmin'
    }

    It 'gives the new process the sign-in of the project and its own folder' {
        $null = Start-BapToolsRun -SignIn $signIn -Command 'SignIn'
        $environment = $global:BapTest.Started[0].Environment
        $environment.AZURE_CONFIG_DIR | Should -Be '/home/x/.azure-contoso'
        $environment.APPDATA | Should -BeLike "$($global:BapTest.Root)*lists*"
        $environment.PATH | Should -BeLike '/opt/az*'
    }

    It 'has other lists for another tenant' {
        $null = Start-BapToolsRun -SignIn $signIn -Command 'SignIn'
        $other = $signIn.PSObject.Copy(); $other.TenantId = '00000000-0000-0000-0000-000000000002'
        $null = Start-BapToolsRun -SignIn $other -Command 'SignIn'
        $global:BapTest.Started[0].Environment.APPDATA | Should -Not -Be $global:BapTest.Started[1].Environment.APPDATA
    }

    It 'starts nothing without the tested version, and says where the steps are' {
        Mock -ModuleName BapTools Get-BapToolsProblem { 'd365bap.tools 0.5.45 isn''t installed.' }
        $result = Get-D365BapInformation -Config $config -Show 'Environments'
        $result.Status | Should -Be 'not-installed'
        $result.Note | Should -BeLike '*Install the tools*'
        $global:BapTest.Started.Count | Should -Be 0
    }

    It 'starts nothing outside an allowed country' {
        Mock -ModuleName BapTools Assert-D365Network { throw (New-D365Error -Status 'network-rule' -Message 'XX is blocked. Nothing was sent.') }
        (Get-D365BapInformation -Config $config -Show 'SignIn').Status | Should -Be 'network-rule'
        $global:BapTest.Started.Count | Should -Be 0
    }

    It 'never starts the same run twice' {
        $id = 'a' * 64
        $null = Start-BapToolsRun -SignIn $signIn -Command 'Create' -Id $id
        { Start-BapToolsRun -SignIn $signIn -Command 'Create' -Id $id } | Should -Throw -ExpectedMessage '*started before*'
        $global:BapTest.Started.Count | Should -Be 1
    }

    It 'is an error, never an empty list, when the process ends without a result' {
        $result = Get-D365BapInformation -Config $config -Show 'Environments'
        $result.Status | Should -Be 'failed'
        $result.Note | Should -BeLike '*without a result*'
    }
}

Describe 'Invoke-D365EnvironmentCreate' {
    BeforeEach {
        $global:CreateTest = @{ Sent = [System.Collections.Generic.List[object]]::new(); Answer = [pscustomobject]@{ StatusCode = 202; Headers = @{ Location = @("https://api.powerplatform.com/environmentmanagement/environments/x/operations/$newId`?api-version=1") }; Content = '' } }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-EnvironmentCreateRequest { $global:CreateTest.Sent.Add(@{ Uri = [string]$Uri; Body = $Body | ConvertFrom-Json -AsHashtable }); $global:CreateTest.Answer }
        $session = New-D365AdminSession -Config (New-TestConfig) -Service PowerPlatform
        $value = [ordered]@{ DisplayName = 'Contoso-DEV2'; DomainName = 'contoso-dev2'; Kind = 'UDE'; Location = ''; MacroRegion = 'north-america'; Template = 'D365_FinOps_Finance'; Language = 1033; Currency = 'USD'; DemoData = $false; SecurityGroupId = '' }
    }

    It 'sends Microsoft''s documented request once, always for a sandbox' {
        $result = Invoke-D365EnvironmentCreate -Session $session -Value $value -Confirm:$false
        $result.Outcome | Should -Be 'accepted'
        $result.Id | Should -Be $newId
        $global:CreateTest.Sent.Count | Should -Be 1
        $global:CreateTest.Sent[0].Uri | Should -Be 'https://api.powerplatform.com/environmentmanagement/provisioning/environments?api-version=2024-10-01'
        $body = $global:CreateTest.Sent[0].Body
        $body.environmentSku | Should -Be 'Sandbox'
        $body.macroRegion | Should -Be 'north-america'
        $body.Keys | Should -Not -Contain 'location'
        $body.linkedEnvironmentMetadata.templateMetadata.PostProvisioningPackages[0].parameters | Should -Be 'DevToolsEnabled=true|DemoDataEnabled=false'
        $body.linkedEnvironmentMetadata.Keys | Should -Not -Contain 'securityGroupId'
    }

    It 'has no developer tools in a USE' {
        $value.Kind = 'USE'; $value.DemoData = $true
        $null = Invoke-D365EnvironmentCreate -Session $session -Value $value -Confirm:$false
        $global:CreateTest.Sent[0].Body.linkedEnvironmentMetadata.templateMetadata.PostProvisioningPackages[0].parameters | Should -Be 'DevToolsEnabled=false|DemoDataEnabled=true'
    }

    It 'sends nothing with <Case>' -ForEach @(
        @{ Case = 'a location and a macro region'; Name = 'Location'; New = 'unitedstates' }
        @{ Case = 'a parameter in the name'; Name = 'DisplayName'; New = 'x|DevToolsEnabled=true' }
        @{ Case = 'another template'; Name = 'Template'; New = 'D365_CDSSampleApp' }
        @{ Case = 'demo data as text'; Name = 'DemoData'; New = 'false' }
        @{ Case = 'an unknown value'; Name = 'EnvironmentSku'; New = 'Production' }
    ) {
        $value[$Name] = $New
        { Invoke-D365EnvironmentCreate -Session $session -Value $value -Confirm:$false } | Should -Throw -ExpectedMessage '*Nothing was sent*'
        $global:CreateTest.Sent.Count | Should -Be 0
    }

    It 'sends nothing with -CheckOnly' {
        Invoke-D365EnvironmentCreate -Session $session -Value $value -CheckOnly | Should -BeNullOrEmpty
        $global:CreateTest.Sent.Count | Should -Be 0
    }

    It 'says <Outcome> for HTTP <Code>' -ForEach @(
        @{ Code = 400; Outcome = 'rejected' }, @{ Code = 403; Outcome = 'rejected' }, @{ Code = 408; Outcome = 'unknown' }, @{ Code = 409; Outcome = 'unknown' }, @{ Code = 500; Outcome = 'unknown' }, @{ Code = 201; Outcome = 'accepted' }
    ) {
        $global:CreateTest.Answer = [pscustomobject]@{ StatusCode = $Code; Headers = @{}; Content = '{"error":{"message":"fake"}}' }
        (Invoke-D365EnvironmentCreate -Session $session -Value $value -Confirm:$false).Outcome | Should -Be $Outcome
        $global:CreateTest.Sent.Count | Should -Be 1
    }

    It 'says unknown without an answer' {
        $global:CreateTest.Answer = $null
        (Invoke-D365EnvironmentCreate -Session $session -Value $value -Confirm:$false).Outcome | Should -Be 'unknown'
    }
}

Describe 'The draft of a new environment' {
    BeforeEach {
        $global:CreateTest = @{
            Locations = @{ locationSelectionMode = 'Region' }; Environments = @(); Runs = [System.Collections.Generic.List[object]]::new(); Requests = 0
            Run = [pscustomobject]@{ Stage = 'creating'; Sent = $true; Status = ''; Message = ''; Data = @(); UpdatedUtc = ''; Worker = 'running' }
            NameResult = 'info'; Problems = @(); Operations = @(); Apps = @(); AppearsAfterStart = $true; Outcome = 'accepted'; Preview = [ordered]@{ Language = '1033'; Currency = 'EUR' }
        }
        $config = New-TestConfig
        $projectFolder = Split-Path -Parent $config.Path
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        function New-TestEnvironment { param([string]$Name = 'Contoso-DEV2', [string]$Id = $newId, [hashtable]$Change = @{})
            $item = @{ id = $Id; displayName = $Name; type = 'Sandbox'; state = 'Ready'; url = 'https://contoso-dev2.crm.dynamics.com/'; createdDateTime = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
            foreach ($key in $Change.Keys) { $item[$key] = $Change[$key] }
            return $item
        }
        $global:CreateTest.New = New-TestEnvironment
        Mock -ModuleName EnvironmentCreate Start-Sleep { }
        Mock -ModuleName EnvironmentCreate New-D365AdminSession { [pscustomobject]@{ Id = 'x'; Service = 'PowerPlatform'; ReadAs = 'service (d365-service@contoso.com)' } }
        Mock -ModuleName EnvironmentCreate Remove-D365AdminSession { }
        Mock -ModuleName EnvironmentCreate Invoke-D365AdminRead {
            if ($Read -eq 'Locations') { return [pscustomobject]@{ Answer = $global:CreateTest.Locations; Items = @(); Complete = $true; Note = '' } }
            if ($Read -eq 'Environments') { return [pscustomobject]@{ Answer = @{}; Items = $global:CreateTest.Environments; Complete = $true; Note = '' } }
            throw "unexpected read $Read"
        }
        Mock -ModuleName EnvironmentCreate Get-D365CreateCheck {
            $global:CreateTest.CheckedPlace = "$Location|$MacroRegion"
            $rows = @([pscustomobject]@{ Check = 'Name and address are free'; Result = $global:CreateTest.NameResult; Found = 'fake'; Rule = ''; Source = '' }) + $global:CreateTest.Problems
            [pscustomobject]@{ Status = 'ok'; Note = ''; Rows = $rows }
        }
        Mock -ModuleName EnvironmentCreate Assert-BapTool { }
        Mock -ModuleName EnvironmentCreate Invoke-BapToolsRead { @{ Template = $Value.template; Location = $Value.location; Language = $global:CreateTest.Preview.Language; Currency = $global:CreateTest.Preview.Currency } }
        Mock -ModuleName EnvironmentCreate Start-BapToolsRun {
            $global:CreateTest.Runs.Add(@{ Command = $Command; Value = $Value; Id = $Id })
            if ($global:CreateTest.AppearsAfterStart) { $global:CreateTest.Environments = @($global:CreateTest.New) }
            'run-folder'
        }
        Mock -ModuleName EnvironmentCreate Get-BapRunFolder { "run-$Id" }
        Mock -ModuleName EnvironmentCreate Read-BapRunResult { $global:CreateTest.Run }
        Mock -ModuleName EnvironmentCreate Read-LifecycleOperation { [pscustomobject]@{ Rows = $global:CreateTest.Operations; Complete = $true; Note = '' } }
        Mock -ModuleName EnvironmentCreate Get-EnvironmentApp { [pscustomobject]@{ Rows = $global:CreateTest.Apps; Complete = $true } }
        Mock -ModuleName EnvironmentCreate Invoke-D365EnvironmentCreate {
            if ($CheckOnly) { return }
            $global:CreateTest.Requests++
            [pscustomobject]@{ Outcome = $global:CreateTest.Outcome; HttpStatus = '202'; Id = ''; Message = '' }
        }
        function Get-TestPreview {
            param([hashtable]$Change = @{})
            $draft = @{ operation = 'environmentCreate'; name = 'Contoso-DEV2'; domain = 'contoso-dev2'; kind = 'UDE'; location = 'unitedstates'; demoData = $false }
            foreach ($key in $Change.Keys) { if ($null -eq $Change[$key]) { $draft.Remove($key) } else { $draft[$key] = $Change[$key] } }
            $path = Join-Path $TestDrive "draft-$([guid]::NewGuid().ToString('N')).json"
            $draft | ConvertTo-Json | Set-Content -LiteralPath $path
            return (New-EnvironmentDraft -Config $config -Request (Read-EnvironmentInput -Path $path) -ProjectFolder $projectFolder -Folder $folder -Confirm:$false).Row
        }
        function Start-TestDraft { param([string]$Hash, [string]$Word = 'EnvironmentCreate')
            Complete-EnvironmentCreate -Config $config -ProjectFolder $projectFolder -Hash $Hash -Folder $folder -Execute $Word -Confirm:$false
        }
        $app = [pscustomobject]@{ Package = 'msdyn_FinanceAndOperationsProvisioningAppAnchor'; State = 'Installed'; Version = '10.0.49.6'; Error = '' }
        $operation = [pscustomobject]@{ Operation = 'Create'; Status = 'InProgress'; IsRunning = $true; Duration = '5 min'; Stage = 'Run=InProgress'; Error = '' }
    }

    It 'uses d365bap.tools as the normal way, and shows the tenant, the way and what is not documented' {
        $row = Get-TestPreview
        $row.Status | Should -Be 'preview'
        $row.TenantId | Should -Be $tenant
        $row.Method | Should -BeLike 'BapTools*'
        $row.Template | Should -Be 'D365_DeveloperEdition'
        $row.Currency | Should -Be 'EUR'
        $row.WhatIsSent | Should -BeLike '*several requests*must stay on*'
        $row.Documented | Should -BeLike 'no*'
        $row.ExecuteWord | Should -Be 'EnvironmentCreate'
        $global:CreateTest.Runs.Count + $global:CreateTest.Requests | Should -Be 0
    }

    It 'chooses Microsoft''s request in a tenant with macro regions' {
        $global:CreateTest.Locations = @{ locationSelectionMode = 'MacroRegion'; macroRegions = @(@{ macroRegionId = 'north-america' }) }
        $row = Get-TestPreview -Change @{ location = $null; macroRegion = 'north-america'; template = 'D365_FinOps_Finance'; language = 1033; currency = 'USD' }
        $row.Status | Should -Be 'preview'
        $row.Method | Should -BeLike 'Microsoft*macro region*'
        $global:CreateTest.CheckedPlace | Should -Be '|north-america' -Because 'the check must know the same place as the draft'
        $row.Documented | Should -Be 'yes'
        $result = Start-TestDraft -Hash $row.Draft
        $result.Status | Should -Be 'done'
        $global:CreateTest.Requests | Should -Be 1
        $global:CreateTest.Runs.Count | Should -Be 0
    }

    It 'refuses the draft: <Case>' -ForEach @(
        @{ Case = 'a location where a macro region is needed'; Macro = $true; Change = @{}; Text = '*north-america*macroRegion*' }
        @{ Case = 'd365bap.tools in a tenant with macro regions'; Macro = $true; Change = @{ location = $null; macroRegion = 'north-america'; method = 'BapTools' }; Text = "*can't create an environment here*" }
        @{ Case = 'an unknown macro region'; Macro = $true; Change = @{ location = $null; macroRegion = 'moon' }; Text = "*isn't open*" }
        @{ Case = 'a macro region where a location is needed'; Macro = $false; Change = @{ location = $null; macroRegion = 'north-america' }; Text = '*chooses a location*' }
        @{ Case = 'no choice about demo data'; Macro = $false; Change = @{ demoData = $null }; Text = '*demoData*' }
        @{ Case = 'a wildcard in the name'; Macro = $false; Change = @{ name = 'Contoso*' }; Text = "*'name' must be*" }
        @{ Case = 'a name with 20 characters'; Macro = $false; Change = @{ name = 'Contoso-DEV2-1234567' }; Text = "*'name' must be*" }
        @{ Case = 'a USE without a template'; Macro = $false; Change = @{ kind = 'USE' }; Text = '*template*' }
        @{ Case = 'a production environment'; Macro = $false; Change = @{ kind = 'Production' }; Text = "*'kind' must be*" }
        @{ Case = 'a property that isn''t written'; Macro = $false; Change = @{ sku = 'Production' }; Text = "*doesn't write: sku*" }
        @{ Case = 'Microsoft''s request without a language'; Macro = $false; Change = @{ method = 'Microsoft'; template = 'D365_FinOps_Finance' }; Text = '*language*currency*' }
        @{ Case = 'a version with Microsoft''s request'; Macro = $false; Change = @{ method = 'Microsoft'; template = 'D365_FinOps_Finance'; language = 1033; currency = 'USD'; version = '10.0.48' }; Text = '*newest*' }
    ) {
        if ($Macro) { $global:CreateTest.Locations = @{ locationSelectionMode = 'MacroRegion'; macroRegions = @(@{ macroRegionId = 'north-america' }) } }
        { Get-TestPreview -Change $Change } | Should -Throw -ExpectedMessage $Text
        Test-Path -LiteralPath $folder | Should -BeFalse
    }

    It 'saves no draft when <Case>' -ForEach @(
        @{ Case = 'the name is used'; Name = 'problem'; Problem = $false; Status = 'duplicate' }
        @{ Case = 'the list of environments is not complete'; Name = 'not read'; Problem = $false; Status = 'refused' }
        @{ Case = 'a rule is not met'; Name = 'info'; Problem = $true; Status = 'refused' }
    ) {
        $global:CreateTest.NameResult = $Name
        if ($Problem) { $global:CreateTest.Problems = @([pscustomobject]@{ Check = 'Location'; Result = 'problem'; Found = 'closed'; Rule = ''; Source = '' }) }
        $row = Get-TestPreview
        $row.Status | Should -Be $Status
        $row.PSObject.Properties.Name | Should -Not -Contain 'Draft'
        Test-Path -LiteralPath $folder | Should -BeFalse
    }

    It 'starts once with the values of the preview, and says that it isn''t finished' {
        $row = Get-TestPreview
        $result = Start-TestDraft -Hash $row.Draft
        $result.Status | Should -Be 'done'
        $result.Id | Should -Be $newId
        $result.Note | Should -Be 'Started, not finished.'
        $result.Verified | Should -BeLike "*isn't ready yet*"
        $global:CreateTest.Runs.Count | Should -Be 1
        $global:CreateTest.Runs[0].Id | Should -Be $row.Draft
        $global:CreateTest.Runs[0].Value.currency | Should -Be 'EUR'
        $global:CreateTest.Runs[0].Value.environmentId | Should -Be ''
        { Start-TestDraft -Hash $row.Draft } | Should -Throw -ExpectedMessage '*already sent*'
        $global:CreateTest.Runs.Count | Should -Be 1
    }

    It 'starts nothing with the wrong word' {
        $row = Get-TestPreview
        { Start-TestDraft -Hash $row.Draft -Word 'EnvironmentContinue' } | Should -Throw -ExpectedMessage '*Nothing was sent*'
        $global:CreateTest.Runs.Count | Should -Be 0
    }

    It 'starts nothing when <Case> after the preview' -ForEach @(
        @{ Case = 'the name was used'; Status = 'duplicate'; Change = { $global:CreateTest.NameResult = 'problem' } }
        @{ Case = 'the list became incomplete'; Status = 'state-changed'; Change = { $global:CreateTest.NameResult = 'not read' } }
        @{ Case = 'a rule isn''t met any more'; Status = 'state-changed'; Change = { $global:CreateTest.Problems = @([pscustomobject]@{ Check = 'Storage'; Result = 'problem'; Found = '0 GB'; Rule = ''; Source = '' }) } }
        @{ Case = 'the module was removed'; Status = 'not-installed'; Change = { Mock -ModuleName EnvironmentCreate Assert-BapTool { throw (New-D365Error -Status 'not-installed' -Message 'missing. Nothing was sent.') } } }
    ) {
        $row = Get-TestPreview
        . $Change
        $caught = try { Start-TestDraft -Hash $row.Draft; $null } catch { $_ }
        Get-D365ErrorStatus -ErrorRecord $caught | Should -Be $Status
        $global:CreateTest.Runs.Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $folder -Filter '*.sent').Count | Should -Be 0
    }

    It 'says rejected when the process stopped before it sent anything, and the same name can be tried again' {
        $global:CreateTest.AppearsAfterStart = $false
        $global:CreateTest.Run = [pscustomobject]@{ Stage = 'failed'; Sent = $false; Status = 'wrong-identity'; Message = 'another account'; Data = @(); UpdatedUtc = ''; Worker = 'ended' }
        $row = Get-TestPreview
        $result = Start-TestDraft -Hash $row.Draft
        $result.Status | Should -Be 'rejected'
        $result.Note | Should -BeLike '*wrong-identity*'
        (Get-TestPreview).SentBefore | Should -Be 'no'
    }

    It 'says unknown when the environment never appears, and warns before a second start' {
        $global:CreateTest.AppearsAfterStart = $false
        $result = Start-TestDraft -Hash (Get-TestPreview).Draft
        $result.Status | Should -Be 'unknown'
        $result.Next | Should -BeLike '*Never start it again*'
        (Get-TestPreview).SentBefore | Should -BeLike '*was started on*Ask the user*'
    }

    It 'shows the progress: <State>' -ForEach @(
        @{ State = 'working'; Worker = 'running'; HasApp = $false; IsRunning = $true }
        @{ State = 'working'; Worker = 'running'; HasApp = $false; IsRunning = $false }
        @{ State = 'stopped'; Worker = 'stopped'; HasApp = $false; IsRunning = $false }
        @{ State = 'working'; Worker = 'ended'; HasApp = $true; IsRunning = $true }
        @{ State = 'ready'; Worker = 'ended'; HasApp = $true; IsRunning = $false }
    ) {
        $row = Get-TestPreview
        $null = Start-TestDraft -Hash $row.Draft
        $global:CreateTest.Run.Worker = $Worker
        if ($HasApp) { $global:CreateTest.Apps = @($app) }
        if ($IsRunning) { $global:CreateTest.Operations = @($operation) }
        $progress = Get-EnvironmentProgress -Config $config -Run $row.Draft -Folder $folder
        $progress.State | Should -Be $State
        $progress.EnvironmentId | Should -Be $newId
    }

    It 'never says ready or stopped when a part was not read' {
        $row = Get-TestPreview
        $null = Start-TestDraft -Hash $row.Draft
        $global:CreateTest.Run.Worker = 'stopped'
        Mock -ModuleName EnvironmentCreate Get-EnvironmentApp { throw 'fake 403' }
        $progress = Get-EnvironmentProgress -Config $config -Run $row.Draft -Folder $folder
        $progress.Status | Should -Be 'incomplete'
        $progress.State | Should -Be 'not-known'
    }

    Context 'A creation that stopped halfway' {
        BeforeEach {
            $first = (Get-TestPreview).Draft
            $null = Start-TestDraft -Hash $first
            $global:CreateTest.Run.Worker = 'stopped'
            $path = Join-Path $TestDrive 'continue.json'
            @{ operation = 'environmentContinue'; run = $first } | ConvertTo-Json | Set-Content -LiteralPath $path
            function Get-ContinuePreview { (New-EnvironmentDraft -Config $config -Request (Read-EnvironmentInput -Path $path) -ProjectFolder $projectFolder -Folder $folder -Confirm:$false).Row }
        }

        It 'goes on with exactly that environment, after its own preview' {
            $row = Get-ContinuePreview
            $row.EnvironmentId | Should -Be $newId
            $row.ExecuteWord | Should -Be 'EnvironmentContinue'
            $row.DemoData | Should -Be 'no, empty'
            $row.FnoVersion | Should -BeLike 'the newest*'
            $global:CreateTest.Runs.Count | Should -Be 1
            $global:CreateTest.Run.Worker = 'stopped'
            Mock -ModuleName EnvironmentCreate Read-BapRunResult { $global:CreateTest.Runs.Count -gt 1 ? [pscustomobject]@{ Stage = 'creating'; Sent = $true; Status = ''; Message = ''; Worker = 'running' } : $global:CreateTest.Run }
            (Start-TestDraft -Hash $row.Draft -Word 'EnvironmentContinue').Status | Should -Be 'done'
            $global:CreateTest.Runs[1].Value.environmentId | Should -Be $newId
            $global:CreateTest.Runs[1].Value.name | Should -Be 'Contoso-DEV2'
        }

        It 'is refused when <Case>' -ForEach @(
            @{ Case = 'the process still works'; Change = { $global:CreateTest.Run.Worker = 'running' } }
            @{ Case = 'an operation runs'; Change = { $global:CreateTest.Operations = @($operation) } }
            @{ Case = 'F&O is there'; Change = { $global:CreateTest.Apps = @($app) } }
            @{ Case = 'the environment is older'; Change = { $global:CreateTest.Environments = @(New-TestEnvironment -Change @{ createdDateTime = '2026-01-01T08:00:00Z' }) } }
            @{ Case = 'two have the name'; Change = { $global:CreateTest.Environments = @((New-TestEnvironment), (New-TestEnvironment -Id '00000000-0000-0000-0000-000000000098')) } }
            @{ Case = 'it is a production environment'; Change = { $global:CreateTest.Environments = @(New-TestEnvironment -Change @{ type = 'Production' }) } }
            @{ Case = 'the apps were not read'; Change = { Mock -ModuleName EnvironmentCreate Get-EnvironmentApp { throw 'fake 403' } } }
        ) {
            . $Change
            $caught = try { Get-ContinuePreview; $null } catch { $_ }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'refused'
            $global:CreateTest.Runs.Count | Should -Be 1
        }
    }
}
