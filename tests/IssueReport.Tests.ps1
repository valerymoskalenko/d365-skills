#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. Nothing is sent: the module only builds a text and a link.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $pluginRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).ProviderPath
    foreach ($module in 'D365Skills', 'IssueReport') { Import-Module (Join-Path $pluginRoot 'scripts' "$module.psm1") -Force }

    # A copy of a plugin with its own manifest, so that the tests don't depend on the name of this one.
    $testPlugin = Join-Path $TestDrive 'plugin'
    $null = New-Item -ItemType Directory -Path (Join-Path $testPlugin '.claude-plugin')
    function Set-TestManifest {
        param([hashtable]$Value = @{ name = 'd365-skills'; version = '1.2.3'; repository = 'https://github.com/contoso/d365-skills' })
        $Value | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $testPlugin '.claude-plugin' 'plugin.json') -Encoding utf8
    }
    Set-TestManifest

    # Two projects next to each other, as consultants have them.
    $projects = Join-Path $TestDrive 'CodeRepo'
    foreach ($name in 'Contoso', 'Fabrikam') {
        $null = New-Item -ItemType Directory -Path (Join-Path $projects $name)
        (Get-Content -LiteralPath (Join-Path $pluginRoot 'templates' 'd365-project.json') -Raw) -creplace 'Contoso', $name -creplace 'contoso', $name.ToLowerInvariant() |
            Set-Content -LiteralPath (Join-Path $projects $name 'd365-project.json') -Encoding utf8
    }
    $project = Join-Path $projects 'Contoso'

    function New-ReportFile {
        param([Parameter(Mandatory)][object]$Value)
        $path = Join-Path $TestDrive "report-$([guid]::NewGuid().ToString('N')).json"
        $text = $Value -is [string] ? $Value : ($Value | ConvertTo-Json)
        [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
        return $path
    }
    function Get-TestReport {
        param([hashtable]$Value, [string]$Folder = $project)
        New-IssueReport -ReportFile (New-ReportFile -Value $Value) -PluginRoot $testPlugin -ProjectFolder $Folder
    }
}

Describe 'Remove-PrivateText' {
    It 'removes <Case>' -ForEach @(
        @{ Case = 'a Windows path'; Text = 'at C:\CodeRepo\Client\x.json: stop'; Expected = 'at [path removed]: stop' }
        @{ Case = 'a Windows path with spaces'; Text = '"C:\Data\Jane Doe\My Work\x.json" is missing'; Expected = '"[path removed]" is missing' }
        @{ Case = 'a network path'; Text = 'see \\server\share\x.txt'; Expected = 'see [path removed]' }
        @{ Case = 'a macOS path'; Text = 'at /Users/jane/work/x.json'; Expected = 'at [path removed]' }
        @{ Case = 'a home path'; Text = 'at ~/work/x.json'; Expected = 'at [path removed]' }
        @{ Case = 'a Git Bash path'; Text = 'at /c/CodeRepo/x.json'; Expected = 'at [path removed]' }
        @{ Case = 'an email address'; Text = 'as jane.doe@fabrikam.com now'; Expected = 'as [email removed] now' }
        @{ Case = 'a link'; Text = 'open https://erp.example.com/data?x=1 now'; Expected = 'open [link removed] now' }
        @{ Case = 'an environment address'; Text = 'host contoso-uat.crm4.dynamics.com failed'; Expected = 'host [address removed] failed' }
        @{ Case = 'an ID'; Text = 'tenant 00000000-0000-0000-0000-000000000001'; Expected = 'tenant [ID removed]' }
        @{ Case = 'an IP address'; Text = 'from 10.20.30.40 today'; Expected = 'from [IP removed] today' }
        @{ Case = 'a bearer token'; Text = 'Authorization: Bearer abcdef1234567'; Expected = 'Authorization: Bearer [key removed]' }
        @{ Case = 'a password'; Text = 'password=Made-Up-1234 used'; Expected = 'password=[key removed] used' }
        @{ Case = 'a sign-in code'; Text = 'back?code=0.MadeUp12345&state=1'; Expected = 'back?code=[key removed]&state=1' }
        @{ Case = 'a long key'; Text = 'key abcdefghij0123456789abcdefghij0123456789 end'; Expected = 'key [key removed] end' }
        @{ Case = 'invisible characters'; Text = "a`u{202E}b`u{200B}c"; Expected = 'abc' }
    ) {
        Remove-PrivateText -Text $Text -Count ([ordered]@{}) | Should -BeExactly $Expected
    }

    It 'keeps <Case>' -ForEach @(
        @{ Case = 'a Microsoft Learn address'; Text = 'https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/troubleshoot-service-authentication' }
        @{ Case = 'a version of F&O'; Text = 'version 10.0.2095.44' }
        @{ Case = 'names of entities and scripts'; Text = 'CustomersV3 in Get-D365Data.ps1: HTTP 401, read/write' }
        @{ Case = 'an OData error code'; Text = '{"error":{"code":"BadRequest","message":"No HTTP resource"}}' }
        @{ Case = 'a date and a time'; Text = '2026-12-24T10:15:00Z' }
        @{ Case = 'lines and tabs'; Text = "a`n`tb" }
    ) {
        Remove-PrivateText -Text $Text -Count ([ordered]@{}) | Should -BeExactly $Text
    }

    It 'removes the query of a Microsoft Learn address, and keeps the place in the plugin' {
        Remove-PrivateText -Text 'https://learn.microsoft.com/a?tenant=1#b' -Count ([ordered]@{}) | Should -BeExactly 'https://learn.microsoft.com/a'
        $place = Join-Path $testPlugin 'scripts' 'Get-D365ColumnRequirement.ps1'
        Remove-PrivateText -Text "at ${place}: line 12" -PluginRoot $testPlugin -Count ([ordered]@{}) | Should -Match '\Aat <plugin>[\\/]scripts[\\/]Get-D365ColumnRequirement\.ps1: line 12\z'
        Remove-PrivateText -Text "at $($place.Replace('\', '/')): line 12" -PluginRoot $testPlugin -Count ([ordered]@{}) | Should -Be 'at <plugin>/scripts/Get-D365ColumnRequirement.ps1: line 12'
    }

    It 'removes names as whole words, and longer names also inside other names' {
        $words = 'Contoso', 'Acme', 'ABC'
        Remove-PrivateText -Text 'contoso ContosoExtensions Acme Acmeba ABC abc ABCD' -Word $words -Count ([ordered]@{}) |
            Should -BeExactly '[name removed] [name removed] [name removed] Acmeba [name removed] abc ABCD'
    }

    It 'counts what it removed' {
        $count = [ordered]@{}
        $null = Remove-PrivateText -Text 'a@contoso.com, c@fabrikam.com, 10.0.0.1' -Count $count
        $count['email address'] | Should -Be 2
        $count['IP address'] | Should -Be 1
    }
}

