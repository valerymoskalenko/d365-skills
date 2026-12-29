#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service. Drafts are saved only under TestDrive.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a script, which has its own script scope')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $repository = Split-Path -Path $PSScriptRoot -Parent
    $scriptsFolder = Join-Path $repository 'scripts'
    foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoDraft') {
        Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force
    }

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

    function New-TestAnswer {
        param([int]$StatusCode = 200, [string]$ContentType = 'application/json; charset=utf-8', [string]$Content = '{}')
        return [pscustomobject]@{ StatusCode = $StatusCode; Headers = @{ 'Content-Type' = @($ContentType) }; Content = $Content }
    }

    $createJson = '{"operation":"create","type":"task","title":"Check posting","description":"Line 1\r\n\r\n- <b>item</b> for #12",' +
    '"parent":120,"tags":["Finance","finance","Release 2"]}'
    $commentJson = '{"operation":"comment","workItem":121,"text":"Done & checked <here>"}'
    $stateJson = '{"operation":"state","workItem":121,"state":"closed"}'
}

Describe 'Draft files' {
    It 'reads a new work item: type, title, Markdown text with Unix line ends, parent, tags without repeats' {
        $draft = Read-AdoDraftInput -Path (New-DraftFile -Json $createJson)
        $draft.Operation | Should -Be 'create'
        $draft.Type | Should -Be 'task'
        $draft.Description | Should -Be "Line 1`n`n- <b>item</b> for #12"
        $draft.Parent | Should -Be 120
        $draft.Tags | Should -Be @('Finance', 'Release 2')
    }

    It 'reads a comment, and keeps a title that looks like a date as text' {
        (Read-AdoDraftInput -Path (New-DraftFile -Json $commentJson)).WorkItem | Should -Be 121
        $draft = Read-AdoDraftInput -Path (New-DraftFile -Json '{"operation":"create","type":"Task","title":"2026-12-03T10:00:00"}')
        $draft.Title | Should -BeOfType [string]
        $draft.Title | Should -Be '2026-12-03T10:00:00'
    }

    It 'reads a change of state' {
        $draft = Read-AdoDraftInput -Path (New-DraftFile -Json $stateJson)
        $draft.Operation | Should -Be 'state'
        $draft.WorkItem | Should -Be 121
        $draft.State | Should -Be 'closed'
    }
    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a property that is not written'; Json = '{"operation":"create","type":"Task","title":"A","assignedTo":"x"}'; Text = '*assignedTo*' }
        @{ Case = 'a property used twice'; Json = '{"operation":"create","type":"Task","title":"A","title":"B"}'; Text = '*twice*' }
        @{ Case = 'a mention'; Json = '{"operation":"comment","workItem":1,"text":"Hi @<00000000-0000-0000-0000-000000000001>"}'; Text = '*mention*' }
        @{ Case = 'an HTML mention'; Json = '{"operation":"comment","workItem":1,"text":"<a data-vss-mention=\"x\">"}'; Text = '*mention*' }
        @{ Case = 'text that reverses itself'; Json = "{`"operation`":`"comment`",`"workItem`":1,`"text`":`"ok \u202E kO`"}"; Text = '*invisible*' }
        @{ Case = 'a control character'; Json = '{"operation":"comment","workItem":1,"text":"a\u0007b"}'; Text = '*control*' }
        @{ Case = 'a title on two lines'; Json = '{"operation":"create","type":"Task","title":"A\nB"}'; Text = '*one line*' }
        @{ Case = 'a long title'; Json = "{`"operation`":`"create`",`"type`":`"Task`",`"title`":`"$('a' * 256)`"}"; Text = '*limit is 255*' }
        @{ Case = 'a tag with a semicolon'; Json = '{"operation":"create","type":"Task","title":"A","tags":["a;b"]}'; Text = "*';'*" }
        @{ Case = '11 tags'; Json = ([ordered]@{ operation = 'create'; type = 'Task'; title = 'A'; tags = @(1..11 | ForEach-Object { "t$_" }) } | ConvertTo-Json -Compress); Text = '*up to 10*' }
        @{ Case = 'parent 0'; Json = '{"operation":"create","type":"Task","title":"A","parent":0}'; Text = '*number*' }
        @{ Case = 'a parent as text'; Json = '{"operation":"create","type":"Task","title":"A","parent":"12"}'; Text = '*number*' }
        @{ Case = 'a parent that is not whole'; Json = '{"operation":"create","type":"Task","title":"A","parent":1.5}'; Text = '*whole*' }
        @{ Case = 'another operation'; Json = '{"operation":"update","workItem":1}'; Text = "*'create', 'comment' or 'state'*" }
        @{ Case = 'an empty comment'; Json = '{"operation":"comment","workItem":1,"text":"  "}'; Text = '*empty*' }
        @{ Case = 'a type with other characters'; Json = '{"operation":"create","type":"Task?x=1","title":"A"}'; Text = '*type*' }
        @{ Case = 'a list instead of an object'; Json = '[1]'; Text = '*one JSON object*' }
        @{ Case = 'a state with other characters'; Json = '{"operation":"state","workItem":1,"state":"Closed; x"}'; Text = '*name of a state*' }
        @{ Case = 'a change of state with text'; Json = '{"operation":"state","workItem":1,"state":"Closed","text":"x"}'; Text = '*text*' }
        @{ Case = 'a change of state without a state'; Json = '{"operation":"state","workItem":1}'; Text = '*state*' }
        @{ Case = 'text that is not JSON'; Json = 'title: A'; Text = '*not valid JSON*' }
    ) {
        $path = New-DraftFile -Json $Json
        { Read-AdoDraftInput -Path $path } | Should -Throw -ExpectedMessage $Text
        try { Read-AdoDraftInput -Path $path } catch { $_.Exception.Message | Should -BeLike '*Nothing was sent*' }
    }

    Context 'Saved drafts' {
        BeforeEach {
            $folder = Join-Path $TestDrive "drafts-$([guid]::NewGuid().ToString('N'))"
            $content = Read-AdoDraftInput -Path (New-DraftFile -Json $createJson)
            $save = @{
                Content = $content; Organization = 'contoso'; Project = 'D365 Implementation'; Account = 'consultant@partner.example'
                ProjectFolder = 'C:\CodeRepo\Contoso'; ParentTitle = 'User Story 120: Posting'; Duplicates = @(7, 5); Folder = $folder
            }
        }

        It 'names the file with the SHA-256 hash of its content, and reads it back' {
            $hash = Save-AdoDraft @save
            $hash | Should -Match '\A[0-9a-f]{64}\z'
            (Get-FileHash -LiteralPath (Join-Path $folder "$hash.json") -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $hash
            $draft = Read-AdoDraft -Hash $hash -Folder $folder
            $draft.Title | Should -Be 'Check posting'
            $draft.Account | Should -Be 'consultant@partner.example'
            $draft.ParentTitle | Should -Be 'User Story 120: Posting'
            $draft.Duplicates | Should -Be @(5, 7)
            $draft.WorkItem | Should -Be 0
        }

        It 'gives another hash when the target changes, not only the text' {
            $first = Save-AdoDraft @save
            $save.Project = 'Other'
            Save-AdoDraft @save | Should -Not -Be $first
        }

        It 'refuses a draft that was changed after the preview' {
            $hash = Save-AdoDraft @save
            $path = Join-Path $folder "$hash.json"
            [IO.File]::WriteAllText($path, (Get-Content -LiteralPath $path -Raw).Replace('Check posting', 'Delete all'))
            { Read-AdoDraft -Hash $hash -Folder $folder } | Should -Throw '*changed after the preview*'
        }

        It 'refuses a hand-made draft with a matching name but fields of the other operation' {
            $hash = Save-AdoDraft @save
            $text = (Get-Content -LiteralPath (Join-Path $folder "$hash.json") -Raw).Replace('"operation": "create"', '"operation": "comment"').
            Replace('"workItem": null', '"workItem": 5').Replace('"text": ""', '"text": "hi"')
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($text)
            $madeUp = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            [IO.File]::WriteAllBytes((Join-Path $folder "$madeUp.json"), $bytes)
            { Read-AdoDraft -Hash $madeUp -Folder $folder } | Should -Throw "*doesn't use*"
        }

        It 'is sent only once: after Lock-AdoDraft, it is gone and the time is known' {
            $hash = Save-AdoDraft @save
            Get-AdoDraftSentTime -Hash $hash -Folder $folder | Should -BeNullOrEmpty
            # A rename keeps the time of the file, which is when the preview saved it.
            (Get-Item -LiteralPath (Join-Path $folder "$hash.json")).LastWriteTime = [datetime]::new(2020, 1, 1)
            $sentPath = Lock-AdoDraft -Hash $hash -Folder $folder
            $sentPath | Should -BeLike "*$hash.*.sent"
            { Read-AdoDraft -Hash $hash -Folder $folder } | Should -Throw '*already sent*'
            $sent = Get-AdoDraftSentTime -Hash $hash -Folder $folder
            $sent | Should -BeOfType [datetime]
            ((Get-Date) - $sent).TotalMinutes | Should -BeLessThan 5
        }

        It 'lets only one of several senders mark a draft as sent, also when they start in the same moment' {
            $modules = (Get-Module D365Skills, AdoDraft).Path
            $hashes = foreach ($number in 1..60) { $save.Content.Title = "Check posting $number"; Save-AdoDraft @save }
            $barrier = [Threading.Barrier]::new(8)
            $wins = 1..8 | ForEach-Object -ThrottleLimit 8 -Parallel {
                Import-Module $using:modules
                $using:hashes | ForEach-Object {
                    $hash = $_
                    $null = ($using:barrier).SignalAndWait(60000)
                    try { $null = Lock-AdoDraft -Hash $hash -Folder $using:folder; $hash } catch { Write-Verbose 'Another sender was first.' }
                }
            }
            $barrier.Dispose()
            @($wins).Count | Should -Be 60
            @($wins | Select-Object -Unique).Count | Should -Be 60
            Get-ChildItem -LiteralPath $folder | Where-Object Extension -NE '.sent' | Should -BeNullOrEmpty
        }

        It 'refuses a hand-made draft with a matching name but <Case>' -ForEach @(
            @{ Case = 'a parent that is text'; Json = 'create'; Find = '"parent": 120'; Replace = '"parent": "500"'; Text = '*number*' }
            @{ Case = 'no work item for a comment'; Json = 'comment'; Find = '"workItem": 121'; Replace = '"workItem": null'; Text = "*'workItem' is missing*" }
            @{ Case = 'no current state for a change of state'; Json = 'state'; Find = '"fromState": "New"'; Replace = '"fromState": ""'; Text = '*current state*missing*' }
        ) {
            $save.Content = Read-AdoDraftInput -Path (New-DraftFile -Json @{ create = $createJson; comment = $commentJson; state = $stateJson }[$Json])
            if ($Json -ne 'create') { $save.ParentTitle = ''; $save.Duplicates = @(); $save.WorkItemTitle = 'Task 121: Task one' }
            if ($Json -eq 'state') { $save.FromState = 'New' }
            $hash = Save-AdoDraft @save
            (Read-AdoDraft -Hash $hash -Folder $folder).Hash | Should -Be $hash
            $original = Get-Content -LiteralPath (Join-Path $folder "$hash.json") -Raw
            $original.Contains($Find) | Should -BeTrue
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($original.Replace($Find, $Replace))
            $madeUp = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            [IO.File]::WriteAllBytes((Join-Path $folder "$madeUp.json"), $bytes)
            { Read-AdoDraft -Hash $madeUp -Folder $folder } | Should -Throw $Text
        }

        It 'uses a folder in the local application data of this user' {
            Get-AdoDraftFolder | Should -Be (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'd365-skills' 'ado-drafts')
        }
    }
}

