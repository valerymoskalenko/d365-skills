#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'scripts' 'D365Skills.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..' 'scripts' 'AdoReport.psm1') -Force
    $templatePath = Join-Path $PSScriptRoot '..' 'templates' 'd365-project.json'
    $reportScript = Join-Path $PSScriptRoot '..' 'scripts' 'Get-AdoReport.ps1'
    $utc = [TimeZoneInfo]::Utc
    $now = [DateTimeOffset]::new(2026, 3, 12, 15, 0, 0, [TimeSpan]::Zero)   # a Thursday

    function New-TestUpdate {
        # One entry of the updates API. $ChangedDate = $null gives an update without System.ChangedDate.
        param([int]$Id, [AllowNull()][string]$ChangedDate, [hashtable]$Fields = @{}, [string]$RevisedDate = '9999-01-01T00:00:00Z')
        $all = @{} + $Fields
        if ($ChangedDate) { $all['System.ChangedDate'] = @{ newValue = $ChangedDate } }
        return @{ id = $Id; rev = $Id; revisedBy = @{ displayName = 'Alex' }; revisedDate = $RevisedDate; fields = $all }
    }
}

Describe 'Get-ReportWindow' {
    It 'uses exact hours for Days' {
        $window = Get-ReportWindow -Days 7 -Now $now -TimeZone $utc
        $window.Start | Should -Be $now.AddDays(-7)
        $window.End | Should -Be $now
    }

    It 'starts the week on <WeekStart>' -ForEach @(
        @{ WeekStart = 'Monday'; Expected = '2026-03-09 00:00' }
        @{ WeekStart = 'Sunday'; Expected = '2026-03-08 00:00' }
        @{ WeekStart = 'Thursday'; Expected = '2026-03-12 00:00' }
    ) {
        $window = Get-ReportWindow -ThisWeek -WeekStart $WeekStart -Now $now -TimeZone $utc
        $window.Start.ToString('yyyy-MM-dd HH:mm') | Should -Be $Expected
    }

    It 'uses local midnight, also in a week when the clocks change' {
        # US daylight saving time started on Sunday 2026-03-08.
        $eastern = [TimeZoneInfo]::FindSystemTimeZoneById('Eastern Standard Time')
        $sunday = Get-ReportWindow -ThisWeek -WeekStart Sunday -Now $now -TimeZone $eastern
        $monday = Get-ReportWindow -ThisWeek -WeekStart Monday -Now $now -TimeZone $eastern
        $sunday.Start.UtcDateTime.ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-03-08 05:00'
        $monday.Start.UtcDateTime.ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-03-09 04:00'
    }

    It 'includes the whole Until day' {
        $window = Get-ReportWindow -Since '2026-03-01' -Until '2026-03-05' -Now $now -TimeZone $utc
        $window.End.ToString('yyyy-MM-dd HH:mm') | Should -Be '2026-03-06 00:00'
    }

    It 'rejects wrong periods' {
        { Get-ReportWindow -Since '03/01/2026' -Now $now -TimeZone $utc } | Should -Throw -ExpectedMessage '*Since must be a date*'
        { Get-ReportWindow -Until '2026-03-01' -Now $now -TimeZone $utc } | Should -Throw -ExpectedMessage '*Until needs Since*'
        { Get-ReportWindow -Since '2026-04-01' -Now $now -TimeZone $utc } | Should -Throw -ExpectedMessage '*empty*'
    }
}

