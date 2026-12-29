#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    foreach ($module in 'D365Skills', 'EnvironmentInfo', 'UserAccess') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }

    $alexId = '00000000-0000-0000-0000-0000000000a1'
    $meganId = '00000000-0000-0000-0000-0000000000a2'
    $groupId = '00000000-0000-0000-0000-0000000000b1'
    $userRowId = '00000000-0000-0000-0000-0000000000c1'
    $basicRole = '00000000-0000-0000-0000-0000000000d1'
    $salesRole = '00000000-0000-0000-0000-0000000000d2'
    $adminRole = '00000000-0000-0000-0000-0000000000d3'
    $label = '@' + 'OData.Community.Display.V1.FormattedValue'

    function New-TestResponse {
        param([int]$StatusCode = 200, [AllowNull()][object]$Body = @{ value = @() }, [string]$Text)
        return [pscustomobject]@{
            StatusCode = $StatusCode; Content = $Text ? $Text : ($Body | ConvertTo-Json -Depth 12 -Compress); Headers = @{ 'Content-Type' = @('application/json; charset=utf-8') }
        }
    }
    function New-List { param([object[]]$Item = @()) return New-TestResponse -Body @{ value = @($Item) } }
    function New-TestPerson {
        param([string]$Id = $alexId, [string]$Name = 'Alex Wilber', [string]$SignInName = 'alex@contoso.com', [string]$Mail = $SignInName, [hashtable]$Change = @{})
        $person = @{
            id = $Id; displayName = $Name; userPrincipalName = $SignInName; mail = $Mail; accountEnabled = $true; userType = 'Member'
            externalUserState = $null; usageLocation = 'US'
        }
        foreach ($key in $Change.Keys) { $person[$key] = $Change[$key] }
        return $person
    }
    function New-TestLicense {
        param([string]$Sku, [string[]]$Plan, [string]$State = 'Success')
        return @{ skuPartNumber = $Sku; servicePlans = @($Plan | ForEach-Object { @{ servicePlanName = $_; provisioningStatus = $State; appliesTo = 'User' } }) }
    }
    function New-TestSignIn {
        param([int]$Code = 0, [string]$Time = '2026-01-15T10:00:00Z', [string]$Resource = '00000007-0000-0000-c000-000000000000', [hashtable]$Change = @{})
        $row = @{
            createdDateTime = $Time; appId = '00000000-0000-0000-0000-00000000aaaa'; appDisplayName = 'Contoso app'; resourceId = $Resource; resourceDisplayName = 'Dataverse'
            ipAddress = '203.0.113.7'; status = @{ errorCode = $Code; failureReason = 'Reason from the service' }; location = @{ countryOrRegion = 'CA'; city = 'Contosoville' }
        }
        foreach ($key in $Change.Keys) { $row[$key] = $Change[$key] }
        return $row
    }
    function New-TestRole {
        param([string]$Name, [string]$RootId, [string]$Team)
        # The copy of the role in a business unit has its own ID.
        $row = @{ name = $Name; roleid = [guid]::NewGuid().ToString(); _parentrootroleid_value = $RootId }
        if ($Team) { $row['t_x002e_name'] = $Team }
        return $row
    }
    function New-TestUser {
        param([hashtable]$Change = @{})
        $row = @{
            systemuserid = $userRowId; domainname = 'alex@contoso.com'; azureactivedirectoryobjectid = $alexId; isdisabled = $false; accessmode = 0
            _businessunitid_value = '00000000-0000-0000-0000-0000000000e1'; "_businessunitid_value$label" = 'Contoso'
        }
        foreach ($key in $Change.Keys) { $row[$key] = $Change[$key] }
        return $row
    }
    function New-TestAdoUser {
        param([hashtable]$Level = @{}, [string]$Mail = 'alex@contoso.com', [string]$Project = 'D365 Implementation')
        $access = @{ licenseDisplayName = 'Basic'; status = 'active'; statusMessage = ''; accountLicenseType = 'express'; licensingSource = 'account' }
        foreach ($key in $Level.Keys) { $access[$key] = $Level[$key] }
        return @{
            id = $alexId; user = @{ mailAddress = $Mail; principalName = $Mail; displayName = 'Alex Wilber' }; accessLevel = $access; lastAccessedDate = '2026-01-10T08:00:00Z'
            projectEntitlements = @(@{ projectRef = @{ name = $Project }; group = @{ groupType = 'projectContributor'; displayName = 'Contributors' } })
        }
    }
    function Set-Answer { param([string]$Name, [object]$Response) $global:AccessTest.Answers[$Name] = $Response }
    function Save-TestConfig {
        param([scriptblock]$Change)
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        if ($Change) { & $Change $content }
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $path = Join-Path $folder 'd365-project.json'
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding utf8
        return Get-D365ProjectConfig -Path $path
    }
    # Name of the answer -> pattern of the decoded address. The first match counts.
    $routes = [ordered]@{
        people = '\Ahttps://graph\.microsoft\.com/v1\.0/users\?'; licenses = '/licenseDetails\?'; memberships = '/transitiveMemberOf(\?|\z)'; direct = '/memberOf\z'
        signins = '/auditLogs/signIns\?'; environment = '\Ahttps://api\.powerplatform\.com/environmentmanagement/environments/00000000-0000-0000-0000-000000000003\?'
        tables = '/EntityDefinitions\?'; organizations = '/organizations\?'
        roleUsers = '/systemusers\?.*systemuserroles_association/any'; roleTeams = '/teams\?.*teamroles_association/any'
        userById = '/systemusers\?.*\$filter=azureactivedirectoryobjectid eq'; userByAddress = '/systemusers\?.*\$filter=(domainname|internalemailaddress) eq'
        userAny = '/systemusers\?\$select=systemuserid\z'; allRoles = '/RetrieveAadUserRoles\('; directRoles = '/systemusers\([^)]+\)/systemuserroles_association'
        teams = '/teammembership_association'; teamRoles = '/teams\([^)]+\)/teamroles_association'
        apps = '/appmodules\?'; appRoles = '/appmoduleroles_association'
        foUsers = '/data/SystemUsers\?.*\$filter='; foAny = '/data/SystemUsers\?'; foRoles = '/data/SecurityUserRoles\?.*\$filter='; foRolesAny = '/data/SecurityUserRoles\?'
        bcGroup = '/settings/securitygroupaccess\z'; bcCompanies = '/api/v2\.0/companies\?'
        bcUsers = '/automation/v2\.0/companies\([^)]+\)/users\?.*\$filter='; bcAny = '/automation/v2\.0/companies\([^)]+\)/users\?'
        bcSets = '/users\([^)]+\)/userPermissions\z'; bcGroups = '/users\([^)]+\)/securityGroupMembers\z'
        ado = '\Ahttps://vsaex\.dev\.azure\.com/'
    }

    function Reset-World {
        # Alex, who has everything. Each test changes one thing.
        $global:AccessTest = @{ Routes = $routes; Requests = [System.Collections.Generic.List[string]]::new(); Methods = [System.Collections.Generic.List[string]]::new(); Answers = @{} }
        Set-Answer people (New-List (New-TestPerson))
        Set-Answer licenses (New-List (New-TestLicense 'DYN365_FINANCE' 'D365_Finance', 'POWERAPPS_DYN_APPS', 'EXCHANGE_S_FOUNDATION'), (New-TestLicense 'DYN365_BUSCENTRAL_ESSENTIAL' 'DYN365_FINANCIALS_BUSINESS'))
        Set-Answer memberships (New-List @{ '@odata.type' = '#microsoft.graph.group'; id = $groupId; displayName = 'Contoso UAT users' }, @{ '@odata.type' = '#microsoft.graph.group'; id = [guid]::NewGuid().ToString(); displayName = 'Private group' })
        Set-Answer direct (New-List @{ id = $groupId })
        Set-Answer signins (New-List (New-TestSignIn), (New-TestSignIn -Resource '00000015-0000-0000-c000-000000000000'), (New-TestSignIn -Resource '996def3d-b36c-4153-8607-a6fd3c01b89f'), (New-TestSignIn -Resource '499b84ac-1321-427f-aa17-267ca6975798'))
        Set-Answer environment (New-TestResponse -Body @{ id = '00000000-0000-0000-0000-000000000003'; displayName = 'Contoso UAT'; url = 'https://contoso-uat.crm.dynamics.com/'; securityGroupId = $groupId })
        Set-Answer organizations (New-List @{ restrictGuestUserAccess = $false })
        Set-Answer userById (New-List (New-TestUser))
        Set-Answer userByAddress (New-List)
        Set-Answer userAny (New-List @{ systemuserid = $userRowId }, @{ systemuserid = $basicRole })
        Set-Answer allRoles (New-List (New-TestRole 'Basic User' $basicRole), (New-TestRole 'Salesperson' $salesRole 'Contoso Sales'))
        Set-Answer directRoles (New-List)
        Set-Answer teams (New-List)
        Set-Answer teamRoles (New-List)
        Set-Answer apps (New-List @{ appmoduleid = '00000000-0000-0000-0000-0000000000f1'; name = 'Sales Hub'; uniquename = 'contoso_saleshub' })
        Set-Answer appRoles (New-List (New-TestRole 'Salesperson' $salesRole))
        Set-Answer foUsers (New-List @{ UserID = 'alex'; Alias = 'alex@contoso.com'; Enabled = $true; Company = 'USMF' })
        Set-Answer foAny (New-List @{ UserID = 'Admin' }, @{ UserID = 'megan' })
        Set-Answer foRoles (New-List @{ SecurityRoleIdentifier = 'SYSTEMUSER'; SecurityRoleName = 'System user'; AssignmentStatus = 'Enabled' }, @{ SecurityRoleIdentifier = 'LEDGERACCOUNTANT'; SecurityRoleName = 'Accountant'; AssignmentStatus = 'Enabled' })
        Set-Answer foRolesAny (New-List @{ SecurityRoleIdentifier = 'A' }, @{ SecurityRoleIdentifier = 'B' })
        Set-Answer bcGroup (New-TestResponse -Body @{ id = $groupId; displayName = 'Contoso BC users' })
        Set-Answer bcCompanies (New-List @{ id = '00000000-0000-0000-0000-000000000cc1'; name = 'CRONUS USA, Inc.'; displayName = 'CRONUS USA, Inc.' })
        Set-Answer bcUsers (New-List @{ userSecurityId = $userRowId; userName = 'ALEX'; state = 'Enabled'; expiryDate = '0001-01-01T00:00:00Z' })
        Set-Answer bcAny (New-List @{ userSecurityId = $userRowId }, @{ userSecurityId = $basicRole })
        Set-Answer bcSets (New-List @{ roleId = 'D365 BASIC'; company = '' }, @{ roleId = 'D365 SALES DOC, EDIT'; company = 'CRONUS USA, Inc.' })
        Set-Answer bcGroups (New-List)
        Set-Answer ado (New-TestResponse -Body @{ items = @(New-TestAdoUser); totalCount = 1; continuationToken = $null })
    }
    function Get-TestLayer { param($Result, [string]$Layer, [string]$System = '') return $Result.Layers | Where-Object { $_.Layer -eq $Layer -and $_.System -eq $System } }
    function Get-TestRequest { param([string]$Name) return @($global:AccessTest.Requests | Where-Object { $_ -match $routes[$Name] }) }
}

