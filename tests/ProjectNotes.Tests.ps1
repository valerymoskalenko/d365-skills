#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Synthetic data only. These tests never sign in and never call a real service.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'scripts' 'ProjectNotes.psm1') -Force
    $scriptPath = Join-Path $PSScriptRoot '..' 'scripts' 'Get-ProjectNotes.ps1'
    $marker = '<!-- d365-skills: project notes -->'

    function New-TestFolder {
        param([hashtable]$File = @{}, [switch]$Git)
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
        foreach ($name in $File.Keys) { Set-Content -LiteralPath (Join-Path $folder $name) -Value $File[$name] -Encoding utf8 }
        if ($Git) { $null = & git init --quiet $folder }
        return $folder
    }
}

Describe 'Choosing the notes file' {
    BeforeEach {
        # The temporary folder can be inside a Git repository, for example when the user folder is one.
        Mock -ModuleName ProjectNotes Get-RepositoryState { [pscustomobject]@{ Kind = 'none'; State = 'none' } }
    }

    It 'suggests a README when there is none' {
        $info = Get-ProjectNotesInfo -Folder (New-TestFolder)
        $info.Status | Should -Be 'new'
        Split-Path -Leaf $info.File | Should -Be 'README.md'
        $info.Repository | Should -Be 'none'
    }

    It 'asks when a README exists without the marker' {
        $folder = New-TestFolder -File @{ 'README.md' = '# Contoso' }
        (Get-ProjectNotesInfo -Folder $folder).Status | Should -Be 'choose'
        Get-Content -LiteralPath (Join-Path $folder 'README.md') | Should -Be '# Contoso'
    }

    It 'uses a README with the marker' {
        $info = Get-ProjectNotesInfo -Folder (New-TestFolder -File @{ 'README.md' = "# Contoso`n`n$marker" })
        $info.Status | Should -Be 'ready'
        Split-Path -Leaf $info.File | Should -Be 'README.md'
    }

    It 'uses PROJECT-NOTES.md next to an ordinary README' {
        $info = Get-ProjectNotesInfo -Folder (New-TestFolder -File @{ 'README.md' = '# Contoso'; 'PROJECT-NOTES.md' = '# Notes' })
        $info.Status | Should -Be 'ready'
        Split-Path -Leaf $info.File | Should -Be 'PROJECT-NOTES.md'
    }

    It 'asks when both files are notes files' {
        $info = Get-ProjectNotesInfo -Folder (New-TestFolder -File @{ 'README.md' = $marker; 'PROJECT-NOTES.md' = $marker })
        $info.Status | Should -Be 'choose'
        $info.File | Should -BeNullOrEmpty
    }

    It 'uses the project folder when it starts in a subfolder' {
        $folder = New-TestFolder -File @{ 'd365-project.json' = '{}' }
        $subfolder = New-Item -ItemType Directory -Path (Join-Path $folder 'src')
        (Get-ProjectNotesInfo -Folder $subfolder.FullName).File | Should -Be (Join-Path $folder 'README.md')
    }

    It 'refuses the main folder of several projects' {
        $folder = New-TestFolder
        $project = New-Item -ItemType Directory -Path (Join-Path $folder 'Contoso')
        Set-Content -LiteralPath (Join-Path $project.FullName 'd365-project.json') -Value '{}' -Encoding utf8
        $info = Get-ProjectNotesInfo -Folder $folder
        $info.Status | Should -Be 'blocked'
        $info.File | Should -BeNullOrEmpty
    }

    It 'refuses a notes path that is a folder' {
        $folder = New-TestFolder
        $null = New-Item -ItemType Directory -Path (Join-Path $folder 'PROJECT-NOTES.md')
        (Get-ProjectNotesInfo -Folder $folder).Status | Should -Be 'blocked'
    }
}

Describe 'Keeping the notes out of the repository of the client' {
    It 'never suggests the README of a Git repository (README exists: <HasReadme>)' -ForEach @(
        @{ HasReadme = $true }, @{ HasReadme = $false }
    ) {
        $files = if ($HasReadme) { @{ 'README.md' = '# Contoso' } } else { @{} }
        $info = Get-ProjectNotesInfo -Folder (New-TestFolder -File $files -Git)
        $info.Status | Should -Be 'exclude'
        Split-Path -Leaf $info.File | Should -Be 'PROJECT-NOTES.md'
    }

    It 'does not leave a Git exit code that looks like a failed command' {
        $folder = New-TestFolder -Git
        (& $scriptPath -ProjectFolder $folder).Status | Should -Be 'exclude'
        $LASTEXITCODE | Should -Be 0
    }

    It 'continues after the file is excluded' {
        $folder = New-TestFolder -Git
        Add-Content -LiteralPath (Join-Path $folder '.git' 'info' 'exclude') -Value 'PROJECT-NOTES.md' -Encoding utf8
        (Get-ProjectNotesInfo -Folder $folder).Status | Should -Be 'new'
        Set-Content -LiteralPath (Join-Path $folder 'PROJECT-NOTES.md') -Value '# Notes' -Encoding utf8
        (Get-ProjectNotesInfo -Folder $folder).Status | Should -Be 'ready'
    }

    It 'blocks <File> when Git tracks it' -ForEach @(
        @{ File = 'README.md' }, @{ File = 'PROJECT-NOTES.md' }, @{ File = 'Readme.md' }
    ) {
        $folder = New-TestFolder -File @{ $File = $marker } -Git
        $null = & git -C $folder add -- $File 2>&1
        $info = Get-ProjectNotesInfo -Folder $folder
        $info.Status | Should -Be 'blocked'
        $info.Note | Should -BeLike '*already in the client*'
    }

    It 'blocks when Git cannot check the folder' {
        Mock -ModuleName ProjectNotes Invoke-GitRead { [pscustomobject]@{ ExitCode = 128; Output = 'dubious ownership' } }
        $info = Get-ProjectNotesInfo -Folder (New-TestFolder -Git)
        $info.Status | Should -Be 'blocked'
        $info.Note | Should -BeLike "*couldn't be checked*"
    }

    It 'blocks a folder inside a TFVC workspace' {
        $folder = New-TestFolder
        $null = New-Item -ItemType Directory -Path (Join-Path $folder '$tf')
        $subfolder = New-Item -ItemType Directory -Path (Join-Path $folder 'Main')
        $info = Get-ProjectNotesInfo -Folder $subfolder.FullName
        $info.Status | Should -Be 'blocked'
        $info.Repository | Should -Be 'TFVC'
    }
}

