#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# The shared base for writes. Made-up data only. Nothing is sent: the "service" is a list in memory.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for script blocks that run in a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $scriptsFolder = Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'scripts'
    foreach ($module in 'D365Skills', 'ChangeDraft') { Import-Module (Join-Path $scriptsFolder "$module.psm1") -Force }

    function New-DraftFile {
        param([Parameter(Mandatory)][string]$Json)
        $path = Join-Path $TestDrive "draft-$([guid]::NewGuid().ToString('N')).json"
        [IO.File]::WriteAllText($path, $Json, [Text.UTF8Encoding]::new($false))
        return $path
    }
    $keys = @{ start = 'operation', 'map'; stop = 'operation', 'map', 'reason' }
}

Describe 'Draft files' {
    It 'reads a draft, and keeps text that looks like a date as text' {
        $draft = Read-ChangeDraftInput -Path (New-DraftFile -Json '{"operation":"stop","map":"Customers V3","reason":"2026-12-03T10:00:00"}') -Keys $keys
        $draft['map'] | Should -Be 'Customers V3'
        $draft['reason'] | Should -BeOfType [string]
        $draft['reason'] | Should -Be '2026-12-03T10:00:00'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a property that the operation does not have'; Json = '{"operation":"start","map":"A","reason":"x"}'; Text = "*doesn't write: reason*" }
        @{ Case = 'a property that is hidden behind one named Keys'; Json = '{"operation":"start","map":"A","reason":"x","Keys":"map"}'; Text = "*doesn't write: reason, Keys*" }
        @{ Case = 'a property used twice'; Json = '{"operation":"start","map":"A","map":"B"}'; Text = '*twice*' }
        @{ Case = 'another operation'; Json = '{"operation":"delete","map":"A"}'; Text = "*'operation' must be one of: start, stop*" }
        @{ Case = 'an operation in other letters'; Json = '{"operation":"Start","map":"A"}'; Text = "*'operation' must be one of*" }
        @{ Case = 'no operation'; Json = '{"map":"A"}'; Text = "*'operation' must be one of*" }
        @{ Case = 'a number that is not whole'; Json = '{"operation":"start","map":1.5}'; Text = '*whole*' }
        @{ Case = 'a list instead of an object'; Json = '[1]'; Text = '*one JSON object*' }
        @{ Case = 'text that is not JSON'; Json = 'map: A'; Text = '*not valid JSON*' }
    ) {
        $path = New-DraftFile -Json $Json
        { Read-ChangeDraftInput -Path $path -Keys $keys } | Should -Throw -ExpectedMessage $Text
        try { Read-ChangeDraftInput -Path $path -Keys $keys } catch {
            $_.Exception.Message | Should -BeLike '*Nothing was sent*'
            Get-D365ErrorStatus -ErrorRecord $_ | Should -Be 'draft-error'
        }
    }

    It 'refuses a file that is not there' {
        { Read-ChangeDraftInput -Path (Join-Path $TestDrive 'none.json') -Keys $keys } | Should -Throw '*not found*Nothing was sent*'
    }

    It 'refuses text with <Case>' -ForEach @(
        @{ Case = 'a mention'; Value = 'Hi @<00000000-0000-0000-0000-000000000001>'; Text = '*mention*' }
        @{ Case = 'an HTML mention'; Value = '<a data-vss-mention="x">'; Text = '*mention*' }
        @{ Case = 'text that reverses itself'; Value = "ok `u{202E} kO"; Text = '*invisible*' }
        @{ Case = 'an Arabic letter mark, which changes the direction'; Value = "ok $([char]0x061C) kO"; Text = '*invisible*' }
        @{ Case = 'a soft hyphen'; Value = "pro$([char]0x00AD)duction"; Text = '*invisible*' }
        @{ Case = 'a line separator'; Value = "A$([char]0x2028)Production: none"; Text = '*invisible*' }
        @{ Case = 'invisible tag characters'; Value = "ok $([char]::ConvertFromUtf32(0xE0041))"; Text = '*invisible*' }
        @{ Case = 'a control character'; Value = "a`ab"; Text = '*control*' }
        @{ Case = 'too many characters'; Value = 'a' * 101; Text = '*limit is 100*' }
        @{ Case = 'a number'; Value = 5; Text = '*must be text*' }
    ) {
        { Test-ChangeDraftText -Name 'reason' -Value $Value -MaxLength 100 } | Should -Throw $Text
    }

    It 'checks one line and empty text, and replaces Windows line ends' {
        { Test-ChangeDraftText -Name 'title' -Value "A`nB" -MaxLength 10 -SingleLine } | Should -Throw '*one line*'
        { Test-ChangeDraftText -Name 'title' -Value "A`tB" -MaxLength 10 -SingleLine } | Should -Throw '*tab*'
        Test-ChangeDraftText -Name 'text' -Value "A`tB" -MaxLength 10 | Should -Be "A`tB"
        { Test-ChangeDraftText -Name 'title' -Value '  ' -MaxLength 10 -Required } | Should -Throw '*empty*'
        Test-ChangeDraftText -Name 'text' -Value "A`r`nB" -MaxLength 10 | Should -Be "A`nB"
        Test-ChangeDraftText -Name 'text' -Value $null -MaxLength 10 | Should -Be ''
    }
}

