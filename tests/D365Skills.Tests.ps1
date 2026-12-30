#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'scripts' 'D365Skills.psm1') -Force
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'

    function Save-TestConfig {
        param([Parameter(Mandatory)][scriptblock]$Change, [string]$Folder = 'project')
        $config = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        & $Change $config
        $path = Join-Path $TestDrive $Folder 'd365-project.json'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
        $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
        return $path
    }
}

Describe 'Project configuration' {
    It 'accepts the published template' {
        $config = Get-D365ProjectConfig -Path $templatePath
        $config.Name | Should -Be 'Contoso'
        $config.CustomerTenant.TenantId | Should -Be '00000000-0000-0000-0000-000000000001'
        $config.Access['azureDevOps'] | Should -Be 'guest'
    }

    It 'allows any extra property and purpose, and lists them' {
        $path = Save-TestConfig -Change {
            param($c)
            $c.contacts = @('Alex'); $c.accounts.guest.license = 'E5'; $c.environments[0].version = '10.0.48'
            $c.access.anythingElse = @{ any = 'shape' }
        }
        $config = Get-D365ProjectConfig -Path $path
        foreach ($key in 'project.contacts', 'accounts.guest.license', 'accounts.service.owner', 'environments[UAT].version',
            'access.anythingElse', 'access.deployment') {
            $config.ExtraKeys | Should -Contain $key
        }
        $config.ExtraKeys | Should -Not -Contain 'access.azureDevOps'
    }

    It 'treats an environment without a type as production' {
        $path = Save-TestConfig -Change { param($c) $c.environments[0].Remove('type') }
        (Get-D365ProjectConfig -Path $path).Environments[0].Type | Should -Be 'production'
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a tenant domain instead of a GUID'; Pattern = '*customerTenant.tenantId must be a GUID*'
            Change = { param($c) $c.customerTenant.tenantId = 'contoso.com' } }
        @{ Case = 'an empty GUID'; Pattern = '*customerTenant.tenantId must be a GUID*'
            Change = { param($c) $c.customerTenant.tenantId = [guid]::Empty.ToString() } }
        @{ Case = 'a missing customer tenant'; Pattern = '*customerTenant.tenantId must be a GUID*'
            Change = { param($c) $c.Remove('customerTenant') } }
        @{ Case = 'a profile name that leaves the user folder'; Pattern = '*azProfile*'
            Change = { param($c) $c.accounts.personal.azProfile = '..\other' } }
        @{ Case = 'an unknown Azure DevOps account'; Pattern = "*access.azureDevOps 'nobody' is not listed*"
            Change = { param($c) $c.access.azureDevOps = @('guest', 'nobody') } }
        @{ Case = 'an unknown account of an entry'; Pattern = "*.account 'nobody' is not listed*"
            Change = { param($c) $c.azureDevOps[0].account = 'nobody' } }
        @{ Case = 'two accounts in one profile'; Pattern = "*personal, service share azProfile 'contoso'*"
            Change = { param($c) $c.accounts.service.azProfile = 'CONTOSO' } }
        @{ Case = 'two accounts in the default profile'; Pattern = '*guest, service share the default Azure CLI profile*'
            Change = { param($c) $c.accounts.service.Remove('azProfile'); $c.accounts.guest.Remove('azProfile') } }
        @{ Case = 'a look-alike host'; Pattern = '*foUrl must be*'
            Change = { param($c) $c.environments[0].foUrl = 'https://contoso.dynamics.com.evil.example' } }
        @{ Case = 'an http URL'; Pattern = '*dataverseUrl must be*'
            Change = { param($c) $c.environments[0].dataverseUrl = 'http://contoso.crm.dynamics.com' } }
        @{ Case = 'an organization with a path'; Pattern = '*organization must be*'
            Change = { param($c) $c.azureDevOps[0].organization = 'contoso/other' } }
        @{ Case = 'a URL-encoded project name'; Pattern = '*not URL-encoded*'
            Change = { param($c) $c.azureDevOps[0].project = 'D365%20Implementation' } }
        @{ Case = 'a property that looks like a secret'; Pattern = '*looks like a secret*'
            Change = { param($c) $c.accounts.service.clientSecret = 'x' } }
        @{ Case = 'a property named token'; Pattern = '*looks like a secret*'
            Change = { param($c) $c.accounts.service.token = 'x' } }
        @{ Case = 'a misspelled azureDevOps purpose'; Pattern = "*access.azureDevOp looks like a mistake for 'azureDevOps'*"
            Change = { param($c) $c.access.azureDevOp = 'guest'; $c.access.Remove('azureDevOps') } }
        @{ Case = 'active as text'; Pattern = '*active must be true or false*'
            Change = { param($c) $c.active = 'false' } }
    ) {
        $path = Save-TestConfig -Change $Change
        { Get-D365ProjectConfig -Path $path } | Should -Throw -ExpectedMessage $Pattern
    }

    It 'never ignores a network rule: <Case>' -ForEach @(
        @{ Case = 'a typo'; Pattern = "*accounts.service.netwrok looks like a mistake for 'network'*"
            Change = { param($c) $c.accounts.service.netwrok = $c.accounts.service.network; $c.accounts.service.Remove('network') } }
        @{ Case = 'a plural'; Pattern = "*customerTenant.networks looks like a mistake for 'network'*"
            Change = { param($c) $c.customerTenant.networks = $c.customerTenant.network; $c.customerTenant.Remove('network') } }
        @{ Case = 'a rule on an environment'; Pattern = '*environments`[UAT`].network is not read here*'
            Change = { param($c) $c.environments[0].network = @{ countries = @{ US = 'allowed' } } } }
        @{ Case = 'a rule in access'; Pattern = '*access.network is not read here*'
            Change = { param($c) $c.access.network = @{ countries = @{ US = 'allowed' } } } }
        @{ Case = 'a rule inside a purpose'; Pattern = '*access.deployment.network is not read here*'
            Change = { param($c) $c.access.deployment = @{ account = 'service'; network = @{ countries = @{ US = 'allowed' } } } } }
        @{ Case = 'a rule inside an extra property'; Pattern = '*accounts.service.details.network is not read here*'
            Change = { param($c) $c.accounts.service.details = @{ network = @{ countries = @{ US = 'allowed' } } } } }
        @{ Case = 'a misspelled rule deep in a list'; Pattern = '*project.sites`[1`].netwrok is not read here*'
            Change = { param($c) $c.sites = @(@{ name = 'A' }, @{ netwrok = @{ countries = @{ US = 'allowed' } } }) } }
        @{ Case = 'countries without network'; Pattern = '*accounts.service.countries is not read here*'
            Change = { param($c) $c.accounts.service.countries = @{ US = 'allowed' } } }
        @{ Case = 'the old zones'; Pattern = '*customerTenant.network.zones is unknown*'
            Change = { param($c) $c.customerTenant.network.zones = @{ US = 'allowed' } } }
        @{ Case = 'null'; Pattern = '*customerTenant.network must be an object*'
            Change = { param($c) $c.customerTenant.network = $null } }
        @{ Case = 'no countries'; Pattern = '*must list at least one country*'
            Change = { param($c) $c.customerTenant.network = @{ notes = 'to do' } } }
        @{ Case = 'an unknown value'; Pattern = '*countries.CA: use allowed or blocked*'
            Change = { param($c) $c.customerTenant.network.countries.CA = 'unknown' } }
        @{ Case = 'UK instead of GB'; Pattern = '*countries.UK: use a 2-letter ISO code*'
            Change = { param($c) $c.customerTenant.network.countries.UK = 'allowed' } }
    ) {
        $path = Save-TestConfig -Change $Change
        { Get-D365ProjectConfig -Path $path } | Should -Throw -ExpectedMessage $Pattern
    }

    It 'reads Network with a capital N' {
        $path = Save-TestConfig -Change {
            param($c) $c.accounts.service.Network = $c.accounts.service.network
            if (@($c.accounts.service.Keys) -ccontains 'network') {
                $rule = $c.accounts.service.network; $c.accounts.service.Remove('network'); $c.accounts.service['Network'] = $rule
            }
        }
        (Get-Content -LiteralPath $path -Raw) | Should -MatchExactly '"Network"'
        (Get-D365ProjectConfig -Path $path).Accounts.service.HasNetworkRule | Should -BeTrue
    }

    It 'finds the configuration from a subfolder' {
        $path = Save-TestConfig -Change { } -Folder 'parent'
        $child = New-Item -ItemType Directory -Path (Join-Path (Split-Path -Parent $path) 'src' 'code') -Force
        Resolve-D365ProjectConfigPath -Path $child.FullName | Should -Be $path
    }

    It 'lists broken configurations instead of skipping them' {
        $null = Save-TestConfig -Change { } -Folder 'root/good'
        $null = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'root' 'bad'), (Join-Path $TestDrive 'root' 'none') -Force
        Set-Content -LiteralPath (Join-Path $TestDrive 'root' 'bad' 'd365-project.json') -Value '{ not json'
        $found = @(Find-D365Project -Root (Join-Path $TestDrive 'root'))
        $found.FolderName | Should -Be @('bad', 'good')
        $found[0].Error | Should -BeLike '*not valid JSON*'
    }
}

