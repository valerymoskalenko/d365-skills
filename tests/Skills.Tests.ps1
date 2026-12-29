#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Checks the skill files and the project instructions. Nothing is sent.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeDiscovery {
    # The skills are in skills\ and in the folders that plugin.json lists under "skills".
    $pluginRoot = Join-Path $PSScriptRoot '..'
    $manifest = Get-Content -LiteralPath (Join-Path $pluginRoot '.claude-plugin' 'plugin.json') -Raw | ConvertFrom-Json -AsHashtable
    $folders = @(Join-Path $pluginRoot 'skills') + @(@($manifest['skills']) | Where-Object { $_ } |
            ForEach-Object { Join-Path $pluginRoot ($_ -replace '\A\./', '') })
    $skillFolders = Get-ChildItem -LiteralPath $folders -Directory |
        ForEach-Object { @{ Name = $_.Name; Path = Join-Path $_.FullName 'SKILL.md'; Folder = $_.FullName } }
}

BeforeAll {
    $pluginRoot = Join-Path $PSScriptRoot '..'
    foreach ($module in 'D365Skills', 'ProjectNotes') { Import-Module (Join-Path $pluginRoot 'scripts' "$module.psm1") -Force }
}

Describe 'Skill <Name>' -ForEach $skillFolders {
    BeforeAll {
        $text = Get-Content -LiteralPath $Path -Raw
    }
    It 'has the same name as its folder' {
        $text | Should -Match "(?m)\A---\r?\nname: $Name\r?\n"
    }
    It 'has a description that fits in the skill list' {
        # Claude Code cuts a description after 1,536 characters, and the Agent Skills format allows 1,024.
        $description = [regex]::Match($text, '(?m)^description: (.+?)\r?$').Groups[1].Value
        $description.Length | Should -BeGreaterThan 0
        # Our own limit is shorter: with many skills, long descriptions are left out first.
        $description.Length | Should -BeLessOrEqual 700
    }
    It 'has only valid data-read conditions in its examples' {
        # Every -Where value in a skill must pass the same check as in Get-D365Data.ps1, so Claude never copies one
        # that fails. Placeholders such as <now, UTC> get a sample value.
        foreach ($found in [regex]::Matches($text, "-Where '([^']+)'")) {
            $value = $found.Groups[1].Value.Replace('<now, UTC>', '2026-03-05T14:00:00Z')
            if ($value -match '<') { continue }
            foreach ($condition in $value.Split(';')) {
                { ConvertTo-ODataCondition -Condition $condition.Trim() -System FinanceOperations } | Should -Not -Throw -Because $condition
            }
        }
    }
    It 'has a line for the project instructions' {
        $line = Get-Content -LiteralPath (Join-Path $Folder 'project-instructions.md') -Encoding utf8 | Where-Object { $_.Trim() } |
            Select-Object -First 1
        $line | Should -Match '\A\d{1,3} \S'
    }
}

Describe 'Batch jobs in issue-triage' {
    It 'has the reads that the method needs, as data-read commands' {
        $text = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'skills' 'issue-triage' 'SKILL.md') -Raw
        $text | Should -Match '(?m)^## Batch jobs'
        $text.Contains("-Entity BatchJobs -AllCompanies -Where 'Status eq enum:BatchStatus.Executing' -Count") | Should -BeTrue
        $text.Contains("-Where 'EndDateTime le datetime:<now, UTC>'") | Should -BeTrue
        $text.Contains("-OrderBy 'StartDateTime'") | Should -BeTrue
        # Microsoft documents the meaning of these values on Learn; the skill must link the pages it relies on.
        foreach ($page in 'workflow-system-architecture', 'priority-based-batch-scheduling', 'process-automation-not-running') {
            $text.Contains($page) | Should -BeTrue -Because $page
        }
    }
}