Describe 'Get-PrivateWord' {
    It 'reads this project and the projects next to it' {
        $private = Get-PrivateWord -ProjectFolder $project
        $private.Files | Should -Be 2
        $private.Unread | Should -Be 0
        foreach ($word in 'Contoso', 'Fabrikam', 'contoso-uat', 'consultant@partner.example', '00000000-0000-0000-0000-000000000001') { $private.Word | Should -Contain $word }
    }

    It 'reads all projects from the folder that contains them' {
        (Get-PrivateWord -ProjectFolder $projects).Files | Should -Be 2
    }

    It 'has no common words, so that the text stays readable' {
        $private = Get-PrivateWord -ProjectFolder $project
        foreach ($word in 'UAT', 'PROD', 'D365', 'Implementation', 'D365 Implementation', 'personal', 'guest', 'dynamics', 'com', 'USA') { $private.Word | Should -Not -Contain $word }
    }

    It 'counts a project file that can''t be read, and still uses its folder name' {
        $folder = Join-Path $TestDrive 'Other' 'Tailspin'
        $null = New-Item -ItemType Directory -Path $folder
        Set-Content -LiteralPath (Join-Path $folder 'd365-project.json') -Value '{ not json'
        $private = Get-PrivateWord -ProjectFolder $folder
        $private.Unread | Should -Be 1
        $private.Word | Should -Contain 'Tailspin'
        (Get-TestReport -Folder $folder -Value @{ kind = 'problem'; title = 'A'; what = 'B' }).Note | Should -BeLike '*1 project file(s) could not be read*'
    }
}

