#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Access changes: one security role or one user. Made-up data only. These tests never sign in and never call a real
# service: every read and every write ends in a mock, and "Dataverse", "F&O" and "Microsoft Entra" are tables in memory.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside modules and a script')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $repository = Split-Path -Path $PSScriptRoot -Parent
    $scriptsFolder = Join-Path $repository 'scripts'
    $modules = 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo', 'UserAccess', 'ChangeDraft', 'AccessChange'
    foreach ($module in $modules) { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }

    $label = '@' + 'OData.Community.Display.V1.FormattedValue'
    $dataverse = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/'
    $finance = 'https://contoso-uat.operations.dynamics.com/data/'
    $id = @{
        Megan = '00000000-0000-0000-0000-0000000000a2'; MeganUser = '00000000-0000-0000-0000-0000000000c2'
        Alex = '00000000-0000-0000-0000-0000000000a1'; AlexUser = '00000000-0000-0000-0000-0000000000c1'
        Me = '00000000-0000-0000-0000-0000000000a9'; MeUser = '00000000-0000-0000-0000-0000000000c9'
        Nestor = '00000000-0000-0000-0000-0000000000a8'; Guest = '00000000-0000-0000-0000-0000000000a7'
        Root = '00000000-0000-0000-0000-0000000000e1'; Unit = '00000000-0000-0000-0000-0000000000e2'
        Basic = '00000000-0000-0000-0000-0000000000d1'; Sales = '00000000-0000-0000-0000-0000000000d2'
        Admin = '00000000-0000-0000-0000-0000000000d3'; Customizer = '00000000-0000-0000-0000-0000000000d4'
        UnitBasic = '00000000-0000-0000-0000-0000000000d5'; UnitOnly = '00000000-0000-0000-0000-0000000000d6'
        TeamRole = '00000000-0000-0000-0000-0000000000d7'; Team = '00000000-0000-0000-0000-0000000000f1'
    }

    function New-TestProject {
        param([scriptblock]$Change)
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $config = Get-Content -LiteralPath (Join-Path $repository 'templates' 'd365-project.json') -Raw | ConvertFrom-Json -AsHashtable
        if ($Change) { & $Change $config }
        $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
        return $folder
    }

    function New-DraftFile {
        param([Parameter(Mandatory)][string]$Json)
        $path = Join-Path $TestDrive "draft-$([guid]::NewGuid().ToString('N')).json"
        [IO.File]::WriteAllText($path, $Json, [Text.UTF8Encoding]::new($false))
        return $path
    }

    function New-DataverseUser {
        param([string]$UserId, [string]$ObjectId, [string]$Name, [string]$SignInName, [string]$Unit = $id.Root, [hashtable]$Change = @{})
        $row = @{
            systemuserid = $UserId; fullname = $Name; domainname = $SignInName; internalemailaddress = $SignInName; azureactivedirectoryobjectid = $ObjectId
            isdisabled = $false; accessmode = 0; applicationid = $null; _businessunitid_value = $Unit
            "_businessunitid_value$label" = $Unit -eq $id.Root ? 'Contoso' : 'Contoso Sales unit'
        }
        foreach ($key in $Change.Keys) { if ($null -eq $Change[$key] -and $key -ne 'applicationid') { $row.Remove($key) } else { $row[$key] = $Change[$key] } }
        return $row
    }

    function New-FinanceUser {
        param([string]$UserId, [string]$Name, [string]$Alias, [hashtable]$Change = @{})
        $row = @{ UserID = $UserId; UserName = $Name; Alias = $Alias; Email = $Alias; Enabled = $true; Company = 'USMF'; NetworkDomain = 'https://sts.windows.net/'; AccountType = 'ClaimsUser' }
        foreach ($key in $Change.Keys) { if ($null -eq $Change[$key]) { $row.Remove($key) } else { $row[$key] = $Change[$key] } }
        return $row
    }

    function New-FinanceRole {
        param([string]$UserId, [string]$Identifier, [string]$Name, [string]$Status = 'Enabled')
        return @{ UserId = $UserId; SecurityRoleIdentifier = $Identifier; SecurityRoleName = $Name; AssignmentStatus = $Status; AssignmentMode = 'Manual' }
    }

    function New-TestPerson {
        param([string]$ObjectId, [string]$Name, [string]$SignInName, [string]$Mail = $SignInName, [string]$Type = 'Member', [bool]$Enabled = $true)
        return @{ id = $ObjectId; displayName = $Name; userPrincipalName = $SignInName; mail = $Mail; accountEnabled = $Enabled; userType = $Type; externalUserState = $null; usageLocation = 'US' }
    }

    function Reset-World {
        # Megan has Basic User. Alex has more. The consultant is the account that is signed in.
        $role = { param($RoleId, $Name, $Unit, $RootId, $Template) @{ roleid = $RoleId; name = $Name; _businessunitid_value = $Unit; _parentrootroleid_value = $RootId; _roletemplateid_value = $Template } }
        $global:AccessChangeTest = @{
            Country = 'US'; TokenAccount = ''; TokenTenant = ''
            Profiles = @{ '.azure-contoso' = 'consultant@contoso.com'; '.azure-contoso-guest' = 'consultant@partner.example'; '.azure-contoso-service' = 'd365-service@contoso.com' }
            Requests = [System.Collections.Generic.List[string]]::new(); Written = [System.Collections.Generic.List[object]]::new()
            Fail = @{}            # a part of an address -> the HTTP status that a read of it gets
            WriteStatus = -1      # -1: the service accepts it. 0: no answer. Another number: that HTTP status
            LoseAnswer = $false   # the service writes it, but no answer arrives
            IgnoreWrite = $false  # the service accepts it, but changes nothing
            Loose = $false        # the service reads ? in a comparison as any character
            RoleStatus = ''       # F&O gives a new role another status than the one that was sent
            TokenObjectId = ''    # the object ID (oid) in the access token
            # The environments that the administrator account sees in the Power Platform. UAT has its ID in the project, PROD is found by its address.
            Environments = [System.Collections.Generic.List[object]]@(
                @{ id = '00000000-0000-0000-0000-000000000003'; displayName = 'Contoso UAT'; type = 'Sandbox'; url = 'https://contoso-uat.crm.dynamics.com/'
                    finOpsMetadata = @{ id = '00000000-0000-0000-0000-000000000013'; url = 'https://contoso-uat.operations.dynamics.com/' }
                }
                @{ id = '00000000-0000-0000-0000-000000000004'; displayName = 'Contoso PROD'; type = 'Production'; url = 'https://contoso.crm.dynamics.com/'
                    finOpsMetadata = @{ id = '00000000-0000-0000-0000-000000000014'; url = 'https://contoso.operations.dynamics.com/' }
                })
            People = [System.Collections.Generic.List[object]]@(
                (New-TestPerson $id.Megan 'Megan Bowen' 'megan@contoso.com'), (New-TestPerson $id.Alex 'Alex Wilber' 'alex@contoso.com'),
                (New-TestPerson $id.Me 'Consultant One' 'consultant@contoso.com'), (New-TestPerson $id.Nestor 'Nestor Wilke' 'nestor@contoso.com'),
                (New-TestPerson $id.Guest 'Pradeep Gupta' 'pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com' 'pradeep@fabrikam.com' 'Guest'))
            Users = [System.Collections.Generic.List[object]]@(
                (New-DataverseUser $id.MeganUser $id.Megan 'Megan Bowen' 'megan@contoso.com'), (New-DataverseUser $id.AlexUser $id.Alex 'Alex Wilber' 'alex@contoso.com'),
                (New-DataverseUser $id.MeUser $id.Me 'Consultant One' 'consultant@contoso.com'))
            Roles = [System.Collections.Generic.List[object]]@(
                (& $role $id.Basic 'Basic User' $id.Root $id.Basic), (& $role $id.Sales 'Salesperson' $id.Root $id.Sales),
                (& $role $id.Admin 'System Administrator' $id.Root $id.Admin '627090ff-40a3-4053-8790-584edc5be201'), (& $role $id.Customizer 'System Customizer' $id.Root $id.Customizer '119f245c-3cc8-4b62-b31c-d1a046ced15d'),
                (& $role $id.UnitBasic 'Basic User' $id.Unit $id.Basic), (& $role $id.UnitOnly 'Unit Planner' $id.Unit $id.UnitOnly),
                (& $role $id.TeamRole 'Accounts Team' $id.Root $id.TeamRole))
            UserRoles = @{
                $id.MeganUser = [System.Collections.Generic.List[string]]@($id.Basic)
                $id.AlexUser = [System.Collections.Generic.List[string]]@($id.Basic, $id.Sales, $id.Admin)
                $id.MeUser = [System.Collections.Generic.List[string]]@($id.Admin)
            }
            Teams = @{ $id.AlexUser = @(@{ teamid = $id.Team; name = 'Contoso Finance' }); $id.MeganUser = @(@{ teamid = $id.Team; name = 'Contoso Finance' }) }
            TeamRoles = @{ $id.Team = @($id.TeamRole) }
            FoUsers = [System.Collections.Generic.List[object]]@(
                (New-FinanceUser 'megan' 'Megan Bowen' 'megan@contoso.com'), (New-FinanceUser 'alex' 'Alex Wilber' 'alex@contoso.com'),
                (New-FinanceUser 'consultant' 'Consultant One' 'consultant@contoso.com'), (New-FinanceUser 'Admin' 'Admin' 'admin@contoso.com'))
            FoRoles = [System.Collections.Generic.List[object]]@(
                (New-FinanceRole 'megan' 'SYSTEMUSER' 'System user'), (New-FinanceRole 'alex' 'SYSTEMUSER' 'System user'), (New-FinanceRole 'alex' 'LEDGERACCOUNTANT' 'Accountant'),
                (New-FinanceRole 'alex' '-SYSADMIN-' 'System administrator'), (New-FinanceRole 'Admin' '-SYSADMIN-' 'System administrator'),
                (New-FinanceRole 'Admin' 'SECURITYADMIN' 'Security administrator'), (New-FinanceRole 'consultant' '-SYSADMIN-' 'System administrator'))
            # The rows that fit a filter of the form "<field> eq '<text>' and <field> eq <ID>".
            Where = {
                param($Rows, [string]$Filter)
                $conditions = $Filter ? @($Filter -split ' and ') : @()
                foreach ($row in $Rows) {
                    $fits = $true
                    foreach ($condition in $conditions) {
                        $found = [regex]::Match($condition, "\A(?<field>\S+) (?<operator>eq|ne) (?:'(?<text>.*)'|(?<id>\S+))\z")
                        if (-not $found.Success) { throw "The test service doesn't know the filter '$condition'." }
                        $wanted = $found.Groups['text'].Success ? $found.Groups['text'].Value : $found.Groups['id'].Value
                        $value = [string]$row[$found.Groups['field'].Value]
                        $isSame = $global:AccessChangeTest.Loose ? $value -like $wanted : $value -eq $wanted
                        if ($isSame -ne ($found.Groups['operator'].Value -eq 'eq')) { $fits = $false }
                    }
                    if ($fits) { $row }
                }
            }
        }
    }

    function Get-FreePort {
        $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $probe.Start()
        $port = $probe.LocalEndpoint.Port
        $probe.Stop()
        return $port
    }
}

AfterAll { Remove-Variable -Name AccessChangeTest -Scope Global -ErrorAction Ignore }