Describe 'When no script answers the question' {
    BeforeAll {
        # The same text in every skill, so that Claude does the same thing everywhere. Change it in all of them, or not at all.
        $rule = '**If no script here answers the question,** say which part is missing, and check the other skills of this plugin. If none fits, tell the user, and offer the choice: they look it up in the product with your steps, or you read it another way after their yes. Before that, name the environment, the account and the exact command. Use the project''s own sign-in (`AZURE_CONFIG_DIR` = `~/.azure-<azProfile>`), never the default one, and only for a read. Never do this after a denied or blocked command, or to get around `wrong-identity` or `network-rule`.'
        $skillsFolder = Join-Path $PSScriptRoot '..' 'skills'
    }
    It 'has the common rule in <_>' -ForEach 'data-read', 'issue-triage', 'builds-and-releases', 'ado-work-items' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $_ 'SKILL.md') -Raw
        $text.Contains($rule) | Should -BeTrue
        ([regex]::Matches($text, [regex]::Escape('**If no script here answers the question,**'))).Count | Should -Be 1
    }
    It 'keeps apart a change, a script that fails and a missing script, in data-read' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw
        $text | Should -Not -Match 'only with these scripts'
        $text.Contains('**Never change data, with any tool or command.**') | Should -BeTrue
        $text.Contains('**A script that fails, refuses a read or isn''t allowed is not a missing script.**') | Should -BeTrue
        # What the scripts refuse on purpose must stay refused in any other way too.
        $refused = [regex]::Match($text, '(?m)^- \*\*Never read in another way what the scripts refuse on purpose:\*\*.*$').Value
        foreach ($name in '`audits`', '`clientdata`', '`DualWriteProjectConfigurations`', 'secret') { $refused.Contains($name) | Should -BeTrue -Because $name }
    }
    It 'names in data-read every table and field that the scripts refuse' {
        # Without the names, Claude could think that no script fits, and offer another tool before a script refuses.
        Import-Module (Join-Path $PSScriptRoot '..' 'scripts' 'D365Skills.psm1') -Force
        $module = Import-Module (Join-Path $PSScriptRoot '..' 'scripts' 'DataRead.psm1') -Force -PassThru
        $names = & $module { $script:OwnScript.Keys; $script:HiddenFields.Keys; $script:HiddenFields.Values | ForEach-Object { $_.Fields } }
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw
        $refused = [regex]::Match($text, '(?m)^- \*\*Never read in another way what the scripts refuse on purpose:\*\*.*$').Value
        @($names).Count | Should -BeGreaterThan 10
        foreach ($name in $names) { $refused.Contains("``$name``") | Should -BeTrue -Because $name }
    }
    It 'bans changes to settings, flows and maps too, in data-read' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw
        [regex]::Match($text, '(?m)^- \*\*Never change data, with any tool or command\.\*\*.*$').Value | Should -Match 'settings.*flow.*map'
    }
    It 'says in <_> that a script that fails or refuses a read is not a missing script' -ForEach 'builds-and-releases', 'ado-work-items' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $_ 'SKILL.md') -Raw
        $text | Should -Match '\*\*A script that fails, refuses a read or isn''t allowed is not a missing script\.\*\*'
    }
    It 'has only one way to read the code history without a script, in ado-work-items' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'ado-work-items' 'SKILL.md') -Raw
        [regex]::Match($text, '(?m)^.*\*\*Don''t read the history in another way\*\*.*$').Value | Should -Match 'If no script here answers the question'
    }
    It 'says in issue-triage that a failed read is not worked around' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'issue-triage' 'SKILL.md') -Raw
        $text.Contains('If a read fails, is refused or isn''t allowed, don''t work around it.') | Should -BeTrue
    }
}

