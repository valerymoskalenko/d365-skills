#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.
# Microsoft Learn shows no example answer for the dependency functions. The fakes have the columns of the
# dependency table, as its reference lists them. A real read must confirm the form.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake answers for the HTTP mock, which does not keep a closure')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'scripts'
    $templatePath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'templates', 'd365-project.json'
    foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'DataverseSolution') {
        Import-Module (Join-Path -Path $scriptsFolder -ChildPath "$module.psm1") -Force
    }
    $script:Label = '@' + 'OData.Community.Display.V1.FormattedValue'

    function Get-TestId { param([int]$Number) return '00000000-0000-0000-0000-{0:d12}' -f $Number }

    function Set-TestService {
        param([hashtable]$Answers)
        $global:SolutionTestUris = [System.Collections.Generic.List[string]]::new()
        $global:SolutionTestAnswers = $Answers
        Mock -ModuleName D365Skills Start-Sleep { }
        Mock -ModuleName D365Skills Get-D365AccessToken { 'test-token' }
        Mock -ModuleName D365Skills Send-HttpRequest {
            $text = [uri]::UnescapeDataString($Uri.AbsoluteUri)
            $global:SolutionTestUris.Add($text)
            $path = [uri]::UnescapeDataString($Uri.AbsolutePath)
            $json = @{ 'Content-Type' = @('application/json') }
            $ok = { param($Body) [pscustomobject]@{ StatusCode = 200; Headers = $json; Content = ($Body | ConvertTo-Json -Depth 12 -Compress) } }
            if ($path -eq '/api/data/v9.2/EntityDefinitions') {
                if ($text.EndsWith('?$select=LogicalName')) { return & $ok @{ value = @($global:SolutionTestTables) } }
                return & $ok @{ value = @(@{ EntitySetName = [regex]::Match($text, "EntitySetName eq '([^']+)'").Groups[1].Value }) }
            }
            foreach ($key in $global:SolutionTestAnswers.Keys) {
                if ($path.EndsWith($key, [StringComparison]::Ordinal)) {
                    $answer = $global:SolutionTestAnswers[$key]
                    if ($answer -is [scriptblock]) { $answer = & $answer $text }
                    if ($answer -is [int]) { return [pscustomobject]@{ StatusCode = $answer; Headers = $json; Content = '{"error":{"message":"Contoso says no"}}' } }
                    return & $ok $answer
                }
            }
            return [pscustomobject]@{ StatusCode = 404; Headers = $json; Content = '{"error":{"message":"no"}}' }
        }
    }

    function New-TestSolution {
        param([int]$Number, [string]$Name, [string]$Title, [string]$Version = '1.0.0.0', [bool]$Managed = $true)
        $label = $script:Label
        return @{
            solutionid = Get-TestId $Number; uniquename = $Name; friendlyname = $Title; version = $Version; ismanaged = $Managed; isvisible = $true
            installedon = '2026-01-15T10:00:00Z'; modifiedon = '2026-02-01T08:30:00Z'; _publisherid_value = Get-TestId 900; "_publisherid_value$label" = 'Contoso Ltd'
            _createdby_value = Get-TestId 901; "_createdby_value$label" = 'Alex Contoso'; _modifiedby_value = Get-TestId 902; "_modifiedby_value$label" = 'Kim Fabrikam'
            _parentsolutionid_value = $null
        }
    }

    function New-TestComponent {
        param([int]$Type, [string]$TypeName, [int]$Number, [int]$Solution = 0)
        $row = @{ componenttype = $Type; objectid = Get-TestId $Number; rootcomponentbehavior = 0 }
        if ($TypeName) { $row["componenttype$($script:Label)"] = $TypeName }
        if ($Solution) { $row['_solutionid_value'] = Get-TestId $Solution }
        return $row
    }

    function Get-TestAnswers {
        $label = $script:Label
        # Built here, because the mock does not keep the variables of this function.
        $global:SolutionTestData = @{
            Solutions = @(
                New-TestSolution 91 'contoso_core' 'Contoso Core' '1.2.0.0'
                New-TestSolution 92 'contoso_portal' 'Contoso Portal' '2.0.0.1' $false
                New-TestSolution 93 'Active' 'Active Solution' '1.0' $false
                New-TestSolution 94 'fabrikam_addon' 'Fabrikam Add-on' '3.1.0.0'
            )
            Components = @(
                New-TestComponent 1 'Entity' 101
                New-TestComponent 60 'System Form' 102
                New-TestComponent 26 'Saved Query' 103
                New-TestComponent 29 'Workflow' 104
                New-TestComponent 29 'Workflow' 105
                New-TestComponent 380 'Environment Variable Definition' 106
                New-TestComponent 380 'Environment Variable Definition' 107
                New-TestComponent 10085 '' 108
                New-TestComponent 10085 '' 109
                New-TestComponent 2 'Attribute' 110
            )
            ProdComponents = @((New-TestComponent 1 'Entity' 101), (New-TestComponent 60 'System Form' 102), (New-TestComponent 26 'Saved Query' 120))
            Membership = @(
                New-TestComponent 1 'Entity' 101 91
                New-TestComponent 1 'Entity' 101 94
                New-TestComponent 60 'System Form' 102 91
                New-TestComponent 60 'System Form' 102 93
                New-TestComponent 26 'Saved Query' 103 91
            )
        }
        return @{
            '/solutions' = { param($Text)
                $all = @($global:SolutionTestData.Solutions)
                if ($Text -like '*contoso.crm.dynamics.com*') { $all = @($all | ForEach-Object { $copy = $_.Clone(); if ($copy.uniquename -eq 'contoso_core') { $copy.version = '1.1.0.0' }; $copy }) }
                $name = [regex]::Match($Text, "uniquename eq '([^']+)'").Groups[1].Value
                if ($name) { return @{ value = @($all | Where-Object { $_.uniquename -eq $name }) } }
                return @{ value = $all }
            }
            '/solutioncomponents' = { param($Text)
                if ($Text -like '*objectid eq *') { return @{ value = @($global:SolutionTestData.Membership) } }
                if ($Text -like '*contoso.crm.dynamics.com*') { return @{ value = @($global:SolutionTestData.ProdComponents) } }
                return @{ value = @($global:SolutionTestData.Components) }
            }
            "/EntityDefinitions($(Get-TestId 101))" = @{ LogicalName = 'contoso_project' }
            '/systemforms' = @{ value = @(@{ formid = Get-TestId 102; name = 'Contoso Project Main' }) }
            '/savedqueries' = { param($Text)
                if ($Text -like "*$(Get-TestId 120)*") { return @{ value = @(@{ savedqueryid = Get-TestId 120; name = 'Old Projects' }) } }
                return @{ value = @(@{ savedqueryid = Get-TestId 103; name = 'Active Projects' }) }
            }
            '/workflows' = { param($Text)
                $flows = @(
                    @{ workflowid = Get-TestId 104; name = 'Contoso project approval'; category = 5; "category$label" = 'Modern Flow'; statecode = 1; "statecode$label" = 'Activated' }
                    @{ workflowid = Get-TestId 105; name = 'Contoso project rule'; category = 2; "category$label" = 'Business Rule'; statecode = 0; "statecode$label" = 'Draft' }
                )
                return @{ value = $flows }
            }
            '/connectionreferences' = @{ value = @(
                    @{ connectionreferenceid = Get-TestId 108; connectionreferencelogicalname = 'contoso_dataverse'; connectionreferencedisplayname = 'Contoso Dataverse'; connectionid = 'shared-commondataser-1'; connectorid = '/providers/Microsoft.PowerApps/apis/shared_commondataserviceforapps' }
                    @{ connectionreferenceid = Get-TestId 109; connectionreferencelogicalname = 'contoso_outlook'; connectionreferencedisplayname = 'Contoso Outlook'; connectionid = $null; connectorid = '/providers/Microsoft.PowerApps/apis/shared_office365' }
                    @{ connectionreferenceid = Get-TestId 199; connectionreferencelogicalname = 'fabrikam_other'; connectionreferencedisplayname = 'Other'; connectionid = $null; connectorid = '/providers/Microsoft.PowerApps/apis/shared_teams' }
                ) }
            '/environmentvariabledefinitions' = { param($Text)
                if ($Text -like '*defaultvalue ne null*') { return @{ value = @(@{ environmentvariabledefinitionid = Get-TestId 107 }) } }
                return @{ value = @(
                        @{ environmentvariabledefinitionid = Get-TestId 106; schemaname = 'contoso_ApiUrl'; displayname = 'API address'; type = 100000000; "type$label" = 'String' }
                        @{ environmentvariabledefinitionid = Get-TestId 107; schemaname = 'contoso_ApiKey'; displayname = 'API key'; type = 100000005; "type$label" = 'Secret' }
                    ) }
            }
            '/environmentvariablevalues' = @{ value = @() }
            '/RetrieveMissingDependencies(SolutionUniqueName=@p1)' = @{ value = @(
                    @{ dependencytype = 2; "dependencytype$label" = 'Published'; requiredcomponenttype = 61; "requiredcomponenttype$label" = 'Web Resource'; requiredcomponentobjectid = Get-TestId 130
                        dependentcomponenttype = 60; "dependentcomponenttype$label" = 'System Form'; dependentcomponentobjectid = Get-TestId 102 }
                    @{ dependencytype = 2; "dependencytype$label" = 'Published'; requiredcomponenttype = 9999; requiredcomponentobjectid = Get-TestId 131
                        dependentcomponenttype = 1; "dependentcomponenttype$label" = 'Entity'; dependentcomponentobjectid = Get-TestId 101 }
                ) }
            '/webresourceset' = @{ value = @(@{ webresourceid = Get-TestId 130; name = 'fabrikam_/shared.js' }) }
            '/RetrieveDependenciesForUninstall(SolutionUniqueName=@p1)' = @{ value = @(
                    @{ dependencytype = 2; "dependencytype$label" = 'Published'; requiredcomponenttype = 1; "requiredcomponenttype$label" = 'Entity'; requiredcomponentobjectid = Get-TestId 101
                        dependentcomponenttype = 26; "dependentcomponenttype$label" = 'Saved Query'; dependentcomponentobjectid = Get-TestId 120; dependentcomponentbasesolutionid = Get-TestId 94 }
                ) }
        }
    }
}

