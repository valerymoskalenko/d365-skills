#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Pull requests, pipeline runs and releases. Made-up data only. These tests never sign in and never call a real
# service: every read and every write ends in a mock, and "Azure DevOps" is a table in memory.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside modules and a script')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $repository = Split-Path -Path $PSScriptRoot -Parent
    $scriptsFolder = Join-Path $repository 'scripts'
    $modules = 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoRun', 'AdoPullRequest', 'AdoDeploymentMap', 'ChangeDraft', 'AdoChange'
    foreach ($module in $modules) { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }

    function New-TestProject {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        $config = Get-Content -LiteralPath (Join-Path $repository 'templates' 'd365-project.json') -Raw | ConvertFrom-Json -AsHashtable
        $config.customerTenant.Remove('network')
        $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Encoding utf8
        return $folder
    }

    function New-DraftFile {
        param([Parameter(Mandatory)][string]$Json)
        $path = Join-Path $TestDrive "draft-$([guid]::NewGuid().ToString('N')).json"
        [IO.File]::WriteAllText($path, $Json, [Text.UTF8Encoding]::new($false))
        return $path
    }

    function Set-TestSession {
        InModuleScope D365Skills {
            $script:AdoSessions['test-session'] = @{
                Token = 'made-up'; BaseUrl = 'https://dev.azure.com/contoso/D365%20Implementation/_apis/'; Project = 'D365 Implementation'
                OrganizationApiUrl = 'https://dev.azure.com/contoso/_apis/'; WebSession = $null
                ReleaseBaseUrl = 'https://vsrm.dev.azure.com/contoso/D365%20Implementation/_apis/release/'
            }
        }
    }

    function Get-BodyName {
        # Every property name in a JSON body, at any depth.
        param($Node)
        if ($Node -is [System.Collections.IDictionary]) { foreach ($key in $Node.Keys) { $key; Get-BodyName -Node $Node[$key] } }
        elseif ($Node -is [array]) { foreach ($item in $Node) { Get-BodyName -Node $item } }
    }

    $repo = '00000000-0000-0000-0000-000000000011'
    $ana = '00000000-0000-0000-0000-0000000000a1'
    $main = 'a' * 40
    $feature = 'b' * 40
    # The only addresses that a change may have.
    $allowedUri = '\Ahttps://dev\.azure\.com/contoso/D365%20Implementation/_apis/(git/repositories/[0-9a-f-]{36}/pullrequests(/[0-9]+)?|pipelines/[0-9]+/runs|build/builds)\?api-version=7\.1\z|' +
    '\Ahttps://vsrm\.dev\.azure\.com/contoso/D365%20Implementation/_apis/release/releases\?api-version=7\.1\z'
    $allowedBody = 'sourceRefName', 'targetRefName', 'title', 'description', 'isDraft', 'workItemRefs', 'reviewers', 'id', 'resources', 'repositories', 'self',
    'refName', 'version', 'templateParameters', 'stagesToSkip', 'definition', 'sourceBranch', 'sourceVersion', 'definitionId', 'artifacts', 'alias',
    'instanceReference', 'name', 'reason', 'deployToUat', 'configuration'
    $forbidden = '(?i)status|vote|autoComplete|completionOptions|mergeOptions|bypass|approv|abandon|variables|manualEnvironments|environmentsMetadata|previewRun|yamlOverride|isRequired|hasDeclined'
}