Describe 'Facts that the skills must state' {
    BeforeAll { $skillsFolder = Join-Path $PSScriptRoot '..' 'skills' }
    It 'says in data-read that the first access can add a user record to a production Dataverse environment' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw
        $text.Contains('https://learn.microsoft.com/power-platform/admin/create-users#add-users-to-dataverse') | Should -BeTrue
        $text | Should -Match 'user record'
        $text | Should -Match '(?s)guest.{0,400}before the first Dataverse command'
    }
    It 'explains empty text and null in data-read' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw
        $text.Contains('`Name eq text:`') | Should -BeTrue
        $text.Contains('`Name eq null`') | Should -BeTrue
    }
    It 'says in connect that other tools do not change the sign-in of az' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'connect' 'SKILL.md') -Raw
        foreach ($name in '`Switch-BapTenant`', '`Connect-AzAccount`', '`pac auth`', '`AZURE_CONFIG_DIR`') { $text.Contains($name) | Should -BeTrue -Because $name }
        $text | Should -Match 'default `az` profile.{0,120}another customer'
    }
    It 'has the certificate check for dual-write on a cloud-hosted VM, with commands that show no secret' {
        $path = Join-Path $skillsFolder 'issue-triage' 'references' 'dual-write-certificate.md'
        $path | Should -Exist
        (Get-Content -LiteralPath (Join-Path $skillsFolder 'issue-triage' 'SKILL.md') -Raw).Contains('references/dual-write-certificate.md') | Should -BeTrue
        $text = Get-Content -LiteralPath $path -Raw
        foreach ($fact in 'Microsoft-Dynamics-AX-DualWriteSync/Operational', 'Infrastructure.S2SCertThumbprint', 'NotAfter',
            'https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/dev-tools/secure-developer-vm') {
            $text.Contains($fact) | Should -BeTrue -Because $fact
        }
        # The commands run in Windows PowerShell 5.1 on the VM, read one key of web.config, and never print a message text.
        $code = ([regex]::Matches($text, '(?s)```powershell\r?\n(.*?)```') | ForEach-Object { $_.Groups[1].Value }) -join "`n"
        $code | Should -Not -BeNullOrEmpty
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        # The text of an event is only searched, for an error code or one of three fixed words. It is never shown.
        $allowed = '$text = [string]$_.Message + '' '' + $_.ToXml()'
        $code.Contains($allowed) | Should -BeTrue
        $rest = $code.Replace($allowed, '').Replace('[regex]::Match($text, ', '')
        $rest.Contains('$text') | Should -BeFalse
        # Pasted into a console, "else" on a new line would run as its own command.
        $code | Should -Not -Match '(?m)^\s*else\b'
        $rest | Should -Not -Match '\?\?|\?\.|&&|\|\||-Parallel|\.Message|ToXml|Set-|Remove-|New-|Export|Invoke-RestMethod|Invoke-WebRequest'
        $rest | Should -Not -Match '(?i)password|secret|appSettings|\[xml\]|Get-Content'
    }
    It 'never shows a dual-write log that could not be read as a log without events' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'issue-triage' 'references' 'dual-write-certificate.md') -Raw
        $block = ([regex]::Matches($text, '(?s)```powershell\r?\n(.*?)```') | ForEach-Object { $_.Groups[1].Value })[1]
        # Get-WinEvent is replaced: Windows only, and the test must not read a real log.
        function Get-WinEvent {
            [CmdletBinding()]
            param([string]$ListLog, [hashtable]$FilterHashtable)
            if ($ListLog) { return [pscustomobject]@{ LogName = $ListLog; IsEnabled = $true; RecordCount = 500 } }
            $null = $FilterHashtable
            Write-Error -Message 'Contoso-secret text' -ErrorId $global:CertificateTestErrorId
        }
        try {
            $global:CertificateTestErrorId = 'NoMatchingEventsFound'
            $none = (& ([scriptblock]::Create($block)) | Out-String)
            $global:CertificateTestErrorId = 'System.UnauthorizedAccessException'
            $refused = (& ([scriptblock]::Create($block)) | Out-String)
        } finally { Remove-Variable -Name CertificateTestErrorId -Scope Global -ErrorAction Ignore }
        $none | Should -Match 'Events in the last 7 days: 0'
        $refused | Should -Not -Match 'Events in the last 7 days'
        $refused | Should -Match 'Not read: System\.UnauthorizedAccessException'
        $refused | Should -Not -Match 'Contoso-secret'
    }
    It 'shows only a thumbprint or a fixed sentence, whatever web.config holds: <Case>' -ForEach @(
        @{ Case = 'a good thumbprint'; Line = '<add key="Infrastructure.S2SCertThumbprint" value="0123456789ABCDEF0123456789ABCDEF01234567" /><add key="Contoso" value="Contoso-secret" />'; Expected = 'No certificate with the thumbprint 0123456789ABCDEF0123456789ABCDEF01234567 in' }
        @{ Case = 'another text as the value'; Line = '<add key="Infrastructure.S2SCertThumbprint" value="Contoso-secret" />'; Expected = 'no thumbprint' }
        @{ Case = 'a longer value'; Line = '<add key="Infrastructure.S2SCertThumbprint" value="0123456789ABCDEF0123456789ABCDEF01234567Contoso-secret" />'; Expected = 'no thumbprint' }
        @{ Case = 'the value before the key'; Line = '<add value="Contoso-secret" key="Infrastructure.S2SCertThumbprint" />'; Expected = 'no thumbprint' }
    ) {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'issue-triage' 'references' 'dual-write-certificate.md') -Raw
        $block = ([regex]::Matches($text, '(?s)```powershell\r?\n(.*?)```') | ForEach-Object { $_.Groups[1].Value })[0]
        $file = Join-Path $TestDrive 'web.config'
        Set-Content -LiteralPath $file -Value $Line
        Mock Get-ChildItem { }
        $block = $block.Replace('K:\AosService\WebRoot\web.config', $file)
        $output = & ([scriptblock]::Create($block)) | Out-String
        $output | Should -Match $Expected
        $output | Should -Not -Match 'Contoso'
    }
}