Describe 'Invoke-AdoWorkItemWrite' {
    BeforeEach {
        InModuleScope D365Skills {
            $script:AdoSessions['test-session'] = @{
                Token = 'made-up'; BaseUrl = 'https://dev.azure.com/contoso/D365%20Implementation/_apis/'
                Project = 'D365 Implementation'; OrganizationApiUrl = 'https://dev.azure.com/contoso/_apis/'
            }
        }
        $session = [pscustomobject]@{ Id = 'test-session' }
        $script:answer = { New-TestAnswer -Content '{"id":321}' }
        $script:sent = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName D365Skills Send-AdoWriteRequest {
            $script:sent.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Body = $Body; ContentType = $ContentType })
            & $script:answer
        }
        $create = @{
            Session = $session; Type = 'User Story'; Title = 'Check posting'; Description = "Line <1>`n`nSee #12"
            Tags = @('Finance', 'Release 2'); Parent = 120; Execute = 'AdoWorkItemWrite'
        }
    }

    It 'creates a work item with one request and only the fixed fields' {
        $result = Invoke-AdoWorkItemWrite @create
        $result.Outcome | Should -Be 'accepted'
        $result.Id | Should -Be 321
        $script:sent.Count | Should -Be 1
        $script:sent[0].Uri | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_apis/wit/workitems/$User%20Story?api-version=7.1'
        $script:sent[0].ContentType | Should -Be 'application/json-patch+json'
        $operations = $script:sent[0].Body | ConvertFrom-Json
        $operations.path | Should -Be @('/fields/System.Title', '/fields/System.Description',
            '/multilineFieldsFormat/System.Description', '/fields/System.Tags', '/relations/-')
        $operations[1].value | Should -Be "Line &lt;1&gt;`n`nSee \#12"
        $operations[2].value | Should -Be 'Markdown'
        $operations[3].value | Should -Be 'Finance; Release 2'
        $operations[4].value.rel | Should -Be 'System.LinkTypes.Hierarchy-Reverse'
        $operations[4].value.url | Should -Be 'https://dev.azure.com/contoso/_apis/wit/workItems/120'
        $script:sent[0].Uri | Should -Not -Match 'bypassRules|suppressNotifications|validateOnly'
    }

    It 'adds validateOnly for a check, and sends plain HTML when asked' {
        $null = Invoke-AdoWorkItemWrite @create -ValidateOnly -DescriptionFormat Html
        $script:sent[0].Uri | Should -BeLike '*?api-version=7.1&validateOnly=true'
        $operations = $script:sent[0].Body | ConvertFrom-Json
        $operations[1].value | Should -Be '<p>Line &lt;1&gt;</p><p>See #12</p>'
        $operations.path | Should -Not -Contain '/multilineFieldsFormat/System.Description'
    }

    It 'adds a Markdown comment with the characters & and angle brackets encoded' {
        $result = Invoke-AdoWorkItemWrite -Session $session -WorkItemId 121 -Text 'Done & <ok> for #5' -Execute 'AdoWorkItemWrite'
        $result.Outcome | Should -Be 'accepted'
        $script:sent[0].Uri | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_apis/wit/workItems/121/comments?format=markdown&api-version=7.1-preview.4'
        $script:sent[0].ContentType | Should -Be 'application/json'
        ($script:sent[0].Body | ConvertFrom-Json).text | Should -Be 'Done &amp; &lt;ok&gt; for \#5'
    }

    It 'reports <Outcome> for <Case>, and sends it only once' -ForEach @(
        @{ Case = 'HTTP 400'; Outcome = 'rejected'; Answer = { New-TestAnswer -StatusCode 400 -Content '{"message":"TF401320: Rule error"}' } }
        @{ Case = 'HTTP 403'; Outcome = 'rejected'; Answer = { New-TestAnswer -StatusCode 403 } }
        @{ Case = 'no answer'; Outcome = 'unknown'; Answer = { $null } }
        @{ Case = 'HTTP 500'; Outcome = 'unknown'; Answer = { New-TestAnswer -StatusCode 500 } }
        @{ Case = 'HTTP 408'; Outcome = 'unknown'; Answer = { New-TestAnswer -StatusCode 408 } }
        @{ Case = 'a redirect'; Outcome = 'unknown'; Answer = { New-TestAnswer -StatusCode 302 } }
        @{ Case = 'HTTP 203'; Outcome = 'unknown'; Answer = { New-TestAnswer -StatusCode 203 -ContentType 'text/html' } }
        @{ Case = 'a sign-in page'; Outcome = 'unknown'; Answer = { New-TestAnswer -ContentType 'text/html' -Content '<html>' } }
    ) {
        $script:answer = $Answer
        $result = Invoke-AdoWorkItemWrite @create
        $result.Outcome | Should -Be $Outcome
        $script:sent.Count | Should -Be 1
        if ($Case -eq 'HTTP 400') { $result.Message | Should -Be 'TF401320: Rule error' }
    }

    It 'changes the state with one PATCH that tests the revision, and adds validateOnly for a check' {
        Mock -ModuleName D365Skills Send-AdoWriteRequest {
            $script:sent.Add([pscustomobject]@{ Uri = $Uri.AbsoluteUri; Body = $Body; ContentType = $ContentType; Method = $Method })
            & $script:answer
        }
        $change = @{ Session = $session; WorkItemId = 121; State = 'In Progress'; Revision = 7; Execute = 'AdoWorkItemWrite' }
        $null = Invoke-AdoWorkItemWrite @change -ValidateOnly
        $result = Invoke-AdoWorkItemWrite @change
        $result.Outcome | Should -Be 'accepted'
        $script:sent.Count | Should -Be 2
        $script:sent[0].Uri | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_apis/wit/workitems/121?api-version=7.1&validateOnly=true'
        $script:sent[1].Uri | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_apis/wit/workitems/121?api-version=7.1'
        $script:sent[1].Method | Should -Be 'PATCH'
        $script:sent[1].ContentType | Should -Be 'application/json-patch+json'
        $operations = $script:sent[1].Body | ConvertFrom-Json
        $operations.op | Should -Be @('test', 'add')
        $operations.path | Should -Be @('/rev', '/fields/System.State')
        $operations[0].value | Should -Be 7
        $operations[1].value | Should -Be 'In Progress'
        { Invoke-AdoWorkItemWrite -Session $session -WorkItemId 121 -State 'Closed; x' -Revision 7 -Execute 'AdoWorkItemWrite' } | Should -Throw
        $script:sent.Count | Should -Be 2
    }
    It 'sends nothing without the exact -Execute value, with a mention, or with -WhatIf' {
        { Invoke-AdoWorkItemWrite @create -Execute 'adoworkitemwrite' } | Should -Throw
        $create.Title = 'Ask @<00000000-0000-0000-0000-000000000001>'
        { Invoke-AdoWorkItemWrite @create } | Should -Throw '*mention*'
        $create.Title = 'Check posting'
        Invoke-AdoWorkItemWrite @create -WhatIf | Should -BeNullOrEmpty
        $script:sent.Count | Should -Be 0
    }
}