Describe 'Invoke-AdoChangeWrite' {
    BeforeEach {
        Set-TestSession
        $session = [pscustomobject]@{ Id = 'test-session' }
        $global:AdoChangeTest = @{ Written = [System.Collections.Generic.List[object]]::new(); Answer = { [pscustomobject]@{ StatusCode = 200; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"id":900,"pullRequestId":36}' } } }
        Mock -ModuleName D365Skills Send-AdoWriteRequest {
            $global:AdoChangeTest.Written.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Body = $Body; ContentType = $ContentType; Method = $Method })
            & $global:AdoChangeTest.Answer
        }
        $valid = @{
            PullRequestCreate = @{ Execute = 'AdoPullRequestCreate'; Value = @{ RepositoryId = $repo; Source = 'feature/x'; Target = 'main'; Title = 'Posting fix'; Description = "Line 1`n<b> #12"; IsDraft = $true; WorkItems = [long[]]@(120, 121); Reviewers = @($ana) } }
            PullRequestUpdate = @{ Execute = 'AdoPullRequestUpdate'; Value = @{ RepositoryId = $repo; PullRequestId = 35; Title = 'New title'; Description = ''; Target = 'release/1'; IsDraft = $false } }
            PipelineRun       = @{ Execute = 'AdoPipelineRun'; Value = @{ PipelineId = 12; Branch = 'main'; Commit = $main; Parameters = [ordered]@{ deployToUat = 'false' }; StagesToSkip = @('Deploy_PROD') } }
            BuildQueue        = @{ Execute = 'AdoPipelineRun'; Value = @{ DefinitionId = 13; Branch = 'main'; Commit = $main } }
            ReleaseCreate     = @{ Execute = 'AdoReleaseCreate'; Value = @{ DefinitionId = 5; Alias = '_Contoso-CI'; BuildId = 800; BuildNumber = '20261228.1'; Description = 'For UAT' } }
        }
    }
    AfterEach { Remove-Variable -Name AdoChangeTest -Scope Global -ErrorAction Ignore }

    It 'creates a pull request with one POST and only the fixed properties' {
        $result = Invoke-AdoChangeWrite -Session $session -Operation PullRequestCreate -Value $valid.PullRequestCreate.Value -Execute $valid.PullRequestCreate.Execute
        $result.Outcome | Should -Be 'accepted'
        $result.Id | Should -Be 36
        $global:AdoChangeTest.Written.Count | Should -Be 1
        $sent = $global:AdoChangeTest.Written[0]
        $sent.Uri | Should -Be "https://dev.azure.com/contoso/D365%20Implementation/_apis/git/repositories/$repo/pullrequests?api-version=7.1"
        $sent.Method | Should -Be 'POST'
        $sent.ContentType | Should -Be 'application/json'
        $body = $sent.Body | ConvertFrom-Json -AsHashtable
        @($body.Keys) | Should -Be @('sourceRefName', 'targetRefName', 'title', 'description', 'isDraft', 'workItemRefs', 'reviewers')
        $body.sourceRefName | Should -Be 'refs/heads/feature/x'
        $body.targetRefName | Should -Be 'refs/heads/main'
        $body.description | Should -Be "Line 1`n<b> #12"
        $body.isDraft | Should -BeTrue
        @($body.workItemRefs.id) | Should -Be @('120', '121')
        @($body.reviewers | ForEach-Object { @($_.Keys) -join ',' }) | Should -Be @('id')
        $body.reviewers[0].id | Should -Be $ana
    }

    It 'updates only the title, description, target and draft state of a pull request, with one PATCH' {
        $null = Invoke-AdoChangeWrite -Session $session -Operation PullRequestUpdate -Value $valid.PullRequestUpdate.Value -Execute $valid.PullRequestUpdate.Execute
        $sent = $global:AdoChangeTest.Written[0]
        $sent.Uri | Should -Be "https://dev.azure.com/contoso/D365%20Implementation/_apis/git/repositories/$repo/pullrequests/35?api-version=7.1"
        $sent.Method | Should -Be 'PATCH'
        $body = $sent.Body | ConvertFrom-Json -AsHashtable
        @($body.Keys) | Should -Be @('title', 'description', 'targetRefName', 'isDraft')
        $body.isDraft | Should -BeFalse
        $global:AdoChangeTest.Written.Clear()
        $null = Invoke-AdoChangeWrite -Session $session -Operation PullRequestUpdate -Value @{ RepositoryId = $repo; PullRequestId = 35; IsDraft = $true } -Execute AdoPullRequestUpdate
        $global:AdoChangeTest.Written[0].Body | Should -Be '{"isDraft":true}'
        { Invoke-AdoChangeWrite -Session $session -Operation PullRequestUpdate -Value @{ RepositoryId = $repo; PullRequestId = 35 } -Execute AdoPullRequestUpdate } | Should -Throw '*changes nothing*'
    }

    It 'starts a YAML run on the exact commit, with parameters and stages to skip' {
        $result = Invoke-AdoChangeWrite -Session $session -Operation PipelineRun -Value $valid.PipelineRun.Value -Execute $valid.PipelineRun.Execute
        $result.Id | Should -Be 900
        $sent = $global:AdoChangeTest.Written[0]
        $sent.Uri | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_apis/pipelines/12/runs?api-version=7.1'
        $sent.Method | Should -Be 'POST'
        $body = $sent.Body | ConvertFrom-Json -AsHashtable
        @($body.Keys) | Should -Be @('resources', 'templateParameters', 'stagesToSkip')
        $body.resources.repositories.self.refName | Should -Be 'refs/heads/main'
        $body.resources.repositories.self.version | Should -Be $main
        $body.templateParameters.deployToUat | Should -Be 'false'
        $body.stagesToSkip | Should -Be @('Deploy_PROD')
    }

    It 'sends parameters whose names are also names of a list, such as count and keys' {
        $value = $valid.PipelineRun.Value
        $value.Parameters = [ordered]@{ count = '60'; keys = 'a'; deployToUat = 'false' }
        $null = Invoke-AdoChangeWrite -Session $session -Operation PipelineRun -Value $value -Execute AdoPipelineRun
        $global:AdoChangeTest.Written[0].Body | Should -BeLike '*"templateParameters":{"count":"60","keys":"a","deployToUat":"false"}*'
    }

    It 'checks every value and sends nothing with -CheckOnly' {
        foreach ($name in $valid.Keys) { Invoke-AdoChangeWrite -Session $session -Operation $name -Value $valid[$name].Value -Execute $valid[$name].Execute -CheckOnly | Should -BeNullOrEmpty }
        $valid.PipelineRun.Value.Commit = 'main'
        { Invoke-AdoChangeWrite -Session $session -Operation PipelineRun -Value $valid.PipelineRun.Value -Execute AdoPipelineRun -CheckOnly } | Should -Throw '*Commit*Nothing was sent*'
        $global:AdoChangeTest.Written.Count | Should -Be 0
    }

    It 'starts a classic build on the exact commit' {
        $null = Invoke-AdoChangeWrite -Session $session -Operation BuildQueue -Value $valid.BuildQueue.Value -Execute $valid.BuildQueue.Execute
        $sent = $global:AdoChangeTest.Written[0]
        $sent.Uri | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_apis/build/builds?api-version=7.1'
        $sent.Body | Should -Be ('{"definition":{"id":13},"sourceBranch":"refs/heads/main","sourceVersion":"' + $main + '"}')
    }

    It 'creates a release from one exact build, on the release host, never as a draft' {
        $null = Invoke-AdoChangeWrite -Session $session -Operation ReleaseCreate -Value $valid.ReleaseCreate.Value -Execute $valid.ReleaseCreate.Execute
        $sent = $global:AdoChangeTest.Written[0]
        $sent.Uri | Should -Be 'https://vsrm.dev.azure.com/contoso/D365%20Implementation/_apis/release/releases?api-version=7.1'
        $sent.Body | Should -Be '{"definitionId":5,"description":"For UAT","artifacts":[{"alias":"_Contoso-CI","instanceReference":{"id":"800","name":"20261228.1"}}],"isDraft":false,"reason":"manual"}'
    }

    Context 'A request that approves, votes, completes, abandons, sets auto-complete or bypasses a policy can''t be built' {
        It 'has only the five operations, and each one sends only an allowed address and allowed properties' {
            $set = (Get-Command Invoke-AdoChangeWrite).Parameters['Operation'].Attributes | Where-Object { $_ -is [ValidateSet] }
            @($set.ValidValues | Sort-Object) | Should -Be @('BuildQueue', 'PipelineRun', 'PullRequestCreate', 'PullRequestUpdate', 'ReleaseCreate')
            foreach ($name in $valid.Keys) { $null = Invoke-AdoChangeWrite -Session $session -Operation $name -Value $valid[$name].Value -Execute $valid[$name].Execute }
            $global:AdoChangeTest.Written.Count | Should -Be 5
            foreach ($sent in $global:AdoChangeTest.Written) {
                $sent.Uri | Should -Match $allowedUri
                $sent.Uri | Should -Not -Match '(?i)reviewers|approv|bypass|statuses|threads|completion|environments'
                $names = @(Get-BodyName -Node ($sent.Body | ConvertFrom-Json -AsHashtable))
                $names | Where-Object { $_ -cnotin $allowedBody } | Should -BeNullOrEmpty
                $names | Where-Object { $_ -match $forbidden } | Should -BeNullOrEmpty
            }
        }

        It 'refuses the value <Name> for <Operation>' -ForEach @(
            @{ Operation = 'PullRequestUpdate'; Name = 'Status'; Value = 'completed' }
            @{ Operation = 'PullRequestUpdate'; Name = 'Status'; Value = 'abandoned' }
            @{ Operation = 'PullRequestUpdate'; Name = 'AutoCompleteSetBy'; Value = @{ id = '00000000-0000-0000-0000-0000000000a1' } }
            @{ Operation = 'PullRequestUpdate'; Name = 'CompletionOptions'; Value = @{ bypassPolicy = $true; bypassReason = 'x' } }
            @{ Operation = 'PullRequestUpdate'; Name = 'MergeOptions'; Value = @{ } }
            @{ Operation = 'PullRequestUpdate'; Name = 'Vote'; Value = 10 }
            @{ Operation = 'PullRequestUpdate'; Name = 'Reviewers'; Value = @('00000000-0000-0000-0000-0000000000a1') }
            @{ Operation = 'PullRequestCreate'; Name = 'AutoCompleteSetBy'; Value = @{ id = '00000000-0000-0000-0000-0000000000a1' } }
            @{ Operation = 'PullRequestCreate'; Name = 'CompletionOptions'; Value = @{ bypassPolicy = $true } }
            @{ Operation = 'PullRequestCreate'; Name = 'Vote'; Value = 10 }
            @{ Operation = 'PipelineRun'; Name = 'Variables'; Value = @{ x = 'y' } }
            @{ Operation = 'PipelineRun'; Name = 'YamlOverride'; Value = 'steps: []' }
            @{ Operation = 'PipelineRun'; Name = 'PreviewRun'; Value = $true }
            @{ Operation = 'BuildQueue'; Name = 'Parameters'; Value = @{ x = 'y' } }
            @{ Operation = 'ReleaseCreate'; Name = 'ManualEnvironments'; Value = @('UAT') }
            @{ Operation = 'ReleaseCreate'; Name = 'Variables'; Value = @{ x = 'y' } }
            @{ Operation = 'ReleaseCreate'; Name = 'IsDraft'; Value = $true }
            @{ Operation = 'ReleaseCreate'; Name = 'ApprovalId'; Value = 1 }
        ) {
            $entry = $valid[$Operation]
            $entry.Value[$Name] = $Value
            { Invoke-AdoChangeWrite -Session $session -Operation $Operation @entry } | Should -Throw "*isn't one of them*Nothing was sent*"
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'refuses a value that would change the address or add a property: <Name> = <Value>' -ForEach @(
            @{ Operation = 'PullRequestUpdate'; Name = 'RepositoryId'; Value = '00000000-0000-0000-0000-000000000011/pullrequests/35/reviewers/me' }
            @{ Operation = 'PullRequestUpdate'; Name = 'PullRequestId'; Value = '35/reviewers/00000000-0000-0000-0000-0000000000a1' }
            @{ Operation = 'PullRequestUpdate'; Name = 'PullRequestId'; Value = '35?bypassPolicy=true' }
            @{ Operation = 'PullRequestUpdate'; Name = 'Target'; Value = 'main","status":"completed' }
            @{ Operation = 'PullRequestUpdate'; Name = 'IsDraft'; Value = 'false' }
            @{ Operation = 'PullRequestCreate'; Name = 'Reviewers'; Value = @(@{ id = '00000000-0000-0000-0000-0000000000a1'; vote = 10 }) }
            @{ Operation = 'PullRequestCreate'; Name = 'WorkItems'; Value = @('12') }
            @{ Operation = 'PullRequestCreate'; Name = 'Title'; Value = 'Ask @<00000000-0000-0000-0000-0000000000a1>' }
            @{ Operation = 'PullRequestCreate'; Name = 'Description'; Value = 'x' * 4001 }
            @{ Operation = 'PipelineRun'; Name = 'PipelineId'; Value = '12/runs/5/approvals' }
            @{ Operation = 'PipelineRun'; Name = 'Commit'; Value = 'main' }
            @{ Operation = 'PipelineRun'; Name = 'Branch'; Value = 'main?x=1' }
            @{ Operation = 'PipelineRun'; Name = 'StagesToSkip'; Value = @('a b') }
            @{ Operation = 'PipelineRun'; Name = 'Parameters'; Value = @{ 'a.b' = 'x' } }
            @{ Operation = 'PipelineRun'; Name = 'Parameters'; Value = @{ a = @{ nested = 1 } } }
            @{ Operation = 'ReleaseCreate'; Name = 'DefinitionId'; Value = '5/environments/2' }
            @{ Operation = 'ReleaseCreate'; Name = 'BuildId'; Value = 0 }
        ) {
            $entry = $valid[$Operation]
            $entry.Value[$Name] = $Value
            { Invoke-AdoChangeWrite -Session $session -Operation $Operation @entry } | Should -Throw '*Nothing was sent*'
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'has no such word in the code that builds the requests' {
            $text = Get-Content -LiteralPath (Join-Path $scriptsFolder 'D365Skills.psm1') -Raw
            $start = $text.IndexOf('#region Azure DevOps changes')
            $region = $text.Substring($start, $text.IndexOf('#endregion', $start) - $start)
            $code = ($region -replace '(?s)<#.*?#>', '') -split "`n" | Where-Object { $_ -notmatch '^\s*#' }
            $code.Count | Should -BeGreaterThan 60
            ($code -join "`n") | Should -Not -Match '(?i)(?<![a-z])status\s*=|vote|autoComplete|completionOptions|mergeOptions|bypass|approv|abandon|variables|manualEnvironments|previewRun|yamlOverride|/reviewers|Invoke-WebRequest'
        }
    }

    It 'reports <Outcome> for <Case>, and sends only once' -ForEach @(
        @{ Case = 'HTTP 400'; Outcome = 'rejected'; Status = 400 }
        @{ Case = 'HTTP 403'; Outcome = 'rejected'; Status = 403 }
        @{ Case = 'HTTP 409'; Outcome = 'rejected'; Status = 409 }
        @{ Case = 'no answer in time'; Outcome = 'unknown'; Status = 0 }
        @{ Case = 'HTTP 500'; Outcome = 'unknown'; Status = 500 }
        @{ Case = 'HTTP 408'; Outcome = 'unknown'; Status = 408 }
        @{ Case = 'a redirect'; Outcome = 'unknown'; Status = 302 }
    ) {
        $global:AdoChangeTest.Code = $Status
        $global:AdoChangeTest.Answer = {
            if ($global:AdoChangeTest.Code) { [pscustomobject]@{ StatusCode = $global:AdoChangeTest.Code; Headers = @{ 'Content-Type' = @('application/json') }; Content = '{"message":"TF401179: made-up refusal"}' } }
        }
        $result = Invoke-AdoChangeWrite -Session $session -Operation PullRequestCreate -Value $valid.PullRequestCreate.Value -Execute $valid.PullRequestCreate.Execute
        $result.Outcome | Should -Be $Outcome
        $result.Id | Should -Be 0
        $global:AdoChangeTest.Written.Count | Should -Be 1
        if ($Status -eq 409) { $result.Message | Should -Be 'TF401179: made-up refusal' }
    }

    It 'sends nothing with the word of another operation, the word in other letters, or -WhatIf' {
        $entry = $valid.PullRequestCreate
        { Invoke-AdoChangeWrite -Session $session -Operation PullRequestCreate -Value $entry.Value -Execute AdoPullRequestUpdate } | Should -Throw "*isn't the word of the operation*"
        { Invoke-AdoChangeWrite -Session $session -Operation PullRequestCreate -Value $entry.Value -Execute adopullrequestcreate } | Should -Throw
        { Invoke-AdoChangeWrite -Session $session -Operation ReleaseCreate -Value $valid.ReleaseCreate.Value -Execute AdoPipelineRun } | Should -Throw "*isn't the word*"
        Invoke-AdoChangeWrite -Session $session -Operation PullRequestCreate @entry -WhatIf | Should -BeNullOrEmpty
        $global:AdoChangeTest.Written.Count | Should -Be 0
    }
}

Describe 'Draft files for changes' {
    It 'reads <Case>' -ForEach @(
        @{ Case = 'a new pull request'; Json = '{"operation":"pullRequestCreate","source":"refs/heads/feature/x","target":"main","title":"2026-12-03T10:00:00","workItems":[120,120],"reviewers":["ana@contoso.com"]}'; Check = { $content.source | Should -Be 'feature/x'; $content.title | Should -Be '2026-12-03T10:00:00'; $content.draft | Should -BeFalse; $content.workItems | Should -Be @(120) } }
        @{ Case = 'an update of a pull request'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"draft":false}'; Check = { $content.draft | Should -BeFalse; $content.title | Should -BeNullOrEmpty; $content.Contains('title') | Should -BeTrue } }
        @{ Case = 'a run'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"deployToUat":true,"count":3},"stagesToSkip":["Deploy_PROD"]}'; Check = { $content.branch | Should -Be ''; $content.parameters.deployToUat | Should -Be 'true'; $content.parameters.count | Should -Be '3' } }
        @{ Case = 'a run with parameters named count and keys'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"count":60,"keys":"a","deployToUat":"false"}}'; Check = { @($content.parameters.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) | Should -Be @('count=60', 'keys=a', 'deployToUat=false') } }
        @{ Case = 'a release'; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":800}'; Check = { $content.build | Should -Be 800; $content.description | Should -Be '' } }
    ) {
        $content = (Read-AdoChangeInput -Path (New-DraftFile -Json $Json)).Content
        . $Check
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a vote'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"vote":10}'; Text = "*doesn't write: vote*" }
        @{ Case = 'a status'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"status":"completed"}'; Text = "*doesn't write: status*" }
        @{ Case = 'auto-complete'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"autoComplete":true}'; Text = "*doesn't write: autoComplete*" }
        @{ Case = 'completion options'; Json = '{"operation":"pullRequestCreate","source":"a","target":"b","title":"A","completionOptions":{"bypassPolicy":true}}'; Text = "*doesn't write: completionOptions*" }
        @{ Case = 'reviewers in an update'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"reviewers":["x"]}'; Text = "*doesn't write: reviewers*" }
        @{ Case = 'variables of a run'; Json = '{"operation":"pipelineRun","pipeline":12,"variables":{"a":"b"}}'; Text = "*doesn't write: variables*" }
        @{ Case = 'an approval'; Json = '{"operation":"approve","approval":1}'; Text = "*'operation' must be one of*" }
        @{ Case = 'the same branch twice'; Json = '{"operation":"pullRequestCreate","source":"main","target":"refs/heads/main","title":"A"}'; Text = '*same branch*' }
        @{ Case = 'a branch with other characters'; Json = '{"operation":"pullRequestCreate","source":"a b","target":"main","title":"A"}'; Text = '*name of a branch*' }
        @{ Case = 'no title'; Json = '{"operation":"pullRequestCreate","source":"a","target":"main"}'; Text = "*'title' is empty*" }
        @{ Case = 'a long description'; Json = "{`"operation`":`"pullRequestCreate`",`"source`":`"a`",`"target`":`"main`",`"title`":`"A`",`"description`":`"$('a' * 4001)`"}"; Text = '*limit is 4000*' }
        @{ Case = 'a mention'; Json = '{"operation":"pullRequestCreate","source":"a","target":"main","title":"A","description":"Hi @<00000000-0000-0000-0000-0000000000a1>"}'; Text = '*mention*' }
        @{ Case = 'draft as text'; Json = '{"operation":"pullRequestCreate","source":"a","target":"main","title":"A","draft":"yes"}'; Text = '*true or false*' }
        @{ Case = 'work items as text'; Json = '{"operation":"pullRequestCreate","source":"a","target":"main","title":"A","workItems":["12"]}'; Text = '*work item numbers*' }
        @{ Case = 'an update that changes nothing'; Json = '{"operation":"pullRequestUpdate","pullRequest":35}'; Text = '*changes nothing*' }
        @{ Case = 'a pull request as text'; Json = '{"operation":"pullRequestUpdate","pullRequest":"35","title":"A"}'; Text = '*one number*' }
        @{ Case = 'a parameter name with other characters'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"a b":"x"}}'; Text = "*parameter name*isn't valid*" }
        @{ Case = 'a parameter that is a list'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"a":["x"]}}'; Text = '*must be text*' }
        @{ Case = 'a password in a parameter'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"adminPass' + 'word":"Made-up-1"}}'; Text = "*'adminPassword' looks like a secret*" }
        @{ Case = 'a connection string in a parameter'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"target":"Server=x;Pass' + 'word=Made-up-1;"}}'; Text = "*'target' looks like a secret*" }
        @{ Case = 'a stage with other characters'; Json = '{"operation":"pipelineRun","pipeline":12,"stagesToSkip":["a;b"]}'; Text = '*names of stages*' }
        @{ Case = 'a release without a build'; Json = '{"operation":"releaseCreate","releaseDefinition":5}'; Text = "*'build' must be one number*" }
        @{ Case = 'another project form'; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":1,"adoProject":"a/b/c"}'; Text = '*organization/project*' }
    ) {
        $path = New-DraftFile -Json $Json
        $failure = $null
        try { $null = Read-AdoChangeInput -Path $path } catch { $failure = $_ }
        $failure.Exception.Message | Should -BeLike $Text
        $failure.Exception.Message | Should -BeLike '*Nothing was sent*'
        $failure.Exception.Message | Should -Not -BeLike '*Made-up-1*'
        Get-D365ErrorStatus -ErrorRecord $failure | Should -Be 'draft-error'
    }
}

Describe 'Names that count as production' {
    It '<Name>: <Expected>' -ForEach @(
        @{ Name = 'PROD'; Expected = $true }, @{ Name = 'Deploy_PROD'; Expected = $true }, @{ Name = 'PROD1'; Expected = $true }, @{ Name = 'Deploy to production'; Expected = $true }
        @{ Name = 'DeployProd'; Expected = $true }, @{ Name = 'DeployToProduction'; Expected = $true }, @{ Name = 'ProdDeploy'; Expected = $true }, @{ Name = 'DEPLOYPROD'; Expected = $true }
        @{ Name = 'UpdatePRD'; Expected = $true }, @{ Name = 'GoLive'; Expected = $true }, @{ Name = 'live'; Expected = $true }
        @{ Name = 'UAT'; Expected = $false }, @{ Name = 'Products'; Expected = $false }, @{ Name = 'ProductData'; Expected = $false }, @{ Name = 'Delivery'; Expected = $false }, @{ Name = 'Alive'; Expected = $false }
    ) {
        InModuleScope AdoChange -Parameters @{ Name = $Name } {
            param($Name)
            Test-ProductionName -Name $Name -Config ([pscustomobject]@{ Environments = @() })
        } | Should -Be $Expected
    }
}

Describe 'Invoke-AdoChange.ps1' {
    # The script imports the modules again, which removes mocks. So these tests replace the import.
    # Commands.Tests.ps1 checks in a new process that the script loads every module that it needs.
    AfterEach { Remove-Variable -Name AdoChangeTest -Scope Global -ErrorAction Ignore }
    BeforeEach {
        foreach ($module in $modules) { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }
        Mock Import-Module { }
        Set-TestSession
        $draftFolder = Join-Path $TestDrive "drafts-$([guid]::NewGuid().ToString('N'))"
        Mock Get-AdoChangeDraftFolder { $draftFolder }
        $person = { param($Id, $Name, $Account) @{ id = $Id; displayName = $Name; uniqueName = $Account } }
        $stage = {
            param($Id, $Name, $Conditions, [bool]$Automated = $true)
            $approval = @{ approvals = @($Automated ? @{ isAutomated = $true } : @{ isAutomated = $false; approver = @{ displayName = 'Ana Bowman' } }); approvalOptions = @{ requiredApproverCount = 1 } }
            @{ id = $Id; name = $Name; conditions = @($Conditions); schedules = @(); preDeployApprovals = $approval; postDeployApprovals = @{ approvals = @(@{ isAutomated = $true }) }
                deployPhases = @(@{ name = 'Agent job'; workflowTasks = @(@{ name = 'Deploy package'; enabled = $true }) })
            }
        }
        $pullRequestRepository = @{ id = $repo; name = 'Contoso-FO'; project = @{ name = 'D365 Implementation' } }
        $global:AdoChangeTest = @{
            Account = 'consultant@partner.example'
            Requests = [System.Collections.Generic.List[string]]::new(); Written = [System.Collections.Generic.List[object]]::new()
            Fail = @{}          # a part of an address -> the HTTP status that a read of it gets
            WriteStatus = 200   # 0 = no answer
            IgnoreDraft = $false
            Repository = $pullRequestRepository
            Branches = [ordered]@{ 'main' = $main; 'feature/x' = $feature; 'release/1' = 'c' * 40 }
            Active = [System.Collections.Generic.List[object]]::new()
            People = @(@{ pullRequestId = 1; createdBy = (& $person $ana 'Ana Bowman' 'ana@contoso.com'); reviewers = @(
                        (& $person '00000000-0000-0000-0000-0000000000b2' 'Ben Smith' 'ben@contoso.com'), (& $person '00000000-0000-0000-0000-0000000000c3' 'Ben Smith' 'ben2@contoso.com')) })
            PullRequests = @{ 35 = @{ pullRequestId = 35; status = 'active'; title = 'Old title'; description = 'Old text'; sourceRefName = 'refs/heads/feature/y'; targetRefName = 'refs/heads/main'; isDraft = $true; repository = $pullRequestRepository } }
            Items = @{ 120 = @{ 'System.TeamProject' = 'D365 Implementation'; 'System.Title' = 'Posting'; 'System.WorkItemType' = 'User Story'; 'System.State' = 'Active' }
                130 = @{ 'System.TeamProject' = 'Other'; 'System.Title' = 'Other'; 'System.WorkItemType' = 'Task'; 'System.State' = 'New' }
            }
            Definitions = @{
                12 = @{ id = 12; name = 'Contoso-CI'; revision = 4; queueStatus = 'enabled'; process = @{ type = 2; yamlFilename = 'azure-pipelines.yml' }; triggers = @()
                    repository = @{ id = $repo; name = 'Contoso-FO'; type = 'TfsGit'; defaultBranch = 'refs/heads/main' }
                }
                13 = @{ id = 13; name = 'Contoso-Classic'; revision = 2; queueStatus = 'enabled'; process = @{ type = 1 }; triggers = @(); repository = @{ id = $repo; name = 'Contoso-FO'; type = 'TfsGit'; defaultBranch = 'refs/heads/main' } }
                14 = @{ id = 14; name = 'Contoso-Tfvc'; revision = 2; queueStatus = 'enabled'; process = @{ type = 1 }; triggers = @(); repository = @{ id = '$/Contoso'; name = 'Contoso'; type = 'TfsVersionControl' } }
                15 = @{ id = 15; name = 'Contoso-Off'; revision = 2; queueStatus = 'disabled'; process = @{ type = 2 }; triggers = @(); repository = @{ id = $repo; name = 'Contoso-FO'; type = 'TfsGit'; defaultBranch = 'refs/heads/main' } }
            }
            Runs = [System.Collections.Generic.List[object]]::new()
            Builds = @{}
            Timeline = @{ records = @(@{ type = 'Stage'; identifier = 'Build'; name = 'Build'; order = 1 }, @{ type = 'Stage'; identifier = 'Deploy_UAT'; name = 'Deploy UAT'; order = 2 },
                    @{ type = 'Stage'; identifier = 'Deploy_PROD'; name = 'Deploy PROD'; order = 3 }, @{ type = 'Job'; identifier = 'Build.Job'; name = 'Job'; order = 1 })
            }
            ReleaseDefinition = @{ id = 5; name = 'Contoso Release'; revision = 7
                triggers = @(@{ triggerType = 'artifactSource'; artifactAlias = '_Contoso-CI'; triggerConditions = @(@{ sourceBranch = 'main' }) })
                artifacts = @(@{ alias = '_Contoso-CI'; type = 'Build'; definitionReference = @{ definition = @{ id = '12'; name = 'Contoso-CI' }; project = @{ name = 'D365 Implementation' }; defaultVersionType = @{ id = 'latestType'; name = 'Latest' } } })
                environments = @((& $stage 1 'UAT' @{ conditionType = 'event'; name = 'ReleaseStarted'; value = '' }), (& $stage 2 'PROD' @{ conditionType = 'environmentState'; name = 'UAT'; value = '4' }))
            }
            Deployments = [System.Collections.Generic.List[object]]::new()
            Releases = @{}
            ReleaseList = [System.Collections.Generic.List[object]]::new()
            Environments = @(@{ id = 3; name = 'Contoso-PROD' })
            Checks = @(@{ type = @{ name = 'Approval' } })
        }
        $firstRun = @{ id = 800; buildNumber = '20261228.1'; status = 'completed'; result = 'succeeded'; reason = 'manual'; sourceBranch = 'refs/heads/main'; sourceVersion = $main
            finishTime = '2026-12-28T10:00:00Z'; definition = @{ id = 12; name = 'Contoso-CI' }; templateParameters = @{ deployToUat = 'true'; configuration = 'Release' }
        }
        $global:AdoChangeTest.Runs.Add($firstRun)
        $global:AdoChangeTest.Builds[800] = $firstRun

        Mock -ModuleName AdoChange New-AdoSession {
            [pscustomobject]@{ Id = 'test-session'; Organization = 'contoso'; Project = 'D365 Implementation'; WebUrl = 'https://dev.azure.com/contoso/D365%20Implementation'; Account = $global:AdoChangeTest.Account }
        }
        Mock -ModuleName AdoChange Remove-AdoSession { }
        # Every read of every module ends here.
        Mock -ModuleName D365Skills Send-HttpRequest {
            $test = $global:AdoChangeTest
            $url = [uri]::UnescapeDataString($Uri.PathAndQuery)
            $test.Requests.Add("$Method $($Uri.Host)$url")
            $status = 200
            foreach ($part in $test.Fail.Keys) { if ($url.Contains($part)) { $status = $test.Fail[$part] } }
            $answer = $null
            if ($status -ne 200) { $answer = @{ message = 'made-up' } }
            elseif ($url -match '/git/repositories\?') { $answer = @{ value = @($test.Repository) } }
            elseif ($url -match '/refs\?filter=heads/([^&]+)') { $answer = @{ value = @($test.Branches.Keys | Where-Object { $_.StartsWith($Matches[1]) } | ForEach-Object { @{ name = "refs/heads/$_"; objectId = $test.Branches[$_] } }) } }
            elseif ($url -match '/git/pullrequests\?searchCriteria\.status=all') { $answer = @{ value = @($test.People) } }
            elseif ($url -match '/git/pullrequests\?searchCriteria\.status=active&searchCriteria\.targetRefName=([^&]+)') { $answer = @{ value = @($test.Active | Where-Object { $_.targetRefName -eq $Matches[1] }) } }
            elseif ($url -match '/git/pullrequests/(\d+)\?') { $answer = $test.PullRequests[[int]$Matches[1]] }
            elseif ($url -match '/wit/workitems/(\d+)\?') { $answer = $test.Items.ContainsKey([int]$Matches[1]) ? @{ id = [int]$Matches[1]; fields = $test.Items[[int]$Matches[1]] } : $null }
            elseif ($url -match '/build/definitions/(\d+)\?') { $answer = $test.Definitions[[int]$Matches[1]] }
            elseif ($url -match '/build/builds\?definitions=(\d+)') { $answer = @{ value = @($test.Runs | Where-Object { $_.definition.id -eq [int]$Matches[1] } | Sort-Object { $_.id } -Descending) } }
            elseif ($url -match '/build/builds/\d+/timeline') { $answer = $test.Timeline }
            elseif ($url -match '/build/builds/(\d+)\?') { $answer = $test.Builds[[int]$Matches[1]] }
            elseif ($url -match '/release/definitions\?') { $answer = @{ value = @($test.ReleaseDefinition) } }
            elseif ($url -match '/release/definitions/5\?') { $answer = $test.ReleaseDefinition }
            elseif ($url -match '/release/deployments\?') { $answer = @{ value = @($test.Deployments) } }
            elseif ($url -match '/release/releases\?definitionId=5&') { $answer = @{ value = @($test.ReleaseList) } }
            elseif ($url -match '/release/releases/(\d+)\?') { $answer = $test.Releases[[int]$Matches[1]] }
            elseif ($url -match '/environmentdeploymentrecords') { $answer = @{ value = @(@{ definition = @{ id = 12; name = 'Contoso-CI' }; owner = @{ id = 800; name = '20261228.1' }; stageName = 'Deploy_PROD'; jobName = 'Deploy'; result = 'succeeded'; queueTime = '2026-12-28T09:00:00Z' }) } }
            elseif ($url -match '/distributedtask/environments\?') { $answer = @{ value = @($test.Environments) } }
            elseif ($url -match '/pipelines/checks/configurations') { $answer = @{ value = @($test.Checks) } }
            if ($null -eq $answer) { $status = 404; $answer = @{ message = 'made-up: not found' } }
            [pscustomobject]@{ StatusCode = $status; Headers = @{ 'Content-Type' = @('application/json; charset=utf-8') }; Content = ($answer | ConvertTo-Json -Depth 12) }
        }
        # Every write ends here. The fake project then has what was written, so that the read-back is real.
        Mock -ModuleName D365Skills Send-AdoWriteRequest {
            $test = $global:AdoChangeTest
            $test.Written.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Body = $Body; Method = $Method })
            if ($test.WriteStatus -eq 0) { return $null }
            $content = '{"message":"TF401179: made-up refusal"}'
            if ($test.WriteStatus -eq 200) {
                $data = $Body | ConvertFrom-Json -AsHashtable
                if ($Uri.AbsolutePath -match '/pullrequests\z') {
                    $test.PullRequests[36] = @{ pullRequestId = 36; status = 'active'; title = $data['title']; description = $data['description']; sourceRefName = $data['sourceRefName']
                        targetRefName = $data['targetRefName']; isDraft = $data['isDraft']; repository = $test.Repository
                    }
                    $content = '{"pullRequestId":36}'
                } elseif ($Uri.AbsolutePath -match '/pullrequests/(\d+)\z') {
                    foreach ($key in $data.Keys) { if ($key -ne 'isDraft' -or -not $test.IgnoreDraft) { $test.PullRequests[[int]$Matches[1]][$key] = $data[$key] } }
                    $content = "{`"pullRequestId`":$($Matches[1])}"
                } elseif ($Uri.AbsolutePath -match '/pipelines/(\d+)/runs\z') {
                    $self = $data['resources']['repositories']['self']
                    $test.Builds[900] = @{ id = 900; status = 'notStarted'; definition = @{ id = [int]$Matches[1] }; sourceBranch = $self['refName']; sourceVersion = $self['version'] }
                    $content = '{"id":900}'
                } elseif ($Uri.AbsolutePath -match '/build/builds\z') {
                    $test.Builds[900] = @{ id = 900; status = 'notStarted'; definition = @{ id = $data['definition']['id'] }; sourceBranch = $data['sourceBranch']; sourceVersion = $data['sourceVersion'] }
                    $content = '{"id":900}'
                } else {
                    $test.Releases[70] = @{ id = 70; releaseDefinition = @{ id = $data['definitionId'] }
                        artifacts = @(@{ alias = $data['artifacts'][0]['alias']; definitionReference = @{ version = @{ id = $data['artifacts'][0]['instanceReference']['id'] } } })
                        environments = @(@{ name = 'UAT'; status = 'inProgress' }, @{ name = 'PROD'; status = 'notStarted' })
                    }
                    $content = '{"id":70}'
                }
            }
            [pscustomobject]@{ StatusCode = $test.WriteStatus; Headers = @{ 'Content-Type' = @('application/json') }; Content = $content }
        }
        $path = Join-Path $scriptsFolder 'Invoke-AdoChange.ps1'
        $projectFolder = New-TestProject
        $preview = { param([string]$Json) & $path -ProjectFolder $projectFolder -DraftFile (New-DraftFile -Json $Json) }
        $createJson = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"Posting fix","description":"Line 1\r\n<b> #12","draft":true,"workItems":[120],"reviewers":["ana@contoso.com"]}'
        $updateJson = '{"operation":"pullRequestUpdate","pullRequest":35,"title":"New title","draft":false}'
        $runJson = '{"operation":"pipelineRun","pipeline":12,"parameters":{"deployToUat":"false"},"stagesToSkip":["Deploy_UAT"]}'
        $releaseJson = '{"operation":"releaseCreate","releaseDefinition":5,"build":800,"description":"For UAT"}'
        $activeSame = @{ pullRequestId = 34; title = 'Earlier one'; sourceRefName = 'refs/heads/feature/x'; targetRefName = 'refs/heads/main' }
    }

    It 'never sends a write in a preview: <Case>' -ForEach @(
        @{ Case = 'a new pull request'; Name = 'createJson' }, @{ Case = 'an update'; Name = 'updateJson' }, @{ Case = 'a run'; Name = 'runJson' }, @{ Case = 'a release'; Name = 'releaseJson' }
    ) {
        $row = & $preview (Get-Variable -Name $Name -ValueOnly)
        $row.Status | Should -Be 'preview' -Because $row.Note
        $row.Note | Should -BeLike 'Nothing was written.*'
        $row.Draft | Should -Match '\A[0-9a-f]{64}\z'
        Test-Path -LiteralPath (Join-Path $draftFolder "$($row.Draft).json") | Should -BeTrue
        $global:AdoChangeTest.Written.Count | Should -Be 0
        Should -Invoke -ModuleName D365Skills Send-AdoWriteRequest -Times 0 -Exactly
        $global:AdoChangeTest.Requests.Count | Should -BeGreaterThan 0
        $global:AdoChangeTest.Requests | Where-Object { $_ -notlike 'GET *' } | Should -BeNullOrEmpty
        # The first line of every preview is the warning, also when it is empty.
        $row.PSObject.Properties.Name[0] | Should -Be 'Warning'
    }

    It 'sends the smallest draft: <Case>' -ForEach @(
        @{ Case = 'a pull request without work items and reviewers'; Word = 'AdoPullRequestCreate'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A"}'
            Body = '{"sourceRefName":"refs/heads/feature/x","targetRefName":"refs/heads/main","title":"A","isDraft":false}'
        }
        @{ Case = 'an update of the title only'; Word = 'AdoPullRequestUpdate'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"title":"A"}'; Body = '{"title":"A"}' }
        @{ Case = 'a run without parameters and stages to skip'; Word = 'AdoPipelineRun'; Json = '{"operation":"pipelineRun","pipeline":12}'
            Body = '{"resources":{"repositories":{"self":{"refName":"refs/heads/main","version":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}}}'
        }
        @{ Case = 'a release without a description'; Word = 'AdoReleaseCreate'; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":800}'
            Body = '{"definitionId":5,"artifacts":[{"alias":"_Contoso-CI","instanceReference":{"id":"800","name":"20261228.1"}}],"isDraft":false,"reason":"manual"}'
        }
    ) {
        $row = & $preview $Json
        $row.Status | Should -Be 'preview' -Because $row.Note
        $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute $Word
        $done.Status | Should -Be 'done' -Because $done.Note
        $done.Verified | Should -BeLike 'yes*'
        $global:AdoChangeTest.Written.Count | Should -Be 1
        $global:AdoChangeTest.Written[0].Body | Should -Be $Body
    }

    Context 'A new pull request' {
        It 'shows the branches with the commit, the work items, the reviewers and the word' {
            $row = & $preview $createJson
            $row.AdoProject | Should -Be 'contoso/D365 Implementation'
            $row.Account | Should -Be 'consultant@partner.example'
            $row.Target | Should -Be 'A new pull request in the repository Contoso-FO'
            $row.Details | Should -BeLike "*Source: feature/x at commit $feature*Target: main*Title: Posting fix*Draft: yes*User Story 120: Posting (Active)*Ana Bowman <ana@contoso.com>*gets a notification*"
            $row.Text | Should -Be "Line 1`n<b> #12"
            $row.Duplicates | Should -Be 'none'
            $row.SentBefore | Should -Be 'no'
            $row.ExecuteWord | Should -Be 'AdoPullRequestCreate'
        }

        It 'names the work items that the text mentions: Azure DevOps links them and can change their state' {
            (& $preview $createJson).Details | Should -BeLike "*Work items mentioned in the text: #12.*can change their state when the pull request is completed*"
            (& $preview '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A","description":"No number, C# 7"}').Details | Should -Not -BeLike '*mentioned in the text*'
        }

        It 'says in a pull request that is not a draft that the policies start' {
            (& $preview '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A"}').Details | Should -BeLike '*Draft: no*policies*start*'
        }

        It 'says that an open pull request for the same branches exists, proposes to update it, and saves no draft' {
            $global:AdoChangeTest.Active.Add($activeSame)
            $row = & $preview $createJson
            $row.Status | Should -Be 'duplicate'
            $row.Duplicates | Should -Be '34'
            $row.Note | Should -BeLike "*exists already: 34 'Earlier one'*Propose to update that one*`"pullRequestUpdate`"*`"pullRequest`": 34*No draft was saved. Nothing was written."
            $row.Draft | Should -Be ''
            Test-Path -LiteralPath $draftFolder | Should -BeFalse
        }

        It 'creates it once, reads it back, and never sends the same draft again' {
            $hash = (& $preview $createJson).Draft
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestCreate'
            $row.Status | Should -Be 'done' -Because $row.Note
            $row.Id | Should -Be '36'
            $row.Url | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_git/Contoso-FO/pullrequest/36'
            $row.Verified | Should -Be 'yes'
            $global:AdoChangeTest.Written.Count | Should -Be 1
            $global:AdoChangeTest.Written[0].Uri | Should -Match $allowedUri
            $body = $global:AdoChangeTest.Written[0].Body | ConvertFrom-Json -AsHashtable
            $body.title | Should -Be 'Posting fix'
            $body.reviewers[0].id | Should -Be $ana
            $again = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestCreate'
            $again.Status | Should -Be 'draft-error'
            $again.Note | Should -BeLike '*already sent*Nothing was sent*'
            $global:AdoChangeTest.Written.Count | Should -Be 1
        }

        It 'sends nothing with the word of another operation' {
            $hash = (& $preview $createJson).Draft
            foreach ($word in 'AdoPullRequestUpdate', 'AdoPipelineRun', 'AdoReleaseCreate') {
                $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute $word
                $row.Status | Should -Be 'config-error'
                $row.Note | Should -BeLike "*isn't the word of that operation*Nothing was sent*"
            }
            { & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'adopullrequestcreate' } | Should -Throw
            $global:AdoChangeTest.Written.Count | Should -Be 0
            Test-Path -LiteralPath (Join-Path $draftFolder "$hash.json") | Should -BeTrue
        }

        It 'stops with <Status> when <Case> after the preview' -ForEach @(
            @{ Case = 'the source branch got a new commit'; Status = 'state-changed'; Change = { $global:AdoChangeTest.Branches['feature/x'] = 'd' * 40 }; Text = '*source*' }
            @{ Case = 'the work item changed'; Status = 'state-changed'; Change = { $global:AdoChangeTest.Items[120].'System.Title' = 'Other' }; Text = '*workItems*' }
            @{ Case = 'a pull request for the same branches appeared'; Status = 'duplicate'; Change = { $global:AdoChangeTest.Active.Add($activeSame) }; Text = "*earlier attempt*duplicates: 'none' -> '34'*" }
            @{ Case = 'the project uses another account'; Status = 'wrong-identity'; Change = { $global:AdoChangeTest.Account = 'other@partner.example' }; Text = '*other@partner.example*' }
            @{ Case = 'the branches can''t be read any more'; Status = 'access-denied'; Change = { $global:AdoChangeTest.Fail['/refs?'] = 403 }; Text = '*403*' }
            @{ Case = 'the saved draft was edited'; Status = 'draft-error'; Change = { Add-Content -LiteralPath (Join-Path $draftFolder "$hash.json") -Value ' ' }; Text = '*changed after the preview*' }
        ) {
            $hash = (& $preview $createJson).Draft
            . $Change
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestCreate'
            $row.Status | Should -Be $Status
            $row.Note | Should -BeLike $Text
            $row.Note | Should -BeLike '*Nothing was*'
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'reports <Status> for <Case>, and never sends again' -ForEach @(
            @{ Case = 'HTTP 400'; Status = 'rejected'; Code = 400 }, @{ Case = 'HTTP 403'; Status = 'rejected'; Code = 403 }, @{ Case = 'HTTP 409'; Status = 'rejected'; Code = 409 }
            @{ Case = 'no answer in time'; Status = 'unknown'; Code = 0 }, @{ Case = 'HTTP 500'; Status = 'unknown'; Code = 500 }
        ) {
            $hash = (& $preview $createJson).Draft
            $global:AdoChangeTest.WriteStatus = $Code
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestCreate'
            $row.Status | Should -Be $Status
            $row.Verified | Should -Be ''
            if ($Status -eq 'rejected') { $row.Note | Should -BeLike "*refused it (HTTP $Code). TF401179: made-up refusal Nothing was written." }
            else { $row.Note | Should -BeLike "*It may have been written. Don't send it again*Get-AdoPullRequest.ps1 first." }
            $global:AdoChangeTest.WriteStatus = 200
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestCreate').Status | Should -Be 'draft-error'
            $global:AdoChangeTest.Written.Count | Should -Be 1
            # After a refusal, the same change can get a new preview. After no clear answer, the preview says "sent before".
            $next = & $preview $createJson
            if ($Status -eq 'rejected') { $next.SentBefore | Should -Be 'no' } else { $next.SentBefore | Should -BeLike 'Yes, on *' }
        }

        It 'stops a preview with <Status> when <Case>' -ForEach @(
            @{ Case = 'the source branch does not exist'; Status = 'not-found'; Json = '{"operation":"pullRequestCreate","source":"feature","target":"main","title":"A"}'; Text = "*source branch 'feature' was not found*" }
            @{ Case = 'the target branch does not exist'; Status = 'not-found'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"master","title":"A"}'; Text = "*target branch 'master'*" }
            @{ Case = 'a name fits two people'; Status = 'config-error'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A","reviewers":["Ben Smith"]}'; Text = "*'Ben Smith' fits 2*" }
            @{ Case = 'a reviewer is not known'; Status = 'config-error'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A","reviewers":["nobody@contoso.com"]}'; Text = '*fits 0*' }
            @{ Case = 'a work item is in another project'; Status = 'config-error'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A","workItems":[130]}'; Text = '*130 is not in the Azure DevOps project*' }
            @{ Case = 'a work item does not exist'; Status = 'not-found'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A","workItems":[999]}'; Text = '*not found*' }
            @{ Case = 'the repository is not there'; Status = 'not-found'; Json = '{"operation":"pullRequestCreate","repository":"Other","source":"feature/x","target":"main","title":"A"}'; Text = "*'Other'*" }
            @{ Case = 'the project is not in the folder'; Status = 'failed'; Json = '{"operation":"pullRequestCreate","source":"feature/x","target":"main","title":"A","adoProject":"fabrikam/Other"}'; Text = "*doesn't belong*" }
        ) {
            $row = & $preview $Json
            $row.Status | Should -Be $Status
            $row.Note | Should -BeLike $Text
            $row.Note | Should -BeLike '*Nothing was*'
            Test-Path -LiteralPath $draftFolder | Should -BeFalse
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }
    }

    Context 'An update of a pull request' {
        It 'shows each change from -> to, and sends only what changes' {
            $row = & $preview $updateJson
            $row.Target | Should -BeLike 'Pull request 35: Old title (repository Contoso-FO, feature/y into main, draft)'
            $row.Details | Should -BeLike "Title: 'Old title' -> 'New title'*Draft: yes -> no. The pull request is published: its reviewers get a notification*"
            $row.ExecuteWord | Should -Be 'AdoPullRequestUpdate'
            $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoPullRequestUpdate'
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -Be 'yes'
            $done.Url | Should -BeLike '*/_git/Contoso-FO/pullrequest/35'
            $global:AdoChangeTest.Written.Count | Should -Be 1
            $global:AdoChangeTest.Written[0].Method | Should -Be 'PATCH'
            $global:AdoChangeTest.Written[0].Body | Should -Be '{"title":"New title","isDraft":false}'
            $global:AdoChangeTest.Written[0].Uri | Should -Match $allowedUri
        }

        It 'leaves out a value that the pull request has already, and changes the target only to a branch that exists' {
            $row = & $preview '{"operation":"pullRequestUpdate","pullRequest":35,"title":"Old title","draft":true,"target":"release/1","description":"New text"}'
            $row.Details | Should -Not -BeLike '*Title*'
            $row.Details | Should -Not -BeLike '*Draft*'
            $row.Details | Should -BeLike '*Description: replaced*Target branch: main -> release/1*'
            $row.Text | Should -Be 'New text'
            $null = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoPullRequestUpdate'
            $global:AdoChangeTest.Written[0].Body | Should -Be '{"description":"New text","targetRefName":"refs/heads/release/1"}'
            (& $preview '{"operation":"pullRequestUpdate","pullRequest":35,"target":"release/9"}').Status | Should -Be 'not-found'
        }

        It 'warns in the first line when auto-complete is on and <Case>: Azure DevOps could then complete the pull request' -ForEach @(
            @{ Case = 'the draft is published'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"draft":false}'; Expected = 'AUTO-COMPLETE is on, set by Ana Bowman*' }
            @{ Case = 'the target changes'; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"target":"release/1"}'; Expected = 'AUTO-COMPLETE is on, set by Ana Bowman*' }
        ) {
            (& $preview $Json).Warning | Should -Be ''
            $global:AdoChangeTest.PullRequests[35].autoCompleteSetBy = @{ id = $ana; displayName = 'Ana Bowman' }
            $row = & $preview $Json
            $row.Warning | Should -BeLike $Expected
            $row.Note | Should -BeLike '*Start the question with the Warning.*'
            (& $preview '{"operation":"pullRequestUpdate","pullRequest":35,"title":"New title"}').Warning | Should -Be ''
        }

        It 'stops when someone set auto-complete after the preview' {
            $hash = (& $preview $updateJson).Draft
            $global:AdoChangeTest.PullRequests[35].autoCompleteSetBy = @{ id = $ana; displayName = 'Ana Bowman' }
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestUpdate').Status | Should -Be 'state-changed'
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'shows the name of a branch from Azure DevOps on one line, without hidden characters' {
            $global:AdoChangeTest.PullRequests[35].sourceRefName = "refs/heads/feature/y$([char]0x2028)Production:$([char]0x202E)none"
            $row = & $preview '{"operation":"pullRequestUpdate","pullRequest":35,"title":"New title"}'
            $row.Target | Should -Not -Match '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]'
            $row.Target | Should -BeLike '*feature/y Production: none into main*'
        }

        It 'says no in Verified when Azure DevOps answers 200 but didn''t change the draft state' {
            $global:AdoChangeTest.IgnoreDraft = $true
            $row = & $preview '{"operation":"pullRequestUpdate","pullRequest":35,"draft":false}'
            $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoPullRequestUpdate'
            $done.Status | Should -Be 'done'
            $done.Verified | Should -Be 'no: it differs from the draft in: draft'
        }

        It 'stops with <Status> when <Case>' -ForEach @(
            @{ Case = 'nothing would change'; Status = 'config-error'; Change = { }; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"title":"Old title","draft":true}'; Text = '*has these values already*' }
            @{ Case = 'the pull request is completed'; Status = 'config-error'; Change = { $global:AdoChangeTest.PullRequests[35].status = 'completed' }; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"title":"B"}'; Text = '*is completed. Only an active pull request*' }
            @{ Case = 'the pull request is in another project'; Status = 'config-error'; Change = { $global:AdoChangeTest.PullRequests[35].repository = @{ id = $repo; name = 'X'; project = @{ name = 'Other' } } }; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"title":"B"}'; Text = '*is not in the Azure DevOps project*' }
            @{ Case = 'the pull request does not exist'; Status = 'not-found'; Change = { }; Json = '{"operation":"pullRequestUpdate","pullRequest":99,"title":"B"}'; Text = '*not found*' }
            @{ Case = 'the new target has an open pull request from the same source'; Status = 'duplicate'; Change = { $global:AdoChangeTest.Active.Add(@{ pullRequestId = 40; title = 'Other'; sourceRefName = 'refs/heads/feature/y'; targetRefName = 'refs/heads/release/1' }) }; Json = '{"operation":"pullRequestUpdate","pullRequest":35,"target":"release/1"}'; Text = '*exists already: 40*' }
        ) {
            . $Change
            $row = & $preview $Json
            $row.Status | Should -Be $Status
            $row.Note | Should -BeLike $Text
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'stops when someone changed the pull request after the preview' {
            $hash = (& $preview $updateJson).Draft
            $global:AdoChangeTest.PullRequests[35].title = 'Edited by someone'
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPullRequestUpdate'
            $row.Status | Should -Be 'state-changed'
            $row.Note | Should -BeLike "*title: 'Old title' -> 'Edited by someone'*Make a new preview. Nothing was sent."
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }
    }

    Context 'A run of a pipeline' {
        It 'says in the first line that a production stage starts by itself' {
            $row = & $preview $runJson
            $row.Warning | Should -BeLike 'PRODUCTION: stage PROD of Contoso Release (ID 5) starts by itself (after stage UAT succeeded; approvals before: automatic; after: automatic)*'
            ($row | Format-List | Out-String).TrimStart() | Should -BeLike 'Warning*: PRODUCTION: *'
            $row.Target | Should -Be 'Contoso-CI (ID 12), YAML pipeline, repository Contoso-FO'
            $row.Details | Should -BeLike "Branch: main*Commit: $main *Parameters: deployToUat = false*Stages to skip: Deploy_UAT. No stage with a production name is skipped*Stages of the pipeline: Build, Deploy_UAT, Deploy_PROD (from the run 800 on main*wait or run now: none*"
            $row.Deploys | Should -BeLike '*Release pipeline Contoso Release (ID 5): a release is created by: new build of _Contoso-CI (main)*Stage UAT (ID 1) of Contoso Release (ID 5): starts: after the release is created*Stage PROD (ID 2)*Environment Contoso-PROD (ID 3): checks: Approval*'
            $row.Production | Should -BeLike 'yes, by name: stage PROD of Contoso Release (ID 5); environment Contoso-PROD; stage Deploy_PROD of this pipeline'
            $row.AlsoStarts | Should -BeLike 'The release pipeline Contoso Release (ID 5) can create a release from this run by itself: new build of _Contoso-CI (main).'
            $row.NotRead | Should -Be ''
            $row.Note | Should -BeLike '*Start the question with the Warning.*'
            $row.ExecuteWord | Should -Be 'AdoPipelineRun'
        }

        It 'names the approver when the production stage waits for one, and has no warning when it is manual or no release is created' {
            $global:AdoChangeTest.ReleaseDefinition.environments[1].preDeployApprovals = @{ approvals = @(@{ isAutomated = $false; approver = @{ displayName = 'Ana Bowman' } }); approvalOptions = @{ requiredApproverCount = 1 } }
            (& $preview $runJson).Warning | Should -BeLike 'PRODUCTION: stage PROD*approvals before: Ana Bowman (1 needed)*'
            $global:AdoChangeTest.ReleaseDefinition.environments[1].conditions = @()
            $row = & $preview $runJson
            $row.Warning | Should -Be ''
            $row.Production | Should -BeLike 'yes, by name: stage PROD*'
            $row.Deploys | Should -BeLike '*Stage PROD (ID 2) of Contoso Release (ID 5): starts: manual only*'
            $global:AdoChangeTest.ReleaseDefinition.environments[1].conditions = @(@{ conditionType = 'event'; name = 'ReleaseStarted'; value = '' })
            $global:AdoChangeTest.ReleaseDefinition.triggers = @()
            $row = & $preview $runJson
            $row.Warning | Should -Be ''
            $row.AlsoStarts | Should -Be 'nothing found'
        }

        It 'warns in the first line when a production environment has no checks, or what deploys was not read' {
            $global:AdoChangeTest.ReleaseDefinition.triggers = @()
            $global:AdoChangeTest.Checks = @()
            (& $preview $runJson).Warning | Should -Be 'PRODUCTION: environment Contoso-PROD has no checks: a stage that deploys to it starts by itself.'
            $global:AdoChangeTest.Fail['/release/definitions'] = 403
            $row = & $preview $runJson
            $row.Status | Should -Be 'preview'
            $row.Warning | Should -BeLike '*What deploys was not read in full: see NotRead before you ask.'
            $row.NotRead | Should -BeLike '*The classic release pipelines were not read:*403*'
            $row.Deploys | Should -Not -BeLike '*Release pipeline*'
        }

        It 'finds a production stage of the pipeline itself, also when no release pipeline or environment is found' {
            $global:AdoChangeTest.ReleaseDefinition.triggers = @()
            $global:AdoChangeTest.Environments = @()
            $row = & $preview $runJson
            $row.Production | Should -BeLike 'yes, by name: *stage Deploy_PROD of this pipeline'
            $row.Warning | Should -BeLike 'PRODUCTION: stage Deploy_PROD of this pipeline*'
            $row = & $preview '{"operation":"pipelineRun","pipeline":12,"stagesToSkip":["Deploy_PROD"]}'
            $row.Warning | Should -Be ''
            $row.Production | Should -Not -BeLike '*Deploy_PROD*'
        }

        It 'says in NotRead and in the first line that the stages of the pipeline are not known, when <Case>' -ForEach @(
            @{ Case = 'the pipeline never ran'; Change = { $global:AdoChangeTest.Runs.Clear() }; Text = '*no run yet*' }
            @{ Case = 'the stages can''t be read'; Change = { $global:AdoChangeTest.Fail['/timeline'] = 403 }; Text = '*403*' }
        ) {
            . $Change
            $row = & $preview '{"operation":"pipelineRun","pipeline":12}'
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.NotRead | Should -BeLike "*stages of this pipeline*$Text"
            $row.Warning | Should -BeLike '*What deploys was not read in full: see NotRead before you ask.'
        }

        It 'stops when the pipeline has other stages than in the preview' {
            $hash = (& $preview $runJson).Draft
            $global:AdoChangeTest.Timeline.records += @{ type = 'Stage'; identifier = 'Deploy_EU'; name = 'Deploy EU'; order = 4 }
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPipelineRun').Status | Should -Be 'state-changed'
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'warns about a release pipeline that creates its releases on a schedule: it can deploy this run later' {
            $global:AdoChangeTest.ReleaseDefinition.triggers = @(@{ triggerType = 'schedule'; schedule = @{ daysToRelease = 'all'; startHours = 23; startMinutes = 0; timeZoneId = 'UTC' } })
            $row = & $preview $runJson
            $row.Warning | Should -BeLike 'PRODUCTION: stage PROD of Contoso Release (ID 5) starts by itself*'
            $row.AlsoStarts | Should -BeLike 'The release pipeline Contoso Release (ID 5) creates releases on a schedule (every day 23:00 UTC)*'
        }

        It 'warns about a production environment with <Case>: nobody has to approve' -ForEach @(
            @{ Case = 'a disabled approval'; Check = @{ type = @{ name = 'Approval' }; isDisabled = $true } }
            @{ Case = 'only a lock'; Check = @{ type = @{ name = 'ExclusiveLock' } } }
        ) {
            $global:AdoChangeTest.ReleaseDefinition.triggers = @()
            $global:AdoChangeTest.Checks = @($Check)
            (& $preview $runJson).Warning | Should -BeLike 'PRODUCTION: environment Contoso-PROD has no approval that is on (checks: *): a stage that deploys to it can start by itself*'
        }

        It 'recognizes production at the end of a long name' {
            $long = 'Deploy the finance and operations package with all models of this customer to the environment PROD'
            $global:AdoChangeTest.ReleaseDefinition.environments[1].name = $long
            (& $preview $releaseJson).Production | Should -Be "yes, by name: stage $long of Contoso Release (ID 5)"
        }

        It 'shows each parameter on its own line, and names the ones that keep a default value' {
            $row = & $preview '{"operation":"pipelineRun","pipeline":12,"parameters":{"configuration":"Release; deployToUat = false"}}'
            $row.Details -split "`n" | Should -Contain 'Parameters: configuration = Release; deployToUat = false'
            $row.Details | Should -BeLike "*Parameters that aren't given keep their default value, which isn't read: deployToUat*"
            $row = & $preview '{"operation":"pipelineRun","pipeline":12,"parameters":{"configuration":"Release","deployToUat":"true"}}'
            ($row.Details -split "`n" | ForEach-Object Trim) | Should -Contain 'deployToUat = true'
            $row.Details | Should -Not -BeLike "*aren't given*"
        }

        It 'shows and sends a parameter named count, also when it is empty' {
            $global:AdoChangeTest.Runs[0].templateParameters = @{ count = '1'; keys = 'x'; deployToUat = 'true' }
            $row = & $preview '{"operation":"pipelineRun","pipeline":12,"parameters":{"count":"","keys":"a"}}'
            $row.Status | Should -Be 'preview' -Because $row.Note
            $row.Details | Should -BeLike '*Parameters: count = *keys = a*'
            (& $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoPipelineRun').Status | Should -Be 'done'
            $global:AdoChangeTest.Written[0].Body | Should -BeLike '*"templateParameters":{"count":"","keys":"a"}*'
        }

        It 'starts the run once on the exact commit, and reads it back' {
            $hash = (& $preview $runJson).Draft
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPipelineRun'
            $row.Status | Should -Be 'done' -Because $row.Note
            $row.Id | Should -Be '900'
            $row.Url | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_build/results?buildId=900'
            $row.Verified | Should -Be 'yes; the run is notStarted'
            $global:AdoChangeTest.Written.Count | Should -Be 1
            $global:AdoChangeTest.Written[0].Uri | Should -BeLike '*/_apis/pipelines/12/runs?api-version=7.1'
            $global:AdoChangeTest.Written[0].Body | Should -Be ('{"resources":{"repositories":{"self":{"refName":"refs/heads/main","version":"' + $main + '"}}},"templateParameters":{"deployToUat":"false"},"stagesToSkip":["Deploy_UAT"]}')
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPipelineRun').Status | Should -Be 'draft-error'
            $global:AdoChangeTest.Written.Count | Should -Be 1
        }

        It 'starts a classic build with the request for builds' {
            $row = & $preview '{"operation":"pipelineRun","pipeline":13,"branch":"release/1"}'
            $row.Target | Should -BeLike 'Contoso-Classic (ID 13), classic build pipeline*'
            $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoPipelineRun'
            $done.Status | Should -Be 'done' -Because $done.Note
            $done.Verified | Should -BeLike 'yes*'
            $global:AdoChangeTest.Written[0].Uri | Should -BeLike '*/_apis/build/builds?api-version=7.1'
            $global:AdoChangeTest.Written[0].Body | Should -Be ('{"definition":{"id":13},"sourceBranch":"refs/heads/release/1","sourceVersion":"' + ('c' * 40) + '"}')
        }

        It 'stops a preview when <Case>' -ForEach @(
            @{ Case = 'the pipeline has no such parameter'; Json = '{"operation":"pipelineRun","pipeline":12,"parameters":{"deployToProd":"true"}}'; Text = "*no parameter 'deployToProd'. Its newest run has: configuration, deployToUat*" }
            @{ Case = 'the pipeline has no such stage'; Json = '{"operation":"pipelineRun","pipeline":12,"stagesToSkip":["Deploy_QA"]}'; Text = "*'Deploy_QA' isn't a stage*Build, Deploy_UAT, Deploy_PROD*" }
            @{ Case = 'the code is in TFVC'; Json = '{"operation":"pipelineRun","pipeline":14}'; Text = "*'TfsVersionControl'*only for an Azure Repos Git repository*" }
            @{ Case = 'the pipeline is disabled'; Json = '{"operation":"pipelineRun","pipeline":15}'; Text = '*is disabled*' }
            @{ Case = 'a classic build gets parameters'; Json = '{"operation":"pipelineRun","pipeline":13,"parameters":{"a":"b"}}'; Text = '*classic build pipeline: it has no parameters*' }
            @{ Case = 'the branch does not exist'; Json = '{"operation":"pipelineRun","pipeline":12,"branch":"hotfix"}'; Text = "*branch 'hotfix' was not found*" }
            @{ Case = 'the pipeline does not exist'; Json = '{"operation":"pipelineRun","pipeline":99}'; Text = '*not found*' }
        ) {
            $row = & $preview $Json
            $row.Status | Should -BeIn 'config-error', 'not-found'
            $row.Note | Should -BeLike $Text
            $row.Note | Should -BeLike '*Nothing was*'
            Test-Path -LiteralPath $draftFolder | Should -BeFalse
        }

        It 'stops with <Status> when <Case> after the preview' -ForEach @(
            @{ Case = 'the branch got a new commit'; Status = 'state-changed'; Change = { $global:AdoChangeTest.Branches['main'] = 'e' * 40 }; Text = '*branch*' }
            @{ Case = 'the production stage lost its approval'; Status = 'state-changed'; Change = { $global:AdoChangeTest.ReleaseDefinition.environments[1].preDeployApprovals = @{ approvals = @(@{ isAutomated = $true }) } }; Text = '*deployment*'; Approval = $true }
            @{ Case = 'the pipeline was changed'; Status = 'state-changed'; Change = { $global:AdoChangeTest.Definitions[12].revision = 5 }; Text = '*pipeline*revision 4*revision 5*' }
            @{ Case = 'what deploys can''t be read any more'; Status = 'state-changed'; Change = { $global:AdoChangeTest.Fail['/release/definitions'] = 403 }; Text = '*deployment*' }
            @{ Case = 'another run of this branch started'; Status = 'duplicate'; Change = { $global:AdoChangeTest.Runs.Add(@{ id = 801; status = 'inProgress'; sourceBranch = 'refs/heads/main'; definition = @{ id = 12 } }) }; Text = "*duplicates: 'none' -> '801'*" }
        ) {
            if ($_['Approval']) { $global:AdoChangeTest.ReleaseDefinition.environments[1].preDeployApprovals = @{ approvals = @(@{ isAutomated = $false; approver = @{ displayName = 'Ana Bowman' } }) } }
            $hash = (& $preview $runJson).Draft
            . $Change
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPipelineRun'
            $row.Status | Should -Be $Status
            $row.Note | Should -BeLike $Text
            $row.Note | Should -BeLike '*Nothing was sent*'
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'reports unknown after no answer in time, and says how to check' {
            $hash = (& $preview $runJson).Draft
            $global:AdoChangeTest.WriteStatus = 0
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPipelineRun'
            $row.Status | Should -Be 'unknown'
            $row.Note | Should -BeLike "*(no answer)*It may have been written. Don't send it again*Get-AdoPipeline.ps1 -Builds first."
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoPipelineRun').Status | Should -Be 'draft-error'
            $global:AdoChangeTest.Written.Count | Should -Be 1
        }
    }

    Context 'A classic release' {
        It 'shows the exact build, the stages with their approvals, and the production stage in the first line' {
            $row = & $preview $releaseJson
            $row.Warning | Should -BeLike 'PRODUCTION: stage PROD of Contoso Release (ID 5) starts by itself (after stage UAT succeeded; approvals before: automatic; after: automatic).'
            $row.Target | Should -Be 'A new release of the release pipeline Contoso Release (ID 5)'
            $row.Details | Should -BeLike "Build: 20261228.1 (ID 800) of Contoso-CI (ID 12), result succeeded, finished 2026-12-28T10:00:00Z*Branch and commit of the build: refs/heads/main at $main*Artifact of the release pipeline that gets this build: _Contoso-CI*Other artifacts, which take their default version: none*Releases of this build: none"
            $row.Deploys | Should -BeLike '*Stage UAT (ID 1)*starts: after the release is created*Stage PROD (ID 2)*starts: after stage UAT succeeded*approvals before: automatic*'
            $row.Production | Should -Be 'yes, by name: stage PROD of Contoso Release (ID 5)'
            $row.AlsoStarts | Should -Be 'Stages that start by themselves when the release is created or when another stage succeeds: UAT, PROD.'
            # This release takes the exact build, so what an automatic release would take must not be here.
            $row.Deploys | Should -Not -BeLike '*latest build of any branch*'
            $row.Text | Should -Be 'For UAT'
            $row.Duplicates | Should -Be 'none'
            $row.ExecuteWord | Should -Be 'AdoReleaseCreate'
        }

        It 'names the other artifacts, which take their default version' {
            $global:AdoChangeTest.ReleaseDefinition.artifacts += @{ alias = '_Scripts'; type = 'Git'; definitionReference = @{ definition = @{ id = 'x'; name = 'Contoso-Scripts' }; defaultVersionType = @{ id = 'latestFromBranchType'; name = 'Latest from the default branch' } } }
            (& $preview $releaseJson).Details | Should -BeLike '*Other artifacts, which take their default version: _Scripts: Git Contoso-Scripts, default version Latest from the default branch*'
        }

        It 'creates the release once from that build, and reads it back with the state of its stages' {
            $hash = (& $preview $releaseJson).Draft
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoReleaseCreate'
            $row.Status | Should -Be 'done' -Because $row.Note
            $row.Id | Should -Be '70'
            $row.Url | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_releaseProgress?releaseId=70'
            $row.Verified | Should -Be 'yes; stages now: UAT inProgress, PROD notStarted'
            $global:AdoChangeTest.Written.Count | Should -Be 1
            $global:AdoChangeTest.Written[0].Uri | Should -Be 'https://vsrm.dev.azure.com/contoso/D365%20Implementation/_apis/release/releases?api-version=7.1'
            $global:AdoChangeTest.Written[0].Body | Should -Be '{"definitionId":5,"description":"For UAT","artifacts":[{"alias":"_Contoso-CI","instanceReference":{"id":"800","name":"20261228.1"}}],"isDraft":false,"reason":"manual"}'
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoReleaseCreate').Status | Should -Be 'draft-error'
            $global:AdoChangeTest.Written.Count | Should -Be 1
        }

        It 'finds a release of this build that has no deployment yet, for example after a lost answer' {
            $global:AdoChangeTest.ReleaseList.Add(@{ id = 69; name = 'Release-69'; artifacts = @(@{ definitionReference = @{ version = @{ id = '800'; name = '20261228.1' } } }) })
            $global:AdoChangeTest.ReleaseList.Add(@{ id = 68; name = 'Release-68'; artifacts = @(@{ definitionReference = @{ version = @{ id = '799'; name = '20261227.1' } } }) })
            $row = & $preview $releaseJson
            $row.Duplicates | Should -Be 'Release-69 (ID 69)'
            $row.Note | Should -BeLike '*Duplicates is not empty*'
        }

        It 'stops in the preview, before the question, when the write would refuse a value' {
            $global:AdoChangeTest.Builds[800].buildNumber = 'data-vss-mention'
            $row = & $preview $releaseJson
            $row.Status | Should -Be 'config-error'
            $row.Note | Should -BeLike '*BuildNumber*Nothing was sent*'
            Test-Path -LiteralPath $draftFolder | Should -BeFalse
        }

        It 'stops a preview when <Case>' -ForEach @(
            @{ Case = 'the build failed'; Change = { $global:AdoChangeTest.Builds[800].result = 'failed' }; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":800}'; Text = "*result 'failed'*only from a finished build that succeeded*" }
            @{ Case = 'the build still runs'; Change = { $global:AdoChangeTest.Builds[800].status = 'inProgress' }; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":800}'; Text = '*is inProgress*' }
            @{ Case = 'the build is of another pipeline'; Change = { $global:AdoChangeTest.Builds[810] = @{ id = 810; buildNumber = '1'; status = 'completed'; result = 'succeeded'; definition = @{ id = 13; name = 'Contoso-Classic' } } }; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":810}'; Text = "*doesn't take builds of Contoso-Classic (ID 13) exactly once. It takes: _Contoso-CI: Build Contoso-CI*" }
            @{ Case = 'the build does not exist'; Change = { }; Json = '{"operation":"releaseCreate","releaseDefinition":5,"build":999}'; Text = '*not found*' }
            @{ Case = 'the release pipeline does not exist'; Change = { }; Json = '{"operation":"releaseCreate","releaseDefinition":6,"build":800}'; Text = '*not found*' }
        ) {
            . $Change
            $row = & $preview $Json
            $row.Status | Should -BeIn 'config-error', 'not-found'
            $row.Note | Should -BeLike $Text
            Test-Path -LiteralPath $draftFolder | Should -BeFalse
        }

        It 'stops with <Status> when <Case> after the preview' -ForEach @(
            @{ Case = 'the release pipeline was changed'; Status = 'state-changed'; Change = { $global:AdoChangeTest.ReleaseDefinition.revision = 8 }; Text = '*revision 7*revision 8*' }
            @{ Case = 'a stage became automatic'; Status = 'state-changed'; Change = { $global:AdoChangeTest.ReleaseDefinition.environments[1].conditions = @(@{ conditionType = 'event'; name = 'ReleaseStarted'; value = '' }) }; Text = '*deployment*' }
            @{ Case = 'a release of this build appeared'; Status = 'duplicate'; Change = { $global:AdoChangeTest.ReleaseList.Add(@{ id = 69; name = 'Release-69'; artifacts = @(@{ definitionReference = @{ version = @{ id = '800'; name = '20261228.1' } } }) }) }; Text = "*earlier attempt*'none' -> 'Release-69 (ID 69)'*" }
        ) {
            $hash = (& $preview $releaseJson).Draft
            . $Change
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoReleaseCreate'
            $row.Status | Should -Be $Status
            $row.Note | Should -BeLike $Text
            $global:AdoChangeTest.Written.Count | Should -Be 0
        }

        It 'reports rejected for HTTP 400, and unknown for a server error' {
            $hash = (& $preview $releaseJson).Draft
            $global:AdoChangeTest.WriteStatus = 400
            (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoReleaseCreate').Status | Should -Be 'rejected'
            $hash = (& $preview $releaseJson).Draft
            $global:AdoChangeTest.WriteStatus = 500
            $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoReleaseCreate'
            $row.Status | Should -Be 'unknown'
            $row.Note | Should -BeLike '*make a new preview of the same draft file first*Duplicates lists every release of this build*'
            $global:AdoChangeTest.Written.Count | Should -Be 2
        }
    }
}

Describe 'The optional permission rules for changes' {
    It 'match every execute command, and no preview' {
        $rules = (Get-Content -LiteralPath (Join-Path $repository 'templates' 'permission-rules.json') -Raw | ConvertFrom-Json).permissions
        foreach ($tool in 'PowerShell', 'Bash') {
            $patterns = @($rules.ask | Where-Object { $_.StartsWith("$tool(") } | ForEach-Object { $_.Substring($tool.Length + 1).TrimEnd(')') })
            foreach ($script in 'Invoke-AdoChange.ps1', 'Invoke-AdoWorkItemWrite.ps1') {
                $target = Join-Path $scriptsFolder $script
                foreach ($word in 'AdoPullRequestCreate', 'AdoPullRequestUpdate', 'AdoPipelineRun', 'AdoReleaseCreate', 'AdoWorkItemWrite') {
                    $command = "& '$target' -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '$('0' * 64)' -Execute '$word'"
                    @($patterns | Where-Object { $command -clike $_ }).Count | Should -BeGreaterThan 0 -Because $command
                }
                $command = "& '$target' -ProjectFolder 'C:\CodeRepo\Contoso' -DraftFile 'C:\Temp\draft.json'"
                @($patterns | Where-Object { $command -clike $_ }).Count | Should -Be 0 -Because $command
            }
        }
    }
}