AfterAll { Remove-Variable -Name AccessTest -Scope Global -ErrorAction Ignore }

Describe 'The conclusion' {
    BeforeAll {
        function New-Row { param([string]$Layer, [string]$Status, [string]$System = 'Dataverse', [bool]$Needed = $true) New-AccessLayer -Layer $Layer -System $System -Status $Status -Detail "About $Layer." -Action "Do $Layer." -Link "https://learn.microsoft.com/$Layer" -Needed $Needed }
    }

    It 'names the first missing layer in the order that a person needs them, with what to do' {
        $answer = Get-AccessConclusion -System Dataverse -Layer (New-Row Roles missing), (New-Row License missing), (New-Row Account ok '')
        $answer.Conclusion | Should -Be 'missing layer'
        $answer.FirstMissing | Should -Be 'License'
        $answer.Action | Should -Be 'Do License.'
        $answer.Link | Should -BeLike 'https://learn.microsoft.com/*'
        $answer.Answer | Should -BeLike '*Also missing or blocked: Roles (missing)*'
    }

    It 'also names the layers before it that are not known' {
        $answer = Get-AccessConclusion -System Dataverse -Layer (New-Row License 'not read'), (New-Row Roles missing), (New-Row App 'not read')
        $answer.FirstMissing | Should -Be 'Roles'
        $answer.Answer | Should -BeLike '*Not known before it: License (not read).*'
        $answer.NotKnown | Should -Be 'License (not read), App (not read)'
    }

    It 'never says that the person has access: <Case>' -ForEach @(
        @{ Case = 'all ok'; Status = 'ok'; Expected = 'nothing missing found' }
        @{ Case = 'one not read'; Status = 'not read'; Expected = 'not proven' }
        @{ Case = 'one without data'; Status = 'no data'; Expected = 'not proven' }
    ) {
        $answer = Get-AccessConclusion -System Dataverse -Layer (New-Row Account ok ''), (New-Row User $Status)
        $answer.Conclusion | Should -Be $Expected
        $answer.Answer | Should -Not -Match '(?i)\bhas access'
        $answer.Answer | Should -Match 'no proof that the person can open it|doesn''t show that the person can open it'
        $answer.FirstMissing | Should -BeNullOrEmpty
    }

    It 'uses only the layers of the product, and not the ones that are only facts' {
        $answer = Get-AccessConclusion -System Dataverse -Layer (New-Row User missing FinanceOperations), (New-Row License missing Dataverse $false), (New-Row Account ok '')
        $answer.Conclusion | Should -Be 'nothing missing found'
    }

    It 'says that nothing was read when there is no layer' {
        (Get-AccessConclusion -System Dataverse -Layer @()).Conclusion | Should -Be 'not proven'
        $answer = Get-AccessConclusion -System Dataverse -Layer (New-Row Account 'not read' ''), (New-Row User 'not read')
        $answer.Conclusion | Should -Be 'not proven'
        $answer.Answer | Should -BeLike 'Nothing was read for Dataverse*'
    }
}

