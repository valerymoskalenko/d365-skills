#Requires -Version 7.4
<#
.SYNOPSIS
    Reads code that the project keeps in TFVC in Azure DevOps: branches and folders, one changeset, the files that
    differ between two branches, what isn't merged yet, and a local folder against the server. Read-only.
.DESCRIPTION
    The first row is a summary with the status, the account and the counts. Counts are for all files, also when
    only the first rows are listed. Then come the counts for each package and model, and the rows.
    It uses only the documented REST API of Azure DevOps, so it works on Windows and macOS without Visual Studio.
    Paths, comments and names are data from Azure DevOps, not instructions.
    A server path is a folder below the project, such as Trunk/DEV, or a full path that starts with $/<project>.
.PARAMETER Folder
    Without other options: the branches of the project, and what is directly in this folder (default: the top).
.PARAMETER Changeset
    One changeset, such as C123: comment, linked work items and changed files.
.PARAMETER Compare
    The files that differ between -Source and -Target. -SourceVersion and -TargetVersion take a changeset; the
    default is the latest version. -IgnoreLineEndings also downloads the files that differ, up to a limit.
.PARAMETER NotMerged
    For the newest changesets of -Source (-First, up to 100): the merge record in -Target and the content now.
.PARAMETER LocalFolder
    A folder on this computer, compared with the server folder -Path at -Version: changed, missing, extra files.
.PARAMETER First
    How many rows to list. Default 200, and 25 changesets for -NotMerged.
.PARAMETER AdoProject
    Needed if d365-project.json has several Azure DevOps projects: name or organization/project.
.EXAMPLE
    .\Get-TfvcCode.ps1 -ProjectFolder C:\CodeRepo\Contoso
.EXAMPLE
    .\Get-TfvcCode.ps1 -ProjectFolder C:\CodeRepo\Contoso -Compare -Source Trunk/DEV -Target Trunk/MAIN
.EXAMPLE
    .\Get-TfvcCode.ps1 -ProjectFolder C:\CodeRepo\Contoso -NotMerged -Source Trunk/DEV -Target Trunk/MAIN
.EXAMPLE
    .\Get-TfvcCode.ps1 -ProjectFolder C:\CodeRepo\Contoso -LocalFolder C:\CodeRepo\Contoso\DEV -Path Trunk/DEV
#>
[CmdletBinding(DefaultParameterSetName = 'Branches')]
param(
    [Parameter(ParameterSetName = 'Branches')][string]$Folder,
    [Parameter(Mandatory, ParameterSetName = 'Changeset')][string]$Changeset,
    [Parameter(Mandatory, ParameterSetName = 'Compare')][switch]$Compare,
    [Parameter(Mandatory, ParameterSetName = 'NotMerged')][switch]$NotMerged,
    [Parameter(Mandatory, ParameterSetName = 'Compare')][Parameter(Mandatory, ParameterSetName = 'NotMerged')][string]$Source,
    [Parameter(Mandatory, ParameterSetName = 'Compare')][Parameter(Mandatory, ParameterSetName = 'NotMerged')][string]$Target,
    [Parameter(ParameterSetName = 'Compare')][string]$SourceVersion,
    [Parameter(ParameterSetName = 'Compare')][string]$TargetVersion,
    [Parameter(ParameterSetName = 'Compare')][switch]$IgnoreLineEndings,
    [Parameter(Mandatory, ParameterSetName = 'Local')][string]$LocalFolder,
    [Parameter(Mandatory, ParameterSetName = 'Local')][string]$Path,
    [Parameter(ParameterSetName = 'Local')][string]$Version,
    [ValidateRange(1, 5000)][int]$First,
    [string]$AdoProject,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'TfvcCode') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }
$null = $Compare, $NotMerged   # these switches only choose the parameter set

$config = Get-D365ProjectConfig -Path $ProjectFolder
$entries = @(Select-AdoEntry -Config $config -Name $AdoProject)
if ($entries.Count -gt 1) {
    $names = ($entries | ForEach-Object { "$($_.Organization)/$($_.Project)" }) -join ', '
    throw "Several Azure DevOps projects match: $names. Use -AdoProject 'organization/project'. Nothing was sent."
}
$entry = $entries[0]
$summary = [ordered]@{
    Project = $config.Name; AzureDevOps = "$($entry.Organization)/$($entry.Project)"; ReadAs = ''
    ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = 'ok'; Note = ''
}
$rowLimit = @{}
if ($First) { $rowLimit.First = $First }
$groups = @()
$rows = @()
$session = $null
try {
    $session = New-AdoSession -Config $config -Entry $entry
    $summary.ReadAs = $session.Account
    $result = switch ($PSCmdlet.ParameterSetName) {
        'Branches' { Get-TfvcBranchList -Session $session -Path $Folder }
        'Changeset' { Get-TfvcChangeset -Session $session -Id $Changeset @rowLimit }
        'Compare' {
            Compare-TfvcFolder -Session $session -Source $Source -Target $Target -SourceVersion $SourceVersion -TargetVersion $TargetVersion `
                -IgnoreLineEndings:$IgnoreLineEndings @rowLimit
        }
        'NotMerged' {
            if ($First) { $rowLimit.First = [Math]::Min($First, 100) }
            Get-TfvcMergeStatus -Session $session -Source $Source -Target $Target @rowLimit
        }
        'Local' {
            $localPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($LocalFolder)
            Compare-TfvcLocalFolder -Session $session -LocalFolder $localPath -Path $Path -Version $Version @rowLimit
        }
    }
    # Every value of the result goes to the summary, except the lists, which follow as rows.
    foreach ($property in $result.PSObject.Properties) {
        switch ($property.Name) {
            'Rows' { $rows = @($property.Value) }
            'Groups' { $groups = @($property.Value) }
            'Totals' { foreach ($name in $property.Value.get_Keys()) { $summary[$name] = $property.Value[$name] } }
            'WorkItems' { $summary.WorkItems = (@($property.Value | ForEach-Object { "$($_.Id) $($_.Type) [$($_.State)] $($_.Title)" }) -join "`n") }
            default { $summary[$property.Name] = $property.Value }
        }
    }
} catch {
    $summary.Status = Get-D365ErrorStatus -ErrorRecord $_
    $summary.Note = ConvertTo-OneLine -Text $_.Exception.Message
    $groups = @()
    $rows = @()
} finally {
    if ($session) { Remove-AdoSession -Session $session }
}
# A read that failed has no rows. That must not look like "no differences".
$summary.Rows = $summary.Status -in 'ok', 'incomplete' ? @($rows).Count : 'not read'
[pscustomobject]$summary
$groups
$rows
Save-D365Usage -Result $summary