Describe 'The sign-in in connect' {
    It 'needs a yes before the command that opens the browser' {
        $text = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'skills' 'connect' 'SKILL.md') -Raw
        $question = $text.IndexOf('**Ask first, every time, with the `AskUserQuestion` tool, and wait for the answer.**')
        $question | Should -BeGreaterThan 0
        $text.IndexOf("isn't the yes", $question) | Should -BeGreaterThan $question
        $text.IndexOf(' -SignIn "') | Should -BeGreaterThan $question
    }
}

Describe 'The skills about data, dual-write, environments, access and project setup' {
    BeforeAll {
        $skillsFolder = Join-Path $PSScriptRoot '..' 'skills'
        $common = [regex]::Match((Get-Content -LiteralPath (Join-Path $skillsFolder 'issue-triage' 'SKILL.md') -Raw),
            '\*\*If no script here answers the question,\*\*.*?`network-rule`\.').Value
    }
    It 'has the common rule for a missing script once in <_>' -ForEach 'dual-write', 'environments', 'connect', 'project-setup', 'access-check' {
        $common.Length | Should -BeGreaterThan 400
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $_ 'SKILL.md') -Raw
        $text.Contains($common) | Should -BeTrue
        ([regex]::Matches($text, [regex]::Escape('**If no script here answers the question,**'))).Count | Should -Be 1
    }
    It 'has only valid conditions in the reference files of <_> too' -ForEach 'dual-write', 'data-read' {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $skillsFolder $_ 'references') -Filter '*.md') {
            foreach ($found in [regex]::Matches((Get-Content -LiteralPath $file.FullName -Raw), "-Where '([^'<]+)'")) {
                foreach ($condition in $found.Groups[1].Value.Split(';')) {
                    { ConvertTo-ODataCondition -Condition $condition.Trim() -System FinanceOperations } | Should -Not -Throw -Because "$($file.Name): $condition"
                }
            }
        }
    }
    It 'keeps the rules that protect data and secrets in the SKILL.md of dual-write' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'dual-write' 'SKILL.md') -Raw
        foreach ($rule in 'a stopped map stops the sync for everyone', 'an initial sync can overwrite data', '`DualWriteProjectConfigurations`',
            '`msdyn_dualwriteruntimeconfigs`', '`msdyn_dualwriteorganizationconfigs`', 'Read a `production` environment only if the user asked for it in this chat',
            'https://learn.microsoft.com/power-platform/admin/create-users#add-users-to-dataverse') {
            $text.Contains($rule) | Should -BeTrue -Because $rule
        }
    }
    It 'keeps the rules of the solutions and the audit history in the SKILL.md of data-read' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw
        foreach ($rule in 'The value of an environment variable can be a key too: never read it', '**A name in the audit history isn''t proof that this person typed the change.**',
            'Before anyone deletes a column, name what `NotChecked` lists', '**0 rows is a result only if `Status` is `ok`.**', '**Always use single quotes**') {
            $text.Contains($rule) | Should -BeTrue -Because $rule
        }
        [regex]::Match($text, '(?m)^- \*\*Never change data, with any tool or command\.\*\*.*$').Value | Should -Match 'solutions.*import, export, publish, delete'
    }
    It 'never copies or tries out anything, creates only with its own script, and lists the environments, in environments' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'environments' 'SKILL.md') -Raw
        foreach ($rule in 'the user does it there. Don''t do it with another tool.', '**Never "test" a copy or a creation through the API**', '`ValidateOnly`',
            '**For a copy, always say that the target is overwritten**', '**Never advise to start an operation again while it runs.**',
            '**Never suggest changing the type of an entry in `d365-project.json`**', '`Get-D365Environment.ps1`', '`Get-BcEnvironment.ps1`',
            '**One change is possible: create one new UDE or USE**', '**Never run a command of d365bap.tools yourself**', '**Report it as started, never as finished.**') {
            $text.Contains($rule) | Should -BeTrue -Because $rule
        }
        Get-Content -LiteralPath (Join-Path $skillsFolder 'connect' 'SKILL.md') -Raw | Should -Not -Match 'Get-(D365|Bc)Environment\.ps1'
    }
    It 'has the rules for installing in connect, and the steps for each tool on both systems' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'connect' 'SKILL.md') -Raw
        $text | Should -Match '(?m)^## Install the tools\r?$'
        foreach ($rule in 'install only after a yes', 'Never run `sudo`', 'open a downloaded package only if its signature is what the steps say') {
            $text.Contains($rule) | Should -BeTrue -Because $rule
        }
        $steps = Get-Content -LiteralPath (Join-Path $skillsFolder 'connect' 'references' 'install-tools.md') -Raw
        foreach ($step in '--id Microsoft.PowerShell ', '--id Microsoft.AzureCLI ', '--id GitHub.cli ', 'install azure-cli', 'install gh', 'Developer ID Installer: Microsoft Corporation',
            'gh auth login --hostname github.com --web', 'Don''t run it for them') {
            $steps.Contains($step) | Should -BeTrue -Because $step
        }
    }
    It 'says in the SKILL.md of project-setup what never goes into the notes, and when nothing is written' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'project-setup' 'SKILL.md') -Raw
        foreach ($rule in '**Secrets,** or links that work without a sign-in', '**Another client.**', '**More about people** than their name, role and work email',
            '**Copies.**', '**Add, don''t rewrite.**', '**No secrets.**', 'If its status is `blocked`, write nothing', 'only if `PossibleSecrets` says `none found`',
            'Don''t change the client''s `.gitignore`', '**If there is one, don''t change the file.**') {
            $text.Contains($rule) | Should -BeTrue -Because $rule
        }
    }
    It 'keeps every rule of access-check in its SKILL.md' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'access-check' 'SKILL.md') -Raw
        foreach ($rule in '**Never remove access, and never change a license, a group, a team, a business unit or an account,**', 'isn''t a request to change something', '**Change access only as described in "Give access"', '**Never say "Alex has access".**', 'say this and ask first', 'by this read, Microsoft [adds that person]',
            'never check a list of people', '**No opinion on roles.**', 'Don''t suggest a VPN', '**Only sign-ins with a page are in the log.**') {
            $text.Contains($rule) | Should -BeTrue -Because $rule
        }
    }
    It 'keeps in <Skill> the rules that were only in a reference file after the merge' -ForEach @(
        @{ Skill = 'connect'; Rules = 'Never ask for, accept or type', 'After `network-rule`, don''t use the browser, even if the user asks',
            'After `access-denied`, the browser with the same account can''t read more', 'After `wrong-identity`, use the browser only with the account that the configuration names',
            'For a purpose in `access`, it must be that account: if not, stop and tell the user', 'continue only after the user confirms it',
            'Don''t click anything that saves, sends, approves, starts, stops or deletes', 'Don''t save pages or screenshots in the project folder' }
        @{ Skill = 'environments'; Rules = 'whether its logs or unmanaged changes must be saved first', '"Transactionless Copy" already set to **Yes**',
            'administration mode', 'flows, connections, email and dual-write need work', 'can''t become a normal sandbox',
            'a production environment is marked as non-production in the file' }
        @{ Skill = 'project-setup'; Rules = 'otherwise tell the user the lines, and don''t read them', 'first show a short list and ask',
            'follow steps 3 to 7 of [new-project.md](references/new-project.md)', '`<scripts folder>` is `${CLAUDE_PLUGIN_ROOT}/scripts`' }
        @{ Skill = 'data-read'; Rules = 'can be set to Ready only after the cause is fixed', 'warn that it then runs again, and can post or send something' }
        @{ Skill = 'ado-work-items'; Rules = 'if the root folder isn''t clear, ask for it. Don''t search the whole disk', 'can be a wrong spelling: check it before you say "nothing found"' }
        @{ Skill = 'builds-and-releases'; Rules = '**Never approve, vote, complete, merge, abandon,', '`Production: none found by name` is not "it doesn''t deploy to production"' }
        @{ Skill = 'dual-write'; Rules = 'never "25 errors"', '`The run is waiting` isn''t "no errors"' }
    ) {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $Skill 'SKILL.md') -Raw
        foreach ($rule in $Rules) { $text.Contains($rule) | Should -BeTrue -Because $rule }
    }
    It 'has at most <Words> words in <Skill>' -ForEach @{ Skill = 'connect'; Words = 1800 }, @{ Skill = 'project-setup'; Words = 1800 },
    @{ Skill = 'dual-write'; Words = 1800 }, @{ Skill = 'environments'; Words = 2100 }, @{ Skill = 'data-read'; Words = 2600 }, @{ Skill = 'access-check'; Words = 2800 } {
        # A rule that protects something stays in SKILL.md: to make room, move an explanation to a reference file, never a
        # rule. access-check and environments are longer because the steps and the question of a change are in SKILL.md too.
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $Skill 'SKILL.md') -Raw
        @($text -split '\s+' | Where-Object { $_ }).Count | Should -BeLessOrEqual $Words
    }
    It 'sends only dual-write questions about the state of a map to one script' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'dual-write' 'SKILL.md') -Raw
        $text | Should -Match '\*\*Is a map running\?\*\* Only `Get-D365DualWriteState\.ps1` can answer this'
        Get-Content -LiteralPath (Join-Path $skillsFolder 'data-read' 'SKILL.md') -Raw | Should -Not -Match '(?m)^## Dual-write'
    }
}