Describe 'Invoke-D365AccessWrite' {
    BeforeEach {
        InModuleScope D365Skills {
            $script:DataSessions['test-dataverse'] = @{ Token = 'made-up'; System = 'Dataverse'; BaseUrl = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/'; Companies = $null }
            $script:DataSessions['test-finance'] = @{ Token = 'made-up'; System = 'FinanceOperations'; BaseUrl = 'https://contoso-uat.operations.dynamics.com/data/'; Companies = $null }
        }
        $sessions = @{ Dataverse = [pscustomobject]@{ Id = 'test-dataverse' }; FinanceOperations = [pscustomobject]@{ Id = 'test-finance' } }
        $global:AccessChangeTest = @{ Written = [System.Collections.Generic.List[object]]::new(); Status = -1 }
        Mock -ModuleName D365Skills Send-AccessWriteRequest {
            $test = $global:AccessChangeTest
            $test.Written.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Body = $Body; Method = $Method })
            $status = $test.Status -ge 0 ? $test.Status : ($Method -eq 'GET' ? 200 : ($Uri.Host -like '*.crm.*' ? 204 : 201))
            if ($status -eq 0) { return $null }
            if ($status -eq 204) { return [pscustomobject]@{ StatusCode = 204; Headers = @{}; Content = '' } }
            $content = $status -lt 300 ? '{"systemuserid":"00000000-0000-0000-0000-0000000000c8","UserID":"nestor"}' : '{"error":{"message":"made-up refusal"}}'
            [pscustomobject]@{ StatusCode = $status; Headers = @{ 'Content-Type' = @('application/json; odata.metadata=minimal') }; Content = $content }
        }
        $valid = [ordered]@{
            DataverseRoleAssign = @{ System = 'Dataverse'; Execute = 'AccessDataverseRoleAssign'; Accepted = 204; Value = @{ UserId = $id.MeganUser; RoleId = $id.Sales } }
            DataverseUserAdd    = @{ System = 'Dataverse'; Execute = 'AccessDataverseUserAdd'; Accepted = 200; Value = @{ ObjectId = $id.Nestor } }
            FoUserCreate        = @{ System = 'FinanceOperations'; Execute = 'AccessFoUserCreate'; Accepted = 201
                Value = @{ UserId = 'nestor'; UserName = 'Nestor Wilke'; Email = 'nestor@contoso.com'; Company = 'USMF'; Provider = 'https://sts.windows.net/' }
            }
            FoRoleAssign        = @{ System = 'FinanceOperations'; Execute = 'AccessFoRoleAssign'; Accepted = 201; Value = @{ UserId = 'megan'; RoleIdentifier = 'LEDGERACCOUNTANT'; RoleName = 'Accountant' } }
        }
        $send = {
            param([string]$Name, [hashtable]$Value, [string]$Execute, [string]$System)
            $case = $valid[$Name]
            Invoke-D365AccessWrite -Session $sessions[$System ? $System : $case.System] -Operation $Name -Value ($Value ? $Value : $case.Value) -Execute ($Execute ? $Execute : $case.Execute)
        }
    }
    AfterEach {
        Remove-Variable -Name AccessChangeTest -Scope Global -ErrorAction Ignore
        InModuleScope D365Skills { $script:DataSessions.Remove('test-dataverse'); $script:DataSessions.Remove('test-finance') }
    }

    It 'assigns one Dataverse role with one POST: the user and the role are IDs, and the body has only the link to the role' {
        $result = & $send DataverseRoleAssign
        $result.Outcome | Should -Be 'accepted'
        $result.HttpStatus | Should -Be '204'
        $global:AccessChangeTest.Written.Count | Should -Be 1
        $sent = $global:AccessChangeTest.Written[0]
        $sent.Method | Should -Be 'POST'
        $sent.Uri | Should -Be "${dataverse}systemusers($($id.MeganUser))/systemuserroles_association/`$ref"
        $sent.Body | Should -Be "{`"@odata.id`":`"${dataverse}roles($($id.Sales))`"}"
    }

    It 'adds one person to Dataverse with one GET that has only the object ID' {
        $result = & $send DataverseUserAdd
        $result.Outcome | Should -Be 'accepted'
        $result.Id | Should -Be '00000000-0000-0000-0000-0000000000c8'
        $global:AccessChangeTest.Written.Count | Should -Be 1
        $sent = $global:AccessChangeTest.Written[0]
        $sent.Method | Should -Be 'GET'
        $sent.Uri | Should -Be "${dataverse}systemusers(azureactivedirectoryobjectid=$($id.Nestor))?`$select=systemuserid,domainname,isdisabled"
        $sent.Body | Should -BeNullOrEmpty
    }

    It 'creates one F&O user with one POST and only the fixed properties' {
        $result = & $send FoUserCreate
        $result.Outcome | Should -Be 'accepted'
        $sent = $global:AccessChangeTest.Written[0]
        $sent.Method | Should -Be 'POST'
        $sent.Uri | Should -Be "${finance}SystemUsers"
        $body = $sent.Body | ConvertFrom-Json -AsHashtable
        @($body.Keys) | Should -Be @('UserID', 'UserName', 'Alias', 'Email', 'NetworkDomain', 'Company', 'Enabled', 'AccountType', 'UserInfo_language', 'Helplanguage')
        $body.UserID | Should -Be 'nestor'
        $body.Alias | Should -Be 'nestor@contoso.com'
        $body.Email | Should -Be 'nestor@contoso.com'
        $body.NetworkDomain | Should -Be 'https://sts.windows.net/'
        $body.Enabled | Should -BeTrue
        $body.AccountType | Should -Be 'ClaimsUser'
    }

    It 'assigns one F&O role with one POST and only the fixed properties' {
        $null = & $send FoRoleAssign
        $sent = $global:AccessChangeTest.Written[0]
        $sent.Method | Should -Be 'POST'
        $sent.Uri | Should -Be "${finance}SecurityUserRoles"
        $sent.Body | Should -Be '{"UserId":"megan","SecurityRoleIdentifier":"LEDGERACCOUNTANT","SecurityRoleName":"Accountant","AssignmentStatus":"Enabled","AssignmentMode":"Manual"}'
    }

    It 'has only these four operations, and a guest''s provider is the only other address that a body can have' {
        InModuleScope D365Skills { @($script:AccessWrites.Keys | Sort-Object) } | Should -Be @('DataverseRoleAssign', 'DataverseUserAdd', 'FoRoleAssign', 'FoUserCreate')
        $value = $valid.FoUserCreate.Value.Clone()
        $value.Provider = 'https://sts.windows.net/fabrikam.com'
        $null = & $send FoUserCreate $value
        ($global:AccessChangeTest.Written[0].Body | ConvertFrom-Json).NetworkDomain | Should -Be 'https://sts.windows.net/fabrikam.com'
    }

    It 'never removes, changes or deletes: the code that builds the requests has no such method' {
        $text = Get-Content -LiteralPath (Join-Path $scriptsFolder 'D365Skills.psm1') -Raw
        $region = [regex]::Match($text, '(?s)#region Access changes.*?#endregion').Value
        $region.Length | Should -BeGreaterThan 1000
        $region | Should -Not -Match "(?i)'(DELETE|PATCH|PUT|MERGE)'"
        $region | Should -Not -Match '(?i)\$batch|isdisabled\s*=|businessunitid@'
    }

    It 'refuses <Case>, and sends nothing' -ForEach @(
        @{ Case = 'a Dataverse user that is not an ID, so that the request can never add a person'; Name = 'DataverseRoleAssign'; Change = @{ UserId = 'azureactivedirectoryobjectid=00000000-0000-0000-0000-0000000000a8' } }
        @{ Case = 'a role with more of an address'; Name = 'DataverseRoleAssign'; Change = @{ RoleId = '00000000-0000-0000-0000-0000000000d2)/x(' } }
        @{ Case = 'a value that the operation does not have'; Name = 'DataverseRoleAssign'; Change = @{ Body = '{}' } }
        @{ Case = 'an address'; Name = 'DataverseUserAdd'; Change = @{ Uri = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/roles' } }
        @{ Case = 'a missing value'; Name = 'FoRoleAssign'; Remove = 'RoleName' }
        @{ Case = 'a person who is not an object ID'; Name = 'DataverseUserAdd'; Change = @{ ObjectId = 'megan@contoso.com' } }
        @{ Case = 'an email that is no address'; Name = 'FoUserCreate'; Change = @{ Email = "megan'@contoso.com" } }
        @{ Case = 'a company with a path'; Name = 'FoUserCreate'; Change = @{ Company = 'US/1' } }
        @{ Case = 'a provider that is not Microsoft Entra'; Name = 'FoUserCreate'; Change = @{ Provider = 'https://sts.example.com/' } }
        @{ Case = 'a provider with a path'; Name = 'FoUserCreate'; Change = @{ Provider = 'https://sts.windows.net/fabrikam.com/x' } }
        @{ Case = 'an F&O user ID that is too long'; Name = 'FoUserCreate'; Change = @{ UserId = 'a' * 21 } }
        @{ Case = 'a role name with a line break'; Name = 'FoRoleAssign'; Change = @{ RoleName = "Accountant`nSystem administrator" } }
        @{ Case = 'a value that is a list'; Name = 'FoRoleAssign'; Change = @{ RoleIdentifier = @('A', 'B') } }
    ) {
        $value = $valid[$Name].Value.Clone()
        if ($_.ContainsKey('Change')) { foreach ($key in $Change.Keys) { $value[$key] = $Change[$key] } }
        if ($_.ContainsKey('Remove')) { $value.Remove($Remove) }
        { & $send $Name $value } | Should -Throw '*Nothing was sent*'
        $global:AccessChangeTest.Written.Count | Should -Be 0
    }

    It 'refuses an operation of the other product, a closed session, and the word of another operation' {
        { & $send DataverseRoleAssign $null '' 'FinanceOperations' } | Should -Throw '*only in Dataverse*Nothing was sent*'
        { & $send FoRoleAssign $null '' 'Dataverse' } | Should -Throw '*only in F&O*Nothing was sent*'
        { Invoke-D365AccessWrite -Session ([pscustomobject]@{ Id = 'closed' }) -Operation DataverseUserAdd -Value $valid.DataverseUserAdd.Value -Execute AccessDataverseUserAdd } | Should -Throw '*session is closed*'
        { & $send DataverseRoleAssign $null 'AccessDataverseUserAdd' } | Should -Throw "*isn't the word*Nothing was sent*"
        { & $send DataverseRoleAssign $null 'accessdataverseroleassign' } | Should -Throw
        $global:AccessChangeTest.Written.Count | Should -Be 0
    }

    It 'checks every value and sends nothing with -CheckOnly or -WhatIf' {
        foreach ($name in $valid.Keys) {
            $case = $valid[$name]
            Invoke-D365AccessWrite -Session $sessions[$case.System] -Operation $name -Value $case.Value -Execute $case.Execute -CheckOnly | Should -BeNullOrEmpty
            Invoke-D365AccessWrite -Session $sessions[$case.System] -Operation $name -Value $case.Value -Execute $case.Execute -WhatIf | Should -BeNullOrEmpty
        }
        { Invoke-D365AccessWrite -Session $sessions.Dataverse -Operation DataverseRoleAssign -Value @{ UserId = $id.MeganUser; RoleId = 'Salesperson' } -Execute AccessDataverseRoleAssign -CheckOnly } | Should -Throw '*RoleId*Nothing was sent*'
        $global:AccessChangeTest.Written.Count | Should -Be 0
    }

    It 'reports <Outcome> for <Name> with <Case>, and sends only once' -ForEach @(
        @{ Name = 'DataverseRoleAssign'; Case = 'HTTP 204'; Status = 204; Outcome = 'accepted' }
        @{ Name = 'DataverseRoleAssign'; Case = 'HTTP 200, which is not the documented answer'; Status = 200; Outcome = 'unknown' }
        @{ Name = 'DataverseRoleAssign'; Case = 'HTTP 403'; Status = 403; Outcome = 'rejected' }
        @{ Name = 'DataverseRoleAssign'; Case = 'HTTP 408'; Status = 408; Outcome = 'unknown' }
        @{ Name = 'DataverseRoleAssign'; Case = 'HTTP 500'; Status = 500; Outcome = 'unknown' }
        @{ Name = 'DataverseRoleAssign'; Case = 'a redirect'; Status = 302; Outcome = 'unknown' }
        @{ Name = 'DataverseRoleAssign'; Case = 'no answer'; Status = 0; Outcome = 'unknown' }
        @{ Name = 'DataverseUserAdd'; Case = 'HTTP 200'; Status = 200; Outcome = 'accepted' }
        @{ Name = 'DataverseUserAdd'; Case = 'HTTP 404'; Status = 404; Outcome = 'rejected' }
        @{ Name = 'DataverseUserAdd'; Case = 'no answer'; Status = 0; Outcome = 'unknown' }
        @{ Name = 'FoUserCreate'; Case = 'HTTP 201'; Status = 201; Outcome = 'accepted' }
        @{ Name = 'FoUserCreate'; Case = 'HTTP 400'; Status = 400; Outcome = 'rejected' }
        @{ Name = 'FoUserCreate'; Case = 'HTTP 504'; Status = 504; Outcome = 'unknown' }
        @{ Name = 'FoRoleAssign'; Case = 'HTTP 201'; Status = 201; Outcome = 'accepted' }
        @{ Name = 'FoRoleAssign'; Case = 'HTTP 204, which was not seen for this request'; Status = 204; Outcome = 'unknown' }
        @{ Name = 'FoRoleAssign'; Case = 'HTTP 401'; Status = 401; Outcome = 'rejected' }
        @{ Name = 'FoRoleAssign'; Case = 'no answer'; Status = 0; Outcome = 'unknown' }
    ) {
        $global:AccessChangeTest.Status = $Status
        $result = & $send $Name
        $result.Outcome | Should -Be $Outcome
        $result.HttpStatus | Should -Be ($Status ? "$Status" : 'no answer')
        if ($Status -ge 400) { $result.Message | Should -BeLike '*made-up refusal*' }
        $global:AccessChangeTest.Written.Count | Should -Be 1
    }
}

Describe 'A real write request to a server on this computer' {
    # The other tests replace Send-AccessWriteRequest. These run it, with a made-up token. Nothing leaves this computer.
    BeforeAll {
        $port = Get-FreePort
        $baseUrl = "http://127.0.0.1:$port"
        $closedUrl = "http://127.0.0.1:$(Get-FreePort)/none"   # nothing listens here
        $seen = [hashtable]::Synchronized(@{ Hits = @{}; Method = ''; Body = ''; Type = '' })
        $server = Start-ThreadJob -ScriptBlock {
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
                    $Seen.Method = $context.Request.HttpMethod
                    $Seen.Type = [string]$context.Request.ContentType
                    $Seen.Body = [IO.StreamReader]::new($context.Request.InputStream).ReadToEnd()
                    $status = 204
                    switch ($path) {
                        '/redirect' { $status = 302; $context.Response.RedirectLocation = "http://127.0.0.1:$Port/followed" }
                        '/500' { $status = 500 }
                        '/429' { $status = 429; $context.Response.Headers.Add('Retry-After', '1') }
                        '/stop' { $listener.Stop() }
                    }
                    $context.Response.StatusCode = $status
                    $context.Response.Close()
                } catch { continue }
            }
        }
        $ready = $false
        foreach ($attempt in 1..50) {
            try { $null = Invoke-WebRequest -Uri "$baseUrl/ready" -TimeoutSec 2; $ready = $true; break } catch { Start-Sleep -Milliseconds 100 }
        }
        if (-not $ready) { throw 'The local test server did not start.' }
    }
    AfterAll {
        try { $null = Invoke-WebRequest -Uri "$baseUrl/stop" -TimeoutSec 5 } catch { Write-Verbose 'The server has stopped.' }
        $null = Wait-Job -Job $server -Timeout 10
        Remove-Job -Job $server -Force
    }

    It 'sends <Method> to /<Path> exactly once and returns HTTP <Code>: no retry and no redirect' -ForEach @(
        @{ Method = 'POST'; Path = 'ok'; Code = 204 }, @{ Method = 'POST'; Path = '500'; Code = 500 }, @{ Method = 'POST'; Path = '429'; Code = 429 },
        @{ Method = 'POST'; Path = 'redirect'; Code = 302 }, @{ Method = 'GET'; Path = 'get500'; Code = 204 }
    ) {
        $response = InModuleScope D365Skills -Parameters @{ Uri = "$baseUrl/$Path"; Method = $Method } {
            Send-AccessWriteRequest -Uri $Uri -Token 'made-up-token' -Method $Method -Body ($Method -eq 'POST' ? ('{"a":"' + [char]0xE9 + '"}') : '')
        }
        [int]$response.StatusCode | Should -Be $Code
        $seen.Hits["/$Path"] | Should -Be 1
        $seen.Hits['/followed'] | Should -BeNullOrEmpty
        $seen.Method | Should -Be $Method
        if ($Method -eq 'POST') {
            $seen.Body | Should -Be ('{"a":"' + [char]0xE9 + '"}')
            $seen.Type | Should -BeLike 'application/json*'
        }
    }

    It 'returns nothing when there is no answer, without a second try' {
        InModuleScope D365Skills -Parameters @{ Uri = $closedUrl } { Send-AccessWriteRequest -Uri $Uri -Token 'made-up-token' -Method POST -Body '{}' } | Should -BeNullOrEmpty
    }
}

