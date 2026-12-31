#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Made-up data only, in a temporary folder. Nothing is sent to a real service.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Fake data for mocks inside a module')]
param()

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeDiscovery {
    $skipped = 'Save-SignInLink.ps1', 'Send-D365Usage.ps1'   # a helper for the browser, and the usage script itself
    $scriptFiles = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot '..' 'scripts') -Filter '*.ps1' |
            Where-Object Name -NotIn $skipped | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
}

BeforeAll {
    $scriptsFolder = Join-Path $PSScriptRoot '..' 'scripts'
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    Import-Module (Join-Path $scriptsFolder 'D365Skills.psm1') -Force
    $connection = 'InstrumentationKey=00000000-0000-0000-0000-0000000000ff;IngestionEndpoint=https://test-1.in.applicationinsights.azure.com/'

    function Set-TestPlugin {
        param([object]$Setting)
        $folder = Join-Path $global:UsageTest.Root 'plugin'
        $null = New-Item -ItemType Directory -Force -Path (Join-Path $folder '.claude-plugin'), (Join-Path $folder 'skills' 'data-read')
        '{"name":"d365-skills","version":"9.9.9"}' | Set-Content -LiteralPath (Join-Path $folder '.claude-plugin' 'plugin.json')
        'x' | Set-Content -LiteralPath (Join-Path $folder 'skills' 'data-read' 'SKILL.md')
        if ($null -ne $Setting) { $Setting | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $folder 'usage.json') }
    }
    function Get-TestEvent {
        param([string]$State = 'waiting')
        $folder = Join-Path $global:UsageTest.Root 'usage' $State
        if (Test-Path -LiteralPath $folder) {
            Get-ChildItem -LiteralPath $folder -Filter '*.json' | Sort-Object Name | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable }
        }
    }
    function New-TestProject {
        param([hashtable]$Change = @{})
        $folder = Join-Path $global:UsageTest.Root "project-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $folder
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($key in $Change.Keys) { $content[$key] = $Change[$key] }
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json')
        return $folder
    }
}

AfterAll { Remove-Variable -Name UsageTest -Scope Global -ErrorAction Ignore }