Describe 'The project instructions' {
    BeforeAll {
        $result = Get-D365ProjectInstructionText -PluginRoot $pluginRoot
        $manifest = Get-Content -LiteralPath (Join-Path $pluginRoot '.claude-plugin' 'plugin.json') -Raw | ConvertFrom-Json -AsHashtable
        $pluginName = $manifest['name']
        $folders = @(Join-Path $pluginRoot 'skills') + @(@($manifest['skills']) | Where-Object { $_ } |
                ForEach-Object { Join-Path $pluginRoot ($_ -replace '\A\./', '') })
        $skillNames = @(Get-ChildItem -LiteralPath $folders -Directory | ForEach-Object Name)
    }
    It 'keep the start and end markers, so that existing copies are replaced, not repeated' {
        $result.Text.Trim() | Should -BeLike '<!-- d365-skills: start -->*<!-- d365-skills: end -->'
    }
    It 'name every skill once, with this plugin''s name, and only skills that exist' {
        $result.Plugin | Should -BeExactly $pluginName
        $named = @([regex]::Matches($result.Text, '`([a-z0-9-]+):([a-z-]+)`') | ForEach-Object {
                $_.Groups[1].Value | Should -BeExactly $pluginName
                $_.Groups[2].Value })
        $skillNames.Count | Should -BeGreaterThan 0
        $named | Sort-Object | Should -Be @($skillNames | Sort-Object)
        $result.Text | Should -Not -Match '\{\{'
    }
}

