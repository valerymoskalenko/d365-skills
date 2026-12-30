#Requires -Version 7.4
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Checks how tools/Test-RepoLeak.ps1 chooses the files and terms, in new Git repositories in the test drive.
# Only made-up text is used. Nothing is sent.

$env:D365_SKILLS_USAGE = 'off'   # tests never save usage data

BeforeAll {
    $leakCheck = Join-Path $PSScriptRoot '..' 'tools' 'Test-RepoLeak.ps1'
    $termFile = Join-Path $TestDrive 'leak-terms.txt'
    Set-Content -LiteralPath $termFile -Value 'Northwind Traders' -Encoding utf8NoBOM
    $secondTermFile = Join-Path $TestDrive 'leak-terms-second.txt'
    Set-Content -LiteralPath $secondTermFile -Value 'Tailspin Toys' -Encoding utf8NoBOM

    function New-TestRepository {
        # Only in the test drive. The folder "private" holds a file with a private term.
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
        param([Parameter(Mandatory)][string]$Name, [AllowEmptyString()][string]$IgnoreText = '')
        $folder = Join-Path $TestDrive $Name
        $null = New-Item -ItemType Directory -Path (Join-Path $folder 'private' 'old') -Force
        $null = & git init --quiet $folder
        if ($LASTEXITCODE -ne 0) { throw 'git init failed.' }
        Set-Content -LiteralPath (Join-Path $folder '.gitignore') -Value $IgnoreText -NoNewline -Encoding utf8NoBOM
        Set-Content -LiteralPath (Join-Path $folder 'README.md') -Value 'Contoso example.' -Encoding utf8NoBOM
        Set-Content -LiteralPath (Join-Path $folder 'private' 'old' 'notes.md') -Value 'Northwind Traders' -Encoding utf8NoBOM
        return $folder
    }

    function Invoke-LeakCheck {
        # Returns whether the check passed, and the rules and files of its findings. It writes them before it fails.
        param([Parameter(Mandatory)][string]$Folder, [string[]]$Terms = @($termFile), [string[]]$Exclude = @())
        $found = $null
        $passed = $true
        try {
            $null = & $leakCheck -RepositoryRoot $Folder -TermFile $Terms -ExcludeFolder $Exclude -OutVariable found
        } catch {
            $failure = $_
            if ($failure.Exception.Message -notlike 'Leak check failed*') { throw }
            $passed = $false
        }
        $rows = @($found | Where-Object { $_ -is [pscustomobject] })
        return [pscustomobject]@{ Passed = $passed; Rules = @($rows | ForEach-Object Rule); Files = @($rows | ForEach-Object File) }
    }
}

Describe 'Test-RepoLeak files and terms' {
    It 'doesn''t read a folder that Git ignores' {
        $result = Invoke-LeakCheck -Folder (New-TestRepository -Name 'ignored' -IgnoreText "/private/`n")
        $result.Passed | Should -BeTrue
        $result.Rules | Should -BeNullOrEmpty
    }

    It 'reads a folder that Git doesn''t ignore' {
        $result = Invoke-LeakCheck -Folder (New-TestRepository -Name 'not-ignored')
        $result.Passed | Should -BeFalse
        $result.Rules | Should -Contain 'private term'
        $result.Files | Should -Contain 'private/old/notes.md'
    }

    It 'skips a folder given in -ExcludeFolder, also as one value with commas' {
        $folder = New-TestRepository -Name 'excluded'
        (Invoke-LeakCheck -Folder $folder -Exclude 'private').Passed | Should -BeTrue
        (Invoke-LeakCheck -Folder $folder -Exclude 'other,private\').Passed | Should -BeTrue
    }

    It 'uses the terms of every term file, also as one value with commas' {
        $folder = New-TestRepository -Name 'two-lists' -IgnoreText "/private/`n"
        Set-Content -LiteralPath (Join-Path $folder 'README.md') -Value 'Made by Tailspin Toys.' -Encoding utf8NoBOM
        (Invoke-LeakCheck -Folder $folder).Passed | Should -BeTrue
        (Invoke-LeakCheck -Folder $folder -Terms $termFile, $secondTermFile).Rules | Should -Contain 'private term'
        (Invoke-LeakCheck -Folder $folder -Terms "$termFile,$secondTermFile").Rules | Should -Contain 'private term'
    }

    It 'accepts the ID in usage.json only while the file has exactly the reviewed content: <Case>' -ForEach @(
        @{ Case = 'the same file'; Change = { param($Text) $Text }; Passed = $true }
        @{ Case = 'other line endings'; Change = { param($Text) $Text.Replace("`r`n", "`n").Replace("`n", "`r`n") }; Passed = $true }
        @{ Case = 'another address'; Change = { param($Text) $Text.Replace('westeurope-5', 'westeurope-6') }; Passed = $false }
    ) {
        $folder = New-TestRepository -Name "id-$($Case.Replace(' ', '-'))" -IgnoreText "/private/`n"
        $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..' 'usage.json'))
        [IO.File]::WriteAllText((Join-Path $folder 'usage.json'), (& $Change $text))
        (Invoke-LeakCheck -Folder $folder).Passed | Should -Be $Passed
        # The same ID in another file is always a finding.
        [IO.File]::WriteAllText((Join-Path $folder 'other.json'), $text)
        (Invoke-LeakCheck -Folder $folder).Files | Should -Contain 'other.json'
    }

    It 'never reports the term file itself when it is in the checked folder' {
        $folder = New-TestRepository -Name 'term-file-inside' -IgnoreText "/private/`n"
        $inside = Join-Path $folder 'terms.txt'
        Set-Content -LiteralPath $inside -Value 'Northwind Traders' -Encoding utf8NoBOM
        $result = Invoke-LeakCheck -Folder $folder -Terms $inside
        $result.Passed | Should -BeTrue
    }
}