Describe 'New-IssueReport' {
    It 'builds the text and a link to the form in the repository of the running plugin' {
        $report = Get-TestReport -Value @{
            kind = 'problem'; title = 'data-read stops for Contoso'; skill = 'data-read'; what = "Fabrikam & co: `"no rows`""; output = "line 1`nline 2"
        }
        $report.Status | Should -Be 'draft'
        $report.Title | Should -BeExactly 'data-read stops for [name removed]'
        $report.LinkHasText | Should -BeTrue
        $report.Text | Should -Not -Match 'Contoso|Fabrikam'
        $report.Text.Contains("### Message or output`n`n``````text`nline 1`nline 2`n``````") | Should -BeTrue
        $report.Text | Should -BeLike "*### Environment`n`nd365-skills 1.2.3, *PowerShell 7.*"
        $uri = [uri]$report.Link
        $uri.GetLeftPart('Path') | Should -BeExactly 'https://github.com/contoso/d365-skills/issues/new'
        $query = [System.Web.HttpUtility]::ParseQueryString($uri.Query)
        $query['template'] | Should -Be 'problem.yml'
        $query['title'] | Should -BeExactly $report.Title
        $query['what'] | Should -BeExactly '[name removed] & co: "no rows"'
        # GitHub answers 404 to a link with labels from a person who can't set them. The form sets them.
        $query['labels'] | Should -BeNullOrEmpty
    }

    It 'has no mention of a person and no link to an issue of the plugin' {
        $report = Get-TestReport -Value @{ kind = 'idea'; title = 'See #12'; need = 'Ask @alex about #345' }
        $report.Title | Should -BeExactly 'See no. 12'
        $report.Text | Should -BeLike '*Ask (at)alex about no. 345*'
        $report.Link | Should -BeLike '*template=idea.yml*'
    }

    It 'gives a link with only the title when the text is too long, and says so' {
        $report = Get-TestReport -Value @{ kind = 'problem'; title = 'Long'; what = ('word ' * 2000) }
        $report.LinkHasText | Should -BeFalse
        $report.Link | Should -Be 'https://github.com/contoso/d365-skills/issues/new?template=problem.yml&title=Long'
        $report.Note | Should -BeLike '*too long*'
        $report.Text.Length | Should -BeGreaterThan 9000
    }

    It 'keeps only the last lines of a long output' {
        $report = Get-TestReport -Value @{ kind = 'problem'; title = 'A'; what = 'B'; output = (1..100 | ForEach-Object { "row $_" }) -join "`n" }
        $report.Text | Should -BeLike "*first lines cut]`nrow 41`n*row 100*"
    }

    It 'says that names were not looked for without a project file' {
        $folder = Join-Path $TestDrive 'Empty' 'Folder'
        $null = New-Item -ItemType Directory -Path $folder
        (Get-TestReport -Folder $folder -Value @{ kind = 'problem'; title = 'A'; what = 'B' }).Note | Should -BeLike '*client names were not looked for*'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'text that is not JSON'; Json = 'title: A'; Text = '*not valid JSON*' }
        @{ Case = 'another kind'; Json = '{"kind":"question","title":"A"}'; Text = "*'kind'*" }
        @{ Case = 'an unknown property'; Json = '{"kind":"problem","title":"A","what":"B","labels":"x"}'; Text = '*labels*' }
        @{ Case = 'a missing text'; Json = '{"kind":"problem","title":"A","what":" "}'; Text = "*'what' is missing*" }
        @{ Case = 'a number'; Json = '{"kind":"problem","title":5,"what":"B"}'; Text = "*'title' must be text*" }
    ) {
        $path = New-ReportFile -Value $Json
        { New-IssueReport -ReportFile $path -PluginRoot $testPlugin } | Should -Throw $Text
    }

    It 'stops when the plugin has no GitHub repository: <Repository>' -ForEach @(
        @{ Repository = '' }, @{ Repository = 'https://example.com/a/b' }, @{ Repository = 'https://github.com/a/b?x=1' }
    ) {
        try {
            Set-TestManifest -Value @{ name = 'd365-skills'; version = '1.2.3'; repository = $Repository }
            { Get-TestReport -Value @{ kind = 'problem'; title = 'A'; what = 'B' } } | Should -Throw '*no GitHub repository*'
        } finally { Set-TestManifest }
    }
}

Describe 'New-IssueReport.ps1' {
    It 'shows the link on one line, and the text after it' {
        $path = New-ReportFile -Value @{ kind = 'problem'; title = 'A'; what = ('word ' * 200) }
        $lines = @(& (Join-Path $pluginRoot 'scripts' 'New-IssueReport.ps1') -ReportFile $path -ProjectFolder $project)
        $lines[0] | Should -Be 'Status: draft (nothing was sent)'
        @($lines | Where-Object { $_ -match '\ALink: https://github\.com/\S+&environment=\S+\z' }).Count | Should -Be 1
        $lines[-1] | Should -BeLike '### What happened*### Environment*'
    }

    It 'shows a problem as a status' {
        $lines = @(& (Join-Path $pluginRoot 'scripts' 'New-IssueReport.ps1') -ReportFile (Join-Path $TestDrive 'missing.json'))
        $lines[0] | Should -Be 'Status: draft-error'
        $lines[1] | Should -BeLike 'Note: *Nothing was sent.'
    }
}

Describe 'The issue forms' {
    It 'have the same fields as the script: <Template>' -ForEach @(
        @{ Kind = 'problem'; Template = 'problem.yml' }
        @{ Kind = 'idea'; Template = 'idea.yml' }
    ) {
        $path = Join-Path -Path $pluginRoot -ChildPath '.github' -AdditionalChildPath 'ISSUE_TEMPLATE', $Template
        $ids = @(Select-String -LiteralPath $path -Pattern '\A\s+id: (\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        $labels = @(Select-String -LiteralPath $path -Pattern '\A\s+label: (.+?)\s*\z' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        $fields = InModuleScope IssueReport -Parameters @{ Kind = $Kind } { $script:Kinds[$Kind].Fields }
        $ids | Should -Be @($fields.Keys)
        $labels | Should -Be @($fields.Values)
        # GitHub's documentation describes links that fill in text fields only.
        Select-String -LiteralPath $path -Pattern '\A\s+- type: (?!markdown|input|textarea)' | Should -BeNullOrEmpty
    }
}
