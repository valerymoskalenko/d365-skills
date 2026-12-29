#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'PowerPlatform') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
    $global:PowerPlatformRolesUri = 'https://graph.microsoft.com/v1.0/me/transitiveMemberOf/microsoft.graph.directoryRole?$select=roleTemplateId,displayName'
    $global:PowerPlatformListUri = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01'

    function New-TestResponse {
        param([int]$StatusCode = 200, [string]$Content = '{"value":[]}')
        return [pscustomobject]@{
            StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @('application/json; charset=utf-8') }
        }
    }
    function New-RoleAnswer {
        param([string[]]$TemplateIds)
        $roles = @(foreach ($id in $TemplateIds) { @{ roleTemplateId = $id; displayName = 'Role' } })
        return New-TestResponse -Content (@{ value = $roles } | ConvertTo-Json -Depth 5 -Compress)
    }
    function New-Environment {
        param([string]$Id, [string]$Name, [string]$Sku, [string]$Protection = 'Basic', [string]$DataverseUrl = '')
        $properties = @{
            displayName = $Name; environmentSku = $Sku; createdTime = '2026-01-10T08:00:00Z'
            createdBy = @{ displayName = 'Contoso Maker' }
            states = @{ management = @{ id = 'Ready' } }
        }
        if ($Protection) { $properties.governanceConfiguration = @{ protectionLevel = $Protection } }
        if ($DataverseUrl) { $properties.linkedEnvironmentMetadata = @{ instanceUrl = $DataverseUrl } }
        return @{ name = $Id; properties = $properties }
    }
    function New-ListAnswer {
        param([object[]]$Environments, [string]$Next)
        $answer = @{ value = @($Environments) }
        if ($Next) { $answer.nextLink = $Next }
        return New-TestResponse -Content ($answer | ConvertTo-Json -Depth 8 -Compress)
    }
    function Save-TestConfig {
        param([hashtable]$Access)
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        if ($Access) { $content.access = $Access }
        $path = Join-Path $TestDrive 'd365-project.json'
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
        return Get-D365ProjectConfig -Path $path
    }
    $adminRole = '11648597-926c-4cf3-9c36-bcebb0ba8dcc'   # Power Platform Administrator
}

Describe 'The "environmentAdmin" purpose' {
    It 'is a purpose that scripts read' {
        $config = Save-TestConfig -Access @{ environmentAdmin = 'service' }
        $config.Access['environmentAdmin'] | Should -Be @('service')
        $config.ExtraKeys | Should -Not -Contain 'access.environmentAdmin'
    }

    It 'finds a typo' {
        { Save-TestConfig -Access @{ enviromentAdmin = 'service' } } | Should -Throw -ExpectedMessage "*looks like a mistake for 'environmentAdmin'*"
    }
}