Describe 'Reading one project' {
    BeforeAll {
        $config = Get-D365ProjectConfig -Path $templatePath
        $window = Get-ReportWindow -Days 7 -Now $now -TimeZone $utc
    }
    BeforeEach {
        # A small fake Azure DevOps project. 'Resolved' is open for Bug but closed for Request.
        $script:fake = @{
            OpenIds = @(1, 2, 3); ChangedIds = @(1, 3); Missing = @(); Queries = [System.Collections.Generic.List[string]]::new()
            Items = @{
                1 = @{ 'System.WorkItemType' = 'Bug'; 'System.Title' = 'Posting fails'; 'System.State' = 'Resolved'
                    'System.ChangedDate' = '2026-03-11T10:00:00Z'; 'System.AssignedTo' = @{ displayName = 'Sam' }
                    'System.IterationPath' = 'D365\Sprint 1'; 'System.Tags' = 'urgent' }
                2 = @{ 'System.WorkItemType' = 'Request'; 'System.Title' = 'Done'; 'System.State' = 'Resolved'
                    'System.ChangedDate' = '2026-01-01T10:00:00Z' }
                3 = @{ 'System.WorkItemType' = 'Custom'; 'System.Title' = 'Unknown type'; 'System.State' = 'Waiting'
                    'System.ChangedDate' = '2026-03-04T10:00:00Z' }
            }
            Updates = @{
                1 = @(
                    (New-TestUpdate -Id 1 -ChangedDate '2026-02-01T10:00:00Z' -RevisedDate '2026-03-10T10:00:00Z' -Fields @{
                            'System.State' = @{ newValue = 'New' } })
                    (New-TestUpdate -Id 2 -ChangedDate '2026-03-10T10:00:00Z' -RevisedDate '2026-03-11T10:00:00Z' -Fields @{
                            'System.State' = @{ oldValue = 'New'; newValue = 'Active' } })
                    (New-TestUpdate -Id 3 -ChangedDate '2026-03-11T10:00:00Z' -Fields @{
                            'System.State'   = @{ oldValue = 'Active'; newValue = 'Resolved' }
                            'System.History' = @{ newValue = '<div>Fixed | <b>please test</b></div>' } })
                )
            }
        }
        Mock -ModuleName AdoReport New-AdoSession {
            [pscustomobject]@{ Id = 'x'; Organization = 'contoso'; Project = 'D365'; WebUrl = 'https://dev.azure.com/contoso/D365' }
        }
        Mock -ModuleName AdoReport Remove-AdoSession { }
        Mock -ModuleName AdoReport Invoke-AdoRead {
            if ($RelativeUrl -like 'wit/workitemtypes*') {
                return @{ value = @(
                        @{ name = 'Bug'; states = @(@{ name = 'New'; category = 'Proposed' }, @{ name = 'Active'; category = 'InProgress' },
                                @{ name = 'Resolved'; category = 'Resolved' }, @{ name = 'Closed'; category = 'Completed' }) }
                        @{ name = 'Request'; states = @(@{ name = 'Resolved'; category = 'Completed' }, @{ name = 'Removed'; category = 'Removed' }) }
                    ) }
            }
            if ($RelativeUrl -like 'wit/wiql*') {
                $script:fake.Queries.Add($Body)
                $ids = if ($Body -like '*System.ChangedDate] >=*') { $script:fake.ChangedIds } else { $script:fake.OpenIds }
                return @{ workItems = @($ids | ForEach-Object { @{ id = $_ } }) }
            }
            if ($RelativeUrl -like 'wit/workitemsbatch*') {
                $ids = ($Body | ConvertFrom-Json).ids
                return @{ value = @($ids | ForEach-Object {
                            if ($_ -in $script:fake.Missing) { $null } else { @{ id = $_; fields = $script:fake.Items[[int]$_] } } }) }
            }
            if ($RelativeUrl -match 'workItems/(\d+)/updates') { return @{ value = @($script:fake.Updates[[int]$Matches[1]]) } }
            throw "Unexpected request: $RelativeUrl"
        }
        $arguments = @{ Config = $config; Entry = $config.AzureDevOps[0]; Window = $window }
    }

    It 'checks the state category per work item type and keeps unknown states' {
        $report = Get-AdoProjectReport @arguments
        $report.Status | Should -Be 'ok' -Because $report.Message
        $report.Open.Id | Should -Be @(1, 3)
        $report.Open[0].Iteration, $report.Open[0].Tags | Should -Be @('D365\Sprint 1', 'urgent')
        $report.Account | Should -Be 'consultant@partner.example'
    }

    It 'excludes only state names that are closed in every type' {
        $null = Get-AdoProjectReport @arguments
        $openQuery = $fake.Queries | Where-Object { $_ -like '*System.State] NOT IN*' }
        $openQuery | Should -BeLike '*Closed*'
        $openQuery | Should -Not -BeLike '*Resolved*'
    }

    It 'summarizes only the changes in the period' {
        $report = Get-AdoProjectReport @arguments
        $report.Changed.Count | Should -Be 1
        $report.Changed[0].IsNew | Should -BeFalse
        $report.Changed[0].Details[0] | Should -Be 'State: New -> Active -> Resolved'
        $report.Changed[0].CommentCount | Should -Be 1
        $report.Changed[0].CommentText | Should -BeNullOrEmpty
    }

    It 'does not use revisedDate as the date of a change' {
        # Revision 1 was made in February; its revisedDate (the date of revision 2) is in the period.
        $report = Get-AdoProjectReport @arguments
        $report.Changed[0].IsNew | Should -BeFalse
        $report.Changed[0].UpdateCount | Should -Be 2
    }

    It 'ignores link-only updates without a date' {
        $fake.Updates[1] += @{ id = 4; rev = 3; revisedDate = '2026-03-11T11:00:00Z'; relations = @{ added = @() } }
        (Get-AdoProjectReport @arguments).Status | Should -Be 'ok'
    }

    It 'is incomplete when <Case>' -ForEach @(
        @{ Case = 'a field change has no date'
            Change = { param($f) $f.Updates[1] += New-TestUpdate -Id 4 -Fields @{ 'System.State' = @{ oldValue = 'Resolved'; newValue = 'Closed' } } } }
        @{ Case = 'an item can not be read'; Change = { param($f) $f.Missing = @(1) } }
        @{ Case = 'the history does not explain the change date'; Change = { param($f) $f.Updates[1] = @() } }
        @{ Case = 'an item has no change date'; Change = { param($f) $f.Items[3].Remove('System.ChangedDate') } }
    ) {
        & $Change $fake
        $report = Get-AdoProjectReport @arguments
        $report.Status | Should -Be 'incomplete' -Because $report.Message
        $report.Message | Should -Not -BeNullOrEmpty
    }

    It 'is incomplete, not "not found", when the history of one item is not found' {
        $fake.Items[3].'System.ChangedDate' = '2026-03-10T10:00:00Z'
        Mock -ModuleName AdoReport Invoke-AdoRead -ParameterFilter { $RelativeUrl -like '*workItems/3/updates*' } {
            $exception = [System.InvalidOperationException]::new('not found (HTTP 404).')
            $exception.Data['D365Status'] = 'not-found'
            throw $exception
        }
        $report = Get-AdoProjectReport @arguments
        $report.Status | Should -Be 'incomplete' -Because $report.Message
        $report.Message | Should -BeLike '*history of 1 changed item(s) was not found*: 3.'
        $report.Changed.Count | Should -Be 1
        $report.Open.Id | Should -Be @(1, 3)
    }

    It 'stops for any other problem with the history, such as a sign-in that ended' {
        Mock -ModuleName AdoReport Invoke-AdoRead -ParameterFilter { $RelativeUrl -like '*workItems/1/updates*' } {
            $exception = [System.InvalidOperationException]::new('Sign in first.')
            $exception.Data['D365Status'] = 'sign-in-required'
            throw $exception
        }
        $report = Get-AdoProjectReport @arguments
        $report.Status | Should -Be 'sign-in-required'
        $report.Open | Should -BeNullOrEmpty
    }

    It 'is incomplete when a limit is reached' {
        (Get-AdoProjectReport @arguments -MaxOpen 2).Status | Should -Be 'incomplete'
        $fake.Items[3].'System.ChangedDate' = '2026-03-10T10:00:00Z'
        (Get-AdoProjectReport @arguments -MaxChanged 1).Message | Should -BeLike '*More than 1 items*'
    }

    It 'recognizes new, closed and reopened items' {
        $fake.Updates[1] = @(
            (New-TestUpdate -Id 1 -ChangedDate '2026-03-10T10:00:00Z' -Fields @{ 'System.State' = @{ newValue = 'New' } })
            (New-TestUpdate -Id 2 -ChangedDate '2026-03-11T10:00:00Z' -Fields @{ 'System.State' = @{ oldValue = 'New'; newValue = 'Closed' } }))
        $change = (Get-AdoProjectReport @arguments).Changed[0]
        $change.IsNew, $change.IsClosed | Should -Be @($true, $true)

        $fake.Updates[1] = @(New-TestUpdate -Id 5 -ChangedDate '2026-03-11T10:00:00Z' -Fields @{
                'System.State' = @{ oldValue = 'Closed'; newValue = 'Active' } })
        (Get-AdoProjectReport @arguments).Changed[0].IsReopened | Should -BeTrue
    }

    It 'drops partial results and keeps the status after an error' {
        Mock -ModuleName AdoReport Invoke-AdoRead { throw 'The connection was lost' } -ParameterFilter { $RelativeUrl -like '*/updates*' }
        $report = Get-AdoProjectReport @arguments
        $report.Status | Should -Be 'failed'
        $null -eq $report.Open | Should -BeTrue
        $null -eq $report.Changed | Should -BeTrue
    }

    It 'treats a missing query result as an error, not as zero items' {
        Mock -ModuleName AdoReport Invoke-AdoRead { @{} } -ParameterFilter { $RelativeUrl -like 'wit/wiql*' }
        (Get-AdoProjectReport @arguments).Status | Should -Be 'failed'
    }

    It 'reports zero changes as ok when the project was read' {
        $fake.ChangedIds = @()
        $report = Get-AdoProjectReport @arguments
        $report.Status | Should -Be 'ok' -Because $report.Message
        $null -eq $report.Changed | Should -BeFalse
        $report.Changed.Count | Should -Be 0
    }
}