AfterAll {
    Remove-Variable -Name SolutionTestUris, SolutionTestAnswers, SolutionTestData, SolutionTestTables -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Solutions of an environment' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'lists the visible solutions with version, publisher, managed or not, and when and by whom' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365SolutionList -Config $config -Environment 'UAT' -Query @{}
        $result.Status | Should -Be 'ok' -Because $result.Note
        @($result.Rows).UniqueName | Should -Be @('Active', 'contoso_core', 'contoso_portal', 'fabrikam_addon')
        $core = $result.Rows | Where-Object UniqueName -EQ 'contoso_core'
        $core.Solution, $core.Version, $core.Managed, $core.Publisher | Should -Be @('Contoso Core', '1.2.0.0', 'yes', 'Contoso Ltd')
        $core.Installed, $core.CreatedBy, $core.Modified, $core.ModifiedBy | Should -Be @('2026-01-15T10:00:00Z', 'Alex Contoso', '2026-02-01T08:30:00Z', 'Kim Fabrikam')
        $result.HasMore | Should -BeFalse
        @($global:SolutionTestUris)[-1] | Should -BeLike '*$filter=isvisible eq true*'
    }

    It 'finds a part of the display name or of the unique name' {
        Set-TestService (Get-TestAnswers)
        @((Get-D365SolutionList -Config $config -Environment 'UAT' -Query @{ Name = 'portal' }).Rows).UniqueName | Should -Be @('contoso_portal')
        @((Get-D365SolutionList -Config $config -Environment 'UAT' -Query @{ Name = 'add-on' }).Rows).UniqueName | Should -Be @('fabrikam_addon')
        $none = Get-D365SolutionList -Config $config -Environment 'UAT' -Query @{ Name = 'nothing like this' }
        $none.Status | Should -Be 'ok'
        @($none.Rows).Count | Should -Be 0
    }

    It 'returns <Status> and no rows when the list <Case>' -ForEach @(
        @{ Case = 'is refused'; Status = 'access-denied'; Answer = 403 }
        @{ Case = 'needs a sign-in'; Status = 'sign-in-required'; Answer = 401 }
        @{ Case = 'comes back in another form'; Status = 'failed'; Answer = @{ items = @() } }
        @{ Case = 'is busy'; Status = 'failed'; Answer = 429 }
    ) {
        $answers = Get-TestAnswers
        $answers['/solutions'] = $Answer
        Set-TestService $answers
        $result = Get-D365SolutionList -Config $config -Environment 'UAT' -Query @{}
        $result.Status | Should -Be $Status
        $result.Rows | Should -Be 'not read'
    }
}