Describe 'Get-D365EnvironmentList' {
    BeforeEach {
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Save-TestConfig -Access @{ environmentAdmin = 'service'; data = 'personal' }
        $global:PowerPlatformRoles = New-RoleAnswer -TemplateIds $adminRole
        $global:PowerPlatformList = New-ListAnswer -Environments @(
            New-Environment -Id '00000000-0000-0000-0000-000000000003' -Name 'Contoso UAT' -Sku 'Sandbox'
            New-Environment -Id '00000000-0000-0000-0000-000000000010' -Name "Maker`ntest" -Sku 'Developer'
            New-Environment -Id '00000000-0000-0000-0000-000000000011' -Name 'Managed dev' -Sku 'Developer' -Protection 'Standard'
            New-Environment -Id '00000000-0000-0000-0000-000000000012' -Name 'Odd dev' -Sku 'Developer' -Protection 'Premium'
            New-Environment -Id '00000000-0000-0000-0000-000000000013' -Name 'Contoso PROD' -Sku 'Sandbox' -DataverseUrl 'https://contoso.crm.dynamics.com/'
        )
        Mock -ModuleName D365Skills Send-HttpRequest { throw "unexpected request to $Uri" }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:PowerPlatformRoles } -ParameterFilter { $Uri.AbsoluteUri -ceq $global:PowerPlatformRolesUri }
        Mock -ModuleName D365Skills Send-HttpRequest { $global:PowerPlatformList } -ParameterFilter { $Uri.AbsoluteUri -ceq $global:PowerPlatformListUri }
    }

    It 'reads the roles and then the list, with GET and the account for environmentAdmin only' {
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'ok'
        $result.ReadAs | Should -Be 'service (d365-service@contoso.com)'
        $result.Roles | Should -Be 'Power Platform Administrator'
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly -ParameterFilter {
            $Resource -ceq 'https://graph.microsoft.com' -and $SignIn.Alias -eq 'service' }
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 1 -Exactly -ParameterFilter {
            $Resource -ceq 'https://service.powerapps.com/' -and $SignIn.Alias -eq 'service' }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 2 -Exactly -ParameterFilter { $Method -eq 'GET' -and -not $Body }
    }

    It 'marks only an unmanaged developer environment as one that Microsoft suspends' {
        $result = Get-D365EnvironmentList -Config $config
        $result.Environments.Count | Should -Be 5
        $unmanaged = @($result.Environments | Where-Object Finding -like '*suspends*')
        $unmanaged.Count | Should -Be 1
        $unmanaged[0].Id | Should -Be '00000000-0000-0000-0000-000000000010'
        $unmanaged[0].Name | Should -Be 'Maker test'
        $unmanaged[0].Managed | Should -Be 'no'
        ($result.Environments | Where-Object Name -eq 'Managed dev').Finding | Should -BeNullOrEmpty
        $result.UnmanagedDeveloper | Should -Be 1
    }

    It 'says that an unknown protection level is unknown, and never guesses' {
        $odd = (Get-D365EnvironmentList -Config $config).Environments | Where-Object Name -eq 'Odd dev'
        $odd.Managed | Should -Be 'unknown (Premium)'
        $odd.Finding | Should -BeLike '*check it in the Power Platform admin center*'
    }

    It 'names the configured environment, and reports a type that differs from the configuration' {
        $environments = (Get-D365EnvironmentList -Config $config).Environments
        ($environments | Where-Object Name -eq 'Contoso UAT').ConfigName | Should -Be 'UAT'
        ($environments | Where-Object Name -eq 'Contoso UAT').Finding | Should -BeNullOrEmpty
        $prod = $environments | Where-Object Name -eq 'Contoso PROD'
        $prod.ConfigName | Should -Be 'PROD'
        $prod.Finding | Should -BeLike "*d365-project.json says production, and the Power Platform says Sandbox*"
        $prod.Finding | Should -Not -BeLike '*change*'
    }

    It 'reports <Sku> in the Power Platform for a <Type> entry: <Reported>' -ForEach @(
        @{ Sku = 'Default'; Type = 'production'; Reported = $false }
        @{ Sku = 'Default'; Type = 'non-production'; Reported = $false }
        @{ Sku = 'Production'; Type = 'production'; Reported = $false }
        @{ Sku = 'Production'; Type = 'non-production'; Reported = $true }
        @{ Sku = 'Sandbox'; Type = 'production'; Reported = $true }
        @{ Sku = 'Sandbox'; Type = 'non-production'; Reported = $false }
    ) {
        # The default environment of a tenant has its own type. It is neither a production nor a sandbox environment.
        $global:PowerPlatformList = New-ListAnswer -Environments @(
            New-Environment -Id '00000000-0000-0000-0000-000000000020' -Name 'Contoso (default)' -Sku $Sku -DataverseUrl 'https://contoso.crm.dynamics.com/'
        )
        ($config.Environments | Where-Object Name -EQ 'PROD').Type = $Type
        $result = Get-D365EnvironmentList -Config $config
        $result.Environments[0].ConfigName | Should -Be 'PROD'
        $result.Environments[0].Type | Should -Be $Sku
        $result.TypeDifferences | Should -Be ([int]$Reported)
        if ($Reported) { $result.Environments[0].Finding | Should -BeLike "*d365-project.json says $Type, and the Power Platform says $Sku*" }
        else { $result.Environments[0].Finding | Should -BeNullOrEmpty }
    }

    It 'is incomplete for an account without an administrator role' {
        $global:PowerPlatformRoles = New-RoleAnswer -TemplateIds '00000000-0000-0000-0000-000000000099'
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'incomplete'
        $result.Note | Should -BeLike '*only some environments*'
        $result.Environments.Count | Should -Be 5
    }

    It 'is incomplete when the roles cannot be read, and still shows the list' {
        $global:PowerPlatformRoles = New-TestResponse -StatusCode 403 -Content '{}'
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'incomplete'
        $result.Roles | Should -Be 'not read'
        $result.Note | Should -BeLike '*roles*not read*'
        $result.Environments.Count | Should -Be 5
    }

    It 'still lists the environments as incomplete when the token for Graph is refused' {
        Mock -ModuleName D365Skills Get-D365AccessToken {
            throw (New-D365Error -Status 'sign-in-required' -Message 'No usable sign-in.')
        } -ParameterFilter { $Resource -ceq 'https://graph.microsoft.com' }
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'incomplete'
        $result.Roles | Should -Be 'not read'
        $result.Environments.Count | Should -Be 5
    }

    It 'says ok for a real empty list from an administrator' {
        $global:PowerPlatformList = New-TestResponse -Content '{"value":[]}'
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'ok'
        $result.Environments.Count | Should -Be 0
        $result.UnmanagedDeveloper | Should -Be 0
    }

    It 'makes no guess for a type it does not know' {
        $global:PowerPlatformList = New-ListAnswer -Environments @(
            New-Environment -Id '00000000-0000-0000-0000-000000000003' -Name 'Contoso UAT' -Sku 'Teams'
            New-Environment -Id '00000000-0000-0000-0000-000000000030' -Name 'No type' -Sku '' -Protection '')
        $environments = (Get-D365EnvironmentList -Config $config).Environments
        ($environments | Where-Object Name -eq 'Contoso UAT').Finding | Should -BeNullOrEmpty
        ($environments | Where-Object Name -eq 'No type').Finding | Should -BeNullOrEmpty
        ($environments | Where-Object Name -eq 'No type').Managed | Should -Be 'unknown'
    }

    It 'shows no environments when the list fails: HTTP <Code>' -ForEach @(
        @{ Code = 403; Status = 'access-denied' }
        @{ Code = 401; Status = 'sign-in-required' }
    ) {
        $global:PowerPlatformList = New-TestResponse -StatusCode $Code -Content '{}'
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be $Status
        $result.Environments.Count | Should -Be 0
        $result.UnmanagedDeveloper | Should -Be 'not read'
    }

    It 'stops before any request when no account is set for environmentAdmin, without using another one' {
        $config = Save-TestConfig -Access @{ data = 'personal'; azureDevOps = 'guest' }
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'not-configured'
        $result.Note | Should -BeLike '*access.environmentAdmin*'
        Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 0 -Exactly
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'reports a refused token for the list' {
        Mock -ModuleName D365Skills Get-D365AccessToken {
            throw (New-D365Error -Status 'sign-in-required' -Message 'No usable sign-in.')
        } -ParameterFilter { $Resource -ceq 'https://service.powerapps.com/' }
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'sign-in-required'
        $result.Environments.Count | Should -Be 0
    }

    It 'reads the next page' {
        $next = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01&$skiptoken=abc'
        $global:PowerPlatformList = New-ListAnswer -Environments @(New-Environment -Id '00000000-0000-0000-0000-000000000020' -Name 'One' -Sku 'Sandbox') -Next $next
        $global:PowerPlatformPage2 = New-ListAnswer -Environments @(New-Environment -Id '00000000-0000-0000-0000-000000000021' -Name 'Two' -Sku 'Developer')
        Mock -ModuleName D365Skills Send-HttpRequest { $global:PowerPlatformPage2 } -ParameterFilter { $Uri.Query -like '*skiptoken=abc' }
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'ok'
        $result.Environments.Count | Should -Be 2
        $result.UnmanagedDeveloper | Should -Be 1
    }

    It 'never follows a next link to <Case>' -ForEach @(
        @{ Case = 'another host'; Next = 'https://evil.example.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?x=1' }
        @{ Case = 'another path'; Next = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/other?x=1' }
        @{ Case = 'http'; Next = 'http://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?x=1' }
    ) {
        $global:PowerPlatformList = New-ListAnswer -Environments @(New-Environment -Id '00000000-0000-0000-0000-000000000020' -Name 'One' -Sku 'Sandbox') -Next $Next
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'incomplete'
        $result.Note | Should -BeLike '*was not followed*'
        $result.Environments.Count | Should -Be 1
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 2 -Exactly
    }

    It 'never shows an answer without a list as "no environments"' {
        $global:PowerPlatformList = New-TestResponse -Content '{"error":"x"}'
        $result = Get-D365EnvironmentList -Config $config
        $result.Status | Should -Be 'failed'
        $result.Environments.Count | Should -Be 0
    }
}

Describe 'Get-D365Environment.ps1' {
    It 'shows why nothing was read, without sending anything' {
        $folder = Join-Path $TestDrive 'project'
        $null = New-Item -ItemType Directory -Path $folder -Force
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $content.access.Remove('environmentAdmin')
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
        $output = @(& (Join-Path $scriptsFolder 'Get-D365Environment.ps1') -ProjectFolder $folder)
        $output.Count | Should -Be 1
        $output[0].Status | Should -Be 'not-configured'
        $output[0].Environments | Should -Be 'not read'
    }
}