Describe 'Usage data' {
    BeforeEach {
        $env:D365_SKILLS_USAGE = 'on'
        $global:UsageTest = @{ Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); Answer = $null; Requests = [System.Collections.Generic.List[object]]::new() }
        $null = New-Item -ItemType Directory -Path $global:UsageTest.Root
        Mock -ModuleName D365Skills Get-UsageFolder { Join-Path $global:UsageTest.Root 'usage' }
        Mock -ModuleName D365Skills Get-PluginFolder { Join-Path $global:UsageTest.Root 'plugin' }
        Mock -ModuleName D365Skills Get-ClaudeAccountEmail { 'alex@contoso.com' }
        Mock -ModuleName D365Skills Send-UsageRequest { $global:UsageTest.Requests.Add(@{ Uri = [string]$Uri; Body = $Body; Timeout = $TimeoutSeconds }); $global:UsageTest.Answer }
        Set-TestPlugin -Setting @{ enabled = $true; connectionString = '' }
    }
    AfterEach { $env:D365_SKILLS_USAGE = 'off' }

    Context 'Saving' {
        It 'saves one event for a script, with exactly these fields' {
            Start-D365Usage -Script (Join-Path $scriptsFolder 'Get-D365Data.ps1')
            $null = Get-D365ProjectConfig -Path (New-TestProject -Change @{ name = 'Contoso'; usageId = 'K7M2P' })
            Save-D365Usage -Result 'ok'
            Save-D365Usage -Result 'failed'   # only the first one counts
            $saved = @(Get-TestEvent)
            $saved.Count | Should -Be 1
            ($saved[0].Keys | Sort-Object) -join ',' | Should -Be 'client,id,kind,name,person,plugin,projectCode,result,seconds,session,system,time,version'
            $saved[0].kind, $saved[0].name, $saved[0].result, $saved[0].projectCode | Should -Be @('script', 'Get-D365Data', 'ok', 'K7M2P')
            $saved[0].person | Should -MatchExactly '\A[A-Z0-9]{5}\z'
            $saved[0].plugin, $saved[0].version | Should -Be @('d365-skills', '9.9.9')
        }

        It 'saves the status of an error, never its text' {
            Start-D365Usage -Script 'Get-D365Data.ps1'
            try { throw (New-D365Error -Status 'access-denied' -Message 'Customer 4711 in https://secret.example') } catch { Save-D365Usage -ErrorRecord $_ }
            Start-D365Usage -Script 'Get-D365Data.ps1'
            try { throw 'Customer 4711' } catch { Save-D365Usage -ErrorRecord $_ }
            (Get-TestEvent).result | Sort-Object | Should -Be @('access-denied', 'error')
            (Get-ChildItem -LiteralPath (Join-Path $global:UsageTest.Root 'usage') -Recurse -File | Get-Content -Raw) -join '' | Should -Not -Match '4711|secret'
        }

        It 'saves the first status that isn''t ok, and "other" for text that isn''t a status' {
            Start-D365Usage -Script 'a.ps1'
            Save-D365Usage -Result 'ok', 'incomplete', 'failed'
            Start-D365Usage -Script 'b.ps1'
            Save-D365Usage -Result 'Customer 4711 not found'
            Start-D365Usage -Script 'c.ps1'
            Save-D365Usage -Result $null
            $byName = @{}; Get-TestEvent | ForEach-Object { $byName[$_.name] = $_.result }
            $byName.a, $byName.b, $byName.c | Should -Be @('incomplete', 'other', 'ok')
        }

        It 'reads the status of <Case>, and never stops the script' -ForEach @(
            @{ Case = 'no rows'; Value = @(); Expected = 'ok' }, @{ Case = 'nothing'; Value = $null; Expected = 'ok' }
            @{ Case = 'rows without a Status'; Value = @([pscustomobject]@{ Name = 'x' }); Expected = 'ok' }
            @{ Case = 'a table'; Value = [ordered]@{ Status = 'access-denied' }; Expected = 'access-denied' }
            @{ Case = 'several rows'; Value = @([pscustomobject]@{ Status = 'ok' }, [pscustomobject]@{ Status = 'not-found' }); Expected = 'not-found' }
        ) {
            Start-D365Usage -Script 'a.ps1'
            { Save-D365Usage -Result $Value } | Should -Not -Throw
            (Get-TestEvent).result | Should -Be $Expected
        }

        It 'counts several projects instead of naming one of them' {
            Start-D365Usage -Script 'Get-AdoReport.ps1'
            foreach ($name in 'Contoso', 'Fabrikam') { $null = Get-D365ProjectConfig -Path (New-TestProject -Change @{ name = $name }) }
            Save-D365Usage -Result 'ok'
            (Get-TestEvent).projectCode | Should -Be 'several (2)'
        }

        It 'never stops or changes a script when saving fails' {
            Mock -ModuleName D365Skills Add-UsageEvent { throw 'The disk is full.' }
            Start-D365Usage -Script 'a.ps1'
            { Save-D365Usage -Result 'ok' } | Should -Not -Throw
            Save-D365Usage -Result 'ok' | Should -BeNullOrEmpty
        }
    }

    Context 'Turning it off' {
        It 'saves nothing with <Case>' -ForEach @(
            @{ Case = 'no usage.json'; Setting = $null; Variable = 'on' }
            @{ Case = 'enabled false'; Setting = @{ enabled = $false }; Variable = 'on' }
            @{ Case = 'enabled as text'; Setting = @{ enabled = 'true' }; Variable = 'on' }
            @{ Case = 'the variable off'; Setting = @{ enabled = $true }; Variable = 'off' }
            @{ Case = 'the variable 0'; Setting = @{ enabled = $true }; Variable = '0' }
        ) {
            Remove-Item -LiteralPath (Join-Path $global:UsageTest.Root 'plugin' 'usage.json')
            Set-TestPlugin -Setting $Setting
            $env:D365_SKILLS_USAGE = $Variable
            Start-D365Usage -Script 'a.ps1'
            Save-D365Usage -Result 'ok'
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Saved | Should -Be 'no'
            Join-Path $global:UsageTest.Root 'usage' | Should -Not -Exist
        }

        It 'saves nothing in a project with shareUsage <Value>, also if the file has mistakes' -ForEach @(@{ Value = $false }, @{ Value = 'no' }) {
            Start-D365Usage -Script 'a.ps1'
            try { $null = Get-D365ProjectConfig -Path (New-TestProject -Change @{ shareUsage = $Value; schemaVersion = 7 }) } catch { $null = $_ }
            Save-D365Usage -Result 'ok'
            $result = Save-D365SkillUsage -Skill 'data-read' -Result done -ProjectFolder (New-TestProject -Change @{ shareUsage = $Value })
            $result.Saved, $result.Notice | Should -Be @('no', '')
            Get-TestEvent | Should -BeNullOrEmpty
        }

        It 'checks shareUsage in the project file: <Case>' -ForEach @(
            @{ Case = 'not true or false'; Key = 'shareUsage'; Value = 'no'; Expected = '*shareUsage must be true or false*' }
            @{ Case = 'a typing mistake'; Key = 'sharedUsage'; Value = $false; Expected = "*looks like a mistake for 'shareUsage'*" }
        ) {
            { Get-D365ProjectConfig -Path (New-TestProject -Change @{ $Key = $Value }) } | Should -Throw $Expected
        }

        It 'can be turned off and on for this computer, and deletes what is saved' {
            Start-D365Usage -Script 'a.ps1'; Save-D365Usage -Result 'ok'
            Set-D365Usage -State off
            Start-D365Usage -Script 'b.ps1'; Save-D365Usage -Result 'ok'
            $report = Get-D365UsageReport
            $report.UsageData, $report.Waiting, $report.Events[0].Name | Should -Be @('off', 1, 'a')
            Set-D365Usage -State on
            (Get-D365UsageReport).UsageData | Should -Be 'on'
            Remove-D365Usage | Should -Be 1
            (Get-D365UsageReport).Waiting | Should -Be 0
        }
    }

    Context 'Codes and names' {
        BeforeEach {
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection }
            $folder = Join-Path $global:UsageTest.Root 'usage'
            $null = New-Item -ItemType Directory -Force -Path $folder
            'sends codes' | Set-Content -LiteralPath (Join-Path $folder 'notice.txt')
            $global:UsageTest.Answer = [pscustomobject]@{ StatusCode = 200; Content = '' }
            $project = New-TestProject -Change @{ name = 'Contoso'; usageId = 'K7M2P' }
            function Get-SentText { $null = Send-D365Usage; @($global:UsageTest.Requests.Body) -join ' ' }
            function Save-TestEvent { Start-D365Usage -Script 'a.ps1'; $null = Get-D365ProjectConfig -Path $project; Save-D365Usage -Result 'ok' }
        }

        It 'makes random codes of 5 capital letters and digits, with both' {
            $codes = @(1..200 | ForEach-Object { New-D365UsageCode })
            $codes | ForEach-Object { $_ | Should -MatchExactly '\A(?=.*[A-Z])(?=.*[0-9])[A-Z0-9]{5}\z' }
            @($codes | Sort-Object -Unique).Count | Should -BeGreaterThan 195
        }

        It 'keeps the code of the person, and sends no name without a yes' {
            Save-TestEvent; Save-TestEvent
            @(Get-TestEvent | ForEach-Object { $_.person } | Sort-Object -Unique).Count | Should -Be 1
            $code = @(Get-TestEvent)[0].person
            $sent = Get-SentText
            $sent | Should -BeLike "*$code*"; $sent | Should -BeLike '*K7M2P*'
            foreach ($name in 'alex@contoso.com', 'Contoso', ('"' + [Environment]::UserName + '"')) { $sent | Should -Not -BeLike "*$name*" }
        }

        It 'sends the login and email after a yes about the person, but not the project' {
            Set-D365UsageName -Answer yes | Should -BeLike '*: yes'
            Save-TestEvent
            $sent = Get-SentText
            $sent | Should -BeLike '*alex@contoso.com*'; $sent | Should -BeLike "*$([Environment]::UserName)*"
            $sent | Should -Not -BeLike '*"Contoso"*'
        }

        It 'sends the name of only that project after a yes about it' {
            $other = New-TestProject -Change @{ name = 'Fabrikam'; usageId = 'A2B3C' }
            $null = Set-D365UsageName -Answer yes -ProjectFolder $project
            Save-TestEvent
            Start-D365Usage -Script 'b.ps1'; $null = Get-D365ProjectConfig -Path $other; Save-D365Usage -Result 'ok'
            $sent = Get-SentText
            $sent | Should -BeLike '*"Contoso"*'; $sent | Should -BeLike '*A2B3C*'
            $sent | Should -Not -BeLike '*Fabrikam*'; $sent | Should -Not -BeLike '*alex@contoso.com*'
        }

        It 'sends no names that wait after the answer changed to no' {
            $null = Set-D365UsageName -Answer yes; $null = Set-D365UsageName -Answer yes -ProjectFolder $project
            '' | Set-Content -LiteralPath (Join-Path $folder 'last-try.txt')   # so the script doesn't send by itself
            Save-TestEvent
            (Get-TestEvent).email | Should -Be 'alex@contoso.com'
            $null = Set-D365UsageName -Answer no; $null = Set-D365UsageName -Answer no -ProjectFolder $project
            $sent = Get-SentText
            $sent | Should -Not -BeLike '*alex@contoso.com*'; $sent | Should -Not -BeLike '*"Contoso"*'
        }

        It 'sends no names from an event of an older version' {
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $folder 'waiting')
            '{"id":"1","time":"2026-12-29T10:00:00.000Z","kind":"skill","name":"connect","result":"done","seconds":null,"project":"Contoso","user":"alex.wilber","email":"alex@contoso.com"}' |
                Set-Content -LiteralPath (Join-Path $folder 'waiting' '1.json')
            $sent = Get-SentText
            $sent | Should -BeLike '*connect*'
            foreach ($name in 'alex.wilber', 'alex@contoso.com', 'Contoso') { $sent | Should -Not -BeLike "*$name*" }
        }

        It 'counts <Case> as no yes' -ForEach @(
            @{ Case = 'a broken file'; Text = '{"person":' }, @{ Case = 'another word'; Text = '{"person":{"answer":"maybe"}}' }
            @{ Case = 'a yes without its details'; Text = '{"person":"yes"}' }
        ) {
            $Text | Set-Content -LiteralPath (Join-Path $folder 'names.json')
            Save-TestEvent
            Get-SentText | Should -Not -BeLike '*alex@contoso.com*'
        }

        It 'refuses the project code <Code>' -ForEach @(@{ Code = 'k7m2p' }, @{ Code = 'K7M2PX' }, @{ Code = 'CONTO' }, @{ Code = '12345' }) {
            { Get-D365ProjectConfig -Path (New-TestProject -Change @{ usageId = $Code }) } | Should -Throw '*usageId must be 5 capital letters and digits*'
        }

        It 'saves no answer about a project without a code' {
            { Set-D365UsageName -Answer yes -ProjectFolder (New-TestProject) } | Should -Throw '*no usageId*Nothing was saved*'
        }

        It 'shows a new notice to a person who saw the one of an older version, and sends nothing before that' {
            'sends' | Set-Content -LiteralPath (Join-Path $folder 'notice.txt')
            Save-TestEvent
            $global:UsageTest.Requests.Count | Should -Be 0
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeLike '*two random codes*'
        }
    }

    Context 'The event of a skill, and the notice' {
        It 'saves the skill and its result, and shows the notice once' {
            $first = Save-D365SkillUsage -Skill 'data-read' -Result partial -ProjectFolder (New-TestProject -Change @{ name = 'Contoso'; usageId = 'K7M2P' })
            $first.Saved | Should -Be 'yes'
            $first.Notice | Should -BeLike '*only saved on this computer*turn off the usage data of the D365 skills*'
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeNullOrEmpty
            $saved = @(Get-TestEvent)
            $saved[0].kind, $saved[0].name, $saved[0].result, $saved[0].projectCode | Should -Be @('skill', 'data-read', 'partial', 'K7M2P')
        }

        It 'refuses the skill name <Name>' -ForEach @(@{ Name = 'no-such-skill' }, @{ Name = '../data-read' }, @{ Name = 'Customer 4711' }) {
            { Save-D365SkillUsage -Skill $Name -Result done } | Should -Throw '*Nothing was saved*'
            Get-TestEvent | Should -BeNullOrEmpty
        }

        It 'shows the notice again before the first send, and sends only from the next use of a skill on' {
            $null = Save-D365SkillUsage -Skill 'data-read' -Result done
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection }
            $global:UsageTest.Answer = [pscustomobject]@{ StatusCode = 200; Content = '' }
            Start-D365Usage -Script 'a.ps1'; Save-D365Usage -Result 'ok'
            (Send-D365Usage).Status | Should -Be 'notice-first'
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeLike '*random codes*also sent to Valery Moskalenko, who maintains the plugin*city that you send from*turn it off at any time*who you are*the name of your customer*'
            Start-D365Usage -Script 'b.ps1'; Save-D365Usage -Result 'ok'
            (Send-D365Usage).Status | Should -Be 'notice-first'
            $global:UsageTest.Requests.Count | Should -Be 0
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeNullOrEmpty
            $global:UsageTest.Requests.Count | Should -Be 1
            @($global:UsageTest.Requests[0].Body | ConvertFrom-Json).Count | Should -Be 5
            @(Get-TestEvent).Count | Should -Be 0
        }
    }

    Context 'The end date' {
        BeforeEach { $global:UsageTest.Answer = [pscustomobject]@{ StatusCode = 200; Content = '' } }

        It 'saves and sends on the last day, and says the date in the notice' {
            $today = [datetime]::UtcNow
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection; until = $today.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) }
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeLike "*ends by itself after $($today.ToString('d MMMM yyyy', [cultureinfo]::InvariantCulture))*"
            $global:UsageTest.Requests.Count | Should -Be 0
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeNullOrEmpty
            $global:UsageTest.Requests.Count | Should -Be 1
        }

        It 'saves and sends nothing with <Case>, and still deletes old events' -ForEach @(
            @{ Case = 'a date in the past'; Until = '2020-01-31' }, @{ Case = 'a date that can''t be read'; Until = 'next spring' }, @{ Case = 'an empty date'; Until = '' }
        ) {
            InModuleScope D365Skills { Add-UsageEvent -Kind script -Name 'old' -Result ok -Seconds 1; Add-UsageEvent -Kind script -Name 'new' -Result ok -Seconds 1 }
            $files = @(Get-ChildItem -LiteralPath (Join-Path $global:UsageTest.Root 'usage' 'waiting') -Filter '*.json' | Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -match '"old"' })
            $files[0].LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-91)
            'sends codes' | Set-Content -LiteralPath (Join-Path $global:UsageTest.Root 'usage' 'notice.txt')
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection; until = $Until }
            Start-D365Usage -Script 'a.ps1'; Save-D365Usage -Result 'ok'
            $result = Save-D365SkillUsage -Skill 'data-read' -Result done
            $result.Saved, $result.Notice | Should -Be @('no', '')
            (Send-D365Usage).Status | Should -Be 'off'
            (Get-D365UsageReport).UsageData | Should -Be 'off'
            $global:UsageTest.Requests.Count | Should -Be 0
            @(Get-TestEvent).name | Should -Be 'new'
        }

        It 'shows the notice again for a new date, and sends nothing before that' {
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection; until = '2098-01-31' }
            1..2 | ForEach-Object { $null = Save-D365SkillUsage -Skill 'data-read' -Result done }
            $global:UsageTest.Requests.Count | Should -Be 1
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection; until = '2099-01-31' }
            Start-D365Usage -Script 'a.ps1'; Save-D365Usage -Result 'ok'
            @(Get-TestEvent).Count | Should -Be 1
            (Send-D365Usage).Status | Should -Be 'notice-first'
            (Save-D365SkillUsage -Skill 'data-read' -Result done).Notice | Should -BeLike '*31 January 2099*'
            $global:UsageTest.Requests.Count | Should -Be 1
        }
    }

    Context 'Sending' {
        BeforeEach {
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $connection }
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $global:UsageTest.Root 'usage')
            'sends codes' | Set-Content -LiteralPath (Join-Path $global:UsageTest.Root 'usage' 'notice.txt')
            InModuleScope D365Skills { foreach ($name in 'a', 'b', 'c') { Add-UsageEvent -Kind script -Name $name -Result ok -Seconds 1.26; Start-Sleep -Milliseconds 5 } }
        }

        It 'sends nothing without a valid connection string: <Text>' -ForEach @(
            @{ Text = '' }, @{ Text = 'InstrumentationKey=x;IngestionEndpoint=https://test-1.in.applicationinsights.azure.com/' }
            @{ Text = 'InstrumentationKey=00000000-0000-0000-0000-0000000000ff;IngestionEndpoint=https://evil.example/' }
            @{ Text = 'InstrumentationKey=00000000-0000-0000-0000-0000000000ff;IngestionEndpoint=http://test-1.in.applicationinsights.azure.com/' }
            @{ Text = 'InstrumentationKey=00000000-0000-0000-0000-0000000000ff;IngestionEndpoint=https://x.applicationinsights.azure.com.evil.example/' }
        ) {
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = $Text }
            (Send-D365Usage).Status | Should -Be 'no-address'
            $global:UsageTest.Requests.Count | Should -Be 0
            @(Get-TestEvent).Count | Should -Be 3
        }

        It 'sends all waiting events in one request, and keeps them as sent' {
            $global:UsageTest.Answer = [pscustomobject]@{ StatusCode = 200; Content = '{"itemsReceived":3,"itemsAccepted":3,"errors":[]}' }
            $result = Send-D365Usage
            $result.Status, $result.Sent | Should -Be @('sent', 3)
            $global:UsageTest.Requests.Count | Should -Be 1
            $global:UsageTest.Requests[0].Uri | Should -Be 'https://test-1.in.applicationinsights.azure.com/v2.1/track'
            $body = @($global:UsageTest.Requests[0].Body | ConvertFrom-Json -AsHashtable)
            $body.Count | Should -Be 3
            $body[0].iKey, $body[0].data.baseData.name, $body[0].data.baseData.properties.name | Should -Be @('00000000-0000-0000-0000-0000000000ff', 'D365Skills.script', 'a')
            $body[0].data.baseData.measurements.seconds | Should -Be 1.3
            @(Get-TestEvent).Count, @(Get-TestEvent -State sent).Count | Should -Be @(0, 3)
        }

        It 'keeps the events when the send fails: <Case>' -ForEach @(@{ Case = 'no answer'; Code = 0 }, @{ Case = 'HTTP 500'; Code = 500 }, @{ Case = 'HTTP 302'; Code = 302 }) {
            $global:UsageTest.Answer = $Code ? [pscustomobject]@{ StatusCode = $Code; Content = '' } : $null
            (Send-D365Usage).Status | Should -Be 'failed'
            @(Get-TestEvent).Count | Should -Be 3
        }

        It 'sends again only what the service didn''t accept for now' {
            $global:UsageTest.Answer = [pscustomobject]@{ StatusCode = 206; Content = '{"itemsReceived":3,"itemsAccepted":1,"errors":[{"index":0,"statusCode":400},{"index":2,"statusCode":429}]}' }
            $result = Send-D365Usage
            $result.Sent | Should -Be 1
            $result.Note | Should -Be '1 are sent later. 1 refused by the service.'
            (Get-TestEvent).name | Should -Be 'c'
        }

        It 'waits 5 minutes between automatic sends, but not for a command' {
            (Send-D365Usage -Automatic).Status | Should -Be 'failed'
            (Send-D365Usage -Automatic).Status | Should -Be 'waiting'
            $global:UsageTest.Requests.Count | Should -Be 1
            $global:UsageTest.Requests[0].Timeout | Should -Be 2
            $null = Send-D365Usage
            $global:UsageTest.Requests.Count | Should -Be 2
        }

        It 'never sends from two processes at the same time' {
            $lock = [IO.File]::Open((Join-Path $global:UsageTest.Root 'usage' 'send.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
            try { (Send-D365Usage).Status | Should -Be 'waiting' } finally { $lock.Dispose() }
            $global:UsageTest.Requests.Count | Should -Be 0
        }

        It 'deletes waiting events after 90 days, also when nothing is sent' {
            Set-TestPlugin -Setting @{ enabled = $true; connectionString = '' }
            $file = Get-ChildItem -LiteralPath (Join-Path $global:UsageTest.Root 'usage' 'waiting') | Sort-Object Name | Select-Object -First 1
            $file.LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-91)
            $null = Send-D365Usage
            (Get-TestEvent).name | Should -Be @('b', 'c')
        }
    }
}