Describe 'One solution' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'counts the components by type, and names them from the documented tables' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'ok' -Because $result.Note
        $result.Solution.Version, $result.Solution.Managed | Should -Be @('1.2.0.0', 'yes')
        $result.ComponentCount, $result.ComponentsCut | Should -Be @(10, 'no')
        $types = @($result.Types)
        ($types | Where-Object Type -EQ 'Workflow').Count | Should -Be 2
        ($types | Where-Object Type -EQ 'Connection Reference').Count | Should -Be 2
        ($types | Where-Object Type -EQ 'Attribute').Count | Should -Be 1
        $components = @($result.Components)
        ($components | Where-Object Type -EQ 'Entity').Name | Should -Be 'contoso_project'
        ($components | Where-Object Type -EQ 'System Form').Name | Should -Be 'Contoso Project Main'
        ($components | Where-Object Type -EQ 'Saved Query').Name | Should -Be 'Active Projects'
        @($components | Where-Object Type -EQ 'Workflow' | ForEach-Object { "$($_.Name) | $($_.Detail)" }) | Should -Be @('Contoso project approval | Modern Flow, Activated', 'Contoso project rule | Business Rule, Draft')
        @($components | Where-Object Type -EQ 'Connection Reference').Name | Should -Be @('contoso_dataverse', 'contoso_outlook')
        ($components | Where-Object Type -EQ 'Attribute').Name | Should -Be 'name not read'
        $result.NamesNotRead | Should -BeLike '1 component*Attribute*'
    }

    It 'shows connection references without a connection and variables without a value, and never asks for a value' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $references = @($result.ConnectionReferences)
        $references.Name | Should -Be @('contoso_dataverse', 'contoso_outlook')
        $references.Connected | Should -Be @('yes', 'no')
        $references[1].Connector | Should -Be 'shared_office365'
        $variables = @($result.EnvironmentVariables)
        $variables.Variable | Should -Be @('contoso_ApiKey', 'contoso_ApiUrl')
        ($variables | Where-Object Variable -EQ 'contoso_ApiUrl').Finding | Should -Be 'no value and no default value'
        ($variables | Where-Object Variable -EQ 'contoso_ApiKey').HasDefault, ($variables | Where-Object Variable -EQ 'contoso_ApiKey').Type | Should -Be @('yes', 'Secret')
        # A value can be a key. Only "is there one" is asked, so no value ever arrives.
        foreach ($uri in @($global:SolutionTestUris | Where-Object { $_ -like '*environmentvariable*' })) {
            [regex]::Match($uri, '\$select=([^&]+)').Groups[1].Value | Should -Not -Match '(?<![a-z_])(default)?value(?![a-z_])'
        }
        @($global:SolutionTestUris | Where-Object { $_.Contains('/environmentvariablevalues?') })[0] | Should -BeLike '*$filter=value ne null*'
    }

    It 'reads all the pages of the components, and says when the list is cut' {
        $answers = Get-TestAnswers
        $global:SolutionTestPages = 0
        $answers['/solutioncomponents'] = { param($Text)
            $global:SolutionTestPages++
            $rows = @(1..3 | ForEach-Object { @{ componenttype = 2; objectid = Get-TestId (1000 + $global:SolutionTestPages * 10 + $_) } })
            $answer = @{ value = $rows }
            if ($global:SolutionTestPages -lt 7) { $answer['@odata.nextLink'] = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/solutioncomponents?$skiptoken=' + $global:SolutionTestPages }
            return $answer
        }
        Set-TestService $answers
        Mock -ModuleName DataverseSolution Get-MaxComponent { 12 }
        $result = Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.ComponentCount | Should -Be 12
        $result.ComponentsCut | Should -BeLike 'yes*'
        $result.Status | Should -Be 'incomplete'
        Remove-Variable -Name SolutionTestPages -Scope Global
    }

    It 'says "not read" for a part that fails, and keeps the others' {
        $answers = Get-TestAnswers
        $answers['/connectionreferences'] = 403
        $answers['/systemforms'] = 403
        Set-TestService $answers
        $result = Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'incomplete'
        $result.ConnectionReferences | Should -BeLike 'not read: *'
        (@($result.Components) | Where-Object Type -EQ 'System Form').Name | Should -Be 'name not read'
        (@($result.Components) | Where-Object Type -EQ 'Saved Query').Name | Should -Be 'Active Projects'
        @($result.EnvironmentVariables).Count | Should -Be 2
    }

    It 'returns not-found for a unique name that the environment does not have' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_missing' }
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*unique name*'
        $result.Components | Should -Be 'not read'
    }

    It 'fails when the components come back in another form' {
        $answers = Get-TestAnswers
        $answers['/solutioncomponents'] = @{ value = @(@{ objectid = Get-TestId 101 }) }
        Set-TestService $answers
        $result = Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'failed'
        $result.Note | Should -BeLike '*unexpected form*'
        $result.Types | Should -Be 'not read'
    }

    It 'refuses <Case> before sending anything' -ForEach @(
        @{ Case = 'a display name'; Query = @{ Solution = 'Contoso Core' } }
        @{ Case = 'a name with a quote'; Query = @{ Solution = "contoso'core" } }
        @{ Case = 'no name'; Query = @{} }
    ) {
        Set-TestService @{}
        (Get-D365SolutionDetail -Config $config -Environment 'UAT' -Query $Query).Status | Should -Be 'config-error'
        (Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query $Query).Status | Should -Be 'config-error'
        Should -Invoke -ModuleName D365Skills Send-HttpRequest -Times 0 -Exactly
    }
}