Describe 'Saved drafts' {
    BeforeEach {
        $folder = Join-Path $TestDrive "drafts-$([guid]::NewGuid().ToString('N'))"
        $save = @{
            Kind = 'Test'; Operation = 'start'; ProjectFolder = $TestDrive; Folder = $folder
            Target = [ordered]@{ environment = 'Contoso UAT'; account = 'consultant@partner.example' }
            Content = [ordered]@{ map = 'Customers V3'; tags = @('a'); count = 2 }
            State = [ordered]@{ status = 'Stopped'; duplicates = 'none' }
        }
    }

    It 'names the file with the SHA-256 hash of its content, and reads it back' {
        $hash = Save-ChangeDraft @save
        $hash | Should -Match '\A[0-9a-f]{64}\z'
        (Get-FileHash -LiteralPath (Join-Path $folder "$hash.json") -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $hash
        $draft = Read-ChangeDraft -Hash $hash -Folder $folder -Kind 'Test'
        $draft.Operation | Should -Be 'start'
        $draft.Target['account'] | Should -Be 'consultant@partner.example'
        $draft.Content['map'] | Should -Be 'Customers V3'
        $draft.Content['tags'] | Should -Be @('a')
        $draft.Content['count'] | Should -Be 2
        $draft.State['status'] | Should -Be 'Stopped'
    }

    It 'gives another hash when <Part> changes' -ForEach @(
        @{ Part = 'the target'; Change = { $save.Target.environment = 'Contoso PROD' } }
        @{ Part = 'the content'; Change = { $save.Content.map = 'Vendors V2' } }
        @{ Part = 'the state'; Change = { $save.State.status = 'Running' } }
        @{ Part = 'the operation'; Change = { $save.Operation = 'stop' } }
    ) {
        $first = Save-ChangeDraft @save
        . $Change
        Save-ChangeDraft @save | Should -Not -Be $first
    }

    It 'saves nothing with -WhatIf' {
        $null = Save-ChangeDraft @save -WhatIf
        Test-Path -LiteralPath $folder | Should -BeFalse
    }

    It 'refuses a draft that was changed after the preview' {
        $hash = Save-ChangeDraft @save
        $path = Join-Path $folder "$hash.json"
        [IO.File]::WriteAllText($path, (Get-Content -LiteralPath $path -Raw).Replace('Customers V3', 'All maps'))
        { Read-ChangeDraft -Hash $hash -Folder $folder -Kind 'Test' } | Should -Throw '*changed after the preview*Nothing was sent*'
    }

    It 'refuses a draft of another kind of change, and a hash without a file' {
        $hash = Save-ChangeDraft @save
        { Read-ChangeDraft -Hash $hash -Folder $folder -Kind 'Other' } | Should -Throw '*another kind*Nothing was sent*'
        { Read-ChangeDraft -Hash ('0' * 64) -Folder $folder -Kind 'Test' } | Should -Throw '*No saved draft*'
        { Read-ChangeDraft -Hash '..\x' -Folder $folder -Kind 'Test' } | Should -Throw
    }

    It 'refuses a hand-made draft with a matching name but <Case>' -ForEach @(
        @{ Case = 'no state'; Find = '"status": "Stopped",'; Replace = ''; Find2 = '"duplicates": "none"'; Replace2 = ''; Text = "*'state' is empty*" }
        @{ Case = 'a state value that is not text'; Find = '"status": "Stopped"'; Replace = '"status": 5'; Text = "*isn't text*" }
        @{ Case = 'one more property'; Find = '"schema": 1,'; Replace = '"schema": 1, "extra": 1,'; Text = '*unknown form*' }
        @{ Case = 'another schema'; Find = '"schema": 1,'; Replace = '"schema": 2,'; Text = '*unknown form*' }
        @{ Case = 'no content'; Find = '"count": 2'; Replace = '"count": 2'; Find2 = '"content": {'; Replace2 = '"content": [], "x": {'; Text = '*unknown form*' }
    ) {
        $hash = Save-ChangeDraft @save
        $json = (Get-Content -LiteralPath (Join-Path $folder "$hash.json") -Raw)
        $json.Contains($Find) | Should -BeTrue
        $json = $json.Replace($Find, $Replace)
        if ($_.ContainsKey('Find2')) { $json = $json.Replace($Find2, $Replace2) }
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($json)
        $madeUp = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        [IO.File]::WriteAllBytes((Join-Path $folder "$madeUp.json"), $bytes)
        { Read-ChangeDraft -Hash $madeUp -Folder $folder -Kind 'Test' } | Should -Throw $Text
    }

    It 'is sent only once: after Lock-ChangeDraft, it is gone and the time is known' {
        $hash = Save-ChangeDraft @save
        Get-ChangeDraftSentTime -Hash $hash -Folder $folder | Should -BeNullOrEmpty
        $sentPath = Lock-ChangeDraft -Hash $hash -Folder $folder
        $sentPath | Should -BeLike "*$hash.*.sent"
        { Read-ChangeDraft -Hash $hash -Folder $folder -Kind 'Test' } | Should -Throw '*already sent*'
        ((Get-Date) - (Get-ChangeDraftSentTime -Hash $hash -Folder $folder)).TotalMinutes | Should -BeLessThan 5
        { Lock-ChangeDraft -Hash $hash -Folder $folder } | Should -Throw '*could not be marked as sent*Nothing was sent*'
        Set-ChangeDraftRejected -SentPath $sentPath | Should -BeTrue
        Get-ChangeDraftSentTime -Hash $hash -Folder $folder | Should -BeNullOrEmpty
        Set-ChangeDraftRejected -SentPath (Join-Path $folder "$hash.json") | Should -BeFalse
    }

    It 'lets only one of several senders mark a draft as sent, also when they start in the same moment' {
        $hashes = foreach ($number in 1..60) { $save.Content.count = $number; Save-ChangeDraft @save }
        $barrier = [Threading.Barrier]::new(8)
        $wins = 1..8 | ForEach-Object -ThrottleLimit 8 -Parallel {
            Import-Module (Join-Path $using:scriptsFolder 'D365Skills.psm1'), (Join-Path $using:scriptsFolder 'ChangeDraft.psm1')
            $using:hashes | ForEach-Object {
                $hash = $_
                $null = ($using:barrier).SignalAndWait(60000)
                try { $null = Lock-ChangeDraft -Hash $hash -Folder $using:folder; $hash } catch { Write-Verbose 'Another sender was first.' }
            }
        }
        $barrier.Dispose()
        @($wins).Count | Should -Be 60
        @($wins | Select-Object -Unique).Count | Should -Be 60
        @(Get-ChildItem -LiteralPath $folder -Filter '*.sent').Count | Should -Be 60
        Get-ChildItem -LiteralPath $folder | Where-Object Extension -NE '.sent' | Should -BeNullOrEmpty
    }

    It 'compares the state exactly, and names what differs' {
        Compare-ChangeDraftState -Expected @{ a = 'x'; b = 'y' } -Actual @{ a = 'x'; b = 'y' } | Should -BeNullOrEmpty
        Compare-ChangeDraftState -Expected @{ a = 'x'; b = 'y' } -Actual @{ a = 'X'; b = 'y' } | Should -Be @('a')
        Compare-ChangeDraftState -Expected @{ a = 'x' } -Actual @{ a = 'x'; c = 'z' } | Should -Be @('c')
        Compare-ChangeDraftState -Expected @{ a = 'x'; b = 'y' } -Actual @{ a = 'x' } | Should -Be @('b')
    }
}

Describe 'Complete-ChangeDraft' {
    AfterEach { Remove-Variable -Name ChangeTest -Scope Global -ErrorAction Ignore }
    BeforeEach {
        $folder = Join-Path $TestDrive "drafts-$([guid]::NewGuid().ToString('N'))"
        $global:ChangeTest = @{
            State = [ordered]@{ status = 'Stopped'; duplicates = 'none' }; Sent = [System.Collections.Generic.List[object]]::new()
            Result = { [pscustomobject]@{ Outcome = 'accepted'; HttpStatus = '200'; Id = 42; Message = '' } }; Reads = 0; ReadBack = { 'yes' }
        }
        $hash = Save-ChangeDraft -Kind 'Test' -Operation 'start' -ProjectFolder $TestDrive -Folder $folder -Target @{ environment = 'Contoso UAT' } `
            -Content ([ordered]@{ map = 'Customers V3' }) -State $global:ChangeTest.State
        $complete = @{
            Hash = $hash; Folder = $folder; Kind = 'Test'; ProjectFolder = $TestDrive; Execute = 'TestMapStart'
            ExecuteWord = @{ start = 'TestMapStart'; stop = 'TestMapStop' }; Context = @{ Mark = 'context' }
            ReadState = { param($Draft, $Context) $global:ChangeTest.Reads++; $global:ChangeTest.State }
            Send = { param($Draft, $Context) $global:ChangeTest.Sent.Add("$($Draft.Content['map']) $($Context.Mark)"); & $global:ChangeTest.Result }
            ReadBack = { param($Draft, $Context, $Result) & $global:ChangeTest.ReadBack $Result }
        }
    }

    It 'reads the state again, sends one request, reads back and reports done' {
        $row = Complete-ChangeDraft @complete
        $row.Status | Should -Be 'done'
        $row.Id | Should -Be '42'
        $row.Verified | Should -Be 'yes'
        $row.Note | Should -Be 'Written.'
        $row.DraftData.Content['map'] | Should -Be 'Customers V3'
        $global:ChangeTest.Reads | Should -Be 1
        $global:ChangeTest.Sent | Should -Be @('Customers V3 context')
        Test-Path -LiteralPath (Join-Path $folder "$hash.json") | Should -BeFalse
    }

    It 'sends the same draft only once' {
        $null = Complete-ChangeDraft @complete
        { Complete-ChangeDraft @complete } | Should -Throw '*already sent*Nothing was sent*'
        try { Complete-ChangeDraft @complete } catch { Get-D365ErrorStatus -ErrorRecord $_ | Should -Be 'draft-error' }
        $global:ChangeTest.Sent.Count | Should -Be 1
    }

    It 'sends nothing with <Case>' -ForEach @(
        @{ Case = 'the word of another operation'; Word = 'TestMapStop'; Text = "*isn't the word of that operation*" }
        @{ Case = 'the word in other letters'; Word = 'testmapstart'; Text = "*isn't the word*" }
        @{ Case = 'an empty word'; Word = ' '; Text = "*isn't the word*" }
    ) {
        $complete.Execute = $Word
        { Complete-ChangeDraft @complete } | Should -Throw $Text
        try { Complete-ChangeDraft @complete } catch { $_.Exception.Message | Should -BeLike '*Nothing was sent*' }
        $global:ChangeTest.Sent.Count | Should -Be 0
        $global:ChangeTest.Reads | Should -Be 0
        Test-Path -LiteralPath (Join-Path $folder "$hash.json") | Should -BeTrue
    }

    It 'sends nothing for an operation without a word, from another project folder, or with -WhatIf' {
        $complete.ExecuteWord = @{ stop = 'TestMapStop' }
        { Complete-ChangeDraft @complete } | Should -Throw "*can't be sent*"
        $complete.ExecuteWord = @{ start = 'TestMapStart' }
        $complete.ProjectFolder = Join-Path $TestDrive 'other'
        { Complete-ChangeDraft @complete } | Should -Throw '*made for the project folder*'
        $complete.ProjectFolder = $TestDrive
        Complete-ChangeDraft @complete -WhatIf | Should -BeNullOrEmpty
        $global:ChangeTest.Sent.Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path $folder "$hash.json") | Should -BeTrue
    }

    It 'stops with <Status> when <Case> between the preview and the send' -ForEach @(
        @{ Case = 'a value changed'; Status = 'state-changed'; Change = { $global:ChangeTest.State = [ordered]@{ status = 'Running'; duplicates = 'none' } }; Text = "*status: 'Stopped' -> 'Running'*" }
        @{ Case = 'a value is gone'; Status = 'state-changed'; Change = { $global:ChangeTest.State = [ordered]@{ duplicates = 'none' } }; Text = '*status*' }
        @{ Case = 'a new value is there'; Status = 'state-changed'; Change = { $global:ChangeTest.State = [ordered]@{ status = 'Stopped'; duplicates = 'none'; lock = 'x' } }; Text = '*lock*' }
        @{ Case = 'the same change appeared'; Status = 'duplicate'; Change = { $global:ChangeTest.State = [ordered]@{ status = 'Stopped'; duplicates = '77' } }; Text = "*earlier attempt*duplicates: 'none' -> '77'*" }
        @{ Case = 'the state can''t be read'; Status = 'access-denied'; Change = { $global:ChangeTest.State = $null; $complete.ReadState = { throw (New-D365Error -Status 'access-denied' -Message 'Made-up 403. Nothing was sent.') } }; Text = '*403*' }
        @{ Case = 'the state is empty'; Status = 'failed'; Change = { $global:ChangeTest.State = [ordered]@{} }; Text = '*could not be read again*' }
    ) {
        . $Change
        $failure = $null
        try { $null = Complete-ChangeDraft @complete } catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        Get-D365ErrorStatus -ErrorRecord $failure | Should -Be $Status
        $failure.Exception.Message | Should -BeLike $Text
        $failure.Exception.Message | Should -BeLike '*Nothing was sent*'
        $global:ChangeTest.Sent.Count | Should -Be 0
        # Nothing was sent, so the draft is still there. A new preview is needed anyway: the state is in the draft.
        Test-Path -LiteralPath (Join-Path $folder "$hash.json") | Should -BeTrue
    }

    It 'says state-changed, and not that the change was made already, when the duplicates of the preview are gone' {
        $global:ChangeTest.State = [ordered]@{ status = 'Stopped'; duplicates = '77' }
        $complete.Hash = Save-ChangeDraft -Kind 'Test' -Operation 'start' -ProjectFolder $TestDrive -Folder $folder -Target @{ environment = 'Contoso UAT' } `
            -Content ([ordered]@{ map = 'Customers V3' }) -State $global:ChangeTest.State
        $global:ChangeTest.State = [ordered]@{ status = 'Stopped'; duplicates = 'none' }
        $failure = $null
        try { $null = Complete-ChangeDraft @complete } catch { $failure = $_ }
        Get-D365ErrorStatus -ErrorRecord $failure | Should -Be 'state-changed'
        $failure.Exception.Message | Should -BeLike "*duplicates: '77' -> 'none'*Nothing was sent*"
        $global:ChangeTest.Sent.Count | Should -Be 0
    }

    It 'reports <Status> for <Case>, never sends twice, and <Mark>' -ForEach @(
        @{ Case = 'HTTP 400'; Status = 'rejected'; Mark = 'marks the draft as refused'; Result = { [pscustomobject]@{ Outcome = 'rejected'; HttpStatus = '400'; Id = 0; Message = 'Made-up rule.' } } }
        @{ Case = 'HTTP 403'; Status = 'rejected'; Mark = 'marks the draft as refused'; Result = { [pscustomobject]@{ Outcome = 'rejected'; HttpStatus = '403'; Id = 0; Message = '' } } }
        @{ Case = 'HTTP 409'; Status = 'rejected'; Mark = 'marks the draft as refused'; Result = { [pscustomobject]@{ Outcome = 'rejected'; HttpStatus = '409'; Id = 0; Message = 'Made-up conflict.' } } }
        @{ Case = 'no answer in time'; Status = 'unknown'; Mark = 'keeps the draft as sent'; Result = { [pscustomobject]@{ Outcome = 'unknown'; HttpStatus = 'no answer'; Id = 0; Message = '' } } }
        @{ Case = 'an error in the send'; Status = 'unknown'; Mark = 'keeps the draft as sent'; Result = { throw 'made-up error' } }
        @{ Case = 'a send that returns nothing'; Status = 'unknown'; Mark = 'keeps the draft as sent'; Result = { } }
        @{ Case = 'a send that returns another outcome'; Status = 'unknown'; Mark = 'keeps the draft as sent'; Result = { [pscustomobject]@{ Outcome = 'ok'; HttpStatus = '200'; Id = 1; Message = '' } } }
    ) {
        $global:ChangeTest.Result = $Result
        $row = Complete-ChangeDraft @complete
        $row.Status | Should -Be $Status
        $row.Verified | Should -Be ''
        $global:ChangeTest.Sent.Count | Should -Be 1
        if ($Status -eq 'rejected') {
            $row.Note | Should -BeLike "*refused it (HTTP $($Case.Substring(5)))*Nothing was written."
            Get-ChangeDraftSentTime -Hash $hash -Folder $folder | Should -BeNullOrEmpty
            @(Get-ChildItem -LiteralPath $folder -Filter '*.rejected').Count | Should -Be 1
        } else {
            $row.Note | Should -BeLike "*It may have been written. Don't send it again*"
            Get-ChangeDraftSentTime -Hash $hash -Folder $folder | Should -Not -BeNullOrEmpty
        }
        { Complete-ChangeDraft @complete } | Should -Throw '*No saved draft*'
        $global:ChangeTest.Sent.Count | Should -Be 1
    }

    It 'keeps the result when the read-back fails or says no' {
        $global:ChangeTest.ReadBack = { throw 'made-up 404' }
        $row = Complete-ChangeDraft @complete
        $row.Status | Should -Be 'done'
        $row.Verified | Should -Be 'not read: made-up 404'
    }
}
