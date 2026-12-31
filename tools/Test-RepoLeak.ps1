#Requires -Version 7.4
<#
.SYNOPSIS
    Checks files that could be committed for secrets, client data, personal paths and text that isn't in English.
.DESCRIPTION
    Scans tracked files and new files that Git doesn't ignore. Run it before every commit. It prints the file,
    line and rule, but never the matching text. It helps, but doesn't replace a manual review: it doesn't check
    Git history, and a binary file passes only if its SHA-256 hash is in the list of reviewed files.

    Private terms (client names, domains, people) are one per line in one or more term files. Lines that start with
    # are comments. Without a term file, the check fails. A term file inside the checked folder is never checked.
.PARAMETER RepositoryRoot
    The folder to check: the repository or a folder in it. Default: the folder above tools.
.PARAMETER TermFile
    One or more term files, as a list or as one value with commas. Default: ~/.d365-skills/leak-terms.txt.
.PARAMETER ExcludeFolder
    Folders under RepositoryRoot that this run skips.
.EXAMPLE
    .\tools\Test-RepoLeak.ps1
.EXAMPLE
    .\tools\Test-RepoLeak.ps1 -TermFile .\clients.txt, .\people.txt
#>
[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Split-Path -Parent $PSScriptRoot),
    [string[]]$TermFile = @(Join-Path ([Environment]::GetFolderPath('UserProfile')) '.d365-skills' 'leak-terms.txt'),
    [string[]]$ExcludeFolder = @()
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$findings = [System.Collections.Generic.List[object]]::new()
$addFinding = {
    param([string]$File, [int]$Line, [string]$Rule)
    $findings.Add([pscustomobject]@{ File = $File; Line = $Line; Rule = $Rule })
}

$rootPath = (Resolve-Path -LiteralPath $RepositoryRoot).ProviderPath
# pwsh -File passes a list as one value with commas.
$termFiles = @($TermFile | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ })
$excluded = @($ExcludeFolder | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ } |
        ForEach-Object { $_.Replace('\', '/').TrimEnd('/') + '/' })
$terms = @(foreach ($file in $termFiles) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Private term list not found: $file. Create it with one client name, domain or person per line."
        }
        Get-Content -LiteralPath $file -Encoding utf8 | ForEach-Object Trim | Where-Object { $_ -and -not $_.StartsWith('#') }
    })