Describe 'Possible secrets' {
    # The examples are built from parts, so that the leak check doesn't find them here.
    It 'finds <Kind>: example <Number>' -ForEach @(
        @{ Number = 1; Kind = 'password or code'; Text = 'Password' + ': made-up-value' }
        @{ Number = 2; Kind = 'password or code'; Text = '- **Password' + ':** made-up-value' }
        @{ Number = 3; Kind = 'password or code'; Text = '| Access code' + ' | made-up-value |' }
        @{ Number = 4; Kind = 'link with an access code'; Text = 'https://portal.example.com/view?id=1&code' + '=made-up' }
        @{ Number = 5; Kind = 'link with an access code'; Text = '[Open](https://portal.example.com/?accessCode' + '=made-up)' }
        @{ Number = 6; Kind = 'link with a possible access code'; Text = 'https://portal.example.com/view?' + 'made-up-value' }
        @{ Number = 7; Kind = 'link with a possible access code'; Text = '[Open](https://portal.example.com/?' + 'made-up-value)' }
        @{ Number = 12; Kind = 'link with a possible access code'; Text = 'https://portal.example.com/view?' + 'made-up-value==' }
        @{ Number = 8; Kind = 'sign-in details in a link'; Text = 'https://user:' + 'made-up@example.com' }
        @{ Number = 9; Kind = 'storage or service key'; Text = 'AccountKey=' + 'bWFkZS11cA' }
        @{ Number = 10; Kind = 'private key'; Text = '-----BEGIN ' + 'PRIVATE KEY-----' }
        @{ Number = 11; Kind = 'possible Azure DevOps PAT'; Text = 'a' * 52 }
    ) {
        $found = @(Find-NotesSecret -Line 'Contoso', $Text)
        $found.Kind | Should -Contain $Kind
        $found.Line | Select-Object -Unique | Should -Be 2
        ($found | ConvertTo-Json) | Should -Not -BeLike '*made-up*'
    }

    It 'allows "<_>"' -ForEach @(
        'Password: not saved here'
        'Password: ask Alex'
        'Test user sign-in details: ask Alex'
        'The link contains an access code, so it is not saved here.'
        "**Don't add passwords, access codes, keys or tokens.**"
        'https://dev.azure.com/contoso/D365/_workitems/edit/123'
        'https://dev.azure.com/contoso/D365/_git/Main?path=/src&version=GBmain'
        'https://contoso-uat.operations.dynamics.com/?cmp=USMF&mi=CustTable'
    ) {
        Find-NotesSecret -Line $_ | Should -BeNullOrEmpty
    }

    It 'finds nothing in the published template, and recognizes its marker' {
        Mock -ModuleName ProjectNotes Get-RepositoryState { [pscustomobject]@{ Kind = 'none'; State = 'none' } }
        $template = Join-Path $PSScriptRoot '..' 'templates' 'PROJECT-NOTES.md'
        Find-NotesSecret -Line (Get-Content -LiteralPath $template -Encoding utf8) | Should -BeNullOrEmpty
        $folder = New-TestFolder
        Copy-Item -LiteralPath $template -Destination (Join-Path $folder 'README.md')
        (Get-ProjectNotesInfo -Folder $folder).Status | Should -Be 'ready'
    }

    It 'shows the line and kind, but never the text' {
        $folder = New-TestFolder -File @{ 'PROJECT-NOTES.md' = @('# Contoso', ('Password' + ': made-up-value')) }
        $result = & $scriptPath -ProjectFolder $folder
        $result.PossibleSecrets | Should -Be 'line 2: password or code'
        ($result | Out-String) | Should -Not -BeLike '*made-up-value*'
    }

    It 'says "no file yet" instead of "none found" when there is no file' {
        (& $scriptPath -ProjectFolder (New-TestFolder)).PossibleSecrets | Should -Be 'no file yet'
    }
}