Describe 'What blocks an import or a removal' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'lists what the solution needs from outside, what needs it, and the components that other solutions hold' {
        Set-TestService (Get-TestAnswers)
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'ok' -Because ($result | Select-Object MissingDependencies, UninstallBlockers, Shared, Note | ConvertTo-Json -Depth 3 -Compress)
        $missing = @($result.MissingDependencies)
        $missing.Count | Should -Be 2
        $missing[0].Needs, $missing[0].NeededBy, $missing[0].Kind | Should -Be @('Web Resource: fabrikam_/shared.js', 'System Form: Contoso Project Main', 'Published')
        $missing[1].Needs | Should -Be "type 9999: $(Get-TestId 131) (name not read)"
        $missing[1].NeededBy | Should -Be 'Entity: contoso_project'
        $blockers = @($result.UninstallBlockers)
        $blockers.Count | Should -Be 1
        $blockers[0].Dependent, $blockers[0].DependentSolution, $blockers[0].Requires | Should -Be @('Saved Query: Old Projects', 'Fabrikam Add-on (fabrikam_addon)', 'Entity: contoso_project')
        $shared = @($result.Shared)
        $shared.Component | Should -Be @('Entity: contoso_project', 'System Form: Contoso Project Main')
        $shared[0].OtherSolutions, $shared[0].UnmanagedLayer | Should -Be @('Fabrikam Add-on (fabrikam_addon)', 'not listed')
        $shared[1].OtherSolutions, $shared[1].UnmanagedLayer | Should -Be @('', 'yes')
        $result.SharedChecked | Should -Be '10 of 10 components'
        $result.Note | Should -BeLike '*in this environment*'
    }

    It 'says "not read" when the dependencies come back without the columns that the answer needs' {
        $answers = Get-TestAnswers
        $answers['/RetrieveMissingDependencies(SolutionUniqueName=@p1)'] = @{ value = @(@{ requiredcomponenttype = 61 }) }
        $answers['/RetrieveDependenciesForUninstall(SolutionUniqueName=@p1)'] = 403
        Set-TestService $answers
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'incomplete'
        $result.MissingDependencies | Should -BeLike 'not read: *unexpected form*'
        $result.UninstallBlockers | Should -BeLike 'not read: *403*'
        @($result.Shared).Count | Should -Be 2
    }

    It 'does not say "no unmanaged layer" when the list of solutions was not read' {
        $answers = Get-TestAnswers
        $inner = $answers['/solutions']
        $global:SolutionTestData.SolutionRead = $inner
        $answers['/solutions'] = { param($Text) if ($Text -like '*uniquename eq*') { & $global:SolutionTestData.SolutionRead $Text } else { 403 } }
        Set-TestService $answers
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'incomplete'
        @($result.Shared | ForEach-Object UnmanagedLayer | Select-Object -Unique) | Should -Be @('not read')
        @($result.Shared)[0].OtherSolutions | Should -BeLike '*name not read*'
    }

    It 'reads the solutions that it names by their ID, so a long list of solutions does not make the answer incomplete' {
        $answers = Get-TestAnswers
        $global:SolutionTestData.SolutionRead = $answers['/solutions']
        $answers['/solutions'] = { param($Text)
            $answer = & $global:SolutionTestData.SolutionRead $Text
            if ($Text -notlike '*$filter=*') { $answer['@odata.nextLink'] = 'https://contoso-uat.crm.dynamics.com/api/data/v9.2/solutions?$skiptoken=1' }
            return $answer
        }
        Set-TestService $answers
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'ok' -Because $result.Note
        $result.Note | Should -Not -BeLike '*not read*'
        @($result.Shared).UnmanagedLayer | Should -Be @('not listed', 'yes')
    }

    It 'says "not read" for the unmanaged layer when one of the other solutions is not returned' {
        $answers = Get-TestAnswers
        $global:SolutionTestData.Solutions = @($global:SolutionTestData.Solutions | Where-Object { $_.uniquename -ne 'Active' })
        Set-TestService $answers
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'incomplete'
        @($result.Shared).UnmanagedLayer | Should -Be @('not listed', 'not read')
        $result.Note | Should -BeLike '*1 other solution*'
    }

    It 'shows the ID of a plug-in step that has no name' {
        $answers = Get-TestAnswers
        $answers['/RetrieveMissingDependencies(SolutionUniqueName=@p1)'] = @{ value = @(@{ dependencytype = 2; requiredcomponenttype = 92; requiredcomponentobjectid = Get-TestId 150; dependentcomponenttype = 1; dependentcomponentobjectid = Get-TestId 101 }) }
        $answers['/sdkmessageprocessingsteps'] = @{ value = @(@{ sdkmessageprocessingstepid = Get-TestId 150; name = $null }) }
        Set-TestService $answers
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        @($result.MissingDependencies)[0].Needs | Should -Be "type 92: (no name) $(Get-TestId 150)"
    }

    It 'returns empty lists, not "not read", when nothing blocks' {
        $answers = Get-TestAnswers
        $answers['/RetrieveMissingDependencies(SolutionUniqueName=@p1)'] = @{ value = @() }
        $answers['/RetrieveDependenciesForUninstall(SolutionUniqueName=@p1)'] = @{ value = @() }
        $global:SolutionTestData.Membership = @()
        Set-TestService $answers
        $result = Get-D365SolutionBlocker -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core' }
        $result.Status | Should -Be 'ok'
        foreach ($part in 'MissingDependencies', 'UninstallBlockers', 'Shared') {
            $null -eq $result.$part | Should -BeFalse
            @($result.$part).Count | Should -Be 0
        }
    }
}