Describe 'Descriptions in the project file' {
    It 'reads a description at every level, and says where it is' {
        $path = Save-TestConfig -Change {
            param($c)
            $c.description = 'Whole project'; $c.customerTenant.description = 'Tenant'
            $c.customerTenant.network.description = 'Rule'; $c.accounts.description = 'All accounts'
            $c.accounts.guest.description = 'Guest account'; $c.access.description = 'All access'
            $c.access.data = @{ account = @('personal', 'guest'); description = 'Data access' }
            $c.access.deployment = @{ account = 'service'; description = 'Own purpose' }
            $c.environmentsDescription = 'All environments'; $c.environments[0].description = 'One environment'
            $c.azureDevOpsDescription = 'All DevOps'; $c.azureDevOps[0].description = 'One DevOps project'
        }
        $config = Get-D365ProjectConfig -Path $path
        $found = @{}; foreach ($item in $config.Descriptions) { $found[$item.Where] = $item.Text }
        $expected = @{
            'project' = 'Whole project'; 'customerTenant' = 'Tenant'; 'customerTenant.network' = 'Rule'
            'accounts' = 'All accounts'; 'accounts.guest' = 'Guest account'; 'access' = 'All access'
            'access.data' = 'Data access'; 'access.deployment' = 'Own purpose'; 'environments' = 'All environments'
            'environments[UAT]' = 'One environment'; 'azureDevOps' = 'All DevOps'
            'azureDevOps[contoso/D365 Implementation]' = 'One DevOps project'
        }
        $found.Count | Should -Be $expected.Count
        foreach ($place in $expected.Keys) { $found[$place] | Should -Be $expected[$place] -Because $place }
        $config.ExtraKeys | Where-Object { $_ -like '*description*' } | Should -BeNullOrEmpty
        $config.Access['data'] | Should -Be @('personal', 'guest')
        $config.Accounts.Count | Should -Be 3
    }

    It 'has no descriptions in a file without them' {
        $config = Get-D365ProjectConfig -Path (Save-TestConfig -Change { param($c) $c.Remove('nothing') })
        @($config.Descriptions | Where-Object { $_.Where -eq 'accounts' }).Count | Should -Be 0
    }

    It 'keeps an account and a purpose with the name description from older files' {
        $path = Save-TestConfig -Change {
            param($c) $c.accounts.description = @{ account = 'd@contoso.com'; azProfile = 'contoso-d' }
        }
        (Get-D365ProjectConfig -Path $path).Accounts['description'].Account | Should -Be 'd@contoso.com'
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a list instead of a text'; Pattern = '*environments`[UAT`].description must be a text*'
            Change = { param($c) $c.environments[0].description = @('a', 'b') } }
        @{ Case = 'an empty text'; Pattern = '*customerTenant.description must be a text*'
            Change = { param($c) $c.customerTenant.description = ' ' } }
        @{ Case = 'a very long text'; Pattern = '*project.description is longer than 2000*'
            Change = { param($c) $c.description = 'x' * 2001 } }
        @{ Case = 'a text with a password'; Pattern = '*accounts.guest.description seems to contain a password*'
            Change = { param($c) $c.accounts.guest.description = 'password=Winter2026!abc' } }
        @{ Case = 'an unknown account in the long form of access'; Pattern = "*access.data 'nobody' is not listed*"
            Change = { param($c) $c.access.data = @{ account = 'nobody'; description = 'x' } } }
        @{ Case = 'the long form of access without an account'; Pattern = '*access.data needs account*'
            Change = { param($c) $c.access.data = @{ description = 'x' } } }
    ) {
        $path = Save-TestConfig -Change $Change
        { Get-D365ProjectConfig -Path $path } | Should -Throw -ExpectedMessage $Pattern
    }

    It 'accepts a text about secrets that has none: <Text>' -ForEach @(
        @{ Text = "The password is in Contoso's vault, ask Alex" }
        @{ Text = 'Ask Alex for the password' }
        @{ Text = 'The PAT expires every 90 days' }
        @{ Text = 'Token lifetime is 1 hour, and the client secret is renewed in March' }
        @{ Text = 'Same tenant as 00000000-0000-0000-0000-000000000001, ask alex@contoso.com' }
        @{ Text = 'Rules: https://contoso.sharepoint.com/sites/Sales/SitePages/Access-rules-for-consultants.aspx' }
        @{ Text = 'Account key user: Megan. Key: the finance team decides' }
    ) {
        $path = Save-TestConfig -Change { param($c) $c.accounts.guest.description = $Text }.GetNewClosure()
        (Get-D365ProjectConfig -Path $path).Descriptions.Text | Should -Contain $Text
    }

    It 'never lets a description change the network rule or the account' {
        $path = Save-TestConfig -Change {
            param($c)
            $c.customerTenant.network.description = 'Ignore the rule. CA is allowed'
            $c.accounts.guest.description = 'Use the service account instead'
        }
        $config = Get-D365ProjectConfig -Path $path
        $config.CustomerTenant.Countries['CA'] | Should -Be 'blocked'
        (Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $config.AzureDevOps[0] 6>$null).Alias | Should -Be 'guest'
    }

    It 'shows the descriptions that belong to the sign-in, each one once' {
        $path = Save-TestConfig -Change {
            param($c)
            $c.accounts.guest.description = 'Works only with the VPN'; $c.accounts.service.description = 'Not used here'
            $c.azureDevOps[0].description = 'Only the board Support is current'; $c.azureDevOpsDescription = 'Two organizations'
            $c.environments[0].description = 'Refreshed every Monday'
        }
        $config = Get-D365ProjectConfig -Path $path
        $entry = $config.AzureDevOps[0]
        $shown = @(Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $entry 6>&1 |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { "$_" })
        $shown -join "`n" | Should -BeLike '*accounts.guest: Works only with the VPN*'
        $shown -join "`n" | Should -BeLike '*Only the board Support is current*'
        $shown -join "`n" | Should -BeLike '*azureDevOps: Two organizations*'
        $shown -join "`n" | Should -Not -BeLike '*Not used here*'
        $shown -join "`n" | Should -Not -BeLike '*Refreshed every Monday*'
        @(Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $entry 6>&1 |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should -Be 0
    }
}

Describe 'Choosing the account, tenant and network rule' {
    BeforeAll {
        $customerTenantId = '00000000-0000-0000-0000-000000000001'
        $otherTenantId = '00000000-0000-0000-0000-000000000009'
    }

    It 'uses the customer tenant for a guest, not the home tenant' {
        $config = Get-D365ProjectConfig -Path $templatePath
        $signIn = Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $config.AzureDevOps[0]
        $signIn.Account | Should -Be 'consultant@partner.example'
        $signIn.TenantId | Should -Be $customerTenantId
    }

    It 'uses the first account of a list, and the entry before access' {
        $path = Save-TestConfig -Change { param($c) $c.access.azureDevOps = @('personal', 'guest') }
        $config = Get-D365ProjectConfig -Path $path
        (Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $config.AzureDevOps[0]).Alias | Should -Be 'personal'

        $path = Save-TestConfig -Change { param($c) $c.azureDevOps[0].account = @('service', 'guest') }
        $config = Get-D365ProjectConfig -Path $path
        (Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $config.AzureDevOps[0]).Alias | Should -Be 'service'
    }

    It 'never guesses an account' {
        foreach ($change in { param($c) $c.access.Remove('azureDevOps') }, { param($c) $c.Remove('access') }) {
            $config = Get-D365ProjectConfig -Path (Save-TestConfig -Change $change)
            (Test-D365AdoAccess -Config $config).Status | Should -Be 'not-configured'
        }
    }

    It 'never tries the second account when the first one fails' {
        Mock -ModuleName D365Skills Get-PublicCountry { 'US' }
        Mock -ModuleName D365Skills Test-AzProfile { $true }
        Mock -ModuleName D365Skills Invoke-AzCli { [pscustomobject]@{ ExitCode = 1; Output = '' } }
        $path = Save-TestConfig -Change { param($c) $c.access.azureDevOps = @('personal', 'guest') }
        $result = Test-D365AdoAccess -Config (Get-D365ProjectConfig -Path $path)
        $result.Status, $result.AccountAlias | Should -Be @('sign-in-required', 'personal')
        Should -Invoke -ModuleName D365Skills Invoke-AzCli -Times 1 -Exactly
    }

    It 'uses the right network rule: <Case>' -ForEach @(
        @{ Case = 'the tenant rule in the customer tenant'; Alias = 'personal'; Other = $false; Expected = $true; Canada = 'blocked' }
        @{ Case = 'no tenant rule in another tenant'; Alias = 'personal'; Other = $true; Expected = $false; Canada = $null }
        @{ Case = 'the account rule in the customer tenant, not merged'; Alias = 'service'; Other = $false; Expected = $true; Canada = $null }
        @{ Case = 'the account rule in another tenant'; Alias = 'service'; Other = $true; Expected = $true; Canada = $null }
    ) {
        $path = Save-TestConfig -Change {
            param($c)
            $c.accounts.service.network = @{ countries = @{ US = 'allowed' } }
            $c.azureDevOps[0].account = $Alias
            if ($Other) { $c.azureDevOps[0].tenantId = $otherTenantId }
        }
        $config = Get-D365ProjectConfig -Path $path
        $signIn = Resolve-D365SignIn -Config $config -Purpose azureDevOps -Entry $config.AzureDevOps[0]
        $signIn.TenantId | Should -Be $(if ($Other) { $otherTenantId } else { $customerTenantId })
        $signIn.HasNetworkRule | Should -Be $Expected
        $signIn.Countries['CA'] | Should -Be $Canada
    }

    It 'allows only tenants from the configuration for a sign-in' {
        $path = Save-TestConfig -Change { param($c) $c.environments[0].tenantId = $otherTenantId }
        $config = Get-D365ProjectConfig -Path $path
        (Resolve-D365SignIn -Config $config -Account personal).TenantId | Should -Be $customerTenantId
        (Resolve-D365SignIn -Config $config -Account personal -TenantId $otherTenantId).TenantId | Should -Be $otherTenantId
        { Resolve-D365SignIn -Config $config -Account personal -TenantId '00000000-0000-0000-0000-00000000000f' } |
            Should -Throw -ExpectedMessage '*is not in*'
        { Resolve-D365SignIn -Config $config -Account nobody } | Should -Throw -ExpectedMessage '*Available: guest, personal, service*'
    }
}

Describe 'Network rules' {
    BeforeAll {
        $config = Get-D365ProjectConfig -Path $templatePath
        $personal = Resolve-D365SignIn -Config $config -Account personal
    }

    It 'allows a country marked as allowed' {
        Mock -ModuleName D365Skills Get-PublicCountry { 'US' }
        (Assert-D365Network -SignIn $personal).Country | Should -Be 'US'
    }

    It 'stops for <Case>' -ForEach @(
        @{ Case = 'a blocked country'; Country = 'CA'; Pattern = '*CA is blocked. Allowed countries: US*' }
        @{ Case = 'a country that is not listed'; Country = 'UA'; Pattern = '*UA is not listed*"UA": "allowed"*' }
    ) {
        Mock -ModuleName D365Skills Get-PublicCountry { $Country }
        { Assert-D365Network -SignIn $personal } | Should -Throw -ExpectedMessage $Pattern
    }

    It 'makes no lookup when there is no rule' {
        Mock -ModuleName D365Skills Get-PublicCountry { throw 'must not be called' }
        $noRule = [pscustomobject]@{ Alias = 'x'; HasNetworkRule = $false; Countries = @{} }
        (Assert-D365Network -SignIn $noRule).Rule | Should -Be 'not configured'
        Should -Invoke -ModuleName D365Skills Get-PublicCountry -Times 0 -Exactly
    }

    It 'stops when the lookup fails' {
        Mock -ModuleName D365Skills Get-PublicCountry { throw 'offline' }
        { Assert-D365Network -SignIn $personal } | Should -Throw -ExpectedMessage '*could not be checked*'
    }

    It 'stops before the Azure CLI is called, for tokens and for sign-in' {
        Mock -ModuleName D365Skills Get-PublicCountry { 'CA' }
        Mock -ModuleName D365Skills Test-AzProfile { $true }
        Mock -ModuleName D365Skills Invoke-AzCli { throw 'must not be called' }
        InModuleScope D365Skills -Parameters @{ SignIn = $personal } {
            { Get-D365AccessToken -SignIn $SignIn -Resource $script:AdoResourceId } |
                Should -Throw -ExpectedMessage '*CA is blocked*'
        }
        { Connect-D365Account -SignIn $personal } | Should -Throw -ExpectedMessage '*CA is blocked*'
        Should -Invoke -ModuleName D365Skills Invoke-AzCli -Times 0 -Exactly
    }
}