Describe 'Markdown report' {
    BeforeAll { $window = Get-ReportWindow -Days 7 -Now $now -TimeZone $utc }

    It 'never shows an unread project as zero and warns about client data' {
        $empty = New-ReportRow -Name 'Contoso' -AdoProject 'contoso/D365' -Status 'ok' -Account 'me@contoso.com'
        $empty.Open = @(); $empty.Changed = @()
        $blocked = New-ReportRow -Name 'Fabrikam' -AdoProject 'fabrikam/ERP' -Status 'network-rule' -Message 'Use a US network' -Account 'me@fabrikam.com'
        $text = ConvertTo-AdoReportMarkdown -Report @($empty, $blocked) -Window $window
        $text | Should -BeLike '*Not read: Fabrikam*'
        $text | Should -BeLike '*| Fabrikam | fabrikam/ERP |  | network-rule | not read | not read | not read | not read |*'
        $text | Should -BeLike '*| Contoso | contoso/D365 | me@contoso.com | ok | 0 | 0 | 0 | 0 |*'
        $text | Should -Not -BeLike '*me@fabrikam.com*'   # that account read nothing
        $text | Should -BeLike '*Do not send it to a client*'
    }

    It 'keeps comment text in angle brackets that is not an HTML tag' {
        $change = [pscustomobject]@{
            Item = [pscustomobject]@{ Id = 1; Url = 'https://dev.azure.com/x'; Type = 'Bug'; Title = 'T'; State = 'New' }
            Details = @('Comments: 1'); CommentText = @('<div>Read <CustTable> if qty < 10 and @<11111111-aaaa></div>')
            CommentCount = 1; People = @('Alex'); IsNew = $false; IsClosed = $false; IsReopened = $false
            LastChange = [DateTimeOffset]'2026-03-01T10:00:00Z'; UpdateCount = 1; UndatedFieldChanges = 0
        }
        $row = New-ReportRow -Name 'Contoso' -AdoProject 'contoso/D365' -Status 'ok'
        $row.Changed = @($change); $row.Open = @()
        ConvertTo-AdoReportMarkdown -Report @($row) -Window $window |
            Should -BeLike '*Comment: Read &lt;CustTable&gt; if qty &lt; 10 and @&lt;11111111-aaaa&gt;*'
    }

    It 'keeps work item text from changing the report' {
        $row = New-ReportRow -Name 'Contoso' -AdoProject 'contoso/D365' -Status 'ok'
        $row.Changed = @()
        $row.Open = @([pscustomobject]@{
                Id = 1; Type = 'Bug'; State = 'New'; Priority = '2'; AssignedTo = ''; Iteration = 'D365'; Tags = 'a | b'
                CreatedDate = $now; ChangedDate = $now; Url = 'https://dev.azure.com/x'
                Title = "a | b`n## Fake <img src=x> [link](https://evil.example) ![i](http://evil.example)"
            })
        $text = ConvertTo-AdoReportMarkdown -Report @($row) -Window $window
        $line = ($text -split "`n") | Where-Object { $_ -like '*Fake*' }
        @($line).Count | Should -Be 1
        $line | Should -BeLike '*a \| b*'
        $line | Should -Not -Match '<img|\]\(https://evil|[^\\]\[link|http://'
    }
}