Describe 'Send-AdoWriteRequest' {
    BeforeEach { $script:sent = [System.Collections.Generic.List[object]]::new() }

    It 'sends one POST without cookies, redirects or retries, and reports a failure as no answer' {
        Mock -ModuleName D365Skills Invoke-WebRequest {
            $script:sent.Add([pscustomobject]@{ Method = "$Method"; Redirects = $MaximumRedirection; Retries = $MaximumRetryCount; Session = $WebSession })
            throw [TimeoutException]::new('made-up')
        }
        $answer = InModuleScope D365Skills {
            Send-AdoWriteRequest -Uri 'https://dev.azure.com/contoso/x/_apis/y' -Token 'made-up' -Body '[]' -ContentType 'application/json'
        }
        $answer | Should -BeNullOrEmpty
        $script:sent.Count | Should -Be 1
        $script:sent[0].Method | Should -Be 'POST'
        $script:sent[0].Redirects | Should -Be 0
        $script:sent[0].Retries | Should -Be 0
        $script:sent[0].Session | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-AdoWorkItemWrite.ps1' {
    # The script imports the modules again, which removes mocks. So these tests replace the import.
    # Commands.Tests.ps1 checks in a new process that the script loads every module that it needs.
    # The fake data is global: inside the script, $script: is the script's own scope.
    AfterEach { Remove-Variable -Name AdoWriteTest -Scope Global -ErrorAction Ignore }
    BeforeEach {
        foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoDraft') {
            Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force
        }
        Mock Import-Module { }
        $draftFolder = Join-Path $TestDrive "drafts-$([guid]::NewGuid().ToString('N'))"
        Mock Get-AdoDraftFolder { $draftFolder }
        $global:AdoWriteTest = @{
            Account = 'consultant@partner.example'
            Types = @(@{ name = 'Task'; states = @(@{ name = 'New'; category = 'Proposed' }, @{ name = 'Active'; category = 'InProgress' }, @{ name = 'Closed'; category = 'Completed' }, @{ name = 'Removed'; category = 'Removed' }) }, @{ name = 'User Story'; states = @(@{ name = 'New'; category = 'Proposed' }, @{ name = 'Active'; category = 'InProgress' }, @{ name = 'Closed'; category = 'Completed' }, @{ name = 'Removed'; category = 'Removed' }) }, @{ name = 'Old'; isDisabled = $true })
            Items = @{
                120 = @{ 'System.TeamProject' = 'D365 Implementation'; 'System.Title' = "Posting`u{202E}"; 'System.WorkItemType' = 'User Story'; 'System.State' = 'Active' }
                121 = @{ 'System.TeamProject' = 'D365 Implementation'; 'System.Title' = 'Task one'; 'System.WorkItemType' = 'Task'; 'System.State' = 'New' }
                130 = @{ 'System.TeamProject' = 'Other'; 'System.Title' = 'Other'; 'System.WorkItemType' = 'Task' }
            }
            Duplicates = @()
            Checks = [System.Collections.Generic.Queue[string]]::new()
            Written = [System.Collections.Generic.List[object]]::new()
            Outcome = 'accepted'
        }
        Mock -ModuleName AdoDraft New-AdoSession {
            [pscustomobject]@{ Id = 'x'; Project = 'D365 Implementation'; WebUrl = 'https://dev.azure.com/contoso/D365%20Implementation'; Account = $global:AdoWriteTest.Account }
        }
        Mock -ModuleName AdoDraft Remove-AdoSession { }
        Mock -ModuleName AdoDraft Invoke-AdoRead {
            if ($RelativeUrl.StartsWith('wit/workitemtypes?')) { return @{ value = $global:AdoWriteTest.Types } }
            if ($RelativeUrl.StartsWith('wit/wiql?')) { return @{ workItems = @($global:AdoWriteTest.Duplicates | ForEach-Object { @{ id = $_ } }) } }
            if ($RelativeUrl -match '^wit/workitems/(\d+)\?fields=') { return @{ fields = $global:AdoWriteTest.Items[[int]$Matches[1]]; rev = 7 } }
            if ($RelativeUrl -match '^wit/workitems/555\?api-version') {
                return @{ fields = @{ 'System.Title' = 'Check posting'; 'System.WorkItemType' = 'Task'; 'System.TeamProject' = 'D365 Implementation'
                        'System.Parent' = 120 }; multilineFieldsFormat = @{ 'System.Description' = 'markdown' } }
            }
            if ($RelativeUrl -match '^wit/workItems/121/comments/77\?') { return @{ workItemId = 121 } }
            throw "Unexpected request: $RelativeUrl"
        }
        Mock -ModuleName AdoDraft Invoke-AdoWorkItemWrite {
            $global:AdoWriteTest.Written.Add([pscustomobject]@{
                    ValidateOnly = [bool]$PesterBoundParameters['ValidateOnly']; Format = $PesterBoundParameters['DescriptionFormat']
                    WorkItemId = $PesterBoundParameters['WorkItemId']; State = $PesterBoundParameters['State']; Revision = $PesterBoundParameters['Revision']
                })
            if ($PesterBoundParameters['ValidateOnly']) {
                $outcome = $global:AdoWriteTest.Checks.Count -gt 0 ? $global:AdoWriteTest.Checks.Dequeue() : 'accepted'
                return [pscustomobject]@{ Outcome = $outcome; HttpStatus = '400'; Id = 0; Message = 'Made-up refusal.' }
            }
            $id = $PesterBoundParameters['State'] ? $PesterBoundParameters['WorkItemId'] : ($PesterBoundParameters['WorkItemId'] ? 77 : 555)
            if ($PesterBoundParameters['State'] -and $global:AdoWriteTest.Outcome -eq 'accepted') {
                $global:AdoWriteTest.Items[[int]$id].'System.State' = $PesterBoundParameters['State']
                $global:AdoWriteTest.Items[[int]$id].'System.Reason' = 'Made-up reason'
            }
            return [pscustomobject]@{ Outcome = $global:AdoWriteTest.Outcome; HttpStatus = '200'; Id = ($global:AdoWriteTest.Outcome -eq 'accepted' ? $id : 0); Message = '' }
        }
        $path = Join-Path $scriptsFolder 'Invoke-AdoWorkItemWrite.ps1'
        $projectFolder = New-TestProject
        $preview = {
            param([string]$Json = $createJson)
            & $path -ProjectFolder $projectFolder -DraftFile (New-DraftFile -Json $Json)
        }
    }

    It 'only reads in a preview, saves the draft and shows everything that would be written' {
        $row = & $preview
        $row.Status | Should -Be 'preview' -Because $row.Note
        $row.AdoProject | Should -Be 'contoso/D365 Implementation'
        $row.Account | Should -Be 'consultant@partner.example'
        $row.Type | Should -Be 'Task'
        $row.Parent | Should -Be 'User Story 120: Posting'
        $row.Tags | Should -Be 'Finance; Release 2'
        $row.Duplicates | Should -Be 'none'
        $row.Text | Should -Be "Line 1`n`n- <b>item</b> for #12"
        $row.Note | Should -BeLike 'Nothing was written*'
        Test-Path -LiteralPath (Join-Path $draftFolder "$($row.Draft).json") | Should -BeTrue
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }

    It 'shows work items with the same title in the preview' {
        $global:AdoWriteTest.Duplicates = @(9, 8)
        $row = & $preview
        $row.Duplicates | Should -Be '8, 9'
        $row.Note | Should -BeLike '*same title already exist*'
    }

    It 'stops a preview with <Status> when <Case>' -ForEach @(
        @{ Case = 'the type does not exist'; Status = 'config-error'; Json = '{"operation":"create","type":"Bug","title":"A"}'; Text = '*no work item type ''Bug''*Task, User Story*' }
        @{ Case = 'the type is turned off'; Status = 'config-error'; Json = '{"operation":"create","type":"Old","title":"A"}'; Text = '*no work item type*' }
        @{ Case = 'the parent is in another project'; Status = 'config-error'; Json = '{"operation":"create","type":"Task","title":"A","parent":130}'; Text = '*not in the Azure DevOps project*' }
        @{ Case = 'the draft is wrong'; Status = 'draft-error'; Json = '{"operation":"create","type":"Task"}'; Text = '*title*' }
        @{ Case = 'the Azure DevOps project is not in the folder'; Status = 'failed'; Json = '{"operation":"create","type":"Task","title":"A","adoProject":"fabrikam/Other"}'; Text = '*doesn''t belong*' }
    ) {
        $row = & $preview -Json $Json
        $row.Status | Should -Be $Status
        $row.Note | Should -BeLike $Text
        $row.Note | Should -BeLike '*Nothing was*'
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }

    It 'checks, then creates once, marks the draft as sent and reads the result back' {
        $hash = (& $preview).Draft
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'created' -Because $row.Note
        $row.Id | Should -Be '555'
        $row.Url | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_workitems/edit/555'
        $row.Verified | Should -Be 'yes'
        $row.Format | Should -BeLike 'Markdown (Azure DevOps shows: markdown)'
        @($global:AdoWriteTest.Written.ValidateOnly) | Should -Be @($true, $false)
        @($global:AdoWriteTest.Written.Format) | Should -Be @('Markdown', 'Markdown')
        Test-Path -LiteralPath (Join-Path $draftFolder "$hash.json") | Should -BeFalse
        $again = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $again.Status | Should -Be 'draft-error'
        $global:AdoWriteTest.Written.Count | Should -Be 2
    }

    It 'sends plain HTML when the check refuses Markdown, still with one write' {
        $global:AdoWriteTest.Checks.Enqueue('rejected')
        $hash = (& $preview).Draft
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'created'
        $row.Note | Should -BeLike 'Markdown was not accepted (Made-up refusal.)*'
        @($global:AdoWriteTest.Written.Format) | Should -Be @('Markdown', 'Html', 'Html')
        @($global:AdoWriteTest.Written | Where-Object { -not $_.ValidateOnly }).Count | Should -Be 1
    }

    It 'writes nothing and keeps the draft when the check refuses <Case>' -ForEach @(
        @{ Case = 'both formats'; Checks = @('rejected', 'rejected'); Status = 'rejected' }
        @{ Case = 'with no clear answer'; Checks = @('unknown'); Status = 'failed' }
    ) {
        foreach ($check in $Checks) { $global:AdoWriteTest.Checks.Enqueue($check) }
        $hash = (& $preview).Draft
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be $Status
        $row.Note | Should -BeLike '*nothing was written*'
        @($global:AdoWriteTest.Written | Where-Object { -not $_.ValidateOnly }).Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path $draftFolder "$hash.json") | Should -BeTrue
    }

    It 'writes nothing when <Case>' -ForEach @(
        @{ Case = 'a work item with the same title appeared'; Status = 'duplicate'; Change = { $global:AdoWriteTest.Duplicates = @(44) } }
        @{ Case = 'the project now uses another account'; Status = 'wrong-identity'; Change = { $global:AdoWriteTest.Account = 'other@contoso.com' } }
        @{ Case = 'the parent moved to another project'; Status = 'config-error'; Change = { $global:AdoWriteTest.Items[120].'System.TeamProject' = 'Other' } }
        @{ Case = 'the type was renamed'; Status = 'config-error'; Change = { $global:AdoWriteTest.Types = @(@{ name = 'Work' }) } }
    ) {
        $hash = (& $preview).Draft
        & $Change
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be $Status
        $row.Note | Should -BeLike '*Nothing was sent*'
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }

    It 'writes nothing when the title of the <Case> changed since the preview' -ForEach @(
        @{ Case = 'parent'; Json = $null; Id = 120 }
        @{ Case = 'work item'; Json = 'comment'; Id = 121 }
    ) {
        $hash = (& $preview -Json ($Json ? $commentJson : $createJson)).Draft
        $global:AdoWriteTest.Items[$Id].'System.Title' = 'Another item now'
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'state-changed'
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }

    It 'never reports "nothing was written" for an error after the request: <Case>' -ForEach @(
        @{ Case = 'closing the session fails'; Status = 'created'; Change = { Mock -ModuleName AdoDraft Remove-AdoSession { throw 'made-up close error' } } }
        @{ Case = 'the write function fails'; Status = 'unknown'; Change = {
                Mock -ModuleName AdoDraft Invoke-AdoWorkItemWrite -ParameterFilter { -not $PesterBoundParameters['ValidateOnly'] } { throw 'made-up error' }
            }
        }
    ) {
        $hash = (& $preview).Draft
        & $Change
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be $Status
        $row.Note | Should -Not -BeLike '*othing was*'
    }
    It 'previews a change of state with the state from the project, and changes it once' {
        $row = & $preview -Json $stateJson
        $row.Status | Should -Be 'preview' -Because $row.Note
        $row.WorkItem | Should -Be 'Task 121: Task one'
        $row.State | Should -Be 'New -> Closed'
        $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoWorkItemWrite'
        $done.Status | Should -Be 'changed' -Because $done.Note
        $done.Verified | Should -Be 'yes'
        $done.Note | Should -BeLike '*reason: Made-up reason*'
        @($global:AdoWriteTest.Written.ValidateOnly) | Should -Be @($true, $false)
        @($global:AdoWriteTest.Written.Revision) | Should -Be @(7, 7)
        @($global:AdoWriteTest.Written.State) | Should -Be @('Closed', 'Closed')
    }

    It 'refuses a change of state when <Case>' -ForEach @(
        @{ Case = 'the state does not exist'; Json = '{"operation":"state","workItem":121,"state":"Done"}'; Text = '*no state ''Done''*New, Active, Closed, Removed*' }
        @{ Case = 'the state removes the item'; Json = '{"operation":"state","workItem":121,"state":"Removed"}'; Text = '*removes the work item*' }
        @{ Case = 'the item is already in that state'; Json = '{"operation":"state","workItem":121,"state":"New"}'; Text = '*already in the state New*' }
        @{ Case = 'the item is in another project'; Json = '{"operation":"state","workItem":130,"state":"Closed"}'; Text = '*not in the Azure DevOps project*' }
    ) {
        $row = & $preview -Json $Json
        $row.Status | Should -Be 'config-error'
        $row.Note | Should -BeLike $Text
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }

    It 'works for a type with a space in its name' {
        $row = & $preview -Json '{"operation":"state","workItem":120,"state":"Closed"}'
        $row.State | Should -Be 'Active -> Closed'
    }

    It 'writes nothing when the state changed since the preview' {
        $hash = (& $preview -Json $stateJson).Draft
        $global:AdoWriteTest.Items[121].'System.State' = 'Active'
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'state-changed'
        $row.Note | Should -BeLike '*now in the state Active, not New*'
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }
    It 'writes nothing for a draft of another project folder, or with a different -Execute value' {
        $hash = (& $preview).Draft
        $row = & $path -ProjectFolder (New-TestProject) -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'config-error'
        { & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'adoworkitemwrite' } | Should -Throw
        $global:AdoWriteTest.Written.Count | Should -Be 0
    }

    It 'shows no clear answer as unknown, never says that nothing was written, and never sends it again' {
        $global:AdoWriteTest.Outcome = 'unknown'
        $hash = (& $preview).Draft
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'unknown'
        $row.Note | Should -BeLike '*may have been written*'
        $row.Note | Should -Not -BeLike '*othing was written*'
        (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite').Status | Should -Be 'draft-error'
        (& $preview).SentBefore | Should -BeLike 'Yes, on *'
    }

    It 'does not count a draft that Azure DevOps refused as sent before, and still never sends it again' {
        $global:AdoWriteTest.Outcome = 'rejected'
        $hash = (& $preview).Draft
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'rejected'
        $row.Note | Should -BeLike '*Nothing was written*'
        @(Get-ChildItem -LiteralPath $draftFolder -Filter "$hash.*.rejected").Count | Should -Be 1
        @(Get-ChildItem -LiteralPath $draftFolder -Filter "$hash.*.sent").Count | Should -Be 0
        (& $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite').Status | Should -Be 'draft-error'
        @($global:AdoWriteTest.Written | Where-Object { -not $_.ValidateOnly }).Count | Should -Be 1
        $again = & $preview
        $again.Draft | Should -Be $hash
        $again.SentBefore | Should -Be 'no'
    }

    It 'writes to a work item whose own title looks like a mention, because the title is only shown' {
        $global:AdoWriteTest.Items[121].'System.Title' = 'Email to @<customer>'
        $row = & $preview -Json $commentJson
        $row.Status | Should -Be 'preview' -Because $row.Note
        $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoWorkItemWrite'
        $done.Status | Should -Be 'commented' -Because $done.Note
    }

    It 'stops in the preview, and saves no draft, when the send would refuse the saved draft' {
        $global:AdoWriteTest.Items[121].'System.State' = "Won't Fix"
        $row = & $preview -Json $stateJson
        $row.Status | Should -Be 'draft-error'
        $row.Note | Should -BeLike '*current state*No draft was saved. Nothing was sent.'
        @(Get-ChildItem -LiteralPath $draftFolder -Filter '*.json' -ErrorAction Ignore).Count | Should -Be 0
    }

    It 'reads the newest work items with the same title, so that the preview and the send see the same ones' {
        $global:AdoWriteTestQuery = ''
        Mock -ModuleName AdoDraft Invoke-AdoRead -ParameterFilter { $RelativeUrl.StartsWith('wit/wiql?') } {
            $global:AdoWriteTestQuery = ($Body | ConvertFrom-Json).query
            @{ workItems = @() }
        }
        try {
            (& $preview).Status | Should -Be 'preview'
            $global:AdoWriteTestQuery | Should -BeLike "*``[System.Title``] = 'Check posting' ORDER BY ``[System.Id``] DESC"
        } finally { Remove-Variable -Name AdoWriteTestQuery -Scope Global -ErrorAction SilentlyContinue }
    }

    It 'saves the same project folder for a relative path, also when the two current folders differ' {
        # PowerShell and .NET each have a current folder. In a session that changed folder, they differ.
        $before = [Environment]::CurrentDirectory
        Push-Location -LiteralPath (Split-Path -Parent $projectFolder)
        try {
            [Environment]::CurrentDirectory = [IO.Path]::GetTempPath()
            $row = & $path -ProjectFolder (Join-Path '.' (Split-Path -Leaf $projectFolder)) -DraftFile (New-DraftFile -Json $createJson)
            $row.Status | Should -Be 'preview' -Because $row.Note
            $saved = Get-Content -LiteralPath (Join-Path $draftFolder "$($row.Draft).json") -Raw | ConvertFrom-Json
            $saved.projectFolder | Should -Be ([IO.Path]::GetFullPath($projectFolder))
        } finally {
            Pop-Location
            [Environment]::CurrentDirectory = $before
        }
    }

    It 'never shows "no work items with the same title" when the search has no result list' {
        Mock -ModuleName AdoDraft Invoke-AdoRead -ParameterFilter { $RelativeUrl.StartsWith('wit/wiql?') } { @{ message = 'made-up answer' } }
        $row = & $preview
        $row.Status | Should -Be 'failed'
        $row.Note | Should -BeLike '*no result list*'
        @(Get-ChildItem -LiteralPath $draftFolder -Filter '*.json' -ErrorAction Ignore).Count | Should -Be 0
    }

    It 'adds one comment and reads it back' {
        $row = & $preview -Json $commentJson
        $row.WorkItem | Should -Be 'Task 121: Task one'
        $row.Duplicates | Should -Be ''
        $done = & $path -ProjectFolder $projectFolder -Draft $row.Draft -Execute 'AdoWorkItemWrite'
        $done.Status | Should -Be 'commented'
        $done.Id | Should -Be '77'
        $done.Verified | Should -Be 'yes'
        $done.Url | Should -Be 'https://dev.azure.com/contoso/D365%20Implementation/_workitems/edit/121'
        $global:AdoWriteTest.Written.Count | Should -Be 1
        $global:AdoWriteTest.Written[0].WorkItemId | Should -Be 121
    }

    It 'sends nothing if a function that shows the result is missing' {
        $hash = (& $preview).Draft
        # The check runs before anything is sent. Here it is made to fail as if the function wasn't loaded.
        Mock -ModuleName AdoDraft Get-Command -ParameterFilter { $Name -contains 'ConvertTo-OneLine' } {
            throw "The function 'ConvertTo-OneLine' was not found."
        }
        $row = & $path -ProjectFolder $projectFolder -Draft $hash -Execute 'AdoWorkItemWrite'
        $row.Status | Should -Be 'failed'
        $row.Note | Should -BeLike '*ConvertTo-OneLine*Nothing was written.'
        $global:AdoWriteTest.Written.Count | Should -Be 0
        # The draft wasn't marked as sent, so it can still be sent after the problem is fixed.
        Test-Path -LiteralPath (Join-Path $draftFolder "$hash.json") | Should -BeTrue
    }
}

Describe 'The confirmation of Azure DevOps writes' {
    It 'is a question in the skill, before the only command that writes' {
        $text = Get-Content -LiteralPath (Join-Path $repository 'skills' 'ado-work-items' 'SKILL.md') -Raw
        $question = $text.IndexOf('**Then ask with the `AskUserQuestion` tool, every time, and wait for the answer.**')
        $question | Should -BeGreaterThan 0
        $text.IndexOf("isn't the yes", $question) | Should -BeGreaterThan $question
        [regex]::Matches($text, "-Execute 'AdoWorkItemWrite'").Count | Should -Be 1
        $text.IndexOf("-Execute 'AdoWorkItemWrite'") | Should -BeGreaterThan $question
    }

    It 'has optional "ask" permission rules that match the execute command but not the preview' {
        $target = Join-Path $scriptsFolder 'Invoke-AdoWorkItemWrite.ps1'
        $rules = (Get-Content -LiteralPath (Join-Path $repository 'templates' 'permission-rules.json') -Raw | ConvertFrom-Json).permissions
        $rules.PSObject.Properties.Name | Should -Be 'ask'
        foreach ($tool in 'PowerShell', 'Bash') {
            $patterns = @($rules.ask | Where-Object { $_.StartsWith("$tool(") } | ForEach-Object { $_.Substring($tool.Length + 1).TrimEnd(')') })
            # The file also has the rules of other writes: exactly one rule fits this command.
            $command = "& '$target' -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '$('0' * 64)' -Execute 'AdoWorkItemWrite'"
            @($patterns | Where-Object { $command -clike $_ }).Count | Should -Be 1
            $command = "& '$target' -ProjectFolder 'C:\CodeRepo\Contoso' -DraftFile 'C:\Temp\draft.json'"
            @($patterns | Where-Object { $command -clike $_ }).Count | Should -Be 0
        }
    }

    It 'doesn''t use hooks' {
        Join-Path $repository 'hooks' | Should -Not -Exist
    }
}