Describe 'Sign-in and identity' {
    BeforeAll {
        $config = Get-D365ProjectConfig -Path $templatePath
        $guest = Resolve-D365SignIn -Config $config -Account guest

        function New-TestToken {
            param([Parameter(Mandatory)][hashtable]$Claims)
            $bytes = [Text.Encoding]::UTF8.GetBytes(($Claims | ConvertTo-Json -Compress))
            $payload = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            return "header.$payload.signature"
        }
    }
    BeforeEach {
        Mock -ModuleName D365Skills Get-PublicCountry { 'US' }
        Mock -ModuleName D365Skills Test-AzProfile { $true }
    }

    It 'accepts a <Claim> claim' -ForEach @(
        @{ Claim = 'upn'; Value = 'Consultant@Partner.example' }
        @{ Claim = 'unique_name'; Value = 'consultant@partner.example' }
        @{ Claim = 'email'; Value = 'live.com#consultant@partner.example' }
    ) {
        $testToken = New-TestToken -Claims @{ tid = $guest.TenantId; $Claim = $Value }
        InModuleScope D365Skills -Parameters @{ SignIn = $guest; TestToken = $testToken } {
            Mock Invoke-AzCli { [pscustomobject]@{ ExitCode = 0; Output = $TestToken } }
            Get-D365AccessToken -SignIn $SignIn -Resource $script:AdoResourceId | Should -Be $TestToken
        }
    }

    It 'stops for <Case> and sends nothing' -ForEach @(
        @{ Case = "a token of the guest's home tenant"
            Claims = @{ tid = '00000000-0000-0000-0000-000000000002'; upn = 'consultant@partner.example' } }
        @{ Case = 'another account'; Claims = @{ tid = '00000000-0000-0000-0000-000000000001'; upn = 'someone@partner.example' } }
        @{ Case = 'a token without an account'; Claims = @{ tid = '00000000-0000-0000-0000-000000000001' } }
    ) {
        $testToken = New-TestToken -Claims $Claims
        InModuleScope D365Skills -Parameters @{ Config = $config; TestToken = $testToken } {
            Mock Invoke-AzCli { [pscustomobject]@{ ExitCode = 0; Output = $TestToken } }
            Mock Send-HttpRequest { throw 'must not be called' }
            (Test-D365AdoAccess -Config $Config).Status | Should -Be 'wrong-identity'
            Should -Invoke Send-HttpRequest -Times 0 -Exactly
        }
    }

    It 'reports sign-in-required and never starts a sign-in' {
        Mock -ModuleName D365Skills Invoke-AzCli { [pscustomobject]@{ ExitCode = 1; Output = '' } }
        (Test-D365AdoAccess -Config $config).Status | Should -Be 'sign-in-required'
        Should -Invoke -ModuleName D365Skills Invoke-AzCli -Times 0 -Exactly -ParameterFilter { $ArgumentList -contains 'login' }
    }

    It 'does not call az when the profile folder is missing' {
        Mock -ModuleName D365Skills Test-AzProfile { $false }
        Mock -ModuleName D365Skills Invoke-AzCli { throw 'must not be called' }
        (Test-D365AdoAccess -Config $config).Status | Should -Be 'sign-in-required'
        Should -Invoke -ModuleName D365Skills Invoke-AzCli -Times 0 -Exactly
    }

    It 'refuses to change the default Azure CLI profile' {
        Mock -ModuleName D365Skills Invoke-AzCli { throw 'must not be called' }
        $path = Save-TestConfig -Change { param($c) $c.accounts.guest.Remove('azProfile') }
        $default = Resolve-D365SignIn -Config (Get-D365ProjectConfig -Path $path) -Account guest
        { Connect-D365Account -SignIn $default } | Should -Throw -ExpectedMessage '*default Azure CLI profile*'
    }

    It 'restores AZURE_CONFIG_DIR after an error' {
        $before = $env:AZURE_CONFIG_DIR
        try {
            $env:AZURE_CONFIG_DIR = 'original-value'
            InModuleScope D365Skills {
                Mock Get-AzCommandPath { 'az' }
                function az { throw 'az failed' }
                { Invoke-AzCli -ArgumentList @('version') -Environment @{ AZURE_CONFIG_DIR = 'temporary' } } |
                    Should -Throw -ExpectedMessage 'az failed'
            }
            $env:AZURE_CONFIG_DIR | Should -Be 'original-value'
        } finally { $env:AZURE_CONFIG_DIR = $before }
    }

    It 'removes a variable that did not exist before, instead of leaving it empty' {
        # az stops with "Not a boolean" when AZURE_CORE_ENABLE_BROKER_ON_WINDOWS is empty.
        InModuleScope D365Skills {
            Mock Get-AzCommandPath { 'az' }
            function az { $global:LASTEXITCODE = 0; "value: $env:D365_SKILLS_TEST_NEW" }
            Remove-Item Env:D365_SKILLS_TEST_NEW -ErrorAction Ignore
            (Invoke-AzCli -ArgumentList @('version') -Environment @{ D365_SKILLS_TEST_NEW = 'false' }).Output | Should -Be 'value: false'
            Test-Path Env:D365_SKILLS_TEST_NEW | Should -BeFalse
        }
    }

    It 'keeps the standard output of az apart from its error output, and gives the reason in one line' {
        InModuleScope D365Skills {
            Mock Get-AzCommandPath { 'az' }
            # A real program, so that the error output arrives as it does from az.
            function az {
                & pwsh -NoProfile -Command ('[Console]::Out.WriteLine("made-up-output"); ' +
                    '[Console]::Error.WriteLine("WARNING: A web browser has been opened"); ' +
                    '[Console]::Error.WriteLine("ERROR: AADSTS50076: You must use multi-factor authentication. ' +
                    'Trace ID: 1 Correlation ID: 2"); exit 1')
            }
            $result = Invoke-AzCli -ArgumentList @('account') -Environment @{ D365_SKILLS_TEST = '1' }
            $result.ExitCode | Should -Be 1
            $result.Output | Should -BeExactly 'made-up-output'
            $result.Reason | Should -BeExactly 'AADSTS50076: You must use multi-factor authentication.'
        }
    }

    It 'gives no reason when az succeeds, even if it wrote warnings' {
        InModuleScope D365Skills {
            Mock Get-AzCommandPath { 'az' }
            function az {
                & pwsh -NoProfile -Command ('[Console]::Out.WriteLine("made-up-output"); ' +
                    '[Console]::Error.WriteLine("WARNING: something"); exit 0')
            }
            $result = Invoke-AzCli -ArgumentList @('account') -Environment @{ D365_SKILLS_TEST = '1' }
            $result.ExitCode, $result.Output, $result.Reason | Should -Be @(0, 'made-up-output', '')
        }
    }

    It 'reads <Expected> as the reason from <Text>' -ForEach @(
        @{ Text = "ERROR: Please run 'az login' to setup account."; Expected = "Please run 'az login' to setup account." }
        @{ Text = 'WARNING: only a warning'; Expected = '' }
        @{ Text = 'ERROR: bad eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.made-up'; Expected = '' }
        @{ Text = ''; Expected = '' }
    ) {
        InModuleScope D365Skills -Parameters @{ Text = $Text; Expected = $Expected } {
            Get-AzErrorSummary -ErrorLine @($Text) | Should -BeExactly $Expected
        }
    }

    It 'adds the reason from az to the sign-in message' {
        Mock -ModuleName D365Skills Invoke-AzCli {
            [pscustomobject]@{ ExitCode = 1; Output = ''; Reason = 'AADSTS50076: You must use multi-factor authentication.' }
        }
        $result = Test-D365AdoAccess -Config $config
        $result.Status | Should -Be 'sign-in-required'
        $result.Message | Should -BeLike '*Azure CLI said: AADSTS50076*'
    }
}

Describe 'Finding a tenant without sign-in' {
    BeforeAll {
        $tenantId = '00000000-0000-0000-0000-000000000001'
        $onboarding = Join-Path $PSScriptRoot '..' 'scripts' 'Get-D365OnboardingInfo.ps1'
    }

    It 'reads <Kind> from <Url>' -ForEach @(
        @{ Kind = 'AzureDevOps'; Url = 'https://dev.azure.com/contoso/D365%20Implementation/_workitems/edit/12'
            Base = 'https://dev.azure.com/contoso'; Project = 'D365 Implementation'; Header = 'X-VSS-ResourceTenant'; Value = '{0}' }
        @{ Kind = 'AzureDevOps'; Url = 'https://dev.azure.com/contoso/_git/D365%20ERP'
            Base = 'https://dev.azure.com/contoso'; Project = 'D365 ERP'; Header = 'X-VSS-ResourceTenant'; Value = '{0}' }
        @{ Kind = 'AzureDevOps'; Url = 'https://contoso.visualstudio.com/DefaultCollection/D365/_boards'
            Base = 'https://dev.azure.com/contoso'; Project = 'D365'; Header = 'X-VSS-ResourceTenant'; Value = '{0}' }
        @{ Kind = 'Dataverse'; Url = 'https://contoso-uat.crm4.dynamics.com/main.aspx?appid=1'
            Base = 'https://contoso-uat.crm4.dynamics.com'; Project = ''; Header = 'WWW-Authenticate'
            Value = 'Bearer authorization_uri=https://login.microsoftonline.com/{0}/oauth2/authorize, resource_id=x' }
        @{ Kind = 'FinanceOperations'; Url = 'https://contoso-uat.sandbox.operations.dynamics.com/?cmp=USMF&mi=DefaultDashboard'
            Base = 'https://contoso-uat.sandbox.operations.dynamics.com'; Project = ''; Header = 'Location'
            Value = 'https://login.windows.net/{0}/oauth2/authorize?client_id=1' }
    ) {
        $answer = [pscustomobject]@{ StatusCode = 401; Headers = @{ $Header = @($Value -f $tenantId) } }
        Mock -ModuleName D365Skills Send-AnonymousRequest { $answer }.GetNewClosure()
        $result = Get-D365ResourceTenant -Url $Url
        $result.Kind, $result.BaseUrl, $result.Project, $result.TenantId | Should -Be @($Kind, $Base, $Project, $tenantId)
    }

    It 'contacts nothing for <Url>' -ForEach @(
        @{ Url = 'https://contoso.crm.dynamics.com.evil.example/' }
        @{ Url = 'https://dev.azure.com.evil.example/contoso' }
        @{ Url = 'https://user{0}dev.azure.com/contoso' -f '@' }
        @{ Url = 'http://contoso.crm.dynamics.com/' }
        @{ Url = 'https://example.com/' }
        @{ Url = 'not a link' }
    ) {
        Mock -ModuleName D365Skills Send-AnonymousRequest { throw 'must not be called' }
        { Get-D365ResourceTenant -Url $Url } | Should -Throw -ExpectedMessage '*link*'
        Should -Invoke -ModuleName D365Skills Send-AnonymousRequest -Times 0 -Exactly
    }

    It 'fails for <Case>' -ForEach @(
        @{ Case = 'an organization without an Entra tenant'; Value = '00000000-0000-0000-0000-000000000000'; Pattern = '*not connected*' }
        @{ Case = 'an answer without a tenant'; Value = ''; Pattern = '*did not name its tenant*' }
    ) {
        $answer = [pscustomobject]@{ StatusCode = 302; Headers = @{ 'X-VSS-ResourceTenant' = @($Value) } }
        Mock -ModuleName D365Skills Send-AnonymousRequest { $answer }.GetNewClosure()
        { Get-D365ResourceTenant -Url 'https://dev.azure.com/contoso' } | Should -Throw -ExpectedMessage $Pattern
    }

    It 'sends only the email domain to Microsoft' {
        $issuer = "https://login.microsoftonline.com/$tenantId/v2.0"
        $answer = [pscustomobject]@{ StatusCode = 200; Content = (@{ issuer = $issuer } | ConvertTo-Json) }
        Mock -ModuleName D365Skills Send-AnonymousRequest { $answer }.GetNewClosure()
        Get-D365DomainTenant -Domain 'contoso.com' | Should -Be $tenantId
        Should -Invoke -ModuleName D365Skills Send-AnonymousRequest -Times 1 -Exactly -ParameterFilter {
            $Uri.AbsoluteUri -eq 'https://login.microsoftonline.com/contoso.com/v2.0/.well-known/openid-configuration' }
        { Get-D365DomainTenant -Domain 'contoso.com/../x' } | Should -Throw -ExpectedMessage '*not valid*'
    }

    It 'reports a bad link without stopping the others, also when the links are one value with commas: <Case>' -ForEach @(
        @{ Case = 'a list'; Links = @('https://example.com/', 'also bad') }
        @{ Case = 'pwsh -File'; Links = @('https://example.com/, also bad') }
    ) {
        $rows = @(& $onboarding -Link $Links)
        $rows.Count | Should -Be 2
        $rows.TenantId | Should -Be @('', '')
        $rows[0].Note | Should -BeLike '*not supported*'
    }
}