Describe 'The same solution in two environments' {
    BeforeEach { $config = Get-D365ProjectConfig -Path $templatePath }

    It 'compares the versions and the components, and names what only one environment has' {
        Set-TestService (Get-TestAnswers)
        $result = Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'incomplete' -Because $result.Note
        $sides = @($result.Sides)
        $sides.Environment | Should -Be @('UAT', 'PROD')
        $sides.Version | Should -Be @('1.2.0.0', '1.1.0.0')
        $sides.Components | Should -Be @(10, 3)
        $sides[1].Type, $sides[1].Host | Should -Be @('production', 'contoso.crm.dynamics.com')
        $result.SameVersion | Should -Be 'no'
        # Eight components are not in PROD, and one of them, a column, has no name that can be compared.
        @($result.OnlyInFirst).Count | Should -Be 7
        $result.NotCompared | Should -Be 'UAT: 1 (Attribute: 1); PROD: 0'
        (@($result.OnlyInFirst) | Where-Object Type -EQ 'Saved Query').Name | Should -Be 'Active Projects'
        @($result.OnlyInSecond | ForEach-Object { "$($_.Type): $($_.Name)" }) | Should -Be @('Saved Query: Old Projects')
    }

    It 'finds no difference when only the type numbers and the IDs of generated tables differ' {
        $answers = Get-TestAnswers
        $global:SolutionTestData.Components = @((New-TestComponent 1 'Entity' 101), (New-TestComponent 60 'System Form' 102), (New-TestComponent 10083 '' 108), (New-TestComponent 10083 '' 109), (New-TestComponent 10088 '' 140))
        $global:SolutionTestData.ProdComponents = @((New-TestComponent 1 'Entity' 201), (New-TestComponent 60 'System Form' 102), (New-TestComponent 10121 '' 208), (New-TestComponent 10121 '' 109), (New-TestComponent 10126 '' 140))
        $answers["/EntityDefinitions($(Get-TestId 201))"] = @{ LogicalName = 'contoso_project' }
        $answers['/connectionreferences'] = { param($Text)
            @{ value = @(@{ connectionreferenceid = Get-TestId ($Text -like '*contoso.crm.dynamics.com*' ? 208 : 108); connectionreferencelogicalname = 'contoso_dataverse' }) }
        }
        Set-TestService $answers
        $result = Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'ok' -Because $result.Note
        @($result.OnlyInFirst).Count, @($result.OnlyInSecond).Count | Should -Be @(0, 0)
        $result.NotCompared | Should -Be 'none'
    }

    It 'says "not compared", never "only in", when <Case>' -ForEach @(
        @{ Case = 'a name can not be read on one side'; Status = 403; Uat = 1; Prod = 1 }
        @{ Case = 'the other side has a type without a table of names'; Status = 0; Uat = 10088; Prod = 10126 }
        @{ Case = 'two forms have the same name and another ID'; Status = 0; Uat = 60; Prod = 60 }
    ) {
        $answers = Get-TestAnswers
        $global:SolutionTestData.Components = @(New-TestComponent $Uat '' 101)
        $global:SolutionTestData.ProdComponents = @(New-TestComponent $Prod '' 201)
        $answers["/EntityDefinitions($(Get-TestId 201))"] = $Status
        $answers['/systemforms'] = { param($Text) @{ value = @(@{ formid = Get-TestId ($Text -like '*contoso.crm.dynamics.com*' ? 201 : 101); name = 'Information' }) } }
        Set-TestService $answers
        $result = Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'incomplete'
        @($result.OnlyInFirst).Count, @($result.OnlyInSecond).Count | Should -Be @(0, 0)
        $result.NotCompared | Should -BeLike 'UAT: 1 (*); PROD: 1 (*)'
        $result.Note | Should -BeLike '*not compared*'
    }

    It 'names many tables with one read' {
        $answers = Get-TestAnswers
        $global:SolutionTestData.Components = @(301..340 | ForEach-Object { New-TestComponent 1 'Entity' $_ })
        $global:SolutionTestData.ProdComponents = @(401..439 | ForEach-Object { New-TestComponent 1 'Entity' $_ })
        Set-TestService $answers
        $global:SolutionTestTables = @(301..340 | ForEach-Object { @{ MetadataId = Get-TestId $_; LogicalName = "contoso_t$($_ % 100)" } }) + @(401..439 | ForEach-Object { @{ MetadataId = Get-TestId $_; LogicalName = "contoso_t$($_ % 100)" } })
        $result = Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'PROD' }
        $global:SolutionTestTables = $null
        $result.Status | Should -Be 'ok' -Because $result.Note
        @($result.OnlyInFirst).Name | Should -Be @('contoso_t40')
        @($result.OnlyInSecond).Count | Should -Be 0
        @($global:SolutionTestUris | Where-Object { $_ -like '*EntityDefinitions?$select=LogicalName' }).Count | Should -Be 2
    }

    It 'says that the solution is not in the other environment' {
        $answers = Get-TestAnswers
        $answers['/solutions'] = { param($Text)
            if ($Text -like '*contoso.crm.dynamics.com*') { return @{ value = @() } }
            return @{ value = @($global:SolutionTestData.Solutions | Where-Object { $_.uniquename -eq 'contoso_core' }) }
        }
        Set-TestService $answers
        $result = Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'not-found'
        $result.Note | Should -BeLike '*PROD*'
        @($result.Sides)[0].Version | Should -Be '1.2.0.0'
        $result.OnlyInFirst | Should -Be 'not compared'
    }

    It 'compares nothing when one list of components is cut' {
        Set-TestService (Get-TestAnswers)
        Mock -ModuleName DataverseSolution Get-MaxComponent { 5 }
        $result = Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'PROD' }
        $result.Status | Should -Be 'incomplete'
        $result.OnlyInFirst, $result.OnlyInSecond | Should -Be @('not compared', 'not compared')
        $result.SameVersion | Should -Be 'no'
    }

    It 'refuses the same environment twice, and an environment that the project does not have' {
        Set-TestService (Get-TestAnswers)
        (Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'UAT' }).Status | Should -Be 'config-error'
        (Compare-D365Solution -Config $config -Environment 'UAT' -Query @{ Solution = 'contoso_core'; CompareWith = 'QA' }).Status | Should -Be 'config-error'
    }
}

Describe 'The solution script in a new process' {
    It 'shows status config-error and ends without an error for <Case>' -ForEach @(
        @{ Case = 'a display name'; Arguments = @('-Environment', 'UAT', '-Solution', 'Contoso Core') }
        @{ Case = 'blockers of a display name'; Arguments = @('-Environment', 'UAT', '-Solution', 'Contoso Core', '-Blockers') }
        @{ Case = 'a comparison with the same environment'; Arguments = @('-Environment', 'UAT', '-Solution', 'contoso_core', '-CompareWith', 'UAT') }
    ) {
        $env:NO_COLOR = '1'
        $output = (& pwsh -NoProfile -NonInteractive -File (Join-Path $scriptsFolder 'Get-D365Solution.ps1') -ProjectFolder $templatePath @Arguments 2>&1 | Out-String)
        $LASTEXITCODE | Should -Be 0 -Because $output
        $output | Should -Match 'Status\s*:\s*config-error'
        $output | Should -Match 'Project\s*:\s*Contoso'
    }
}