Describe 'Open items' {
    It 'counts open items by type and state' {
        $items = @(
            [pscustomobject]@{ Type = 'Task'; State = 'New' }
            [pscustomobject]@{ Type = 'Bug'; State = 'New' }
            [pscustomobject]@{ Type = 'Bug'; State = 'Active' }
            [pscustomobject]@{ Type = 'Bug'; State = 'Active' })
        Get-OpenSummary -Item $items | Should -Be 'Bug: Active 2, New 1; Task: New 1'
        Get-OpenSummary -Item @() | Should -BeNullOrEmpty
    }

    It 'puts every list of open items after the changes of all projects' {
        $window = Get-ReportWindow -Days 7 -Now $now -TimeZone $utc
        $rows = foreach ($name in 'Contoso', 'Fabrikam') {
            $row = New-ReportRow -Name $name -AdoProject "$name/D365" -Status 'ok'
            $row.Changed = @()
            $row.Open = @([pscustomobject]@{
                    Id = 1; Type = 'Bug'; State = 'New'; Priority = '2'; AssignedTo = ''; Iteration = ''; Tags = ''
                    CreatedDate = $now; ChangedDate = $now; Url = 'https://dev.azure.com/x'; Title = "Open in $name"
                })
            $row
        }
        $text = ConvertTo-AdoReportMarkdown -Report $rows -Window $window
        $appendix = $text.IndexOf('# Appendix: open work items')
        $appendix | Should -BeGreaterThan $text.IndexOf('## Fabrikam')
        $text.IndexOf('Open in Contoso') | Should -BeGreaterThan $appendix
        $text.Substring(0, $appendix) | Should -BeLike '*Bug: New 1*'
    }
}