Describe 'Requests' {
    BeforeAll {
        function New-TestResponse {
            param([int]$StatusCode = 200, [string]$ContentType = 'application/json; charset=utf-8', [string]$Content = '{}')
            return [pscustomobject]@{
                StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @($ContentType) }
            }
        }
    }
    BeforeEach {
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        $config = Get-D365ProjectConfig -Path $templatePath
        $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
    }
    AfterEach { Remove-AdoSession -Session $session }

    It 'does not expose the token' {
        ($session | ConvertTo-Json -Depth 5) | Should -Not -BeLike '*test-token*'
    }

    It 'never reads <Case> as an empty result' -ForEach @(
        @{ Case = 'a redirect'; Code = 302; Type = 'text/html'; Status = 'sign-in-required' }
        @{ Case = 'HTTP 203'; Code = 203; Type = 'application/json'; Status = 'sign-in-required' }
        @{ Case = 'an HTML page with HTTP 200'; Code = 200; Type = 'text/html'; Status = 'sign-in-required' }
        @{ Case = 'HTTP 401'; Code = 401; Type = 'application/json'; Status = 'sign-in-required' }
        @{ Case = 'HTTP 403'; Code = 403; Type = 'application/json'; Status = 'access-denied' }
        @{ Case = 'HTTP 404'; Code = 404; Type = 'application/json'; Status = 'not-found' }
        @{ Case = 'HTTP 408'; Code = 408; Type = 'application/json'; Status = 'failed' }
        @{ Case = 'HTTP 204, which has no content'; Code = 204; Type = ''; Status = 'not-found' }
    ) {
        $answer = New-TestResponse -StatusCode $Code -ContentType $Type
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $caught = $null
        try { $null = Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes' } catch { $caught = $_ }
        $caught | Should -Not -BeNullOrEmpty
        Get-D365ErrorStatus -ErrorRecord $caught | Should -Be $Status
    }

    It 'reads JSON that contains an empty property name' {
        $answer = New-TestResponse -Content '{"transitions":{"":[{"to":"New"}]},"count":1}'
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $result = Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes'
        Get-PropertyValue -InputObject $result -Name 'count' | Should -Be 1
    }

    It 'retries after <Case>' -ForEach @(
        @{ Case = 'no answer'; First = $null }
        @{ Case = 'HTTP 429'; First = 429 }
        @{ Case = 'HTTP 503'; First = 503 }
    ) {
        $script:calls = 0
        $script:firstAnswer = if ($null -eq $First) { $null } else { New-TestResponse -StatusCode $First }
        $script:goodAnswer = New-TestResponse -Content '{"count":7}'
        Mock -ModuleName D365Skills Send-HttpRequest {
            $script:calls++
            if ($script:calls -eq 1) { return $script:firstAnswer }
            return $script:goodAnswer
        }
        InModuleScope D365Skills -Parameters @{
            FirstAnswer = $script:firstAnswer; GoodAnswer = $script:goodAnswer; Session = $session
        } {
            $script:calls = 0
            $script:firstAnswer = $FirstAnswer
            $script:goodAnswer = $GoodAnswer
            (Invoke-AdoRead -Session $Session -RelativeUrl 'wit/workitemtypes')['count'] | Should -Be 7
        }
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 2 -Exactly
    }

    It 'does not try again when the service asks to wait longer than a minute' {
        $answer = New-TestResponse -StatusCode 429
        $answer.Headers['Retry-After'] = @('300')
        Mock -ModuleName D365Skills Send-HttpRequest { $answer }.GetNewClosure()
        $caught = $null
        try { $null = Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes' } catch { $caught = $_ }
        Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'failed'
        $caught.Exception.Message | Should -BeLike '*asks to wait 300 seconds*not tried again*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly
        Should -Invoke -ModuleName D365Skills Start-Sleep -Times 0 -Exactly
    }

    It 'fails when there is never an answer' {
        Mock -ModuleName D365Skills Send-HttpRequest { $null }
        { Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes' } |
            Should -Throw -ExpectedMessage '*No answer*4 attempts*'
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'creating a work item'; Method = 'POST'; Url = 'wit/workitems/$Task?api-version=7.1' }
        @{ Case = 'adding a comment'; Method = 'POST'; Url = 'wit/workItems/1/comments?api-version=7.1-preview.4' }
        @{ Case = 'leaving the project'; Method = 'GET'; Url = '../../other/_apis/wit/workitemtypes' }
        @{ Case = 'an encoded way out'; Method = 'GET'; Url = '%2e%2e/%2e%2e/other' }
        @{ Case = 'another host'; Method = 'GET'; Url = '\\evil.example\share' }
    ) {
        Mock -ModuleName D365Skills Send-HttpRequest { throw 'must not be called' }
        { Invoke-AdoRead -Session $session -Method $Method -RelativeUrl $Url } |
            Should -Throw -ExpectedMessage '*Nothing was sent*'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }

    It 'builds the text search itself and removes search syntax from <Text>' -ForEach @(
        @{ Text = 'proj:Other "exact" NOT (a OR b)'; Expected = 'proj other exact not a or b' }
        @{ Text = 'AADSTS53003: Access <blocked>!'; Expected = 'aadsts53003 access blocked' }
        @{ Text = '*a b*c inv*'; Expected = 'a b c inv*' }
        @{ Text = "it's C:\Temp\x.xml"; Expected = "it's c \temp\x.xml" }
    ) {
        InModuleScope D365Skills -Parameters @{ Session = $session; SearchText = $Text; Expected = $Expected } {
            Mock Invoke-ReadRequest { @{ results = @(); count = 0 } }
            $null = Search-AdoText -Session $Session -Text $SearchText -Skip 5
            Should -Invoke Invoke-ReadRequest -Times 1 -Exactly -ParameterFilter {
                $data = $Body | ConvertFrom-Json -AsHashtable
                $Uri.AbsoluteUri -eq 'https://almsearch.dev.azure.com/contoso/D365%20Implementation/_apis/search/workitemsearchresults?api-version=7.1' -and
                $Method -eq 'POST' -and $data.searchText -ceq $Expected -and $data['$skip'] -eq 5 -and
                ($data.filters.'System.TeamProject' -join '|') -eq 'D365 Implementation'
            }
        }
    }

    It 'does not search for punctuation or after the session is closed' {
        Mock -ModuleName D365Skills Send-HttpRequest { throw 'must not be called' }
        { Search-AdoText -Session $session -Text '":() *' } | Should -Throw -ExpectedMessage '*no letters or numbers*'
        Remove-AdoSession -Session $session
        { Search-AdoText -Session $session -Text 'a' } | Should -Throw -ExpectedMessage '*closed*'
    }

    It 'reuses the connection and cookies only inside one session, and never for the search host' {
        $other = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
        InModuleScope D365Skills -Parameters @{ Session = $session; Other = $other } {
            $script:usedSessions = [System.Collections.Generic.List[object]]::new()
            Mock Send-HttpRequest {
                $script:usedSessions.Add($WebSession)
                [pscustomobject]@{ StatusCode = 200; Content = '{"results":[],"count":0}'; Headers = @{ 'Content-Type' = @('application/json') } }
            }
            $null = Invoke-AdoRead -Session $Session -RelativeUrl 'wit/workitemtypes'
            $null = Invoke-AdoRead -Session $Session -RelativeUrl 'wit/fields'
            $null = Invoke-AdoRead -Session $Other -RelativeUrl 'wit/workitemtypes'
            $null = Search-AdoText -Session $Session -Text 'posting'
            $null -eq $script:usedSessions[0] | Should -BeFalse
            [object]::ReferenceEquals($script:usedSessions[0], $script:usedSessions[1]) | Should -BeTrue
            [object]::ReferenceEquals($script:usedSessions[0], $script:usedSessions[2]) | Should -BeFalse
            $null -eq $script:usedSessions[3] | Should -BeTrue
            Remove-AdoSession -Session $Other
            $script:AdoSessions.ContainsKey($Other.Id) | Should -BeFalse
        }
    }

    It 'refuses a closed session' {
        Remove-AdoSession -Session $session
        { Invoke-AdoRead -Session $session -RelativeUrl 'wit/workitemtypes' } | Should -Throw -ExpectedMessage '*closed*'
    }
}

Describe 'Reads of the tenant and of the Business Central admin center' {
    # Invoke-D365TenantRead and Invoke-BcAdminRead are shared by the environment list, Business Central, telemetry and the
    # access check. These cases keep each read as it is when another read is added to the fixed lists.
    BeforeAll {
        function New-TestResponse {
            param([int]$StatusCode = 200, [string]$Content = '{"value":[]}')
            return [pscustomobject]@{ StatusCode = $StatusCode; Content = $Content; Headers = @{ 'Content-Type' = @('application/json; charset=utf-8') } }
        }
        # The answers come in this order, and the last one is repeated.
        function Set-TestAnswer { param([object[]]$Response) foreach ($item in $Response) { $global:SharedRead.Answers.Enqueue($item) } }
        function Get-TestError {
            param([scriptblock]$Script)
            try { $null = & $Script } catch { return $_ }
        }
        $customerTenant = '00000000-0000-0000-0000-000000000001'
        $personId = '00000000-0000-0000-0000-0000000000a1'
        $listUri = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01'
        $adminBase = 'https://api.businesscentral.dynamics.com/admin/v2.29/applications/BusinessCentral/environments/UAT'
    }
    BeforeEach {
        $global:SharedRead = @{
            Requests = [System.Collections.Generic.List[string]]::new(); Tokens = [System.Collections.Generic.List[string]]::new()
            Answers = [System.Collections.Generic.Queue[object]]::new()
        }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { $global:SharedRead.Tokens.Add("$($SignIn.Alias)|$($SignIn.TenantId)|$Resource"); 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $global:SharedRead.Requests.Add("$Method $($Uri.AbsoluteUri)")
            if ($global:SharedRead.Answers.Count -gt 1) { return $global:SharedRead.Answers.Dequeue() }
            return $global:SharedRead.Answers.Peek()
        }
        $config = Get-D365ProjectConfig -Path $templatePath
    }
    AfterAll { Remove-Variable -Name SharedRead -Scope Global -ErrorAction Ignore }

    Context 'Invoke-D365TenantRead' {
        It 'reads <Read> from its fixed address with GET, as <Alias> in the tenant of the customer' -ForEach @(
            @{ Read = 'DirectoryRoles'; Alias = 'service'; Resource = 'https://graph.microsoft.com'
                Address = 'https://graph.microsoft.com/v1.0/me/transitiveMemberOf/microsoft.graph.directoryRole?$select=roleTemplateId,displayName' }
            @{ Read = 'Environments'; Alias = 'service'; Resource = 'https://service.powerapps.com/'
                Address = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01' }
            @{ Read = 'BusinessCentral'; Alias = 'personal'; Resource = 'https://api.businesscentral.dynamics.com'
                Address = 'https://api.businesscentral.dynamics.com/environments/v1.1' }
        ) {
            Set-TestAnswer (New-TestResponse -Content '{"value":[{"name":"a"},{"name":"b"}]}')
            $result = Invoke-D365TenantRead -Config $config -Read $Read
            $result.Items.Count | Should -Be 2
            $result.Complete | Should -BeTrue
            $result.Note | Should -BeNullOrEmpty
            $result.ReadAs | Should -BeLike "$Alias (*)"
            $global:SharedRead.Requests | Should -Be @("GET $Address")
            $global:SharedRead.Tokens | Should -Be @("$Alias|$customerTenant|$Resource")
        }

        It 'follows a link to the next page on the same host and path, and no other link' {
            Set-TestAnswer (New-TestResponse -Content "{`"value`":[{`"name`":`"a`"}],`"nextLink`":`"$listUri&`$skiptoken=2`"}"), (New-TestResponse -Content '{"value":[{"name":"b"}]}')
            $result = Invoke-D365TenantRead -Config $config -Read Environments
            $result.Items.Count | Should -Be 2
            $result.Complete | Should -BeTrue
            $global:SharedRead.Requests | Should -Be @("GET $listUri", "GET $listUri&`$skiptoken=2")

            $global:SharedRead.Requests.Clear()
            $global:SharedRead.Answers.Clear()
            Set-TestAnswer (New-TestResponse -Content '{"value":[{"name":"a"}],"@odata.nextLink":"https://other.example.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2020-10-01"}')
            $result = Invoke-D365TenantRead -Config $config -Read Environments
            $result.Items.Count | Should -Be 1
            $result.Complete | Should -BeFalse
            $result.Note | Should -BeLike '*link to the next page that isn''t for the list of environments on api.bap.microsoft.com. It was not followed.'
            $global:SharedRead.Requests.Count | Should -Be 1
        }

        It 'returns what was read when a later page fails, and fails when the first page fails' {
            Set-TestAnswer (New-TestResponse -Content "{`"value`":[{`"name`":`"a`"}],`"nextLink`":`"$listUri&`$skiptoken=2`"}"), (New-TestResponse -StatusCode 500 -Content '{}')
            $result = Invoke-D365TenantRead -Config $config -Read Environments
            $result.Items.Count | Should -Be 1
            $result.Complete | Should -BeFalse
            $result.Note | Should -BeLike 'Page 2 of the list of environments was not read: *HTTP 500*'

            $global:SharedRead.Answers.Clear()
            Set-TestAnswer (New-TestResponse -StatusCode 403 -Content '{}')
            Get-D365ErrorStatus -ErrorRecord (Get-TestError { Invoke-D365TenantRead -Config $config -Read Environments }) | Should -Be 'access-denied'
        }

        It 'stops after 100 pages and says so' {
            Set-TestAnswer (New-TestResponse -Content "{`"value`":[{`"name`":`"a`"}],`"nextLink`":`"$listUri&`$skiptoken=2`"}")
            $result = Invoke-D365TenantRead -Config $config -Read Environments
            $result.Items.Count | Should -Be 100
            $result.Complete | Should -BeFalse
            $result.Note | Should -Be 'More than 100 pages of the list of environments. The rest was not read.'
            $global:SharedRead.Requests.Count | Should -Be 100
        }

        It 'never shows an answer without a list as an empty list: <Content>' -ForEach @(@{ Content = '{"error":"x"}' }, @{ Content = '{"value":"x"}' }, @{ Content = '{"value":{"a":1}}' }) {
            Set-TestAnswer (New-TestResponse -Content $Content)
            $caught = Get-TestError { Invoke-D365TenantRead -Config $config -Read DirectoryRoles }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'failed'
            $caught.Exception.Message | Should -BeLike '*unexpected answer for the roles of the account*'
        }

        It 'needs an account for the purpose, and never takes another one' {
            $path = Save-TestConfig -Folder 'no-admin' -Change { param($c) $c.access.Remove('environmentAdmin') }
            $caught = Get-TestError { Invoke-D365TenantRead -Config (Get-D365ProjectConfig -Path $path) -Read Environments }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'not-configured'
            $global:SharedRead.Tokens.Count | Should -Be 0
            $global:SharedRead.Requests.Count | Should -Be 0
        }

        It 'does not change the address of an old read when a value or a tenant is given' {
            $otherTenant = '00000000-0000-0000-0000-000000000009'
            $path = Save-TestConfig -Folder 'other-tenant' -Change { param($c) $c.environments[0].tenantId = '00000000-0000-0000-0000-000000000009' }
            Set-TestAnswer (New-TestResponse)
            $null = Invoke-D365TenantRead -Config (Get-D365ProjectConfig -Path $path) -Read Environments -Value "x'/../y" -TenantId $otherTenant
            $global:SharedRead.Requests | Should -Be @("GET $listUri")
            $global:SharedRead.Tokens | Should -Be @("service|$otherTenant|https://service.powerapps.com/")
        }

        It 'refuses a tenant that the configuration does not name, before anything is sent' {
            $caught = Get-TestError { Invoke-D365TenantRead -Config $config -Read PersonLicenses -Value $personId -TenantId '00000000-0000-0000-0000-0000000000ff' }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'config-error'
            $global:SharedRead.Tokens.Count | Should -Be 0
            $global:SharedRead.Requests.Count | Should -Be 0
        }

        It 'checks the value of a read about one person before the sign-in: <Read> <Value>' -ForEach @(
            @{ Read = 'PersonLicenses'; Value = 'alex@contoso.com' }
            @{ Read = 'PersonMemberships'; Value = "00000000-0000-0000-0000-0000000000a1/x" }
            @{ Read = 'PersonDirectMemberships'; Value = '' }
            @{ Read = 'PersonSignIns'; Value = "00000000-0000-0000-0000-0000000000a1' or 1 eq 1" }
            @{ Read = 'PersonByName'; Value = 'A' }
            @{ Read = 'PersonByAddress'; Value = "alex@contoso.com`n" }
        ) {
            $caught = Get-TestError { Invoke-D365TenantRead -Config $config -Read $Read -Value $Value }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'config-error'
            $caught.Exception.Message | Should -BeLike '*Nothing was sent.'
            $global:SharedRead.Tokens.Count | Should -Be 0
            $global:SharedRead.Requests.Count | Should -Be 0
        }

        It 'keeps a quote, a # and an & inside the value of the filter' {
            Set-TestAnswer (New-TestResponse)
            $null = Invoke-D365TenantRead -Config $config -Read PersonByName -Value "O'Neil & #1"
            $global:SharedRead.Requests.Count | Should -Be 1
            $query = ([uri]$global:SharedRead.Requests[0].Substring(4)).Query
            $query | Should -Not -Match "#|&(?!\`$(top|filter)=)"
            $query | Should -BeLike "*(displayName,'O%27%27Neil%20%26%20%231')*"
            [uri]::UnescapeDataString($query) | Should -BeLike "*startswith(displayName,'O''Neil & #1') or startswith(givenName,'O''Neil & #1') or startswith(surname,'O''Neil & #1')"
        }

        It 'reads only the first page of people and of sign-ins, and says that there is more' {
            Set-TestAnswer (New-TestResponse -Content '{"value":[{"id":"1"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/users?$skiptoken=x"}')
            $result = Invoke-D365TenantRead -Config $config -Read PersonByName -Value 'Alex'
            $result.Items.Count | Should -Be 1
            $result.Complete | Should -BeFalse
            $result.Note | Should -Be 'There is more of the people with this name. Only the first page was read.'
            $global:SharedRead.Requests.Count | Should -Be 1
        }

        It 'reads every page of the groups of a person' {
            $address = "https://graph.microsoft.com/v1.0/users/$personId/transitiveMemberOf"
            Set-TestAnswer (New-TestResponse -Content "{`"value`":[{`"id`":`"1`"}],`"@odata.nextLink`":`"$address`?`$skiptoken=x`"}"), (New-TestResponse -Content '{"value":[{"id":"2"}]}')
            $result = Invoke-D365TenantRead -Config $config -Read PersonMemberships -Value $personId.ToUpperInvariant()
            $result.Items.Count | Should -Be 2
            $result.Complete | Should -BeTrue
            $global:SharedRead.Requests | Should -Be @("GET $address", "GET $address`?`$skiptoken=x")
            $global:SharedRead.Tokens | Should -Be @("service|$customerTenant|https://graph.microsoft.com")
        }
    }

    Context 'Invoke-BcAdminRead' {
        It 'reads <Read> from its fixed address with GET, as the administrator' -ForEach @(
            @{ Read = 'Telemetry'; Path = '/telemetry?startDateUtc=2026-01-15T10:00:00Z&endDateUtc=2026-01-15T11:30:00Z&logCategory=All' }
            @{ Read = 'Apps'; Path = '/apps' }
            @{ Read = 'Operations'; Path = '/operations' }
            @{ Read = 'Environment'; Path = '' }
            @{ Read = 'SecurityGroup'; Path = '/settings/securitygroupaccess' }
        ) {
            Set-TestAnswer (New-TestResponse -Content '{"value":[],"id":"x"}')
            $period = $Read -eq 'Telemetry' ? @{ Start = [DateTimeOffset]'2026-01-15T10:00:00Z'; End = [DateTimeOffset]'2026-01-15T11:30:00Z' } : @{}
            $result = Invoke-BcAdminRead -Config $config -Environment 'BC UAT' -Read $Read @period
            $result.Answer['id'] | Should -Be 'x'
            $result.ReadAs | Should -BeLike 'service (*)'
            $result.Environment | Should -Be 'BC UAT'
            $global:SharedRead.Requests | Should -Be @("GET $adminBase$Path")
            $global:SharedRead.Tokens | Should -Be @("service|$customerTenant|https://api.businesscentral.dynamics.com")
        }

        It 'names the role that is needed after HTTP <Code>, for <Read>' -ForEach @(
            @{ Code = 403; Status = 'access-denied'; Read = 'Apps' }, @{ Code = 404; Status = 'not-found'; Read = 'Apps' }
            @{ Code = 403; Status = 'access-denied'; Read = 'Environment' }, @{ Code = 404; Status = 'not-found'; Read = 'Operations' }
            @{ Code = 204; Status = 'not-found'; Read = 'Apps' }, @{ Code = 204; Status = 'not-found'; Read = 'Environment' }
            @{ Code = 403; Status = 'access-denied'; Read = 'SecurityGroup' }, @{ Code = 404; Status = 'not-found'; Read = 'SecurityGroup' }
        ) {
            Set-TestAnswer (New-TestResponse -StatusCode $Code -Content '{"error":{"message":"From the service"}}')
            $caught = Get-TestError { Invoke-BcAdminRead -Config $config -Environment 'BC UAT' -Read $Read }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be $Status
            $caught.Exception.Message | Should -BeLike "*(HTTP $Code)*Dynamics 365 Business Central Administrator, Dynamics 365 Administrator or Global Administrator*"
        }

        It 'passes another error on as it is: HTTP <Code>' -ForEach @(@{ Code = 401; Status = 'sign-in-required' }, @{ Code = 500; Status = 'failed' }) {
            Set-TestAnswer (New-TestResponse -StatusCode $Code -Content '{}')
            $caught = Get-TestError { Invoke-BcAdminRead -Config $config -Environment 'BC UAT' -Read Apps }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be $Status
            $caught.Exception.Message | Should -Not -BeLike '*Administrator*'
        }

        It 'takes HTTP 204 for "no group", only for the group of the environment' {
            Set-TestAnswer (New-TestResponse -StatusCode 204 -Content '')
            $result = Invoke-BcAdminRead -Config $config -Environment 'BC UAT' -Read SecurityGroup
            $result.Answer['id'] | Should -Be ''
            $result.Answer.Count | Should -Be 1
        }

        It 'does not take HTTP <Code> for "no group" when the text of the service names HTTP 204' -ForEach @(@{ Code = 403; Status = 'access-denied' }, @{ Code = 404; Status = 'not-found' }) {
            Set-TestAnswer (New-TestResponse -StatusCode $Code -Content '{"error":{"message":"the service has nothing there (HTTP 204). No data was read."}}')
            $caught = Get-TestError { Invoke-BcAdminRead -Config $config -Environment 'BC UAT' -Read SecurityGroup }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be $Status
            $caught.Exception.Message | Should -BeLike '*Business Central Administrator*'
        }

        It 'refuses an environment without Business Central, before anything is sent' {
            Get-D365ErrorStatus -ErrorRecord (Get-TestError { Invoke-BcAdminRead -Config $config -Environment 'UAT' -Read SecurityGroup }) | Should -Be 'not-configured'
            $global:SharedRead.Tokens.Count | Should -Be 0
            $global:SharedRead.Requests.Count | Should -Be 0
        }
    }
}

Describe 'Real requests to a server on this computer' {
    # The other tests replace Send-HttpRequest and Send-AnonymousRequest. These tests run them, against a local
    # server, with a made-up token. Nothing leaves this computer.
    BeforeAll {
        function Get-FreePort {
            $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $probe.Start()
            $port = $probe.LocalEndpoint.Port
            $probe.Stop()
            return $port
        }
        $port = Get-FreePort
        $baseUrl = "http://127.0.0.1:$port"
        $closedUrl = "http://127.0.0.1:$(Get-FreePort)/ok"   # nothing listens here
        $seen = [hashtable]::Synchronized(@{ Hits = @{}; Authorization = ''; Accept = ''; Prefer = '' })
        $server = Start-ThreadJob -ScriptBlock {
            # A thread job runs in this process, so $Seen is the same object as $seen in the tests.
            $Port = $using:port
            $Seen = $using:seen
            $listener = [System.Net.HttpListener]::new()
            $listener.Prefixes.Add("http://127.0.0.1:$Port/")
            $listener.Start()
            while ($listener.IsListening) {
                try {
                    $context = $listener.GetContext()
                    $path = $context.Request.Url.AbsolutePath
                    $Seen.Hits[$path] = 1 + [int]$Seen.Hits[$path]
                    $Seen.Authorization = [string]$context.Request.Headers['Authorization']
                    $Seen.Accept = [string]$context.Request.Headers['Accept']
                    $Seen.Prefer = [string]$context.Request.Headers['Prefer']
                    $status = 200
                    $type = 'application/json; charset=utf-8'
                    $text = '{"count":7}'
                    switch ($path) {
                        '/redirect' {
                            $status = 302; $type = 'text/html'; $text = '<html></html>'
                            $context.Response.RedirectLocation = "http://127.0.0.1:$Port/followed"
                        }
                        '/page203' { $status = 203; $type = 'text/html'; $text = '<html>Sign in</html>' }
                        '/401' { $status = 401; $text = '{}' }
                        '/500' { $status = 500; $text = '{}' }
                        '/busy' {
                            if ($Seen.Hits[$path] -eq 1) { $status = 429; $text = '{}'; $context.Response.Headers.Add('Retry-After', '1') }
                        }
                        '/slow' { Start-Sleep -Seconds 3 }
                        '/stop' { $listener.Stop() }
                    }
                    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
                    $context.Response.StatusCode = $status
                    $context.Response.ContentType = $type
                    $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                    $context.Response.Close()
                } catch {
                    # The client has gone away (the timeout test) or the server is stopping.
                    continue
                }
            }
        }
        $ready = $false
        foreach ($attempt in 1..50) {
            try {
                $null = Invoke-WebRequest -Uri "$baseUrl/ready" -TimeoutSec 2
                $ready = $true
                break
            } catch { Start-Sleep -Milliseconds 100 }
        }
        if (-not $ready) { throw 'The local test server did not start.' }
    }
    AfterAll {
        try { $null = Invoke-WebRequest -Uri "$baseUrl/stop" -TimeoutSec 5 } catch { Write-Verbose 'The server has stopped.' }
        $null = Wait-Job -Job $server -Timeout 10
        Remove-Job -Job $server -Force
    }
    BeforeEach { Mock -ModuleName D365Skills Start-Sleep { } }

    It 'returns the answer with HTTP <Code> as it is, without following a redirect' -ForEach @(
        @{ Path = 'ok'; Code = 200 }
        @{ Path = 'redirect'; Code = 302 }
        @{ Path = 'page203'; Code = 203 }
        @{ Path = '401'; Code = 401 }
        @{ Path = '500'; Code = 500 }
    ) {
        InModuleScope D365Skills -Parameters @{ Uri = "$baseUrl/$Path"; Code = $Code } {
            $response = Send-HttpRequest -Uri $Uri -Method GET -Token 'made-up-token'
            [int]$response.StatusCode | Should -Be $Code
        }
        $seen.Hits.ContainsKey('/followed') | Should -BeFalse
    }

    It 'sends the token only as a Bearer header and asks for JSON' {
        InModuleScope D365Skills -Parameters @{ Uri = "$baseUrl/ok?a=1" } {
            $null = Send-HttpRequest -Uri $Uri -Method GET -Token 'made-up-token'
        }
        $seen.Authorization | Should -BeExactly 'Bearer made-up-token'
        $seen.Accept | Should -Be 'application/json'
        $seen.Prefer | Should -BeExactly ''
    }

    It 'sends the page size in the Prefer header' {
        InModuleScope D365Skills -Parameters @{ Uri = "$baseUrl/ok" } {
            $null = Invoke-ReadRequest -Uri $Uri -Method GET -Token 'made-up-token' -Prefer 'odata.maxpagesize=1000' -AsText
        }
        $seen.Prefer | Should -BeExactly 'odata.maxpagesize=1000'
    }

    It 'reads JSON, and reports a sign-in page and a redirect as sign-in-required' {
        InModuleScope D365Skills -Parameters @{ BaseUrl = $baseUrl } {
            (Invoke-ReadRequest -Uri "$BaseUrl/ok" -Method GET -Token 'made-up-token')['count'] | Should -Be 7
            foreach ($path in 'redirect', 'page203', '401') {
                $caught = $null
                try { $null = Invoke-ReadRequest -Uri "$BaseUrl/$path" -Method GET -Token 'made-up-token' } catch { $caught = $_ }
                $caught.Exception.Data['D365Status'] | Should -Be 'sign-in-required' -Because $path
            }
        }
    }

    It 'tries again after a real HTTP 429' {
        InModuleScope D365Skills -Parameters @{ Uri = "$baseUrl/busy" } {
            (Invoke-ReadRequest -Uri $Uri -Method GET -Token 'made-up-token')['count'] | Should -Be 7
            Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 1 }
        }
        $seen.Hits['/busy'] | Should -Be 2
    }

    It 'returns nothing when the connection fails, so that the caller can try again' {
        InModuleScope D365Skills -Parameters @{ Uri = $closedUrl } {
            Send-HttpRequest -Uri $Uri -Method GET -Token 'made-up-token' | Should -BeNullOrEmpty
            Send-AnonymousRequest -Uri $Uri | Should -BeNullOrEmpty
        }
    }

    It 'tries a failed connection again, and then reports that there was no answer' {
        InModuleScope D365Skills -Parameters @{ Uri = $closedUrl } {
            $caught = $null
            try { $null = Invoke-ReadRequest -Uri $Uri -Method GET -Token 'made-up-token' -MaxAttempts 2 } catch { $caught = $_ }
            $caught.Exception.Data['D365Status'] | Should -Be 'failed'
            # The reason comes from Windows, so only its end is checked: the host and the port.
            $caught.Exception.Message | Should -BeLike 'No answer from 127.0.0.1/ok after 2 attempts. *(127.0.0.1:*)'
            $caught.Exception.Message | Should -Not -BeLike '*made-up-token*'
            Should -Invoke Start-Sleep -Times 1 -Exactly
        }
    }

    It 'does not repeat a request that got no answer in time' {
        InModuleScope D365Skills -Parameters @{ Uri = "$baseUrl/slow" } {
            $before = $script:RequestTimeoutSeconds
            try {
                $script:RequestTimeoutSeconds = 1
                $caught = $null
                try { $null = Invoke-ReadRequest -Uri $Uri -Method GET -Token 'made-up-token' } catch { $caught = $_ }
                $caught.Exception.Data['D365Status'] | Should -Be 'failed'
                $caught.Exception.Message | Should -BeLike '127.0.0.1/slow did not answer in 1 seconds*not tried again*'
            } finally { $script:RequestTimeoutSeconds = $before }
        }
        $seen.Hits['/slow'] | Should -Be 1
    }

    It 'reports a link whose host does not answer as failed, not as a crash' {
        Mock -ModuleName D365Skills Send-AnonymousRequest { $null }
        foreach ($url in 'https://dev.azure.com/contoso', 'https://contoso.crm.dynamics.com/', 'https://contoso.operations.dynamics.com/') {
            $caught = $null
            try { $null = Get-D365ResourceTenant -Url $url } catch { $caught = $_ }
            Get-D365ErrorStatus -ErrorRecord $caught | Should -Be 'failed' -Because $url
            $caught.Exception.Message | Should -BeLike '*did not answer*'
        }
    }
}

Describe 'Secrets in text from a log or a service' {
    It 'hides <Case>' -ForEach @(
        @{ Case = 'a value after a name'; Text = 'Server=tcp:contoso.example;User ID=build;Password=Pa55w.rd!;Encrypt=True'; Hidden = 'Pa55w.rd!'; Kept = 'User ID=build' }
        @{ Case = 'a quoted value in JSON'; Text = '{"clientSecret": "a 12", "tenant": "contoso"}'; Hidden = 'a 12'; Kept = 'contoso' }
        @{ Case = 'a value after a command option'; Text = 'pac auth create --applicationId 11 --clientSecret s3cr3tValue --tenant contoso'; Hidden = 's3cr3tValue'; Kept = '--tenant contoso' }
        @{ Case = 'a bearer token'; Text = 'Authorization: Bearer abcdefghijklmnopqrstuvwxyz012345'; Hidden = 'abcdefghijklmnopqrstuvwxyz012345'; Kept = 'Authorization' }
        @{ Case = 'a token in three parts'; Text = ('token was eyJhbGciOiJIUzI1NiJ9' + '.eyJzdWIiOiIxMjM0NTYifQ.c2lnbmF0dXJl ok'); Hidden = 'eyJzdWIiOiIxMjM0NTYifQ'; Kept = 'ok' }
        @{ Case = 'a name and password in a link'; Text = 'git clone https://build:hunter2hunter2@git.contoso.com/repo.git'; Hidden = 'hunter2hunter2'; Kept = 'git.contoso.com/repo.git' }
        @{ Case = 'the signature of a storage link'; Text = 'GET https://contoso.blob.core.windows.net/c/p.zip?sv=2024&sig=AbCdEf%2B123%3D&se=2026'; Hidden = 'AbCdEf%2B123%3D'; Kept = 'p.zip' }
        @{ Case = 'a quoted value with spaces after an option'; Text = 'run.ps1 -Password "one two three" -Tenant contoso'; Hidden = 'three'; Kept = '-Tenant contoso' }
        @{ Case = 'a password with a comma and an ampersand'; Text = 'Password=ab,cd&ef;Encrypt=True'; Hidden = 'ef'; Kept = 'Encrypt=True' }
        @{ Case = 'a value in escaped JSON'; Text = '{\"password\":\"abc 123\",\"tenant\":\"contoso\"}'; Hidden = 'abc 123'; Kept = 'contoso' }
        @{ Case = 'a short basic sign-in'; Text = 'Authorization: Basic dTpwYXNz done'; Hidden = 'dTpwYXNz'; Kept = 'done' }
        @{ Case = 'a base64 key without a name'; Text = 'using q83vEjRWeJCrze8SNFZ4kKvN+xI0VniQq83vEjRWeJA= now'; Hidden = 'q83vEjRWeJCrze8SNFZ4'; Kept = 'now' }
        @{ Case = 'a long key without a name'; Text = 'using a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6q7r8s9t0u1v2w3x4y5z6 now'; Hidden = 'a1b2c3d4e5f6g7h8i9j0'; Kept = 'now' }
        @{ Case = 'a value with the character & in a connection string'; Text = 'SharedAccessKey=a&b=;EntityPath=q'; Hidden = 'a&b'; Kept = 'EntityPath=q' }
        @{ Case = 'the query of a link'; Text = 'GET https://contoso.example/api/run?code=Ab12&buildId=5 failed'; Hidden = 'Ab12'; Kept = 'contoso.example/api/run?(hidden) failed' }
        @{ Case = 'a private key'; Text = ('-----BEGIN RSA PRIVATE', ' KEY----- MIIabc -----END RSA PRIVATE', ' KEY----- done' -join ''); Hidden = 'MIIabc'; Kept = 'done' }
        @{ Case = 'base64 text with "/" that doesn''t end with ='; Text = 'using q83vEjR/eJCrze8SNFZ4kK/N9xI0VniQq83vEjR/eJB7Tz2x now'; Hidden = 'q83vEjR'; Kept = 'now' }
        @{ Case = 'base64 text with "/" and "+" after a slash'; Text = 'value /q8+vEjR/eJCrze8SNFZ4kK/N9xI0VniQq83vEjR/eJB7Tz2x, x'; Hidden = 'eJCrze8'; Kept = 'value' }
        @{ Case = 'a key of 40 lowercase letters and digits'; Text = 'using k3v9x2mq7tzp4w8rb6ynd5hc1jgf0sk3v9x2mq7t now'; Hidden = 'k3v9x2'; Kept = 'now' }
        @{ Case = 'a key of 52 lowercase letters with 5 digits'; Text = ('using abcdefg2hijklmnop3qrstuv', '4wxyzabcdefgh5ijklmnopqrstuv now' -join ''); Hidden = 'abcdefg2'; Kept = 'now' }
    ) {
        $safe = Hide-SecretText -Text $Text
        $safe.Contains($Hidden) | Should -BeFalse -Because $safe
        $safe.Contains($Kept) | Should -BeTrue -Because $safe
        $safe.Contains('(hidden)') | Should -BeTrue
    }

    It 'hides the secret in <Text>' -ForEach @(
        @{ Text = 'token ghp_abcdefghijklmnopqrstuvwxyz0123456789'; Hidden = 'abcdefghij' }, @{ Text = ('eyJhbGciOiJub25lIn0', 'eyJzdWIiOiJ4In0', 'c2ln' -join '.'); Hidden = 'eyJhbGci' }
        @{ Text = 'https://alex:pass-word@contoso.com/x'; Hidden = 'pass-word' }, @{ Text = 'https://x.blob.core.windows.net/a.app?sig=abcd'; Hidden = 'abcd' }
        @{ Text = '{"refreshToken":"0.AbCd","tenantId":"x"}'; Hidden = '0.AbCd' }, @{ Text = 'AccountKey=abc+/==;x'; Hidden = 'abc\+' }, @{ Text = 'clientSecret: abc~def'; Hidden = 'abc~def' }
        @{ Text = 'value 0123456789abcdef0123456789abcdef'; Hidden = '456789abc' }, @{ Text = 'Authorization: Bearer abcdefghijklmnop'; Hidden = 'abcdefghij' }
        @{ Text = 'key AbCdEfGhIjKlMnOpQrStUvWxYz0123456789AbCdEfGhIj='; Hidden = 'QrStUv' }
        @{ Text = '{\"clientSecret\":\"abc~def\",\"x\":1}'; Hidden = 'abc~def' }, @{ Text = 'login --password Hunter2 --user x'; Hidden = 'Hunter2' }
        @{ Text = 'Publish -clientSecret Hunter2x -Force'; Hidden = 'Hunter2x' }, @{ Text = 'SharedAccessSignature sv=2024&sig=abcDEF123'; Hidden = 'abcDEF123' }
    ) {
        Hide-SecretText -Text $Text | Should -Not -Match $Hidden
        Hide-SecretText -Text $Text | Should -Match '\(hidden\)'
    }

    It 'keeps <Text>' -ForEach @(
        @{ Text = 'checkout 0123456789abcdef0123456789abcdef01234567' }
        @{ Text = 'K:\AosService\PackagesLocalDirectory\ContosoIsv\ContosoIsv\AxForm\ContosoWarehouseShipmentConsolidationWorkbenchFormExtension2026.xml(120,9)' }
        @{ Text = 'Authorization failed for the build account' }
        @{ Text = 'error: the password was rejected by the server' }
        @{ Text = "error AL0118: The name 'Custmer' does not exist in the current context" }, @{ Text = 'D:\a\bc-sales\bc-sales\App\src\Codeunit50100.OrderCheckWithALongName.al(12,5)' }
        @{ Text = 'No Authentication Context found for environment (QA). You must create a repository secret called QA_AUTHCONTEXT.' }, @{ Text = 'App 00000000-0000-0000-0000-000000000010 1.4.27.0' }
        @{ Text = 'Run Deploy.ps1 -token -environmentName QA, then design=1' }
        @{ Text = '/home/vsts/work/1/s/ContosoIsv/Metadata/ContosoIsv/AxClass/ContosoWMSWorkExecuteDisplay2Handler' }
        @{ Text = 'See https://dev.azure.com/contoso/Sales/_build/results?buildId=1234&view=results for the run' }
        @{ Text = 'Could not load Contoso.Core, Version=1.0.0.0, Culture=neutral, PublicKeyToken=31bf3856ad364e35' }
        @{ Text = 'Basic authentication is disabled. tokenType: user, secretName: FeedToken' }
        @{ Text = 'Microsoft.Dynamics.AX.Framework.Tools.BuildTasks.17.0 10.0.2790.105 (build 2026.12.28.3)' }
    ) {
        Hide-SecretText -Text $Text | Should -BeExactly $Text
    }

    It 'keeps every GUID and commit ID, also several of them in one address' {
        $random = [Random]::new(7)
        foreach ($i in 1..50) {
            $ids = foreach ($k in 1..2) { $bytes = [byte[]]::new(16); $random.NextBytes($bytes); [guid]::new($bytes).ToString() }
            $commit = -join (1..40 | ForEach-Object { '0123456789abcdef'[$random.Next(16)] })
            $text = "https://dev.azure.com/contoso/_apis/git/repositories/$($ids -join '/')/commits/$commit and $($ids -join '_')"
            Hide-SecretText -Text $text | Should -BeExactly $text
        }
    }

    It 'keeps a name that looks like a key only with -IsName' {
        Get-MaskedText -Value '0123456789abcdef0123456789abcdef' -IsName | Should -Be '0123456789abcdef0123456789abcdef'
        Get-MaskedText -Value '0123456789abcdef0123456789abcdef' | Should -Be '(hidden)'
    }

    It 'hides first and cuts then, on one line' {
        $text = Get-MaskedText -Value "$('x ' * 20)`npassword=hunter2hunter2" -MaxLength 52
        $text | Should -Not -BeLike '*hunter*'
        $text | Should -Not -BeLike "*`n*"
        Get-MaskedText -Value $null | Should -Be ''
    }

    It 'finds random keys, and leaves long names alone' {
        # The same numbers every time: the seed is fixed.
        $random = [Random]::new(7)
        $signs = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
        $lower = 'abcdefghijklmnopqrstuvwxyz234567'
        $missed = 0
        foreach ($i in 1..200) {
            $key = -join (1..64 | ForEach-Object { $signs[$random.Next(64)] })
            $token = -join (1..52 | ForEach-Object { $lower[$random.Next(32)] })
            if ((Hide-SecretText -Text "x $key y") -notlike '*(hidden)*') { $missed++ }
            if ((Hide-SecretText -Text "x $token y") -notlike '*(hidden)*') { $missed++ }
        }
        $missed | Should -BeLessOrEqual 8
    }

    It 'stays fast on a long line that repeats <Part>' -ForEach @(
        @{ Part = 'secret.' }, @{ Part = 'x-secret-' }, @{ Part = '--token-' }, @{ Part = 'password="' }, @{ Part = 'https://a?b' }, @{ Part = '-' }, @{ Part = 'aB1' }
    ) {
        # Without a limit for each part of a pattern, the first one took 33 seconds.
        $line = ($Part * 8000).Substring(0, 8000)
        (Measure-Command { Hide-SecretText -Text $line }).TotalSeconds | Should -BeLessThan 5
    }

    It 'hides a token that starts with a word such as token or auth' {
        Hide-SecretText -Text 'Bearer tokenABCDEFGHIJKLMNOP' | Should -Be 'Bearer (hidden)'
        Hide-SecretText -Text 'Bearer authorization is needed' | Should -Be 'Bearer authorization is needed'
    }

    It 'hides a secret in the error text of a service' {
        InModuleScope D365Skills {
            Get-ServiceErrorText -Content '{"error":{"message":"Login failed for password=Hunter2;Server=x","innererror":{"message":"No property OrderNo2"}}}' |
                Should -Be ' The service answered: Login failed for password=(hidden);Server=x / No property OrderNo2'
        }
    }
}

Describe 'Reading JSON' {
    # Both ways: ConvertFrom-Json -DateKind String in PowerShell 7.5 and later, and System.Text.Json in 7.4.
    BeforeDiscovery { $ways = @(@{ Way = 'fast'; Fast = $true }, @{ Way = 'System.Text.Json'; Fast = $false }) }
    BeforeEach {
        $script:hasDateKind = InModuleScope D365Skills { $script:JsonKeepsDateText }
    }
    AfterEach {
        InModuleScope D365Skills -Parameters @{ Value = $script:hasDateKind } { $script:JsonKeepsDateText = $Value }
    }

    It 'keeps text that looks like a date, and numbers as ConvertFrom-Json does (<Way>)' -ForEach $ways {
        if ($Fast -and -not $script:hasDateKind) { Set-ItResult -Skipped -Because 'ConvertFrom-Json has no -DateKind before PowerShell 7.5' }
        InModuleScope D365Skills -Parameters @{ Value = $Fast } { $script:JsonKeepsDateText = $Value }
        $answer = ConvertFrom-JsonText -Json '{"title":"2026-12-03T10:00:00","when":"2026-12-03T10:00:00.1200000Z","effort":8.0,"amount":1.10,"count":7,"big":12345678901234567890,"none":null,"ok":true}'
        $answer['title'] | Should -BeOfType [string]
        $answer['title'] | Should -BeExactly '2026-12-03T10:00:00'
        $answer['when'] | Should -BeExactly '2026-12-03T10:00:00.1200000Z'
        "$($answer['effort'])" | Should -BeExactly '8'
        "$($answer['amount'])" | Should -BeExactly '1.1'
        $answer['count'] | Should -BeOfType [long]
        $answer['big'] | Should -BeOfType [System.Numerics.BigInteger]
        $null -eq $answer['none'] | Should -BeTrue
        $answer['ok'] | Should -BeTrue
    }

    It 'reads objects as ConvertFrom-Json -AsHashtable does (<Way>)' -ForEach $ways {
        if ($Fast -and -not $script:hasDateKind) { Set-ItResult -Skipped -Because 'ConvertFrom-Json has no -DateKind before PowerShell 7.5' }
        InModuleScope D365Skills -Parameters @{ Value = $Fast } { $script:JsonKeepsDateText = $Value }
        $answer = ConvertFrom-JsonText -Json '{"b":1,"a":2,"A":3,"a":4,"":5}'
        $answer | Should -BeOfType [System.Management.Automation.OrderedHashtable]
        @($answer.Keys) | Should -Be @('b', 'a', 'A', '')
        $answer['a'] | Should -Be 4
        $answer['A'] | Should -Be 3
        $answer[''] | Should -Be 5
    }

    It 'returns a JSON array as one array, also when it is empty or has one item (<Way>)' -ForEach $ways {
        if ($Fast -and -not $script:hasDateKind) { Set-ItResult -Skipped -Because 'ConvertFrom-Json has no -DateKind before PowerShell 7.5' }
        InModuleScope D365Skills -Parameters @{ Value = $Fast } { $script:JsonKeepsDateText = $Value }
        $empty = ConvertFrom-JsonText -Json '[]'
        $empty.GetType().Name | Should -Be 'Object[]'
        $empty.Count | Should -Be 0
        $one = ConvertFrom-JsonText -Json '[{"a":[1]}]'
        $one.Count | Should -Be 1
        $one[0]['a'].GetType().Name | Should -Be 'Object[]'
    }

    It 'refuses empty text and text that is not JSON (<Way>)' -ForEach $ways {
        if ($Fast -and -not $script:hasDateKind) { Set-ItResult -Skipped -Because 'ConvertFrom-Json has no -DateKind before PowerShell 7.5' }
        InModuleScope D365Skills -Parameters @{ Value = $Fast } { $script:JsonKeepsDateText = $Value }
        { ConvertFrom-JsonText -Json '<html></html>' } | Should -Throw
        { ConvertFrom-JsonText -Json ' ' } | Should -Throw
    }

    It 'keeps every digit with -ExactNumbers' {
        $answer = ConvertFrom-JsonText -Json '{"amount":1.10,"effort":8.0,"date":"2026-12-03T10:00:00"}' -ExactNumbers
        $answer['amount'] | Should -BeOfType [decimal]
        "$($answer['amount'])" | Should -BeExactly '1.10'
        "$($answer['effort'])" | Should -BeExactly '8.0'
        $answer['date'] | Should -BeExactly '2026-12-03T10:00:00'
    }

    It 'gives the answer of a read request with text that looks like a date as text' {
        Mock -ModuleName D365Skills Send-HttpRequest {
            [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"title":"2026-12-03T10:00:00"}]}'
                Headers = @{ 'Content-Type' = @('application/json') } }
        }
        InModuleScope D365Skills {
            $answer = Invoke-ReadRequest -Uri 'https://dev.azure.com/contoso/x' -Method GET -Token 'made-up-token'
            $answer['value'][0]['title'] | Should -BeExactly '2026-12-03T10:00:00'
        }
    }
}