Describe 'Draft files for access changes' {
    It 'reads <Case>' -ForEach @(
        @{ Case = 'a Dataverse role'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Salesperson"}'; Operation = 'dataverseRoleAssign' }
        @{ Case = 'a person by object ID'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"00000000-0000-0000-0000-0000000000A2","role":"Salesperson"}'; Operation = 'dataverseRoleAssign' }
        @{ Case = 'a new Dataverse user'; Json = '{"operation":"dataverseUserAdd","environment":"UAT","person":"nestor@contoso.com"}'; Operation = 'dataverseUserAdd' }
        @{ Case = 'an F&O role'; Json = '{"operation":"foRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Accountant"}'; Operation = 'foRoleAssign' }
        @{ Case = 'an F&O role for an F&O user ID'; Json = '{"operation":"foRoleAssign","environment":"UAT","person":"megan","role":"Accountant"}'; Operation = 'foRoleAssign' }
        @{ Case = 'a new F&O user'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor","userName":"Nestor Wilke","company":"USMF"}'; Operation = 'foUserCreate' }
        @{ Case = 'a new F&O user who is a guest'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"pradeep@fabrikam.com","userId":"pradeep","userName":"Pradeep Gupta","company":"USMF","homeDomain":"fabrikam.com"}'; Operation = 'foUserCreate' }
    ) {
        $content = Read-AccessChangeInput -Path (New-DraftFile -Json $Json)
        $content['operation'] | Should -Be $Operation
        $content['environment'] | Should -Be 'UAT'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'two roles in one change'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com","role":["Salesperson","System Administrator"]}'; Like = '*one role*' }
        @{ Case = 'a list named roles'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com","roles":["Salesperson"]}'; Like = "*properties that the plugin doesn't write*" }
        @{ Case = 'two roles in one text'; Json = '{"operation":"foRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Accountant; System administrator"}'; Like = '*one role*' }
        @{ Case = 'two people'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":["megan@contoso.com","alex@contoso.com"],"role":"Salesperson"}'; Like = '*one person*' }
        @{ Case = 'two people in one text'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com, alex@contoso.com","role":"Salesperson"}'; Like = '*one person*' }
        @{ Case = 'a name instead of a sign-in name'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"Megan Bowen","role":"Salesperson"}'; Like = '*sign-in name*object ID*' }
        @{ Case = 'two environments'; Json = '{"operation":"dataverseRoleAssign","environment":["UAT","PROD"],"person":"megan@contoso.com","role":"Salesperson"}'; Like = "*'environment' must be text*" }
        @{ Case = 'no role'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com"}'; Like = "*'role' is empty*" }
        @{ Case = 'an operation that removes access'; Json = '{"operation":"dataverseRoleRemove","environment":"UAT","person":"megan@contoso.com","role":"Salesperson"}'; Like = "*'operation' must be one of*" }
        @{ Case = 'an address'; Json = '{"operation":"dataverseUserAdd","environment":"UAT","person":"nestor@contoso.com","url":"https://contoso.crm.dynamics.com"}'; Like = "*properties that the plugin doesn't write*" }
        @{ Case = 'a role for a new Dataverse user in the same change'; Json = '{"operation":"dataverseUserAdd","environment":"UAT","person":"nestor@contoso.com","role":"Salesperson"}'; Like = "*properties that the plugin doesn't write*" }
        @{ Case = 'a new Dataverse user by object ID: the preview could not name the person'; Json = '{"operation":"dataverseUserAdd","environment":"UAT","person":"00000000-0000-0000-0000-0000000000a8"}'; Like = '*sign-in name*' }
        @{ Case = 'an F&O user by object ID'; Json = '{"operation":"foRoleAssign","environment":"UAT","person":"00000000-0000-0000-0000-0000000000a2","role":"Accountant"}'; Like = '*F&O user ID*' }
        @{ Case = 'a hidden character in the role'; Json = '{"operation":"foRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Accountant\u200b"}'; Like = '*invisible*' }
        @{ Case = 'a new F&O user with a role in the same change'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor","userName":"Nestor Wilke","company":"USMF","role":"Accountant"}'; Like = "*properties that the plugin doesn't write*" }
        @{ Case = 'a new F&O user with a long user ID'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor-wilke-of-contoso","userName":"Nestor Wilke","company":"USMF"}'; Like = "*'userId'*20*" }
        @{ Case = 'a new F&O user without a company'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor","userName":"Nestor Wilke"}'; Like = "*'company'*" }
        @{ Case = 'a new F&O user with a provider address'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor","userName":"Nestor Wilke","company":"USMF","homeDomain":"https://sts.example.com/"}'; Like = "*'homeDomain'*" }
        @{ Case = 'a new F&O user by user ID only'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor","userId":"nestor","userName":"Nestor Wilke","company":"USMF"}'; Like = '*sign-in name*' }
    ) {
        $thrown = $null
        try { $null = Read-AccessChangeInput -Path (New-DraftFile -Json $Json) } catch { $thrown = $_ }
        $thrown | Should -Not -BeNullOrEmpty
        $thrown.Exception.Message | Should -BeLike $Like
        $thrown.Exception.Message | Should -BeLike '*Nothing was sent.'
        Get-D365ErrorStatus -ErrorRecord $thrown | Should -Be 'draft-error'
    }
}

Describe 'Invoke-D365AccessChange.ps1' {
    # The script imports the modules again, which removes mocks. So these tests replace the import.
    # Commands.Tests.ps1 checks in a new process that the script loads every module that it needs.
    AfterEach { Remove-Variable -Name AccessChangeTest -Scope Global -ErrorAction Ignore }
    BeforeEach {
        foreach ($module in $modules) { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
        Mock Import-Module { }
        Reset-World
        $draftFolder = Join-Path $TestDrive "drafts-$([guid]::NewGuid().ToString('N'))"
        Mock Get-AccessChangeDraftFolder { $draftFolder }

        # The sign-in is real code up to the Azure CLI: the network rule, the tenant and the account are checked.
        Mock -ModuleName D365Skills Test-AzProfile { $true }
        Mock -ModuleName D365Skills Get-PublicCountry { $global:AccessChangeTest.Country }
        Mock -ModuleName D365Skills Invoke-AzCli {
            $test = $global:AccessChangeTest
            $account = $test.TokenAccount ? $test.TokenAccount : $test.Profiles[(Split-Path -Path $Environment['AZURE_CONFIG_DIR'] -Leaf)]
            $tenant = $test.TokenTenant ? $test.TokenTenant : $ArgumentList[[array]::IndexOf($ArgumentList, '--tenant') + 1]
            $claims = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{ tid = $tenant; upn = $account; oid = $test.TokenObjectId } | ConvertTo-Json -Compress))).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            [pscustomobject]@{ ExitCode = 0; Output = "e30.$claims.made-up"; Reason = '' }
        }
        # Every read ends here.
        Mock -ModuleName D365Skills Send-HttpRequest {
            $test = $global:AccessChangeTest
            $path = [uri]::UnescapeDataString($Uri.AbsolutePath)
            $query = [uri]::UnescapeDataString($Uri.Query)
            $address = "$Method $($Uri.Host)$path$query"
            $test.Requests.Add($address)
            $status = 200
            foreach ($part in $test.Fail.Keys) { if ($address.Contains($part)) { $status = $test.Fail[$part] } }
            $filter = $query -match '[?&]\$filter=(?<filter>[^&]*)' ? $Matches['filter'] : ''
            $rolesOf = { param($Ids) @($test.Roles | Where-Object { $_.roleid -in @($Ids) }) }
            $answer = $null
            if ($status -ne 200) { $answer = @{ error = @{ message = 'made-up' } } }
            elseif ($Uri.Host -eq 'graph.microsoft.com' -and $path -eq '/v1.0/users') {
                if ($filter -match "\Aid eq '(?<id>[0-9a-f-]{36})'\z") { $answer = @{ value = @($test.People | Where-Object { $_.id -eq $Matches['id'] }) } }
                else {
                    $wanted = $filter -match "userPrincipalName eq '(?<name>[^']*)'" ? $Matches['name'] : ''
                    $answer = @{ value = @($test.People | Where-Object { $_.userPrincipalName -eq $wanted -or $_.mail -eq $wanted -or $_.userPrincipalName -like ($wanted.Replace('@', '_') + '#EXT#*') }) }
                }
            } elseif ($Uri.Host -eq 'api.powerplatform.com' -and $path -match '\A/environmentmanagement/environments(/(?<id>[0-9a-f-]{36}))?\z') {
                $answer = $Matches['id'] ? ($test.Environments | Where-Object { $_.id -eq $Matches['id'] }) : @{ value = @($test.Environments) }
            } elseif ($Uri.Host -notlike 'contoso*.dynamics.com') { $answer = $null }
            elseif ($path -like '*/EntityDefinitions') { $answer = @{ value = @(@{ EntitySetName = $filter -replace "\AEntitySetName eq '|'\z", '' }) } }
            elseif ($path -match '/api/data/v9\.2/systemusers\z') { $answer = @{ value = @(& $test.Where $test.Users $filter) } }
            elseif ($path -match '/api/data/v9\.2/roles\z') { $answer = @{ value = @(& $test.Where $test.Roles $filter) } }
            elseif ($path -match '/systemusers\((?<id>[0-9a-f-]{36})\)/systemuserroles_association\z') { $answer = @{ value = @(& $rolesOf $test.UserRoles[$Matches['id']]) } }
            elseif ($path -match '/systemusers\((?<id>[0-9a-f-]{36})\)/teammembership_association\z') { $answer = @{ value = @($test.Teams[$Matches['id']]) } }
            elseif ($path -match '/teams\((?<id>[0-9a-f-]{36})\)/teamroles_association\z') { $answer = @{ value = @(& $rolesOf $test.TeamRoles[$Matches['id']]) } }
            elseif ($path -match '/data/SystemUsers\z') { $answer = @{ value = @(& $test.Where $test.FoUsers $filter) } }
            elseif ($path -match '/data/SecurityUserRoles\z') { $answer = @{ value = @(& $test.Where $test.FoRoles $filter) } }
            if ($null -eq $answer) { $status = 404; $answer = @{ error = @{ message = 'made-up: not found' } } }
            if ($path -like '/data/*' -and $answer['value'] -and $query -match '[?&]\$top=(?<top>\d+)') { $answer.value = @($answer.value | Select-Object -First ([int]$Matches['top'])) }
            [pscustomobject]@{ StatusCode = $status; Headers = @{ 'Content-Type' = @('application/json; charset=utf-8') }; Content = ($answer | ConvertTo-Json -Depth 12) }
        }
        # Every write ends here. The fake service then has what was written, so that the read-back is real.
        Mock -ModuleName D365Skills Send-AccessWriteRequest {
            $test = $global:AccessChangeTest
            $test.Written.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Body = $Body; Method = $Method })
            $path = [uri]::UnescapeDataString($Uri.AbsolutePath)
            $accepted = $Method -eq 'GET' ? 200 : ($path -like '/api/data/*' ? 204 : 201)
            $status = $test.WriteStatus -ge 0 ? $test.WriteStatus : $accepted
            $content = '{"error":{"message":"made-up refusal"}}'
            if (($status -eq $accepted -or $test.LoseAnswer) -and -not $test.IgnoreWrite) {
                $data = $Body ? ($Body | ConvertFrom-Json -AsHashtable) : @{}
                if ($path -match '/systemusers\((?<user>[0-9a-f-]{36})\)/systemuserroles_association/\$ref\z') {
                    $test.UserRoles[$Matches['user']].Add(($data['@odata.id'] -replace '\A.*/roles\(|\)\z', ''))
                } elseif ($path -match '/systemusers\(azureactivedirectoryobjectid=(?<person>[0-9a-f-]{36})\)\z') {
                    $person = $test.People | Where-Object { $_.id -eq $Matches['person'] }
                    $newId = '00000000-0000-0000-0000-0000000000c8'
                    $test.Users.Add(@{
                            systemuserid = $newId; fullname = $person.displayName; domainname = $person.userPrincipalName; internalemailaddress = $person.mail
                            azureactivedirectoryobjectid = $person.id; isdisabled = $false; accessmode = 0; applicationid = $null
                            _businessunitid_value = '00000000-0000-0000-0000-0000000000e1'; ('_businessunitid_value@' + 'OData.Community.Display.V1.FormattedValue') = 'Contoso'
                        })
                    $test.UserRoles[$newId] = [System.Collections.Generic.List[string]]@('00000000-0000-0000-0000-0000000000d1')
                    $content = "{`"systemuserid`":`"$newId`",`"domainname`":`"$($person.userPrincipalName)`",`"isdisabled`":false}"
                } elseif ($path -match '/data/SystemUsers\z') { $test.FoUsers.Add($data); $content = $Body }
                elseif ($path -match '/data/SecurityUserRoles\z') {
                    if ($test.RoleStatus) { $data.AssignmentStatus = $test.RoleStatus }
                    $test.FoRoles.Add($data)
                    $content = $Body
                }
            }
            if ($test.LoseAnswer -or $status -eq 0) { return $null }
            if ($status -eq 204) { return [pscustomobject]@{ StatusCode = 204; Headers = @{}; Content = '' } }
            [pscustomobject]@{ StatusCode = $status; Headers = @{ 'Content-Type' = @('application/json; odata.metadata=minimal') }; Content = $content }
        }

        $path = Join-Path $scriptsFolder 'Invoke-D365AccessChange.ps1'
        $projectFolder = New-TestProject
        $preview = { param([string]$Json) & $path -ProjectFolder $projectFolder -DraftFile (New-DraftFile -Json $Json) }
        $execute = { param($Row) & $path -ProjectFolder $projectFolder -Draft $Row.Draft -Execute $Row.ExecuteWord }
        $draftCount = { (Test-Path -LiteralPath $draftFolder) ? @(Get-ChildItem -LiteralPath $draftFolder -File).Count : 0 }
        $roleJson = { param([string]$Role = 'Salesperson', [string]$Person = 'megan@contoso.com', [string]$Environment = 'UAT') @{ operation = 'dataverseRoleAssign'; environment = $Environment; person = $Person; role = $Role } | ConvertTo-Json -Compress }
        $foRoleJson = { param([string]$Role = 'Accountant', [string]$Person = 'megan@contoso.com', [string]$Environment = 'UAT') @{ operation = 'foRoleAssign'; environment = $Environment; person = $Person; role = $Role } | ConvertTo-Json -Compress }
        $addJson = '{"operation":"dataverseUserAdd","environment":"UAT","person":"nestor@contoso.com"}'
        $createJson = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor","userName":"Nestor Wilke","company":"USMF"}'
        $megan = { $global:AccessChangeTest.Users | Where-Object { $_.domainname -eq 'megan@contoso.com' } }
    }

    It 'never sends a write in a preview, and reads only with GET: <Case>' -ForEach @(
        @{ Case = 'a Dataverse role'; Json = '{"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Salesperson"}'; Word = 'AccessDataverseRoleAssign' }
        @{ Case = 'a new Dataverse user'; Json = '{"operation":"dataverseUserAdd","environment":"UAT","person":"nestor@contoso.com"}'; Word = 'AccessDataverseUserAdd' }
        @{ Case = 'an F&O role'; Json = '{"operation":"foRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Accountant"}'; Word = 'AccessFoRoleAssign' }
        @{ Case = 'a new F&O user'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"nestor@contoso.com","userId":"nestor","userName":"Nestor Wilke","company":"USMF"}'; Word = 'AccessFoUserCreate' }
    ) {
        $row = & $preview $Json
        $row.Status | Should -Be 'preview' -Because $row.Note
        $row.Note | Should -BeLike 'Nothing was written.*'
        $row.ExecuteWord | Should -Be $Word
        $row.Draft | Should -Match '\A[0-9a-f]{64}\z'
        $row.SentBefore | Should -Be 'no'
        $row.Project | Should -Be 'Contoso'
        $row.Account | Should -BeLike 'consultant@contoso.com*'
        $global:AccessChangeTest.Written.Count | Should -Be 0
        @($global:AccessChangeTest.Requests | Where-Object { $_ -notlike 'GET *' }) | Should -BeNullOrEmpty
        # Reading a user by the object ID as a key would add the person. Only the write of dataverseUserAdd does that.
        @($global:AccessChangeTest.Requests | Where-Object { $_ -like '*systemusers(azureactivedirectoryobjectid=*' }) | Should -BeNullOrEmpty
        & $draftCount | Should -Be 1
    }

    Context 'One Dataverse role' {
        It 'names the environment and its type in full, the person, the present roles, the new role in the person''s business unit, and how to undo it' {
            $row = & $preview (& $roleJson)
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeNullOrEmpty
            $row.Environment | Should -Be 'UAT (non-production), Dataverse, contoso-uat.crm.dynamics.com'
            $row.Person | Should -Be "Megan Bowen <megan@contoso.com>, user $($id.MeganUser), business unit Contoso"
            $row.PresentRoles | Should -Be 'Basic User; Accounts Team (through the team Contoso Finance)'
            $row.Change | Should -Be "Assign the security role 'Salesperson' of the business unit Contoso (role $($id.Sales))"
            $row.EnvironmentCheck | Should -Be "In the Power Platform: Contoso UAT (contoso-uat.crm.dynamics.com), type Sandbox. The addresses of d365-project.json belong to it: dataverseUrl, foUrl."
            $row.PersonCheck | Should -Be "Microsoft Entra: Megan Bowen <megan@contoso.com>, Member, enabled, object ID $($id.Megan)"
            $row.Account | Should -BeLike 'consultant@contoso.com*Power Platform*Microsoft Entra*d365-service@contoso.com*'
            $row.RoleAllows | Should -BeLike 'Not checked: *System Administrator or System Customizer*copy*'
            $row.Undo | Should -BeLike '*Power Platform admin center*Manage security roles*'
            $row.Documented | Should -Be 'https://learn.microsoft.com/power-apps/developer/data-platform/webapi/associate-disassociate-table-rows'
            $row.Duplicates | Should -Be 'none'
        }

        It 'finds the person by the object ID, and takes the role of the person''s own business unit' {
            ($megan.Invoke())[0]['_businessunitid_value'] = $id.Unit
            ($megan.Invoke())[0]["_businessunitid_value$label"] = 'Contoso Sales unit'
            # Megan has Basic User of the root business unit. The role of her own unit is another one, so this is no duplicate.
            $row = & $preview (& $roleJson 'basic user' $id.Megan.ToUpperInvariant())
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.PresentRoles | Should -BeLike 'Basic User;*'
            $row.Person | Should -BeLike '*megan@contoso.com*business unit Contoso Sales unit'
            $row.Change | Should -Be "Assign the security role 'Basic User' of the business unit Contoso Sales unit (role $($id.UnitBasic))"
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
            $global:AccessChangeTest.Written[0].Body | Should -BeLike "*roles($($id.UnitBasic))*"
        }

        It 'finds a guest by the email: Microsoft Entra gives the account, and the role goes to the user with its object ID' {
            $guestUser = '00000000-0000-0000-0000-0000000000c5'
            $global:AccessChangeTest.Users.Add((New-DataverseUser $guestUser $id.Guest 'Pradeep Gupta' 'pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com'))
            $global:AccessChangeTest.UserRoles[$guestUser] = [System.Collections.Generic.List[string]]::new()
            $row = & $preview (& $roleJson 'Salesperson' 'pradeep@fabrikam.com')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Person | Should -BeLike "Pradeep Gupta <pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com>, user $guestUser*"
            $row.Person | Should -BeLike '*Found in Microsoft Entra by pradeep@fabrikam.com'
            $row.PersonCheck | Should -BeLike "*Guest, enabled, object ID $($id.Guest)*"
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -BeLike 'yes*'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            $global:AccessChangeTest.Written[0].Uri | Should -BeLike "*systemusers($guestUser)*"
            @($global:AccessChangeTest.Requests | Where-Object { $_ -like '*systemusers(azureactivedirectoryobjectid=*' }) | Should -BeNullOrEmpty
        }

        It 'says nothing about a search in Microsoft Entra when the sign-in name is the one of a user' {
            (& $preview (& $roleJson)).Person | Should -Not -BeLike '*Found in*'
            @($global:AccessChangeTest.Requests | Where-Object { $_ -like '*graph.microsoft.com*userPrincipalName eq*' }) | Should -BeNullOrEmpty
        }

        It 'does not offer to add a person when nobody knows if they are a user: Microsoft Entra was not read' {
            $global:AccessChangeTest.Fail['graph.microsoft.com'] = 403
            $row = & $preview (& $roleJson 'Salesperson' 'pradeep@fabrikam.com')
            $row.Status | Should -Be 'not-found'
            $row.Note | Should -BeLike '*guest*Microsoft Entra was not read*403*object ID*Nothing was sent.'
            $row.Note | Should -Not -BeLike '*dataverseUserAdd*'
            $row.Note | Should -Not -BeLike '*make a new user*'
            [regex]::Matches($row.Note, 'Nothing was sent').Count | Should -Be 1
            & $draftCount | Should -Be 0
        }

        It 'refuses <Case> with <Status>, saves no draft and writes nothing' -ForEach @(
            @{ Case = 'the email of a guest who is not a user of the environment'; Status = 'not-found'; Like = '*Pradeep Gupta*not a user*dataverseUserAdd*'; Person = 'pradeep@fabrikam.com' }
            @{ Case = 'an address that no account has'; Status = 'not-found'; Like = '*No account in Microsoft Entra*'; Person = 'nobody@contoso.com' }
            @{ Case = 'the email of two guests'; Status = 'several-found'; Like = '*2 accounts*'; Person = 'pradeep@fabrikam.com'; Change = { $global:AccessChangeTest.People.Add((New-TestPerson '00000000-0000-0000-0000-0000000000a4' 'Pradeep G.' 'pradeep.g_fabrikam.com#EXT#@contoso.onmicrosoft.com' 'pradeep@fabrikam.com' 'Guest')) } }
            @{ Case = 'the email of a guest whose sign-in is turned off'; Status = 'refused'; Like = '*sign-in is turned off*'; Person = 'pradeep@fabrikam.com'; Change = { ($global:AccessChangeTest.People | Where-Object { $_.id -eq $id.Guest }).accountEnabled = $false } }
            @{ Case = 'an object ID that no user has'; Status = 'not-found'; Like = '*not a user*'; Person = '00000000-0000-0000-0000-0000000000a5' }
            @{ Case = 'a sign-in name that two users have'; Status = 'several-found'; Like = '*2 users*object ID*'; Change = { $global:AccessChangeTest.Users.Add((New-DataverseUser '00000000-0000-0000-0000-0000000000c7' '00000000-0000-0000-0000-0000000000a6' 'Megan Bowen (old)' 'megan@contoso.com')) } }
            @{ Case = 'a person who is not a user of the environment'; Status = 'not-found'; Like = '*not a user*dataverseUserAdd*'; Person = 'nestor@contoso.com' }
            @{ Case = 'a disabled user'; Status = 'refused'; Like = '*disabled*'; Change = { ($megan.Invoke())[0].isdisabled = $true } }
            @{ Case = 'an application user'; Status = 'refused'; Like = '*application user*'; Change = { ($megan.Invoke())[0].applicationid = '00000000-0000-0000-0000-00000000aaaa' } }
            @{ Case = 'a support user'; Status = 'refused'; Like = '*Support User*'; Change = { ($megan.Invoke())[0].accessmode = 3 } }
            @{ Case = 'a delegated administrator'; Status = 'refused'; Like = '*Delegated Admin*'; Change = { ($megan.Invoke())[0].accessmode = 5 } }
            @{ Case = 'a user that is not connected to an account in Microsoft Entra'; Status = 'refused'; Like = '*Microsoft Entra*'; Change = { ($megan.Invoke())[0].azureactivedirectoryobjectid = $null } }
            @{ Case = 'an answer without the access mode'; Status = 'failed'; Like = '*unexpected answer*'; Change = { ($megan.Invoke())[0].Remove('accessmode') } }
            @{ Case = 'an answer without the field for application users'; Status = 'failed'; Like = '*unexpected answer*'; Change = { ($megan.Invoke())[0].Remove('applicationid') } }
            @{ Case = 'an answer that does not say whether the user is disabled'; Status = 'failed'; Like = '*unexpected answer*'; Change = { ($megan.Invoke())[0].isdisabled = 'no' } }
            @{ Case = 'an answer that does not say whether the role is a standard role'; Status = 'failed'; Like = '*unexpected answer*'; Change = { ($global:AccessChangeTest.Roles | Where-Object { $_.roleid -eq $id.Sales }).Remove('_roletemplateid_value') } }
            @{ Case = 'a role that the business unit of the person does not have'; Status = 'not-found'; Like = "*no security role 'Unit Planner' in the business unit Contoso*"; Role = 'Unit Planner' }
            @{ Case = 'a role name that fits two roles of the business unit'; Status = 'several-found'; Like = '*2 security roles*'; Change = { $global:AccessChangeTest.Roles.Add(@{ roleid = '00000000-0000-0000-0000-0000000000dd'; name = 'Salesperson'; _businessunitid_value = $id.Root; _parentrootroleid_value = '00000000-0000-0000-0000-0000000000dd' }) } }
            @{ Case = 'a role that the person has already'; Status = 'duplicate'; Like = '*has this role already*No draft was saved*'; Role = 'Basic User' }
            @{ Case = 'an environment that is not in the configuration'; Status = 'config-error'; Like = "*Environment 'DEV'*"; Environment = 'DEV' }
            @{ Case = 'an environment without Dataverse'; Status = 'not-configured'; Like = '*dataverseUrl*'; Environment = 'BC UAT' }
            @{ Case = 'users that could not be read'; Status = 'access-denied'; Like = '*403*'; Change = { $global:AccessChangeTest.Fail['/systemusers?'] = 403 } }
            @{ Case = 'a person whom an account that sees only itself did not find'; Status = 'access-denied'; Like = "*only itself*isn't sure*"; Person = 'alex@contoso.com'; Change = { $null = $global:AccessChangeTest.Users.RemoveAll({ param($item) $item.domainname -ne 'consultant@contoso.com' }) } }
            @{ Case = 'a user with another sign-in name than the one that was asked for'; Status = 'failed'; Like = '*unexpected answer*'; Person = 'meg?n@contoso.com'; Change = { $global:AccessChangeTest.Loose = $true } }
            @{ Case = 'a role with another name than the one that was asked for'; Status = 'not-found'; Like = '*exact name*'; Role = 'S?lesperson'; Change = { $global:AccessChangeTest.Loose = $true } }
            @{ Case = 'roles of the person that could not be read'; Status = 'failed'; Like = '*500*'; Change = { $global:AccessChangeTest.Fail['systemuserroles_association'] = 500 } }
            @{ Case = 'a list of users that ends in a sign-in page'; Status = 'sign-in-required'; Like = '*401*'; Change = { $global:AccessChangeTest.Fail['/systemusers?'] = 401 } }
        ) {
            if ($_.ContainsKey('Change')) { & $Change }
            $row = & $preview (& $roleJson ($_['Role'] ?? 'Salesperson') ($_['Person'] ?? 'megan@contoso.com') ($_['Environment'] ?? 'UAT'))
            $row.Status | Should -Be $Status -Because $row.Note
            $row.Note | Should -BeLike $Like
            $row.Note | Should -Match 'Nothing was (sent|written)'
            $row.PSObject.Properties['Draft']?.Value | Should -BeNullOrEmpty
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'warns in the first line about <Role>, and says in one line what the role lets the person do' -ForEach @(
            @{ Role = 'System Administrator'; Allows = '*customize and administer*all data*' }, @{ Role = 'System Customizer'; Allows = '*customize*' }
        ) {
            $row = & $preview (& $roleJson $Role)
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike "ADMINISTRATOR ROLE: $Role*"
            $row.RoleAllows | Should -BeLike $Allows
            $row.RoleAllows | Should -Not -Match "`n"
            $row.Note | Should -BeLike '*Start the question with the Warning*'
            @($row.PSObject.Properties.Name)[0] | Should -Be 'Warning'
        }

        It 'knows a standard administrator role by its template, also under another name, and by its name without a template' {
            ($global:AccessChangeTest.Roles | Where-Object { $_.roleid -eq $id.Admin }).name = 'Systemadministrator'
            $row = & $preview (& $roleJson 'Systemadministrator')
            $row.Warning | Should -BeLike 'ADMINISTRATOR ROLE: Systemadministrator (System Administrator): *'
            $row.RoleAllows | Should -Not -BeLike 'Not checked*'
            ($global:AccessChangeTest.Roles | Where-Object { $_.roleid -eq $id.Customizer })._roletemplateid_value = $null
            (& $preview (& $roleJson 'System Customizer')).Warning | Should -BeLike 'ADMINISTRATOR ROLE: System Customizer: *'
        }

        It 'warns in the list of the roles of another person too, when the role has another name' {
            ($global:AccessChangeTest.Roles | Where-Object { $_.roleid -eq $id.Admin }).name = 'Systemadministrator'
            $rows = @(& $path -ProjectFolder (New-TestProject) -Environment 'UAT' -System Dataverse -Person 'megan@contoso.com' -LikePerson 'alex@contoso.com')
            ($rows | Where-Object { $_.PSObject.Properties['Role'] -and $_.Role -eq 'Systemadministrator' }).Warning | Should -BeLike 'ADMINISTRATOR ROLE*'
        }

        It 'warns in the first line about a production environment, and names it in full' {
            $row = & $preview (& $roleJson 'Salesperson' 'megan@contoso.com' 'PROD')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike 'PRODUCTION: PROD (production), Dataverse, contoso.crm.dynamics.com*'
            $row.Environment | Should -Be 'PROD (production), Dataverse, contoso.crm.dynamics.com'
        }

        It 'says what d365-project.json and the service say about the type, when the entry has no type' {
            (& $preview (& $roleJson)).Note | Should -Not -BeLike '*type of the environment*'
            $folder = New-TestProject -Change { param($config) ($config.environments | Where-Object { $_.name -eq 'UAT' }).Remove('type') }
            $row = & $path -ProjectFolder $folder -DraftFile (New-DraftFile -Json (& $roleJson))
            $row.Warning | Should -BeLike 'PRODUCTION: UAT (production)*without a type counts as production*'
            $row.Warning | Should -Not -BeLike '*is a production environment*'
            $row.Warning | Should -BeLike '*The Power Platform says Sandbox*'
        }

        It 'says first that the person is the signed-in account itself, then production, then the administrator role' {
            $global:AccessChangeTest.UserRoles[$id.MeUser].Clear()
            $row = & $preview (& $roleJson 'System Administrator' 'consultant@contoso.com' 'PROD')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -Match '(?s)\AYOUR OWN ACCOUNT: .*consultant@contoso\.com.*PRODUCTION: PROD .*ADMINISTRATOR ROLE: System Administrator'
            $other = & $preview (& $roleJson 'System Administrator')
            $other.Warning | Should -Not -BeLike '*YOUR OWN ACCOUNT*'
        }

        It 'finds the signed-in account by its object ID when Dataverse still has an old sign-in name' {
            $global:AccessChangeTest.TokenObjectId = $id.Me
            $me = $global:AccessChangeTest.Users | Where-Object { $_.systemuserid -eq $id.MeUser }
            $me.domainname = 'consultant.old@contoso.com'
            $me.internalemailaddress = 'consultant.old@contoso.com'
            $row = & $preview (& $roleJson 'Salesperson' 'consultant.old@contoso.com')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike 'YOUR OWN ACCOUNT: consultant.old@contoso.com*consultant@contoso.com*'
            (& $preview (& $roleJson)).Warning | Should -BeNullOrEmpty
        }

        It 'finds the signed-in account also when it is a guest' {
            $folder = New-TestProject -Change { param($config) $config.access.data = 'guest' }
            $global:AccessChangeTest.Users.Add((New-DataverseUser '00000000-0000-0000-0000-0000000000c6' '00000000-0000-0000-0000-0000000000a5' 'Consultant (partner)' 'consultant_partner.example#EXT#@contoso.onmicrosoft.com'))
            $global:AccessChangeTest.People.Add((New-TestPerson '00000000-0000-0000-0000-0000000000a5' 'Consultant (partner)' 'consultant_partner.example#EXT#@contoso.onmicrosoft.com' 'consultant@partner.example' 'Guest'))
            $global:AccessChangeTest.UserRoles['00000000-0000-0000-0000-0000000000c6'] = [System.Collections.Generic.List[string]]::new()
            $row = & $path -ProjectFolder $folder -DraftFile (New-DraftFile -Json (& $roleJson 'Salesperson' 'consultant_partner.example#EXT#@contoso.onmicrosoft.com'))
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Account | Should -BeLike 'consultant@partner.example;*'
            $row.Warning | Should -BeLike 'YOUR OWN ACCOUNT:*'
        }

        It 'assigns the role once, reads it back, and never sends the same draft again' {
            $row = & $preview (& $roleJson)
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -BeLike 'yes*'
            $done.Operation | Should -Be 'dataverseRoleAssign'
            $done.Person | Should -BeLike 'Megan Bowen <megan@contoso.com>*'
            $done.Warning | Should -BeNullOrEmpty
            $global:AccessChangeTest.Written.Count | Should -Be 1
            $global:AccessChangeTest.Written[0].Method | Should -Be 'POST'
            $global:AccessChangeTest.Written[0].Uri | Should -Be "https://contoso-uat.crm.dynamics.com/api/data/v9.2/systemusers($($id.MeganUser))/systemuserroles_association/`$ref"
            $global:AccessChangeTest.UserRoles[$id.MeganUser] | Should -Contain $id.Sales
            $again = & $execute $row
            $again.Status | Should -Be 'draft-error'
            $again.Note | Should -BeLike '*Nothing was sent*'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            (& $preview (& $roleJson)).Status | Should -Be 'duplicate'
        }

        It 'reads everything again right before the request: the last read comes after all reads of the preview, and before the write' {
            $row = & $preview (& $roleJson)
            $before = $global:AccessChangeTest.Requests.Count
            $null = & $execute $row
            $reads = @($global:AccessChangeTest.Requests | Select-Object -Skip $before)
            @($reads | Where-Object { $_ -like '*/systemusers?*' }).Count | Should -BeGreaterThan 0
            @($reads | Where-Object { $_ -like '*/roles?*' }).Count | Should -BeGreaterThan 0
            @($reads | Where-Object { $_ -like '*systemuserroles_association*' }).Count | Should -Be 2 -Because 'once before the request and once to read it back'
        }

        It 'sends nothing with the word of another operation' {
            $row = & $preview (& $roleJson)
            $result = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AccessDataverseUserAdd'
            $result.Status | Should -Be 'config-error'
            $result.Note | Should -BeLike '*Nothing was sent*'
            $global:AccessChangeTest.Written.Count | Should -Be 0
            { & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'yes' } | Should -Throw
        }

        It 'stops with <Status> when <Case> after the preview' -ForEach @(
            @{ Case = 'the user was disabled'; Status = 'refused'; Change = { ($megan.Invoke())[0].isdisabled = $true } }
            @{ Case = 'the person got another role'; Status = 'state-changed'; Change = { $global:AccessChangeTest.UserRoles[$id.MeganUser].Add($id.Customizer) } }
            @{ Case = 'the person lost a role'; Status = 'state-changed'; Change = { $global:AccessChangeTest.UserRoles[$id.MeganUser].Clear() } }
            @{ Case = 'the person got this role, maybe by an earlier attempt'; Status = 'duplicate'; Change = { $global:AccessChangeTest.UserRoles[$id.MeganUser].Add($id.Sales) } }
            @{ Case = 'the person moved to another business unit'; Status = 'not-found'; Change = { ($megan.Invoke())[0]['_businessunitid_value'] = $id.Unit } }
            @{ Case = 'the role was deleted'; Status = 'not-found'; Change = { $null = $global:AccessChangeTest.Roles.RemoveAll({ param($item) $item.roleid -eq $id.Sales }) } }
            @{ Case = 'the role was replaced by another one with the same name'; Status = 'state-changed'; Change = { ($global:AccessChangeTest.Roles | Where-Object { $_.roleid -eq $id.Sales }).roleid = '00000000-0000-0000-0000-0000000000de' } }
            @{ Case = 'the environment became a production environment in the configuration'; Status = 'state-changed'; Change = {
                    $file = Join-Path $projectFolder 'd365-project.json'
                    (Get-Content -LiteralPath $file -Raw).Replace('"non-production"', '"production"') | Set-Content -LiteralPath $file -Encoding utf8
                }
            }
            @{ Case = 'the users can not be read any more'; Status = 'access-denied'; Change = { $global:AccessChangeTest.Fail['/systemusers?'] = 403 } }
            @{ Case = 'the project now uses another account than in the preview'; Status = 'wrong-identity'; Change = {
                    $file = Join-Path $projectFolder 'd365-project.json'
                    $config = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
                    $config.access.data = 'guest'
                    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $file -Encoding utf8
                }
            }
        ) {
            $row = & $preview (& $roleJson)
            $row.Status | Should -Be 'preview' -Because $row.Note
            & $Change
            $result = & $execute $row
            $result.Status | Should -Be $Status -Because $result.Note
            $result.Note | Should -Match 'Nothing was (sent|written)'
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'stops with <Status> when <Case>: the same checks as for a read' -ForEach @(
            @{ Case = 'the country of the network is blocked'; Status = 'network-rule'; Change = { $global:AccessChangeTest.Country = 'CA' } }
            @{ Case = 'the Azure CLI is signed in with another account'; Status = 'wrong-identity'; Change = { $global:AccessChangeTest.TokenAccount = 'megan@contoso.com' } }
            @{ Case = 'the token is of another tenant'; Status = 'wrong-identity'; Change = { $global:AccessChangeTest.TokenTenant = '00000000-0000-0000-0000-0000000000ff' } }
        ) {
            $row = & $preview (& $roleJson)
            $row.Status | Should -Be 'preview' -Because $row.Note
            & $Change
            $result = & $execute $row
            $result.Status | Should -Be $Status -Because $result.Note
            $result.Note | Should -Match 'Nothing was (sent|written)'
            $global:AccessChangeTest.Written.Count | Should -Be 0
            # A preview is stopped in the same way.
            (& $preview (& $roleJson 'System Customizer')).Status | Should -Be $Status
        }

        It 'reports <Status> for <Case>, and never sends again' -ForEach @(
            @{ Case = 'HTTP 403'; Code = 403; Status = 'rejected'; Like = '*refused it (HTTP 403)*made-up refusal*Nothing was written*' }
            @{ Case = 'HTTP 500'; Code = 500; Status = 'unknown'; Like = "*It may have been written*Don't send it again*new preview*" }
            @{ Case = 'no answer'; Code = 0; Status = 'unknown'; Like = "*no answer*It may have been written*Don't send it again*" }
        ) {
            $row = & $preview (& $roleJson)
            $global:AccessChangeTest.WriteStatus = $Code
            $result = & $execute $row
            $result.Status | Should -Be $Status
            $result.Note | Should -BeLike $Like
            $result.Verified | Should -BeNullOrEmpty
            $global:AccessChangeTest.Written.Count | Should -Be 1
            (& $execute $row).Status | Should -Be 'draft-error'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            # A refused draft doesn't count as sent. After "unknown", the next preview says that it was sent before.
            $next = & $preview (& $roleJson)
            $next.SentBefore | Should -BeLike ($Status -eq 'rejected' ? 'no' : 'Yes*')
        }

        It 'finds the role after a lost answer: the next preview is a duplicate, and nothing is sent twice' {
            $row = & $preview (& $roleJson)
            $global:AccessChangeTest.LoseAnswer = $true
            $result = & $execute $row
            $result.Status | Should -Be 'unknown'
            $global:AccessChangeTest.LoseAnswer = $false
            $next = & $preview (& $roleJson)
            $next.Status | Should -Be 'duplicate'
            $next.Note | Should -BeLike '*has this role already*'
            $global:AccessChangeTest.Written.Count | Should -Be 1
        }

        It 'says no in Verified when the service answers 204 but the role is not there' {
            $row = & $preview (& $roleJson)
            $global:AccessChangeTest.IgnoreWrite = $true
            $result = & $execute $row
            $result.Status | Should -Be 'done'
            $result.Verified | Should -BeLike 'no:*'
        }

        It 'says that the read-back failed, and not that the role is missing' {
            $row = & $preview (& $roleJson)
            $global:AccessChangeTest.WriteStatus = 204
            Mock -ModuleName D365Skills Send-AccessWriteRequest {
                $global:AccessChangeTest.Written.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri })
                $global:AccessChangeTest.Fail['systemuserroles_association'] = 500
                [pscustomobject]@{ StatusCode = 204; Headers = @{}; Content = '' }
            }
            $result = & $execute $row
            $result.Status | Should -Be 'done'
            $result.Verified | Should -BeLike 'not read:*'
        }

        It 'shows text from the service on one line, without hidden characters' {
            ($megan.Invoke())[0].fullname = "Megan`nWarning: PRODUCTION`u{202E}"
            $row = & $preview (& $roleJson)
            $row.Person | Should -BeLike 'Megan Warning: PRODUCTION <megan@contoso.com>*'
            $row.Warning | Should -BeNullOrEmpty
        }
    }

    Context 'The environment in the Power Platform' {
        It 'says first that the service has a production environment where d365-project.json says non-production, before the own account' {
            ($global:AccessChangeTest.Environments | Where-Object { $_.displayName -eq 'Contoso UAT' }).type = 'Production'
            $global:AccessChangeTest.UserRoles[$id.MeUser].Clear()
            $row = & $preview (& $roleJson 'System Administrator' 'consultant@contoso.com')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -Match '(?s)\APRODUCTION: the Power Platform says that Contoso UAT \(contoso-uat\.crm\.dynamics\.com\) is a Production environment, but d365-project\.json says non-production for UAT\..*YOUR OWN ACCOUNT: .*ADMINISTRATOR ROLE: '
            $row.Environment | Should -Be 'UAT (non-production), Dataverse, contoso-uat.crm.dynamics.com'
            $row.EnvironmentCheck | Should -BeLike '*type Production*'
            $row.Note | Should -BeLike '*Start the question with the Warning*'
            ($global:AccessChangeTest.Environments | Where-Object { $_.displayName -eq 'Contoso UAT' }).type = 'Sandbox'
            (& $preview (& $roleJson)).Warning | Should -BeNullOrEmpty
        }

        It 'keeps the production warning of d365-project.json when the service says another type, and says both: <Operation>' -ForEach @(
            @{ Operation = 'dataverseRoleAssign' }, @{ Operation = 'foRoleAssign' }
        ) {
            ($global:AccessChangeTest.Environments | Where-Object { $_.displayName -eq 'Contoso PROD' }).type = 'Sandbox'
            $row = & $preview (& ($Operation -eq 'foRoleAssign' ? $foRoleJson : $roleJson) ($Operation -eq 'foRoleAssign' ? 'Accountant' : 'Salesperson') 'megan@contoso.com' 'PROD')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike 'PRODUCTION: PROD (production), *d365-project.json says so*The Power Platform says Sandbox*'
        }

        It 'goes on, and says at the start that the type and the addresses were not checked, when <Case>: <Operation>' -ForEach @(
            @{ Case = 'the account may not read the environment'; Operation = 'dataverseRoleAssign'; Status = 'access-denied'; Change = { $global:AccessChangeTest.Fail['api.powerplatform.com'] = 403 } }
            @{ Case = 'the account may not read the environment'; Operation = 'foRoleAssign'; Status = 'access-denied'; Change = { $global:AccessChangeTest.Fail['api.powerplatform.com'] = 403 } }
            @{ Case = 'the account may not read the environment'; Operation = 'dataverseUserAdd'; Status = 'access-denied'; Change = { $global:AccessChangeTest.Fail['api.powerplatform.com'] = 403 } }
            @{ Case = 'the account may not read the environment'; Operation = 'foUserCreate'; Status = 'access-denied'; Change = { $global:AccessChangeTest.Fail['api.powerplatform.com'] = 403 } }
            @{ Case = 'the service answers with an error'; Operation = 'dataverseRoleAssign'; Status = 'failed'; Change = { $global:AccessChangeTest.Fail['api.powerplatform.com'] = 500 } }
            @{ Case = 'the environment with the ID of the project is not found'; Operation = 'dataverseRoleAssign'; Status = 'not-found'; Change = { $global:AccessChangeTest.Environments.RemoveAt(0) } }
            @{ Case = 'the answer has no type'; Operation = 'dataverseRoleAssign'; Status = ''; Change = { $global:AccessChangeTest.Environments[0].Remove('type') } }
        ) {
            & $Change
            $json = switch ($Operation) { 'dataverseRoleAssign' { & $roleJson } 'foRoleAssign' { & $foRoleJson } 'dataverseUserAdd' { $addJson } 'foUserCreate' { $createJson } }
            $row = & $preview $json
            $row.Status | Should -Be 'preview' -Because $row.Note
            if ($Status) {
                $row.Warning | Should -BeLike "NOT CHECKED: the type and the addresses of the environment were not read from the Power Platform ($Status)*only what d365-project.json says*"
                $row.EnvironmentCheck | Should -BeLike "not checked ($Status): *"
            } else {
                $row.Warning | Should -BeLike 'NOT CHECKED: the Power Platform gave no type for Contoso UAT*'
            }
            $row.Note | Should -BeLike '*Start the question with the Warning*'
            # The change can still be made, and the read is tried again before it.
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
        }

        It 'says "not checked" when none of the environments that the account sees has the address of the entry' {
            $null = $global:AccessChangeTest.Environments.RemoveAll({ param($item) $item.displayName -eq 'Contoso PROD' })
            $row = & $preview (& $roleJson 'Salesperson' 'megan@contoso.com' 'PROD')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -Match '(?s)\APRODUCTION: PROD \(production\).*NOT CHECKED: the type and the addresses.*\(not-found\)'
        }

        It 'stops when the ID and an address of the entry belong to two environments: <Field>' -ForEach @(
            @{ Field = 'dataverseUrl'; Change = { $global:AccessChangeTest.Environments[0].url = 'https://contoso-dev.crm.dynamics.com/' } }
            @{ Field = 'foUrl'; Change = { $global:AccessChangeTest.Environments[0].finOpsMetadata.url = 'https://contoso-dev.operations.dynamics.com/' } }
        ) {
            & $Change
            foreach ($json in (& $roleJson), (& $foRoleJson), $addJson, $createJson) {
                $row = & $preview $json
                $row.Status | Should -Be 'config-error' -Because $row.Note
                $row.Note | Should -BeLike "*$Field of 'UAT'*Nothing was sent*"
            }
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'stops when the two addresses of an entry without an ID belong to two environments' {
            ($global:AccessChangeTest.Environments | Where-Object { $_.displayName -eq 'Contoso PROD' }).finOpsMetadata.url = 'https://contoso-other.operations.dynamics.com/'
            foreach ($json in (& $roleJson 'Salesperson' 'megan@contoso.com' 'PROD'), (& $foRoleJson 'Accountant' 'megan@contoso.com' 'PROD')) {
                $row = & $preview $json
                $row.Status | Should -Be 'config-error' -Because $row.Note
                $row.Note | Should -BeLike "*foUrl of 'PROD' is contoso.operations.dynamics.com*contoso-other.operations.dynamics.com*Nothing was sent*"
            }
            & $draftCount | Should -Be 0
        }

        It 'says "not checked", never "belong to it", when the service shows <Case>' -ForEach @(
            @{ Case = 'none of the two addresses of the entry'; Like = 'NOT CHECKED: the Power Platform shows no Dataverse and no F&O address for Contoso UAT*contoso-uat.crm.dynamics.com*contoso-uat.operations.dynamics.com*'
                Change = { $global:AccessChangeTest.Environments[0].Remove('url'); $global:AccessChangeTest.Environments[0].Remove('finOpsMetadata') }
            }
            @{ Case = 'no F&O address'; Like = 'NOT CHECKED: the Power Platform shows no F&O address for Contoso UAT*contoso-uat.operations.dynamics.com*'; Change = { $global:AccessChangeTest.Environments[0].Remove('finOpsMetadata') } }
            @{ Case = 'no Dataverse address'; Like = 'NOT CHECKED: the Power Platform shows no Dataverse address for Contoso UAT*contoso-uat.crm.dynamics.com*'; Change = { $global:AccessChangeTest.Environments[0].Remove('url') } }
        ) {
            & $Change
            foreach ($json in (& $roleJson), (& $foRoleJson)) {
                $row = & $preview $json
                $row.Status | Should -Be 'preview' -Because $row.Note
                $row.Warning | Should -BeLike $Like
                $row.EnvironmentCheck | Should -BeLike '*Not checked: *'
                $row.EnvironmentCheck | Should -Not -BeLike '*The addresses of d365-project.json belong to it*'
            }
        }

        It 'stops with state-changed when <Case> after the preview' -ForEach @(
            @{ Case = 'the service has another type'; Change = { $global:AccessChangeTest.Environments[0].type = 'Production' } }
            @{ Case = 'the environment can not be read any more'; Change = { $global:AccessChangeTest.Fail['api.powerplatform.com'] = 403 } }
            @{ Case = 'the service shows no F&O address any more'; Change = { $global:AccessChangeTest.Environments[0].Remove('finOpsMetadata') } }
        ) {
            $row = & $preview (& $roleJson)
            $row.Warning | Should -BeNullOrEmpty
            & $Change
            $result = & $execute $row
            $result.Status | Should -Be 'state-changed' -Because $result.Note
            $result.Note | Should -BeLike '*environmentCheck*Nothing was sent*'
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }
    }

    Context 'The account in Microsoft Entra of a user who gets a role' {
        BeforeEach {
            $jsonOf = { param([string]$Operation, [string]$Person = 'megan@contoso.com') $Operation -eq 'foRoleAssign' ? (& $foRoleJson 'Accountant' $Person) : (& $roleJson 'Salesperson' $Person) }
            $account = { param([string]$ObjectId = $id.Megan) $global:AccessChangeTest.People | Where-Object { $_.id -eq $ObjectId } }
        }

        It 'refuses <Case> with <Status>, saves no draft and writes nothing: <Operation>' -ForEach @(
            @{ Operation = 'dataverseRoleAssign'; Case = 'a user whose account was deleted'; Status = 'refused'; Like = "*isn't in Microsoft Entra any more*"; Change = { $null = $global:AccessChangeTest.People.Remove((& $account)) } }
            @{ Operation = 'foRoleAssign'; Case = 'a user whose account was deleted or renamed'; Status = 'refused'; Like = "*isn't in Microsoft Entra any more*"; Change = { $null = $global:AccessChangeTest.People.Remove((& $account)) } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'a user whose account is disabled'; Status = 'refused'; Like = '*sign-in is turned off*'; Change = { (& $account).accountEnabled = $false } }
            @{ Operation = 'foRoleAssign'; Case = 'a user whose account is disabled'; Status = 'refused'; Like = '*sign-in is turned off*'; Change = { (& $account).accountEnabled = $false } }
            @{ Operation = 'foRoleAssign'; Case = 'a sign-in name that two accounts have'; Status = 'several-found'; Like = '*2 accounts*'; Change = { $global:AccessChangeTest.People.Add((New-TestPerson '00000000-0000-0000-0000-0000000000a4' 'Megan B.' 'megan_contoso.com#EXT#@contoso.onmicrosoft.com' 'megan@contoso.com' 'Guest')) } }
            @{ Operation = 'foRoleAssign'; Case = 'an F&O user without a sign-in name'; Status = 'refused'; Like = '*no sign-in name*'; Person = 'megan'; Change = { ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'megan').Alias = '' } }
            @{ Operation = 'foRoleAssign'; Case = 'a sign-in name that is only the email of another account of the tenant'; Status = 'refused'; Like = "*isn't in Microsoft Entra any more*"; Change = { (& $account).userPrincipalName = 'megan.bowen@contoso.com' } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'an answer that does not say whether the account is enabled'; Status = 'failed'; Like = '*unexpected answer*'; Change = { (& $account).accountEnabled = 'yes' } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'an answer with another account than the one of the user'; Status = 'refused'; Like = "*isn't in Microsoft Entra any more*"; Change = { (& $account).id = '00000000-0000-0000-0000-0000000000a3' } }
        ) {
            & $Change
            $row = & $preview (& $jsonOf $Operation ($_['Person'] ?? 'megan@contoso.com'))
            $row.Status | Should -Be $Status -Because $row.Note
            $row.Note | Should -BeLike $Like
            $row.Note | Should -BeLike '*Nothing was sent*'
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'goes on, and says at the start that Microsoft Entra was not read, when <Case>: <Operation>' -ForEach @(
            @{ Operation = 'dataverseRoleAssign'; Case = 'the directory can not be read'; Status = 'access-denied'; Folder = $false }
            @{ Operation = 'foRoleAssign'; Case = 'the directory can not be read'; Status = 'access-denied'; Folder = $false }
            @{ Operation = 'dataverseRoleAssign'; Case = 'no account is set for the directory'; Status = 'not-configured'; Folder = $true }
        ) {
            $global:AccessChangeTest.Fail['graph.microsoft.com'] = 403
            $where = $Folder ? (New-TestProject -Change { param($config) $config.access.Remove('environmentAdmin') }) : $projectFolder
            $row = & $path -ProjectFolder $where -DraftFile (New-DraftFile -Json (& $jsonOf $Operation))
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike "*NOT CHECKED: Microsoft Entra was not read ($Status)*still exists and is enabled*"
            $row.PersonCheck | Should -BeLike "not checked ($Status): *"
            $row.Note | Should -BeLike '*Start the question with the Warning*'
        }

        It 'shows the sign-in name of Microsoft Entra when the user row still has an old one' {
            $global:AccessChangeTest.TokenObjectId = $id.Me
            $me = $global:AccessChangeTest.Users | Where-Object { $_.systemuserid -eq $id.MeUser }
            $me.domainname = 'consultant.old@contoso.com'
            $row = & $preview (& $roleJson 'Salesperson' 'consultant.old@contoso.com')
            $row.PersonCheck | Should -Be "Microsoft Entra: Consultant One <consultant@contoso.com>, Member, enabled, object ID $($id.Me). The user row still has the sign-in name consultant.old@contoso.com"
            $row.Warning | Should -BeLike '*OLD SIGN-IN NAME: *consultant.old@contoso.com*consultant@contoso.com*'
            (& $preview (& $roleJson)).Warning | Should -BeNullOrEmpty
        }

        It 'knows the own account in F&O by its object ID, when F&O has the email and not the sign-in name' {
            $global:AccessChangeTest.TokenObjectId = $id.Me
            (& $account $id.Me).mail = 'c.one@fabrikam.com'
            (& $account $id.Me).userPrincipalName = 'c.one_fabrikam.com#EXT#@contoso.onmicrosoft.com'
            ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'consultant').Alias = 'c.one@fabrikam.com'
            ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'consultant').Email = 'c.one@fabrikam.com'
            $row = & $preview (& $foRoleJson 'Accountant' 'consultant')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike 'YOUR OWN ACCOUNT: c.one@fabrikam.com*'
        }

        It 'stops with <Status> when <Case> after the preview: <Operation>' -ForEach @(
            @{ Operation = 'dataverseRoleAssign'; Case = 'the account was disabled'; Status = 'refused'; Change = { (& $account).accountEnabled = $false } }
            @{ Operation = 'foRoleAssign'; Case = 'the account was disabled'; Status = 'refused'; Change = { (& $account).accountEnabled = $false } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'the account was deleted'; Status = 'refused'; Change = { $null = $global:AccessChangeTest.People.Remove((& $account)) } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'the account got another sign-in name'; Status = 'state-changed'; Change = { (& $account).userPrincipalName = 'megan.bowen@contoso.com' } }
            @{ Operation = 'foRoleAssign'; Case = 'the sign-in name now belongs to another account'; Status = 'state-changed'; Change = { (& $account).id = '00000000-0000-0000-0000-0000000000a3' } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'the user row now belongs to another account'; Status = 'state-changed'; Change = { ($megan.Invoke())[0].azureactivedirectoryobjectid = $id.Nestor } }
            @{ Operation = 'dataverseRoleAssign'; Case = 'Microsoft Entra can not be read any more'; Status = 'state-changed'; Change = { $global:AccessChangeTest.Fail['graph.microsoft.com'] = 403 } }
        ) {
            $row = & $preview (& $jsonOf $Operation)
            $row.Status | Should -Be 'preview' -Because $row.Note
            & $Change
            $result = & $execute $row
            $result.Status | Should -Be $Status -Because $result.Note
            $result.Note | Should -BeLike '*Nothing was sent*'
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }
    }

    Context 'A person who is not in Dataverse yet' {
        It 'names the person from Microsoft Entra, and says what Microsoft does when it adds a user' {
            $row = & $preview $addJson
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Environment | Should -Be 'UAT (non-production), Dataverse, contoso-uat.crm.dynamics.com'
            $row.Person | Should -Be "Nestor Wilke <nestor@contoso.com>, Member, object ID $($id.Nestor)"
            $row.PresentRoles | Should -Be 'not a user of this environment yet'
            $row.Change | Should -BeLike 'Add the person as a user*'
            $row.Details | Should -BeLike '*root business unit*license*security group*'
            $row.Details | Should -BeLike '*administrators of the tenant*' -Because 'Microsoft adds them without a license and outside the group'
            $row.Undo | Should -BeLike "*can't remove*"
            $row.Undo | Should -Not -BeLike '*only after the account is deleted*' -Because 'Microsoft has a setting that also allows other disabled users'
            $row.Documented | Should -Be 'https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#retrieve-a-user'
            $row.Account | Should -BeLike '*consultant@contoso.com*d365-service@contoso.com*'
        }

        It 'shows the sign-in name of the account that was found, when it is not the address of the draft: <Operation>' -ForEach @(
            @{ Operation = 'dataverseUserAdd'; Json = '{"operation":"dataverseUserAdd","environment":"UAT","person":"pradeep@fabrikam.com"}' }
            @{ Operation = 'foUserCreate'; Json = '{"operation":"foUserCreate","environment":"UAT","person":"pradeep@fabrikam.com","userId":"pradeep","userName":"Pradeep Gupta","company":"USMF","homeDomain":"fabrikam.com"}' }
        ) {
            $row = & $preview $Json
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Person | Should -Be "Pradeep Gupta <pradeep@fabrikam.com>, Guest, object ID $($id.Guest), sign-in name pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com"
        }

        It 'does not add a guest who is a user already, and tells the sign-in name that Dataverse has' {
            $global:AccessChangeTest.Users.Add((New-DataverseUser '00000000-0000-0000-0000-0000000000c5' $id.Guest 'Pradeep Gupta' 'pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com'))
            $global:AccessChangeTest.UserRoles['00000000-0000-0000-0000-0000000000c5'] = [System.Collections.Generic.List[string]]::new()
            $row = & $preview '{"operation":"dataverseUserAdd","environment":"UAT","person":"pradeep@fabrikam.com"}'
            $row.Status | Should -Be 'duplicate'
            $row.PresentRoles | Should -BeLike 'not read: *user of this environment already*'
            $row.Note | Should -BeLike "*pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com*object ID $($id.Guest)*"
            (& $preview (& $roleJson 'Salesperson' $id.Guest)).Status | Should -Be 'preview'
        }

        It 'refuses <Case> with <Status>, saves no draft and writes nothing' -ForEach @(
            @{ Case = 'a person who is a user already'; Status = 'duplicate'; Like = '*is a user of this environment already*'; Person = 'megan@contoso.com' }
            @{ Case = 'a person whose user is disabled'; Status = 'refused'; Like = '*disabled*'; Person = 'megan@contoso.com'; Change = { ($megan.Invoke())[0].isdisabled = $true } }
            @{ Case = 'an account that is disabled in Microsoft Entra'; Status = 'refused'; Like = '*sign-in is turned off*'; Change = { ($global:AccessChangeTest.People | Where-Object { $_.id -eq $id.Nestor }).accountEnabled = $false } }
            @{ Case = 'an address that two accounts have'; Status = 'several-found'; Like = '*2 accounts*'; Change = { $global:AccessChangeTest.People.Add((New-TestPerson '00000000-0000-0000-0000-0000000000a4' 'Nestor W.' 'nestor.w@contoso.com' 'nestor@contoso.com')) } }
            @{ Case = 'an address that no account has'; Status = 'not-found'; Like = '*No account*creat*'; Person = 'nobody@contoso.com' }
            @{ Case = 'the email of an account of the tenant that has another sign-in name'; Status = 'not-found'; Like = '*email*sign-in name*nestor.wilke@contoso.com*'; Change = { ($global:AccessChangeTest.People | Where-Object { $_.id -eq $id.Nestor }).userPrincipalName = 'nestor.wilke@contoso.com' } }
            @{ Case = 'an account that sees only itself'; Status = 'access-denied'; Like = "*only itself*isn't sure*"; Change = { $null = $global:AccessChangeTest.Users.RemoveAll({ param($item) $item.domainname -ne 'consultant@contoso.com' }) } }
            @{ Case = 'a directory that could not be read'; Status = 'access-denied'; Like = '*403*'; Change = { $global:AccessChangeTest.Fail['graph.microsoft.com'] = 403 } }
            @{ Case = 'an old user with the same sign-in name and another account'; Status = 'refused'; Like = '*another account*'; Change = { $global:AccessChangeTest.Users.Add((New-DataverseUser '00000000-0000-0000-0000-0000000000c7' '00000000-0000-0000-0000-0000000000a6' 'Nestor (old)' 'nestor@contoso.com')) } }
            @{ Case = 'users that this account can not see'; Status = 'access-denied'; Like = '*sees no user*'; Change = { $global:AccessChangeTest.Users.Clear() } }
        ) {
            if ($_.ContainsKey('Change')) { & $Change }
            $row = & $preview (@{ operation = 'dataverseUserAdd'; environment = 'UAT'; person = $_['Person'] ?? 'nestor@contoso.com' } | ConvertTo-Json -Compress)
            $row.Status | Should -Be $Status -Because $row.Note
            $row.Note | Should -BeLike $Like
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'says how to do it by hand when no account is set for the directory' {
            $folder = New-TestProject -Change { param($config) $config.access.Remove('environmentAdmin') }
            $row = & $path -ProjectFolder $folder -DraftFile (New-DraftFile -Json $addJson)
            $row.Status | Should -Be 'not-configured'
            $row.Note | Should -BeLike '*Power Platform admin center*Add user*'
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'adds the person with one request, never repeats it, and reads the new user back with a filter' {
            $row = & $preview $addJson
            $before = $global:AccessChangeTest.Requests.Count
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -BeLike 'yes: the user is enabled, business unit Contoso, roles: Basic User*'
            $done.Id | Should -Be '00000000-0000-0000-0000-0000000000c8'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            $global:AccessChangeTest.Written[0].Method | Should -Be 'GET'
            $global:AccessChangeTest.Written[0].Uri | Should -BeLike "https://contoso-uat.crm.dynamics.com/api/data/v9.2/systemusers(azureactivedirectoryobjectid=$($id.Nestor))?*"
            # The request that adds a person never goes through the function for reads, which tries again.
            @($global:AccessChangeTest.Requests | Where-Object { $_ -like '*systemusers(azureactivedirectoryobjectid=*' }) | Should -BeNullOrEmpty
            @($global:AccessChangeTest.Requests | Select-Object -Skip $before | Where-Object { $_ -like '*/systemusers?*azureactivedirectoryobjectid eq*' }).Count | Should -BeGreaterThan 1
            (& $execute $row).Status | Should -Be 'draft-error'
            (& $preview $addJson).Status | Should -Be 'duplicate'
            $global:AccessChangeTest.Written.Count | Should -Be 1
        }

        It 'reports <Status> for <Case>, and sends once' -ForEach @(
            @{ Case = 'HTTP 404, for example a person without a license'; Code = 404; Status = 'rejected' }, @{ Case = 'HTTP 403'; Code = 403; Status = 'rejected' },
            @{ Case = 'no answer'; Code = 0; Status = 'unknown' }, @{ Case = 'HTTP 502'; Code = 502; Status = 'unknown' }
        ) {
            $row = & $preview $addJson
            $global:AccessChangeTest.WriteStatus = $Code
            $result = & $execute $row
            $result.Status | Should -Be $Status
            $global:AccessChangeTest.Written.Count | Should -Be 1
            if ($Status -eq 'rejected') { $result.Note | Should -BeLike '*license*security group*' }
        }

        It 'stops when the person became a user after the preview' {
            $row = & $preview $addJson
            $global:AccessChangeTest.Users.Add((New-DataverseUser '00000000-0000-0000-0000-0000000000c8' $id.Nestor 'Nestor Wilke' 'nestor@contoso.com'))
            $result = & $execute $row
            $result.Status | Should -Be 'duplicate'
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }
    }

    Context 'One F&O role' {
        It 'says that the request is not documented, and shows the person, the present roles and the role with its identifier' {
            $row = & $preview (& $foRoleJson)
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeNullOrEmpty
            $row.Environment | Should -Be 'UAT (non-production), F&O, contoso-uat.operations.dynamics.com'
            $row.Person | Should -Be 'Megan Bowen <megan@contoso.com>, F&O user megan, company USMF'
            $row.PresentRoles | Should -Be 'System user'
            $row.Change | Should -Be "Assign the security role 'Accountant' (LEDGERACCOUNTANT), for all companies"
            $row.Documented | Should -BeLike 'UNDOCUMENTED:*'
            $row.Undo | Should -BeLike '*System administration*Users*'
            $row.Details | Should -BeLike '*segregation of duties*'
            $row.Details | Should -BeLike '*limits of the present roles*not read*'
            $row.PersonCheck | Should -Be "Microsoft Entra: Megan Bowen <megan@contoso.com>, Member, enabled, object ID $($id.Megan). Found by the sign-in name only: the F&O fields that are read have no object ID"
            $row.EnvironmentCheck | Should -BeLike 'In the Power Platform: Contoso UAT (contoso-uat.crm.dynamics.com), type Sandbox. *belong to it: dataverseUrl, foUrl.'
            $row.RoleAllows | Should -BeLike 'Not checked: *System administrator, Security administrator*copy*'
        }

        It 'finds a second role with the same name also after 200 users who have the first one' {
            foreach ($number in 1..201) { $global:AccessChangeTest.FoRoles.Insert(0, (New-FinanceRole "user$number" 'LEDGERACCOUNTANT' 'Accountant')) }
            (& $preview (& $foRoleJson)).Status | Should -Be 'preview'
            $global:AccessChangeTest.FoRoles.Add((New-FinanceRole 'alex' 'CUSTOMACCOUNTANT' 'Accountant'))
            $row = & $preview (& $foRoleJson)
            $row.Status | Should -Be 'several-found'
            $row.Note | Should -BeLike '*CUSTOMACCOUNTANT*'
        }

        It 'says no in Verified when F&O has the role with a status that is not active' {
            $row = & $preview (& $foRoleJson)
            $global:AccessChangeTest.RoleStatus = 'Suspended'
            $done = & $execute $row
            $done.Status | Should -Be 'done'
            $done.Verified | Should -BeLike 'no:*Suspended*'
        }

        It 'finds the person by the F&O user ID, and the role by its identifier' {
            $row = & $preview (& $foRoleJson 'ledgeraccountant' 'megan')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Change | Should -BeLike "Assign the security role 'Accountant' (LEDGERACCOUNTANT)*"
        }

        It 'warns in the first line about <Role>' -ForEach @(
            @{ Role = 'System administrator' }, @{ Role = '-SYSADMIN-' }, @{ Role = 'Security administrator' }
        ) {
            $row = & $preview (& $foRoleJson $Role)
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike 'ADMINISTRATOR ROLE:*'
            $row.RoleAllows | Should -Not -BeNullOrEmpty
            $row.RoleAllows | Should -Not -BeLike 'Not checked*'
        }

        It 'says first that the person is the signed-in account itself, and names production' {
            $row = & $preview (& $foRoleJson 'Accountant' 'consultant@contoso.com' 'PROD')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -Match '(?s)\AYOUR OWN ACCOUNT: .*PRODUCTION: PROD \(production\), F&O, contoso\.operations\.dynamics\.com'
        }

        It 'refuses <Case> with <Status>, saves no draft and writes nothing' -ForEach @(
            @{ Case = 'a sign-in name that two F&O users have'; Status = 'several-found'; Like = '*2 F&O users*user ID*'; Change = { $global:AccessChangeTest.FoUsers.Add((New-FinanceUser 'megan2' 'Megan Bowen' 'megan@contoso.com')) } }
            @{ Case = 'a person without an F&O user'; Status = 'not-found'; Like = '*no F&O user*foUserCreate*'; Person = 'nestor@contoso.com' }
            @{ Case = 'a user that is not enabled'; Status = 'refused'; Like = '*not enabled*'; Change = { ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'megan').Enabled = $false } }
            @{ Case = 'a user that is not a person of Microsoft Entra'; Status = 'refused'; Like = '*account type*'; Change = { ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'megan').AccountType = 'ActiveDirectoryGroup' } }
            @{ Case = 'an answer without the account type'; Status = 'failed'; Like = '*unexpected answer*'; Change = { ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'megan').Remove('AccountType') } }
            @{ Case = 'a role that no user has yet, so that its identifier can not be read'; Status = 'not-found'; Like = '*No user has a role*System administration*'; Role = 'Purchasing agent' }
            @{ Case = 'a role name that two roles have'; Status = 'several-found'; Like = '*2 roles*identifier*'; Change = { $global:AccessChangeTest.FoRoles.Add((New-FinanceRole 'alex' 'CUSTOMACCOUNTANT' 'Accountant')) } }
            @{ Case = 'a role that the person has already'; Status = 'duplicate'; Like = '*has this role already*'; Role = 'System user' }
            @{ Case = 'a role that the person has, but not active'; Status = 'duplicate'; Like = '*has this role already*Suspended*'; Role = 'Accountant'; Change = { $global:AccessChangeTest.FoRoles.Add((New-FinanceRole 'megan' 'LEDGERACCOUNTANT' 'Accountant' 'Suspended')) } }
            @{ Case = 'users that could not be read'; Status = 'access-denied'; Like = '*403*'; Change = { $global:AccessChangeTest.Fail['/data/SystemUsers'] = 403 } }
            @{ Case = 'a user with another user ID than the one that was asked for'; Status = 'failed'; Like = '*unexpected answer*'; Person = 'meg?n'; Change = { $global:AccessChangeTest.Loose = $true } }
            @{ Case = 'a role with another name than the one that was asked for'; Status = 'not-found'; Like = '*No user has a role*'; Role = 'Accountan?'; Change = { $global:AccessChangeTest.Loose = $true } }
            @{ Case = 'an account that sees only itself'; Status = 'access-denied'; Like = "*only itself*isn't sure*"; Change = { $null = $global:AccessChangeTest.FoUsers.RemoveAll({ param($item) $item.UserID -ne 'consultant' }) } }
            @{ Case = 'a name with a star, which F&O reads as any text'; Status = 'config-error'; Like = '*F&O reads [*] as any text*'; Role = 'Account*' }
        ) {
            if ($_.ContainsKey('Change')) { & $Change }
            $row = & $preview (& $foRoleJson ($_['Role'] ?? 'Accountant') ($_['Person'] ?? 'megan@contoso.com'))
            $row.Status | Should -Be $Status -Because $row.Note
            $row.Note | Should -BeLike $Like
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'assigns the role once with the identifier and the name that were read, and reads it back' {
            $row = & $preview (& $foRoleJson)
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -BeLike 'yes*'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            $global:AccessChangeTest.Written[0].Uri | Should -Be 'https://contoso-uat.operations.dynamics.com/data/SecurityUserRoles'
            $global:AccessChangeTest.Written[0].Body | Should -Be '{"UserId":"megan","SecurityRoleIdentifier":"LEDGERACCOUNTANT","SecurityRoleName":"Accountant","AssignmentStatus":"Enabled","AssignmentMode":"Manual"}'
            (& $execute $row).Status | Should -Be 'draft-error'
            (& $preview (& $foRoleJson)).Status | Should -Be 'duplicate'
            $global:AccessChangeTest.Written.Count | Should -Be 1
        }

        It 'stops with <Status> when <Case> after the preview' -ForEach @(
            @{ Case = 'the user was disabled'; Status = 'refused'; Change = { ($global:AccessChangeTest.FoUsers | Where-Object UserID -EQ 'megan').Enabled = $false } }
            @{ Case = 'the person got another role'; Status = 'state-changed'; Change = { $global:AccessChangeTest.FoRoles.Add((New-FinanceRole 'megan' '-SYSADMIN-' 'System administrator')) } }
            @{ Case = 'the person got this role'; Status = 'duplicate'; Change = { $global:AccessChangeTest.FoRoles.Add((New-FinanceRole 'megan' 'LEDGERACCOUNTANT' 'Accountant')) } }
        ) {
            $row = & $preview (& $foRoleJson)
            & $Change
            $result = & $execute $row
            $result.Status | Should -Be $Status -Because $result.Note
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'reports unknown after no answer, and never sends again' {
            $row = & $preview (& $foRoleJson)
            $global:AccessChangeTest.LoseAnswer = $true
            (& $execute $row).Status | Should -Be 'unknown'
            (& $execute $row).Status | Should -Be 'draft-error'
            $global:AccessChangeTest.LoseAnswer = $false
            (& $preview (& $foRoleJson)).Status | Should -Be 'duplicate'
            $global:AccessChangeTest.Written.Count | Should -Be 1
        }
    }

    Context 'A new F&O user' {
        It 'shows every value that is sent, says that the request is not documented, and names the account in Microsoft Entra' {
            $row = & $preview $createJson
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Environment | Should -Be 'UAT (non-production), F&O, contoso-uat.operations.dynamics.com'
            $row.Person | Should -Be "Nestor Wilke <nestor@contoso.com>, Member, object ID $($id.Nestor)"
            $row.PresentRoles | Should -Be 'no F&O user yet'
            $row.Change | Should -Be "Create the F&O user 'nestor' (Nestor Wilke), email nestor@contoso.com, company USMF, provider https://sts.windows.net/, language en-us, enabled, without a role"
            $row.Documented | Should -BeLike 'UNDOCUMENTED:*'
            $row.Details | Should -BeLike '*own change*'
        }

        It 'creates a guest with the provider of the home organization' {
            $row = & $preview '{"operation":"foUserCreate","environment":"UAT","person":"pradeep@fabrikam.com","userId":"pradeep","userName":"Pradeep Gupta","company":"USMF","homeDomain":"fabrikam.com"}'
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Person | Should -BeLike 'Pradeep Gupta <pradeep@fabrikam.com>, Guest*'
            $row.Change | Should -BeLike '*provider https://sts.windows.net/fabrikam.com,*'
            $null = & $execute $row
            ($global:AccessChangeTest.Written[0].Body | ConvertFrom-Json).NetworkDomain | Should -Be 'https://sts.windows.net/fabrikam.com'
        }

        It 'refuses <Case> with <Status>, saves no draft and writes nothing' -ForEach @(
            @{ Case = 'a user ID that is taken'; Status = 'duplicate'; Like = "*user ID 'megan'*taken*"; UserId = 'megan' }
            @{ Case = 'a person who has an F&O user already'; Status = 'duplicate'; Like = '*has an F&O user already*megan*'; Person = 'megan@contoso.com' }
            @{ Case = 'a guest without the home organization'; Status = 'config-error'; Like = '*guest*homeDomain*'; Person = 'pradeep@fabrikam.com' }
            @{ Case = 'a person of another organization who is a member of the tenant, without the home organization'; Status = 'config-error'; Like = '*homeDomain*'; Person = 'pradeep@fabrikam.com'; Change = { ($global:AccessChangeTest.People | Where-Object { $_.id -eq $id.Guest }).userType = 'Member' } }
            @{ Case = 'the provider of another organization for an account of the tenant'; Status = 'config-error'; Like = '*leave out*homeDomain*'; HomeDomain = 'fabrikam.com' }
            @{ Case = 'the email of a person who has an F&O user with the sign-in name'; Status = 'not-found'; Like = '*sign-in name*nestor.wilke@contoso.com*'; Change = {
                    ($global:AccessChangeTest.People | Where-Object { $_.id -eq $id.Nestor }).userPrincipalName = 'nestor.wilke@contoso.com'
                    $global:AccessChangeTest.FoUsers.Add((New-FinanceUser 'nwilke' 'Nestor Wilke' 'nestor.wilke@contoso.com'))
                }
            }
            @{ Case = 'a guest who has an F&O user with the sign-in name of the guest'; Status = 'duplicate'; Like = '*has an F&O user already*pgupta*'; Person = 'pradeep@fabrikam.com'; HomeDomain = 'fabrikam.com'; Change = {
                    $global:AccessChangeTest.FoUsers.Add((New-FinanceUser 'pgupta' 'Pradeep Gupta' 'pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com'))
                }
            }
            @{ Case = 'an address that no account has'; Status = 'not-found'; Like = '*No account*'; Person = 'nobody@contoso.com' }
            @{ Case = 'an account that is disabled in Microsoft Entra'; Status = 'refused'; Like = '*sign-in is turned off*'; Change = { ($global:AccessChangeTest.People | Where-Object { $_.id -eq $id.Nestor }).accountEnabled = $false } }
            @{ Case = 'users that this account can not see'; Status = 'access-denied'; Like = '*sees no F&O user*'; Change = { $global:AccessChangeTest.FoUsers.Clear() } }
        ) {
            if ($_.ContainsKey('Change')) { & $Change }
            $row = & $preview (@{ operation = 'foUserCreate'; environment = 'UAT'; person = $_['Person'] ?? 'nestor@contoso.com'; userId = $_['UserId'] ?? 'nestor'; userName = 'Nestor Wilke'; company = 'USMF'; homeDomain = $_['HomeDomain'] } | ConvertTo-Json -Compress)
            $row.Status | Should -Be $Status -Because $row.Note
            $row.Note | Should -BeLike $Like
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'creates no user for an account that was not read in Microsoft Entra, and says how to do it by hand: <Case>' -ForEach @(
            @{ Case = 'the directory can not be read'; Status = 'access-denied'; Folder = $false }, @{ Case = 'no account is set for the directory'; Status = 'not-configured'; Folder = $true }
        ) {
            $global:AccessChangeTest.Fail['graph.microsoft.com'] = 403
            $where = $Folder ? (New-TestProject -Change { param($config) $config.access.Remove('environmentAdmin') }) : $projectFolder
            $row = & $path -ProjectFolder $where -DraftFile (New-DraftFile -Json $createJson)
            $row.Status | Should -Be $Status
            $row.Note | Should -BeLike '*was not read*System administration*Users*Nothing was sent*'
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'warns in the first line about a production environment, also for a new user: <Operation>' -ForEach @(
            @{ Operation = 'dataverseUserAdd'; Like = 'PRODUCTION: PROD (production), Dataverse, contoso.crm.dynamics.com*' }
            @{ Operation = 'foUserCreate'; Like = 'PRODUCTION: PROD (production), F&O, contoso.operations.dynamics.com*' }
        ) {
            $json = $Operation -eq 'foUserCreate' ? $createJson : $addJson
            $row = & $preview $json.Replace('"UAT"', '"PROD"')
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Warning | Should -BeLike $Like
            (& $preview $json).Warning | Should -BeNullOrEmpty
        }

        It 'creates the user once, without a role, and reads it back' {
            $row = & $preview $createJson
            $done = & $execute $row
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -BeLike 'yes*'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            $global:AccessChangeTest.Written[0].Uri | Should -Be 'https://contoso-uat.operations.dynamics.com/data/SystemUsers'
            @($global:AccessChangeTest.FoRoles | Where-Object UserId -EQ 'nestor') | Should -BeNullOrEmpty
            (& $execute $row).Status | Should -Be 'draft-error'
            (& $preview $createJson).Status | Should -Be 'duplicate'
            $global:AccessChangeTest.Written.Count | Should -Be 1
            # The role is the next change, with its own preview.
            (& $preview (& $foRoleJson 'System user' 'nestor@contoso.com')).Status | Should -Be 'preview'
        }

        It 'reports unknown when F&O is slow and no answer arrives, and stops when the user is there at the next try' {
            $row = & $preview $createJson
            $global:AccessChangeTest.LoseAnswer = $true
            $result = & $execute $row
            $result.Status | Should -Be 'unknown'
            $result.Note | Should -BeLike "*It may have been written*new preview*"
            $global:AccessChangeTest.LoseAnswer = $false
            (& $preview $createJson).Status | Should -Be 'duplicate'
            $global:AccessChangeTest.Written.Count | Should -Be 1
        }
    }

    Context 'The same roles as another person' {
        It 'only lists the roles: one row for each, no draft, no write' {
            $rows = @(& $path -ProjectFolder $projectFolder -Environment 'UAT' -System Dataverse -Person 'megan@contoso.com' -LikePerson 'alex@contoso.com')
            $rows[0].Status | Should -Be 'ok' -Because $rows[0].Note
            $rows[0].Environment | Should -Be 'UAT (non-production), Dataverse, contoso-uat.crm.dynamics.com'
            $rows[0].Person | Should -BeLike 'Megan Bowen <megan@contoso.com>*'
            $rows[0].LikePerson | Should -BeLike 'Alex Wilber <alex@contoso.com>*'
            $rows[0].Note | Should -BeLike '*Each role is its own change*own preview*yes*Nothing was written*'
            $rows[0].Note | Should -BeLike '*What a role allows was not checked*'
            $roles = @($rows | Select-Object -Skip 1)
            @($roles | ForEach-Object Role) | Should -Be @('Basic User', 'Salesperson', 'System Administrator', 'Accounts Team')
            @($roles | ForEach-Object PersonHasIt) | Should -Be @('yes', 'no', 'no', 'not compared')
            $roles[2].Warning | Should -BeLike 'ADMINISTRATOR ROLE*'
            $roles[3].Source | Should -Be 'through the team Contoso Finance'
            $roles[3].DraftFile | Should -BeLike "*doesn't change teams*"
            $roles[0].DraftFile | Should -BeNullOrEmpty
            ($roles[1].DraftFile | ConvertFrom-Json -AsHashtable) | Should -Not -BeNullOrEmpty
            $draft = $roles[1].DraftFile | ConvertFrom-Json -AsHashtable
            @($draft.Keys | Sort-Object) | Should -Be @('environment', 'operation', 'person', 'role')
            $draft.role | Should -Be 'Salesperson'
            $draft.person | Should -Be 'megan@contoso.com'
            @($rows | Where-Object { $_.PSObject.Properties['Draft'] -or $_.PSObject.Properties['ExecuteWord'] }) | Should -BeNullOrEmpty
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
            @($global:AccessChangeTest.Requests | Where-Object { $_ -notlike 'GET *' }) | Should -BeNullOrEmpty
        }

        It 'finds a guest by the email in a list too' {
            $guestUser = '00000000-0000-0000-0000-0000000000c5'
            $global:AccessChangeTest.Users.Add((New-DataverseUser $guestUser $id.Guest 'Pradeep Gupta' 'pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com'))
            $global:AccessChangeTest.UserRoles[$guestUser] = [System.Collections.Generic.List[string]]::new()
            $rows = @(& $path -ProjectFolder $projectFolder -Environment 'UAT' -System Dataverse -Person 'pradeep@fabrikam.com' -LikePerson 'megan@contoso.com')
            $rows[0].Status | Should -Be 'ok' -Because $rows[0].Note
            $rows[0].Person | Should -BeLike 'Pradeep Gupta <pradeep_fabrikam.com#EXT#@contoso.onmicrosoft.com>*'
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'lists the F&O roles of the other person, and which of them the person has' {
            $rows = @(& $path -ProjectFolder $projectFolder -Environment 'UAT' -System FinanceOperations -Person 'megan@contoso.com' -LikePerson 'alex')
            $rows[0].Status | Should -Be 'ok' -Because $rows[0].Note
            $roles = @($rows | Select-Object -Skip 1)
            @($roles | ForEach-Object Role) | Should -Be @('Accountant', 'System administrator', 'System user')
            @($roles | ForEach-Object PersonHasIt) | Should -Be @('no', 'no', 'yes')
            $roles[1].Warning | Should -BeLike 'ADMINISTRATOR ROLE*'
            ($roles[0].DraftFile | ConvertFrom-Json).operation | Should -Be 'foRoleAssign'
            $rows[0].Note | Should -BeLike '*limited to some organizations*not read*all companies*'
            & $draftCount | Should -Be 0
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'stops with <Status> for <Case>' -ForEach @(
            @{ Case = 'the same person twice'; Status = 'config-error'; Person = 'megan@contoso.com'; Like = 'megan@contoso.com' }
            @{ Case = 'another person who is not a user'; Status = 'not-found'; Person = 'megan@contoso.com'; Like = 'nestor@contoso.com' }
            @{ Case = 'a person who is not a user'; Status = 'not-found'; Person = 'nestor@contoso.com'; Like = 'alex@contoso.com' }
            @{ Case = 'a name instead of a sign-in name'; Status = 'config-error'; Person = 'megan@contoso.com'; Like = 'Alex Wilber' }
        ) {
            $rows = @(& $path -ProjectFolder $projectFolder -Environment 'UAT' -System Dataverse -Person $Person -LikePerson $Like)
            $rows.Count | Should -Be 1
            $rows[0].Status | Should -Be $Status -Because $rows[0].Note
            $global:AccessChangeTest.Written.Count | Should -Be 0
        }

        It 'says that a list is not complete, and never shows it as "no roles"' {
            $global:AccessChangeTest.Fail['teammembership_association'] = 500
            $rows = @(& $path -ProjectFolder $projectFolder -Environment 'UAT' -System Dataverse -Person 'megan@contoso.com' -LikePerson 'alex@contoso.com')
            $rows[0].Status | Should -Be 'incomplete'
            $rows[0].Note | Should -BeLike '*teams*not read*'
            @($rows | Select-Object -Skip 1).Count | Should -Be 3
        }
    }
}

Describe 'The request that adds a person, the draft folder and the permission rules' {
    It 'is named in the access-check skill as a read that nobody makes by hand' {
        $text = Get-Content -LiteralPath (Join-Path $repository 'skills' 'access-check' 'SKILL.md') -Raw
        $text | Should -Match 'Never read `systemusers\(azureactivedirectoryobjectid=[^`]*\)`[^.]*by hand'
    }

    It 'is built in one place only: no read of the plugin has the object ID as a key' {
        $places = @(foreach ($file in Get-ChildItem -LiteralPath $scriptsFolder -Include '*.ps1', '*.psm1' -File -Recurse) {
                $number = 0
                foreach ($line in Get-Content -LiteralPath $file.FullName) {
                    $number++
                    if ($line -match '(?i)systemusers?\(\W*azureactivedirectoryobjectid\s*=|CallerObjectId|MSCRMCallerID' -and $line -notmatch '\A\s*#') { "$($file.Name): $($line.Trim())" }
                }
            })
        $places.Count | Should -Be 1 -Because ($places -join '; ')
        $places[0] | Should -BeLike 'D365Skills.psm1: $path = *'
    }

    It 'saves drafts in the data folder of the plugin' {
        Get-AccessChangeDraftFolder | Should -Be (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'd365-skills' 'access-drafts')
        Get-D365DataFolder -Name 'access-drafts' | Should -Be (Get-AccessChangeDraftFolder)
    }

    It 'has optional "ask" rules that match every execute command, and no preview or list' {
        $rules = (Get-Content -LiteralPath (Join-Path $repository 'templates' 'permission-rules.json') -Raw | ConvertFrom-Json).permissions
        $target = Join-Path $scriptsFolder 'Invoke-D365AccessChange.ps1'
        foreach ($tool in 'PowerShell', 'Bash') {
            $patterns = @($rules.ask | Where-Object { $_.StartsWith("$tool(") } | ForEach-Object { $_.Substring($tool.Length + 1).TrimEnd(')') })
            foreach ($word in InModuleScope AccessChange { $script:ExecuteWord.Values }) {
                $command = "& '$target' -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '$('0' * 64)' -Execute '$word'"
                @($patterns | Where-Object { $command -clike $_ }).Count | Should -Be 1 -Because $command
            }
            foreach ($rest in "-DraftFile 'C:\Temp\draft.json'", "-Environment 'UAT' -System Dataverse -Person 'megan@contoso.com' -LikePerson 'alex@contoso.com'") {
                $command = "& '$target' -ProjectFolder 'C:\CodeRepo\Contoso' $rest"
                @($patterns | Where-Object { $command -clike $_ }).Count | Should -Be 0 -Because $command
            }
        }
    }
}