if ($terms.Count -eq 0) { throw "The private term list is empty: $($termFiles -join ', ')" }
$termPaths = @($termFiles | ForEach-Object { (Resolve-Path -LiteralPath $_).ProviderPath })
$termPattern = '(?i)(?<![A-Za-z0-9])(' + (($terms | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?![A-Za-z0-9])'

$rules = [ordered]@{
    'access token (JWT)'       = 'eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{15,}\.'
    'private key'              = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
    'possible Azure DevOps PAT' = '(?<![A-Za-z0-9])([a-z2-7]{52}|[A-Za-z0-9]{76}AZDO[A-Za-z0-9]{4})(?![A-Za-z0-9])'
    'secret in a URL or text'  = '(?i)([?&]sig=[A-Za-z0-9%]{20,}|(password|client_?secret|api_?key)["'']?\s*[:=]\s*["''][^"''$<{]{6,}["''])'
    'personal path'            = '(?i)[A-Z]:[\\/]+Users[\\/]+(?!(you|username|<user>|%USERNAME%)[\\/])[A-Za-z0-9._~-]+'
    # Letters outside the Latin alphabet. Accented letters are fine, for example in names.
    'text not in English'      = '[\p{L}-[A-Za-z\u00AA-\u024F]]'
}
$allowedEmailDomain = '(?i)@([a-z0-9-]+\.)*(contoso\.com|fabrikam\.com|example\.com|partner\.example)$'
$allowedHost = '(?i)^(contoso|fabrikam)([.-]|$)'
# Placeholder GUIDs, and public IDs of Microsoft applications that are the same in every tenant.
# The three after them are the template IDs of the Global, Power Platform and Dynamics 365 Administrator roles:
# https://learn.microsoft.com/entra/identity/role-based-access-control/permissions-reference#all-roles
$allowedGuid = '(?i)^(00000000-0000-0000-0000-[0-9a-f]{12}|499b84ac-1321-427f-aa17-267ca6975798|' +
'2a72489c-aab2-4b65-b93a-a91edccf33b8|62e90394-69f5-4237-9190-012177145e10|' +
'11648597-926c-4cf3-9c36-bcebb0ba8dcc|44367163-eba1-44c3-98af-f5787879f96a|' +
# Applications in the sign-in log: https://learn.microsoft.com/power-platform/admin/apps-to-allow
'00000007-0000-0000-c000-000000000000|' +   # Dataverse
'00000015-0000-0000-c000-000000000000|' +   # Microsoft Dynamics ERP (F&O)
'4e291c71-d680-4d0e-9640-0a3358e31177|' +   # Power Apps
'3e62f81e-590b-425b-9531-cad6683656cf|' +   # Power Apps, apps.powerapps.com
'a8f7a65c-f5ba-4859-b2d6-df772c264e9d|' +   # Power Apps, make.powerapps.com
'996def3d-b36c-4153-8607-a6fd3c01b89f|' +   # Project Madeira (Business Central)
# Template ID of the role Dynamics 365 Business Central Administrator:
# https://learn.microsoft.com/entra/identity/role-based-access-control/permissions-reference#all-roles
'963797fb-eb3b-4cde-8ce3-5878b3f32a3f|' +
# Template IDs of the Dataverse roles System Administrator and System Customizer:
# https://learn.microsoft.com/power-apps/developer/data-platform/security-roles#standard-role-templates
'627090ff-40a3-4053-8790-584edc5be201|119f245c-3cc8-4b62-b31c-d1a046ced15d|' +
# The three videos of the guides, files of an issue in the public repository. A person watched each of them. A new video
# needs a new review and a new line here.
'e77b2501-edd8-433c-811f-86cb2c97d3ec|28e7e1f9-b411-4d16-a162-a339da1be181|' +
'c0f4d837-79d9-4362-895d-5dea986a64b0)$'

# Files that a person has reviewed: text files with an ID (SHA-256 with LF line endings), and binary files. Any change to a
# file needs a new review and a new hash.
$reviewedIdFile = @{
    # The address for the usage data. Whoever has it can only send events there, not read them. docs/configuration.md, "Usage data".
    'usage.json' = @('4B3329291F96F72A21D46A18350810451043F3C073DB4562F702C97E9F2EA86E', '04A67640CDD0E5B268764AD66F8AEEE431B7943BD8F40520F1D0FEE5F5AF3D2A')
}
$reviewedBinaries = @{
    'assets/icon.png' = '7CC2F8FFB3CCF6D7339BA0D91F685AD3977892B1578A9F16FE06B494CC0CD18B'
    'docs/guide/images/01-restricted-mode.png' = '53B31149452EDF144A7DAA281FACC7841699399A35009A3C3912A162FA2886C5'
    'docs/guide/images/02-trust-in-vs-code.png' = 'ED23844E9BE2EF35ADDE7EA09227EDC06E41116EC17986934387AB0A3EE2A23B'
    'docs/guide/images/03-trust-in-claude-code.png' = 'EA337A59892E7E0A8B90F1F93F2C753C5C581145096E33D053EDEC726CF1A48B'
    'docs/guide/images/04-copilot-page.png' = '7C62C34B614C897BA1CABB1B383152CD8192C183C6A6C0B8229259C82EA9C60F'
    'docs/guide/images/05-windows-asks-claude.png' = 'E7BF46B735F165300539C75AADDCA5582B3B7BB6CC0876CA1FB8580CA47188C9'
    'docs/guide/images/06-choose-folder.png' = '3C8232F3FE8E7265D0D3D2B336E9A44424BDA46FD618BD2C1798CFF57C1965C0'
    'docs/guide/images/07-trust-workspace.png' = 'EE971322B73BC3137224605FFAF37400963DAC990DA4656D9895925F28E14925'
    'docs/guide/images/08-install-programs.png' = 'F53F3AD2F1E9606DF05CFC559DC48745A61AC884FC0E82401CF187056316E016'
    'docs/guide/images/09-windows-asks-git.png' = '2C8CA534402AFCAB92FCB6C102AABE672678AB0FE6559504F6CF835F7F65FEB2'
    'docs/guide/images/10-restart-claude.png' = 'F904DC8929B9A8AAAC82470EF2FC4692DC2158B8574D691ACBBA49258140D323'
    'docs/guide/images/11-connect-in-desktop.png' = '240F80CE0968CF9FAD2509D67F9DC6C2129D92C65B723A8D929D334A8A0917D4'
    'docs/guide/images/13-flashing-shield.png' = '1F162FE92F66F0D99DE4485D7AE809EE9F907EA3318F0A582FDF40CAC959DEAF'
    'docs/guide/images/14-skip-copilot.png' = 'F6DE7CA486FC73C0FC1910244A32EC413D66F772BA1BBFA7814F8A6505DCC431'
    'docs/guide/images/15-claude-code-extension.png' = 'CF25E856EC9E060F8040084A5F8831BEA074180653E8F5C4323857FA0671DC2F'
    'docs/guide/images/16-trust-anthropic.png' = 'B5A84F463C42EE9719135D3DE05B73A3849CABBDA6F8EE8A29BBB1B135069292'
    'docs/guide/images/17-claude-icon.png' = '70A0356C9C8BE3A018F917FBA62E5EDB285BDE768B531B0F78AF2A70987A48B2'
    'docs/guide/images/18-sign-in-vscode.png' = '5D887793A97E490842E761F3C678B91BEE9B19CDC58A002B63D2912CC9900FE7'
    'docs/guide/images/19-connect-vscode.png' = '68AC8EAD38E1D1B3C7333F4B822EEB31B13E14F08958E4623D59716E67E32F4B'
    'docs/guide/images/20-install-programs-vscode.png' = '9AAFB6703248EA168059ED36ABE650253BC7B8BF9A5480F68F06693AB4607A29'
}

Push-Location -LiteralPath $rootPath
try {
    # Paths are relative to RepositoryRoot, also when it is a folder inside the repository.
    $files = @(& git -c core.quotepath=false ls-files --cached --others --exclude-standard)
    if ($LASTEXITCODE -ne 0) { throw 'git ls-files failed. Run this inside the repository.' }
} finally { Pop-Location }

$scanned = 0
foreach ($file in ($files | Sort-Object -Unique)) {
    $path = Join-Path $rootPath $file
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }   # deleted but not committed yet
    if (@($excluded | Where-Object { $file.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0) { continue }
    if ((Resolve-Path -LiteralPath $path).ProviderPath -in $termPaths) { continue }   # the term list itself
    if ((Split-Path -Leaf $file) -eq 'd365-project.json' -and $file -ne 'templates/d365-project.json') {
        & $addFinding $file 0 'a real project configuration'
    }
    if ($file -match $termPattern) { & $addFinding $file 0 'private term in the file name' }
    if ($file -match '(?i)\.(png|jpe?g|gif|ico|zip|pdf|docx|xlsx|pptx|dll|exe)$') {
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($reviewedBinaries[$file] -ne $hash) { & $addFinding $file 0 'binary file: review it manually' }
        continue
    }
    $scanned++
    $idHash = $reviewedIdFile[(Split-Path -Leaf $file)]
    $isReviewedId = $idHash -and $idHash -contains [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($path).Replace("`r`n", "`n"))))
    $lineNumber = 0
    foreach ($line in [IO.File]::ReadLines($path)) {
        $lineNumber++
        foreach ($rule in $rules.GetEnumerator()) {
            if ($line -match $rule.Value) { & $addFinding $file $lineNumber $rule.Key }
        }
        if ($line -match $termPattern) { & $addFinding $file $lineNumber 'private term' }
        foreach ($match in [regex]::Matches($line, '(?i)[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}')) {
            if ($match.Value -notmatch $allowedEmailDomain) { & $addFinding $file $lineNumber 'email address' }
        }
        foreach ($match in [regex]::Matches($line, '(?i)([a-z0-9-]+)(\.sandbox)?\.(operations|crm[0-9]*)(\.[a-z]{2,3})?\.dynamics\.com')) {
            if ($match.Value -notmatch $allowedHost) { & $addFinding $file $lineNumber 'environment URL' }
        }
        foreach ($match in [regex]::Matches($line, '(?i)(?<![0-9a-f])[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![0-9a-f])')) {
            if (-not $isReviewedId -and $match.Value -notmatch $allowedGuid) { & $addFinding $file $lineNumber 'GUID (tenant, app or environment ID?)' }
        }
    }
}

if ($findings.Count -gt 0) {
    $findings | Sort-Object -Property File, Line, Rule -Unique
    throw "Leak check failed: $($findings.Count) finding(s). Review each one before you commit."
}
"Leak check passed: $scanned text file(s), $($terms.Count) private term(s)."