Describe 'Access of one person' {
    BeforeEach {
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $url = [uri]::UnescapeDataString($Uri.AbsoluteUri)
            $global:AccessTest.Requests.Add($url)
            $global:AccessTest.Methods.Add($Method)
            $name = $global:AccessTest.Routes.get_Keys() | Where-Object { $url -match $global:AccessTest.Routes[$_] } | Select-Object -First 1
            if (-not $name) { throw "unexpected request to $url" }
            if ($name -eq 'tables') {
                $null = $url -match "EntitySetName eq '(?<set>[^']+)'"
                return [pscustomobject]@{ StatusCode = 200; Content = "{`"value`":[{`"EntitySetName`":`"$($Matches.set)`"}]}"; Headers = @{ 'Content-Type' = @('application/json') } }
            }
            $answer = $global:AccessTest.Answers[$name]
            if ($answer -is [scriptblock]) { return & $answer $url }
            return $answer
        }
        Reset-World
        $config = Save-TestConfig
        $uat = @{ Config = $config; Person = 'alex@contoso.com'; Environment = 'UAT' }
        $bc = @{ Config = $config; Person = 'alex@contoso.com'; Environment = 'BC UAT' }
        $devOps = @{ Config = $config; Person = 'alex@contoso.com'; AzureDevOps = $true }
    }

    Context 'A person who has everything' {
        It 'finds nothing missing, reads every layer and sends only GET' {
            $result = Get-D365UserAccess @uat -App 'Sales Hub'
            $result.Note | Should -BeNullOrEmpty
            $result.Status | Should -Be 'ok'
            $result.Person | Should -Be 'Alex Wilber (alex@contoso.com)'
            $result.Conclusions.System | Should -Be @('Dataverse', 'FinanceOperations')
            $result.Conclusions.Conclusion | Should -Be @('nothing missing found', 'nothing missing found')
            ($result.Layers | Where-Object Needed).Status | Select-Object -Unique | Should -Be 'ok'
            $result.ReadAs | Should -Be 'service (d365-service@contoso.com), personal (consultant@contoso.com)'
            $global:AccessTest.Methods | Select-Object -Unique | Should -Be 'GET'
        }

        It 'gives the same answer with the JSON reader of PowerShell 7.4' {
            InModuleScope D365Skills { $script:JsonKeepsDateText = $false }
            try {
                foreach ($options in $uat, $bc, $devOps) {
                    $result = Get-D365UserAccess @options
                    $result.Status | Should -Be 'ok'
                    $result.Conclusions.Conclusion | Select-Object -Unique | Should -Be 'nothing missing found'
                }
            } finally { InModuleScope D365Skills { $script:JsonKeepsDateText = (Get-Command -Name ConvertFrom-Json).Parameters.ContainsKey('DateKind') } }
        }

        It 'uses the administrator for the directory and the data account for the products' {
            $layers = (Get-D365UserAccess @uat).Layers
            ($layers | Where-Object Layer -In 'Account', 'License', 'Environment group', 'Sign-in').ReadAs | Select-Object -Unique | Should -Be 'service (d365-service@contoso.com)'
            ($layers | Where-Object Layer -In 'User', 'Roles').ReadAs | Select-Object -Unique | Should -Be 'personal (consultant@contoso.com)'
        }

        It 'never reads a user by the key that adds the person to the environment' {
            $null = Get-D365UserAccess @uat
            $global:AccessTest.Requests | Where-Object { $_ -match 'systemusers?\(azureactivedirectoryobjectid' } | Should -BeNullOrEmpty
            @(Get-TestRequest userById).Count | Should -Be 1
        }

        It 'shows no other group, no network address and no city' {
            Set-Answer signins (New-List (New-TestSignIn -Code 53003))
            $text = Get-D365UserAccess @uat | ConvertTo-Json -Depth 6
            $text | Should -Not -Match 'Private group|203\.0\.113\.7|Contosoville'
        }

        It 'checks only the product that was asked for' {
            $result = Get-D365UserAccess @uat -System FinanceOperations
            $result.Conclusions.System | Should -Be 'FinanceOperations'
            # No group limits F&O here, so the groups of the person aren't read either.
            $global:AccessTest.Requests | Where-Object { $_ -match 'crm\.dynamics\.com|api\.bap|emberOf' } | Should -BeNullOrEmpty
        }

        It 'gives the reason as the status when nothing could be read' {
            Mock -ModuleName D365Skills Get-D365AccessToken { throw (New-D365Error -Status 'network-rule' -Message 'This country is not allowed.') }
            $result = Get-D365UserAccess @uat
            $result.Status | Should -Be 'network-rule'
            $result.Conclusions.Conclusion | Select-Object -Unique | Should -Be 'not proven'
            $global:AccessTest.Requests.Count | Should -Be 0
        }
    }

    Context 'Finding the person' {
        It 'shows several matches and reads nothing else' {
            Set-Answer people (New-List (New-TestPerson), (New-TestPerson -Id $meganId -Name 'Alex Wilson' -SignInName 'alexw@contoso.com'))
            $result = Get-D365UserAccess -Config $config -Person 'Alex' -Environment 'UAT'
            $result.Status | Should -Be 'several-found'
            $result.People.SignInName | Should -Be @('alex@contoso.com', 'alexw@contoso.com')
            $result.Layers.Count | Should -Be 0
            $global:AccessTest.Requests.Count | Should -Be 1
        }

        It 'takes the full name when only one person has exactly this name' {
            Set-Answer people (New-List (New-TestPerson), (New-TestPerson -Id $meganId -Name 'Alex Wilberforce' -SignInName 'alexw@contoso.com'))
            (Get-D365UserAccess -Config $config -Person 'Alex Wilber' -Environment 'UAT').Person | Should -BeLike 'Alex Wilber (*'
        }

        It 'does not choose from a list that has more people' {
            Set-Answer people (New-TestResponse -Body @{ value = @(New-TestPerson); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?$skiptoken=x' })
            (Get-D365UserAccess -Config $config -Person 'Alex Wilber' -Environment 'UAT').Status | Should -Be 'several-found'
            $global:AccessTest.Requests.Count | Should -Be 1
        }

        It 'shows an own account and a guest account of the same person' {
            Set-Answer people (New-List (New-TestPerson), (New-TestPerson -Id $meganId -SignInName 'alex_fabrikam.com#EXT#@contoso.onmicrosoft.com' -Mail 'alex@fabrikam.com' -Change @{ userType = 'Guest' }))
            $result = Get-D365UserAccess -Config $config -Person 'Alex Wilber' -Environment 'UAT'
            $result.Status | Should -Be 'several-found'
            $result.People.Type | Should -Be @('Member', 'Guest')
        }

        It 'encodes quotes and signs in the name, so that the filter stays one filter' {
            Set-Answer people (New-List)
            $null = Get-D365UserAccess -Config $config -Person "O'Brien&`$top=999#x" -Environment 'UAT'
            Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 1 -Exactly -ParameterFilter { $Uri.AbsoluteUri.Contains('O%27%27Brien%26%24top%3D999%23x') -and -not $Uri.Fragment }
        }

        It 'stops when nobody has this name' {
            Set-Answer people (New-List)
            $result = Get-D365UserAccess -Config $config -Person 'Nobody' -Environment 'UAT'
            $result.Status | Should -Be 'not-found'
            $result.Conclusions.Count | Should -Be 0
        }

        It 'says that the account is missing for an address that the directory does not know' {
            Set-Answer people (New-List)
            Set-Answer userById (New-List)
            Set-Answer foUsers (New-List)
            $result = Get-D365UserAccess @uat
            $result.Conclusions[0].FirstMissing | Should -Be 'Account'
            (Get-TestLayer $result 'License').Status | Should -Be 'not read'
        }

        It 'still checks the products by address when the directory can not be read: HTTP <Code>' -ForEach @(@{ Code = 403; Reason = 'access-denied' }, @{ Code = 401; Reason = 'sign-in-required' }, @{ Code = 429; Reason = 'failed' }) {
            Set-Answer people (New-TestResponse -StatusCode $Code -Body @{ error = @{ message = 'No.' } })
            Set-Answer userByAddress (New-List (New-TestUser))
            Set-Answer directRoles (New-List (New-TestRole 'Basic User' $basicRole))
            $result = Get-D365UserAccess @uat
            $result.Status | Should -Be 'incomplete'
            (Get-TestLayer $result 'Account').Status | Should -Be 'not read'
            (Get-TestLayer $result 'Account').Reason | Should -Be $Reason
            (Get-TestLayer $result 'User' 'Dataverse').Status | Should -Be 'ok'
            $result.Conclusions.Conclusion | Select-Object -Unique | Should -Be 'not proven'
        }

        It 'stops for a bare name when the directory can not be read' {
            Set-Answer people (New-TestResponse -StatusCode 403)
            $result = Get-D365UserAccess -Config $config -Person 'Alex Wilber' -Environment 'UAT'
            $result.Status | Should -Be 'access-denied'
            $result.Layers.Count | Should -Be 0
        }
    }

    Context 'Account, invitation and sign-in' {
        It 'names a disabled account first, whatever else is missing' {
            Set-Answer people (New-List (New-TestPerson -Change @{ accountEnabled = $false }))
            Set-Answer licenses (New-List)
            $result = Get-D365UserAccess @uat
            $result.Conclusions.FirstMissing | Select-Object -Unique | Should -Be 'Account'
        }

        It 'does not guess when the answer has no accountEnabled' {
            Set-Answer people (New-List (New-TestPerson -Change @{ accountEnabled = $null }))
            (Get-TestLayer (Get-D365UserAccess @uat) 'Account').Status | Should -Be 'no data'
        }

        It 'names an invitation that was not accepted' {
            Set-Answer people (New-List (New-TestPerson -SignInName 'alex_fabrikam.com#EXT#@contoso.onmicrosoft.com' -Mail 'alex@fabrikam.com' -Change @{ userType = 'Guest'; externalUserState = 'PendingAcceptance' }))
            $result = Get-D365UserAccess -Config $config -Person 'alex@fabrikam.com' -Environment 'UAT'
            $result.Conclusions[0].FirstMissing | Should -Be 'Invitation'
            $result.Conclusions[0].Action | Should -BeLike '*accepts the invitation*'
        }

        It 'explains a sign-in that Conditional Access blocked, with the country and the policy' {
            Set-Answer signins (New-List (New-TestSignIn -Code 53003 -Change @{ appliedConditionalAccessPolicies = @(@{ displayName = 'US only'; result = 'failure' }, @{ displayName = 'Other'; result = 'notApplied' }) }))
            $result = Get-D365UserAccess @uat
            $result.Conclusions[0].FirstMissing | Should -Be 'Sign-in'
            $result.Conclusions[0].Answer | Should -BeLike '*53003*blocked by Conditional Access*Country: CA. Policy: US only.*'
            $result.Failures[0].Code | Should -Be 53003
            # The block was for Dataverse. For F&O, nothing is known.
            (Get-TestLayer $result 'Sign-in' 'FinanceOperations').Status | Should -Be 'no data'
        }

        It 'does not count a failure before a good sign-in' {
            Set-Answer signins (New-List (New-TestSignIn -Time '2026-01-15T11:00:00Z'), (New-TestSignIn -Code 50126 -Time '2026-01-15T10:00:00Z'))
            $result = Get-D365UserAccess @uat
            (Get-TestLayer $result 'Sign-in' 'Dataverse').Status | Should -Be 'ok'
            $result.Failures.Count | Should -Be 1
        }

        It 'never puts a mistake of the person before something that an administrator must fix: code <Code>' -ForEach @(@{ Code = 50126 }, @{ Code = 50074 }, @{ Code = 999999 }) {
            Set-Answer signins (New-List (New-TestSignIn -Code $Code))
            Set-Answer licenses (New-List)
            Set-Answer userById (New-List)
            (Get-D365UserAccess @uat -System Dataverse).Conclusions[0].FirstMissing | Should -Be 'License'
        }

        It 'gives a wrong password as a hint when nothing else is missing' {
            Set-Answer signins (New-List (New-TestSignIn -Code 50126))
            $answer = (Get-D365UserAccess @uat -System Dataverse).Conclusions[0]
            $answer.Conclusion | Should -Be 'not proven'
            $answer.Answer | Should -BeLike '*A hint: The newest sign-in*50126: wrong user name or password*'
            $answer.Action | Should -BeLike '*resets the password*'
        }

        It 'does not take the question "Stay signed in?" for a failure' {
            Set-Answer signins (New-List (New-TestSignIn -Code 50140))
            $result = Get-D365UserAccess @uat
            (Get-TestLayer $result 'Sign-in' 'Dataverse').Status | Should -Be 'ok'
            $result.Failures.Count | Should -Be 0
        }

        It 'shows the text of the service for a code that it does not know' {
            Set-Answer signins (New-List (New-TestSignIn -Code 999999))
            (Get-D365UserAccess @uat).Failures[0].Meaning | Should -Be 'Reason from the service'
        }

        It 'does not take an empty log for a good sign-in' {
            Set-Answer signins (New-List)
            $result = Get-D365UserAccess @uat
            (Get-TestLayer $result 'Sign-in' 'Dataverse').Status | Should -Be 'no data'
            $result.Conclusions[0].Conclusion | Should -Be 'not proven'
        }

        It 'says which role the log needs' {
            Set-Answer signins (New-TestResponse -StatusCode 403)
            $layer = Get-TestLayer (Get-D365UserAccess @uat) 'Sign-in'
            $layer.Status | Should -Be 'not read'
            $layer.Detail | Should -BeLike '*P1 or P2*Reports Reader*'
        }
    }

    Context 'Licenses' {
        It 'shows the readable name and the license, and no judgement' {
            $layer = Get-TestLayer (Get-D365UserAccess @uat) 'License' 'FinanceOperations'
            $layer.Detail | Should -BeLike 'Assigned: Dynamics 365 Finance ?DYN365_FINANCE?. This is what is assigned, not whether it is enough*'
        }

        It 'does not name a missing license as the reason when the user is enabled and has a role' {
            Set-Answer licenses (New-List)
            $result = Get-D365UserAccess @uat -System Dataverse
            (Get-TestLayer $result 'License' 'Dataverse').Status | Should -Be 'missing'
            $result.Conclusions[0].Conclusion | Should -Be 'nothing missing found'
        }

        It 'names a missing license when the user is missing too' {
            Set-Answer licenses (New-List)
            Set-Answer userById (New-List)
            $result = Get-D365UserAccess @uat -System Dataverse
            $result.Conclusions[0].FirstMissing | Should -Be 'License'
        }

        It 'counts a missing F&O license only in production' {
            Set-Answer licenses (New-List)
            (Get-D365UserAccess @uat -System FinanceOperations).Conclusions[0].Conclusion | Should -Be 'nothing missing found'
            (Get-D365UserAccess -Config $config -Person 'alex@contoso.com' -Environment 'PROD' -System FinanceOperations).Conclusions[0].FirstMissing | Should -Be 'License'
        }

        It 'finds a part of the license that is turned off' {
            Set-Answer licenses (New-List (New-TestLicense 'DYN365_BUSCENTRAL_ESSENTIAL' 'DYN365_FINANCIALS_BUSINESS' 'Disabled'))
            $result = Get-D365UserAccess @bc
            $result.Conclusions[0].FirstMissing | Should -Be 'License'
            $result.Conclusions[0].Answer | Should -BeLike '*isn''t active: Business Central Essentials*Disabled*'
        }

        It 'does not call a license missing when it has a plan that it does not know' {
            Set-Answer licenses (New-List (New-TestLicense 'DYN365_NEW_THING' 'DYN365_NEW_THING'))
            $layer = Get-TestLayer (Get-D365UserAccess @bc) 'License' 'BusinessCentral'
            $layer.Status | Should -Be 'no data'
            $layer.Detail | Should -BeLike '*DYN365_NEW_THING*'
        }

        It 'understands a license for another product, also when one of its parts is unknown' {
            Set-Answer licenses (New-List (New-TestLicense 'DYN365_ENTERPRISE_CUSTOMER_SERVICE' 'DYN365_ENTERPRISE_CUSTOMER_SERVICE', 'D365_CSI_EMBED_CSEnterprise'))
            $result = Get-D365UserAccess -Config $config -Person 'alex@contoso.com' -Environment 'PROD' -System FinanceOperations
            $result.Conclusions[0].FirstMissing | Should -Be 'License'
        }

        It 'does not count Power Apps from Microsoft 365 as a license for Dataverse, and says so' {
            Set-Answer licenses (New-List (New-TestLicense 'ENTERPRISEPACK' 'POWERAPPS_O365_P2', 'DYN365_CDS_O365_P2'))
            $layer = Get-TestLayer (Get-D365UserAccess @uat) 'License' 'Dataverse'
            $layer.Status | Should -Be 'missing'
            $layer.Detail | Should -BeLike '*only Power Apps from Microsoft 365*'
        }

        It 'does not take an answer without service plans for "no license"' {
            Set-Answer licenses (New-List @{ skuPartNumber = 'DYN365_FINANCE' })
            (Get-TestLayer (Get-D365UserAccess @uat) 'License').Status | Should -Be 'not read'
        }
    }

    Context 'The group of the environment' {
        It 'names the group when the person is not in it' {
            Set-Answer memberships (New-List)
            $result = Get-D365UserAccess @uat -System Dataverse
            $result.Conclusions[0].FirstMissing | Should -Be 'Environment group'
            $result.Conclusions[0].Action | Should -BeLike "*$groupId*"
        }

        It 'reads every page before it says "not a member"' {
            Set-Answer memberships { param($Url) if ($Url -match 'skiptoken') { New-List @{ id = $groupId } } else { New-TestResponse -Body @{ value = @(@{ id = $alexId }); '@odata.nextLink' = "https://graph.microsoft.com/v1.0/users/$alexId/transitiveMemberOf?`$skiptoken=x" } } }
            (Get-TestLayer (Get-D365UserAccess @uat) 'Environment group' 'Dataverse').Status | Should -Be 'ok'
        }

        It 'does not say "not a member" when a page was not read' {
            Set-Answer memberships (New-TestResponse -Body @{ value = @(@{ id = $alexId }); '@odata.nextLink' = 'https://other.example.com/x' })
            (Get-TestLayer (Get-D365UserAccess @uat) 'Environment group' 'Dataverse').Status | Should -Be 'not read'
        }

        It 'says that a member of a group inside the group is added only when the person opens the environment' {
            Set-Answer direct (New-List)
            (Get-TestLayer (Get-D365UserAccess @uat) 'Environment group' 'Dataverse').Detail | Should -BeLike '*only through another group*'
        }

        It 'lets a Power Platform Administrator in without the group, but not a Dynamics 365 Administrator' {
            Set-Answer memberships (New-List @{ id = $alexId; roleTemplateId = '11648597-926c-4cf3-9c36-bcebb0ba8dcc' })
            (Get-TestLayer (Get-D365UserAccess @uat) 'Environment group' 'Dataverse').Status | Should -Be 'ok'
            Set-Answer memberships (New-List @{ id = $alexId; roleTemplateId = '44367163-eba1-44c3-98af-f5787879f96a' })
            (Get-TestLayer (Get-D365UserAccess @uat) 'Environment group' 'Dataverse').Status | Should -Be 'missing'
        }

        It 'tells "<Case>" apart' -ForEach @(
            @{ Case = 'the empty group'; Change = @{ securityGroupId = '00000000-0000-0000-0000-000000000000' }; Status = 'ok' }
            @{ Case = 'an answer without a group'; Change = @{}; Status = 'ok' }
            @{ Case = 'an ID of another environment'; Change = @{ url = 'https://fabrikam.crm.dynamics.com/' }; Status = 'not read' }
            @{ Case = 'another form of answer'; Change = @{ id = $null }; Status = 'not read' }
            @{ Case = 'an environment that this account does not see'; Change = $null; Status = 'not read' }
        ) {
            $body = @{ id = '00000000-0000-0000-0000-000000000003'; url = 'https://contoso-uat.crm.dynamics.com/' }
            foreach ($key in $Change ? $Change.Keys : @()) { if ($null -eq $Change[$key]) { $body.Remove($key) } else { $body[$key] = $Change[$key] } }
            Set-Answer environment ($null -eq $Change ? (New-TestResponse -StatusCode 404) : (New-TestResponse -Body $body))
            (Get-TestLayer (Get-D365UserAccess @uat) 'Environment group' 'Dataverse').Status | Should -Be $Status
        }

        It 'shows the name of the group of the environment, and of no other group' {
            $text = Get-D365UserAccess @uat | ConvertTo-Json -Depth 8
            $text | Should -BeLike "*'Contoso UAT users' ($groupId)*"
            $text | Should -Not -BeLike '*Private group*'
        }

        It 'tells "no group" (HTTP 204) from an environment that can not be read (HTTP 404) in Business Central' {
            Set-Answer bcGroup (New-TestResponse -StatusCode 204)
            $layer = Get-TestLayer (Get-D365UserAccess @bc) 'Environment group' 'BusinessCentral'
            $layer.Status | Should -Be 'ok'
            $layer.Detail | Should -BeLike '*not limited to a group*'
            Set-Answer bcGroup (New-TestResponse -StatusCode 404)
            $layer = Get-TestLayer (Get-D365UserAccess @bc) 'Environment group' 'BusinessCentral'
            $layer.Status | Should -Be 'not read'
            $layer.Detail | Should -BeLike '*Business Central Administrator*'
        }
    }

    Context 'Dataverse' {
        It 'names a person who is not a user' {
            Set-Answer userById (New-List)
            $result = Get-D365UserAccess @uat -System Dataverse -App 'Sales Hub'
            $result.Conclusions[0].FirstMissing | Should -Be 'User'
            (Get-TestLayer $result 'Roles' 'Dataverse').Status | Should -Be 'not read'
            (Get-TestLayer $result 'App' 'Dataverse').Status | Should -Be 'not read'
            @(Get-TestRequest allRoles).Count | Should -Be 0
        }

        It 'does not say "not a user" when the account sees only itself' {
            Set-Answer userById (New-List)
            Set-Answer userAny (New-List @{ systemuserid = $userRowId })
            $result = Get-D365UserAccess @uat -System Dataverse
            (Get-TestLayer $result 'User' 'Dataverse').Status | Should -Be 'not read'
            $result.Conclusions[0].Conclusion | Should -Be 'not proven'
        }

        It 'finds a user that belongs to an older account of the same person' {
            Set-Answer userById (New-List)
            Set-Answer userByAddress (New-List (New-TestUser -Change @{ azureactivedirectoryobjectid = $meganId }))
            $layer = Get-TestLayer (Get-D365UserAccess @uat) 'User' 'Dataverse'
            $layer.Status | Should -Be 'blocked'
            $layer.Detail | Should -BeLike "*another account*$meganId*"
        }

        It 'reads the state of the user: <Case>' -ForEach @(
            @{ Case = 'disabled'; Change = @{ isdisabled = $true }; Status = 'blocked'; Text = '*is disabled*' }
            @{ Case = 'administrative access'; Change = @{ accessmode = 1 }; Status = 'blocked'; Text = '*Administrative*not the apps*' }
            @{ Case = 'non-interactive'; Change = @{ accessmode = 4 }; Status = 'blocked'; Text = '*Non-interactive*' }
            @{ Case = 'read'; Change = @{ accessmode = 2 }; Status = 'ok'; Text = '*Access mode: Read. Business unit: Contoso*' }
            @{ Case = 'a changed answer'; Change = @{ isdisabled = $null }; Status = 'no data'; Text = '*doesn''t say*' }
        ) {
            Set-Answer userById (New-List (New-TestUser -Change $Change))
            $layer = Get-TestLayer (Get-D365UserAccess @uat) 'User' 'Dataverse'
            $layer.Status | Should -Be $Status
            $layer.Detail | Should -BeLike $Text
        }

        It 'shows direct roles and roles through teams' {
            (Get-TestLayer (Get-D365UserAccess @uat) 'Roles' 'Dataverse').Detail | Should -Be 'Basic User; Salesperson (team Contoso Sales).'
        }

        It 'shows a role that the person has directly, also when the service names only the team' {
            Set-Answer directRoles (New-List (New-TestRole 'Salesperson' $salesRole))
            (Get-TestLayer (Get-D365UserAccess @uat) 'Roles' 'Dataverse').Detail | Should -Be 'Basic User; Salesperson; Salesperson (team Contoso Sales).'
        }

        It 'says that the list may be a part when the direct roles could not be read' {
            Set-Answer directRoles (New-TestResponse -StatusCode 403)
            (Get-TestLayer (Get-D365UserAccess @uat) 'Roles' 'Dataverse').Detail | Should -BeLike 'Basic User; Salesperson (team Contoso Sales).*may be missing in this list*'
        }

        It 'says "no role" only after two different reads' {
            Set-Answer allRoles (New-List)
            $result = Get-D365UserAccess @uat -System Dataverse
            $result.Conclusions[0].FirstMissing | Should -Be 'Roles'
            @(Get-TestRequest directRoles).Count | Should -Be 1
            @(Get-TestRequest teams).Count | Should -Be 1
        }

        It 'does not say "no role" when one of the reads failed' {
            Set-Answer allRoles (New-TestResponse -StatusCode 403)
            (Get-TestLayer (Get-D365UserAccess @uat) 'Roles' 'Dataverse').Status | Should -Be 'not read'
        }

        It 'reads the teams one by one when the function fails, and says that the list may be a part' {
            Set-Answer allRoles (New-TestResponse -StatusCode 403)
            Set-Answer teams (New-List @{ teamid = $groupId; name = 'Contoso Sales' })
            Set-Answer teamRoles (New-List (New-TestRole 'Salesperson' $salesRole))
            $result = Get-D365UserAccess @uat
            $layer = Get-TestLayer $result 'Roles' 'Dataverse'
            $layer.Detail | Should -BeLike 'Salesperson (team Contoso Sales).*may be missing in this list*'
            $result.Status | Should -Be 'incomplete'
        }

        It 'checks a guest against the setting for guests' {
            Set-Answer people (New-List (New-TestPerson -SignInName 'alex_fabrikam.com#EXT#@contoso.onmicrosoft.com' -Mail 'alex@fabrikam.com' -Change @{ userType = 'Guest'; externalUserState = 'Accepted' }))
            Set-Answer organizations (New-List @{ restrictGuestUserAccess = $true })
            $result = Get-D365UserAccess -Config $config -Person 'alex@fabrikam.com' -Environment 'UAT' -System Dataverse
            $result.Conclusions[0].FirstMissing | Should -Be 'Guest setting'
        }

        It 'never shows an answer without a list as "no user": <Text>' -ForEach @(@{ Text = '{"error":"x"}' }, @{ Text = '{"value":null}' }, @{ Text = '{"value":["x"]}' }) {
            Set-Answer userById (New-TestResponse -Text $Text)
            (Get-TestLayer (Get-D365UserAccess @uat) 'User' 'Dataverse').Status | Should -Be 'not read'
        }
    }

    Context 'Apps' {
        It 'compares the roles by their root, not by the ID of the copy' {
            (Get-TestLayer (Get-D365UserAccess @uat -App 'Sales Hub') 'App' 'Dataverse').Status | Should -Be 'ok'
        }

        It 'names the roles of the app when the person has none of them' {
            Set-Answer allRoles (New-List (New-TestRole 'Basic User' $basicRole))
            $result = Get-D365UserAccess @uat -App 'Sales Hub' -System Dataverse
            $result.Conclusions[0].FirstMissing | Should -Be 'App'
            $result.Conclusions[0].Answer | Should -BeLike '*shared with these roles: Salesperson*'
        }

        It 'knows the roles that open every app' {
            Set-Answer allRoles (New-List (New-TestRole 'System Administrator' $adminRole))
            (Get-TestLayer (Get-D365UserAccess @uat -App 'Sales Hub') 'App' 'Dataverse').Status | Should -Be 'ok'
        }

        It 'does not say anything about a canvas app' {
            Set-Answer apps (New-List)
            $layer = Get-TestLayer (Get-D365UserAccess @uat -App 'Contoso Expenses') 'App' 'Dataverse'
            $layer.Status | Should -Be 'not read'
            $layer.Detail | Should -BeLike '*canvas app*no REST API*'
        }

        It 'shows who can open an app, and marks a role that was not read' {
            Set-Answer appRoles (New-List (New-TestRole 'Salesperson' $salesRole), (New-TestRole 'Basic User' $basicRole))
            Set-Answer roleUsers { param($Url) if ($Url.Contains($salesRole)) { New-List @{ fullname = 'Alex Wilber'; domainname = 'alex@contoso.com' } } else { New-TestResponse -StatusCode 403 } }
            Set-Answer roleTeams (New-List @{ name = 'Contoso Sales' })
            $result = Get-D365AppAccess -Config $config -Environment 'UAT' -App 'Sales Hub'
            $result.Status | Should -Be 'incomplete'
            $sales = $result.Roles | Where-Object Role -EQ 'Salesperson'
            $sales.Users | Should -Be 'Alex Wilber <alex@contoso.com>'
            $sales.Teams | Should -Be 'Contoso Sales'
            ($result.Roles | Where-Object Role -EQ 'Basic User').Users | Should -BeLike 'not read*'
        }
    }

    Context 'F&O' {
        It 'finds a guest by the home address' {
            Set-Answer people (New-List (New-TestPerson -SignInName 'alex_fabrikam.com#EXT#@contoso.onmicrosoft.com' -Mail '' -Change @{ userType = 'Guest'; externalUserState = 'Accepted' }))
            $null = Get-D365UserAccess -Config $config -Person 'alex@fabrikam.com' -Environment 'UAT' -System FinanceOperations
            @(Get-TestRequest foUsers)[0] | Should -BeLike "*Alias eq 'alex@fabrikam.com'*"
        }

        It 'never reads all users' {
            Set-Answer foUsers (New-List)
            $result = Get-D365UserAccess @uat -System FinanceOperations
            $result.Conclusions[0].FirstMissing | Should -Be 'User'
            foreach ($url in Get-TestRequest foAny | Where-Object { $_ -notmatch '\$filter=' }) { $url | Should -Match '\$top=3&\$select=UserID\z' }
        }

        It 'reads the state of the user: <Case>' -ForEach @(
            @{ Case = 'false'; Enabled = $false; Status = 'blocked' }, @{ Case = 'No'; Enabled = 'No'; Status = 'blocked' }
            @{ Case = 'Yes'; Enabled = 'Yes'; Status = 'ok' }, @{ Case = 'another word'; Enabled = 'Maybe'; Status = 'no data' }
        ) {
            Set-Answer foUsers (New-List @{ UserID = 'alex'; Enabled = $Enabled; Company = 'USMF' })
            (Get-TestLayer (Get-D365UserAccess @uat) 'User' 'FinanceOperations').Status | Should -Be $Status
        }

        It 'does not count a role that is not active' {
            Set-Answer foRoles (New-List @{ SecurityRoleIdentifier = 'X'; SecurityRoleName = 'Accountant'; AssignmentStatus = 'Disabled' })
            $layer = Get-TestLayer (Get-D365UserAccess @uat) 'Roles' 'FinanceOperations'
            $layer.Status | Should -Be 'missing'
            $layer.Detail | Should -BeLike '*not active: Accountant (Disabled)*'
        }

        It 'says that the person link is not read, without guessing the name of an entity' {
            $result = Get-D365UserAccess @uat -System FinanceOperations
            (Get-TestLayer $result 'Person link' 'FinanceOperations').Status | Should -Be 'not read'
            $result.Conclusions[0].Conclusion | Should -Be 'nothing missing found'
            $result.Status | Should -Be 'ok'
        }

        It 'shows both layers as not read when the account is not a user in F&O' {
            foreach ($name in 'foUsers', 'foRoles') { Set-Answer $name (New-TestResponse -StatusCode 401) }
            $layers = (Get-D365UserAccess @uat -System FinanceOperations).Layers | Where-Object System -EQ 'FinanceOperations'
            ($layers | Where-Object Layer -In 'User', 'Roles').Status | Select-Object -Unique | Should -Be 'not read'
        }

        It 'never says that there is no user when the user was not read: <System>' -ForEach @(
            @{ System = 'FinanceOperations'; Answer = 'foUsers' }, @{ System = 'Dataverse'; Answer = 'userById' }, @{ System = 'BusinessCentral'; Answer = 'bcUsers' }
        ) {
            Set-Answer $Answer (New-TestResponse -StatusCode 403)
            $where = $System -eq 'BusinessCentral' ? $bc : $uat
            $layer = Get-TestLayer (Get-D365UserAccess @where -System $System) 'Roles' $System
            $layer.Status | Should -Be 'not read'
            $layer.Detail | Should -BeLike 'access-denied: The user was not read*'
            $layer.Detail | Should -Not -BeLike '*no *user*'
        }
    }

    Context 'Business Central' {
        It 'finds nothing missing for a person who has everything' {
            $result = Get-D365UserAccess @bc
            $result.Note | Should -BeNullOrEmpty
            $result.Conclusions[0].Conclusion | Should -Be 'nothing missing found'
            (Get-TestLayer $result 'Roles' 'BusinessCentral').Detail | Should -BeLike '*D365 BASIC (all companies); D365 SALES DOC, EDIT (CRONUS USA, Inc.)*'
        }

        It 'reads the state of the user: <Case>' -ForEach @(
            @{ Case = 'disabled'; Change = @{ state = 'Disabled' }; Status = 'blocked' }
            @{ Case = 'expired'; Change = @{ expiryDate = '2020-01-01T00:00:00Z' }; Status = 'blocked' }
            @{ Case = 'another state'; Change = @{ state = 'New' }; Status = 'no data' }
        ) {
            $row = @{ userSecurityId = $userRowId; userName = 'ALEX'; state = 'Enabled'; expiryDate = '0001-01-01T00:00:00Z' }
            foreach ($key in $Change.Keys) { $row[$key] = $Change[$key] }
            Set-Answer bcUsers (New-List $row)
            (Get-TestLayer (Get-D365UserAccess @bc) 'User' 'BusinessCentral').Status | Should -Be $Status
        }

        It 'names a missing user, and searches by email and full name only' {
            Set-Answer bcUsers (New-List)
            $result = Get-D365UserAccess @bc
            $result.Conclusions[0].FirstMissing | Should -Be 'User'
            @(Get-TestRequest bcUsers).Count | Should -Be 2
        }

        It 'takes the first company when the configuration has none' {
            $config = Save-TestConfig { param($Content) $Content.environments[2].Remove('bcCompany') }
            (Get-D365UserAccess -Config $config -Person 'alex@contoso.com' -Environment 'BC UAT').Conclusions[0].Conclusion | Should -Be 'nothing missing found'
        }

        It 'says "no permission set" only when the groups were read too' {
            Set-Answer bcSets (New-List)
            (Get-TestLayer (Get-D365UserAccess @bc) 'Roles' 'BusinessCentral').Status | Should -Be 'missing'
            Set-Answer bcGroups (New-TestResponse -StatusCode 403)
            (Get-TestLayer (Get-D365UserAccess @bc) 'Roles' 'BusinessCentral').Status | Should -Be 'not read'
        }
    }

    Context 'Azure DevOps' {
        It 'shows the access level and the project, and checks no environment' {
            $result = Get-D365UserAccess @devOps
            $result.Conclusions.System | Should -Be 'AzureDevOps'
            $result.Conclusions[0].Conclusion | Should -Be 'nothing missing found'
            (Get-TestLayer $result 'User' 'AzureDevOps').Detail | Should -BeLike '*access level Basic, status active*Last used: 2026-01-10*'
            (Get-TestLayer $result 'Project' 'AzureDevOps').Detail | Should -BeLike '*D365 Implementation (Contributors)*'
            $global:AccessTest.Requests | Where-Object { $_ -match 'dynamics\.com|api\.bap|licenseDetails' } | Should -BeNullOrEmpty
        }

        It 'finds a subscription that expired' {
            Set-Answer ado (New-TestResponse -Body @{ items = @(New-TestAdoUser -Level @{ status = 'expired'; statusMessage = 'Subscription expired'; licenseDisplayName = 'Visual Studio Enterprise subscription' }) })
            $result = Get-D365UserAccess @devOps
            $result.Conclusions[0].FirstMissing | Should -Be 'User'
            $result.Conclusions[0].Answer | Should -BeLike '*Azure DevOps says: Subscription expired.*'
            $result.Conclusions[0].Action | Should -BeLike '*Basic*'
        }

        It 'does not take a similar address for the person' {
            Set-Answer ado { param($Url) if ($Url -match "'alex@contoso.com'") { New-TestResponse -Body @{ items = @(New-TestAdoUser -Mail 'notalex@contoso.com') } } else { New-TestResponse -Body @{ items = @(New-TestAdoUser -Mail 'consultant@partner.example') } } }
            $result = Get-D365UserAccess @devOps
            (Get-TestLayer $result 'User' 'AzureDevOps').Status | Should -Be 'missing'
            (Get-TestLayer $result 'Project' 'AzureDevOps').Status | Should -Be 'not read'
        }

        It 'does not say "no user" when the account finds nobody at all' {
            Set-Answer ado (New-TestResponse -Body @{ items = @() })
            (Get-TestLayer (Get-D365UserAccess @devOps) 'User' 'AzureDevOps').Status | Should -Be 'not read'
        }

        It 'shows a failed read as not read: HTTP <Code>' -ForEach @(@{ Code = 403 }, @{ Code = 401 }, @{ Code = 203 }, @{ Code = 404 }) {
            Set-Answer ado (New-TestResponse -StatusCode $Code)
            $result = Get-D365UserAccess @devOps
            (Get-TestLayer $result 'User' 'AzureDevOps').Status | Should -Be 'not read'
            $result.Conclusions[0].Conclusion | Should -Be 'not proven'
        }

        It 'does not take another form of the answer for "no user"' {
            Set-Answer ado (New-TestResponse -Body @{ members = @(New-TestAdoUser) })
            (Get-TestLayer (Get-D365UserAccess @devOps) 'User' 'AzureDevOps').Status | Should -Be 'not read'
        }

        It 'shows both layers when the configuration has no Azure DevOps project' {
            $config = Save-TestConfig { param($Content) $Content.azureDevOps = @() }
            $result = Get-D365UserAccess -Config $config -Person 'alex@contoso.com' -AzureDevOps
            ($result.Layers | Where-Object System -EQ 'AzureDevOps' | Where-Object Status -EQ 'not read').Layer | Should -Be @('User', 'Project')
        }

        It 'names the project when the person is only in another one' {
            Set-Answer ado (New-TestResponse -Body @{ items = @(New-TestAdoUser -Project 'Another project') })
            (Get-D365UserAccess @devOps).Conclusions[0].FirstMissing | Should -Be 'Project'
        }
    }

    Context 'The first missing layer in mixed cases' {
        It 'does not take a Power Platform Administrator for an administrator of Business Central' {
            # https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/tenant-admin-center#supported-microsoft-entra-roles-for-access
            Set-Answer licenses (New-List)
            Set-Answer memberships (New-List @{ id = $alexId; roleTemplateId = '11648597-926c-4cf3-9c36-bcebb0ba8dcc' })
            $result = Get-D365UserAccess @bc
            (Get-TestLayer $result 'Environment group' 'BusinessCentral').Status | Should -Be 'missing'
            $result.Conclusions[0].FirstMissing | Should -Be 'License'
            Set-Answer memberships (New-List @{ id = $alexId; roleTemplateId = '44367163-eba1-44c3-98af-f5787879f96a' })
            $result = Get-D365UserAccess @bc
            (Get-TestLayer $result 'Environment group' 'BusinessCentral').Status | Should -Be 'ok'
            $result.Conclusions[0].Conclusion | Should -Be 'nothing missing found'
        }

        It 'calls a part of a license turned off only when its state is Disabled: <State>' -ForEach @(
            @{ State = 'PendingInput' }, @{ State = 'PendingActivation' }, @{ State = 'PendingProvisioning' }, @{ State = 'Error' }
        ) {
            # https://learn.microsoft.com/graph/api/resources/serviceplaninfo
            Set-Answer licenses (New-List (New-TestLicense 'DYN365_BUSCENTRAL_ESSENTIAL' 'DYN365_FINANCIALS_BUSINESS' $State))
            $result = Get-D365UserAccess @bc
            $layer = Get-TestLayer $result 'License' 'BusinessCentral'
            $layer.Status | Should -Be 'no data'
            $layer.Detail | Should -BeLike "*Business Central Essentials*$State*"
            $layer.Action | Should -BeNullOrEmpty
            $result.Conclusions[0].Conclusion | Should -Be 'not proven'
        }

        It 'does not take another form of the group of the environment for a group: <System>' -ForEach @(@{ System = 'Dataverse' }, @{ System = 'BusinessCentral' }) {
            Set-Answer memberships (New-List)
            Set-Answer environment (New-TestResponse -Body @{ id = '00000000-0000-0000-0000-000000000003'; url = 'https://contoso-uat.crm.dynamics.com/'; securityGroupId = 'Contoso UAT users' })
            Set-Answer bcGroup (New-TestResponse -Body @{ id = 'Contoso BC users'; displayName = 'Contoso BC users' })
            $options = $System -eq 'Dataverse' ? $uat : $bc
            $layer = Get-TestLayer (Get-D365UserAccess @options) 'Environment group' $System
            $layer.Status | Should -Be 'not read'
            $layer.Action | Should -BeNullOrEmpty
        }

        It 'names the user, not the license, when a licensed person is disabled in Dataverse' {
            Set-Answer userById (New-List (New-TestUser -Change @{ isdisabled = $true }))
            $answer = (Get-D365UserAccess @uat -System Dataverse).Conclusions[0]
            $answer.FirstMissing | Should -Be 'User'
            $answer.Answer | Should -Not -BeLike '*License*'
        }

        It 'names the license first when a disabled user has none' {
            Set-Answer licenses (New-List)
            Set-Answer userById (New-List (New-TestUser -Change @{ isdisabled = $true }))
            $answer = (Get-D365UserAccess @uat -System Dataverse).Conclusions[0]
            $answer.FirstMissing | Should -Be 'License'
            $answer.Answer | Should -BeLike '*Also missing or blocked: User (blocked)*'
        }

        It 'does not call a role missing when the person has it only through a team' {
            Set-Answer allRoles (New-List)
            Set-Answer teams (New-List @{ teamid = $groupId; name = 'Contoso Sales' })
            Set-Answer teamRoles (New-List (New-TestRole 'Salesperson' $salesRole))
            $result = Get-D365UserAccess @uat -System Dataverse -App 'Sales Hub'
            (Get-TestLayer $result 'Roles' 'Dataverse').Detail | Should -Be 'Salesperson (team Contoso Sales).'
            (Get-TestLayer $result 'App' 'Dataverse').Status | Should -Be 'ok'
            $result.Conclusions[0].Conclusion | Should -Be 'nothing missing found'
        }

        It 'says that an earlier layer was not read, and never that nothing is missing' {
            Set-Answer licenses (New-TestResponse -StatusCode 403)
            Set-Answer allRoles (New-List)
            $result = Get-D365UserAccess @uat -System Dataverse
            $result.Status | Should -Be 'incomplete'
            $result.Conclusions[0].FirstMissing | Should -Be 'Roles'
            $result.Conclusions[0].Answer | Should -BeLike '*Not known before it: License (not read)*'
            Set-Answer allRoles (New-List (New-TestRole 'Basic User' $basicRole))
            $result = Get-D365UserAccess @uat -System Dataverse
            $result.Status | Should -Be 'incomplete'
            $result.Conclusions[0].Conclusion | Should -Be 'not proven'
            $result.Conclusions[0].NotKnown | Should -Be 'License (not read)'
        }

        It 'gives each product its own answer when F&O and Dataverse disagree' {
            Set-Answer userById (New-List)
            $result = Get-D365UserAccess @uat
            ($result.Conclusions | Where-Object System -EQ 'Dataverse').FirstMissing | Should -Be 'User'
            ($result.Conclusions | Where-Object System -EQ 'FinanceOperations').Conclusion | Should -Be 'nothing missing found'
            Set-Answer userById (New-List (New-TestUser))
            Set-Answer foUsers (New-List @{ UserID = 'alex'; Alias = 'alex@contoso.com'; Enabled = $false; Company = 'USMF' })
            $result = Get-D365UserAccess @uat
            ($result.Conclusions | Where-Object System -EQ 'Dataverse').Conclusion | Should -Be 'nothing missing found'
            ($result.Conclusions | Where-Object System -EQ 'FinanceOperations').FirstMissing | Should -Be 'User'
        }

        It 'says that the sign-in log names the product and not the environment' {
            # A sign-in to an environment of another organization is in this log too:
            # https://learn.microsoft.com/entra/identity/monitoring-health/concept-interactive-sign-ins#passthrough-sign-ins
            Set-Answer signins (New-List (New-TestSignIn -Code 50020))
            $answer = (Get-D365UserAccess @uat -System Dataverse).Conclusions[0]
            $answer.FirstMissing | Should -Be 'Sign-in'
            $answer.Answer | Should -BeLike '*doesn''t say to which environment*'
        }
    }

    Context 'Comparing two people' {
        BeforeEach {
            Set-Answer people { param($Url) if ($Url -match 'megan') { New-List (New-TestPerson -Id $meganId -Name 'Megan Bowen' -SignInName 'megan@contoso.com') } else { New-List (New-TestPerson) } }
            Set-Answer allRoles { param($Url) if ($Url.Contains($meganId)) { New-List (New-TestRole 'Basic User' $basicRole), (New-TestRole 'Sales Manager' $adminRole) } else { New-List (New-TestRole 'Basic User' $basicRole) } }
        }

        It 'shows what only one of them has' {
            $result = Get-D365UserAccess @uat -CompareWith 'megan@contoso.com'
            $roles = $result.Differences | Where-Object { $_.Layer -eq 'Roles' -and $_.System -eq 'Dataverse' }
            $roles.Result | Should -Be 'different'
            $roles.OnlyFirst | Should -BeNullOrEmpty
            $roles.OnlySecond | Should -Be 'Sales Manager'
            ($result.Differences | Where-Object { $_.Layer -eq 'Account' }).Result | Should -Be 'same'
            $result.Differences.Layer | Should -Not -Contain 'Sign-in'
        }

        It 'never calls a layer the same when one of the two was not read' {
            Set-Answer allRoles { param($Url) if ($Url.Contains($meganId)) { New-TestResponse -StatusCode 403 } else { New-List (New-TestRole 'Basic User' $basicRole) } }
            $result = Get-D365UserAccess @uat -CompareWith 'megan@contoso.com'
            ($result.Differences | Where-Object { $_.Layer -eq 'Roles' -and $_.System -eq 'Dataverse' }).Result | Should -Be 'not compared'
            $result.Status | Should -Be 'incomplete'
        }

        It 'refuses to compare a person with the same account' {
            (Get-D365UserAccess @uat -CompareWith 'alex@contoso.com').Status | Should -Be 'config-error'
        }
    }

    Context 'Before anything is sent' {
        It 'stops for <Case>' -ForEach @(
            @{ Case = 'an environment that is not in the configuration'; Option = @{ Environment = 'QA' }; Status = 'config-error' }
            @{ Case = 'a product that the environment does not have'; Option = @{ Environment = 'UAT'; System = 'BusinessCentral' }; Status = 'not-configured' }
            @{ Case = 'neither an environment nor Azure DevOps'; Option = @{}; Status = 'config-error' }
            @{ Case = 'an environment and Azure DevOps'; Option = @{ Environment = 'UAT'; AzureDevOps = $true }; Status = 'config-error' }
            @{ Case = 'an app in Business Central'; Option = @{ Environment = 'BC UAT'; App = 'x' }; Status = 'config-error' }
        ) {
            $result = Get-D365UserAccess -Config $config -Person 'alex@contoso.com' @Option
            $result.Status | Should -Be $Status
            $global:AccessTest.Requests.Count | Should -Be 0
        }

        It 'never uses another account when environmentAdmin has none' {
            $config = Save-TestConfig { param($Content) $Content.access.Remove('environmentAdmin') }
            $result = Get-D365UserAccess -Config $config -Person 'alex@contoso.com' -Environment 'UAT' -System FinanceOperations
            (Get-TestLayer $result 'Account').Reason | Should -Be 'not-configured'
            (Get-TestLayer $result 'User' 'FinanceOperations').Status | Should -Be 'ok'
            $global:AccessTest.Requests | Where-Object { $_ -match 'graph\.microsoft' } | Should -BeNullOrEmpty
        }

        It 'checks the ID, and a read of the wrong product' {
            $session = New-D365DataSession -Config $config -Environment 'UAT' -System Dataverse
            { Invoke-D365UserRead -Session $session -Read DirectRoles -Id "x)/any?y" } | Should -Throw -ExpectedMessage '*not the ID*'
            { Invoke-D365UserRead -Session $session -Read BcPermissionSets -Id $alexId } | Should -Throw -ExpectedMessage '*only in BusinessCentral*'
            $global:AccessTest.Requests.Count | Should -Be 0
        }

        It 'sends no address with a quote to Azure DevOps' {
            $session = New-AdoSession -Config $config -Entry $config.AzureDevOps[0]
            { Invoke-AdoUserRead -Session $session -Address "o'brien@contoso.com" } | Should -Throw -ExpectedMessage '*simple email address*'
            $global:AccessTest.Requests.Count | Should -Be 0
        }

        It 'uses the tenant of the environment for the directory' {
            $config = Save-TestConfig { param($Content) $Content.environments[0].tenantId = '00000000-0000-0000-0000-0000000000ff' }
            $null = Get-D365UserAccess -Config $config -Person 'alex@contoso.com' -Environment 'UAT'
            Should -Invoke -ModuleName D365Skills Get-D365AccessToken -Times 0 -Exactly -ParameterFilter { $SignIn.TenantId -ne '00000000-0000-0000-0000-0000000000ff' }
        }
    }
}

Describe 'Get-D365UserAccess.ps1' {
    BeforeAll {
        $script = Join-Path $scriptsFolder 'Get-D365UserAccess.ps1'
        $folder = Join-Path $TestDrive 'project'
        $null = New-Item -ItemType Directory -Path $folder -Force
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $content.access = @{}
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
    }

    It 'shows every layer as not read when no account is set, without sending anything' {
        $output = @(& $script -ProjectFolder $folder -Person 'alex@contoso.com' -Environment 'UAT')
        $output[0].Status | Should -Be 'not-configured'
        $output[0].Note | Should -BeLike 'Nothing was read.*access.environmentAdmin*'
        ($output | Where-Object { $_.PSObject.Properties['Kind'] -and $_.Kind -eq 'Layer' }).Status | Select-Object -Unique | Should -Be 'not read'
        ($output | Where-Object { $_.PSObject.Properties['Kind'] -and $_.Kind -eq 'Conclusion' }).Conclusion | Select-Object -Unique | Should -Be 'not proven'
    }

    It 'needs a person, except for "who can open this app"' {
        { & $script -ProjectFolder $folder -Environment 'UAT' } | Should -Throw -ExpectedMessage '*-Person*'
        @(& $script -ProjectFolder $folder -Environment 'UAT' -App 'Sales Hub')[0].Status | Should -Be 'not-configured'
    }

    It 'refuses a product that it does not know' {
        { & $script -ProjectFolder $folder -Person 'Alex' -Environment 'UAT' -System 'Sales' } | Should -Throw -ExpectedMessage "*'Sales' isn't*"
    }
}