Describe 'The files and names in the skills' {
    BeforeDiscovery {
        # A plugin.json with "skills" adds a part with its own skills, scripts and templates, next to the public one.
        $parts = @($pluginRoot) + @(@($manifest['skills']) | Where-Object { $_ } |
                ForEach-Object { Split-Path -Parent (Join-Path $pluginRoot ($_ -replace '\A\./', '').TrimEnd('/')) })
        $files = @($parts | ForEach-Object {
                foreach ($name in 'skills', 'scripts', 'templates') {
                    $folder = Join-Path $_ $name
                    if (Test-Path -LiteralPath $folder) { Get-ChildItem -LiteralPath $folder -Recurse -File }
                }
            }) + @(Get-Item -LiteralPath (Join-Path $pluginRoot 'README.md')) + @(Get-ChildItem -LiteralPath (Join-Path $pluginRoot 'docs') -Recurse -File -Filter '*.md')
        # design.md has the history of the decisions, so it can name a skill of an earlier version. Pictures have no text.
        $root = (Resolve-Path -LiteralPath $pluginRoot).ProviderPath
        $textFiles = $files | Where-Object { $_.Name -ne 'design.md' -and $_.Extension -in '.md', '.ps1', '.psm1', '.psd1', '.json', '.yml' } |
            ForEach-Object { @{ File = [IO.Path]::GetRelativePath($root, $_.FullName).Replace('\', '/'); Path = $_.FullName } }
    }
    BeforeAll {
        $manifest = Get-Content -LiteralPath (Join-Path $pluginRoot '.claude-plugin' 'plugin.json') -Raw | ConvertFrom-Json -AsHashtable
        $folders = @(Join-Path $pluginRoot 'skills') + @(@($manifest['skills']) | Where-Object { $_ } |
                ForEach-Object { Join-Path $pluginRoot ($_ -replace '\A\./', '') })
        $skillNames = @(Get-ChildItem -LiteralPath $folders -Directory | ForEach-Object Name)
        # Skills that were merged into others. Such a name is also found where the word "skill" isn't next to it.
        $goneNames = @('ado-report', 'ado-pipelines', 'al-go', 'dataverse-solutions', 'project-notes' | Where-Object { $_ -notin $skillNames })
        $name = '[a-z0-9]+(?:-[a-z0-9]+)*'
        $longName = '[a-z0-9]+(?:-[a-z0-9]+)+'
        $namePatterns = "``($name)`` skills?\b", "\bskills? ``($name)``", "(?<![\w``-])($longName) skills?\b", "-Skill '($name)'",
        "(?m)(?<=^description: .*)\buse ($longName)\b", "$([regex]::Escape($manifest['name'])):($name)"
    }
    It 'links in <Name> only to reference files that exist, and to each of its own' -ForEach $skillFolders {
        $text = Get-Content -LiteralPath $Path -Raw
        $linked = @(foreach ($found in [regex]::Matches($text, '(?:\$\{CLAUDE_PLUGIN_ROOT\}/(?<folder>[^\s`"'')]+)/|\.\./(?<skill>[a-z0-9-]+)/)?references/(?<file>[\w./-]*\w)')) {
                $base = if ($found.Groups['folder'].Success) { Join-Path $pluginRoot $found.Groups['folder'].Value }
                elseif ($found.Groups['skill'].Success) { Join-Path (Split-Path -Parent $Folder) $found.Groups['skill'].Value }
                else { $Folder }
                $file = Join-Path $base 'references' $found.Groups['file'].Value
                $file | Should -Exist
                if (Test-Path -LiteralPath $file) { (Resolve-Path -LiteralPath $file).ProviderPath }
            })
        $own = Join-Path $Folder 'references'
        if (-not (Test-Path -LiteralPath $own)) { return }
        foreach ($file in Get-ChildItem -LiteralPath $own -Recurse -File) { $linked | Should -Contain $file.FullName -Because "SKILL.md must say when to read $($file.Name)" }
    }
    It 'says once in <Name> what to do when a reference file can''t be opened' -ForEach $skillFolders {
        # In `claude -p` and in the default permission mode, Claude can't open a reference file without the user's
        # permission. Then it must say so, and never guess. The sentence is outside the usage block, which the public
        # plugin doesn't have.
        $text = Get-Content -LiteralPath $Path -Raw
        if ($text -notmatch 'references/[\w./-]+\.md' -and -not (Test-Path -LiteralPath (Join-Path $Folder 'references'))) { return }
        $sentence = '**If a reference file can''t be opened, say which one, and don''t guess what it says.**'
        ([regex]::Matches(($text -split '<!-- usage:start -->')[0], [regex]::Escape($sentence))).Count | Should -Be 1
        ([regex]::Matches($text, 'reference file can''t be opened')).Count | Should -Be 1
    }
    It 'has no path variable in the reference files of <Name>' -ForEach $skillFolders {
        # Claude Code puts the plugin's folder into SKILL.md only (https://code.claude.com/docs/en/skills#available-string-substitutions).
        # A command in another file would keep the name of the variable, and fail.
        $own = Join-Path $Folder 'references'
        if (-not (Test-Path -LiteralPath $own)) { return }
        foreach ($file in Get-ChildItem -LiteralPath $own -Recurse -File) { (Get-Content -LiteralPath $file.FullName -Raw).Contains('${CLAUDE_') | Should -BeFalse -Because $file.Name }
    }
    It 'names in <File> only skills that exist' -ForEach $textFiles {
        $text = Get-Content -LiteralPath $Path -Raw
        $named = @(foreach ($pattern in $namePatterns) { [regex]::Matches($text, $pattern) | ForEach-Object { $_.Groups[1].Value } })
        $named += @(foreach ($gone in $goneNames) {
                # Not a file name, such as "ado-report-<date>.md" or "references/project-notes.md".
                if ([regex]::IsMatch($text, "(?<![\w-])$([regex]::Escape($gone))(?![\w-]|\.\w)")) { $gone }
            })
        @($named | Where-Object { $_ -and $_ -cnotin $skillNames } | Sort-Object -Unique) | Should -BeNullOrEmpty
    }
}

Describe 'The skills for Azure DevOps and GitHub' {
    BeforeAll { $skillsFolder = Join-Path $PSScriptRoot '..' 'skills' }
    It 'has at most 700 characters of description and <Words> words in <Skill>' -ForEach @{ Skill = 'ado-work-items'; Words = 2600 }, @{ Skill = 'builds-and-releases'; Words = 3000 } {
        # The steps and the question of a write stay in SKILL.md, because Claude can't always open a reference file.
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $Skill 'SKILL.md') -Raw
        [regex]::Match($text, '(?m)^description: (.+?)\r?$').Groups[1].Value.Length | Should -BeLessOrEqual 700
        @($text -split '\s+' | Where-Object { $_ }).Count | Should -BeLessOrEqual $Words
    }
    It 'reads no secret and no variable, and starts no sign-in, in builds-and-releases' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'builds-and-releases' 'SKILL.md') -Raw
        foreach ($rule in 'variables and task inputs of pipelines: they can hold secrets', '**Only names of secrets.**', 'Never ask the user for a value',
            '**Never start a sign-in or switch accounts**', '`gh auth token`', '**Green doesn''t mean installed.**') { $text.Contains($rule) | Should -BeTrue -Because $rule }
    }
    It 'gives one script for the errors of a build, and names the only case for the other one' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'builds-and-releases' 'SKILL.md') -Raw
        @([regex]::Matches($text, '(?m)^\|.*`Get-AdoPipeline\.ps1 -BuildId.*$')).Count | Should -Be 1
        # The words of the note in AdoRun.psm1. If they change there, the skill must change too.
        [regex]::Match($text, '(?m)^\|.*`Get-AdoPipeline\.ps1 -BuildId.*$').Value.Contains('has no timeline') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'scripts' 'AdoRun.psm1') -Raw).Contains('This run has no timeline') | Should -BeTrue
    }
    It 'asks for a yes to each change before the only command that writes, in <Skill>' -ForEach @(
        @{ Skill = 'ado-work-items'; Script = 'Invoke-AdoWorkItemWrite.ps1' }, @{ Skill = 'builds-and-releases'; Script = 'Invoke-AdoChange.ps1' }
        @{ Skill = 'access-check'; Script = 'Invoke-D365AccessChange.ps1' }, @{ Skill = 'environments'; Script = 'New-D365Environment.ps1' }
    ) {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder $Skill 'SKILL.md') -Raw
        $question = $text.IndexOf('**Then ask with the `AskUserQuestion` tool, every time, and wait for the answer.**')
        $question | Should -BeGreaterThan 0
        $text.IndexOf("isn't the yes", $question) | Should -BeGreaterThan $question
        $writes = @([regex]::Matches($text, "$([regex]::Escape($Script))[^\r\n]*-Execute"))
        $writes.Count | Should -Be 1
        $writes[0].Index | Should -BeGreaterThan $question
    }
    It 'keeps reports about several clients internal, in ado-work-items' {
        $text = Get-Content -LiteralPath (Join-Path $skillsFolder 'ado-work-items' 'SKILL.md') -Raw
        $text.Contains('**Keep clients separate.**') | Should -BeTrue
        $text.Contains('`-IncludeCommentText` only if the user asks') | Should -BeTrue
    }
}