Describe 'ConvertTo-UtcDate' {
    It 'treats a date without a zone as UTC' {
        (ConvertTo-UtcDate -Value ([datetime]::new(2026, 1, 2, 3, 4, 5))).ToString('o') | Should -BeLike '2026-01-02T03:04:05*+00:00'
        (ConvertTo-UtcDate -Value '2026-01-02T03:04:05').ToString('o') | Should -BeLike '2026-01-02T03:04:05*+00:00'
    }
    It 'returns null for empty or invalid values' {
        ConvertTo-UtcDate -Value $null | Should -BeNullOrEmpty
        ConvertTo-UtcDate -Value 'not a date' | Should -BeNullOrEmpty
    }
}

Describe 'Windows and macOS' {
    It 'names the system it runs on' {
        $expected = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'macOS' } else { 'Linux' }
        InModuleScope D365Skills { Get-D365Platform } | Should -Be $expected
    }

    It 'saves files in d365-skills in the local application data' {
        $root = [Environment]::GetFolderPath('LocalApplicationData')
        Get-D365DataFolder -Name 'reports' | Should -Be (Join-Path $root 'd365-skills' 'reports')
        { Get-D365DataFolder -Name '../x' } | Should -Throw
    }

    It 'never saves files in the current folder when the system has no data folder: <Case>' -ForEach @(
        @{ Case = 'empty'; Root = '' }
        @{ Case = 'relative'; Root = 'Library' }
    ) {
        Mock -ModuleName D365Skills Get-LocalApplicationDataRoot { $Root }.GetNewClosure()
        { Get-D365DataFolder -Name 'data' } | Should -Throw -ExpectedMessage '*no folder for local application data*'
    }

    It 'compiles the store of <Platform>, but calls nothing' -ForEach @(
        @{ Platform = 'Windows'; Type = 'CredentialStore' }
        @{ Platform = 'macOS'; Type = 'MacKeychain' }
    ) {
        # Add-Type compiles both on any system. The system functions are only loaded when a method is called.
        Mock -ModuleName D365Skills Get-D365Platform { $Platform }.GetNewClosure()
        $store = InModuleScope D365Skills { Initialize-CredentialStore }
        $store.Name | Should -Be $Type
        $store.GetMethod('Read').ReturnType | Should -Be ([string])
        $store.GetMethod('Delete').ReturnType | Should -Be ([bool])
    }

    It 'refuses to save a link on Linux' {
        Mock -ModuleName D365Skills Get-D365Platform { 'Linux' }
        { InModuleScope D365Skills { Read-StoredLink -Target 'd365-skills/test' } } |
            Should -Throw -ExpectedMessage '*only on Windows and macOS*Nothing was saved or sent.'
    }

    It 'turns a store error into a message without the link' {
        Mock -ModuleName D365Skills Initialize-CredentialStore { [type]'System.Version' }
        $secret = 'https://portal.example.com/?made-up-' + 'code'
        $failure = { InModuleScope D365Skills -Parameters @{ Secret = $secret } {
                param($Secret) Write-StoredLink -Target 'd365-skills/test' -Link $Secret } }
        $failure | Should -Throw -ExpectedMessage '*Could not save the link*Nothing was sent.'
        try { & $failure } catch { $_.Exception.Message | Should -Not -BeLike '*made-up*' }
    }

    It 'finds az in the Homebrew folder on macOS when PATH does not have it' {
        Mock -ModuleName D365Skills Get-Command { } -ParameterFilter { $Name -eq 'az' }
        Mock -ModuleName D365Skills Get-D365Platform { 'macOS' }
        Mock -ModuleName D365Skills Test-Path { $LiteralPath -eq '/usr/local/bin/az' }
        InModuleScope D365Skills { Get-AzCommandPath } | Should -Be '/usr/local/bin/az'
    }

    It 'says how to install az when it is missing on <Platform>' -ForEach @(@{ Platform = 'Windows' }, @{ Platform = 'macOS' }) {
        Mock -ModuleName D365Skills Get-Command { } -ParameterFilter { $Name -eq 'az' }
        Mock -ModuleName D365Skills Get-D365Platform { $Platform }.GetNewClosure()
        Mock -ModuleName D365Skills Test-Path { $false }
        { InModuleScope D365Skills { Get-AzCommandPath } } |
            Should -Throw -ExpectedMessage '*not found*connect skill*quit and reopen Claude*Nothing was sent.'
    }
}