Describe 'Get-AdoReport.ps1' {
    BeforeAll {
        $root = Join-Path $TestDrive 'projects'
        foreach ($name in 'Alpha', 'Beta', 'Paused') {
            $config = Get-Content -LiteralPath $templatePath -Raw | ConvertFrom-Json -AsHashtable
            $config.name = $name
            $config.customerTenant.Remove('network')
            $config.active = ($name -ne 'Paused')
            $null = New-Item -ItemType Directory -Path (Join-Path $root $name) -Force
            $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $root $name 'd365-project.json')
        }
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'NoConfig') -Force
        # A fake az that always fails: the report must still be written, without any sign-in.
        $fakeBin = Join-Path $TestDrive 'bin'
        $null = New-Item -ItemType Directory -Path $fakeBin
        if ($IsWindows) {
            Set-Content -LiteralPath (Join-Path $fakeBin 'az.cmd') -Value '@exit /b 1'
        } else {
            $fakeAz = Join-Path $fakeBin 'az'
            Set-Content -LiteralPath $fakeAz -Value "#!/bin/sh`nexit 1"
            & chmod +x $fakeAz
        }
        $oldPath = $env:PATH
        $env:PATH = $fakeBin + [IO.Path]::PathSeparator + $env:PATH
        $oldLookup = $env:D365_SKILLS_IP_LOOKUP_URL
        $env:D365_SKILLS_IP_LOOKUP_URL = 'https://127.0.0.1:9/'   # never a real lookup from a test
    }
    AfterAll {
        $env:PATH = $oldPath
        $env:D365_SKILLS_IP_LOOKUP_URL = $oldLookup
    }

    It 'lists every active project and reports missing sign-ins' {
        $out = Join-Path $TestDrive 'out' 'all.md'
        $result = @(& $reportScript -Root $root -OutFile $out -InformationAction Ignore 6>$null)
        $result.Project | Should -Be @('Alpha', 'Beta')
        $result.Status | Should -Be @('sign-in-required', 'sign-in-required')
        $result.Open | Should -Be @('not read', 'not read')
        Get-Content -LiteralPath $out -Raw | Should -BeLike '*Not read: Alpha, Beta*'
    }

    It 'reads a named inactive project and explains names it can not use' {
        $result = @(& $reportScript -Root $root -Project Paused, NoConfig, Missing -OutFile (Join-Path $TestDrive 'out' 'named.md') 6>$null)
        ($result | Where-Object Project -EQ 'Paused').Status | Should -Be 'sign-in-required'
        ($result | Where-Object Project -EQ 'NoConfig').Note | Should -BeLike '*no d365-project.json*'
        ($result | Where-Object Project -EQ 'Missing').Note | Should -BeLike '*No such project*'
    }

    It 'reads project names that arrive as one value with commas, as "pwsh -File" passes a list' {
        $result = @(& $reportScript -Root $root -Project 'Alpha, Paused,Missing' -OutFile (Join-Path $TestDrive 'out' 'commas.md') 6>$null)
        $result.Project | Should -Be @('Missing', 'Alpha', 'Paused')
        ($result | Where-Object Project -EQ 'Missing').Note | Should -BeLike '*No such project*'
    }

    It 'reads a list of project names in a new process started with "pwsh -File"' {
        # The way Claude runs it from Bash, for example on macOS. The new process gets the fake az from PATH.
        $out = Join-Path $TestDrive 'out' 'file.md'
        $text = (& pwsh -NoProfile -File $reportScript -Root $root -Project 'Alpha,Missing' -OutFile $out 2>&1) -join "`n"
        $LASTEXITCODE | Should -Be 0
        $text | Should -BeLike '*Missing*No such project*'
        $text | Should -BeLike '*Alpha*sign-in-required*'
        Test-Path -LiteralPath $out | Should -BeTrue
    }

    It 'does not save a report about several projects in a project folder' {
        { & $reportScript -Root $root -OutFile (Join-Path $root 'Alpha' 'report.md') 6>$null } |
            Should -Throw -ExpectedMessage "*can't be saved in a project folder*"
    }

    It 'refuses two periods at once and an existing file' {
        $out = Join-Path $TestDrive 'out' 'exists.md'
        $null = New-Item -ItemType File -Path $out -Force
        { & $reportScript -Root $root -OutFile $out 6>$null } | Should -Throw -ExpectedMessage '*already exists*'
        { & $reportScript -Root $root -ThisWeek -Days 3 6>$null } | Should -Throw -ExpectedMessage '*Use only one of*'
    }
}