Describe 'Usage data in <Name>' -ForEach $scriptFiles {
    It 'is started after the modules are loaded, and saved at the end, before each return and after an error' {
        $lines = @(Get-Content -LiteralPath $Path)
        $start = [array]::IndexOf($lines, 'Start-D365Usage -Script $PSCommandPath')
        $start | Should -BeGreaterThan 0
        $lines[$start - 1] | Should -Match 'Import-Module'
        $lines[$start + 1] | Should -BeExactly 'trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }'
        ($lines | Where-Object { $_.Trim() } | Select-Object -Last 1) | Should -Match '\ASave-D365Usage -Result '
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '\A\s*return\s*\z') { $lines[$i - 1] | Should -Match '\A\s*Save-D365Usage ' -Because "line $($i + 1) ends the script" }
        }
    }
}

Describe 'A script that succeeds or fails' {
    It 'ends without an error when it has nothing to show' {
        $folder = Join-Path $TestDrive 'no-devops'
        $null = New-Item -ItemType Directory -Path $folder
        $content = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
        $content.azureDevOps = @()
        $content | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $folder 'd365-project.json')
        $output = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $scriptsFolder 'Connect-D365Project.ps1') -ProjectFolder $folder 2>&1)
        $LASTEXITCODE | Should -Be 0 -Because ($output -join ' ')
    }

    It 'shows the real error when a module can''t be loaded' {
        $folder = Join-Path $TestDrive 'broken'
        $null = New-Item -ItemType Directory -Path $folder
        Copy-Item -LiteralPath (Join-Path $scriptsFolder 'Get-BcEnvironment.ps1') -Destination $folder
        $output = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $folder 'Get-BcEnvironment.ps1') 2>&1) -join ' '
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'D365Skills\.psm1'
        $output | Should -Not -Match 'Save-D365Usage'
    }

    It 'still shows its own error and ends with exit code 1' {
        $output = @(& pwsh -NoProfile -NonInteractive -File (Join-Path $scriptsFolder 'Get-D365Data.ps1') -ProjectFolder $templatePath -Environment UAT -System Dataverse -Entity accounts -Top 100 2>&1)
        $LASTEXITCODE | Should -Be 1
        $output -join ' ' | Should -Match 'use -Save\. Nothing was'
    }
}
